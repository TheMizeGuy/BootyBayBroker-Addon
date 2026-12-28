-- Reads the client's recipes on every edition, and keeps the account's store of what each one makes
-- and takes. Never opens or filters the player's profession window, and never reads
-- `GetFilteredRecipeIDs`, which follows the player's own filters.

local _, BBB = ...

-- The ranges the website accepts. A value outside one is a misread.
local MAX_SPELL_ID = 2147483647
local MAX_ITEM_ID = 9999999
local MAX_QTY = 1000

-- `tonumber` accepts infinity and NaN, and `for i = 1, inf` never ends.
local function readCount(value)
    local n = tonumber(BBB.PlainValue(value))
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

local function readBounded(value, maximum)
    local n = readCount(value)
    if not n or n < 1 or n > maximum then return nil end
    return n
end

local function readItemId(value) return readBounded(value, MAX_ITEM_ID) end
local function readQty(value) return readBounded(value, MAX_QTY) end
local function readSpellId(value) return readBounded(value, MAX_SPELL_ID) end

-- A quality slot takes one material in a few tiers. Dropping any past this can only undercount what
-- the player carries.
local MAX_SLOT_ALTERNATIVES = 7

-- What the saved-file budget allows. A Constants.lua field may lower a cap, never raise it; an
-- unreadable one stores nothing.
local BILLED_SCHEMATICS, BILLED_REAGENTS = 2000, 8

local function schematicCap()
    return math.min(readCount(BBB.PROFESSIONS_MAX_OBSERVED_SCHEMATICS) or 0, BILLED_SCHEMATICS)
end

local function reagentCap()
    return math.min(readCount(BBB.PROFESSIONS_MAX_SCHEMATIC_REAGENTS) or 0, BILLED_REAGENTS)
end

local function scanCeiling(options)
    local ceiling = readCount(BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE) or 0
    local asked = options and readCount(options.limit)
    if asked and asked < ceiling then return asked end
    return ceiling
end

-- A caller reads a long list in pages: `startIndex`, then `limit` rows. A page shorter than asked
-- is the end.
local function scanStart(options)
    local first = options and readCount(options.startIndex)
    if not first or first < 1 then return 1 end
    return first
end

local function probeRows()
    return readCount(BBB.PROFESSIONS_LEARNED_PROBE_ROWS) or 0
end

-- ── Links ───────────────────────────────────────────────────────────────────

-- Uses the shared parser, which refuses a damaged link where a bare `item:(%d+)` match would cut
-- its id short.
local function itemIdFromLink(link)
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if type(parse) ~= "function" then return nil end
    local ok, id = pcall(parse, link)
    if not ok then return nil end
    return readItemId(id)
end

-- Classic's recipe links are `enchant:` links that hold a spell id.
local SPELL_LINK_PATTERNS = { "Henchant:(%d+)", "Hspell:(%d+)" }

local function spellIdFromLink(link)
    if type(link) ~= "string" then return nil end
    for _, pattern in ipairs(SPELL_LINK_PATTERNS) do
        local captured = link:match(pattern)
        if captured then return readSpellId(captured) end
    end
    return nil
end

