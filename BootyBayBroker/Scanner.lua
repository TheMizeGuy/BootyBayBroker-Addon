-- Scanner.lua — the legacy auction-house scan lane (the paged crawl and the whole-market
-- download it bids for), the auction-house events every scan lane hangs off, and the
-- `/bbb scan` entry. Loaded by every TOC; where the modern auction house runs (Retail, WoW
-- Forever, a MoP realm on the modern house), the legacy lane stands down and routes to
-- ReplicateScan.lua. Rows reach disk through ScanStore.lua and price the realm through
-- ScanPrices.lua, both loaded first.
-- Invariant: every lane holding unwritten rows settles from OnAuctionHouseClosed (the
-- client fires it as a /reload tears the UI down) and again on PLAYER_LOGOUT.
-- The main chunk is bounded by Lua 5.1's 200-local ceiling, and a breach fails the whole
-- file: prefer a `do` block or an existing table (sweep, visitState) to a new file-scope
-- local; tests/tools/headroom.lua measures the margin.

local _, BBB = ...

-- What this file takes from ScanStore.lua (the store, its writer and the verdict of the
-- sweep that ended) and ScanPrices.lua (the scan-fresh source's bookkeeping). It stays on
-- BBB for the files that load next and is gone by the end of the load (ScanStore.lua says
-- who takes it off), so no other addon can bank or adopt a forged sweep.
local shared = BBB._scanShared
local scanMaxRows, clampTimeLeft = shared.scanMaxRows, shared.clampTimeLeft
local notifyScanState, reportStoreOutcome = shared.notifyScanState, shared.reportStoreOutcome
local setLastOutcome, getLastOutcome = shared.setLastOutcome, shared.getLastOutcome
local noteScanPrice, adoptScanPrices = shared.noteScanPrice, shared.adoptScanPrices

-- How many AUCTION_ITEM_LIST_UPDATE events to wait for full row resolution (per page on
-- the crawl). Events only; the turn, refusal and start budgets below are separate.
BBB.SCAN_MAX_EVENTS = BBB.SCAN_MAX_EVENTS or 40
-- Recheck turns the crawl may spend on one page that reads empty ("empty-page") or keeps
-- the previous or an oversized frame ("page-unanswered", its own counter).
BBB.SCAN_MAX_PAGE_RECHECKS = BBB.SCAN_MAX_PAGE_RECHECKS or 40
-- Times the recheck chain may re-begin a page whose probe stalled on an unresolved row
-- before the page is forced through with the rows that did resolve.
BBB.SCAN_MAX_RESOLUTION_RECHECKS = BBB.SCAN_MAX_RESOLUTION_RECHECKS or 40
-- How many page queries in a row the client may refuse by RAISING before the sweep
-- settles ("query-refused"). Reset by any query that goes out.
BBB.SCAN_MAX_QUERY_REFUSALS = BBB.SCAN_MAX_QUERY_REFUSALS or 40
-- How many times the automatic start may re-attempt, when the query throttle was busy
-- at the auction house opening, before it drops the visit. Attempts, not events.
BBB.SCAN_MAX_START_RETRIES = BBB.SCAN_MAX_START_RETRIES or 40
-- How long (seconds) the crawl keeps asking for a slot the client's gate withholds before
-- it settles as "gate-refused": a wall clock, continuous (a query that goes out resets
-- it), long enough to outlast another addon's download cooldown. 0 settles at once.
BBB.SCAN_GATE_PATIENCE_SECONDS = BBB.SCAN_GATE_PATIENCE_SECONDS or 600
-- Unresolved rows one page may ask the client to load (beginColdRetry): each costs an
-- Item object and a closure in one turn. 50 is one legacy page; 0 turns the retry off.
BBB.SCAN_COLD_ROWS_PER_PAGE = BBB.SCAN_COLD_ROWS_PER_PAGE or 50
-- Bound per-turn work twice: a deterministic row ceiling and, on live clients, a small
-- elapsed-time budget, so a large auction house never becomes a single-frame hitch.
BBB.SCAN_ROWS_PER_TICK = BBB.SCAN_ROWS_PER_TICK or 500
BBB.SCAN_WORK_BUDGET_MS = BBB.SCAN_WORK_BUDGET_MS or 2
-- Minimum spacing (seconds) between the crawl's own page queries: the polite floor above
-- the client's CanSendAuctionQuery throttle. Overridable for tests.
BBB.SCAN_PAGE_INTERVAL = BBB.SCAN_PAGE_INTERVAL or 1.0
-- Whether each page query first pins the browse list's sort (pinListSort), for a stable
-- page order. A knob because the browse list is a shared frame, and pinning changes the
-- order a browsing player sees. An explicit false is honoured.
if BBB.SCAN_PIN_SORT == nil then BBB.SCAN_PIN_SORT = true end
-- How many raw listings one visit may read before the polite page floor applies (the
-- sprint): the first seconds are often all a visit gets. The client's CanSendAuctionQuery
-- gate still governs every query, as for legacy scanners that keep no floor at all. 600
-- clears the ingest's 500-row grant floor with margin. Visit-local.
BBB.SCAN_SPRINT_ROWS = BBB.SCAN_SPRINT_ROWS or 600
-- The sprint's time bound: a sprint that cannot query reads no rows, so the row allowance
-- alone never ends it. 0 ends the sprint at its first tick.
BBB.SCAN_SPRINT_MAX_SECONDS = BBB.SCAN_SPRINT_MAX_SECONDS or 20
-- How long a crawl may plausibly spend walking one listing before the tier's page
-- stretch is given up (crawlPageInterval): on a huge realm the stretch makes the walk
-- unfinishable. 0 disables the relief.
BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS = BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS or 600
-- How long (seconds) a crawl parked on a whole-market download waits for it: generous,
-- because the sprint's rows are already banked.
BBB.SCAN_GETALL_WAIT = BBB.SCAN_GETALL_WAIT or 180
-- How long (seconds) the crawl steps aside after a query we did not issue. Refreshed on
-- every foreign query, up to SCAN_MAX_YIELD_DEFERRAL. Overridable for tests.
BBB.SCAN_USER_YIELD = BBB.SCAN_USER_YIELD or 10
-- How many times one visit's crawl may step aside for the player before the sweep
-- finishes with what it captured; /bbb scan re-opens the budget.
BBB.SCAN_MAX_USER_YIELDS = BBB.SCAN_MAX_USER_YIELDS or 3
-- How long (seconds) one step-aside episode may be stretched by further foreign queries:
-- refreshes alone let another addon querying faster than SCAN_USER_YIELD hold the crawl
-- all visit. 30 is three SCAN_USER_YIELDs, so a burst of player searches is one episode.
BBB.SCAN_MAX_YIELD_DEFERRAL = BBB.SCAN_MAX_YIELD_DEFERRAL or 30
-- How long (seconds) the crawl steps aside for another addon's query: briefly, never
-- refreshing an open window and costing no SCAN_MAX_USER_YIELDS unit (see
-- OnForeignAuctionQuery). One SCAN_PAGE_INTERVAL plus a margin, so two scanners interleave.
BBB.SCAN_ADDON_YIELD = BBB.SCAN_ADDON_YIELD or 1.5
-- How long (seconds) a query may go unanswered before the sweep gives up: every other
-- recovery chain is armed from inside a list-update handler.
BBB.SCAN_RESPONSE_TIMEOUT = BBB.SCAN_RESPONSE_TIMEOUT or 30
-- How many times one paged sweep may restart from page 0 before it settles; only a sweep
-- that has captured nothing restarts. Overridable for tests.
BBB.SCAN_MAX_RESTARTS = BBB.SCAN_MAX_RESTARTS or 10
-- Re-reads of a frame the crawl cannot tell from the one there before it asked; past the
-- budget the frame is taken. Bounded because the fingerprint samples only the batch's
-- first and last rows, so a mass-posted run makes adjacent pages hash alike. A take sets
-- crawl.frameTaken, which withholds both the wire label and the retention claim.
BBB.SCAN_FRAME_RECHECKS = BBB.SCAN_FRAME_RECHECKS or 3
-- ── Frame-aware pacing ──────────────────────────────────────────────────────────
-- The adaptive governor scales the player's pace tier down when frames are lost: back off
-- below MIN_FPS, recover only above GOOD_FPS (a band, so it does not oscillate).
-- MIN_SCALE is a floor, not a stop: a throttled sweep must still finish.
BBB.SCAN_PACE_MIN_FPS = BBB.SCAN_PACE_MIN_FPS or 30
BBB.SCAN_PACE_GOOD_FPS = BBB.SCAN_PACE_GOOD_FPS or 50
-- The share of the client's own pre-sweep frame rate below which the governor backs off
-- (a vsync-capped client never drops below MIN_FPS). Without a baseline, absolute only.
BBB.SCAN_PACE_DROP_RATIO = BBB.SCAN_PACE_DROP_RATIO or 0.8
BBB.SCAN_PACE_MIN_SCALE = BBB.SCAN_PACE_MIN_SCALE or 0.2
-- Ceiling on the inter-turn delay the governor may impose.
BBB.SCAN_PACE_MAX_DELAY = BBB.SCAN_PACE_MAX_DELAY or 0.25
-- How many times SCAN_PAGE_INTERVAL the paged crawl may stretch to: the tier and the
-- governor multiply, and an unbounded product would leave a large realm unwalkable.
BBB.SCAN_PACE_MAX_PAGE_STRETCH = BBB.SCAN_PACE_MAX_PAGE_STRETCH or 4
-- ── Resume checkpoint ───────────────────────────────────────────────────────────
-- Three bounds on a stitched export whose pages describe a market that moved on:
--   SCAN_RESUME_MAX_AGE   one hop: how long a parked cursor is worth picking up.
--   SCAN_MAX_RESUMES      how many hops one checkpoint may make.
--   SCAN_RESUME_MAX_SPAN  the artifact: wall clock from the original capture-window
--                         start, so hops cannot multiply. Checked at restore and before
--                         every page that widens the window (pagedTick).
BBB.SCAN_RESUME_MAX_AGE = BBB.SCAN_RESUME_MAX_AGE or 900
BBB.SCAN_MAX_RESUMES = BBB.SCAN_MAX_RESUMES or 5
BBB.SCAN_RESUME_MAX_SPAN = BBB.SCAN_RESUME_MAX_SPAN or 1800

-- Every scheduled turn captures this at arming and is a no-op once it moves.
local scanGeneration = 0
-- Manual /bbb scan prints progress and every refusal; the automatic trigger prints only
-- a stored capture (reportStoreOutcome owns the split). Outlives its sweep: the endings
-- that report after the sweep is over read it.
local scanIsManual = false
-- The sweep in flight: built at StartScan's commit, swapped for an idle one by endSweep
-- (every ending), so no field of one sweep reaches the next. Fields:
--   running            the sweep holds the scanner (one at a time)
--   region             the upload region it captures for
--   scanType           the wire enum: "partial" for the crawl, "getAll" once the
--                      whole-market download it bid for lands
--   startedAt          server epoch at which the capture window began (the envelope's
--                      optional scanStartedAt, the consent floor's lower bound); a restart
--                      from page 0, a resume and a landed download move it
--   shownStartedAt, shownStartedFrame  when the sweep the player is watching began, on
--                      the server and frame clocks; nothing moves them
--   work               the chunked worker over the frame in hand (a page or the download)
--   crawl              the paged crawl, nil once a landed download retires it (below)
--   readinessEvents    list-updates the download's readiness probe has spent
--   refusedFrames      list-updates the download refused as not its own: their own
--                      count, so a re-fired leftover frame cannot spend the readiness
--                      budget
--   bidBatch, bidTotal the browse frame's (numBatch, numTotal) at the download's bid: an
--                      update still reading so is the player's previous browse; nil over
--                      an empty frame
--   readinessRecheckScheduled  the single-chain guard of the download's readiness poll
--                      (the crawl keeps its own)
--   readinessResume    how far the readiness probe got before a stall, so the bounded
--                      recheck chain can resume against an unchanged frame:
--                      {generation, numBatch, numTotal, resumeAt}
--   rowPool            row tables a discarded download traversal allocated, reused by
--                      its restart (paged rows are banked by reference)
--   pageBatchSeen      the widest page this sweep was handed, a copy of
--                      crawl.pageBatchSeen that outlives the retired crawl for the
--                      download's page-size rule
--   worstTurnMs        the longest processScanWork turn, for /bbb perf
--   turnStartedAt      the profiler reading at the start of the turn whose finishScan
--                      call is in progress, so a finisher it reaches weighs that whole
--                      turn, the store included (sweepWorkFigures)
-- The crawl's fields:
--   region, page (0-based), seen (raw rows across pages), rows (banked tuples),
--   packer (the seam's packer mirroring `rows`, or false for a crawl that began holding
--     rows it never packed; carried with the checkpoint),
--   lastQueryAt / yieldUntil (frame clock), restartRequested,
--   parked (stepped aside: no list-update is ours until we query again),
--   pageEvents, emptyChecks, frameWaitChecks, resolutionChecks, refusedQueries
--     (per-page budgets), recheckScheduled / recheckSeq (the single-chain guard and
--     the chain that owns it), responsePending (our query is out and unanswered),
--   restarts, pagesSeen, listingsTotal (the last readable total), totalMoved,
--   preFrame / frameChecks (the correlation snapshot and its re-reads),
--   frameTaken / forced (proven holes: they veto both the wire label and retention),
--   pageDigests (what each banked page held, for pageRepeatsABankedPage),
--   midPageChecks (interruptions of the page under extraction; its own budget),
--   resumed, resumes, resumedPagesSeen / resumedRows / resumedSeen (baselines from the
--     checkpoint), stitched (pages read either side of a resume gap).
local function idleSweep()
    return {
        running = false, scanType = "getAll", readinessEvents = 0, refusedFrames = 0,
        readinessRecheckScheduled = false,
    }
end
local sweep = idleSweep()
-- Set true only for the brief span of our OWN QueryAuctionItems calls so the
-- foreign-query hook can tell the player's queries from ours.
local selfQueryInFlight = false
local scannerHookInstalled = false
-- What one auction-house visit carries across its sweeps, reset where the visit opens and
-- closes (in part by /bbb scan too). Fields:
--   ahOpen             whether an auction house is open: true after SHOW, false after the
--                      close, nil before either (CanSendAuctionQuery reports the throttle,
--                      not proximity)
--   houseKind          which one: "neutral", "faction", or nil for "cannot tell", read at
--                      AUCTION_HOUSE_SHOW (readAuctionHouseKind) and cleared at the close
--   yields             times the crawl stepped aside for the player this visit
--   yieldEpisodeStart  the frame-clock instant the current step-aside episode began, or
--                      nil; the SCAN_MAX_YIELD_DEFERRAL ceiling is measured from here
--   downloadSpent      whether the visit spent its one whole-market download bid,
--                      whatever the answer; reset wherever `yields` is
--   rowsRead, sprintDone  raw listings the visit has read and the latch that ends its
--                      sprint, so a second crawl in one visit cannot buy a second sprint
--   sprintStartedAt    the frame-clock instant the sprint opened, anchored at StartScan's
--                      commit so the time bound holds on every path
--   sprintParkedAt     the frame-clock instant a step-aside suspended the sprint's clock,
--                      or nil (noteSprintPark)
--   autoStartPending, autoStartYieldUntil  the automatic start's retry: pending while a
--                      scheduleStartRetry chain is live; a foreign query in that window
--                      arms the yield its first query honours
--   autoStartTurnOwed  the pending start's half of the owed-turn rule (crawl.turnOwed is
--                      the paged half); cleared in selfQuery and by a player deferral
--   downloadIssued     a getAll of ours went out this visit, so a whole-market frame may
--                      be our own late answer; reset where `downloadSpent` is, but not by
--                      /bbb scan, since that answer can still land
--   foreignDownload    somebody else's whole-market download is the frame's this visit,
--                      so the automatic crawl does not run; cleared only at the close,
--                      since another addon's AUCTION_HOUSE_SHOW handler can ask for one
--                      before ours runs
--   scanPaused         the player paused the crawl for this visit (PauseScanForVisit):
--                      it settles as player-paused at the next page edge; cleared by the
--                      visit's ends and by a manual scan
local visitState = {
    ahOpen = nil, houseKind = nil, yields = 0, yieldEpisodeStart = nil,
    downloadSpent = false, rowsRead = 0, sprintDone = false, sprintStartedAt = nil,
    sprintParkedAt = nil, autoStartPending = false, autoStartYieldUntil = 0,
    autoStartTurnOwed = false, downloadIssued = false, foreignDownload = false,
    scanPaused = false,
}
-- Whether this refusal episode already told the player the throttle refused us; reset
-- when a query goes out or the gate is found open. Session-scoped, like the allowance.
local throttleNoticeGiven = false
-- AUCTION_ITEM_LIST_UPDATE events that reached our own frame this session; monotonic and
-- read as a difference (see listingContended).
local listUpdatesSeen = 0
-- Our own event frame and the sprint's OnUpdate watcher, created lazily and unnamed:
-- CreateFrame publishes a named frame as a global.
local listUpdateFrame = nil
local sprintReadyFrame = nil

-- Take the sprint's OnUpdate watcher down; defined above every teardown that calls it.
local function disarmSprintReadyEdge()
    if sprintReadyFrame and sprintReadyFrame.SetScript then
        sprintReadyFrame:SetScript("OnUpdate", nil)
    end
end
-- Which of our paged queries the shared listing frame holds the answer to, or nil when
-- unknown; the legacy API has no correlation token. Outlives the crawl (a checkpoint's
-- last page can still be on show when the next visit resumes it).
local framePage = nil
-- True only while scheduleGetAllReadinessRecheck's chain re-enters OnAuctionListUpdate,
-- which must not trust our bounded re-read like the client's own event.
local inReadinessRecheck = false
-- Set once the client tells us the legacy auction script is deprecated on this
-- realm; never cleared, so one such answer costs at most one sweep per session.
local auctionScriptDeprecated = false
-- The pacing governor's multiplier in [SCAN_PACE_MIN_SCALE, 1], scaling the player's
-- tier (1 on a client with no readable framerate); reset by StartScan and SetScanPace.
-- lastPaceSampleAt holds the sprint to about one sample a second.
local lastPaceSampleAt = nil
local paceScale = 1
-- The frame rate before the current sweep took any of it (sampled in StartScan), the
-- baseline for the relative back-off; nil leaves only the absolute thresholds.
local paceBaseline = nil
-- The parked crawl waiting to be picked up, or nil: in memory only, bridging a close to
-- the next SHOW. Not persisted: a second copy of the rows would double the scan lane's
-- share of the file, and StoreExport banks them before a park. Shape: saveResumePoint.
local resumePoint = nil

-- What the retirement wrote when a landed download destroyed the crawl that bid for it,
-- or nil: every ending of that download that stores nothing of its own reports from this
-- record (settleOnRetiredCrawl). Cleared by StartScan's commit and abandonScan.
-- Shape: stored, reason, rows, banked, seen, pages, parked, uniqueCount, priceMap.
local retiredCrawl = nil

-- ── What the last auction-house visit did, written where a diagnosis can reach it ──
--
-- One fixed-shape record per visit at db.global.scanner.lastVisit (not read by the
-- helper), written as the visit progresses so a mid-visit /reload flushes what it holds.
local visitRecord = nil

-- The visit record in flight, or nil; a diagnostic, never a reason a scan stops.
local function visitLog()
    return visitRecord
end

-- Begin a visit's record, once per auction-house visit and before any scan starts, so a
-- visit that never reaches a query still leaves a record.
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
        -- A whole-market frame that came after the wait ended (getAllLateAt -
        -- getAllIssuedAt sizes SCAN_GETALL_WAIT).
        getAllLateAt = nil,
        getAllLateBatch = nil,
        pagesSeen = 0,
        rowsBanked = 0,
        -- What the crawl already held when this visit resumed it, so the cumulative
        -- counters above can be made visit-local (the visit ring needs that).
        resumedPagesSeen = 0,
        resumedRows = 0,
        stopReason = nil,
        parkedAtRetirement = nil,
        retirementStored = nil,
        retirementRefusedWhy = nil,
        addonVersion = BBB.version,
    }
    -- The market this visit is at, resolved once under pcall: the realm and region APIs
    -- can raise on a broken client.
    local ok, key = pcall(function()
        local region = BBB:GetUploadRegionKey()
        if not region then return nil end
        -- Where IdentityRepair.lua loads, no realm known keys no visit: GetRealmKey would
        -- answer the placeholder.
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

-- Record one field of the visit in flight, if there is one; the single writer, so no
-- call site carries the nil check.
local function noteVisit(field, value)
    local record = visitLog()
    if record then record[field] = value end
end

-- ── A bounded ring of visits, beside the single record above ────────────────
--
-- Twenty three-scalar entries, oldest first, for the distributions one record cannot show
-- (visit length, seconds per page). Not read by the helper. Scoped in a block.
local recordVisitSample
do
    local SCAN_VISIT_SAMPLES = 20

    recordVisitSample = function()
        local record = visitLog()
        if not record then return end
        local scanner = BBB.GlobalTable and BBB:GlobalTable("scanner")
        if type(scanner) ~= "table" then return end
        -- Both stamps or nothing: a duration from one of them is fabricated.
        local startedAt = tonumber(record.visitStartedAt)
        local closedAt = tonumber(record.ahClosedAt)
        if not startedAt or not closedAt then return end
        local seconds = closedAt - startedAt
        -- NaN or a negative duration is no visit (and NaN would poison a later sort).
        if seconds ~= seconds or seconds < 0 or seconds == math.huge then return end
        local ring = scanner.visits
        if type(ring) ~= "table" then
            ring = {}
            scanner.visits = ring
        end
        -- Visit-local pages and rows, against the restored baselines, since `seconds` is
        -- this visit's alone.
        ring[#ring + 1] = {
            seconds = seconds,
            pages = math.max(0, (tonumber(record.pagesSeen) or 0)
                - (tonumber(record.resumedPagesSeen) or 0)),
            rows = math.max(0, (tonumber(record.rowsBanked) or 0)
                - (tonumber(record.resumedRows) or 0)),
        }
        -- Trimmed in one pass: a hand-edited file can hand back an array of any length.
        if #ring > SCAN_VISIT_SAMPLES then
            local trimmed = {}
            for i = #ring - SCAN_VISIT_SAMPLES + 1, #ring do
                trimmed[#trimmed + 1] = ring[i]
            end
            scanner.visits = trimmed
        end
    end
end

-- The verdict of a sweep that ended holding nothing, written wherever a sweep settles
-- without a finisher's record, so the panel never shows its pre-scan sentence over a sweep
-- the player watched. `stopReason` goes to the visit record.
local function recordEmptyOutcome(stopReason)
    noteVisit("stopReason", stopReason)
    setLastOutcome({
        complete = false, resumable = false, parked = false,
        stored = false, reason = nil, rows = 0, banked = 0, seen = 0, pages = 0,
        manual = scanIsManual and true or false,
    })
end

-- The settle of a sweep a swallowed error killed: banks what it held and records
-- "sweep-failed". Forward-declared: runGuarded calls it, and it is defined beside
-- settleUnwrittenRows.
local salvageFailedSweep

-- Hot-loop local: processScanWork floors twice per emitted row.
local floor = math.floor

-- Unique-item bookkeeping, kept incrementally on whichever table banks the row (`work` for
-- a getAll, `crawl` for a paged sweep), never as a pass at report time.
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
-- Client globals are read through BBB.ClientCall / ClientCallAll: a co-resident addon's
-- hook passes every presence probe and can still raise, and /bbb scan is not wrapped.

-- Scoped in a block for the main chunk's local ceiling.
local readableClock
do
    -- A number this file can pace, compare or store, or nil. NaN and the infinities are
    -- refused: a NaN gate keyed on `now - then` never opens.
    local function finiteNumber(v)
        v = tonumber(v)
        if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
            return nil
        end
        return v
    end

    -- The frame clock, or nil; probed at each call, since an addon may clobber and
    -- restore GetTime mid-session.
    readableClock = function()
        return finiteNumber(BBB.ClientCall(_G.GetTime))
            or finiteNumber(BBB.ClientCall(_G.time))
    end
end

-- Monotonic seconds for pacing (GetTime, else the wall clock, else 0), always finite; the
-- entry points refuse a visit without a readableClock().
local function nowSeconds()
    return readableClock() or 0
end

-- The browse frame's raw (batch, total), or nil twice: callers tell "no total published"
-- (nil) apart from a number.
local function auctionItemCounts(which)
    local ok, batch, total = BBB.ClientCallAll(_G.GetNumAuctionItems, which or "list")
    if not ok then return nil, nil end
    return batch, total
end

-- The client's query throttle as (canQuery, canGetAll) booleans, or nil when the gate
-- raised: a shut gate clears on its own, a raising one needs a /reload.
local function auctionQueryGate()
    local ok, canQuery, canGetAll = BBB.ClientCallAll(_G.CanSendAuctionQuery)
    if not ok then return nil end
    return canQuery and true or false, canGetAll and true or false
end

-- Server epoch comes from BBB:ServerNow(), the clock StoreExport stamps and the desktop
-- compares against the consent floor; sweep.startedAt must use it, never the frame clock.

-- The list-update budget: the crawl's per-page event counter and the download's
-- readiness and refusal counters. The budgets split from it are read inline at their sites.
local function scanMaxEvents()
    return BBB.StoredBound(BBB.SCAN_MAX_EVENTS, 40)
end

-- The readers below use StoredBound, not StoredBudget: an unreadable window, floor,
-- ceiling or threshold falls back to the shipped default, since 0 would invert its meaning.
-- An explicit 0 still means 0. StoredBudget is for counts of a consumable: maxUserYields,
-- SCAN_MAX_RESUMES and SCAN_MAX_RESTARTS.

-- Rows one legacy page holds: the client's NUM_AUCTION_ITEMS_PER_PAGE, else 50. Read at
-- call time, since Blizzard's auction UI loads after this file.
local function pageRowLimit()
    return tonumber(_G.NUM_AUCTION_ITEMS_PER_PAGE) or 50
end

-- The polite floor kept above the client's own CanSendAuctionQuery throttle: pacing may
-- raise it, nothing may lower it.
local function intervalSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_PAGE_INTERVAL, 1.0))
end

