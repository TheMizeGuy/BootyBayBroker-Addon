-- AHCancel.lua — the cancel-scan lane's READ half: the player's own live listings,
-- the lane's own owned query, its three-state visit predicate, and the four rule
-- arms that turn a listing plus a market into a verdict.
--
-- WHY THIS LANE OWNS ITS OWN OWNED READ (AUC-D2). `OwnedAuctions.lua` is the
-- collector, and it queries in exactly ONE place (`BBB:OnOwnedAuctionsShow`), once
-- per visit at AUCTION_HOUSE_SHOW, and its only re-query path is file-local,
-- publishes no entry point and is modern-only by construction. A cancel needs a live
-- owned re-read no older than `AH_OWNED_REVALIDATE_MAX_AGE`, and on a legacy realm
-- the freshest data before a first cancel would otherwise be from the start of the
-- visit — so the 2 s guard could never pass and the whole revalidation would be
-- theatre. This file therefore calls the generation's own query itself,
-- feature-detected and pcall'd, and EDITS THAT COLLECTOR NOT AT ALL: its
-- single-owner event registrations stay exactly as they are.
--
-- TWO COSTS OF THAT CHOICE, stated rather than hidden. (i) The completion event our
-- query produces also reaches the collector's own leading-edge coalescer, so a scan
-- can cost ONE extra capture of the same list — replace-on-upload per character, so
-- idempotent rather than corrupting. (ii) The rate is bounded by this file's own 2 s
-- leading-edge coalescer plus the visit-start deferral: the lane sits behind the
-- collector in the AUCTION_HOUSE_SHOW fan-out (priority 35) and never queries while
-- the collector's own visit query is outstanding — it reads the answer to THAT query
-- instead.
--
-- EVENT ROUTING IS PER EVENT, NOT PER POLICY, because AceEvent binds ONE callback
-- per (addon, event) and a second bare `RegisterEvent` for an event another module
-- owns silently REPLACES it. Which module holds what is flavor-dependent:
-- `Scanner.lua` loads on four clients (not Retail), `OwnedAuctions.lua` on every
-- flavor, and the collector's own close registration sits inside its MODERN branch.
-- So:
--
--   AUCTION_OWNED_LIST_UPDATE / OWNED_AUCTIONS_UPDATED — a PRIVATE unnamed frame,
--     the shape `Scanner.lua` already uses for its own list updates. Registered per
--     GENERATION, so only the chosen path's completion event is ever live.
--   AUCTION_HOUSE_CLOSED — never bare-registered. Where a module already owns it
--     the lane reads that module's answer; where NOBODY owns it (a build where
--     neither module loaded) the lane takes it on its own private frame inside a
--     pcall.
--   AUCTION_HOUSE_SHOW — the `Collectors` fan-out at priority 35, behind scanner 0,
--     owned auctions 10, AuctionTab 20, coordinator 25 and the modern cue 30.
--
-- WHERE THE WRITE HALF IS. Below, under its own banner (ES-AUC-11): the `cancel`
-- family's registration with `Actions.lua`, the live revalidation the player's click
-- runs, the one protected call, the observation window that says what the client
-- actually did, and the repost lineage hand-off. The two halves share this file
-- because they share the owned read: a revalidation that re-read the player's
-- listings through a second accessor would be revalidating against a different list
-- from the one the queue was built from.
--
-- IT RE-DERIVES NOTHING THE PROGRAM ALREADY DECIDED. The generation verdict comes
-- from `BBB:WorkflowActionGeneration()`, the targeted-search permission from
-- `BBB:WorkflowSearchAllowed()`, the resume point from `BBB:WorkflowScanCursor` /
-- `BBB:AdvanceWorkflowScanCursor`, the action block from `BBB:WorkflowActionTask`
-- (the sole reachable route to one), and the search itself from `BBB:AHSearch`
-- through the coordinator. There is no flavor-to-generation table here and there
-- never may be.

local ADDON_NAME, BBB = ...

-- ── Switches and bounds ─────────────────────────────────────────────────────

-- The lane's own kill switch (D-H). Default ON and fail-visible: a switched-off
-- lane refuses with a word the surface has a sentence for, never silently.
BBB.AH_CANCEL_ENABLED = BBB.AH_CANCEL_ENABLED ~= false

-- How old an owned read may be when a cancel is revalidated against it. The write
-- half enforces it at confirm time, and meets it by reading the client's own list
-- again inside the click (`readOwnedNow`), which needs no query and is always 0 s old.
-- It bounds the CONFIRMATION only: a sweep starts from any read of this visit.
BBB.AH_OWNED_REVALIDATE_MAX_AGE = BBB.AH_OWNED_REVALIDATE_MAX_AGE or 2

-- How long an owned query may stand unanswered before a PLAYER's press asks again.
-- The throttled-message system can drop a message (AUCTION_HOUSE_THROTTLED_MESSAGE_
-- DROPPED), and the lane waited on the collector's visit query and on its own with
-- nothing bounding the wait: one dropped answer left every press refused "a read is
-- already coming" for the rest of the visit. Past this bound a forced read (a press)
-- asks again; below it the answer is simply on its way.
BBB.AH_OWNED_QUERY_GRACE = BBB.AH_OWNED_QUERY_GRACE or 4

-- Seconds one completed owned read suppresses another. LEADING edge, like the
-- collector's: the owner list is readable only while the frame is open, so the read
-- runs where the data is guaranteed readable and the rest of the burst is dropped.
BBB.AH_OWNED_DEBOUNCE = BBB.AH_OWNED_DEBOUNCE or 2

-- How many "results still assembling" answers one visit may refuse before the lane
-- reads anyway. A readiness predicate the client may never satisfy would otherwise
-- take the lane down silently, which is worse than one early capture — the same
-- hazard, and the same bound, the collector already carries.
BBB.AH_OWNED_PENDING_SKIP_MAX = BBB.AH_OWNED_PENDING_SKIP_MAX or 3

-- The most owned rows one read keeps. A ceiling on the WALK as well as on the
-- stored rows, because a bogus client count would otherwise drive that many
-- full-cost iterations on an event that re-fires on every post, cancel, buyout and
-- expiry for the whole visit.
BBB.AH_OWNED_MAX_ROWS = BBB.AH_OWNED_MAX_ROWS or 500

-- One run's own search ceiling, a SUB-BUDGET of the visit's shared
-- `limits.maxTargetedSearchesPerVisit`: a run that starts with 18 searches left
-- scans 18 items and says so.
BBB.AH_CANCEL_SCAN_MAX_SEARCHES = BBB.AH_CANCEL_SCAN_MAX_SEARCHES or 60

-- How long one item's market reading, taken on this visit, stands in for a new search.
-- The search is per ITEM, so a second listing of the same item needs none, and a
-- Rescan pressed between cancels re-reads the player's listings without paying for a
-- market it read a minute ago: every cancel used to force a full rescan, and the
-- visit's sixty searches then cancelled two listings of twenty-five (adversarial
-- review, 2026-09-29). The row still shows the reading's own age.
BBB.AH_CANCEL_READING_REUSE = BBB.AH_CANCEL_READING_REUSE or 300

-- How long one of the sweep's searches may stand unanswered before the section says
-- the auction house is holding it. The modern gate reopens on a client event, and a
-- client that never sends it held the section on "checking the market" for as long as
-- the player waited; a healthy search answers in well under a second.
BBB.AH_CANCEL_SEARCH_STALL = BBB.AH_CANCEL_SEARCH_STALL or 10

-- How many queue rows may carry a live market figure. Two: the row in flight and
-- the row next to confirm. Declared with the shipped `or` idiom so the surface story
-- that renders them consumes this value rather than minting a second one.
BBB.AH_LOWEST_VISIBLE_ROWS = BBB.AH_LOWEST_VISIBLE_ROWS or 2

-- The four rule kinds, spec 02's closed set, published as an ARRAY because the
-- surfaces iterate it.
BBB.AH_CANCEL_RULE_KINDS = { "undercut", "below_min", "expiring", "all" }

-- What a swept row can say about itself. `propose` is the only one that reaches a
-- confirmation; the other five are all the ways a listing is LEFT ALONE, and they
-- are distinct because a player acts on them differently.
BBB.AH_CANCEL_VERDICTS = {
    "propose", "top_listed", "within_threshold", "above_min", "not_expiring",
    "unavailable",
}

-- The words THIS lane can answer with, over and above the choke's own closed set
-- (`adapter_unsupported`, `wrong_character`, `wrong_realm`, `house_closed`,
-- `wrong_generation`, …) and the cross-cutting rules' (`throttled`). Each names a
-- fact the player can act on. The last two are TERMINAL rather than refusals — a
-- sweep that finished and one the player left — and they are in the same set
-- because `AHCancelScanState().reason` is one field: a surface iterating a set that
-- omitted them would render the end of a run as an unrecognised state.
BBB.AH_CANCEL_REFUSALS = {
    "adapter_disabled", "owned_unreadable", "owned_stale", "no_items",
    "visit_query", "coalesced", "in_flight", "budget_spent",
    "complete", "stopped",
    -- The write half's old terminal state: a confirmed cancel used to ABANDON the
    -- queue. It no longer does (reconcileQueue finds each row again by identity), and
    -- the word stays in the set so a surface reading an older state still has its
    -- sentence.
    "rescan_required",
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    return pcall(fn, ...)
end

-- The frame clock, in the coordinator's own idiom, and NIL where the client
-- publishes neither. Nil rather than 0, and the difference is load-bearing in both
-- directions: a constant 0 makes every age read 0, which would leave the coalescer
-- permanently suppressing the next read (age 0 is always inside the debounce) while
-- simultaneously telling the write half that a read taken an hour ago is two
-- seconds old. Unstamped means "this client cannot say", which the coalescer treats
-- as "no reason to wait" and the freshness guard treats as "not proven stale".
local function frameClock()
    if callable(_G.GetTimePreciseSec) then
        local ok, value = pcall(_G.GetTimePreciseSec)
        if ok and type(value) == "number" then return value end
    end
    if callable(_G.GetTime) then
        local ok, value = pcall(_G.GetTime)
        if ok and type(value) == "number" then return value end
    end
    return nil
end

-- A COUNT the client answered with, held to the shape its uses require before any of
-- them run: a finite, non-negative integer. The four clauses each reject a different
-- shape, in the idiom `OwnedAuctions.lua`'s own `ownedCount` uses — a NaN is truthy
-- and defeats every comparison it is fed to, an infinity collapses a walk bound, and
-- a fraction walks a prefix.
local function countOf(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- A COPPER cell. Degrades to 0 rather than to nil, because 0 is a real wire value
-- here ("nobody has bid") rather than a missing observation.
local function copperOf(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if n >= 2 ^ 53 or n ~= math.floor(n) then return 0 end
    return n
end

-- A band on the wire's own 1..4 scale, or nil where the row states none. A number
-- out of range is clamped; NO band stays nil rather than becoming 1 = "Short",
-- because this snapshot is what pane 1 and the cancel scan render and the `expiring`
-- rule arm reads. A missing band read as Short put "under 30 min" and "expiring" on
-- every sold row either house holds and on every row whose time left went unread —
-- which, while the modern reader took only the band, was every listing on WoW
-- Forever (owner report 2026-09-25) — and proposed each of them to an `expiring`
-- rule. The collector's wire tuple keeps its own 1 (`OwnedAuctions.lua` clampBand),
-- since the wire has no unknown.
local function bandOf(value)
    local n = tonumber(value)
    if n == nil or n ~= n then return nil end
    if n < 1 then return 1 elseif n > 4 then return 4 else return n end
end

-- The item id inside a canonical item key (`i:2589`, `i:2589:12`), plus the suffix
-- where the key carries one. A key this build cannot parse yields nil, which is a
-- row REFUSED rather than an itemID match — a substitution on a money surface is
-- worse than a refusal.
local function parseItemKey(key)
    if type(key) ~= "string" then return nil, nil end
    local id, suffix = key:match("^i:(%d+):(%d+)$")
    if id then return tonumber(id), tonumber(suffix) end
    id = key:match("^i:(%d+)$")
    if id then return tonumber(id), nil end
    return nil, nil
end

-- A money leaf's copper, or nil. The wire's leaf is `{copper, source}` or a reasoned
-- absence `{reason}`; an absence carries no number and must not read as zero.
local function leafCopper(leaf)
    if type(leaf) ~= "table" then return nil end
    return countOf(leaf.copper)
end

-- ── Lane state ──────────────────────────────────────────────────────────────
--
-- All of it per SESSION and none of it in SavedVariables. The sweep's ordering key
-- is explicitly session-only (§9.3 step 2): a margin-at-risk computed from last
-- visit's market is not a fact about this one, and the resume point that DOES
-- survive a reload is the shared workflow cursor, which is client state Bridge.lua
-- owns.
local eventFrame = nil
local ownedEventsArmed = nil
-- Which of the write half's two outcome events this client let us register. Kept as
-- a map rather than a flag because they are DIFFERENT facts: a client with no
-- `AUCTION_CANCELED` can still be observed through the owned-list diff, and a
-- readout that collapsed the two would report a lane as unwired when it is merely
-- less attributable.
local writeEventsArmed = {}
-- Forward-declared because it is defined beside the frame it acts on (§ Wiring) and
-- called from the read above it: a `local function` referenced from a function
-- defined EARLIER in the file resolves to a nil global instead, which is silent.
local armOwnedEvents
-- The write half's two, declared here for the same reason: `InitAHCancel` arms its
-- registrations and the owned completion event feeds its observation window, and
-- both of those live above the section that defines them.
local armCancelWriteEvents, onCancelOwnedRefreshed
local visitSource = "own"
local ownsCloseEvent = false
local wired = false

-- Our own view of the visit, for the flavors where no other module can answer.
-- Three states: true, false, and nil for "no auction house seen yet this session".
local visitOpen = nil

-- Whether the collector's once-per-visit query is still outstanding. Set when the
-- fan-out reaches us at AUCTION_HOUSE_SHOW on a client that carries the collector,
-- cleared by the completion event — which is the same event our own read wants, so
-- the deferral costs the lane nothing but a duplicate query.
local visitQueryOutstanding = false

local ownedSnapshot = nil
local ownedInFlight = false
local ownedSkips = 0
local ownedRefusals = 0

-- The visit and the scan press, in one table (the chunk's local budget):
--
--   visit         a serial bumped at every AUCTION_HOUSE_SHOW, stamped on each stored
--                 read, so a sweep starts only from a read of the listings in front
--                 of the player rather than from a list the last visit left;
--   pendingStart  the task a scan press asked for while there was no such read: the
--                 read is asked for, the section says it is reading, and the sweep
--                 starts when the read lands — "the scan starts when the list
--                 arrives", which the refusal's own sentence always promised;
--   startRefusal  why the last press started nothing, so the section can say so
--                 rather than repaint "press Scan my auctions" over a press that did
--                 nothing.
--   queryAt       when the owned query the lane is waiting on went out (the
--                 collector's visit query, or the lane's own), for the grace above;
--   readings      this visit's market reading per item and variant (the search's
--                 lowest, the lowest with a named owner, when it was read), which a
--                 second listing of the item and a Rescan reuse while it is fresh;
--   cancelled     how many cancels the player made on this visit, which the section's
--                 head says so a queue a cancel shortened never reads as unchecked;
--   serial        a count of stored owned reads, so a row the sweep built from an
--                 older read is found again in the newer one;
--   queueBuilds   how many times the queue was rebuilt, which the harness reads to hold
--                 a Rescan over this visit's readings to one build, not one per listing.
--   focus         the owned-list index the surface's cancel press stands on, and
--   focusNext     the one it would hand on to (`BBB:AHCancelFocus`): the licence's pair;
--   ranked        the resolved entries in queue order, which the licence reads its
--                 figures from without rebuilding the queue.
local lane = { visit = 0, pendingStart = nil, startRefusal = nil, queryAt = nil,
    readings = {}, cancelled = 0, serial = 0, queueBuilds = 0,
    focus = nil, focusNext = nil, ranked = {} }
-- Forward-declared: the owned read's completion event starts a pending sweep and
-- brings the queue into line with the list it read, and the sweep's starter and the
-- queue's reconciliation are defined with the sweep and the write half, below it.
local startScan, reconcileQueue

-- The three counters the write half's U3 guard reads (§9.3, the cancel path step 1).
-- On legacy an owner index is a POSITION in a list the server rebuilds, and nothing
-- correlates the row a queue was built from to the row the client will cancel — so
-- "no intervening list update" has to be a fact this file can state rather than one
-- it hopes for. Each counter is bumped where the event actually happens: a completed
-- owned read, a browse-list refresh, and a page request we ourselves issued. A
-- monotonic count rather than a boolean, because the guard compares the value taken
-- at revalidation against the value inside the click, and two updates that cancelled
-- out would read as none.
local ownedEpoch, listEpoch, pageEpoch = 0, 0, 0

local scan = nil
local queue = {}

-- ── The visit predicate ─────────────────────────────────────────────────────

local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

-- Blizzard's own frame, as the fallback every case falls through to. `nil` means
-- this client publishes no frame we recognise, so the question CANNOT BE ANSWERED —
-- and callers must never read that as "closed", because a false close abandons a
-- scan the player is watching.
local function frameVisible()
    for _, name in ipairs(AUCTION_FRAMES) do
        local frame = _G[name]
        if type(frame) == "table" and callable(frame.IsShown) then
            local ok, shown = pcall(frame.IsShown, frame)
            if ok then return shown and true or false end
        end
    end
    return nil
end

-- Is an auction house open in front of the player? `true`, `false`, or `nil` for
-- "cannot tell".
--
-- FOUR CASES, in order, each feature-detected and contained, because the one
-- predicate a naive reading would reach for does not exist on every flavor:
-- `BBB:IsAuctionHouseOpen()` is defined in `Scanner.lua`, which Retail does not
-- load, and the collector's own frame probe is file-local and equally absent
-- there.
--
--   1. the scanner's published three-state read, taken VERBATIM (its `nil` means
--      "no auction house seen yet", never "closed");
--   2. otherwise the collector's close, consumed through the fan-out it already
--      created rather than by taking its event;
--   3. otherwise this lane's own AUCTION_HOUSE_CLOSED registration;
--   4. and in every case where 1-3 answered nil, Blizzard's frame.
--
-- The answer is that three-state reading and nothing narrower.
function BBB:AHVisitOpen()
    if callable(self.IsAuctionHouseOpen) then
        local ok, state = pcall(self.IsAuctionHouseOpen, self)
        if ok and state ~= nil then return state and true or false end
    elseif visitOpen ~= nil then
        return visitOpen
    end
    return frameVisible()
end

-- ── The owned read ──────────────────────────────────────────────────────────

-- The generation this lane acts on, CONSUMED and never re-derived: `Constants.lua`'s
-- ladder is the sole discriminator and the coordinator adds the client's own
-- deprecation latch, and `BBB:WorkflowActionGeneration()` is the one reader of both.
local function generationOf(self)
    local ok, verdict = guarded(self.WorkflowActionGeneration, self)
    if ok and type(verdict) == "string" then return verdict end
    return "unknown"
end

-- The sort pin, in the shape this repo already ships (`Scanner.lua`'s
-- `SortAuctionSetSort` call): it sets the criteria the NEXT query carries, which is
-- what a read needs, while `SortAuctionApplySort` re-sorts the frame the player is
-- reading and is forbidden for that reason. It matters on the OWNER list because a
-- bulk poster's rows are identical by construction and the player can re-sort the
-- list by clicking a column header — which is not a completion event any guard
-- watches. Honours the owner knob and is contained, so an absent global is an
-- answer rather than a raise.
local function pinOwnerSort()
    if BBB.SCAN_PIN_SORT == false then return false end
    if not callable(_G.SortAuctionSetSort) then return false end
    local ok = BBB.ClientCallAll(_G.SortAuctionSetSort, "owner", "unitprice", false)
    return ok and true or false
end

-- Whether the client says its modern owned result set is complete. An absent
-- predicate answers "complete": it is a client that cannot report the state, not one
-- reporting a bad one.
local function modernOwnedReady()
    local ns = _G.C_AuctionHouse
    local probe = type(ns) == "table" and ns.HasFullOwnedAuctionResults or nil
    if not callable(probe) then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

-- One stored row. `unitCopper` is `floor(buyout / count)` because the capture stores
-- the STACK TOTAL (spec 02 §5.9 fact 1) and every rule arm compares per-unit prices;
-- computing it once here is what stops three call sites dividing three ways.
local function ownedEntry(o)
    local count = countOf(o.count) or 0
    local buyout = copperOf(o.buyout)
    return {
        index = o.index,
        itemId = o.itemId,
        count = count,
        buyoutCopper = buyout,
        bidCopper = copperOf(o.bid),
        timeLeftBand = bandOf(o.band),
        saleStatus = (tonumber(o.saleStatus) == 1) and 1 or 0,
        link = o.link,
        -- The modern cancel addresses a VALUE rather than a row position, so the id
        -- is carried through the shared entry rather than derived a second time from
        -- the raw row: the write half must cancel the auction this row IS, and an id
        -- re-read from a list that moved is the hazard AUC-D6 exists to remove.
        -- Absent on legacy, which has no such id and cancels by index.
        auctionId = o.auctionId,
        unitCopper = (count > 0) and math.floor(buyout / count) or 0,
    }
end

-- The legacy owner list. Every client read is feature-detected and contained: a
-- table another addon left over one of these globals raises "attempt to call a table
-- value" straight into the read otherwise, and a raise costs the whole capture — the
-- exact failure `OwnedAuctions.lua`'s own containment was introduced to stop.
local function readLegacyOwned()
    if not callable(_G.GetNumAuctionItems) then return nil, "owned_unreadable" end
    local ok, rawNum = BBB.ClientCallAll(_G.GetNumAuctionItems, "owner")
    if not ok then return nil, "owned_unreadable" end
    local num = countOf(rawNum)
    if num == nil then return nil, "owned_unreadable" end
    local cap = BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 500)
    -- A bound on the WALK, not merely on the stored rows: `#rows >= cap` never
    -- advances when rows are being DROPPED, so a bogus count would drive that many
    -- full-cost iterations with nothing collected.
    local walk = math.min(num, cap * 4)
    local rows, incomplete = {}, false
    for index = 1, walk do
        if #rows >= cap then break end
        local _, _, _, count, _, _, _, _, _, _, buyout, bid,
              _, _, _, _, saleStatus, apiItemId, hasAllInfo =
            BBB.ClientCallAll(_G.GetAuctionItemInfo, "owner", index)
        local itemId = tonumber(apiItemId)
        local link = BBB.ClientCall(_G.GetAuctionItemLink, "owner", index)
        if not (itemId and itemId > 0) and type(link) == "string" then
            itemId = tonumber(link:match("item:(%d+)"))
        end
        local status = (tonumber(saleStatus) == 1) and 1 or 0
        -- The SAME return means two things and `saleStatus` is the discriminator: an
        -- active row's value is a 1..4 band, a sold row's is the mail delivery
        -- countdown in seconds. A sold row simply has no band, so it is not asked
        -- for one.
        local band = nil
        if status == 0 then
            band = BBB.ClientCall(_G.GetAuctionItemTimeLeft, "owner", index)
        end
        count = countOf(count)
        if hasAllInfo == false then
            incomplete = true
        elseif itemId and itemId > 0 and count and count > 0 then
            rows[#rows + 1] = ownedEntry({ index = index, itemId = itemId,
                count = count, buyout = buyout, bid = bid, band = band,
                saleStatus = status, link = type(link) == "string" and link or nil })
        end
    end
    return rows, nil, incomplete
