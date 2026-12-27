-- The cancel lane: it reads the player's own listings, judges each against the market, and makes
-- the cancel call for a press. It asks for the owned list itself and keeps its list events on a
-- private frame, because AceEvent binds one callback per addon and event.

local _, BBB = ...

-- ── Switches and bounds ─────────────────────────────────────────────────────

-- The lane's kill switch: off, it refuses with a word the section has a sentence for.
BBB.AH_CANCEL_ENABLED = BBB.AH_CANCEL_ENABLED ~= false

-- Seconds an owned read may be old when a cancel is confirmed against it. The confirmation reads
-- the client's own list again inside the click, which needs no query. A sweep starts from any read
-- of this visit.
BBB.AH_OWNED_REVALIDATE_MAX_AGE = BBB.AH_OWNED_REVALIDATE_MAX_AGE or 2

-- Seconds to wait on an unanswered owned query before asking again: the client's throttled-message
-- system can drop an answer.
BBB.AH_OWNED_QUERY_GRACE = BBB.AH_OWNED_QUERY_GRACE or 4

-- Seconds one completed owned read stands in for another.
BBB.AH_OWNED_DEBOUNCE = BBB.AH_OWNED_DEBOUNCE or 2

-- How many "results still assembling" answers one visit may skip before the lane reads anyway. The
-- client may never call its list full.
BBB.AH_OWNED_PENDING_SKIP_MAX = BBB.AH_OWNED_PENDING_SKIP_MAX or 3

-- Bounds the walk as well as the stored rows, because the client's count can be bogus and the event
-- fires on every post, cancel, sale and expiry. An auction past it is never checked or cancelled
-- here, so it stands far over what one character has been seen to list (900).
BBB.AH_OWNED_MAX_ROWS = BBB.AH_OWNED_MAX_ROWS or 2000

-- A run's own search ceiling, within what is left of the visit's budget. Where no visit budget
-- binds (Retail and WoW Forever) the worklist is the bound.
BBB.AH_CANCEL_SCAN_MAX_SEARCHES = BBB.AH_CANCEL_SCAN_MAX_SEARCHES or 60

-- How long one item's market reading stands in for a new search: the search is per item, so a
-- second listing, or a check that starts again between cancels, reuses it. On Retail and WoW Forever
-- Rescan is the player asking the house, and reads every item anew; elsewhere it reuses a reading
-- too, rather than spend the visit's searches. The row still shows the reading's age.
BBB.AH_CANCEL_READING_REUSE = BBB.AH_CANCEL_READING_REUSE or 300

-- Seconds a search may stand unanswered before the section says that the auction house is holding
-- it. A healthy one answers in well under a second.
BBB.AH_CANCEL_SEARCH_STALL = BBB.AH_CANCEL_SEARCH_STALL or 10

-- How the player's own check makes way for the player (Retail and WoW Forever, `standAside`): the
-- seconds it sends nothing after a cancel press while another listing is ready to cancel, and the
-- share of the message window it leaves alone, one part in this many.
BBB.AH_CANCEL_CHECK_REST_SECONDS = BBB.AH_CANCEL_CHECK_REST_SECONDS or 5
BBB.AH_CANCEL_CHECK_FREE_SHARE = BBB.AH_CANCEL_CHECK_FREE_SHARE or 3

-- How many queue rows may carry a live market figure: the row in flight and the next to confirm. On
-- Retail and WoW Forever every proposal carries one besides (`applyLicence`).
BBB.AH_LOWEST_VISIBLE_ROWS = BBB.AH_LOWEST_VISIBLE_ROWS or 2

-- ── Small helpers ───────────────────────────────────────────────────────────

local ActionKit = BBB.ActionKit

local function callable(value)
    return type(value) == "function"
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    return pcall(fn, ...)
end

-- Nil where the client has neither clock, never 0: a constant 0 would coalesce every read and call
-- an old one fresh.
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

-- The server clock's whole second, or nil. A date, unlike the frame clock, so a surface can age it.
local function serverSecond(self)
    local ok, now = guarded(self.ServerNow, self)
    now = ok and tonumber(now) or nil
    if now == nil or now ~= now or now < 1 or now >= 2 ^ 53 then return nil end
    return math.floor(now)
end

-- A finite, non-negative integer, or nil. NaN is truthy and defeats every comparison, and a
-- fraction would walk a prefix of the list.
local function countOf(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- Copper, with 0 for anything unusable: 0 already means "nobody has bid".
local function copperOf(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if n >= 2 ^ 53 or n ~= math.floor(n) then return 0 end
    return n
end

-- A time-left band, 1 to 4, or nil where the row states none. Never defaults to 1 (Short), or the
-- `expiring` rule would propose every unread row.
local function bandOf(value)
    local n = tonumber(value)
    if n == nil or n ~= n then return nil end
    if n < 1 then return 1 elseif n > 4 then return 4 else return n end
end

-- The item id and suffix of a key such as `i:2589` or `i:2589:12`. Any other key answers nil, so
-- its row is refused and never matched by item id alone.
local function parseItemKey(key)
    if type(key) ~= "string" then return nil, nil end
    local id, suffix = key:match("^i:(%d+):(%d+)$")
    if id then return tonumber(id), tonumber(suffix) end
    id = key:match("^i:(%d+)$")
    if id then return tonumber(id), nil end
    return nil, nil
end

-- A money leaf is `{copper, source}`, or `{reason}` where there is none; that must not read as
-- zero.
local function leafCopper(leaf)
    if type(leaf) ~= "table" then return nil end
    return countOf(leaf.copper)
end

-- ── Lane state (this session only, never saved) ─────────────────────────────
local eventFrame = nil
local ownedEventsArmed = nil
-- Which outcome events this client let us register. A client without `AUCTION_CANCELED` is still
-- observed through the owned list.
local writeEventsArmed = {}
-- Forward declarations: these are called above the place that defines them.
local armOwnedEvents
local armCancelWriteEvents, onCancelOwnedRefreshed
local visitSource = "own"

-- Our own view of the visit, where no other module can answer. Nil: no auction house seen yet this
-- session.
local visitOpen = nil

-- Whether the collector's query of this visit is still out. Its completion event serves our read
-- too, so the lane waits for it and sends no second query.
local visitQueryOutstanding = false

local ownedSnapshot = nil
local ownedInFlight = false
local ownedSkips = 0
local ownedRefusals = 0
-- By auction id, for an event whose new bid is not read yet: the bid before it, whether a query sent
-- before it may still answer with the old one, and how many queries had gone out by then.
local unreadBids = {}

-- One table, because Lua allows a chunk 200 locals. `visit` and `serial` stamp each stored read;
-- `pendingStart` is a scan press waiting for this visit's list, `pendingAnew` whether it was a
-- Rescan; `readings` are this lane's and the post lane's, by house, item and variant, and outlive
-- the visit; `swept` holds the tasks already swept, so that another press starts at the top;
-- `passed` is what a pass cut short has checked, by task, for the next visit (`leavePass`);
-- `focus` and `focusNext` are the `index` of a queue row; `leaving` holds this visit's cancelled
-- auctions by id; `bids` are those of the last read of the client's list, taken at `bidsEpoch`.
local lane = { visit = 0, pendingStart = nil, startRefusal = nil, queryAt = nil,
    readings = {}, cancelled = 0, serial = 0, queueBuilds = 0,
    focus = nil, focusNext = nil, ranked = {}, swept = {}, passed = {}, bids = {}, bidsEpoch = 0,
    leaving = {} }
local startScan, reconcileQueue

-- Counters the confirmation compares: a legacy cancel names a position in a list the server
-- rebuilds, so it must know that no list update came between. They only rise, so two updates never
-- read as none.
local ownedEpoch, listEpoch, pageEpoch = 0, 0, 0

local scan = nil
local queue = {}

-- ── The visit predicate ─────────────────────────────────────────────────────

local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

-- Nil means that no frame we know exists. Callers must not read it as closed, which would abandon a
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

-- True, false, or nil for "cannot tell". The scanner answers first, or this lane's own view of the
-- visit on a client that loads no scanner; then the game's frame.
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

local function generationOf(self)
    local ok, verdict = guarded(self.WorkflowActionGeneration, self)
    if ok and type(verdict) == "string" then return verdict end
    return "unknown"
end

-- `SortAuctionSetSort` orders the next query; `SortAuctionApplySort` would re-sort the list the
-- player is looking at, so never call it. The player can re-sort the owner list with no event.
local function pinOwnerSort()
    if BBB.SCAN_PIN_SORT == false then return false end
    if not callable(_G.SortAuctionSetSort) then return false end
    local ok = BBB.ClientCallAll(_G.SortAuctionSetSort, "owner", "unitprice", false)
    return ok and true or false
end

-- A client without the predicate counts as ready.
local function modernOwnedReady()
    local ns = _G.C_AuctionHouse
    local probe = type(ns) == "table" and ns.HasFullOwnedAuctionResults or nil
    if not callable(probe) then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

-- `buyoutCopper` is the price of the whole stack, `unitCopper` of one.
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
        -- In `ServerNow` seconds, where the client states seconds.
        endsAt = o.endsAt,
        saleStatus = (tonumber(o.saleStatus) == 1) and 1 or 0,
        link = o.link,
        -- The modern item key's suffix (0 or nil for none), item level and crafted stats (Retail
        -- 12.2.0): the version a gear listing is searched by.
        itemSuffix = o.itemSuffix,
        itemLevel = o.itemLevel,
        craftedSecondaryStat1 = o.craftedSecondaryStat1,
        craftedSecondaryStat2 = o.craftedSecondaryStat2,
        -- A listing with a bid only: its modern buyout is nil, its legacy one 0.
        noBuyout = buyout <= 0 or nil,
        -- Carried from the read, because an id read again from a list that moved could name another
        -- auction. Nil on legacy, which cancels by index.
        auctionId = o.auctionId,
        unitCopper = (count > 0) and math.floor(buyout / count) or 0,
    }
end

