-- Reads the character's own auction listings, from the modern or the legacy auction house, and
-- stores them in `entry.auctions`.

local _, BBB = ...

BBB.OWNED_AUCTIONS_MAX = BBB.OWNED_AUCTIONS_MAX or 500

-- Seconds a completed read suppresses further ones, and the least spacing between two immediate
-- asks.
BBB.OWNED_AUCTIONS_DEBOUNCE = BBB.OWNED_AUCTIONS_DEBOUNCE or 2

-- How many reads one visit may refuse as "still assembling" before it reads anyway: a "not yet"
-- that never ends would otherwise silence the capture.
BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX = BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX or 3

-- The asker's bounds, times in seconds. A parked ask re-reads the gate because the ready event may
-- never fire. CONFIRM asks follow while a read contradicts the client's own events; the slow TAIL
-- asks go on while a created auction or a lost read is still missing, after one late ask
-- (armLateAsk) on a visit no answer has reached. An ask over WINDOW_CALLS per WINDOW is deferred,
-- never dropped. EXPECT_MAX bounds the auction ids remembered per visit.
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
-- A post's own reads wait until the player, or another addon that posts, has rested this long: the
-- house answers one message at a time, and a read between two posts can make it lose one.
BBB.OWNED_AUCTIONS_REST_SECONDS = BBB.OWNED_AUCTIONS_REST_SECONDS or 8

local function clampBand(v)
    v = tonumber(v) or 1
    -- The stored scale has no "unknown", and keeping a real listing at 1 beats dropping it.
    if v < 1 then return 1 elseif v > 4 then return 4 else return v end
end

-- The desktop drops any status but 0 or 1.
local function clampStatus(v)
    return (tonumber(v) == 1) and 1 or 0
end

