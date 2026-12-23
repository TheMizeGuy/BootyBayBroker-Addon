-- OwnedAuctions.lua — captures the character's own auction listings into
-- entry.auctions, replaced wholesale each capture. Two paths, one predicate
-- (useLegacyOwnedApi) choosing both the query and its completion event:
--   modern: C_AuctionHouse.QueryOwnedAuctions -> OWNED_AUCTIONS_UPDATED -> the owned getters
--   legacy: GetOwnerAuctionItems -> AUCTION_OWNED_LIST_UPDATE -> GetAuctionItemInfo("owner")
-- A row is {itemId, quantity, buyoutCopper, bidCopper, timeLeftBand 1..4, status 0|1}.
-- `at`, `listingsTotal` and `truncated` cross the wire (protocol.rs AuctionCapture), whose
-- schema is strict: an undeclared field rejects the whole chunk.
--
-- The modern arm's asking is consent-free (InitOwnedAuctionAsker, every install) and
-- separate from the store (InitOwnedAuctions, the characters grant): the Dashboard and the
-- cancel lane read the same answers on an install that stores nothing.

local _, BBB = ...

BBB.OWNED_AUCTIONS_MAX = BBB.OWNED_AUCTIONS_MAX or 500

-- Seconds a completed owner-list capture suppresses further re-reads (see coalesce), and
-- the least spacing between two immediate asks.
BBB.OWNED_AUCTIONS_DEBOUNCE = BBB.OWNED_AUCTIONS_DEBOUNCE or 2

-- How many "results still assembling" reads one visit may refuse before reading anyway,
-- on either arm (the modern readiness predicate, the legacy hasAllInfo): a "not yet" that
-- never ends would otherwise silence the lane. Not a paging budget.
BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX = BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX or 3

-- The asker's bounds. A parked ask re-reads the gate every GATE_RECHECK seconds because the
-- ready event may never fire; after GATE_RECHECK_MAX reads the timer stops and the park
-- waits on the ready event alone (never sent blind). A query unanswered after
-- QUERY_DEADLINE seconds is lost and re-sent at most RESEND_MAX times. SETTLE_SECONDS after
-- the last change of a burst one more ask goes out; CONFIRM_MAX more follow while a read
-- contradicts what the client's own events said, then one every TAIL_SECONDS, TAIL_MAX
-- times, while an auction the client announced as created is still missing or a lost read
-- is owed. At most WINDOW_CALLS asks per WINDOW seconds; an ask over it is deferred, never
-- dropped.
-- EXPECT_MAX bounds the auction ids remembered per visit.
BBB.OWNED_AUCTIONS_GATE_RECHECK = BBB.OWNED_AUCTIONS_GATE_RECHECK or 1
BBB.OWNED_AUCTIONS_GATE_RECHECK_MAX = BBB.OWNED_AUCTIONS_GATE_RECHECK_MAX or 30
BBB.OWNED_AUCTIONS_QUERY_DEADLINE = BBB.OWNED_AUCTIONS_QUERY_DEADLINE or 8
BBB.OWNED_AUCTIONS_RESEND_MAX = BBB.OWNED_AUCTIONS_RESEND_MAX or 1
BBB.OWNED_AUCTIONS_SETTLE_SECONDS = BBB.OWNED_AUCTIONS_SETTLE_SECONDS or 3
BBB.OWNED_AUCTIONS_CONFIRM_MAX = BBB.OWNED_AUCTIONS_CONFIRM_MAX or 2
BBB.OWNED_AUCTIONS_WINDOW = BBB.OWNED_AUCTIONS_WINDOW or 60
BBB.OWNED_AUCTIONS_WINDOW_CALLS = BBB.OWNED_AUCTIONS_WINDOW_CALLS or 20
BBB.OWNED_AUCTIONS_EXPECT_MAX = BBB.OWNED_AUCTIONS_EXPECT_MAX or 64
BBB.OWNED_AUCTIONS_TAIL_SECONDS = BBB.OWNED_AUCTIONS_TAIL_SECONDS or 30
BBB.OWNED_AUCTIONS_TAIL_MAX = BBB.OWNED_AUCTIONS_TAIL_MAX or 10
-- While a posting surface says the player is at it (BBB:OwnedAuctionsNoteActivity), a post's
-- own reads wait until REST_SECONDS pass with nothing noted, then one ask goes out. On Retail
-- and WoW Forever the reads after another addon's posts and cancels wait as long after its last
-- one: the house answers one message at a time, and ours between its posts makes it lose one.
BBB.OWNED_AUCTIONS_REST_SECONDS = BBB.OWNED_AUCTIONS_REST_SECONDS or 8

local function clampBand(v)
    v = tonumber(v) or 1
    -- A nil or out-of-range band becomes 1: the wire has no "unknown" (1..4), and keeping
    -- a real listing beats dropping it. Both readers pin a sold row to 1 as well.
    if v < 1 then return 1 elseif v > 4 then return 4 else return v end
end

-- AuctionEntryTuple[6] is 0 | 1; the desktop drops any other value.
local function clampStatus(v)
    return (tonumber(v) == 1) and 1 or 0
end

