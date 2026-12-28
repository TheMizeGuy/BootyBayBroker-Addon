-- WoW Forever: reads the recipe text of `LevelingData_Camelot.lua`. Decoded tables are kept and
-- shared, so never change one you are handed.
local _, BBB = ...

local find, match, gmatch = string.find, string.match, string.gmatch
local sort, unpack = table.sort, unpack

local MAX_REAGENTS = 8
local MIN_COOLDOWN = 60
-- Seconds, for a line that writes no cast time. Must match `DEFAULT_CAST_MS` in `compact.lua`.
local DEFAULT_CAST = 3

-- Holds for one data table; `lines` keeps false for a profession whose header cannot be read.
local memo = { source = nil, lines = {} }

local function book()
    local d = rawget(BBB, "_levelingData")
    if type(d) ~= "table" then return nil end
    if memo.source ~= d then
        memo = { source = d, lines = {} }
    end
    return d
end

local function whole(text)
    if type(text) == "string" and #text <= 10 and find(text, "^%d+$") then
        return tonumber(text)
    end
    return nil
end

local function positive(text)
    local n = whole(text)
    if n and n > 0 then return n end
    return nil
end

local function seconds(text)
    if #text > 10 or not (find(text, "^%d+$") or find(text, "^%d+%.%d+$")) then return nil end
    local n = tonumber(text)
    if n and n > 0 then return n end
    return nil
end

-- `positive` for text that a pattern has already found to be all digits.
local function digits(text)
    local n = #text <= 10 and text + 0 or 0
    if n > 0 then return n end
    return nil
end

-- "item" or "itemxqty".
local function itemQty(text)
    local item, x, qty = match(text, "^([0-9]+)(x?)([0-9]*)$")
    if not item or (x ~= "" and qty == "") then return nil end
    item, qty = digits(item), x == "" and 1 or digits(qty)
    if not item or not qty then return nil end
    return { item = item, qty = qty, item, qty }
end

