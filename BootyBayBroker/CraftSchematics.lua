-- CraftSchematics.lua — the client READER for crafting, on every flavor.
--
-- Three jobs, and nothing else: decide which client API family actually answers on
-- this client, resolve one profession row into a recipe key plus its bill of
-- materials, and keep the bounded account-wide store of observed schematics that
-- the in-game materials view and the profession upload arm both read.
--
-- WHY IT SITS IN EVERY TOC. It uploads nothing, joins no lane and issues no server
-- request — the justification scripts/tests/verify-toc-manifests.test.mjs already
-- writes for Probe.lua, applied unchanged. addon/tests/test_craft_schematics
-- mechanises that claim over this source rather than restating it, so a route to a
-- lane acquired here fails the suite in the commit that adds it.
--
-- LOAD POSITION: after Containers.lua, whose ONE item-link parser resolves every
-- reagent and result id below, and before Locales\enUS.lua with the rest of the
-- block. The first half is a correctness property — a module loading ahead of the
-- parser it uses would find a nil — and the second is this addon's oldest label
-- hazard, which this file simply stays clear of by printing nothing at all.
--
-- WHAT IT DOES NOT DO. It never opens, closes, filters or narrows the player's own
-- profession window: it records what the player has on screen. The filtered
-- enumeration on the modern side is deliberately not read either — it honours the
-- player's own UI filters, which re-introduces on the modern side exactly the
-- dependence the legacy walk's view token exists to record. And it registers no
-- events: the sweep that decides WHEN to read is the profession collector's, which
-- owns the debounce and the per-turn budget; this file is the read it drives.
--
-- CLIENT SURFACE. Every read goes through BBB.ClientCall / BBB.ClientCallAll, so an
-- absent global and one that raises are the same observation, and every count that
-- bounds a `for` is shape-checked before use: `tonumber` hands 1/0 and 0/0 straight
-- back and both are truthy, so `for i = 1, inf` inside an event handler never ends
-- and never reports.

local ADDON_NAME, BBB = ...

-- Value ceilings, held here rather than taken from the client: they are the
-- grammar the stored key and the wire object are bounded by (`s:<int4>` /
-- `i:<seven digits>`, quantities 1..1000), and a value outside one of them is a
-- misread rather than a large recipe.
local MAX_SPELL_ID = 2147483647
local MAX_ITEM_ID = 9999999
local MAX_QTY = 1000

-- ── Shape checks ────────────────────────────────────────────────────────────

-- A COUNT the client just answered with, held to the shape a count can have. The
-- five clauses each reject a different value and each is load-bearing:
-- `not n` catches a string or a value tonumber cannot coerce, `n ~= n` catches a
-- NaN (truthy, and it defeats every comparison it is fed to), `n < 0` collapses a
-- walk, `n >= math.huge` never ends it, and integrality walks a prefix. The idiom
-- is Mail.lua's readCount and OwnedAuctions.lua's ownedCount, unchanged.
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

-- The two caps live in Constants.lua, the first file in every TOC, and are read
-- at CALL time: the schematic cap is the designated give if the constant-table
-- re-measurement says the store does not fit, so a value latched at load would
-- make lowering it a code change. An unreadable cap answers zero and the store
-- takes nothing — the direction that keeps a broken constant a visible empty
-- surface rather than an unbounded saved file.
local function schematicCap()
    return readCount(BBB.PROFESSIONS_MAX_OBSERVED_SCHEMATICS) or 0
end

local function reagentCap()
    return readCount(BBB.PROFESSIONS_MAX_SCHEMATIC_REAGENTS) or 0
end

local function scanCeiling(options)
    local ceiling = readCount(BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE) or 0
    local asked = options and readCount(options.limit)
    if asked and asked < ceiling then return asked end
    return ceiling
end