-- A count the client answered with, as a finite non-negative integer, else nil ("the
-- client did not answer"): NaN, a negative, an infinity or a fraction corrupts a walk.
local function ownedCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- A Copper cell: a non-negative safe integer, 0 meaning no bid. Anything else (NaN and the
-- infinities included) degrades to 0, keeping the row; a non-finite value would serialize
-- into SavedVariables unreadably.
local function ownedCopper(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if n >= 2 ^ 53 or n ~= math.floor(n) then return 0 end
    return n
end

-- One member of the modern auction namespace, type-tested before it indexes, so a value
-- another addon left on C_AuctionHouse cannot raise.
local function auctionHouseMember(member)
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    local value = ns[member]
    if type(value) ~= "function" then return nil end
    return value
end

-- The bands' edges (30 min, 2 h, 12 h), for a client that states seconds but publishes no
-- GetTimeLeftBandInfo.
local OWNED_BAND_EDGES_SECONDS = { 30 * 60, 2 * 60 * 60, 12 * 60 * 60 }

-- The 1..4 time-left band of one modern OwnedAuctionInfo, or nil, shared with
-- AHCancel.lua so the two agree. Seconds first and the band only as a fallback, as
-- Blizzard's own owned-list column reads them (the band alone put every listing on a
-- Forever client at band 1); seconds are placed by the client's band edges where it
-- publishes them. A sold row answers nil: its seconds count down to the mail.
function BBB.OwnedAuctionTimeLeftBand(info)
    if type(info) ~= "table" then return nil end
    if tonumber(info.status) == 1 then return nil end
    local seconds = tonumber(info.timeLeftSeconds)
    if seconds ~= nil and seconds == seconds and seconds >= 0 and seconds < math.huge then
        local edges = auctionHouseMember("GetTimeLeftBandInfo")
        if edges ~= nil then
            for band = 0, 3 do
                local ok, low, high = pcall(edges, band)
                low, high = tonumber(low), tonumber(high)
                if ok and low and high and seconds >= low and seconds <= high then
                    return band + 1
                end
            end
        end
        for index, edge in ipairs(OWNED_BAND_EDGES_SECONDS) do
            if seconds < edge then return index end
        end
        return #OWNED_BAND_EDGES_SECONDS + 1
    end
    -- Enum.AuctionHouseTimeLeftBand is 0..3; the wire's scale is 1..4.
    local band = tonumber(info.timeLeft)
    if band == nil or band ~= math.floor(band) or band < 0 or band > 3 then return nil end
    return band + 1
end

-- The stack total of one modern OwnedAuctionInfo holding `quantity` units, shared by every
-- modern owned-list reader. On the modern house buyoutAmount is a unit price (a commodity
-- states one unit; an item listing holds one unit), so the total is unit price times
-- quantity. A money cell by ownedCopper's rule.
function BBB.OwnedAuctionStackTotal(info, quantity)
    if type(info) ~= "table" then return 0 end
    local count = ownedCount(quantity)
    if not count then return 0 end
    return ownedCopper(ownedCopper(info.buyoutAmount) * count)
end

--- When one modern auction ends, in ServerNow's seconds, by the seconds the client states at
--- `now`; nil for a sold row (its seconds count down to the mail) and where none are stated.
function BBB.OwnedAuctionEndsAt(info, now)
    if type(info) ~= "table" or tonumber(BBB.PlainValue(info.status)) == 1 then return nil end
    local seconds, at = tonumber(BBB.PlainValue(info.timeLeftSeconds)), tonumber(now)
    if seconds == nil or at == nil or seconds ~= seconds or at ~= at or seconds < 0
        or seconds >= math.huge then
        return nil
    end
    return at + math.floor(seconds)
end

--- What is left of an auction ending at `endsAt`, in words ("19 h 20 m", never less than it
--- has), or nil without both clocks and once it has ended.
function BBB.AuctionTimeLeftText(endsAt, now)
    endsAt, now = tonumber(endsAt), tonumber(now)
    local left = endsAt ~= nil and now ~= nil and endsAt - now or nil
    if left == nil or left ~= left or left <= 0 then return nil end
    return BBB.AgeSpanText(math.ceil(left / 60) * 60, { units = 2 })
end

-- The hour where the Long band ends, which the words for bands 3 and 4 name: 8 on Classic
-- Era, 12 on TBC, Mists and the modern house. Asked of the client: the modern house's
-- GetTimeLeftBandInfo(Long) edge, or the legacy AUCTION_TIME_LEFT4_DETAIL string (one
-- number in every locale). The generation picks the source, not namespace presence.
function BBB.AuctionLongBandEdgeHours()
    local fallback = OWNED_BAND_EDGES_SECONDS[3] / 3600
    local generation = nil
    if type(BBB.AuctionGeneration) == "function" then
        local ok, answer = pcall(BBB.AuctionGeneration, BBB)
        if ok then generation = answer end
    end
    if generation == "modern" then
        local edges = auctionHouseMember("GetTimeLeftBandInfo")
        if edges ~= nil then
            -- Enum.AuctionHouseTimeLeftBand.Long is 2.
            local ok, _, high = pcall(edges, 2)
            high = ok and tonumber(high) or nil
            if high and high > 2 * 60 * 60 and high < math.huge then
                return math.floor(high / 3600 + 0.5)
            end
        end
        return fallback
    end
    local detail = _G.AUCTION_TIME_LEFT4_DETAIL
    if type(detail) == "string" then
        local hours = tonumber(detail:match("%d+"))
        if hours and hours > 2 and hours <= 48 then return hours end
    end
    return fallback
end

-- Which owned-auction API this realm uses. IsUsingLegacyAuctionClient is Blizzard's own
-- discriminator (UIParent loads its auction UI by it); presence proves nothing, since
-- C_AuctionHouse is exported on Classic builds running the legacy house. pcall'd.
local function useLegacyOwnedApi()
    local probe = _G.IsUsingLegacyAuctionClient
    if type(probe) == "function" then
        local ok, isLegacy = pcall(probe)
        if ok then return isLegacy and true or false end
    end
    -- No predicate: Retail has had no legacy auction API since 8.3.0; elsewhere the legacy
    -- owner-list call's presence decides.
    if BBB.IS_RETAIL then return false end
    return _G.GetOwnerAuctionItems ~= nil
end

-- Blizzard's own auction frame per generation: the owner-list getters answer only while
-- it is up, so the frame is the readability signal (the asker's frame hears
-- AUCTION_HOUSE_CLOSED on the modern arm; the fan-out only where no scanner is loaded).
local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

-- true = open, false = closed, nil = no recognised frame ("cannot tell", never "closed").
local function auctionHouseVisible()
    for _, name in ipairs(AUCTION_FRAMES) do
        local frame = _G[name]
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            -- A secret answer reads as shut, so an empty reading is refused, not kept.
            if ok then return BBB.PlainValue(shown) and true or false end
        end
    end
    return nil
end

-- The table getter's rows, from index 0 when the client keys them from 0, at most `walkMax`;
-- nil when it gives no table. rawget: the rows are the client's plain table.
local function ownedTableRows(walkMax)
    local getter = auctionHouseMember("GetOwnedAuctions")
    if getter == nil then return nil end
    local ok, answer = pcall(getter)
    if not ok or type(answer) ~= "table" then return nil end
    local rows, whole = {}, true
    local index = rawget(answer, 0) ~= nil and 0 or 1
    while true do
        local row = rawget(answer, index)
        if row == nil then break end
        if #rows >= walkMax then
            whole = false
            break
        end
        if type(row) == "table" then rows[#rows + 1] = row else whole = false end
        index = index + 1
    end
    return rows, whole
end

-- An auction runs two days at most, but the house now and then keeps one it should have removed,
-- its time left gone negative and read as 49,710 days: unsold and with more than three days left,
-- a row is no auction.
BBB.OWNED_AUCTIONS_LONGEST_SECONDS = 3 * 86400

local function dropDead(list, total)
    local kept = {}
    for _, row in ipairs(list) do
        local seconds = tonumber(BBB.PlainValue(row.timeLeftSeconds))
        if tonumber(BBB.PlainValue(row.status)) == 1 or seconds == nil or seconds ~= seconds
            or seconds <= BBB.OWNED_AUCTIONS_LONGEST_SECONDS then
            kept[#kept + 1] = row
        end
    end
    local dead = #list - #kept
    if dead == 0 then return list, total end
    return kept, math.max(#kept, total - dead)
end

local readOwnedRows

-- The player's own modern listings as the client holds them: `list, total, complete`, or nil
-- when the client gave no answer. Blizzard's own Auctions tab reads the indexed pair
-- (GetNumOwnedAuctions, GetOwnedAuctionInfo), so that is read first; a row missing inside
-- the count makes the list a slice. The table getter answers when the pair is absent, and
-- when the pair decoded nothing beside a table that holds rows. Shared by every modern
-- owned-list reader; the raw rows keep every OwnedAuctionInfo field. Dead rows (dropDead) are
-- left out of the list and the count alike, after both getters: a list shorter than the count
-- sends the read back to the other getter.
function BBB.ReadModernOwnedList(cap)
    local list, total, complete = readOwnedRows(cap)
    if list == nil then return nil end
    list, total = dropDead(list, total)
    return list, total, complete
end

readOwnedRows = function(cap)
    local bound = tonumber(cap)
    if bound == nil or bound ~= bound or bound < 1 or bound >= math.huge then bound = 500 end
    local walkMax = math.floor(bound) * 4
    local countOf = auctionHouseMember("GetNumOwnedAuctions")
    local infoAt = auctionHouseMember("GetOwnedAuctionInfo")
    if countOf == nil or infoAt == nil then
        local rows, whole = ownedTableRows(walkMax)
        if rows == nil then return nil end
        return rows, #rows, whole
    end
    local okCount, rawCount = pcall(countOf)
    local total = okCount and ownedCount(rawCount) or nil
    if total == nil then return nil end
    local function walk(first)
        local rows, whole = {}, total <= walkMax
        for index = first, first + math.min(total, walkMax) - 1 do
            local ok, row = pcall(infoAt, index)
            if ok and type(row) == "table" then rows[#rows + 1] = row else whole = false end
        end
        return rows, whole
    end
    local list, complete = walk(1)
    if total > 0 and #list == 0 then
        -- A client indexing from 0, as GetReplicateItemInfo does, answers nothing at 1.
        local ok, row = pcall(infoAt, 0)
        if ok and type(row) == "table" and row.auctionID ~= nil then
            list, complete = walk(0)
        end
    end
    if #list < total or total == 0 then
        -- A nil row inside the count is a transient Blizzard's own list tolerates; the
        -- table getter is the fuller documented answer when it holds more rows.
        local rows, whole = ownedTableRows(walkMax)
        if rows ~= nil and #rows > #list then
            local held = math.max(total, #rows)
            return rows, held, whole and #rows >= held
        end
    end
    return list, total, complete
end

-- ── Burst coalescing ────────────────────────────────────────────────────────
-- The owner-list events re-fire on every post, cancel, buyout and expiry, each a full
-- N-row re-read. The list is readable only while the frame is open, so the capture runs
-- on the leading edge and suppresses the rest of the burst; a read dropped into the
-- window owes one trailing re-read. Only the readers come here: a post or a cancel asks
-- the client instead (the asker below), so a re-read never stands in for a query.
-- An empty read against a shut frame is refused on both edges.
local suppressing = false
local droppedDuringWindow = false
-- Bumped on every reset and captured by each trailing timer: C_Timer.After cannot be
-- cancelled, so a stale timer must not touch the next visit's window.
local coalesceGeneration = 0
-- Readiness refusals (the modern arm's gate), reset by a send and by a complete store.
local pendingSkips = 0
-- The legacy arm's twin (hasAllInfo refusals), on its own counter.
local incompleteSkips = 0
-- The legacy arm's own re-read after a refusal is armed (one at a time).
local legacyRereadArmed = false
-- One fault report per session: a client that throws on a row throws on every re-read.
local readFaultReported = false

-- Everything that means "mid-visit", cleared together.
local function resetCoalescer()
    suppressing = false
    droppedDuringWindow = false
    pendingSkips = 0
    incompleteSkips = 0
    legacyRereadArmed = false
    coalesceGeneration = coalesceGeneration + 1
end

-- `self`, not the BBB upvalue (they coincide only because Core registers BBB as the
-- AceAddon object), and a next action for the player.
local function reportOwnerFault(self, err)
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("data", err, "owner list read") end
    if readFaultReported or type(self.Print) ~= "function" then return end
    readFaultReported = true
    self:Print(BBB.FormatLabel("CMD_FAULT_OWNER_READ",
        "Your auctions could not be read: %s", tostring(err))
        .. BBB.LocaleLabel("CMD_FAULT_REPORT",
            " — please report it at bootybaybroker.com."))
end

-- Run a read without letting a throw escape or latch the window: one throwing row must not
-- cost the rest of the visit.
local function protectedRead(self, read, trailing)
    local ok, err = pcall(read, self, trailing)
    if not ok then reportOwnerFault(self, err) end
    return ok
end

local function coalesce(self, read)
    if suppressing then
        droppedDuringWindow = true
        return
    end
    suppressing = true
    droppedDuringWindow = false
    local generation = coalesceGeneration
    protectedRead(self, read, false)
    -- The shipped window when unreadable, never 0 (which removes the debounce); an
    -- explicit 0 means no debounce.
    local delay = BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2)
    if delay <= 0 then
        suppressing = false
        return
    end
    local scheduled = BBB.ClientAfter(delay, function()
        -- A stale timer owns none of this: its visit ended at a reset.
        if generation ~= coalesceGeneration then return end
        suppressing = false
        if droppedDuringWindow then
            droppedDuringWindow = false
            protectedRead(self, read, true)
        end
    end)
    -- No timer armed, no window: an unarmed timer would leave `suppressing` latched.
    if not scheduled then suppressing = false end
end

-- ── The owned-list asker (modern house) ─────────────────────────────────────
-- One sender for C_AuctionHouse.QueryOwnedAuctions. Blizzard's own sell frame sends
-- nothing while IsThrottledMessageSystemReady() is false, and a message sent then can be
-- queued or dropped, so an ask waits for the gate; a query that is never answered is
-- asked again; and an answer that contradicts the client's own post and cancel events is
-- read again a bounded number of times. Every timer carries the visit's generation.
-- Session memory only: nothing here reaches entry.auctions.
local asker = {
    arm = nil, frame = nil, houseOpen = false, gen = 0,
    parked = false, parkedReason = nil, rechecks = 0, recheckArmed = false,
    sentAt = nil, answered = true, resends = 0, sendSerial = 0, deadlineArmed = false,
    lastAskAt = nil, settleToken = 0, settleArmed = false,
    spend = {}, windowArmed = false, deferredReason = nil,
    created = {}, createdOrder = {}, cancelled = {}, cancelledOrder = {},
    confirms = 0, confirmArmed = false, tails = 0, tailArmed = false, lateArmed = false,
    readOwed = false,
    lastStoredRows = 0, removalSeen = false, emptyHeld = false, emptyHeldSerial = 0,
    -- The frame clock of the last created event.
    createdAt = nil,
    -- Created ids a close interrupted, with the frame clock of that close.
    carried = nil,
    lastReason = nil, heard = false,
    -- The answers heard this visit, and how many had been heard when each created id was
    -- announced: an id announced since the last answer is one no read can list yet.
    answers = 0, announcedAt = {},
    -- The posting run: when the player was last noted at it, and the read its rest owes;
    -- `foreignAt`, when another addon's last post or cancel was heard, and `foreignUnread`,
    -- whether no whole answer has come since.
    activeAt = nil, foreignAt = nil, foreignUnread = false, restOwed = false, restArmed = false,
    -- Whether the multisell under way is another addon's, by its first event: the post lane has
    -- closed its own by the time the last one comes. Nil while none is known.
    multisellForeign = nil,
}

-- `carried` is left alone: the close sets it and the next show consumes it.
local function resetAsker(open)
    asker.houseOpen = open and true or false
    asker.gen = asker.gen + 1
    asker.parked, asker.parkedReason, asker.rechecks, asker.recheckArmed = false, nil, 0, false
    asker.sentAt, asker.answered, asker.resends, asker.deadlineArmed = nil, true, 0, false
    asker.lastAskAt, asker.settleArmed = nil, false
    asker.settleToken = asker.settleToken + 1
    asker.spend, asker.windowArmed, asker.deferredReason = {}, false, nil
    asker.created, asker.createdOrder, asker.createdAt = {}, {}, nil
    asker.cancelled, asker.cancelledOrder = {}, {}
    asker.confirms, asker.confirmArmed, asker.tails = 0, false, 0
    asker.tailArmed, asker.lateArmed, asker.readOwed = false, false, false
    asker.lastStoredRows, asker.removalSeen, asker.emptyHeld = 0, false, false
    asker.emptyHeldSerial = 0
    asker.lastReason, asker.heard = nil, false
    asker.answers, asker.announcedAt = 0, {}
    asker.activeAt, asker.foreignAt, asker.multisellForeign = nil, nil, nil
    asker.foreignUnread = false
    asker.restOwed, asker.restArmed = false, false
end

-- The frame clock, or nil where the client publishes none.
local function frameNow()
    local get = _G.GetTime
    if type(get) ~= "function" then return nil end
    local ok, value = pcall(get)
    value = ok and tonumber(BBB.PlainValue(value)) or nil
    if value == nil or value ~= value or value == math.huge or value == -math.huge then
        return nil
    end
    return value
end

-- Only a positive `false` is shut: an absent or raising gate reads open, as in
-- ReplicateScan.lua and AHCoordinator.lua.
local function gateShut()
    local ready = auctionHouseMember("IsThrottledMessageSystemReady")
    if ready == nil then return false end
    local ok, open = pcall(ready)
    return ok and open == false
end

-- A query of ours on the wire: its deadline timer decides while it is armed, the clock
-- otherwise, and nothing is held where neither exists.
local function queryOutstanding(now)
    if asker.sentAt == nil or asker.answered then return false end
    if asker.deadlineArmed then return true end
    return now ~= nil
        and now - asker.sentAt < BBB.StoredBound(BBB.OWNED_AUCTIONS_QUERY_DEADLINE, 8)
end

-- Seconds until the rolling window admits another ask, or nil when it admits one now.
local function windowWait(now)
    if now == nil then return nil end
    local span = BBB.StoredBound(BBB.OWNED_AUCTIONS_WINDOW, 60)
    local calls = BBB.StoredBound(BBB.OWNED_AUCTIONS_WINDOW_CALLS, 20)
    if span <= 0 or calls <= 0 then return nil end
    local kept = {}
    for _, at in ipairs(asker.spend) do
        if now - at < span then kept[#kept + 1] = at end
    end
    asker.spend = kept
    if #kept < calls then return nil end
    return math.max(0, kept[1] + span - now)
end

local ask, armTail

-- A re-send keeps its name through a park or a deferral, so it never earns another.
local function heldReason(current, reason)
    if current == nil or reason == "resend" then return reason end
    return current
end

-- The fallback re-read of a shut gate. Its count is spent only while parked; past
-- GATE_RECHECK_MAX the timer stops and the park waits on the ready edge alone, never sent
-- blind (a lane that sends on every edge can hold the gate for a long time).
local function armRecheck(self)
    if asker.recheckArmed then return end
    local gen = asker.gen
    asker.recheckArmed = true
    local armed = BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_GATE_RECHECK, 1), function()
        if gen ~= asker.gen then return end
        asker.recheckArmed = false
        if not asker.houseOpen or not asker.parked then return end
        asker.rechecks = asker.rechecks + 1
        if not gateShut() then
            ask(self, asker.parkedReason or "recheck", false)
            return
        end
        if asker.rechecks >= BBB.StoredBudget(BBB.OWNED_AUCTIONS_GATE_RECHECK_MAX) then
            return
        end
        armRecheck(self)
    end)
    -- Without a timer the park stands on the ready event alone.
    if not armed then asker.recheckArmed = false end
end

-- One late ask, once per visit, when every re-send is spent and the visit has heard no
-- answer at all: half the rolling window later, so whatever held the gate has had time.
local function armLateAsk(self)
    if asker.lateArmed or not asker.houseOpen then return end
    asker.lateArmed = true
    local gen = asker.gen
    local armed = BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_WINDOW, 60) / 2, function()
        if gen ~= asker.gen or asker.heard then return end
        ask(self, "late", false)
    end)
    if not armed then asker.lateArmed = false end
end

local function deferAsk(self, reason, wait)
    asker.deferredReason = heldReason(asker.deferredReason, reason)
    if asker.windowArmed then return end
    local gen = asker.gen
    asker.windowArmed = true
    local function release()
        if gen ~= asker.gen then return end
        asker.windowArmed = false
        local why = asker.deferredReason or "window"
        asker.deferredReason = nil
        -- The timer stands for the window having passed: a clock that did not move must
        -- not re-defer forever.
        ask(self, why, true)
    end
    if not BBB.ClientAfter(wait, release) then release() end
end

local function sendQuery(self, query, now, reason)
    asker.parked, asker.parkedReason, asker.rechecks = false, nil, 0
    if now ~= nil then asker.spend[#asker.spend + 1] = now end
    asker.lastAskAt = now
    pendingSkips = 0
    -- A re-send and the visit's late ask spend the budget; any other ask starts it afresh.
    if reason ~= "resend" and reason ~= "late" then asker.resends = 0 end
    -- Outstanding from before the call: the client can announce a drop inside it.
    asker.sendSerial = asker.sendSerial + 1
    asker.sentAt = now or 0
    asker.answered = false
    asker.deadlineArmed = false
    local serial, gen = asker.sendSerial, asker.gen
    local ok, err = pcall(query, {})
    if not ok then
        asker.sentAt, asker.answered = nil, true
        reportOwnerFault(self, err)
        return "unsupported"
    end
    -- A drop announced inside the call already parked the re-send and cleared sentAt.
    if asker.sentAt == nil or asker.answered or serial ~= asker.sendSerial then
        return "sent"
    end
    asker.deadlineArmed = true
    local armed = BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_QUERY_DEADLINE, 8), function()
        if gen ~= asker.gen or serial ~= asker.sendSerial then return end
        asker.deadlineArmed = false
        if asker.answered or asker.sentAt == nil then return end
        asker.sentAt = nil
        if asker.resends < BBB.StoredBudget(BBB.OWNED_AUCTIONS_RESEND_MAX) then
            asker.resends = asker.resends + 1
            ask(self, "resend", false)
        elseif not asker.heard then
            armLateAsk(self)
        else
            -- A visit that heard answers leaves the lost read to the slow tail.
            asker.readOwed = true
            armTail(self)
        end
    end)
    if not armed and serial == asker.sendSerial then asker.deadlineArmed = false end
    return "sent"
end

ask = function(self, reason, pastWindow)
    local query = auctionHouseMember("QueryOwnedAuctions")
    if query == nil then return "unsupported" end
    if not asker.houseOpen then return "closed" end
    asker.lastReason = reason
    local now = frameNow()
    if queryOutstanding(now) then return "outstanding" end
    if not pastWindow then
        local wait = windowWait(now)
        if wait ~= nil then
            deferAsk(self, reason, wait)
            return "deferred"
        end
    end
    if gateShut() then
        asker.parked = true
        asker.parkedReason = heldReason(asker.parkedReason, reason)
        armRecheck(self)
        return "parked"
    end
    return sendQuery(self, query, now, reason)
end

--- Ask the client for the owned list (modern house), consent-free: "sent", "parked" (the
--- gate is shut; it goes out when it opens), "outstanding" (one of ours is unanswered),
--- "deferred" (over the rolling window; it goes out when the window admits it), "closed"
--- (no visit) or "unsupported" (no query, or it raised).
function BBB:OwnedAuctionsAsk(reason)
    return ask(self, reason, false)
end

-- A parked ask goes out on the next frame once the gate reads open, so every lane woken by
-- the same edge re-reads the gate rather than all sending inside it.
local function resumeParked(self)
    if not asker.parked or not asker.houseOpen or gateShut() then return end
    local gen = asker.gen
    local function go()
        if gen ~= asker.gen or not asker.parked then return end
        ask(self, asker.parkedReason or "ready", false)
    end
    if not BBB.ClientAfter(0, go) then go() end
end

-- AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED names no message, so it re-asks only while a
-- query of ours is unanswered and still has a re-send to spend.
local function onThrottleDropped(self)
    if not queryOutstanding(frameNow()) then return end
    if asker.resends >= BBB.StoredBudget(BBB.OWNED_AUCTIONS_RESEND_MAX) then return end
    asker.resends = asker.resends + 1
    asker.sentAt = nil
    asker.parked = true
    asker.parkedReason = "resend"
    armRecheck(self)
end

-- A run the post lane settles on a read waits on the very ask a rest would hold back.
local function readAwaited()
    if type(BBB.AHPostAwaitsRead) ~= "function" then return false end
    local ok, waits = pcall(BBB.AHPostAwaitsRead, BBB)
    return ok and waits == true
end

-- THE POSTING RUN. Inside REST_SECONDS of the last activity noted, the asks a post's burst
-- would send wait for the run to rest; then one goes out, and activity noted meanwhile
-- moves it on. Without a timer it goes out at once, as before.
local function posting(now)
    if readAwaited() then return false end
    if asker.activeAt == nil or now == nil then return false end
    if now - asker.activeAt < BBB.StoredBound(BBB.OWNED_AUCTIONS_REST_SECONDS, 8) then return true end
    -- A multisell the post lane is still listing keeps the run going, however long it takes.
    if type(BBB.AHPostListingItem) ~= "function" then return false end
    local ok, item = pcall(BBB.AHPostListingItem, BBB)
    return ok and item ~= nil
end

-- Another addon is posting or cancelling: its last one is less than REST_SECONDS old.
local function foreignRun(now)
    return asker.foreignAt ~= nil and now ~= nil
        and now - asker.foreignAt < BBB.StoredBound(BBB.OWNED_AUCTIONS_REST_SECONDS, 8)
        and not readAwaited()
end

local function armRest(self)
    asker.restOwed = true
    if asker.restArmed then return end
    local rest = BBB.StoredBound(BBB.OWNED_AUCTIONS_REST_SECONDS, 8)
    local now = frameNow()
    local wait, last = rest, asker.activeAt
    if last == nil or (asker.foreignAt ~= nil and asker.foreignAt > last) then last = asker.foreignAt end
    if last ~= nil and now ~= nil then wait = math.max(0, last + rest - now) end
    -- Past the rest only a multisell still listing holds the run (posting): it is looked at
    -- again each second.
    if wait <= 0 then wait = 1 end
    local gen = asker.gen
    asker.restArmed = true
    local armed = BBB.ClientAfter(wait, function()
        if gen ~= asker.gen then return end
        asker.restArmed = false
        if not asker.houseOpen or not asker.restOwed then return end
        if posting(frameNow()) or foreignRun(frameNow()) then return armRest(self) end
        asker.restOwed = false
        ask(self, "rest", false)
    end)
    if not armed then
        asker.restArmed, asker.restOwed = false, false
        ask(self, "rest", false)
    end
end

-- A cancel's own expectation, never an expiry's or another addon's: those are background facts.
local function cancelOwed()
    for _, why in pairs(asker.cancelled) do
        if why ~= "expired" and why ~= "foreign" then return true end
    end
    return false
end

-- A follow-up ask a read's contradiction armed waits for the run's rest too, unless a
-- cancel's own expectation is what it confirms.
local function heldForRest(self)
    local now = frameNow()
    if cancelOwed() or not (posting(now) or foreignRun(now)) then return false end
    armRest(self)
    return true
end

-- Whether one of the game's own pages named is on the player's screen.
local function housePageShown(...)
    local house = _G.AuctionHouseFrame
    if type(house) ~= "table" then return false end
    for index = 1, select("#", ...) do
        local page = rawget(house, (select(index, ...)))
        if type(page) == "table" and type(page.IsVisible) == "function" then
            local ok, shown = pcall(page.IsVisible, page)
            if ok and BBB.PlainValue(shown) == true then return true end
        end
    end
    return false
end

-- Whether a post or a cancel the client reported is another addon's (Retail and WoW Forever):
-- none of ours is out, made that auction or still waits on a read to show its own, and the page of
-- the game's own that makes one is not on screen.
local function foreignChange(self, event, id)
    local function answers(name)
        if type(self[name]) ~= "function" then return nil end
        local ok, value = pcall(self[name], self)
        if ok then return value end
        return nil
    end
    if answers("AHPostRetailOrForever") ~= true or readAwaited() then return false end
    if event == "AUCTION_CANCELED" then
        return answers("AHCancelRecent") ~= true and not housePageShown("AuctionsFrame")
    end
    if type(self.AHPostCreatedIsOwn) == "function" then
        local ok, own, counted = pcall(self.AHPostCreatedIsOwn, self, id)
        if ok and (own == false or counted == true) then return false end
    end
    local lane = answers("AHPostQueueState")
    return not (type(lane) == "table" and lane.observing == true)
        and answers("AHPostListingItem") == nil
        and not housePageShown("ItemSellFrame", "CommoditiesSellFrame")
end

-- Another addon's post or cancel: its read waits until that addon's run rests. Answers whether
-- the change was one.
local function restsForeign(self, event, id)
    local foreign
    if event:find("^AUCTION_MULTISELL") then
        if event == "AUCTION_MULTISELL_START" or asker.multisellForeign == nil then
            asker.multisellForeign = foreignChange(self, event)
        end
        foreign = asker.multisellForeign
    else
        foreign = foreignChange(self, event, id)
    end
    if not foreign then return false end
    asker.foreignAt, asker.foreignUnread = frameNow(), true
    armRest(self)
    return true
end

--- The player is at a posting surface whose press one of these reads would shut the game's
--- gate under: a post, a row picked, a term typed, the pointer on the press. Answers whether
--- a visit is open to note it in.
function BBB:OwnedAuctionsNoteActivity()
    if not asker.houseOpen then return false end
    asker.activeAt = frameNow()
    return true
end

-- One more ask SETTLE_SECONDS after the last change of a burst; the last event wins. A query
-- still outstanding then buys one wait of DEBOUNCE, so the settle's answer is a fresh one.
local function armSettle(self)
    asker.settleToken = asker.settleToken + 1
    local token, gen = asker.settleToken, asker.gen
    local waited = false
    local function fire()
        if token ~= asker.settleToken or gen ~= asker.gen then return end
        if not waited and queryOutstanding(frameNow()) then
            waited = true
            if BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2), fire) then
                return
            end
        end
        asker.settleArmed = false
        if heldForRest(self) then return end
        ask(self, "settle", false)
    end
    asker.settleArmed = true
    if not BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_SETTLE_SECONDS, 3), fire) then
        asker.settleArmed = false
        ask(self, "settle", false)
    end
