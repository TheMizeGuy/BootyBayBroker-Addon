-- WoW Forever. What disenchanting a piece gives and brings, and whether this character can do
-- it. The link carries the copy's bonuses, which an item id loses.
local _, BBB = ...

local DISENCHANT = 13262

local function itemAPI(name)
    local items = _G.C_Item
    local fn = type(items) == "table" and items[name] or nil
    if type(fn) == "function" then return fn end
    if type(_G[name]) == "function" then return _G[name] end
end

-- Whether the game refuses to break an item down, by the line on its own tooltip (DestroyLocal.lua),
-- for an item newer than the shipped list: kept by id once it could be read, since every copy is
-- refused alike. Until then nil, and true beside it while the client still loads that tooltip. A client
-- that has no such line refuses nothing by it.
local refused = {}

local function gameRefuses(id, link)
    if refused[id] ~= nil then return refused[id] end
    local page = BBB.DestroyLocal
    if type(page) ~= "table" or type(page.linkRefused) ~= "function" then return false end
    local answer, why = page.linkRefused(link)
    if why == "absent" then return false end
    refused[id] = answer
    return answer, why == "loading"
end

-- A bracket, false for a refused copy, nil when only a measured yield can speak.
-- The second answer asks the existing item-data listener for a repaint. The third, true beside
-- false, says no answer could be read, so the piece is not known to be refused.
function BBB:DisenchantBracket(id, link)
    if self.NoDisenchant[id] then return false end
    if rawequal(link, nil) then return nil end
    link = BBB.PlainValue(link)
    if type(link) ~= "string" or tonumber(link:match("item:(%d+)")) ~= id then
        return false, nil, true
    end
    local info = itemAPI("GetItemInfo")
    if not info then return nil end
    local ok, name, _, quality, level, _, _, _, _, equip, _, _, class = pcall(info, link)
    if not ok then return false, nil, true end
    if rawequal(name, nil) then return nil, true end
    if rawequal(quality, nil) and rawequal(class, nil) and rawequal(equip, nil) then return nil end
    quality, class, equip = BBB.PlainValue(quality), BBB.PlainValue(class), BBB.PlainValue(equip)
    if quality == nil or class == nil or equip == nil then return false, nil, true end
    if (class ~= 2 and class ~= 4) or (quality ~= 2 and quality ~= 3 and quality ~= 4)
        or type(equip) ~= "string" or equip == "" or equip == "INVTYPE_NON_EQUIP_IGNORE" then
        return false
    end
    local detailed = itemAPI("GetDetailedItemLevelInfo")
    if detailed then
        local read, actual = pcall(detailed, link)
        if not read then return false, nil, true end
        if not rawequal(actual, nil) then level = actual end
    end
    if rawequal(level, nil) then return false, true end
    level = BBB.PlainValue(level)
    if type(level) ~= "number" or level ~= math.floor(level) then return false, nil, true end
    local rows = self.DisenchantBrackets[quality * 10 + class]
    if rows then
        for i = 1, #rows do
            local row = rows[i]
            if level >= row[1] and level <= row[2] then
                local no, loading = gameRefuses(id, link)
                if loading then return false, true end
                if no == nil then return false, nil, true end
                return not no and row
            end
        end
    end
    return false
end