-- Nil means the client did not answer: NaN, a negative, an infinity or a fraction would corrupt a
-- walk.
local function ownedCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- Anything but a non-negative safe integer becomes 0 and the row is kept; a non-finite value would
-- not read back from SavedVariables.
local function ownedCopper(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if n >= 2 ^ 53 or n ~= math.floor(n) then return 0 end
    return n
end

-- Type-tested, because another addon may have left anything on `C_AuctionHouse`.
local function auctionHouseMember(member)
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    local value = ns[member]
    if type(value) ~= "function" then return nil end
    return value
end

-- The bands' edges, for a client without `GetTimeLeftBandInfo`.
local OWNED_BAND_EDGES_SECONDS = { 30 * 60, 2 * 60 * 60, 12 * 60 * 60 }

-- The 1..4 time-left band, or nil. Seconds come first: the band alone put every listing on a WoW
-- Forever client at band 1. A sold row answers nil, because its seconds count down to the mail.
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

-- On the modern house `buyoutAmount` is the price of one unit while an auction is up, and on a sold
-- row what the buyer paid for all of it. Both functions answer 0 where the price is not known.
local function ownedPrice(info, quantity)
    local count = type(info) == "table" and ownedCount(quantity) or nil
    if not count then return 0, 1, false end
    return ownedCopper(BBB.PlainValue(info.buyoutAmount)), count,
        tonumber(BBB.PlainValue(info.status)) == 1
end

function BBB.OwnedAuctionStackTotal(info, quantity)
    local price, count, sold = ownedPrice(info, quantity)
    return sold and price or ownedCopper(price * count)
end

function BBB.OwnedAuctionUnitPrice(info, quantity)
    local price, count, sold = ownedPrice(info, quantity)
    if not sold then return price end
    return price % count == 0 and price / count or 0
end

--- When an auction ends, in `ServerNow` seconds. Nil for a sold row, whose seconds count down to
--- the mail.
function BBB.OwnedAuctionEndsAt(info, now)
    if type(info) ~= "table" or tonumber(BBB.PlainValue(info.status)) == 1 then return nil end
    local seconds, at = tonumber(BBB.PlainValue(info.timeLeftSeconds)), tonumber(now)
    if seconds == nil or at == nil or seconds ~= seconds or at ~= at or seconds < 0
        or seconds >= math.huge then
        return nil
    end
    return at + math.floor(seconds)
end

--- Rounded up to the minute, so it never says less than is left.
function BBB.AuctionTimeLeftText(endsAt, now)
    endsAt, now = tonumber(endsAt), tonumber(now)
    local left = endsAt ~= nil and now ~= nil and endsAt - now or nil
    if left == nil or left ~= left or left <= 0 then return nil end
    return BBB.AgeSpanText(math.ceil(left / 60) * 60, { units = 2 })
end

-- The hour where the Long band ends, which the words for bands 3 and 4 name: 8 on Classic Era, 12
-- elsewhere. The generation decides where to ask, because `C_AuctionHouse` also exists on clients
-- that run the legacy house.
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

-- Finding `C_AuctionHouse` proves nothing: Classic clients that run the legacy house export it too.
local function useLegacyOwnedApi()
    local probe = _G.IsUsingLegacyAuctionClient
    if type(probe) == "function" then
        local ok, isLegacy = pcall(probe)
        if ok then return isLegacy and true or false end
    end
    -- Retail has no legacy auction API; elsewhere the legacy call's presence decides.
    if BBB.IS_RETAIL then return false end
    return _G.GetOwnerAuctionItems ~= nil
end

-- The owned-list getters answer only while the auction frame is up.
local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

-- True is open, false is closed, nil is no recognised frame, which never counts as closed.
local function auctionHouseVisible()
    for _, name in ipairs(AUCTION_FRAMES) do
        local frame = _G[name]
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            -- A secret answer reads as shut, so an empty reading is refused.
            if ok then return BBB.PlainValue(shown) and true or false end
        end
    end
    return nil
end

-- Some clients may key the rows from 0. `rawget`, because the table is the client's own.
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

-- An auction runs two days at most, but the house sometimes keeps one it should have removed, whose
-- negative time left reads as 49,710 days. An unsold row with more than three days left is no
-- auction.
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

-- The player's own modern listings: `list, total, complete`, or nil when the client gave no answer.
-- Dead rows are dropped only after both getters have run: a list shorter than its count sends the
-- read to the other getter.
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
        -- Some getters index from 0, as `GetReplicateItemInfo` does, and answer nothing at 1.
        local ok, row = pcall(infoAt, 0)
        if ok and type(row) == "table" and row.auctionID ~= nil then
            list, complete = walk(0)
        end
    end
    if #list < total or total == 0 then
        -- A nil row inside the count is a passing state of the client; the table getter may hold
        -- more rows.
        local rows, whole = ownedTableRows(walkMax)
        if rows ~= nil and #rows > #list then
            local held = math.max(total, #rows)
            return rows, held, whole and #rows >= held
        end
    end
    return list, total, complete
end

-- ── Burst coalescing ────────────────────────────────────────────────────────
--
-- The owner-list events fire again on every post, cancel, buyout and expiry. The first one is read
-- at once, because the list is readable only while the frame is open; the rest of the burst owes
-- one trailing read.
local suppressing = false
local droppedDuringWindow = false
-- `C_Timer.After` cannot be cancelled, so a timer checks this before it touches a later visit's
-- window.
local coalesceGeneration = 0
-- Modern reads refused as not ready.
local pendingSkips = 0
-- Legacy reads refused because a row had not resolved.
local incompleteSkips = 0
local legacyRereadArmed = false
-- Once per session: a client that throws on a row throws on every read.
local readFaultReported = false

local function resetCoalescer()
    suppressing = false
    droppedDuringWindow = false
    pendingSkips = 0
    incompleteSkips = 0
    legacyRereadArmed = false
    coalesceGeneration = coalesceGeneration + 1
end

local function reportOwnerFault(self, err)
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("data", err, "owner list read") end
    if readFaultReported or type(self.Print) ~= "function" then return end
    readFaultReported = true
    self:Print(BBB.FormatLabel("CMD_FAULT_OWNER_READ",
        "Your auctions could not be read: %s", tostring(err))
        .. BBB.LocaleLabel("CMD_FAULT_REPORT",
            " — please report it at bootybaybroker.com."))
end

-- One throwing row must not cost the rest of the visit.
local function protectedRead(self, read)
    local ok, err = pcall(read, self)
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
    protectedRead(self, read)
    -- An unreadable setting becomes the shipped 2, never 0, which means no debounce.
    local delay = BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2)
    if delay <= 0 then
        suppressing = false
        return
    end
    local scheduled = BBB.ClientAfter(delay, function()
        if generation ~= coalesceGeneration then return end
        suppressing = false
        if droppedDuringWindow then
            droppedDuringWindow = false
            protectedRead(self, read)
        end
    end)
    -- Without a timer nothing would ever clear `suppressing`.
    if not scheduled then suppressing = false end
end

-- ── The owned-list asker (modern house) ─────────────────────────────────────
--
-- The only sender of `C_AuctionHouse.QueryOwnedAuctions`. A message sent while
-- `IsThrottledMessageSystemReady()` is false can be queued or dropped, so an ask waits for the
-- gate, and a query that is never answered is sent again. Everything here is session memory.
local asker = {
    arm = nil, frame = nil, houseOpen = false, gen = 0,
    parked = false, parkedReason = nil, rechecks = 0, recheckArmed = false,
    sentAt = nil, answered = true, resends = 0, sendSerial = 0, deadlineArmed = false,
    lastAskAt = nil, settleToken = 0, settleArmed = false,
    spend = {}, windowArmed = false, deferredReason = nil,
    created = {}, createdOrder = {}, cancelled = {}, cancelledOrder = {},
    confirms = 0, confirmArmed = false, tails = 0, tailArmed = false, lateArmed = false,
    -- `lateDue`, whether the late ask's timer still runs.
    lateDue = false, readOwed = false,
    lastStoredRows = 0, removalSeen = false, emptyHeld = false, emptyHeldSerial = 0,
    -- Frame clock of the last created event.
    createdAt = nil,
    -- Created ids that a close interrupted, with the frame clock of that close.
    carried = nil,
    lastReason = nil, heard = false,
    -- Answers heard this visit, and how many had been heard when each created id was announced: no
    -- read can list an id announced since the last answer.
    answers = 0, announcedAt = {},
    -- `activeAt`: the player last seen at a posting surface. `foreignAt`: another addon's last post
    -- or cancel. `foreignUnread`: no whole answer has come since then.
    activeAt = nil, foreignAt = nil, foreignUnread = false, restOwed = false, restArmed = false,
    -- Whether the running multisell is another addon's, decided at its first event, because our
    -- post lane has closed its own by the last one. Nil while unknown.
    multisellForeign = nil,
}

-- Leaves `carried` alone: the close sets it and the next show uses it.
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
    asker.tailArmed, asker.lateArmed, asker.lateDue, asker.readOwed = false, false, false, false
    asker.lastStoredRows, asker.removalSeen, asker.emptyHeld = 0, false, false
    asker.emptyHeldSerial = 0
    asker.lastReason, asker.heard = nil, false
    asker.answers, asker.announcedAt = 0, {}
    asker.activeAt, asker.foreignAt, asker.multisellForeign = nil, nil, nil
    asker.foreignUnread = false
    asker.restOwed, asker.restArmed = false, false
    asker.depositSince, asker.depositSeen = nil, nil
end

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

local function visibleHousePage(name)
    local house = _G.AuctionHouseFrame
    local page = type(house) == "table" and rawget(house, name) or nil
    if type(page) ~= "table" or type(page.IsVisible) ~= "function" then return nil end
    local ok, shown = pcall(page.IsVisible, page)
    if ok and BBB.PlainValue(shown) == true then return page end
end

-- A throttled send makes Blizzard's Sell tab compare the deposit with the player's money.
local function missingDeposit(page, name)
    if name == "ItemSellFrame" and BBB.PlainValue(page.multisellInProgress) then return false end
    local item = BBB.PlainValue(page:GetItem())
    return type(item) == "table" and BBB.PlainValue(item:IsValid()) == true
        and BBB.PlainValue(page:GetDepositAmount()) == nil
end

local function waitingForDeposit(name)
    local page = visibleHousePage(name)
    if not page or type(page.GetDepositAmount) ~= "function" then return false end
    local ok, missing = pcall(missingDeposit, page, name)
    return ok and missing == true
end

-- The game's own searches compare a deposit that stays missing too, so a longer wait would only cost the list.
local DEPOSIT_WAIT_SECONDS = 3

local function depositHeld()
    local now = frameNow()
    if not now or not (waitingForDeposit("ItemSellFrame") or waitingForDeposit("CommoditiesSellFrame")) then
        return false
    end
    -- One that nobody asked about for two seconds is over, and the next has its own time.
    if not asker.depositSeen or now - asker.depositSeen > 2 then asker.depositSince = now end
    asker.depositSeen = now
    return now - asker.depositSince < DEPOSIT_WAIT_SECONDS
end

-- Whether a send has to wait, and whether only for the deposit.
local function gateShut()
    local ready = auctionHouseMember("IsThrottledMessageSystemReady")
    if ready then
        local ok, open = pcall(ready)
        if ok and BBB.PlainValue(open) == false then return true, false end
    end
    local held = depositHeld()
    return held, held
end

-- The deadline timer decides while it is armed, the clock otherwise. With neither, nothing is held.
local function queryOutstanding(now)
    if asker.sentAt == nil or asker.answered then return false end
    if asker.deadlineArmed then return true end
    return now ~= nil
        and now - asker.sentAt < BBB.StoredBound(BBB.OWNED_AUCTIONS_QUERY_DEADLINE, 8)
end

-- Seconds until the rolling window admits another ask; nil when it admits one now.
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

-- A re-send keeps its name while parked or deferred, so it never earns a second one.
local function heldReason(current, reason)
    if current == nil or reason == "resend" then return reason end
    return current
end

-- Past GATE_RECHECK_MAX the ask waits for the ready event alone and is never sent blind: sending on
-- every edge can hold the gate shut for a long time.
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
    if not armed then asker.recheckArmed = false end
end

-- One last ask per visit, when every re-send is spent and nothing was ever answered. Half a window
-- later, so that whatever held the gate has had time.
local function armLateAsk(self)
    if asker.lateArmed or not asker.houseOpen then return end
    asker.lateArmed, asker.lateDue = true, true
    local gen = asker.gen
    local armed = BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_WINDOW, 60) / 2, function()
        if gen ~= asker.gen then return end
        asker.lateDue = false
        if not asker.heard then ask(self, "late", false) end
    end)
    if not armed then asker.lateArmed, asker.lateDue = false, false end