end

-- One follow-up ask at SETTLE * 2^confirms while confirms < CONFIRM_MAX; false once spent.
local function armConfirm(self)
    if asker.confirmArmed then return true end
    if asker.confirms >= BBB.StoredBudget(BBB.OWNED_AUCTIONS_CONFIRM_MAX) then return false end
    local delay = BBB.StoredBound(BBB.OWNED_AUCTIONS_SETTLE_SECONDS, 3) * 2 ^ asker.confirms
    asker.confirms = asker.confirms + 1
    local gen = asker.gen
    asker.confirmArmed = true
    local function fire(due)
        if gen ~= asker.gen then return end
        asker.confirmArmed = false
        -- Due on its timer, a later answer may have settled what this confirm was armed for.
        if due and next(asker.created) == nil and next(asker.cancelled) == nil
            and not asker.emptyHeld then
            return
        end
        if heldForRest(self) then return end
        ask(self, "confirm", false)
    end
    if not BBB.ClientAfter(delay, function() fire(true) end) then fire(false) end
    return true
end

-- The auction ids the client's own events named, a bounded insertion-ordered set each.
local function forgetId(set, order, id)
    if not set[id] then return end
    set[id] = nil
    for index = #order, 1, -1 do
        if order[index] == id then table.remove(order, index) end
    end
