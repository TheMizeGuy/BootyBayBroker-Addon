-- AHSeen.lua — Retail and WoW Forever: the cheapest listing past any bait among those the
-- auction house showed the player this session, kept in memory for the item tooltip alone
-- (BBB:AHSeenPrice). Two feeds: the answer to a per-item search of the addon's that the
-- player pressed or picked for (AHSearch.lua hands it here), and the game's own item and
-- commodity results on the page that shows them. A reading with no depth to tell a bait
-- by keeps nothing. Nothing here is saved, exported, uploaded, offered to peers, or read
-- by a quote, total, mark or other decision (a price alert's toast, PriceAlerts.lua, reads
-- it at one site), and nothing here sends an auction-house message: its client calls are
-- reads and post-hooks. What a goblin house shows is another market's: it goes to Blackwater.lua
-- and is never held here.

local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────

-- Read at call time. Off, nothing is kept and the reader answers nil.
BBB.AH_SEEN_ENABLED = BBB.AH_SEEN_ENABLED ~= false
-- Items and variants together. Past it a new one is not kept.
BBB.AH_SEEN_MAX_KEYS = BBB.AH_SEEN_MAX_KEYS or 50000
-- Limits on reading one page of the game's own results.
BBB.AH_SEEN_PAGE_MAX_ROWS = BBB.AH_SEEN_PAGE_MAX_ROWS or 200
BBB.AH_SEEN_WORK_BUDGET_MS = BBB.AH_SEEN_WORK_BUDGET_MS or 2

local function callable(value) return type(value) == "function" end

local function whole(value)
    value = tonumber(BBB.PlainValue(value))
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function count(value)
    value = tonumber(BBB.PlainValue(value))
    if value == 0 then return 0 end
    return whole(value)
end

local function field(object, name)
    if type(object) ~= "table" then return nil end
    local ok, value = pcall(function() return object[name] end)
    if ok then return BBB.PlainValue(value) end
    return nil
end

local function answer(object, method, ...)
    local fn = field(object, method)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, object, ...)
    if ok then return BBB.PlainValue(value) end
    return nil
end

local function auctionHouse()
    local ns = rawget(_G, "C_AuctionHouse")
    if type(ns) == "table" then return ns end
    return nil
end

local function frameClock()
    local precise = rawget(_G, "GetTimePreciseSec")
    if callable(precise) then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    local frame = rawget(_G, "GetTime")
    if callable(frame) then
        local ok, value = pcall(frame)
        if ok and type(value) == "number" then return value end
    end
    return 0
end

local function serverNow()
    local ok, value = pcall(BBB.ServerNow, BBB)
    return ok and whole(value) or nil
end

local function edition()
    if not callable(BBB.GetGameVersion) then return nil end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and (version == "retail" or version == "forever") then return version end
    return nil
end

-- `<region>/<realm key>`, or nil when it cannot be told.
local function marketKey()
    local ok, key = pcall(function()
        local region, faction = BBB:GetUploadRegionKey(), BBB:GetUploadFaction()
        if type(region) ~= "string" or (faction ~= "Alliance" and faction ~= "Horde") then
            return nil
        end
        local realm = BBB:GetRealmKey()
        if type(realm) ~= "string" or realm == "" then return nil end
        return region .. "/" .. realm
    end)
    if ok and type(key) == "string" then return key end
    return nil
end

-- "faction" at an auctioneer of the player's own faction, "other" at any other (neutral, or
-- unreadable), nil while no auction house is open.
local house = nil

local function readHouse()
    local read = rawget(_G, "UnitFactionGroup")
    if not callable(read) then return "other" end
    local okMine, mine = pcall(read, "player")
    local okTheirs, theirs = pcall(read, "npc")
    mine = okMine and BBB.PlainValue(mine) or nil
    theirs = okTheirs and BBB.PlainValue(theirs) or nil
    if (mine == "Alliance" or mine == "Horde") and theirs == mine then return "faction" end
    return "other"
end

-- ── What is held ────────────────────────────────────────────────────────────

-- `items[id]` and `variants[id][bonus]` are `{ unit, at, cheapest, single }`: copper for one unit, the
-- server time of the answer, the bait's own price where one was passed, and whether one listing was all
-- there was. One market at a time.
local held = { market = nil, count = 0, items = {}, variants = {} }

