-- WorldFacts.lua — where WoW Forever's trainers, innkeepers, bankers, auctioneers, stable
-- masters, vendors and mailboxes stand and what a vendor offers, as this character's own game
-- shows them, for the `world_facts` lane. A record names a non-player character or a mailbox
-- by the game's own id alone, a place by the coordinates the client reports and a day by its
-- UTC day number: never a name, a title, a tooltip, talk or option text, a price, another
-- player, or anything inside an instance.
--
-- Reads only. Every handler runs inside a client event on a private frame registered while
-- the lane is armed (BBB:WorldFactsArmed); nothing is timed, opened, closed, bought or
-- clicked, and nothing is drawn or printed. A window's facts are held in memory from its
-- opening and written at its close only where the character still stands where it was read. Every client function is reached through
-- S.READS, one list a test holds, and every answer passes BBB.PlainValue before any
-- operator: a secret costs the datum or the record, never an error.
--
-- The store is `BootyBayBrokerCharDB.worldFacts`: rows `{ ordinal, day, "<cells>" }`, a head
-- of 20 decimal cells then one triple per item a vendor offers, with its own identity,
-- ordinals, acknowledgement, floor, cap and eviction. BBB:RecordWorldFact is its one writer.
-- The cell codes are on-disk codes, declared here and in the helper's reader, never derived.

local _, BBB = ...

if BBB.WORLD_FACTS_ENABLED == nil then BBB.WORLD_FACTS_ENABLED = true end

-- The shipped cap; the structural ceiling below bounds any override.
BBB.WORLD_FACTS_QUEUE_MAX = BBB.WORLD_FACTS_QUEUE_MAX or 600

local MAX_WORLD_FACT_ROWS = 800

