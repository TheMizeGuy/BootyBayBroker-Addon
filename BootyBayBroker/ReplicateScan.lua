-- ReplicateScan.lua — the whole-market scan lane of the modern auction house:
-- C_AuctionHouse.ReplicateItems(), which Blizzard's documentation names the replacement
-- for a getAll query (the search family is capped and not for whole-market reads). WoW
-- Forever and Retail ship only the modern house; MoP Classic 5.5.4 ships both and the
-- realm decides (replicateLaneSupported). Per-edition behaviour (row cap, price window,
-- keys, upload) is read through accessors that already answer per edition.
-- Not a second record writer: rows reach disk only through `records.store` (the seam
-- over ScanStore.lua's StoreExport) and its packer, so the export has the one shape
-- savedvars.rs and the strict ingest schema admit. Not a second consent surface:
-- ScanSweepAllowed is asked when a visit opens and again at the write, and where its rows
-- may go is decided when it opens, confirmed at its first send and held to the lane while
-- they are read (sweepDestination, laneHolds).
-- A Retail visit is price-only (`priceOnly`, the price-only read below): it keeps one
-- cheapest unit buyout per item and no row, and its summary goes to the local store
-- alone, never an export. Another addon's answer, at the market its request was made at,
-- is read the same way as the player's own scan, into the local store alone and with no
-- message of this lane's (readForeign).
-- A visit: AUCTION_HOUSE_SHOW asks (or parks on the throttle), the system-ready event
-- sends once, REPLICATE_ITEM_LIST_UPDATE delivers, ITEM_DATA_LOAD_RESULT resolves uncached
-- rows, and the answer deadline settles a server that says nothing. One replicate per
-- visit: the server allows about one per fifteen minutes. Events ride a private frame,
-- since AceEvent binds one handler per event and other modules hold two of these.

local _, BBB = ...

-- What this file takes from ScanStore.lua (the record writer and the export-stored
-- registry) and Scanner.lua (the open house's kind). ScanSeal.lua takes it off BBB after
-- the last file that reads it. Loaded without those files it is handed nothing, and
-- nothing wires the lane (InitScanner is Scanner.lua's).
local shared = BBB._scanShared or {}
local records = shared.records

-- ── Bounds ──────────────────────────────────────────────────────────────────

-- The resolve retry settles after this many passes in a row that resolved nothing: a
-- client still loading items keeps it going, and one that stopped answering ends it.
-- Rows still unresolved then are a hole in the snapshot.
local RESOLVE_IDLE_PASSES = 3

-- The ceiling on a retry that is still resolving rows, from the read's end: long enough
-- for a cold client to load a large house at a slow load rate, since a shorter one keeps
-- only the items loaded by then. A logout settles it sooner (OnReplicatePlayerLogout).
local RESOLVE_MAX_SECONDS = 60

-- One second between passes: ITEM_DATA_LOAD_RESULT usually resolves first, and the timer
-- is the backstop for a client that never answers.
local RESOLVE_TICK_SECONDS = 1

-- On WoW Forever the answer's list can arrive in batches of LIST_BATCH listings, its count
-- rising between them: player scans on the website stopped on exact multiples of 1,024
-- far more often than chance, stamped complete (decision 15's amendment). So the
-- read asks the count again at its end (listEnd): a list that grew is read on, and an end
-- the read cannot tell from a pause between batches is waited on a second at a time, once
-- after a growth and up to LIST_SETTLE_CHECKS times on an exact multiple, counted from the
-- last growth: players timed pauses of about a minute, and nothing bounds the whole list. The
-- game names no other total for the house, and a batch slower than that wait cannot be told
-- from the end, so a list still on a multiple after it is not taken as whole
-- (`listUnproven`): it prices and exports nothing, as a read the close cut. A Retail read
-- waits the same way on such an end (priceTurn).
local LIST_BATCH = 1024
local LIST_SETTLE_CHECKS = 60

-- How long the lane waits for the server's answer (the park on the throttle, or the sent
-- request) before giving the visit up: neither has an exit if the server says nothing.
-- Two minutes on MoP Classic, an order of magnitude over an observed answer there. Five on
-- Retail and WoW Forever (answerDeadline), where the answer takes longer the larger the
-- house: one that lands after the visit gave up spends the allowance with nothing read.
-- Neither is the fifteen-minute allowance, which is a different wait.
local ANSWER_DEADLINE_SECONDS = 120
local MODERN_ANSWER_DEADLINE_SECONDS = 300

-- How long a dropped-message report waits for our own answer before the request is sent
-- again: the report names no message, and a second request while ours is in flight
-- could replace the list part-way through the read. A large house answers later than
-- this, so on Retail and WoW Forever only a request sent with no gate reading is ever
-- sent again (OnReplicateThrottleDropped).
local REPLICATE_RESEND_GRACE_SECONDS = 15

-- How long after an answered replicate the server answers another: a fifteen-minute
-- throttle for the whole account, across its characters and realms. A request inside it
-- is ignored, not refused (see allowanceWait).
local REPLICATE_ALLOWANCE_SECONDS = 900

-- The park's fallback, as the owned-list asker's: the ready edge may never come, so a
-- parked request re-reads the gate every GATE_RECHECK_SECONDS, at most GATE_RECHECK_MAX
-- times a visit; past that the park waits on the edge and the answer deadline alone.
local GATE_RECHECK_SECONDS = 1
local GATE_RECHECK_MAX = 30

-- Hot-loop escape: the extract resolves this once per row.
local floor = math.floor

-- Identity and count cells are Postgres INT4; money cells stop at 2^53-1 (BIGINT through a
-- JSON number), the exact-integer range of a Lua double.
local INT4_MAX = 2147483647
local JS_SAFE_INTEGER_MAX = 9007199254740991

local function boundedInteger(value, minimum, maximum)
    if type(value) ~= "number" then return nil end
    local number = value
    if not number or number ~= number then return nil end
    if number < minimum or number > maximum then return nil end
    if number ~= floor(number) then return nil end
    return number
end

-- ── State ───────────────────────────────────────────────────────────────────

-- The visit in flight, or nil, so a settle is `visit = nil`; `generation` makes a
-- superseded timer stand down.
local visit = nil
local generation = 0

-- The private event frame (see the header), created once and reused.
local eventFrame = nil

-- Whether this lane heard AUCTION_HOUSE_SHOW with no close since: the lane's own reading,
-- beside Scanner.lua's IsAuctionHouseOpen, so a visit can tell it was sent away from an
-- auctioneer (houseSeenNow).
local houseOpen = false

-- The record keys the store took a sweep of this lane's under this session: unwritten
-- until the next reload or logout, since SavedVariables reach disk only then. A
-- withdrawal of this session's exports (InitReplicateScan's listener) empties it.
local unsavedKeys = {}

-- Whether requestMarket is sending this lane's own request, so the post-hook on
-- ReplicateItems tells another addon's request from ours (noteForeignRequest).
local sendingOwn = false

-- A whole-market request still owed its answer, or nil (noteAsked's shape: when it went
-- out and the market it asked). foreignAsked is another addon's, whose answer spends the
-- account's allowance as ours does (OnReplicateListUpdate). ownAsked is this lane's last,
-- kept past its visit: an answer that lands after the visit gave up spends the allowance
-- all the same. Either one's answer is its own market's listing, whichever house is open
-- when it lands (otherMarketWait). Both are saved in the scanner section (saveAsked), since
-- a request and its answer outlive a /reload; askedRestored says they were read back.
local foreignAsked = nil
local ownAsked = nil
local askedRestored = false

-- Whether that post-hook is installed (InitReplicateScan, once a session).
local replicateHooked = false

-- Whether a visit whose lane moved is being begun again (beginAgain), so it happens once.
local restart = { running = false }

-- Whether this session has said why an automatic scan priced nothing (sayUnpriced).
local saidUnpriced = false

-- ── Reading the client without trusting it ──────────────────────────────────

-- The editions this lane may serve (a conjunct: the generation read decides whether this
-- realm runs the modern house): forever and retail (modern house only) and mists (both
-- houses ship; a realm on the legacy house is the crawl's). Other editions never load
-- this file.
local LANE_VERSIONS = { forever = true, retail = true, mists = true }

-- Whether this client has this lane: the one place it is decided (Scanner.lua asks through
-- BBB:ReplicateLaneSupported). The edition, through the version accessor (Constants
-- re-reads the interface number until the client answers), and the house, through
-- BBB:AuctionGeneration(), the sole discriminator. Only a positive "modern" opens the lane:
-- a whole-market request spends the account's allowance whether or not the house answers.
local function replicateLaneSupported()
    local f = BBB.GetGameVersion
    if type(f) ~= "function" then return false end
    local ok, version = pcall(f, BBB)
    if not ok or not LANE_VERSIONS[version] then return false end
    -- Retail only on its own positive reading in a region it is priced in: a WoW Forever
    -- client whose build is unread reads `retail` too.
    if version == "retail" then
        local own = BBB.RetailOwnScanMarket
        if type(own) ~= "function" then return false end
        local read, market = pcall(own, BBB)
        if not read or market ~= true then return false end
    end
    -- `ladder`, not `generation`, which is this file's visit counter.
    local ladder = BBB.AuctionGeneration
    if type(ladder) ~= "function" then return false end
    local read, verdict = pcall(ladder, BBB)
    return read and verdict == "modern"
end

-- The C_AuctionHouse member named, or nil. Two steps: indexing an absent namespace raises
-- before any caller's pcall.
local function houseCall(member)
    local house = rawget(_G, "C_AuctionHouse")
    if type(house) ~= "table" then return nil end
    local read, value = pcall(function() return house[member] end)
    if not read or type(value) ~= "function" then return nil end
    return value
end

-- Whether this client is Retail or WoW Forever, the two clients addon updates reach.
local function retailOrForever()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

local function onForever()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and version == "forever"
end

-- This client's answer deadline, in seconds.
local function answerDeadline()
    return retailOrForever() and MODERN_ANSWER_DEADLINE_SECONDS or ANSWER_DEADLINE_SECONDS
end

-- Is the throttled message system open? true, false, or nil ("will not say"), which the
-- caller treats as open: an unreadable gate is not a busy server, and refusing on it would
-- close this client's only scan lane.
local function throttleReady()
    local f = houseCall("IsThrottledMessageSystemReady")
    if not f then return nil end
    local ok, ready = pcall(f)
    if not ok then return nil end
    return ready and true or false
end

-- Whether `method` answers exactly true; absent or raising is false.
local function answersTrue(method, ...)
    local f = BBB[method]
    if type(f) ~= "function" then return false end
    local ok, answer = pcall(f, BBB, ...)
    return ok and answer == true
end

-- Whether a sweep of the open auction house is banked as a neutral goblin house's own
-- market, `<Realm>-Neutral`: WoW Forever only, on the scanner's positive reading
-- (IsNeutralAuctionHouse), with the player's own faction readable, the desktop app's
-- capability (HelperNeutralHouseScans), and a market whose sweeps are uploaded rather
-- than kept on this computer (ScanStore.lua's localStoreOnly refuses the key).
local function neutralHouseKeyed()
    if not replicateLaneSupported() then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if not ok or version ~= "forever" then return false end
    if not answersTrue("IsNeutralAuctionHouse") then return false end
    if not answersTrue("HelperNeutralHouseScans") then return false end
    local faction = BBB.ClientCall(BBB.GetUploadFaction, BBB)
    if faction ~= "Alliance" and faction ~= "Horde" then return false end
    if answersTrue("IsStandalone") then return false end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" or answersTrue("LocalSweepOnlyMarket", region)
        or answersTrue("SweepKeptHere", region)
    then
        return false
    end
    return true
end

-- The house tag a visit carries to its store: "Neutral", or nil for the player's faction.
-- A visit whose rows are kept here (`dest`, sweepDestination) keys no goblin house.
local function houseTag(dest)
    if dest ~= "kept" and neutralHouseKeyed() then return "Neutral" end
    return nil
end

-- Where a visit's rows may go, decided when it begins and confirmed at its first send: "export"
-- under market consent, "kept" on a WoW Forever install whose market lane the desktop app
-- withholds (the local store alone, marked; BBB:SweepKeptHere), "local" for the player's own
-- sweep on this computer (Retail, a market only that sweep prices, a standalone install),
-- which stays local whatever policy lands before the write, nil where no sweep may go out.
local function sweepDestination(region)
    if answersTrue("ScanCollectionAllowed", region) then return "export" end
    if answersTrue("SweepKeptHere", region) then return "kept" end
    if answersTrue("ScanSweepAllowed", region) then return "local" end
    return nil
end

-- The market key exactly false in the desktop app's policy: a revocation.
local function marketRevoked()
    local ok, off = pcall(function()
        local p = rawget(BBB, "appInfo")
        return type(p) == "table" and p.marketCollectionEnabled == false
    end)
    return ok and off == true
end

-- Whether the lane still admits what `current` reads: never across a revocation that landed
-- after the visit began (one in force since it began shaped it for this computer, whose store
-- a revocation keeps), and an export visit only under market consent. Asked when the answer
-- arrives, at every policy change while it is read (BBB:ReplicateLaneMoved) and at the write;
-- a visit that once fails is spoiled and writes neither store.
local function laneHolds(current)
    if current.spoiled then return false end
    -- A visit the ruleset reset re-keyed away (ResetReplicateVisitRegion) ends on settle's
    -- own "ruleset" path.
    if current.region == nil then return true end
    local holds = not marketRevoked() or current.underRevocation == true
    if holds and current.dest == "export" then
        holds = answersTrue("ScanCollectionAllowed", current.region)
    end
    if not holds then current.spoiled = true end
    return holds
end

-- Scanner.lua's reading of the open house ("faction", "neutral", or nil for none open or
-- one that cannot be told). With the tag it names the house a visit's request went to: a
-- house that cannot be told shares the faction house's tag.
local function houseKind()
    local read = shared.houseKind
    if type(read) ~= "function" then return nil end
    local ok, kind = pcall(read)
    return ok and kind or nil
end

-- The market key the visit in flight banks under, or nil; pcall'd, since the realm and
-- region APIs can raise and a diagnostic may never stop a scan.
local function recordKey()
    local keyed, key = pcall(function()
        local region = BBB:GetUploadRegionKey()
        if not region then return nil end
        -- GetRealmKey spells an unreadable faction "Neutral", the goblin market's key.
        local faction = BBB:GetUploadFaction()
        if faction ~= "Alliance" and faction ~= "Horde" then return nil end
        if visit and visit.house == "Neutral" then
            local realm = BBB:GetUploadRealmName()
            return realm and (region .. "/" .. realm .. "-Neutral") or nil
        end
        -- With no upload realm named, the key the own scan is stored under (ScanStore.lua
        -- OwnScanKey) where the realm ladder answers one.
        if type(BBB.OwnScanRealm) == "function" and type(BBB.OwnScanKey) == "function"
            and not BBB:GetUploadRealmName() then
            local own = BBB:OwnScanKey(region)
            if own then return own end
        end
        -- Where IdentityRepair.lua loads, no realm known keys no visit: GetRealmKey would
        -- answer the placeholder.
        if type(BBB.KnownRealmKey) == "function" then
            local known = BBB:KnownRealmKey()
            return known and (region .. "/" .. known) or nil
        end
        return region .. "/" .. BBB:GetRealmKey()
    end)
    return keyed and key or nil
end

-- The durable visit record (scanner.lastVisit), as Scanner.lua writes it: shared fields
-- are spelled the same so one reader serves both lanes; `lane`, `listingsSeen`,
-- `unresolved`, `unresolvedItemIds`, `loadRefusedItems` and a variant visit's
-- `variantRows`, `variantGaps` and `variantUnread` are this lane's. Not read by the
-- desktop.
local function beginVisitRecord()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    local record = {
        lane = "replicate",
        visitStartedAt = BBB:ServerNow(),
        -- Stamped by OnReplicateAuctionHouseClosed; nil while the house is open.
        ahClosedAt = nil,
        key = recordKey(),
        listingsSeen = nil,
        rowsBanked = nil,
        unresolved = nil,
        stopReason = nil,
        addonVersion = BBB.version,
    }
    -- Another addon's answer takes the last visit's place only once it settles
    -- (settleRecord): one that keeps nothing leaves the last verdict standing.
    if visit and visit.foreign then
        record.origin = "foreign"
    else
        scanner.lastVisit = record
    end
    return record
end

local function noteVisit(field, value)
    local record = visit and visit.record
    if record then record[field] = value end
end

-- Whether the client's own modern house frame is shown: the reading for a scanner wired
-- after the house opened, which heard no AUCTION_HOUSE_SHOW.
local function houseFrameShown()
    local frame = rawget(_G, "AuctionHouseFrame")
    if type(frame) ~= "table" then return false end
    local read, isShown = pcall(function() return frame.IsShown end)
    if not read or type(isShown) ~= "function" then return false end
    local ok, shown = pcall(isShown, frame)
    return ok and BBB.PlainValue(shown) and true or false
end

-- Whether the client says the player is at an auctioneer, whatever draws the house: the
-- reading where another addon keeps AuctionHouseFrame hidden or unloaded. Either the
-- namespace or the enum member may be absent.
local function atAuctioneer()
    local read, f, kind = pcall(function()
        local manager, enum = rawget(_G, "C_PlayerInteractionManager"), rawget(_G, "Enum")
        local kinds = type(enum) == "table" and enum.PlayerInteractionType or nil
        return type(manager) == "table" and manager.IsInteractingWithNpcOfType or nil,
            type(kinds) == "table" and kinds.Auctioneer or nil
    end)
    if not read or type(f) ~= "function" or kind == nil then return false end
    local ok, answer = pcall(f, kind)
    return ok and answer == true
end

-- Whether an auction house is known open, by this lane's reading, the scanner's, the
-- house frame or the auctioneer interaction. A visit that has not met one opens no
-- record and keeps the last real visit's until the house is seen (noteHouseSeen).
local function houseSeenNow()
    if houseOpen then return true end
    local f = BBB.IsAuctionHouseOpen
    if type(f) == "function" then
        local ok, open = pcall(f, BBB)
        if ok and open == true then return true end
    end
    return houseFrameShown() or atAuctioneer()
end

-- Scanner.lua's IsUnidentifiedAuctionHouse reads an opening it did not hear through this.
shared.houseSeenNow = houseSeenNow

-- The visit in flight met the auction house (its opening, or an answer): its record
-- opens now.
local function noteHouseSeen()
    if not visit or visit.houseSeen then return end
    visit.houseSeen = true
    visit.record = beginVisitRecord()
end

-- The scanner section, which holds lastReplicateAt: the account's last answered request,
-- on the server clock.
local function scannerSection()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    return scanner
end

-- How long ago a stamp was taken, or nil for an unreadable stamp or clock, or one in the
-- future.
local function stampAge(stamp, now)
    local last = tonumber(stamp)
    if not last or type(now) ~= "number" or last ~= last or now ~= now then return nil end
    local age = now - last
    if age < 0 then return nil end
    return age
end

-- The age of the account's last answered request, or nil when no stamp can be read. A
-- per-character table an earlier build kept (lastReplicateBy) still counts, by its newest
-- stamp, until the next answer replaces it (stampAllowance): any character's answer spent
-- the account's allowance.
local function lastAnswerAge(scanner, now)
    local age = stampAge(scanner.lastReplicateAt, now)
    local stamps = scanner.lastReplicateBy
    if type(stamps) == "table" then
        for _, stamp in pairs(stamps) do
            local each = stampAge(stamp, now)
            if each and (not age or each < age) then age = each end
        end
    end
    return age
end

-- Seconds until the allowance the account's last answer spent refills, or nil when a
-- request would be answered or that cannot be told (the permissive reading; the answer
-- deadline bounds the rest).
local function allowanceWait()
    local scanner = scannerSection()
    if not scanner then return nil end
    local age = lastAnswerAge(scanner, BBB:ServerNow())
    if not age or age >= REPLICATE_ALLOWANCE_SECONDS then return nil end
    return REPLICATE_ALLOWANCE_SECONDS - age
end

-- Stamp the account's answered request, which supersedes every stamp an earlier build
-- kept per character. `foreign` marks another addon's answer, which spends the allowance
-- too but opens the window over no verdict of this lane's (ReplicateWindowForeign); it is
-- saved beside the stamp, so a reload inside the window keeps it. `at` is the instant
-- stamped, now unless the caller names the request the answer belongs to.
local function stampAllowance(foreign, at)
    local scanner = scannerSection()
    if not scanner then return end
    local now = at or BBB:ServerNow()
    if type(now) ~= "number" or now ~= now then return end
    scanner.lastReplicateAt = now
    scanner.lastReplicateBy = nil
    scanner.lastReplicateForeign = foreign and true or nil
end

-- A foreign visit's record becomes the last visit once its answer stored, or once a
-- player's press adopted the visit (StartReplicateScan), dated closed where the house
-- closed under it. Every foreign ending is announced here, after the visit has gone and
-- its record is placed: one that stored nothing nobody asked about reports nowhere else,
-- and the surfaces drew it running.
local function settleRecord(current, stored)
    if not current.foreign then return end
    local record = current.record
    local scanner = (stored or current.manual) and record and scannerSection()
    if scanner then
        if not houseOpen and record.ahClosedAt == nil then record.ahClosedAt = BBB:ServerNow() end
        scanner.lastVisit = record
    end
    if type(BBB.OnScanStateChanged) == "function" then pcall(BBB.OnScanStateChanged, BBB) end
end

-- debugprofilestop's reading in ms, or nil where the client has none.
local function profileNow()
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    return ok and type(BBB.PlainValue(now)) == "number" and now or nil
end

-- Note one piece of the visit's work begun at `startedAt` for /bbb perf: the longest,
-- and with `pack` the time spent packing. A turn that goes on to the store also leaves its
-- start on `visit.turnStartedAt`, so the settle weighs the whole turn, the store included.
local function noteWork(startedAt, pack)
    local now = startedAt and visit and profileNow()
    if not now then return end
    local spent = now - startedAt
    if spent > (visit.worstTurnMs or 0) then visit.worstTurnMs = spent end
    if pack then visit.packMs = (visit.packMs or 0) + spent end
end

-- Tell surfaces this lane's state moved (Scanner.lua's hook), a visit's start and every
-- progress turn included, so the dock does not sit on "waiting" through a long read. A
-- raising listener costs only its pcall.
local function notifyScanState()
    if type(BBB.OnScanStateChanged) == "function" then
        pcall(BBB.OnScanStateChanged, BBB)
    end
end

-- Note a stored sweep as one a reload would save (unsavedKeys). On Retail and WoW Forever only
-- a sweep the upload took: a logout saves the rest, and nothing outside the game waits for it.
local function noteUnsaved(record, localOnly)
    if type(record.key) ~= "string" or (localOnly and BBB.FIRST_OPEN == true) then return end
    unsavedKeys[record.key] = true
end

-- ── A listing's variant (WoW Forever) ───────────────────────────────────────
--
-- Where the helper reads the packed rows' sixth cell, a row of an item the shipped suffix
-- table lists (ItemSuffixes.lua: the items BBB:ItemVersionKind answers "versions" for)
-- reads its link, and keeps the link's one bonus list id as the row's variant only where
-- that table names the same bonus list for that item. Any other row exports its five
-- cells, as before. Per row that is one table read; a listed item's row adds one link
-- call and its parse, inside the read's own turn bound.
-- A sweep kept on this computer that keeps its versions' prices (keepsVersions) reads the
-- same links into `visit.versions`: each version's cheapest buyout and its auctions, by item
-- id times VERSION_KEY plus the bonus list, and the items one listing of which could not be
-- told (`gone`), whose versions keep no price from this scan.
local variantRead = {}
local VERSION_KEY = 100000

-- The shipped table's item ids as a set, built at its first use, or nil where the client
-- carries no table (every client but WoW Forever). The table is static for a session.
function variantRead.items()
    local items = variantRead.listed
    if items ~= nil then return items or nil end
    items = false
    if type(BBB.ItemSuffixItemIds) == "function" then
        local ids = {}
        local ok, n = pcall(BBB.ItemSuffixItemIds, BBB, ids)
        if ok and type(n) == "number" and n > 0 then
            items = {}
            for i = 1, n do items[ids[i]] = true end
        end
    end
    variantRead.listed = items
    return items or nil
end

-- The client's link reader, or nil (absent, every row exports its five cells and a sweep kept
-- here keeps no version), and the one a pass hands extractRow: only on a visit that reads
-- variants.
function variantRead.reads()
    return houseCall("GetReplicateItemLink")
end

function variantRead.reader()
    return visit.variants and variantRead.reads() or nil
end

-- Whether a sweep kept on this computer keeps each version's price: where ScanVersions.lua
-- loads (WoW Forever) and no fresh delivery of the desktop app's prices the versions.
local function keepsVersions()
    if type(shared.keepVersions) ~= "function" then return false end
    local ok, held = pcall(BBB.FreshDeliveryHeld, BBB)
    return ok and held == false
end

-- The one bonus list `link` names for `itemID`, where the shipped table names the same
-- one for that item, else nil.
function variantRead.confirmed(itemID, link)
    local id, bonus = BBB.Containers.LinkVersionOf(link)
    if id ~= itemID or not bonus or bonus < 1 then return nil end
    local suffix = BBB:ItemSuffixOfBonus(bonus)
    if suffix and BBB:ItemSuffixBonus(itemID, suffix) == bonus then return bonus end
    return nil
end

-- Row `index`'s variant, or nil. A link the client answers nil for (its item data not
-- loaded although the row's was) is counted and never queued: the row is banked whole
-- with five cells, so a variant never costs the export its completeness.
function variantRead.of(index, itemID, linkAt)
    if not visit.variants[itemID] then return nil end
    local ok, link = pcall(linkAt, index)
    if ok and link == nil then
        visit.variantGaps = visit.variantGaps + 1
        return nil
    end
    local read, bonus = false, nil
    if ok then read, bonus = pcall(variantRead.confirmed, itemID, link) end
    if read and bonus then
        visit.variantRows = visit.variantRows + 1
        return bonus
    end
    visit.variantUnread = visit.variantUnread + 1
    return nil
end

-- File one kept listing under the version its link names, `unit` its buyout each (0 for a bid
-- alone, which prices nothing). A link that cannot be told could be any version's; one naming
-- no version is a plain piece's, and one naming a version the table does not hold is no other
-- version's.
function variantRead.file(itemID, unit, link)
    local versions = visit.versions
    local ok, id, bonus = pcall(BBB.Containers.LinkVersionOf, link)
    if not ok or id ~= itemID then
        visit.variantUnread = visit.variantUnread + 1
        versions.gone[itemID] = true
        return
    end
    if bonus == 0 then return end
    local suffix = BBB:ItemSuffixOfBonus(bonus)
    if not suffix or BBB:ItemSuffixBonus(itemID, suffix) ~= bonus then
        visit.variantUnread = visit.variantUnread + 1
        return
    end
    visit.variantRows = visit.variantRows + 1
    if unit < 1 then return end
    local key = itemID * VERSION_KEY + bonus
    local held = versions.units[key]
    if held == nil or unit < held then versions.units[key] = unit end
    versions.counts[key] = (versions.counts[key] or 0) + 1
end

-- ── The extract ─────────────────────────────────────────────────────────────

-- The readers a pass takes its rows through: GetReplicateItemInfo, and the time left where the
-- visit writes an export, which alone carries it.
local function rowReaders()
    return houseCall("GetReplicateItemInfo"),
        not visit.keptHere and houseCall("GetReplicateItemTimeLeft") or nil
end

-- Whether a listing whose item is not loaded carries its figures: the client gives the count,
-- the buyout and the bid before the item's data, and a real listing has one of the two.
local function figured(count, buyoutPrice, minBid)
    return type(count) == "number" and count >= 1
        and ((type(buyoutPrice) == "number" and buyoutPrice > 0)
            or (type(minBid) == "number" and minBid > 0))
end

-- One replicate row as the export tuple, or nil. GetReplicateItemInfo answers eighteen
-- values positionally:
--   1 name            7 levelType      13 bidderFullName
--   2 texture         8 minBid         14 owner
--   3 count           9 minIncrement   15 ownerFullName
--   4 qualityID      10 buyoutPrice    16 saleStatus
--   5 usable         11 bidAmount      17 itemID
--   6 level          12 highBidder     18 hasAllInfo
-- Five are used, each held to a bounded integer before division. Answers `row, resolved,
-- itemID, unnamed`: `resolved` is false when the client has the auction but not the item
-- (queued for a bounded retry), and `unnamed` when it gave no item id (none, NaN, or zero
-- or below, the client's "no item"), so the listing could be any item's (keepWholeItems);
-- an id past the protocol's range still names an item no export carries. A fifth,
-- `loading`, is true when the row waits on the client (no reader, a raise, or the item
-- not loaded yet) rather than answering cells out of contract. The caller resolves
-- `info`, `timeLeftAt` and, on a variant visit, `linkAt` once per pass; a banked row
-- reads its link only once it resolves, so a queued row reads none. A visit that writes no
-- export takes a listing by its figures whether its item is loaded or not (`figured`), and
-- only a listed item's link still waits for the load (variantRead.wait).
local function extractRow(index, info, timeLeftAt, linkAt)
    if not info then return nil, false, nil, true, true end
    local ok, _, _, count, _, _, _, _, minBid, _, buyoutPrice, _, _, _, _, _, _,
        itemID, hasAllInfo = pcall(info, index)
    if not ok then return nil, false, nil, true, true end
    local unnamed = type(itemID) ~= "number" or itemID ~= itemID or itemID <= 0
    -- hasAllInfo false: the item is not cached, and an exported row is not trustworthy until
    -- it is. Queued, not guessed.
    itemID = boundedInteger(itemID, 1, INT4_MAX)
    local unloaded = hasAllInfo == false
    if unloaded and not (visit.keptHere and itemID and figured(count, buyoutPrice, minBid)) then
        return nil, false, itemID, unnamed, true
    end
    count = boundedInteger(count, 1, INT4_MAX)
    if not itemID then return nil, false, nil, unnamed end
    if not count then return nil, false, itemID end
    buyoutPrice = boundedInteger(buyoutPrice, 0, JS_SAFE_INTEGER_MAX)
    minBid = boundedInteger(minBid, 0, JS_SAFE_INTEGER_MAX)
    if not buyoutPrice or not minBid then return nil, false, itemID end
    -- Per-unit money cells, as Scanner.lua's extract computes them (the ingest multiplies
    -- the third back by the quantity). A bid-only listing is kept at unitBuyout 0, unlike
    -- the legacy extract: it is still market depth, and on Forever companion scans are the
    -- canonical feed. A zero therefore means "no buyout worth a copper per unit", never
    -- "free". Bounding the total before dividing keeps unitBuyout * count safe.
    local unitBuyout = floor(buyoutPrice / count)
    local timeLeft = nil
    if timeLeftAt then
        local read, band = pcall(timeLeftAt, index)
        timeLeft = read and band or nil
    end
    -- The protocol's 1..4 band through ScanStore.lua's clamp: a 0 would fail the upload.
    local band = records.timeLeftBand
    local row = {
        itemID,
        count,
        unitBuyout,
        floor(minBid / count),
        band and band(timeLeft) or 1,
    }
    if visit.versions then
        if linkAt and visit.variants[itemID] then
            local read, link = false, nil
            if not unloaded then read, link = pcall(linkAt, index) end
            if read and link ~= nil then
                variantRead.file(itemID, unitBuyout, link)
            else
                variantRead.wait(index, itemID, unitBuyout)
            end
        elseif unloaded and not visit.metUnloaded[itemID] then
            visit.metUnloaded[itemID] = true
            visit.loadLater[#visit.loadLater + 1] = itemID
        end
        return row, true, itemID
    end
    -- Written only when there is one: on the client's interpreter even a nil stored at a
    -- sixth key grows the row's table, and every banked row is held until the store.
    local variant = linkAt and variantRead.of(index, itemID, linkAt)
    if variant then row[6] = variant end
    return row, true, itemID
end

-- Bank one extracted row, keeping the per-item count and the price map in the same pass.
-- The price is noted first, even for a row the export will not carry: the replicate is
-- in the client's order, so any slice's minimum is no item's cheapest buyout.
local function bankRow(row)
    local itemID, unit = row[1], row[3]
    -- Only a positive unit price is a price (a bid-only row prices nothing).
    if unit > 0 then
        local held = visit.priceMap[itemID]
        if held == nil or unit < held then visit.priceMap[itemID] = unit end
    end
    local rows = visit.rows
    -- The ceiling is noticed here, the one site every banked row passes (the retry banks
    -- rows queued before the cap was reached), before the append, so a market that
    -- exactly fills the cap stays whole. Where the export is whole items (keepWholeItems)
    -- every row past it is still held, for the choice and the store's level pass, which
    -- reads every held row; elsewhere the export is the prefix. visit.rowCap is set by
    -- beginVisit, or by readMarket for a visit that writes no export, so a nil raises
    -- rather than banking.
    if #rows >= visit.rowCap then
        visit.truncated = true
        if not visit.wholeItems then return end
    elseif visit.packer and not visit.packLater then
        -- Packed as banked when the helper reads packed, so an export of these rows takes
        -- finished chunks; any other export is packed when it is chosen. A read finished
        -- at the close banks unpacked, and packCatchUp packs those rows in bounded turns.
        visit.packer:add(row[1], row[2], row[3], row[4], row[5], row[6])
    end
    rows[#rows + 1] = row
    local count = visit.itemRows[itemID]
    if not count then
        visit.itemOrder[#visit.itemOrder + 1] = itemID
        visit.uniqueCount = visit.uniqueCount + 1
        count = 0
    end
    visit.itemRows[itemID] = count + 1
end

-- ── The sweep's garbage, given back ─────────────────────────────────────────
-- A sweep this large leaves its rows and the strings it packed them through as garbage the
-- client's own collector reaches only minutes later. Once one settles on WoW Forever and
-- the store's level pass has let its rows go, the collector is stepped a slice a frame,
-- never in combat, until two cycles finish or its time runs out: the first ends the cycle
-- under way, the second takes what the sweep left. It frees memory and decides nothing.
BBB.SCAN_COLLECT_MIN_ROWS = BBB.SCAN_COLLECT_MIN_ROWS or 60000
local collect = { SLICE_MS = 2, STEP_KB = 64, STEPS_MAX = 256, CYCLES = 2, SECONDS = 10,
    WAIT_SECONDS = 300, gen = 0, run = nil }

function collect.clock()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) ~= "number" or now ~= now then return nil end
    return now
end

-- A fight, or a client that will not say: anything but a plain false.
function collect.fighting()
    local combat = rawget(_G, "InCombatLockdown")
    if type(combat) ~= "function" then return false end
    local ok, fighting = pcall(combat)
    return (not ok) or BBB.PlainValue(fighting) ~= false
end

function collect.next(gen)
    if not BBB.ClientAfter(0, function() collect.turn(gen) end) then collect.run = nil end
end

-- One frame's slice: steps until SLICE_MS is spent (one step where no profiling clock
-- reads, STEPS_MAX where it never moves). While the store's level pass still reads the rows
-- nothing they hold is garbage, so the steps wait for it (WAIT_SECONDS at most), and their
-- own time starts at the first. The run ends on its last cycle, its time, a fight, or a
-- collector the client refuses.
function collect.turn(gen)
    local run = collect.run
    if gen ~= collect.gen or run == nil then return end
    local now = collect.clock()
    local step = rawget(_G, "collectgarbage")
    if now == nil or collect.fighting() or type(step) ~= "function" then
        collect.run = nil
        return
    end
    if run.startedAt == nil then
        if type(records.levelPassPending) == "function" and records.levelPassPending() then
            if now - run.armedAt >= collect.WAIT_SECONDS then
                collect.run = nil
                return
            end
            return collect.next(gen)
        end
        run.startedAt = now
    elseif now - run.startedAt >= collect.SECONDS then
        collect.run = nil
        return
    end
    local startedAt = profileNow()
    for _ = 1, collect.STEPS_MAX do
        local ok, finished = pcall(step, "step", collect.STEP_KB)
        if not ok then
            collect.run = nil
            return
        end
        if finished then
            run.cycles = run.cycles + 1
            if run.cycles >= collect.CYCLES then
                collect.run = nil
                return
            end
        end
        local at = startedAt and profileNow()
        if not at or at - startedAt >= collect.SLICE_MS then break end
    end
    collect.next(gen)
end

-- After a settled visit that held `rows` rows; a run already going starts again.
function collect.start(rows)
    if rows < BBB.StoredBound(BBB.SCAN_COLLECT_MIN_ROWS, 60000) or collect.fighting()
        or type(rawget(_G, "collectgarbage")) ~= "function" then
        return
    end
    local now = collect.clock()
    if now == nil then return end
    collect.gen = collect.gen + 1
    collect.run = { armedAt = now, cycles = 0 }
    collect.next(collect.gen)
end

-- ── The items a scan met unloaded ───────────────────────────────────────────
-- A scan kept on this computer waits for no item's data, and what a merchant pays is part of
-- that data: Watch's Deals and the Market's judge loaded items alone. So the game is asked for
-- the items a scan met unloaded once it is over, and for the last scan's while the next is held
-- back for the player's rest: a few a tick, never in a fight.
BBB.SCAN_LOADS_PER_TICK = BBB.SCAN_LOADS_PER_TICK or 40
local late = { TICK_SECONDS = 0.2, FIGHT_SECONDS = 5, READS_PER_TICK = 400, gen = 0 }

function late.call(name)
    local ok, fn = pcall(function() return _G.C_Item[name] end)
    return ok and type(fn) == "function" and fn or nil
end

function late.next(gen, ids, at, pause)
    BBB.ClientAfter(pause or late.TICK_SECONDS, function()
        if gen ~= late.gen then return end
        if collect.fighting() then return late.next(gen, ids, at, late.FIGHT_SECONDS) end
        local load, held = late.call("RequestLoadItemDataByID"), late.call("IsItemDataCachedByID")
        if load == nil then return end
        local left = math.max(1, floor(BBB.StoredBound(BBB.SCAN_LOADS_PER_TICK, 40)))
        local stop = math.min(#ids, at + late.READS_PER_TICK - 1)
        while at <= stop and left > 0 do
            local ok, loaded = false, nil
            if held then ok, loaded = pcall(held, ids[at]) end
            if not ok or BBB.PlainValue(loaded) ~= true then
                pcall(load, ids[at])
                left = left - 1
            end
            at = at + 1
        end
        if at <= #ids then late.next(gen, ids, at) end
    end)
end

function late.start(ids)
    if #ids == 0 then return end
    late.gen = late.gen + 1
    late.next(late.gen, ids, 1)
end

function late.startHeld()
    late.start(shared.openScanItems())
end

-- ── Settling ────────────────────────────────────────────────────────────────

-- How many unresolved items a visit record names. A diagnostic on the SavedVariables
-- file, never a second copy of the market.
local UNRESOLVED_ITEM_IDS_MAX = 10

-- The items behind a visit's missing rows, for its record: those the client refused to
-- load first, then every other queued item in read order, each once, at most
-- UNRESOLVED_ITEM_IDS_MAX.
local function unresolvedItemIds(current)
    local ids, named = {}, {}
    local function add(itemID)
        if itemID and not named[itemID] and #ids < UNRESOLVED_ITEM_IDS_MAX then
            named[itemID] = true
            ids[#ids + 1] = itemID
        end
    end
    for i = 1, #current.refusedItems do add(current.refusedItems[i]) end
    for i = 1, #current.pending do
        local entry = current.pending[i]
        if not (entry.done or entry.link) then add(entry.itemID) end
    end
    return ids
end

-- The export ceiling through the seam (ScanStore.lua's scanMaxRows), so both lanes cap alike.
local function maxRows()
    return records.maxRows()
end

-- The most rows an unbounded read (completeReadNow, or a refused timer) takes in its one
-- frame. The client is frozen for that frame, so this bounds the freeze, not the house:
-- the rest stays unread.
local UNBOUNDED_READ_ROWS_MAX = 250000

-- The bounds a visit opened now reads under (BBB._introspect.ReplicateRowBounds): the export
-- cap an uploading visit writes under (one that writes no export takes none: readMarket);
-- the rows it holds, nil on the feed edition, where every listing read is held; what an
-- unbounded read takes past the cap; and what it takes in all. Whole numbers or nil.
if type(BBB._seams) == "table" then
    BBB._seams.ReplicateRowBounds = function()
        local rowCap = maxRows()
        return { rowCap = rowCap, holdCap = not records.sweepIsFeed() and rowCap or nil,
            tailRows = floor(rowCap / 4), unboundedReadRows = UNBOUNDED_READ_ROWS_MAX }
    end
end

-- An incomplete visit's export where the sweep is the edition's feed (WoW Forever): only
-- items whose every listing the visit holds, since the site publishes each item a large
-- incomplete sweep carries from the rows it carries and keeps its last price for an item
-- the sweep left out. Items are taken in the order the visit first held them while the
-- total stays within the cap, and one that would overflow it is skipped while the walk
-- goes on; an item with a listing refused or never answered is left out. A listing never
-- read, or one whose item the client never named, could belong to any item, so such a
-- visit keeps nothing. Leaves `current.rows` whole (the store's level pass reads every
-- held row) and recounts its items. Answers the export's rows in banked order (`current.rows`
-- itself where none went, else a new array; none for `factsOnly`, a visit that writes no
-- export), how many they are, and whether the visit vouched (read every listing, each
-- named), so the choice was made from the whole market.
local function keepWholeItems(current, factsOnly)
    local partial = current.partialItems
    -- A raise leaves the cursor past the listing it raised on, the last one included.
    local vouched = not current.readRaised and not current.listUnproven
        and not (current.readCursor and current.readCursor <= current.readLast)
    for i = 1, #current.refusedItems do partial[current.refusedItems[i]] = true end
    for i = 1, #current.pending do
        local entry = current.pending[i]
        if not (entry.done or entry.link) then
            if entry.itemID then
                partial[entry.itemID] = true
            elseif entry.unnamed then
                vouched = false
            end
        end
    end
    local admitted, total, unique = {}, 0, 0
    if vouched then
        local order, counts, cap = current.itemOrder, current.itemRows, current.rowCap
        for i = 1, #order do
            local itemID = order[i]
            local count = counts[itemID]
            if not partial[itemID] and total + count <= cap then
                admitted[itemID] = true
                total = total + count
                unique = unique + 1
            end
        end
    end
    current.uniqueCount = unique
    if factsOnly then return nil, total, vouched end
    local rows = current.rows
    local held = #rows
    if total == held then return rows, total, vouched end
    local kept, n = {}, 0
    for i = 1, held do
        local row = rows[i]
        if admitted[row[1]] then
            n = n + 1
            kept[n] = row
        end
    end
    return kept, n, vouched
end

-- The visit's price map as the store may publish it, whether it is whole (every listing
-- read, none unnamed, the read never raised), and how many items it withholds. A listing
-- never read could be any item's cheapest, so a read that stopped short, or a queued
-- listing with no item id, withholds every price. Otherwise an item with a listing still
-- queued or refused prices nothing, under the cap or past it, and every other item keeps
-- its price, which bankRow notes before the cap.
local function publishablePrices(current)
    if current.tailUnread or current.readRaised or current.listUnproven
        or (current.readCursor or 0) <= (current.readLast or -1)
    then
        return {}, false, 0
    end
    local map, gone, withheld = current.priceMap, {}, 0
    local function drop(itemID)
        map[itemID] = nil
        if not gone[itemID] then
            gone[itemID] = true
            withheld = withheld + 1
        end
    end
    for i = 1, #current.refusedItems do drop(current.refusedItems[i]) end
    for i = 1, #current.pending do
        local entry = current.pending[i]
        if not (entry.done or entry.link) then
            if entry.itemID then
                drop(entry.itemID)
            elseif entry.unnamed then
                return {}, false, 0
            else
                -- An id no item carries undercuts none, and is still a listing left unread.
                withheld = withheld + 1
            end
        end
    end
    return map, true, withheld
end

-- End the visit. `complete` says the lane holds the whole advertised market; `stopReason`
-- names the settling site:
--   "replicate-complete"    every advertised row was read
--   "replicate-empty"       the answer advertised no listing: nothing was read, which is
--                           no whole market (an empty or not-ready house)
--   "replicate-row-cap"     the market holds more rows than the export ceiling, settled
--                           incomplete: on WoW Forever the export is the whole items that
--                           fit (keepWholeItems), which the site publishes, keeping its
--                           last price for the rest; elsewhere it is the prefix the cap
--                           admits, a quarantined observation
--   "replicate-unresolved"  the retry bound was spent with rows still unreadable, or
--                           the list's end was never proven (listEnd, `listUnproven`)
--   "replicate-timeout"     the server said nothing inside the answer deadline
--   "throttle-dropped"      the same deadline, after a dropped throttled message was
--                           reported while our request was outstanding
--   "replicate-refused"     the client raised on the request itself
--   "no-replicate-api"      the client publishes no ReplicateItems
--   "no-consent"            the gate had closed by the write
--   "neutral-house"         a parked request would have gone out at a goblin house this
--                           lane does not key (requestMarket)
--   "unidentified-house"    a parked request would have gone out at a WoW Forever house
--                           the reading cannot name (requestMarket)
--   "unidentified-answer"   the answer belongs to a request whose own reading was not the
--                           faction house's, so it is not banked under the faction key
--   "ah-closed"             a request parked on the throttle met the gate's reopening
--                           after the house was seen to close, so it was never sent
--   "allowance-spent"       an answer spent the allowance before the visit's first
--                           request went out, or a request to another market was still
--                           owed its answer (requestMarket), so it was never sent
--   "ruleset"               the WoW Forever ruleset reading moved under the visit
--   "identity"              the realm or faction the store keys by could not be read
--                           (Retail and WoW Forever, identityRefused), so it was never sent
-- and, for a price-only visit (settlePrices), which publishes only a whole read:
--   "replicate-list-gone"   the client stopped answering the list it advertised before
--                           every row was read (the house closed and took it away)
--   "replicate-cut-short"   no further turn could run (a logout, a refused timer, a visit
--                           that replaced this one) before every row was read
-- A visit with no rows writes no export (the one on disk stands) but still leaves a
-- verdict, so a surface never shows its pre-scan sentence over a visit the player watched.
-- Answers the reason the visit ended on, which a refusal may have put in place of
-- `stopReason`, so a caller never needs the record (an unseen visit has none).
local settle
local readTurn
local settlePrices

-- Pack the banked rows the packer has not taken (a read finished at the close banks them
-- unpacked), one bounded turn unless `unbounded`; answers whether none is left.
local function packCatchUp(unbounded)
    local packer, rows = visit.packer, visit.choice and visit.choice[3] or visit.rows
    local last = math.min(#rows, visit.rowCap)
    local done = packer:count()
    local rowBudget = 4 * math.max(1, BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500))
    local budgetMs = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then clock = nil end
    local startedAt = clock and clock()
    local processed = 0
    while done < last do
        if not unbounded then
            if processed >= rowBudget then return false end
            if clock and processed > 0 and processed % 2 == 0
                and clock() - startedAt >= budgetMs
            then
                return false
            end
        end
        done = done + 1
        processed = processed + 1
        local row = rows[done]
        packer:add(row[1], row[2], row[3], row[4], row[5], row[6])
    end
    return true
end

-- The settle a close's read owes once its rows are packed, a turn a frame; the logout
-- finishes it at once (OnReplicatePlayerLogout).
local function packTurn(forGeneration)
    if not visit or visit.generation ~= forGeneration or not visit.settleOwed then return end
    local startedAt = profileNow()
    local done = packCatchUp(false)
    noteWork(startedAt, true)
    if not done then
        if BBB.ClientAfter and BBB.ClientAfter(0, function() packTurn(forGeneration) end) then
            return
        end
        packCatchUp(true)
    end
    local owed = visit.settleOwed
    visit.settleOwed = nil
    visit.turnStartedAt = startedAt
    settle(owed[1], owed[2])
end

-- A typed scan whose visit the lane refused hears once that nothing was saved; a press
-- from the Scan tab (`shown`) is answered on the tab, and a visit ended before its first
-- send (`quiet`) says nothing.
local function sayNotSaved(current)
    if current.manual and not current.shown and not current.quiet then
        BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."))
    end
end

-- An automatic scan's ending is silent, with one exception on Retail and WoW Forever: where no
-- source prices the realm yet, the first that priced nothing says `text`, the sentence a
-- pressed scan's ending says, once a session and under the scan line's own chat switch.
local function sayUnpriced(current, text)
    if saidUnpriced or current.manual or current.foreign or not retailOrForever()
        or (shared.scanChatSwitchedOff and shared.scanChatSwitchedOff()) then
        return
    end
    local ok, priced = pcall(BBB.HasPrices, BBB)
    if not ok or priced ~= false then return end
    saidUnpriced = true
    BBB:Print(text)
end

-- End a visit the lane spoiled (laneHolds) as "no-consent": nothing it read is chosen,
-- packed or written. Under a revocation, a delete order, no record goes back into the
-- scanner section it clears.
local function settleSpoiled()
    local current = visit
    visit = nil
    generation = generation + 1
    if onForever() and not current.priceOnly then pcall(collect.start, #current.rows) end
    local read = current.priceOnly and (current.readCursor or 0) or current.listingsSeen
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = current.priceOnly and read or #current.rows
        record.unresolved = current.unresolved
        -- One that ended before it was sent (beginAgain) is no failed scan.
        record.stopReason = current.quiet and "lane-moved" or "no-consent"
    end
    if not current.quiet and (not current.foreign or current.manual) then
        records.settleEmpty(current.manual, "no-consent", read)
    end
    sayNotSaved(current)
    if not current.revoked then
        settleRecord(current, false)
        if current.quiet then notifyScanState() end
    elseif current.foreign then
        notifyScanState()
    end
    return "no-consent"
end

-- The house's count now, as a whole number, or nil where it cannot be read or is secret.
local function listCountNow()
    local count = houseCall("GetNumReplicateItems")
    if not count then return nil end
    local ok, n = pcall(count)
    n = ok and BBB.PlainValue(n) or nil
    n = type(n) == "number" and n or nil
    if not n or n ~= n or n < 0 or n >= 2 ^ 53 then return nil end
    return floor(n)
end

-- Whether the list a list event finds may still be the one the game held as `request` (a visit
-- of ours or another addon's noted request) went out, `before` its count then: the game keeps
-- the old list loaded until the new one comes, and an event names no list. Only while the gate
-- that request shut says it is unanswered: such an event is held back and asked about again a
-- second at a time, and once the gate is open the house has answered, whatever the list counts.
local function oldListStands(request)
    if (request.before or 0) < 1 or (not sendingOwn and throttleReady() ~= false)
        or listCountNow() ~= request.before then
        return false
    end
    if not request.heldBack then
        request.heldBack = BBB.ClientAfter and BBB.ClientAfter(GATE_RECHECK_SECONDS, function()
            request.heldBack = nil
            if (request == visit or request == foreignAsked) and not request.read then
                BBB:OnReplicateListUpdate()
            end
        end) or nil
    end
    return true
end

-- Whether the list read so far is the house's whole list, on WoW Forever (LIST_BATCH), asked at
-- the end of the read (readTurn) and again at every ending (settle): "more" where it grew and the
-- read may go on (`canWait`), "wait" where its end is not yet told from a pause between batches
-- and the read may wait, nil where it may end. The end is never proven (`listUnproven`) where the
-- list stands on a batch's edge and its count then fell or cannot be read, where it grew and the
-- read may not go on, and where an edge still stands after the waits.
local function listEnd(canWait)
    local seen = visit.listingsSeen
    -- An answer with no listing is the empty ending (settleRead), never a batch's edge.
    local onEdge = seen > 0 and seen % LIST_BATCH == 0
    local n = listCountNow()
    -- A count off a batch's edge closes on the last batch, so a list read to it is whole.
    if n == nil or n < seen then
        if onEdge then visit.listUnproven = true end
        return nil
    end
    if n > seen then
        if not canWait then
            visit.listUnproven = true
            return nil
        end
        visit.listingsSeen, visit.readLast = n, n - 1
        if visit.keptHere then visit.rowCap = n end
        visit.grew, visit.endChecks = true, 0
        noteVisit("listingsSeen", n)
        return "more"
    end
    if not onEdge and not visit.grew then return nil end
    local checks = visit.endChecks or 0
    if canWait and checks < (onEdge and LIST_SETTLE_CHECKS or 1) then
        visit.endChecks = checks + 1
        return "wait"
    end
    if onEdge then visit.listUnproven = true end
    return nil
end

-- Every ending of a WoW Forever read passes here before its export is chosen: the count is asked
-- again (listEnd), so a batch that landed while rows resolved is read on where turns may still
-- run, or the list is never called whole. Answers false where the read went on.
local function endStands()
    if not onForever() or not visit.read or not visit.readFinished or visit.choice
        or visit.tailUnread or visit.readRaised or visit.listUnproven or not visit.region then
        return true
    end
    local ending = listEnd(not (visit.readUnbounded or visit.packNow or visit.noTurns))
    if ending == nil then return true end
    -- The retry's armed pass is the read's no longer (armResolveTick).
    visit.readFinished, visit.resolveArm = false, (visit.resolveArm or 0) + 1
    readTurn(visit.generation)
    return false
end

settle = function(stopReason, complete)
    if not visit then return nil end
    if visit.spoiled then return settleSpoiled() end
    if visit.priceOnly then return settlePrices(stopReason, complete) end
    if not endStands() then return stopReason end
    -- A list whose end was never proven is no whole market, whatever it holds or was named.
    if visit.listUnproven then
        stopReason, complete = "replicate-unresolved", false
        visit.unresolved = math.max(0, visit.listingsSeen - #visit.rows)
    end
    -- Whichever site settles an incomplete visit on the feed edition, its export is whole
    -- items within the cap, chosen once (a settle owed to the pack turns comes back here):
    -- whether any held row went, whether the visit vouched, the export's rows and their
    -- count. The kept rows are another export than the one packed as banked, so they are
    -- packed afresh in the turns below rather than in the store's one frame.
    if not visit.choice then
        local exportRows, kept, vouched = visit.rows, #visit.rows, false
        if not complete and visit.wholeItems then
            exportRows, kept, vouched = keepWholeItems(visit, visit.keptHere)
        end
        local chosen = kept ~= #visit.rows
        visit.choice = { chosen, vouched, exportRows, kept }
        if chosen and visit.packer then
            visit.packer = records.newPacker()
            visit.packLater = visit.packer and true or nil
        end
    end
    -- Rows a close's read banked unpacked: one bounded turn here, the rest a frame at a
    -- time, so the close is not also the frame that packs the market.
    if visit.packLater and visit.packer and not visit.settleOwed then
        local unbounded = visit.packNow
        local startedAt = profileNow()
        local done = packCatchUp(unbounded)
        noteWork(startedAt, true)
        if not done then
            visit.settleOwed = { stopReason, complete }
            local forGeneration = visit.generation
            if BBB.ClientAfter and BBB.ClientAfter(0, function() packTurn(forGeneration) end) then
                return stopReason
            end
            visit.settleOwed = nil
            packCatchUp(true)
        end
    end
    local current = visit
    -- The handle is nil'd before anything that can raise, so a raise in the store cannot
    -- leave a visit to settle twice.
    visit = nil
    generation = generation + 1
    if onForever() then
        pcall(collect.start, #current.rows)
        pcall(late.start, current.loadLater)
    end
    -- Another addon's answer nobody here asked about leaves no verdict of its own.
    local reported = not current.foreign or current.manual
    local chosen, vouched = current.choice[1], current.choice[2]
    -- The rows the export carries (a visit that writes no export hands the store every row it
    -- held), and how many the choice kept; every held row goes to the store's level pass.
    local rows, kept = current.choice[3] or current.rows, current.choice[4]
    local record = current.record
    -- What the visit read, and what of it may be priced: the facts every surface words
    -- the ending from (the record's listingsRead, priced, withheldItems, sharedRows).
    local prices, whole, withheld = publishablePrices(current)
    local listingsRead = current.readCursor or 0
    local writesLocal = current.foreign or current.dest == "kept" or current.dest == "local"
    -- A whole read no item of which fits one upload still prices: its prices are kept on
    -- this computer, and the export on disk stands. A goblin house's sweep prices no surface
    -- of this client, so it has nothing to keep.
    local pricesOnly = not writesLocal and current.house == nil and kept == 0 and whole
        and next(prices) ~= nil
    if pricesOnly then writesLocal = true end
    if record then
        record.listingsSeen = current.listingsSeen
        record.listingsRead = current.read and listingsRead or nil
        record.rowsBanked = kept
        record.listUnproven = current.listUnproven
        record.unresolved = current.unresolved
        record.stopReason = stopReason
        -- Written before any surface hears of the ending.
        if current.closeRead and current.tailUnread then record.cutByClose = true end
        -- Which items, beside how many rows, written only where rows are missing.
        if (current.unresolved or 0) > 0 then
            record.unresolvedItemIds = unresolvedItemIds(current)
            record.loadRefusedItems = #current.refusedItems
        end
        -- Listings read with their variant, with a nil link, and with any other answer.
        if current.variants then
            record.variantRows = current.variantRows
            record.variantGaps = current.variantGaps
            record.variantUnread = current.variantUnread
        end
    end
    local region = current.region
    -- A nil region is the ruleset reset's doing (ResetReplicateVisitRegion): settled as a
    -- "ruleset" refusal, ahead of the empty-visit return, so an empty visit re-keyed by
    -- the reset says so too.
    if not region then
        if record then record.stopReason = "ruleset" end
        -- An answered visit a player asked for hears the store's refusal sentence; an
        -- unanswered one is settleAnswerTimeout's to word, or a stale visit's to drop.
        if current.manual and current.read and shared.rulesetRefusalText then
            local seen = tonumber(current.listingsSeen) or 0
            local read = seen >= 1 and type(BBB.ListingPhrase) == "function"
                and BBB:ListingPhrase(seen) or nil
            BBB:Print(shared.rulesetRefusalText(read))
        end
        if reported then records.settleEmpty(current.manual, "ruleset") end
        settleRecord(current, false)
        return "ruleset"
    end
    -- A write to this computer's store keeps a whole read's prices even where no row fits.
    if kept == 0 and not (writesLocal and whole and next(prices) ~= nil) then
        -- A read that stopped short of its last listing priced nothing.
        if record and current.read and not whole then record.priced = "none" end
        -- Rows were held but no item could be kept whole: the verdict counts what was read,
        -- and a player who asked hears why nothing was saved; where the list's end was never
        -- proven (listEnd), that no listing set is known to be whole.
        if current.listUnproven and current.manual then
            BBB:Print(BBB.LocaleLabel("UI_DOCK_SCAN_NOTHING_PRICED",
                "The scan could not read every listing, so nothing was priced."))
        elseif chosen and current.manual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_WHOLE_ITEM",
                "No item was read in full; your last saved scan is kept."))
        elseif stopReason == "replicate-empty" and current.manual then
            -- The legacy lane's sentence for the same ending (Scanner.lua).
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings (the auction house is empty or not ready)."))
        elseif current.read and not whole then
            sayUnpriced(current, BBB.LocaleLabel("UI_DOCK_SCAN_NOTHING_PRICED",
                "The scan could not read every listing, so nothing was priced."))
        end
        if reported then
            records.settleEmpty(current.manual, chosen and "no-whole-item" or nil,
                listingsRead)
        end
        settleRecord(current, false)
        return stopReason
    end
    -- The gate is asked again at the write: the line between a consented observation and
    -- an unconsented one does not rest on a check made a minute earlier.
    if not BBB:ScanSweepAllowed(region) or not laneHolds(current) then
        if record then record.stopReason = "no-consent" end
        -- What was read is counted, so the verdict says "read, not stored".
        if reported then
            records.settleEmpty(current.manual, "no-consent", listingsRead)
        end
        sayNotSaved(current)
        settleRecord(current, false)
        return "no-consent"
    end
    -- Only prices no unread listing could undercut; an empty summary reads as "priced
    -- nothing", which another addon's answer never puts over the reading it would replace.
    if record and not whole then record.priced = "none" end
    if current.foreign and next(prices) == nil then
        if current.manual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_WHOLE_ITEM",
                "No item was read in full; your last saved scan is kept."))
            records.settleEmpty(true, "no-whole-item", listingsRead)
        end
        settleRecord(current, false)
        return stopReason
    end
    -- On an install that has proven it reads a faction house on WoW Forever
    -- (FactionHouseReadProven, asked here at the bank, so an answer from a house that could
    -- not be named is refused once a later opening proved the reading), rows go under the
    -- faction key only where the reading taken with their request named that house: the
    -- visit's own (houseKind, never re-read once its request went out) or another addon's
    -- request's noted kind.
    if current.house == nil then
        local kind = current.houseKind
        if current.foreign then kind = current.askedKind end
        if kind ~= "faction" and answersTrue("FactionHouseReadProven") then
            if record then record.stopReason = "unidentified-answer" end
            if reported then records.settleEmpty(current.manual, nil, listingsRead) end
            settleRecord(current, false)
            return "unidentified-answer"
        end
    end
    local storeStartedAt = profileNow()
    local stored, refused, sharedRows = records.store(rows, {
        region = region,
        -- The visit's own tag, never re-read here: the house may have closed long since.
        house = current.house,
        -- A whole-market replicate is one bulk download, the wire enum's `getAll` (the
        -- enum is closed).
        scanType = "getAll",
        startedAt = current.startedAt,
        manual = current.manual,
        priceMap = prices,
        levelRows = current.rows,
        versions = current.versions,
        localOnly = writesLocal,
        origin = current.foreign and "foreign" or current.dest == "kept" and "kept" or nil,
        -- The rows already packed, as they banked or in the turns above, so the store
        -- packs nothing again.
        packer = not pricesOnly and current.packer or nil,
        uniqueCount = current.uniqueCount,
        -- A visit that keeps its rows here counts every listing it priced.
        rowCount = ((current.keptHere or pricesOnly) and whole) and listingsRead or nil,
        read = listingsRead,
        priced = whole and "whole" or "none",
        withheld = whole and withheld or nil,
        stats = {
            complete = complete and true or false,
            -- Whole items chosen from every listing are a walk of the listing for the
            -- keep-better guard, however few rows they come to this visit; a visit that
            -- could not vouch kept no row and never reaches the store.
            walked = vouched,
            -- One answer is one page, as the download lane reports its frame.
            pagesSeen = 1,
            listingsTotal = current.listingsSeen,
            stopReason = stopReason,
            -- A replicate has no cursor; the next visit asks for the whole market again.
            resumable = false,
            seen = current.listingsSeen,
        },
    })
    -- The store's own ruleset refusal is this visit's ending too, written before the
    -- surfaces hear the ending; the store's report came before it, so this lane's own
    -- visit is announced again below.
    if refused == "ruleset" then
        stopReason = "ruleset"
        if record then record.stopReason = "ruleset" end
    end
    if record and stored and whole then
        record.priced, record.withheldItems = "whole", withheld
        record.sharedRows = pricesOnly and 0 or sharedRows
    end
    -- Another addon's answer is kept on this computer alone: a reload owes it nowhere.
    if stored and record and not current.foreign then
        noteUnsaved(record, writesLocal)
        -- Surfaces repainted on the store's own report, before the visit's facts and its
        -- key were noted.
        notifyScanState()
    end
    settleRecord(current, stored)
    if refused == "ruleset" and not current.foreign then notifyScanState() end
    local storedAt = storeStartedAt and profileNow()
    if storedAt and (stored or reported) then
        local spent = storedAt - storeStartedAt
        local turn = current.turnStartedAt and (storedAt - current.turnStartedAt) or 0
        records.noteTiming(math.max(current.worstTurnMs or 0, spent, turn),
            (current.packMs or 0) + spent)
    end
    return stopReason
end

-- End a visit whose queue has emptied: every advertised listing was read and banked or
-- refused by the ceiling. The one decision for both callers (the retry's finisher and the
-- item-load edge).
local function settleRead()
    -- A re-entrant settle may have nil'd the visit; "no visit" is not a whole market.
    if not visit then return end
    -- A list whose end was never proven (listEnd) is no whole market, whatever it holds.
    if visit.listUnproven then
        visit.unresolved = math.max(0, visit.listingsSeen - #visit.rows)
        settle("replicate-unresolved", false)
        return
    end
    if visit.truncated then
        -- A row past the cap still unresolved costs its own item (publishablePrices), as
        -- one under it does; on WoW Forever keepWholeItems chooses the export.
        settle("replicate-row-cap", false)
        return
    end
    -- An answer advertising nothing read nothing; the empty branch of the settle says so.
    if visit.listingsSeen == 0 then
        settle("replicate-empty", false)
        return
    end
    -- Completion is a count invariant: every advertised auction must reach the export.
    if #visit.rows ~= visit.listingsSeen then
        visit.unresolved = math.max(0, visit.listingsSeen - #visit.rows)
        settle("replicate-unresolved", false)
        return
    end
    settle("replicate-complete", true)
end

-- ── The price-only read (a Retail visit) ────────────────────────────────────
--
-- One cheapest unit buyout per item id and nothing else: no row table, no packer and no
-- row cap, since nothing of a Retail sweep is exported. A row is banked from its item id,
-- count and buyout the moment it is read (all three answer before the item's data loads),
-- its unit price the buyout over the count: a row is one posting and its buyout the
-- row's total, commodities included. Skipped: a count below 1, a bid-only row (an
-- opening bid and no buyout), an item the client says does not exist. Each item's verdict
-- is read once, at its first such row, under records.ownScanPriceable's truth rule.
-- Only a whole read is published, since the cheapest of half a list is no item's
-- cheapest: a listing naming no item withholds every price, one whose cells are out of
-- contract (a real listing has a buyout or an opening bid) its own item's, and a read
-- the list went away under publishes nothing. The summary is packed in bounded turns
-- after the read, and the map itself becomes the snapshot (no copy).

-- Rows a turn, one turn a frame: at most SCAN_PRICE_ROWS_PER_TICK rows, which a tunable
-- may lower but never lift past PRICE_ROWS_PER_TURN_MAX (the most a frame is known to
-- read without the client dropping its item answers), in at most SCAN_WORK_BUDGET_MS of
-- the frame, never past PRICE_TURN_MS_MAX.
BBB.SCAN_PRICE_ROWS_PER_TICK = BBB.SCAN_PRICE_ROWS_PER_TICK or 2000
local PRICE_ROWS_PER_TURN_MAX = 2000
local PRICE_TURN_MS_MAX = 4
-- Summary pairs a settle turn packs, under the same time bound: one stored chunk.
local PRICE_PAIRS_PER_TURN = 2000
-- The render ceiling ScanPrices.lua's recordScanPrice holds every figure to.
local PRICE_MAX_COPPER = 10 ^ 12
-- An item's verdict at its first usable row.
local ITEM_GONE, ITEM_PRICED, ITEM_UNPRICED = 0, 1, 2
-- How long a list seen to grow must keep its count once its last row is read before
-- the read is whole: an answer that arrives in batches may still be arriving.
local PRICE_SETTLE_SECONDS = 0.5

-- A turn's row bound, time bound in ms and the clock that measures it (nil: none).
local function priceTurnBounds()
    local rows = BBB.StoredBound(BBB.SCAN_PRICE_ROWS_PER_TICK, PRICE_ROWS_PER_TURN_MAX)
    if rows > PRICE_ROWS_PER_TURN_MAX then rows = PRICE_ROWS_PER_TURN_MAX end
    if rows < 1 then rows = 1 end
    local ms = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    if ms > PRICE_TURN_MS_MAX then ms = PRICE_TURN_MS_MAX end
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then clock = nil end
    return floor(rows), ms, clock
end

-- Store a whole price-only read (packPriceTurn's last step, or an edge's).
local storePrices

-- Pack the summary of a finished read a turn a frame, then store it.
local function packPriceTurn(forGeneration)
    if not visit or visit.generation ~= forGeneration or not visit.packing then return end
    local _, budgetMs, clock = priceTurnBounds()
    local startedAt = clock and clock()
    local done = visit.packing:step(PRICE_PAIRS_PER_TURN,
        clock and function() return clock() - startedAt >= budgetMs end)
    noteWork(startedAt, true)
    if not done then
        if BBB.ClientAfter and BBB.ClientAfter(0, function() packPriceTurn(forGeneration) end) then
            return
        end
        -- A client that refuses the timer: the rest now, bounded by the items priced.
        visit.packing:step(math.huge)
    end
    storePrices()
end

-- End a price-only visit (settle routes here). A whole read is packed in the turns
-- above and stored; anything else ends with no store, the snapshot on disk standing, and
-- a verdict. A list that went away under the read is said on both triggers, since the
-- allowance it spent is the account's; every other ending only to a player who asked,
-- an answered one in the Scan tab's words and with no retry, since the answer spent the
-- allowance, and an unanswered one by the site that ended it.
settlePrices = function(stopReason, complete)
    if not visit then return nil end
    if visit.packing then return visit.priceStop end
    if complete and visit.unnamed > 0 then
        visit.unresolved = visit.unnamed
        stopReason, complete = "replicate-unresolved", false
    end
    if complete and visit.listingsSeen == 0 then stopReason, complete = "replicate-empty", false end
    if complete then
        for itemID in pairs(visit.withheld) do visit.priceMap[itemID] = nil end
        -- Another addon's answer that prices nothing replaces nothing.
        if visit.foreign and next(visit.priceMap) == nil then complete = false end
    end
    if complete then
        visit.packing = records.newSummaryPacker(visit.priceMap)
        visit.priceStop = stopReason
        local forGeneration = visit.generation
        if not (BBB.ClientAfter and BBB.ClientAfter(0, function() packPriceTurn(forGeneration) end))
        then
            visit.packing:step(math.huge)
            return storePrices()
        end
        return stopReason
    end
    local current = visit
    visit = nil
    generation = generation + 1
    local read = current.readCursor or 0
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = 0
        record.unresolved = current.unresolved
        record.stopReason = stopReason
    end
    if stopReason == "replicate-list-gone" then
        -- An automatic visit's line answers to the player's scan chat switch; another
        -- addon's answer has no line of this lane's.
        if current.manual or not (current.foreign
            or (shared.scanChatSwitchedOff and shared.scanChatSwitchedOff())) then
            BBB:Print(BBB.LocaleLabel("SCANMSG_LIST_GONE",
                "The auction house stopped answering, so the scan priced nothing."))
        end
    elseif current.manual and stopReason == "replicate-empty" then
        BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
            "Scan finished: no listings (the auction house is empty or not ready)."))
    elseif current.read then
        local unread = BBB.LocaleLabel("UI_DOCK_SCAN_NOTHING_PRICED",
            "The scan could not read every listing, so nothing was priced.")
        if current.manual then BBB:Print(unread) else sayUnpriced(current, unread) end
    end
    -- A read that kept nothing it read failed as a sweep does: nothing was saved.
    if not current.foreign or current.manual then
        records.settleEmpty(current.manual, read > 0 and "sweep-failed" or nil, read)
    end
    settleRecord(current, false)
    return stopReason
end

storePrices = function()
    local current = visit
    visit = nil
    generation = generation + 1
    local stopReason, rows = current.priceStop, current.readCursor or 0
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = rows
        record.unresolved = 0
        record.stopReason = stopReason
    end
    -- The gate is asked again at the write, as settle asks it.
    if not current.region or not BBB:ScanSweepAllowed(current.region)
        or not laneHolds(current)
    then
        if record then record.stopReason = "no-consent" end
        if not current.foreign or current.manual then
            records.settleEmpty(current.manual, "no-consent", rows)
        end
        sayNotSaved(current)
        settleRecord(current, false)
        return "no-consent"
    end
    local storeStartedAt = profileNow()
    local stored = records.store({}, {
        region = current.region,
        scanType = "getAll",
        startedAt = current.startedAt,
        manual = current.manual,
        priceMap = current.priceMap,
        ownedPrices = true,
        localOnly = current.foreign or current.dest == "kept" or current.dest == "local",
        origin = current.foreign and "foreign" or current.dest == "kept" and "kept" or nil,
        summaryPacked = current.packing:chunks(),
        rowCount = rows,
        uniqueCount = current.uniqueCount,
        stats = {
            complete = true,
            walked = true,
            pagesSeen = 1,
            listingsTotal = current.listingsSeen,
            stopReason = stopReason,
            resumable = false,
            seen = current.listingsSeen,
        },
    })
    if stored and record and type(record.key) == "string" and not current.foreign then
        -- A Retail sweep is never uploaded, whatever its lane.
        noteUnsaved(record, true)
        notifyScanState()
    end
    settleRecord(current, stored)
    local storedAt = storeStartedAt and profileNow()
    if storedAt and (stored or not current.foreign or current.manual) then
        local spent = storedAt - storeStartedAt
        records.noteTiming(math.max(current.worstTurnMs or 0, spent),
            (current.packMs or 0) + spent)
    end
    return stopReason
end

-- The client's existence reader (C_Item.DoesItemExistByID), or nil: an absent reader
-- says nothing, so every item stands.
local function existenceReader()
    local ns = rawget(_G, "C_Item")
    if type(ns) ~= "table" then return nil end
    local read, f = pcall(function() return ns.DoesItemExistByID end)
    return read and type(f) == "function" and f or nil
end

-- Whether the client still answers the list this visit counted, from
-- GetNumReplicateItems. Asked every turn and after the last row, so a close that takes
-- the list away ends the read instead of a slice of it reaching the store. A larger
-- count is rows still arriving, which the read goes on to (and `grew` marks for the
-- hold, priceTurn); a smaller one, or none, is the list gone.
local function listStillAnswers()
    local count = houseCall("GetNumReplicateItems")
    if not count then return false end
    local ok, n = pcall(count)
    n = ok and boundedInteger(tonumber(n), 0, INT4_MAX)
    if not n then return false end
    if n > visit.listingsSeen then
        visit.listingsSeen, visit.readLast = n, n - 1
        visit.grew = true
        noteVisit("listingsSeen", n)
    end
    return n == visit.listingsSeen
end

-- One turn of the read: true once every row is read and the count asked after the last
-- still agrees, false when the turn's bound ran out or the list grew, "gone" when the
-- list no longer answers. A raise reaches priceTurn's containment.
local function readPriceRows()
    local info = houseCall("GetReplicateItemInfo")
    if not info or not listStillAnswers() then return "gone" end
    local rowBudget, budgetMs, clock = priceTurnBounds()
    local exists, classes = existenceReader(), records.itemClassReader()
    local priceable = records.ownScanPriceable
    local prices, verdicts, withheld = visit.priceMap, visit.verdicts, visit.withheld
    local cursor, last = visit.readCursor, visit.readLast
    local unnamed, unique = visit.unnamed, visit.uniqueCount
    local startedAt = clock and clock()
    local processed = 0
    while cursor <= last and processed < rowBudget do
        if clock and processed > 0 and processed % 8 == 0
            and clock() - startedAt >= budgetMs
        then
            break
        end
        local _, _, count, _, _, _, _, minBid, _, buyout, _, _, _, _, _, _, itemID = info(cursor)
        cursor = cursor + 1
        processed = processed + 1
        if type(itemID) ~= "number" or itemID < 1 or itemID > INT4_MAX
            or itemID ~= floor(itemID)
        then
            unnamed = unnamed + 1
        elseif type(count) ~= "number" or count ~= floor(count)
            or (buyout ~= nil and (type(buyout) ~= "number" or buyout ~= buyout))
            or (count >= 1 and (buyout == nil or buyout == 0)
                and not (type(minBid) == "number" and minBid > 0))
        then
            withheld[itemID] = true
        elseif count >= 1 and buyout ~= nil and buyout >= 1 and buyout <= JS_SAFE_INTEGER_MAX
        then
            local verdict = verdicts[itemID]
            if verdict == nil then
                verdict = ITEM_PRICED
                if exists then
                    local read, answer = pcall(exists, itemID)
                    if read and answer == false then verdict = ITEM_GONE end
                end
                if verdict == ITEM_PRICED and not priceable(itemID, classes) then
                    verdict = ITEM_UNPRICED
                end
                verdicts[itemID] = verdict
                if verdict ~= ITEM_GONE then unique = unique + 1 end
            end
            if verdict == ITEM_PRICED then
                local unit = floor(buyout / count)
                if unit >= 1 and unit <= PRICE_MAX_COPPER then
                    local held = prices[itemID]
                    if held == nil or unit < held then prices[itemID] = unit end
                end
            end
        end
    end
    visit.readCursor, visit.unnamed, visit.uniqueCount = cursor, unnamed, unique
    if cursor <= last then return false end
    -- A batch may have landed inside this turn, after its first count.
    if processed > 0 then
        if not listStillAnswers() then return "gone" end
        if cursor <= visit.readLast then return false end
    end
    return true
end

-- ── The answer deadline ─────────────────────────────────────────────────────
--
-- The frame clock the deadline's timer runs on, or nil.
local function frameNow()
    local now = BBB.ClientCall(rawget(_G, "GetTime"))
    if type(now) ~= "number" or now ~= now or now == math.huge or now == -math.huge then
        return nil
    end
    return now
end

-- How long the visit has waited since the deadline was armed: the larger reading of the
-- server clock and the frame clock, so a server clock that lags the timer cannot hold a
-- visit past it. nil when neither clock reads.
local function answerWaited()
    local waited
    local armedAt, now = visit.answerArmedAt, BBB:ServerNow()
    if type(armedAt) == "number" and type(now) == "number" then waited = now - armedAt end
    local armedFrame, frame = visit.answerArmedFrame, frameNow()
    if armedFrame and frame and (not waited or frame - armedFrame > waited) then
        waited = frame - armedFrame
    end
    return waited
end

-- Has the server owed this visit an answer for longer than the bound? Once a list update
-- landed (`visit.read`) the resolve retry's own bounds take over. No recorded arm answers
-- false: a missing measurement is no licence to settle a visit.
local function answerOverdue()
    if not visit or visit.read then return false end
    local waited = answerWaited()
    return waited ~= nil and waited >= answerDeadline()
end

-- Give up on a visit the server never answered. `announce` is the timer's: `/bbb scan`
-- over a stale visit gets a fresh scan instead of a post-mortem. Only a manual visit
-- prints, and it names the ending the settle decided: a retry cannot save a market the
-- ruleset re-keyed away, and a request no auctioneer heard needs the house opened.
-- Nothing reaches disk: without a list update there are no rows. A house that answered over no
-- listing alone (the gate the request shut is open again) spent the allowance with that answer.
local function settleAnswerTimeout(announce)
    if not visit then return end
    local manual, seen = visit.manual, visit.houseSeen
    if visit.emptyHeard and ownAsked and throttleReady() ~= false then
        stampAllowance(nil, ownAsked.at)
    end
    -- A drop reported while our request was outstanding is the likeliest cause, so the
    -- verdict names it; the deadline still decided.
    local ended = settle(visit.dropSeen and "throttle-dropped" or "replicate-timeout", false)
    if announce and not manual and houseOpen and ended ~= "ruleset" then
        sayUnpriced({}, BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT_LONG",
            "No listings arrived in five minutes, so the scan was cancelled."))
    end
    if not (announce and manual) then return end
    if ended == "ruleset" then
        -- The store's refusal sentence (ScanStore.lua reportStoreOutcome), so a ruleset
        -- ending reads the same whichever site found it.
        if shared.rulesetRefusalText then BBB:Print(shared.rulesetRefusalText(nil)) end
    elseif not seen then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
    elseif retailOrForever() then
        BBB:Print(BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT_LONG",
            "No listings arrived in five minutes, so the scan was cancelled."))
    else
        BBB:Print(BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT",
            "No listings arrived in two minutes, so the scan was cancelled."))
    end
