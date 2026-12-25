-- SharedPeople.lua — WoW Forever only: what the shared list of trainers and vendors answers where none of
-- the player's characters met anybody (WhoSells.lua keeps those they met): who sells an item, who teaches
-- a recipe or a rank, and the nearest of them. FarmDocuments.lua says which list is in use, and
-- addon/tests/tools/world_services/FORMAT.md is its format. It stays the text it is and is searched one
-- question at a time, each answer kept, because reading all of it would cost a page a frame. It knows no
-- price, no name and no day, and nothing here runs at login, on an event or on a timer.
local _, BBB = ...

local D = BBB.FarmDocuments
local find, match, gmatch = string.find, string.match, string.gmatch

local CELLS = 10000
-- Skill points from one rank to the next.
local RANK_STEP = 75
local LETTER = { Alliance = "a", Horde = "h" }
local NOBODY = {}

local function ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if ok then return a, b end
    return nil
end

local function whole(value)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value < 1 or value > D.ID_MAX or value % 1 ~= 0 then return nil end
    return value
end

-- ── Reading the text ────────────────────────────────────────────────────────

-- The list in use for this character's side (`side`, its letter), with what was read of it: `people` by
-- npc id (false for one it cannot use), `sellers`, `taught`, `teachers` and `sold` the answers given (`sold`
-- until somebody else is met), `trades` the npc ids of a profession's trainers and `goods` where each item's
-- sellers stand, both read whole once asked.
local L = { text = nil }

local function listInUse()
    local text = ask("SharedPeopleText")
    local side = text ~= nil and LETTER[ask("GetUploadFaction") or ""] or nil
    if side == nil then return nil end
    if L.text ~= text or L.side ~= side then
        L = { text = text, side = side, people = {}, sellers = {}, taught = {}, teachers = {} }
    end
    return L
end

local function placesOf(field)
    local out = {}
    for i, spot in ipairs(D.split(field, ",")) do
        local p = D.split(spot, ":", 4)
        local map, x, y = D.int(p[1], 1, D.ID_MAX), D.int(p[2], 0, CELLS), D.int(p[3], 0, CELLS)
        if #p ~= 3 or map == nil or x == nil or y == nil then return nil end
        out[i] = { map = map, x = x / CELLS, y = y / CELLS }
    end
    return out
end

-- Where the line of person `npc` goes on after his number. The people of one answer come by rising
-- number, as their lines stand, so the search goes on from the last one found.
local function lineOf(list, npc)
    local key = "\nn;" .. npc .. ";"
    local from = list.npc ~= nil and list.npc < npc and list.at or 1
    local at = find(list.text, key, from, true)
    if at == nil and from > 1 then at = find(list.text, key, 1, true) end
    if at == nil then return nil end
    list.npc, list.at = npc, at
    return at + #key
end

-- Person `npc` as `{ does, line, places }`, `line` the skill line he teaches as the text writes it; nil where the
-- list has no line of his that reads, or he is the other side's.
local function personOf(list, npc)
    local who = list.people[npc]
    if who == nil then
        who = false
        local at = lineOf(list, npc)
        local side, does, line, spots = nil, nil, nil, nil
        if at ~= nil then side, does, line, spots = match(list.text, "^([^;\n]*);([^;\n]*);([^;\n]*);([^;\n]*)", at) end
        local places = (side == "n" or side == list.side) and placesOf(spots) or nil
        if places ~= nil then who = { does = does, line = line, places = places } end
        list.people[npc] = who
    end
    return who or nil
end

-- Goes over the people a line names from `at` on: each one's npc id as text and the marks behind it;
-- nobody without a line.
local function namedAt(list, at)
    return gmatch("," .. (at ~= nil and match(list.text, "^[^;\n]*", at) or ""), ",([0-9]+)([^,]*)")
end

-- Where the line of an item or a lesson names its people, or nil.
local function peopleAt(list, kind, id)
    local key = "\n" .. kind .. ";" .. id .. ";"
    local at = find(list.text, key, 1, true)
    return at and at + #key
end

-- Person `npc` where he has the letter `does` among his services.
local function doing(list, npc, does)
    local who = personOf(list, npc)
    return who ~= nil and find(who.does, does, 1, true) and who or nil
end

-- The place of every item's sellers, for a page that asks of a thousand rows.
local function goodsOf(list)
    if list.goods == nil then
        local text, goods = list.text, {}
        local at = find(text, "\ni;", 1, true)
        while at ~= nil do
            local id, after = match(text, "^([0-9]+);()", at + 3)
            local item = D.int(id, 1, D.ID_MAX)
            if item ~= nil then goods[item] = after end
            at = find(text, "\ni;", at + 3, true)
        end
        list.goods = goods
    end
    return list.goods
end

