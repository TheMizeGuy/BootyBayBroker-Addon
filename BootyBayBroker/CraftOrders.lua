-- Retail only. Read the results of the player's search, including its current page and filters.
-- A result is either a group of orders for a recipe or a single order. Never request or claim one.
local _, BBB = ...
local plain = BBB.PlainValue
local page = {}
local MAX, MAX_COPPER = 9007199254740991, 10 ^ 12
local ALL, SOME, NONE = 0, 1, 2 -- CraftingOrderReagentsType
local CUSTOMER, CRAFTER = 1, 2 -- CraftingOrderReagentSource
local CREATED, CLAIMED = 2, 4 -- CraftingOrderState
local MODIFIED = 2 -- TradeskillSlotDataType.ModifiedReagent

local function get(object, key)
    if type(object) == "table" then return plain(object[key]) end
    return nil
end

local function read(object, key, ...)
    return plain(BBB.ClientCall(get(object, key), ...))
end

local function trade(key, ...)
    return read(plain(rawget(_G, "C_TradeSkillUI")), key, ...)
end

local function whole(value, least)
    if type(value) == "number" and value >= (least or 1) and value <= MAX and value == math.floor(value) then
        return value
    end
end

-- Only the visible list has the player's current results. A fresh search replaces its provider,
-- scrolling can extend it, and the order view replaces it with the one the player just opened.
local function current()
    if BBB:GetGameVersion() ~= "retail" or BBB.ClientInCombat() then return nil end
    local host = get(plain(rawget(_G, "ProfessionsFrame")), "OrdersPage")
    if not BBB.OnScreen(host) then return nil end
    local orderType = whole(get(host, "orderType"), 0)
    if not orderType or orderType > 3 then return nil end
    local view = get(host, "OrderView")
    if BBB.OnScreen(view) then
        local order = get(view, "order")
        if type(order) == "table" then return order, "detail", orderType end
        return nil
    end
    local browse = get(host, "BrowseFrame")
    local scroll = get(get(browse, "OrderList"), "ScrollBox")
    if not BBB.OnScreen(browse) or not BBB.OnScreen(scroll) then return nil end
    local provider = read(scroll, "GetDataProvider", scroll)
    local list = read(provider, "GetCollection", provider)
    if type(list) ~= "table" then return nil end
    local first = get(get(list, 1), "option")
    local mode = whole(get(first, "numAvailable")) and "groups" or "orders"
    return list, mode, orderType
end

local function clock()
    return whole(read(plain(rawget(_G, "C_CraftingOrders")), "GetCraftingOrderTime"))
end

-- No search callback belongs to us. Check identity on our own visible pane, without keeping the
-- client's orders (which also hold names and notes) alive.
local seen = setmetatable({}, { __mode = "v" })
local function changed(remember)
    local source, mode, orderType = current()
    local size = source and #source or 0
    local now = source and clock() or nil
    local bonus = mode == "detail" and get(source, "npcOrderRewards") or nil
    local done = mode == "detail" and get(source, "isFulfillable") or nil
    local moved = bonus ~= seen.bonus or done ~= seen.done or source ~= seen.source
        or mode ~= seen.mode or orderType ~= seen.orderType or size ~= seen.size
        or (now and seen.nextAt and now >= seen.nextAt) or (now ~= nil) ~= seen.clock
    if remember then
        seen.source, seen.mode, seen.orderType, seen.size = source, mode, orderType, size
        seen.bonus, seen.done = bonus, done
        seen.clock, seen.nextAt = now ~= nil, now and now + 60
        return source, mode, orderType, now
    end
    return moved
end
page.changed = changed

local function itemOrCurrency(reagent)
    local item = whole(get(reagent, "itemID"))
    local currency = whole(get(reagent, "currencyID"))
    if item and not currency then return item end
    if currency and not item then return -currency end
end

local function name(id)
    if id > 0 then return BBB:CraftReagentName({ itemId = id }) end
    local info = read(plain(rawget(_G, "C_CurrencyInfo")), "GetCurrencyInfo", -id)
    local text = get(info, "name")
    if type(text) == "string" and text ~= "" then return text end
    return BBB.LocaleLabel("CRAFT_ITEM_PENDING", "loading…")
