-- AHCancel.lua — the cancel-scan lane (spec 03): the READ half (the player's own live
-- listings through the lane's own owned query, its three-state visit predicate, and the
-- rule arms that turn a listing plus a market into a verdict) and, under its own banner,
-- the WRITE half (the `cancel` family's revalidation, one protected call and its
-- observation window). The halves share this file because they share the owned read.
--
-- The lane asks for the owned list itself: on the modern house through
-- OwnedAuctions.lua's one gate-aware asker (BBB:OwnedAuctionsAsk), on the legacy house
-- with the owner query. It never edits OwnedAuctions.lua's registrations (AceEvent binds
-- one callback per (addon, event), so its list events live on a private frame). It
-- re-derives nothing the program decided: generation, search permission, cursor, action
-- block and search come from their owners.

local _, BBB = ...

-- ── Switches and bounds ─────────────────────────────────────────────────────

-- The lane's own kill switch. Default on and fail-visible: a switched-off lane refuses
-- with a word the surface has a sentence for, never silently.
BBB.AH_CANCEL_ENABLED = BBB.AH_CANCEL_ENABLED ~= false

-- How old an owned read may be when a cancel is revalidated against it. The write
-- half enforces it at confirm time, and meets it by reading the client's own list
-- again inside the click (`readOwnedNow`), which needs no query and is always 0 s old.
-- It bounds the CONFIRMATION only: a sweep starts from any read of this visit.
BBB.AH_OWNED_REVALIDATE_MAX_AGE = BBB.AH_OWNED_REVALIDATE_MAX_AGE or 2

-- How long the lane waits on an unanswered owned query before any caller may ask again:
-- the throttled-message system can drop an answer, and an unbounded wait would refuse
-- every read for the rest of the visit. On the modern house the asker still holds a
-- query of its own until its deadline, so asking again there sends nothing twice.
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
-- scans 18 items and says so. Where no visit budget binds (Retail and WoW Forever) the
-- run's own worklist is its bound.
BBB.AH_CANCEL_SCAN_MAX_SEARCHES = BBB.AH_CANCEL_SCAN_MAX_SEARCHES or 60

-- How long one item's market reading, taken on this visit, stands in for a new search:
-- the search is per item, so a second listing or a Rescan between cancels reuses it rather
-- than spending the visit's searches. The row still shows the reading's age.
BBB.AH_CANCEL_READING_REUSE = BBB.AH_CANCEL_READING_REUSE or 300

-- How long one of the sweep's searches may stand unanswered before the section says
-- the auction house is holding it. The modern gate reopens on a client event, and a
-- client that never sends it held the section on "checking the market" for as long as
-- the player waited; a healthy search answers in well under a second.
BBB.AH_CANCEL_SEARCH_STALL = BBB.AH_CANCEL_SEARCH_STALL or 10

-- THE PLAYER'S OWN CHECK STANDS ASIDE for the player (Retail and WoW Forever, standAside): how
-- long after a cancel press it sends nothing while another listing stands ready to cancel, and
-- the share of the coordinator's message window it never touches, one part in this many.
BBB.AH_CANCEL_CHECK_REST_SECONDS = BBB.AH_CANCEL_CHECK_REST_SECONDS or 5
BBB.AH_CANCEL_CHECK_FREE_SHARE = BBB.AH_CANCEL_CHECK_FREE_SHARE or 3

-- How many queue rows may carry a live market figure. Two: the row in flight and
-- the row next to confirm; on Retail and WoW Forever every proposal besides (applyLicence).
-- Declared with the shipped `or` idiom so the surface story that renders them consumes
-- this value rather than minting a second one.
BBB.AH_LOWEST_VISIBLE_ROWS = BBB.AH_LOWEST_VISIBLE_ROWS or 2

-- The four rule kinds, spec 02's closed set, published as an ARRAY because the
-- surfaces iterate it.
BBB.AH_CANCEL_RULE_KINDS = { "undercut", "below_min", "expiring", "all" }

-- What a swept row can say about itself. `propose` is the only one that reaches a
-- confirmation; the others are all the ways a listing is LEFT ALONE, and they
-- are distinct because a player acts on them differently. `left_alone` is the player's own
-- check's (pastVendor): the only cheaper listings bring less than a vendor pays.
BBB.AH_CANCEL_VERDICTS = {
    "propose", "top_listed", "within_threshold", "above_min", "not_expiring",
    "unavailable", "left_alone",
}

