-- Decides whose turn it is at the auction house for everything but the scan, matches each answer to
-- its request and paces searches. The legacy house has one shared query slot, so any other query
-- invalidates our rows, the scan's own pages included. The modern one has a gate for messages and a
-- rate. The game's answers name no request, so each is checked before it is taken.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- The legacy figures are only a minimum wait; the client's CanSendAuctionQuery() decides.

-- The kill switch, read at call time.
BBB.AH_COORDINATOR_ENABLED = BBB.AH_COORDINATOR_ENABLED ~= false

-- Seconds our requests wait after somebody else's legacy query. Half the scan's wait, because a
-- player is waiting for a search.
BBB.AHC_USER_YIELD = BBB.AHC_USER_YIELD or 5

-- The longest wait in one go, so a stream of other queries cannot hold our searches forever.
BBB.AHC_MAX_YIELD = BBB.AHC_MAX_YIELD or 30

-- Seconds between two of our own legacy queries.
BBB.AHC_LEGACY_MIN_INTERVAL = BBB.AHC_LEGACY_MIN_INTERVAL or 0.5

-- Seconds until a request without an answer is cancelled.
BBB.AHC_RESPONSE_TIMEOUT = BBB.AHC_RESPONSE_TIMEOUT or 8

-- Seconds between two refreshes that nobody pressed for (band P1).
BBB.AHC_REFRESH_MIN = BBB.AHC_REFRESH_MIN or 3

-- At most CALLS messages in any WINDOW seconds, requests for more rows included. A rolling window,
-- because a refilling allowance would let 120 out in the first minute, over the documented 100.
-- Watch searches (band W) keep their own count in AHWatch.lua.
BBB.AHC_MODERN_WINDOW = BBB.AHC_MODERN_WINDOW or 60
BBB.AHC_MODERN_WINDOW_CALLS = BBB.AHC_MODERN_WINDOW_CALLS or 60

-- The modern gate closes while anybody's message is out and gives no time for reopening, and a
-- server may never send the event that says so. So it is read again every RECHECK seconds, and more
-- slowly after RECHECK_MAX reads, but never given up: a button drawn as waiting must come back.
BBB.AHC_THROTTLE_RECHECK = BBB.AHC_THROTTLE_RECHECK or 1
BBB.AHC_THROTTLE_RECHECK_MAX = BBB.AHC_THROTTLE_RECHECK_MAX or 120
BBB.AHC_THROTTLE_RECHECK_SLOW = BBB.AHC_THROTTLE_RECHECK_SLOW or 10

-- Searches in one visit, on the clients where a count applies (`AHVisitUncounted` in
-- Constants.lua).
BBB.AHC_VISIT_SEARCH_BUDGET = BBB.AHC_VISIT_SEARCH_BUDGET or 60

-- Seconds the scan is asked to stand aside for a player's action. The scanner limits it again, so a
-- scan is never parked for good.
BBB.AHC_PAUSE_SCAN_SECONDS = BBB.AHC_PAUSE_SCAN_SECONDS or 8

-- ROWS_PER_TURN is enforced here. WORK_BUDGET_MS is only published, for the files that read the
-- rows.
BBB.AHC_ROWS_PER_TURN = BBB.AHC_ROWS_PER_TURN or 500
BBB.AHC_WORK_BUDGET_MS = BBB.AHC_WORK_BUDGET_MS or 2

-- ── Our own queries ─────────────────────────────────────────────────────────
--
-- Above zero while one of our QueryAuctionItems calls runs. Declared here because this file loads
-- on every client and Scanner.lua does not.
BBB.AH_SELF_QUERY_DEPTH = BBB.AH_SELF_QUERY_DEPTH or 0

-- Lower goes first. P2 is the scan, which is never queued here. W is a watch search: it yields to
-- every other band and interrupts none.
local BANDS = { P0 = 0, P0b = 1, P1 = 2, P2 = 3, W = 4 }
BBB.AHC_BANDS = BANDS

