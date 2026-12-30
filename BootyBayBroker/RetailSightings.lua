-- A Retail sighting describes one source of one loot window or a single proven salvage operation.
-- GUIDs identify sources only while the client is running.
local _, BBB = ...
local plain, call, callAll = BBB.PlainValue, BBB.ClientCall, BBB.ClientCallAll
local MAX_RETAIL_SIGHTING_ROWS = 5000
local MAX_RETAIL_SIGHTING_TEXT = 4000000
local I32, U32, SAFE = 2147483647, 4294967295, 9007199254740991
local MAX_ITEMS, MAX_SLOTS, MAX_SOURCES = 32, 64, 64
local MAX_COIN = 10000000000
local KIND = { creature = 1, object = 2, item = 3, fishing = 4 }
local METHOD = { unknown = 0, kill = 1, skinning = 2, mining = 3, herbalism = 4, fishing = 5,
    open = 6, pickpocket = 7, disenchant = 8, milling = 9, prospecting = 10, engineering = 11,
    container = 12 }
local RANK = { normal = 1, elite = 2, rare = 3, rareelite = 4, worldboss = 5, trivial = 6, minus = 7 }
local SALVAGE = { disenchant = true, milling = true, prospecting = true }
local SPELLS = { [2575] = "mining", [2366] = "herbalism", [8613] = "skinning", [7620] = "fishing",
    [921] = "pickpocket", [3365] = "open", [22810] = "open", [49383] = "engineering" }
local PROFESSIONS = { herbalism = 4, mining = 6, engineering = 8, disenchant = 9, fishing = 10,
    skinning = 11, prospecting = 12, milling = 13 }
local PARENTS = { herbalism = 182, mining = 186, skinning = 393, fishing = 356,
    disenchant = 333, milling = 773, prospecting = 755 }
-- SkillLineAbility.SkillupSkillLineID for the gathering casts. False identifies the profession
-- only. Several of these spells have expansion-specific names even in the same locale.
local GATHER_CASTS = {
    herbalism = {
        [265819] = 2556, [265821] = 2555, [265823] = 2554, [265825] = 2553, [265827] = 2552,
        [265829] = 2551, [265831] = 2549, [265834] = 2550, [265835] = 2549, [309780] = 2760,
        [366252] = 2832, [441327] = 2877, [471009] = 2912,
    },
    mining = {
        [265837] = 2572, [265839] = 2571, [265841] = 2570, [265843] = 2569, [265845] = 2568,
        [265847] = 2567, [265849] = 2566, [265851] = 2565, [265853] = 2565, [309835] = 2761,
        [366260] = 2833, [423341] = 2881, [471013] = 2916,
    },
    skinning = {
        [265855] = 2564, [265857] = 2563, [265859] = 2562, [265861] = 2561, [265863] = 2560,
        [265865] = 2559, [265867] = 2558, [265869] = 2557, [265871] = 2557, [308569] = 2762,
        [366259] = 2834, [423342] = 2882, [471014] = false,
    },
    fishing = {
        [271656] = false, [271658] = false, [271660] = false, [271662] = false,
        [271664] = false, [271672] = false, [271675] = false, [271677] = false,
        [310675] = false, [366253] = false, [423336] = false, [471008] = false,
    },
}
local EVENTS = { "LOOT_READY", "LOOT_OPENED", "LOOT_CLOSED", "LOOT_SLOT_CLEARED",
    "UNIT_SPELLCAST_SUCCEEDED" }
local generation, floor, window, cast, session, sequence
local skipUntilClose = false
local saved, textBytes
local recent, previous, remembered = {}, {}, 0

local function integer(value, low, high)
    value = plain(value)
    if type(value) == "number" and value >= low and value <= high and value == math.floor(value) then
        return value
    end
    return nil
end

local function index(t, key) return t[key] end
local function field(t, key)
    t = plain(t)
    if type(t) == "table" then return plain(call(index, t, key)) end
    return nil
end

local function read(name, ...)
    return plain(call(rawget(_G, name), ...))
end

local function method(ns, name, ...)
    return plain(call(field(rawget(_G, ns), name), ...))
end

local function serverNow() return integer(read("GetServerTime"), 1, U32) end

function BBB:RetailSightingsArmed()
    return self:RetailSightingsSyncAllowed() and self:GetGameVersion() == "retail"
