-- Records where WoW Forever's service NPCs and mailboxes stand, what vendors offer and what
-- profession trainers teach, from the windows the player opens: ids, places and days, never a name,
-- a price or another player.

local _, BBB = ...

if BBB.WORLD_FACTS_ENABLED == nil then BBB.WORLD_FACTS_ENABLED = true end

BBB.WORLD_FACTS_QUEUE_MAX = BBB.WORLD_FACTS_QUEUE_MAX or 600

local MAX_WORLD_FACT_ROWS = 800
-- Characters all rows may hold together: one trainer's lessons can fill 4,500, and the saved file has
-- no room for 800 such rows.
local MAX_WORLD_FACT_TEXT = 1020000

local S = {
    KEY = "worldFacts",
    -- A store with a newer shape is refused, never overwritten.
    SHAPE = 1,
    -- The capture rules' revision, cell 2 of every row.
    REV = 1,
    HEAD_CELLS = 20,
    MAX_ITEMS = 64,
    -- Rows of a merchant's list that are read: gear and class goods are judged out before the cut to
    -- `MAX_ITEMS`, so how many of them this character is shown decides nothing.
    MAX_ROWS = 512,
    MAX_UNITS = 1000,
    MAX_LESSONS = 400,
    -- Readings of a merchant's list that brought nothing new; then his updates are ignored.
    MAX_IDLE_READS = 3,
    -- Rows one character writes on one UTC day.
    MAX_DAY_ROWS = 300,
    MAX_EVICTIONS = 32,
    MAX_TRAINER_SERVICES = 400,
    MAX_GOSSIP_OPTIONS = 32,
    -- Items whose verdict is kept; past it all are judged anew.
    MAX_JUDGED = 4096,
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

    -- Saved codes. The desktop app's reader holds the same ones, so never renumber them. `stable` and
    -- `class` are never recorded: either would tell the class of whoever opened the window.
    KIND = { place = 1, stock = 2, lessons = 3 },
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
    -- Skill line ids. 0 stands for a profession not read, and such a trainer is not recorded.
    PROFESSION_LINES = { 129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393, 755, 773 },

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
    },
    EVENTS = {
        "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "TRAINER_SHOW", "TRAINER_UPDATE", "MERCHANT_SHOW",
        "MERCHANT_UPDATE", "MERCHANT_CLOSED", "MAIL_SHOW", "CONFIRM_BINDER", "GOSSIP_SHOW",
        "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", "TRAINER_CLOSED", "MAIL_CLOSED", "GOSSIP_CLOSED",
    },
    -- `Enum.ItemClass`: weapons, armour, ammunition and quivers, each with the subclasses that are tools
    -- for anyone (a mining pick or a hammer, and a fishing pole).
    GEAR = { [2] = { [14] = true, [20] = true }, [4] = {}, [6] = {}, [11] = {} },
    -- Everything this file may read from the client; a test holds it to the list.
    READS = {
        "CreateFrame", "GetBuildInfo", "UnitGUID", "UnitPlayerControlled", "UnitFactionGroup",
        "UnitPosition", "UnitOnTaxi", "UnitInVehicle", "IsInInstance",
        "IsTradeskillTrainer", "GetNumTrainerServices", "GetTrainerServiceSkillLine",
        "CanMerchantRepair", "GetMerchantNumItems", "GetMerchantItemID",
        "C_Map.GetBestMapForUnit", "C_Map.GetPlayerMapPosition", "C_Trainer.GetTrainerType",
        "C_TradeSkillUI.GetTradeSkillDisplayName", "C_MerchantFrame.GetItemInfo",
        "C_GossipInfo.GetOptions", "Enum.PlayerInteractionType", "Enum.TrainerType",
        "C_Item.GetItemInfo", "C_TooltipInfo.GetItemByID", "ITEM_CLASSES_ALLOWED",
        "ITEM_RACES_ALLOWED", "RETRIEVING_ITEM_INFO", "Enum.TooltipDataLineType",
        "Enum.TooltipDataUsageRequirementType",
    },

    -- Session state: never saved.
    -- A trainer's lessons read before his record is held.
    early = nil,
    -- The open trainer, while the client does not call him one of a profession.
    untyped = nil,
    held = {},
    judged = {},
    judgedCount = 0,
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
S.MAX_CELLS = S.HEAD_CELLS + math.max(3 * S.MAX_ITEMS, S.MAX_LESSONS)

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

