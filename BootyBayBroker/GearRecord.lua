-- GearRecord.lua — WoW Forever only: what the upgrade rule (Upgrades.lua) reads of the character playing, kept for
-- each of the player's characters, so that a later version can judge a piece for one that is not playing
-- (`BBB:GearRecordFor`): what it wore, its class, level and talent build, which armor and weapon types it could use
-- and how well, and the figures of its sheet. Only a login fills it, so all of that is kept from the first one on.
--
-- Four parts, each read at a login and when the client says it moved, each with its own time. A
-- part the client leaves out or hides as a secret keeps its last reading and that reading's time.
-- Kept on this computer: nothing uploads, exports or shares it.

local _, BBB = ...

local GEAR_RECORDS_MAX = 50
-- The bytes kept of one worn piece, of one name and of the sheet's figures, and the highest rank of a skill,
-- each past any this client makes.
local GEAR_LINK_BYTES = 160
local GEAR_NAME_BYTES = 64
local GEAR_SHEET_BYTES = 240
local GEAR_RANK_MAX = 999
-- What a login fills in late (a piece still loading, the spellbook) and what a change brings up late (the
-- sheet's figures) are looked at after this many seconds, this many times at most.
local SETTLE_SECONDS, LOOKS = 3, 3
local VERSION = 1

-- The doll's slots without the shirt and the tabard.
local SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }

-- Each armor and weapon type (a letter for the item class, the subclass) and the skill line a
-- character has where it can use one, and the two lines of no type ("s"): Unarmed, which a fist weapon lands by,
-- and Feral Combat, a druid's claws. Relics follow the class, and everything else fits anyone.
local CLASS = { a = 4, w = 2 }
local CLOTH = "a1"
local TYPES = { { "a1", 415 }, { "a2", 414 }, { "a3", 413 }, { "a4", 293 }, { "a6", 433 },
    { "w0", 44 }, { "w1", 172 }, { "w2", 45 }, { "w3", 46 }, { "w4", 54 }, { "w5", 160 }, { "w6", 229 },
    { "w7", 43 }, { "w8", 55 }, { "w10", 136 }, { "w13", 473 }, { "w15", 173 }, { "w16", 176 },
    { "w18", 226 }, { "w19", 228 }, { "s162", 162 }, { "s3014", 3014 } }

local function callable(value) return type(value) == "function" end

-- The addon's own answer to `name`, or nothing where it has none or it raised.
local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

-- Whether the client answered `member` of `space` (a global where nil), and what.
local function client(space, member, ...)
    local fn = rawget(_G, space or member)
    if space then fn = type(fn) == "table" and rawget(fn, member) or nil end
    return BBB.ClientCallAll(fn, ...)
end

-- `value` where it is of `kind` and no secret, else nil.
local function plain(value, kind)
    value = BBB.PlainValue(value)
    if type(value) == kind then return value end
    return nil
end

local function whole(value)
    value = plain(value, "number")
    if value == nil or value ~= value or value < 0 or value > 2 ^ 52 or value % 1 ~= 0 then return nil end
    return value
end

local function name(value)
    value = plain(value, "string")
    value = value and BBB.SafeEcho(value, GEAR_NAME_BYTES)
    if value ~= "" then return value end
    return nil
end

-- A call's first answer where it is of `kind`, for the kinds that are never false.
local function get(kind, space, member, ...)
    local ok, value = client(space, member, ...)
    return ok and plain(value, kind) or nil
end

-- When the last loading screen ended and when the figures of the sheet last moved, by the frame clock, nil
-- before the first; and whether the client may still be filling in what follows such a moment.
local entered, stirred

local function lately(at)
    local now = get("number", nil, "GetTime")
    return now ~= nil and at ~= nil and now - at < SETTLE_SECONDS
end

local function settling() return lately(entered) end

-- ── The parts ───────────────────────────────────────────────────────────────
-- Each reads its whole part into the record and answers true, or leaves the record as it was; a
-- second answer, true, says a look a little later may do. `said`: the client told of a change.

local READ = {}