-- AHReadyText needs a sentence for each of these.
local READY_REASONS = {
    "ah_closed", "combat", "throttled", "generation_unknown",
    "adapter_disabled", "unsupported_client",
}
BBB.AHC_READY_REASONS = READY_REASONS

local CANCEL_REASONS = {
    "ah_closed", "combat", "surface_hidden", "task_changed", "plan_replaced",
    "reload", "adapter_disabled", "timeout", "invalidated_foreign",
    "invalidated_generation", "cancelled",
}
BBB.AHC_CANCEL_REASONS = CANCEL_REASONS

local CANCEL_REASON_SET = {}
for _, reason in ipairs(CANCEL_REASONS) do CANCEL_REASON_SET[reason] = true end

local function callable(value)
    return type(value) == "function"
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- Answers 0 when no clock can be read, which lets everything through: a missing clock must not
-- block the player's button.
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
-- Never saved: with a saved epoch, yesterday's answer could be taken today.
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

local armResponseEvents, disarmResponseEvents

-- ── Legacy or modern auction house ──────────────────────────────────────────
--
-- Read again at every visit, because a realm can change over between two visits. Once the client
-- says the legacy script is deprecated, that is final.
local function readGeneration(self)
    if generationLatch then return generationLatch end
    local ok, value = guarded(self.AuctionGeneration, self)
    if not ok or type(value) ~= "string" then return "unknown" end
    return value
end

function BBB:AHGeneration()
    if generationView == nil then generationView = readGeneration(self) end
    return generationView
end

-- A change invalidates what is under way: the call that was sent no longer fits this client.
local function refreshGeneration(self)
    local seen = readGeneration(self)
    if generationView ~= nil and seen ~= generationView then
        epoch = epoch + 1
        if active then self:AHCancel(active.id, "invalidated_generation") end
    end
    generationView = seen
    return seen
end

-- ── Readiness ───────────────────────────────────────────────────────────────

-- The scanner's own answer where it has one. Its nil means "not seen yet", not closed, so our own
-- view decides then.
local function auctionHouseOpen(self)
    local ok, state = guarded(self.IsAuctionHouseOpen, self)
    if ok and state ~= nil then return state and true or false end
    return visitOpen == true
end

-- Checks the call for this kind of house alone, because a client with the modern house still has
-- the legacy functions.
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

-- Whether a request may go out now, else the reason and, for one that passes by itself, the seconds
-- to wait. `unpaced` skips the pacing check, which would otherwise start a wait on the client's
-- gate for a section that has nothing to search.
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
    -- "closed": when combat cannot be read, treat it as combat. A button enabled on a guess would
    -- be refused by the client.
    if BBB.ActionKit.inCombat("closed") then return false, "combat" end
    if unpaced == true then return true, nil, nil end
    local paced, reason, retryAfter = self:AHPacingReady(generation)
    if not paced then return false, reason, retryAfter end
    return true, nil, nil
end

-- The one sentence for each reason, so that every surface explains a refusal alike. A gate that our
-- own scan holds shut is named as that.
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

-- ── Pacing ──────────────────────────────────────────────────────────────────

-- Halved for a while after the client dropped a message.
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

-- ── Waiting for the client's gate ───────────────────────────────────────────
--
-- A refusal by the client's own gate is watched until it reopens, so a surface that showed it can
-- redraw. Only the modern gate can hold a search until then. On the legacy house `false` is an
-- answer, not a delay.

local function recheckSeconds()
    local seconds = tonumber(BBB.AHC_THROTTLE_RECHECK) or 1
    if seconds ~= seconds or seconds <= 0 then seconds = 1 end
    return seconds
end

local function slowRecheckSeconds()
    local seconds = tonumber(BBB.AHC_THROTTLE_RECHECK_SLOW) or 10
    if seconds ~= seconds or seconds <= 0 then seconds = 10 end
    return math.max(seconds, recheckSeconds())
