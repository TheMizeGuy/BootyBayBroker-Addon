-- Retail. An allocation names every material and the expected result of one craft.
local _, BBB = ...
local plain = BBB.PlainValue
local MAX_ALLOCATION = 512
local MAX_SLOTS, MAX_ITEMS, MAX_CHOICES = 24, 12, 256
local choices = {}

local function trade()
    local api = rawget(_G, "C_TradeSkillUI")
    return type(api) == "table" and api or nil
end

local function read(fn, ...)
    return plain(BBB.ClientCall(fn, ...))
end

local function integer(value, minimum, maximum)
    value = plain(value)
    if type(value) == "number" and value >= minimum and value <= maximum
        and value == math.floor(value) then return value end
end

local function id(value) return integer(value, 1, 2147483647) end
local function item(value) return integer(value, 1, 9999999) end
local function qty(value) return integer(value, 1, 1000) end

-- A hole could conceal a required material.
local function length(list, maximum)
    if type(list) ~= "table" then return nil end
    local n = 0
    for key in pairs(list) do
        if not integer(key, 1, maximum) then return nil end
        n = n + 1
    end
    if n == #list then return n end
end

local function reagentID(entry)
    if type(entry) ~= "table" then return nil end
    if type(entry.currencyID) ~= "nil" and plain(entry.currencyID) ~= 0 then return nil end
    return item(entry.itemID)
end

local function readSlot(raw, index)
    if type(raw) ~= "table" or plain(raw.slotIndex) ~= index then return nil end
    local kind, required = plain(raw.dataSlotType), plain(raw.required)
    local reagents, variable = plain(raw.reagents), plain(raw.variableQuantities)
    local count, counts = length(reagents, MAX_CHOICES), length(variable, MAX_CHOICES)
    local slot = { index = index, data = integer(raw.dataSlotIndex, 1, 255),
        modified = kind == 2, required = required, options = {}, amounts = {},
        qty = qty(raw.quantityRequired) }
    if (kind ~= 1 and kind ~= 2) or not slot.data or not slot.qty
        or type(required) ~= "boolean" or not count or not counts or (required and count == 0)
        or (kind == 1 and (count ~= 1 or not required)) then return nil end
    local status = plain(raw.slotInfo)
    if type(raw.slotInfo) ~= "nil" and type(status) ~= "table" then return nil end
    if type(status) == "table" then
        slot.mcr, slot.rank = id(status.mcrSlotID), integer(status.requiredSkillRank, 0, 10000)
        slot.title = plain(status.slotText)
        if not slot.mcr or not slot.rank then return nil end
    end
    for i = 1, count do
        local which = reagentID(plain(reagents[i]))
        if not which or slot.amounts[which] then return nil end
        slot.options[i], slot.amounts[which] = which, slot.qty
    end
    -- Blizzard requires one grade even when all explicit counts happen to agree.
    slot.variable = counts > 0
    local seen = {}
    for i = 1, counts do
        local pair = plain(variable[i])
        if type(pair) ~= "table" then return nil end
        local which, amount = reagentID(plain(pair.reagent)), qty(pair.quantity)
        if not which or not amount or not slot.amounts[which] or seen[which] then return nil end
        seen[which], slot.amounts[which] = true, amount
    end
    return slot
end

local function recipe(api, spell, level)
    local info = read(api.GetRecipeInfo, spell)
    if type(info) ~= "table" or plain(info.recipeID) ~= spell or plain(info.learned) ~= true
        or plain(info.isRecraft) ~= false or plain(info.isDummyRecipe) ~= false then return nil end
    local sheet = read(api.GetRecipeSchematic, spell, false, level)
    if type(sheet) ~= "table" or plain(sheet.recipeID) ~= spell or plain(sheet.isRecraft) ~= false
        or plain(sheet.recipeType) ~= 1 or plain(sheet.hasCraftingOperationInfo) ~= true then return nil end
    local slots = plain(sheet.reagentSlotSchematics)
    local count = length(slots, MAX_SLOTS)
    if not count or count == 0 or not qty(sheet.quantityMin) then return nil end
    local spec = { spell = spell, name = plain(info.name), makes = qty(sheet.quantityMin),
        ranked = plain(info.supportsQualities), enabled = plain(info.disabled) == false
            and plain(info.craftable) == true, ability = id(info.skillLineAbilityID),
        max = integer(info.maxQuality, 1, 10), base = item(sheet.outputItemID),
        slots = {}, modified = {} }
    if type(spec.ranked) ~= "boolean" then return nil end
    for i = 1, count do
        local slot = readSlot(plain(slots[i]), i)
        if not slot then return nil end
        spec.slots[i] = slot
        if slot.modified then
            if spec.modified[slot.data] then return nil end
            spec.modified[slot.data] = slot
        end
    end
    if not spec.ranked and next(spec.modified) == nil then return nil end
    return spec