end

local function rememberId(set, order, id)
    if set[id] then return end
    set[id] = true
    order[#order + 1] = id
    local bound = BBB.StoredBound(BBB.OWNED_AUCTIONS_EXPECT_MAX, 64)
    while #order > bound and #order > 0 do
        set[table.remove(order, 1)] = nil
    end
end

local function copyList(list)
    local out = {}
    for index, value in ipairs(list) do out[index] = value end
    return out
end

local function clearExpectations()
    asker.created, asker.createdOrder = {}, {}
    asker.cancelled, asker.cancelledOrder = {}, {}
end

-- The slow ask while a created id stays unmet after the confirms, or while a read and its
-- re-send were both lost after the visit was answered: one at a time, every TAIL_SECONDS, at
-- most TAIL_MAX per expectation, until the listing shows, an answer lands or the visit ends.
-- Never sent synchronously when no timer can be armed, or a drain would loop.
armTail = function(self)
    if asker.tailArmed or not asker.houseOpen then return end
    if asker.tails >= BBB.StoredBudget(BBB.OWNED_AUCTIONS_TAIL_MAX) then return end
    asker.tails = asker.tails + 1
    asker.tailArmed = true
    local gen = asker.gen
    local armed = BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_TAIL_SECONDS, 30), function()
        if gen ~= asker.gen then return end
        asker.tailArmed = false
        if (next(asker.created) == nil and not asker.readOwed) or heldForRest(self) then return end
        ask(self, "tail", false)
    end)
    if not armed then asker.tailArmed = false end
