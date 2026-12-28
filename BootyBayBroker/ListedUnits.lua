-- ListedUnits.lua — WoW Forever: how many units stand listed of what fills a Waylaid Crate or a
-- Craftsman's Writ, for CraftFavor.lua, which calls nothing the cheapest that is listed in fewer units
-- than it takes. Two counts: what a search this session found, whoever made it, less the player's own
-- auctions, and what the player's last scan added up, which names no seller (ScanStore.lua, which keeps
-- the text made of it beside a reading that stays on this computer). It searches nothing and reads no
-- price.
local _, BBB = ...

-- The items a scan's text holds at most: the crates, what fills them and the one order for several.
local LISTED_ITEMS_MAX = 160
local COUNT_MAX = 2147483647

local function callable(value) return type(value) == "function" end

local function whole(value)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value < 0 or value > COUNT_MAX or value % 1 ~= 0 then
        return nil
    end
    return value
end

-- What crates and writs take, by item: the most units one of them asks for.
local function goods() return callable(BBB.FavorGoods) and BBB:FavorGoods() or {} end

-- ── What the auction house showed ───────────────────────────────────────────

-- By item: `{ n, at }`, the units a search found on offer and when.
local shown = {}

-- One answer of the auction house's, or nil: missing, raised or secret.
local function house(name, ...)
    local space = rawget(_G, "C_AuctionHouse")
    local fn = type(space) == "table" and rawget(space, name) or nil
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

-- The house whose listings the prices are of: the player's own faction's, never a goblin one.
local function ownHouse()
    return callable(BBB.AuctionHouseKind) and BBB:AuctionHouseKind() == "faction"
end

-- Crafting's Favor tab on screen follows a count that moved.
local function repaint()
    if callable(BBB.RefreshCraftingSection) then BBB:RefreshCraftingSection() end
end

-- The calls that read a search's rows: how many, one of them, and whether the client holds them all.
local COMMODITY = { "GetNumCommoditySearchResults", "GetCommoditySearchResultInfo", "HasFullCommoditySearchResults" }
local ITEM = { "GetNumItemSearchResults", "GetItemSearchResultInfo", "HasFullItemSearchResults" }

-- How many units the search `key` offers this character: every row's, less what is its own or its
-- account's by the buy lane's own rule, asked of the rows the game flags alone, since it reads the roster
-- each time. Nil where the client holds a part of the listing alone, or a row that does not say.
local function onOffer(key, calls)
    local rows = house(calls[3], key) == true and whole(house(calls[1], key)) or nil
    local n = rows and 0 or nil
    for i = 1, rows or 0 do
        local row = house(calls[2], key, i)
        local own, account = BBB.PlainValue(row.containsOwnerItem), BBB.PlainValue(row.containsAccountItem)
        local units = own ~= nil and account ~= nil and whole(row.quantity) or nil
        if units ~= nil and (own or account) then
            units = whole((select(2, BBB:AHSearchModernRowShare(row, calls == COMMODITY))))
        end
        -- An auction that takes bids alone is for sale at no price.
        if units ~= nil and calls == ITEM and type(row.buyoutAmount) == "nil" then
            units = (type(row.minBid) ~= "nil" or type(row.bidAmount) ~= "nil") and 0 or nil
        end
        if units == nil then return nil end
        n = n + units
    end
    return n
end

-- What the search `key` of `item` just found, read by `calls`.
local function note(item, key, calls)
    item = whole(item)
    if item == nil or goods()[item] == nil or not ownHouse() then return end
    local ok, n = pcall(onOffer, key, calls)
    if not ok then n = nil end
    local at = callable(BBB.ServerNow) and whole(BBB:ServerNow()) or nil
    local held, now = shown[item], n ~= nil and at ~= nil
    shown[item] = now and { n = n, at = at } or nil
    if (held and held.n) ~= (now and n or nil) then repaint() end
end

local EVENTS = {
    COMMODITY_SEARCH_RESULTS_UPDATED = function(item)
        note(item, item, COMMODITY)
    end,
    ITEM_SEARCH_RESULTS_UPDATED = function(key)
        if type(key) ~= "table" or whole(key.itemSuffix or 0) ~= 0 then return end
        note(key.itemID, key, ITEM)
    end,
    COMMODITY_PURCHASED = function(item, quantity)
        local held = shown[whole(item) or 0]
        if held == nil then return end
        held.n = math.max(0, held.n - (whole(quantity) or 0))
        repaint()
    end,
}

-- ── What the player's scan added up ─────────────────────────────────────────

-- The last scan's, `{ at, units }`: this session's own, else as its kept text reads.
local scan = nil

--- `units`, every item's as a scan of the player's own house counted them, taken at `at`: answers
--- them as text ("2770:340,2771:24") for what crates take more than one of, or nil for none.
function BBB:ListedUnitsScanned(at, units)
    local ids, kept, out = {}, {}, {}
    for id, most in pairs(goods()) do
        if most > 1 and whole(units[id]) ~= nil then ids[#ids + 1] = id end
    end
    table.sort(ids)
    for i = 1, math.min(#ids, LISTED_ITEMS_MAX) do
        kept[ids[i]] = units[ids[i]]
        out[i] = ("%d:%d"):format(ids[i], units[ids[i]])
    end
    scan = { at = at, units = kept }
    repaint()
    return out[1] and table.concat(out, ",") or nil
end

-- The units the player's scan taken at `at` counted of `item`, or nil.
local function scanned(item, at)
    if scan == nil or scan.at ~= at then
        local text, taken = nil, nil
        if callable(BBB.ScanListedUnits) then text, taken = BBB:ScanListedUnits() end
        if taken ~= at then return nil end
        -- A scan kept without a count is remembered as one of nothing: no question opens its store again.
        scan = { at = at, units = {} }
        for id, n in (type(text) == "string" and text or ""):gmatch("(%d+):(%d+)") do
            scan.units[tonumber(id)] = whole(tonumber(n))
        end
    end
    return scan.units[item]
end

--- How many units of `itemId` stand listed beside the price `quote` (BBB:ItemPriceQuote's), then when
--- they were counted; nil where nothing counted them no earlier than that price was read.
function BBB:ListedUnits(itemId, quote)
    local at = type(quote) == "table" and tonumber(quote.asOf) or nil
    if at == nil then return nil end
    local held = shown[itemId]
    if held ~= nil and held.at >= at and BBB:HasPassed(held.at) then return held.n, held.at end
    local n = nil
    if quote.fromScan == true then n = scanned(itemId, at) end
    return n, n ~= nil and at or nil
end

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event, ...) pcall(EVENTS[event], ...) end)
        for event in pairs(EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    end
end