--- What disenchanting one piece in `row` (BBB:DisenchantBracket's) brings on average before the
--- auction house's cut: `copper, whole, at, quote, basis`. `read(materialId)` prices a material
--- as BBB:ItemUnitValue answers; false for the unit ends the read in nil. `copper` is over the
--- materials that have a price, rounded once, half up; `whole` whether every one has; the rest
--- are the oldest price's stamp, quote and basis.
function BBB:DisenchantAverage(row, read)
    local sum, whole, oldest, lead, basis = 0, true, nil, nil, nil
    for i = 3, #row, 4 do
        local unit, figure, quote = read(row[i])
        if unit == false then return nil end
        if type(unit) == "number" and unit > 0 then
            sum = sum + unit * row[i + 1] * (row[i + 2] + row[i + 3])
            local at = self:QuoteFigureStamp(quote, figure)
            if oldest == nil or (at and at < oldest) then oldest, lead, basis = at, quote, figure end
        else
            whole = false
        end
    end
    -- The chance is in percent and the average amount half the sum of the least and the most.
    return math.floor((sum + 100) / 200), whole, oldest, lead, basis
end

--- What disenchanting the piece `link` names brings, off the player's own sources: `{ net,
--- gross, at, parts, skill }`. `gross` is the average worth of its materials in copper and `net`
--- that after the auction house's cut, both nil where any material has no price; `at` the oldest
--- price stamp used; `parts` each material as `{ itemId, chance (in percent), min, max, unit }`,
--- the most valuable first and one with no price (`unit` nil) last; `skill` the Enchanting skill
--- the piece asks, nil for every one: the client's own table (ItemDisenchantLoot.SkillRequired)
--- holds 0 for each. `floor`, in place of `net`, is what the materials with a price bring after the
--- cut: for the word on a stack alone (BagHighlight.lua), and no figure to show. False for a piece
--- the game refuses, by the shipped list or its own tooltip, or no bracket covers; nil where that
--- is not known, with a second answer, true, while the client still loads the item.
function BBB:DisenchantFigures(itemId, link)
    local id = tonumber((BBB.PlainValue(itemId)))
    if id == nil then return nil end
    local row, loading, unread = self:DisenchantBracket(id, link)
    if loading then return nil, true end
    if unread then return nil end
    if not row then return row end
    local units = {}
    local gross, whole, at = self:DisenchantAverage(row, function(material)
        local unit, basis, quote = self:OwnUnitValue(material)
        units[material] = unit
        return unit, basis, quote
    end)
    local parts, worths = {}, {}
    for i = 3, #row, 4 do
        local chance, least, most, unit = row[i + 1], row[i + 2], row[i + 3], units[row[i]]
        local worth = (unit or 0) * chance * (least + most)
        local place = #parts + 1
        while place > 1 and worth > worths[place - 1] do place = place - 1 end
        table.insert(worths, place, worth)
        table.insert(parts, place, { itemId = row[i], chance = chance, min = least, max = most,
            unit = unit })
    end
    local net = gross - math.floor(gross * self:AHPostVendorCutBps() / 10000)
    if not whole then return { floor = gross > 0 and net or nil, at = at, parts = parts } end
    return { net = net, gross = gross, at = at, parts = parts }
end

--- Whether this character can disenchant the piece: the one answer for the word on a stack, the
--- Destroy page and the bag value. True on any plain yes of the game's own readings: the spell
--- known, the spell in the spell book, any Disenchant spell known. False only where every one the
--- client has says a plain no, else nil. No piece asks a skill (BBB:DisenchantFigures).
function BBB:CanDisenchant(itemId, link)
    local book, banks = rawget(_G, "C_SpellBook"), rawget(_G, "Enum")
    if type(book) ~= "table" then book = {} end
    banks = type(banks) == "table" and banks.SpellBookSpellBank or nil
    local player = type(banks) == "table" and BBB.PlainValue(banks.Player) or nil
    local no, unread = false, false
    local function yes(reader, ...)
        if type(reader) ~= "function" then return false end
        local ok, raw = pcall(reader, ...)
        local answer = nil
        if ok then answer = BBB.PlainValue(raw) end
        if answer == false then no = true elseif answer ~= true then unread = true end
        return answer == true
    end
    if yes(book.IsSpellKnown or rawget(_G, "IsSpellKnown"), DISENCHANT)
        or yes(book.IsSpellInSpellBook, DISENCHANT, player, false)
        or yes(book.ContainsAnyDisenchantSpell) then
        return true
    end
    if unread or not no then return nil end
    return false
end