end

-- An auction id from an event payload, or nil.
local function auctionIdOf(value)
    local id = tonumber(value)
    if id == nil or id ~= id or id <= 0 or id >= math.huge or id ~= math.floor(id) then
        return nil
    end
    return id
end

local REMOVAL_EVENTS = { AUCTION_CANCELED = true, AUCTION_HOUSE_AUCTIONS_EXPIRED = true }

-- A complete, ready read against what the visit's events said: a created id the raw rows
-- lack, a cancelled or expired id they still hold, or an empty list right after a stored
-- read with rows and no removal since. True means "read it as a slice and ask again";
-- once the confirms are spent a cancelled id and an empty list are believed, while a
-- created id still missing keeps the read a slice (below).
local function contradicted(self, list)
    if not asker.houseOpen then return false end
    local ids, named = {}, false
    for _, row in ipairs(list) do
        local id = auctionIdOf(row.auctionID)
        if id then
            ids[id] = true
            named = true
        end
    end
    if named or #list == 0 then
        -- A sold id's value counts the answers that lacked it: its row leaves the list
        -- unannounced once its money is taken, so after CONFIRM_MAX of them it is believed gone.
        -- The house may list a new auction seconds late and answers can come faster than the
        -- confirms, so never sooner than the last created one's confirms take to run.
        local spent = BBB.StoredBudget(BBB.OWNED_AUCTIONS_CONFIRM_MAX)
        local now = frameNow()
        local early = now ~= nil and asker.createdAt ~= nil and now - asker.createdAt
            < BBB.StoredBound(BBB.OWNED_AUCTIONS_SETTLE_SECONDS, 3) * (2 ^ spent - 1)
        for _, id in ipairs(copyList(asker.createdOrder)) do
            local sold = tonumber(asker.created[id])
            if ids[id] or (sold ~= nil and sold >= spent and not early) then
                forgetId(asker.created, asker.createdOrder, id)
            elseif sold ~= nil then
                asker.created[id] = sold + 1
            end
        end
        for _, id in ipairs(copyList(asker.cancelledOrder)) do
            if not ids[id] then forgetId(asker.cancelled, asker.cancelledOrder, id) end
        end
    else
        -- Rows that name no auction cannot confirm or refute an id.
        clearExpectations()
    end
    local unmet = next(asker.created) ~= nil or next(asker.cancelled) ~= nil
    -- A held empty stays held until a send made after the hold has been answered: the
    -- coalescer's trailing re-read of the same unrefreshed list is not that answer.
    if asker.emptyHeld and asker.sendSerial == asker.emptyHeldSerial and #list == 0
        and not asker.removalSeen then
        return true
    end
    local emptyAfterRows = #list == 0 and asker.lastStoredRows > 0
        and not asker.removalSeen and not asker.emptyHeld
    if not unmet and not emptyAfterRows then
        asker.confirms, asker.tails = 0, 0
        -- An answer that already holds what another addon's run changed is the read owed for it.
        asker.foreignUnread = false
        if asker.restOwed and not posting(frameNow()) then asker.restOwed = false end
        return false
    end
    if armConfirm(self) then
        if emptyAfterRows then
            asker.emptyHeld = true
            asker.emptyHeldSerial = asker.sendSerial
        end
        return true
    end
    -- The confirms are spent. A cancelled id and an empty list are believed now; an id the
    -- client announced as created never leaves a complete answer without its own removal
    -- event, so while one is still missing the read stays a slice (the store keeps the
    -- prior ledger and marks a fuller one partial) and the slow tail asks on.
    asker.cancelled, asker.cancelledOrder = {}, {}
    if next(asker.created) ~= nil then
        armTail(self)
        return true
    end
    asker.confirms = 0
    return false
end

local CHANGE_EVENTS = {
    "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_CANCELED",
    "AUCTION_HOUSE_AUCTIONS_EXPIRED", "AUCTION_HOUSE_NEW_BID_RECEIVED",
}

-- Heard on the asker's own frame: AceEvent binds one handler per event, and several of
-- these are already held by other modules' frames.
local ASKER_FRAME_EVENTS = {
    -- Heard here too: without the characters grant nothing registers it on AceEvent.
    "OWNED_AUCTIONS_UPDATED",
    -- A sale while the house is open arrives only as this notification; the sold row
    -- stays listed until its money is mailed, so the list is asked for again.
    "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
    "AUCTION_HOUSE_CLOSED",
    "AUCTION_MULTISELL_START", "AUCTION_MULTISELL_UPDATE", "AUCTION_MULTISELL_FAILURE",
}

local MULTISELL_EVENTS = {
    AUCTION_MULTISELL_START = true, AUCTION_MULTISELL_UPDATE = true,
    AUCTION_MULTISELL_FAILURE = true,
}

-- Any answer ends "outstanding", whoever asked and whether or not anything stores it, and
-- a re-send parked for a drop somebody else's message suffered is no longer owed.
local function noteAnswered()
    asker.answered = true
    asker.resends = 0
    asker.readOwed = false
    if asker.parked and asker.parkedReason == "resend" then
        asker.parked, asker.parkedReason = false, nil
    end
    if asker.houseOpen then
        asker.heard = true
        asker.answers = asker.answers + 1
    end
end

-- The sold notification, by the client's own enum name, never by its number.
local function soldNotification(kind)
    local enum = _G.Enum
    local names = type(enum) == "table" and enum.AuctionHouseNotification or nil
    if type(names) ~= "table" or names.AuctionSold == nil then return false end
    return kind == names.AuctionSold