-- ── The packed schematic ────────────────────────────────────────────────────
--
-- `<resultItemId>:<resultQty>|<id>:<q>,<id>:<q>`. An empty field is unknown, never zero. A quality
-- slot is `<id>/<id>/<id>:<q>`, and a tier with a count of its own is `<id>*<count>`. One string
-- per recipe, because a saved file with more than 262,143 constants fails to load.
local function encodeSchematic(row)
    local parts = {}
    for i = 1, #row.reagents do
        local reagent = row.reagents[i]
        local counts = type(reagent.tierQty) == "table" and reagent.tierQty or {}
        local function field(id)
            local own = counts[id]
            if own ~= nil and own ~= reagent.qty then return ("%d*%d"):format(id, own) end
            return ("%d"):format(id)
        end
        local ids = { field(reagent.itemId) }
        for _, alternative in ipairs(reagent.alternatives or {}) do
            ids[#ids + 1] = field(alternative)
        end
        parts[i] = ("%s:%d"):format(table.concat(ids, "/"), reagent.qty)
    end
    return ("%s:%s|%s"):format(
        row.resultItemId and tostring(row.resultItemId) or "",
        row.resultQty and tostring(row.resultQty) or "",
        table.concat(parts, ","))
end

-- A row that does not parse whole counts as absent: half a list would price the craft too low.
local function decodeSchematic(text)
    if type(text) ~= "string" or text == "" then return nil end
    local head, tail = text:match("^([^|]*)|(.*)$")
    if not head then return nil end
    local resultField, qtyField = head:match("^(%d*):(%d*)$")
    if not resultField then return nil end

    local resultItemId, resultQty
    if resultField ~= "" then
        resultItemId = readItemId(resultField)
        if not resultItemId then return nil end
    end
    if qtyField ~= "" then
        resultQty = readQty(qtyField)
        if not resultQty then return nil end
    end

    local reagents = {}
    if tail ~= "" then
        local ceiling = reagentCap()
        for pair in (tail .. ","):gmatch("([^,]*),") do
            local idField, qtyPart = pair:match("^([%d/%*]+):(%d+)$")
            if not idField then return nil end
            local ids, counts = {}, nil
            for field in (idField .. "/"):gmatch("([^/]*)/") do
                local idPart, countPart = field:match("^(%d+)%*(%d+)$")
                local id = readItemId(idPart or field)
                if not id then return nil end
                ids[#ids + 1] = id
                if countPart ~= nil then
                    local count = readQty(countPart)
                    if not count then return nil end
                    counts = counts or {}
                    counts[id] = count
                end
            end
            if #ids > MAX_SLOT_ALTERNATIVES + 1 then return nil end
            local qty = readQty(qtyPart)
            if not qty then return nil end
            local alternatives = nil
            if #ids > 1 then
                alternatives = {}
                for i = 2, #ids do alternatives[#alternatives + 1] = ids[i] end
            end
            reagents[#reagents + 1] = { itemId = ids[1], qty = qty,
                alternatives = alternatives, tierQty = alternatives and counts or nil }
            if #reagents > ceiling then return nil end
        end
    end
    -- A well-formed row that says nothing counts as absent too.
    if not resultItemId and not resultQty and #reagents == 0 then return nil end
    return { resultItemId = resultItemId, resultQty = resultQty, reagents = reagents }
end

-- ── The read families ───────────────────────────────────────────────────────

local function modernNamespace()
    local api = rawget(_G, "C_TradeSkillUI")
    if type(api) ~= "table" then return nil end
    if type(api.GetAllRecipeIDs) ~= "function" then return nil end
    return api
end

local function modernIds(api)
    local ids = BBB.ClientCall(api.GetAllRecipeIDs)
    if type(ids) ~= "table" then return {} end
    return ids
end

local HEAD_ROWS = 10

--- How the modern list starts: its first recipes, each with whether it is learnt, since another
--- player's book of the same profession lists the same ones. Nil where the client lists none.
function BBB:CraftListHead()
    local api = modernNamespace()
    local ids, parts = api and modernIds(api) or {}, {}
    for i = 1, HEAD_ROWS do
        local id = readSpellId(BBB.PlainValue(ids[i]))
        if id == nil then break end
        local info = BBB.PlainValue(BBB.ClientCall(api.GetRecipeInfo, id))
        parts[i] = id .. ":" .. tostring(type(info) == "table" and BBB.PlainValue(info.learned))
    end
    return parts[1] and table.concat(parts, ",") or nil
end

-- Whether the client says which recipes are learned; without that its list, which holds unlearned
-- ones too, is useless. Only a sample is asked here, because this runs on every verdict.
local function learnedIsReadable(api, ids)
    if type(api.GetRecipeInfo) ~= "function" then return false end
    local ceiling = probeRows()
    if ceiling > #ids then ceiling = #ids end
    for i = 1, ceiling do
        local info = BBB.ClientCall(api.GetRecipeInfo, ids[i])
        if type(info) == "table" and type(info.learned) == "boolean" then return true end
    end
    return false
end

-- Answers "modern", "legacy", "craft" or "none", then the details behind it. Goes by which API
-- returns recipes, never by which exists or by game version: clients export calls that answer
-- nothing.
function BBB:CraftReadFamily(hint)
    local detail = {
        modernPresent = false, modernLive = false,
        legacyLive = false, craftLive = false,
    }

    local api = modernNamespace()
    if api then
        detail.modernPresent = true
        local ids = modernIds(api)
        detail.enumerated = #ids
        local ready = BBB.PlainValue(BBB.ClientCall(api.IsTradeSkillReady))
        local answered = ready ~= false
            or (hint and hint.sawListUpdate and true or false)
        detail.learnedReadable = learnedIsReadable(api, ids)
        detail.modernLive = answered and detail.enumerated > 0 and detail.learnedReadable
        if not detail.modernLive then
            if detail.enumerated > 0 and not detail.learnedReadable then
                detail.diagnostic = "modern_learned_unreadable"
            else
                detail.diagnostic = "modern_exported_but_empty"
            end
        end
    end

    detail.legacyLive = (readCount(BBB.ClientCall(_G.GetNumTradeSkills)) or 0) > 0
    detail.craftLive = (readCount(BBB.ClientCall(_G.GetNumCrafts)) or 0) > 0

    if detail.modernLive then return "modern", detail end
    if detail.legacyLive then return "legacy", detail end
    if detail.craftLive then return "craft", detail end
    return "none", detail
end

-- ── Which profession window is open ─────────────────────────────────────────
--
-- With no window open, the modern call answers `professionID` 0 and `GetTradeSkillLine()` answers
-- "UNKNOWN", 0, 0.
local CLOSED_LINE_NAME = "UNKNOWN"

local function lineName(value)
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

local function positiveId(value)
    local n = readCount(value)
    if not n or n < 1 then return nil end
    return n
end

-- Also answers the expansion's own name where it differs ("Khaz Algar Alchemy" on Retail).
local function modernLine()
    local api = rawget(_G, "C_TradeSkillUI")
    if type(api) ~= "table" then return nil end
    local info = BBB.ClientCall(api.GetChildProfessionInfo)
    if type(info) ~= "table" or not positiveId(info.professionID) then
        info = BBB.ClientCall(api.GetBaseProfessionInfo)
    end
    if type(info) ~= "table" or not positiveId(info.professionID) then return nil end
    local parent = lineName(info.parentProfessionName)
    local own = lineName(info.professionName)
    if parent == nil or own == nil or own == parent then return parent or own, nil end
    return parent, own
end

local function tupleLine(getter)
    local ok, name, rank, maxRank = BBB.ClientCallAll(getter)
    if not ok then return nil end
    name = lineName(name)
    if name == nil or name == CLOSED_LINE_NAME then return nil end
    if tonumber(rank) == 0 and tonumber(maxRank) == 0 then return nil end
    return name
end

function BBB:CraftOpenLine()
    return (modernLine())
        or tupleLine(_G.GetTradeSkillLine)
        or tupleLine(_G.GetCraftDisplaySkillLine)
end

-- The open window's profession, and its expansion where the client names one apart.
function BBB:CraftOpenLineNames()
    local name, child = modernLine()
    if name ~= nil then return name, child end
    return tupleLine(_G.GetTradeSkillLine) or tupleLine(_G.GetCraftDisplaySkillLine), nil
end

-- ── Which containers are carried ────────────────────────────────────────────
--
-- Never a fixed 0 to 5: on Classic, bag 5 is the first bank bag.
function BBB:CraftCarriedBags()
    local containers = BBB.Containers
    if type(containers) == "table" and type(containers.carriedBags) == "function" then
        return containers.carriedBags()
    end
    return { 0 }
end

-- ── One row ─────────────────────────────────────────────────────────────────

-- A name is in the client's language, so an `n:` key never leaves this session.
local function assignKey(row)
    if row.recipeID then
        row.key, row.keyTier = "s:" .. row.recipeID, "s"
    elseif row.resultItemId then
        row.key, row.keyTier = "i:" .. row.resultItemId, "i"
    elseif type(row.name) == "string" and row.name ~= "" then
        row.key, row.keyTier = "n:" .. row.name, "n"
    end
end

local function bump(result, field)
    result.skipped[field] = result.skipped[field] + 1
end

local function storable(row, result)
    if row.tooManyReagents then
        bump(result, "tooManyReagents")
        return false
    end
    if row.reagentsUnreadable then
        bump(result, "reagentsUnreadable")
        return false
    end
    if row.keyTier ~= "s" and row.keyTier ~= "i" then
        bump(result, "nameOnly")
        return false
    end
    if row.produces == "target" then
        bump(result, "targetBound")
        return false
    end
    return true
end

local function readLegacyReagents(row, index)
    row.reagents = {}
    local count = readCount(BBB.ClientCall(_G.GetTradeSkillNumReagents, index))
    if not count then
        row.reagentsUnreadable = true
        return
    end
    if count > reagentCap() then
        -- More materials than any real recipe takes: a misread, which would price the craft wrongly
        -- without showing it.
        row.tooManyReagents = true
        return
    end
    for slot = 1, count do
        local ok, name, _, need = BBB.ClientCallAll(_G.GetTradeSkillReagentInfo, index, slot)
        local qty = ok and readQty(need) or nil
        local itemId =
            itemIdFromLink(BBB.ClientCall(_G.GetTradeSkillReagentItemLink, index, slot))
        row.reagents[slot] = {
            itemId = itemId, qty = qty,
            name = (ok and type(name) == "string" and name ~= "") and name or nil,
        }
        if not itemId or not qty then row.reagentsUnreadable = true end
    end
end

-- MoP Classic lists enchants here: a row with a verb ("Enchant") and no product is cast on gear.
local function legacyProduces(row, altVerb)
    if type(altVerb) == "string" and altVerb ~= "" then row.altVerb = altVerb end
    if row.resultItemId then
        row.produces = "item"
    elseif row.altVerb then
        row.produces = "target"
    else
        row.produces = "unknown"
    end
end

local function readLegacyRows(result, ceiling, first)
    local count = readCount(BBB.ClientCall(_G.GetNumTradeSkills))
    if not count then return end
    if count > first + ceiling - 1 then count = first + ceiling - 1 end
    for index = first, count do
        local ok, name, skillType, _, expanded, altVerb =
            BBB.ClientCallAll(_G.GetTradeSkillInfo, index)
        if not ok or type(name) ~= "string" or name == "" then
            bump(result, "unreadable")
        elseif skillType == "header" or skillType == "subheader" then
            bump(result, "header")
            -- A closed category hides its recipes, and no filter call says so. An unanswered flag
            -- counts as closed.
            if expanded == false or expanded == nil or expanded == 0 then
                result.collapsedHeaders = (result.collapsedHeaders or 0) + 1
            end
        else
            local row = { index = index, name = name, family = "legacy", learned = true }
            local madeOk, minMade = BBB.ClientCallAll(_G.GetTradeSkillNumMade, index)
            row.resultQty = madeOk and readQty(minMade) or nil
            row.resultItemId =
                itemIdFromLink(BBB.ClientCall(_G.GetTradeSkillItemLink, index))
            -- Never assume one: a recipe that makes five would show a wrong profit.
            if row.resultQty == nil and row.resultItemId ~= nil then row.qtyUnknown = true end
            legacyProduces(row, altVerb)
            row.recipeID =
                spellIdFromLink(BBB.ClientCall(_G.GetTradeSkillRecipeLink, index))
            readLegacyReagents(row, index)
            assignKey(row)
            result.rows[#result.rows + 1] = row
        end
    end
end

-- `variableQuantities` gives a tier its own count, and one tier alone fills the slot at that count.
-- Kept as `tierQty` where the tiers differ.
local function variableQuantities(entry, slot)
    local list = type(slot) == "table" and BBB.PlainValue(slot.variableQuantities) or nil
    if type(list) ~= "table" or entry.itemId == nil or entry.qty == nil then return end
    local allowed = { [entry.itemId] = true }
    for _, other in ipairs(entry.alternatives or {}) do allowed[other] = true end
    local counts, differs = nil, false
    for _, pair in ipairs(list) do
        pair = BBB.PlainValue(pair)
        local reagent = type(pair) == "table" and BBB.PlainValue(pair.reagent) or nil
        local id = type(reagent) == "table" and readItemId(reagent.itemID) or nil
        local qty = type(pair) == "table" and readQty(pair.quantity) or nil
        if id ~= nil and qty ~= nil and allowed[id] then
            counts = counts or {}
            counts[id] = qty
            if qty ~= entry.qty then differs = true end
        end
    end
    if not differs then return end
    if entry.alternatives == nil then
        entry.qty = counts[entry.itemId]
        return
    end
    entry.tierQty = counts
end

-- A quality slot is stored as its first tier with the rest as `alternatives`. An optional or
-- finishing slot is left out of the cost, and `optionalSlot` says so. `hasUnpinnedSlot`: some slot
-- is optional, or does not take exactly one known item, so the recipe has no single fixed material
-- list.
local function readModernSchematic(row, schematic)
    row.reagents = {}
    if type(schematic) ~= "table" then
        row.reagentsUnreadable = true
        return
    end
    row.resultQty = readQty(schematic.quantityMin)
    row.resultItemId = readItemId(schematic.outputItemID)

    local slots = BBB.PlainValue(schematic.reagentSlotSchematics)
    if type(slots) ~= "table" then
        row.reagentsUnreadable = true
        return
    end
    local count = readCount(#slots) or 0
    for index = 1, count do
        local slot = BBB.PlainValue(slots[index])
        local allowed = type(slot) == "table" and BBB.PlainValue(slot.reagents) or nil
        if type(allowed) ~= "table" or #allowed ~= 1 then row.hasUnpinnedSlot = true end
        if type(slot) == "table" and BBB.PlainValue(slot.required) == false then
            row.hasUnpinnedSlot = true
            row.optionalSlot = true
        else
            local first = type(allowed) == "table" and BBB.PlainValue(allowed[1]) or nil
            local itemId = type(first) == "table" and readItemId(first.itemID) or nil
            local qty = type(slot) == "table" and readQty(slot.quantityRequired) or nil
            local alternatives = nil
            if type(allowed) == "table" then
                for tier = 2, #allowed do
                    local entry = BBB.PlainValue(allowed[tier])
                    local other = type(entry) == "table" and readItemId(entry.itemID) or nil
                    if other == nil then
                        itemId = nil
                    elseif other ~= itemId then
                        alternatives = alternatives or {}
                        if #alternatives < MAX_SLOT_ALTERNATIVES then
                            alternatives[#alternatives + 1] = other
                        end
                    end
                end
            end
            local entry = { itemId = itemId, qty = qty, alternatives = alternatives }
            variableQuantities(entry, slot)
            row.reagents[#row.reagents + 1] = entry
            if not entry.itemId or not entry.qty then row.reagentsUnreadable = true end
            if #row.reagents > reagentCap() then
                row.tooManyReagents = true
                return
            end
        end
    end
end

-- What a recipe makes: "target" for an enchant, "none" for salvage, gathering and recrafting, else
-- "item". `isEnchantingRecipe` also marks recipes that make items, such as rods, so it counts only
-- where the client gives no `recipeType`.
local RECIPE_TYPE_FALLBACK = { Salvage = 2, Enchant = 3, Gathering = 4 }

local function recipeTypeValue(name)
    local enum = rawget(_G, "Enum")
    local types = type(enum) == "table" and rawget(enum, "TradeskillRecipeType") or nil
    local value = type(types) == "table" and rawget(types, name) or nil
    if type(value) == "number" then return value end
    return RECIPE_TYPE_FALLBACK[name]
end

local function modernKind(info, schematic)
    if type(info) == "table" and (BBB.PlainValue(info.isSalvageRecipe) == true
        or BBB.PlainValue(info.isGatheringRecipe) == true or BBB.PlainValue(info.isDummyRecipe) == true
        or BBB.PlainValue(info.isRecraft) == true) then
        return "none"
    end
    local recipeType = type(schematic) == "table" and BBB.PlainValue(schematic.recipeType) or nil
    if recipeType ~= nil and (recipeType == recipeTypeValue("Salvage")
        or recipeType == recipeTypeValue("Gathering")) then
        return "none"
    end
    local enchant
    if recipeType ~= nil then
        enchant = recipeType == recipeTypeValue("Enchant")
    else
        enchant = type(info) == "table" and BBB.PlainValue(info.isEnchantingRecipe) == true
    end
    if enchant then return "target" end
    return "item"
end

-- The schematic may leave the product out; Blizzard's own form then asks this call.
local function modernOutputFallback(api, row, kind)
    if row.resultItemId or kind ~= "item" or not row.recipeID then return end
    local output = BBB.PlainValue(BBB.ClientCall(api.GetRecipeOutputItemData, row.recipeID))
    if type(output) ~= "table" then return end
    row.resultItemId = readItemId(output.itemID) or itemIdFromLink(BBB.PlainValue(output.hyperlink))
end

local function readModernRow(api, id, info, learned)
    local row = { recipeID = id, family = "modern", learned = learned,
        name = type(BBB.PlainValue(info.name)) == "string" and BBB.PlainValue(info.name) or nil }
    local schematic = BBB.PlainValue(BBB.ClientCall(api.GetRecipeSchematic, id, false))
    readModernSchematic(row, schematic)
    local kind = modernKind(info, schematic)
    if BBB.CraftQualityRead and type(api.GetCraftingOperationInfo) == "function" then
        row.qualityRecipe = kind == "item" and (BBB.PlainValue(info.supportsQualities) == true
            or row.hasUnpinnedSlot == true)
    end
    -- Marked now, because the client answers a recipe's type only while its profession is loaded.
    if kind == "target" then row.castsOnTarget = true end
    modernOutputFallback(api, row, kind)
    -- Without a made count the recipe is costed but never valued.
    if kind == "item" and row.resultItemId ~= nil and row.resultQty == nil then
        row.qtyUnknown = true
    end
    assignKey(row)
    return row, kind
end

local function readModernRows(result, api, ids, ceiling, first, line)
    local count = #ids
    if count > first + ceiling - 1 then count = first + ceiling - 1 end
    for i = first, count do
        local id = readSpellId(ids[i])
        local elsewhere = id and line ~= nil
            and BBB.PlainValue(BBB.ClientCall(api.IsRecipeInSkillLine, id, line)) == false
        local info = id and not elsewhere and BBB.PlainValue(BBB.ClientCall(api.GetRecipeInfo, id)) or nil
        local learned
        if type(info) == "table" then learned = BBB.PlainValue(info.learned) end
        if elsewhere then
            bump(result, "elsewhere")
        elseif not id or type(info) ~= "table" then
            bump(result, "unreadable")
        elseif learned == nil then
            -- Left out: an unknown flag may mean a recipe this character does not know.
            bump(result, "unreadableLearned")
        elseif learned == false then
            bump(result, "unlearnt")
            -- Kept apart from `rows`, which are what gets stored and uploaded.
            local unlearned = result.unlearned
            if unlearned ~= nil and #unlearned < result.unlearnedRoom then
                local row, kind = readModernRow(api, id, info, false)
                row.produces = kind
                unlearned[#unlearned + 1] = row
            end
        else
            result.rows[#result.rows + 1] = (readModernRow(api, id, info, true))
        end
    end
end

-- The separate enchanting window of the oldest clients.
local function readCraftReagents(row, index)
    row.reagents = {}
    local count = readCount(BBB.ClientCall(_G.GetCraftNumReagents, index))
    if not count then
        row.reagentsUnreadable = true
        return
    end
    if count > reagentCap() then
        row.tooManyReagents = true
        return
    end
    for slot = 1, count do
        local ok, name, _, need = BBB.ClientCallAll(_G.GetCraftReagentInfo, index, slot)
        local qty = ok and readQty(need) or nil
        local itemId =
            itemIdFromLink(BBB.ClientCall(_G.GetCraftReagentItemLink, index, slot))
        row.reagents[slot] = {
            itemId = itemId, qty = qty,
            name = (ok and type(name) == "string" and name ~= "") and name or nil,
        }
        if not itemId or not qty then row.reagentsUnreadable = true end
    end
end

local function readCraftRows(result, ceiling, first)
    local count = readCount(BBB.ClientCall(_G.GetNumCrafts))
    if not count then return end
    if count > first + ceiling - 1 then count = first + ceiling - 1 end
    for index = first, count do
        local ok, name, _, craftType = BBB.ClientCallAll(_G.GetCraftInfo, index)
        if not ok or type(name) ~= "string" or name == "" then
            bump(result, "unreadable")
        elseif craftType == "header" then
            bump(result, "header")
        else
            local row = { index = index, name = name, family = "craft", learned = true }
            local link = BBB.ClientCall(_G.GetCraftItemLink, index)
            row.resultItemId = itemIdFromLink(link)
            if row.resultItemId then
                row.produces = "item"
                -- Vanilla has no `GetCraftNumMade` and makes one. Where TBC's call gives no count,
                -- it is unknown.
                if type(_G.GetCraftNumMade) == "function" then
                    local madeOk, minMade = BBB.ClientCallAll(_G.GetCraftNumMade, index)
                    row.resultQty = madeOk and readQty(minMade) or nil
                    if row.resultQty == nil then row.qtyUnknown = true end
                else
                    row.resultQty = 1
                end
            else
                row.produces = "target"
                row.recipeID = spellIdFromLink(link)
            end
            readCraftReagents(row, index)
            assignKey(row)
            result.rows[#result.rows + 1] = row
        end
    end
end

-- ── The bounded store ───────────────────────────────────────────────────────
--
-- Account-wide, because the client gives a recipe's materials only while its window is open.
-- `schematicsSeen[key]` is `<generation>@<characterKey>`: when, and by whom, the row was last read.
local function professionsSection(create)
    if create then
        if type(BBB.GlobalTable) ~= "function" then return nil end
        local section = BBB:GlobalTable("professions")
        if type(section) ~= "table" then return nil end
        if type(section.schematics) ~= "table" then section.schematics = {} end
        if type(section.schematicsSeen) ~= "table" then section.schematicsSeen = {} end
        return section
    end
    local global = BBB.db and BBB.db.global
    if type(global) ~= "table" then return nil end
    local section = global.professions
    if type(section) ~= "table" then return nil end
    return section
end

local function parseStamp(stamp)
    if type(stamp) ~= "string" then return nil, nil end
    local generation, owner = stamp:match("^(%d+)@(.*)$")
    if not generation then return nil, nil end
    return readCount(generation), owner
end

-- On Retail and WoW Forever a row is stamped only once the character's name and realm are known.
-- Until then its generation waits here for `landStamps`.
local stampsHeld = {}

local function landStamps(section, owner)
    local seen = type(section.schematicsSeen) == "table" and section.schematicsSeen or nil
    local landed = 0
    for key, generation in pairs(stampsHeld) do
        local held = seen and parseStamp(seen[key])
        if seen and type(section.schematics) == "table" and section.schematics[key] ~= nil
            and (held == nil or held <= generation) then
            seen[key] = ("%d@%s"):format(generation, owner)
            landed = landed + 1
        end
        stampsHeld[key] = nil
    end
    return landed
end

-- Never a row this read wrote, nor one of this character's; else each login would push out what the
-- last one stored.
local function evictable(state, key)
    local generation, owner = parseStamp(state.section.schematicsSeen[key])
    if generation and generation == state.generation then return false end
    if state.characterKey and owner == state.characterKey then return false end
    if stampsHeld[key] then return false end
    return true
end

-- Oldest first, with ties broken by key so the order does not depend on `pairs`.
local function evictionOrder(state)
    local candidates = {}
    for key in pairs(state.section.schematics) do
        if evictable(state, key) then
            local generation = parseStamp(state.section.schematicsSeen[key])
            candidates[#candidates + 1] = { key = key, generation = generation or 0 }
        end
    end
    table.sort(candidates, function(a, b)
        if a.generation ~= b.generation then return a.generation < b.generation end
        return a.key < b.key
    end)
    return candidates
end

local function evictOne(state)
    if not state.order then
        state.order = evictionOrder(state)
        state.orderAt = 1
    end
    while state.orderAt <= #state.order do
        local key = state.order[state.orderAt].key
        state.orderAt = state.orderAt + 1
        if state.section.schematics[key] ~= nil and evictable(state, key) then
            state.section.schematics[key] = nil
            state.section.schematicsSeen[key] = nil
            state.changed = true
            state.count = state.count - 1
            state.result.evicted = state.result.evicted + 1
            state.section.schematicsTruncated = true
            return true
        end
    end
    return false
end

local function storeRow(state, row)
    local key = row.key
    local text = encodeSchematic(row)
    if state.section.schematics[key] ~= text then state.changed = true end
    if state.section.schematics[key] == nil then
        if state.count >= state.cap then
            if not evictOne(state) then
                -- The store is full of rows that must stay. The flag is never cleared: the store is
                -- no complete answer any more.
                state.section.schematicsTruncated = true
                state.result.truncated = true
                return false
            end
        end
        state.count = state.count + 1
    end
    state.section.schematics[key] = text
    if state.stamp then
        state.section.schematicsSeen[key] = state.stamp
    else
        stampsHeld[key] = state.generation
    end
    return true
end

-- The generation moves on every capture. `since` is the one at which a stored row last really
-- changed.
local unchanged = { generation = nil, since = nil }

--- Moves only when a stored row changed, not when a capture wrote the same rows back. Nil where
--- there is no store.
function BBB:CraftSchematicsChangedAt()
    local section = professionsSection(false)
    local now = section and readCount(section.schematicsGeneration) or nil
    if now ~= nil and unchanged.generation == now then return unchanged.since end
    return now
end

-- ── The capture ─────────────────────────────────────────────────────────────

-- `options`: `limit`, `startIndex`, `family`, `sawListUpdate`, `unlearned`, how many unlearned
-- recipes to read at most (`result.unlearned`), and `line`, the one expansion of a Retail profession
-- to read, whose list holds the recipes of them all. Every row read comes back in `result.rows`,
-- stored or not.
function BBB:CaptureCraftSchematics(options)
    options = type(options) == "table" and options or {}
    local result = {
        rows = {}, read = 0, stored = 0, evicted = 0, truncated = false,
        skipped = { header = 0, unlearnt = 0, unreadableLearned = 0, unreadable = 0, elsewhere = 0,
            nameOnly = 0, reagentsUnreadable = 0, tooManyReagents = 0, targetBound = 0 },
    }
    local room = readCount(options.unlearned)
    if room ~= nil and room > 0 then result.unlearned, result.unlearnedRoom = {}, room end

    local family, detail = self:CraftReadFamily(options)
    if options.family then family = options.family end
    result.family = family
    result.detail = detail
    result.diagnostic = detail.diagnostic

    local ceiling = scanCeiling(options)
    local first = scanStart(options)
    if family == "modern" then
        local api = modernNamespace()
        local ids = api and modernIds(api) or {}
        if api then readModernRows(result, api, ids, ceiling, first, options.line) end
        -- The client lists recipes but cannot say which are learned, so fall back to the older API.
        if #result.rows == 0 and #ids > 0 and result.skipped.unreadableLearned > 0 then
            result.diagnostic = "modern_learned_unreadable"
            family = (detail.legacyLive and "legacy")
                or (detail.craftLive and "craft") or "none"
            result.family = family
        end
    end
    if family == "legacy" then
        readLegacyRows(result, ceiling, first)
    elseif family == "craft" then
        readCraftRows(result, ceiling, first)
    end
    -- `read` plus `header`, `unlearnt`, `unreadableLearned`, `unreadable` and `elsewhere` count each
    -- index once.
    result.read = #result.rows

    -- The other counters are of rows already in `read`; a caller reading in pages must not add
    -- them.
    local keepable = {}
    for _, row in ipairs(result.rows) do
        if storable(row, result) then keepable[#keepable + 1] = row end
    end
    if #keepable == 0 then return result end

    local section = professionsSection(true)
    if not section then return result end

    local before = readCount(section.schematicsGeneration)
    local generation = (before or 0) + 1
    section.schematicsGeneration = generation
    local characterKey = self.GetCharacterKey and self:GetCharacterKey() or nil
    local owner, named = characterKey, type(self.KnownCharacterKey) == "function"
    if named then
        local ok, key = pcall(self.KnownCharacterKey, self)
        owner = (ok and type(key) == "string" and key ~= "") and key or nil
        if owner then landStamps(section, owner) end
    end

    local count = 0
    for _ in pairs(section.schematics) do count = count + 1 end

    local state = {
        section = section, result = result, cap = schematicCap(), count = count,
        generation = generation, characterKey = owner,
        stamp = (owner or not named) and ("%d@%s"):format(generation, owner or "") or nil,
    }

    for _, row in ipairs(keepable) do
        if storeRow(state, row) then
            row.stored = true
            result.stored = result.stored + 1
        end
    end
    if state.changed or before == nil then
        unchanged.generation, unchanged.since = nil, nil
    else
        local since = unchanged.generation == before and unchanged.since or before
        unchanged.generation, unchanged.since = generation, since
    end

    -- Who wrote the store last, for `/bbb probe`.
    if result.stored > 0 and characterKey then
        section.schematicsOwner = characterKey
    end
    return result
end

-- ── One recipe, read where the player is looking ────────────────────────────
--
-- A record's `produces` is "item", "target" (an enchant), "unknown" or "none"; `optionalSlot` says
-- that a slot was left out of `reagents`. With no recipe the readers answer nil and "header",
-- "unreadable", "not_enchanting" or "no_family".

local function copyAlternatives(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for index = 1, #list do out[index] = list[index] end
    return out
end

local function copyCounts(counts)
    if type(counts) ~= "table" then return nil end
    local out = {}
    for id, count in pairs(counts) do out[id] = count end
    return out
end

local function recordFrom(row)
    local reagents = {}
    for index, entry in ipairs(row.reagents or {}) do
        reagents[index] = { itemId = entry.itemId, qty = entry.qty,
            alternatives = copyAlternatives(entry.alternatives),
            tierQty = copyCounts(entry.tierQty), name = entry.name }
    end
    return {
        name = row.name, recipeID = row.recipeID,
        key = row.key, learned = row.learned == true, produces = row.produces,
        outputItemId = row.resultItemId, outputQty = row.resultQty,
        qtyUnknown = row.qtyUnknown == true,
        optionalSlot = row.optionalSlot == true, qualityRecipe = row.qualityRecipe,
        reagents = reagents,
        readable = not (row.reagentsUnreadable or row.tooManyReagents),
    }
end

local function readLegacyRecipe(index)
    local at = positiveId(index)
    if not at then return nil, "unreadable" end
    if type(_G.GetTradeSkillInfo) ~= "function" then return nil, "no_family" end
    local ok, name, skillType, _, _, altVerb = BBB.ClientCallAll(_G.GetTradeSkillInfo, at)
    if not ok or type(name) ~= "string" or name == "" then return nil, "unreadable" end
    if skillType == "header" or skillType == "subheader" then return nil, "header" end
    local row = { name = name, learned = true }
    local madeOk, minMade = BBB.ClientCallAll(_G.GetTradeSkillNumMade, at)
    row.resultQty = madeOk and readQty(minMade) or nil
    -- Unknown, never one: a recipe that makes several would show a wrong profit.
    if row.resultQty == nil then row.qtyUnknown = true end
    row.resultItemId = itemIdFromLink(BBB.ClientCall(_G.GetTradeSkillItemLink, at))
    row.recipeID = spellIdFromLink(BBB.ClientCall(_G.GetTradeSkillRecipeLink, at))
    legacyProduces(row, altVerb)
    readLegacyReagents(row, at)
    assignKey(row)
    return recordFrom(row)
end

-- The craft window also shows a hunter's Beast Training. No answer counts as no.
local function craftIsEnchanting()
    local answer = BBB.ClientCall(_G.CraftIsEnchanting)
    return answer == true or answer == 1
end

local function readCraftRecipe(index)
    local at = positiveId(index)
    if not at then return nil, "unreadable" end
    if type(_G.GetCraftInfo) ~= "function" then return nil, "no_family" end
    if not craftIsEnchanting() then return nil, "not_enchanting" end
    local ok, name, _, craftType = BBB.ClientCallAll(_G.GetCraftInfo, at)
    if not ok or type(name) ~= "string" or name == "" then return nil, "unreadable" end
    if craftType == "header" then return nil, "header" end
    local row = { name = name, learned = true }
    local link = BBB.ClientCall(_G.GetCraftItemLink, at)
    row.resultItemId = itemIdFromLink(link)
    if row.resultItemId then
        row.produces = "item"
        -- Vanilla has no such call and makes one at a time.
        if type(_G.GetCraftNumMade) == "function" then
            local madeOk, minMade = BBB.ClientCallAll(_G.GetCraftNumMade, at)
            row.resultQty = madeOk and readQty(minMade) or nil
            if row.resultQty == nil then row.qtyUnknown = true end
        end
    else
        row.produces = "target"
        row.recipeID = spellIdFromLink(link)
    end
    readCraftReagents(row, at)
    assignKey(row)
    return recordFrom(row)
end

-- The level chosen in the dropdown of Retail's recipe form.
local function recipeLevelOf(opts)
    local level = type(opts) == "table" and tonumber(opts.recipeLevel) or nil
    if level == nil or level ~= level or level < 1 or level ~= math.floor(level) then
        return nil
    end
    return level
end

local function readModernRecipe(recipeID, opts)
    local api = rawget(_G, "C_TradeSkillUI")
    if type(api) ~= "table" or type(api.GetRecipeInfo) ~= "function" then
        return nil, "no_family"
    end
    local id = readSpellId(recipeID)
    if not id then return nil, "unreadable" end
    local info = BBB.PlainValue(BBB.ClientCall(api.GetRecipeInfo, id))
    if type(info) ~= "table" then return nil, "unreadable" end
    local row = { recipeID = id,
        name = type(BBB.PlainValue(info.name)) == "string" and BBB.PlainValue(info.name) ~= ""
            and BBB.PlainValue(info.name) or nil,
        -- Exactly true: Retail lists unlearned recipes too, and an unreadable flag is not a yes.
        learned = BBB.PlainValue(info.learned) == true }
    local level = recipeLevelOf(opts)
    local schematic
    if level ~= nil then
        schematic = BBB.PlainValue(BBB.ClientCall(api.GetRecipeSchematic, id, false, level))
    else
        schematic = BBB.PlainValue(BBB.ClientCall(api.GetRecipeSchematic, id, false))
    end
    readModernSchematic(row, schematic)
    local kind = modernKind(info, schematic)
    if BBB.CraftQualityRead and type(api.GetCraftingOperationInfo) == "function" then
        row.qualityRecipe = kind == "item" and (BBB.PlainValue(info.supportsQualities) == true
            or row.hasUnpinnedSlot == true)
    end
    if kind == "target" or kind == "none" then
        row.resultItemId = nil
        row.produces = kind
    else
        modernOutputFallback(api, row, kind)
        row.produces = row.resultItemId and "item" or "unknown"
        -- A product with no count is unknown, never one.
        if row.produces == "item" and row.resultQty == nil then row.qtyUnknown = true end
    end
    assignKey(row)
    return recordFrom(row)
end

local RECIPE_READERS = {
    legacy = readLegacyRecipe,
    craft = readCraftRecipe,
    modern = readModernRecipe,
}

--- `ref` is the recipe's address in its family: a list index, or a spell id for "modern".
--- `opts.recipeLevel` reads a modern recipe at that level.
function BBB:CraftReadRecipe(family, ref, opts)
    local reader = RECIPE_READERS[family]
    if reader == nil then return nil, "no_family" end
    local ok, record, reason = pcall(reader, ref, opts)
    if not ok then return nil, "unreadable" end
    return record, reason
end

--- Asked inside the craft click, to refuse an enchant. False where the client gives no answer.
function BBB:CraftTargetBound(family, ref)
    if family == "legacy" then
        local at = positiveId(ref)
        if not at then return false end
        local ok, name, _, _, _, altVerb = BBB.ClientCallAll(_G.GetTradeSkillInfo, at)
        if not ok or type(name) ~= "string" or name == "" then return false end
        local row = {
            resultItemId = itemIdFromLink(BBB.ClientCall(_G.GetTradeSkillItemLink, at)),
        }
        legacyProduces(row, altVerb)
        return row.produces == "target"
    elseif family == "modern" then
        local api = rawget(_G, "C_TradeSkillUI")
        local id = readSpellId(ref)
        if type(api) ~= "table" or not id then return false end
        local info = BBB.PlainValue(BBB.ClientCall(api.GetRecipeInfo, id))
        if type(info) ~= "table" then return false end
        local schematic = BBB.PlainValue(BBB.ClientCall(api.GetRecipeSchematic, id, false))
        return modernKind(info, schematic) == "target"
    end
    return false
end

-- ── Accessors ───────────────────────────────────────────────────────────────

-- Does not create the store, or a client that never opened a profession window would save an empty
-- table.
function BBB:CraftSchematicFor(key)
    if type(key) ~= "string" then return nil end
    local section = professionsSection(false)
    if not section or type(section.schematics) ~= "table" then return nil end
    return decodeSchematic(section.schematics[key])
end

--- Runs once the realm is known (IdentityRepair.lua) and answers how many stamps it wrote. Old
--- stamps may name the character under the realm "UnknownRealm", or name nobody. They take this
--- character's key only where `ctx` says that no other character can be meant.
function BBB:CraftSchematicsRepairStamps(ctx)
    local owner = type(ctx) == "table" and ctx.character or nil
    if type(owner) ~= "string" or owner == "" then return 0 end
    local section = professionsSection(false)
    if not section then return 0 end
    local count = landStamps(section, owner)
    local seen = section.schematicsSeen
    if ctx.legacy ~= true or type(seen) ~= "table" then return count end
    local placeholder = (type(ctx.regionKey) == "string" and type(ctx.name) == "string")
        and (ctx.regionKey .. "/UnknownRealm/" .. ctx.name) or false
    for key, stamp in pairs(seen) do
        local generation, by = nil, nil
        if type(stamp) == "string" then generation, by = stamp:match("^(%d+)@(.*)$") end
        if generation and ((by == "" and ctx.ownerDecidable)
            or (by == placeholder and ctx.nameDecidable)) then
            seen[key] = generation .. "@" .. owner
            count = count + 1
        end
    end
    if section.schematicsOwner == placeholder and ctx.nameDecidable then
        section.schematicsOwner = owner
        count = count + 1
    end
    return count
end

-- The whole store, which stays on this computer. `truncated` says the account has seen more recipes
-- than the store holds, `owner` who wrote it last; `/bbb probe` reads both.
function BBB:CraftSchematicStore()
    local out = { count = 0, truncated = false, owner = nil, rows = {} }
    local section = professionsSection(false)
    if not section then return out end
    out.owner = type(section.schematicsOwner) == "string" and section.schematicsOwner or nil
    out.truncated = section.schematicsTruncated and true or false
    if type(section.schematics) ~= "table" then return out end
    for key, text in pairs(section.schematics) do
        local decoded = decodeSchematic(text)
        if decoded then
            out.rows[key] = decoded
            out.count = out.count + 1
        end
    end
    return out
end
