-- Records where WoW Forever's service NPCs and mailboxes stand and what vendors offer, from the
-- windows the player opens: ids, places and days, never a name, a price or another player.

local _, BBB = ...

if BBB.WORLD_FACTS_ENABLED == nil then BBB.WORLD_FACTS_ENABLED = true end

BBB.WORLD_FACTS_QUEUE_MAX = BBB.WORLD_FACTS_QUEUE_MAX or 600

local MAX_WORLD_FACT_ROWS = 800

local S = {
    KEY = "worldFacts",
    -- A store with a newer shape is refused, never overwritten.
    SHAPE = 1,
    -- The capture rules' revision, cell 2 of every row.
    REV = 1,
    HEAD_CELLS = 20,
    MAX_ITEMS = 64,
    MAX_UNITS = 1000,
    -- Rows one character writes on one UTC day.
    MAX_DAY_ROWS = 300,
    MAX_EVICTIONS = 32,
    MAX_TRAINER_SERVICES = 400,
    MAX_CLASS_LINES = 8,
    MAX_GOSSIP_OPTIONS = 32,
    MAX_CLASS = 31,
    MAX_DAY = 65535,
    DAY_SECONDS = 86400,
    CELL_YARDS = 10,
    -- Yards the character may have moved while a window was open. An NPC answers within about five
    -- yards, while a boat or a zeppelin carries the character farther within seconds.
    STILL_YARDS = 15,
    -- Windows held open at once; past it the oldest is let go.
    MAX_HELD = 4,
    U32 = 4294967295,
    I32_MIN = -2147483648,
    I32_MAX = 2147483647,

    -- Saved codes. The desktop app's reader holds the same ones, so never renumber them.
    KIND = { place = 1, stock = 2 },
    OBJECT = { creature = 1, object = 2 },
    SERVICE = {
        trainer = 1, innkeeper = 2, banker = 4, auctioneer = 8, vendor = 16, stable = 32,
        mailbox = 64,
    },
    SERVICE_ORDER = { "trainer", "innkeeper", "banker", "auctioneer", "vendor", "stable", "mailbox" },
    MAX_SERVICES = 127,
    TRAINER = { class = 1, profession = 2 },
    FACTION = { unknown = 0, alliance = 1, horde = 2, neither = 3 },
    FLAG = { map = 1, mapPos = 2, height = 4 },
    MAX_FLAGS = 7,
    ITEM_FLAG = { limited = 1, otherCost = 2 },
    MAX_ITEM_FLAGS = 3,
    -- Skill line ids. A row says 0 when the profession could not be read.
    PROFESSION_LINES = { 129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393, 755, 773 },

    -- Members of `Enum.TrainerType`; any other counts as "other".
    TRAINER_KINDS = { General = "general", Tradeskills = "profession", Pet = "pet" },
    FACTION_WORDS = { Alliance = "alliance", Horde = "horde", Neutral = "neither" },
    -- Icon file ids, the only thing used of a talk option. Trainers and vendors are missing because
    -- their own windows say more.
    GOSSIP_ICONS = { [132050] = "banker", [132052] = "innkeeper", [528409] = "auctioneer" },
    -- Members of `Enum.PlayerInteractionType`, with their documented numbers for a client without
    -- that table. Trainers and vendors are missing because at this event the client can still
    -- answer for the previous window.
    INTERACTIONS = {
        { "Banker", 8, "banker" }, { "AccountBanker", 67, "banker" },
        { "CharacterBanker", 68, "banker" }, { "MailInfo", 17, "mailbox" },
        { "Binder", 20, "innkeeper" }, { "Auctioneer", 21, "auctioneer" },
        { "StableMaster", 22, "stable" },
    },
    EVENTS = {
        "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "TRAINER_SHOW", "MERCHANT_SHOW",
        "MERCHANT_UPDATE", "MERCHANT_CLOSED", "MAIL_SHOW", "PET_STABLE_SHOW", "CONFIRM_BINDER",
        "GOSSIP_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", "TRAINER_CLOSED", "MAIL_CLOSED",
        "PET_STABLE_CLOSED", "GOSSIP_CLOSED",
    },
    -- Everything this file may read from the client; a test holds it to the list.
    READS = {
        "CreateFrame", "GetBuildInfo", "UnitGUID", "UnitPlayerControlled", "UnitFactionGroup",
        "UnitClassBase", "UnitPosition", "UnitOnTaxi", "UnitInVehicle", "IsInInstance",
        "IsTradeskillTrainer", "GetNumTrainerServices", "GetTrainerServiceSkillLine",
        "GetNumTalentTabs", "GetTalentTabInfo",
        "CanMerchantRepair", "GetMerchantNumItems", "GetMerchantItemID", "GetMerchantItemInfo",
        "GetMerchantFilter", "LE_LOOT_FILTER_ALL",
        "C_Map.GetBestMapForUnit", "C_Map.GetPlayerMapPosition", "C_Trainer.GetTrainerType",
        "C_TradeSkillUI.GetTradeSkillDisplayName", "C_MerchantFrame.GetItemInfo",
        "C_GossipInfo.GetOptions", "Enum.PlayerInteractionType", "Enum.TrainerType",
    },

    -- Session state: never saved.
    merchant = nil,
    held = {},
    seen = nil,
    written = nil,
    refusals = {},
    recorded = 0,
    frame = nil,
    listening = false,
}