end

-- A gate that is missing or raises counts as open.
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

-- Our own whole-market scan that has no answer yet, by the start of its visit. On Retail and WoW
-- Forever the game takes no other request until it is answered.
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

-- A scan that one of our messages got past. If the gate closes later, that scan is not why.
local passedScan = nil

--- Whether our own unanswered scan holds the gate shut. A scan the auction house ignored leaves the
--- gate open and holds nothing.
function BBB:AHScanHoldsHouse()
    if currentGateOpen(self) then return false end
    local out = scanOut(self)
    return out ~= nil and out ~= passedScan
end

-- Each is looked up at call time, because its file may not be loaded.
local READINESS_SURFACES = { "AuctioningRefresh", "CancelScanRefresh", "ShoppingRefresh" }

local function announceReadiness(self)
    for _, method in ipairs(READINESS_SURFACES) do
        local fn = self[method]
        if callable(fn) then pcall(fn, self) end
    end
end

-- Taken off the slot first, because the continuation may park again.
local function releaseWaiter(reopened, reason)
    local waiter = gateWaiter
    gateWaiter = nil
    if callable(waiter) then pcall(waiter, reopened, reason) end
end

-- The surfaces redraw first, while the gate is open: the parked search closes it again.
local function reopenGate(self)
    if not gateWaiting then return false end
    gateWaiting = false
    gateWatch = nil
    announceReadiness(self)
    releaseWaiter(true)
    return true
end

local function abandonGateWait(reason)
    gateWaiting = false
    gateWatch = nil
    releaseWaiter(false, reason)
end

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
        if not auctionHouseOpen(self) then
            abandonGateWait("ah_closed")
            return
        end
        if currentGateOpen(self) then
            reopenGate(self)
            return
        end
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

local function refuseOnGate(self)
    gateWaiting = true
    armGateWatch(self)
end

-- nil where no count of searches ends a visit.
local function visitCeiling()
    local ok, uncounted = guarded(BBB.AHVisitUncounted, BBB)
    if ok and uncounted == true then return nil end
    return math.max(0, tonumber(BBB.AHC_VISIT_SEARCH_BUDGET) or 60)
end

local function visitSpent()
    local ceiling = visitCeiling()
    return ceiling ~= nil and visitSearches >= ceiling
end

--- Whether "throttled" now means waiting for the client's gate and not a visit that has used up its
--- searches.
function BBB:AHGateWaiting()
    if not gateWaiting then return false end
    if visitSpent() then return false end
    return not currentGateOpen(self)
end

--- Parks one search until the gate reopens: `fn(true)` then, or `fn(false, reason)` when the visit
--- ends or the player cancels. Answers whether it was parked. There is one slot.
function BBB:AHAwaitGate(fn)
    if not callable(fn) or not self:AHGateWaiting() then return false end
    gateWaiter = fn
    armGateWatch(self)
    return true
end

-- Whether a request may go out, without counting it; else "throttled" and, when waiting helps, the
-- seconds. A visit that used up its searches gives no time, because only reopening the auction
-- house helps.
function BBB:AHPacingReady(generation)
    if visitSpent() then return false, "throttled", nil end
    local at = nowSeconds()
    if generation == "legacy" then
        -- Somebody else's query is still being given room.
        if yieldUntil and at < yieldUntil then
            return false, "throttled", yieldUntil - at
        end
        -- The client's gate gives no time, so none is passed on.
        local ok, canSend = guarded(_G.CanSendAuctionQuery)
        if ok and canSend == false then
            refuseOnGate(self)
            return false, "throttled", nil
        end
        local floor = math.max(0, tonumber(BBB.AHC_LEGACY_MIN_INTERVAL) or 0.5)
        if lastLegacyQueryAt and (at - lastLegacyQueryAt) < floor then
            return false, "throttled", floor - (at - lastLegacyQueryAt)
        end
        return true, nil, nil
    end
    if generation == "modern" then
        -- Without this function the window below is the only limit.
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