end

-- Arm, or re-arm, the deadline on the answer this visit waits for. Two arm sites (the
-- park and the request); the last arm wins, since the wait it bounds moves. `answerArm`
-- supersedes an earlier timer of the same visit, beside the generation counter (C_Timer
-- has no cancel). The clocks decide, not the timer: a callback both call early re-arms
-- for the remainder, and one with no clock to read is trusted. A client that refuses the
-- arm loses only the deadline; StartReplicateScan's staleness check is the half that
-- needs no timer.
local armAnswerDeadline

local function answerDeadlineReached(forGeneration, forArm)
    if not visit then return end
    if visit.generation ~= forGeneration then return end
    if visit.answerArm ~= forArm then return end
    -- Once a list update has landed the resolve retry's bounds carry the visit.
    if visit.read then return end
    local waited = answerWaited()
    local deadline = answerDeadline()
    if waited == nil or waited >= deadline then
        settleAnswerTimeout(true)
        return
    end
    armAnswerDeadline(math.max(1, deadline - waited), true)
end

armAnswerDeadline = function(seconds, rearm)
    if not visit then return false end
    if not rearm then
        visit.answerArm = (visit.answerArm or 0) + 1
        visit.answerArmedAt = BBB:ServerNow()
        visit.answerArmedFrame = frameNow()
    end
    local forGeneration, forArm = visit.generation, visit.answerArm
    local armed = BBB.ClientAfter
        and BBB.ClientAfter(tonumber(seconds) or answerDeadline(), function()
            answerDeadlineReached(forGeneration, forArm)
        end)
    return armed and true or false