end

-- The modern owned list. One call, one table, and the per-unit derivation every
-- modern owned reader shares.
--
-- Each row's buyout is its STACK TOTAL, the figure `ownedEntry` and every reader of
-- this snapshot take (spec 02 §5.9 fact 1), and on the modern house the client's
-- `buyoutAmount` is a UNIT price (`OwnedAuctions.lua` OwnedAuctionStackTotal, which
-- the collector's upload and the Dashboard read too). Read as a total, a ten-stack at
-- 441 a unit came out at 44 a unit, under every competitor, and the undercut rule
-- read every undercut commodity stack as "lowest".
local function readModernOwned()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" or not callable(ns.GetOwnedAuctions) then
        return nil, "owned_unreadable"
    end
    local ok, list = pcall(ns.GetOwnedAuctions)
    if not ok or type(list) ~= "table" then return nil, "owned_unreadable" end
    local cap = BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 500)
    local rows = {}
    for index, row in ipairs(list) do
        if #rows >= cap then break end
        local itemId = type(row.itemKey) == "table" and tonumber(row.itemKey.itemID) or nil
        local count = countOf(row.quantity)
        if itemId and itemId > 0 and count and count > 0 then
            rows[#rows + 1] = ownedEntry({ index = index, itemId = itemId,
                count = count, buyout = BBB.OwnedAuctionStackTotal(row, count),
                bid = row.bidAmount,
                -- The row's own link, which names its random suffix: the worklist
                -- matches a suffixed task by it on this house as on the legacy one.
                link = type(row.itemLink) == "string" and row.itemLink or nil,
                -- The collector's own derivation, seconds first, on the wire's 1..4
                -- scale (`OwnedAuctions.lua` OwnedAuctionTimeLeftBand), so the two
                -- readers agree and nothing downstream holds two scales. Looked up at
                -- call time; nil is a row that states no time left.
                band = callable(BBB.OwnedAuctionTimeLeftBand)
                    and BBB.OwnedAuctionTimeLeftBand(row) or nil,
                saleStatus = row.status,
                auctionId = row.auctionID })
        end
    end
    return rows, nil, false
end

-- Ask the client for this character's own listings.
--
-- Refuses rather than queues: every refusal is a word the surface has a sentence
-- for, and none of them arms a timer. `opts.force` skips only the coalescer — the
-- visit-start deferral and the in-flight guard are not politeness, they are what
-- keeps one visit to one query.
--
-- `opts` is `{ force = boolean }`. Answers whether a read started, and the refusal
-- where none did — a member of `BBB.AH_CANCEL_REFUSALS`, or a choke word.
function BBB:AHOwnedRead(opts)
    opts = opts or {}
    if BBB.AH_CANCEL_ENABLED ~= true then return false, "adapter_disabled" end
    local generation = generationOf(self)
    if generation ~= "legacy" and generation ~= "modern" then
        return false, "wrong_generation"
    end
    -- Armed HERE as well as at the visit, because a client can settle its generation
    -- between the two and a read whose completion event was never registered would
    -- hang silently rather than answer.
    armOwnedEvents(self)
    -- `false` is the only reading that refuses. `nil` is "cannot tell", and a lane
    -- that treated it as closed would never read on a client whose frame it cannot
    -- probe.
    if self:AHVisitOpen() == false then return false, "house_closed" end
    local now = frameClock()
    -- A query standing unanswered past the grace was dropped, as far as a player's
    -- press is concerned: it asks again rather than waiting on an answer that is not
    -- coming. Nothing else does — no timer re-asks.
    if (ownedInFlight or visitQueryOutstanding) and opts.force and now and lane.queryAt
        and now - lane.queryAt >= math.max(0, tonumber(BBB.AH_OWNED_QUERY_GRACE) or 4) then
        ownedInFlight, visitQueryOutstanding = false, false
    end
    if ownedInFlight then return false, "in_flight" end
    if visitQueryOutstanding then return false, "visit_query" end
    -- An unstamped read (a client publishing no clock at all) is never coalesced:
    -- suppressing on an age nobody could measure would leave the lane holding one
    -- read for the session.
    if not opts.force and ownedSnapshot and now and ownedSnapshot.at then
        local age = now - ownedSnapshot.at
        if age >= 0 and age < math.max(0, tonumber(BBB.AH_OWNED_DEBOUNCE) or 2) then
            return false, "coalesced"
        end
    end
    if generation == "legacy" then
        if not callable(_G.GetOwnerAuctionItems) then return false, "adapter_unsupported" end
        pinOwnerSort()
        -- Contained: a table another addon left over the global raises "attempt to
        -- call a table value" otherwise, and a raise here runs inside a fan-out
        -- dispatch that would swallow it and leave the lane waiting for a completion
        -- event no query produced.
        if not BBB.ClientCallAll(_G.GetOwnerAuctionItems) then
            return false, "adapter_unsupported"
        end
        -- An owner-list PAGE REQUEST, which the write half's guard counts: a request
        -- in flight is a list about to be replaced, and an index revalidated before
        -- it is not an index the answer will honour.
        pageEpoch = pageEpoch + 1
    else
        local ns = _G.C_AuctionHouse
        local query = type(ns) == "table" and ns.QueryOwnedAuctions or nil
        if not callable(query) then return false, "adapter_unsupported" end
        local ok = pcall(query, {})
        if not ok then return false, "adapter_unsupported" end
        pageEpoch = pageEpoch + 1
    end
    ownedInFlight = true
    lane.queryAt = now
    return true, nil
end

--- What the lane last read, as a fresh per-call copy so no caller can reach the
--- lane's own table, or nil where nothing has been read this session.
function BBB:AHOwnedSnapshot()
    if type(ownedSnapshot) ~= "table" then return nil end
    local rows = {}
    for index, row in ipairs(ownedSnapshot.rows) do
        local copy = {}
        for key, value in pairs(row) do copy[key] = value end
        rows[index] = copy
    end
    return {
        at = ownedSnapshot.at,
        serial = ownedSnapshot.serial,
        visit = ownedSnapshot.visit,
        generation = ownedSnapshot.generation,
        rows = rows,
        truncated = ownedSnapshot.truncated,
        incomplete = ownedSnapshot.incomplete,
    }
end

--- How old the stored read is, in frame-clock seconds.
---
--- `nil` for two DIFFERENT absences, and both callers must treat it the same way —
--- as "no age to compare" rather than as zero: there is no read at all, or the read
--- carries no stamp because this client publishes no clock. A stamped read that
--- somehow reads backwards (the client's clock moved) answers 0 rather than a
--- negative, because a negative age would pass every freshness comparison.
function BBB:AHOwnedAge()
    if type(ownedSnapshot) ~= "table" then return nil end
    local now = frameClock()
    if now == nil or ownedSnapshot.at == nil then return nil end
    local age = now - ownedSnapshot.at
    if age < 0 then return 0 end
    return age
end

-- Keep one read of the player's own listings, stamped with the frame clock and the
-- visit it was taken in.
local function storeOwned(generation, rows, incomplete)
    local truncated = (generation == "modern" and not modernOwnedReady())
        or #rows >= BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 500)
    lane.serial = lane.serial + 1
    ownedSnapshot = {
        at = frameClock(),
        serial = lane.serial,
        visit = lane.visit,
        generation = generation,
        rows = rows,
        truncated = truncated and true or false,
        incomplete = incomplete and true or false,
    }
end

-- READ THE LIST THE CLIENT IS HOLDING, AGAIN, WITH NO QUERY. The owner list a legacy
-- `CancelAuction(index)` indexes, and the owned list a modern cancel's auction id
-- names, are the client's own copy — readable at any moment through the same reads
-- the completion event makes (`GetAuctionItemInfo("owner", i)`,
-- `C_AuctionHouse.GetOwnedAuctions()`). Read inside the player's click, that copy
-- IS the list the call acts on, so a row proven against it is proven at age zero,
-- however long the player took to press: AUC-D2's "owned read no older than
-- `AH_OWNED_REVALIDATE_MAX_AGE`", met where it matters. The two-second window this
-- replaces could only be met by a click landing within two seconds of a server
-- answer, which no player at a reading pace ever made (owner report 2026-09-29), and
-- a list the client changed WITHOUT an event was never looked at again at all.
-- Answers whether a read was stored; a client that cannot read its list now, a
-- modern set still assembling, or an empty read of a shut frame stores nothing.
local function readOwnedNow(self)
    local generation = generationOf(self)
    local rows, incomplete
    if generation == "legacy" then
        local read, _, partial = readLegacyOwned()
        rows, incomplete = read, partial
    elseif generation == "modern" then
        if not modernOwnedReady() then return false end
        rows = readModernOwned()
    end
    if not rows then return false end
    if #rows == 0 and self:AHVisitOpen() == false then return false end
    storeOwned(generation, rows, incomplete)
    return true
end

-- The completion event, on the lane's own private frame. Registered per generation,
-- so the path we did not choose can never deliver.
function BBB:OnAHCancelOwnedUpdate(_event)
    ownedInFlight = false
    visitQueryOutstanding = false
    -- Bumped on the EVENT rather than on a stored snapshot, and ahead of every
    -- refusal below: a completion this lane declined to store is still the client
    -- telling us the owner list moved, and the U3 guard is about that fact rather
    -- than about what we chose to keep.
    ownedEpoch = ownedEpoch + 1
    local generation = generationOf(self)
    if generation == "modern" and not modernOwnedReady() then
        -- The client has not finished assembling the set. Skipped up to the budget,
        -- then read anyway and RECORDED as truncated: a predicate the client may
        -- never satisfy would otherwise take the lane down with no chat line and no
        -- error, which is a worse failure than one early capture.
        if ownedSkips < math.max(0, tonumber(BBB.AH_OWNED_PENDING_SKIP_MAX) or 3) then
            ownedSkips = ownedSkips + 1
            return
        end
    end
    local rows, reason, incomplete
    if generation == "legacy" then
        rows, reason, incomplete = readLegacyOwned()
    elseif generation == "modern" then
        rows, reason, incomplete = readModernOwned()
    else
        return
    end
    if not rows then
        ownedRefusals = ownedRefusals + 1
        return
    end
    -- A zero-row read against a SHUT frame is indistinguishable from "the client
    -- dropped the list", and storing it erases a live ledger. Refused on both edges,
    -- exactly as the collector refuses it — and counted, so the surface can say the
    -- read did not happen rather than showing an empty one.
    if #rows == 0 and self:AHVisitOpen() == false then
        ownedRefusals = ownedRefusals + 1
        return
    end
    ownedSkips = 0
    storeOwned(generation, rows, incomplete)
    -- The queue follows the list: a listing the player cancelled in Blizzard's own
    -- window, or one that sold or ended, leaves it here (reconcileQueue).
    pcall(reconcileQueue, self)
    -- The write half's observation window closes on a STORED read: a listing that
    -- vanished from a list we refused to keep is not evidence of anything.
    onCancelOwnedRefreshed(self)
    -- And the post lane's, which matches its listing against this same read. Told
    -- here rather than left to hear the client's event on a frame of its own: that
    -- frame can run before this one has stored, and then the check reads the list the
    -- event had not refreshed yet.
    local postRefreshed = self.OnAHPostOwnedRefreshed
    if callable(postRefreshed) then pcall(postRefreshed, self) end
    -- A scan the player pressed for while there was no read of this visit starts now,
    -- on the read that just landed. Searching and ranking are what the
    -- assisted-execution boundary makes automatic; the press was the player's, and
    -- nothing here cancels anything.
    local pending = lane.pendingStart
    if pending ~= nil and self:AHVisitOpen() ~= false then
        lane.pendingStart = nil
        -- `chained`: the gate this read's own query may have shut is the run's own
        -- round trip, which the sweep waits out rather than reading as contention.
        pcall(startScan, self, pending, true)
    end
end

-- ── The rule arms ───────────────────────────────────────────────────────────

-- One listing against one rule, as a pure function of the numbers.
--
-- `own` is the player's own per-unit price; `lowest` is the OWN-LISTING-EXCLUDED
-- minimum, nil where nothing else is listed. Excluding our own rows is not tidiness:
-- including them makes `lowest == own` and silently suppresses every proposal, and
-- on a multi-character account character A's listing would flag character B's.
--
-- `row` is an owned row, `rule` the task's `rule` block, `item` the task's own
-- `items[]` entry whose values OVERRIDE the rule's, and `lowest` the competing
-- per-unit minimum. The verdict is a member of `BBB.AH_CANCEL_VERDICTS`.
function BBB:AHCancelVerdict(row, rule, item, lowest)
    if type(row) ~= "table" or type(rule) ~= "table" then return "unavailable" end
    local kind = rule.kind
    if kind == "all" then return "propose" end
    if kind == "below_min" then
        local floor = leafCopper(item and item.min) or leafCopper(rule.minUnitCopper)
        if floor == nil then return "above_min" end
        if row.unitCopper < floor then return "propose" end
        return "above_min"
    end
    if kind == "expiring" then
        local band = countOf(rule.expiringWithinBand)
        if band == nil then return "not_expiring" end
        -- A listing that states no time left (a client that answered neither field;
        -- a sold row never reaches a verdict, `buildWorklist`) was not checked, which
        -- is not the same as not expiring.
        local own = tonumber(row.timeLeftBand)
        if own == nil then return "unavailable" end
        if own <= band then return "propose" end
        return "not_expiring"
    end
    if kind == "undercut" then
        -- No competitor at all: the player IS the market, so there is nothing to be
        -- undercut by. The verdict, not the number.
        if lowest == nil then return "top_listed" end
        if row.unitCopper <= lowest then return "top_listed" end
        -- The threshold is USED, which is what "no separate cancel-threshold
        -- setting" rests on: a one-copper undercut proposing a cancel is churn that
        -- forfeits a legacy deposit.
        local threshold = leafCopper(item and item.u) or leafCopper(rule.undercutCopper) or 0
        if (row.unitCopper - lowest) > threshold then return "propose" end
        return "within_threshold"
    end
    return "unavailable"
end

-- THE IDENTITY TUPLE (§9.3, the cancel path step 1). Six cells the client answered
-- for one owned row, plus the LINK, which is what makes it an identity at all on
-- legacy: a bulk poster's listings are identical by construction (twenty stacks of
-- twenty at one price), so item id, count, buyout, bid, band and sale status match
-- several rows at once and a tuple of those alone would authorise a cancel on any of
-- them. The modern id joins it where the client publishes one, and there the tuple
-- is a belt beside the braces — a modern cancel addresses the id itself.
--
-- Taken at SWEEP time and compared again at revalidation: "the identity tuple must
-- equal what the row was built from" is a claim about two readings, so the first one
-- has to be kept. Held on the lane's own resolved record and deliberately NOT copied
-- into the queue's row model — the model is what a surface renders, and these are the
-- player's own listing figures, not a set of cells a section should be handed.
local function fingerprintOf(row)
    return {
        itemId = row.itemId,
        count = row.count,
        buyoutCopper = row.buyoutCopper,
        bidCopper = row.bidCopper,
        timeLeftBand = row.timeLeftBand,
        saleStatus = row.saleStatus,
        link = row.link,
        auctionId = row.auctionId,
    }
