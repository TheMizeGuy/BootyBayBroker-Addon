-- LevelingObserve.lua — what the game's own windows have shown this character about its
-- professions, for the leveling route (WoW Forever only): its skill in each profession the
-- book carries, what a trainer asks and charges for each recipe it lists (a class trainer
-- for Poisons alone), where each trainer stands and which recipes and ranks it lists, a
-- tally of crafts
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

-- The structural ceilings under the published caps: AppData.lua can lower a cap, never
-- raise it past what the budget model bills.
local LINES_CEILING = 16
local TRAINER_CEILING = 400
local HELD_CEILING = 900
-- The items the player may price by the other figure: a file local, which AppData.lua
-- cannot raise.
local LEVELING_BASIS_MAX_ITEMS = 60
-- The recipe items whose Merchant's Favor cost is kept, likewise a file local.
local LEVELING_FAVOR_MAX = 400
-- The recipes whose crafts the Craft press put on the queue are kept: every line the store
-- holds at a step's own recipe and the 17 side crafts the widest shipped step can carry
-- (test_leveling_queued_marks_property). And the widest client build a refused stop is kept for.
local LEVELING_QUEUED_MAX = 288
local LEVELING_BUILD_MAX = 999999999

-- The widest fields a stored entry may carry, which the budget model bills.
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

-- Enum.TradeskillRelativeDifficulty, and Enum.TrainerType's General and Tradeskills.
local ORANGE, YELLOW, GREEN, GREY = 0, 1, 2, 3
local GENERAL_TRAINER, TRADESKILLS_TRAINER = 0, 2

-- Poisons, the one book line a class trainer teaches.
local POISONS_LINE = 40

-- The widest trainer entry the budget bills: a seven-digit spell, skill 999, a nine-digit fee.
local ENTRY_WIDEST = 21

local SUBTABLES = { "trainer", "visit", "tally", "held", "target", "places" }

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

-- A value the client handed over, or nil where it marks it secret: a secret is still
-- illegal to compare, so it is refused before any test.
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

-- Every return of a call, with its count: GetProfessions leaves holes where a slot is
-- empty, which `#` and ipairs cannot see past.
local function pack(...) return { n = select("#", ...), ... } end

-- One persisted whole number, `%.0f` never `%d`: PUC 5.1's `%d` wraps past 2^31 on
-- Windows WoW.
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

-- The first return of a client read, or nil where it is absent or raised.
local function ask(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return value
end

local function serverNow()
    return whole(ask(BBB.ServerNow, BBB), 1, EPOCH_MAX)
end

-- ── The book (LevelingBook.lua, resolved at call time) ──────────────────────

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

-- Spells a book recipe is not, remembered for the session: the cast watch hears every
-- cast the player starts, most of them not crafts.
local notBook, notBookCount = {}, 0

-- The recipe a spell is in the book, with its line id and line, or nil.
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

-- A spell's localized name: C_Spell.GetSpellName, else the older GetSpellInfo.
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

--- This character's leveling store, or nil: absent and `create` false, or a shape this
--- file did not write (left as it is, never replaced). `create` true makes it, and its
--- six sub-tables where they are absent, for a write that has something to write.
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

-- One trainer list: `spell:skill:fee` entries, newest first. Read whole or not at all.
-- The last visit's entries come first; the first entry only an earlier visit listed
-- carries a leading zero on its spell, which a reader without this rule parses as the
-- same number. Each entry says whether the last visit listed it (all of them where none
-- is marked), and `top` is the highest skill among those. A leading zero on an entry's
-- skill marks it gated (a trainer listed it for a requirement the character lacks).
-- Parses are kept per stored string, the cache started again past a handful.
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

-- A visit `<at>:<skill>`, with `:f` after it where the window listed every service (a
-- visit written before the flag existed reads as not full).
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

-- A tally key `<lineId>:<boost rank>`, the rank `u` where the game did not say it.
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

-- A line's age, for the caps: its last trainer visit, 0 where none was kept.
local function lineAge(store, lineId)
    local visit = parseVisit((part(store, "visit") or {})[lineId])
    return visit and visit.at or 0
end

-- Past the line cap the line whose trainer was visited longest ago goes (a line never
-- visited first, then the lowest id). Only entries this file wrote are counted or
-- dropped; `keep` is the line just written.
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

-- Past the cap a bucket for a boost rank the character no longer has goes first, then
-- the one holding the fewest crafts: those are the oldest and say the least.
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

--- `fn(reason, lineId)` after a trainer read ("trainer"), a tally change ("tally") or a
--- colour check ("colour"). A raise costs that listener, never the read.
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

--- This character's skill in a book profession, readable with no profession window
--- open: `rank, maxRank, modifier`, or nil. The modifier is never added to the rank, and
--- the rank trained is held to the book line's cap.
--- The game's own list is matched by the profession's localized name (its skill line id
--- where it gives one the book knows); then C_SkillInfo on the child line, then the parent.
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

--- The profession's localized name (the book's name spell), or nil.
function BBB:LevelingLineName(lineId)
    return lineName(whole(tonumber(lineId), 1, LINE_MAX))
end

--- The Working Overtime rank the game reports (0 to 5), or nil where any step of the
--- read does not answer. The route does not apply it; each trial is kept under it.
function BBB:LevelingBoostRank()
    local configOf = api("C_Traits", "GetConfigIDByTreeID")
    local nodeOf = api("C_Traits", "GetNodeInfo")
    if configOf == nil or nodeOf == nil then return nil end
    local ok, configId = pcall(configOf, BOOST_TREE)
    configId = ok and finite(configId) or nil
    if configId == nil then return nil end
    local okNode, node = pcall(nodeOf, configId, BOOST_NODE)
    if not okNode or type(node) ~= "table" then return nil end
    -- The client answers an empty record for a node the config does not hold.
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

-- "tradeskills" for a profession trainer; "general" for a class trainer, whose Poisons
-- services alone are read; nil for any other.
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

-- Each recipe's localized name in a book line, a name two recipes share marked false, and
-- whether every name was read. Kept for the session once every name was read.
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

