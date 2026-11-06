-- ReplicateScan.lua — the whole-market scan lane of the modern auction house:
-- C_AuctionHouse.ReplicateItems(), which Blizzard's documentation names the replacement
-- for a getAll query (the search family is capped and not for whole-market reads). WoW
-- Forever ships only the modern house; MoP Classic 5.5.4 ships both and the realm decides
-- (replicateLaneSupported). Per-edition behaviour (row cap, price window, keys, upload) is
-- read through accessors that already answer per edition.
-- Not a second record writer: rows reach disk only through BBB.ScanRecords.store (the
-- seam over ScanStore.lua's StoreExport) and its packer, so the export has the one shape
-- savedvars.rs and the strict ingest schema admit. Not a second consent surface:
-- ScanSweepAllowed is asked when a visit opens and again at the write.
-- A visit: AUCTION_HOUSE_SHOW asks (or parks on the throttle), the system-ready event
-- sends once, REPLICATE_ITEM_LIST_UPDATE delivers, ITEM_DATA_LOAD_RESULT resolves uncached
-- rows, and the answer deadline settles a server that says nothing. One replicate per
-- visit: the server allows about one per fifteen minutes. Events ride a private frame,
-- since AceEvent binds one handler per event and other modules hold two of these.

local _, BBB = ...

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

-- How long the lane waits for the server's answer (the park on the throttle, or the sent
-- request) before giving the visit up: neither has an exit if the server says nothing.
-- Two minutes is an order of magnitude over an observed answer and inside one visit; it
-- is not the fifteen-minute allowance, which is a different wait.
local ANSWER_DEADLINE_SECONDS = 120

-- How long a dropped-message report waits for our own answer before the request is sent
-- again: the report names no message, and a second request while ours is in flight
-- could replace the list part-way through the read.
local REPLICATE_RESEND_GRACE_SECONDS = 15

-- How long after an answered replicate the server answers another: a fifteen-minute
-- throttle per character, by the owner's reading in game, which overrides the research
-- matrix's "account-wide". A request inside it is ignored, not refused (see allowanceWait).
local REPLICATE_ALLOWANCE_SECONDS = 900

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

-- ── Reading the client without trusting it ──────────────────────────────────

-- The editions this lane may serve (a conjunct: the generation read decides whether this
-- realm runs the modern house): forever (modern house only) and mists (both houses ship;
-- a realm on the legacy house is the crawl's). Other editions never load this file.
local LANE_VERSIONS = { forever = true, mists = true }

-- Whether this client has this lane: the one place it is decided (Scanner.lua asks through
-- BBB:ReplicateLaneSupported). The edition, through the version accessor (Constants
-- re-reads the interface number until the client answers), and the house, through
-- BBB:AuctionGeneration(), the sole discriminator. Only a positive "modern" opens the lane:
-- a whole-market request spends the character's allowance whether or not the house answers.
local function replicateLaneSupported()
    local f = BBB.GetGameVersion
    if type(f) ~= "function" then return false end
    local ok, version = pcall(f, BBB)
    if not ok or not LANE_VERSIONS[version] then return false end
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
    if type(region) ~= "string" or answersTrue("LocalSweepOnlyMarket", region) then
        return false
    end
    return true
end

-- The house tag a visit carries to its store: "Neutral", or nil for the player's faction.
local function houseTag()
    if neutralHouseKeyed() then return "Neutral" end
    return nil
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
        return region .. "/" .. BBB:GetRealmKey()
    end)
    return keyed and key or nil
end

-- The durable visit record (scanner.lastVisit), as Scanner.lua writes it: shared fields
-- are spelled the same so one reader serves both lanes; `lane`, `listingsSeen`,
-- `unresolved`, `unresolvedItemIds` and `loadRefusedItems` are this lane's. Not read by
-- the desktop.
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
    scanner.lastVisit = record
    return record
end

local function noteVisit(field, value)
    local record = visit and visit.record
    if record then record[field] = value end
end

-- Whether an auction house is known open, by either reading. A manual scan sent before
-- the session's first opening asks no auctioneer (the manual guard refuses only on a seen
-- close), so its visit opens no record and keeps the last real visit's until the house
-- is seen (noteHouseSeen).
local function houseSeenNow()
    if houseOpen then return true end
    local f = BBB.IsAuctionHouseOpen
    if type(f) ~= "function" then return false end
    local ok, open = pcall(f, BBB)
    return ok and open == true
end