local function forget()
    held.count, held.items, held.variants = 0, {}, {}
end

local function holdFor(key)
    if held.market ~= key then
        forget()
        held.market = key
    end
end

-- Whether a reading may be kept now; answers the edition. On WoW Forever only the player's own
-- faction house counts, because any other is a different market. Retail has one market a realm.
local function keeping()
    if BBB.AH_SEEN_ENABLED ~= true or house == nil then return nil end
    local version = edition()
    if not version or (version == "forever" and house ~= "faction") then return nil end
    local key = marketKey()
    if not key then return nil end
    holdFor(key)
    return version
end

-- Weapons, armor, battle pets and profession equipment: their Retail listings differ by level,
-- bonus or species, so one price describes none of them. Must match `records.ownScanPriceable` in
-- ScanStore.lua.
local BLENDED_CLASSES = { [2] = true, [4] = true, [17] = true, [19] = true }

local function itemClassOf(itemId)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and field(items, "GetItemInfoInstant") or nil
    if not callable(read) then read = rawget(_G, "GetItemInfoInstant") end
    if not callable(read) then return nil end
    local ok, _, _, _, _, _, classId = pcall(read, itemId)
    return ok and count(classId) or nil
end

-- Whether one price can describe the item. A caged pet never qualifies.
local function describable(version, itemId)
    local variants = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if type(variants) == "table" and variants[itemId] then return false end
    if version ~= "retail" then return true end
    local classId = itemClassOf(itemId)
    return classId ~= nil and not BLENDED_CLASSES[classId]
end

-- 0 for the item itself, the bonus list a WoW Forever suffix stands for, or nil when the suffix is
-- unknown.
local function variantOf(version, itemId, suffix)
    if suffix == nil or suffix == 0 then return 0 end
    if version ~= "forever" or not callable(BBB.ItemSuffixBonus) then return nil end
    local ok, bonus = pcall(BBB.ItemSuffixBonus, BBB, itemId, whole(suffix))
    return ok and whole(bonus) or nil
end

local function keep(itemId, variant, unit, at, cheapest, single)
    local entry
    if variant == 0 then
        entry = held.items[itemId]
    else
        local set = held.variants[itemId]
        entry = set and set[variant]
    end
    if entry == nil then
        if held.count >= math.max(0, tonumber(BBB.AH_SEEN_MAX_KEYS) or 50000) then return false end
        held.count = held.count + 1
        entry = {}
        if variant == 0 then
            held.items[itemId] = entry
        else
            local set = held.variants[itemId] or {}
            held.variants[itemId] = set
            set[variant] = entry
        end
    end
    entry[1], entry[2], entry[3], entry[4] = unit, at, cheapest, single
    return true
end

-- Past a bait, the next price of another seller, then the bait's own; without a bait, the cheapest
-- price of another seller. nil when there are too few listings to tell, or only the player's own.
local function figureOf(result)
    if not callable(BBB.BaitLevelsOfSearchResult) then return nil end
    local ok, levels = pcall(BBB.BaitLevelsOfSearchResult, BBB, result)
    if not ok or type(levels) ~= "table" or type(levels[1]) ~= "table" then return nil end
    local okBait, bait = pcall(BBB.BaitOfLevels, BBB, levels)
    local cheapest = whole(levels[1].unit)
    if okBait and type(bait) == "table" then return whole(bait.wallCopper), cheapest end
    if callable(BBB.BaitSoleOfLevels) then
        local okSole, sole = pcall(BBB.BaitSoleOfLevels, BBB, levels)
        if okSole and type(sole) == "table" then return whole(sole.nextCopper), cheapest end
    end
    return cheapest
end

-- Whether other sellers have one listing in all. A row counts as the listings it stands for.
local function isSingle(rows)
    local listings = 0
    for _, row in ipairs(rows) do
        listings = listings + (whole(field(field(row, "sellers"), "count")) or 1)
    end
    return listings < 2
end

local keptListeners = {}

local function told(itemId, variant)
    for i = 1, #keptListeners do
        pcall(keptListeners[i], itemId, variant ~= 0 and variant or nil)
    end
end