-- A link's item string, its digits and colons alone: a field with a letter in it, such as who made
-- the piece, is emptied in its place.
local function itemString(link)
    local body = link and link:match("item:(%d[^|%[%]]*)")
    if body == nil then return nil end
    body = body:gsub("[^:]*[^%d:%-][^:]*", "")
    if #body <= GEAR_LINK_BYTES then return body end
    return body:sub(1, GEAR_LINK_BYTES):match("^(.*):")
end

-- The worn pieces, "slot=item string" joined by commas. A doll read empty that no change was told of may be
-- one the client has not filled: it never takes gear on record off, and where there is none it counts
-- once the login has settled.
function READ.worn(record, said)
    local out = {}
    for _, slot in ipairs(SLOTS) do
        local ok, link = client(nil, "GetInventoryItemLink", "player", slot)
        if not ok then return false end
        if type(link) == "nil" then
            local asked, id = client(nil, "GetInventoryItemID", "player", slot)
            if asked and type(id) ~= "nil" then return false, true end
        else
            local piece = itemString(plain(link, "string"))
            if piece == nil then return false end
            out[#out + 1] = slot .. "=" .. piece
        end
    end
    if #out == 0 and not said then
        if (record.worn or "") ~= "" then return false end
        if settling() then return false, true end
    end
    record.worn = table.concat(out, ",")
    return true
end

-- Each type with + or -, behind a weapon's + its rank with what its gear adds, and "o" for a weapon in the off
-- hand. Every character wears cloth, so a list without it is one the client has not filled yet.
function READ.can(record)
    local out = {}
    for i, kind in ipairs(TYPES) do
        local ok, line = client("C_SkillInfo", "GetSkillLineInfoByID", kind[2])
        if not ok then return false end
        local rank = 0
        if type(line) ~= "nil" then
            line = plain(line, "table")
            rank = line and whole(line.rank)
            if rank == nil then return false end
            if rank > 0 then rank = math.max(1, rank + (plain(line.modifier, "number") or 0)) end
        end
        if kind[1] == CLOTH and rank == 0 then return false end
        out[i] = kind[1] .. (rank == 0 and "-" or "+")
        if rank > 0 and kind[1]:sub(1, 1) ~= "a" then
            out[i] = out[i] .. math.floor(math.min(rank, GEAR_RANK_MAX))
        end
    end
    local _, dual = client(nil, "CanDualWield")
    dual = plain(dual, "boolean")
    if dual == nil then return false end
    record.can = table.concat(out) .. (dual and "o+" or "o-")
    return true
end

-- The points spent in each group of talents, or nil where one of them does not read.
local function pointsIn(rows)
    local points = {}
    for i = 1, rows and #rows or 0 do
        local row = plain(rows[i], "table")
        local id, counts = row and whole(row.traitNodeGroupID), row and plain(row.currencyInfos, "table")
        if id == nil or counts == nil then return nil end
        points[id] = 0
        if type(counts[1]) ~= "nil" then
            local first = plain(counts[1], "table")
            points[id] = first and whole(first.spent)
            if points[id] == nil then return nil end
        end
    end
    return rows and points
end

-- The talent tree with the most points by the client's own name, as its talent window reads them: false
-- where none is spent, nil where the client does not say.
local function leadingTree()
    local group = get("number", "C_SpecializationInfo", "GetActiveSpecGroup")
    local config = group and get("number", "C_SpecializationInfo", "GetCombatConfigIDForSpecGroup", group)
    local info = config and get("table", "C_Traits", "GetConfigInfo", config)
    local ids = info and plain(info.treeIDs, "table")
    local tree = ids and whole(ids[1])
    local shown = tree and get("table", "C_Traits", "GetGroupDisplayInfoByTreeID", tree)
    local groups, names = {}, {}
    for i = 1, shown and #shown or 0 do
        local row = plain(shown[i], "table")
        groups[i], names[i] = row and whole(row.groupID), row and name(row.displayName)
        if groups[i] == nil or names[i] == nil then return nil end
    end
    local points = #groups > 0 and pointsIn(get("table", "C_Traits", "GetGroupCurrencyInfo", config, groups))
    if not points then return nil end
    local best, most = false, 0
    for i, id in ipairs(groups) do
        if (points[id] or 0) > most then best, most = names[i], points[id] end
    end
    return best
end

-- The upgrade rule's words for talents it has no row for. Any other no, a raise too, is no answer.
local NO_ROW = { role = true, level = true, form = true }

-- The upgrade rule's own key and name for the build ("MAGE_FROST", "Frost"), and the leading tree's name
-- where it has no row. The rule holds what it finds until the character moves, so it is not asked over a
-- login's half-filled spellbook.
function READ.build(record)
    local key, called
    if callable(BBB.UpgradeProfile) then
        if settling() then return false, true end
        local profile, why = ask("UpgradeProfile")
        if type(profile) == "table" then key, called = name(profile.key), name(profile.name) end
        if key == nil and not NO_ROW[why or ""] then return false, why == "wait" end
    end
    if called == nil then
        called = leadingTree()
        if called == nil then return false end
    end
    record.build, record.tree = key, called or nil
    return true
end

-- The figures the upgrade rule read off the sheet, in its own text. They hold for the gear, the level and the
-- talents they were read with, so they are asked for once those have stood a few seconds, and in no fight, which
-- hides them. They are the same for every role: where the talents' own has no row, one of the class's others
-- answers them.
function READ.sheet(record)
    if not callable(BBB.UpgradeProfile) then return false end
    if settling() or lately(stirred) then return false, true end
    if BBB.ClientInCombat() then return false end
    local profile, why = ask("UpgradeProfile")
    if type(profile) ~= "table" and NO_ROW[why or ""] then
        local roles = ask("UpgradeRoles")
        local other = type(roles) == "table" and roles[1] or nil
        if other == nil then
            record.sheet = nil
            return true
        end
        profile = ask("UpgradeProfile", other.key)
    end
    local sheet = type(profile) == "table" and plain(profile.sheet, "string") or nil
    if sheet == nil or #sheet > GEAR_SHEET_BYTES or not sheet:find("^%a[%w%.%- ]*$") then return false, true end
    record.sheet = sheet
    return true
end

-- ── The record ──────────────────────────────────────────────────────────────
-- `global.gearRecords`, by the character's key (its region and realm, whose name declares the
-- ruleset): `v`, `at`, `faction`, `class`, `level`, and each part with its time (`wornAt`).

