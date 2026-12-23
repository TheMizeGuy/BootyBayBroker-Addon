-- Bought.lua — Retail and WoW Forever: what this character bought at the auction house and
-- has not received yet, by item, and the shopping-list lines a Shop missing press (the Leveling
-- route's, the craft queue's) wrote for it, with the one way such a press brings its list to what
-- is needed. Of the client it reads its own answers to a purchase, the carried bags and the
-- inbox Mail.lua read at an open mailbox. It takes no mail, moves no money and reads no price.
--
-- A purchase counts as coming from the client's confirmation, or where that was lost from the
-- invoice AHBuy.lua finds of it, until the bags grow by it at an open mailbox, a whole inbox read
-- there holds none of the item, or thirty days pass by the server's clock (the mail's own keep),
-- whichever is first. Auction purchases arrive only by mail, so the bags are marked when a
-- mailbox opens and read at every settle until it closes, and units used as soon as they arrive
-- still stop counting; growth anywhere else (a vein, a craft, the bank, a merchant) is none of
-- it. One entry an item, its units summed and the time of its oldest purchase kept; past the
-- cap the item whose oldest purchase is oldest goes.
-- Kept in memory and, for a reload, in `BootyBayBrokerCharDB.bought`, each part one string
-- under a count cap that holds every list two primary professions, Cooking and First Aid can
-- have bought and written at once.

local _, BBB = ...

local BOUGHT_COMING_MAX = 160
local BOUGHT_LINES_MAX = 160
local BOUGHT_LEFT_MAX = 80
local BOUGHT_COMING_SECONDS = 30 * 86400
local STORE_VERSION = 1
local INT_MAX = 2147483647
local QTY_MAX = 99999

local B = { watchers = {}, base = {}, confirmed = {}, visit = {} }
-- Purchases the client was asked to confirm and has not answered both ways yet, kept for
-- the answers still to come. One it has not answered in the seconds AHBuy.lua waits is let go at
-- the next confirm: an answer after that is the next purchase's.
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