end

-- Reads an answer the store will not (no characters grant), so the visit's expectations
-- and their bounded confirms are kept on every install. Assigned below readModern.
local checkUnstoredAnswer

-- The visit ends: the created ids it still owed are carried to a show that follows within
-- SETTLE_SECONDS * 4, so a close and reopen inside the server's listing lag keeps them.
local function closeVisit()
    -- Both the fan-out and the asker's frame can hear one close; the second changes nothing.
    if not asker.houseOpen then return end
    local owed, sold, createdAt = copyList(asker.createdOrder), {}, asker.createdAt
    for _, id in ipairs(owed) do sold[id] = tonumber(asker.created[id]) end
    resetCoalescer()
    resetAsker(false)
    if #owed > 0 then
        asker.carried = { at = frameNow(), ids = owed, sold = sold, createdAt = createdAt }
    else
        asker.carried = nil
    end
end

local function onAskerEvent(self, event, first, _, third)
    if event == "OWNED_AUCTIONS_UPDATED" then
        noteAnswered()
        if self._ownedApi ~= "modern" and checkUnstoredAnswer then
            checkUnstoredAnswer(self)
        end
    elseif event == "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION" then
        if asker.houseOpen and soldNotification(first) then
            -- The sold row stays listed, so its id is still owed a read that lists it, as an
            -- answer can trail the sale; it is no longer a listing to wait for.
            local id = auctionIdOf(third)
            if id and asker.created[id] then asker.created[id] = tonumber(asker.created[id]) or 0 end
            self:OnOwnedAuctionChanged(event, nil)
        end
    elseif event == "AUCTION_HOUSE_CLOSED" then
        -- Every flavor: where Scanner.lua ships it holds the AceEvent close.
        closeVisit()
    elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
        onThrottleDropped(self)
    elseif MULTISELL_EVENTS[event] then
        if not asker.houseOpen or restsForeign(self, event) or heldForRest(self) then return end
        armSettle(self)
    else
        resumeParked(self)
    end
end

local function ensureAskerFrame(self)
    if asker.frame ~= nil then return end
    local create = _G.CreateFrame
    if type(create) ~= "function" then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" or type(frame.RegisterEvent) ~= "function"
        or type(frame.SetScript) ~= "function" then
        return
    end
    -- The script runs in the client's own frame dispatch, so each turn is contained.
    if not pcall(frame.SetScript, frame, "OnEvent", function(_, event, first, second, third)
        pcall(onAskerEvent, self, event, first, second, third)
    end) then
        return
    end
    asker.frame = frame
    for _, event in ipairs(ASKER_FRAME_EVENTS) do
        pcall(frame.RegisterEvent, frame, event)
    end
end

--- A copy of the asker's state, for the cancel lane, `/bbb status` and tests.
function BBB:OwnedAuctionsState()
    local function copySet(set, listingsOnly)
        local out = {}
        for key, value in pairs(set) do
            if not (listingsOnly and type(value) == "number") then out[key] = value end
        end
        return out
    end
    -- A sold auction is no listing for a lane to wait on; only the store waits to read its row.
    local created, cancelled = copySet(asker.created, true), copySet(asker.cancelled)
    local pendingCreated, pendingCancelled = 0, 0
    -- Of those, the ones announced since the last answer: no read can list them yet.
    local createdUnread = {}
    for id in pairs(created) do
        pendingCreated = pendingCreated + 1
        if asker.announcedAt[id] == asker.answers then createdUnread[id] = true end
    end
    -- Whether one announced since the last answer has sold already: no listing to wait on, but the
    -- list read last is behind by its sold row.
    local soldUnread = false
    for id, value in pairs(asker.created) do
        if type(value) == "number" and asker.announcedAt[id] == asker.answers then soldUnread = true end
    end
    for _ in pairs(cancelled) do pendingCancelled = pendingCancelled + 1 end
    local spend = {}
    for index, at in ipairs(asker.spend) do spend[index] = at end
    return {
        arm = asker.arm,
        houseOpen = asker.houseOpen,
        gen = asker.gen,
        parked = asker.parked,
        rechecks = asker.rechecks,
        sentAt = asker.sentAt,
        answered = asker.answered,
        outstanding = queryOutstanding(frameNow()),
        resends = asker.resends,
        lastAskAt = asker.lastAskAt,
        settleToken = asker.settleToken,
        settling = asker.settleArmed,
        confirming = asker.confirmArmed,
        deferred = asker.windowArmed,
        -- Another addon's run changed the list, and it is read once that run has rested.
        resting = asker.restOwed and asker.foreignUnread,
        -- Another addon is posting or cancelling, its own reads of the list between included.
        foreignRun = foreignRun(frameNow()),
        spend = spend,
        created = created,
        cancelled = cancelled,
        pendingCreated = pendingCreated,
        createdUnread = createdUnread,
        soldUnread = soldUnread,
        pendingCancelled = pendingCancelled,
        expecting = pendingCreated > 0 or pendingCancelled > 0 or asker.emptyHeld,
        confirms = asker.confirms,
        lastStoredRows = asker.lastStoredRows,
        lastReason = asker.lastReason,
        heard = asker.heard,
    }
end

--- The asker's `/bbb status` row while a visit is open, or nil when it has nothing to say
--- (no visit, or nothing waiting).
function BBB:OwnedAuctionsStatusText()
    if asker.arm ~= "modern" or not asker.houseOpen then return nil end
    if asker.parked then
        return BBB.LocaleLabel("CMD_STATUS_OWNED_ASKER_WAITING",
            "your auctions: waiting for the auction house")
    end
    if next(asker.created) ~= nil or next(asker.cancelled) ~= nil or asker.emptyHeld then
        return BBB.LocaleLabel("CMD_STATUS_OWNED_ASKER_CHECKING",
            "your auctions: checking a recent change")
    end
    if queryOutstanding(frameNow()) or asker.settleArmed or asker.confirmArmed
        or asker.windowArmed then
        return BBB.LocaleLabel("CMD_STATUS_OWNED_ASKER_REFRESHING",
            "your auctions: refreshing")
    end
    return nil
end

--- The consent-free half (modern house only): the show ask, the client's change events and
--- the asker's own frame. Idempotent and stateless, so a re-run mid-visit keeps the visit.
function BBB:InitOwnedAuctionAsker()
    if useLegacyOwnedApi() or auctionHouseMember("QueryOwnedAuctions") == nil then return end
    asker.arm = "modern"
    -- Priority 10, behind the scanner (0): the scanner's first query slot is
    -- time-critical, the owner list is not.
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnOwnedAuctionsShow", 10)
    -- pcall'd separately: AddEventListener raises on an event the client does not publish,
    -- and one unknown name must not cost the others.
    for _, event in ipairs(CHANGE_EVENTS) do
        pcall(self.AddEventListener, self, event, "OnOwnedAuctionChanged")
    end
    ensureAskerFrame(self)
end

--- The consent-gated half: the completion events that store, and the legacy show query.
function BBB:InitOwnedAuctions()
    -- A fresh Init is not inside a visit, so no window may survive it.
    resetCoalescer()
    if type(self.InitOwnedAuctionAsker) == "function" then
        pcall(self.InitOwnedAuctionAsker, self)
    end
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnOwnedAuctionsShow", 10)
    -- Register only the chosen path's completion event, keyed off the same predicate:
    -- RegisterEvent raises on an event the client does not publish (Retail has no
    -- AUCTION_OWNED_LIST_UPDATE), inside OnEnable ahead of the Black Market wiring.
    -- _ownedApi records the API taken: "none" means this ran and found none (reportable),
    -- nil that it never ran.
    self._ownedApi = "none"
    if useLegacyOwnedApi() then
        if _G.GetOwnerAuctionItems then
            self._ownedApi = "legacy"
            self:RegisterEvent("AUCTION_OWNED_LIST_UPDATE", "OnOwnedAuctionsLegacyUpdate")
        end
    -- Through the shared member read, which cannot raise.
    elseif auctionHouseMember("QueryOwnedAuctions") then
        self._ownedApi = "modern"
        self:RegisterEvent("OWNED_AUCTIONS_UPDATED", "OnOwnedAuctionsModernUpdate")
        -- Where no scanner is loaded the window closes on AUCTION_HOUSE_CLOSED itself,
        -- deterministically; probed by the scanner's handler, not the flavor.
        if not self.OnAuctionHouseClosed then
            self:AddEventListener("AUCTION_HOUSE_CLOSED", "OnOwnedAuctionsClosed")
        end
    end
end

-- Only where no scanner is loaded — see InitOwnedAuctions. The asker's own frame
-- hears the same close; both are idempotent.
function BBB:OnOwnedAuctionsClosed()
    closeVisit()
end