end

-- Which cells of two tuples disagree, as an array, or nil where none do. The FIELDS
-- rather than a boolean, because the refusal has to show the player a difference
-- rather than assert one.
local FINGERPRINT_CELLS = {
    "itemId", "count", "buyoutCopper", "bidCopper", "timeLeftBand", "saleStatus",
    "link", "auctionId",
}

local function fingerprintDiff(was, now)
    if type(was) ~= "table" or type(now) ~= "table" then return { "unreadable" } end
    local moved = nil
    for _, cell in ipairs(FINGERPRINT_CELLS) do
        if was[cell] ~= now[cell] then
            moved = moved or {}
            moved[#moved + 1] = cell
        end
    end
    return moved
end

-- WHAT A LEGACY LISTING IS, as against what it says right now. A live listing on the
-- legacy house never changes its item, its link, its count or its buyout; a bid can
-- land on it and its time left ticks down. So these four cells are how a row is found
-- again after the owner list moved under it (reconcileQueue), and the rest of the
-- tuple is still proven at the press, where a moved bid or band stops it with the
-- diff. Listings alike in all four are alike in everything a cancel is decided on.
local function identityOf(row)
    if type(row) ~= "table" then return nil end
    return table.concat({ tostring(row.itemId), tostring(row.link), tostring(row.count),
        tostring(row.buyoutCopper) }, "\1")
end

-- What a proposal is WORTH, and the sweep's ordering key. Session-only by
-- construction: it is held here and nowhere else, discarded on a reload, and never
-- written to SavedVariables.
local function riskOf(row, lowest)
    if lowest ~= nil and row.unitCopper > lowest then
        return (row.unitCopper - lowest) * row.count
    end
    return row.unitCopper * row.count
end

-- ── The sweep ───────────────────────────────────────────────────────────────

-- The worklist: every owned row whose item AND variant identity appear in the task's
-- own `items[]`. An itemID-only match would propose a cancel on the wrong listing, so
-- a key carrying a suffix demands a link that carries the same one, and an unreadable
-- link is a row REFUSED rather than an itemID match.
--
-- A SOLD row is not a listing any more: it is money on its way by mail, and neither
-- house lets it be cancelled (the confirm's own `CanCancelAuction` gate refuses it).
-- Swept, it spent one of the visit's targeted searches, came back "not checked" under
-- an `expiring` rule, and under `all` or `below_min` was proposed as a cancel the
-- player could never make. It is left off the worklist, and so out of the queue.
--
-- THE LINK IS READ BY THE ADDON'S ONE PARSER (Containers.lua's ParseItemLink, which
-- the post lane's variantOf reads too), never by a pattern of its own: the client
-- writes an empty field for a zero, so the suffix is the SEVENTH payload field, and a
-- pattern that took the third read a gem slot — nil on the live client's link, so a
-- suffixed task matched none of the player's listings. A link the parser cannot
-- represent (a bonus-id list) refuses a suffixed key, as an absent link does.
--
-- Each work item carries the suffix its search is asked with: the listing's own where
-- its link names one, else the key's. A suffixed listing is a version of the item the
-- search cannot address by the base id (AHSearchIdentityRefusal), whatever the key.
local function buildWorklist(action, rows)
    local wanted, order = {}, {}
    for _, entry in ipairs(action.items or {}) do
        local id, suffix = parseItemKey(entry.k)
        if id then
            wanted[id] = wanted[id] or {}
            wanted[id][#wanted[id] + 1] = { entry = entry, suffix = suffix }
            if #wanted[id] == 1 then order[#order + 1] = id end
        end
    end
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    local work = {}
    for _, row in ipairs(rows) do
        local candidates = (row.saleStatus ~= 1) and wanted[row.itemId] or nil
        local variant, readable = nil, false
        if candidates ~= nil and type(row.link) == "string" and callable(parser) then
            local id
            id, variant, readable = parser(row.link)
            readable = id ~= nil and readable == true
        end
        for _, candidate in ipairs(candidates or {}) do
            local matched = false
            if candidate.suffix == nil then
                matched = true
            elseif readable then
                matched = variant == candidate.suffix
            end
            if matched then
                local suffixId = candidate.suffix
                if readable then suffixId = variant end
                work[#work + 1] = { row = row, item = candidate.entry, suffixId = suffixId }
                break
            end
        end
    end
    return work
end

-- The queue position of the entry at one owned-list index, or nil.
local function rankedPosition(ranked, index)
    if index == nil then return nil end
    for position, entry in ipairs(ranked) do
        if entry.index == index then return position end
    end
    return nil
end

-- THE LICENCE FOLLOWS THE PRESS (cancel-2). At most `AH_LOWEST_VISIBLE_ROWS` rows carry
-- a market-derived figure (`lowestCopper`, `lowestAt`, `riskCopper`): the listing the
-- surface's press stands on and the one it would hand on to (`BBB:AHCancelFocus`),
-- then the queue's own first ranks for whatever the bound leaves. Licensed by rank
-- alone, a listing the player picked further down, or the default after two skips,
-- was armed under "Lowest -" beside its own "! undercut". Rewritten in place on the
-- queue's models, so moving the licence is not a rebuild. Answers whether any row's
-- figures changed.
local function applyLicence()
    local bound = math.max(0, math.floor(tonumber(BBB.AH_LOWEST_VISIBLE_ROWS) or 2))
    local ranked = lane.ranked or {}
    local chosen, count = {}, 0
    local wanted = { rankedPosition(ranked, lane.focus), rankedPosition(ranked, lane.focusNext) }
    for i = 1, 2 do
        local position = wanted[i]
        if position ~= nil and not chosen[position] and count < bound then
            chosen[position] = true
            count = count + 1
        end
    end
    for position = 1, #ranked do
        if count >= bound then break end
        if not chosen[position] then
            chosen[position] = true
            count = count + 1
        end
    end
    local changed = false
    for position, entry in ipairs(ranked) do
        local model = queue[position]
        if model ~= nil then
            local lowest, at, risk = nil, nil, nil
            if chosen[position] then
                lowest, at, risk = entry.lowestCopper, entry.lowestAt, entry.riskCopper
            end
            if model.lowestCopper ~= lowest or model.lowestAt ~= at
                or model.riskCopper ~= risk then
                model.lowestCopper, model.lowestAt, model.riskCopper = lowest, at, risk
                changed = true
            end
        end
    end
    return changed
end

-- Where the queue is rebuilt from what the sweep has resolved so far: the proposals
-- first, each tier ordered by margin at risk descending. The order is the whole
-- model; the LICENSED rows (applyLicence) are the only ones that carry a market-derived
-- figure — every other row renders the player's own price, a verdict and nothing that
-- could reconstruct that row's market lowest.
--
-- PROPOSALS LEAD because the licensed rows are "the row in flight and the row next to
-- confirm", and only a proposal is ever confirmed. `riskOf` counts a listing nobody
-- undercuts at its whole value, so ranked by risk alone the listings the player LEADS
-- outranked the ones to cancel, the licence went to them, and the armed proposal's
-- detail line read "Lowest -": the player never saw what they were undercut by
-- (cancel-scan diagnosis, 2026-09-29).
local function rebuildQueue()
    lane.queueBuilds = lane.queueBuilds + 1
    local rows = {}
    for index, entry in ipairs(scan and scan.resolved or {}) do rows[index] = entry end
    table.sort(rows, function(a, b)
        local aProposes, bProposes = a.verdict == "propose", b.verdict == "propose"
        if aProposes ~= bProposes then return aProposes end
        if a.riskCopper ~= b.riskCopper then return a.riskCopper > b.riskCopper end
        return a.order < b.order
    end)
    queue = {}
    for index, entry in ipairs(rows) do
        local model = {
            taskUid = entry.taskUid,
            itemId = entry.itemId,
            index = entry.index,
            count = entry.count,
            ownUnitCopper = entry.ownUnitCopper,
            verdict = entry.verdict,
            -- WHICH rule reached the verdict. `propose` means "undercut" only under the
            -- `undercut` rule; under `expiring` it means the listing is about to run out,
            -- and a surface that read every proposal as an undercut labelled an expiring
            -- listing "undercut" (pane 1, the cancel scan's verdict column).
            ruleKind = entry.ruleKind,
            timeLeftBand = entry.timeLeftBand,
            -- A legacy row the owner list no longer accounts for, after the player
            -- asked to check its new numbers: it is never pointed at another listing,
            -- so it cannot be armed until a Rescan finds it (AHCancelAcceptNumbers).
            moved = entry.moved and true or nil,
        }
        queue[index] = model
    end
    lane.ranked = rows
    applyLicence()
end

-- Emit one `task_blocked`. NO `family` is passed: the family key is the
-- receipt writer's opt-in dedupe for family-WIDE facts (an absent adapter, a
-- disabled one, an unsupported schema), and passing it for a per-task refusal would
-- let one task's `throttled` suppress the next task's.
local function blockReceipt(self, taskUid, reason)
    local stateOk, plan = guarded(self.WorkflowPlanState, self)
    if not stateOk or type(plan) ~= "table" then return false end
    -- The revision is taken from the plan's OWN record rather than remembered: the
    -- wire pairs uid and revision in both directions and a row carrying a revision
    -- the plan does not have is a row the server refuses.
    local revision = nil
    local ok, tasks = guarded(self.WorkflowTasks, self)
    if ok and type(tasks) == "table" then
        for _, task in ipairs(tasks) do
            if task.taskUid == taskUid then revision = task.revision break end
        end
    end
    if revision == nil then return false end
    local wrote = pcall(self.StoreWorkflowReceipt, self, "task_blocked", {
        planSequence = plan.planSequence,
        deviceRef = plan.deviceRef,
        taskUid = taskUid,
        taskRevision = revision,
        reasonCode = reason,
    })
    return wrote and true or false
end

local sweepNext

-- Stop the run, leaving the resolved rows and the reason on the state. Never arms a
-- timer: the player reopening the auction house is the next event, which is
-- invariant 1 restated for the retry path.
local function stopScan(self, reason, blocked)
    if not scan then return end
    scan.running = false
    scan.reason = reason
    scan.searchAt = nil
    if blocked then blockReceipt(self, scan.taskUid, blocked) end
    -- THE VERDICTS ARE SHOWN AGAINST THE LIST AS IT STANDS WHEN THE SWEEP ENDS, read
    -- again with no query. A sweep of a larger seller's listings runs longer than the
    -- confirmation's freshness belt, so the first Cancel press after it stood stale
    -- over the read the sweep started from; and a listing that sold or was cancelled
    -- while the sweep ran leaves the queue here rather than at the press.
    if reason ~= "house_closed" and reason ~= "stopped" and self:AHVisitOpen() ~= false
        and readOwnedNow(self) then
        pcall(reconcileQueue, self)
    end
    rebuildQueue()
end

-- One resolved item: the search's answer turned into a verdict and a risk. `known` is
-- the lowest listing whose owner the client named (lowestOf).
--
-- A PROPOSAL ONLY A COLD ROW MAKES IS NOT MADE. A row whose owner cell the client has
-- not cached could not be own-excluded, so it may be this account's own listing (an
-- alt whose name is not cached yet) — spec 03's `owner_unknown`, which the post lane
-- refuses to undercut. A cancel proposed against it forfeits a deposit to undercut
-- ourselves, so where the listings with a named owner would not propose, the listing
-- "could not be checked".
--
-- `batch` is a listing resolved inside a run of this visit's readings (sweepNext): the
-- queue is built once after the run, not once per listing, and the legacy re-match
-- below waits for the run's end too, which no press can land inside.
local function resolveItem(self, work, lowest, lowestAt, unavailable, known, batch)
    local verdict
    if unavailable then
        verdict = "unavailable"
    else
        verdict = self:AHCancelVerdict(work.row, scan.rule, work.item, lowest)
        if verdict == "propose" and known ~= lowest
            and self:AHCancelVerdict(work.row, scan.rule, work.item, known) ~= "propose" then
            verdict = "unavailable"
        end
    end
    scan.resolved[#scan.resolved + 1] = {
        taskUid = scan.taskUid,
        itemId = work.row.itemId,
        index = work.row.index,
        count = work.row.count,
        ownUnitCopper = work.row.unitCopper,
        timeLeftBand = work.row.timeLeftBand,
        lowestCopper = lowest,
        lowestAt = lowestAt,
        verdict = verdict,
        ruleKind = type(scan.rule) == "table" and scan.rule.kind or nil,
        riskCopper = riskOf(work.row, lowest),
        order = #scan.resolved + 1,
        fingerprint = fingerprintOf(work.row),
        auctionId = work.row.auctionId,
        -- WHERE THE LISTING STANDS NOW on the legacy owner list, the one address
        -- `CancelAuction` takes. `index` stays the row's key in the queue (a selection,
        -- a skip and a press name it); this moves when the list moves under it
        -- (reconcileQueue). Unused on the modern house, where the auction id addresses.
        ownerIndex = work.row.index,
        -- What the verdict was reached from, kept so "Check the new numbers" can reach
        -- it again over the listing's new cells (AHCancelAcceptNumbers): the task's own
        -- item entry, the lowest with a named owner, and whether any market was read.
        item = work.item,
        knownCopper = known,
        unchecked = unavailable and true or nil,
        -- The VARIANT of the listing, carried rather than re-parsed: the worklist read
        -- it off the listing's own link (the key's where the link names none), and
        -- the repost lineage has to hand the freed units to a post task for the same
        -- version of the same item.
        variant = work.suffixId,
    }
    if verdict == "propose" then scan.proposed = scan.proposed + 1 end
    if verdict == "unavailable" then scan.unavailable = scan.unavailable + 1 end
    -- A legacy row built from a read older than the one the lane now holds is found
    -- again in the newer read before anyone can press on it.
    if work.row.auctionId == nil and type(ownedSnapshot) == "table"
        and ownedSnapshot.serial ~= scan.snapshotSerial then
        if batch then
            scan.rematch = true
        else
            pcall(reconcileQueue, self)
        end
    end
    if not batch then rebuildQueue() end
end

-- The end of a run of listings resolved from this visit's readings: the legacy
-- re-match they deferred, then the queue, built once (`build` false where the sweep's
-- own ending builds it next).
local function settleBatch(self, build)
    if scan.rematch then
        scan.rematch = nil
        pcall(reconcileQueue, self)
    end
    if build then rebuildQueue() end
end

-- This visit's market reading for one work item, or nil where none is fresh enough to
-- stand in for a search (BBB.AH_CANCEL_READING_REUSE). Keyed by the item and the
-- variant the search is asked with, so a reading is only ever reused for the listings
-- the same search would have answered for.
local function readingKey(work)
    return tostring(work.row.itemId) .. ":" .. tostring(work.suffixId or 0)
end

local function freshReading(work)
    local reading = lane.readings[readingKey(work)]
    if type(reading) ~= "table" or reading.visit ~= lane.visit then return nil end
    local now = frameClock()
    if now == nil or reading.at == nil then return nil end
    local age = now - reading.at
    -- Zero switches the reuse off: every listing is searched.
    local bound = math.max(0, tonumber(BBB.AH_CANCEL_READING_REUSE) or 300)
    if bound <= 0 or age < 0 or age > bound then return nil end
    return reading
end

local function keepReading(work, lowest, known, at)
    if at == nil then return end
    lane.readings[readingKey(work)] = { lowest = lowest, known = known, at = at,
        visit = lane.visit }
end

-- One listing's per-unit price, or nil for one that states no usable figure.
local function unitOf(row)
    if type(row) ~= "table" then return nil end
    local count = countOf(row.count) or 0
    local buyout = countOf(row.buyoutCopper)
    if count <= 0 or buyout == nil then return nil end
    return math.floor(buyout / count)
end

-- The per-unit minimum of the competing listings the search returned, and the lowest
-- of those whose owner the client named. `rows` is already own-excluded,
-- bid-only-excluded and ranked by unit price, so the head IS the minimum and the first
-- row with its owner read is the named minimum; nothing here re-ranks them. A row with
-- `hasAllInfo` false (the legacy read's cold row) is the one the exclusion could not
-- judge (resolveItem).
local function lowestOf(result)
    if type(result) ~= "table" or type(result.rows) ~= "table" then return nil, nil end
    local lowest = unitOf(result.rows[1])
    if lowest == nil then return nil, nil end
    for _, row in ipairs(result.rows) do
        if type(row) == "table" and row.hasAllInfo ~= false then
            local unit = unitOf(row)
            if unit ~= nil then return lowest, unit end
        end
    end
    return lowest, nil
end

-- How often a sweep waiting on the client's query gate reads it again: the
-- coordinator's own legacy interval, which no query of ours may beat anyway, or its
-- gate re-read interval where a caller has pinned that floor off.
local function gateRecheckSeconds()
    local seconds = tonumber(BBB.AHC_LEGACY_MIN_INTERVAL)
    if seconds == nil or seconds ~= seconds or seconds <= 0 then
        seconds = tonumber(BBB.AHC_THROTTLE_RECHECK)
    end
    if seconds == nil or seconds ~= seconds or seconds <= 0 then seconds = 1 end
    return seconds
end

-- THE CLIENT'S OWN GATE, SHUT BEHIND THE SWEEP'S OWN SEARCH, IS A WAIT. The legacy
-- `CanSendAuctionQuery()` stays shut for a short delay after every query ("usually
-- less than a second", matrix row "Throttle, normal"), and a targeted search usually
-- answers inside it — so the next search, asked for the moment the last one
-- answered, met the gate that search had shut. It was refused, its listing read
-- "could not be checked", and the refusal chained straight into the next listing,
-- refused the same way on the same turn: one listing checked and every other one not.
-- The same listing is asked again at the coordinator's own interval instead. The wait
-- is bounded by the per-item deadline (`AHC_RESPONSE_TIMEOUT`): a gate still shut past
-- it is somebody else's traffic, so the sweep stops `throttled` with the listing
-- unresolved and the cursor on it, and the next scan resumes there. A listing the
-- sweep never searched is never read as "could not be checked".
local function awaitGate(self, run)
    if run.gateIndex ~= run.index then run.gateIndex, run.gateWaits = run.index, 0 end
    local interval = gateRecheckSeconds()
    local deadline = math.max(0, tonumber(BBB.AHC_RESPONSE_TIMEOUT) or 8)
    local timer = _G.C_Timer
    if run.gateWaits * interval >= deadline
        or type(timer) ~= "table" or not callable(timer.After) then
        return stopScan(self, "throttled", "throttled")
    end
    run.gateWaits = run.gateWaits + 1
    local token = {}
    run.gateWait = token
    local armed = pcall(timer.After, interval, function()
        if scan ~= run or not run.running or run.gateWait ~= token then return end
        run.gateWait = nil
        -- A search somebody else started while the sweep waited holds the slot now.
        -- The sweep yields to it, exactly as it yields to a search that pre-empts one
        -- of its own: sending its own would cancel theirs.
        local stateOk, state = guarded(self.AHSearchState, self)
        if stateOk and type(state) == "table" and state.active == true then
            return stopScan(self, "task_changed")
        end
        sweepNext(self, true)
    end)
    if not armed then
        run.gateWait = nil
        return stopScan(self, "throttled", "throttled")
    end
end

-- `chained` is true when this step follows one of the run's own resolved items, and
-- false for the first search of a run: a gate already shut when the player starts the
-- scan is the contention spec 03 §9.2 step 3a reads as `unavailable`, while a gate
-- shut between two of the sweep's own searches is that sweep's own round trip.
sweepNext = function(self, chained)
    if not scan or not scan.running then return end
    -- An item this visit already read, recently enough, is resolved from that reading
    -- with no search: a second listing of the same item, or a Rescan pressed between
    -- cancels. Neither the budget nor the gate is spent on it. A RUN of such listings is
    -- resolved in one pass and the queue built once after it: a Rescan over this
    -- visit's readings rebuilt and re-sorted the whole queue once per listing, all in
    -- one frame (94 ms of CPU for 500 listings under LuaJIT, round-2 review).
    local work, reused = nil, false
    while true do
        work = scan.work[scan.index]
        -- A listing that left the player's list while the sweep ran (reconcileQueue)
        -- is not searched: there is nothing left to cancel, and a search would spend
        -- one of the visit's for it.
        while work ~= nil and not reconcileQueue(self, work.row) do
            scan.total = math.max(0, scan.total - 1)
            scan.index = scan.index + 1
            work = scan.work[scan.index]
        end
        local reading = work ~= nil and freshReading(work) or nil
        if reading == nil then break end
        resolveItem(self, work, reading.lowest, reading.at, false, reading.known, true)
        reused = true
        scan.index = scan.index + 1
    end
    if reused then
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
        settleBatch(self, work ~= nil)
    end
    if work == nil then
        -- Swept through. The cursor records the ceiling so a later visit knows the
        -- worklist is finished rather than restarting at its head.
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, #scan.work + 1)
        return stopScan(self, "complete")
    end
    if scan.searched >= scan.ceiling then
        return stopScan(self, "budget_spent", "throttled")
    end
    -- The shared rule, consulted before EVERY targeted search rather than once per
    -- run: a sweep can start while the budget has room and reach its end after
    -- another lane has spent it.
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed then return stopScan(self, why or "throttled", "throttled") end
    -- EACH LISTING'S ITEM WALKS ITS OWN PAGE ALLOWANCE. The search keeps a per-visit
    -- page ledger (AHC_MAX_TOTAL_PAGES) under the identity it is asked with, and the
    -- sweep asked every item under the one cancel task's uid: from the twentieth page
    -- of the visit on, each search read nothing, answered an empty market, and the
    -- undercut rule read "no competitor" as "lowest" — on listings nobody searched.
    -- An item whose own allowance is spent (rescanned over and over in one visit) is
    -- not searched at all: it could not be checked, which is what it reads.
    local pageIdentity = tostring(scan.taskUid) .. "|" .. tostring(work.row.itemId)
        .. ":" .. tostring(work.suffixId or 0)
    local stateOk, searchState = guarded(self.AHSearchState, self)
    if stateOk and type(searchState) == "table" and type(searchState.pagesByTask) == "table"
        and (tonumber(searchState.pagesByTask[pageIdentity]) or 0)
            >= (tonumber(searchState.maxTotalPages) or math.huge) then
        resolveItem(self, work, nil, nil, true)
        scan.index = scan.index + 1
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
        return sweepNext(self, chained)
    end
    scan.searched = scan.searched + 1
    -- When this search went out, and which one it is, so the section can tell a
    -- search the game is holding from the sweep at work (BBB.AH_CANCEL_SEARCH_STALL).
    scan.searchAt = frameClock()
    lane.searches = (lane.searches or 0) + 1
    scan.searchSerial = lane.searches
    -- ONE RESOLUTION PER ITEM, and the flag is what enforces it. `BBB:AHSearch`
    -- calls `onDone` SYNCHRONOUSLY on a refusal and then also answers false, so the
    -- refusal path would otherwise be taken twice — once inside the callback, once
    -- by the caller reading the return — and the row would be counted, queued and
    -- cursor-advanced twice for one search.
    local handled = false
    local started = self:AHSearch({
        itemId = work.row.itemId,
        -- The listing's variant goes with its id, so the search's one identity rule
        -- runs for a cancel too: a base-name read of a suffixed listing compares it
        -- with every version of the item, or on the legacy house with none at all.
        suffixId = work.suffixId,
        qty = work.row.count,
        -- P0b, the band for a run the player started, and not P0: a "Buy next" or a
        -- post confirmation preempts the sweep rather than queueing behind it. Not P1
        -- either: the coordinator's refresh floor (`AHC_REFRESH_MIN`) bounds refreshes
        -- nobody pressed, and a sweep asks for its next search the moment the last one
        -- answers — inside that floor, so every listing after the first was refused and
        -- read "could not be checked". AHPost's build walks at P0b for the same reason.
        band = "P0b",
        family = "cancel",
        taskUid = scan.taskUid,
        pageIdentity = pageIdentity,
        runToken = scan.runToken,
        onDone = function(ok, result, reason)
            if handled then return end
            handled = true
            if not scan or not scan.running then return end
            scan.searchAt = nil
            -- A search that lost its slot (a purchase, a post, the player's own focus)
            -- read nothing, so its listing is neither checked nor "could not be
            -- checked": the sweep YIELDS, with the item unresolved and the cursor on
            -- it, and the next scan resumes there. Searching on from inside this
            -- callback would take the slot straight back from the search that took it.
            if not ok and callable(self.AHSearchPreempted)
                and self:AHSearchPreempted(reason) then
                return stopScan(self, reason)
            end
            -- The same for a search the end of the visit cut short: the coordinator's
            -- own `ah_closed`, or a visit this lane reads as over. Where the scanner's
            -- predicate answers for the visit the lane takes no close event of its
            -- own, so without this the sweep went on against a shut house and read
            -- every remaining listing "could not be checked", moving the cursor past
            -- all of them. The word is the coordinator's rather than only the lane's
            -- predicate, because Blizzard's frame can still be shown while the close
            -- event is being dispatched.
            if not ok and (reason == "ah_closed" or self:AHVisitOpen() == false) then
                return stopScan(self, "house_closed")
            end
            -- The client's own query gate, shut behind the sweep's previous search
            -- (awaitGate). The refused search spent nothing, so it is not billed.
            if not ok and chained and reason == "throttled" then
                local gateOk, gateShut = guarded(self.AHGateWaiting, self)
                if gateOk and gateShut == true then
                    scan.searched = scan.searched - 1
                    return awaitGate(self, scan)
                end
            end
            if ok then
                local lowest, known = lowestOf(result)
                local at = frameClock()
                keepReading(work, lowest, known, at)
                resolveItem(self, work, lowest, at, false, known)
            else
                -- A refused query is not an empty market, and `own_auction_only` is
                -- not a refusal at all in this lane's terms: it means every listing
                -- for the item is ours, which is a genuine "nobody else is selling".
                -- A listing the search cannot address (a version of the item it cannot
                -- tell apart) is still decided by every rule that does not read the
                -- market: only the undercut rule's verdict needs the lowest.
                local undercut = type(scan.rule) == "table" and scan.rule.kind == "undercut"
                if reason == "own_auction_only" then
                    -- Nobody else is selling: a reading like any other.
                    local at = frameClock()
                    keepReading(work, nil, nil, at)
                    resolveItem(self, work, nil, at, false)
                elseif reason == "item_key_ambiguous" and not undercut then
                    resolveItem(self, work, nil, frameClock(), false)
                else
                    resolveItem(self, work, nil, nil, true)
                end
            end
            scan.index = scan.index + 1
            pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
            sweepNext(self, true)
        end,
    })
    if not started and not handled then
        handled = true
        scan.searchAt = nil
        resolveItem(self, work, nil, nil, true)
        scan.index = scan.index + 1
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
        sweepNext(self, true)
    end
end

-- ── The local cancel source (owner 2026-09-25) ──────────────────────────────
--
-- "Work on there own and on the website": a player with no cancel task — task sync
-- off, or a plan that never built one — still has listings to check. So the lane
-- carries ONE local task of its own, `local:cancel`, which is not a plan task: no
-- plan accessor resolves it, it writes no workflow receipt (`receipt` finds no plan
-- stamps for it) and it moves no workflow scan cursor. Its operation is the player's
-- own posting rules (AHPost.lua `AuctioningDefaults`): every item they have listed
-- right now, under the `undercut` rule, with their own undercut as the threshold — a
-- competitor within one undercut step of the player is where a repost would put
-- them anyway, so it proposes nothing. It reaches the sweep and the confirmation
-- through `BBB:LocalActionTask`, the plan choke's gates that are not about a plan,
-- and from there runs the very same sweep, revalidation and one-press cancel as a
-- plan task. A plan's own cancel tasks, when task sync delivers any, come first.
BBB.AH_CANCEL_LOCAL_UID = "local:cancel"

local function isLocalCancel(taskUid)
    return taskUid == BBB.AH_CANCEL_LOCAL_UID
end

--- Whether a task uid names the lane's own local cancel task.
function BBB:AHCancelIsLocal(taskUid)
    return isLocalCancel(taskUid)
end

-- The threshold the local operation proposes past: the player's own undercut, on the
-- grain this house posts (a whole silver where it takes no copper), or none.
local function localThreshold(self)
    if not callable(self.AuctioningDefaults) then return 0 end
    local ok, defaults = pcall(self.AuctioningDefaults, self)
    if not ok or type(defaults) ~= "table" then return 0 end
    local grain = 1
    if callable(self.AHPostPriceGrain) then
        local gOk, value = pcall(self.AHPostPriceGrain, self)
        if gOk and type(value) == "number" then grain = value end
    end
    local copper = grain > 1 and defaults.undercutSilver or defaults.undercut
    return countOf(copper) or 0
end

-- The local task's wire-shaped `cancel_scan` block over the owned read as it stands:
-- every item the player has listed (a sold row is money in the mail, not a listing),
-- at most the wire's two hundred. Nil and the word where there is nothing to scan.
--
-- NO CLOCK, NO BLOCK. The threshold's legend entry (`source = 0`, the first `srcs`
-- row) is stamped with when the rules were read, and `LocalActionTask` has no
-- freshness gate of its own to catch a made-up stamp: an invented epoch would reach
-- the sweep as a threshold dated 1970. So a client that cannot say the time — the
-- read absent, raising, or answering something that is not a positive whole instant
-- — gets the arm registry's own `no_clock` refusal, and the read is guarded so a
-- raise stays a refusal instead of escaping into the start or the confirm.
local function localCancelBlock(self)
    if ownedSnapshot == nil then return nil, "owned_stale" end
    local items, seen = {}, {}
    for _, row in ipairs(ownedSnapshot.rows or {}) do
        local id = countOf(row.itemId)
        if id and row.saleStatus ~= 1 and not seen[id] then
            seen[id] = true
            items[#items + 1] = { k = "i:" .. id }
            if #items >= 200 then break end
        end
    end
    if #items == 0 then return nil, "no_items" end
    local clockOk, clock = guarded(self.ServerNow, self)
    local now = clockOk and tonumber(clock) or nil
    if now == nil or now ~= now or now < 1 or now >= 2 ^ 53 then return nil, "no_clock" end
    return {
        operationName = "yourRules",
        rule = { kind = "undercut", undercutCopper = { copper = localThreshold(self), source = 0 } },
        items = items,
        srcs = { { name = "yourRules", asOf = math.floor(now) } },
    }
end

-- The action block a task uid resolves to: the plan choke for a plan task, the
-- local choke over the owned read for the lane's own.
local function actionFor(self, taskUid)
    if isLocalCancel(taskUid) then
        local block, why = localCancelBlock(self)
        if not block then return nil, why end
        return self:LocalActionTask("cancel", block)
    end
    return self:WorkflowActionTask(taskUid)
end

-- Start a cancel sweep for one `cancel_scan` task.
--
-- Every refusal is a word rather than a silence, and the first three are the
-- program's own: the lane's kill switch, then the eligibility choke (which is where
-- `wrong_character`, `wrong_realm`, `house_closed` and `adapter_unsupported` come
-- from — this file re-derives none of them), then the shared targeted-search rule.
--
-- Asked of one `taskUid`; answers whether a sweep started, and the refusal word
-- where none did.
--
-- THE SWEEP NEEDS A READ OF THIS VISIT, NOT A TWO-SECOND-OLD ONE. The start used to
-- apply the confirmation's identity ceiling (`AH_OWNED_REVALIDATE_MAX_AGE`) to the
-- worklist: a read older than two seconds was refused `owned_stale`, a fresh read
-- was asked for, and nothing started the sweep when it landed — so a player who read
-- the section before pressing "Scan my auctions", which is every player, pressed a
-- button that did nothing, and the section repainted the same "press Scan my
-- auctions" (owner report 2026-09-29). Searching and ranking need only a list of
-- what is listed on this visit; the cancel itself proves its listing against the
-- client's own row inside the click (`AHCancelConfirm`). With no read of this visit
-- the press is HELD, not refused into silence: the read is asked for, the lane
-- reports `owned_stale` ("reading your auctions — the scan starts when the list
-- arrives") and the completion event starts the sweep.
function BBB:AHCancelScanStart(taskUid)
    return startScan(self, taskUid, false)
end

-- Hold a press until this visit's owned read lands (see AHCancelScanStart).
local function awaitOwnedList(self, taskUid)
    lane.pendingStart = taskUid
    lane.startRefusal = nil
    self:AHOwnedRead({ force = true })
    return false, "owned_stale"
end

-- A press that started nothing, remembered so the section can say why.
local function refuseStart(reason)
    lane.pendingStart = nil
    lane.startRefusal = reason
    return false, reason
end

startScan = function(self, taskUid, chained)
    if BBB.AH_CANCEL_ENABLED ~= true then return refuseStart("adapter_disabled") end
    -- The local task is built OFF the owned read, and every task's worklist is, so
    -- both wait for a read of the listings in front of the player.
    local snapshot = self:AHOwnedSnapshot()
    if snapshot == nil or snapshot.visit ~= lane.visit then
        return awaitOwnedList(self, taskUid)
    end
    -- The choke's FOURTH answer is kept: at a neutral house gate 4 answers the wire
    -- word `wrong_realm` with the cause `neutral_house` beside it, and a press refused
    -- there is the player standing in a goblin house, not on another realm. The
    -- section says so (WorkflowNeutralHouseText) instead of "press again".
    local action, reason, _, cause = actionFor(self, taskUid)
    if not action then
        if cause == "neutral_house" then return refuseStart("neutral_house") end
        return refuseStart(reason or "validation_failed")
    end
    if type(action.rule) ~= "table" then return refuseStart("validation_failed") end

    local work = buildWorklist(action, snapshot.rows)
    if #work == 0 then return refuseStart("no_items") end

    -- The resume point, CONSUMED. Two hundred items against a sixty-search visit
    -- cannot finish in one visit, and without a resume point items past the budget
    -- are unreachable forever.
    local cursorOk, cursor = guarded(self.WorkflowScanCursor, self, taskUid)
    local start = (cursorOk and countOf(cursor)) or 1
    if start < 1 or start > #work then start = 1 end

    -- The shared search rule refuses a press only where the sweep's first step needs a
    -- search: an item this visit already read is resolved from that reading, so a
    -- Rescan over a spent budget still re-reads the player's listings.
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed and freshReading(work[start]) == nil then
        blockReceipt(self, taskUid, "throttled")
        return refuseStart(why or "throttled")
    end

    local _, _, remaining = self:WorkflowSearchBudget()
    local ceiling = math.max(0, tonumber(BBB.AH_CANCEL_SCAN_MAX_SEARCHES) or 60)
    if type(remaining) == "number" and remaining < ceiling then ceiling = remaining end

    scan = {
        taskUid = taskUid,
        rule = action.rule,
        operationName = action.operationName,
        work = work,
        index = start,
        total = #work,
        searched = 0,
        proposed = 0,
        unavailable = 0,
        ceiling = ceiling,
        resolved = {},
        -- The read the worklist was built from (resolveItem finds a legacy row again
        -- in any later one).
        snapshotSerial = snapshot.serial,
        running = true,
        runToken = "cancel:" .. tostring(taskUid),
        reason = nil,
    }
    queue = {}
    -- A new sweep is a new queue: the licence starts again from its first ranks until
    -- the surface says where its press stands on it.
    lane.ranked, lane.focus, lane.focusNext = {}, nil, nil
    lane.pendingStart, lane.startRefusal = nil, nil
    sweepNext(self, chained == true)
    return true, nil
end

--- Stop a sweep the player left, or a press still waiting for its read. Idempotent.
function BBB:AHCancelScanStop(reason)
    local held = lane.pendingStart ~= nil
    lane.pendingStart = nil
    if not scan then return held end
    stopScan(self, reason or "stopped")
    return true
end

--- A read-only view of the lane, for the surface, `/bbb probe` and the harness.
function BBB:AHCancelScanState()
    local rows = scan and #scan.resolved or 0
    -- How long the sweep's current search has gone unanswered, while one is out.
    local waited = nil
    if scan and scan.running and scan.searchAt ~= nil then
        local now = frameClock()
        if now ~= nil and now >= scan.searchAt then waited = now - scan.searchAt end
    end
    return {
        enabled = BBB.AH_CANCEL_ENABLED == true,
        running = scan ~= nil and scan.running == true,
        taskUid = scan and scan.taskUid or nil,
        operationName = scan and scan.operationName or nil,
        total = scan and scan.total or 0,
        scanned = scan and #scan.resolved or 0,
        searched = scan and scan.searched or 0,
        proposed = scan and scan.proposed or 0,
        unavailable = scan and scan.unavailable or 0,
        ceiling = scan and scan.ceiling or 0,
        -- A press waiting on this visit's read says so first, then a press that
        -- started nothing over a section with no checked row, then the last sweep's
        -- own ending. A Rescan the shared search rule refused over a finished sweep's
        -- rows is not the section's state: those rows are still the reading of this
        -- visit, and naming the refusal as the reason hid every one of them
        -- (`startRefusal` below still says why the press did nothing).
        reason = (lane.pendingStart ~= nil and "owned_stale")
            or (rows == 0 and lane.startRefusal)
            or (scan and scan.reason) or lane.startRefusal or nil,
        pending = lane.pendingStart ~= nil,
        startRefused = lane.pendingStart == nil and lane.startRefusal ~= nil,
        startRefusal = lane.pendingStart == nil and lane.startRefusal or nil,
        cancelled = lane.cancelled,
        queueBuilds = lane.queueBuilds,
        searchWait = waited,
        searchSerial = scan and scan.searchSerial or nil,
        ownedAt = ownedSnapshot and ownedSnapshot.at or nil,
        ownedRows = ownedSnapshot and #ownedSnapshot.rows or 0,
        ownedTruncated = ownedSnapshot and ownedSnapshot.truncated or false,
        ownedRefusals = ownedRefusals,
        ownedSkips = ownedSkips,
        visitSource = visitSource,
    }
end

--- Tell the lane which listing the surface's cancel press stands on (`index`, the
--- queue row's owned-list index) and which it would hand on to (`nextIndex`), either
--- nil for none. Those two carry the market lowest (applyLicence), still at most
--- `AH_LOWEST_VISIBLE_ROWS` rows; with no focus the queue's first ranks do. The same
--- pair told again changes nothing. Answers whether the queue's figures moved, so the
--- surface reads the queue again only then.
function BBB:AHCancelFocus(index, nextIndex)
    lane.focus = tonumber(index)
    lane.focusNext = tonumber(nextIndex)
    return applyLicence()
end

--- The proposal queue, ordered by margin at risk, as fresh per-call row models.
function BBB:AHCancelQueue()
    local out = {}
    for index, row in ipairs(queue) do
        local copy = {}
        for key, value in pairs(row) do copy[key] = value end
        out[index] = copy
    end
    return out
end

-- The player-facing sentence for one of this lane's own refusals, resolved at CALL
-- time. The choke's and the coordinator's words have their own homes
-- (`BBB:ActionReasonText`, `BBB:AHReadyText`) and are not re-spelled here — three
-- homes for one refusal is how a player comes to believe two of them are different
-- states. `reason` is one of this lane's own refusal words.
function BBB:AHCancelRefusalText(reason)
    if reason == "adapter_disabled" then
        return BBB.LocaleLabel("AHCANCEL_DISABLED",
            "cancel scanning is switched off")
    elseif reason == "adapter_unsupported" then
        return BBB.LocaleLabel("AHCANCEL_UNSUPPORTED",
            "this version of WoW cannot cancel auctions from an addon;"
            .. " cancel them in the auction house's own window")
    elseif reason == "owned_stale" then
        return BBB.LocaleLabel("AHCANCEL_OWNED_STALE",
            "reading your auctions; the scan starts when the list arrives")
    elseif reason == "owned_unreadable" then
        return BBB.LocaleLabel("AHCANCEL_OWNED_UNREADABLE",
            "your auction list could not be read; nothing was scanned")
    elseif reason == "no_items" then
        return BBB.LocaleLabel("AHCANCEL_NO_ITEMS",
            "none of your listings is on this task's item list")
    elseif reason == "budget_spent" then
        return BBB.LocaleLabel("AHCANCEL_BUDGET_SPENT",
            "this visit's searches are spent; close and"
            .. " reopen the auction house to scan the rest")
    elseif reason == "visit_query" then
        return BBB.LocaleLabel("AHCANCEL_VISIT_QUERY",
            "still waiting for the auction house to send your listings")
    elseif reason == "rescan_required" then
        return BBB.LocaleLabel("AHCANCEL_RESCAN_REQUIRED",
            "your listings moved when that auction was"
            .. " cancelled; scan again for the rest")
    end
    return nil
end

-- The verdict's own sentence, one home for six words. `verdict` is a member of
-- `BBB.AH_CANCEL_VERDICTS`.
function BBB:AHCancelVerdictText(verdict)
    if verdict == "propose" then
        return BBB.LocaleLabel("AHCANCEL_VERDICT_PROPOSE", "undercut")
    elseif verdict == "top_listed" then
        return BBB.LocaleLabel("AHCANCEL_VERDICT_TOP", "top listed")
    elseif verdict == "within_threshold" then
        return BBB.LocaleLabel("AHCANCEL_VERDICT_THRESHOLD",
            "undercut by less than your threshold")
    elseif verdict == "above_min" then
        return BBB.LocaleLabel("AHCANCEL_VERDICT_ABOVE_MIN", "at or above your min price")
    elseif verdict == "not_expiring" then
        return BBB.LocaleLabel("AHCANCEL_VERDICT_NOT_EXPIRING", "not expiring yet")
    elseif verdict == "unavailable" then
        return BBB.LocaleLabel("AHCANCEL_VERDICT_UNAVAILABLE",
            "this listing could not be checked")
    end
    return nil
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

local OWNED_EVENTS = {
    legacy = "AUCTION_OWNED_LIST_UPDATE",
    modern = "OWNED_AUCTIONS_UPDATED",
}

local FRAME_EVENTS = {
    AUCTION_OWNED_LIST_UPDATE = "OnAHCancelOwnedUpdate",
    OWNED_AUCTIONS_UPDATED = "OnAHCancelOwnedUpdate",
    AUCTION_HOUSE_CLOSED = "OnAHCancelVisitClosed",
    -- The write half's two, on the SAME private frame. `AUCTION_ITEM_LIST_UPDATE` is
    -- the browse list moving under an owner index; `AUCTION_CANCELED` (one L, the
    -- client's own spelling) is the modern house saying it cancelled an auction, and
    -- it is the only signal on either generation that attributes the outcome to a
    -- call rather than to a diff.
    AUCTION_ITEM_LIST_UPDATE = "OnAHCancelListUpdate",
    AUCTION_CANCELED = "OnAHCancelAuctionCanceled",
}

-- What the write half registers, and WHEN, because the two are different answers.
--
-- `AUCTION_CANCELED` stands for the session: nothing else in this addon takes it, it
-- fires only when an auction actually ended, and a lane that armed it per attempt
-- would miss the client's own announcement on the modern house, which arrives inside
-- the very call that asked for it.
--
-- `AUCTION_ITEM_LIST_UPDATE` is armed ONLY WHILE AN ARM IS OUTSTANDING — the same
-- rule `AHCoordinator.lua` applies to its own response events, and for the same
-- reason: `Scanner.lua` moved that event onto a private frame precisely so that
-- another registration is DETECTABLE (the crawl ends "listing-contended" rather than
-- blaming the server), and a lane idling on it would sit inside that measurement for
-- the whole session rather than for the length of one armed cancel. The window it
-- guards is exactly arm → commit, which is where the browse list moving under an
-- owner index can actually reach us: `arm` may be issued a frame or thirty before
-- the player's click.
--
-- Each registration is pcall'd on its own: a bare `RegisterEvent` RAISES on an event
-- this client does not publish, and a single protected block around a pair would lose
-- the second whenever the first was unknown.
local WRITE_EVENTS = { "AUCTION_CANCELED" }
local ARM_EVENTS = { "AUCTION_ITEM_LIST_UPDATE" }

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
    eventFrame = frame
    return frame
end

-- The completion event for the generation this realm actually runs, and ONLY that
-- one. Registered on our own frame, so the collector's AceEvent callback for the
-- same event is untouched; re-armed when the verdict moves, so a realm that flipped
-- generation mid-session is not left listening for an event that will never fire.
armOwnedEvents = function(self)
    local frame = buildEventFrame(self)
    if not frame then return end
    local generation = generationOf(self)
    local wanted = OWNED_EVENTS[generation]
    if ownedEventsArmed == wanted then return end
    if ownedEventsArmed and callable(frame.UnregisterEvent) then
        pcall(frame.UnregisterEvent, frame, ownedEventsArmed)
    end
    ownedEventsArmed = nil
    if not wanted then return end
    -- pcall'd because a bare registration for an event the client does not publish
    -- RAISES, and this runs inside Core's own step().
    if pcall(frame.RegisterEvent, frame, wanted) then ownedEventsArmed = wanted end
end

--- The visit's start, from the `Collectors` fan-out at priority 35.
function BBB:OnAHCancelShow()
    visitOpen = true
    ownedSkips = 0
    -- A new visit: the listings in front of the player are this visit's to read, and
    -- a press left waiting at the last one is not a press made at this one.
    lane.visit = lane.visit + 1
    lane.pendingStart, lane.startRefusal = nil, nil
    -- A market read on the last visit is not a reading of this one, and the cancels
    -- the head counts are this visit's.
    lane.readings, lane.cancelled = {}, 0
    -- A read the last visit left unanswered is not in flight at this one. Where the
    -- lane reads the visit through the scanner's predicate it never hears the close
    -- that would clear the flag (OnAHCancelVisitClosed), so one read cut short by the
    -- player walking away refused every read of every later visit.
    ownedInFlight = false
    -- The collector queries ONCE per visit, ahead of us at priority 10. Its answer
    -- is the answer our own read wants, so the lane waits for it rather than paying
    -- for a second query — and this is the flag `AHOwnedRead` refuses on. Only where
    -- Core WIRED the collector with an API, though: its file loads on every flavor,
    -- but `InitOwnedAuctions` runs only under the characters lane's grant and never
    -- on plain Classic Era, and it is what sets `_ownedApi` (Collectors.lua reads the
    -- same field). Waiting on a query nobody sent refused every read of the visit.
    visitQueryOutstanding = callable(self.OnOwnedAuctionsShow)
        and (self._ownedApi == "legacy" or self._ownedApi == "modern")
    lane.queryAt = frameClock()
    -- The generation can only settle once a client has published its auction API, so
    -- the registration is re-asserted at the visit rather than only at login.
    armOwnedEvents(self)
    if not visitQueryOutstanding then self:AHOwnedRead({ force = true }) end
end

--- The visit's end, from whichever of the three routes this client has.
function BBB:OnAHCancelVisitClosed()
    visitOpen = false
    visitQueryOutstanding = false
    ownedInFlight = false
    lane.pendingStart = nil
    if scan and scan.running then stopScan(self, "house_closed") end
end

--- Wire the lane. Idempotent: an AceAddon disable/enable cycle re-asserts the
--- fan-out registration (which is what `AddEventListener` is for) and reuses the
--- frame rather than opening a second one.
function BBB:InitAHCancel()
    buildEventFrame(self)
    -- The write half's own registrations, on the frame we just built. Idempotent and
    -- generation-independent: neither event belongs to another module on any flavor,
    -- and a client that publishes only one of them still gets that one.
    armCancelWriteEvents(self)
    -- THE GENERATION IS NOT ASKED FOR HERE, and that is a correctness property
    -- rather than a saving. `BBB:AHGeneration()` MEMOIZES the first answer and
    -- re-reads it only at `AUCTION_HOUSE_SHOW`, precisely so a progression realm can
    -- roll over between two visits — so a read at wire time, before the client has
    -- published its auction API or latched a deprecation, would freeze the session's
    -- verdict at whatever a freshly-logged-in client happened to look like. The
    -- completion event is armed instead at the visit and at the first read, both of
    -- which are after the discriminator can answer.

    -- Priority 35: behind scanner 0, owned auctions 10, AuctionTab 20, coordinator
    -- 25 and the modern cue 30 — which is what puts this lane's read AFTER the
    -- collector's own visit query rather than beside it.
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHCancelShow", 35)

    -- WHO ANSWERS "is the auction house open". Three sources and one fallback, and
    -- the choice is recorded so the harness can assert which one a client took
    -- rather than inferring it.
    if callable(self.IsAuctionHouseOpen) then
        -- `Scanner.lua` ships here and owns AUCTION_HOUSE_CLOSED on every Classic
        -- flavor. Taking the event would silently replace the crawl teardown.
        visitSource = "scanner"
        ownsCloseEvent = false
    elseif callable(self.OnOwnedAuctionsClosed) then
        -- `OwnedAuctions.lua` ships and, on the modern branch, holds the close
        -- through the fan-out. We join that fan-out rather than registering the
        -- event, so the collector's own handler stays live.
        visitSource = "fanout"
        ownsCloseEvent = false
        pcall(self.AddEventListener, self, "AUCTION_HOUSE_CLOSED",
            "OnAHCancelVisitClosed", 35)
    else
        -- A build where neither `Scanner.lua` nor `OwnedAuctions.lua` loaded (every
        -- TOC carries the second), and therefore nobody holding the event at all.
        -- Ours, on our own frame, inside a pcall.
        visitSource = "own"
        local frame = eventFrame
        ownsCloseEvent = frame ~= nil and callable(frame.RegisterEvent)
            and pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_CLOSED") or false
    end

    wired = true
    return wired
end

--- Whether `InitAHCancel` has run and what it managed to wire. Published for the
--- harness's per-profile event-ownership assertions.
function BBB:AHCancelWiring()
    local writeEvents = {}
    for _, event in ipairs(WRITE_EVENTS) do
        writeEvents[event] = writeEventsArmed[event] and true or false
    end
    for _, event in ipairs(ARM_EVENTS) do
        writeEvents[event] = writeEventsArmed[event] and true or false
    end
    return {
        wired = wired,
        eventFrame = eventFrame ~= nil,
        ownedEvent = ownedEventsArmed,
        ownsCloseEvent = ownsCloseEvent,
        visitSource = visitSource,
        -- The write half's own state, so the harness can assert which of the two
        -- outcome signals this client actually gave us rather than inferring it
        -- from a silence.
        writeEvents = writeEvents,
        adapter = BBB.ACTION_ADAPTERS ~= nil and BBB.ACTION_ADAPTERS.cancel ~= nil,
    }
end

-- ════════════════════════════════════════════════════════════════════════════
--  THE WRITE HALF (ES-AUC-11)
-- ════════════════════════════════════════════════════════════════════════════
--
-- The half above answers "which of your listings is undercut". This one answers the
-- three questions that cost the player money: may this client cancel at all, is the
-- row on screen still the row the client will act on, and what actually happened
-- afterwards.
--
-- ON LEGACY THE TUPLE IS NOT AN IDENTITY, and the whole revalidation is shaped
-- around that. `CancelAuction(index)` addresses a POSITION in a list the server
-- rebuilds, a bulk poster's rows are identical by construction, and the player can
-- re-sort the owner list by clicking a column header — which is not a completion
-- event any guard watches. So three things hold together: the read pins its own sort
-- (`SCAN_PIN_SORT`, above), `GetAuctionItemLink` joins the tuple, and the U3 guard
-- refuses an index whose read has aged or whose list has moved. After a cancel every
-- later index shifts, so the queue finds each row again by what its listing is
-- (reconcileQueue) rather than trusting where it stood.
--
-- ON MODERN THE ADDON SELECTS NOTHING (AUC-D6). `C_AuctionHouse.CancelAuction`
-- addresses `ownedAuctionID`, a value rather than a row, so nothing here touches
-- Blizzard's own selection. The wiki's documented workaround chains `/click` on
-- `CancelAuctionButton` and then on the client's own confirmation dialog; this addon
-- does neither, and this file names neither for a guard to find. A confirmation the
-- client raises is simply LEFT STANDING for the player: there is no addon-visible
-- signal that one appeared, which is why this lane declares no word for it — a
-- vocabulary it could spell but never reach would teach the next reader that it
-- observes something it does not.
--
-- LEGACY `CancelAuction` IS ENTIRELY [H]. Its wiki page 404s, so its arity, its
-- return and its protection class are all unverified. Handled by construction:
-- feature-detected by `type`, called with EXACTLY ONE argument inside a `pcall`, and
-- a raise reported as `adapter_unsupported` with the family latched off FOR THE
-- SESSION ONLY — a client patch fixes it on the next login, and a persisted verdict
-- would outlive the client it was about.
--
-- NO TIMER CANCELS ANYTHING. The only clock in this half is the observation window's
-- deadline, and the one thing it does is decide what to RECORD.

-- ── Tunables ────────────────────────────────────────────────────────────────

-- How long the lane waits for the client to say what its cancel did. On legacy
-- nothing says it at all, so this is the honest window after which the outcome is
-- recorded as `unknown` — never as failed, because a cancel that produced no signal
-- is not a cancel that did not happen.
BBB.AH_CANCEL_OBSERVE_TIMEOUT = BBB.AH_CANCEL_OBSERVE_TIMEOUT or 10

-- ── The closed vocabulary ───────────────────────────────────────────────────

-- Every word this adapter refuses with. All but the last are members of the wire's
-- own `task_blocked` set: a token the receipt lane cannot store is a refusal the
-- site never sees, and one a surface cannot map renders as nothing at all — which
-- tells the player the click did not happen without telling them why.
--
-- `receipt_queue_full` is the ONE exception and is lane-local BY CONSTRUCTION: it
-- names the state in which a receipt cannot be written, so a wire word for it could
-- never travel. It is a pre-attempt stop that writes nothing, exactly as the buy
-- lane's own capacity gate is.
BBB.AH_CANCEL_BLOCK_REASONS = {
    "adapter_disabled", "adapter_unsupported", "wrong_generation", "wrong_character",
    "in_combat", "client_refused", "validation_failed", "revalidation_diff",
    "index_mismatch", "item_absent", "action_blocked", "action_forbidden",
    "receipt_queue_full",
}

local BLOCK_SET = {}
for _, reason in ipairs(BBB.AH_CANCEL_BLOCK_REASONS) do BLOCK_SET[reason] = true end

-- The one word in that set that never reaches a receipt. Named rather than
-- remembered, so the case that walks the set has something to walk.
BBB.AH_CANCEL_UNRECORDED_REASON = "receipt_queue_full"

-- What the observation window can conclude. `unknown` is FIRST-CLASS rather than a
-- failure: on legacy it is the EXPECTED outcome, because that generation publishes
-- no per-cancel signal at all.
BBB.AH_CANCEL_OUTCOMES = { "confirmed", "failed", "unknown" }

-- The sentences, one per refusal, each a one-line FUNCTION because
-- `Locales\enUS.lua` loads after this file: a label resolved at load is nil for the
-- whole session.
local BLOCK_TEXT = {
    adapter_disabled = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_ADAPTER_DISABLED",
            "cancelling is switched off")
    end,
    adapter_unsupported = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_ADAPTER_UNSUPPORTED",
            "the game does not let an addon cancel auctions;"
            .. " cancel it in the auction house's own window")
    end,
    wrong_generation = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_WRONG_GENERATION",
            "this realm's auction house is not the one this cancel was prepared for")
    end,
    wrong_character = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_WRONG_CHARACTER",
            "this cancel was selected for another character")
    end,
    in_combat = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_IN_COMBAT", "not while you are in combat")
    end,
    client_refused = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_CLIENT_REFUSED",
            "the game refused this cancel")
    end,
    validation_failed = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_VALIDATION_FAILED",
            "this task is not cancellable")
    end,
    revalidation_diff = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_REVALIDATION_DIFF",
            "this listing changed since it was scanned; nothing was cancelled")
    end,
    index_mismatch = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_INDEX_MISMATCH",
            "your auction list moved; scan again before cancelling")
    end,
    item_absent = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_ITEM_ABSENT",
            "that auction is no longer on your list")
    end,
    action_blocked = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_ACTION_BLOCKED",
            "the game blocked this action; it may not be allowed here")
    end,
    action_forbidden = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_ACTION_FORBIDDEN",
            "the game refused this action for this addon")
    end,
    receipt_queue_full = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_RECEIPT_QUEUE_FULL",
            "your cancel log is full; /reload before cancelling more")
    end,
}

