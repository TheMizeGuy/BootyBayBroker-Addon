-- Bought.lua — Retail and WoW Forever: what this character bought at the auction house and
-- has not received yet, by item, and the shopping-list lines the Leveling route's Shop missing
-- wrote for it. Reads only: the client's own answers to a purchase, the carried bags and the
-- inbox Mail.lua read at an open mailbox. It takes no mail, moves no money and reads no price.
--
-- A purchase counts as coming from the client's confirmation until the bags grow by it at an
-- open mailbox, a whole inbox read there holds none of the item, or thirty days pass by the
-- server's clock (the mail's own keep), whichever is first. Auction purchases arrive only by
-- mail, so the bags are marked when a mailbox opens and read at every settle until it closes,
-- and units used as soon as they arrive still stop counting; growth anywhere else (a vein, a
-- craft, the bank, a merchant) is none of it. One entry an item, its units summed and the time
-- of its oldest purchase kept; past the cap the item whose oldest purchase is oldest goes.
-- Kept in memory and, for a reload, in `BootyBayBrokerCharDB.bought`, each part one string
-- under a count cap that holds every list two primary professions, Cooking and First Aid can
-- have bought and written at once.

local _, BBB = ...

local BOUGHT_COMING_MAX = 160
local BOUGHT_LINES_MAX = 160
local BOUGHT_COMING_SECONDS = 30 * 86400
local STORE_VERSION = 1
local INT_MAX = 2147483647
local QTY_MAX = 99999

local B = { watchers = {}, base = {}, confirmed = {}, visit = {} }
-- Purchases the client was asked to confirm and has not answered both ways yet, kept for
-- the answers still to come.
local BOUGHT_CONFIRMED_MAX = 8

local function callable(value) return type(value) == "function" end

local function whole(value, low, high)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0 then return nil end
    if (low and value < low) or (high and value > high) then return nil end
    return value
end

local function now()
    local ok, at = false, nil
    if callable(BBB.ServerNow) then ok, at = pcall(BBB.ServerNow, BBB) end
    at = ok and tonumber(at) or nil
    if at == nil or at ~= at or at <= 0 or at > INT_MAX then return nil end
    return math.floor(at)
end

-- The carried bags by item, the reagent bag with them, as the craft press counts them; nil
-- where they cannot be read.
local function carried()
    if not callable(BBB.CraftCarried) then return nil end
    local ok, out = pcall(BBB.CraftCarried, BBB)
    if not ok or type(out) ~= "table" or out.readable ~= true or type(out.byId) ~= "table" then
        return nil
    end
    return out.byId
end

-- ── The store ───────────────────────────────────────────────────────────────

-- This character's store, or nil: absent (made only where `create`), or one this build did not
-- write, which is never written over.
local function store(create)
    if not callable(BBB.CharacterDb) then return nil end
    local ok, db = pcall(BBB.CharacterDb, create)
    if not ok or type(db) ~= "table" then return nil end
    local held = rawget(db, "bought")
    if held ~= nil then
        if type(held) ~= "table" or rawget(held, "v") ~= STORE_VERSION then return nil end
        return held
    end
    if not create then return nil end
    held = { v = STORE_VERSION }
    db.bought = held
    return held
end

