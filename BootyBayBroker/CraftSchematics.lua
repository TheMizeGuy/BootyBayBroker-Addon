-- CraftSchematics.lua — the client reader for crafting, on every flavor: which client API
-- family answers here, one profession row resolved to a recipe key and its bill of
-- materials, and the bounded account-wide store of observed schematics that the
-- materials view and the profession upload arm read.
-- It uploads nothing, registers no events (the profession collector drives the sweep),
-- never opens, filters or narrows the player's profession window, and never reads the
-- modern filtered enumeration, which honours the player's own UI filters.
-- Every read goes through BBB.ClientCall / ClientCallAll, and every count bounding a `for`
-- is shape-checked first: tonumber passes 1/0 and 0/0, and `for i = 1, inf` never ends.

local _, BBB = ...

-- Value ceilings of the stored key and wire grammar (`s:<int4>`, `i:<seven digits>`,
-- quantities 1..1000): a value outside one is a misread, not a large recipe.
local MAX_SPELL_ID = 2147483647
local MAX_ITEM_ID = 9999999
local MAX_QTY = 1000

-- ── Shape checks ────────────────────────────────────────────────────────────

-- A count the client answered, held to a count's shape: rejects a non-number, NaN, a
-- negative, infinity and a fraction (Mail.lua's readCount idiom).
local function readCount(value)
    local n = tonumber(value)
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

-- How many OTHER items one reagent slot may accept beside its first: a quality slot
-- takes one herb in two or three tiers. A slot answering more is kept to its first
-- tiers, which can only under-count what the player carries, never invent it.
local MAX_SLOT_ALTERNATIVES = 7

-- Both caps live in Constants.lua and are read at call time, so lowering one is a
-- constant change; an unreadable cap answers zero and the store takes nothing.
-- What the saved-file budget bills each at: a field may lower a cap, never raise it.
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

-- Where in the family's own list this read starts (default the first row). A window is
-- `[startIndex, startIndex + limit - 1]`, so a caller pages a long line without
-- re-reading rows; a window shorter than asked is the end of the list.
local function scanStart(options)
    local first = options and readCount(options.startIndex)
    if not first or first < 1 then return 1 end
    return first
end

local function probeRows()
    return readCount(BBB.PROFESSIONS_LEARNED_PROBE_ROWS) or 0
end

-- ── Links ───────────────────────────────────────────────────────────────────

-- Through Containers.lua's parser, which refuses an unreadable payload where a local
-- `item:(%d+)` match would truncate it. Base id only: a random suffix is not a material.
local function itemIdFromLink(link)
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if type(parse) ~= "function" then return nil end
    local ok, id = pcall(parse, link)
    if not ok then return nil end
    return readItemId(id)
end

-- A recipe's own link is a spell (`enchant:` on Classic): the first identity tier, and
-- the only one a compiled task can address.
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
-- One ASCII string per schematic, `<resultItemId>:<resultQty>|<id>:<q>,<id>:<q>`, so the
-- store costs two PUC 5.1 constants per row (a numeric form would crowd the 262,143-slot
-- limit past which the whole saved file fails to compile). An empty field is unknown,
-- never zero; a quality slot is `<id>/<id>/<id>:<q>`, every accepted tier, first first,
-- and a tier with a count of its own (`tierQty`) is `<id>*<count>`.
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

-- Strict on purpose: the store is read off disk, and a half-parsed row would price the
-- craft cheaper than it is. Anything that does not parse whole is absent.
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
    -- A row that names no result, no quantity and no material carries nothing a
    -- caller could use, and the writer never produces one: it is a well-formed
    -- shape with no observation in it, which is the same absence as a missing key.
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

-- Whether this client answers the learnt flag the walk filters on. The modern enumeration
-- includes unlearnt recipes, so a client that cannot say which are learnt cannot be
-- walked. A sample only (this runs on every verdict); the capture settles it exhaustively.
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

-- BBB:CraftReadFamily(hint) -> family ("modern" | "legacy" | "craft" | "none"), detail
-- (what the verdict was made of, plus `diagnostic` naming any fallback).
-- Decided by liveness, never symbol presence or flavor: the legacy globals stay exported
-- on a modern client (`BBB:AuctionGeneration`). The readiness read is a veto, not a
-- requirement: a client without it is judged by its non-empty enumeration.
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
-- The one reader for the crafting family. A string is not an open window: a modern client
-- answers `professionID` 0 for none, legacy `GetTradeSkillLine()` answers "UNKNOWN" and
-- 0/0 when shut, and the craft window's `GetCraftDisplaySkillLine()` is asked only once
-- the trade-skill window says it is shut.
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

-- The window's name, then the child line's own name where it differs: Retail names each
-- expansion child ("Khaz Algar Alchemy"), and Professions.lua files recipes on that line.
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

-- BBB:CraftOpenLine() -> the name of the profession window this client has open, or
-- nil where no family names one.
function BBB:CraftOpenLine()
    return (modernLine())
        or tupleLine(_G.GetTradeSkillLine)
        or tupleLine(_G.GetCraftDisplaySkillLine)
end

-- BBB:CraftOpenLineNames() -> `CraftOpenLine`'s answer, and the open window's child line
-- name where a modern client names it apart (nil otherwise). A plan row is on the open
-- window when it names either.
function BBB:CraftOpenLineNames()
    local name, child = modernLine()
    if name ~= nil then return name, child end
    return tupleLine(_G.GetTradeSkillLine) or tupleLine(_G.GetCraftDisplaySkillLine), nil
end

-- ── Which containers are carried ────────────────────────────────────────────
-- BBB:CraftCarriedBags() -> the carried container ids, backpack first: backpack, equipped
-- bag slots and the reagent bag, through Containers.lua's ceilings. A fixed 0..5 read bag
-- 5 on Classic, which is the first bank bag and readable at a banker.
function BBB:CraftCarriedBags()
    local containers = BBB.Containers
    if type(containers) == "table" and type(containers.carriedBags) == "function" then
        return containers.carriedBags()
    end
    return { 0 }
end

-- ── One row ─────────────────────────────────────────────────────────────────

-- Three identity tiers, and only the first two travel: a localized name fits no ASCII
-- key, so the name tier never reaches the store, the payload or a compiled task.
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

-- Whether this row may enter the store, and why not when it may not. One place
-- decides it, so the store, the counters and the surfaces cannot disagree.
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
        -- Eight is the widest legal recipe shape the client surfaces; a ninth means
        -- the read misparsed, and a misparsed material list prices a craft wrongly
        -- rather than visibly.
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

-- What a legacy list row makes. MoP Classic lists enchants here: a verb ("Enchant") with
-- no product link is cast on gear, a row with neither is an unnamed product. One rule for
-- the walk and the overlay's reader, so an enchant is never offered a craft press or stored.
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
            -- MoP nests "subheader" categories under a header; neither is a recipe, and
            -- both count as headers.
            bump(result, "header")
            -- A shut category hides its recipes and no filter read reports it, so the walk
            -- counts it (`collapsedHeaders`, outside the partition). An unanswered
            -- expansion flag is not an open one, as in CraftQueue.lua's `noteCollapsed`.
            if expanded == false or expanded == nil or expanded == 0 then
                result.collapsedHeaders = (result.collapsedHeaders or 0) + 1
            end
        else
            local row = { index = index, name = name, family = "legacy", learned = true }
            local madeOk, minMade = BBB.ClientCallAll(_G.GetTradeSkillNumMade, index)
            row.resultQty = madeOk and readQty(minMade) or nil
            row.resultItemId =
                itemIdFromLink(BBB.ClientCall(_G.GetTradeSkillItemLink, index))
            -- A product the client named with no made count: the menu costs it and
            -- never values it as one (the overlay's own reader says the same), because
            -- a five-flask recipe valued as one flask shows a wrong profit.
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

-- A slot's per-reagent quantities (`variableQuantities`, both modern clients'
-- CraftingReagentSlotSchematic): Blizzard's form reads a tier's own count through
-- ProfessionsUtil GetQuantityRequired, the slot's `quantityRequired` where the reagent is
-- not named. One tier alone fills the slot at its own count. A one-reagent slot takes its
-- count as the slot's; a tier slot whose counts differ keeps `tierQty` [itemId] = count.
local function variableQuantities(entry, slot)
    local list = type(slot) == "table" and slot.variableQuantities or nil
    if type(list) ~= "table" or entry.itemId == nil or entry.qty == nil then return end
    local allowed = { [entry.itemId] = true }
    for _, other in ipairs(entry.alternatives or {}) do allowed[other] = true end
    local counts, differs = nil, false
    for _, pair in ipairs(list) do
        local reagent = type(pair) == "table" and pair.reagent or nil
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

-- A slot is pinned when its allowed set is exactly one item id; anything else makes the
-- recipe several costs, and the flag stops a compiler emitting an executable task for it.
-- A quality slot enters the material list as its first tier with the rest as
-- `alternatives`; an optional or finishing slot (`required == false`) stays out, and
-- `optionalSlot` says one was left out of the cost.
local function readModernSchematic(row, schematic)
    row.reagents = {}
    if type(schematic) ~= "table" then
        row.reagentsUnreadable = true
        return
    end
    row.resultQty = readQty(schematic.quantityMin)
    row.resultItemId = readItemId(schematic.outputItemID)
    if not row.resultItemId and type(schematic.outputItemInfo) == "table" then
        row.resultItemId = readItemId(schematic.outputItemInfo.itemID)
    end

    local slots = schematic.reagentSlotSchematics
    if type(slots) ~= "table" then
        row.reagentsUnreadable = true
        return
    end
    local count = readCount(#slots) or 0
    for index = 1, count do
        local slot = slots[index]
        local allowed = type(slot) == "table" and slot.reagents or nil
        if type(allowed) ~= "table" or #allowed ~= 1 then row.hasUnpinnedSlot = true end
        if type(slot) == "table" and slot.required == false then
            row.hasUnpinnedSlot = true
            row.optionalSlot = true
        else
            local first = type(allowed) == "table" and allowed[1] or nil
            local itemId = type(first) == "table" and readItemId(first.itemID) or nil
            local qty = type(slot) == "table" and readQty(slot.quantityRequired) or nil
            local alternatives = nil
            if type(allowed) == "table" then
                for tier = 2, #allowed do
                    local entry = allowed[tier]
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

-- What a modern recipe makes: an enchant (the schematic's `recipeType` Enchant, as
-- Blizzard's form decides `isEnchant`; `isEnchantingRecipe` also marks item recipes such
-- as rods, so it is read only where no type is stated) has a cost and nothing to sell;
-- salvage, gathering, dummy and recraft are not crafts from a material list; the rest
-- make an item. Type values come off `Enum` where published, else the documented ones.
local RECIPE_TYPE_FALLBACK = { Salvage = 2, Enchant = 3, Gathering = 4 }

local function recipeTypeValue(name)
    local enum = rawget(_G, "Enum")
    local types = type(enum) == "table" and rawget(enum, "TradeskillRecipeType") or nil
    local value = type(types) == "table" and rawget(types, name) or nil
    if type(value) == "number" then return value end
    return RECIPE_TYPE_FALLBACK[name]
end

local function modernKind(info, schematic)
    if type(info) == "table" and (info.isSalvageRecipe == true
        or info.isGatheringRecipe == true or info.isDummyRecipe == true
        or info.isRecraft == true) then
        return "none"
    end
    local recipeType = type(schematic) == "table" and schematic.recipeType or nil
    if recipeType ~= nil and (recipeType == recipeTypeValue("Salvage")
        or recipeType == recipeTypeValue("Gathering")) then
        return "none"
    end
    local enchant
    if recipeType ~= nil then
        enchant = recipeType == recipeTypeValue("Enchant")
    else
        enchant = type(info) == "table" and info.isEnchantingRecipe == true
    end
    if enchant then return "target" end
    return "item"
end

-- The product's item id where the schematic carried none (`outputItemID` is nilable on
-- both modern clients), through `GetRecipeOutputItemData` as Blizzard's form does. Only
-- for a recipe that makes an item.
local function modernOutputFallback(api, row, kind)
    if row.resultItemId or kind ~= "item" or not row.recipeID then return end
    local output = BBB.ClientCall(api.GetRecipeOutputItemData, row.recipeID)
    if type(output) ~= "table" then return end
    row.resultItemId = readItemId(output.itemID) or itemIdFromLink(output.hyperlink)
end

local function readModernRow(api, id, info, learned)
    local row = { recipeID = id, family = "modern", learned = learned,
        name = type(info.name) == "string" and info.name or nil }
    local schematic = BBB.ClientCall(api.GetRecipeSchematic, id, false)
    readModernSchematic(row, schematic)
    local kind = modernKind(info, schematic)
    -- An enchant keeps its row, unclassified, so the store and the character's
    -- recipe index still take it: the client answers a recipe's type only while
    -- its profession is loaded, and the menu costs this row long after.
    if kind == "target" then row.castsOnTarget = true end
    modernOutputFallback(api, row, kind)
    -- `quantityMin` is a required schematic field; a product named with no
    -- count is costed and never valued as one (`readModernRecipe`'s rule).
    if kind == "item" and row.resultItemId ~= nil and row.resultQty == nil then
        row.qtyUnknown = true
    end
    assignKey(row)
    return row, kind
end

local function readModernRows(result, api, ids, ceiling, first)
    local count = #ids
    if count > first + ceiling - 1 then count = first + ceiling - 1 end
    for i = first, count do
        local id = readSpellId(ids[i])
        local info = id and BBB.ClientCall(api.GetRecipeInfo, id) or nil
        local learned
        if type(info) == "table" then learned = info.learned end
        if not id or type(info) ~= "table" then
            bump(result, "unreadable")
        elseif learned == nil then
            -- Fail-closed in the direction that loses everything: a client that
            -- enumerates and cannot say what is learnt stores nothing rather than
            -- storing somebody else's recipe book.
            bump(result, "unreadableLearned")
        elseif learned == false then
            bump(result, "unlearnt")
            -- Kept apart from `rows`, which alone the store, the index and the upload read.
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

-- The separate enchanting API on the oldest clients. An entry whose result does not
-- resolve to an item is target-bound and never stored (unreadable fails closed). One that
-- makes an item reads its materials' ids through `GetCraftReagentItemLink(index, slot)`,
-- as Blizzard's CraftUI does; a slot that does not resolve stops the row.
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
                -- TBC's CraftUI reads `GetCraftNumMade`; a count it does not give is
                -- unknown. Vanilla has no such call and makes one.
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
-- Account-wide, one entry per schematic: the client publishes a bill of materials only
-- while a profession window is open. Recency is one `<generation>@<characterKey>` string
-- per sweep, so the recency table costs a handful of constants, not one per row.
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

-- Retail and WoW Forever stamp a row only with an owner (IdentityRepair.lua's
-- `KnownCharacterKey`). A sweep by a character that cannot be named yet leaves each row's
-- stamp as it was and holds its generation here, key -> generation, for `landStamps` to
-- write once the character is named; meanwhile the rows count as this character's.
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

-- Whether this key may be taken to make room, re-read at eviction time: never a row this
-- sweep wrote or refreshed, nor one of the character being captured (else every alt login
-- would evict what the last one stored).
local function evictable(state, key)
    local generation, owner = parseStamp(state.section.schematicsSeen[key])
    if generation and generation == state.generation then return false end
    if state.characterKey and owner == state.characterKey then return false end
    if stampsHeld[key] then return false end
    return true
end

-- Least-recently-seen first, the key breaking ties so the victim never follows `pairs`
-- order. Built once per capture and re-checked on the way out.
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
                -- Full of rows nothing may take: the sticky flag says the store is not a
                -- complete answer, which stays true after a later sweep fits.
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

-- The store's generation, and the one at which a stored row's bytes last changed as far as this
-- session saw: a capture that writes every row as it stood moves the first (each row's stamp
-- names it) and not the second.
local unchanged = { generation = nil, since = nil }

--- The schematic store's generation as a reader of its rows sees it: it moves where a stored
--- row was written, changed or taken, not where a capture wrote each row back as it stood.
--- nil where there is no store.
function BBB:CraftSchematicsChangedAt()
    local section = professionsSection(false)
    local now = section and readCount(section.schematicsGeneration) or nil
    if now ~= nil and unchanged.generation == now then return unchanged.since end
    return now
end

-- ── The capture ─────────────────────────────────────────────────────────────

-- BBB:CaptureCraftSchematics(options) -> result. `options`: `limit`, `startIndex` (to
-- page), `family`, `sawListUpdate`, and `unlearned`, at most how many of a modern
-- window's unlearned recipes to read into `result.unlearned`. The store takes every row
-- with a travelling key and a complete material list; every row still comes back in
-- `result.rows` for the view.
function BBB:CaptureCraftSchematics(options)
    options = type(options) == "table" and options or {}
    local result = {
        rows = {}, read = 0, stored = 0, evicted = 0, truncated = false,
        skipped = { header = 0, unlearnt = 0, unreadableLearned = 0, unreadable = 0,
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
        if api then readModernRows(result, api, ids, ceiling, first) end
        -- The exhaustive half of the learnt probe: a sample that answered
        -- optimistically is settled here, and the fallback is the same one the
        -- verdict would have taken.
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
    -- `read` plus the walk's four counters (`header`, `unlearnt`, `unreadableLearned`,
    -- `unreadable`) partition the window: one per index, exactly once.
    result.read = #result.rows

    -- The storability counters are a subset of `read`, not a continuation: a pager adds
    -- `read` to the walk's four only (Professions.lua's `UNPRODUCED_REASONS`).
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

    -- The store is account-wide and the wire object is per character, so exactly
    -- one snapshot in a batch may carry the block: the character whose sweep last
    -- wrote it. A sweep that stored nothing does not claim it.
    if result.stored > 0 and characterKey then
        section.schematicsOwner = characterKey
    end
    return result
end

-- ── One recipe, read where the player is looking ────────────────────────────
-- CraftOverlay.lua's readers: one recipe by its window's address, read-only. The record:
-- family, ref, name, recipeID, key, learned, produces ("item" | "target" | "unknown" |
-- "none"), outputItemId, outputQty, reagents (required slots only), optionalSlot (an
-- optional or finishing slot was left out), readable, altVerb.
-- No recipe answers nil and "header", "unreadable", "not_enchanting" or "no_family".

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

local function recordFrom(row, ref)
    local reagents = {}
    for index, entry in ipairs(row.reagents or {}) do
        reagents[index] = { itemId = entry.itemId, qty = entry.qty,
            alternatives = copyAlternatives(entry.alternatives),
            tierQty = copyCounts(entry.tierQty), name = entry.name }
    end
    return {
        family = row.family, ref = ref, name = row.name, recipeID = row.recipeID,
        key = row.key, learned = row.learned == true, produces = row.produces,
        outputItemId = row.resultItemId, outputQty = row.resultQty,
        qtyUnknown = row.qtyUnknown == true,
        optionalSlot = row.optionalSlot == true,
        reagents = reagents,
        readable = not (row.reagentsUnreadable or row.tooManyReagents),
        altVerb = row.altVerb,
    }
end

local function readLegacyRecipe(index)
    local at = positiveId(index)
    if not at then return nil, "unreadable" end
    if type(_G.GetTradeSkillInfo) ~= "function" then return nil, "no_family" end
    local ok, name, skillType, _, _, altVerb = BBB.ClientCallAll(_G.GetTradeSkillInfo, at)
    if not ok or type(name) ~= "string" or name == "" then return nil, "unreadable" end
    if skillType == "header" or skillType == "subheader" then return nil, "header" end
    local row = { index = at, name = name, family = "legacy", learned = true }
    local madeOk, minMade = BBB.ClientCallAll(_G.GetTradeSkillNumMade, at)
    row.resultQty = madeOk and readQty(minMade) or nil
    -- Every legacy trade skill window says how many one craft makes. Where this one
    -- did not, the count is unknown, never one: a multi-output recipe valued as one
    -- item would show a wrong profit.
    if row.resultQty == nil then row.qtyUnknown = true end
    row.resultItemId = itemIdFromLink(BBB.ClientCall(_G.GetTradeSkillItemLink, at))
    row.recipeID = spellIdFromLink(BBB.ClientCall(_G.GetTradeSkillRecipeLink, at))
    legacyProduces(row, altVerb)
    readLegacyReagents(row, at)
    assignKey(row)
    return recordFrom(row, at)
end

-- The craft window serves Enchanting and Beast Training; Blizzard's CraftUI asks
-- `CraftIsEnchanting()` before drawing materials. Fails closed on no answer.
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
    local row = { index = at, name = name, family = "craft", learned = true }
    local link = BBB.ClientCall(_G.GetCraftItemLink, at)
    row.resultItemId = itemIdFromLink(link)
    if row.resultItemId then
        row.produces = "item"
        -- TBC reads `GetCraftNumMade`; Vanilla has none and makes one at a time, so the
        -- count stays unstated there. Where the call exists and does not answer, unknown.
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
    return recordFrom(row, at)
end

-- The level a Retail recipe is read at, where the caller names one: the form's dropdown
-- level, which Blizzard's form reads its schematic at. A positive integer or nil.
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
    local info = BBB.ClientCall(api.GetRecipeInfo, id)
    if type(info) ~= "table" then return nil, "unreadable" end
    local row = { recipeID = id, family = "modern",
        name = type(info.name) == "string" and info.name ~= "" and info.name or nil,
        -- Exactly true: an unreadable flag is not "learnt" (Retail lists recipes the
        -- character does not know in the same window).
        learned = info.learned == true }
    local level = recipeLevelOf(opts)
    local schematic
    if level ~= nil then
        schematic = BBB.ClientCall(api.GetRecipeSchematic, id, false, level)
    else
        schematic = BBB.ClientCall(api.GetRecipeSchematic, id, false)
    end
    readModernSchematic(row, schematic)
    local kind = modernKind(info, schematic)
    if kind == "target" or kind == "none" then
        row.resultItemId = nil
        row.produces = kind
    else
        modernOutputFallback(api, row, kind)
        row.produces = row.resultItemId and "item" or "unknown"
        -- `quantityMin` is a required schematic field; a product named with no count
        -- (the field missing, or the schematic unread while the output data named the
        -- item) is unknown, never one, as in the legacy and craft readers.
        if row.produces == "item" and row.resultQty == nil then row.qtyUnknown = true end
    end
    assignKey(row)
    return recordFrom(row, id)
end

local RECIPE_READERS = {
    legacy = readLegacyRecipe,
    craft = readCraftRecipe,
    modern = readModernRecipe,
}

--- One recipe of the open profession window by its family's address, as the record
--- above, or nil and why. Read-only. `opts.recipeLevel` reads a modern recipe at that level.
function BBB:CraftReadRecipe(family, ref, opts)
    local reader = RECIPE_READERS[family]
    if reader == nil then return nil, "no_family" end
    local ok, record, reason = pcall(reader, ref, opts)
    if not ok then return nil, "unreadable" end
    return record, reason
end

--- Whether the recipe at a family's address is cast on a target (an enchant) rather than
--- made: the click-time half of `legacyProduces` / `modernKind`, so the craft adapter can
--- refuse one inside the click. False where the client answers nothing.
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
        local info = BBB.ClientCall(api.GetRecipeInfo, id)
        if type(info) ~= "table" then return false end
        local schematic = BBB.ClientCall(api.GetRecipeSchematic, id, false)
        return modernKind(info, schematic) == "target"
    end
    return false
end

-- ── Accessors ───────────────────────────────────────────────────────────────

-- One schematic, decoded. Reads the section without creating it, so a client that never
-- opened a profession window keeps no empty table in its saved file.
function BBB:CraftSchematicFor(key)
    if type(key) ~= "string" then return nil end
    local section = professionsSection(false)
    if not section or type(section.schematics) ~= "table" then return nil end
    return decodeSchematic(section.schematics[key])
end

--- IdentityRepair.lua's pass once the realm is known (`ctx` is its context): this
--- session's held stamps are written with the character's key. On an established identity
--- a stamp an earlier build wrote naming this character under the realm placeholder
--- ("<generation>@<REGION>/UnknownRealm/<Name>"), and the store's owner so named, take its
--- key where no character of the name stands anywhere else; a stamp with no owner at all
--- ("<generation>@") takes it only where the account's roster names this character alone,
--- since any character's sweep could have written it. Answers how many stamps it wrote.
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

-- The whole store, decoded, for the upload arm — plus the two facts that travel
-- with it: which character owns the block, and whether the account has observed
-- more schematics than the store can hold.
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
