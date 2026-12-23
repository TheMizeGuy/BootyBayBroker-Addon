-- The legacy auction house's scan (a page-by-page crawl, or the whole-market download), the
-- auction-house events every scan depends on, and `/bbb scan`. Where the modern house runs,
-- `ReplicateScan.lua` scans instead. Whoever holds unwritten rows stores them when the house
-- closes, which a `/reload` also causes, and again at `PLAYER_LOGOUT`. Lua 5.1 allows 200 locals in
-- the main chunk and refuses the whole file past that, so many helpers here sit in `do` blocks.

local _, BBB = ...

-- `ScanSeal.lua` takes this table off `BBB` at the end of loading, so that no other addon can store
-- a forged scan.
local shared = BBB._scanShared
local scanMaxRows, clampTimeLeft = shared.scanMaxRows, shared.clampTimeLeft
local notifyScanState, reportStoreOutcome = shared.notifyScanState, shared.reportStoreOutcome
local setLastOutcome, getLastOutcome = shared.setLastOutcome, shared.getLastOutcome
local noteScanPrice, adoptScanPrices = shared.noteScanPrice, shared.adoptScanPrices

-- List-update events to wait for unresolved rows, per page on the crawl.
BBB.SCAN_MAX_EVENTS = BBB.SCAN_MAX_EVENTS or 40
-- Times one page may be looked at again while it reads empty or still shows another answer.
BBB.SCAN_MAX_PAGE_RECHECKS = BBB.SCAN_MAX_PAGE_RECHECKS or 40
-- Times a page may be begun again over a row the client has not loaded, before it is taken without
-- that row.
BBB.SCAN_MAX_RESOLUTION_RECHECKS = BBB.SCAN_MAX_RESOLUTION_RECHECKS or 40
-- Page queries in a row that may raise an error before the scan ends.
BBB.SCAN_MAX_QUERY_REFUSALS = BBB.SCAN_MAX_QUERY_REFUSALS or 40
-- Times the automatic start tries again when the query gate was shut as the house opened.
BBB.SCAN_MAX_START_RETRIES = BBB.SCAN_MAX_START_RETRIES or 40
-- Seconds the crawl waits at a shut query gate, counted without a break. Another addon's download
-- can hold the gate for minutes. 0 ends the scan at once.
BBB.SCAN_GATE_PATIENCE_SECONDS = BBB.SCAN_GATE_PATIENCE_SECONDS or 600
-- Unresolved rows one page may ask the client to load; each costs an Item object and a closure. 0
-- turns that off.
BBB.SCAN_COLD_ROWS_PER_PAGE = BBB.SCAN_COLD_ROWS_PER_PAGE or 50
-- A turn ends at this many rows or milliseconds, whichever comes first, so that a scan never
-- freezes a frame.
BBB.SCAN_ROWS_PER_TICK = BBB.SCAN_ROWS_PER_TICK or 500
BBB.SCAN_WORK_BUDGET_MS = BBB.SCAN_WORK_BUDGET_MS or 2
-- Seconds between page queries: our own courtesy on top of the client's gate.
BBB.SCAN_PAGE_INTERVAL = BBB.SCAN_PAGE_INTERVAL or 1.0
-- Ask for pages in unit price order. It keeps the page order stable, and an unfinished scan then
-- has each item's cheapest listings. It also changes the order a browsing player sees.
if BBB.SCAN_PIN_SORT == nil then BBB.SCAN_PIN_SORT = true end
-- Listings one visit may read before `SCAN_PAGE_INTERVAL` applies, because many visits last only
-- seconds. The website does not count a scan of fewer than 500, so keep this above that.
BBB.SCAN_SPRINT_ROWS = BBB.SCAN_SPRINT_ROWS or 600
-- Seconds after which that first burst ends even if it read nothing.
BBB.SCAN_SPRINT_MAX_SECONDS = BBB.SCAN_SPRINT_MAX_SECONDS or 20
-- A market that would take longer than this many seconds at the player's pace is read without the
-- pace's extra delay between pages. 0 turns that off.
BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS = BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS or 600
-- Seconds the crawl waits for a whole-market download it asked for.
BBB.SCAN_GETALL_WAIT = BBB.SCAN_GETALL_WAIT or 180
-- Seconds the crawl steps aside after a query by the player; each further one restarts the wait, up
-- to `SCAN_MAX_YIELD_DEFERRAL`.
BBB.SCAN_USER_YIELD = BBB.SCAN_USER_YIELD or 10
-- Times one visit's crawl steps aside for the player before it stores what it has and ends.
BBB.SCAN_MAX_USER_YIELDS = BBB.SCAN_MAX_USER_YIELDS or 3
-- Seconds one step aside can last in all, or a stream of queries could hold the crawl for the whole
-- visit.
BBB.SCAN_MAX_YIELD_DEFERRAL = BBB.SCAN_MAX_YIELD_DEFERRAL or 30
-- Seconds the crawl steps aside for another addon's query. It never extends a wait and does not
-- count toward `SCAN_MAX_USER_YIELDS`. Slightly over `SCAN_PAGE_INTERVAL`, so that two scanners
-- take turns.
BBB.SCAN_ADDON_YIELD = BBB.SCAN_ADDON_YIELD or 1.5
-- Seconds a query may stay unanswered before the scan ends. Every other recovery starts from a list
-- update, which then never comes.
BBB.SCAN_RESPONSE_TIMEOUT = BBB.SCAN_RESPONSE_TIMEOUT or 30
-- Times a crawl may start again from page 0; only one that has read nothing does.
BBB.SCAN_MAX_RESTARTS = BBB.SCAN_MAX_RESTARTS or 10
-- Times to look again at a list that seems unchanged since before our query; then it is taken as
-- the answer. Two pages of identical listings do look the same. Taking one sets `crawl.frameTaken`,
-- and the scan can no longer count as complete.
BBB.SCAN_FRAME_RECHECKS = BBB.SCAN_FRAME_RECHECKS or 3
-- ── Frame-aware pacing ──────────────────────────────────────────────────────────
--
-- The scan slows down below `MIN_FPS` and speeds up again only above `GOOD_FPS`; the gap keeps it
-- from swinging. `MIN_SCALE` is above zero so that a slowed scan still ends.
BBB.SCAN_PACE_MIN_FPS = BBB.SCAN_PACE_MIN_FPS or 30
BBB.SCAN_PACE_GOOD_FPS = BBB.SCAN_PACE_GOOD_FPS or 50
-- It also slows down below this share of the frame rate from before the scan, because a client
-- capped by vsync may never fall below `MIN_FPS`.
BBB.SCAN_PACE_DROP_RATIO = BBB.SCAN_PACE_DROP_RATIO or 0.8
BBB.SCAN_PACE_MIN_SCALE = BBB.SCAN_PACE_MIN_SCALE or 0.2
-- The longest delay between turns, in seconds.
BBB.SCAN_PACE_MAX_DELAY = BBB.SCAN_PACE_MAX_DELAY or 0.25
-- The most the wait between pages may grow, as a multiple of `SCAN_PAGE_INTERVAL`; the player's
-- pace and the slowdown multiply.
BBB.SCAN_PACE_MAX_PAGE_STRETCH = BBB.SCAN_PACE_MAX_PAGE_STRETCH or 4
-- ── Resume checkpoint ───────────────────────────────────────────────────────────
--
-- Seconds a stopped crawl can be picked up again, how many times, and the most seconds between its
-- first and last page. The last one exists because the whole export carries a single time.
BBB.SCAN_RESUME_MAX_AGE = BBB.SCAN_RESUME_MAX_AGE or 900
BBB.SCAN_MAX_RESUMES = BBB.SCAN_MAX_RESUMES or 5
BBB.SCAN_RESUME_MAX_SPAN = BBB.SCAN_RESUME_MAX_SPAN or 1800

-- Every timer remembers this number and does nothing once it has moved.
local scanGeneration = 0
-- A scan the player asked for reports progress and refusals; an automatic one reports only what it
-- stored. It outlives the scan, because some endings report afterwards.
local scanIsManual = false
-- The running scan. `endSweep` replaces the whole table, so no field reaches the next scan.
-- `startedAt` (server time) is when the first page kept was read; `shownStartedAt` only feeds the
-- display. `bidBatch` and `bidTotal` are the list's counts when the download was asked for.
-- `crawl.packer` is false for a crawl resumed without one. Any of `crawl.frameTaken`, `forced`,
-- `stitched` and `totalMoved` stops the scan from counting as complete.
local function idleSweep()
    return {
        running = false, scanType = "getAll", readinessEvents = 0, refusedFrames = 0,
        readinessRecheckScheduled = false,
    }
end
local sweep = idleSweep()
-- True only during our own `QueryAuctionItems` call, so that the hook can tell it from others.
local selfQueryInFlight = false
local scannerHookInstalled = false
-- What one visit to the auction house carries across its scans. `ahOpen` is nil before the first
-- visit. `houseKind` is "neutral", "faction", or nil when it cannot be told. `shutElsewhere` and
-- `shutNeutral` say whether the house that shut last was not the faction's own, and was a goblin
-- one. `/bbb scan` does not reset `downloadIssued`, since our download can still arrive.
-- `foreignDownload` (another addon asked for the whole market) keeps the automatic crawl off, and
-- only the close resets it, because that addon may ask before our own open handler runs.
local visitState = {
    ahOpen = nil, houseKind = nil, yields = 0, yieldEpisodeStart = nil,
    downloadSpent = false, rowsRead = 0, sprintDone = false, sprintStartedAt = nil,
    sprintParkedAt = nil, autoStartPending = false, autoStartYieldUntil = 0,
    autoStartTurnOwed = false, downloadIssued = false, foreignDownload = false,
    scanPaused = false,
}
-- Whether the player was already told that the query gate is shut; reset once it opens.
local throttleNoticeGiven = false
-- Counts up only; `listingContended` compares two readings.
local listUpdatesSeen = 0
-- Unnamed, because `CreateFrame` would make a named frame a global.
local listUpdateFrame = nil
local sprintReadyFrame = nil

local function disarmSprintReadyEdge()
    if sprintReadyFrame and sprintReadyFrame.SetScript then
        sprintReadyFrame:SetScript("OnUpdate", nil)
    end
end
-- Which of our pages the shared list shows, or nil when unknown; the legacy API does not say which
-- query it answers. It outlives the crawl, since the next visit can still find the last page there.
local framePage = nil
-- True while our own timer calls `OnAuctionListUpdate`, which must not trust that as much as the
-- client's event.
local inReadinessRecheck = false
-- Set when the client says that this realm no longer runs the legacy house; never cleared in a
-- session.
local auctionScriptDeprecated = false
-- The slowdown factor, from `SCAN_PACE_MIN_SCALE` to 1. Sampled about once a second during the
-- opening burst.
local lastPaceSampleAt = nil
local paceScale = 1
-- The frame rate before this scan began, or nil.
local paceBaseline = nil
-- A stopped crawl waiting for the next visit. Never saved: its rows are already exported, and a
-- second copy would push the file toward its size limit.
local resumePoint = nil

-- What was stored when a landed download replaced the crawl. An ending of that download that stores
-- nothing itself reports from this.
local retiredCrawl = nil

-- ── The last visit's record, for diagnosis ──────────────────────────────────
--
-- Kept at `db.global.scanner.lastVisit` and written as the visit goes on, so that a `/reload` in
-- the middle keeps it.
local visitRecord = nil

local function visitLog()
    return visitRecord
end

-- Begun before any scan starts, so a visit without a query leaves a record too.
local function beginVisitRecord()
    visitRecord = nil
    local scanner = BBB.GlobalTable and BBB:GlobalTable("scanner")
    if type(scanner) ~= "table" then return end
    local record = {
        visitStartedAt = BBB:ServerNow(),
        ahClosedAt = nil,
        key = nil,
        listingsTotal = nil,
        sprintPages = nil,
        sprintRows = nil,
        sprintDoneAt = nil,
        getAllIssuedAt = nil,
        getAllFirstEventAt = nil,
        getAllLandedAt = nil,
        getAllEndedAt = nil,
        getAllBatch = nil,
        getAllTotal = nil,
        getAllOutcome = nil,
        -- A whole-market answer that came after the wait had ended; compare with `getAllIssuedAt`
        -- to judge `SCAN_GETALL_WAIT`.
        getAllLateAt = nil,
        getAllLateBatch = nil,
        pagesSeen = 0,
        rowsBanked = 0,
        -- What a resumed crawl already held, to subtract from the counters above.
        resumedPagesSeen = 0,
        resumedRows = 0,
        stopReason = nil,
        parkedAtRetirement = nil,
        retirementStored = nil,
        retirementRefusedWhy = nil,
        addonVersion = BBB.version,
    }
    -- The realm and region calls can raise.
    local ok, key = pcall(function()
        local region = BBB:GetUploadRegionKey()
        if not region then return nil end
        -- `GetRealmKey` answers a placeholder for an unknown realm, and that must never become a
        -- key.
        if type(BBB.KnownRealmKey) == "function" then
            local known = BBB:KnownRealmKey()
            return known and (region .. "/" .. known) or nil
        end
        return region .. "/" .. BBB:GetRealmKey()
    end)
    record.key = ok and key or nil
    scanner.lastVisit = record
    visitRecord = record
end

local function noteVisit(field, value)
    local record = visitLog()
    if record then record[field] = value end
end

-- ── The last twenty visits ──────────────────────────────────────────────────
--
-- Oldest first, for what one record cannot show, such as how long visits last. The desktop app does
-- not read them.
local recordVisitSample
do
    local SCAN_VISIT_SAMPLES = 20

    recordVisitSample = function()
        local record = visitLog()
        if not record then return end
        local scanner = BBB.GlobalTable and BBB:GlobalTable("scanner")
        if type(scanner) ~= "table" then return end
        local startedAt = tonumber(record.visitStartedAt)
        local closedAt = tonumber(record.ahClosedAt)
        if not startedAt or not closedAt then return end
        local seconds = closedAt - startedAt
        if seconds ~= seconds or seconds < 0 or seconds == math.huge then return end
        local ring = scanner.visits
        if type(ring) ~= "table" then
            ring = {}
            scanner.visits = ring
        end
        ring[#ring + 1] = {
            seconds = seconds,
            pages = math.max(0, (tonumber(record.pagesSeen) or 0)
                - (tonumber(record.resumedPagesSeen) or 0)),
            rows = math.max(0, (tonumber(record.rowsBanked) or 0)
                - (tonumber(record.resumedRows) or 0)),
        }
        -- All at once, because an edited file can hold a list of any length.
        if #ring > SCAN_VISIT_SAMPLES then
            local trimmed = {}
            for i = #ring - SCAN_VISIT_SAMPLES + 1, #ring do
                trimmed[#trimmed + 1] = ring[i]
            end
            scanner.visits = trimmed
        end
    end
end

-- The verdict of a scan that ended with nothing, so that the panel does not look as if none had
-- run.
local function recordEmptyOutcome(stopReason)
    noteVisit("stopReason", stopReason)
    setLastOutcome({
        complete = false, resumable = false, parked = false,
        stored = false, reason = nil, rows = 0, banked = 0, seen = 0, pages = 0,
        manual = scanIsManual and true or false,
    })
end

-- Stores what a scan held when an error ended it.
local salvageFailedSweep

local floor = math.floor

-- Counted as rows are stored, so that no report has to walk them all.
local function noteUniqueItem(holder, itemId)
    local seen = holder.uniqueIds
    if not seen then
        seen = {}
        holder.uniqueIds = seen
    end
    if not seen[itemId] then
        seen[itemId] = true
        holder.uniqueCount = (holder.uniqueCount or 0) + 1
    end
end

-- ── Contained client reads ──────────────────────────────────────────────────
--
-- Another addon's hook on a client function can raise, so these go through `BBB.ClientCall` and
-- `ClientCallAll`.

local readableClock
do
    -- NaN is refused because a wait measured with it would never end.
    local function finiteNumber(v)
        v = tonumber(v)
        if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
            return nil
        end
        return v
    end

    -- Looked up at each call, since an addon can replace `GetTime` in the middle of a session.
    readableClock = function()
        return finiteNumber(BBB.ClientCall(_G.GetTime))
            or finiteNumber(BBB.ClientCall(_G.time))
    end
end

-- Always a finite number. A visit does not start without a `readableClock()`.
local function nowSeconds()
    return readableClock() or 0
end

-- Nil means that the client gave no count, which is not zero.
local function auctionItemCounts(which)
    local ok, batch, total = BBB.ClientCallAll(_G.GetNumAuctionItems, which or "list")
    if not ok then return nil, nil end
    return batch, total
end

-- Whether a query and a whole-market query may be sent now. Nil when the call raised: a shut gate
-- opens again by itself, a raising one needs a `/reload`.
local function auctionQueryGate()
    local ok, canQuery, canGetAll = BBB.ClientCallAll(_G.CanSendAuctionQuery)
    if not ok then return nil end
    return canQuery and true or false, canGetAll and true or false
end

-- `sweep.startedAt` must come from `BBB:ServerNow()`, never the frame clock, because the desktop
-- app compares it with the time of the player's consent.

local function scanMaxEvents()
    return BBB.StoredBound(BBB.SCAN_MAX_EVENTS, 40)
end

-- An unreadable setting falls back to its default through `StoredBound`, because 0 would reverse
-- what most of these mean; a 0 someone set still counts. Counts that get used up go through
-- `StoredBudget`, where unreadable is 0.

-- Read at each call, since Blizzard's auction UI loads after this file.
local function pageRowLimit()
    return tonumber(_G.NUM_AUCTION_ITEMS_PER_PAGE) or 50
end

-- Pacing may lengthen this and nothing may shorten it, except the burst at the start of a visit.
local function intervalSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_PAGE_INTERVAL, 1.0))
end

