-- AHSeen.lua — Retail and WoW Forever: the cheapest listing past any bait among those the
-- auction house showed the player this session, kept in memory for the item tooltip alone
-- (BBB:AHSeenPrice). Two feeds: the answer to a per-item search of the addon's that the
-- player pressed or picked for (AHSearch.lua hands it here), and the game's own item and
-- commodity results on the page that shows them. A reading with no depth to tell a bait
-- by keeps nothing. Nothing here is saved, exported, uploaded, offered to peers, or read
-- by a quote, total, mark or other decision (a price alert's toast, PriceAlerts.lua, reads
-- it at one site), and nothing here sends an auction-house message: its client calls are
-- reads and post-hooks.

local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────

-- The kill switch, read at call time: off, nothing is kept and the reader answers nil.
BBB.AH_SEEN_ENABLED = BBB.AH_SEEN_ENABLED ~= false
-- The figures held at most, items and variants together; past it a new one is not kept.
BBB.AH_SEEN_MAX_KEYS = BBB.AH_SEEN_MAX_KEYS or 50000
-- What one look at the game's own results reads at most: rows, and milliseconds.
BBB.AH_SEEN_PAGE_MAX_ROWS = BBB.AH_SEEN_PAGE_MAX_ROWS or 200
BBB.AH_SEEN_WORK_BUDGET_MS = BBB.AH_SEEN_WORK_BUDGET_MS or 2

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

-- A whole number above zero, else nil; a secret is no value.
local function whole(value)
    value = tonumber(BBB.PlainValue(value))
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

-- A whole number of zero or more, else nil.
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

-- "retail" or "forever", else nil.
local function edition()
    if not callable(BBB.GetGameVersion) then return nil end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and (version == "retail" or version == "forever") then return version end
    return nil
end

-- The market a reading belongs to, `<region>/<realm key>`, or nil where it cannot be told.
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

-- The open house as this file reads it when the house opens: "faction" where the
-- auctioneer is of the player's own faction, "other" for any other house (a goblin house,
-- one that cannot be read), nil while none is open.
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

-- `items[id]` and `variants[id][bonus]` are `{ unit, at, cheapest }`: copper a unit, the server
-- instant the house answered for it, and the bait's own unit where one was passed. One
-- market's at a time.
local held = { market = nil, count = 0, items = {}, variants = {} }

local function forget()
    held.count, held.items, held.variants = 0, {}, {}
end

-- The held figures are `key`'s: another market's are forgotten.
local function holdFor(key)
    if held.market ~= key then
        forget()
        held.market = key
    end
end

-- Whether a reading may be kept now: the switch, the client, an open house that is this
-- market's (on WoW Forever the player's own faction house, by a positive reading; Retail's
-- houses are one market a realm), and a market key. Answers the edition.
local function keeping()
    if BBB.AH_SEEN_ENABLED ~= true or house == nil then return nil end
    local version = edition()
    if not version or (version == "forever" and house ~= "faction") then return nil end
    local key = marketKey()
    if not key then return nil end
    holdFor(key)
    return version
end