-- How long an unbroken run of gate refusals may last before the sweep settles; a window,
-- so StoredBound.
local function gatePatienceSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_GATE_PATIENCE_SECONDS, 600))
end

-- Ask the client to serve the browse list sorted by unit price, ascending, before we query
-- it (SortAuctionSetSort with all three arguments). No SortAuctionApplySort, which would
-- visibly re-sort the listing the player may be reading. See SCAN_PIN_SORT.
local function pinListSort()
    if not BBB.SCAN_PIN_SORT then return end
    BBB.ClientCall(_G.SortAuctionSetSort, "list", "unitprice", false)
end

-- The visit's sprint row allowance; a threshold, so StoredBound (0 would delete the
-- sprint). An explicit 0 means no sprint.
local function sprintRows()
    return math.max(0, BBB.StoredBound(BBB.SCAN_SPRINT_ROWS, 600))
end

-- The sprint's time allowance in seconds, on the same rule.
local function sprintMaxSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_SPRINT_MAX_SECONDS, 20))
end

-- Is this visit still inside its sprint? `visitState.sprintDone` latches on every exit,
-- so a visit handed to the polite pace never goes back. isSprinting is the pure answer for
-- readers (the panel polls read-only views, which may not end what they view);
-- sprintTick adds the anchor and the latch, and is called only from the pacing sites:
-- pagedTick's gate arm and governor sample, and bidWholeMarketDownload.
local function isSprinting(crawl)
    if not crawl or visitState.sprintDone then return false end
    if visitState.rowsRead >= sprintRows() then return false end
    local now = nowSeconds()
    return (now - (visitState.sprintStartedAt or now)) < sprintMaxSeconds()
end

local function sprintTick(crawl)
    if not crawl or visitState.sprintDone then return false end
    if visitState.rowsRead >= sprintRows() then return false end
    -- The frame clock, anchored on the first tick, so the window measures time spent
    -- sprinting rather than time parked at the auctioneer.
    local now = nowSeconds()
    local startedAt = visitState.sprintStartedAt or now
    visitState.sprintStartedAt = startedAt
    if (now - startedAt) >= sprintMaxSeconds() then
        visitState.sprintDone = true
        return false
    end
    return true
end

-- ── The sprint's clock stops for a step-aside ───────────────────────────────
--
-- Time parked for a foreign query is excluded by pushing the anchor forward. Gate refusals
-- still count: a sprint that cannot query spends no rows, so its clock must end it.
local function noteSprintPark(now)
    -- Only over a sprint that began and has not latched.
    if visitState.sprintParkedAt or visitState.sprintDone or not visitState.sprintStartedAt then
        return
    end
    visitState.sprintParkedAt = now
end

local function resumeSprintAfterPark(now)
    if not visitState.sprintParkedAt then return end
    local parked = now - visitState.sprintParkedAt
    visitState.sprintParkedAt = nil
    -- A backwards clock must not lengthen the window; a cleared anchor has nothing to push.
    if parked > 0 and visitState.sprintStartedAt then
        visitState.sprintStartedAt = visitState.sprintStartedAt + parked
    end
end

-- ── The gate patience clock stops for a step-aside too ──────────────────────
--
-- A park for a foreign query proves the slot was open for someone, so it is not a
-- refusal and is excluded the same way. Its own pair: the sprint pair stops once the
-- sprint latches, which is when patience starts to run.
local function noteGatePark(crawl, now)
    -- Only over a run that has begun; the marker must not outlive its run.
    if not crawl or crawl.gateParkedAt or not crawl.gateRefusedSince then return end
    crawl.gateParkedAt = now
end

local function resumeGateAfterPark(crawl, now)
    if not crawl or not crawl.gateParkedAt then return end
    local parked = now - crawl.gateParkedAt
    crawl.gateParkedAt = nil
    -- Defensive on both halves, as the sprint twin is.
    if parked > 0 and crawl.gateRefusedSince then
        crawl.gateRefusedSince = crawl.gateRefusedSince + parked
    end
end

-- How long the crawl waits for a whole-market download it bid for; a window, so
-- StoredBound (0 would retire the download the instant it was asked for).
local function getAllWaitSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_GETALL_WAIT, 180))
end

-- How long the crawl stands aside for a PLAYER-origin query. Zero here means the
-- player's own auction search never buys them an uninterrupted moment at the frame.
local function yieldSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_USER_YIELD, 10))
end

local function maxUserYields()
    return math.max(0, BBB.StoredBudget(BBB.SCAN_MAX_USER_YIELDS))
end

-- The age bound on the artifact a resume chain builds (its oldest page), shared by both
-- places that measure it; a 0 fallback would refuse every checkpoint.
local function resumeMaxSpan()
    return BBB.StoredBound(BBB.SCAN_RESUME_MAX_SPAN, 1800)
end

-- Scoped in a block for the main chunk's local ceiling.
local foreignParkDeadline
do
    -- The livelock ceiling on one step-aside episode. Zero would collapse parkDeadline's
    -- min to `now` and delete the first step aside.
    local function maxYieldDeferral()
        return math.max(0, BBB.StoredBound(BBB.SCAN_MAX_YIELD_DEFERRAL, 30))
    end

    -- The step-aside window clamped to its episode's ceiling; one function, because
    -- pagedTick's wait and its wake-up timer must agree.
    local function parkDeadline(now)
        return math.min(now + yieldSeconds(),
            (visitState.yieldEpisodeStart or now) + maxYieldDeferral())
    end

    -- The same window for an ADDON-origin query: shorter than the player's, never zero.
    local function addonYieldSeconds()
        return math.max(0, BBB.StoredBound(BBB.SCAN_ADDON_YIELD, 1.5))
    end

    -- The deadline by origin. The addon arm never moves a later deadline, so two scanners
    -- interleave rather than the faster starving the slower.
    foreignParkDeadline = function(now, byAddon, currentDeadline)
        if not byAddon then return parkDeadline(now) end
        if currentDeadline and currentDeadline > now then return currentDeadline end
        return now + addonYieldSeconds()
    end
end

-- Which side of the shared query slot a foreign call came from: "addon" only when a
-- folder under Interface\AddOns other than ours or Blizzard's is in the call chain and
-- Blizzard's UI is not; anything else is nil (the player). We never name an addon. The
-- capture excludes newlines, or it could swallow later frames. Scoped in a block.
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
            -- Our own frames are in every chain and say nothing about who called.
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

-- Does this query carry any filter a person could set? A sweep has none. Errs toward
-- filtered: a crawl within one category is treated as a person, at no cost to anyone.
local function queryIsFiltered(name, minLevel, maxLevel, isUsable, qualityIndex, filterData)
    if type(name) == "string" and name ~= "" then return true end
    if (tonumber(minLevel) or 0) > 0 then return true end
    if (tonumber(maxLevel) or 0) > 0 then return true end
    if isUsable then return true end
    if (tonumber(qualityIndex) or 0) > 0 then return true end
    -- An empty table is not a category selection (a bare crawl may pass `{}`); any other
    -- non-nil, non-table value is unrecognised and counts as filtered.
    if type(filterData) == "table" then
        if next(filterData) ~= nil then return true end
    elseif filterData ~= nil then
        return true
    end
    return false
end

-- The live call chain at a foreign query, or nil. pcall'd: debugstack is a debug facility
-- with no guaranteed presence, and this runs inside another addon's call.
local function foreignQueryStack()
    local trace = _G.debugstack
    if type(trace) ~= "function" then return nil end
    -- Skip this helper; twelve frames reach past the hook plumbing into the caller.
    local ok, stack = pcall(trace, 2, 12, 0)
    if ok then return stack end
    return nil
end

-- Per-session counts of foreign queries by classification: a local diagnostic, never
-- uploaded or rendered.
local scanYieldStats = { player = 0, addon = 0 }

function BBB:GetScanYieldStats()
    return { player = scanYieldStats.player, addon = scanYieldStats.addon }
end

-- The watchdog budget is a window of real time: unreadable is the shipped 30, never 0
-- (which would fire before any networked answer). An explicit 0 means "time out now".
local function responseTimeoutSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_RESPONSE_TIMEOUT, 30))
end

-- End the sweep in flight, wherever it ends: every field it carried goes with it (the
-- row pool and the readiness cursor included, so nothing a discarded sweep held stays
-- alive), and so do the crawl's suspended sprint clock and the sprint's frame watcher,
-- which only serve a live crawl. `stopReason` is the ending the visit record names.
-- Answers the sweep that ended, for the finisher that still reads its capture window
-- and type.
local function endSweep(stopReason)
    local ended = sweep
    sweep = idleSweep()
    visitState.sprintParkedAt = nil
    disarmSprintReadyEdge()
    if stopReason then noteVisit("stopReason", stopReason) end
    return ended
end

-- Drop every scrap of sweep state and invalidate all scheduled work: "the sweep is over",
-- expressed once.
local function abandonScan()
    -- The generation bump discards every scheduled turn: each closure re-checks the
    -- generation it captured and falls through as a no-op.
    scanGeneration = scanGeneration + 1
    endSweep()
    visitState.autoStartPending = false
    visitState.autoStartYieldUntil = 0
    visitState.autoStartTurnOwed = false
    -- No crawl, so no step-aside episode: an episode belongs to a crawl.
    visitState.yieldEpisodeStart = nil
    -- The retirement's commit describes the traversal this call just discarded.
    retiredCrawl = nil
    -- resumePoint is deliberately kept (the close settles, saving it, then abandons); the
    -- kill switch clears it. Notify last, once every field is settled.
    notifyScanState()
end

-- The scanner's profile section is read through BBB:ProfileTable("scanner"), which
-- answers nil for a corrupt section; each caller treats nil as unreadable, never "on".

-- ── Pacing: the player's tier, and the governor that scales it ──────────────
-- Three tiers scale the tunables above: workScale (the share of SCAN_ROWS_PER_TICK /
-- SCAN_WORK_BUDGET_MS a turn may spend), tickDelay (seconds between turns: the only knob
-- that hands the player whole frames) and pageScale (the inter-page interval). `fast` is
-- the unpaced baseline. `balanced` needs all three: a 50-row page fits in one turn on
-- every tier, so workScale alone never binds on the crawl.
local PACE_TIERS = {
    background = { workScale = 0.2, tickDelay = 0.05,  pageScale = 2.0 },
    balanced   = { workScale = 0.5, tickDelay = 0.016, pageScale = 1.5 },
    fast       = { workScale = 1.0, tickDelay = 0,     pageScale = 1.0 },
}
-- Slowest to fastest; `pairs` over PACE_TIERS has no order.
local PACE_ORDER = { "background", "balanced", "fast" }
-- What each tier means to the player. Literal (key, fallback) pairs at the resolver, so
-- both locale guards can read them; nil for an undescribed tier.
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

-- Scoped in a block for the main chunk's local ceiling.
local paceTier
do
    -- Never `fast`: an unreadable preference must not take the player's frames.
    local DEFAULT_PACE = "balanced"

    -- The tier in force and its name, corrupt-safe on both the section and the value.
    paceTier = function()
        local sc = BBB:ProfileTable("scanner")
        local name = sc and sc.pace
        if type(name) == "string" and PACE_TIERS[name] then
            return PACE_TIERS[name], name
        end
        return PACE_TIERS[DEFAULT_PACE], DEFAULT_PACE
    end
end

-- The governor's floor, clamped into (0, 1]: it is a divisor, and zero would make every
-- delay infinite while sweep.running stays held.
local function paceMinScale()
    local v = tonumber(BBB.SCAN_PACE_MIN_SCALE)
    if not v or v ~= v or v <= 0 then return 0.2 end
    if v > 1 then return 1 end
    return v
end

-- The client's frame rate, or nil when unreadable: feature-detected and pcall'd, and a
-- non-number, non-positive, NaN or infinite answer is no reading.
local function readFramerate()
    local f = _G.GetFramerate
    if type(f) ~= "function" then return nil end
    local ok, fps = pcall(f)
    if not ok or type(fps) ~= "number" then return nil end
    if fps ~= fps or fps <= 0 or fps == math.huge then return nil end
    return fps
end

-- Scoped in a block for the main chunk's local ceiling.
local samplePace
do
    -- The share of the pre-sweep baseline below which a reading counts as the sweep
    -- costing frames, clamped into [0, 1]; zero or unreadable disables the relative rule.
    local function paceDropRatio()
        local v = tonumber(BBB.SCAN_PACE_DROP_RATIO)
        if not v or v ~= v or v <= 0 then return 0 end
        if v > 1 then return 1 end
        return v
    end

    -- One step at most a turn: multiplicative down, additive up. Back off below
    -- SCAN_PACE_MIN_FPS or the baseline ratio; an unreadable framerate leaves it inert.
    samplePace = function()
        local fps = readFramerate()
        if not fps then return end
        local floorScale = paceMinScale()
        local dropped = paceBaseline and fps < paceBaseline * paceDropRatio()
        -- The shipped floor, not 0: an unreadable floor would delete the backstop.
        if dropped or fps < (BBB.StoredBound(BBB.SCAN_PACE_MIN_FPS, 30)) then
            paceScale = math.max(floorScale, paceScale * 0.5)
        elseif fps > (BBB.StoredBound(BBB.SCAN_PACE_GOOD_FPS, math.huge)) then
            paceScale = math.min(1, paceScale + 0.1)
        end
    end
end

-- The row ceiling and millisecond budget one work turn may spend. Rows floor at 1, or a
-- scaled-down turn would never finish.
local function paceWorkBudget()
    local tier = paceTier()
    local scale = tier.workScale * paceScale
    -- The shipped 500 when unreadable, not 1, which would defeat the ceiling.
    local rows = math.max(1,
        floor(BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500) * scale))
    -- The shipped budget, not 0: zero means no wall-clock bound on the turn at all.
    local ms = math.max(0, (BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)) * scale)
    return rows, ms
end

-- Seconds between work turns: zero only on `fast` (see PACE_TIERS).
local function paceTickDelay()
    local base = math.max(0, tonumber(paceTier().tickDelay) or 0)
    if base <= 0 then return 0 end
    -- The shipped ceiling, not 0, which would drive every tier's delay to zero.
    local maxDelay = math.max(0, BBB.StoredBound(BBB.SCAN_PACE_MAX_DELAY, 0.25))
    return math.min(maxDelay, base / math.max(paceScale, paceMinScale()))
end