-- Where in the family's own list this read starts. ONE index, defaulting to the
-- first row, so a caller that passes nothing reads exactly what it always did.
--
-- It exists because the row ceiling alone cannot PAGE a list: a caller that
-- re-asked for the same window would read the same rows forever, and one that
-- grew the window each turn would re-read every row it had already taken — which
-- turns a four-hundred-row line into eighty thousand client calls and puts the
-- last turn's whole list back into one frame. A window is `[startIndex,
-- startIndex + limit - 1]`, and a window that covers fewer rows than it asked for
-- is the end of the list.
local function scanStart(options)
    local first = options and readCount(options.startIndex)
    if not first or first < 1 then return 1 end
    return first
end

local function probeRows()
    return readCount(BBB.PROFESSIONS_LEARNED_PROBE_ROWS) or 0
end

-- ── Links ───────────────────────────────────────────────────────────────────

-- Through Containers.lua's single parser rather than a local `item:(%d+)` match:
-- that pattern silently truncates an unreadable payload into a shorter well-formed
-- one, and this addon already owns the read that refuses instead. Only the BASE id
-- is taken — a schematic's material list is item ids, and a random-suffix variant
-- is not a different material.
local function itemIdFromLink(link)
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if type(parse) ~= "function" then return nil end
    local ok, id = pcall(parse, link)
    if not ok then return nil end
    return readItemId(id)
end

-- A RECIPE's own link is a spell, not an item: the Classic recipe link is an
-- `enchant:` hyperlink carrying the spell id, which is the first identity tier and
-- the only one a compiled task can address. A reader that stored this where an item
-- key belongs stores a key nothing can price.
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
-- One ASCII string per schematic: `<resultItemId>:<resultQty>|<id>:<q>,<id>:<q>`,
-- with either half of the head EMPTY where the client did not answer. The form is
-- the profession payload's own decision for recipe ids, reused rather than
-- re-invented, and the reason is the PUC 5.1 constant table: at the shipped cap a
-- numeric form costs roughly eighteen thousand slots against the 262 143 a chunk
-- allows, while a key plus one joined string costs two per schematic. Crossing that
-- ceiling does not truncate the saved file — it makes the whole file fail to
-- compile.
--
-- An empty field is not a zero. A quantity read as one where the client said
-- nothing overstates unit cost by the multiple on every multi-output recipe, with
-- a number nothing downstream can question.
--
-- A QUALITY slot is `<id>/<id>/<id>:<q>`: every tier the slot accepts, first tier
-- first. Counting only the first is what told a player holding rank 3 herbs they
-- were short of rank 1 ones.
local function encodeSchematic(row)
    local parts = {}
    for i = 1, #row.reagents do
        local reagent = row.reagents[i]
        local ids = { ("%d"):format(reagent.itemId) }
        for _, alternative in ipairs(reagent.alternatives or {}) do
            ids[#ids + 1] = ("%d"):format(alternative)
        end
        parts[i] = ("%s:%d"):format(table.concat(ids, "/"), reagent.qty)
    end
    return ("%s:%s|%s"):format(
        row.resultItemId and tostring(row.resultItemId) or "",
        row.resultQty and tostring(row.resultQty) or "",
        table.concat(parts, ","))
end

-- The reverse, and strict on purpose: the store is read back off disk, where a
-- hand edit, a partial recovery or an older writer can have left anything. A
-- decoder that took the readable half of a broken row would hand the materials view
-- a shorter recipe and price the craft cheaper than it is — the direction that
-- queues a losing craft. Anything that does not parse whole is absent.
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
            local idField, qtyPart = pair:match("^([%d/]+):(%d+)$")
            if not idField then return nil end
            local ids = {}
            for field in (idField .. "/"):gmatch("([^/]*)/") do
                local id = readItemId(field)
                if not id then return nil end
                ids[#ids + 1] = id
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
                alternatives = alternatives }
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

-- Whether this client can answer the ONE field the learnt filter needs. The modern
-- enumeration includes unlearnt recipes by construction, so a client that cannot
-- say which are learnt cannot be walked at all: every row would be skipped and the
-- line would store zero recipes while the enumeration is non-empty. That state has
-- its own name, and it is a different fact from "this character knows nothing".
--
-- Bounded to a sample rather than the whole id space, because this runs on every
-- verdict and the space is thousands wide; the CAPTURE settles the same question
-- exhaustively on its way past, and falls back the same way if the sample was
-- optimistic.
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

-- BBB:CraftReadFamily(hint) -> family, detail
--
--   family  "modern" | "legacy" | "craft" | "none"
--   detail  what the verdict was made of: modernPresent / modernLive / legacyLive /
--           craftLive / learnedReadable / enumerated, plus `diagnostic` naming the
--           fallback when one was taken.
--
-- LIVENESS, never symbol presence, and never the flavor. Scanner.lua:3131-3133
-- records that the legacy globals stay EXPORTED on a client running the modern
-- auction house, so `type(_G.X) == "function"` answers "does this build publish it",
-- not "is this system live here" — and the same client binary is shared across the
-- Classic flavors, so a flavor table would be wrong on whichever one moves next.
--
-- The readiness read is treated as a VETO rather than as a requirement: a client
-- that says `false` is not ready, while one that does not publish the call at all
-- has said nothing, and there the non-empty enumeration is the evidence. Requiring
-- a `true` would disarm every client that answers the enumeration and not the
-- readiness flag. `hint.sawListUpdate` lets the sweep that watches the list events
-- supply the other half of the documented signal.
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
        local ready = BBB.ClientCall(api.IsTradeSkillReady)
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
-- ONE reader for the whole crafting family. `Crafting.lua` names the open window in
-- its banner and orders its queue by it, and `CraftAdapter.lua` refuses a craft on it
-- (condition 5): two copies of this read disagreed with the client in the same way
-- twice, so there is one, here, beside the other client reads.
--
-- A STRING IS NOT AN OPEN WINDOW. Three families answer this question and each has
-- its own way of saying "none":
--
--   * MODERN (Retail 12.x, WoW Forever 1.60): `C_TradeSkillUI.GetChildProfessionInfo()`,
--     falling back to `GetBaseProfessionInfo()` where the child's `professionID` is
--     0, and naming the window `parentProfessionName or professionName` — Blizzard's
--     own `Professions.GetProfessionInfo()`, read off the live and forever branches.
--     A window that is not open answers the same shape with `professionID` 0. The
--     `C_TradeSkillUI.GetTradeSkillLine` / `GetTradeSkillLineInfoByID` pair this read
--     used before exists on no client at all, which left the craft family unable to
--     name a Retail or Forever window and therefore unable to run there.
--   * LEGACY (every Classic client): `GetTradeSkillLine()` answers `name, rank,
--     maxRank`, and with no trade-skill window open it answers the literal "UNKNOWN"
--     and a 0/0 rank pair rather than nil (warcraft.wiki.gg API_GetTradeSkillLine).
--     Taking any string for an open window read a shut one as a profession called
--     "UNKNOWN".
--   * CRAFT (Vanilla and TBC enchanting): `GetCraftDisplaySkillLine()`, the same
--     tuple, held to the same test. It is asked only once the trade-skill window has
--     said it is shut — with only the enchanting window open, that is its answer.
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

-- The window's name first, and then the CHILD line's own name where it has one
-- apart from that. Retail names each expansion child for its expansion ("Khaz Algar
-- Alchemy" under "Alchemy"), and Professions.lua files the window's recipes on that
-- child line (`lineIdForWindow`), so the child's name is the one a plan's
-- `recipe.profession` carries. WoW Forever's children carry the parent's own name
-- and the base fallback has no parent at all: both answer one name.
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

-- BBB:CraftOpenLineNames() -> `CraftOpenLine`'s answer, and the open window's CHILD
-- line name where a modern client names it apart from the window (nil otherwise).
-- The local stores key by the first; a plan task names whichever line its recipe
-- was captured on, so a plan row is on the open window when it names EITHER.
function BBB:CraftOpenLineNames()
    local name, child = modernLine()
    if name ~= nil then return name, child end
    return tupleLine(_G.GetTradeSkillLine) or tupleLine(_G.GetCraftDisplaySkillLine), nil
end

-- ── Which containers are carried ────────────────────────────────────────────
--
-- A craft consumes what is in the player's bags, so the crafting family's container
-- walks (Crafting.lua's `BBB:CraftCarried`, CraftAdapter.lua's snapshot) read the
-- backpack, the equipped bag slots and the reagent bag where the client has one —
-- derived through Containers.lua's ceilings exactly as Locations.lua's
-- `carriedContainers` derives its list. A fixed 0..5 read bag 5 on every Classic
-- client, where it is the FIRST BANK BAG (Containers.lua's bank walk starts at
-- NUM_BAG_SLOTS + 1 there) and is readable at a banker: a bank bag's stacks passed
-- the materials condition, its free slots passed the bag-space one, and the client
-- then refused the craft for a missing reagent.
--
-- BBB:CraftCarriedBags() -> the carried container ids, backpack first.
function BBB:CraftCarriedBags()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = (type(containers) == "table"
        and containers.bagSlotCount(_G.NUM_BAG_SLOTS)) or 4
    for index = 1, count do bags[#bags + 1] = index end
    if type(containers) == "table" and containers.hasReagentBag() then
        -- THE TYPE at both depths: `Enum` is an ordinary global any addon in the chain
        -- can assign. An absent or poisoned index takes the slot after the bags, which
        -- is where every client that has a reagent bag puts it.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and containers.containerIndex(bagIndex.ReagentBag) or nil
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

-- ── One row ─────────────────────────────────────────────────────────────────

-- Three identity tiers, and only the first two travel. A localized name does not
-- fit an ASCII key, the catalog's name column is English, and a click-time match on
-- a display name is exactly the guess the key grammar exists to remove — so the
-- name tier lives here and in the materials view's own rendering, and never in the
-- store, the payload or a compiled task.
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

-- What a legacy list row makes, from the list's own answers. MoP Classic lists
-- enchants in this window: a row with a verb ("Enchant") and no product link is cast
-- on gear chosen after it, and a row with neither is a product the client did not
-- name — two different sentences, so two different words. ONE rule for the walk the
-- menu and the store read and for the overlay's own reader, so a row the overlay
-- prices as an enchant is never offered a craft press or stored as a recipe.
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
            -- MoP nests a "subheader" category under a header (its
            -- Blizzard_TradeSkillUI/Mists list); neither is a recipe. Counted with
            -- the headers, so the walk's partition of the window keeps one counter
            -- per kind of index a pager has to account for.
            bump(result, "header")
            -- A SHUT category hides its recipes from the list, which no filter read
            -- reports, so the walk says it met one (`collapsedHeaders`, outside the
            -- partition above: it counts headers already counted). An expansion flag
            -- the client did not answer is not an open one — CraftQueue.lua's
            -- `noteCollapsed` reads the flag the same way.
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

-- A reagent slot is PINNED when its allowed set is exactly one item id. Anything
-- else — a quality-tiered slot that accepts three, an optional or finishing slot,
-- or a slot whose shape is unreadable — makes the recipe several distinct costs,
-- and the flag is what stops a compiler emitting an executable task for it with the
-- click-time refusal as the only backstop.
--
-- The MATERIAL LIST is what the recipe needs, and the two unpinned shapes enter it
-- differently. A quality slot enters as its first tier with every other tier beside
-- it (`alternatives`), because a player holding rank 3 herbs HAS the material and a
-- list naming rank 1 alone told them they were short. An optional or finishing slot
-- (`required == false`) is not a material the recipe needs at all, so it stays out
-- of the list — the flag above still records that the recipe has one.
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
            row.reagents[#row.reagents + 1] =
                { itemId = itemId, qty = qty, alternatives = alternatives }
            if not itemId or not qty then row.reagentsUnreadable = true end
            if #row.reagents > reagentCap() then
                row.tooManyReagents = true
                return
            end
        end
    end
end

-- What a modern recipe MAKES, beyond the material list. Three kinds the price math
-- treats differently, read off the recipe info and the schematic both clients
-- publish (TradeSkillUITypesDocumentation.lua on the live and forever branches):
--
--   * an ENCHANT (the schematic's `recipeType` Enchant) is cast on gear chosen after
--     it, so it has a cost and no product to sell — even where the client names a
--     vellum scroll, which is a different recipe's worth. The schematic's type decides,
--     as it does in Blizzard's own schematic form (`isEnchant` in
--     ProfessionsRecipeSchematicFormMixin, forever and live branches), because
--     `isEnchantingRecipe` may mark the Enchanting profession's ITEM recipes too — a
--     rod, a wand, an oil — and those have a product to sell. The flag is read only
--     where the schematic states no type;
--   * a SALVAGE, GATHERING, DUMMY or RECRAFT recipe is not a craft from a material
--     list at all, and no cost/value arithmetic describes it;
--   * everything else makes an item.
--
-- The recipe-type values are the documented enum's, read off `Enum` where the client
-- publishes it and taken from the documentation where it does not.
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

-- The product's item id where the schematic did not carry one. `outputItemID` is
-- NILABLE on both modern clients, and the in-client check that would say how often a
-- live schematic omits it (CRAFT-23 C-CS1) is still owed; Blizzard's own schematic
-- form names the product through `GetRecipeOutputItemData`, whose `itemID` is nilable
-- too and whose `hyperlink` is the other half. Only for a recipe that makes an item:
-- an enchant's answer is not a thing this recipe sells.
local function modernOutputFallback(api, row, kind)
    if row.resultItemId or kind ~= "item" or not row.recipeID then return end
    local output = BBB.ClientCall(api.GetRecipeOutputItemData, row.recipeID)
    if type(output) ~= "table" then return end
    row.resultItemId = readItemId(output.itemID) or itemIdFromLink(output.hyperlink)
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
        else
            local row = { recipeID = id, family = "modern", learned = true,
                name = type(info.name) == "string" and info.name or nil }
            local schematic = BBB.ClientCall(api.GetRecipeSchematic, id, false)
            readModernSchematic(row, schematic)
            local kind = modernKind(info, schematic)
            -- An ENCHANT keeps its row, unclassified, so the store still takes it (issue
            -- #518's open decision); the walk's reading rides on the row instead, and
            -- the character's recipe index keeps it (CraftQueue.lua), because the
            -- client answers a recipe's type only while its profession is the loaded
            -- one and the menu costs this row long after.
            if kind == "target" then row.castsOnTarget = true end
            modernOutputFallback(api, row, kind)
            -- `quantityMin` is a required schematic field; a product named with no
            -- count is costed and never valued as one (`readModernRecipe`'s rule).
            if kind == "item" and row.resultItemId ~= nil and row.resultQty == nil then
                row.qtyUnknown = true
            end
            assignKey(row)
            result.rows[#result.rows + 1] = row
        end
    end
end

-- The separate enchanting API on the oldest clients. An enchant leaves no item
-- behind — the cast applies to a target chosen after it — so an entry whose result
-- link does not resolve to an item is target-bound, no craft task can express it,
-- and it is never stored. Where the classification is unreadable the entry is
-- treated as target-bound: absence fails closed.
--
-- An entry that DOES produce an item (an oil, a wand, a rod, Enchanted Leather) is
-- an ordinary recipe and is read like one. Its materials' item ids come off
-- `GetCraftReagentItemLink(index, slot)`, the read Blizzard's own Vanilla and TBC
-- CraftUI makes for every reagent slot; the name/texture/count tuple beside it has
-- no id, which is why this reader once took the whole family for unstorable. A slot
-- whose link or count does not resolve stops the row, as it does on the legacy walk.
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
                -- TBC's CraftUI reads `GetCraftNumMade` for its count, and a count it
                -- does not give is unknown (costed, never valued as one); Vanilla's
                -- client has no count to give and its window makes one. Stated, so a
                -- stored row's empty count always means "not given".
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
-- Account-wide, one entry per schematic, because four flavors have no catalog and
-- there an id alone can never be costed — and on every flavor the local materials
-- view needs a bill of materials the client only publishes while a profession
-- window is open.
--
-- Recency is stamped as `<generation>@<characterKey>`: ONE string shared by every
-- schematic a single sweep touched, so the recency table costs a handful of string
-- constants rather than one per row. It carries both facts the eviction rule needs
-- — how old a row is, and whose sweep last saw it.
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

-- Whether this key may be taken to make room. Two protections, both re-read at the
-- moment of eviction rather than trusted from when the candidate list was built:
-- a row this sweep just wrote or refreshed, and a row belonging to the character
-- being captured. Without the second, every alt login would re-observe what it had
-- just stored and the compile would answer "cost unresolvable" for a different
-- subset after each one.
local function evictable(state, key)
    local generation, owner = parseStamp(state.section.schematicsSeen[key])
    if generation and generation == state.generation then return false end
    if state.characterKey and owner == state.characterKey then return false end
    return true
end

-- Least-recently-seen first, with the key as a deterministic tie-break: every row a
-- single sweep touched shares one generation, so without it the victim among equals
-- would follow `pairs` order and differ between runs. Built once per capture and
-- re-checked on the way out.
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
    if state.section.schematics[key] == nil then
        if state.count >= state.cap then
            if not evictOne(state) then
                -- The store is full of rows nothing may take, which is a state with
                -- copy rather than a silent stop. The flag is STICKY: it says "this
                -- store is not a complete answer", which stays true after a later
                -- sweep happens to fit.
                state.section.schematicsTruncated = true
                state.result.truncated = true
                return false
            end
        end
        state.count = state.count + 1
    end
    state.section.schematics[key] = encodeSchematic(row)
    state.section.schematicsSeen[key] = state.stamp
    return true
end

-- ── The capture ─────────────────────────────────────────────────────────────

-- BBB:CaptureCraftSchematics(options) -> result
--
--   options  optional: `limit` lowers the walk ceiling for one call, `startIndex`
--            moves its first row so a caller can PAGE a long line across turns,
--            `family` forces one (the enchanting window is its own sweep),
--            `sawListUpdate` passes the list-settled signal the sweep watches for.
--   result   family, diagnostic, rows (every row read, headers excluded), read,
--            stored, evicted, truncated, and a `skipped` count per refusal reason;
--            a legacy walk adds `collapsedHeaders`, how many of its headers were
--            shut, where it met any.
--
-- The store is written for every row whose key is one of the two travelling tiers
-- and whose material list is complete. Everything else still comes back in `rows`,
-- because a recipe the store cannot key is still a recipe the materials view can
-- render from the window the player has open.
function BBB:CaptureCraftSchematics(options)
    options = type(options) == "table" and options or {}
    local result = {
        rows = {}, read = 0, stored = 0, evicted = 0, truncated = false,
        skipped = { header = 0, unlearnt = 0, unreadableLearned = 0, unreadable = 0,
            nameOnly = 0, reagentsUnreadable = 0, tooManyReagents = 0, targetBound = 0 },
    }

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
    -- `read` is how many rows the walk PRODUCED, and the four counters the walk
    -- itself bumped (`header`, `unlearnt`, `unreadableLearned`, `unreadable`) are
    -- the indexes it visited and could not turn into one. Those five numbers
    -- partition the window: one per index, exactly once.
    result.read = #result.rows

    -- The storability verdict is a SECOND pass over the rows `read` already
    -- counted, and its four counters are therefore a SUBSET of `read` rather than
    -- a continuation of it. A caller paging this reader adds `read` to the walk's
    -- own four and never to these, or it advances its cursor past indexes nobody
    -- has looked at — see Professions.lua's `UNPRODUCED_REASONS`.
    local keepable = {}
    for _, row in ipairs(result.rows) do
        if storable(row, result) then keepable[#keepable + 1] = row end
    end
    if #keepable == 0 then return result end

    local section = professionsSection(true)
    if not section then return result end

    local generation = (readCount(section.schematicsGeneration) or 0) + 1
    section.schematicsGeneration = generation
    local characterKey = self.GetCharacterKey and self:GetCharacterKey() or nil

    local count = 0
    for _ in pairs(section.schematics) do count = count + 1 end

    local state = {
        section = section, result = result, cap = schematicCap(), count = count,
        generation = generation, characterKey = characterKey,
        stamp = ("%d@%s"):format(generation, characterKey or ""),
    }

    for _, row in ipairs(keepable) do
        if storeRow(state, row) then
            row.stored = true
            result.stored = result.stored + 1
        end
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
--
-- The Blizzard profession-window overlay (CraftOverlay.lua) prices the rows and the
-- selected recipe of the window the player has open, so it needs ONE recipe by the
-- address that window uses — a trade-skill index, a craft index, a recipe id — and
-- not a walk. These readers are the walk's own row reads, unchanged, behind a public
-- entry, and they are READ-ONLY: no store is written, no index remembered, nothing
-- selected, filtered or expanded in the player's window.
--
-- THE RECORD, one shape for all three families:
--   family        "legacy" | "craft" | "modern"
--   ref           the address it was read at (the index, or the recipe id)
--   name          the client's own recipe name, where it answered one
--   recipeID      the spell id, where one resolves
--   key           the schematic grammar's key (`s:` / `i:` / `n:`), where one resolves
--   learned       true only where the character is known to have learnt it
--   produces      "item" (it makes one), "target" (an enchant: cost, nothing to sell),
--                 "unknown" (an item recipe whose product the client did not name),
--                 "none" (not a craft from a material list: salvage, gathering, ...)
--   outputItemId  the product's item id, for "item"
--   outputQty     how many one craft makes at least, where the client said
--   reagents      { { itemId, qty, alternatives?, name? } } — REQUIRED slots only
--   readable      false where a required slot's item or quantity could not be read
--   altVerb       the legacy list's verb for a row with no product ("Enchant")
--
-- nil, reason where there is no recipe at that address: "header" (a category row),
-- "unreadable", "not_enchanting" (the separate craft window showing Beast Training),
-- or "no_family" (the client publishes no such API).

local function copyAlternatives(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for index = 1, #list do out[index] = list[index] end
    return out
end

local function recordFrom(row, ref)
    local reagents = {}
    for index, entry in ipairs(row.reagents or {}) do
        reagents[index] = { itemId = entry.itemId, qty = entry.qty,
            alternatives = copyAlternatives(entry.alternatives), name = entry.name }
    end
    return {
        family = row.family, ref = ref, name = row.name, recipeID = row.recipeID,
        key = row.key, learned = row.learned == true, produces = row.produces,
        outputItemId = row.resultItemId, outputQty = row.resultQty,
        qtyUnknown = row.qtyUnknown == true,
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

-- The separate craft window serves Enchanting AND hunter Beast Training on the
-- oldest clients, and only one of the two is a recipe book: Blizzard's own CraftUI
-- asks `CraftIsEnchanting()` before it draws a material list. Read the same way, and
-- FAIL CLOSED — a client that does not answer has not said it is enchanting.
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
        -- TBC's CraftUI reads `GetCraftNumMade` for its count; Vanilla's client has no
        -- such function and its enchanting products (oils, wands, rods) are made one
        -- at a time, so there the count stays unstated and the math's one is right.
        -- Where the function exists and does not answer, the count is unknown.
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

-- The recipe LEVEL a Retail recipe is read at, where the caller names one: the level
-- the player picked in the schematic form's own dropdown, which Blizzard's form reads
-- its schematic at (`ProfessionsUtil.GetRecipeSchematic(recipeID, isRecraft,
-- self:GetCurrentRecipeLevel())`), so the block's quantities are the ones the form
-- shows. A positive whole number or nothing: the list rows read the default level.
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

--- One recipe of the open profession window, by the address its family uses (a
--- trade-skill index, a craft index, a recipe id), as the record described above —
--- or nil and why. Reads only: nothing is stored, remembered or changed. `opts` is
--- `{ recipeLevel = n }` for a modern recipe read at the level the player picked in
--- the schematic form; the other families take none.
function BBB:CraftReadRecipe(family, ref, opts)
    local reader = RECIPE_READERS[family]
    if reader == nil then return nil, "no_family" end
    local ok, record, reason = pcall(reader, ref, opts)
    if not ok then return nil, "unreadable" end
    return record, reason
end

--- Whether the recipe at a family's address is CAST ON A TARGET rather than made:
--- an enchant, which a craft call puts on the cursor for the player's gear. The
--- click-time half of the classification the walk and the readers above make
--- (`legacyProduces`, `modernKind`), read with only the two client calls each family
--- needs, so the craft adapter can refuse one inside the click (spec 05 §9.7). False
--- where the client answers nothing: an unreadable row is refused by the conditions
--- that read it.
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

-- One schematic, decoded, for the materials view. Reads the section rather than
-- creating it: a read that wrote would leave an empty table in the saved file on
-- every client that has never opened a profession window.
function BBB:CraftSchematicFor(key)
    if type(key) ~= "string" then return nil end
    local section = professionsSection(false)
    if not section or type(section.schematics) ~= "table" then return nil end
    return decodeSchematic(section.schematics[key])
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