-- The visit in flight met the auction house (its opening, or an answer): its record
-- opens now.
local function noteHouseSeen()
    if not visit or visit.houseSeen then return end
    visit.houseSeen = true
    visit.record = beginVisitRecord()
end

-- The scanner section, which holds lastReplicateBy: each character's last answered
-- request, keyed "<Name>-<Realm>".
local function scannerSection()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    return scanner
end

-- This character's key in lastReplicateBy, or nil while the client cannot name it.
local function characterKey()
    local named, name = pcall(BBB.GetPlayerName, BBB)
    local realmed, realm = pcall(BBB.GetUploadRealmName, BBB)
    if not named or not realmed or type(name) ~= "string" or type(realm) ~= "string" then
        return nil
    end
    return name .. "-" .. realm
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

-- Seconds until the allowance this character's last answer spent refills, or nil when a
-- request would be answered or that cannot be told (the permissive reading; the answer
-- deadline bounds the rest).
local function allowanceWait()
    local scanner = scannerSection()
    local stamps = scanner and scanner.lastReplicateBy
    local key = characterKey()
    if type(stamps) ~= "table" or not key then return nil end
    local age = stampAge(stamps[key], BBB:ServerNow())
    if not age or age >= REPLICATE_ALLOWANCE_SECONDS then return nil end
    return REPLICATE_ALLOWANCE_SECONDS - age
end

-- Stamp this character's answered request. Every stamp whose window has passed, or that
-- allowanceWait could not read, goes, and so does the one account-wide stamp earlier
-- builds kept (lastReplicateAt).
local function stampAllowance()
    local scanner = scannerSection()
    if not scanner then return end
    scanner.lastReplicateAt = nil
    local now = BBB:ServerNow()
    if type(now) ~= "number" or now ~= now then return end
    local stamps = scanner.lastReplicateBy
    if type(stamps) ~= "table" then
        stamps = {}
        scanner.lastReplicateBy = stamps
    end
    for who, stamp in pairs(stamps) do
        local age = stampAge(stamp, now)
        if not age or age >= REPLICATE_ALLOWANCE_SECONDS then stamps[who] = nil end
    end
    local key = characterKey()
    if key then stamps[key] = now end
end

-- Tell surfaces this lane's state moved (Scanner.lua's hook), on every progress turn too,
-- so the dock does not sit on "waiting" through a long read. A raising listener costs only
-- its pcall.
local function notifyScanState()
    if type(BBB.OnScanStateChanged) == "function" then
        pcall(BBB.OnScanStateChanged, BBB)
    end
end

-- ── The extract ─────────────────────────────────────────────────────────────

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
-- an id past the protocol's range still names an item no export carries. The caller
-- resolves `info` and `timeLeftAt` once per pass.
local function extractRow(index, info, timeLeftAt)
    if not info then return nil, false, nil, true end
    local ok, _, _, count, _, _, _, _, minBid, _, buyoutPrice, _, _, _, _, _, _,
        itemID, hasAllInfo = pcall(info, index)
    if not ok then return nil, false, nil, true end
    local unnamed = type(itemID) ~= "number" or itemID ~= itemID or itemID <= 0
    -- hasAllInfo false: the item is not cached, and the row is not trustworthy until it
    -- is. Queued, not guessed.
    itemID = boundedInteger(itemID, 1, INT4_MAX)
    if hasAllInfo == false then return nil, false, itemID, unnamed end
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
    local band = BBB.ScanRecords and BBB.ScanRecords.timeLeftBand
    return {
        itemID,
        count,
        unitBuyout,
        floor(minBid / count),
        band and band(timeLeft) or 1,
    }, true, itemID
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
    -- rows past it are still held for the choice, up to visit.holdCap; elsewhere holdCap
    -- is the cap and the export is the prefix. visit.rowCap is always set by beginVisit,
    -- so a nil raises rather than banking.
    if #rows >= visit.rowCap then
        visit.truncated = true
        -- Past the hold an item can no longer be exported whole.
        if #rows >= visit.holdCap then
            visit.partialItems[itemID] = true
            return
        end
    elseif visit.packer then
        -- Packed as banked when the helper reads packed, so an export of these rows takes
        -- finished chunks; any other export is packed when it is chosen.
        visit.packer:add(row[1], row[2], row[3], row[4], row[5])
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
        if not entry.done then add(entry.itemID) end
    end
    return ids
end

