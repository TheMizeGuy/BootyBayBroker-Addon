-- LevelingBook.lua — WoW Forever only: the reader over the recipe text
-- LevelingData_Camelot.lua leaves on BBB._levelingData (that file says how a line is
-- written). Pure data, no game API call, nothing done at load. A profession is decoded the
-- first time it is asked for and kept for the session, so every table handed out is
-- shared: read it, never change it. A line that cannot be read is skipped and counted on
-- its profession's `skipped`, never raised. Without the data every reader answers nil and
-- LevelingBookLines an empty list.
--
-- A reagent or output is { item = id, qty = n }, also readable as { id, n }. Every recipe
-- carries `cast`, its cast time in seconds.
local _, BBB = ...

local MAX_REAGENTS = 8
local MIN_COOLDOWN = 60
-- The cast time, in seconds, of a recipe line that writes none (compact.lua DEFAULT_CAST_MS).
local DEFAULT_CAST = 3

-- The memo, valid for one data table: a profession's decoded line (false where its
-- header cannot be read), the items, the stations and the spell index.
local memo = { source = nil, lines = {} }

local function book()
    local d = rawget(BBB, "_levelingData")
    if type(d) ~= "table" then return nil end
    if memo.source ~= d then
        memo = { source = d, lines = {} }
    end
    return d
end

-- A decimal whole number, or nil.
local function whole(text)
    if type(text) == "string" and #text <= 10 and text:find("^%d+$") then
        return tonumber(text)
    end
    return nil
end

local function positive(text)
    local n = whole(text)
    if n and n > 0 then return n end
    return nil
end

-- Seconds above 0 as a decimal ("3", "5.125"), or nil.
local function seconds(text)
    if #text > 10 or not (text:find("^%d+$") or text:find("^%d+%.%d+$")) then return nil end
    local n = tonumber(text)
    if n and n > 0 then return n end
    return nil
end

-- "item" or "itemxqty".
local function itemQty(text)
    local item, qty = text:match("^(%d+)x(%d+)$")
    if not item then item, qty = text, "1" end
    item, qty = positive(item), positive(qty)
    if not item or not qty then return nil end
    return { item = item, qty = qty, item, qty }
end

local function byItem(a, b) return a.item < b.item end