-- The words this lane answers with beyond the choke's and the cross-cutting rules'.
-- `complete` and `stopped` are terminal states rather than refusals, in the set because
-- `AHCancelScanState().reason` is one field.
BBB.AH_CANCEL_REFUSALS = {
    "adapter_disabled", "owned_unreadable", "owned_stale", "no_items",
    "visit_query", "coalesced", "in_flight", "budget_spent",
    "complete", "stopped",
    -- A re-read of one listing's market (AHCancelRecheck): the item's page allowance
    -- for this visit is spent, or the search ended with no reading.
    "item_pages_spent", "price_unread",
    -- Not emitted: the write half keeps the queue after a cancel (reconcileQueue). The
    -- surfaces still map it.
    "rescan_required",
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local ActionKit = BBB.ActionKit

local function callable(value)
    return type(value) == "function"
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    return pcall(fn, ...)
end

-- The frame clock, in the coordinator's idiom, and nil where the client publishes
-- neither. Nil rather than 0: a constant 0 would leave the coalescer suppressing every
-- read and tell the write half an hour-old read is fresh. Unstamped means "cannot say".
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

-- The server clock's whole second, or nil where the client answers none: the instant a
-- verdict's market was read, which a surface ages (unlike the frame clock, it is a date).
local function serverSecond(self)
    local ok, now = guarded(self.ServerNow, self)
    now = ok and tonumber(now) or nil
    if now == nil or now ~= now or now < 1 or now >= 2 ^ 53 then return nil end
    return math.floor(now)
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

-- A band on the wire's 1..4 scale, or nil where the row states none. Out of range is
-- clamped; no band stays nil rather than 1 = "Short", because this snapshot feeds the
-- `expiring` rule arm and a missing band would propose every unread row. The collector's
-- wire tuple keeps its own 1 (`OwnedAuctions.lua` clampBand): the wire has no unknown.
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
-- All per session, none in SavedVariables (§9.3 step 2: a margin at risk from last
-- visit's market is not a fact about this one). The resume point that survives a reload
-- is WorkflowPlan.lua's shared workflow cursor.
local eventFrame = nil
local ownedEventsArmed = nil
-- Which of the write half's two outcome events this client let us register, per event:
-- each registration stands or fails on its own, and a client with no `AUCTION_CANCELED`
-- can still be observed through the owned-list diff.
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
-- The bid before an unresolved event, and whether a query could predate it, by auction id.
local unreadBids = {}

-- The visit and the scan press, in one table (the chunk's local budget):
--   visit         a serial bumped at every AUCTION_HOUSE_SHOW and stamped on each stored
--                 read, so a sweep starts only from a read of the listings in front of
--                 the player;
--   pendingStart  the task a scan press asked for before such a read: the sweep starts
--                 when the read lands;
--   startRefusal  why the last press started nothing, for the section to say;
--   queryAt       when the owned query the lane waits on went out (the grace above);
--   readings      this visit's market reading per item and variant, reused while fresh;
--   cancelled     the cancels made on this visit, which the section's head counts;
--   serial        a count of stored owned reads, so a row built from an older read is
--                 found again in a newer one;
--   queueBuilds   how many times the queue was rebuilt (a harness observation);
--   focus         the owned-list index the surface's cancel press stands on, and
--   focusNext     the one it would hand on to (`BBB:AHCancelFocus`): the licence's pair;
--   ranked        the resolved entries in queue order, which the licence reads;
--   swept         the tasks a sweep already ran for on this visit: the player pressing
--                 again is a Rescan, which starts at the top (startScan);
--   cancelAt      when the visit's last cancel call was made (AHCancelSincePress);
--   leaving       the visit's cancelled auctions by number (AHCancelLeaving): when the press
--                 went out, true once the client named it;
--   searching     whether a search of the sweep's is out, a replaced run's included;
--   bids          each modern listing's bid at the lane's last read of the client's list, by
--                 auction id, and bidsEpoch the owned epoch then: with no update since, only
--                 the client's own events can have moved a bid from that read.
local lane = { visit = 0, pendingStart = nil, startRefusal = nil, queryAt = nil,
    readings = {}, cancelled = 0, serial = 0, queueBuilds = 0,
    focus = nil, focusNext = nil, ranked = {}, swept = {}, bids = {}, bidsEpoch = 0,
    leaving = {} }
-- Forward-declared: the owned read's completion event starts a pending sweep and
-- brings the queue into line with the list it read, and the sweep's starter and the
-- queue's reconciliation are defined with the sweep and the write half, below it.
local startScan, reconcileQueue

-- The three counters the write half's U3 guard reads (§9.3, the cancel path step 1): on
-- legacy an owner index is a position in a list the server rebuilds, so "no intervening
-- list update" must be stated, not hoped for. Bumped where each event happens (a
-- completed owned read, a browse-list refresh, a page request we issued); monotonic, so
-- two updates never read as none.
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
            -- A secret answer cannot tell; a plain nil is Classic's hidden frame.
            if ok and shown ~= nil and BBB.PlainValue(shown) == nil then return nil end
            if ok then return shown and true or false end
        end
    end
    return nil
end

-- Is an auction house open in front of the player? `true`, `false`, or nil for "cannot
-- tell", from four sources in order (a client may load no Scanner.lua): the scanner's
-- three-state read verbatim; else the collector's close through its fan-out; else this
-- lane's own AUCTION_HOUSE_CLOSED; and wherever those answered nil, Blizzard's frame.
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

-- The sort pin, in Scanner.lua's shape: `SortAuctionSetSort` sets the criteria the next
-- query carries, while `SortAuctionApplySort` would re-sort the frame the player reads
-- and is forbidden. It matters on the owner list, whose bulk rows are identical and which
-- the player can re-sort with no event. Honours `SCAN_PIN_SORT`; contained.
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
        -- When it ends, in ServerNow's seconds, where the client states seconds.
        endsAt = o.endsAt,
        saleStatus = (tonumber(o.saleStatus) == 1) and 1 or 0,
        link = o.link,
        -- The modern item key's suffix (an ItemNameDescription id), 0 or nil for none, and
        -- its item level: the version a gear listing is searched by (buildWorklist).
        itemSuffix = o.itemSuffix,
        itemLevel = o.itemLevel,
        -- A bid-only listing: the modern buyout is nilable and the legacy one reads 0.
        noBuyout = buyout <= 0 or nil,
        -- The modern cancel addresses a value rather than a row position, so the id is
        -- carried through the shared entry: an id re-read from a list that moved could
        -- name another auction. Absent on legacy, which cancels by index.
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
    -- Rows that name no item, or no quantity while unsold: none is a listing to store.
    local dropped = 0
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
        elseif not (itemId and itemId > 0) or status ~= 1 then
            dropped = dropped + 1
        end
    end
    -- Rows answered and none readable is a shape failure, never "nothing posted": a slice.
    return rows, nil, incomplete or (#rows == 0 and dropped > 0)
end

-- The modern owned list, through the reader every modern owned-list reader shares
-- (`OwnedAuctions.lua` ReadModernOwnedList: the indexed getters Blizzard's own Auctions
-- tab reads, a missing row inside the count making the read `incomplete`). Each row's
-- buyout is its STACK TOTAL, the figure `ownedEntry` and every reader of this snapshot
-- take (spec 02 §5.9 fact 1), while the modern client's `buyoutAmount` is a unit price
-- (`OwnedAuctions.lua` OwnedAuctionStackTotal).
local function readModernOwned()
    local cap = BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 500)
    local list, complete
    if callable(BBB.ReadModernOwnedList) then
        local ok, read, _, whole = pcall(BBB.ReadModernOwnedList, cap)
        if not ok or type(read) ~= "table" then return nil, "owned_unreadable" end
        list, complete = read, whole == true
    else
        local ns = _G.C_AuctionHouse
        if type(ns) ~= "table" or not callable(ns.GetOwnedAuctions) then
            return nil, "owned_unreadable"
        end
        local ok, read = pcall(ns.GetOwnedAuctions)
        if not ok or type(read) ~= "table" then return nil, "owned_unreadable" end
        list, complete = read, true
    end
    -- `dropped` as readLegacyOwned counts it.
    local rows, dropped = {}, 0
    local now = serverSecond(BBB)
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
                itemSuffix = tonumber(row.itemKey.itemSuffix),
                itemLevel = tonumber(row.itemKey.itemLevel),
                -- The collector's own derivation, seconds first, on the wire's 1..4
                -- scale (`OwnedAuctions.lua` OwnedAuctionTimeLeftBand), so the two
                -- readers agree and nothing downstream holds two scales. Looked up at
                -- call time; nil is a row that states no time left.
                band = callable(BBB.OwnedAuctionTimeLeftBand)
                    and BBB.OwnedAuctionTimeLeftBand(row) or nil,
                endsAt = callable(BBB.OwnedAuctionEndsAt)
                    and BBB.OwnedAuctionEndsAt(row, now) or nil,
                saleStatus = row.status,
                auctionId = row.auctionID })
        elseif not (itemId and itemId > 0) or tonumber(row.status) ~= 1 then
            dropped = dropped + 1
        end
    end
    return rows, nil, not complete or (#rows == 0 and dropped > 0)
end

-- Whether the lane's own wait on an owned query still stands: past AH_OWNED_QUERY_GRACE it
-- is a query the client dropped. Unstamped, it stands.
local function waitStanding(now)
    if not (ownedInFlight or visitQueryOutstanding) then return false end
    if now == nil or lane.queryAt == nil then return true end
    return now - lane.queryAt < math.max(0, tonumber(BBB.AH_OWNED_QUERY_GRACE) or 4)
end

-- The modern house's one owned-list asker (`OwnedAuctions.lua` OwnedAuctionsState), or
-- nil where none serves the modern house on this client.
local function modernAsker(self)
    if not callable(self.OwnedAuctionsAsk) then return nil end
    local ok, state = guarded(self.OwnedAuctionsState, self)
    if not ok or type(state) ~= "table" or state.arm ~= "modern" then return nil end
    return state
end

-- Ask the client for this character's own listings. Refuses rather than queues, and arms
-- no timer: on the modern house the asker re-asks a query that is lost or held by the
-- gate. `opts.force` skips only the coalescer: the visit-start deferral and the in-flight
-- guard keep one visit to one query. Answers whether a read started, and the refusal (a
-- `BBB.AH_CANCEL_REFUSALS` member or a choke word) where none did; `in_flight` is a read
-- already coming.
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
    -- A query standing unanswered past the grace was dropped, as far as this lane is
    -- concerned: whoever asks next asks again rather than waiting on an answer that is
    -- not coming, a section's activation as much as a press.
    if not waitStanding(now) then ownedInFlight, visitQueryOutstanding = false, false end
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
        local asker = modernAsker(self)
        if asker ~= nil then
            -- Read before asking: an ask on the wire, behind the gate or over the rolling
            -- window is the read this lane waits on, and keeps the reason it went out for.
            local said = "outstanding"
            if not (asker.parked or asker.outstanding or asker.deferred) then
                local ok, answer = guarded(self.OwnedAuctionsAsk, self, "cancel-lane")
                said = ok and answer or "unsupported"
            end
            if said == "closed" then return false, "house_closed" end
            if said ~= "sent" and said ~= "parked" and said ~= "outstanding"
                and said ~= "deferred" then
                return false, "adapter_unsupported"
            end
            ownedInFlight = true
            lane.queryAt = now
            if said ~= "sent" then return false, "in_flight" end
            pageEpoch = pageEpoch + 1
            return true, nil
        end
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

-- Whether a fresher read of the list is on its way, so the stored one may be behind: the
-- lane's own wait, or the asker's (a query on the wire, behind the gate or the window, the
-- ask that follows a post or a cancel, a confirming ask). The asker also bounds what the
-- client's own events named on every install, so a created auction this read lacks or a
-- cancelled one it still holds counts too.
-- Answers second whether that fresher read is asked for: false where the stored read only
-- lacks what the client's events named and nothing more is on its way, and where another
-- addon's run rests first. Third, where the stored read is behind by nothing else, whether it is
-- by an auction that sold before any read listed it.
local function ownedPending(self, rows)
    if waitStanding(frameClock()) then return true, true end
    local asker = modernAsker(self)
    if asker == nil then return false, false end
    if asker.parked or asker.outstanding or asker.deferred or asker.settling
        or asker.confirming then
        return true, true
    end
    local held = {}
    for _, row in ipairs(rows) do
        if row.auctionId ~= nil then held[row.auctionId] = true end
    end
    for id in pairs(type(asker.created) == "table" and asker.created or {}) do
        if not held[id] then return true, false end
    end
    for id in pairs(type(asker.cancelled) == "table" and asker.cancelled or {}) do
        if held[id] then return true, false end
    end
    return asker.resting == true, false, asker.soldUnread == true
end

-- Whether the client announced an auction since the last read that `rows` does not list
-- (the modern house's asker, `createdUnread`).
local function announcedUnread(self, rows)
    local asker = modernAsker(self)
    local unread = asker and asker.createdUnread
    if type(unread) ~= "table" then return false end
    local held = {}
    for _, row in ipairs(rows) do
        if row.auctionId ~= nil then held[row.auctionId] = true end
    end
    for id in pairs(unread) do
        if not held[id] then return true end
    end
    return false
end

--- What the lane last read, as a fresh per-call copy so no caller can reach the
--- lane's own table, or nil where nothing has been read this session. `current` says it
--- was read on this visit; `pending` that a fresher read is coming (ownedPending), and
--- `coming` whether one is asked for; `soldUnread` that an auction announced since sold before a
--- read listed it, so that an empty list does not say nothing is posted.
function BBB:AHOwnedSnapshot()
    if type(ownedSnapshot) ~= "table" then return nil end
    local rows = {}
    for index, row in ipairs(ownedSnapshot.rows) do
        local copy = {}
        for key, value in pairs(row) do copy[key] = value end
        rows[index] = copy
    end
    local pending, coming, soldUnread = ownedPending(self, ownedSnapshot.rows)
    return {
        at = ownedSnapshot.at,
        serial = ownedSnapshot.serial,
        visit = ownedSnapshot.visit,
        generation = ownedSnapshot.generation,
        rows = rows,
        truncated = ownedSnapshot.truncated,
        incomplete = ownedSnapshot.incomplete,
        current = ownedSnapshot.visit == lane.visit,
        pending = pending,
        coming = coming,
        soldUnread = soldUnread == true,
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

-- The bids a read of the client's list holds (lane.bids).
local function noteBids(rows)
    local bids = {}
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        if row.auctionId ~= nil then bids[row.auctionId] = row.bidCopper end
    end
    lane.bids, lane.bidsEpoch = bids, ownedEpoch
end

-- Keep one read of the player's own listings, stamped with the frame clock and the
-- visit it was taken in.
local function storeOwned(generation, rows, incomplete)
    local truncated = (generation == "modern" and not modernOwnedReady())
        or #rows >= BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 500)
    lane.serial = lane.serial + 1
    -- A sold row stays on the owner list until its mail arrives: money in the mail, not a
    -- listing.
    local listed = 0
    for _, row in ipairs(rows) do
        if row.saleStatus ~= 1 then listed = listed + 1 end
    end
    ownedSnapshot = {
        at = frameClock(),
        serial = lane.serial,
        visit = lane.visit,
        generation = generation,
        rows = rows,
        listed = listed,
        truncated = truncated and true or false,
        incomplete = incomplete and true or false,
    }
    noteBids(rows)
end

-- Read the list the client is holding again, with no query. The owner list a legacy
-- `CancelAuction(index)` indexes and the owned list a modern cancel's id names are the
-- client's own copy, so read inside the player's click it is the list the call acts on,
-- proven at age zero (`AH_OWNED_REVALIDATE_MAX_AGE`, met where it matters). Answers
-- whether a read was stored; a client that cannot read now, a modern set still
-- assembling, an empty slice, or an empty read of a shut frame stores nothing.
-- After a read the lane skipped (the client not yet calling its set full, or an empty
-- slice), one follow-up ask on the clock, so an idle visit spends the budget and reaches
-- its stored read without a player's click. One armed at a time, guarded by the visit,
-- and never more than the budget allows, since each follow-up's answer is a skip or a
-- store.
local function armSkipFollowUp(self)
    if lane.followUpArmed then return end
    local visit = lane.visit
    lane.followUpArmed = true
    local armed = BBB.ClientAfter(math.max(0, tonumber(BBB.AH_OWNED_DEBOUNCE) or 2), function()
        lane.followUpArmed = false
        if visit ~= lane.visit or self:AHVisitOpen() == false then return end
        pcall(self.AHOwnedRead, self, { force = true })
    end)
    if not armed then lane.followUpArmed = false end
end

local function readOwnedNow(self)
    local generation = generationOf(self)
    local rows, _, incomplete
    if generation == "legacy" then
        rows, _, incomplete = readLegacyOwned()
    elseif generation == "modern" then
        -- The same budget as the event path, spent here as well: a visit with no
        -- completion event would otherwise never spend it.
        if not modernOwnedReady()
            and ownedSkips < math.max(0, tonumber(BBB.AH_OWNED_PENDING_SKIP_MAX) or 3) then
            ownedSkips = ownedSkips + 1
            armSkipFollowUp(self)
            return false
        end
        rows, _, incomplete = readModernOwned()
    end
    if not rows then return false end
    if #rows == 0 and self:AHVisitOpen() == false then return false end
    if #rows == 0 and incomplete
        and ownedSkips < math.max(0, tonumber(BBB.AH_OWNED_PENDING_SKIP_MAX) or 3) then
        ownedSkips = ownedSkips + 1
        armSkipFollowUp(self)
        return false
    end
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
            armSkipFollowUp(self)
            -- Not kept, but read for its bids: a bid's event compares against them.
            noteBids((readModernOwned()))
            return
        end
    end
    local rows, _, incomplete
    if generation == "legacy" then
        rows, _, incomplete = readLegacyOwned()
    elseif generation == "modern" then
        rows, _, incomplete = readModernOwned()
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
    -- So is a zero-row read the reader declared a slice (every row inside the client's
    -- count still missing), up to the same budget: past it the empty slice is stored as
    -- what it is, so the visit has a read at all. A client that never calls its set full
    -- is past the budget here too, and its zero rows are stored.
    if #rows == 0 and incomplete
        and ownedSkips < math.max(0, tonumber(BBB.AH_OWNED_PENDING_SKIP_MAX) or 3) then
        ownedSkips = ownedSkips + 1
        ownedRefusals = ownedRefusals + 1
        armSkipFollowUp(self)
        return
    end
    -- Only a whole read ends the wait: one stored because the budget ran out leaves it
    -- spent for the rest of the visit (OnAHCancelShow starts the next).
    local complete = not incomplete and (generation ~= "modern" or modernOwnedReady())
    if complete then ownedSkips = 0 end
    storeOwned(generation, rows, incomplete)
    -- The local row cap can truncate a complete answer. A visible bid still
    -- counts if it rose, even when another window asked for the list.
    if generation == "modern" and complete then
        for id, mark in pairs(unreadBids) do
            local bid = lane.bids[id]
            if bid ~= nil then
                if mark.early then mark.early = nil
                elseif bid > mark.before then unreadBids[id] = nil end
            end
        end
    end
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

--- A bid on one of the player's listings (modern house). The client's list may take the bid at
--- this event or only when an owned query is answered (Blizzard's Auctions tab asks again here,
--- which fits either), and `GetCancelCost` follows that list. Where the list already holds a
--- bid other than the one the lane read, with no answer since that read, it moved at the event.
--- Otherwise a press waits for an answer that follows the event (check 4c).
function BBB:OnAHCancelBidReceived(_event, auctionId)
    local id = tonumber(auctionId)
    if id == nil or generationOf(self) ~= "modern" then return end
    local prior = unreadBids[id]
    local known = lane.bids[id]
    local before = math.max(known or 0, prior and prior.before or 0)
    local current = lane.bidsEpoch == ownedEpoch
    noteBids((readModernOwned()))
    local now = lane.bids[id]
    if current and known ~= nil and now ~= nil and now > before then
        unreadBids[id] = nil
        return
    end
    local asker = modernAsker(self)
    -- An outstanding query can show the previous bid. Two unread bids can straddle
    -- another window's query too, so a changed amount in that first answer is insufficient.
    local early = prior ~= nil or waitStanding(frameClock())
        or (asker ~= nil and asker.outstanding == true)
    unreadBids[id] = { before = before, early = early }
end

-- ── The rule arms ───────────────────────────────────────────────────────────

-- One listing against one rule, as a pure function of the numbers. `lowest` is the
-- own-listing-excluded minimum: including our own rows makes `lowest == own` and
-- suppresses every proposal, and flags one alt's listing against another's. `item` is
-- the task's own `items[]` entry, whose values override the rule's. Answers a
-- `BBB.AH_CANCEL_VERDICTS` member.
local function cancelVerdict(self, row, rule, item, lowest)
    if type(row) ~= "table" or type(rule) ~= "table" then return "unavailable" end
    local kind = rule.kind
    if kind == "all" then return "propose" end
    -- The two rules that read a buyout cannot judge a listing that states none.
    if row.noBuyout and (kind == "below_min" or kind == "undercut") then return "unavailable" end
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
        -- The threshold spares a deposit a cancel over an undercut too small to matter;
        -- the player's own rule sets it to zero on Retail and WoW Forever, where sellers
        -- repost on any undercut (localThreshold).
        local threshold = leafCopper(item and item.u) or leafCopper(rule.undercutCopper) or 0
        if (row.unitCopper - lowest) > threshold then return "propose" end
        return "within_threshold"
    end
    return "unavailable"
end

-- The identity tuple (§9.3, the cancel path step 1): six cells for one owned row plus the
-- link, which is what makes it an identity on legacy (a bulk poster's listings match on
-- the six alone), and the modern id where the client publishes one. Taken at sweep time
-- and compared again at revalidation; kept on the lane's resolved record and never
-- copied into the row model a surface renders.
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

-- The worklist: every owned row whose item AND variant appear in the task's `items[]`; a
-- suffixed key demands a link carrying the same suffix, and an unreadable link is
-- refused rather than matched by itemID. A sold row is not a listing (neither house
-- cancels it) and is left off. Links are read by Containers.lua's ParseItemLink, never a
-- pattern of its own (the suffix is the seventh payload field). Each work item carries
-- the suffix its search is asked with: the listing's own, else the key's.
--
-- On Retail and WoW Forever a gear listing is searched by its own version, which the item's
-- id alone does not address: answers the house suffix (WoW Forever, 0 for plain gear, as
-- Watch asks), the house key (Retail, where its level or suffix adds to the id, as the post
-- lane asks) and the tag its readings and page ledger are keyed by, or nil.
local function houseVersion(row)
    if row.auctionId == nil or not callable(BBB.GetGameVersion) then return nil end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and version == "forever" then
        local suffix = tonumber(row.itemSuffix) or 0
        if suffix > 0 then
            if not (callable(BBB.ItemSuffixBonus) and BBB:ItemSuffixBonus(row.itemId, suffix)) then
                return nil
            end
        else
            local kind = callable(BBB.ItemVersionKind) and BBB:ItemVersionKind(row.itemId) or nil
            if kind ~= "versions" and kind ~= "plain" then return nil end
            -- An item the house still addresses by its id alone is no equipment to it.
            if callable(BBB.AHSearchKeyVerdict) and BBB:AHSearchKeyVerdict(row.itemId) == "proceed" then
                return nil
            end
        end
        return suffix, nil, "s" .. suffix
    elseif ok and version == "retail" and callable(BBB.AHSearchHouseKey) then
        local key = BBB:AHSearchHouseKey({ itemID = row.itemId, itemLevel = row.itemLevel,
            itemSuffix = row.itemSuffix }, row.itemId)
        if key == nil or (key.itemLevel == 0 and key.itemSuffix == 0) then return nil end
        return nil, key, "k" .. key.itemLevel .. ":" .. key.itemSuffix
    end
    return nil
end

local function buildWorklist(action, rows)
    local wanted = {}
    for _, entry in ipairs(action.items or {}) do
        local id, suffix = parseItemKey(entry.k)
        if id then
            wanted[id] = wanted[id] or {}
            wanted[id][#wanted[id] + 1] = { entry = entry, suffix = suffix }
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
                local item = { row = row, item = candidate.entry, suffixId = suffixId }
                if suffixId == nil or suffixId == 0 then
                    item.houseSuffix, item.houseKey, item.version = houseVersion(row)
                end
                work[#work + 1] = item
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

-- The licence follows the press: at most `AH_LOWEST_VISIBLE_ROWS` rows carry a
-- market-derived figure (`lowestCopper`, `lowestAt`, `riskCopper`): the listing the
-- surface's press stands on and the one it would hand on to (`BBB:AHCancelFocus`), then
-- the queue's first ranks. On Retail and WoW Forever every proposal carries its own as
-- well, so no row called Undercut stands without the lowest it is undercut by; the rows
-- left alone keep the bound. Rewritten in place, so moving it is not a rebuild. Answers
-- whether any row's figures changed.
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
    if BBB.FIRST_OPEN == true then
        for position, entry in ipairs(ranked) do
            if (entry.verdict == "propose" or entry.verdict == "left_alone")
                and not chosen[position] then
                chosen[position] = true
                count = count + 1
            end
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

-- Whether the listing a resolved record was proven against carries a bid: cancelling it
-- costs a fee, and it may still sell at that bid.
local function carriesBid(entry)
    return type(entry.fingerprint) == "table" and copperOf(entry.fingerprint.bidCopper) > 0
end

-- THE PLAYER'S OWN CHECK LISTS EACH LISTING WHERE IT ARRIVED and moves none after (Retail and
-- WoW Forever): while it runs, the listings to cancel alone, each below those before it; at its
-- end the ones with a bid, then the rest. Answers the listed ones in that order.
local function arrived()
    local rows = {}
    local function take(test)
        for _, entry in ipairs(scan.resolved) do
            if entry.place == nil and test(entry) then
                scan.places = (scan.places or 0) + 1
                entry.place = scan.places
            end
        end
    end
    take(function(entry) return entry.verdict == "propose" and not carriesBid(entry) end)
    if not scan.running then
        take(function(entry) return entry.verdict == "propose" end)
        take(function() return true end)
    end
    for _, entry in ipairs(scan.resolved) do
        if entry.place ~= nil then rows[#rows + 1] = entry end
    end
    table.sort(rows, function(a, b) return a.place < b.place end)
    return rows
end

-- The queue, rebuilt from what the sweep has resolved: proposals first, each tier by
-- margin at risk descending. Only the licensed rows (applyLicence) carry a market-derived
-- figure, and proposals lead because the licence goes to "the row in flight and the row
-- next to confirm", and only a proposal is ever confirmed. On Retail and WoW Forever a
-- proposal with a bid follows the others: the surface never arms it by itself. The player's
-- own check there keeps its own order (arrived).
local function rebuildQueue()
    lane.queueBuilds = lane.queueBuilds + 1
    local rows = scan ~= nil and scan.yields == true and arrived() or nil
    if rows == nil then
        rows = {}
        for index, entry in ipairs(scan and scan.resolved or {}) do rows[index] = entry end
        local bidsLast = BBB.FIRST_OPEN == true
        table.sort(rows, function(a, b)
            local aProposes, bProposes = a.verdict == "propose", b.verdict == "propose"
            if aProposes ~= bProposes then return aProposes end
            if bidsLast and aProposes then
                local aBid, bBid = carriesBid(a), carriesBid(b)
                if aBid ~= bBid then return bBid end
            end
            if a.riskCopper ~= b.riskCopper then return a.riskCopper > b.riskCopper end
            return a.order < b.order
        end)
    end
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
            -- The bait setting the verdict was reached under (false: none), so a pane
            -- can tell a verdict another setting reached from its own.
            bait = entry.bait,
            -- What that reading's bait rule skipped (a count and a percent, no price), so a
            -- pane names the bait beside a verdict held past it.
            passed = entry.verdict ~= "unavailable" and entry.passed or nil,
            timeLeftBand = entry.timeLeftBand,
            endsAt = entry.endsAt,
            -- How many units others list under the listing's price, whether the house showed
            -- only part of them, and how many stand at that very price: counts, no money.
            cheaper = entry.cheaper,
            cheaperMore = entry.cheaperMore,
            tied = entry.tied,
            -- What a vendor pays for one, on a listing only cheaper ones a vendor outbids stand
            -- under (`left_alone`).
            vendorCopper = entry.vendorCopper,
            -- A legacy row the owner list no longer accounts for, after the player
            -- asked to check its new numbers: it is never pointed at another listing,
            -- so it cannot be armed until a Rescan finds it (AHCancelAcceptNumbers).
            moved = entry.moved and true or nil,
            -- The market behind this proposal is being read again (AHCancelRecheck):
            -- nothing cancels on it until the answer re-derives the verdict.
            rechecking = entry.rechecking and true or nil,
            -- The listing's own auction (modern), so a pane joins a verdict to its listing
            -- and never to a sibling alike in every other cell.
            auctionId = entry.auctionId,
            -- When the market reading behind the verdict was taken (serverSecond): an
            -- instant, not a figure, so it rides on every row.
            checkedAt = entry.verdict ~= "unavailable" and entry.checkedAt or nil,
            -- The version the listing is (WoW Forever's house suffix), so a pane's hover
            -- shows that version and not the base item.
            houseSuffix = entry.houseSuffix,
            -- The listing carries a bid (no figure): a pane leaves it out of what it
            -- proposes until the player picks it.
            bid = carriesBid(entry) or nil,
        }
        queue[index] = model
    end
    lane.ranked = rows
    applyLicence()
    -- The tab's number counts by this record, and an answer can land with the section out of view.
    if callable(BBB.UndercutsChanged) then BBB:UndercutsChanged() end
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

-- The search rule's refusal in the lane's own word: it answers `throttled` for the
-- market sweep and a spent budget alike. The first passes by itself (or by the player's
-- pause), so the section must not tell the player to reopen the house over it; the
-- second passes only by reopening it, so the section must say that.
local function ruleRefusal(self, why)
    if callable(self.AHSweepHold) and (self:AHSweepHold()) == true then
        return "scan_running"
    end
    if (why == nil or why == "throttled") and callable(self.WorkflowSearchBudget) then
        local ok, _, _, remaining = pcall(self.WorkflowSearchBudget, self)
        if ok and remaining == 0 then return "budget_spent" end
    end
    return why or "throttled"
end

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

-- The bait setting a reading's lowest was judged under (BaitListing.lua): a reading
-- judged under another stands in for no search.
local function baitSetting()
    if not callable(BBB.BaitPercent) then return false end
    local ok, percent = pcall(BBB.BaitPercent, BBB)
    return ok and percent or false
end

-- Whether the client has loaded an item: until it has, it cannot say what a vendor pays for one.
local function itemLoaded(itemId)
    local items = _G.C_Item
    local ok, held = guarded(type(items) == "table" and items.IsItemDataCachedByID or nil, itemId)
    return ok and BBB.PlainValue(held) == true
end

-- A CHEAPER LISTING THAT BRINGS LESS THAN A VENDOR PAYS is one our own Post never follows, so
-- the player's own check on Retail and WoW Forever judges a listing against the first step at or
-- over the least price that nets what a vendor pays (AHPost.lua AHPostVendorFloor). Answers that
-- step's price (nil where nobody holds one) and the first such price whose owner the client
-- named, with what a vendor pays and the units passed; nil where the rule passes nothing. Second,
-- what is not known, so that nobody can say what the listing is undercut by: "item", what a vendor
-- pays, until the client has loaded the item (AHCancelItemLoaded), or "steps", the prices past
-- those a vendor outbids.
local function pastVendor(self, row, reading)
    local lowest, steps = reading.lowest, reading.steps
    if scan == nil or scan.yields ~= true or lowest == nil or row.noBuyout
        or row.unitCopper <= lowest or not callable(self.VendorSellValue)
        or not callable(self.AHPostVendorFloor) then
        return nil
    end
    local okPays, pays = pcall(self.VendorSellValue, self, row.itemId, row.link)
    if not okPays or (pays == nil and not itemLoaded(row.itemId)) then return nil, "item" end
    local okFloor, floor = pcall(self.AHPostVendorFloor, self, pays)
    if not okFloor then return nil, "item" end
    if floor == nil or lowest >= floor then return nil end
    if steps == nil then return nil, "steps" end
    local past = { vendor = pays, under = lowest, units = 0 }
    for _, step in ipairs(steps) do
        if step.unit < floor then
            if step.unit >= lowest then past.units = past.units + step.units end
        else
            past.lowest = past.lowest or step.unit
            if not step.unread then past.known = step.unit break end
        end
    end
    if past.lowest == nil and steps.more then return nil, "steps" end
    return past
end

-- One listing over one reading: the verdict, the lowest it was reached by and what the vendor rule
-- passed, or what it did not know. A proposal only a cold row makes is not made: an uncached owner
-- may be this account's own alt (spec 03 `owner_unknown`), so the listing reads "could not be
-- checked". Nor is one a vendor may outbid.
local function judge(self, row, item, reading)
    local lowest, known = reading.lowest, reading.known
    local past, unknown = pastVendor(self, row, reading)
    if past ~= nil then lowest, known = past.lowest, past.known end
    local verdict = cancelVerdict(self, row, scan.rule, item, lowest)
    if verdict == "propose" and (unknown ~= nil or (known ~= lowest
        and cancelVerdict(self, row, scan.rule, item, known) ~= "propose")) then
        verdict = "unavailable"
    end
    if past ~= nil and verdict == "top_listed" then verdict = "left_alone" end
    return verdict, lowest, past, unknown
end

-- How many units others list under `own` from the price it was judged by up (what was passed is
-- not counted), whether the house showed only part of them, and how many stand at `own` itself.
local function counted(steps, own, from)
    if steps == nil or from == nil or own <= 0 then return nil, nil, nil end
    local cheaper, tied = 0, nil
    for _, step in ipairs(steps) do
        if step.unit >= own then
            if step.unit == own then tied = step.units end
            break
        end
        if step.unit >= from then cheaper = cheaper + step.units end
    end
    local more = steps.more == true and steps.reach < own
    return cheaper > 0 and cheaper or nil, cheaper > 0 and more or nil, tied
end

-- What `reading` says of the listing `row` is, written on its record: its verdict and every
-- figure the row shows beside it. No reading is a listing that could not be checked.
local function applyReading(self, entry, row, reading)
    local verdict, lowest, past, unknown = "unavailable", nil, nil, nil
    if reading ~= nil then verdict, lowest, past, unknown = judge(self, row, entry.item, reading) end
    entry.verdict, entry.reading, entry.vendorUnread = verdict, reading, unknown == "item" or nil
    entry.unchecked = reading == nil or nil
    entry.lowestCopper = lowest
    entry.lowestAt = reading and reading.at or nil
    -- The bait setting the lowest was judged under (readingStale), which this one may not be.
    entry.bait = reading and reading.bait
    entry.passed = reading and reading.passed or nil
    entry.vendorCopper = nil
    if verdict == "left_alone" then
        entry.lowestCopper, entry.vendorCopper = past.under, past.vendor
    elseif past ~= nil and lowest ~= nil and past.units > 0 then
        entry.passed = { units = past.units,
            percent = math.min(99, math.floor((lowest - past.under) * 100 / lowest + 0.5)) }
    end
    entry.riskCopper = riskOf(row, lowest)
    -- Only the undercut rule's verdict is decided by the market reading.
    entry.checkedAt = reading and type(scan.rule) == "table" and scan.rule.kind == "undercut"
        and reading.checkedAt or nil
    entry.cheaper, entry.cheaperMore, entry.tied = nil, nil, nil
    if reading ~= nil and reading.steps ~= nil and verdict ~= "unavailable" then
        entry.cheaper, entry.cheaperMore, entry.tied = counted(reading.steps, row.unitCopper,
            entry.lowestCopper)
    end
end

-- One resolved item: the search's answer (`reading`, nil for a listing that could not be
-- checked) turned into a verdict and a risk. `batch` marks a listing resolved inside a run of
-- this visit's readings, whose queue build waits for the run's end.
local function resolveItem(self, work, reading, batch)
    local entry = {
        taskUid = scan.taskUid,
        itemId = work.row.itemId,
        -- The row's key in this run: its place in the read the run began with, and a number of the
        -- run's own for an auction that joined it since (AHCancelScanTakeNew).
        index = work.number or work.row.index,
        count = work.row.count,
        ownUnitCopper = work.row.unitCopper,
        timeLeftBand = work.row.timeLeftBand,
        endsAt = work.row.endsAt,
        ruleKind = type(scan.rule) == "table" and scan.rule.kind or nil,
        order = #scan.resolved + 1,
        fingerprint = fingerprintOf(work.row),
        auctionId = work.row.auctionId,
        -- WHERE THE LISTING STANDS NOW on the legacy owner list, the one address
        -- `CancelAuction` takes. `index` stays the row's key in the queue (a selection,
        -- a skip and a press name it); this moves when the list moves under it
        -- (reconcileQueue). Unused on the modern house, where the auction id addresses.
        ownerIndex = work.row.index,
        -- What the verdict was reached from, kept with the reading (applyReading) so "Check the
        -- new numbers" can reach it again over the listing's new cells (AHCancelAcceptNumbers):
        -- the task's own item entry.
        item = work.item,
        -- The VARIANT of the listing, carried rather than re-parsed: the worklist read
        -- it off the listing's own link (the key's where the link names none).
        variant = work.suffixId,
        -- The version its market is searched by (houseVersion), for a re-read.
        houseSuffix = work.houseSuffix,
        houseKey = work.houseKey,
        version = work.version,
        noBuyout = work.row.noBuyout,
    }
    applyReading(self, entry, work.row, reading)
    scan.resolved[#scan.resolved + 1] = entry
    if entry.verdict == "propose" then scan.proposed = scan.proposed + 1 end
    if entry.verdict == "unavailable" then scan.unavailable = scan.unavailable + 1 end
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
local function readingKeyOf(itemId, suffixId, version)
    local key = tostring(itemId) .. ":" .. tostring(suffixId or 0)
    if version ~= nil then key = key .. ":" .. version end
    return key
end

local function readingKey(work)
    return readingKeyOf(work.row.itemId, work.suffixId, work.version)
end

local function freshReading(work)
    local reading = lane.readings[readingKey(work)]
    if type(reading) ~= "table" or reading.visit ~= lane.visit then return nil end
    if reading.bait ~= baitSetting() then return nil end
    local now = frameClock()
    if now == nil or reading.at == nil then return nil end
    local age = now - reading.at
    -- Zero switches the reuse off: every listing is searched.
    local bound = math.max(0, tonumber(BBB.AH_CANCEL_READING_REUSE) or 300)
    if bound <= 0 or age < 0 or age > bound then return nil end
    return reading
end

-- A reading taken now: `{ lowest, known, passed, steps }` (lowestOf, stepsOf; none of them for
-- "nobody else is selling"), stamped, and kept under `key` for the visit where the client has a
-- clock to age it by.
local function takeReading(self, key, reading)
    reading.at, reading.checkedAt = frameClock(), serverSecond(self)
    reading.visit, reading.bait = lane.visit, baitSetting()
    if reading.at ~= nil then lane.readings[key] = reading end
    return reading
end

-- One listing's per-unit price, or nil for one that states no usable figure.
local function unitOf(row)
    if type(row) ~= "table" then return nil end
    local count = countOf(row.count) or 0
    local buyout = countOf(row.buyoutCopper)
    if count <= 0 or buyout == nil then return nil end
    return math.floor(buyout / count)
end

-- What a reading passed under the bait rule, for the surfaces to say beside a lowest held
-- past it: how many units it skipped and how far under that price they stand. A count and
-- a percent, never a price. nil where it passed none.
local function passedNote(bait)
    if type(bait) ~= "table" then return nil end
    local units, percent = tonumber(bait.farUnits or bait.units), tonumber(bait.percent)
    if units == nil or percent == nil then return nil end
    return { units = units, percent = percent }
end

-- The per-unit minimum of the competing listings the search returned, and the lowest
-- of those whose owner the client named. `rows` is already own-excluded,
-- bid-only-excluded and ranked by unit price, so the head IS the minimum and the first
-- row with its owner read is the named minimum; nothing here re-ranks them. A row with
-- `hasAllInfo` false (the legacy read's cold row) is the one the exclusion could not
-- judge (resolveItem). Third, what a bait the minimum was held past skipped (passedNote).
local function lowestOf(result)
    if type(result) ~= "table" or type(result.rows) ~= "table" then return nil, nil end
    local lowest = unitOf(result.rows[1])
    if lowest == nil then return nil, nil end
    -- A bait under the market undercuts nobody (BaitListing.lua, Retail and WoW Forever):
    -- the first price past it is the lowest a listing is held against.
    if callable(BBB.BaitOfSearchResult) then
        local ok, bait = pcall(BBB.BaitOfSearchResult, BBB, result)
        local wall = ok and type(bait) == "table" and tonumber(bait.wallCopper) or nil
        if wall ~= nil and wall > lowest then
            local note = passedNote(bait)
            if not bait.wallUnread then return wall, wall, note end
            -- That price stands on a tier whose owner went unread: the named lowest is
            -- the first listing at or over it whose owner the client named.
            for _, row in ipairs(result.rows) do
                local unit = type(row) == "table" and row.hasAllInfo ~= false and unitOf(row)
                    or nil
                if unit ~= nil and unit >= wall then return wall, unit, note end
            end
            return wall, nil, note
        end
        -- Past a run of cheap units nobody but the player sells near their price
        -- (BBB.BaitSoleVerdict): a listing is held against the first price another seller
        -- holds past the run, and against nothing where nobody does.
        local okSole, sole = false, nil
        if wall == nil and callable(BBB.BaitSoleOfSearchResult) then
            okSole, sole = pcall(BBB.BaitSoleOfSearchResult, BBB, result)
        end
        if okSole and type(sole) == "table" then
            local past, note = tonumber(sole.nextCopper), passedNote(sole)
            if past == nil then return nil, nil, note end
            for _, row in ipairs(result.rows) do
                local unit = type(row) == "table" and row.hasAllInfo ~= false and unitOf(row)
                    or nil
                if unit ~= nil and unit >= past then return past, unit, note end
            end
            return past, nil, note
        end
    end
    for _, row in ipairs(result.rows) do
        if type(row) == "table" and row.hasAllInfo ~= false then
            local unit = unitOf(row)
            if unit ~= nil then return lowest, unit end
        end
    end
    return lowest, nil
end

-- The price steps other sellers hold, cheapest first (BaitListing.lua BaitLevelsOfSearchResult:
-- `{ unit, units, unread }`), `more` where the house showed only part of its listings: what the
-- player's own check counts and passes on Retail and WoW Forever. nil elsewhere, and for an
-- answer that does not hold the cheapest listings. Past STEPS_MAX prices the rest is `more`.
-- `reach` is the dearest price read, the player's own included: every price under it was read.
local STEPS_MAX = 200

local function stepsOf(result)
    if BBB.FIRST_OPEN ~= true or not callable(BBB.BaitLevelsOfSearchResult) then return nil end
    local ok, steps = pcall(BBB.BaitLevelsOfSearchResult, BBB, result)
    if not ok or type(steps) ~= "table" then return nil end
    local cut = #steps > STEPS_MAX
    steps.more = result.whole ~= true or cut or nil
    for index = #steps, STEPS_MAX + 1, -1 do steps[index] = nil end
    local last, own = steps[#steps], steps.own and steps.own[#steps.own]
    steps.reach = last and last.unit or 0
    if own and not cut then steps.reach = math.max(steps.reach, own.unit) end
    return steps
end

-- What one search answer says of the market, as takeReading stores it.
local function answerOf(result)
    local lowest, known, passed = lowestOf(result)
    return { lowest = lowest, known = known, passed = passed, steps = stepsOf(result) }
end

-- A version's answer whose every row was set aside, another version's or unread: the house
-- answered, and not with nothing, so it is no "nobody else is selling" (AHPost.lua
-- AHPostSnapshotVerdict reads its own the same way).
local function setAsideOnly(result)
    if type(result) ~= "table" then return false end
    -- The rows as read: a lowest the bait rule answers as nobody else's is still an answer.
    if type(result.rows) == "table" and unitOf(result.rows[1]) ~= nil then return false end
    return (tonumber(result.versionDropped) or 0) + (tonumber(result.versionUnread) or 0) > 0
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

-- The client's own gate, shut behind the sweep's own search, is a wait: the legacy
-- `CanSendAuctionQuery()` stays shut briefly after every query, so the next listing is
-- asked again at the coordinator's interval rather than refused as "could not be
-- checked". Bounded by `AHC_RESPONSE_TIMEOUT`: a gate still shut past it is somebody
-- else's traffic, and the sweep stops `throttled` with the cursor on that listing.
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

-- WHY THE PLAYER'S OWN CHECK SENDS NO SEARCH NOW (`scan.yields`), asked before each one, and how
-- soon to look again (nil: on the surface's next call, AHCancelScanAdvance): its section is out of
-- sight or its press is the player's now (CancelScanHoldsCheck), a fight, another addon posting or
-- cancelling, the addon's own market scan, somebody else's search or message out, or only the
-- message window's last share left, which is the player's own presses'. Nil where nothing holds it.
local function standAside(self)
    if callable(self.CancelScanHoldsCheck) then
        local ok, why, wait = pcall(self.CancelScanHoldsCheck, self)
        if ok and why ~= nil then return why, wait end
    end
    if ActionKit.inCombat("open") then return "combat", 1 end
    local asker = modernAsker(self)
    if asker ~= nil and asker.foreignRun == true then return "foreign", 1 end
    if callable(self.AHSweepHold) and (self:AHSweepHold()) == true then return "scan", 1 end
    local gateOk, open = guarded(self.AHPostGateOpen, self)
    local shut = gateOk and open == false
    -- The house shuts its gate while it owes our own market scan its answer: the scan is named.
    -- A request the house never answers leaves the gate open, and holds nothing.
    if shut then
        local houseOk, house = guarded(self.ReplicateScanState, self)
        if houseOk and type(house) == "table" and house.requested == true and house.read ~= true then
            return "scan", 1
        end
    end
    -- A search of this lane's own, left out by the check this one replaced, gives way itself.
    if not lane.searching then
        local searchOk, search = guarded(self.AHSearchState, self)
        if searchOk and type(search) == "table" and search.active == true then return "search", 0.5 end
        local requestOk, request = guarded(self.AHActiveRequest, self)
        if requestOk and request ~= nil then return "search", 0.5 end
    end
    if shut then return "gate", gateRecheckSeconds() end
    local callsOk, calls = guarded(self.AHModernWindowAllowance, self)
    local share = math.max(1, tonumber(BBB.AH_CANCEL_CHECK_FREE_SHARE) or 3)
    local spentOk, spent = guarded(self.AHModernWindowSpend, self)
    if callsOk and spentOk and spent >= calls - math.floor(calls / share) then return "window", 1 end
    return nil
end

-- The check waits, its next listing unread: looked at again after `wait` seconds, one timer at a
-- time, which sends a search or nothing and never touches a listing.
local function holdCheck(self, run, why, wait)
    run.held = why
    run.gateSince = why == "gate" and (run.gateSince or frameClock()) or nil
    if wait == nil or run.holdToken ~= nil then return end
    local token = {}
    run.holdToken = token
    local armed = BBB.ClientAfter(wait, function()
        if run.holdToken ~= token then return end
        run.holdToken = nil
        -- A run that ended or moved with no client event behind it is drawn here.
        if self:AHCancelScanAdvance() and callable(self.CancelScanRefresh) then
            pcall(self.CancelScanRefresh, self)
        end
    end)
    if not armed then run.holdToken = nil end
end

-- WHAT THE HELD PRICES ALREADY CALL UNDERCUT IS READ FIRST, most gold at stake first, then the
-- rest as the list holds them; listings one search answers for stay together. From `from` on, so
-- prices that land mid-run order what is left. Judged over the list as last read, by auction
-- number: a run's older rows are that list's no more.
local function orderWork(self, run, from)
    local stakes = nil
    if callable(self.UndercutStakes) and type(ownedSnapshot) == "table" then
        local ok, answer = pcall(self.UndercutStakes, self, ownedSnapshot.rows)
        stakes = ok and type(answer) == "table" and answer or nil
    end
    run.known = nil
    if stakes == nil then return end
    local groups, byKey = {}, {}
    for position = from, #run.work do
        local work = run.work[position]
        local key = readingKey(work)
        local group = byKey[key]
        if group == nil then
            group = { at = position, stake = 0 }
            byKey[key], groups[#groups + 1] = group, group
        end
        group[#group + 1] = work
        group.stake = group.stake + (tonumber(stakes[work.row.auctionId]) or 0)
    end
    table.sort(groups, function(a, b)
        if a.stake ~= b.stake then return a.stake > b.stake end
        return a.at < b.at
    end)
    local position = from
    for _, group in ipairs(groups) do
        for _, work in ipairs(group) do
            run.work[position] = work
            if group.stake > 0 then run.known = position end
            position = position + 1
        end
    end
end

-- The words of a search that lost its turn: the check asks for the same listing again.
local LOST_TURN = { combat = true, throttled = true }

-- One step of the sweep: the listings this visit's readings resolve, then one search.
-- Answers true, and the next step's `chained`, where the step's listing was resolved
-- before it returned and the next step is the caller's to take.
local function sweepStep(self, chained)
    if not scan or not scan.running then return false end
    local run = scan
    -- An item this visit already read, recently enough, is resolved from that reading
    -- with no search (a second listing of the item, or a Rescan between cancels). A run of
    -- such listings is resolved in one pass and the queue built once after it.
    local work
    local reused = false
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
        resolveItem(self, work, reading, true)
        reused = true
        scan.index = scan.index + 1
    end
    if reused then
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
        settleBatch(self, work ~= nil)
    end
    if work == nil then
        -- Swept through. The cursor records the ceiling, and the next visit starts a new
        -- pass at the head (startScan).
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, #scan.work + 1)
        return stopScan(self, "complete")
    end
    if run.yields then
        local why, wait = standAside(self)
        if why ~= nil then
            holdCheck(self, run, why, wait)
            return false
        end
        run.held, run.gateSince = nil, nil
    end
    -- A listing the search refuses by its identity (a version it cannot tell apart) sends
    -- nothing, so it spends none of the run's searches: that refusal decides it (onDone).
    local identityOk, addressable = guarded(self.AHSearchIdentityRefusal, self, {
        itemId = work.row.itemId, suffixId = work.suffixId,
        houseSuffix = work.houseSuffix, houseKey = work.houseKey,
    })
    local billed = not identityOk or addressable ~= false
    if billed and scan.searched >= scan.ceiling then
        return stopScan(self, "budget_spent", "throttled")
    end
    -- The shared rule, consulted before EVERY targeted search rather than once per
    -- run: a sweep can start while the budget has room and reach its end after
    -- another lane has spent it.
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed then return stopScan(self, ruleRefusal(self, why), "throttled") end
    -- Each listing's item walks its own page allowance: the search keeps a per-visit page
    -- ledger (`AHC_MAX_TOTAL_PAGES`) under the identity it is asked with, so one shared
    -- identity would exhaust it and read later items as an empty market. An item whose
    -- own allowance is spent is not searched: it reads "could not be checked". Where the
    -- ledger bounds one search's walk (`ledgerPerSearch`) a fresh search owes it nothing.
    local pageIdentity = tostring(scan.taskUid) .. "|" .. readingKey(work)
    local stateOk, searchState = guarded(self.AHSearchState, self)
    if stateOk and type(searchState) == "table" and type(searchState.pagesByTask) == "table"
        and searchState.ledgerPerSearch ~= true
        and (tonumber(searchState.pagesByTask[pageIdentity]) or 0)
            >= (tonumber(searchState.maxTotalPages) or math.huge) then
        resolveItem(self, work, nil)
        scan.index = scan.index + 1
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
        return true, chained
    end
    if billed then
        scan.searched = scan.searched + 1
        -- When this search went out, and which one it is, so the section can tell a
        -- search the game is holding from the sweep at work (BBB.AH_CANCEL_SEARCH_STALL).
        scan.searchAt = frameClock()
        lane.searches = (lane.searches or 0) + 1
        scan.searchSerial = lane.searches
    end
    -- ONE RESOLUTION PER ITEM, and the flag is what enforces it. `BBB:AHSearch`
    -- calls `onDone` SYNCHRONOUSLY on a refusal and then also answers false, so the
    -- refusal path would otherwise be taken twice — once inside the callback, once
    -- by the caller reading the return — and the row would be counted, queued and
    -- cursor-advanced twice for one search.
    local handled, asking, answered = false, true, false
    -- The client loads the item meanwhile: what a vendor pays is known by the answer (pastVendor).
    if run.yields and callable(self.VendorSellValue) then
        pcall(self.VendorSellValue, self, work.row.itemId, work.row.link)
    end
    lane.searching = true
    local started = self:AHSearch({
        itemId = work.row.itemId,
        -- The listing's variant goes with its id, so the search's one identity rule
        -- runs for a cancel too: a base-name read of a suffixed listing compares it
        -- with every version of the item, or on the legacy house with none at all.
        suffixId = work.suffixId,
        houseSuffix = work.houseSuffix,
        houseKey = work.houseKey,
        qty = work.row.count,
        -- P0b, the band for a run the player started: a "Buy next" or a post
        -- confirmation preempts it, while P1's refresh floor (`AHC_REFRESH_MIN`) would
        -- refuse every listing after the first. AHPost's build walks at P0b likewise.
        band = "P0b",
        family = "cancel",
        taskUid = scan.taskUid,
        pageIdentity = pageIdentity,
        runToken = scan.runToken,
        onDone = function(ok, result, reason)
            if handled then return end
            handled = true
            lane.searching = false
            -- The answer is the asking run's alone: once that run is stopped or replaced (a
            -- Rescan while this search was out), it touches no run.
            if scan ~= run or not run.running then return end
            run.searchAt = nil
            -- The player's own check gives its turn to whatever took it and goes on by itself.
            if not ok and run.yields and reason ~= "ah_closed" and self:AHVisitOpen() ~= false
                and (LOST_TURN[reason] or (callable(self.AHSearchPreempted)
                    and self:AHSearchPreempted(reason))) then
                run.searched = math.max(0, run.searched - 1)
                return holdCheck(self, run, "search", 0.5)
            end
            -- A search that lost its slot (a purchase, a post, the player's own focus)
            -- read nothing, so its listing is neither checked nor "could not be
            -- checked": the sweep YIELDS, with the item unresolved and the cursor on
            -- it, and the next scan resumes there. Searching on from inside this
            -- callback would take the slot straight back from the search that took it.
            if not ok and callable(self.AHSearchPreempted)
                and self:AHSearchPreempted(reason) then
                return stopScan(self, reason)
            end
            -- The same for a search the end of the visit cut short (the coordinator's
            -- `ah_closed`, or a visit this lane reads as over): the sweep stops rather
            -- than read every remaining listing "could not be checked". The
            -- coordinator's word counts too, since Blizzard's frame can still show while
            -- the close event is dispatched.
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
            if ok and work.version ~= nil and setAsideOnly(result) then
                resolveItem(self, work, nil)
            elseif ok then
                resolveItem(self, work, takeReading(self, readingKey(work), answerOf(result)))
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
                    resolveItem(self, work, takeReading(self, readingKey(work), {}))
                elseif reason == "item_key_ambiguous" and not undercut then
                    resolveItem(self, work, { at = frameClock() })
                else
                    resolveItem(self, work, nil)
                end
            end
            scan.index = scan.index + 1
            pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
            -- An answer inside the call that asked (a refusal before any client call, a
            -- cached answer) leaves the next listing to sweepNext's loop: taking it from
            -- here nests a call a listing, past PUC Lua's C-call limit on a long run.
            if asking then
                answered = true
            else
                sweepNext(self, true)
            end
        end,
    })
    asking = false
    if answered then return true, true end
    if not started and not handled then
        handled = true
        lane.searching = false
        if scan ~= run or not run.running then return false end
        run.searchAt = nil
        resolveItem(self, work, nil)
        scan.index = scan.index + 1
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
        return true, true
    end
    return false
end

-- `chained` is true when this step follows one of the run's own resolved items, and
-- false for the first search of a run: a gate already shut when the player starts the
-- scan is the contention spec 03 §9.2 step 3a reads as `unavailable`, while a gate
-- shut between two of the sweep's own searches is that sweep's own round trip.
sweepNext = function(self, chained)
    local run, again = scan, true
    while again and scan == run do
        again, chained = sweepStep(self, chained)
    end
end

-- ── The local cancel source ─────────────────────────────────────────────────
--
-- A player with no cancel task (task sync off, or no plan) still has listings to check,
-- so the lane carries ONE local task, `local:cancel`: no plan accessor resolves it, it
-- writes no receipt and moves no workflow cursor. Its operation is the player's own
-- posting rules (AHPost.lua `AuctioningDefaults`): every listed item, under the
-- `undercut` rule at localThreshold's threshold. It reaches the sweep and the
-- confirmation through `BBB:LocalActionTask`; a plan's own cancel tasks come first.
BBB.AH_CANCEL_LOCAL_UID = "local:cancel"

local function isLocalCancel(taskUid)
    return taskUid == BBB.AH_CANCEL_LOCAL_UID
end

-- The threshold the local operation proposes past: none on Retail and WoW Forever, where
-- sellers cancel and repost over any cheaper listing; elsewhere the player's own undercut,
-- on the grain this house posts (a whole silver where it takes no copper), or none.
local function localThreshold(self)
    if callable(self.GetGameVersion) then
        local vOk, version = pcall(self.GetGameVersion, self)
        if vOk and (version == "retail" or version == "forever") then return 0 end
    end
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
-- every listed item (a sold row is not a listing), at most the wire's two hundred. Nil
-- and the word where there is nothing to scan. No clock, no block: the threshold's legend
-- entry is stamped with when the rules were read and `LocalActionTask` has no freshness
-- gate to catch an invented epoch, so a client that cannot say the time gets the arm
-- registry's `no_clock` refusal.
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

-- Start a cancel sweep for one `cancel_scan` task. Every refusal is a word: the lane's
-- kill switch, then the eligibility choke (`wrong_character`, `wrong_realm`,
-- `house_closed`, `adapter_unsupported`), then the shared targeted-search rule. Answers
-- whether a sweep started, and the refusal word where none did.
--
-- The sweep needs a read of this visit, not a two-second-old one: the cancel itself
-- proves its listing inside the click (`AHCancelConfirm`). With no read of this visit the
-- press is held, not refused: the read is asked for, the lane reports `owned_stale` ("the
-- scan starts when the list arrives"), and the completion event starts the sweep.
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
    -- An auction the client announced since the read was taken is missing from it (a
    -- posting run's rest holds that read back, OwnedAuctions.lua): the press waits for the
    -- next read, once.
    if not chained and announcedUnread(self, snapshot.rows) then
        return awaitOwnedList(self, taskUid)
    end

    local work = buildWorklist(action, snapshot.rows)
    if #work == 0 then
        refuseStart("no_items")
        -- The player's own check with nothing listed was refused nothing.
        if isLocalCancel(taskUid) and BBB.FIRST_OPEN == true then lane.startRefusal = nil end
        return false, "no_items"
    end

    -- The resume point, CONSUMED at a visit's first sweep. Two hundred items against a
    -- sixty-search visit cannot finish in one visit, and without a resume point items
    -- past the budget are unreachable forever. A press after a sweep of this visit is
    -- the player's Rescan and starts at the top: the cursor counts positions in a
    -- worklist each read rebuilds, so a listing posted since puts it inside the list.
    -- A cursor past the end (a worklist swept through, or shorter now) starts a new pass at
    -- the head, and the cursor comes back down with it, on a Rescan too.
    local cursorOk, cursor = guarded(self.WorkflowScanCursor, self, taskUid)
    local start = (cursorOk and countOf(cursor)) or 1
    local restart = start > #work
    if start < 1 or start > #work or lane.swept[taskUid] ~= nil then start = 1 end

    -- The shared search rule refuses a press only where the sweep's first step needs a
    -- search: an item this visit already read is resolved from that reading, so a
    -- Rescan over a spent budget still re-reads the player's listings.
    -- The player's own check on Retail and WoW Forever starts over nothing whatever holds the
    -- searches, and stands aside until nothing does (standAside); rows it already checked are
    -- kept for a press to cancel on until it can search again.
    local yields = isLocalCancel(taskUid) and BBB.FIRST_OPEN == true
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed and not (yields and #queue == 0) and freshReading(work[start]) == nil then
        blockReceipt(self, taskUid, "throttled")
        return refuseStart(ruleRefusal(self, why))
    end

    -- No remainder is no visit budget: the run searches its whole worklist.
    local _, _, remaining = self:WorkflowSearchBudget()
    local ceiling = #work
    if type(remaining) == "number" then
        ceiling = math.max(0, tonumber(BBB.AH_CANCEL_SCAN_MAX_SEARCHES) or 60)
        if remaining < ceiling then ceiling = remaining end
    end

    lane.swept[taskUid] = true
    if restart then pcall(self.AdvanceWorkflowScanCursor, self, taskUid, 1, true) end
    scan = {
        taskUid = taskUid,
        -- The visit the sweep read the market on: its verdicts are about that visit's
        -- market and nothing later (AHCancelVisitEnded).
        visit = lane.visit,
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
        yields = yields or nil,
        running = true,
        runToken = "cancel:" .. tostring(taskUid),
        reason = nil,
    }
    queue = {}
    -- A new sweep is a new queue: the licence starts again from its first ranks until
    -- the surface says where its press stands on it.
    lane.ranked, lane.focus, lane.focusNext = {}, nil, nil
    lane.pendingStart, lane.startRefusal = nil, nil
    if yields then orderWork(self, scan, start) end
    sweepNext(self, chained == true)
    return true, nil
end

--- Carry the player's own check on where nothing holds it any more (standAside): the surface asks
--- on every repaint, so it goes on as the section comes back into sight or the pointer leaves its
--- press. Answers whether it went on.
function BBB:AHCancelScanAdvance()
    local run = scan
    if run == nil or not run.running or not run.yields or run.held == nil then return false end
    local why, wait = standAside(self)
    if why ~= nil then
        holdCheck(self, run, why, wait)
        return false
    end
    run.held, run.holdToken, run.gateSince = nil, nil, nil
    sweepNext(self, true)
    return true
end

--- New prices order what the player's own check has yet to read (orderWork), the listing whose
--- search is out excepted.
function BBB:AHCancelScanReorder()
    local run = scan
    if run == nil or not run.running or not run.yields then return false end
    orderWork(self, run, run.searchAt ~= nil and run.index + 1 or run.index)
    return true
end

--- Whether what the player's own check found still stands: every reading behind it no older than
--- one search stands in for another. Auctions put up since join it (AHCancelScanTakeNew).
function BBB:AHCancelScanStands()
    if scan == nil or not scan.yields then return false end
    if not scan.running and scan.reason ~= "complete" then return false end
    local reuse, now = math.max(0, tonumber(BBB.AH_CANCEL_READING_REUSE) or 300), frameClock()
    for _, entry in ipairs(scan.resolved) do
        if not entry.unchecked and (entry.bait ~= baitSetting()
            or (now ~= nil and entry.lowestAt ~= nil and now - entry.lowestAt > reuse)) then
            return false
        end
    end
    return true
end

--- Auctions the newest read of the list holds and the player's own check never saw join it at its
--- end: each is read and listed below what stands, and no row moves. So does one whose cancel the
--- house never answered, once it is on its way off the list no more (AHCancelLeaving). Answers
--- whether one did.
function BBB:AHCancelScanTakeNew()
    local run, snapshot = scan, ownedSnapshot
    if run == nil or not run.yields or snapshot == nil or snapshot.visit ~= lane.visit
        or run.visit ~= lane.visit or not (run.running or run.reason == "complete") then
        return false
    end
    local known, new = {}, false
    for _, entry in ipairs(run.resolved) do
        if entry.auctionId ~= nil then known[entry.auctionId] = true end
    end
    for position = run.index, #run.work do
        local id = run.work[position].row.auctionId
        if id ~= nil then known[id] = true end
    end
    for _, row in ipairs(snapshot.rows) do
        local id = row.auctionId
        if id ~= nil and row.saleStatus ~= 1 and not known[id] and not self:AHCancelLeaving(id) then
            new = true
        end
    end
    local action = new and actionFor(self, run.taskUid) or nil
    if not action then return false end
    -- A place in the list is one read's alone, so an auction that joins takes a number no row of
    -- the run has had: on its work, never on the row, which the stored read owns.
    local before, last = #run.work, 0
    for _, work in ipairs(run.work) do last = math.max(last, work.number or work.row.index) end
    for _, work in ipairs(buildWorklist(action, snapshot.rows)) do
        local id = work.row.auctionId
        if id ~= nil and not known[id] and not self:AHCancelLeaving(id) then
            last = last + 1
            work.number = last
            run.work[#run.work + 1] = work
        end
    end
    local added = #run.work - before
    if added == 0 then return false end
    run.total, run.ceiling = run.total + added, run.ceiling + added
    if not run.running then
        run.running, run.reason = true, nil
        sweepNext(self, false)
    end
    return true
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
    -- A sweep the market sweep's hold stopped, or a press it refused, once no sweep
    -- holds the searches (it finished, or the player paused it): a stop like the
    -- player's own, and a refusal that no longer stands.
    local heldStop = scan ~= nil and scan.reason == "scan_running"
    if (heldStop or lane.startRefusal == "scan_running")
        and not (callable(self.AHSweepHold) and (self:AHSweepHold()) == true) then
        if heldStop then scan.reason = "stopped" end
        if lane.startRefusal == "scan_running" then lane.startRefusal = nil end
    end
    local rows = scan and #scan.resolved or 0
    -- How long the sweep's current search has gone unanswered, while one is out.
    local waited = nil
    local outSince = scan and scan.running and (scan.searchAt or scan.gateSince) or nil
    if outSince ~= nil then
        local now = frameClock()
        if now ~= nil and now >= outSince then waited = now - outSince end
    end
    return {
        enabled = BBB.AH_CANCEL_ENABLED == true,
        -- Out of sight the player's own check waits, and holds nobody else's work.
        running = scan ~= nil and scan.running == true and scan.held ~= "hidden",
        yields = scan ~= nil and scan.yields == true,
        -- How many of the auctions the held prices call undercut that check has yet to read.
        known = scan ~= nil and scan.known ~= nil and math.max(0, scan.known - scan.index + 1) or 0,
        -- Why that check sends nothing now (standAside), or nil.
        holding = scan ~= nil and scan.running == true and scan.held or nil,
        taskUid = scan and scan.taskUid or nil,
        operationName = scan and scan.operationName or nil,
        total = scan and scan.total or 0,
        scanned = scan and #scan.resolved or 0,
        searched = scan and scan.searched or 0,
        proposed = scan and scan.proposed or 0,
        unavailable = scan and scan.unavailable or 0,
        ceiling = scan and scan.ceiling or 0,
        -- A press waiting on this visit's read says so first, then a press that started
        -- nothing over a section with no checked row, then the last sweep's own ending.
        -- A Rescan the search rule refused over a finished sweep's rows is not the
        -- section's state (`startRefusal` still says why the press did nothing).
        reason = (lane.pendingStart ~= nil and "owned_stale")
            or (rows == 0 and lane.startRefusal)
            or (scan and scan.reason) or lane.startRefusal or nil,
        pending = lane.pendingStart ~= nil,
        startRefused = lane.pendingStart == nil and lane.startRefusal ~= nil,
        startRefusal = lane.pendingStart == nil and lane.startRefusal or nil,
        cancelled = lane.cancelled,
        -- How many rows the queue holds, so a reader that only counts them copies none.
        queued = #queue,
        queueBuilds = lane.queueBuilds,
        searchWait = waited,
        searchSerial = scan and scan.searchSerial or nil,
        ownedAt = ownedSnapshot and ownedSnapshot.at or nil,
        ownedRows = ownedSnapshot and #ownedSnapshot.rows or 0,
        -- Of those, the ones still listed (a sold row is not).
        ownedListed = ownedSnapshot and ownedSnapshot.listed or 0,
        ownedTruncated = ownedSnapshot and ownedSnapshot.truncated or false,
        ownedRefusals = ownedRefusals,
        ownedSkips = ownedSkips,
        visitSource = visitSource,
    }
end

--- What the lane's current check says of each of the player's auctions, by auction number:
--- `verdict` and the `rule` it was reached by ("undercut" alone reads the market), whether a `bid`
--- is on it, when its market was read (`checkedAt`, ServerNow's seconds), the `bait` setting it was
--- judged under, on one to cancel the lowest it was judged by, as its queue row carries it, and
--- `waits` on one the client has yet to load the item of, which is judged again as it does. Every
--- one it judged, the ones the queue holds back until its end included.
function BBB:AHCancelVerdicts()
    local out = {}
    for _, entry in ipairs(scan and scan.resolved or {}) do
        if entry.auctionId ~= nil then
            out[entry.auctionId] = { auctionId = entry.auctionId, verdict = entry.verdict,
                rule = entry.ruleKind, bid = carriesBid(entry), checkedAt = entry.checkedAt,
                bait = entry.bait, waits = entry.vendorUnread,
                lowestCopper = entry.verdict == "propose" and entry.lowestCopper or nil }
        end
    end
    return out
end

--- Whether an auction is on its way off the player's list: the client named it cancelled on this
--- visit, or a cancel of it was pressed less than an observation window ago. A list read
--- meanwhile may still hold it.
function BBB:AHCancelLeaving(auctionId)
    local at = auctionId ~= nil and lane.leaving[auctionId] or nil
    if at == nil then return false end
    if at == true then return true end
    local now = frameClock()
    return now == nil or now - at < math.max(0, tonumber(BBB.AH_CANCEL_OBSERVE_TIMEOUT) or 10)
end

--- Tell the lane which listing the surface's cancel press stands on (`index`, the
--- queue row's owned-list index) and which it would hand on to (`nextIndex`), either
--- nil for none. Those two carry the market lowest (applyLicence), still at most
--- `AH_LOWEST_VISIBLE_ROWS` rows past the proposals Retail and WoW Forever price; with no
--- focus the queue's first ranks do. The same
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
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("cancel"))
            or BBB.LocaleLabel("AHCANCEL_DISABLED", "cancel scanning is switched off")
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
    elseif reason == "scan_running" and callable(self.AHSweepHoldText) then
        local _, pausable, pausing = self:AHSweepHold()
        return self:AHSweepHoldText(pausing and "pausing"
            or (pausable and "pausable" or "held"))
    elseif reason == "budget_spent" then
        return BBB.LocaleLabel("AHCANCEL_BUDGET_SPENT",
            "no searches left this visit; close and reopen the auction house to scan the rest")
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

-- ── Wiring ──────────────────────────────────────────────────────────────────

local OWNED_EVENTS = {
    legacy = "AUCTION_OWNED_LIST_UPDATE",
    modern = "OWNED_AUCTIONS_UPDATED",
}

local FRAME_EVENTS = {
    AUCTION_OWNED_LIST_UPDATE = "OnAHCancelOwnedUpdate",
    OWNED_AUCTIONS_UPDATED = "OnAHCancelOwnedUpdate",
    -- Held beside the modern completion event, which settles what it marks.
    AUCTION_HOUSE_NEW_BID_RECEIVED = "OnAHCancelBidReceived",
    AUCTION_HOUSE_CLOSED = "OnAHCancelVisitClosed",
    -- The write half's two, on the SAME private frame. `AUCTION_ITEM_LIST_UPDATE` is
    -- the browse list moving under an owner index; `AUCTION_CANCELED` (one L, the
    -- client's own spelling) is the modern house saying it cancelled an auction, and
    -- it is the only signal on either generation that attributes the outcome to a
    -- call rather than to a diff.
    AUCTION_ITEM_LIST_UPDATE = "OnAHCancelListUpdate",
    AUCTION_CANCELED = "OnAHCancelAuctionCanceled",
    -- The modern house's red error: how its server refuses a cancel it will not make.
    AUCTION_HOUSE_SHOW_ERROR = "OnAHCancelShowError",
    -- Held only while a cancel's window is open, for its purse movements (refundedDeposit).
    -- Ours, never AceEvent's: Gold.lua holds that slot.
    PLAYER_MONEY = "OnAHCancelPurseMoved",
}

-- What the write half registers, and when. `AUCTION_CANCELED` stands for the session:
-- nothing else takes it, and the modern client announces a cancel inside the very call
-- that asked for it. `AUCTION_ITEM_LIST_UPDATE` is armed only while an arm is
-- outstanding, as AHCoordinator.lua arms its response events: Scanner.lua keeps that
-- event on a private frame so another registration is detectable, and the window it
-- guards is arm to commit. `AUCTION_HOUSE_SHOW_ERROR` names no auction, so it is held
-- only from the arm until the attempt settles, as AHPost and AHBuy scope theirs. Each
-- registration is pcall'd on its own (`RegisterEvent` raises on an unpublished event).
local WRITE_EVENTS = { "AUCTION_CANCELED" }
local ARM_EVENTS = { "AUCTION_ITEM_LIST_UPDATE", "AUCTION_HOUSE_SHOW_ERROR" }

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
        if ownedEventsArmed == OWNED_EVENTS.modern then
            pcall(frame.UnregisterEvent, frame, "AUCTION_HOUSE_NEW_BID_RECEIVED")
        end
    end
    ownedEventsArmed = nil
    if not wanted then return end
    -- pcall'd because a bare registration for an event the client does not publish
    -- RAISES, and this runs inside Core's own step().
    if pcall(frame.RegisterEvent, frame, wanted) then ownedEventsArmed = wanted end
    if ownedEventsArmed == OWNED_EVENTS.modern then
        pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_NEW_BID_RECEIVED")
    end
end

--- The end of the visit a sweep read its market on: the sweep, its queue and the press's
--- licence go, so no verdict about that market arms a press at a later visit. A cancel
--- still waiting on the game keeps its observation window (`attempt`). Called on every
--- route the close reaches (the lane's own, the surface's frame) and at the next visit's
--- start, so it is idempotent. Answers whether a sweep was dropped.
function BBB:AHCancelVisitEnded()
    lane.pendingStart = nil
    if scan == nil then return false end
    if scan.running then stopScan(self, "house_closed") end
    scan = nil
    queue = {}
    lane.ranked, lane.focus, lane.focusNext = {}, nil, nil
    return true
end

--- The visit's start, from the `Collectors` fan-out at priority 35.
function BBB:OnAHCancelShow()
    visitOpen = true
    ownedSkips = 0
    -- A new visit: the listings in front of the player are this visit's to read, and
    -- a press left waiting at the last one is not a press made at this one.
    lane.visit = lane.visit + 1
    lane.pendingStart, lane.startRefusal = nil, nil
    if scan ~= nil and scan.visit ~= lane.visit then self:AHCancelVisitEnded() end
    -- A market read on the last visit is not a reading of this one, the cancels the
    -- head counts are this visit's, and so is a Rescan.
    lane.readings, lane.cancelled, lane.swept = {}, 0, {}
    lane.cancelAt, lane.leaving, lane.searching = nil, {}, false
    -- A read the last visit left unanswered is not in flight at this one. Where the
    -- lane reads the visit through the scanner's predicate it never hears the close
    -- that would clear the flag (OnAHCancelVisitClosed), so one read cut short by the
    -- player walking away refused every read of every later visit.
    ownedInFlight = false
    lane.followUpArmed = false
    -- The collector queries once per visit, ahead of us at priority 10, and the lane
    -- waits for that answer rather than paying for a second query (the flag
    -- `AHOwnedRead` refuses on), but only where Core wired the collector with an API
    -- (`_ownedApi`, set by `InitOwnedAuctions` under the characters lane's grant): a
    -- query nobody sent would refuse every read of the visit. On the modern house the
    -- asker's own show ask is that query on every install, and the lane's read below
    -- finds it in the asker's state.
    local asked = generationOf(self) == "modern" and modernAsker(self) ~= nil
    visitQueryOutstanding = not asked and callable(self.OnOwnedAuctionsShow)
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
    self:AHCancelVisitEnded()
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
    -- The generation is not asked for here: `BBB:AHGeneration()` memoizes its first
    -- answer until AUCTION_HOUSE_SHOW, and a read at wire time, before the client has
    -- published its auction API, would freeze the session's verdict. The completion
    -- event is armed at the visit and at the first read instead.

    -- Priority 35: behind scanner 0, owned auctions 10, AuctionTab 20, coordinator
    -- 25 and the modern cue 30 — which is what puts this lane's read AFTER the
    -- collector's own visit query rather than beside it.
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHCancelShow", 35)

    -- WHO ANSWERS "is the auction house open". Three sources and one fallback; the
    -- choice is recorded (`AHCancelScanState().visitSource`, `/bbb probe`) rather than
    -- left to be inferred.
    if callable(self.IsAuctionHouseOpen) then
        -- `Scanner.lua` ships here and its three-state read answers the question, so
        -- the lane takes no close event of its own.
        visitSource = "scanner"
    elseif callable(self.OnOwnedAuctionsClosed) then
        -- `OwnedAuctions.lua` ships and, on the modern branch, holds the close
        -- through the fan-out. We join that fan-out rather than registering the
        -- event, so the collector's own handler stays live.
        visitSource = "fanout"
        pcall(self.AddEventListener, self, "AUCTION_HOUSE_CLOSED",
            "OnAHCancelVisitClosed", 35)
    else
        -- A build where neither `Scanner.lua` nor `OwnedAuctions.lua` loaded (every
        -- TOC carries the second), and therefore nobody holding the event at all.
        -- Ours, on our own frame, inside a pcall.
        visitSource = "own"
        local frame = eventFrame
        if frame ~= nil and callable(frame.RegisterEvent) then
            pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_CLOSED")
        end
    end

    return true
end

-- ════════════════════════════════════════════════════════════════════════════
--  THE WRITE HALF
-- ════════════════════════════════════════════════════════════════════════════
--
-- May this client cancel at all, is the row on screen still the row the client will act
-- on, and what happened afterwards. On legacy the tuple is not an identity:
-- `CancelAuction(index)` addresses a position in a list the server rebuilds, so the read
-- pins its sort (`SCAN_PIN_SORT`), `GetAuctionItemLink` joins the tuple, the U3 guard
-- refuses an index whose list has moved, and after a cancel each row is found again by
-- what its listing is (reconcileQueue). On modern the addon selects nothing:
-- `C_AuctionHouse.CancelAuction` addresses `ownedAuctionID`, and a confirmation the
-- client raises is left standing for the player. Legacy `CancelAuction` is unverified
-- [H]: feature-detected, called with exactly one argument inside a pcall, and a raise
-- latches the family off for the session only. No timer cancels anything.

-- ── Tunables ────────────────────────────────────────────────────────────────

-- How long the lane waits for the client to say what its cancel did; past it the outcome
-- is `unknown`, never `failed` (on legacy nothing says it at all).
BBB.AH_CANCEL_OBSERVE_TIMEOUT = BBB.AH_CANCEL_OBSERVE_TIMEOUT or 10

-- ── The closed vocabulary ───────────────────────────────────────────────────

-- Every word this adapter refuses with. All but the last are members of the wire's
-- `task_blocked` set; `receipt_queue_full` is lane-local by construction (it names the
-- state in which no receipt can be written), a pre-attempt stop that writes nothing.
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
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("cancel"))
            or BBB.LocaleLabel("AH_CANCEL_BLOCK_ADAPTER_DISABLED", "cancelling is switched off")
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
    -- Stops rather than refusals (AHCancelConfirm checks 3a and 3b), and never a receipt.
    listing_gone = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_ITEM_ABSENT",
            "that auction is no longer on your list")
    end,
    price_stale = function()
        return BBB.LocaleLabel("AH_POST_DEFER_PRICE_STALE", "re-checking the price")
    end,
    receipt_queue_full = function()
        return BBB.LocaleLabel("AH_CANCEL_BLOCK_RECEIPT_QUEUE_FULL",
            "there is no room to record this until the desktop app syncs; /reload, then"
                .. " try again")
    end,
}

-- The player-facing sentence for one of the write half's refusals, or nil for a token
-- outside the closed set. Separate from `AHCancelRefusalText`, which says why a scan is
-- not running; this says why a cancel did not happen.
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
-- Whether the latch was set together with the registry's degrade of this family, which
-- makes the registry's "try the button" press (`UpgradeActionMechanism`) the signal that
-- lifts it. A latch the registry never recorded stands for the session.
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

local function latch(reason)
    latched = reason or "adapter_unsupported"
    latchFollowsRegistry = ActionKit.degrade(BBB, "cancel", latched)
    return latched
end

-- ── The client surface, feature-detected per generation ─────────────────────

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

-- The legacy house's fee for cancelling a listing with this bid: Blizzard's Classic
-- auction UI shows `floor(bid * AUCTION_CANCEL_COST / 100)` before its own cancel, and
-- the server takes it from the seller. That rate is a plain global any addon can
-- overwrite, and one read under 1 would price the fee, and the most the press may pay,
-- at nothing: only a whole number from 1 to 100 is the client's, anything else is the 5%
-- every legacy client ships.
local function legacyCancelFee(bid)
    local client = _G.AUCTION_CANCEL_COST
    local rate = type(client) == "number" and countOf(client) or nil
    if rate == nil or rate < 1 or rate > 100 then rate = 5 end
    return math.floor((copperOf(bid) * rate) / 100)
end

-- The bid a legacy cost is computed from. A live owned row carries its own; a surface's
-- row model names the listing by its queue index, and resolves on the sweep's record of
-- it (the tuple the press is proven against) before the owned read.
local function legacyBidOf(row)
    if type(row) ~= "table" then return 0 end
    if row.bidCopper ~= nil then return copperOf(row.bidCopper) end
    local index = countOf(row.index)
    if index == nil then return 0 end
    for _, entry in ipairs(scan and scan.resolved or {}) do
        if entry.index == index and type(entry.fingerprint) == "table" then
            return copperOf(entry.fingerprint.bidCopper)
        end
    end
    for _, owned in ipairs(type(ownedSnapshot) == "table" and ownedSnapshot.rows or {}) do
        if owned.index == index then return copperOf(owned.bidCopper) end
    end
    return 0
end

-- The modern cost where the client cannot be asked (no reader, a raise, no auction id, an
-- answer that is no count): nothing where the listing's own row reads no bid, since the
-- client charges only for a bid; otherwise `unread`, which the confirm refuses rather than
-- paying a fee nobody was shown.
local function unreadCost(row, id)
    local bid = nil
    if type(row) == "table" and row.bidCopper ~= nil then bid = copperOf(row.bidCopper) end
    if bid == nil and type(row) == "table" and type(ownedSnapshot) == "table" then
        local index = countOf(row.index)
        for _, owned in ipairs(ownedSnapshot.rows or {}) do
            if (id ~= nil and owned.auctionId == id)
                or (id == nil and index ~= nil and owned.index == index) then
                bid = copperOf(owned.bidCopper)
                break
            end
        end
    end
    if bid == 0 then return { kind = "none" } end
    return { kind = "unread" }
end

-- What cancelling this listing costs, as a kind plus a sentence: modern non-zero is the
-- client's `GetCancelCost` (non-zero exactly when the auction has a bid), modern zero
-- says nothing. Legacy always forfeits the deposit, which no owned row reads back, so
-- the sentence says so in words; a bid adds the legacy fee as a figure, flagged
-- `forfeit` because the deposit goes with it. Answers
-- `{ kind = "cost"|"forfeit"|"deposit"|"none"|"unread"|"pending",
-- copper = number|nil, forfeit = true|nil, sentence }`. On Retail and WoW Forever a cancel
-- with no fee answers `deposit`, one with a fee `loses`, and either the deposit itself
-- (`deposit`, copper) where it is known.
function BBB:AHCancelCostNotice(row)
    local generation = generationOf(self)
    if generation == "legacy" then
        local fee = legacyCancelFee(legacyBidOf(row))
        if fee > 0 then
            local money = callable(BBB.FormatMoneyIcons) and BBB:FormatMoneyIcons(fee)
                or tostring(fee)
            return {
                kind = "cost",
                copper = fee,
                forfeit = true,
                sentence = BBB.FormatLabel("AH_CANCEL_COST_WITH_BID_FORFEIT",
                    "cancelling costs %s and forfeits the deposit: this auction has a bid",
                    money),
            }
        end
        return {
            kind = "forfeit",
            sentence = BBB.LocaleLabel("AH_CANCEL_COST_FORFEIT",
                "cancelling forfeits the deposit"),
        }
    end
    local ns = modernHouse()
    local id = type(row) == "table" and row.auctionId or nil
    -- A surface asks with the queue's row model, which names the listing by its owner
    -- index and carries no tuple. That index is the sweep's, so it resolves on the
    -- sweep's record first (the auction the confirm will address) and on the owned read
    -- only where no sweep holds it: the cost shown is the cost the press is held to.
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
    -- Hide a stale quote only while the read is out. A lost query must allow another press.
    if unreadBids[id] and waitStanding(frameClock()) then return { kind = "pending" } end
    if not ns or not callable(ns.GetCancelCost) or id == nil then return unreadCost(row, id) end
    local ok, cost = pcall(ns.GetCancelCost, id)
    local copper = ok and countOf(cost) or nil
    if copper == nil then return unreadCost(row, id) end
    -- On Retail and WoW Forever the deposit goes with every cancel (the game's own dialog says
    -- so before its button): the amount where the addon's own record of the post settles it.
    local lost, deposit = BBB.FIRST_OPEN == true and type(row) == "table", nil
    if lost and callable(self.AuctionDepositPaid) then
        local unit = row.unitCopper or row.ownUnitCopper
            or (countOf(row.count) or 0) > 0 and math.floor(copperOf(row.buyoutCopper) / row.count)
        local okPaid, paid = pcall(self.AuctionDepositPaid, self, row.itemId, row.count, unit)
        deposit = okPaid and paid or nil
    end
    if copper <= 0 then
        if lost then return { kind = "deposit", deposit = deposit } end
        return { kind = "none" }
    end
    local money = callable(BBB.FormatMoneyIcons) and BBB:FormatMoneyIcons(copper)
        or tostring(copper)
    return {
        kind = "cost",
        copper = copper,
        loses = lost or nil,
        deposit = deposit,
        sentence = BBB.FormatLabel("AH_CANCEL_COST_WITH_BID",
            "cancelling costs %s: this auction has a bid", money),
    }
end

-- ── The revalidation ────────────────────────────────────────────────────────

-- The lane's own resolved record for one queue position, or nil. The write half
-- reads the SWEEP's record rather than the queue's row model on purpose: the model
-- is what a surface renders and deliberately carries no identity tuple, and a
-- revalidation needs the tuple the row was built from. `auctionId`, where the caller shows one,
-- is the auction the player sees: a record that is another auction answers nothing, and second
-- that it was one.
local function resolvedRow(taskUid, index, auctionId)
    if not scan or scan.taskUid ~= taskUid or scan.visit ~= lane.visit then return nil end
    for _, entry in ipairs(scan.resolved or {}) do
        if entry.index == index then
            if auctionId ~= nil and entry.auctionId ~= auctionId then return nil, true end
            return entry
        end
    end
    return nil
end

-- The owned row the client holds for the listing this record was built from, or nil. On
-- the modern house the listing is its auction id, found wherever a later read put it; on
-- the legacy house the position is the only address, so the row at the position the
-- listing was last found at (reconcileQueue), and the tuple decides whether it still is.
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

-- Find every legacy row again in the owner list the lane now holds: a cancel, a sale or an
-- expiry moves every listing below it up a place. A row is found by what its listing is,
-- never by where it was, in four passes, most exact first (the whole tuple where the row
-- stands, then anywhere; its identity (identityOf) where it stands, then anywhere), each
-- claiming one unsold position once. A row found by identity alone still has its whole
-- tuple proven at the press. A row the list shows sold leaves the queue; one the list
-- does not account for is marked `unfound`, never pointed at another listing, and leaves
-- only where the read describes every row. Answers the rows that sold.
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

-- The queue follows the list, on both houses. On the modern house a listing is its
-- auction id: one that left the player's list leaves the queue and every other row keeps
-- its place. On the legacy house each row is found again by what its listing is
-- (rematchLegacy): the one this press cancelled, one shown sold, and one a whole read no
-- longer holds leave the queue; only a read still being described leaves an unaccounted
-- row in place, for its press to stop on.
--
-- Never the numbers: a read moves no row's record of its listing, so a listing whose
-- bid, quantity or time left moved stops its press with the difference. Only the
-- player's "Check the new numbers" (AHCancelAcceptNumbers) takes the new ones.
--
-- Called with one owned row it answers only whether that row is still listed, which is
-- how the sweep skips a listing that left before its turn.
reconcileQueue = function(self, row)
    local complete = type(ownedSnapshot) == "table" and not ownedSnapshot.truncated
    -- A read proves a listing gone only where it describes every row: a row the client
    -- has not finished describing (legacy) or did not hand over (modern) may be that
    -- listing.
    local whole = complete and not ownedSnapshot.incomplete
    local function modernListed(entry)
        local live = liveOwned(entry)
        if live ~= nil then return live.saleStatus ~= 1 end
        -- Absent from a read the client had not finished assembling proves nothing.
        return not whole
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
    -- A bid landing is named as a bid, with what it was and is: on either house it
    -- changes what cancelling costs, and it is a figure the player never saw on the row.
    { cell = "bidCopper", reason = "bid_changed", field = "bid", kind = "money" },
    -- Time left ticking into a shorter band is the listing's own clock, named as such
    -- rather than as a listing the game cannot name.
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
--- one. `auctionId` is the auction the press shows, where it shows one: the row being
--- another auction is that listing gone. Answers true, or false and the difference in the
--- confirmation widget's shape (`{ reason, fields }`), which the press shows the player.
function BBB:AHCancelIdentity(taskUid, index, auctionId)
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
    elseif generationOf(self) == "modern" then
        -- The queue follows the read this press just took: a listing it shows sold or gone
        -- leaves now, and the press over it stops as gone below. A legacy row keeps its place
        -- for the stop to name what moved.
        pcall(reconcileQueue, self)
    end
    local built = resolvedRow(taskUid, at, auctionId)
    if not built then return false, { reason = "listing_gone" } end
    local live = liveOwned(built)
    if not live then return false, { reason = "listing_gone" } end
    local now = fingerprintOf(live)
    local moved = fingerprintDiff(built.fingerprint, now)
    if moved then return false, identityDiff(built.fingerprint, now, moved) end
    return true
end

-- Judge one record again over `row`'s cells and `reading` (applyReading), and move the run's
-- counts with its verdict. Answers the verdict it had.
local function rejudge(self, entry, row, reading)
    local was = entry.verdict
    applyReading(self, entry, row, reading)
    if was == "propose" then scan.proposed = scan.proposed - 1 end
    if was == "unavailable" then scan.unavailable = scan.unavailable - 1 end
    if entry.verdict == "propose" then scan.proposed = scan.proposed + 1 end
    if entry.verdict == "unavailable" then scan.unavailable = scan.unavailable + 1 end
    return was
end

--- How old the market reading behind an undercut proposal may be when its cancel is
--- pressed, in seconds: the window in which this lane lets one reading stand in for a
--- search (BBB.AH_CANCEL_READING_REUSE), never under the post lane's arming window
--- (AHPost.lua `AHPostRevalidateMaxAge`). Never shorter than the reuse, so a reading a
--- Rescan reuses is one a press may cancel on; a sweep's readings would otherwise age
--- out before a seller's list of cancels is through, at a search each.
function BBB:AHCancelReadingMaxAge()
    local window = (tonumber(BBB.AHC_REFRESH_MIN) or 3) + (tonumber(BBB.AHC_RESPONSE_TIMEOUT) or 8)
    if callable(self.AHPostRevalidateMaxAge) then
        local ok, seconds = pcall(self.AHPostRevalidateMaxAge, self)
        seconds = ok and tonumber(seconds) or nil
        if seconds ~= nil and seconds == seconds and seconds > 0 then window = seconds end
    end
    local reuse = tonumber(BBB.AH_CANCEL_READING_REUSE) or 300
    if reuse ~= reuse then reuse = 0 end
    return math.max(window, reuse)
end

-- Is the reading behind this record too old to cancel on? Only the undercut rule reads
-- the market; the other three decide from the listing's own cells. A record being read
-- again is stale until the answer lands. A client with no clock cannot age a reading,
-- which the post lane's own window answers as fresh too.
local function readingStale(self, entry)
    if type(scan) ~= "table" or type(scan.rule) ~= "table" or scan.rule.kind ~= "undercut" then
        return false
    end
    if entry.unchecked then return false end
    if entry.rechecking then return true end
    -- A lowest judged under another bait setting is not the one this setting would reach.
    if entry.bait ~= nil and entry.bait ~= baitSetting() then return true end
    local now, at = frameClock(), tonumber(entry.lowestAt)
    if now == nil or at == nil then return false end
    return (now - at) > self:AHCancelReadingMaxAge()
end

--- Whether the market reading behind one queued listing is past the press's window (or
--- being read again), so a press over it would stop: the surface's own refresh asks for
--- the re-read with the owned list's, rather than leave it for a second stop.
function BBB:AHCancelReadingAged(taskUid, index)
    local at = countOf(index)
    local built = at ~= nil and resolvedRow(taskUid, at) or nil
    return built ~= nil and readingStale(self, built)
end

-- The cells of one record's own listing, to judge it by again.
local function cellsOf(entry)
    return { itemId = entry.itemId, link = entry.fingerprint and entry.fingerprint.link,
        unitCopper = entry.ownUnitCopper, count = entry.count,
        timeLeftBand = entry.timeLeftBand, noBuyout = entry.noBuyout }
end

--- The client has loaded an item: its listings judged before it could say what a vendor pays
--- (pastVendor) are judged again over the reading they have. Answers whether one was.
function BBB:AHCancelItemLoaded(itemId)
    local judged = false
    for _, entry in ipairs(scan ~= nil and scan.resolved or {}) do
        if entry.vendorUnread and entry.itemId == itemId then
            rejudge(self, entry, cellsOf(entry), entry.reading)
            judged = true
        end
    end
    if judged then rebuildQueue() end
    return judged
end

-- The answer to a re-read lands on every listing of the item it was asked for, and
-- re-derives each one's verdict over the listing's own cells from the new lowest. A
-- search that read nothing leaves the old reading in place, still stale. `settled` is the
-- asker's own callback, handed whether a reading landed and the listings it took out of
-- the proposals (owned-list index to new verdict): an answer ended by a timer raises no
-- event the surface repaints on. `reading` (takeReading) is nil for one that read nothing.
local function settleRecheck(self, sweep, key, reading, settled)
    local flipped = {}
    if scan ~= sweep then
        if callable(settled) then pcall(settled, false, flipped) end
        return
    end
    for _, entry in ipairs(scan.resolved or {}) do
        if entry.rechecking and readingKeyOf(entry.itemId, entry.variant, entry.version) == key then
            entry.rechecking = nil
            if reading ~= nil then
                local was = rejudge(self, entry, cellsOf(entry), reading)
                if was == "propose" and entry.verdict ~= "propose" then
                    flipped[entry.index] = entry.verdict
                end
            end
        end
    end
    rebuildQueue()
    if callable(settled) then pcall(settled, reading ~= nil, flipped) end
end

--- Read the market again for the listing a stale cancel press stopped on: one search for
--- its item, past the visit's reading reuse, asked for by the surface on that stop. The
--- answer re-derives the verdict of every queued listing of the item, so the player's
--- next press cancels only where the house still undercuts it. It cancels nothing.
--- `settled`, optional, is called with whether a reading landed once the answer is in,
--- however it ended; `auctionId` is AHCancelIdentity's. Answers whether a search went out,
--- and the refusal word where none did.
function BBB:AHCancelRecheck(taskUid, index, settled, auctionId)
    local at = countOf(index)
    local built, another = nil, nil
    if at ~= nil then built, another = resolvedRow(taskUid, at, auctionId) end
    if not built then return false, another and "listing_gone" or "item_absent" end
    -- The player's own check gives its turn to the press's own re-read (onDone).
    if (scan.running and not scan.yields) or built.rechecking then return false, "in_flight" end
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed then return false, ruleRefusal(self, why) end
    local sweep = scan
    local key = readingKeyOf(built.itemId, built.variant, built.version)
    local pageIdentity = tostring(taskUid) .. "|" .. key
    -- The sweep's own guard: a search past the item's page allowance reads no page and
    -- answers an empty market, which is not "nobody else is selling". Where the ledger
    -- bounds one search's walk a fresh search owes it nothing.
    local stateOk, searchState = guarded(self.AHSearchState, self)
    if stateOk and type(searchState) == "table" and type(searchState.pagesByTask) == "table"
        and searchState.ledgerPerSearch ~= true
        and (tonumber(searchState.pagesByTask[pageIdentity]) or 0)
            >= (tonumber(searchState.maxTotalPages) or math.huge) then
        return false, "item_pages_spent"
    end
    for _, entry in ipairs(scan.resolved) do
        if readingKeyOf(entry.itemId, entry.variant, entry.version) == key then
            entry.rechecking = true
        end
    end
    rebuildQueue()
    local handled, read = false, false
    local started, reason = self:AHSearch({
        itemId = built.itemId,
        suffixId = built.variant,
        houseSuffix = built.houseSuffix,
        houseKey = built.houseKey,
        qty = built.count,
        -- The band of a press's own re-price (AHPost.lua `checkFreshness`).
        band = "P0",
        family = "cancel",
        taskUid = taskUid,
        pageIdentity = pageIdentity,
        onDone = function(ok, result, why2)
            if handled then return end
            handled = true
            if ok and (tonumber(type(result) == "table" and result.pagesRead) or 0) > 0
                and not (built.version ~= nil and setAsideOnly(result)) then
                read = true
                return settleRecheck(self, sweep, key, takeReading(self, key, answerOf(result)),
                    settled)
            end
            -- Every listing of the item is the player's own: nobody else is selling.
            if why2 == "own_auction_only" then
                read = true
                return settleRecheck(self, sweep, key, takeReading(self, key, {}), settled)
            end
            settleRecheck(self, sweep, key, nil, settled)
        end,
    })
    if started or read then return true end
    if not handled then
        handled = true
        settleRecheck(self, sweep, key, nil, settled)
    end
    return false, ruleRefusal(self, reason)
end

--- The sentence for a re-read of one listing's market that did not go out or read
--- nothing, where the lane has words of the re-read's own (a spent budget ends "to
--- re-check this price", not the sweep's "to scan the rest"), else nil.
function BBB:AHCancelRecheckText(reason)
    if reason == "budget_spent" then
        return BBB.LocaleLabel("AHCANCEL_RECHECK_BUDGET_SPENT",
            "no searches left this visit; close and reopen the auction"
            .. " house to re-check this price")
    elseif reason == "item_pages_spent" then
        return BBB.LocaleLabel("AHCANCEL_RECHECK_PAGES_SPENT",
            "this item cannot be searched again on this visit; close and reopen the"
            .. " auction house to re-check this price")
    elseif reason == "price_unread" then
        return BBB.LocaleLabel("AHCANCEL_RECHECK_UNREAD",
            "the price could not be checked; press again to check it once more")
    end
    return nil
end

--- "Check the new numbers": the player takes the numbers the stop showed. Re-reads the
--- client's own list with no query, finds the row's listing again, and takes its cells
--- as the row's record and shown figures, so the next press is the player agreeing to the
--- numbers on screen (and still proves every cell inside its own click).
---
--- Only the numbers the stop showed: where the listing's cells moved again since `shown`
--- (a second bid while the stop was on screen) nothing is taken, and the answer carries
--- the new difference. A legacy row the list does not account for is marked moved and
--- cannot be armed. `auctionId` is AHCancelIdentity's. Answers true, or false and
--- `listing_gone`, `listing_moved` (rescan) or `numbers_moved` with the difference.
function BBB:AHCancelAcceptNumbers(taskUid, index, shown, auctionId)
    local at = countOf(index)
    if at == nil or not scan or scan.taskUid ~= taskUid then return false, "listing_gone" end
    -- A client that cannot hand its list over right now is asked for it, and the answer
    -- lands through the completion event; this click works from the last read.
    if not readOwnedNow(self) then self:AHOwnedRead({ force = true }) end
    pcall(reconcileQueue, self)
    local built = resolvedRow(taskUid, at, auctionId)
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
    -- A new stop says what moved since the stop on screen, from the figures that stop
    -- showed, so a band ticking during a bid stop never re-stops on the same bid.
    local sinceShown = fromRecord ~= nil and fingerprintDiff(showed, now) or nil
    if sinceShown ~= nil then
        return false, "numbers_moved", identityDiff(showed, now, sinceShown)
    end
    rejudge(self, built, live, built.reading)
    built.fingerprint = now
    built.count = live.count
    built.ownUnitCopper = live.unitCopper
    built.timeLeftBand, built.endsAt = live.timeLeftBand, live.endsAt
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

-- Is the evidence queue able to take this cancel's rows (§9.7's all-protected case)? A
-- cancel whose result cannot be recorded is refused before it arms, which neither drops
-- money evidence nor grows the file; a pre-attempt stop that writes nothing.
local function receiptRoom(self)
    if not callable(self.WorkflowReceiptCapacity) then return true end
    local ok, capacity = guarded(self.WorkflowReceiptCapacity, self)
    if not ok or type(capacity) ~= "table" then return true end
    if capacity.full ~= true then return true end
    return false, { rows = capacity.rows, cap = capacity.cap }
end

-- Everything the cancel call needs, revalidated against the client now, or nil plus the
-- refusal the row renders. Ordered cheapest and most decisive first: this build's
-- switches, what the client can do, whose row it is, whether the evidence lane can record
-- the answer, and only then the two live reads that cost something. `request` is
-- `{ taskUid, taskRevision, index, auctionId, action, itemName }`.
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

    if ActionKit.inCombat("open") then return refuse("in_combat") end

    -- The character this cancel was selected for rides inside the action block (the
    -- task's scope stays realm-faction, so the choke's gate 4 cannot compare it). The
    -- comparison is Bridge.lua's, since the site composes the key from the display realm
    -- and `GetPlayerRegionCharacterKey` normalizes it; an unresolvable identity refuses.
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

    -- The lane's own task writes no receipt, so a full evidence queue has nothing to
    -- refuse it for.
    if not isLocalCancel(request.taskUid) then
        local room, capacity = receiptRoom(self)
        if not room then return refuse("receipt_queue_full", capacity) end
    end

    -- The row as the sweep built it, and the row the client is holding now.
    local built = resolvedRow(request.taskUid, index, request.auctionId)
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
-- Reachable from a real OnClick only; every cancel call in this file lives inside it.

-- The verdict the client gave our call is read through the pending-action token
-- (ActionKit.refusalVerdict, under ActionKit.armCall), so a bystander addon refused
-- inside our window cannot latch our adapter.

-- The open observation window (below), declared here because the commit writes the
-- cost it re-reads onto it.
local attempt = nil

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
    if ActionKit.inCombat("open") then return commitRefusal(prepared, "in_combat") end

    -- U3, re-checked INSIDE the click. The revalidation above ran before the player
    -- pressed anything; this is the reading that decides whether the index is still
    -- the listing, and it is the last thing between us and a cancel on another one
    -- of the player's twenty identical stacks.
    local drift = guardDrift(BBB, prepared.guard)
    if drift then return commitRefusal(prepared, "index_mismatch", { guard = drift }) end

    if prepared.generation == "legacy" then
        local fn = _G.CancelAuction
        if not callable(fn) then return commitRefusal(prepared, "adapter_unsupported") end
        -- The fee from the bid this click read and proved (the fingerprint), onto the
        -- open attempt before the call so the ledger books what the server took. An
        -- unbid listing costs only its deposit, which no read answers, so no fee is sent.
        local fee = legacyCancelFee(type(prepared.fingerprint) == "table"
            and prepared.fingerprint.bidCopper or 0)
        local cost = fee > 0 and fee or nil
        if type(attempt) == "table" and not attempt.done and attempt.taskUid == prepared.taskUid then
            attempt.cancelCostCopper = cost
        end
        local token = ActionKit.armCall(BBB, prepared.taskUid, "CancelAuction")
        -- EXACTLY ONE ARGUMENT, inside a pcall. The page 404'd, so the arity is a
        -- hypothesis: a raise is caught here and reported rather than reaching
        -- Blizzard's frame dispatch as a Lua error over the player's auction house.
        local called, answered = pcall(fn, prepared.index)
        local verdict = ActionKit.refusalVerdict(BBB, token)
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
        return commitResult(prepared, nil, { call = "CancelAuction", outcome = "unknown",
            cancelCostCopper = cost })
    end

    local ns = modernHouse()
    if not ns or not callable(ns.CancelAuction) then
        return commitRefusal(prepared, "adapter_unsupported")
    end
    local shown = countOf(prepared.shownCostCopper)
    if unreadBids[prepared.auctionId] ~= nil then
        return commitRefusal(prepared, "revalidation_diff", {
            diff = { field = "cancelCost", was = shown, now = nil } })
    end
    -- The cost is re-read immediately before the call rather than trusted from the
    -- revalidation: a bid landing between the two changes what this click costs, and
    -- the number the ledger books has to be the number the client charged.
    local cost = nil
    if callable(ns.GetCancelCost) then
        local ok, quoted = pcall(ns.GetCancelCost, prepared.auctionId)
        if ok then cost = countOf(quoted) end
    end
    if cost ~= nil and shown ~= nil and cost > shown then
        return commitRefusal(prepared, "revalidation_diff", {
            diff = { field = "cancelCost", was = shown, now = cost } })
    end
    -- Onto the open attempt BEFORE the call: the client can announce the cancel inside
    -- it, and a window that settled there would book no cost at all.
    if type(attempt) == "table" and not attempt.done and attempt.taskUid == prepared.taskUid then
        attempt.cancelCostCopper = cost
    end
    local call = "C_AuctionHouse.CancelAuction"
    local token = ActionKit.armCall(BBB, prepared.taskUid, call)
    local called = pcall(ns.CancelAuction, prepared.auctionId)
    local verdict = ActionKit.refusalVerdict(BBB, token)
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
    if ActionKit.inCombat("open") then return "blocked_protection" end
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
    prepared.armToken = ActionKit.armCall(BBB, prepared.taskUid, nil)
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

-- Registered at file load, with feature detection inside `describe`: the registry
-- asserts a nil slot, and a family that registered only once a client proved itself
-- would report `not_loaded` exactly where the answer matters.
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

-- One receipt about a plan task, stamped with the plan's own revision; the lane's own
-- `local:cancel` task writes none, and no `family` is passed (ActionKit.taskReceipt).
local receipt = ActionKit.taskReceipt

-- ── The observation window ──────────────────────────────────────────────────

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

-- Is the attempt's listing gone? Compared on the identity tuple (later indices shift
-- after a cancel), as fewer listings with the tuple than at the click, never "none
-- left": a bulk poster's listings are identical, so one of two cancelled leaves a match.
-- The post lane counts its own listing the same way (matchingOwned). On the modern house
-- the listing is its auction id: gone only where a read no longer holds it, and one the
-- read holds as sold is marked `sold`, since the owned list keeps a sale until its mail.
local function listingGone(row)
    if row.auctionId ~= nil then
        if type(ownedSnapshot) ~= "table" then return false end
        local live = liveOwned({ auctionId = row.auctionId })
        if live ~= nil and live.saleStatus == 1 then row.sold = true end
        return live == nil
    end
    local now = fingerprintMatches(row.fingerprint)
    if now == nil then return false end
    return now < (tonumber(row.matchesBefore) or 1)
end

-- Has the purse yet to show the fee this attempt costs? Nothing orders the server's money
-- update against the owner list's, and the deposit refund is read off the purse: on a
-- purse unmoved since the click the fee added back would read as a refund.
local function feeUnseen(row)
    if (tonumber(row.cancelCostCopper) or 0) <= 0 or row.moneyBefore == nil then return false end
    return purse() == row.moneyBefore
end

-- The purse's event on the lane's own frame, held only while a window is open.
local MONEY_EVENT = "PLAYER_MONEY"
local function watchMoney(self, on)
    local frame = on and buildEventFrame(self) or eventFrame
    if not frame then return end
    if on and not writeEventsArmed[MONEY_EVENT] and callable(frame.RegisterEvent) then
        writeEventsArmed[MONEY_EVENT] =
            pcall(frame.RegisterEvent, frame, MONEY_EVENT) and true or false
    elseif not on and writeEventsArmed[MONEY_EVENT] and callable(frame.UnregisterEvent) then
        pcall(frame.UnregisterEvent, frame, MONEY_EVENT)
        writeEventsArmed[MONEY_EVENT] = nil
    end
end

-- One more purse movement in the window where the purse moved since the last reading: at
-- each PLAYER_MONEY, and at the settle for a movement no event announced.
local function countMoves(row)
    local now = purse()
    if now == nil or row.moneySeen == nil or now == row.moneySeen then return end
    row.moves = (row.moves or 0) + 1
    row.moneySeen = now
end

-- The deposit the server handed back, inferred from the purse across the window (no
-- client publishes it): the cancel cost is added back so a fee never books as a negative
-- refund. Only a purse that moved at most once can be this cancel's alone, as the buy lane
-- reads its own payment; a second movement, a debit past the fee, either reading missing,
-- or a purse that never showed the fee, and the field is omitted rather than sent as zero.
local function refundedDeposit(row)
    local after = purse()
    if row.moneyBefore == nil or after == nil or feeUnseen(row) then return nil end
    countMoves(row)
    if (row.moves or 0) > 1 then return nil end
    local delta = after - row.moneyBefore + (row.cancelCostCopper or 0)
    if delta < 0 then return nil end
    return delta
end

-- The red error's code the enum gives `name`, or nil where this client publishes none.
local function errorCode(name)
    local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
    return type(enum) == "table" and tonumber(enum[name]) or nil
end

-- AUCTION_HOUSE_SHOW_ERROR names neither the auction nor the request it answers, and
-- Blizzard's tabs, another lane or another addon can raise any code while a cancel waits.
-- ItemNotFound alone settles a cancel at once: it is about the cancel's own auction, and
-- held, the next read of a listing the server no longer holds would book its sale as a
-- cancel. The codes below are any request's refusal, held for the window: the house's,
-- the account's, and a purse short of a fee, which a cancel meets only where a bid makes
-- it cost one. Every other code is a bid's, a buyout's, a post's or a favourite's.
local HELD_ERRORS = { "IsBusy", "Unavailable", "DatabaseError", "HasRestriction",
    "RestrictedAccountTrial", "NotEnoughMoney" }

-- `"refused"`, `"held"` or nil for the red error's `code` while `row` waits. Where this
-- client publishes no enum to tell, every code is held.
local function cancelErrorKind(code, row)
    code = tonumber(code)
    if code == nil then return nil end
    if type(_G.Enum) ~= "table" or type(_G.Enum.AuctionHouseError) ~= "table" then
        return "held"
    end
    if code == errorCode("ItemNotFound") then return "refused" end
    if code == errorCode("NotEnoughMoney") and (tonumber(row.cancelCostCopper) or 0) <= 0 then
        return nil
    end
    for _, name in ipairs(HELD_ERRORS) do
        if errorCode(name) == code then return "held" end
    end
    return nil
end

-- Mark the attempt refused with the red error's `code` where its listing is still on the
-- list the client holds, read again now (a cancel the server made takes it off). An
-- auction the server no longer holds says so (`item_absent`) and its row stays off the
-- queue; any other refusal left the listing up, so its row comes back for the player to
-- skip or press again. Answers whether it marked the refusal.
local function refuseOnList(self, row, code)
    if not readOwnedNow(self) then return false end
    local live = liveOwned({ auctionId = row.auctionId })
    if live == nil or live.saleStatus == 1 then return false end
    local missing = errorCode("ItemNotFound")
    local gone = missing ~= nil and tonumber(code) == missing
    row.refusal = true
    row.clientError = tonumber(code)
    row.blockReason = gone and "item_absent" or "client_refused"
    if not gone then lane.leaving[row.auctionId] = nil end
    local entry = row.entry
    if not gone and type(entry) == "table" and scan ~= nil and scan == row.sweep
        and entry.cancelledOnClient then
        entry.cancelledOnClient = nil
        scan.resolved[#scan.resolved + 1] = entry
        scan.total = scan.total + 1
        if entry.verdict == "propose" then scan.proposed = scan.proposed + 1 end
        if entry.verdict == "unavailable" then scan.unavailable = scan.unavailable + 1 end
        rebuildQueue()
    end
    return true
end

-- Close the outstanding attempt's window and record what happened. Idempotent.
-- Answers the outcome word it recorded, or nil where there was nothing outstanding.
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
    -- A listing that sold while its cancel waited was never cancelled: it settles as the
    -- server's ItemNotFound does, with its row off the queue.
    if row.sold and not row.cancelled and not row.refusal then
        row.refusal, row.blockReason = true, "item_absent"
    end
    -- A held error the server's answer never overtook: the listing still up is the
    -- cancel refused.
    if row.heldError ~= nil and not row.refusal and not row.cancelled and not row.gone then
        refuseOnList(self, row, row.heldError)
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
    }, row.stamps)
    if outcome == "failed" then
        receipt(self, "task_blocked", row.taskUid,
            { reasonCode = row.blockReason or "client_refused" }, row.stamps)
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
                -- Absent on a legacy cancel of an unbid listing, whose only cost is
                -- the deposit no read answers: no fabricated zero.
                cancelCostCopper = row.cancelCostCopper,
                refundedDepositCopper = refunded,
            })
        end
        receipt(self, "task_completed", row.taskUid, {}, row.stamps)
        -- Counted for the section's head on the observation too, so "3 cancelled"
        -- never counts a press the game did not act on.
        lane.cancelled = lane.cancelled + 1
        -- A delivered price read before this may still count the listing just taken down.
        if callable(self.AHPostNoteCancelled) then
            pcall(self.AHPostNoteCancelled, self, row.itemId, row.variant)
        end
    end

    -- Numbered, so two cancels that ended alike — two of a bulk poster's identical
    -- stacks, one after the other — are two outcomes to the surface that watches for a
    -- NEW one, not one outcome it already saw (UI/CancelScan.lua settleCancel).
    lane.settled = (lane.settled or 0) + 1
    lastOutcome = {
        serial = lane.settled,
        outcome = outcome,
        reasonCode = reasonCode,
        -- The lane's own word for a failure (AHCancelBlockText), which the surface says.
        blockReason = outcome == "failed" and (row.blockReason or "client_refused") or nil,
        -- The red error's own code behind a failure it settled, which the wire's receipt
        -- has no field for.
        clientError = row.clientError,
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
    watchMoney(self, false)
    return outcome
end

--- Seconds since the last cancel call this lane made on this visit, or nil.
function BBB:AHCancelSincePress()
    local now = frameClock()
    if now == nil or lane.cancelAt == nil or now < lane.cancelAt then return nil end
    return now - lane.cancelAt
end

--- Whether a cancel the client reports now may be one of ours: a call of ours still observed, or
--- made less than an observation window ago (the list can settle it before the event comes).
function BBB:AHCancelRecent()
    if attempt ~= nil and not attempt.done then return true end
    local since = self:AHCancelSincePress()
    return since ~= nil and since < math.max(0, tonumber(BBB.AH_CANCEL_OBSERVE_TIMEOUT) or 10)
end

--- Whether a cancel of ours is out: its call made and its observation window still open.
function BBB:AHCancelObserving()
    return attempt ~= nil and not attempt.done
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
    if auctionId ~= nil then lane.leaving[auctionId] = true end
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

--- The modern house's red error while a cancel is armed or waiting (ARM_EVENTS). It
--- names no auction and no request, so only an auction the server no longer holds
--- settles the attempt at once (cancelErrorKind); a code any request can carry is held
--- for the window, where the server's own answer (`AUCTION_CANCELED`, or the listing
--- leaving the owned list) settles it first and the deadline otherwise reads it as the
--- cancel refused (refuseOnList). The code rides on the outcome
--- (`AHCancelOutcome().clientError`).
function BBB:OnAHCancelShowError(_event, code)
    local row = attempt
    if not row or row.done or row.auctionId == nil then return end
    local kind = cancelErrorKind(code, row)
    if kind == "held" then
        row.heldError = tonumber(code)
    elseif kind == "refused" and refuseOnList(self, row, code) then
        settleAttempt(self)
    end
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
        -- The listing left before the purse showed its fee: the window waits for the purse
        -- (OnAHCancelPurseMoved) or its own deadline, never books on the unmoved reading.
        if feeUnseen(attempt) then
            watchMoney(self, true)
            return
        end
        settleAttempt(self)
    elseif attempt.sold then
        settleAttempt(self)
    end
end

--- The purse moving. It settles only a window whose listing has already left and whose
--- fee the purse now shows; on its own a purse moving is no cancel.
function BBB:OnAHCancelPurseMoved(_event)
    if not attempt or attempt.done then return end
    countMoves(attempt)
    if not attempt.gone or feeUnseen(attempt) then return end
    settleAttempt(self)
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

-- Cancel the addressed listing. **Call this from inside the OnClick handler of a button
-- the player pressed, and from nowhere else.** The revalidation issues no query: the list
-- the client holds is read again in the click (`readOwnedNow`), and only a client that
-- cannot read it now, or a listing whose bid it has not answered for, asks, for the next
-- click to cancel against. `opts` carries
-- `{ index, auctionId, itemName }`, `auctionId` the auction the press shows, and
-- `shownCostCopper`; answers whether the call was issued, the result or the refusal word, and
-- the diff or guard behind a refusal.
function BBB:AHCancelConfirm(taskUid, opts)
    opts = opts or {}
    local index = countOf(opts.index)
    if index == nil then return false, "validation_failed" end
    -- One window at a time: a cancel still waiting on the game's answer would lose its result
    -- and its ledger row to this press's attempt.
    if attempt ~= nil and not attempt.done then return false, "client_busy" end

    -- Check 1. The plan is readable and this row is still the row it compiled. The
    -- lane's own local task has no plan to be stale against.
    local stamps = nil
    if not isLocalCancel(taskUid) then
        stamps = ActionKit.planStamps(self, taskUid)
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

    -- Check 3a. The auction on screen. Nothing is cancelled under another one's name.
    local proposal, another = resolvedRow(taskUid, index, opts.auctionId)
    if another then return false, "listing_gone", { reason = "listing_gone" } end

    -- Check 3b. The market reading the proposal stands on. A search result cannot arrive
    -- inside this click, so a reading past the arming window (AHCancelReadingMaxAge), or
    -- one being read again, stops the press with no call and no receipt: the surface asks
    -- for the re-read (AHCancelRecheck), and only a later press cancels, on the verdict
    -- that reading reaches. Never a cancel over a lowest the house may no longer hold.
    if proposal ~= nil and readingStale(self, proposal) then
        return false, "price_stale", { reason = "price_stale" }
    end

    -- Check 4. The adapter's own live revalidation.
    local prepared, refusal = self:AHCancelPrepare({
        taskUid = taskUid,
        taskRevision = stamps and stamps.taskRevision or nil,
        index = index,
        auctionId = opts.auctionId,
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

    -- Check 4c. The cost the pane SHOWED is the most this click may pay, on both houses:
    -- a bid makes a cancel cost money on either, and paying a figure the player never
    -- saw is spending their gold unshown. On the modern house a bid landing between the
    -- paint and the click raises the cost, so the click stops with the diff and the
    -- repaint shows the new cost. A caller that passes no shown figure is held to zero.
    do
        local notice = prepared.costNotice
        local shown = countOf(opts.shownCostCopper) or 0
        -- A bid the client's list may not hold yet leaves the cost it quotes unread
        -- (OnAHCancelBidReceived): the press stops on it and asks for the list, which the next
        -- press reads.
        if prepared.generation == "modern" and unreadBids[prepared.auctionId] ~= nil then
            self:AHOwnedRead({ force = true })
            receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
            return false, "revalidation_diff", { reason = "revalidation_diff",
                diff = { field = "cancelCost", was = shown, now = nil } }
        end
        -- A cost the client would not tell is not a cost of nothing.
        if type(notice) == "table" and notice.kind == "unread" then
            receipt(self, "task_blocked", taskUid, { reasonCode = "adapter_unsupported" })
            return false, "adapter_unsupported", { reason = "adapter_unsupported",
                sentence = self:AHCancelBlockText("adapter_unsupported") }
        end
        prepared.shownCostCopper = shown
        local charged = (type(notice) == "table" and notice.kind == "cost"
            and countOf(notice.copper)) or 0
        if charged > shown then
            local diff = { field = "cancelCost", was = shown, now = charged }
            receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
            return false, "revalidation_diff", { reason = "revalidation_diff", diff = diff }
        end
    end

    local token, armReason = self:ArmAction("cancel", prepared)
    if not token then return false, armReason or "validation_failed" end

    -- The plan's stamps as they stand at the press, frozen for every receipt this attempt
    -- writes: an outcome settling after the list expired or a live slot replaced it is
    -- still about the plan the player pressed under (ActionKit.taskReceipt's frozen
    -- stamps; AHBuy freezes its attempt's the same way).
    local frozen = stamps and { planSequence = stamps.planSequence,
        taskRevision = stamps.taskRevision, deviceRef = stamps.deviceRef } or nil

    -- The attempt receipt goes out BEFORE the protected call, because after it the
    -- only honest thing to say is "we do not know": it is the record that a listing
    -- MAY now be gone.
    receipt(self, "action_attempted", taskUid, {}, frozen)

    attempt = {
        taskUid = taskUid,
        stamps = frozen,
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
    -- The purse is followed for the whole window, so a movement that is not this cancel's
    -- keeps its figure out of the refund (refundedDeposit).
    attempt.moneySeen = attempt.moneyBefore
    watchMoney(self, true)
    -- The window can close INSIDE the call: the modern client announces its own
    -- cancel synchronously and our handler settles on it. So the attempt is held
    -- locally and every write past this point asks whether it is still the open one.
    local pending = attempt
    local function stillOpen()
        return attempt ~= nil and attempt == pending and not attempt.done
    end

    lane.cancelAt = frameClock()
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

    -- The queue stays: only the listing this press cancelled leaves it (by its auction id
    -- on the modern house); every other row keeps its verdict and the next proposal arms
    -- for the next press. On the legacy house each row below is found again by what its
    -- listing is when the owner list's update lands (reconcileQueue).
    local cancelledRow = resolvedRow(taskUid, index)
    if prepared.auctionId ~= nil and lane.leaving[prepared.auctionId] == nil then
        lane.leaving[prepared.auctionId] = frameClock() or true
    end
    if cancelledRow ~= nil then
        cancelledRow.cancelledOnClient = true
        -- Kept on the open window, so a refusal the server answers later can put the
        -- row back (OnAHCancelShowError).
        if stillOpen() then attempt.entry, attempt.sweep = cancelledRow, scan end
    end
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
