-- WhoHasIt.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): the item tooltip's line for
-- who else of the player's characters of this side holds the item ("40 on Bankalt · 28 in your
-- bank"), and a row for each in the long form, a held Shift. The game answers nothing about another
-- character, so a count is as old as its last login. Soulbound copies, gear that comes in versions and
-- caged pets are left out. Other surfaces ask for the same words through BBB:OthersHoldText, which
-- counts what could be mailed: nothing that is up for auction.
local _, BBB = ...

local W = {
    DAY = 86400,
    -- Holders named on the line, and rows with Shift held.
    NAMED = 2, ROWS = 8,
    -- Reused at each fill: a hover is filled five times a second.
    people = {}, order = {}, first = {},
}

local function callable(value) return type(value) == "function" end

local function label(key, fallback) return BBB.LocaleLabel(key, fallback) end

local PLACES = {
    bags = function() return label("LOGISTICS_PLACE_BAGS", "bags") end,
    bank = function() return label("LOGISTICS_PLACE_BANK", "bank") end,
    mail = function() return label("LOGISTICS_PLACE_MAIL", "mailbox") end,
    auctions = function() return label("LOGISTICS_PLACE_AUCTIONS", "auctions") end,
}

function BBB:TooltipWhoOffered()
    return callable(self.OwnHolders) and callable(self.RegisterTooltipRows)
        and callable(self.TooltipKeyOffered) and self:TooltipKeyOffered()
end

local function grouped(count)
    local text = ("%.0f"):format(count)
    return callable(BBB.GroupDigits) and BBB.GroupDigits(text) or text
end

local function agoText(at)
    local now = BBB:ServerNow()
    if type(at) ~= "number" or type(now) ~= "number" or at > now then return nil, 0 end
    return BBB.AgeAgoText(now - at, { units = 1 }), now - at
end

-- WoW Forever's names carry a surname.
local function firstOf(name) return name:match("^(%S+)%s") or name end

-- False for gear that comes in versions and for caged pets, whose counts do not add up.
local function oneThing(itemId)
    local deals = BBB.MarketDeals
    return type(deals) == "table" and callable(deals.versionsDiffer) and not deals.versionsDiffer(BBB, itemId)
end

local function ownBank(itemId)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemCount or nil
    if not callable(read) then return 0 end
    local okAll, all = pcall(read, itemId, true, false, true)
    local okCarried, carried = pcall(read, itemId)
    all, carried = okAll and BBB.PlainValue(all) or nil, okCarried and BBB.PlainValue(carried) or nil
    if type(all) ~= "number" or type(carried) ~= "number" or all <= carried then return 0 end
    return all - carried
end

-- Over a stack in the bank the tooltip already shows that count.
local function inTheBank(bag)
    if bag == nil then return false end
    for _, carried in ipairs(BBB.Containers.carriedBags()) do
        if carried == bag then return false end
    end
    return true
end

