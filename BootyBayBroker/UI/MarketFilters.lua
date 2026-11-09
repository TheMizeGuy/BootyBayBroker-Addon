-- UI/MarketFilters.lua — the running client's own auction-house filters for the Market: the
-- set its house offers, in its order and its words. The modern house (WoW Forever, Retail,
-- MoP Classic) builds its Filter menu from C_AuctionHouse.GetFilterGroups(), so the Market
-- does too where the engine answers, and otherwise offers the set recorded for the client's
-- type; the legacy house (Classic Era, TBC) shows Level Range, a Rarity radio over
-- #ITEM_QUALITY_COLORS - 4 and Usable Items. Every caption is a function that reads the
-- client's global at call time, our locale key last. It reads no price.
--
--   UI.MarketFilterSet()  the set, or nil where neither the house nor a recorded type is
--     known: { house, source, typeName, levelRange = true, exactMatchByQuotes = true,
--     levelRangeTitle(), buttonLabel(), rarity, groups, defaults(), omitted }.
--     rarity is { kind = "radio" | "set", qualities, mask, defaultOn, category, title(),
--     label(q), allLabel(), index } or nil where the engine offers no quality; its section
--     stands before groups[index]. groups are { category, title(), filters = { { id, label(),
--     default = false, filter } } } with id "uncollected", "usable", "expansion" or
--     "upgrades". source is "engine", "vendored" or "client" (the legacy house's own
--     globals). The engine's answer and the legacy set are kept for the session; a recorded
--     set is asked again, so it gives way to the engine once that answers.
--   BBB:MarketFiltersDiff()  beside a modern house, the first place the engine's groups part
--     from the recorded set, or nil and why not.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local R = {}   -- every function and table of the file

-- The recorded type per house and game version, as UI/MarketCategories.lua keys its data.
R.TYPE_FOR = {
    modern = { forever = "camelot", retail = "mainline", mists = "classic_modern" },
    legacy = { ["classic-era"] = "classic_legacy_era", tbc = "classic_legacy_tbc" },
}
R.HOUSES = { "modern", "legacy" }

-- Enum.AuctionHouseFilter and Enum.AuctionHouseFilterCategory as the three modern clients
-- document them; the client's own Enum is read first.
R.FILTER_VALUES = {
    None = 0, UncollectedOnly = 1, UsableOnly = 2, CurrentExpansionOnly = 3, UpgradesOnly = 4,
    ExactMatch = 5, PoorQuality = 6, CommonQuality = 7, UncommonQuality = 8, RareQuality = 9,
    EpicQuality = 10, LegendaryQuality = 11, ArtifactQuality = 12, LegendaryCraftedItemOnly = 13,
}
R.CATEGORY_VALUES = { Uncategorized = 0, Equipment = 1, Rarity = 2 }

-- What each filter is to the Market: a fact it decides, or a quality. LegendaryCraftedItemOnly
-- is absent on purpose: no local fact decides it. ExactMatch is the search's quotes.
R.KIND = {
    UncollectedOnly = "uncollected", UsableOnly = "usable",
    CurrentExpansionOnly = "expansion", UpgradesOnly = "upgrades",
    PoorQuality = 0, CommonQuality = 1, UncommonQuality = 2, RareQuality = 3,
    EpicQuality = 4, LegendaryQuality = 5, ArtifactQuality = 6,
}
R.NAME_OF_ID = {
    uncollected = "UncollectedOnly", usable = "UsableOnly",
    expansion = "CurrentExpansionOnly", upgrades = "UpgradesOnly",
}

-- Each id's words on the modern house: the global its strings table holds, our key last.
R.MODERN_WORDS = {
    uncollected = { "AUCTION_HOUSE_FILTER_UNCOLLECTED_ONLY", "MARKET_FILTER_UNCOLLECTED" },
    usable = { "AUCTION_HOUSE_FILTER_USABLE_ONLY", "MARKET_FILTER_USABLE" },
    expansion = { "AUCTION_HOUSE_FILTER_CURRENTEXPANSION_ONLY", "MARKET_FILTER_EXPANSION" },
    upgrades = { "AUCTION_HOUSE_FILTER_UPGRADES_ONLY", "MARKET_FILTER_UPGRADES" },
}
-- A group's title by category name (AUCTION_HOUSE_FILTER_CATEGORY_STRINGS); Uncategorized
-- and a category the client names none for are "".
R.CATEGORY_WORDS = {
    Equipment = { "AUCTION_HOUSE_FILTER_CATEGORY_EQUIPMENT" },
    Rarity = { "AUCTION_HOUSE_FILTER_CATEGORY_RARITY", "MARKET_FILTER_RARITY" },
}

