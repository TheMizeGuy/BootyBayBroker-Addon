-- WoW Forever only: what each of the player's characters wore and could use when last played, so
-- that `Upgrades.lua`'s rule can judge a piece for one that is not playing. Nothing uploads,
-- exports or shares it.

local _, BBB = ...

local GEAR_RECORDS_MAX = 50
local GEAR_LINK_BYTES = 160
local GEAR_NAME_BYTES = 64
local GEAR_SHEET_BYTES = 240
local GEAR_RANK_MAX = 999
-- The client fills some answers in late (a piece still loading, the spellbook, the sheet's
-- figures), so they are looked at again after this long, at most this many times.
local SETTLE_SECONDS, LOOKS = 3, 3
local VERSION = 1

-- Inventory slots without the shirt and the tabard.
local SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }

-- Each item type ("a" armor or "w" weapon, then the subclass) and the skill line a character has
-- when it can use one. "s" lines have no item type: Unarmed, which fist weapons use, and Feral
-- Combat.
local CLASS = { a = 4, w = 2 }
local CLOTH = "a1"
local TYPES = { { "a1", 415 }, { "a2", 414 }, { "a3", 413 }, { "a4", 293 }, { "a6", 433 },
    { "w0", 44 }, { "w1", 172 }, { "w2", 45 }, { "w3", 46 }, { "w4", 54 }, { "w5", 160 }, { "w6", 229 },
    { "w7", 43 }, { "w8", 55 }, { "w10", 136 }, { "w13", 473 }, { "w15", 173 }, { "w16", 176 },
    { "w18", 226 }, { "w19", 228 }, { "s162", 162 }, { "s3014", 3014 } }

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

local function client(space, member, ...)
    local fn = rawget(_G, space or member)
    if space then fn = type(fn) == "table" and rawget(fn, member) or nil end
    return BBB.ClientCallAll(fn, ...)
end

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

-- Not for booleans: a false answer reads as nil.
local function get(kind, space, member, ...)
    local ok, value = client(space, member, ...)
    return ok and plain(value, kind) or nil
end

-- By `GetTime`: when the last loading screen ended, and when the sheet's figures last moved.
local entered, stirred

local function lately(at)
    local now = get("number", nil, "GetTime")
    return now ~= nil and at ~= nil and now - at < SETTLE_SECONDS
end

local function settling() return lately(entered) end

-- ── The parts ───────────────────────────────────────────────────────────────
-- Each reads its whole part and answers true, or leaves the record as it was; a second true says to
-- look again shortly. `said`: the client told of a change.

local READ = {}

-- Digits and colons alone: a field with a letter in it, such as the crafter's id, is emptied in
-- place.
local function itemString(link)
    local body = link and link:match("item:(%d[^|%[%]]*)")
    if body == nil then return nil end
    body = body:gsub("[^:]*[^%d:%-][^:]*", "")
    if #body <= GEAR_LINK_BYTES then return body end
    return body:sub(1, GEAR_LINK_BYTES):match("^(.*):")
end

-- Empty slots that no event told of may be ones the client has not filled yet: they never clear
-- gear on record, and with none on record they count only once the login has settled.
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

-- Each type with + or -, a weapon's rank behind its +, and "o" for the off hand. Every character
-- wears cloth, so a list without it is one the client has not filled yet.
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

-- False where no point is spent, nil where the client does not say.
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

-- `UpgradeProfile`'s reasons for having no row for these talents. Any other reason is no answer.
local NO_ROW = { role = true, level = true, form = true }

-- The upgrade rule keeps what it finds until the character changes, so it is not asked over a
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

-- The figures belong to the gear, level and talents they were read with, so wait until those have
-- stood a few seconds. A fight hides them. They are the same for every role, so another role of the
-- class can answer where the talents' own has no row.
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
-- `global.gearRecords`, by character key; each part has its own time (`wornAt`). A part the client
-- leaves out or hides as a secret keeps its last reading and that reading's time.

local function records()
    local ok, map = pcall(function() return BBB.db.global.gearRecords end)
    return ok and type(map) == "table" and map or nil
end

-- Parts still to read: "said" where the client told of a change, else "asked".
local owed, level, last = {}, nil, nil
-- `arriving`: the world was entered just now, which `Gold.lua` may hear of after this file.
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

-- A part that does not read stays owed and is tried again at the next event.
local function keep()
    -- With no EvictOldest (Collectors.lua) to bound the store, nothing is kept.
    if entered == nil or next(owed) == nil or not callable(BBB.EvictOldest) then return end
    local key, now = ask("KnownCharacterKey"), serverNow()
    if type(key) ~= "string" or now == nil or ask("ConfirmRulesetKey", key) == false then return end
    local map, class, reached = records(), classNow(), levelNow()
    local record = map and map[key]
    -- A new character under a deleted one's name inherits nothing.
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
    -- `Gold.lua`'s capture is due after every loading screen and looks again for this file too, so
    -- a login needs no timer here.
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

--- Called as `Gold.lua`'s capture fires.
function BBB:GearRecordLook()
    arriving = false
    keep()
end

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

--- What character `key` last wore and could use, or nil where its gear was never read; a copy.
--- - `worn` is by slot, `can` by item class and subclass, `skills` by skill line.
--- - `build` is `UpgradeProfile`'s key; where that rule has none, `tree` is the talent tree with
---   the most points.
--- - `ages`: seconds since each part was last known to be true; `age` is the oldest.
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
-- `PLAYER_LEVEL_UP` comes before the client answers the new level, which the upgrade rule would
-- then miss, so the build is asked at `PLAYER_LEVEL_CHANGED`, which comes after.
local MOVED = { PLAYER_EQUIPMENT_CHANGED = GEAR, SKILL_LINES_CHANGED = SKILLS, PLAYER_LEVEL_UP = SKILLS,
    PLAYER_LEVEL_CHANGED = TALENTS, TRAIT_CONFIG_UPDATED = TALENTS, TRAIT_CONFIG_LIST_UPDATED = TALENTS,
    ACTIVE_COMBAT_CONFIG_CHANGED = TALENTS, ACTIVE_TALENT_GROUP_CHANGED = TALENTS,
    PLAYER_TALENT_UPDATE = TALENTS, LEARNED_SPELL_IN_SKILL_LINE = TALENTS }

local told, pending = {}, false

-- A frame after the event: once for a whole gear set, and after every other listener, the upgrade
-- rule among them, has let go of what it held.
local function moved(parts)
    for _, part in ipairs(parts) do told[part] = true end
    if parts ~= SKILLS then stirred = get("number", nil, "GetTime") end
    if pending then return end
    local function run()
        pending = false
        -- What events tell during a login is the client filling the character in, not a change.
        local how = entered ~= nil and not settling() and "said"
        for part in pairs(told) do owed[part], told[part] = how or owed[part] or "asked", nil end
        keep()
    end
    pending = BBB.ClientAfter(0, run)
    if not pending then run() end
end

-- The client tells of every change, so a part with nothing owed was still true until now. Ask
-- nothing of the character here: the client may already be taking it down.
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
    -- The client may name the realm late, and the record needs it for its key.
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
            -- A login reads everything; the end of a fight reads what the fight hid.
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
