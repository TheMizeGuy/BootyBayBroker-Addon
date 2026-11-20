-- LevelingObserve.lua — what the game's own windows have shown this character about its
-- professions, for the leveling route (WoW Forever only): its skill in each profession the
-- book carries, what a trainer asks and charges for each recipe it lists (a class trainer
-- for Poisons alone), a tally of crafts
-- against the skill-up law the route assumes, and a check of the book's colours against
-- the open profession window.
-- It only reads. It never selects, filters or buys at a trainer and never crafts; a
-- trainer is read as the player's own filter shows it. No timer and no chat line: every
-- read happens inside an event on one private frame. `BootyBayBrokerCharDB.leveling` is a
-- per-character cache nothing uploads, exports or hands to the desktop app.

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

local SUBTABLES = { "trainer", "visit", "tally", "held", "target" }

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
--- five sub-tables where they are absent, for a write that has something to write.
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
-- is marked), and `top` is the highest skill among those. Parses are kept per stored
-- string, the cache started again past a handful.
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
        spell = whole(tonumber(spell), 1, SPELL_MAX)
        skill = whole(tonumber(skill), 0, SKILL_MAX)
        fee = whole(tonumber(fee), 0, FEE_MAX)
        if spell == nil or skill == nil or fee == nil or bySpell[spell] ~= nil then return nil end
        if older and fresh == nil then fresh = #list end
        local entry = { spell = spell, skill = skill, fee = fee, fresh = fresh == nil }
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

-- The services the open trainer lists, each `{ name, skillName, skill, fee, spell, line }`;
-- whether the window lists every service; and whether a row's name had not loaded. The
-- window lists every service only where the player's filter shows the available and the
-- unavailable ones (where the client cannot say, a row of the unavailable kind is the
-- witness) and every row was read and told apart: a row read only in part, or whose name
-- two recipes share, may be a recipe the list then lacks.
local function trainerServices()
    local count = whole(ask(global("GetNumTrainerServices")), 0, 100000)
    local infoOf = global("GetTrainerServiceInfo")
    local reqOf = global("GetTrainerServiceSkillReq")
    local costOf = global("GetTrainerServiceCost")
    if count == nil or infoOf == nil or reqOf == nil or costOf == nil then
        return {}, false, false
    end
    local tipOf = api("C_TooltipInfo", "GetTrainerService")
    local rows, unavailable, unread, unnamed = {}, false, false, false
    for index = 1, math.min(count, MAX_SERVICES) do
        local okInfo, name, kind = pcall(infoOf, index)
        kind = okInfo and text(kind) or nil
        if not okInfo then
            unread = true
        elseif kind ~= "header" then
            name = text(name)
            if kind == "unavailable" then unavailable = true end
            local spell, lineId = nil, nil
            if tipOf then
                local okTip, data = pcall(tipOf, index)
                local id = okTip and type(data) == "table" and whole(data.id, 1, SPELL_MAX) or nil
                local recipe, line = bookRecipe(id)
                if recipe ~= nil then spell, lineId = id, line end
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
            local okCost, fee = pcall(costOf, index)
            fee = okCost and whole(fee, 0, FEE_MAX) or nil
            if name == nil and spell == nil then unnamed = true end
            if skill == nil or fee == nil or (name == nil and spell == nil) then
                unread = true
            else
                rows[#rows + 1] = { name = name, skillName = okReq and text(skillName) or nil,
                    skill = skill, fee = fee, spell = spell, line = lineId }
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
            end
        end
    end
    local filter = filterShowsAll()
    local full = unavailable and not unread and filter ~= false
    return rows, full, unnamed
end

