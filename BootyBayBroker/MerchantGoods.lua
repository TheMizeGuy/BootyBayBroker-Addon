-- MerchantGoods.lua — Retail and WoW Forever only: what merchants sell without limit, and what
-- they ask for one (`BBB:MerchantPriceFor`). Three sources, in this order: what a merchant last
-- asked this character (VendorHistory.lua's record); what one asked another of the player's
-- characters of this faction (`global.merchantGoods`, below); on WoW Forever, the reagents every
-- city's suppliers and innkeepers keep, at the game's list price (MerchantGoodsData_Camelot.lua).
-- Goods a merchant holds a counted number of, or will not sell this character, are in none of
-- them. It buys nothing, and nothing uploads, exports or shares what it keeps.
local _, BBB = ...

local MERCHANT_GOODS_MAX = 300
-- How long a higher price outlives a newer, lower one: a standing's discount is not the price
-- another character is asked, one a game patch lowered is.
local HIGHER_KEPT_SECONDS = 30 * 86400
local VERSION = 1
-- Whole numbers under this stay exact and are written without an exponent.
local MAX_WHOLE = 2 ^ 52
local SIDES = { Alliance = true, Horde = true }

local function callable(value) return type(value) == "function" end

local function whole(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 1 or n > MAX_WHOLE or n % 1 ~= 0 then return nil end
    return n
end

-- ── What the player's other characters were asked ───────────────────────────
-- `global.merchantGoods`, one string for each faction: `item:copper:when` joined by commas, newest
-- first, the highest price any character of it was asked and when. Kept by faction alone, as
-- trainers' fees are: a merchant asks the same on every realm.

local G = { side = nil, text = nil, goods = nil }

-- This character's faction, kept once the game names it; nil for one still neutral.
function G.faction()
    if G.side == nil then
        local read = rawget(_G, "UnitFactionGroup")
        local ok, faction = false, nil
        if callable(read) then ok, faction = pcall(read, "player") end
        faction = ok and BBB.PlainValue(faction) or nil
        if type(faction) == "string" and SIDES[faction] then G.side = faction end
    end
    return G.side
end

-- The store, made only by a write; nil where it holds a shape this build did not write.
function G.store(create)
    local g = BBB.db and BBB.db.global
    if type(g) ~= "table" then return nil end
    if g.merchantGoods == nil and create then g.merchantGoods = { v = VERSION } end
    local store = g.merchantGoods
    if type(store) ~= "table" or store.v ~= VERSION then return nil end
    return store
end

-- One side's goods, `{ [item] = { copper, at } }`, read again only where its string changed.
-- Shared: read it, never change it.
function G.read(text)
    if type(text) ~= "string" then return {} end
    if G.text ~= text then
        local goods = {}
        for entry in text:gmatch("[^,]+") do
            local id, copper, at = entry:match("^(%d+):(%d+):(%d+)$")
            id, copper, at = whole(id), whole(copper), whole(at)
            if id and copper and at then goods[id] = { copper = copper, at = at } end
        end
        G.text, G.goods = text, goods
    end
    return G.goods
end

--- What a merchant asked, kept for this side's other characters: `offers` holds each item's price
--- for one in copper, or false for goods he holds a counted number of, which leave. VendorHistory.lua
--- hands over the prices as his window closes and the counted goods as soon as it sees them.
function BBB:MerchantGoodsSeen(offers)
    if type(offers) ~= "table" or next(offers) == nil then return end
    local faction = G.faction()
    local now = callable(self.ServerNow) and whole(self:ServerNow()) or nil
    local store = faction ~= nil and now ~= nil and G.store(true) or nil
    if store == nil then return end
    local list = {}
    local function keep(id, copper, at) list[#list + 1] = { id = id, copper = copper, at = at } end
    local held = G.read(store[faction])
    for id, entry in pairs(held) do
        if offers[id] == nil then keep(id, entry.copper, entry.at) end
    end
    for id, asked in pairs(offers) do
        local entry = held[id]
        if asked and entry ~= nil and asked < entry.copper and now - entry.at < HIGHER_KEPT_SECONDS then
            keep(id, entry.copper, entry.at)
        elseif asked then
            keep(id, asked, now)
        end
    end
    if #list > MERCHANT_GOODS_MAX and callable(BBB.MerchantGoodsOver) then
        local gone = {}
        for _, id in ipairs(BBB.MerchantGoodsOver(list, MERCHANT_GOODS_MAX)) do gone[id] = true end
        for index = #list, 1, -1 do
            if gone[list[index].id] then table.remove(list, index) end
        end
    end
    table.sort(list, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.id < b.id
    end)
    for index, entry in ipairs(list) do
        list[index] = ("%.0f:%.0f:%.0f"):format(entry.id, entry.copper, entry.at)
    end
    store[faction] = #list > 0 and table.concat(list, ",") or nil
end

-- ── The answer ──────────────────────────────────────────────────────────────

--- What a merchant asks for one of `itemId`, of goods he sells without limit: `copper, at,
--- source`. "seen" is this character's own reading, else another's of its side (a fourth value,
--- true), `at` when it was read; "shipped" the game's list price, with no `at`. nil for everything
--- else. A price this character kept from before the stock was read counts only for goods on the
--- shipped list.
function BBB:MerchantPriceFor(itemId)
    local id = whole(BBB.PlainValue(itemId))
    if id == nil then return nil end
    local goods = BBB.MerchantGoods
    local listed = type(goods) == "table" and goods[id] or nil
    if callable(self.VendorPriceFor) then
        local copper, at, endless = self:VendorPriceFor(id)
        if copper ~= nil and (endless or listed ~= nil) then return copper, at, "seen" end
        -- Kept for learning alone: he had a few, or will not sell it to this character yet.
        if endless == false then return nil end
    end
    local store = G.store(false)
    local faction = store ~= nil and G.faction() or nil
    local seen = faction ~= nil and G.read(store[faction])[id] or nil
    if seen ~= nil then return seen.copper, seen.at, "seen", true end
    if listed ~= nil then return listed, nil, "shipped" end
    return nil
end