end

-- ── The bounded resolve retry ───────────────────────────────────────────────

-- C_Item.RequestLoadItemDataByID, looked up once per visit, or false. Namespaced and
-- contained: a non-table C_Item would raise on the index before the pcall. It has only
-- ever lived in the namespace.
local function itemLoader()
    local loader = visit.itemLoader
    if loader == nil then
        loader = false
        local ns = rawget(_G, "C_Item")
        if type(ns) == "table" then
            local read, f = pcall(function() return ns.RequestLoadItemDataByID end)
            if read and type(f) == "function" then loader = f end
        end
        visit.itemLoader = loader
    end
    return loader
end

-- The queue is indexed by item, because the load edge names one item and re-reading the
-- whole queue per event made a cold cache quadratic. Entries live in `visit.pending` (read
-- order, for the backstop pass) and `visit.pendingByItem[itemID]` (for the load edge);
-- whichever path banks one marks it `done`. A row with no item id is re-read by the
-- backstop pass alone; `unnamed` is extractRow's. An item is asked for when its first
-- row is queued, so its load overlaps the rest of the read.
local function queueEntry(entry)
    local itemID = entry.itemID
    visit.pending[#visit.pending + 1] = entry
    visit.pendingCount = visit.pendingCount + 1
    if itemID then
        local bucket = visit.pendingByItem[itemID]
        if not bucket then
            bucket = {}
            visit.pendingByItem[itemID] = bucket
        end
        bucket[#bucket + 1] = entry
        if not visit.wanted[itemID] then
            visit.wanted[itemID] = true
            local loader = itemLoader()
            if loader then pcall(loader, itemID) end
        end
    end
end

local function queuePending(index, itemID, tail, unnamed)
    queueEntry({ index = index, itemID = itemID, tail = tail or nil, unnamed = unnamed or nil })
    -- A row read past the cap is owed its price and its item's wholeness, never a place
    -- the file lost, so it is counted apart.
    if tail then visit.tailPendingCount = visit.tailPendingCount + 1 end
end

-- A banked listing of a listed item whose link waits on the item's load: the row is whole and
-- priced, and only its version is still to be told.
function variantRead.wait(index, itemID, unit)
    queueEntry({ index = index, itemID = itemID, link = true, unit = unit })
    visit.linkCount = visit.linkCount + 1
end

-- A link entry leaves the queue; with `untold`, its link never came, so its item keeps no
-- version's price from this scan.
local function settleLink(entry, untold)
    entry.done = true
    visit.pendingCount, visit.linkCount = visit.pendingCount - 1, visit.linkCount - 1
    if untold then
        visit.variantGaps = visit.variantGaps + 1
        visit.versions.gone[entry.itemID] = true
    end
end

-- The links still waiting when the retry ends (its bounds, or a client with no timer).
local function dropLinks()
    if visit.linkCount == 0 then return end
    for i = 1, #visit.pending do
        local entry = visit.pending[i]
        if entry.link and not entry.done then settleLink(entry, true) end
    end
end

-- Re-read one queued entry and bank it if the client now answers; answers whether it left
-- the queue and, if not, whether it still waits on the client (extractRow's `loading`).
-- An unreadable row stays queued, and completeness is refused if it never resolves.
local function retryEntry(entry, info, timeLeftAt, linkAt)
    if entry.done then return true end
    if entry.link then
        local ok, link = false, nil
        if linkAt then ok, link = pcall(linkAt, entry.index) end
        if not ok or link == nil then return false, true end
        settleLink(entry)
        variantRead.file(entry.itemID, entry.unit, link)
        return true
    end
    local row, _, itemID, _, loading = extractRow(entry.index, info, timeLeftAt, linkAt)
    -- The entry holds a position, and the list under it can be replaced by a second
    -- answer. A position that now names another item is not the queued listing: the row
    -- is dropped unbanked and its item counted with the refused ones, so the visit ends
    -- short of that listing and neither exports the item whole nor prices it.
    if entry.itemID and itemID and itemID ~= entry.itemID then
        entry.done = true
        visit.pendingCount = visit.pendingCount - 1
        if entry.tail then visit.tailPendingCount = visit.tailPendingCount - 1 end
        if not visit.replaced[entry.itemID] then
            visit.replaced[entry.itemID] = true
            visit.refusedItems[#visit.refusedItems + 1] = entry.itemID
        end
        return true
    end
    if not row then return false, loading end
    entry.done = true
    visit.pendingCount = visit.pendingCount - 1
    if entry.tail then visit.tailPendingCount = visit.tailPendingCount - 1 end
    bankRow(row)
    return true
end

-- Re-read `list`, answering the entries still queued.
local function retryList(list)
    local info, timeLeftAt = rowReaders()
    local linkAt = variantRead.reader()
    local remaining = {}
    for i = 1, #list do
        local entry = list[i]
        if not retryEntry(entry, info, timeLeftAt, linkAt) then
            remaining[#remaining + 1] = entry
        end
    end
    return remaining
end

-- The backstop pass over every entry still queued; answers how many remain. An item's
-- rows wait on one load, so the first still waiting on the client stands for the rest of
-- its item this pass: a pass costs a read per waiting item, not per waiting row, and the
-- retry may run many passes. A row whose cells are out of contract waits on nothing, so
-- it stands for nothing, and a missing link says nothing of a row whose figures have not come.
local function sweepPending()
    local info, timeLeftAt = rowReaders()
    local linkAt = variantRead.reader()
    local list, remaining, waiting, linkless = visit.pending, {}, {}, {}
    local last = #list
    for i = 1, last do
        local entry = list[i]
        local itemID = entry.itemID
        if not (itemID and (waiting[itemID] or entry.link and linkless[itemID])) then
            local left, loading = retryEntry(entry, info, timeLeftAt, linkAt)
            if not left and loading and itemID then
                (entry.link and linkless or waiting)[itemID] = true
            end
        end
        if not entry.done then remaining[#remaining + 1] = entry end
    end
    -- A row banked in this pass can queue its link (variantRead.wait), past the pass's end.
    for i = last + 1, #list do remaining[#remaining + 1] = list[i] end
    visit.pending = remaining
    return visit.pendingCount
end

-- The load edge: only the entries waiting on `itemID`.
local function sweepItem(itemID)
    local bucket = visit.pendingByItem[itemID]
    if not bucket then return end
    local remaining = retryList(bucket)
    visit.pendingByItem[itemID] = (#remaining > 0) and remaining or nil
end

-- The client could not load `itemID` at all (success false), the shape of a listing for
-- an item that does not exist. Such rows leave the queue unread; the export still lacks
-- them, so the visit settles "replicate-unresolved" and its record names the item.
local function refuseItem(itemID)
    local bucket = visit.pendingByItem[itemID]
    visit.pendingByItem[itemID] = nil
    if not bucket then return end
    local refused = 0
    for i = 1, #bucket do
        local entry = bucket[i]
        if entry.link and not entry.done then
            settleLink(entry, true)
        elseif not entry.done then
            entry.done = true
            refused = refused + 1
            if entry.tail then visit.tailPendingCount = visit.tailPendingCount - 1 end
        end
    end
    if refused == 0 then return end
    visit.pendingCount = visit.pendingCount - refused
    visit.refusedItems[#visit.refusedItems + 1] = itemID
end

-- Measured from the retry's own start (finishRead), not the read's: a long read must not
-- leave the retry no pass at all.
local function resolveDeadlineReached()
    local now = BBB:ServerNow()
    local startedAt = visit.resolveStartedAt
    if type(now) ~= "number" or type(startedAt) ~= "number" then return false end
    return (now - startedAt) >= RESOLVE_MAX_SECONDS
end

local finishOrWait

-- One backstop pass, RESOLVE_TICK_SECONDS after the last; generation-guarded. A pass made
-- progress when the queue shrank since the last one, by its own re-read or by the load
-- edge in between, which is where most rows resolve.
local function armResolveTick(forGeneration)
    -- One chain at a time: a pass armed before the read went on stands down (endStands).
    visit.resolveArm = (visit.resolveArm or 0) + 1
    local forArm = visit.resolveArm
    local armed = BBB.ClientAfter and BBB.ClientAfter(RESOLVE_TICK_SECONDS, function()
        if not visit or visit.generation ~= forGeneration or visit.settleOwed
            or visit.resolveArm ~= forArm then
            return
        end
        visit.passes = visit.passes + 1
        sweepPending()
        local progressed = visit.pendingCount < visit.pendingAtPass
        visit.idlePasses = progressed and 0 or visit.idlePasses + 1
        visit.pendingAtPass = visit.pendingCount
        finishOrWait()
        -- The count a surface draws moved; a settle reports itself.
        if progressed and visit and visit.generation == forGeneration then
            notifyScanState()
        end
    end)
    if armed then return true end
    -- The client would not take the timer: settle on what is banked rather than wait for
    -- an event that may never come, with no turn left to read a later batch.
    visit.noTurns = true
    dropLinks()
    if visit.pendingCount == 0 then
        settleRead()
    else
        settle("replicate-unresolved", false)
    end
    return false
end

-- Settle, or wait for one more pass: the one place the bounds are applied, the idle run
-- and the ceiling. `final` is the session ending (OnReplicatePlayerLogout), which counts
-- as the bound spent.
finishOrWait = function(final)
    if not visit then return end
    local outstanding = visit.pendingCount
    if outstanding == 0 then
        visit.unresolved = 0
        settleRead()
        return
    end
    if final or visit.idlePasses >= RESOLVE_IDLE_PASSES or resolveDeadlineReached() then
        dropLinks()
        outstanding = visit.pendingCount
        -- The bound is spent: record the rows never resolved. A row past the cap the
        -- client never answered withholds its item's price and, on WoW Forever, its item
        -- (keepWholeItems), but is not a row the file lost, so only rows under the cap are
        -- reported.
        local tail = visit.tailPendingCount
        if outstanding - tail == 0 then
            visit.unresolved = 0
            settleRead()
            return
        end
        visit.unresolved = outstanding - tail
        settle("replicate-unresolved", false)
        return
    end
    armResolveTick(visit.generation)
end

-- ── The market read ─────────────────────────────────────────────────────────

-- In bounded turns, like every lane that reads a market (SCAN_ROWS_PER_TICK rows and
-- SCAN_WORK_BUDGET_MS a turn, read raw since the pace tiers do not run here). The first
-- turn runs in the event itself; the rest follow a frame apart. Answers true once the read
-- is over, false when the turn's budget ran out.
-- An unbounded read (completeReadNow, or a refused timer) reads up to the cap and then at
-- most a quarter of the cap more (a visit that writes no export has no cap below the house's
-- own total), and at most UNBOUNDED_READ_ROWS_MAX rows in all; a market past that leaves its
-- tail unread, and the visit then publishes no price (`tailUnread`) and, on WoW Forever,
-- exports no item (keepWholeItems). A row's link read is part of that row's cost, so the
-- same clock bounds it: a turn passes its budget by at most the two rows read between
-- samples.
local function readRows()
    local info, timeLeftAt = rowReaders()
    local linkAt = variantRead.reader()
    local rowBudget = math.max(1, BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500))
    local budgetMs = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then clock = nil end
    local startedAt = clock and clock()
    local unbounded = visit.readUnbounded
    local tailAllowance = math.floor(visit.rowCap / 4)
    local tailRead = 0
    local processed = 0
    -- More listings unread than one unbounded frame takes: where an incomplete export is
    -- whole items the visit could keep nothing of that frame, so it reads none of them.
    if unbounded and visit.wholeItems
        and visit.readLast - visit.readCursor + 1 > UNBOUNDED_READ_ROWS_MAX then
        visit.tailUnread = true
        return true
    end
    -- Replicate indexes are zero-based; `readLast` is count - 1.
    while visit.readCursor <= visit.readLast do
        -- Past the cap the visit is truncated; the read goes on for prices (a slice's
        -- minimum is no item's cheapest) and for the whole items the export may still
        -- take, and an uncached row is still queued because its price is owed.
        local pastCap = #visit.rows >= visit.rowCap
        if pastCap then visit.truncated = true end
        if unbounded then
            if processed >= UNBOUNDED_READ_ROWS_MAX then
                visit.tailUnread = true
                return true
            end
            if pastCap then
                if tailRead >= tailAllowance then
                    visit.tailUnread = true
                    return true
                end
                tailRead = tailRead + 1
            end
        else
            if processed >= rowBudget then return false end
            -- Sampled every other row: a C call per row is the cost the budget bounds.
            if clock and processed > 0 and processed % 2 == 0
                and clock() - startedAt >= budgetMs
            then
                return false
            end
        end
        local index = visit.readCursor
        visit.readCursor = index + 1
        processed = processed + 1
        local row, resolved, itemID, unnamed = extractRow(index, info, timeLeftAt, linkAt)
        if row then
            bankRow(row)
        elseif not resolved then
            queuePending(index, itemID, pastCap, unnamed)
        end
    end
    return true
end

-- The read is over: report, and settle or hand the queue to the bounded resolve retry.
-- The items the client did not hold were asked for as the read queued them.
local function finishRead()
    local early = visit.refusedDuringRead
    if early then
        for i = 1, #early do refuseItem(early[i]) end
        visit.refusedDuringRead = nil
    end
    -- Reported before the settle, once: the read's counters are final, and the retry
    -- reports again only when a pass finds the queue shorter.
    notifyScanState()
    -- A list never proven whole keeps nothing, so no row is worth resolving.
    if visit.listUnproven then
        settleRead()
        return
    end
    visit.resolveStartedAt = BBB:ServerNow()
    visit.idlePasses = 0
    visit.pendingAtPass = visit.pendingCount
    finishOrWait()
end

-- A read that raised would leave a visit that never settles, so it settles with what it
-- banked (never complete).
local function settleRaisedRead(forGeneration)
    if not visit or visit.generation ~= forGeneration then return end
    if visit.priceOnly then
        -- A price-only read keeps nothing it read: none of it is published.
        visit.unresolved = math.max(0,
            (tonumber(visit.listingsSeen) or 0) - (visit.readCursor or 0))
        settlePrices("replicate-unresolved", false)
        return
    end
    visit.unresolved = math.max(0, (tonumber(visit.listingsSeen) or 0) - #visit.rows)
    -- A raise inside the settle: its export was chosen, and its pack begun, for a read that
    -- had not raised.
    if visit.choice then
        visit.choice, visit.settleOwed, visit.packer, visit.packLater = nil, nil, nil, nil
    end
    -- What it read before the raise is no proof of any item's cheapest.
    visit.readRaised = true
    settle("replicate-unresolved", false)
end

-- One turn of the read for the visit of `forGeneration`, and the arm of the next.
-- Contained (settleRaisedRead). A client that refuses the timer gets the rest of the
-- read now, unbounded. On WoW Forever the end of the listings counted is asked again
-- (listEnd): a list that grew is read on, and an end not yet proven is asked about a
-- second later.
readTurn = function(forGeneration)
    if not visit or visit.generation ~= forGeneration then return end
    -- A finished read takes no more turns: an edge that finished it at once leaves the
    -- armed turn queued, which would finish it twice and double the retry.
    if visit.readFinished then return end
    local turnVisit = visit
    local ok, finished = pcall(function()
        local startedAt = profileNow()
        local read = readRows()
        noteWork(startedAt)
        if not read then return false end
        if onForever() and not visit.tailUnread then
            -- An unbounded read has no later turn, so a list that grew under it is unproven.
            local ending = listEnd(not visit.readUnbounded)
            if ending == "more" then return false end
            if ending == "wait" then return "wait" end
        end
        visit.readFinished = true
        -- The settle finishRead may reach weighs this whole turn; a visit that waits on
        -- carries no start into a later settle.
        turnVisit.turnStartedAt = startedAt
        finishRead()
        return true
    end)
    if not ok then settleRaisedRead(forGeneration) end
    turnVisit.turnStartedAt = nil
    if not ok then return end
    if finished == true or not visit or visit.generation ~= forGeneration then return end
    -- Progress, a turn at a time.
    notifyScanState()
    if finished == "wait" then
        local waited = BBB.ClientAfter and BBB.ClientAfter(RESOLVE_TICK_SECONDS, function()
            readTurn(forGeneration)
        end)
        if not waited then
            visit.readUnbounded = true
            readTurn(forGeneration)
        end
        return
    end
    local armed = BBB.ClientAfter and BBB.ClientAfter(0, function()
        readTurn(forGeneration)
    end)
    if not armed then
        visit.readUnbounded = true
        readTurn(forGeneration)
    end
end

-- How a price-only read whose last row is read goes on: "hold" once after each growth, "wait"
-- while its end stands on a batch's edge and may still be a pause (LIST_SETTLE_CHECKS, counted
-- from the last growth), "unproven" where a list that came in batches still stands on one after
-- that or the house, which then sends no further batch, closed before it, nil where the read is
-- whole. A list never seen to grow is taken as whole after the wait.
local function priceEnd()
    local seen = visit.listingsSeen
    if visit.grew and visit.heldCount ~= seen then return "hold" end
    if seen < 1 or seen % LIST_BATCH ~= 0 then return nil end
    if visit.edgeCount ~= seen then visit.edgeCount, visit.endChecks = seen, 0 end
    if not houseOpen then return "unproven" end
    if visit.endChecks >= LIST_SETTLE_CHECKS then return visit.grew and "unproven" or nil end
    visit.endChecks = visit.endChecks + 1
    return "wait"
end

-- One turn of the price-only read for the visit of `forGeneration`, and the arm of the
-- next. Contained as readTurn is (settleRaisedRead). A client that refuses the timer ends
-- the read there: a partial read is no price. The end of a list seen to grow is a hold,
-- not a settle: one more turn PRICE_SETTLE_SECONDS later, which settles if the count
-- held, reads on if it grew (the next end holds again) and ends the read if it fell; an end
-- on a batch's edge is asked about a second at a time (priceEnd).
-- The read is unfinished while it holds, for every edge.
local priceTurn
priceTurn = function(forGeneration)
    if not visit or visit.generation ~= forGeneration or visit.readFinished
        or visit.holding
    then
        return
    end
    local turnVisit = visit
    local ok, ended = pcall(function()
        local startedAt = profileNow()
        local read = readPriceRows()
        noteWork(startedAt)
        if read == false then return false end
        local ending = read == true and priceEnd() or nil
        if ending == "hold" or ending == "wait" then return ending end
        visit.readFinished = true
        notifyScanState()
        if read == "gone" then
            settlePrices("replicate-list-gone", false)
        elseif ending == "unproven" then
            settlePrices("replicate-unresolved", false)
        else
            settlePrices("replicate-complete", true)
        end
        return true
    end)
    if not ok then
        settleRaisedRead(forGeneration)
        return
    end
    if ended == true or not visit or visit ~= turnVisit then return end
    notifyScanState()
    local armed
    if ended == "hold" or ended == "wait" then
        visit.holding, visit.heldCount = true, visit.listingsSeen
        local pause = ended == "hold" and PRICE_SETTLE_SECONDS or RESOLVE_TICK_SECONDS
        armed = BBB.ClientAfter and BBB.ClientAfter(pause, function()
            if not visit or visit.generation ~= forGeneration or not visit.holding then return end
            visit.holding = nil
            priceTurn(forGeneration)
        end)
    else
        armed = BBB.ClientAfter and BBB.ClientAfter(0, function() priceTurn(forGeneration) end)
    end
    if not armed then settlePrices("replicate-cut-short", false) end
end

-- Finish a read still owed turns now, unbounded, for the two edges past which no turn
-- will come: AUCTION_HOUSE_CLOSED (a /reload's teardown takes every timer) and logout.
-- At the close (`packLater`) the rows are read now, while the answer is surely readable,
-- and packed a turn a frame after it (settle); the logout packs them too. Never a
-- price-only read's: its turns go on past the close while the list answers, and the
-- edges with no turn left end it (finishVisitNow).
local function completeReadNow(packLater)
    if not visit or not visit.read or visit.readFinished or visit.priceOnly then return end
    visit.readUnbounded = true
    if packLater then
        -- The close's own read: listings it leaves unread are the close's doing (settle).
        visit.closeRead = true
        if visit.packer then visit.packLater = true end
    end
    readTurn(visit.generation)
end

-- Settle the visit now, for an edge past which its turns will not run: a read still owed
-- turns finishes, an owed pack finishes in this frame, and a finished read the resolve
-- retry still holds settles after one last pass, as the incomplete sweep it is.
local function finishVisitNow()
    if not visit then return end
    if visit.priceOnly then
        -- A finished read's summary is packed now, bounded by the items it prices (never
        -- the rows), and stored; a read still owed rows, or holding (priceTurn), ends
        -- unpublished. An unanswered visit stands, as on every lane.
        if visit.packing then
            visit.packing:step(math.huge)
            storePrices()
        elseif visit.read and not visit.readFinished then
            settlePrices("replicate-cut-short", false)
        end
        return
    end
    visit.packNow = true
    completeReadNow()
    if visit and visit.settleOwed then
        local owed = visit.settleOwed
        visit.settleOwed = nil
        settle(owed[1], owed[2])
        return
    end
    if visit and visit.readFinished then
        sweepPending()
        finishOrWait(true)
    end
end

-- The house's listing count: a whole number from 0 to 2^53, whatever it answered. A fraction
-- counts the listings below it, the indexes a read under it reaches.
local function wholeCount(n)
    if n ~= n or n <= 0 then return 0 end
    if n >= 2 ^ 53 then return 2 ^ 53 end
    return floor(n)
end

local function readMarket()
    local count = houseCall("GetNumReplicateItems")
    local total = 0
    if count then
        local ok, n = pcall(count)
        total = wholeCount((ok and tonumber(n)) or 0)
    end
    visit.listingsSeen = total
    visit.readCursor = 0
    visit.readLast = total - 1
    -- A visit that writes no export takes the house's own total for its cap, so it holds
    -- every listing it reads.
    if visit.keptHere then visit.rowCap = total end
    noteVisit("listingsSeen", total)
    if visit.priceOnly then
        priceTurn(visit.generation)
    else
        readTurn(visit.generation)
    end
end

-- ── Asking for the market ───────────────────────────────────────────────────

-- StartScan's sentence at a goblin house this lane does not key.
local function sayNeutralHouse()
    BBB:Print(BBB.LocaleLabel("SCANMSG_NEUTRAL_HOUSE",
        "Neutral auction houses are not scanned: use your faction's."))
end

-- And at a house it cannot name (IsUnidentifiedAuctionHouse).
local function sayUnidentifiedHouse()
    BBB:Print(BBB.LocaleLabel("SCANMSG_UNIDENTIFIED_HOUSE",
        "Can't tell which auction house this is. Use your faction's."))
end

-- The allowance's sentence, with the minutes left of `wait` (allowanceWait).
local function sayAllowanceWait(wait)
    BBB:Print(BBB.FormatLabel("SCANMSG_REPLICATE_WAIT",
        "One whole-market scan every 15 min: the next in %d min.",
        math.max(1, math.ceil(wait / 60))))
end

-- The private frame (see the header) and its events, wired once by the first request
-- rather than at InitScanner: the house the lane serves can be named after login, and a
-- request must never go out with nobody listening for its answer.
local function wireEvents()
    if eventFrame or type(_G.CreateFrame) ~= "function" then return end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" or type(frame.RegisterEvent) ~= "function"
        or type(frame.SetScript) ~= "function"
    then
        return
    end
    frame:SetScript("OnEvent", function(_, event, ...)
        -- Every turn runs inside a pcall: a raw OnEvent script runs in the client's own
        -- frame dispatch.
        if event == "REPLICATE_ITEM_LIST_UPDATE" then
            pcall(BBB.OnReplicateListUpdate, BBB)
        elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
            pcall(BBB.OnReplicateThrottleReady, BBB)
        elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
            pcall(BBB.OnReplicateThrottleDropped, BBB)
        elseif event == "ITEM_DATA_LOAD_RESULT" then
            pcall(BBB.OnReplicateItemDataLoaded, BBB, event, ...)
        end
    end)
    eventFrame = frame
    -- One pcall per registration: RegisterEvent raises on an unknown event.
    for _, event in ipairs({
        "REPLICATE_ITEM_LIST_UPDATE",
        "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
        "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
        "ITEM_DATA_LOAD_RESULT",
    }) do
        pcall(frame.RegisterEvent, frame, event)
    end
end

-- A request going out now to the market (`region`, `house`), in the shape ownAsked and
-- foreignAsked hold; `kind` is the reading of the house it went to (houseKind, false for
-- one that could not tell, nil for one not noted).
local function noteAsked(region, house, kind)
    return { at = BBB:ServerNow(), frame = frameNow(), region = region, house = house,
        kind = kind }
end

-- A noted kind as it may be kept: "faction", "neutral", false or "mixed" (noteForeignRequest),
-- else nil (not noted).
local function notedKind(kind)
    if kind == "faction" or kind == "neutral" or kind == false or kind == "mixed" then
        return kind
    end
    return nil
end

-- An owed request in the scanner section, as scalars under `prefix` (ownAsked,
-- foreignAsked). The frame clock is not saved: it does not describe the next session.
local function saveAsked(prefix, asked)
    local scanner = scannerSection()
    if not scanner then return end
    scanner[prefix .. "At"] = asked and asked.at or nil
    scanner[prefix .. "Region"] = asked and asked.region or nil
    scanner[prefix .. "House"] = asked and asked.house or nil
    scanner[prefix .. "Unread"] = asked and asked.unread or nil
    -- The kind is read on WoW Forever alone (otherMarketWait, noteForeignRequest).
    if onForever() then scanner[prefix .. "Kind"] = asked and notedKind(asked.kind) end
end

local function savedAsked(scanner, prefix)
    local at = tonumber(scanner[prefix .. "At"])
    local age = stampAge(at, BBB:ServerNow())
    if not at or (age and age >= REPLICATE_ALLOWANCE_SECONDS) then
        saveAsked(prefix, nil)
        return nil
    end
    local region, house = scanner[prefix .. "Region"], scanner[prefix .. "House"]
    -- An unread one stays unread: the opening its readings belonged to is over.
    local unread = scanner[prefix .. "Unread"] == true or nil
    return { at = at, region = type(region) == "string" and region or nil,
        house = house == "Neutral" and house or nil, unread = unread, closed = unread,
        kind = notedKind(scanner[prefix .. "Kind"]), restored = true }
end

-- The owed requests an earlier session saved, read back once: one whose window has run out
-- is dropped. A request this session already made supersedes the saved one. The events are
-- wired for one that comes back, so its answer is heard (OnReplicateListUpdate).
local function restoreAsked()
    if askedRestored then return end
    local scanner = scannerSection()
    if not scanner then return end
    askedRestored = true
    ownAsked = ownAsked or savedAsked(scanner, "ownAsked")
    foreignAsked = foreignAsked or savedAsked(scanner, "foreignAsked")
    if ownAsked or foreignAsked then wireEvents() end
end

local function setOwnAsked(asked)
    ownAsked = asked
    saveAsked("ownAsked", asked)
end

local function setForeignAsked(asked)
    foreignAsked = asked
    saveAsked("foreignAsked", asked)
end

-- Another addon's request whose market was not read when it went out (`unread`) takes
-- this opening's: at this opening's show when it came in the same frame, before
-- Scanner.lua read the house (another addon's AUCTION_HOUSE_SHOW handler can run first),
-- and at the gate when it came at this house, open and read, before the region read. A
-- close ends the opening it could still be read from (`closed`).
local function readForeignAsked()
    local asked = foreignAsked
    if not asked or not asked.unread or asked.closed then return end
    if not answersTrue("IsAuctionHouseOpen") then return end
    if not asked.atOpen and (asked.frame == nil or asked.frame ~= frameNow()) then return end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" then return end
    asked.region, asked.house, asked.unread, asked.atOpen = region, houseTag(), nil, nil
    asked.kind = houseKind() or false
    saveAsked("foreignAsked", asked)
end

-- Seconds left of the allowance window `asked` opened, the server clock's age else the
-- frame clock's, and one neither can read the whole window.
local function askedWait(asked)
    local age = stampAge(asked.at, BBB:ServerNow())
    if not age then
        local frame = frameNow()
        age = asked.frame and frame and frame >= asked.frame and frame - asked.frame or 0
    end
    return REPLICATE_ALLOWANCE_SECONDS - age
end

-- Which market a noted request names on WoW Forever beyond its tag, by its kind: "faction"
-- for the faction house's (kind "faction", or false on an install not proven: the lenient
-- rule), "goblin" for a goblin house (kind "neutral": under tag nil one the lane does not
-- key, whatever the proof), "unnamed" for a house that cannot be named (kind false on a
-- proven install), "mixed" for a slot two markets' requests met in (noteForeignRequest);
-- nil for a note with no kind (an unread one never resolved, or one an older version
-- saved), which compares by region and tag alone, as before.
local function noteClass(asked)
    local kind = asked.kind
    if kind == "mixed" or kind == "faction" then return kind end
    if kind == "neutral" then return "goblin" end
    if kind == false then
        return answersTrue("FactionHouseReadProven") and "unnamed" or "faction"
    end
    return nil
end

-- Whether a request noted now (`asked`) names the market of the note the slot holds
-- (`held`), in three steps: a held note with no kind is replaced by anything, as before; a
-- new one with no kind (noted before its house was read: another addon's AUCTION_HOUSE_SHOW
-- handler can run before Scanner.lua's) replaces only a held note of the faction house's
-- class, which holds no faction-house visit; else the same tag and, under it, the same class
-- (noteClass). So a kind-less note adds no wait of its own: over a goblin, unnamed or mixed
-- note the slot stays held, at the cost that where both requests were at one goblin house
-- no visit there reads the list this window.
local function sameMarket(held, asked)
    local heldClass, askedClass = noteClass(held), noteClass(asked)
    if heldClass == nil then return true end
    if askedClass == nil then return heldClass == "faction" end
    return held.house == asked.house and heldClass == askedClass
end

-- Seconds until a request may go out to the market (`region`, `house`), or nil when one
-- may go now. REPLICATE_ITEM_LIST_UPDATE names no request, so while a request to another
-- market is owed its answer the next list may be that market's, and a visit that read it
-- would bank one house's listing under another's key. Nothing is asked of a second
-- market until the allowance window that request opened has run out; inside it the
-- server answers no second request anyway. The age is the server clock's, else the frame
-- clock's, and one neither can read keeps the gate shut. A request to the same market
-- passes: whichever is answered, the list is that market's. An unread request's missing
-- region or tag is the market being asked, never another one. On WoW Forever a request
-- under the asking visit's region and tag is still another market where its note says so
-- (noteClass): for a visit under tag nil, one noted at a goblin house, at a house that
-- cannot be named on a proven install, or "mixed"; under "Neutral" the tag decides, save
-- that an unread note, whose tag was never read, names the goblin house only where its
-- class is "goblin" (one with no kind stays the market being asked); a mixed note's tag is
-- nil, so it holds every visit.
local function otherMarketWait(region, house)
    restoreAsked()
    readForeignAsked()
    local forever = onForever()
    local longest = nil
    local function owed(asked)
        if not asked then return end
        local unread = asked.unread
        local same = (asked.region == region or (unread and asked.region == nil))
            and (asked.house == house or (unread and asked.house == nil))
        if same and forever then
            local class = noteClass(asked)
            if house == nil then
                same = class == nil or class == "faction"
            elseif unread and class ~= nil then
                same = class == "goblin"
            end
        end
        if same then return end
        local wait = askedWait(asked)
        if wait > 0 and (not longest or wait > longest) then longest = wait end
    end
    owed(ownAsked)
    owed(foreignAsked)
    return longest
end

-- The post-hook on ReplicateItems: a request this lane did not send is another addon's.
-- One sent inside the spent window is ignored by the server, so only one past it is
-- noted, with the market of the house open now, and the events are wired so its answer
-- is heard. With no house read for this opening, or no region, its market is not known
-- yet: it is noted unread (readForeignAsked). `kind` is houseKind, false for a house that
-- cannot be told; a request read back after a /reload is never read (foreignReadable). On
-- WoW Forever the kind is saved with the note for otherMarketWait, an unread note made at
-- an open house takes that house's kind too, so it can be classed, and there is one slot:
-- a request noted while the held one is inside its window and does not name its market
-- (sameMarket) leaves neither, and the slot takes a "mixed" note at the later request's
-- time, which holds every visit until its window ends and is never read. One that names
-- it replaces the held note, as everywhere else.
local function noteForeignRequest()
    if sendingOwn or not replicateLaneSupported() or allowanceWait() then return end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    local atOpen = answersTrue("IsAuctionHouseOpen")
    local asked = noteAsked(region, houseTag())
    local forever = onForever()
    if type(region) ~= "string" or not atOpen then
        asked.house, asked.unread, asked.atOpen = nil, true, atOpen or nil
        if forever and atOpen then asked.kind = houseKind() or false end
    else
        asked.kind = houseKind() or false
    end
    if forever then
        restoreAsked()
        readForeignAsked()
        local held = foreignAsked
        if held and askedWait(held) > 0 and not sameMarket(held, asked) then
            asked = noteAsked(asked.region, nil, "mixed")
        end
    end
    asked.before = retailOrForever() and listCountNow() or nil
    setForeignAsked(asked)
    wireEvents()
end

-- The park's re-read of the gate: once it no longer reads shut, the parked request takes
-- the ready edge's own path (OnReplicateThrottleReady), a closed house included. One
-- timer at a time, GATE_RECHECK_MAX a visit.
local function armGateRecheck()
    if not visit or visit.gateRecheckArmed then return end
    if (visit.gateRechecks or 0) >= GATE_RECHECK_MAX then return end
    local forGeneration = visit.generation
    visit.gateRecheckArmed = true
    local armed = BBB.ClientAfter and BBB.ClientAfter(GATE_RECHECK_SECONDS, function()
        if not visit or visit.generation ~= forGeneration then return end
        visit.gateRecheckArmed = false
        if not visit.waitingForThrottle or visit.requested or visit.read then return end
        visit.gateRechecks = (visit.gateRechecks or 0) + 1
        if throttleReady() == false then
            armGateRecheck()
            return
        end
        pcall(BBB.OnReplicateThrottleReady, BBB)
    end)
    if not armed then visit.gateRecheckArmed = false end
end

-- Whether a scan is refused for an identity the store could not bank it under (Retail and
-- WoW Forever, ScanStore's identityBankable), before anything reaches the wire, so the
-- account's allowance is not spent on rows the store would refuse. `current`: the visit in
-- hand is settled unsent. Leaves a verdict for the status surfaces and says one clause to a
-- player who asked.
local function identityRefused(manual, current)
    if BBB.FIRST_OPEN ~= true or type(shared.identityBankable) ~= "function" then return false end
    local ok, bankable = pcall(shared.identityBankable)
    if ok and bankable then return false end
    if current then settle("identity", false) end
    if manual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_IDENTITY_NOT_ASKED",
            "Not scanned: realm or faction could not be read."))
    end
    records.settleEmpty(manual, "identity")
    return true
end

local beginVisit
local requestMarket

-- A visit whose lane moved before its first send ends unsent, quiet and with no verdict of
-- its own, and the scan begins again once, the way it was begun (a press's own, or an
-- automatic one while the automatic scan is still on), under the lane as it now stands;
-- beginVisit's refusals speak for a press. Answers whether a request is now in flight.
local function beginAgain(announce)
    local old = visit
    old.spoiled, old.quiet = true, true
    settle("no-consent", false)
    if restart.running or not (old.manual or BBB:AutoscanEnabled() == true) then return false end
    restart.running = true
    local ok, sent = pcall(function()
        if not beginVisit(old.manual) then return false end
        visit.shown = old.shown
        return requestMarket(announce)
    end)
    restart.running = false
    return ok and sent == true
end

-- Put the visit's one whole-market request on the wire, or park on the throttle. Answers
-- whether anything is now in flight. `announce` is a player waiting on this call with no
-- surface showing the scan's state (a typed command); the automatic path never passes it.
requestMarket = function(announce)
    if not visit or visit.requested then return true end
    -- A request already sent goes out again only while the lane still admits what it would
    -- read (laneHolds). A first send confirms the destination the visit was shaped for when
    -- it began; where the lane has moved since, the scan begins again under the lane as it
    -- stands (beginAgain).
    if visit.region == nil then
        -- The ruleset reset re-keyed it away: it could never bank, so it spends nothing.
        settle("ruleset", false)
        return false
    elseif visit.sent then
        if not laneHolds(visit) or not answersTrue("ScanSweepAllowed", visit.region) then
            visit.spoiled = true
            settle("no-consent", false)
            return false
        end
    elseif sweepDestination(visit.region) ~= visit.dest then
        return beginAgain(announce)
    end
    -- On WoW Forever a first request asks the house open now (Scanner.lua's reading, an
    -- opening it did not hear read first): where that house's tag or kind differs from the
    -- visit's, the visit takes them and its record's key is read again, so the gates below
    -- judge the house really asked; a resend keeps the house its first request went to.
    if not visit.resent and onForever() then
        local kind = houseKind()
        if answersTrue("IsAuctionHouseOpen") then
            local tag = houseTag(visit.dest)
            if tag ~= visit.house or kind ~= visit.houseKind then
                visit.house, visit.houseKind = tag, kind
                if visit.record then visit.record.key = recordKey() end
            end
        end
    end
    -- Every send passes here, so a visit parked elsewhere and carried to a goblin house
    -- this lane does not key (beginVisit's stand-down) settles unsent, its allowance
    -- unspent.
    if not visit.house and answersTrue("IsNeutralAuctionHouse") then
        local manual = visit.manual
        settle("neutral-house", false)
        if manual then sayNeutralHouse() end
        return false
    end
    -- Nor at a house the reading cannot name (Scanner.lua's IsUnidentifiedAuctionHouse),
    -- whatever tag the visit carries: its listing could be any market's.
    if answersTrue("IsUnidentifiedAuctionHouse") then
        settle("unidentified-house", false)
        if announce then sayUnidentifiedHouse() end
        return false
    end
    if identityRefused(visit.manual, true) then return false end
    -- Before a first send, never the resend a drop owes (`resent`): an answer heard while
    -- the visit waited (a late one to our last request, or another addon's) may have spent
    -- the allowance, and a request inside it is ignored; and a request to another market
    -- may still be owed its answer (otherMarketWait). Ended unsent, as beginVisit refuses
    -- a press on either.
    if not visit.resent then
        local wait = allowanceWait() or otherMarketWait(visit.region, visit.house)
        if wait then
            local manual = visit.manual
            settle("allowance-spent", false)
            if manual then sayAllowanceWait(wait) end
            return false
        end
    end
    local replicate = houseCall("ReplicateItems")
    if not replicate then
        -- No ReplicateItems and nothing to fall back to (the search family may not scan):
        -- settle rather than hold the visit open.
        settle("no-replicate-api", false)
        return false
    end
    -- Before the park as well: the throttle's reopening is heard on the same frame.
    wireEvents()
    local gate = throttleReady()
    if gate == false then
        -- The server is busy: park on AUCTION_HOUSE_THROTTLED_SYSTEM_READY, with the
        -- bounded re-read of the gate for an edge that never comes (armGateRecheck).
        visit.waitingForThrottle = true
        armGateRecheck()
        -- Armed at the first park only, or a chatty client could extend the bound one
        -- edge at a time.
        if visit.answerArm == nil then armAnswerDeadline() end
        if announce then
            BBB:Print(BBB.LocaleLabel("SCANMSG_THROTTLE_BUSY",
                "Can't query the auction house right now. Wait a few seconds."))
        end
        notifyScanState()
        return true
    end
    visit.waitingForThrottle = false
    visit.requested, visit.sent = true, true
    -- Through a gate read open the request leaves the client in the call. Retail and WoW
    -- Forever alone: MoP Classic keeps its one re-send after a drop.
    visit.sentOpen = gate == true and retailOrForever()
    -- The list loaded now, which an event may still find before the answer comes.
    visit.before = retailOrForever() and listCountNow() or nil
    sendingOwn = true
    local ok = pcall(replicate)
    sendingOwn = false
    if not ok then
        settle("replicate-refused", false)
        return false
    end
    -- The house's kind is noted on WoW Forever alone (otherMarketWait).
    local ownKind
    if onForever() then ownKind = visit.houseKind or false end
    setOwnAsked(noteAsked(visit.region, visit.house, ownKind))
    -- The request is on the wire and the server owes an answer: re-armed over the
    -- park's deadline, so the visit gets its own whole deadline.
    armAnswerDeadline()
    if announce then
        BBB:Print(BBB.LocaleLabel("SCANMSG_START_FULL", "Reading the whole auction house…"))
    end
    -- Told as it leaves, whoever sent it: the wait for the answer is the scan's longest part.
    notifyScanState()
    return true
end

-- Open a visit, if this client and install have one to open. Answers the visit or nil.
-- `foreign` opens one over another addon's answer already in hand (readForeign): no
-- request, so no allowance to wait on, and never at a goblin house's own market.
beginVisit = function(manual, foreign)
    if not replicateLaneSupported() then return nil end
    -- Capability and consent before anything reaches the wire, through the seam the
    -- legacy lane opens on (ScanSweepAllowed).
    local region = BBB:GetUploadRegionKey()
    -- The ruleset checkpoint (ConfirmRulesetKey), asked whatever the gate answers: a
    -- contradiction re-keys the session here. A refusal re-reads the region, and a
    -- region that still cannot be confirmed opens nothing, since the visit would spend the
    -- account's allowance on a market the store then refuses.
    if region and type(BBB.ConfirmRulesetKey) == "function"
        and not BBB:ConfirmRulesetKey(region) then
        region = BBB:GetUploadRegionKey()
        if region and not BBB:ConfirmRulesetKey(region) then region = nil end
    end
    if not region or not BBB:ScanSweepAllowed(region) then
        if manual then
            if not region and type(BBB.ForeverRulesetUnreadable) == "function"
                and BBB:ForeverRulesetUnreadable() then
                -- /bbb status's sentence for this refusal, so the two agree.
                BBB:Print(BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE",
                    "Collection is off because the game does not say whether this WoW"
                    .. " Forever realm is hardcore") .. ".")
            elseif not region or not BBB:HasSweepLane(region) then
                BBB:Print(BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                    "Auction scan sharing is not available for this game version or region")
                    .. ".")
            elseif BBB:CollectionPolicyUnwritten() then
                -- No policy in AppData.lua: the app's sync is still to land, or its sign-in.
                BBB:Print(BBB:PolicyUnwrittenText() .. ".")
            elseif answersTrue("RetailOwnScanMarket", region) then
                -- A Retail scan is collected by no one, so its shut lane is not worded
                -- as a collection.
                BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_OFF",
                    "Scans are off on this install: open the BootyBayBroker desktop app"
                    .. " and follow its prompts, then /reload."))
            else
                BBB:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                    "Auction scans are not collected; open the BootyBayBroker"
                    .. " desktop app and follow its prompts, then /reload") .. ".")
            end
        end
        return nil
    end
    if identityRefused(manual) then return nil end
    -- A manual scan needs an auctioneer (as StartScan): a request away from one spends
    -- the allowance on nothing, so only a house known open is asked (houseSeenNow).
    if manual and not houseSeenNow() then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
        return nil
    end
    -- A neutral house is a market of its own: banked under its own key where this client
    -- may (houseTag), else the visit stands down, by Scanner.lua's reading
    -- (IsNeutralAuctionHouse), positive only. Said only to a player who asked, in
    -- StartScan's words.
    -- Where its rows may go (sweepDestination), decided now and confirmed at the first send;
    -- another addon's answer is kept on this computer whatever the lane.
    local dest = not foreign and sweepDestination(region) or nil
    local house = houseTag(dest)
    if not house and answersTrue("IsNeutralAuctionHouse") then
        if manual then sayNeutralHouse() end
        return nil
    end
    -- On WoW Forever a house the reading cannot name is asked nothing and spends nothing
    -- (IsUnidentifiedAuctionHouse).
    if answersTrue("IsUnidentifiedAuctionHouse") then
        if manual then sayUnidentifiedHouse() end
        return nil
    end
    -- Inside the allowance window nothing is asked or written: the last answer is still
    -- the freshest reading. Nor while a request to another market is owed its answer
    -- (otherMarketWait): a visit still waiting on that answer stands, and banks it under
    -- its own key. Said only to a player who asked, with the wait.
    if foreign then
        if house then return nil end
    else
        local wait = allowanceWait() or otherMarketWait(region, house)
        if wait then
            if manual then sayAllowanceWait(wait) end
            return nil
        end
    end
    -- An answered visit still packing or resolving (another house's: the opening adopts
    -- its own) settles now on what it read, under its own key. The lane holds one visit,
    -- and this request replaces the listing its queued rows would be re-read from.
    if visit and visit.read then finishVisitNow() end
    generation = generation + 1
    -- Read once per visit and shared by every bank site, so the read and the retry cannot
    -- cap one export at two ceilings.
    local rowCap = maxRows()
    -- Where the sweep is the edition's price feed, an incomplete export is whole items
    -- (keepWholeItems); elsewhere it is a quarantined observation that keeps the prefix
    -- and still earns the delivery window.
    local wholeItems = records.sweepIsFeed()
    -- A feed-edition visit that writes no export (another addon's answer, or rows kept on
    -- this computer) takes no cap: the cap bounds only what an upload carries, and such a
    -- visit holds every listing for its level pass (readMarket sets its cap to the house's).
    local keptHere = wholeItems and (foreign or dest == "kept" or dest == "local") or nil
    -- A Retail market's visit keeps prices alone (the price-only read).
    local priceOnly = answersTrue("RetailOwnScanMarket", region)
    -- Each listing's variant, read where the sweep is the feed (WoW Forever): for an upload
    -- whose helper reads the variant cell, and for a sweep kept on this computer where its
    -- versions' prices are kept too. The shipped table's items, else nil.
    local variants = nil
    if keptHere then
        variants = keepsVersions() and variantRead.reads() and variantRead.items() or nil
    elseif wholeItems and not priceOnly and type(records.variantsOpen) == "function"
        and records.variantsOpen() then
        variants = variantRead.items()
    end
    visit = {
        generation = generation,
        region = region,
        priceOnly = priceOnly or nil,
        -- Another addon's answer, kept in the local store alone (readForeign).
        foreign = foreign or nil,
        dest = dest,
        -- The price-only read's own state: each item's verdict, the items with a listing
        -- out of contract, and the listings that named no item.
        verdicts = priceOnly and {} or nil,
        withheld = priceOnly and {} or nil,
        unnamed = 0,
        -- "Neutral" for a goblin house keyed as its own market, else nil; carried to the
        -- record's key and the store, and re-read only while the request is unsent.
        house = house,
        -- Which house that is (houseKind), re-read with the tag: an opening or a re-send
        -- is this visit's only at the house its request went to.
        houseKind = houseKind(),
        manual = manual and true or false,
        -- Begun under a revocation: the lane it was shaped for keeps its rows here.
        underRevocation = marketRevoked() or nil,
        startedAt = BBB:ServerNow(),
        requested = false,
        waitingForThrottle = false,
        read = false,
        rowCap = not keptHere and rowCap or nil,
        wholeItems = wholeItems,
        keptHere = keptHere,
        -- Raised by either cap site, read by settleRead and settle.
        truncated = false,
        -- Raised by readRows when an unbounded read left the tail unread: prices are a slice.
        tailUnread = false,
        rows = {},
        -- The resolve queue and its per-item index (queuePending).
        pending = {},
        pendingByItem = {},
        pendingCount = 0,
        -- How many of `pendingCount` were read past the cap (queuePending).
        tailPendingCount = 0,
        -- Items the client refused to load, in order (refuseItem), and after them those
        -- with a queued listing the list no longer holds (retryEntry), each once.
        refusedItems = {},
        replaced = {},
        wanted = {},
        -- The items read by their figures with no data loaded, asked for once the scan is over.
        metUnloaded = {},
        loadLater = {},
        priceMap = {},
        -- The seam's packer when the helper reads the packed export, else nil; constant
        -- within a session. A price-only visit packs no row, nor one the local store
        -- takes alone.
        packer = not priceOnly and not foreign and dest ~= "kept" and not keptHere
            and records.newPacker() or nil,
        variants = variants,
        -- What a sweep kept here files its versions in (variantRead.file), and the queued
        -- entries that wait for a link alone.
        versions = variants and keptHere and { units = {}, counts = {}, gone = {} } or nil,
        linkCount = 0,
        variantRows = 0,
        variantGaps = 0,
        variantUnread = 0,
        -- Held rows per item, the items in the order first held, and the items with a
        -- listing the export cannot carry: what keepWholeItems chooses from.
        itemRows = {},
        itemOrder = {},
        partialItems = {},
        uniqueCount = 0,
        listingsSeen = 0,
        unresolved = 0,
        passes = 0,
        resolveStartedAt = nil,
        -- Whether the visit met an auction house (houseSeenNow, noteHouseSeen); its
        -- record opens only then.
        houseSeen = houseSeenNow(),
    }
    if visit.houseSeen then visit.record = beginVisitRecord() end
    return visit
end

-- ── Event handlers ──────────────────────────────────────────────────────────

-- The parked request goes out as a first request does, a re-send a drop parked included.
-- Only on a gate read open, so `requested` is cleared only where the send can go.
local function sendParkedRequest()
    visit.requested = false
    requestMarket(visit.manual and not visit.shown)
    notifyScanState()
end

-- The auction house opened. A new visit supersedes whatever the last one left: the
-- generation bump stands every earlier timer down.
function BBB:OnReplicateAuctionHouseShow()
    if not replicateLaneSupported() then return end
    -- Before every gate: a manual visit sent before this opening stands when autoscan is
    -- off or nothing new may be asked, and from here it is at an auctioneer.
    houseOpen = true
    readForeignAsked()
    local tag, kind = houseTag(visit and visit.dest), houseKind()
    -- A visit whose request has not gone out will ask THIS house, so it takes this
    -- house's tag and kind (and its record the matching key) before the record opens.
    if visit and not visit.requested then
        visit.house, visit.houseKind = tag, kind
        if visit.record then visit.record.key = recordKey() end
    end
    noteHouseSeen()
    -- At the house its request went to (the same tag and kind), a visit the server is
    -- answering, or still owes an answer inside its deadline, is this opening's too: a
    -- second request then could replace the list part-way through the read, and an
    -- answered visit settles on its own. Its record is open again. Any other house is
    -- another visit's (beginVisit): one that cannot be told never takes over a faction
    -- house's visit, nor the reverse.
    local owed = visit and visit.requested and not visit.read and not answerOverdue()
    if visit and tag == visit.house and kind == visit.houseKind and (visit.read or owed) then
        if visit.record then visit.record.ahClosedAt = nil end
        -- A re-send parked at the close goes out at this opening, as the ready edge would
        -- send it: nothing at an opening is sure to raise that edge. A shut gate keeps it
        -- parked for the edge.
        if visit.waitingForThrottle and not visit.read and throttleReady() ~= false then
            sendParkedRequest()
        end
        return
    end
    -- A visit still owed its answer stands at any other house: the list that comes is its
    -- own house's, and this one is asked nothing over it.
    if owed then return end
    -- The automatic scan's rule (Bridge.lua AutoscanEnabled), read here because
    -- Scanner.lua's reader sits behind the legacy-client stand-down; unreadable is not
    -- consent. The manual StartReplicateScan stays ungated.
    if not self:AutoscanEnabled() then return end
    -- A scan nothing uploads waits for the player to rest where a price is held (ScanRest.lua,
    -- Retail and WoW Forever), with no visit open: it comes back through StartReplicateScan.
    if not visit and type(shared.restBeforeScan) == "function" and shared.restBeforeScan() then
        if onForever() then pcall(late.startHeld) end
        return
    end
    -- Automatic capture, silent like the legacy lane.
    if not beginVisit(false) then return end
    requestMarket()
    notifyScanState()
end

-- `/bbb scan` and the panel's Scan now, routed here by Scanner.lua's StartScan on a
-- modern-house client. The automatic start is this file's AUCTION_HOUSE_SHOW listener.
function BBB:StartReplicateScan(manual, shown)
    if not replicateLaneSupported() then return end
    -- A visit older than the deadline is not in flight, whatever its timer did (the half
    -- of the bound that needs no timer). Settled silently: a fresh scan is the answer.
    if visit and answerOverdue() then settleAnswerTimeout(false) end
    if visit then
        -- A visit is in flight: adopt it as manual so its verdict reaches the player, and
        -- ask for nothing more (one replicate per allowance).
        if manual then
            visit.manual = true
            visit.shown = shown == true
            if not visit.requested then
                -- Parked on the throttle: the command is a fresh try at the gate.
                requestMarket(not visit.shown)
            elseif not visit.shown then
                self:Print(BBB.LocaleLabel("SCANMSG_ALREADY_RUNNING",
                    "A scan is already running. It will report when it finishes."))
            end
        end
        return
    end
    -- The Scan tab's own press over an allowance spent by an answer that refreshed nothing at
    -- this market reads the house page by page instead (BrowseWalk.lua); a press while one
    -- reads asks nothing more.
    if manual and shown == true and type(self.BrowseWalkState) == "function" then
        local okState, walking = pcall(self.BrowseWalkState, self)
        if not okState or walking ~= nil then return end
        local okOffer, offered = pcall(self.BrowseWalkOffered, self)
        if okOffer and offered == true then
            pcall(self.StartBrowseWalk, self)
            return
        end
    end
    if not beginVisit(manual and true or false) then return end
    visit.shown = manual and shown == true
    requestMarket(manual and not visit.shown)
    notifyScanState()
end

-- Whether the auction house was seen to close since it last opened (Scanner.lua's
-- reading): false only after an observed close, so a request parked before the session's
-- first opening, or across a /reload at the house, is not taken for one sent away.
local function houseSeenClosed()
    local f = BBB.IsAuctionHouseOpen
    if type(f) ~= "function" then return false end
    local ok, open = pcall(f, BBB)
    return ok and open == false
end

-- Whether the house now read is the one the visit's request went to, by tag and kind.
local function atVisitsHouse()
    return houseTag(visit.dest) == visit.house and houseKind() == visit.houseKind
end

-- The throttled message window reopened (the edge, or the park's re-read finding it
-- open): the parked request goes out; a second ready edge asks for nothing (`requested`
-- is set).
function BBB:OnReplicateThrottleReady()
    if not visit or not visit.waitingForThrottle or visit.read then return end
    -- A player who asked hears the start; a still-shut gate parks again silently.
    if throttleReady() == false then return end
    -- No auctioneer to ask (beginVisit's rule): a first request settles unsent, its
    -- allowance unspent; a re-send stays parked for an opening, and the deadline still
    -- bounds the first request's answer.
    if houseSeenClosed() then
        if not visit.requested then
            local manual = visit.manual
            settle("ah-closed", false)
            if manual then
                BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
                    "Open the auction house first. A scan reads the auctioneer's listing."))
            end
        end
        return
    end
    -- A re-send asks the house now open, so it waits for the visit's own.
    if visit.requested and not atVisitsHouse() then return end
    -- An event held back while the gate was shut is the first request's answer once it is open
    -- (oldListStands), so nothing is asked again.
    if visit.requested and visit.heldBack then
        BBB:OnReplicateListUpdate()
        if not visit or visit.read then return end
    end
    sendParkedRequest()
end

-- The re-send a drop owes, if the request is still unanswered: sent now, or parked for
-- the ready edge on a shut gate.
local function resendAfterDrop()
    if not visit or not visit.requested or visit.read then return end
    -- A shut gate, a closed house and another house park alike: the ready edge sends
    -- only at the auctioneer the first request went to.
    if throttleReady() == false or houseSeenClosed() or not atVisitsHouse() then
        -- `requested` stays set: the first request may still be answered while parked.
        visit.waitingForThrottle = true
    else
        visit.requested = false
        requestMarket(false)
    end
    notifyScanState()
end

-- A throttled message was dropped. Evidence, never a verdict: the event is global to the
-- throttled message system and names no message. On Retail and WoW Forever a request
-- that went out through a gate read open had left the client, so the drop is another
-- sender's: nothing is noted and nothing is sent again, however long the answer takes.
-- Any other request may have been the one dropped: it is noted and, once per visit, sent
-- again if no answer has come by the end of the grace; the answer deadline still decides
-- (settleAnswerTimeout names the drop).
function BBB:OnReplicateThrottleDropped()
    if not visit or not visit.requested or visit.read then return end
    if visit.sentOpen then return end
    visit.dropSeen = true
    if visit.resent then return end
    visit.resent = true
    local forGeneration, forArm = visit.generation, visit.answerArm
    local armed = BBB.ClientAfter
        and BBB.ClientAfter(REPLICATE_RESEND_GRACE_SECONDS, function()
            if visit and visit.generation == forGeneration and visit.answerArm == forArm then
                resendAfterDrop()
            end
        end)
    if not armed then resendAfterDrop() end
end

-- The auction house closed, so this lane's visit record is dated (/bbb status reads an
-- undated record as a visit in progress). Called by Scanner.lua's OnAuctionHouseClosed,
-- this lane's one route to the event. Only the lane's own latest record, and only once.
function BBB:OnReplicateAuctionHouseClosed()
    if not replicateLaneSupported() then return end
    houseOpen = false
    if foreignAsked and foreignAsked.unread then foreignAsked.closed = true end
    -- A read still in progress finishes first, while the answer is still readable; a
    -- price-only read reads on in its turns while the list still answers.
    completeReadNow(true)
    local scanner = scannerSection()
    local record = scanner and scanner.lastVisit
    if type(record) ~= "table" or record.lane ~= "replicate" then return end
    if record.ahClosedAt ~= nil then return end
    record.ahClosedAt = BBB:ServerNow()
end

-- The session is ending (its timers die with the UI): the visit settles now
-- (finishVisitNow). Through the fan-out, never RegisterEvent.
function BBB:OnReplicatePlayerLogout()
    if not replicateLaneSupported() then return end
    finishVisitNow()
end

-- Whether another addon's answer to `asked` is this house's own market: Retail or WoW
-- Forever, a request this session noted with its market known, at the house open now by
-- region, tag and kind, never a goblin house's, and no request of ours to another market
-- still owed its answer (otherMarketWait): the list may be that one's.
local function foreignReadable(asked)
    if type(asked) ~= "table" or asked.unread or asked.restored or asked.house ~= nil then
        return false
    end
    if asked.kind == nil or asked.kind == "neutral" then return false end
    -- On WoW Forever, once the install has proven it reads a faction house, only one noted
    -- so with the request and read so now (below); Retail's reading is no house at all.
    if asked.kind ~= "faction" and answersTrue("FactionHouseReadProven") then return false end
    if not retailOrForever() or not houseSeenNow() then return false end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" or region ~= asked.region or houseTag() ~= nil
        or (houseKind() or false) ~= asked.kind then
        return false
    end
    return otherMarketWait(region, nil) == nil
end

-- For ScanRest.lua: where this lane's sweep would go, and whether another addon's whole-market
-- request is still owed the answer it may be read by.
shared.sweepDestination = sweepDestination
function shared.foreignScanOwed()
    local age = foreignAsked and stampAge(foreignAsked.at, BBB:ServerNow())
    return age ~= nil and age <= answerDeadline()
end

-- Read another addon's answer to `asked` as the player's own scan: a visit opened
-- answered, through the reader, caps and whole-read rule of the lane's own, that sends
-- nothing. It carries the request's noted kind to the bank (settle).
local function readForeign(asked)
    if not beginVisit(false, true) then return end
    visit.requested, visit.read = true, true
    visit.askedKind = asked.kind
    local forGeneration = visit.generation
    local ok = pcall(function()
        noteHouseSeen()
        readMarket()
    end)
    if not ok then settleRaisedRead(forGeneration) end
end

-- The market arrived. Read it once: the client may fire this again for the same result
-- set. On Retail and WoW Forever an event over no listing is no answer, ours or another
-- addon's: a slow house fires dozens before its list comes, and the request stays owed. Nor is
-- one that finds the list from before the request (oldListStands).
-- Only into a visit whose own request went out: a parked visit's tag names the house
-- it will ask, and a late answer is another house's listing. Another addon's answer
-- (noteForeignRequest) spends the account's allowance all the same, so the window is
-- stamped: only for an answer such a request preceded inside the answer bound, since the
-- client may fire an old list again; with no visit of ours open, one at the market its
-- request was made at is read as the player's own scan (foreignReadable, readForeign).
-- So does an answer to our own request that came after its visit gave up (ownAsked),
-- inside the allowance window of that request, stamped at the request: the server's
-- window began there, so an old list fired again cannot hold the next scan past it. The
-- list is not read, since its visit has ended. A request this update cannot be laid to
-- stays owed (otherMarketWait). While a list is read its events are let go before anything is
-- asked of the client, which can fire thousands of them a frame.
function BBB:OnReplicateListUpdate()
    restoreAsked()
    if visit and visit.requested and visit.read then return end
    if retailOrForever() and (listCountNow() or 0) < 1 then
        if visit and visit.requested then visit.emptyHeard = true end
        return
    end
    if not visit or not visit.requested then
        local now, own, asked = BBB:ServerNow(), ownAsked, foreignAsked
        local age = asked and stampAge(asked.at, now)
        local ownAge = own and stampAge(own.at, now)
        if age and age <= answerDeadline() then
            if oldListStands(asked) then return end
            local readable = not visit and foreignReadable(asked)
            setForeignAsked(nil)
            setOwnAsked(nil)
            stampAllowance(true)
            if readable then readForeign(asked) end
            notifyScanState()
        elseif ownAge and ownAge < REPLICATE_ALLOWANCE_SECONDS then
            setOwnAsked(nil)
            stampAllowance(nil, own.at)
            notifyScanState()
        end
        return
    end
    if oldListStands(visit) then return end
    setForeignAsked(nil)
    setOwnAsked(nil)
    visit.read = true
    local forGeneration = visit.generation
    -- Contained like a read turn: once `read` is set the answer deadline no longer
    -- reaches the visit.
    local ok = pcall(function()
        -- An answer is the auction house heard from, so a banked market gets its own
        -- record; opened before the read, which notes its count there.
        noteHouseSeen()
        -- The allowance is spent the moment the server answers, so the window is stamped
        -- here.
        stampAllowance()
        -- Its rows are read from here to the write, under the lane as it stands now.
        if not laneHolds(visit) then
            settle("no-consent", false)
            return
        end
        readMarket()
    end)
    if not ok then settleRaisedRead(forGeneration) end
end

-- A row's item finished loading: re-read only the rows waiting on that item, and settle
-- once the queue empties after the read. Items are asked for during the read, so an edge
-- can empty the queue before the read ends; the read's last turn settles that one.
function BBB:OnReplicateItemDataLoaded(_, itemID, success)
    if not visit or visit.pendingCount == 0 or visit.settleOwed then return end
    itemID = tonumber(itemID)
    -- Only for an item this visit asked about: the event is global.
    if not itemID or not visit.wanted[itemID] then return end
    -- `success` false only; a client that sends no second value has not refused.
    if success == false then
        if visit.readFinished then
            refuseItem(itemID)
        else
            -- Refused at the read's end (finishRead), so the item's rows the read has
            -- yet to meet leave the queue with it.
            local early = visit.refusedDuringRead or {}
            visit.refusedDuringRead = early
            early[#early + 1] = itemID
        end
    else
        sweepItem(itemID)
    end
    if visit.pendingCount == 0 and visit.readFinished then
        visit.unresolved = 0
        settleRead()
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- Reached from Scanner.lua's InitScanner, under ScanSweepAllowed like this lane's visits.
-- Both listeners ask replicateLaneSupported themselves, so they are registered whatever
-- it answers at login (a house named later is still this lane's); the private frame is
-- wired by the first request (wireEvents).
function BBB:InitReplicateScan()
    -- Through the fan-out, never RegisterEvent (AceEvent binds one handler per event),
    -- at priority 10 beside the owned-auction request.
    if type(self.AddEventListener) == "function" then
        self:AddEventListener("AUCTION_HOUSE_SHOW", "OnReplicateAuctionHouseShow", 10)
        -- The logout half of completeReadNow; Scanner.lua forwards the close.
        self:AddEventListener("PLAYER_LOGOUT", "OnReplicatePlayerLogout")
    end
    -- Another addon's whole-market request, heard through a post-hook on the client's own
    -- member (noteForeignRequest).
    local hook = rawget(_G, "hooksecurefunc")
    if not replicateHooked and type(hook) == "function" and houseCall("ReplicateItems") then
        replicateHooked = pcall(hook, rawget(_G, "C_AuctionHouse"), "ReplicateItems",
            function() pcall(noteForeignRequest) end)
    end
    restoreAsked()
    -- Called with no key when this session's exports are withdrawn: none is left for a
    -- reload to write.
    shared.registerExportStoredListener(function(key)
        if key == nil then unsavedKeys = {} end
    end)
end

-- The desktop app's policy was accepted mid-session, from whatever load (Bridge.lua
-- appInfoAccepted): a visit whose answer is being read is held to its destination's lane
-- as it now stands (laneHolds), so every row it writes was read under that lane.
function BBB:ReplicateLaneMoved()
    if not visit then return end
    -- A revocation that lands on a visit ends it at once, read or not yet answered; one in
    -- force since the visit began is the lane it was shaped for.
    if marketRevoked() then
        if visit.underRevocation then return end
        visit.spoiled, visit.revoked = true, true
        settle("no-consent", false)
        return
    end
    visit.underRevocation = nil
    if visit.read and not laneHolds(visit) then settle("no-consent", false) end
end

-- Whether this client's scan lane is this one, for Scanner.lua's routing.
function BBB:ReplicateLaneSupported()
    return replicateLaneSupported()
end

-- Whether the open auction house is a neutral goblin house this lane scans as its own
-- market (neutralHouseKeyed), for the surfaces that would otherwise say it is not scanned.
-- IsNeutralAuctionHouse keeps its own meaning for the refusals that read it.
function BBB:NeutralHouseKeyed()
    return neutralHouseKeyed()
end

-- Clear the region of the visit in flight when it no longer agrees with the live WoW
-- Forever ruleset reading (RulesetAgrees), so the visit settles as a "ruleset" refusal
-- and writes nothing. Only a disagreeing region is cleared. For Core's
-- ResetRulesetIdentity.
function BBB:ResetReplicateVisitRegion()
    if not visit or not visit.region then return end
    local agrees = true
    if type(BBB.RulesetAgrees) == "function" then
        local ok, answer = pcall(BBB.RulesetAgrees, BBB, visit.region)
        agrees = ok and answer == true
    end
    if not agrees then visit.region = nil end
end

-- Whether this session stored a sweep of this lane's under the record key `key`, which
-- only the next reload or logout writes out (unsavedKeys), for the dock's save sentence.
function BBB:ReplicateSweepUnsaved(key)
    return type(key) == "string" and unsavedKeys[key] == true
end

-- Seconds until the account's replicate allowance refills, or nil (allowanceWait), for
-- Scanner.lua's OnAuctionHouseShow.
function BBB:ReplicateThrottleWait()
    if not replicateLaneSupported() then return nil end
    return allowanceWait()
end

-- Whether the allowance window now open was spent by another addon's answer
-- (stampAllowance's `foreign`), for the dock's verdict: the last visit on record is not
-- that window's. A stamp that does not say is this lane's, the only kind an earlier build
-- wrote.
function BBB:ReplicateWindowForeign()
    if not replicateLaneSupported() or not allowanceWait() then return false end
    local scanner = scannerSection()
    return scanner ~= nil and scanner.lastReplicateForeign == true
end

-- How many listings this house's last scan read, or false with none on record. A goblin house's
-- own market has none on this client.
local function lastListings()
    if visit.lastListings == nil then
        local n = visit.house == nil and BBB.ClientCall(BBB.GetLastScanListings, BBB) or nil
        visit.lastListings = type(n) == "number" and n >= 1 and n or false
    end
    return visit.lastListings
end

-- The visit in flight as a copy of its scalars, or nil.
function BBB:ReplicateScanState()
    if not visit then return nil end
    local keepOpen = nil
    local seen = tonumber(visit.listingsSeen) or 0
    local waiting = visit.pendingCount - visit.linkCount
    -- What the read is measured against, on every surface: the list itself, save while its count
    -- stands on a batch's edge and more may come (listEnd, priceEnd). The game names no total, so
    -- there it is this house's last scan where that read more, and a first scan has no measure.
    local arriving = visit.read and not visit.readFinished and seen > 0
        and seen % LIST_BATCH == 0 and retailOrForever()
    local last = arriving and lastListings()
    local expected = math.max(seen, last or 0)
    local percent = nil
    if visit.read and seen > 0 and (last or not arriving) then
        percent = floor(math.max(0, (visit.readCursor or 0) - waiting) * 100 / expected)
    end
    if visit.read and not visit.readFinished then
        local remaining = (tonumber(visit.listingsSeen) or 0) - (visit.readCursor or 0)
        if visit.priceOnly then
            keepOpen = remaining > 0
        elseif visit.keptHere then
            keepOpen = remaining > UNBOUNDED_READ_ROWS_MAX
        else
            local cap = visit.rowCap
            keepOpen = remaining > math.min(UNBOUNDED_READ_ROWS_MAX,
                math.max(0, cap - #visit.rows) + floor(cap / 4))
        end
        -- A pause between batches, which a close would cut.
        if arriving and not visit.priceOnly then keepOpen = true end
    end
    return {
        region = visit.region,
        manual = visit.manual,
        requested = visit.requested,
        waitingForThrottle = visit.waitingForThrottle,
        -- Whether the answer has arrived: "waiting" and "reading" are different phases.
        read = visit.read and true or false,
        -- Another addon's answer, read with no request of this lane's.
        foreign = visit.foreign and true or false,
        -- A price-only visit holds no row: the listings read so far.
        rows = visit.priceOnly and (visit.readCursor or 0) or #visit.rows,
        -- Listings read so far, past the rows held too.
        listingsRead = visit.readCursor or 0,
        -- Whether a close now would leave listings unread: more remain than the close's own
        -- read takes (readRows' unbounded bounds); a price-only read ends at any close.
        keepOpen = keepOpen,
        -- Rows still waiting on their item; one waiting for its link alone is read and priced.
        pending = waiting,
        -- How many listings the read is measured against and how far it is in percent, the one
        -- share every surface shows; nil before the answer and while there is no measure.
        listingsExpected = expected,
        percent = percent,
        -- Every listing handed over is read, and the house may send more (listEnd, priceEnd).
        more = visit.read and not visit.readFinished and seen > 0
            and (visit.readCursor or 0) >= seen or nil,
        passes = visit.passes,
        listingsSeen = visit.listingsSeen,
    }
end

-- Whether `record` is the record of the visit in flight. Another addon's answer and a
-- visit begun away from an auctioneer run over an older last visit.
function BBB:ReplicateVisitRuns(record)
    return visit ~= nil and record ~= nil and visit.record == record
end

-- A copy of a record's id list, bounded like the list itself; nil for anything else.
local function copyIds(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, math.min(#list, UNRESOLVED_ITEM_IDS_MAX) do out[i] = list[i] end
    return out
end

-- The last visit's verdict from scanner.lastVisit (either lane; `lane` says which), as a
-- copy of its scalars. Read-only: reachable from a paint pass.
function BBB:ReplicateLastVisit()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    local record = scanner.lastVisit
    if type(record) ~= "table" then return nil end
    return {
        lane = record.lane,
        visitStartedAt = record.visitStartedAt,
        -- With visitStartedAt, the visit's duration; nil while the house is open.
        ahClosedAt = record.ahClosedAt,
        key = record.key,
        listingsSeen = record.listingsSeen,
        -- What the visit read and priced (settle): "whole" where the store took a read of
        -- every listing, "none" where a read that stopped short priced nothing; the items
        -- withheld from a whole read; and the rows its export carries.
        listingsRead = record.listingsRead,
        priced = record.priced,
        -- The close's own read left listings unread (completeReadNow, settle).
        cutByClose = record.cutByClose,
        withheldItems = record.withheldItems,
        sharedRows = record.sharedRows,
        rowsBanked = record.rowsBanked,
        unresolved = record.unresolved,
        unresolvedItemIds = copyIds(record.unresolvedItemIds),
        loadRefusedItems = record.loadRefusedItems,
        variantRows = record.variantRows,
        variantGaps = record.variantGaps,
        variantUnread = record.variantUnread,
        stopReason = record.stopReason,
        addonVersion = record.addonVersion,
        -- "foreign": the visit read another addon's answer.
        origin = record.origin,
    }
end

-- The server instant of the account's last answered whole-market request, whoever asked
-- (stampAllowance, and the newest stamp an earlier build kept per character), or nil.
function BBB:ReplicateLastAnsweredAt()
    if not replicateLaneSupported() then return nil end
    local scanner = scannerSection()
    if not scanner then return nil end
    local newest = nil
    local function consider(stamp)
        local at = tonumber(stamp)
        if at and at == at and at > 0 and at < 2 ^ 53 and (not newest or at > newest) then
            newest = at
        end
    end
    consider(scanner.lastReplicateAt)
    if type(scanner.lastReplicateBy) == "table" then
        for _, stamp in pairs(scanner.lastReplicateBy) do consider(stamp) end
    end
    return newest
end