S.READ_SET = {}
for _, name in ipairs(S.READS) do S.READ_SET[name] = true end
S.KIND_BY_CODE, S.OBJECT_BY_CODE, S.TRAINER_BY_CODE, S.FACTION_BY_CODE = {}, {}, {}, {}
for word, code in pairs(S.KIND) do S.KIND_BY_CODE[code] = word end
for word, code in pairs(S.OBJECT) do S.OBJECT_BY_CODE[code] = word end
for word, code in pairs(S.TRAINER) do S.TRAINER_BY_CODE[code] = word end
for word, code in pairs(S.FACTION) do S.FACTION_BY_CODE[code] = word end
S.PROFESSION_LINE_SET = {}
for _, line in ipairs(S.PROFESSION_LINES) do S.PROFESSION_LINE_SET[line] = true end

-- ── Reading the client ──────────────────────────────────────────────────────

function S.callable(value) return type(value) == "function" end

function S.plain(value) return BBB.PlainValue(value) end

function S.index(container, key) return container[key] end

-- Indexing a client value can raise.
function S.field(container, key)
    if type(container) ~= "table" then return nil end
    local ok, value = pcall(S.index, container, key)
    if not ok then return nil end
    return S.plain(value)
end

-- nil for a name that is not in `S.READS`.
function S.value(name)
    if not S.READ_SET[name] then return nil end
    local namespace, member = name:match("^([%w_]+)%.([%w_]+)$")
    if namespace == nil then return rawget(_G, name) end
    return S.field(rawget(_G, namespace), member)
end

function S.fn(name)
    local fn = S.value(name)
    if not S.callable(fn) then return nil end
    return fn
end

function S.pack(...) return { n = select("#", ...), ... } end

-- The client's answers from the `from`th on, so that a price before them is never kept.
function S.tail(name, from, ...)
    local fn = S.fn(name)
    if fn == nil then return nil end
    local results = S.pack(pcall(fn, ...))
    if not results[1] then return nil end
    local out = { n = 0 }
    for i = from + 1, results.n do
        out.n = out.n + 1
        out[out.n] = results[i]
    end
    return out
end

function S.call(name, ...) return S.tail(name, 1, ...) end

function S.first(name, ...)
    local results = S.call(name, ...)
    if results == nil then return nil end
    return S.plain(results[1])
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

-- Today's UTC day number on the server clock, or nil.
function S.today()
    local now = S.finite(S.guarded(BBB, "ServerNow"))
    if now == nil or now < 1 then return nil end
    return S.int(math.floor(now / S.DAY_SECONDS), 1, S.MAX_DAY)
end

-- ── Arming ──────────────────────────────────────────────────────────────────

--- All of this comes from `APP_INFO`, so the answer can change only when a new policy is accepted.
function BBB:WorldFactsArmed()
    return BBB.WORLD_FACTS_ENABLED ~= false
        and S.guarded(self, "CollectionGeneration") ~= nil
        and S.guarded(self, "WorldFactsSyncAllowed") == true
        and (tonumber(S.guarded(self, "HelperMaxWorldFactsSchema")) or 0) >= 1
end

function S.armed()
    local ok, armed = pcall(BBB.WorldFactsArmed, BBB)
    return ok and armed == true
end

-- WoW Forever in a region the wire knows, asked again at every write, so that a Hardcore realm
-- never writes into the normal market.
function S.marketOk(self)
    local resolve = self.UploadFlavorAndRegion
    if not S.callable(resolve) then return false end
    local ok, flavor, region = pcall(resolve, self)
    if not ok or flavor ~= "forever" or type(region) ~= "string" then return false end
    local confirm = self.ConfirmRulesetKey
    if not S.callable(confirm) then return true end
    local okConfirm, confirmed = pcall(confirm, self, region)
    return okConfirm and confirmed == true
end

-- ── Who and where ───────────────────────────────────────────────────────────

-- Only the type and the id of the GUID are used. A unit that a player controls is nobody, and so is
-- one the client will not answer for.
function S.who()
    local guid = S.first("UnitGUID", "npc")
    if type(guid) ~= "string" then return nil end
    local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-[^-]*$")
    id = S.int(tonumber(id), 1, S.I32_MAX)
    if id == nil then return nil end
    if kind == "GameObject" then return { objectKind = "object", id = id } end
    if kind ~= "Creature" then return nil end
    if S.first("UnitPlayerControlled", "npc") ~= false then return nil end
    return { objectKind = "creature", id = id }
end

function S.faction()
    local word = S.first("UnitFactionGroup", "npc")
    return type(word) == "string" and S.FACTION_WORDS[word] or "unknown"
end

-- True only when the client answers exactly false: a missing call, a nil or a secret refuses.
function S.notOn(name)
    if S.fn(name) == nil then return false end
    return S.first(name, "player") == false
end

-- A map position as two fractions from 0 to 1.
function S.vectorXY(vector)
    if type(vector) ~= "table" then return nil end
    local x, y
    local ok, getXY = pcall(S.index, vector, "GetXY")
    if ok and S.callable(getXY) then
        local okXY, vx, vy = pcall(getXY, vector)
        if okXY then x, y = vx, vy end
    else
        x, y = S.field(vector, "x"), S.field(vector, "y")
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