local function gatePatienceSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_GATE_PATIENCE_SECONDS, 600))
end

-- Sets the order for the next query. `SortAuctionApplySort` is left out because it would re-sort
-- the list the player may be reading.
local function pinListSort()
    if not BBB.SCAN_PIN_SORT then return end
    BBB.ClientCall(_G.SortAuctionSetSort, "list", "unitprice", false)
end

-- 0 means no burst.
local function sprintRows()
    return math.max(0, BBB.StoredBound(BBB.SCAN_SPRINT_ROWS, 600))
end

local function sprintMaxSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_SPRINT_MAX_SECONDS, 20))
end

-- Whether the visit is still in its opening burst. `isSprinting` only reads, for the panel;
-- `sprintTick` also starts the clock and ends the burst, so call it only where the crawl is paced.
local function isSprinting(crawl)
    if not crawl or visitState.sprintDone then return false end
    if visitState.rowsRead >= sprintRows() then return false end
    local now = nowSeconds()
    return (now - (visitState.sprintStartedAt or now)) < sprintMaxSeconds()
end

local function sprintTick(crawl)
    if not crawl or visitState.sprintDone then return false end
    if visitState.rowsRead >= sprintRows() then return false end
    local now = nowSeconds()
    local startedAt = visitState.sprintStartedAt or now
    visitState.sprintStartedAt = startedAt
    if (now - startedAt) >= sprintMaxSeconds() then
        visitState.sprintDone = true
        return false
    end
    return true
end

-- ── The burst's clock stops while the crawl steps aside ─────────────────────
--
-- Waiting at a shut query gate still counts, because a burst that cannot query would otherwise
-- never end.
local function noteSprintPark(now)
    if visitState.sprintParkedAt or visitState.sprintDone or not visitState.sprintStartedAt then
        return
    end
    visitState.sprintParkedAt = now
end

local function resumeSprintAfterPark(now)
    if not visitState.sprintParkedAt then return end
    local parked = now - visitState.sprintParkedAt
    visitState.sprintParkedAt = nil
    -- A clock that ran backwards must not make the burst longer.
    if parked > 0 and visitState.sprintStartedAt then
        visitState.sprintStartedAt = visitState.sprintStartedAt + parked
    end
end

-- ── The wait at a shut gate stops counting too ──────────────────────────────
--
-- A step aside is no refusal: somebody's query did go out.
local function noteGatePark(crawl, now)
    if not crawl or crawl.gateParkedAt or not crawl.gateRefusedSince then return end
    crawl.gateParkedAt = now
end

local function resumeGateAfterPark(crawl, now)
    if not crawl or not crawl.gateParkedAt then return end
    local parked = now - crawl.gateParkedAt
    crawl.gateParkedAt = nil
    if parked > 0 and crawl.gateRefusedSince then
        crawl.gateRefusedSince = crawl.gateRefusedSince + parked
    end
end

local function getAllWaitSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_GETALL_WAIT, 180))
end

local function yieldSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_USER_YIELD, 10))
end

local function maxUserYields()
    return math.max(0, BBB.StoredBudget(BBB.SCAN_MAX_USER_YIELDS))
end

local function resumeMaxSpan()
    return BBB.StoredBound(BBB.SCAN_RESUME_MAX_SPAN, 1800)
end

local foreignParkDeadline
do
    local function maxYieldDeferral()
        return math.max(0, BBB.StoredBound(BBB.SCAN_MAX_YIELD_DEFERRAL, 30))
    end

    -- The crawl's wait and the timer that wakes it must use the same deadline.
    local function parkDeadline(now)
        return math.min(now + yieldSeconds(),
            (visitState.yieldEpisodeStart or now) + maxYieldDeferral())
    end

    local function addonYieldSeconds()
        return math.max(0, BBB.StoredBound(BBB.SCAN_ADDON_YIELD, 1.5))
    end

    -- For another addon a running wait is never extended, or the faster of two scanners would
    -- starve the slower.
    foreignParkDeadline = function(now, byAddon, currentDeadline)
        if not byAddon then return parkDeadline(now) end
        if currentDeadline and currentDeadline > now then return currentDeadline end
        return now + addonYieldSeconds()
    end
end

-- "addon" only when another addon's folder is in the call chain and Blizzard's UI is not; nil means
-- the player. Never tells addons apart by name. The pattern excludes newlines, or one match could
-- swallow the frames after it.
local foreignQueryOrigin
do
    local FOREIGN_ADDON_FOLDER = "[Ii]nterface[\\/]+[Aa]dd[Oo]ns[\\/]+([^\\/\n]+)"
    local FOREIGN_BLIZZARD_UI = "[Ii]nterface[\\/]+[Ff]rame[Xx][Mm][Ll]"
    local OUR_ADDON_FOLDER = "bootybaybroker"

    foreignQueryOrigin = function(stack)
        if type(stack) ~= "string" or stack == "" then return nil end
        local sawForeignAddon = false
        local sawBlizzardUI = stack:find(FOREIGN_BLIZZARD_UI) ~= nil
        for folder in stack:gmatch(FOREIGN_ADDON_FOLDER) do
            local lowered = folder:lower()
            -- We are in every chain, through our own hook.
            if lowered ~= OUR_ADDON_FOLDER then
                if lowered:sub(1, 9) == "blizzard_" then
                    sawBlizzardUI = true
                else
                    sawForeignAddon = true
                end
            end
        end
        if sawForeignAddon and not sawBlizzardUI then return "addon" end
        return nil
    end
end

-- Whether the query has a filter a person could set; a scan has none. When unclear it counts as the
-- player's.
local function queryIsFiltered(name, minLevel, maxLevel, isUsable, qualityIndex, filterData)
    if type(name) == "string" and name ~= "" then return true end
    if (tonumber(minLevel) or 0) > 0 then return true end
    if (tonumber(maxLevel) or 0) > 0 then return true end
    if isUsable then return true end
    if (tonumber(qualityIndex) or 0) > 0 then return true end
    -- An empty table is no category, but any other unknown value counts as a filter.
    if type(filterData) == "table" then
        if next(filterData) ~= nil then return true end
    elseif filterData ~= nil then
        return true
    end
    return false
end

-- In a pcall, because this runs inside another addon's call.
local function foreignQueryStack()
    local trace = _G.debugstack
    if type(trace) ~= "function" then return nil end
    -- Skips this function; twelve levels reach past the hook into the caller.
    local ok, stack = pcall(trace, 2, 12, 0)
    if ok then return stack end
    return nil
end

-- For diagnosis; never uploaded or shown.
local scanYieldStats = { player = 0, addon = 0 }

function BBB:GetScanYieldStats()
    return { player = scanYieldStats.player, addon = scanYieldStats.addon }
end

local function responseTimeoutSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_RESPONSE_TIMEOUT, 30))
end

-- Ends the running scan and answers it, for a finisher that still needs its start time and type.
local function endSweep(stopReason)
    local ended = sweep
    sweep = idleSweep()
    visitState.sprintParkedAt = nil
    disarmSprintReadyEdge()
    if stopReason then noteVisit("stopReason", stopReason) end
    return ended
end

local function abandonScan()
    -- Every timer already set now does nothing.
    scanGeneration = scanGeneration + 1
    endSweep()
    visitState.autoStartPending = false
    visitState.autoStartYieldUntil = 0
    visitState.autoStartTurnOwed = false
    visitState.yieldEpisodeStart = nil
    retiredCrawl = nil
    -- `resumePoint` stays: a close saves it just before this runs.
    notifyScanState()
end

-- `BBB:ProfileTable("scanner")` is nil when the saved section is corrupt; treat that as unreadable,
-- never as "on".

-- ── Pacing: the player's choice, and the slowdown on top ────────────────────
--
-- `workScale` is the share of a turn's budget, `tickDelay` the seconds between turns, `pageScale`
-- the stretch between pages. A page of 50 rows fits in one turn at every pace, so on the crawl only
-- the delays make a difference.
local PACE_TIERS = {
    background = { workScale = 0.2, tickDelay = 0.05,  pageScale = 2.0 },
    balanced   = { workScale = 0.5, tickDelay = 0.016, pageScale = 1.5 },
    fast       = { workScale = 1.0, tickDelay = 0,     pageScale = 1.0 },
}
local PACE_ORDER = { "background", "balanced", "fast" }
-- Each key stands beside its fallback, because the locale tests read them from this text.
local function paceMeaning(name)
    if name == "background" then
        return BBB.LocaleLabel("CMD_PACE_MEANING_BACKGROUND",
            "least frame time, slowest to finish")
    elseif name == "balanced" then
        return BBB.LocaleLabel("CMD_PACE_MEANING_BALANCED", "half of fast's frame time")
    elseif name == "fast" then
        return BBB.LocaleLabel("CMD_PACE_MEANING_FAST",
            "most frame time, quickest to finish")
    end
    return nil
end

local paceTier
do
    -- Not `fast`: when the choice cannot be read, the player's frame rate comes first.
    local DEFAULT_PACE = "balanced"

    paceTier = function()
        local sc = BBB:ProfileTable("scanner")
        local name = sc and sc.pace
        if type(name) == "string" and PACE_TIERS[name] then
            return PACE_TIERS[name], name
        end
        return PACE_TIERS[DEFAULT_PACE], DEFAULT_PACE
    end
end

-- It is a divisor, so zero would mean an endless delay with the scan still running.
local function paceMinScale()
    local v = tonumber(BBB.SCAN_PACE_MIN_SCALE)
    if not v or v ~= v or v <= 0 then return 0.2 end
    if v > 1 then return 1 end
    return v
end

local function readFramerate()
    local f = _G.GetFramerate
    if type(f) ~= "function" then return nil end
    local ok, fps = pcall(f)
    if not ok or type(fps) ~= "number" then return nil end
    if fps ~= fps or fps <= 0 or fps == math.huge then return nil end
    return fps
end

local samplePace
do
    -- 0 turns the comparison with the earlier frame rate off.
    local function paceDropRatio()
        local v = tonumber(BBB.SCAN_PACE_DROP_RATIO)
        if not v or v ~= v or v <= 0 then return 0 end
        if v > 1 then return 1 end
        return v
    end

    -- Halves the speed when frames drop and adds a tenth when they recover.
    samplePace = function()
        local fps = readFramerate()
        if not fps then return end
        local floorScale = paceMinScale()
        local dropped = paceBaseline and fps < paceBaseline * paceDropRatio()
        if dropped or fps < (BBB.StoredBound(BBB.SCAN_PACE_MIN_FPS, 30)) then
            paceScale = math.max(floorScale, paceScale * 0.5)
        elseif fps > (BBB.StoredBound(BBB.SCAN_PACE_GOOD_FPS, math.huge)) then
            paceScale = math.min(1, paceScale + 0.1)
        end
    end
end

-- At least one row, or a turn would never finish.
local function paceWorkBudget()
    local tier = paceTier()
    local scale = tier.workScale * paceScale
    local rows = math.max(1,
        floor(BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500) * scale))
    -- Not 0 when unreadable, because 0 means no time limit on the turn.
    local ms = math.max(0, (BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)) * scale)
    return rows, ms
end

local function paceTickDelay()
    local base = math.max(0, tonumber(paceTier().tickDelay) or 0)
    if base <= 0 then return 0 end
    local maxDelay = math.max(0, BBB.StoredBound(BBB.SCAN_PACE_MAX_DELAY, 0.25))
    return math.min(maxDelay, base / math.max(paceScale, paceMinScale()))
end

local crawlPageInterval
do
    -- Without a known total the pace stands.
    local function listingOutrunsTheTier(crawl, perPage)
        local total = tonumber(crawl and crawl.listingsTotal)
        if not total or total <= 0 then return false end
        if not perPage or perPage <= 0 then return false end
        local budget = math.max(0, BBB.StoredBound(BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS, 600))
        if budget <= 0 then return false end
        local pages = math.ceil(total / pageRowLimit())
        return (pages * perPage) > budget
    end

    -- The wait between pages at the player's pace. Recovery uses `intervalSeconds()` instead.
    local function pageIntervalSeconds(crawl)
        local base = intervalSeconds()
        if base <= 0 then return 0 end -- a test (or a knob) that asked for no spacing
        local tierStretch = math.max(1, tonumber(paceTier().pageScale) or 1)
        -- Only the player's own stretch is given up, never the slowdown for dropped frames.
        if listingOutrunsTheTier(crawl, base * tierStretch) then tierStretch = 1 end
        local stretch = tierStretch / math.max(paceScale, paceMinScale())
        local cap = math.max(1, BBB.StoredBound(BBB.SCAN_PACE_MAX_PAGE_STRETCH, 4))
        if stretch > cap then stretch = cap end
        if stretch < 1 then stretch = 1 end
        return base * stretch
    end

    -- The query gate, the timers and the display must all use this one.
    crawlPageInterval = function(crawl)
        -- Not `sprintTick`: the panel calls this and must not end the burst by looking.
        if isSprinting(crawl) then return 0 end
        return pageIntervalSeconds(crawl)
    end
end

function BBB:GetScanPace()
    local _, name = paceTier()
    return name
end

function BBB:GetScanPaceNames()
    local names = {}
    for i = 1, #PACE_ORDER do names[i] = PACE_ORDER[i] end
    return names
end

function BBB:GetScanPaceOptions()
    local options = {}
    for i = 1, #PACE_ORDER do
        local name = PACE_ORDER[i]
        options[i] = { name, paceMeaning(name) }
    end
    return options
end

-- False when the setting cannot be saved, so that no change is confirmed.
function BBB:SetScanPace(name)
    if type(name) ~= "string" or not PACE_TIERS[name] then return false end
    local sc = BBB:ProfileTable("scanner")
    if not sc then return false end
    sc.pace = name
    paceScale = 1
    return true
end

-- ── Resume checkpoint ───────────────────────────────────────────────────────
--
-- The market this client may export under now, or nil. A checkpoint continues only its own market.
local function resumeIdentity()
    local region = BBB:GetUploadRegionKey()
    if not region then return nil end
    if not BBB:GetUploadRealmName() then return nil end
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    return region .. "/" .. BBB:GetRealmKey()
end

function BBB:ClearScanResume()
    resumePoint = nil
end

-- The market has since been read to the end, so its checkpoint is out of date.
local function clearResumeForCompletedKey()
    if not resumePoint then return end
    local key = resumeIdentity()
    if key and resumePoint.key == key then resumePoint = nil end
end

-- A checkpoint must not cross a change of consent or of the desktop app's link; nil means that
-- nothing may be kept.
local function resumeEpoch()
    local generation = BBB:CollectionGeneration()
    if generation then return generation end
    if BBB.IsStandalone and BBB:IsStandalone() then return "standalone" end
    return nil
end

-- Keeps the crawl for the next visit; call it only after its rows are stored. Answers whether it
-- did, and only then may anything promise the player that the scan will go on.
local function saveResumePoint(crawl, startedAt)
    if not crawl then return false end
    local rows = crawl.rows
    if type(rows) ~= "table" then return false end
    local pagesSeen = crawl.pagesSeen or 0
    if #rows == 0 and pagesSeen == 0 then return false end -- nothing to carry on from
    if #rows >= scanMaxRows() then return false end
    local now = BBB:ServerNow()
    if not now then return false end
    local key = resumeIdentity()
    if not key then return false end
    local generation = resumeEpoch()
    if not generation then return false end
    resumePoint = {
        key = key,
        -- A goblin house reads under the same key, so the key alone is not enough.
        houseKind = crawl.houseKind,
        gameVersion = BBB:GetGameVersion(),
        collectionGeneration = generation,
        page = crawl.page,
        -- If the client still shows this page at the next visit, it must not be taken again.
        bankedPage = crawl.bankedPage,
        seen = crawl.seen or 0,
        -- Handed over, not copied: the envelope holds its own copy, and nothing else uses these
        -- rows.
        rows = rows,
        packer = crawl.packer,
        uniqueIds = crawl.uniqueIds,
        uniqueCount = crawl.uniqueCount or 0,
        priceMap = crawl.priceMap,
        pagesSeen = pagesSeen,
        listingsTotal = crawl.listingsTotal,
        totalMoved = crawl.totalMoved and true or false,
        pageBatchSeen = crawl.pageBatchSeen,
        -- Without these a resumed scan with a known gap could replace a larger export.
        frameTaken = crawl.frameTaken and true or false,
        forced = crawl.forced and true or false,
        pageDigests = crawl.pageDigests,
        restarts = crawl.restarts or 0,
        -- The start of the whole crawl, which the desktop app compares with the player's consent.
        scanStartedAt = startedAt,
        savedAt = now,
        resumes = crawl.resumes or 0,
    }
    return true
end