-- Every client read is contained: another addon may have left a table over one of these globals,
-- and a raise would cost the whole read.
local function readLegacyOwned()
    if not callable(_G.GetNumAuctionItems) then return nil, "owned_unreadable" end
    local ok, rawNum = BBB.ClientCallAll(_G.GetNumAuctionItems, "owner")
    if not ok then return nil, "owned_unreadable" end
    local num = countOf(rawNum)
    if num == nil then return nil, "owned_unreadable" end
    local cap = BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 2000)
    -- `#rows` does not grow while rows are dropped, so a bogus count needs a bound of its own.
    local walk = math.min(num, cap * 4)
    local rows, incomplete = {}, false
    -- Rows with no item, or with no quantity while unsold.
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
        -- For a sold row the same call answers the seconds until its mail arrives, not a band.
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
    -- Rows answered and none readable means an incomplete read, never "nothing posted".
    return rows, nil, incomplete or (#rows == 0 and dropped > 0)
end

-- Buyouts are stack totals here, while the modern client's `buyoutAmount` is the price of one.
local function readModernOwned()
    local cap = BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 2000)
    local ok, list, _, complete = pcall(BBB.ReadModernOwnedList, cap)
    if not ok or type(list) ~= "table" then return nil, "owned_unreadable" end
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
                -- The link names the random suffix, by which the worklist matches a suffixed task.
                link = type(row.itemLink) == "string" and row.itemLink or nil,
                itemSuffix = tonumber(row.itemKey.itemSuffix),
                itemLevel = tonumber(row.itemKey.itemLevel),
                craftedSecondaryStat1 = tonumber(row.itemKey.craftedSecondaryStat1),
                craftedSecondaryStat2 = tonumber(row.itemKey.craftedSecondaryStat2),
                -- The same derivation as the collector's, so that both use the 1 to 4 scale.
                band = BBB.OwnedAuctionTimeLeftBand(row),
                endsAt = BBB.OwnedAuctionEndsAt(row, now),
                saleStatus = row.status,
                auctionId = row.auctionID })
        elseif not (itemId and itemId > 0) or tonumber(row.status) ~= 1 then
            dropped = dropped + 1
        end
    end
    return rows, nil, complete ~= true or (#rows == 0 and dropped > 0)
end

-- Whether the lane's own owned query may still be answered; past the grace the client dropped it.
local function waitStanding(now)
    if not (ownedInFlight or visitQueryOutstanding) then return false end
    if now == nil or lane.queryAt == nil then return true end
    return now - lane.queryAt < math.max(0, tonumber(BBB.AH_OWNED_QUERY_GRACE) or 4)
end

-- The state of the one module that queries the modern owned list, or nil on another house.
local function modernAsker(self)
    if not callable(self.OwnedAuctionsAsk) then return nil end
    local ok, state = guarded(self.OwnedAuctionsState, self)
    if not ok or type(state) ~= "table" or state.arm ~= "modern" then return nil end
    return state
end

-- Asks the client for the player's own listings. It arms no timer: on the modern house the asker
-- repeats a query that is lost or held. `opts.force` skips only the coalescer. Answers whether a
-- read started, else a refusal; `in_flight` means one is already coming.
function BBB:AHOwnedRead(opts)
    opts = opts or {}
    if BBB.AH_CANCEL_ENABLED ~= true then return false, "adapter_disabled" end
    local generation = generationOf(self)
    if generation ~= "legacy" and generation ~= "modern" then
        return false, "wrong_generation"
    end
    -- Here as well as at the visit, because the client's generation can settle in between, and a
    -- read with no registered event would hang.
    armOwnedEvents(self)
    -- Nil is "cannot tell" and must not refuse, or a client whose frame we cannot probe would never
    -- be read.
    if self:AHVisitOpen() == false then return false, "house_closed" end
    local now = frameClock()
    if not waitStanding(now) then ownedInFlight, visitQueryOutstanding = false, false end
    if ownedInFlight then return false, "in_flight" end
    if visitQueryOutstanding then return false, "visit_query" end
    -- A read with no stamp is never coalesced, or the lane would hold it for the whole session.
    if not opts.force and ownedSnapshot and now and ownedSnapshot.at then
        local age = now - ownedSnapshot.at
        if age >= 0 and age < math.max(0, tonumber(BBB.AH_OWNED_DEBOUNCE) or 2) then
            return false, "coalesced"
        end
    end
    if generation == "legacy" then
        if not callable(_G.GetOwnerAuctionItems) then return false, "adapter_unsupported" end
        pinOwnerSort()
        -- Contained, because a raise here would be swallowed by the event dispatch and leave the
        -- lane waiting for an answer to no query.
        if not BBB.ClientCallAll(_G.GetOwnerAuctionItems) then
            return false, "adapter_unsupported"
        end
        -- The confirmation counts requests too: one in flight is about to replace the list an index
        -- points into.
        pageEpoch = pageEpoch + 1
    else
        local asker = modernAsker(self)
        if asker ~= nil then
            -- An ask already out or waiting is the read this lane wants, so it sends no second one.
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

-- Whether the stored list may be behind. First answer: a fresher read is coming, or the game's
-- events named an auction this list lacks or a cancelled one it still holds. Second: whether that
-- read has been asked for; false while another addon's run has to rest first. Third, when none of
-- the above settles it: whether the list lacks an auction that sold before any read listed it.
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

--- Whether the list a page waits for is not coming: this visit asked for it, and no ask is out or
--- to come (OwnedAuctions.lua `asking`), so nothing says it is still being read. A change at the
--- house or the player's next press asks again. False where no asker serves the house.
function BBB:AHOwnedReadLost()
    local asker = modernAsker(self)
    return asker ~= nil and asker.houseOpen == true and asker.lastReason ~= nil
        and asker.asking == false
end

-- Whether the client announced an auction since the last read that `rows` does not list.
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

--- What the lane last read, as a fresh copy so that no caller can reach the lane's own table; nil
--- when nothing was read this session. `current`: it was read on this visit. `pending`, `coming`
--- and `soldUnread` are ownedPending's three answers. With `soldUnread` an empty list must not say
--- that nothing is posted.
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

--- Seconds since the stored read. Nil where there is no read or no clock: treat that as "unknown",
--- never as zero.
function BBB:AHOwnedAge()
    if type(ownedSnapshot) ~= "table" then return nil end
    local now = frameClock()
    if now == nil or ownedSnapshot.at == nil then return nil end
    local age = now - ownedSnapshot.at
    if age < 0 then return 0 end
    return age
end

local function noteBids(rows)
    local bids = {}
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        if row.auctionId ~= nil then bids[row.auctionId] = row.bidCopper end
    end
    lane.bids, lane.bidsEpoch = bids, ownedEpoch
end

local function storeOwned(generation, rows, incomplete)
    local truncated = (generation == "modern" and not modernOwnedReady())
        or #rows >= BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 2000)
    lane.serial = lane.serial + 1
    -- A sold row stays on the owner list until its mail arrives.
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

-- After a skipped read, one more ask on a timer, so that an idle visit still gets its read without
-- a click. Each one's answer is a skip or a stored read, so the skip budget bounds them.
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
        -- The event path's budget, spent here too: a visit with no completion event would otherwise
        -- never spend it.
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

function BBB:OnAHCancelOwnedUpdate(_event)
    ownedInFlight = false
    visitQueryOutstanding = false
    -- Bumped before every refusal below: the list moved, whether or not this read is kept.
    ownedEpoch = ownedEpoch + 1
    local generation = generationOf(self)
    if generation == "modern" and not modernOwnedReady() then
        -- The client is still assembling the set. Past the budget it is read anyway and stored as
        -- truncated.
        if ownedSkips < math.max(0, tonumber(BBB.AH_OWNED_PENDING_SKIP_MAX) or 3) then
            ownedSkips = ownedSkips + 1
            armSkipFollowUp(self)
            -- Not stored, but its bids are noted for a bid's event to compare against.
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
    -- No rows with the frame shut may mean only that the client dropped the list, and storing that
    -- would erase the player's listings.
    if #rows == 0 and self:AHVisitOpen() == false then
        ownedRefusals = ownedRefusals + 1
        return
    end
    -- No rows from an incomplete read is refused up to the same budget, then stored, so that the
    -- visit has a read at all.
    if #rows == 0 and incomplete
        and ownedSkips < math.max(0, tonumber(BBB.AH_OWNED_PENDING_SKIP_MAX) or 3) then
        ownedSkips = ownedSkips + 1
        ownedRefusals = ownedRefusals + 1
        armSkipFollowUp(self)
        return
    end
    -- Only a whole read restores the budget; one stored because it ran out leaves it spent for the
    -- visit.
    local complete = not incomplete and (generation ~= "modern" or modernOwnedReady())
    if complete then ownedSkips = 0 end
    storeOwned(generation, rows, incomplete)
    -- The row cap can truncate a complete answer, but a visible bid that rose still counts. One that
    -- did not rise was on the list before its event, once the asker has asked again since.
    if generation == "modern" and complete then
        local asker = modernAsker(self)
        local sends = asker and asker.sends or 0
        for id, mark in pairs(unreadBids) do
            local bid = lane.bids[id]
            if bid ~= nil then
                if mark.early then mark.early = nil
                elseif bid > mark.before or sends > mark.sends then unreadBids[id] = nil end
            end
        end
    end
    -- A listing that sold, ended or was cancelled in the game's own window leaves the queue here.
    pcall(reconcileQueue, self)
    -- Only after a stored read: a listing missing from a list we refused proves nothing.
    onCancelOwnedRefreshed(self)
    -- The post lane is told here, because an event frame of its own could run before this read is
    -- stored.
    local postRefreshed = self.OnAHPostOwnedRefreshed
    if callable(postRefreshed) then pcall(postRefreshed, self) end
    -- A scan the player pressed for before the list arrived. It searches and ranks; it cancels
    -- nothing.
    local pending = lane.pendingStart
    if pending ~= nil and self:AHVisitOpen() ~= false then
        lane.pendingStart = nil
        -- `chained`: this read's own query may have shut the gate, so the sweep waits instead of
        -- reading that as someone else's traffic.
        pcall(startScan, self, pending, true, lane.pendingAnew)
    end
end

--- A bid on one of the player's listings (modern house). The client's list may take it at this
--- event or only with the next owned query, and `GetCancelCost` follows that list. If the list
--- already shows a higher bid than the one last read, it is up to date; otherwise a press waits for
--- an answer sent after this event.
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
    -- A query already out can still answer with the previous bid, and so can another window's query
    -- between two unread bids, so that first answer does not count.
    local early = prior ~= nil or waitStanding(frameClock())
        or (asker ~= nil and asker.outstanding == true)
    unreadBids[id] = { before = before, early = early, sends = asker and asker.sends or 0 }
end

-- ── The rule arms ───────────────────────────────────────────────────────────

-- `lowest` leaves out the player's own listings: with them in, it would equal the player's own
-- price and nothing would ever be proposed. `item` holds the task's own values for the item, which
-- override the rule's.
local function cancelVerdict(self, row, rule, item, lowest)
    if type(row) ~= "table" or type(rule) ~= "table" then return "unavailable" end
    local kind = rule.kind
    if kind == "all" then return "propose" end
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
        -- A listing that states no time left was not checked, which is not the same as not
        -- expiring.
        local own = tonumber(row.timeLeftBand)
        if own == nil then return "unavailable" end
        if own <= band then return "propose" end
        return "not_expiring"
    end
    if kind == "undercut" then
        -- Nobody else is selling.
        if lowest == nil then return "top_listed" end
        if row.unitCopper <= lowest then return "top_listed" end
        -- Spares the deposit of a cancel over a trifling undercut. The player's own rule sets it to
        -- zero on Retail and WoW Forever (`localThreshold`).
        local threshold = leafCopper(item and item.u) or leafCopper(rule.undercutCopper) or 0
        if (row.unitCopper - lowest) > threshold then return "propose" end
        return "within_threshold"
    end
    return "unavailable"
end

-- What a listing looked like when it was judged, compared again at the press. The link tells legacy
-- listings apart that match in everything else.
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

-- Answers the cells that differ, for the refusal to show the player.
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

-- The cells of a legacy listing that never change; a bid can land and the time left runs down. A
-- row is found again by these after the list moved, and the full fingerprint is still compared at
-- the press.
local function identityOf(row)
    if type(row) ~= "table" then return nil end
    return table.concat({ tostring(row.itemId), tostring(row.link), tostring(row.count),
        tostring(row.buyoutCopper) }, "\1")
end

-- The copper at stake, by which the sweep orders its rows.
local function riskOf(row, lowest)
    if lowest ~= nil and row.unitCopper > lowest then
        return (row.unitCopper - lowest) * row.count
    end
    return row.unitCopper * row.count
end

-- ── The sweep ───────────────────────────────────────────────────────────────

-- The version a gear listing is searched by, where the item id alone does not address it: the
-- suffix (WoW Forever, 0 for plain gear), the house key (Retail), and the tag its readings and page
-- ledger are kept under.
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
            -- The house does not treat an item it still addresses by id alone as gear.
            if callable(BBB.AHSearchKeyVerdict) and BBB:AHSearchKeyVerdict(row.itemId) == "proceed" then
                return nil
            end
        end
        return suffix, nil, "s" .. suffix
    elseif ok and version == "retail" and callable(BBB.AHSearchHouseKey) then
        local key = BBB:AHSearchHouseKey({ itemID = row.itemId, itemLevel = row.itemLevel,
            itemSuffix = row.itemSuffix, craftedSecondaryStat1 = row.craftedSecondaryStat1,
            craftedSecondaryStat2 = row.craftedSecondaryStat2 }, row.itemId)
        if key == nil then return nil end
        local first, second = key.craftedSecondaryStat1, key.craftedSecondaryStat2
        local crafted = (first or second) and ":" .. (first or 0) .. ":" .. (second or 0) or ""
        if key.itemLevel == 0 and key.itemSuffix == 0 and crafted == "" then return nil end
        return nil, key, "k" .. key.itemLevel .. ":" .. key.itemSuffix .. crafted
    end
    return nil
end

-- `every`: the player's own check takes each auction up, however few items `action` can name.
local function buildWorklist(action, rows, every)
    local wanted, anything = {}, every and { { entry = {} } } or nil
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
        local candidates = (row.saleStatus ~= 1) and (anything or wanted[row.itemId]) or nil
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

local function rankedPosition(ranked, index)
    if index == nil then return nil end
    for position, entry in ipairs(ranked) do
        if entry.index == index then return position end
    end
    return nil
end

-- At most `AH_LOWEST_VISIBLE_ROWS` rows carry a market figure: the one the press stands on, the one
-- after it, then the first of the queue. On Retail and WoW Forever every proposal carries its own
-- as well. Answers whether any figure changed.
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

-- Cancelling a listing with a bid costs a fee, and it may still sell at that bid.
local function carriesBid(entry)
    return type(entry.fingerprint) == "table" and copperOf(entry.fingerprint.bidCopper) > 0
end

-- The order of the player's own check (Retail and WoW Forever): a listing keeps the place where it
-- first appeared, so no row moves under the pointer. While it runs only listings to cancel appear;
-- at its end those with a bid follow, then the rest.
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

-- Proposals first, then by copper at stake. On Retail and WoW Forever a proposal with a bid follows
-- the others, because the surface never arms it by itself.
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
            -- `propose` means "undercut" only under the `undercut` rule; under `expiring` the
            -- listing is about to run out.
            ruleKind = entry.ruleKind,
            -- The bait setting the verdict was reached under, or false for none.
            bait = entry.bait,
            -- What the bait rule skipped: a count and a percent, no price.
            passed = entry.verdict ~= "unavailable" and entry.passed or nil,
            timeLeftBand = entry.timeLeftBand,
            endsAt = entry.endsAt,
            -- Units others list below this price, whether the house showed only part of them, and
            -- units at this very price.
            cheaper = entry.cheaper,
            cheaperMore = entry.cheaperMore,
            tied = entry.tied,
            -- Only for `left_alone`: what a vendor pays for one.
            vendorCopper = entry.vendorCopper,
            -- A legacy row the owner list no longer holds. It is never pointed at another listing,
            -- so it cannot be cancelled until a Rescan finds it.
            moved = entry.moved and true or nil,
            -- The market is being read again, and nothing cancels on this row until it answers.
            rechecking = entry.rechecking and true or nil,
            -- Modern house: tells this listing from another alike in every other cell.
            auctionId = entry.auctionId,
            -- When the market behind the verdict was read, by the server clock.
            checkedAt = entry.verdict ~= "unavailable" and entry.checkedAt or nil,
            -- WoW Forever's suffix, so that a hover shows this version and not the base item.
            houseSuffix = entry.houseSuffix,
            -- A pane leaves a listing with a bid out of what it proposes until the player picks it.
            bid = carriesBid(entry) or nil,
        }
        queue[index] = model
    end
    lane.ranked = rows
    applyLicence()
    -- The tab's number counts by this queue, and an answer can land while the section is hidden.
    if callable(BBB.UndercutsChanged) then BBB:UndercutsChanged() end
end