-- Scoped in a block for the main chunk's local ceiling.
local crawlPageInterval
do
    -- Would this listing at `perPage` seconds a page outrun a plausible visit? False on
    -- any missing evidence, so the stretch stands unless the listing is shown too large.
    local function listingOutrunsTheTier(crawl, perPage)
        local total = tonumber(crawl and crawl.listingsTotal)
        if not total or total <= 0 then return false end
        if not perPage or perPage <= 0 then return false end
        local budget = math.max(0, BBB.StoredBound(BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS, 600))
        if budget <= 0 then return false end
        -- Pages, not rows: the interval is charged once per page query.
        local pages = math.ceil(total / pageRowLimit())
        return (pages * perPage) > budget
    end

    -- The paced inter-page interval (via crawlPageInterval only; recovery chains use the
    -- raw intervalSeconds()). Never faster than SCAN_PAGE_INTERVAL, the polite floor.
    local function pageIntervalSeconds(crawl)
        local base = intervalSeconds()
        if base <= 0 then return 0 end -- a test (or a knob) that asked for no spacing
        local tierStretch = math.max(1, tonumber(paceTier().pageScale) or 1)
        -- A listing this tier cannot walk in a plausible visit gives up the tier's
        -- stretch, never the governor's (the client losing frames).
        if listingOutrunsTheTier(crawl, base * tierStretch) then tierStretch = 1 end
        local stretch = tierStretch / math.max(paceScale, paceMinScale())
        -- The shipped 4 when unreadable, not 1, or every tier's stretch collapses to
        -- `fast`; an explicit 0 still means no stretch.
        local cap = math.max(1, BBB.StoredBound(BBB.SCAN_PACE_MAX_PAGE_STRETCH, 4))
        if stretch > cap then stretch = cap end
        if stretch < 1 then stretch = 1 end
        return base * stretch
    end

    -- The spacing before this crawl's next page query: none in the sprint, else paced.
    -- One function, so the gate, the reschedules and the readout agree.
    crawlPageInterval = function(crawl)
        -- The pure reader: waitingReason is read-only (see isSprinting).
        if isSprinting(crawl) then return 0 end
        return pageIntervalSeconds(crawl)
    end
end

-- The pace tier in force; a method so Core can feature-detect it rather than copy the
-- tier names.
function BBB:GetScanPace()
    local _, name = paceTier()
    return name
end

-- The tier names, slowest first, as a fresh array.
function BBB:GetScanPaceNames()
    local names = {}
    for i = 1, #PACE_ORDER do names[i] = PACE_ORDER[i] end
    return names
end

-- Each tier with its meaning as `{ name, meaning }`, slowest first, in fresh tables;
-- the meaning is nil for an undescribed tier.
function BBB:GetScanPaceOptions()
    local options = {}
    for i = 1, #PACE_ORDER do
        local name = PACE_ORDER[i]
        options[i] = { name, paceMeaning(name) }
    end
    return options
end

-- Answers whether the name was a tier; false too when the preference table is
-- unreadable, so the slash handler falls through rather than confirming a change.
function BBB:SetScanPace(name)
    if type(name) ~= "string" or not PACE_TIERS[name] then return false end
    local sc = BBB:ProfileTable("scanner")
    if not sc then return false end
    sc.pace = name
    -- A new tier starts without the old tier's accumulated backoff.
    paceScale = 1
    return true
end

-- ── Resume checkpoint: the cursor a parked crawl leaves behind ──────────────
-- The export key this client may write under now, or nil (StoreExport's fail-closed
-- reads), so a checkpoint only ever matches the market it came from.
local function resumeIdentity()
    local region = BBB:GetUploadRegionKey()
    if not region then return nil end
    if not BBB:GetUploadRealmName() then return nil end
    -- Classic houses are faction-split; Neutral is no faction a cursor can belong to.
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    return region .. "/" .. BBB:GetRealmKey()
end

-- The one named door for dropping the checkpoint (the deprecated-script kill switch).
function BBB:ClearScanResume()
    resumePoint = nil
end

-- A complete export for this realm key landed, so a checkpoint for it describes a prefix
-- of a market since walked end to end: drop it.
local function clearResumeForCompletedKey()
    if not resumePoint then return end
    local key = resumeIdentity()
    if key and resumePoint.key == key then resumePoint = nil end
end

-- The epoch a checkpoint must match: the consent generation, "standalone" on an install
-- without the app, nil otherwise, so a cursor never crosses a mode change.
local function resumeEpoch()
    local generation = BBB:CollectionGeneration()
    if generation then return generation end
    if BBB.IsStandalone and BBB:IsStandalone() then return "standalone" end
    return nil
end

-- Park the crawl's cursor for the next visit, after StoreExport banked its rows; its
-- sweep's capture window began at `startedAt`. Fails closed (no clock, identity, epoch or
-- pages; a row-capped crawl). Returns whether a cursor was written: what a surface may
-- promise, unlike the finisher's `resumable` request.
local function saveResumePoint(crawl, startedAt)
    if not crawl then return false end
    local rows = crawl.rows
    if type(rows) ~= "table" then return false end
    local pagesSeen = crawl.pagesSeen or 0
    if #rows == 0 and pagesSeen == 0 then return false end -- nothing to carry on from
    -- scanMaxRows(), the cap the sweep itself uses; a raw `or 0` read would refuse all.
    if #rows >= scanMaxRows() then return false end
    local now = BBB:ServerNow()
    if not now then return false end
    local key = resumeIdentity()
    if not key then return false end
    -- Nil when the desktop revoked or never granted collection on an install it wrote
    -- to: a cursor must never outlive its grant.
    local generation = resumeEpoch()
    if not generation then return false end
    resumePoint = {
        key = key,
        -- Which house the pages came from ("faction", or nil for one that could not be
        -- told): the key alone does not say, and a goblin house reads under it too.
        houseKind = crawl.houseKind,
        gameVersion = BBB:GetGameVersion(),
        collectionGeneration = generation,
        -- The page not yet banked: the first to ask for on the way back in.
        page = crawl.page,
        -- The banked page travels with the cursor: framePage outlives a crawl, and
        -- frameIsBanked needs this to refuse the checkpoint's last page if still shown.
        bankedPage = crawl.bankedPage,
        seen = crawl.seen or 0,
        -- The crawl's own array, taken over rather than copied (the envelope holds a
        -- flattened copy, and the resumed crawl is its only owner), and the packer that
        -- mirrors it.
        rows = rows,
        packer = crawl.packer,
        uniqueIds = crawl.uniqueIds,
        uniqueCount = crawl.uniqueCount or 0,
        -- The scan-fresh price map, by reference like uniqueIds, so it keeps describing
        -- the rows carried forward.
        priceMap = crawl.priceMap,
        pagesSeen = pagesSeen,
        listingsTotal = crawl.listingsTotal,
        totalMoved = crawl.totalMoved and true or false,
        -- The page size measured from the first banked page, carried with the pages it
        -- protects (the oversized-frame bound).
        pageBatchSeen = crawl.pageBatchSeen,
        -- The proven-hole vetoes travel with the pages that earned them, or a resumed
        -- sweep could evict a larger export on a walk known to have a gap.
        frameTaken = crawl.frameTaken and true or false,
        forced = crawl.forced and true or false,
        -- And what the banked pages held, so a resumed crawl still recognises a repeat.
        pageDigests = crawl.pageDigests,
        restarts = crawl.restarts or 0,
        -- The original capture-window start, the consent lower bound for the whole
        -- crawl; nil only without a server clock.
        scanStartedAt = startedAt,
        savedAt = now,
        resumes = crawl.resumes or 0,
    }
    return true
end

-- Hydrate `crawl` from the checkpoint when it is still the same market, client and grant,
-- and recent enough. Returns whether it resumed; a failing checkpoint is discarded whole.
local function restoreResumePoint(crawl)
    local point = resumePoint
    if type(point) ~= "table" then return false end
    resumePoint = nil -- taken or dropped; either way it is not offered twice
    local key = resumeIdentity()
    if not key or point.key ~= key then return false end
    -- The same house kind on both sides, so a house that cannot be told never continues
    -- a faction house's pages, nor a faction house an untold one's.
    if point.houseKind ~= crawl.houseKind then return false end
    if point.gameVersion ~= BBB:GetGameVersion() then return false end
    local generation = resumeEpoch()
    if not generation or point.collectionGeneration ~= generation then return false end
    local now = BBB:ServerNow()
    -- Record fields have no fallback: unreadable refuses the cursor. resumePoint is
    -- in-session state, never stored input, so `point.resumes or 0` is acceptable.
    local savedAt = tonumber(point.savedAt)
    if not now or not savedAt then return false end
    local age = now - savedAt
    -- A negative age is a stamp from the future. The hop bound falls back to the shipped
    -- default (0 would refuse all); the resume budget is a consumable (StoredBudget).
    if age < 0 or age > BBB.StoredBound(BBB.SCAN_RESUME_MAX_AGE, 900) then
        return false
    end
    if (tonumber(point.resumes) or 0) >= (BBB.StoredBudget(BBB.SCAN_MAX_RESUMES)) then
        return false
    end
    -- The span as well as the hop: savedAt is re-stamped at every park, so hops multiply.
    -- An unverifiable span (no readable window start) is refused.
    local startedAt = tonumber(point.scanStartedAt)
    if not startedAt then return false end
    local span = now - startedAt
    if span < 0 or span > resumeMaxSpan() then return false end
    local rows = point.rows
    if type(rows) ~= "table" then return false end
    local pagesSeen = tonumber(point.pagesSeen) or 0
    if #rows == 0 and pagesSeen == 0 then return false end
    -- The restore half of saveResumePoint's cap guard.
    if #rows >= scanMaxRows() then return false end
    local page = tonumber(point.page)
    if not page or page < 0 then return false end

    crawl.page = page
    -- Nil means "banked nothing", which frameIsBanked reads as "do not retract"; an
    -- unreadable value degrades to that.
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
    -- The hole vetoes come back with the rows they describe, so a resume cannot launder
    -- a fragment into an eviction; a restart clears them.
    crawl.frameTaken = point.frameTaken and true or false
    crawl.forced = point.forced and true or false
    crawl.pageDigests = type(point.pageDigests) == "table" and point.pageDigests or nil
    crawl.restarts = tonumber(point.restarts) or 0
    -- Carried so a later park re-saves the incremented count and the chain stays bounded.
    crawl.resumes = (tonumber(point.resumes) or 0) + 1
    crawl.resumed = true
    -- Baselines every "did this visit read anything" question is asked against:
    -- hydration makes these counts non-zero before this visit reads a page.
    -- GetScanProgress keeps the cumulative `seen`.
    crawl.resumedPagesSeen = pagesSeen
    crawl.resumedRows = #rows
    crawl.resumedSeen = crawl.seen
    -- Pages read either side of a gap the market could move across: the sweep may cover
    -- the listing but never claim one snapshot (sweptWholeListing).
    crawl.stitched = true
    sweep.startedAt = startedAt
    return true
end

-- A pending page-recheck timer is stale: free the single-chain guard and retire the
-- sequence, so the stale timer cannot later free a guard a newer chain owns.
local function releasePageRecheck(crawl)
    if not crawl then return end
    crawl.recheckSeq = (crawl.recheckSeq or 0) + 1
    crawl.recheckScheduled = false
end

-- Record the advertised total and whether it moved: pages are positional slices of one
-- listing with no auction id, so a moving total is the only sign stitched pages drifted.
-- A nil total is unreadable, not zero: keep the last readable value.
local function recordListingTotal(crawl, total)
    total = tonumber(total)
    if not total then return end
    if crawl.listingsTotal and total ~= crawl.listingsTotal then
        crawl.totalMoved = true
    end
    crawl.listingsTotal = total
    if crawl.listingsTotal then noteVisit("listingsTotal", crawl.listingsTotal) end
end

-- Did the raw row count reach a usable advertised total, no veto applied? "seen >= 0" is
-- vacuously true, so the empty-listing case needs a sweep that captured nothing.
local function reachedListingEnd(crawl)
    local total = crawl.listingsTotal
    if not total then return false end
    if total == 0 then return #crawl.rows == 0 end
    return crawl.seen >= total
end

-- Did this sweep reach the end of the listing? The retention question (StoreExport's
-- keep-better guard): blind to drift, since drifted pages still cover the market, but not
-- to a proven hole (`frameTaken`, `forced`), which lets the arithmetic reach the total a
-- page early. A take alone gets a shorter window (takenFrameAlone).
local function walkedWholeListing(crawl)
    if crawl.frameTaken then return false end
    if crawl.forced then return false end
    return reachedListingEnd(crawl)
end

-- Is a taken frame the only thing between this sweep and a walk? It decides only which
-- keep-better window StoreExport uses; `forced` disqualifies it. The caller conjoins it
-- with its own end test, so a give-up never borrows the shorter window.
local function takenFrameAlone(crawl)
    if not crawl.frameTaken then return false end
    if crawl.forced then return false end
    return reachedListingEnd(crawl)
end

-- May this sweep claim one whole listing? The wire question, stricter than
-- walkedWholeListing (whose vetoes it inherits): a moved total, or a resumed (stitched)
-- sweep, is not one snapshot (totalMoved compares counts, blind across a resume gap). An
-- observed empty market is exempt.
local function sweptWholeListing(crawl)
    if crawl.stitched then return false end
    if not walkedWholeListing(crawl) then return false end
    if crawl.listingsTotal == 0 then return true end
    return not crawl.totalMoved
end

-- Scoped in a block for the main chunk's local ceiling.
local frameFingerprint
do
    -- Cheap identity of one browse row from immutable cells only: a bid or a time-left
    -- band ticking over must not make a re-fired previous page look replaced.
    local function rowIdentity(i)
        local _, _, count, _, _, _, _, minBid, _, buyout, _, _, _, _, _, _, itemId =
            GetAuctionItemInfo("list", i)
        return table.concat({ tostring(itemId), tostring(count), tostring(minBid),
            tostring(buyout) }, "|")
    end

    -- The frame's (batch, total) plus its first and last row; a homogeneous run across a
    -- page boundary can still defeat it (hence SCAN_FRAME_RECHECKS). Nil for an empty frame.
    frameFingerprint = function()
        local batch, total = auctionItemCounts("list")
        batch = tonumber(batch) or 0
        if batch <= 0 then return nil end
        return table.concat({ tostring(batch), tostring(total),
            rowIdentity(1), rowIdentity(batch) }, "#")
    end
end