-- Continues from the checkpoint if it is still the same market, client and consent and recent
-- enough; otherwise drops it.
local function restoreResumePoint(crawl)
    local point = resumePoint
    if type(point) ~= "table" then return false end
    resumePoint = nil -- taken or dropped; either way it is not offered twice
    local key = resumeIdentity()
    if not key or point.key ~= key then return false end
    -- A house that could not be told must never continue a known one, nor the other way round.
    if point.houseKind ~= crawl.houseKind then return false end
    if point.gameVersion ~= BBB:GetGameVersion() then return false end
    local generation = resumeEpoch()
    if not generation or point.collectionGeneration ~= generation then return false end
    local now = BBB:ServerNow()
    local savedAt = tonumber(point.savedAt)
    if not now or not savedAt then return false end
    local age = now - savedAt
    -- A negative age comes from a changed clock.
    if age < 0 or age > BBB.StoredBound(BBB.SCAN_RESUME_MAX_AGE, 900) then
        return false
    end
    if (tonumber(point.resumes) or 0) >= (BBB.StoredBudget(BBB.SCAN_MAX_RESUMES)) then
        return false
    end
    -- `savedAt` is new at every stop, so the age alone would let a chain of resumes grow without
    -- end.
    local startedAt = tonumber(point.scanStartedAt)
    if not startedAt then return false end
    local span = now - startedAt
    if span < 0 or span > resumeMaxSpan() then return false end
    local rows = point.rows
    if type(rows) ~= "table" then return false end
    local pagesSeen = tonumber(point.pagesSeen) or 0
    if #rows == 0 and pagesSeen == 0 then return false end
    if #rows >= scanMaxRows() then return false end
    local page = tonumber(point.page)
    if not page or page < 0 then return false end

    crawl.page = page
    crawl.bankedPage = tonumber(point.bankedPage)
    crawl.seen = tonumber(point.seen) or 0
    crawl.rows = rows
    crawl.packer = point.packer
    crawl.uniqueIds = point.uniqueIds
    crawl.uniqueCount = tonumber(point.uniqueCount) or 0
    crawl.priceMap = point.priceMap
    crawl.pagesSeen = pagesSeen
    crawl.listingsTotal = point.listingsTotal
    crawl.totalMoved = point.totalMoved and true or false
    crawl.pageBatchSeen = tonumber(point.pageBatchSeen)
    crawl.frameTaken = point.frameTaken and true or false
    crawl.forced = point.forced and true or false
    crawl.pageDigests = type(point.pageDigests) == "table" and point.pageDigests or nil
    crawl.restarts = tonumber(point.restarts) or 0
    crawl.resumes = (tonumber(point.resumes) or 0) + 1
    crawl.resumed = true
    -- What the crawl held before this visit, to tell whether this visit read anything.
    crawl.resumedPagesSeen = pagesSeen
    crawl.resumedRows = #rows
    crawl.resumedSeen = crawl.seen
    -- The market can change between two visits, so a resumed scan is never complete.
    crawl.stitched = true
    sweep.startedAt = startedAt
    return true
end

-- Cancels a waiting recheck: its timer must not free a guard that a newer one holds.
local function releasePageRecheck(crawl)
    if not crawl then return end
    crawl.recheckSeq = (crawl.recheckSeq or 0) + 1
    crawl.recheckScheduled = false
end

-- Listings carry no id, so a changed total is the only sign that the pages shifted during the scan.
-- A nil total is unreadable and leaves the last one.
local function recordListingTotal(crawl, total)
    total = tonumber(total)
    if not total then return end
    if crawl.listingsTotal and total ~= crawl.listingsTotal then
        crawl.totalMoved = true
    end
    crawl.listingsTotal = total
    if crawl.listingsTotal then noteVisit("listingsTotal", crawl.listingsTotal) end
end

-- A total of 0 counts only if nothing was read; `seen >= 0` would always be true.
local function reachedListingEnd(crawl)
    local total = crawl.listingsTotal
    if not total then return false end
    if total == 0 then return #crawl.rows == 0 end
    return crawl.seen >= total
end

-- Whether the scan reached the end, which decides if it may replace a larger export. Shifted pages
-- still cover the market, but a page taken in doubt or forced through can hide a gap.
local function walkedWholeListing(crawl)
    if crawl.frameTaken then return false end
    if crawl.forced then return false end
    return reachedListingEnd(crawl)
end

-- Whether a page taken in doubt is the only flaw. The export it may not replace is then protected
-- for a shorter time.
local function takenFrameAlone(crawl)
    if not crawl.frameTaken then return false end
    if crawl.forced then return false end
    return reachedListingEnd(crawl)
end

-- Whether the export may be called complete: the end was reached in one go and the total never
-- changed.
local function sweptWholeListing(crawl)
    if crawl.stitched then return false end
    if not walkedWholeListing(crawl) then return false end
    if crawl.listingsTotal == 0 then return true end
    return not crawl.totalMoved
end

local frameFingerprint
do
    -- Only cells that never change: a new bid or time left must not make the old page look new.
    local function rowIdentity(i)
        local _, _, count, _, _, _, _, minBid, _, buyout, _, _, _, _, _, _, itemId =
            GetAuctionItemInfo("list", i)
        return table.concat({ tostring(itemId), tostring(count), tostring(minBid),
            tostring(buyout) }, "|")
    end

    -- Counts plus the first and last row, or nil when the list is empty. Two pages of identical
    -- listings look the same.
    frameFingerprint = function()
        local batch, total = auctionItemCounts("list")
        batch = tonumber(batch) or 0
        if batch <= 0 then return nil end
        return table.concat({ tostring(batch), tostring(total),
            rowIdentity(1), rowIdentity(batch) }, "#")
    end
end