local S = {
    KEY = "worldFacts",
    -- The store's shape stamp: a store a newer build wrote is refused, never written over.
    SHAPE = 1,
    -- The capture rules' revision, cell 2 of every row.
    REV = 1,
    HEAD_CELLS = 20,
    MAX_ITEMS = 64,
    MAX_UNITS = 1000,
    -- Rows one character writes on one UTC day; past it the capture waits for the next.
    MAX_DAY_ROWS = 300,
    MAX_EVICTIONS = 32,
    MAX_TRAINER_SERVICES = 400,
    MAX_CLASS_LINES = 8,
    MAX_GOSSIP_OPTIONS = 32,
    MAX_CLASS = 31,
    MAX_DAY = 65535,
    DAY_SECONDS = 86400,
    CELL_YARDS = 10,
    -- Yards a character may stand from where a window was read when it closes: an NPC answers
    -- within about five yards and each body's reach, so one who never left it is closer than
    -- this even where walking off closed the window, while a boat or a zeppelin carries the
    -- character farther within seconds.
    STILL_YARDS = 15,
    -- Windows held open at once; past it the oldest is let go.
    MAX_HELD = 4,
    U32 = 4294967295,
    I32_MIN = -2147483648,
    I32_MAX = 2147483647,

    -- ON-DISK CODES.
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
    -- The profession skill lines a profession trainer may name; 0 is a profession unread.
    PROFESSION_LINES = { 129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393, 755, 773 },

    -- Enum.TrainerType's members as the client names them; any other member is "other".
    TRAINER_KINDS = { General = "general", Tradeskills = "profession", Pet = "pet" },
    -- The client's words for an NPC's faction.
    FACTION_WORDS = { Alliance = "alliance", Horde = "horde", Neutral = "neither" },
    -- A talk window counts by its options' icons alone. The trainer's and the vendor's icons
    -- are left to their own windows, which say more.
    GOSSIP_ICONS = { [132050] = "banker", [132052] = "innkeeper", [528409] = "auctioneer" },
    -- Enum.PlayerInteractionType's members and the numbers it documents, for a client that
    -- publishes no such table. A trainer and a vendor are left to their own windows: at the
    -- manager's event the client can still answer the previous window's services.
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
    -- Every client function and table this file reads, and nothing else.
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

-- `container[key]`, plain, or nil: indexing a client value can raise.
function S.field(container, key)
    if type(container) ~= "table" then return nil end
    local ok, value = pcall(S.index, container, key)
    if not ok then return nil end
    return S.plain(value)
end

-- A name of S.READS, `Name` or `Namespace.Name`, as the client holds it; nil for any other.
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

-- A client call through S.READS, pcall'd, its returns from `from` on packed (`n` the count):
-- the returns before `from` are never kept.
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

-- The first return, plain, or nil.
function S.first(name, ...)
    local results = S.call(name, ...)
    if results == nil then return nil end
    return S.plain(results[1])
end

-- A plain whole number in [lo, hi], or nil.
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

-- An addon accessor through `self`, pcall'd: nil where it is absent or raises.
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

--- Whether the capture listens: the switch on, a collection generation, the `world_facts`
--- grant and a helper that drains the store. All from APP_INFO, so the accepted-policy hook
--- is the only moment the answer can change.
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

-- WoW Forever and a region the wire names, re-checked against the live ruleset, as every
-- write keyed by region is: a Hardcore, CN or unread client refuses.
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

-- The window's NPC or mailbox: of its GUID only the type and the sixth field. A player, a
-- pet, a vehicle, a secret, anything a player controls, and a creature the client cannot
-- say no player controls, is nobody.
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

-- The NPC's faction: "unknown" wherever the client's answer is not one of its three words.
function S.faction()
    local word = S.first("UnitFactionGroup", "npc")
    return type(word) == "string" and S.FACTION_WORDS[word] or "unknown"
end

-- Whether the character is not on what `name` asks about: an answer of exactly false. A
-- client with no such call cannot tell, and refuses as a 1, a nil, a raise or a secret does.
function S.notOn(name)
    if S.fn(name) == nil then return false end
    return S.first(name, "player") == false
end

-- A map position's two coordinates, each in 0..1 on the map, or nil.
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

-- Where the character stands, or nil: outside an instance, off a taxi and a vehicle, with a
-- world position the client answers. The map, its position and the height each carry their
-- own presence.
function S.readPlace()
    local instance = S.call("IsInInstance")
    if instance == nil or S.plain(instance[1]) ~= false then return nil end
    -- `type` answers a secret's real type; anything but "none" there is some instance.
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

-- The trainer window's kind by the member of Enum.TrainerType the client answers: "general"
-- (the window a class trainer, a weapon master, a riding trainer and a portal trainer all
-- open), "profession", "pet" or "other"; nil where the client answers none.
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

-- The profession a trainer's services teach, by skill line, or 0: each service's skill line
-- matched to the client's own name for a profession line, every match agreeing.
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

-- The one seam where the call that names the opener's own class skill lines plugs in: the
-- names as a set, or nil. Until an in-game reading confirms the call (decision 93), the
-- talent tabs' names are read, an id or the name first; a tab it cannot name gives none.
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

-- Whether a General trainer teaches the opener's class: every service it lists is on one of
-- the class's own lines and they span two of them. A weapon master's and a riding trainer's
-- lines are no class's, and a portal trainer's spells are all on one of the Mage's.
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

-- A trainer's type and its class or skill line, or nil for a pet trainer or one the client
-- cannot place. A class trainer teaches the class of whoever opens it.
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

-- The services a talk window's options name by their icons, or nil.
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

-- The services of an interaction type, by Enum.PlayerInteractionType where the client
-- publishes it and by the documented numbers where it does not.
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

-- One place record for the window in front of the character, serving `services`, held until
-- the window's close event `close` (of interaction type `kind`, where named).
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

-- An observation waits for its window's close, held by that close, its kind, its services and its
-- NPC: the same again replaces it, and it never shares the store with another NPC's.
function S.hold(item)
    local kept = {}
    for _, held in ipairs(S.held) do
        if held.npc == item.npc and held.key ~= item.key then kept[#kept + 1] = held end
    end
    kept[#kept + 1] = item
    while #kept > S.MAX_HELD do table.remove(kept, 1) end
    S.held = kept
end

-- One NPC or mailbox of `S.who`, as one string.
function S.npcOf(who)
    return who and (who.objectKind .. ":" .. who.id) or nil
end

-- A window opening at another NPC, or at one the client cannot name, lets go of every fact and
-- stock still held for the last: their windows are gone, and only their own close writes them.
function S.opened()
    local npc = S.npcOf(S.who())
    local kept = {}
    for _, held in ipairs(S.held) do
        if npc ~= nil and held.npc == npc then kept[#kept + 1] = held end
    end
    S.held = kept
    if S.merchant ~= nil and "creature:" .. S.merchant.id ~= npc then S.merchant = nil end
end

-- Whether `now`, read at a window's close, stands within STILL_YARDS of `first`, read at its
-- opening, on the same continent.
function S.still(first, now)
    if now == nil or first == nil or now.continent ~= first.continent then return false end
    local dy, dx = now.posY - first.posY, now.posX - first.posX
    return dy * dy + dx * dx <= S.STILL_YARDS * S.STILL_YARDS
end

-- A window's close: each observation held for it is written where the character still stands
-- where it was read, and dropped where it does not; a vendor's stock follows its window.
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

-- One item a vendor offers: its units, whether its supply is limited and whether it costs
-- something other than money. Never its price, never a count of a limited supply.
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

-- Whether the merchant list shows everything: a client with no class filter, or one whose
-- filter is set to all. Under a filter the list is the opener's class's share of the stock.
function S.listShowsAll()
    if S.fn("GetMerchantFilter") == nil then return true end
    local all = S.int(S.value("LE_LOOT_FILTER_ALL"), 0, S.I32_MAX)
    return all ~= nil and S.int(S.first("GetMerchantFilter"), 0, S.I32_MAX) == all
end

-- The items the list shows, or nil, counted, where it may not show them all.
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

-- MERCHANT_SHOW: the vendor's place now, and its stock read now and at each update (the fuller
-- read wins), both written when the window closes.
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

-- The stock is written on the day it is written, so a window open across midnight never
-- writes a day older than the store's newest, and only where `here`, read at the close, still
-- stands where the stock was read.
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

-- Ledger.lua mintStoreRef's recipe: the clock and two random draws, `%04x` per 16 bits.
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

-- A field read back as the whole number it holds, or 0: a numeric string left in it would
-- raise at the first comparison.
function S.heal(store, field)
    local n = tonumber(store[field])
    if not n or n ~= n or n < 0 or n >= 2 ^ 53 or n ~= math.floor(n) then n = 0 end
    store[field] = n
end

function S.bump(store, field)
    S.heal(store, field)
    store[field] = store[field] + 1
end

-- The current generation's store, made on first use. A generation change drops the rows
-- and the day's memory; `nextOrdinal` and `rows` corrupt fail closed, the rest heals.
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

-- The store as it is, for a read: nil where there is none.
function S.peek()
    if not S.callable(BBB.CharacterDb) then return nil end
    local db = BBB.CharacterDb()
    local store = type(db) == "table" and db[S.KEY] or nil
    if type(store) ~= "table" or type(store.rows) ~= "table" then return nil end
    return store
end

-- The helper's acknowledgement, Ledger.lua applyStamp's rule: only this store's own,
-- monotonic, and a stamp at or past the next ordinal gives the store a new identity instead.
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

-- The lane's capture floor as a UTC day: a row on or before it never uploads. -1 for none.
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

-- Identity, the acknowledgement and the prune, on every touch. Every row is looked at: a
-- store an older build wrote may hold its days out of order.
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

-- Admit one row, evicting the oldest past the cap and counting each loss; refused and
-- counted past the per-admission budget.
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

-- The day's memory: the keys written on `day`, held in the store so a reload forgets none.
-- A new day starts empty.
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

-- A record's key for the day: a place by its id, services and ten-yard cell of the world;
-- a vendor's stock by its id.
function S.dayKey(d)
    if d.kind == "stock" then return ("s%d"):format(d.id) end
    local p = d.place
    return ("p%d.%d.%d.%d.%d"):format(d.id, d.servicesMask, p.continent,
        math.floor(p.posX / S.CELL_YARDS), math.floor(p.posY / S.CELL_YARDS))
end

-- ── The row ─────────────────────────────────────────────────────────────────

-- A cell: `%d` inside 32 bits, `%.0f` past them (PUC 5.1's `%d` casts through a long,
-- 32 bits on Windows), zero by hand (`%.0f` can write "-0").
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

-- The version this build carries, packed `major*1000000 + minor*1000 + patch`, or 0.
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

-- A services set's bitmask, or nil for a set the wire refuses: empty, an unknown word, or a
-- mailbox beside anything.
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

-- The place cells (flags, map, map x, map y, continent, y, x, height), or nil out of contract.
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

-- The 20 head cells and the item triples, or nil where any detail is out of contract: the
-- rules the wire's WorldFact holds, so nothing is written another side refuses.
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

-- A packed string's cells as numbers, or nil for any width or cell no reader parses: cells
-- 17 to 19 signed, every other unsigned.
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

-- One stored row decoded into the wire's fields, or nil where any cell is out of contract:
-- dropped, never repaired, as the helper's reader does.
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

-- The rows this Lua session wrote, so a positive Hardcore reading can take them back.
function S.noteWritten(store, ordinal)
    if S.written == nil or S.written.generation ~= store.generation then
        S.written = { generation = store.generation, from = ordinal }
    end
end

--- The world-facts chokepoint. `details`: kind ("place" or "stock"), day, id, place
--- (flags, map, mapX, mapY, continent, posY, posX, posZ); a place adds objectKind, services
--- (a set of words), repairs, faction, trainerType with classId or skillLine; a stock adds
--- items ({ itemId, units, flags } each). Answers true, or false and one of `not_armed`,
--- `invalid_details`, `no_market`, `future_day`, `before_floor`, `store_unreadable`,
--- `duplicate`, `day_full`, `overflow`, `stale_day`.
function BBB:RecordWorldFact(details) return S.write(self, details) end

-- The chokepoint's body.
function S.write(self, details)
    if not self:WorldFactsArmed() then return S.refuse("not_armed") end
    if type(details) ~= "table" then return S.refuse("invalid_details") end
    if not S.marketOk(self) then return S.refuse("no_market") end
    local ok, cells = pcall(S.cells, details)
    if not ok or not cells then return S.refuse("invalid_details") end
    -- A day past tomorrow would hold every later day behind stale_day until it came; a clock
    -- that answers no day cannot say which a day is.
    local today = S.today()
    if today == nil or details.day > today + 1 then return S.refuse("future_day") end
    if details.day <= S.floorDay(self) then return S.refuse("before_floor") end
    local store = S.store(self)
    if not store then return S.refuse("store_unreadable") end
    S.maintain(self, store)
    -- An older day would reset the day's memory and cap that the newest day holds.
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
    -- The binder's question has no close of its own: the talk window it is asked from has.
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

-- The events are registered only while the lane is armed; a disarm forgets a vendor's
-- stock in flight.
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

-- The events that open a window; the binder's question is asked inside one.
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

--- An accepted APP_INFO (Bridge.lua appInfoAccepted): re-ask the listening predicate, and
--- apply a new generation, acknowledgement or floor to the store at once.
function BBB:WorldFactsPolicyChanged()
    S.sync()
    local held = S.peek()
    if held == nil or S.guarded(self, "CollectionGeneration") == nil then return end
    local store = S.store(self)
    if store then S.maintain(self, store) end
end

--- Core.lua ResetRulesetIdentity: once the client positively reports Hardcore, the rows this
--- session wrote under the normal market and a vendor's stock in flight are taken back.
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

-- The current generation's rows, decoded, oldest first (BBB._introspect.WorldFactRows).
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

-- The capture's and the store's state, and the client reads it may make
-- (BBB._introspect.WorldFactState).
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