-- nil inside an instance, on a taxi, in a vehicle or without a world position. The map, the
-- position on it and the height are optional, each with its flag.
function S.readPlace()
    local instance = S.call("IsInInstance")
    if instance == nil or S.plain(instance[1]) ~= false then return nil end
    -- `type` sees a secret's real type, while `S.plain` makes it nil. Anything but "none" is an
    -- instance.
    if type(instance[2]) ~= "nil" and S.plain(instance[2]) ~= "none" then return nil end
    if not S.notOn("UnitOnTaxi") or not S.notOn("UnitInVehicle") then return nil end
    local position = S.call("UnitPosition", "player")
    if position == nil then return nil end
    local posY, posX = S.coord(position[1]), S.coord(position[2])
    local continent = S.int(position[4], 0, S.I32_MAX)
    if posY == nil or posX == nil or continent == nil or (posY == 0 and posX == 0) then
        return nil
    end
    local place = { flags = 0, posY = posY, posX = posX, continent = continent }
    local F = S.FLAG
    local height = S.coord(position[3])
    if height ~= nil and height ~= 0 then
        place.posZ = height
        place.flags = place.flags + F.height
    end
    local map = S.int(S.first("C_Map.GetBestMapForUnit", "player"), 1, S.I32_MAX)
    if map then
        place.map = map
        place.flags = place.flags + F.map
        local x, y = S.vectorXY(S.first("C_Map.GetPlayerMapPosition", map, "player"))
        if x then
            place.mapX, place.mapY = S.mapCell(x), S.mapCell(y)
            place.flags = place.flags + F.mapPos
        end
    end
    return place
end

-- ── What a window serves ────────────────────────────────────────────────────

-- Class, weapon, riding and portal trainers all answer "general".
function S.trainerKind()
    local answer = S.int(S.first("C_Trainer.GetTrainerType"), 0, S.I32_MAX)
    local kinds = S.value("Enum.TrainerType")
    if answer == nil or type(kinds) ~= "table" then return nil end
    for name, value in pairs(kinds) do
        if type(name) == "string" and S.plain(value) == answer then
            return S.TRAINER_KINDS[name] or "other"
        end
    end
    return nil
end

-- The skill line a profession trainer teaches, or 0 if unclear. Services name their line in the
-- client's language, so the names are compared with the client's own.
function S.skillLine()
    local lines = {}
    for _, line in ipairs(S.PROFESSION_LINES) do
        local name = S.first("C_TradeSkillUI.GetTradeSkillDisplayName", line)
        if type(name) == "string" and name ~= "" then lines[name] = line end
    end
    local count = S.int(S.first("GetNumTrainerServices"), 0, S.U32) or 0
    if count > S.MAX_TRAINER_SERVICES then count = S.MAX_TRAINER_SERVICES end
    local found = 0
    for i = 1, count do
        local name = S.first("GetTrainerServiceSkillLine", i)
        local line = type(name) == "string" and lines[name] or nil
        if line then
            if found ~= 0 and found ~= line then return 0 end
            found = line
        end
    end
    return found
end

-- The names of the player's class skill lines, or nil. They come from the talent tabs, because no
-- call that names the lines directly has been confirmed in the game. A tab's name is the first
-- answer, or the second after an id.
function S.classLines()
    local count = S.int(S.first("GetNumTalentTabs"), 1, S.MAX_CLASS_LINES)
    if count == nil then return nil end
    local lines = {}
    for i = 1, count do
        local tab = S.call("GetTalentTabInfo", i)
        if tab == nil then return nil end
        local name = S.plain(tab[1])
        if type(name) == "number" then name = S.plain(tab[2]) end
        if type(name) ~= "string" or name == "" then return nil end
        lines[name] = true
    end
    return lines
end

-- A class trainer's services are all on the class's own lines and cover at least two. Weapon and
-- riding trainers teach other lines, and a portal trainer only one of the Mage's.
function S.classTrainer()
    local lines = S.classLines()
    if lines == nil then return false end
    local count = S.int(S.first("GetNumTrainerServices"), 1, S.MAX_TRAINER_SERVICES)
    if count == nil then return false end
    local seen, distinct = {}, 0
    for i = 1, count do
        local line = S.first("GetTrainerServiceSkillLine", i)
        if type(line) ~= "string" or not lines[line] then return false end
        if not seen[line] then
            seen[line] = true
            distinct = distinct + 1
        end
    end
    return distinct >= 2
end

-- The trainer's type with its class or skill line; nil for a pet trainer or an unclear one. A class
-- trainer teaches the class of whoever opens the window.
function S.trainerFacts()
    local kind = S.trainerKind()
    if kind == "pet" then return nil end
    local tradeskill = S.first("IsTradeskillTrainer")
    if tradeskill == true or kind == "profession" then return "profession", S.skillLine() end
    if kind ~= "general" or tradeskill ~= false then return nil end
    local class = S.call("UnitClassBase", "player")
    local id = class and S.int(class[2], 1, S.MAX_CLASS)
    if id == nil or not S.classTrainer() then return nil end
    return "class", id
end

function S.gossipServices()
    local options = S.first("C_GossipInfo.GetOptions")
    if type(options) ~= "table" then return nil end
    local services, any = {}, false
    for i = 1, S.MAX_GOSSIP_OPTIONS do
        local option = S.field(options, i)
        if type(option) ~= "table" then break end
        local icon = S.int(S.field(option, "overrideIconID"), 1, S.I32_MAX)
            or S.int(S.field(option, "icon"), 1, S.I32_MAX)
        local service = icon and S.GOSSIP_ICONS[icon]
        if service then
            services[service] = true
            any = true
        end
    end
    if not any then return nil end
    return services
end

function S.interactionService(kind)
    kind = S.int(kind, 0, S.I32_MAX)
    if kind == nil then return nil end
    local enum = S.value("Enum.PlayerInteractionType")
    for _, row in ipairs(S.INTERACTIONS) do
        local value = row[2]
        if type(enum) == "table" then value = S.int(S.field(enum, row[1]), 0, S.I32_MAX) end
        if value ~= nil and value == kind then return row[3] end
    end
    return nil
end

-- ── Observing a window ──────────────────────────────────────────────────────