-- Merge one visit's read of a line into its stored list: what this visit listed first, in
-- the window's order, then what an earlier visit listed and this one did not (the
-- player's filter may hide it), the first of those marked. Past the cap the oldest
-- entries go. An entry already at the widest the budget bills goes unmarked, so a marked
-- one is never wider: the reader then counts its group as the last visit's.
local function mergedTrainer(previous, entries)
    local out, seen = {}, {}
    local limit = maxTrainer()
    for group, list in ipairs({ entries, previous and previous.list or {} }) do
        local first = group == 2
        for _, entry in ipairs(list) do
            if #out >= limit then break end
            if not seen[entry.spell] then
                seen[entry.spell] = true
                local token = cell(entry.spell) .. ":" .. cell(entry.skill) .. ":"
                    .. cell(entry.fee)
                if first and #token < ENTRY_WIDEST then token = "0" .. token end
                first = false
                out[#out + 1] = token
            end
        end
    end
    return table.concat(out, ",")
end

-- Whether the last trainer read left a row whose name had not loaded: the name event
-- then reads the window again.
local trainerUnnamed = false

local function readTrainer(self)
    trainerUnnamed = false
    local kind = trainerKind()
    if kind == nil then return 0 end
    local byLine, order = {}, {}
    local services, full, unnamed = trainerServices()
    trainerUnnamed = unnamed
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
    if #order == 0 then return 0 end
    local now = serverNow()
    if now == nil then return 0 end
    local store = BBB.LevelingStore(true)
    local trainer, visit = part(store, "trainer"), part(store, "visit")
    if trainer == nil or visit == nil then return 0 end
    local written = 0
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
            announce("trainer", lineId)
        end
    end
    return written
end

--- What this character saw a trainer ask for a recipe: `skill, fee, at, fresh` (the skill
--- the trainer teaches it at, its fee in copper, when that line's trainer was last read,
--- and whether that last read listed it: where not, an earlier visit saw it, before `at`),
--- or nil.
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
-- changes. The default stores nothing; never evicted, and an item past the cap is refused.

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
--- item past LEVELING_BASIS_MAX_ITEMS, writing nothing.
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
    if items[id] == nil then
        local count = 0
        for _ in pairs(items) do count = count + 1 end
        if count >= LEVELING_BASIS_MAX_ITEMS then
            return nil, "cap", BBB.FormatLabel("CRAFT_LEVEL_BASIS_CAP",
                "At most %d items can differ from the rest.", LEVELING_BASIS_MAX_ITEMS)
        end
    end
    store = BBB.LevelingStore(true)
    if store == nil then return false end
    local value = store.basis or {}
    store.basis = value
    value.items = value.items or {}
    value.items[id] = basis
    return true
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

local function bandAgrees(skill, yellow, grey, difficulty)
    if skill >= grey then return difficulty == GREY end
    if skill < yellow then return difficulty == ORANGE end
    return difficulty == YELLOW or difficulty == GREEN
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

-- ── The private frame ───────────────────────────────────────────────────────

local function isPlayer(unit) return readable(unit) == "player" end

-- Every edge first reads the waiting craft's outcome (`settle`), which is all a skill change
-- asks.
local HANDLERS = {
    TRAINER_SHOW = function() readTrainer(BBB) end,
    TRAINER_UPDATE = function() readTrainer(BBB) end,
    TRAINER_SERVICE_INFO_NAME_UPDATE = function()
        if trainerUnnamed then readTrainer(BBB) end
    end,
    TRADE_SKILL_SHOW = function() checkColours(BBB) end,
    TRADE_SKILL_LIST_UPDATE = function() checkColours(BBB) end,
    SKILL_LINES_CHANGED = function() end,
    TRADE_SKILL_CRAFT_BEGIN = function(spellId) onCastStart(BBB, spellId, nil, true) end,
    UNIT_SPELLCAST_START = function(unit, guid, spellId)
        if isPlayer(unit) then onCastStart(BBB, spellId, guid, false) end
    end,
    UNIT_SPELLCAST_SUCCEEDED = function(unit, guid, spellId)
        if isPlayer(unit) then onCastSucceeded(BBB, spellId, guid) end
    end,
    UNIT_SPELLCAST_FAILED = function(unit, guid, spellId)
        if isPlayer(unit) then onCastStopped(spellId, guid) end
    end,
    UNIT_SPELLCAST_INTERRUPTED = function(unit, guid, spellId)
        if isPlayer(unit) then onCastStopped(spellId, guid) end
    end,
}

local UNIT_EVENTS = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED" }
local PLAIN_EVENTS = { "SKILL_LINES_CHANGED", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE" }
local TRAINER_EVENTS = { "TRAINER_SHOW", "TRAINER_UPDATE", "TRAINER_SERVICE_INFO_NAME_UPDATE" }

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
            if fine then fine = pcall(handler, ...) end
            if not fine then cast, pending = nil, nil end
        end)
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
        if confirmedEvent("TRADE_SKILL_CRAFT_BEGIN") then
            pcall(frame.RegisterEvent, frame, "TRADE_SKILL_CRAFT_BEGIN")
        end
    end
end