-- Does this page's work repeat a page the crawl already banked? Then the frame it read
-- was another query's answer (one the hook never saw) or the listing shifted by a whole
-- page; either way its rows are already in the export. A page that does not repeat is
-- recorded as banked. Pages are compared by what they emitted, order-blind, so only a
-- run of identical listings filling two whole pages reads as a repeat it is not, the same
-- trade the frame correlation makes. Scoped in a block for the main chunk's local ceiling.
local pageRepeatsABankedPage
do
    -- A prime below 2^26, so a square stays below 2^52 and every step is exact in a double.
    local DIGEST_MOD = 67108859

    -- Non-linear, or the page sums would read only each column's total.
    local function mix(h, v)
        h = (h + (tonumber(v) or 0)) % DIGEST_MOD
        return (h * h + 40503) % DIGEST_MOD
    end

    local function pageDigest(work)
        local a, b = 0, 0
        for i = 1, #work.rows do
            local row = work.rows[i]
            -- The immutable cells: itemId, quantity, unit buyout, minimum bid.
            local h = mix(mix(mix(mix(17, row[1]), row[2]), row[3]), row[4])
            a = (a + h) % DIGEST_MOD
            b = (b + mix(h, 31)) % DIGEST_MOD
        end
        return table.concat({ tostring(work.pageRowCount or 0), tostring(#work.rows),
            tostring(a), tostring(b) }, ":")
    end

    pageRepeatsABankedPage = function(crawl, work)
        -- A page that emitted nothing has nothing to bank twice.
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

-- The frame still reads exactly as at this page's query, so it is not our answer: the
-- event re-fired over the page already there.
local function frameIsPreQuery(crawl)
    return crawl.preFrame ~= nil and frameFingerprint() == crawl.preFrame
end

-- Is the frame a take door is about to take the page already banked? From tracked state
-- alone (`framePage` against `bankedPage`); a crawl that banked nothing answers false. A
-- mass-posted run can make a moved frame answer true; under-reporting it is the lesser error.
local function frameIsBanked(crawl)
    return crawl.bankedPage ~= nil and framePage == crawl.bankedPage
end

-- Is the frame still the one a take door decided to retract, for the same page? Re-asked
-- because recovery rebuilds the work table, and frameIsBanked alone would also retract the
-- genuine page; the carried fingerprint tells them apart. Cleared at each new round trip.
local function frameIsRetracted(crawl)
    return crawl.retractFrame ~= nil
        and crawl.retractPage == crawl.page
        and frameFingerprint() == crawl.retractFrame
end

local function frameRechecks()
    return BBB.StoredBound(BBB.SCAN_FRAME_RECHECKS, 3)
end

-- Is the frame wider than a page can hold? Then it is the whole-market download landing
-- late, which taken as a page would append a duplicated market. Asked for both doors
-- (admitPageFrame), where no extraction is running. The bound is the client's page size
-- or the widest page seen; it stands down until the crawl holds a page (its own or a
-- checkpoint's).
local function frameIsWiderThanAPage(crawl, batch)
    if not (crawl.pageBatchSeen or (crawl.pagesSeen or 0) > 0) then return false end
    return (tonumber(batch) or 0) > math.max(crawl.pageBatchSeen or 0, pageRowLimit())
end

-- A whole-market frame that came back after the wait ended (does SCAN_GETALL_WAIT fit this
-- realm?), recorded only when this visit bid, so another addon's getAll is not filed as ours.
local function noteLateWholeMarketFrame(batch)
    local record = visitLog()
    if visitState.downloadSpent and record and record.getAllIssuedAt then
        noteVisit("getAllLateAt", BBB:ServerNow())
        noteVisit("getAllLateBatch", tonumber(batch) or 0)
    end
end

-- The one admission decision for the frame a page query is answered in, asked by both
-- doors into the round trip: "event" (OnPagedListUpdate, the client's list update) and
-- "timer" (pagedPageRecheck, which reads the same frame with no event). Each charges its
-- own budget here: the event door its page events, the timer door its frame-wait and
-- resolution turns. Verdicts: "refuse-wide" (a late whole-market frame, never a page),
-- "wait" (the frame from before our query), "give-up" (that door's budget is spent),
-- "take" (our page) and "retracted" (the banked page again: extracted, then dropped).
-- `numBatch` is the frame's batch; the width rule is asked only with no extraction running.
local function admitPageFrame(crawl, numBatch, door)
    local timer = door == "timer"
    local pageBudget = timer and BBB.StoredBound(BBB.SCAN_MAX_PAGE_RECHECKS, 40)
    if not sweep.work and frameIsWiderThanAPage(crawl, numBatch) then
        noteLateWholeMarketFrame(numBatch)
        -- The event door refuses without charging: the timer door is the recheck chain
        -- itself, so it polls on the frame-wait budget rather than stopping.
        if not timer then return "refuse-wide" end
        crawl.frameWaitChecks = (crawl.frameWaitChecks or 0) + 1
        return crawl.frameWaitChecks >= pageBudget and "give-up" or "refuse-wide"
    end
    if not frameIsPreQuery(crawl) then
        -- Our answer, or a rebegin after the probe stalled on an unresolved row: the
        -- retraction is re-asked from the crawl, and the timer turn spends the
        -- resolution budget.
        if timer then crawl.resolutionChecks = (crawl.resolutionChecks or 0) + 1 end
        return frameIsRetracted(crawl) and "retracted" or "take"
    end
    -- One bounded window whatever the frame's provenance (SCAN_FRAME_RECHECKS).
    crawl.frameChecks = (crawl.frameChecks or 0) + 1
    if timer then crawl.frameWaitChecks = (crawl.frameWaitChecks or 0) + 1 end
    if crawl.frameChecks >= frameRechecks() then
        -- The take is about the rows, not evidence about the sweep: sweptWholeListing
        -- refuses the wire label. The retraction is carried on the crawl, since the work
        -- table does not survive a readiness stall (frameIsRetracted).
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

-- Arm the correlation snapshot for the page about to be asked for, at both query sites
-- (page 0 is where a leftover filtered browse lives), only when the frame holds another
-- page. frameChecks is reset only here, where a snapshot is armed.
local function armPreFrame(crawl)
    crawl.preFrame = nil
    -- A query is going out, so no earlier retract decision describes what comes back.
    crawl.retractPage, crawl.retractFrame = nil, nil
    if framePage ~= crawl.page then
        crawl.frameChecks = 0
        crawl.preFrame = frameFingerprint()
    end
end

-- Which auction house does this realm run? The legacy globals stay exported on a client
-- running the modern house, so presence proves nothing, and a legacy query there answers
-- nothing and shows the player a modal on every visit.

-- WoW Forever, from the version slug: its WOW_PROJECT_ID may read MAINLINE. pcall'd,
-- since /bbb scan reaches this unwrapped. `orRetail` also answers Retail, the other
-- edition that ships only the modern house.
local function foreverClient(orRetail)
    local f = BBB.GetGameVersion
    if type(f) ~= "function" then return false end
    local ok, version = pcall(f, BBB)
    return ok and (version == "forever" or (orRetail == true and version == "retail"))
end

-- Whether this client's lane is the replicate lane, as ReplicateScan's
-- replicateLaneSupported decides; where that file is not loaded, the Forever reading.
local function replicateLane()
    local f = BBB.ReplicateLaneSupported
    if type(f) ~= "function" then return foreverClient() end
    local ok, supported = pcall(f, BBB)
    return ok and supported == true
end

-- Whether the legacy auction house is this client's. Forever and Retail are refused
-- first: an absent IsUsingLegacyAuctionClient means "legacy only" on an old Classic build
-- but "modern only" on both (ReplicateScan.lua owns their lane).
local function legacyAuctionClient()
    if foreverClient(true) then return false end
    if auctionScriptDeprecated then return false end
    local f = _G.IsUsingLegacyAuctionClient
    if type(f) ~= "function" then return true end
    local ok, legacy = pcall(f)
    if not ok then return true end
    return legacy and true or false
end

-- For /bbb status and the other refusal surfaces: is there a scan lane at all, legacy or
-- replicate? A method so Core can feature-detect it on TOCs that do not load this file.
function BBB:IsAuctionHouseScannable()
    return legacyAuctionClient() or replicateLane()
end

-- ── A neutral house is a market of its own ──────────────────────────────────
--
-- Booty Bay, Gadgetzan and Everlook run a cross-faction house with no honest
-- `<Realm>-<playerFaction>` key, so the lane stands down there. The reading: a deposit
-- rate of 25 (5 at a faction house) and an auctioneer not of the player's faction. Only a
-- positive reading stands down. Scoped in a block for the main chunk's local ceiling.
-- WoW Forever publishes no deposit rate, so there the reading is the auctioneer's own
-- faction: the player's is "faction"; neither faction is "neutral" only beside a goblin
-- auctioneer's NPC id or one of the three zones (docs/game-versions.md names the ids).
-- Anything else there is a house the lanes cannot name, where they stand down once this
-- install has read a faction house on the running build (IsUnidentifiedAuctionHouse).
local readAuctionHouseKind
do
    local FACTION_HOUSE_DEPOSIT_RATE = 5
    local NEUTRAL_HOUSE_DEPOSIT_RATE = 25
    -- Read-only: the values sit on `__index`, so a write to the shared set raises.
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
    -- Two steps, as ReplicateScan's houseCall: indexing an absent namespace raises.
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
        -- By edition first: a deposit-rate global on Forever is another addon's, and
        -- Retail's houses are one cross-faction market per realm, so none stands down.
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

-- ── The proof that this client names a faction auctioneer ───────────────────
--
-- WoW Forever's faction reading rests on UnitFactionGroup("npc") answering the player's own
-- side, which a client build can change, and that edition's price feed is these scans. So
-- the lanes stand down at a house they cannot name only on an install that has itself read
-- a faction house on the build now running (scanner.factionReadBuild, the build string).
local noteFactionRead
do
    -- GetBuildInfo's second return as a plain string in the shape a client answers
    -- ("71037"), or nil.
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
    -- Through GlobalTable, guarded: a saved scalar in the section's place must not raise.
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
    -- True only on WoW Forever where the recorded build is the one running now.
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

-- An opening this file did not hear on WoW Forever (it was wired after the house opened, or
-- the house stayed open across a /reload) but the lane sees (shared.houseSeenNow) is read
-- now, once, as OnAuctionHouseShow reads one: the auctioneer is the "npc" unit while it is
-- open. Never off WoW Forever, where an unheard opening keeps its meaning, and never from
-- IsAuctionHouseOpen, which houseSeenNow asks.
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

-- Whether the open auction house is neutral by the positive reading above; false for a
-- faction house, an unreadable one, or none. For the surfaces that explain the stand-down.
function BBB:IsNeutralAuctionHouse()
    adoptUnheardOpening()
    return visitState.ahOpen == true and visitState.houseKind == "neutral"
end

-- Whether the open auction house is one WoW Forever's scan lanes stand down at: a house is
-- open (an opening this file did not hear is read first, adoptUnheardOpening), the reading
-- above names neither the player's faction's house nor a goblin house, and this install has
-- proven it can read a faction house. The one definition the lane, the Scan tab and
-- /bbb status all ask. False on every other client (Retail reads no house by design; the
-- Classic editions scan a house their deposit rate cannot name) and with no house open.
function BBB:IsUnidentifiedAuctionHouse()
    adoptUnheardOpening()
    if visitState.ahOpen ~= true or not foreverClient() then return false end
    local kind = visitState.houseKind
    if kind == "faction" or kind == "neutral" then return false end
    return BBB:FactionHouseReadProven()
end

-- The open house's kind ("faction", "neutral", or nil for none open or one that cannot
-- be told), for ReplicateScan.lua, which holds a visit to the house its request went to.
function shared.houseKind()
    adoptUnheardOpening()
    return visitState.ahOpen == true and visitState.houseKind or nil
end

-- The same reading for /bbb probe's auction lines.
function BBB:AuctionHouseKind()
    return shared.houseKind()
end

-- The client's AUCTION_HOUSE_SCRIPT_DEPRECATED answer alone, without legacyAuctionClient's
-- crawl fallbacks, for Constants.lua's generation ladder.
function BBB:AuctionScriptDeprecated()
    return auctionScriptDeprecated
end

-- The containment every turn runs in: a raise in a timer closure or an OnUpdate script
-- would wedge the sweep or reach the client. A failed turn salvages, then abandons.
local function runGuarded(fn)
    local wasManual = scanIsManual
    -- Only a turn that had a sweep in flight may write a failure verdict (the
    -- automatic-start retry runs with none). Read before the turn: abandonScan clears it.
    local wasRunning = sweep.running
    if pcall(fn) then return end
    -- The sweep died: salvage before abandonScan drops the rows.
    local salvaged = wasRunning and salvageFailedSweep()
    abandonScan()
    -- The chat line needs a sweep that was running, manual, and not yet reported:
    -- scanIsManual outlives its sweep, and the salvage may have said how it ended.
    if wasRunning and wasManual and not salvaged then
        BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."))
    end
end

-- The timer half, and the one place this file schedules anything. Without C_Timer.After
-- a turn runs inline through a FIFO trampoline (delays are lost, so a watchdog ends the
-- visit). Both copies of a turn share a one-shot latch, since a raise out of After does
-- not prove it was not queued. Scoped in a block.
local scheduleGuarded
do
    -- Turns one inline drain runs before giving up. Not a tunable: it bounds a degraded
    -- mode, and a lever could only lengthen a livelock.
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
        -- The cap was reached: drop the queue and end the sweep through runGuarded, with
        -- the flag down first because the ending may schedule.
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

-- Every AH query we issue goes through here so the foreign-query hook ignores it. The
-- flag clears under pcall: a raise skips the post-hook, and a latched flag would class
-- every later player query as ours. Returns whether the query went out.
local function selfQuery(...)
    if not _G.QueryAuctionItems then return false end
    selfQueryInFlight = true
    -- The addon-wide self-query marker (AHCoordinator.lua declares and reads it), raised
    -- and lowered in the same protected span.
    BBB.AH_SELF_QUERY_DEPTH = (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) + 1
    local issued = pcall(QueryAuctionItems, ...)
    BBB.AH_SELF_QUERY_DEPTH = math.max(0, (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 1) - 1)
    selfQueryInFlight = false
    -- The crawl's owed turn is settled here, where a query of ours actually leaves (see
    -- turnOwed in OnForeignAuctionQuery).
    if issued then
        if sweep.crawl then sweep.crawl.turnOwed = false end
        visitState.autoStartTurnOwed = false
    end
    return issued
end

-- Forward declarations (mutually referenced below).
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

-- The download this crawl bid for is invalidated (a foreign query filled its frame).
-- Clears the wait only; the caller schedules and reports.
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
    -- Retire the poll chain's guard with its chain, not by the caller's generation bump.
    sweep.readinessRecheckScheduled = false
    -- The sweep is a crawl again, and the envelope it eventually writes must say so.
    sweep.scanType = "partial"
    return true
end

-- The download did not arrive: hand the listing back to the parked crawl at its cursor
-- and the polite pace. Returns whether it unparked. No generation bump, which would
-- cancel the tick scheduled here.
local function unparkCrawlAfterDownload(outcome)
    local crawl = sweep.crawl
    if not crawl or not crawl.awaitingDownload then return false end
    crawl.awaitingDownload = nil
    visitState.sprintDone = true
    noteVisit("getAllOutcome", outcome)
    noteVisit("getAllEndedAt", BBB:ServerNow())
    -- A crawl again, in the same sweep (the response watchdog, the one caller, runs only
    -- in one): the envelope it eventually writes must say so.
    sweep.scanType = "partial"
    sweep.region = sweep.region or crawl.region
    sweep.work = nil
    sweep.readinessEvents = 0
    sweep.refusedFrames = 0
    sweep.bidBatch, sweep.bidTotal = nil, nil
    sweep.readinessRecheckScheduled = false
    sweep.readinessResume = nil
    sweep.rowPool = nil
    -- The download's query was the last sent, so the next page waits the interval.
    crawl.lastQueryAt = nowSeconds()
    -- Nothing is ours until pagedTick queries again.
    crawl.parked = true
    releasePageRecheck(crawl)
    schedulePagedTick(scanGeneration, crawlPageInterval(crawl))
    -- Manual only, like every mid-sweep line.
    if scanIsManual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_GETALL_FALLBACK",
            "The full download read nothing; reading the auction house page by page instead."))
    end
    notifyScanState()
    return true
end

--- The scan-fresh snapshot rebuilt from the stores on disk, at a login where no sweep may run
--- and InitScanner is not wired (Core.lua WireVersionGatedCollectors).
function BBB:RebuildScanSnapshotFromDisk()
    shared.rebuildScanPricesAtEnable()
end