end

local function active()
    return floor and floor == BBB:RetailSightingsCaptureFloor() and generation == BBB:CollectionGeneration()
        and BBB:RetailSightingsArmed()
end

local function newRef(at)
    return ("%04x%04x%04x%04x"):format(math.floor(at / 65536), at % 65536,
        math.random(0, 65535), math.random(0, 65535))
end

local function nextSeq()
    if not session then
        session = math.max(1, math.random(0, 65535) * 65536 + math.random(0, 65535))
        sequence = 0
    end
    sequence = sequence + 1
    return sequence
end

local function resetSession()
    if not window then session, sequence = nil, nil end
end

-- Apply only the receipt for this store and generation. A restored file must not reuse the
-- reference of a later copy whose ordinals have already been uploaded.
local function maintain(db, at)
    local store = db.retailSightings
    if store ~= nil and (type(store) ~= "table" or store.v ~= 1) then return nil end
    if not store or store.generation ~= generation then
        store = { v = 1, generation = generation, storeRef = newRef(at), nextOrdinal = 1,
            uploadedThru = 0, overflowLost = 0, rows = {} }
        db.retailSightings = store
    end
    if type(store.rows) ~= "table" or #store.rows > MAX_RETAIL_SIGHTING_ROWS
        or not integer(store.nextOrdinal, 1, SAFE - 1) then return nil end
    local ref = store.storeRef
    if type(ref) ~= "string" or #ref ~= 16 or not ref:find("^[0-9a-f]+$") then
        store.storeRef, store.uploadedThru = newRef(at), 0
    end
    store.uploadedThru = integer(store.uploadedThru, 0, store.nextOrdinal - 1) or 0
    store.overflowLost = integer(store.overflowLost, 0, SAFE - 1) or 0
    local ack = BBB:RetailSightingStoreUploadedThrough(store.storeRef)
    if ack and ack.generation == generation then
        if ack.captureOrdinal >= store.nextOrdinal then
            store.storeRef, store.uploadedThru = newRef(at), 0
        else
            store.uploadedThru = math.max(store.uploadedThru, ack.captureOrdinal)
        end
    end
    local kept, bytes = {}, 0
    for _, row in ipairs(store.rows) do
        if type(row) == "table" and integer(row[1], store.uploadedThru + 1, store.nextOrdinal - 1)
            and integer(row[2], floor + 1, U32) and type(row[3]) == "string" then
            kept[#kept + 1], bytes = row, bytes + #row[3]
        end
    end
    if bytes > MAX_RETAIL_SIGHTING_TEXT then return nil end
    store.rows, saved, textBytes = kept, store, bytes
    return store
end

local function append(at, text)
    if not active() or at <= floor or BBB:UploadFlavorAndRegion() ~= "mainline" then return false end
    local db = BBB.CharacterDb()
    if db and db.svSchema ~= nil and not integer(db.svSchema, 1, BBB.SV_SCHEMA) then return false end
    db = BBB.CharacterDb(true)
    if type(db) ~= "table" then return false end
    local store = saved
    if not store or db.retailSightings ~= store or store.generation ~= generation then
        store = maintain(db, at)
    end
    if not store or not integer(store.nextOrdinal, 1, SAFE - 1) then return false end
    local rows = store.rows
    while #rows >= MAX_RETAIL_SIGHTING_ROWS or textBytes + #text > MAX_RETAIL_SIGHTING_TEXT do
        local row = table.remove(rows, 1)
        textBytes = textBytes - #row[3]
        store.overflowLost = store.overflowLost + 1
    end
    rows[#rows + 1] = { store.nextOrdinal, at, text }
    store.nextOrdinal, textBytes = store.nextOrdinal + 1, textBytes + #text
    return true
end

-- The first 25 cells use the same codes as Forever. A dash distinguishes missing optional
-- evidence from zero. Only generated numeric cells, the version and validated keys are saved.
local function decimal(n)
    if n == 0 then return "0" end
    return ("%.0f"):format(n)
end

local function addonVersion()
    local a, b, c = BBB.PACKAGE_VERSION:match("^(%d+)%.(%d+)%.(%d+)")
    if a and tonumber(b) < 1000 and tonumber(c) < 1000 then
        return integer(tonumber(a) * 1000000 + tonumber(b) * 1000 + tonumber(c), 1, I32)
    end
end

local function version()
    local ok, patch, build = callAll(rawget(_G, "GetBuildInfo"))
    patch, build = plain(patch), plain(build)
    if not ok or type(patch) ~= "string" or not patch:find("^%d%d?%d?%.%d%d?%d?%.%d%d?%d?$")
        or type(build) ~= "string" or not build:find("^%d+$") then return end
    return patch, integer(tonumber(build), 1, I32)
end

local function keyRank(key)
    if type(key) == "string" then return tonumber(key:match("^g:%d+:%d+:(%d):")) end
end

local function toolFor(profession)
    local slots = method("C_TradeSkillUI", "GetProfessionSlots", profession)
    local tool
    for _, name in ipairs({ "Prof0ToolSlot", "Prof1ToolSlot", "FishingToolSlot" }) do
        local slot = integer(read("GetInventorySlotInfo", name), 1, 255)
        if slot then
            local owner = method("C_TradeSkillUI", "GetProfessionByInventorySlot", slot)
            local belongs = owner == profession
            if type(slots) == "table" then
                belongs = slot == field(slots, 1) or slot == field(slots, 2) or slot == field(slots, 3)
                if belongs and owner ~= nil and owner ~= profession then return nil end
            end
            if belongs then
                if tool then return nil end
                tool = slot
            end
        end
    end
    if not tool then return nil end
    local ok, item = callAll(rawget(_G, "GetInventoryItemID"), "player", tool)
    if not ok then return nil end
    if type(item) == "nil" or plain(item) == 0 then
        local loc = rawget(_G, "ItemLocation")
        local worn = plain(call(field(loc, "CreateFromEquipmentSlot"), loc, tool))
        if worn and method("C_Item", "DoesItemExist", worn) == false then return 0 end
    end
    return integer(item, 1, I32)
end

local function professionRank(info, id, profession, parent)
    if not id or field(info, "professionID") ~= id then return end
    local base = field(info, "parentProfessionID")
    local owner = field(info, "profession")
    if owner ~= profession and not (owner == nil and parent and base == parent) then return end
    if parent and base and base ~= 0 and base ~= parent then return end
    return integer(field(info, "skillLevel"), 1, 65535)
end

-- Disenchant and gathering casts need not be recipes. Never borrow the open expansion's rank.
local function skillFor(spell, family, profession)
    local parent = PARENTS[family]
    local child = GATHER_CASTS[family] and GATHER_CASTS[family][spell]
    if SALVAGE[family] then
        local methodName, line = BBB.RetailSalvage.classify(spell)
        if family ~= methodName then return end
        child = line
    end
    if integer(spell, 1, I32) then
        local recipe = method("C_TradeSkillUI", "GetProfessionInfoByRecipeID", spell)
        local id = integer(field(recipe, "professionID"), 1, I32)
        local rank = professionRank(recipe, id, profession, parent)
        if rank and (not child or child == id) then return id, rank end
    end
    if not parent then return end
    local line = child or parent
    local info = method("C_TradeSkillUI", "GetProfessionInfoBySkillLineID", line)
    local rank = professionRank(info, line, profession, parent)
    if not rank then
        local attributes = method("C_SkillInfo", "GetSkillLineInfoByID", line)
        if field(attributes, "skillID") == line
            and field(attributes, "parentSkillLineID") == (child and parent or 0) then
            rank = integer(field(attributes, "rank"), 1, 65535)
        end
    end
    if rank then return line, rank end
end

local function professionContext(spell, family)
    local expected = PROFESSIONS[family]
    if not expected then return end
    local line, skill = skillFor(spell, family, expected)
    return line, skill, toolFor(expected)
end

function BBB.RetailProfessionContext(spell, family)
    if active() then return professionContext(spell, family) end
end

function BBB.RetailSalvage.professionContext(spell)
    return professionContext(spell, BBB.RetailSalvage.classify(spell))
end

local function groupInfo()
    local size = integer(read("GetNumGroupMembers"), 0, 40)
    -- Zero is a positive assertion of solo play in a published farm.
    if size == nil or size == 1 then return end
    local loot = integer(method("C_PartyInfo", "GetLootMethod"), 0, 5)
    return size, loot and loot + 1 or 0, size == 0
end

local function context(at)
    local patch, build = version()
    local addon = addonVersion()
    if not patch or not build or not addon or not at or at <= floor then return end
    local size, loot, solo = groupInfo()
    if size == nil then return end
    return { at = at, patch = patch, build = build, addon = addon, size = size, loot = loot, solo = solo,
        player = integer(read("UnitLevel", "player"), 1, 255) }
end

local function location()
    local indoors, inside = read("IsIndoors"), read("IsInInstance")
    if type(indoors) ~= "boolean" or type(inside) ~= "boolean" then return { unread = true } end
    local mask = indoors and 32 or 0
    if inside == true then
        local ok, _, _, difficulty, _, _, _, _, map = callAll(rawget(_G, "GetInstanceInfo"))
        map = ok and integer(map, 1, I32) or nil
        return { flags = mask + 16 + (map and 4 or 0), instance = map,
            difficulty = ok and integer(difficulty, 1, I32) or nil }
    end
    local place = { flags = mask, difficulty = 0 }
    local map = integer(method("C_Map", "GetBestMapForUnit", "player"), 1, I32)
    if map then
        place.map, place.flags = map, mask + 1
        local vector = method("C_Map", "GetPlayerMapPosition", map, "player")
        local ok, x, y = callAll(field(vector, "GetXY"), vector)
        x, y = plain(x), plain(y)
        if ok and type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
            place.x, place.y = math.floor(10000 * x + 0.5), math.floor(10000 * y + 0.5)
            place.flags = place.flags + 2
        end
    end
    return place
end

local function optional(value, low, high)
    return value == nil or integer(value, low, high) ~= nil
end

local function addItem(out, entry)
    if type(entry) ~= "table" or not integer(entry.itemId, 1, I32) or not integer(entry.count, 1, 1000)
        or not optional(entry.qualityTier, 0, 5) then return false end
    local key, tier = entry.variantKey, entry.qualityTier
    if entry.itemId == 82800 and tier ~= nil then return false end
    if key ~= nil then
        if BBB.RetailVariantItemId(key) ~= entry.itemId then return false end
        if tier ~= nil and tier ~= keyRank(key) then return false end
    end
    out[#out + 1] = decimal(entry.itemId)
    out[#out + 1] = decimal(entry.count)
    out[#out + 1] = key or "-"
    out[#out + 1] = tier or "-"
    return true
end

local function salvageInput(d)
    if not SALVAGE[d.method] or not integer(d.sourceId, 1, I32) or not optional(d.inputQuantity, 1, 1000)
        or (d.spell and BBB.RetailSalvage.classify(d.spell) ~= d.method)
        or not optional(d.inputQualityTier, 0, 5) then return false end
    local key = d.inputVariantKey
    if d.method ~= "disenchant" then return key == nil end
    return (d.inputQuantity == nil or d.inputQuantity == 1)
        and (d.inputQualityTier == nil or d.inputQualityTier == 0)
        and (key == nil or (BBB.RetailVariantItemId(key) == d.sourceId and keyRank(key) ~= nil))
end

local function write(w, d)
    local spell, age = d.spell or 0, d.castAge or 255
    local items = d.items
    if not integer(d.seq, 1, U32) or not integer(spell, 0, I32)
        or not ((spell == 0 and age == 255) or (spell > 0 and integer(age, 0, 100)))
        or not optional(d.skillLineId, 1, I32) or not optional(d.skill, 1, 65535)
        or not optional(d.toolId, 0, I32) or not optional(d.expansion, 0, 255)
        or type(items) ~= "table" or #items > MAX_ITEMS then return false end
    local kind = d.kind
    local p = kind ~= "item" and w.place or {}
    if p.unread then return false end
    local flags = (p.flags or 0) + (d.itemsIncomplete and 64 or 0) + (d.coinUnread and 128 or 0)
        + (d.repeatFlag or 0) + (w.holes and 1024 or 0)
    local out = {
        2, w.addon, w.build, decimal(session), decimal(d.seq), KIND[kind], d.sourceId,
        METHOD[d.method], spell, age, p.map or 0, p.x or 0, p.y or 0, p.instance or 0, 0, 0,
        flags, w.size, w.loot, d.level or 0, d.rank or 0, decimal(d.coinUnread and 0 or d.coin or 0),
        d.omittedQuest or 0, d.omittedBound or 0, #items, w.patch, w.player or "-", p.difficulty or "-",
        d.skillLineId or "-", d.skill or "-", d.toolId or "-", d.inputQuantity or "-",
        d.inputQualityTier or "-", d.inputVariantKey or "-", d.expansion or "-", d.clearSeconds or "-",
    }
    for i = 1, #items do
        if not addItem(out, items[i]) then return false end
    end
    return append(w.at, table.concat(out, ","))
end

local function processed(row)
    return { sourceId = row.sourceId, method = row.method, spell = row.spell, castAge = row.castAge,
        kind = "item", inputQuantity = row.inputQuantity, inputQualityTier = row.inputQualityTier,
        inputVariantKey = row.inputVariantKey, skillLineId = row.skillLineId, skill = row.skill,
        toolId = row.toolId, expansion = row.expansion }
end

function BBB:RecordRetailSalvage(row)
    if not active() or type(row) ~= "table" or not salvageInput(row) or not integer(row.at, 1, U32)
        or type(row.items) ~= "table" or #row.items < 1 then return false end
    local w = context(row.at)
    if not w then return false end
    local d = processed(row)
    d.seq, d.items, d.itemsIncomplete = nextSeq(), row.items, row.itemsIncomplete
    return write(w, d)
end

local names = {}
local function familyOf(spell)
    local salvage = BBB.RetailSalvage.classify(spell)
    if salvage then return salvage end
    if SPELLS[spell] then return SPELLS[spell] end
    for family, casts in pairs(GATHER_CASTS) do
        if casts[spell] ~= nil then return family end
    end
    local name = method("C_Spell", "GetSpellName", spell)
    if type(name) ~= "string" or name == "" then return nil end
    for id, family in pairs(SPELLS) do
        local base = names[id] or method("C_Spell", "GetSpellName", id)
        if type(base) == "string" and base ~= "" then names[id] = base end
        if name == base then return family end
    end
end

local function succeeded(unit, _, id)
    id = integer(id, 1, I32)
    if plain(unit) ~= "player" or not id then return end
    local family = familyOf(id)
    local t = read("GetTime")
    if family and type(t) == "number" and (serverNow() or 0) > floor then
        cast = { spell = id, family = family, time = t }
        if not SALVAGE[family] then
            cast.line, cast.skill, cast.tool = BBB.RetailProfessionContext(id, family)
        end
    end
end

local function open()
    local w = context(serverNow())
    if not w then return end
    w.slots, w.byGuid, w.sources, w.creatures, w.memo = {}, {}, {}, {}, {}
    w.fishing = read("IsFishingLoot") == true
    if cast then
        local t = read("GetTime")
        local age = type(t) == "number" and t - cast.time
        if age and age >= 0 and age <= 1.5 then
            w.family, w.spell, w.age = cast.family, cast.spell, math.floor(10 * age + 0.5)
            w.line, w.skill, w.tool = cast.line, cast.skill, cast.tool
        end
        cast = nil
    end
    -- A fishing channel often lasts longer than a spell can be tied to a loot window.
    if w.fishing and w.family ~= "fishing" then
        w.family, w.spell, w.age = "fishing", nil, nil
        w.line, w.skill, w.tool = BBB.RetailProfessionContext(nil, "fishing")
    end
    return w
end

local function detail(guid, d)
    for _, unit in ipairs({ "target", "mouseover" }) do
        if read("UnitGUID", unit) == guid then
            d.level = integer(read("UnitLevel", unit), 1, 255)
            d.rank = RANK[read("UnitClassification", unit)]
            return
        end
    end
end

local function parseSource(guid)
    if type(guid) ~= "string" or #guid > 128 then return end
    if guid:find("^Item%-.+") then return "item" end
    local kind, text = guid:match("^(%a+)%-[^-]+%-[^-]+%-[^-]+%-[^-]+%-(%d+)%-%x+$")
    local id = integer(tonumber(text), 1, I32)
    if not id then return end
    if kind == "GameObject" then return "object", id end
    if kind == "Creature" or kind == "Vehicle" then return "creature", id end
end

local function itemSource(w, guid)
    local probable = SALVAGE[w.family] and w.family or "container"
    local info = BBB.RetailSalvage.claimWindow(guid, probable, w.spell or 0, w.at)
    if info == nil and probable == "container" then
        local id = integer(BBB.RetailSalvage.itemByGuid(guid), 1, I32)
        if id then return { kind = "item", sourceId = id, method = "container" } end
    elseif type(info) == "table" and salvageInput(info) then
        return processed(info)
    end
end

local function sourceFor(w, guid)
    if w.byGuid[guid] ~= nil then return w.byGuid[guid] end
    if #w.sources >= MAX_SOURCES then w.holes = true return end
    local kind, id = parseSource(guid)
    if not kind then return end
    local d
    if kind == "item" then
        d = itemSource(w, guid)
        if not d then w.byGuid[guid] = false return end
    else
        local family = w.family
        d = { kind = kind, sourceId = id }
        if kind == "creature" then
            detail(guid, d)
            w.creatures[id] = (w.creatures[id] or 0) + 1
            if family == "mining" or family == "skinning" or family == "herbalism"
                or family == "engineering" or family == "pickpocket" then d.method = family end
            d.method = d.method or "kill"
        else
            if family == "mining" or family == "herbalism" or family == "open" then d.method = family end
            d.method = d.method or "unknown"
        end
        if d.method == family then
            if w.claimed then
                w.holes, w.claimed.ambiguous = true, true
                return
            end
            d.spell, d.castAge, w.claimed = w.spell, w.age, d
        end
        if not w.place then w.place = location() end
    end
    d.guid, d.items = guid, {}
    w.byGuid[guid], w.sources[#w.sources + 1] = d, d
    return d
end

local function readItem(slot, rec)
    local link = read("GetLootSlotLink", slot)
    if type(link) ~= "string" or #link > 2048 then return end
    local id = integer(tonumber(link:match("|Hitem:(%d+):") or link:match("^item:(%d+):")), 1, I32)
    if not id then return end
    local ok, _, _, count, _, _, _, quest, questId = callAll(rawget(_G, "GetLootSlotInfo"), slot)
    count = integer(count, 1, U32)
    if not ok or not count then return end
    rec.itemId, rec.count = id, count
    rec.quest = plain(quest) == true or integer(questId, 1, I32) ~= nil
    local key, actual = BBB.RetailVariantKey(link)
    if key and actual == id then
        rec.variantKey, rec.qualityTier = key, keyRank(key)
    elseif id ~= 82800 then
        rec.qualityTier = BBB.RetailSalvage.grade(id)
    end
end

local function pack(...) return { n = select("#", ...), ... } end

local function readSlot(slot, kind)
    local rec = { kind = kind, pairs = {} }
    local values = pack(callAll(rawget(_G, "GetLootSourceInfo"), slot))
    if not values[1] or values.n > MAX_SOURCES * 2 + 1 then rec.unread = true else
        for i = 2, values.n, 2 do
            local guid = plain(values[i])
            if type(guid) ~= "string" or #guid > 128 then guid = nil end
            rec.pairs[#rec.pairs + 1] = { guid = guid, qty = integer(values[i + 1], 1, MAX_COIN) }
        end
    end
    if kind == 1 then readItem(slot, rec) end
    return rec
end

local function attach(w, slot, rec)
    w.slots[slot] = rec
    if not w.fishing and #rec.pairs == 0 and not w.place then w.place = location() end
    if w.fishing then
        if not w.sources[1] then
            w.place = location()
            local fish = { kind = "fishing", sourceId = 0, method = "fishing", items = {} }
            if w.family == "fishing" then fish.spell, fish.castAge = w.spell, w.age end
            w.sources[1] = fish
        end
        local fish = w.sources[1]
        local copper = 0
        for _, pair in ipairs(rec.pairs) do
            local kind, id = parseSource(pair.guid)
            if kind == "object" then fish.sourceId = id end
            copper = copper + (pair.qty or 0)
        end
        rec.pairs = { { source = fish, qty = rec.kind == 2 and copper or nil } }
        return
    end
    for _, pair in ipairs(rec.pairs) do
        pair.source = sourceFor(w, pair.guid)
        if not pair.source then w.holes = true end
    end
end

local function settle(w, rec)
    if rec.unread or #rec.pairs == 0 then
        for _, d in ipairs(w.sources) do
            if rec.kind == 2 then d.coinUnread = true else d.itemsIncomplete = true end
        end
        return
    end
    local sum = 0
    for _, pair in ipairs(rec.pairs) do sum = sum + (pair.qty or 0) end
    for _, pair in ipairs(rec.pairs) do
        local d = pair.source
        if d then
            local qty = pair.qty or (#rec.pairs == 1 and rec.count)
            if not rec.cleared then d.left = true end
            if rec.kind == 2 then
                if qty and qty > 0 and (d.coin or 0) + qty <= MAX_COIN then
                    d.coin = (d.coin or 0) + qty
                else
                    d.coinUnread = true
                end
            elseif not rec.itemId or not integer(qty, 1, 1000) or #d.items >= MAX_ITEMS
                or (pair.qty and sum ~= rec.count) then
                d.itemsIncomplete = true
            elseif rec.quest then
                d.omittedQuest = (d.omittedQuest or 0) + 1
            elseif BBB:SlotNeverListable(nil, nil, rec.itemId, nil, w.memo) then
                d.omittedBound = (d.omittedBound or 0) + 1
            else
                d.items[#d.items + 1] = { itemId = rec.itemId, count = qty,
                    variantKey = rec.variantKey, qualityTier = rec.qualityTier }
            end
        end
    end
end

local function repeatOf(w, d)
    -- A stack may produce several distinct salvage casts. The salvage reader pairs their signals.
    local key = d.guid and not SALVAGE[d.method] and d.guid .. "#" .. d.method
    local held = key and (recent[key] or previous[key])
    if held and w.at - held.at <= 120 then return key, held.left and 256 or 512 end
    return key, nil
end

local function finish(w, d, allowClaim)
    local key, repeatFlag = repeatOf(w, d)
    if repeatFlag then d.repeatFlag = repeatFlag end
    if not SALVAGE[d.method] and d.method == w.family then
        d.skillLineId, d.skill, d.toolId = w.line, w.skill, w.tool
    end
    if allowClaim ~= false and w.solo and d.method == "kill" and w.place.instance
        and w.place.difficulty and not d.repeatFlag and not w.holes
        and not d.itemsIncomplete and not d.coinUnread and w.creatures[d.sourceId] == 1 then
        d.clearSeconds = integer(call(BBB.RetailCompletion.claim, d.sourceId, w.place.instance,
            w.place.difficulty, w.at), 1, 86400)
    end
    if write(w, d) and key then
        if remembered >= 1024 then previous, recent, remembered = recent, {}, 0 end
        if not recent[key] then remembered = remembered + 1 end
        recent[key] = { at = w.at, left = d.left }
    end
end

local function itemOnlyWindow(w)
    local sawItem = false
    for i = 1, MAX_SLOTS do
        local rec = w.slots[i]
        if rec then
            if rec.unread or #rec.pairs == 0 then return false end
            for _, pair in ipairs(rec.pairs) do
                if parseSource(pair.guid) ~= "item" then return false end
                sawItem = true
            end
        end
    end
    return sawItem
end

local function reorderForClear(w)
    if #w.sources < 2 or not w.solo or not w.place or not w.place.instance
        or not w.place.difficulty or w.holes then return false end
    local matcher = BBB.RetailCompletion and BBB.RetailCompletion.matches
    if type(matcher) ~= "function" then return false end
    local other, terminal = {}, {}
    for _, d in ipairs(w.sources) do
        local _, repeatFlag = repeatOf(w, d)
        if not d.ambiguous and d.method == "kill" and not repeatFlag
            and not d.itemsIncomplete and not d.coinUnread
            and w.creatures[d.sourceId] == 1
            and call(matcher, d.sourceId, w.place.instance, w.place.difficulty) == true then
            terminal[#terminal + 1] = d
        else
            other[#other + 1] = d
        end
    end
    if #terminal == 0 then return false end
    local ordered = {}
    for _, d in ipairs(other) do ordered[#ordered + 1] = d end
    for _, d in ipairs(terminal) do ordered[#ordered + 1] = d end
    w.sources = ordered
    return true
end

local function close()
    local w = window
    window = nil
    if not w then return end
    for i = 1, MAX_SLOTS do
        if w.slots[i] then settle(w, w.slots[i]) end
    end
    if #w.sources == 0 then
        if not itemOnlyWindow(w) then nextSeq() end
        return
    end
    local deferred = reorderForClear(w)
    for i, d in ipairs(w.sources) do
        d.seq = nextSeq()
        if not d.ambiguous then finish(w, d, not deferred or i == #w.sources) end
    end
end

-- A fresh source replacing a captured slot means the previous window closed without its event.
local function changed(prior, rec)
    if prior.kind ~= rec.kind then return true end
    if prior.itemId and rec.itemId and prior.itemId ~= rec.itemId then return true end
    local a, b = prior.pairs[1], rec.pairs[1]
    return a and b and a.guid and b.guid and a.guid ~= b.guid
end

local function loot(ready)
    if skipUntilClose then return end
    if not window and (serverNow() or 0) <= floor then skipUntilClose = true return end
    local n = integer(read("GetNumLootItems"), 1, U32)
    if not n then return end
    local slots, holes = {}, n > MAX_SLOTS
    for i = 1, math.min(n, MAX_SLOTS) do
        local kind = integer(read("GetLootSlotType", i), 0, 255)
        local prior = window and window.slots[i]
        if kind == 1 or kind == 2 then
            slots[i] = readSlot(i, kind)
            if ready and prior and changed(prior, slots[i]) then close() end
        elseif kind ~= 3 and not prior then
            holes = true
        end
    end
    if not next(slots) then return end
    if not window then window = open() end
    local w = window
    if not w then skipUntilClose = true return end
    w.holes = w.holes or holes
    for i = 1, math.min(n, MAX_SLOTS) do
        local rec, prior = slots[i], w.slots[i]
        if rec and not prior then
            attach(w, i, rec)
        elseif rec and not prior.cleared and not w.fishing and prior.kind == 1 and rec.kind == 1
            and #prior.pairs == 0 and #rec.pairs > 0 and prior.itemId and prior.itemId == rec.itemId
            and prior.count == rec.count and prior.quest == rec.quest and prior.variantKey == rec.variantKey
            and prior.qualityTier == rec.qualityTier then
            attach(w, i, rec)
        elseif rec and not prior.cleared and prior.kind == 1 and not prior.itemId then
            readItem(i, prior)
        end
    end
end

local function observe(event, ...)
    if not active() then window, cast = nil, nil return end
    if event == "UNIT_SPELLCAST_SUCCEEDED" then succeeded(...)
    elseif event == "LOOT_CLOSED" then
        skipUntilClose = false
        close()
    elseif event == "LOOT_SLOT_CLEARED" then
        local rec = window and window.slots[integer((...), 1, MAX_SLOTS)]
        if rec then rec.cleared = true end
    else
        loot(event == "LOOT_READY")
    end
end

local function dispatch(_, event, ...)
    if not pcall(observe, event, ...) then window, cast = nil, nil end
end

local frame = read("CreateFrame", "Frame")
if frame then call(frame.SetScript, frame, "OnEvent", dispatch) end

function BBB:RetailSightingsPolicyChanged()
    local nextGeneration, nextFloor = self:CollectionGeneration(), self:RetailSightingsCaptureFloor()
    local armed = self:RetailSightingsArmed()
    if not armed or nextGeneration ~= generation or nextFloor ~= floor then
        -- Never date an already-open window by a later LOOT_READY under the new policy.
        skipUntilClose = armed and (window ~= nil or (integer(read("GetNumLootItems"), 0, U32) or 0) > 0)
        window, cast, session, sequence, saved = nil, nil, nil, nil, nil
        recent, previous, remembered = {}, {}, 0
    end
    generation, floor = nextGeneration, nextFloor
    call(BBB.RetailSalvage.sync, armed, generation, floor)
    call(BBB.RetailCompletion.sync, armed, generation, floor, resetSession)
    if frame then
        for _, event in ipairs(EVENTS) do
            if not armed then call(frame.UnregisterEvent, frame, event)
            elseif event == "UNIT_SPELLCAST_SUCCEEDED" and type(frame.RegisterUnitEvent) == "function" then
                call(frame.RegisterUnitEvent, frame, event, "player")
            else
                call(frame.RegisterEvent, frame, event)
            end
        end
    end
    if not armed then return end
    local db, at = BBB.CharacterDb(), serverNow()
    if db and db.retailSightings and at
        and (db.svSchema == nil or integer(db.svSchema, 1, BBB.SV_SCHEMA)) then
        saved = nil
        maintain(db, at)
    end
end

BBB:RetailSightingsPolicyChanged()