end

-- Whether an ask is out or goes out by itself: held by the gate, the window or a run's rest, or on
-- a timer of the asker's. False once every one the visit gets is spent.
local function asking()
    return asker.parked or queryOutstanding(frameNow()) or asker.windowArmed or asker.settleArmed
        or asker.confirmArmed or asker.tailArmed or asker.lateDue or asker.restOwed
end

-- The last ask went unanswered: no event tells the pages that their wait is over.
local function tellSpent()
    for _, name in ipairs({ "AuctioningRefresh", "CancelScanRefresh" }) do
        if type(BBB[name]) == "function" then pcall(BBB[name], BBB) end
    end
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
        -- `true` skips the window check: a clock that did not move would defer it forever.
        ask(self, why, true)
    end
    if not BBB.ClientAfter(wait, release) then release() end
end

local function sendQuery(self, query, now, reason)
    asker.parked, asker.parkedReason, asker.rechecks = false, nil, 0
    if now ~= nil then asker.spend[#asker.spend + 1] = now end
    asker.lastAskAt = now
    pendingSkips = 0
    if reason ~= "resend" and reason ~= "late" then asker.resends = 0 end
    -- Marked before the call, because the client can announce a drop inside it.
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
    -- A drop announced inside the call has already parked the re-send.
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
        elseif not asker.heard and not asker.lateArmed then
            armLateAsk(self)
        else
            -- A visit that heard answers, or lost its late ask too, leaves the lost read to the
            -- slow tail.
            asker.readOwed = true
            armTail(self)
            if not asking() then tellSpent() end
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

--- Asks the client for the owned list, on every install. Answers "sent", "parked" (goes out when
--- the gate opens), "outstanding" (one is unanswered), "deferred" (goes out when the window admits
--- it), "closed" (no visit) or "unsupported".
function BBB:OwnedAuctionsAsk(reason)
    return ask(self, reason, false)
end

-- On the next frame, so that modules woken by the same event each re-read the gate instead of all
-- sending at once.
local function resumeParked(self)
    if not asker.parked or not asker.houseOpen then return end
    local shut, deposit = gateShut()
    if shut then
        if deposit then asker.rechecks = 0 armRecheck(self) end
        return
    end
    local gen = asker.gen
    local function go()
        if gen ~= asker.gen or not asker.parked then return end
        ask(self, asker.parkedReason or "ready", false)
    end
    if not BBB.ClientAfter(0, go) then go() end
end

-- The event names no message, so it counts only while a query of ours is unanswered.
local function onThrottleDropped(self)
    if not queryOutstanding(frameNow()) then return end
    if asker.resends >= BBB.StoredBudget(BBB.OWNED_AUCTIONS_RESEND_MAX) then return end
    asker.resends = asker.resends + 1
    asker.sentAt = nil
    asker.parked = true
    asker.parkedReason = "resend"
    armRecheck(self)
end

-- While the player is posting, the reads those posts would cause wait for a rest of REST_SECONDS,
-- then one goes out.
local function posting(now)
    if asker.activeAt == nil or now == nil then return false end
    if now - asker.activeAt < BBB.StoredBound(BBB.OWNED_AUCTIONS_REST_SECONDS, 8) then return true end
    -- A multisell still being listed keeps the run going, however long it takes.
    if type(BBB.AHPostListingItem) ~= "function" then return false end
    local ok, item = pcall(BBB.AHPostListingItem, BBB)
    return ok and item ~= nil
end

local function foreignRun(now)
    return asker.foreignAt ~= nil and now ~= nil
        and now - asker.foreignAt < BBB.StoredBound(BBB.OWNED_AUCTIONS_REST_SECONDS, 8)
end

local function armRest(self)
    asker.restOwed = true
    if asker.restArmed then return end
    local rest = BBB.StoredBound(BBB.OWNED_AUCTIONS_REST_SECONDS, 8)
    local now = frameNow()
    local wait, last = rest, asker.activeAt
    if last == nil or (asker.foreignAt ~= nil and asker.foreignAt > last) then last = asker.foreignAt end
    if last ~= nil and now ~= nil then wait = math.max(0, last + rest - now) end
    -- Past the rest only a running multisell still holds the read, so look again each second.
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

-- Whether a cancel of the player's own waits to be confirmed; expiries and other addons' cancels do
-- not count.
local function cancelOwed()
    for _, why in pairs(asker.cancelled) do
        if why ~= "expired" and why ~= "foreign" then return true end
    end
    return false
end

-- A follow-up ask waits for the rest too, unless it confirms the player's own cancel.
local function heldForRest(self)
    local now = frameNow()
    if cancelOwed() or not (posting(now) or foreignRun(now)) then return false end
    armRest(self)
    return true
end

-- Whether a reported post or cancel is another addon's (Retail and WoW Forever): nothing of ours
-- accounts for it, and the game's own page for it is not on screen.
local function foreignChange(self, event, id)
    local function answers(name)
        if type(self[name]) ~= "function" then return nil end
        local ok, value = pcall(self[name], self)
        if ok then return value end
        return nil
    end
    if answers("AHPostRetailOrForever") ~= true then return false end
    if event == "AUCTION_CANCELED" then
        return answers("AHCancelRecent") ~= true and not visibleHousePage("AuctionsFrame")
    end
    if type(self.AHPostCreatedIsOwn) == "function" then
        local ok, own, counted = pcall(self.AHPostCreatedIsOwn, self, id)
        if ok and (own == false or counted == true) then return false end
    end
    local lane = answers("AHPostQueueState")
    return not (type(lane) == "table" and lane.observing == true)
        and answers("AHPostListingItem") == nil
        and not visibleHousePage("ItemSellFrame") and not visibleHousePage("CommoditiesSellFrame")
end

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

--- Call when the player posts, picks a row, types a term or points at the press: a read then would
--- shut the game's gate under that press. Answers whether a visit is open.
function BBB:OwnedAuctionsNoteActivity()
    if not asker.houseOpen then return false end
    asker.activeAt = frameNow()
    return true
end

-- One more ask after the last change of a burst. A query still outstanding buys one short wait, so
-- the answer is newer than the change.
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

-- Each confirm waits twice as long as the last. False once they are spent.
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
        -- A later answer may have settled what this confirm was armed for.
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

-- The auction ids the client's events named: a set, and its insertion order so that the oldest is
-- dropped first.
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

-- The slow ask, one at a time, while a created id is still missing or a read was lost. Never sent
-- at once when no timer can be armed, or it would loop.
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

local function auctionIdOf(value)
    local id = tonumber(value)
    if id == nil or id ~= id or id <= 0 or id >= math.huge or id ~= math.floor(id) then
        return nil
    end
    return id
end

local REMOVAL_EVENTS = { AUCTION_CANCELED = true, AUCTION_HOUSE_AUCTIONS_EXPIRED = true }

-- Whether a complete read disagrees with the visit's events: a created id it lacks, a cancelled or
-- expired id it still holds, or an empty list right after one with rows and no removal. True means
-- treat it as a slice and ask again.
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
        -- A sold id's value counts the answers that lacked it: its row leaves the list unannounced
        -- once the money is taken, so after CONFIRM_MAX of them it is believed gone. Not sooner
        -- than the confirms take to run, because the house may list a new auction seconds late.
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
        -- Rows without an auction id can neither confirm nor refute one.
        clearExpectations()
    end
    local unmet = next(asker.created) ~= nil or next(asker.cancelled) ~= nil
    -- A held empty list needs the answer to a newer query; a trailing re-read of the same list is
    -- not that.
    if asker.emptyHeld and asker.sendSerial == asker.emptyHeldSerial and #list == 0
        and not asker.removalSeen then
        return true
    end
    local emptyAfterRows = #list == 0 and asker.lastStoredRows > 0
        and not asker.removalSeen and not asker.emptyHeld
    if not unmet and not emptyAfterRows then
        asker.confirms, asker.tails = 0, 0
        -- This answer already holds what the other addon's run changed.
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
    -- Confirms spent: a cancelled id and an empty list are believed now. A created auction never
    -- leaves the list without its own removal event, so while one is missing the read stays a slice
    -- and the slow tail asks on.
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

-- On a frame of its own, because AceEvent binds one handler per event and other modules hold
-- several of these.
local ASKER_FRAME_EVENTS = {
    -- Without the characters grant nothing registers this one on AceEvent.
    "OWNED_AUCTIONS_UPDATED",
    -- The only sign of a sale while the house is open. The sold row stays listed until its money is
    -- mailed.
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

-- Any answer counts, whoever asked. A re-send parked for a drop that was another sender's is no
-- longer owed.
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

local function soldNotification(kind)
    local enum = _G.Enum
    local names = type(enum) == "table" and enum.AuctionHouseNotification or nil
    if type(names) ~= "table" or names.AuctionSold == nil then return false end
    return kind == names.AuctionSold
end

-- Checks an answer that is not stored (no characters grant), so created and cancelled ids are
-- confirmed on every install.
local checkUnstoredAnswer

-- Created ids still missing are carried to a visit that follows at once, because the server can
-- list an auction seconds late.
local function closeVisit()
    -- One close can arrive twice, from the event listeners and from the asker's frame.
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
            -- A number marks the id as sold: a read should still list its row, but it is no longer
            -- a listing to wait for.
            local id = auctionIdOf(third)
            if id and asker.created[id] then asker.created[id] = tonumber(asker.created[id]) or 0 end
            self:OnOwnedAuctionChanged(event, nil)
        end
    elseif event == "AUCTION_HOUSE_CLOSED" then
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

--- A copy, so that callers cannot change the asker's state.
function BBB:OwnedAuctionsState()
    local function copySet(set, listingsOnly)
        local out = {}
        for key, value in pairs(set) do
            if not (listingsOnly and type(value) == "number") then out[key] = value end
        end
        return out
    end
    -- A sold auction is no listing to wait for.
    local created, cancelled = copySet(asker.created, true), copySet(asker.cancelled)
    local pendingCreated = 0
    -- Announced since the last answer, so no read can list them yet.
    local createdUnread = {}
    for id in pairs(created) do
        pendingCreated = pendingCreated + 1
        if asker.announcedAt[id] == asker.answers then createdUnread[id] = true end
    end
    -- Whether one announced since the last answer has sold already: no listing to wait on, but the
    -- list read last is behind by its sold row, for as long as another is asked for.
    local soldUnread, asks = false, asking()
    for id, value in pairs(asks and asker.created or {}) do
        if type(value) == "number" and asker.announcedAt[id] == asker.answers then soldUnread = true end
    end
    return {
        arm = asker.arm,
        houseOpen = asker.houseOpen,
        parked = asker.parked,
        -- How many queries went out this session.
        sends = asker.sendSerial,
        outstanding = queryOutstanding(frameNow()),
        asking = asks,
        settling = asker.settleArmed,
        confirming = asker.confirmArmed,
        deferred = asker.windowArmed,
        -- Another addon's run changed the list, which is read once that run has rested.
        resting = asker.restOwed and asker.foreignUnread,
        -- Another addon is posting or cancelling now.
        foreignRun = foreignRun(frameNow()),
        created = created,
        cancelled = cancelled,
        pendingCreated = pendingCreated,
        createdUnread = createdUnread,
        soldUnread = soldUnread,
        expecting = pendingCreated > 0 or next(cancelled) ~= nil or asker.emptyHeld,
        lastReason = asker.lastReason,
    }
end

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

--- The half that needs no consent and stores nothing. Safe to run again in the middle of a visit.
function BBB:InitOwnedAuctionAsker()
    if useLegacyOwnedApi() or auctionHouseMember("QueryOwnedAuctions") == nil then return end
    asker.arm = "modern"
    -- Priority 10, behind the scanner's 0: its first query slot is time-critical, this list is not.
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnOwnedAuctionsShow", 10)
    -- Each on its own, because registering an event the client does not know raises.
    for _, event in ipairs(CHANGE_EVENTS) do
        pcall(self.AddEventListener, self, event, "OnOwnedAuctionChanged")
    end
    ensureAskerFrame(self)
end

--- The half that stores, under the characters grant.
function BBB:InitOwnedAuctions()
    resetCoalescer()
    if type(self.InitOwnedAuctionAsker) == "function" then
        pcall(self.InitOwnedAuctionAsker, self)
    end
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnOwnedAuctionsShow", 10)
    -- Only the chosen path's event: registering one the client does not know raises, and Retail has
    -- no `AUCTION_OWNED_LIST_UPDATE`. `_ownedApi` "none" means this ran and found no API; nil means
    -- it never ran.
    self._ownedApi = "none"
    if useLegacyOwnedApi() then
        if _G.GetOwnerAuctionItems then
            self._ownedApi = "legacy"
            self:RegisterEvent("AUCTION_OWNED_LIST_UPDATE", "OnOwnedAuctionsLegacyUpdate")
        end
    elseif auctionHouseMember("QueryOwnedAuctions") then
        self._ownedApi = "modern"
        self:RegisterEvent("OWNED_AUCTIONS_UPDATED", "OnOwnedAuctionsModernUpdate")
        -- Where no scanner is loaded, nothing else handles the close.
        if not self.OnAuctionHouseClosed then
            self:AddEventListener("AUCTION_HOUSE_CLOSED", "OnOwnedAuctionsClosed")
        end
    end
end

function BBB:OnOwnedAuctionsClosed()
    closeVisit()
end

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

-- A visit's first empty answer over a ledger that had rows may only be a client that has not filled
-- its list, so it is confirmed once. The Dashboard keeps a list of its own, the only one without the
-- characters grant.
local function storedLedgerRows(self)
    local block, own = storedLedgerBlock(self), 0
    if type(self.DashboardOwnUp) == "function" then
        local ok, up = pcall(self.DashboardOwnUp, self)
        own = ok and tonumber(up) or 0
    end
    return math.max(block and #block.entries or 0, own)
end

function BBB:OnOwnedAuctionsShow()
    local carry = asker.carried
    asker.carried = nil
    resetCoalescer()
    resetAsker(true)
    if useLegacyOwnedApi() then
        -- Only where the store is on: the legacy house has no asker that works without consent.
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
            -- A sold id keeps its count across a reopen.
            if carry.sold and carry.sold[id] and asker.created[id] then
                asker.created[id] = carry.sold[id]
            end
        end
    end
    asker.lastStoredRows = storedLedgerRows(self)
    ask(self, "show", false)
end

--- Whether a created auction belongs to the posting run. True off Retail and WoW Forever, and
--- whenever the post lane cannot say.
function BBB:OwnedAuctionsRunCreated(auctionID)
    local current = type(self.AHPostRetailOrForever) == "function"
        and select(2, pcall(self.AHPostRetailOrForever, self))
    if current ~= true or type(self.AHPostCreatedIsOwn) ~= "function" then return true end
    local ok, own = pcall(self.AHPostCreatedIsOwn, self, auctionID)
    return not ok or own ~= false
end

-- Asked on the next frame, so that the game's own query for the same event goes first.
function BBB:OnOwnedAuctionChanged(event, auctionID)
    if not asker.houseOpen then return end
    local id = auctionIdOf(auctionID)
    if REMOVAL_EVENTS[event] then
        asker.removalSeen = true
        if id then
            forgetId(asker.created, asker.createdOrder, id)
            local cancelMarked = asker.cancelled[id] == true
            rememberId(asker.cancelled, asker.cancelledOrder, id)
            -- An expiry of the same id must not replace the player's own cancel mark.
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
    if id then asker.confirms, asker.tails = 0, 0 end
    -- A change is read once the posting run rests, but a listing the player makes in the game's
    -- Sell tab is read now.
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
        -- A run may have started since the change.
        if not foreign and heldForRest(self) then return end
        ask(self, reason, false)
    end
    if not BBB.ClientAfter(0, go) then go() end
end

-- Lets the desktop show a name for each owned listing.
local function recordEntryNames(self, entries)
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

-- A missing or raising probe counts as ready: "not ready" for ever would silence the capture.
local function ownedResultsReady()
    local probe = auctionHouseMember("HasFullOwnedAuctionResults")
    if type(probe) ~= "function" then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

local function readModern(self)
    -- `StoredBound`, because AppData.lua loads after this file and can leave a value that is no
    -- number.
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    -- No answer stores nothing: an empty list in its place would erase a live ledger.
    local list, total, complete = BBB.ReadModernOwnedList(cap)
    if list == nil then return end
    -- Asked again here, because a trailing or forced read runs after the gate's answer.
    local ready = ownedResultsReady()
    -- A list cut only by the walk's bound still carries the client's own count.
    local walkMax = math.floor(cap) * 4
    local boundCut = (not complete) and total ~= nil and total > walkMax and #list == walkMax
    local agreed = ready and (complete or boundCut) and not contradicted(self, list)
    local whole = agreed and complete
    local entries = {}
    -- Rows without an item, or unsold rows without a quantity.
    local undecodable = 0
    for _, a in ipairs(list) do
        if #entries >= cap then break end
        -- A caged battle pet is stored as the Pet Cage item (82800).
        local itemId = type(a.itemKey) == "table" and tonumber(a.itemKey.itemID) or nil
        -- A sold row can linger with no quantity, which the upload schema refuses.
        local qty = tonumber(a.quantity)
        if itemId and itemId > 0 and qty and qty > 0 then
            entries[#entries + 1] = {
                itemId,
                qty,
                BBB.OwnedAuctionStackTotal(a, qty),
                -- The high bid for the whole stack, 0 when nobody has bid.
                ownedCopper(a.bidAmount),
                clampBand(BBB.OwnedAuctionTimeLeftBand(a)),
                clampStatus(a.status),
            }
        elseif not (itemId and itemId > 0) or clampStatus(a.status) ~= 1 then
            undecodable = undecodable + 1
        end
    end
    -- Rows that all failed to decode never mean "no auctions": the read is declared a slice, which
    -- the store refuses over a held ledger.
    local unreadable = #entries == 0 and undecodable > 0
    if unreadable and not self._ownedDecodeWarned then
        self._ownedDecodeWarned = true
        self:Print(BBB.FormatLabel("CMD_OWNED_DECODE_FAILED",
            "Your %d auctions could not be read, so nothing was stored.", #list))
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("modern", entries, {
        -- Readers trust an exact total over `truncated`, so it is given only when the set is
        -- complete and agrees with the visit's events.
        listingsTotal = agreed and total or nil,
        truncated = (not whole) or (#entries >= cap) or unreadable,
        unattributable = unreadable and undecodable or nil,
    })
end

checkUnstoredAnswer = function(self)
    if not ownedResultsReady() then return end
    local list, _, complete = BBB.ReadModernOwnedList(BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500))
    if list == nil or not complete then return end
    -- A read that is not stored still settles what a store would have settled.
    if not contradicted(self, list) then
        asker.lastStoredRows = #list
        asker.removalSeen, asker.emptyHeld = false, false
    end
end

local function armLegacyReread(self, read)
    if legacyRereadArmed then return end
    local generation = coalesceGeneration
    legacyRereadArmed = true
    local armed = BBB.ClientAfter(BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2), function()
        if generation ~= coalesceGeneration then return end
        legacyRereadArmed = false
        if auctionHouseVisible() == false then return end
        protectedRead(self, read)
    end)
    if not armed then legacyRereadArmed = false end
end

local function readLegacy(self)
    -- A refused or unreadable count refuses the read: taken as zero it would look like an empty
    -- ledger and erase a live one.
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
    local total = ownedCount(rawTotal) or num
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    -- Bounds the walk itself: dropped rows never bring `#entries` to the cap, so a bogus count
    -- would run on. Four times the cap leaves room for them.
    local walk = math.min(num, cap * 4)
    local entries = {}
    local incomplete = false
    -- Counted apart from `incomplete`, which refuses the capture: one row type that never decodes
    -- would block it for good.
    local unattributable = nil
    for i = 1, walk do
        if #entries >= cap then break end
        -- name, texture, count, quality, canUse, level, levelColHeader, minBid, minIncrement,
        -- buyoutPrice, bidAmount, highBidder, bidderFullName, owner, ownerFullName, saleStatus,
        -- itemId, hasAllInfo. The leading `_` is the call's ok flag.
        local _, _, _, count, _, _, _, _, _, _, buyout, bid,
              _, _, _, _, saleStatus, apiItemId, hasAllInfo =
            BBB.ClientCallAll(_G.GetAuctionItemInfo, "owner", i)
        -- The returned id comes before the link, because a caged pet's battlepet link holds no item
        -- id.
        local itemId = tonumber(apiItemId)
        if not (itemId and itemId > 0) then
            local link = BBB.ClientCall(_G.GetAuctionItemLink, "owner", i)
            itemId = (type(link) == "string") and tonumber(link:match("item:(%d+)")) or nil
        end
        local status = clampStatus(saleStatus)
        -- For a sold row `GetAuctionItemTimeLeft` is the seconds until the mail, not a band.
        local band = nil
        if status == 0 then
            band = BBB.ClientCall(_G.GetAuctionItemTimeLeft, "owner", i)
        end
        count = tonumber(count)
        if hasAllInfo == false then
            -- The client has not resolved this row; skipping it would pass a partial list as
            -- complete.
            incomplete = true
        elseif itemId and itemId > 0 and count and count > 0 then
            entries[#entries + 1] = {
                itemId,
                count,
                ownedCopper(buyout),
                -- The high bid for the stack. An asking bid in its place would hide that nobody has
                -- bid.
                ownedCopper(bid),
                clampBand(band), -- an active row's band is already 1..4
                status,
            }
        elseif not (itemId and itemId > 0) then
            unattributable = (unattributable or 0) + 1
        end
    end
    -- Keep the last complete capture and read again later: the client sends no second event when
    -- the rows resolve. Past the skip limit, store what did resolve as a slice.
    if incomplete then
        incompleteSkips = incompleteSkips + 1
        if incompleteSkips <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then
            armLegacyReread(self, readLegacy)
            return
        end
    end
    -- Rows counted but none readable never mean "no auctions": declared a slice, which the store
    -- refuses when empty.
    local unreadable = num > 0 and #entries == 0
    if unreadable and not self._ownedDecodeWarned then
        self._ownedDecodeWarned = true
        self:Print(BBB.FormatLabel("CMD_OWNED_DECODE_FAILED",
            "Your %d auctions could not be read, so nothing was stored.", num))
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("legacy", entries, {
        listingsTotal = total,
        -- The client may hold more rows than the walk visits.
        truncated = (total > num) or (num > walk) or (#entries >= cap) or incomplete
            or unreadable,
        unattributable = unattributable,
    })
end

function BBB:OnOwnedAuctionsModernUpdate()
    -- Before the gate: a not-ready answer is still an answer.
    noteAnswered()
    -- Checked before the coalescer, so a refused read does not spend the window. Storing while the
    -- set assembles would put a partial ledger over a whole one.
    if not ownedResultsReady() then
        -- No client can request more pages of the owned list; the next `OWNED_AUCTIONS_UPDATED`
        -- comes by itself.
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

-- Whether the list just read is of another house than the player's own: a goblin house, or one the
-- addon cannot name. On WoW Forever such a one is his once it lists an auction he had at his own.
local function readElsewhere(self)
    local function yes(name)
        if type(self[name]) ~= "function" then return false end
        local ok, answer = pcall(self[name], self)
        return ok and answer == true
    end
    return yes("OwnListElsewhere") and not (BBB.FIRST_OPEN == true and yes("OwnListAtHome"))
end

-- Whether an auction on the stored list of the player's own house can still be up.
local function ownListStands(self, block)
    if type(block) ~= "table" or block.away or type(block.entries) ~= "table" then return false end
    local over = BBB.OwnedAuctionEnded
    for _, row in ipairs(block.entries) do
        if type(row) == "table" and clampStatus(row[6]) ~= 1 and not (type(over) == "function"
            and over(row[5], block.at, self:ServerNow())) then
            return true
        end
    end
    return false
end

-- A row is {itemId, quantity, buyoutCopper, bidCopper, timeLeftBand 1..4, status 0|1}. The desktop app
-- drops a row of any other width, without a word.
function BBB:StoreOwnedAuctions(api, entries, stats)
    -- Zero rows from a shut frame is no answer and would erase a live ledger. Zero rows with the
    -- frame open is the player's last auction gone.
    if #entries == 0 and auctionHouseVisible() == false then return end
    -- An empty slice is no answer either. Over a stored block that is itself empty it loses nothing
    -- and withdraws that block's claim to be whole.
    if #entries == 0 and stats and stats.truncated then
        local held = storedLedgerBlock(self)
        if held == nil or #held.entries > 0 then return end
    end
    local entry = self:EnsureCharacterEntry()
    if not entry then return end
    local truncated = stats and stats.truncated or false
    local away = readElsewhere(self) or nil
    -- Each house sends its own auctions alone, and the record is one list, so a stop at another house
    -- leaves the list of the player's own while anything on it can be up.
    if not (away and ownListStands(self, entry.auctions)) then
        entry.auctions = {
            api = api,
            entries = entries,
            -- When this block was read; other collectors move the record's `capturedAt`.
            at = self:ServerNow(),
            -- `truncated` is also true at exactly OWNED_AUCTIONS_MAX rows, where the list may or may
            -- not go on.
            listingsTotal = stats and stats.listingsTotal or nil,
            truncated = truncated,
            -- Rows the client answered for that name no item.
            unattributable = stats and stats.unattributable or nil,
            -- Read at another house than the player's own. No other program reads it.
            away = away,
        }
        -- A raise here must not cost the stored ledger.
        if type(self.OnLocationsOwnedAuctions) == "function" then
            pcall(self.OnLocationsOwnedAuctions, self)
        end
    end
    -- Nothing else tells an open Dashboard, which counts the auctions at another house too.
    if type(self.NotifyDashboardItems) == "function" then
        pcall(self.NotifyDashboardItems, self)
    end
    if not truncated then
        pendingSkips = 0
        incompleteSkips = 0
    end
    asker.lastStoredRows = #entries
    asker.removalSeen = false
    asker.emptyHeld = false
end
