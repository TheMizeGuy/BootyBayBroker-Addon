-- What each loot window showed on WoW Forever, one stored row per source (a corpse, a node strike,
-- an opened container, a catch), whether or not the player took anything. A row names no character,
-- realm or faction. Nothing here loots, closes a window or runs on a timer, and a value the client
-- marks secret is dropped, never probed.

local _, BBB = ...

if BBB.SIGHTINGS_ENABLED == nil then BBB.SIGHTINGS_ENABLED = true end

BBB.SIGHTINGS_QUEUE_MAX = BBB.SIGHTINGS_QUEUE_MAX or 4000

local MAX_SIGHTING_ROWS = 5000

local S = {
    KEY = "sightings",
    -- A store stamped by a newer build is refused, never written over.
    SHAPE = 1,
    -- Cell 1 of every row: the revision of the capture rules.
    REV = 1,
    HEAD_CELLS = 25,
    MAX_ITEMS = 32,
    MAX_LOOT_SLOTS = 64,
    MAX_PAIRS = 64,
    MAX_EVICTIONS = 32,
    MAX_BAG_SLOTS = 4096,
    -- A cast this close before a window opens is that window's.
    CLAIM_SECONDS = 1.5,
    -- A gathering cast is stored beside every window this close after it.
    FAMILY_SPELL_SECONDS = 10,
    MEMORY_GENERATION = 1024,
    -- The client can hand every spawn of one creature or node the same GUID, so a remembered window
    -- is the same source only this close to where it opened and, once it was emptied, only this
    -- soon after.
    REPEAT_SECONDS = 120,
    REPEAT_YARDS = 15,
    MAX_SPELL_MEMO = 256,
    -- The bounds the helper's reader enforces: it refuses a row whole over one value past them.
    U32 = 4294967295,
    I32_MIN = -2147483648,
    I32_MAX = 2147483647,
    MAX_COIN = 10000000000,
    MAX_COUNT = 1000,
    MAX_VARIANT = 99999,
    MAX_OMITTED = 65535,
    MAX_GROUP = 40,
    -- `Enum.LootSlotType`.
    SLOT_ITEM = 1, SLOT_MONEY = 2, SLOT_CURRENCY = 3,
    UNITS = { "target", "mouseover" },
    EVENTS = { "LOOT_READY", "LOOT_OPENED", "LOOT_SLOT_CLEARED", "LOOT_CLOSED",
        "UNIT_SPELLCAST_SUCCEEDED" },

    -- Codes stored on disk and repeated in the helper's reader: never renumber one.
    KIND = { creature = 1, object = 2, item = 3, fishing = 4 },
    METHOD = {
        unknown = 0, kill = 1, skinning = 2, mining = 3, herbalism = 4, fishing = 5,
        open = 6, pickpocket = 7, disenchant = 8, milling = 9, prospecting = 10,
        engineering = 11, container = 12,
    },
    LOOT_METHOD = {
        freeforall = 1, roundrobin = 2, master = 3, group = 4, needbeforegreed = 5,
        personal = 6,
    },
    -- The older `GetLootMethod`'s word for personal loot. In `LOOT_METHOD` it could become the word
    -- the decoder gives for code 6.
    LOOT_METHOD_ALIAS = { personalloot = "personal" },
    RANK = {
        normal = 1, elite = 2, rare = 3, rareelite = 4, worldboss = 5, trivial = 6,
        minus = 7,
    },
    FLAG = {
        map = 1, mapPos = 2, instanceId = 4, worldPos = 8, inInstance = 16, indoors = 32,
        itemsIncomplete = 64, coinUnread = 128, remainder = 256, again = 512, holes = 1024,
    },
    MAX_FLAGS = 2047,

    -- Base spell ids. A cast belongs to a family by its id or by sharing the base spell's name.
    FAMILIES = {
        { 2575, "mining" }, { 2366, "herbalism" }, { 8613, "skinning" },
        { 921, "pickpocket" }, { 3365, "opening" }, { 22810, "opening" },
        { 13262, "disenchant" }, { 51005, "milling" }, { 31252, "prospecting" },
        { 49383, "engineering" },
    },
    -- The method for a source kind under the gathering family its window claimed, else `default`.
    METHOD_BY_KIND = {
        creature = { skinning = "skinning", mining = "mining", herbalism = "herbalism",
            engineering = "engineering", pickpocket = "pickpocket", default = "kill" },
        object = { mining = "mining", herbalism = "herbalism", opening = "open",
            default = "unknown" },
        item = { disenchant = "disenchant", milling = "milling",
            prospecting = "prospecting", default = "container" },
        fishing = { default = "fishing" },
    },

    -- Session state, never saved.
    seq = 0,
    session = nil,
    window = nil,
    familyCast = nil,
    otherCast = nil,
    memNow = {}, memPrev = {}, memCount = 0,
    familyMemo = {}, familyMemoCount = 0,
    baseNames = {},
    refusals = {},
    recorded = 0,
    frame = nil,
    listening = false,
}

S.KIND_BY_CODE, S.METHOD_BY_CODE, S.LOOT_METHOD_BY_CODE, S.RANK_BY_CODE = {}, {}, {}, {}
for word, code in pairs(S.KIND) do S.KIND_BY_CODE[code] = word end
for word, code in pairs(S.METHOD) do S.METHOD_BY_CODE[code] = word end
for word, code in pairs(S.LOOT_METHOD) do S.LOOT_METHOD_BY_CODE[code] = word end
for word, code in pairs(S.RANK) do S.RANK_BY_CODE[code] = word end
S.METHODS_OF_KIND = {}
for kind, row in pairs(S.METHOD_BY_KIND) do
    local allowed = {}
    for _, method in pairs(row) do allowed[method] = true end
    S.METHODS_OF_KIND[kind] = allowed
end

-- ── Reading the client ──────────────────────────────────────────────────────

function S.callable(value) return type(value) == "function" end

function S.isSecret(value)
    local predicate = rawget(_G, "issecretvalue")
    if not S.callable(predicate) then return false end
    local ok, flagged = pcall(predicate, value)
    return not ok or flagged == true
end

function S.plain(value)
    if S.isSecret(value) then return nil end
    return value
end

function S.pack(...) return { n = select("#", ...), ... } end

-- A client call under `pcall`: its returns packed with their count `n`, or nil if it raised.
function S.call(fn, ...)
    if not S.callable(fn) then return nil end
    local results = S.pack(pcall(fn, ...))
    if not results[1] then return nil end
    local out = { n = results.n - 1 }
    for i = 2, results.n do out[i - 1] = results[i] end
    return out
end

function S.first(fn, ...)
    local results = S.call(fn, ...)
    if results == nil then return nil end
    return results[1]
end

function S.index(container, key) return container[key] end

-- Indexing a client namespace can raise, so the lookup is guarded.
function S.member(namespace, name)
    local ns = rawget(_G, namespace)
    if type(ns) ~= "table" then return nil end
    local ok, fn = pcall(S.index, ns, name)
    if not ok or not S.callable(fn) then return nil end
    return fn