-- Counts one request, or refuses it. Everything sent to the server comes through here, requests for
-- more rows included: a modern search can take three.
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

--- The searches used this visit and the limit, which is nil where none applies.
function BBB:AHVisitSearchBudget()
    return visitSearches, visitCeiling()
end

function BBB:AHModernWindowSpend()
    pruneModernSpend(nowSeconds())
    return #modernSpend
end

function BBB:AHModernWindowAllowance()
    return modernAllowance(nowSeconds())
end

-- ── Making room for somebody else's search (legacy only) ────────────────────
--
-- A query from outside this addon opens a short wait. Whether our rows are still valid is a
-- separate question, answered by the fingerprint and not by AH_SELF_QUERY_DEPTH: the scan's own
-- page invalidates them too. The modern house needs no wait, because it takes requests one by one.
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

--- Whether somebody else's search has the slot, and for how many more seconds.
function BBB:AHYieldState()
    local at = nowSeconds()
    if not yieldUntil or at >= yieldUntil then return false, nil end
    return true, yieldUntil - at
end

-- Name, exact match and page tell our query from another on the shared slot.
local function fingerprint(name, exactMatch, page)
    return ("%s|%s|%s"):format(
        tostring(name or ""), exactMatch and "1" or "0", tostring(tonumber(page) or 0))
end

-- ── Requests ────────────────────────────────────────────────────────────────

local function finish(self, request, ok, result, reason)
    if active == request then
        active = nil
        if disarmResponseEvents then disarmResponseEvents() end
    end
    request.done = true
    if ok then
        snapshot = result
        -- The posting queue and Shopping hear of the new reading before the caller gets its answer.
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

-- Checked again when it fires, so a finished request is not cancelled.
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

-- Submits one request; answers its id, or nil and a refusal. `issue` makes the client call and
-- `read` returns the rows once the answer is ours. `exactKey`: only an event with all four cells of
-- `itemKey` answers. `versionKey`: item, suffix and pet species must match, since the game fills in
-- the level. `resume`: `issue` asks for more rows, so a `*_ADDED` event answers. `runToken` names a
-- list run. `timeout` and `browse` are for band W, which AHWatch.lua paces.
function BBB:AHRequest(spec)
    if type(spec) ~= "table" then return nil, "adapter_disabled" end
    local band = spec.band or "P0"
    if BANDS[band] == nil or band == "P2" then return nil, "adapter_disabled" end
    if not callable(spec.issue) then return nil, "adapter_disabled" end
    local watch = band == "W"
    if spec.browse and not watch then return nil, "adapter_disabled" end

    local ready, reason, retryAfter = self:AHReady(spec.family, watch)
    if not ready then
        -- A player's request during a wait is tried once more when the wait ends. Only once,
        -- because a wait that keeps being renewed would starve it.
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

    -- Only looked at: a refusal here would start the wait that every surface redraws on.
    if watch then
        if active then return nil, "throttled" end
        if not clientGateOpen(generation) then return nil, "throttled" end
    end

    -- Only for refreshes nobody pressed for. A list run (P0b) is exempt, or a long one would crawl.
    if band == "P1" then
        local floor = math.max(0, tonumber(BBB.AHC_REFRESH_MIN) or 3)
        if lastRefreshAt and (at - lastRefreshAt) < floor then
            return nil, "throttled"
        end
    end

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
    foreignResultsFor = nil
    if band == "P1" then lastRefreshAt = at end

    -- A list run pauses the scan once, not at every step, which would park it for the whole run.
    if band == "P0" then
        self:AHPauseCrawl()
    elseif band == "P0b" then
        local token = spec.runToken or "run"
        if runToken ~= token then
            runToken = token
            self:AHPauseCrawl()
        end
    end

    -- Before the client call, because the modern client can answer inside SendSearchQuery.
    if armResponseEvents then armResponseEvents() end

    -- Raised and lowered around one protected call. If a raise left it up, somebody else's queries
    -- would pass for ours.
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