-- The owned block the account file still holds for this character, or nil. Read, never
-- created.
local function storedLedgerBlock(self)
    if type(self.GetCharacterKey) ~= "function" or type(self.GlobalTable) ~= "function" then
        return nil
    end
    local okKey, key = pcall(self.GetCharacterKey, self)
    if not okKey or key == nil then return nil end
    local okChars, characters = pcall(self.GlobalTable, self, "characters")
    if not okChars or type(characters) ~= "table" then return nil end
    local entry = characters[key]
    local auctions = type(entry) == "table" and entry.auctions or nil
    if type(auctions) ~= "table" or type(auctions.entries) ~= "table" then return nil end
    return auctions
end

-- The rows that block holds from an earlier visit, or 0: a visit's first empty answer over
-- a ledger that had rows is the same shape as an emptied owned cache, so it earns the one
-- confirming ask too.
local function storedLedgerRows(self)
    local block = storedLedgerBlock(self)
    return block and #block.entries or 0
end

function BBB:OnOwnedAuctionsShow()
    -- A new visit ends the previous visit's window and asks.
    local carry = asker.carried
    asker.carried = nil
    resetCoalescer()
    resetAsker(true)
    if useLegacyOwnedApi() then
        -- Only where the store is wired: the legacy arm has no consent-free asker.
        if self._ownedApi ~= nil and type(_G.GetOwnerAuctionItems) == "function" then
            pcall(_G.GetOwnerAuctionItems)
        end
        return
    end
    local now = frameNow()
    if carry and now ~= nil and carry.at ~= nil
        and now - carry.at <= BBB.StoredBound(BBB.OWNED_AUCTIONS_SETTLE_SECONDS, 3) * 4 then
        asker.createdAt = carry.createdAt
        for _, id in ipairs(carry.ids) do
            rememberId(asker.created, asker.createdOrder, id)
            asker.announcedAt[id] = 0
            -- A sold id keeps the count it had: a reopen grants it nothing.
            if carry.sold and carry.sold[id] and asker.created[id] then
                asker.created[id] = carry.sold[id]
            end
        end
    end
    asker.lastStoredRows = storedLedgerRows(self)
    ask(self, "show", false)
end

--- Whether a created auction is the posting run's own: always off Retail and WoW Forever, and
--- there what the post lane says (BBB:AHPostCreatedIsOwn), a lane that cannot say counting.
function BBB:OwnedAuctionsRunCreated(auctionID)
    local current = type(self.AHPostRetailOrForever) == "function"
        and select(2, pcall(self.AHPostRetailOrForever, self))
    if current ~= true or type(self.AHPostCreatedIsOwn) ~= "function" then return true end
    local ok, own = pcall(self.AHPostCreatedIsOwn, self, auctionID)
    return not ok or own ~= false
end

-- A post, cancel, expiry or bid the client reported (modern), with its auction id. Asked
-- on the next frame, so Blizzard's own same-event query goes first, unless an ask went out
-- under DEBOUNCE ago; the settle ask after the burst covers that one.
function BBB:OnOwnedAuctionChanged(event, auctionID)
    if not asker.houseOpen then return end
    local id = auctionIdOf(auctionID)
    if REMOVAL_EVENTS[event] then
        asker.removalSeen = true
        if id then
            forgetId(asker.created, asker.createdOrder, id)
            local cancelMarked = asker.cancelled[id] == true
            rememberId(asker.cancelled, asker.cancelledOrder, id)
            -- An expiry of the same id never takes back a cancel's own mark.
            if asker.cancelled[id] and not cancelMarked then
                asker.cancelled[id] = event ~= "AUCTION_CANCELED" and "expired"
                    or (foreignChange(self, event, id) and "foreign") or true
            end
        end
    elseif event == "AUCTION_HOUSE_AUCTION_CREATED" and id then
        rememberId(asker.created, asker.createdOrder, id)
        asker.announcedAt[id] = asker.answers
        asker.createdAt = frameNow()
    end
    -- A new expectation earns its own confirms and tail.
    if id then asker.confirms, asker.tails = 0, 0 end
    -- A change is read once the posting run rests; on Retail and WoW Forever a listing no post
    -- of the run waits on (the player's own in the game's Sell tab) is read now.
    local foreign = event == "AUCTION_HOUSE_AUCTION_CREATED"
        and not self:OwnedAuctionsRunCreated(id)
    if not foreign then
        local made = event == "AUCTION_HOUSE_AUCTION_CREATED" or event == "AUCTION_CANCELED"
        if (made and restsForeign(self, event, id)) or heldForRest(self) then return end
    end
    armSettle(self)
    local now = frameNow()
    if asker.lastAskAt ~= nil and now ~= nil
        and now - asker.lastAskAt < BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2) then
        return
    end
    local gen = asker.gen
    local reason = type(event) == "string" and event or "change"
    local function go()
        if gen ~= asker.gen then return end
        -- A run that started since the change holds it too.
        if not foreign and heldForRest(self) then return end
        ask(self, reason, false)
    end
    if not BBB.ClientAfter(0, go) then go() end
end

-- Feed the item-name index from a capture's rows, once per unique id, so an owned listing
-- resolves to a name on the desktop. Declared above both readers.
local function recordEntryNames(self, entries)
    -- Callability, not presence: a truthy non-function would raise and lose the capture.
    if type(self.RecordItemName) ~= "function" then return end
    local seen = {}
    for _, row in ipairs(entries) do
        local itemId = row[1]
        if itemId and not seen[itemId] then
            seen[itemId] = true
            self:RecordItemName(itemId)
        end
    end
end

-- Has the client finished assembling the owned result set? Absent or throwing reads as
-- ready: "not ready" forever would be a silent outage. Declared above readModern, which
-- records the answer.
local function ownedResultsReady()
    local probe = auctionHouseMember("HasFullOwnedAuctionResults")
    if type(probe) ~= "function" then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

local function readModern(self, trailing)
    -- The cap through StoredBound: AppData.lua loads after this file and can leave a
    -- non-numeric value.
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    -- No answer at all stores nothing: an empty list in its place would erase a live ledger.
    local list, total, complete = BBB.ReadModernOwnedList(cap)
    if list == nil then return end
    -- Asked by the read itself: a trailing or forced read runs after the gate's answer.
    local ready = ownedResultsReady()
    -- A list cut only by the walk's bound still carries the client's own count.
    local walkMax = math.floor(cap) * 4
    local boundCut = (not complete) and total ~= nil and total > walkMax and #list == walkMax
    local agreed = ready and (complete or boundCut) and not contradicted(self, list)
    local whole = agreed and complete
    local entries = {}
    -- Rows that name no item, or no quantity while unsold: none is a listing it can store.
    local undecodable = 0
    for _, a in ipairs(list) do
        if #entries >= cap then break end
        -- A caged battle pet keys to the Pet Cage item (82800): the wire has one id cell.
        local itemId = type(a.itemKey) == "table" and tonumber(a.itemKey.itemID) or nil
        -- A zero or missing quantity (a lingering sold row) would fail the upload schema.
        local qty = tonumber(a.quantity)
        if itemId and itemId > 0 and qty and qty > 0 then
            entries[#entries + 1] = {
                itemId,
                qty,
                -- The stack total (OwnedAuctionStackTotal).
                BBB.OwnedAuctionStackTotal(a, qty),
                -- The current high bid for the whole stack, 0 when nobody has bid.
                ownedCopper(a.bidAmount),
                -- Seconds first; no band (a sold row included) is 1.
                clampBand(BBB.OwnedAuctionTimeLeftBand(a)),
                clampStatus(a.status),
            }
        elseif not (itemId and itemId > 0) or clampStatus(a.status) ~= 1 then
            undecodable = undecodable + 1
        end
    end
    -- Rows answered and none readable is a shape failure, never "no auctions": declared a
    -- slice, which the store refuses over a held ledger, and said once, as readLegacy does.
    local unreadable = #entries == 0 and undecodable > 0
    if unreadable and not self._ownedDecodeWarned then
        self._ownedDecodeWarned = true
        self:Print(BBB.FormatLabel("CMD_OWNED_DECODE_FAILED",
            "Your %d auctions could not be read, so nothing was stored.", #list))
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("modern", entries, trailing, {
        -- A ledger total only while the client says the set is complete and the visit's
        -- own events agree: a page count would override `truncated` in both completeness
        -- ladders, which prefer an exact covered total. A contradicted empty read is a
        -- slice, which the store refuses.
        listingsTotal = agreed and total or nil,
        truncated = (not whole) or (#entries >= cap) or unreadable,
        unattributable = unreadable and undecodable or nil,
    })
end

checkUnstoredAnswer = function(self)
    if not ownedResultsReady() then return end
    local list, _, complete = BBB.ReadModernOwnedList(BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500))
    if list == nil or not complete then return end
    -- A read nothing stores still settles what a store would have: the next empty answer
    -- over these rows is held once, and a hold or a removal does not outlive them.
    if not contradicted(self, list) then
        asker.lastStoredRows = #list
        asker.removalSeen, asker.emptyHeld = false, false
    end
end

-- One re-read at a time, stranded by the next reset; none against a shut frame.
local function armLegacyReread(self, read)
    if legacyRereadArmed then return end
    local generation = coalesceGeneration
    legacyRereadArmed = true
    local armed = BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2), function()
        if generation ~= coalesceGeneration then return end
        legacyRereadArmed = false
        if auctionHouseVisible() == false then return end
        protectedRead(self, read, true)
    end)
    if not armed then legacyRereadArmed = false end
