-- WoW Forever: what disenchanting a piece brings, and whether this character can do it. Read by
-- link, because an item id loses the copy's bonuses.
local _, BBB = ...

local DISENCHANT = 13262

local function itemAPI(name)
    local items = _G.C_Item
    local fn = type(items) == "table" and items[name] or nil
    if type(fn) == "function" then return fn end
    if type(_G[name]) == "function" then return _G[name] end
end

-- Whether the item's own tooltip says it cannot be disenchanted, which covers items newer than the
-- shipped list. The second answer is true while the client still loads that tooltip.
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
-- false, says no answer could be read, so the piece is not known to be refused. `listed`: by the
-- shipped list alone, with no tooltip read, for a caller that asks whole before the answer counts.
function BBB:DisenchantBracket(id, link, listed)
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
                if listed then return row end
                local no, loading = gameRefuses(id, link)
                if loading then return false, true end
                if no == nil then return false, nil, true end
                return not no and row
            end
        end
    end
    return false
end

--- The average worth in copper of disenchanting one piece in `row`, before the auction house's cut:
--- `copper, whole, at, quote, basis`. `copper` covers only the priced materials, and `whole` says
--- whether that is all of them; the rest describe the oldest price used. `read(materialId)` answers
--- as `BBB:ItemUnitValue` does, and false for the unit ends the count.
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

--- What disenchanting this piece brings at the player's own price sources. `net` is after the
--- auction house's cut. Where a material has no price, `floor` replaces `net` and `gross`: it is
--- only enough to choose the word on a stack, never a figure to show. `parts` runs from the most
--- valuable down, `chance` in percent. False for a refused piece; nil where that is unknown, with
--- true beside it while the item loads.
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

--- Whether this character can disenchant, by the spell alone: the client's table asks no Enchanting
--- skill for any piece. One yes from any of the game's readings is enough; false only where every
--- reading the client has is a plain no, else nil.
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