-- Cancels a request, or whatever is active when `id` is nil, and drops the rows, so no price stays
-- on screen without an action behind it.
function BBB:AHCancel(id, reason)
    if not CANCEL_REASON_SET[reason] then reason = "cancelled" end
    -- A parked search counts as active: after the player stops it, nothing may go out when the gate
    -- reopens.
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

-- Where Scanner.lua is loaded, the end of a visit is noticed here, when the rows are read.
local function settleVisit(self)
    if snapshot == nil and active == nil then return end
    if auctionHouseOpen(self) then return end
    if active then self:AHCancel(active.id, "ah_closed") end
    snapshot = nil
end

--- The rows of the last answer. A cancel, another query on the legacy slot, a change of auction
--- house or the end of the visit clears them.
function BBB:AHSnapshot()
    settleVisit(self)
    return snapshot
end

function BBB:AHActiveRequest()
    settleVisit(self)
    if not active then return nil end
    return {
        id = active.id, epoch = active.epoch, band = active.band, browse = active.browse,
        generation = active.generation, itemKey = active.itemKey,
        name = active.name, page = active.page, exactMatch = active.exactMatch,
    }
end

--- For diagnostics. A copy, so a caller cannot change the state.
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
        gateWaiting = gateWaiting,
        gateParked = gateWaiter ~= nil,
        pauseCalls = pauseCalls,
        readSeconds = readSeconds,
        workBudgetMs = math.max(0, tonumber(BBB.AHC_WORK_BUDGET_MS) or 2),
        rowsTruncated = rowsTruncated,
        legacyHook = legacyHookInstalled,
        auctionHouseOpen = auctionHouseOpen(self),
        selfQueryDepth = tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0,
    }
end

-- ── Pausing the scan ────────────────────────────────────────────────────────

-- Answers whether a pause was requested. Some clients load no scanner.
function BBB:AHPauseCrawl()
    if not callable(self.PauseScanForPlayerAction) then return false end
    local seconds = math.max(0, tonumber(BBB.AHC_PAUSE_SCAN_SECONDS) or 8)
    local ok = pcall(self.PauseScanForPlayerAction, self, seconds)
    if ok then pauseCalls = pauseCalls + 1 end
    return ok
end

--- Lets a second list run in one visit pause the scan as well.
function BBB:AHBeginListRun()
    runToken = nil
end

-- ── Matching answers to requests ────────────────────────────────────────────

-- Under `pcall`, because a raise would reach the client's own event handling.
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
        readSeconds = math.max(0, nowSeconds() - startedAt)
        if not ok then
            finish(self, request, false, nil, "cancelled")
            return
        end
        rows = value
    end
    -- A cut is recorded, so that a part of the result is not shown as the whole market.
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

-- The legacy event names no request. It is ours only after the hook saw our own query go out.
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

-- false for another item's event, nil when the event has no usable key. The caller then takes it,
-- because the read asks for our own item anyway.
local KEY_CELLS = { "itemID", "itemLevel", "itemSuffix", "battlePetSpeciesID" }
local VERSION_CELLS = { "itemSuffix", "battlePetSpeciesID" }

local function keyMatches(request, payload)
    if payload == nil then return nil end          -- no usable key: fall back
    local wanted = request.itemKey
    if type(wanted) ~= "table" then return nil end
    -- The auction house may still be answering another suffix of the same item.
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

-- These answer only a request for more rows.
local APPEND_EVENTS = {
    ITEM_SEARCH_RESULTS_ADDED = true,
    COMMODITY_SEARCH_RESULTS_ADDED = true,
}