-- The player-facing sentence for one of the write half's refusals, or nil for a
-- token outside the closed set. Nil rather than the token itself: a surface that
-- rendered `index_mismatch` is a surface nobody proof-read, and one that renders
-- nothing is a test failure. Separate from `AHCancelRefusalText` because the two
-- vocabularies answer different questions — that one is why a SCAN is not running,
-- this one is why a CANCEL did not happen. `reason` is one of the write half's
-- own refusal words.
function BBB:AHCancelBlockText(reason)
    local entry = type(reason) == "string" and BLOCK_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

-- A refusal, in the one shape every caller reads: the wire's word, the sentence the
-- row renders, and whatever the row needs to explain itself.
local function refuse(reason, extra)
    local record = { reason = BLOCK_SET[reason] and reason or "validation_failed" }
    record.sentence = BBB:AHCancelBlockText(record.reason)
    -- `sentence` is overridable and `reason` is not: a caller may say the same
    -- refusal more precisely (naming the character, naming the cell that moved), and
    -- none of them may say a word the wire cannot store.
    for key, value in pairs(extra or {}) do
        if key ~= "reason" then record[key] = value end
    end
    return nil, record
end

-- ── The session latch ───────────────────────────────────────────────────────

-- Forward-declared: the adapter's `arm` opens the browse-list watch and the
-- observation window closes it, and the two live in sections either side of the
-- registration that uses them.
local armListWatch, disarmListWatch