-- Whether this page repeats one already stored: it was the answer to a query the hook missed, or
-- the listing moved by a whole page. Either way its rows are already in the export. Two full pages
-- of identical listings are mistaken for a repeat too.
local pageRepeatsABankedPage
do
    -- A prime below 2^26, so that squares stay exact in Lua's doubles.
    local DIGEST_MOD = 67108859

    -- Not linear, or the sums would show only each column's total.
    local function mix(h, v)
        h = (h + (tonumber(v) or 0)) % DIGEST_MOD
        return (h * h + 40503) % DIGEST_MOD
    end

    local function pageDigest(work)
        local a, b = 0, 0
        for i = 1, #work.rows do
            local row = work.rows[i]
            -- Item id, quantity, unit buyout and minimum bid.
            local h = mix(mix(mix(mix(17, row[1]), row[2]), row[3]), row[4])
            a = (a + h) % DIGEST_MOD
            b = (b + mix(h, 31)) % DIGEST_MOD
        end
        return table.concat({ tostring(work.pageRowCount or 0), tostring(#work.rows),
            tostring(a), tostring(b) }, ":")
    end

    pageRepeatsABankedPage = function(crawl, work)
        if #work.rows == 0 then return false end
        local digest = pageDigest(work)
        local banked = crawl.pageDigests
        if not banked then
            banked = {}
            crawl.pageDigests = banked
        end
        if banked[digest] then return true end
        banked[digest] = true
        return false
    end
end

-- The list has not changed since our query, so this event is not our answer.
local function frameIsPreQuery(crawl)
    return crawl.preFrame ~= nil and frameFingerprint() == crawl.preFrame
end

-- Whether the list still shows the page stored last.
local function frameIsBanked(crawl)
    return crawl.bankedPage ~= nil and framePage == crawl.bankedPage
end

-- Whether this is the same list we already decided to drop for this page. `frameIsBanked` alone
-- would drop the real page as well when it arrives.
local function frameIsRetracted(crawl)
    return crawl.retractFrame ~= nil
        and crawl.retractPage == crawl.page
        and frameFingerprint() == crawl.retractFrame
end

local function frameRechecks()
    return BBB.StoredBound(BBB.SCAN_FRAME_RECHECKS, 3)
end

-- A list wider than a page is a whole-market download that arrived late; taken as a page it would
-- store the market twice. Not judged until the crawl holds a page.
local function frameIsWiderThanAPage(crawl, batch)
    if not (crawl.pageBatchSeen or (crawl.pagesSeen or 0) > 0) then return false end
    return (tonumber(batch) or 0) > math.max(crawl.pageBatchSeen or 0, pageRowLimit())
end

-- Only if this visit asked for a download, so that another addon's is not recorded as ours.
local function noteLateWholeMarketFrame(batch)
    local record = visitLog()
    if visitState.downloadSpent and record and record.getAllIssuedAt then
        noteVisit("getAllLateAt", BBB:ServerNow())
        noteVisit("getAllLateBatch", tonumber(batch) or 0)
    end
end

-- Judges the list in hand, for the client's event and for our timer alike; both read the same list
-- and must judge it the same way. "refuse-wide": a late whole-market answer. "wait": still the list
-- from before our query. "take": our page. "retracted": the page already stored, to be read and
-- dropped. "give-up": this caller has no tries left.
local function admitPageFrame(crawl, numBatch, door)
    local timer = door == "timer"
    local pageBudget = timer and BBB.StoredBound(BBB.SCAN_MAX_PAGE_RECHECKS, 40)
    if not sweep.work and frameIsWiderThanAPage(crawl, numBatch) then
        noteLateWholeMarketFrame(numBatch)
        -- A client event is refused without using up a try, and it sets no recheck: the next event
        -- or the response timeout decides. The timer is the recheck chain itself, so it counts its
        -- tries and looks again until they run out.
        if not timer then return "refuse-wide" end
        crawl.frameWaitChecks = (crawl.frameWaitChecks or 0) + 1
        return crawl.frameWaitChecks >= pageBudget and "give-up" or "refuse-wide"
    end
    if not frameIsPreQuery(crawl) then
        if timer then crawl.resolutionChecks = (crawl.resolutionChecks or 0) + 1 end
        return frameIsRetracted(crawl) and "retracted" or "take"
    end
    crawl.frameChecks = (crawl.frameChecks or 0) + 1
    if timer then crawl.frameWaitChecks = (crawl.frameWaitChecks or 0) + 1 end
    if crawl.frameChecks >= frameRechecks() then
        -- Kept on the crawl because the work table is rebuilt when a row is slow to load.
        crawl.frameTaken = true
        local repeatFrame = frameIsBanked(crawl)
        if repeatFrame then
            crawl.retractPage, crawl.retractFrame = crawl.page, crawl.preFrame
        end
        crawl.preFrame = nil
        return repeatFrame and "retracted" or "take"
    end
    if timer then
        return crawl.frameWaitChecks >= pageBudget and "give-up" or "wait"
    end
    crawl.pageEvents = (crawl.pageEvents or 0) + 1
    return crawl.pageEvents >= scanMaxEvents() and "give-up" or "wait"
end

-- Remembers how the list looks before our query, page 0 included, where the player's last search
-- may still be shown.
local function armPreFrame(crawl)
    crawl.preFrame = nil
    crawl.retractPage, crawl.retractFrame = nil, nil
    if framePage ~= crawl.page then
        crawl.frameChecks = 0
        crawl.preFrame = frameFingerprint()
    end
end

-- A client on the modern house still has the legacy functions. A legacy query there is never
-- answered and shows the player a dialog at every visit.

-- By the version slug, because WoW Forever's `WOW_PROJECT_ID` can read as Retail. In a pcall, since
-- `/bbb scan` reaches this unprotected.
local function foreverClient(orRetail)
    local f = BBB.GetGameVersion
    if type(f) ~= "function" then return false end
    local ok, version = pcall(f, BBB)
    return ok and (version == "forever" or (orRetail == true and version == "retail"))
end

local function replicateLane()
    local f = BBB.ReplicateLaneSupported
    if type(f) ~= "function" then return foreverClient() end
    local ok, supported = pcall(f, BBB)
    return ok and supported == true
end

-- When `IsUsingLegacyAuctionClient` is missing, an old Classic build has only the legacy house, but
-- Retail and WoW Forever have only the modern one, so those are ruled out first.
local function legacyAuctionClient()
    if foreverClient(true) then return false end
    if auctionScriptDeprecated then return false end
    local f = _G.IsUsingLegacyAuctionClient
    if type(f) ~= "function" then return true end
    local ok, legacy = pcall(f)
    if not ok then return true end
    return legacy and true or false
end

function BBB:IsAuctionHouseScannable()
    return legacyAuctionClient() or replicateLane()
end

-- ── A goblin house is a market of its own ───────────────────────────────────
--
-- Booty Bay, Gadgetzan and Everlook share a cross-faction house, and scanning it as the player's
-- faction would replace that faction's prices. The Classic clients tell it by the deposit rate. WoW
-- Forever has no such rate and reads the auctioneer's faction, then its id or the zone;
-- `docs/game-versions.md` has the ids.
local readAuctionHouseKind
do
    local FACTION_HOUSE_DEPOSIT_RATE = 5
    local NEUTRAL_HOUSE_DEPOSIT_RATE = 25
    local function frozen(set)
        return setmetatable({}, {
            __index = set,
            __newindex = function() error("a frozen goblin-house set", 2) end,
            __metatable = false,
        })
    end
    local GOBLIN_AUCTIONEER_NPC_IDS = frozen({
        [9858] = true, [15677] = true, [15681] = true, [8661] = true, [9857] = true,
    })
    local GOBLIN_HOUSE_MAP_IDS = frozen({ [1434] = true, [1446] = true, [1452] = true })
    local function sideOf(faction)
        if faction == "Alliance" or faction == "Horde" then return faction end
        return nil
    end
    local function auctioneerNpcId()
        local guid = BBB.PlainValue(BBB.ClientCall(_G.UnitGUID, "npc"))
        if type(guid) ~= "string" then return nil end
        return tonumber(guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
    end
    -- Reading a missing namespace raises, so the function is looked up first.
    local function playerMapId()
        local maps = rawget(_G, "C_Map")
        if type(maps) ~= "table" then return nil end
        local read, best = pcall(function() return maps.GetBestMapForUnit end)
        if not read then return nil end
        return BBB.PlainValue(BBB.ClientCall(best, "player"))
    end
    local function foreverHouseKind()
        local mine = sideOf(BBB:GetUploadFaction())
        if not mine then return nil end
        local theirs = BBB.PlainValue(BBB.ClientCall(_G.UnitFactionGroup, "npc"))
        if theirs == mine then return "faction" end
        if sideOf(theirs) then return nil end
        local npcId, mapId = auctioneerNpcId(), playerMapId()
        if (npcId and GOBLIN_AUCTIONEER_NPC_IDS[npcId])
            or (type(mapId) == "number" and GOBLIN_HOUSE_MAP_IDS[mapId]) then
            return "neutral"
        end
        return nil
    end
    readAuctionHouseKind = function()
        -- By edition first: a deposit-rate function on WoW Forever is another addon's, and Retail's
        -- houses all serve both factions.
        if foreverClient() then return foreverHouseKind() end
        if foreverClient(true) then return nil end
        local ok, rate = BBB.ClientCallAll(_G.GetAuctionHouseDepositRate)
        if not ok or type(rate) ~= "number" then return nil end
        if rate == FACTION_HOUSE_DEPOSIT_RATE then return "faction" end
        if rate ~= NEUTRAL_HOUSE_DEPOSIT_RATE then return nil end
        local mine = BBB.ClientCall(_G.UnitFactionGroup, "player")
        if (mine == "Alliance" or mine == "Horde")
            and BBB.ClientCall(_G.UnitFactionGroup, "npc") == mine
        then
            return nil
        end
        return "neutral"
    end
end

-- ── Whether this install can recognise a faction house ──────────────────────
--
-- A new WoW Forever build can change what `UnitFactionGroup("npc")` answers. If every unnamed house
-- were refused, that would stop all WoW Forever scans at once. So an unnamed house is refused only
-- after this install has read a faction house on the running build.
local noteFactionRead
do
    local function runningBuild()
        local ok, _, build = BBB.ClientCallAll(rawget(_G, "GetBuildInfo"))
        if not ok then return nil end
        build = BBB.PlainValue(build)
        if type(build) == "number" and build >= 0 and build < 2 ^ 31
            and build == math.floor(build) then
            build = tostring(build)
        end
        if type(build) == "string" and #build <= 16 and build:find("^%d[%d%.]*$") then
            return build
        end
        return nil
    end
    -- The saved section can be corrupt.
    local function scannerSection()
        if type(BBB.GlobalTable) ~= "function" then return nil end
        local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
        if not ok or type(scanner) ~= "table" then return nil end
        return scanner
    end
    noteFactionRead = function()
        if not foreverClient() then return end
        local build, scanner = runningBuild(), scannerSection()
        if build == nil or scanner == nil then return end
        if BBB.PlainValue(scanner.factionReadBuild) ~= build then
            scanner.factionReadBuild = build
        end
    end
    function BBB:FactionHouseReadProven()
        local ok, proven = pcall(function()
            if not foreverClient() then return false end
            local build, scanner = runningBuild(), scannerSection()
            if build == nil or scanner == nil then return false end
            local held = BBB.PlainValue(scanner.factionReadBuild)
            return type(held) == "string" and held == build
        end)
        return ok and proven == true
    end
end

-- On WoW Forever the house can already be open when this file starts to listen, as after a
-- `/reload`. The auctioneer is then still the "npc" unit, so the house can be read now. Do not ask
-- `IsAuctionHouseOpen` here: `houseSeenNow` calls it.
local function adoptUnheardOpening()
    if visitState.ahOpen ~= nil or not foreverClient() then return end
    local seen = shared.houseSeenNow
    if type(seen) ~= "function" then return end
    local ok, open = pcall(seen)
    if not ok or open ~= true then return end
    local read, kind = pcall(readAuctionHouseKind)
    visitState.ahOpen = true
    visitState.houseKind = read and kind or nil
    if visitState.houseKind == "faction" then noteFactionRead() end
end

-- False also when the house cannot be told or none is open.
function BBB:IsNeutralAuctionHouse()
    adoptUnheardOpening()
    return visitState.ahOpen == true and visitState.houseKind == "neutral"
end

-- Whether WoW Forever's scans refuse the open house because it cannot be told whose it is: a goblin
-- scan filed under a faction would be published as that faction's prices. False on every other
-- client.
function BBB:IsUnidentifiedAuctionHouse()
    adoptUnheardOpening()
    if visitState.ahOpen ~= true or not foreverClient() then return false end
    local kind = visitState.houseKind
    if kind == "faction" or kind == "neutral" then return false end
    return BBB:FactionHouseReadProven()
end

--- Whether the player's own list, as the client holds it, is of a goblin house or one the addon
--- cannot name: the open house, or the one that shut last, whose answer can land after it. Second,
--- whether it is of a goblin house.
function BBB:OwnListElsewhere()
    adoptUnheardOpening()
    if visitState.ahOpen ~= true then
        return visitState.shutElsewhere == true, visitState.shutNeutral == true
    end
    local neutral = self:IsNeutralAuctionHouse()
    return neutral or self:IsUnidentifiedAuctionHouse(), neutral
end

function shared.houseKind()
    adoptUnheardOpening()
    return visitState.ahOpen == true and visitState.houseKind or nil
end

function BBB:AuctionHouseKind()
    return shared.houseKind()
end

function BBB:AuctionScriptDeprecated()
    return auctionScriptDeprecated
end

-- Every timer and frame script runs in this: an error would otherwise leave the scan stuck. A
-- failed turn stores what the scan held, then ends it.
local function runGuarded(fn)
    local wasManual = scanIsManual
    -- Read before the turn, which can end the scan. The automatic start's retry runs without one
    -- and must not report a failure.
    local wasRunning = sweep.running
    if pcall(fn) then return end
    local salvaged = wasRunning and salvageFailedSweep()
    abandonScan()
    -- `scanIsManual` outlives its scan, and the rescue may already have said how it ended.
    if wasRunning and wasManual and not salvaged then
        BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."))
    end
end

-- The only place this file sets a timer. Without a working `C_Timer.After` turns run at once from a
-- queue, not nested. `once` guards against a timer that raised but was set all the same.
local scheduleGuarded
do
    -- Turns one queue may run before the scan is ended; without timers a waiting scan would loop
    -- for ever.
    local SCAN_INLINE_TURN_MAX = 5000
    local inlineTurns, inlineDraining = {}, false

    scheduleGuarded = function(delay, fn)
        local spent = false
        local function once()
            if spent then return end
            spent = true
            fn()
        end
        local timer = rawget(_G, "C_Timer")
        local after = type(timer) == "table" and timer.After or nil
        if type(after) == "function"
            and pcall(after, delay or 0, function() runGuarded(once) end) then
            return
        end
        inlineTurns[#inlineTurns + 1] = once
        if inlineDraining then return end
        inlineDraining = true
        local drained = 0
        while #inlineTurns > 0 and drained < SCAN_INLINE_TURN_MAX do
            local turn = table.remove(inlineTurns, 1)
            drained = drained + 1
            runGuarded(turn)
        end
        -- The flag goes down first, because ending the scan can add turns.
        local capped = #inlineTurns > 0
        for i = #inlineTurns, 1, -1 do inlineTurns[i] = nil end
        inlineDraining = false
        if capped then
            runGuarded(function()
                error("inline turn budget spent: a scan turn re-armed "
                    .. SCAN_INLINE_TURN_MAX .. " times without progressing", 0)
            end)
        end
    end
end

-- Send every query of ours through here, so that the hook does not take it for the player's. In a
-- pcall, because an error would leave the flag up and hide every later query of the player.
local function selfQuery(...)
    if not _G.QueryAuctionItems then return false end
    selfQueryInFlight = true
    -- The same mark for the whole addon; `AHCoordinator.lua` declares it.
    BBB.AH_SELF_QUERY_DEPTH = (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) + 1
    local issued = pcall(QueryAuctionItems, ...)
    BBB.AH_SELF_QUERY_DEPTH = math.max(0, (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 1) - 1)
    selfQueryInFlight = false
    -- The crawl got its turn (see `turnOwed` in `OnForeignAuctionQuery`).
    if issued then
        if sweep.crawl then sweep.crawl.turnOwed = false end
        visitState.autoStartTurnOwed = false
    end
    return issued
end

local processScanWork
local finishPagedSweep
local finishGetAllScan
local settleUnwrittenRows
local schedulePagedTick
local pagedTick
local schedulePagedPageRecheck
local pagedPageRecheck
local scheduleStartRetry
local autoStartRetry
local scheduleResponseTimeout
local settleOnRetiredCrawl

-- Stops waiting for a download whose list another query has replaced. The caller sets the next
-- timer and reports.
local function abandonDownloadWait(crawl, outcome)
    if not crawl or not crawl.awaitingDownload then return false end
    crawl.awaitingDownload = nil
    visitState.sprintDone = true
    noteVisit("getAllOutcome", outcome)
    noteVisit("getAllEndedAt", BBB:ServerNow())
    sweep.bidBatch, sweep.bidTotal = nil, nil
    sweep.readinessEvents = 0
    sweep.refusedFrames = 0
    sweep.readinessResume = nil
    sweep.rowPool = nil
    sweep.readinessRecheckScheduled = false
    -- It is a crawl again, and its export must say so.
    sweep.scanType = "partial"
    return true
end

-- The download did not come, so the crawl goes on where it stood. Do not raise `scanGeneration`
-- here: that would cancel the timer set below.
local function unparkCrawlAfterDownload(outcome)
    local crawl = sweep.crawl
    if not crawl or not crawl.awaitingDownload then return false end
    crawl.awaitingDownload = nil
    visitState.sprintDone = true
    noteVisit("getAllOutcome", outcome)
    noteVisit("getAllEndedAt", BBB:ServerNow())
    sweep.scanType = "partial"
    sweep.region = sweep.region or crawl.region
    sweep.work = nil
    sweep.readinessEvents = 0
    sweep.refusedFrames = 0
    sweep.bidBatch, sweep.bidTotal = nil, nil
    sweep.readinessRecheckScheduled = false
    sweep.readinessResume = nil
    sweep.rowPool = nil
    -- The download was the last query, so the next page waits its interval.
    crawl.lastQueryAt = nowSeconds()
    crawl.parked = true
    releasePageRecheck(crawl)
    schedulePagedTick(scanGeneration, crawlPageInterval(crawl))
    if scanIsManual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_GETALL_FALLBACK",
            "The full download read nothing; reading the auction house page by page instead."))
    end
    notifyScanState()
    return true
end

--- For a login where no scan may run and `InitScanner` is not called.
function BBB:RebuildScanSnapshotFromDisk()
    shared.rebuildScanPricesAtEnable()
end

function BBB:InitScanner()
    -- First, because on the modern house it is the only scan, and an error below must not cost it.
    if type(self.InitReplicateScan) == "function" then
        pcall(self.InitReplicateScan, self)
    end
    -- Before any event is registered: without this hook the player's filtered search could be
    -- stored as a market.
    if not scannerHookInstalled and _G.hooksecurefunc
        and type(_G.QueryAuctionItems) == "function" then
        -- In a pcall, or our error would surface in the caller's own query.
        hooksecurefunc("QueryAuctionItems", function(
            queryName, minLevel, maxLevel, _page, isUsable, qualityIndex,
            getAll, _exactMatch, filterData)
            pcall(BBB.OnForeignAuctionQuery, BBB,
                queryName, minLevel, maxLevel, isUsable, qualityIndex, filterData, getAll)
        end)
        scannerHookInstalled = true
    end
    self:PruneExports()
    -- After the prune, so that prices come only from scans that were kept.
    shared.rebuildScanPricesAtEnable()
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnAuctionHouseShow")
    -- At -10, before every other listener, so that they find the scan settled and the house closed.
    self:AddEventListener("AUCTION_HOUSE_CLOSED", "OnAuctionHouseClosed", -10)
    -- Our own frame, so that an addon unregistering this event for AceEvent's shared frame does not
    -- stop us. One that unregisters it for every frame still does; then the scan ends as
    -- "listing-contended" and does not register again, or the two would undo each other for ever.
    if not listUpdateFrame and type(_G.CreateFrame) == "function" then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if ok and type(frame) == "table" and type(frame.RegisterEvent) == "function"
            and type(frame.SetScript) == "function"
        then
            frame:SetScript("OnEvent", function()
                runGuarded(function()
                    BBB:OnAuctionListUpdate("AUCTION_ITEM_LIST_UPDATE")
                end)
            end)
            -- `RegisterEvent` raises for an event the client does not know, as on WoW Forever.
            if pcall(frame.RegisterEvent, frame, "AUCTION_ITEM_LIST_UPDATE") then
                listUpdateFrame = frame
            end
        end
    end
    -- Only where `CreateFrame` fails; never both.
    if not listUpdateFrame then
        pcall(self.RegisterEvent, self,
            "AUCTION_ITEM_LIST_UPDATE", "OnAuctionListUpdate")
    end
    -- Not `RegisterEvent`: AceEvent keeps one handler per event, and other files need the logout
    -- too.
    self:AddEventListener("PLAYER_LOGOUT", "OnPlayerLogout")
    -- Not every client knows this event.
    pcall(self.RegisterEvent, self, "AUCTION_HOUSE_SCRIPT_DEPRECATED",
        "OnAuctionHouseScriptDeprecated")
end

-- A legacy query on such a realm shows the player a dialog, so none is sent again this session.
function BBB:OnAuctionHouseScriptDeprecated()
    auctionScriptDeprecated = true
    -- Before `abandonScan`, which drops the rows.
    settleUnwrittenRows("script-deprecated")
    abandonScan()
    self:ClearScanResume()
end

-- Why the scan is not moving, or nil while it reads. In `pagedTick`'s order, so keep the two
-- together. "starting" is the automatic start still trying.
local function waitingReason()
    if not sweep.running then
        return visitState.autoStartPending and "starting" or nil
    end
    if sweep.work then return nil end
    local crawl = sweep.crawl
    if not crawl then return "response" end
    local now = nowSeconds()
    if now < (crawl.yieldUntil or 0) then return "yield" end
    if crawl.awaitingDownload then return "download" end
    if crawl.responsePending then return "response" end
    if (now - (crawl.lastQueryAt or 0)) < crawlPageInterval(crawl) then return "interval" end
    -- Called from `/bbb status`, where nothing catches an error.
    if _G.CanSendAuctionQuery then
        if not auctionQueryGate() then return "gate" end
    end
    return "interval"
end

-- What the scan is doing with the list, or nil.
local function scanPhase()
    if not sweep.running then return nil end
    if not sweep.work then return "waiting" end
    return sweep.work.phase == "probe" and "reading" or "banking"
end

-- The running scan for display, as a new table at each call.
function BBB:GetScanProgress()
    if not sweep.running then
        return { running = false, manual = false, kind = nil, pages = 0, rows = 0,
            seen = 0, visitSeen = 0, sprinting = false, resumed = false,
            yielded = false, waiting = waitingReason() }
    end
    local crawl = sweep.crawl
    local work = sweep.work
    local seen, total
    if crawl then
        -- The page being read is not added, so the number never goes down.
        seen = crawl.seen or 0
        -- The last total that could be read, never an invented 0.
        total = crawl.listingsTotal
    else
        -- Past the client's limit for one download this stops short of `total`.
        seen = (work and work.phase == "extract") and work.index - 1 or 0
        -- Nil until reading begins, so that no total stands beside a zero.
        total = (work and work.phase == "extract") and work.listingsTotal or nil
    end
    return {
        running = true,
        manual = scanIsManual and true or false,
        -- The word the export carries.
        kind = crawl and "partial" or sweep.scanType,
        pages = crawl and (crawl.pagesSeen or 0) or 0,
        -- Fewer than `seen`, by the listings the export leaves out.
        rows = crawl and #crawl.rows or (work and #work.rows or 0),
        seen = seen,
        total = total,
        -- This visit's listings only; `seen` counts a resumed crawl's earlier ones too.
        visitSeen = visitState.rowsRead,
        sprintRows = sprintRows(),
        sprinting = isSprinting(crawl) and true or false,
        resumed = (crawl and crawl.resumed) and true or false,
        yielded = (crawl and nowSeconds() < (crawl.yieldUntil or 0)) and true or false,
        waiting = waitingReason(),
        -- Seconds the query gate has been shut without a break, or nil.
        gateRefusedFor = (crawl and crawl.gateRefusedSince)
            and math.max(0, nowSeconds() - crawl.gateRefusedSince) or nil,
        phase = scanPhase(),
        -- No time left is given, because pace, frame drops and steps aside all change the rate.
        startedAt = sweep.shownStartedAt,
        elapsed = sweep.shownStartedFrame and (nowSeconds() - sweep.shownStartedFrame)
            or nil,
        -- A new start sets `seen`, `pages` and `total` back to zero together.
        restarts = crawl and (crawl.restarts or 0) or 0,
        -- Whether `PauseScanForVisit` would work now, and whether a pause waits for the page in
        -- hand.
        pausable = (crawl and not crawl.awaitingDownload and not visitState.scanPaused)
            and true or false,
        pausing = (crawl and visitState.scanPaused) and true or false,
    }
end

-- Nil until the first open or close this session.
function BBB:IsAuctionHouseOpen()
    return visitState.ahOpen
end

-- Makes the crawl wait `seconds` (at most `SCAN_MAX_YIELD_DEFERRAL`) before our own message to the
-- auction house, because the hook hears of a query only after it went out. It does not count as a
-- step aside for the player. Answers whether a crawl was made to wait.
function BBB:PauseScanForPlayerAction(seconds)
    if not sweep.crawl or not sweep.running then return false end
    local ceiling = math.max(0, BBB.StoredBound(BBB.SCAN_MAX_YIELD_DEFERRAL, 30))
    local wanted = math.max(0, tonumber(seconds) or 0)
    if wanted > ceiling then wanted = ceiling end
    local now = nowSeconds()
    local until_ = now + wanted
    -- Never shortens a wait that already runs.
    if until_ <= (sweep.crawl.yieldUntil or 0) then return false end
    sweep.crawl.yieldUntil = until_
    -- Only the wait moves; `pagedTick` looks at it before each query. With an answer outstanding
    -- the only timer is the timeout, which would end the scan, so a recheck is set for the
    -- deadline.
    noteSprintPark(now)
    noteGatePark(sweep.crawl, now)
    if sweep.crawl.responsePending and not sweep.crawl.parked
        and not sweep.crawl.recheckScheduled
    then
        schedulePagedPageRecheck(scanGeneration, math.max(0, until_ - now))
    end
    return true
end

-- The player's pause for this visit, which leaves the list to their own searches. The crawl stores
-- what it has and can be resumed; a page being read is finished first. Answers whether it will
-- pause.
function BBB:PauseScanForVisit()
    local crawl = sweep.crawl
    if not (sweep.running and crawl) or crawl.awaitingDownload then return false end
    visitState.scanPaused = true
    if crawl.responsePending or sweep.work then
        notifyScanState()
    else
        finishPagedSweep("player-paused")
    end
    return true
end

function BBB:OnAuctionHouseShow()
    visitState.ahOpen = true
    visitState.scanPaused = false
    -- Read now, while the auctioneer is the "npc" unit.
    visitState.houseKind = readAuctionHouseKind()
    if visitState.houseKind == "faction" then noteFactionRead() end
    visitState.yields = 0
    visitState.yieldEpisodeStart = nil
    -- `foreignDownload` stays: another addon can have asked before this handler ran.
    visitState.downloadSpent = false
    visitState.downloadIssued = false
    visitState.rowsRead = 0
    visitState.sprintDone = false
    visitState.sprintStartedAt = nil
    visitState.sprintParkedAt = nil
    -- Where the whole-market scan will not run because its 15 minutes are not over, the last
    -- verdict still holds.
    if not (type(self.ReplicateThrottleWait) == "function" and self:ReplicateThrottleWait())
    then
        setLastOutcome(nil)
    end
    -- A legacy query on the modern house shows the player a dialog at every visit.
    if not legacyAuctionClient() then return end
    -- Asks for consent, or a standalone install.
    if not BBB:ScanSweepAllowed() then return end
    if not BBB:AutoscanEnabled() then return end
    -- A goblin house would replace the faction's prices.
    if visitState.houseKind == "neutral" then return end
    -- Before the scan, so that a visit which never got a page is recorded too.
    beginVisitRecord()
    self:StartScan(false)
    -- Another addon is still reading its download, and our page would replace it.
    if not sweep.running and not visitState.foreignDownload then
        -- The query gate was shut as the house opened, so try again until the house closes.
        visitState.autoStartPending = true
        visitState.autoStartYieldUntil = 0
        visitState.autoStartTurnOwed = false
        scheduleStartRetry(scanGeneration, 1)
    end
end

-- Stores the rows a scan still holds when the house closes or the game logs out.
settleUnwrittenRows = function(stopReason)
    if sweep.crawl then
        finishPagedSweep(stopReason)
        return
    end
    local work = sweep.work
    if work and not work.paged and #work.rows > 0 then
        -- Without this a download read halfway would pass for a finished one.
        work.cutShort = stopReason
        finishGetAllScan(work)
    end
end

-- Stores what a failed scan held and records the failure. The counts are read first, in case
-- storing fails too.
salvageFailedSweep = function()
    local crawl = sweep.crawl
    local work = (not crawl) and sweep.work or nil
    local rows = (crawl and #crawl.rows) or (work and #work.rows) or 0
    local banked = math.max(0, rows - ((crawl and crawl.resumedRows) or 0))
    local seen = math.max(0, ((crawl and crawl.seen) or 0)
        - ((crawl and crawl.resumedSeen) or 0))
    local pages = (crawl and crawl.pagesSeen) or 0
    local before = getLastOutcome()
    local ok = pcall(settleUnwrittenRows, "sweep-failed")
    local after = getLastOutcome()
    local settled = (ok and after ~= before) and after or nil
    -- A download that failed with no rows leaves the replaced crawl's record.
    if not settled then
        local ran, handled = pcall(settleOnRetiredCrawl, "sweep-failed", "sweep-failed")
        if ran and handled then settled = getLastOutcome() end
    end
    local record = {
        complete = false,
        resumable = (settled and settled.resumable) or false,
        parked = (settled and settled.parked) or false,
        stored = (settled and settled.stored) or false,
        -- The finisher's `reason` is why storing was refused, not how the scan ended.
        reason = "sweep-failed",
        rows = (settled and settled.rows) or rows,
        banked = (settled and settled.banked) or banked,
        seen = (settled and settled.seen) or seen,
        pages = (settled and settled.pages) or pages,
        manual = scanIsManual and true or false,
    }
    setLastOutcome(record)
    -- Last, because the settle writes this field too.
    noteVisit("stopReason", "sweep-failed")
    -- Whether chat has already said how the scan ended.
    return record.stored or (settled ~= nil and settled.reason ~= nil
        and settled.reason ~= "sweep-failed")
end

function BBB:OnAuctionHouseClosed()
    visitState.shutElsewhere, visitState.shutNeutral = self:OwnListElsewhere()
    visitState.ahOpen = false
    visitState.scanPaused = false
    visitState.houseKind = nil
    -- `ReplicateScan.lua` hears of the close only from here. In a pcall, so that its error cannot
    -- cost our rows.
    if type(self.OnReplicateAuctionHouseClosed) == "function" then
        pcall(self.OnReplicateAuctionHouseClosed, self)
    end
    -- Before `abandonScan`, which drops the rows. Uses only what was already read: the list is
    -- gone.
    settleUnwrittenRows("ah-closed")
    abandonScan()
    visitState.yields = 0
    visitState.yieldEpisodeStart = nil
    visitState.downloadSpent = false
    visitState.downloadIssued = false
    -- Nobody can still be reading a download once the house is closed.
    visitState.foreignDownload = false
    visitState.rowsRead = 0
    visitState.sprintDone = false
    visitState.sprintStartedAt = nil
    visitState.sprintParkedAt = nil
    -- After the settle, which writes to the same record.
    noteVisit("ahClosedAt", BBB:ServerNow())
    recordVisitSample()
    -- A late timer must not write to a finished visit.
    visitRecord = nil
end

-- A `/reload` closes the house first, but do not rely on that alone. A resume is not possible here,
-- because the checkpoint is only in memory.
function BBB:OnPlayerLogout()
    settleUnwrittenRows("logout")
end

do
    -- Whether the desktop app's policy accepted last revokes the market lane.
    local revoked = false

    -- A policy was accepted (Bridge.lua appInfoAccepted), at login or mid-session: a sweep is held
    -- to the lane as it now stands, as ReplicateScan.lua and BrowseWalk.lua hold their reads. A
    -- revocation that lands on it, or a lane that shut under it, ends it with nothing stored and
    -- no cursor kept; a revocation in force since it began is the lane it was shaped for.
    function BBB:ScanLaneMoved()
        local policy, was = rawget(self, "appInfo"), revoked
        revoked = type(policy) == "table" and policy.marketCollectionEnabled == false
        local landed = revoked and not was
        local ends = sweep.running and (landed or not self:ScanSweepAllowed(sweep.region))
        -- A parked cursor holds rows read before the lane moved.
        if landed or ends then resumePoint = nil end
        if not ends then return end
        local crawl, work = sweep.crawl, sweep.work
        local seen = work and work.phase == "extract" and work.index - 1 or 0
        if crawl then seen = math.max(0, (crawl.seen or 0) - (crawl.resumedSeen or 0)) end
        endSweep("no-consent")
        shared.records.settleEmpty(scanIsManual, "no-consent", seen)
        abandonScan()
        if scanIsManual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."))
        end
    end
end

-- Runs after every `QueryAuctionItems`. A query that is not ours replaces the list, and what we
-- would read next could be a filtered search stored as a market. So the scan drops the page in hand
-- and steps aside. Another addon's whole-market download ends the automatic crawl for the visit,
-- since that addon goes on reading the list.
function BBB:OnForeignAuctionQuery(queryName, minLevel, maxLevel, isUsable,
        qualityIndex, filterData, getAll)
    if selfQueryInFlight then return end -- our own query, not the player's
    -- Above the `bySelf` check, because our own searches replace the list too.
    framePage = nil -- their query owns the frame now; ours is no longer in it
    if getAll then visitState.foreignDownload = true end
    -- A query from another part of this addon costs the player none of their steps aside.
    local bySelf = (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) > 0
    -- Told now, while the caller is on the stack. A filtered query counts as a person's, whichever
    -- addon sent it.
    local searchShaped =
        queryIsFiltered(queryName, minLevel, maxLevel, isUsable, qualityIndex, filterData)
    local byAddon = false
    if not bySelf and (sweep.running or visitState.autoStartPending) then
        byAddon = not searchShaped
            and foreignQueryOrigin(foreignQueryStack()) == "addon"
        local bucket = byAddon and "addon" or "player"
        scanYieldStats[bucket] = (scanYieldStats[bucket] or 0) + 1
    end
    if not sweep.running then
        if getAll and visitState.autoStartPending then
            -- Our first page would replace that addon's download, so the pending start is dropped.
            scanGeneration = scanGeneration + 1
            visitState.autoStartPending = false
            visitState.autoStartYieldUntil = 0
            visitState.autoStartTurnOwed = false
            noteVisit("stopReason", "listing-contended")
            notifyScanState()
            return
        end
        -- The pending start waits too. `scanGeneration` stays, or the retry would be cancelled.
        if visitState.autoStartPending and not bySelf then
            local pendingNow = nowSeconds()
            if byAddon then
                -- As below for a running crawl: another addon's queries must not use up every
                -- retry.
                if visitState.autoStartTurnOwed
                    and visitState.autoStartYieldUntil <= pendingNow
                then
                    visitState.autoStartYieldUntil = pendingNow
                else
                    visitState.autoStartYieldUntil =
                        foreignParkDeadline(pendingNow, true, visitState.autoStartYieldUntil)
                end
                visitState.autoStartTurnOwed = true
            else
                visitState.autoStartYieldUntil = pendingNow + yieldSeconds()
                visitState.autoStartTurnOwed = false
            end
        end
        return
    end
    -- Nothing read before this query may be stored.
    scanGeneration = scanGeneration + 1
    sweep.work = nil
    sweep.rowPool = nil
    sweep.readinessResume = nil
    sweep.readinessRecheckScheduled = false
    if getAll and sweep.crawl then
        -- Stored now, before a query of ours could replace the download.
        abandonDownloadWait(sweep.crawl, "invalidated")
        finishPagedSweep("listing-contended")
        return
    end
    -- Only an interruption of work in progress costs one of the player's steps aside; a query
    -- during a wait does not.
    local now = nowSeconds()
    local inOpenYieldWindow = sweep.crawl and now < (sweep.crawl.yieldUntil or 0)
    -- A wait that another addon caused is not the player's, so its start must not limit theirs.
    local inOpenPlayerWindow = inOpenYieldWindow and not sweep.crawl.yieldFromAddon
    if not bySelf and not inOpenPlayerWindow and not byAddon then
        visitState.yields = visitState.yields + 1
    end
    -- A wait with no known start would have no upper limit.
    if not bySelf and not byAddon and (not inOpenPlayerWindow
            or not visitState.yieldEpisodeStart) then
        visitState.yieldEpisodeStart = now
    end
    if sweep.crawl then
        abandonDownloadWait(sweep.crawl, "invalidated")
        if visitState.yields > maxUserYields() then
            -- From here the rest of the visit is the player's. What was read is stored and can be
            -- resumed.
            finishPagedSweep("yield-budget")
            return
        end
        local preservedWindow = byAddon and (sweep.crawl.yieldUntil or 0) > now
        -- After one wait for another addon the crawl gets the next turn. Otherwise an addon that
        -- queries at a steady rate would keep it waiting for ever.
        local owedTurn = byAddon and not preservedWindow and sweep.crawl.turnOwed
        if bySelf then
            -- Our own search costs no wait, and a wait someone else caused stays.
            if (sweep.crawl.yieldUntil or 0) <= now then sweep.crawl.yieldUntil = now end
        elseif owedTurn then
            sweep.crawl.yieldUntil = now
        else
            sweep.crawl.yieldUntil =
                foreignParkDeadline(now, byAddon, sweep.crawl.yieldUntil)
        end
        if not bySelf then
            if not preservedWindow then
                sweep.crawl.yieldFromAddon = byAddon
            end
            sweep.crawl.turnOwed = byAddon
        end
        sweep.crawl.parked = true
        -- Noted now, because nothing runs during the wait.
        noteSprintPark(now)
        noteGatePark(sweep.crawl, now)
        -- Without this neither way of recovering could start again.
        releasePageRecheck(sweep.crawl)
        -- The pages read are kept, or a large market would never be finished between the player's
        -- searches. With none read the crawl starts over.
        sweep.crawl.restartRequested = (sweep.crawl.pagesSeen or 0) == 0
        schedulePagedTick(scanGeneration, math.max(0, sweep.crawl.yieldUntil - now))
        notifyScanState()
        return
    end
    -- A download was being read; its list is gone.
    endSweep("list-changed")
    -- What the replaced crawl stored, if there was one.
    local handled, announced = settleOnRetiredCrawl("list-changed")
    if not handled then recordEmptyOutcome("list-changed") end
    if scanIsManual and not announced then
        self:Print(BBB.LocaleLabel("SCANMSG_LIST_CHANGED",
            "The auction list changed, so nothing was saved."))
    end
    notifyScanState()
end

function BBB:StartScan(manual, shown)
    -- No argument means that the player asked. `shown`: the press came from a panel that shows the
    -- scan, so chat does not repeat it.
    local isManual = manual ~= false
    -- On the modern house the player's press goes to `ReplicateScan.lua`; its automatic start never
    -- comes through here.
    if replicateLane() then
        if type(self.StartReplicateScan) == "function" then
            return self:StartReplicateScan(isManual, shown)
        end
        return
    end
    if not legacyAuctionClient() then
        if isManual then
            self:Print(BBB:NotScannableText() .. ".")
        end
        return
    end
    -- Without a clock every wait here would last for ever.
    if not readableClock() then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    local region = BBB:GetUploadRegionKey()
    if not region or not BBB:ScanSweepAllowed(region) then
        -- The same wording as `BBB:ScanStatusText`.
        if isManual then
            if not region or not BBB:HasSweepLane(region) then
                self:Print(BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                    "Auction scan sharing is not available for this game version or region") .. ".")
            elseif BBB:CollectionPolicyUnwritten() then
                -- The desktop app has not written a policy yet: it has not synced, or nobody is
                -- signed in.
                self:Print(BBB:PolicyUnwrittenText() .. ".")
            else
                self:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                    "Auction scans are not collected; open the BootyBayBroker"
                    .. " desktop app and follow its prompts, then /reload") .. ".")
            end
        end
        return
    end
    -- Refused only when the house is known to be closed, never on nil.
    if isManual and visitState.ahOpen == false then
        self:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
        return
    end
    -- Its prices would replace the faction's.
    if visitState.houseKind == "neutral" then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_NEUTRAL_HOUSE",
                "Neutral auction houses are not scanned: use your faction's."))
        end
        return
    end
    -- The other addon is still reading the list. A manual scan goes ahead, as the player's own
    -- choice.
    if not isManual and visitState.foreignDownload then
        noteVisit("stopReason", "listing-contended")
        return
    end
    if isManual then
        visitState.scanPaused = false
        visitState.yields = 0
        visitState.yieldEpisodeStart = nil
        -- The opening burst is not renewed, or repeating `/bbb scan` would query without any wait.
        visitState.downloadSpent = false
    end
    if sweep.running then
        if isManual then
            -- Usually the automatic scan is running; from now on it reports to the player who
            -- asked.
            scanIsManual = true
            self:Print(BBB.LocaleLabel("SCANMSG_ALREADY_RUNNING",
                "A scan is already running. It will report when it finishes."))
            notifyScanState()
        end
        return
    end
    if not _G.CanSendAuctionQuery then
        if isManual then
            self:Print(BBB:NotScannableText() .. ".")
        end
        return
    end
    -- The call raised, which only a `/reload` mends.
    local canQuery = auctionQueryGate()
    if canQuery == nil then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    if not canQuery then
        -- The gate opens again by itself. Said once until it does.
        if isManual and not throttleNoticeGiven then
            throttleNoticeGiven = true
            self:Print(BBB.LocaleLabel("SCANMSG_THROTTLE_BUSY",
                "Can't query the auction house right now. Wait a few seconds."))
        end
        return
    end
    throttleNoticeGiven = false
    scanIsManual = isManual
    scanGeneration = scanGeneration + 1
    setLastOutcome(nil)
    retiredCrawl = nil
    -- The new generation cancelled the retry's timer, but nothing else clears its flag.
    visitState.autoStartPending = false
    visitState.autoStartYieldUntil = 0
    visitState.autoStartTurnOwed = false
    paceScale = 1
    lastPaceSampleAt = nil
    -- Must be read before the scan starts to cost frames.
    paceBaseline = readFramerate()
    -- The desktop app compares this with the player's consent. A resumed crawl gets its original
    -- start back.
    local startedAt = BBB:ServerNow()
    local startedFrame = nowSeconds()
    -- A second scan in one visit keeps the first one's clock.
    if not visitState.sprintStartedAt then visitState.sprintStartedAt = nowSeconds() end
    -- Every scan here starts as a crawl; a download is asked for from inside it.
    sweep = {
        running = true,
        region = region,
        scanType = "partial",
        startedAt = startedAt,
        shownStartedAt = startedAt,
        shownStartedFrame = startedFrame,
        readinessEvents = 0,
        refusedFrames = 0,
        readinessRecheckScheduled = false,
        crawl = {
            region = region,
            -- For the checkpoint: a close clears the visit's own reading before the crawl is
            -- stored.
            houseKind = visitState.houseKind,
            page = 0,
            seen = 0,
            rows = {},
            pagesSeen = 0,
            lastQueryAt = nowSeconds(),
            yieldUntil = 0,
            restartRequested = false,
            parked = false,
            responsePending = false,
            restarts = 0,
            pageEvents = 0,
            emptyChecks = 0,
            frameWaitChecks = 0,
            resolutionChecks = 0,
            refusedQueries = 0,
            midPageChecks = 0,
            recheckScheduled = false,
            recheckSeq = 0,
            totalMoved = false,
        },
    }
    -- Restoring uses the checkpoint up, so it is put back if the first query fails.
    local carried = resumePoint
    local resumed = restoreResumePoint(sweep.crawl)
    armPreFrame(sweep.crawl)
    pinListSort()
    if not selfQuery("", nil, nil, sweep.crawl.page, false, 0, false, false, nil) then
        if resumed then resumePoint = carried end
        recordEmptyOutcome("query-refused")
        abandonScan()
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    sweep.crawl.responsePending = true
    sweep.crawl.queryListUpdates = listUpdatesSeen
    scheduleResponseTimeout(scanGeneration, sweep.crawl.page)
    if isManual then
        if resumed then
            -- Players count pages from one.
            self:Print(BBB.FormatLabel("SCANMSG_RESUME_PAGE",
                "Resuming scan at page %d…", sweep.crawl.page + 1))
        else
            self:Print(BBB.LocaleLabel("SCANMSG_START_PAGED",
                "Reading the auction house page by page. Leave the window open."))
        end
    end
    notifyScanState()
