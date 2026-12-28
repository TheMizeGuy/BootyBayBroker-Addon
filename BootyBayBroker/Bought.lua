-- Bought.lua — Retail and WoW Forever: what this character bought at the auction house and
-- has not received yet, by item, and the shopping-list lines a Shop missing press (the Leveling
-- route's, the craft queue's) wrote for it, with the one way such a press brings its list to what
-- is needed. Of the client it reads its own answers to a purchase, the carried bags and the
-- inbox Mail.lua read at an open mailbox. It takes no mail, moves no money and reads no price; what
-- a route counted one unit at it keeps as that press hands it over.
--
-- A purchase counts as coming from the client's confirmation, or where that was lost from the
-- invoice AHBuy.lua finds of it, until the bags grow by it at a mailbox, a whole inbox read there
-- that could hold its letter holds none of the item, or thirty days pass by the server's clock (the
-- mail's own keep), whichever is first. Auction purchases arrive only by mail, so the bags are marked
-- when a mailbox opens and read at every settle until the goods taken there are in, and units used as
-- soon as they arrive still stop counting; growth anywhere else (a vein, a craft, the bank, a merchant)
-- is none of it. One entry an item, its units summed and the time of its oldest purchase kept; past
-- the cap the item whose oldest purchase is oldest goes.
-- Kept in memory and, for a reload, in `BootyBayBrokerCharDB.bought`, each part one string
-- under a count cap that holds every list two primary professions, Cooking and First Aid can
-- have bought and written at once.

local _, BBB = ...

local BOUGHT_COMING_MAX = 160
local BOUGHT_LINES_MAX = 160
local BOUGHT_LEFT_MAX = 80
local BOUGHT_COMING_SECONDS = 30 * 86400
-- How long a whole inbox may lack the letter of a purchase: the client asks for a new list at most once a minute,
-- and a letter takes some seconds.
local BOUGHT_LETTER_SECONDS = 90
-- How long an empty mailbox has to stand before it is believed: until a visit's list is there the client answers an
-- empty one.
local BOUGHT_EMPTY_SECONDS = 3
-- How long goods taken as the mailbox closed may take to reach the bags.
local BOUGHT_LATE_SECONDS = 3
local STORE_VERSION = 1
local INT_MAX = 2147483647
local QTY_MAX = 99999

-- `visit`: the open mailbox, or the last one, `{ listed, emptyAt, held }`: whether it showed a letter yet, since when
-- it reads empty, and the units its last list held, by item. `recent`: purchases an inbox may not hold yet.
local B = { watchers = {}, base = {}, confirmed = {}, visit = {}, recent = {} }
-- Confirmed purchases still waiting for the client's answers. One older than AHBuy.lua's wait is
-- dropped at the next confirm, or a later answer would be taken for it.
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

-- Carried units by item, reagent bag included; nil where the bags cannot be read.
local function carried()
    if not callable(BBB.CraftCarried) then return nil end
    local ok, out = pcall(BBB.CraftCarried, BBB)
    if not ok or type(out) ~= "table" or out.readable ~= true or type(out.byId) ~= "table" then
        return nil
    end
    return out.byId
end

-- ── The store ───────────────────────────────────────────────────────────────

-- This character's store, or nil. One with another version was not written by this build and is
-- never written over.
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

