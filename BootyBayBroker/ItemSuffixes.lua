-- ItemSuffixes.lua — the one reader of WoW Forever's gear variants (ItemSuffixData_Camelot.lua,
-- the client's own tables as data). A green ("of the Bear") is its item id plus one bonus
-- list; the auction house keys it by the suffix that list names (an ItemNameDescription
-- id), and one suffix name is several bonus lists across items, so every read that goes
-- from a suffix back to a bonus list goes through the item's own set.
--
-- WoW Forever only (the manifest loads both files there alone). Every function is total:
-- a value it cannot read answers nil (or 0 for a count), never an error. The item index is
-- built on the first call that needs it, never at load.

local _, BBB = ...

local DATA = BBB._itemSuffixData
BBB._itemSuffixData = nil
if type(DATA) ~= "table" then DATA = {} end

local SUFFIX_OF_BONUS = type(DATA.suffixOfBonus) == "table" and DATA.suffixOfBonus or {}
local NAMES = type(DATA.names) == "table" and DATA.names or {}
-- Locales whose suffix text goes before the item's name, and what joins the two there:
-- Korean "성난 비전의 <name>", Chinese "智力之<name>" with no space.
local SUFFIX_FIRST = { koKR = " ", zhCN = "", zhTW = "" }

local index
local NONE = {}

local function whole(v, lo, hi)
    return type(v) == "number" and v == v and v == math.floor(v) and v >= lo and v <= hi
end