end

-- Milliseconds of the longest turn and of storing, or nil without a profiler. Storing happens
-- inside the last turn, so that turn is measured up to now.
local function sweepWorkFigures(ended, packStartedAt)
    local clock = _G.debugprofilestop
    if not (clock and packStartedAt) then return nil, nil end
    local now = clock()
    local pack = now - packStartedAt
    local turn = ended.turnStartedAt and (now - ended.turnStartedAt) or 0
    return math.max(ended.worstTurnMs or 0, pack, turn), pack
end

local function scheduleScanWork(generation)
    scheduleGuarded(paceTickDelay(), function()
        processScanWork(generation)
    end)
end

-- Reports a download that stored nothing from what the replaced crawl stored. Answers whether it
-- wrote the verdict and whether chat was told. `cause` replaces the reason.
settleOnRetiredCrawl = function(stopReason, cause)
    local commit = retiredCrawl
    retiredCrawl = nil
    if not commit or not (commit.stored or commit.reason) then return false, false end
    noteVisit("stopReason", stopReason)
    setLastOutcome({
        complete = false,
        resumable = true,
        parked = commit.parked,
        stored = commit.stored,
        reason = cause or commit.reason,
        rows = commit.rows,
        banked = commit.banked,
        seen = commit.seen,
        pages = commit.pages,
        manual = scanIsManual and true or false,
    })
    if not commit.stored then return true, false end
    reportStoreOutcome(false, true, nil, commit.rows, commit.uniqueCount, scanIsManual)
    return true, true
end