function BBB:InitScanner()
    -- The replicate lane is wired first: on its clients it is the only lane, and a raise
    -- below (RegisterEvent raises on an unknown event) must not cost it. Same gate and
    -- store as this lane, so both open and close together.
    if type(self.InitReplicateScan) == "function" then
        pcall(self.InitReplicateScan, self)
    end
    -- Observe queries we did not issue so the crawl can step aside for the player. Before
    -- any registration, so a later raise never leaves the scanner wired without this
    -- integrity defence; the flag latches only after a successful install.
    if not scannerHookInstalled and _G.hooksecurefunc
        and type(_G.QueryAuctionItems) == "function" then
        -- pcall'd, or a raise reaches the caller's QueryAuctionItems frame. Every filter is
        -- forwarded (queryIsFiltered), and getAll; page and exactMatch are not.
        hooksecurefunc("QueryAuctionItems", function(
            queryName, minLevel, maxLevel, _page, isUsable, qualityIndex,
            getAll, _exactMatch, filterData)
            pcall(BBB.OnForeignAuctionQuery, BBB,
                queryName, minLevel, maxLevel, isUsable, qualityIndex, filterData, getAll)
        end)
        scannerHookInstalled = true
    end
    -- Repair oversized legacy stores before the next SavedVariables flush.
    self:PruneExports()
    -- Then price from what survived the prune (OnEnable runs at PLAYER_LOGIN, the first
    -- point the realm can be named).
    shared.rebuildScanPricesAtEnable()
    -- AUCTION_HOUSE_SHOW is fanned out via Collectors (OwnedAuctions listens too).
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnAuctionHouseShow")
    -- The close too (the Tasks view listens), at -10: ahead of every other listener,
    -- which then reads the settled sweep and IsAuctionHouseOpen() == false.
    self:AddEventListener("AUCTION_HOUSE_CLOSED", "OnAuctionHouseClosed", -10)
    -- Our own frame for AUCTION_ITEM_LIST_UPDATE, not AceEvent's shared one: an addon that
    -- unregisters the event during its own scan then affects us alone, detectably
    -- ("listing-contended"). We never re-register on a timer.
    if not listUpdateFrame and type(_G.CreateFrame) == "function" then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if ok and type(frame) == "table" and type(frame.RegisterEvent) == "function"
            and type(frame.SetScript) == "function"
        then
            -- Through runGuarded: a raw OnEvent script runs in the client's frame loop,
            -- so a raise would escape this addon.
            frame:SetScript("OnEvent", function()
                runGuarded(function()
                    BBB:OnAuctionListUpdate("AUCTION_ITEM_LIST_UPDATE")
                end)
            end)
            -- Protected: RegisterEvent raises on an event the client does not publish
            -- (Forever's UI), which would skip the registrations below.
            if pcall(frame.RegisterEvent, frame, "AUCTION_ITEM_LIST_UPDATE") then
                listUpdateFrame = frame
            end
        end
    end
    -- The fallback for a client with no usable CreateFrame, never both; protected for
    -- the same reason.
    if not listUpdateFrame then
        pcall(self.RegisterEvent, self,
            "AUCTION_ITEM_LIST_UPDATE", "OnAuctionListUpdate")
    end
    -- Through the fan-out, never RegisterEvent: AceEvent binds one handler per event,
    -- and Gold and Inventory flush on logout too.
    self:AddEventListener("PLAYER_LOGOUT", "OnPlayerLogout")
    -- The client's own signal that this realm does not run the legacy auction script.
    -- Protected like the list event: a client that does not publish it costs only it.
    pcall(self.RegisterEvent, self, "AUCTION_HOUSE_SCRIPT_DEPRECATED",
        "OnAuctionHouseScriptDeprecated")
end

-- The client called a legacy auction call deprecated here: stop the sweep and never
-- re-arm this session, so one modal cannot become one per visit.
function BBB:OnAuctionHouseScriptDeprecated()
    auctionScriptDeprecated = true
    -- Bank what the sweep was holding first (abandonScan nils sweep.crawl). The settle
    -- reads cached state only; not resumable, since this ending lasts the session.
    settleUnwrittenRows("script-deprecated")
    abandonScan()
    -- Permanent for the session: a parked cursor would only hold dead rows alive.
    self:ClearScanResume()
end

-- Why a running sweep is not moving, or nil when it is reading, in pagedTick's own branch
-- order. Total over the running states, so a new wait cannot render as a frozen count.
-- "starting" is the automatic-start retry, which runs with no sweep yet.
local function waitingReason()
    if not sweep.running then
        -- No sweep yet, one being attempted (OnAuctionHouseShow's bounded retry).
        return visitState.autoStartPending and "starting" or nil
    end
    if sweep.work then return nil end
    local crawl = sweep.crawl
    -- A getAll can only be short of its answer.
    if not crawl then return "response" end
    local now = nowSeconds()
    if now < (crawl.yieldUntil or 0) then return "yield" end
    -- Its own reason: the download wait has its own budget and duration.
    if crawl.awaitingDownload then return "download" end
    if crawl.responsePending then return "response" end
    if (now - (crawl.lastQueryAt or 0)) < crawlPageInterval(crawl) then return "interval" end
    -- The client's gate, asked under pcall: this is read from the unwrapped /bbb status
    -- handler. A raised gate reads as shut, as in pagedTick.
    if _G.CanSendAuctionQuery then
        if not auctionQueryGate() then return "gate" end
    end
    -- Nothing refusing or outstanding: the next tick is armed (the inter-page rhythm).
    return "interval"
end

-- What the sweep does with the frame ("waiting", "reading" the probe, "banking"), or nil;
-- lets the readout's sentence be right while the percentage is gated on extraction.
local function scanPhase()
    if not sweep.running then return nil end
    if not sweep.work then return "waiting" end
    return sweep.work.phase == "probe" and "reading" or "banking"
end

-- Read-only view of the sweep in flight, for surfaces that must not offer an action the
-- scanner cannot take and for live progress. A fresh table every call, every field
-- derived from live state, so no copy outlives its sweep.
function BBB:GetScanProgress()
    if not sweep.running then
        -- `waiting` covers the automatic-start retry, which has no sweep yet.
        return { running = false, manual = false, kind = nil, pages = 0, rows = 0,
            seen = 0, visitSeen = 0, sprinting = false, resumed = false,
            yielded = false, waiting = waitingReason() }
    end
    local crawl = sweep.crawl
    local work = sweep.work
    -- Raw listings consumed so far, and the listing size; the percentage is the caller's.
    local seen, total
    if crawl then
        -- The crawl's own counter, the one every termination check uses, so 100% lands at
        -- the end; the page under extraction is not added, so it never walks backwards.
        seen = crawl.seen or 0
        -- The last READABLE total, never a fabricated 0 (recordListingTotal).
        total = crawl.listingsTotal
    else
        -- A getAll's extraction cursor (`index` is the next row). The readiness probe is
        -- not counted; above the client's getAll batch cap `seen` stops short of `total`.
        seen = (work and work.phase == "extract") and work.index - 1 or 0
        -- The readable total, nil until extraction (as `seen`), so a total never sits
        -- beside a pinned zero; never the batch-defaulted numTotal.
        total = (work and work.phase == "extract") and work.listingsTotal or nil
    end
    return {
        running = true,
        manual = scanIsManual and true or false,
        -- The wire enum, so a caller renders the same word the export carries.
        kind = crawl and "partial" or sweep.scanType,
        pages = crawl and (crawl.pagesSeen or 0) or 0,
        -- Rows banked so far; trails `seen` by what the export filter drops.
        rows = crawl and #crawl.rows or (work and #work.rows or 0),
        seen = seen,
        total = total,
        -- Raw listings read in this visit (`seen` is cumulative across a resume).
        visitSeen = visitState.rowsRead,
        -- SCAN_SPRINT_ROWS as this client reads it, published beside the count it bounds
        -- so the panel needs no copy of the default.
        sprintRows = sprintRows(),
        -- From the same predicate the state machine paces with.
        sprinting = isSprinting(crawl) and true or false,
        -- Whether this sweep continued a crawl an earlier visit parked (paged only).
        resumed = (crawl and crawl.resumed) and true or false,
        -- Inside a step-aside window, by the scanner's own predicate (never `parked`);
        -- bounded by the episode ceiling. A getAll has no window.
        yielded = (crawl and nowSeconds() < (crawl.yieldUntil or 0)) and true or false,
        -- Why nothing is moving and what the sweep does with the frame: `phase` is
        -- "waiting" exactly when `waiting` names a reason.
        waiting = waitingReason(),
        -- Seconds the gate has refused continuously, or nil: the panel decides when a wait
        -- deserves a sentence (AuctionTab's GATE_NOTICE_SECONDS).
        gateRefusedFor = (crawl and crawl.gateRefusedSince)
            and math.max(0, nowSeconds() - crawl.gateRefusedSince) or nil,
        phase = scanPhase(),
        -- The raw clock, no ETA: the rate depends on the pace tier, governor and yields.
        startedAt = sweep.shownStartedAt,
        elapsed = sweep.shownStartedFrame and (nowSeconds() - sweep.shownStartedFrame)
            or nil,
        -- Times this sweep began the listing again; a restart zeroes seen, pages and
        -- total together, so a surface can explain the regression.
        restarts = crawl and (crawl.restarts or 0) or 0,
        -- Whether PauseScanForVisit would take this sweep now (a crawl not parked on a
        -- download), and whether a pause is already waiting on the page in hand.
        pausable = (crawl and not crawl.awaitingDownload and not visitState.scanPaused)
            and true or false,
        pausing = (crawl and visitState.scanPaused) and true or false,
    }
end

-- Whether an auction house is open: nil until either event, then true or false.
-- Published so a surface reads the visit without wiring either event itself; nil all
-- session where the scanner is not wired. Callers feature-detect: not every TOC loads
-- this file.
function BBB:IsAuctionHouseOpen()
    return visitState.ahOpen
end

-- The crawl stands aside for a player action (the coordinator's second entry point: the
-- foreign-query hook only hears about a query already sent). Clamped to
-- SCAN_MAX_YIELD_DEFERRAL; spends no SCAN_MAX_USER_YIELDS unit. The crawl stays resumable.
-- @param seconds number how long to stand aside; clamped, and 0 is a legal no-op
-- @return boolean whether a crawl was actually parked
function BBB:PauseScanForPlayerAction(seconds)
    if not sweep.crawl or not sweep.running then return false end
    local ceiling = math.max(0, BBB.StoredBound(BBB.SCAN_MAX_YIELD_DEFERRAL, 30))
    local wanted = math.max(0, tonumber(seconds) or 0)
    if wanted > ceiling then wanted = ceiling end
    local now = nowSeconds()
    local until_ = now + wanted
    -- Never shortens a stand-down already in progress: that window is its opener's.
    if until_ <= (sweep.crawl.yieldUntil or 0) then return false end
    sweep.crawl.yieldUntil = until_
    -- The window only: no generation bump, no `parked` latch, no tick (pagedTick re-arms
    -- past an open window). With a query outstanding the only timer is the watchdog, which
    -- settles rather than resumes, so a recheck is armed for the deadline unless a chain is
    -- pending or the crawl is parked. A step-aside stops the sprint and patience clocks.
    noteSprintPark(now)
    noteGatePark(sweep.crawl, now)
    if sweep.crawl.responsePending and not sweep.crawl.parked
        and not sweep.crawl.recheckScheduled
    then
        schedulePagedPageRecheck(scanGeneration, math.max(0, until_ - now))
    end
    return true
end

-- The player's pause: the crawl settles as `/bbb autoscan off` settles it (resumable, its
-- cursor parked, a stored capture announced) but under its own ending, player-paused, for
-- this visit only, with the preference untouched, so the player's own searches get the
-- listing frame. A page in flight is banked first: the pause then lands at that page's
-- edge. A crawl parked on a whole-market download is the download's. Answers whether the
-- pause took (now or at the page edge).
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
    -- Recorded before every gate: /bbb scan's guard asks only whether a house is open.
    visitState.ahOpen = true
    -- A pause is the last visit's.
    visitState.scanPaused = false
    -- Which house, read while the auctioneer is the "npc" unit (/bbb scan reads it too).
    visitState.houseKind = readAuctionHouseKind()
    if visitState.houseKind == "faction" then noteFactionRead() end
    -- A new visit gets a fresh step-aside budget and no open episode.
    visitState.yields = 0
    visitState.yieldEpisodeStart = nil
    -- And a fresh download bid (visitState.downloadSpent). Not `foreignDownload`, which
    -- only the close clears.
    visitState.downloadSpent = false
    visitState.downloadIssued = false
    -- And a fresh sprint allowance, rows and wall clock together, or a second visit
    -- inherits the first's elapsed window.
    visitState.rowsRead = 0
    visitState.sprintDone = false
    visitState.sprintStartedAt = nil
    visitState.sprintParkedAt = nil
    -- No verdict inherited from the last visit, except where the replicate lane will not
    -- scan this visit (ReplicateThrottleWait): then the last verdict still holds.
    if not (type(self.ReplicateThrottleWait) == "function" and self:ReplicateThrottleWait())
    then
        setLastOutcome(nil)
    end
    -- Not the house this scanner speaks (a legacy call there shows a modal every visit).
    if not legacyAuctionClient() then return end
    -- The scan-permission seam (ScanSweepAllowed): consent, or a standalone install.
    if not BBB:ScanSweepAllowed() then return end
    if not BBB:AutoscanEnabled() then return end
    -- A neutral house: no automatic crawl, so no checkpoint restored into it or parked.
    if visitState.houseKind == "neutral" then return end
    -- The visit record opens past every lane gate and before the scan, so visits that
    -- never got a first page are recorded too.
    beginVisitRecord()
    -- Automatic capture: begin a scan on open, silently.
    self:StartScan(false)
    -- No retry over another addon's download: it holds the frame for the visit.
    if not sweep.running and not visitState.foreignDownload then
        -- The throttle was busy at the open: retry at the raw interval, cancelled by the
        -- close's generation bump; pending, so a foreign query arms the yield it honours.
        visitState.autoStartPending = true
        visitState.autoStartYieldUntil = 0
        -- A fresh visit owes nothing: the debt belongs to the visit that incurred it.
        visitState.autoStartTurnOwed = false
        scheduleStartRetry(scanGeneration, 1)
    end
end

-- Settle whatever holds unwritten rows when a visit ends from outside the state machine
-- (a close, a logout): the crawl, or a landed download's traversal with rows in hand.
-- Whether a cursor is parked is the stopReason's (a close is what the checkpoint is for;
-- a logout ends it).
settleUnwrittenRows = function(stopReason)
    if sweep.crawl then
        finishPagedSweep(stopReason)
        return
    end
    local work = sweep.work
    if work and not work.paged and #work.rows > 0 then
        -- Read only as far as its cursor, whatever the frame held: the label is what
        -- stops finishGetAllScan reading a half-walked download as a finished one.
        work.cutShort = stopReason
        finishGetAllScan(work)
    end
end

-- Bank what a dead sweep held, then record how it died (runGuarded's failure branch).
-- Safe: both finishers nil their handle before anything can raise, and the settle is
-- pcall'd itself. Resumable, since the cause is unknown. The counts read before the
-- settle are the fallback when it wrote no record.
salvageFailedSweep = function()
    local crawl = sweep.crawl
    local work = (not crawl) and sweep.work or nil
    local rows = (crawl and #crawl.rows) or (work and #work.rows) or 0
    local banked = math.max(0, rows - ((crawl and crawl.resumedRows) or 0))
    -- Visit-local, on the same baseline as `banked`.
    local seen = math.max(0, ((crawl and crawl.seen) or 0)
        - ((crawl and crawl.resumedSeen) or 0))
    local pages = (crawl and crawl.pagesSeen) or 0
    local before = getLastOutcome()
    local ok = pcall(settleUnwrittenRows, "sweep-failed")
    local after = getLastOutcome()
    local settled = (ok and after ~= before) and after or nil
    -- A traversal that died with no rows: the retirement's reading is the record.
    if not settled then
        local ran, handled = pcall(settleOnRetiredCrawl, "sweep-failed", "sweep-failed")
        if ran and handled then settled = getLastOutcome() end
    end
    local record = {
        -- A sweep that died read less than it counted: neither label.
        complete = false,
        resumable = (settled and settled.resumable) or false,
        parked = (settled and settled.parked) or false,
        stored = (settled and settled.stored) or false,
        -- The cause survives the settle: the finisher's `reason` is StoreExport's
        -- refusal enum, not how this sweep ended.
        reason = "sweep-failed",
        rows = (settled and settled.rows) or rows,
        banked = (settled and settled.banked) or banked,
        seen = (settled and settled.seen) or seen,
        pages = (settled and settled.pages) or pages,
        manual = scanIsManual and true or false,
    }
    setLastOutcome(record)
    -- The durable twin of `reason`, written last.
    noteVisit("stopReason", "sweep-failed")
    -- Whether chat already said how it ended: a capture reached disk, or the finisher's
    -- store refused it and said why (reportStoreOutcome). Otherwise the guard says it.
    return record.stored or (settled ~= nil and settled.reason ~= nil
        and settled.reason ~= "sweep-failed")
end

function BBB:OnAuctionHouseClosed()
    visitState.ahOpen = false
    visitState.scanPaused = false
    -- The reading describes the house that just closed, and the next one is read anew.
    visitState.houseKind = nil
    -- The replicate lane's visit record closes here too: the lane hears
    -- AUCTION_HOUSE_CLOSED only through this handler. Contained, so a diagnostic cannot
    -- cost the settle.
    if type(self.OnReplicateAuctionHouseClosed) == "function" then
        pcall(self.OnReplicateAuctionHouseClosed, self)
    end
    -- Settle before abandoning (abandonScan nils sweep.crawl): walking away is the normal
    -- end of a long crawl, and its cursor is picked up on the next AUCTION_HOUSE_SHOW.
    -- Reads cached state only, so no auction API is touched after the frame is gone.
    settleUnwrittenRows("ah-closed")
    -- Invalidate scheduled work, the event path and the crawl; abandonScan also cancels
    -- a pending automatic start and frees the readiness guard for the next visit.
    abandonScan()
    visitState.yields = 0
    -- Restated where the visit ends, so the per-visit counters reset together.
    visitState.yieldEpisodeStart = nil
    visitState.downloadSpent = false
    visitState.downloadIssued = false
    -- Whoever was reading a whole-market download stopped when the house closed.
    visitState.foreignDownload = false
    -- And both halves of the sprint allowance.
    visitState.rowsRead = 0
    visitState.sprintDone = false
    visitState.sprintStartedAt = nil
    visitState.sprintParkedAt = nil
    -- The record closes after the settle, which writes what this stamp dates.
    noteVisit("ahClosedAt", BBB:ServerNow())
    -- And joins the bounded ring, after the stamp it measures against.
    recordVisitSample()
    -- A late timer must not append to an ended visit.
    visitRecord = nil
end

-- Rows reach SavedVariables on a /reload only because the client fires
-- AUCTION_HOUSE_CLOSED during teardown, so PLAYER_LOGOUT settles too. Not resumable:
-- resumePoint lives in memory. visitRecord stays writable; it is being serialized.
function BBB:OnPlayerLogout()
    settleUnwrittenRows("logout")
end

-- Post-hook on QueryAuctionItems: any query we did not issue is the player, another addon
-- or another BBB module (`bySelf`), and the player wins the slot. The hook cannot know
-- the origin, so "another search is running" is the strongest claim a surface may make.
-- It invalidates any in-flight scan, or a filtered browse would upload as a market.
-- A getAll is no page: its reader walks the whole frame for as long as the market takes,
-- which no step-aside window bounds, so it ends the automatic crawl for the visit.
function BBB:OnForeignAuctionQuery(queryName, minLevel, maxLevel, isUsable,
        qualityIndex, filterData, getAll)
    if selfQueryInFlight then return end -- our own query, not the player's
    -- Whatever lands in the frame next is that query's. Above the depth check: `bySelf`
    -- skips only the yield apparatus; frame invalidation is origin-independent, or a
    -- coordinator's filtered page would enter this sweep's accounting.
    framePage = nil -- their query owns the frame now; ours is no longer in it
    if getAll then visitState.foreignDownload = true end
    -- A query another BBB module issued (AHCoordinator): it must not spend the player's
    -- step-aside budget, anchor an episode or open a window.
    local bySelf = (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) > 0
    -- Classify while the caller's frames are on the stack, only when a yield is pending. A
    -- filter is somebody searching, in whatever UI; origin alone would misread that.
    local searchShaped =
        queryIsFiltered(queryName, minLevel, maxLevel, isUsable, qualityIndex, filterData)
    local byAddon = false
    if not bySelf and (sweep.running or visitState.autoStartPending) then
        -- The stack is only worth formatting once the term has failed to settle it.
        byAddon = not searchShaped
            and foreignQueryOrigin(foreignQueryStack()) == "addon"
        local bucket = byAddon and "addon" or "player"
        scanYieldStats[bucket] = (scanYieldStats[bucket] or 0) + 1
    end
    if not sweep.running then
        if getAll and visitState.autoStartPending then
            -- The start's first page query would land on the download: cancel the retry
            -- (the bump retires its timer) rather than defer it.
            scanGeneration = scanGeneration + 1
            visitState.autoStartPending = false
            visitState.autoStartYieldUntil = 0
            visitState.autoStartTurnOwed = false
            noteVisit("stopReason", "listing-contended")
            notifyScanState()
            return
        end
        -- No scan yet, but a pending automatic-start retry: arm the user yield it honours.
        -- No generation bump, which would cancel the retry.
        if visitState.autoStartPending and not bySelf then
            local pendingNow = nowSeconds()
            if byAddon then
                -- The paged arm's non-refreshing rule and owed turn, through the same
                -- helper, so an addon stream cannot spend every start retry.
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
    -- Bump the generation (cancels every scheduled turn) and drop the page's work:
    -- nothing captured under the pre-browse frame may reach StoreExport.
    scanGeneration = scanGeneration + 1
    sweep.work = nil
    -- The discarded traversal's pooled row tables cannot be used again.
    sweep.rowPool = nil
    sweep.readinessResume = nil
    -- A readiness chain armed under the old generation is dead; retire its guard.
    sweep.readinessRecheckScheduled = false
    if getAll and sweep.crawl then
        -- Settled resumable, with its cursor parked, before any query of ours can replace
        -- the download (a download of ours this crawl was parked on is dead too).
        abandonDownloadWait(sweep.crawl, "invalidated")
        finishPagedSweep("listing-contended")
        return
    end
    -- One step-aside budget per visit: only an interruption of active work costs a unit
    -- (the window, not `parked`, tells), and SCAN_MAX_YIELD_DEFERRAL bounds one episode
    -- (parkDeadline). Both rules are about the player: an addon-origin query skips them
    -- and is paced by SCAN_ADDON_YIELD.
    local now = nowSeconds()
    local inOpenYieldWindow = sweep.crawl and now < (sweep.crawl.yieldUntil or 0)
    -- A window another addon opened is not a player episode: a player query inside it
    -- must not inherit a stale anchor that could clamp their stand-down into the past.
    local inOpenPlayerWindow = inOpenYieldWindow and not sweep.crawl.yieldFromAddon
    if not bySelf and not inOpenPlayerWindow and not byAddon then
        visitState.yields = visitState.yields + 1
    end
    -- Anchor the episode: always outside an open window; inside one with no anchor
    -- (/bbb scan cleared it), at this instant, or the ceiling would float.
    if not bySelf and not byAddon and (not inOpenPlayerWindow
            or not visitState.yieldEpisodeStart) then
        visitState.yieldEpisodeStart = now
    end
    if sweep.crawl then
        -- A download this crawl was parked on is dead (their query owns the frame);
        -- cleared before the branches so no unwatched wait survives.
        abandonDownloadWait(sweep.crawl, "invalidated")
        if visitState.yields > maxUserYields() then
            -- Budget spent: the rest of the visit belongs to the player. Export what was
            -- captured; resumable, since only the player's claim on the slot ended it.
            finishPagedSweep("yield-budget")
            return
        end
        -- Park and re-arm the yield window, up to the episode ceiling. The window's owner
        -- changes only when this query (re)opens it.
        local preservedWindow = byAddon and (sweep.crawl.yieldUntil or 0) > now
        -- Once parked for an addon, its next query that finds the window expired may not
        -- reopen it, or a periodic addon winning the race starves the crawl; parking to
        -- `now` interleaves them (selfQuery settles the debt). A player park clears it.
        local owedTurn = byAddon and not preservedWindow and sweep.crawl.turnOwed
        if bySelf then
            -- Our own coordinator query invalidated the frame but costs no stand-down; a
            -- window someone else opened is left alone.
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
        -- The sprint's clock stops for the whole episode (noteSprintPark), recorded at
        -- the park because no tick runs inside the window.
        noteSprintPark(now)
        -- And the gate patience clock: a step-aside is not a refusal (noteGatePark).
        noteGatePark(sweep.crawl, now)
        -- Release the single-chain guard: a sweep that keeps its rows never reaches the
        -- restart branch, and both recovery arms would stay shut.
        releasePageRecheck(sweep.crawl)
        -- Keep the captured rows and page, or a listing slower to sweep than the player's
        -- searches never finishes. A crawl with no page walked restarts instead. Pages
        -- walked, not rows exported.
        sweep.crawl.restartRequested = (sweep.crawl.pagesSeen or 0) == 0
        -- Wake at the deadline actually set, which stops moving at the episode ceiling.
        schedulePagedTick(scanGeneration, math.max(0, sweep.crawl.yieldUntil - now))
        -- A download wait dropped above makes the crawl pausable again.
        notifyScanState()
        return
    end
    -- A download's traversal in flight (the crawl is retired): discard it and free the
    -- scanner. Only manual sweeps bid, so this is always a manual one.
    endSweep("list-changed")
    -- The retirement's capture where there was one, else the zero-read record.
    local handled, announced = settleOnRetiredCrawl("list-changed")
    if not handled then recordEmptyOutcome("list-changed") end
    if scanIsManual and not announced then
        self:Print(BBB.LocaleLabel("SCANMSG_LIST_CHANGED",
            "The auction list changed, so nothing was saved."))
    end
    notifyScanState()
end

function BBB:StartScan(manual, shown)
    -- Default (no argument) is manual: /bbb scan and the existing test surface. `shown` is
    -- a press on a surface that draws the scan's state, which chat then does not repeat.
    local isManual = manual ~= false
    -- A replicate-lane client routes rather than refuses: this method is the manual entry
    -- for /bbb scan and the panel's button. ReplicateScan.lua asks the same
    -- ScanSweepAllowed seam; the automatic start never comes through here there.
    if replicateLane() then
        if type(self.StartReplicateScan) == "function" then
            return self:StartReplicateScan(isManual, shown)
        end
        return
    end
    -- Capability before consent: the modern house has no legacy lane.
    if not legacyAuctionClient() then
        -- The shared sentence, plus the period a chat sentence needs.
        if isManual then
            self:Print(BBB:NotScannableText() .. ".")
        end
        return
    end
    -- A readable clock first: nowSeconds() answers 0 without one, which would freeze
    -- every `now - then` gate. The remedy is the same /reload as a refused query.
    if not readableClock() then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    local region = BBB:GetUploadRegionKey()
    -- The scan-permission seam: a standalone install sweeps too, so the policy rung is
    -- reached only by an install the helper has written to.
    if not region or not BBB:ScanSweepAllowed(region) then
        -- The keys BBB:ScanStatusText renders, so the two cannot disagree. An own-sweep
        -- market reaches the policy rungs: only the app's policy shuts its sweep.
        if isManual then
            if not region or not BBB:HasSweepLane(region) then
                self:Print(BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                    "Auction scan sharing is not available for this game version or region") .. ".")
            elseif BBB:CollectionPolicyUnwritten() then
                -- No policy in AppData.lua: the app's sync is still to land.
                self:Print(BBB.LocaleLabel("STATUS_POLICY_UNWRITTEN",
                    "The desktop app has not written its settings to this install yet (an addon manager"
                    .. " may have replaced AppData.lua); /reload after the desktop app's next sync")
                    .. ".")
            else
                self:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                    "Auction scans are not collected; open the BootyBayBroker"
                    .. " desktop app and follow its prompts, then /reload") .. ".")
            end
        end
        return
    end
    -- A manual scan needs an open auction house (the throttle says nothing about where
    -- the player stands). Refused only on proof (visitState.ahOpen false), never on nil.
    if isManual and visitState.ahOpen == false then
        self:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
        return
    end
    -- A neutral house, by the positive reading only: no export key can hold its market.
    if visitState.houseKind == "neutral" then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_NEUTRAL_HOUSE",
                "Neutral auction houses are not scanned: use your faction's."))
        end
        return
    end
    -- Another addon's whole-market download is the frame's this visit: the automatic
    -- crawl never queries over it. /bbb scan is the player's own call.
    if not isManual and visitState.foreignDownload then
        noteVisit("stopReason", "listing-contended")
        return
    end
    if isManual then
        -- The player asked for a scan, so a pause of theirs is over.
        visitState.scanPaused = false
        -- /bbb scan re-opens the per-visit step-aside budget and closes any open episode.
        visitState.yields = 0
        visitState.yieldEpisodeStart = nil
        -- And the download bid. Not the sprint allowance: a repeatable command must not
        -- buy unbounded floor-free querying.
        visitState.downloadSpent = false
    end
    if sweep.running then
        if isManual then
            -- Scans start automatically, so one is usually running: adopt it as manual
            -- so it reports to the player who asked.
            scanIsManual = true
            self:Print(BBB.LocaleLabel("SCANMSG_ALREADY_RUNNING",
                "A scan is already running. It will report when it finishes."))
            -- A pending pause was lifted above.
            notifyScanState()
        end
        return
    end
    -- Feature-detected: a client could drop both the predicate and the legacy API, and
    -- a bare call would raise out of the unwrapped slash handler.
    if not _G.CanSendAuctionQuery then
        if isManual then
            self:Print(BBB:NotScannableText() .. ".")
        end
        return
    end
    -- A gate that raised is not a shut gate: the client refused the call, so /reload.
    local canQuery = auctionQueryGate()
    if canQuery == nil then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    if not canQuery then
        -- The client's gate is shut and clears on its own. Said once per refusal
        -- episode; the flag clears when the gate is next seen open.
        if isManual and not throttleNoticeGiven then
            throttleNoticeGiven = true
            self:Print(BBB.LocaleLabel("SCANMSG_THROTTLE_BUSY",
                "Can't query the auction house right now. Wait a few seconds."))
        end
        return
    end
    -- The gate is open, so the refusal episode is over.
    throttleNoticeGiven = false
    scanIsManual = isManual
    scanGeneration = scanGeneration + 1
    -- A new sweep supersedes the last verdict, so no settled sentence sits beside it.
    setLastOutcome(nil)
    -- And the last sweep's retirement, which no ending of this one may report.
    retiredCrawl = nil
    -- Retire the automatic-start retry this sweep supersedes: the bump cancelled its
    -- timer, but a stale timer never clears visitState.autoStartPending itself.
    visitState.autoStartPending = false
    visitState.autoStartYieldUntil = 0
    visitState.autoStartTurnOwed = false
    -- A fresh sweep starts at the tier's own pace.
    paceScale = 1
    lastPaceSampleAt = nil
    -- The frame rate before the sweep takes any: the relative back-off's baseline
    -- (SCAN_PACE_DROP_RATIO); unreadable leaves the absolute thresholds.
    paceBaseline = readFramerate()
    -- Capture-window start (the consent lower bound); a restart re-stamps it, and
    -- restoreResumePoint moves it back to the resumed window. The same instant is kept for
    -- the readout, which neither moves.
    local startedAt = BBB:ServerNow()
    local startedFrame = nowSeconds()
    -- The sprint's clock starts with the sweep, so isSprinting is bounded by
    -- SCAN_SPRINT_MAX_SECONDS on every path. Only when nil: a second sweep in one visit
    -- inherits the visit's anchor.
    if not visitState.sprintStartedAt then visitState.sprintStartedAt = nowSeconds() end
    -- Every legacy sweep begins as the paged crawl (the download is bid for from inside
    -- it). It exports as "partial", the wire enum for the non-getAll mechanism, until a
    -- download is identified. Every budget and guard the sweep carries starts fresh.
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
            -- The house this crawl reads, for its checkpoint: the close clears the
            -- visit's own reading before the crawl settles.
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
    -- The one paged entry point, so the one place a checkpoint is restored: everything
    -- downstream reads crawl.page. restoreResumePoint takes the checkpoint at once, so it
    -- is put back if the first query raises, or the cursor would be lost for the session.
    local carried = resumePoint
    local resumed = restoreResumePoint(sweep.crawl)
    -- The same correlation arming pagedTick does before its query.
    armPreFrame(sweep.crawl)
    -- And the same sort pin.
    pinListSort()
    if not selfQuery("", nil, nil, sweep.crawl.page, false, 0, false, false, nil) then
        if resumed then resumePoint = carried end
        -- The client would not take the first query.
        recordEmptyOutcome("query-refused")
        abandonScan()
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    sweep.crawl.responsePending = true
    -- The contention detector's window, as pagedTick opens it (listingContended).
    sweep.crawl.queryListUpdates = listUpdatesSeen
    -- Armed for the page actually asked for, so a resumed sweep is watched too.
    scheduleResponseTimeout(scanGeneration, sweep.crawl.page)
    if isManual then
        if resumed then
            -- One-based for the player.
            self:Print(BBB.FormatLabel("SCANMSG_RESUME_PAGE",
                "Resuming scan at page %d…", sweep.crawl.page + 1))
        else
            -- Name the crawl's one requirement: closing the auction house cuts it short.
            self:Print(BBB.LocaleLabel("SCANMSG_START_PAGED",
                "Reading the auction house page by page. Leave the window open."))
        end
    end
    -- Notify once the crawl exists and its first page is asked for.
    notifyScanState()