-- The engine's groups recorded per type, by enum name, for a client whose engine has not
-- answered: inferred from each family's own filter tables, never read from an engine
-- (addon/tests/fixtures/ah_filters, groupsInferred).
R.MAINLINE_GROUPS = {
    { "Uncategorized", "UncollectedOnly", "UsableOnly", "CurrentExpansionOnly" },
    { "Equipment", "UpgradesOnly" },
    { "Rarity", "PoorQuality", "CommonQuality", "UncommonQuality", "RareQuality",
        "EpicQuality", "LegendaryQuality", "ArtifactQuality" },
}
R.VENDORED = {
    camelot = R.MAINLINE_GROUPS,
    mainline = R.MAINLINE_GROUPS,
    classic_modern = {
        { "Uncategorized", "UncollectedOnly", "UsableOnly" },
        { "Rarity", "PoorQuality", "CommonQuality", "UncommonQuality", "RareQuality",
            "EpicQuality", "LegendaryQuality" },
    },
}

-- ITEM_QUALITY_COLORS' entries where the table cannot be read: Enum.ItemQuality's nine
-- values, keys 0..8, whose length is 8.
R.LEGACY_COLOR_LENGTH = 8
-- Qualities 0..8, every one on: what a set filters by default.
R.ALL_QUALITIES = 511

-- ── Reading the client ──────────────────────────────────────────────────────

-- Under pcall: `_G` can carry another addon's metatable.
local function readGlobal(name)
    return _G[name]
end

function R.global(name)
    local ok, value = pcall(readGlobal, name)
    if ok then return value end
    return nil
end

