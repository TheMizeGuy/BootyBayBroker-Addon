-- MerchantBuy.lua — what this character still needs of the open merchant's goods, and the press that buys
-- it: the To buy tab of the merchant panel, which VendorHistory.lua builds, fills and paints (Retail and
-- WoW Forever). One press buys the lines lit in the list, all their lots inside the click, after every
-- figure on screen is read again; no timer and no event buys anything. One line is lit, or, once several
-- purchases of a click have all landed in this game (M.wide), all that come whole together. What landed is
-- read off the visit's own record (MerchantBooks.lua), and neither the next press nor the one at the next
-- merchant takes what is still on its way.
local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI
local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

local ceil, floor, max, min, huge = math.ceil, math.floor, math.max, math.min, math.huge

-- The press's own switch, in the stored idiom so AppData.lua can turn it off; the merchant purchase's
-- shared ones (Actions.lua's "vendor_buy") shut it too.
if BBB.MERCHANT_BUY_ENABLED == nil then BBB.MERCHANT_BUY_ENABLED = true end
-- And that of Buy all: `false` leaves one line a press.
if BBB.MERCHANT_BUY_ALL_ENABLED == nil then BBB.MERCHANT_BUY_ALL_ENABLED = true end

local M = {
    FAMILY = "vendor_buy", UID = "local:merchant_buy:",
    -- How long the press shows the wait before its bar names it, and how long its kit waits before it asks
    -- whether goods still come, in seconds.
    QUIET = 1, WATCH = 60,
    -- The most purchases one click makes.
    CALLS = 40,
    -- The price of one purchase from which the game's own window asks before it buys, where the client
    -- does not name it.
    ASKS_FROM = 1500000,
    -- The game's own texts for a purchase it refuses. A repair, a buyback or a click on something far away
    -- brings those of MAYBE too, so they end no wait: one too long costs seconds, one too short buys twice.
    REFUSALS = { "ERR_VENDOR_SOLD_OUT", "ERR_INV_FULL", "ERR_INTERNAL_BAG_ERROR", "ERR_ITEM_MAX_COUNT",
        "ERR_CANT_BUY_QUANTITY", "ERR_VENDOR_HATES_YOU" },
    MAYBE = { "ERR_NOT_ENOUGH_MONEY", "ERR_BAG_FULL", "ERR_ITEM_NOT_FOUND", "ERR_VENDOR_TOO_FAR",
        "ERR_VENDOR_MISSING_TURNINS" },
    -- How long the gold of a press may trail its goods and still speak for it, in seconds.
    PAYS = 10,
    -- The items whose names the client was asked for.
    asked = {},
    docks = setmetatable({}, { __mode = "k" }),
}

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, a, b = pcall(object[method], object, ...)
    if not ok then return nil end
    return a, b
end

function M.ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

-- One client answer read plain: nil for one that raises, is absent or is a secret.
function M.client(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

function M.whole(value, low)
    value = tonumber(value)
    if value == nil or value ~= value or value == math.huge or value < low then return nil end
    return floor(value)
end

function M.now() return tonumber(M.client(_G.GetTime)) or 0 end
function M.purse() return M.whole(M.client(_G.GetMoney), 0) end

-- ── What is needed here ─────────────────────────────────────────────────────

-- What a held route leaves a merchant to sell: `left`, what the pages worked out and the presses said this
-- session (BBB:LevelingLeftToMerchant), and a recipe or a rank's book, which binds as it is bought, wherever
-- the route's list is there. Its count and its words.
function M.leftToHim(itemId, left)
    local units = left[itemId]
    if units == nil and M.ask("ItemTeaches", itemId) == true then
        local _, _, name = M.ask("NeedAndHeld", itemId)
        local list = name ~= nil and M.ask("LevelingShopListName", name) or nil
        units = list ~= nil and select(2, M.ask("BoughtWanted", list)) ~= nil and huge or nil
    end
    if units == nil then return 0 end
    local count, words = M.ask("NeedToBuy", itemId)
    return min(units, tonumber(count) or 0), words
end

-- The lists a press of ours writes for what BBB:NeedAndHeld counts, by name in small letters, as the store
-- tells names apart: "route", those of the professions this character has, and "queue", the crafting
-- menu's, but while crafts of the website's stand on the queue. A list for a profession not learned yet or
-- for a crate is in no such count.
function M.countedLists()
    local out = {}
    local function add(name, kind)
        if type(name) == "string" then out[name:lower()] = kind end
    end
    for _, prof in ipairs(M.ask("LevelingProfessions") or {}) do
        if prof.name ~= nil then add(M.ask("LevelingShopListName", prof.name), "route") end
    end
    for _, task in ipairs(M.ask("WorkflowTasks") or {}) do
        if task.kind == "craft" then return out end
    end
    add(M.ask("CraftShopListName"), "queue")
    return out
end

-- How many units of the item the lines of `asked` (BBB:ShoppingAtMerchant's) still want: the player's own as
-- written, but for what they bought by hand a moment ago and is off no list yet, and what a press of ours wrote
-- (`counted`, M.countedLists') as far as something still lacks it.
function M.stillWanted(itemId, asked, counted)
    local ours, spare, apart = 0, 0, true
    for _, line in ipairs(asked.pressed) do
        local kind = counted[line.list:lower()]
        if kind ~= nil then
            ours, spare, apart = ours + line.units, spare + line.spare, apart and kind ~= "route"
        end
    end
    local unpaid, seconds = M.ask("MerchantUnpaid", itemId)
    if (unpaid or 0) > 0 then M.wakeIn(seconds) end
    local typed = max(0, asked.units - ours - (unpaid or 0))
    if ours < 1 then return typed end
    local need, held = M.ask("NeedAndHeld", itemId, apart)
    local lacking = (tonumber(need) or 0) > 0 and held ~= nil and max(0, need + spare - held) or 0
    return typed + min(ours, lacking)
end

-- What is still to buy of each of his goods, `{ [itemId] = { count, words, lists, over } }`: what the craft
-- queue, the quests and the crates lack, or what the open lines of the player's own lists leave to him
-- at `asks` (copper for one) where that is more. A held route is in neither count: its goods stand on
-- the list its own Shop missing wrote, so before that press it asks for its recipes alone here. What a press
-- of ours bought at the merchant before this one, or another hand anywhere, and is still on its way is not to
-- buy again, nor what is for the same need. `over`: he asks more than the max price the player typed, and no
-- other line leaves him any.
function M.needs(asks)
    local listed, left, out = M.ask("ShoppingAtMerchant", asks) or {}, M.ask("LevelingLeftToMerchant") or {}, {}
    local counted = next(listed) ~= nil and M.countedLists() or {}
    for id in pairs(asks) do
        local count, words = M.ask("NeedAtMerchant", id, true)
        count = tonumber(count) or 0
        local list = listed[id]
        local units = list ~= nil and M.stillWanted(id, list, counted) or 0
        local over = list ~= nil and list.over or nil
        if over and units > 0 then count, over = 0, nil end
        if count < 1 and units < 1 then count, words = M.leftToHim(id, left) end
        local lacking = max(count, units)
        local coming, seconds = 0, nil
        if lacking > 0 then coming, seconds = M.ask("MerchantStillComing", id) end
        if (coming or 0) > 0 then
            lacking = lacking - coming
            M.wakeIn(seconds)
        end
        if lacking > 0 then
            out[id] = { count = lacking, words = count > 0 and words or nil,
                lists = units > 0 and list.lists or nil, over = over }
        end
    end
    return out
end

-- ── What one press takes ────────────────────────────────────────────────────

-- One of the client's item reads (C_Item), plain.
function M.item(name, itemId)
    local items = _G.C_Item
    return type(items) == "table" and M.client(items[name], itemId) or nil
end

-- The most of his row `index` one purchase brings.
function M.perCall(index) return M.whole(M.client(_G.GetMerchantItemMaxStack, index), 1) or 1 end

-- The room the bags still have for an item: the units its part-full stacks take, and the free slots of the
-- bags that take it.
function M.roomFor(bags, itemId, stack)
    local units, slots, held = 0, 0, bags.byKey["i:" .. itemId]
    for _, slot in ipairs(held ~= nil and held.slots or {}) do units = units + max(0, stack - slot.count) end
    local free = type(_G.C_Container) == "table" and _G.C_Container.GetContainerNumFreeSlots or nil
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        local open = M.whole(M.client(free, bag), 0) or 0
        if open > 0 and BBB.MoveBagTakes(bag, itemId) then slots = slots + open end
    end
    return units, slots
end

-- How many of an item one slot holds.
function M.stackOf(itemId, each) return M.whole(M.item("GetItemMaxStackSizeByID", itemId), 1) or each end

-- What one click has to spend: the purse and how many purchases; `slots`, the free ones given away already. What is
-- still on its way (BBB:MerchantPromised) has its gold and its room taken off (`coming`, its units by item).
function M.hand(bags)
    local hand, stacks = { gold = M.purse() or 0, calls = M.CALLS, slots = 0, coming = {} }, {}
    local orders, seconds = M.ask("MerchantPromised")
    for _, order in ipairs(orders or {}) do
        hand.gold = hand.gold - order.copper
        hand.coming[order.itemId] = (hand.coming[order.itemId] or 0) + order.units
        stacks[order.itemId] = M.stackOf(order.itemId, order.each)
    end
    for id, units in pairs(hand.coming) do
        hand.slots = hand.slots + ceil(max(0, units - (M.roomFor(bags, id, stacks[id]))) / stacks[id])
    end
    if next(hand.coming) ~= nil then M.wakeIn(seconds) end
    return hand
end

-- How many lots of `row` one press buys of `want` out of `hand`: whole lots that cover it, as far as his
-- stock, the gold, the bags and the click's purchases go; which of them holds it back, nil for none; and
-- the purchases and the free slots those lots take.
function M.lots(row, want, bags, hand)
    local lots, bound = ceil(want / row.lot), nil
    local function hold(most, why)
        if most < lots then lots, bound = max(0, floor(most)), why end
    end
    -- Fewer left than one lot holds is a count of lots, not of units.
    if row.stock then hold(row.stock < row.lot and row.stock or row.stock / row.lot, "stock") end
    hold(hand.gold / row.price, "funds")
    local stack = M.stackOf(row.itemId, M.perCall(row.index))
    local units, slots = M.roomFor(bags, row.itemId, stack)
    units = max(0, units - (hand.coming[row.itemId] or 0))
    -- Whichever bag a line before fills, its slots are taken off here.
    hold((units + max(0, slots - hand.slots) * stack) / row.lot, "bags")
    local each = row.lot > 1 and 1 or M.perCall(row.index)
    hold(hand.calls * each, "calls")
    return lots, bound, ceil(lots / each), ceil(max(0, lots * row.lot - units) / stack)
end

-- What one of the item costs at auction, as Shopping's Cost column has it, with its basis and quote; nil
-- where nothing prices it or its age cannot be said. Another player's scan never says where to buy.
function M.auctionUnit(itemId)
    local unit, basis, quote = M.ask("ItemUnitValue", itemId, nil, nil, "market")
    if unit ~= nil and basis ~= "market" and quote.fromPeer then unit, basis, quote = M.ask("OwnUnitValue", itemId) end
    if unit == nil or M.ask("PriceAgeText", quote, basis == "market" and "market" or nil) == nil then
        return nil
    end
    return unit, basis, quote
end

-- The item's name, or nil while the client has not loaded it: the panel is drawn again as it comes.
function M.nameOf(row)
    local name, id = row.name or M.item("GetItemNameByID", row.itemId), row.itemId
    if name ~= nil or M.asked[id] then return name end
    M.asked[id] = true
    pcall(function() _G.Item:CreateFromItemID(id):ContinueOnItemLoad(M.repaint) end)
    return nil
end

-- One line of the list: `qty` units at `vendorTotal`, what the press buys now (`takes`), or all that is
-- needed where it can buy none (`bound` says why); `of`, what is needed where the press reaches only a
-- part of it; `dearer`, the auction house asks less for as many, before any cut, or he asks more than the
-- player's max price (`over`); and `byHand`, the game's own window would ask before it buys one. `row` and
-- `need` are what it was made of, out of `hand`.
function M.line(row, need, bags, hand)
    local lots, bound = M.lots(row, need.count, bags, hand)
    local drawn = lots > 0 and lots or ceil(need.count / row.lot)
    local takes, qty = lots * row.lot, drawn * row.lot
    local line = { id = "m:" .. row.itemId, rule = "buy", itemId = row.itemId, row = row, need = need,
        name = M.nameOf(row),
        quality = M.item("GetItemQualityByID", row.itemId),
        price = row.price, lot = row.lot, takes = takes, qty = qty, bound = lots < 1 and bound or nil,
        of = takes > 0 and takes < need.count and need.count or nil, vendorTotal = drawn * row.price,
        words = need.words, lists = need.lists, over = need.over, dearer = need.over,
        byHand = row.price >= (M.whole(_G.MERCHANT_HIGH_PRICE_COST, 1) or M.ASKS_FROM) or nil }
    local unit, basis, quote = M.auctionUnit(row.itemId)
    if unit ~= nil then
        line.auctionTotal, line.basis, line.quote = unit * qty, basis, quote
        line.dearer = line.dearer or line.auctionTotal < line.vendorTotal or nil
    end
    return line
end

-- His goods a press can buy (BBB.MerchantSells). The cheaper of two rows of one item.
function M.goods(rows)
    local out = {}
    for _, row in ipairs(rows) do
        if BBB.MerchantSells(row) then
            local held = out[row.itemId]
            if held == nil or row.price / row.lot < held.price / held.lot then out[row.itemId] = row end
        end
    end
    return out
end

-- The list over `rows` and `bags`, in his own order: what Buy next takes, then what it leaves to the
-- player's own pick, then what is dearer here. `only`: the lines of the items in it alone.
function M.build(rows, bags, only)
    local goods, asks = M.goods(rows), {}
    for id, row in pairs(goods) do
        if only == nil or only[id] ~= nil then asks[id] = row.price / row.lot end
    end
    if next(asks) == nil then return {} end
    local needs, hand, out, picked, last = M.needs(asks), M.hand(bags), {}, {}, {}
    for _, row in ipairs(rows) do
        local need = goods[row.itemId] == row and needs[row.itemId] or nil
        if need ~= nil then
            local line = M.line(row, need, bags, hand)
            local list = line.dearer and last or line.byHand and picked or out
            list[#list + 1] = line
        end
    end
    for _, list in ipairs({ picked, last }) do
        for _, line in ipairs(list) do out[#out + 1] = line end
    end
    return out
end

-- The lines of `list` one press takes together, in his order, out of one purse, the same bags and one
-- click's purchases: each that then comes in full, or as far as his stock goes. What comes in part, and what
-- is left to the player's pick, waits for a press of its own, and of two goods that may be for one need the
-- second does.
function M.together(list, bags)
    local out, hand = {}, M.hand(bags)
    for _, line in ipairs(list) do
        local lots, bound, calls, slots = 0, nil, 0, 0
        if not line.dearer and not line.byHand then
            lots, bound, calls, slots = M.lots(line.row, line.need.count, bags, hand)
        end
        local takes = lots > 0 and (bound == nil or bound == "stock")
        for _, other in ipairs(takes and out or {}) do
            takes = takes and M.ask("CraftStandsFor", other.itemId, line.itemId) ~= true
        end
        if takes then
            out[#out + 1] = line
            hand.gold, hand.calls = hand.gold - lots * line.price, hand.calls - calls
            hand.slots = hand.slots + slots
        end
    end
    return out
end

function M.on()
    return BBB.MERCHANT_BUY_ENABLED == true and M.ask("ActionFamilyEnabled", M.FAMILY) == true
end

--- What the character still needs of the open merchant's goods, a line a material (M.build's); and how
--- many of them are his to sell, those that are dearer here left out. Empty,
--- and 0, with no merchant open, nothing needed, or the purchase switched off. The panel asks once a paint.
function BBB:MerchantBuyRows()
    local visit = self:MerchantVisitNow()
    if visit == nil or visit.rows == nil or not M.on() then return {}, 0 end
    local list, takes = M.build(visit.rows, visit.bags), 0
    for _, line in ipairs(list) do
        if not line.dearer then takes = takes + 1 end
    end
    return list, takes
end

-- ── The purchase ────────────────────────────────────────────────────────────

-- The lines of `list` the next press takes, and whether the player picked them: the one line they picked; else the
-- one of the item `stop`, which a stop stands over, while it is to be had; else all that one press takes together,
-- where it may take several (M.wide); else one, the first that comes whole, so that a large one never takes the gold
-- and the room of those after it, then the first that comes in part or would were there gold and room. A pick that
-- became dearer here than at auction, or went over the player's max price, since they made it waits for another.
function M.choose(container, list, bags, stop)
    local own, held = container.selectedId, container.buyPicked
    local whole, part, any, kept = nil, nil, nil, nil
    for _, line in ipairs(list) do
        local grew = held ~= nil and held.id == line.id
            and (line.dearer and not held.dearer or line.over and not held.over)
        if own ~= nil and own ~= container.buyMarked and line.id == own and not grew then return { line }, true end
        if not line.dearer and not line.byHand then
            any = any or line
            if line.takes > 0 then part = part or line end
            if line.takes > 0 and line.of == nil then whole = whole or line end
            if line.takes > 0 and line.itemId == stop then kept = line end
        end
    end
    local lines = kept == nil and M.wide() and M.together(list, bags) or {}
    if #lines < 2 then lines = { kept or whole or part or any } end
    return lines, false
end

-- What the bar shows and the press buys, frozen off its lines.
function M.freeze(lines)
    local out = { lines = {}, units = 0, total = 0 }
    for i, line in ipairs(lines) do
        out.lines[i] = { itemId = line.itemId, qty = line.takes, lot = line.lot, price = line.price,
            of = line.of, dearer = line.dearer == true, over = line.over == true }
        out.units, out.total = out.units + line.takes, out.total + line.vendorTotal
    end
    return out
end

-- The same for the same lines, wherever they stand in his list.
function M.signature(frozen)
    local parts = {}
    for i, line in ipairs(frozen.lines) do
        parts[i] = table.concat({ line.itemId, line.qty, line.lot, line.price, tostring(line.dearer),
            tostring(line.over) }, "|")
    end
    table.sort(parts)
    return table.concat(parts, ";")
end

function M.uid(frozen) return M.UID .. frozen.lines[1].itemId end

function M.context(container, frozen, at)
    return { taskUid = M.uid(frozen), container = container, frozen = frozen, asOf = at, shownAt = at }
end

-- The row of his to buy the item of `line` by now, at its price and in its lots: they are numbered anew whenever
-- his list moves.
function M.indexOf(line)
    for _, row in ipairs(M.ask("MerchantRows") or {}) do
        if row.itemId == line.itemId and row.price == line.price and row.lot == line.lot
            and BBB.MerchantSells(row) then
            return row.index
        end
    end
    return nil
end

function M.moneyField(key, was, now) return { key = key, was = was, now = now, kind = "money" } end

-- The stop of a press whose lines read otherwise in its click: the reason, the figures that moved, and the
-- context of the next press, over what it takes now (`now`). `list` is those lines as they read now, in the
-- press or not, and `gold` what one click has. One line shows its price and its count too, several their total alone.
function M.difference(ctx, now, list, gold)
    local was, fields, repriced = ctx.frozen, {}, false
    local one, fresh = #was.lines == 1 and was.lines[1] or nil, list[1]
    for _, line in ipairs(was.lines) do
        for _, again in ipairs(list) do
            repriced = repriced or again.itemId == line.itemId
                and (again.price ~= line.price or again.lot ~= line.lot)
        end
    end
    local broke = gold < was.total
    if one ~= nil then broke = fresh ~= nil and fresh.bound == "funds" end
    if now.units < 1 and broke then
        return { reason = "funds_short", context = ctx,
            fields = { M.moneyField("funds", one ~= nil and fresh.price or was.total, max(0, gold)) } }
    end
    if one ~= nil and repriced and fresh.lot == 1 and one.lot == 1 then
        fields[1] = M.moneyField("unitPrice", one.price, fresh.price)
    end
    if one ~= nil and now.units ~= was.units then
        fields[#fields + 1] = { key = "qty", was = was.units, now = now.units, kind = "count" }
    end
    local context = ctx
    if now.units > 0 then
        fields[#fields + 1] = M.moneyField("totalPrice", was.total, now.total)
        -- The kit holds and latches the press by the name it was armed under.
        context = M.context(ctx.container, now, M.now())
        context.taskUid = ctx.taskUid
    end
    return { reason = repriced and "price_changed" or one == nil and broke and "funds_short" or "qty_changed",
        fields = fields, context = context }
end

-- Inside the click: his list, the purse, the bags and the need read again. Anything but the lines on
-- screen stops the press over the difference with nothing bought. The next one takes what the paint that follows
-- every settling of the visit lights (M.choose), and never another good in the place of the one pressed for.
function M.revalidate(ctx)
    local was = type(ctx) == "table" and ctx.frozen or nil
    if was == nil or M.flight ~= nil then return false, { reason = "revalidation_raised", fields = {} } end
    M.ask("VendorVisitSettle")
    local visit, rows, only = M.ask("MerchantVisitNow"), M.ask("MerchantRows") or {}, {}
    if visit == nil or not M.on() then return false, M.difference(ctx, M.freeze({}), {}, huge) end
    M.ask("MerchantRowsRead", rows)
    for _, line in ipairs(was.lines) do only[line.itemId] = true end
    local one = #was.lines == 1 and was.lines[1].itemId or nil
    local list = M.build(rows, visit.bags, only)
    local again = one ~= nil and list or M.wide() and M.together(list, visit.bags) or {}
    if M.signature(M.freeze(again)) == M.signature(was) then return true end
    local lines = M.choose(ctx.container, M.build(rows, visit.bags), visit.bags, one)
    if one ~= nil and lines[1] ~= nil and lines[1].itemId ~= one then lines = {} end
    return false, M.difference(ctx, M.freeze(lines), list, M.hand(visit.bags).gold)
end

-- THE ONE PLACE A PURCHASE IS MADE, run by nothing but the press it is handed to (M.bar), in its click: all
-- the units on screen, one call after another. A piece is asked for by the count, up to what one purchase
-- brings; a lot of several by one call with no count, which buys one lot as he lists it. The visit's record
-- counts the goods against the orders. A call the game blocks, one that raises and a row that is gone end
-- the press there. Answers whether any call was made, and why where none was.
local function commit(ctx)
    local lines, buy, visit = ctx.frozen.lines, _G.BuyMerchantItem, M.ask("MerchantVisitNow")
    local orders, calls, over, blocked = {}, 0, false, nil
    for i, line in ipairs(lines) do
        orders[i] = callable(buy) and M.ask("MerchantOrdered", line.itemId, line.qty, orders[1], line.price, line.lot)
            or nil
    end
    if #orders < #lines then return false, "not_made" end
    M.hear(true)
    local click, asked = orders[1].click, 0
    for i, line in ipairs(lines) do
        local order, left = orders[i], line.qty
        while not over and left > 0 do
            local index, made = M.indexOf(line), false
            if index ~= nil then
                order.each = line.lot > 1 and line.lot or M.perCall(index)
                local units = min(left, order.each)
                local token = ActionKit.armCall(BBB, nil, "BuyMerchantItem")
                click.asking = true
                if line.lot > 1 then made = pcall(buy, index) else made = pcall(buy, index, units) end
                click.asking = nil
                blocked = ActionKit.refusalVerdict(BBB, token)
                M.ask("DisarmWorkflowAction", token)
                if made and blocked == nil then left, calls = left - units, calls + 1 end
            end
            over = not made or blocked ~= nil
        end
        order.units = line.qty - left
        asked = asked + order.units
    end
    if blocked ~= nil then M.refuse(visit) end
    if calls < 1 then
        M.land()
        return false, blocked ~= nil and "refused_by_client" or "not_made"
    end
    M.flight = { orders = orders, asked = asked, container = ctx.container, frozen = ctx.frozen, visit = visit }
    -- One purchase says nothing of several, and leaves the press before it to say its own.
    if calls > 1 and blocked == nil then M.tried = M.flight end
    M.landed()
    return true
end

-- The game's refusal of the addon's purchase lasts the visit it was met at.
function M.refuse(visit)
    M.blockedAt, M.tried = visit, nil
    M.keep(nil)
end

-- No purchase holds the press any more.
function M.land()
    M.flight = nil
    M.hear(M.ask("MerchantAnswersDue") == true)
end

-- The game's red words are heard for as long as it may still answer a purchase, ours or not, his window open or shut:
-- one that went unheard would leave the next to the wrong click.
function M.hear(on)
    if M.hears == on then return end
    M.hears = on
    M.ask("VendorHearErrors", on and M.refused or nil)
end

--- Another hand asked a merchant for something (MerchantBooks.lua): the list no longer offers it.
function BBB:MerchantBuyHears()
    M.hear(true)
    M.repaint()
end

-- The game said something in red. Only its own word on a purchase ends the wait early: goods still on their way after
-- another one would be bought twice.
function M.refused(words)
    if M.flight == nil and M.ask("MerchantAnswersDue") ~= true then return M.hear(false) end
    if type(words) ~= "string" or words == "" then return end
    for _, names in ipairs({ M.REFUSALS, M.MAYBE }) do
        for _, name in ipairs(names) do
            if BBB.PlainValue(rawget(_G, name)) == words then
                M.ask("MerchantOrderRefused", names == M.MAYBE)
                return M.repaint()
            end
        end
    end
end

-- How the last press ended, or nil while some of it may still land (BBB:MerchantOrderDue): whole, or as much
-- of it as came, or not at all; "cancelled" once he closed, which leaves it to the record. Goods that trail on
-- a slow realm are never taken for missing.
function M.landed()
    local came, out = M.came(M.flight)
    if out == nil then return "confirmed" end
    if M.flight.visit ~= M.ask("MerchantVisitNow") then return "cancelled" end
    local due, seconds = M.ask("MerchantOrderDue", out)
    if not due then return came > 0 and "confirmed" or "failed" end
    M.wakeIn(seconds)
    return nil
end

-- How many units of a press have come, and an order of which some have not.
function M.came(flight)
    local came, out = 0, nil
    for _, order in ipairs(flight.orders) do
        came = came + order.arrived
        if order.arrived < order.units then out = order end
    end
    return came, out
end

-- Another look at what is in the air once `seconds` are past, for the client that says nothing more of it.
-- One stands at a time, the soonest: it asks for the next.
function M.wakeIn(seconds)
    if not callable(BBB.ClientAfter) then return end
    local now = M.now()
    if M.wakeAt ~= nil and M.wakeAt > now and M.wakeAt <= now + seconds then return end
    M.wakeAt = now + seconds
    BBB.ClientAfter(seconds + 0.1, function()
        if M.flight ~= nil or M.ask("MerchantVisitNow") ~= nil then M.repaint() end
    end)
end

function M.repaint()
    for container in pairs(M.docks) do call(container, "RepaintSoon") end
end

-- The purchase in the air settles off what landed.
function M.observe()
    M.weigh()
    local flight = M.flight
    local result = flight ~= nil and M.landed() or nil
    if result == nil then return end
    -- What did not come by now is no order any more: the record takes nothing for it.
    if result ~= "cancelled" then
        for _, order in ipairs(flight.orders) do order.units = order.arrived end
    end
    M.land()
    flight.container.buyLine, flight.container.buySaid = nil, nil
    call(flight.container.buyPress, "Settle", result, result == "failed" and "not_made" or nil)
end

-- The kit's word on a press that ended. Its own "unknown" is let go: the bags are the truth here, and what
-- did not come is still on the list.
function M.outcome(container, ctx, result, code)
    if result == "unknown" then
        M.land()
        UI.ClearUnknownLatch(ctx.taskUid)
    elseif result == "failed" then
        -- The game's refusal ends the purchase, heard in the click or a moment after it.
        if code == "refused_by_client" then
            if M.flight ~= nil then M.ask("MerchantOrderBlocked", M.flight.orders[1]) end
            M.land()
            M.refuse(M.ask("MerchantVisitNow"))
        end
        container.buySaid = code == "not_made" and { uid = ctx.taskUid } or nil
    else
        return
    end
    container.buyLine = nil
    call(container, "RepaintSoon")
end

-- ── Several lines a press ───────────────────────────────────────────────────

-- Whether one press may take several lines: from the visit after one of two purchases or more has landed whole,
-- for exactly its total, in this installed game. Read once a visit, so that no press grows under the pointer.
function M.wide()
    local visit = M.ask("MerchantVisitNow")
    if M.wideAt ~= visit then
        local ok, build = pcall(function() return BBB.db.global.merchantWhole end)
        M.wideAt, M.isWide = visit, ok and type(build) == "number"
    end
    return M.isWide == true and BBB.MERCHANT_BUY_ALL_ENABLED == true
end

-- `build`: the client build that did it, for whoever reads the saved file, since any will do; nil takes the
-- leave back at once.
function M.keep(build)
    if build == nil then M.isWide = false end
    pcall(function() BBB.db.global.merchantWhole = build end)
end

-- What the last press of two purchases or more (`M.tried`) says of this game. All of it landed, with as much gone from
-- the purse as it cost, gives the leave. Some of it missing once it can come no more, and not a word of the game's why,
-- takes it back. It says nothing where another hand asked him for goods beside it, where a row was gone before its
-- turn, or where he closed before it was whole (`wholeAt`).
function M.weigh()
    local flight = M.tried
    if flight == nil then return end
    local _, out = M.came(flight)
    local open = flight.visit == M.ask("MerchantVisitNow")
    if out == nil and open then flight.wholeAt = flight.wholeAt or M.now() end
    if M.ask("MerchantClickAlone", flight.orders[1]) ~= true or flight.asked < flight.frozen.units
        or flight.wholeAt == nil and not open then
        M.tried = nil
    elseif out ~= nil then
        if M.ask("MerchantOrderDue", out) == true then return end
        M.tried = nil
        if not flight.orders[1].click.told then M.keep(nil) end
    elseif M.ask("MerchantPaidUp", flight.visit) == true then
        M.tried = nil
        M.keep(BBB.ClientBuild() or 0)
    elseif M.now() - flight.wholeAt > M.PAYS then
        M.tried = nil
    end
end

--- The visit's books have moved, the panel on screen or not (MerchantBooks.lua), or the purse after he closed.
function BBB:MerchantBuySettled() M.weigh() end

-- ── The words ───────────────────────────────────────────────────────────────

M.TEXT = {
    bags = function() return label("DESTROY_STOP_BAGS_FULL", "Your bags are full.") end,
    funds = function() return label("SHOP_FUNDS_SHORT_TITLE", "Not enough gold") end,
    blocked = function()
        return label("VENDOR_REFUSAL_ACTION_BLOCKED", "the game blocked this; buy it yourself and this list updates.")
    end,
    failed = function()
        return label("VENDOR_REFUSAL_CLIENT_REFUSED", "the game did not make that purchase.")
    end,
    pick = function() return label("SHOP_PICK_A_TASK", "Pick an item in the list to buy it.") end,
    silent = function() return nil end,
}
M.KEYS = { bags = "DESTROY_STOP_BAGS_FULL", funds = "SHOP_FUNDS_SHORT_TITLE",
    blocked = "VENDOR_REFUSAL_ACTION_BLOCKED", pick = "SHOP_PICK_A_TASK" }

--- What a row's hover says beside its item: what still needs it, the lists it stands on, and that he asks
--- more than the player's max price.
function BBB:MerchantBuyWhy(line, write)
    if line.words ~= nil then write:Text(line.words) end
    if line.over then write:Text(label("UI_DIFF_TITLE_CAP", "Over your max price")) end
    local lists = line.lists
    if lists == nil or #lists == 0 then return end
    write:Text(#lists == 1 and BBB.FormatLabel("MARKET_ON_LIST", "On your list: %s", BBB.SafeEcho(lists[1], 64))
        or BBB.FormatLabel("MARKET_ON_LISTS", "On %d of your lists", #lists))
end

-- ── The bar ─────────────────────────────────────────────────────────────────

function M.bar(container)
    if container.buyBar ~= nil then return container.buyBar end
    if not callable(UI.ActionBar) or not callable(UI.ConfirmButton) then return nil end
    local stack = container.stack
    local bar = UI.ActionBar(stack:Host(), { figureRow = true })
    if bar == nil then return nil end
    local press = UI.ConfirmButton(bar.slots.primary, {
        mechanism = "insecure-call", key = "UI_CONFIRM_BUY_NEXT", fallback = UI.ConfirmCaption("BUY_NEXT"),
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150, actionBar = bar, calls = { "BuyMerchantItem" },
        revalidate = M.revalidate,
        -- The click reads all it acts on again, so the age of the arm proves nothing more.
        freshnessFromRevalidate = true, drawSettle = true, quietWait = M.QUIET,
        stages = { { perform = commit, deadlineFn = function() return M.WATCH end } },
        stillWatching = function() return M.flight ~= nil and M.landed() == nil end,
        outcome = function(ctx, result, code) M.outcome(container, ctx, result, code) end,
        failureSentence = M.TEXT.failed,
    })
    if press == nil then return nil end
    container.buyBar, container.buyPress = bar, press
    press:SetCaptionWords(function() return M.words(container) end)
    bar:SetPrimaryFamily({ "BUY_NEXT" })
    bar:SetPrimary(press)
    stack:Add(bar, { measure = true, pin = "bottom" })
    call(bar, "OnHeight", function()
        if container.buyFlowing then return end
        container.buyFlowing = true
        call(container, "Fit")
        container.buyFlowing = nil
    end)
    if callable(press.HookScript) then
        pcall(press.HookScript, press, "OnLeave", function()
            if not container.buyHold then return end
            container.buyHold = nil
            call(container, "RepaintSoon")
        end)
    end
    return bar
end

-- What the press says, off the very lines its next click takes.
function M.words(container)
    local press = container.buyPress
    if call(press, "Phase") == "review" and call(container.buyBar.diffPanel, "Reason") == "price_changed" then
        return UI.ConfirmCaption("BUY_NEW_PRICE")
    end
    local ctx = call(press, "Context")
    local n = type(ctx) == "table" and #ctx.frozen.lines or 1
    return n > 1 and BBB.FormatLabel("VENDOR_DOCK_BUY_ALL_N", "Buy all (%d)", n) or UI.ConfirmCaption("BUY_NEXT")
end

-- Lights in the list the lines the press stands on (M.choose). One that the panel chose is marked (`buyMarked`) with no
-- click of the player's; several are no pick.
function M.marked(container, list, bags)
    local press = container.buyPress
    local stop = call(press, "Phase") == "review" and call(press, "Context") or nil
    local lines, picked = M.choose(container, list, bags,
        type(stop) == "table" and #stop.frozen.lines == 1 and stop.frozen.lines[1].itemId or nil)
    if picked then
        local id, held = lines[1].id, container.buyPicked
        if held == nil or held.id ~= id then
            container.buyPicked = { id = id, dearer = lines[1].dearer, over = lines[1].over }
        end
        -- A click on the line the panel marked before is a pick of it from now on.
        container.buyMarked = nil
        return lines
    end
    local ids = {}
    for i, line in ipairs(lines) do ids[i] = line.id end
    local one = #ids == 1 and ids[1] or nil
    local moved = container.selectedId ~= one
    container.selectedId, container.buyMarked = one, one
    call(container.list, "SetSelection", ids)
    if moved and one ~= nil then call(container.list, "RevealId", one) end
    -- A press for the one line the player picked never turns into one for all under a pointer that rests on it.
    if container.buyPicked ~= nil and #ids > 1 then container.buyHold = true end
    container.buyPicked = nil
    return lines
end

function M.standDown(container, why)
    local press = container.buyPress
    call(press, "Disarm")
    call(press, "SetUIEnabled", false)
    -- The kit writes a press's words as it arms or stops, not as it lets go.
    if call(press, "GetText") ~= M.words(container) then
        call(press, "SetCaptionWords", function() return M.words(container) end)
    end
    if why == nil then
        container.buyBar:SetState("idle")
        return
    end
    container.buyBar:SetState("disarmed", { titleResolver = why == "blocked" and UI.RefusedTitle or M.TEXT[why],
        becauseResolver = why == "blocked" and M.TEXT.blocked or M.TEXT.silent, tone = "muted" })
    call(press, "SetReason", M.KEYS[why], M.TEXT[why])
end

function M.countWords(line)
    if line.of ~= nil then return BBB.FormatLabel("VENDOR_DOCK_STACK_OF", "×%d of %d", line.qty, line.of) end
    return tostring(line.qty)
end

-- The bar's own line: the item, how many and what they cost, or what several cost, which the list has lit.
function M.figures(container, lines, total)
    local line = #lines == 1 and lines[1] or nil
    container.buyBar:SetContext({ item = line ~= nil and line.itemId or nil, total = total,
        qtyResolver = line ~= nil and function() return M.countWords(line) end or nil })
end

function M.draw(container, lines, list)
    local bar, press, line = container.buyBar, container.buyPress, lines[1]
    if line == nil then
        container.buyLine = nil
        bar:ClearContext()
        -- Only what the player has to pick is left.
        M.standDown(container, list[1] ~= nil and not list[1].dearer and "pick" or nil)
        return
    end
    local frozen = M.freeze(lines)
    if line.takes > 0 then
        M.figures(container, frozen.lines, frozen.total)
    else
        M.figures(container, { { itemId = line.itemId, qty = line.qty } }, line.vendorTotal)
    end
    local blocked = M.blockedAt ~= nil and M.blockedAt == M.ask("MerchantVisitNow")
    if blocked or line.takes < 1 then
        container.buyLine = nil
        M.standDown(container, blocked and "blocked" or line.bound == "funds" and "funds" or "bags")
        return
    end
    local sig = M.signature(frozen)
    local standing = container.buyLine
    local phase, ctx = call(press, "Phase"), call(press, "Context")
    local over = type(ctx) == "table" and ctx.frozen ~= nil and M.signature(ctx.frozen) == sig
    if phase == "review" and over then
        container.buyLine = { sig = sig, at = M.now() }
        return
    end
    if standing == nil or standing.sig ~= sig then
        -- Another purchase than the one shown: nothing armed over that one stands, and the press waits
        -- out the kit's dwell from here.
        standing = { sig = sig, at = M.now() }
        container.buyLine = standing
        call(press, "Disarm")
        phase = call(press, "Phase")
    end
    if not (phase == "armed" and over) then press:SetContext(M.context(container, frozen, standing.at)) end
    local said = container.buySaid
    if said ~= nil and said.uid == M.uid(frozen) and call(press, "Phase") == "armed" then
        bar:SetState("disarmed", { becauseResolver = M.TEXT.failed, failed = true })
    end
end

--- The bar at the foot of the merchant panel `container`: on the To buy tab (`on`) the lines lit in its
--- list and the press that buys them, on any other nothing. `rows` is the list on show, read here where it
--- is not given. A purchase in the air is settled first, whichever tab is up, and until it is nothing arms
--- its press again or lets it go. `container.buyHold` holds the press until the pointer has left it once.
function BBB:MerchantBuyPaint(container, on, rows)
    M.docks[container] = true
    M.observe()
    if not on then
        if container.buyBar ~= nil then
            if M.flight == nil then call(container.buyPress, "Disarm") end
            container.buyLine, container.buySaid, container.buyMarked, container.buyPicked = nil, nil, nil, nil
            call(container.buyBar, "Hide")
            -- A hidden bar keeps no figure of the list it stood over.
            container.buyBar:ClearContext()
            call(container.buyBar.contextTotal, "Clear")
        end
        return
    end
    if M.bar(container) == nil then return end
    call(container.buyBar, "Show")
    if M.flight ~= nil then
        M.figures(container, M.flight.frozen.lines, M.flight.frozen.total)
        return
    end
    rows = rows or (self:MerchantBuyRows())
    M.draw(container, M.marked(container, rows, (self:MerchantVisitNow() or {}).bags), rows)
    if container.buyHold then
        -- Where the press stands is known once the bar has its place.
        call(container, "Fit")
        if BBB.PlainValue((call(container.buyPress, "IsMouseOver"))) == false then container.buyHold = nil end
    end
    call(container.buyPress, "SetNotReady", container.buyHold == true)
end

--- The player's click on a line of the list that is lit already (UI.List's `keepsPick`): out of several it is
--- the one the press buys from now on, and a second click on it lights all of them again. Answers true: the list
--- itself changes nothing.
function BBB:MerchantBuyClicked(container, id)
    local picked = container.selectedId
    if picked == nil then
        call(container.list, "SetSelection", { id })
    elseif picked ~= container.buyMarked and M.wide() then
        call(container.list, "SetSelection", {})
    end
    return true
end

-- The player's own lists move with no event of the game's (Shop missing, a line written by hand): the
-- panel follows on its next frame.
if type(BBB.RegisterShoppingListsListener) == "function" then
    BBB:RegisterShoppingListsListener(function()
        if M.ask("MerchantVisitNow") ~= nil then M.repaint() end
    end)
end
