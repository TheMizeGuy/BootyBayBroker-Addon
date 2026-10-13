-- ReplicateScan.lua — the whole-market scan lane of the MODERN auction house.
--
-- ── Why this file exists ────────────────────────────────────────────────────
--
-- Forever (build 1.60.1, interface 16001) ships ONLY the modern auction house.
-- There is no `QueryAuctionItems`, no `Blizzard_AuctionUI`, and no
-- `IsUsingLegacyAuctionClient` to discriminate with — so `Scanner.lua`, whose crawl
-- and whole-market download both rest on that API, has no lane there and stands
-- down (its `legacyAuctionClient` states the inversion). Blizzard's own generated
-- `AuctionHouseDocumentation.lua` in that client names the replacement in one
-- sentence: `C_AuctionHouse.ReplicateItems()` "should be used in place of an
-- 'allItem' QueryAuctionItems call to query the entire auction house". The search
-- family is explicitly NOT the alternative — the same file caps search queries at
-- 100 a minute and says outright that they "should not be used to query the entire
-- auction house" — so the replicate is the lane, and this file is it.
--
-- ── And why it is not Forever's alone ───────────────────────────────────────
--
-- MoP Classic 5.5.4 runs that same modern house. Blizzard moved the `wow_classic`
-- product line — the line that is now MoP — to the updated auction house with patch
-- 4.4.2 (announced 2025-02-13: commodities sold per unit, unit and total price
-- shown), and the shipped client agrees three ways over:
-- `Blizzard_UIParent/Mists/UIParent.lua`'s `AuctionFrame_LoadUI` loads the legacy
-- `Blizzard_AuctionUI` only while `IsUsingLegacyAuctionClient()` is true,
-- `Blizzard_AuctionHouseUI_Classic.toc` allows `cata, mists`, and the 5.5.4 GlobalAPI
-- exports the whole `C_AuctionHouse` including `ReplicateItems`. Both stacks ship and
-- only that predicate decides, so MoP is the first client where "which house" is a
-- REALM question rather than a client one — see `replicateLaneSupported`.
--
-- WHAT MoP KEEPS FROM CLASSIC is everything outside this file: the Classic row cap
-- (`Scanner.lua`'s defaultScanMaxRows, 40,000 — Forever's 120,000 is for a client
-- that writes its SavedVariables but never reloads them), the FINITE scan-fresh
-- window (`openScanPrices`, which reads continuous only off a `forever` envelope on
-- a live Forever client), the faction-split `<Realm>-<Faction>` key, the `mists`
-- version stamp and the Classic upload and grant path. None of that is decided here:
-- every one of them is read through an accessor that already answers per edition,
-- which is why widening the lane is a predicate change and not a second lane.
--
-- ── What it is NOT ──────────────────────────────────────────────────────────
--
-- It is not a second record writer. The export this produces is byte-identical in
-- shape to the one `Scanner.lua`'s finishers write: the same
-- `<region>/<Realm>-<Faction>` key, the same envelope fields, the same
-- `[itemId, quantity, unitBuyout, minBid, timeLeft]` tuple — because the desktop's
-- SavedVariables parser (`savedvars.rs`) and the ingest service's `.strict()`
-- `ScanAuctionRecordSchema` admit exactly one shape, and the helper must be able to
-- upload a scan without knowing which lane read it. Everything that reaches
-- disk goes through `BBB.ScanRecords.store`, the seam `Scanner.lua` exposes over
-- its own `StoreExport`. That includes the packed shape: under a helper that reads it,
-- each banked row is handed to the seam's own packer (`BBB.ScanRecords.newPacker`), so
-- the text on disk is `Scanner.lua`'s format written early, never a second one.
--
-- It is also not a second consent surface. `BBB:ScanSweepAllowed(region)` — the
-- conjunction of `MarketCollectionConsented()` and `IsScanUploadSupported(region)`, or
-- an install running without the desktop app on that same capability
-- (`BBB:IsStandalone`) — is the same seam the legacy lane opens on, asked when the
-- visit opens and asked again at the write. Which store the write lands in is
-- `StoreExport`'s decision, not this lane's: a standalone visit's summary goes to the
-- local store the helper never reads, and the export receives nothing.
--
-- ── The shape of one visit ──────────────────────────────────────────────────
--
--   AUCTION_HOUSE_SHOW          a visit opens; ask the client for the market, or
--                               park on the throttle if its gate is shut — unless
--                               autoscan is off, or the account's allowance from the
--                               last answer has not refilled (allowanceWait)
--   AUCTION_HOUSE_THROTTLED_SYSTEM_READY
--                               the parked request goes out, ONCE
--   REPLICATE_ITEM_LIST_UPDATE  the market arrived; read every row, in bounded turns
--   ITEM_DATA_LOAD_RESULT       an item the client had not cached is readable now —
--                               or, with `success` false, never will be
--   AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED
--                               A throttled message was dropped — ours or anybody's:
--                               the event carries no attribution. Recorded while our
--                               request is outstanding; the deadline still decides
--   AUCTION_HOUSE_CLOSED        the visit record is dated (Scanner.lua owns the
--                               event and forwards it: OnReplicateAuctionHouseClosed)
--   (no event at all)           the answer deadline settles the visit
--                               `ANSWER_DEADLINE_SECONDS` after the last thing the
--                               lane did, because a server that says NOTHING is the
--                               one shape the events above cannot describe
--
-- ONE REPLICATE PER VISIT, and that is a hard rule rather than an optimisation: the
-- server throttles a full replicate to roughly one per fifteen minutes, so a second
-- request spends an allowance the visit already holds an answer for and buys
-- nothing. `/bbb scan` during a live one ADOPTS it (so the player who asked hears
-- the verdict) rather than asking again.
--
-- ── Events ride a PRIVATE FRAME ─────────────────────────────────────────────
--
-- `Scanner.lua`'s own list-update frame and `AHCoordinator.lua`'s standing events
-- establish the rule and the reason: AceEvent binds ONE callback per (addon, event),
-- so a bare `RegisterEvent` here would silently replace whichever module registered
-- first — and two of the four events this file needs are already claimed elsewhere
-- in this addon (`AHCoordinator` holds the dropped-message event, `UI/Widgets` holds
-- the item-data one). The failure would be another lane going quiet, which is the
-- quietest possible kind. `AUCTION_HOUSE_SHOW` is the exception and rides the
-- Collectors fan-out, which is what that event is for.

local ADDON_NAME, BBB = ...

-- ── Bounds ──────────────────────────────────────────────────────────────────

-- How many times the lane re-reads the rows the client had not cached, beyond the
-- first read. A replicate answer is one snapshot: rows that are still unreadable
-- after a bounded wait are a hole in it, and waiting longer trades the player's
-- whole visit for them. Three passes at one second each, under the wall-clock
-- ceiling below.
local RESOLVE_MAX_PASSES = 3

-- The wall clock the retry may spend, whichever bound arrives first. Ten seconds is
-- the ceiling this lane's spec fixes; it also keeps the settle well inside an
-- ordinary auction-house visit, so a player who walks away still has a record.
local RESOLVE_MAX_SECONDS = 10

-- One second between bounded re-read passes. The client answers
-- `ITEM_DATA_LOAD_RESULT` on its own schedule and usually well inside this, in which
-- case the event resolves the row and the timer finds nothing left to do; the timer
-- is the BACKSTOP for a client that never answers at all, which is exactly the
-- shape that would otherwise hold a visit open for ever.
local RESOLVE_TICK_SECONDS = 1