-- `{ item, qty, at }` by item, `at` its oldest purchase, oldest first.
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
-- line BoughtListWrite wrote its quantity after that (`wrote`), the player's own share of it (`had`) and
-- what a route takes past its crafts for a run of bad luck (`spare`, nil for none), stored as
-- "id:item:rev/wrote/had/spare", which an older build reads as "id:item:rev". `counted`, what the press
-- counted one unit at, is a string of its own, "id:copper:at:b" ("m" for a market value), which an older
-- build leaves alone.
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
                local wrote, had, spare = more:match("^/(%d+)/(%d+)/?(%d*)$")
                marks.order[#marks.order + 1] = id
                marks.byId[id] = { item = item, rev = rev, wrote = whole(tonumber(wrote), 1, QTY_MAX),
                    had = whole(tonumber(had), 0, QTY_MAX), spare = whole(tonumber(spare or ""), 1, QTY_MAX) }
            end
        end
    end
    local counted = held and rawget(held, "counted")
    if type(counted) == "string" then
        for id, copper, at, basis in counted:gmatch("(%d+):(%d+):(%d+):(%a)") do
            local mark = marks.byId[whole(tonumber(id), 1, INT_MAX) or 0]
            copper = whole(tonumber(copper), 1, INT_MAX)
            if mark ~= nil and copper ~= nil then
                mark.counted = { copper = copper, at = whole(tonumber(at), 1, INT_MAX),
                    basis = basis == "m" and "market" or "buyout" }
            end
        end
    end
    B.lines = marks
    return marks
end

-- What a leveling route's press left to the crafting menu's list, which held it: `{ line, item, units }`,
-- `line` the route's profession. An entry of item 0, which an older build reads as none, says how far that
-- press bought, by its place in SPANS.
local SPANS = { "route", "rank", "step" }
function B.leftAll()
    if B.left ~= nil then return B.left end
    local left = {}
    local held = store(false)
    local text = held and rawget(held, "left")
    if type(text) == "string" then
        for line, item, units in text:gmatch("(%d+):(%d+):(%d+)") do
            line, item, units = whole(tonumber(line), 1, INT_MAX), whole(tonumber(item), 0, INT_MAX),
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
    -- Newest first, so an older build that stops at a smaller cap keeps the newest.
    local parts, list = {}, B.entries()
    for i = #list, 1, -1 do
        local entry = list[i]
        parts[#parts + 1] = ("%d:%d:%d"):format(entry.item, entry.qty, entry.at)
    end
    local marks = B.marks()
    local lines, counts = {}, {}
    for i, id in ipairs(marks.order) do
        local mark = marks.byId[id]
        lines[i] = ("%d:%d:%d"):format(id, mark.item, mark.rev)
        if mark.wrote ~= nil then lines[i] = ("%s/%d/%d"):format(lines[i], mark.wrote, mark.had or 0) end
        if mark.wrote ~= nil and mark.spare ~= nil then lines[i] = ("%s/%d"):format(lines[i], mark.spare) end
        local counted = mark.counted
        if counted ~= nil then
            counts[#counts + 1] = ("%d:%d:%d:%s"):format(id, counted.copper, counted.at or 0,
                counted.basis == "market" and "m" or "b")
        end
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
    held.counted = #counts > 0 and table.concat(counts, ";") or nil
end

function B.notify()
    for i = 1, #B.watchers do pcall(B.watchers[i]) end
end

-- ── What is coming ──────────────────────────────────────────────────────────

-- By the age limit the mail itself has expired.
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

-- At an open mailbox a new item takes its bag mark now, since the purchase has not reached the bags
-- yet. `here`: the open mailbox already holds it.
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
    if not here then
        B.unseen() -- lets go of the old ones
        B.recent[#B.recent + 1] = { item = item, qty = qty, at = at, visit = B.mailOpen and B.visit or nil }
    end
    B.settle(true)
end

-- The units of `item` that a whole inbox read now may lack: bought at this very mailbox, or a moment ago.
function B.unseen(item)
    local units, at = 0, now()
    for i = #B.recent, 1, -1 do
        local bought = B.recent[i]
        if bought.visit ~= B.visit and (at == nil or at - bought.at >= BOUGHT_LETTER_SECONDS) then
            table.remove(B.recent, i)
        elseif bought.item == item then
            units = units + bought.qty
        end
    end
    return units
end

-- What is coming is at most what the inbox holds (`held`, units by item) and what it may lack.
function B.bound(held)
    local list, at, changed = B.entries(), now(), false
    for i = #list, 1, -1 do
        local entry = list[i]
        local most = (held[entry.item] or 0) + B.unseen(entry.item)
        -- After a /reload its oldest purchase alone says how long ago it was bought.
        if entry.qty > most and at ~= nil and at - entry.at >= BOUGHT_LETTER_SECONDS then
            entry.qty = most
            changed = true
            if most <= 0 then table.remove(list, i) end
        end
    end
    B.settle(changed)
end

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

function B.opened()
    B.mailOpen, B.closedAt, B.base, B.visit = true, nil, {}, {}
    local bags = carried()
    if bags == nil then return end
    for _, entry in ipairs(B.entries()) do B.base[entry.item] = bags[entry.item] or 0 end
end

-- A world entry closes the mailbox too, and nothing taken there comes after it.
function B.closed(entered)
    if B.mailOpen then
        B.sweep()
        local at, since = now(), B.visit.emptyAt
        if at ~= nil and since ~= nil and at - since >= BOUGHT_EMPTY_SECONDS then B.bound({}) end
        B.mailOpen, B.closedAt = false, at
    end
    if entered then B.closedAt = nil end
end

-- Auction purchases arrive only by mail, so bags are read only at an open mailbox and, for what its last list
-- held, moments after it closed. Growth past an item's mark is that much received. A fall lowers the mark, so
-- units received and used at once still count, and only once.
function B.sweep()
    local at = not B.mailOpen and B.closedAt ~= nil and now() or nil
    if not B.mailOpen and (at == nil or at - B.closedAt > BOUGHT_LATE_SECONDS) then return end
    local changed = B.expire()
    local list = B.entries()
    if #list > 0 then
        local bags = carried()
        if bags ~= nil then
            local items, held = {}, B.visit.held or {}
            for _, entry in ipairs(list) do items[entry.item] = true end
            for item in pairs(items) do
                local count = bags[item] or 0
                local mark = B.base[item]
                local units = mark ~= nil and count - mark or 0
                if not B.mailOpen then
                    units = math.min(units, held[item] or 0)
                    if units > 0 then held[item] = held[item] - units end
                end
                if units > 0 then
                    B.consume(item, units)
                    changed = true
                end
                B.base[item] = count
            end
        end
    end
    B.settle(changed)
end

-- ── The client's purchase answers ───────────────────────────────────────────

-- COMMODITY_PURCHASED names the item and quantity, but not every client raises it.
-- COMMODITY_PURCHASE_SUCCEEDED names nothing, so it stands for the oldest confirmed purchase not
-- yet answered, else for the one started. Either may come first; each purchase is counted once.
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
        -- No confirm was seen, so take the purchase that was started and keep it for its named
        -- event.
        entry = B.pending
        if entry == nil then return end
        B.pending = nil
        B.keep(entry)
    end
    entry.succeeded = true
    if entry.noted then return end
    entry.noted = true
    B.note(entry.item, entry.qty)
    -- The event named no item, so the pages that keep what was read of it hear of it from here.
    if callable(BBB.AHPostNoteBought) then pcall(BBB.AHPostNoteBought, BBB, entry.item) end
end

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

-- ITEM_PURCHASED gives no quantity, so only an item that cannot stack is counted, as one unit.
function B.heardItem(item)
    item = whole(item, 1, INT_MAX)
    if item == nil then return end
    local ns = rawget(_G, "C_Item")
    local fn = type(ns) == "table" and ns.GetItemMaxStackSizeByID or nil
    if not callable(fn) then return end
    local ok, most = pcall(fn, item)
    if ok and whole(most) == 1 then B.note(item, 1) end
end

-- Only a started purchase is dropped. A confirmed one stays, so its answer still finds it and
-- nothing counts twice.
function B.dropPending()
    B.pending = nil
end

-- A failure names nothing: it is taken for the purchase last confirmed.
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

--- Our own confirm that the client refused, however early it said so: no answer to it will come.
function BBB:BoughtRefused(item, qty)
    for i = #B.confirmed, 1, -1 do
        local held = B.confirmed[i]
        if not held.succeeded and not held.named and held.item == item and held.qty == qty then
            table.remove(B.confirmed, i)
            return
        end
    end
end

-- Once per namespace table. The start is noted as well, because the confirm's answer can arrive
-- inside the confirm's own call, before its hook runs.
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

--- The commodity purchases confirmed in any window that the game has not answered yet, as `{ item, qty }`.
function BBB:BoughtUnanswered()
    local out, at = {}, now()
    for _, held in ipairs(B.confirmed) do
        if not held.succeeded and not held.named and not (held.at ~= nil and at ~= nil
            and at - held.at >= (tonumber(BBB.AH_BUY_OBSERVE_SECONDS) or 10)) then
            out[#out + 1] = { item = held.item, qty = held.qty }
        end
    end
    return out
end

function BBB:BoughtComing(itemId)
    local item = whole(itemId, 1, INT_MAX)
    if item == nil then return 0 end
    B.settle(B.expire())
    return B.countOf(item)
end

--- What a deleted character of this name had on its way never comes.
function BBB:BoughtForget()
    local held = store(false)
    if held ~= nil then held.coming = nil end
    B.list = nil
end

--- Bought with no answer from the game, as the invoice in the open mailbox proves.
function BBB:BoughtProved(item, qty)
    item, qty = whole(item, 1, INT_MAX), whole(qty, 1, QTY_MAX)
    if item ~= nil and qty ~= nil then B.note(item, qty, true) end
end

--- Every item with units coming, as `{ [itemId] = count }`, and when the oldest of them was bought, by item.
function BBB:BoughtComingItems()
    B.settle(B.expire())
    local out, since = {}, {}
    for _, entry in ipairs(B.entries()) do
        out[entry.item] = (out[entry.item] or 0) + entry.qty
        since[entry.item] = math.min(since[entry.item] or entry.at, entry.at)
    end
    return out, since
end

--- Calls `fn()` after what is coming changes.
function BBB:BoughtWatch(fn)
    if not callable(fn) then return false end
    for i = 1, #B.watchers do
        if rawequal(B.watchers[i], fn) then return true end
    end
    B.watchers[#B.watchers + 1] = fn
    return true
end

--- Mail.lua's read of the open inbox. Only a read of every letter with all its items proves an item
--- is no longer there, and an empty one only once the mailbox stood on it (B.closed) or had shown a letter.
function BBB:BoughtObserveInbox(letters, total)
    if type(letters) ~= "table" then return end
    total = whole(total, 0)
    local held, all = {}, total ~= nil and total <= #letters
    for _, letter in ipairs(letters) do
        if type(letter) ~= "table" or type(letter.items) ~= "table" then return end
        all = all and not letter.partial
        for id, n in pairs(letter.items) do
            id, n = whole(id, 1), whole(n, 1)
            if id and n then held[id] = (held[id] or 0) + n end
        end
    end
    local visit = B.visit
    visit.held = held
    if #letters > 0 then
        visit.listed, visit.emptyAt = true, nil
    elseif B.mailOpen and not visit.listed then
        visit.emptyAt = visit.emptyAt or now()
        return
    end
    if all then B.bound(held) end
end

--- The shopping lines a press of ours wrote for this character and the revision each had after its
--- last write: `{ [lineId] = { item, rev, wrote, had, spare } }`, the last three (B.marks') for a line
--- BoughtListWrite wrote.
function BBB:BoughtLineMarks()
    local out = {}
    local marks = B.marks()
    for _, id in ipairs(marks.order) do
        local mark = marks.byId[id]
        out[id] = { item = mark.item, rev = mark.rev, wrote = mark.wrote, had = mark.had, spare = mark.spare }
    end
    return out
end

--- Mark a line as written by a press at `rev`, or (`rev` nil) unmark it; `wrote`, `had` and `spare` as
--- BoughtLineMarks answers them. What a route counted one unit at stays while the line keeps its item. The
--- oldest mark goes past the cap, and its line then reads as the player's own. Answers whether stored.
function BBB:BoughtSetLineMark(lineId, itemId, rev, wrote, had, spare)
    local id = whole(lineId, 1, INT_MAX)
    if id == nil then return false end
    local marks = B.marks()
    local was = marks.byId[id]
    if was ~= nil then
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
            had = whole(had, 0, QTY_MAX), spare = whole(spare, 1, QTY_MAX),
            counted = was ~= nil and was.item == item and was.counted or nil }
        while #marks.order > BOUGHT_LINES_MAX do
            marks.byId[table.remove(marks.order, 1)] = nil
        end
    end
    B.save()
    return true
end

-- ── Bringing a list to what is needed ───────────────────────────────────────
--
-- The list is the player's own. A Shop missing press may add or raise a line, always with no max
-- price, and later take back only what it added. A line whose quantity the player has changed since
-- is left as it stands.

-- The press's share of the line `entry` and the player's own; nil where no press wrote it or the
-- player changed the quantity since. A mark with no `wrote` holds only while the line's revision
-- does.
function B.ours(mark, entry)
    if mark == nil or entry.suffix ~= nil or entry.retailKey or mark.item ~= entry.itemId then return nil end
    if mark.wrote == nil then
        if mark.rev ~= entry.rev then return nil end
        return entry.qty, 0
    end
    if mark.wrote ~= entry.qty then return nil end
    return entry.qty - (mark.had or 0), mark.had or 0
end

--- Whether any line is marked as one a press of ours wrote for this character.
function BBB:BoughtAnyMarked()
    return B.marks().order[1] ~= nil
end

--- Whether a press of ours wrote the list line `line` (`{ id, itemId, suffix, qty, rev }`) as it stands,
--- and what that press counted one unit at where all of the line is its own: `wrote, copper, at, basis`,
--- `at` when that price was read and `basis` "market" or "buyout". The last three are nil for a press
--- that counted none.
function BBB:BoughtLineWritten(line)
    local mark = type(line) == "table" and B.marks().byId[line.id] or nil
    local ours, had = B.ours(mark, line)
    if ours == nil then return false end
    local counted = had == 0 and mark.counted or nil
    if counted == nil then return true end
    return true, counted.copper, counted.at, counted.basis
end

local function lists(self)
    if not callable(self.ShoppingLocalLists) then return {} end
    local ok, all = pcall(self.ShoppingLocalLists, self)
    return ok and type(all) == "table" and all or {}
end

-- Names are compared without case, as ShoppingLists.lua does.
local function listNamed(self, listName)
    if type(listName) ~= "string" then return nil end
    for _, list in ipairs(lists(self)) do
        if type(list) == "table" and type(list.name) == "string" and list.name:lower() == listName:lower() then
            return list
        end
    end
    return nil
end

-- What is still to buy of a list line: less what the player took off it as held, which nobody buys.
local function leftOf(self, entry)
    local left = tonumber(entry.remaining) or tonumber(entry.qty) or 0
    local ok, held = false, nil
    if callable(self.ShoppingStockOffset) then ok, held = pcall(self.ShoppingStockOffset, self, entry.key) end
    return math.max(0, left - (ok and tonumber(held) or 0))
end

--- What bringing the list to `want` (item -> count) would change. `adds` is worked out for `rows`
--- only. `lowers` holds lines a press wrote that now want too much: `qty` is what the line keeps
--- (nil: removed), `had` the player's own share. A line with a purchase not yet confirmed is never
--- lowered.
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
        entry.left = leftOf(self, entry)
        if id ~= nil and not entry.retailKey then onList[id] = (onList[id] or 0) + entry.left end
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
        local left, bought = entry.left, tonumber(entry.bought) or 0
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

-- Keep what the press counted one unit of a row's item at (`unit`, its price read `at` by `basis`) with
-- every line of the list that such a press wrote. A row that names a basis alone (a merchant's price) takes
-- off what its lines had; one that names neither leaves them.
function B.keepCounted(self, listName, rows)
    local units, marks, moved = {}, B.marks(), false
    for _, row in ipairs(rows or {}) do
        local copper = whole(row.unit, 1, INT_MAX)
        if copper ~= nil then
            units[row.itemId] = { copper = copper, at = whole(row.at, 1, INT_MAX), basis = row.basis }
        elseif row.basis ~= nil then
            units[row.itemId] = false
        end
    end
    if next(units) == nil then return end
    local list = listNamed(self, listName)
    for _, entry in ipairs(list ~= nil and type(list.lines) == "table" and list.lines or {}) do
        local mark, unit = marks.byId[entry.id], units[entry.itemId]
        if unit ~= nil and B.ours(mark, entry) ~= nil then mark.counted, moved = unit or nil, true end
    end
    if moved then B.save() end
end

--- Bring the player's list named `listName` to `want` and `rows` (BoughtListPlan's, a route's each with
--- the `spare` among its `qty`), making it
--- where there is none and something is short; `addOnly` lowers and removes nothing. Each line it
--- wrote is marked at its new revision, with what the press counted one unit at where the item's row
--- names it (`unit`, `at`, `basis`): a figure to hold a price against, never a max price. Answers the
--- list id (nil where there is none and nothing to add), the count added, lowered and removed; or
--- `nil, code, sentence` of the list's refusal, where nothing was changed.
function BBB:BoughtListWrite(listName, want, rows, addOnly)
    local plan = self:BoughtListPlan(listName, want, rows)
    if addOnly then plan.lowers = {} end
    local listId, added = plan.listId, 0
    if #plan.adds > 0 then
        if not callable(self.ShoppingLocalAddItems) then return nil, "no_lists" end
        -- The player's own quantity of each line before the write.
        local before = {}
        for _, entry in ipairs(plan.lines) do
            local _, had = B.ours(plan.marks[entry.id], entry)
            before[entry.id] = { rev = entry.rev, had = had or entry.qty,
                covered = (tonumber(entry.remaining) or 0) - entry.left }
        end
        local ok, id, count, sentence = pcall(self.ShoppingLocalAddItems, self, listName, plan.adds, true)
        if not ok then return nil, "store_unreadable" end
        if id == nil then return nil, count, sentence end
        listId, added = id, count
        local net, written = {}, listNamed(self, listName)
        for _, entry in ipairs(written ~= nil and written.lines or {}) do
            local was = before[entry.id]
            -- Another quantity ends what was taken off as held, so those units count as had from now on, or the
            -- line would ask for them too.
            if was ~= nil and was.covered > 0 and was.rev ~= entry.rev
                and self:ShoppingLocalResetBought(entry.key, entry.remaining - was.covered) == true then
                entry = self:ShoppingLocalLine(entry.key) or entry
            end
            if entry.suffix == nil and not entry.retailKey and (was == nil or was.rev ~= entry.rev) then
                self:BoughtSetLineMark(entry.id, entry.itemId, entry.rev, entry.qty, was and was.had or 0)
                net[entry.key] = entry.qty
            end
        end
        if callable(self.ShoppingNoteNet) then self:ShoppingNoteNet(net) end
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
                if callable(self.ShoppingNoteNet) then self:ShoppingNoteNet({ [low.key] = low.qty }) end
            else
                self:BoughtSetLineMark(low.id, nil, nil)
            end
        end
    end
    B.noteSpares(plan, rows, addOnly, listNamed(self, listName))
    B.keepCounted(self, listName, rows)
    self:BoughtForgetMarks()
    return listId, added, lowered, removed
end

-- How much of what the press just made put on each line of `list` is a route's margin, by its `rows`; a
-- press that only adds leaves the larger.
function B.noteSpares(plan, rows, addOnly, list)
    local spares, marks, moved = {}, B.marks(), false
    for _, row in ipairs(rows or {}) do spares[row.itemId] = whole(row.spare, 1, QTY_MAX) end
    for _, entry in ipairs(list ~= nil and type(list.lines) == "table" and list.lines or {}) do
        local mark, was = marks.byId[entry.id], plan.marks[entry.id]
        if B.ours(mark, entry) ~= nil then
            local spare = math.max(spares[entry.itemId] or 0, addOnly and was and was.spare or 0)
            spare = spare > 0 and spare or nil
            moved, mark.spare = moved or mark.spare ~= spare, spare
        end
    end
    if moved then B.save() end
end

--- How many of the units the list line `entry` (BBB:ShoppingLocalLists') still wants a press of ours put
--- there, and how many of those are a route's margin past its crafts: `units, spare`; 0 for a line of the
--- player's own.
function BBB:BoughtOnLine(entry)
    local mark = B.marks().byId[entry.id]
    local units = math.min(B.ours(mark, entry) or 0, tonumber(entry.remaining) or 0)
    return units, units > 0 and mark.spare or 0
end

--- What the lines such presses wrote still want, without the player's own units, and the list's id.
function BBB:BoughtWanted(listName)
    local wanted = {}
    local list = listNamed(self, listName)
    for _, entry in ipairs(list ~= nil and type(list.lines) == "table" and list.lines or {}) do
        local units = self:BoughtOnLine(entry)
        if units > 0 then wanted[entry.itemId] = (wanted[entry.itemId] or 0) + units end
    end
    return wanted, list and list.id
end

--- What that route's last Shop missing press left to the crafting menu's list, `{ [itemId] = units
--- }`.
function BBB:BoughtLeft(line)
    local out = {}
    for _, entry in ipairs(B.leftAll()) do
        if entry.line == line and entry.item > 0 then out[entry.item] = entry.units end
    end
    return out
end

--- Keep `units` ({ [itemId] = units }) as what that route's press leaves there now, and `span`, where given,
--- as how far it bought.
function BBB:BoughtSetLeft(line, units, span)
    local kept, items = {}, {}
    for _, entry in ipairs(B.leftAll()) do
        if entry.line ~= line or (entry.item == 0 and span == nil) then kept[#kept + 1] = entry end
    end
    for place, word in ipairs(SPANS) do
        if word == span then kept[#kept + 1] = { line = line, item = 0, units = place } end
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

--- How far the last Shop missing press on the list of the route of profession `line` bought: the word of the
--- route's "shop" option it went by, or nil where none is known.
function BBB:BoughtSpan(line)
    for _, entry in ipairs(B.leftAll()) do
        if entry.line == line and entry.item == 0 then return SPANS[entry.units] end
    end
    return nil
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
                B.closed(event == "PLAYER_ENTERING_WORLD")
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