-- SESSION only, and never persisted. A client that refused this call once has told
-- us something about the build it is running, not about the account: a stored
-- verdict would outlive the patch that fixed it, and the player would have to
-- reinstall to find out.
local latched = nil
-- Whether the latch was set TOGETHER WITH the registry's degrade of this family, which
-- is what makes the registry's own "try the button" press (`UpgradeActionMechanism`)
-- the signal that lifts it. Nothing shipped calls `AHCancelClearLatch`, so a latch
-- that waited for it outlived the player asking for the button back. A latch the
-- registry never recorded has no such signal and waits for the explicit clear.
local latchFollowsRegistry = false

-- Why the latch still stands, or nil once the registry says the player asked again:
-- the family's mechanism moved off `player-executes`.
local function latchStands()
    if latched == nil then return nil end
    if latchFollowsRegistry and callable(BBB.ActionMechanism) then
        local ok, mechanism = pcall(BBB.ActionMechanism, BBB, "cancel")
        if ok and mechanism ~= nil and mechanism ~= "player-executes" then
            latched, latchFollowsRegistry = nil, false
            return nil
        end
    end
    return latched
end

--- Why the cancel family switched itself off this session, or nil.
function BBB:AHCancelLatched() return latchStands() end

--- The "try the button again" affordance's direct half; the registry's
--- `UpgradeActionMechanism` lifts it too (see latchStands).
function BBB:AHCancelClearLatch()
    latched, latchFollowsRegistry = nil, false
    return true