end

-- The work figures /bbb perf reads off the sweep's verdict, in ms off debugprofilestop:
-- the sweep's longest turn (`sweep.worstTurnMs`, noted by processScanWork) against the
-- store at its end, timed by the finisher from `packStartedAt`, and against the turn the
-- store ends when a processScanWork turn reached it (`turnStartedAt`). Nil without a
-- profiler.
local function sweepWorkFigures(ended, packStartedAt)
    local clock = _G.debugprofilestop
    if not (clock and packStartedAt) then return nil, nil end
    local now = clock()
    local pack = now - packStartedAt
    local turn = ended.turnStartedAt and (now - ended.turnStartedAt) or 0
    return math.max(ended.worstTurnMs or 0, pack, turn), pack
end

-- The inter-turn delay is the pace tier's: zero only on `fast`; slower tiers leave whole
-- frames the sweep does not appear in.
local function scheduleScanWork(generation)
    scheduleGuarded(paceTickDelay(), function()
        processScanWork(generation)
    end)
end

-- The verdict of a download traversal that stored nothing after the retirement wrote the
-- crawl's reading. Returns (written here, chat printed). Stored: that capture, resumable,
-- announced. Refused: the refusal, caller's sentence kept. Nothing: false. `cause`
-- overrides the reason (the salvage's "sweep-failed").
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

-- Why a download's traversal ended, from finishPagedSweep's vocabulary, shared by the
-- export and the visit record. `cutShort` (a close or logout imposed from outside) comes
-- first: an interrupted full frame has work.complete true and no budget spent.
local function downloadStopReason(work, complete)
    return work.cutShort
        or (work.truncated and "row-cap")
        or (work.force and "download-forced")
        or (complete and "download-complete" or "download-partial")
end

finishGetAllScan = function(work)
    local rows = work.rows
    local region = work.region
    -- Complete only when the traversal holds rows, the frame held the whole advertised
    -- set, nothing was forced, the row cap did not cut it, and no close or logout cut it
    -- short.
    local complete = #rows > 0 and work.complete and not work.force and not work.truncated
        and not work.cutShort
    local stopReason = downloadStopReason(work, complete)
    -- These rows go to StoreExport, so the row pool goes with the sweep: no later sweep
    -- may overwrite them in place.
    local ended = endSweep(stopReason)
    -- Declared here so the outcome record is written on both arms.
    local stored, reason, packStartedAt = false, nil, nil
    -- Raw listings walked out of the frame (`index` is the next row to read). Zero tells
    -- a download that never landed from one holding nothing the export filter keeps.
    local seen = math.max(0, (work.index or 1) - 1)
    -- Whether the verdict below is the retirement's rather than this traversal's.
    local retired = false
    if #rows > 0 then
        -- A traversal short of the market prices nothing of its own: the frame is in
        -- server order, so a slice's minimum is no item's cheapest. Its prices are the
        -- retired crawl's (sorted pages) or none; a forced traversal prices as usual.
        local priceMap = work.priceMap
        if work.cutShort or work.truncated or not work.complete then
            priceMap = (retiredCrawl and retiredCrawl.priceMap) or {}
        end
        packStartedAt = type(_G.debugprofilestop) == "function" and _G.debugprofilestop() or nil
        stored, reason = shared.StoreExport(rows, region, {
            scanType = ended.scanType,
            startedAt = ended.startedAt,
            pagesSeen = 1,
            -- The readable total, never the batch-defaulted numTotal.
            listingsTotal = work.listingsTotal,
            complete = complete,
            -- A download has nothing to come back for.
            stopReason = stopReason,
            resumable = false,
            seen = seen,
            priceSummary = priceMap,
            packer = work.packer,
        })
        -- Adopt prices only where the write landed.
        adoptScanPrices({ priceMap = priceMap }, stored)
        reportStoreOutcome(complete, stored, reason, #rows, work.uniqueCount, scanIsManual,
            seen, work.listingsTotal)
        -- A stored, complete download supersedes a parked crawl of the same market; a
        -- refused write or a slice leaves the checkpoint as the better way back.
        if stored and complete then clearResumeForCompletedKey() end
    else
        -- Nothing of its own: never clobber a prior export. The retirement's commit is
        -- the verdict where there was one.
        local announced
        retired, announced = settleOnRetiredCrawl(stopReason)
        if scanIsManual and not announced then
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings (the auction house is empty or not ready)."))
        end
    end
    -- The visit record; pagesSeen is 1 exactly when the download landed.
    noteVisit("pagesSeen", #rows > 0 and 1 or 0)
    noteVisit("rowsBanked", #rows)
    if retired then
        notifyScanState()
        return
    end
    -- A getAll is one download: never resumable, never parks a cursor.
    local worstTurnMs, packMs = sweepWorkFigures(ended, packStartedAt)
    setLastOutcome({
        complete = complete and true or false,
        resumable = false,
        parked = false,
        stored = stored and true or false,
        reason = reason,
        rows = #rows,
        -- Every row was read in this visit.
        banked = #rows,
        seen = seen,
        pages = #rows > 0 and 1 or 0,
        manual = scanIsManual and true or false,
        worstTurnMs = worstTurnMs,
        packMs = packMs,
    })
    -- Notify after the verdict is written, so a surface reads the finished record.
    notifyScanState()
end

-- The sprint is spent and the listing unfinished: bid for the whole market, once per
-- visit, and park on the answer. Returns whether the crawl parked. The banked rows stay
-- resumable meanwhile, so the wait is a generous time bound. Called from finishScan's
-- advance, with no answer of ours outstanding.
local function bidWholeMarketDownload(crawl)
    if visitState.downloadSpent or crawl.awaitingDownload then return false end
    if sprintTick(crawl) then return false end
    if crawl.responsePending then return false end
    -- The sprint is over from here whichever way this goes.
    if not visitState.sprintDone then
        visitState.sprintDone = true
        noteVisit("sprintPages", crawl.pagesSeen or 0)
        noteVisit("sprintRows", visitState.rowsRead)
        noteVisit("sprintDoneAt", BBB:ServerNow())
    end
    visitState.downloadSpent = true
    -- Manual sweeps only: the client's getAll allowance is per session and shared, and an
    -- unattended bid could leave the player's own /bbb scan without one. Below the
    -- sprint latch; one bid per visit, re-opened by /bbb scan.
    if not scanIsManual then
        noteVisit("getAllOutcome", "manual-only")
        return false
    end
    -- An unreadable preference falls back to the absent key's default.
    local sc = BBB:ProfileTable("scanner")
    if sc and sc.getAll == false then
        noteVisit("getAllOutcome", "pref-off")
        return false
    end
    -- A market larger than the row cap cannot be downloaded whole: a capped slice of a
    -- server-order frame prices no item at its cheapest. The crawl (sorted by unit price)
    -- carries on and the allowance is kept. An unreadable total bids.
    local total = crawl.listingsTotal
    if type(total) == "number" and total > scanMaxRows() then
        noteVisit("getAllOutcome", "over-cap")
        return false
    end
    if not _G.CanSendAuctionQuery then
        noteVisit("getAllOutcome", "not-sanctioned")
        return false
    end
    -- Contained: /bbb scan reaches this unwrapped. A gate that will not answer is no sanction.
    local canQuery, canGetAll = auctionQueryGate()
    if not canQuery or not canGetAll then
        -- Not sanctioned right now: the crawl carries on.
        noteVisit("getAllOutcome", "not-sanctioned")
        return false
    end
    -- Snapshot the browse frame at the bid (our own last page) so the answer can be told
    -- from it; both returns, or a partial leftover would pass as our download.
    local preBatch, preTotal = auctionItemCounts("list")
    preBatch = tonumber(preBatch) or 0
    if preBatch > 0 then
        sweep.bidBatch, sweep.bidTotal = preBatch, tonumber(preTotal) or preBatch
    else
        sweep.bidBatch, sweep.bidTotal = nil, nil
    end
    -- blind full query: name="", no filters; getAll true → whole-AH download.
    if not selfQuery("", nil, nil, 0, false, 0, true, false, nil) then
        -- The call raised, so no download was asked for: the crawl carries on.
        noteVisit("getAllOutcome", "not-sanctioned")
        sweep.bidBatch, sweep.bidTotal = nil, nil
        return false
    end
    visitState.downloadIssued = true
    -- The download's own budgets, zeroed rather than inherited from the crawl.
    sweep.readinessEvents = 0
    sweep.refusedFrames = 0
    sweep.work = nil
    sweep.readinessResume = nil
    sweep.readinessRecheckScheduled = false
    sweep.rowPool = nil
    -- Parked: every list-update now follows the download's rules (OnAuctionListUpdate),
    -- and nothing in the frame is the crawl's until it queries again.
    crawl.parked = true
    crawl.awaitingDownload = { issuedAt = nowSeconds(), sawFrame = false }
    crawl.lastQueryAt = nowSeconds()
    releasePageRecheck(crawl)
    noteVisit("getAllOutcome", "pending")
    noteVisit("getAllIssuedAt", BBB:ServerNow())
    -- Said at the bid; manual only, like every mid-sweep line.
    if scanIsManual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_START_FULL",
            "Reading the whole auction house…"))
    end
    -- The time bound that ends this wait; `page == nil` selects SCAN_GETALL_WAIT.
    scheduleResponseTimeout(scanGeneration, nil)
    notifyScanState()
    return true
end

-- The page under extraction was interrupted: drop its work and ask for it again, within
-- the page's interruption budget (frameRechecks(), each half of the round trip measuring
-- a different failure), reset only for a page new to the crawl. At the bound the sweep
-- settles resumable: this is client noise.
local function rereadInterruptedPage(crawl)
    crawl.midPageChecks = (crawl.midPageChecks or 0) + 1
    scanGeneration = scanGeneration + 1
    sweep.work = nil
    if crawl.midPageChecks >= frameRechecks() then
        finishPagedSweep("frame-taken")
        return
    end
    -- Pages walked, not rows exported, decide restart vs resume (as in
    -- OnForeignAuctionQuery).
    crawl.restartRequested = (crawl.pagesSeen or 0) == 0
    -- Nothing is ours until that re-query goes out.
    crawl.parked = true
    releasePageRecheck(crawl)
    schedulePagedTick(scanGeneration, 0)
end

local function finishScan(work)
    if not sweep.running or work.generation ~= scanGeneration then return end
    if work.paged then
        local crawl = sweep.crawl
        if not crawl then return end
        -- A page is banked only from the frame it was begun on: one that moved while it was
        -- read (checkPageEdge, or a batch of another size), with no list-update to say so,
        -- holds another query's rows. Not the total, which this frame re-reads as drift.
        local frameBatch, freshTotal = auctionItemCounts("list")
        frameBatch = tonumber(frameBatch)
        if work.frameMoved or (frameBatch and frameBatch ~= work.numBatch) then
            framePage = nil
            rereadInterruptedPage(crawl)
            return
        end
        -- Accumulate this page's rows under the aggregate row cap; the unique count is kept
        -- over banked rows so the cap truncates both alike.
        local rowCap = scanMaxRows()
        local banked = #crawl.rows
        -- Retract on repeat: a taken frame holding the page already banked is extracted
        -- (clearing the page's budgets) but not kept, since duplicates would reach the wire
        -- and inflate the server's grant count. `seen` and `pagesSeen` still advance: the
        -- client did hand over this batch. A repeat run that reaches the total still ends
        -- `listing-end` with no cursor (a checkpoint cannot express a hole).
        local retract = work.retractOnRepeat
        -- The same for a page whose rows repeat an earlier banked page, which the frame
        -- correlation cannot see; the page it stood in for is a hole (frameTaken).
        if not retract and pageRepeatsABankedPage(crawl, work) then
            retract = true
            crawl.frameTaken = true
        end
        if not retract then
            -- Packed as banked, so the store at a close or the listing's end takes
            -- finished chunks instead of packing the whole crawl in one frame. Only a
            -- crawl that starts empty gets one: its packer must mirror every banked row.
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
                -- Priced where rows reach the export: under the cap and the retract guard.
                noteScanPrice(crawl, row[1], row[3])
            end
        end
        crawl.seen = crawl.seen + (work.pageRowCount or 0)
        crawl.pagesSeen = (crawl.pagesSeen or 0) + 1
        if not retract then
            -- Raw listings this visit read, the sprint's measure; not reset by a restart, so
            -- a moving listing cannot buy a second sprint.
            visitState.rowsRead = visitState.rowsRead + (work.pageRowCount or 0)
            -- The widest page the client has handed us, for the oversized-frame refusal;
            -- a shorter tail page never lowers it.
            if (work.pageRowCount or 0) > (crawl.pageBatchSeen or 0) then
                crawl.pageBatchSeen = work.pageRowCount
            end
            -- The module-local twin, which outlives the retired crawl; the max of both,
            -- since a restored crawl carries its predecessor's width.
            if (crawl.pageBatchSeen or 0) > (sweep.pageBatchSeen or 0) then
                sweep.pageBatchSeen = crawl.pageBatchSeen
            end
            -- The page the crawl now holds, for the next take's compare (frameIsBanked).
            -- A retracted repeat leaves it, so a cascade of repeats is recognisable.
            crawl.bankedPage = crawl.page
        end
        -- The paged twin of the getAll lane's `not work.force`: `seen` gained the whole
        -- batch though unresolved rows were skipped (sweptWholeListing reads it).
        if work.force then crawl.forced = true end
        sweep.work = nil
        local reachedCap = banked >= rowCap
        -- The total read fresh above (the frame still holds this page), so a listing that
        -- grew keeps advancing rather than truncating the export.
        recordListingTotal(crawl, freshTotal)
        -- Read it back off the crawl, where recordListingTotal keeps the last readable
        -- value. `> 0` because "seen >= total" is vacuously true for 0.
        local listingTotal = crawl.listingsTotal or 0
        local reachedTotal = listingTotal > 0 and crawl.seen >= listingTotal
        -- Two ways this site ends a sweep (empty pages settle at the two doors).
        if reachedCap or reachedTotal then
            -- The row cap disqualifies the walk's labels: `seen` can reach the total after
            -- extraction stopped.
            finishPagedSweep(reachedCap and "row-cap" or "listing-end")
        else
            -- Advance to the next page after the polite interval; pagedTick also
            -- re-checks CanSendAuctionQuery and the user-yield window.
            crawl.page = crawl.page + 1
            crawl.pageEvents = 0
            crawl.emptyChecks = 0
            crawl.frameWaitChecks = 0
            crawl.resolutionChecks = 0
            crawl.refusedQueries = 0
            -- The interruption budget is per page.
            crawl.midPageChecks = 0
            -- Nothing is ours until pagedTick issues the next query: the frame still holds
            -- this page, and a stray update would be consumed as page N+1.
            crawl.parked = true
            -- The player's pause waited for this page: it settles at its edge.
            if visitState.scanPaused then
                finishPagedSweep("player-paused")
            -- The bid's one moment: a page just extracted, the cursor advanced, no answer
            -- outstanding. Usually false, and then the page tick runs.
            elseif not bidWholeMarketDownload(crawl) then
                -- The crawl's interval: none while sprinting, paced after.
                schedulePagedTick(scanGeneration, crawlPageInterval(crawl))
            end
        end
        return
    end
    -- A download whose frame no longer reads as the walk began on was replaced mid-walk
    -- with no list-update to say so: what it read is kept, but it is not the whole market.
    -- Asked here, with the frame still live, never in the close's settle.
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
-- ending). The visit record alone also carries list-changed, list-changed-late and
-- page-wide-frame.
local PAGED_STOP_RESUMABLE = {
    ["listing-end"] = false,
    ["row-cap"] = false,
    ["empty-page"] = true,
    ["page-unanswered"] = true,
    ["response-timeout"] = false,
    -- Another addon holds the listing: silence with our own frame unregistered for the
    -- event, or its whole-market download in the frame.
    ["listing-contended"] = true,
    ["ah-closed"] = true,
    ["logout"] = false,
    ["yield-budget"] = true,
    ["frame-taken"] = true,
    -- The client raised on the query.
    ["query-refused"] = false,
    -- The client's throttle withheld a slot for SCAN_GATE_PATIENCE_SECONDS.
    ["gate-refused"] = true,
    ["restart-budget"] = false,
    ["resume-span"] = false,
    ["autoscan-off"] = true,
    -- The player's pause for this visit (PauseScanForVisit), the preference left on.
    ["player-paused"] = true,
    -- The session kill switch.
    ["script-deprecated"] = false,
    -- salvageFailedSweep: the cause is unknown.
    ["sweep-failed"] = true,
}