end

-- Show the bonus itself. A bound item or Knowledge is never money earned.
local function rewards(order)
    local entries, result = get(order, "npcOrderRewards"), {}
    if type(entries) ~= "table" then return result end
    for i = 1, #entries do
        local entry = get(entries, i)
        local link, count = get(entry, "itemLink"), whole(get(entry, "count"))
        local item = type(link) == "string" and whole(tonumber(link:match("item:(%d+)"))) or nil
        local currency = whole(get(entry, "currencyType"))
        local id = item or currency and -currency
        if id and count then result[#result + 1] = { name = name(id), count = count } end
    end
    return result
end

-- Order slotIndex is the position in the schematic. dataSlotIndex, used in operation quotes,
-- is a different index. Several qualities can contribute to a single required quantity.
local function customer(order, slots, state)
    local entries = get(order, "reagents")
    if type(entries) ~= "table" then return nil end
    local given = {}
    for i = 1, #entries do
        local entry = get(entries, i)
        local source = whole(get(entry, "source"), 0)
        if source ~= CRAFTER then
            local index, info = whole(get(entry, "slotIndex")), get(entry, "reagentInfo")
            local id, count = itemOrCurrency(get(info, "reagent")), whole(get(info, "quantity"))
            if source ~= CUSTOMER or not index or not get(slots, index) or not id or not count then return nil end
            local parts = given[index] or {}
            parts[id] = (parts[id] or 0) + count
            given[index] = parts
        end
    end
    if state == SOME and not next(given) then return nil end
    return given
end

local function allocate(inputs, index, id, quantity)
    -- The customer and crafter can share a tier. Blizzard expects one allocation per tier.
    for _, input in ipairs(inputs) do
        if input.dataSlotIndex == index and itemOrCurrency(input.reagent) == id then
            input.quantity = input.quantity + quantity
            return
        end
    end
    local reagent = id > 0 and { itemID = id } or { currencyID = -id }
    inputs[#inputs + 1] = { reagent = reagent, dataSlotIndex = index, quantity = quantity }
end

local function slotChoices(slot, given, inputs)
    local required = get(slot, "required")
    local modified = get(slot, "dataSlotType") == MODIFIED
    local index = whole(get(slot, "dataSlotIndex"))
    if type(required) ~= "boolean" or (modified and not index) then return nil end
    if not required and not given then return {} end
    local choices = get(slot, "reagents")
    if type(choices) ~= "table" or #choices == 0 then return nil end
    local available, count = {}, 0
    for i = 1, #choices do
        local id = itemOrCurrency(get(choices, i))
        if not id then return nil end
        available[id] = true
    end
    for id, n in pairs(given or {}) do
        if not available[id] then return nil end
        count = count + n
        if modified then allocate(inputs, index, id, n) end
    end
    if not required then return {} end
    local base = whole(get(slot, "quantityRequired"))
    local variables, quantities = get(slot, "variableQuantities"), {}
    if type(variables) ~= "table" then return nil end
    for i = 1, #variables do
        local entry = get(variables, i)
        local id, n = itemOrCurrency(get(entry, "reagent")), whole(get(entry, "quantity"))
        if not id or not n then return nil end
        quantities[id] = n
    end
    local options = {}
    for i = 1, #choices do
        local id = itemOrCurrency(get(choices, i))
        local total = quantities[id] or base
        if not total then return nil end
        -- Variable slots take just one kind of material, even when qualities normally mix.
        if #variables == 0 or count == 0 or given[id] == count then
            if count > total then return nil end
            if count == total then return {} end
            options[#options + 1] = { id = id, count = total - count, index = modified and index or nil }
        end
    end
    if #options > 0 and get(slot, "orderSource") ~= CUSTOMER then return options end
end

-- Prefer the cheapest priced choice. When it misses the required quality try the strongest priced
-- reagents, and trust only a quality the game quotes with that exact allocation.
local function choice(options, memo, strongest)
    local best, bestQuality
    for _, option in ipairs(options) do
        local id = option.id
        local figure = id > 0 and BBB:CraftQuoteOnSale(id, memo) or nil
        local unit = figure and whole(figure.copper)
        if unit and unit <= MAX_COPPER / option.count then
            option.tier = #options > 1 and whole(trade("GetItemReagentQualityByItemInfo", id)) or nil
            local quality = strongest and option.tier or 0
            option.figure, option.cost = figure, unit * option.count
            if not best or quality > bestQuality or quality == bestQuality and option.cost < best.cost then
                best, bestQuality = option, quality
            end
        end
    end
    return best or options[1]
end

local function meets(row, inputs)
    if row.minimum <= 1 then return true end
    local info
    if row.recraft then
        info = trade("GetCraftingOperationInfoForOrder", row.spell, inputs, row.id, false)
    else
        info = trade("GetCraftingOperationInfo", row.spell, inputs, nil, false)
    end
    local quality = whole(get(info, "craftingQuality"))
    return quality and quality >= row.minimum
end

local function estimate(row, order, slots, supplied, memo, strongest)
    local inputs, parts, need, total = {}, {}, {}, 0
    for i = 1, #slots do
        local options = slotChoices(get(slots, i), supplied[i], inputs)
        if not options then return "unknown" end
        if #options > 0 then
            local part = choice(options, memo, strongest)
            if part.index then allocate(inputs, part.index, part.id, part.count) end
            if not part.cost or not total or total > MAX_COPPER - part.cost then
                total = nil
            else
                total = total + part.cost
            end
            if not need[part.id] then
                need[part.id] = { itemId = part.id, quantity = 0, figure = part.figure,
                    tier = part.tier, name = name(part.id) }
                parts[#parts + 1] = need[part.id]
            end
            local line = need[part.id]
            line.quantity = line.quantity + part.count
        end
    end
    if get(order, "reagentState") == ALL and #parts > 0 then return "unknown" end
    row.parts = parts
    if not total then return "price" end
    if not meets(row, inputs) then return "quality" end
    row.cost = total
end

local function materials(row, order, memo)
    local state = whole(get(order, "reagentState"), 0)
    if not state or state > NONE or not row.minimum or type(row.recraft) ~= "boolean" then return "unknown" end
    if state == ALL then
        row.cost = 0
        if row.minimum <= 1 then return end
    end
    local schematic = trade("GetRecipeSchematic", row.spell, row.recraft)
    local slots = get(schematic, "reagentSlotSchematics")
    if type(slots) ~= "table" or #slots == 0 then return "unknown" end
    local supplied = customer(order, slots, state)
    if not supplied then return "unknown" end
    local why = estimate(row, order, slots, supplied, memo, false)
    if why == "quality" and #row.parts > 0 then return estimate(row, order, slots, supplied, memo, true) end
    return why
end

local function entryAt(source, mode, i)
    if mode == "detail" then return source end
    return get(get(source, i), "option")
end

local function copper(order, key)
    local amount = whole(get(order, key), 0)
    if amount and amount <= MAX_COPPER then return amount end
end

-- Blizzard checks the recipe by spell and recrafting by order, even for a full supply.
local function recipeBlock(row)
    local learned = get(trade("GetRecipeInfo", row.spell), "learned")
    if learned ~= true then return learned == false and "unlearned" or "unknown" end
    if row.recraft then
        local allowed = read(plain(rawget(_G, "C_CraftingOrders")), "OrderCanBeRecrafted", row.id)
        if allowed ~= true then return allowed == false and "recraft" or "unknown" end
    end
end

local function result(order, mode, orderType, now, memo)
    local item, spell = whole(get(order, "itemID")), whole(get(order, "spellID"))
    if not item or not spell then return nil end
    if mode == "groups" then
        local count, ability = whole(get(order, "numAvailable")), whole(get(order, "skillLineAbilityID"))
        if not count or not ability then return nil end
        return { id = ability, itemId = item, spell = spell, group = count,
            tip = copper(order, "tipAmountMax"), average = copper(order, "tipAmountAvg") }
    end
    local id, expires = whole(get(order, "orderID")), whole(get(order, "expirationTime"))
    local state = get(order, "orderState")
    if not id or not now or not expires or expires <= now or orderType ~= get(order, "orderType") then return nil end
    if state ~= CREATED and not (mode == "detail" and state == CLAIMED) then return nil end
    if get(order, "isFulfillable") ~= false then return nil end
    local row = { id = id, itemId = item, spell = spell, expires = expires, left = expires - now,
        tip = copper(order, "tipAmount"), fee = copper(order, "consortiumCut"),
        minimum = whole(get(order, "minQuality"), 0), recraft = get(order, "isRecraft"),
        rewards = rewards(order), parts = {} }
    row.reason = recipeBlock(row) or materials(row, order, memo)
    if not row.tip or not row.fee or row.fee > row.tip then
        row.reason = "unknown"
    else
        row.net = row.tip - row.fee
        if not row.reason then row.profit = row.net - row.cost end
    end
    return row
end

function page.rows()
    local source, mode, orderType, now = changed(true)
    local rows, memo = {}, BBB:CraftQuoteMemo(BBB:CraftOverlayBasis(), nil, true)
    if source then
        for i = 1, mode == "detail" and 1 or #source do
            local row = result(entryAt(source, mode, i), mode, orderType, now, memo)
            if row then
                row.position, row.mode, row.orderType = i, mode, orderType
                if row.expires then
                    seen.nextAt = math.min(seen.nextAt, row.expires, now + row.left % 60 + 1)
                end
                rows[#rows + 1] = row
            end
        end
    end
    if memo.broken then
        for _, row in ipairs(rows) do
            if row.parts and #row.parts > 0 then
                row.cost, row.profit, row.reason = nil, nil, "price"
                for _, part in ipairs(row.parts) do part.figure = nil end
            end
        end
    end
    return rows, mode, orderType
end

-- A press still belongs to this exact order, with the same supplied materials and quoted choices.
local function again(row)
    local source, mode, orderType = current()
    if not source or mode ~= row.mode or orderType ~= row.orderType then return nil end
    local entry = entryAt(source, mode, row.position)
    local memo = BBB:CraftQuoteMemo(BBB:CraftOverlayBasis(), nil, true)
    local fresh = result(entry, mode, orderType, clock(), memo)
    if memo.broken then return nil end
    if not fresh or fresh.id ~= row.id or fresh.spell ~= row.spell or fresh.itemId ~= row.itemId then return nil end
    return fresh
end

function page.back(row)
    if again(row) then return BBB:HideUIWindow() end
    return false
end

function page.missing(part, carried)
    local id = part.itemId
    if id <= 0 or not carried or not carried.readable then return nil end
    local have = BBB:CraftMaterialCount("i:" .. id, carried.byId[id])
    return math.max(0, part.quantity - math.max(0, have - (carried.heldById[id] or 0)))
end

local function shortfall(row, carried)
    local lines = {}
    if not row or row.group or row.reason or not carried or not carried.readable then return lines end
    for _, part in ipairs(row.parts) do
        local id = part.itemId
        if part.figure and part.figure.basis ~= "vendor" and id > 0 then
            local short = page.missing(part, carried)
            if short > 0 then lines[#lines + 1] = { itemId = id, short = short } end
        end
    end
    return lines
end
page.shortfall = shortfall

function page.shop(row)
    local fresh = again(row)
    if not fresh or fresh.reason or fresh.group or row.reason or fresh.tip ~= row.tip or fresh.fee ~= row.fee
        or fresh.cost ~= row.cost or #fresh.parts ~= #row.parts then return nil end
    for i, part in ipairs(fresh.parts) do
        local prior = row.parts[i]
        if prior.itemId ~= part.itemId or prior.quantity ~= part.quantity then return nil end
    end
    local lines = shortfall(fresh, BBB:CraftCarried())
    if #lines == 0 then return nil end
    local listId, _, why = BBB:CraftShopShortfall(lines)
    return listId, lines, why
end

local pane = rawget(BBB, "_ordersPane")
BBB._ordersPane = nil
if type(pane) == "table" and type(BBB.RegisterCraftingPane) == "function" and BBB:RegisterCraftingPane(pane) then
    pane.bind(page)
end