-- Every trainer's npc id by the skill line he teaches, as the text writes it.
local function tradesOf(list)
    if list.trades == nil then
        local text, trades = list.text, {}
        local at = find(text, "\nn;", 1, true)
        while at ~= nil do
            local npc, line = match(text, "^([0-9]+);[^;\n]*;[^;\n]*t[^;\n]*;([0-9]+);", at + 3)
            if npc ~= nil then
                local ids = trades[line] or {}
                ids[#ids + 1], trades[line] = tonumber(npc), ids
            end
            at = find(text, "\nn;", at + 3, true)
        end
        for _, ids in pairs(trades) do table.sort(ids) end
        list.trades = trades
    end
    return list.trades
end

-- The npc ids, rising, of those whose lessons hold the recipe `spell` and the rank past skill `rankAt`,
-- whichever is asked.
local function teachersOf(list, line, spell, rankAt)
    local asked = {}
    if spell ~= nil then asked[1] = { spell } end
    if rankAt ~= nil then
        asked[#asked + 1] = (ask("LevelingBookRanks", line) or NOBODY)[math.floor(rankAt / RANK_STEP) + 1] or NOBODY
    end
    local teach = nil
    for _, spells in ipairs(asked) do
        local some = {}
        for _, id in ipairs(spells) do
            for npc in namedAt(list, peopleAt(list, "l", id)) do
                npc = tonumber(npc)
                if teach == nil or teach[npc] then some[npc] = true end
            end
        end
        teach = some
    end
    local out = {}
    for npc in pairs(teach or NOBODY) do out[#out + 1] = npc end
    table.sort(out)
    return out
end

local function trainersAt(list, ids, teaches)
    local out = {}
    for _, npc in ipairs(ids) do
        for _, spot in ipairs((doing(list, npc, "t") or NOBODY).places or NOBODY) do
            out[#out + 1] = { npcID = npc, uiMapID = spot.map, x = spot.x, y = spot.y, teaches = teaches }
        end
    end
    return out
end

-- ── Who and where ───────────────────────────────────────────────────────────

--- Who of this character's side, or of neither, sells `itemId`: `{ npcID, uiMapID, x, y, few, other }`, one
--- entry a place, x and y fractions of the map, `few` where his supply is limited and `other` where it
--- costs something besides gold. Empty where the list knows nobody. Shared: read it, never change it.
function BBB:SharedSellersOf(itemId)
    local list, item = listInUse(), whole(itemId)
    if list == nil or item == nil then return NOBODY end
    local out = list.sellers[item]
    if out == nil then
        out = {}
        for id, marks in namedAt(list, (list.goods or NOBODY)[item] or peopleAt(list, "i", item)) do
            local npc = tonumber(id)
            local few, other = find(marks, "!", 1, true) ~= nil, find(marks, "*", 1, true) ~= nil
            for _, spot in ipairs((doing(list, npc, "v") or NOBODY).places or NOBODY) do
                out[#out + 1] = { npcID = npc, uiMapID = spot.map, x = spot.x, y = spot.y, few = few, other = other }
            end
        end
        if out[1] == nil then out = NOBODY end
        list.sellers[item] = out
    end
    return out
end

--- The trainers of profession `lineId`, as SharedSellersOf answers merchants, with `teaches`: true for
--- those the list says teach the recipe `spellId` and the rank past skill `rankAt`, whichever is asked;
--- false, and then every trainer of the profession, where it names nobody for it or neither is asked.
function BBB:SharedTrainersOf(lineId, spellId, rankAt)
    local list, line, spell, rank = listInUse(), whole(lineId), whole(spellId), whole(rankAt)
    if list == nil or line == nil then return NOBODY end
    local key = line .. ":" .. (spell or "") .. ":" .. (rank or "")
    local out = list.taught[key]
    if out == nil then
        out = (spell ~= nil or rank ~= nil) and trainersAt(list, teachersOf(list, line, spell, rank), true) or NOBODY
        if out[1] == nil and (spell ~= nil or rank ~= nil) then
            out = self:SharedTrainersOf(line)
        elseif out[1] == nil then
            out = trainersAt(list, tradesOf(list)[tostring(line)] or NOBODY, false)
        end
        list.taught[key] = out
    end
    return out
end

-- ── The nearest, past those met ─────────────────────────────────────────────

-- The nearest of `entries` that `passed` does not leave out, as a copy with its `yards`. One the client
-- gives no distance to, on another continent say, comes only where it gives none to anybody.
local function nearest(entries, passed)
    local best, bestYards = nil, nil
    for _, entry in ipairs(entries) do
        if not passed(entry) then
            local yards = ask("FarmPlaceYards", entry.uiMapID, entry.x, entry.y)
            if best == nil or (yards ~= nil and (bestYards == nil or yards < bestYards)) then
                best, bestYards = entry, yards
            end
        end
    end
    if best == nil then return nil end
    local out = {}
    for name, value in pairs(best) do out[name] = value end
    out.yards = bestYards
    return out
end

--- The nearest merchant of the list who sells `itemId` and whom no record of the player's own speaks for:
--- SharedSellersOf's entry with its `yards`, or nil. With `forGold` only one who asks nothing besides gold.
function BBB:SharedSeller(itemId, forGold)
    local entries = self:SharedSellersOf(itemId)
    if entries[1] == nil then return nil end
    return nearest(entries, function(entry)
        return forGold and entry.other or ask("SellerSays", entry.npcID, itemId, entry.few, entry.other) ~= nil
    end)
end

--- The nearest who keeps only a few of it and had none left when one of the player's characters met him,
--- with `at` and `name` of that meeting; nil where nobody did. `forGold` as in SharedSeller.
function BBB:SharedSellerOut(itemId, forGold)
    local entries = self:SharedSellersOf(itemId)
    if entries[1] == nil then return nil end
    local out = nearest(entries, function(entry)
        local says, refused = ask("SellerSays", entry.npcID, itemId, entry.few, entry.other)
        return forGold and entry.other or not (entry.few and says == false and not refused)
    end)
    if out ~= nil then out.at, out.name = ask("PersonMetAt", "s", out.npcID) end
    return out
end

--- Whether either of those would answer, for a list that asks it of every row.
function BBB:SharedSells(itemId)
    local list, item = listInUse(), whole(itemId)
    local at = list ~= nil and item ~= nil and goodsOf(list)[item] or nil
    if at == nil then return false end
    local met = ask("PeopleMetSerial")
    if list.met ~= met then list.sold, list.met = {}, met end
    local sold = list.sold[item]
    if sold == nil then
        sold = false
        for id, marks in namedAt(list, at) do
            local npc, few = tonumber(id), find(marks, "!", 1, true) ~= nil
            if doing(list, npc, "v") ~= nil then
                local says, refused = ask("SellerSays", npc, item, few, find(marks, "*", 1, true) ~= nil)
                if says == nil or (few and says == false and not refused) then sold = true break end
            end
        end
        list.sold[item] = sold
    end
    return sold
end

local function trainerMet(entry) return ask("PersonMetAt", "t", entry.npcID) ~= nil end

-- Whether a trainer is no answer to what was asked. One the list says teaches it gives way only to this
-- character's own reading of him where that says no: another may have known it already and not been shown it.
-- One who only might teach it is none once any of the player's characters met him, nor on another continent,
-- where the game says so (it gives no place at all in a dungeon): whom to ask nearby is the better advice.
local function noAnswer(entry, lineId, spellId, rankAt)
    if entry.teaches then return ask("LevelingTrainerDenies", lineId, entry.npcID, spellId, rankAt) == true end
    if trainerMet(entry) then return true end
    local _, far = ask("FarmPlaceYards", entry.uiMapID, entry.x, entry.y)
    return far == "far"
end

local function nobodyOut() return false end

--- The nearest trainer SharedTrainersOf names whom no record of the player's own speaks for, with his
--- `yards`; where those who teach it all have one, the nearest other of the profession on this continent;
--- else nil.
function BBB:SharedTrainer(lineId, spellId, rankAt)
    local entries = self:SharedTrainersOf(lineId, spellId, rankAt)
    if whole(spellId) == nil and whole(rankAt) == nil then return nearest(entries, nobodyOut) end
    local function passed(entry) return noAnswer(entry, lineId, spellId, rankAt) end
    local best = nearest(entries, passed)
    if best == nil and entries[1] ~= nil and entries[1].teaches then
        best = nearest(self:SharedTrainersOf(lineId), passed)
    end
    return best
end

--- Whether SharedTrainer would answer, for a list that asks it of every row.
function BBB:SharedTrains(lineId, spellId, rankAt)
    local entries = self:SharedTrainersOf(lineId, spellId, rankAt)
    if whole(spellId) == nil and whole(rankAt) == nil then return entries[1] ~= nil end
    local function anyOf(group)
        for _, entry in ipairs(group) do
            if not noAnswer(entry, lineId, spellId, rankAt) then return true end
        end
        return false
    end
    return anyOf(entries) or (entries[1] or NOBODY).teaches == true and anyOf(self:SharedTrainersOf(lineId))
end

--- Whether the list names the trainer `npcId` for any lesson.
function BBB:SharedTeaches(npcId)
    local list, npc = listInUse(), whole(npcId)
    if list == nil or npc == nil then return false end
    local teaches = list.teachers[npc]
    if teaches == nil then
        local from = find(list.text, "\nl;", 1, true)
        teaches = from ~= nil and find(list.text, "\nl;[0-9]+;[^;\n]*%f[0-9]" .. npc .. "%f[^0-9]", from) ~= nil
        list.teachers[npc] = teaches
    end
    return teaches
end

--- The nearest trainer of profession `lineId` on the map `uiMapID` whom nobody met and the list names for no
--- lesson, as SharedTrainer answers; or nil.
function BBB:SharedTrainerUntried(lineId, uiMapID)
    return nearest(self:SharedTrainersOf(lineId), function(entry)
        return entry.uiMapID ~= uiMapID or trainerMet(entry) or self:SharedTeaches(entry.npcID)
    end)
end

--- The skill line of the profession the list says the trainer `npcId` teaches, or nil.
function BBB:SharedTrainerLine(npcId)
    local list, npc = listInUse(), whole(npcId)
    local who = list ~= nil and npc ~= nil and doing(list, npc, "t") or nil
    return who ~= nil and D.int(who.line, 1, D.ID_MAX) or nil
end