function R.named(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

function R.ours(key)
    local L = BBB.L
    if type(L) ~= "table" or key == nil then return nil end
    return R.named(L[key])
end

-- The client's words for `keys` = { global, our key }, at call time.
function R.say(keys)
    return R.named(R.global(keys[1])) or R.ours(keys[2])
end

local function indexOf(map, key)
    return map[key]
end

-- name -> value from the client's Enum where it publishes the name, the recorded value
-- otherwise; and value -> name.
function R.enum(field, recorded)
    local byName, byValue = {}, {}
    local enum = R.global("Enum")
    local live
    if type(enum) == "table" then
        local ok, answer = pcall(indexOf, enum, field)
        if ok and type(answer) == "table" then live = answer end
    end
    for name, value in pairs(recorded) do
        if live then
            local ok, answer = pcall(indexOf, live, name)
            if ok and type(answer) == "number" then value = answer end
        end
        byName[name] = value
        byValue[value] = name
    end
    return byName, byValue
end

-- The client's Enum does not change within a session, so each map is read once.
R.ENUMS = {}

function R.enumOnce(field, recorded)
    local maps = R.ENUMS[field]
    if not maps then
        local byName, byValue = R.enum(field, recorded)
        maps = { byName, byValue }
        R.ENUMS[field] = maps
    end
    return maps[1], maps[2]
end

function R.filterEnum()
    return R.enumOnce("AuctionHouseFilter", R.FILTER_VALUES)
end

function R.categoryEnum()
    return R.enumOnce("AuctionHouseFilterCategory", R.CATEGORY_VALUES)
end

-- The house the client reports, and the recorded type for it and the game version. Where the
-- house cannot be told, the version's own recorded house stands in.
function R.clientType()
    local okG, generation = pcall(BBB.AuctionGeneration, BBB)
    local okV, version = pcall(BBB.GetGameVersion, BBB)
    if not okG then generation = nil end
    if not okV then version = nil end
    local row = R.TYPE_FOR[generation]
    if row then return row[version], generation end
    for _, house in ipairs(R.HOUSES) do
        local typeName = R.TYPE_FOR[house][version]
        if typeName then return typeName, house end
    end
    return nil, nil
end

-- C_AuctionHouse.GetFilterGroups() as { { category, filters = { values } } }, or nil where
-- it is absent, raises, or answers no group with a number in it: away from the house the
-- engine may answer an empty list, which is no answer.
function R.readEngine()
    local ns = R.global("C_AuctionHouse")
    local read = type(ns) == "table" and ns.GetFilterGroups or nil
    if type(read) ~= "function" then return nil end
    local ok, answer = pcall(read)
    if not ok or type(answer) ~= "table" then return nil end
    local parsed, groups = pcall(R.parseEngine, answer)
    if not parsed or groups[1] == nil then return nil end
    return groups
end

function R.parseEngine(answer)
    local groups = {}
    for i = 1, #answer do
        local g = answer[i]
        if type(g) == "table" and type(g.category) == "number" and type(g.filters) == "table" then
            local list = {}
            for j = 1, #g.filters do
                if type(g.filters[j]) == "number" then list[#list + 1] = g.filters[j] end
            end
            if list[1] ~= nil then
                groups[#groups + 1] = { category = g.category, filters = list }
            end
        end
    end
    return groups
end

-- The recorded groups for a type, in the shape R.readEngine answers.
function R.vendored(typeName)
    local spec = R.VENDORED[typeName]
    if not spec then return nil end
    local filters = R.filterEnum()
    local categories = R.categoryEnum()
    local groups = {}
    for i, row in ipairs(spec) do
        local list = {}
        for k = 2, #row do list[#list + 1] = filters[row[k]] end
        groups[i] = { category = categories[row[1]], filters = list }
    end
    return groups
end

-- ── Words ───────────────────────────────────────────────────────────────────

-- A modern filter's caption: the house addon's own table while it is loaded, else the global
-- that table holds, else our key.
function R.modernWord(id)
    local strings = R.global("AUCTION_HOUSE_FILTER_STRINGS")
    if type(strings) == "table" then
        local value = R.filterEnum()[R.NAME_OF_ID[id]]
        local ok, word = pcall(indexOf, strings, value)
        if ok and R.named(word) then return word end
    end
    return R.say(R.MODERN_WORDS[id])
end

-- The plain quality name the house colours (ITEM_QUALITY<q>_DESC), or nil: a quality the
-- client names none for is never named here.
function R.qualityLabel(q)
    if type(q) ~= "number" then return nil end
    return R.named(R.global("ITEM_QUALITY" .. q .. "_DESC"))
end

R.MODERN_LABELS = {}
for id in pairs(R.MODERN_WORDS) do
    R.MODERN_LABELS[id] = function() return R.modernWord(id) end
end
R.TITLES = {}

-- A group's title, one function per category value.
function R.titleFor(category)
    local fn = R.TITLES[category]
    if fn then return fn end
    fn = function()
        local _, names = R.categoryEnum()
        local keys = R.CATEGORY_WORDS[names[category]]
        if not keys then return "" end
        return R.say(keys) or ""
    end
    R.TITLES[category] = fn
    return fn
end

R.WORDS = {
    modernLevelRange = function()
        return R.say({ "AUCTION_HOUSE_FILTER_DROP_DOWN_LEVEL_RANGE", "MARKET_FILTER_LEVEL_RANGE" })
    end,
    legacyLevelRange = function() return R.say({ "LEVEL_RANGE", "MARKET_FILTER_LEVEL_RANGE" }) end,
    modernButton = function() return R.say({ "FILTER", "MARKET_FILTER_BUTTON" }) end,
    legacyButton = function() return R.say({ "FILTERS", "MARKET_FILTERS" }) end,
    legacyRarity = function() return R.say({ "RARITY", "MARKET_FILTER_RARITY" }) end,
    legacyUsable = function() return R.say({ "USABLE_ITEMS", "MARKET_FILTER_USABLE_ITEMS" }) end,
    all = function() return R.say({ "ALL", "MARKET_FILTER_ALL" }) end,
    none = function() return "" end,
}

-- ── The set ─────────────────────────────────────────────────────────────────

function R.defaults()
    return {
        minLevel = 0, maxLevel = 0, usable = false, uncollected = false, upgrades = false,
        expansion = false, rarity = -1, qualities = R.ALL_QUALITIES,
    }
end

function R.maskOf(qualities)
    local mask = 0
    for _, q in ipairs(qualities) do mask = mask + 2 ^ q end
    return mask
end

function R.base(house, source, typeName)
    local legacy = house == "legacy"
    return {
        house = house, source = source, typeName = typeName,
        levelRange = true, exactMatchByQuotes = true,
        levelRangeTitle = legacy and R.WORDS.legacyLevelRange or R.WORDS.modernLevelRange,
        buttonLabel = legacy and R.WORDS.legacyButton or R.WORDS.modernButton,
        groups = {}, omitted = {}, defaults = R.defaults,
    }
end

-- The engine's groups (or the recorded ones) as the Market offers them: each named filter
-- a checkbox under its group's title, the qualities one set at the place their group
-- stands, and everything else left out and listed in `omitted`.
function R.offer(groups, source, typeName)
    local set = R.base("modern", source, typeName)
    local _, names = R.filterEnum()
    local seen, held, left, rarity = {}, {}, {}, nil
    for _, g in ipairs(groups) do
        local entry = { category = g.category, title = R.titleFor(g.category), filters = {} }
        local holdsQualities = false
        for _, value in ipairs(g.filters) do
            local kind = R.KIND[names[value]]
            if type(kind) == "string" and not seen[kind] then
                seen[kind] = true
                entry.filters[#entry.filters + 1] = {
                    id = kind, label = R.MODERN_LABELS[kind], default = false, filter = value,
                }
            elseif type(kind) == "number" then
                if not rarity then
                    rarity = { kind = "set", qualities = {}, defaultOn = true,
                        category = g.category, title = R.titleFor(g.category),
                        label = R.qualityLabel }
                end
                if not held[kind] then
                    held[kind] = true
                    rarity.qualities[#rarity.qualities + 1] = kind
                    holdsQualities = true
                end
            elseif type(kind) ~= "string" and not left[value] then
                left[value] = true
                set.omitted[#set.omitted + 1] = names[value] or value
            end
        end
        if entry.filters[1] ~= nil then set.groups[#set.groups + 1] = entry end
        if holdsQualities and not rarity.index then rarity.index = #set.groups + 1 end
    end
    if rarity then
        rarity.mask = R.maskOf(rarity.qualities)
        set.rarity = rarity
    end
    return set
end

-- AuctionFrameBrowse_OnLoad: All, then one radio per index = 0, #ITEM_QUALITY_COLORS - 4.
function R.legacy(typeName)
    local colors = R.global("ITEM_QUALITY_COLORS")
    local length, source = R.LEGACY_COLOR_LENGTH, "vendored"
    if type(colors) == "table" then
        length, source = #colors, "client"
    end
    local qualities = {}
    for q = 0, length - 4 do qualities[#qualities + 1] = q end
    local set = R.base("legacy", source, typeName)
    set.rarity = {
        kind = "radio", qualities = qualities, mask = R.maskOf(qualities),
        category = R.CATEGORY_VALUES.Uncategorized, title = R.WORDS.legacyRarity,
        label = R.qualityLabel, allLabel = R.WORDS.all, index = 1,
    }
    set.groups[1] = {
        category = R.CATEGORY_VALUES.Uncategorized, title = R.WORDS.none,
        filters = { { id = "usable", label = R.WORDS.legacyUsable, default = false } },
    }
    return set
end

function R.resolve()
    local typeName, house = R.clientType()
    if house == "legacy" then return R.legacy(typeName) end
    if house ~= "modern" then return nil end
    local engine = R.readEngine()
    if engine then return R.offer(engine, "engine", typeName) end
    local recorded = typeName and R.vendored(typeName)
    if recorded then return R.offer(recorded, "vendored", typeName) end
    return nil
end

local memo = nil

function UI.MarketFilterSet()
    if memo then return memo end
    local ok, set = pcall(R.resolve)
    if not ok then return nil end
    if set and set.source ~= "vendored" then memo = set end
    return set
end

-- ── The diagnostic ──────────────────────────────────────────────────────────

function R.list(values, names)
    local parts = {}
    for i, value in ipairs(values) do parts[i] = tostring(names[value] or value) end
    return table.concat(parts, ",")
end

function R.differ(n, field, ours, theirs)
    local echo = BBB.SafeEcho
    local function clean(v)
        local text = v == nil and "-" or tostring(v)
        if type(echo) == "function" then return echo(text, 120) end
        return text
    end
    return ("%d %s: %s / %s"):format(n, field, clean(ours), clean(theirs))
end

function R.compare(ours, theirs)
    local _, filterNames = R.filterEnum()
    local _, categoryNames = R.categoryEnum()
    local compared = 0
    for i = 1, math.max(#ours, #theirs) do
        local a, z = ours[i], theirs[i]
        if not a or not z then
            return R.differ(i, "group", a and categoryNames[a.category],
                z and (categoryNames[z.category] or z.category))
        end
        if a.category ~= z.category then
            return R.differ(i, "category", categoryNames[a.category],
                categoryNames[z.category] or z.category)
        end
        local wa, wz = R.list(a.filters, filterNames), R.list(z.filters, filterNames)
        if wa ~= wz then return R.differ(i, "filters", wa, wz) end
        compared = compared + #z.filters
    end
    return nil, compared
end

function BBB:MarketFiltersDiff()
    local okType, typeName, house = pcall(R.clientType)
    if not okType then return nil, "untyped" end
    if house == "legacy" then return nil, "legacy" end
    local recorded = house == "modern" and typeName and R.vendored(typeName) or nil
    if not recorded then return nil, "untyped" end
    local engine = R.readEngine()
    if not engine then return nil, "unread" end
    local ok, difference, compared = pcall(R.compare, recorded, engine)
    if not ok then return nil, "unread" end
    if difference then return difference end
    return nil, "match", compared
end