-- These answer only a browse request.
local BROWSE_EVENTS = {
    AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = true,
    AUCTION_HOUSE_BROWSE_RESULTS_ADDED = true,
}

local function claimModern(self, payload, event)
    local request = active
    if not request or request.done then
        return
    end
    if request.generation ~= "modern" then return end
    if request.epoch ~= epoch then
        finish(self, request, false, nil, "invalidated_generation")
        return
    end
    -- Before the first answer to a new query, this is the end of somebody else's paging.
    if APPEND_EVENTS[event] and not request.resume then return end
    -- A browse has no item, so an item event is never its answer.
    if request.browse then
        foreignResultsFor = request.id
        return
    end
    local matched = keyMatches(request, payload)
    if matched == false then
        -- Remembered, because an empty answer after it would falsely read as sold out. By request
        -- and not by time, since GetTimePreciseSec moves on within a frame.
        foreignResultsFor = request.id
        return
    end
    -- The reader needs to know which event answered: the client itself decides whether an item is a
    -- commodity.
    request.answeredBy = event
    deliver(self, request)
end

-- Whether an empty answer may be shown as sold out. Asking clears the doubt.
function BBB:AHZeroRowsTrustworthy()
    local doubted = foreignResultsFor
    foreignResultsFor = nil
    return doubted == nil
end

--- An answer that AHWatch.lua recognised in an event not handled above. Band W only. `payload` is
--- the event's item key or id and has to match. Answers whether it was taken.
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

-- ── Events ──────────────────────────────────────────────────────────────────

--- Runs after every QueryAuctionItems, ours included. First whether our rows are still valid,
--- always; then whether to make room, only for a query from outside.
function BBB:OnAHCoordinatorQuery(name, _minLevel, _maxLevel, page, _usable, _rarity,
        getAll, exactMatch)
    local at = nowSeconds()
    local seen = fingerprint(name, exactMatch, getAll and 0 or page)
    local request = active

    if request and not request.done and request.generation == "legacy" then
        if seen == request.fingerprint and not request.observedFingerprint then
            -- Our own query went out, so the next list update can be ours.
            request.observedFingerprint = true
        elseif seen ~= request.fingerprint then
            -- Whoever asked, this query fills the list ours would have filled.
            finish(self, request, false, nil, "invalidated_foreign")
        end
    end

    -- A query of our own needs no room made for it.
    if (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) > 0 then return end
    if self:AHGeneration() ~= "legacy" then return end
    openYieldWindow(at)
end

function BBB:OnAHCoordinatorListUpdate()
    claimLegacy(self)
end

function BBB:OnAHCoordinatorItemResults(event, payload)
    claimModern(self, payload, event)
end

function BBB:OnAHCoordinatorCommodityResults(event, payload)
    claimModern(self, payload, event)
end

-- Our messages that do not go through here: a post, a purchase, a cancel and reading the player's
-- own auctions. One that cannot be read counts as out, so a drop still slows us down.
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

--- The client dropped a message, so send at half the rate for a while. It does not say whose. On
--- Retail and WoW Forever the drop counts as ours only while a message of ours is out. A watch
--- search never counts, because the window does not pace it, and a parked search has sent nothing.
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

--- The event is believed only when the client's own function agrees.
function BBB:OnAHCoordinatorThrottleReady()
    if not gateWaiting then return end
    if not currentGateOpen(self) then return end
    reopenGate(self)
end

function BBB:OnAHCoordinatorScriptDeprecated()
    generationLatch = "modern"
    refreshGeneration(self)
end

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

--- Only used where no scanner is loaded; elsewhere this file's own frame calls it.
function BBB:OnAHCoordinatorClosed()
    visitOpen = false
    epoch = epoch + 1
    deferred = nil
    -- A wait belongs to its visit. It is not reset when the next one opens, because a surface can
    -- draw before this file hears of it.
    abandonGateWait("ah_closed")
    if active then self:AHCancel(active.id, "ah_closed") end
    snapshot = nil
