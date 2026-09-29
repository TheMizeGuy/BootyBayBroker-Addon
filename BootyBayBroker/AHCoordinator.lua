-- AHCoordinator.lua — the single arbitration layer over the client's ONE auction
-- query slot, for everything that is not the scanner's crawl.
--
-- WHAT THE CLIENT ACTUALLY GIVES US. On the legacy auction house there is one
-- query slot and one listing frame, shared by every consumer in the session
-- (the rule `Scanner.lua` states above `SCAN_MAX_YIELD_DEFERRAL`). On the modern
-- one the requests are serialised by the
-- throttled-message system instead, and the documented ceiling is a rate rather
-- than a slot. Those are two different scarce resources, so this file arbitrates
-- them differently and says so at every branch: a single model that pretended
-- they were the same either parks guided buying for thirty seconds at a time on
-- Retail (there is no shared slot to contend for) or lets a shopping run
-- overwrite the page a Classic player is reading.
--
-- WHAT IT IS NOT. It never reads a row, never builds a query, never renders. The
-- adapters (`AHSearch.lua`, `AHBuy.lua`) own the client calls and the row shapes;
-- the surfaces own the pixels. What lives here is the part that has to be decided
-- ONCE for every lane — whose turn the slot is, which response belongs to which
-- request, when a snapshot stops being trustworthy, and how much of the visit's
-- search budget is left — because a second copy of any of those is a second
-- answer, and the two would disagree on the client rather than in a test.
--
-- ── THE FOUR PROPERTIES THIS FILE EXISTS FOR ────────────────────────────────
--
-- 1. INTEGRITY IS ORIGIN-INDEPENDENT; PACING IS NOT. `Scanner.lua` states, above
--    `SCAN_ADDON_YIELD`, the rule for the crawl — "what does NOT change with origin is the frame
--    invalidation … Only the pacing is origin-dependent; the integrity rule is
--    not" — and this file applies it symmetrically for the first time. Any
--    `QueryAuctionItems` fire whose parameter fingerprint is not the active
--    request's invalidates our snapshot REGARDLESS of who issued it, the crawl's
--    own page included. A crawl page is not our request; our page is not the
--    crawl's. Neither module keeps rows captured across the other's query.
--
-- 2. A COORDINATOR SEARCH IS NOT A PLAYER SEARCH. `BBB.AH_SELF_QUERY_DEPTH`
--    (declared here, raised by every BBB-issued query, read by Scanner's
--    `OnForeignAuctionQuery`) suppresses exactly the yield apparatus: the
--    `SCAN_USER_YIELD` charge, the unit of `SCAN_MAX_USER_YIELDS`, the episode
--    anchor, and this file's own mirror-image `AHC_USER_YIELD` window. Nothing
--    else. Without it a few shopping searches would use up `SCAN_MAX_USER_YIELDS`
--    and end the contribution sweep for the visit, and the sweep is what earns the
--    Classic three-hour price window.
--
-- 3. A RESPONSE IS CLAIMED, NEVER ASSUMED. `AUCTION_ITEM_LIST_UPDATE` carries no
--    correlation token and the client re-fires it uncorrelated
--    (`Scanner.lua`'s note above `getAllFrameChecks`), and on the modern lane `ITEM_SEARCH_RESULTS_UPDATED`
--    fires for whoever asked last — a co-installed auction addon, or the player
--    typing in Blizzard's own search box. An uncorrelated claim reads somebody
--    else's empty result set and reports SOLD OUT on a money surface. So both
--    lanes carry preconditions, and a zero-row completion that arrives right
--    behind a non-matching event refuses with `search_shape_unverified` rather
--    than answering the question.
--
-- 4. NEVER A SCAN. Results reached through this file are never banked in the scan
--    store, never exported, never uploaded and never a collector refresh signal.
--    A targeted per-item search bounded to one task's item is not a scan
--    (SHARED CONTEXT invariant 6), which is the whole reason this file loads on
--    all five clients while `Scanner.lua` loads on four.
--
-- EVERY FLAVOR. Plans and their action tasks deliver on every flavor
-- (docs/workflow-plans-design.md §5) and Retail needs this file for the modern
-- lane. It is not a collector — no upload, no consent lane, no server request.
--
-- EVERY CLIENT CALL IS FEATURE-DETECTED AND pcall'd. `hooksecurefunc` RAISES when
-- its target is absent, and on Retail `hooksecurefunc` is present while
-- `QueryAuctionItems` is not — so the install is type-guarded on the TARGET, and
-- "no legacy hook installed" means "the legacy lane is unavailable here", never a
-- load-time error.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Every one is `X or default` so a test can pin it and so a build that loads this
-- file twice keeps the first value. The legacy figures are FLOORS, never bounds:
-- the client's own `CanSendAuctionQuery()` is the real gate and reports contention
-- rather than a countdown (`Scanner.lua`'s note above its `ahOpen` state), so we
-- ask sooner and are
-- refused rather than being admitted at our own cadence.

-- The kill switch (D-H). Default ON, read at CALL time, and it grants nothing:
-- with it off every request refuses `adapter_disabled` and the surfaces say so.
BBB.AH_COORDINATOR_ENABLED = BBB.AH_COORDINATOR_ENABLED ~= false

-- How long (seconds) this file's own requests step aside after a genuinely foreign
-- legacy query. Deliberately half the scanner's `SCAN_USER_YIELD`: a targeted
-- search is one page with a player waiting on a button, not a sweep.
BBB.AHC_USER_YIELD = BBB.AHC_USER_YIELD or 5

-- The ceiling on ONE yield episode, however many foreign queries refresh it. Not
-- optional: it is the exact fix for the 2026-08-07 starvation the scanner already
-- carries (`SCAN_MAX_YIELD_DEFERRAL`), where every refresh re-parked the consumer
-- before it could ever have a turn.
BBB.AHC_MAX_YIELD = BBB.AHC_MAX_YIELD or 30

-- Our own floor between two legacy coordinator queries, under the client's gate.
BBB.AHC_LEGACY_MIN_INTERVAL = BBB.AHC_LEGACY_MIN_INTERVAL or 0.5

-- How long a request may go unanswered before it is cancelled. No callback may
-- outlive its request.
BBB.AHC_RESPONSE_TIMEOUT = BBB.AHC_RESPONSE_TIMEOUT or 8

-- The minimum interval between two P1 (surface refresh) requests.
BBB.AHC_REFRESH_MIN = BBB.AHC_REFRESH_MIN or 3

-- The modern rolling window: at most `CALLS` throttled-message calls in any
-- trailing `WINDOW` seconds, counting `SendSearchQuery` AND the two `RequestMore*`
-- calls. A trailing-window counter admits what it says it admits; a token bucket
-- of capacity 60 refilling at 1/s admits 120 in the first minute, which is above
-- the documented "restricted to 100 calls per minute" before the unmeasured
-- owned-auction neighbour and before `RequestMore*` is counted at all.
--
-- 60 is a self-imposed floor on OUR search traffic with a known unmeasured
-- neighbour (`OwnedAuctions.lua` issues `C_AuctionHouse.QueryOwnedAuctions`
-- outside any coordinator, and Blizzard's own AH UI spends the same server
-- budget), not a headroom guarantee under a cap whose scope is unknown.
BBB.AHC_MODERN_WINDOW = BBB.AHC_MODERN_WINDOW or 60
BBB.AHC_MODERN_WINDOW_CALLS = BBB.AHC_MODERN_WINDOW_CALLS or 60

-- The modern client's own gate, `C_AuctionHouse.IsThrottledMessageSystemReady()`, is
-- shut for the round trip of EVERY throttled message anybody sends: the owned-auction
-- read the dock asks for on show, Blizzard's own browse, the whole-market replicate.
-- It reopens by itself and names no countdown, so a refusal on it hands back this
-- figure as its retry — the earliest moment worth asking again, not a promise — and
-- the coordinator re-reads the gate on the same interval while a refusal it handed out
-- is still waiting, beside the client's own `AUCTION_HOUSE_THROTTLED_SYSTEM_READY`.
--
-- The re-read is not decoration: the Forever beta has already produced a server that
-- fired none of the throttled-message events a lane was waiting on (ReplicateScan.lua's
-- answer deadline exists for it), and the legacy house's own gate,
-- `CanSendAuctionQuery()`, publishes no reopen event at all. It is ONE chain at a
-- time and it ends only when the gate reopens or the visit does. A gate still shut
-- after `AHC_THROTTLE_RECHECK_MAX` re-reads (two minutes, an order of magnitude past
-- any round trip) is re-read every `AHC_THROTTLE_RECHECK_SLOW` seconds from then on
-- rather than abandoned: a chain that gave up would leave the refusal it was armed
-- for painted until some unrelated event repainted it, which is the latch this
-- exists to end.
BBB.AHC_THROTTLE_RECHECK = BBB.AHC_THROTTLE_RECHECK or 1
BBB.AHC_THROTTLE_RECHECK_MAX = BBB.AHC_THROTTLE_RECHECK_MAX or 120
BBB.AHC_THROTTLE_RECHECK_SLOW = BBB.AHC_THROTTLE_RECHECK_SLOW or 10

-- The visit budget, spent across EVERY lane per auction-house visit
-- (`ECONOMY_MAX_TARGETED_SEARCHES_PER_VISIT`). Published here and REPORTED
-- elsewhere: this file owns the counter, not the sentence.
BBB.AHC_VISIT_SEARCH_BUDGET = BBB.AHC_VISIT_SEARCH_BUDGET or 60

-- How long a P0 asks the crawl to stand aside for. Bounded, and clamped again at
-- the call site against `SCAN_MAX_YIELD_DEFERRAL` — an unbounded pause is a way
-- to park the contribution sweep for a whole visit.
BBB.AHC_PAUSE_SCAN_SECONDS = BBB.AHC_PAUSE_SCAN_SECONDS or 8

-- Row extraction reuses the scanner's measured norms (`SCAN_ROWS_PER_TICK`,
-- `SCAN_WORK_BUDGET_MS`), and the two halves are enforced in DIFFERENT places, which
-- is worth saying rather than implying:
--
--   `AHC_ROWS_PER_TURN` is enforced HERE, at delivery — a caller never receives more
--   rows than one turn's worth, whatever an adapter hands over.
--
--   `AHC_WORK_BUDGET_MS` cannot be: the read belongs to the adapter (`AHSearch.lua`),
--   and only the code walking the rows can stop between two of them. So this file
--   PUBLISHES the number the adapters chunk against and MEASURES what the read
--   actually cost, in `AHCoordinatorState().readSeconds` — one clock, read by the
--   surfaces and by the harness, rather than each adapter timing itself and
--   disagreeing. A budget nothing measures is a comment; this one is a number.
BBB.AHC_ROWS_PER_TURN = BBB.AHC_ROWS_PER_TURN or 500
BBB.AHC_WORK_BUDGET_MS = BBB.AHC_WORK_BUDGET_MS or 2

-- ── The self-query marker (D-F.2) ───────────────────────────────────────────
--
-- An integer on BBB, incremented around any BBB-issued `QueryAuctionItems` and
-- decremented in the same protected span. Declared HERE, in the file that loads on
-- all five clients, because `Scanner.lua` — which reads it — loads on four; a
-- declaration that lived in the reader would be absent on Retail, which raises
-- it. Read at call time everywhere, so load order between the two files is not a
-- correctness property.
--
-- WHAT IT GATES, exhaustively: the pacing and the classification. It never gates
-- frame integrity, in either file. `Scanner.lua`'s own header states the rule this
-- narrowing preserves, and widening it would let a targeted filtered page reach
-- the sweep's export lane.
BBB.AH_SELF_QUERY_DEPTH = BBB.AH_SELF_QUERY_DEPTH or 0

-- The four priority bands (§9.2D). Lower runs first. P2 is the scanner's crawl,
-- which this file never issues and cannot queue — it is listed so the ordering is
-- readable as the four-band scheme it is rather than as three bands and a gap.
local BANDS = { P0 = 0, P0b = 1, P1 = 2, P2 = 3 }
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

-- A protected read of a published accessor. Returns ok plus the value, never a
-- raise: every path below is reached either from a click handler the client does
-- not wrap or from inside another addon's `QueryAuctionItems` call frame.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- The frame clock, feature-detected in the order Scanner.lua uses it. A client
-- with neither answers 0, which makes every interval zero — fail-OPEN on pacing
-- and fail-CLOSED on nothing, because a clock we cannot read must not be able to
-- hold a player's Buy-next button shut forever.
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

-- Whether a protected write would be refused right now. An ABSENT predicate reads
-- as IN COMBAT, the same fail-closed direction `Actions.lua` takes: guessing "out
-- of combat" arms a button the client will refuse, in the middle of a fight, with
-- nothing on screen to say why.
local function inCombat()
    local fn = _G.InCombatLockdown
    if not callable(fn) then return true end
    local ok, value = pcall(fn)
    if not ok then return true end
    return value and true or false
end

-- ── Session state ───────────────────────────────────────────────────────────
--
-- Per session, never saved. A saved epoch would let yesterday's response be
-- claimed by today's request, and a saved visit counter would carry one visit's
-- spend into the next.
local requestSeq = 0
local epoch = 0
local active = nil            -- the one in-flight request, or nil
local snapshot = nil          -- the rows the last claimed response produced
local visitSearches = 0       -- spend against AHC_VISIT_SEARCH_BUDGET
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
local rowPool = nil           -- the per-request scratch pool (§9.2I)
local rowPoolUsed = 0
local foreignResultsFor = nil      -- the request a NON-matching modern event landed in
local readSeconds = 0              -- what the last adapter read cost, measured
local rowsTruncated = false        -- whether AHC_ROWS_PER_TURN bound that read
local wired = false

-- Forward declarations for the two halves of the response-event arming, which are
-- defined beside the frame they act on (§ Wiring) and called from the request
-- lifecycle above it.
local armResponseEvents, disarmResponseEvents

-- ── Generation (§9.2B, ruling B.11) ─────────────────────────────────────────
--
-- `BBB:AuctionGeneration()` in Constants.lua is the SOLE discriminator and is
-- consumed here, never re-derived: a third ladder is a third answer. What this
-- file adds is the SESSION LATCH — the client telling us the legacy auction script
-- is deprecated on this realm is final over every rung — and the re-read cadence:
-- on every `AUCTION_HOUSE_SHOW`, never cached for the session, because a
-- progression realm can roll over between two visits.
local function readGeneration(self)
    if generationLatch then return generationLatch end
    local ok, value = guarded(self.AuctionGeneration, self)
    if not ok or type(value) ~= "string" then return "unknown" end
    return value
end

-- The auction-house generation this file is currently arbitrating for: `legacy`,
-- `modern` or `unknown`.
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

-- Whether an auction house is open in front of the player. The scanner's published
-- three-state read wins where that file ships AND was wired, because it owns
-- `AUCTION_HOUSE_CLOSED` on those flavors and is therefore the copy that has
-- actually seen the close; our own view answers everywhere else — Retail, the one
-- client that loads no scanner, and a crawl flavor whose scanner was
-- never wired (no market consent, or a realm with no upload lane), where the
-- private close listener keeps it honest. `nil` from the scanner means "we have not
-- seen an auction house yet", which is not the same claim as "you are not at one" —
-- so it falls through rather than being read as false.
local function auctionHouseOpen(self)
    local ok, state = guarded(self.IsAuctionHouseOpen, self)
    if ok and state ~= nil then return state and true or false end
    return visitOpen == true
end

-- Does this client publish the call the current generation's search lane makes?
-- Asked of the CLIENT, never of the flavor: the legacy globals stay exported on a
-- client running the modern house, which is why presence answers "does this build
-- export it" and generation answers "is that system live here" — and both have to
-- agree before anything is issued.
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

-- Whether a coordinator request may be issued right now, and why not.
--
-- The order of the checks is deliberate and is the cheapest-first order
-- `Actions.lua:ActionFamilyEnabled` already uses: our own switches cost no client
-- read at all, so a switched-off build never touches the client; the generation
-- and the API presence answer for the whole visit; and only then are the two
-- volatile facts (the visit, the fight) and the pacing gate consulted.
--
-- `family` is an action family whose own kill switch also has to be on, or nil.
-- The answer is whether a request may go out, the refusal — one of
-- `BBB.AHC_READY_REASONS` — where it may not, and the seconds to wait where that
-- refusal is one that expires.
--
-- `unpaced` true answers every refusal but the pacing gate's, for a section with
-- nothing it could search: such a section must neither report the pacer nor arm a
-- wait on the client's gate that nobody is refused on — a wait whose re-read timers
-- would then run beside the crawl's own start retry for as long as the gate is shut.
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
    if inCombat() then return false, "combat" end
    if unpaced == true then return true, nil, nil end
    local paced, reason, retryAfter = self:AHPacingReady(generation)
    if not paced then return false, reason, retryAfter end
    return true, nil, nil
end

-- The player-facing sentence for a readiness reason, resolved at CALL time.
-- One home for six sentences, so the shopping, auctioning and cancel surfaces
-- cannot come to explain the same refusal three ways. `reason` is a member of
-- `BBB.AHC_READY_REASONS`.
function BBB:AHReadyText(reason)
    if reason == "ah_closed" then
        return BBB.LocaleLabel("AHC_NOT_READY_AH_CLOSED",
            "open the auction house first")
    elseif reason == "combat" then
        return BBB.LocaleLabel("AHC_NOT_READY_COMBAT",
            "not while you are in combat")
    elseif reason == "throttled" then
        return BBB.LocaleLabel("AHC_NOT_READY_THROTTLED",
            "the auction house is throttling — waiting for a turn")
    elseif reason == "generation_unknown" then
        return BBB.LocaleLabel("AHC_NOT_READY_GENERATION",
            "this client's auction house is one this addon cannot identify")
    elseif reason == "adapter_disabled" then
        return BBB.LocaleLabel("AHC_NOT_READY_DISABLED",
            "auction-house actions are switched off")
    elseif reason == "unsupported_client" then
        return BBB.LocaleLabel("AHC_NOT_READY_UNSUPPORTED",
            "this client does not support auction-house actions")
    end
    return nil
end

--- The sentence a surface shows while a foreign search holds the slot.
--- Deliberately anonymous: `hooksecurefunc` carries no caller identity, so
--- "another search is running" is the strongest claim this addon may make.
function BBB:AHYieldText()
    return BBB.LocaleLabel("AHC_WAITING_FOREIGN",
        "waiting — you or another addon is searching")
end

-- ── Pacing (§9.2E) ──────────────────────────────────────────────────────────

-- How many calls the trailing window still admits. A DROPPED throttled message
-- halves the allowance for the next minute, which is the client telling us our own
-- estimate of the ceiling was wrong.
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
-- A refusal on the client's own query gate used to be the one refusal with no exit
-- at all: `throttled` with no countdown, which is also the exact shape of a visit
-- whose search budget is spent, and nothing in this file listening for the gate
-- reopening. So the consumers read a round trip as a closed visit — the one-shot
-- deferral and the search adapter's retry both arm only on a countdown, and the
-- shopping run stopped on "this visit's searches are spent" — and a surface that
-- painted the refusal kept it until some unrelated event repainted it. On WoW Forever
-- that was the whole visit (owner report, 2026-09-25).
--
-- Both generations' gates are waited on here, because both latch a painted surface
-- the same way: the modern `IsThrottledMessageSystemReady()` (shut for the round trip
-- of every throttled message anybody sends) and the legacy `CanSendAuctionQuery()`
-- (shut behind every query, the crawl's pages and Blizzard's browse included). Only
-- the MODERN refusal carries a countdown and can park a search: the legacy one still
-- answers none, because its consumers read a first `false` as an answer rather than
-- a delay, and that contract is theirs. (The cancel sweep's first search blocks its
-- row on it; between two of its own searches the sweep waits the gate out itself,
-- `AHCancel.lua`'s `awaitGate`.)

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

-- The gate as the client reads it right now, for `generation`. Absent, or raising,
-- reads OPEN — the same direction the pacing read takes: a client with no readiness
-- predicate has no readiness state to wait for.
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

-- The surfaces whose section state reads `BBB:AHReady`, by their published refresh
-- method. Asked, never assumed: each ships in its own file, and a client or a build
-- without one of them is a client with one fewer surface to tell.
local READINESS_SURFACES = { "AuctioningRefresh", "CancelScanRefresh", "ShoppingRefresh" }

-- Tell every surface that painted the refusal to paint again. Each in its own pcall:
-- a surface that raises must not keep the next one on its stale sentence.
local function announceReadiness(self)
    for _, method in ipairs(READINESS_SURFACES) do
        local fn = self[method]
        if callable(fn) then pcall(fn, self) end
    end
end

-- Hand the parked search its answer and forget it: `true` when the gate reopened,
-- or false plus the reason the wait ended without it. Taken off the slot BEFORE the
-- call, because the continuation may park a fresh wait of its own.
local function releaseWaiter(reopened, reason)
    local waiter = gateWaiter
    gateWaiter = nil
    if callable(waiter) then pcall(waiter, reopened, reason) end
end

-- The wait is over: forget it and say so. Only a refusal somebody was actually handed
-- is worth a repaint — Blizzard's own auction house answers throttled messages all
-- visit long, and every one of those answers is a ready edge. The surfaces repaint
-- FIRST, over a gate that reads open, and the parked search goes out after them: its
-- own query shuts the gate again, and a surface repainted behind it would read that
-- shut gate and paint the very refusal this is ending.
local function reopenGate(self)
    if not gateWaiting then return false end
    gateWaiting = false
    gateWatch = nil
    announceReadiness(self)
    releaseWaiter(true)
    return true
end

-- The wait ends WITHOUT the gate reopening: the visit ended, or the player cancelled
-- the parked search. The re-read chain goes with it.
local function abandonGateWait(reason)
    gateWaiting = false
    gateWatch = nil
    releaseWaiter(false, reason)
end

-- Arm the ONE re-read chain, if none is armed. Every tick re-checks its own token, so
-- a chain the end of the visit (or a reopen) dropped does nothing when it fires.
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
        -- The end of a visit ends the wait: the surfaces repaint on the close, and a
        -- gate read behind a closed house describes nothing anybody can press.
        if not auctionHouseOpen(self) then
            abandonGateWait("ah_closed")
            return
        end
        if currentGateOpen(self) then
            reopenGate(self)
            return
        end
        -- Past the fast reads the chain slows down rather than stopping: it is only
        -- armed while a refusal is outstanding, and the end of the visit ends it.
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

-- A refusal on the client's own gate: remember it, and make sure something re-reads
-- the gate until it reopens.
local function refuseOnGate(self)
    gateWaiting = true
    armGateWatch(self)
end

--- Whether a `throttled` answer right now is a wait on the client's own gate — one
--- this file re-reads and announces the end of — rather than a spent visit. False
--- once the visit's budget is spent (only reopening the house frees that), and false
--- over a gate that already reads open again.
function BBB:AHGateWaiting()
    if not gateWaiting then return false end
    if visitSearches >= math.max(0, tonumber(BBB.AHC_VISIT_SEARCH_BUDGET) or 60) then
        return false
    end
    return not currentGateOpen(self)
end

--- Park ONE continuation on the client's gate: `fn(true)` once it reopens, or
--- `fn(false, reason)` when the visit ends or the player cancels first. Answers
--- whether it was parked — only while a gate refusal is outstanding. One slot,
--- because the search adapter holds one search at a time: a newer park replaces the
--- older, whose own search the adapter has already finished. The adapter parks only
--- on the modern gate, the one refusal that hands it a countdown.
function BBB:AHAwaitGate(fn)
    if not callable(fn) or not self:AHGateWaiting() then return false end
    gateWaiter = fn
    armGateWatch(self)
    return true
end

-- Whether the pacing gate for `generation` is open, without spending anything.
-- Answers that, the reason word `throttled` where it is not, and — for every wait
-- that frees itself — the seconds after which asking again is worthwhile: the exact
-- countdown for our own floor and window, the re-read interval for the modern
-- client's gate. A spent visit budget answers NO figure, because only reopening the
-- auction house frees it, and the consumers read the missing figure as exactly that.
-- The legacy `CanSendAuctionQuery()` refusal still answers none, as it always has.
function BBB:AHPacingReady(generation)
    if visitSearches >= math.max(0, tonumber(BBB.AHC_VISIT_SEARCH_BUDGET) or 60) then
        return false, "throttled", nil
    end
    local at = nowSeconds()
    if generation == "legacy" then
        -- The foreign-query yield, and it is a PACING fact rather than a readiness
        -- one: somebody outside this addon holds the shared slot, and the six-reason
        -- vocabulary spells that `throttled`. Legacy only — see openYieldWindow.
        if yieldUntil and at < yieldUntil then
            return false, "throttled", yieldUntil - at
        end
        -- The client's own gate is obeyed UNCONDITIONALLY where it exists: it
        -- reports contention rather than a countdown, so a first return of false is
        -- an answer and not a delay we may shorten. The answer still carries no
        -- figure, but it is WAITED ON: the gate publishes no reopen event, and a
        -- surface that painted this refusal is repainted once it reopens (see "The
        -- client gate's way back open").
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
        -- Absent means we cannot tell, and a client that publishes no readiness
        -- predicate still answers searches — so the window below is the only gate
        -- there. Present and false is the client refusing, which is final FOR NOW:
        -- the gate reopens by itself, so the refusal carries the re-read interval as
        -- its countdown and the coordinator waits for the reopen on the caller's
        -- behalf (see "The client gate's way back open").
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

-- Charge one throttled-message call against the modern window, or one legacy
-- query against the coordinator floor. EVERY server request an adapter makes goes
-- through here, `RequestMoreItemSearchResults` and
-- `RequestMoreCommoditySearchResults` included — the modern search step permits
-- two of those per search, so a two-hundred-task run is up to six hundred
-- throttled-message calls, not two hundred, and a counter that metered only the
-- searches would report a third of the traffic it was bounding.
--
-- `generation` defaults to the current one. The answer is whether a token was
-- spent, the refusal word where none was, and the seconds until the gate reopens.
function BBB:AHTakeToken(generation)
    generation = generation or self:AHGeneration()
    local open, reason, retryAfter = self:AHPacingReady(generation)
    if not open then return false, reason, retryAfter end
    local at = nowSeconds()
    if generation == "legacy" then
        lastLegacyQueryAt = at
    else
        modernSpend[#modernSpend + 1] = at
    end
    visitSearches = visitSearches + 1
    return true, nil, nil
end

--- How much of this visit's targeted-search budget is spent, and what the ceiling
--- is. Published here; the sentence that reports it belongs to another story.
function BBB:AHVisitSearchBudget()
    return visitSearches, math.max(0, tonumber(BBB.AHC_VISIT_SEARCH_BUDGET) or 60)
end

--- How many throttled-message calls the trailing window is currently holding.
function BBB:AHModernWindowSpend()
    pruneModernSpend(nowSeconds())
    return #modernSpend
end

-- ── The foreign-query yield, legacy only (§9.2F) ─────────────────────────────
--
-- TWO DIFFERENT TESTS FOR TWO DIFFERENT QUESTIONS, and conflating them is the P0
-- this design exists to avoid:
--
--   invalidation asks "is this hook fire the request I currently own?" — a
--   parameter fingerprint comparison, INDEPENDENT of AH_SELF_QUERY_DEPTH, so the
--   scanner's own crawl page (which raises the depth) invalidates us too.
--
--   yielding asks "was this somebody outside this addon?" — `depth == 0`. Only a
--   genuinely foreign query opens a window. A crawl page invalidates but does not
--   park us, and our search does not park the crawl either, which is the whole
--   point of the seam.
--
-- ON THE MODERN GENERATION THERE IS NO YIELD AT ALL. Modern requests are
-- serialised by the throttled-message system rather than by a shared slot, and the
-- player's ordinary interaction with Blizzard's auction house publishes
-- `ITEM_SEARCH_RESULTS_UPDATED` / `AUCTION_HOUSE_BROWSE_RESULTS_UPDATED`
-- continuously — so treating those as contention would park guided buying to the
-- ceiling repeatedly for no reason at all.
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

-- The parameter fingerprint of one legacy query. Name, exact-match flag and page,
-- which is exactly what §9.2C names — the three that tell OUR request apart from
-- any other consumer's on the one shared slot.
local function fingerprint(name, exactMatch, page)
    return ("%s|%s|%s"):format(
        tostring(name or ""), exactMatch and "1" or "0", tostring(tonumber(page) or 0))
end

-- ── Requests (§9.2C, §9.2G) ─────────────────────────────────────────────────

local function releaseRows()
    -- The pool is RETAINED and the used count reset: the immutability the caller
    -- sees is the handoff contract (the caller never writes a row), not a fresh
    -- allocation per row. A two-hundred-task run at up to two hundred rows a search
    -- is otherwise up to forty thousand row tables.
    rowPoolUsed = 0
end

--- A row table from the per-request scratch pool. Wiped before it is handed out,
--- so a recycled row can never carry a field from the search before it.
function BBB:AHAcquireRow()
    rowPool = rowPool or {}
    rowPoolUsed = rowPoolUsed + 1
    local row = rowPool[rowPoolUsed]
    if row == nil then
        row = {}
        rowPool[rowPoolUsed] = row
    else
        for key in pairs(row) do row[key] = nil end
    end
    return row
end

--- How many row tables the pool holds, and how many of them this search used.
function BBB:AHRowPoolState()
    return (rowPool and #rowPool or 0), rowPoolUsed
end

local function finish(self, request, ok, result, reason)
    if active == request then
        active = nil
        -- The completion events go with the request they belonged to (§9.2G): a
        -- handler that outlives its request is the thing this file's whole
        -- correlation apparatus exists to make harmless, and the cheapest way to
        -- keep that promise is to have no handler registered at all in between.
        if disarmResponseEvents then disarmResponseEvents() end
    end
    request.done = true
    if ok then
        snapshot = result
    else
        snapshot = nil
    end
    if callable(request.onDone) then
        pcall(request.onDone, ok, result, reason)
    end
end

-- The response deadline. Armed through `C_Timer.After` and re-checked against the
-- id/epoch pair when it fires, so a request that completed in the meantime costs
-- one table read rather than a spurious cancel.
local function armDeadline(self, request)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return end
    local seconds = math.max(0, tonumber(BBB.AHC_RESPONSE_TIMEOUT) or 8)
    pcall(timer.After, seconds, function()
        if request.done then return end
        if active ~= request then return end
        pcall(BBB.AHCancel, BBB, request.id, "timeout")
    end)
end

-- Submit one request. The coordinator decides whether it may go out, marks the
-- self-query depth around the adapter's own client call, and owns the response
-- from there.
--
-- `spec` carries:
--   band        "P0" | "P0b" | "P1" (P2 is the crawl and is never queued here)
--   family      the action family whose kill switch also gates it, or nil
--   itemKey     the modern lane's correlation key ({ itemID = n, ... })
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
--
-- Answers the request's id, or — where nothing was submitted — a readiness or
-- band refusal instead of it.
function BBB:AHRequest(spec)
    if type(spec) ~= "table" then return nil, "adapter_disabled" end
    local band = spec.band or "P0"
    if BANDS[band] == nil or band == "P2" then return nil, "adapter_disabled" end
    if not callable(spec.issue) then return nil, "adapter_disabled" end

    local ready, reason, retryAfter = self:AHReady(spec.family)
    if not ready then
        -- A P0 arriving inside a yield window is QUEUED, not dropped: the player
        -- pressed a button, and the surface says "waiting" (BBB:AHYieldText) rather
        -- than reporting a failure. Exactly ONE re-attempt is armed, at the moment
        -- the window is due to close; a second refusal is handed back and not
        -- re-armed, because a self-re-arming retry against a window another addon
        -- keeps refreshing is the starvation this file's own ceiling exists to
        -- bound, wearing a different hat.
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

    -- P1 is the only band with a minimum interval: it is a refresh nobody pressed,
    -- so it may not spend the slot at the rate a player's own click does. P0b is
    -- exempt by construction (§9.2D) — the player started the run, and a three
    -- second floor would make a two-hundred-task run take ten minutes.
    if band == "P1" then
        local floor = math.max(0, tonumber(BBB.AHC_REFRESH_MIN) or 3)
        if lastRefreshAt and (at - lastRefreshAt) < floor then
            return nil, "throttled"
        end
    end

    -- A P0 preempts. Anything already in flight loses the slot rather than the
    -- player's click waiting behind a refresh nobody asked for.
    if active then
        if BANDS[band] < BANDS[active.band] then
            self:AHCancel(active.id, "task_changed")
        else
            return nil, "throttled"
        end
    end

    local spent, spendReason = self:AHTakeToken(generation)
    if not spent then return nil, spendReason end

    requestSeq = requestSeq + 1
    local request = {
        id = requestSeq,
        epoch = epoch,
        band = band,
        family = spec.family,
        generation = generation,
        itemKey = spec.itemKey,
        name = spec.name,
        exactMatch = spec.exactMatch and true or false,
        page = tonumber(spec.page) or 0,
        read = spec.read,
        onDone = spec.onDone,
        runToken = spec.runToken,
        resume = spec.resume and true or false,
        issuedAt = at,
        observedFingerprint = false,
    }
    request.fingerprint = fingerprint(request.name, request.exactMatch, request.page)
    active = request
    snapshot = nil
    -- A stranger's results event is doubted for the request it interrupted and for no
    -- other: this one is about to ask the auction house itself.
    foreignResultsFor = nil
    releaseRows()
    if band == "P1" then lastRefreshAt = at end

    -- A player-pressed request asks the crawl to stand aside, ONCE. On the P0b band
    -- the "once" is per RUN rather than per step: two hundred steps meant two
    -- hundred pause calls, which parks the contribution sweep for the whole run —
    -- and the sweep is what earns the Classic three-hour price window, with a
    -- truncated one able to fall under `SCAN_PARTIAL_GRANT_MIN_ROWS`.
    if band == "P0" then
        self:AHPauseCrawl()
    elseif band == "P0b" then
        local token = spec.runToken or "run"
        if runToken ~= token then
            runToken = token
            self:AHPauseCrawl()
        end
    end

    -- The completion events, armed BEFORE the client call and not one line later: a
    -- client that answers inside `SendSearchQuery` (the modern lane does, whenever
    -- the results are already cached) would otherwise fire into a frame listening
    -- for nothing and the request would sit until its deadline.
    if armResponseEvents then armResponseEvents() end

    -- The adapter's own client call, with the self-query depth raised around it and
    -- lowered in the SAME protected span. An unprotected raise here would latch the
    -- depth for the rest of the session and every later query of ours would be
    -- classified as foreign by our own hook.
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

-- Cancel the in-flight request. Clears the slot, stops the response timer by
-- marking the request done, and DROPS THE SNAPSHOT with it: a player who searches
-- an item and then closes the auction house must not be left with live unit
-- prices, totals and sellers rendered against no in-flight action.
--
-- `id` is the request to cancel, or nil for whatever is active; `reason` is a
-- member of `BBB.AHC_CANCEL_REASONS`.
function BBB:AHCancel(id, reason)
    if not CANCEL_REASON_SET[reason] then reason = "cancelled" end
    -- A search parked on the client's gate is in flight from its caller's side even
    -- though no request is, so "cancel whatever is active" cancels it too: a stop
    -- press must not be followed by a query the moment the gate reopens.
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

-- THE END OF A VISIT, READ RATHER THAN HEARD. On the clients that load
-- `Scanner.lua` this file gets no `AUCTION_HOUSE_CLOSED` edge at all: that file
-- registers the event with a bare `RegisterEvent` and its own header states the
-- consequence — a surface taking it for itself silently REPLACES the crawl
-- teardown — so §9.2A2 has us read end-of-visit through its published
-- `BBB:IsAuctionHouseOpen()` instead. A published predicate is a POLL, so the
-- teardown has to happen where the value is consumed, which is exactly the shape
-- `Bridge.currentBucket` already uses for an expiring price bucket: a rule enforced
-- at READ time cannot be outlived by an edge that never fires. Without it a player
-- searches an item, walks away from the auctioneer, and the surface keeps rendering
-- live unit prices, totals and sellers against no in-flight action — which
-- workflow-plans-design §4.2 forbids.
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
        id = active.id, epoch = active.epoch, band = active.band,
        generation = active.generation, itemKey = active.itemKey,
        name = active.name, page = active.page, exactMatch = active.exactMatch,
    }
end

--- A diagnostic snapshot of the whole arbitration state. Read-only by
--- construction — every value is a copy — so a surface cannot steer the
--- coordinator by writing to what it reads.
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
        -- A refusal on the client's own gate that has not seen it reopen, and
        -- whether a search is parked on it.
        gateWaiting = gateWaiting,
        gateParked = gateWaiter ~= nil,
        pauseCalls = pauseCalls,
        -- The measured half of §9.2J's budget, beside the ceiling the adapters chunk
        -- against, and whether the row cap actually bound the last read.
        readSeconds = readSeconds,
        workBudgetMs = math.max(0, tonumber(BBB.AHC_WORK_BUDGET_MS) or 2),
        rowsTruncated = rowsTruncated,
        legacyHook = legacyHookInstalled,
        auctionHouseOpen = auctionHouseOpen(self),
        selfQueryDepth = tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0,
    }
end

-- ── The crawl hand-off (D-F.2's second entry point) ─────────────────────────

-- Ask the scanner's crawl to stand aside for a player action. Feature-detected:
-- `Scanner.lua` loads on four clients, so on the fifth (Retail) this
-- is a read of a nil field and nothing else. Bounded at the call site as well as inside the
-- scanner, because an unbounded pause is a way to park the contribution sweep for
-- a whole visit — which is the thing the seam exists to avoid, not to enable.
-- Answers whether a pause was actually requested.
function BBB:AHPauseCrawl()
    if not callable(self.PauseScanForPlayerAction) then return false end
    local seconds = math.max(0, tonumber(BBB.AHC_PAUSE_SCAN_SECONDS) or 8)
    local ok = pcall(self.PauseScanForPlayerAction, self, seconds)
    if ok then pauseCalls = pauseCalls + 1 end
    return ok
end

--- How many pause requests this session has issued. Published so the "at most one
--- per list run" property is a number a test reads rather than a sentence.
function BBB:AHPauseCallCount()
    return pauseCalls
end

--- Start a new P0b list run: the next P0b step spends this run's ONE pause call
--- and every step after it spends none. A run that never calls this still pauses
--- exactly once, because the token defaults; what this gives a caller is the right
--- to start a SECOND run in the same visit and have it pause once too.
function BBB:AHBeginListRun()
    runToken = nil
end

-- ── Correlation and delivery ────────────────────────────────────────────────

-- Hand the reader's rows to the caller, in bounded turns inside a pcall. The
-- containment is not decorative: an unprotected raise inside an event handler
-- propagates into the client's own frame dispatch.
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
        -- What the read actually cost, whether or not it succeeded: a read that
        -- raised after two hundred rows is exactly the one worth having a number for.
        readSeconds = math.max(0, nowSeconds() - startedAt)
        if not ok then
            finish(self, request, false, nil, "cancelled")
            return
        end
        rows = value
    end
    -- The row budget, enforced here rather than trusted to the adapter, and the
    -- truncation is RECORDED: a caller handed 500 of 900 rows and told nothing would
    -- render "checked 500 listings" as though that were the market.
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

-- The modern lane's claim (§9.2C). v2 had none at all, so ANY
-- `ITEM_SEARCH_RESULTS_UPDATED` satisfied it — and the reader then re-read against
-- somebody else's result set, got zero rows, and the surface said SOLD OUT.
--
--   1. payload first: the event's own itemKey must equal the request's.
--   2. identity as the fallback, where the event carries no usable key.
--   3. a non-matching event is IGNORED — it neither delivers nor restarts the
--      timeout.
--   4. a zero-row completion arriving within one frame of a non-matching event
--      refuses `search_shape_unverified` rather than answering "sold out".
local function keyMatches(request, payload)
    if payload == nil then return nil end          -- no usable key: fall back
    local wanted = request.itemKey
    if type(wanted) ~= "table" then return nil end
    if type(payload) == "number" then
        return tonumber(wanted.itemID) == payload
    end
    if type(payload) ~= "table" then return nil end
    if payload.itemID == nil or wanted.itemID == nil then return nil end
    return tonumber(payload.itemID) == tonumber(wanted.itemID)
end

-- The append events (`RequestMore*SearchResults`' answers), which answer only a
-- request that asked for more. Declared ahead of the claim that reads them.
local APPEND_EVENTS = {
    ITEM_SEARCH_RESULTS_ADDED = true,
    COMMODITY_SEARCH_RESULTS_ADDED = true,
}

local function claimModern(self, payload, event)
    local request = active
    if not request or request.done then
        -- A results event with no in-flight request opens NO yield window: on the
        -- modern generation there is no shared slot to contend for.
        return
    end
    if request.generation ~= "modern" then return end
    if request.epoch ~= epoch then
        finish(self, request, false, nil, "invalidated_generation")
        return
    end
    -- An append answers the request that asked for more and nothing else: a fresh
    -- query's answer is the reset, and an append landing in front of it is the
    -- tail of somebody else's paging over a set this query is about to replace.
    if APPEND_EVENTS[event] and not request.resume then return end
    local matched = keyMatches(request, payload)
    if matched == false then
        -- Ignored, and REMEMBERED AGAINST THIS REQUEST: the zero-row completion that
        -- follows it is the false-sold-out case, and the only way to tell it apart
        -- from a genuine empty market is that something else answered just before.
        --
        -- The mark is the REQUEST's identity and not a timestamp, because the clock
        -- this file reads is not the frame clock: `nowSeconds()` prefers
        -- `GetTimePreciseSec`, which is not cached per frame and advances between two
        -- calls inside one (`GetTime` is the constant-per-frame one). A doubt written
        -- as "the clock at the event" was therefore already in the past by the time
        -- the reader asked, on exactly the generation whose clients publish that
        -- clock, and the surface said SOLD OUT off somebody else's empty result set.
        foreignResultsFor = request.id
        return
    end
    -- `matched == nil` is step 2: the event carried no usable key, so the READ is the
    -- identity check — `GetCommoditySearchResultInfo(itemId, 1)` addresses the id
    -- directly, and the item lane's reader is handed our own `itemKey`, so a row that
    -- comes back at all came back for the item we asked about.
    --
    -- WHICH event answered travels to the reader: the client routes a search to the
    -- result lane its own item data names, so the event is the client's word for the
    -- lane where nothing could ask it first.
    request.answeredBy = event
    deliver(self, request)
end

-- Whether a zero-row completion may be reported as "sold out", or has to refuse
-- with `search_shape_unverified`. The adapters ask this; the coordinator answers
-- it, because only the coordinator saw the non-matching event.
--
-- ONE-SHOT, and scoped to the request the event landed in: the doubt belongs to the
-- one read that follows the stranger's answer. Installing a request clears it (that
-- request asked the auction house again, so its own empty answer is its own), and
-- asking spends it — a doubt that outlived its own read would refuse the NEXT
-- genuinely empty market too, for as long as nobody issued a fresh request.
--
-- Answers true when zero rows is a trustworthy answer.
function BBB:AHZeroRowsTrustworthy()
    local doubted = foreignResultsFor
    foreignResultsFor = nil
    return doubted == nil
end

-- ── Event edges ─────────────────────────────────────────────────────────────

--- The legacy post-hook. Called for EVERY `QueryAuctionItems`, ours included.
---
--- The order below is the whole D-F.2 narrowing in one function: integrity first
--- and unconditionally, pacing second and only for a genuinely foreign call.
function BBB:OnAHCoordinatorQuery(name, _minLevel, _maxLevel, page, _usable, _rarity,
        getAll, exactMatch)
    local at = nowSeconds()
    local seen = fingerprint(name, exactMatch, getAll and 0 or page)
    local request = active

    if request and not request.done and request.generation == "legacy" then
        if seen == request.fingerprint and not request.observedFingerprint then
            -- Ours, and the first fire that matches it. From here the next
            -- `AUCTION_ITEM_LIST_UPDATE` is claimable.
            request.observedFingerprint = true
        elseif seen ~= request.fingerprint then
            -- INTEGRITY, and it does not consult the depth: this query fills the
            -- same listing frame ours would have, so nothing captured across it is
            -- ours to keep no matter who asked. The crawl's own page raises the
            -- depth and lands here exactly like a stranger's browse.
            finish(self, request, false, nil, "invalidated_foreign")
        end
    end

    -- PACING, and only now. A query some BBB module issued is not the player
    -- claiming the slot, so it opens no window and refreshes none.
    if (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) > 0 then return end
    -- Belt and braces: a legacy query on a realm this file has resolved to modern
    -- is a shape nobody has seen, and opening a thirty-second ceiling for it would
    -- park guided buying on the flavor that has no shared slot to contend for.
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

--- The client dropped one of our throttled messages: halve the window's allowance
--- for the next minute and let the surface say the auction house is throttling.
function BBB:OnAHCoordinatorThrottleDropped()
    local window = math.max(0, tonumber(BBB.AHC_MODERN_WINDOW) or 60)
    modernAllowanceUntil = nowSeconds() + window
end

--- The client's throttled-message gate reopened (`AUCTION_HOUSE_THROTTLED_SYSTEM_READY`,
--- the resume signal spec 01 names for the modern lane). Believed only where the
--- client's own predicate agrees; otherwise the wait and its re-read chain stand.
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

--- A new auction-house visit. The generation is re-read (never cached for the
--- session), the visit budget is fresh, and no yield episode is inherited.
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

--- The visit ended. Registered through the fan-out ONLY where nothing else owns
--- the event: `Scanner.lua` takes `AUCTION_HOUSE_CLOSED` with a bare
--- `RegisterEvent` wherever it is wired and its own header states the
--- consequence — a surface registering it for itself silently REPLACES the crawl
--- teardown. On those flavors it arrives on this file's private frame instead,
--- which is a different listener and replaces nothing.
function BBB:OnAHCoordinatorClosed()
    visitOpen = false
    epoch = epoch + 1
    deferred = nil
    -- A wait on the client's gate belongs to the visit it was refused in, and so
    -- does a search parked on it, which is told the visit ended. Not reset on the
    -- SHOW edge: a surface can paint before this file hears the show, and a reset
    -- there would forget the very refusal the next ready edge has to answer.
    abandonGateWait("ah_closed")
    if active then self:AHCancel(active.id, "ah_closed") end
    snapshot = nil
end

--- The one P0 waiting behind an open yield window, or nil. Published so the
--- surface can say "waiting" against a fact rather than against a guess.
function BBB:AHDeferredRequest()
    return deferred ~= nil
end

--- Combat started: a protected write is refused in lockdown, so anything in flight
--- for a button that is about to disarm is cancelled rather than left to land.
function BBB:OnAHCoordinatorCombat()
    releaseWaiter(false, "combat")
    if active then self:AHCancel(active.id, "combat") end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- Every event this file needs beyond the two fan-out ones rides its OWN unnamed
-- frame, which is `BBB:InitScanner`'s private list-update frame pattern and for its reason: AceEvent
-- binds one callback per (addon, event), so a bare registration here would
-- silently replace whichever module registered first, and the failure would be
-- another lane going quiet rather than anything visible on this one.
-- The three events this file keeps registered for the whole session, because each
-- states a fact about the CLIENT rather than about a request: the realm telling us
-- its legacy auction script is deprecated latches the generation, a dropped
-- throttled message re-estimates the window's allowance, and the throttled-message
-- gate reopening ends a wait a surface was refused on. None has a request to belong
-- to — the gate is shut by Blizzard's own traffic between our searches too — and all
-- three matter between searches.
local STANDING_EVENTS = {
    { event = "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", method = "OnAHCoordinatorThrottleDropped" },
    { event = "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", method = "OnAHCoordinatorThrottleReady" },
    { event = "AUCTION_HOUSE_SCRIPT_DEPRECATED", method = "OnAHCoordinatorScriptDeprecated" },
}

-- The three completion events, REGISTERED ONLY WHILE A REQUEST IS IN FLIGHT.
--
-- Not an optimisation. §9.2G's rule is that no callback outlives its request, and
-- the cheapest way to keep a rule is to leave nothing for it to govern: between
-- searches there is no handler to reason about at all. It also keeps this file out
-- of the one measurement a second standing registration would change.
-- `AUCTION_ITEM_LIST_UPDATE` is the event `BBB:InitScanner` moved onto a
-- private frame precisely so that another addon taking it is DETECTABLE — the crawl
-- ends "listing-contended" rather than blaming the server — and a coordinator idling
-- on it would sit inside that measurement for the whole session rather than for the
-- length of one targeted search.
--
-- The two `*_ADDED` events answer a RESUME request only: after
-- `RequestMore*SearchResults` the client appends the next page and announces it on
-- the ADDED twin (Blizzard's own lists reset on UPDATED and only dirty their scroll
-- frame on ADDED), so a resumed read that waited for UPDATED waited for its deadline.
local RESPONSE_EVENTS = {
    { event = "AUCTION_ITEM_LIST_UPDATE", method = "OnAHCoordinatorListUpdate" },
    { event = "ITEM_SEARCH_RESULTS_UPDATED", method = "OnAHCoordinatorItemResults" },
    { event = "COMMODITY_SEARCH_RESULTS_UPDATED", method = "OnAHCoordinatorCommodityResults" },
    { event = "ITEM_SEARCH_RESULTS_ADDED", method = "OnAHCoordinatorItemResults" },
    { event = "COMMODITY_SEARCH_RESULTS_ADDED", method = "OnAHCoordinatorCommodityResults" },
}

-- The end of a visit, ON THIS FILE'S OWN FRAME, and only where the fan-out cannot
-- carry it. Where `Scanner.lua` loads, its bare AceEvent registration owns the
-- event and a fan-out registration would replace the crawl teardown — but the
-- scanner is WIRED only under market consent on an uploadable realm, so on Classic
-- Era, on Hardcore and for any player who declined market consent its published
-- read answers nil for the whole session. A private frame is a different listener
-- from AceEvent's, so taking the event here replaces nothing, and it is what keeps
-- this file's own view of the visit from latching open at the first one.
local CLOSE_EVENT = "AUCTION_HOUSE_CLOSED"

local FRAME_EVENTS = {}
for _, row in ipairs(STANDING_EVENTS) do FRAME_EVENTS[row.event] = row.method end
for _, row in ipairs(RESPONSE_EVENTS) do FRAME_EVENTS[row.event] = row.method end
FRAME_EVENTS[CLOSE_EVENT] = "OnAHCoordinatorClosed"
local privateCloseListener = false

local responseEventsArmed = false

-- Arm and disarm are idempotent and feature-detected: a client that publishes two of
-- the three response events raises on the third, and one pcall PER registration is
-- what keeps the other two.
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
        -- One pcall PER registration: a client that publishes some of these raises
        -- on the others, and a single protected block around the loop would lose
        -- every registration after the raise.
        pcall(frame.RegisterEvent, frame, row.event)
    end
    eventFrame = frame
    return frame
end

--- Wire the coordinator. Idempotent: an AceAddon disable/enable cycle re-asserts
--- the fan-out registrations (which is what `AddEventListener` is for) and reuses
--- the frame and the hook rather than opening a second of either.
function BBB:InitAHCoordinator()
    -- FIRST, ahead of every registration, and the flag latches only once the hook
    -- is actually installed — `BBB:InitScanner`'s ordering argument applies
    -- unchanged: this whole function runs inside Core's `step()` pcall, so a raise
    -- anywhere in it is swallowed, and being event-wired with the invalidation hook
    -- missing is the one state worth making unreachable.
    --
    -- TYPE-GUARDED ON THE TARGET. `hooksecurefunc` ASSERTS its target is a
    -- function, and on Retail `hooksecurefunc` exists while `QueryAuctionItems`
    -- does not — so checking for the hooking facility alone would raise on the one
    -- flavor the modern lane is for.
    if not legacyHookInstalled and callable(_G.hooksecurefunc)
        and type(_G.QueryAuctionItems) == "function"
    then
        local ok = pcall(_G.hooksecurefunc, "QueryAuctionItems", function(
                name, minLevel, maxLevel, page, usable, rarity, getAll, exactMatch)
            -- pcall'd: this runs inside the CALLER's `QueryAuctionItems` frame, so
            -- a raise here propagates into Blizzard's own code or another addon's.
            pcall(BBB.OnAHCoordinatorQuery, BBB,
                name, minLevel, maxLevel, page, usable, rarity, getAll, exactMatch)
        end)
        if ok then legacyHookInstalled = true end
    end

    buildEventFrame(self)

    -- Priority 25 (§9.2A2). Not 20: `AuctionTab.lua` already holds that slot and
    -- `Collectors.lua` seeds the modern cue at 30 behind it, so 20 would tie this
    -- file with the panel it feeds in an order set by Core's wiring. The full
    -- ordering is 0 scanner · 10 owned auctions · 20 AuctionTab · 25 coordinator ·
    -- 30 modern cue.
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHCoordinatorShow", 25)

    -- The shipped safe-precedent guard (`OwnedAuctions.lua`'s own close
    -- registration): take the close event through the fan-out only where nothing
    -- else owns it, i.e. on Retail, where no `Scanner.lua` loads.
    -- Where the scanner IS loaded its published `BBB:IsAuctionHouseOpen()` answers
    -- first, and this file's private frame hears the close for the sessions in which
    -- the scanner was never wired (see CLOSE_EVENT).
    if not self.OnAuctionHouseClosed then
        pcall(self.AddEventListener, self, CLOSE_EVENT, "OnAHCoordinatorClosed")
    elseif not privateCloseListener and eventFrame and callable(eventFrame.RegisterEvent) then
        privateCloseListener = pcall(eventFrame.RegisterEvent, eventFrame, CLOSE_EVENT)
            and true or false
    end

    -- Entering combat disarms every confirmation, so anything in flight for one is
    -- cancelled. Through the fan-out like the shell's own combat edges.
    pcall(self.AddEventListener, self, "PLAYER_REGEN_DISABLED", "OnAHCoordinatorCombat")

    wired = true
    return wired
end

--- Whether `InitAHCoordinator` has run, and what it managed to wire. Published for
--- the tests that assert the Retail install raises nothing.
function BBB:AHCoordinatorWiring()
    return {
        wired = wired,
        legacyHook = legacyHookInstalled,
        eventFrame = eventFrame ~= nil,
        ownsCloseEvent = callable(BBB.OnAHCoordinatorClosed)
            and BBB.OnAuctionHouseClosed == nil,
        -- The private-frame close listener on a flavor whose scanner owns the
        -- fan-out registration. Not ownership: AceEvent's binding stays the
        -- scanner's, which is the property `ownsCloseEvent` reports.
        privateCloseListener = privateCloseListener,
    }
end