local function note(version, itemId, suffix, result)
    local id = whole(itemId)
    if not id or not describable(version, id) then return false end
    local variant = variantOf(version, id, suffix)
    if variant == nil then return false end
    local unit, cheapest = figureOf(result)
    local at = serverNow()
    if not unit or not at then return false end
    local kept = keep(id, variant, unit, at, cheapest, isSingle(result.rows))
    if kept then told(id, variant) end
    return kept
end

-- Whether the open house is a neutral goblin one (WoW Forever), by the scanner's positive reading.
local function atGoblins()
    if BBB.AH_SEEN_ENABLED ~= true or house == nil or house == "faction"
        or not callable(BBB.BlackwaterNote) or not callable(BBB.IsNeutralAuctionHouse) then
        return false
    end
    local ok, neutral = pcall(BBB.IsNeutralAuctionHouse, BBB)
    return ok and neutral == true
end

-- A reading taken there, judged as any other and handed on.
local function toBlackwater(itemId, suffix, result)
    local id = whole(itemId)
    if not id or (suffix or 0) ~= 0 or not describable("forever", id) then return end
    local unit, at = figureOf(result), serverNow()
    if unit and at then BBB:BlackwaterNote(id, unit, at, result.rows) end
end

--- `fn(itemId, variant)` runs after a reading is kept; `variant` is nil for the item itself.
function BBB:RegisterAHSeenListener(fn)
    if not callable(fn) then return false end
    keptListeners[#keptListeners + 1] = fn
    return true
end

-- ── Feed 1: the addon's own searches ────────────────────────────────────────

--- AHSearch.lua hands over the answer to one search the player asked for. `suffix` is the one it
--- was searched under.
function BBB:AHSeenNoteSearch(itemId, suffix, result)
    if type(result) ~= "table" then return false end
    local version = keeping()
    if version then return note(version, itemId, suffix, result) end
    if atGoblins() then toBlackwater(itemId, suffix, result) end
    return false
end

-- ── Feed 2: the game's own results on the page that shows them ──────────────

-- Calls that take an item key first, then those that take an item id.
local KEY_CALLS = { "SendSearchQuery", "SendSellSearchQuery", "RefreshItemSearchResults",
    "RequestMoreItemSearchResults" }
local ID_CALLS = { "RefreshCommoditySearchResults", "RequestMoreCommoditySearchResults" }
local RESULT_EVENTS = {
    ITEM_SEARCH_RESULTS_UPDATED = "item", ITEM_SEARCH_RESULTS_ADDED = "item",
    COMMODITY_SEARCH_RESULTS_UPDATED = "commodity", COMMODITY_SEARCH_RESULTS_ADDED = "commodity",
}

-- The game's own searches that have no answer yet: by item id, the suffix each named, or "id" for a
-- call by item id. Each is used up by the first answer that matches.
local asked = {}
local feed = { frame = nil, hooked = {}, listening = false }

-- nil for a pet, or a key that names no item.
local function keyCells(key)
    if type(key) ~= "table" then return nil end
    local id = whole(field(key, "itemID"))
    if not id or (count(field(key, "battlePetSpeciesID") or 0) or 1) ~= 0 then return nil end
    local suffix = count(field(key, "itemSuffix") or 0)
    if suffix == nil then return nil end
    return id, suffix
end

local function listen(on)
    local frame = feed.frame
    if frame == nil or feed.listening == on then return end
    feed.listening = on
    for event in pairs(RESULT_EVENTS) do
        pcall(on and frame.RegisterEvent or frame.UnregisterEvent, frame, event)
    end
end

local function heard(first, byId)
    if (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) > 0 then return end
    local id, suffix
    if byId then
        id = whole(first)
    else
        id, suffix = keyCells(first)
    end
    if not id then return end
    local calls = asked[id]
    if calls == nil then
        calls = {}
        asked[id] = calls
    end
    calls[byId and "id" or suffix] = true
    listen(true)
end

local function installHooks()
    local ns, hook = auctionHouse(), rawget(_G, "hooksecurefunc")
    if not ns or feed.hooked[ns] or not callable(hook) then return end
    feed.hooked[ns] = true
    for _, name in ipairs(KEY_CALLS) do
        if callable(ns[name]) then
            pcall(hook, ns, name, function(first) pcall(heard, first, false) end)
        end
    end
    for _, name in ipairs(ID_CALLS) do
        if callable(ns[name]) then
            pcall(hook, ns, name, function(first) pcall(heard, first, true) end)
        end
    end
end

-- What the open page shows: "item" or "commodity", its item id and an item's suffix. nil on any
-- other page, or when the client will not say.
local function shownOnPage()
    local host, modes = rawget(_G, "AuctionHouseFrame"), rawget(_G, "AuctionHouseFrameDisplayMode")
    if type(host) ~= "table" or type(modes) ~= "table" then return nil end
    local mode = answer(host, "GetDisplayMode")
    if mode == nil then return nil end
    if mode == modes.ItemBuy then
        local buy = field(host, "ItemBuyFrame")
        local key = answer(field(buy, "ItemDisplay"), "GetItemKey") or answer(buy, "GetItemKey")
        local id, suffix = keyCells(key)
        if id then return "item", id, suffix end
    elseif mode == modes.CommoditiesBuy then
        local id = whole(answer(field(host, "CommoditiesBuyFrame"), "GetItemID"))
        if id then return "commodity", id end
    elseif mode == modes.ItemSell or mode == modes.CommoditiesSell then
        local commodity = mode == modes.CommoditiesSell
        local sell = field(host, commodity and "CommoditiesSellFrame" or "ItemSellFrame")
        local location = answer(sell, "GetItem")
        if type(location) ~= "table" then return nil end
        if commodity then
            local items = rawget(_G, "C_Item")
            local read = type(items) == "table" and field(items, "GetItemID") or nil
            if not callable(read) then return nil end
            local ok, id = pcall(read, location)
            id = ok and whole(id) or nil
            if id then return "commodity", id end
        else
            local ns = auctionHouse()
            local read = ns and field(ns, "GetItemKeyFromItem") or nil
            if not callable(read) then return nil end
            local ok, key = pcall(read, location)
            local id, suffix = keyCells(ok and BBB.PlainValue(key) or nil)
            if id then return "item", id, suffix end
        end
    end
    return nil
end

local function addLevel(levels, byUnit, unit, units)
    local level = byUnit[unit]
    if level then
        level.units = level.units + units
    else
        level = { unit = unit, units = units }
        byUnit[unit] = level
        levels[#levels + 1] = level
    end
end

-- How many listings of other sellers a row stands for: an item's `competing` auctions, and of a stackable, whose
-- row pools all that stands at one price, its other owners.
local function listingsOf(info, commodity, competing)
    if not commodity then return competing end
    local owners = count(info.totalNumberOfOwners) or 1
    if BBB.PlainValue(info.containsOwnerItem) == true then owners = owners - 1 end
    if BBB.PlainValue(info.containsAccountItem) == true then owners = owners - 1 end
    return math.max(1, owners)
end

-- All listings of an item as a search answer. nil when the client has not loaded them all, there
-- are too many, the time runs out or a row cannot be read: a part of the list could hide a bait.
local function listingOf(kind, id, key)
    local ns = auctionHouse()
    if not ns or not callable(BBB.AHSearchModernRowShare) then return nil end
    local commodity = kind == "commodity"
    local arg = commodity and id or key
    local numberOf = field(ns, commodity and "GetNumCommoditySearchResults" or "GetNumItemSearchResults")
    local infoOf = field(ns, commodity and "GetCommoditySearchResultInfo" or "GetItemSearchResultInfo")
    local fullOf = field(ns, commodity and "HasFullCommoditySearchResults" or "HasFullItemSearchResults")
    if not callable(numberOf) or not callable(infoOf) or not callable(fullOf) then return nil end
    local okFull, full = pcall(fullOf, arg)
    if not okFull or BBB.PlainValue(full) ~= true then return nil end
    local okCount, rowCount = pcall(numberOf, arg)
    rowCount = okCount and count(rowCount) or nil
    if not rowCount
        or rowCount > math.max(1, math.floor(tonumber(BBB.AH_SEEN_PAGE_MAX_ROWS) or 200)) then
        return nil
    end
    local budget = math.max(0, tonumber(BBB.AH_SEEN_WORK_BUDGET_MS) or 2) / 1000
    local startedAt = frameClock()
    local others, own = {}, {}
    local othersAt, ownAt = {}, {}
    for index = 1, rowCount do
        local okRow, info = pcall(infoOf, arg, index)
        if not okRow or type(info) ~= "table" then return nil end
        local quantity = whole(info.quantity)
        local unit
        if commodity then
            unit = whole(info.unitPrice)
        else
            unit = whole(info.buyoutAmount)
        end
        if not quantity then return nil end
        if unit then
            local okShare, mine, competing, unread =
                pcall(BBB.AHSearchModernRowShare, BBB, info, commodity)
            competing = okShare and count(competing) or nil
            if mine == nil or competing == nil or competing > quantity then return nil end
            if competing > 0 then
                if unit * competing >= 2 ^ 53 then return nil end
                addLevel(others, othersAt, unit, competing)
                local level = othersAt[unit]
                level.listings = (level.listings or 0) + listingsOf(info, commodity, competing)
                if unread == true then level.unread = true end
            end
            if quantity > competing then addLevel(own, ownAt, unit, quantity - competing) end
        elseif commodity or (whole(info.minBid) == nil and whole(info.bidAmount) == nil) then
            -- A listing with only a bid has no price and is skipped; one with neither price nor bid
            -- could not be read.
            return nil
        end
        if budget > 0 and frameClock() - startedAt >= budget and index < rowCount then
            return nil
        end
    end
    table.sort(others, function(a, b) return a.unit < b.unit end)
    table.sort(own, function(a, b) return a.unit < b.unit end)
    local rows = {}
    for i, level in ipairs(others) do
        rows[i] = { count = level.units, buyoutCopper = level.unit * level.units,
            hasAllInfo = not level.unread, sellers = { count = level.listings } }
    end
    return { rows = rows, ownLevels = #own > 0 and own or nil, whole = true,
        sortPinned = false, sortConfirmed = false }
end

local function onResults(kind, payload)
    local id, suffix
    if kind == "commodity" then
        id = whole(payload)
    else
        id, suffix = keyCells(payload)
    end
    local calls = id and asked[id]
    if not calls then return end
    local spent
    if kind == "commodity" then
        spent = next(calls)
    elseif calls[suffix] then
        spent = suffix
    end
    if spent == nil then return end
    calls[spent] = nil
    if next(calls) == nil then asked[id] = nil end
    if next(asked) == nil then listen(false) end
    local version = keeping()
    if not version and not atGoblins() then return end
    local shownKind, shownId, shownSuffix = shownOnPage()
    if shownKind ~= kind or shownId ~= id or (kind == "item" and shownSuffix ~= suffix) then
        return
    end
    local result = listingOf(kind, id, kind == "item" and payload or nil)
    if result == nil then return end
    suffix = kind == "item" and suffix or nil
    if version then note(version, id, suffix, result) else toBlackwater(id, suffix, result) end
end

local function onEvent(_, event, first)
    if event == "AUCTION_HOUSE_SHOW" then
        house = readHouse()
        installHooks()
    elseif event == "AUCTION_HOUSE_CLOSED" then
        house = nil
        asked = {}
        listen(false)
    elseif RESULT_EVENTS[event] then
        onResults(RESULT_EVENTS[event], first)
    end
end

do
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript)
            and callable(frame.RegisterEvent) and callable(frame.UnregisterEvent) then
            feed.frame = frame
            frame:SetScript("OnEvent", function(...) pcall(onEvent, ...) end)
            pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_SHOW")
            pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_CLOSED")
        end
    end
    installHooks()
end

-- ── The reader ──────────────────────────────────────────────────────────────

--- unit, at, cheapest, single = BBB:AHSeenPrice(itemId, variant). For the item tooltip and a price alert's
--- message only, never for a total or a decision. `cheapest` is a passed bait's price: something to
--- buy, not what the item is worth. `single`: one listing was all there was. A variant is never
--- answered with its item's price.
function BBB:AHSeenPrice(itemId, variant)
    if BBB.AH_SEEN_ENABLED ~= true or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    if held.count == 0 or not edition() then return nil end
    local key = marketKey()
    if key == nil then return nil end
    if key ~= held.market then
        holdFor(key)
        return nil
    end
    local id = whole(itemId)
    if not id then return nil end
    local entry
    if variant == nil then
        entry = held.items[id]
    else
        local bonus = whole(variant)
        local set = bonus and held.variants[id]
        entry = set and set[bonus]
    end
    if entry == nil or not BBB:HasPassed(entry[2]) then return nil end
    return entry[1], entry[2], entry[3], entry[4]
end