end

local function latch(reason)
    latched, latchFollowsRegistry = reason or "adapter_unsupported", false
    if callable(BBB.DegradeActionMechanism) then
        local ok, degraded = pcall(BBB.DegradeActionMechanism, BBB, "cancel", latched)
        latchFollowsRegistry = ok and degraded == true
    end
    return latched
end

-- ── The client surface, feature-detected per generation ─────────────────────

local function combatLocked()
    local fn = _G.InCombatLockdown
    if not callable(fn) then return false end
    local ok, value = pcall(fn)
    if not ok then return false end
    return value and true or false
end

-- The modern namespace, or nil. Read through `_G` on every call rather than cached:
-- a client publishes its auction API when the player opens an auction house, and a
-- reference taken at file load would be nil for the session.
local function modernHouse()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    return ns
end

-- What this client can do about cancelling, right now. Capability only: pure client
-- reads, no numbers, and anything may call it. The answer is
-- `{ available, reason, generation }`.
function BBB:AHCancelCapability()
    local generation = generationOf(self)
    if BBB.AH_CANCEL_ENABLED ~= true then
        return { available = false, reason = "kill_switch_off", generation = generation }
    end
    if latchStands() then
        return { available = false, reason = "api_absent", generation = generation }
    end
    if generation ~= "legacy" and generation ~= "modern" then
        return { available = false, reason = "generation_mismatch",
            generation = generation }
    end
    if generation == "legacy" then
        -- `CancelAuction`'s page 404'd, so its very presence is the only thing a
        -- read-only probe can establish about it.
        if not callable(_G.CancelAuction) then
            return { available = false, reason = "api_absent", generation = generation }
        end
    else
        local ns = modernHouse()
        if not ns or not callable(ns.CancelAuction) then
            return { available = false, reason = "api_absent", generation = generation }
        end
    end
    return { available = true, reason = "ok", generation = generation }
end

-- ── The cost the player is about to pay ─────────────────────────────────────

-- What cancelling this listing costs, as a KIND plus a sentence, because the two
-- generations know different things and neither may be dressed up as the other.
--
--   modern, non-zero  the client's own `GetCancelCost`, which the wiki documents as
--                     non-zero exactly when the auction has a bid. Rendered.
--   modern, zero      nothing to say.
--   legacy            the deposit is forfeited (matrix section 4) and the deposit
--                     actually paid is NOT readable back from an owned row — so the
--                     row says so in WORDS rather than fabricating a number.
--
-- Asked of one owned row; the answer is
-- `{ kind = "cost"|"forfeit"|"none", copper = number|nil, sentence }`.
function BBB:AHCancelCostNotice(row)
    local generation = generationOf(self)
    if generation == "legacy" then
        return {
            kind = "forfeit",
            sentence = BBB.LocaleLabel("AH_CANCEL_COST_FORFEIT",
                "cancelling forfeits the deposit"),
        }
    end
    local ns = modernHouse()
    local id = type(row) == "table" and row.auctionId or nil
    -- A surface asks with the queue's row model, which names the listing by its owner
    -- index and carries no identity tuple (rebuildQueue). That index is the SWEEP's,
    -- so it is resolved on the sweep's own record of the row first — the auction the
    -- confirm will address — and on the owned read only where no sweep holds it: a
    -- later read can list the same auctions in another order. So the cost the surface
    -- shows is the cost the press is held to; without it every bid auction showed
    -- none and the confirm's own cost check stopped each press.
    if id == nil and type(row) == "table" then
        local index = countOf(row.index)
        for _, entry in ipairs(scan and scan.resolved or {}) do
            if index ~= nil and entry.index == index then
                id = entry.auctionId
                break
            end
        end
    end
    if id == nil and type(row) == "table" and type(ownedSnapshot) == "table" then
        local index = countOf(row.index)
        for _, owned in ipairs(ownedSnapshot.rows or {}) do
            if index ~= nil and owned.index == index then
                id = owned.auctionId
                break
            end
        end
    end
    if not ns or not callable(ns.GetCancelCost) or id == nil then
        return { kind = "none" }
    end
    local ok, cost = pcall(ns.GetCancelCost, id)
    local copper = ok and countOf(cost) or nil
    if copper == nil or copper <= 0 then return { kind = "none" } end
    local money = callable(BBB.FormatMoneyIcons) and BBB:FormatMoneyIcons(copper)
        or tostring(copper)
    return {
        kind = "cost",
        copper = copper,
        sentence = BBB.FormatLabel("AH_CANCEL_COST_WITH_BID",
            "cancelling costs %s: this auction has a bid", money),
    }
end

-- ── The revalidation ────────────────────────────────────────────────────────

-- The lane's own resolved record for one queue position, or nil. The write half
-- reads the SWEEP's record rather than the queue's row model on purpose: the model
-- is what a surface renders and deliberately carries no identity tuple, and a
-- revalidation needs the tuple the row was built from.
local function resolvedRow(taskUid, index)
    if not scan or scan.taskUid ~= taskUid then return nil end
    for _, entry in ipairs(scan.resolved or {}) do
        if entry.index == index then return entry end
    end
    return nil
end

-- The owned row the client is holding for the listing the sweep built this record
-- from, or nil. On the modern house the listing IS its auction id (AUC-D6), so the
-- row is found by that id wherever a later read put it; on the legacy house the
-- position is the only address `CancelAuction` takes, so the row is the one at the
-- position the listing was last found at (reconcileQueue), and the identity tuple
-- decides whether it is still that listing.
local function liveOwned(built)
    if type(ownedSnapshot) ~= "table" or type(built) ~= "table" then return nil end
    local id = built.auctionId
    local at = built.ownerIndex or built.index
    for _, row in ipairs(ownedSnapshot.rows or {}) do
        if id ~= nil then
            if row.auctionId == id then return row end
        elseif row.index == at then
            return row
        end
    end
    return nil
end