end

-- Keep the selected slots separate even if the shopping list combines the same item twice.
local function encode(plan)
    local out = { ("%d/%d/%d/%d/%d/%d"):format(plan.spell, plan.output, plan.makes, plan.quality,
        plan.spend, plan.spend > 0 and plan.currency or 0) }
    for _, entry in ipairs(plan.lines) do
        out[#out + 1] = ("%d:%d:%d:%d"):format(entry.slot, entry.data, entry.itemId, entry.qty)
    end
    local text = table.concat(out, ";")
    if #text <= MAX_ALLOCATION then return text end
end

local function append(plan, slot, data, which, amount)
    if #plan.lines >= MAX_ITEMS then return false end
    plan.lines[#plan.lines + 1] = { slot = slot, data = data, itemId = which, qty = amount }
    local held = plan.byItem[which]
    if not held then
        held = { itemId = which, qty = 0 }
        plan.byItem[which] = held
        plan.reagents[#plan.reagents + 1] = held
    end
    held.qty = held.qty + amount
    return true
end

local function decode(spell, text)
    if type(text) ~= "string" or #text > MAX_ALLOCATION then return nil end
    local recipeID, output, makes, quality, spend, currency =
        text:match("^(%d+)/(%d+)/(%d+)/(%d+)/(%d+)/(%d+);")
    if tonumber(recipeID) ~= spell then return nil end
    local plan = { spell = spell, output = item(tonumber(output)), makes = qty(tonumber(makes)),
        quality = integer(tonumber(quality), 0, 10), spend = integer(tonumber(spend), 0, 1000000),
        currency = integer(tonumber(currency), 0, 2147483647), lines = {}, byItem = {}, reagents = {},
        picks = {} }
    if not plan.output or not plan.makes or not plan.quality or not plan.spend or not plan.currency
        or (plan.spend > 0) ~= (plan.currency > 0) then return nil end
    for s, d, i, q in text:gmatch(";(%d+):(%d+):(%d+):(%d+)") do
        local slot, data = integer(tonumber(s), 1, MAX_SLOTS), integer(tonumber(d), 0, 255)
        local which, amount = item(tonumber(i)), qty(tonumber(q))
        if not slot or not data or not which or not amount
            or not append(plan, slot, data, which, amount) then return nil end
        local picks = plan.picks[slot] or {}
        if picks[which] then return nil end
        picks[which], plan.picks[slot] = amount, picks
    end
    if #plan.lines == 0 or encode(plan) ~= text then return nil end
    plan.apply, plan.token = plan.spend > 0, text
    return plan
end

local function cheapest(slot, memo)
    if #slot.options == 1 or not memo then return slot.options[1] end
    local best, cost
    for _, which in ipairs(slot.options) do
        local figure = BBB:CraftQuote(which, memo, true)
        local total = figure and figure.copper * slot.amounts[which]
        if total and (not cost or total < cost) then best, cost = which, total end
    end
    return best or slot.options[1]
end

local function fill(plan, slot, picks)
    local sum, kinds, per = 0, 0, nil
    for which in pairs(picks) do
        if not slot.amounts[which] then return false end
    end
    for _, which in ipairs(slot.options) do
        if picks[which] ~= nil then
            local amount = qty(picks[which])
            if not amount or not append(plan, slot.index, slot.modified and slot.data or 0, which, amount) then
                return false
            end
            sum, kinds, per = sum + amount, kinds + 1, slot.amounts[which]
            if slot.modified then
                plan.payload[#plan.payload + 1] =
                    { reagent = { itemID = which }, dataSlotIndex = slot.data, quantity = amount }
            end
        end
    end
    if kinds == 0 then return not slot.required end
    if slot.variable then return kinds == 1 and sum == per end
    return sum == slot.qty
end

local function stats(operation)
    local rows, out = plain(operation.bonusStats), {}
    for i = 1, length(rows, 16) or 0 do
        local row = plain(rows[i])
        if type(row) == "table" then
            local name, pct = plain(row.bonusStatName), plain(row.ratingPct)
            if type(name) == "string" and type(pct) == "number" and pct >= 0 and pct <= 10000 then
                out[#out + 1] = { name = name, percent = pct, rating = integer(row.bonusStatValue, 0, 1000000) }
            end
        end
    end
    return out
end

local function sumOf(base, bonus)
    base, bonus = integer(base, 0, 1000000), integer(bonus, -1000000, 1000000)
    if base and bonus then return base + bonus end
end

local function outputFor(api, plan, operation)
    local spec, quality = plan.spec, plan.quality
    if not spec.ranked and spec.base then return spec.base end
    local ids = spec.ranked and read(api.GetRecipeQualityItemIDs, plan.spell)
    if type(ids) == "table" and #ids > 0 then
        local count = length(ids, 10)
        if not count or (spec.max and spec.max ~= count) then return nil end
        local which = item(ids[quality])
        if not which then return nil end
        local unique = true
        for i = 1, count do
            if not item(ids[i]) then return nil end
            if quality ~= i and item(ids[i]) == which then unique = false end
        end
        if unique then return which end
    end
    -- The grades of crafted equipment can share one item id.
    local qualityID = id(operation.craftingQualityID)
    if spec.ranked and not qualityID then return nil end
    local result = read(api.GetRecipeOutputItemData, plan.spell, plan.payload, nil, qualityID)
    if type(result) ~= "table" then return nil end
    local link = plain(result.hyperlink)
    plan.gear, plan.link = spec.ranked, type(link) == "string" and link or nil
    local linked = plan.link and item(BBB.Containers.ParseItemLink(plan.link))
    local output = item(result.itemID)
    if output and linked and output ~= linked then return nil end
    return output or linked
end

local function balance(currency)
    local api = rawget(_G, "C_CurrencyInfo")
    local held = type(api) == "table" and read(api.GetCurrencyInfo, currency)
    if type(held) == "table" and id(held.currencyID) == currency then
        return integer(held.quantity, 0, 1000000)
    end
end

local function evaluate(api, spec, picks, apply, memo)
    local plan = { spell = spec.spell, spec = spec, makes = spec.makes, picks = {},
        lines = {}, byItem = {}, reagents = {}, payload = {}, apply = apply == true }
    for _, slot in ipairs(spec.slots) do
        local selected = picks and picks[slot.index]
        if selected == nil then
            selected = {}
            if slot.required then
                local which = cheapest(slot, memo)
                selected[which] = slot.amounts[which]
            end
        end
        if not fill(plan, slot, selected) then return nil end
        plan.picks[slot.index] = selected
    end
    if #plan.lines == 0 then return nil end
    local operation = read(api.GetCraftingOperationInfo, spec.spell, plan.payload, nil, plan.apply)
    if type(operation) ~= "table" or plain(operation.recipeID) ~= spec.spell
        or plain(operation.isQualityCraft) ~= spec.ranked then return nil end
    if spec.ranked then
        plan.quality = integer(operation.craftingQuality, 1, spec.max or 10)
        if not plan.quality then return nil end
    else
        plan.quality = 0
    end
    plan.currency = id(operation.concentrationCurrencyID)
    plan.cost = integer(operation.concentrationCost, 0, 1000000)
    plan.spend = plan.apply and plan.cost or 0
    if plan.apply and (not plan.currency or not plan.cost or plan.cost == 0 or not spec.ranked) then
        return nil
    end
    if plan.currency and plan.cost and plan.cost > 0 then plan.available = balance(plan.currency) end
    plan.stats = stats(operation)
    plan.difficulty = sumOf(operation.baseDifficulty, operation.bonusDifficulty)
    plan.skill = sumOf(operation.baseSkill, operation.bonusSkill)
    plan.output = outputFor(api, plan, operation)
    if not plan.output then return nil end
    plan.token = encode(plan)
    if not plan.token then return nil end
    return plan
end

local function spellOf(key)
    return type(key) == "string" and id(tonumber(key:match("^s:(%d+)$"))) or nil
end

-- The form's transaction is read only. The caller never changes a Blizzard allocation.
local function fromForm(form, spec)
    local txn = read(form.GetTransaction, form)
    if type(txn) ~= "table" then return nil end
    local allocations = read(txn.CreateCraftingReagentInfoTbl, txn)
    local applied = read(txn.IsApplyingConcentration, txn)
    local count = length(allocations, MAX_ITEMS)
    if not count or type(applied) ~= "boolean" then return nil end
    local picks = {}
    for _, slot in pairs(spec.modified) do picks[slot.index] = {} end
    for i = 1, count do
        local entry = plain(allocations[i])
        if type(entry) ~= "table" then return nil end
        local slot = spec.modified[id(entry.dataSlotIndex)]
        local which, amount = reagentID(plain(entry.reagent)), qty(entry.quantity)
        if not slot or not which or not amount or picks[slot.index][which] then return nil end
        picks[slot.index][which] = amount
    end
    return picks, applied
end

local function heldToken(key, memo)
    if memo and type(BBB.CraftQueueLocalRows) == "function" then
        if not memo.allocations then
            memo.allocations = {}
            for _, row in ipairs(BBB:CraftQueueLocalRows()) do memo.allocations[row.key] = row.allocation end
        end
        return memo.allocations[key] or choices[key]
    end
    if type(BBB.CraftQueuedAllocation) == "function" then
        local queued = BBB:CraftQueuedAllocation(key)
        if queued ~= nil then return queued end
    end
    return choices[key]
end

function BBB:CraftQualityRead(key, memo, token, form, level)
    local api, spell = trade(), spellOf(key)
    if not api or not spell or type(api.GetCraftingOperationInfo) ~= "function" then return nil end
    local spec = recipe(api, spell, level)
    if not spec then return nil end
    local picks, apply
    if form then
        picks, apply = fromForm(form, spec)
        if not picks then return nil end
    else
        if token == nil then token = heldToken(key, memo) end
        if token ~= nil then
            local saved = decode(spell, token)
            if not saved then return nil end
            picks, apply = saved.picks, saved.apply
        end
    end
    local plan = evaluate(api, spec, picks, apply, memo)
    if not form and token ~= nil and (not plan or token ~= plan.token) then return nil end
    return plan
end

-- In the queue a closed book can still tell what to keep and buy, never what to press.
function BBB:CraftQualitySaved(key, text)
    local spell = spellOf(key)
    if not spell then return nil end
    return decode(spell, text)
end

function BBB:CraftQualityPreview(key, picks, apply, memo)
    local api, spell = trade(), spellOf(key)
    local spec = api and spell and recipe(api, spell)
    if not spec then return nil end
    return evaluate(api, spec, picks, apply, memo)
end

function BBB:CraftQualitySelect(key, token)
    if not self:CraftQualityRead(key, nil, token) then return false end
    local queued = self:CraftQueueQty(key)
    if queued > 0 and not self:CraftQueueSet(key, queued, token) then return false end
    choices[key] = token
    if type(self.CraftOverlayChanged) == "function" then self:CraftOverlayChanged() end
    if type(self.RefreshCraftingSection) == "function" then self:RefreshCraftingSection() end
    return true
end

function BBB:CraftQualityIsRanked(key, source)
    local api, spell = trade(), spellOf(key)
    if not api or not spell or type(api.GetCraftingOperationInfo) ~= "function" then return false end
    if source.qualityRecipe ~= nil then return source.qualityRecipe end
    for _, reagent in ipairs(source.reagents or {}) do
        if reagent.alternatives then return true end
    end
    local info = read(api.GetRecipeInfo, spell)
    return type(info) == "table" and plain(info.supportsQualities) == true
end

function BBB:CraftQualityProject(key, source, memo, token, queued)
    if not source then return nil end
    local api = trade()
    if not api or type(api.GetCraftingOperationInfo) ~= "function" or not spellOf(key) then return source end
    if not queued then token = heldToken(key, memo) end
    if token == nil and not self:CraftQualityIsRanked(key, source) then return source end
    local plan = self:CraftQualityRead(key, memo, token)
    local saved = token and self:CraftQualitySaved(key, token)
    local copy = {}
    for k, value in pairs(source) do copy[k] = value end
    local chosen = plan or saved
    if chosen then
        copy.reagents = chosen.reagents
        copy.resultItemId, copy.resultQty = chosen.output, chosen.makes
        copy.qtyUnknown, copy.optionalSlot = false, false
    end
    copy.allocation = chosen
    copy.qualityBlocked = not plan or (queued and not token)
    if copy.qualityBlocked then copy.qtyUnknown = true end
    return copy
end

local function unlocked(api, spec, slot)
    if not slot.mcr then return true end
    if not spec.ability or read(api.GetReagentSlotStatus, slot.mcr, spec.spell, spec.ability) ~= false then
        return false
    end
    if slot.rank == 0 then return true end
    local profession = read(api.GetProfessionInfoByRecipeID, spec.spell)
    local rank = type(profession) == "table" and integer(profession.skillLevel, 0, 10000)
    return rank and rank >= slot.rank
end

-- The wire's slot index is the position on the schematic, not the modified slot's data index.
function BBB:CraftQualityForTask(action)
    if type(action) ~= "table" or type(action.recipe) ~= "table" or not id(action.recipe.spellId)
        or not id(action.outputQuality) then return nil end
    local spell, api = action.recipe.spellId, trade()
    local spec = api and recipe(api, spell)
    if not spec or not spec.ranked then return nil end
    local picks = {}
    for _, slot in ipairs(spec.slots) do picks[slot.index] = {} end
    for _, entry in ipairs(action.reagents or {}) do
        local slot = spec.slots[entry.s]
        local which = type(entry.k) == "string" and item(tonumber(entry.k:match("^i:(%d+)$")))
        if not slot or not which or not qty(entry.q) or picks[entry.s][which]
            or (entry.o == true) == slot.required then return nil end
        if entry.ql and read(api.GetItemReagentQualityByItemInfo, which) ~= entry.ql then return nil end
        picks[entry.s][which] = entry.q
    end
    local plan = evaluate(api, spec, picks, action.applyConcentration)
    if not plan or plan.quality ~= action.outputQuality or plan.makes ~= action.outputQtyPerCraft
        or "i:" .. plan.output ~= action.outputItemKey then return nil end
    return plan
end

function BBB:CraftQualityValidate(inputs)
    local api, key = trade(), "s:" .. inputs.spellId
    local plan = self:CraftQualityRead(key, nil, inputs.allocation)
    if not api or not plan or plan.token ~= inputs.allocation or not plan.spec.enabled
        or plan.output ~= inputs.outputItemId or plan.makes ~= inputs.outputQtyPerCraft
        or plan.apply ~= (inputs.applyConcentration == true) then return nil end
    if inputs.lane == "local" then
        local expected = heldToken(key)
        if inputs.request.queued then
            if self:CraftQueuedAllocation(key) ~= plan.token then return nil end
        elseif expected and expected ~= plan.token then
            return nil
        end
    elseif inputs.lane == "plan" then
        local requested = self:CraftQualityForTask(inputs.action)
        if not requested or requested.token ~= plan.token then return nil end
    end
    if plan.apply then
        local base = evaluate(api, plan.spec, plan.picks, false)
        if not base or base.quality >= plan.quality or not plan.available
            or plan.available < plan.spend then return nil, "concentration" end
    end
    for _, slot in ipairs(plan.spec.slots) do
        if next(plan.picks[slot.index]) and not unlocked(api, plan.spec, slot) then return nil end
    end
    for _, entry in ipairs(plan.reagents) do
        local dependencies = read(api.GetDependentReagents, { itemID = entry.itemId })
        local count = length(dependencies, MAX_ITEMS)
        if not count then return nil end
        for i = 1, count do
            local other = reagentID(plain(dependencies[i]))
            if not other or not plan.byItem[other] then return nil end
        end
    end
    for _, name in ipairs({ "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember",
        "IsNPCCrafting" }) do
        if type(api[name]) == "function" and read(api[name]) ~= false then return nil end
    end
    local requirements = self:CraftRequirements(key)
    if not requirements then return nil end
    for _, requirement in ipairs(requirements) do if not requirement.met then return nil end end
    if not id(read(api.GetCraftableCount, plan.spell)) then
        return nil
    end
    return plan
end

function BBB:CraftQualityReagentName(which, name)
    local api = trade()
    local rank = api and integer(read(api.GetItemReagentQualityByItemInfo, which), 1, 10)
    if not rank or type(name) ~= "string" then return name end
    return BBB.FormatLabel("CRAFT_QUALITY_RANK", "Quality %d", rank) .. BBB.JoinSeparator() .. name
end

function BBB:CraftQualityText(plan)
    local grade = plan.quality > 0 and BBB.FormatLabel("CRAFT_QUALITY_RANK", "Quality %d", plan.quality)
        or BBB.LocaleLabel("CRAFT_TAB_MATERIALS", "Materials")
    if plan.spend > 0 then
        return grade .. BBB.JoinSeparator() .. BBB.FormatLabel("CRAFT_QUALITY_SPEND", "%d Concentration", plan.spend)
    end
    return grade
end

-- A craft in Blizzard's window can use a different grade of the same recipe. Its item result
-- and successful cast can arrive in either order.
local waiting, reported, operations, guids = {}, {}, {}, {}
local PAIR_SECONDS, KEPT = 3, 16

local function remember(list, entry)
    if #list >= KEPT then table.remove(list, 1) end
    list[#list + 1] = entry
end

local function repeated(list, key)
    if not key then return false end
    for _, prior in ipairs(list) do if prior == key then return true end end
    remember(list, key)
    return false
end

local function take(list, target)
    for i = #list, 1, -1 do
        if math.abs(target.at - list[i].at) > PAIR_SECONDS then table.remove(list, i) end
    end
    for i, entry in ipairs(list) do
        if entry.output == target.output and entry.quality == target.quality then
            return table.remove(list, i)
        end
    end
end

function BBB:CraftQualityResult(data)
    data = plain(data)
    if type(data) ~= "table" or plain(data.bonusCraft) == true then return end
    local at = read(rawget(_G, "GetTime"))
    local operation, output = id(data.operationID), item(data.itemID)
    if type(at) ~= "number" or not output or not qty(data.quantity) or repeated(operations, operation) then
        return
    end
    local result = { at = at, output = output, quality = id(data.craftingQuality) or 0 }
    local cast = take(waiting, result)
    if not cast then
        remember(reported, result)
    elseif not cast.skip and self:CraftQueuedAllocation(cast.key) == cast.token then
        self:CraftQueueRecordCrafted(cast.key, 1)
        if self.RefreshCraftingSection then self:RefreshCraftingSection() end
    end
end

function BBB:CraftQualityCredit(key, spell, guid, task)
    local token = self:CraftQueuedAllocation(key)
    if not token then return not task end
    local at = read(rawget(_G, "GetTime"))
    if type(at) ~= "number" or repeated(guids, guid) then return false end
    local actual = self:CraftAllocationForCast(spell, guid)
    local plan = decode(spell, actual or token)
    if not plan then return false end
    local cast = { at = at, key = key, token = token, skip = task or (actual and actual ~= token),
        output = plan.output, quality = plan.quality }
    if take(reported, cast) then return not cast.skip end
    remember(waiting, cast)
    return false
end