-- `cutShort` comes first: a complete list that was interrupted looks finished otherwise.
local function downloadStopReason(work, complete)
    return work.cutShort
        or (work.truncated and "row-cap")
        or (work.force and "download-forced")
        or (complete and "download-complete" or "download-partial")
end

finishGetAllScan = function(work)
    local rows = work.rows
    local region = work.region
    local complete = #rows > 0 and work.complete and not work.force and not work.truncated
        and not work.cutShort
    local stopReason = downloadStopReason(work, complete)
    -- Ends the scan and its row pool with it, so that nothing overwrites these rows.
    local ended = endSweep(stopReason)
    local stored, reason, packStartedAt = false, nil, nil
    -- Zero means that the download never arrived; more with no rows means that none could be used.
    local seen = math.max(0, (work.index or 1) - 1)
    local retired = false
    if #rows > 0 then
        -- A download comes in no price order, so part of it does not show any item's lowest price.
        -- Use the crawl's prices instead, or none.
        local priceMap = work.priceMap
        if work.cutShort or work.truncated or not work.complete then
            priceMap = (retiredCrawl and retiredCrawl.priceMap) or {}
        end
        packStartedAt = type(_G.debugprofilestop) == "function" and _G.debugprofilestop() or nil
        stored, reason = shared.StoreExport(rows, region, {
            scanType = ended.scanType,
            startedAt = ended.startedAt,
            pagesSeen = 1,
            -- Nil when the client gave no total; `numTotal` would be a guess.
            listingsTotal = work.listingsTotal,
            complete = complete,
            stopReason = stopReason,
            resumable = false,
            seen = seen,
            priceSummary = priceMap,
            packer = work.packer,
        })
        -- Prices change only if the scan was stored.
        adoptScanPrices({ priceMap = priceMap }, stored)
        reportStoreOutcome(complete, stored, reason, #rows, work.uniqueCount, scanIsManual,
            seen, work.listingsTotal)
        if stored and complete then clearResumeForCompletedKey() end
    else
        -- Never replace an export with nothing.
        local announced
        retired, announced = settleOnRetiredCrawl(stopReason)
        if scanIsManual and not announced then
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings (the auction house is empty or not ready)."))
        end
    end
    noteVisit("pagesSeen", #rows > 0 and 1 or 0)
    noteVisit("rowsBanked", #rows)
    if retired then
        notifyScanState()
        return
    end
    local worstTurnMs, packMs = sweepWorkFigures(ended, packStartedAt)
    setLastOutcome({
        complete = complete and true or false,
        resumable = false,
        parked = false,
        stored = stored and true or false,
        reason = reason,
        rows = #rows,
        banked = #rows,
        seen = seen,
        pages = #rows > 0 and 1 or 0,
        manual = scanIsManual and true or false,
        worstTurnMs = worstTurnMs,
        packMs = packMs,
    })
    notifyScanState()
end

-- After the opening burst, asks once per visit for the whole market and waits for it. Answers
-- whether the crawl now waits. The rows so far can still be resumed.
local function bidWholeMarketDownload(crawl)
    if visitState.downloadSpent or crawl.awaitingDownload then return false end
    if sprintTick(crawl) then return false end
    if crawl.responsePending then return false end
    if not visitState.sprintDone then
        visitState.sprintDone = true
        noteVisit("sprintPages", crawl.pagesSeen or 0)
        noteVisit("sprintRows", visitState.rowsRead)
        noteVisit("sprintDoneAt", BBB:ServerNow())
    end
    visitState.downloadSpent = true
    -- Only for a scan the player asked for: the client allows about one such download every 15
    -- minutes, for all addons together.
    if not scanIsManual then
        noteVisit("getAllOutcome", "manual-only")
        return false
    end
    local sc = BBB:ProfileTable("scanner")
    if sc and sc.getAll == false then
        noteVisit("getAllOutcome", "pref-off")
        return false
    end
    -- Past the row cap a download would be cut, and part of it prices nothing. The crawl goes on
    -- instead, and the client's allowance is kept.
    local total = crawl.listingsTotal
    if type(total) == "number" and total > scanMaxRows() then
        noteVisit("getAllOutcome", "over-cap")
        return false
    end
    if not _G.CanSendAuctionQuery then
        noteVisit("getAllOutcome", "not-sanctioned")
        return false
    end
    local canQuery, canGetAll = auctionQueryGate()
    if not canQuery or not canGetAll then
        noteVisit("getAllOutcome", "not-sanctioned")
        return false
    end
    -- Remember the list as it is now, so that the answer can be told from it. Both counts are
    -- needed.
    local preBatch, preTotal = auctionItemCounts("list")
    preBatch = tonumber(preBatch) or 0
    if preBatch > 0 then
        sweep.bidBatch, sweep.bidTotal = preBatch, tonumber(preTotal) or preBatch
    else
        sweep.bidBatch, sweep.bidTotal = nil, nil
    end
    -- No name and no filter; `getAll` true asks for the whole market.
    if not selfQuery("", nil, nil, 0, false, 0, true, false, nil) then
        noteVisit("getAllOutcome", "not-sanctioned")
        sweep.bidBatch, sweep.bidTotal = nil, nil
        return false
    end
    visitState.downloadIssued = true
    sweep.readinessEvents = 0
    sweep.refusedFrames = 0
    sweep.work = nil
    sweep.readinessResume = nil
    sweep.readinessRecheckScheduled = false
    sweep.rowPool = nil
    -- Until the crawl queries again, every list update belongs to the download.
    crawl.parked = true
    crawl.awaitingDownload = { issuedAt = nowSeconds(), sawFrame = false }
    crawl.lastQueryAt = nowSeconds()
    releasePageRecheck(crawl)
    noteVisit("getAllOutcome", "pending")
    noteVisit("getAllIssuedAt", BBB:ServerNow())
    if scanIsManual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_START_FULL",
            "Reading the whole auction house…"))
    end
    -- A nil page selects `SCAN_GETALL_WAIT`.
    scheduleResponseTimeout(scanGeneration, nil)
    notifyScanState()
    return true
end

-- The page being read was interrupted, so it is asked for again. After `SCAN_FRAME_RECHECKS` times
-- the crawl stores what it has and can be resumed.
local function rereadInterruptedPage(crawl)
    crawl.midPageChecks = (crawl.midPageChecks or 0) + 1
    scanGeneration = scanGeneration + 1
    sweep.work = nil
    if crawl.midPageChecks >= frameRechecks() then
        finishPagedSweep("frame-taken")
        return
    end
    -- Pages read decide, not rows kept.
    crawl.restartRequested = (crawl.pagesSeen or 0) == 0
    crawl.parked = true
    releasePageRecheck(crawl)
    schedulePagedTick(scanGeneration, 0)
end

local function finishScan(work)
    if not sweep.running or work.generation ~= scanGeneration then return end
    if work.paged then
        local crawl = sweep.crawl
        if not crawl then return end
        -- If the list changed while the page was read, its rows belong to another query. A changed
        -- total alone does not count: new listings move it too.
        local frameBatch, freshTotal = auctionItemCounts("list")
        frameBatch = tonumber(frameBatch)
        if work.frameMoved or (frameBatch and frameBatch ~= work.numBatch) then
            framePage = nil
            rereadInterruptedPage(crawl)
            return
        end
        local rowCap = scanMaxRows()
        local banked = #crawl.rows
        -- The page already stored is read again but not kept: repeated rows would count twice on
        -- the website. `seen` still advances, because the client did hand them over.
        local retract = work.retractOnRepeat
        -- The rows repeat an earlier page, so the page asked for is missing and the scan is not
        -- complete.
        if not retract and pageRepeatsABankedPage(crawl, work) then
            retract = true
            crawl.frameTaken = true
        end
        if not retract then
            -- Packed page by page, so that storing does not pack the whole crawl in one frame. A
            -- crawl that already holds rows gets no packer, because a packer must hold every row.
            if crawl.packer == nil then
                crawl.packer = (banked == 0 and shared.records.newPacker()) or false
            end
            local packer = crawl.packer
            for i = 1, #work.rows do
                if banked >= rowCap then break end
                local row = work.rows[i]
                banked = banked + 1
                crawl.rows[banked] = row
                if packer then packer:add(row[1], row[2], row[3], row[4], row[5]) end
                noteUniqueItem(crawl, row[1])
                noteScanPrice(crawl, row[1], row[3])
            end
        end
        crawl.seen = crawl.seen + (work.pageRowCount or 0)
        crawl.pagesSeen = (crawl.pagesSeen or 0) + 1
        if not retract then
            -- Not reset when a crawl starts over, or the opening burst could begin again.
            visitState.rowsRead = visitState.rowsRead + (work.pageRowCount or 0)
            -- The widest page so far, which shows when a list is too wide to be one.
            if (work.pageRowCount or 0) > (crawl.pageBatchSeen or 0) then
                crawl.pageBatchSeen = work.pageRowCount
            end
            -- Kept on the scan too, because a landed download removes the crawl.
            if (crawl.pageBatchSeen or 0) > (sweep.pageBatchSeen or 0) then
                sweep.pageBatchSeen = crawl.pageBatchSeen
            end
            -- A repeated page leaves this as it is, so that further repeats are recognised.
            crawl.bankedPage = crawl.page
        end
        -- Rows that never loaded were skipped, though `seen` counts them.
        if work.force then crawl.forced = true end
        sweep.work = nil
        local reachedCap = banked >= rowCap
        -- Read again, so that a market which grew is read to its new end.
        recordListingTotal(crawl, freshTotal)
        -- The crawl keeps the last total it could read. Above 0, because `seen >= 0` is always
        -- true.
        local listingTotal = crawl.listingsTotal or 0
        local reachedTotal = listingTotal > 0 and crawl.seen >= listingTotal
        if reachedCap or reachedTotal then
            -- The cap goes first: `seen` can reach the total after rows were already left out.
            finishPagedSweep(reachedCap and "row-cap" or "listing-end")
        else
            crawl.page = crawl.page + 1
            crawl.pageEvents = 0
            crawl.emptyChecks = 0
            crawl.frameWaitChecks = 0
            crawl.resolutionChecks = 0
            crawl.refusedQueries = 0
            crawl.midPageChecks = 0
            -- Until the next query the list still shows this page, and a stray event must not count
            -- it as the next one.
            crawl.parked = true
            if visitState.scanPaused then
                finishPagedSweep("player-paused")
            -- The only moment to ask for a download: a page is stored and no answer is outstanding.
            elseif not bidWholeMarketDownload(crawl) then
                schedulePagedTick(scanGeneration, crawlPageInterval(crawl))
            end
        end
        return
    end
    -- The list was replaced while it was read. The rows are kept, but they are not the whole
    -- market. Asked here, because after the house closes there is no list to ask.
    local frameBatch, frameTotal = auctionItemCounts("list")
    frameBatch, frameTotal = tonumber(frameBatch), tonumber(frameTotal)
    if (frameBatch and frameBatch ~= work.numBatch)
        or (frameTotal and work.listingsTotal and frameTotal ~= work.listingsTotal)
    then
        work.complete = false
    end
    finishGetAllScan(work)
end

-- The closed stopReason vocabulary of a paged sweep: the site that settled it, written for
-- the SavedVariables reader (successes carry one too), and whether that ending parks a
-- cursor. Resumable means the stop does not recur on the way back in: the player, or
-- client noise over one page. The download lane writes the same field
-- (downloadStopReason): download-complete, download-partial, download-forced, and
-- superseded-by-download (the crawl's fragment committed at the retirement; not an
-- ending). The visit record alone also carries list-changed, list-changed-late,
-- page-wide-frame and no-consent (ScanLaneMoved).
local PAGED_STOP_RESUMABLE = {
    ["listing-end"] = false,
    ["row-cap"] = false,
    ["empty-page"] = true,
    ["page-unanswered"] = true,
    ["response-timeout"] = false,
    -- Another addon unregistered our list event, or its whole-market download is in the list.
    ["listing-contended"] = true,
    ["ah-closed"] = true,
    ["logout"] = false,
    ["yield-budget"] = true,
    ["frame-taken"] = true,
    -- The client raised an error on the query.
    ["query-refused"] = false,
    -- The client's gate stayed shut for `SCAN_GATE_PATIENCE_SECONDS`.
    ["gate-refused"] = true,
    ["restart-budget"] = false,
    ["resume-span"] = false,
    ["autoscan-off"] = true,
    ["player-paused"] = true,
    -- The realm no longer runs the legacy house.
    ["script-deprecated"] = false,
    ["sweep-failed"] = true,
}