-- Whether the player's filter shows the available and the unavailable services: true or
-- false where the client says (a read of the window's own checkboxes), nil where it cannot.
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

-- The spell a service teaches, by its tooltip; nil where the tooltip describes the item a recipe
-- makes, whose id may be another recipe's spell.
local function serviceSpell(tipOf, index)
    local ok, data = pcall(tipOf, index)
    data = ok and readable(data) or nil
    if type(data) ~= "table" then return nil end
    local enum = rawget(_G, "Enum")
    local types = type(enum) == "table" and enum.TooltipDataType or nil
    if whole(data.type, 0, 1000) ~= (type(types) == "table" and types.Spell or 1) then return nil end
    return whole(data.id, 1, SPELL_MAX)
end

-- The services the open trainer lists, each `{ index, kind, name, skillName, skill, fee, spell,
-- line }` (`name` nil until the client has loaded it); whether the window lists every service;
-- whether a row's name had not loaded; and how the window stood, `{ count, [index] = its row's
-- name and kind }` (`OPEN.marks`). The window lists every service only where the player's filter
-- shows the available and the unavailable ones (where the client cannot say, a row of the
-- unavailable kind is the witness) and every row was read and told apart: a row read only in
-- part, or whose name two recipes share, may be a recipe the list then lacks.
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
                -- No requirement at all is learnable from the first point.
                if skill == nil and rank == nil and hasReq == nil and skillName == nil then
                    skill = 0
                end
            end
            local okCost, fee, isProfession = pcall(costOf, index)
            fee = okCost and whole(fee, 0, FEE_MAX) or nil
            -- Unavailable for a requirement the window names beside its skill rank (a
            -- specialisation the character lacks): gated. Listed learnable, or unavailable
            -- with requirements named and every one read as met: not gated. Anything else,
            -- a secret answer among it, says neither.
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
            -- A rank's row is told by its own spell, named or not.
            if skill ~= nil and fee ~= nil and (name ~= nil or tip ~= nil) then
                rows[#rows + 1] = { index = index, kind = kind, name = name,
                    skillName = okReq and text(skillName) or nil,
                    skill = skill, fee = fee, spell = spell, line = lineId, gated = gated, tip = tip,
                    profession = type(isProfession) ~= "nil" and readable(isProfession) ~= false }
            end
        end
    end
    -- A service the tooltip did not name is matched by name inside its profession: the
    -- one its skill requirement names, else the one line every named service is in. A
    -- name no recipe of a fully named line carries is no recipe (the rank's training).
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
    local filter = filterShowsAll()
    local full = unavailable and not unread and filter ~= false
    return rows, full, unnamed, marks
end

-- Merge one visit's read of a line into its stored list: what this visit listed first, in
-- the window's order, then what an earlier visit listed and this one did not (the
-- player's filter may hide it), the first of those marked. A gate stays marked until a
-- read says the entry is not gated. Past the cap the oldest entries go. An entry already
-- at the widest the budget bills goes unmarked, so a marked one is never wider: the reader
-- then counts its group as the last visit's.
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
-- `global.trainerFees`, by the character's side and book line: each recipe a profession
-- trainer listed to any of this account's characters, `spell:skill:fee:at`, the highest fee
-- seen (a standing's discount only lowers one) and when it was read, newest first. Read only
-- where this character's own trainer lists hold nothing of the spell, so a fee this character
-- sees itself replaces it here, and named as another character's wherever its fee shows. A
-- gated row is this character's alone and never kept. Kept on this computer; re-creatable;
-- under the per-character lists' own caps, the oldest reading and the line read longest ago
-- going first.
local FEES = { VERSION = 1, SIDES = { Alliance = true, Horde = true }, ENTRY_BYTES = 33, parses = 0,
    parsed = {}, parsedCount = 0 }

function FEES.side()
    local read = global("UnitFactionGroup")
    if read == nil then return nil end
    local ok, side = pcall(read, "player")
    side = ok and text(side) or nil
    return side ~= nil and FEES.SIDES[side] and side or nil
end

-- The store, created only by a write; nil where it holds a shape this build did not write.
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

-- One stored line read whole, `{ list, bySpell }`, or nil; kept per stored string, the cache
-- started again past a handful, and shared: read it, never change it.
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

-- The newest reading a line holds, for the line cap: 0 where none reads.
function FEES.age(value)
    local newest = 0
    for _, e in ipairs((FEES.parse(value) or {}).list or {}) do
        if e.at > newest then newest = e.at end
    end
    return newest
end

-- Merge one read of a line, `rows` its services, into the side's `lines`. Answers whether written.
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
    -- Past the line cap the line read longest ago goes; never the one just written.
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

-- One trainer read, its rows by line, kept for this side.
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

--- What another character of this side saw a trainer ask for a recipe this character's own
--- trainer lists hold nothing of, gated or not: `skill, fee, at`, or nil.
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

-- ── Where each trainer stands ───────────────────────────────────────────────
-- Per trainer, by its npc id: `at:map:x:y:line:listed:gated:ranks:name`, read at its own
-- window. `map` is the player's map there and `x`, `y` the player's place on it in
-- ten-thousandths (the player stands at the trainer), `line` the book line it teaches,
-- `listed` the recipes of that line it listed, `gated` those it listed as gated, `ranks`
-- the skill each rank's training it listed asks for, and `name` the npc's own. Nothing is
-- kept where who reads secret or not at all, nor where the player's place does for a trainer
-- with no place kept already. Past the cap the trainer read longest ago goes.

local LEVELING_PLACES_MAX = 32

local PLACE = { NAME_BYTES = 64, ID_MAX = 2147483647, CELLS = 10000, RANKS = 8,
    -- The ranks are this many points apart: a rank's training asks for a skill above the
    -- ceiling before the one it passes, and at most that ceiling.
    RANK_STEP = 75, parsed = {}, parsedCount = 0 }
-- The widest record the reader accepts: every listed id at seven digits and a comma, the
-- fields and ranks at their widest, and the name.
PLACE.BYTES = TRAINER_CEILING * 8 + PLACE.RANKS * 4 + 64 + PLACE.NAME_BYTES

-- A list of whole numbers joined by commas, each written as `cell` writes it and none
-- twice: the numbers in order and as a set, or nil.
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

-- Each kept trainer this file wrote, as `fn(id, parsed)`.
function PLACE.each(store, fn)
    local places = part(store, "places")
    if places == nil then return end
    for key, value in pairs(places) do
        local id = whole(key, 1, PLACE.ID_MAX)
        local parsed = id ~= nil and PLACE.parse(value) or nil
        if parsed ~= nil then fn(id, parsed) end
    end
end

-- The open window's npc: the id in a creature GUID's sixth field, and its name.
function PLACE.who()
    local guid = BBB.PlainValue(ask(global("UnitGUID"), "npc"))
    if type(guid) ~= "string" then return nil end
    local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-[^-]*$")
    id = kind == "Creature" and whole(tonumber(id), 1, PLACE.ID_MAX) or nil
    local name = text(BBB.PlainValue(ask(global("UnitName"), "npc")))
    if id == nil or name == nil or #name > PLACE.NAME_BYTES then return nil end
    return id, name
end

local function placeCell(value)
    value = finite(BBB.PlainValue(value))
    if value == nil or value < 0 or value > 1 then return nil end
    return math.floor(value * PLACE.CELLS + 0.5)
end

-- The player's map and place on it in ten-thousandths, or nil: a place of 0, 0 is the
-- client's answer where it has none.
function PLACE.where()
    local map = whole(BBB.PlainValue(ask(api("C_Map", "GetBestMapForUnit"), "player")), 1,
        PLACE.ID_MAX)
    local position = map ~= nil and api("C_Map", "GetPlayerMapPosition") or nil
    if position == nil then return nil end
    local vector = BBB.PlainValue(ask(position, map, "player"))
    if type(vector) ~= "table" then return nil end
    local ok, x, y = pcall(function() return vector:GetXY() end)
    x, y = ok and placeCell(x) or nil, ok and placeCell(y) or nil
    if x == nil or y == nil or (x == 0 and y == 0) then return nil end
    return map, x, y
end

-- Past the cap the trainer read longest ago goes (then the lowest id); `keep` the one just
-- written. Only entries this file wrote are counted or dropped.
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

-- Keep where the open trainer stands and what it listed of `lineId` (`rows` its recipes,
-- `services` every row the window read, `full` whether it listed every service). A read
-- that may not show every service adds to what this trainer listed before and takes nothing
-- away; a row that says nothing of its gate keeps the one it had; a read with no place for
-- the player keeps the place it had. Answers whether it was kept.
function PLACE.record(store, now, lineId, rows, services, full)
    local places = part(store, "places")
    if places == nil or lineId == nil then return false end
    local id, name = PLACE.who()
    if id == nil then return false end
    local stored = places[id]
    local was = stored ~= nil and PLACE.parse(stored) or nil
    if stored ~= nil and was == nil then return false end
    if was ~= nil and was.line ~= lineId then was = nil end
    local map, x, y = PLACE.where()
    if map == nil and was ~= nil then
        map, x, y = was.map, placeCell(was.x), placeCell(was.y)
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
    -- A rank's training is the service the book names as this line's rank, else the row no
    -- recipe names that carries the profession's own name.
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
    return true
end

-- The line whose rank a trainer service trains, by its tooltip's spell as the book names
-- ranks (BBB:LevelingBookRankOf); nil for any other service.
function PLACE.rankLine(row)
    local rankOf = BBB.LevelingBookRankOf
    if type(row) ~= "table" or row.tip == nil or not callable(rankOf) then return nil end
    local ok, line = pcall(rankOf, BBB, row.tip)
    return ok and whole(line, 1, LINE_MAX) or nil
end

--- The trainers this character read that listed `spellId` (a recipe the book carries)
--- and, with `rankAt`, the training of the rank that passes that skill in `lineId`:
--- each `{ npcID, name, uiMapID, x, y, at }` (x and y fractions of the map), the newest
--- read first. A listing kept as gated never counts. nil with nothing to ask for.
function BBB:LevelingTrainersFor(lineId, spellId, rankAt)
    local line = whole(tonumber(lineId), 1, LINE_MAX)
    local spell = spellId ~= nil and whole(tonumber(spellId), 1, SPELL_MAX) or nil
    local rank = rankAt ~= nil and whole(tonumber(rankAt), 1, SKILL_MAX) or nil
    if line == nil or (spell == nil and rank == nil) or (spellId ~= nil and spell == nil)
        or (rankAt ~= nil and rank == nil) then
        return nil
    end
    local out = {}
    PLACE.each(BBB.LevelingStore(false), function(id, parsed)
        local trains = rank == nil
        for _, asks in ipairs(rank ~= nil and parsed.line == line and parsed.ranks or {}) do
            if asks > rank - PLACE.RANK_STEP and asks <= rank then trains = true end
        end
        if trains and (spell == nil or parsed.listed[spell]) then
            out[#out + 1] = { npcID = id, name = parsed.name, uiMapID = parsed.map, x = parsed.x,
                y = parsed.y, at = parsed.at }
        end
    end)
    table.sort(out, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.npcID < b.npcID
    end)
    return out
end

--- Whether the trainer `npcId` listed `spellId` at its last read, and not as gated.
function BBB:LevelingTrainerListed(npcId, spellId)
    local id, spell = whole(tonumber(npcId), 1, PLACE.ID_MAX), whole(tonumber(spellId), 1, SPELL_MAX)
    local places = id ~= nil and spell ~= nil and part(BBB.LevelingStore(false), "places") or nil
    local parsed = places ~= nil and PLACE.parse(places[id]) or nil
    return parsed ~= nil and parsed.listed[spell] == true
end

-- Whether the last trainer read left a row whose name had not loaded: the name event
-- then reads the window again.
local trainerUnnamed = false

-- The rank services' reads (below, with the trainer's rank facts): ranks 1 to 4.
local RANK = { MAX = 4 }

-- ── The trainer open now ────────────────────────────────────────────────────
-- What the open trainer's window lists of the book, as last read, for the signs on its rows
-- (CraftOverlayTrainer.lua) and the press that learns from it (TrainerPress.lua): in memory,
-- gone as the window closes.
local OPEN = { rows = nil, at = {}, marks = {}, line = nil, told = false }

-- The rank a service trains, as `line, rank`, by its tooltip's spell as the book names ranks, never by
-- its name, which a specialisation shares; nil for any other service.
function OPEN.rankOf(row)
    local rankOf = BBB.LevelingBookRankOf
    if row.tip == nil or not callable(rankOf) then return nil end
    local ok, lineId, rank = pcall(rankOf, BBB, row.tip)
    lineId, rank = ok and whole(lineId, 1, LINE_MAX) or nil, ok and whole(rank, 1, RANK.MAX) or nil
    if lineId == nil or rank == nil then return nil end
    return lineId, rank
end

-- Keep one read of the window (`trainerServices`' rows and `marks`): each recipe's and rank's
-- service, and the line most of them are of; a class trainer's for Poisons alone.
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
    -- The rank services first; a line they moved is announced once, with its recipes' read.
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
        -- A window of rank services alone still says where this trainer trains them.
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

-- The window opened or its list moved: read, and told once at least for the profession it teaches,
-- one that lists nothing but ranks or nothing any more included.
function OPEN.moved()
    local was = OPEN.line
    readTrainer(BBB)
    if not OPEN.told and (OPEN.line or was) ~= nil then announce("trainer", OPEN.line or was) end
end

--- The book line the trainer whose window is open teaches (Poisons at a class trainer), or nil
--- while no such window is open or it lists nothing of the book.
function BBB:LevelingTrainerLine() return OPEN.line end

--- What that window lists of the book, in its order: each `{ index, kind, name, line, spell, rank,
--- tip, skill, fee, profession }`, `kind` the client's word ("available", "unavailable" or
--- "used"), `spell` the recipe a lesson teaches or `rank` (1 to 4) the rank it trains, `tip` the
--- service's own spell, `skill` what it asks, `fee` its cost in copper and `profession` true
--- unless the client says it is no new profession. The last read, or with `fresh` one made now;
--- nil while no trainer's window is open. Shared: read it, never change it.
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

--- The service at `index` of the open trainer's list, as LevelingTrainerServices answers it, the
--- list read again where the window no longer stands as last read; nil for a row that is no
--- recipe's and no rank's of the book.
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

--- What this character saw a trainer ask for a recipe: `skill, fee, at, fresh` (the skill
--- the trainer teaches it at, its fee in copper, when that line's trainer was last read,
--- and whether that last read listed it: where not, an earlier visit saw it, before `at`),
--- or nil, as for one a trainer listed as gated and no read since listed as not gated.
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
        -- A service kept as gated is no listing this character can learn from.
        if entry ~= nil and entry.gated then return nil end
        if entry ~= nil then
            local visit = parseVisit((part(store, "visit") or {})[lineId])
            return entry.skill, entry.fee, visit and visit.at or nil, entry.fresh
        end
    end
    return nil
end

--- When this character last read a trainer for the line, its skill then, whether that
--- window listed every service, and the highest skill it listed a recipe at:
--- `at, skillThen, full, top` (skillThen nil where it was unreadable, top nil where the
--- line's list is), or nil.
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
-- Per book line, one string of `rank:fee:level:at` entries, one a rank (1 Apprentice to 4
-- Artisan): what a profession trainer listed for a rank spell the book names, matched by the
-- service's own spell, its fee in copper, the character level it asks (0 where it asks none
-- or would not say) and when it was read. A cache like the trainer lists: four entries at
-- most a line, and past the line cap the line read longest ago goes.

-- One stored line's entries by rank, or nil where any part does not read.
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

-- The age of a line's newest rank reading, for the cap: 0 where none reads.
function RANK.age(value)
    local newest = 0
    for _, e in pairs(RANK.parse(value) or {}) do
        if e.at > newest then newest = e.at end
    end
    return newest
end

-- Read the open trainer's rank services into the store. Answers the lines whose ranks moved.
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
    -- Past the line cap the line whose ranks were read longest ago goes, the lowest id first.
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

--- What a trainer asked this character for a profession's rank (1 Apprentice to 4 Artisan):
--- `fee, level, at` (the fee in copper, the character level it asks, nil where it asked
--- none or would not say, and when it was read), or nil where no trainer has shown it.
function BBB:LevelingRankFact(lineId, rank)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    rank = whole(tonumber(rank), 1, RANK.MAX)
    local map = id and rank and part(BBB.LevelingStore(false), "rank") or nil
    local entries = map and RANK.parse(map[id]) or nil
    local e = entries and entries[rank] or nil
    if e == nil then return nil end
    return e.fee, e.level > 0 and e.level or nil, e.at
end

-- ── What a merchant asks in Merchant's Favor for a recipe item ──────────────
-- Per recipe item the book names, what a merchant's own window last showed it selling for
-- in Merchant's Favor alone: `count:sold:at` (the tokens, 1 where the window offered it to
-- this character and 0 where it would not, and when it was read). A row that also costs
-- gold or anything else is not recorded. A cache: past FAVOR.MAX items the oldest reading
-- goes.

local FAVOR = { CURRENCY = 3402, MAX = LEVELING_FAVOR_MAX, ROWS = 300, COUNT_MAX = 999999 }

function FAVOR.parse(value)
    if type(value) ~= "string" or #value > 32 then return nil end
    local n, sold, at = value:match("^(%d+):([01]):(%d+)$")
    n, at = whole(tonumber(n), 1, FAVOR.COUNT_MAX), whole(tonumber(at), 1, EPOCH_MAX)
    if n == nil or at == nil then return nil end
    return { count = n, sold = sold == "1", at = at }
end

-- The item a merchant row sells, or nil.
function FAVOR.itemAt(index)
    local id = whole(ask(global("GetMerchantItemID"), index), 1, ITEM_MAX)
    if id ~= nil then return id end
    local link = text(ask(global("GetMerchantItemLink"), index))
    return link and whole(tonumber(link:match("item:(%d+)")), 1, ITEM_MAX) or nil
end

-- The client's own name for Merchant's Favor, or nil.
function FAVOR.name()
    local read = api("C_CurrencyInfo", "GetCurrencyInfo")
    local ok, info = false, nil
    if read then ok, info = pcall(read, FAVOR.CURRENCY) end
    info = ok and readable(info) or nil
    return type(info) == "table" and text(info.name) or nil
end

-- What a merchant row costs in Merchant's Favor alone, and whether the window offers it to
-- this character: `count, sold`, or nil for any other row. A price the client does not answer
-- plainly is no free row, and an offer it does not answer plainly is none.
function FAVOR.costAt(index, costsOf, costOf)
    local price, extended, sold
    local info = api("C_MerchantFrame", "GetItemInfo")
    if info then
        local ok, row = pcall(info, index)
        row = ok and readable(row) or nil
        if type(row) ~= "table" then return nil end
        price, extended, sold = finite(row.price), readable(row.hasExtendedCost), readable(row.isPurchasable)
    else
        local read = global("GetMerchantItemInfo")
        if read == nil then return nil end
        local ok, _, _, gold, _, _, purchasable, _, cost = pcall(read, index)
        if not ok then return nil end
        price, extended, sold = finite(gold), readable(cost), readable(purchasable)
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
    return value, sold == true
end

-- Read the open merchant's Merchant's Favor recipe items into the store. Answers how many
-- it wrote.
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
    local found, order = {}, {}
    for index = 1, math.min(count, FAVOR.ROWS) do
        local item = FAVOR.itemAt(index)
        local okBook, lineId = false, nil
        if item ~= nil and found[item] == nil then okBook, lineId = pcall(teaches, BBB, item) end
        if okBook and lineId ~= nil then
            local n, sold = FAVOR.costAt(index, costsOf, costOf)
            if n ~= nil then
                found[item] = cell(n) .. ":" .. (sold and "1" or "0") .. ":" .. cell(now)
                order[#order + 1] = item
            end
        end
    end
    if #order == 0 then return 0 end
    local store = BBB.LevelingStore(true)
    if store == nil or (store.favor ~= nil and type(store.favor) ~= "table") then return 0 end
    store.favor = store.favor or {}
    local map, moved = store.favor, 0
    for _, item in ipairs(order) do
        local was, fresh = FAVOR.parse(map[item]), FAVOR.parse(found[item])
        if was == nil or was.count ~= fresh.count or was.sold ~= fresh.sold then moved = moved + 1 end
        map[item] = found[item]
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
--- when it was read), or nil where no merchant has shown it for Favor alone.
function BBB:LevelingFavorFact(itemId)
    local id = whole(tonumber(itemId), 1, ITEM_MAX)
    local map = id and part(BBB.LevelingStore(false), "favor") or nil
    local e = map and FAVOR.parse(map[id]) or nil
    if e == nil then return nil end
    return e.count, e.sold, e.at
end

-- ── The held route (written by the model, bounded here) ─────────────────────

--- The route the model holds for a line, as it wrote it, or nil.
function BBB:LevelingHeld(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local held = id and part(BBB.LevelingStore(false), "held") or nil
    local value = held and held[id] or nil
    if type(value) ~= "string" or #value > maxHeldBytes() then return nil end
    return value
end

--- Hold `value` (a string of at most LEVELING_HELD_MAX_BYTES) for the line, or clear it
--- with nil. Answers whether it was written.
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
-- Beside each held route, the recipes of it no trainer had shown this character or another of its
-- side when a solve last met it: their skill was a guess and their fee left out. Spell ids joined by
-- commas, empty for none, behind a `!` while the page still owes the player the word that a trainer's
-- fees changed the route. No entry where nothing says: no solve has met the route held, or a version
-- without this store held it. A cache, as the route is.
local LEVELING_GUESSES_MAX = 100

local GUESS = {}

-- One entry's spells as a set, and whether that word is owed; or nil.
function GUESS.parse(value)
    if type(value) ~= "string" or #value > LEVELING_GUESSES_MAX * 8 then return nil end
    local owed, list = value:match("^(!?)(.*)$")
    local _, set = PLACE.list(list, 1, SPELL_MAX, LEVELING_GUESSES_MAX)
    if set == nil then return nil end
    return set, owed == "!"
end

--- The recipes of the line's held route no trainer's word was known for when a solve last met it,
--- `{ [spellId] = true }` (empty for none), and whether the page still owes the word that a trainer's
--- fees changed that route; nil where nothing says what it was worked out on.
function BBB:LevelingGuesses(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local map = id and part(BBB.LevelingStore(false), "guesses") or nil
    if map == nil then return nil end
    return GUESS.parse(map[id])
end

--- Keep them for the line, `spells` a list of spell ids and `owed` true while that word is; nil, or
--- more than LEVELING_GUESSES_MAX, clears it. Answers whether they were written.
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

-- ── The target (the player's own word) ──────────────────────────────────────
-- The skill the player chose to level a line to. Never evicted: one entry per book line,
-- and a write past the line cap is refused.

--- The skill the player set as the line's route end, or nil where none is set.
function BBB:LevelingTarget(lineId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local map = id and part(BBB.LevelingStore(false), "target") or nil
    return whole(map and map[id] or nil, 1, SKILL_MAX)
end

--- Set the line's route end to `value`, or clear it with nil. Answers whether it was
--- written.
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

-- ── The price basis (the player's own word) ─────────────────────────────────
-- What the route prices its items by: market value for every item unless the player chose
-- min buyout, and each item's own word where the player chose one. An item whose word is
-- the one every item takes is priced as the rest, and keeps its word for when that one
-- changes. The default stores nothing; at the cap a word equal to the rule gives way, and an
-- item past the cap is otherwise refused.

local BASIS_WORDS = { market = true, buyout = true }

-- The stored basis: the word for every item, each item's own word, and whether this file
-- may write it (a shape it did not write is read as the default and never written over).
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

-- Drop the stored basis's empty parts, and the basis itself once nothing is left.
local function tidyBasis(store)
    local value = store.basis
    if value.items ~= nil and next(value.items) == nil then value.items = nil end
    if value.all == nil and value.items == nil then store.basis = nil end
end

--- The route's pricing: "market" or "buyout" for every item, how many items the player
--- priced by the other figure, and every item's own word (`{ [itemId] = basis }`, a copy).
function BBB:LevelingBasis()
    local all, items = basisOf(BBB.LevelingStore(false))
    local out, count = {}, 0
    for id, word in pairs(items) do
        out[id] = word
        if word ~= all then count = count + 1 end
    end
    return all, count, out
end

--- Price every item by `all` ("market" or "buyout"), dropping every item's own word, or
--- only the words of the items in `only` (`{ [itemId] = true }`). Answers whether it was
--- written. Market value with no item of its own stores nothing.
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

--- What one item is priced by: its own word, else the word for every item.
function BBB:LevelingItemBasis(itemId)
    local all, items = basisOf(BBB.LevelingStore(false))
    local id = whole(tonumber(itemId), 1, ITEM_MAX)
    return id ~= nil and items[id] or all
end

--- Price one item by `basis`; the word every item takes drops the item's own. Answers
--- true, false for an item or a word it cannot store, or `nil, "cap", sentence` for a new
--- item past LEVELING_BASIS_MAX_ITEMS where every stored word differs from the rule, writing
--- nothing.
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
    -- At the cap, a word equal to the rule (the lowest item's) prices nothing and gives way.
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

-- ── The route's options (the player's own word) ─────────────────────────────
-- Per book line, one string of `key=value` parts in key order, `;` between them: the
-- recipes left out (`out`, spell ids in the order they were left out, `.` between them),
-- the items bought ready-made (`buy`, item ids likewise) and every option another file
-- registers. Only what differs from its default is written, so the default stores nothing.
-- Bounded in bytes, never evicted, and a new line past the line cap is refused. A value
-- this file cannot read, or a key no file registered, reads as its default and goes at
-- the next write.

local ROUTE_OPTIONS_BYTES = 640

local OPTIONS = {
    specs = {
        out = { kind = "ids", max = 40, high = SPELL_MAX, solves = true },
        buy = { kind = "ids", max = 20, high = ITEM_MAX, solves = true },
    },
    KINDS = { flag = true, count = true, word = true },
    parsed = {}, parsedCount = 0,
    -- What no stored string holds: shared, never written.
    NONE = {},
}

-- One stored value as `spec` reads it, or nil where it does not read.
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

-- Whether `value` is one `spec` may hold.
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

-- Every registered key's value a stored string holds (shared: read it only).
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
        -- The first part a key has decides: this file never writes one twice.
        if spec ~= nil and not seen[key] then
            seen[key] = true
            out[key] = OPTIONS.read(spec, raw)
        end
    end
    OPTIONS.parsed[stored] = out
    OPTIONS.parsedCount = OPTIONS.parsedCount + 1
    return out
end

-- The options map, and whether this file may write it (a shape it did not write is read as
-- the default and never written over).
function OPTIONS.mapOf(store)
    local map = store ~= nil and store.options or nil
    if map == nil then return nil, true end
    if type(map) ~= "table" then return nil, false end
    return map, true
end

-- The values stored for a line, and its id: { [key] = value }, the defaults left out.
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

-- Store `value` as the line's `key` (already validated) and tell the listeners. Answers
-- true, false for a line or a store it cannot write, or `nil, "full"` past the bytes.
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

-- A set's ids, in the order they were added (a copy).
function OPTIONS.ids(lineId, key)
    local value = OPTIONS.valuesOf(lineId)[key]
    local out = {}
    for i, id in ipairs(value and value.list or {}) do out[i] = id end
    return out
end

-- Add `id` to the line's set `key`, or take it out; nil with `on` false empties the set.
function OPTIONS.setId(lineId, key, id, on)
    local spec = OPTIONS.specs[key]
    local current = OPTIONS.valuesOf(lineId)[key] or { list = {}, set = {} }
    local list = {}
    if id == nil and on == false then return OPTIONS.write(lineId, key, { list = list, set = {} }) end
    id = whole(id, 1, spec.high)
    if id == nil or type(on) ~= "boolean" then return false end
    if (current.set[id] == true) == on then return true end
    -- A left-out recipe the book no longer has goes at this write: it holds no place under the cap.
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

--- Register a route option `key` (a lower-case word) for every profession: `spec.kind`
--- "flag" (true or false), "count" (a whole number from `spec.min` to `spec.max`) or
--- "word" (one of `spec.words`, `{ [word] = true }`), `spec.default` one it may hold, and
--- `spec.solves` true where it changes which route is solved. Answers whether it took.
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

--- One route option of a line: its stored value, else its default; nil for a key no file
--- registered (the two sets have their own calls).
function BBB:LevelingRouteOption(lineId, key)
    local spec = type(key) == "string" and OPTIONS.specs[key] or nil
    if spec == nil or spec.kind == "ids" then return nil end
    local value = OPTIONS.valuesOf(lineId)[key]
    if value == nil then return spec.default end
    return value
end

--- Set one route option of a line; its default stores nothing. Answers true, false for a
--- key, a value or a line it cannot store, or `nil, "full"`; the leveling listeners hear
--- "options" after a change.
function BBB:LevelingSetRouteOption(lineId, key, value)
    local spec = type(key) == "string" and OPTIONS.specs[key] or nil
    if spec == nil or spec.kind == "ids" or not OPTIONS.valid(spec, value) then return false end
    return OPTIONS.write(lineId, key, value)
end

--- The recipes the player left out of a line's route: spell ids, in the order left out.
function BBB:LevelingStruck(lineId) return OPTIONS.ids(lineId, "out") end

--- Leave a recipe out of a line's route (`struck` true) or put it back; a nil spell with
--- `struck` false puts every one back. Answers true, false, or `nil, "cap", sentence` past
--- the cap.
function BBB:LevelingSetStruck(lineId, spellId, struck)
    return OPTIONS.setId(lineId, "out", spellId, struck)
end

--- The items a line's route buys ready-made and never makes: item ids, in the order chosen.
function BBB:LevelingBuyReady(lineId) return OPTIONS.ids(lineId, "buy") end

--- Buy an item ready-made on a line's route (`buy` true), or let the route make it again;
--- a nil item with `buy` false lets it make every one. Answers as LevelingSetStruck does.
function BBB:LevelingSetBuyReady(lineId, itemId, buy)
    return OPTIONS.setId(lineId, "buy", itemId, buy)
end

--- Every option of a line that changes which route is solved, as one short string in key
--- order ("" where all are at their defaults): a set as its count and a checksum of its
--- sorted ids, any other value as itself.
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
-- One trial per craft of a book recipe, at the skill read when its cast starts or, where
-- the craft before it in the same profession still waits for its outcome then, at that
-- craft's skill plus its outcome. A craft that succeeded waits for its outcome, read at
-- every event this file hears: a point is the line's rank one higher within
-- OUTCOME_SECONDS of the craft; a miss is the rank unmoved once the outcome is surely in (a
-- later craft succeeded, or OUTCOME_SECONDS passed). An unmoved read before then may be
-- stale and settles nothing. A trial that cannot be settled cleanly is dropped, never
-- guessed: a rank one higher only past OUTCOME_SECONDS (a vein mined since), a skill that
-- fell or rose by more than one, a read that did not answer. No point is won at the rank
-- cap, so a cast there is no trial.

local cast = nil      -- the craft in flight: { line, spell, recipe, skill, maxRank, boost, guid, after }
local pending = nil   -- the craft that succeeded and waits for its outcome, with doneAt
local landed = nil    -- what hears a craft's own point (the rank ceiling's line, below)

-- The game reports a craft's point within a frame or two of its success, and every book
-- recipe casts for seconds, so a later craft's success comes after it.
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

-- Read the waiting craft's outcome. `certain`: a later craft succeeded, so its point, had
-- there been one, has landed. The craft in flight after it in the same profession takes
-- its skill from it, or goes with it where it is dropped.
local function settle(self, certain)
    local trial = pending
    if trial == nil then return end
    local rank = self:LevelingSkill(trial.line)
    local gain = rank ~= nil and rank - trial.skill or nil
    local now = frameNow()
    local late = trial.doneAt ~= nil and now ~= nil and now - trial.doneAt > OUTCOME_SECONDS
    if gain == 0 and not late and not certain then return end
    pending = nil
    -- A point read long after the craft may be a vein's.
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

-- A cast of a book recipe began. `fromBegin`: TRADE_SKILL_CRAFT_BEGIN, which names no
-- cast, so it opens a trial only where no cast is in flight.
local function onCastStart(self, spellId, guid, fromBegin)
    local spell = whole(spellId, 1, SPELL_MAX)
    if spell == nil then return end
    local recipe, lineId = bookRecipe(spell)
    if recipe == nil then return end
    guid = text(guid)
    if fromBegin and cast ~= nil then return end
    -- The same cast told twice (its BEGIN and its START).
    if sameCast(spell, guid) then
        if cast.guid == nil then cast.guid = guid end
        return
    end
    -- A cast that never succeeded is no trial.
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
    -- A point reported before its craft's success.
    settle(self, false)
end

local function onCastStopped(spellId, guid)
    local spell = whole(spellId, 1, SPELL_MAX)
    if spell ~= nil and sameCast(spell, text(guid)) then cast = nil end
end

--- The tally of crafts in a line at a boost rank (the character's current one when
--- `rank` is nil): `{ crafts, points, expected, variance, misses, surprises, rank }`,
--- `expected` the summed predicted chance and `variance` the summed p(1-p); or nil.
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

-- The first skill a recipe is green at: the floor of its yellow and grey's midpoint. The one
-- band the colour check and the route's green rule both read.
local function greenAt(yellow, grey)
    return math.floor((yellow + grey) / 2)
end

local function bandAgrees(skill, yellow, grey, difficulty)
    if skill >= grey then return difficulty == GREY end
    if skill < yellow then return difficulty == ORANGE end
    if skill >= greenAt(yellow, grey) then return difficulty == GREEN end
    return difficulty == YELLOW
end

--- The first skill a recipe of yellow `yellow` and grey `grey` is green at.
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
    -- Nothing comparable yet: the same window may give its colours later.
    if result.checked == 0 and result.greyChecked == 0 then return end
    coloursAt[lineId] = state
    -- A mismatch stands for the session until a later check of that recipe agrees.
    local mismatched = {}
    for spell in pairs(colours[lineId] and colours[lineId].mismatched or {}) do
        mismatched[spell] = true
    end
    for spell, agrees in pairs(verdicts) do mismatched[spell] = (not agrees) or nil end
    result.mismatched = mismatched
    colours[lineId] = result
    announce("colour", lineId)
end

--- This session's last check of the book's colours against the open window for the
--- line: `{ checked, agree, mismatched = { [spellId] = true }, greyAgree, greyChecked, at }`,
--- the counts that check's own and `mismatched` every recipe of the session whose latest
--- check disagreed; or nil where no window of this character's own was read with a colour
--- to compare.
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
-- This file's one act, and it only ever stops spending: the batch the Leveling page's
-- Craft press started is stopped through CraftAdapter.lua's `BBB:CraftStopBatch`, which
-- stops that batch and no other, once the skill reaches the point it was started to (the
-- step's last point, the rank ceiling or the route's end). One batch at a time, in memory.
local STOP = { watch = nil, said = nil, n = 0 }

--- Watch batch `serial` (casting `spellId`) in book line `lineId` until the skill there
--- reaches `at`; `why` is "step", "rank" or "end". Answers whether it is watched.
function BBB:LevelingWatchBatch(lineId, at, why, serial, spellId)
    local id = whole(tonumber(lineId), 1, LINE_MAX)
    local skill = whole(at, 1, SKILL_MAX)
    if id == nil or skill == nil or whole(serial, 1, EPOCH_MAX) == nil then return false end
    if BBB.LEVELING_CRAFT_STOP_ENABLED == false then return false end
    STOP.watch = { line = id, at = skill, why = why, serial = serial,
        spell = whole(spellId, 1, SPELL_MAX) }
    return true
end

-- The player's cast of anything but the watched recipe: the batch is no longer the one the press
-- started, so nothing is watched.
function STOP.other(spellId)
    local w = STOP.watch
    if w ~= nil and (w.spell == nil or whole(spellId, 1, SPELL_MAX) ~= w.spell) then STOP.watch = nil end
end

--- The last batch stopped this session, `{ line, at, why, n }` (`n` counts the stops), or nil.
function BBB:LevelingBatchStopped()
    return STOP.said
end

-- The client build a refused stop is kept for: a new build may take the stop, and is asked again.
function STOP.build()
    local info = global("GetBuildInfo")
    if info == nil then return 0 end
    local ok, _, build = pcall(info)
    return ok and whole(tonumber(readable(build)), 1, LEVELING_BUILD_MAX) or 0
end

--- Keep, for this character, that the game refused the stop on the running client build, so a
--- reload asks for none either. Answers whether it was kept.
function BBB:LevelingNoteStopRefused()
    local store = BBB.LevelingStore(true)
    if store == nil then return false end
    store.stopRefused = STOP.build()
    return true
end

--- Whether the game refused the stop for this character on the running client build, and the
--- build that refusal was kept for (nil for none).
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
-- Per recipe key, what the Leveling route's Craft press added to the craft queue for one batch
-- (`queued`, newest last): `key|line:to:added:after`, the book line, the skill the step's
-- points end at, the press's crafts still on the row and the count the row should stand at,
-- both lowered by each craft of the recipe the queue counts down. Once the batch has its
-- outcome, the skill there reaches `to` or the line's next press comes, the press's crafts still
-- on the row go off the queue; a row the player changed since is left as it stands.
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

-- A craft of `spellId` the queue counts down: the row stands one lower, the press's own
-- crafts first. Plan-lane crafts are the task's, as the queue reads them.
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

--- The Craft press put `added` crafts of recipe key `key` on the craft queue for book line
--- `lineId`'s step, whose points end at skill `to`, the row then standing at `after`. Kept so
--- that what it leaves goes off the queue once the step is done. Answers whether it was kept.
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
            -- The press's earlier crafts stay its own where the row stood as it left it.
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

--- What the Craft press has on the queue for recipe key `key`: `line, to, added, after`, or nil.
function BBB:LevelingQueued(key)
    for _, value in ipairs(QUEUED.list(false) or {}) do
        local m = QUEUED.parse(value)
        if m ~= nil and m.key == key then return m.line, m.to, m.added, m.after end
    end
    return nil
end

--- Take off the craft queue what the Craft press put there and is left over: each step's
--- crafts once the skill in its line reaches the step's end, and, for book line `lineId`, those
--- of every key the set `keep` does not name. Nothing while a batch is under way. Answers how
--- many crafts went.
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
-- One chat line where a craft of a held route's current step, or of what that step makes
-- first, leaves the carried bags without what one more craft of the step takes while the
-- step still owes points. It is read at the bags' first settle after the craft's success,
-- and where that craft could have given the step's last point only once the point had time
-- to land, so a step's natural end says nothing; a judgment that would come more than
-- LATE_SECONDS after the craft is dropped. Said once a step for the session, by its key, in
-- memory, and told again only once the step changes. Never while the Leveling page or the step
-- banner shows that step, which say it already. It reads no price, writes nothing and moves
-- nothing.
local RUN = { armed = {}, said = {}, frame = nil, heard = false, LINE_CHARS = 100, NAME_CHARS = 8,
    SLOTS_MAX = 400, QTY_MAX = 1000, LATE_SECONDS = 30 }

-- What a book recipe makes, and how many a craft.
function RUN.output(recipe)
    local o = type(recipe) == "table" and recipe.output or nil
    if type(o) ~= "table" then return nil end
    return whole(o.item or o[1], 1, ITEM_MAX), whole(o.qty or o[2], 1, RUN.QTY_MAX)
end

-- What the step makes first, by the item made: a painted step's own side crafts (none where
-- it lists none), else the recipes of its profession this character knows that make one of
-- its materials, outside the recipes the player left out and the items bought ready-made.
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

-- The current step of the route held for a line, as the step banner reads it: never a solve,
-- a walk or a price. Nil for no route held, a gap or a step the book does not carry.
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

-- What the carried bags hold of each item, or nil where a slot cannot be read plainly.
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

-- The material one more craft of the step lacks most, where it lacks any (a material the step
-- makes first counts what the bags could make of it, one level down, and then its own material
-- is the one lacking); false where the bags hold enough; nil where they cannot be read.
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

-- A name the client gave, as plain text a chat line may carry, or nil.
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

-- `s` held to `n` characters, the last of them an ellipsis.
function RUN.cut(s, n)
    if RUN.chars(s) <= n then return s end
    local out = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if #out >= n - 1 then break end
        out[#out + 1] = ch
    end
    return table.concat(out) .. "…"
end

-- The line, the recipe's name and then the material's cut where a long pair of names would
-- take it past the chat budget; nil where a name cannot be read.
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

-- Whether the Leveling page or the step banner shows this step on screen now.
function RUN.shown(self, lineId, key)
    if ask(self.LevelingPageShows, self, lineId) == true then return true end
    local ui = BBB.UI
    local read = type(ui) == "table" and ui.LevelingBannerShows or nil
    if not callable(read) then return false end
    local ok, line, shownKey = pcall(read)
    return ok and line == lineId and shownKey == key
end

-- The step read again at the settle: answers whether a line was said.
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

-- The player's craft of a book recipe succeeded: each held route whose current step it is,
-- or makes something for, waits for the bags.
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
            -- A step that changed since the line was said is told afresh.
            if RUN.said[lineId] ~= nil and RUN.said[lineId] ~= run.key then RUN.said[lineId] = nil end
            run.at = frameNow()
            RUN.armed[lineId] = run
        end
    end
    RUN.listen(next(RUN.armed) ~= nil)
end

-- Every event this file hears while a step waits; `settled` the bags' own. One line a turn.
function RUN.check(self, settled)
    local now, told = frameNow(), false
    for lineId, run in pairs(RUN.armed) do
        if settled then run.bags = true end
        local skill, maxRank = self:LevelingSkill(lineId)
        -- A craft that could have given the step's last point waits for that point to land.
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
-- One chat line as a craft's own point lands on the rank's ceiling, where one more craft of that
-- recipe would still have given points: there it gives none, and the game does not say so. The same
-- as Mining, Herbalism, Skinning or Fishing reaches it, whose points no recipe gives. Once a ceiling
-- for the session, with or without a route; never while the Leveling page shows that profession or the
-- step banner's own step owes that rank, which say it already, and never at the profession's own cap.
local CEILING = { said = {}, ranks = {}, GATHERERS = { 182, 186, 356, 393 } }

--- How the rank past skill `ceiling` is had where no trainer teaches it: "book", the item that
--- teaches it and its name (nil until the game has named it), or "quest"; nil where a trainer does,
--- one that showed this character that rank included.
function BBB:LevelingRankSource(lineId, ceiling)
    ceiling = whole(ceiling, 1, SKILL_MAX)
    local rank = ceiling ~= nil and math.floor(ceiling / PLACE.RANK_STEP) + 1 or nil
    if rank == nil or not callable(self.LevelingBookRankSource) or self:LevelingRankFact(lineId, rank) ~= nil then
        return nil
    end
    local kind, item = self:LevelingBookRankSource(lineId, rank)
    local name = item ~= nil and RUN.itemName(item) or nil
    -- Asking for the name loads it, and the page is painted again when it comes.
    if item ~= nil and name == nil then ask(self.CraftReagentName, self, { itemId = item }) end
    return kind, item, name
end

--- What to do for the rank past `ceiling` where no trainer teaches it, as a clause: `read "Expert
--- Cookbook" to pass 150.`; nil where a trainer does.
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