-- The item classes whose Retail listings differ by level, bonus or species, so one figure
-- describes none of them: weapon, armor, battle pet, profession equipment (the rule
-- ScanStore.lua's records.ownScanPriceable holds for the Retail own scan).
local BLENDED_CLASSES = { [2] = true, [4] = true, [17] = true, [19] = true }

local function itemClassOf(itemId)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and field(items, "GetItemInfoInstant") or nil
    if not callable(read) then read = rawget(_G, "GetItemInfoInstant") end
    if not callable(read) then return nil end
    local ok, _, _, _, _, _, classId = pcall(read, itemId)
    return ok and count(classId) or nil
end

-- Whether one figure can describe `itemId`: never a caged pet, and on Retail only an item
-- whose class is read and is not one of BLENDED_CLASSES.
local function describable(version, itemId)
    local variants = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if type(variants) == "table" and variants[itemId] then return false end
    if version ~= "retail" then return true end
    local classId = itemClassOf(itemId)
    return classId ~= nil and not BLENDED_CLASSES[classId]
end

-- The variant a reading under the house's `suffix` is held as: 0, the item's own, for no
-- suffix; on WoW Forever the bonus list the suffix names; nil for one nothing maps.
local function variantOf(version, itemId, suffix)
    if suffix == nil or suffix == 0 then return 0 end
    if version ~= "forever" or not callable(BBB.ItemSuffixBonus) then return nil end
    local ok, bonus = pcall(BBB.ItemSuffixBonus, BBB, itemId, whole(suffix))
    return ok and whole(bonus) or nil
end

local function keep(itemId, variant, unit, at, cheapest)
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
    entry[1], entry[2], entry[3] = unit, at, cheapest
    return true
end

-- One reading's figure: past a bait, the first price another seller holds above it, and the
-- bait's own; else the cheapest other seller's unit. Nil where the reading has no depth to
-- judge (BaitListing.lua), only the player's own listings, or nobody but the player past a bait.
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

-- The functions told, with the item and its variant and no figure, that a reading was kept.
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
    local kept = keep(id, variant, unit, at, cheapest)
    if kept then told(id, variant) end
    return kept
end

--- Call `fn(itemId, variant)` after a reading is kept (`variant` nil for the item's own), each
--- pcall'd: what was kept is read through BBB:AHSeenPrice. Answers true once registered.
function BBB:RegisterAHSeenListener(fn)
    if not callable(fn) then return false end
    keptListeners[#keptListeners + 1] = fn
    return true
end

-- ── Feed 1: the addon's own searches ────────────────────────────────────────

--- AHSearch.lua's hand-off: the answer to one per-item search the player pressed or picked
--- for, `suffix` the house's suffix it was searched under (nil or 0 for the item's own).
--- Answers whether a figure was kept.
function BBB:AHSeenNoteSearch(itemId, suffix, result)
    local version = keeping()
    if not version or type(result) ~= "table" then return false end
    return note(version, itemId, suffix, result)
end

-- ── Feed 2: the game's own results on the page that shows them ──────────────

-- The search calls whose first argument is an item key, then those whose is an item id.
local KEY_CALLS = { "SendSearchQuery", "SendSellSearchQuery", "RefreshItemSearchResults",
    "RequestMoreItemSearchResults" }
local ID_CALLS = { "RefreshCommoditySearchResults", "RequestMoreCommoditySearchResults" }
local RESULT_EVENTS = {
    ITEM_SEARCH_RESULTS_UPDATED = "item", ITEM_SEARCH_RESULTS_ADDED = "item",
    COMMODITY_SEARCH_RESULTS_UPDATED = "commodity", COMMODITY_SEARCH_RESULTS_ADDED = "commodity",
}

-- The game's own search calls heard and not yet answered: `asked[id]` holds the suffix each
-- key named, and "id" for a call by item id. Each is spent on the next answer it matches.
local asked = {}
local feed = { frame = nil, hooked = {}, listening = false }

-- An item key's id and suffix; nil for a pet species or a key that names no item.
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

-- The results the open page shows: "item" or "commodity", its item id, and an item
-- page's suffix. Nil on any other page, a mode that is secret or unreadable, or a page
-- whose item cannot be read.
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

-- One unit price's units, cheapest first.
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

-- The client's whole listing of `id` (`key` for an item search) as a search answer, or nil
-- where it is not one to judge by: not loaded whole, past the row bound or the work
-- budget, or a row that cannot be read.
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
                if unread == true then othersAt[unit].unread = true end
            end
            if quantity > competing then addLevel(own, ownAt, unit, quantity - competing) end
        elseif commodity or (whole(info.minBid) == nil and whole(info.bidAmount) == nil) then
            -- A row with neither a buyout nor a bid is unread; a bid alone is no listing.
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
            hasAllInfo = not level.unread }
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
    elseif calls.id then
        spent = "id"
    end
    if spent == nil then return end
    calls[spent] = nil
    if next(calls) == nil then asked[id] = nil end
    if next(asked) == nil then listen(false) end
    local version = keeping()
    if not version then return end
    local shownKind, shownId, shownSuffix = shownOnPage()
    if shownKind ~= kind or shownId ~= id or (kind == "item" and shownSuffix ~= suffix) then
        return
    end
    local result = listingOf(kind, id, kind == "item" and payload or nil)
    if result then note(version, id, kind == "item" and suffix or nil, result) end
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

--- BBB:AHSeenPrice(itemId, variant) -> unit, at, cheapest
--- The figure the auction house showed the player for one item this session, past any
--- bait, the server instant it answered, and the bait's own where one was passed (a listing
--- to buy, never what the item is worth); `variant` a WoW Forever price variant (a
--- bonus list id), read only as itself, never as its item. For the item tooltip and a price
--- alert's toast alone: no quote, total, mark or other decision reads it. Nil behind either kill switch, off
--- Retail and WoW Forever, for another market than the one the figures were read at, and
--- for an item or variant the house showed nothing of.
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
    if entry == nil then return nil end
    return entry[1], entry[2], entry[3]
end