local function toolsOf(text)
    local list, last = {}, 0
    for cell in gmatch(text .. ",", "([^,]*),") do
        local id = positive(cell)
        if not id or id <= last then return nil end
        list[#list + 1] = id
        last = id
    end
    if #list == 0 then return nil end
    return list
end

-- What follows the skill in a teaching item: "" or ":flags[:spec[:level[:faction:standing]]]".
-- Flags: 1 binds on pickup, 2 needs reputation, 4 Alliance only, 8 Horde only. A standing runs from
-- 5 Friendly to 8 Exalted.
local function gateOf(text)
    if text ~= "" and not find(text, "^:") then return nil end
    local f = {}
    for cell in gmatch(text, ":([^:]*)") do f[#f + 1] = cell end
    if #f > 5 or #f == 4 then return nil end
    local flags, spec, level = whole(f[1] or "0"), whole(f[2] or "0"), whole(f[3] or "0")
    if not flags or flags > 15 or not spec or not level then return nil end
    local bits = { flags % 2, math.floor(flags / 2) % 2, math.floor(flags / 4) % 2, math.floor(flags / 8) }
    if bits[3] == 1 and bits[4] == 1 then return nil end
    local faction, standing = positive(f[4]), whole(f[5])
    if f[4] ~= nil and (not faction or not standing or standing < 1 or standing > 8 or bits[2] ~= 1) then
        return nil
    end
    return {
        bop = bits[1] == 1, rep = bits[2] == 1, plain = flags < 4 and spec == 0 and level < 2 and not faction,
        spec = spec > 0 and spec or nil, level = level > 1 and level or nil,
        side = (bits[3] == 1 and "Alliance") or (bits[4] == 1 and "Horde") or nil,
        repFaction = faction, repStanding = faction and standing or nil,
    }
end

-- Runs `read` once per text. The answer is shared, so a recipe copies any table it takes.
local function remembered(read)
    return setmetatable({}, { __index = function(known, text)
        local value = read(text) or false
        known[text] = value
        return value
    end })
end

-- "item:skill", then the part that `gateOf` reads.
local function scrollOf(text, known)
    local item, skill, rest = match(text, "^([0-9]+):(%d+)(.*)$")
    item = item and digits(item)
    local gate = item and known.gate[rest]
    skill = item and known.number[skill]
    if not gate or not skill then return nil end
    if gate.plain then return { item = item, skill = skill, bop = gate.bop, rep = gate.rep } end
    return {
        item = item, skill = skill, bop = gate.bop, rep = gate.rep, spec = gate.spec, level = gate.level,
        side = gate.side, repFaction = gate.repFaction, repStanding = gate.repStanding,
    }
end

local function byItem(a, b) return a.item < b.item end

local reading = {}   -- one recipe's reagents while they are read

local function reagentsOf(text, known)
    local n, last, sorted, length = 0, 0, true, 0
    for cell in gmatch(text, "[^,]+") do
        local pair = known.pair[cell]
        if not pair or n == MAX_REAGENTS then return nil end
        local item, qty = pair[1], pair[2]
        if item > last then
            last = item
        else
            sorted = false
            for i = 1, n do
                if reading[i].item == item then return nil end
            end
        end
        n, length = n + 1, length + #cell + 1
        reading[n] = { item = item, qty = qty, item, qty }
    end
    -- Refuses an empty cell: an extra comma makes the text longer than its cells account for.
    if n == 0 or length ~= #text + 1 then return nil end
    local list = { unpack(reading, 1, n) }
    if not sorted then sort(list, byItem) end
    return list
end

local SIDES = { A = "Alliance", H = "Horde" }
local FIELDS = {
    a = "auto", c = "cooldown", f = "station", g = "side", k = "cast", m = "minSkill",
    o = "output", p = "place", s = "scroll", t = "tools", u = "orphan",
}

-- Nil when any part cannot be read; the line is then counted in `skipped`.
local function recipeOf(spell, yellow, grey, made, tags, known)
    local number = known.number
    spell, yellow, grey = digits(spell), number[yellow], number[grey]
    if not spell or not yellow or not grey or grey == 0 or yellow > grey then return nil end
    local reagents = reagentsOf(made, known)
    if not reagents then return nil end
    -- `output` and `cast` are nil here only to reserve room: nearly every recipe gets both.
    local r = { spell = spell, yellow = yellow, grey = grey, reagents = reagents, output = nil, cast = nil }
    for tag, rest in gmatch(tags, "(%S)(%S*)") do
        local field = FIELDS[tag]
        if not field or r[field] then return nil end
        local value
        if tag == "o" then
            value = itemQty(rest)
        elseif tag == "k" then
            value = known.cast[rest]
        elseif tag == "s" then
            value = scrollOf(rest, known)
        elseif tag == "t" then
            local held = known.tools[rest]
            if held then
                value = {}
                for i = 1, #held do value[i] = held[i] end
            end
        elseif tag == "g" then
            value = SIDES[rest]
        elseif tag == "a" or tag == "u" then
            value = rest == ""
        else
            value = number[rest]
            if value and ((tag == "c" and value < MIN_COOLDOWN) or (tag == "m" and value < 2)) then value = nil end
        end
        if not value or value == 0 then return nil end
        r[field] = value
    end
    if not r.cast then r.cast = DEFAULT_CAST end
    return r
end

local function byBand(a, b)
    if a.yellow ~= b.yellow then return a.yellow < b.yellow end
    if a.grey ~= b.grey then return a.grey < b.grey end
    return a.spell < b.spell
end

-- Captures the first four words of a line, the rest of it, and where the next line starts.
local RECIPE_LINE = "^[^%S\n]*([0-9]+)[^%S\n]+(%d+)[^%S\n]+(%d+)[^%S\n]+(%S+)([^\n]*)\n*()"

local function recipesOf(text)
    local recipes, bySpell, skipped = {}, {}, 0
    local known = { number = remembered(whole), pair = remembered(itemQty), cast = remembered(seconds),
        tools = remembered(toolsOf), gate = remembered(gateOf) }
    local n, last, sorted = 0, nil, true
    local pos, size = match(text, "^\n*[^\n]+\n*()"), #text
    while pos <= size do
        local spell, yellow, grey, made, tags, after = match(text, RECIPE_LINE, pos)
        local r = spell and recipeOf(spell, yellow, grey, made, tags, known)
        if r and not bySpell[r.spell] then
            bySpell[r.spell] = r
            n = n + 1
            recipes[n] = r
            if last and byBand(r, last) then sorted = false end
            last = r
        else
            skipped = skipped + 1
        end
        pos = after or match(text, "^[^\n]*\n*()", pos)
    end
    if not sorted then sort(recipes, byBand) end
    return recipes, bySpell, skipped
end

local RECIPE_KEYS = { recipes = true, bySpell = true, skipped = true }

-- False where the header cannot be read. The recipes are decoded only when one of `RECIPE_KEYS` is
-- first asked for, because some callers want the header alone.
local function lineFrom(lineId, text)
    local child, cap, nameSpell = match(match(text, "[^\n]+") or "", "^(%d+) (%d+) (%d+)$")
    child, cap, nameSpell = positive(child), positive(cap), positive(nameSpell)
    if not child or not cap or not nameSpell then return false end
    return setmetatable({ id = lineId, child = child, cap = cap, nameSpell = nameSpell }, {
        __index = function(line, key)
            if not RECIPE_KEYS[key] then return nil end
            local recipes, bySpell, skipped = recipesOf(text)
            setmetatable(line, nil)
            line.recipes, line.bySpell, line.skipped = recipes, bySpell, skipped
            return line[key]
        end,
    })
end

local function lineOf(d, lineId)
    local cached = memo.lines[lineId]
    if cached == nil then
        local text = d[lineId]
        if type(text) ~= "string" then return nil end
        cached = lineFrom(lineId, text)
        memo.lines[lineId] = cached
    end
    return cached or nil
end

local function lineIds(d)
    local ids = {}
    for key, text in pairs(d) do
        if type(key) == "number" and key > 0 and key % 1 == 0 and type(text) == "string"
            and text:find("[^\n]\n+[^\n]") then
            ids[#ids + 1] = key
        end
    end
    sort(ids)
    return ids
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

-- Every item a recipe of the book takes or makes, with what a vendor pays for it.
local function itemsOf(d)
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
    return memo.items
end

function BBB:LevelingBookItem(itemId)
    local d = book()
    if not d or type(itemId) ~= "number" then return nil end
    return itemsOf(d)[itemId]
end

--- The number of every item a recipe of the book takes or makes, written into the caller's array from
--- 1 in no order; answers how many.
function BBB:LevelingBookItems(into)
    local d, n = book(), 0
    if not d or type(into) ~= "table" then return 0 end
    for id in pairs(itemsOf(d)) do
        n = n + 1
        into[n] = id
    end
    return n
end

-- Read straight off the text, so no profession is decoded for it.
function BBB:LevelingBookReagent(itemId)
    local d = book()
    if not d or type(itemId) ~= "number" then return false end
    if not memo.reagents then
        local index = {}
        for _, id in ipairs(lineIds(d)) do
            for cells in d[id]:gmatch("\n%d+ %d+ %d+ ([%dx,]+)") do
                for item in ("," .. cells):gmatch(",(%d+)") do index[tonumber(item)] = true end
            end
        end
        memo.reagents = index
    end
    return memo.reagents[itemId] == true
end

-- Whether anybody makes `spell`, whose teaching item the game no longer gives out (a line's " u" tag): a
-- trainer may teach it yet, which one of the player's characters has to have seen or learned.
function BBB:LevelingBookStillMade(spell)
    local key = "s:" .. spell
    for _, one in ipairs({ { self.CraftKnownLineOf, key }, { self.LevelingTrainerFact, spell },
        { self.LevelingTrainerFeeSeenElsewhere, spell } }) do
        local ok, answer = pcall(one[1], self, one[2])
        if ok and answer ~= nil then return true end
    end
    local ok, others = pcall(self.CraftKnownBy, self, key)
    return ok and next(others) ~= nil
end

-- How many recipes of each profession take the item, `{ { line, recipes } }` with the most first, or
-- nil. Read off the text at every ask, so it is for a page and not for a list. A recipe that nobody
-- makes any more is no use of the item.
function BBB:LevelingBookUses(itemId)
    local d = book()
    if not d or type(itemId) ~= "number" then return nil end
    local uses, own = {}, ("%d"):format(itemId)
    local cell = "," .. own .. "[,x]"
    for _, id in ipairs(lineIds(d)) do
        local recipes = 0
        if d[id]:find(own, 1, true) then
            for spell, cells, rest in d[id]:gmatch("\n(%d+) %d+ %d+ ([%dx,]+)([^\n]*)") do
                if ("," .. cells .. ","):find(cell)
                    and (not rest:find(" u", 1, true) or self:LevelingBookStillMade(tonumber(spell))) then
                    recipes = recipes + 1
                end
            end
        end
        if recipes > 0 then uses[#uses + 1] = { line = id, recipes = recipes } end
    end
    table.sort(uses, function(a, b)
        if a.recipes ~= b.recipes then return a.recipes > b.recipes end
        return a.line < b.line
    end)
    return uses[1] ~= nil and uses or nil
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

-- `{ item, bop, items }`: the item to buy, whether it binds on pickup, and every item that serves,
-- the bought one first.
function BBB:LevelingBookTool(category)
    local d = book()
    if not d or type(category) ~= "number" then return nil end
    if not memo.tools then
        local tools = {}
        local text = d.tools
        if type(text) == "string" then
            for row in text:gmatch("[^\n]+") do
                local id, bop, rest = row:match("^(%d+) ([01]) (%d[%d ]*)$")
                id = positive(id)
                if id and not tools[id] then
                    local items, seen = {}, {}
                    for cell in rest:gmatch("%d+") do
                        local item = positive(cell)
                        if not item or seen[item] then
                            items = nil
                            break
                        end
                        seen[item] = true
                        items[#items + 1] = item
                    end
                    if items then tools[id] = { item = items[1], bop = bop == "1", items = items } end
                end
            end
        end
        memo.tools = tools
    end
    return memo.tools[category]
end

-- Items turned into others by their own Use, in a recipe's shape.
function BBB:LevelingBookConversions()
    local d = book()
    if not d then return {} end
    if not memo.conversions then
        local list, seen = {}, {}
        local text = d.conversions
        if type(text) == "string" then
            for row in text:gmatch("[^\n]+") do
                local spell, used, made = row:match("^(%d+) (%S+) (%S+)$")
                spell = positive(spell)
                local reagent, output = used and itemQty(used), made and itemQty(made)
                if spell and reagent and output and reagent.item ~= output.item and not seen[spell] then
                    seen[spell] = true
                    list[#list + 1] = { spell = spell, reagents = { reagent }, output = output }
                end
            end
        end
        memo.conversions = list
    end
    return memo.conversions
end

local function ranksOf(d)
    if not memo.ranks then
        local byLine, bySpell = {}, {}
        local text = d.ranks
        if type(text) == "string" then
            for row in text:gmatch("[^\n]+") do
                local line, rank, rest = row:match("^(%d+) (%d) ([%d ]+)$")
                line, rank = positive(line), whole(rank)
                if line and rank and rank >= 1 and rank <= 4 then
                    local spells = {}
                    for s in rest:gmatch("%d+") do spells[#spells + 1] = positive(s) end
                    byLine[line] = byLine[line] or {}
                    if byLine[line][rank] == nil then
                        byLine[line][rank] = spells
                        for _, s in ipairs(spells) do
                            if bySpell[s] == nil then bySpell[s] = { line = line, rank = rank } end
                        end
                    end
                end
            end
        end
        memo.ranks = { byLine = byLine, bySpell = bySpell }
    end
    return memo.ranks
end

--- `{ [rank] = { spell, ... } }`, from 1 Apprentice to 4 Artisan.
function BBB:LevelingBookRanks(lineId)
    local d = book()
    if not d or type(lineId) ~= "number" then return nil end
    return ranksOf(d).byLine[lineId]
end

function BBB:LevelingBookRankOf(spellId)
    local d = book()
    if not d or type(spellId) ~= "number" then return nil end
    local entry = ranksOf(d).bySpell[spellId]
    if entry == nil then return nil end
    return entry.line, entry.rank
end

-- Ranks no trainer teaches, by profession (First Aid, Cooking, Fishing): Expert from a book, the
-- item id here, and Artisan from a quest.
local RANK_SOURCES = {
    [129] = { [3] = 16084, [4] = "quest" },
    [185] = { [3] = 16072, [4] = "quest" },
    [356] = { [3] = 16083, [4] = "quest" },
}

--- Answers "book" and its item, or "quest"; nil for a rank trainers teach.
function BBB:LevelingBookRankSource(lineId, rank)
    local source = RANK_SOURCES[lineId] and RANK_SOURCES[lineId][rank] or nil
    if type(source) == "number" then return "book", source end
    return source
end

-- The index comes straight off the text, so a hit counts only once the decoded line holds the
-- spell.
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

--- The recipes of the profession `lineId` that cool down, `{ [spell] = seconds }`, read straight off
--- its text (a cooldown is a line's " c" tag), so that asking decodes no profession; nil for a line the
--- book does not have.
function BBB:LevelingBookCooldowns(lineId)
    local d = book()
    local text = d and type(lineId) == "number" and d[lineId] or nil
    if type(text) ~= "string" then return nil end
    memo.cooldowns = memo.cooldowns or {}
    local out = memo.cooldowns[lineId]
    if out == nil then
        out = {}
        for id, tag in text:gmatch("\n(%d+) [^\n]- c(%d+)") do
            local spell, long = positive(id), positive(tag)
            if spell and long and long >= MIN_COOLDOWN then out[spell] = long end
        end
        memo.cooldowns[lineId] = out
    end
    return out
end

--- A recipe in the shape of `CaptureCraftSchematics`'s rows, without the client's name; a fresh
--- table. `produces` is "target" for a recipe that makes no item: an enchant.
function BBB:LevelingBookRow(spellId)
    local lineId = self:LevelingBookLineOfSpell(spellId)
    local line = lineId and self:LevelingBookLine(lineId) or nil
    local r = line and line.bySpell[spellId] or nil
    if r == nil then return nil end
    local out = r.output
    local row = { key = "s:" .. ("%.0f"):format(spellId), recipeID = spellId, reagents = {},
        resultItemId = out and out.item or nil, resultQty = out and out.qty or nil,
        produces = out and "item" or "target" }
    for i, g in ipairs(r.reagents) do row.reagents[i] = { itemId = g.item, qty = g.qty } end
    return row, lineId
end

-- Indexed straight off the text (" s" opens a teaching item), so only the matching profession is
-- decoded.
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

-- The lines of the professions that make an item, lowest first, or nil: an index read straight off the
-- text (each product follows an " o" tag), so no profession is decoded for it.
function BBB:LevelingBookLinesMaking(itemId)
    local d = book()
    if not d or type(itemId) ~= "number" then return nil end
    if not memo.makes then
        local index = {}
        for _, id in ipairs(lineIds(d)) do
            for item in d[id]:gmatch(" o(%d+)") do
                local n = positive(item)
                if n then
                    local lines = index[n] or {}
                    if lines[#lines] ~= id then lines[#lines + 1] = id end
                    index[n] = lines
                end
            end
        end
        memo.makes, memo.made = index, {}
    end
    return memo.makes[itemId]
end

-- The recipes that make an item: those lines' decoded recipes that name it, `{ { line, recipe } }`,
-- or nil.
function BBB:LevelingBookRecipesMaking(itemId)
    local d, lines = book(), self:LevelingBookLinesMaking(itemId)
    if lines == nil then return nil end
    local made = memo.made[itemId]
    if made == nil then
        made = {}
        for _, id in ipairs(lines) do
            local line = lineOf(d, id)
            for _, r in ipairs(line and line.recipes or {}) do
                if r.output ~= nil and r.output.item == itemId then made[#made + 1] = { line = id, recipe = r } end
            end
        end
        memo.made[itemId] = made
    end
    return made[1] ~= nil and made or nil
end