-- Settle the crawl that ended at `stopReason`. Only "listing-end" can earn the labels a
-- walk earns, read off the crawl here: `complete` (the wire label: one whole listing,
-- not cut short or stitched), `walked` (retention only: drift may not veto it, a proven
-- hole does) and `takenFrameOnly` (a taken frame alone withheld the walk, so the shorter
-- keep-better window).
finishPagedSweep = function(stopReason)
    -- The sweep's park goes with it (endSweep), or the next crawl's resumeSprintAfterPark
    -- credits the whole gap and revives a spent sprint (one burst per visit).
    local ended = endSweep(stopReason)
    local crawl = ended.crawl
    if not crawl then
        -- Nothing to settle, but the sweep ended: every path out says so.
        notifyScanState()
        return
    end
    local reachedEnd = stopReason == "listing-end"
    local complete = reachedEnd and sweptWholeListing(crawl)
    local walked = reachedEnd and walkedWholeListing(crawl)
    local takenFrameOnly = reachedEnd and takenFrameAlone(crawl)
    local resumable = PAGED_STOP_RESUMABLE[stopReason] == true
    -- Did this visit read a page, or only hold what earlier visits banked? A resumed
    -- crawl starts with its predecessor's rows, and re-storing them would re-date them
    -- under a fresh scannedAt. The checkpoint save below runs either way.
    local bankedThisVisit = (crawl.pagesSeen or 0) > (crawl.resumedPagesSeen or 0)
    -- Declared here for the outcome record, which is written on every path.
    local stored, reason, packStartedAt = false, nil, nil
    if #crawl.rows > 0 and bankedThisVisit then
        packStartedAt = type(_G.debugprofilestop) == "function" and _G.debugprofilestop() or nil
        -- A stored capture is announced on both triggers, a refusal manual-only.
        stored, reason = shared.StoreExport(crawl.rows, crawl.region, {
            scanType = ended.scanType,
            startedAt = ended.startedAt,
            pagesSeen = crawl.pagesSeen,
            listingsTotal = crawl.listingsTotal,
            complete = complete and true or false,
            walked = walked and true or false,
            takenFrameOnly = takenFrameOnly and true or false,
            -- `seen` is cumulative like the rows (lastOutcome gets the visit's own).
            stopReason = stopReason,
            resumable = resumable,
            seen = crawl.seen or 0,
            priceSummary = crawl.priceMap,
            packer = crawl.packer or nil,
        })
        adoptScanPrices(crawl, stored)
        reportStoreOutcome(complete, stored, reason, #crawl.rows, crawl.uniqueCount,
            scanIsManual, crawl.seen, crawl.listingsTotal)
        -- No checkpoint to drop here: restoreResumePoint took it at the crawl's entry.
    elseif #crawl.rows == 0 and scanIsManual and stopReason ~= "sweep-failed" then
        -- An empty house and an unanswered query (the contention endings included:
        -- nobody handed us a page) have different remedies, so they read differently. A
        -- sweep that died is runGuarded's to report.
        if stopReason == "response-timeout" or stopReason == "page-unanswered"
                or stopReason == "gate-refused" or stopReason == "listing-contended"
                or stopReason == "query-refused" then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER", "The auction house never answered."))
        else
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings (the auction house is empty or not ready)."))
        end
    end
    -- A resumed crawl that banked no page of its own stays silent (its rows were reported
    -- when stored). The checkpoint is parked after the export, independently of it;
    -- `parked`, not `resumable`, is what a surface may promise. Then the visit record.
    noteVisit("pagesSeen", crawl.pagesSeen or 0)
    noteVisit("rowsBanked", #crawl.rows)
    noteVisit("resumedPagesSeen", crawl.resumedPagesSeen or 0)
    noteVisit("resumedRows", crawl.resumedRows or 0)
    local parked = resumable and saveResumePoint(crawl, ended.startedAt) or false
    -- One record for every call site: the player-facing buckets fall out of complete,
    -- resumable and parked, and refusals come from StoreExport's reason verbatim.
    local worstTurnMs, packMs = sweepWorkFigures(ended, packStartedAt)
    setLastOutcome({
        complete = complete and true or false,
        resumable = resumable,
        parked = parked,
        stored = stored and true or false,
        reason = reason,
        rows = #crawl.rows,
        -- Rows read in this visit, against the export the crawl carries.
        banked = math.max(0, #crawl.rows - (crawl.resumedRows or 0)),
        -- Raw listings walked in this visit; GetScanProgress has the cumulative reading.
        seen = math.max(0, (crawl.seen or 0) - (crawl.resumedSeen or 0)),
        pages = crawl.pagesSeen or 0,
        manual = scanIsManual and true or false,
        worstTurnMs = worstTurnMs,
        packMs = packMs,
    })
    notifyScanState()
end

-- Bounded response watchdog, armed at query time (an unanswered query produces no event).
-- Gated on the clock; woken early it re-arms with the remaining time, at most
-- EARLY_WAKE_RETRIES times. `page` is the crawl's page, or nil for the download.
local EARLY_WAKE_RETRIES = 8

-- `since` is when the query went out, carried across early-wake re-arms so the deadline
-- stays absolute.
scheduleResponseTimeout = function(generation, page, attempt, since)
    local armedAt = since or nowSeconds()
    -- A page-less watchdog is the download's, owed SCAN_GETALL_WAIT rather than the
    -- per-page timeout; `page` carries that choice through the re-arms.
    local budget = (page == nil) and getAllWaitSeconds() or responseTimeoutSeconds()
    scheduleGuarded(math.max(0, budget - (nowSeconds() - armedAt)), function()
        if not sweep.running or generation ~= scanGeneration then return end
        local crawl = sweep.crawl
        -- A crawl parked on a download is checked first: its readiness chain is armed for
        -- the whole wait, so unlike the getAll arm it must not stand down on it.
        local awaiting = crawl and crawl.awaitingDownload
        if awaiting then
            if page ~= nil or sweep.work then return end
        elseif crawl then
            -- Still waiting on the very query this watchdog was armed for?
            if page == nil or crawl.page ~= page or not crawl.responsePending then return end
        elseif page ~= nil or sweep.work or sweep.readinessRecheckScheduled then
            -- The getAll watchdog stands down only when the sweep has work in hand or its
            -- own bounded recovery chain; any early return that arms nothing leaves it live.
            return
        end
        local waited = nowSeconds() - armedAt
        if waited < budget then
            local next_ = (attempt or 0) + 1
            if next_ <= EARLY_WAKE_RETRIES then
                -- The original arming instant: one budget, not a fresh one per wake.
                scheduleResponseTimeout(generation, page, next_, armedAt)
            end
            return
        end
        -- The query was never answered: settle rather than hold sweep.running. A crawl
        -- exports what earlier pages captured; a download that never answered, nothing.
        if crawl and not awaiting then
            -- Two shapes of silence: "response-timeout", or "listing-contended" when not
            -- one list-update reached us across the page cycle AND our own frame is no
            -- longer registered for the event (another addon unregistered it). That one
            -- parks a cursor; we never re-register on a timer.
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
        -- A download never answered: the parked crawl resumes at the polite pace,
        -- labelled "unchanged-frame" when the frame never left our page, else "no-answer".
        if unparkCrawlAfterDownload(
            (awaiting and awaiting.sawFrame) and "unchanged-frame" or "no-answer")
        then
            return
        end
        endSweep("response-timeout")
        -- This getAll finish never reaches finishGetAllScan, so it records its own.
        recordEmptyOutcome("response-timeout")
        -- The query was never answered, which is not an empty house.
        if scanIsManual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER", "The auction house never answered."))
        end
        notifyScanState()
    end)
end

-- getAll twin of schedulePagedPageRecheck: re-enters the handler a real list-update
-- would, spending the SCAN_MAX_EVENTS readiness budget (one event per re-entry).
local function scheduleGetAllReadinessRecheck(generation)
    if sweep.readinessRecheckScheduled then return end
    sweep.readinessRecheckScheduled = true
    scheduleGuarded(intervalSeconds(), function()
        -- Only this chain's owner frees the guard: a dead chain freeing it would let N
        -- chains run, each spending the shared budget.
        if generation == scanGeneration then sweep.readinessRecheckScheduled = false end
        if not sweep.running or generation ~= scanGeneration then return end
        -- A crawl means the download lane is not the sweep, unless it is parked on a
        -- download, where this chain is the only poll.
        if sweep.crawl and not sweep.crawl.awaitingDownload then return end
        if sweep.work then return end -- a real list-update already rebuilt the work
        -- Marked so OnAuctionListUpdate can tell our bounded re-read from the client's
        -- own event (see sweep.readinessResume).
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

-- A row reported hasAllInfo == false: abandon this turn and arm the bounded recovery the
-- path owns, since the client owes no further list-update for a delivered page.
local function waitForAnotherListUpdate()
    local work = sweep.work
    sweep.work = nil
    if sweep.crawl then
        -- Single-chain: a second chain would double-spend the page's resolution budget.
        if not sweep.crawl.recheckScheduled then
            schedulePagedPageRecheck(scanGeneration)
        end
        return
    end
    -- Remember how far the probe got: item info resolves monotonically within one list
    -- generation. Only the bounded recheck may resume, against an unchanged frame.
    if work and work.phase == "probe" then
        sweep.readinessResume = {
            generation = scanGeneration,
            numBatch = work.numBatch,
            numTotal = work.numTotal,
            -- The row that reported unresolved, not the one after it: the probe
            -- increments its cursor before testing.
            resumeAt = work.index - 1,
        }
    else
        sweep.readinessResume = nil
    end
    scheduleGetAllReadinessRecheck(scanGeneration)
end

-- Slot k's row table from a discarded traversal: a restart re-reads the same frame, so
-- only containers are recycled. Never paged work, which finishScan banks by reference.
local function pooledRow(work, k)
    if work.paged or not sweep.rowPool then return nil end
    local row = sweep.rowPool[k]
    return type(row) == "table" and row or nil
end

-- ── Cold rows: one bounded retry rather than a silent drop ──────────────────────
--
-- A row still unresolved on a forced page is one listing the client has not cached: ask
-- the client to load the item and re-read the same index when it answers. At most once
-- per page, bounded by the outstanding loads and a timer at the recheck cadence.
local function noteColdRow(work, index, infoItemId)
    -- The paged lane only: a whole-market download waits on resolution through its own
    -- readiness chain.
    if not work.paged then return end
    local itemId = tonumber(infoItemId)
    if not itemId or itemId <= 0 then return end
    work.cold = work.cold or {}
    -- The per-page ceiling, applied where rows are recorded (SCAN_COLD_ROWS_PER_PAGE).
    if #work.cold >= math.max(0, BBB.StoredBound(BBB.SCAN_COLD_ROWS_PER_PAGE, 50)) then
        return
    end
    work.cold[#work.cold + 1] = index
    work.coldIds = work.coldIds or {}
    work.coldIds[#work.coldIds + 1] = itemId
end

local function beginColdRetry(work, generation)
    -- noteColdRow's gates restated, so the arming half is safe on its own.
    if work.coldRequested or not work.paged then return false end
    local list = work.cold
    if not list or #list == 0 then return false end
    -- Feature-detected: without the Item API this is the plain drop.
    local ItemAPI = _G.Item
    if type(ItemAPI) ~= "table" or type(ItemAPI.CreateFromItemID) ~= "function" then
        return false
    end
    work.coldRequested = true
    work.phase = "cold"
    work.index = 1
    local outstanding = 0
    local resumed = false
    -- While arming, nothing may resume: ContinueOnItemLoad calls back synchronously for a
    -- cached item, which would finish the page mid-loop against a spent latch. The
    -- `outstanding <= 0` check after the loop covers the all-synchronous case.
    local arming = true
    -- One resume, whichever bound arrives first; guarded on the generation and the work
    -- table so a superseded page is not re-entered by a late callback.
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
                -- Through runGuarded: the client drives this callback with nothing of ours
                -- around it, and an escape would leave the sweep running, nothing scheduled.
                if outstanding <= 0 and not arming then runGuarded(resume) end
            end)
            if not armed then outstanding = outstanding - 1 end
        end
    end
    -- Every cold row has now been ASKED for, so a callback may finish the page.
    arming = false
    -- The time bound at the page's recheck cadence, armed unconditionally so a client
    -- that never calls back still finishes the page.
    scheduleGuarded(intervalSeconds(), resume)
    -- Everything answered synchronously: drain now. This also picks up every callback
    -- the arming flag suppressed.
    if outstanding <= 0 then resume() end
    return true
end

-- How often the elapsed-time budget is sampled, in rows: sampling every N rows lets a
-- turn overrun the budget by N-1 rows of work.
local CLOCK_EVERY_ROWS = 2

-- A page's first and last rows are read twice, by the probe and by the extract pass, at
-- no extra cost: a different immutable cell between the two reads means the frame was
-- replaced with no list-update to say so, and finishScan reads the page again.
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

-- Work is spread over timer turns, bounded by a row ceiling and (on a live client) a
-- debugprofilestop budget, both scaled by the pace tier and governor (paceWorkBudget).
processScanWork = function(generation)
    local work = sweep.work
    if not sweep.running or not work or work.generation ~= generation
        or generation ~= scanGeneration then
        return
    end

    -- Sample the governor once per turn, after the staleness guard: an invalidated turn
    -- does no work.
    samplePace()
    local maxRows, budgetMs = paceWorkBudget()
    local clock = _G.debugprofilestop
    local startedAt = clock and clock() or nil
    local processed = 0
    local rowCap = scanMaxRows()
    -- Rows banked, tracked rather than re-measured per row: only this loop appends within
    -- a turn, and each turn re-reads it from the array.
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
            -- The cold pass walks its own list of indices; the extract pass walks the
            -- batch. One cursor, two domains, so the end test asks the right one.
            local lastIndex = work.phase == "cold" and #(work.cold or {}) or work.numBatch
            if work.index > lastIndex or emitted >= rowCap then
                if work.phase ~= "cold" then
                    -- Rows still unread means the row cap cut this batch short. Decided
                    -- here, never by the cold pass.
                    work.truncated = work.index <= work.numBatch
                    -- One bounded retry for rows the client had not cached; true means
                    -- it owns the finish from here.
                    if beginColdRetry(work, generation) then return end
                end
                -- The sweep may end inside, its finisher weighing this turn then; a sweep
                -- that runs on notes the turn here.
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
                -- A cold row on an otherwise-ready page; noteColdRow decides whether a
                -- bounded retry is worth arming (the cold phase itself never records).
                if work.phase ~= "cold" then noteColdRow(work, i, infoItemId) end
            else
                -- Return 17 is itemID in the signature that puts hasAllInfo at 18, saving a
                -- link call per row; the link parse is the fallback.
                local itemId = tonumber(infoItemId)
                if not (itemId and itemId > 0) then
                    -- Through ClientCall: a missing global or a non-string link must not
                    -- raise, which would end the visit; an unnameable listing is skipped.
                    local link = BBB.ClientCall(_G.GetAuctionItemLink, "list", i)
                    itemId = link and type(link) == "string"
                        and tonumber(link:match("item:(%d+)")) or nil
                end
                -- Feed the local item-name index (consent-free) by id only: the browse
                -- tuple's name is the auction's display name (random suffixes, caged pets)
                -- under a shared base id, and RecordItemName treats a name as authoritative.
                if itemId and itemId > 0 and type(BBB.RecordItemName) == "function" then
                    BBB:RecordItemName(itemId)
                end
                if itemId and count and count > 0 and buyoutPrice and buyoutPrice > 0 then
                    local unit = floor(buyoutPrice / count)
                    -- Drop sub-1c-per-unit stacks (a 0c unit would pollute aggregates). No
                    -- upper bound: the legacy client caps a buyout at MAXIMUM_BID_PRICE, below
                    -- INT4_MAX, and the desktop owns the safe-integer checks before upload.
                    if unit > 0 then
                        -- [ itemId, quantity, unitBuyout, minBid, timeLeft ], copper per unit.
                        -- A getAll's rows are its export, so it counts here; paged at finishScan.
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

-- ── The sprint's ready edge ─────────────────────────────────────────────────────
--
-- Inside the sprint only, an OnUpdate script watches the client's gate so the next page
-- goes out on the frame it opens. Bounded by the sprint itself, and it never replaces the
-- timer poll: both are armed off one refusal and `crawl.readyEdgeToken` decides which
-- acts, so a page is never queried twice. sprintTick (a pacing site) guarantees it ends.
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
        -- Something else owes the sweep its next move and the backstop timer is armed
        -- for it: stand down without taking the token.
        if crawl.awaitingDownload or crawl.restartRequested
            or nowSeconds() < (crawl.yieldUntil or 0)
        then
            disarmSprintReadyEdge()
            return
        end
        -- The sprint's own clock; false means the window latched, and the armed timer
        -- chain takes the crawl back.
        if not sprintTick(crawl) then
            disarmSprintReadyEdge()
            return
        end
        -- A gate that raised reads as shut, as in pagedTick.
        local canQuery = true
        if _G.CanSendAuctionQuery then
            canQuery = auctionQueryGate() or false
        end
        if not canQuery then return end
        -- The edge: take the token (standing the backstop down), then disarm before
        -- re-entering the tick, which may refuse and re-arm us.
        crawl.readyEdgeToken = (crawl.readyEdgeToken or 0) + 1
        disarmSprintReadyEdge()
        -- Through runGuarded: this runs inside the client's OnUpdate dispatch.
        runGuarded(function() pagedTick(generation) end)
    end)
    return true
end

-- `edgeToken`, when given, is the gate arm's backstop token: the tick stands down if the
-- frame watcher already took that move.
schedulePagedTick = function(generation, delay, edgeToken)
    scheduleGuarded(delay or 0, function()
        pagedTick(generation, edgeToken)
    end)
end

-- Drives page advancement past the yield window, restart, interval and the client's
-- gate. Stale ticks (a bumped generation) are no-ops; that is how a close cancels them.
pagedTick = function(generation, edgeToken)
    local crawl = sweep.crawl
    if not sweep.running or not crawl or generation ~= scanGeneration then return end
    -- The gate arm's backstop, stood down because the frame watcher took this move.
    if edgeToken and crawl.readyEdgeToken ~= edgeToken then return end
    -- The other half of the race: the timer arrived first, so take the token from the
    -- watcher, whose next frame would otherwise re-query this page.
    if edgeToken then
        crawl.readyEdgeToken = edgeToken + 1
        disarmSprintReadyEdge()
    end
    -- `/bbb autoscan off` stops the automatic crawl here, where every page query is
    -- issued, settling with what was captured; a manual /bbb scan is exempt, but not
    -- the player's pause. After the generation guard; an unreadable preference is not
    -- "enabled".
    if visitState.scanPaused or not scanIsManual then
        if visitState.scanPaused or not BBB:AutoscanEnabled() then
            -- Resumable: the player paused the automatic crawl; a later visit carries on.
            finishPagedSweep(visitState.scanPaused and "player-paused" or "autoscan-off")
            return
        end
    end
    -- Parked on a whole-market download: no page query may fill the frame its answer must
    -- be told apart in. The wait's watchdog owns the next move (unparkCrawlAfterDownload).
    if crawl.awaitingDownload then return end
    local now = nowSeconds()
    if now < crawl.yieldUntil then
        schedulePagedTick(generation, crawl.yieldUntil - now)
        return
    end
    -- Past the step-aside, the sprint's clock resumes; this is its only resume point.
    resumeSprintAfterPark(now)
    -- And the gate patience clock: seconds spent standing aside were never refused.
    resumeGateAfterPark(crawl, now)
    if crawl.restartRequested then
        -- Reset to page 0 but query through the normal gate: the browse that triggered the
        -- restart may own the throttle. lastQueryAt stays, so only the throttle defers us.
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
        -- Everything derived from the discarded pages goes with them. Every restart request
        -- requires pagesSeen == 0, and SCAN_MAX_RESTARTS bounds them.
        crawl.uniqueIds = nil
        crawl.uniqueCount = 0
        crawl.priceMap = nil
        crawl.pageDigests = nil
        crawl.pagesSeen = 0
        crawl.listingsTotal = nil
        crawl.totalMoved = false
        -- No longer a continuation; the resume count stays, since it bounds the chain.
        crawl.resumed = false
        -- The resume baselines return to zero, or the restarted sweep could never clear
        -- them.
        crawl.resumedPagesSeen = 0
        crawl.resumedRows = 0
        crawl.resumedSeen = 0
        crawl.stitched = false
        crawl.frameTaken = false
        crawl.forced = false
        crawl.preFrame = nil
        crawl.retractPage, crawl.retractFrame = nil, nil
        -- The per-page budgets too: armPreFrame refreshes them only for a different page,
        -- and a restart re-asks for page 0.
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
        -- A pre-restart recheck timer will no-op; free the guard and retire its sequence.
        releasePageRecheck(crawl)
        sweep.readinessEvents = 0
        -- Every captured row is discarded, so the consent capture window restarts too.
        sweep.startedAt = BBB:ServerNow()
    end
    -- A stitched crawl re-checks SCAN_RESUME_MAX_SPAN before each page that widens its
    -- capture window (restoreResumePoint measures only the arriving span). Not resumable;
    -- an unreadable clock settles too.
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
    -- The crawl's page interval, read once so the gate and the reschedule agree. Zero
    -- inside the sprint; CanSendAuctionQuery below stays the hard throttle.
    local pageInterval = crawlPageInterval(crawl)
    local sinceQuery = now - crawl.lastQueryAt
    if sinceQuery < pageInterval then
        schedulePagedTick(generation, pageInterval - sinceQuery)
        return
    end
    -- No gate at all is unthrottled; a gate that raised is treated as shut.
    local canQuery = true
    if _G.CanSendAuctionQuery then
        canQuery = auctionQueryGate() or false
    end
    if not canQuery then
        -- A shut gate is contention for the one query slot: wait, and settle only after
        -- SCAN_GATE_PATIENCE_SECONDS of continuous refusal. Inside the sprint it is a 0.25 s
        -- poll that spends no patience (de-escalate first, settle second). Read once: the
        -- predicate latches (see sprintTick).
        local stillSprinting = sprintTick(crawl)
        if not stillSprinting then
            -- When this unbroken run of refusals began (a wall clock, not a count);
            -- cleared by the next query that goes out.
            crawl.gateRefusedSince = crawl.gateRefusedSince or now
            if (now - crawl.gateRefusedSince) >= gatePatienceSeconds() then
                -- Resumable: a shut gate is contention, and every contention give-up parks
                -- a cursor rather than sending a large realm back to page 0.
                finishPagedSweep("gate-refused")
                return
            end
        end
        -- Inside the sprint the frame is the better clock (armSprintReadyEdge); this timer
        -- is the backstop. `issuedToken` is not the `edgeToken` this turn arrived with.
        local issuedToken = (crawl.readyEdgeToken or 0) + 1
        crawl.readyEdgeToken = issuedToken
        if stillSprinting then armSprintReadyEdge(crawl, generation, issuedToken) end
        schedulePagedTick(generation,
            stillSprinting and 0.25 or math.max(intervalSeconds(), 0.25), issuedToken)
        return
    end
    -- A frame wider than any page this crawl has read is a whole-market download the hook
    -- never saw (OnForeignAuctionQuery ends the crawl for one it does), and a page query
    -- now would replace it under its reader. Unless this visit asked for one itself: the
    -- frame may then be our own late answer, which nobody is reading.
    if not visitState.downloadIssued
        and frameIsWiderThanAPage(crawl, (auctionItemCounts("list")))
    then
        visitState.foreignDownload = true
        finishPagedSweep("listing-contended")
        return
    end
    -- Sample the pace governor here, past every early return (a tick that issues no
    -- query must not move it), and at most once a second inside the sprint, where its
    -- multiplicative down-steps would floor it on a transient dip.
    if not sprintTick(crawl) or (now - (lastPaceSampleAt or -math.huge)) >= 1 then
        lastPaceSampleAt = now
        samplePace()
    end
    crawl.lastQueryAt = now
    -- No longer stepping aside, cleared here rather than when the yield elapsed, so a late
    -- update from the player's browse is never read as our page.
    crawl.parked = false
    -- Correlation snapshot (the paged twin of sweep.bidBatch): the event carries no token,
    -- and the browse frame keeps the previous page while a query is outstanding.
    armPreFrame(crawl)
    -- Ask for a deterministic order first (SCAN_PIN_SORT); inert when off or unsupported.
    pinListSort()
    if not selfQuery("", nil, nil, crawl.page, false, 0, false, false, nil) then
        -- The call raised: step aside and spend one unit of the refusal budget (its own
        -- counter, reset only after a query goes out).
        crawl.parked = true
        crawl.refusedQueries = (crawl.refusedQueries or 0) + 1
        if crawl.refusedQueries >= BBB.StoredBound(BBB.SCAN_MAX_QUERY_REFUSALS, 40) then
            finishPagedSweep("query-refused")
            return
        end
        schedulePagedTick(generation, intervalSeconds())
        return
    end
    -- A fresh page: its readiness budgets start here, and until its list-update is
    -- consumed the browse frame still holds the PREVIOUS page.
    crawl.pageEvents = 0
    crawl.emptyChecks = 0
    crawl.frameWaitChecks = 0
    crawl.resolutionChecks = 0
    crawl.refusedQueries = 0
    -- A query that went out closes the gate patience window.
    crawl.gateRefusedSince = nil
    crawl.gateParkedAt = nil
    -- A refusal episode ended; /bbb scan's throttle notice speaks once per episode.
    throttleNoticeGiven = false
    -- A query went out, so the contention detector's window opens (listingContended).
    crawl.queryListUpdates = listUpdatesSeen
    crawl.responsePending = true
    scheduleResponseTimeout(generation, crawl.page)
end

-- Set up the chunked worker for the current page. With `retractOnRepeat` the rows are
-- still extracted, then finishScan drops them instead of appending them twice.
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

-- The empty-frame ending both doors share: the end of the listing, which is a walk however
-- the total drifted, or else the spent budget's give-up, which earns no walk label and
-- parks a cursor. A zero total is the end only for a crawl holding nothing.
local function finishAtListingEnd(reachedEnd)
    finishPagedSweep(reachedEnd and "listing-end" or "empty-page")
end

-- Bounded re-read of the current page after an empty mid-crawl update (an early update
-- can precede the batch; an empty page may emit only one). Single-chain per crawl
-- (`crawl.recheckScheduled`): the event is global, and N chains would drain the per-page
-- budgets N times as fast. `delay` overrides the interval (a step-aside window).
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
    -- Free the single-chain guard as soon as this chain fires, before the staleness gate;
    -- the sequence check stops a stale timer freeing a newer chain's guard.
    if crawl.recheckSeq == seq then crawl.recheckScheduled = false end
    if not sweep.running or generation ~= scanGeneration then return end
    if crawl.parked or crawl.restartRequested then return end
    -- An open step-aside window (only PauseScanForPlayerAction's reaches here) re-arms this
    -- chain: the guard is already released, so a bare return would leave nothing pending.
    local now = nowSeconds()
    if now < crawl.yieldUntil then
        schedulePagedPageRecheck(generation, math.max(0, crawl.yieldUntil - now))
        return
    end
    if sweep.work then return end -- a populated update already began this page
    -- The budget a turn spends follows what it observes: empty frame (emptyChecks), old or
    -- oversized frame (frameWaitChecks), stalled re-begun probe (resolutionChecks).
    local pageBudget = BBB.StoredBound(BBB.SCAN_MAX_PAGE_RECHECKS, 40)
    local numBatch, numTotal = auctionItemCounts("list")
    -- The RAW second return, before the defaulting below: `or numBatch` fabricates a
    -- total out of the batch size, and a fabricated total would forge a drift.
    recordListingTotal(crawl, numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch
    if numBatch > 0 then
        -- The second door into the round trip (OnPagedListUpdate is the first).
        local verdict = admitPageFrame(crawl, numBatch, "timer")
        if verdict == "give-up" then
            finishPagedSweep("page-unanswered")
            return
        end
        -- This door is the recheck chain itself, so it keeps polling rather than
        -- returning with nothing scheduled.
        if verdict == "refuse-wide" or verdict == "wait" then
            schedulePagedPageRecheck(generation)
            return
        end
        local repeatFrame = verdict == "retracted"
        -- A retracted frame still holds the last page, so framePage keeps naming it,
        -- which lets the compare recognise later repeats of a cascade.
        if not repeatFrame then framePage = crawl.page end
        crawl.preFrame = nil
        -- This page is answered: clear responsePending before beginPageWork, or the
        -- watchdog kills the sweep mid-extraction (as at the event door).
        crawl.responsePending = false
        -- FORCED once the resolution budget is spent: the probe stops waiting on rows
        -- the client has not resolved and the extract pass takes the ones it has.
        beginPageWork(numBatch,
            (crawl.resolutionChecks or 0)
                >= BBB.StoredBound(BBB.SCAN_MAX_RESOLUTION_RECHECKS, 40),
            repeatFrame)
        return
    end
    crawl.emptyChecks = (crawl.emptyChecks or 0) + 1
    -- The twin of OnPagedListUpdate's empty-batch terminal test, same emptyListing guard.
    local emptyListing = numTotal == 0 and (crawl.pagesSeen or 0) == 0
    local reachedEnd = emptyListing or (numTotal > 0 and crawl.seen >= numTotal)
    if reachedEnd or crawl.emptyChecks >= pageBudget then
        finishAtListingEnd(reachedEnd)
        return
    end
    schedulePagedPageRecheck(generation)
end

-- Bounded automatic-start retry when AUCTION_HOUSE_SHOW met a busy throttle, at the raw
-- interval until the throttle frees or SCAN_MAX_START_RETRIES is spent. The captured
-- generation is the cancel token. Silent throughout.
scheduleStartRetry = function(generation, attempt, delay)
    scheduleGuarded(delay or intervalSeconds(), function()
        autoStartRetry(generation, attempt)
    end)
end

autoStartRetry = function(generation, attempt)
    -- A stale timer returns before touching shared flags: clearing
    -- visitState.autoStartPending would clobber a newer visit's state.
    if generation ~= scanGeneration then return end -- AH closed, or a scan already started
    -- This timer owns the chain: clear the flag; only the reschedules below re-arm it.
    visitState.autoStartPending = false
    if sweep.running then return end               -- a scan won the slot; stand down
    if not BBB:ScanSweepAllowed() then return end
    -- Read without raising: a raise inside scheduleGuarded would abandon a scan that never
    -- began.
    if not BBB:AutoscanEnabled() then return end
    local budget = BBB.StoredBound(BBB.SCAN_MAX_START_RETRIES, 40)
    -- A foreign query armed a user yield: defer the retry past it, spending an attempt,
    -- so browsing postpones it at most SCAN_MAX_START_RETRIES times.
    local now = nowSeconds()
    if now < visitState.autoStartYieldUntil then
        if attempt >= budget then return end -- budget spent; give up
        visitState.autoStartPending = true
        scheduleStartRetry(generation, attempt + 1,
            math.max(visitState.autoStartYieldUntil - now, intervalSeconds()))
        return
    end
    -- Route through the real start so getAll-vs-paged is re-evaluated at fire time.
    -- StartScan silently no-ops if the throttle is still busy (automatic path).
    BBB:StartScan(false)
    if sweep.running then return end               -- started successfully
    if attempt >= budget then return end            -- budget spent; give up
    visitState.autoStartPending = true
    -- Re-arm with the live generation: StartScan can bump it (twice through abandonScan),
    -- and a stale-token timer is refused without clearing visitState.autoStartPending.
    scheduleStartRetry(scanGeneration, attempt + 1)
end

-- Settle a download sweep whose refusal budget ran out over a frame identified as not its
-- download (page-wide, after the retirement). A fresh crawl would take that frame as page
-- 0, and the crawl's own reading is already on disk.
local function settleRefusedDownload(stopReason)
    endSweep(stopReason)
    -- The retirement's capture is the verdict where there was one, else the zero-read
    -- record.
    local handled, announced = settleOnRetiredCrawl(stopReason)
    if not handled then recordEmptyOutcome(stopReason) end
    -- Our query was never answered (the response watchdog's twin).
    if scanIsManual and not announced then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER", "The auction house never answered."))
    end
    notifyScanState()
end

-- AUCTION_ITEM_LIST_UPDATE is global and uncorrelated, and a getAll can fire it before
-- rows resolve. Routed to the paged handler while a crawl is active, except a crawl
-- parked on a download, whose rules own the event for that wait.
function BBB:OnAuctionListUpdate()
    -- Counted first, ahead of every gate: the contention check asks whether the client
    -- delivered the event at all. Monotonic; readers take differences.
    listUpdatesSeen = listUpdatesSeen + 1
    if not sweep.running then return end
    if sweep.crawl and not sweep.crawl.awaitingDownload then
        return self:OnPagedListUpdate()
    end
    if sweep.work then
        if sweep.work.force then
            -- Past the readiness budget, another global event proves even the fallback
            -- traversal has no stable list: stop rather than restart forever or mix lists.
            scanGeneration = scanGeneration + 1
            endSweep("list-changed-late")
            -- The retirement's capture where there was one, else the zero-read verdict.
            local handled, announced = settleOnRetiredCrawl("list-changed-late")
            if not handled then recordEmptyOutcome("list-changed-late") end
            -- Automatic scans give up silently.
            if scanIsManual and not announced then
                self:Print(BBB.LocaleLabel("SCANMSG_LIST_CHANGED",
                    "The auction list changed, so nothing was saved."))
            end
            notifyScanState()
            return
        end
        -- The list may have changed between turns: invalidate every turn and restart from
        -- row 1, so one export never mixes two list generations.
        scanGeneration = scanGeneration + 1
        -- Keep the abandoned traversal's row tables so the restart writes through them;
        -- every value is re-read from the frame.
        sweep.rowPool = sweep.work.rows
        sweep.work = nil
        -- A cursor or chain armed under the old generation cannot speak for the new list.
        sweep.readinessResume = nil
        sweep.readinessRecheckScheduled = false
    end

    local numBatch, numTotal = auctionItemCounts("list")
    -- The raw total, before defaulting (as recordListingTotal keeps it): the progress
    -- readout must not fabricate one.
    local readableTotal = tonumber(numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch

    -- The crawl this download was bid from, or nil once the crawl is retired. Several
    -- rules below differ inside a wait, where no budget may end the visit.
    local awaiting = sweep.crawl and sweep.crawl.awaitingDownload
    if awaiting then
        -- The client answered something: tells "the frame never changed" apart from
        -- "nothing came back" when the wait runs out.
        awaiting.sawFrame = true
        local record = visitLog()
        if record and not record.getAllFirstEventAt then
            record.getAllFirstEventAt = BBB:ServerNow()
        end
    end

    if sweep.bidBatch and numBatch == sweep.bidBatch and numTotal == sweep.bidTotal then
        -- The frame reads exactly as it did at the bid: the player's own browse re-fired,
        -- which must not be exported as a getAll. Charged to the refusal budget.
        sweep.refusedFrames = sweep.refusedFrames + 1
        -- Only inside a wait, where SCAN_GETALL_WAIT is the one bound; the readiness poll
        -- notices a download the client fills without another event.
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    -- HARD INVARIANT: a frame no wider than one page is never the whole-market download,
    -- whatever budget has run out (the client re-fires this event over the crawl's last
    -- page). Scoped to a sweep that banked a page (sweep.pageBatchSeen), so it outlives the
    -- retirement; a sweep with no page is exempt, as a small realm's market is page-wide.
    if numBatch > 0
        and (awaiting or (sweep.scanType == "getAll" and sweep.pageBatchSeen))
        and numBatch <= math.max((sweep.crawl and sweep.crawl.pageBatchSeen) or 0,
            sweep.pageBatchSeen or 0, pageRowLimit())
    then
        if awaiting then
            scheduleGetAllReadinessRecheck(scanGeneration)
            return
        end
        -- Outside a wait the refusal has its own bound: the watchdog stands down while a
        -- readiness chain is armed, so re-arming forever would wedge the sweep.
        sweep.refusedFrames = sweep.refusedFrames + 1
        if sweep.refusedFrames < scanMaxEvents() then
            scheduleGetAllReadinessRecheck(scanGeneration)
        else
            settleRefusedDownload("page-wide-frame")
        end
        return
    end
    -- Past the correlation guard, so this frame is ours. The readiness budget measures row
    -- resolution, so it is not spent inside a wait over an empty frame.
    if not (awaiting and numBatch == 0) then
        sweep.readinessEvents = sweep.readinessEvents + 1
    end

    -- getAll completes when the whole set is present (numBatch >= numTotal); the
    -- readiness probe runs through the chunked worker below.
    if awaiting and numBatch == 0 then
        -- The download has not landed: poll on the readiness chain, which notices a frame
        -- filled without another event, and let SCAN_GETALL_WAIT end the wait.
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    if awaiting then
        -- THE DOWNLOAD: commit the crawl's rows, park its cursor, then retire it. Commit
        -- first: the checkpoint lives only in memory, and a close mid-traversal settles
        -- nothing once the crawl is gone; the larger traversal later replaces this fragment.
        -- Silent, and skipped for a crawl that banked no page of its own. Park so a dying
        -- traversal leaves the crawl's reading (recorded: the park fails closed silently).
        -- Retire so no second finisher can store the crawl's subset over the download.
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
            -- The keep-better guard can refuse this fragment, so the record says whether
            -- it landed, and prices are adopted only where it did.
            adoptScanPrices(sweep.crawl, committed)
            noteVisit("retirementStored", committed and true or false)
            if not committed then
                noteVisit("retirementRefusedWhy", why)
            end
        end
        local parked = saveResumePoint(sweep.crawl, sweep.startedAt) and true or false
        noteVisit("parkedAtRetirement", parked)
        -- What the traversal's endings report if it stores nothing of its own
        -- (settleOnRetiredCrawl), counted the way finishPagedSweep counts.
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
        -- The capture window re-opens here (one frame read now; the consent bound and
        -- ingest bucketing read sweep.startedAt). A nil clock keeps the previous value.
        local downloadReadAt = BBB:ServerNow()
        if downloadReadAt then sweep.startedAt = downloadReadAt end
        noteVisit("getAllOutcome", "landed")
        noteVisit("getAllLandedAt", BBB:ServerNow())
        -- Stamped on every exit: getAllEndedAt - getAllIssuedAt is how long the realm
        -- took to answer.
        noteVisit("getAllEndedAt", BBB:ServerNow())
        noteVisit("getAllBatch", numBatch)
        noteVisit("getAllTotal", readableTotal)
        notifyScanState()
    end
    -- "Is the frame finished filling?" is asked of the defaulted total, or a client that
    -- publishes none would spend the readiness budget and force unresolved rows.
    local frameHoldsAdvertisedSet = numBatch >= numTotal
    -- "May this export claim the whole market?" needs a readable total; a defaulted one
    -- would make the claim vacuously true over any frame.
    local complete = readableTotal ~= nil and numBatch >= readableTotal
    local force = sweep.readinessEvents >= scanMaxEvents()
    -- This frame differs from the one the player left behind, so it is ours.
    sweep.bidBatch, sweep.bidTotal = nil, nil
    framePage = nil -- a getAll fills the frame with the whole listing, not a page
    -- Neither "not ready" arm may return with nothing pending: re-read on the bounded
    -- chain, which forces the traversal once spent (above the getAll batch cap the frame
    -- reads numBatch < numTotal forever).
    if numBatch == 0 and not force then
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    if not frameHoldsAdvertisedSet and not force then
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    -- Resume the readiness probe where it stalled only on our own bounded re-read of an
    -- unchanged frame; a real list-update means the client rebuilt the listing.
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
        -- The readiness question, not the wire one.
        phase = (frameHoldsAdvertisedSet and numBatch > 0) and "probe" or "extract",
        index = (frameHoldsAdvertisedSet and numBatch > 0) and probeFrom or 1,
        numBatch = numBatch,
        -- The advertised total defaulted to the batch, which the readiness re-read
        -- correlates on; the envelope takes `listingsTotal`.
        numTotal = numTotal,
        -- Its readable twin, nil when the client published none (as on the crawl).
        listingsTotal = readableTotal,
        -- Whether the whole advertised set was present; a forced traversal is a slice
        -- however complete the frame looked.
        complete = complete,
        force = force,
        rows = {},
        -- Fed as rows are emitted, so the store takes finished chunks (a getAll's rows
        -- are its export).
        packer = shared.records.newPacker(),
    }
    scheduleScanWork(scanGeneration)
end

-- Per-page handler for the paged crawl: a list-update answers the page just queried;
-- stale updates are ignored while the crawl steps aside.
function BBB:OnPagedListUpdate()
    local crawl = sweep.crawl
    if not crawl then return end
    if crawl.parked or crawl.restartRequested or nowSeconds() < crawl.yieldUntil then
        return -- stepping aside for the player; the resume tick re-queries our page
    end
    -- The batch is read only where the width rule applies: no extraction running.
    local verdict = admitPageFrame(crawl,
        not sweep.work and auctionItemCounts("list") or nil, "event")
    -- A late whole-market download is refused, never consumed or charged.
    if verdict == "refuse-wide" then return end
    if verdict == "give-up" then
        finishPagedSweep("page-unanswered")
        return
    end
    if verdict == "wait" then
        -- Not our answer yet: leave responsePending armed and poll on the bounded chain.
        if not crawl.recheckScheduled then schedulePagedPageRecheck(scanGeneration) end
        return
    end
    local repeatFrame = verdict == "retracted"
    crawl.responsePending = false
    if sweep.work then
        -- A list-update mid-traversal: re-read the current page and keep the banked ones.
        rereadInterruptedPage(crawl)
        return
    end
    crawl.pageEvents = (crawl.pageEvents or 0) + 1
    local force = crawl.pageEvents >= scanMaxEvents()

    local numBatch, numTotal = auctionItemCounts("list")
    -- The RAW second return, before the defaulting below (see pagedPageRecheck).
    recordListingTotal(crawl, numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch

    if numBatch == 0 then
        -- An empty batch is terminal only when (a) the AH is empty, (b) we hold every
        -- advertised row, or (c) the per-page budget is spent; otherwise re-read on a timer.
        -- (a) needs a crawl that banked nothing: a live frame reads (0, 0) until the server
        -- replies, which would settle a resumed crawl as empty and drop its cursor.
        local emptyListing = numTotal == 0 and (crawl.pagesSeen or 0) == 0
        -- (a) and (b) — the two ways this branch reaches the END of the listing —
        -- named apart from (c), so the labels below can be conjoined with them.
        local reachedEnd = emptyListing or (numTotal > 0 and crawl.seen >= numTotal)
        if reachedEnd or force then
            finishAtListingEnd(reachedEnd)
        elseif not crawl.recheckScheduled then
            -- One recheck chain per burst of empty updates.
            schedulePagedPageRecheck(scanGeneration)
        end
        return
    end

    -- A retracted frame still holds its page, so framePage keeps it (as pagedPageRecheck does).
    if not repeatFrame then framePage = crawl.page end
    crawl.preFrame = nil
    beginPageWork(numBatch, force, repeatFrame)
end