local function records()
    local ok, map = pcall(function() return BBB.db.global.gearRecords end)
    return ok and type(map) == "table" and map or nil
end

-- The parts to read, each "said" where the client told of a change; `level` the last one it named, and
-- `last` this character's record.
local owed, level, last = {}, nil, nil
-- `arriving`: the world was entered just now, which Gold.lua may hear of after this file.
local looks, waiting, arriving = 0, false, false

local function oweAll()
    for part in pairs(READ) do owed[part] = owed[part] or "asked" end
end

local function classNow()
    local ok, _, token = client(nil, "UnitClass", "player")
    token = ok and plain(token, "string") or nil
    return token and #token <= 20 and token:match("^%u+$") or nil
end

local function levelNow()
    local now = get("number", nil, "UnitLevel", "player")
    -- UnitLevel may still answer the level before the one just gained.
    if level ~= nil and level > (now or 0) then now = level end
    now = whole(now)
    return now and now > 0 and now < 1000 and now or nil
end

local function serverNow()
    local now = whole(math.floor(tonumber(ask("ServerNow")) or 0))
    return now and now > 0 and now or nil
end

local lookAgain

-- Read what is owed into this character's record. What does not read stays owed, and is tried again
-- at the next event.
local function keep()
    -- With no EvictOldest (Collectors.lua) to bound the store, nothing is kept.
    if entered == nil or next(owed) == nil or not callable(BBB.EvictOldest) then return end
    local key, now = ask("KnownCharacterKey"), serverNow()
    if type(key) ~= "string" or now == nil or ask("ConfirmRulesetKey", key) == false then return end
    local map, class, reached = records(), classNow(), levelNow()
    local record = map and map[key]
    -- A character remade under a dead one's name starts with nothing of its.
    if record ~= nil and (type(record) ~= "table" or record.v ~= VERSION
        or BBB.CharacterRecordRecreated(record, reached, class)) then
        map[key], record = nil, nil
    end
    local fresh = record == nil
    if fresh then
        record = { v = VERSION }
        oweAll()
    end
    local read, soon = false, false
    for part, how in pairs(owed) do
        local ok, done, later = pcall(READ[part], record, how == "said")
        if ok and done then
            record[part .. "At"], owed[part], read = now, nil, true
        elseif ok and later then
            soon = true
        end
    end
    -- Gold.lua's capture, due after every loading screen, looks again for this file too, so that a login arms no timer
    -- for it. Whatever the client tells after `arriving` finds one due or arms this file's own.
    if soon and not (waiting or arriving or ask("GoldCaptureDue") == true) and looks < LOOKS then
        looks = looks + 1
        waiting = BBB.ClientAfter(SETTLE_SECONDS, lookAgain)
    end
    if fresh and not read then return end
    record.at, record.class, record.level = now, class or record.class, reached or record.level
    record.faction = ask("GetUploadFaction") or record.faction
    map = map or ask("GlobalTable", "gearRecords")
    if type(map) ~= "table" then return end
    map[key], last = record, record
    BBB.EvictOldest(map, GEAR_RECORDS_MAX, "at", key)