-- How long the lane waits for THE SERVER'S ANSWER before it gives the visit up.
--
-- This is the one wait the events above cannot bound, and the beta produced it on the
-- owner's very first scan (2026-09-17 23:51 EDT: the scan "says its running but its
-- not finishing"). Two sites wait on the server and NEITHER had a bound: the park on
-- `IsThrottledMessageSystemReady`, whose only exit is
-- `AUCTION_HOUSE_THROTTLED_SYSTEM_READY`, and the sent request, whose only exits are
-- `REPLICATE_ITEM_LIST_UPDATE` and `AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED`. A
-- server that fires none of the three left `visit` non-nil for the rest of the
-- session, and every later `/bbb scan` met `SCANMSG_ALREADY_RUNNING` — a refusal
-- describing a visit that could never finish.
--
-- TWO MINUTES, and the number is derived rather than picked. A whole-market replicate
-- is one server-side message: the throttle allowance it spends is about fifteen
-- minutes wide, but the ANSWER to a request the server accepted arrives in seconds on
-- a live realm (the owner's completed run banked 10,185 rows inside one visit). Two
-- minutes is therefore an order of magnitude over the observed answer and still well
-- inside a single auction-house visit, so a player who walks away comes back to a
-- verdict rather than to a spinner — and a player who stayed can act on it before the
-- next throttle window opens. It is deliberately NOT the throttle window itself: the
-- park is a wait for the SERVER to say it is ready, not a wait for the allowance to
-- refill, and holding a visit open for fifteen minutes on the chance the client
-- eventually speaks is the same defect with a longer fuse.
local ANSWER_DEADLINE_SECONDS = 120

-- How long after a SUCCESSFUL replicate the server will answer another one. The
-- capability matrix records a fifteen-minute ACCOUNT-WIDE throttle between successful
-- `ReplicateItems()` calls (docs/research/wow-api-capability-matrix-20260825.md), the
-- one that triggers `REPLICATE_ITEM_LIST_UPDATE`. A request inside it is not refused,
-- it is ignored: the lane used to send one on every reopen, wait out the answer
-- deadline, and overwrite a complete visit's record with a timeout. See allowanceWait.
local REPLICATE_ALLOWANCE_SECONDS = 900

-- Hot-loop escape: the extract resolves this once per row.
local floor = math.floor

-- The scan tuple keeps identity/count cells in Postgres INT4, while both money
-- cells use BIGINT through a JSON number and therefore stop at 2^53-1. Lua 5.1
-- numbers are IEEE-754 doubles on this client; every integer through this ceiling
-- is exact, and nothing above it may be written as though it were.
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

-- The visit in flight, or nil. One table so a settle is `visit = nil` and a late
-- timer or event finds nothing to act on; `generation` is what makes that true even
-- while a superseded timer is still queued.
local visit = nil
local generation = 0

-- The private event frame (see the header), created once and reused.
local eventFrame = nil

-- ── Reading the client without trusting it ──────────────────────────────────

-- The editions whose scan lane this file may be. A CONJUNCT rather than the whole
-- answer: membership here says the version has a whole-market replicate to ask for and
-- somewhere to upload it, and the generation read below says whether THIS REALM is
-- running the house that answers it.
--
--   forever  1.60+ ships only the modern auction house — no `QueryAuctionItems`, no
--            `Blizzard_AuctionUI` — so this is the only scan that client has.
--   mists    MoP Classic 5.5.4 ships BOTH stacks. Blizzard moved the `wow_classic`
--            product line (now MoP) to the updated house with patch 4.4.2, so a live
--            5.5.4 realm answers the discriminator FALSE and `Scanner.lua`'s paged
--            crawl has no house to crawl; the replicate is MoP's lane there. A realm
--            still on the legacy house is the crawl's, and the generation read is what
--            tells the two apart.
--
-- Vanilla, TBC and Retail are absent for two different reasons and one shared one:
-- the first two have only the legacy house, Retail is never crowdsourced, and none
-- of them loads this file.
local LANE_VERSIONS = { forever = true, mists = true }

-- WHETHER THIS CLIENT HAS THIS LANE, and the ONE place that is decided: every entry
-- point below, and `Scanner.lua` through `BBB:ReplicateLaneSupported`, asks this and
-- nothing else, so a client that gains the lane gains it here alone.
--
-- TWO QUESTIONS, and they are genuinely two. The EDITION (above) decides whether a
-- replicate belongs to a market this program has a pool and an upload lane for; the
-- HOUSE decides whether the client in front of the player will answer one at all. On
-- Forever they were the same question, which is why this used to be a version check —
-- and on MoP they are not, because that client ships both houses and the realm picks.
--
-- Asked through the version accessor rather than off a captured flag: `Constants.lua`
-- re-reads the interface number until the client answers one, so a value latched at
-- file load is the wrong answer for the first seconds of a session. Never
-- `BBB.IS_RETAIL` / `BBB.IS_CLASSIC`: Forever runs the modern engine, so its project
-- id may read MAINLINE (decision D16).
--
-- `BBB:AuctionGeneration()` is the addon's SOLE house discriminator (Constants.lua):
-- the scanner's deprecation latch, then Blizzard's own `IsUsingLegacyAuctionClient`,
-- then feature detection over the two namespaces. Only a POSITIVE "modern" opens the
-- lane — an `unknown` is a client nobody here can read, and a whole-market request is
-- the one call this lane may not guess about, since the account's replicate allowance
-- is spent for about fifteen minutes whether or not the house was ever there.
local function replicateLaneSupported()
    local f = BBB.GetGameVersion
    if type(f) ~= "function" then return false end
    local ok, version = pcall(f, BBB)
    if not ok or not LANE_VERSIONS[version] then return false end
    -- Named `ladder` rather than `generation`: this file's `generation` is the visit
    -- counter a settle bumps, and shadowing it here would read as that.
    local ladder = BBB.AuctionGeneration
    if type(ladder) ~= "function" then return false end
    local read, verdict = pcall(ladder, BBB)
    return read and verdict == "modern"
end

-- The `C_AuctionHouse` member named, or nil where this client does not publish it or
-- the namespace cannot be indexed. Two steps, because indexing an ABSENT namespace
-- raises one expression before any pcall a caller wrote around the call — the trap
-- `Probe.lua` and `UI/Widgets.lua` both record.
local function houseCall(member)
    local house = rawget(_G, "C_AuctionHouse")
    if type(house) ~= "table" then return nil end
    local read, value = pcall(function() return house[member] end)
    if not read or type(value) ~= "function" then return nil end
    return value
end

-- Is the client's throttled message system open? TRUE, FALSE, or nil for "this
-- client will not say".
--
-- A nil is treated as OPEN by the caller, deliberately. The gate exists so a request
-- is not wasted while the server is busy; a client that cannot answer it is not a
-- busy server, and refusing on the unreadable answer would close the only scan lane
-- a modern-house client has on exactly the client that most needs one.
local function throttleReady()
    local f = houseCall("IsThrottledMessageSystemReady")
    if not f then return nil end
    local ok, ready = pcall(f)
    if not ok then return nil end
    return ready and true or false
end

-- ── The durable visit record ────────────────────────────────────────────────
--
-- `Scanner.lua` writes `scanner.lastVisit` for the same reason and with the same
-- lifetime: what happened at this auctioneer, read off the SavedVariables file hours
-- later by somebody who was not there. The fields that mean the same thing are
-- SPELLED the same — `visitStartedAt`, `key`, `rowsBanked`, `stopReason`,
-- `addonVersion` — so one reader serves both lanes; the ones that are this lane's
-- alone are named for what they are (`lane`, `listingsSeen`, `unresolved`, and on a
-- visit that settled with rows missing `unresolvedItemIds` and `loadRefusedItems`).
--
-- The DESKTOP does not read this section (`savedvars.rs` takes realms, exports,
-- characters and itemNames and ignores every other `global` sibling), so it is a
-- local diagnostic and no wire change.
local function beginVisitRecord()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    local record = {
        lane = "replicate",
        visitStartedAt = BBB:ServerNow(),
        -- Stamped by OnReplicateAuctionHouseClosed; nil while the house is open.
        ahClosedAt = nil,
        key = nil,
        listingsSeen = nil,
        rowsBanked = nil,
        unresolved = nil,
        stopReason = nil,
        addonVersion = BBB.version,
    }
    -- Both halves are pcall'd for the reason every identity read in this addon is:
    -- they call the client's realm and region APIs, which a broken client can raise
    -- from, and a diagnostic may never be the thing that stops a scan.
    local keyed, key = pcall(function()
        local region = BBB:GetUploadRegionKey()
        if not region then return nil end
        return region .. "/" .. BBB:GetRealmKey()
    end)
    record.key = keyed and key or nil
    scanner.lastVisit = record
    return record
end

local function noteVisit(field, value)
    local record = visit and visit.record
    if record then record[field] = value end
end

-- The account's replicate allowance, as the lane last saw it spent: the server-clock
-- instant of its last ANSWERED request, stamped in OnReplicateListUpdate under
-- `db.global` — account-wide, like the throttle it mirrors.
local function scannerSection()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    return scanner
end

-- Seconds until the allowance the last answer spent refills, or nil when a request
-- would be answered — or when that cannot be told. Nil is the permissive reading on
-- purpose: an unreadable stamp or clock, or a stamp from the future (a copied or
-- clock-skewed file), sends the request as the lane always did, and the answer
-- deadline bounds a request nobody answers. Only an answer this lane saw is known
-- here, so an allowance another addon's replicate spent still takes that path.
local function allowanceWait()
    local scanner = scannerSection()
    local last = scanner and tonumber(scanner.lastReplicateAt)
    local now = BBB:ServerNow()
    if not last or type(now) ~= "number" or last ~= last or now ~= now then return nil end
    local age = now - last
    if age < 0 or age >= REPLICATE_ALLOWANCE_SECONDS then return nil end
    return REPLICATE_ALLOWANCE_SECONDS - age
end

-- Tell whatever is watching that this lane's state moved.
--
-- The SAME hook `Scanner.lua`'s `notifyScanState` fires, in the same shape, and the
-- reason this lane needs it is the auction-house dock's scan section: `ScanRecords`
-- announces the STORE and the empty SETTLE, so a surface repainting off those alone
-- would sit on "waiting for the auction house to answer" through the whole read of a
-- ten-thousand-row market and then jump straight to the verdict. `Scanner.lua` fires
-- the hook on every progress turn of its crawl for exactly that reason.
--
-- READ-ONLY with respect to the scan: it takes no argument, touches no visit field,
-- issues no client call, and a listener that raises costs the pcall and nothing else.
local function notifyScanState()
    if type(BBB.OnScanStateChanged) == "function" then
        pcall(BBB.OnScanStateChanged, BBB)
    end
end

-- ── The extract ─────────────────────────────────────────────────────────────

-- One replicate row, as the export tuple, or nil where the row is not one.
--
-- `GetReplicateItemInfo` answers EIGHTEEN values positionally, and they are
-- destructured here in the client's own documented order:
--
--   1 name            7 levelType      13 bidderFullName
--   2 texture         8 minBid         14 owner
--   3 count           9 minIncrement   15 ownerFullName
--   4 qualityID      10 buyoutPrice    16 saleStatus
--   5 usable         11 bidAmount      17 itemID
--   6 level          12 highBidder     18 hasAllInfo
--
-- Five of them are ours: `count`, `minBid`, `buyoutPrice`, `itemID`, `hasAllInfo`.
-- The `BigUInteger` money types arrive as plain Lua numbers on this client's 5.1
-- VM, which is why the arithmetic below is arithmetic and not a string parse. Each
-- one is required to remain a bounded integer before division: a coerced string or
-- an unsafe double must not turn into a different listing on disk.
--
-- Answers `row, resolved, itemID`: `resolved` is false when the client has the
-- AUCTION but not the ITEM, which is the row the caller queues for a bounded retry,
-- and `itemID` is carried out beside it so the queue does not have to re-read the
-- eighteen-value tuple to learn which item to ask the client for.
--
-- `info` and `timeLeftAt` are the two client functions, RESOLVED ONCE by the caller
-- per pass rather than per row: resolving them here cost two closures and two pcalls
-- for every listing of a market this lane reads whole. Nil where the client publishes
-- none, which answers every row the way an absent API always did.
local function extractRow(index, info, timeLeftAt)
    if not info then return nil, false, nil end
    local ok, _, _, count, _, _, _, _, minBid, _, buyoutPrice, _, _, _, _, _, _,
        itemID, hasAllInfo = pcall(info, index)
    if not ok then return nil, false, nil end
    -- `hasAllInfo` is the client saying the item behind this auction is not cached
    -- yet. The money and the stack size are non-nilable in the signature and are
    -- usually already right, but the row is not trustworthy until the client says it
    -- is — and `GetReplicateItemLink` answers nil for it, which is what a reader
    -- downstream would see. Queued, not guessed.
    itemID = boundedInteger(itemID, 1, INT4_MAX)
    if hasAllInfo == false then return nil, false, itemID end
    count = boundedInteger(count, 1, INT4_MAX)
    if not itemID then return nil, false, nil end
    if not count then return nil, false, itemID end
    buyoutPrice = boundedInteger(buyoutPrice, 0, JS_SAFE_INTEGER_MAX)
    minBid = boundedInteger(minBid, 0, JS_SAFE_INTEGER_MAX)
    if not buyoutPrice or not minBid then return nil, false, itemID end
    -- PER-UNIT, both money cells, exactly as `Scanner.lua`'s extract computes them:
    -- the wire tuple's third cell is documented per-unit (the ingest handler
    -- multiplies it back by the quantity to recover the stack total) and the fourth
    -- moves with it or the two disagree about what one row describes.
    --
    -- A BID-ONLY LISTING IS KEPT, at `unitBuyout = 0`, and this is the ONE place this
    -- lane diverges from the legacy extract — which drops it, because a bid-only row
    -- adds nothing to a crowdsourced SUPPLEMENT beside TSM's own feed. This lane keeps
    -- it on both its clients, deliberately and for one reason rather than two: a
    -- listing nobody may buy out is still a listing on that market, and dropping it
    -- under-reports the market's depth. On Forever that is decisive — companion scans
    -- ARE the canonical feed there (decision D1) and there is no other source to be a
    -- supplement to. On MoP the pool is TSM-backed and the row is merely extra depth,
    -- which is not a reason to write a second extract: one lane, one answer to "what is
    -- one row", and an edition-keyed arm here would be a second. The wire schema admits
    -- the zero (`Copper`, so >= 0).
    --
    -- The consequence, stated rather than discovered downstream: a sub-1c-per-unit
    -- stack floors to 0 as well, so a zero in this cell means "no buyout price worth
    -- a copper per unit" and never "free". Every consumer of a pool this lane feeds has
    -- to read it that way.
    -- These API values are stack totals. Bounding the integer total BEFORE the
    -- division proves the emitted `unitBuyout * count` is safe too: flooring can
    -- only make that reconstructed total smaller than the already-safe input.
    local unitBuyout = floor(buyoutPrice / count)
    local timeLeft = nil
    if timeLeftAt then
        local read, band = pcall(timeLeftAt, index)
        timeLeft = read and band or nil
    end
    -- The protocol's 1..4 band, through `Scanner.lua`'s own clamp rather than a
    -- second copy of it: an out-of-range or absent band maps to the lowest valid
    -- bucket, because a 0 is rejected at the ingest boundary and would cost the
    -- whole upload rather than the row.
    local band = BBB.ScanRecords and BBB.ScanRecords.timeLeftBand
    return {
        itemID,
        count,
        unitBuyout,
        floor(minBid / count),
        band and band(timeLeft) or 1,
    }, true, itemID