end

local function readLegacy(self, trailing)
    -- Both returns: the second is the server's total, recorded as `truncated` when it
    -- exceeds the readable batch (whether the owner batch caps is unsettled), never a
    -- reason to refuse the capture. A refused or non-count answer refuses the read
    -- instead: it would look exactly like a genuine empty ledger and store a phantom mass
    -- cancellation over a live one. Reported once per session.
    local countOk, rawNum, rawTotal = BBB.ClientCallAll(_G.GetNumAuctionItems, "owner")
    local num
    if countOk then num = ownedCount(rawNum) end
    if num == nil then
        if not self._ownedCountWarned then
            self._ownedCountWarned = true
            self:Print(BBB.FormatLabel("CMD_OWNED_COUNT_UNREADABLE",
                "The owner-list count could not be read. Nothing was stored."))
        end
        return
    end
    -- An unreadable total degrades to `num`, the only count there is.
    local total = ownedCount(rawTotal) or num
    -- The cap through StoredBound (see readModern).
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    -- A bound on the walk itself: `#entries >= cap` never advances while rows are being
    -- dropped, so a bogus `num` would drive that many full reads per event. cap * 4 leaves
    -- room for refused rows; the raw counts stay for listingsTotal.
    local walk = math.min(num, cap * 4)
    local entries = {}
    local incomplete = false
    -- Rows neither source could name: counted, never folded into `incomplete` (which
    -- refuses the capture), or one unreadable row type would wedge the lane.
    local unattributable = nil
    for i = 1, walk do
        if #entries >= cap then break end
        -- name,texture,count,quality,canUse,level,levelColHeader,minBid,minIncrement,
        -- buyoutPrice,bidAmount,highBidder,bidderFullName,owner,ownerFullName,
        -- saleStatus,itemId,hasAllInfo, through ClientCallAll (the leading `_` is pcall's
        -- ok flag); a refusal yields nils and the row falls to the unattributable arm.
        local _, _, _, count, _, _, _, _, _, _, buyout, bid,
              _, _, _, _, saleStatus, apiItemId, hasAllInfo =
            BBB.ClientCallAll(_G.GetAuctionItemInfo, "owner", i)
        -- Return 17 is itemID in the signature with hasAllInfo at 18, and it decides
        -- correctness: a caged pet's link is a battlepet link the item pattern cannot
        -- read. The link parse is the fallback.
        local itemId = tonumber(apiItemId)
        if not (itemId and itemId > 0) then
            -- Through ClientCall: an unreadable link makes this row unattributable.
            local link = BBB.ClientCall(_G.GetAuctionItemLink, "owner", i)
            itemId = (type(link) == "string") and tonumber(link:match("item:(%d+)")) or nil
        end
        local status = clampStatus(saleStatus)
        -- GetAuctionItemTimeLeft is a band for an active row but the mail delivery
        -- countdown (seconds) for a sold one, as Blizzard's owner tab reads it, so only an
        -- active row asks; a sold row takes clampBand's 1, matching the modern reader.
        local band = nil
        if status == 0 then
            band = BBB.ClientCall(_G.GetAuctionItemTimeLeft, "owner", i)
        end
        count = tonumber(count)
        if hasAllInfo == false then
            -- The client has not resolved this row; skipping it would pass a partial list
            -- as complete.
            incomplete = true
        elseif itemId and itemId > 0 and count and count > 0 then
            entries[#entries + 1] = {
                itemId,
                count,
                ownedCopper(buyout),
                -- Return 11, the current high bid for the stack (0 with no bidder). The
                -- asking bid is not substituted: that would erase "nobody bid" versus "bid
                -- at the asking price", and the modern row has no minBid.
                ownedCopper(bid),
                clampBand(band), -- an active row's band is already 1..4
                status,
            }
        elseif not (itemId and itemId > 0) then
            unattributable = (unattributable or 0) + 1
        end
    end
    -- Keep the prior complete capture rather than store a partial read, and read again
    -- once rows have had time to resolve: Blizzard's owner tab re-renders on a timer and
    -- the client owes no second event. Bounded by OWNED_AUCTIONS_PENDING_SKIP_MAX (a row
    -- that never resolves must not refuse every capture); past it, store what resolved as
    -- a slice. StoredBudget: an unreadable budget is 0.
    if incomplete then
        incompleteSkips = incompleteSkips + 1
        if incompleteSkips <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then
            armLegacyReread(self, readLegacy)
            return
        end
    end
    -- Rows counted and none attributable is a tuple-shape failure, never "no auctions":
    -- declared a slice, which StoreOwnedAuctions refuses when empty. `num > 0` is what a
    -- genuine empty ledger clears.
    local unreadable = num > 0 and #entries == 0
    if unreadable and not self._ownedDecodeWarned then
        self._ownedDecodeWarned = true
        -- Once per session: otherwise the lane fails silently while the desktop syncs a
        -- stale snapshot.
        self:Print(BBB.FormatLabel("CMD_OWNED_DECODE_FAILED",
            "Your %d auctions could not be read, so nothing was stored.", num))
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("legacy", entries, trailing, {
        -- `total` stays on a forced read: it is still a ledger count, so the ladders
        -- render "stored of total".
        listingsTotal = total,
        -- A client advertising more rows than the walk visits makes these entries a slice.
        truncated = (total > num) or (num > walk) or (#entries >= cap) or incomplete
            or unreadable,
        unattributable = unattributable,
    })
end

function BBB:OnOwnedAuctionsModernUpdate()
    -- Before the gate below: a not-ready answer is still an answer.
    noteAnswered()
    -- Gate before the coalescer: an event fired while the result set assembles would
    -- store a partial or empty ledger over a real one, and gating inside the read would
    -- spend the window on a read that stored nothing. Bounded by
    -- OWNED_AUCTIONS_PENDING_SKIP_MAX; the forced read records no total and sets truncated.
    if not ownedResultsReady() then
        -- No paging request: no client publishes one for the owned list (only browse,
        -- commodity and item searches page). The next OWNED_AUCTIONS_UPDATED is the client's.
        pendingSkips = pendingSkips + 1
        if pendingSkips <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then
            return
        end
    end
    coalesce(self, readModern)
end

function BBB:OnOwnedAuctionsLegacyUpdate()
    coalesce(self, readLegacy)
end

-- `stats` is optional {listingsTotal, truncated, unattributable} from the reader that
-- produced `entries`, in the shape ScanStore.lua's StoreExport already uses.
function BBB:StoreOwnedAuctions(api, entries, trailing, stats)
    -- A zero-row capture is either the player's last auction gone with the frame open
    -- (real data) or the frame shut and the list dropped (no answer, which would erase a
    -- live ledger). Refuse only the second, on a positive reading of "closed", either edge.
    if #entries == 0 and auctionHouseVisible() == false then return end
    -- Nor store an empty capture its reader declared a slice over rows: that is no answer,
    -- and the completeness flags describe rows, they cannot restore them. Over a stored
    -- block that is itself empty the slice loses no row and withdraws the block's claim
    -- of being whole, so it is stored.
    if #entries == 0 and stats and stats.truncated then
        local held = storedLedgerBlock(self)
        if held == nil or #held.entries > 0 then return end
    end
    local entry = self:EnsureCharacterEntry()
    if not entry then return end
    entry.auctions = {
        api = api,
        entries = entries,
        -- When this block was observed (the record's capturedAt is re-stamped by other
        -- collectors); omitted without a clock rather than zeroed.
        at = self:ServerNow(),
        -- listingsTotal is what the client advertised; truncated says the rows are a slice
        -- (true at exactly OWNED_AUCTIONS_MAX, over-declaring on purpose).
        listingsTotal = stats and stats.listingsTotal or nil,
        truncated = stats and stats.truncated or false,
        -- Rows the client answered for and no source could name. Absent when none.
        unattributable = stats and stats.unattributable or nil,
    }
    -- Refresh the location record's auctions block where the ledger changes. Contained:
    -- a raise there must not cost the stored ledger.
    if type(self.OnLocationsOwnedAuctions) == "function" then
        pcall(self.OnLocationsOwnedAuctions, self)
    end
    -- The open Dashboard reads this ledger under the grant and hears nothing else.
    if type(self.NotifyDashboardItems) == "function" then
        pcall(self.NotifyDashboardItems, self)
    end
    -- A whole ledger ends any wait the skip budgets were counting.
    if not entry.auctions.truncated then
        pendingSkips = 0
        incompleteSkips = 0
    end
    asker.lastStoredRows = #entries
    asker.removalSeen = false
    asker.emptyHeld = false
end