end

function S.int(value, lo, hi)
    value = S.plain(value)
    if type(value) ~= "number" or value ~= value then return nil end
    if value ~= math.floor(value) or value < lo or value > hi then return nil end
    return value
end

function S.finite(value)
    value = S.plain(value)
    if type(value) ~= "number" or value ~= value or value == math.huge
        or value == -math.huge then
        return nil
    end
    return value
end

-- No fallback to the local clock: the window's `at` is part of a sighting's identity.
function S.serverNow()
    return S.int(S.first(rawget(_G, "GetServerTime")), 1, 2 ^ 53 - 1)
end

function S.frameNow()
    return S.finite(S.first(rawget(_G, "GetTime")))
end

function S.guarded(self, name, ...)
    local fn = self[name]
    if not S.callable(fn) then return nil end
    local ok, value = pcall(fn, self, ...)
    if not ok then return nil end
    return value
end

function S.validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

-- ── Arming ──────────────────────────────────────────────────────────────────

--- All of this comes from `APP_INFO`, so the answer can change only when a new one is accepted.
function BBB:SightingsArmed()
    return BBB.SIGHTINGS_ENABLED ~= false
        and S.guarded(self, "CollectionGeneration") ~= nil
        and S.guarded(self, "SightingsSyncAllowed") == true
        and (tonumber(S.guarded(self, "HelperMaxSightingsSchema")) or 0) >= 1
end

function S.armed()
    local ok, armed = pcall(BBB.SightingsArmed, BBB)
    return ok and armed == true
end

-- Read once per finished window. Only WoW Forever with a known region passes, and the ruleset is
-- confirmed again because a Hardcore row must never enter the normal market.
function S.marketOk(self)
    local memo = S.finalising
    if memo and memo.market ~= nil then return memo.market end
    local answer = false
    local resolve = self.UploadFlavorAndRegion
    if S.callable(resolve) then
        local ok, flavor, region = pcall(resolve, self)
        if ok and flavor == "forever" and type(region) == "string" then
            local confirm = self.ConfirmRulesetKey
            answer = true
            if S.callable(confirm) then
                local okConfirm, confirmed = pcall(confirm, self, region)
                answer = okConfirm and confirmed == true
            end
        end
    end
    if memo then memo.market = answer end
    return answer
end

-- ── Casts ───────────────────────────────────────────────────────────────────

function S.spellName(id)
    local name = S.plain(S.first(S.member("C_Spell", "GetSpellName"), id))
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

function S.baseName(id)
    local held = S.baseNames[id]
    if held then return held end
    local name = S.spellName(id)
    if name then S.baseNames[id] = name end
    return name
end

function S.rememberFamily(id, family)
    if S.familyMemoCount >= S.MAX_SPELL_MEMO then
        S.familyMemo, S.familyMemoCount = {}, 0
    end
    S.familyMemo[id] = family
    S.familyMemoCount = S.familyMemoCount + 1
end

-- A name the client cannot read yet is asked for again next time, not remembered as no family.
function S.familyOf(id)
    local held = S.familyMemo[id]
    if held ~= nil then return held or nil end
    for _, base in ipairs(S.FAMILIES) do
        if id == base[1] then
            S.rememberFamily(id, base[2])
            return base[2]
        end
    end
    local name = S.spellName(id)
    if name == nil then return nil end
    local unread = false
    for _, base in ipairs(S.FAMILIES) do
        local baseName = S.baseName(base[1])
        if baseName == nil then
            unread = true
        elseif baseName == name then
            S.rememberFamily(id, base[2])
            return base[2]
        end
    end
    if not unread then S.rememberFamily(id, false) end
    return nil
end

-- A gathering cast is kept apart, so another cast cannot replace it before its window opens.
function S.onCast(unit, spellId)
    if S.plain(unit) ~= "player" then return end
    local id = S.int(spellId, 1, S.I32_MAX)
    local now = S.frameNow()
    if id == nil or now == nil then return end
    local family = S.familyOf(id)
    if family then
        S.familyCast = { id = id, family = family, at = now }
    else
        S.otherCast = { id = id, at = now }
    end
end

function S.claim(w)
    local now = w.t
    if now == nil then return end
    local family = S.familyCast
    if family then
        local age = now - family.at
        if age >= 0 and age <= S.CLAIM_SECONDS and not family.claimed then
            family.claimed = true
            w.claim = family.family
        end
        if age >= 0 and age <= S.FAMILY_SPELL_SECONDS then
            w.familySpell = { id = family.id, age = age }
        end
    end
    local other = S.otherCast
    if other then
        local age = now - other.at
        if age >= 0 and age <= S.CLAIM_SECONDS then w.otherSpell = { id = other.id, age = age } end
    end
end

-- ── Sources ─────────────────────────────────────────────────────────────────

-- Only the type and id are kept from a GUID; a player's GUID gives nil.
function S.parseGuid(guid)
    if type(guid) ~= "string" then return nil end
    local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-[^-]*$")
    if kind == "Creature" or kind == "Vehicle" then return "creature", tonumber(id) end
    if kind == "GameObject" then return "object", tonumber(id) end
    if guid:match("^Item%-") then return "item", nil end
    return nil
end

-- The one carried item id the client holds locked (an input mid-salvage, a container being opened),
-- or nil where several are.
function S.lockedStackId()
    local containers = BBB.Containers
    if type(containers) ~= "table" or not S.callable(containers.readApi) then return nil end
    local ok, api = pcall(containers.readApi)
    if not ok or api == nil then return nil end
    local found, walked, record = nil, 0, {}
    for _, bag in ipairs(containers.carriedBags()) do
        for slot = 1, containers.slotCountOf(api, bag, S.MAX_BAG_SLOTS) do
            walked = walked + 1
            if walked > S.MAX_BAG_SLOTS then return nil end
            local held = containers.readSlot(api, bag, slot, record)
            if held and held.locked and S.int(held.itemId, 1, S.I32_MAX) then
                if found ~= nil and found ~= held.itemId then return nil end
                found = held.itemId
            end
        end
    end
    return found
end

function S.itemSourceId(guid)
    local id = S.int(S.first(S.member("C_Item", "GetItemIDByGUID"), guid), 1, S.I32_MAX)
    if id then return id end
    local ok, locked = pcall(S.lockedStackId)
    if ok and locked then return locked end
    return 0
end

-- Known only while the creature is the target or under the mouse; 0 and 0 otherwise.
function S.creatureDetail(guid)
    for _, unit in ipairs(S.UNITS) do
        local seen = S.plain(S.first(rawget(_G, "UnitGUID"), unit))
        if type(seen) == "string" and seen == guid then
            local level = S.int(S.first(rawget(_G, "UnitLevel"), unit), 1, 255) or 0
            local class = S.plain(S.first(rawget(_G, "UnitClassification"), unit))
            return level, (type(class) == "string" and S.RANK[class]) or 0
        end
    end
    return 0, 0