-- WoW Forever where something may be shared, asked again at every write, so that a Hardcore realm
-- never writes into the normal market.
function S.marketOk(self)
    local resolve = self.UploadFlavorAndRegion
    if not S.callable(resolve) then return false end
    local ok, flavor, region, key = pcall(resolve, self)
    if not ok or flavor ~= "forever" or type(region) ~= "string" then return false end
    local confirm = self.ConfirmRulesetKey
    if not S.callable(confirm) then return true end
    local okConfirm, confirmed = pcall(confirm, self, key or region)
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

-- Whether the open trainer teaches a profession. Where the client says what he is, that alone counts.
function S.teachesProfession()
    local answer = S.call("C_Trainer.GetTrainerType")
    -- `type` sees a secret's real type, and a secret is an answer.
    if answer == nil or type(answer[1]) == "nil" then return S.first("IsTradeskillTrainer") == true end
    local kind = S.int(answer[1], 0, S.I32_MAX)
    return kind ~= nil and kind == S.field(S.value("Enum.TrainerType"), "Tradeskills")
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
        if not S.teachesProfession() then return S.refuse("no_profession") end
        details.trainerType, details.skillLine = "profession", S.skillLine()
    end
    local npc, early = S.npcOf(who), S.early
    S.hold({ close = close, kind = kind, npc = npc,
        key = ("%s|%s|%s|%s"):format(close, tostring(kind), tostring(S.servicesMask(services)), npc),
        details = details, taught = services.trainer and early and early.npc == npc and early or nil })
    return true
end

function S.one(service, close, kind) return S.observe({ [service] = true }, close, kind) end