local function reagentsOf(text)
    if text:find("^,") or text:find(",$") or text:find(",,", 1, true) then return nil end
    local list, seen = {}, {}
    for cell in text:gmatch("[^,]+") do
        local p = itemQty(cell)
        if not p or seen[p.item] or #list >= MAX_REAGENTS then return nil end
        seen[p.item] = true
        list[#list + 1] = p
    end
    if #list == 0 then return nil end
    table.sort(list, byItem)
    return list
end

-- "item:skill[:flags[:spec[:level]]]", flags 1 bind on pickup, 2 reputation.
local function scrollOf(text)
    local f = {}
    for cell in (text .. ":"):gmatch("([^:]*):") do f[#f + 1] = cell end
    if #f < 2 or #f > 5 then return nil end
    local item, skill = positive(f[1]), whole(f[2])
    local flags, spec, level = whole(f[3] or "0"), whole(f[4] or "0"), whole(f[5] or "0")
    if not item or not skill or not flags or flags > 3 or not spec or not level then return nil end
    return {
        item = item, skill = skill, bop = flags % 2 == 1, rep = flags >= 2,
        spec = spec > 0 and spec or nil, level = level > 1 and level or nil,
    }
end

local function toolsOf(text)
    local list, last = {}, 0
    for cell in (text .. ","):gmatch("([^,]*),") do
        local id = positive(cell)
        if not id or id <= last then return nil end
        list[#list + 1] = id
        last = id
    end
    if #list == 0 then return nil end
    return list
end

-- One recipe line, or nil when any part of it cannot be read.
local function recipeOf(text)
    local f, n = {}, 0
    for word in text:gmatch("%S+") do
        n = n + 1
        f[n] = word
    end
    if n < 4 then return nil end
    local spell, yellow, grey = positive(f[1]), whole(f[2]), positive(f[3])
    if not spell or not yellow or not grey or yellow > grey then return nil end
    local reagents = reagentsOf(f[4])
    if not reagents then return nil end
    local r = { spell = spell, yellow = yellow, grey = grey, reagents = reagents }
    for i = 5, n do
        local tag, rest = f[i]:sub(1, 1), f[i]:sub(2)
        local value
        if tag == "a" and rest == "" and not r.auto then
            r.auto = true
            value = true
        elseif tag == "o" and not r.output then
            value = itemQty(rest)
            r.output = value
        elseif tag == "s" and not r.scroll then
            value = scrollOf(rest)
            r.scroll = value
        elseif tag == "f" and not r.station then
            value = positive(rest)
            r.station = value
        elseif tag == "p" and not r.place then
            value = positive(rest)
            r.place = value
        elseif tag == "t" and not r.tools then
            value = toolsOf(rest)
            r.tools = value
        elseif tag == "c" and not r.cooldown then
            value = positive(rest)
            if value and value < MIN_COOLDOWN then value = nil end
            r.cooldown = value
        elseif tag == "u" and rest == "" and not r.orphan then
            r.orphan = true
            value = true
        elseif tag == "m" and not r.minSkill then
            value = positive(rest)
            if value and value < 2 then value = nil end
            r.minSkill = value
        elseif tag == "k" and not r.cast then
            value = seconds(rest)
            r.cast = value
        end
        if value == nil then return nil end
    end
    r.cast = r.cast or DEFAULT_CAST
    return r
end

local function byBand(a, b)
    if a.yellow ~= b.yellow then return a.yellow < b.yellow end
    if a.grey ~= b.grey then return a.grey < b.grey end
    return a.spell < b.spell
end

local function decodeLine(lineId, text)
    local header, recipes, bySpell, skipped = nil, {}, {}, 0
    for row in text:gmatch("[^\n]+") do
        if not header then
            local child, cap, nameSpell = row:match("^(%d+) (%d+) (%d+)$")
            child, cap, nameSpell = positive(child), positive(cap), positive(nameSpell)
            if not child or not cap or not nameSpell then return false end
            header = { child = child, cap = cap, nameSpell = nameSpell }
        else
            local r = recipeOf(row)
            if r and not bySpell[r.spell] then
                bySpell[r.spell] = r
                recipes[#recipes + 1] = r
            else
                skipped = skipped + 1
            end
        end
    end
    if not header then return false end
    table.sort(recipes, byBand)
    return {
        id = lineId, child = header.child, cap = header.cap, nameSpell = header.nameSpell,
        recipes = recipes, bySpell = bySpell, skipped = skipped,
    }
end

local function lineOf(d, lineId)
    local cached = memo.lines[lineId]
    if cached == nil then
        local text = d[lineId]
        if type(text) ~= "string" then return nil end
        cached = decodeLine(lineId, text)
        memo.lines[lineId] = cached
    end
    return cached or nil
end

-- The parent lines whose text holds a header and at least one more line.
local function lineIds(d)
    local ids = {}
    for key, text in pairs(d) do
        if type(key) == "number" and key > 0 and key % 1 == 0 and type(text) == "string"
            and text:find("[^\n]\n+[^\n]") then
            ids[#ids + 1] = key
        end
    end
    table.sort(ids)
    return ids
end

function BBB:LevelingBookBuild()
    local d = book()
    if not d or type(d.build) ~= "string" or not d.build:find("^%d+%.%d+%.%d+%.%d+$") then return nil end
    return d.build
end

function BBB:LevelingBookLines()
    local d = book()
    if not d then return {} end
    return lineIds(d)
end

function BBB:LevelingBookLine(lineId)
    local d = book()
    if not d or type(lineId) ~= "number" then return nil end
    return lineOf(d, lineId)
end

function BBB:LevelingBookItem(itemId)
    local d = book()
    if not d or type(itemId) ~= "number" then return nil end
    if not memo.items then
        local items = {}
        local text = d.items
        if type(text) == "string" then
            for row in text:gmatch("[^\n]+") do
                local id, sell = row:match("^(%d+) (%d+)$")
                id, sell = positive(id), whole(sell)
                if id and sell and not items[id] then items[id] = { sell = sell } end
            end
        end
        memo.items = items
    end
    return memo.items[itemId]
end

function BBB:LevelingBookStation(key)
    local d = book()
    if not d or type(key) ~= "number" then return nil end
    if not memo.stations then
        local stations = {}
        local text = d.stations
        if type(text) == "string" then
            for row in text:gmatch("[^\n]+") do
                local id, item = row:match("^(%d+) (%d+)$")
                if not id then id = row:match("^(%d+)$") end
                id, item = positive(id), positive(item)
                if id and not stations[id] then stations[id] = { item = item } end
            end
        end
        memo.stations = stations
    end
    return memo.stations[key]
end

-- The index is read straight off the text (each recipe line opens with its spell), and a
-- hit is answered only once that profession's decoded line holds the spell.
function BBB:LevelingBookLineOfSpell(spellId)
    local d = book()
    if not d or type(spellId) ~= "number" then return nil end
    if not memo.spells then
        local index = {}
        for _, id in ipairs(lineIds(d)) do
            for spell in d[id]:gmatch("\n(%d+) ") do
                local n = whole(spell)
                if n and not index[n] then index[n] = id end
            end
        end
        memo.spells = index
    end
    local id = memo.spells[spellId]
    local line = id and lineOf(d, id)
    if line and line.bySpell[spellId] then return id end
    return nil
end

-- The recipe a teaching item teaches: an index read straight off the text (each item
-- follows an " s" tag), then the decoded line's recipe that names it. Shipped data names
-- no item twice.
function BBB:LevelingBookRecipeOfItem(itemId)
    local d = book()
    if not d or type(itemId) ~= "number" then return nil end
    if not memo.teaches then
        local index = {}
        for _, id in ipairs(lineIds(d)) do
            for item in d[id]:gmatch(" s(%d+):") do
                local n = positive(item)
                if n and not index[n] then index[n] = id end
            end
        end
        memo.teaches, memo.taught = index, {}
    end
    local id = memo.teaches[itemId]
    local line = id and lineOf(d, id)
    if not line then return nil end
    local taught = memo.taught[id]
    if taught == nil then
        taught = {}
        for _, r in ipairs(line.recipes) do
            local item = type(r.scroll) == "table" and r.scroll.item or nil
            if item ~= nil and taught[item] == nil then taught[item] = r end
        end
        memo.taught[id] = taught
    end
    local r = taught[itemId]
    if r == nil then return nil end
    return id, r
end