end

function S.nextSeq()
    S.seq = S.seq + 1
    return S.seq
end

-- The random generator's own next value goes into the seed, so a repeated clock does not replay a
-- sequence.
function S.mintSession()
    local seed = (tonumber(S.guarded(BBB, "ServerNow")) or 0) + (S.frameNow() or 0) * 1000
        + math.random(0, 1048575)
    if S.callable(math.randomseed) then
        pcall(math.randomseed, math.floor(seed) % 2147483647)
    end
    local id = math.random(0, 65535) * 65536 + math.random(0, 65535)
    if id < 1 then id = 1 end
    return id
end

-- Nil for a GUID that names no source.
function S.sourceFor(w, guid)
    if w.fishing then
        local fishing = w.sources[1]
        local kind, id = S.parseGuid(guid)
        if kind == "object" and fishing.guid == nil and S.int(id, 1, S.I32_MAX) then
            fishing.guid, fishing.id = guid, id
        end
        return fishing
    end
    local held = w.byGuid[guid]
    if held then return held end
    local kind, id = S.parseGuid(guid)
    if kind == nil then return nil end
    if kind ~= "item" and not S.int(id, 1, S.I32_MAX) then return nil end
    local source = { guid = guid, kind = kind, id = id or 0, level = 0, rank = 0 }
    if kind == "item" then source.id = S.itemSourceId(guid) end
    if kind == "creature" then source.level, source.rank = S.creatureDetail(guid) end
    source.seq = S.nextSeq()
    w.byGuid[guid] = source
    w.sources[#w.sources + 1] = source
    return source
end

-- ── Place and group ─────────────────────────────────────────────────────────

function S.vectorXY(vector)
    if type(vector) ~= "table" then return nil end
    local x, y
    local ok, getXY = pcall(S.index, vector, "GetXY")
    if ok and S.callable(getXY) then
        local read = S.call(getXY, vector)
        if read then x, y = read[1], read[2] end
    else
        local okX, vx = pcall(S.index, vector, "x")
        local okY, vy = pcall(S.index, vector, "y")
        if okX and okY then x, y = vx, vy end
    end
    x, y = S.finite(x), S.finite(y)
    if x == nil or y == nil then return nil end
    return x, y
end

function S.mapCell(v)
    local cell = math.floor(v * 10000 + 0.5)
    if cell < 0 then return 0 end
    if cell > 10000 then return 10000 end
    return cell
end

function S.coord(v)
    v = S.finite(v)
    if v == nil then return nil end
    local cell = math.floor(v + 0.5)
    if cell < S.I32_MIN or cell > S.I32_MAX then return nil end
    return cell
end

-- Each reading has its own presence flag, so an absent one is never taken for 0,0.
function S.readPlace()
    local place = { flags = 0 }
    local F = S.FLAG
    local map = S.int(S.first(S.member("C_Map", "GetBestMapForUnit"), "player"), 1, S.I32_MAX)
    if map then
        place.map = map
        place.flags = place.flags + F.map
        local vector = S.first(S.member("C_Map", "GetPlayerMapPosition"), map, "player")
        local x, y = S.vectorXY(S.plain(vector))
        if x then
            place.mapX, place.mapY = S.mapCell(x), S.mapCell(y)
            place.flags = place.flags + F.mapPos
        end
    end
    local position = S.call(rawget(_G, "UnitPosition"), "player")
    if position then
        local posY, posX = S.coord(position[1]), S.coord(position[2])
        if posY and posX then
            place.posY, place.posX = posY, posX
            place.flags = place.flags + F.worldPos
        end
        local instance = S.int(position[4], 0, S.I32_MAX)
        if instance then
            place.instanceId = instance
            place.flags = place.flags + F.instanceId
        end
    end
    if S.plain(S.first(rawget(_G, "IsInInstance"))) == true then
        place.flags = place.flags + F.inInstance
        if place.instanceId == nil then
            local info = S.call(rawget(_G, "GetInstanceInfo"))
            local instance = info and S.int(info[8], 0, S.I32_MAX)
            if instance then
                place.instanceId = instance
                place.flags = place.flags + F.instanceId
            end
        end
    end
    if S.plain(S.first(rawget(_G, "IsIndoors"))) == true then
        place.flags = place.flags + F.indoors
    end
    return place
end

-- From `Enum.LootMethod`'s number (0 to 5) or the older API's string.
function S.lootMethodCode(value)
    value = S.plain(value)
    if type(value) == "number" then
        local n = S.int(value, 0, 5)
        return n and n + 1 or 0
    end
    if type(value) == "string" then
        local word = value:lower()
        return S.LOOT_METHOD[S.LOOT_METHOD_ALIAS[word] or word] or 0
    end
    return 0
end

function S.readGroup()
    local members = S.int(S.first(rawget(_G, "GetNumGroupMembers")), 0, S.U32) or 0
    local size = 0
    if members >= 2 then size = math.min(members, S.MAX_GROUP) end
    local method = 0
    local modern = S.member("C_PartyInfo", "GetLootMethod")
    if modern then method = S.lootMethodCode(S.first(modern)) end
    if method == 0 then method = S.lootMethodCode(S.first(rawget(_G, "GetLootMethod"))) end
    return { size = size, method = method }
end

-- ── The loot window ─────────────────────────────────────────────────────────

-- Leaves the slot unread when its link or count is missing; the next loot event asks again.
function S.readItem(rec, slot)
    local link = S.plain(S.first(rawget(_G, "GetLootSlotLink"), slot))
    local info = S.call(rawget(_G, "GetLootSlotInfo"), slot)
    if type(link) ~= "string" or info == nil then return end
    local id, variant, variantUnread = S.linkItem(link)
    local count = S.int(info[3], 1, S.U32)
    if id == nil or count == nil then return end
    rec.itemId, rec.count = id, count
    rec.variant, rec.variantUnread = variant, variantUnread
    rec.quest = S.plain(info[7]) == true or (S.int(info[8], 1, S.I32_MAX) ~= nil)
end

-- Item id, variant (0 for none), and whether the link carries a variant we cannot read. An item
-- missing from the shipped suffix table has none to read, whatever its link says.
function S.linkItem(link)
    local containers = BBB.Containers
    if type(containers) ~= "table" or not S.callable(containers.ParseItemLink) then return nil end
    local ok, id, _, representable = pcall(containers.ParseItemLink, link)
    id = ok and S.int(id, 1, S.I32_MAX) or nil
    if id == nil then return nil end
    local variant = nil
    if S.callable(containers.PriceVariantOf) then
        local okVariant, value = pcall(containers.PriceVariantOf, link)
        if okVariant then variant = S.int(value, 1, S.MAX_VARIANT) end
    end
    local unread = variant == nil and representable == false
    if unread and S.callable(BBB.ItemRollsSuffixes) then
        local okListed, listed = pcall(BBB.ItemRollsSuffixes, BBB, id)
        if okListed and listed == false then unread = false end
    end
    return id, variant or 0, unread
end

-- A pair whose source is neither a GUID string nor a secret names nobody. It is kept apart with its
-- quantity, so a slot of only such pairs counts as one with no pairs.
function S.captureSlot(slot, slotType)
    local rec = { type = slotType, pairs = {}, nameless = {} }
    local read = S.call(rawget(_G, "GetLootSourceInfo"), slot)
    rec.pairsRead = read ~= nil
    if read then
        for i = 1, math.min(read.n, 2 * S.MAX_PAIRS), 2 do
            local raw = read[i]
            local pair = { qty = S.int(read[i + 1], 1, S.MAX_COIN) }
            if S.isSecret(raw) then
                pair.secret = true
                rec.pairs[#rec.pairs + 1] = pair
            elseif type(raw) == "string" then
                pair.guid = raw
                rec.pairs[#rec.pairs + 1] = pair
            else
                rec.nameless[#rec.nameless + 1] = pair
            end
        end
    end
    if slotType == S.SLOT_ITEM then S.readItem(rec, slot) end
    return rec
end

function S.slotType(slot)
    return S.int(S.first(rawget(_G, "GetLootSlotType"), slot), 0, 255)
end

function S.lootCount()
    local n = S.int(S.first(rawget(_G, "GetNumLootItems")), 0, S.U32) or 0
    if n > S.MAX_LOOT_SLOTS then n = S.MAX_LOOT_SLOTS end
    return n
end

-- Whether a captured slot now shows another window's loot, which means a `LOOT_CLOSED` was missed.
function S.otherWindow(w, n)
    for slot, held in pairs(w.slots) do
        local kind = slot <= n and S.slotType(slot) or nil
        if kind == S.SLOT_ITEM or kind == S.SLOT_MONEY then
            if kind ~= held.type then return true end
            local read = S.call(rawget(_G, "GetLootSourceInfo"), slot)
            local guid = read and S.plain(read[1])
            local was = held.pairs[1] and held.pairs[1].guid
            if type(guid) == "string" and type(was) == "string" and guid ~= was then
                return true
            end
            if kind == S.SLOT_ITEM and held.itemId then
                local link = S.plain(S.first(rawget(_G, "GetLootSlotLink"), slot))
                if type(link) == "string" then
                    local id, variant = S.linkItem(link)
                    if id ~= nil and (id ~= held.itemId or variant ~= held.variant) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

function S.open(holes)
    if S.session == nil then S.session = S.mintSession() end
    local w = { slots = {}, sources = {}, byGuid = {}, captured = 0, holes = holes }
    w.at = S.serverNow()
    w.t = S.frameNow()
    w.fishing = S.plain(S.first(rawget(_G, "IsFishingLoot"))) == true
    S.claim(w)
    if w.fishing then
        w.sources[1] = { kind = "fishing", id = 0, level = 0, rank = 0, seq = S.nextSeq() }
    end
    S.window = w
    return w
end

function S.attach(w, slot, rec)
    w.slots[slot] = rec
    w.captured = w.captured + 1
    for _, pair in ipairs(rec.pairs) do
        if pair.secret then
            -- A secret source is a lost sighting and still spends a number. A catch is numbered
            -- already and loses only its object id.
            if not w.secret then
                w.secret = true
                if not w.fishing then S.nextSeq() end
            end
        elseif pair.guid then
            pair.source = S.sourceFor(w, pair.guid)
        end
    end
end

-- Item sources store no place or group, so neither is read for a window of items alone.
function S.settleFacts(w)
    local wanted = w.fishing
    for _, source in ipairs(w.sources) do
        if source.kind ~= "item" then wanted = true end
    end
    if not wanted then return end
    w.place = S.readPlace()
    w.group = S.readGroup()
end

-- Both loot events come here: each call captures only the slots not captured yet, and the first
-- call that finds one makes the window.
function S.onLoot(ready)
    local n = S.lootCount()
    local w = S.window
    if ready and w and w.captured > 0 and S.otherWindow(w, n) then
        S.finalise(w)
        w = nil
    end
    local fresh, empties = {}, 0
    for slot = 1, n do
        local held = w and w.slots[slot]
        if held == nil then
            local kind = S.slotType(slot)
            if kind == S.SLOT_ITEM or kind == S.SLOT_MONEY then
                fresh[#fresh + 1] = { slot = slot, rec = S.captureSlot(slot, kind) }
            elseif kind ~= S.SLOT_CURRENCY then
                empties = empties + 1
            end
        elseif held.type == S.SLOT_ITEM and held.itemId == nil and not held.cleared
            and S.slotType(slot) == S.SLOT_ITEM then
            S.readItem(held, slot)
        end
    end
    if #fresh == 0 then return end
    if w == nil then w = S.open(empties > 0) end
    for _, entry in ipairs(fresh) do S.attach(w, entry.slot, entry.rec) end
    if w.place == nil then S.settleFacts(w) end
end

function S.onCleared(slot)
    local w = S.window
    local held = w and w.slots[tonumber(S.plain(slot)) or 0]
    if held then held.cleared = true end
end

function S.onClosed()
    local w = S.window
    if w == nil then return end
    S.finalise(w)
end

-- ── Finalising a window ─────────────────────────────────────────────────────

function S.tenths(age)
    local tenths = math.floor(age * 10 + 0.5)
    if tenths < 0 then return 0 end
    if tenths > 100 then return 100 end
    return tenths
end

-- An unrelated cast is stored for an object only, never for a creature or an item. An age of 255
-- means no cast.
function S.spellFor(w, kind)
    local cast = w.familySpell
    if cast == nil and kind == "object" then cast = w.otherSpell end
    if cast == nil then return 0, 255 end
    return cast.id, S.tenths(cast.age)
end

function S.methodFor(w, kind)
    local row = S.METHOD_BY_KIND[kind]
    return (w.claim and row[w.claim]) or row.default
end

-- Each source's share of a slot. When several pairs do not add up to the slot's count, the second
-- value says so. A nameless pair counts toward the sum but is nobody's share.
function S.shares(w, rec)
    if w.fishing then
        local copper = 0
        for _, list in ipairs({ rec.pairs, rec.nameless }) do
            for _, pair in ipairs(list) do copper = copper + (pair.qty or 0) end
        end
        local share = rec.type == S.SLOT_MONEY and copper or rec.count
        return { { source = w.sources[1], qty = share } }, false
    end
    local out, total, all = {}, 0, true
    for _, list in ipairs({ rec.pairs, rec.nameless }) do
        for _, pair in ipairs(list) do
            if pair.qty then total = total + pair.qty else all = false end
        end
    end
    local several = #rec.pairs + #rec.nameless > 1
    local adds = not several or (all and total == rec.count)
    for _, pair in ipairs(rec.pairs) do
        if pair.source then
            local qty = pair.qty
            if not several and qty == nil then qty = rec.count end
            out[#out + 1] = { source = pair.source, qty = qty }
        end
    end
    return out, rec.type == S.SLOT_ITEM and not adds
end

-- These sources may have held a share nobody could read, so their coin or items are marked
-- incomplete.
function S.markUnshared(w, rec, acc, sources)
    for _, source in ipairs(sources) do
        local a = acc[source]
        if rec.type == S.SLOT_MONEY then a.coinUnread = true else a.incomplete = true end
        if not rec.cleared and #w.sources == 1 then a.leftover = true end
    end
end

function S.settleSlot(w, rec, acc, memo)
    local everyone = w.sources
    if not rec.pairsRead then
        for _, source in ipairs(everyone) do
            acc[source].incomplete = true
            if rec.type == S.SLOT_MONEY then acc[source].coinUnread = true end
            if not rec.cleared and #everyone == 1 then acc[source].leftover = true end
        end
        return
    end
    local shares, uneven = S.shares(w, rec)
    if #rec.pairs == 0 and not w.fishing then
        S.markUnshared(w, rec, acc, everyone)
        return
    end
    for _, share in ipairs(shares) do
        local a = acc[share.source]
        if not rec.cleared then a.leftover = true end
        if rec.type == S.SLOT_MONEY then
            if share.qty and share.qty > 0 then
                a.coin = a.coin + share.qty
            else
                a.coinUnread = true
            end
        elseif rec.itemId == nil or rec.count == nil then
            a.incomplete = true
        else
            if uneven then a.incomplete = true end
            if rec.variantUnread then a.incomplete = true end
            local never = false
            if S.callable(BBB.SlotNeverListable) then
                local ok, answer = pcall(BBB.SlotNeverListable, BBB, nil, nil, rec.itemId, nil,
                    memo)
                never = ok and answer == true
            end
            if never then
                if rec.quest then
                    a.omittedQuest = a.omittedQuest + 1
                else
                    a.omittedBound = a.omittedBound + 1
                end
            elseif share.qty and share.qty >= 1 then
                -- A count past the readers' bound is left out and flagged, never clamped.
                if share.qty > S.MAX_COUNT then
                    a.incomplete = true
                elseif #a.items >= S.MAX_ITEMS then
                    a.omittedBound = a.omittedBound + 1
                    a.incomplete = true
                else
                    a.items[#a.items + 1] = { rec.itemId, share.qty, rec.variant or 0 }
                end
            end
        end
    end
    if #rec.nameless > 0 and not w.fishing then
        local shared, missed = {}, {}
        for _, share in ipairs(shares) do shared[share.source] = true end
        for _, source in ipairs(everyone) do
            if not shared[source] then missed[#missed + 1] = source end
        end
        S.markUnshared(w, rec, acc, missed)
    end
end

-- Per source GUID and method: whether its last window closed with something left, and when and
-- where it opened. Two generations, so a full memory never forgets everything at once.
function S.recall(key)
    local held = S.memNow[key]
    if held == nil then held = S.memPrev[key] end
    return held
end

function S.remember(key, leftover, w)
    if S.memNow[key] == nil then
        if S.memCount >= S.MEMORY_GENERATION then
            S.memPrev, S.memNow, S.memCount = S.memNow, {}, 0
        end
        S.memCount = S.memCount + 1
    end
    S.memNow[key] = { left = leftover, at = w.at, place = w.place }
end

-- The time limit counts only for a window that closed empty: one with something left can be opened
-- again later. A reading that either window lacks proves nothing, so the answer stays true.
function S.sameSpawn(held, w, kind)
    if kind == "item" then return true end
    if not held.left and type(held.at) == "number" and type(w.at) == "number"
        and w.at - held.at > S.REPEAT_SECONDS then
        return false
    end
    local a, b = held.place, w.place
    if type(a) ~= "table" or type(b) ~= "table" then return true end
    if a.instanceId ~= nil and b.instanceId ~= nil and a.instanceId ~= b.instanceId then
        return false
    end
    if a.posY == nil or b.posY == nil then return true end
    local dy, dx = a.posY - b.posY, a.posX - b.posX
    return dy * dy + dx * dx <= S.REPEAT_YARDS * S.REPEAT_YARDS
end

function S.details(w, source, a)
    local method = S.methodFor(w, source.kind)
    local spell, castAge = S.spellFor(w, source.kind)
    local d = {
        at = w.at, session = S.session, seq = source.seq,
        kind = source.kind, sourceId = source.id, method = method,
        spell = spell, castAge = castAge,
        coin = a.coinUnread and 0 or math.min(a.coin, S.MAX_COIN),
        coinUnread = a.coinUnread, itemsIncomplete = a.incomplete, holes = w.holes == true,
        omittedQuest = math.min(a.omittedQuest, S.MAX_OMITTED),
        omittedBound = math.min(a.omittedBound, S.MAX_OMITTED),
        items = a.items, groupSize = 0, lootMethod = 0, level = 0, rank = 0,
    }
    if source.kind == "creature" then d.level, d.rank = source.level, source.rank end
    if source.kind ~= "item" then
        d.place = w.place
        if w.group then d.groupSize, d.lootMethod = w.group.size, w.group.method end
    end
    local key = source.guid and (source.guid .. "#" .. S.METHOD[method]) or nil
    local held = key and S.recall(key)
    if held and S.sameSpawn(held, w, source.kind) then
        if held.left then d.remainder = true else d.again = true end
    end
    return d, key
end

-- A window that yields no source still spends a number, so a gap in `seq` is a lost sighting.
function S.finalise(w)
    if S.window == w then S.window = nil end
    if #w.sources == 0 then
        if not w.secret then S.nextSeq() end
        return
    end
    local acc = {}
    for _, source in ipairs(w.sources) do
        acc[source] = { coin = 0, omittedQuest = 0, omittedBound = 0, items = {} }
    end
    local memo = {}
    for slot = 1, S.MAX_LOOT_SLOTS do
        local rec = w.slots[slot]
        if rec then S.settleSlot(w, rec, acc, memo) end
    end
    S.finalising = {}
    for _, source in ipairs(w.sources) do
        local a = acc[source]
        local details, key = S.details(w, source, a)
        local ok, stored = pcall(BBB.RecordSighting, BBB, details)
        if ok and stored == true then S.recorded = S.recorded + 1 end
        if key then S.remember(key, a.leftover == true, w) end
    end
    S.finalising = nil
end

-- ── The store ───────────────────────────────────────────────────────────────

function S.validRef(value)
    return type(value) == "string" and #value == 16 and value:find("^[0-9a-f]+$") ~= nil
end

-- The same recipe as `mintStoreRef` in Ledger.lua: the clock and two random draws.
function S.mintRef(self)
    local seconds = math.floor(tonumber(S.guarded(self, "ServerNow")) or 0)
    local function draw()
        if not S.callable(math.random) then return 0 end
        local ok, value = pcall(math.random, 0, 65535)
        if not ok or type(value) ~= "number" then return 0 end
        return value
    end
    return ("%04x%04x%04x%04x"):format(math.floor(seconds / 65536) % 65536,
        seconds % 65536, draw(), draw())
end

function S.heal(store, field)
    local n = tonumber(store[field])
    if not n or n ~= n or n < 0 or n >= 2 ^ 53 or n ~= math.floor(n) then store[field] = 0 end
end

function S.bump(store, field)
    S.heal(store, field)
    store[field] = store[field] + 1
end

-- A new generation drops the rows. A corrupt `nextOrdinal` or `rows` refuses the store; the
-- counters heal to 0.
function S.store(self)
    local generation = S.guarded(self, "CollectionGeneration")
    if not generation then return nil end
    if not S.callable(BBB.CharacterDb) then return nil end
    local db = BBB.CharacterDb(true)
    if type(db) ~= "table" then return nil end
    local store = db[S.KEY]
    if type(store) ~= "table" then
        store = {}
        db[S.KEY] = store
    end
    if type(store.v) == "number" and store.v > S.SHAPE then return nil end
    store.v = S.SHAPE
    if store.generation ~= generation then
        store.generation = generation
        store.storeRef = nil
        store.nextOrdinal = 1
        store.uploadedThru = 0
        store.overflowLost = 0
        store.rows = {}
        S.written = nil
    end
    if not S.validSafeInteger(store.nextOrdinal) or type(store.rows) ~= "table" then
        return nil
    end
    S.heal(store, "uploadedThru")
    S.heal(store, "overflowLost")
    return store
end

-- For reads: never creates or repairs a store.
function S.peek()
    if not S.callable(BBB.CharacterDb) then return nil end
    local db = BBB.CharacterDb()
    local store = type(db) == "table" and db[S.KEY] or nil
    if type(store) ~= "table" or type(store.rows) ~= "table" then return nil end
    return store
end

-- The same rule as `applyStamp` in Ledger.lua. A stamp at or past the next ordinal means a restored
-- file that would reuse ordinals already sent, so the store takes a new identity.
function S.applyStamp(self, store, stamp)
    if type(stamp) ~= "table" then return end
    if not S.validSafeInteger(stamp.captureOrdinal) or stamp.generation ~= store.generation then
        return
    end
    if stamp.captureOrdinal >= store.nextOrdinal then
        store.storeRef = S.mintRef(self)
        store.uploadedThru = 0
        return
    end
    if stamp.captureOrdinal <= (tonumber(store.uploadedThru) or 0) then return end
    store.uploadedThru = stamp.captureOrdinal
end

function S.floor(self)
    local floor = S.guarded(self, "SightingsCaptureFloor")
    if type(floor) ~= "number" or floor < 0 or floor ~= math.floor(floor) then return 0 end
    return floor
end

function S.spent(store, row, floor)
    if type(row) ~= "table" then return true end
    local ordinal, at = row[1], row[2]
    if not S.validSafeInteger(ordinal) or not S.validSafeInteger(at) then return true end
    return ordinal <= (tonumber(store.uploadedThru) or 0) or at <= floor
end

-- Rows are scanned only when the oldest is spent, because an acknowledgement or a floor always
-- reaches that one first.
function S.maintain(self, store)
    if not S.validRef(store.storeRef) then store.storeRef = S.mintRef(self) end
    S.applyStamp(self, store, S.guarded(self, "SightingStoreUploadedThrough", store.storeRef))
    local floor = S.floor(self)
    if #store.rows == 0 or not S.spent(store, store.rows[1], floor) then return end
    local kept = {}
    for i = 1, #store.rows do
        local row = store.rows[i]
        if not S.spent(store, row, floor) then kept[#kept + 1] = row end
    end
    store.rows = kept
end

function S.cap()
    local cap = BBB.StoredBound(BBB.SIGHTINGS_QUEUE_MAX, 4000)
    if cap > MAX_SIGHTING_ROWS then cap = MAX_SIGHTING_ROWS end
    if cap < 1 then cap = 1 end
    return math.floor(cap)
end

-- Evicts the oldest rows past the cap and counts each loss. Past the eviction budget the new row is
-- refused instead.
function S.admit(store, row)
    local cap = S.cap()
    local budget = S.MAX_EVICTIONS
    while #store.rows >= cap and budget > 0 do
        table.remove(store.rows, 1)
        S.bump(store, "overflowLost")
        budget = budget - 1
    end
    if #store.rows >= cap then
        S.bump(store, "overflowLost")
        return false
    end
    store.rows[#store.rows + 1] = row
    return true
end

-- ── The row ─────────────────────────────────────────────────────────────────

-- `%d` is 32 bits on Windows under Lua 5.1, so larger values use `%.0f`, which can write "-0": zero
-- is written by hand.
function S.token(value)
    if value == 0 then return "0" end
    if value >= S.I32_MIN and value <= S.I32_MAX then return ("%d"):format(value) end
    return ("%.0f"):format(value)
end

function S.join(cells)
    local out = {}
    for i = 1, #cells do out[i] = S.token(cells[i]) end
    return table.concat(out, ",")
end

function S.whole(value, lo, hi)
    return type(value) == "number" and value == math.floor(value) and value >= lo
        and value <= hi
end

-- Packed as `major*1000000 + minor*1000 + patch`. 0 means unread or too large, and then no row is
-- written.
function S.addonVersion()
    local version = BBB.PACKAGE_VERSION
    if type(version) ~= "string" then return 0 end
    local major, minor, patch = version:match("^(%d+)%.(%d+)%.(%d+)")
    major, minor, patch = tonumber(major), tonumber(minor), tonumber(patch)
    if not major or minor >= 1000 or patch >= 1000 then return 0 end
    local packed = major * 1000000 + minor * 1000 + patch
    if not S.whole(packed, 1, S.I32_MAX) then return 0 end
    return packed
end

function S.clientBuild()
    local info = S.call(rawget(_G, "GetBuildInfo"))
    local build = info and S.plain(info[2])
    if type(build) ~= "string" or not build:find("^%d+$") then return 0 end
    local n = tonumber(build)
    if not S.whole(n, 0, S.I32_MAX) then return 0 end
    return n
end

-- Nil when any detail is out of range. The cell order is the stored format; `S.decode` and the
-- helper read it by position.
function S.cells(d)
    local F, W = S.FLAG, S.whole
    local addon = S.addonVersion()
    if addon < 1 then return nil end
    local kindCode, methodCode = S.KIND[d.kind], S.METHOD[d.method]
    if not kindCode or not methodCode or not S.METHODS_OF_KIND[d.kind][d.method] then return nil end
    if not W(d.at, 1, S.U32) or not W(d.session, 1, S.U32) or not W(d.seq, 1, S.U32) then
        return nil
    end
    if not W(d.sourceId, 0, S.I32_MAX) then return nil end
    if (d.kind == "creature" or d.kind == "object") and d.sourceId < 1 then return nil end
    if not W(d.spell, 0, S.I32_MAX) then return nil end
    if d.spell == 0 then
        if d.castAge ~= 255 then return nil end
    elseif not W(d.castAge, 0, 100) then
        return nil
    end
    local flags, place = 0, d.place
    local map, mapX, mapY, instance, posY, posX = 0, 0, 0, 0, 0, 0
    if place ~= nil then
        if d.kind == "item" or type(place) ~= "table" then return nil end
        local f = place.flags or 0
        if not W(f, 0, 63) then return nil end
        local function has(mask) return math.floor(f / mask) % 2 == 1 end
        if has(F.map) then
            if not W(place.map, 1, S.I32_MAX) then return nil end
            map = place.map
        end
        if has(F.mapPos) then
            if not W(place.mapX, 0, 10000) or not W(place.mapY, 0, 10000) then return nil end
            mapX, mapY = place.mapX, place.mapY
        end
        if has(F.instanceId) then
            if not W(place.instanceId, 0, S.I32_MAX) then return nil end
            instance = place.instanceId
        end
        if has(F.worldPos) then
            if not W(place.posY, S.I32_MIN, S.I32_MAX)
                or not W(place.posX, S.I32_MIN, S.I32_MAX) then
                return nil
            end
            posY, posX = place.posY, place.posX
        end
        flags = f
    end
    if d.itemsIncomplete then flags = flags + F.itemsIncomplete end
    if d.coinUnread then flags = flags + F.coinUnread end
    if d.remainder and d.again then return nil end
    if d.remainder then flags = flags + F.remainder end
    if d.again then flags = flags + F.again end
    if d.holes then flags = flags + F.holes end
    local group, lootMethod = d.groupSize or 0, d.lootMethod or 0
    if not (group == 0 or W(group, 2, S.MAX_GROUP)) or not W(lootMethod, 0, 6) then return nil end
    if d.kind == "item" and (group ~= 0 or lootMethod ~= 0) then return nil end
    local level, rank = d.level or 0, d.rank or 0
    if not W(level, 0, 255) or not W(rank, 0, 7) then return nil end
    if d.kind ~= "creature" and (level ~= 0 or rank ~= 0) then return nil end
    if not W(d.coin, 0, S.MAX_COIN) or (d.coinUnread and d.coin ~= 0) then return nil end
    if not W(d.omittedQuest, 0, S.MAX_OMITTED) or not W(d.omittedBound, 0, S.MAX_OMITTED) then
        return nil
    end
    local items = d.items or {}
    if type(items) ~= "table" or #items > S.MAX_ITEMS then return nil end
    local cells = {
        S.REV, addon, S.clientBuild(), d.session, d.seq,
        kindCode, d.sourceId, methodCode, d.spell, d.castAge,
        map, mapX, mapY, instance, posY, posX,
        flags, group, lootMethod, level, rank,
        d.coin, d.omittedQuest, d.omittedBound, #items,
    }
    for _, entry in ipairs(items) do
        if type(entry) ~= "table" or not W(entry[1], 1, S.I32_MAX)
            or not W(entry[2], 1, S.MAX_COUNT) or not W(entry[3], 0, S.MAX_VARIANT) then
            return nil
        end
        cells[#cells + 1] = entry[1]
        cells[#cells + 1] = entry[2]
        cells[#cells + 1] = entry[3]
    end
    return cells
end

-- Nil for any width or cell the helper would not parse. Only cells 15 and 16 (`posY`, `posX`) are
-- signed.
function S.split(packed)
    if type(packed) ~= "string" then return nil end
    local cells, n = {}, 0
    for raw in (packed .. ","):gmatch("([^,]*),") do
        n = n + 1
        if n > S.HEAD_CELLS + 3 * S.MAX_ITEMS then return nil end
        local pattern = (n == 15 or n == 16) and "^%-?%d+$" or "^%d+$"
        if not raw:find(pattern) then return nil end
        cells[n] = tonumber(raw)
    end
    if n < S.HEAD_CELLS or (n - S.HEAD_CELLS) % 3 ~= 0 then return nil end
    return cells, n
end

-- A row with any cell out of range is dropped, never repaired, as the helper does.
function S.decode(row)
    if type(row) ~= "table" then return nil end
    local ordinal, at = row[1], row[2]
    if not S.validSafeInteger(ordinal) or not S.whole(at, 1, S.U32) then return nil end
    local c, n = S.split(row[3])
    if not c then return nil end
    local W, F = S.whole, S.FLAG
    if not W(c[1], 1, 65535) or not W(c[2], 1, S.I32_MAX) or not W(c[3], 0, S.I32_MAX) then
        return nil
    end
    if not W(c[4], 1, S.U32) or not W(c[5], 1, S.U32) then return nil end
    local kind, method = S.KIND_BY_CODE[c[6]], S.METHOD_BY_CODE[c[8]]
    if not kind or not method or not S.METHODS_OF_KIND[kind][method] then return nil end
    if not W(c[7], 0, S.I32_MAX) or ((kind == "creature" or kind == "object") and c[7] < 1) then
        return nil
    end
    if not W(c[9], 0, S.I32_MAX) then return nil end
    if (c[9] == 0 and c[10] ~= 255) or (c[9] ~= 0 and not W(c[10], 0, 100)) then return nil end
    local flags = c[17]
    if not W(flags, 0, S.MAX_FLAGS) then return nil end
    local function has(mask) return math.floor(flags / mask) % 2 == 1 end
    if not W(c[11], 0, S.I32_MAX) or not W(c[12], 0, 10000) or not W(c[13], 0, 10000)
        or not W(c[14], 0, S.I32_MAX) or not W(c[15], S.I32_MIN, S.I32_MAX)
        or not W(c[16], S.I32_MIN, S.I32_MAX) then
        return nil
    end
    if has(F.map) and c[11] < 1 then return nil end
    if (not has(F.map) and c[11] ~= 0) or (not has(F.mapPos) and (c[12] ~= 0 or c[13] ~= 0))
        or (not has(F.instanceId) and c[14] ~= 0)
        or (not has(F.worldPos) and (c[15] ~= 0 or c[16] ~= 0)) then
        return nil
    end
    if has(F.remainder) and has(F.again) then return nil end
    if not (c[18] == 0 or W(c[18], 2, S.MAX_GROUP)) or not W(c[19], 0, 6) then return nil end
    if not W(c[20], 0, 255) or not W(c[21], 0, 7) then return nil end
    if kind ~= "creature" and (c[20] ~= 0 or c[21] ~= 0) then return nil end
    if kind == "item" and (flags % 64 ~= 0 or c[18] ~= 0 or c[19] ~= 0) then return nil end
    if not W(c[22], 0, S.MAX_COIN) or (has(F.coinUnread) and c[22] ~= 0) then return nil end
    if not W(c[23], 0, S.MAX_OMITTED) or not W(c[24], 0, S.MAX_OMITTED) then return nil end
    if not W(c[25], 0, S.MAX_ITEMS) or n ~= S.HEAD_CELLS + 3 * c[25] then return nil end
    local record = {
        ordinal = ordinal, at = at, rev = c[1], addon = c[2], build = c[3],
        session = c[4], seq = c[5], kind = kind, sourceId = c[7], method = method,
        spell = c[9], castAge = c[10], flags = flags,
        groupSize = c[18], lootMethod = S.LOOT_METHOD_BY_CODE[c[19]] or "unknown",
        level = c[20], rank = S.RANK_BY_CODE[c[21]] or "unknown",
        coin = c[22], omittedQuest = c[23], omittedBound = c[24], items = {},
        inInstance = has(F.inInstance), indoors = has(F.indoors),
        itemsIncomplete = has(F.itemsIncomplete), coinUnread = has(F.coinUnread),
        remainder = has(F.remainder), again = has(F.again), holes = has(F.holes),
    }
    if has(F.map) then record.map = c[11] end
    if has(F.mapPos) then record.mapX, record.mapY = c[12], c[13] end
    if has(F.instanceId) then record.instanceId = c[14] end
    if has(F.worldPos) then record.posY, record.posX = c[15], c[16] end
    for i = 1, c[25] do
        local base = S.HEAD_CELLS + 3 * (i - 1)
        local itemId, count, variant = c[base + 1], c[base + 2], c[base + 3]
        if not W(itemId, 1, S.I32_MAX) or not W(count, 1, S.MAX_COUNT)
            or not W(variant, 0, S.MAX_VARIANT) then
            return nil
        end
        record.items[i] = { itemId = itemId, count = count, variant = variant }
    end
    return record
end

function S.refuse(reason)
    S.refusals[reason] = (S.refusals[reason] or 0) + 1
    return false, reason
end

-- Remembers where this session's rows start, so they can be taken back if the realm turns out to be
-- Hardcore.
function S.noteWritten(store, ordinal)
    if S.written == nil or S.written.generation ~= store.generation then
        S.written = { generation = store.generation, from = ordinal }
    end
end

--- The only writer of the store. `details` is what `S.details` builds, with `lootMethod` and `rank`
--- as codes. Returns true, or false and the reason.
function BBB:RecordSighting(details)
    if not self:SightingsArmed() then return S.refuse("not_armed") end
    if type(details) ~= "table" then return S.refuse("invalid_details") end
    if details.at == nil then return S.refuse("no_server_clock") end
    if not S.marketOk(self) then return S.refuse("no_market") end
    local ok, cells = pcall(S.cells, details)
    if not ok or not cells then return S.refuse("invalid_details") end
    local store = S.store(self)
    if not store then return S.refuse("store_unreadable") end
    S.maintain(self, store)
    local ordinal = store.nextOrdinal
    if not S.admit(store, { ordinal, details.at, S.join(cells) }) then
        return S.refuse("overflow")
    end
    store.nextOrdinal = ordinal + 1
    S.noteWritten(store, ordinal)
    return true
end

-- ── Policy, ruleset and the frame ───────────────────────────────────────────

function S.register(event)
    local frame = S.frame
    if event == "UNIT_SPELLCAST_SUCCEEDED" and S.callable(frame.RegisterUnitEvent) then
        pcall(frame.RegisterUnitEvent, frame, event, "player")
    else
        pcall(frame.RegisterEvent, frame, event)
    end
end

-- Disarming forgets the open window and the casts but keeps the session's numbering.
function S.sync()
    local frame = S.frame
    if frame == nil then return end
    local armed = S.armed()
    if armed == S.listening then return end
    S.listening = armed
    for _, event in ipairs(S.EVENTS) do
        if armed then S.register(event) else pcall(frame.UnregisterEvent, frame, event) end
    end
    if not armed then S.window, S.familyCast, S.otherCast = nil, nil, nil end
end

S.HANDLERS = {
    LOOT_READY = function() S.onLoot(true) end,
    LOOT_OPENED = function() S.onLoot(false) end,
    LOOT_SLOT_CLEARED = function(slot) S.onCleared(slot) end,
    LOOT_CLOSED = function() S.onClosed() end,
    UNIT_SPELLCAST_SUCCEEDED = function(unit, _, spellId) S.onCast(unit, spellId) end,
}

function S.dispatch(_, event, ...)
    if not S.armed() then return end
    local handler = S.HANDLERS[event]
    if handler then pcall(handler, ...) end
end

function S.start()
    if S.frame ~= nil then return end
    local create = rawget(_G, "CreateFrame")
    if not S.callable(create) then return end
    local ok, made = pcall(create, "Frame")
    if not ok or type(made) ~= "table" then return end
    S.frame = made
    pcall(made.SetScript, made, "OnEvent", S.dispatch)
    S.sync()
end

--- Called when a new `APP_INFO` is accepted.
function BBB:SightingsPolicyChanged()
    S.sync()
    local held = S.peek()
    if held == nil or S.guarded(self, "CollectionGeneration") == nil then return end
    local store = S.store(self)
    if store then S.maintain(self, store) end
end

--- Called once the client reports Hardcore: the rows this session wrote under the normal market are
--- taken back.
function BBB:RetractRulesetSightings()
    if S.guarded(self, "ForeverRulesetHardcore") ~= true then return end
    S.window = nil
    local written = S.written
    S.written = nil
    local store = S.peek()
    if written == nil or store == nil or store.generation ~= written.generation then return end
    local kept = {}
    for i = 1, #store.rows do
        local row = store.rows[i]
        if type(row) == "table" and type(row[1]) == "number" and row[1] < written.from then
            kept[#kept + 1] = row
        end
    end
    store.rows = kept
end

S.start()

BBB._seams.SightingRows = function()
    local out = {}
    local store = S.peek()
    local generation = S.guarded(BBB, "CollectionGeneration")
    if store == nil or generation == nil or store.generation ~= generation then return out end
    for i = 1, #store.rows do
        local record = S.decode(store.rows[i])
        if record then
            record.uploaded = record.ordinal <= (tonumber(store.uploadedThru) or 0)
            out[#out + 1] = record
        end
    end
    return out
end

BBB._seams.SightingState = function()
    local store = S.peek()
    local registered = {}
    local frame = S.frame
    if frame ~= nil and S.callable(frame.IsEventRegistered) then
        for _, event in ipairs(S.EVENTS) do
            local ok, on = pcall(frame.IsEventRegistered, frame, event)
            if ok and on then registered[event] = true end
        end
    end
    local refusals = {}
    for reason, count in pairs(S.refusals) do refusals[reason] = count end
    local window = nil
    if S.window then
        window = { captured = S.window.captured, sources = #S.window.sources,
            fishing = S.window.fishing, holes = S.window.holes == true,
            claim = S.window.claim }
    end
    return {
        armed = S.armed(), listening = S.listening, registered = registered,
        rows = store and #store.rows or 0, capacity = S.cap(),
        nextOrdinal = store and store.nextOrdinal or nil,
        uploadedThru = store and tonumber(store.uploadedThru) or 0,
        overflowLost = store and tonumber(store.overflowLost) or 0,
        storeRef = store and store.storeRef or nil,
        generation = store and store.generation or nil,
        session = S.session, seq = S.seq, window = window,
        memory = S.memCount, refusals = refusals, recorded = S.recorded,
    }
end