end

--- Combat disables the button that would have used the answer.
function BBB:OnAHCoordinatorCombat()
    releaseWaiter(false, "combat")
    if active then self:AHCancel(active.id, "combat") end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- On a frame of our own, because AceEvent holds one callback per event. These stay registered all
-- session.
local STANDING_EVENTS = {
    { event = "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", method = "OnAHCoordinatorThrottleDropped" },
    { event = "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", method = "OnAHCoordinatorThrottleReady" },
    { event = "AUCTION_HOUSE_SCRIPT_DEPRECATED", method = "OnAHCoordinatorScriptDeprecated" },
}

-- Registered only while a request is out, because an idle listener would show up in the scan's own
-- measurement of a contended list.
local RESPONSE_EVENTS = {
    { event = "AUCTION_ITEM_LIST_UPDATE", method = "OnAHCoordinatorListUpdate" },
    { event = "ITEM_SEARCH_RESULTS_UPDATED", method = "OnAHCoordinatorItemResults" },
    { event = "COMMODITY_SEARCH_RESULTS_UPDATED", method = "OnAHCoordinatorCommodityResults" },
    { event = "ITEM_SEARCH_RESULTS_ADDED", method = "OnAHCoordinatorItemResults" },
    { event = "COMMODITY_SEARCH_RESULTS_ADDED", method = "OnAHCoordinatorCommodityResults" },
}

-- Also on our own frame where Scanner.lua is loaded: without market consent the scanner is never
-- wired and cannot say that the visit ended.
local CLOSE_EVENT = "AUCTION_HOUSE_CLOSED"

local FRAME_EVENTS = {}
for _, row in ipairs(STANDING_EVENTS) do FRAME_EVENTS[row.event] = row.method end
for _, row in ipairs(RESPONSE_EVENTS) do FRAME_EVENTS[row.event] = row.method end
FRAME_EVENTS[CLOSE_EVENT] = "OnAHCoordinatorClosed"
local privateCloseListener = false

local responseEventsArmed = false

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
        -- One `pcall` each, or one event this client does not know would lose the rest.
        pcall(frame.RegisterEvent, frame, row.event)
    end
    eventFrame = frame
    return frame
end

--- Safe to call again after the addon was disabled and enabled.
function BBB:InitAHCoordinator()
    -- Marked only once it is installed. Retail has `hooksecurefunc` but no QueryAuctionItems, so
    -- both are checked.
    if not legacyHookInstalled and callable(_G.hooksecurefunc)
        and type(_G.QueryAuctionItems) == "function"
    then
        local ok = pcall(_G.hooksecurefunc, "QueryAuctionItems", function(
                name, minLevel, maxLevel, page, usable, rarity, getAll, exactMatch)
            -- This runs inside the call of whoever sent the query.
            pcall(BBB.OnAHCoordinatorQuery, BBB,
                name, minLevel, maxLevel, page, usable, rarity, getAll, exactMatch)
        end)
        if ok then legacyHookInstalled = true end
    end

    buildEventFrame(self)

    -- Order at this event: 0 scanner, 10 owned auctions, 20 AuctionTab, 25 this file, 30 the modern
    -- cue.
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHCoordinatorShow", 25)

    -- Where a scanner is loaded, its answer comes first, and our own frame covers a scanner that
    -- was never wired.
    if not self.OnAuctionHouseClosed then
        pcall(self.AddEventListener, self, CLOSE_EVENT, "OnAHCoordinatorClosed")
    elseif not privateCloseListener and eventFrame and callable(eventFrame.RegisterEvent) then
        privateCloseListener = pcall(eventFrame.RegisterEvent, eventFrame, CLOSE_EVENT)
            and true or false
    end

    pcall(self.AddEventListener, self, "PLAYER_REGEN_DISABLED", "OnAHCoordinatorCombat")

    wired = true
    return wired
end
