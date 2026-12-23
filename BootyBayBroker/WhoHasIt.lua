-- WhoHasIt.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): the item tooltip's line for
-- who else of the player's characters of this side holds the item ("40 on Bankalt · 28 in your
-- bank"), and a row for each in the long form, a held Shift. The game answers nothing about another
-- character, so a count is as old as its last login. Only what could be mailed counts, which leaves
-- out soulbound copies, gear that comes in versions and caged pets.
local _, BBB = ...

local W = {
    DAY = 86400,
    -- How many holders the line names, and how many rows the long form has.
    NAMED = 2, ROWS = 8,
    -- One item's holders, refilled at each fill: a hover is filled five times a second.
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

--- Whether this client can say it: Retail and WoW Forever, with the account's other characters.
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

-- The name a player calls a character by: WoW Forever's carry a surname after it.
local function firstOf(name) return name:match("^(%S+)%s") or name end

-- Whether one id of `itemId` is one thing everywhere, so counts of it add up: no gear that comes in
-- versions and no caged pet, on either client.
local function oneThing(itemId)
    local deals = BBB.MarketDeals
    return type(deals) == "table" and callable(deals.versionsDiffer) and not deals.versionsDiffer(BBB, itemId)
end

-- How many of the item lie in this character's bank, by the client's own count.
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

-- Whether (bag, slot) is one the character carries: over a stack in the bank its count is on it.
local function inTheBank(bag)
    if bag == nil then return false end
    for _, carried in ipairs(BBB.Containers.carriedBags()) do
        if carried == bag then return false end
    end
    return true
end

-- Who holds it, most first: each `{ name, count, at, places }`, `at` the oldest reading behind the
-- count, and this character's bank as one without a name.
local function holders(itemId, bag)
    local people, order = W.people, W.order
    for key in pairs(people) do people[key] = nil end
    for i = #order, 1, -1 do order[i] = nil end
    for _, row in ipairs((BBB:OwnHolders(itemId))) do
        local free = row.count - (row.bound or 0)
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
    local banked = not inTheBank(bag) and ownBank(itemId) or 0
    if banked > 0 then order[#order + 1] = { count = banked } end
    table.sort(order, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return (a.name or "\255") < (b.name or "\255")
    end)
    return order
end

-- What each is called on a tooltip's line, set as `called`: a first name, or the whole name where
-- two of the list share one.
local function nameThem(list)
    local seen = W.first
    for key in pairs(seen) do seen[key] = nil end
    for _, who in ipairs(list) do
        if who.name then
            local first = firstOf(who.name)
            seen[first] = (seen[first] or 0) + 1
        end
    end
    for _, who in ipairs(list) do
        if who.name then
            local first = firstOf(who.name)
            who.called = seen[first] == 1 and first or who.name
        end
    end
end

local function letter(byte)
    return byte ~= nil and (byte >= 128 or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122))
end

-- Whether `text` holds `name` as a word of its own: "Al" is not in "Alchemy".
local function says(text, name)
    local from = 1
    while true do
        local at, stop = text:find(name, from, true)
        if at == nil then return false end
        if not letter(text:byte(at - 1)) and not letter(text:byte(stop + 1)) then return true end
        from = at + 1
    end
end

--- The same for any list of the player's characters, `{ { name } }`, on another line.
function BBB:CallOwnCharacters(list) nameThem(list) end

local function textOf(line) return line:GetText() end

-- Whether one of the tooltip's first `lines` lines, which are not ours, already names a holder.
local function namedAlready(tooltip, lines, list)
    if type(lines) ~= "number" then return false end
    local ok, name = pcall(tooltip.GetName, tooltip)
    name = ok and BBB.PlainValue(name) or nil
    if type(name) ~= "string" then return false end
    for i = 1, math.min(lines, 60) do
        for _, side in ipairs({ "TextLeft", "TextRight" }) do
            local okText, text = pcall(textOf, rawget(_G, name .. side .. i))
            text = okText and BBB.PlainValue(text) or nil
            if type(text) == "string" and text ~= "" then
                for _, who in ipairs(list) do
                    if who.name and says(text, firstOf(who.name)) then return true end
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

local function whoRows(tooltip, itemId, write, fill)
    if not BBB:TooltipWhoOffered() or not BBB:TooltipNewLineOn("who") or not oneThing(itemId) then return end
    local list = holders(itemId, fill.bag)
    if #list == 0 or namedAlready(tooltip, fill.lines, list) then return end
    nameThem(list)
    write.foldsOut()
    -- Each entry counts items, so what stands for the rest says how many they hold, not how many they are.
    local most, rest = fill.long and W.ROWS or W.NAMED, 0
    for i = most + 1, #list do rest = rest + list[i].count end
    local more = rest > 0 and "+" .. grouped(rest) or nil
    if fill.long then
        for i = 1, math.min(#list, most) do write.note(rowOf(list[i]), true) end
        if more then write.note(more, true) end
        return
    end
    local parts = {}
    for i = 1, math.min(#list, most) do parts[i] = entryOf(list[i]) end
    parts[#parts + 1] = more
    write.note(table.concat(parts, BBB.JoinSeparator()), true)
end

if callable(BBB.RegisterTooltipRows) then
    BBB:RegisterTooltipRows(whoRows, "last")
    BBB:AddTooltipLine("who", function()
        local reach = BBB.BagAddons
        return type(reach) == "table" and callable(reach.tellsHolders) and reach.tellsHolders() == true
    end)
end