-- The export ceiling through the seam (ScanStore.lua's scanMaxRows), so both lanes cap alike.
local function maxRows()
    return BBB.ScanRecords.maxRows()
end

-- An incomplete visit's export where the sweep is the edition's feed (WoW Forever),
-- chosen in place: only items whose every listing the visit holds, since the site
-- publishes each item a large incomplete sweep carries from the rows it carries and
-- keeps its last price for an item the sweep left out. Items are taken in the order the
-- visit first held them while the total stays within the cap, and one that would
-- overflow it is skipped while the walk goes on; an item with a listing refused, never
-- answered or past the hold is left out. A listing never read, or one whose item the
-- client never named, could belong to any item, so such a visit keeps nothing. Compacts
-- `current.rows` in banked order and recounts its items; answers whether any row went,
-- and whether the visit vouched (read every listing, each named), so the choice was made
-- from the whole market.
local function keepWholeItems(current)
    local partial = current.partialItems
    local vouched = not (current.readCursor and current.readCursor <= current.readLast)
    for i = 1, #current.refusedItems do partial[current.refusedItems[i]] = true end
    for i = 1, #current.pending do
        local entry = current.pending[i]
        if not entry.done then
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
    local rows, kept = current.rows, 0
    local held = #rows
    for i = 1, held do
        local row = rows[i]
        if admitted[row[1]] then
            kept = kept + 1
            rows[kept] = row
        end
    end
    for i = held, kept + 1, -1 do rows[i] = nil end
    current.uniqueCount = unique
    return kept ~= held, vouched
end

-- End the visit. `complete` says the lane holds the whole advertised market; `stopReason`
-- names the settling site:
--   "replicate-complete"    every advertised row was read
--   "replicate-row-cap"     the market holds more rows than the export ceiling, settled
--                           incomplete: on WoW Forever the export is the whole items that
--                           fit (keepWholeItems), which the site publishes, keeping its
--                           last price for the rest; elsewhere it is the prefix the cap
--                           admits, a quarantined observation
--   "replicate-unresolved"  the retry bound was spent with rows still unreadable
--   "replicate-timeout"     the server said nothing inside ANSWER_DEADLINE_SECONDS
--   "throttle-dropped"      the same deadline, after a dropped throttled message was
--                           reported while our request was outstanding
--   "replicate-refused"     the client raised on the request itself
--   "no-replicate-api"      the client publishes no ReplicateItems
--   "no-consent"            the gate had closed by the write
--   "neutral-house"         a parked request would have gone out at a goblin house this
--                           lane does not key (requestMarket)
--   "ruleset"               the WoW Forever ruleset reading moved under the visit
-- A visit with no rows writes no export (the one on disk stands) but still leaves a
-- verdict, so a surface never shows its pre-scan sentence over a visit the player watched.
-- Answers the reason the visit ended on, which a refusal may have put in place of
-- `stopReason`, so a caller never needs the record (an unseen visit has none).
local function settle(stopReason, complete)
    if not visit then return nil end
    local current = visit
    -- The handle is nil'd before anything that can raise, so a raise in the store cannot
    -- leave a visit to settle twice.
    visit = nil
    generation = generation + 1
    -- Whichever site settles an incomplete visit on the feed edition, its export is whole
    -- items within the cap.
    local chosen, vouched = false, false
    if not complete and current.wholeItems then chosen, vouched = keepWholeItems(current) end
    local rows = current.rows
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = #rows
        record.unresolved = current.unresolved
        record.stopReason = stopReason
        -- Which items, beside how many rows, written only where rows are missing.
        if (current.unresolved or 0) > 0 then
            record.unresolvedItemIds = unresolvedItemIds(current)
            record.loadRefusedItems = #current.refusedItems
        end
    end
    local region = current.region
    -- A nil region is the ruleset reset's doing (ResetReplicateVisitRegion): settled as a
    -- "ruleset" refusal, ahead of the empty-visit return, so an empty visit re-keyed by
    -- the reset says so too.
    if not region then
        if record then record.stopReason = "ruleset" end
        BBB.ScanRecords.settleEmpty(current.manual, "ruleset")
        return "ruleset"
    end
    if #rows == 0 then
        -- Rows were held but no item could be kept whole: the verdict counts what was read,
        -- and a player who asked hears why nothing was saved.
        if chosen and current.manual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_WHOLE_ITEM",
                "Scan finished: no item could be saved with all of its listings, so the"
                .. " last saved scan stands."))
        end
        BBB.ScanRecords.settleEmpty(current.manual, chosen and "no-whole-item" or nil,
            current.listingsSeen)
        return stopReason
    end
    -- The gate is asked again at the write: the line between a consented observation and
    -- an unconsented one does not rest on a check made a minute earlier.
    if not BBB:ScanSweepAllowed(region) then
        if record then record.stopReason = "no-consent" end
        BBB.ScanRecords.settleEmpty(current.manual)
        return "no-consent"
    end
    local _, refused = BBB.ScanRecords.store(rows, {
        region = region,
        -- The visit's own tag, never re-read here: the house may have closed long since.
        house = current.house,
        -- A whole-market replicate is one bulk download, the wire enum's `getAll` (the
        -- enum is closed).
        scanType = "getAll",
        startedAt = current.startedAt,
        manual = current.manual,
        -- Empty, not the map, when an edge left the tail past the cap unread: the map
        -- would then be a slice's minimum, and an empty summary reads as "priced nothing".
        priceMap = current.tailUnread and {} or current.priceMap,
        -- The rows already packed as they banked, so the store packs nothing again; rows
        -- keepWholeItems chose from are packed by the store.
        packer = not chosen and current.packer or nil,
        uniqueCount = current.uniqueCount,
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
    -- The store's own ruleset refusal is this visit's ending too.
    if refused == "ruleset" then
        if record then record.stopReason = "ruleset" end
        return "ruleset"
    end
    return stopReason
end

-- End a visit whose queue has emptied: every advertised listing was read and banked or
-- refused by the ceiling. The one decision for both callers (the retry's finisher and the
-- item-load edge).
local function settleRead()
    -- A re-entrant settle may have nil'd the visit; "no visit" is not a whole market.
    if not visit then return end
    if visit.truncated then
        -- A capped visit prices the whole market or nothing: a row past the cap still
        -- unresolved may be an item's cheapest, so publishing the rest would overstate it.
        -- The export is stored all the same (on WoW Forever, keepWholeItems chooses it).
        if visit.tailPendingCount > 0 then visit.tailUnread = true end
        settle("replicate-row-cap", false)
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
    return waited ~= nil and waited >= ANSWER_DEADLINE_SECONDS
end

-- Give up on a visit the server never answered. `announce` is the timer's: `/bbb scan`
-- over a stale visit gets a fresh scan instead of a post-mortem. Only a manual visit
-- prints, and it names the ending the settle decided: a retry cannot save a market the
-- ruleset re-keyed away, and a request no auctioneer heard needs the house opened.
-- Nothing reaches disk: without a list update there are no rows.
local function settleAnswerTimeout(announce)
    if not visit then return end
    local manual, seen = visit.manual, visit.houseSeen
    -- A drop reported while our request was outstanding is the likeliest cause, so the
    -- verdict names it; the deadline still decided.
    local ended = settle(visit.dropSeen and "throttle-dropped" or "replicate-timeout", false)
    if not (announce and manual) then return end
    if ended == "ruleset" then
        -- The store's refusal sentence (ScanStore.lua reportStoreOutcome), so a ruleset
        -- ending reads the same whichever site found it.
        local captured = type(BBB.ListingPhrase) == "function" and BBB:ListingPhrase(0)
        if captured then
            BBB:Print(BBB.FormatLabel("SCANMSG_RULESET",
                "Scan finished: %s captured, but this character's WoW Forever ruleset"
                    .. " could not be confirmed, so nothing was saved.", captured))
        end
    elseif not seen then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
    else
        BBB:Print(BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT",
            "The auction house sent no listing within two minutes, so the"
            .. " scan was cancelled. Try again in a few minutes."))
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
    if waited == nil or waited >= ANSWER_DEADLINE_SECONDS then
        settleAnswerTimeout(true)
        return
    end
    armAnswerDeadline(math.max(1, ANSWER_DEADLINE_SECONDS - waited), true)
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
        and BBB.ClientAfter(tonumber(seconds) or ANSWER_DEADLINE_SECONDS, function()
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
local function queuePending(index, itemID, tail, unnamed)
    local entry = { index = index, itemID = itemID, tail = tail or nil,
        unnamed = unnamed or nil }
    visit.pending[#visit.pending + 1] = entry
    visit.pendingCount = visit.pendingCount + 1
    -- A row read past the cap is owed its price and its item's wholeness, never a place
    -- the file lost, so it is counted apart.
    if tail then visit.tailPendingCount = visit.tailPendingCount + 1 end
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

-- Re-read one queued entry and bank it if the client now answers; answers whether it left
-- the queue. An unreadable row stays queued, and completeness is refused if it never resolves.
local function retryEntry(entry, info, timeLeftAt)
    if entry.done then return true end
    local row = extractRow(entry.index, info, timeLeftAt)
    if not row then return false end
    entry.done = true
    visit.pendingCount = visit.pendingCount - 1
    if entry.tail then visit.tailPendingCount = visit.tailPendingCount - 1 end
    bankRow(row)
    return true
end

-- Re-read `list`, answering the entries still queued.
local function retryList(list)
    local info = houseCall("GetReplicateItemInfo")
    local timeLeftAt = houseCall("GetReplicateItemTimeLeft")
    local remaining = {}
    for i = 1, #list do
        local entry = list[i]
        if not retryEntry(entry, info, timeLeftAt) then remaining[#remaining + 1] = entry end
    end
    return remaining
end

-- The backstop pass over every entry still queued; answers how many remain. An item's
-- rows wait on one load, so the first the client still cannot answer stands for the rest
-- of its item this pass: a pass costs a read per waiting item, not per waiting row, and
-- the retry may run many passes.
local function sweepPending()
    local info = houseCall("GetReplicateItemInfo")
    local timeLeftAt = houseCall("GetReplicateItemTimeLeft")
    local list, remaining, waiting = visit.pending, {}, {}
    for i = 1, #list do
        local entry = list[i]
        local itemID = entry.itemID
        if not (itemID and waiting[itemID]) then
            if not retryEntry(entry, info, timeLeftAt) and itemID then
                waiting[itemID] = true
            end
        end
        if not entry.done then remaining[#remaining + 1] = entry end
    end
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
        if not entry.done then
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
    local armed = BBB.ClientAfter and BBB.ClientAfter(RESOLVE_TICK_SECONDS, function()
        if not visit or visit.generation ~= forGeneration then return end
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
    -- an event that may never come.
    if visit.tailPendingCount > 0 then visit.tailUnread = true end
    settle("replicate-unresolved", false)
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
        -- The bound is spent: record the rows never resolved. A row past the cap the
        -- client never answered withholds the visit's prices (settleRead), and on WoW
        -- Forever its item (keepWholeItems), but is not a row the file lost, so only rows
        -- under the cap are reported.
        local tail = visit.tailPendingCount
        if tail > 0 then visit.tailUnread = true end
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
-- most a quarter of the cap more; a market past that leaves its tail unread, and the
-- visit then publishes no price (`tailUnread`) and, on WoW Forever, exports no item
-- (keepWholeItems).
local function readRows()
    local info = houseCall("GetReplicateItemInfo")
    local timeLeftAt = houseCall("GetReplicateItemTimeLeft")
    local rowBudget = math.max(1, BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500))
    local budgetMs = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then clock = nil end
    local startedAt = clock and clock()
    local unbounded = visit.readUnbounded
    local tailAllowance = math.floor(visit.rowCap / 4)
    local tailRead = 0
    local processed = 0
    -- Replicate indexes are zero-based; `readLast` is count - 1.
    while visit.readCursor <= visit.readLast do
        -- Past the cap the visit is truncated; the read goes on for prices (a slice's
        -- minimum is no item's cheapest) and for the whole items the export may still
        -- take, and an uncached row is still queued because its price is owed.
        local pastCap = #visit.rows >= visit.rowCap
        if pastCap then visit.truncated = true end
        if unbounded then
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
        local row, resolved, itemID, unnamed = extractRow(index, info, timeLeftAt)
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
    end
    -- Reported before the settle, once: the read's counters are final, and the retry
    -- reports again only when a pass finds the queue shorter.
    notifyScanState()
    visit.resolveStartedAt = BBB:ServerNow()
    visit.idlePasses = 0
    visit.pendingAtPass = visit.pendingCount
    finishOrWait()
end

-- A read that raised would leave a visit that never settles, so it settles with what it
-- banked (never complete).
local function settleRaisedRead(forGeneration)
    if not visit or visit.generation ~= forGeneration then return end
    visit.unresolved = math.max(0, (tonumber(visit.listingsSeen) or 0) - #visit.rows)
    if visit.tailPendingCount > 0 then visit.tailUnread = true end
    settle("replicate-unresolved", false)
end

-- One turn of the read for the visit of `forGeneration`, and the arm of the next.
-- Contained (settleRaisedRead). A client that refuses the timer gets the rest of the
-- read now, unbounded.
local readTurn
readTurn = function(forGeneration)
    if not visit or visit.generation ~= forGeneration then return end
    -- A finished read takes no more turns: an edge that finished it at once leaves the
    -- armed turn queued, which would finish it twice and double the retry.
    if visit.readFinished then return end
    local ok, finished = pcall(function()
        if not readRows() then return false end
        visit.readFinished = true
        finishRead()
        return true
    end)
    if not ok then
        settleRaisedRead(forGeneration)
        return
    end
    if finished or not visit or visit.generation ~= forGeneration then return end
    -- Progress, a turn at a time.
    notifyScanState()
    local armed = BBB.ClientAfter and BBB.ClientAfter(0, function()
        readTurn(forGeneration)
    end)
    if not armed then
        visit.readUnbounded = true
        readTurn(forGeneration)
    end
end

-- Finish a read still owed turns now, unbounded, for the two edges past which no turn
-- will come: AUCTION_HOUSE_CLOSED (a /reload's teardown takes every timer) and logout.
local function completeReadNow()
    if not visit or not visit.read or visit.readFinished then return end
    visit.readUnbounded = true
    readTurn(visit.generation)
end

local function readMarket()
    local count = houseCall("GetNumReplicateItems")
    local total = 0
    if count then
        local ok, n = pcall(count)
        total = (ok and tonumber(n)) or 0
    end
    visit.listingsSeen = total
    visit.readCursor = 0
    visit.readLast = total - 1
    noteVisit("listingsSeen", total)
    readTurn(visit.generation)
end

-- ── Asking for the market ───────────────────────────────────────────────────

-- StartScan's sentence at a goblin house this lane does not key.
local function sayNeutralHouse()
    BBB:Print(BBB.LocaleLabel("SCANMSG_NEUTRAL_HOUSE",
        "This is a neutral auction house, a market of its own that this"
            .. " addon does not scan. Use your faction's auction house."))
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

-- Put the visit's one whole-market request on the wire, or park on the throttle. Answers
-- whether anything is now in flight. `announce` is a player waiting on this call; the
-- automatic path never passes it.
local function requestMarket(announce)
    if not visit or visit.requested then return true end
    -- Every send passes here, so a visit parked elsewhere and carried to a goblin house
    -- this lane does not key (beginVisit's stand-down) settles unsent, its allowance
    -- unspent.
    if not visit.house and answersTrue("IsNeutralAuctionHouse") then
        local manual = visit.manual
        settle("neutral-house", false)
        if manual then sayNeutralHouse() end
        return false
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
    if throttleReady() == false then
        -- The server is busy: park on AUCTION_HOUSE_THROTTLED_SYSTEM_READY, no polling.
        visit.waitingForThrottle = true
        -- Armed at the first park only, or a chatty client could extend the bound one
        -- edge at a time.
        if visit.answerArm == nil then armAnswerDeadline() end
        if announce then
            BBB:Print(BBB.LocaleLabel("SCANMSG_THROTTLE_BUSY",
                "Can't query the auction house right now. Wait a few seconds."))
        end
        return true
    end
    visit.waitingForThrottle = false
    visit.requested = true
    local ok = pcall(replicate)
    if not ok then
        settle("replicate-refused", false)
        return false
    end
    -- The request is on the wire and the server owes an answer: re-armed over the
    -- park's deadline, so the visit gets its own two minutes.
    armAnswerDeadline()
    if announce then
        BBB:Print(BBB.LocaleLabel("SCANMSG_START_FULL", "Reading the whole auction house…"))
    end
    return true
end

-- Open a visit, if this client and install have one to open. Answers the visit or nil.
local function beginVisit(manual)
    if not replicateLaneSupported() then return nil end
    -- Capability and consent before anything reaches the wire, through the seam the
    -- legacy lane opens on (ScanSweepAllowed).
    local region = BBB:GetUploadRegionKey()
    -- The ruleset checkpoint (ConfirmRulesetKey), asked whatever the gate answers: a
    -- contradiction re-keys the session here. A refusal re-reads the region, and a
    -- region that still cannot be confirmed opens nothing, since the visit would spend the
    -- character's allowance on a market the store then refuses.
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
                    "WoW Forever ruleset unreadable: no capture") .. ".")
            elseif not region or not BBB:HasSweepLane(region) then
                BBB:Print(BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                    "Auction scan sharing is not available for this game version or region")
                    .. ".")
            elseif BBB:CollectionPolicyUnwritten() then
                -- No policy in AppData.lua: the app's sync is still to land.
                BBB:Print(BBB.LocaleLabel("STATUS_POLICY_UNWRITTEN",
                    "The desktop app has not written its settings to this install yet (an addon manager"
                    .. " may have replaced AppData.lua); /reload after the desktop app's next sync")
                    .. ".")
            else
                BBB:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                    "Auction scans are not collected; open the BootyBayBroker"
                    .. " desktop app and follow its prompts, then /reload") .. ".")
            end
        end
        return nil
    end
    -- A manual scan needs an auctioneer (as StartScan): a request away from one spends
    -- the allowance on nothing. Refused only when the house was seen to close.
    if manual and type(BBB.IsAuctionHouseOpen) == "function"
        and BBB:IsAuctionHouseOpen() == false
    then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
        return nil
    end
    -- A neutral house is a market of its own: banked under its own key where this client
    -- may (houseTag), else the visit stands down, by Scanner.lua's reading
    -- (IsNeutralAuctionHouse), positive only. Said only to a player who asked, in
    -- StartScan's words.
    local house = houseTag()
    if not house and answersTrue("IsNeutralAuctionHouse") then
        if manual then sayNeutralHouse() end
        return nil
    end
    -- Inside the allowance window nothing is asked or written: the last answer is still
    -- the freshest reading. Said only to a player who asked, with the wait.
    local wait = allowanceWait()
    if wait then
        if manual then
            BBB:Print(BBB.FormatLabel("SCANMSG_REPLICATE_WAIT",
                "The auction house allows one whole-market scan every"
                    .. " 15 min. The next is available in %d min.",
                math.max(1, math.ceil(wait / 60))))
        end
        return nil
    end
    generation = generation + 1
    -- Read once per visit and shared by every bank site, so the read and the retry cannot
    -- cap one export at two ceilings.
    local rowCap = maxRows()
    -- Where the sweep is the edition's price feed, an incomplete export is whole items
    -- (keepWholeItems); elsewhere it is a quarantined observation that keeps the prefix
    -- and still earns the delivery window.
    local wholeItems = BBB.ScanRecords.sweepIsFeed()
    visit = {
        generation = generation,
        region = region,
        -- "Neutral" for a goblin house keyed as its own market, else nil; carried to the
        -- record's key and the store, and re-read only while the request is unsent.
        house = house,
        manual = manual and true or false,
        startedAt = BBB:ServerNow(),
        requested = false,
        waitingForThrottle = false,
        read = false,
        rowCap = rowCap,
        wholeItems = wholeItems,
        -- How many rows a truncated visit holds for the whole-item choice (bankRow).
        holdCap = wholeItems and rowCap * 2 or rowCap,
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
        -- Items the client refused to load, in order (refuseItem).
        refusedItems = {},
        wanted = {},
        priceMap = {},
        -- The seam's packer when the helper reads the packed export, else nil; constant
        -- within a session.
        packer = BBB.ScanRecords.newPacker(),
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

-- The auction house opened. A new visit supersedes whatever the last one left: the
-- generation bump stands every earlier timer down.
function BBB:OnReplicateAuctionHouseShow()
    if not replicateLaneSupported() then return end
    -- Before every gate: a manual visit sent before this opening stands when autoscan is
    -- off or nothing new may be asked, and from here it is at an auctioneer.
    houseOpen = true
    -- A visit whose request has not gone out will ask THIS house, so it takes this
    -- house's tag (and its record the matching key) before the record opens.
    if visit and not visit.requested then
        visit.house = houseTag()
        if visit.record then visit.record.key = recordKey() end
    end
    noteHouseSeen()
    -- The autoscan switch, read here because Scanner.lua's reader sits behind the
    -- legacy-client stand-down. Through ProfileTable: unreadable is not consent. The
    -- manual StartReplicateScan stays ungated.
    local sc = self:ProfileTable("scanner")
    if not sc or not sc.enabled then return end
    -- Automatic capture, silent like the legacy lane.
    if not beginVisit(false) then return end
    requestMarket()
end

-- `/bbb scan` and the panel's Scan now, routed here by Scanner.lua's StartScan on a
-- modern-house client. The automatic start is this file's AUCTION_HOUSE_SHOW listener.
function BBB:StartReplicateScan(manual)
    if not replicateLaneSupported() then return end
    -- A visit older than the deadline is not in flight, whatever its timer did (the half
    -- of the bound that needs no timer). Settled silently: a fresh scan is the answer.
    if visit and answerOverdue() then settleAnswerTimeout(false) end
    if visit then
        -- A visit is in flight: adopt it as manual so its verdict reaches the player, and
        -- ask for nothing more (one replicate per allowance).
        if manual then
            visit.manual = true
            if visit.requested then
                self:Print(BBB.LocaleLabel("SCANMSG_ALREADY_RUNNING",
                    "A scan is already running. It will report when it finishes."))
            else
                -- Parked on the throttle: the command is a fresh try at the gate.
                requestMarket(true)
            end
        end
        return
    end
    if not beginVisit(manual and true or false) then return end
    requestMarket(manual)
end

-- The throttled message window reopened: the parked request goes out; a second ready
-- edge asks for nothing (`requested` is set).
function BBB:OnReplicateThrottleReady()
    if not visit or not visit.waitingForThrottle or visit.read then return end
    -- A player who asked hears the start; a still-shut gate parks again silently.
    if throttleReady() == false then return end
    -- A re-send parked by a drop goes out as a first request does.
    visit.requested = false
    requestMarket(visit.manual)
    notifyScanState()
end

-- The re-send a drop owes, if the request is still unanswered: sent now, or parked for
-- the ready edge on a shut gate.
local function resendAfterDrop()
    if not visit or not visit.requested or visit.read then return end
    if throttleReady() == false then
        -- `requested` stays set: the first request may still be answered while parked.
        visit.waitingForThrottle = true
    else
        visit.requested = false
        requestMarket(false)
    end
    notifyScanState()
end

-- A throttled message was dropped. Evidence, never a verdict: the event is global to the
-- throttled message system and names no message. While our request is sent and unread
-- it is noted and, once per visit, sent again if no answer has come by the end of the
-- grace; the answer deadline still decides (settleAnswerTimeout names the drop).
function BBB:OnReplicateThrottleDropped()
    if not visit or not visit.requested or visit.read then return end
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
    -- A read still in progress finishes first, while the answer is still readable.
    completeReadNow()
    local scanner = scannerSection()
    local record = scanner and scanner.lastVisit
    if type(record) ~= "table" or record.lane ~= "replicate" then return end
    if record.ahClosedAt ~= nil then return end
    record.ahClosedAt = BBB:ServerNow()
end

-- The session is ending: a read still owed turns finishes now, and a finished read the
-- resolve retry still holds settles now (its timers die with the UI), after one last
-- pass, as the incomplete sweep it is. Through the fan-out, never RegisterEvent.
function BBB:OnReplicatePlayerLogout()
    if not replicateLaneSupported() then return end
    completeReadNow()
    if visit and visit.readFinished then
        sweepPending()
        finishOrWait(true)
    end
end

-- The market arrived. Read it once: the client may fire this again for the same result
-- set. Only into a visit whose own request went out: a parked visit's tag names the house
-- it will ask, and a late answer is another house's listing.
function BBB:OnReplicateListUpdate()
    if not visit or visit.read or not visit.requested then return end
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
        readMarket()
    end)
    if not ok then settleRaisedRead(forGeneration) end
end

-- A row's item finished loading: re-read only the rows waiting on that item, and settle
-- once the queue empties after the read. Items are asked for during the read, so an edge
-- can empty the queue before the read ends; the read's last turn settles that one.
function BBB:OnReplicateItemDataLoaded(_, itemID, success)
    if not visit or visit.pendingCount == 0 then return end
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

-- Seconds until this character's replicate allowance refills, or nil (allowanceWait), for
-- Scanner.lua's OnAuctionHouseShow.
function BBB:ReplicateThrottleWait()
    if not replicateLaneSupported() then return nil end
    return allowanceWait()
end

-- The visit in flight as a copy of its scalars, or nil.
function BBB:ReplicateScanState()
    if not visit then return nil end
    return {
        region = visit.region,
        manual = visit.manual,
        requested = visit.requested,
        waitingForThrottle = visit.waitingForThrottle,
        -- Whether the answer has arrived: "waiting" and "reading" are different phases.
        read = visit.read and true or false,
        rows = #visit.rows,
        pending = visit.pendingCount,
        passes = visit.passes,
        listingsSeen = visit.listingsSeen,
    }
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
        rowsBanked = record.rowsBanked,
        unresolved = record.unresolved,
        unresolvedItemIds = copyIds(record.unresolvedItemIds),
        loadRefusedItems = record.loadRefusedItems,
        stopReason = record.stopReason,
        addonVersion = record.addonVersion,
    }
end
