-- API.lua — the price call other addons may use, on Retail and WoW Forever: one global,
-- BootyBayBrokerAPI, documented in API.md. GetItemPrice answers one item's figure through
-- the quote every in-game surface reads (BBB:ItemUnitValue), with the source that said it
-- and its age. It never enumerates, raises, prints or writes.

local _, BBB = ...

-- The words a figure's source is named by. Stable: a caller may compare against them.
-- SOURCE_DELIVERED: the prices the desktop app delivers into the game.
-- SOURCE_SCAN: the player's own auction-house scan.
local SOURCE_DELIVERED = "delivered"
local SOURCE_SCAN = "scan"

-- The bound Bridge.lua holds an item id to.
local MAX_ITEM_ID = 2 ^ 31

-- This call's word for a quote's provenance: `fromScan` tells the player's own sweep from
-- the delivery where both are continuous. Another player's scan has no word here.
local function sourceWord(source, fromScan)
    if source == "scan" or (source == "continuous" and fromScan) then return SOURCE_SCAN end
    if source == "delivered" or source == "continuous" then return SOURCE_DELIVERED end
    return nil
end

-- Whole seconds since `at`, or nil where the stamp or the clock cannot date it.
local function ageOf(at)
    if type(at) ~= "number" or at ~= at or at < 1 or at >= 2 ^ 53 or at ~= math.floor(at) then
        return nil
    end
    local now = BBB:ServerNow()
    if type(now) ~= "number" or now ~= now or at > now then return nil end
    return math.floor(now - at)
end

-- Whether a string is an item string that is the whole argument, or one whole item hyperlink
-- with or without its colour escape: Containers' readers find "item:" anywhere in a string.
local function wholeItemText(text)
    if text:find("^item:%d+[%d:%-]*$") then return true end
    local body = text:match("^|c%x%x%x%x%x%x%x%x(.*)$") or text:match("^|cn[%w_]*:(.*)$") or text
    local closing = body:match("^|Hitem:%d+[%d:%-]*|h%[.-%]|h(.*)$")
    return closing == "" or closing == "|r"
end

-- The item id an argument names, and the WoW Forever price variant a link names
-- (Containers.PriceVariantOf, the tooltip's own reader), or nil.
local function itemOf(item)
    item = BBB.PlainValue(item)
    if type(item) == "string" and item:find("^%d+$") then item = tonumber(item) end
    if type(item) == "number" then
        if item >= 1 and item < MAX_ITEM_ID and item == math.floor(item) then return item end
        return nil
    end
    local containers = BBB.Containers
    if type(item) ~= "string" or type(containers) ~= "table"
        or type(containers.ParseItemLink) ~= "function" or not wholeItemText(item) then
        return nil
    end
    local id = containers.ParseItemLink(item)
    if type(id) ~= "number" then return nil end
    if type(containers.PriceVariantOf) == "function" then
        local variant, linkId = containers.PriceVariantOf(item)
        if variant ~= nil and linkId == id then return id, variant end
    end
    return id
end

-- The value rule's figure with another player's scan left out: `copper, source, stamp`.
-- Where a peer's figure leads the quote, ItemUnitValue's rule over the player's own
-- sources (the quote's own* fields); nil where those price nothing.
local function ownFigure(copper, basis, quote)
    if quote.fromPeer == true then
        local buyout = quote.ownBuyout
        if type(buyout) == "number" and buyout > 0 and quote.ownBuyoutUnsupported ~= true then
            local own = buyout
            if quote.ownBuyoutFarUnder == true then own = quote.ownBuyoutLevel end
            if own ~= nil then
                return own, sourceWord(quote.ownSource, quote.ownFromScan == true), quote.ownAsOf
            end
        end
        if quote.market ~= nil and quote.marketUnsupported ~= true then
            return quote.market, sourceWord(quote.marketSource, false), quote.marketAsOf
        end
        return nil
    end
    if basis == "market" then
        return copper, sourceWord(quote.marketSource, false), quote.marketAsOf
    end
    return copper, sourceWord(quote.source, quote.fromScan == true), quote.asOf
end

-- The quote each call reads into, refilled whole by every read: a caller pricing a bag of
-- items makes no table per item.
local scratch = {}

local function answer(item)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- Until the addon has loaded its saved data (OnInitialize), nothing is settled.
    if type(rawget(BBB, "db")) ~= "table" then return nil end
    -- Never the read that decodes a chunk, which would report one that does not load:
    -- nothing is answered until the addon's own settle has read this realm's prices.
    if type(BBB.PricesSettled) ~= "function" or not BBB:PricesSettled() then return nil end
    local itemId, variant = itemOf(item)
    if itemId == nil then return nil end
    local copper, basis, quote = BBB:ItemUnitValue(itemId, scratch, variant)
    if type(quote) ~= "table" then return nil end
    -- A link naming one variant answers that variant's own figure, or nothing.
    if variant ~= nil and quote.variantExact ~= true then return nil end
    local figure, source, at = ownFigure(copper, basis, quote)
    if type(figure) ~= "number" or figure < 1 or figure >= 2 ^ 53
        or figure ~= math.floor(figure) or source == nil then
        return nil
    end
    return figure, source, ageOf(at)
end

local API = { VERSION = 1 }

--- BootyBayBrokerAPI.GetItemPrice(item) -> copper, source, ageSeconds
--- `item`: an item id or an item link. One nil for anything not answered.
function API.GetItemPrice(item)
    local ok, copper, source, age = pcall(answer, item)
    if not ok or copper == nil then return nil end
    return copper, source, age
end

_G.BootyBayBrokerAPI = API