-- FIND EVERY LEGACY ROW AGAIN in the owner list the lane now holds. A cancel, a sale,
-- an expiry or the player's own cancel in Blizzard's window moves every listing below
-- it up a place, and the queue used to be thrown away after each of our own cancels
-- for that reason — one visit then cancelled almost nothing (adversarial review,
-- 2026-09-29). A row is found again by what its listing IS, never by where it was:
-- four passes, the most exact first — the whole tuple where the row already stands,
-- the whole tuple anywhere, then the listing's identity (identityOf) where it stands,
-- then anywhere — each claiming one unsold position once, in list order. A listing
-- found by identity alone may have taken a bid or ticked into a shorter band, and the
-- press still proves every cell of the tuple, so such a row stops with the diff.
--
-- A row whose listing the list now shows SOLD (its identity on a sold row nobody else
-- claimed) leaves the queue, as a sold modern auction does. A row the list does not
-- account for at all is never pointed at another listing: it is marked `unfound`, and
-- where the read describes every row the client holds, that read PROVES the listing
-- gone (cancelled in Blizzard's own window, expired), so it leaves the queue too
-- (reconcileQueue). Only a read still describing a row (hasAllInfo false), which may be
-- that very listing, leaves it where it was: its press stops with what moved, and
-- "Check the new numbers" on it says to rescan (AHCancelAcceptNumbers). Answers the rows
-- that sold.
local function rematchLegacy(entries)
    local rows = type(ownedSnapshot) == "table" and ownedSnapshot.rows or nil
    if type(rows) ~= "table" then return {} end
    local byIndex, claimed, found, pending = {}, {}, {}, {}
    for _, row in ipairs(rows) do byIndex[row.index] = row end
    for _, entry in ipairs(entries) do
        if entry.auctionId == nil and not entry.cancelledOnClient then
            pending[#pending + 1] = entry
        end
    end
    local function exact(entry, row)
        return fingerprintDiff(entry.fingerprint, fingerprintOf(row)) == nil
    end
    local function alike(entry, row)
        return identityOf(row) == identityOf(entry.fingerprint)
    end
    local function claimable(row, test, entry, sold)
        return row ~= nil and not claimed[row.index]
            and (row.saleStatus == 1) == sold and test(entry, row)
    end
    local function pass(test, anywhere, sold)
        for _, entry in ipairs(pending) do
            if not found[entry] then
                local hit = nil
                if anywhere then
                    for _, row in ipairs(rows) do
                        if claimable(row, test, entry, sold) then hit = row break end
                    end
                else
                    local own = byIndex[entry.ownerIndex or entry.index]
                    if claimable(own, test, entry, sold) then hit = own end
                end
                if hit ~= nil then
                    claimed[hit.index], found[entry] = true, sold and "sold" or "listed"
                    if not sold then entry.ownerIndex, entry.moved = hit.index, nil end
                end
            end
        end
    end
    pass(exact, false, false)
    pass(exact, true, false)
    pass(alike, false, false)
    pass(alike, true, false)
    pass(alike, true, true)
    local sold = {}
    for _, entry in ipairs(pending) do
        if found[entry] == "sold" then sold[entry] = true end
        -- Read by AHCancelAcceptNumbers: a row this pass did not find again is never
        -- given another listing's numbers, even one alike in every identity cell that
        -- another row already holds.
        entry.unfound = found[entry] == nil or nil
    end
    return sold
end

-- THE QUEUE FOLLOWS THE LIST (owner report 2026-09-29), on both houses. On the modern
-- house (WoW Forever, Retail, MoP Classic 5.5.4) a listing IS its auction id (AUC-D6):
-- one that left the player's list — cancelled here or in Blizzard's own window, sold,
-- expired — leaves the queue, and every other row keeps its place. On the legacy house
-- each row is found again by what its listing is (rematchLegacy): the one this press
-- cancelled, one the list shows sold, and one a WHOLE read no longer holds leave the
-- queue, as they do on the modern house. A listing cancelled in Blizzard's own window
-- stayed queued as "undercut" until its own press stopped on it (round-2 review). Only
-- a read the client has not finished describing leaves an unaccounted row where it
-- was, for its press to stop on with what moved.
--
-- NEVER THE NUMBERS. A read moves no row's record of its listing: the tuple the sweep
-- took is what the row on screen shows, and a listing whose bid, quantity or time left
-- moved since stops its press and shows the difference. Only the player's own "Check
-- the new numbers" takes the new ones (AHCancelAcceptNumbers), so the next press is
-- the player agreeing to the numbers on screen. A read that overwrote the tuple let a
-- partly bought stack or a listing a bid had landed on be cancelled with no stop.
--
-- Called with one owned row it answers only whether that row is still listed, which
-- is how the sweep skips a listing that left before its turn.
reconcileQueue = function(self, row)
    local complete = type(ownedSnapshot) == "table" and not ownedSnapshot.truncated
    -- A legacy read proves a listing gone only where it describes every row: a row the
    -- client has not finished describing may be that listing.
    local whole = complete and not ownedSnapshot.incomplete
    local function modernListed(entry)
        local live = liveOwned(entry)
        if live ~= nil then return live.saleStatus ~= 1 end
        -- Absent from a read the client had not finished assembling proves nothing.
        return not complete
    end
    if row ~= nil then
        if row.auctionId == nil then return true end
        return modernListed({ auctionId = row.auctionId })
    end
    if not scan or type(scan.resolved) ~= "table" then return false end
    local sold = rematchLegacy(scan.resolved)
    local kept, dropped = {}, 0
    for _, entry in ipairs(scan.resolved) do
        local keep
        if entry.cancelledOnClient then
            keep = false
        elseif entry.auctionId ~= nil then
            keep = modernListed(entry)
        else
            keep = not sold[entry] and not (whole and entry.unfound)
        end
        if keep then
            kept[#kept + 1] = entry
        else
            dropped = dropped + 1
            if entry.verdict == "propose" then scan.proposed = scan.proposed - 1 end
            if entry.verdict == "unavailable" then scan.unavailable = scan.unavailable - 1 end
        end
    end
    if dropped == 0 then return false end
    scan.resolved = kept
    scan.total = math.max(#kept, scan.total - dropped)
    rebuildQueue()
    return true
end

-- The reason a moved identity tuple stops a press, in the confirmation widget's own
-- vocabulary (UI.DiffReasonText), and the fields it can name. The first moved cell,
-- in this order, decides the sentence: a listing that sold or was replaced is gone,
-- another item is another item, and the rest are the listing's own numbers.
local IDENTITY_REASONS = {
    { cell = "auctionId", reason = "listing_gone" },
    { cell = "saleStatus", reason = "listing_gone" },
    { cell = "itemId", reason = "item_changed" },
    { cell = "link", reason = "item_changed" },
    { cell = "count", reason = "qty_changed", field = "qty", kind = "count" },
    { cell = "buyoutCopper", reason = "price_changed", field = "totalPrice", kind = "money" },
    -- A bid landing is named as a bid, with what it was and is: on the modern house it
    -- is what cancelling now costs, and on either house it is a figure the player
    -- never saw on the row.
    { cell = "bidCopper", reason = "bid_changed", field = "bid", kind = "money" },
    -- Time left ticking into a shorter band is the listing's own clock, not a listing
    -- the game cannot name: "the game cannot say which listing that row is" read as a
    -- fault the player had to work around.
    { cell = "timeLeftBand", reason = "time_left_changed" },
}

-- The diff also keeps the whole tuple it was read from (`listing`): "Check the new
-- numbers" takes a listing's cells only while they are still the ones this stop showed
-- (AHCancelAcceptNumbers), and the time left, which the stop names without a figure, is
-- one of them.
local function identityDiff(was, now, moved)
    local set = {}
    for _, cell in ipairs(moved) do set[cell] = true end
    local diff = { reason = nil, fields = {}, listing = now }
    for _, entry in ipairs(IDENTITY_REASONS) do
        if set[entry.cell] then
            diff.reason = diff.reason or entry.reason
            if entry.field then
                diff.fields[#diff.fields + 1] = { key = entry.field, kind = entry.kind,
                    was = was[entry.cell], now = now[entry.cell] }
            end
        end
    end
    diff.reason = diff.reason or "identity_unprovable"
    return diff
end

--- Is the listing a queue row names still the listing the client holds? Asked by the
--- cancel press inside the player's click, before anything is called: the client's
--- own list is read again (no query), and the row is proven against it — by its
--- auction id on the modern house, by its index and identity tuple on the legacy
--- one. Answers true, or false and the difference in the confirmation widget's shape
--- (`{ reason, fields }`), which the press shows the player.
function BBB:AHCancelIdentity(taskUid, index)
    local at = countOf(index)
    if at == nil then return false, { reason = "listing_gone" } end
    -- A client that cannot read its list right now (a modern set still assembling)
    -- proves nothing with a read older than the ceiling: the press stops, and its
    -- Review press asks the game for the list — the fallback `AHCancelConfirm` takes.
    if not readOwnedNow(self) then
        local age = self:AHOwnedAge()
        local ceiling = math.max(0, tonumber(BBB.AH_OWNED_REVALIDATE_MAX_AGE) or 2)
        if type(ownedSnapshot) ~= "table" or age == nil or age > ceiling then
            return false, { reason = "identity_unprovable" }
        end
    end
    local built = resolvedRow(taskUid, at)
    if not built then return false, { reason = "listing_gone" } end
    local live = liveOwned(built)
    if not live then return false, { reason = "listing_gone" } end
    local now = fingerprintOf(live)
    local moved = fingerprintDiff(built.fingerprint, now)
    if moved then return false, identityDiff(built.fingerprint, now, moved) end
    return true
end

-- The verdict one row reaches over a listing's cells, from the market reading the sweep
-- took for it: the same two questions resolveItem asks, so taking new numbers can turn
-- a proposal into a listing left alone and never the other way round by accident.
local function verdictOver(self, entry, row)
    if entry.unchecked then return "unavailable" end
    local verdict = self:AHCancelVerdict(row, scan.rule, entry.item, entry.lowestCopper)
    if verdict == "propose" and entry.knownCopper ~= entry.lowestCopper
        and self:AHCancelVerdict(row, scan.rule, entry.item, entry.knownCopper) ~= "propose" then
        verdict = "unavailable"
    end
    return verdict
end

--- "Check the new numbers": the player takes the numbers the stop showed.
---
--- A stopped press shows what moved (a bid that landed, units that sold, the time
--- left ticking into a shorter band). This re-reads the client's own list with no
--- query, finds the row's listing again, and takes its cells as the row's record AND
--- as the row's shown figures — its quantity, its own price, its time left, the verdict
--- they reach — so the next press is the player agreeing to the numbers on screen, and
--- that press still proves every cell again inside its own click.
---
--- ONLY THE NUMBERS THE STOP SHOWED. `shown` is the stop's own difference: where the
--- listing's cells are no longer the ones it was read from (`listing`, identityDiff) —
--- a second bid landing while the stop was on screen — nothing is taken, and the
--- answer carries the new difference for the press to stop on. It used to take the
--- cells as they stood, which let the next click pay a bid the player never saw (round
--- 4, 2026-09-29). A stop that showed no cells takes none that moved from the row's
--- own record either.
---
--- A legacy row the list does not account for is never pointed at another listing: it
--- is marked moved, cannot be armed, and the answer says the player has to rescan.
--- Answers true, or false and `listing_gone` (the listing left, and the queue moved on),
--- `listing_moved` (rescan to find it) or `numbers_moved` and the difference to show.
function BBB:AHCancelAcceptNumbers(taskUid, index, shown)
    local at = countOf(index)
    if at == nil or not scan or scan.taskUid ~= taskUid then return false, "listing_gone" end
    -- A client that cannot hand its list over right now is asked for it, and the answer
    -- lands through the completion event; this click works from the last read.
    if not readOwnedNow(self) then self:AHOwnedRead({ force = true }) end
    pcall(reconcileQueue, self)
    local built = resolvedRow(taskUid, at)
    if not built then return false, "listing_gone" end
    local live = liveOwned(built)
    local found = live ~= nil and live.saleStatus ~= 1
    if found and built.auctionId == nil then
        found = not built.unfound and identityOf(live) == identityOf(built.fingerprint)
    end
    if not found then
        built.moved = true
        rebuildQueue()
        return false, "listing_moved"
    end
    local now = fingerprintOf(live)
    local fromRecord = fingerprintDiff(built.fingerprint, now)
    local showed = type(shown) == "table" and shown.listing or nil
    if fromRecord ~= nil and type(showed) ~= "table" then
        return false, "numbers_moved", identityDiff(built.fingerprint, now, fromRecord)
    end
    -- A NEW STOP SAYS WHAT MOVED SINCE THE STOP ON SCREEN, from the figures that stop
    -- showed. Measured from the row's record it named the first stop's cells again: a
    -- time left ticking during a bid stop re-stopped on the very same bid, which read
    -- as a press that did nothing, and a second bid read "from no bid" rather than from
    -- the bid the player had just been shown (round-5 verifier, 2026-09-29).
    local sinceShown = fromRecord ~= nil and fingerprintDiff(showed, now) or nil
    if sinceShown ~= nil then
        return false, "numbers_moved", identityDiff(showed, now, sinceShown)
    end
    local was = built.verdict
    local verdict = verdictOver(self, built, live)
    if was == "propose" then scan.proposed = scan.proposed - 1 end
    if was == "unavailable" then scan.unavailable = scan.unavailable - 1 end
    if verdict == "propose" then scan.proposed = scan.proposed + 1 end
    if verdict == "unavailable" then scan.unavailable = scan.unavailable + 1 end
    built.verdict = verdict
    built.fingerprint = now
    built.count = live.count
    built.ownUnitCopper = live.unitCopper
    built.timeLeftBand = live.timeLeftBand
    built.riskCopper = riskOf(live, built.lowestCopper)
    built.ownerIndex = live.index
    built.moved = nil
    rebuildQueue()
    return true
end

-- The three counters, read together so the guard compares one reading against one
-- reading rather than three against three.
local function guardEpochs()
    return { owned = ownedEpoch, list = listEpoch, page = pageEpoch }
end

-- Which guard moved since `taken`, or nil where none did. The AGE is checked here
-- too, because "the read is older than the window" and "the list moved" are the same
-- hazard: under both, this index is no longer provably that listing.
local function guardDrift(self, taken)
    if type(taken) ~= "table" then return "unguarded" end
    if ownedEpoch ~= taken.owned then return "owned_list_update" end
    if listEpoch ~= taken.list then return "item_list_update" end
    if pageEpoch ~= taken.page then return "page_request" end
    local age = self:AHOwnedAge()
    local ceiling = math.max(0, tonumber(BBB.AH_OWNED_REVALIDATE_MAX_AGE) or 2)
    if age ~= nil and age > ceiling then return "read_aged" end
    return nil
end

-- Is the evidence queue able to take this cancel's rows? Section 9.7's
-- all-protected case: at the declared cap with nothing the drop ladder may take, the
-- next money row would be refused — and a cancel whose result cannot be recorded is
-- one the site will never learn about. Refusing to ARM is the only branch that
-- neither drops money evidence nor grows the file without bound, and it is a
-- pre-attempt stop, so it writes nothing itself.
local function receiptRoom(self)
    if not callable(self.WorkflowReceiptCapacity) then return true end
    local ok, capacity = guarded(self.WorkflowReceiptCapacity, self)
    if not ok or type(capacity) ~= "table" then return true end
    if capacity.full ~= true then return true end
    return false, { rows = capacity.rows, cap = capacity.cap }
end

-- Everything the cancel call needs, revalidated against the client as it is NOW, or
-- nil plus the refusal the row renders.
--
-- The order is the order the facts are cheapest and most decisive in: this build's
-- own switches, then what the client can do at all, then who this row belongs to,
-- then whether the evidence lane can record the answer, and only then the two live
-- reads that cost something.
--
-- The `request` is `{ taskUid, taskRevision, index, action, itemName }`; the answer
-- is the prepared record, or the refusal the row renders instead of it.
function BBB:AHCancelPrepare(request)
    if type(request) ~= "table" then return refuse("validation_failed") end
    local index = countOf(request.index)
    if index == nil or index < 1 then return refuse("validation_failed") end

    if BBB.AH_CANCEL_ENABLED ~= true then return refuse("adapter_disabled") end
    if callable(self.ActionFamilyEnabled) then
        local ok, enabled = pcall(self.ActionFamilyEnabled, self, "cancel")
        if not ok or enabled ~= true then return refuse("adapter_disabled") end
    end
    if latchStands() then return refuse("adapter_unsupported") end

    local capability = self:AHCancelCapability()
    if not capability.available then
        if capability.reason == "generation_mismatch" then
            return refuse("wrong_generation")
        end
        return refuse("adapter_unsupported")
    end
    local generation = capability.generation

    if combatLocked() then return refuse("in_combat") end

    -- The character this cancel was selected for, which rides INSIDE the action
    -- block: the task's own scope stays realm-faction, so the choke's gate 4 has
    -- nothing to compare it against and the refusal is the adapter's.
    -- The comparison is Bridge.lua's, because the site composes the key from the
    -- DISPLAY realm while `GetPlayerRegionCharacterKey` normalizes it, and the post
    -- adapter asks the identical question. An unresolvable identity refuses,
    -- exactly as the exact-match comparison this replaced did.
    local action = request.action
    local character = type(action) == "table" and action.character or nil
    if character ~= nil then
        if not (callable(BBB.MatchesPlayerRegionCharacterKey)
            and BBB:MatchesPlayerRegionCharacterKey(character)) then
            return refuse("wrong_character", {
                sentence = BBB.FormatLabel("AH_CANCEL_BLOCK_WRONG_CHARACTER_NAMED",
                    "this cancel was selected for %s", tostring(character)),
                character = character,
            })
        end
    end

    local room, capacity = receiptRoom(self)
    if not room then return refuse("receipt_queue_full", capacity) end

    -- The row as the sweep built it, and the row the client is holding now.
    local built = resolvedRow(request.taskUid, index)
    if not built then return refuse("item_absent") end
    local live = liveOwned(built)
    if not live then return refuse("item_absent") end

    -- The identity tuple. Any difference STOPS and shows which cells moved — never a
    -- cancel on the assumption that a changed row is the same listing.
    local moved = fingerprintDiff(built.fingerprint, fingerprintOf(live))
    if moved then
        return refuse("revalidation_diff", {
            diff = { kind = "listing_changed", fields = moved,
                was = built.fingerprint, now = fingerprintOf(live) },
        })
    end

    -- The U3 guard, taken here and re-checked inside the click.
    local drift = guardDrift(self, guardEpochs())
    if drift then return refuse("index_mismatch", { guard = drift }) end

    -- The legacy client's own gate. Blizzard's Classic auction UI enables its Cancel
    -- button only while `CanCancelAuction(GetSelectedAuctionItem("owner"))` answers
    -- true (a sold auction awaiting its mail is one it will not cancel), so the same
    -- question is asked of the index this row addresses, where the client publishes
    -- it. That button reads the answer as a truth value, so a nil is a no here too;
    -- and a gate that raises cannot vouch for the row, so neither reaches the call.
    if generation == "legacy" and callable(_G.CanCancelAuction) then
        local ok, allowed = pcall(_G.CanCancelAuction, live.index)
        if not ok or not allowed then
            return refuse("client_refused", { gate = "CanCancelAuction" })
        end
    end

    if generation == "modern" then
        local ns = modernHouse()
        if live.auctionId == nil then return refuse("item_absent") end
        -- The row is on the owned list (an absent one stopped just above), so a no
        -- from the house's own gate is the game refusing this cancel — a sold auction
        -- waiting on its mail is one — never the auction having left the list.
        if callable(ns.CanCancelAuction) then
            local ok, allowed = pcall(ns.CanCancelAuction, live.auctionId)
            if not ok or allowed == false then
                return refuse("client_refused", { gate = "C_AuctionHouse.CanCancelAuction" })
            end
        end
    end

    return {
        family = "cancel",
        taskUid = request.taskUid,
        taskRevision = request.taskRevision,
        generation = generation,
        -- On the legacy house, where the listing stands on the owner list NOW: the one
        -- address the call takes, and a cancel above it may have moved it since the
        -- sweep (the queue's own key for the row is `request.index`).
        index = generation == "legacy" and live.index or index,
        auctionId = live.auctionId,
        itemId = live.itemId,
        itemName = request.itemName,
        variant = built.variant,
        count = live.count,
        unitCopper = live.unitCopper,
        totalCopper = live.buyoutCopper,
        character = character,
        fingerprint = fingerprintOf(live),
        guard = guardEpochs(),
        costNotice = self:AHCancelCostNotice(live),
    }
end

-- ── commit: the one protected call ──────────────────────────────────────────
--
-- Reachable from a real OnClick and from nowhere else. Every cancel call in this
-- file lives inside this function.

-- The verdict the client gave OUR call, mapped to the wire's words. Reached only
-- through the pending-action token, so a bystander addon refused inside our window
-- cannot latch our adapter.
local function refusalVerdict(token)
    if not callable(BBB.WorkflowActionRefusal) then return nil end
    local ok, verdict = pcall(BBB.WorkflowActionRefusal, BBB, token)
    if not ok or type(verdict) ~= "string" then return nil end
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

local function armCall(taskUid, call)
    if not callable(BBB.ArmWorkflowAction) then return nil end
    local ok, token = pcall(BBB.ArmWorkflowAction, BBB, taskUid, call)
    if not ok then return nil end
    return token
end

local function commitResult(prepared, refusalRecord, extra)
    local row = { taskUid = prepared and prepared.taskUid or nil,
        ok = refusalRecord == nil }
    row.refusal = refusalRecord
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end

local function commitRefusal(prepared, reason, extra)
    local _, record = refuse(reason, extra)
    return commitResult(prepared, record)
end

local function commit(prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(nil, "validation_failed")
    end
    if latchStands() then return commitRefusal(prepared, "adapter_unsupported") end

    -- The arm made before the player read the row still has to describe this client:
    -- a task armed while the realm answered one generation is refused with the
    -- specific word once the client has told us it runs the other.
    if callable(BBB.WorkflowActionArmHolds) and prepared.armToken then
        local ok, holds, reason = pcall(BBB.WorkflowActionArmHolds, BBB, prepared.armToken)
        if ok and holds ~= true then
            return commitRefusal(prepared, reason or "wrong_generation")
        end
    end
    if combatLocked() then return commitRefusal(prepared, "in_combat") end

    -- U3, re-checked INSIDE the click. The revalidation above ran before the player
    -- pressed anything; this is the reading that decides whether the index is still
    -- the listing, and it is the last thing between us and a cancel on another one
    -- of the player's twenty identical stacks.
    local drift = guardDrift(BBB, prepared.guard)
    if drift then return commitRefusal(prepared, "index_mismatch", { guard = drift }) end

    if prepared.generation == "legacy" then
        local fn = _G.CancelAuction
        if not callable(fn) then return commitRefusal(prepared, "adapter_unsupported") end
        local token = armCall(prepared.taskUid, "CancelAuction")
        -- EXACTLY ONE ARGUMENT, inside a pcall. The page 404'd, so the arity is a
        -- hypothesis: a raise is caught here and reported rather than reaching
        -- Blizzard's frame dispatch as a Lua error over the player's auction house.
        local called, answered = pcall(fn, prepared.index)
        local verdict = refusalVerdict(token)
        if verdict then
            latch(verdict)
            return commitRefusal(prepared, verdict, { call = "CancelAuction" })
        end
        if not called then
            -- The call is not the call the (absent) page describes. Latched for the
            -- SESSION, so a client patch fixes it on the next login.
            latch("adapter_unsupported")
            return commitRefusal(prepared, "adapter_unsupported",
                { call = "CancelAuction" })
        end
        if answered == false then
            return commitRefusal(prepared, "client_refused", { call = "CancelAuction" })
        end
        -- Called, and this generation says nothing either way — which is what a
        -- legacy cancel looks like whether it worked or not. The outcome belongs to
        -- the observation chain.
        return commitResult(prepared, nil, { call = "CancelAuction", outcome = "unknown" })
    end

    local ns = modernHouse()
    if not ns or not callable(ns.CancelAuction) then
        return commitRefusal(prepared, "adapter_unsupported")
    end
    -- The cost is re-read immediately before the call rather than trusted from the
    -- revalidation: a bid landing between the two changes what this click costs, and
    -- the number the ledger books has to be the number the client charged.
    local cost = nil
    if callable(ns.GetCancelCost) then
        local ok, quoted = pcall(ns.GetCancelCost, prepared.auctionId)
        if ok then cost = countOf(quoted) end
    end
    local call = "C_AuctionHouse.CancelAuction"
    local token = armCall(prepared.taskUid, call)
    local called = pcall(ns.CancelAuction, prepared.auctionId)
    local verdict = refusalVerdict(token)
    if verdict then
        latch(verdict)
        return commitRefusal(prepared, verdict, { call = call })
    end
    if not called then
        -- The call raised: the one refusal besides an attributed verdict that this
        -- call can make.
        return commitRefusal(prepared, "client_refused", { call = call })
    end
    -- Called, and the call itself says nothing either way: `CancelAuction` declares
    -- no return values on any modern branch (AuctionHouseDocumentation), so the
    -- absence of one is not a refusal. The server answers with `AUCTION_CANCELED`,
    -- inside the call or on a later frame, and the observation window decides.
    return commitResult(prepared, nil, {
        call = call, outcome = "unknown", cancelCostCopper = cost,
    })
end

-- ── The adapter ─────────────────────────────────────────────────────────────

local function adapterEnabled()
    -- The family's own vote, narrower than the two switches above it: a client whose
    -- cancel call this session has already refused stays off until the player asks
    -- again through the try-the-button affordance.
    return not latchStands()
end

local function describe()
    local capability = BBB:AHCancelCapability()
    return {
        available = capability.available,
        reason = capability.reason,
        generation = capability.generation,
    }
end

local function dryRun(task)
    if task == nil then return "no_task" end
    local capability = BBB:AHCancelCapability()
    if not capability.available then return "blocked_protection" end
    if combatLocked() then return "blocked_protection" end
    if BBB:ActionMechanism("cancel") == "player-executes" then
        return "blocked_protection"
    end
    -- A cancel addresses one of the player's own listings, and a lane that has not
    -- read them yet cannot say anything about one.
    if type(ownedSnapshot) ~= "table" then return "listing_unknown" end
    return "ready"
end

local function prepare(task)
    return BBB:AHCancelPrepare(task)
end

-- The arm the registry opens. Nothing is configured on a secure frame here — the
-- cancel family's mechanism is our own button's OnClick — so what this records is
-- the generation the arm was made under, which is what the commit re-checks.
local function arm(prepared)
    if type(prepared) ~= "table" then return false end
    prepared.armToken = armCall(prepared.taskUid, nil)
    -- The browse-list watch opens HERE and closes when the window settles: the arm
    -- may stand for the whole `ACTION_ARM_WINDOW_SECONDS`, and that is exactly the
    -- stretch in which a list this index addresses can move underneath it.
    armListWatch(BBB)
    return true
end

-- The post-action reads that say what the client actually did. Resolved at CALL
-- time, because the observation chain is defined below this registration.
local function observe()
    if not callable(BBB.AHCancelOutcome) then return nil end
    local ok, outcome = pcall(BBB.AHCancelOutcome, BBB)
    if not ok then return nil end
    return outcome
end

-- REGISTERED AT FILE LOAD, with the feature detection inside `describe` rather than
-- around this call (ES-AUC-08's registration ruling). The registry asserts a nil
-- slot, so registering twice is a load-order bug rather than a tolerated retry — and
-- a family that registered only once a client proved itself would report
-- `not_loaded` on exactly the client where the answer matters.
BBB:RegisterActionAdapter({
    family = "cancel",
    enabled = adapterEnabled,
    describe = describe,
    dryRun = dryRun,
    prepare = prepare,
    arm = arm,
    commit = commit,
    observe = observe,
})

-- ── Receipts ────────────────────────────────────────────────────────────────

-- The plan's own stamps, read fresh: the wire pairs uid and revision in both
-- directions, and a row carrying a revision the plan does not have is a row the
-- server refuses.
local function planStamps(self, taskUid)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    if state.planSequence == nil then return nil end
    local revision
    if taskUid ~= nil and callable(self.WorkflowTasks) then
        local tasksOk, tasks = pcall(self.WorkflowTasks, self)
        if tasksOk and type(tasks) == "table" then
            for _, task in ipairs(tasks) do
                if task.taskUid == taskUid then revision = task.revision break end
            end
        end
        if revision == nil then return nil end
    end
    return {
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        taskUid = taskUid,
        taskRevision = revision,
    }
end

-- One receipt. NO `family` is ever passed from this lane: the family key is the
-- writer's opt-in dedupe for family-WIDE facts, and folding a per-task refusal into
-- it would let one task's refusal suppress the next task's.
local function receipt(self, event, taskUid, extra)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local details = planStamps(self, taskUid)
    if not details then return false end
    for key, value in pairs(extra or {}) do details[key] = value end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

-- ── The repost lineage hand-off ─────────────────────────────────────────────
--
-- THE REPOST IS A `post` TASK THE PLAN ALREADY CARRIES, never a block on this one
-- and never a task this lane mints. Two economically consequential actions get two
-- confirmations, and here that property is STRUCTURAL rather than promised: the
-- repost half is a `post` task, so `ACTION_ADAPTERS.post = false` stops it outright,
-- the post revalidation runs on it, its price is decided by AUC-D4 against its OWN
-- floor, and it emits `post_observed`. Chaining a repost onto the cancel's click
-- would be the automation this product does not have.

local handoffs = {}

-- The `post` task whose title carries this cancel task's uid and whose action is for
-- the same item. The title is the lineage carrier (spec 02 section 5.3): the wire
-- gives a repost no block of its own, so the compiler stamps the parent's uid into
-- the task it emitted and the client reads it back.
local function repostTaskFor(self, cancelTaskUid, itemId, variant)
    if type(cancelTaskUid) ~= "string" then return nil end
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    for _, task in ipairs(tasks) do
        if task.kind == "post" and type(task.title) == "string"
            and task.title:find(cancelTaskUid, 1, true) then
            local block = self:WorkflowActionTask(task.taskUid)
            if type(block) == "table" then
                local blockItem, keySuffix = parseItemKey(block.itemKey)
                local blockVariant = keySuffix
                if type(block.variant) == "table" then
                    blockVariant = tonumber(block.variant.itemSuffix) or blockVariant
                end
                -- The item AND the variant, because a repost of the wrong version of
                -- an item is the same mistake the sweep's own worklist refuses.
                if blockItem == itemId and blockVariant == variant then
                    return task, block
                end
            end
        end
    end
    return nil
end

-- The `post` task a cancel's freed units belong to, or nil where the plan carries
-- none (the operation's repost setting was off when it compiled). Published so a
-- surface can offer the hand-off without performing it. Answers that task and its
-- own validated `action` block.
function BBB:AHCancelRepostTask(cancelTaskUid, itemId, variant)
    return repostTaskFor(self, cancelTaskUid, itemId, variant)
end

-- Record what an observed cancel freed. The quantity is a CEILING of the post
-- task's own compiled `qty` and never above it: the cancel freed what it freed, and
-- a hand-off offering more than the plan asked for would be this lane deciding how
-- much to post. Answers the hand-off record it noted, or nil where there was none
-- to note.
function BBB:AHCancelNoteRepost(row)
    if type(row) ~= "table" then return nil end
    local task, block = repostTaskFor(self, row.taskUid, row.itemId, row.variant)
    if not task then return nil end
    local freed = countOf(row.count) or 0
    local wanted = countOf(block.qty)
    if wanted ~= nil and freed > wanted then freed = wanted end
    handoffs[row.taskUid] = {
        cancelTaskUid = row.taskUid,
        postTaskUid = task.taskUid,
        itemId = row.itemId,
        variant = row.variant,
        freedQty = freed,
        at = frameClock(),
    }
    return handoffs[row.taskUid]
end

--- What an observed cancel handed to the post lane, as a fresh record, or nil.
function BBB:AHCancelRepostHandoff(cancelTaskUid)
    local held = handoffs[cancelTaskUid]
    if type(held) ~= "table" then return nil end
    local out = {}
    for key, value in pairs(held) do out[key] = value end
    return out
end

-- Hand the freed units to the post lane and answer where its row stands. NEVER
-- confirms: the repost is its own confirmation, on its own row, at a price the post
-- lane decides live.
--
-- The post queue is built here only when that lane holds NO queue at all — a queue
-- in flight is one with reservations and a focused row, and dropping it to surface
-- a repost would abandon work the player is in the middle of.
--
-- The hand-off is `{ postTaskUid, freedQty, state, reason, sentence }`, or — where
-- there is nothing to hand off — the reason word instead of it.
function BBB:AHCancelRepost(cancelTaskUid, opts)
    opts = opts or {}
    local held = self:AHCancelRepostHandoff(cancelTaskUid)
    if not held then return nil, "no_repost_task" end
    if not callable(self.AHPostRow) then return nil, "adapter_unsupported" end

    local row = self:AHPostRow(held.postTaskUid)
    -- The post lane lists a plan's rows between builds (the local-first overhaul), so
    -- the repost's row can already be there, WAITING for a reading nobody has taken.
    -- That row is priced by the same build an absent one is — when the lane holds no
    -- queue in flight (`AHPostQueueIdle`: no build running, nothing focused, no stock
    -- reserved, no post being watched), which is the "no queue at all" this always
    -- meant.
    local unpriced = type(row) == "table" and row.state == "deferred"
        and row.reason == "not_priced"
    if (row == nil or unpriced) and opts.build ~= false
        and callable(self.AHPostQueueBuild) and callable(self.AHPostQueue) then
        local queued = self:AHPostQueue()
        local idle = callable(self.AHPostQueueIdle) and self:AHPostQueueIdle() == true
        if type(queued) == "table" and (#queued == 0 or idle) then
            pcall(self.AHPostQueueBuild, self, {})
            row = self:AHPostRow(held.postTaskUid)
        end
    end
    if row == nil then
        held.state = "not_queued"
        return held, "not_queued"
    end
    held.state = row.state
    held.reason = row.reason
    held.sentence = row.sentence
    return held, nil
end

-- ── The observation window ──────────────────────────────────────────────────

local attempt = nil
local lastOutcome = nil
local settleAttempt

-- The player's purse, or nil where this client publishes no reader. Nil rather than
-- zero, because the deposit inference below is a SUBTRACTION and a missing reading
-- that answered zero would book the player's whole balance as a refund.
local function purse()
    if not callable(_G.GetMoney) then return nil end
    local ok, money = pcall(_G.GetMoney)
    if not ok then return nil end
    return countOf(money)
end

-- How many of the player's own listings in the stored read carry this identity tuple,
-- or nil where nothing has been read.
local function fingerprintMatches(fingerprint)
    if type(ownedSnapshot) ~= "table" then return nil end
    local matches = 0
    for _, owned in ipairs(ownedSnapshot.rows or {}) do
        if fingerprintDiff(fingerprint, fingerprintOf(owned)) == nil then
            matches = matches + 1
        end
    end
    return matches
end

-- Is the attempt's listing gone from the player's own list? Compared on the identity
-- tuple rather than on the index, because after a cancel every later index shifted —
-- the very reason the queue is rebuilt rather than re-indexed.
--
-- FEWER LISTINGS WITH THE TUPLE THAN AT THE CLICK, never "none left": a bulk poster's
-- listings are identical by construction (twenty stacks of twenty at one price), so
-- cancelling one of two left a match standing and the cancel was never observed — no
-- `cancel_observed`, no completion, no repost. The post lane counts its own listing
-- the same way (matchingOwned against the count before its call).
local function listingGone(row)
    local now = fingerprintMatches(row.fingerprint)
    if now == nil then return false end
    return now < (tonumber(row.matchesBefore) or 1)
end

-- The deposit the server handed back, inferred from the purse across the window and
-- clamped at zero.
--
-- STATED PLAINLY BECAUSE IT IS AN INFERENCE: no client on either generation
-- publishes a refunded deposit, and the money delta is the only observable there is.
-- The cancel cost the client charged is added back so a FEE never books as a
-- negative refund, and the result is clamped at zero so an unrelated debit inside the
-- window cannot invent one either. Where either reading is missing the field is
-- OMITTED rather than sent as zero — an absence and a measured nothing are different
-- claims, and the ledger's projection treats them differently.
local function refundedDeposit(row)
    local after = purse()
    if row.moneyBefore == nil or after == nil then return nil end
    local delta = after - row.moneyBefore + (row.cancelCostCopper or 0)
    if delta <= 0 then return 0 end
    return delta
end

-- Close the outstanding attempt's window and record what happened. Idempotent.
-- Answers the outcome word it recorded, or nil where there was nothing outstanding.
function BBB:AHCancelSettle()
    return settleAttempt(self)
end

settleAttempt = function(self)
    local row = attempt
    if not row or row.done then
        return lastOutcome and lastOutcome.outcome or nil
    end

    -- One last look before concluding: the owned list may have refreshed while
    -- another module's handler ran ahead of ours.
    if not row.cancelled and not row.gone and row.observedList then
        row.gone = listingGone(row)
    end
    row.done = true

    local outcome, reasonCode, basis = "unknown", nil, nil
    if row.refusal then
        outcome, reasonCode = "failed", "client_error"
    elseif row.cancelled then
        -- The client itself named this auction, which is the only attributable
        -- signal either generation publishes.
        outcome, basis = "confirmed", "client_event"
    elseif row.gone then
        -- The owned-list diff is strong evidence the listing ENDED; it is not the
        -- client telling us our call is what ended it, and on legacy there is no
        -- signal that would. So the result stays `unknown` while the money fact is
        -- recorded on the basis an inferred attribution honestly carries.
        outcome, basis = "unknown", "confirm_time_unverified"
    end

    receipt(self, "action_result_observed", row.taskUid, {
        payload = { result = outcome },
        reasonCode = reasonCode,
    })
    if outcome == "failed" then
        receipt(self, "task_blocked", row.taskUid,
            { reasonCode = row.blockReason or "client_refused" })
    end

    local refunded = nil
    -- The ledger evidence, on the `ledger` lane and through its own admission gate.
    -- A missing observation is not a cancel, for the same reason it is not a failure:
    -- nothing observed, nothing booked.
    if basis ~= nil then
        refunded = refundedDeposit(row)
        if callable(self.RecordLedgerObservation) then
            pcall(self.RecordLedgerObservation, self, "cancel_observed", {
                basis = basis,
                itemId = row.itemId,
                itemName = row.itemName,
                qty = row.count,
                unitCopper = row.unitCopper,
                totalCopper = row.totalCopper,
                -- Omitted on legacy by construction: there is no reader for it
                -- there, and section 5.3 says so rather than sending a fabricated
                -- zero.
                cancelCostCopper = row.cancelCostCopper,
                refundedDepositCopper = refunded,
            })
        end
        receipt(self, "task_completed", row.taskUid, {})
        -- Counted for the section's head on the observation too, so "3 cancelled"
        -- never counts a press the game did not act on.
        lane.cancelled = lane.cancelled + 1
        -- The lineage hand-off, recorded on the OBSERVED cancel and never before it:
        -- a repost offered for units that were not actually freed is a post at a
        -- quantity the bags do not hold.
        self:AHCancelNoteRepost(row)
    end

    -- Numbered, so two cancels that ended alike — two of a bulk poster's identical
    -- stacks, one after the other — are two outcomes to the surface that watches for a
    -- NEW one, not one outcome it already saw (UI/CancelScan.lua settleCancel).
    lane.settled = (lane.settled or 0) + 1
    lastOutcome = {
        serial = lane.settled,
        outcome = outcome,
        reasonCode = reasonCode,
        basis = basis,
        taskUid = row.taskUid,
        itemId = row.itemId,
        count = row.count,
        totalCopper = row.totalCopper,
        cancelCostCopper = row.cancelCostCopper,
        refundedDepositCopper = refunded,
    }
    attempt = nil
    disarmListWatch()
    return outcome
end

--- What the last closed observation window concluded, as a fresh record.
function BBB:AHCancelOutcome()
    if lastOutcome == nil then return nil end
    local out = {}
    for key, value in pairs(lastOutcome) do out[key] = value end
    return out
end

--- The client saying it cancelled an auction. One L, which is the client's own
--- spelling rather than a typo.
function BBB:OnAHCancelAuctionCanceled(_event, auctionId)
    -- The client naming a cancelled auction is the modern list moving before its
    -- re-read lands: a queue row for that auction leaves now (reconcileQueue).
    if auctionId ~= nil and scan and type(scan.resolved) == "table" then
        for _, entry in ipairs(scan.resolved) do
            if entry.auctionId == auctionId then entry.cancelledOnClient = true end
        end
        pcall(reconcileQueue, self)
    end
    if not attempt or attempt.done then return end
    -- An id we can compare IS compared: a cancel the player performed in Blizzard's
    -- own window while ours was outstanding must not be read as ours.
    if attempt.auctionId ~= nil and auctionId ~= nil and auctionId ~= attempt.auctionId then
        return
    end
    attempt.cancelled = true
    settleAttempt(self)
end

--- The browse list moving under an owner index. COUNTED and nothing more: this event
--- is what the U3 guard is about, and acting on it here would be acting on a list
--- nobody asked us to read.
function BBB:OnAHCancelListUpdate(_event)
    listEpoch = listEpoch + 1
end

-- The read half's completion event, after the snapshot it produced was stored.
onCancelOwnedRefreshed = function(self)
    if not attempt or attempt.done then return end
    attempt.observedList = true
    if listingGone(attempt) then
        attempt.gone = true
        settleAttempt(self)
    end
end

armCancelWriteEvents = function(self)
    local frame = buildEventFrame(self)
    if not frame or not callable(frame.RegisterEvent) then return end
    for _, event in ipairs(WRITE_EVENTS) do
        if not writeEventsArmed[event] then
            writeEventsArmed[event] =
                pcall(frame.RegisterEvent, frame, event) and true or false
        end
    end
end

-- The arm-scoped half. Idempotent in both directions, and neither raises: a client
-- that does not publish the event simply records `false` and the guard falls back to
-- the two counters that do not need it.
armListWatch = function(self)
    local frame = buildEventFrame(self)
    if not frame or not callable(frame.RegisterEvent) then return end
    for _, event in ipairs(ARM_EVENTS) do
        if not writeEventsArmed[event] then
            writeEventsArmed[event] =
                pcall(frame.RegisterEvent, frame, event) and true or false
        end
    end
end

disarmListWatch = function()
    if not eventFrame or not callable(eventFrame.UnregisterEvent) then return end
    for _, event in ipairs(ARM_EVENTS) do
        if writeEventsArmed[event] then
            pcall(eventFrame.UnregisterEvent, eventFrame, event)
            writeEventsArmed[event] = nil
        end
    end
end

-- ── The confirmation ────────────────────────────────────────────────────────

-- Cancel the addressed listing. **Call this from inside the OnClick handler of a
-- button the player pressed, and from nowhere else.**
--
-- The revalidation reads only locally-readable state and ISSUES NO QUERY: a server
-- answer cannot arrive inside the click that must make the call, but the list the
-- client already holds can be read again right here (`readOwnedNow`), and that list is
-- the one the call acts on. Only a client that cannot read its list now falls back to
-- asking for it: this click asks, and the next one cancels against the answer.
--
-- Asked of one `taskUid`, with `opts` carrying `{ index, itemName }`. The answer is
-- whether the call was issued, the result on success or the refusal word instead
-- of it, and the diff or the guard behind a refusal.
function BBB:AHCancelConfirm(taskUid, opts)
    opts = opts or {}
    local index = countOf(opts.index)
    if index == nil then return false, "validation_failed" end

    -- Check 1. The plan is readable and this row is still the row it compiled. The
    -- lane's own local task has no plan to be stale against.
    local stamps = nil
    if not isLocalCancel(taskUid) then
        stamps = planStamps(self, taskUid)
        if not stamps then return false, "plan_stale" end
    end

    -- Check 2. The choke, which is the SOLE route to an action block and carries the
    -- kill switches, the capability probe, combat, the generation latch, the scope,
    -- the assigned character and the open window — the plan's for a plan task, the
    -- local one (every gate that is not about a plan) for the lane's own.
    local action, blocked = actionFor(self, taskUid)
    if not action then return false, blocked or "validation_failed" end

    -- Check 3. The owned read's age. The list the client is holding is read again
    -- here, inside the click and with no query (readOwnedNow), so the row below is
    -- proven against the very list the call acts on. Only a client that cannot read
    -- its list now falls back to asking for it, and then the click ends there: no
    -- timer arms, and the player's next press is what proceeds.
    readOwnedNow(self)
    local age = self:AHOwnedAge()
    local ceiling = math.max(0, tonumber(BBB.AH_OWNED_REVALIDATE_MAX_AGE) or 2)
    if ownedSnapshot == nil or age == nil or age > ceiling then
        self:AHOwnedRead({ force = true })
        return false, "owned_stale"
    end

    -- Check 4. The adapter's own live revalidation.
    local prepared, refusal = self:AHCancelPrepare({
        taskUid = taskUid,
        taskRevision = stamps and stamps.taskRevision or nil,
        index = index,
        action = action,
        itemName = opts.itemName,
    })
    if not prepared then
        local reason = refusal and refusal.reason or "validation_failed"
        -- The capacity refusal is the one word that never travels: it names the state
        -- in which a receipt cannot be written.
        if reason ~= BBB.AH_CANCEL_UNRECORDED_REASON then
            receipt(self, "task_blocked", taskUid, { reasonCode = reason })
        end
        return false, reason, refusal
    end

    -- Check 4c. The cost the pane SHOWED is the most this click may pay. On the modern
    -- house a bid landing between the paint and the click raises the cancel cost, and
    -- paying the new figure would spend money the player never saw, so the click stops
    -- with the diff and the repaint shows the new cost. A caller that passes no shown
    -- figure is held to zero, so a non-zero cost is never paid unshown.
    if prepared.generation == "modern" then
        local notice = prepared.costNotice
        local charged = (type(notice) == "table" and notice.kind == "cost"
            and countOf(notice.copper)) or 0
        local shown = countOf(opts.shownCostCopper) or 0
        if charged > shown then
            local diff = { field = "cancelCost", was = shown, now = charged }
            receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
            return false, "revalidation_diff", { reason = "revalidation_diff", diff = diff }
        end
    end

    local token, armReason = self:ArmAction("cancel", prepared)
    if not token then return false, armReason or "validation_failed" end

    -- The attempt receipt goes out BEFORE the protected call, because after it the
    -- only honest thing to say is "we do not know": it is the record that a listing
    -- MAY now be gone.
    receipt(self, "action_attempted", taskUid, {})

    attempt = {
        taskUid = taskUid,
        itemId = prepared.itemId,
        itemName = prepared.itemName,
        variant = prepared.variant,
        count = prepared.count,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.totalCopper,
        auctionId = prepared.auctionId,
        fingerprint = prepared.fingerprint,
        -- How many of the player's listings carry the tuple before the call: the
        -- window closes on one FEWER (listingGone), which is how one of several
        -- identical stacks is seen to go.
        matchesBefore = fingerprintMatches(prepared.fingerprint),
        moneyBefore = purse(),
        done = false,
    }
    -- The window can close INSIDE the call: the modern client announces its own
    -- cancel synchronously and our handler settles on it. So the attempt is held
    -- locally and every write past this point asks whether it is still the open one.
    local pending = attempt
    local function stillOpen()
        return attempt ~= nil and attempt == pending and not attempt.done
    end

    local ok, outcome = self:CommitAction("cancel", token)
    if not ok then
        local reason = type(outcome) == "string" and outcome or "client_refused"
        if stillOpen() then
            attempt.refusal = true
            attempt.blockReason = reason
            settleAttempt(self)
        end
        return false, reason
    end
    if type(outcome) == "table" and outcome.refusal then
        local reason = outcome.refusal.reason
        if stillOpen() then
            attempt.refusal = true
            attempt.blockReason = reason
            settleAttempt(self)
        end
        return false, reason, outcome.refusal
    end

    if stillOpen() and type(outcome) == "table" then
        attempt.cancelCostCopper = outcome.cancelCostCopper
    end

    -- THE QUEUE STAYS. Only the listing this press cancelled leaves it (by its auction
    -- id on the modern house, where the client may already have named it); every
    -- other row keeps the verdict the sweep reached, and the next proposal arms for
    -- the player's next press. It used to be thrown away, forcing a full rescan per
    -- cancel, so a seller with twenty-five undercut listings cancelled two per visit.
    -- On the legacy house every row below this one moves up a place when the client's
    -- list catches up, and each is found again by what its listing is when the owner
    -- list's own update lands (reconcileQueue): never by where it stood.
    local cancelledRow = resolvedRow(taskUid, index)
    if cancelledRow ~= nil then cancelledRow.cancelledOnClient = true end
    pcall(reconcileQueue, self)

    if stillOpen() then
        -- The window's deadline. NOT a retry and not an action: the only thing it
        -- does is decide what to record.
        local timer = _G.C_Timer
        if type(timer) == "table" and callable(timer.After) then
            local seconds = math.max(0, tonumber(BBB.AH_CANCEL_OBSERVE_TIMEOUT) or 10)
            pcall(timer.After, seconds, function()
                if attempt ~= pending then return end
                settleAttempt(BBB)
            end)
        else
            -- No clock to wait on is not a licence to claim success.
            settleAttempt(self)
        end
    end
    return true, outcome
end

--- Throw away every scrap of SESSION state the write half holds. What a `/reload`
--- does to it, published so a surface's own resets can be exercised without one.
function BBB:AHCancelResetSession()
    attempt, lastOutcome = nil, nil
    handoffs = {}
    disarmListWatch()
    return true
end