-- Holds what the window shows until its event `close` fires (for interaction type `kind`, if
-- given).
function S.observe(services, close, kind)
    local who = S.who()
    if who == nil then return S.refuse("no_npc") end
    local place = S.readPlace()
    if place == nil then return S.refuse("no_place") end
    local details = {
        kind = "place", day = S.today(), objectKind = who.objectKind, id = who.id,
        services = services, repairs = false, place = place, faction = "unknown",
    }
    if who.objectKind == "creature" then details.faction = S.faction() end
    if services.vendor then details.repairs = S.first("CanMerchantRepair") == true end
    if services.trainer then
        local trainerType, detail = S.trainerFacts()
        if trainerType == nil then return S.refuse("trainer_unplaced") end
        details.trainerType = trainerType
        if trainerType == "class" then details.classId = detail else details.skillLine = detail end
    end
    local npc = S.npcOf(who)
    S.hold({ close = close, kind = kind, npc = npc,
        key = ("%s|%s|%s|%s"):format(close, tostring(kind), tostring(S.servicesMask(services)), npc),
        details = details })
    return true
end

function S.one(service, close, kind) return S.observe({ [service] = true }, close, kind) end

-- The same window again replaces the earlier record, and another NPC's records are let go.
function S.hold(item)
    local kept = {}
    for _, held in ipairs(S.held) do
        if held.npc == item.npc and held.key ~= item.key then kept[#kept + 1] = held end
    end
    kept[#kept + 1] = item
    while #kept > S.MAX_HELD do table.remove(kept, 1) end
    S.held = kept
end

function S.npcOf(who)
    return who and (who.objectKind .. ":" .. who.id) or nil
end

-- A window at another NPC means the last one is gone without its close event, so what it held is
-- dropped.
function S.opened()
    local npc = S.npcOf(S.who())
    local kept = {}
    for _, held in ipairs(S.held) do
        if npc ~= nil and held.npc == npc then kept[#kept + 1] = held end
    end
    S.held = kept
    if S.merchant ~= nil and "creature:" .. S.merchant.id ~= npc then S.merchant = nil end
end

function S.still(first, now)
    if now == nil or first == nil or now.continent ~= first.continent then return false end
    local dy, dx = now.posY - first.posY, now.posX - first.posX
    return dy * dy + dx * dx <= S.STILL_YARDS * S.STILL_YARDS
end

-- Writes what the window showed, but only if the character still stands where it was read.
function S.release(close, kind)
    kind = S.int(kind, 0, S.I32_MAX)
    local held, kept, here = S.held, {}, nil
    S.held = {}
    for _, item in ipairs(held) do
        if item.close == close and (item.kind == nil or item.kind == kind) then
            if here == nil then here = S.readPlace() or false end
            if here and S.still(item.details.place, here) then
                item.details.day = S.today() or item.details.day
                local ok, stored = pcall(S.write, BBB, item.details)
                if ok and stored == true then S.recorded = S.recorded + 1 end
            else
                S.refuse("moved")
            end
        else
            kept[#kept + 1] = item
        end
    end
    for _, item in ipairs(kept) do S.held[#S.held + 1] = item end
    if close == "MERCHANT_CLOSED" then
        if here == nil and S.merchant ~= nil then here = S.readPlace() or false end
        S.flushStock(here)
    end
end

-- `{ id, units, flags }`: never a price, and never how many of a limited supply are left.
function S.stockItem(i)
    local id = S.int(S.first("GetMerchantItemID", i), 1, S.I32_MAX)
    if id == nil then return nil end
    local units, available, other
    local info = S.first("C_MerchantFrame.GetItemInfo", i)
    if type(info) == "table" then
        units = S.field(info, "stackCount")
        available = S.field(info, "numAvailable")
        other = S.field(info, "hasExtendedCost")
    else
        local rest = S.tail("GetMerchantItemInfo", 4, i)
        if rest then
            units, available, other = S.plain(rest[1]), S.plain(rest[2]), S.plain(rest[5])
        end
    end
    units = S.int(units, 1, S.MAX_UNITS)
    available = S.int(available, -1, S.I32_MAX)
    if units == nil or available == nil or type(other) ~= "boolean" then return nil end
    local flags = 0
    if available >= 0 then flags = flags + S.ITEM_FLAG.limited end
    if other then flags = flags + S.ITEM_FLAG.otherCost end
    return { id, units, flags }
end

-- With a class filter on, the merchant list shows only part of the stock.
function S.listShowsAll()
    if S.fn("GetMerchantFilter") == nil then return true end
    local all = S.int(S.value("LE_LOOT_FILTER_ALL"), 0, S.I32_MAX)
    return all ~= nil and S.int(S.first("GetMerchantFilter"), 0, S.I32_MAX) == all
end

function S.readStock()
    if not S.listShowsAll() then
        S.refuse("stock_filtered")
        return nil
    end
    local count = S.int(S.first("GetMerchantNumItems"), 0, S.U32) or 0
    if count > S.MAX_ITEMS then count = S.MAX_ITEMS end
    local items = {}
    for i = 1, count do
        local item = S.stockItem(i)
        if item then items[#items + 1] = item end
    end
    return items
end

-- The stock is read now and at every update, and the fullest list is written when the window
-- closes.
function S.onMerchantShow()
    S.merchant = nil
    S.one("vendor", "MERCHANT_CLOSED")
    local who = S.who()
    if who == nil or who.objectKind ~= "creature" then return end
    local place = S.readPlace()
    if place == nil then return end
    local items = S.readStock()
    if items == nil then return end
    S.merchant = { id = who.id, place = place, day = S.today(), items = items }
end

-- Uses the day of the writing: a window open past midnight must not write an older day than the
-- store's newest.
function S.flushStock(here)
    local pending = S.merchant
    S.merchant = nil
    if pending == nil or #pending.items == 0 then return end
    if not (here and S.still(pending.place, here)) then return S.refuse("moved") end
    local ok, stored = pcall(BBB.RecordWorldFact, BBB, {
        kind = "stock", day = S.today() or pending.day, id = pending.id, place = pending.place,
        items = pending.items,
    })
    if ok and stored == true then S.recorded = S.recorded + 1 end
end

function S.onMerchantUpdate()
    local pending = S.merchant
    if pending == nil then return end
    local again = S.readStock()
    if again ~= nil and #again > #pending.items then pending.items = again end
end

-- ── The store ───────────────────────────────────────────────────────────────

function S.validRef(value)
    return type(value) == "string" and #value == 16 and value:find("^[0-9a-f]+$") ~= nil
end

-- The same recipe as `mintStoreRef` in `Ledger.lua`: 16 bits at a time, because `%x` is limited to
-- 32 bits on Windows.
function S.mintRef(self)
    local now = S.finite(S.guarded(self, "ServerNow"))
    local seconds = (now and now >= 0 and now < 2 ^ 53) and math.floor(now) or 0
    local function draw()
        if not S.callable(math.random) then return 0 end
        local ok, value = pcall(math.random, 0, 65535)
        if not ok or type(value) ~= "number" then return 0 end
        return value
    end
    return ("%04x%04x%04x%04x"):format(math.floor(seconds / 65536) % 65536,
        seconds % 65536, draw(), draw())
end

-- A numeric string in the saved file would raise at the first comparison.
function S.heal(store, field)
    local n = tonumber(store[field])
    if not n or n ~= n or n < 0 or n >= 2 ^ 53 or n ~= math.floor(n) then n = 0 end
    store[field] = n
end

function S.bump(store, field)
    S.heal(store, field)
    store[field] = store[field] + 1
end

-- A new account generation starts the store over. Damaged ordinals or rows refuse every write; the
-- rest heals.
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
        store.dayLost = 0
        store.seenDay = 0
        store.seenRows = 0
        store.seenKeys = ""
        store.rows = {}
        S.written, S.seen = nil, nil
    end
    if not S.validSafeInteger(store.nextOrdinal) or type(store.rows) ~= "table" then
        return nil
    end
    S.heal(store, "uploadedThru")
    S.heal(store, "overflowLost")
    S.heal(store, "dayLost")
    S.heal(store, "seenDay")
    S.heal(store, "seenRows")
    if type(store.seenKeys) ~= "string" then store.seenKeys = "" end
    return store
end

-- Never creates the store.
function S.peek()
    if not S.callable(BBB.CharacterDb) then return nil end
    local db = BBB.CharacterDb()
    local store = type(db) == "table" and db[S.KEY] or nil
    if type(store) ~= "table" or type(store.rows) ~= "table" then return nil end
    return store
end

-- The same rule as `applyStamp` in `Ledger.lua`. A stamp at or past the next ordinal means an older
-- file was restored, so the store takes a new identity.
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

-- A row on or before this UTC day is never uploaded. -1 for none.
function S.floorDay(self)
    local floor = S.guarded(self, "WorldFactsCaptureFloor")
    if type(floor) ~= "number" or floor < 1 or floor ~= math.floor(floor) then return -1 end
    return math.floor(floor / S.DAY_SECONDS)
end

function S.spent(store, row, floorDay)
    if type(row) ~= "table" then return true end
    local ordinal, day = row[1], row[2]
    if not S.validSafeInteger(ordinal) or not S.validSafeInteger(day) then return true end
    return ordinal <= (tonumber(store.uploadedThru) or 0) or day <= floorDay
end

-- Looks at every row, because a store from an older build may hold its days out of order.
function S.maintain(self, store)
    if not S.validRef(store.storeRef) then store.storeRef = S.mintRef(self) end
    S.applyStamp(self, store, S.guarded(self, "WorldFactStoreUploadedThrough", store.storeRef))
    local floorDay = S.floorDay(self)
    local rows, kept = store.rows, nil
    for i = 1, #rows do
        if S.spent(store, rows[i], floorDay) then
            if kept == nil then
                kept = {}
                for j = 1, i - 1 do kept[j] = rows[j] end
            end
        elseif kept ~= nil then
            kept[#kept + 1] = rows[i]
        end
    end
    if kept ~= nil then store.rows = kept end
end

function S.cap()
    local cap = BBB.StoredBound(BBB.WORLD_FACTS_QUEUE_MAX, 600)
    if cap > MAX_WORLD_FACT_ROWS then cap = MAX_WORLD_FACT_ROWS end
    if cap < 1 then cap = 1 end
    return math.floor(cap)
end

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

-- The keys already written on `day`, saved so that a /reload does not write them twice.
function S.dayMemory(store, day)
    if store.seenDay ~= day then
        store.seenDay, store.seenRows, store.seenKeys = day, 0, ""
        S.seen = nil
    end
    if S.seen == nil or S.seen.day ~= day or S.seen.store ~= store then
        local keys = {}
        for key in store.seenKeys:gmatch("[^;]+") do keys[key] = true end
        S.seen = { day = day, store = store, keys = keys }
    end
    return S.seen.keys
end

-- One row a day for an NPC with the same services in the same ten-yard cell, and one for a vendor's
-- stock.
function S.dayKey(d)
    if d.kind == "stock" then return ("s%d"):format(d.id) end
    local p = d.place
    return ("p%d.%d.%d.%d.%d"):format(d.id, d.servicesMask, p.continent,
        math.floor(p.posX / S.CELL_YARDS), math.floor(p.posY / S.CELL_YARDS))
end

-- ── The row ─────────────────────────────────────────────────────────────────

-- `%d` wraps past 32 bits on Windows, and `%.0f` can print "-0".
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
    local info = S.call("GetBuildInfo")
    local build = info and S.plain(info[2])
    if type(build) ~= "string" or not build:find("^%d+$") then return 0 end
    local n = tonumber(build)
    if not S.whole(n, 0, S.I32_MAX) then return 0 end
    return n
end

-- The wire refuses a mailbox beside any other service.
function S.servicesMask(services)
    if type(services) ~= "table" then return nil end
    local mask = 0
    for word, on in pairs(services) do
        local bit = S.SERVICE[word]
        if bit == nil or on ~= true then return nil end
        mask = mask + bit
    end
    if mask == 0 or (services.mailbox and mask ~= S.SERVICE.mailbox) then return nil end
    return mask
end

function S.has(mask, bit) return math.floor(mask / bit) % 2 == 1 end

-- Flags, map, map x, map y, continent, y, x, height; nil if any is out of range.
function S.placeCells(place)
    local F, W = S.FLAG, S.whole
    if type(place) ~= "table" or not W(place.flags, 0, S.MAX_FLAGS) then return nil end
    local f = place.flags
    local map, mapX, mapY, height = 0, 0, 0, 0
    if S.has(f, F.map) then
        if not W(place.map, 1, S.I32_MAX) then return nil end
        map = place.map
    end
    if S.has(f, F.mapPos) then
        if not S.has(f, F.map) or not W(place.mapX, 0, 10000) or not W(place.mapY, 0, 10000) then
            return nil
        end
        mapX, mapY = place.mapX, place.mapY
    end
    if S.has(f, F.height) then
        if not W(place.posZ, S.I32_MIN, S.I32_MAX) or place.posZ == 0 then return nil end
        height = place.posZ
    end
    if not W(place.continent, 0, S.I32_MAX) or not W(place.posY, S.I32_MIN, S.I32_MAX)
        or not W(place.posX, S.I32_MIN, S.I32_MAX) then
        return nil
    end
    return { f, map, mapX, mapY, place.continent, place.posY, place.posX, height }
end

-- The 20 head cells and three for each item, or nil. The same rules as the wire's `WorldFact`, so
-- nothing is written that another side refuses.
function S.cells(d)
    local W = S.whole
    local addon, build = S.addonVersion(), S.clientBuild()
    if addon < 1 or build < 1 then return nil end
    if not W(d.day, 1, S.MAX_DAY) or not W(d.id, 1, S.I32_MAX) then return nil end
    local place = S.placeCells(d.place)
    if place == nil then return nil end
    local head
    if d.kind == "place" then
        local mask = S.servicesMask(d.services)
        local object = S.OBJECT[d.objectKind]
        local faction = S.FACTION[d.faction]
        if mask == nil or object == nil or faction == nil or type(d.repairs) ~= "boolean" then
            return nil
        end
        if (object == S.OBJECT.object) ~= (mask == S.SERVICE.mailbox) then return nil end
        if d.repairs and not S.has(mask, S.SERVICE.vendor) then return nil end
        local trainer, detail = 0, 0
        if S.has(mask, S.SERVICE.trainer) then
            trainer = S.TRAINER[d.trainerType]
            if trainer == S.TRAINER.class and W(d.classId, 1, S.MAX_CLASS) and d.skillLine == nil then
                detail = d.classId
            elseif trainer == S.TRAINER.profession and d.classId == nil
                and (d.skillLine == 0 or S.PROFESSION_LINE_SET[d.skillLine]) then
                detail = d.skillLine
            else
                return nil
            end
        elseif d.trainerType ~= nil or d.classId ~= nil or d.skillLine ~= nil then
            return nil
        end
        d.servicesMask = mask
        head = { S.KIND.place, S.REV, addon, build, object, d.id, mask, d.repairs and 1 or 0,
            trainer, detail, faction }
    elseif d.kind == "stock" then
        local items = d.items
        if type(items) ~= "table" or #items < 1 or #items > S.MAX_ITEMS then return nil end
        head = { S.KIND.stock, S.REV, addon, build, S.OBJECT.creature, d.id, 0, 0, 0, 0, 0 }
    else
        return nil
    end
    local cells = head
    for _, cell in ipairs(place) do cells[#cells + 1] = cell end
    local items = d.kind == "stock" and d.items or {}
    cells[#cells + 1] = #items
    -- By index, so a hole refuses the row rather than writing fewer triples than its count.
    for i = 1, #items do
        local entry = items[i]
        if type(entry) ~= "table" or not W(entry[1], 1, S.I32_MAX)
            or not W(entry[2], 1, S.MAX_UNITS) or not W(entry[3], 0, S.MAX_ITEM_FLAGS) then
            return nil
        end
        cells[#cells + 1] = entry[1]
        cells[#cells + 1] = entry[2]
        cells[#cells + 1] = entry[3]
    end
    return cells
end

-- Cells 17 to 19 (y, x and height) are the only signed ones.
function S.split(packed)
    if type(packed) ~= "string" then return nil end
    local cells, n = {}, 0
    for raw in (packed .. ","):gmatch("([^,]*),") do
        n = n + 1
        if n > S.HEAD_CELLS + 3 * S.MAX_ITEMS then return nil end
        local pattern = (n >= 17 and n <= 19) and "^%-?%d+$" or "^%d+$"
        if not raw:find(pattern) then return nil end
        cells[n] = tonumber(raw)
    end
    if n < S.HEAD_CELLS or (n - S.HEAD_CELLS) % 3 ~= 0 then return nil end
    return cells, n
end

-- A damaged row is dropped, never repaired, as in the desktop app's reader.
function S.decode(row)
    if type(row) ~= "table" then return nil end
    local ordinal, day = row[1], row[2]
    if not S.validSafeInteger(ordinal) or not S.whole(day, 1, S.MAX_DAY) then return nil end
    local c, n = S.split(row[3])
    if not c then return nil end
    local W, F = S.whole, S.FLAG
    local kind = S.KIND_BY_CODE[c[1]]
    if not kind or not W(c[2], 1, 65535) or not W(c[3], 1, S.I32_MAX)
        or not W(c[4], 1, S.I32_MAX) or not W(c[6], 1, S.I32_MAX) then
        return nil
    end
    local flags = c[12]
    if not W(flags, 0, S.MAX_FLAGS) then return nil end
    local place = { flags = flags, continent = c[16], posY = c[17], posX = c[18] }
    if S.has(flags, F.map) then place.map = c[13] end
    if S.has(flags, F.mapPos) then place.mapX, place.mapY = c[14], c[15] end
    if S.has(flags, F.height) then place.posZ = c[19] end
    if S.placeCells(place) == nil
        or (not S.has(flags, F.map) and c[13] ~= 0)
        or (not S.has(flags, F.mapPos) and (c[14] ~= 0 or c[15] ~= 0))
        or (not S.has(flags, F.height) and c[19] ~= 0) then
        return nil
    end
    place.flags = nil
    local record = {
        ordinal = ordinal, day = day, kind = kind, rev = c[2], addon = c[3], build = c[4],
        id = c[6], place = place,
    }
    if not W(c[20], 0, S.MAX_ITEMS) or n ~= S.HEAD_CELLS + 3 * c[20] then return nil end
    if kind == "stock" then
        if c[5] ~= S.OBJECT.creature or c[7] ~= 0 or c[8] ~= 0 or c[9] ~= 0 or c[10] ~= 0
            or c[11] ~= 0 or c[20] < 1 then
            return nil
        end
        record.items = {}
        for i = 1, c[20] do
            local base = S.HEAD_CELLS + 3 * (i - 1)
            local itemId, units, itemFlags = c[base + 1], c[base + 2], c[base + 3]
            if not W(itemId, 1, S.I32_MAX) or not W(units, 1, S.MAX_UNITS)
                or not W(itemFlags, 0, S.MAX_ITEM_FLAGS) then
                return nil
            end
            record.items[i] = { itemId = itemId, units = units,
                limited = S.has(itemFlags, S.ITEM_FLAG.limited),
                otherCost = S.has(itemFlags, S.ITEM_FLAG.otherCost) }
        end
        return record
    end
    local object, mask = S.OBJECT_BY_CODE[c[5]], c[7]
    if not object or not W(mask, 1, S.MAX_SERVICES) or not W(c[8], 0, 1) or c[20] ~= 0 then
        return nil
    end
    if (object == "object") ~= (mask == S.SERVICE.mailbox) then return nil end
    if S.has(mask, S.SERVICE.mailbox) and mask ~= S.SERVICE.mailbox then return nil end
    if c[8] == 1 and not S.has(mask, S.SERVICE.vendor) then return nil end
    local faction = S.FACTION_BY_CODE[c[11]]
    if not faction then return nil end
    record.objectKind, record.faction, record.repairs = object, faction, c[8] == 1
    record.services = {}
    for _, word in ipairs(S.SERVICE_ORDER) do
        if S.has(mask, S.SERVICE[word]) then record.services[#record.services + 1] = word end
    end
    local trainer = S.TRAINER_BY_CODE[c[9]]
    if S.has(mask, S.SERVICE.trainer) ~= (trainer ~= nil) then return nil end
    if trainer == "class" then
        if not W(c[10], 1, S.MAX_CLASS) then return nil end
        record.classId = c[10]
    elseif trainer == "profession" then
        if c[10] ~= 0 and not S.PROFESSION_LINE_SET[c[10]] then return nil end
        record.skillLine = c[10]
    elseif c[9] ~= 0 or c[10] ~= 0 then
        return nil
    end
    record.trainerType = trainer
    return record
end

function S.refuse(reason)
    S.refusals[reason] = (S.refusals[reason] or 0) + 1
    return false, reason
end

-- Lets a late Hardcore answer take this session's rows back.
function S.noteWritten(store, ordinal)
    if S.written == nil or S.written.generation ~= store.generation then
        S.written = { generation = store.generation, from = ordinal }
    end
end

--- The only writer. Returns true, or false and the reason. `details` holds `kind` ("place" or
--- "stock"), `day`, `id` and `place`. A place adds `objectKind`, `services` (a set of words),
--- `repairs`, `faction`, and `trainerType` with `classId` or `skillLine`; a stock adds `items`,
--- each `{ itemId, units, flags }`.
function BBB:RecordWorldFact(details) return S.write(self, details) end

function S.write(self, details)
    if not self:WorldFactsArmed() then return S.refuse("not_armed") end
    if type(details) ~= "table" then return S.refuse("invalid_details") end
    if not S.marketOk(self) then return S.refuse("no_market") end
    local ok, cells = pcall(S.cells, details)
    if not ok or not cells then return S.refuse("invalid_details") end
    -- A day too far ahead would refuse every real day after it as `stale_day`.
    local today = S.today()
    if today == nil or details.day > today + 1 then return S.refuse("future_day") end
    if details.day <= S.floorDay(self) then return S.refuse("before_floor") end
    local store = S.store(self)
    if not store then return S.refuse("store_unreadable") end
    S.maintain(self, store)
    -- An older day would reset the memory and the count of the newest one.
    if details.day < store.seenDay then return S.refuse("stale_day") end
    local keys = S.dayMemory(store, details.day)
    local key = S.dayKey(details)
    if keys[key] then return S.refuse("duplicate") end
    if store.seenRows >= S.MAX_DAY_ROWS then
        S.bump(store, "dayLost")
        return S.refuse("day_full")
    end
    local ordinal = store.nextOrdinal
    if not S.admit(store, { ordinal, details.day, S.join(cells) }) then
        return S.refuse("overflow")
    end
    store.nextOrdinal = ordinal + 1
    keys[key] = true
    store.seenRows = store.seenRows + 1
    store.seenKeys = store.seenKeys == "" and key or (store.seenKeys .. ";" .. key)
    S.noteWritten(store, ordinal)
    return true
end

-- ── Policy, ruleset and the frame ───────────────────────────────────────────

S.HANDLERS = {
    PLAYER_INTERACTION_MANAGER_FRAME_SHOW = function(kind)
        local service = S.interactionService(kind)
        if service then
            S.one(service, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", S.int(kind, 0, S.I32_MAX))
        end
    end,
    TRAINER_SHOW = function() S.one("trainer", "TRAINER_CLOSED") end,
    MERCHANT_SHOW = function() S.onMerchantShow() end,
    MERCHANT_UPDATE = function() S.onMerchantUpdate() end,
    MAIL_SHOW = function() S.one("mailbox", "MAIL_CLOSED") end,
    PET_STABLE_SHOW = function() S.one("stable", "PET_STABLE_CLOSED") end,
    -- The innkeeper's question has no closing event, but the talk window it comes from has.
    CONFIRM_BINDER = function() S.one("innkeeper", "GOSSIP_CLOSED") end,
    GOSSIP_SHOW = function()
        local services = S.gossipServices()
        if services then S.observe(services, "GOSSIP_CLOSED") end
    end,
}
for _, close in ipairs({ "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", "TRAINER_CLOSED", "MERCHANT_CLOSED",
    "MAIL_CLOSED", "PET_STABLE_CLOSED", "GOSSIP_CLOSED" }) do
    S.HANDLERS[close] = function(kind) S.release(close, kind) end
end

function S.sync()
    local frame = S.frame
    if frame == nil then return end
    local armed = S.armed()
    if armed == S.listening then return end
    S.listening = armed
    for _, event in ipairs(S.EVENTS) do
        if armed then
            pcall(frame.RegisterEvent, frame, event)
        else
            pcall(frame.UnregisterEvent, frame, event)
        end
    end
    if not armed then S.merchant, S.held = nil, {} end
end

-- `CONFIRM_BINDER` is missing because it is asked inside a talk window.
S.OPENS = { PLAYER_INTERACTION_MANAGER_FRAME_SHOW = true, TRAINER_SHOW = true, MERCHANT_SHOW = true,
    MAIL_SHOW = true, PET_STABLE_SHOW = true, GOSSIP_SHOW = true }

function S.dispatch(_, event, ...)
    if not S.armed() then return end
    if S.OPENS[event] then pcall(S.opened) end
    local handler = S.HANDLERS[event]
    if handler then pcall(handler, ...) end
end

function S.start()
    if S.frame ~= nil then return end
    local create = S.fn("CreateFrame")
    if create == nil then return end
    local ok, made = pcall(create, "Frame")
    if not ok or type(made) ~= "table" then return end
    S.frame = made
    pcall(made.SetScript, made, "OnEvent", S.dispatch)
    S.sync()
end

--- Called when `Bridge.lua` accepts a policy. Applies a new generation, acknowledgement or floor at
--- once.
function BBB:WorldFactsPolicyChanged()
    S.sync()
    local held = S.peek()
    if held == nil or S.guarded(self, "CollectionGeneration") == nil then return end
    local store = S.store(self)
    if store then S.maintain(self, store) end
end

--- The client may report a Hardcore realm only later. The rows this session wrote as the normal
--- market's are then taken back.
function BBB:RetractRulesetWorldFacts()
    if S.guarded(self, "ForeverRulesetHardcore") ~= true then return end
    S.merchant, S.held = nil, {}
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

BBB._seams.WorldFactRows = function()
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

BBB._seams.WorldFactState = function()
    local store = S.peek()
    local registered = {}
    local frame = S.frame
    if frame ~= nil and S.callable(frame.IsEventRegistered) then
        for _, event in ipairs(S.EVENTS) do
            local ok, on = pcall(frame.IsEventRegistered, frame, event)
            if ok and on then registered[event] = true end
        end
    end
    local refusals, reads, events = {}, {}, {}
    for reason, count in pairs(S.refusals) do refusals[reason] = count end
    for i, name in ipairs(S.READS) do reads[i] = name end
    for i, name in ipairs(S.EVENTS) do events[i] = name end
    return {
        armed = S.armed(), listening = S.listening, registered = registered,
        events = events, reads = reads,
        rows = store and #store.rows or 0, capacity = S.cap(), dayRowCap = S.MAX_DAY_ROWS,
        nextOrdinal = store and store.nextOrdinal or nil,
        uploadedThru = store and tonumber(store.uploadedThru) or 0,
        overflowLost = store and tonumber(store.overflowLost) or 0,
        dayLost = store and tonumber(store.dayLost) or 0,
        seenDay = store and store.seenDay or nil, seenRows = store and store.seenRows or 0,
        storeRef = store and store.storeRef or nil,
        generation = store and store.generation or nil,
        stockPending = S.merchant ~= nil, refusals = refusals, recorded = S.recorded,
    }
end