-- Passes no `family`: that key suppresses repeats of facts about the whole family, so one task's
-- `throttled` would hide the next task's.
local function blockReceipt(self, taskUid, reason)
    local stateOk, plan = guarded(self.WorkflowPlanState, self)
    if not stateOk or type(plan) ~= "table" then return false end
    -- From the plan's own record: the server refuses a row with a revision the plan does not have.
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

local sweepNext, judgeAgain

-- The search rule answers `throttled` for a running market scan and for a spent budget alike. The
-- first passes by itself; the second only by reopening the auction house, and the section must say
-- which.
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

-- Ends the run, keeping its rows and the reason. It arms no timer.
local function stopScan(self, reason, blocked)
    if not scan then return end
    scan.running = false
    scan.reason = reason
    scan.searchAt = nil
    if blocked then blockReceipt(self, scan.taskUid, blocked) end
    -- Read the list again, with no query, before showing the verdicts: a long sweep outlasts the
    -- age a confirmation accepts, and listings may have sold meanwhile.
    if reason ~= "house_closed" and reason ~= "stopped" and self:AHVisitOpen() ~= false
        and readOwnedNow(self) then
        pcall(reconcileQueue, self)
    end
    rebuildQueue()
end

-- The bait setting a reading was judged under. A reading judged under another one is not reused.
local function baitSetting()
    if not callable(BBB.BaitPercent) then return false end
    local ok, percent = pcall(BBB.BaitPercent, BBB)
    return ok and percent or false
end

-- Until the client has loaded an item, it cannot say what a vendor pays for it.
local function itemLoaded(itemId)
    local items = _G.C_Item
    local ok, held = guarded(type(items) == "table" and items.IsItemDataCachedByID or nil, itemId)
    return ok and BBB.PlainValue(held) == true
end

-- The player's own check on Retail and WoW Forever ignores cheaper listings that bring less than a
-- vendor pays, because our own Post never follows them. Answers what it passed and the first price
-- that counts, or nil where it passes nothing. Second, what is still unknown: "item" (the vendor
-- price) or "steps" (the prices past those a vendor outbids).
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

-- A proposal that rests only on a listing whose owner is not known reads "could not be checked",
-- because that owner may be the player's own alt.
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

-- Units others list below `own` counted from the price `from`, whether the house showed only part
-- of them, and units at `own` itself.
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

-- Without a reading the listing could not be checked.
local function applyReading(self, entry, row, reading)
    local verdict, lowest, past, unknown = "unavailable", nil, nil, nil
    if reading ~= nil then verdict, lowest, past, unknown = judge(self, row, entry.item, reading) end
    entry.verdict, entry.reading, entry.vendorUnread = verdict, reading, unknown == "item" or nil
    entry.unchecked = reading == nil or nil
    entry.lowestCopper = lowest
    entry.lowestAt = reading and reading.at or nil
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
    -- Only the undercut rule's verdict rests on the market reading.
    entry.checkedAt = reading and type(scan.rule) == "table" and scan.rule.kind == "undercut"
        and reading.checkedAt or nil
    entry.cheaper, entry.cheaperMore, entry.tied = nil, nil, nil
    if reading ~= nil and reading.steps ~= nil and verdict ~= "unavailable" then
        entry.cheaper, entry.cheaperMore, entry.tied = counted(reading.steps, row.unitCopper,
            entry.lowestCopper)
    end
end