-- Who holds it, most first: each `{ name, count, at, places }`, `at` the oldest reading behind the
-- count, and this one's bank as one without a name. `others`: what the other characters alone could
-- mail. Then OwnHolders' word on whether that is the answer.
local function holders(itemId, bag, others)
    local people, order = W.people, W.order
    for key in pairs(people) do people[key] = nil end
    for i = #order, 1, -1 do order[i] = nil end
    local rows, read = BBB:OwnHolders(itemId)
    for _, row in ipairs(rows) do
        local free = row.count - (row.bound or 0)
        if others and row.place == "auctions" then free = 0 end
        if free > 0 and type(row.character) == "string" and row.character ~= "" then
            local who = people[row.character]
            if who == nil then
                who = { name = row.character, count = 0, places = {} }
                people[row.character] = who
                order[#order + 1] = who
            end
            who.count = who.count + free
            who.places[#who.places + 1] = { place = row.place, count = free }
            if row.at and (who.at == nil or row.at < who.at) then who.at = row.at end
        end
    end
    local banked = not others and not inTheBank(bag) and ownBank(itemId) or 0
    if banked > 0 then order[#order + 1] = { count = banked } end
    table.sort(order, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return (a.name or "\255") < (b.name or "\255")
    end)
    return order, read
end

-- What each is called on a tooltip's line, set as `called`: a first name, or the whole name where
-- two characters of the list share one. A character may stand on it more than once.
local function nameThem(list)
    local seen = W.first
    for key in pairs(seen) do seen[key] = nil end
    for _, who in ipairs(list) do
        if who.name then
            local first = firstOf(who.name)
            if seen[first] == nil then seen[first] = who.name end
            if seen[first] ~= who.name then seen[first] = false end
        end
    end
    for _, who in ipairs(list) do
        if who.name then
            local first = firstOf(who.name)
            who.called = seen[first] and first or who.name
        end
    end
end

local function letter(byte)
    return byte ~= nil and (byte >= 128 or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122))
end

-- A line as it reads: a colour or an icon beside a name is no letter of it.
local function asRead(text)
    return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", "")
        :gsub("|T.-|t", " "):gsub("|A.-|a", " "))
end

-- Matches a whole word: "Al" is not in "Alchemy".
local function says(text, name)
    local from = 1
    while true do
        local at, stop = text:find(name, from, true)
        if at == nil then return false end
        if not letter(text:byte(at - 1)) and not letter(text:byte(stop + 1)) then return true end
        from = at + 1
    end
end

--- For other lines that name the player's characters.
function BBB:CallOwnCharacters(list) nameThem(list) end

local function textOf(line) return line:GetText() end

-- Whether the game filled the tooltip with this line: an item's name, or who made it, may be a holder's.
local function gamesOwn(data, text)
    for _, line in ipairs(data.lines) do
        if BBB.PlainValue(line.leftText) == text or BBB.PlainValue(line.rightText) == text then return true end
    end
    return false
end

-- Whether another addon's line, above ours, already names a holder.
local function namedAlready(tooltip, fill, list)
    local lines = fill.lines
    if type(lines) ~= "number" then return false end
    local ok, name = pcall(tooltip.GetName, tooltip)
    name = ok and BBB.PlainValue(name) or nil
    if type(name) ~= "string" then return false end
    for i = 1, math.min(lines, 60) do
        for _, side in ipairs({ "TextLeft", "TextRight" }) do
            local okText, text = pcall(textOf, rawget(_G, name .. side .. i))
            text = okText and BBB.PlainValue(text) or nil
            if type(text) == "string" and text ~= "" then
                local read = asRead(text)
                for _, who in ipairs(list) do
                    if who.name and says(read, firstOf(who.name)) then
                        local known, own = pcall(gamesOwn, fill.data, text)
                        if not (known and own) then return true end
                    end
                end
            end
        end
    end
    return false
end

local function entryOf(who)
    if who.name == nil then
        return BBB.FormatLabel("TOOLTIP_WHO_BANK", "%s in your bank", grouped(who.count))
    end
    local age, seconds = agoText(who.at)
    if age and seconds > W.DAY then
        return BBB.FormatLabel("TOOLTIP_WHO_HOLDS_AGED", "%s on %s, %s", grouped(who.count), who.called, age)
    end
    return BBB.FormatLabel("TOOLTIP_WHO_HOLDS", "%s on %s", grouped(who.count), who.called)
end

-- The first `most` of `list` as the line names them, then how many units the others hold ("+12"): each
-- entry counts items, so what stands for the rest does too.
local function lineOf(list, most)
    local parts, rest = {}, 0
    for i, who in ipairs(list) do
        if i <= most then parts[i] = entryOf(who) else rest = rest + who.count end
    end
    if rest > 0 then parts[#parts + 1] = "+" .. grouped(rest) end
    return table.concat(parts, BBB.JoinSeparator())
end

--- The player's other characters of this side that could mail `itemId`, as the tooltip's line names them
--- ("40 on Bankalt"), or nil for none. Second, OwnHolders' word on whether that is the answer: false
--- only while the stores are being read.
function BBB:OthersHoldText(itemId)
    if not callable(self.OwnHolders) or not oneThing(itemId) then return nil end
    local list, read = holders(itemId, nil, true)
    if #list == 0 then return nil, read end
    nameThem(list)
    return lineOf(list, W.NAMED), read
end

local function rowOf(who)
    if who.name == nil then return entryOf(who) end
    local join, parts = BBB.JoinSeparator(), { who.called }
    for _, held in ipairs(who.places) do
        local place = PLACES[held.place]
        parts[#parts + 1] = ("%s %s"):format(place and place() or held.place, grouped(held.count))
    end
    parts[#parts + 1] = agoText(who.at)
    return table.concat(parts, join)
end

--- The same with the one who holds the most alone by name ("40 on Bankalt · +17"), for a line that has no
--- room for two.
function BBB:OthersHoldShort(itemId)
    if not callable(self.OwnHolders) or not oneThing(itemId) then return nil end
    local list = holders(itemId, nil, true)
    if #list == 0 then return nil end
    nameThem(list)
    return lineOf(list, 1)
end

local function whoRows(tooltip, itemId, write, fill)
    if not BBB:TooltipWhoOffered() or not BBB:TooltipNewLineOn("who") or not oneThing(itemId) then return end
    local list = holders(itemId, fill.bag)
    if #list == 0 or namedAlready(tooltip, fill, list) then return end
    nameThem(list)
    write.foldsOut()
    if not fill.long then
        write.note(lineOf(list, W.NAMED), true)
        return
    end
    local rest = 0
    for i = W.ROWS + 1, #list do rest = rest + list[i].count end
    for i = 1, math.min(#list, W.ROWS) do write.note(rowOf(list[i]), true) end
    if rest > 0 then write.note("+" .. grouped(rest), true) end
end

if callable(BBB.RegisterTooltipRows) then
    BBB:RegisterTooltipRows(whoRows, "last")
    BBB:AddTooltipLine("who", function()
        local reach = BBB.BagAddons
        return type(reach) == "table" and callable(reach.tellsHolders) and reach.tellsHolders() == true
    end)
end
