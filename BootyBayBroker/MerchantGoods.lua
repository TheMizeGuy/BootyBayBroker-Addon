-- MerchantGoods.lua — Retail and WoW Forever only: what merchants sell without limit, and what one
-- of it costs (`BBB:MerchantPriceFor`).
local _, BBB = ...

local MERCHANT_GOODS_MAX = 300
-- A lower price replaces a higher one only after this long: it may be one character's reputation
-- discount, which the others do not get, and not a patch that lowered the price.
local HIGHER_KEPT_SECONDS = 30 * 86400
local VERSION = 1
local MAX_WHOLE = 2 ^ 52
local SIDES = { Alliance = true, Horde = true }

local function callable(value) return type(value) == "function" end

local function whole(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 1 or n > MAX_WHOLE or n % 1 ~= 0 then return nil end
    return n
end

-- ── What the player's other characters were asked ───────────────────────────
-- `global.merchantGoods` holds one string for each faction: `item:copper:when`, comma-separated,
-- newest first. The realm is left out because a merchant asks the same on every realm.

local G = { side = nil, text = nil, goods = nil }

-- Not kept while it is nil: a neutral character may still choose a side.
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

-- nil also where the stored table has another version or shape, so it is never overwritten.
function G.store(create)
    local g = BBB.db and BBB.db.global
    if type(g) ~= "table" then return nil end
    if g.merchantGoods == nil and create then g.merchantGoods = { v = VERSION } end
    local store = g.merchantGoods
    if type(store) ~= "table" or store.v ~= VERSION then return nil end
    return store
end

-- Returns the shared cache, `{ [item] = { copper, at } }`: never change it.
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

--- `offers` maps an item to the copper asked for one, or to false for goods the merchant has a
--- limited number of, which are removed from the store.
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
        if asked and entry ~= nil and asked < entry.copper and entry.at <= now
            and now - entry.at < HIGHER_KEPT_SECONDS then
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

--- Returns `copper, at, source` for goods sold without limit, else nil. The source is "seen" (with
--- a fourth value, true, when another character saw it) or "shipped", the game's list price, which
--- has no `at`. An older record does not say whether the stock was limited, so it counts only for
--- goods on the shipped list.
function BBB:MerchantPriceFor(itemId)
    local id = whole(BBB.PlainValue(itemId))
    if id == nil then return nil end
    local goods = BBB.MerchantGoods
    local listed = type(goods) == "table" and goods[id] or nil
    if callable(self.VendorPriceFor) then
        local copper, at, endless = self:VendorPriceFor(id)
        if copper ~= nil and (endless or listed ~= nil) then return copper, at, "seen" end
        -- A teaching item he had a few of, or would not sell this character yet.
        if endless == false then return nil end
    end
    local store = G.store(false)
    local faction = store ~= nil and G.faction() or nil
    local seen = faction ~= nil and G.read(store[faction])[id] or nil
    if seen ~= nil then return seen.copper, seen.at, "seen", true end
    if listed ~= nil then return listed, nil, "shipped" end
    return nil
end
