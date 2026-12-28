-- A salvage may open an Item window, give crafted results, or do both.
local _, BBB = ...
local S = {}
BBB.RetailSalvage = S

local plain, call = BBB.PlainValue, BBB.ClientCall
local MAX_ID, SECONDS = 2147483647, 10
local frame, hooked, generation, floor, cast, batch
local claimed = {}

-- SkillLineAbility.SkillupSkillLineID for the profession window's salvage recipes.
local methods = { [13262] = "disenchant", [51005] = "milling", [31252] = "prospecting" }
local recipes, lines = {}, {}
local function register(family, entries)
    for id, line in pairs(entries) do
        methods[id], lines[id] = family, line
        recipes[#recipes + 1] = id
    end
end
register("milling", {
    [382994] = 2514, [382991] = 2513, [382990] = 2512, [382989] = 2511, [382988] = 2510,
    [382987] = 2509, [382986] = 2508, [382984] = 2507, [382982] = 2756, [382981] = 2828,
    [444181] = 2878, [1269575] = 2913,
})
register("prospecting", {
    [382995] = 2524, [382980] = 2523, [382979] = 2522, [382978] = 2521, [382977] = 2520,
    [382975] = 2518, [382973] = 2517, [325248] = 2757, [374627] = 2829, [434018] = 2879,
    [1231127] = 2914,
})
table.sort(recipes)

function S.classify(spell)
    return methods[spell], lines[spell]
end

local function integer(v, minimum, maximum)
    v = plain(v)
    if type(v) == "number" and v >= minimum and v <= maximum and v == math.floor(v) then return v end
    return nil
end

local function read(ns, name, ...)
    local api = plain(rawget(_G, ns))
    if type(api) == "table" then return plain(call(api[name], ...)) end
    return nil
end

local function clock()
    local t = plain(call(rawget(_G, "GetTime")))
    if type(t) == "number" and t >= 0 and t < math.huge then return t end
    return nil
end

local function active()
    if not floor then return false end
    if not BBB.RetailSightingsArmed or call(BBB.RetailSightingsArmed, BBB) == true then return true end
    cast, batch, claimed = nil, nil, {}
    return false
end

local function at()
    return integer(call(rawget(_G, "GetServerTime")), floor + 1, 4294967295)
end

local function itemGuid(value)
    value = plain(value)
    if type(value) == "string" and #value <= 128 and value:match("^Item%-.+") then return value end
end

local function linkId(link)
    if type(link) == "string" and #link <= 2048 then
        return tonumber(link:match("^item:(%d+)") or link:match("|Hitem:(%d+)"))
    end
end

-- A slot may already hold a replacement by the time the loot window is read.
function S.itemByGuid(value)
    local guid = itemGuid(value)
    if not guid then return nil end
    local id = integer(read("C_Item", "GetItemIDByGUID", guid), 1, MAX_ID)
    local link = read("C_Item", "GetItemLinkByGUID", guid)
    local loc = read("C_Item", "GetItemLocation", guid)
    if type(loc) == "table" and read("C_Item", "GetItemGUID", loc) == guid then
        local held = integer(read("C_Item", "GetItemID", loc), 1, MAX_ID)
        if id and held and id ~= held then return nil end
        id = id or held
        link = link or read("C_Item", "GetItemLink", loc)
    end
    local linked = integer(linkId(link), 1, MAX_ID)
    if id and linked and linked ~= id then return nil end
    return id or linked, linked and link or nil
end

local function expansion(id)
    local api = plain(rawget(_G, "C_Item"))
    if type(api) ~= "table" then return nil end
    local ok, _, _, _, _, _, _, _, _, _, _, _, _, _, _, value = BBB.ClientCallAll(api.GetItemInfo, id)
    if ok then return integer(value, 0, 255) end
end

-- An item's quality rank, 0 for one without ranks, nil when the client could not say.
function S.grade(id)
    local api = plain(rawget(_G, "C_TradeSkillUI"))
    if type(api) ~= "table" then return nil end
    local ok, tier = BBB.ClientCallAll(api.GetItemReagentQualityByItemInfo, id)
    if ok and type(tier) ~= "nil" then return integer(tier, 0, 5) end
    local answered, info = BBB.ClientCallAll(api.GetItemReagentQualityInfo, id)
    if answered and type(info) ~= "nil" then
        info = plain(info)
        if type(info) == "table" then return integer(info.quality, 0, 5) end
    elseif ok and answered and read("C_Item", "IsItemDataCachedByID", id) == true then
        -- Both grade lookups returned nil for a loaded item.
        return 0
    end
    return nil
end

local function source(c, id, link)
    local row = c.row
    row.sourceId, row.expansion = id, expansion(id)
    if row.method == "disenchant" then
        row.inputQuantity = 1
        local key = call(BBB.RetailVariantKey, link)
        if key and key:match("^g:") and BBB.RetailVariantItemId(key) == id then
            row.inputVariantKey, row.inputQualityTier = key, 0
        end
    else
        row.inputQualityTier = S.grade(id)
    end
end

local function start(spell, t)
    local row = { spell = spell, method = methods[spell] }
    if BBB.RetailProfessionContext then
        row.skillLineId, row.skill, row.toolId = BBB.RetailProfessionContext(spell, row.method)
    end
    return { row = row, time = t }
end

-- Require a complete bag reading. Every gained stack must have a result, and the
-- only loss must be exactly the cost of this cast on the selected stack.
local function bags()
    local containers, counts, walked = BBB.Containers, {}, 0
    local api = containers.readApi()
    if not api or not api.modern then return nil end
    for _, bag in ipairs(containers.carriedBags()) do
        local slots = containers.sizeOf(bag)
        if not slots or slots + walked > 4096 then return nil end
        walked = walked + slots
        for slot = 1, slots do
            local ok, data = pcall(api.info, bag, slot)
            if not ok then return nil end
            if type(data) ~= "nil" then
                data = plain(data)
                if type(data) ~= "table" then return nil end
                local id, qty = integer(data.itemID, 1, MAX_ID), integer(data.stackCount, 1, MAX_ID)
                if not id or not qty then return nil end
                counts[id] = (counts[id] or 0) + qty
            end
        end
    end
    return counts
end

local function empty(value)
    if type(value) == "nil" then return true end
    value = plain(value)
    return type(value) == "table" and type(next(value)) == "nil"
end

-- Regular required reagents need not appear in CraftSalvage's modified reagent list.
local function noOtherInputs(slots)
    slots = plain(slots)
    if type(slots) ~= "table" then return false end
    local count = 0
    for _, slot in pairs(slots) do
        count = count + 1
        slot = plain(slot)
        if count > 32 or type(slot) ~= "table" or plain(slot.required) ~= false then return false end
    end
    return true
end

-- The game's salvage slot and cast limit both use quantityMax as the cost.
local function salvageCost(spell)
    local sheet = read("C_TradeSkillUI", "GetRecipeSchematic", spell, false)
    if type(sheet) ~= "table" or plain(sheet.recipeID) ~= spell or plain(sheet.recipeType) ~= 2
        or (type(sheet.isRecraft) ~= "nil" and plain(sheet.isRecraft) ~= false)
        or not noOtherInputs(sheet.reagentSlotSchematics) then return nil end
    return integer(sheet.quantityMax, 1, 1000)
end

local function disenchantKnown()
    local book = plain(rawget(_G, "C_SpellBook"))
    if type(book) ~= "table" then return false end
    if type(book.IsSpellInSpellBook) == "function" then
        local enum = plain(rawget(_G, "Enum"))
        local banks = type(enum) == "table" and plain(enum.SpellBookSpellBank)
        local player = type(banks) == "table" and integer(banks.Player, 0, 255)
        return player and plain(call(book.IsSpellInSpellBook, 13262, player, false)) == true
    end
    return plain(call(book.IsSpellKnown, 13262)) == true
end

local function ownBook(api)
    for _, name in ipairs({ "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember",
        "IsNPCCrafting", "IsDataSourceChanging" }) do
        if api[name] ~= nil and plain(call(api[name])) ~= false then return false end
    end
    return not (BBB.CraftForeignWindow and BBB:CraftForeignWindow())
end

local function inputsFor(spell)
    local ids = read("C_TradeSkillUI", "GetSalvagableItemIDs", spell)
    if type(ids) ~= "table" then return nil end
    local inputs, n, last = {}, 0, 0
    for index, value in pairs(ids) do
        local id = integer(value, 1, MAX_ID)
        local pos = integer(index, 1, 4096)
        if not pos or not id or id == 82800 then return nil end
        inputs[id], n, last = true, n + 1, math.max(last, pos)
    end
    if n == last then return inputs end
end

local function addRecipe(list, spell)
    local info = read("C_TradeSkillUI", "GetRecipeInfo", spell)
    if type(info) ~= "table" or plain(info.learned) == false then return end
    local inputs = inputsFor(spell)
    if not inputs then list.unread = true return end
    if not next(inputs) then return end
    local cost = salvageCost(spell)
    if not cost or plain(info.recipeID) ~= spell or plain(info.learned) ~= true
        or (type(info.isSalvageRecipe) ~= "nil" and plain(info.isSalvageRecipe) ~= true)
        or (type(info.disabled) ~= "nil" and plain(info.disabled) ~= false)
        or (type(info.isRecraft) ~= "nil" and plain(info.isRecraft) ~= false)
        or (type(info.isDummyRecipe) ~= "nil" and plain(info.isDummyRecipe) ~= false) then
        if list.unread ~= true then
            list.unread = list.unread or {}
            for id in pairs(inputs) do list.unread[id] = true end
        end
        return
    end
    local name = plain(info.name)
    list[#list + 1] = { method = methods[spell] == "milling" and "mill" or "prospect",
        spellId = spell, minStack = cost, inputs = inputs, name = type(name) == "string" and name or nil }
end

-- One snapshot per walk. A new walk after learning a recipe needs no capture or saved state.
function BBB:RetailDestroyRecipes(modernOnly)
    local list = {}
    if not modernOnly and disenchantKnown() then
        list[1] = { method = "disenchant", spellId = 13262, minStack = 1 }
    end
    local api = plain(rawget(_G, "C_TradeSkillUI"))
    if type(api) ~= "table" or type(api.GetRecipeInfo) ~= "function" then return list end
    if not ownBook(api) then list.unread = true return list end
    for _, spell in ipairs(recipes) do addRecipe(list, spell) end
    return list
end

local function heldStack(row)
    if type(row) ~= "table" then return end
    local bag, slot = integer(row.bag, 0, 255), integer(row.slot, 1, 4096)
    local id, link, guid = integer(row.itemId, 1, MAX_ID), plain(row.link), plain(row.guid)
    local count = integer(row.count, 1, MAX_ID)
    if not bag or not slot or not id or id == 82800 or not count or linkId(link) ~= id
        or type(guid) ~= "string" or guid == "" then return end
    local carried = false
    for _, current in ipairs(BBB.Containers.carriedBags()) do
        if current == bag then carried = true break end
    end
    if not carried then return end
    local stack = read("C_Container", "GetContainerItemInfo", bag, slot)
    if type(stack) ~= "table" or plain(stack.itemID) ~= id or plain(stack.hyperlink) ~= link
        or plain(stack.stackCount) ~= count then return end
    local api = plain(rawget(_G, "ItemLocation"))
    local loc = type(api) == "table" and plain(call(api.CreateFromBagAndSlot, api, bag, slot))
    if type(loc) == "table" and read("C_Item", "GetItemGUID", loc) == guid then return id end
end

local function isGear(id)
    local api = plain(rawget(_G, "C_Item"))
    if type(api) ~= "table" then return false end
    local ok, held, _, _, _, _, class = BBB.ClientCallAll(api.GetItemInfoInstant, id)
    class = plain(class)
    return ok and plain(held) == id and (class == 2 or class == 4)
end

-- A short stack still has a recipe. A second eligible recipe is never settled by price.
function BBB:RetailDestroyRecipe(row, list)
    local id = heldStack(row)
    if not id then return nil, "unread" end
    list = list or self:RetailDestroyRecipes()
    local recipe
    for _, entry in ipairs(list) do
        if (entry.inputs and entry.inputs[id]) or (entry.spellId == 13262 and isGear(id)) then
            if recipe then return nil, "ambiguous" end
            recipe = entry
        end
    end
    if not (recipe and recipe.spellId == 13262) and list.unread
        and (list.unread == true or list.unread[id]) then return nil, "unread" end
    if not recipe then return nil, "absent" end
    if (row.method ~= nil and row.method ~= recipe.method)
        or (row.spellId ~= nil and row.spellId ~= recipe.spellId)
        or (row.minStack ~= nil and row.minStack ~= recipe.minStack) then return nil, "unread" end
    return recipe
end

function BBB:RetailDestroyInput(row, list)
    local recipe = self:RetailDestroyRecipe(row, list)
    if not recipe or row.count < recipe.minStack then return nil end
    local spell = recipe.spellId
    if spell == 13262 then
        if row.count ~= 1 or not disenchantKnown() then return nil end
    elseif list then
        local api, current = plain(rawget(_G, "C_TradeSkillUI")), {}
        if not lines[spell] or type(api) ~= "table" or not ownBook(api) then return nil end
        addRecipe(current, spell)
        local now = current[1]
        if not now or not now.inputs[row.itemId] or now.minStack ~= recipe.minStack
            or now.method ~= recipe.method then return nil end
    end
    local input = { method = methods[spell], spell = spell, inputQuantity = recipe.minStack,
        playerLevel = integer(call(rawget(_G, "UnitLevel"), "player"), 1, 255) }
    source({ row = input }, row.itemId, row.link)
    input.skillLineId, input.skill, input.toolId = S.professionContext(spell)
    if input.playerLevel and input.expansion and input.inputQualityTier
        and input.skillLineId and input.skill and input.toolId then return input end
end

local function within(c, t)
    return c and t >= c.time and t - c.time <= SECONDS
end

local function age(c, t)
    return math.floor((t - c.time) * 10 + 0.5)
end

local function consume(c, guid, t)
    c.done = true
    claimed[#claimed + 1] = { guid = guid, time = t }
    if #claimed > 32 then table.remove(claimed, 1) end
    if batch then
        batch.left, batch.time = batch.left - 1, t
        if batch.left == 0 then batch = nil end
    end
end

local function beginBatchCast(t)
    local target = batch and batch.target
    if not target or not within(batch, t) or read("C_Item", "GetItemGUID", target) ~= batch.guid
        or read("C_Item", "GetItemID", target) ~= batch.id then
        cast, batch = nil, nil
        return
    end
    cast = start(batch.spell, t)
    cast.guid, cast.cost, cast.before = batch.guid, batch.cost, bags()
    source(cast, batch.id, read("C_Item", "GetItemLink", target))
end

-- This is only a post-hook. The game's requested count is casts, not units.
local function request(spell, count, target, reagents, concentration)
    if not active() then return end
    cast, batch = nil, nil
    local t = clock()
    spell, count, target = integer(spell, 1, MAX_ID), integer(count, 1, 1000), plain(target)
    if not t or not at() or not methods[spell] or not count or type(target) ~= "table"
        or not empty(reagents) or (type(concentration) ~= "nil" and plain(concentration) ~= false) then return end
    local cost = salvageCost(spell)
    local guid = itemGuid(read("C_Item", "GetItemGUID", target))
    local id = integer(read("C_Item", "GetItemID", target), 1, MAX_ID)
    if not id or not guid or not cost or (spell == 13262 and cost ~= 1) then return end
    batch = { guid = guid, id = id, cost = cost, spell = spell, target = target, left = count, time = t }
    beginBatchCast(t)
end

local function verified(c)
    local after = bags()
    if not after then return false end
    local input, before = c.row.sourceId, c.before
    if (before[input] or 0) - (after[input] or 0) ~= c.cost then return false end
    for id, qty in pairs(before) do
        if id ~= input and (after[id] or 0) < qty then return false end
    end
    for id, qty in pairs(after) do
        if qty > (before[id] or 0) and not c.outputs[id] then return false end
    end
    for _, item in ipairs(c.items) do
        local id = item.itemId
        local gained = (after[id] or 0) - (before[id] or 0)
        if gained ~= item.count and gained ~= c.outputs[id] then return false end
    end
    for _, item in ipairs(c.items) do
        item.count = after[item.itemId] - (before[item.itemId] or 0)
    end
    return true
end

local function settle(c)
    if cast ~= c or c.done or not c.items or not active() then return end
    local t = clock()
    if not t or not within(c, t) or not at() or not verified(c) then return end
    consume(c, c.guid, t)
    local row = c.row
    row.at, row.items, row.inputQuantity = c.at, c.items, c.cost
    row.castAge = age(c, math.max(c.time, c.resultTime))
    BBB:RecordRetailSalvage(row)
end

-- A positive operation id groups outputs. It cannot identify the input.
local function collect(c, data, t)
    data = plain(data)
    if type(data) ~= "table" or not empty(data.resourcesReturned)
        or (type(data.firstCraftReward) ~= "nil" and plain(data.firstCraftReward) ~= false) then return false end
    local id = integer(data.itemID, 1, MAX_ID)
    local qty = integer(data.quantity, 1, 1000)
    local op = integer(data.operationID, 0, 4294967295)
    if not id or not qty or id == c.row.sourceId or (type(data.operationID) ~= "nil" and not op)
        or (c.items and c.operation ~= op) then return false end
    local link = plain(data.hyperlink)
    if link and linkId(link) ~= id then return false end
    local key = call(BBB.RetailVariantKey, link)
    if key and BBB.RetailVariantItemId(key) ~= id then return false end
    local tier = integer(data.craftingQuality, 1, 5) or S.grade(id)
    if not c.items then
        c.at, c.resultTime, c.operation = at(), t, op
        if not c.at then return false end
        c.items, c.outputs = {}, {}
        local function finish() call(settle, c) end
        read("C_Timer", "After", 0.5, finish)
        read("C_Timer", "After", 2, finish)
    end
    if c.outputs[id] then
        for _, item in ipairs(c.items) do
            if item.itemId == id and (item.variantKey ~= key or item.qualityTier ~= tier) then return false end
        end
        c.outputs[id] = c.outputs[id] + qty
        return c.outputs[id] <= 1000
    end
    if #c.items >= 32 then return false end
    c.items[#c.items + 1] = { itemId = id, count = qty, qualityTier = tier, variantKey = key }
    c.outputs[id] = qty
    return true
end

-- A disenchant can remove the piece before LOOT_READY. Only the exact Item
-- source from the window may use this snapshot.
local function lockedGear(c)
    local containers = BBB.Containers
    local api, location = containers.readApi(), plain(rawget(_G, "ItemLocation"))
    if not api or not api.modern or type(location) ~= "table" then return end
    local walked = 0
    for _, bag in ipairs(containers.carriedBags()) do
        local count = containers.sizeOf(bag)
        if not count or walked + count > 4096 then return end
        walked = walked + count
        for slot = 1, count do
            local info = plain(call(api.info, bag, slot))
            if type(info) == "table" and plain(info.isLocked) == true then
                local loc = plain(call(location.CreateFromBagAndSlot, location, bag, slot))
                local guid = loc and itemGuid(read("C_Item", "GetItemGUID", loc))
                local id = integer(info.itemID, 1, MAX_ID)
                if guid and id then
                    c.locked = c.locked or {}
                    c.locked[guid] = { id = id, link = plain(info.hyperlink) }
                end
            end
        end
    end
end

local function claim(guid, method, spell, timestamp)
    if not active() or not itemGuid(guid) or not integer(timestamp, floor + 1, 4294967295) then return false end
    local t = clock()
    if not t then return false end
    local c = within(cast, t) and cast or nil
    local probable = method == "disenchant" or method == "milling" or method == "prospecting"
    if not c or c.done or (c.guid and c.guid ~= guid) then
        for _, seen in ipairs(claimed) do
            if seen.guid == guid and t >= seen.time and t - seen.time <= 60 then return false end
        end
        if probable then return false end
        return nil
    end
    if probable and (c.row.method ~= method or c.row.spell ~= spell) then return false end
    local item, link = S.itemByGuid(guid)
    local prior = c.locked and c.locked[guid]
    if prior then
        if item and item ~= prior.id then return false end
        item, link = prior.id, prior.link or link
    end
    if c.guid then
        if item and c.row.sourceId ~= item then return false end
        local after = c.before and bags()
        local measured = after and (c.before[c.row.sourceId] or 0) - (after[c.row.sourceId] or 0) == c.cost
        if measured then c.row.inputQuantity = c.cost end
        if not measured then
            for _, seen in ipairs(claimed) do
                if seen.guid == guid and within(seen, t) then return false end
            end
        end
    else
        if not c.success and not prior then return false end
        if not item then return false end
        if c.row.method == "disenchant" then
            if call(BBB.RetailRequiresVariant, item) == false then return false end
            if not probable and not prior and not call(BBB.RetailVariantKey, link) then return nil end
        elseif not probable then return false end
        source(c, item, link)
    end
    consume(c, guid, t)
    c.row.castAge = age(c, t)
    return c.row
end

function S.claimWindow(...)
    local ok, row = pcall(claim, ...)
    if ok then return row end
    return false
end

local function event(_, name, unit, token, spell)
    if not active() then return end
    local t = clock()
    if not t then return end
    if name == "TRADE_SKILL_ITEM_CRAFTED_RESULT" then
        if within(cast, t) and not cast.done and cast.before and not collect(cast, unit, t) then
            cast, batch = nil, nil
        end
        return
    end
    if name == "TRADE_SKILL_CRAFT_BEGIN" then
        if cast and cast.row.spell ~= plain(unit) then cast, batch = nil, nil end
        return
    end
    if plain(unit) ~= "player" then return end
    token, spell = plain(token), integer(spell, 1, MAX_ID)
    if name == "UNIT_SPELLCAST_FAILED" or name == "UNIT_SPELLCAST_INTERRUPTED" then
        if cast and not cast.done and (not cast.token or cast.token == token) then cast, batch = nil, nil end
        return
    end
    if cast and cast.token and cast.token == token and (cast.done or cast.success) then return end
    if cast and cast.done and not cast.success and name == "UNIT_SPELLCAST_SUCCEEDED"
        and cast.row.spell == spell then
        cast.success, cast.token = true, token
        return
    end
    if cast and cast.items and (cast.success or name == "UNIT_SPELLCAST_START") then settle(cast) end
    if not methods[spell] or not at() then cast, batch = nil, nil return end
    if not within(cast, t) or cast.row.spell ~= spell or cast.done or cast.success
        or (cast.token and cast.token ~= token) then
        if batch and spell == batch.spell then beginBatchCast(t)
        else cast, batch = start(spell, t), nil end
    end
    if not cast then return end
    cast.token = token
    if name == "UNIT_SPELLCAST_SUCCEEDED" then
        cast.success, cast.time = true, t
    elseif spell == 13262 then
        lockedGear(cast)
    end
end

local function protect(fn)
    return function(...)
        if not pcall(fn, ...) then cast, batch = nil, nil end
    end
end

function S.sync(armed, nextGeneration, nextFloor)
    if not armed or generation ~= nextGeneration or floor ~= nextFloor then
        cast, batch, claimed, generation, floor = nil, nil, {}, nil, nil
    end
    if not armed or BBB:GetGameVersion() ~= "retail" or not integer(nextGeneration, 1, 9007199254740991)
        or not integer(nextFloor, 1, 9007199254740991) then
        if frame then call(frame.UnregisterAllEvents, frame) end
        return
    end
    generation, floor = nextGeneration, nextFloor
    if not frame then
        frame = call(rawget(_G, "CreateFrame"), "Frame")
        if not frame then return end
        frame:SetScript("OnEvent", protect(event))
    end
    for _, name in ipairs({ "TRADE_SKILL_CRAFT_BEGIN", "TRADE_SKILL_ITEM_CRAFTED_RESULT",
        "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED",
        "UNIT_SPELLCAST_INTERRUPTED" }) do
        call(frame.RegisterEvent, frame, name)
    end
    local api = plain(rawget(_G, "C_TradeSkillUI"))
    if not hooked and type(api) == "table" and type(api.CraftSalvage) == "function" then
        hooked = pcall(hooksecurefunc, api, "CraftSalvage", protect(request))
    end
end