-- Whether the page shows the profession, or the banner does and says the rank past `ceiling` is next: its
-- current step owes it, or the route ended there and waits on nothing else. A route's own end is the rank
-- trained, and there a banner that knows no trainer's word for the next one goes and says nothing.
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
    -- No rank past it in the book, as for a rogue's Poisons: nothing to train.
    if (ask(self.LevelingBookRanks, self, lineId) or {})[math.floor(ceiling / PLACE.RANK_STEP) + 1] == nil then
        return
    end
    if not CEILING.shown(self, lineId, ceiling) then
        local words = CEILING.text(self, lineId, ceiling)
        if words == nil or not callable(self.Print) or not pcall(self.Print, self, words) then return end
    end
    CEILING.said[lineId] = ceiling
end

-- A craft's own point, landed: `trial` as the tally watched it.
function CEILING.crafted(self, trial)
    if trial.skill + 1 ~= trial.maxRank or (chanceAt(trial.maxRank, trial.recipe) or 0) <= 0 then return end
    CEILING.reached(self, trial.line, trial.maxRank)
end

landed = CEILING.crafted

-- The gatherers' ranks as they stand; with `moved`, one point risen onto the ceiling since is told.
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

-- Every edge first reads the waiting craft's outcome (`settle`), which is all a skill change
-- asks.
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
    -- Any failure or interruption ends the watch: a stop is made only in a batch that ran on.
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
    -- Heard only while a step waits for the bags (`RUN.listen`); the wait is read below.
    BAG_UPDATE_DELAYED = function() end,
}