-- { itemSet = { [itemId] = set }, ids = { ascending item ids } }, each set
-- { suffixes = { ascending }, bonusOf = { [suffix] = bonus } }.
local function built()
    if index then return index end
    index = { itemSet = {}, ids = {} }
    local sets, items = DATA.sets, DATA.items
    if type(sets) ~= "table" or type(items) ~= "table" then return index end
    for i, text in ipairs(sets) do
        local set = { suffixes = {}, bonusOf = {} }
        if type(text) == "string" then
            for cell in text:gmatch("%d+") do
                local bonus = tonumber(cell)
                local suffix = SUFFIX_OF_BONUS[bonus]
                if suffix and set.bonusOf[suffix] == nil then
                    set.bonusOf[suffix] = bonus
                    set.suffixes[#set.suffixes + 1] = suffix
                end
            end
        end
        table.sort(set.suffixes)
        if type(items[i]) == "string" then
            for cell in items[i]:gmatch("%d+") do
                local id = tonumber(cell)
                if index.itemSet[id] == nil then
                    index.itemSet[id] = set
                    index.ids[#index.ids + 1] = id
                end
            end
        end
    end
    table.sort(index.ids)
    return index
end

local function setOf(itemId)
    if not whole(itemId, 1, 9999999) then return nil end
    return built().itemSet[itemId]
end

-- Whether the item comes in variants, or nil where the file loaded with no table: then no
-- item can be said to have none.
local function listed(itemId)
    if built().ids[1] == nil then return nil end
    return setOf(itemId) ~= nil
end

local function fill(into, list)
    local n = #list
    for i = 1, n do into[i] = list[i] end
    for i = #into, n + 1, -1 do into[i] = nil end
    return n
end

function BBB:ItemSuffixOfBonus(bonusId)
    if not whole(bonusId, 1, 99999) then return nil end
    return SUFFIX_OF_BONUS[bonusId]
end

function BBB:ItemSuffixBonus(itemId, suffix)
    local set = setOf(itemId)
    if set == nil or not whole(suffix, 1, 999999) then return nil end
    return set.bonusOf[suffix]
end

function BBB:ItemSuffixList(itemId, into)
    local set = setOf(itemId)
    local list = set and set.suffixes or NONE
    if type(into) ~= "table" then return 0 end
    return fill(into, list)
end

function BBB:ItemSuffixItemIds(into)
    if type(into) ~= "table" then return 0 end
    return fill(into, built().ids)
end

-- Whether the item comes in variants at all. Reads no item class, unlike ItemVersionKind:
-- the link readers ask it of every link that carries a bonus id.
function BBB:ItemRollsSuffixes(itemId)
    return listed(itemId)
end

local function gameLocale()
    local read = _G.GetLocale
    if type(read) ~= "function" then return "enUS" end
    local ok, locale = pcall(read)
    if not ok or type(locale) ~= "string" then return "enUS" end
    if locale == "enGB" then return "enUS" end
    return locale
end

-- Where the game's locale puts a variant's name in an item's full name (true: before the
-- item's name) and the text that joins the two.
function BBB:ItemSuffixOrder()
    local join = SUFFIX_FIRST[gameLocale()]
    if join ~= nil then return true, join end
    return false, " "
end

function BBB:ItemSuffixName(suffix)
    if not whole(suffix, 1, 999999) then return nil end
    local entry = NAMES[suffix]
    if type(entry) ~= "table" then return nil end
    local text = entry[gameLocale()]
    if type(text) ~= "string" or text == "" then text = entry.enUS end
    if type(text) ~= "string" or text == "" then return nil end
    return text
end

function BBB:ItemSuffixDataBuild()
    return type(DATA.build) == "string" and DATA.build or nil
end

local function itemApi(name)
    local ns = _G.C_Item
    local fn = type(ns) == "table" and ns[name] or nil
    if type(fn) ~= "function" then fn = _G[name] end
    if type(fn) ~= "function" then return nil end
    return fn
end

local function itemClass(itemId)
    local instant = itemApi("GetItemInfoInstant")
    if instant == nil then return nil end
    local ok, _, _, _, _, _, classID = pcall(instant, itemId)
    if not ok then return nil end
    return tonumber(classID)
end

local function classId(name, fallback)
    local enum = type(_G.Enum) == "table" and _G.Enum.ItemClass or nil
    local n = type(enum) == "table" and tonumber(enum[name]) or nil
    return n or fallback
end

function BBB:ItemVersionKind(itemId)
    if not whole(itemId, 1, 9999999) then return nil end
    if setOf(itemId) ~= nil then return "versions" end
    local pets = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if type(pets) == "table" and pets[itemId] then return "pet" end
    local class = itemClass(itemId)
    if class == nil then return nil end
    if class == classId("Battlepet", 17) then return "pet" end
    if class == classId("Weapon", 2) or class == classId("Armor", 4) then return "plain" end
    return "item"
end

function BBB:ItemVersionString(itemId, suffix)
    if not whole(itemId, 1, 9999999) then return nil end
    if suffix == nil or suffix == 0 then return "item:" .. itemId end
    local bonus = BBB:ItemSuffixBonus(itemId, suffix)
    if bonus == nil then return nil end
    return ("item:%d::::::::::::1:%d"):format(itemId, bonus)
end

function BBB:ItemVersionCompose(baseName, suffix)
    if type(baseName) ~= "string" or baseName == "" then return nil end
    local text = BBB:ItemSuffixName(suffix)
    if text == nil then return nil end
    local first, join = BBB:ItemSuffixOrder()
    if first then return text .. join .. baseName end
    return baseName .. join .. text
end

local function readName(arg)
    local byId = itemApi("GetItemNameByID")
    if byId ~= nil then
        local ok, name = pcall(byId, arg)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return nil
end

local function baseName(itemId)
    local name = readName(itemId)
    if name ~= nil then return name end
    local info = itemApi("GetItemInfo")
    if info == nil then return nil end
    local ok, value = pcall(info, itemId)
    if ok and type(value) == "string" and value ~= "" then return value end
    return nil
end

function BBB:ItemVersionName(itemId, suffix)
    if not whole(itemId, 1, 9999999) then return nil end
    local base = baseName(itemId)
    if base == nil then return nil end
    if suffix == nil or suffix == 0 then return base, true, nil end
    local str = BBB:ItemVersionString(itemId, suffix)
    if str == nil then return nil end
    local name, fromGame = readName(str), true
    if name == nil or name == base then
        name, fromGame = BBB:ItemVersionCompose(base, suffix), false
        if name == nil then return nil end
    end
    local tail
    if #name > #base + 1 and name:find(base, 1, true) == 1 and name:byte(#base + 1) == 32 then
        tail = name:sub(#base + 1)
    end
    return name, fromGame, tail
end

function BBB:ItemVersionOfLink(link)
    local C = BBB.Containers
    if type(C) ~= "table" or type(C.LinkVersionOf) ~= "function" then return nil, nil, "unreadable" end
    local ok, id, bonus, why = pcall(C.LinkVersionOf, link)
    if not ok then return nil, nil, "unreadable" end
    -- An item the table does not list comes in no variants: whatever its link carries, it
    -- is the plain item.
    if id == nil and (why == "many" or why == "suffix") then
        id = type(C.ParseItemLink) == "function" and C.ParseItemLink(link) or nil
        if id == nil then return nil, nil, "unreadable" end
        if listed(id) ~= false then return id, nil, why == "many" and "many" or "unknown" end
        bonus = 0
    end
    if id == nil then return nil, nil, "unreadable" end
    if bonus ~= 0 and listed(id) ~= false then
        local suffix = BBB:ItemSuffixOfBonus(bonus)
        if suffix ~= nil and BBB:ItemSuffixBonus(id, suffix) == bonus then return id, suffix, nil end
        return id, nil, "unknown"
    end
    local kind = BBB:ItemVersionKind(id)
    if kind == "plain" then return id, 0, nil end
    if kind == "item" then return id, nil, nil end
    if kind == "versions" then return id, nil, "needs_version" end
    if kind == "pet" then return id, nil, "pet" end
    return id, nil, "unreadable"
end