end

-- Bank one extracted row on the visit, maintaining the unique-item count and the
-- scan-fresh price map inside the same pass — the shape `Scanner.lua` states at
-- `noteUniqueItem` and `noteScanPrice`: one table lookup per banked row, never a
-- second walk of the finished set.
--
-- THE PRICE IS NOTED FIRST, for a row the ceiling below refuses as well as for one it
-- banks. The replicate is in the client's own order, not sorted by price, so the rows
-- that fit under the cap are a PREFIX of the market, and a minimum over the prefix is
-- not an item's cheapest buyout wherever a cheaper listing sits past it. The scan-fresh
-- source would publish that figure, and Bridge's arbitration lets it replace the
-- delivered min buyout because it is newer. The cap bounds what the file holds; the
-- map is the lowest unit buyout of every listing the lane read.
local function bankRow(row)
    local itemID, unit = row[1], row[3]
    -- Only a POSITIVE unit price is a price. A bid-only row is banked below and
    -- priced by nothing, which is the same rule `recordScanPrice` applies.
    if unit > 0 then
        local held = visit.priceMap[itemID]
        if held == nil or unit < held then visit.priceMap[itemID] = unit end
    end
    local rows = visit.rows
    -- THE CEILING IS APPLIED HERE, at the one site every banked row passes through,
    -- and not at the read pass alone. The read (`readRows`) queues rows past the cap for
    -- their prices only, and the rows it QUEUED before reaching it are banked later by
    -- the retry — so a
    -- market larger than the cap with unresolved rows in the first `cap` listings used
    -- to settle with `cap + <however many the client answered late>` rows, and nothing
    -- downstream re-applies the bound (`StoreExport` does not, and `PruneExports`
    -- exempts the key it just wrote). The cap is read off the VISIT rather than from
    -- `maxRows()` because that helper is declared below this function.
    --
    -- UNGUARDED against a nil cap, deliberately, and on the rule `Scanner.lua` states
    -- over the same tunable: `beginVisit` always writes a number here (`maxRows`, whose
    -- StoredBound falls back to the edition's shipped default), so a nil could only mean
    -- a visit this file did not open — and raising inside the lane's own guarded paths
    -- is the fail-closed reading of that, where `rowCap and …` would quietly bank
    -- without a ceiling.
    if #rows >= visit.rowCap then
        -- A REFUSED ROW IS A TRUNCATED VISIT, and this flag is the only record that it
        -- happened: `listingsSeen` keeps counting the market the client advertised, so
        -- an export that stopped here holds fewer rows than it says the market holds.
        -- The settle sites turn the flag into `complete = false`, which is the legacy
        -- download lane's own rule over the same tunable (`Scanner.lua`'s
        -- `work.truncated`, read by `downloadStopReason`) and matters because the
        -- server RETAINS AND SERVES whatever a scan calls complete and never serves
        -- what it calls incomplete — so a silently capped export would be served as
        -- the whole market.
        visit.truncated = true
        return
    end
    rows[#rows + 1] = row
    -- PACKED AS IT IS BANKED, when the helper reads the packed shape (`beginVisit` took a
    -- packer from the seam only then): one formatted row inside the turn that already
    -- extracted it, so the store takes finished chunks instead of packing the whole
    -- market inside the one call that settles the visit. After the cap check above, so
    -- the packer holds exactly the rows the store is handed — the agreement StoreExport
    -- requires before it takes them.
    local packer = visit.packer
    if packer then packer:add(row[1], row[2], row[3], row[4], row[5]) end
    if not visit.seenIds[itemID] then
        visit.seenIds[itemID] = true
        visit.uniqueCount = visit.uniqueCount + 1
    end
end

-- ── Settling ────────────────────────────────────────────────────────────────

-- How many unresolved items a visit record names. A diagnostic on the SavedVariables
-- file, never a second copy of the market.
local UNRESOLVED_ITEM_IDS_MAX = 10

-- The items behind a visit's missing rows, for its record: the ones the client
-- refused to load first (see refuseItem), then every other item still queued, in read
-- order, each once, at most UNRESOLVED_ITEM_IDS_MAX of them. A queued row with no
-- item id is counted in `unresolved` and named nowhere.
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

-- The export ceiling, read through the ONE function every scan lane caps on
-- (`Scanner.lua`'s scanMaxRows, published on the seam): the per-edition default lives
-- there and nowhere else, so this lane and the crawl cannot answer differently for
-- one client. Unguarded like every other seam call in this file — without
-- `Scanner.lua` there is no seam to store through either.
local function maxRows()
    return BBB.ScanRecords.maxRows()
end

-- End the visit. `complete` says the lane holds the whole market the client
-- advertised; `stopReason` names the SITE that settled it, out of this lane's own
-- closed vocabulary:
--
--   "replicate-complete"    every advertised row was read
--   "replicate-row-cap"     every advertised row was answered for, but the export
--                           ceiling (`SCAN_MAX_ROWS`) refused some of them, so what
--                           reached disk is a PREFIX of the market rather than the
--                           market. Settled incomplete for the same reason the legacy
--                           download lane settles a truncated traversal incomplete
--                           (`Scanner.lua`'s `downloadStopReason`, "row-cap"): the
--                           ingest service retains and serves whatever claims to be a
--                           whole sweep, so a capped export that claimed one would be
--                           served as the whole market
--   "replicate-unresolved"  the retry bound was spent with rows still unreadable
--   "replicate-timeout"     the server said nothing at all inside
--                           `ANSWER_DEADLINE_SECONDS` — no list, and on a parked
--                           visit no ready edge either
--   "throttle-dropped"      the same deadline, on a visit whose outstanding request
--                           the client reported a dropped throttled message over —
--                           most likely ours, which is the only reason it is named
--   "replicate-refused"     the client raised on the request itself
--   "no-replicate-api"      the client publishes no `ReplicateItems` to ask with
--   "no-consent"            the gate that was open at the visit had closed by the
--                           commit (a revocation landed mid-visit)
--   "ruleset"               the WoW Forever ruleset reading moved under the visit:
--                           the client reported a different ruleset from the one
--                           the visit opened under, or none it could read, so its
--                           region was cleared and nothing it read is written
--
-- A visit holding NO rows writes no export and does NOT clobber the one on disk, the
-- same refusal `finishGetAllScan` makes for an empty download — but it still leaves a
-- verdict, because a surface with no verdict renders its pre-scan idle sentence over
-- a visit the player watched happen.
local function settle(stopReason, complete)
    if not visit then return end
    local current = visit
    -- The handle is nil'd BEFORE anything that can raise, which is the ordering
    -- `Scanner.lua`'s two finishers keep and for the same reason: a raise from inside
    -- the store must not leave a visit a later event can settle a second time.
    visit = nil
    generation = generation + 1
    local rows = current.rows
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = #rows
        record.unresolved = current.unresolved
        record.stopReason = stopReason
        -- WHICH items, beside how many rows: the count alone cannot tell a slow item
        -- cache from a listing the client will never read, and a single beta report
        -- has to. Written only where rows are missing, so a whole visit stays lean.
        if (current.unresolved or 0) > 0 then
            record.unresolvedItemIds = unresolvedItemIds(current)
            record.loadRefusedItems = #current.refusedItems
        end
    end
    local region = current.region
    -- A visit opens only with a region (`beginVisit`), so a nil one here is the WoW
    -- Forever ruleset reset's doing (`BBB:ResetReplicateVisitRegion`): the client
    -- reported a different ruleset from the one this visit was keyed under, or none it
    -- could read, and its listings belong to no market this lane can name. Settled as
    -- a refusal of its own — AHEAD OF THE EMPTY-VISIT RETURN, because a visit the reset
    -- re-keyed before any row banked (an empty answer, a timeout, a refused request)
    -- ended on the ruleset too, and its record and verdict must say so rather than
    -- keep the read's own reason.
    if not region then
        if record then record.stopReason = "ruleset" end
        BBB.ScanRecords.settleEmpty(current.manual, "ruleset")
        return
    end
    if #rows == 0 then
        BBB.ScanRecords.settleEmpty(current.manual)
        return
    end
    -- THE GATE IS ASKED AGAIN, at the write rather than only at the visit. A
    -- revocation reaches the game through `AppData.lua` at a `/reload`, so it cannot
    -- land inside one visit today — but this is the line between a consented
    -- observation and an unconsented one, and a gate that must never widen does not
    -- rest on a check made a minute earlier in another function. The same seam the
    -- visit opened on; `StoreExport` then keeps a standalone visit out of the export.
    if not BBB:ScanSweepAllowed(region) then
        if record then record.stopReason = "no-consent" end
        BBB.ScanRecords.settleEmpty(current.manual)
        return
    end
    local _, refused = BBB.ScanRecords.store(rows, {
        region = region,
        -- A whole-market replicate is one bulk download, which is exactly what the
        -- wire enum's `getAll` names — the same value the legacy download records
        -- for the same fact. The enum is closed (`{getAll, partial}`) and the
        -- desktop parser rejects anything else, so "replicate" is not available and
        -- would not be worth a wire change if it were.
        scanType = "getAll",
        startedAt = current.startedAt,
        manual = current.manual,
        -- EMPTY, NOT THE MAP, when an edge left the tail past the cap unread: the map is
        -- then the minimum over a slice of the market (`readRows`), which the scan-fresh
        -- source would publish over the delivered min buyout as the newer reading. An
        -- empty map is also the envelope's summary, which the login rebuild reads as
        -- "this sweep priced nothing" rather than re-deriving the slice from the rows.
        -- The rows themselves are stored as always.
        priceMap = current.tailUnread and {} or current.priceMap,
        -- The rows already packed as they banked (nil under a helper that reads only
        -- the flat shape), so the store does not pack the market a second time.
        packer = current.packer,
        uniqueCount = current.uniqueCount,
        stats = {
            complete = complete and true or false,
            -- One answer is one page, which is the same signal the download lane
            -- hands StoreExport when its frame lands.
            pagesSeen = 1,
            listingsTotal = current.listingsSeen,
            stopReason = stopReason,
            -- A whole-market answer has nothing to come back for: there is no
            -- cursor into a replicate, and the next visit asks for the whole thing
            -- again.
            resumable = false,
            seen = current.listingsSeen,
        },
    })
    -- The store's own ruleset refusal (StoreExport re-reads the ruleset at the write)
    -- is this visit's ending too: the record says so, rather than the read's own
    -- verdict over a visit that saved nothing.
    if refused == "ruleset" and record then record.stopReason = "ruleset" end
end

-- End a visit whose queue has emptied: every listing the market advertised has been
-- read and either banked or refused by the ceiling.
--
-- ONE DECISION, ONE PLACE. Two events reach this state — the resolve retry's finisher
-- and the item-load edge that empties the queue before the retry's first pass — and a
-- second copy of the test is how the two come to disagree about the same visit.
local function settleRead()
    -- Both callers have already established the visit. The guard is here so the
    -- truncation read cannot raise on a handle a re-entrant settle nil'd, and it
    -- returns rather than falling through to the complete arm: "no visit" is not a
    -- whole market.
    if not visit then return end
    if visit.truncated then
        -- A CAPPED VISIT PRICES THE WHOLE MARKET OR NOTHING. Its price map claims every
        -- listing the read reached, so a row still unresolved when the retry gave up is
        -- a listing it never priced, and it may be an item's cheapest: publishing the
        -- rest would show that item dearer than the market, newer than the delivered
        -- figure it then overrides. The rows the cap admits are stored all the same.
        if visit.tailPendingCount > 0 then visit.tailUnread = true end
        settle("replicate-row-cap", false)
        return
    end
    -- Completion is a count invariant, not merely an empty retry queue.
    -- Every auction advertised by the client must survive into the export.
    if #visit.rows ~= visit.listingsSeen then
        visit.unresolved = math.max(0, visit.listingsSeen - #visit.rows)
        settle("replicate-unresolved", false)
        return
    end
    settle("replicate-complete", true)
end

-- ── The answer deadline ─────────────────────────────────────────────────────
--
-- Has the server owed this visit an answer for longer than the bound? `visit.read` is
-- the whole test for "the answer arrived": once a list update has landed the lane is
-- no longer waiting on the server at all, and what remains is the resolve retry,
-- which carries its own two bounds. A visit with no recorded arm answers false rather
-- than true — an unbounded wait is the defect, and a missing measurement is not a
-- licence to settle somebody else's visit.
local function answerOverdue()
    if not visit or visit.read then return false end
    local armedAt, now = visit.answerArmedAt, BBB:ServerNow()
    if type(armedAt) ~= "number" or type(now) ~= "number" then return false end
    return (now - armedAt) >= ANSWER_DEADLINE_SECONDS
end

-- Give up on a visit the server never answered.
--
-- `announce` is the print, and it is the TIMER'S to make: a player who typed
-- `/bbb scan` over a stale visit gets a fresh scan instead of a post-mortem, so the
-- command path settles silently. Within the print, `manual` is the lane's standing
-- split (owner directive 2026-07-21, stated at `OnReplicateAuctionHouseShow`):
-- automatic capture never nags, so a player who merely walked up to an auctioneer
-- during a shut throttle window hears nothing and reads the verdict on the dock's
-- scan section instead.
--
-- NOTHING REACHES DISK. A settle with no rows goes to `ScanRecords.settleEmpty`,
-- which writes the in-memory verdict and leaves the export already there describing
-- the last reading that was whole — and rows only reach `visit.rows` from a list
-- update, which by `answerOverdue`'s own test has not happened. So the empty settle
-- here is structural rather than a discard this function performs.
local function settleAnswerTimeout(announce)
    if not visit then return end
    local manual = visit.manual
    -- A drop reported while our request was outstanding is the likeliest reason the
    -- answer never came, so the verdict carries its name; it is still the deadline,
    -- not the drop, that decided the visit was over (see OnReplicateThrottleDropped).
    settle(visit.dropSeen and "throttle-dropped" or "replicate-timeout", false)
    if announce and manual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT",
            "The auction house sent no listing within two minutes, so the"
            .. " scan was cancelled. Try again in a few minutes."))
    end
end

-- Arm, or re-arm, the deadline on the answer this visit is waiting for.
--
-- ONE DEADLINE, TWO ARM SITES — the park on the throttle and the request on the wire.
-- The LAST arm wins, because the wait it bounds moves: a visit that parked at minute
-- zero and got its request away at minute two is waiting on the server from minute
-- two, and holding it to the park's clock would cancel a scan the server was about to
-- answer. `answerArm` is what supersedes the earlier timer, which is needed BESIDE
-- the generation counter rather than instead of it: generation tells a timer its
-- visit is over, and `answerArm` tells a timer of THIS visit that it is no longer the
-- live one.
--
-- `C_Timer.After` hands back no handle, so a superseded or stale timer cannot be
-- cancelled and must instead find nothing to do — which is the shape
-- `armResolveTick` already establishes in this file.
--
-- THE BOUND IS THE CLOCK, NOT THE TIMER'S WORD, which is the same pairing
-- `finishOrWait` applies to the resolve retry (a pass count AND
-- `resolveDeadlineReached`). A callback that arrives before its delay has elapsed has
-- not established that the server is silent, and settling on it would cancel a scan
-- the server may be about to answer — so an early arrival re-arms for the remainder,
-- ONCE, and otherwise stands down. One re-arm is the second bound: without it a
-- client whose clock does not advance would trade an unbounded wait for an unbounded
-- chain of timers.
--
-- A CLIENT THAT REFUSES THE ARM LOSES THE DEADLINE AND NOTHING ELSE. Unlike
-- `armResolveTick`, this returns rather than settling: the visit may still be
-- answered, and the staleness check at `StartReplicateScan` is the half of this bound
-- that needs no timer at all.
local armAnswerDeadline

local function answerDeadlineReached(forGeneration, forArm)
    if not visit then return end
    if visit.generation ~= forGeneration then return end
    if visit.answerArm ~= forArm then return end
    -- `answerOverdue` is false the moment a list update has landed, so a timer that
    -- comes due while the resolve retry is still running finds nothing to do and the
    -- retry's own two bounds carry the visit from there.
    if answerOverdue() then
        settleAnswerTimeout(true)
        return
    end
    if visit.answerRearmed then return end
    visit.answerRearmed = true
    local armedAt, now = visit.answerArmedAt, BBB:ServerNow()
    if type(armedAt) ~= "number" or type(now) ~= "number" then return end
    armAnswerDeadline(ANSWER_DEADLINE_SECONDS - (now - armedAt), true)
end

armAnswerDeadline = function(seconds, rearm)
    if not visit then return false end
    if not rearm then
        visit.answerArm = (visit.answerArm or 0) + 1
        visit.answerArmedAt = BBB:ServerNow()
        visit.answerRearmed = nil
    end
    local forGeneration, forArm = visit.generation, visit.answerArm
    local armed = BBB.ClientAfter
        and BBB.ClientAfter(tonumber(seconds) or ANSWER_DEADLINE_SECONDS, function()
            answerDeadlineReached(forGeneration, forArm)
        end)
    return armed and true or false
end

-- ── The bounded resolve retry ───────────────────────────────────────────────

-- THE QUEUE IS INDEXED BY ITEM, because the load edge is per item. ITEM_DATA_LOAD_RESULT
-- names one item, and re-reading the whole queue on each of them made a cold item
-- cache quadratic: measured on a 41,302-listing market with 600 uncached items, 5.6
-- million GetReplicateItemInfo calls inside the client's event dispatch, ~300 extra
-- reads per banked row.
--
-- Each entry is `{ index = <replicate index>, itemID = <what the client is loading> }`
-- and lives in two places: `visit.pending`, every queued entry in read order (what the
-- backstop pass walks), and `visit.pendingByItem[itemID]`, the same entries grouped by
-- item (all the load edge re-reads). An entry either path banks is marked `done`, which
-- the other path skips; `visit.pendingCount` is the live count both keep. A row read
-- with no item id at all (the client answered nothing, or raised) has no bucket and is
-- re-read by the backstop pass alone.
local function queuePending(index, itemID, tail)
    local entry = { index = index, itemID = itemID, tail = tail or nil }
    visit.pending[#visit.pending + 1] = entry
    visit.pendingCount = visit.pendingCount + 1
    -- A row read past the cap is owed only its PRICE: it can never reach the full
    -- export, so it is counted apart and never reported as a row the market lost.
    if tail then visit.tailPendingCount = visit.tailPendingCount + 1 end
    if itemID then
        local bucket = visit.pendingByItem[itemID]
        if not bucket then
            bucket = {}
            visit.pendingByItem[itemID] = bucket
        end
        bucket[#bucket + 1] = entry
    end
end

-- Re-read one queued entry and bank it if the client now answers for it. Answers
-- whether the entry left the queue. An advertised row without readable item or stack
-- data stays queued, and the bounded retry refuses completeness if it never resolves.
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

-- The backstop pass: every entry still queued, in read order. Answers how many are
-- still outstanding.
local function sweepPending()
    visit.pending = retryList(visit.pending)
    return visit.pendingCount
end

-- The load edge: only the entries waiting on `itemID`.
local function sweepItem(itemID)
    local bucket = visit.pendingByItem[itemID]
    if not bucket then return end
    local remaining = retryList(bucket)
    visit.pendingByItem[itemID] = (#remaining > 0) and remaining or nil
end

-- The client could not load `itemID` at all (ITEM_DATA_LOAD_RESULT's `success` is
-- false), which is the shape a listing for an item that does not exist takes —
-- Auctionator's replicate reader documents it and skips such rows. They can never
-- resolve, so they leave the queue UNREAD: re-reading them only waited out the retry
-- bound on every visit that carried one. Completeness is untouched by this — the rows
-- are still missing from the export, so the visit settles `replicate-unresolved` and
-- its record names the item (unresolvedItemIds). Whether such a row should count
-- against completeness at all is the owner's call, not this lane's.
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

-- Measured from the retry's own start (`finishRead`), not from the read's: a market
-- read in bounded turns can take longer than the whole bound, and charging the read to
-- the retry settled such a visit with no pass at all.
local function resolveDeadlineReached()
    local now = BBB:ServerNow()
    local startedAt = visit.resolveStartedAt
    if type(now) ~= "number" or type(startedAt) ~= "number" then return false end
    return (now - startedAt) >= RESOLVE_MAX_SECONDS
end

local finishOrWait

-- One backstop pass, `RESOLVE_TICK_SECONDS` after the last. Generation-guarded, so a
-- timer armed by a visit that has since settled does nothing at all.
local function armResolveTick(forGeneration)
    local armed = BBB.ClientAfter and BBB.ClientAfter(RESOLVE_TICK_SECONDS, function()
        if not visit or visit.generation ~= forGeneration then return end
        visit.passes = visit.passes + 1
        sweepPending()
        finishOrWait()
    end)
    if armed then return true end
    -- The client would not take the timer, so there is no backstop and no way back
    -- here. Settle on what is banked rather than hold the visit open for an event
    -- that may never arrive.
    if visit.tailPendingCount > 0 then visit.tailUnread = true end
    settle("replicate-unresolved", false)
    return false
end

-- Settle, or wait for one more pass. The single place the two bounds are applied, so
-- the event path and the timer path cannot come to disagree about when the retry is
-- over. `final` is the session ending (OnReplicatePlayerLogout): no pass can come after
-- it, so the bound counts as spent.
finishOrWait = function(final)
    if not visit then return end
    local outstanding = visit.pendingCount
    if outstanding == 0 then
        visit.unresolved = 0
        settleRead()
        return
    end
    if final or visit.passes >= RESOLVE_MAX_PASSES or resolveDeadlineReached() then
        -- The bound is spent. What it cost is RECORDED rather than swallowed: the
        -- count of rows the client never resolved is the difference between "this
        -- market has 400 listings" and "we read 400 of the 402 it advertised", and
        -- nothing downstream can recover it from the row array.
        -- A row past the cap the client never answered leaves the price map short of
        -- the market it claims, so the visit publishes no price (`settleRead`); it is
        -- not a row the file lost, so only the rows under the cap are reported.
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

-- IN BOUNDED TURNS, like every other lane that reads a market (addon-design decision
-- 3: SCAN_ROWS_PER_TICK rows and SCAN_WORK_BUDGET_MS a turn, "so a large result cannot
-- monopolize one frame"). The whole market used to be read, banked and — on a warm
-- cache — stored inside the one REPLICATE_ITEM_LIST_UPDATE handler call: 0.05 s for
-- 41,302 rows and 0.17 s for 120,000 on the harness interpreter, and more on a client.
-- The FIRST turn runs in the event itself, so a market that fits in one reads exactly
-- as it always did; the rest follow on `ClientAfter(0)`, a frame apart. The two
-- tunables are the legacy lane's own, read raw: the pace tiers do not run on this lane
-- (decision 3), so there is no tier to scale them by.
--
-- One turn from `visit.readCursor`. Answers true once the read is over: every
-- advertised listing has been read (those past the cap for their price alone), or an
-- unbounded read spent its tail allowance past the cap (below). False when the turn's
-- budget ran out first.
--
-- AN UNBOUNDED READ PRICES ONLY A BOUNDED TAIL. The edges that finish a read in one
-- handler (`completeReadNow`: an AUCTION_HOUSE_CLOSED or PLAYER_LOGOUT mid-read, and a
-- client that refuses the next turn's timer) read up to the cap as they always did,
-- and past it at most a quarter of the cap more, for the price alone. Reading on to the
-- market's end was every remaining listing inside that one handler: about 100,000
-- reads on a 120,000-listing MoP realm closed 20,000 rows in. A market just past the
-- cap (the measured 41,302 against 40,000) still fits. One that does not leaves its
-- tail unread, and the visit then publishes no price at all (`tailUnread`, read by
-- `settle`): the rows it did price are a slice of a market in the client's order, and
-- a slice minimum is not an item's cheapest (`bankRow`).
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
    -- Replicate indexes are zero-based, unlike Lua's output arrays: `readLast` is the
    -- numeric for loop's own limit (count - 1), so the walk visits exactly the indices
    -- `for index = 0, count - 1` did, a fractional or unreadable count included.
    while visit.readCursor <= visit.readLast do
        -- The read pass's own cap site. A listing read with the export already full
        -- cannot reach the file, so the visit is truncated, whichever way the row then
        -- goes: `bankRow` refuses a resolved one from the export (after pricing it),
        -- and one the client has not cached is queued like any other, because its
        -- price is still owed: the settle withholds the visit's prices while any
        -- queued row stays unresolved (`settleRead`).
        --
        -- THE READ GOES ON PAST THE CAP ALL THE SAME, and only for the price. It used to
        -- stop here, so the price map was the minimum over a prefix of the market in the
        -- client's order (see `bankRow`), and on a MoP realm past the 40,000-row cap
        -- that was every visit. Reading on costs the rest of the market in the same
        -- bounded turns, which is the read a Forever market up to its own cap already
        -- takes. An unbounded read reads on only as far as its tail allowance (above).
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
            -- Sampled every other row, as the legacy extract samples the same clock:
            -- a C call per row is the cost the budget exists to bound.
            if clock and processed > 0 and processed % 2 == 0
                and clock() - startedAt >= budgetMs
            then
                return false
            end
        end
        local index = visit.readCursor
        visit.readCursor = index + 1
        processed = processed + 1
        local row, resolved, itemID = extractRow(index, info, timeLeftAt)
        if row then
            bankRow(row)
        elseif not resolved then
            queuePending(index, itemID, pastCap)
        end
    end
    return true
end

-- The read is over: ask for the items the client did not hold, say what was found, and
-- settle or hand the queue to the bounded resolve retry.
local function finishRead()
    -- ASK THE CLIENT FOR THE ITEMS IT DOES NOT HOLD, once per distinct id rather than
    -- once per row: a stack of the same item posted forty times is one load, and
    -- forty requests for it is forty round trips this lane has no reason to spend.
    --
    -- The id comes off the read above rather than from a second `GetReplicateItemInfo`
    -- call per queued row: the extract already destructured it, and re-reading an
    -- eighteen-value tuple to recover one number is the cost this lane is least able
    -- to afford on the market it is largest for.
    if visit.pendingCount > 0 then
        -- NAMESPACED and contained, the shape `UI/Widgets.lua` states for the same
        -- accessor: `_G.C_Item and _G.C_Item.X` short-circuits on nil and false alone,
        -- so a co-resident addon that left a number there raises on the index — one
        -- expression before the pcall meant to contain it. There is no bare-global
        -- fallback: `RequestLoadItemDataByID` has only ever lived in the namespace.
        local loader = nil
        local ns = rawget(_G, "C_Item")
        if type(ns) == "table" then
            local read, f = pcall(function() return ns.RequestLoadItemDataByID end)
            if read and type(f) == "function" then loader = f end
        end
        for i = 1, #visit.pending do
            local itemID = visit.pending[i].itemID
            if itemID and not visit.wanted[itemID] then
                visit.wanted[itemID] = true
                if loader then pcall(loader, itemID) end
            end
        end
    end
    -- ANNOUNCED BEFORE THE SETTLE, once per visit: at this point the market has been
    -- read and the counters are final, and `finishOrWait` either ends the visit here
    -- or hands it to the bounded resolve retry — in which case this is the only
    -- chance a surface gets to say what the read actually found.
    notifyScanState()
    visit.resolveStartedAt = BBB:ServerNow()
    finishOrWait()
end

-- One turn of the read, for the visit of `forGeneration`, and the arm of the next.
--
-- CONTAINED, because a turn that raised would leave a visit that can never settle:
-- the answer deadline stands down once the answer is in (`visit.read`), and the resolve
-- retry is not armed until the read ends — so `/bbb scan` would answer "already
-- running" for the rest of the session. A turn that raises settles the visit with what
-- it banked, as the market with rows missing that it is (never complete).
--
-- A CLIENT THAT REFUSES THE TIMER gets the rest of the read now, unbounded, rather than
-- a visit held open on a turn that will never come: one hitch beats no settle at all.
local readTurn
readTurn = function(forGeneration)
    if not visit or visit.generation ~= forGeneration then return end
    -- A FINISHED READ TAKES NO MORE TURNS. The edges that finish a read at once
    -- (completeReadNow) leave the turn armed before them queued under the same
    -- generation, and that turn found the cursor past the end, finished the read a
    -- second time and armed a second resolve chain, which spent the retry's passes
    -- twice as fast.
    if visit.readFinished then return end
    local ok, finished = pcall(function()
        if not readRows() then return false end
        visit.readFinished = true
        finishRead()
        return true
    end)
    if not ok then
        if visit and visit.generation == forGeneration then
            visit.unresolved = math.max(0, (tonumber(visit.listingsSeen) or 0) - #visit.rows)
            if visit.tailPendingCount > 0 then visit.tailUnread = true end
            settle("replicate-unresolved", false)
        end
        return
    end
    if finished or not visit or visit.generation ~= forGeneration then return end
    -- Progress, a turn at a time, for the surfaces that render it.
    notifyScanState()
    local armed = BBB.ClientAfter and BBB.ClientAfter(0, function()
        readTurn(forGeneration)
    end)
    if not armed then
        visit.readUnbounded = true
        readTurn(forGeneration)
    end
end

-- Finish a read still owed turns, NOW and unbounded, for the two edges past which no
-- turn will come. A /reload fires AUCTION_HOUSE_CLOSED as the UI tears down and takes
-- every armed timer with it, and a logout ends the session outright — so the rest of
-- the read happens at that edge or never, and a read in one event (which this lane
-- was) never had the window at all. One hitch, only on a visit closed mid-read, and
-- bounded past the cap by `readRows`' tail allowance.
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

-- Put the one whole-market request of this visit on the wire, or park on the
-- throttle. Answers whether anything is now in flight (a request, or a wait for the
-- ready edge).
--
-- `announce` is a player waiting on this call — the command, or the ready edge of a
-- visit a player asked for — who hears the request start or park. The automatic
-- path never passes it: automatic capture never speaks (owner directive 2026-07-21).
local function requestMarket(announce)
    if not visit or visit.requested then return true end
    local replicate = houseCall("ReplicateItems")
    if not replicate then
        -- A modern-house client with no `ReplicateItems` is one nobody can install
        -- (Forever and MoP 5.5.4 both export it), and there is nothing to fall back
        -- to: the search family is capped at 100 queries a minute and the client's own
        -- documentation forbids scanning with it — and on a MoP realm running this
        -- house the paged crawl has no house either. Settle rather than hold the visit
        -- open.
        settle("no-replicate-api", false)
        return false
    end
    if throttleReady() == false then
        -- The server is busy. Park: `AUCTION_HOUSE_THROTTLED_SYSTEM_READY` is the
        -- client's own signal that the window reopened, and it is the whole reason
        -- this lane does not poll.
        visit.waitingForThrottle = true
        -- ARMED AT THE FIRST PARK ONLY. Every other caller of this function can reach
        -- this branch again — the ready edge with a gate that still reads shut, and
        -- `/bbb scan` over a parked visit — and re-arming on each of them would let a
        -- chatty client extend the bound one edge at a time, which is the unbounded
        -- wait this deadline exists to close.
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
    -- THE WAIT THAT MATTERS STARTS HERE: the request is on the wire and the server
    -- owes an answer. Re-armed over the park's deadline (the last arm wins), so a
    -- visit that waited out a throttle window still gets its own two minutes.
    armAnswerDeadline()
    if announce then
        BBB:Print(BBB.LocaleLabel("SCANMSG_START_FULL", "Reading the whole auction house…"))
    end
    return true
end

-- Open a visit, if this client and this install have one to open. Answers the visit
-- table or nil.
local function beginVisit(manual)
    if not replicateLaneSupported() then return nil end
    -- CAPABILITY AND CONSENT, before anything reaches the wire, through the SAME seam
    -- the legacy lane opens on: `ScanSweepAllowed` is
    -- `MarketCollectionConsented() and IsScanUploadSupported(region)`, or a standalone
    -- install (no helper has ever written here) on that same capability. An install
    -- that has neither, or a region with no lane for this edition (Forever and MoP are
    -- both US and EU only, decisions D3 and IsScanUploadSupported's `mists` arm), asks
    -- the server for nothing at all.
    local region = BBB:GetUploadRegionKey()
    -- THE RULESET CHECKPOINT (Bridge.lua `ConfirmRulesetKey`), asked whatever the gate
    -- below answers. An auction house opening is a moment the player is standing in
    -- the market the session keyed, and a Hardcore region is refused by that gate
    -- before any write could notice the session was keyed normal — so a session with
    -- no other write after the client reports Hardcore would keep pricing and
    -- registering the normal market. A contradiction re-keys it here.
    --
    -- A REFUSAL RE-READS THE REGION, and the gate below decides on the reading the
    -- re-keyed session reports, never on the region read before the check: the
    -- refusal is the proof that one was stale, and a visit opened under it would
    -- spend the account's fifteen-minute whole-market allowance on a market the store
    -- then refuses to write. A region that still cannot be confirmed opens nothing.
    if region and type(BBB.ConfirmRulesetKey) == "function"
        and not BBB:ConfirmRulesetKey(region) then
        region = BBB:GetUploadRegionKey()
        if region and not BBB:ConfirmRulesetKey(region) then region = nil end
    end
    if not region or not BBB:ScanSweepAllowed(region) then
        if manual then
            if not region and type(BBB.ForeverRulesetUnreadable) == "function"
                and BBB:ForeverRulesetUnreadable() then
                -- /bbb status's own sentence for this refusal, so the two agree.
                BBB:Print(BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE",
                    "WoW Forever ruleset unreadable: no capture") .. ".")
            elseif not region or not BBB:IsScanUploadSupported(region) then
                BBB:Print(BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                    "Auction scan sharing is not available for this game version or region")
                    .. ".")
            elseif BBB:CollectionPolicyUnwritten() then
                -- ScanStatusText's own discriminator: no policy in AppData.lua is the
                -- app's sync still to land, not a signed-out app.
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
    -- A MANUAL SCAN NEEDS AN AUCTIONEER, on the legacy lane's own rule (Scanner.lua's
    -- StartScan): a request from away from one answers nothing and spends the account's
    -- allowance the next real visit needed. Refused only on PROOF — the house seen to
    -- close — so a command before the session's first visit still goes out. The
    -- automatic path is an auction house opening, so it never reaches this refusal.
    if manual and type(BBB.IsAuctionHouseOpen) == "function"
        and BBB:IsAuctionHouseOpen() == false
    then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
        return nil
    end
    -- A NEUTRAL HOUSE IS A MARKET OF ITS OWN, and no key this lane writes can hold it.
    -- Booty Bay, Gadgetzan and Everlook each run one cross-faction auction house,
    -- separate from both faction houses and much smaller than either; everything that
    -- reaches disk here is keyed `<Realm>-<playerFaction>`, and the wire faction enum is
    -- {Alliance, Horde}, so a replicate there would replace the realm's faction export
    -- with a few hundred neutral listings, reprice its tooltips off them, and could earn
    -- that faction's three-hour window. The lane stands the visit down instead.
    --
    -- THE READING IS `Scanner.lua`'s, asked through the accessor it publishes rather
    -- than re-derived: `readAuctionHouseKind` reads `GetAuctionHouseDepositRate()` (5 is
    -- a faction house, 25 a neutral one) and lets `UnitFactionGroup("npc")` VETO a
    -- neutral rate at the player's own auctioneer, never promote an unreadable one. One
    -- reading, taken once per visit at the open, so the two lanes cannot come to
    -- disagree about the house in front of the player.
    --
    -- FAIL-SAFE, and that is what makes it safe to apply here at all: only a POSITIVE
    -- neutral reading stands the lane down. MoP exports the rate function, so the
    -- reading is real there; WoW Forever is a 1.x world that publishes none, so the
    -- answer is "cannot tell" on every Forever visit and this lane behaves exactly as it
    -- did before the guard existed. Refused on both paths and said only on the manual
    -- one, which is the ordering `StartScan` keeps for the legacy crawl — and the SAME
    -- sentence, so one state has one wording.
    if type(BBB.IsNeutralAuctionHouse) == "function" then
        local read, neutral = pcall(BBB.IsNeutralAuctionHouse, BBB)
        if read and neutral then
            if manual then
                BBB:Print(BBB.LocaleLabel("SCANMSG_NEUTRAL_HOUSE",
                    "This is a neutral auction house, a market of its own that this"
                        .. " addon does not scan. Use your faction's auction house."))
            end
            return nil
        end
    end
    -- INSIDE THE ALLOWANCE WINDOW NOTHING IS ASKED, and nothing is written: the last
    -- answer is still the freshest reading this account can get, so its record and
    -- verdict stand (Scanner's OnAuctionHouseShow keeps the verdict for the same
    -- reason). Said only to a player who asked, with the wait.
    local wait = allowanceWait()
    if wait then
        if manual then
            BBB:Print(BBB.FormatLabel("SCANMSG_REPLICATE_WAIT",
                "The auction house allows one whole-market scan every"
                    .. " 15 minutes. The next is available in %d min.",
                math.max(1, math.ceil(wait / 60))))
        end
        return nil
    end
    generation = generation + 1
    visit = {
        generation = generation,
        region = region,
        manual = manual and true or false,
        startedAt = BBB:ServerNow(),
        requested = false,
        waitingForThrottle = false,
        read = false,
        -- READ ONCE PER VISIT, and shared by every bank site (`bankRow`, and through it
        -- the read pass and the bounded resolve retry). Per visit rather than per bank
        -- because `BBB.SCAN_MAX_ROWS` is a tunable an `AppData.lua` write can move
        -- mid-session, and a bound that moved between the read pass and the retry would
        -- be two different ceilings on one export.
        rowCap = maxRows(),
        -- Raised by either cap site, read by `settleRead`. Initialised here rather
        -- than left nil so the field is part of the visit's declared shape: a reader
        -- of this table should not have to know that "absent" means "whole".
        truncated = false,
        -- Raised by `readRows` when an unbounded read spent its tail allowance past the
        -- cap before the market's end, read by `settle`: this visit's prices are a slice.
        tailUnread = false,
        rows = {},
        -- The resolve queue and its per-item index; see queuePending.
        pending = {},
        pendingByItem = {},
        pendingCount = 0,
        -- How many of `pendingCount` were read past the cap, owed only their price.
        tailPendingCount = 0,
        -- Items the client refused to load, in the order it said so (refuseItem).
        refusedItems = {},
        wanted = {},
        priceMap = {},
        -- The seam's packer when this install's helper reads the packed export, else nil
        -- (`BBB.ScanRecords.newPacker` asks the same gate StoreExport asks at the write).
        -- Taken once per visit like `rowCap`: AppData.lua is sourced at load only, so the
        -- answer cannot move under a visit, and the store re-asks it anyway.
        packer = BBB.ScanRecords.newPacker(),
        seenIds = {},
        uniqueCount = 0,
        listingsSeen = 0,
        unresolved = 0,
        passes = 0,
        resolveStartedAt = nil,
    }
    visit.record = beginVisitRecord()
    return visit
end

-- ── Event handlers ──────────────────────────────────────────────────────────

-- The auction house opened. A NEW visit always supersedes whatever the last one left
-- behind: the generation bump makes every timer the previous visit armed stand down,
-- so a visit the player walked away from mid-retry cannot settle over this one.
function BBB:OnReplicateAuctionHouseShow()
    if not replicateLaneSupported() then return end
    -- THE AUTOSCAN SWITCH, which this listener is the only reader of on a modern-house
    -- client.
    -- `Scanner.lua`'s OnAuctionHouseShow reads it for the legacy lane, but behind the
    -- legacy-client stand-down, so on this client that gate never ran and `/bbb
    -- autoscan off` confirmed a switch the automatic replicate ignored. Read through
    -- ProfileTable exactly as the legacy gate reads it: a corrupt truthy scalar
    -- answers nil, and an unreadable preference is not a consent to capture. The
    -- manual boost (`StartReplicateScan`) stays ungated, as it is on the legacy lane.
    local sc = self:ProfileTable("scanner")
    if not sc or not sc.enabled then return end
    -- Automatic capture, exactly as the legacy lane does it (owner directive
    -- 2026-07-21): no print and no nagging — an ineligible or opted-out install
    -- simply sees nothing.
    if not beginVisit(false) then return end
    requestMarket()
end

-- `/bbb scan` and the panel's "Scan now", through `Scanner.lua`'s `StartScan`, which
-- routes here on a client whose house is the modern one rather than refusing. The AUTOMATIC start is not
-- one of them: it is this file's own AUCTION_HOUSE_SHOW listener above. `manual` is
-- the player-asked flag the legacy entry computes.
function BBB:StartReplicateScan(manual)
    if not replicateLaneSupported() then return end
    -- A VISIT OLDER THAN THE DEADLINE IS NOT A VISIT IN FLIGHT, whatever the timer
    -- did. This is the half of the bound that needs no timer: `C_Timer.After` hands
    -- back no handle, a client may refuse the arm outright, and the symptom the owner
    -- met was precisely `SCANMSG_ALREADY_RUNNING` printed over a visit that could
    -- never finish. Settled SILENTLY — the player asked for a scan, and a fresh one
    -- starting is a better answer than a post-mortem of the one they did not know
    -- about.
    if visit and answerOverdue() then settleAnswerTimeout(false) end
    if visit then
        -- A visit is already in flight. ADOPT it as manual so its verdict is reported
        -- to the player who asked, and ask the server for nothing more: the throttle
        -- allows roughly one whole-market request every fifteen minutes and this
        -- visit already holds one.
        if manual then
            visit.manual = true
            if visit.requested then
                self:Print(BBB.LocaleLabel("SCANMSG_ALREADY_RUNNING",
                    "A scan is already running. It will report when it finishes."))
            else
                -- Parked on the throttle rather than waiting on an answer: the
                -- player's command is a fresh attempt at the gate, which may have
                -- opened since the visit did.
                requestMarket(true)
            end
        end
        return
    end
    if not beginVisit(manual and true or false) then return end
    requestMarket(manual)
end

-- The client says the throttled message window reopened. The parked request goes out
-- now, and a second ready edge in the same visit asks for nothing: `requestMarket`
-- returns immediately once `requested` is set.
function BBB:OnReplicateThrottleReady()
    if not visit or not visit.waitingForThrottle then return end
    -- A player who asked heard the park; they hear the start. A still-shut gate here
    -- parks again silently — they were already told it is waiting.
    if throttleReady() == false then return end
    requestMarket(visit.manual)
end

-- A throttled message was dropped. EVIDENCE, NEVER A VERDICT: the event is global to
-- the throttled message system — the Blizzard auction UI, the owned-auction query,
-- this addon's search coordinator and every other addon's auction traffic send
-- through it — and it names no message. Settling on it ended visits it was never
-- about: a parked visit (nothing of ours sent) lost its request to the ready edge
-- that followed, a visit already reading stored a partial market and ignored the item
-- load that would have completed it, and a visit whose answer was still on its way
-- discarded that answer with the allowance already spent.
--
-- So it is ATTRIBUTABLE ONLY to a request still owed an answer — sent, and not yet
-- read — and even there it is only recorded. The answer deadline that already bounds
-- the wait decides: an answer that arrives is read as any other, and one that never
-- does settles at the deadline under this event's name (settleAnswerTimeout). Rows
-- only reach `visit.rows` from a list update, so that settle writes nothing to disk.
function BBB:OnReplicateThrottleDropped()
    if not visit or not visit.requested or visit.read then return end
    visit.dropSeen = true
end

-- The auction house closed, so this lane's visit record closes with it: `/bbb status`
-- reads a record without `ahClosedAt` as a visit still in progress, and every replicate
-- record used to stay open — a visit that ended hours ago read as "this visit so far".
--
-- CALLED BY `Scanner.lua`'s OnAuctionHouseClosed, never registered here: that handler
-- owns AUCTION_HOUSE_CLOSED through a direct registration, and AceEvent binds one
-- handler per (addon, event) — a listener of this lane's own, fan-out included, would
-- replace the crawl's teardown. Only the lane's own latest record, and only once: a
-- reopen inside the allowance window opens no visit, so a later close is not that
-- record's to re-date. A visit still in flight keeps running; its record is dated.
function BBB:OnReplicateAuctionHouseClosed()
    if not replicateLaneSupported() then return end
    -- A read still in progress finishes first, while the house's answer is certainly
    -- still readable (completeReadNow), so the record dated below is the settled one.
    completeReadNow()
    local scanner = scannerSection()
    local record = scanner and scanner.lastVisit
    if type(record) ~= "table" or record.lane ~= "replicate" then return end
    if record.ahClosedAt ~= nil then return end
    record.ahClosedAt = BBB:ServerNow()
end

-- The session is ending: a read still owed turns finishes now (completeReadNow).
-- Through the fan-out, beside Scanner.lua's own logout settle and the collectors'
-- flushes — AceEvent binds one handler per event, so never a RegisterEvent.
--
-- AND A READ THAT HAS FINISHED SETTLES NOW, if the bounded resolve retry still holds it
-- open. A cold item cache leaves some listings waiting on the client, and the retry's
-- one-second passes are timers, which a /reload or logout takes with the UI — while
-- completeReadNow covers only a read still owed turns. So a /reload inside those few
-- seconds, which is the usual way a player hands a scan to the helper, used to leave
-- every banked row in memory to die with the session: on Forever, where the scan is the
-- feed, the whole observation was lost and the fifteen-minute allowance spent. One last
-- pass banks whatever the client can answer by now, and the rest settle as the
-- incomplete sweep they are (`replicate-unresolved`, never complete), through the same
-- decision the retry's own bounds reach, so StoreExport's rules for an incomplete
-- export apply unchanged.
function BBB:OnReplicatePlayerLogout()
    if not replicateLaneSupported() then return end
    completeReadNow()
    if visit and visit.readFinished then
        sweepPending()
        finishOrWait(true)
    end
end

-- The market arrived. Read it ONCE: the client may fire this event again for the
-- same result set, and a second read would bank every row twice.
function BBB:OnReplicateListUpdate()
    if not visit or visit.read then return end
    visit.read = true
    -- The allowance is spent the moment the server answers, whatever the read then
    -- finds, so the window is stamped here rather than at the settle.
    local scanner = scannerSection()
    if scanner then scanner.lastReplicateAt = BBB:ServerNow() end
    readMarket()
end

-- A row's item finished loading. Re-read only the rows waiting on THAT item (see
-- queuePending) and settle the moment the queue empties, which on an ordinary client
-- is well before the backstop timer's first pass.
function BBB:OnReplicateItemDataLoaded(_, itemID, success)
    if not visit or visit.pendingCount == 0 then return end
    itemID = tonumber(itemID)
    -- Only for an item this visit actually asked about. The event is global and
    -- every addon's loads reach it, so an unrelated one must not spend a pass — and a
    -- payload naming no item names no rows either; the backstop pass covers them.
    if not itemID or not visit.wanted[itemID] then return end
    -- `success` false only: the documented payload is `(itemID, success)`, and a
    -- client that sends no second value is not a client that refused.
    if success == false then
        refuseItem(itemID)
    else
        sweepItem(itemID)
    end
    if visit.pendingCount == 0 then
        visit.unresolved = 0
        settleRead()
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- Reached from `Scanner.lua`'s `InitScanner`, which Core wires at PLAYER_LOGIN under
-- `ScanSweepAllowed` — the same seam this lane's own visits open on, so the two
-- cannot come to disagree about whether the install sweeps.
--
-- INERT ON EVERY OTHER CLIENT. Not "registered and then refusing": nothing is
-- registered, no frame is created, no state is touched. A client whose house is not
-- the modern one has no replicate lane at all, and the cheapest way to keep that rule
-- is to leave nothing for it to govern.
function BBB:InitReplicateScan()
    if not replicateLaneSupported() then return end
    -- The three events that would COLLIDE on AceEvent ride a private frame; see the
    -- header for which module already holds each of them. Unnamed, created lazily and
    -- reused, so a re-init (an AceAddon disable/enable cycle) does not leave a second
    -- frame registered.
    if not eventFrame and type(_G.CreateFrame) == "function" then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if ok and type(frame) == "table" and type(frame.RegisterEvent) == "function"
            and type(frame.SetScript) == "function"
        then
            frame:SetScript("OnEvent", function(_, event, ...)
                -- Every turn of this lane runs inside a pcall, for the reason
                -- `Scanner.lua`'s `runGuarded` states at length: a raw OnEvent script
                -- runs inside the client's own frame dispatch, and an unprotected
                -- raise there propagates out of this addon entirely.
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
        end
    end
    if eventFrame then
        -- ONE pcall PER registration: `RegisterEvent` raises on an event the client
        -- does not publish, and a client missing one of the four must still get the
        -- other three.
        for _, event in ipairs({
            "REPLICATE_ITEM_LIST_UPDATE",
            "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
            "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
            "ITEM_DATA_LOAD_RESULT",
        }) do
            pcall(eventFrame.RegisterEvent, eventFrame, event)
        end
    end
    -- AUCTION_HOUSE_SHOW goes through the Collectors fan-out, never RegisterEvent:
    -- `Scanner.lua` and `OwnedAuctions.lua` both listen for it and AceEvent binds one
    -- handler per (addon, event), so a direct registration here would silently
    -- replace whichever of them Core wired first. Priority 10 puts this beside the
    -- owned-auction request rather than behind the panel's build.
    if type(self.AddEventListener) == "function" then
        self:AddEventListener("AUCTION_HOUSE_SHOW", "OnReplicateAuctionHouseShow", 10)
        -- The logout half of completeReadNow; the close half is forwarded by
        -- Scanner.lua, which owns AUCTION_HOUSE_CLOSED.
        self:AddEventListener("PLAYER_LOGOUT", "OnReplicatePlayerLogout")
    end
end

-- Whether this client's scan lane is this one (replicateLaneSupported), for
-- `Scanner.lua`'s routing and its "is there a scan lane" predicate.
function BBB:ReplicateLaneSupported()
    return replicateLaneSupported()
end

-- Clear the region of the visit in flight when it no longer agrees with the live WoW
-- Forever ruleset reading (Constants.lua `RulesetAgrees`), so the visit settles as a
-- "ruleset" refusal and writes nothing.
--
-- THE REGION IS THIS LANE'S COPY OF THE SESSION IDENTITY: `beginVisit` reads it once,
-- and a visit runs for as long as the client takes to answer and resolve the whole
-- market. A visit that opened on a normal reading and is still reading when the client
-- reports Hardcore holds Hardcore listings under a normal region; `StoreExport` refuses
-- that write on its own, and this makes the refusal the visit's rather than the
-- store's, so nothing about it reaches the export path at all.
--
-- ONLY A DISAGREEING REGION IS CLEARED. `GAME_RULES_CHANGED` resets the session for any
-- game-rule change, and a visit whose region the live reading still confirms is a
-- visit worth keeping. Published for Core's `ResetRulesetIdentity`, the one caller.
function BBB:ResetReplicateVisitRegion()
    if not visit or not visit.region then return end
    local agrees = true
    if type(BBB.RulesetAgrees) == "function" then
        local ok, answer = pcall(BBB.RulesetAgrees, BBB, visit.region)
        agrees = ok and answer == true
    end
    if not agrees then visit.region = nil end
end

-- Seconds until this account's replicate allowance refills, or nil (see
-- allowanceWait). Published for `Scanner.lua`'s OnAuctionHouseShow, which keeps the
-- last verdict across an open this lane will not scan; nil on every other client.
function BBB:ReplicateThrottleWait()
    if not replicateLaneSupported() then return nil end
    return allowanceWait()
end

-- The visit in flight, for a diagnostic surface and for the merge gate. A COPY of the
-- scalars, never the live table: a reader must not be able to move the lane's own
-- state. Nil when no visit is open, which is every moment on a client this lane
-- declined.
function BBB:ReplicateScanState()
    if not visit then return nil end
    return {
        region = visit.region,
        manual = visit.manual,
        requested = visit.requested,
        waitingForThrottle = visit.waitingForThrottle,
        -- The answer's own edge, published because it is the difference between
        -- "waiting for the auction house" and "reading listings" — two phases a
        -- surface has to name differently and cannot tell apart from the counters
        -- alone, since a market of nought listings reads as neither.
        read = visit.read and true or false,
        rows = #visit.rows,
        pending = visit.pendingCount,
        passes = visit.passes,
        listingsSeen = visit.listingsSeen,
    }
end

-- The LAST visit's verdict, for a surface that has to say what happened at this
-- auctioneer rather than only what is happening now.
--
-- Read off `scanner.lastVisit`, which is where this lane and `Scanner.lua` both write
-- it, so the accessor answers on every flavor and the `lane` field says which lane
-- wrote the record a caller is holding. A COPY of the scalars, never the live table:
-- the record is a durable diagnostic somebody reads off the SavedVariables file hours
-- later, and a reader must not be able to move it.
--
-- Read-only, and that is a property rather than a description: this function is
-- reachable from a surface's paint pass, so it opens no visit, arms no timer, prints
-- nothing and touches no lane state.
-- A copy of a record's id list, bounded like the list itself; nil for anything else.
local function copyIds(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, math.min(#list, UNRESOLVED_ITEM_IDS_MAX) do out[i] = list[i] end
    return out
end

function BBB:ReplicateLastVisit()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    local record = scanner.lastVisit
    if type(record) ~= "table" then return nil end
    return {
        lane = record.lane,
        visitStartedAt = record.visitStartedAt,
        -- The close's stamp (OnReplicateAuctionHouseClosed): with visitStartedAt, the
        -- visit's duration, and nil while the house is still open.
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