-- `reading` is nil for a listing that could not be checked. `batch`: more follow at once, so the
-- caller rebuilds the queue at the end.
local function resolveItem(self, work, reading, batch)
    local entry = {
        taskUid = scan.taskUid,
        itemId = work.row.itemId,
        -- The row's key in this run: its place in the list the run began with, or a number of its
        -- own for an auction that joined later.
        index = work.number or work.row.index,
        count = work.row.count,
        ownUnitCopper = work.row.unitCopper,
        timeLeftBand = work.row.timeLeftBand,
        endsAt = work.row.endsAt,
        ruleKind = type(scan.rule) == "table" and scan.rule.kind or nil,
        order = #scan.resolved + 1,
        fingerprint = fingerprintOf(work.row),
        auctionId = work.row.auctionId,
        -- Where the listing stands now on the legacy owner list, which `CancelAuction` takes. It
        -- moves when the list moves, while `index` stays the row's key.
        ownerIndex = work.row.index,
        -- The task's own entry, kept so that the verdict can be reached again over new numbers.
        item = work.item,
        -- The variant from the listing's own link, or from the task's key where the link names
        -- none.
        variant = work.suffixId,
        houseSuffix = work.houseSuffix,
        houseKey = work.houseKey,
        version = work.version,
        noBuyout = work.row.noBuyout,
    }
    applyReading(self, entry, work.row, reading)
    scan.resolved[#scan.resolved + 1] = entry
    if entry.verdict == "propose" then scan.proposed = scan.proposed + 1 end
    if entry.verdict == "unavailable" then scan.unavailable = scan.unavailable + 1 end
    -- A legacy row built from an older read is found again in the newer one before anyone can press
    -- on it.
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

-- `build` is false where the sweep's own ending rebuilds the queue next.
local function settleBatch(self, build)
    if scan.rematch then
        scan.rematch = nil
        pcall(reconcileQueue, self)
    end
    if build then rebuildQueue() end
end

-- The house a reading is of, as the key it is kept under: on Retail and WoW Forever the player's
-- own market where the open house is positively that one, else this visit alone (a goblin house, or
-- one the addon cannot name, whose listings another visit's house need not share).
local function houseOf(self)
    if BBB.FIRST_OPEN ~= true then return "visit" .. lane.visit end
    for _, asked in ipairs({ "IsNeutralAuctionHouse", "IsUnidentifiedAuctionHouse" }) do
        if callable(self[asked]) then
            local ok, other = pcall(self[asked], self)
            if not ok or other == true then return "visit" .. lane.visit end
        end
    end
    local ok, market = guarded(self.AHPostTermsMarketKey, self)
    return ok and type(market) == "string" and market or "visit" .. lane.visit
end

-- The market reading for one work item, or nil where none is fresh enough to stand in for a
-- search (BBB.AH_CANCEL_READING_REUSE). Kept by the house it was read at, the item and the
-- variant the search is asked with, so a reading is only ever reused for the listings the same
-- search would have answered for.
local function readingKeyOf(itemId, suffixId, version)
    local key = tostring(itemId) .. ":" .. tostring(suffixId or 0)
    if version ~= nil then key = key .. ":" .. version end
    return key
end

local function readingKey(work)
    return readingKeyOf(work.row.itemId, work.suffixId, work.version)
end

local function freshReading(self, work)
    local reading = lane.readings[houseOf(self) .. "|" .. readingKey(work)]
    if type(reading) ~= "table" or reading.bait ~= baitSetting() then return nil end
    local now = frameClock()
    if now == nil or reading.at == nil then return nil end
    local age = now - reading.at
    -- Zero switches the reuse off.
    local bound = math.max(0, tonumber(BBB.AH_CANCEL_READING_REUSE) or 300)
    if bound <= 0 or age < 0 or age > bound then return nil end
    -- One older than the player's own post of that version says nothing of who has gone under it since
    -- (Retail and WoW Forever; AHPost.lua steps.keptSnap).
    if BBB.FIRST_OPEN == true and callable(self.AHPostLastPostedAt) then
        local posted = self:AHPostLastPostedAt(work.row.itemId,
            work.houseSuffix or work.houseKey and work.houseKey.itemSuffix)
        if posted ~= nil and reading.checkedAt ~= nil and posted >= reading.checkedAt then return nil end
    end
    return reading
end

-- A reading taken now: `{ lowest, known, passed, steps }` (lowestOf, stepsOf; none of them for
-- "nobody else is selling"), stamped, and kept under the house and `key` where the client has a
-- clock to age it by.
local function takeReading(self, key, reading)
    reading.at, reading.checkedAt = frameClock(), serverSecond(self)
    reading.bait = baitSetting()
    if reading.at ~= nil then lane.readings[houseOf(self) .. "|" .. key] = reading end
    return reading
end

-- Readings too old to stand in for a search go as a visit starts.
local function dropOldReadings()
    local now, bound = frameClock(), tonumber(BBB.AH_CANCEL_READING_REUSE) or 300
    for key, reading in pairs(lane.readings) do
        if now == nil or now < reading.at or now - reading.at > bound then lane.readings[key] = nil end
    end
end

-- This house's readings go, every item's or `itemId`'s alone.
local function dropReadings(self, itemId)
    local prefix = houseOf(self) .. "|" .. (itemId and tostring(itemId) .. ":" or "")
    for key in pairs(lane.readings) do
        if key:sub(1, #prefix) == prefix then lane.readings[key] = nil end
    end
end

--- The player bought some of `itemId` (AHPost.lua BBB:AHPostNoteBought): what was read of it before is not what
--- is left. No check rests on it and no press cancels over it (readingStale); the words on the page stay till
--- the item is read again.
function BBB:AHCancelNoteBought(itemId)
    dropReadings(self, itemId)
    for _, entry in ipairs(scan ~= nil and scan.resolved or {}) do
        if entry.itemId == itemId and entry.reading ~= nil then entry.reading.overtaken = true end
    end
end

-- Whether the visit a search went out at is over: a walk the house closed on answers with the pages it had
-- read, and none of it is a reading of the house open next.
local function visitOver(self, visit)
    return lane.visit ~= visit or self:AHVisitOpen() == false
end

-- The same answer prices the item on the bags list, so a listing cancelled over it is not looked
-- up again to post (AHPost.lua BBB:AHPostTakeAnswer).
local function shareAnswer(self, request, ok, result, reason)
    if callable(self.AHPostTakeAnswer) then
        pcall(self.AHPostTakeAnswer, self, request, ok, result, reason)
    end
end

local function unitOf(row)
    if type(row) ~= "table" then return nil end
    local count = countOf(row.count) or 0
    local buyout = countOf(row.buyoutCopper)
    if count <= 0 or buyout == nil then return nil end
    return math.floor(buyout / count)
end

-- What the bait rule skipped, for a surface to say: the units, and how many percent they stand
-- under the price that counts. Never a price.
local function passedNote(bait)
    if type(bait) ~= "table" then return nil end
    local units, percent = tonumber(bait.farUnits or bait.units), tonumber(bait.percent)
    if units == nil or percent == nil then return nil end
    return { units = units, percent = percent }
end

-- The lowest price among other sellers, the lowest whose owner the client named, and what the bait
-- rule skipped. `rows` is already ranked by unit price, without the player's own and bid-only
-- listings. `hasAllInfo` is false where the client had not loaded the owner.
local function lowestOf(result)
    if type(result) ~= "table" or type(result.rows) ~= "table" then return nil, nil end
    local lowest = unitOf(result.rows[1])
    if lowest == nil then return nil, nil end
    -- A bait far under the market undercuts nobody: the first price past it counts.
    if callable(BBB.BaitOfSearchResult) then
        local ok, bait = pcall(BBB.BaitOfSearchResult, BBB, result)
        local wall = ok and type(bait) == "table" and tonumber(bait.wallCopper) or nil
        if wall ~= nil and wall > lowest then
            local note = passedNote(bait)
            if not bait.wallUnread then return wall, wall, note end
            -- The owner at that price is unknown: take the first listing at or over it whose owner
            -- is named.
            for _, row in ipairs(result.rows) do
                local unit = type(row) == "table" and row.hasAllInfo ~= false and unitOf(row)
                    or nil
                if unit ~= nil and unit >= wall then return wall, unit, note end
            end
            return wall, nil, note
        end
        -- A run of cheap units, and only the player sells near their price: the first price another
        -- seller holds past the run counts, or none.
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

-- The price steps of other sellers, cheapest first, for the player's own check on Retail and WoW
-- Forever. `more`: the house showed only part of its listings, or the steps were cut at
-- `STEPS_MAX`. `reach`: every price below it was read.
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

local function answerOf(result)
    local lowest, known, passed = lowestOf(result)
    return { lowest = lowest, known = known, passed = passed, steps = stepsOf(result) }
end

-- Whether an answer says nothing of what others ask. With no row to go by, only the search's own word
-- that nobody sells the item counts (`soldOut`): the rows may all have been of another version or
-- unread, or the house may not have called its answer whole.
local function saysNothing(result)
    if type(result) ~= "table" then return true end
    -- A lowest that the bait rule dropped is still an answer.
    if type(result.rows) == "table" and unitOf(result.rows[1]) ~= nil then return false end
    return result.soldOut ~= true
end

local function gateRecheckSeconds()
    local seconds = tonumber(BBB.AHC_LEGACY_MIN_INTERVAL)
    if seconds == nil or seconds ~= seconds or seconds <= 0 then
        seconds = tonumber(BBB.AHC_THROTTLE_RECHECK)
    end
    if seconds == nil or seconds ~= seconds or seconds <= 0 then seconds = 1 end
    return seconds
end

-- The legacy `CanSendAuctionQuery()` stays shut briefly after every query, so the sweep waits and
-- asks for the same listing again. A gate still shut past `AHC_RESPONSE_TIMEOUT` is someone else's
-- traffic and stops the sweep.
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
        -- Someone else's search holds the slot now, and sending ours would cancel it.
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

-- Why the player's own check may send no search now, and the seconds until it looks again (nil: at
-- the surface's next call). Nil where nothing holds it.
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
    -- The house shuts its gate while it owes our own market scan an answer, so the scan is named. A
    -- request it never answers leaves the gate open.
    if shut then
        local houseOk, house = guarded(self.ReplicateScanState, self)
        if houseOk and type(house) == "table" and house.requested == true and house.read ~= true then
            return "scan", 1
        end
    end
    -- A search left over from the check this one replaced gives way by itself.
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

-- One timer at a time. It sends a search or nothing, and never touches a listing.
local function holdCheck(self, run, why, wait)
    run.held = why
    run.gateSince = why == "gate" and (run.gateSince or frameClock()) or nil
    if wait == nil or run.holdToken ~= nil then return end
    local token = {}
    run.holdToken = token
    local armed = BBB.ClientAfter(wait, function()
        if run.holdToken ~= token then return end
        run.holdToken = nil
        -- No client event would redraw a run that ended or moved here.
        if self:AHCancelScanAdvance() and callable(self.CancelScanRefresh) then
            pcall(self.CancelScanRefresh, self)
        end
    end)
    if not armed then run.holdToken = nil end
end

-- Listings the known prices already call undercut are read first, most copper at stake first.
-- Listings that one search answers for stay together. `from` leaves the part already read alone.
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

-- The search lost its turn, so the check asks for the same listing again.
local LOST_TURN = { combat = true, throttled = true }

-- Answers true, and the next step's `chained`, where the listing was resolved without waiting and
-- the caller should take the next step.
local function sweepStep(self, chained)
    if not scan or not scan.running then return false end
    local run = scan
    -- An item already read at this house, recently enough, is resolved from that reading
    -- with no search (AH_CANCEL_READING_REUSE). A run of such listings is resolved in one
    -- pass and the queue built once after it.
    local work
    local reused = false
    while true do
        work = scan.work[scan.index]
        -- A listing that left the player's list meanwhile is not worth a search.
        while work ~= nil and not reconcileQueue(self, work.row) do
            scan.total = math.max(0, scan.total - 1)
            scan.index = scan.index + 1
            work = scan.work[scan.index]
        end
        local reading = work ~= nil and freshReading(self, work) or nil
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
        -- The pass is over: the next visit starts at the head, however many auctions came in.
        lane.passed[scan.taskUid] = nil
        pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, 1, true)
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
    -- A listing the search refuses by its identity sends nothing, so it is not billed.
    local identityOk, addressable = guarded(self.AHSearchIdentityRefusal, self, {
        itemId = work.row.itemId, suffixId = work.suffixId,
        houseSuffix = work.houseSuffix, houseKey = work.houseKey,
    })
    local billed = not identityOk or addressable ~= false
    if billed and scan.searched >= scan.ceiling then
        return stopScan(self, "budget_spent", "throttled")
    end
    -- Asked before every search, because another lane can spend the shared budget while this sweep
    -- runs.
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed then return stopScan(self, ruleRefusal(self, why), "throttled") end
    -- Pages are counted per visit under the identity asked with. One identity for the whole sweep
    -- would run out, and later items would read as an empty market. An item whose own pages are
    -- spent could not be checked.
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
        -- Lets the section tell a search the game is holding from a sweep at work.
        scan.searchAt = frameClock()
        lane.searches = (lane.searches or 0) + 1
        scan.searchSerial = lane.searches
    end
    -- `AHSearch` calls `onDone` before it returns on a refusal and then also answers false. Without
    -- this flag the listing would be resolved twice.
    local handled, asking, answered, visit = false, true, false, lane.visit
    -- Makes the client load the item, so that its vendor price is known when the answer comes.
    if run.yields and callable(self.VendorSellValue) then
        pcall(self.VendorSellValue, self, work.row.itemId, work.row.link)
    end
    lane.searching = true
    local address = { itemId = work.row.itemId, suffixId = work.suffixId,
        houseSuffix = work.houseSuffix, houseKey = work.houseKey }
    local started = self:AHSearch({
        itemId = work.row.itemId,
        -- Without the variant a suffixed listing would be compared with every version of the item.
        suffixId = work.suffixId,
        houseSuffix = work.houseSuffix,
        houseKey = work.houseKey,
        qty = work.row.count,
        -- The band for a run the player started. A purchase or a post goes before it, while P1's
        -- refresh floor would refuse every listing after the first.
        band = "P0b",
        family = "cancel",
        taskUid = scan.taskUid,
        pageIdentity = pageIdentity,
        runToken = scan.runToken,
        onDone = function(ok, result, reason)
            if handled then return end
            handled = true
            lane.searching = false
            if visitOver(self, visit) then ok, result, reason = false, nil, "ah_closed" end
            shareAnswer(self, address, ok, result, reason)
            -- A run that was stopped or replaced meanwhile must not be touched by this answer.
            if scan ~= run or not run.running then return end
            run.searchAt = nil
            -- The player's own check gives up its turn and goes on by itself.
            if not ok and run.yields and reason ~= "ah_closed" and self:AHVisitOpen() ~= false
                and (LOST_TURN[reason] or (callable(self.AHSearchPreempted)
                    and self:AHSearchPreempted(reason))) then
                run.searched = math.max(0, run.searched - 1)
                return holdCheck(self, run, "search", 0.5)
            end
            -- A search that lost its slot, or that a fight ended, read nothing. The sweep stops with
            -- the cursor on this listing; searching on from here would take the slot straight back,
            -- or be refused for each listing left.
            if not ok and (reason == "combat" or (callable(self.AHSearchPreempted)
                and self:AHSearchPreempted(reason))) then
                return stopScan(self, reason)
            end
            -- The visit ended. The coordinator's word counts too, because the game's frame can
            -- still show while the close event is dispatched.
            if not ok and (reason == "ah_closed" or self:AHVisitOpen() == false) then
                return stopScan(self, "house_closed")
            end
            -- The gate was shut by the sweep's previous search. This one was never sent, so it is
            -- not billed.
            if not ok and chained and reason == "throttled" then
                local gateOk, gateShut = guarded(self.AHGateWaiting, self)
                if gateOk and gateShut == true then
                    scan.searched = scan.searched - 1
                    return awaitGate(self, scan)
                end
            end
            -- The version's auctions an older reading judged go by this one too.
            local again = false
            local function resolve(reading)
                again = BBB.FIRST_OPEN == true and judgeAgain(self, readingKey(work), reading)
                resolveItem(self, work, reading)
            end
            if ok and saysNothing(result) then
                resolveItem(self, work, nil)
            elseif ok then
                resolve(takeReading(self, readingKey(work), answerOf(result)))
            else
                -- `own_auction_only` means that nobody else is selling, which is a reading. A
                -- listing the search cannot address is still decided by every rule that does not
                -- read the market.
                local undercut = type(scan.rule) == "table" and scan.rule.kind == "undercut"
                if reason == "own_auction_only" then
                    resolve(takeReading(self, readingKey(work), {}))
                elseif reason == "item_key_ambiguous" and not undercut then
                    resolveItem(self, work, { at = frameClock() })
                else
                    resolveItem(self, work, nil)
                end
            end
            scan.index = scan.index + 1
            pcall(self.AdvanceWorkflowScanCursor, self, scan.taskUid, scan.index)
            -- Drawn before a click can land on one it cleared.
            if again and callable(self.CancelScanRefresh) then pcall(self.CancelScanRefresh, self) end
            -- An answer inside the call leaves the next listing to the loop in `sweepNext`: calling
            -- it here would nest one call a listing, past Lua's C-call limit on a long run.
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

-- `chained` is false for a run's first search: a gate shut then is someone else's traffic, while
-- one shut between two of our own searches is worth waiting for.
sweepNext = function(self, chained)
    local run, again = scan, true
    while again and scan == run do
        again, chained = sweepStep(self, chained)
    end
end

-- ── The local cancel source ─────────────────────────────────────────────────
--
-- A player with no cancel task still has listings to check, so the lane carries one local task:
-- every listed item, under the `undercut` rule. It writes no receipt and moves no workflow cursor.
BBB.AH_CANCEL_LOCAL_UID = "local:cancel"

local function isLocalCancel(taskUid)
    return taskUid == BBB.AH_CANCEL_LOCAL_UID
end

-- None on Retail and WoW Forever, where sellers cancel and repost over any cheaper listing.
-- Elsewhere the player's own undercut, in whole silver where the house takes no copper.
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

-- A block for the checks of `LocalActionTask`, which takes 200 items at most, as the wire does. The
-- worklist takes every auction up. Without a clock there is no block, because an invented time would
-- pass those checks.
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

local function actionFor(self, taskUid)
    if isLocalCancel(taskUid) then
        local block, why = localCancelBlock(self)
        if not block then return nil, why end
        return self:LocalActionTask("cancel", block)
    end
    return self:WorkflowActionTask(taskUid)
end

-- ── Where a website task's pass goes on ─────────────────────────────────────
--
-- A pass cut short goes on at the next visit, over another list: auctions sell, end, are cancelled
-- and come in at any place. So what it checked is kept by auction for the session, and the saved
-- place, all that the next session has, counts only what of it is still up.

-- By what the listing is on the legacy house, where alike ones stand for each other.
local function passKey(row)
    return row.auctionId or identityOf(row)
end

local function leavePass(self)
    local run = scan
    if run == nil or run.reason == "complete" or isLocalCancel(run.taskUid) then return end
    local seen, count = {}, 0
    local function add(row)
        local key = passKey(row)
        seen[key], count = (seen[key] or 0) + 1, count + 1
    end
    for position = 1, run.start - 1 do add(run.work[position].row) end
    for _, entry in ipairs(run.resolved) do add(entry.fingerprint) end
    -- A Rescan that checked fewer leaves the pass where it stands. One that goes on after `start` holds what the
    -- pass had checked, less what is no longer up.
    local before = lane.passed[run.taskUid]
    if run.start == 1 and before ~= nil and before.count > count then return end
    lane.passed[run.taskUid] = { seen = seen, count = count }
    pcall(self.AdvanceWorkflowScanCursor, self, run.taskUid, count + 1, true)
end

-- Puts the listings the pass has checked first and answers the place after them.
local function goOnAfter(work, seen)
    local checked, rest, met = {}, {}, {}
    for _, item in ipairs(work) do
        local key = passKey(item.row)
        met[key] = (met[key] or 0) + 1
        local part = met[key] <= (seen[key] or 0) and checked or rest
        part[#part + 1] = item
    end
    for position = 1, #work do work[position] = checked[position] or rest[position - #checked] end
    return #checked + 1
end

-- Starts a sweep for one `cancel_scan` task, or answers why not. With no list of this visit the
-- press is held: the list is asked for, the answer is `owned_stale`, and the sweep starts when it
-- arrives. `pressed` is the player's own scan press, a Rescan where the task was already swept on
-- this visit.
function BBB:AHCancelScanStart(taskUid, pressed)
    return startScan(self, taskUid, false, pressed == true and lane.swept[taskUid] ~= nil)
end

local function awaitOwnedList(self, taskUid, anew)
    lane.pendingStart, lane.pendingAnew = taskUid, anew
    lane.startRefusal = nil
    self:AHOwnedRead({ force = true })
    return false, "owned_stale"
end

-- Remembered so that the section can say why the press started nothing.
local function refuseStart(reason)
    lane.pendingStart = nil
    lane.startRefusal = reason
    return false, reason
end

startScan = function(self, taskUid, chained, anew)
    if BBB.AH_CANCEL_ENABLED ~= true then return refuseStart("adapter_disabled") end
    local snapshot = self:AHOwnedSnapshot()
    if snapshot == nil or snapshot.visit ~= lane.visit then
        return awaitOwnedList(self, taskUid, anew)
    end
    -- At a neutral auction house the reason is `wrong_realm` and only `cause` says why; without it
    -- the player would be told that they are on another realm.
    local action, reason, _, cause = actionFor(self, taskUid)
    if not action then
        if cause == "neutral_house" then return refuseStart("neutral_house") end
        return refuseStart(reason or "validation_failed")
    end
    if type(action.rule) ~= "table" then return refuseStart("validation_failed") end
    -- The read lacks an auction the client has since announced, so the press waits for the next
    -- read, once.
    if not chained and announcedUnread(self, snapshot.rows) then
        return awaitOwnedList(self, taskUid, anew)
    end

    local work = buildWorklist(action, snapshot.rows, isLocalCancel(taskUid))
    if #work == 0 then
        refuseStart("no_items")
        -- The player's own check with nothing listed was not refused.
        if isLocalCancel(taskUid) and BBB.FIRST_OPEN == true then lane.startRefusal = nil end
        return false, "no_items"
    end

    -- A visit's first sweep goes on where the pass was cut short, or items past the search budget
    -- would never be reached. A later press is a Rescan and starts at the top.
    local cursorOk, cursor = guarded(self.WorkflowScanCursor, self, taskUid)
    cursor = cursorOk and countOf(cursor) or 1
    local start, first = cursor, lane.swept[taskUid] == nil
    if first and start > 1 and lane.passed[taskUid] ~= nil then
        start = goOnAfter(work, lane.passed[taskUid].seen)
    end
    local restart = start > #work
    if start < 1 or restart or not first then start = 1 end

    -- A Rescan rests on nothing read before it, on Retail and WoW Forever (AH_CANCEL_READING_REUSE).
    anew = anew == true and BBB.FIRST_OPEN == true
    -- A press is refused only where its first step needs a search. The player's own check with
    -- nothing listed yet starts anyway and stands aside; with rows on show it is refused, so that
    -- those stay for a press to cancel.
    local yields = isLocalCancel(taskUid) and BBB.FIRST_OPEN == true
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed and not (yields and #queue == 0) and (anew or freshReading(self, work[start]) == nil) then
        blockReceipt(self, taskUid, "throttled")
        return refuseStart(ruleRefusal(self, why))
    end

    -- Nil means that no visit budget binds, so the run may search its whole worklist.
    local _, _, remaining = self:WorkflowSearchBudget()
    local ceiling = #work
    if type(remaining) == "number" then
        ceiling = math.max(0, tonumber(BBB.AH_CANCEL_SCAN_MAX_SEARCHES) or 60)
        if remaining < ceiling then ceiling = remaining end
    end

    lane.swept[taskUid] = true
    if anew then dropReadings(self) end
    leavePass(self)
    if first and start == 1 then lane.passed[taskUid] = nil end
    if restart or (first and start ~= cursor) then
        pcall(self.AdvanceWorkflowScanCursor, self, taskUid, start, true)
    end
    scan = {
        taskUid = taskUid,
        -- Its verdicts are about this visit's market and nothing later.
        visit = lane.visit,
        rule = action.rule,
        work = work,
        start = start,
        index = start,
        total = #work,
        searched = 0,
        proposed = 0,
        unavailable = 0,
        ceiling = ceiling,
        resolved = {},
        -- The read the worklist was built from.
        snapshotSerial = snapshot.serial,
        yields = yields or nil,
        running = true,
        runToken = "cancel:" .. tostring(taskUid),
        reason = nil,
    }
    queue = {}
    lane.ranked, lane.focus, lane.focusNext = {}, nil, nil
    lane.pendingStart, lane.startRefusal = nil, nil
    if yields then orderWork(self, scan, start) end
    sweepNext(self, chained == true)
    return true, nil
end

--- The surface calls this on every repaint, so a held check goes on once nothing holds it. Answers
--- whether it went on.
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

--- New prices reorder what is still to be read, except the listing whose search is out.
function BBB:AHCancelScanReorder()
    local run = scan
    if run == nil or not run.running or not run.yields then return false end
    orderWork(self, run, run.searchAt ~= nil and run.index + 1 or run.index)
    return true
end

--- Whether every reading behind the player's own check is still fresh enough to be reused.
function BBB:AHCancelScanStands()
    if scan == nil or not scan.yields then return false end
    if not scan.running and scan.reason ~= "complete" then return false end
    local reuse, now = math.max(0, tonumber(BBB.AH_CANCEL_READING_REUSE) or 300), frameClock()
    for _, entry in ipairs(scan.resolved) do
        if not entry.unchecked and (entry.bait ~= baitSetting() or entry.reading.overtaken
            or (now ~= nil and entry.lowestAt ~= nil and now - entry.lowestAt > reuse)) then
            return false
        end
    end
    return true
end

--- Adds auctions that the newest list holds and the player's own check never saw, below the rows
--- that stand, so no row moves. A cancel the house never answered comes back this way once
--- `AHCancelLeaving` lets go of it. Answers whether one was added.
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
    -- A new auction needs a number no row of this run has had, because its place in a list belongs
    -- to one read only. The number goes on the work: the stored read owns the row.
    local before, last = #run.work, 0
    for _, work in ipairs(run.work) do last = math.max(last, work.number or work.row.index) end
    for _, work in ipairs(buildWorklist(action, snapshot.rows, isLocalCancel(run.taskUid))) do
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

--- Also drops a press still waiting for its list.
function BBB:AHCancelScanStop(reason)
    local held = lane.pendingStart ~= nil
    lane.pendingStart = nil
    if not scan then return held end
    stopScan(self, reason or "stopped")
    return true
end

function BBB:AHCancelScanState()
    -- A stop or refusal over the market scan no longer stands once that scan has ended or been
    -- paused.
    local heldStop = scan ~= nil and scan.reason == "scan_running"
    if (heldStop or lane.startRefusal == "scan_running")
        and not (callable(self.AHSweepHold) and (self:AHSweepHold()) == true) then
        if heldStop then scan.reason = "stopped" end
        if lane.startRefusal == "scan_running" then lane.startRefusal = nil end
    end
    local rows = scan and #scan.resolved or 0
    local waited = nil
    local outSince = scan and scan.running and (scan.searchAt or scan.gateSince) or nil
    if outSince ~= nil then
        local now = frameClock()
        if now ~= nil and now >= outSince then waited = now - outSince end
    end
    -- A press held for a list that is not coming is refused, and holds nobody else's work; it still
    -- starts should the list come after all.
    local held = lane.pendingStart ~= nil
    local lost = held and self:AHOwnedReadLost()
    return {
        enabled = BBB.AH_CANCEL_ENABLED == true,
        -- Out of sight the player's own check waits and holds up nobody else's work.
        running = scan ~= nil and scan.running == true and scan.held ~= "hidden",
        yields = scan ~= nil and scan.yields == true,
        -- How many auctions the known prices call undercut that this check has yet to read.
        known = scan ~= nil and scan.known ~= nil and math.max(0, scan.known - scan.index + 1) or 0,
        holding = scan ~= nil and scan.running == true and scan.held or nil,
        taskUid = scan and scan.taskUid or nil,
        total = scan and scan.total or 0,
        scanned = scan and #scan.resolved or 0,
        searched = scan and scan.searched or 0,
        proposed = scan and scan.proposed or 0,
        unavailable = scan and scan.unavailable or 0,
        -- A waiting press comes first, then a refused one where no row is checked, then the last
        -- sweep's ending. A Rescan refused over finished rows is not the section's state;
        -- `startRefusal` still tells it.
        reason = (held and (lost and "owned_unreadable" or "owned_stale"))
            or (rows == 0 and lane.startRefusal)
            or (scan and scan.reason) or lane.startRefusal or nil,
        pending = held and not lost,
        startRefused = lost or not held and lane.startRefusal ~= nil,
        startRefusal = lost and "owned_unreadable" or not held and lane.startRefusal or nil,
        cancelled = lane.cancelled,
        queued = #queue,
        queueBuilds = lane.queueBuilds,
        searchWait = waited,
        searchSerial = scan and scan.searchSerial or nil,
        ownedRows = ownedSnapshot and #ownedSnapshot.rows or 0,
        -- Without the sold rows still waiting for their mail.
        ownedListed = ownedSnapshot and ownedSnapshot.listed or 0,
        ownedTruncated = ownedSnapshot and ownedSnapshot.truncated or false,
        ownedRefusals = ownedRefusals,
        ownedSkips = ownedSkips,
        visitSource = visitSource,
    }
end

--- What the current check says of each auction, by auction id, including those the queue holds back
--- until its end. `checkedAt` is in `ServerNow` seconds. `waits`: the client has yet to load the
--- item, and the listing is judged again when it has. `passed`: what the bait rule skipped.
function BBB:AHCancelVerdicts()
    local out = {}
    for _, entry in ipairs(scan and scan.resolved or {}) do
        if entry.auctionId ~= nil then
            out[entry.auctionId] = { auctionId = entry.auctionId, verdict = entry.verdict,
                rule = entry.ruleKind, bid = carriesBid(entry), checkedAt = entry.checkedAt,
                bait = entry.bait, waits = entry.vendorUnread,
                passed = entry.verdict ~= "unavailable" and entry.passed or nil,
                lowestCopper = entry.verdict == "propose" and entry.lowestCopper or nil }
        end
    end
    return out
end

--- The client named it cancelled on this visit, or its cancel was pressed less than an observation
--- window ago. A list read meanwhile may still hold it.
function BBB:AHCancelLeaving(auctionId)
    local at = auctionId ~= nil and lane.leaving[auctionId] or nil
    if at == nil then return false end
    if at == true then return true end
    local now = frameClock()
    return now == nil or now - at < math.max(0, tonumber(BBB.AH_CANCEL_OBSERVE_TIMEOUT) or 10)
end

--- The queue rows the surface's cancel press stands on and goes to next, by their `index`, or nil.
--- These carry the market figures (`applyLicence`). Answers whether the queue's figures changed, so
--- the surface rereads it only then.
function BBB:AHCancelFocus(index, nextIndex)
    lane.focus = tonumber(index)
    lane.focusNext = tonumber(nextIndex)
    return applyLicence()
end

function BBB:AHCancelQueue()
    local out = {}
    for index, row in ipairs(queue) do
        local copy = {}
        for key, value in pairs(row) do copy[key] = value end
        out[index] = copy
    end
    return out
end

-- Only this lane's own words; `ActionReasonText` and `AHReadyText` hold the others.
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
    -- Registered with the modern completion event, which settles what a bid marks.
    AUCTION_HOUSE_NEW_BID_RECEIVED = "OnAHCancelBidReceived",
    AUCTION_HOUSE_CLOSED = "OnAHCancelVisitClosed",
    -- The browse list moving may move an owner index. `AUCTION_CANCELED` (the client's own
    -- spelling) is the only signal that ties an outcome to one auction.
    AUCTION_ITEM_LIST_UPDATE = "OnAHCancelListUpdate",
    AUCTION_CANCELED = "OnAHCancelAuctionCanceled",
    -- The modern house's red error: how its server refuses a cancel.
    AUCTION_HOUSE_SHOW_ERROR = "OnAHCancelShowError",
    -- Held only while a cancel waits for its outcome. On our own frame, because Gold.lua holds
    -- AceEvent's one slot for it.
    PLAYER_MONEY = "OnAHCancelPurseMoved",
}

-- `AUCTION_CANCELED` is held all session: the modern client can fire it inside the call that asked
-- for the cancel. The other two are held only from the arm until the attempt settles, because
-- Scanner.lua watches for foreign registrations of the first and the second names no auction.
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

-- Only the event of the generation this realm runs, registered again when that verdict changes.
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
    -- `RegisterEvent` raises on an event the client does not know.
    if pcall(frame.RegisterEvent, frame, wanted) then ownedEventsArmed = wanted end
    if ownedEventsArmed == OWNED_EVENTS.modern then
        pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_NEW_BID_RECEIVED")
    end
end

--- Drops the sweep, its queue and the focus, so that no verdict about this visit's market arms a
--- press at a later one. A cancel still waiting on the game keeps its window. Called from every
--- close route and at the next visit's start.
function BBB:AHCancelVisitEnded()
    lane.pendingStart = nil
    if scan == nil then return false end
    if scan.running then stopScan(self, "house_closed") end
    leavePass(self)
    scan = nil
    queue = {}
    lane.ranked, lane.focus, lane.focusNext = {}, nil, nil
    return true
end

function BBB:OnAHCancelShow()
    visitOpen = true
    ownedSkips = 0
    lane.visit = lane.visit + 1
    lane.pendingStart, lane.startRefusal = nil, nil
    if scan ~= nil and scan.visit ~= lane.visit then self:AHCancelVisitEnded() end
    -- The cancels the head counts are this visit's, and so is a Rescan. Every read of it is newer
    -- than a bid of the last one.
    dropOldReadings()
    lane.cancelled, lane.swept, unreadBids = 0, {}, {}
    lane.cancelAt, lane.leaving, lane.searching = nil, {}, false
    -- Where the scanner answers for the visit, this lane never hears the close, so a read cut short
    -- by it would block every later visit.
    ownedInFlight = false
    lane.followUpArmed = false
    -- The collector queries first at each visit and its answer serves this lane too, so no second
    -- query is sent. Wait only where that query was really wired (`_ownedApi`), or every read of
    -- the visit would be refused. On the modern house the asker sends it.
    local asked = generationOf(self) == "modern" and modernAsker(self) ~= nil
    visitQueryOutstanding = not asked and callable(self.OnOwnedAuctionsShow)
        and (self._ownedApi == "legacy" or self._ownedApi == "modern")
    lane.queryAt = frameClock()
    -- The client publishes its auction API late, so the generation may only be known now.
    armOwnedEvents(self)
    if not visitQueryOutstanding then self:AHOwnedRead({ force = true }) end
end

function BBB:OnAHCancelVisitClosed()
    visitOpen = false
    visitQueryOutstanding = false
    ownedInFlight = false
    self:AHCancelVisitEnded()
end

--- Safe to call again: an AceAddon disable and enable runs it a second time.
function BBB:InitAHCancel()
    buildEventFrame(self)
    armCancelWriteEvents(self)
    -- Do not ask for the generation here. `AHGeneration` keeps its first answer until the auction
    -- house opens, and at login the client has not published its auction API yet.

    -- Priority 35 puts this after the collector's own query (10).
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHCancelShow", 35)

    -- Which source answers whether the auction house is open; `/bbb probe` shows it.
    if callable(self.IsAuctionHouseOpen) then
        visitSource = "scanner"
    elseif callable(self.OnOwnedAuctionsClosed) then
        -- Joins the collector's fan-out: registering the event again would replace its handler.
        visitSource = "fanout"
        pcall(self.AddEventListener, self, "AUCTION_HOUSE_CLOSED",
            "OnAHCancelVisitClosed", 35)
    else
        -- Neither of those modules loaded, so nobody else holds the event.
        visitSource = "own"
        local frame = eventFrame
        if frame ~= nil and callable(frame.RegisterEvent) then
            pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_CLOSED")
        end
    end

    return true
end

-- ── The write half ──────────────────────────────────────────────────────────
--
-- Legacy `CancelAuction(index)` addresses a position in a list the server rebuilds, so every press
-- proves that the row there is still the listing on screen. Modern `C_AuctionHouse.CancelAuction`
-- addresses the auction id. No timer cancels anything.

-- Seconds to wait for the client to say what a cancel did. After that the outcome is `unknown`,
-- never `failed`: a legacy client says nothing at all.
BBB.AH_CANCEL_OBSERVE_TIMEOUT = BBB.AH_CANCEL_OBSERVE_TIMEOUT or 10

-- The website accepts each of these in a `task_blocked` receipt except the last, which names the
-- state where no receipt can be written.
BBB.AH_CANCEL_BLOCK_REASONS = {
    "adapter_disabled", "adapter_unsupported", "wrong_generation", "wrong_character",
    "in_combat", "client_refused", "validation_failed", "revalidation_diff",
    "index_mismatch", "item_absent", "action_blocked", "action_forbidden",
    "receipt_queue_full",
}

local BLOCK_SET = {}
for _, reason in ipairs(BBB.AH_CANCEL_BLOCK_REASONS) do BLOCK_SET[reason] = true end

BBB.AH_CANCEL_UNRECORDED_REASON = "receipt_queue_full"

-- Functions, because the locale files load after this one.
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
    -- These two stop a press and never reach a receipt.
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

-- Why a cancel did not happen; `AHCancelRefusalText` says why a scan is not running.
function BBB:AHCancelBlockText(reason)
    local entry = type(reason) == "string" and BLOCK_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

local function refuse(reason, extra)
    local record = {}
    for key, value in pairs(extra or {}) do record[key] = value end
    record.reason = BLOCK_SET[reason] and reason or "validation_failed"
    return nil, record
end

-- ── The session latch ───────────────────────────────────────────────────────

local armListWatch, disarmListWatch

-- Why the client refused the cancel call this session. Never saved, or it would outlive the patch
-- that fixes it.
local latched = nil
-- Whether the action registry recorded the refusal too. Only then does its "try the button" press
-- lift the latch.
local latchFollowsRegistry = false

-- A mechanism other than `player-executes` means that the player asked to try again.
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

-- A refusal of the modern call. On Retail and WoW Forever the family moves to its guided row through
-- the registry and nothing is latched off, as buying and posting fall back.
local function refused(verdict)
    if BBB.FIRST_OPEN == true then return ActionKit.degrade(BBB, "cancel", verdict) end
    return latch(verdict)
end

-- ── The client surface, feature-detected per generation ─────────────────────

-- Read on every call, because the client publishes its auction API only when the player opens an
-- auction house.
local function modernHouse()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    return ns
end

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
        -- The legacy call is undocumented, so its presence is all a check can tell.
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

-- The game's Classic window shows `floor(bid * AUCTION_CANCEL_COST / 100)`, and the server takes it
-- from the seller. That global can be overwritten by any addon, so a value outside 1 to 100 falls
-- back to the 5% every legacy client ships.
local function legacyCancelFee(bid)
    local client = _G.AUCTION_CANCEL_COST
    local rate = type(client) == "number" and countOf(client) or nil
    if rate == nil or rate < 1 or rate > 100 then rate = 5 end
    return math.floor((copperOf(bid) * rate) / 100)
end

-- A row of the queue has its listing's index and no bid, which the sweep's record of it holds.
local function legacyBidOf(row)
    if type(row) ~= "table" then return 0 end
    if row.bidCopper ~= nil then return copperOf(row.bidCopper) end
    for _, entry in ipairs(scan and scan.resolved or {}) do
        if entry.index == row.index then return copperOf(entry.fingerprint.bidCopper) end
    end
    return 0
end

-- The client could not be asked for the cost. It charges only where there is a bid, so a listing
-- with none costs nothing; anything else is `unread`, which the confirmation refuses.
local function unreadCost(row, id)
    local bid = type(row) == "table" and row.bidCopper or nil
    if bid == nil and id ~= nil then
        for _, owned in ipairs(type(ownedSnapshot) == "table" and ownedSnapshot.rows or {}) do
            if owned.auctionId == id then bid = owned.bidCopper break end
        end
    end
    if bid ~= nil and copperOf(bid) == 0 then return { kind = "none" } end
    return { kind = "unread" }
end

-- What cancelling costs. `kind` is cost, forfeit, deposit, none, unread or pending. The modern fee
-- is the client's `GetCancelCost`, non-zero only with a bid. Legacy always loses the deposit, whose
-- amount no read gives (`forfeit`), and a bid adds the fee. On Retail and WoW Forever the deposit
-- is lost too: `deposit` is its copper where known, and `loses` marks it beside a fee.
function BBB:AHCancelCostNotice(row)
    local generation = generationOf(self)
    if generation == "legacy" then
        local fee = legacyCancelFee(legacyBidOf(row))
        if fee > 0 then return { kind = "cost", copper = fee, forfeit = true } end
        return { kind = "forfeit" }
    end
    local ns = modernHouse()
    local id = type(row) == "table" and row.auctionId or nil
    -- Only while the read is out: a lost query must allow another press.
    if unreadBids[id] and waitStanding(frameClock()) then return { kind = "pending" } end
    if not ns or not callable(ns.GetCancelCost) or id == nil then return unreadCost(row, id) end
    local ok, cost = pcall(ns.GetCancelCost, id)
    local copper = ok and countOf(cost) or nil
    if copper == nil then return unreadCost(row, id) end
    -- Every cancel loses the deposit here. The amount comes from the addon's own record of the
    -- post.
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
    return { kind = "cost", copper = copper, loses = lost or nil, deposit = deposit }
end

-- ── The revalidation ────────────────────────────────────────────────────────

-- Reads the sweep's record, because a queue row carries no fingerprint. `auctionId` is the auction
-- the player sees; the second answer is true where the record is another one.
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

-- The owned rows by auction id, built once a snapshot: every checked row asks at each change of the
-- list, and a seller can have thousands up.
local function ownedById()
    local byId = ownedSnapshot.byId
    if byId == nil then
        byId = {}
        for _, row in ipairs(ownedSnapshot.rows or {}) do
            if row.auctionId ~= nil and byId[row.auctionId] == nil then byId[row.auctionId] = row end
        end
        ownedSnapshot.byId = byId
    end
    return byId
end

-- The listing's current row. Legacy has only a position to go by, so the caller must still compare
-- the fingerprint.
local function liveOwned(built)
    if type(ownedSnapshot) ~= "table" or type(built) ~= "table" then return nil end
    if built.auctionId ~= nil then return ownedById()[built.auctionId] end
    local at = built.ownerIndex or built.index
    for _, row in ipairs(ownedSnapshot.rows or {}) do
        if row.index == at then return row end
    end
    return nil
end

-- Finds every legacy row again, because a cancel, sale or expiry moves each listing below it. A row
-- is matched by what its listing is, most exact first, and each position is claimed once. A row
-- found by identity alone still has its whole fingerprint checked at the press; one not found is
-- marked `unfound` and never pointed at another listing. Answers the rows that sold.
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
        -- `AHCancelAcceptNumbers` must never give such a row another listing's numbers, however
        -- alike.
        entry.unfound = found[entry] == nil or nil
    end
    return sold
end

-- Drops rows whose listing was cancelled, sold or is gone. It never updates a row's numbers: a
-- listing whose bid or time left moved must stop its press and show the difference, and only
-- `AHCancelAcceptNumbers` takes the new ones. With `row` it only answers whether that listing is
-- still there.
reconcileQueue = function(self, row)
    local complete = type(ownedSnapshot) == "table" and not ownedSnapshot.truncated
    -- Only a read that describes every row proves a listing gone.
    local whole = complete and not ownedSnapshot.incomplete
    local function modernListed(entry)
        local live = liveOwned(entry)
        if live ~= nil then return live.saleStatus ~= 1 end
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

-- Which moved cell decides the sentence, in this order. The reasons are those of
-- `UI.DiffReasonText`.
local IDENTITY_REASONS = {
    { cell = "auctionId", reason = "listing_gone" },
    { cell = "saleStatus", reason = "listing_gone" },
    { cell = "itemId", reason = "item_changed" },
    { cell = "link", reason = "item_changed" },
    { cell = "count", reason = "qty_changed", field = "qty", kind = "count" },
    { cell = "buyoutCopper", reason = "price_changed", field = "totalPrice", kind = "money" },
    -- A bid changes what cancelling costs, and the row never showed it.
    { cell = "bidCopper", reason = "bid_changed", field = "bid", kind = "money" },
    { cell = "timeLeftBand", reason = "time_left_changed" },
}

-- `listing` keeps every cell this stop was read from, so that `AHCancelAcceptNumbers` can tell
-- whether they moved again.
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

--- Whether a queue row's listing is still the one the client holds. Called inside the player's
--- click, before any cancel. Answers true, or false and the difference to show. `auctionId` is the
--- auction on screen: another one there means the listing is gone.
function BBB:AHCancelIdentity(taskUid, index, auctionId)
    local at = countOf(index)
    if at == nil then return false, { reason = "listing_gone" } end
    -- The client cannot read its list now, and an older read proves nothing, so the press stops and
    -- its Review press asks for the list.
    if not readOwnedNow(self) then
        local age = self:AHOwnedAge()
        local ceiling = math.max(0, tonumber(BBB.AH_OWNED_REVALIDATE_MAX_AGE) or 2)
        if type(ownedSnapshot) ~= "table" or age == nil or age > ceiling then
            return false, { reason = "identity_unprovable" }
        end
    elseif generationOf(self) == "modern" then
        -- A legacy row keeps its place, so that the stop can name what moved.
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

-- Answers the verdict the record had before.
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
--- check reuses is one a press may cancel on; a sweep's readings would otherwise age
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

-- Only the undercut rule reads the market. Without a clock a reading cannot be aged and counts as
-- fresh.
local function readingStale(self, entry)
    if type(scan) ~= "table" or type(scan.rule) ~= "table" or scan.rule.kind ~= "undercut" then
        return false
    end
    if entry.unchecked then return false end
    if entry.rechecking or entry.reading.overtaken then return true end
    -- A lowest judged under another bait setting is not the one this setting would reach.
    if entry.bait ~= nil and entry.bait ~= baitSetting() then return true end
    local now, at = frameClock(), tonumber(entry.lowestAt)
    if now == nil or at == nil then return false end
    return (now - at) > self:AHCancelReadingMaxAge()
end

--- Whether a press on this listing would stop over an old price, so the surface can refresh it
--- beforehand.
function BBB:AHCancelReadingAged(taskUid, index)
    local at = countOf(index)
    local built = at ~= nil and resolvedRow(taskUid, at) or nil
    return built ~= nil and readingStale(self, built)
end

local function cellsOf(entry)
    return { itemId = entry.itemId, link = entry.fingerprint and entry.fingerprint.link,
        unitCopper = entry.ownUnitCopper, count = entry.count,
        timeLeftBand = entry.timeLeftBand, noBuyout = entry.noBuyout }
end

-- The run's listings of the version `key` names, judged again by `reading`. Answers whether it had one.
judgeAgain = function(self, key, reading)
    local judged = false
    for _, entry in ipairs(scan ~= nil and scan.resolved or {}) do
        if readingKeyOf(entry.itemId, entry.variant, entry.version) == key then
            rejudge(self, entry, cellsOf(entry), reading)
            judged = true
        end
    end
    return judged
end

-- The key this lane keeps a reading of the post lane's search under (`itemId`, `suffixId`,
-- `houseKey`), or nil where its own searches name that version another way.
local function sharedKey(request, result)
    local itemId, suffixId = tonumber(request.itemId), request.suffixId
    if itemId == nil or (suffixId ~= nil and tonumber(suffixId) ~= 0) then return nil end
    -- A commodity is one good whatever its key says beside the id.
    if type(result) == "table" and result.commodity == true then return readingKeyOf(itemId) end
    local cells = request.houseKey or {}
    local version = select(3, houseVersion({ auctionId = 0, itemId = itemId,
        itemLevel = cells.itemLevel, itemSuffix = cells.itemSuffix,
        craftedSecondaryStat1 = cells.craftedSecondaryStat1,
        craftedSecondaryStat2 = cells.craftedSecondaryStat2 }))
    -- The bare id of an item with versions asked for none of them.
    if version ~= nil and request.houseKey == nil then return nil end
    if version == nil and ((cells.itemLevel or 0) ~= 0 or (cells.itemSuffix or 0) ~= 0)
        and BBB:AHSearchKeyVerdict(itemId) ~= "proceed" then
        return nil
    end
    return readingKeyOf(itemId, nil, version)
end

--- The post lane's answer for an item (Retail and WoW Forever), kept as this lane's own reading of
--- that item and version, so the check does not ask the house for it again; every listing already
--- judged by an older one is judged again, and Undercuts drawn anew before a click can land on what
--- it cleared. `request` is that search's own address. Answers whether a listing was judged again: by no
--- answer that is not whole (AHPost.lua BBB:AHPostAnswerWhole).
function BBB:AHCancelTakeAnswer(request, ok, result, reason)
    if BBB.FIRST_OPEN ~= true or not self:AHPostAnswerWhole(ok, result, reason) then return false end
    local key = sharedKey(request, result)
    if key == nil then return false end
    local judged = judgeAgain(self, key, takeReading(self, key, ok and answerOf(result) or {}))
    if judged then
        rebuildQueue()
        if callable(self.CancelScanRefresh) then pcall(self.CancelScanRefresh, self) end
    end
    return judged
end

--- Judges again the listings that waited for the item's vendor price. Answers whether there was
--- one.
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

-- The answer to a re-read, applied to every listing of the item. A search that read nothing (nil)
-- leaves the old reading, still stale. `settled` gets whether a reading landed and the listings
-- that are no longer proposed, by index: an answer ended by a timer raises no event to repaint on.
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

--- Reads the market again for a listing whose press stopped on an old price. It cancels nothing;
--- the player's next press does, if the listing is still undercut. Answers whether a search went
--- out, else the refusal.
function BBB:AHCancelRecheck(taskUid, index, settled, auctionId)
    local at = countOf(index)
    local built, another = nil, nil
    if at ~= nil then built, another = resolvedRow(taskUid, at, auctionId) end
    if not built then return false, another and "listing_gone" or "item_absent" end
    -- The player's own check gives up its turn to this search.
    if (scan.running and not scan.yields) or built.rechecking then return false, "in_flight" end
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed then return false, ruleRefusal(self, why) end
    local sweep = scan
    local key = readingKeyOf(built.itemId, built.variant, built.version)
    local pageIdentity = tostring(taskUid) .. "|" .. key
    -- With its pages spent, a search reads nothing and would look like an empty market.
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
    local handled, read, visit = false, false, lane.visit
    local started, reason = self:AHSearch({
        itemId = built.itemId,
        suffixId = built.variant,
        houseSuffix = built.houseSuffix,
        houseKey = built.houseKey,
        qty = built.count,
        -- The band of a press's own price check.
        band = "P0",
        family = "cancel",
        taskUid = taskUid,
        pageIdentity = pageIdentity,
        onDone = function(ok, result, why2)
            if handled then return end
            handled = true
            if visitOver(self, visit) then ok, result, why2 = false, nil, "ah_closed" end
            shareAnswer(self, { itemId = built.itemId, suffixId = built.variant,
                houseSuffix = built.houseSuffix, houseKey = built.houseKey }, ok, result, why2)
            if ok and not saysNothing(result) and (tonumber(result.pagesRead) or 0) > 0 then
                read = true
                return settleRecheck(self, sweep, key, takeReading(self, key, answerOf(result)),
                    settled)
            end
            -- Nobody else is selling.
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

--- Only where a re-read needs words of its own, else nil.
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

--- "Check the new numbers": takes the listing's current cells as the row's own, so that the next
--- press agrees to what is on screen. If they moved again since `shown`, nothing is taken and the
--- new difference is answered. A legacy row that is not on the list is marked moved. The words are
--- `listing_gone`, `listing_moved` (a Rescan finds it) and `numbers_moved`.
function BBB:AHCancelAcceptNumbers(taskUid, index, shown, auctionId)
    local at = countOf(index)
    if at == nil or not scan or scan.taskUid ~= taskUid then return false, "listing_gone" end
    -- The answer comes with a later event; this click uses the last read.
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
    -- Compared with what the stop showed, so the time left ticking on does not stop the same bid
    -- twice.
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

local function guardEpochs()
    return { owned = ownedEpoch, list = listEpoch, page = pageEpoch }
end

-- Which counter moved since `taken`, or nil. A read that is too old counts, because then too the
-- index may no longer be that listing.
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

-- A cancel whose result cannot be recorded is refused before it is armed.
local function receiptRoom(self)
    if not callable(self.WorkflowReceiptCapacity) then return true end
    local ok, capacity = guarded(self.WorkflowReceiptCapacity, self)
    if not ok or type(capacity) ~= "table" then return true end
    if capacity.full ~= true then return true end
    return false, { rows = capacity.rows, cap = capacity.cap }
end

-- Everything the cancel call needs, checked against the client now, or nil and the refusal.
-- `request` is `{ taskUid, taskRevision, index, auctionId, action }`.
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

    -- A task's scope is only realm and faction, so the character rides in the action block.
    -- `MatchesPlayerRegionCharacterKey` compares it, because the site writes the key with the
    -- realm's display name.
    local action = request.action
    local character = type(action) == "table" and action.character or nil
    if character ~= nil then
        if not (callable(BBB.MatchesPlayerRegionCharacterKey)
            and BBB:MatchesPlayerRegionCharacterKey(character)) then
            return refuse("wrong_character", { character = character })
        end
    end

    -- The local task writes no receipt.
    if not isLocalCancel(request.taskUid) then
        local room, capacity = receiptRoom(self)
        if not room then return refuse("receipt_queue_full", capacity) end
    end

    local built = resolvedRow(request.taskUid, index, request.auctionId)
    if not built then return refuse("item_absent") end
    local live = liveOwned(built)
    if not live then return refuse("item_absent") end

    -- Any difference stops the press and names what moved.
    local moved = fingerprintDiff(built.fingerprint, fingerprintOf(live))
    if moved then
        return refuse("revalidation_diff", {
            diff = { kind = "listing_changed", fields = moved,
                was = built.fingerprint, now = fingerprintOf(live) },
        })
    end

    -- Checked again inside the click.
    local drift = guardDrift(self, guardEpochs())
    if drift then return refuse("index_mismatch", { guard = drift }) end

    -- The game's Classic window enables Cancel only while this answers true, so nil is a no as
    -- well. A sold auction waiting for its mail is one it refuses.
    if generation == "legacy" and callable(_G.CanCancelAuction) then
        local ok, allowed = pcall(_G.CanCancelAuction, live.index)
        if not ok or not allowed then
            return refuse("client_refused", { gate = "CanCancelAuction" })
        end
    end

    if generation == "modern" then
        local ns = modernHouse()
        if live.auctionId == nil then return refuse("item_absent") end
        -- The row is still on the list, so a no is the game refusing, for example a sold auction
        -- waiting for its mail. No answer is no yes.
        if callable(ns.CanCancelAuction) then
            local ok, allowed = pcall(ns.CanCancelAuction, live.auctionId)
            if not ok or BBB.PlainValue(allowed) ~= true then
                return refuse("client_refused", { gate = "C_AuctionHouse.CanCancelAuction" })
            end
        end
    end

    return {
        family = "cancel",
        taskUid = request.taskUid,
        taskRevision = request.taskRevision,
        generation = generation,
        -- On legacy, where the listing stands now; a cancel above it may have moved it since the
        -- sweep.
        index = generation == "legacy" and live.index or index,
        auctionId = live.auctionId,
        itemId = live.itemId,
        -- As a post reads it (AHPost.lua), because the Ledger keeps an item's rows together by name.
        itemName = select(2, guarded(self.AHSearchItemName, self, live.itemId)),
        -- The version as the post lane files it, 0 for plain gear and nil where it cannot be told.
        suffix = built.houseSuffix or built.houseKey and built.houseKey.itemSuffix or built.variant,
        count = live.count,
        unitCopper = live.unitCopper,
        totalCopper = live.buyoutCopper,
        character = character,
        fingerprint = fingerprintOf(live),
        guard = guardEpochs(),
        costNotice = self:AHCancelCostNotice(live),
    }
end

-- ── The one protected call ─────────────────────────────────────────────────
--
-- Reached only from a real OnClick. Every cancel call of this file is in here.

-- The client's verdict is read through the pending-action token, so another addon's refusal at the
-- same moment does not switch this one off.

-- Every way the game may name the modern call in a refusal. UI/CancelScan.lua's press hears a late one by it.
BBB.AH_CANCEL_CALLS = { "C_AuctionHouse.CancelAuction", "CancelAuction",
    "C_AuctionHouse.CancelAuction()", "CancelAuction()" }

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

    -- The client may have settled on another generation since the arm.
    if callable(BBB.WorkflowActionArmHolds) and prepared.armToken then
        local ok, holds, reason = pcall(BBB.WorkflowActionArmHolds, BBB, prepared.armToken)
        if ok and holds ~= true then
            return commitRefusal(prepared, reason or "wrong_generation")
        end
    end
    if ActionKit.inCombat("open") then return commitRefusal(prepared, "in_combat") end

    -- The last check before the call: on legacy a moved list would cancel another of the player's
    -- listings.
    local drift = guardDrift(BBB, prepared.guard)
    if drift then return commitRefusal(prepared, "index_mismatch", { guard = drift }) end

    if prepared.generation == "legacy" then
        local fn = _G.CancelAuction
        if not callable(fn) then return commitRefusal(prepared, "adapter_unsupported") end
        -- From the bid this click proved, and set before the call so that the ledger books it.
        -- Without a bid only the deposit is lost, which no read gives, so no fee is recorded.
        local fee = legacyCancelFee(type(prepared.fingerprint) == "table"
            and prepared.fingerprint.bidCopper or 0)
        local cost = fee > 0 and fee or nil
        if type(attempt) == "table" and not attempt.done and attempt.taskUid == prepared.taskUid then
            attempt.cancelCostCopper = cost
        end
        local token = ActionKit.armCall(BBB, prepared.taskUid, "CancelAuction")
        -- From here on an error of ours loses only the game's answer (BBB:AHCancelConfirm).
        prepared.sent = true
        -- The legacy call is undocumented, so one argument is an assumption and a raise is caught.
        local called, answered = pcall(fn, prepared.index)
        local verdict = ActionKit.refusalVerdict(BBB, token)
        if verdict then
            latch(verdict)
            return commitRefusal(prepared, verdict, { call = "CancelAuction" })
        end
        if not called then
            -- The call does not work as assumed. Off for this session only, so a client patch can
            -- fix it.
            latch("adapter_unsupported")
            return commitRefusal(prepared, "adapter_unsupported",
                { call = "CancelAuction" })
        end
        if answered == false then
            return commitRefusal(prepared, "client_refused", { call = "CancelAuction" })
        end
        -- A legacy cancel says nothing either way; the observation window decides.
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
    -- A bid may have landed since the check, and the ledger must book what the client charges.
    local cost = nil
    if callable(ns.GetCancelCost) then
        local ok, quoted = pcall(ns.GetCancelCost, prepared.auctionId)
        if ok then cost = countOf(quoted) end
    end
    -- A cost the client stopped telling since that check is not zero.
    local untold = cost == nil and unreadCost(prepared.fingerprint, prepared.auctionId).kind == "unread"
    if untold or (cost ~= nil and shown ~= nil and cost > shown) then
        return commitRefusal(prepared, "revalidation_diff", {
            diff = { field = "cancelCost", was = shown, now = cost } })
    end
    -- Before the call, because the client can announce the cancel inside it.
    if type(attempt) == "table" and not attempt.done and attempt.taskUid == prepared.taskUid then
        attempt.cancelCostCopper = cost
    end
    local call = "C_AuctionHouse.CancelAuction"
    local token = ActionKit.armCall(BBB, prepared.taskUid, call)
    prepared.sent = true
    local called = pcall(ns.CancelAuction, prepared.auctionId)
    local verdict = ActionKit.refusalVerdict(BBB, token)
    if verdict then
        refused(verdict)
        return commitRefusal(prepared, verdict, { call = call })
    end
    if not called then
        return commitRefusal(prepared, "client_refused", { call = call })
    end
    -- `CancelAuction` returns nothing on the modern house. The answer is `AUCTION_CANCELED`, inside
    -- the call or later.
    return commitResult(prepared, nil, {
        call = call, outcome = "unknown", cancelCostCopper = cost,
    })
end

-- ── The adapter ─────────────────────────────────────────────────────────────

local function adapterEnabled()
    -- Off after the client refused the call, until the player asks to try again.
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

-- Records the generation the arm was made under, which the commit checks. No secure frame is
-- involved.
local function arm(prepared)
    if type(prepared) ~= "table" then return false end
    prepared.armToken = ActionKit.armCall(BBB, prepared.taskUid, nil)
    -- An arm may stand for `ACTION_ARM_WINDOW_SECONDS`, and the list can move meanwhile.
    armListWatch(BBB)
    return true
end

-- Registered even where the client cannot cancel, so that `describe` gives the reason instead of
-- `not_loaded`.
BBB:RegisterActionAdapter({
    family = "cancel",
    enabled = adapterEnabled,
    describe = describe,
    arm = arm,
    commit = commit,
})

-- The local task writes none.
local receipt = ActionKit.taskReceipt

-- ── The observation window ──────────────────────────────────────────────────

local lastOutcome = nil
-- By auction, the cancels an error closed, and how many seconds the game may still answer one
-- (`bookRefusedLate`).
local refusedLate = {}
local REFUSED_LATE_SECONDS = 60
local settleAttempt

-- Nil where it cannot be read, never 0: the refund is a subtraction and would book the player's
-- whole balance.
local function purse()
    if not callable(_G.GetMoney) then return nil end
    local ok, money = pcall(_G.GetMoney)
    if not ok then return nil end
    return countOf(money)
end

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

-- Legacy: gone means fewer alike than at the click, not none, because a player can post identical
-- stacks. Modern: the auction id is off a list that describes every row, as in `reconcileQueue`. A
-- sold auction stays on it until its mail arrives, so that is marked `sold`.
local function listingGone(row)
    if row.auctionId ~= nil then
        if type(ownedSnapshot) ~= "table" then return false end
        local live = liveOwned({ auctionId = row.auctionId })
        if live ~= nil and live.saleStatus == 1 then row.sold = true end
        return live == nil and not (ownedSnapshot.truncated or ownedSnapshot.incomplete)
    end
    local now = fingerprintMatches(row.fingerprint)
    if now == nil then return false end
    return now < (tonumber(row.matchesBefore) or 1)
end

-- The server's money update can come after the list's. Until the purse moves, adding the fee back
-- would look like a refund.
local function feeUnseen(row)
    if (tonumber(row.cancelCostCopper) or 0) <= 0 or row.moneyBefore == nil then return false end
    return purse() == row.moneyBefore
end

-- Held only while a cancel waits for its outcome.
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

-- Counts purse movements, at each event and once more at the end for one that raised no event.
local function countMoves(row)
    local now = purse()
    if now == nil or row.moneySeen == nil or now == row.moneySeen then return end
    row.moves = (row.moves or 0) + 1
    row.moneySeen = now
end

-- No client publishes the refund, so it is inferred from the purse, with the fee added back. Nil
-- where the purse moved more than once, fell by more than the fee or could not be read: then it is
-- not this cancel's alone.
local function refundedDeposit(row)
    local after = purse()
    if row.moneyBefore == nil or after == nil or feeUnseen(row) then return nil end
    countMoves(row)
    if (row.moves or 0) > 1 then return nil end
    local delta = after - row.moneyBefore + (row.cancelCostCopper or 0)
    if delta < 0 then return nil end
    return delta
end

-- Nil where this client does not publish the enum.
local function errorCode(name)
    local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
    return type(enum) == "table" and tonumber(enum[name]) or nil
end

-- `AUCTION_HOUSE_SHOW_ERROR` names no auction, and any window or addon can raise it while a cancel
-- waits. These codes can refuse any request, so they are held until the window ends. `ItemNotFound`
-- settles at once: the auction is gone on the server, and waiting would book its sale as a cancel.
local HELD_ERRORS = { "IsBusy", "Unavailable", "DatabaseError", "HasRestriction",
    "RestrictedAccountTrial", "NotEnoughMoney" }

-- Without the enum no code can be told apart, so every one is held.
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

-- Marks the attempt refused where the listing is still on the list, read again now. After
-- `ItemNotFound` its row stays off the queue; after any other refusal it comes back for the player
-- to press again. Answers whether it marked it.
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

-- Closes the open attempt and records its outcome. Safe to call again.
settleAttempt = function(self)
    local row = attempt
    if not row or row.done then
        return lastOutcome and lastOutcome.outcome or nil
    end

    -- The list may have refreshed before our own handler ran.
    if not row.cancelled and not row.gone and row.observedList then
        row.gone = listingGone(row)
    end
    -- It sold while the cancel waited, so it was never cancelled.
    if row.sold and not row.cancelled and not row.refusal then
        row.refusal, row.blockReason = true, "item_absent"
    end
    -- The error was held and the listing is still up: the cancel was refused.
    if row.heldError ~= nil and not row.refusal and not row.cancelled and not row.gone then
        refuseOnList(self, row, row.heldError)
    end
    row.done = true

    local outcome, reasonCode, basis = "unknown", nil, nil
    if row.refusal then
        outcome, reasonCode = "failed", "client_error"
    elseif row.cancelled then
        outcome, basis = "confirmed", "client_event"
    elseif row.gone then
        -- The listing ended, but nothing says that our call ended it, so the result stays `unknown`
        -- and the ledger row carries the weaker basis.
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
    -- Nothing observed, nothing booked.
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
                -- Nil for a legacy listing with no bid: its only cost is a deposit no read gives.
                cancelCostCopper = row.cancelCostCopper,
                refundedDepositCopper = refunded,
            })
        end
        receipt(self, "task_completed", row.taskUid, {}, row.stamps)
        -- Counted on the observation, never on the press.
        lane.cancelled = lane.cancelled + 1
        -- A price read before this may still count the listing just taken down.
        if callable(self.AHPostNoteCancelled) then
            pcall(self.AHPostNoteCancelled, self, row.itemId, row.suffix)
        end
    end

    -- Numbered, so that two identical stacks cancelled in a row are two outcomes to the surface.
    lane.settled = (lane.settled or 0) + 1
    lastOutcome = {
        serial = lane.settled,
        outcome = outcome,
        reasonCode = reasonCode,
        blockReason = outcome == "failed" and (row.blockReason or "client_refused") or nil,
        -- The game's error code, for which the receipt has no field.
        clientError = row.clientError,
        basis = basis,
        taskUid = row.taskUid,
        itemId = row.itemId,
        suffix = row.suffix,
        count = row.count,
        totalCopper = row.totalCopper,
        cancelCostCopper = row.cancelCostCopper,
        refundedDepositCopper = refunded,
    }
    if row.auctionId ~= nil then
        row.endedAt = frameClock()
        refusedLate[row.auctionId] = row.clientError ~= nil and row or nil
        row.closedOn = lastOutcome
    end
    attempt = nil
    disarmListWatch()
    watchMoney(self, false)
    return outcome
end

--- Nil where none was made on this visit.
function BBB:AHCancelSincePress()
    local now = frameClock()
    if now == nil or lane.cancelAt == nil or now < lane.cancelAt then return nil end
    return now - lane.cancelAt
end

--- Whether a cancel the client reports now may be ours. The list can settle ours before the event
--- arrives, so a recent call counts too.
function BBB:AHCancelRecent()
    if attempt ~= nil and not attempt.done then return true end
    local since = self:AHCancelSincePress()
    return since ~= nil and since < math.max(0, tonumber(BBB.AH_CANCEL_OBSERVE_TIMEOUT) or 10)
end

function BBB:AHCancelObserving()
    return attempt ~= nil and not attempt.done
end

function BBB:AHCancelOutcome()
    if lastOutcome == nil then return nil end
    local out = {}
    for key, value in pairs(lastOutcome) do out[key] = value end
    return out
end

--- The game named our call as refused a moment after it had returned (modern house): nothing was cancelled, so
--- the open attempt closes as refused by `word` and its listing is back on the list. Answers whether one was open.
function BBB:AHCancelRefused(word)
    local row = attempt
    if row == nil or row.done or row.auctionId == nil or not refuseOnList(self, row) then return false end
    row.blockReason = word
    settleAttempt(self)
    return true
end

-- An error that names no auction may have closed a cancel that was still on its way. The event names
-- it, so it is booked now; what else moved the purse meanwhile is not known.
local function bookRefusedLate(self, auctionId)
    if auctionId == nil then return end
    local row, open = refusedLate[auctionId], attempt
    refusedLate[auctionId] = nil
    -- A press since on the same auction is the one the event answers.
    if row == nil or (open ~= nil and open.auctionId == auctionId) then return end
    local now = frameClock()
    if now == nil or row.endedAt == nil or now - row.endedAt > REFUSED_LATE_SECONDS then return end
    row.refusal, row.heldError, row.blockReason, row.clientError = nil, nil, nil, nil
    row.done, row.cancelled, row.moneyBefore = false, true, nil
    local own, latest = row.closedOn, lastOutcome
    attempt = row
    settleAttempt(self)
    local waits = open ~= nil and not open.done
    -- The page takes a new outcome for the answer to the latest press.
    if waits or latest ~= own then lastOutcome = latest end
    if not waits then return end
    attempt = open
    armListWatch(self)
    watchMoney(self, true)
end

function BBB:OnAHCancelAuctionCanceled(_event, auctionId)
    -- The event comes before the list is read again, so the row leaves the queue now.
    if auctionId ~= nil then lane.leaving[auctionId] = true end
    if auctionId ~= nil and scan and type(scan.resolved) == "table" then
        for _, entry in ipairs(scan.resolved) do
            if entry.auctionId == auctionId then entry.cancelledOnClient = true end
        end
        pcall(reconcileQueue, self)
    end
    bookRefusedLate(self, auctionId)
    if not attempt or attempt.done then return end
    -- The player may have cancelled another auction in the game's own window meanwhile.
    if attempt.auctionId ~= nil and auctionId ~= nil and auctionId ~= attempt.auctionId then
        return
    end
    attempt.cancelled = true
    settleAttempt(self)
end

--- The error names no auction. A code any request can raise is held: the server's own answer
--- settles the cancel first, and otherwise the end of the window reads it as refused.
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

--- Only counted, for the check inside the click.
function BBB:OnAHCancelListUpdate(_event)
    listEpoch = listEpoch + 1
end

-- Called once the new read is stored.
onCancelOwnedRefreshed = function(self)
    if not attempt or attempt.done then return end
    attempt.observedList = true
    if listingGone(attempt) then
        attempt.gone = true
        -- The listing left before the purse showed the fee, so wait for the purse or the deadline.
        if feeUnseen(attempt) then
            watchMoney(self, true)
            return
        end
        settleAttempt(self)
    elseif attempt.sold then
        settleAttempt(self)
    end
end

--- A purse that moves is no cancel by itself: the listing must be gone too.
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

-- Where the client lacks an event, the other two counters still guard the press.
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

-- Call this only from the OnClick handler of a button the player pressed. It reads the client's own
-- list again with no query; where that fails it asks for the list and stops, and the next press
-- goes on. `opts` is `{ index, auctionId, shownCostCopper }`. Answers whether the call was made, the
-- result or the refusal word, and the difference behind a refusal.
function BBB:AHCancelConfirm(taskUid, opts)
    opts = opts or {}
    local index = countOf(opts.index)
    if index == nil then return false, "validation_failed" end
    -- A second press would take over the open attempt, and the first one's result would never be
    -- recorded.
    if attempt ~= nil and not attempt.done then return false, "client_busy" end

    -- The local task has no plan that could be stale.
    local stamps = nil
    if not isLocalCancel(taskUid) then
        stamps = ActionKit.planStamps(self, taskUid)
        if not stamps then return false, "plan_stale" end
    end

    -- The only way to an action block; it applies the switches, combat, scope and character checks.
    local action, blocked = actionFor(self, taskUid)
    if not action then return false, blocked or "validation_failed" end

    -- Read inside the click, so the row is proven against the very list the call acts on.
    readOwnedNow(self)
    local age = self:AHOwnedAge()
    local ceiling = math.max(0, tonumber(BBB.AH_OWNED_REVALIDATE_MAX_AGE) or 2)
    if ownedSnapshot == nil or age == nil or age > ceiling then
        self:AHOwnedRead({ force = true })
        return false, "owned_stale"
    end

    -- Nothing is cancelled under another auction's name.
    local proposal, another = resolvedRow(taskUid, index, opts.auctionId)
    if another then return false, "listing_gone", { reason = "listing_gone" } end

    -- A search cannot answer inside a click, so an old price stops the press. The surface asks for
    -- a new reading, and a later press goes on from that.
    if proposal ~= nil and readingStale(self, proposal) then
        return false, "price_stale", { reason = "price_stale" }
    end

    local prepared, refusal = self:AHCancelPrepare({
        taskUid = taskUid,
        taskRevision = stamps and stamps.taskRevision or nil,
        index = index,
        auctionId = opts.auctionId,
        action = action,
    })
    if not prepared then
        local reason = refusal and refusal.reason or "validation_failed"
        -- No receipt can be written in that state.
        if reason ~= BBB.AH_CANCEL_UNRECORDED_REASON then
            receipt(self, "task_blocked", taskUid, { reasonCode = reason })
        end
        return false, reason, refusal
    end

    -- The press never pays more than the cost on screen. A caller that shows none is held to zero.
    do
        local notice = prepared.costNotice
        local shown = countOf(opts.shownCostCopper) or 0
        -- The client's list may not hold the newest bid yet, so its cost is unknown: ask for the
        -- list and stop.
        if prepared.generation == "modern" and unreadBids[prepared.auctionId] ~= nil then
            self:AHOwnedRead({ force = true })
            receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
            return false, "revalidation_diff", { reason = "revalidation_diff",
                diff = { field = "cancelCost", was = shown, now = nil } }
        end
        -- A cost the client would not tell is not zero.
        if type(notice) == "table" and notice.kind == "unread" then
            receipt(self, "task_blocked", taskUid, { reasonCode = "adapter_unsupported" })
            return false, "adapter_unsupported", { reason = "adapter_unsupported" }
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

    -- Frozen at the press, because the plan can expire or be replaced before the outcome is known.
    local frozen = stamps and { planSequence = stamps.planSequence,
        taskRevision = stamps.taskRevision, deviceRef = stamps.deviceRef } or nil

    -- Written before the call: from then on the listing may be gone.
    receipt(self, "action_attempted", taskUid, {}, frozen)

    attempt = {
        taskUid = taskUid,
        stamps = frozen,
        itemId = prepared.itemId,
        itemName = prepared.itemName,
        suffix = prepared.suffix,
        count = prepared.count,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.totalCopper,
        auctionId = prepared.auctionId,
        fingerprint = prepared.fingerprint,
        -- One fewer afterwards means that one of several identical stacks has gone.
        matchesBefore = fingerprintMatches(prepared.fingerprint),
        moneyBefore = purse(),
        done = false,
    }
    -- Followed for the whole window, so that another movement is not taken for the refund.
    attempt.moneySeen = attempt.moneyBefore
    watchMoney(self, true)
    -- The modern client can announce the cancel inside the call, which closes the attempt; every
    -- later write checks that it is still open.
    local pending = attempt
    local function stillOpen()
        return attempt ~= nil and attempt == pending and not attempt.done
    end

    lane.cancelAt = frameClock()
    local ok, outcome = self:CommitAction("cancel", token)
    -- An error of ours once the game had the call: the auction may be gone, so it is watched as any other.
    if not ok and outcome == "commit_failed" and prepared.sent then ok, outcome = true, nil end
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

    -- Only the cancelled listing leaves the queue; the others keep their verdicts for the next
    -- press.
    local cancelledRow = resolvedRow(taskUid, index)
    if prepared.auctionId ~= nil and lane.leaving[prepared.auctionId] == nil then
        lane.leaving[prepared.auctionId] = frameClock() or true
    end
    if cancelledRow ~= nil then
        cancelledRow.cancelledOnClient = true
        -- So that a later refusal can put the row back.
        if stillOpen() then attempt.entry, attempt.sweep = cancelledRow, scan end
    end
    pcall(reconcileQueue, self)

    if stillOpen() then
        -- The deadline only decides what to record.
        local timer = _G.C_Timer
        if type(timer) == "table" and callable(timer.After) then
            local seconds = math.max(0, tonumber(BBB.AH_CANCEL_OBSERVE_TIMEOUT) or 10)
            pcall(timer.After, seconds, function()
                if attempt ~= pending then return end
                settleAttempt(BBB)
            end)
        else
            -- Without a timer the attempt closes now, as `unknown`.
            settleAttempt(self)
        end
    end
    return true, outcome
end