-- The items still coming, by their oldest purchase, oldest first: `{ item, qty, at }`, read
-- once a session.
function B.entries()
    if B.list ~= nil then return B.list end
    local list, byItem = {}, {}
    local held = store(false)
    local text = held and rawget(held, "coming")
    if type(text) == "string" then
        for item, qty, at in text:gmatch("(%d+):(%d+):(%d+)") do
            item, qty, at = whole(tonumber(item), 1, INT_MAX), whole(tonumber(qty), 1, QTY_MAX),
                whole(tonumber(at), 1, INT_MAX)
            local entry = item and byItem[item]
            if entry ~= nil and qty and at then
                entry.qty = math.min(QTY_MAX, entry.qty + qty)
                if at < entry.at then entry.at = at end
            elseif item and qty and at and #list < BOUGHT_COMING_MAX then
                list[#list + 1] = { item = item, qty = qty, at = at }
                byItem[item] = list[#list]
            end
        end
    end
    table.sort(list, function(a, b) return a.at < b.at end)
    B.list = list
    return list
end

-- The line marks: `order` the line ids oldest first, `byId` each one's item and revision.
function B.marks()
    if B.lines ~= nil then return B.lines end
    local marks = { order = {}, byId = {} }
    local held = store(false)
    local text = held and rawget(held, "lines")
    if type(text) == "string" then
        for id, item, rev in text:gmatch("(%d+):(%d+):(%d+)") do
            id, item, rev = whole(tonumber(id), 1, INT_MAX), whole(tonumber(item), 1, INT_MAX),
                whole(tonumber(rev), 0, INT_MAX)
            if id and item and rev and marks.byId[id] == nil and #marks.order < BOUGHT_LINES_MAX then
                marks.order[#marks.order + 1] = id
                marks.byId[id] = { item = item, rev = rev }
            end
        end
    end
    B.lines = marks
    return marks
end

function B.save()
    -- Newest first: a reader that stops at a smaller cap, an older build's, keeps the newest.
    local parts, list = {}, B.entries()
    for i = #list, 1, -1 do
        local entry = list[i]
        parts[#parts + 1] = ("%d:%d:%d"):format(entry.item, entry.qty, entry.at)
    end
    local marks = B.marks()
    local lines = {}
    for i, id in ipairs(marks.order) do
        local mark = marks.byId[id]
        lines[i] = ("%d:%d:%d"):format(id, mark.item, mark.rev)
    end
    local coming = #parts > 0 and table.concat(parts, ";") or nil
    local written = #lines > 0 and table.concat(lines, ";") or nil
    local held = store(coming ~= nil or written ~= nil)
    if held == nil then return end
    held.coming, held.lines = coming, written
end

function B.notify()
    for i = 1, #B.watchers do pcall(B.watchers[i]) end
end

-- ── What is coming ──────────────────────────────────────────────────────────

-- Drop what has waited past the age limit. Answers whether anything went.
function B.expire()
    local list, at = B.entries(), now()
    if at == nil then return false end
    local gone = false
    for i = #list, 1, -1 do
        if at - list[i].at >= BOUGHT_COMING_SECONDS then
            table.remove(list, i)
            gone = true
        end
    end
    return gone
end

function B.settle(changed)
    if changed then
        B.save()
        B.notify()
    end
end

function B.countOf(item)
    local n = 0
    for _, entry in ipairs(B.entries()) do
        if entry.item == item then n = n + entry.qty end
    end
    return n
end

-- One purchase the client confirmed, added to its item's entry. An item new to the list at
-- an open mailbox takes its bag mark now: the purchase goes to the mail, so the bags have not
-- grown by it.
function B.note(item, qty)
    local list = B.entries()
    B.expire()
    local at = now()
    if at == nil then return end
    local entry = nil
    for _, held in ipairs(list) do
        if held.item == item then entry = held end
    end
    if entry ~= nil then
        entry.qty = math.min(QTY_MAX, entry.qty + qty)
    else
        if B.mailOpen then
            local bags = carried()
            B.base[item] = bags and (bags[item] or 0) or nil
        end
        list[#list + 1] = { item = item, qty = qty > QTY_MAX and QTY_MAX or qty, at = at }
        while #list > BOUGHT_COMING_MAX do table.remove(list, 1) end
    end
    if B.mailOpen then B.visit[item] = (B.visit[item] or 0) + qty end
    B.settle(true)
end

-- Units of `item` taken off what is coming, oldest purchase first.
function B.consume(item, units)
    local list = B.entries()
    local i = 1
    while units > 0 and i <= #list do
        local entry = list[i]
        if entry.item == item then
            local used = entry.qty < units and entry.qty or units
            entry.qty, units = entry.qty - used, units - used
            if entry.qty <= 0 then
                table.remove(list, i)
            else
                i = i + 1
            end
        else
            i = i + 1
        end
    end
end

-- A mailbox opened: each item coming is marked against the bags as they stand.
function B.opened()
    B.mailOpen, B.base, B.visit = true, {}, {}
    local bags = carried()
    if bags == nil then return end
    for _, entry in ipairs(B.entries()) do B.base[entry.item] = bags[entry.item] or 0 end
end

-- The mailbox closed: what reached the bags before it counts, nothing after. A world entry
-- closes it too.
function B.closed()
    if B.mailOpen then B.sweep() end
    B.mailOpen, B.base, B.visit = false, {}, {}
end

-- At a settle of the bags while a mailbox is open: growth of an item past its mark is that
-- much received, and a fall lowers the mark, so units used later never count as received
-- twice. Away from a mailbox nothing is read.
function B.sweep()
    if not B.mailOpen then return end
    local changed = B.expire()
    local list = B.entries()
    if #list > 0 then
        local bags = carried()
        if bags ~= nil then
            local items = {}
            for _, entry in ipairs(list) do items[entry.item] = true end
            for item in pairs(items) do
                local count = bags[item] or 0
                local mark = B.base[item]
                if mark ~= nil and count > mark then
                    B.consume(item, count - mark)
                    changed = true
                end
                B.base[item] = count
            end
        end
    end
    B.settle(changed)
end

-- ── The client's purchase answers ───────────────────────────────────────────

-- A commodity purchase names its item and quantity in COMMODITY_PURCHASED where the client
-- raises it; elsewhere COMMODITY_PURCHASE_SUCCEEDED, which names nothing, stands for the
-- oldest purchase the hook saw confirmed and the client has not answered yet, else the one
-- it saw started. A start alone is a selection: the next start replaces it and only a
-- confirm keeps it. Each purchase is booked once, whichever of the two arrives first.
function B.heardCommodity(item, qty)
    item, qty = whole(item, 1, INT_MAX), whole(qty, 1)
    if item == nil or qty == nil then return end
    for i, entry in ipairs(B.confirmed) do
        if not entry.named and entry.item == item and entry.qty == qty then
            entry.named = true
            if entry.succeeded then table.remove(B.confirmed, i) end
            if not entry.noted then
                entry.noted = true
                B.note(item, qty)
            end
            return
        end
    end
    local pending = B.pending
    if pending ~= nil and pending.item == item and pending.qty == qty then B.pending = nil end
    B.note(item, qty)
end

function B.heardSuccess()
    local entry = nil
    for i, held in ipairs(B.confirmed) do
        if not held.succeeded then
            entry = held
            if held.named then table.remove(B.confirmed, i) end
            break
        end
    end
    if entry == nil then
        -- No confirm was seen: the start the client answered, kept for its named event.
        entry = B.pending
        if entry == nil then return end
        B.pending = nil
        B.keep(entry)
    end
    entry.succeeded = true
    if entry.noted then return end
    entry.noted = true
    B.note(entry.item, entry.qty)
end

-- A purchase the client is to answer, oldest first, the oldest let go past the cap.
function B.keep(entry)
    B.confirmed[#B.confirmed + 1] = entry
    while #B.confirmed > BOUGHT_CONFIRMED_MAX do table.remove(B.confirmed, 1) end
end

-- An item auction's purchase names the item alone: one unit where the item cannot stack.
function B.heardItem(item)
    item = whole(item, 1, INT_MAX)
    if item == nil then return end
    local ns = rawget(_G, "C_Item")
    local fn = type(ns) == "table" and ns.GetItemMaxStackSizeByID or nil
    if not callable(fn) then return end
    local ok, most = pcall(fn, item)
    if ok and whole(most) == 1 then B.note(item, 1) end
end

-- A cancel or the house closing ends a started purchase the client has not been asked to
-- confirm; one confirmed is kept, so the answer still to come names the same purchase and
-- books nothing twice.
function B.dropPending()
    B.pending = nil
end

-- The client refused the purchase it was last asked to confirm.
function B.failed()
    for i = #B.confirmed, 1, -1 do
        local entry = B.confirmed[i]
        if not entry.succeeded and not entry.named then
            table.remove(B.confirmed, i)
            return
        end
    end
    B.pending = nil
end

-- Once per namespace table, and only on a member the client publishes. The start is a
-- click before the confirm, whose answer can come inside the confirm's own call.
function B.hook()
    local ns = rawget(_G, "C_AuctionHouse")
    local hook = rawget(_G, "hooksecurefunc")
    if type(ns) ~= "table" or B.hooked == ns or not callable(hook) then return end
    if not callable(rawget(ns, "StartCommoditiesPurchase")) then return end
    B.hooked = ns
    pcall(hook, ns, "StartCommoditiesPurchase", function(item, qty)
        item, qty = whole(item, 1, INT_MAX), whole(qty, 1)
        B.pending = (item and qty) and { item = item, qty = qty } or nil
    end)
    if callable(rawget(ns, "ConfirmCommoditiesPurchase")) then
        pcall(hook, ns, "ConfirmCommoditiesPurchase", function(item, qty)
            local pending = B.pending
            if pending ~= nil and whole(item, 1, INT_MAX) == pending.item
                and whole(qty, 1) == pending.qty then
                B.pending = nil
                B.keep(pending)
            end
        end)
    end
    if callable(rawget(ns, "CancelCommoditiesPurchase")) then
        pcall(hook, ns, "CancelCommoditiesPurchase", B.dropPending)
    end
end

-- ── Public ──────────────────────────────────────────────────────────────────

--- Units of `itemId` this character bought at the auction house and has not received yet.
function BBB:BoughtComing(itemId)
    local item = whole(itemId, 1, INT_MAX)
    if item == nil then return 0 end
    B.settle(B.expire())
    return B.countOf(item)
end

--- Every item with units coming, as `{ [itemId] = count }`.
function BBB:BoughtComingItems()
    B.settle(B.expire())
    local out = {}
    for _, entry in ipairs(B.entries()) do out[entry.item] = (out[entry.item] or 0) + entry.qty end
    return out
end

--- `fn()` after what is coming changes.
function BBB:BoughtWatch(fn)
    if not callable(fn) then return false end
    for i = 1, #B.watchers do
        if rawequal(B.watchers[i], fn) then return true end
    end
    B.watchers[#B.watchers + 1] = fn
    return true
end

--- The inbox Mail.lua read at an open mailbox: its letters with their items and the count
--- the character has. Only a read of every letter, each with its items read, says an item is
--- no longer there; what it holds none of stops counting as coming.
function BBB:BoughtObserveInbox(letters, total)
    if type(letters) ~= "table" then return end
    total = whole(total, 0)
    if total == nil or total > #letters then return end
    local held = {}
    for _, letter in ipairs(letters) do
        if type(letter) ~= "table" or type(letter.items) ~= "table" or letter.partial then return end
        for id, n in pairs(letter.items) do
            id, n = whole(id, 1), whole(n, 1)
            if id and n then held[id] = (held[id] or 0) + n end
        end
    end
    -- What it holds bounds what is coming, past what was bought while this mailbox stood open.
    local list = B.entries()
    local changed = false
    for i = #list, 1, -1 do
        local entry = list[i]
        local most = (held[entry.item] or 0) + (B.mailOpen and B.visit[entry.item] or 0)
        if entry.qty > most then
            entry.qty = most
            changed = true
            if most <= 0 then table.remove(list, i) end
        end
    end
    B.settle(changed)
end

--- The shopping lines the Leveling route's Shop missing wrote for this character and the
--- revision each had after its last write: `{ [lineId] = { item, rev } }`.
function BBB:BoughtLineMarks()
    local out = {}
    local marks = B.marks()
    for _, id in ipairs(marks.order) do
        local mark = marks.byId[id]
        out[id] = { item = mark.item, rev = mark.rev }
    end
    return out
end

--- Mark a line as written by Shop missing at `rev`, or (`rev` nil) unmark it. The oldest mark
--- goes past the cap, and its line then reads as the player's own. Answers whether stored.
function BBB:BoughtSetLineMark(lineId, itemId, rev)
    local id = whole(lineId, 1, INT_MAX)
    if id == nil then return false end
    local marks = B.marks()
    if marks.byId[id] ~= nil then
        marks.byId[id] = nil
        for i, held in ipairs(marks.order) do
            if held == id then
                table.remove(marks.order, i)
                break
            end
        end
    end
    if rev ~= nil then
        local item, revision = whole(itemId, 1, INT_MAX), whole(rev, 0, INT_MAX)
        if item == nil or revision == nil then
            B.save()
            return false
        end
        marks.order[#marks.order + 1] = id
        marks.byId[id] = { item = item, rev = revision }
        while #marks.order > BOUGHT_LINES_MAX do
            marks.byId[table.remove(marks.order, 1)] = nil
        end
    end
    B.save()
    return true
end

-- ── Events ──────────────────────────────────────────────────────────────────

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event, a, b)
            if event == "COMMODITY_PURCHASED" then
                B.heardCommodity(a, b)
            elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
                B.heardSuccess()
            elseif event == "COMMODITY_PURCHASE_FAILED" then
                B.failed()
            elseif event == "AUCTION_HOUSE_CLOSED" then
                B.dropPending()
            elseif event == "ITEM_PURCHASED" then
                B.heardItem(a)
            elseif event == "BAG_UPDATE_DELAYED" then
                B.sweep()
            elseif event == "MAIL_SHOW" then
                B.opened()
            elseif event == "MAIL_CLOSED" or event == "PLAYER_ENTERING_WORLD" then
                B.closed()
            elseif event == "AUCTION_HOUSE_SHOW" then
                B.hook()
            end
        end)
        for _, event in ipairs({ "COMMODITY_PURCHASED", "COMMODITY_PURCHASE_SUCCEEDED",
            "COMMODITY_PURCHASE_FAILED", "ITEM_PURCHASED", "BAG_UPDATE_DELAYED", "MAIL_SHOW",
            "MAIL_CLOSED", "PLAYER_ENTERING_WORLD", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" }) do
            pcall(frame.RegisterEvent, frame, event)
        end
    end
    B.hook()
end
