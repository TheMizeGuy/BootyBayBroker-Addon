-- AHCoordinator.lua — the single arbitration layer over the client's one auction query
-- slot, for everything but the scanner's crawl: whose turn it is, which response belongs
-- to which request, when a snapshot stops being trustworthy, and the visit's search
-- budget. The legacy house has one shared query slot and listing frame; the modern house
-- serialises requests through the throttled-message system under a rate, so the two are
-- arbitrated differently. It never reads a row or builds a query (AHSearch.lua, AHBuy.lua).
-- Invariants:
-- 1. Integrity is origin-independent, pacing is not: any QueryAuctionItems whose
--    fingerprint is not the active request's invalidates our snapshot, the crawl's own
--    page included.
-- 2. BBB.AH_SELF_QUERY_DEPTH (declared here, read by Scanner's OnForeignAuctionQuery)
--    suppresses only the yield apparatus, so our searches never spend the crawl's
--    step-aside budget.
-- 3. A response is claimed, never assumed: list-update events are uncorrelated, so both
--    lanes carry preconditions, and a zero-row answer behind a stranger's event refuses
--    `search_shape_unverified` rather than reporting sold out.
-- 4. Never a scan: results are never banked, exported, uploaded or a refresh signal.
-- Loads on every flavor; every client call is feature-detected and pcall'd.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Each `X or default`. The legacy figures are floors, never bounds: the client's
-- CanSendAuctionQuery() is the real gate.

-- The kill switch (D-H). Default ON, read at CALL time, and it grants nothing:
-- with it off every request refuses `adapter_disabled` and the surfaces say so.
BBB.AH_COORDINATOR_ENABLED = BBB.AH_COORDINATOR_ENABLED ~= false

-- How long (seconds) our requests step aside after a genuinely foreign legacy query: half
-- the scanner's SCAN_USER_YIELD, since a targeted search is one page with a player waiting.
BBB.AHC_USER_YIELD = BBB.AHC_USER_YIELD or 5

-- The ceiling on one yield episode, however many foreign queries refresh it, or a stream
-- of refreshes starves the consumer (as SCAN_MAX_YIELD_DEFERRAL bounds the crawl).
BBB.AHC_MAX_YIELD = BBB.AHC_MAX_YIELD or 30

-- Our own floor between two legacy coordinator queries, under the client's gate.
BBB.AHC_LEGACY_MIN_INTERVAL = BBB.AHC_LEGACY_MIN_INTERVAL or 0.5

-- How long a request may go unanswered before it is cancelled. No callback may
-- outlive its request.
BBB.AHC_RESPONSE_TIMEOUT = BBB.AHC_RESPONSE_TIMEOUT or 8

-- The minimum interval between two P1 (surface refresh) requests.
BBB.AHC_REFRESH_MIN = BBB.AHC_REFRESH_MIN or 3

-- The modern rolling window: at most CALLS throttled-message calls in any trailing WINDOW
-- seconds, RequestMore* included (a refilling token bucket would admit 120 in the first
-- minute, over the documented 100). The window is the coordinator's lanes; a watch
-- search (band W) keeps its own ledger under the client's count of sent messages,
-- AHWatch.lua.
BBB.AHC_MODERN_WINDOW = BBB.AHC_MODERN_WINDOW or 60
BBB.AHC_MODERN_WINDOW_CALLS = BBB.AHC_MODERN_WINDOW_CALLS or 60

-- The modern gate (IsThrottledMessageSystemReady) is shut for the round trip of every
-- throttled message anybody sends and names no countdown, so a refusal on it hands back
-- AHC_THROTTLE_RECHECK as its retry and the coordinator re-reads the gate on that interval
-- (a server may never fire the ready event, and the legacy gate has none). One chain at a
-- time; past AHC_THROTTLE_RECHECK_MAX reads it slows to AHC_THROTTLE_RECHECK_SLOW rather
-- than stopping, so a painted refusal is always ended.
BBB.AHC_THROTTLE_RECHECK = BBB.AHC_THROTTLE_RECHECK or 1
BBB.AHC_THROTTLE_RECHECK_MAX = BBB.AHC_THROTTLE_RECHECK_MAX or 120
BBB.AHC_THROTTLE_RECHECK_SLOW = BBB.AHC_THROTTLE_RECHECK_SLOW or 10

-- The visit budget, spent across EVERY lane per auction-house visit
-- (`ECONOMY_MAX_TARGETED_SEARCHES_PER_VISIT`) on the clients it binds on
-- (Constants.lua `AHVisitUncounted`). Published here and REPORTED elsewhere: this file
-- owns the counter, not the sentence.
BBB.AHC_VISIT_SEARCH_BUDGET = BBB.AHC_VISIT_SEARCH_BUDGET or 60

-- How long a P0 asks the crawl to stand aside, clamped again by SCAN_MAX_YIELD_DEFERRAL:
-- an unbounded pause would park the contribution sweep.
BBB.AHC_PAUSE_SCAN_SECONDS = BBB.AHC_PAUSE_SCAN_SECONDS or 8

-- Row extraction norms: AHC_ROWS_PER_TURN is enforced here, at delivery;
-- AHC_WORK_BUDGET_MS is published for the adapters, which own the read, and the read's
-- real cost is measured in AHCoordinatorState().readSeconds.
BBB.AHC_ROWS_PER_TURN = BBB.AHC_ROWS_PER_TURN or 500
BBB.AHC_WORK_BUDGET_MS = BBB.AHC_WORK_BUDGET_MS or 2

-- ── The self-query marker ───────────────────────────────────────────────────
--
-- Incremented around any BBB-issued QueryAuctionItems and decremented in the same
-- protected span. Declared here because this file loads on every client and Scanner.lua
-- does not. It gates pacing and classification only, never frame integrity.
BBB.AH_SELF_QUERY_DEPTH = BBB.AH_SELF_QUERY_DEPTH or 0

-- The priority bands, lower first. P2 is the crawl, never queued here, listed so the
-- scheme reads whole. W is a watch search, which yields to every other band and preempts
-- none.
local BANDS = { P0 = 0, P0b = 1, P1 = 2, P2 = 3, W = 4 }
BBB.AHC_BANDS = BANDS

-- The closed readiness set (§9.2A2). A reason outside it is a sentence no surface
-- has, so the vocabulary is asserted rather than assumed.
local READY_REASONS = {
    "ah_closed", "combat", "throttled", "generation_unknown",
    "adapter_disabled", "unsupported_client",
}
BBB.AHC_READY_REASONS = READY_REASONS

-- Why a request ended without a result. Each names a distinct client fact.
local CANCEL_REASONS = {
    "ah_closed", "combat", "surface_hidden", "task_changed", "plan_replaced",
    "reload", "adapter_disabled", "timeout", "invalidated_foreign",
    "invalidated_generation", "cancelled",
}
BBB.AHC_CANCEL_REASONS = CANCEL_REASONS

local CANCEL_REASON_SET = {}
for _, reason in ipairs(CANCEL_REASONS) do CANCEL_REASON_SET[reason] = true end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- A protected read of a published accessor: ok plus the value, never a raise (click
-- handlers and another addon's QueryAuctionItems frame reach here).
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- The frame clock; a client with neither answers 0, which opens every interval: an
-- unreadable clock must not hold a player's button shut.
local function nowSeconds()
    if callable(_G.GetTimePreciseSec) then
        local ok, value = pcall(_G.GetTimePreciseSec)
        if ok and type(value) == "number" then return value end
    end
    if callable(_G.GetTime) then
        local ok, value = pcall(_G.GetTime)
        if ok and type(value) == "number" then return value end
    end
    return 0
end

-- ── Session state ───────────────────────────────────────────────────────────
--
-- Per session, never saved: a saved epoch would let yesterday's response be claimed today.
local requestSeq = 0
local epoch = 0
local active = nil            -- the one in-flight request, or nil
local snapshot = nil          -- the rows the last claimed response produced
local visitSearches = 0       -- searches this visit, spent against AHC_VISIT_SEARCH_BUDGET
local pauseCalls = 0          -- PauseScanForPlayerAction calls this run
local runToken = nil          -- the P0b list run that owns those pause calls
local lastLegacyQueryAt = nil
local lastRefreshAt = nil
local modernSpend = {}        -- frame-clock stamps of our throttled-message calls
local modernAllowanceUntil = nil  -- a DROPPED message halves the window until here
local gateWaiting = false     -- a shut client gate was handed out as a refusal
local gateWatch = nil         -- the one armed re-read chain's token, or nil
local gateWaiter = nil        -- the ONE search parked on the modern gate, or nil
local yieldUntil = nil
local yieldEpisodeStart = nil
local deferred = nil          -- the ONE P0 queued behind an open yield window
local generationLatch = nil   -- AUCTION_HOUSE_SCRIPT_DEPRECATED latches non-legacy
local generationView = nil    -- re-read on every AUCTION_HOUSE_SHOW, never cached
local visitOpen = nil         -- our own three-state view of the visit
local legacyHookInstalled = false
local eventFrame = nil
local foreignResultsFor = nil      -- the request a NON-matching modern event landed in
local readSeconds = 0              -- what the last adapter read cost, measured
local rowsTruncated = false        -- whether AHC_ROWS_PER_TURN bound that read
local wired = false

-- Forward declarations: the response-event arming is defined beside its frame.
local armResponseEvents, disarmResponseEvents

-- ── Generation ──────────────────────────────────────────────────────────────
--
-- BBB:AuctionGeneration() (Constants.lua) is the sole discriminator, consumed here. This
-- file adds the session latch (a script-deprecated answer is final) and re-reads on every
-- AUCTION_HOUSE_SHOW, since a realm can roll over between visits.
local function readGeneration(self)
    if generationLatch then return generationLatch end
    local ok, value = guarded(self.AuctionGeneration, self)
    if not ok or type(value) ~= "string" then return "unknown" end
    return value
end

-- The generation being arbitrated for: `legacy`, `modern` or `unknown`.
function BBB:AHGeneration()
    if generationView == nil then generationView = readGeneration(self) end
    return generationView
end

-- A generation change invalidates whatever is in flight: the adapter that issued
-- it no longer describes the client (§9.2H).
local function refreshGeneration(self)
    local seen = readGeneration(self)
    if generationView ~= nil and seen ~= generationView then
        epoch = epoch + 1
        if active then self:AHCancel(active.id, "invalidated_generation") end
    end
    generationView = seen
    return seen
end

-- ── Readiness (§9.2A2) ──────────────────────────────────────────────────────

-- Whether an auction house is open: the scanner's three-state read where it ships and was
-- wired, else our own view. The scanner's nil ("not yet seen") falls through rather than
-- reading as closed.
local function auctionHouseOpen(self)
    local ok, state = guarded(self.IsAuctionHouseOpen, self)
    if ok and state ~= nil then return state and true or false end
    return visitOpen == true
end

-- Does this client publish the call the current generation's search lane makes? Presence
-- and generation must agree: the legacy globals stay exported on a modern-house client.
local function generationUsable(generation)
    if generation == "legacy" then
        return callable(_G.QueryAuctionItems)
    end
    if generation == "modern" then
        local ns = _G.C_AuctionHouse
        return type(ns) == "table" and callable(ns.SendSearchQuery)
    end
    return false
end

-- Whether a coordinator request may go out now, and why not: the reason (one of
-- BBB.AHC_READY_REASONS) and, for one that expires, the seconds to wait. Cheapest checks
-- first: our own switches, then generation and API, then the visit, combat and pacing.
-- `family`, when given, also needs its own kill switch on. `unpaced` skips the pacing
-- gate, for a section with nothing to search (it must not arm a wait on the client gate).
function BBB:AHReady(family, unpaced)
    if BBB.AH_COORDINATOR_ENABLED ~= true then return false, "adapter_disabled" end
    if family ~= nil then
        local ok, enabled = guarded(self.ActionFamilyEnabled, self, family)
        if not ok or enabled ~= true then return false, "adapter_disabled" end
    end
    local generation = self:AHGeneration()
    if generation ~= "legacy" and generation ~= "modern" then
        return false, "generation_unknown"
    end
    if not generationUsable(generation) then return false, "unsupported_client" end
    if not auctionHouseOpen(self) then return false, "ah_closed" end
    -- "closed": a guessed "out of combat" arms a button the client refuses.
    if BBB.ActionKit.inCombat("closed") then return false, "combat" end
    if unpaced == true then return true, nil, nil end
    local paced, reason, retryAfter = self:AHPacingReady(generation)
    if not paced then return false, reason, retryAfter end
    return true, nil, nil
end

-- The player-facing sentence for a readiness reason, resolved at call time: one home, so
-- every surface explains a refusal alike. A gate our own scan holds shut is named as that, in
-- the words the bags list's rows have for it.
function BBB:AHReadyText(reason)
    if reason == "ah_closed" then
        return BBB.LocaleLabel("AHC_NOT_READY_AH_CLOSED",
            "open the auction house first")
    elseif reason == "combat" then
        return BBB.LocaleLabel("AHC_NOT_READY_COMBAT",
            "not while you are in combat")
    elseif reason == "throttled" and self:AHScanHoldsHouse() then
        return BBB.LocaleLabel("AH_POST_DEFER_SCAN_RUNNING",
            "a market scan is running; your searches wait for it")
    elseif reason == "throttled" then
        return BBB.LocaleLabel("AHC_NOT_READY_THROTTLED",
            "the auction house is throttling; waiting for a turn")
    elseif reason == "generation_unknown" then
        return BBB.LocaleLabel("AHC_NOT_READY_GENERATION",
            "this addon does not recognise this auction house")
    elseif reason == "adapter_disabled" then
        return BBB.LocaleLabel("AHC_NOT_READY_DISABLED",
            "auction-house actions are switched off")
    elseif reason == "unsupported_client" then
        return BBB.LocaleLabel("AHC_NOT_READY_UNSUPPORTED",
            "this version of WoW does not let an addon act at the auction house")
    end
    return nil
end

-- ── Pacing (§9.2E) ──────────────────────────────────────────────────────────

-- How many calls the trailing window still admits; a dropped throttled message halves it
-- for the next minute.
local function modernAllowance(at)
    local calls = math.max(1, math.floor(tonumber(BBB.AHC_MODERN_WINDOW_CALLS) or 60))
    if modernAllowanceUntil and at < modernAllowanceUntil then
        calls = math.max(1, math.floor(calls / 2))
    end
    return calls
end

local function pruneModernSpend(at)
    local window = math.max(0, tonumber(BBB.AHC_MODERN_WINDOW) or 60)
    while #modernSpend > 0 and (at - modernSpend[1]) >= window do
        table.remove(modernSpend, 1)
    end
end

-- ── The client gate's way back open ─────────────────────────────────────────
--
-- A refusal on the client's own gate is waited on, so a surface that painted it repaints
-- when the gate reopens instead of reading a round trip as a spent visit. Both gates: the
-- modern IsThrottledMessageSystemReady() and the legacy CanSendAuctionQuery(). Only the
-- modern refusal carries a countdown and can park a search; a legacy `false` is an answer
-- to its consumers, not a delay.

local function recheckSeconds()
    local seconds = tonumber(BBB.AHC_THROTTLE_RECHECK) or 1
    if seconds ~= seconds or seconds <= 0 then seconds = 1 end
    return seconds
end

-- The re-read interval once the fast reads are spent: slower, never faster.
local function slowRecheckSeconds()
    local seconds = tonumber(BBB.AHC_THROTTLE_RECHECK_SLOW) or 10
    if seconds ~= seconds or seconds <= 0 then seconds = 10 end
    return math.max(seconds, recheckSeconds())
end

-- The gate as the client reads it now, for `generation`; absent or raising reads open.
local function clientGateOpen(generation)
    if generation == "legacy" then
        local ok, canSend = guarded(_G.CanSendAuctionQuery)
        return not (ok and canSend == false)
    end
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" or not callable(ns.IsThrottledMessageSystemReady) then
        return true
    end
    local ok, ready = pcall(ns.IsThrottledMessageSystemReady)
    if not ok then return true end
    return ready ~= false
end

local function currentGateOpen(self)
    local ok, generation = guarded(self.AHGeneration, self)
    return clientGateOpen(ok and generation or nil)
end

-- Our whole-market scan the house has not answered yet, by its visit's start, or nil: on Retail
-- and WoW Forever the game takes no other request until it does.
local function scanOut(self)
    local okClient, uncounted = guarded(BBB.AHVisitUncounted, BBB)
    if not okClient or uncounted ~= true then return nil end
    local ok, scan = guarded(self.ReplicateScanState, self)
    if not ok or type(scan) ~= "table" or scan.requested ~= true or scan.read == true then
        return nil
    end
    local okLast, last = guarded(self.ReplicateLastVisit, self)
    return okLast and type(last) == "table" and last.visitStartedAt or true
end

-- The scan a message of ours has gone out past (AHTakeToken, over an open gate): what shuts the
-- gate after that is not that scan.
local passedScan = nil

--- Whether an unanswered whole-market scan of ours is what the game holds other requests for. One
--- the house ignores leaves the gate open, and holds nothing.
function BBB:AHScanHoldsHouse()
    if currentGateOpen(self) then return false end
    local out = scanOut(self)
    return out ~= nil and out ~= passedScan
end

-- The surfaces that read BBB:AHReady, by their refresh method; each is asked for, since
-- each ships in its own file.
local READINESS_SURFACES = { "AuctioningRefresh", "CancelScanRefresh", "ShoppingRefresh" }

-- Tell every surface that painted the refusal to repaint, each in its own pcall.
local function announceReadiness(self)
    for _, method in ipairs(READINESS_SURFACES) do
        local fn = self[method]
        if callable(fn) then pcall(fn, self) end
    end
end

-- Hand the parked search its answer (true, or false plus the reason) and forget it; taken
-- off the slot first, because the continuation may park again.
local function releaseWaiter(reopened, reason)
    local waiter = gateWaiter
    gateWaiter = nil
    if callable(waiter) then pcall(waiter, reopened, reason) end
end

-- The wait is over. Only a refusal somebody was handed is worth a repaint. The surfaces
-- repaint first, over an open gate, and the parked search goes out after them (its own
-- query shuts the gate again).
local function reopenGate(self)
    if not gateWaiting then return false end
    gateWaiting = false
    gateWatch = nil
    announceReadiness(self)
    releaseWaiter(true)
    return true
end

-- The wait ends without the gate reopening (the visit ended, or the player cancelled).
local function abandonGateWait(reason)
    gateWaiting = false
    gateWatch = nil
    releaseWaiter(false, reason)
end

-- Arm the one re-read chain, if none is armed; each tick checks its own token.
local function armGateWatch(self)
    if gateWatch ~= nil then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return false end
    local token = { reads = 0 }
    local tick
    tick = function()
        if gateWatch ~= token then return end
        gateWatch = nil
        if not gateWaiting then return end
        -- The end of a visit ends the wait.
        if not auctionHouseOpen(self) then
            abandonGateWait("ah_closed")
            return
        end
        if currentGateOpen(self) then
            reopenGate(self)
            return
        end
        -- Past the fast reads the chain slows rather than stopping.
        token.reads = token.reads + 1
        local ceiling = math.max(1, math.floor(tonumber(BBB.AHC_THROTTLE_RECHECK_MAX) or 120))
        local interval = recheckSeconds()
        if token.reads >= ceiling then interval = slowRecheckSeconds() end
        gateWatch = token
        if not pcall(timer.After, interval, tick) then gateWatch = nil end
    end
    gateWatch = token
    if not pcall(timer.After, recheckSeconds(), tick) then
        gateWatch = nil
        return false
    end
    return true
end

-- A refusal on the client's own gate: remember it, and keep re-reading until it reopens.
local function refuseOnGate(self)
    gateWaiting = true
    armGateWatch(self)
end

-- The visit budget's ceiling on this client, or nil where none binds (Constants.lua
-- `AHVisitUncounted`: Retail and WoW Forever).
local function visitCeiling()
    local ok, uncounted = guarded(BBB.AHVisitUncounted, BBB)
    if ok and uncounted == true then return nil end
    return math.max(0, tonumber(BBB.AHC_VISIT_SEARCH_BUDGET) or 60)
end

local function visitSpent()
    local ceiling = visitCeiling()
    return ceiling ~= nil and visitSearches >= ceiling
end

--- Whether a `throttled` answer now is a wait on the client's own gate rather than a
--- spent visit: false once the budget is spent, and false over a gate already open.
function BBB:AHGateWaiting()
    if not gateWaiting then return false end
    if visitSpent() then return false end
    return not currentGateOpen(self)
end

--- Park one continuation on the client's gate: `fn(true)` once it reopens, `fn(false,
--- reason)` if the visit ends or the player cancels first. Answers whether it parked
--- (only while a gate refusal is outstanding). One slot; only modern refusals park.
function BBB:AHAwaitGate(fn)
    if not callable(fn) or not self:AHGateWaiting() then return false end
    gateWaiter = fn
    armGateWatch(self)
    return true
end

-- Whether the pacing gate for `generation` is open, without spending. Answers that, the
-- word `throttled`, and for a wait that frees itself the seconds worth waiting. A spent
-- visit budget answers no figure (only reopening the house frees it), nor does a legacy
-- gate refusal.
function BBB:AHPacingReady(generation)
    if visitSpent() then return false, "throttled", nil end
    local at = nowSeconds()
    if generation == "legacy" then
        -- The foreign-query yield, a pacing fact (legacy only; see openYieldWindow).
        if yieldUntil and at < yieldUntil then
            return false, "throttled", yieldUntil - at
        end
        -- The client's own gate is obeyed unconditionally (it reports contention, not a
        -- countdown), and waited on for its reopen.
        local ok, canSend = guarded(_G.CanSendAuctionQuery)
        if ok and canSend == false then
            refuseOnGate(self)
            return false, "throttled", nil
        end
        local floor = math.max(0, tonumber(BBB.AHC_LEGACY_MIN_INTERVAL) or 0)
        if lastLegacyQueryAt and (at - lastLegacyQueryAt) < floor then
            return false, "throttled", floor - (at - lastLegacyQueryAt)
        end
        return true, nil, nil
    end
    if generation == "modern" then
        -- Absent: cannot tell, and the window is the only gate. False: the client refuses
        -- for now, so the refusal carries the re-read interval and the reopen is waited on.
        local ns = _G.C_AuctionHouse
        if type(ns) == "table" and callable(ns.IsThrottledMessageSystemReady) then
            local ok, ready = pcall(ns.IsThrottledMessageSystemReady)
            if ok and ready == false then
                refuseOnGate(self)
                return false, "throttled", recheckSeconds()
            end
        end
        pruneModernSpend(at)
        local allowance = modernAllowance(at)
        if #modernSpend >= allowance then
            local window = math.max(0, tonumber(BBB.AHC_MODERN_WINDOW) or 60)
            return false, "throttled", math.max(0, window - (at - modernSpend[1]))
        end
        return true, nil, nil
    end
    return false, "throttled", nil
end

-- Charge one throttled-message call against the modern window, or one legacy query
-- against the floor. Every server request goes through here, RequestMore* included (up to
-- three calls per modern search). Answers whether a token was spent, else the refusal
-- and the seconds until the gate reopens.
function BBB:AHTakeToken(generation)
    generation = generation or self:AHGeneration()
    local open, reason, retryAfter = self:AHPacingReady(generation)
    if not open then return false, reason, retryAfter end
    local at = nowSeconds()
    if generation == "legacy" then
        lastLegacyQueryAt = at
    else
        modernSpend[#modernSpend + 1] = at
        passedScan = scanOut(self)
    end
    visitSearches = visitSearches + 1
    return true, nil, nil
end

--- How many targeted searches this visit has spent, and the ceiling: nil where no count of
--- searches ends a visit (Constants.lua `AHVisitUncounted`).
function BBB:AHVisitSearchBudget()
    return visitSearches, visitCeiling()
end

--- How many throttled-message calls the trailing window is currently holding.
function BBB:AHModernWindowSpend()
    pruneModernSpend(nowSeconds())
    return #modernSpend
end

--- How many it admits now: half for the minute after a dropped message.
function BBB:AHModernWindowAllowance()
    return modernAllowance(nowSeconds())
end

-- ── The foreign-query yield, legacy only ────────────────────────────────────
--
-- Invalidation asks "is this hook fire the request I own?" (a fingerprint compare,
-- independent of AH_SELF_QUERY_DEPTH, so the crawl's page invalidates us too). Yielding
-- asks "was this somebody outside this addon?" (depth 0); only then does a window open.
-- The modern generation has no yield: its requests are serialised, and Blizzard's UI
-- publishes result events continuously.
local function openYieldWindow(at)
    local window = math.max(0, tonumber(BBB.AHC_USER_YIELD) or 5)
    local ceiling = math.max(0, tonumber(BBB.AHC_MAX_YIELD) or 30)
    if not yieldEpisodeStart or (yieldUntil or 0) <= at then
        yieldEpisodeStart = at
    end
    local wanted = at + window
    local capped = yieldEpisodeStart + ceiling
    if wanted > capped then wanted = capped end
    if wanted < (yieldUntil or 0) then wanted = yieldUntil end
    yieldUntil = wanted
    return yieldUntil
end

--- Whether a foreign search currently holds the slot, and until when.
function BBB:AHYieldState()
    local at = nowSeconds()
    if not yieldUntil or at >= yieldUntil then return false, nil end
    return true, yieldUntil - at
end

-- The fingerprint of one legacy query (name, exact match, page): what tells our request
-- apart from any other consumer's on the shared slot.
local function fingerprint(name, exactMatch, page)
    return ("%s|%s|%s"):format(
        tostring(name or ""), exactMatch and "1" or "0", tostring(tonumber(page) or 0))
end

-- ── Requests (§9.2C, §9.2G) ─────────────────────────────────────────────────

local function finish(self, request, ok, result, reason)
    if active == request then
        active = nil
        -- The completion events go with their request: none is registered in between.
        if disarmResponseEvents then disarmResponseEvents() end
    end
    request.done = true
    if ok then
        snapshot = result
        -- The post lane hears that the item was read again, before the asker's own answer;
        -- so does Shopping, whose lines keep readings of their own.
        if type(request.itemKey) == "table" and callable(BBB.OnAHResultClaimed) then
            pcall(BBB.OnAHResultClaimed, BBB, request.itemKey, request.family)
        end
        if type(request.itemKey) == "table" and callable(BBB.ShoppingResultClaimed) then
            pcall(BBB.ShoppingResultClaimed, BBB, request.itemKey, request.family, request.band)
        end
    else
        snapshot = nil
    end
    if callable(request.onDone) then
        pcall(request.onDone, ok, result, reason)
    end
end

-- The response deadline, re-checked against the request when it fires, so a request that
-- completed costs one read rather than a spurious cancel.
local function armDeadline(self, request)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return end
    local seconds = math.max(0,
        tonumber(request.timeout) or tonumber(BBB.AHC_RESPONSE_TIMEOUT) or 8)
    pcall(timer.After, seconds, function()
        if request.done then return end
        if active ~= request then return end
        pcall(BBB.AHCancel, BBB, request.id, "timeout")
    end)
end

-- Submit one request: the coordinator decides whether it may go out, raises the
-- self-query depth around the adapter's client call, and owns the response.
--
-- `spec` carries:
--   band        "P0" | "P0b" | "P1" | "W" (P2 is the crawl and is never queued here)
--   family      the action family whose kill switch also gates it, or nil
--   itemKey     the modern lane's correlation key ({ itemID = n, ... })
--   exactKey    true when only an event under `itemKey`'s four cells answers it
--   versionKey  true when an item event answers it only under `itemKey`'s item, suffix
--               and pet species (the level is the game's to fill in); a commodity
--               event's plain item id still answers it by that id
--   name        the legacy lane's search text
--   exactMatch  the legacy lane's exact-match flag
--   page        the legacy page index
--   issue       function(request) — the adapter's own client call. Required.
--   read        function(request) — the adapter's row read, called once the
--               response is claimed. Optional; a request with none delivers the
--               completion and no rows.
--   onDone      function(ok, result, reason)
--   runToken    a P0b list run's identity, so its ONE pause call is per run
--   resume      true when `issue` asks the modern client for MORE of a set it
--               already holds, so the append event (`*_SEARCH_RESULTS_ADDED`) is
--               what answers it
--   timeout     band W only: the seconds an unanswered request lives before it is
--               cancelled `timeout`, in place of AHC_RESPONSE_TIMEOUT
--   browse      band W only: a category browse (a query or a further page), answered by
--               the browse events through BBB:AHRequestAnswered alone, never by an item
--               or commodity event
--
-- Band W is refused `throttled` while anything is in flight or the client's gate reads
-- shut, and never waits on that gate, spends the window or the visit budget, or pauses
-- the crawl: its pacing is AHWatch.lua's own.
--
-- Answers the request's id, or a readiness or band refusal where nothing was submitted.
function BBB:AHRequest(spec)
    if type(spec) ~= "table" then return nil, "adapter_disabled" end
    local band = spec.band or "P0"
    if BANDS[band] == nil or band == "P2" then return nil, "adapter_disabled" end
    if not callable(spec.issue) then return nil, "adapter_disabled" end
    local watch = band == "W"
    if spec.browse and not watch then return nil, "adapter_disabled" end

    local ready, reason, retryAfter = self:AHReady(spec.family, watch)
    if not ready then
        -- A P0 inside a yield window is queued, not dropped: exactly one re-attempt is
        -- armed for when the window closes, and a second refusal is returned, since a
        -- self-re-arming retry against a refreshing window would starve.
        if band == "P0" and reason == "throttled" and retryAfter and retryAfter > 0
            and not spec.__deferredOnce
        then
            local timer = _G.C_Timer
            if type(timer) == "table" and callable(timer.After) then
                spec.__deferredOnce = true
                deferred = spec
                pcall(timer.After, retryAfter, function()
                    if deferred ~= spec then return end
                    deferred = nil
                    pcall(BBB.AHRequest, BBB, spec)
                end)
            end
        end
        return nil, reason, retryAfter
    end

    local at = nowSeconds()
    local generation = self:AHGeneration()

    -- The gate is read, never refused on: a refusal would set the wait every surface
    -- repaints on and that a player's search parks behind.
    if watch then
        if active then return nil, "throttled" end
        if not clientGateOpen(generation) then return nil, "throttled" end
    end

    -- P1 alone has a minimum interval (a refresh nobody pressed); P0b is exempt, or a long
    -- run would crawl.
    if band == "P1" then
        local floor = math.max(0, tonumber(BBB.AHC_REFRESH_MIN) or 3)
        if lastRefreshAt and (at - lastRefreshAt) < floor then
            return nil, "throttled"
        end
    end

    -- A P0 preempts whatever is in flight.
    if active then
        if BANDS[band] < BANDS[active.band] then
            self:AHCancel(active.id, "task_changed")
        else
            return nil, "throttled"
        end
    end

    if not watch then
        local spent, spendReason = self:AHTakeToken(generation)
        if not spent then return nil, spendReason end
    end

    requestSeq = requestSeq + 1
    local request = {
        id = requestSeq,
        epoch = epoch,
        band = band,
        family = spec.family,
        generation = generation,
        itemKey = spec.itemKey,
        exactKey = spec.exactKey == true,
        versionKey = spec.versionKey == true,
        name = spec.name,
        exactMatch = spec.exactMatch and true or false,
        page = tonumber(spec.page) or 0,
        read = spec.read,
        onDone = spec.onDone,
        runToken = spec.runToken,
        resume = spec.resume and true or false,
        timeout = watch and tonumber(spec.timeout) or nil,
        browse = spec.browse == true,
        issuedAt = at,
        observedFingerprint = false,
    }
    request.fingerprint = fingerprint(request.name, request.exactMatch, request.page)
    active = request
    snapshot = nil
    -- A stranger's results event is doubted only for the request it interrupted.
    foreignResultsFor = nil
    if band == "P1" then lastRefreshAt = at end

    -- A player-pressed request asks the crawl to stand aside once; on P0b once per run,
    -- since a pause per step would park the contribution sweep for the whole run.
    if band == "P0" then
        self:AHPauseCrawl()
    elseif band == "P0b" then
        local token = spec.runToken or "run"
        if runToken ~= token then
            runToken = token
            self:AHPauseCrawl()
        end
    end

    -- The completion events are armed before the client call: the modern client can
    -- answer inside SendSearchQuery.
    if armResponseEvents then armResponseEvents() end

    -- The self-query depth rises and falls in one protected span, or a raise would latch
    -- it and our own hook would class every later query of ours as foreign.
    BBB.AH_SELF_QUERY_DEPTH = (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) + 1
    local issued = pcall(spec.issue, request)
    BBB.AH_SELF_QUERY_DEPTH = math.max(0, (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 1) - 1)

    if not issued then
        finish(self, request, false, nil, "cancelled")
        return nil, "unsupported_client"
    end
    armDeadline(self, request)
    return request.id, nil
end

-- Cancel the in-flight request: clear the slot, mark it done (stopping its timer) and
-- drop the snapshot, so no live prices render against no action. `id` nil cancels
-- whatever is active; `reason` is one of BBB.AHC_CANCEL_REASONS.
function BBB:AHCancel(id, reason)
    if not CANCEL_REASON_SET[reason] then reason = "cancelled" end
    -- A search parked on the gate counts as active: a stop press must not be followed by
    -- a query when the gate reopens.
    if id == nil then releaseWaiter(false, reason) end
    local request = active
    if request == nil then
        snapshot = nil
        return false
    end
    if id ~= nil and request.id ~= id then return false end
    finish(self, request, false, nil, reason)
    return true
end

-- The end of a visit, read rather than heard: where Scanner.lua ships this file reads
-- BBB:IsAuctionHouseOpen(), so the teardown happens where the snapshot is consumed (as
-- Bridge.currentBucket expires at read time).
local function settleVisit(self)
    if snapshot == nil and active == nil then return end
    if auctionHouseOpen(self) then return end
    if active then self:AHCancel(active.id, "ah_closed") end
    snapshot = nil
end

--- The rows the last claimed response produced, or nil. Any cancellation, any
--- foreign invalidation, any generation change and the end of the visit clear it.
function BBB:AHSnapshot()
    settleVisit(self)
    return snapshot
end

--- The in-flight request's identity, or nil.
function BBB:AHActiveRequest()
    settleVisit(self)
    if not active then return nil end
    return {
        id = active.id, epoch = active.epoch, band = active.band, browse = active.browse,
        generation = active.generation, itemKey = active.itemKey,
        name = active.name, page = active.page, exactMatch = active.exactMatch,
    }
end

--- A diagnostic snapshot of the arbitration state; every value is a copy, so a surface
--- cannot steer the coordinator through it.
function BBB:AHCoordinatorState()
    local spent, budget = self:AHVisitSearchBudget()
    local yielding, remaining = self:AHYieldState()
    return {
        generation = self:AHGeneration(),
        epoch = epoch,
        active = self:AHActiveRequest(),
        hasSnapshot = self:AHSnapshot() ~= nil,
        visitSearches = spent,
        visitBudget = budget,
        modernWindow = self:AHModernWindowSpend(),
        yielding = yielding,
        yieldRemaining = remaining,
        -- A gate refusal not yet seen to reopen, and whether a search is parked on it.
        gateWaiting = gateWaiting,
        gateParked = gateWaiter ~= nil,
        pauseCalls = pauseCalls,
        -- The measured read cost, the adapters' budget, and whether the row cap bound.
        readSeconds = readSeconds,
        workBudgetMs = math.max(0, tonumber(BBB.AHC_WORK_BUDGET_MS) or 2),
        rowsTruncated = rowsTruncated,
        legacyHook = legacyHookInstalled,
        auctionHouseOpen = auctionHouseOpen(self),
        selfQueryDepth = tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0,
    }
end

-- ── The crawl hand-off ──────────────────────────────────────────────────────

-- Ask the scanner's crawl to stand aside for a player action (feature-detected: a
-- client may load no scanner), bounded here as well as inside the scanner. Answers
-- whether a pause was requested.
function BBB:AHPauseCrawl()
    if not callable(self.PauseScanForPlayerAction) then return false end
    local seconds = math.max(0, tonumber(BBB.AHC_PAUSE_SCAN_SECONDS) or 8)
    local ok = pcall(self.PauseScanForPlayerAction, self, seconds)
    if ok then pauseCalls = pauseCalls + 1 end
    return ok
end

--- Start a new P0b list run: its next P0b step spends the run's one pause call. A run
--- that never calls this still pauses once; this lets a second run in a visit pause too.
function BBB:AHBeginListRun()
    runToken = nil
end

-- ── Correlation and delivery ────────────────────────────────────────────────

-- Hand the reader's rows to the caller, in bounded turns inside a pcall: a raise in an
-- event handler would reach the client's frame dispatch.
local function deliver(self, request)
    if request.done or active ~= request then return end
    if request.epoch ~= epoch then
        finish(self, request, false, nil, "invalidated_generation")
        return
    end
    local rows = nil
    if callable(request.read) then
        local startedAt = nowSeconds()
        local ok, value = pcall(request.read, request)
        -- What the read cost, whether or not it succeeded.
        readSeconds = math.max(0, nowSeconds() - startedAt)
        if not ok then
            finish(self, request, false, nil, "cancelled")
            return
        end
        rows = value
    end
    -- The row budget, enforced here, and the truncation recorded, so a caller handed part
    -- of a result does not present it as the market.
    rowsTruncated = false
    if type(rows) == "table" then
        local cap = math.max(1, math.floor(tonumber(BBB.AHC_ROWS_PER_TURN) or 500))
        if #rows > cap then
            local trimmed = {}
            for i = 1, cap do trimmed[i] = rows[i] end
            rows = trimmed
            rowsTruncated = true
        end
    end
    finish(self, request, true, rows, nil)
end

-- The legacy lane's claim. Three preconditions, because the event carries no
-- correlation token of its own: the id/epoch pair still matches, the self-query
-- latch was true when the query left, and the hook observed OUR fingerprint.
local function claimLegacy(self)
    local request = active
    if not request or request.done then return end
    if request.generation ~= "legacy" then return end
    if request.epoch ~= epoch then
        finish(self, request, false, nil, "invalidated_generation")
        return
    end
    if not request.observedFingerprint then return end
    deliver(self, request)
end

-- The modern lane's claim: (1) the event's itemKey must equal the request's; (2) with no
-- usable key, the read is the identity check; (3) a non-matching event is ignored; (4) a
-- zero-row completion behind a non-matching event refuses `search_shape_unverified`.
local KEY_CELLS = { "itemID", "itemLevel", "itemSuffix", "battlePetSpeciesID" }
local VERSION_CELLS = { "itemSuffix", "battlePetSpeciesID" }

local function keyMatches(request, payload)
    if payload == nil then return nil end          -- no usable key: fall back
    local wanted = request.itemKey
    if type(wanted) ~= "table" then return nil end
    -- A keyed request (one version of an item) is answered under its own key alone: the
    -- house can still be answering another suffix of the same item.
    if request.exactKey then
        if type(payload) ~= "table" then return false end
        for _, cell in ipairs(KEY_CELLS) do
            local got, want = tonumber(payload[cell] or 0), tonumber(wanted[cell] or 0)
            if got == nil or got ~= want then return false end
        end
        return true
    end
    if type(payload) == "number" then
        return tonumber(wanted.itemID) == payload
    end
    if type(payload) ~= "table" then return nil end
    if payload.itemID == nil or wanted.itemID == nil then return nil end
    if tonumber(payload.itemID) ~= tonumber(wanted.itemID) then return false end
    if request.versionKey then
        for _, cell in ipairs(VERSION_CELLS) do
            if tonumber(payload[cell] or 0) ~= tonumber(wanted[cell] or 0) then return false end
        end
    end
    return true
end

-- The append events (`RequestMore*SearchResults`' answers), which answer only a
-- request that asked for more. Declared ahead of the claim that reads them.
local APPEND_EVENTS = {
    ITEM_SEARCH_RESULTS_ADDED = true,
    COMMODITY_SEARCH_RESULTS_ADDED = true,
}

-- The events that answer a browse request, and nothing else.
local BROWSE_EVENTS = {
    AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = true,
    AUCTION_HOUSE_BROWSE_RESULTS_ADDED = true,
}

local function claimModern(self, payload, event)
    local request = active
    if not request or request.done then
        -- No in-flight request: the modern generation has no shared slot, so no window.
        return
    end
    if request.generation ~= "modern" then return end
    if request.epoch ~= epoch then
        finish(self, request, false, nil, "invalidated_generation")
        return
    end
    -- An append answers only the request that asked for more; before a fresh query's
    -- answer it is the tail of somebody else's paging.
    if APPEND_EVENTS[event] and not request.resume then return end
    -- A browse has no item key: an item or commodity event is never its answer.
    if request.browse then
        foreignResultsFor = request.id
        return
    end
    local matched = keyMatches(request, payload)
    if matched == false then
        -- Ignored, and remembered against this request: the zero-row completion after it
        -- is the false-sold-out case. By request identity, not a timestamp:
        -- GetTimePreciseSec advances within a frame.
        foreignResultsFor = request.id
        return
    end
    -- No usable key: the read is the identity check (it addresses our own item). Which
    -- event answered travels to the reader: the client routes a search to the lane its
    -- item data names.
    request.answeredBy = event
    deliver(self, request)
end

-- Whether a zero-row completion may be reported as sold out. One-shot and scoped to the
-- request a stranger's event landed in: a new request clears it, and asking spends it.
-- Answers true when zero rows is trustworthy.
function BBB:AHZeroRowsTrustworthy()
    local doubted = foreignResultsFor
    foreignResultsFor = nil
    return doubted == nil
end

--- A watch request's answer heard outside the results events (AHWatch.lua attributes
--- a response-received or a results event the claim above does not take). Band W only:
--- a shipped band is answered by its own event alone. `payload`, when given, is the
--- event's item key or item id and must match. A browse request is answered by a browse
--- event alone, and a browse event answers nothing else. Answers whether it took the
--- answer.
function BBB:AHRequestAnswered(id, event, payload)
    local request = active
    if not request or request.done then return false end
    if request.id ~= id or request.band ~= "W" then return false end
    if (BROWSE_EVENTS[event] == true) ~= (request.browse == true) then return false end
    if request.epoch ~= epoch then
        finish(self, request, false, nil, "invalidated_generation")
        return false
    end
    if payload ~= nil and keyMatches(request, payload) == false then return false end
    request.answeredBy = event
    deliver(self, request)
    return true
end

-- ── Event edges ─────────────────────────────────────────────────────────────

--- The legacy post-hook, called for every QueryAuctionItems, ours included: integrity
--- first and unconditionally, pacing second and only for a genuinely foreign call.
function BBB:OnAHCoordinatorQuery(name, _minLevel, _maxLevel, page, _usable, _rarity,
        getAll, exactMatch)
    local at = nowSeconds()
    local seen = fingerprint(name, exactMatch, getAll and 0 or page)
    local request = active

    if request and not request.done and request.generation == "legacy" then
        if seen == request.fingerprint and not request.observedFingerprint then
            -- Ours, first match: the next AUCTION_ITEM_LIST_UPDATE is claimable.
            request.observedFingerprint = true
        elseif seen ~= request.fingerprint then
            -- Integrity, without consulting the depth: this query fills the frame ours
            -- would have, whoever asked.
            finish(self, request, false, nil, "invalidated_foreign")
        end
    end

    -- PACING, and only now. A query some BBB module issued is not the player
    -- claiming the slot, so it opens no window and refreshes none.
    if (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) > 0 then return end
    -- A legacy query on a realm resolved to modern opens no window.
    if self:AHGeneration() ~= "legacy" then return end
    openYieldWindow(at)
end

--- The legacy listing frame answered.
function BBB:OnAHCoordinatorListUpdate()
    claimLegacy(self)
end

--- The modern item lane answered. `payload` is the event's own `itemKey`.
function BBB:OnAHCoordinatorItemResults(event, payload)
    claimModern(self, payload, event)
end

--- The modern commodity lane answered. `payload` is the event's own itemID.
function BBB:OnAHCoordinatorCommodityResults(event, payload)
    claimModern(self, payload, event)
end

-- Our own messages that reach the client outside the coordinator, each told by its lane
-- while it is out: a post, a purchase (or a commodity purchase standing), a cancel and the
-- owned list's read. A lane that cannot be read counts as out: a drop then halves.
local OWN_SENDS = {
    { "AHPostQueueState", function(s) return type(s) == "table" and s.observing == true end },
    { "AHBuyState", function(s)
        return type(s) == "table" and (s.observing == true or s.purchase ~= nil)
    end },
    { "AHCancelObserving", function(s) return s == true end },
    { "OwnedAuctionsState", function(s) return type(s) == "table" and s.outstanding == true end },
}

local function ownSendOut(self)
    for _, lane in ipairs(OWN_SENDS) do
        local fn = self[lane[1]]
        if callable(fn) then
            local ok, state = pcall(fn, self)
            if not ok or lane[2](state) then return true end
        end
    end
    return false
end

--- The client dropped a throttled message: halve the window's allowance for the next minute
--- and let the surface say the auction house is throttling. The drop names no message, so on
--- Retail and WoW Forever (AHVisitUncounted) it is ours only while a message of ours is out:
--- a request of the coordinator's outside band W (a watch search or a page-by-page walk
--- spends no window), or a post, a purchase, a cancel or the owned list's read. A search
--- parked on the gate has sent nothing, so the message that gate holds for is one of those or
--- another sender's, and the parked search claims no drop by itself.
function BBB:OnAHCoordinatorThrottleDropped()
    local ok, uncounted = guarded(BBB.AHVisitUncounted, BBB)
    if ok and uncounted == true then
        local ours = (active ~= nil and not active.done and active.band ~= "W")
            or ownSendOut(self)
        if not ours then return end
    end
    local window = math.max(0, tonumber(BBB.AHC_MODERN_WINDOW) or 60)
    modernAllowanceUntil = nowSeconds() + window
end

--- The modern gate reopened (AUCTION_HOUSE_THROTTLED_SYSTEM_READY), believed only where
--- the client's own predicate agrees.
function BBB:OnAHCoordinatorThrottleReady()
    if not gateWaiting then return end
    if not currentGateOpen(self) then return end
    reopenGate(self)
end

--- The realm's legacy auction script is deprecated: latch non-legacy for the
--- session, over every rung of the discriminator.
function BBB:OnAHCoordinatorScriptDeprecated()
    generationLatch = "modern"
    refreshGeneration(self)
end

--- A new auction-house visit: the generation is re-read, the budget is fresh, and no
--- yield episode is inherited.
function BBB:OnAHCoordinatorShow()
    visitOpen = true
    visitSearches = 0
    yieldUntil = nil
    yieldEpisodeStart = nil
    lastLegacyQueryAt = nil
    lastRefreshAt = nil
    foreignResultsFor = nil
    runToken = nil
    deferred = nil
    epoch = epoch + 1
    generationView = nil
    refreshGeneration(self)
end

--- The visit ended. Through the fan-out only where no scanner is loaded; elsewhere it
--- arrives on this file's private frame instead.
function BBB:OnAHCoordinatorClosed()
    visitOpen = false
    epoch = epoch + 1
    deferred = nil
    -- A gate wait belongs to the visit it was refused in (not reset on SHOW: a surface
    -- can paint before this file hears the show).
    abandonGateWait("ah_closed")
    if active then self:AHCancel(active.id, "ah_closed") end
    snapshot = nil
end

--- Combat started: anything in flight for a button about to disarm is cancelled.
function BBB:OnAHCoordinatorCombat()
    releaseWaiter(false, "combat")
    if active then self:AHCancel(active.id, "combat") end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- Every event beyond the two fan-out ones rides this file's own unnamed frame, since
-- AceEvent binds one callback per event. The standing events state facts about the client
-- rather than a request: the script deprecation latch, a dropped throttled message, and
-- the gate reopening.
local STANDING_EVENTS = {
    { event = "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", method = "OnAHCoordinatorThrottleDropped" },
    { event = "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", method = "OnAHCoordinatorThrottleReady" },
    { event = "AUCTION_HOUSE_SCRIPT_DEPRECATED", method = "OnAHCoordinatorScriptDeprecated" },
}

-- The completion events, registered only while a request is in flight: no callback
-- outlives its request, and an idle listener would sit inside the crawl's
-- "listing-contended" measurement. The *_ADDED events answer a resume only (the client
-- announces an appended page there).
local RESPONSE_EVENTS = {
    { event = "AUCTION_ITEM_LIST_UPDATE", method = "OnAHCoordinatorListUpdate" },
    { event = "ITEM_SEARCH_RESULTS_UPDATED", method = "OnAHCoordinatorItemResults" },
    { event = "COMMODITY_SEARCH_RESULTS_UPDATED", method = "OnAHCoordinatorCommodityResults" },
    { event = "ITEM_SEARCH_RESULTS_ADDED", method = "OnAHCoordinatorItemResults" },
    { event = "COMMODITY_SEARCH_RESULTS_ADDED", method = "OnAHCoordinatorCommodityResults" },
}

-- The end of a visit on this file's own frame wherever Scanner.lua ships: the scanner is
-- wired only under market consent, so elsewhere its read answers nil all session. A
-- private frame replaces no AceEvent binding.
local CLOSE_EVENT = "AUCTION_HOUSE_CLOSED"

local FRAME_EVENTS = {}
for _, row in ipairs(STANDING_EVENTS) do FRAME_EVENTS[row.event] = row.method end
for _, row in ipairs(RESPONSE_EVENTS) do FRAME_EVENTS[row.event] = row.method end
FRAME_EVENTS[CLOSE_EVENT] = "OnAHCoordinatorClosed"
local privateCloseListener = false

local responseEventsArmed = false

-- Arm and disarm are idempotent; one pcall per registration keeps the rest when one raises.
armResponseEvents = function()
    if responseEventsArmed or not eventFrame then return end
    if not callable(eventFrame.RegisterEvent) then return end
    for _, row in ipairs(RESPONSE_EVENTS) do
        pcall(eventFrame.RegisterEvent, eventFrame, row.event)
    end
    responseEventsArmed = true
end

disarmResponseEvents = function()
    if not responseEventsArmed or not eventFrame then return end
    if not callable(eventFrame.UnregisterEvent) then return end
    for _, row in ipairs(RESPONSE_EVENTS) do
        pcall(eventFrame.UnregisterEvent, eventFrame, row.event)
    end
    responseEventsArmed = false
end

local function buildEventFrame(self)
    if eventFrame then return eventFrame end
    if not callable(_G.CreateFrame) then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return nil end
    frame:SetScript("OnEvent", function(_frame, event, ...)
        local method = FRAME_EVENTS[event]
        if not method then return end
        local handler = self[method]
        if not callable(handler) then return end
        pcall(handler, self, event, ...)
    end)
    for _, row in ipairs(STANDING_EVENTS) do
        -- One pcall per registration, or one unknown event loses the rest.
        pcall(frame.RegisterEvent, frame, row.event)
    end
    eventFrame = frame
    return frame
end

--- Wire the coordinator. Idempotent: a disable/enable cycle re-asserts the fan-out
--- registrations and reuses the frame and the hook.
function BBB:InitAHCoordinator()
    -- The hook first, its flag latched only once installed (InitScanner's ordering): this
    -- runs in Core's step() pcall. Type-guarded on the target: Retail has hooksecurefunc
    -- but no QueryAuctionItems.
    if not legacyHookInstalled and callable(_G.hooksecurefunc)
        and type(_G.QueryAuctionItems) == "function"
    then
        local ok = pcall(_G.hooksecurefunc, "QueryAuctionItems", function(
                name, minLevel, maxLevel, page, usable, rarity, getAll, exactMatch)
            -- pcall'd: this runs inside the caller's QueryAuctionItems frame.
            pcall(BBB.OnAHCoordinatorQuery, BBB,
                name, minLevel, maxLevel, page, usable, rarity, getAll, exactMatch)
        end)
        if ok then legacyHookInstalled = true end
    end

    buildEventFrame(self)

    -- Priority 25: 0 scanner, 10 owned auctions, 20 AuctionTab, 25 coordinator, 30 modern
    -- cue.
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHCoordinatorShow", 25)

    -- The close through the fan-out only where no scanner is loaded; elsewhere the
    -- scanner's read answers first, and this file's frame hears the close when the
    -- scanner was never wired.
    if not self.OnAuctionHouseClosed then
        pcall(self.AddEventListener, self, CLOSE_EVENT, "OnAHCoordinatorClosed")
    elseif not privateCloseListener and eventFrame and callable(eventFrame.RegisterEvent) then
        privateCloseListener = pcall(eventFrame.RegisterEvent, eventFrame, CLOSE_EVENT)
            and true or false
    end

    -- Entering combat disarms every confirmation, so in-flight requests are cancelled.
    pcall(self.AddEventListener, self, "PLAYER_REGEN_DISABLED", "OnAHCoordinatorCombat")

    wired = true
    return wired
end
