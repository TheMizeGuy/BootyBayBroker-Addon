-- MerchantBuy.lua — what this character still needs of the open merchant's goods, and the press that buys
-- it: the To buy tab of the merchant panel, which VendorHistory.lua builds, fills and paints (Retail and
-- WoW Forever). One press buys one material, all its lots inside the click, after every figure on screen
-- is read again; no timer and no event buys anything. What landed is read off the visit's own record
-- (MerchantBooks.lua), and the next press waits for it.
local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI
local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

local ceil, floor, max, min, huge = math.ceil, math.floor, math.max, math.min, math.huge

-- The press's own switch, in the stored idiom so AppData.lua can turn it off; the merchant purchase's
-- shared ones (Actions.lua's "vendor_buy") shut it too.
if BBB.MERCHANT_BUY_ENABLED == nil then BBB.MERCHANT_BUY_ENABLED = true end

local M = {
    FAMILY = "vendor_buy", UID = "local:merchant_buy:",
    -- How long the press shows the wait before its bar names it, and the longest it waits for goods that
    -- keep coming, in seconds.
    QUIET = 1, LONGEST = 60,
    -- The most purchases one click makes.
    CALLS = 40,
    -- The price of one purchase from which the game's own window asks before it buys, where the client
    -- does not name it.
    ASKS_FROM = 1500000,
    -- The game's own texts for a purchase it refuses, without those a repair, a buyback or a click on
    -- something far away brings too: a wait too long costs seconds, one too short buys twice.
    REFUSALS = { "ERR_VENDOR_SOLD_OUT", "ERR_INV_FULL", "ERR_INTERNAL_BAG_ERROR", "ERR_ITEM_MAX_COUNT",
        "ERR_CANT_BUY_QUANTITY", "ERR_VENDOR_HATES_YOU" },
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
-- written, and what a press of ours wrote (`counted`, M.countedLists') as far as something still lacks it.
function M.stillWanted(itemId, asked, counted)
    local ours, spare, apart = 0, 0, true
    for _, line in ipairs(asked.pressed) do
        local kind = counted[line.list:lower()]
        if kind ~= nil then
            ours, spare, apart = ours + line.units, spare + line.spare, apart and kind ~= "route"
        end
    end
    if ours < 1 then return asked.units end
    local need, held = M.ask("NeedAndHeld", itemId, apart)
    local lacking = (tonumber(need) or 0) > 0 and held ~= nil and max(0, need + spare - held) or 0
    return asked.units - ours + min(ours, lacking)
end

-- What is still to buy of each of his goods, `{ [itemId] = { count, words, lists, over } }`: what the craft
-- queue, the quests and the crates lack, or what the open lines of the player's own lists leave to him
-- at `asks` (copper for one) where that is more. A held route is in neither count: its goods stand on
-- the list its own Shop missing wrote, so before that press it asks for its recipes alone here. What a press
-- of ours bought at the merchant before this one and is still on its way is not to buy again. `over`: he asks
-- more than the max price the player typed, and no other line leaves him any.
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

-- The units of an item the bags still take: its part-full stacks, then the free slots of each bag that
-- takes it.
function M.roomFor(bags, itemId, stack)
    local units, held = 0, bags.byKey["i:" .. itemId]
    for _, slot in ipairs(held ~= nil and held.slots or {}) do units = units + max(0, stack - slot.count) end
    local free = type(_G.C_Container) == "table" and _G.C_Container.GetContainerNumFreeSlots or nil
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        local slots = M.whole(M.client(free, bag), 0) or 0
        if slots > 0 and BBB.MoveBagTakes(bag, itemId) then units = units + slots * stack end
    end
    return units
end

-- How many lots of `row` one press buys of `want`: whole lots that cover it, as far as his stock, the
-- purse, the bags and one click's purchases go; and which of them holds it back, nil for none.
function M.lots(row, want, bags)
    local lots, bound = ceil(want / row.lot), nil
    local function hold(most, why)
        if most < lots then lots, bound = max(0, floor(most)), why end
    end
    -- Fewer left than one lot holds is a count of lots, not of units.
    if row.stock then hold(row.stock < row.lot and row.stock or row.stock / row.lot, "stock") end
    hold((M.purse() or 0) / row.price, "funds")
    local stack = M.whole(M.item("GetItemMaxStackSizeByID", row.itemId), 1) or M.perCall(row.index)
    hold(M.roomFor(bags, row.itemId, stack) / row.lot, "bags")
    hold(M.CALLS * (row.lot > 1 and 1 or M.perCall(row.index)), "calls")
    return lots, bound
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
-- player's max price (`over`); and `byHand`, the game's own window would ask before it buys one.
function M.line(row, need, bags)
    local lots, bound = M.lots(row, need.count, bags)
    local drawn = lots > 0 and lots or ceil(need.count / row.lot)
    local takes, qty = lots * row.lot, drawn * row.lot
    local line = { id = "m:" .. row.itemId, rule = "buy", itemId = row.itemId, index = row.index,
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

-- His goods a press can buy: for gold alone, to this character, the plain item, and some left. The
-- cheaper of two rows of one item.
function M.goods(rows)
    local out = {}
    for _, row in ipairs(rows) do
        if row.sold and not row.extended and row.price > 0 and row.version == nil
            and row.stock ~= false and row.stock ~= 0 then
            local held = out[row.itemId]
            if held == nil or row.price / row.lot < held.price / held.lot then out[row.itemId] = row end
        end
    end
    return out
end

-- The list over `rows` and `bags`, in his own order: what Buy next takes, then what it leaves to the
-- player's own pick, then what is dearer here. `only`: one item's line alone.
function M.build(rows, bags, only)
    local goods, asks = M.goods(rows), {}
    for id, row in pairs(goods) do
        if only == nil or only == id then asks[id] = row.price / row.lot end
    end
    if next(asks) == nil then return {} end
    local needs, out, picked, last = M.needs(asks), {}, {}, {}
    for _, row in ipairs(rows) do
        local need = goods[row.itemId] == row and needs[row.itemId] or nil
        if need ~= nil then
            local line = M.line(row, need, bags)
            local list = line.dearer and last or line.byHand and picked or out
            list[#list + 1] = line
        end
    end
    for _, list in ipairs({ picked, last }) do
        for _, line in ipairs(list) do out[#out + 1] = line end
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

-- What the bar shows and the press buys, frozen off its line.
function M.freeze(line)
    return { itemId = line.itemId, qty = line.takes, lot = line.lot, price = line.price,
        total = line.vendorTotal, index = line.index, of = line.of, dearer = line.dearer == true, over = line.over == true }
end

function M.signature(frozen)
    return table.concat({ frozen.itemId, frozen.qty, frozen.lot, frozen.price, tostring(frozen.dearer),
        tostring(frozen.over) }, "|")
end

function M.context(container, frozen, at)
    return { taskUid = M.UID .. frozen.itemId, container = container, frozen = frozen, asOf = at, shownAt = at }
end

-- Where he lists the item now, at the price and in the lots of `frozen`: his rows are numbered anew
-- whenever his list moves.
function M.indexOf(frozen)
    for _, row in ipairs(M.ask("MerchantRows") or {}) do
        if row.itemId == frozen.itemId and row.price == frozen.price and row.lot == frozen.lot
            and row.sold and not row.extended then
            return row.index
        end
    end
    return nil
end

function M.moneyField(key, was, now) return { key = key, was = was, now = now, kind = "money" } end

-- Inside the click: his list, the purse, the bags and the need read again. Anything but the line on
-- screen stops the press over the difference, and the next one acts at what that shows.
function M.revalidate(ctx)
    local frozen = type(ctx) == "table" and ctx.frozen or nil
    if frozen == nil or M.flight ~= nil then return false, { reason = "revalidation_raised", fields = {} } end
    M.ask("VendorVisitSettle")
    local visit = M.ask("MerchantVisitNow")
    local line = nil
    if visit ~= nil and M.on() then line = M.build(M.ask("MerchantRows") or {}, visit.bags, frozen.itemId)[1] end
    local now = line ~= nil and M.freeze(line) or nil
    if now ~= nil and M.signature(now) == M.signature(frozen) then
        frozen.index = now.index
        return true
    end
    if now ~= nil and now.qty < 1 and line.bound == "funds" then
        return false, { reason = "funds_short", context = ctx,
            fields = { M.moneyField("funds", now.price, M.purse() or 0) } }
    end
    local fields, qty = {}, now ~= nil and now.qty or 0
    local repriced = now ~= nil and (now.price ~= frozen.price or now.lot ~= frozen.lot)
    if repriced and now.lot == 1 and frozen.lot == 1 then
        fields[1] = M.moneyField("unitPrice", frozen.price, now.price)
    end
    if qty ~= frozen.qty then fields[#fields + 1] = { key = "qty", was = frozen.qty, now = qty, kind = "count" } end
    if qty > 0 then fields[#fields + 1] = M.moneyField("totalPrice", frozen.total, now.total) end
    return false, { reason = repriced and "price_changed" or "qty_changed", fields = fields,
        context = qty > 0 and M.context(ctx.container, now, M.now()) or ctx }
end

-- THE ONE PLACE A PURCHASE IS MADE, run by nothing but the press it is handed to (M.bar), in its click: all
-- the units on screen, one call after another. A piece is asked for by the count, up to what one purchase
-- brings; a lot of several by one call with no count, which buys one lot as he lists it. The visit's record
-- counts the goods against the order. Answers whether any call was made, and why where none was.
local function commit(ctx)
    local frozen, buy, visit = ctx.frozen, _G.BuyMerchantItem, M.ask("MerchantVisitNow")
    local index = frozen.index
    local order = callable(buy) and index ~= nil and M.ask("MerchantOrdered", frozen.itemId, frozen.qty) or nil
    if order == nil then return false, "not_made" end
    M.ask("VendorHearErrors", function(words) M.refused(order, words) end)
    local left, blocked = frozen.qty, nil
    while left > 0 and index ~= nil and blocked == nil do
        local units = frozen.lot > 1 and frozen.lot or min(left, M.perCall(index))
        local token = ActionKit.armCall(BBB, nil, "BuyMerchantItem")
        local made
        if frozen.lot > 1 then made = pcall(buy, index) else made = pcall(buy, index, units) end
        blocked = ActionKit.refusalVerdict(BBB, token)
        M.ask("DisarmWorkflowAction", token)
        if not made then break end
        if blocked == nil then
            left = left - units
            if left > 0 then index = M.indexOf(frozen) end
        end
    end
    order.units = frozen.qty - left
    -- The game's refusal of the addon's purchase lasts the visit it was met at.
    if blocked ~= nil then M.blockedAt = visit end
    if order.units < 1 then
        M.land()
        return false, blocked ~= nil and "refused_by_client" or "not_made"
    end
    M.flight = { order = order, container = ctx.container, frozen = frozen, visit = visit }
    M.landed()
    return true
end

-- No purchase is in the air any more.
function M.land()
    M.flight = nil
    M.ask("VendorHearErrors", nil)
end

-- The game said something in red while `order` is in the air. Only its word on a purchase ends the wait early:
-- goods still on their way after another one would be bought twice.
function M.refused(order, words)
    if type(words) ~= "string" or words == "" then return end
    for _, name in ipairs(M.REFUSALS) do
        if BBB.PlainValue(rawget(_G, name)) == words then
            order.refusedAt = M.now()
            M.repaint()
            return
        end
    end
end

-- How the last purchase ended, or nil while it may still land (BBB:MerchantOrderDue): whole, or as much of
-- it as came, or not at all; "cancelled" once he closed, which leaves it to the record. Goods that trail on
-- a slow realm are never taken for missing.
function M.landed()
    local order = M.flight.order
    if order.arrived >= order.units then return "confirmed" end
    if M.flight.visit ~= M.ask("MerchantVisitNow") then return "cancelled" end
    local due, seconds = M.ask("MerchantOrderDue", order)
    if not due then return order.arrived > 0 and "confirmed" or "failed" end
    M.wakeIn(seconds)
    return nil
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
    local flight = M.flight
    local result = flight ~= nil and M.landed() or nil
    if result == nil then return end
    -- What did not come by now is no order any more: the record takes nothing for it.
    if result ~= "cancelled" then flight.order.units = flight.order.arrived end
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
            if M.flight ~= nil then M.flight.order.refusedAt = M.now() end
            M.land()
            M.blockedAt = M.ask("MerchantVisitNow")
        end
        container.buySaid = code == "not_made" and { uid = ctx.taskUid } or nil
    else
        return
    end
    container.buyLine = nil
    call(container, "RepaintSoon")
end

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
        mechanism = "insecure-call", caption = "BUY_NEXT", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        actionBar = bar, calls = { "BuyMerchantItem" },
        revalidate = M.revalidate,
        -- The click reads all it acts on again, so the age of the arm proves nothing more.
        freshnessFromRevalidate = true, drawSettle = true, quietWait = M.QUIET,
        stages = { { perform = commit, deadlineFn = function() return M.LONGEST end } },
        outcome = function(ctx, result, code) M.outcome(container, ctx, result, code) end,
        failureSentence = M.TEXT.failed,
    })
    if press == nil then return nil end
    container.buyBar, container.buyPress = bar, press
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

-- The line the bar stands on: the one the player picked, else the first Buy next can buy whole, so that a
-- large one never takes the gold and the room of those after it, else the first it can buy a part of or
-- would were there gold and room. That one is marked in the list (`buyMarked`) with no click of theirs.
function M.marked(container, list)
    local whole, part, any, own = nil, nil, nil, container.selectedId ~= container.buyMarked
    for _, line in ipairs(list) do
        if own and line.id == container.selectedId then return line end
        if not line.dearer and not line.byHand then
            any = any or line
            if line.takes > 0 then part = part or line end
            if line.takes > 0 and line.of == nil then whole = whole or line end
        end
    end
    local first = whole or part or any
    local id = first ~= nil and first.id or nil
    if container.selectedId ~= id then
        container.selectedId, container.buyMarked = id, id
        call(container.list, "SetSelection", id ~= nil and { id } or {})
        if id ~= nil then call(container.list, "RevealId", id) end
    end
    return first
end

function M.standDown(container, why)
    local press = container.buyPress
    call(press, "Disarm")
    call(press, "SetUIEnabled", false)
    if why == nil then
        container.buyBar:SetState("idle")
        return
    end
    container.buyBar:SetState("disarmed", { titleResolver = why == "blocked" and UI.RefusedTitle or M.TEXT[why],
        becauseResolver = why == "blocked" and M.TEXT.blocked or M.TEXT.silent, tone = "muted" })
    call(press, "SetReason", M.KEYS[why], M.TEXT[why])
end

function M.countWords(frozen)
    if frozen.of ~= nil then return BBB.FormatLabel("VENDOR_DOCK_STACK_OF", "×%d of %d", frozen.qty, frozen.of) end
    return tostring(frozen.qty)
end

-- The bar's own line: the item, how many and what they cost.
function M.figures(container, shown)
    container.buyBar:SetContext({ item = shown.itemId, total = shown.total,
        qtyResolver = function() return M.countWords(shown) end })
end

function M.draw(container, line, list)
    local bar, press = container.buyBar, container.buyPress
    if line == nil then
        container.buyLine = nil
        bar:ClearContext()
        -- Only what the player has to pick is left.
        M.standDown(container, list[1] ~= nil and not list[1].dearer and "pick" or nil)
        return
    end
    local frozen = M.freeze(line)
    M.figures(container, line.takes > 0 and frozen
        or { itemId = line.itemId, qty = line.qty, total = line.vendorTotal })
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
    if said ~= nil and said.uid == M.UID .. frozen.itemId and call(press, "Phase") == "armed" then
        bar:SetState("disarmed", { becauseResolver = M.TEXT.failed, failed = true })
    end
end

--- The bar at the foot of the merchant panel `container`: on the To buy tab (`on`) the line marked in its
--- list and the press that buys it, on any other nothing. `rows` is the list on show, read here where it
--- is not given. A purchase in the air is settled first, whichever tab is up, and until it is nothing arms
--- its press again or lets it go. `container.buyHold` holds the press until the pointer has left it once.
function BBB:MerchantBuyPaint(container, on, rows)
    M.docks[container] = true
    M.observe()
    if not on then
        if container.buyBar ~= nil then
            if M.flight == nil then call(container.buyPress, "Disarm") end
            container.buyLine, container.buySaid, container.buyMarked = nil, nil, nil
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
        M.figures(container, M.flight.frozen)
        return
    end
    rows = rows or (self:MerchantBuyRows())
    M.draw(container, M.marked(container, rows), rows)
    if container.buyHold then
        -- Where the press stands is known once the bar has its place.
        call(container, "Fit")
        if BBB.PlainValue((call(container.buyPress, "IsMouseOver"))) == false then container.buyHold = nil end
    end
    call(container.buyPress, "SetNotReady", container.buyHold == true)
end

-- The player's own lists move with no event of the game's (Shop missing, a line written by hand): the
-- panel follows on its next frame.
if type(BBB.RegisterShoppingListsListener) == "function" then
    BBB:RegisterShoppingListsListener(function()
        if M.ask("MerchantVisitNow") ~= nil then M.repaint() end
    end)
end