-- The line marks: `order` the line ids oldest first, `byId` each one's item and revision, and for a
-- line BoughtListWrite wrote its quantity after that (`wrote`) and the player's own share of it
-- (`had`), stored as "id:item:rev/wrote/had", which an older build reads as "id:item:rev".
function B.marks()
    if B.lines ~= nil then return B.lines end
    local marks = { order = {}, byId = {} }
    local held = store(false)
    local text = held and rawget(held, "lines")
    if type(text) == "string" then
        for id, item, rev, more in text:gmatch("(%d+):(%d+):(%d+)([%d/]*)") do
            id, item, rev = whole(tonumber(id), 1, INT_MAX), whole(tonumber(item), 1, INT_MAX),
                whole(tonumber(rev), 0, INT_MAX)
            if id and item and rev and marks.byId[id] == nil and #marks.order < BOUGHT_LINES_MAX then
                local wrote, had = more:match("^/(%d+)/(%d+)$")
                marks.order[#marks.order + 1] = id
                marks.byId[id] = { item = item, rev = rev, wrote = whole(tonumber(wrote), 1, QTY_MAX),
                    had = whole(tonumber(had), 0, QTY_MAX) }
            end
        end
    end
    B.lines = marks
    return marks
end

-- What a leveling route's press left to the crafting menu's list, which held it: `{ line, item, units }`,
-- `line` the route's profession.
function B.leftAll()
    if B.left ~= nil then return B.left end
    local left = {}
    local held = store(false)
    local text = held and rawget(held, "left")
    if type(text) == "string" then
        for line, item, units in text:gmatch("(%d+):(%d+):(%d+)") do
            line, item, units = whole(tonumber(line), 1, INT_MAX), whole(tonumber(item), 1, INT_MAX),
                whole(tonumber(units), 1, QTY_MAX)
            if line and item and units and #left < BOUGHT_LEFT_MAX then
                left[#left + 1] = { line = line, item = item, units = units }
            end
        end
    end
    B.left = left
    return left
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
        if mark.wrote ~= nil then lines[i] = ("%s/%d/%d"):format(lines[i], mark.wrote, mark.had or 0) end
    end
    local leaves = {}
    for i, entry in ipairs(B.leftAll()) do
        leaves[i] = ("%d:%d:%d"):format(entry.line, entry.item, entry.units)
    end
    local coming = #parts > 0 and table.concat(parts, ";") or nil
    local written = #lines > 0 and table.concat(lines, ";") or nil
    local left = #leaves > 0 and table.concat(leaves, ";") or nil
    local held = store(coming ~= nil or written ~= nil or left ~= nil)
    if held == nil then return end
    held.coming, held.lines, held.left = coming, written, left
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
-- grown by it. `here`: the open mailbox holds it already.
function B.note(item, qty, here)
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
    if B.mailOpen and not here then B.visit[item] = (B.visit[item] or 0) + qty end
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
    entry.at = now()
    for i = #B.confirmed, 1, -1 do
        local held = B.confirmed[i]
        if not held.succeeded and not held.named and held.at ~= nil and entry.at ~= nil
            and entry.at - held.at >= (tonumber(BBB.AH_BUY_OBSERVE_SECONDS) or 10) then
            table.remove(B.confirmed, i)
        end
    end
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

--- `qty` of `item` were bought with no answer from the game, as the invoice in the open mailbox proves:
--- they count as coming while it holds them.
function BBB:BoughtProved(item, qty)
    item, qty = whole(item, 1, INT_MAX), whole(qty, 1, QTY_MAX)
    if item ~= nil and qty ~= nil then B.note(item, qty, true) end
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

--- The shopping lines a press of ours wrote for this character and the revision each had after its
--- last write: `{ [lineId] = { item, rev, wrote, had } }`, the last two (B.marks') for a line
--- BoughtListWrite wrote.
function BBB:BoughtLineMarks()
    local out = {}
    local marks = B.marks()
    for _, id in ipairs(marks.order) do
        local mark = marks.byId[id]
        out[id] = { item = mark.item, rev = mark.rev, wrote = mark.wrote, had = mark.had }
    end
    return out
end

--- Mark a line as written by a press at `rev`, or (`rev` nil) unmark it; `wrote` and `had` as
--- BoughtLineMarks answers them. The oldest mark goes past the cap, and its line then reads as the
--- player's own. Answers whether stored.
function BBB:BoughtSetLineMark(lineId, itemId, rev, wrote, had)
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
        marks.byId[id] = { item = item, rev = revision, wrote = whole(wrote, 1, QTY_MAX),
            had = whole(had, 0, QTY_MAX) }
        while #marks.order > BOUGHT_LINES_MAX do
            marks.byId[table.remove(marks.order, 1)] = nil
        end
    end
    B.save()
    return true
end

-- ── Bringing a list to what is needed ───────────────────────────────────────
-- A list is the player's own, and these are the only writes a Shop missing press makes to one:
-- an item short of its need is added, or its line raised, with no max price; what such a press put
-- there comes off again as the need goes down, to the player's own quantity where the line was theirs
-- and never under it. A line whose quantity the player changed since is theirs as it stands; a max
-- price they type changes nothing.

-- What a press of ours put on the list line `entry` by its `mark`, and the player's own share of it;
-- nil where none did or the player changed the quantity since. A mark that names no quantity (an
-- older build's, or another press's) stands while the line's revision does.
function B.ours(mark, entry)
    if mark == nil or entry.suffix ~= nil or mark.item ~= entry.itemId then return nil end
    if mark.wrote == nil then
        if mark.rev ~= entry.rev then return nil end
        return entry.qty, 0
    end
    if mark.wrote ~= entry.qty then return nil end
    return entry.qty - (mark.had or 0), mark.had or 0
end

local function lists(self)
    if not callable(self.ShoppingLocalLists) then return {} end
    local ok, all = pcall(self.ShoppingLocalLists, self)
    return ok and type(all) == "table" and all or {}
end

-- The player's list of that name, told apart as ShoppingLists.lua tells them; nil where there is none.
local function listNamed(self, listName)
    if type(listName) ~= "string" then return nil end
    for _, list in ipairs(lists(self)) do
        if type(list) == "table" and type(list.name) == "string" and list.name:lower() == listName:lower() then
            return list
        end
    end
    return nil
end

--- What bringing the list named `listName` to `want` (item -> count, in `rows` order where
--- given, `{ { itemId, qty } }`) would do: `adds`, each item short of its count by what the list's
--- lines still want; `lowers`, each line a press wrote (`B.ours`) that wants more than its item's
--- count leaves it, at the quantity it would keep (nil: removed) and the player's own share of it,
--- never one with a purchase not yet confirmed. `lines` is the list's lines as read, `marks` the
--- marks, `listId` the list's, nil where there is none yet.
function BBB:BoughtListPlan(listName, want, rows)
    local plan = { adds = {}, lowers = {}, lines = {}, marks = self:BoughtLineMarks() }
    local list = listNamed(self, listName)
    if list ~= nil then
        plan.listId = list.id
        plan.lines = type(list.lines) == "table" and list.lines or {}
    end
    local onList = {}
    for _, entry in ipairs(plan.lines) do
        local id = whole(entry.itemId, 1)
        local left = tonumber(entry.remaining) or tonumber(entry.qty) or 0
        if id ~= nil then onList[id] = (onList[id] or 0) + left end
    end
    for _, row in ipairs(rows or {}) do
        local qty = row.qty - (onList[row.itemId] or 0)
        if qty > 0 then plan.adds[#plan.adds + 1] = { itemId = row.itemId, qty = qty } end
    end
    local waiting = {}
    if callable(self.AHBuyPending) then
        local ok, held = pcall(self.AHBuyPending, self)
        for _, row in ipairs(ok and type(held) == "table" and held or {}) do
            if type(row) == "table" and row.taskUid ~= nil then waiting[row.taskUid] = true end
        end
    end
    for _, entry in ipairs(plan.lines) do
        local ours, had = B.ours(plan.marks[entry.id], entry)
        local left, bought = tonumber(entry.remaining) or 0, tonumber(entry.bought) or 0
        if ours ~= nil and not waiting[entry.key] then
            local others = (onList[entry.itemId] or 0) - left
            local keep = math.max(0, (want[entry.itemId] or 0) - others)
            local qty = math.max(bought + keep, had)
            if keep < left and qty < entry.qty then
                plan.lowers[#plan.lowers + 1] = { key = entry.key, id = entry.id,
                    item = entry.itemId, qty = qty > 0 and qty or nil, had = had }
                onList[entry.itemId] = others + math.max(0, qty - bought)
            end
        end
    end
    return plan
end

--- Bring the player's list named `listName` to `want` and `rows` (BoughtListPlan's), making it
--- where there is none and something is short; `addOnly` lowers and removes nothing. Each line it
--- wrote is marked at its new revision. Answers the list id (nil where there is none and nothing
--- to add), the count added, lowered and removed; or `nil, code, sentence` of the list's refusal,
--- where nothing was changed.
function BBB:BoughtListWrite(listName, want, rows, addOnly)
    local plan = self:BoughtListPlan(listName, want, rows)
    if addOnly then plan.lowers = {} end
    local listId, added = plan.listId, 0
    if #plan.adds > 0 then
        if not callable(self.ShoppingLocalAddItems) then return nil, "no_lists" end
        -- The player's own quantity of each line there was, `rev` its revision.
        local before = {}
        for _, entry in ipairs(plan.lines) do
            local _, had = B.ours(plan.marks[entry.id], entry)
            before[entry.id] = { rev = entry.rev, had = had or entry.qty }
        end
        local ok, id, count, sentence = pcall(self.ShoppingLocalAddItems, self, listName, plan.adds)
        if not ok then return nil, "store_unreadable" end
        if id == nil then return nil, count, sentence end
        listId, added = id, count
        for _, entry in ipairs(self:BoughtListPlan(listName, want).lines) do
            local was = before[entry.id]
            if entry.suffix == nil and (was == nil or was.rev ~= entry.rev) then
                self:BoughtSetLineMark(entry.id, entry.itemId, entry.rev, entry.qty, was and was.had or 0)
            end
        end
    end
    local lowered, removed = 0, 0
    for _, low in ipairs(plan.lowers) do
        local ok, done
        if low.qty ~= nil then
            ok, done = pcall(self.ShoppingLocalSetLine, self, low.key, { qty = low.qty })
        else
            ok, done = pcall(self.ShoppingLocalRemoveLine, self, low.key)
        end
        if ok and done == true then
            if low.qty ~= nil then lowered = lowered + 1 else removed = removed + 1 end
            local line = low.qty ~= nil and self:ShoppingLocalLine(low.key) or nil
            -- Back at the player's own quantity it is their line again.
            if type(line) == "table" and low.qty > low.had then
                self:BoughtSetLineMark(low.id, low.item, line.rev, low.qty, low.had)
            else
                self:BoughtSetLineMark(low.id, nil, nil)
            end
        end
    end
    self:BoughtForgetMarks()
    return listId, added, lowered, removed
end

--- What the lines such presses wrote on the list named `listName` still want, the player's own units
--- left out, `{ [itemId] = units }`, and the list's id; nil where there is no such list.
function BBB:BoughtWanted(listName)
    local wanted, marks = {}, self:BoughtLineMarks()
    local list = listNamed(self, listName)
    for _, entry in ipairs(list ~= nil and type(list.lines) == "table" and list.lines or {}) do
        local units = math.min(B.ours(marks[entry.id], entry) or 0, tonumber(entry.remaining) or 0)
        if units > 0 then wanted[entry.itemId] = (wanted[entry.itemId] or 0) + units end
    end
    return wanted, list and list.id
end

--- What the last Shop missing press of the leveling route of profession `line` left to the crafting
--- menu's list, `{ [itemId] = units }`.
function BBB:BoughtLeft(line)
    local out = {}
    for _, entry in ipairs(B.leftAll()) do
        if entry.line == line then out[entry.item] = entry.units end
    end
    return out
end

--- Keep `units` ({ [itemId] = units }) as what that route's press leaves there now.
function BBB:BoughtSetLeft(line, units)
    local kept, items = {}, {}
    for _, entry in ipairs(B.leftAll()) do
        if entry.line ~= line then kept[#kept + 1] = entry end
    end
    for item, n in pairs(units) do
        if whole(item, 1, INT_MAX) and whole(n, 1, QTY_MAX) then items[#items + 1] = item end
    end
    table.sort(items)
    for _, item in ipairs(items) do kept[#kept + 1] = { line = line, item = item, units = units[item] } end
    while #kept > BOUGHT_LEFT_MAX do table.remove(kept, 1) end
    B.left = kept
    B.save()
end

--- Unmark every line no list holds any more.
function BBB:BoughtForgetMarks()
    local marks = self:BoughtLineMarks()
    if next(marks) == nil then return end
    local held = {}
    for _, list in ipairs(lists(self)) do
        for _, entry in ipairs(type(list) == "table" and type(list.lines) == "table" and list.lines or {}) do
            held[entry.id] = true
        end
    end
    for id in pairs(marks) do
        if not held[id] then self:BoughtSetLineMark(id, nil, nil) end
    end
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