-- The same window again replaces the earlier record, and another NPC's records are let go. A trainer's
-- lessons stay, because the same window without a closing event between is one visit.
function S.hold(item)
    local kept = {}
    for _, held in ipairs(S.held) do
        if held.npc == item.npc and held.key ~= item.key then
            kept[#kept + 1] = held
        elseif held.key == item.key then
            item.taught = item.taught or held.taught
        end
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
end

function S.still(first, now)
    if now == nil or first == nil or now.continent ~= first.continent then return false end
    local dy, dx = now.posY - first.posY, now.posX - first.posX
    return dy * dy + dx * dx <= S.STILL_YARDS * S.STILL_YARDS
end

function S.keep(details)
    local ok, stored = pcall(S.write, BBB, details)
    if ok and stored == true then S.recorded = S.recorded + 1 end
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
                for _, row in ipairs(S.rowsOf(item)) do S.keep(row) end
            else
                S.refuse("moved")
            end
        else
            kept[#kept + 1] = item
        end
    end
    for _, item in ipairs(kept) do S.held[#S.held + 1] = item end
end

-- The rows a window leaves: the place, and beside it what a merchant sells or a trainer teaches. None
-- for a merchant with no good that everyone is shown, nor for a trainer of no known profession.
function S.rowsOf(item)
    local d = item.details
    if item.goods == nil then
        local lessons = S.lessonsOf(item)
        if d.skillLine == 0 then
            S.refuse("no_profession")
            return {}
        end
        return { d, lessons }
    end
    local items = {}
    for _, good in ipairs(item.goods) do
        if #items < S.MAX_ITEMS and S.forEveryone(good[1]) then items[#items + 1] = good end
    end
    if #items == 0 then
        S.refuse("no_goods")
        return {}
    end
    return { d, { kind = "stock", day = d.day, id = d.id, place = d.place, items = items } }
end

-- ── A merchant's goods ──────────────────────────────────────────────────────

-- `{ id, units, flags }`: never a price, and never how many of a limited supply are left.
function S.stockItem(i)
    local id = S.int(S.first("GetMerchantItemID", i), 1, S.I32_MAX)
    if id == nil then return nil end
    local info = S.first("C_MerchantFrame.GetItemInfo", i)
    local units = S.int(S.field(info, "stackCount"), 1, S.MAX_UNITS)
    local available = S.int(S.field(info, "numAvailable"), -1, S.I32_MAX)
    local other = S.field(info, "hasExtendedCost")
    if units == nil or available == nil or type(other) ~= "boolean" then return nil end
    local flags = 0
    if available >= 0 then flags = flags + S.ITEM_FLAG.limited end
    if other then flags = flags + S.ITEM_FLAG.otherCost end
    return { id, units, flags }
end

-- How many rows of the merchant's list there are to read.
function S.stockCount()
    return math.min(S.int(S.first("GetMerchantNumItems"), 0, S.U32) or 0, S.MAX_ROWS)
end

-- The player's filter can hide goods, so a missing one is no proof that he does not sell it.
function S.readStock(count)
    local items = {}
    for i = 1, count do
        local item = S.stockItem(i)
        if item then
            items[#items + 1] = item
            -- Asking has the client load it before the window closes and it is judged.
            if S.judged[item[1]] == nil then S.itemClass(item[1]) end
        end
    end
    return items
end

-- The stock is read now and while an update shows a longer list. The fullest is judged and written
-- when the window closes, on the day of the writing: one open past midnight must not write an older
-- day than the store's newest.
function S.onMerchantShow()
    local item = S.one("vendor", "MERCHANT_CLOSED") and S.held[#S.held] or nil
    if item ~= nil and item.details.objectKind == "creature" then
        item.goods, item.idle = S.readStock(S.stockCount()), 0
    end
end

-- An update comes with every purchase, so a list already read whole is not read again. One with a row
-- the client never gives up would be, each time, but for `MAX_IDLE_READS`.
function S.onMerchantUpdate()
    for _, held in ipairs(S.held) do
        if held.goods ~= nil and held.idle < S.MAX_IDLE_READS then
            local count = S.stockCount()
            if count > #held.goods and held.npc == S.npcOf(S.who()) then
                local again = S.readStock(count)
                if #again > #held.goods then held.goods = again else held.idle = held.idle + 1 end
            end
        end
    end
end

-- ── Which goods everyone is shown ───────────────────────────────────────────
--
-- A merchant's window can hide goods by class and race, so one that it shows to some alone would tell
-- the character's. What is read here is the item's own and the same for every character.

-- The words of a client string, up to its first place; nil for none.
function S.opening(name)
    local format = S.plain(S.value(name))
    return type(format) == "string" and format:match("^[^%%]+") or nil
end

-- The left words of a tooltip line, "" where it has none; nil for a line that does not read.
function S.wordsOf(line)
    local ok, text = pcall(S.index, line, "leftText")
    if not ok then return nil end
    -- `type` sees a secret's real type, while `S.plain` makes it nil.
    if type(text) == "nil" then return "" end
    text = S.plain(text)
    return type(text) == "string" and text or nil
end

-- Whether the client marks the line as the races or the classes that may use the item.
function S.raceOrClass(line)
    local kind = S.field(S.value("Enum.TooltipDataLineType"), "UsageRequirement")
    local need = S.field(S.value("Enum.TooltipDataUsageRequirementType"), "RaceClass")
    return kind ~= nil and need ~= nil and S.field(line, "type") == kind
        and S.field(line, "requirementType") == need
end

-- Whether the item's tooltip names the classes or the races that may use it, told by the client's own
-- words or by its mark. nil while it does not read, or without those words. Only the first line says
-- that the item is loading; further down, what a recipe makes can be.
function S.namesClassesOrRaces(id)
    local classes, races = S.opening("ITEM_CLASSES_ALLOWED"), S.opening("ITEM_RACES_ALLOWED")
    local loading = S.opening("RETRIEVING_ITEM_INFO")
    if classes == nil or races == nil or loading == nil then return nil end
    local lines = S.field(S.first("C_TooltipInfo.GetItemByID", id), "lines")
    if type(lines) ~= "table" or #lines == 0 then return nil end
    for i = 1, #lines do
        local line = S.field(lines, i)
        local words = S.wordsOf(line)
        if words == nil or (i == 1 and (words == "" or words == loading)) then return nil end
        if words:sub(1, #classes) == classes or words:sub(1, #races) == races or S.raceOrClass(line) then
            return true
        end
    end
    return false
end

-- An item's class and subclass, nil until the client has loaded it; the name and the price before them
-- are never kept.
function S.itemClass(id)
    local facts = S.tail("C_Item.GetItemInfo", 12, id) or {}
    return S.int(facts[1], 0, S.I32_MAX), S.int(facts[2], 0, S.I32_MAX)
end

-- False for a good that only some classes or races may use, and for gear (`S.GEAR`), of which the
-- window may hide what a class cannot use. nil while the client has not loaded it: left out like
-- those, but asked again next time.
function S.forEveryone(id)
    if S.judged[id] ~= nil then return S.judged[id] end
    local class, sub = S.itemClass(id)
    if class == nil or sub == nil then return nil end
    local tools, verdict = S.GEAR[class], false
    if tools == nil or tools[sub] then
        local named = S.namesClassesOrRaces(id)
        if named == nil then return nil end
        verdict = not named
    end
    if S.judgedCount >= S.MAX_JUDGED then S.judged, S.judgedCount = {}, 0 end
    S.judged[id], S.judgedCount = verdict, S.judgedCount + 1
    return verdict
end

-- ── What a trainer teaches ──────────────────────────────────────────────────

-- The profession most of the open trainer's lessons belong to, and the spells of those lessons,
-- rising; nil for none. They come from the list LevelingObserve.lua holds, so the window is not read
-- twice. A service that is no recipe or rank of that profession is left out. Where the player's filter
-- hides some, only the profession is kept: the rest would tell the character's skill.
function S.lessonsListed()
    local rows = S.guarded(BBB, "LevelingTrainerServices")
    local line = S.int(S.guarded(BBB, "LevelingTrainerLine"), 1, S.I32_MAX)
    if type(rows) ~= "table" or not S.PROFESSION_LINE_SET[line] then return nil end
    local seen, lessons = {}, {}
    for _, row in ipairs(rows) do
        local spell = S.int(S.field(row, "spell") or S.field(row, "tip"), 1, S.I32_MAX)
        if spell ~= nil and not seen[spell] and S.field(row, "line") == line then
            seen[spell] = true
            lessons[#lessons + 1] = spell
        end
    end
    if #lessons == 0 then return nil end
    if S.guarded(BBB, "LevelingTrainerShowsAll") ~= true then return { line = line, lessons = {} } end
    table.sort(lessons)
    for i = #lessons, S.MAX_LESSONS + 1, -1 do lessons[i] = nil end
    return { line = line, lessons = lessons }
end

-- LevelingObserve.lua calls this each time it has read a trainer's window, and drops its list when
-- the window closes. So the fullest reading is kept with the record held for that trainer. The first
-- can come before that record does, since the client promises no order between two files' events; it
-- waits in `S.early` until this file has handled its own.
function S.onTrainerRead(reason) pcall(S.takeLessons, reason) end

function S.takeLessons(reason)
    if reason ~= "trainer" or not S.armed() then return end
    local taught = S.lessonsListed()
    if taught == nil then return end
    taught.npc = S.npcOf(S.who())
    for _, held in ipairs(S.held) do
        if held.npc == taught.npc and held.details.skillLine ~= nil then
            if held.taught == nil or #taught.lessons > #held.taught.lessons then held.taught = taught end
            return
        end
    end
    S.early = taught
end

function S.onTrainerShow()
    S.untyped = nil
    if S.one("trainer", "TRAINER_CLOSED") ~= true and not S.teachesProfession() then
        S.untyped = S.npcOf(S.who())
    end
end

-- A window can open before its services or the trainer's type are there, or with a filter that hides
-- them all.
function S.onTrainerUpdate()
    local npc = S.npcOf(S.who())
    for _, held in ipairs(S.held) do
        if held.details.skillLine == 0 and held.npc == npc then
            held.details.skillLine = S.skillLine()
        end
    end
    if S.untyped ~= nil and S.untyped == npc and S.teachesProfession() then S.onTrainerShow() end
end

-- The row of the lessons read at this trainer, or nil. It names the same profession as his place: the
-- lessons settle one the window's own words left at 0, and are let go where those say another.
function S.lessonsOf(item)
    local d, taught = item.details, item.taught
    if taught == nil or d.objectKind ~= "creature" then return nil end
    if d.skillLine == 0 then d.skillLine = taught.line end
    if d.skillLine ~= taught.line then
        S.refuse("two_professions")
        return nil
    end
    if #taught.lessons == 0 then
        S.refuse("filtered")
        return nil
    end
    return { kind = "lessons", day = d.day, id = d.id, place = d.place, skillLine = d.skillLine,
        lessons = taught.lessons }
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

function S.textOf(row)
    local packed = type(row) == "table" and row[3] or nil
    return type(packed) == "string" and #packed or 0
end

-- The oldest rows give way to a new one, by their number and by their text.
function S.admit(store, row)
    local cap, text = S.cap(), S.textOf(row)
    for i = 1, #store.rows do text = text + S.textOf(store.rows[i]) end
    local budget = S.MAX_EVICTIONS
    while (#store.rows >= cap or text > MAX_WORLD_FACT_TEXT) and budget > 0 do
        text = text - S.textOf(table.remove(store.rows, 1))
        S.bump(store, "overflowLost")
        budget = budget - 1
    end
    if #store.rows >= cap or text > MAX_WORLD_FACT_TEXT then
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

-- One row a day for an NPC with the same services in the same ten-yard cell, one for a vendor's stock
-- and one for a trainer's lessons.
function S.dayKey(d)
    if d.kind == "stock" then return ("s%d"):format(d.id) end
    if d.kind == "lessons" then return ("l%d"):format(d.id) end
    local p = d.place
    return ("p%d.%d.%d.%d.%d"):format(d.id, d.servicesMask, p.continent,
        math.floor(p.posX / S.CELL_YARDS), math.floor(p.posY / S.CELL_YARDS))
end

-- Whether a merchant's reading lists more goods than the day's row of him, which it then takes out: that
-- one came before his goods had loaded, or under a filter. Never a row the saved file holds, since the
-- desktop app may have sent it.
function S.outdone(store, d)
    local from = d.kind == "stock" and S.written and S.written.from or nil
    for i = #store.rows, 1, -1 do
        local row = store.rows[i]
        if from == nil or row[1] < from then return false end
        local c = S.split(row[3])
        if c ~= nil and c[1] == S.KIND.stock and c[6] == d.id and row[2] == d.day then
            if #d.items <= c[20] then return false end
            table.remove(store.rows, i)
            return true
        end
    end
    return false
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

-- Adds the number of lessons and each lesson, which must rise; nil for any other list.
function S.addLessons(cells, lessons)
    local last = 0
    cells[#cells + 1] = #lessons
    for i = 1, #lessons do
        if not S.whole(lessons[i], last + 1, S.I32_MAX) then return nil end
        last = lessons[i]
        cells[#cells + 1] = last
    end
    return cells
end

-- The 20 head cells, then three for each item of a stock and one for each lesson; or nil. The same
-- rules as the wire's `WorldFact`, so nothing is written that another side refuses.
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
    elseif d.kind == "lessons" then
        if type(d.lessons) ~= "table" or #d.lessons < 1 or #d.lessons > S.MAX_LESSONS
            or not S.PROFESSION_LINE_SET[d.skillLine] then
            return nil
        end
        head = { S.KIND.lessons, S.REV, addon, build, S.OBJECT.creature, d.id, 0, 0, 0, d.skillLine, 0 }
    else
        return nil
    end
    local cells = head
    for _, cell in ipairs(place) do cells[#cells + 1] = cell end
    if d.kind == "lessons" then return S.addLessons(cells, d.lessons) end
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
        if n > S.MAX_CELLS then return nil end
        local pattern = (n >= 17 and n <= 19) and "^%-?%d+$" or "^%d+$"
        if not raw:find(pattern) then return nil end
        cells[n] = tonumber(raw)
    end
    if n < S.HEAD_CELLS then return nil end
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
    if kind == "lessons" then
        if c[5] ~= S.OBJECT.creature or c[7] ~= 0 or c[8] ~= 0 or c[9] ~= 0 or c[11] ~= 0
            or not S.PROFESSION_LINE_SET[c[10]] or not W(c[20], 1, S.MAX_LESSONS)
            or n ~= S.HEAD_CELLS + c[20] then
            return nil
        end
        record.skillLine, record.lessons = c[10], {}
        local last = 0
        for i = 1, c[20] do
            local spell = c[S.HEAD_CELLS + i]
            if not W(spell, last + 1, S.I32_MAX) then return nil end
            record.lessons[i], last = spell, spell
        end
        return record
    end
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

-- Where this session's rows start, and whether on a Hardcore realm: a late Hardcore answer takes back
-- those of a normal one.
function S.noteWritten(store, ordinal)
    local hardcore, held = S.guarded(BBB, "ForeverRulesetHardcore") == true, S.written
    if held == nil or held.generation ~= store.generation or held.hardcore ~= hardcore then
        S.written = { generation = store.generation, from = ordinal, hardcore = hardcore }
    end
end

--- The only writer. Returns true, or false and the reason. `details` holds `kind` ("place", "stock" or
--- "lessons"), `day`, `id` and `place`. A place adds `objectKind`, `services` (a set of words),
--- `repairs`, `faction`, and `trainerType` with `classId` or `skillLine`; a stock adds `items`, each
--- `{ itemId, units, flags }`; lessons add `skillLine` and `lessons`, spell ids rising.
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
    local again = keys[key]
    if again and not S.outdone(store, details) then return S.refuse("duplicate") end
    if not again and store.seenRows >= S.MAX_DAY_ROWS then
        S.bump(store, "dayLost")
        return S.refuse("day_full")
    end
    local ordinal = store.nextOrdinal
    if not S.admit(store, { ordinal, details.day, S.join(cells) }) then
        return S.refuse("overflow")
    end
    store.nextOrdinal = ordinal + 1
    if not again then
        keys[key] = true
        store.seenRows = store.seenRows + 1
        store.seenKeys = store.seenKeys == "" and key or (store.seenKeys .. ";" .. key)
    end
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
    TRAINER_SHOW = function() S.onTrainerShow() end,
    TRAINER_UPDATE = function() S.onTrainerUpdate() end,
    MERCHANT_SHOW = function() S.onMerchantShow() end,
    MERCHANT_UPDATE = function() S.onMerchantUpdate() end,
    MAIL_SHOW = function() S.one("mailbox", "MAIL_CLOSED") end,
    -- The innkeeper's question has no closing event, but the talk window it comes from has.
    CONFIRM_BINDER = function() S.one("innkeeper", "GOSSIP_CLOSED") end,
    GOSSIP_SHOW = function()
        local services = S.gossipServices()
        if services then S.observe(services, "GOSSIP_CLOSED") end
    end,
}
for _, close in ipairs({ "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", "TRAINER_CLOSED", "MERCHANT_CLOSED",
    "MAIL_CLOSED", "GOSSIP_CLOSED" }) do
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
    if not armed then S.early, S.held = nil, {} end
end

-- `CONFIRM_BINDER` is missing because it is asked inside a talk window.
S.OPENS = { PLAYER_INTERACTION_MANAGER_FRAME_SHOW = true, TRAINER_SHOW = true, MERCHANT_SHOW = true,
    MAIL_SHOW = true, GOSSIP_SHOW = true }

function S.dispatch(_, event, ...)
    if not S.armed() then return end
    if S.OPENS[event] then pcall(S.opened) end
    local handler = S.HANDLERS[event]
    if handler then pcall(handler, ...) end
    S.early = nil
end

function S.start()
    if S.frame ~= nil then return end
    local create = S.fn("CreateFrame")
    if create == nil then return end
    local ok, made = pcall(create, "Frame")
    if not ok or type(made) ~= "table" then return end
    S.frame = made
    pcall(made.SetScript, made, "OnEvent", S.dispatch)
    S.guarded(BBB, "RegisterLevelingListener", S.onTrainerRead)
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

--- The client may report a Hardcore realm only later. The rows this session wrote as a normal
--- realm's are then taken back.
function BBB:RetractRulesetWorldFacts()
    if S.guarded(self, "ForeverRulesetHardcore") ~= true then return end
    S.early, S.held = nil, {}
    local written = S.written
    if written ~= nil and written.hardcore then return end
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
        rows = store and #store.rows or 0, capacity = S.cap(),
        nextOrdinal = store and store.nextOrdinal or nil,
        uploadedThru = store and tonumber(store.uploadedThru) or 0,
        overflowLost = store and tonumber(store.overflowLost) or 0,
        dayLost = store and tonumber(store.dayLost) or 0,
        seenDay = store and store.seenDay or nil, seenRows = store and store.seenRows or 0,
        storeRef = store and store.storeRef or nil,
        generation = store and store.generation or nil,
        refusals = refusals, recorded = S.recorded,
    }
end