-- Stores and reports the crawl that ended for `stopReason`. Only "listing-end" can make it
-- complete.
finishPagedSweep = function(stopReason)
    -- `endSweep` also clears the burst's stopped clock, or the next crawl would get a new burst.
    local ended = endSweep(stopReason)
    local crawl = ended.crawl
    if not crawl then
        notifyScanState()
        return
    end
    local reachedEnd = stopReason == "listing-end"
    local complete = reachedEnd and sweptWholeListing(crawl)
    local walked = reachedEnd and walkedWholeListing(crawl)
    local takenFrameOnly = reachedEnd and takenFrameAlone(crawl)
    local resumable = PAGED_STOP_RESUMABLE[stopReason] == true
    -- Rows from an earlier visit must not be stored again, because they would get today's time.
    local bankedThisVisit = (crawl.pagesSeen or 0) > (crawl.resumedPagesSeen or 0)
    local stored, reason, packStartedAt = false, nil, nil
    if #crawl.rows > 0 and bankedThisVisit then
        packStartedAt = type(_G.debugprofilestop) == "function" and _G.debugprofilestop() or nil
        stored, reason = shared.StoreExport(crawl.rows, crawl.region, {
            scanType = ended.scanType,
            startedAt = ended.startedAt,
            pagesSeen = crawl.pagesSeen,
            listingsTotal = crawl.listingsTotal,
            complete = complete and true or false,
            walked = walked and true or false,
            takenFrameOnly = takenFrameOnly and true or false,
            stopReason = stopReason,
            resumable = resumable,
            seen = crawl.seen or 0,
            priceSummary = crawl.priceMap,
            packer = crawl.packer or nil,
        })
        adoptScanPrices(crawl, stored)
        reportStoreOutcome(complete, stored, reason, #crawl.rows, crawl.uniqueCount,
            scanIsManual, crawl.seen, crawl.listingsTotal)
    elseif #crawl.rows == 0 and scanIsManual and stopReason ~= "sweep-failed" then
        -- An empty house and one that never answered need different advice. `runGuarded` reports a
        -- scan that failed.
        if stopReason == "response-timeout" or stopReason == "page-unanswered"
                or stopReason == "gate-refused" or stopReason == "listing-contended"
                or stopReason == "query-refused" then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER", "The auction house never answered."))
        else
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings (the auction house is empty or not ready)."))
        end
    end
    -- Kept for the next visit whether or not the rows were stored. Only `parked` may promise the
    -- player a resume; `resumable` is just the wish.
    noteVisit("pagesSeen", crawl.pagesSeen or 0)
    noteVisit("rowsBanked", #crawl.rows)
    noteVisit("resumedPagesSeen", crawl.resumedPagesSeen or 0)
    noteVisit("resumedRows", crawl.resumedRows or 0)
    local parked = resumable and saveResumePoint(crawl, ended.startedAt) or false
    local worstTurnMs, packMs = sweepWorkFigures(ended, packStartedAt)
    setLastOutcome({
        complete = complete and true or false,
        resumable = resumable,
        parked = parked,
        stored = stored and true or false,
        reason = reason,
        rows = #crawl.rows,
        -- This visit's rows, without those a resumed crawl began with.
        banked = math.max(0, #crawl.rows - (crawl.resumedRows or 0)),
        -- This visit's listings only.
        seen = math.max(0, (crawl.seen or 0) - (crawl.resumedSeen or 0)),
        pages = crawl.pagesSeen or 0,
        manual = scanIsManual and true or false,
        worstTurnMs = worstTurnMs,
        packMs = packMs,
    })
    notifyScanState()
end

-- Ends a scan whose query is never answered, since no event comes then. `page` is the crawl's page,
-- or nil for the download. A timer can fire early, so the clock decides; it is set again a few
-- times at most.
local EARLY_WAKE_RETRIES = 8

-- `since`: when the query went out, kept when the timer is set again so that the deadline stays.
scheduleResponseTimeout = function(generation, page, attempt, since)
    local armedAt = since or nowSeconds()
    local budget = (page == nil) and getAllWaitSeconds() or responseTimeoutSeconds()
    scheduleGuarded(math.max(0, budget - (nowSeconds() - armedAt)), function()
        if not sweep.running or generation ~= scanGeneration then return end
        local crawl = sweep.crawl
        -- While a crawl waits for a download, a waiting recheck must not stop this timer: that
        -- recheck runs for the whole wait.
        local awaiting = crawl and crawl.awaitingDownload
        if awaiting then
            if page ~= nil or sweep.work then return end
        elseif crawl then
            if page == nil or crawl.page ~= page or not crawl.responsePending then return end
        elseif page ~= nil or sweep.work or sweep.readinessRecheckScheduled then
            -- A download already has work in hand or a recheck that will end it.
            return
        end
        local waited = nowSeconds() - armedAt
        if waited < budget then
            local next_ = (attempt or 0) + 1
            if next_ <= EARLY_WAKE_RETRIES then
                scheduleResponseTimeout(generation, page, next_, armedAt)
            end
            return
        end
        -- A crawl keeps its earlier pages; a download that never answered has nothing.
        if crawl and not awaiting then
            -- If no list event came at all and our frame is no longer registered, another addon
            -- unregistered it. That ending can be resumed. We do not register again, or the two
            -- addons would undo each other for ever.
            local silent = crawl.queryListUpdates ~= nil
                and listUpdatesSeen == crawl.queryListUpdates
            local deafened = false
            if silent and listUpdateFrame
                and type(listUpdateFrame.IsEventRegistered) == "function"
            then
                local ok, registered = pcall(listUpdateFrame.IsEventRegistered,
                    listUpdateFrame, "AUCTION_ITEM_LIST_UPDATE")
                deafened = ok and not registered
            end
            if deafened then
                finishPagedSweep("listing-contended")
                return
            end
            finishPagedSweep("response-timeout")
            return
        end
        -- "unchanged-frame": events came, but the list never changed.
        if unparkCrawlAfterDownload(
            (awaiting and awaiting.sawFrame) and "unchanged-frame" or "no-answer")
        then
            return
        end
        endSweep("response-timeout")
        recordEmptyOutcome("response-timeout")
        if scanIsManual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER", "The auction house never answered."))
        end
        notifyScanState()
    end)
end

-- Looks at the list again while a download is loading, through the handler a real event would call.
-- Each look counts toward `SCAN_MAX_EVENTS`.
local function scheduleGetAllReadinessRecheck(generation)
    if sweep.readinessRecheckScheduled then return end
    sweep.readinessRecheckScheduled = true
    scheduleGuarded(intervalSeconds(), function()
        -- An outdated timer must not free the guard, or several chains would run and use up the
        -- same budget.
        if generation == scanGeneration then sweep.readinessRecheckScheduled = false end
        if not sweep.running or generation ~= scanGeneration then return end
        if sweep.crawl and not sweep.crawl.awaitingDownload then return end
        if sweep.work then return end -- a real list-update already rebuilt the work
        inReadinessRecheck = true
        local ok, err = pcall(BBB.OnAuctionListUpdate, BBB)
        inReadinessRecheck = false
        if not ok then error(err, 0) end -- scheduleGuarded owns the recovery
        if sweep.running and not sweep.work
            and (not sweep.crawl or sweep.crawl.awaitingDownload)
        then
            scheduleGetAllReadinessRecheck(generation)
        end
    end)
end

-- A row is not loaded yet. The client sends no further event for a page it has delivered, so set
-- our own recheck.
local function waitForAnotherListUpdate()
    local work = sweep.work
    sweep.work = nil
    if sweep.crawl then
        -- Never two chains: they would use up the page's tries twice as fast.
        if not sweep.crawl.recheckScheduled then
            schedulePagedPageRecheck(scanGeneration)
        end
        return
    end
    -- Rows that loaded stay loaded while the list is unchanged, so the recheck can go on from here.
    if work and work.phase == "probe" then
        sweep.readinessResume = {
            generation = scanGeneration,
            numBatch = work.numBatch,
            numTotal = work.numTotal,
            -- The index has already moved past the row that was not loaded.
            resumeAt = work.index - 1,
        }
    else
        sweep.readinessResume = nil
    end
    scheduleGetAllReadinessRecheck(scanGeneration)
end

-- Reuses the row tables of a discarded download. Never for a page, whose rows the crawl keeps.
local function pooledRow(work, k)
    if work.paged or not sweep.rowPool then return nil end
    local row = sweep.rowPool[k]
    return type(row) == "table" and row or nil
end

-- ── Rows the client has not loaded ──────────────────────────────────────────
--
-- When a page is taken with a row still missing, the client is asked once to load the item and the
-- row is read again.
local function noteColdRow(work, index, infoItemId)
    -- A download waits for its rows in its own recheck.
    if not work.paged then return end
    local itemId = tonumber(infoItemId)
    if not itemId or itemId <= 0 then return end
    work.cold = work.cold or {}
    if #work.cold >= math.max(0, BBB.StoredBound(BBB.SCAN_COLD_ROWS_PER_PAGE, 50)) then
        return
    end
    work.cold[#work.cold + 1] = index
    work.coldIds = work.coldIds or {}
    work.coldIds[#work.coldIds + 1] = itemId
end

local function beginColdRetry(work, generation)
    if work.coldRequested or not work.paged then return false end
    local list = work.cold
    if not list or #list == 0 then return false end
    -- Without the `Item` API the row is dropped.
    local ItemAPI = _G.Item
    if type(ItemAPI) ~= "table" or type(ItemAPI.CreateFromItemID) ~= "function" then
        return false
    end
    work.coldRequested = true
    work.phase = "cold"
    work.index = 1
    local outstanding = 0
    local resumed = false
    -- `ContinueOnItemLoad` calls back at once for an item already loaded, which would finish the
    -- page in the middle of this loop.
    local arming = true
    -- Runs once, for the last item or the timer, whichever is first; a late callback must not touch
    -- a newer page.
    local function resume()
        if resumed then return end
        resumed = true
        if not sweep.running or generation ~= scanGeneration or sweep.work ~= work then
            return
        end
        processScanWork(generation)
    end
    for i = 1, #list do
        local itemId = work.coldIds[i]
        local ok, item = pcall(ItemAPI.CreateFromItemID, ItemAPI, itemId)
        if ok and type(item) == "table" and type(item.ContinueOnItemLoad) == "function" then
            outstanding = outstanding + 1
            local armed = pcall(item.ContinueOnItemLoad, item, function()
                outstanding = outstanding - 1
                -- The client calls this directly, so an error here would leave the scan stuck.
                if outstanding <= 0 and not arming then runGuarded(resume) end
            end)
            if not armed then outstanding = outstanding - 1 end
        end
    end
    arming = false
    -- In case the client never calls back.
    scheduleGuarded(intervalSeconds(), resume)
    -- Every item was already loaded.
    if outstanding <= 0 then resume() end
    return true
end

-- A turn can overrun its time by at most this many rows, less one.
local CLOCK_EVERY_ROWS = 2

-- The first and last row are read once before and once during the extraction. If they differ, the
-- list was replaced without an event, and the page is read again.
local function checkPageEdge(work, i, itemId, count, minBid, buyout)
    local edges = work.edges
    if not edges then
        edges = {}
        work.edges = edges
    end
    if work.phase == "probe" then
        edges[i] = { itemId, count, minBid, buyout }
        return
    end
    local seen = edges[i]
    if seen and (seen[1] ~= itemId or seen[2] ~= count or seen[3] ~= minBid
        or seen[4] ~= buyout)
    then
        work.frameMoved = true
    end
end

processScanWork = function(generation)
    local work = sweep.work
    if not sweep.running or not work or work.generation ~= generation
        or generation ~= scanGeneration then
        return
    end

    -- After the check above, so that a turn which does nothing does not sample.
    samplePace()
    local maxRows, budgetMs = paceWorkBudget()
    local clock = _G.debugprofilestop
    local startedAt = clock and clock() or nil
    local processed = 0
    local rowCap = scanMaxRows()
    local emitted = #work.rows

    while processed < maxRows do
        if work.phase == "probe" then
            if work.index > work.numBatch then
                work.phase = "extract"
                work.index = 1
            else
                local hasAllInfo
                if work.paged and (work.index == 1 or work.index == work.numBatch) then
                    local _, _, count, _, _, _, _, minBid, _, buyout, _, _, _, _, _, _,
                        itemId, allInfo = GetAuctionItemInfo("list", work.index)
                    checkPageEdge(work, work.index, itemId, count, minBid, buyout)
                    hasAllInfo = allInfo
                else
                    hasAllInfo = select(18, GetAuctionItemInfo("list", work.index))
                end
                processed = processed + 1
                work.index = work.index + 1
                if hasAllInfo == false and not work.force then
                    waitForAnotherListUpdate()
                    return
                end
            end
        else
            -- The cold pass walks its own list of rows, not the page.
            local lastIndex = work.phase == "cold" and #(work.cold or {}) or work.numBatch
            if work.index > lastIndex or emitted >= rowCap then
                if work.phase ~= "cold" then
                    -- The row cap cut this list short. The cold pass must not decide that.
                    work.truncated = work.index <= work.numBatch
                    -- True means that the retry will finish this page.
                    if beginColdRetry(work, generation) then return end
                end
                -- `finishScan` may end the scan, and its finisher then measures this turn itself.
                local turnSweep = sweep
                turnSweep.turnStartedAt = startedAt
                finishScan(work)
                turnSweep.turnStartedAt = nil
                if startedAt and sweep == turnSweep then
                    sweep.worstTurnMs = math.max(sweep.worstTurnMs or 0, clock() - startedAt)
                end
                return
            end
            local i = work.phase == "cold" and work.cold[work.index] or work.index
            work.index = work.index + 1
            processed = processed + 1
            local _, _, count, _, _, _, _, minBid, _, buyoutPrice, _, _, _, _, _, _,
                infoItemId, hasAllInfo = GetAuctionItemInfo("list", i)
            if work.paged and (i == 1 or i == work.numBatch) then
                checkPageEdge(work, i, infoItemId, count, minBid, buyoutPrice)
            end
            if hasAllInfo == false then
                if work.phase ~= "cold" then noteColdRow(work, i, infoItemId) end
            else
                -- Return 17 is the item id on clients whose return 18 is `hasAllInfo`; the link is
                -- the fallback.
                local itemId = tonumber(infoItemId)
                if not (itemId and itemId > 0) then
                    -- An error here would end the scan; a listing without an id is skipped.
                    local link = BBB.ClientCall(_G.GetAuctionItemLink, "list", i)
                    itemId = link and type(link) == "string"
                        and tonumber(link:match("item:(%d+)")) or nil
                end
                -- By id only: the name in this row can be a random suffix's or a caged pet's, which
                -- many items share an id with.
                if itemId and itemId > 0 and type(BBB.RecordItemName) == "function" then
                    BBB:RecordItemName(itemId)
                end
                if itemId and count and count > 0 and buyoutPrice and buyoutPrice > 0 then
                    local unit = floor(buyoutPrice / count)
                    -- Below one copper a unit would round to a free listing.
                    if unit > 0 then
                        -- `[itemId, quantity, unitBuyout, minBid, timeLeft]`, copper for one unit.
                        -- A page is counted and priced in `finishScan`.
                        if not work.paged then
                            noteUniqueItem(work, itemId)
                            noteScanPrice(work, itemId, unit)
                        end
                        local k = emitted + 1
                        emitted = k
                        local recycled = pooledRow(work, k)
                        if recycled then
                            recycled[1] = itemId
                            recycled[2] = count
                            recycled[3] = unit
                            recycled[4] = floor((minBid or 0) / count)
                            recycled[5] = clampTimeLeft(GetAuctionItemTimeLeft("list", i))
                            work.rows[k] = recycled
                        else
                            work.rows[k] = {
                                itemId,
                                count,
                                unit,
                                floor((minBid or 0) / count),
                                clampTimeLeft(GetAuctionItemTimeLeft("list", i)),
                            }
                        end
                        local packer = work.packer
                        if packer then
                            local row = work.rows[k]
                            packer:add(row[1], row[2], row[3], row[4], row[5])
                        end
                    end
                end
            end
        end

        if startedAt and budgetMs > 0 and processed % CLOCK_EVERY_ROWS == 0
            and clock() - startedAt >= budgetMs then
            break
        end
    end

    if startedAt then
        sweep.worstTurnMs = math.max(sweep.worstTurnMs or 0, clock() - startedAt)
    end
    if sweep.work == work then scheduleScanWork(generation) end
end

-- ── The opening burst watches the query gate ────────────────────────────────
--
-- During the burst an `OnUpdate` script sends the next page in the frame the gate opens. A timer is
-- set as well, and `crawl.readyEdgeToken` lets only one of them act.
local function armSprintReadyEdge(crawl, generation, token)
    if not sprintReadyFrame then
        if type(_G.CreateFrame) ~= "function" then return false end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" or type(frame.SetScript) ~= "function" then
            return false
        end
        sprintReadyFrame = frame
    end
    sprintReadyFrame:SetScript("OnUpdate", function()
        if not sweep.running or generation ~= scanGeneration or sweep.crawl ~= crawl
            or crawl.readyEdgeToken ~= token
        then
            disarmSprintReadyEdge()
            return
        end
        -- The timer will take over from here.
        if crawl.awaitingDownload or crawl.restartRequested
            or nowSeconds() < (crawl.yieldUntil or 0)
        then
            disarmSprintReadyEdge()
            return
        end
        if not sprintTick(crawl) then
            disarmSprintReadyEdge()
            return
        end
        -- A gate that raised counts as shut.
        local canQuery = true
        if _G.CanSendAuctionQuery then
            canQuery = auctionQueryGate() or false
        end
        if not canQuery then return end
        -- Take the token first, then stop watching: the tick below can set both again.
        crawl.readyEdgeToken = (crawl.readyEdgeToken or 0) + 1
        disarmSprintReadyEdge()
        -- The client calls this script directly, so an error must be caught here.
        runGuarded(function() pagedTick(generation) end)
    end)
    return true
end

-- `edgeToken`: the tick does nothing if the frame script already acted for it.
schedulePagedTick = function(generation, delay, edgeToken)
    scheduleGuarded(delay or 0, function()
        pagedTick(generation, edgeToken)
    end)
end

-- Sends the next page query once the wait, the interval and the client's gate allow it.
pagedTick = function(generation, edgeToken)
    local crawl = sweep.crawl
    if not sweep.running or not crawl or generation ~= scanGeneration then return end
    if edgeToken and crawl.readyEdgeToken ~= edgeToken then return end
    -- The timer came first, so the frame script must not send this page again.
    if edgeToken then
        crawl.readyEdgeToken = edgeToken + 1
        disarmSprintReadyEdge()
    end
    -- `/bbb autoscan off` takes effect here, before every page query, and never stops a scan the
    -- player asked for; their pause stops both.
    if visitState.scanPaused or not scanIsManual then
        if visitState.scanPaused or not BBB:AutoscanEnabled() then
            finishPagedSweep(visitState.scanPaused and "player-paused" or "autoscan-off")
            return
        end
    end
    -- A page query would replace the list the download is to arrive in.
    if crawl.awaitingDownload then return end
    local now = nowSeconds()
    if now < crawl.yieldUntil then
        schedulePagedTick(generation, crawl.yieldUntil - now)
        return
    end
    resumeSprintAfterPark(now)
    resumeGateAfterPark(crawl, now)
    if crawl.restartRequested then
        -- `lastQueryAt` stays, so only the client's gate can delay page 0.
        crawl.restartRequested = false
        crawl.restarts = (crawl.restarts or 0) + 1
        if crawl.restarts > (BBB.StoredBudget(BBB.SCAN_MAX_RESTARTS)) then
            finishPagedSweep("restart-budget")
            return
        end
        crawl.page = 0
        crawl.seen = 0
        crawl.rows = {}
        crawl.packer = nil
        crawl.uniqueIds = nil
        crawl.uniqueCount = 0
        crawl.priceMap = nil
        crawl.pageDigests = nil
        crawl.pagesSeen = 0
        crawl.listingsTotal = nil
        crawl.totalMoved = false
        -- `resumes` stays, because it limits the whole chain.
        crawl.resumed = false
        crawl.resumedPagesSeen = 0
        crawl.resumedRows = 0
        crawl.resumedSeen = 0
        crawl.stitched = false
        crawl.frameTaken = false
        crawl.forced = false
        crawl.preFrame = nil
        crawl.retractPage, crawl.retractFrame = nil, nil
        -- `armPreFrame` resets these only for a different page, and this can be the same one.
        crawl.frameChecks = 0
        crawl.pageEvents = 0
        crawl.emptyChecks = 0
        crawl.frameWaitChecks = 0
        crawl.resolutionChecks = 0
        crawl.refusedQueries = 0
        crawl.gateRefusedSince = nil
        crawl.gateParkedAt = nil
        crawl.midPageChecks = 0
        crawl.responsePending = false
        -- An old timer finds nothing to do; free its guard.
        releasePageRecheck(crawl)
        sweep.readinessEvents = 0
        -- Nothing read before counts any more, so the start time is now.
        sweep.startedAt = BBB:ServerNow()
    end
    -- Checked before every page, because each one makes the span longer. It cannot be resumed after
    -- this.
    if crawl.stitched then
        local windowNow = BBB:ServerNow()
        local windowStart = tonumber(sweep.startedAt)
        if not windowNow or not windowStart
            or (windowNow - windowStart) > resumeMaxSpan()
        then
            finishPagedSweep("resume-span")
            return
        end
    end
    local pageInterval = crawlPageInterval(crawl)
    local sinceQuery = now - crawl.lastQueryAt
    if sinceQuery < pageInterval then
        schedulePagedTick(generation, pageInterval - sinceQuery)
        return
    end
    -- A client without the function has no gate. One that raised counts as shut.
    local canQuery = true
    if _G.CanSendAuctionQuery then
        canQuery = auctionQueryGate() or false
    end
    if not canQuery then
        -- Somebody else holds the only query slot, so wait. During the opening burst the wait does
        -- not count.
        local stillSprinting = sprintTick(crawl)
        if not stillSprinting then
            crawl.gateRefusedSince = crawl.gateRefusedSince or now
            if (now - crawl.gateRefusedSince) >= gatePatienceSeconds() then
                -- It can be resumed, or a large market would start at page 0 every time.
                finishPagedSweep("gate-refused")
                return
            end
        end
        -- The frame script is faster during the burst; this timer is the fallback. This is a new
        -- token, not the `edgeToken` this tick came with.
        local issuedToken = (crawl.readyEdgeToken or 0) + 1
        crawl.readyEdgeToken = issuedToken
        if stillSprinting then armSprintReadyEdge(crawl, generation, issuedToken) end
        schedulePagedTick(generation,
            stillSprinting and 0.25 or math.max(intervalSeconds(), 0.25), issuedToken)
        return
    end
    -- A list this wide is another addon's download that the hook missed, and our query would
    -- replace it. If this visit asked for one itself, it may be our own late answer, which nobody
    -- is reading.
    if not visitState.downloadIssued
        and frameIsWiderThanAPage(crawl, (auctionItemCounts("list")))
    then
        visitState.foreignDownload = true
        finishPagedSweep("listing-contended")
        return
    end
    -- Only when a query goes out, and at most once a second during the burst, or one short dip
    -- would push the speed to its lowest.
    if not sprintTick(crawl) or (now - (lastPaceSampleAt or -math.huge)) >= 1 then
        lastPaceSampleAt = now
        samplePace()
    end
    crawl.lastQueryAt = now
    -- Not earlier: until our query goes out, an event belongs to the player's search.
    crawl.parked = false
    -- The list keeps the old page until the answer arrives, and the event does not say which it is.
    armPreFrame(crawl)
    pinListSort()
    if not selfQuery("", nil, nil, crawl.page, false, 0, false, false, nil) then
        crawl.parked = true
        crawl.refusedQueries = (crawl.refusedQueries or 0) + 1
        if crawl.refusedQueries >= BBB.StoredBound(BBB.SCAN_MAX_QUERY_REFUSALS, 40) then
            finishPagedSweep("query-refused")
            return
        end
        schedulePagedTick(generation, intervalSeconds())
        return
    end
    crawl.pageEvents = 0
    crawl.emptyChecks = 0
    crawl.frameWaitChecks = 0
    crawl.resolutionChecks = 0
    crawl.refusedQueries = 0
    crawl.gateRefusedSince = nil
    crawl.gateParkedAt = nil
    throttleNoticeGiven = false
    -- From here on, silence means that events are not reaching us.
    crawl.queryListUpdates = listUpdatesSeen
    crawl.responsePending = true
    scheduleResponseTimeout(generation, crawl.page)
end

-- With `retractOnRepeat` the page is read, but `finishScan` does not keep its rows.
local function beginPageWork(numBatch, force, retractOnRepeat)
    sweep.work = {
        generation = scanGeneration,
        region = sweep.crawl.region,
        phase = "probe",
        index = 1,
        numBatch = numBatch,
        pageRowCount = numBatch,
        paged = true,
        force = force,
        retractOnRepeat = retractOnRepeat and true or false,
        rows = {},
    }
    scheduleScanWork(scanGeneration)
end

local function finishAtListingEnd(reachedEnd)
    finishPagedSweep(reachedEnd and "listing-end" or "empty-page")
end

-- Looks at the page again, because the event can come before the rows and an empty page may send
-- only one. One chain at a time, or several would use up the page's tries.
schedulePagedPageRecheck = function(generation, delay)
    local seq
    if sweep.crawl then
        sweep.crawl.recheckSeq = (sweep.crawl.recheckSeq or 0) + 1
        seq = sweep.crawl.recheckSeq
        sweep.crawl.recheckScheduled = true
    end
    scheduleGuarded(delay or intervalSeconds(), function()
        pagedPageRecheck(generation, seq)
    end)
end

pagedPageRecheck = function(generation, seq)
    local crawl = sweep.crawl
    if not crawl then return end
    -- Freed before the checks below; `seq` keeps an old timer from freeing a newer chain's guard.
    if crawl.recheckSeq == seq then crawl.recheckScheduled = false end
    if not sweep.running or generation ~= scanGeneration then return end
    if crawl.parked or crawl.restartRequested then return end
    -- Set again, because returning here would leave nothing to go on.
    local now = nowSeconds()
    if now < crawl.yieldUntil then
        schedulePagedPageRecheck(generation, math.max(0, crawl.yieldUntil - now))
        return
    end
    if sweep.work then return end -- a populated update already began this page
    local pageBudget = BBB.StoredBound(BBB.SCAN_MAX_PAGE_RECHECKS, 40)
    local numBatch, numTotal = auctionItemCounts("list")
    -- Before the default below: a made-up total would look like a market that changed.
    recordListingTotal(crawl, numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch
    if numBatch > 0 then
        local verdict = admitPageFrame(crawl, numBatch, "timer")
        if verdict == "give-up" then
            finishPagedSweep("page-unanswered")
            return
        end
        -- Nothing else would look again, so set the next recheck.
        if verdict == "refuse-wide" or verdict == "wait" then
            schedulePagedPageRecheck(generation)
            return
        end
        local repeatFrame = verdict == "retracted"
        -- The list still shows the last page, so `framePage` keeps naming it.
        if not repeatFrame then framePage = crawl.page end
        crawl.preFrame = nil
        -- Cleared first, or the timeout would end the scan while it reads this page.
        crawl.responsePending = false
        -- After enough tries the page is taken without the rows that did not load.
        beginPageWork(numBatch,
            (crawl.resolutionChecks or 0)
                >= BBB.StoredBound(BBB.SCAN_MAX_RESOLUTION_RECHECKS, 40),
            repeatFrame)
        return
    end
    crawl.emptyChecks = (crawl.emptyChecks or 0) + 1
    -- As in `OnPagedListUpdate`; keep the two the same.
    local emptyListing = numTotal == 0 and (crawl.pagesSeen or 0) == 0
    local reachedEnd = emptyListing or (numTotal > 0 and crawl.seen >= numTotal)
    if reachedEnd or crawl.emptyChecks >= pageBudget then
        finishAtListingEnd(reachedEnd)
        return
    end
    schedulePagedPageRecheck(generation)
end

-- The automatic start tries again until the gate opens or its tries are used up. It says nothing in
-- chat.
scheduleStartRetry = function(generation, attempt, delay)
    scheduleGuarded(delay or intervalSeconds(), function()
        autoStartRetry(generation, attempt)
    end)
end

autoStartRetry = function(generation, attempt)
    -- An outdated timer must not touch the flags of a newer visit.
    if generation ~= scanGeneration then return end -- AH closed, or a scan already started
    visitState.autoStartPending = false
    if sweep.running then return end               -- a scan won the slot; stand down
    if not BBB:ScanSweepAllowed() then return end
    if not BBB:AutoscanEnabled() then return end
    local budget = BBB.StoredBound(BBB.SCAN_MAX_START_RETRIES, 40)
    -- The player or another addon is searching. Waiting for them uses up tries too, so this cannot
    -- go on for ever.
    local now = nowSeconds()
    if now < visitState.autoStartYieldUntil then
        if attempt >= budget then return end -- budget spent; give up
        visitState.autoStartPending = true
        scheduleStartRetry(generation, attempt + 1,
            math.max(visitState.autoStartYieldUntil - now, intervalSeconds()))
        return
    end
    BBB:StartScan(false)
    if sweep.running then return end               -- started successfully
    if attempt >= budget then return end            -- budget spent; give up
    visitState.autoStartPending = true
    -- With the current generation, because `StartScan` can raise it; a timer with the old one would
    -- do nothing and leave the flag set.
    scheduleStartRetry(scanGeneration, attempt + 1)
end

-- Ends a download whose list turned out to be only a page. A new crawl would take that list for
-- page 0.
local function settleRefusedDownload(stopReason)
    endSweep(stopReason)
    local handled, announced = settleOnRetiredCrawl(stopReason)
    if not handled then recordEmptyOutcome(stopReason) end
    if scanIsManual and not announced then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER", "The auction house never answered."))
    end
    notifyScanState()
end

-- The event says neither which query it answers nor whether the rows have loaded. While a crawl
-- waits for its download, the download's rules apply.
function BBB:OnAuctionListUpdate()
    -- Counted before every check: `listUpdatesSeen` must show whether events reach us at all.
    listUpdatesSeen = listUpdatesSeen + 1
    if not sweep.running then return end
    if sweep.crawl and not sweep.crawl.awaitingDownload then
        return self:OnPagedListUpdate()
    end
    if sweep.work then
        if sweep.work.force then
            -- The list keeps changing after the last try, so stop: starting over could go on for
            -- ever, and going on would mix two lists.
            scanGeneration = scanGeneration + 1
            endSweep("list-changed-late")
            local handled, announced = settleOnRetiredCrawl("list-changed-late")
            if not handled then recordEmptyOutcome("list-changed-late") end
            if scanIsManual and not announced then
                self:Print(BBB.LocaleLabel("SCANMSG_LIST_CHANGED",
                    "The auction list changed, so nothing was saved."))
            end
            notifyScanState()
            return
        end
        -- The list may have changed, so read it again from the first row. One export must never mix
        -- two lists.
        scanGeneration = scanGeneration + 1
        -- Its row tables are used again; every value is read anew.
        sweep.rowPool = sweep.work.rows
        sweep.work = nil
        sweep.readinessResume = nil
        sweep.readinessRecheckScheduled = false
    end

    local numBatch, numTotal = auctionItemCounts("list")
    -- The total as the client gave it, before the default below.
    local readableTotal = tonumber(numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch

    -- Set while the crawl waits for its download. No budget here may end that wait; only
    -- `SCAN_GETALL_WAIT` does.
    local awaiting = sweep.crawl and sweep.crawl.awaitingDownload
    if awaiting then
        -- Tells "the list never changed" from "nothing came" when the wait runs out.
        awaiting.sawFrame = true
        local record = visitLog()
        if record and not record.getAllFirstEventAt then
            record.getAllFirstEventAt = BBB:ServerNow()
        end
    end

    if sweep.bidBatch and numBatch == sweep.bidBatch and numTotal == sweep.bidTotal then
        -- Still the list from when the download was asked for; exporting it would present a search
        -- as the whole market.
        sweep.refusedFrames = sweep.refusedFrames + 1
        -- Look again by timer, because the client can fill the list without another event.
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    -- A list no wider than a page is never the whole market here, whatever budget ran out: the
    -- client sends this event again over the crawl's last page. A scan that has read no page is
    -- exempt, since a small realm's market can fit on one.
    if numBatch > 0
        and (awaiting or (sweep.scanType == "getAll" and sweep.pageBatchSeen))
        and numBatch <= math.max((sweep.crawl and sweep.crawl.pageBatchSeen) or 0,
            sweep.pageBatchSeen or 0, pageRowLimit())
    then
        if awaiting then
            scheduleGetAllReadinessRecheck(scanGeneration)
            return
        end
        -- Outside the wait this needs its own limit: the timeout stands back while a recheck is
        -- set, so without one the scan would never end.
        sweep.refusedFrames = sweep.refusedFrames + 1
        if sweep.refusedFrames < scanMaxEvents() then
            scheduleGetAllReadinessRecheck(scanGeneration)
        else
            settleRefusedDownload("page-wide-frame")
        end
        return
    end
    -- Counts looks at rows that are still loading. An empty list during the wait is not one.
    if not (awaiting and numBatch == 0) then
        sweep.readinessEvents = sweep.readinessEvents + 1
    end

    if awaiting and numBatch == 0 then
        -- The download has not arrived; look again by timer.
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    if awaiting then
        -- The download is here. Store the crawl's rows first, because a close while the download is
        -- read could no longer save them. Then keep the checkpoint, in case the download fails.
        -- Then remove the crawl, so that nothing stores its smaller part over the download.
        local committed, why = false, nil
        if #sweep.crawl.rows > 0
            and (sweep.crawl.pagesSeen or 0) > (sweep.crawl.resumedPagesSeen or 0)
        then
            committed, why = shared.StoreExport(sweep.crawl.rows, sweep.crawl.region, {
                scanType = sweep.scanType,
                startedAt = sweep.startedAt,
                pagesSeen = sweep.crawl.pagesSeen,
                listingsTotal = sweep.crawl.listingsTotal,
                complete = false,
                walked = false,
                stopReason = "superseded-by-download",
                resumable = true,
                seen = sweep.crawl.seen or 0,
                priceSummary = sweep.crawl.priceMap,
                packer = sweep.crawl.packer or nil,
            })
            -- Storing can be refused, and prices change only if it was not.
            adoptScanPrices(sweep.crawl, committed)
            noteVisit("retirementStored", committed and true or false)
            if not committed then
                noteVisit("retirementRefusedWhy", why)
            end
        end
        local parked = saveResumePoint(sweep.crawl, sweep.startedAt) and true or false
        noteVisit("parkedAtRetirement", parked)
        -- What to report if the download stores nothing itself.
        retiredCrawl = {
            stored = committed and true or false,
            reason = (not committed) and why or nil,
            rows = #sweep.crawl.rows,
            banked = math.max(0, #sweep.crawl.rows - (sweep.crawl.resumedRows or 0)),
            seen = math.max(0, (sweep.crawl.seen or 0) - (sweep.crawl.resumedSeen or 0)),
            pages = sweep.crawl.pagesSeen or 0,
            parked = parked,
            uniqueCount = sweep.crawl.uniqueCount,
            priceMap = sweep.crawl.priceMap,
        }
        sweep.crawl = nil
        sweep.scanType = "getAll"
        -- The download is read now, so its start time is now. Without a clock the old one stays.
        local downloadReadAt = BBB:ServerNow()
        if downloadReadAt then sweep.startedAt = downloadReadAt end
        noteVisit("getAllOutcome", "landed")
        noteVisit("getAllLandedAt", BBB:ServerNow())
        noteVisit("getAllEndedAt", BBB:ServerNow())
        noteVisit("getAllBatch", numBatch)
        noteVisit("getAllTotal", readableTotal)
        notifyScanState()
    end
    -- With the default total, or a client that gives none would wait until its tries run out.
    local frameHoldsAdvertisedSet = numBatch >= numTotal
    -- With the client's own total only: against the default, any list would look complete.
    local complete = readableTotal ~= nil and numBatch >= readableTotal
    local force = sweep.readinessEvents >= scanMaxEvents()
    sweep.bidBatch, sweep.bidTotal = nil, nil
    framePage = nil -- a getAll fills the frame with the whole listing, not a page
    -- Never return from here without a recheck. Past the client's limit for one download,
    -- `numBatch` stays below `numTotal` for ever; the recheck then forces the read.
    if numBatch == 0 and not force then
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    if not frameHoldsAdvertisedSet and not force then
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    -- Go on where the check stopped only after our own recheck of an unchanged list. A real event
    -- means that the list was rebuilt.
    local probeFrom = 1
    local resume = sweep.readinessResume
    if resume and inReadinessRecheck and resume.generation == scanGeneration
        and resume.numBatch == numBatch and resume.numTotal == numTotal then
        probeFrom = math.min(math.max(resume.resumeAt, 1), numBatch)
    end
    sweep.readinessResume = nil
    sweep.work = {
        generation = scanGeneration,
        region = sweep.region,
        phase = (frameHoldsAdvertisedSet and numBatch > 0) and "probe" or "extract",
        index = (frameHoldsAdvertisedSet and numBatch > 0) and probeFrom or 1,
        numBatch = numBatch,
        -- Falls back to the batch size; use `listingsTotal` for the export.
        numTotal = numTotal,
        -- Nil when the client gave none.
        listingsTotal = readableTotal,
        complete = complete,
        force = force,
        rows = {},
        packer = shared.records.newPacker(),
    }
    scheduleScanWork(scanGeneration)
end

-- A list update while the crawl reads pages. Ignored while it steps aside.
function BBB:OnPagedListUpdate()
    local crawl = sweep.crawl
    if not crawl then return end
    if crawl.parked or crawl.restartRequested or nowSeconds() < crawl.yieldUntil then
        return -- stepping aside for the player; the resume tick re-queries our page
    end
    -- Nil while a page is being read, when the width is not judged.
    local verdict = admitPageFrame(crawl,
        not sweep.work and auctionItemCounts("list") or nil, "event")
    if verdict == "refuse-wide" then return end
    if verdict == "give-up" then
        finishPagedSweep("page-unanswered")
        return
    end
    if verdict == "wait" then
        -- Not our answer yet, so go on waiting and look again by timer.
        if not crawl.recheckScheduled then schedulePagedPageRecheck(scanGeneration) end
        return
    end
    local repeatFrame = verdict == "retracted"
    crawl.responsePending = false
    if sweep.work then
        -- The list changed while its page was read.
        rereadInterruptedPage(crawl)
        return
    end
    crawl.pageEvents = (crawl.pageEvents or 0) + 1
    local force = crawl.pageEvents >= scanMaxEvents()

    local numBatch, numTotal = auctionItemCounts("list")
    -- Before the default below, as in `pagedPageRecheck`.
    recordListingTotal(crawl, numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch

    if numBatch == 0 then
        -- The list reads 0 of 0 until the server answers. So an empty list ends the scan only if
        -- nothing was read yet, everything was read, or the tries are used up.
        local emptyListing = numTotal == 0 and (crawl.pagesSeen or 0) == 0
        local reachedEnd = emptyListing or (numTotal > 0 and crawl.seen >= numTotal)
        if reachedEnd or force then
            finishAtListingEnd(reachedEnd)
        elseif not crawl.recheckScheduled then
            schedulePagedPageRecheck(scanGeneration)
        end
        return
    end

    -- As in `pagedPageRecheck`: the list still shows the last page.
    if not repeatFrame then framePage = crawl.page end
    crawl.preFrame = nil
    beginPageWork(numBatch, force, repeatFrame)
end