local UNIT_EVENTS = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED" }
local PLAIN_EVENTS = { "SKILL_LINES_CHANGED", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE" }
local TRAINER_EVENTS = { "TRAINER_SHOW", "TRAINER_UPDATE", "TRAINER_SERVICE_INFO_NAME_UPDATE",
    "TRAINER_CLOSED" }

-- An event the client's own table confirms; without that table, never: the cast start
-- already opens a trial, so this edge is only a second witness.
local function confirmedEvent(name)
    local valid = api("C_EventUtils", "IsEventValid")
    if valid == nil then return false end
    local ok, answer = pcall(valid, name)
    return ok and answer == true
end

-- The trainer edges only where the client publishes the reads they drive.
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
            -- Where they stood before the first point of the session.
            if next(CEILING.ranks) == nil then pcall(CEILING.gathered, BBB) end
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
        -- The merchant's reads are asked when its window opens: a client without them
        -- reads nothing there.
        pcall(frame.RegisterEvent, frame, "MERCHANT_SHOW")
        pcall(frame.RegisterEvent, frame, "MERCHANT_UPDATE")
        if confirmedEvent("TRADE_SKILL_CRAFT_BEGIN") then
            pcall(frame.RegisterEvent, frame, "TRADE_SKILL_CRAFT_BEGIN")
        end
    end
end
