-- LevelingObserve.lua — what the game's own windows have shown this character about its
-- professions, for the leveling route (WoW Forever only): its skill in each profession the
-- book carries, what a trainer asks and charges for each recipe it lists (a class trainer
-- for Poisons alone), where each trainer stands and which recipes and ranks it lists (WhoSells.lua
-- keeps them for the player's other characters too), a tally of crafts
-- against the skill-up law the route assumes, and a check of the book's colours against
-- the open profession window.
-- It only reads, save what follows the Leveling page's Craft press: the batch it started is
-- stopped at its step's end, and the crafts it put on the craft queue for a step go off it
-- once that step is done. It never selects, filters or buys at a trainer and never
-- crafts; a trainer is read as the player's own filter shows it. No timer: every read
-- happens inside an event on one private frame. Its two chat lines say that the step a craft
-- was for ran out (`RUN`) and that the skill stands at the rank's ceiling.
-- `BootyBayBrokerCharDB.leveling` is a per-character cache nothing uploads, exports or hands to
-- the desktop app.

local _, BBB = ...

local SV_GLOBAL = "BootyBayBrokerCharDB"
local STORE_VERSION = 1

-- File locals: `AppData.lua` can lower a published cap but never pass these, which the
-- SavedVariables budget counts on.
local LINES_CEILING = 16
local TRAINER_CEILING = 400
local HELD_CEILING = 900
-- How many items the player may price by the other figure.
local LEVELING_BASIS_MAX_ITEMS = 60
-- How many recipe items' Merchant's Favor cost is kept.
local LEVELING_FAVOR_MAX = 400
-- Enough for every profession's current step with the 17 side crafts a step can carry at most.
local LEVELING_QUEUED_MAX = 288
local LEVELING_BUILD_MAX = 999999999

-- The widest value each stored field may hold; the SavedVariables budget counts on these.
local LINE_MAX = 99999
local SPELL_MAX = 9999999
local ITEM_MAX = 9999999
local SKILL_MAX = 999
local FEE_MAX = 999999999
local EPOCH_MAX = 2 ^ 40
local CRAFTS_MAX = 999999

-- The Legacy Professions trait tree and its Working Overtime node.
local BOOST_TREE, BOOST_NODE, BOOST_MAX = 1187, 110290, 5

local MAX_SERVICES = 1000
local MAX_SLOTS = 12
local MAX_RECIPE_IDS = 5000
local NOT_BOOK_MAX = 512

-- `Enum.TradeskillRelativeDifficulty`, and the General and Tradeskills members of
-- `Enum.TrainerType`.
local ORANGE, YELLOW, GREEN, GREY = 0, 1, 2, 3
local GENERAL_TRAINER, TRADESKILLS_TRAINER = 0, 2

-- Poisons, the only profession here that a class trainer teaches.
local POISONS_LINE = 40

-- Characters in the widest trainer entry: a seven-digit spell, a three-digit skill and a nine-digit
-- fee.
local ENTRY_WIDEST = 21

local SUBTABLES = { "trainer", "visit", "tally", "held", "target", "places" }

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

-- Nil where the client marks the value secret, because even comparing a secret raises an error.
local function readable(value)
    local isSecret = rawget(_G, "issecretvalue")
    if callable(isSecret) then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    return value
end

local function finite(value)
    value = readable(value)
    if type(value) ~= "number" or value ~= value or value == math.huge
        or value == -math.huge then
        return nil
    end
    return value
end

local function whole(value, low, high)
    local n = finite(value)
    if n == nil or n ~= math.floor(n) or n < low or n > high then return nil end
    return n
end

local function text(value)
    value = readable(value)
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

local function api(space, name)
    local ns = rawget(_G, space)
    if type(ns) ~= "table" then return nil end
    local fn = rawget(ns, name)
    if callable(fn) then return fn end
    return nil
end

local function global(name)
    local fn = rawget(_G, name)
    if callable(fn) then return fn end
    return nil
end

-- `GetProfessions` returns nil for an empty slot, where `#` and `ipairs` would stop.
local function pack(...) return { n = select("#", ...), ... } end

-- Never `%d`, which wraps past 2^31 on Windows clients.
local function cell(value)
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

local function cap(value, ceiling)
    local bound = BBB.StoredBound
    local n = callable(bound) and tonumber(bound(value, ceiling)) or ceiling
    if n == nil or n ~= n then n = ceiling end
    return math.max(1, math.min(math.floor(n), ceiling))
end

local function maxLines() return cap(BBB.LEVELING_MAX_LINES, LINES_CEILING) end
local function maxTrainer() return cap(BBB.LEVELING_TRAINER_MAX, TRAINER_CEILING) end
local function maxHeldBytes() return cap(BBB.LEVELING_HELD_MAX_BYTES, HELD_CEILING) end

-- The call's first result, or nil where it is missing or fails.
local function ask(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return value
end

local function serverNow()
    return whole(ask(BBB.ServerNow, BBB), 1, EPOCH_MAX)
end

-- ── The recipe table (LevelingBook.lua) ─────────────────────────────────────

local function bookLine(lineId)
    local read = BBB.LevelingBookLine
    if not callable(read) or lineId == nil then return nil end
    local ok, line = pcall(read, BBB, lineId)
    if ok and type(line) == "table" then return line end
    return nil
end

local function bookLines()
    local read = BBB.LevelingBookLines
    if not callable(read) then return {} end
    local ok, list = pcall(read, BBB)
    if not ok or type(list) ~= "table" then return {} end
    local out = {}
    for i = 1, #list do
        local id = whole(list[i], 1, LINE_MAX)
        if id ~= nil then out[#out + 1] = id end
    end
    return out
end

-- Spells known not to be recipes, because the cast events bring every spell the player casts.
local notBook, notBookCount = {}, 0

local function bookRecipe(spellId)
    local read = BBB.LevelingBookLineOfSpell
    if spellId == nil or not callable(read) then return nil end
    if notBook[spellId] then return nil end
    local ok, lineId = pcall(read, BBB, spellId)
    lineId = ok and whole(lineId, 1, LINE_MAX) or nil
    local line = lineId and bookLine(lineId) or nil
    local recipe = line and type(line.bySpell) == "table" and line.bySpell[spellId] or nil
    if type(recipe) ~= "table" then
        if notBookCount >= NOT_BOOK_MAX then notBook, notBookCount = {}, 0 end
        notBook[spellId] = true
        notBookCount = notBookCount + 1
        return nil
    end
    return recipe, lineId, line
end

local function spellName(spellId)
    local modern = api("C_Spell", "GetSpellName")
    if modern then
        local ok, name = pcall(modern, spellId)
        name = ok and text(name) or nil
        if name ~= nil then return name end
    end
    local legacy = global("GetSpellInfo")
    if legacy then
        local ok, name = pcall(legacy, spellId)
        name = ok and text(name) or nil
        if name ~= nil then return name end
    end
    return nil
end

local function lineName(lineId)
    local line = bookLine(lineId)
    local spell = line and whole(line.nameSpell, 1, SPELL_MAX) or nil
    if spell == nil then return nil end
    return spellName(spell)
end

local function lineByName(name)
    if name == nil then return nil end
    for _, id in ipairs(bookLines()) do
        if lineName(id) == name then return id end
    end
    return nil
end

-- ── The store ───────────────────────────────────────────────────────────────

local function charDb(create)
    local accessor = BBB.CharacterDb
    if callable(accessor) then
        local ok, db = pcall(accessor, create)
        if ok then
            if type(db) == "table" then return db end
            return nil
        end
    end
    local db = rawget(_G, SV_GLOBAL)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[SV_GLOBAL] = db
    end
    return db
end

--- Nil for a shape this file did not write, which is never replaced. `create` also makes the
--- missing sub-tables.
function BBB.LevelingStore(create)
    create = create == true
    local db = charDb(create)
    if db == nil then return nil end
    local store = db.leveling
    if store == nil then
        if not create then return nil end
        store = { v = STORE_VERSION }
        db.leveling = store
    end
    if type(store) ~= "table" or store.v ~= STORE_VERSION then return nil end
    if create then
        for _, name in ipairs(SUBTABLES) do
            if store[name] == nil then store[name] = {} end
        end
    end
    return store
end

local function part(store, name)
    local value = store ~= nil and store[name] or nil
    if type(value) == "table" then return value end
    return nil
end

local function lineKey(key)
    if type(key) ~= "number" then return nil end
    return whole(key, 1, LINE_MAX)
end

-- One trainer list, `spell:skill:fee` entries, read whole or not at all. The last visit's entries
-- come first. A leading zero on a spell marks the first entry that only an earlier visit listed;
-- one on a skill marks a gated entry, which asks for something the character lacks. `top` is the
-- highest skill the last visit listed.
local trainerParsed, trainerParsedCount = {}, 0

local function parseTrainer(value)
    if type(value) ~= "string" or value == "" or #value > TRAINER_CEILING * 22 then
        return nil
    end
    local cached = trainerParsed[value]
    if cached ~= nil then return cached end
    if trainerParsedCount >= LINES_CEILING * 2 then trainerParsed, trainerParsedCount = {}, 0 end
    local list, bySpell, fresh, top = {}, {}, nil, nil
    for token in (value .. ","):gmatch("([^,]*),") do
        local spell, skill, fee = token:match("^(%d+):(%d+):(%d+)$")
        local older = spell ~= nil and spell:sub(1, 1) == "0"
        local gated = skill ~= nil and #skill > 1 and skill:sub(1, 1) == "0"
        spell = whole(tonumber(spell), 1, SPELL_MAX)
        skill = whole(tonumber(skill), 0, SKILL_MAX)
        fee = whole(tonumber(fee), 0, FEE_MAX)
        if spell == nil or skill == nil or fee == nil or bySpell[spell] ~= nil then return nil end
        if older and fresh == nil then fresh = #list end
        local entry = { spell = spell, skill = skill, fee = fee, fresh = fresh == nil,
            gated = gated or nil }
        list[#list + 1] = entry
        bySpell[spell] = entry
        if fresh == nil and (top == nil or skill > top) then top = skill end
    end
    if #list > TRAINER_CEILING then return nil end
    local parsed = { list = list, bySpell = bySpell, top = top }
    trainerParsed[value] = parsed
    trainerParsedCount = trainerParsedCount + 1
    return parsed
end

-- `<at>:<skill>`, and `:f` where the window listed every service.
local function parseVisit(value)
    if type(value) ~= "string" then return nil end
    local at, skill, full = value:match("^(%d+):(%d*)(.*)$")
    if full ~= "" and full ~= ":f" then return nil end
    at = whole(tonumber(at), 1, EPOCH_MAX)
    if at == nil then return nil end
    full = full == ":f"
    if skill == "" then return { at = at, full = full } end
    skill = whole(tonumber(skill), 0, SKILL_MAX)
    if skill == nil then return nil end
    return { at = at, skill = skill, full = full }
end

-- `<lineId>:<Working Overtime rank>`, with `u` where the game did not say the rank.
local function parseTallyKey(key)
    if type(key) ~= "string" then return nil end
    local line, rank = key:match("^(%d+):([%du])$")
    line = whole(tonumber(line), 1, LINE_MAX)
    if line == nil then return nil end
    if rank == "u" then return line, nil end
    rank = whole(tonumber(rank), 0, BOOST_MAX)
    if rank == nil then return nil end
    return line, rank
end

local function tallyKey(lineId, rank)
    return cell(lineId) .. ":" .. (rank ~= nil and cell(rank) or "u")
end

local function parseTally(value)
    if type(value) ~= "string" or #value > 64 then return nil end
    local f = {}
    for field in value:gmatch("[^:]+") do f[#f + 1] = tonumber(field) end
    if #f ~= 6 then return nil end
    local crafts = whole(f[1], 1, CRAFTS_MAX)
    if crafts == nil then return nil end
    local points = whole(f[2], 0, crafts)
    local expected = whole(f[3], 0, crafts * 1000)
    local variance = whole(f[4], 0, crafts * 250)
    local misses = points and whole(f[5], 0, crafts - points)
    local surprises = points and whole(f[6], 0, points)
    if points == nil or expected == nil or variance == nil or misses == nil
        or surprises == nil then
        return nil
    end
    return { crafts = crafts, points = points, expected = expected, variance = variance,
        misses = misses, surprises = surprises }
end

local function packTally(t)
    return table.concat({ cell(t.crafts), cell(t.points), cell(t.expected), cell(t.variance),
        cell(t.misses), cell(t.surprises) }, ":")
end

-- When this profession's trainer was last visited; 0 for never.
local function lineAge(store, lineId)
    local visit = parseVisit((part(store, "visit") or {})[lineId])
    return visit and visit.at or 0
end

-- Past the cap the profession whose trainer was visited longest ago goes, never `keep`. Entries
-- this file did not write are left alone.
local function evictLines(store, map, valid, keep)
    local limit = maxLines()
    while true do
        local count, victim, victimAge = 0, nil, nil
        for key, value in pairs(map) do
            local id = lineKey(key)
            if id ~= nil and valid(value) then
                count = count + 1
                if id ~= keep then
                    local age = lineAge(store, id)
                    if victim == nil or age < victimAge or (age == victimAge and id < victim) then
                        victim, victimAge = id, age
                    end
                end
            end
        end
        if count <= limit or victim == nil then return end
        map[victim] = nil
    end
end

-- Past the cap a count for a Working Overtime rank the character no longer has goes first, then the
-- one with the fewest crafts.
local function evictTally(map, keep, currentRank)
    local limit = maxLines()
    while true do
        local count, victim, victimScore = 0, nil, nil
        for key, value in pairs(map) do
            local line, rank = parseTallyKey(key)
            local t = line and parseTally(value) or nil
            if t ~= nil then
                count = count + 1
                if key ~= keep then
                    local stale = rank ~= currentRank and 0 or 1
                    local better = victim == nil or stale < victimScore[1]
                        or (stale == victimScore[1] and (t.crafts < victimScore[2]
                            or (t.crafts == victimScore[2] and key < victim)))
                    if better then victim, victimScore = key, { stale, t.crafts } end
                end
            end
        end
        if count <= limit or victim == nil then return end
        map[victim] = nil
    end
end

-- ── Listeners ───────────────────────────────────────────────────────────────

local listeners = {}

--- `fn(reason, lineId)`, where `reason` is "trainer", "tally", "colour", "merchant", "options" or
--- "stopped".
function BBB:RegisterLevelingListener(fn)
    if not callable(fn) then return false end
    for _, known in ipairs(listeners) do
        if known == fn then return true end
    end
    listeners[#listeners + 1] = fn
    return true
end

local function announce(reason, lineId)
    for _, fn in ipairs(listeners) do pcall(fn, reason, lineId) end
end

-- ── Skill and the boost ─────────────────────────────────────────────────────

local function professionSlots()
    local list = global("GetProfessions")
    if not list then return {} end
    local values = pack(pcall(list))
    if values[1] ~= true then return {} end
    local out = {}
    for i = 2, math.min(values.n, MAX_SLOTS + 1) do
        local index = whole(values[i], 1, 1000)
        if index ~= nil then out[#out + 1] = index end
    end
    return out
end

local function modifierOf(value)
    return whole(value, -SKILL_MAX, SKILL_MAX) or 0
end

--- `rank, maxRank, modifier`, readable with no profession window open, or nil. The modifier is
--- never added to the rank. The game's list is matched by the profession's localized name or its
--- skill line id; `C_SkillInfo` answers where that finds nothing.
function BBB:LevelingSkill(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local line = bookLine(id)
    if line == nil then return nil end
    local child = whole(line.child, 1, LINE_MAX)
    local ceiling = whole(line.cap, 1, SKILL_MAX) or SKILL_MAX
    local name = lineName(id)
    local info = global("GetProfessionInfo")
    if info then
        for _, index in ipairs(professionSlots()) do
            local ok, pname, _, rank, maxRank, _, _, skillLine, modifier = pcall(info, index)
            if ok then
                local lineOf = whole(skillLine, 1, LINE_MAX)
                if (name ~= nil and text(pname) == name)
                    or (lineOf ~= nil and (lineOf == id or lineOf == child)) then
                    local r, m = whole(rank, 0, SKILL_MAX), whole(maxRank, 1, SKILL_MAX)
                    if r ~= nil and m ~= nil then
                        return r, math.min(m, ceiling), modifierOf(modifier)
                    end
                end
            end
        end
    end
    local byId = api("C_SkillInfo", "GetSkillLineInfoByID")
    if byId then
        for _, candidate in ipairs(child ~= nil and { child, id } or { id }) do
            local ok, skill = pcall(byId, candidate)
            if ok and type(skill) == "table" then
                local r, m = whole(skill.rank, 0, SKILL_MAX), whole(skill.maxRank, 1, SKILL_MAX)
                if r ~= nil and m ~= nil then
                    return r, math.min(m, ceiling), modifierOf(skill.modifier)
                end
            end
        end
    end
    return nil
end

function BBB:LevelingLineName(lineId)
    return lineName(whole(tonumber(lineId), 1, LINE_MAX))
end

--- 0 to 5, or nil where the game does not say. The route ignores it; it is only recorded with each
--- craft.
function BBB:LevelingBoostRank()
    local configOf = api("C_Traits", "GetConfigIDByTreeID")
    local nodeOf = api("C_Traits", "GetNodeInfo")
    if configOf == nil or nodeOf == nil then return nil end
    local ok, configId = pcall(configOf, BOOST_TREE)
    configId = ok and finite(configId) or nil
    if configId == nil then return nil end
    local okNode, node = pcall(nodeOf, configId, BOOST_NODE)
    if not okNode or type(node) ~= "table" then return nil end
    -- The client returns an empty record for a node the player's tree does not have.
    local nodeId = readable(node.ID)
    if nodeId ~= nil and nodeId ~= BOOST_NODE then return nil end
    return whole(node.activeRank, 0, BOOST_MAX)
end

-- ── The trainer ─────────────────────────────────────────────────────────────

local function enumValue(kinds, name, default)
    local value = type(kinds) == "table" and whole(rawget(kinds, name), 0, 1000) or nil
    if value ~= nil then return value end
    return default
end

-- "general" is a class trainer, read for Poisons alone. Nil for any other trainer.
local function trainerKind()
    local typeOf = api("C_Trainer", "GetTrainerType")
    if typeOf then
        local ok, kind = pcall(typeOf)
        kind = ok and whole(kind, 0, 1000) or nil
        if kind ~= nil then
            local enum = rawget(_G, "Enum")
            local kinds = type(enum) == "table" and rawget(enum, "TrainerType") or nil
            if kind == enumValue(kinds, "Tradeskills", TRADESKILLS_TRAINER) then
                return "tradeskills"
            end
            if kind == enumValue(kinds, "General", GENERAL_TRAINER) then return "general" end
            return nil
        end
    end
    local isTrade = global("IsTradeskillTrainer")
    if isTrade then
        local ok, answer = pcall(isTrade)
        if ok and (answer == true or answer == 1) then return "tradeskills" end
    end
    return nil
end

-- Recipe names to spells, false where two recipes share a name, and whether every name was read.
-- Kept only once all were.
local nameIndexes = {}

local function recipeNames(lineId)
    if nameIndexes[lineId] ~= nil then return nameIndexes[lineId], true end
    local line = bookLine(lineId)
    if line == nil or type(line.recipes) ~= "table" then return nil, false end
    local index, complete = {}, true
    for _, recipe in ipairs(line.recipes) do
        local spell = type(recipe) == "table" and whole(recipe.spell, 1, SPELL_MAX) or nil
        local name = spell and spellName(spell) or nil
        if name == nil then
            complete = false
        elseif index[name] == nil then
            index[name] = spell
        elseif index[name] ~= spell then
            index[name] = false
        end
    end
    if complete then nameIndexes[lineId] = index end
    return index, complete
end

local function trainerRankNow()
    return whole(ask(global("GetTrainerTradeskillRankValues")), 0, SKILL_MAX)
end

-- Whether the player's filter shows both available and unavailable services. An answer that cannot
-- be read counts as false; nil only where the client has no such call.
local function filterShowsAll()
    local filterOf = global("GetTrainerServiceTypeFilter")
    if filterOf == nil then return nil end
    for _, kind in ipairs({ "available", "unavailable" }) do
        local ok, shown = pcall(filterOf, kind)
        shown = ok and readable(shown) or nil
        if shown ~= true and shown ~= 1 then return false end
    end
    return true
end

-- Nil where the tooltip shows an item instead of a spell: an item's id can equal another recipe's
-- spell id.
local function serviceSpell(tipOf, index)
    local ok, data = pcall(tipOf, index)
    data = ok and readable(data) or nil
    if type(data) ~= "table" then return nil end
    local enum = rawget(_G, "Enum")
    local types = type(enum) == "table" and enum.TooltipDataType or nil
    if whole(data.type, 0, 1000) ~= (type(types) == "table" and types.Spell or 1) then return nil end
    return whole(data.id, 1, SPELL_MAX)
end

-- Returns the rows, whether the window lists every service, whether a name had not loaded, and
-- `OPEN.marks`: each row's name and kind, and the filter's answer. "Every service" needs all of these:
-- at least one unavailable row in the list, no filter known to hide something, and every row read and
-- told apart. Otherwise a missing recipe proves nothing.
local function trainerServices()
    local count = whole(ask(global("GetNumTrainerServices")), 0, 100000)
    local marks = { count = count }
    local infoOf = global("GetTrainerServiceInfo")
    local reqOf = global("GetTrainerServiceSkillReq")
    local costOf = global("GetTrainerServiceCost")
    if count == nil or infoOf == nil or reqOf == nil or costOf == nil then
        return {}, false, false, marks
    end
    local abilitiesOf = global("GetTrainerServiceNumAbilityReq")
    local abilityOf = global("GetTrainerServiceAbilityReq")
    local tipOf = api("C_TooltipInfo", "GetTrainerService")
    local rows, unavailable, unread, unnamed = {}, false, false, false
    for index = 1, math.min(count, MAX_SERVICES) do
        local okInfo, name, kind = pcall(infoOf, index)
        kind = okInfo and text(kind) or nil
        name = okInfo and text(name) or nil
        marks[index] = tostring(name) .. "|" .. tostring(kind)
        if not okInfo then
            unread = true
        elseif kind ~= "header" then
            if kind == "unavailable" then unavailable = true end
            local spell, lineId, tip = nil, nil, nil
            if tipOf then
                tip = serviceSpell(tipOf, index)
                local recipe, line = bookRecipe(tip)
                if recipe ~= nil then spell, lineId = tip, line end
            end
            local okReq, skillName, rank, hasReq = pcall(reqOf, index)
            local skill = nil
            if okReq then
                skill = whole(rank, 0, SKILL_MAX)
                -- No requirement at all means it can be learned from the first point.
                if skill == nil and rank == nil and hasReq == nil and skillName == nil then
                    skill = 0
                end
            end
            local okCost, fee, isProfession = pcall(costOf, index)
            fee = okCost and whole(fee, 0, FEE_MAX) or nil
            -- True for a requirement besides skill that the character lacks, such as a
            -- specialisation. False where the service can be learned, or where every requirement it
            -- names is met. Nil where the client does not say.
            local gated = nil
            if kind == "available" then
                gated = false
            elseif kind == "unavailable" and abilitiesOf ~= nil and abilityOf ~= nil then
                local named = whole(ask(abilitiesOf, index), 0, 8)
                if named ~= nil and named > 0 then gated = false end
                for at = 1, named or 0 do
                    local okAbility, ability, met = pcall(abilityOf, index, at)
                    ability = okAbility and text(ability) or nil
                    if ability ~= nil and (type(met) == "nil" or readable(met) == false) then
                        gated = true
                    elseif gated == false and (ability == nil
                        or (readable(met) ~= true and readable(met) ~= 1)) then
                        gated = nil
                    end
                end
            end
            if name == nil then unnamed = true end
            if skill == nil or fee == nil or (name == nil and spell == nil) then unread = true end
            -- A rank's service is known by its spell, so its name may be missing.
            if skill ~= nil and fee ~= nil and (name ~= nil or tip ~= nil) then
                rows[#rows + 1] = { index = index, kind = kind, name = name,
                    skillName = okReq and text(skillName) or nil,
                    skill = skill, fee = fee, spell = spell, line = lineId, gated = gated, tip = tip,
                    profession = type(isProfession) ~= "nil" and readable(isProfession) ~= false }
            end
        end
    end
    -- A service without a spell is matched by name within its profession: the one its skill
    -- requirement names, else the only one the window teaches. A name that no recipe has is a
    -- rank's training.
    local only, many = nil, false
    for _, row in ipairs(rows) do
        if row.line ~= nil then
            if only == nil then only = row.line elseif only ~= row.line then many = true end
        end
    end
    local fallback = not many and only or nil
    for _, row in ipairs(rows) do
        if row.spell == nil then
            local lineId = lineByName(row.skillName) or fallback
            local index, complete, spell = nil, false, nil
            if lineId ~= nil then index, complete = recipeNames(lineId) end
            if index ~= nil then spell = index[row.name] end
            if spell then
                row.spell, row.line = spell, lineId
            elseif spell == false or not complete then
                unread = true
            else
                row.other = lineId
            end
        end
    end
    marks.showsAll = filterShowsAll() ~= false
    local full = unavailable and not unread and marks.showsAll
    return rows, full, unnamed, marks
end

-- This visit's entries first, then what only earlier visits listed, which the player's filter may
-- be hiding. A gate stays marked until a read says there is none. An entry already at the widest
-- width gets no mark, so that no entry outgrows the budget.
local function mergedTrainer(previous, entries)
    local out, seen = {}, {}
    local limit = maxTrainer()
    local before = previous and previous.bySpell or {}
    for group, list in ipairs({ entries, previous and previous.list or {} }) do
        local first = group == 2
        for _, entry in ipairs(list) do
            if #out >= limit then break end
            if not seen[entry.spell] then
                seen[entry.spell] = true
                local gated = entry.gated
                if gated == nil then gated = before[entry.spell] ~= nil and before[entry.spell].gated end
                local spell, skill, fee = cell(entry.spell), cell(entry.skill), cell(entry.fee)
                if gated and #spell + #skill + #fee + 2 < ENTRY_WIDEST then skill = "0" .. skill end
                local token = spell .. ":" .. skill .. ":" .. fee
                if first and #token < ENTRY_WIDEST then token = "0" .. token end
                first = false
                out[#out + 1] = token
            end
        end
    end
    return table.concat(out, ",")
end

-- ── A trainer's fee another character saw ───────────────────────────────────
--
-- `global.trainerFees`, by faction and profession: `spell:skill:fee:at`, newest first. The highest
-- fee seen is kept, because reputation only lowers one. It is used only where this character's own
-- lists do not have the spell, and is shown as another character's. Gated rows are never kept.
local FEES = { VERSION = 1, SIDES = { Alliance = true, Horde = true }, ENTRY_BYTES = 33, parses = 0,
    TAKER_BYTES = 64, parsed = {}, parsedCount = 0 }

function FEES.side()
    local read = global("UnitFactionGroup")
    if read == nil then return nil end
    local ok, side = pcall(read, "player")
    side = ok and text(side) or nil
    return side ~= nil and FEES.SIDES[side] and side or nil
end

-- Nil for a shape this build did not write.
function FEES.store(create)
    local g = BBB.db and BBB.db.global
    if type(g) ~= "table" then return nil end
    local store = g.trainerFees
    if store == nil then
        if not create then return nil end
        store = { v = FEES.VERSION }
        g.trainerFees = store
    end
    if type(store) ~= "table" or store.v ~= FEES.VERSION then return nil end
    return store
end

-- Parsed once per string and shared: read it, never change it.
function FEES.parse(value)
    if type(value) ~= "string" or value == "" or #value > TRAINER_CEILING * FEES.ENTRY_BYTES then
        return nil
    end
    local cached = FEES.parsed[value]
    if cached ~= nil then return cached or nil end
    if FEES.parsedCount >= LINES_CEILING * 2 then FEES.parsed, FEES.parsedCount = {}, 0 end
    FEES.parsedCount = FEES.parsedCount + 1
    FEES.parsed[value] = FEES.read(value) or false
    return FEES.parsed[value] or nil
end

function FEES.read(value)
    FEES.parses = FEES.parses + 1
    local list, bySpell = {}, {}
    for token in (value .. ","):gmatch("([^,]*),") do
        local spell, skill, fee, at = token:match("^(%d+):(%d+):(%d+):(%d+)$")
        spell, skill = whole(tonumber(spell), 1, SPELL_MAX), whole(tonumber(skill), 0, SKILL_MAX)
        fee, at = whole(tonumber(fee), 0, FEE_MAX), whole(tonumber(at), 1, EPOCH_MAX)
        if spell == nil or skill == nil or fee == nil or at == nil or bySpell[spell] ~= nil then return nil end
        local entry = { spell = spell, skill = skill, fee = fee, at = at }
        list[#list + 1] = entry
        bySpell[spell] = entry
    end
    if #list > TRAINER_CEILING then return nil end
    return { list = list, bySpell = bySpell }
end

function FEES.age(value)
    local newest = 0
    for _, e in ipairs((FEES.parse(value) or {}).list or {}) do
        if e.at > newest then newest = e.at end
    end
    return newest
end

-- Returns whether anything was written.
function FEES.merge(lines, lineId, rows, now)
    local stored = lines[lineId]
    local held = stored ~= nil and FEES.parse(stored) or nil
    if stored ~= nil and held == nil then return false end
    local bySpell, list = {}, {}
    for _, e in ipairs(held and held.list or {}) do
        bySpell[e.spell] = { spell = e.spell, skill = e.skill, fee = e.fee, at = e.at }
    end
    for _, row in ipairs(rows) do
        if row.gated ~= true then
            local e = bySpell[row.spell]
            if e == nil or row.fee >= e.fee then
                bySpell[row.spell] = { spell = row.spell, skill = row.skill, fee = row.fee, at = now }
            end
        end
    end
    for _, e in pairs(bySpell) do list[#list + 1] = e end
    table.sort(list, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.spell < b.spell
    end)
    local out = {}
    for index = 1, math.min(#list, maxTrainer()) do
        local e = list[index]
        out[index] = cell(e.spell) .. ":" .. cell(e.skill) .. ":" .. cell(e.fee) .. ":" .. cell(e.at)
    end
    if #out == 0 then return false end
    lines[lineId] = table.concat(out, ",")
    -- Past the cap the profession read longest ago goes, never the one just written.
    while true do
        local count, victim, victimAge = 0, nil, nil
        for key, value in pairs(lines) do
            local id = lineKey(key)
            if id ~= nil and FEES.parse(value) ~= nil then
                count = count + 1
                local age = FEES.age(value)
                if id ~= lineId and (victim == nil or age < victimAge or (age == victimAge and id < victim)) then
                    victim, victimAge = id, age
                end
            end
        end
        if count <= maxLines() or victim == nil then break end
        lines[victim] = nil
    end
    return true
end

function FEES.record(byLine, order, now)
    local side = FEES.side()
    if side == nil then return end
    local store = FEES.store(true)
    if store == nil then return end
    if store[side] == nil then store[side] = {} end
    local lines = store[side]
    if type(lines) ~= "table" then return end
    for _, lineId in ipairs(order) do FEES.merge(lines, lineId, byLine[lineId], now) end
end

--- `skill, fee, at` from another character of this faction, or nil. Also nil where this character's
--- own trainers listed the recipe, gated or not.
function BBB:LevelingTrainerFeeSeenElsewhere(spellId)
    local spell = whole(tonumber(spellId), 1, SPELL_MAX)
    if spell == nil then return nil end
    for key, value in pairs(part(BBB.LevelingStore(false), "trainer") or {}) do
        local parsed = lineKey(key) ~= nil and parseTrainer(value) or nil
        if parsed ~= nil and parsed.bySpell[spell] ~= nil then return nil end
    end
    local _, lineId = bookRecipe(spell)
    local side = lineId ~= nil and FEES.side() or nil
    local store = side ~= nil and FEES.store(false) or nil
    local lines = store ~= nil and store[side] or nil
    local held = type(lines) == "table" and FEES.parse(lines[lineId]) or nil
    local entry = held ~= nil and held.bySpell[spell] or nil
    if entry == nil then return nil end
    return entry.skill, entry.fee, entry.at
end

if type(BBB._seams) == "table" then
    BBB._seams.TrainerFeesParses = function() return FEES.parses end
end

-- Who takes the side's sealed Waylaid Crates stands beside its lines as `taker`: the person's name as
-- the client gave it when one of the player's characters handed one in.

--- Keep `name` as that person's (CraftFavor.lua, which saw the crate go).
function BBB:CrateTakerSeen(name)
    name = text(BBB.PlainValue(name))
    local side = FEES.side()
    if name == nil or #name > FEES.TAKER_BYTES or name:find("[|%c]") or side == nil then return end
    local store = FEES.store(true)
    if store == nil then return end
    if store[side] == nil then store[side] = {} end
    if type(store[side]) == "table" then store[side].taker = name end
end

--- Who takes this side's sealed crates, or nil while none of the player's characters handed one in.
function BBB:CrateTaker()
    local side = FEES.side()
    local store = side ~= nil and FEES.store(false) or nil
    local held = store ~= nil and type(store[side]) == "table" and text(store[side].taker) or nil
    return held ~= nil and #held <= FEES.TAKER_BYTES and held or nil
end

-- ── Where each trainer stands ───────────────────────────────────────────────
--
-- By npc id: `at:map:x:y:line:listed:gated:ranks:name`. The place is the player's own, in
-- ten-thousandths of the map. `listed` and `gated` are recipes, `ranks` the skill each rank's
-- training asks for.

local LEVELING_PLACES_MAX = 32

local PLACE = { NAME_BYTES = 64, ID_MAX = 2147483647, CELLS = 10000, RANKS = 8,
    -- Skill points from one rank to the next. A rank's training asks for more than the ceiling
    -- before the one it passes, and at most that ceiling.
    RANK_STEP = 75, parsed = {}, parsedCount = 0 }
-- The widest record: every recipe id at seven digits and a comma, every other field and the name.
PLACE.BYTES = TRAINER_CEILING * 8 + PLACE.RANKS * 4 + 64 + PLACE.NAME_BYTES

-- A comma-joined list as an array and as a set; nil for a repeated or badly written number.
function PLACE.list(value, low, high, limit)
    local out, set = {}, {}
    if value == "" then return out, set end
    for token in (value .. ","):gmatch("([^,]*),") do
        local n = whole(tonumber(token), low, high)
        if n == nil or token ~= cell(n) or set[n] or #out >= limit then return nil end
        out[#out + 1], set[n] = n, true
    end
    return out, set
end

function PLACE.parse(value)
    if type(value) ~= "string" or #value > PLACE.BYTES then return nil end
    local cached = PLACE.parsed[value]
    if cached ~= nil then return cached end
    local at, map, x, y, line, listed, gated, ranks, name = value:match(
        "^(%d+):(%d+):(%d+):(%d+):(%d+):([%d,]*):([%d,]*):([%d,]*):(.+)$")
    at, map = whole(tonumber(at), 1, EPOCH_MAX), whole(tonumber(map), 1, PLACE.ID_MAX)
    x, y = whole(tonumber(x), 0, PLACE.CELLS), whole(tonumber(y), 0, PLACE.CELLS)
    line = whole(tonumber(line), 1, LINE_MAX)
    if at == nil or map == nil or x == nil or y == nil or line == nil or #name > PLACE.NAME_BYTES then
        return nil
    end
    local _, listedSet = PLACE.list(listed, 1, SPELL_MAX, TRAINER_CEILING)
    local _, gatedSet = PLACE.list(gated, 1, SPELL_MAX, TRAINER_CEILING)
    local rankList = PLACE.list(ranks, 0, SKILL_MAX, PLACE.RANKS)
    if listedSet == nil or gatedSet == nil or rankList == nil then return nil end
    if PLACE.parsedCount >= LEVELING_PLACES_MAX * 2 then PLACE.parsed, PLACE.parsedCount = {}, 0 end
    local parsed = { at = at, map = map, x = x / PLACE.CELLS, y = y / PLACE.CELLS, line = line,
        listed = listedSet, gated = gatedSet, ranks = rankList, name = name }
    PLACE.parsed[value] = parsed
    PLACE.parsedCount = PLACE.parsedCount + 1
    return parsed
end

-- Skips records this file did not write.
function PLACE.each(store, fn)
    local places = part(store, "places")
    if places == nil then return end
    for key, value in pairs(places) do
        local id = whole(key, 1, PLACE.ID_MAX)
        local parsed = id ~= nil and PLACE.parse(value) or nil
        if parsed ~= nil then fn(id, parsed) end
    end
end

-- The trainers of a line any of the player's characters met (WhoSells.lua), whoever was met last first.
function PLACE.met(lineId)
    local list = ask(BBB.TrainersMet, BBB, lineId)
    return type(list) == "table" and list or {}
end

-- Once a session, the trainers this character met, for the player's others: one kept as another met him
-- since may lack what he showed this one.
function PLACE.share()
    if PLACE.shared or not callable(BBB.TrainerKept) or BBB.db == nil
        or ask(BBB.GetUploadFaction, BBB) == nil then
        return
    end
    PLACE.shared = true
    for id, value in pairs(part(BBB.LevelingStore(false), "places") or {}) do
        local at = type(value) == "string" and tonumber(value:match("^(%d+):")) or nil
        local parsed = at ~= nil and not BBB:TrainerKept(id, at) and PLACE.parse(value) or nil
        if parsed ~= nil then
            local listed = {}
            for spell in pairs(parsed.listed) do listed[#listed + 1] = spell end
            table.sort(listed)
            BBB:TrainerMet(id, { at = parsed.at, map = parsed.map, x = PLACE.cells(parsed.x),
                y = PLACE.cells(parsed.y), line = parsed.line, listed = listed, ranks = parsed.ranks,
                name = parsed.name })
        end
    end
end

function PLACE.cells(fraction) return math.floor(fraction * PLACE.CELLS + 0.5) end

-- Past the cap the trainer read longest ago goes, never `keep`.
function PLACE.evict(store, keep)
    local places = part(store, "places")
    while places ~= nil do
        local count, victim, victimAt = 0, nil, nil
        PLACE.each(store, function(id, parsed)
            count = count + 1
            if id ~= keep and (victim == nil or parsed.at < victimAt
                or (parsed.at == victimAt and id < victim)) then
                victim, victimAt = id, parsed.at
            end
        end)
        if count <= LEVELING_PLACES_MAX or victim == nil then return end
        places[victim] = nil
    end
end

-- Store where the open trainer stands and what it lists. A visit that may not have shown every
-- service (`full` false) only adds to the earlier record. A row that does not say whether it is
-- gated, or a missing position, keeps what was known.
function PLACE.record(store, now, lineId, rows, services, full)
    local places = part(store, "places")
    if places == nil or lineId == nil then return false end
    local npc = BBB.WindowNpc
    if not callable(npc) then return false end
    local id, name = npc()
    if id == nil then return false end
    local stored = places[id]
    local was = stored ~= nil and PLACE.parse(stored) or nil
    if stored ~= nil and was == nil then return false end
    if was ~= nil and was.line ~= lineId then was = nil end
    local map, x, y = BBB.StandingAt()
    if x == nil and was ~= nil then
        map, x, y = was.map, PLACE.cells(was.x), PLACE.cells(was.y)
    end
    if map == nil or x == nil or y == nil then return false end
    local listed, gated, seen, limit = {}, {}, {}, maxTrainer()
    local function put(spell, isGated)
        if not seen[spell] and #listed + #gated < limit then
            seen[spell] = true
            local into = isGated and gated or listed
            into[#into + 1] = cell(spell)
        end
    end
    for _, row in ipairs(rows) do
        local isGated = row.gated
        if isGated == nil then isGated = was ~= nil and was.gated[row.spell] == true end
        put(row.spell, isGated)
    end
    local kept = {}
    if was ~= nil and not full then
        for spell in pairs(was.gated) do kept[#kept + 1] = spell end
        for spell in pairs(was.listed) do kept[#kept + 1] = spell end
        table.sort(kept)
        for _, spell in ipairs(kept) do put(spell, was.gated[spell] == true) end
    end
    -- A rank's training is known by its spell, else as the row that is no recipe and contains the
    -- profession's name.
    local ranks, named, rankSeen = {}, lineName(lineId), {}
    for _, row in ipairs(services) do
        local isRank = PLACE.rankLine(row) == lineId
            or (row.other == lineId and named ~= nil and row.name ~= nil and row.name:find(named, 1, true))
        if isRank and #ranks < PLACE.RANKS and not rankSeen[row.skill] then
            rankSeen[row.skill] = true
            ranks[#ranks + 1] = cell(row.skill)
        end
    end
    for _, asks in ipairs(was ~= nil and not full and was.ranks or {}) do
        if #ranks < PLACE.RANKS and not rankSeen[asks] then
            rankSeen[asks] = true
            ranks[#ranks + 1] = cell(asks)
        end
    end
    places[id] = table.concat({ cell(now), cell(map), cell(x), cell(y), cell(lineId),
        table.concat(listed, ","), table.concat(gated, ","), table.concat(ranks, ","), name }, ":")
    PLACE.evict(store, id)
    ask(BBB.TrainerMet, BBB, id, { at = now, map = map, x = x, y = y, line = lineId, listed = listed,
        ranks = ranks, name = name })
    return true
end

-- The profession whose rank this service trains, or nil.
function PLACE.rankLine(row)
    local rankOf = BBB.LevelingBookRankOf
    if type(row) ~= "table" or row.tip == nil or not callable(rankOf) then return nil end
    local ok, line = pcall(rankOf, BBB, row.tip)
    return ok and whole(line, 1, LINE_MAX) or nil
end

-- Whether the ranks a trainer of `line` was seen to train hold the one that passes skill `rank`; true with
-- no rank asked.
function PLACE.trains(who, line, rank)
    if rank == nil then return true end
    for _, asks in ipairs(who.line == line and who.ranks or {}) do
        if asks > rank - PLACE.RANK_STEP and asks <= rank then return true end
    end
    return false
end

--- The trainers this character or another of the player's on its side read that listed `spellId` (a
--- recipe the book carries) and, with `rankAt`, the training of the rank that passes that skill in
--- `lineId`: each `{ npcID, name, uiMapID, x, y, at }` (x and y fractions of the map), the newest
--- read first. A listing kept as gated never counts, nor does another character's reading of a
--- recipe that trainer showed this one as gated. nil with nothing to ask for.
function BBB:LevelingTrainersFor(lineId, spellId, rankAt)
    local line = whole(tonumber(lineId), 1, LINE_MAX)
    local spell = spellId ~= nil and whole(tonumber(spellId), 1, SPELL_MAX) or nil
    local rank = rankAt ~= nil and whole(tonumber(rankAt), 1, SKILL_MAX) or nil
    if line == nil or (spell == nil and rank == nil) or (spellId ~= nil and spell == nil)
        or (rankAt ~= nil and rank == nil) then
        return nil
    end
    local out, own, taken = {}, {}, {}
    local function trains(who) return PLACE.trains(who, line, rank) end
    local function take(id, who, map)
        taken[id] = true
        out[#out + 1] = { npcID = id, name = who.name, uiMapID = map, x = who.x, y = who.y, at = who.at }
    end
    PLACE.each(BBB.LevelingStore(false), function(id, parsed)
        own[id] = parsed
        if trains(parsed) and (spell == nil or parsed.listed[spell]) then take(id, parsed, parsed.map) end
    end)
    for _, met in ipairs(PLACE.met(line)) do
        local mine = own[met.npcID]
        if not taken[met.npcID] and trains(met) and (spell == nil or (met.listed[spell]
            and not (mine ~= nil and mine.gated[spell]))) then
            take(met.npcID, met, met.uiMapID)
        end
    end
    table.sort(out, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.npcID < b.npcID
    end)
    return out
end

--- Whether the trainer `npcId` listed `spellId` at its last read, and not as gated: to this character,
--- else to another of the player's on its side.
function BBB:LevelingTrainerListed(npcId, spellId)
    local id, spell = whole(tonumber(npcId), 1, PLACE.ID_MAX), whole(tonumber(spellId), 1, SPELL_MAX)
    if id == nil or spell == nil then return false end
    local places = part(BBB.LevelingStore(false), "places")
    local parsed = places ~= nil and PLACE.parse(places[id]) or nil
    if parsed ~= nil and (parsed.listed[spell] or parsed.gated[spell]) then
        return parsed.listed[spell] == true
    end
    local _, lineId = bookRecipe(spell)
    for _, met in ipairs(lineId ~= nil and PLACE.met(lineId) or {}) do
        if met.npcID == id then return met.listed[spell] == true end
    end
    return false
end

--- Whether this character's own reading of a trainer of `lineId` says that he does not teach it recipe
--- `spellId`, or train the rank that passes skill `rankAt`: he showed the recipe as asking for something it
--- lacks, or listed every service without it. The player's filter may have hidden anything else. Only the
--- profession's last visit says whether it listed every service, so an earlier one's silence says nothing.
function BBB:LevelingTrainerDenies(lineId, npcId, spellId, rankAt)
    local line, id = whole(tonumber(lineId), 1, LINE_MAX), whole(tonumber(npcId), 1, PLACE.ID_MAX)
    local spell, rank = whole(tonumber(spellId), 1, SPELL_MAX), whole(tonumber(rankAt), 1, SKILL_MAX)
    local places = id ~= nil and part(BBB.LevelingStore(false), "places") or nil
    local parsed = places ~= nil and PLACE.parse(places[id]) or nil
    if parsed == nil or parsed.line ~= line then return false end
    if spell ~= nil and parsed.gated[spell] then return true end
    local at, _, full = self:LevelingTrainerVisit(line)
    return full == true and at == parsed.at
        and (spell ~= nil and not parsed.listed[spell] or not PLACE.trains(parsed, line, rank))
end

-- A row's name had not loaded, so the name event must read the window again.
local trainerUnnamed = false

-- Filled below, under "The rank a trainer trains".
local RANK = { MAX = 4 }

-- ── The trainer open now ────────────────────────────────────────────────────
--
-- In memory only, for the marks on its rows (CraftOverlayTrainer.lua), the press that learns
-- (TrainerPress.lua) and the lessons a player shares (WorldFacts.lua).
local OPEN = { rows = nil, at = {}, marks = {}, line = nil, told = false }

-- By the service's spell and never its name, which a specialisation can share.
function OPEN.rankOf(row)
    local rankOf = BBB.LevelingBookRankOf
    if row.tip == nil or not callable(rankOf) then return nil end
    local ok, lineId, rank = pcall(rankOf, BBB, row.tip)
    lineId, rank = ok and whole(lineId, 1, LINE_MAX) or nil, ok and whole(rank, 1, RANK.MAX) or nil
    if lineId == nil or rank == nil then return nil end
    return lineId, rank
end

-- Keeps the recipe and rank services; `OPEN.line` is the profession most of them belong to.
function OPEN.take(services, marks, kind)
    local rows, at, most = {}, {}, {}
    for _, row in ipairs(services) do
        local lineId, rank = row.line, nil
        if row.spell == nil then lineId, rank = OPEN.rankOf(row) end
        if lineId ~= nil and (kind == "tradeskills" or lineId == POISONS_LINE) then
            local out = { index = row.index, kind = row.kind, name = row.name, line = lineId, spell = row.spell,
                rank = rank, tip = row.tip, skill = row.skill, fee = row.fee, profession = row.profession }
            rows[#rows + 1], at[row.index] = out, out
            most[lineId] = (most[lineId] or 0) + 1
        end
    end
    OPEN.rows, OPEN.at, OPEN.marks, OPEN.line = rows, at, marks, nil
    for lineId, n in pairs(most) do
        local best = OPEN.line
        if best == nil or n > most[best] or (n == most[best] and lineId < best) then OPEN.line = lineId end
    end
end

local function readTrainer(self)
    trainerUnnamed = false
    OPEN.rows, OPEN.line, OPEN.told = nil, nil, false
    local function tell(lineId)
        announce("trainer", lineId)
        if lineId == OPEN.line then OPEN.told = true end
    end
    local kind = trainerKind()
    if kind == nil then return 0 end
    -- A profession whose ranks changed is announced once, together with its recipes.
    local ranked = {}
    if kind == "tradeskills" then
        local ok, lines = pcall(RANK.read)
        if ok and type(lines) == "table" then ranked = lines end
    end
    local function announceRanked(skip)
        for _, lineId in ipairs(ranked) do
            if not (skip and skip[lineId]) then tell(lineId) end
        end
    end
    local byLine, order = {}, {}
    local services, full, unnamed, marks = trainerServices()
    trainerUnnamed = unnamed
    OPEN.take(services, marks, kind)
    for _, row in ipairs(services) do
        if row.spell ~= nil and (kind == "tradeskills" or row.line == POISONS_LINE) then
            if byLine[row.line] == nil then
                byLine[row.line] = {}
                order[#order + 1] = row.line
            end
            local list = byLine[row.line]
            list[#list + 1] = row
        end
    end
    if #order == 0 then
        -- A window with only rank services still shows where this trainer stands.
        local lineId = nil
        for _, row in ipairs(kind == "tradeskills" and services or {}) do
            lineId = lineId or PLACE.rankLine(row)
        end
        local at = lineId ~= nil and serverNow() or nil
        if at ~= nil then PLACE.record(BBB.LevelingStore(true), at, lineId, {}, services, full) end
        announceRanked()
        return 0
    end
    local now = serverNow()
    if now == nil then return 0 end
    local store = BBB.LevelingStore(true)
    local trainer, visit = part(store, "trainer"), part(store, "visit")
    if trainer == nil or visit == nil then
        announceRanked()
        return 0
    end
    local written, told = 0, {}
    for _, lineId in ipairs(order) do
        local stored = trainer[lineId]
        local previous = stored ~= nil and parseTrainer(stored) or nil
        if stored == nil or previous ~= nil then
            trainer[lineId] = mergedTrainer(previous, byLine[lineId])
            local rank = self:LevelingSkill(lineId)
            if rank == nil then rank = trainerRankNow() end
            visit[lineId] = cell(now) .. ":" .. (rank ~= nil and cell(rank) or "")
                .. (full and ":f" or "")
            evictLines(store, trainer, parseTrainer, lineId)
            evictLines(store, visit, parseVisit, lineId)
            written = written + 1
            told[lineId] = true
            tell(lineId)
        end
    end
    PLACE.record(store, now, order[1], byLine[order[1]], services, full)
    pcall(FEES.record, byLine, order, now)
    announceRanked(told)
    return written
end

-- Announces at least once, even when the window lists only ranks or nothing any more.
function OPEN.moved()
    local was = OPEN.line
    readTrainer(BBB)
    ask(BBB.TrainerOpened, BBB)
    if not OPEN.told and (OPEN.line or was) ~= nil then announce("trainer", OPEN.line or was) end
end

--- The profession the open trainer teaches, or nil.
function BBB:LevelingTrainerLine() return OPEN.line end

--- False where the player's filter hides available or unavailable services from the open trainer's
--- list, or gives no readable answer; nil with no trainer open.
function BBB:LevelingTrainerShowsAll()
    if OPEN.rows == nil then return nil end
    return OPEN.marks.showsAll == true
end

--- The open window's recipe and rank services, or nil with no trainer open. `kind` is the client's
--- word ("available", "unavailable" or "used"), `tip` the service's own spell, and `profession` is
--- false only where the client says it is no new profession. `fresh` reads the window again.
--- Shared: read it, never change it.
function BBB:LevelingTrainerServices(fresh)
    if OPEN.rows == nil then return nil end
    if fresh then
        local kind = trainerKind()
        if kind == nil then return nil end
        local services, _, _, marks = trainerServices()
        OPEN.take(services, marks, kind)
    end
    return OPEN.rows
end

--- The service at one row, reading the list again where the window has changed; nil for a row that
--- is no recipe or rank.
function BBB:LevelingTrainerService(index)
    index = whole(index, 1, MAX_SERVICES)
    if OPEN.rows == nil or index == nil then return nil end
    local ok, name, kind = pcall(global("GetTrainerServiceInfo"), index)
    local mark = tostring(ok and text(name) or nil) .. "|" .. tostring(ok and text(kind) or nil)
    if OPEN.marks[index] ~= mark
        or OPEN.marks.count ~= whole(ask(global("GetNumTrainerServices")), 0, 100000) then
        BBB:LevelingTrainerServices(true)
        OPEN.marks[index] = mark
    end
    return OPEN.at[index]
end

--- `skill, fee, at, fresh`, or nil, also for a gated recipe. `at` is the last visit to that
--- profession's trainer; where `fresh` is false, only an earlier visit listed the recipe.
function BBB:LevelingTrainerFact(spellId)
    local spell = whole(tonumber(spellId), 1, SPELL_MAX)
    local store = BBB.LevelingStore(false)
    local trainer = part(store, "trainer")
    if spell == nil or trainer == nil then return nil end
    local lines = {}
    for key in pairs(trainer) do
        local id = lineKey(key)
        if id ~= nil then lines[#lines + 1] = id end
    end
    table.sort(lines)
    for _, lineId in ipairs(lines) do
        local parsed = parseTrainer(trainer[lineId])
        local entry = parsed and parsed.bySpell[spell] or nil
        if entry ~= nil and entry.gated then return nil end
        if entry ~= nil then
            local visit = parseVisit((part(store, "visit") or {})[lineId])
            return entry.skill, entry.fee, visit and visit.at or nil, entry.fresh
        end
    end
    return nil
end

--- `at, skillThen, full, top`, or nil. `full` says whether the window listed every service, `top`
--- is the highest skill it listed a recipe at. A recipe missing from the list proves nothing
--- without `full`, or above `top`.
function BBB:LevelingTrainerVisit(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local store = id and BBB.LevelingStore(false) or nil
    local visit = part(store, "visit")
    local parsed = visit and parseVisit(visit[id]) or nil
    if parsed == nil then return nil end
    local list = parseTrainer((part(store, "trainer") or {})[id])
    return parsed.at, parsed.skill, parsed.full, list and list.top or nil
end

-- ── The rank a trainer trains ───────────────────────────────────────────────
--
-- Per profession, `rank:fee:level:at` entries, rank 1 (Apprentice) to 4 (Artisan). `level` is the
-- character level asked; 0 means none, or not said.

function RANK.parse(value)
    if type(value) ~= "string" or value == "" or #value > RANK.MAX * 32 then return nil end
    local out = {}
    for token in (value .. ","):gmatch("([^,]*),") do
        local rank, fee, level, at = token:match("^(%d):(%d+):(%d+):(%d+)$")
        rank = whole(tonumber(rank), 1, RANK.MAX)
        fee = whole(tonumber(fee), 0, FEE_MAX)
        level = whole(tonumber(level), 0, SKILL_MAX)
        at = whole(tonumber(at), 1, EPOCH_MAX)
        if rank == nil or fee == nil or level == nil or at == nil or out[rank] ~= nil then return nil end
        out[rank] = { fee = fee, level = level, at = at }
    end
    return out
end

function RANK.text(entries)
    local parts = {}
    for rank = 1, RANK.MAX do
        local e = entries[rank]
        if e ~= nil then
            parts[#parts + 1] = cell(rank) .. ":" .. cell(e.fee) .. ":" .. cell(e.level) .. ":" .. cell(e.at)
        end
    end
    return table.concat(parts, ",")
end

-- The newest reading, for the cap.
function RANK.age(value)
    local newest = 0
    for _, e in pairs(RANK.parse(value) or {}) do
        if e.at > newest then newest = e.at end
    end
    return newest
end

-- Returns the professions whose ranks changed.
function RANK.read()
    local count = whole(ask(global("GetNumTrainerServices")), 0, 100000)
    local tipOf = api("C_TooltipInfo", "GetTrainerService")
    local costOf = global("GetTrainerServiceCost")
    local levelOf = global("GetTrainerServiceLevelReq")
    local rankOf = BBB.LevelingBookRankOf
    if count == nil or tipOf == nil or costOf == nil or not callable(rankOf) then return {} end
    local now = serverNow()
    if now == nil then return {} end
    local seen, order = {}, {}
    for index = 1, math.min(count, MAX_SERVICES) do
        local id = serviceSpell(tipOf, index)
        local okRank, lineId, rank = false, nil, nil
        if id ~= nil then okRank, lineId, rank = pcall(rankOf, BBB, id) end
        lineId = okRank and whole(lineId, 1, LINE_MAX) or nil
        rank = okRank and whole(rank, 1, RANK.MAX) or nil
        local okCost, fee = false, nil
        if rank ~= nil then okCost, fee = pcall(costOf, index) end
        fee = okCost and whole(fee, 0, FEE_MAX) or nil
        if lineId ~= nil and fee ~= nil then
            local level = 0
            if levelOf then
                local okLevel, asked = pcall(levelOf, index)
                level = okLevel and whole(asked, 0, SKILL_MAX) or 0
            end
            if seen[lineId] == nil then
                seen[lineId] = {}
                order[#order + 1] = lineId
            end
            seen[lineId][rank] = { fee = fee, level = level, at = now }
        end
    end
    if #order == 0 then return {} end
    local store = BBB.LevelingStore(true)
    if store == nil or (store.rank ~= nil and type(store.rank) ~= "table") then return {} end
    store.rank = store.rank or {}
    local map, moved = store.rank, {}
    for _, lineId in ipairs(order) do
        local stored = map[lineId]
        local entries = stored == nil and {} or RANK.parse(stored)
        if entries ~= nil then
            for rank, e in pairs(seen[lineId]) do entries[rank] = e end
            local packed = RANK.text(entries)
            if packed ~= stored then
                map[lineId] = packed
                moved[#moved + 1] = lineId
            end
        end
    end
    -- Past the cap the profession read longest ago goes.
    local limit = maxLines()
    while true do
        local held, victim, victimAge = 0, nil, nil
        for key, value in pairs(map) do
            local id = lineKey(key)
            if id ~= nil and RANK.parse(value) ~= nil then
                held = held + 1
                local age = RANK.age(value)
                if victim == nil or age < victimAge or (age == victimAge and id < victim) then
                    victim, victimAge = id, age
                end
            end
        end
        if held <= limit or victim == nil then break end
        map[victim] = nil
    end
    return moved
end

--- `fee, level, at` for rank 1 (Apprentice) to 4 (Artisan), or nil. `level` is nil where the
--- trainer asked for none or the client did not say.
function BBB:LevelingRankFact(lineId, rank)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    rank = whole(tonumber(rank), 1, RANK.MAX)
    local map = id and rank and part(BBB.LevelingStore(false), "rank") or nil
    local entries = map and RANK.parse(map[id]) or nil
    local e = entries and entries[rank] or nil
    if e == nil then return nil end
    return e.fee, e.level > 0 and e.level or nil, e.at
end

--- The skill the rank past `ceiling` asks for, as the trainers this character met listed it, the highest
--- where two differ; nil where none did.
function BBB:LevelingRankSkill(lineId, ceiling)
    local line, top = whole(tonumber(lineId), 1, LINE_MAX), whole(tonumber(ceiling), 1, SKILL_MAX)
    local found = nil
    if line == nil or top == nil then return nil end
    PLACE.each(BBB.LevelingStore(false), function(_, parsed)
        for _, asks in ipairs(parsed.line == line and parsed.ranks or {}) do
            if asks > top - PLACE.RANK_STEP and asks <= top and asks > (found or 0) then found = asks end
        end
    end)
    return found
end

-- ── What a merchant asks in Merchant's Favor for a recipe item ──────────────
-- Per recipe item the book names, what a merchant's own window last showed it selling for
-- in Merchant's Favor alone: `count:sold:at` (the tokens, 1 where the window offered it to
-- this character and 0 where it would not, and when it was read). A row that also costs
-- gold or anything else is not recorded, and one sold out drops what was kept of it, as a gold
-- price does. A cache: past FAVOR.MAX items the oldest reading goes.

local FAVOR = { CURRENCY = 3402, MAX = LEVELING_FAVOR_MAX, ROWS = 300, COUNT_MAX = 999999 }

function FAVOR.parse(value)
    if type(value) ~= "string" or #value > 32 then return nil end
    local n, sold, at = value:match("^(%d+):([01]):(%d+)$")
    n, at = whole(tonumber(n), 1, FAVOR.COUNT_MAX), whole(tonumber(at), 1, EPOCH_MAX)
    if n == nil or at == nil then return nil end
    return { count = n, sold = sold == "1", at = at }
end

function FAVOR.itemAt(index)
    local id = whole(ask(global("GetMerchantItemID"), index), 1, ITEM_MAX)
    if id ~= nil then return id end
    local link = text(ask(global("GetMerchantItemLink"), index))
    return link and whole(tonumber(link:match("item:(%d+)")), 1, ITEM_MAX) or nil
end

function FAVOR.name()
    local read = api("C_CurrencyInfo", "GetCurrencyInfo")
    local ok, info = false, nil
    if read then ok, info = pcall(read, FAVOR.CURRENCY) end
    info = ok and readable(info) or nil
    return type(info) == "table" and text(info.name) or nil
end

-- What a merchant row costs in Merchant's Favor alone, whether the window offers it to this
-- character and how many he holds (BBB.HeldByMerchant): `count, sold, held`, or nil for any other
-- row. A price the client does not answer plainly is no free row, and an offer it does not answer
-- plainly is none.
function FAVOR.costAt(index, costsOf, costOf)
    local price, extended, sold, left
    local info = api("C_MerchantFrame", "GetItemInfo")
    if info then
        local ok, row = pcall(info, index)
        row = ok and readable(row) or nil
        if type(row) ~= "table" then return nil end
        price, extended, sold = finite(row.price), readable(row.hasExtendedCost), readable(row.isPurchasable)
        left = row.numAvailable
    else
        local read = global("GetMerchantItemInfo")
        if read == nil then return nil end
        local ok, _, _, gold, _, available, purchasable, _, cost = pcall(read, index)
        if not ok then return nil end
        price, extended, sold, left = finite(gold), readable(cost), readable(purchasable), available
    end
    if extended ~= true or price ~= 0 then return nil end
    local okCount, kinds = pcall(costsOf, index)
    if not okCount or whole(kinds, 0, 100) ~= 1 then return nil end
    local okCost, _, value, link, name = pcall(costOf, index, 1)
    if not okCost then return nil end
    value = whole(value, 1, FAVOR.COUNT_MAX)
    link, name = text(link), text(name)
    local currency = link and whole(tonumber(link:match("currency:(%d+)")), 1, 1000000) or nil
    local favor = currency == FAVOR.CURRENCY
        or (currency == nil and name ~= nil and name == FAVOR.name())
    if value == nil or not favor then return nil end
    return value, sold == true, ask(BBB.HeldByMerchant, left)
end

-- Returns how many items were read.
function FAVOR.read()
    local costsOf = global("GetMerchantItemCostInfo")
    local costOf = global("GetMerchantItemCostItem")
    local teaches = BBB.LevelingBookRecipeOfItem
    local count = whole(ask(global("GetMerchantNumItems")), 0, 100000)
    if costsOf == nil or costOf == nil or not callable(teaches) or count == nil or count == 0 then
        return 0
    end
    local now = serverNow()
    if now == nil then return 0 end
    local found, order, rows = {}, {}, {}
    for index = 1, math.min(count, FAVOR.ROWS) do
        local item = FAVOR.itemAt(index)
        local okBook, lineId = false, nil
        if item ~= nil and found[item] == nil then okBook, lineId = pcall(teaches, BBB, item) end
        if okBook and lineId ~= nil then
            local n, sold, held = FAVOR.costAt(index, costsOf, costOf)
            if n ~= nil then
                found[item] = held ~= 0 and cell(n) .. ":" .. (sold and "1" or "0") .. ":" .. cell(now)
                order[#order + 1] = item
                rows[#rows + 1] = { item, favor = n, held = held, refused = not sold }
            end
        end
    end
    if #order == 0 then return 0 end
    ask(BBB.SellerMet, BBB, rows)
    local store = BBB.LevelingStore(true)
    if store == nil or (store.favor ~= nil and type(store.favor) ~= "table") then return 0 end
    store.favor = store.favor or {}
    local map, moved = store.favor, 0
    for _, item in ipairs(order) do
        local was, fresh = FAVOR.parse(map[item]) or {}, FAVOR.parse(found[item]) or {}
        if was.count ~= fresh.count or was.sold ~= fresh.sold then moved = moved + 1 end
        map[item] = found[item] or nil
    end
    local held = 0
    for key, value in pairs(map) do
        if whole(key, 1, ITEM_MAX) ~= nil and FAVOR.parse(value) ~= nil then held = held + 1 end
    end
    while held > FAVOR.MAX do
        local victim, victimAt = nil, nil
        for key, value in pairs(map) do
            local e = whole(key, 1, ITEM_MAX) ~= nil and FAVOR.parse(value) or nil
            if e ~= nil and (victim == nil or e.at < victimAt or (e.at == victimAt and key < victim)) then
                victim, victimAt = key, e.at
            end
        end
        if victim == nil then break end
        map[victim] = nil
        held = held - 1
    end
    if moved > 0 then announce("merchant", nil) end
    return #order
end

--- What a merchant last asked this character in Merchant's Favor for a recipe item:
--- `count, sold, at` (the tokens, whether the window offered it to this character, and
--- when it was read); where none showed it to this one, what one who had it asked another of the
--- player's characters, `sold` nil, since what he offers one is no word on another; else nil.
function BBB:LevelingFavorFact(itemId)
    local id = whole(tonumber(itemId), 1, ITEM_MAX)
    if id == nil then return nil end
    local map = part(BBB.LevelingStore(false), "favor")
    local e = map and FAVOR.parse(map[id]) or nil
    if e ~= nil then return e.count, e.sold, e.at end
    for _, seller in ipairs(ask(BBB.SellersMet, BBB, id) or {}) do
        local _, favor, _, gone = BBB.SellerOffer(seller, id)
        if favor ~= nil and not gone then return favor, nil, seller.at end
    end
    return nil
end

-- ── The held route ──────────────────────────────────────────────────────────

--- The text Leveling.lua wrote, unread here.
function BBB:LevelingHeld(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local held = id and part(BBB.LevelingStore(false), "held") or nil
    local value = held and held[id] or nil
    if type(value) ~= "string" or #value > maxHeldBytes() then return nil end
    return value
end

--- Nil clears it. Returns whether it was written.
function BBB:LevelingSetHeld(lineId, value)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    if id == nil then return false end
    if value == nil then
        local held = part(BBB.LevelingStore(false), "held")
        if held ~= nil and (held[id] == nil or type(held[id]) == "string") then held[id] = nil end
        return true
    end
    if type(value) ~= "string" or value == "" or #value > maxHeldBytes() then return false end
    local store = BBB.LevelingStore(true)
    local held = part(store, "held")
    if held == nil then return false end
    if held[id] ~= nil and type(held[id]) ~= "string" then return false end
    held[id] = value
    local limit = maxHeldBytes()
    evictLines(store, held, function(v) return type(v) == "string" and #v <= limit end, id)
    return true
end

-- ── What the held route was worked out on ───────────────────────────────────
--
-- Per profession, the recipes on the held route that no trainer had shown when it was last solved:
-- their skill was a guess and their fee left out. A leading `!` means the page still has to say
-- that a trainer's fees changed the route. No entry means not known, which is not the same as
-- empty.
local LEVELING_GUESSES_MAX = 100

local GUESS = {}

-- The spells as a set, and whether that message is still owed.
function GUESS.parse(value)
    if type(value) ~= "string" or #value > LEVELING_GUESSES_MAX * 8 then return nil end
    local owed, list = value:match("^(!?)(.*)$")
    local _, set = PLACE.list(list, 1, SPELL_MAX, LEVELING_GUESSES_MAX)
    if set == nil then return nil end
    return set, owed == "!"
end

--- The guessed recipes as a set (empty for none), and whether the page still owes that message; nil
--- where nothing is known.
function BBB:LevelingGuesses(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local map = id and part(BBB.LevelingStore(false), "guesses") or nil
    if map == nil then return nil end
    return GUESS.parse(map[id])
end

--- Nil, or a list past the cap, clears the entry and returns false.
function BBB:LevelingSetGuesses(lineId, spells, owed)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local keep = type(spells) == "table" and #spells <= LEVELING_GUESSES_MAX
    local store = id and BBB.LevelingStore(keep) or nil
    if store == nil or (store.guesses ~= nil and type(store.guesses) ~= "table") then return false end
    if not keep then
        if store.guesses ~= nil then store.guesses[id] = nil end
        return false
    end
    local parts = {}
    for i, spell in ipairs(spells) do parts[i] = spell end
    table.sort(parts)
    for i, spell in ipairs(parts) do parts[i] = cell(spell) end
    local entry = (owed == true and "!" or "") .. table.concat(parts, ",")
    store.guesses = store.guesses or {}
    local was = store.guesses[id]
    if was == entry then return true end
    if was ~= nil and type(was) ~= "string" then return false end
    store.guesses[id] = entry
    evictLines(store, store.guesses, function(v) return GUESS.parse(v) ~= nil end, id)
    return true
end

-- ── The target ──────────────────────────────────────────────────────────────
--
-- The skill the player chose to stop at. It is the player's choice, so it is never dropped: past
-- the cap a new one is refused.

function BBB:LevelingTarget(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local map = id and part(BBB.LevelingStore(false), "target") or nil
    return whole(map and map[id] or nil, 1, SKILL_MAX)
end

--- Nil clears it. Returns whether it was written.
function BBB:LevelingSetTarget(lineId, value)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    if id == nil or bookLine(id) == nil then return false end
    if value == nil then
        local map = part(BBB.LevelingStore(false), "target")
        if map ~= nil and type(map[id]) ~= "table" then map[id] = nil end
        return true
    end
    value = whole(value, 1, SKILL_MAX)
    if value == nil then return false end
    local store = BBB.LevelingStore(true)
    local map = part(store, "target")
    if map == nil or type(map[id]) == "table" then return false end
    if map[id] == nil then
        local count = 0
        for key, held in pairs(map) do
            if lineKey(key) ~= nil and whole(held, 1, SKILL_MAX) ~= nil then count = count + 1 end
        end
        if count >= maxLines() then return false end
    end
    map[id] = value
    return true
end

-- ── The price basis ─────────────────────────────────────────────────────────
--
-- Market value for every item unless the player chose min buyout, and single items may differ. An
-- item set to the same as the rest keeps its own setting for when the rest changes.

local BASIS_WORDS = { market = true, buyout = true }

-- The setting for all items, the single items' own, and whether this file may write it. A shape it
-- does not know reads as the default and is never written over.
local function basisOf(store)
    local value = store ~= nil and store.basis or nil
    if value == nil then return "market", {}, true end
    if type(value) ~= "table" or (value.all ~= nil and value.all ~= "buyout")
        or (value.items ~= nil and type(value.items) ~= "table") then
        return "market", {}, false
    end
    local items = {}
    for key, word in pairs(value.items or {}) do
        local id = whole(key, 1, ITEM_MAX)
        if id ~= nil and type(word) == "string" and BASIS_WORDS[word] then items[id] = word end
    end
    return value.all or "market", items, true
end

-- The default stores nothing.
local function tidyBasis(store)
    local value = store.basis
    if value.items ~= nil and next(value.items) == nil then value.items = nil end
    if value.all == nil and value.items == nil then store.basis = nil end
end

--- The setting for all items, how many items differ from it, and a copy of the single items' own
--- settings.
function BBB:LevelingBasis()
    local all, items = basisOf(BBB.LevelingStore(false))
    local out, count = {}, 0
    for id, word in pairs(items) do
        out[id] = word
        if word ~= all then count = count + 1 end
    end
    return all, count, out
end

--- Set all items to `all` and drop single items' settings: every one, or only those in the set
--- `only`. Returns whether it was written.
function BBB:LevelingSetBasis(all, only)
    if type(all) ~= "string" or not BASIS_WORDS[all] then return false end
    if only ~= nil and type(only) ~= "table" then return false end
    local store = BBB.LevelingStore(all ~= "market")
    if store == nil then return all == "market" end
    local _, _, writable = basisOf(store)
    if not writable then return false end
    local value = store.basis
    if only == nil or value == nil then
        store.basis = all ~= "market" and { all = all } or nil
        return true
    end
    for key in pairs(value.items or {}) do
        local id = whole(key, 1, ITEM_MAX)
        if id ~= nil and only[id] then value.items[key] = nil end
    end
    value.all = all ~= "market" and all or nil
    tidyBasis(store)
    return true
end

function BBB:LevelingItemBasis(itemId)
    local all, items = basisOf(BBB.LevelingStore(false))
    local id = whole(tonumber(itemId), 1, ITEM_MAX)
    return id ~= nil and items[id] or all
end

--- Choosing what all items use drops the item's own setting. Returns true, false, or `nil, "cap",
--- sentence` when too many items differ.
function BBB:LevelingSetItemBasis(itemId, basis)
    local id = whole(tonumber(itemId), 1, ITEM_MAX)
    if id == nil or type(basis) ~= "string" or not BASIS_WORDS[basis] then return false end
    local store = BBB.LevelingStore(false)
    local all, items, writable = basisOf(store)
    if not writable then return false end
    if basis == all then
        if items[id] ~= nil then
            store.basis.items[id] = nil
            tidyBasis(store)
        end
        return true
    end
    if items[id] == basis then return true end
    -- At the cap, an item set to the same as the rest changes no price, so it makes room.
    local idle = nil
    if items[id] == nil then
        local count = 0
        for key, word in pairs(items) do
            count = count + 1
            if word == all and (idle == nil or key < idle) then idle = key end
        end
        if count < LEVELING_BASIS_MAX_ITEMS then
            idle = nil
        elseif idle == nil then
            return nil, "cap", BBB.FormatLabel("CRAFT_LEVEL_BASIS_CAP",
                "Only %d materials can be changed. Change one back first.", LEVELING_BASIS_MAX_ITEMS)
        end
    end
    store = BBB.LevelingStore(true)
    if store == nil then return false end
    local value = store.basis or {}
    store.basis = value
    value.items = value.items or {}
    if idle ~= nil then value.items[idle] = nil end
    value.items[id] = basis
    return true
end

-- ── The route's options ─────────────────────────────────────────────────────
--
-- Per profession, `key=value` parts joined by `;`: recipes left out (`out`), items bought
-- ready-made (`buy`) and the options other files register. Only values that differ from the default
-- are stored. These are the player's choices, so a write past the limit is refused; an unknown key
-- reads as its default and goes at the next write.

local ROUTE_OPTIONS_BYTES = 640

local OPTIONS = {
    specs = {
        out = { kind = "ids", max = 40, high = SPELL_MAX, solves = true },
        buy = { kind = "ids", max = 20, high = ITEM_MAX, solves = true },
    },
    KINDS = { flag = true, count = true, word = true },
    parsed = {}, parsedCount = 0,
    -- Shared and never written.
    NONE = {},
}

function OPTIONS.read(spec, raw)
    if spec.kind == "ids" then
        local list, set = {}, {}
        for token in (raw .. "."):gmatch("([^.]*)%.") do
            local id = token:match("^%d+$") and whole(tonumber(token), 1, spec.high) or nil
            if id == nil or set[id] or #list >= spec.max then return nil end
            list[#list + 1], set[id] = id, true
        end
        return { list = list, set = set }
    elseif spec.kind == "flag" then
        if raw == "1" then return true elseif raw == "0" then return false end
        return nil
    elseif spec.kind == "count" then
        return raw:match("^%d+$") and whole(tonumber(raw), spec.min, spec.max) or nil
    end
    if raw:match("^[%w_]+$") and spec.words[raw] then return raw end
    return nil
end

function OPTIONS.valid(spec, value)
    if spec.kind == "flag" then return type(value) == "boolean" end
    if spec.kind == "count" then return whole(value, spec.min, spec.max) ~= nil end
    return type(value) == "string" and value:match("^[%w_]+$") ~= nil and spec.words[value] == true
end

function OPTIONS.isDefault(spec, value)
    if spec.kind == "ids" then return #value.list == 0 end
    return value == spec.default
end

function OPTIONS.encode(spec, value)
    if spec.kind == "ids" then
        local parts = {}
        for i, id in ipairs(value.list) do parts[i] = cell(id) end
        return table.concat(parts, ".")
    elseif spec.kind == "flag" then
        return value and "1" or "0"
    elseif spec.kind == "count" then
        return cell(value)
    end
    return value
end

-- Shared: read it, never change it.
function OPTIONS.parse(stored)
    if type(stored) ~= "string" or stored == "" or #stored > ROUTE_OPTIONS_BYTES then
        return OPTIONS.NONE
    end
    local cached = OPTIONS.parsed[stored]
    if cached ~= nil then return cached end
    if OPTIONS.parsedCount >= LINES_CEILING * 2 then OPTIONS.parsed, OPTIONS.parsedCount = {}, 0 end
    local out, seen = {}, {}
    for piece in stored:gmatch("[^;]+") do
        local key, raw = piece:match("^([a-z][%w]*)=(.+)$")
        local spec = key and OPTIONS.specs[key] or nil
        -- This file never writes a key twice, so the first one counts.
        if spec ~= nil and not seen[key] then
            seen[key] = true
            out[key] = OPTIONS.read(spec, raw)
        end
    end
    OPTIONS.parsed[stored] = out
    OPTIONS.parsedCount = OPTIONS.parsedCount + 1
    return out
end

-- The second result is false for a shape this file does not know, which is never written over.
function OPTIONS.mapOf(store)
    local map = store ~= nil and store.options or nil
    if map == nil then return nil, true end
    if type(map) ~= "table" then return nil, false end
    return map, true
end

-- The stored values by key, without defaults, and the profession's id.
function OPTIONS.valuesOf(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local map = id and OPTIONS.mapOf(BBB.LevelingStore(false)) or nil
    return OPTIONS.parse(map and map[id] or nil), id
end

function OPTIONS.text(values)
    local keys = {}
    for key, value in pairs(values) do
        local spec = OPTIONS.specs[key]
        if spec ~= nil and not OPTIONS.isDefault(spec, value) then keys[#keys + 1] = key end
    end
    table.sort(keys)
    for i, key in ipairs(keys) do keys[i] = key .. "=" .. OPTIONS.encode(OPTIONS.specs[key], values[key]) end
    return table.concat(keys, ";")
end

-- `value` must be valid already. Returns true, false where it cannot be stored, or `nil, "full"`
-- past the byte limit.
function OPTIONS.write(lineId, key, value)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    if id == nil or bookLine(id) == nil then return false end
    local store = BBB.LevelingStore(false)
    local map, writable = OPTIONS.mapOf(store)
    if not writable or (map ~= nil and map[id] ~= nil and type(map[id]) ~= "string") then
        return false
    end
    local before = map and map[id] or nil
    local values = {}
    for k, v in pairs(OPTIONS.parse(before)) do values[k] = v end
    values[key] = value
    local written = OPTIONS.text(values)
    if written == (before or "") then return true end
    if #written > ROUTE_OPTIONS_BYTES then return nil, "full" end
    if written == "" then
        map[id] = nil
        if next(map) == nil then store.options = nil end
    else
        if before == nil then
            local count = 0
            for k, v in pairs(map or {}) do
                if lineKey(k) ~= nil and type(v) == "string" then count = count + 1 end
            end
            if count >= maxLines() then return false end
        end
        store = BBB.LevelingStore(true)
        if store == nil then return false end
        store.options = store.options or {}
        store.options[id] = written
    end
    announce("options", id)
    return true
end

-- A copy, in the order they were added.
function OPTIONS.ids(lineId, key)
    local value = OPTIONS.valuesOf(lineId)[key]
    local out = {}
    for i, id in ipairs(value and value.list or {}) do out[i] = id end
    return out
end

-- A nil `id` with `on` false empties the set.
function OPTIONS.setId(lineId, key, id, on)
    local spec = OPTIONS.specs[key]
    local current = OPTIONS.valuesOf(lineId)[key] or { list = {}, set = {} }
    local list = {}
    if id == nil and on == false then return OPTIONS.write(lineId, key, { list = list, set = {} }) end
    id = whole(id, 1, spec.high)
    if id == nil or type(on) ~= "boolean" then return false end
    if (current.set[id] == true) == on then return true end
    -- Drop left-out recipes the game no longer has, so they take no place under the cap.
    local book = key == "out" and bookLine(whole(tonumber(lineId), 1, LINE_MAX)) or nil
    local bySpell = book ~= nil and type(book.bySpell) == "table" and book.bySpell or nil
    for _, held in ipairs(current.list) do
        if held ~= id and (bySpell == nil or bySpell[held] ~= nil) then list[#list + 1] = held end
    end
    if on then
        if #list >= spec.max and key == "out" then
            return nil, "cap", BBB.FormatLabel("CRAFT_LEVEL_STRUCK_CAP",
                "At most %d recipes can be left out.", spec.max)
        elseif #list >= spec.max then
            return nil, "cap", BBB.FormatLabel("CRAFT_LEVEL_BUY_READY_CAP",
                "At most %d items can be bought ready-made.", spec.max)
        end
        list[#list + 1] = id
    end
    local set = {}
    for _, held in ipairs(list) do set[held] = true end
    return OPTIONS.write(lineId, key, { list = list, set = set })
end

--- `spec.kind` is "flag", "count" (from `spec.min` to `spec.max`) or "word" (one of the set
--- `spec.words`). Set `spec.solves` when the option changes which route is best, or the old route
--- stays. Returns whether it was accepted.
function BBB:LevelingRegisterRouteOption(key, spec)
    if type(key) ~= "string" or #key > 12 or not key:match("^[a-z][%w]*$")
        or type(spec) ~= "table" or not OPTIONS.KINDS[spec.kind] then
        return false
    end
    local held = OPTIONS.specs[key]
    if held ~= nil and held.kind == "ids" then return false end
    local entry = { kind = spec.kind, default = spec.default, solves = spec.solves == true,
        min = whole(spec.min, 0, 2 ^ 31), max = whole(spec.max, 0, 2 ^ 31), words = {} }
    if spec.kind == "count" and (entry.min == nil or entry.max == nil or entry.min > entry.max) then
        return false
    end
    if spec.kind == "word" then
        for word, on in pairs(type(spec.words) == "table" and spec.words or {}) do
            if on == true and type(word) == "string" and word:match("^[%w_]+$") then
                entry.words[word] = true
            end
        end
    end
    if not OPTIONS.valid(entry, entry.default) then return false end
    OPTIONS.specs[key] = entry
    OPTIONS.parsed, OPTIONS.parsedCount = {}, 0
    return true
end

--- The default where nothing is stored; nil for an unknown key and for the two sets, which have
--- their own calls.
function BBB:LevelingRouteOption(lineId, key)
    local spec = type(key) == "string" and OPTIONS.specs[key] or nil
    if spec == nil or spec.kind == "ids" then return nil end
    local value = OPTIONS.valuesOf(lineId)[key]
    if value == nil then return spec.default end
    return value
end

--- Returns true, false where it cannot be stored, or `nil, "full"`. Listeners hear "options" after
--- a change.
function BBB:LevelingSetRouteOption(lineId, key, value)
    local spec = type(key) == "string" and OPTIONS.specs[key] or nil
    if spec == nil or spec.kind == "ids" or not OPTIONS.valid(spec, value) then return false end
    return OPTIONS.write(lineId, key, value)
end

--- Spell ids, in the order the player left them out.
function BBB:LevelingStruck(lineId) return OPTIONS.ids(lineId, "out") end

--- A nil spell with `struck` false puts every recipe back. Returns true, false, or `nil, "cap",
--- sentence`.
function BBB:LevelingSetStruck(lineId, spellId, struck)
    return OPTIONS.setId(lineId, "out", spellId, struck)
end

--- Item ids the route buys and never makes, in the order chosen.
function BBB:LevelingBuyReady(lineId) return OPTIONS.ids(lineId, "buy") end

--- A nil item with `buy` false lets the route make all of them again. Returns what
--- `BBB:LevelingSetStruck` does.
function BBB:LevelingSetBuyReady(lineId, itemId, buy)
    return OPTIONS.setId(lineId, "buy", itemId, buy)
end

--- A short text that changes whenever an option that decides the route does; "" for all defaults. A
--- set is written as its count and a checksum.
function BBB:LevelingRouteOptionsMark(lineId)
    local values = OPTIONS.valuesOf(lineId)
    if next(values) == nil then return "" end
    local keys = {}
    for key, value in pairs(values) do
        local spec = OPTIONS.specs[key]
        if spec ~= nil and spec.solves and not OPTIONS.isDefault(spec, value) then keys[#keys + 1] = key end
    end
    table.sort(keys)
    for i, key in ipairs(keys) do
        local spec, value = OPTIONS.specs[key], values[key]
        local word
        if spec.kind == "ids" then
            local ids = {}
            for j, id in ipairs(value.list) do ids[j] = id end
            table.sort(ids)
            local sum = 0
            for _, id in ipairs(ids) do sum = (sum * 31 + id) % 2147483647 end
            word = #ids .. "." .. cell(sum)
        else
            word = OPTIONS.encode(spec, value)
        end
        keys[i] = key .. "=" .. word
    end
    return table.concat(keys, "+")
end

-- ── The tally ───────────────────────────────────────────────────────────────
--
-- Counts whether each craft gave a point, to test the assumed chance. A craft counts at the skill
-- its cast began at; if the craft before is still unsettled, at that craft's skill plus its
-- outcome. An unchanged rank may be stale, so it is a miss only once a later craft succeeded or
-- `OUTCOME_SECONDS` passed. Anything unclear is dropped, never guessed.

local cast = nil      -- the craft in flight: { line, spell, recipe, skill, maxRank, boost, guid, after }
local pending = nil   -- the craft that succeeded and waits for its outcome, with doneAt
local landed = nil    -- what hears a craft's own point (the rank ceiling's line, below)

-- The game reports a point within a frame or two of the craft, and every recipe casts for seconds,
-- so a later craft's success always comes after it.
local OUTCOME_SECONDS = 5

local function frameNow()
    local now = ask(global("GetTime"))
    if type(now) == "number" and now == now then return now end
    return nil
end

local function chanceAt(skill, recipe)
    local solver = BBB.LevelingSolver
    local chance = type(solver) == "table" and solver.chance or nil
    if not callable(chance) then return nil end
    local yellow = whole(recipe.yellow, 0, SKILL_MAX)
    local grey = whole(recipe.grey, 0, SKILL_MAX)
    if yellow == nil or grey == nil then return nil end
    local ok, p = pcall(chance, skill, yellow, grey, 0)
    p = ok and finite(p) or nil
    if p == nil or p < 0 or p > 1 then return nil end
    return p
end

local function record(trial, gain, p)
    local store = BBB.LevelingStore(true)
    local tally = part(store, "tally")
    if tally == nil then return false end
    local key = tallyKey(trial.line, trial.boost)
    local stored = tally[key]
    local t
    if stored == nil then
        t = { crafts = 0, points = 0, expected = 0, variance = 0, misses = 0, surprises = 0 }
    else
        t = parseTally(stored)
        if t == nil or t.crafts >= CRAFTS_MAX then return false end
    end
    t.crafts = t.crafts + 1
    t.points = t.points + gain
    t.expected = t.expected + math.floor(p * 1000 + 0.5)
    t.variance = t.variance + math.floor(p * (1 - p) * 1000 + 0.5)
    if p >= 1 and gain == 0 then t.misses = t.misses + 1 end
    if p <= 0 and gain == 1 then t.surprises = t.surprises + 1 end
    tally[key] = packTally(t)
    evictTally(tally, key, trial.boost)
    announce("tally", trial.line)
    return true
end

-- `certain`: a later craft has succeeded, so any point from this one has arrived. A craft waiting
-- on this one takes its skill from the outcome, or is dropped with it.
local function settle(self, certain)
    local trial = pending
    if trial == nil then return end
    local rank = self:LevelingSkill(trial.line)
    local gain = rank ~= nil and rank - trial.skill or nil
    local now = frameNow()
    local late = trial.doneAt ~= nil and now ~= nil and now - trial.doneAt > OUTCOME_SECONDS
    if gain == 0 and not late and not certain then return end
    pending = nil
    -- A point this late may come from gathering.
    if gain ~= 0 and (gain ~= 1 or late) then gain = nil end
    local p = gain ~= nil and chanceAt(trial.skill, trial.recipe) or nil
    if p ~= nil then record(trial, gain, p) end
    if gain == 1 and landed ~= nil then pcall(landed, self, trial) end
    if cast ~= nil and cast.after == trial then
        cast.after = nil
        if gain == nil then
            cast = nil
        else
            cast.skill = trial.skill + gain
            if cast.skill >= cast.maxRank then cast = nil end
        end
    end
end

local function sameCast(spell, guid)
    if cast == nil or cast.spell ~= spell then return false end
    return guid == nil or cast.guid == nil or cast.guid == guid
end

-- `fromBegin`: `TRADE_SKILL_CRAFT_BEGIN` names no cast, so it counts only while no other is
-- running.
local function onCastStart(self, spellId, guid, fromBegin)
    local spell = whole(spellId, 1, SPELL_MAX)
    if spell == nil then return end
    local recipe, lineId = bookRecipe(spell)
    if recipe == nil then return end
    guid = text(guid)
    if fromBegin and cast ~= nil then return end
    -- Both start events can report the same cast.
    if sameCast(spell, guid) then
        if cast.guid == nil then cast.guid = guid end
        return
    end
    -- The cast before this one never succeeded.
    cast = nil
    local rank, maxRank = self:LevelingSkill(lineId)
    if rank == nil or maxRank == nil or rank >= maxRank then return end
    local after = pending ~= nil and pending.line == lineId and pending or nil
    cast = { line = lineId, spell = spell, recipe = recipe, skill = rank, maxRank = maxRank,
        boost = self:LevelingBoostRank(), guid = guid, after = after }
end

local function onCastSucceeded(self, spellId, guid)
    local spell = whole(spellId, 1, SPELL_MAX)
    if spell == nil or not sameCast(spell, text(guid)) then return end
    settle(self, true)
    local trial = cast
    cast = nil
    if trial == nil or trial.after ~= nil then return end
    trial.doneAt = frameNow()
    pending = trial
    -- The point can arrive before its craft's success event.
    settle(self, false)
end

local function onCastStopped(spellId, guid)
    local spell = whole(spellId, 1, SPELL_MAX)
    if spell ~= nil and sameCast(spell, text(guid)) then cast = nil end
end

--- At the character's current Working Overtime rank when `rank` is nil. `expected` is the sum of
--- the predicted chances, `variance` the sum of p(1-p).
function BBB:LevelingTally(lineId, rank)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local tally = id and part(BBB.LevelingStore(false), "tally") or nil
    if tally == nil then return nil end
    if rank == nil then
        rank = self:LevelingBoostRank()
    else
        rank = whole(rank, 0, BOOST_MAX)
        if rank == nil then return nil end
    end
    local t = parseTally(tally[tallyKey(id, rank)])
    if t == nil then return nil end
    return { crafts = t.crafts, points = t.points, expected = t.expected / 1000,
        variance = t.variance / 1000, misses = t.misses, surprises = t.surprises, rank = rank }
end

-- ── The colour check ────────────────────────────────────────────────────────

local colours = {}     -- [lineId] = this session's last check, with every mismatch still standing
local coloursAt = {}   -- [lineId] = the window state it was made at

-- The first green skill, halfway from yellow to grey. The colour check and the route must share
-- this rule.
local function greenAt(yellow, grey)
    return math.floor((yellow + grey) / 2)
end

local function bandAgrees(skill, yellow, grey, difficulty)
    if skill >= grey then return difficulty == GREY end
    if skill < yellow then return difficulty == ORANGE end
    if skill >= greenAt(yellow, grey) then return difficulty == GREEN end
    return difficulty == YELLOW
end

function BBB:LevelingGreenAt(yellow, grey)
    return greenAt(yellow, grey)
end

local function foreignWindow(self)
    if not callable(self.CraftForeignRead) then return false end
    local ok, read = pcall(self.CraftForeignRead, self)
    return ok and read ~= nil and read ~= false
end

local function windowLine(info)
    local parent = whole(info.parentProfessionID, 1, LINE_MAX)
    if parent ~= nil and bookLine(parent) ~= nil then return parent end
    local id = whole(info.professionID, 1, LINE_MAX)
    if id ~= nil and bookLine(id) ~= nil then return id end
    if id ~= nil then
        for _, lineId in ipairs(bookLines()) do
            local line = bookLine(lineId)
            if line ~= nil and line.child == id then return lineId end
        end
    end
    return lineByName(text(info.parentProfessionName) or text(info.professionName))
end

local function openWindow()
    for _, name in ipairs({ "GetChildProfessionInfo", "GetBaseProfessionInfo" }) do
        local read = api("C_TradeSkillUI", name)
        local ok, info = false, nil
        if read then ok, info = pcall(read) end
        if ok and type(info) == "table" and whole(info.professionID, 1, LINE_MAX) then
            local lineId = windowLine(info)
            local skill = whole(info.skillLevel, 0, SKILL_MAX)
            if lineId ~= nil and skill ~= nil then return lineId, skill end
        end
    end
    return nil
end

local function checkColours(self)
    if foreignWindow(self) then return end
    if ask(api("C_TradeSkillUI", "IsDataSourceChanging")) == true then return end
    local lineId, skill = openWindow()
    local line = lineId and bookLine(lineId) or nil
    local allIds = api("C_TradeSkillUI", "GetAllRecipeIDs")
    local infoOf = api("C_TradeSkillUI", "GetRecipeInfo")
    if line == nil or allIds == nil or infoOf == nil or type(line.bySpell) ~= "table" then
        return
    end
    local ok, ids = pcall(allIds)
    if not ok or type(ids) ~= "table" then return end
    local state = cell(skill) .. ":" .. cell(#ids)
    if coloursAt[lineId] == state then return end
    local result = { checked = 0, agree = 0, greyAgree = 0, greyChecked = 0, at = serverNow() }
    local verdicts = {}   -- [spell] = whether every comparison of it agreed
    for i = 1, math.min(#ids, MAX_RECIPE_IDS) do
        local spell = whole(ids[i], 1, SPELL_MAX)
        local recipe = spell and line.bySpell[spell] or nil
        local yellow = type(recipe) == "table" and whole(recipe.yellow, 0, SKILL_MAX) or nil
        local grey = type(recipe) == "table" and whole(recipe.grey, 0, SKILL_MAX) or nil
        if yellow ~= nil and grey ~= nil then
            local okInfo, info = pcall(infoOf, spell)
            if okInfo and type(info) == "table" and readable(info.learned) == true then
                local difficulty = whole(info.relativeDifficulty, 0, 3)
                if difficulty ~= nil then
                    result.checked = result.checked + 1
                    local agrees = bandAgrees(skill, yellow, grey, difficulty)
                    if agrees then result.agree = result.agree + 1 end
                    verdicts[spell] = agrees
                end
                local trivial = finite(info.maxTrivialLevel)
                if trivial ~= nil and trivial > 0 then
                    result.greyChecked = result.greyChecked + 1
                    local agrees = trivial == grey
                    if agrees then result.greyAgree = result.greyAgree + 1 end
                    verdicts[spell] = agrees and verdicts[spell] ~= false
                end
            end
        end
    end
    -- The same window may give its colours later.
    if result.checked == 0 and result.greyChecked == 0 then return end
    coloursAt[lineId] = state
    -- A mismatch stands for the session, until a later check of that recipe agrees.
    local mismatched = {}
    for spell in pairs(colours[lineId] and colours[lineId].mismatched or {}) do
        mismatched[spell] = true
    end
    for spell, agrees in pairs(verdicts) do mismatched[spell] = (not agrees) or nil end
    result.mismatched = mismatched
    colours[lineId] = result
    announce("colour", lineId)
end

--- The last check of this session, or nil. The counts are that check's alone; `mismatched` holds
--- every recipe whose latest check disagreed.
function BBB:LevelingColourCheck(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local result = id and colours[id] or nil
    if result == nil then return nil end
    local mismatched = {}
    for spell in pairs(result.mismatched) do mismatched[spell] = true end
    return { checked = result.checked, agree = result.agree, mismatched = mismatched,
        greyAgree = result.greyAgree, greyChecked = result.greyChecked, at = result.at }
end

-- ── The stop at the step's end ──────────────────────────────────────────────
--
-- It only ever stops the batch the Leveling page's Craft press started, once the skill reaches that
-- batch's target. One batch at a time, in memory.
local STOP = { watch = nil, said = nil, n = 0 }

--- `at` is the skill to stop at; `why` is "step", "rank" or "end".
function BBB:LevelingWatchBatch(lineId, at, why, serial, spellId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local skill = whole(at, 1, SKILL_MAX)
    if id == nil or skill == nil or whole(serial, 1, EPOCH_MAX) == nil then return false end
    if BBB.LEVELING_CRAFT_STOP_ENABLED == false then return false end
    STOP.watch = { line = id, at = skill, why = why, serial = serial,
        spell = whole(spellId, 1, SPELL_MAX) }
    return true
end

-- The player cast something else, so the running batch may no longer be the one the press started.
function STOP.other(spellId)
    local w = STOP.watch
    if w ~= nil and (w.spell == nil or whole(spellId, 1, SPELL_MAX) ~= w.spell) then STOP.watch = nil end
end

--- `n` counts the stops of this session.
function BBB:LevelingBatchStopped()
    return STOP.said
end

-- A refused stop is remembered for one client build, because a new build may allow it.
function STOP.build()
    local info = global("GetBuildInfo")
    if info == nil then return 0 end
    local ok, _, build = pcall(info)
    return ok and whole(tonumber(readable(build)), 1, LEVELING_BUILD_MAX) or 0
end

--- Remembered across a reload. Returns whether it was stored.
function BBB:LevelingNoteStopRefused()
    local store = BBB.LevelingStore(true)
    if store == nil then return false end
    store.stopRefused = STOP.build()
    return true
end

--- Whether the game refused the stop on this client build, and the build that was stored.
function BBB:LevelingStopRefused()
    local store = BBB.LevelingStore(false)
    local kept = store ~= nil and whole(store.stopRefused, 0, LEVELING_BUILD_MAX) or nil
    return kept ~= nil and kept == STOP.build(), kept
end

local function checkStop(self)
    local w = STOP.watch
    if w == nil then return end
    if BBB.LEVELING_CRAFT_STOP_ENABLED == false or ask(self.CraftBatchOutcome, self, w.serial) ~= nil then
        STOP.watch = nil
        return
    end
    local rank = self:LevelingSkill(w.line)
    if rank == nil or rank < w.at then return end
    STOP.watch = nil
    local okStop, stopped, why = false, nil, nil
    if callable(self.CraftStopBatch) then okStop, stopped, why = pcall(self.CraftStopBatch, self, w.serial, w.spell) end
    if okStop and stopped == true then
        STOP.n = STOP.n + 1
        STOP.said = { line = w.line, at = w.at, why = w.why, n = STOP.n }
        announce("stopped", w.line)
    elseif okStop and why == "client_refused" then
        self:LevelingNoteStopRefused()
    end
end

-- ── What the Craft press put on the craft queue ─────────────────────────────
--
-- `key|line:to:added:after`: `to` is the skill the step ends at, `added` the press's crafts still
-- on the row, `after` the count the row should show. What is left goes off the queue once the step
-- is done. A row whose count is not `after` was changed by the player and is left alone.
local QUEUED = {}

function QUEUED.parse(value)
    if type(value) ~= "string" or #value > 64 then return nil end
    local key, line, to, added, after = value:match("^([si]:%d+)|(%d+):(%d+):(%d+):(%d+)$")
    if key == nil then return nil end
    line, to = whole(tonumber(line), 1, LINE_MAX), whole(tonumber(to), 1, SKILL_MAX)
    added, after = whole(tonumber(added), 1, CRAFTS_MAX), whole(tonumber(after), 1, CRAFTS_MAX)
    if line == nil or to == nil or added == nil or after == nil or added > after then return nil end
    return { key = key, line = line, to = to, added = added, after = after }
end

function QUEUED.text(m)
    return ("%s|%s:%s:%s:%s"):format(m.key, cell(m.line), cell(m.to), cell(m.added), cell(m.after))
end

function QUEUED.list(create)
    local store = BBB.LevelingStore(create)
    if store == nil then return nil end
    if store.queued == nil and create then store.queued = {} end
    return type(store.queued) == "table" and store.queued or nil
end

-- The press's own crafts are counted down first. The website's task crafts do not come here.
function QUEUED.counted(spellId)
    local list = QUEUED.list(false)
    local spell = list ~= nil and #list > 0 and whole(spellId, 1, SPELL_MAX) or nil
    if spell == nil then return end
    local key = "s:" .. cell(spell)
    for i = #list, 1, -1 do
        local m = QUEUED.parse(list[i])
        if m ~= nil and m.key == key then
            m.added, m.after = m.added - 1, m.after - 1
            if m.added < 1 then table.remove(list, i) else list[i] = QUEUED.text(m) end
        end
    end
end

--- Remember that the Craft press added `added` crafts, which left the row at `after`. Returns
--- whether it was kept.
function BBB:LevelingMarkQueued(lineId, key, to, added, after)
    local m = { key = key, line = whole(tonumber(lineId), 1, LINE_MAX), to = whole(tonumber(to), 1, SKILL_MAX),
        added = whole(tonumber(added), 1, CRAFTS_MAX), after = whole(tonumber(after), 1, CRAFTS_MAX) }
    if m.line == nil or m.to == nil or m.added == nil or m.after == nil or m.added > m.after
        or type(key) ~= "string" or not key:match("^[si]:%d+$") then
        return false
    end
    local list = QUEUED.list(true)
    if list == nil then return false end
    for i = #list, 1, -1 do
        local held = QUEUED.parse(list[i])
        if held == nil or held.key == key then
            -- Earlier crafts still count as the press's own if the player has not changed the row
            -- since.
            if held ~= nil and held.after == m.after - m.added then
                m.added = math.min(m.after, m.added + held.added)
            end
            table.remove(list, i)
        end
    end
    list[#list + 1] = QUEUED.text(m)
    while #list > LEVELING_QUEUED_MAX do table.remove(list, 1) end
    return true
end

--- `line, to, added, after`, or nil.
function BBB:LevelingQueued(key)
    for _, value in ipairs(QUEUED.list(false) or {}) do
        local m = QUEUED.parse(value)
        if m ~= nil and m.key == key then return m.line, m.to, m.added, m.after end
    end
    return nil
end

--- Take the Craft press's leftover crafts off the queue: those of finished steps and, for `lineId`,
--- those whose key is not in the set `keep`. Does nothing while a batch runs. Returns how many
--- crafts went.
function BBB:LevelingTakeQueued(lineId, keep)
    local list = QUEUED.list(false)
    if list == nil or #list == 0 or ask(self.CraftObserve, self) == "pending" then return 0 end
    local line, taken = whole(tonumber(lineId), 1, LINE_MAX), 0
    for i = #list, 1, -1 do
        local m = QUEUED.parse(list[i])
        local skill = m ~= nil and self:LevelingSkill(m.line) or nil
        local done = m == nil or (skill ~= nil and skill >= m.to)
            or (line ~= nil and m.line == line and type(keep) == "table" and not keep[m.key])
        if done then
            local now = m ~= nil and whole(ask(self.CraftQueueQty, self, m.key), 0, CRAFTS_MAX) or nil
            local own = now ~= nil and now == m.after and math.min(m.added, now) or 0
            if own > 0 and callable(self.CraftQueueSet) then
                local ok, left = pcall(self.CraftQueueSet, self, m.key, now - own)
                if ok and left ~= nil then taken = taken + own end
            end
            table.remove(list, i)
        end
    end
    return taken
end

-- ── The step that ran out ───────────────────────────────────────────────────
--
-- One chat line when a craft leaves the bags without enough for one more of the current step, while
-- the step still owes points. It waits for the bags to update, and for a last point still on its
-- way, so a finished step says nothing. Said once a step, and never while the page or the banner
-- shows it.
local RUN = { armed = {}, said = {}, frame = nil, heard = false, LINE_CHARS = 100, NAME_CHARS = 8,
    SLOTS_MAX = 400, QTY_MAX = 1000, LATE_SECONDS = 30 }

-- The item, and how many one craft makes.
function RUN.output(recipe)
    local o = type(recipe) == "table" and recipe.output or nil
    if type(o) ~= "table" then return nil end
    return whole(o.item or o[1], 1, ITEM_MAX), whole(o.qty or o[2], 1, RUN.QTY_MAX)
end

-- The recipes that make this step's materials, by the item made. A step the page has painted lists
-- its own; otherwise use the recipes of this profession the character knows, without those the
-- player left out or buys ready-made.
function RUN.makers(self, lineId, book, r, step, painted)
    local out = {}
    if painted then
        for _, side in ipairs(type(step.sideCrafts) == "table" and step.sideCrafts or {}) do
            local spell = type(side) == "table" and not side.convert and whole(side.recipe, 1, SPELL_MAX) or nil
            local made = spell and bookRecipe(spell) or nil
            local item = made and RUN.output(made) or nil
            if item ~= nil and out[item] == nil then out[item] = { spell = spell, recipe = made } end
        end
        return out
    end
    local name = lineName(lineId)
    if name == nil then return out end
    local wanted, known, struck, ready = {}, {}, {}, {}
    for _, g in ipairs(type(r.reagents) == "table" and r.reagents or {}) do
        if type(g) == "table" then wanted[g.item or g[1]] = true end
    end
    for _, entry in ipairs(ask(self.CraftKnownRecipes, self, name) or {}) do
        if type(entry) == "table" and type(entry.key) == "string" then known[entry.key] = true end
    end
    for _, id in ipairs(ask(self.LevelingStruck, self, lineId) or {}) do struck[id] = true end
    for _, id in ipairs(ask(self.LevelingBuyReady, self, lineId) or {}) do ready[id] = true end
    for _, made in ipairs(type(book.recipes) == "table" and book.recipes or {}) do
        local item = RUN.output(made)
        local spell = type(made) == "table" and whole(made.spell, 1, SPELL_MAX) or nil
        if item ~= nil and spell ~= nil and wanted[item] and out[item] == nil and not ready[item]
            and not struck[spell] and known["s:" .. cell(spell)] then
            out[item] = { spell = spell, recipe = made }
        end
    end
    return out
end

-- The current step as the banner reads it, which starts no solve and reads no price. Nil without a
-- route, or for a stretch with nothing to craft.
function RUN.step(self, lineId)
    if self:LevelingHeld(lineId) == nil then return nil end
    local route = ask(self.LevelingBannerRoute, self, lineId)
    local steps = type(route) == "table" and route.state == "route" and route.steps or nil
    local step = type(steps) == "table" and steps[1] or nil
    if type(step) ~= "table" or step.gap or not step.current or type(step.key) ~= "string" then return nil end
    local recipe, to = whole(step.recipe, 1, SPELL_MAX), whole(step.to, 1, SKILL_MAX)
    local book = bookLine(lineId)
    local r = recipe and book and type(book.bySpell) == "table" and book.bySpell[recipe] or nil
    if type(r) ~= "table" or to == nil then return nil end
    return { key = step.key, to = to, recipe = recipe, book = r,
        makers = RUN.makers(self, lineId, book, r, step, route.painted == true) }
end

function RUN.makes(run, spell)
    for _, m in pairs(run.makers) do
        if m.spell == spell then return true end
    end
    return false
end

-- Nil if any slot cannot be read.
function RUN.carried()
    local C = BBB.Containers
    if type(C) ~= "table" or not callable(C.readApi) or not callable(C.slotCountOf)
        or not callable(C.readSlot) then
        return nil
    end
    local reader = ask(C.readApi)
    if reader == nil then return nil end
    local bags = ask(BBB.CraftCarriedBags, BBB)
    local out, scratch = {}, {}
    for _, bag in ipairs(type(bags) == "table" and bags or { 0 }) do
        local slots = whole(ask(C.slotCountOf, reader, bag), 0, RUN.SLOTS_MAX)
        if slots == nil then return nil end
        for slot = 1, slots do
            local ok, stack, unreadable = pcall(C.readSlot, reader, bag, slot, scratch, true)
            if not ok or unreadable then return nil end
            local id = type(stack) == "table" and whole(stack.itemId, 1, ITEM_MAX) or nil
            local count = id and whole(stack.count, 0, CRAFTS_MAX) or nil
            if count ~= nil and count > 0 then out[id] = (out[id] or 0) + count end
        end
    end
    return out
end

-- The material one more craft lacks most, false where the bags hold enough, nil where they cannot
-- be read. A material the step can make counts as what the bags could make of it, one level down.
function RUN.short(self, run)
    local carried = RUN.carried()
    if carried == nil then return nil end
    local haveOf = {}
    local function have(item)
        if haveOf[item] == nil then
            local bags = carried[item] or 0
            local n = finite(ask(self.CraftMaterialCount, self, "i:" .. cell(item), bags)) or bags
            haveOf[item] = math.max(n, bags)
        end
        return haveOf[item]
    end
    local need, order = {}, {}
    local function add(list, times)
        for _, g in ipairs(type(list) == "table" and list or {}) do
            local item = type(g) == "table" and whole(g.item or g[1], 1, ITEM_MAX) or nil
            local qty = item and whole(g.qty or g[2], 1, RUN.QTY_MAX) or nil
            if qty == nil then return false end
            if need[item] == nil then order[#order + 1] = item end
            need[item] = (need[item] or 0) + qty * times
        end
        return true
    end
    if not add(run.book.reagents, 1) or #order == 0 then return nil end
    local own = {}
    for i, item in ipairs(order) do own[i] = item end
    for _, item in ipairs(own) do
        local m, per = run.makers[item], nil
        if m ~= nil then _, per = RUN.output(m.recipe) end
        if per ~= nil and have(item) < need[item] then
            local crafts = math.ceil((need[item] - have(item)) / per)
            need[item] = have(item)
            if not add(m.recipe.reagents, crafts) then return nil end
        end
    end
    local pick, gap = nil, 0
    for _, item in ipairs(order) do
        local missing = need[item] - have(item)
        if missing > gap or (missing == gap and missing > 0 and (need[item] > need[pick]
            or (need[item] == need[pick] and item < pick))) then
            pick, gap = item, missing
        end
    end
    return pick or false
end

function RUN.name(value)
    value = text(value)
    if value ~= nil and callable(BBB.SafeEcho) then value = BBB.SafeEcho(value, 240) end
    if value == nil or value == "" then return nil end
    return value
end

function RUN.itemName(itemId)
    local byId = api("C_Item", "GetItemNameByID")
    local name = byId and RUN.name(ask(byId, itemId)) or nil
    if name ~= nil then return name end
    local info = api("C_Item", "GetItemInfo") or global("GetItemInfo")
    return info and RUN.name(ask(info, itemId)) or nil
end

function RUN.chars(s)
    local _, count = s:gsub("[^\128-\191]", "")
    return count
end

-- Cut to `n` characters, the last an ellipsis.
function RUN.cut(s, n)
    if RUN.chars(s) <= n then return s end
    local out = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if #out >= n - 1 then break end
        out[#out + 1] = ch
    end
    return table.concat(out) .. "…"
end

-- Cuts the recipe's name first, then the material's, to keep the chat line short; nil where a name
-- cannot be read.
function RUN.text(itemId, recipe)
    local item, name = RUN.itemName(itemId), RUN.name(spellName(recipe))
    if item == nil or name == nil or not callable(BBB.FormatLabel) then return nil end
    local function build()
        return BBB.FormatLabel("CRAFT_LEVEL_RAN_OUT_CHAT", "Not enough %s for %s.", item, name)
    end
    local line = build()
    local over = RUN.chars(line) - RUN.LINE_CHARS
    if over > 0 then
        name = RUN.cut(name, math.max(RUN.NAME_CHARS, RUN.chars(name) - over))
        line = build()
        over = RUN.chars(line) - RUN.LINE_CHARS
    end
    if over > 0 then
        item = RUN.cut(item, math.max(RUN.NAME_CHARS, RUN.chars(item) - over))
        line = build()
    end
    if RUN.chars(line) > RUN.LINE_CHARS then return nil end
    return line
end

function RUN.shown(self, lineId, key)
    if ask(self.LevelingPageShows, self, lineId) == true then return true end
    local ui = BBB.UI
    local read = type(ui) == "table" and ui.LevelingBannerShows or nil
    if not callable(read) then return false end
    local ok, line, shownKey = pcall(read)
    return ok and line == lineId and shownKey == key
end

-- The bags have settled, so read the step again. Returns whether a line was said.
function RUN.judge(self, lineId, key)
    local run = RUN.step(self, lineId)
    if run == nil or run.key ~= key then return false end
    local item = RUN.short(self, run)
    if not item or RUN.said[lineId] == key then return false end
    if RUN.shown(self, lineId, key) then
        RUN.said[lineId] = key
        return false
    end
    local line = RUN.text(item, run.recipe)
    if line == nil or not callable(self.Print) then return false end
    RUN.said[lineId] = key
    pcall(self.Print, self, line)
    return true
end

function RUN.listen(on)
    local frame = RUN.frame
    if frame == nil or RUN.heard == on then return end
    local method = on and frame.RegisterEvent or frame.UnregisterEvent
    if callable(method) and pcall(method, frame, "BAG_UPDATE_DELAYED") then RUN.heard = on end
end

-- Each held route whose current step uses this craft waits for the bags.
function RUN.onCast(self, spellId)
    local spell = whole(spellId, 1, SPELL_MAX)
    local held = spell and bookRecipe(spell) and part(BBB.LevelingStore(false), "held") or nil
    if held == nil then return end
    local lines = {}
    for key in pairs(held) do
        local id = lineKey(key)
        if id ~= nil then lines[#lines + 1] = id end
    end
    table.sort(lines)
    for _, lineId in ipairs(lines) do
        local run = RUN.step(self, lineId)
        if run ~= nil and (spell == run.recipe or RUN.makes(run, spell)) then
            -- A step that comes up again later may be said again.
            if RUN.said[lineId] ~= nil and RUN.said[lineId] ~= run.key then RUN.said[lineId] = nil end
            run.at = frameNow()
            RUN.armed[lineId] = run
        end
    end
    RUN.listen(next(RUN.armed) ~= nil)
end

-- `settled` means the bags have updated. At most one line each time.
function RUN.check(self, settled)
    local now, told = frameNow(), false
    for lineId, run in pairs(RUN.armed) do
        if settled then run.bags = true end
        local skill, maxRank = self:LevelingSkill(lineId)
        -- This craft may have given the step's last point, so wait for it to arrive.
        local landing = skill ~= nil and skill < run.to and skill + 1 >= run.to
            and (now == nil or run.at == nil or now - run.at <= OUTCOME_SECONDS)
        if now ~= nil and run.at ~= nil and now - run.at > RUN.LATE_SECONDS then
            RUN.armed[lineId] = nil
        elseif skill == nil or skill >= run.to or (run.bags and not landing) then
            RUN.armed[lineId] = nil
            if skill ~= nil and maxRank ~= nil and skill < run.to and skill < maxRank and not told then
                told = RUN.judge(self, lineId, run.key)
            end
        end
    end
    RUN.listen(next(RUN.armed) ~= nil)
end

-- ── The rank ceiling ────────────────────────────────────────────────────────
--
-- One chat line when a point reaches the rank's ceiling, because crafts there give no more points
-- and the game does not say so. The same for the gathering professions. Said once for each ceiling
-- in a session, and not where the page or the banner already says it.
local CEILING = { said = {}, ranks = {}, GATHERERS = { 182, 186, 356, 393 } }

--- "book" with its item and name (nil until loaded), or "quest". Nil where a trainer teaches the
--- rank, and also once a trainer has shown it to this character.
function BBB:LevelingRankSource(lineId, ceiling)
    ceiling = whole(ceiling, 1, SKILL_MAX)
    local rank = ceiling ~= nil and math.floor(ceiling / PLACE.RANK_STEP) + 1 or nil
    if rank == nil or not callable(self.LevelingBookRankSource) or self:LevelingRankFact(lineId, rank) ~= nil then
        return nil
    end
    local kind, item = self:LevelingBookRankSource(lineId, rank)
    local name = item ~= nil and RUN.itemName(item) or nil
    -- Asking loads the name, and the page paints again when it arrives.
    if item ~= nil and name == nil then ask(self.CraftReagentName, self, { itemId = item }) end
    return kind, item, name
end

--- A clause such as `read "Expert Cookbook" to pass 150.`; nil where a trainer teaches the rank.
function BBB:LevelingRankWords(lineId, ceiling)
    local kind, _, name = self:LevelingRankSource(lineId, ceiling)
    if kind == "quest" then
        return BBB.LocaleLabel("CRAFT_LEVEL_RANK_QUEST", "a quest gives the next rank.")
    elseif kind ~= "book" then
        return nil
    elseif name == nil then
        return BBB.LocaleLabel("CRAFT_LEVEL_RANK_BOOK_UNNAMED", "a book gives the next rank.")
    end
    return BBB.FormatLabel("CRAFT_LEVEL_RANK_BOOK", "read \"%s\" to pass %d.", name, ceiling)
end

function CEILING.text(self, lineId, ceiling)
    local name = RUN.name(lineName(lineId))
    if name == nil or not callable(BBB.FormatLabel) then return nil end
    local clause = self:LevelingRankWords(lineId, ceiling)
    if clause == nil then
        return BBB.FormatLabel("CRAFT_LEVEL_CHAT_RANK", "%s stops at %d until you train the next rank.", name, ceiling)
    end
    local kind, _, book = self:LevelingRankSource(lineId, ceiling)
    if kind ~= "book" or book == nil then
        return BBB.FormatLabel("CRAFT_LEVEL_CHAT_STOPS", "%s stops at %d: %s", name, ceiling, clause)
    end
    local function line(title)
        return BBB.FormatLabel("CRAFT_LEVEL_CHAT_BOOK", "%s stops at %d until you read \"%s\".", name, ceiling, title)
    end
    local over = RUN.chars(line(book)) - RUN.LINE_CHARS
    if over <= 0 then return line(book) end
    return line(RUN.cut(book, math.max(RUN.NAME_CHARS, RUN.chars(book) - over)))
end

-- The page shows this profession, or the banner says that the next rank is needed. A banner on a
-- route that simply ends at this rank says nothing of the next one, so it does not count.
function CEILING.shown(self, lineId, ceiling)
    if ask(self.LevelingPageShows, self, lineId) == true then return true end
    local banner = type(BBB.UI) == "table" and BBB.UI.LevelingBannerShows or nil
    if not callable(banner) or ask(banner) ~= lineId then return false end
    local route = ask(self.LevelingBannerRoute, self, lineId)
    if type(route) ~= "table" then return false end
    if route.rankNext then return true end
    local step = type(route.steps) == "table" and route.steps[1] or nil
    return type(step) == "table" and type(step.rank) == "table" and step.rank.at == ceiling
end

function CEILING.reached(self, lineId, ceiling)
    local line = bookLine(lineId)
    if line == nil or ceiling >= line.cap or CEILING.said[lineId] == ceiling then return end
    -- The book has no further rank, as for a rogue's Poisons.
    if (ask(self.LevelingBookRanks, self, lineId) or {})[math.floor(ceiling / PLACE.RANK_STEP) + 1] == nil then
        return
    end
    if not CEILING.shown(self, lineId, ceiling) then
        local words = CEILING.text(self, lineId, ceiling)
        if words == nil or not callable(self.Print) or not pcall(self.Print, self, words) then return end
    end
    CEILING.said[lineId] = ceiling
end

-- Only where one more craft of this recipe could give a point if the rank were higher.
function CEILING.crafted(self, trial)
    if trial.skill + 1 ~= trial.maxRank or (chanceAt(trial.maxRank, trial.recipe) or 0) <= 0 then return end
    CEILING.reached(self, trial.line, trial.maxRank)
end

landed = CEILING.crafted

-- With `moved`, tell of a rank that has just risen by one onto its ceiling.
function CEILING.gathered(self, moved)
    for _, lineId in ipairs(CEILING.GATHERERS) do
        local rank, maxRank = self:LevelingSkill(lineId)
        local was = CEILING.ranks[lineId]
        CEILING.ranks[lineId] = rank or false
        if moved and was and rank == was + 1 and rank == maxRank then
            CEILING.reached(self, lineId, maxRank)
        end
    end
end

-- ── The private frame ───────────────────────────────────────────────────────

local function isPlayer(unit) return readable(unit) == "player" end

-- `settle` runs before every handler, so a skill change is already read.
local HANDLERS = {
    TRAINER_SHOW = function() OPEN.moved() end,
    TRAINER_UPDATE = function() OPEN.moved() end,
    TRAINER_SERVICE_INFO_NAME_UPDATE = function()
        if trainerUnnamed then OPEN.moved() end
    end,
    TRAINER_CLOSED = function()
        local lineId = OPEN.line
        OPEN.rows, OPEN.line = nil, nil
        if lineId ~= nil then announce("trainer", lineId) end
    end,
    TRADE_SKILL_SHOW = function() checkColours(BBB) end,
    TRADE_SKILL_LIST_UPDATE = function()
        checkColours(BBB)
        checkStop(BBB)
        BBB:LevelingTakeQueued()
    end,
    SKILL_LINES_CHANGED = function()
        checkStop(BBB)
        BBB:LevelingTakeQueued()
        CEILING.gathered(BBB, true)
    end,
    TRADE_SKILL_CRAFT_BEGIN = function(spellId)
        STOP.other(spellId)
        onCastStart(BBB, spellId, nil, true)
    end,
    UNIT_SPELLCAST_START = function(unit, guid, spellId)
        if not isPlayer(unit) then return end
        STOP.other(spellId)
        onCastStart(BBB, spellId, guid, false)
    end,
    UNIT_SPELLCAST_SUCCEEDED = function(unit, guid, spellId)
        if not isPlayer(unit) then return end
        onCastSucceeded(BBB, spellId, guid)
        local planLane = false
        if callable(BBB.CraftCastIsPlanLane) then
            local ok, answer = pcall(BBB.CraftCastIsPlanLane, BBB, spellId, guid)
            planLane = ok and answer == true
        end
        if not planLane then QUEUED.counted(spellId) end
        pcall(RUN.onCast, BBB, spellId)
    end,
    -- After any failure or interruption the running batch may not be the one watched.
    UNIT_SPELLCAST_FAILED = function(unit, guid, spellId)
        if not isPlayer(unit) then return end
        STOP.watch = nil
        onCastStopped(spellId, guid)
    end,
    UNIT_SPELLCAST_INTERRUPTED = function(unit, guid, spellId)
        if not isPlayer(unit) then return end
        STOP.watch = nil
        onCastStopped(spellId, guid)
    end,
    MERCHANT_SHOW = function() FAVOR.read() end,
    MERCHANT_UPDATE = function() FAVOR.read() end,
    -- Registered only while a step waits for the bags; `RUN.check` does the work after every event.
    BAG_UPDATE_DELAYED = function() end,
}

local UNIT_EVENTS = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED" }
local PLAIN_EVENTS = { "SKILL_LINES_CHANGED", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE" }
local TRAINER_EVENTS = { "TRAINER_SHOW", "TRAINER_UPDATE", "TRAINER_SERVICE_INFO_NAME_UPDATE",
    "TRAINER_CLOSED" }

-- Only where the client confirms the event exists. The cast start already covers a craft, so
-- nothing is lost without it.
local function confirmedEvent(name)
    local valid = api("C_EventUtils", "IsEventValid")
    if valid == nil then return false end
    local ok, answer = pcall(valid, name)
    return ok and answer == true
end

-- Only where the client has the calls these events need.
local function trainerReadable()
    return global("GetNumTrainerServices") ~= nil and global("GetTrainerServiceInfo") ~= nil
        and global("GetTrainerServiceSkillReq") ~= nil and global("GetTrainerServiceCost") ~= nil
end

do
    local create = global("CreateFrame")
    local ok, frame = false, nil
    if create then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript)
        and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event, ...)
            local handler = HANDLERS[event]
            if handler == nil then return end
            local fine = pcall(settle, BBB, false)
            -- Where the gathering skills stand before the session's first point.
            if next(CEILING.ranks) == nil then pcall(CEILING.gathered, BBB) end
            if not PLACE.shared then pcall(PLACE.share) end
            if fine then fine = pcall(handler, ...) end
            if not fine then cast, pending = nil, nil end
            if next(RUN.armed) ~= nil then pcall(RUN.check, BBB, event == "BAG_UPDATE_DELAYED") end
        end)
        RUN.frame = frame
        for _, event in ipairs(UNIT_EVENTS) do
            if callable(frame.RegisterUnitEvent) then
                pcall(frame.RegisterUnitEvent, frame, event, "player")
            else
                pcall(frame.RegisterEvent, frame, event)
            end
        end
        for _, event in ipairs(PLAIN_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
        if trainerReadable() then
            for _, event in ipairs(TRAINER_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
        end
        -- Safe on a client without these calls: the handler then reads nothing.
        pcall(frame.RegisterEvent, frame, "MERCHANT_SHOW")
        pcall(frame.RegisterEvent, frame, "MERCHANT_UPDATE")
        if confirmedEvent("TRADE_SKILL_CRAFT_BEGIN") then
            pcall(frame.RegisterEvent, frame, "TRADE_SKILL_CRAFT_BEGIN")
        end
    end
end