end

function lookAgain()
    waiting = false
    keep()
end

--- What a login or a change brings up late, looked at as Gold.lua's capture fires.
function BBB:GearRecordLook()
    arriving = false
    keep()
end

--- Forget what the character stored under `key` wore (OwnCharacters.lua's `ForgetCharacter`).
function BBB:ForgetGearRecord(key)
    local map = records()
    if map ~= nil and key ~= nil then map[key] = nil end
end

-- ── The answer ──────────────────────────────────────────────────────────────

local function wornOf(text)
    if type(text) ~= "string" then return nil end
    local worn = {}
    for slot, piece in text:gmatch("(%d+)=(%d[%d:%-]*)") do worn[tonumber(slot)] = "item:" .. piece end
    if text ~= "" and next(worn) == nil then return nil end
    return worn
end

local LINE = {}
for _, kind in ipairs(TYPES) do LINE[kind[1]] = kind[2] end

-- What it can use by item class and subclass, and its rank with each weapon's skill line.
local function typesOf(text)
    if type(text) ~= "string" then return nil end
    local can, skills = { [CLASS.a] = {}, [CLASS.w] = {} }, {}
    for letter, number, answer, rank in text:gmatch("(%l)(%d*)([%+%-])(%d*)") do
        local class, subclass, line = CLASS[letter], tonumber(number), LINE[letter .. number]
        if letter == "o" then
            can.offHand = answer == "+"
        elseif class and subclass then
            can[class][subclass] = answer == "+"
        end
        if line and rank ~= "" then skills[line] = tonumber(rank) end
    end
    if next(can[CLASS.a]) == nil then return nil end
    return can, skills
end

--- What the character `key`, one of BBB:OwnCharacters', wore and could use when it was last played;
--- nil for one that is not on this side, and for one whose gear has not been read yet.
--- `{ key, name, faction, class, level, at, age, ages = { worn, can, build, sheet },
---   worn = { [slot] = "item:..." }, with no entry for an empty slot,
---   build = "MAGE_FROST", BBB:UpgradeProfile's key, nil where that rule has none,
---   tree = "Frost", that rule's name for it, and where it has none the talent tree with the most
---     points, nil where none is spent,
---   can = { [2] = { [weapon subclass] = true or false }, [4] = { [armor subclass] = ... },
---     offHand = true or false },
---   skills = { [skill line] = rank }, how well it used each weapon line it had, Unarmed and Feral Combat with them,
---   sheet = "health4423 mana3237 ...", BBB:UpgradeProfile's figures, nil where that rule has no row for its class }`
--- `at` is when it was last met, `ages` how many seconds ago each part was so for certain (as it left, for
--- one that nothing moved and that read), `age` the oldest of them. A part never read is nil and has no
--- age. The answer is a copy, the caller's own.
function BBB:GearRecordFor(key)
    local map = type(key) == "string" and records() or nil
    local record = map and map[key]
    if type(record) ~= "table" or record.v ~= VERSION then return nil end
    local who
    for _, character in ipairs(ask("OwnCharacters") or {}) do
        if character.key == key then who = character end
    end
    local worn = who and wornOf(record.worn)
    if worn == nil then return nil end
    local can, skills = typesOf(record.can)
    local answer = { key = key, name = who.name, faction = name(record.faction), class = name(record.class),
        level = whole(record.level), at = whole(record.at), ages = {}, worn = worn,
        build = name(record.build), tree = name(record.tree), can = can, skills = skills,
        sheet = plain(record.sheet, "string") }
    local now = tonumber(ask("ServerNow"))
    for _, part in ipairs({ "worn", "can", "build", "sheet" }) do
        local at = whole(record[part .. "At"])
        if at ~= nil and now ~= nil then
            answer.ages[part] = math.max(0, math.floor(now - at))
            answer.age = math.max(answer.age or 0, answer.ages[part])
        end
    end
    return answer
end

-- ── Events ──────────────────────────────────────────────────────────────────

local GEAR, SKILLS, TALENTS = { "worn", "sheet" }, { "can" }, { "build", "can", "sheet" }
-- What each event says has moved. PLAYER_LEVEL_UP comes before the client answers the new level, which the
-- upgrade rule would then hold the character without: it is asked at PLAYER_LEVEL_CHANGED, which comes after.
local MOVED = { PLAYER_EQUIPMENT_CHANGED = GEAR, SKILL_LINES_CHANGED = SKILLS, PLAYER_LEVEL_UP = SKILLS,
    PLAYER_LEVEL_CHANGED = TALENTS, TRAIT_CONFIG_UPDATED = TALENTS, TRAIT_CONFIG_LIST_UPDATED = TALENTS,
    ACTIVE_COMBAT_CONFIG_CHANGED = TALENTS, ACTIVE_TALENT_GROUP_CHANGED = TALENTS,
    PLAYER_TALENT_UPDATE = TALENTS, LEARNED_SPELL_IN_SKILL_LINE = TALENTS }

local told, pending = {}, false

-- Read a frame after the event: once for a whole set of gear put on, and once every other listener
-- has heard it too, the upgrade rule among them, which till then speaks for the character it held.
local function moved(parts)
    for _, part in ipairs(parts) do told[part] = true end
    if parts ~= SKILLS then stirred = get("number", nil, "GetTime") end
    if pending then return end
    local function run()
        pending = false
        -- What a login tells of while it fills the character in is no change of it.
        local how = entered ~= nil and not settling() and "said"
        for part in pairs(told) do owed[part], told[part] = how or owed[part] or "asked", nil end
        keep()
    end
    pending = BBB.ClientAfter(0, run)
    if not pending then run() end
end

-- The world is left. The client tells of every change, so each part that is neither to be read nor told of was
-- so until now. Nothing is asked of the character until the next is entered: the client may be taking it down.
local function leave()
    entered = nil
    local now = serverNow()
    if last == nil or now == nil then return end
    for part in pairs(READ) do
        if last[part .. "At"] ~= nil and owed[part] == nil and told[part] == nil then last[part .. "At"] = now end
    end
    last.at = now
end

do
    -- A login whose realm the client names late: its record is written then, under its own key.
    local previous = BBB.OnRealmSettled
    BBB.OnRealmSettled = function(addon)
        if callable(previous) then pcall(previous, addon) end
        oweAll()
        pcall(keep)
    end
    local ok, frame = client(nil, "CreateFrame", "Frame")
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event, gained)
            looks, arriving = 0, event == "PLAYER_ENTERING_WORLD" and callable(BBB.GoldCaptureDue)
            if event == "PLAYER_LEVEL_UP" then level = whole(gained) or level end
            if MOVED[event] then return moved(MOVED[event]) end
            if event == "PLAYER_LEAVING_WORLD" then return leave() end
            -- A login reads everything, and the end of a fight what the fight hid. The end of the loading screen sees to
            -- a later look where no capture of Gold.lua's is due.
            if event == "PLAYER_ENTERING_WORLD" then
                entered = get("number", nil, "GetTime") or 0
                oweAll()
            end
            pcall(keep)
        end)
        for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "LOADING_SCREEN_DISABLED", "PLAYER_LEAVING_WORLD",
            "PLAYER_REGEN_ENABLED" }) do
            pcall(frame.RegisterEvent, frame, event)
        end
        for event in pairs(MOVED) do pcall(frame.RegisterEvent, frame, event) end
    end
end
