-- WoW Forever. The link carries the copy's bonuses, which an item id loses.
local _, BBB = ...

local function itemAPI(name)
    local items = _G.C_Item
    local fn = type(items) == "table" and items[name] or nil
    if type(fn) == "function" then return fn end
    if type(_G[name]) == "function" then return _G[name] end
end

-- A bracket, false for a refused copy, nil when only a measured yield can speak.
-- The second answer asks the existing item-data listener for a repaint.
function BBB:DisenchantBracket(id, link)
    if self.NoDisenchant[id] then return false end
    if rawequal(link, nil) then return nil end
    link = BBB.PlainValue(link)
    if type(link) ~= "string" or tonumber(link:match("item:(%d+)")) ~= id then return false end
    local info = itemAPI("GetItemInfo")
    if not info then return nil end
    local ok, name, _, quality, level, _, _, _, _, equip, _, _, class = pcall(info, link)
    if not ok then return false end
    if rawequal(name, nil) then return nil, true end
    if rawequal(quality, nil) and rawequal(class, nil) and rawequal(equip, nil) then return nil end
    quality, class, equip = BBB.PlainValue(quality), BBB.PlainValue(class), BBB.PlainValue(equip)
    if (class ~= 2 and class ~= 4) or (quality ~= 2 and quality ~= 3 and quality ~= 4)
        or type(equip) ~= "string" or equip == "" or equip == "INVTYPE_NON_EQUIP_IGNORE" then
        return false
    end
    local detailed = itemAPI("GetDetailedItemLevelInfo")
    if detailed then
        local read, actual = pcall(detailed, link)
        if not read then return false end
        if not rawequal(actual, nil) then level = actual end
    end
    if rawequal(level, nil) then return false, true end
    level = BBB.PlainValue(level)
    if type(level) ~= "number" or level ~= math.floor(level) then return false end
    local rows = self.DisenchantBrackets[quality * 10 + class]
    if rows then
        for i = 1, #rows do
            local row = rows[i]
            if level >= row[1] and level <= row[2] then return row end
        end
    end
    return false
end
