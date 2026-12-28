-- VendorHistory.lua — what this character sold to merchants (every sale, what it fetched,
-- when and where, and what it would fetch on the auction house now): the capture, the
-- stores, the reads, the Vendor section's History tab, the merchant dock (and its list of
-- what to sell, on Retail and WoW Forever, beside MerchantBuy.lua's of what to buy), and the
-- warning before (and after) something
-- worth far more at auction goes to a vendor. On WoW Forever a figure that is not a
-- version's own may raise that warning and never clears it.
-- It names no sale, buy-back or bulk junk-sale call (the logistics source guards ban those
-- tokens here): the dock's Sell press hands one stack and its verdict to VendorAdapter.lua,
-- whose commit makes the one container use. A sale is inferred per merchant visit from the
-- buyback list, the carried bags and the money, and is never recorded at zero or guessed.
-- `vendorHistory` (BootyBayBrokerCharDB) is player history, never evicted: at the cap a
-- sale is refused and counted, and never uploaded. What each visit sold is also booked in
-- the money ledger (Ledger.lua) when the visit ends, one row per item net of the visit's
-- own buybacks, and a later buyback of a sale this session booked books the purchase: the
-- one booking point for a sale to a merchant.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A function, because this file loads before the locale table exists.
local label = BBB.LocaleLabel

-- AppData.lua can turn the history off: capture stops, and the view says so instead of showing an
-- old list as current.
if BBB.VENDOR_HISTORY_ENABLED == nil then BBB.VENDOR_HISTORY_ENABLED = true end

local SV_GLOBAL = "BootyBayBrokerCharDB"

-- A stored cap raised past this still cannot grow the saved file further.
local ROWS_CEILING = 2000
-- The interned lists stay under these whatever cap is stored, so every row written reads back.
local MERCHANT_INDEX_MAX, NAME_INDEX_MAX = 1000, 100000
-- A letter of another alphabet takes two bytes or three, and the words that name a green's version
-- stand at the end. On screen the row cuts a name, with its dots; a saved one has room for 64
-- letters of two bytes.
local NAME_BYTES = 160
local SAVED_NAME_BYTES = 128
local MERCHANT_BYTES = 48
-- The client's buyback list holds the last twelve sales.
local BUYBACK_WINDOW = 12
local MAX_SLOTS = 4096
local MAX_MERCHANT_ROWS = 512

-- Warn when auction, net of its cut, pays at least WARN_RATIO times the vendor's price for the
-- stack and at least the player's minimum profit more. WARN_CUT_BPS stands in when CraftQueue.lua's
-- reader is absent.
local WARN_RATIO = 2
local WARN_CUT_BPS = 500
BBB.VENDOR_WARN_MIN_GAIN_DEFAULT = 300
BBB.VENDOR_WARN_MIN_GAIN_MAX = 10000000

local FLAG_BOUND, FLAG_BOUGHT_BACK, FLAG_ITEM_VALUE = 1, 2, 4

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, a, b, c, d, e, f, g, h, i, j, k = pcall(fn, ...)
    if not ok then return false, nil end
    return true, a, b, c, d, e, f, g, h, i, j, k
end

local function positive(value)
    local n = tonumber(value)
    if not n or n ~= n or n <= 0 or n == math.huge then return nil end
    return math.floor(n)
end

local function whole(value, low, high)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) or n < low or n > high then return nil end
    return n
end

-- A secret value looks like a string and raises in any operation, so it is refused before any
-- match.
local function readable(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

-- Never splits a UTF-8 character: the client cannot draw a string cut inside one.
local function clip(text, bytes)
    if #text <= bytes then return text end
    local cut = bytes
    while cut > 0 do
        local byte = text:byte(cut + 1)
        if byte == nil or byte < 0x80 or byte >= 0xC0 then break end
        cut = cut - 1
    end
    return text:sub(1, cut)
end

local function serverNow(self)
    if not callable(self.ServerNow) then return nil end
    local ok, now = pcall(self.ServerNow, self)
    if ok and type(now) == "number" and now == now and now > 0 then return math.floor(now) end
    return nil
end

local function money()
    local ok, value = guarded(_G.GetMoney)
    if not ok then return nil end
    local n = tonumber(value)
    if not n or n ~= n or n < 0 then return nil end
    return math.floor(n)
end

local function itemGetter()
    local ns = _G.C_Item
    if type(ns) == "table" and type(ns.GetItemInfo) == "function" then return ns.GetItemInfo end
    if callable(_G.GetItemInfo) then return _G.GetItemInfo end
    return nil
end

-- Name, quality and vendor price for one; nils while the client has not cached the item, whose load
-- is then requested.
local function itemFacts(itemId)
    local getter = itemGetter()
    if getter == nil or itemId == nil then return nil end
    local ok, name, _, quality, _, _, _, _, _, _, _, sellPrice = pcall(getter, itemId)
    if not ok then return nil end
    if name == nil then
        local loader = _G.C_Item
        if type(loader) == "table" and callable(loader.RequestLoadItemDataByID) then
            guarded(loader.RequestLoadItemDataByID, itemId)
        end
    end
    return readable(name), tonumber(quality), tonumber(sellPrice)
end

-- ── Goods no merchant buys ──────────────────────────────────────────────────
--
-- The client lists a price for some goods that every merchant turns down. Each edition's list
-- names them, and so does a carried stack's "no value" flag, which
-- `global.merchantRefused` keeps (ids, newest last) until a stack has a value again.
BBB.MERCHANT_REFUSED_MAX = 64
local refusals = { ids = nil, order = nil }

-- The kept ids as a set, nil until the saved data is open. The shipped list shows through its
-- metatable, so one read answers for both.
function refusals.memory()
    if refusals.ids ~= nil then return refusals.ids end
    local ok, global = pcall(function() return BBB.db.global end)
    if not ok or type(global) ~= "table" then return nil end
    local stored = global.merchantRefused
    refusals.ids, refusals.order = setmetatable({}, { __index = BBB.NoVendor }), {}
    for word in (type(stored) == "string" and stored or ""):gmatch("[^,]+") do
        local id = whole(word, 1, 9999999)
        if id ~= nil and not refusals.ids[id] then
            refusals.ids[id] = true
            refusals.order[#refusals.order + 1] = id
        end
    end
    return refusals.ids
end

function refusals.listed(itemId)
    return type(BBB.NoVendor) == "table" and BBB.NoVendor[itemId] == true
end

-- Reads only an item the client has cached: any other read would ask the server.
function refusals.priced(itemId, link)
    local items = _G.C_Item
    local cached = type(items) == "table" and items.IsItemDataCachedByID or nil
    if callable(cached) then
        local ok, held = pcall(cached, itemId)
        if not ok or BBB.PlainValue(held) ~= true then return false end
    end
    local ok, _, _, sellPrice = pcall(itemFacts, readable(link) or itemId)
    return ok and positive(BBB.PlainValue(sellPrice)) ~= nil
end

-- A refusal is kept only against a price the item data lists for the stack (`link`) that showed it.
function refusals.keep(itemId, refuses, link)
    local ids = refusals.memory()
    if BBB.FIRST_OPEN ~= true or ids == nil or (rawget(ids, itemId) == true) == refuses then return end
    local order = refusals.order
    if refuses then
        if refusals.listed(itemId) or not refusals.priced(itemId, link) then return end
        ids[itemId], order[#order + 1] = true, itemId
    else
        ids[itemId] = nil
        for i = #order, 1, -1 do
            if order[i] == itemId then table.remove(order, i) end
        end
    end
    local most = math.max(1, math.floor(BBB.StoredBound(BBB.MERCHANT_REFUSED_MAX, 64)))
    while #order > most do ids[table.remove(order, 1)] = nil end
    pcall(function()
        BBB.db.global.merchantRefused = #order > 0 and table.concat(order, ",") or nil
    end)
end

-- "No value" is kept at once. That a merchant buys the item again waits for `refusals.settle`,
-- since another stack in the same walk may still have none.
function refusals.hear(walk, read)
    local id, noValue = read.itemId, BBB.PlainValue(read.noValue)
    if id == nil then return end
    if noValue == true then
        walk[id] = true
        refusals.keep(id, true, read.link)
    elseif noValue == false and walk[id] == nil then
        local ids = refusals.memory()
        if ids ~= nil and rawget(ids, id) then walk[id] = false end
    end
end

function refusals.settle(walk)
    for id, refuses in pairs(walk) do
        if not refuses then refusals.keep(id, false) end
    end
end

-- The shipped list first, then the stack's own flag, then what is kept of the item.
function refusals.of(id, noValue)
    if refusals.listed(id) then return true end
    noValue = BBB.PlainValue(noValue)
    if type(noValue) == "boolean" then return noValue end
    local ids = refusals.memory()
    return ids ~= nil and ids[id] == true
end

--- Whether no merchant buys `itemId`, whatever price the item data lists. A carried stack answers
--- for itself first, named by `bag` and `slot` or by its flag `noValue`. False for an item it
--- cannot read.
function BBB:MerchantRefuses(itemId, bag, slot, noValue)
    local id = tonumber((BBB.PlainValue(itemId)))
    if id == nil then return false end
    if type(bag) == "number" and type(slot) == "number" then
        local ok, held, _, _, flag, link = pcall(BBB.Containers.slotItem, bag, slot)
        if ok and tonumber((BBB.PlainValue(held))) == id then
            noValue = BBB.PlainValue(flag)
            if noValue == true then refusals.keep(id, true, link) end
        end
    end
    return refusals.of(id, noValue)
end

--- Where the list ships, the game's own sell price can be trusted for every item not
--- on it.
function BBB:MerchantRefusalsListed()
    return type(BBB.NoVendor) == "table"
end

--- Runs before deals are judged. Asks the server nothing.
function BBB:ReadMerchantRefusals()
    local api, scratch, walk = BBB.Containers.readApi(), {}, {}
    if api == nil then return end
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag, MAX_SLOTS, true) do
            local read = BBB.Containers.readSlot(api, bag, slot, scratch, true)
            if read ~= nil then refusals.hear(walk, read) end
        end
    end
    refusals.settle(walk)
end

-- The item data's price, whether or not a merchant buys it.
function refusals.dataValue(itemId)
    local _, _, sellPrice = itemFacts(tonumber(itemId))
    if sellPrice == nil or sellPrice ~= sellPrice or sellPrice < 0 then return nil end
    return math.floor(sellPrice)
end

-- 0 means no merchant buys it; nil means the client has not cached it. `noValue` is the flag of the
-- stack asked about. Priced by the stack's link where it reads: on Retail the link's bonus ids set
-- the item's level, and so its vendor price.
local function stackSellValue(itemId, link, noValue)
    -- Hot path: one read where nothing refuses the item. `noValue` may be a secret, which only
    -- `type` may look at.
    local ids = refusals.ids
    if (type(noValue) ~= "nil" or ids == nil or ids[itemId]) and refusals.of(itemId, noValue) then
        return 0
    end
    if link ~= nil then link = readable(link) end
    local getter = link and itemGetter()
    if getter ~= nil then
        local ok, _, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getter, link)
        sellPrice = ok and tonumber(sellPrice) or nil
        if sellPrice ~= nil and sellPrice >= 0 and sellPrice < math.huge then
            return math.floor(sellPrice)
        end
    end
    return refusals.dataValue(itemId)
end

-- The WoW Forever price variant the link names, or nil.
local function linkPriceVariant(self, itemId, link)
    if type(link) ~= "string" then return nil end
    local containers = self.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if type(read) ~= "function" then return nil end
    local variant, linkId = read(link)
    if linkId == itemId then return variant end
    return nil
end

local function stackKey(itemId, variant)
    if variant == nil then return itemId end
    return itemId .. ":" .. variant
end

-- The key a carried stack is weighed under. On Retail a vendor can pay a different price for two links
-- of one item, and together the better-paid stack would hide the other, so each price is weighed for itself.
local function weighedKey(itemId, variant, unit)
    local key = stackKey(itemId, variant)
    if variant ~= nil or unit == nil or unit == refusals.dataValue(itemId) then return key end
    return key .. "@" .. unit
end

local function linkName(link)
    return type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
end

-- Read once and kept on the slot's record; false stands for none.
local function slotVariant(slot, itemId)
    local variant = slot.priceVariant
    if variant == nil then
        variant = linkPriceVariant(BBB, itemId or slot.id, slot.link) or false
        slot.priceVariant = variant
    end
    return variant or nil
end

-- ── The stores ──────────────────────────────────────────────────────────────

local function charDb(create)
    local db = rawget(_G, SV_GLOBAL)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[SV_GLOBAL] = db
    end
    return db
end

-- A store whose rows cannot be read is refused, never replaced: replacing it would lose the
-- player's history.
local function historyStore(create)
    local db = charDb(create)
    if db == nil then return nil end
    local store = db.vendorHistory
    if store == nil then
        if not create then return nil end
        store = { v = 1, nextVisit = 1, refused = 0, names = {}, merchants = {}, rows = {} }
        db.vendorHistory = store
    end
    if type(store) ~= "table" or type(store.rows) ~= "table" then return nil end
    if create then
        if type(store.names) ~= "table" then store.names = {} end
        if type(store.merchants) ~= "table" then store.merchants = {} end
    end
    return store
end

local function rowCap()
    return math.max(1, math.min(math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX, 1500)),
        ROWS_CEILING))
end

-- 0 where the list is full or the text is empty; the row is still recorded and the view asks the
-- client for the name.
local function intern(list, cap, text, bytes)
    if type(list) ~= "table" or type(text) ~= "string" or text == "" then return 0 end
    text = clip(text, bytes)
    for index = 1, #list do
        if list[index] == text then return index end
    end
    if #list >= cap then return 0 end
    list[#list + 1] = text
    return #list
end

-- `%.0f`, never `%d`: on Windows `%d` goes through a 32-bit long and wraps past 2^31 copper. Zero
-- is by hand because `%.0f` writes -0 as "-0", which the price pattern does not read.
local function cell(value)
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

local function packRow(r)
    return table.concat({ cell(r.at), cell(r.itemId), cell(r.variant or 0), cell(r.qty),
        cell(r.unit), cell(r.total), cell(r.quality or 0), cell(r.flags or 0),
        cell(r.visit or 0), cell(r.merchant or 0), cell(r.name or 0) }, ",")
end

-- Nil for a row this build cannot read: it is skipped, never repaired.
local function unpackRow(text)
    if type(text) ~= "string" or #text > 160 then return nil end
    local f = {}
    for part in text:gmatch("[^,]+") do f[#f + 1] = tonumber(part) end
    if #f ~= 11 then return nil end
    local row = {
        at = whole(f[1], 1, 2 ^ 40), itemId = whole(f[2], 1, 9999999),
        variant = whole(f[3], 0, 2 ^ 31), qty = whole(f[4], 1, 2 ^ 31),
        unit = whole(f[5], 0, 2 ^ 50), total = whole(f[6], 0, 2 ^ 50),
        quality = whole(f[7], 0, 20), flags = whole(f[8], 0, 255),
        visit = whole(f[9], 0, 2 ^ 31), merchant = whole(f[10], 0, MERCHANT_INDEX_MAX),
        name = whole(f[11], 0, NAME_INDEX_MAX),
    }
    -- A field out of range left no key.
    local fields = 0
    for _ in pairs(row) do fields = fields + 1 end
    return fields == #f and row or nil
end

local function hasFlag(flags, bit)
    return math.floor((flags or 0) / bit) % 2 == 1
end

local function withFlag(flags, bit)
    if hasFlag(flags, bit) then return flags end
    return (flags or 0) + bit
end

-- ── Listeners: the panes that repaint when a sale lands ─────────────────────

local listeners = {}
-- Moves on every change to the stored rows, for readers that compare instead of listening.
listeners.generation = 0

-- `fn` gets no arguments. An error in it costs that listener, never the capture.
local function listen(fn)
    if callable(fn) then listeners[#listeners + 1] = fn end
end

local function announce()
    for _, fn in ipairs(listeners) do pcall(fn) end
end

-- The item lock's reads for a sale noticed after its slot emptied; members are attached below.
local itemLock = {}

-- ── The recorded merchant prices (crafting's vendor source) ─────────────────

local function pricesStore(create)
    local db = charDb(create)
    if db == nil then return nil end
    local store = db.vendorPrices
    if store == nil then
        if not create then return nil end
        store = { v = 1, prices = {} }
        db.vendorPrices = store
    end
    if type(store) ~= "table" then return nil end
    if type(store.prices) ~= "table" then
        -- Only a cache, so an unreadable one starts again.
        if not create then return nil end
        store.prices = {}
    end
    return store
end

local function merchantReader()
    local ns = _G.C_MerchantFrame
    if type(ns) == "table" and callable(ns.GetItemInfo) and callable(_G.GetMerchantNumItems) then
        return function(index)
            local ok, info = guarded(ns.GetItemInfo, index)
            if not ok or type(info) ~= "table" then return nil end
            return tonumber(info.price), tonumber(info.stackCount), info.hasExtendedCost,
                info.numAvailable, info.isPurchasable
        end
    end
    if callable(_G.GetMerchantNumItems) and callable(_G.GetMerchantItemInfo) then
        return function(index)
            local ok, name, _, price, quantity, available, sold, _, extendedCost =
                guarded(_G.GetMerchantItemInfo, index)
            if not ok or name == nil then return nil end
            return tonumber(price), tonumber(quantity), extendedCost, available, sold
        end
    end
    return nil
end

--- How many the merchant holds, by a row's own count: nil for no limit (the client's -1, or a client
--- that does not say), else the number; false where the client keeps it secret.
function BBB.HeldByMerchant(available)
    if type(available) == "nil" then return nil end
    local n = tonumber(BBB.PlainValue(available))
    if n == nil then return false end
    return n >= 0 and n or nil
end

-- 9 is `Enum.ItemClass.Recipe`. Where the client does not say, WoW Forever's shipped recipe book
-- does.
local function teachesRecipe(itemId)
    local items = _G.C_Item
    local read = type(items) == "table" and items.GetItemInfoInstant or _G.GetItemInfoInstant
    local ok, _, _, _, _, _, class = guarded(read, itemId)
    if ok and BBB.PlainValue(class) == 9 then return true end
    local okBook, line = guarded(BBB.LevelingBookRecipeOfItem, BBB, itemId)
    return okBook and line ~= nil
end

--- Whether the item teaches a recipe or a profession's rank.
function BBB:ItemTeaches(itemId) return teachesRecipe(itemId) end

--- The ids to drop when `held`, a list of { id, at }, exceeds `cap`: goods no shipped recipe uses
--- first, then the oldest reading.
function BBB.MerchantGoodsOver(held, cap)
    local taken = BBB.LevelingBookReagent
    for _, entry in ipairs(held) do
        entry.taken = callable(taken) and taken(BBB, entry.id) == true
    end
    table.sort(held, function(a, b)
        if a.taken ~= b.taken then return b.taken end
        if a.at ~= b.at then return a.at < b.at end
        return tostring(a.id) < tostring(b.id)
    end)
    local gone = {}
    for index = 1, #held - cap do gone[index] = held[index].id end
    return gone
end

-- Records what the open merchant charges in gold, as copper:when:stock. Stock is -1 for no limit
-- and 0 for a recipe he holds few of or will not sell this character yet; prices from older
-- versions have no third part. A row that also costs a currency is skipped, since its gold is not
-- the whole price. Goods in counted stock are no supply, so they lose their kept price. Returns
-- each item's price for one, or false for counted goods; then every row as WhoSells.lua's SellerMet
-- takes it, and whether the whole list was read.
local function recordMerchantPrices(self)
    local offers, kept, rows, isWhole = {}, {}, {}, true
    local read = merchantReader()
    if read == nil or not callable(_G.GetMerchantItemLink) then return offers end
    local okCount, count = guarded(_G.GetMerchantNumItems)
    count = okCount and positive(count) or 0
    if count == 0 then return offers end
    local now = serverNow(self)
    if now == nil then return offers end
    local store = pricesStore(true)
    if store == nil then return offers end
    for index = 1, math.min(count, MAX_MERCHANT_ROWS) do
        local price, stack, extended, available, sold = read(index)
        local okLink, link = guarded(_G.GetMerchantItemLink, index)
        local id = okLink and BBB.Containers.ParseItemLink(readable(link)) or nil
        if id == nil then isWhole = false end
        local refused = BBB.PlainValue(sold) == false
        if id ~= nil and positive(price) and not extended then
            local unit = math.floor(price / math.max(1, positive(stack) or 1) + 0.5)
            local held = BBB.HeldByMerchant(available)
            rows[#rows + 1] = { id, unit, held = held, refused = refused }
            local seen = unit > 0 and cell(unit) .. ":" .. cell(now) .. ":" or nil
            if held == nil and not refused then
                if seen then offers[id], kept[id] = unit, seen .. "-1" end
            elseif held ~= false and not offers[id] then
                if not refused then offers[id], kept[id] = false, kept[id] or false end
                if seen and (refused or held > 0) and teachesRecipe(id) then kept[id] = seen .. "0" end
            end
        elseif id ~= nil then
            rows[#rows + 1] = { id, refused = refused, other = BBB.PlainValue(extended) == true }
        end
    end
    for id, entry in pairs(kept) do store.prices[id] = entry or nil end
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_PRICES_MAX, 300)))
    local held = 0
    for _ in pairs(store.prices) do held = held + 1 end
    if held > cap then
        local list = {}
        for id, value in pairs(store.prices) do
            list[#list + 1] = { id = id,
                at = type(value) == "string" and tonumber(value:match("^%d+:(%d+)")) or 0 }
        end
        for _, id in ipairs(BBB.MerchantGoodsOver(list, cap)) do store.prices[id] = nil end
    end
    return offers, rows, isWhole
end

--- Returns `copper, at, unlimited` as this character last saw it. `unlimited` is false for a recipe
--- he had few of or would not sell yet, and nil for a price kept before stock was read.
function BBB:VendorPriceFor(itemId)
    local store = pricesStore(false)
    local id = tonumber(itemId)
    if store == nil or id == nil then return nil end
    local value = store.prices[id]
    if type(value) ~= "string" then return nil end
    local copper, at, held = value:match("^(%d+):(%d+):?(%-?%d*)$")
    copper, at = tonumber(copper), tonumber(at)
    if copper == nil or copper <= 0 then return nil end
    if held == "" then return copper, at end
    return copper, at, held == "-1"
end

-- ── The client reads a visit is built from ──────────────────────────────────

-- One carried slot as the history keeps it, or nil when empty or unreadable. `key` falls back to
-- the base id, unlike the logistics key: the history records what was sold, not which stack to
-- touch. `noValue` is nil where the client does not say.
local function historySlot(slotRead)
    if slotRead == nil or slotRead.itemId == nil then return nil end
    local id = slotRead.itemId
    local key = "i:" .. id
    if slotRead.variant then key = key .. ":" .. slotRead.variant end
    -- Both names are kept because a buyback entry may carry only a name, which can match either.
    local link = slotRead.link
    local named = linkName(link)
    return {
        id = id, variant = slotRead.variant or 0, key = key,
        count = slotRead.count,
        name = itemFacts(id) or named, linkName = named,
        quality = slotRead.quality, bound = slotRead.bound == true,
        noValue = BBB.PlainValue(slotRead.noValue), locked = slotRead.locked,
        bag = slotRead.bag, slot = slotRead.slot, link = link,
    }
end

-- One walk: totals and sale facts per key, and `byName` for a buyback entry that carries only a
-- name.
local function snapshotBags()
    local api = BBB.Containers.readApi()
    local out = { byKey = {}, byName = {}, locked = 0 }
    if api == nil then return out end
    local scratch, walk = {}, {}
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag, MAX_SLOTS) do
            local read = BBB.Containers.readSlot(api, bag, slot, scratch)
            if read ~= nil then
                refusals.hear(walk, read)
                if read.locked then out.locked = out.locked + 1 end
            end
            local record = historySlot(read)
            if record ~= nil then
                local held = out.byKey[record.key]
                if held == nil then
                    held = { id = record.id, variant = record.variant, count = 0,
                        name = record.name, quality = record.quality, bound = false,
                        noValue = record.noValue, slots = {} }
                    out.byKey[record.key] = held
                end
                held.count = held.count + record.count
                if record.bound then held.bound = true end
                held.slots[#held.slots + 1] = record
                for _, name in ipairs({ record.name or false, record.linkName or false }) do
                    if name and out.byName[name] == nil then out.byName[name] = record.key end
                end
            end
        end
    end
    refusals.settle(walk)
    return out
end

local variantRule = {}

-- A Retail price key belongs only to this check. The sale history and buyback book keep their
-- numeric item versions. No price by item id can clear a sale of unresolved gear.
function variantRule.quoted(self, id, link)
    if not self.RetailVariantKey then return linkPriceVariant(self, id, link) end
    local key, item = self.RetailVariantKey(link)
    if item == id and key then return key end
    -- A failed class read cannot establish that the item-wide price applies.
    return nil, self.RetailRequiresVariant(id) ~= false
end

function variantRule.stack(slot, itemId)
    if not BBB.RetailVariantKey then return slotVariant(slot, itemId) end
    return variantRule.quoted(BBB, itemId or slot.id, slot.link)
end

-- Without an entry link, every stack that could have left must agree on the price key.
local function versionLink(held)
    local link, variant = nil, nil
    for _, slot in ipairs(held.slots) do
        local named = variantRule.stack(slot, held.id)
        if named == nil or (variant ~= nil and named ~= variant) then return nil end
        link, variant = slot.link, named
    end
    return link, variant
end

-- Nil where this client has no reader for the buyback list or leaves any of it out: an entry that is
-- not read is not one bought back. With `partly` such an entry stands in the list as `unread`. Where
-- only the name is missing, the item's id and price say which it is.
local function readBuyback(partly)
    if not callable(_G.GetNumBuybackItems) or not callable(_G.GetBuybackItemInfo) then
        return nil
    end
    local okCount, n = guarded(_G.GetNumBuybackItems)
    n = okCount and whole(BBB.PlainValue(n), 0, math.huge) or nil
    if n == nil then return nil end
    local ns = _G.C_MerchantFrame
    local byId = type(ns) == "table" and callable(ns.GetBuybackItemID) and ns.GetBuybackItemID
        or nil
    local list = {}
    for index = 1, math.min(n, BUYBACK_WINDOW) do
        local ok, name, _, price, quantity = guarded(_G.GetBuybackItemInfo, index)
        name = ok and readable(name) or nil
        local entry = { name = name, price = positive(price) or 0, qty = positive(quantity) or 1 }
        if byId then
            local okId, id = guarded(byId, index)
            if okId then entry.itemId = positive(id) end
        end
        if name == nil and (entry.itemId == nil or entry.price == 0 or positive(quantity) == nil) then
            if not partly then return nil end
            entry.unread = true
        end
        local okLink, link = guarded(_G.GetBuybackItemLink, index)
        link = okLink and readable(link) or nil
        -- For a buyback whose sale no row or record holds.
        entry.linkId = link and tonumber(link:match("item:(%d+)")) or nil
        local version = link and variantRule.quoted(BBB, entry.itemId or entry.linkId, link) or nil
        if type(version) == "string" then
            entry.link, entry.retailKey = link, version
        elseif version then
            entry.link, entry.version = link, version
        elseif link then
            entry.plain = true
        end
        list[#list + 1] = entry
    end
    return list
end

local function sameEntry(a, b)
    if a == nil or b == nil then return false end
    if a.qty ~= b.qty or a.price ~= b.price then return false end
    -- Two versions of one item at the same count and price are two entries.
    if a.version ~= nil and b.version ~= nil and a.version ~= b.version then return false end
    if a.retailKey and b.retailKey and a.retailKey ~= b.retailKey then return false end
    if a.itemId ~= nil and b.itemId ~= nil then return a.itemId == b.itemId end
    return a.name == b.name
end

-- A list with nothing in it read yet could not show that sales had shifted it, once it is full.
local function noneRead(list)
    for _, entry in ipairs(list or {}) do
        if not entry.unread then return false end
    end
    return list ~= nil and #list > 0
end

-- A pending sale and its later buyback must see the same entry even if its link arrives late.
function variantRule.carry(prev, cur, drop, skip)
    if not BBB.RetailVariantKey then return end
    local j = 1
    for i = drop + 1, #prev do
        if i ~= skip then
            local old, fresh = prev[i], cur[j]
            if not old.unread then
                old.itemId, old.name = fresh.itemId or old.itemId, fresh.name or old.name
                if fresh.retailKey then
                    old.link, old.linkId = fresh.link, fresh.linkId
                    old.retailKey, old.plain = fresh.retailKey, nil
                elseif fresh.plain and not old.retailKey then
                    old.plain = true
                end
                cur[j] = old
            end
            j = j + 1
        end
    end
end

-- Returns the entries added (sales) and removed (buybacks), or nil where the change is unclear. An
-- entry the visit's opening could not read is any that stands in its place. A full list that keeps
-- nothing of the last reading in place is not twelve new sales: a client that replaces a slot in place
-- looks the same, so the money settles it.
local function diffBuyback(prev, cur)
    local n, m = #prev, #cur
    local function stands(a, b) return a.unread or sameEntry(a, b) end
    if m == n - 1 then
        local best, removed, ambiguous = -1
        for skip = 1, n do
            local match, j, score = true, 1, 0
            for i = 1, n do
                if i ~= skip then
                    if not stands(prev[i], cur[j]) then match = false break end
                    if prev[i].retailKey and cur[j].retailKey then score = score + 1 end
                    j = j + 1
                end
            end
            if match then
                if score > best then
                    best, removed, ambiguous = score, skip, false
                elseif score == best then
                    if prev[skip].retailKey ~= prev[removed].retailKey then
                        ambiguous = true
                    elseif prev[skip].receipt then
                        -- The session matches indistinguishable sales newest first.
                        removed = skip
                    end
                end
            end
        end
        if ambiguous then return nil, nil, true end
        if removed then
            variantRule.carry(prev, cur, 0, removed)
            return {}, { prev[removed] }
        end
    end
    for drop = 0, n do
        local keep = n - drop
        if keep <= m then
            local match = true
            for i = 1, keep do
                if not stands(prev[drop + i], cur[i]) then match = false break end
            end
            -- Entries scroll off the front only when the list is full, and at least one must
            -- survive to prove a shift.
            if match and (drop == 0 or (m >= BUYBACK_WINDOW and keep > 0)) then
                local added = {}
                variantRule.carry(prev, cur, drop)
                for i = keep + 1, m do added[#added + 1] = cur[i] end
                return added, {}
            end
        end
    end
    return nil
end

-- ── Recording ───────────────────────────────────────────────────────────────

local visit = nil      -- the visit in progress, or the last one
-- Each visit's `serial`. A sale's row index cannot tell visits apart, since after a clear a later
-- sale reuses it.
local visitsOpened = 0
-- Earlier visits that proved a sale, oldest first, so a buyback at another merchant still marks the
-- sale in the visit that made it. BUYBACK_WINDOW of them are enough: with a sale each they fill the
-- buyback list.
local pastVisits = {}
-- This session's recorded sales, oldest first, at most BUYBACK_WINDOW: an older sale has left the
-- buyback list.
local session = {}
-- The buyback list as it stood when this session first opened a merchant, from the first reading that
-- names all of it; nil until then. It holds sales made before a /reload, which `session` cannot know; a
-- buyback of one is matched to its stored row.
local inherited = nil
-- How many of the newest rows to search for a sale from before a /reload. An entry still in the
-- list has at most eleven later sales, plus what was bought back since.
local MATCH_ROWS = 4 * BUYBACK_WINDOW

local function merchantText()
    local unitName = rawget(_G, "UnitName")
    local name = nil
    if callable(unitName) then
        local ok, value = pcall(unitName, "npc")
        if ok then name = readable(value) end
    end
    local zone = nil
    if callable(_G.GetRealZoneText) then
        local ok, value = pcall(_G.GetRealZoneText)
        if ok then zone = readable(value) end
    end
    if name and zone then return name .. " (" .. zone .. ")" end
    return name or zone
end

-- The new row's index, or nil and "full" at the cap; nil alone for an unreadable store or no clock.
local function writeRow(self, sale)
    local store = historyStore(true)
    if store == nil then return nil end
    if #store.rows >= rowCap() then
        store.refused = (whole(store.refused, 0, 2 ^ 31) or 0) + 1
        return nil, "full"
    end
    local at = serverNow(self) or 0
    if at <= 0 then return nil end
    if visit ~= nil and visit.ordinal == nil then
        visit.ordinal = whole(store.nextVisit, 1, 2 ^ 31) or 1
        store.nextVisit = visit.ordinal + 1
        visit.merchantIndex = intern(store.merchants, math.min(MERCHANT_INDEX_MAX,
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 400))),
            visit.merchant, MERCHANT_BYTES)
    end
    local flags = 0
    if sale.bound then flags = withFlag(flags, FLAG_BOUND) end
    if sale.byItemValue then flags = withFlag(flags, FLAG_ITEM_VALUE) end
    -- On WoW Forever the version is the one bonus id in the link; the field the stack's own variant
    -- comes from is empty there.
    local row = {
        at = at, itemId = sale.itemId,
        variant = linkPriceVariant(self, sale.itemId, sale.link) or sale.variant or 0,
        qty = sale.qty,
        unit = math.floor(sale.total / sale.qty), total = sale.total,
        quality = sale.quality or 0, flags = flags,
        visit = visit and visit.ordinal or 0,
        merchant = visit and visit.merchantIndex or 0,
        name = intern(store.names, math.min(NAME_INDEX_MAX,
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_NAMES, 400))), sale.name,
            SAVED_NAME_BYTES),
    }
    store.rows[#store.rows + 1] = packRow(row)
    listeners.generation = listeners.generation + 1
    return #store.rows
end

-- One ledger row through the money chokepoint, contained: a producer never pays for the
-- ledger's fault. `back`: a sale bought back, which joins no purchase there.
local function bookLedger(self, kind, itemId, name, qty, total, back)
    if not callable(self.RecordLedgerObservation) then return end
    pcall(self.RecordLedgerObservation, self, kind, {
        basis = "bag_diff", itemId = itemId, itemName = name, qty = qty,
        unitCopper = math.floor(total / qty), totalCopper = total, back = back,
    })
end

-- At the merchant's opening this file hears MERCHANT_SHOW before the dock mounts, so with `opening`
-- the dock's stored open state answers instead.
local function dockOnScreen(opening)
    local byId = UI.DockById
    if not callable(byId) then return false end
    local ok, dock = pcall(byId, "merchant")
    if not ok or type(dock) ~= "table" then return false end
    if callable(dock.IsOpen) and dock:IsOpen() then return true end
    if not opening or not (callable(dock.IsWired) and dock:IsWired()) then return false end
    -- The player's Settings switch keeps the dock off every visit.
    if callable(UI.DockSwitchedOff) and UI.DockSwitchedOff("merchant") then return false end
    local read, state = pcall(UI.WindowState)
    if not read or type(state) ~= "table" then return false end
    local fields = UI.DOCK_OPEN_FIELD
    local field = type(fields) == "table" and fields.merchant or "merchantDockOpen"
    return state[field] ~= false
end

-- The dock's callout says a sold stack's worth and points at Buyback, so chat need not.
local function calloutOnScreen() return dockOnScreen(false) end

-- Only a stored `false` is off; an unreadable section is not.
local function vendorChatSwitchedOff(self)
    local ok, chat = pcall(self.ProfileTable, self, "chat")
    return ok and type(chat) == "table" and chat.vendor == false
end

local function warningName(warning)
    return warning.name or itemFacts(warning.itemId)
        or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", warning.itemId)
end

-- The most letters in one chat line.
local LINE_CHARS = 100

-- The name gives way first where the line would run past LINE_CHARS.
local function namedLine(build, name)
    local line = build(name)
    local over = BBB.LettersWide(line) - LINE_CHARS
    if over <= 0 then return line end
    return build(BBB.ClipLetters(name, BBB.LettersWide(name) - over))
end

-- What a sold line has named this session; a second sale of the same says nothing more.
local soldSaid = {}

-- A locked, a kept, a needed and a worth-more sale of one item each get their own line.
local function saidKeyOf(warning)
    return (warning.held and "held:" or warning.kept and "kept:" or warning.needed and "needed:" or "")
        .. stackKey(warning.itemId, warning.variant)
end

-- Whether the bags hold fewer than the character needs and some of it must then be bought. A sale
-- that leaves enough in the bags or the bank took nothing needed.
function itemLock.short(self, itemId)
    if not callable(self.NeedCount) then return false end
    local ok, need = pcall(self.NeedCount, self, itemId)
    need = ok and tonumber(need) or 0
    if need <= 0 then return false end
    for _, held in pairs(visit ~= nil and visit.bags and visit.bags.byKey or {}) do
        if held.id == itemId then need = need - held.count end
    end
    if need <= 0 or not callable(self.NeedToBuy) then return need > 0 end
    local okBuy, buy = pcall(self.NeedToBuy, self, itemId)
    return okBuy and (tonumber(buy) or 0) > 0
end

-- The visit's books, the warning and the ledger row do not depend on the store: a full history
-- still warns and still books the money.
local function recordSale(self, sale)
    if BBB.VENDOR_HISTORY_ENABLED == false then return end
    local index, why = writeRow(self, sale)
    -- The same version `writeRow` stores.
    local version = linkPriceVariant(self, sale.itemId, sale.link) or sale.variant or 0
    local retailKey = self.RetailVariantKey and sale.link and variantRule.quoted(self, sale.itemId, sale.link)
    if index ~= nil then
        session[#session + 1] = { index = index, itemId = sale.itemId, name = sale.name,
            entryName = sale.entryName, qty = sale.qty, total = sale.total, visit = visit,
            version = version, retailKey = retailKey, receipt = sale.receipt }
        while #session > BUYBACK_WINDOW do table.remove(session, 1) end
    end
    local made = { index = index, itemId = sale.itemId, variant = sale.variant or 0,
        version = version, retailKey = retailKey, receipt = sale.receipt,
        qty = sale.qty, total = sale.total, bound = sale.bound, quality = sale.quality,
        name = linkName(sale.link) or sale.name, entryName = sale.entryName,
        byItemValue = sale.byItemValue }
    visit.sales[#visit.sales + 1] = made
    if index == nil and why == "full" then visit.unrecorded = visit.unrecorded + 1 end
    -- One line a sale: locked first, then kept, then needed, then worth more. The dock's press
    -- sells none of the first three, so such a sale was made by hand.
    local gone = itemLock.take(sale)
    local kept = not gone and callable(self.VendorSellKeptKnown)
        and self:VendorSellKeptKnown(sale.itemId)
    local warning = gone and { itemId = sale.itemId, variant = sale.variant or 0,
            qty = sale.qty, link = sale.link, held = true }
        or kept and { itemId = sale.itemId, variant = sale.variant or 0, qty = sale.qty,
            link = sale.link, vendorTotal = sale.total, kept = true }
        or itemLock.short(self, sale.itemId) and { itemId = sale.itemId,
            variant = sale.variant or 0, qty = sale.qty, link = sale.link,
            vendorTotal = sale.total, needed = true }
        or not sale.bound and self:VendorSaleWarning(sale.itemId, sale.qty,
            sale.total, sale.link, sale.quality) or nil
    if warning ~= nil then
        warning.name = linkName(warning.link) or sale.name
        -- So a buyback of that sale takes the warning with it.
        warning.sale = made
        visit.warnings[#visit.warnings + 1] = warning
        -- In chat only while the dock's callout is not on screen and the player's chat switch
        -- allows it.
        local said = saidKeyOf(warning)
        if callable(self.Print) and not calloutOnScreen() and not vendorChatSwitchedOff(self) then
            if not soldSaid[said] then
                soldSaid[said] = true
                visit.unsaid[#visit.unsaid + 1] = warning
            else
                -- Without a line only because its item's line is waiting or said, so it may
                -- take that line's place if that sale is bought back.
                warning.lineless = true
            end
        end
    end
end

-- Whether the reason for the warning still holds: always for a locked stack, while kept for a kept
-- item, while the bags are short for a needed one.
function itemLock.stands(self, warning, memo)
    if warning.held then return true end
    if warning.needed then return itemLock.short(self, warning.itemId) end
    return itemLock.keeps(self, warning.itemId, memo)
end

-- One chat line a turn. Locked sales go first, then kept, then needed, each in its own line; the
-- worth-more sales share one that names the first and counts the rest, those whose item the Buyback
-- tab still holds before the others.
local function sayUnsaid(self)
    local unsaid = visit ~= nil and visit.unsaid or nil
    if unsaid == nil or #unsaid == 0 then return end
    for _, own in ipairs({ "held", "kept", "needed" }) do
        local i = 1
        while i <= #unsaid do
            local warning = unsaid[i]
            if not warning[own] then
                i = i + 1
            elseif not itemLock.stands(self, warning) then
                -- No longer kept or needed by its turn, so the item's worth-more warning takes its
                -- place, unless the sale was bound or that line is already waiting or said.
                soldSaid[saidKeyOf(warning)] = nil
                local sale = type(warning.sale) == "table" and warning.sale or nil
                local ok, worth = false, nil
                if not (sale and sale.bound) then
                    ok, worth = pcall(self.VendorSaleWarning, self, warning.itemId, warning.qty,
                        warning.vendorTotal, warning.link, sale and sale.quality)
                end
                if ok and type(worth) == "table" and not soldSaid[saidKeyOf(worth)] then
                    soldSaid[saidKeyOf(worth)] = true
                    worth.name, worth.sale = warning.name, warning.sale
                    unsaid[i], i = worth, i + 1
                else
                    table.remove(unsaid, i)
                end
            else
                table.remove(unsaid, i)
                visit.saidSale = true
                pcall(self.Print, self, itemLock.soldLine(warning, true))
                return
            end
        end
    end
    if #unsaid == 0 then return end
    local back, gone = {}, {}
    for _, warning in ipairs(unsaid) do
        local list = itemLock.inBuyback(warning.sale, true) and back or gone
        list[#list + 1] = warning
    end
    local held = #back > 0
    local say = held and back or gone
    visit.saidSale = true
    visit.unsaid = held and gone or {}
    local more = #say - 1
    pcall(self.Print, self, namedLine(function(name)
        if held and more == 0 then
            return BBB.FormatLabel("VENDOR_WARN_SOLD", "Buy back %s: worth more at auction.", name)
        elseif held then
            return BBB.FormatLabel("VENDOR_WARN_SOLD_MANY",
                "Buy back %s and %d more: worth more at auction.", name, more)
        elseif more == 0 then
            return BBB.FormatLabel("VENDOR_WARN_SOLD_GONE", "Sold %s: worth more at auction.", name)
        end
        return BBB.FormatLabel("VENDOR_WARN_SOLD_GONE_MANY",
            "Sold %s and %d more: worth more at auction.", name, more)
    end, warningName(say[1])))
end

-- By the client's id where the entry carries one, else by name. Versions are compared only where
-- both name one.
local function entryNamesItem(entry, sale, version)
    if entry.receipt and sale.receipt and entry.receipt ~= sale.receipt then return false end
    if entry.retailKey and sale.retailKey and entry.retailKey ~= sale.retailKey then return false end
    if (version or 0) ~= 0 and (sale.version or 0) ~= 0 and sale.version ~= version then return false end
    if entry.itemId ~= nil then return sale.itemId == entry.itemId end
    return entry.name ~= nil and (sale.name == entry.name or sale.entryName == entry.name)
end

local function entryNamesSale(entry, sale, version)
    if entry.qty ~= sale.qty or entry.price ~= sale.total then return false end
    return entryNamesItem(entry, sale, version)
end

-- Which stack of `sale` the entry is: its place in `sale.stacks`, 0 for units no entry has shown
-- yet, nil for neither.
local function stackOf(sale, entry)
    local shown, at = 0, nil
    for i, qty in ipairs(sale.stacks or {}) do
        shown = shown + qty
        if at == nil and qty == entry.qty then at = i end
    end
    if at ~= nil then return at end
    return entry.qty <= sale.qty - shown and 0 or nil
end

-- Whether `entry` is one stack of a `sale` the money proved for several stacks at once: fewer
-- units, the same price each, and a stack the sale can still hold.
local function entryNamesPart(entry, sale, version)
    if not sale.byItemValue or sale.boughtBack or entry.qty >= sale.qty then return false end
    if entry.price * sale.qty ~= sale.total * entry.qty then return false end
    if stackOf(sale, entry) == nil then return false end
    return entryNamesItem(entry, sale, version)
end

-- Whether the row is the sale `entry` names and is not bought back yet. Versions are compared only
-- where both name one.
local function rowNamedBy(store, row, entry, version)
    if row == nil or hasFlag(row.flags, FLAG_BOUGHT_BACK) then return false end
    if row.qty ~= entry.qty or row.total ~= entry.price then return false end
    if (version or 0) ~= 0 and (row.variant or 0) ~= 0 and row.variant ~= version then return false end
    if entry.itemId ~= nil then return row.itemId == entry.itemId end
    if entry.name == nil then return false end
    local stored = store.names and row.name > 0 and store.names[row.name] or nil
    return stored == entry.name or itemFacts(row.itemId) == entry.name
end

-- Searches the last MATCH_ROWS rows and skips those in `claimed`.
local function newestRowFor(store, entry, claimed, version)
    local first = math.max(1, #store.rows - MATCH_ROWS + 1)
    for index = #store.rows, first, -1 do
        if not (claimed and claimed[index])
            and rowNamedBy(store, unpackRow(store.rows[index]), entry, version) then
            return index
        end
    end
    return nil
end

local function takeFrom(list, entry)
    if type(list) ~= "table" then return false end
    for i = 1, #list do
        if sameEntry(list[i], entry) then return table.remove(list, i) end
    end
    return false
end

-- The oldest unreturned sale of the item `said` names that got no line because that item's line was
-- already waiting, in any visit this session holds.
local function linelessHeir(said)
    local visits = {}
    for i, held in ipairs(pastVisits) do visits[i] = held end
    visits[#visits + 1] = visit
    for _, held in ipairs(visits) do
        for _, other in ipairs(held.warnings or {}) do
            if other.lineless and type(other.sale) == "table" and not other.sale.boughtBack
                and saidKeyOf(other) == said then
                return other
            end
        end
    end
    return nil
end

-- A waiting line whose sale was bought back goes at once. A sale of the same item without a line
-- takes its place; with none, a later sale may have one.
local function unqueueBoughtBack()
    local unsaid = visit ~= nil and visit.unsaid or nil
    if unsaid == nil then return end
    for i = #unsaid, 1, -1 do
        local warning = unsaid[i]
        if type(warning.sale) == "table" and warning.sale.boughtBack then
            local said = saidKeyOf(warning)
            local heir = linelessHeir(said)
            if heir ~= nil then
                heir.lineless = nil
                unsaid[i] = heir
            else
                table.remove(unsaid, i)
                soldSaid[said] = nil
            end
        end
    end
end

-- For a buyback here of a sale made elsewhere: the list to sell leaves the item out for the rest of
-- this visit.
local function keepBoughtBack(key)
    if visit ~= nil then visit.backKeys[key] = true end
end

-- `made` is the visit that sold the row, where it is not this one.
local function flagBoughtBack(store, index, made)
    local row = unpackRow(store.rows[index])
    if row == nil or hasFlag(row.flags, FLAG_BOUGHT_BACK) then return false end
    row.flags = withFlag(row.flags, FLAG_BOUGHT_BACK)
    store.rows[index] = packRow(row)
    listeners.generation = listeners.generation + 1
    made = made or visit
    local here = false
    if made ~= nil then
        -- The sale stops counting as sold, and its warning stops asking for a buyback that already
        -- happened.
        for _, sale in ipairs(made.sales) do
            if sale.index == index then
                sale.boughtBack = true
                here = made == visit
            end
        end
        unqueueBoughtBack()
    end
    if not here then keepBoughtBack(row.itemId .. ":" .. row.variant) end
    return true
end

-- One stack of a sale the money proved for several was bought back: its units come off the sale,
-- its stored row, its session record and its warning.
local function takePart(store, made, sale, entry)
    local at = stackOf(sale, entry)
    if at ~= nil and at > 0 then table.remove(sale.stacks, at) end
    sale.qty, sale.total = sale.qty - entry.qty, sale.total - entry.price
    for _, warning in ipairs(made.warnings) do
        if warning.sale == sale then
            warning.qty = sale.qty
            if warning.vendorTotal ~= nil then warning.vendorTotal = sale.total end
        end
    end
    if sale.index == nil then return end
    for _, held in ipairs(session) do
        if held.index == sale.index then held.qty, held.total = sale.qty, sale.total end
    end
    local row = store ~= nil and unpackRow(store.rows[sale.index]) or nil
    if row == nil then return end
    row.qty, row.total = sale.qty, sale.total
    store.rows[sale.index] = packRow(row)
    listeners.generation = listeners.generation + 1
end

-- Marks the sale a buyback took back: the newest of this session's that matches, else the newest
-- matching stored row from before a /reload. A buyback of this visit's own sale nets out of what
-- the visit books at its end. One of an earlier visit's sale books a purchase. One from before a
-- /reload books nothing: this session cannot tell whether it was booked already. Returns false for
-- an entry of this session whose sale nothing has proved.
local function markBoughtBack(self, entry)
    -- The version the entry's own link names is the one bought back, however its sale was named.
    local id = entry.itemId or entry.linkId
    local named = id ~= nil and linkPriceVariant(self, id, entry.link) or nil
    if named ~= nil then keepBoughtBack(id .. ":" .. named) end
    -- With an unreadable store no row is flagged; the visits' own sales are still searched.
    local store = historyStore(false)
    for i = #session, 1, -1 do
        local sale = session[i]
        if store ~= nil and entryNamesSale(entry, sale, named)
            and flagBoughtBack(store, sale.index, sale.visit) then
            table.remove(session, i)
            if sale.visit ~= visit then
                bookLedger(self, "vendor_purchase_observed", sale.itemId, sale.name,
                    entry.qty, entry.price, true)
            end
            return true
        end
    end
    -- A sale of this visit that the full history could not keep has no row to flag.
    if visit ~= nil then
        for i = #visit.sales, 1, -1 do
            local sale = visit.sales[i]
            if sale.index == nil and not sale.boughtBack and entryNamesSale(entry, sale, named) then
                sale.boughtBack = true
                unqueueBoughtBack()
                return true
            end
        end
    end
    -- An earlier visit's sale without a row: that visit booked it, so the purchase is booked back.
    for v = #pastVisits, 1, -1 do
        local sales = pastVisits[v].sales
        for i = #sales, 1, -1 do
            local sale = sales[i]
            if sale.index == nil and not sale.boughtBack and entryNamesSale(entry, sale, named) then
                sale.boughtBack = true
                keepBoughtBack(sale.itemId .. ":" .. sale.version)
                unqueueBoughtBack()
                bookLedger(self, "vendor_purchase_observed", sale.itemId, sale.name,
                    entry.qty, entry.price, true)
                return true
            end
        end
    end
    -- One stack of a sale the money proved for several. An earlier visit booked the whole sale, so
    -- the purchase is booked back.
    local visits = { visit }
    for v = #pastVisits, 1, -1 do visits[#visits + 1] = pastVisits[v] end
    for _, made in ipairs(visits) do
        for i = #made.sales, 1, -1 do
            local sale = made.sales[i]
            if entryNamesPart(entry, sale, named) then
                takePart(store, made, sale, entry)
                keepBoughtBack(sale.itemId .. ":" .. sale.version)
                if made ~= visit then
                    bookLedger(self, "vendor_purchase_observed", sale.itemId, sale.name,
                        entry.qty, entry.price, true)
                end
                return true
            end
        end
    end
    if takeFrom(inherited, entry) then
        local index = store ~= nil and newestRowFor(store, entry, nil, named) or nil
        local row = index ~= nil and unpackRow(store.rows[index]) or nil
        if callable(self.VendorUnmarkedBack) then
            pcall(self.VendorUnmarkedBack, self, row and row.itemId or id, row and row.variant or named, entry.qty)
        end
        if index ~= nil then return flagBoughtBack(store, index) end
        -- A sale from before the /reload without a row: nothing to flag, but the item still stays
        -- off this visit's list to sell.
        if id ~= nil then keepBoughtBack(id .. ":" .. (named or 0)) end
        return true
    end
    return false
end

-- The live list while a merchant is open, else the closed visit's last reading.
local function lastBuyback()
    if visit ~= nil and not visit.open then return visit.buyback end
    return readBuyback() or (visit and visit.buyback) or nil
end

function itemLock.api()
    local lock = rawget(BBB, "ItemLock")
    return type(lock) == "table" and lock or nil
end

function itemLock.carried()
    local out, lock = {}, itemLock.api()
    local ok, list = false, nil
    if lock ~= nil and callable(lock.entries) then ok, list = pcall(lock.entries) end
    for _, entry in ipairs(ok and type(list) == "table" and list or {}) do
        if type(entry) == "table" and entry.away ~= true and type(entry.guid) == "string" then
            out[entry.guid] = true
        end
    end
    return out
end

-- A lock pressed since the last reading still names its stack's sale.
function itemLock.changed()
    if visit == nil or not visit.open then return end
    for guid in pairs(itemLock.carried()) do visit.locks[guid] = true end
    announce()
end

function itemLock.listen()
    local lock = itemLock.api()
    if itemLock.heard or lock == nil or not callable(lock.onChange) then return end
    itemLock.heard = pcall(lock.onChange, itemLock.changed)
end

-- Collects the locked stacks of `key` that left between the two readings. A slot that still holds
-- the key kept its stack: a merchant takes a locked stack only whole, so one that shrank was used
-- or split. An emptied slot counts by the lock last seen in it, if that lock was carried at the
-- last reading or pressed since.
function itemLock.left(key, prev, now)
    if next(visit.locks) == nil then return end
    local lock = itemLock.api()
    if lock == nil or not callable(lock.lastHeldAt) then return end
    local stays = {}
    for _, record in ipairs(now and now.slots or {}) do
        stays[record.bag .. ":" .. record.slot] = true
    end
    for _, record in ipairs(prev.slots) do
        if not stays[record.bag .. ":" .. record.slot] then
            local ok, entry = pcall(lock.lastHeldAt, record.bag, record.slot)
            local id = ok and type(entry) == "table" and type(entry.key) == "string"
                and tonumber(entry.key:match("^i:(%d+)")) or nil
            if id == prev.id and visit.locks[entry.guid] then
                local list = visit.heldLeft[key] or {}
                visit.heldLeft[key] = list
                list[#list + 1] = { count = record.count }
            end
        end
    end
end

-- Takes the locked stack this sale sold off the visit's list: one of exactly its count, or, for a
-- sale the money proved (which sums several stacks), one no larger.
function itemLock.take(sale)
    local list = visit ~= nil and sale.key and visit.heldLeft[sale.key] or nil
    if list == nil then return nil end
    for i, gone in ipairs(list) do
        if gone.count == sale.qty then return table.remove(list, i) end
    end
    for i, gone in ipairs(sale.byItemValue and list or {}) do
        if gone.count <= sale.qty then return table.remove(list, i) end
    end
    return nil
end

-- Whether the Buyback tab holds the sale, or with `alike` any of its item.
function itemLock.inBuyback(sale, alike)
    if type(sale) ~= "table" or sale.boughtBack then return false end
    for _, entry in ipairs(lastBuyback() or {}) do
        if entryNamesSale(entry, sale, entry.version) or entryNamesPart(entry, sale, entry.version)
            or (alike and entryNamesItem(entry, sale, entry.version)) then
            return true
        end
    end
    return false
end

itemLock.NEEDED = {
    route = function(name)
        return BBB.FormatLabel("VENDOR_NEEDED_SOLD_ROUTE", "Buy back %s: your leveling route needs it.",
            name)
    end,
    queue = function(name)
        return BBB.FormatLabel("VENDOR_NEEDED_SOLD_QUEUE", "Buy back %s: your craft queue needs it.",
            name)
    end,
    quest = function(name)
        return BBB.FormatLabel("VENDOR_NEEDED_SOLD_QUEST", "Buy back %s: a quest needs it.", name)
    end,
    crate = function(name)
        return BBB.FormatLabel("VENDOR_NEEDED_SOLD_CRATE", "Buy back %s: a crate needs it.", name)
    end,
    several = function(name)
        return BBB.FormatLabel("VENDOR_NEEDED_SOLD_BUYBACK", "Buy back %s: you still need it.", name)
    end,
}

-- Says "buy back" only while the buyback list still holds the sale.
function itemLock.soldLine(warning, chat)
    local back = itemLock.inBuyback(warning.sale)
    local source = warning.needed and callable(BBB.NeedSource) and BBB:NeedSource(warning.itemId)
        or nil
    local function build(name)
        if warning.needed and back then
            return (itemLock.NEEDED[source] or itemLock.NEEDED.several)(name)
        elseif warning.needed then
            return BBB.FormatLabel("VENDOR_NEEDED_SOLD", "Sold %s: you still need it.", name)
        elseif warning.kept and back then
            return BBB.FormatLabel("VENDOR_KEPT_SOLD_BUYBACK", "Buy back %s: it's marked Keep.",
                name)
        elseif warning.kept then
            return BBB.FormatLabel("VENDOR_KEPT_SOLD", "Sold %s: it's marked Keep.", name)
        elseif back then
            return BBB.FormatLabel("ITEM_LOCK_SOLD_BUYBACK", "Buy back %s: it was locked.", name)
        end
        return BBB.FormatLabel("ITEM_LOCK_SOLD", "Sold %s: it was locked.", name)
    end
    if chat then return namedLine(build, warningName(warning)) end
    return build(warningName(warning))
end

--- The stored rows whose sale is still in the buyback list, as a set of row indexes, sales from
--- before a /reload included.
function BBB:VendorBuybackRows()
    local out = {}
    local store = historyStore(false)
    local list = lastBuyback()
    if store == nil or type(list) ~= "table" or #list == 0 then return out end
    local live = {}
    for i, entry in ipairs(list) do live[i] = entry end
    for i = #session, 1, -1 do
        local sale = session[i]
        for j = #live, 1, -1 do
            if entryNamesSale(live[j], sale, live[j].version) then
                out[sale.index] = true
                table.remove(live, j)
                break
            end
        end
    end
    local earlier = {}
    for i, entry in ipairs(inherited or {}) do earlier[i] = entry end
    for j = #live, 1, -1 do
        if takeFrom(earlier, live[j]) then
            local index = newestRowFor(store, live[j], out, live[j].version)
            if index ~= nil then out[index] = true end
        end
    end
    return out
end

local function leftLink(key)
    local link = visit.left[key]
    return type(link) == "string" and link or nil
end

-- A sale is bound by the stacks that left, not by every stack of its key: on WoW Forever all
-- versions of an item share one key.
local function boundStackLeft(prev, now)
    local units = 0
    for _, record in ipairs(prev.slots) do
        if record.bound then units = units + record.count end
    end
    for _, record in ipairs(now and now.slots or {}) do
        if record.bound then units = units - record.count end
    end
    return units > 0
end

local function saleBound(key, held)
    local bound = visit.leftBound[key]
    if bound == nil then return held ~= nil and held.bound or false end
    return bound
end

-- By the client's id where the entry gives one, else by name; a key whose stack is known to have
-- left goes first.
local function keyForEntry(entry)
    if visit == nil then return nil end
    if entry.itemId ~= nil then
        local fallback = nil
        for key, held in pairs(visit.seen) do
            if held.id == entry.itemId then
                if (visit.pending[key] or 0) > 0 then return key end
                fallback = fallback or key
            end
        end
        return fallback or ("i:" .. entry.itemId)
    end
    return visit.byName[entry.name]
end

-- Units per key, each by what a vendor pays for one of its own stack: on Retail the stacks of one
-- key need not share a price. `visit.unproved` holds what left less what an entry explained, below
-- zero while an entry is ahead of its stack, and `visit.proved` what the money alone proved.
local byPrice = {}

function byPrice.add(tally, key, price, units)
    local at = tally[key] or {}
    tally[key] = at
    at[price] = (at[price] or 0) + units
    if at[price] == 0 then at[price] = nil end
    if next(at) == nil then tally[key] = nil end
end

-- What left between two readings of a key; under `false` where the client does not say a price.
function byPrice.left(key, prev, now)
    for sign, held in pairs({ prev, [-1] = now }) do
        for _, slot in ipairs(held.slots) do
            byPrice.add(visit.unproved, key, stackSellValue(slot.id, slot.link, slot.noValue) or false,
                sign * slot.count)
        end
    end
end

-- An entry explains units at its own price, else at the next one above it: a vendor pays less for a
-- damaged piece.
function byPrice.explained(key, entry)
    local at, paid = visit.unproved[key] or {}, entry.price / entry.qty
    local price = (at[paid] ~= nil or at[false] == nil) and paid
    if at[paid] == nil then
        local above = math.huge
        for each, units in pairs(at) do
            if each and units > 0 and each > paid and each < above then above, price = each, each end
        end
    end
    byPrice.add(visit.unproved, key, price, -entry.qty)
end

-- Whether `entry` names units the money already proved sold (`reconcile`). The entry came late, so
-- it comes off those units and is no second sale.
local function takeProved(entry)
    local paid = entry.price / entry.qty
    for key, prices in pairs(visit.proved) do
        local held = visit.seen[key]
        local named = held ~= nil and (entry.itemId ~= nil and held.id == entry.itemId
            or entry.itemId == nil and visit.byName[entry.name] == key)
        if named and (prices[paid] or 0) >= entry.qty then
            byPrice.add(visit.proved, key, paid, -entry.qty)
            -- The entry is a stack of the oldest money-proved sale at its price with room for it.
            for _, sale in ipairs(visit.sales) do
                local shown = 0
                for _, units in ipairs(sale.stacks or {}) do shown = shown + units end
                if sale.byItemValue and sale.itemId == held.id
                    and (sale.variant or 0) == (held.variant or 0)
                    and sale.total == paid * sale.qty and shown + entry.qty <= sale.qty then
                    sale.stacks = sale.stacks or {}
                    sale.stacks[#sale.stacks + 1] = entry.qty
                    break
                end
            end
            return true
        end
    end
    return false
end

-- A buyback entry is a sale only once this visit saw its stack leave the bags, because the client
-- can reorder the list. False while the drop is not seen yet; it is no sale if the visit closes
-- first.
local function takeEntry(self, entry)
    local key = keyForEntry(entry)
    local pending = key and visit.pending[key] or 0
    -- A drop of exactly the entry's size is its own. Otherwise it names units the money already
    -- proved before it names a new sale.
    if pending ~= entry.qty and takeProved(entry) then return true end
    if pending <= 0 then return false end
    local take = math.min(pending, entry.qty)
    visit.pending[key] = pending - take
    byPrice.explained(key, entry)
    -- The rest of the stack's drop, still to come in a later reading, belongs to this sale.
    visit.expected[key] = (visit.expected[key] or 0) + (entry.qty - take)
    local held = visit.seen[key]
    local id = held and held.id or tonumber(key:match("^i:(%d+)"))
    if id == nil or entry.price <= 0 then return true end
    local link = entry.link or (not entry.plain and leftLink(key)) or nil
    if self.RetailVariantKey and (entry.retailKey or self.RetailRequiresVariant(id)) then
        entry.retailKey = entry.retailKey or (link and variantRule.quoted(self, id, link))
        entry.receipt = {}
    end
    recordSale(self, {
        key = key, itemId = id, variant = held and held.variant or 0, qty = entry.qty,
        total = entry.price, quality = held and held.quality or nil,
        bound = saleBound(key, held), name = (held and held.name) or entry.name,
        entryName = entry.name,
        link = link, receipt = entry.receipt,
    })
    visit.recorded = visit.recorded + entry.price
    return true
end

-- What the purse gained at this visit that no recorded sale accounts for, what was bought here put
-- back (MerchantBooks.lua); nil where it cannot be read. The second answer is what the purchases
-- still waiting for the purse's word would cost.
local function unexplained(self)
    local now, bought, unpaid = money(), 0, 0
    if callable(self.MerchantBooksSpent) then bought, unpaid = self:MerchantBooksSpent(visit) end
    if now == nil or visit.openMoney == nil then return nil, unpaid end
    return now - visit.openMoney - visit.recorded + visit.buybackCost + bought, unpaid
end

-- The money path: every stack that left and no buyback entry explained is recorded
-- at the stack's own vendor value, if and only if the money gained this visit that no
-- recorded sale accounts for is EXACTLY what the vendor pays for them, as it stands or with
-- what the visit's repairs took (`visit.repairs`, MerchantRepairs.lua) put back, or since he
-- closed (`visit.gap`), or with what still waits for the purse's word, which the same exact sum
-- gives. Anything short of exact is not a sale this file can prove.
local function reconcile(self, final)
    local pendingQty, candidate, priced = 0, 0, true
    for key, qty in pairs(visit.pending) do
        if qty > 0 then
            pendingQty = pendingQty + qty
            for unit, units in pairs(visit.unproved[key] or {}) do
                if not unit or unit <= 0 or units < 0 then
                    priced = false
                else
                    candidate = candidate + unit * units
                end
            end
        end
    end
    if pendingQty == 0 then return end
    local gained, unpaid = unexplained(self)
    local repairs = visit.repairs or 0
    local exact = gained == candidate or (gained ~= nil
        and (gained + repairs == candidate or gained - visit.gap == candidate))
    if gained ~= nil and not exact and unpaid > 0 and priced and candidate > 0
        and (gained + unpaid == candidate or gained + unpaid + repairs == candidate) then
        exact = true
        self:MerchantBooksProve(visit)
    end
    if priced and candidate > 0 and exact then
        -- Before the visit's end the buyback list may still show these stacks, so `takeProved` must
        -- be able to meet their entries.
        local listed = not final and visit.buyback ~= nil
        for key, qty in pairs(visit.pending) do
            if qty > 0 then
                local held = visit.seen[key]
                for unit, units in pairs(visit.unproved[key]) do
                    recordSale(self, { key = key, itemId = held.id, variant = held.variant, qty = units,
                        total = unit * units, quality = held.quality, bound = saleBound(key, held),
                        name = held.name, byItemValue = true, link = leftLink(key) })
                    visit.recorded = visit.recorded + unit * units
                    if listed then byPrice.add(visit.proved, key, unit, units) end
                end
                visit.unproved[key] = nil
            end
        end
        visit.pending = {}
        return
    end
    if final then visit.pending, visit.unproved = {}, {} end
end

-- Every unit that left between two readings waits for the entry or the money that proves it sold.
local function noteDrops(before, after)
    for key, prev in pairs(before) do
        local now = after[key]
        local drop = prev.count - (now and now.count or 0)
        if drop > 0 then
            itemLock.left(key, prev, now)
            byPrice.left(key, prev, now)
            local expected = visit.expected[key] or 0
            local take = math.min(expected, drop)
            visit.expected[key] = expected - take
            if drop - take > 0 then
                -- The version every pending unit of the key left as, or false when they differ or
                -- it is unknown.
                local link, variant = versionLink(prev)
                local was = visit.left[key]
                if (visit.pending[key] or 0) > 0 and (link == nil or type(was) ~= "string"
                    or variantRule.quoted(BBB, prev.id, was) ~= variant) then
                    link = nil
                end
                visit.left[key] = link or false
                visit.leftBound[key] = boundStackLeft(prev, now)
                    or ((visit.pending[key] or 0) > 0 and visit.leftBound[key] == true)
                visit.pending[key] = (visit.pending[key] or 0) + drop - take
            end
        end
    end
end

-- Compares what the client says now with the visit's last reading. The bags are walked again only
-- at the close, on BAG_UPDATE_DELAYED (it follows every bag change), and while `visit.proved` holds
-- units, because a late entry is told from the next sale's by whether a stack has left for it.
-- Money and buyback list can arrive before the bags do.
local function settle(self, final, bagsMoved)
    if visit == nil or not visit.open then return end
    -- Not at the last settle: when another merchant's opening ends this visit, the repair count has
    -- already started again.
    if not final and callable(self.MerchantRepairSpent) then visit.repairs = self:MerchantRepairSpent() end
    local bags = (final or bagsMoved or visit.bags == nil or next(visit.proved) ~= nil)
        and snapshotBags() or visit.bags
    for key, held in pairs(bags.byKey) do
        local seen = visit.seen[key]
        if seen == nil then
            visit.seen[key] = held
        elseif held.name and not seen.name then
            seen.name = held.name
        end
    end
    for name, key in pairs(bags.byName) do
        if visit.byName[name] == nil then visit.byName[name] = key end
    end
    -- Drops first, so a buyback entry arriving in the same settle finds its stack.
    local before = visit.bags
    noteDrops(before.byKey, bags.byKey)
    visit.bags = bags
    visit.locks = itemLock.carried()
    -- Not read at the close: a client may answer an empty list once its merchant is gone, which
    -- would look like every sale bought back at once.
    local listed = visit.buyback ~= nil
    for _, entry in ipairs(visit.buyback or {}) do listed = listed and not entry.unread end
    local buyback = (not final) and readBuyback() or nil
    local added, removed = nil, nil
    if buyback ~= nil then
        if #buyback >= BUYBACK_WINDOW and noneRead(visit.buyback) then visit.buyback = nil end
        local ambiguous
        added, removed, ambiguous = diffBuyback(visit.buyback or {}, buyback)
        -- Which of these he sold on this visit only the stacks that leave can tell.
        for _, entry in ipairs(visit.buyback == nil and added or {}) do entry.unsure = true end
        if added ~= nil then
            if inherited == nil then
                inherited = {}
                for i, entry in ipairs(buyback) do
                    if entry.unsure or i <= #buyback - #added then inherited[#inherited + 1] = entry end
                end
                for _, entry in ipairs(removed) do inherited[#inherited + 1] = entry end
            end
            for _, entry in ipairs(removed) do
                -- An entry that carries only a name is the item it named in the bags.
                if entry.itemId == nil then
                    local key = keyForEntry(entry)
                    local held = key and visit.seen[key] or nil
                    entry.itemId = held and held.id or nil
                end
                -- An entry still waiting on its drop was never recorded, so it just goes and the
                -- purse stands as before it. Anything else is a recorded sale bought back, or one
                -- that nothing had proved yet, whose entry does now.
                local waited = takeFrom(visit.candidates, entry)
                if not waited or waited.unsure then
                    visit.buybackCost = visit.buybackCost + entry.price
                    if not markBoughtBack(self, entry) and takeEntry(self, entry) then
                        markBoughtBack(self, entry)
                    end
                end
            end
        end
        listed = true
        -- Keep both candidates until a later reading can identify the surviving level.
        if not ambiguous then visit.buyback = buyback end
    end
    if listed then
        -- Older waiting entries first, then this reading's.
        local waiting = visit.candidates
        visit.candidates = {}
        for _, entry in ipairs(waiting) do
            if not takeEntry(self, entry) then visit.candidates[#visit.candidates + 1] = entry end
        end
        for _, entry in ipairs(added or {}) do
            if not takeEntry(self, entry) then visit.candidates[#visit.candidates + 1] = entry end
        end
        if final then visit.candidates = {} end
    end
    if callable(self.MerchantBooksSettle) then
        pcall(self.MerchantBooksSettle, self, visit, before, bags, removed)
    end
    -- With the buyback list readable, the money path waits for the visit's end:
    -- a stack whose entry has not arrived yet must not be recorded twice.
    if final or not listed then reconcile(self, final) end
    if not final then sayUnsaid(self) end
    announce()
end

local closeVisit
-- What a sale answered after the close needs; members are attached below.
local late = {}

-- Prices are kept for the visit's close, but goods first seen in counted stock leave this side's
-- shared list at once: until the close this character would be answered from it.
local function readOffers(self)
    local ok, offers, rows, isWhole = pcall(recordMerchantPrices, self)
    local few = {}
    for id, unit in pairs(ok and offers or {}) do
        if not unit and visit.offers[id] ~= false then few[id] = false end
        visit.offers[id] = unit
    end
    if callable(self.MerchantGoodsSeen) then pcall(self.MerchantGoodsSeen, self, few) end
    if ok and callable(self.SellerMet) then pcall(self.SellerMet, self, rows, isWhole) end
    if callable(self.MerchantBooksOpen) then visit.rows = select(2, guarded(self.MerchantRows, self)) or {} end
end

local function openVisit(self)
    -- A merchant opened without the last one's close event ends that visit, which books it.
    if visit ~= nil and visit.open then closeVisit(self) end
    -- From here on the new visit reads the bags and the tab.
    if visit ~= nil and visit.owed ~= nil then late.settle(self, true, true) end
    -- Only a closed visit has booked its sales, and only a booked sale may be credited later.
    if visit ~= nil and not visit.open and #visit.sales > 0 then
        pastVisits[#pastVisits + 1] = visit
        while #pastVisits > BUYBACK_WINDOW do table.remove(pastVisits, 1) end
    end
    if BBB.VENDOR_HISTORY_ENABLED == false then
        visit = nil
        return
    end
    local unsaid = visit ~= nil and visit.unsaid or {}
    local bags = snapshotBags()
    local seen = {}
    for key, held in pairs(bags.byKey) do seen[key] = held end
    local byName = {}
    for name, key in pairs(bags.byName) do byName[name] = key end
    visitsOpened = visitsOpened + 1
    visit = {
        open = true, serial = visitsOpened, merchant = merchantText(), openMoney = money(),
        bags = bags, seen = seen, byName = byName,
        buyback = readBuyback(true), pending = {}, expected = {}, unproved = {}, proved = {}, candidates = {},
        left = {}, leftBound = {},
        sales = {}, booked = 0, warnings = {}, unsaid = unsaid, recorded = 0,
        buybackCost = 0, gap = 0, unrecorded = 0, backKeys = {},
        locks = itemLock.carried(), heldLeft = {}, offers = {},
    }
    if noneRead(visit.buyback) and #visit.buyback >= BUYBACK_WINDOW then visit.buyback = nil end
    itemLock.listen()
    -- Whatever this session's first reading holds was sold before a /reload.
    if inherited == nil then
        local list = readBuyback()
        if list ~= nil then
            inherited = {}
            for i, entry in ipairs(list) do inherited[i] = entry end
        end
    end
    readOffers(self)
    if callable(self.MerchantBooksOpen) then
        self:MerchantBooksOpen(visit)
        self:VendorHearPurchases()
    end
    announce()
end

-- What the visit sold since the last booking, net of its own buybacks, as one money-ledger row per
-- item, and per version of it, which its name tells: a merchant pays one price per unit, so nothing
-- is lost by the sum, and a vendor run of many stacks costs the ledger no row per stack.
local function bookSales(self)
    local totals, order = {}, {}
    for i = visit.booked + 1, #visit.sales do
        local sale = visit.sales[i]
        if not sale.boughtBack then
            local key = sale.itemId .. ":" .. tostring(sale.name)
            local held = totals[key]
            if held == nil then
                held = { itemId = sale.itemId, name = sale.name, qty = 0, total = 0 }
                totals[key] = held
                order[#order + 1] = key
            end
            held.qty = held.qty + sale.qty
            held.total = held.total + sale.total
        end
    end
    for _, key in ipairs(order) do
        local held = totals[key]
        bookLedger(self, "vendor_sale_observed", held.itemId, held.name, held.qty, held.total)
    end
    visit.booked = #visit.sales
end

-- The server answers a sale made just before the merchant closed a moment after, when his Buyback
-- list can no longer be read. `visit.owed` holds the stacks the game had locked as he closed, until
-- `visit.owedUntil`: one that leaves was sold once the purse has gained exactly its price.
function late.await(self)
    local owed, now = {}, serverNow(self)
    for _, held in pairs(visit.bags.byKey) do
        for _, slot in ipairs(held.slots) do
            if slot.locked then owed[#owed + 1] = slot end
        end
    end
    if #owed == 0 or now == nil then return end
    visit.owed, visit.gap = owed, unexplained(self) or 0
    visit.owedUntil = now + math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_SETTLE_SECONDS, 10)))
end

-- Once the bags moved, a stack that stands there unlocked was not taken.
function late.leave()
    local waiting, left = {}, {}
    for _, record in ipairs(visit.owed) do
        local held, here = visit.bags.byKey[record.key], nil
        for _, slot in ipairs(held and held.slots or {}) do
            if slot.bag == record.bag and slot.slot == record.slot then here = slot end
        end
        if here == nil then
            local gone = left[record.key] or { id = record.id, count = 0, slots = {} }
            left[record.key] = gone
            gone.count, gone.slots[#gone.slots + 1] = gone.count + record.count, record
        elseif here.locked then
            waiting[#waiting + 1] = record
        end
    end
    visit.owed = waiting
    noteDrops(left, {})
end

-- Goods our own press ordered may land after the close too, and others that say how far the game is. `last`: the
-- wait ends here.
function late.settle(self, bagsMoved, last)
    local ordered = bagsMoved and callable(self.MerchantAnswersDue) and self:MerchantAnswersDue()
    if visit.owed == nil and not ordered then return end
    local was, now = visit.bags, serverNow(self)
    if bagsMoved then visit.bags = snapshotBags() end
    if ordered then self:MerchantBooksLate(visit, was, visit.bags) end
    if visit.owed == nil then return end
    local over = now == nil or now > visit.owedUntil
    if not over then
        if bagsMoved then late.leave() end
        reconcile(self, false)
    end
    if last or over or (#visit.owed == 0 and next(visit.unproved) == nil) then
        visit.owed = nil
        bookSales(self)
    end
    announce()
end

function closeVisit(self)
    if visit == nil or not visit.open then return end
    settle(self, true)
    visit.open = false
    bookSales(self)
    if callable(self.MerchantBooksClose) then pcall(self.MerchantBooksClose, self, visit, bookLedger) end
    late.await(self)
    -- What was bought of him is one to sell again, and no bag event says so (BagHighlight.lua).
    if callable(self.RequestBagMarks) then pcall(self.RequestBagMarks, self) end
    -- What he asked, for this side's other characters (Retail and WoW Forever).
    if callable(self.MerchantGoodsSeen) then pcall(self.MerchantGoodsSeen, self, visit.offers) end
    -- Once closed, a line reads the visit's last buyback reading, not the empty list a client
    -- answers without a merchant. Further lines follow one a turn.
    pcall(sayUnsaid, self)
    announce()
end

-- ── The warning before a sale ───────────────────────────────────────────────
--
-- In chat only while the merchant dock, which counts the same stacks, is not on screen: one line at
-- the opening and one for items that arrive later. Each item, or WoW Forever version of it, is
-- valued once per visit, on Retail at each price he pays for it. The history's switch does not silence
-- it; the player's chat switch does.
local looked = nil      -- the weighedKeys valued at the merchant open now, or nil
local toldInChat = {}   -- the stackKeys this session's chat has already warned about
local worthMore         -- assigned with the reads below
local function chatKey(warning)
    return stackKey(warning.itemId, warning.variant)
end

-- `list` is ordered largest gain first, so the line names the stack most worth keeping.
local function tellInChat(self, list)
    if vendorChatSwitchedOff(self) then return end
    local fresh = {}
    for _, warning in ipairs(list) do
        if not toldInChat[chatKey(warning)] then fresh[#fresh + 1] = warning end
    end
    if #fresh == 0 then return end
    for _, warning in ipairs(fresh) do toldInChat[chatKey(warning)] = true end
    local more = #fresh - 1
    pcall(self.Print, self, namedLine(function(name)
        if more == 0 then
            return BBB.FormatLabel("VENDOR_WARN_CHAT_ONE", "%s is worth more at auction.", name)
        end
        return BBB.FormatLabel("VENDOR_WARN_CHAT_MANY", "%s and %d more are worth more at auction.",
            name, more)
    end, warningName(fresh[1])))
end

-- For a dock that never mounted or was taken down mid-visit, by the player or by an addon that
-- replaces the merchant window. It waits a frame because MERCHANT_CLOSED can follow the window's
-- hide, and a plain close should say nothing.
local function warnUnlessDocked(self)
    -- Compared with the visit's own `looked`, which exists even while the history is switched off.
    local at = looked
    if at == nil or not callable(BBB.ClientAfter) then return end
    BBB.ClientAfter(0, function()
        if looked ~= at or worthMore == nil or not callable(self.Print)
            or dockOnScreen(false) then
            return
        end
        pcall(function() tellInChat(self, worthMore(self)) end)
    end)
end

local function warnBefore(self, opening)
    if looked == nil or not callable(self.Print) or worthMore == nil then return end
    local list = worthMore(self, looked)
    if #list == 0 then return end
    if dockOnScreen(opening) then
        -- At the opening `dockOnScreen` only predicts: the dock mounts after this file hears the
        -- event.
        if opening then warnUnlessDocked(self) end
        return
    end
    tellInChat(self, list)
end

-- Created at load, so capture needs no Init. Each registration has its own pcall, because
-- RegisterEvent raises on an event the client does not know. PLAYER_LOGOUT also fires at a /reload
-- and books a visit still open before the saved data is written.
local CAPTURE_EVENTS = { "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE",
    "BAG_UPDATE_DELAYED", "PLAYER_MONEY", "PLAYER_LOGOUT" }

local function onCaptureEvent(event)
    if event == "MERCHANT_SHOW" then
        -- A refusal of the dock's Sell by the game lasts one visit; the next offers the press
        -- again.
        if BBB.FIRST_OPEN == true and callable(UI.ForgetMechanismRefusal) then
            pcall(UI.ForgetMechanismRefusal, "vendor_sell")
        end
        openVisit(BBB)
        looked = {}
        pcall(warnBefore, BBB, true)
    elseif event == "MERCHANT_CLOSED" or event == "PLAYER_LOGOUT" then
        looked = nil
        closeVisit(BBB)
        if event == "PLAYER_LOGOUT" then
            if visit ~= nil and visit.owed ~= nil then late.settle(BBB, true, true) end
            if callable(BBB.MerchantBooksLogout) then BBB:MerchantBooksLogout() end
        end
    else
        local saidSale = false
        if visit ~= nil and visit.open then
            if event == "MERCHANT_UPDATE" then readOffers(BBB) end
            visit.saidSale = nil
            settle(BBB, false, event == "BAG_UPDATE_DELAYED")
            saidSale = visit ~= nil and visit.saidSale == true
        elseif visit ~= nil and event ~= "MERCHANT_UPDATE" then
            late.settle(BBB, event == "BAG_UPDATE_DELAYED")
            -- The gold for what our own press ordered may leave the purse after he has closed too.
            if event == "PLAYER_MONEY" and callable(BBB.MerchantBuySettled) then BBB:MerchantBuySettled() end
            -- Lines the visit could not fit before its close, one a turn.
            pcall(sayUnsaid, BBB)
        end
        -- One line a turn: a stack that arrived with a sale just said waits for the next bag update
        -- or the next merchant.
        if event == "BAG_UPDATE_DELAYED" and looked ~= nil and not saidSale then
            pcall(warnBefore, BBB)
        end
    end
end

do
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript)
            and callable(frame.RegisterEvent) then
            frame:SetScript("OnEvent", function(_, event)
                local fine = pcall(onCaptureEvent, event)
                if not fine and visit ~= nil then
                    visit.open = false
                    visit = nil
                end
            end)
            for _, event in ipairs(CAPTURE_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
        end
    end
end

-- ── The reads ───────────────────────────────────────────────────────────────

local function itemNameFor(store, row)
    local name = store and store.names and row.name > 0 and store.names[row.name] or nil
    if type(name) ~= "string" then name = itemFacts(row.itemId) end
    return name
end

--- The recorded sales, newest first, as fresh tables. `filter` takes `since`, and `names = false` to
--- leave `name` out, which asks the client for no item data.
function BBB:VendorHistoryRows(filter)
    local out = {}
    local store = historyStore(false)
    if store == nil then return out end
    local since = type(filter) == "table" and tonumber(filter.since) or nil
    local named = not (type(filter) == "table" and filter.names == false)
    for index = #store.rows, 1, -1 do
        local row = unpackRow(store.rows[index])
        if row ~= nil and (since == nil or row.at >= since) then
            local merchant = row.merchant > 0 and store.merchants and store.merchants[row.merchant]
                or nil
            out[#out + 1] = {
                index = index, at = row.at, itemId = row.itemId,
                variant = row.variant, qty = row.qty, unitCopper = row.unit,
                totalCopper = row.total, quality = row.quality,
                bound = hasFlag(row.flags, FLAG_BOUND),
                boughtBack = hasFlag(row.flags, FLAG_BOUGHT_BACK),
                byItemValue = hasFlag(row.flags, FLAG_ITEM_VALUE),
                merchant = type(merchant) == "string" and merchant or nil,
                name = named and itemNameFor(store, row) or nil,
            }
        end
    end
    return out
end

--- `unitCopper, at` of the newest sale the buyback list priced and nobody bought back. A sale
--- proved by the money alone proves a sum, not this item's own price. `variant` is 0 or nil for
--- none.
function BBB:VendorLastPaid(itemId, variant)
    if BBB.VENDOR_HISTORY_ENABLED == false then return nil end
    local id = whole(itemId, 1, 9999999)
    local version = variant == nil and 0 or whole(variant, 0, 2 ^ 31)
    local store = historyStore(false)
    if id == nil or version == nil or store == nil then return nil end
    for index = #store.rows, 1, -1 do
        local row = unpackRow(store.rows[index])
        if row ~= nil and row.itemId == id and row.variant == version
            and not hasFlag(row.flags, FLAG_ITEM_VALUE)
            and not hasFlag(row.flags, FLAG_BOUGHT_BACK) then
            return row.unit, row.at
        end
    end
    return nil
end

function BBB:VendorHistoryGeneration()
    return listeners.generation
end

--- How many sales the store holds (`held`), and how many it refused since it was full (`refused`).
function BBB:VendorHistorySummary()
    local store = historyStore(false)
    if store == nil then return { held = 0, refused = 0 } end
    return { held = #store.rows, refused = whole(store.refused, 0, 2 ^ 31) or 0 }
end

--- How many rows `VendorHistoryClear(before)` would forget. A row this build cannot read has no
--- age, so only the full clear takes it.
function BBB:VendorHistoryClearCount(before)
    local store = historyStore(false)
    if store == nil then return 0 end
    local cutoff = tonumber(before)
    if cutoff == nil then return #store.rows end
    local count = 0
    for index = 1, #store.rows do
        local row = unpackRow(store.rows[index])
        if row ~= nil and row.at < cutoff then count = count + 1 end
    end
    return count
end

-- Points this session's records at the rows' new places: `moved[old]` is a kept row's new index. A
-- sale whose row went leaves `session`; its visit keeps it without an index.
local function afterClear(store, moved)
    listeners.generation = listeners.generation + 1
    local kept = {}
    for _, sale in ipairs(session) do
        local index = sale.index and moved[sale.index] or nil
        if index ~= nil then
            sale.index = index
            kept[#kept + 1] = sale
        end
    end
    session = kept
    for _, held in ipairs(pastVisits) do
        for _, sale in ipairs(held.sales) do
            if sale.index ~= nil then sale.index = moved[sale.index] end
        end
    end
    if visit == nil then return end
    for _, sale in ipairs(visit.sales) do
        if sale.index ~= nil then sale.index = moved[sale.index] end
    end
    if visit.open and visit.ordinal ~= nil then
        visit.merchantIndex = intern(store.merchants, math.min(MERCHANT_INDEX_MAX,
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 400))),
            visit.merchant, MERCHANT_BYTES)
    end
end

--- Forgets the sales made before `before` (epoch seconds), or all for nil. Merchant prices and the
--- ledger stay; the refused count starts again. Returns true and the count, or false.
function BBB:VendorHistoryClear(before)
    local db = charDb(false)
    if db == nil or type(db.vendorHistory) ~= "table" then return false end
    if before == nil then
        local old = db.vendorHistory
        local removed = type(old.rows) == "table" and #old.rows or 0
        local nextVisit = whole(old.nextVisit, 1, 2 ^ 31) or 1
        local store = { v = 1, nextVisit = nextVisit, refused = 0, names = {},
            merchants = {}, rows = {} }
        db.vendorHistory = store
        afterClear(store, {})
        announce()
        return true, removed
    end
    local cutoff = tonumber(before)
    local store = historyStore(false)
    if cutoff == nil or cutoff ~= cutoff or store == nil then return false end
    -- Names and merchants are interned afresh, which frees the slots only the forgotten sales used.
    -- A row this build cannot read is kept as it was.
    local nameCap = math.min(NAME_INDEX_MAX,
        math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_NAMES, 400)))
    local merchantCap = math.min(MERCHANT_INDEX_MAX,
        math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 400)))
    local names, merchants = type(store.names) == "table" and store.names or {},
        type(store.merchants) == "table" and store.merchants or {}
    local rows, keptNames, keptMerchants, moved, removed = {}, {}, {}, {}, 0
    for index = 1, #store.rows do
        local text = store.rows[index]
        local row = unpackRow(text)
        if row ~= nil and row.at < cutoff then
            removed = removed + 1
        else
            if row ~= nil then
                local name, merchant = names[row.name], merchants[row.merchant]
                row.name = type(name) == "string"
                    and intern(keptNames, nameCap, name, SAVED_NAME_BYTES) or 0
                row.merchant = type(merchant) == "string"
                    and intern(keptMerchants, merchantCap, merchant, MERCHANT_BYTES) or 0
                text = packRow(row)
            end
            rows[#rows + 1] = text
            moved[index] = #rows
        end
    end
    if removed == 0 then return true, 0 end
    store.rows, store.names, store.merchants, store.refused = rows, keptNames, keptMerchants, 0
    afterClear(store, moved)
    announce()
    return true, removed
end

--- The visit in progress or this session's last, or with `serial` that visit while it is still
--- held; nil for none.
--- - `sales`: oldest first; `index` is nil where the history could not keep the sale.
--- - `unrecorded`: proved sales a full history refused.
--- - `warnings`: as at each sale, so value them again before showing them.
--- - `before`: the serial of the next older held visit.
function BBB:VendorVisit(serial)
    local of, before = visit, pastVisits[#pastVisits]
    if serial ~= nil and (of == nil or of.serial ~= serial) then
        of, before = nil, nil
        for i, held in ipairs(pastVisits) do
            if held.serial == serial then of, before = held, pastVisits[i - 1] end
        end
    end
    if of == nil then return nil end
    local sales = {}
    for i, sale in ipairs(of.sales) do
        sales[i] = { index = sale.index, itemId = sale.itemId, variant = sale.variant or 0,
            qty = sale.qty, total = sale.total, bound = sale.bound, name = sale.name,
            boughtBack = sale.boughtBack == true }
    end
    -- A bought-back sale takes its warning with it.
    local warnings = {}
    for _, warning in ipairs(of.warnings) do
        if not (type(warning.sale) == "table" and warning.sale.boughtBack) then
            warnings[#warnings + 1] = warning
        end
    end
    return {
        open = of.open, serial = of.serial, sales = sales, unrecorded = of.unrecorded or 0,
        warnings = warnings, before = before and before.serial or nil,
    }
end

--- Settles the open visit now, so the sell press counts a sale whose events have not arrived. A
--- buyback list with room will still show the entry, so an unexplained stack waits for it. A full
--- list can hide one, so there the money proves the stack, and a late entry is matched by
--- `takeProved`. Returns whether a visit is open.
function BBB:VendorVisitSettle()
    if visit == nil or not visit.open then return false end
    local fine = pcall(function()
        settle(self, false, true)
        if visit.buyback ~= nil and #visit.buyback >= BUYBACK_WINDOW then
            reconcile(self, false)
            sayUnsaid(self)
        end
    end)
    if not fine then
        visit.open = false
        visit = nil
    end
    announce()
    return visit ~= nil
end

-- ── Prices, for the player's own items ──────────────────────────────────────

-- The source and age of one figure. Nil means there is nothing to state, and then the figure is not
-- shown at all.
local function figureAge(self, quote, basis)
    if not callable(self.PriceAgeText) or type(quote) ~= "table" then return nil end
    local ok, text = pcall(self.PriceAgeText, self, quote, basis == "market" and "market" or nil)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- `ItemUnitValue` with other players' figures left out. A verdict that tells the player what to do
-- with their goods must not rest on a guildmate's or groupmate's figure, which is only shown and
-- named.
local function ownUnitValue(self, itemId, variant)
    local unit, basis, quote = self:ItemUnitValue(itemId, nil, variant)
    if type(quote) ~= "table" or quote.fromPeer ~= true then return unit, basis, quote end
    local own = self:OwnItemPriceQuote(itemId, variant, quote)
    if own.buyout and not own.buyoutUnsupported then
        if not own.buyoutFarUnder then return own.buyout, "buyout", own end
        if own.buyoutLevel then return own.buyoutLevel, "buyout", own end
    end
    if own.market and not own.marketUnsupported then return own.market, "market", own end
    return nil, nil, own
end

-- `total, unit, basis, quote` for `qty`, or nil where nothing prices it or its source and age
-- cannot be stated. `own` leaves other players' figures out.
local function auctionValue(self, itemId, qty, own, variant)
    if not callable(self.ItemUnitValue) then return nil end
    local unit, basis, quote
    if own then
        unit, basis, quote = ownUnitValue(self, itemId, variant)
    else
        unit, basis, quote = self:ItemUnitValue(itemId, nil, variant)
    end
    if unit == nil or figureAge(self, quote, basis) == nil then return nil, nil, nil, quote end
    return unit * math.max(1, math.floor(tonumber(qty) or 1)), unit, basis, quote
end

--- `unit, basis, quote` for one, from the player's own sources, as the warning measures a sale.
function BBB:OwnUnitValue(itemId)
    local _, unit, basis, quote = auctionValue(self, itemId, 1, true)
    return unit, basis, quote
end

-- ── The player's minimum profit (Settings) ──────────────────────────────────

local function minGainValid(value)
    return type(value) == "number" and whole(value, 0, BBB.VENDOR_WARN_MIN_GAIN_MAX) ~= nil
end

-- Shared rather than a closure per read, because every carried item's warning asks.
local function readMinGain(section) return section.warnMinGain end

--- In copper for the whole stack, net of the auction house's cut. Returns `copper, isDefault`.
function BBB:VendorWarnMinGain()
    local stored = callable(self.ProfileTable) and self:ProfileTable("vendor") or nil
    if stored ~= nil then
        local ok, value = pcall(readMinGain, stored)
        if ok and value ~= nil and minGainValid(value) then return value, false end
    end
    return BBB.VENDOR_WARN_MIN_GAIN_DEFAULT, true
end

function BBB:VendorWarnMinGainDefault()
    return BBB.VENDOR_WARN_MIN_GAIN_DEFAULT
end

local MIN_GAIN_REFUSAL = {
    invalid = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end,
    unreadable = function()
        return label("VENDOR_SETTINGS_UNREADABLE",
            "Your vendor settings could not be read. Nothing was changed. Type /reload, then try again.")
    end,
}

--- `copper` is a whole number from 0 to `VENDOR_WARN_MIN_GAIN_MAX`; anything else is refused, not
--- clamped. Returns true, or nil, a refusal word and the sentence the Settings row shows.
function BBB:SetVendorWarnMinGain(copper)
    if not minGainValid(copper) then
        return nil, "invalid", MIN_GAIN_REFUSAL.invalid()
    end
    local db = self.db
    local profileOk, profile = pcall(function() return db and db.profile end)
    if not profileOk or type(profile) ~= "table" then
        return nil, "unreadable", MIN_GAIN_REFUSAL.unreadable()
    end
    local section = callable(self.ProfileTable) and self:ProfileTable("vendor") or nil
    if section == nil then
        -- Created only where nothing is stored: any other value is a choice this build cannot read,
        -- and overwriting it would decide for the player.
        local rawOk, raw = pcall(function() return profile.vendor end)
        if not rawOk or raw ~= nil then
            return nil, "unreadable", MIN_GAIN_REFUSAL.unreadable()
        end
        section = {}
        if not pcall(function() profile.vendor = section end) then
            return nil, "unreadable", MIN_GAIN_REFUSAL.unreadable()
        end
    end
    if not pcall(function() section.warnMinGain = copper end) then
        return nil, "unreadable", MIN_GAIN_REFUSAL.unreadable()
    end
    announce()
    return true
end

--- Clears the stored choice, so the setting follows the shipped default if that changes. False
--- where the vendor settings cannot be read.
function BBB:ResetVendorWarnMinGain()
    local db = self.db
    local profileOk, profile = pcall(function() return db and db.profile end)
    if not profileOk or type(profile) ~= "table" then return false end
    local rawOk, raw = pcall(function() return profile.vendor end)
    if not rawOk then return false end
    if raw ~= nil then
        local section = callable(self.ProfileTable) and self:ProfileTable("vendor") or nil
        if section == nil or not pcall(function() section.warnMinGain = nil end) then
            return false
        end
    end
    announce()
    return true
end

-- In basis points: `AHPostVendorCutBps` (which takes a WoW Forever goblin house's unread cut at the
-- goblin rate), else CraftQueue.lua's reading of this house, else the common cut.
local function cutBps(self)
    for _, method in ipairs({ "AHPostVendorCutBps", "CraftCutBps" }) do
        if callable(self[method]) then
            local ok, bps = pcall(self[method], self)
            bps = ok and tonumber(bps) or nil
            if bps ~= nil and bps == bps and bps >= 0 and bps < 10000 then return bps end
        end
    end
    return WARN_CUT_BPS
end

-- The version's last seen min buyout and when, while recent enough. It may raise a warning and
-- never clears one. Only the desktop app's sightings count; an earlier scan of the player's own
-- judges no sale.
function variantRule.seen(self, itemId, variant)
    local read = self.PriceVariantLastSeen
    local bound = BBB.StoredBound(BBB.VENDOR_SEEN_WARN_MAX_AGE_SECONDS, 14 * 86400)
    local now = serverNow(self)
    if variant == nil or not callable(read) or bound <= 0 or now == nil then return nil end
    local ok, copper, at, own = pcall(read, self, itemId, variant)
    copper, at = ok and not own and positive(copper) or nil, ok and tonumber(at) or nil
    if copper == nil or at == nil or at > now or now - at > bound then return nil end
    return copper, at
end

-- In the tooltip's words ("3 d ago"), or nil.
function variantRule.ago(self, at)
    local now = serverNow(self)
    if now == nil or type(at) ~= "number" or at > now then return nil end
    local text = BBB.AgeAgoText(now - at)
    return type(text) == "string" and text or nil
end

-- The warning's test, with the cut and the minimum already read so a pass over the bags reads them
-- once. A `link` naming a WoW Forever version is judged on that version. A figure that is not the
-- version's own (the item's, or a last sighting, which a `poor` stack skips) may raise the warning
-- and never clears it; where neither does, the second answer is true. Without `vendorTotal` the
-- caller vouches that a merchant buys the stack.
local function judgeSale(self, itemId, qty, vendorTotal, bps, minGain, link, variant, poor)
    local id = tonumber(itemId)
    qty = math.max(1, math.floor(tonumber(qty) or 1))
    if id == nil then return nil end
    if variant == nil then
        local unresolved
        variant, unresolved = variantRule.quoted(self, id, link)
        if unresolved then return nil, true end
    end
    if vendorTotal == nil then
        local unit = stackSellValue(id, link, false)
        vendorTotal = unit and unit * qty or nil
    end
    vendorTotal = tonumber(vendorTotal)
    if vendorTotal == nil or vendorTotal <= 0 then return nil end
    local total, _, basis, quote = auctionValue(self, id, qty, true, variant)
    if total ~= nil then
        local net = total - math.floor(total * bps / 10000)
        local profit = net - vendorTotal
        if net >= WARN_RATIO * vendorTotal and profit >= minGain then
            -- Eight fields with the name a caller adds; a ninth doubles the table's hash, so link
            -- and variant are set only where the link names a version.
            local warning = { itemId = id, qty = qty, auctionTotal = total,
                vendorTotal = vendorTotal, profit = profit, basis = basis, quote = quote }
            if variant ~= nil then warning.link, warning.variant = link, variant end
            return warning
        end
    end
    if type(variant) == "string" then
        if not quote or not quote.variantExact or self:QuoteOfOneSeller(quote) then return nil, true end
        return nil
    end
    -- What one seller asks for a version may raise a warning, and clears none.
    if variant == nil or poor or type(quote) ~= "table"
        or (quote.variantExact == true and not self:QuoteOfOneSeller(quote)) then
        return nil
    end
    local copper, at = variantRule.seen(self, id, variant)
    if copper ~= nil then
        local seenTotal = copper * qty
        local net = seenTotal - math.floor(seenTotal * bps / 10000)
        local profit = net - vendorTotal
        if net >= WARN_RATIO * vendorTotal and profit >= minGain then
            -- No auction figure, basis or quote, so nothing can draw a sighting as a current price.
            return { itemId = id, qty = qty, vendorTotal = vendorTotal, profit = profit,
                seenUnit = copper, seenAt = at, link = link, variant = variant }
        end
    end
    return nil, true
end

--- Returns a warning when the auction house, after its cut, pays at least twice `vendorTotal` and
--- the player's minimum profit more; else nil. `vendorTotal` defaults to the item's vendor value.
--- `auctionTotal` is the figure before the cut; `profit` is the gain after it. A WoW Forever
--- version judged on its last sighting has `seenUnit` and `seenAt` instead of an auction figure. A
--- second answer of true says that a version without a figure of its own went unjudged.
function BBB:VendorSaleWarning(itemId, qty, vendorTotal, link, quality)
    if vendorTotal == nil and self:MerchantRefuses(itemId) then return nil end
    return judgeSale(self, itemId, qty, vendorTotal, cutBps(self), (self:VendorWarnMinGain()),
        link, nil, tonumber(quality) == 0)
end

--- For one: 0 where no merchant buys it, nil until the client has cached the item. `link` prices
--- that very stack, since an item's level changes its value. `noValue` is the carried stack's own
--- flag and goes before what is kept of its item.
function BBB:VendorSellValue(itemId, link, noValue)
    return stackSellValue(tonumber((BBB.PlainValue(itemId))), link, noValue)
end

--- `total, net, vendor` for `count`, from the player's own sources: the auction figure, the same
--- after the cut, and what a vendor pays. Nil where any of them is unknown. `link` picks the
--- stack's own vendor price and auction version.
function BBB:AuctionOverVendor(itemId, link, count, noValue)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local qty = tonumber(count) or 1
    if qty ~= qty or qty < 1 then qty = 1 end
    qty = math.floor(qty)
    local vendor = stackSellValue(id, link, noValue)
    if vendor == nil then return nil end
    local variant, unresolved = variantRule.quoted(self, id, link)
    if unresolved then return nil end
    local total = auctionValue(self, id, qty, true, variant)
    if total == nil then return nil end
    return total, total - math.floor(total * cutBps(self) / 10000), vendor * qty
end

-- One table, because this file is near Lua's limit of 200 locals.
local sell = {}

-- On the exact share, without rounding the cut, as AHPost.lua's vendor floor measures a post. Every
-- "a vendor pays more" is decided here.
function sell.netsUnder(figure, limit, bps)
    return figure == nil or figure * (10000 - bps) < limit * 10000
end

-- The cut is taken once, on the whole stack.
function sell.afterCut(self, total)
    total = tonumber(total)
    if total == nil then return nil end
    return total - math.floor(total * cutBps(self) / 10000)
end

--- Returns `vendor, figures, vendorPaysMore` for `count`, from the player's own sources. `vendor`
--- is 0 where nobody buys it and nil while unread. `figures` is nil where no figure can be stated,
--- else `{ buyoutNet, marketNet, quote, exact }`. Each net is after the cut on the whole count;
--- `exact` says the figures are the link's own version's. A min buyout far under its own reading's
--- level is replaced by that level. `vendorPaysMore` compares exact shares, so a rounded net can
--- equal the vendor's price and still lose to it.
function BBB:StackSaleFigures(itemId, link, count, noValue)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local qty = tonumber(count) or 1
    if qty ~= qty or qty < 1 or qty == math.huge then qty = 1 end
    qty = math.floor(qty)
    local unit = stackSellValue(id, link, noValue)
    local vendor = unit and unit * qty or nil
    if not callable(self.ItemUnitValue) then return vendor, nil end
    local variant, unresolved = variantRule.quoted(self, id, link)
    if unresolved then return vendor, nil end
    local _, _, quote = ownUnitValue(self, id, variant)
    if type(quote) ~= "table" then return vendor, nil end
    local bps = cutBps(self)
    local buyout, market = tonumber(quote.buyout), tonumber(quote.market)
    if quote.buyoutFarUnder == true then buyout = tonumber(quote.buyoutLevel) end
    local buyoutNet, marketNet
    if buyout and buyout > 0 and quote.buyoutUnsupported ~= true
        and figureAge(self, quote, nil) ~= nil then
        buyoutNet = buyout * qty - math.floor(buyout * qty * bps / 10000)
    end
    if market and market > 0 and quote.marketUnsupported ~= true
        and figureAge(self, quote, "market") ~= nil then
        marketNet = market * qty - math.floor(market * qty * bps / 10000)
    end
    if buyoutNet == nil and marketNet == nil then return vendor, nil end
    local paysMore = unit ~= nil and unit > 0
        and sell.netsUnder(buyoutNet ~= nil and buyout or nil, unit, bps)
        and sell.netsUnder(marketNet ~= nil and market or nil, unit, bps)
    return vendor, { buyoutNet = buyoutNet, marketNet = marketNet, quote = quote,
        exact = quote.variantExact == true }, paysMore == true
end

-- The open visit's reading is current: every bag change at a merchant settles the visit before
-- anything else reads it.
local function currentBags()
    if visit ~= nil and visit.open and visit.bags ~= nil then return visit.bags end
    return snapshotBags()
end

-- A paint passes its own reading, so the whole paint uses one.
local function readingOr(bags)
    if type(bags) == "table" and type(bags.byKey) == "table" then return bags end
    return currentBags()
end

-- The unbound items a vendor buys, by weighedKey, skipping the keys in `seen`. Locked stacks are left
-- out, or with `lockedOnly` are the only ones taken. Kept items are left out, or with `withKept`
-- are taken and marked; the lock is asked first. Stacks the character still needs are left out even
-- with `withKept`, and so is an item bought at this merchant. `pays` is what a vendor pays for all
-- of an entry's stacks, or nil where one is unread. `poor` is true where any stack of the item or
-- version, bound or not, is poor quality: a last sighting never judges those.
-- `memo` is the list to sell's, where it asks.
local function carriedSellable(seen, bags, lockedOnly, withKept, memo)
    local byKey, poor = {}, {}
    memo = memo or {}
    for _, held in pairs(readingOr(bags).byKey) do
        local kept = not lockedOnly and sell.keptKnown(BBB, held.id, memo)
        -- Stack by stack: one bound stack says nothing about the others.
        for _, slot in ipairs(sell.boughtHere(held.id) and {} or held.slots) do
            local variant = variantRule.stack(slot, held.id)
            local key = stackKey(held.id, variant)
            if slot.quality == 0 then poor[key] = true end
            local unit = not slot.bound and stackSellValue(held.id, slot.link, slot.noValue) or nil
            local weighed = weighedKey(held.id, variant, unit)
            if not slot.bound and not refusals.of(held.id, slot.noValue) and not (seen and seen[weighed])
                and (withKept or not kept)
                and BBB.Containers.playerHeld(slot.bag, slot.slot) == (lockedOnly == true)
                and (lockedOnly or not sell.kept(BBB, slot, memo)) then
                local entry = byKey[weighed]
                if entry == nil then
                    entry = { itemId = held.id, qty = 0, stacks = 0, pays = 0, name = held.name,
                        quality = slot.quality, kept = kept or nil, of = key }
                    if variant ~= nil then
                        entry.link, entry.variant = slot.link, variant
                        entry.name = slot.linkName or held.name
                    end
                    byKey[weighed] = entry
                end
                entry.pays = entry.pays and unit and entry.pays + unit * slot.count
                entry.qty = entry.qty + slot.count
                entry.stacks = entry.stacks + 1
            end
        end
    end
    for _, entry in pairs(byKey) do entry.poor = poor[entry.of] == true end
    return byKey
end

-- Warnings on a figure first, largest profit first, then those on a last sighting by item, since a
-- sighting is no measure to rank by.
local function byProfit(a, b)
    local aSeen, bSeen = a.seenUnit ~= nil, b.seenUnit ~= nil
    if aSeen ~= bSeen then return bSeen end
    if not aSeen and a.profit ~= b.profit then return a.profit > b.profit end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.link or "") < (b.link or "")
end

function sell.worthOrder(a, b)
    if (a.kept == true) ~= (b.kept == true) then return b.kept == true end
    return byProfit(a, b)
end

function variantRule.byName(a, b)
    local aName, bName = a.name or "", b.name or ""
    if aName ~= bName then return aName < bName end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.link or "") < (b.link or "")
end

-- The warnings for the carried stacks, then the WoW Forever pieces nothing could judge, by name.
-- `seen` holds the keys already valued this visit; those are skipped, and every key valued here
-- joins it. `withKept` adds kept items as marked rows after the others and gives each row a stable
-- `id`.
worthMore = function(self, seen, bags, withKept)
    local out, unjudged = {}, {}
    local bps, minGain = cutBps(self), (self:VendorWarnMinGain())
    withKept = withKept == true and sell.offered()
    for key, entry in pairs(carriedSellable(seen, bags, nil, withKept)) do
        if seen then seen[key] = true end
        local warning, open = judgeSale(self, entry.itemId, entry.qty, entry.pays, bps, minGain,
            entry.link, entry.variant, entry.poor)
        if warning ~= nil then
            warning.name = entry.name or itemFacts(entry.itemId)
            if withKept then
                warning.id, warning.kept, warning.quality = "w:" .. key, entry.kept, entry.quality
            end
            out[#out + 1] = warning
        elseif open and not entry.kept then
            unjudged[#unjudged + 1] = { itemId = entry.itemId, variant = entry.variant,
                link = entry.link, qty = entry.qty, name = entry.name or itemFacts(entry.itemId) }
        end
    end
    table.sort(out, withKept and sell.worthOrder or byProfit)
    table.sort(unjudged, variantRule.byName)
    return out, unjudged
end

--- The carried stacks worth a warning, largest profit first; those named only by a last sighting
--- come after. `bags` is one paint's own reading. The second answer lists WoW Forever pieces above
--- poor quality that no figure judges. Items on Bag space's kept list are left out, or with
--- `withKept` come last, marked `kept`.
function BBB:VendorWorthMoreCarried(bags, withKept)
    return worthMore(self, nil, bags, withKept)
end

--- Items the player keeps are not counted.
function BBB:VendorWorthMoreCount(bags)
    return #worthMore(self, nil, bags)
end

-- ── The list to sell (Retail and WoW Forever) ───────────────────────────────
--
-- It holds each stack a merchant is the better way out for (`BBB:VendorIsBetter`, which
-- `BBB:StackSellAdvice` asks too). No stack can be on this list and the worth-more list at once:
-- both use the same count, figure and vendor price, and the warning's minimum is never below the
-- junk line.

local MODE_PREF = "panel.merchant.worthMore"

-- The one gate: FirstOpen.lua ships only on Retail and WoW Forever. Asked at call time.
function sell.offered() return BBB.FIRST_OPEN == true end

--- Always the worth-more list on the Classic manifests; elsewhere the player's choice, with the
--- list to sell when unset.
function BBB:VendorDockListsWorthMore()
    if not sell.offered() then return true end
    local ok, section = pcall(self.ProfileTable, self, "merchantdock")
    return ok and type(section) == "table" and section.worthMore == true
end

--- Runs once per profile. Panel presses used to write this cell, so a stored true may not have been
--- the player's choice; the marker stops a second reset.
function BBB:SettleVendorDockOpening()
    if not sell.offered() then return end
    local section = self:ProfileTable("merchantdock")
    if section == nil or section.worthMoreReset == true then return end
    section.worthMore = nil
    section.worthMoreReset = true
end

local function containerApi()
    local ns = _G.C_Container
    return type(ns) == "table" and ns or nil
end

-- A merchant takes such a stack back as a refund instead of buying it. An error keeps the stack off
-- the list; a client without the read has nothing refundable.
function sell.refundable(bag, slot)
    if not callable(BBB.VendorStackRefundable) then return false end
    local refundable, why = BBB:VendorStackRefundable(bag, slot)
    if refundable == nil then return why ~= "absent" end
    return refundable
end

-- A vendor pays less for a worn piece than the item data says. An item that never wears has no
-- durability; a durability the client keeps secret counts as worn.
function sell.damaged(bag, slot)
    local ns = containerApi()
    if ns == nil or not callable(ns.GetContainerItemDurability) then return false end
    local ok, rawNow, rawMost = pcall(ns.GetContainerItemDurability, bag, slot)
    if not ok then return true end
    local now, most = tonumber((BBB.PlainValue(rawNow))), tonumber((BBB.PlainValue(rawMost)))
    if now == nil or most == nil then return type(rawNow) ~= "nil" or type(rawMost) ~= "nil" end
    return most > 0 and now < most
end

--- True also where the client will not say.
function BBB:VendorStackDamaged(bag, slot)
    return sell.damaged(bag, slot)
end

-- The player's own game setting to leave this bag out of the junk sale. An error or a secret answer
-- keeps the junk.
function sell.junkKept(bag, memo)
    if memo[bag] ~= nil then return memo[bag] end
    local ns, ok, raw = containerApi(), true, nil
    local flags = type(_G.Enum) == "table" and _G.Enum.BagSlotFlags or nil
    if ns ~= nil and bag == 0 and callable(ns.GetBackpackSellJunkDisabled) then
        ok, raw = pcall(ns.GetBackpackSellJunkDisabled)
    elseif ns ~= nil and bag ~= 0 and type(flags) == "table" and flags.ExcludeJunkSell ~= nil
        and callable(ns.GetBagSlotFlag) then
        ok, raw = pcall(ns.GetBagSlotFlag, bag, flags.ExcludeJunkSell)
    end
    local value = BBB.PlainValue(raw)
    memo[bag] = not ok or value == true or (value == nil and type(raw) ~= "nil")
    return memo[bag]
end

function sell.class(id, memo)
    local class = memo.class[id]
    if class == nil then
        class = {}
        local items = _G.C_Item
        local read = type(items) == "table" and items.GetItemInfoInstant or nil
        if callable(read) then
            local ok, _, _, _, _, _, major, minor = pcall(read, id)
            if ok then class = { tonumber(BBB.PlainValue(major)), tonumber(BBB.PlainValue(minor)) } end
        end
        memo.class[id] = class
    end
    return class[1], class[2]
end

-- Asks the slot and the open quests, never the item's class: goods no quest wants carry the quest
-- class too.
function sell.forQuest(self, id, bag, slot, memo)
    if memo.quests[id] == nil then
        memo.quests[id] = callable(self.QuestAsksFor) and self:QuestAsksFor(id) == true
    end
    if memo.quests[id] then return true end
    local read = type(BBB.BoundGear) == "table" and BBB.BoundGear.questFlag or nil
    return callable(read) and read(bag, slot) ~= false
end

-- Using an item that opens (a clam, a lockbox) would open it instead of selling it, so the sale
-- refuses it.
function sell.opens(bag, slot)
    local ns = containerApi()
    if ns == nil or not callable(ns.GetContainerItemInfo) then return false end
    local ok, info = pcall(ns.GetContainerItemInfo, bag, slot)
    if not ok then return true end
    return type(info) == "table" and BBB.PlainValue(info.hasLoot) ~= false
end

-- Whether what the player's Warehouse rules keep in the bags cannot be read, asked once a memo.
function sell.unruled(self, memo)
    if memo.unruled == nil then
        local ok, rules = pcall(self.WarehouseKeepsInBags, self, true)
        memo.unruled = self.WarehouseKeepsInBags ~= nil and not (ok and rules)
    end
    return memo.unruled
end

-- Why a stack stays off the list whatever a merchant pays, or nil. Any doubt holds it. `slot` is
-- this file's record or Containers.readSlot's.
function sell.heldOff(self, slot, memo)
    local id, bag, at = slot.id or slot.itemId, slot.bag, slot.slot
    if sell.boughtBackHere(slot, memo) then return "bought_back" end
    local class, subclass = sell.class(id, memo)
    if sell.forQuest(self, id, bag, at, memo) then return "quest" end
    local tools = BBB.BAG_SPACE_TOOL_IDS
    if type(tools) == "table" and tools[id] or (class == 2 and subclass == 20) then return "tool" end
    -- While something the character may need cannot be read, all waits but what no quest, craft or
    -- route takes: junk, and soulbound gear. A Warehouse rule may keep those too.
    local needs = sell.needs(self, memo)
    if (memo.needUnread or needs and needs.unread == true) and (sell.unruled(self, memo)
        or slot.quality ~= 0 and BBB.PlainValue(slot.bound) ~= true) then
        return "unread"
    end
    -- Only weapons and armor can be in a set or carry an enchant or a gem.
    local gear = type(BBB.BoundGear) == "table" and BBB.BoundGear or nil
    if gear ~= nil and (class == nil or class == 2 or class == 4) then
        if gear.inSet(bag, at, id) ~= false then return "equipment_set" end
        local enchanted = gear.enchanted(slot.link)
        if enchanted ~= false then return enchanted and "enchanted" or "unreadable" end
    end
    if sell.opens(bag, at) then return "opens" end
    if sell.refundable(bag, at) then return "refundable" end
    if sell.damaged(bag, at) then return "damaged" end
    if slot.quality == 0 and sell.junkKept(bag, memo.kept) then return "junk_bag" end
    return nil
end

--- Why the list to sell holds a carried stack off whatever a merchant pays for it (`held`: its
--- slot, as Containers.readSlot answers it), or nil: "bought_back", "quest", "tool", "equipment_set", "enchanted"
--- (an enchant or a gem), "unreadable" (gear whose link does not parse), "opens", "refundable",
--- "damaged", "junk_bag" (junk in a bag the player keeps out of junk selling), or "unread" (what the
--- character needs, what a Warehouse rule keeps, or the stack cannot be read). The tooltip's word
--- asks it too, so "Vendor it" never stands on what the list leaves out.
function BBB:VendorHeldOff(held)
    local ok, why = pcall(sell.heldOff, self, held, sell.memo())
    if ok then return why end
    return "unread"
end

--- Whether a merchant is the better way out. True where he pays more than every figure brings
--- (`paysMore`), and for poor quality until the auction house brings the minimum profit more. `net`
--- and `vendor` are for the count carried, `net` after the cut. The lower of the shipped minimum
--- and the player's counts: a higher one must not give grey items away.
function BBB:VendorIsBetter(quality, vendor, net, paysMore)
    if paysMore == true then return true end
    return quality == 0
        and net - vendor < math.min((self:VendorWarnMinGain()), (self:VendorWarnMinGainDefault()))
end

-- The item id, or the link where it names a version of the item. BagHighlight.lua's countKey does
-- the same, but only Retail and WoW Forever load it.
function sell.key(itemId, link)
    if type(link) ~= "string" then return itemId end
    if BBB.RetailRequiresVariant and BBB.RetailRequiresVariant(itemId) then return link end
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parse) then return link end
    local ok, id, variant, representable = pcall(parse, link)
    if ok and id == itemId and variant == nil and representable == true then return itemId end
    return link
end

-- Without the reader nobody can say, so the stack is not offered as one the auction house prices
-- lower.
function sell.neverListed(self, slot, memo)
    if not callable(self.SlotNeverListable) then return true end
    local ok, never = pcall(self.SlotNeverListable, self, slot.bag, slot.slot, slot.id,
        slot.bound, memo)
    return not ok or never ~= false
end

-- Returns `unit, basis, quote, market`, from the player's own sources; `market` only where the
-- quote supports it.
function sell.figures(self, itemId, variant)
    if not callable(self.ItemUnitValue) then return nil end
    local unit, basis, quote = ownUnitValue(self, itemId, variant)
    local market = type(quote) == "table" and quote.marketUnsupported ~= true
        and tonumber(quote.market) or nil
    if market ~= nil and market <= 0 then market = nil end
    return unit, basis, quote, market
end

-- Whether the item was bought at the merchant open now (MerchantBooks.lua): whoever buys a thing of him
-- wants it, so nothing here says to sell it to him or at auction.
function sell.boughtHere(itemId)
    return callable(BBB.MerchantBoughtHere) and BBB:MerchantBoughtHere(itemId) > 0
end

-- An item bought back at this visit is the player's to keep, whichever visit sold it, so no list
-- offers it again.
function sell.boughtBackHere(slot, memo)
    if memo.back == nil then
        memo.back = {}
        local open = visit ~= nil and visit.open and visit or nil
        for _, sale in ipairs(open and open.sales or {}) do
            if sale.boughtBack then memo.back[sale.itemId .. ":" .. sale.version] = true end
        end
        for key in pairs(open and open.backKeys or {}) do memo.back[key] = true end
    end
    if next(memo.back) == nil then return false end
    -- The version the link names, as each sale's is; the stack's own only where the link names
    -- none.
    local id = slot.id or slot.itemId
    local variant = slotVariant(slot, id) or slot.variant
    if variant == nil then
        local parse = BBB.Containers and BBB.Containers.ParseItemLink
        local ok, parsed = false, nil
        if callable(parse) and type(slot.link) == "string" then
            local read, _, inLink = pcall(parse, slot.link)
            ok, parsed = read, inLink
        end
        variant = ok and parsed or 0
    end
    return memo.back[id .. ":" .. variant] == true
end

-- False for no needs. Read once per memo, so the list reads the bags once while the click's own
-- check reads them again.
function sell.needs(self, memo)
    if memo.keep == nil then
        local ok, walk = true, nil
        if callable(self.NeededStacks) then ok, walk = pcall(self.NeededStacks, self) end
        memo.keep = ok and type(walk) == "table" and type(walk.kept) == "table" and walk or false
        memo.needUnread = not ok
    end
    return memo.keep
end

-- True where the read raises.
function sell.kept(self, slot, memo)
    local needs = sell.needs(self, memo)
    if memo.needUnread then return true end
    local row = needs and needs.kept[slot.bag]
    return type(row) == "table" and row[slot.slot] ~= nil
end

-- Bag space's kept list as a set, once per memo; false where it cannot be read.
function sell.keptRead(self, memo)
    if memo.keptIds == nil then
        local ids = false
        if callable(self.BagSpaceKept) then
            local ok, list, unreadable = pcall(self.BagSpaceKept, self)
            if ok and type(list) == "table" and unreadable ~= true then
                ids = {}
                for _, id in ipairs(list) do ids[id] = true end
            end
        end
        memo.keptIds = ids
    end
    return memo.keptIds
end

-- Decides what may be SOLD, so any doubt answers true (kept).
function sell.keptItem(self, itemId, memo)
    itemId = tonumber(itemId)
    if itemId == nil or itemId ~= itemId then return true end
    local ids = sell.keptRead(self, memo or {})
    return ids == false or ids[itemId] == true
end

-- Decides only whether the dock stays QUIET, so any doubt answers false: an unknown must not
-- silence a warning. Never use it to decide a sale.
function sell.keptKnown(self, itemId, memo)
    itemId = tonumber(itemId)
    if not sell.offered() or itemId == nil or itemId ~= itemId then return false end
    local ok, ids = pcall(sell.keptRead, self, memo or {})
    return ok and ids ~= false and ids[itemId] == true
end

itemLock.keeps = sell.keptKnown

-- Whether a visit's stored warning still stands. One about a kept or needed item whose reason has
-- passed stands only if the unbound sale is still worth more at auction.
function sell.warningStands(self, warning, memo)
    local sale = type(warning.sale) == "table" and warning.sale or nil
    if sale ~= nil and sale.boughtBack then return false end
    if not (warning.kept or warning.needed) or itemLock.stands(self, warning, memo) then return true end
    if sale ~= nil and sale.bound then return false end
    return self:VendorSaleWarning(warning.itemId, warning.qty, warning.vendorTotal, warning.link,
        sale and sale.quality) ~= nil
end

--- Whether the list to sell must not sell `itemId`: true on any doubt, false where that list is not
--- offered.
function BBB:VendorSellKept(itemId)
    if not sell.offered() then return false end
    local ok, kept = pcall(sell.keptItem, self, itemId, {})
    return not ok or kept ~= false
end

--- Whether the dock stays quiet about `itemId`: false on any doubt. For whether it may be sold, ask
--- BBB:VendorSellKept.
function BBB:VendorSellKeptKnown(itemId)
    local ok, known = pcall(sell.keptKnown, self, itemId, {})
    return ok and known == true
end

-- The count the worth-more list weighs and what a vendor pays for it, so that both lists weigh the
-- same; the slot's own where that list leaves it out.
function sell.carried(slot, memo, variant, vendorUnit)
    if memo.carried == nil then
        memo.carried = carriedSellable(nil, memo.bags, nil, true, memo)
    end
    local entry = memo.carried[weighedKey(slot.id, variant, vendorUnit)]
    if entry ~= nil and entry.pays then return entry.qty, entry.pays end
    local count = slot.count or 1
    return count, vendorUnit * count
end

-- What the item or version brings at auction beside what a merchant pays, once per key; empty
-- without a figure.
-- - `undated`: a figure exists but its age is unknown (stamped ahead of the realm's clock).
-- - `own`: false for a version that only has its item's figure.
-- - `under`: every figure brings less than the vendor's price.
-- - `net` (from the larger figure) and `pays` are for the count carried.
function sell.sale(self, slot, memo, vendorUnit)
    local id = slot.id
    local key = sell.key(id, slot.link)
    local sale = memo.sales[key]
    if sale ~= nil then return sale end
    sale = {}
    memo.sales[key] = sale
    if memo.bps == nil then memo.bps = cutBps(self) end
    local bps = memo.bps
    local variant, unresolved = variantRule.stack(slot)
    if unresolved then sale.undated = true return sale end
    local unit, basis, quote, market = sell.figures(self, id, variant)
    if unit == nil then
        if type(variant) == "string" or (BBB.RetailVariantKey and quote and quote.notListed) then
            sale.undated = true
        end
        return sale
    end
    if figureAge(self, quote, basis) == nil then
        sale.undated = true
        return sale
    end
    local count, pays = sell.carried(slot, memo, variant, vendorUnit)
    sale.unit, sale.basis, sale.quote = unit, basis, quote
    sale.own = key == id or quote.variantExact == true
        or (callable(self.ItemRollsSuffixes) and self:ItemRollsSuffixes(id) == false)
    sale.under = sell.netsUnder(unit * count, pays, bps)
        and sell.netsUnder(market and market * count, pays, bps)
    -- One cheap listing can lead the quote; the market value says what the item usually brings.
    local best = math.max(unit, market or 0) * count
    sale.net = best - math.floor(best * bps / 10000)
    sale.pays = pays
    return sale
end

-- The rule that takes the stack ("junk", "bound" or "priced" with its unit, basis and quote), or
-- nil and why not. A fifth answer of true means only the kept list holds the bound piece off.
-- `want` asks one rule alone.
function sell.ruleOf(self, slot, memo, want, vendorUnit)
    if sell.boughtBackHere(slot, memo) then return nil, "bought_back" end
    if sell.boughtHere(slot.id) then return nil, "bought_here" end
    if sell.kept(self, slot, memo) then
        return nil, memo.needUnread and "unread"
            or sell.forQuest(self, slot.id, slot.bag, slot.slot, memo) and "quest" or "needed"
    end
    if slot.quality == 0 then
        if want ~= nil and want ~= "junk" then return nil end
        -- No auction takes a bound stack, so there is nothing to weigh.
        local sale = not slot.bound and sell.sale(self, slot, memo, vendorUnit) or nil
        -- An item with a price is not treated as junk while that price cannot be dated.
        if sale ~= nil and sale.undated then return nil, "unpriced" end
        if sale ~= nil and sale.unit ~= nil
            and not self:VendorIsBetter(0, sale.pays, sale.net, sale.under) then
            return nil, "worth"
        end
        return "junk"
    elseif slot.bound then
        -- Outgrown soulbound gear is judged on the piece alone, never on a price.
        if (want ~= nil and want ~= "bound") or not sell.boundOn(self) then return nil, "bound" end
        memo.gear = memo.gear or {}
        local offered, why = self:BoundGearOffer(slot, memo.gear)
        if offered ~= true and why ~= "kept" then return nil, "bound" end
        return "bound", nil, nil, nil, why == "kept"
    end
    if want ~= nil and want ~= "priced" then return nil end
    local sale = sell.sale(self, slot, memo, vendorUnit)
    if sale.unit == nil or not sale.own then return nil, "unpriced" end
    if not self:VendorIsBetter(slot.quality, sale.pays, sale.net, sale.under) then
        return nil, "worth"
    end
    if sell.neverListed(self, slot, memo.never) then return nil, "bound" end
    return "priced", sale.unit, sale.basis, sale.quote
end

-- Whether the mailbox is set to send this green to another of the player's characters to break down
-- (MailLocal.lua): in its To disenchant row, ticked. The bags are read for it once a memo.
function sell.mailed(self, slot, memo)
    if slot.quality ~= 2 or not callable(self.MailLocalReading) then return false end
    if memo.mailed == nil then
        memo.mailed = {}
        local groups = callable(self.DestroyWhoCan) and self:DestroyWhoCan() ~= nil
            and self:MailLocalReading().groups or {}
        for _, group in ipairs(groups) do
            for _, item in ipairs(group.key == self.MailLocal.DISENCHANT and group.items or {}) do
                for _, stack in ipairs(item.ticked and item.to ~= nil and item.stacks or {}) do
                    memo.mailed[stack.bag .. ":" .. stack.slot] = stack.itemId
                end
            end
        end
    end
    return memo.mailed[slot.bag .. ":" .. slot.slot] == slot.id
end

-- What the one answer for a stack (BBB:StackSellAdvice) has against selling it here, as the
-- reason it is left out, or nil: its word, else its reason for having none (better than the worn
-- piece, worth more in materials, or "unread": the answer failed). Priced goods need its "vendor",
-- and a green the mailbox sends to be broken down waits for that (sell.mailed). Junk and a bound
-- piece need none: with neither word nor reason nothing is known to be better. A word this list
-- does not know is none of a merchant's.
sell.BETTER = { auction = "worth", disenchant = "disenchant", keep = "needed" }
function sell.betterWay(self, slot, rule, memo)
    if not callable(self.StackSellAdvice) then return rule == "priced" and "unpriced" or nil end
    local word, why = self:StackSellAdvice(slot.id, slot.bag, slot.slot)
    if word == "vendor" then
        return rule == "priced" and sell.mailed(self, slot, memo) and "disenchant" or nil
    end
    if word ~= nil then return sell.BETTER[word] or "unread" end
    return why or rule == "priced" and "unpriced" or nil
end

-- How the list takes one slot: rule, vendor unit price, then auction unit, basis and quote for
-- "priced". Nil leaves the stack out, with the reason in `memo.why`. A kept item answers only under
-- `memo.drawKept`, with a sixth answer of true.
function sell.judge(self, slot, memo, want)
    memo.why = nil
    if slot.id == nil or slot.noValue == true then return nil end
    local vendorUnit = stackSellValue(slot.id, slot.link, slot.noValue)
    if vendorUnit == nil or vendorUnit <= 0 then return nil end
    local rule, unit, basis, quote, kept = sell.ruleOf(self, slot, memo, want, vendorUnit)
    local why = unit
    if rule ~= nil then
        why = sell.heldOff(self, slot, memo)
    elseif why == "unpriced" and self.RetailRequiresVariant and self.RetailRequiresVariant(slot.id) then
        -- A malformed enchant also hides the price key. Report what keeps the piece off at any price.
        why = sell.heldOff(self, slot, memo) or why
    end
    -- A locked stack is never listed; `memo.held` counts those the list would otherwise hold.
    if BBB.Containers.playerHeld(slot.bag, slot.slot) then
        if rule ~= nil and why == nil then memo.held = (memo.held or 0) + 1 end
        why = "player_locked"
    end
    if rule == nil or why ~= nil then
        memo.why = why
        return nil
    end
    -- A kept item is never offered. Only a memo that draws kept rows hears the rule it would have
    -- had.
    if kept or sell.keptItem(self, slot.id, memo) then
        if memo.drawKept then return rule, vendorUnit, unit, basis, quote, true end
        memo.why = "kept"
        return nil
    end
    memo.why = sell.betterWay(self, slot, rule, memo)
    if memo.why ~= nil then return nil end
    return rule, vendorUnit, unit, basis, quote
end

-- What one reading of the bags has already asked, so each question is asked once. `never` is
-- SlotNeverListable's memo and `kept` holds the bags' junk flags; nil `bags` means the bags as they
-- stand.
function sell.memo(bags)
    return { never = {}, kept = {}, class = {}, quests = {}, sales = {}, bags = bags }
end

sell.BOUND_PREF = "panel.merchant.boundGear"
function sell.boundOn(self)
    return sell.offered() and callable(self.BoundGearOffer) and callable(self.Preference)
        and self:Preference(sell.BOUND_PREF) == true
end

--- On by default on WoW Forever alone.
function BBB:VendorBoundGearDefault()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

-- Bound gear comes last because a press of its own sells it.
sell.RANK = { priced = 1, junk = 2, bound = 3 }

function sell.bagOrder(a, b)
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

function sell.rowOrder(a, b)
    if (a.kept == true) ~= (b.kept == true) then return b.kept == true end
    if a.rule ~= b.rule then return (sell.RANK[a.rule] or 4) < (sell.RANK[b.rule] or 4) end
    if a.vendorTotal ~= b.vendorTotal then return a.vendorTotal > b.vendorTotal end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return a.id < b.id
end

--- The list to sell, one row per item and rule: priced, then junk, then bound gear, each by vendor
--- total. `slots` holds the stacks in bag order, and `id` is stable across calls. `auctionNet` is
--- after the cut on the whole row; `link` is nil for a plain item. Kept items come last, marked
--- `kept`. The second answer counts the locked stacks the list would otherwise hold. The third
--- lists every other stack a merchant would buy, as `{ slot, why }`. Empty on the Classic
--- manifests.
function BBB:VendorSellListCarried(bags)
    local rows, left = {}, {}
    if not sell.offered() then return rows, 0, left end
    bags = readingOr(bags)
    local memo, found = sell.memo(bags), {}
    memo.drawKept = true
    for _, held in pairs(bags.byKey) do
        for _, slot in ipairs(held.slots) do
            local rule, vendorUnit, unit, basis, quote, kept = sell.judge(self, slot, memo)
            if rule ~= nil then
                found[#found + 1] = { slot = slot, rule = rule, vendorUnit = vendorUnit,
                    unit = unit, basis = basis, quote = quote, kept = kept }
            elseif memo.why ~= nil then
                left[#left + 1] = { slot = slot, why = memo.why }
            end
        end
    end
    table.sort(found, function(a, b) return sell.bagOrder(a.slot, b.slot) end)
    local byId = {}
    for _, hit in ipairs(found) do
        local slot = hit.slot
        local key = sell.key(slot.id, slot.link)
        -- Every bound piece gets its own row, since each is judged by its own item level.
        local own = hit.rule == "bound" and type(slot.link) == "string"
        local version = key ~= slot.id or own
        local id = (hit.rule == "priced" and "p:" or hit.rule == "bound" and "b:" or "j:")
            .. (version and (slot.link:match("|H(item:[^|]+)|h") or slot.link) or tostring(slot.id))
        local row = byId[id]
        if row == nil then
            row = { id = id, rule = hit.rule, itemId = slot.id,
                link = version and slot.link or nil,
                variant = version and variantRule.stack(slot) or nil,
                name = version and (slot.linkName or slot.name) or slot.name or itemFacts(slot.id),
                quality = slot.quality, qty = 0, vendorTotal = 0, auctionUnit = hit.unit, basis = hit.basis,
                quote = hit.quote, slots = {} }
            byId[id] = row
            rows[#rows + 1] = row
        end
        if hit.kept then row.kept = true end
        row.qty = row.qty + slot.count
        row.vendorTotal = row.vendorTotal + hit.vendorUnit * slot.count
        row.slots[#row.slots + 1] = { bag = slot.bag, slot = slot.slot, count = slot.count,
            link = slot.link, vendorUnit = hit.vendorUnit }
    end
    local bps = memo.bps or cutBps(self)
    for _, row in ipairs(rows) do
        if row.rule == "priced" then
            row.auctionTotal = row.auctionUnit * row.qty
            row.auctionNet = row.auctionTotal - math.floor(row.auctionTotal * bps / 10000)
        end
    end
    table.sort(rows, sell.rowOrder)
    return rows, memo.held or 0, left
end

function sell.unkept(rows)
    local n = 0
    for _, row in ipairs(rows or {}) do
        if row.kept ~= true then n = n + 1 end
    end
    return n
end

-- The To sell tab's number, which matches Sell all's own when one press takes them all. Bound gear
-- is left out, or with `gear` is all that counts.
function sell.unkeptStacks(rows, gear)
    local n = 0
    for _, row in ipairs(rows or {}) do
        if row.kept ~= true and (row.rule == "bound") == (gear == true)
            and type(row.slots) == "table" then
            n = n + #row.slots
        end
    end
    return n
end

-- The most stacks a row lists one by one after its total.
sell.STACKS_DRAWN = 3

-- "20 + 7" in bag order, the first being the stack Sell takes; nil where the row draws only its
-- total.
function sell.stacksDrawn(row)
    local slots = type(row) == "table" and row.slots or nil
    if type(slots) ~= "table" or #slots < 2 or #slots > sell.STACKS_DRAWN then return nil end
    local counts = {}
    for i, slot in ipairs(slots) do counts[i] = tostring(slot.count) end
    return table.concat(counts, " + ")
end

-- Stacks per key the worth-more list names, kept rows included, or with `lockedOnly` those it would
-- name if they were not locked.
function sell.worthKeys(self, bags, lockedOnly)
    local bps, minGain, keys = cutBps(self), (self:VendorWarnMinGain()), {}
    for key, entry in pairs(carriedSellable(nil, bags, lockedOnly, not lockedOnly)) do
        if judgeSale(self, entry.itemId, entry.qty, entry.pays, bps, minGain, entry.link,
            entry.variant, entry.poor) ~= nil then
            keys[key] = entry.stacks
        end
    end
    return keys
end

function sell.heldWorth(self, bags)
    local n = 0
    for _, stacks in pairs(sell.worthKeys(self, bags, true)) do n = n + stacks end
    return n
end

-- What a stack is keeps it off the list at any price, so these reasons are said before a price or a
-- bind.
sell.IDENTITY = { quest = true, tool = true, equipment_set = true, enchanted = true, opens = true }

--- What the list to sell leaves in the bags, out of its third answer `left`, by reason, largest
--- first: { n, { why, n, names }, ... }. A stack the worth-more tab holds, or counts as locked,
--- belongs to that tab and is not repeated here, so every stack a merchant would buy is on one of
--- the two lists or counted here once.
function BBB:VendorLeftOut(left, bags)
    local out, byWhy, memo = { n = 0 }, {}, sell.memo(bags)
    if type(left) ~= "table" or #left == 0 then return out end
    table.sort(left, function(a, b) return sell.bagOrder(a.slot, b.slot) end)
    local open, locked = sell.worthKeys(self, bags), sell.worthKeys(self, bags, true)
    for _, entry in ipairs(left) do
        local slot, why = entry.slot, entry.why
        local key = weighedKey(slot.id, variantRule.stack(slot), stackSellValue(slot.id, slot.link, slot.noValue))
        local there = false
        if not slot.bound and why == "player_locked" then
            there = locked[key] ~= nil
        elseif not slot.bound then
            there = open[key] ~= nil and not sell.kept(self, slot, memo)
        end
        if not there then
            if why == "unpriced" or why == "worth" or why == "bound" then
                local held = sell.heldOff(self, slot, memo)
                if sell.IDENTITY[held] then why = held end
            end
            local group = byWhy[why]
            if group == nil then
                group = { why = why, n = 0, names = {}, named = {} }
                byWhy[why], out[#out + 1] = group, group
            end
            group.n, out.n = group.n + 1, out.n + 1
            local name = variantRule.stack(slot) and slot.linkName or slot.name or slot.linkName
            if name ~= nil and not group.named[name] then
                group.named[name] = true
                group.names[#group.names + 1] = name
            end
        end
    end
    table.sort(out, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        return a.why < b.why
    end)
    return out
end

--- Asked at the click: whether the row's rule still holds for the slot as read live, at the auction
--- figure the row showed. Returns true, or false and `{ reason, fields }`. `auction_price_changed`
--- means a figure moved, appeared or went, with `auctionUnit` in `fields` where both are known;
--- `item_changed` means the stack no longer qualifies; `revalidation_raised` means it could not be
--- read.
function BBB:VendorSellVerdict(row, live)
    if not sell.offered() or type(row) ~= "table" or type(live) ~= "table"
        or sell.RANK[row.rule] == nil then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    local id = tonumber(live.itemId)
    if id == nil or id ~= row.itemId then return false, { reason = "item_changed", fields = {} } end
    local slot = { id = id, bag = live.bag, slot = live.slot, link = live.link, count = live.count,
        quality = tonumber(live.quality), bound = live.bound == true,
        -- The sale checks for itself whether a merchant takes the stack, and then skips that stack
        -- alone.
        noValue = false }
    local memo = sell.memo()
    local ok, rule, _, unit = pcall(sell.judge, self, slot, memo, row.rule)
    if not ok then return false, { reason = "revalidation_raised", fields = {} } end
    if rule ~= nil and unit == row.auctionUnit then return true end
    -- A priced row stops on any figure but its own. Junk showed no figure, so it stops only when
    -- one now says to auction it or has no age.
    local byFigure = memo.why == "worth" or memo.why == "unpriced"
    local priced = row.rule == "priced" and (rule ~= nil or byFigure)
    if not priced and not (row.rule == "junk" and byFigure) then
        return false, { reason = "item_changed", fields = {} }
    end
    local sale, fields = memo.sales[sell.key(id, slot.link)], {}
    local now = sale ~= nil and sale.own and sale.unit or nil
    -- A figure that appeared or went has no pair to draw; the stop's sentence says it.
    if priced and now ~= nil and row.auctionUnit ~= nil and now ~= row.auctionUnit then
        fields[1] = { key = "auctionUnit", was = row.auctionUnit, now = now, kind = "money" }
    end
    return false, { reason = "auction_price_changed", fields = fields }
end

-- In seconds: how long greys wait to raise the panel, so another addon's junk sale can take them
-- first.
sell.JUNK_WAIT = 1

--- Whether the dock has anything to say at this visit: a stack to warn of or to sell, or goods of
--- the merchant's the character still needs (MerchantBuy.lua). It stops at the first and walks no
--- bags at the opening. Greys alone answer false and, where our press can sell them, the seconds
--- after which to ask again with `junk` true. That second ask says yes only if as many are still
--- carried, so another addon's junk sale never raises the panel.
function BBB:VendorDockShouldShow(junk)
    if visit ~= nil and visit.open then
        if (visit.unrecorded or 0) > 0 then return true end
        local memo = {}
        for _, warning in ipairs(visit.warnings) do
            if sell.warningStands(self, warning, memo) then return true end
        end
    end
    local bps, minGain = cutBps(self), (self:VendorWarnMinGain())
    local bags = currentBags()
    for _, entry in pairs(carriedSellable(nil, bags)) do
        if judgeSale(self, entry.itemId, entry.qty, entry.pays, bps, minGain, entry.link,
            entry.variant, entry.poor) ~= nil then
            return true
        end
    end
    -- Where the list to sell is offered the dock holds both lists, whichever it opens on.
    if not sell.offered() then return false end
    if sell.toBuy(self) > 0 then return true end
    local memo, units = sell.memo(bags), 0
    for _, held in pairs(bags.byKey) do
        for _, slot in ipairs(held.slots) do
            local rule = sell.judge(self, slot, memo)
            if rule == "junk" then
                units = units + slot.count
            elseif rule ~= nil then
                return true
            end
        end
    end
    if units == 0 or visit == nil or not sell.canSell(self) then return false end
    if junk == true then return visit.junkUnits ~= nil and units >= visit.junkUnits end
    visit.junkUnits = units
    return false, sell.JUNK_WAIT
end

-- How many materials the panel's Buy next takes at the merchant open now, and the list they are on
-- (MerchantBuy.lua's); 0 and none where that file is not loaded.
function sell.toBuy(self)
    if not callable(self.MerchantBuyRows) then return 0, {} end
    local ok, rows, takes = pcall(self.MerchantBuyRows, self)
    if not ok then return 0, {} end
    return takes, rows
end

--- How many carried stacks wait for the panel's Sell all and how many materials for its Buy next, for
--- the tab under the merchant's window while the panel is closed (UI/AHDock.lua): 0 with no merchant
--- open or no press for either.
function BBB:VendorDockWaiting()
    if visit == nil or not visit.open or not sell.offered() then return 0 end
    local stacks = sell.canSell(self) and sell.unkeptStacks((self:VendorSellListCarried(currentBags()))) or 0
    return stacks + (sell.toBuy(self))
end

-- ── The History tab and the merchant's companion dock ───────────────────────
--
-- They are in this file because a test lets only listed files read auction values.

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, a, b = pcall(object[method], object, ...)
    if not ok then return nil end
    return a, b
end

local function themeRow(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.row) then
        local ok, value = pcall(theme.row, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function lineHeight(region, token)
    local height = tonumber((call(region, "GetLineHeight")))
    if height ~= nil and height > 0 then return height end
    local size = 12
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.fontSize) then
        local ok, answer = pcall(theme.fontSize, token)
        if ok and type(answer) == "number" then size = answer end
    end
    return size * 1.2
end

local function themeSpace(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.space) then
        local ok, value = pcall(theme.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function widgetsReady()
    return callable(UI.Stack) and callable(UI.List) and callable(UI.Frame)
        and callable(UI.Label) and callable(UI.Button) and callable(UI.RowCache)
        and callable(UI.TextBlock)
end

local function say(block, text)
    if block == nil then return end
    if type(text) == "string" and text ~= "" then
        block:SetResolver(function() return text end)
        call(block, "Show")
    else
        -- Cleared, not only hidden: a hidden block must not go on holding a figure.
        if callable(block.Clear) then block:Clear() else block:SetResolver(nil) end
        call(block, "Hide")
    end
end

local function coins(self, copper)
    if copper == nil then return nil end
    local text = callable(self.FormatMoneyIcons) and self:FormatMoneyIcons(copper) or nil
    return text or (callable(self.FormatMoney) and self:FormatMoney(copper)) or nil
end

-- ── The words ───────────────────────────────────────────────────────────────

local TEXT = {
    tabHistory = function() return label("VENDOR_TAB_HISTORY", "History") end,
    tabPlan = function() return label("VENDOR_TAB_TASKS", "Task list") end,
    range1d = function() return label("VENDOR_RANGE_1D", "1 day") end,
    range7d = function() return label("VENDOR_RANGE_7D", "7 days") end,
    range30d = function() return label("VENDOR_RANGE_30D", "30 days") end,
    rangeAll = function() return label("VENDOR_RANGE_ALL", "All") end,
    colWhen = function() return label("VENDOR_COL_WHEN", "When") end,
    colSold = function() return label("VENDOR_COL_SOLD", "Sold for") end,
    colAuction = function() return label("VENDOR_COL_AUCTION", "Auction now") end,
    colMerchant = function() return label("VENDOR_COL_MERCHANT", "Merchant") end,
    emptyTitle = function() return label("VENDOR_EMPTY_TITLE", "Nothing sold yet") end,
    emptyRange = function()
        return label("VENDOR_EMPTY_RANGE", "Nothing was sold to a merchant in this range.")
    end,
    emptyRangeTitle = function()
        return label("VENDOR_EMPTY_RANGE_TITLE", "Nothing in this range")
    end,
    off = function()
        return label("VENDOR_HISTORY_OFF", "The vendor history is switched off in the addon.")
    end,
    closed = function()
        return BBB:VendorNoFiguresText()
            or label("VENDOR_VALUES_CLOSED",
                "No market prices here yet. Scan the auction house to see what these would fetch.")
    end,
    boughtBack = function() return label("VENDOR_BOUGHT_BACK", "Bought back") end,
    bound = function() return label("VENDOR_BOUND", "Bound") end,
    colNote = function() return label("VENDOR_COL_NOTE", "Note") end,
    buybackPointer = function()
        return label("VENDOR_BUYBACK_POINTER",
            "It is still in this session's buyback list: buy it back on the merchant's Buyback tab.")
    end,
    clearAllOne = function() return label("VENDOR_CLEAR_ALL_ONE", "Clear the 1 sale") end,
    clearOlderOne = function() return label("VENDOR_CLEAR_OLDER_ONE", "Clear 1 older sale") end,
    clearTip = function()
        return label("VENDOR_CLEAR_TIP",
            "Clears the sales older than the range chosen above and keeps the ones listed. With All chosen, it clears them all.")
    end,
    openHistory = function() return label("VENDOR_OPEN_HISTORY", "Open history") end,
    openTasks = function() return label("VENDOR_OPEN_TASKS", "Open task list") end,
    dockTab = function() return label("VENDOR_DOCK_TAB", "Vendor") end,
    dockWorthMore = function()
        return label("VENDOR_DOCK_WORTH_MORE", "Worth more on the auction house")
    end,
    dockNothingWorth = function()
        return BBB.FormatLabel("VENDOR_DOCK_NOTHING_WORTH",
            "Nothing here would bring %d× its vendor price and %s more at auction, after its cut.",
            WARN_RATIO, coins(BBB, (BBB:VendorWarnMinGain())) or "?")
    end,
    dockNoPrices = function()
        return BBB:VendorNoFiguresText()
            or label("VENDOR_DOCK_NO_PRICES",
                "No market prices here yet. Scan the auction house to check these before you sell.")
    end,
    dockSellEmpty = function()
        return label("VENDOR_DOCK_SELL_EMPTY", "Nothing to sell here.")
    end,
    leftOut = function(n) return BBB.FormatLabel("BAG_SPACE_LEFT_OUT", "%d left out", n) end,
    dockSellNoHistory = function()
        return label("VENDOR_DOCK_SELL_NO_HISTORY", "Sell needs the vendor history, which is off.")
    end,
    dockSellNoPrices = function()
        -- Said only where the player's own scan is what prices this realm and none was made yet.
        local ok, at = false, nil
        if BBB:VendorNoFiguresText() == nil and callable(BBB.LastScanSavedAt) then
            ok, at = pcall(BBB.LastScanSavedAt, BBB)
        end
        if ok and at == nil then
            return label("VENDOR_DOCK_SELL_NO_SCAN", "Other items are listed after your first scan.")
        end
        return label("VENDOR_DOCK_SELL_NO_PRICES",
            "No auction prices now, so other items are not listed.")
    end,
    dockSellNoPool = function()
        return label("VENDOR_DOCK_SELL_NO_POOL",
            "This realm has no auction prices, so other items are not listed.")
    end,
    -- The tabs over the dock's lists (Retail and WoW Forever), each with its list's
    -- count: a count, never a figure, and none at zero.
    tabSell = function(count)
        if (count or 0) <= 0 then return label("VENDOR_DOCK_TAB_SELL", "To sell") end
        return BBB.FormatLabel("VENDOR_DOCK_TAB_SELL_COUNT", "To sell (%d)", count)
    end,
    tabWorth = function(count)
        if (count or 0) <= 0 then return label("VENDOR_DOCK_TAB_WORTH", "Worth more") end
        return BBB.FormatLabel("VENDOR_DOCK_TAB_WORTH_COUNT", "Worth more (%d)", count)
    end,
    tabBuy = function(count)
        if (count or 0) <= 0 then return label("VENDOR_DOCK_TAB_BUY", "To buy") end
        return BBB.FormatLabel("VENDOR_DOCK_TAB_BUY_COUNT", "To buy (%d)", count)
    end,
    settingsTip = function()
        local tab = sell.settingsTab() == "sections" and label("UI_SETTINGS_TAB_SECTIONS", "Sections")
            or label("UI_SETTINGS_TAB_GAME", "In game")
        return BBB.FormatLabel("VENDOR_DOCK_SETTINGS_TIP", "Opens Settings: %s", tab)
    end,
    sellPress = function() return label("VENDOR_DOCK_SELL_PRESS", "Sell") end,
    pickSale = function() return label("VENDOR_DOCK_PICK", "Select an item to sell.") end,
    -- After the game refused the addon's Sell, the player sells by hand.
    pickGuided = function()
        return label("VENDOR_DOCK_PICK_GUIDED", "Right-click a listed item in your bags to sell it.")
    end,
    -- The same text as `saleBar.TRY_REFUSED`; keep the two alike.
    tryRefused = function()
        return label("VENDOR_DOCK_TRY_REFUSED",
            "The game refused Sell here; right-click the item in your bags.")
    end,
    -- Retail and WoW Forever's shorter wording; the Classic dock keeps its own lines.
    worthNone = function()
        return label("VENDOR_DOCK_WORTH_NONE", "Nothing you carry is worth far more at auction.")
    end,
    unpricedVariants = function(count)
        if count == 1 then
            return label("VENDOR_UNPRICED_VARIANTS_ONE", "No price for 1 variant you carry.")
        end
        return BBB.FormatLabel("VENDOR_UNPRICED_VARIANTS", "No price for %d variants you carry.",
            count)
    end,
    seenCell = function() return label("VENDOR_DOCK_SEEN_CELL", "Last seen") end,
    -- "Stop keeping" takes the item off Bag space's kept list and sells nothing.
    kept = function() return label("VENDOR_DOCK_KEPT", "Kept") end,
    keep = function() return label("BAG_SPACE_KEEP", "Keep") end,
    stopKeeping = function() return label("VENDOR_DOCK_STOP_KEEPING", "Stop keeping") end,
    keepFailed = function() return label("BAG_SPACE_KEEP_FAILED", "Could not save that.") end,
    keptFull = function()
        local list = callable(BBB.BagSpaceKept) and BBB:BagSpaceKept() or nil
        return BBB.FormatLabel("BAG_SPACE_KEPT_FULL", "Kept list is full (%d).",
            type(list) == "table" and #list or 0)
    end,
    auctionCut = function()
        return label("DESTROY_COL_AUCTION_TIP", "After the auction house's cut.")
    end,
    noPricesShort = function()
        return BBB:VendorNoFiguresText()
            or label("VENDOR_DOCK_NO_PRICES_SHORT", "No auction prices yet: scan the auction house.")
    end,
    silent = function() return nil end,
}

--- Why no auction figure shows, or nil where the player's own scan is the one source; the surface
--- then asks for a scan.
function BBB:VendorNoFiguresText()
    if type(self.NoFiguresReasonText) ~= "function" then return nil end
    local ok, text = pcall(self.NoFiguresReasonText, self)
    return ok and type(text) == "string" and text or nil
end

function BBB:VendorHistoryText(id)
    local text = TEXT[id]
    return text and text() or nil
end

local RANGES = {
    { id = "1d", key = "VENDOR_RANGE_1D", text = TEXT.range1d, seconds = 86400 },
    { id = "7d", key = "VENDOR_RANGE_7D", text = TEXT.range7d, seconds = 7 * 86400 },
    { id = "30d", key = "VENDOR_RANGE_30D", text = TEXT.range30d, seconds = 30 * 86400 },
    { id = "all", key = "VENDOR_RANGE_ALL", text = TEXT.rangeAll, seconds = nil },
}

local function ageSummary(self, figures, bare)
    if not callable(self.FigureAgeSummary) then return nil, false, true end
    return self:FigureAgeSummary(figures, bare)
end

-- Whether the figure's age counts seconds, as a WoW Forever figure's does.
local function figureTicks(self, quote, basis)
    if not callable(self.PriceAgeText) or type(quote) ~= "table" then return false end
    local ok, _, tick = pcall(self.PriceAgeText, self, quote,
        basis == "market" and "market" or nil)
    return ok and tick == true
end

local function tickAges(frame, paint)
    if not callable(BBB.TickFigureAges) then return false end
    return BBB.TickFigureAges(frame, paint)
end

local function hook(frame, script, fn)
    if type(frame) ~= "table" then return end
    if callable(frame.HookScript) then
        pcall(frame.HookScript, frame, script, fn)
    else
        call(frame, "SetScript", script, fn)
    end
end

-- The second press counts only between these: sooner is a double-click, later is a new first press.
local CLEAR_CONFIRM_MIN_SECONDS = 0.4
local CLEAR_CONFIRM_MAX_SECONDS = 10

local CLEAR_MIN_WIDTH = 150
local CLEAR_MAX_WIDTH = 300
local CLEAR_PAD = 12

-- The key first, because it creates the caption region; then the counted words, and the width to
-- fit them.
local function countedCaption(button, key, fallback, text)
    if type(button) ~= "table" then return end
    call(button, "SetKey", key, fallback)
    if type(text) == "string" then call(button, "SetText", text) end
    local region = button.caption
    local need = (callable(UI.TextWidth) and region ~= nil) and UI.TextWidth(region, 0) or 0
    local width = math.max(CLEAR_MIN_WIDTH, math.min(CLEAR_MAX_WIDTH,
        math.ceil(need + 2 * CLEAR_PAD)))
    call(button, "SetWidth", width)
    if region ~= nil then call(region, "SetWidth", width - 4) end
end

local function frameNow()
    if not callable(_G.GetTime) then return nil end
    local ok, value = pcall(_G.GetTime)
    if ok and type(value) == "number" and value == value then return value end
    return nil
end

-- ── The History list ────────────────────────────────────────────────────────

-- The widest date in the player's language, measured instead of typed so larger text is not cut.
local function widestWhen(measure)
    local _, text = UI.WidestStamp(measure)
    return text or "Sep 28 23:59"
end

-- The Item column's `want`: the widest name on screen, so names keep their room before the
-- decoration does.
local filled = { rows = {} }
local function widestOf(measure, nameOf)
    local best, widest, seen = nil, -1, {}
    for _, row in ipairs(filled.rows) do
        local name = nameOf(row)
        if type(name) == "string" and not seen[name] then
            seen[name] = true
            local width = measure(name)
            if width > widest then best, widest = name, width end
        end
    end
    return best
end
local function soldName(row)
    return row.link == nil and callable(UI.ItemName) and UI.ItemName(row.itemId) or row.name
end
local function merchantName(row) return row.merchantName end
local function noteOf(row) return row.noteText end
local function widestSold(measure) return widestOf(measure, soldName) end
local function widestMerchant(measure) return widestOf(measure, merchantName) end
local function widestNote(measure) return widestOf(measure, noteOf) end

local HISTORY_COLUMNS = {
    { key = "when", titleKey = "VENDOR_COL_WHEN", titleFallback = "When", width = 76,
        sample = widestWhen, cell = "text", sortable = true },
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 88, sortable = true,
        want = widestSold },
    -- The merchant column drops first as the window narrows, before the bought-back note. Both are as
    -- wide as their words need, because a fixed width costs the whole column in a language with
    -- wider captions, and an empty one costs the names their end.
    { key = "merchant", titleKey = "VENDOR_COL_MERCHANT", titleFallback = "Merchant",
        width = 64, sample = widestMerchant, maxWidth = 136, cell = "text", priority = 3,
        dropOrder = 1 },
    { key = "note", titleKey = "VENDOR_COL_NOTE", titleFallback = "Note",
        sample = widestNote, maxWidth = 120, cell = "text", priority = 4, dropOrder = 2 },
    -- The caption can be wider than any count ("Menge").
    { key = "qty", titleId = "QTY", width = 36, sample = "1000", cell = "num", justify = "RIGHT",
        sortable = true },
    { key = "sold", titleKey = "VENDOR_COL_SOLD", titleFallback = "Sold for", cell = "money",
        sortable = true },
    { key = "auction", titleKey = "VENDOR_COL_AUCTION", titleFallback = "Auction now",
        cell = "money", priority = 2, sortable = true },
}

-- For a realm that can never have auction prices (plain Classic Era): no Auction now column.
local HISTORY_COLUMNS_UNPRICED = {}
for _, column in ipairs(HISTORY_COLUMNS) do
    if column.key ~= "auction" then
        HISTORY_COLUMNS_UNPRICED[#HISTORY_COLUMNS_UNPRICED + 1] = column
    end
end

-- False until the client names its region, since an unknown region is not one without prices. A
-- market priced only by the player's own scan has no pool and still has prices.
local function noPricePool(self)
    if not (callable(self.HasPricePool) and callable(self.GetUploadRegionKey)) then
        return false
    end
    local okRegion, region = pcall(self.GetUploadRegionKey, self)
    if not okRegion or region == nil then return false end
    local ok, pool = pcall(self.HasPricePool, self, region)
    if not (ok and pool == false) then return false end
    if not callable(self.LocalSweepOnlyMarket) then return true end
    local okLocal, sweepsLocally = pcall(self.LocalSweepOnlyMarket, self, region)
    return not (okLocal and sweepsLocally == true)
end

local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

local function makeHistoryProvider()
    local provider = { columns = HISTORY_COLUMNS, cache = UI.RowCache(HISTORY_COLUMNS),
        rows = {}, index = {} }
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        local cache = self.cache
        if cells.when then cells.when:SetUntrusted(cache:Get(id, "when")) end
        -- Pooled cells: the ink and the name are set on every bind.
        if cells.item and record.link ~= nil then
            cells.item:BindItem(record.itemId, record.name, nil, record.link, record.tail)
        elseif cells.item then
            cells.item:SetItem(record.itemId)
        end
        if cells.qty then cells.qty:SetNumber(cache:Get(id, "qty")) end
        if cells.sold then cells.sold:SetCopper(record.totalCopper) end
        if cells.auction then
            call(cells.auction, "SetInk", record.anyVariant and "text.low" or "text.hi")
            cells.auction:SetCopper(record.auction)
        end
        if cells.merchant then cells.merchant:SetUntrusted(cache:Get(id, "merchant")) end
        if cells.note then cells.note:SetUntrusted(cache:Get(id, "note")) end
    end
    -- Sorts by the sale's own field, never by a cached display string; a column without one sorts
    -- by name.
    local sortField = { when = "at", qty = "qty", sold = "totalCopper", auction = "auction" }
    local function rowField(i, field) return provider.rows[i][field] end
    local function sortValue(i, key) return rowField(i, sortField[key] or "name") end
    function provider:sort(key, dir)
        return self.cache:SortIndex(self.index, key, dir ~= "desc", sortValue)
    end
    -- Search only narrows the player's own sales; it looks nothing up.
    local searchFields = { "name", "merchant" }
    function provider:setFilter(text)
        self.filter = text
        return self.cache:FilterIndex(self.index, #self.rows, searchFields, text, rowField)
    end
    function provider:Fill(rows)
        self.rows = rows or {}
        filled.rows = self.rows
        self.cache:InvalidateAll()
        for i, row in ipairs(self.rows) do
            memo(self.cache, i, "when", row.whenText)
            memo(self.cache, i, "qty", row.qty)
            memo(self.cache, i, "merchant", row.merchantName)
            memo(self.cache, i, "note", row.noteText)
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        if self.filter ~= nil then self:setFilter(self.filter) end
        return #self.rows
    end
    function provider:RowAtOrdinal(ordinal) return self.rows[tonumber(ordinal) or 0] end
    return provider
end

-- A WoW Forever version's whole name, its item string and the end of the name that tells it from
-- the item's others; nil where the game has no such version.
function variantRule.named(self, itemId, variant)
    local suffix = callable(self.ItemSuffixOfBonus) and self:ItemSuffixOfBonus(variant) or nil
    if suffix == nil then return nil end
    local name, _, tail = self:ItemVersionName(itemId, suffix)
    return name, name and self:ItemVersionString(itemId, suffix), tail
end

-- Valued now, never at a saved price, with one quote and one name per version.
local function valuedRows(self, since)
    local rows, now = self:VendorHistoryRows({ since = since }), serverNow(self)
    local quotes, byVersion, names, priced, unpriced = {}, {}, {}, 0, 0
    for _, row in ipairs(rows) do
        local variant = row.variant > 0 and row.variant or nil
        local key = stackKey(row.itemId, variant)
        if variant ~= nil then
            names[key] = names[key] or { variantRule.named(self, row.itemId, variant) }
            row.name, row.link, row.tail = names[key][1] or row.name, names[key][2], names[key][3]
        end
        row.whenText = UI.WhenText(row.at, now)
        row.merchantText = row.merchant and BBB.SafeEcho(row.merchant, 48) or nil
        -- Stored as "Name (Zone)"; the cell shows the name alone.
        row.merchantName = row.merchantText
            and (row.merchantText:match("^(.-) %([^()]*%)$") or row.merchantText) or nil
        if row.boughtBack then
            row.noteText = TEXT.boughtBack()
        elseif row.bound then
            row.noteText = TEXT.bound()
        end
        if row.name then row.name = BBB.SafeEcho(row.name, NAME_BYTES) end
        if not row.bound then
            local cached = byVersion[key]
            if cached == nil then
                local _, unit, basis, quote = auctionValue(self, row.itemId, 1, false, variant)
                cached = { itemId = row.itemId, unit = unit, basis = basis, quote = quote }
                byVersion[key] = cached
                if unit ~= nil then quotes[#quotes + 1] = cached end
            end
            if cached.unit ~= nil then
                row.auction = cached.unit * row.qty
                row.auctionUnit = cached.unit
                row.quote = cached.quote
                row.basis = cached.basis
                row.anyVariant = variant ~= nil and cached.quote.variantExact ~= true
                priced = priced + 1
            else
                unpriced = unpriced + 1
            end
        end
    end
    return rows, quotes, priced, unpriced
end

--- The History tab. The pane's `Refresh()` repaints it from the store; `opts.tabRow` is where its
--- search box goes.
function BBB.VendorHistoryBuildPane(owner, parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not widgetsReady() then return nil end
    local pane = UI.Stack(parent, {
        gap = "sm",
        point = { { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0 } },
    })
    if pane == nil then return nil end
    local host = pane:Host()
    local rowHeight = themeRow("header", 22)
    pane.range = "30d"

    -- The host's title row shows this pane's count, so it repaints when the range or the sales
    -- change.
    local function tellHost()
        if callable(opts.onChange) then pcall(opts.onChange) end
    end

    local function headWords()
        local count = #(pane.rows or {})
        local filter = pane.provider and pane.provider.filter
        if type(filter) == "string" and filter ~= "" then
            local shown = pane.provider:count()
            if count == 1 then
                return BBB.FormatLabel("VENDOR_SALES_OF_ONE", "%d of %d sale", shown, count)
            end
            return BBB.FormatLabel("VENDOR_SALES_OF_MANY", "%d of %d sales", shown, count)
        end
        if count == 1 then return BBB.FormatLabel("VENDOR_SALES_ONE", "%d sale", count) end
        return BBB.FormatLabel("VENDOR_SALES_MANY", "%d sales", count)
    end

    -- Parented to the pane and placed by `SetLoneTab`.
    local chipRow = UI.Frame(host, { height = rowHeight })
    pane.chipRow = chipRow
    if callable(UI.ChipGroup) then
        local chips = {}
        for _, range in ipairs(RANGES) do chips[#chips + 1] = { id = range.id, text = range.text } end
        pane.chips = UI.ChipGroup(pane, {
            chips = chips, selected = pane.range, height = rowHeight,
            point = { "TOPLEFT", chipRow, "TOPLEFT", 0, 0 },
            onSelect = function(id)
                pane.range = id
                pane.cleared = nil
                if pane.built then
                    pane:Refresh()
                    tellHost()
                end
            end,
        })
    end
    pane:Add(chipRow, { height = rowHeight })

    -- The chips share the section's tab row so the table never moves: at its left when History is
    -- the only tab (`lone`), else after the tabs. Where tabs, chips and search box do not fit
    -- together, the chips take a row of their own.
    local function besideTabs()
        local row, tabs, chips = opts.tabRow, opts.tabs, pane.chips
        if row == nil or tabs == nil or chips == nil then return false end
        local rowWidth = tonumber((call(row, "GetWidth")))
        local tabsWidth = tonumber((call(tabs, "GetWidth")))
        local chipsWidth = callable(chips.Width) and chips:Width() or nil
        if rowWidth == nil or rowWidth <= 0 or tabsWidth == nil or chipsWidth == nil then
            return false
        end
        local search = pane:SearchBox()
        local searchWidth = search ~= nil and tonumber((call(search, "GetWidth"))) or 0
        return tabsWidth + themeSpace("xl", 16) + chipsWidth + themeSpace("md", 8)
            + searchWidth <= rowWidth
    end
    function pane:SetLoneTab(lone)
        lone = lone and opts.tabRow ~= nil
        pane._lone = lone
        local place = lone and "lone" or (besideTabs() and "beside" or "row")
        if pane._chipPlace == place then return end
        pane._chipPlace = place
        local chips = pane.chips
        if chips ~= nil then
            call(chips, "ClearAllPoints")
            if place == "lone" then
                call(chips, "SetPoint", "LEFT", opts.tabRow, "LEFT", 0, 0)
            elseif place == "beside" then
                call(chips, "SetPoint", "LEFT", opts.tabs, "RIGHT", themeSpace("xl", 16), 0)
            else
                call(chips, "SetPoint", "TOPLEFT", chipRow, "TOPLEFT", 0, 0)
            end
        end
        call(chipRow, place == "row" and "Show" or "Hide")
        call(pane, "Reflow")
    end
    -- Placed again, because the row's room changes with the window.
    hook(opts.tabRow, "OnSizeChanged", function()
        if pane._lone ~= nil then pane:SetLoneTab(pane._lone) end
    end)

    -- Says which reading the Auction now figures came from. It keeps one line's height while empty,
    -- so the table under it never moves.
    pane.source = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.low" })
    if pane.source ~= nil then
        local measure = pane.source.ContentHeight
        -- The font's own size, not the taller line height, so an empty line and a one-line sentence
        -- are equally tall.
        function pane.source.ContentHeight(block)
            local h = measure(block)
            local _, size = call(block.text, "GetFont")
            local line = tonumber(size) or lineHeight(block.text, "small")
            return h > line and h or line
        end
    end
    pane:Add(pane.source, { measure = true })

    pane.list = UI.List(host, {
        search = opts.tabRow ~= nil, searchParent = opts.tabRow, searchWidth = 160,
        searchPoint = opts.tabRow and { "RIGHT", opts.tabRow, "RIGHT", 0, 0 } or nil,
        -- Without this, a search that matched nothing would say "Nothing sold yet" over a history
        -- it only hid.
        noMatchState = true, stateFill = true,
        -- A history with sales outside the range is not "Nothing sold yet".
        emptyState = {
            titleResolver = function()
                if pane.rangeEmpty then return TEXT.emptyRangeTitle() end
                return TEXT.emptyTitle()
            end,
            becauseResolver = function()
                if pane.rangeEmpty then return TEXT.emptyRange() end
                return ""
            end,
        },
        -- The rows already come newest first; the arrow only marks it.
        sort = { key = "when", dir = "desc", markOnly = true },
        onSelectionChanged = function(list)
            if pane.mirroring then return end
            local ok, ids = pcall(list.Selection, list)
            pane.selected = ok and type(ids) == "table" and pane.provider:RowAtOrdinal(ids[1])
                or nil
            if pane.DisarmClear then pane.DisarmClear() end
            if pane:PaintDetail() then
                tickAges(pane, function() return pane:PaintAges() end)
            end
        end,
    })
    pane.provider = makeHistoryProvider()
    -- The host is told a turn later, once the list has recorded the search, because its repaint
    -- hands that search back to this provider. Only a new search on the visible tab tells it: the
    -- host's repaint reads prices.
    local narrow = pane.provider.setFilter
    local headDue, searched = false, ""
    local function headStale()
        return pane.metaSaid ~= nil and headWords() ~= pane.metaSaid
            and call(pane, "IsVisible") == true
    end
    function pane.provider:setFilter(text)
        local answer = narrow(self, text)
        if pane.built and callable(pane.PaintTotals) then pane:PaintTotals() end
        local now = type(text) == "string" and text or ""
        local changed = now ~= searched
        searched = now
        if changed and pane.built and not pane.refreshing and not headDue and headStale()
            and callable(BBB.ClientAfter) then
            headDue = BBB.ClientAfter(0, function()
                headDue = false
                if headStale() then tellHost() end
            end) == true
        end
        return answer
    end
    if pane.list then pane:Add(pane.list, { fill = true, min = 22 + 3 * 20 }) end

    -- Each total sits under its own column; bought-back sales are left out and counted on the left.
    local totals = UI.Frame(host, { height = rowHeight, material = "card" })
    pane.totals = totals
    totals.sold = UI.MoneyText(totals, { mode = "table", justify = "RIGHT", width = 80 })
    totals.auction = UI.MoneyText(totals, { mode = "table", justify = "RIGHT", width = 80 })
    -- Two lines for a longer language or larger text; the row grows with them.
    totals.label = UI.TextBlock(totals, { maxLines = 2, font = "small", color = "text.mid",
        point = { { "LEFT", totals, "LEFT", UI.LIST_LEFT_GUTTER or 8, 0 },
            { "RIGHT", totals, "RIGHT", 0, 0 } } })
    function totals:ContentHeight()
        if type(self.IsShown) == "function" and not self:IsShown() then return 0 end
        local words = self.label and callable(self.label.ContentHeight)
            and self.label:ContentHeight() or 0
        return math.max(rowHeight, words + 2)
    end
    pane:Add(totals, { measure = true })

    -- Runs after every repaint and resize of the list, which is when its columns move. A column the
    -- window dropped takes its total with it.
    local function columnOf(key)
        for _, column in ipairs(pane.list and pane.list._columns or {}) do
            if column.key == key then return column end
        end
        return nil
    end
    function pane:PlaceTotals()
        local first = nil
        -- The same money spelling as the list's columns.
        local ok, tight = false, nil
        if pane.list ~= nil and callable(pane.list.MoneyTight) then
            ok, tight = pcall(pane.list.MoneyTight, pane.list)
        end
        for _, key in ipairs({ "sold", "auction" }) do
            local figure, column = totals[key], columnOf(key)
            if ok then call(figure, "SetTight", tight == true) end
            if figure ~= nil then
                local shown = column ~= nil and column.shown ~= false and column.x ~= nil
                    and totals[key .. "Copper"] ~= nil
                if shown then
                    call(figure, "ClearAllPoints")
                    call(figure, "SetPoint", "LEFT", totals, "LEFT", column.x, 0)
                    call(figure, "SetWidth", column.w or column.width or 80)
                    figure:SetCopper(totals[key .. "Copper"])
                    call(figure, "Show")
                    if first == nil or column.x < first then first = column.x end
                else
                    figure:SetCopper(nil)
                    call(figure, "Hide")
                end
            end
        end
        if totals.label ~= nil then
            call(totals.label, "ClearAllPoints")
            call(totals.label, "SetPoint", "LEFT", totals, "LEFT", UI.LIST_LEFT_GUTTER or 8, 0)
            if first ~= nil then
                call(totals.label, "SetPoint", "RIGHT", totals, "LEFT", first - 8, 0)
            else
                call(totals.label, "SetPoint", "RIGHT", totals, "RIGHT", 0, 0)
            end
        end
    end
    -- The stack's fill slot sizes the list through this call, which lays out its columns, so the
    -- totals follow here.
    local list = pane.list
    if list ~= nil and callable(list.SetListSize) then
        local laidOut = list.SetListSize
        function list:SetListSize(...)
            local a, b = laidOut(self, ...)
            pane:PlaceTotals()
            return a, b
        end
    end
    hook(list, "OnSizeChanged", function() pane:PlaceTotals() end)

    local inset, pad = UI.LIST_LEFT_GUTTER or 8, themeSpace("md", 8)
    local card = UI.Frame(host, { material = "card" })
    pane.detailCard = card
    pane.detail = UI.TextBlock(card or host, { maxLines = 3, font = "small", color = "text.mid",
        point = card and { { "TOPLEFT", card, "TOPLEFT", inset, -pad },
            { "TOPRIGHT", card, "TOPRIGHT", -inset, -pad } } or nil })
    -- Hidden; it measures where the sentence would fold (`sell.figureLine`) in the sentence's own
    -- font.
    pane.detailProbe = UI.Label(card or host, { font = "small", wrap = true, maxLines = 8,
        width = 1 })
    call(pane.detailProbe, "Hide")
    if card ~= nil then
        function card.ContentHeight()
            local h = pane.detail and pane.detail:ContentHeight() or 0
            if h <= 0 then return 0 end
            return h + 2 * pad
        end
        -- The stack gives a measured child its width before it asks for its height, so the sentence
        -- is folded again here.
        function card.SetTextWidth(_, width)
            if pane.detail == nil or tonumber(width) == nil then return false end
            local inside = width - 2 * inset
            if inside ~= pane.detailWidth then
                pane.detailWidth = inside
                call(pane, "SayDetail")
            end
            return pane.detail:SetTextWidth(inside)
        end
        call(card, "Hide")
        pane:Add(card, { measure = true, gap = "md" })
    elseif pane.detail ~= nil then
        pane:Add(pane.detail, { measure = true, gap = "md" })
    end

    -- How many sales a full history could not keep, and what to do.
    pane.full = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    pane:Add(pane.full, { measure = true, gap = "md" })

    -- The clear press takes only what the range on screen does not show, or everything under All,
    -- and its caption names scope and count. It turns to the danger kind while armed.
    local paintClear
    local pressHeight = themeRow("bar", 24)
    local foot = UI.Frame(host, { height = pressHeight })
    pane.foot = foot
    pane.clear = UI.Button(foot, {
        kind = "secondary", width = CLEAR_MIN_WIDTH, height = pressHeight,
        tooltipKey = "VENDOR_CLEAR_TIP", tooltipFallback = TEXT.clearTip(),
        point = { "RIGHT", foot, "RIGHT", 0, 0 },
        onClick = function()
            -- Two presses: the first arms, the second clears. The second counts only after "Press
            -- again" has shown a moment, and not for long.
            local scope = pane.clearScope
            if scope == nil then return end
            local now = frameNow()
            local armedAt = pane.clearArmed and pane.clearArmedAt or nil
            local age = (armedAt and now) and (now - armedAt) or nil
            -- Counted afresh on every press, so it clears exactly the sales its caption counted, or
            -- nothing.
            local count = owner:VendorHistoryClearCount(scope.before)
            if count == 0 then
                pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
                paintClear()
            elseif pane.clearArmed and age ~= nil and age < CLEAR_CONFIRM_MIN_SECONDS then
                return
            elseif pane.clearArmed and count == pane.clearArmedCount and (age == nil
                or age <= CLEAR_CONFIRM_MAX_SECONDS) then
                pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
                -- The rows are renumbered, so the selection is dropped; it would otherwise move to
                -- another sale.
                pane.selected = nil
                local wasFull = owner:VendorHistorySummary().refused > 0
                local _, removed = owner:VendorHistoryClear(scope.before)
                pane.cleared = { count = tonumber(removed) or count, wasFull = wasFull }
                pane:Refresh()
                tellHost()
            else
                -- A first press, a late one, or a count that changed since the arming: the new
                -- count is shown and a further press is needed.
                pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = true, now, count
                UI.ExpireConfirmation(pane, CLEAR_CONFIRM_MAX_SECONDS, pane.DisarmClear)
                if count == 1 then
                    countedCaption(pane.clear, "VENDOR_CLEAR_AGAIN_ONE",
                        "Press again to clear 1 sale",
                        BBB.LocaleLabel("VENDOR_CLEAR_AGAIN_ONE", "Press again to clear 1 sale"))
                else
                    countedCaption(pane.clear, "VENDOR_CLEAR_AGAIN_MANY",
                        "Press again to clear %d sales",
                        BBB.FormatLabel("VENDOR_CLEAR_AGAIN_MANY", "Press again to clear %d sales",
                            count))
                end
                call(pane.clear, "SetKind", "danger")
            end
        end,
    })
    pane.kept = UI.Label(foot, {
        font = "small", color = "text.low",
        point = { { "LEFT", foot, "LEFT", 0, 0 }, { "RIGHT", pane.clear or foot,
            pane.clear and "LEFT" or "RIGHT", -8, 0 } },
    })
    -- Takes no room when there is no count to say and nothing to clear.
    function foot.ContentHeight()
        if pane.keptText == nil and call(pane.clear, "IsShown") ~= true then return 0 end
        return pressHeight
    end
    pane:Add(foot, { measure = true })

    paintClear = function()
        local clear = pane.clear
        if clear == nil then return end
        -- Every paint disarms the press, so the armed look goes too.
        call(clear, "SetKind", "secondary")
        local before = pane.since
        local held = owner:VendorHistorySummary().held
        local count = owner:VendorHistoryClearCount(before)
        pane.clearScope = { before = before }
        if held == 0 or count == 0 then
            call(clear, "Hide")
            return
        end
        call(clear, "Show")
        call(clear, "SetReason", nil)
        if before == nil and count == 1 then
            countedCaption(clear, "VENDOR_CLEAR_ALL_ONE", TEXT.clearAllOne())
        elseif before == nil then
            countedCaption(clear, "VENDOR_CLEAR_ALL", "Clear all %d sales",
                BBB.FormatLabel("VENDOR_CLEAR_ALL", "Clear all %d sales", count))
        elseif count == 1 then
            countedCaption(clear, "VENDOR_CLEAR_OLDER_ONE", TEXT.clearOlderOne())
        else
            countedCaption(clear, "VENDOR_CLEAR_OLDER", "Clear %d older sales",
                BBB.FormatLabel("VENDOR_CLEAR_OLDER", "Clear %d older sales", count))
        end
    end

    -- An armed clear must not outlive its moment, or one stray press later would wipe the history.
    local function disarmClear()
        if not pane.clearArmed then return end
        pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
        paintClear()
    end
    pane.DisarmClear = disarmClear

    -- For a full history when clearing the range on screen would free nothing: the longest range
    -- that leaves a sale out, so the clear takes the fewest, else All.
    function pane.FreeingRange(now)
        for i = #RANGES, 1, -1 do
            local range = RANGES[i]
            if range.seconds ~= nil and range.id ~= pane.range and now ~= nil
                and owner:VendorHistoryClearCount(now - range.seconds) > 0 then
                return range
            end
        end
        for _, range in ipairs(RANGES) do
            if range.seconds == nil then return range end
        end
        return nil
    end

    -- Names the one reading, or each source's oldest, or why the column is empty. Returns whether
    -- the age counts seconds.
    local function paintSource()
        local rows, quotes = pane.rows or {}, pane.quotes or {}
        local sourceText, ticking = nil, false
        if #rows > 0 then
            if #quotes > 0 then
                local text, tick, single = ageSummary(owner, quotes)
                ticking = tick
                if text ~= nil and single then
                    sourceText = BBB.FormatLabel("VENDOR_VALUES_SOURCE",
                        "Auction now: min buyout or market value · %s", text)
                elseif text ~= nil then
                    sourceText = BBB.FormatLabel("VENDOR_VALUES_OLDEST",
                        "Auction now: min buyout or market value · oldest price: %s",
                        text)
                end
            elseif pane.closed then
                sourceText = TEXT.closed()
            end
        end
        say(pane.source, sourceText)
        -- Shown while empty too, since it keeps its line's height.
        call(pane.source, "Show")
        return ticking
    end

    -- The tick's repaint of the lines that carry an age, from figures already read. If prices were
    -- switched off since, the whole tab repaints so the figures go.
    function pane:PaintAges()
        local first = pane.quotes and pane.quotes[1] or nil
        if first ~= nil and callable(owner.ItemPriceQuote)
            and owner:ItemPriceQuote(first.itemId) == nil then
            pane:Refresh()
            return false
        end
        local ticking = paintSource()
        if pane:PaintDetail() then ticking = true end
        return ticking
    end

    -- A figure that would be split by the fold starts the next line instead, with the bracket
    -- before it.
    function pane:SayDetail()
        local parts = pane.detailParts
        if parts == nil then return say(pane.detail, nil) end
        local text = parts[1]
        for i = 2, #parts, 2 do
            local head, glued = text:match("^(.-)(%S*)$")
            local after = parts[i + 1] or ""
            local line = sell.figureLine(pane.detailProbe, pane.detailWidth,
                { head, glued .. parts[i], after })
            text = type(line) == "string" and line or (text .. parts[i] .. after)
        end
        say(pane.detail, text)
    end

    --- Returns whether the sentence's age counts seconds.
    function pane:PaintDetail()
        local row = pane.selected
        if row == nil then
            pane.detailParts = nil
            say(pane.detail, nil)
            call(pane.detailCard, "Hide")
            call(pane, "Reflow")
            return false
        end
        local name = row.name or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", row.itemId)
        -- Figures go in as marks, so the sentence can be split into words and figures afterwards.
        local figures = { coins(owner, row.totalCopper) or "?", coins(owner, row.unitCopper) or "?" }
        local parts = {}
        if row.merchantText then
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_SOLD_AT",
                "%s ×%d sold to %s for %s (%s each).", name, row.qty, row.merchantText,
                sell.MARK .. "1", sell.MARK .. "2")
        else
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_SOLD",
                "%s ×%d sold for %s (%s each).", name, row.qty, sell.MARK .. "1",
                sell.MARK .. "2")
        end
        local ticking = false
        if row.bound then
            parts[#parts + 1] = label("VENDOR_DETAIL_BOUND",
                "It was bound, so it could not have been listed on the auction house.")
        elseif row.auction ~= nil then
            local age = figureAge(owner, row.quote, row.basis)
            ticking = figureTicks(owner, row.quote, row.basis)
            if row.anyVariant then
                age = BBB.FormatLabel("VENDOR_TOTALS_JOIN", "%s · %s",
                    label("MARKET_ANY_VARIANT", "any variant"), age or "?")
            end
            figures[3] = coins(owner, row.auction) or "?"
            figures[4] = coins(owner, row.auctionUnit) or "?"
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_AUCTION",
                "On the auction house now: %s (%s each; %s).", sell.MARK .. "3",
                sell.MARK .. "4", age or "?")
        end
        if not row.boughtBack and pane.inBuyback and pane.inBuyback[row.index] then
            parts[#parts + 1] = TEXT.buybackPointer()
        end
        local marked, split, at = table.concat(parts, " "), {}, 1
        while true do
            local from, to, n = marked:find(sell.MARK .. "(%d)", at)
            if from == nil then break end
            split[#split + 1] = marked:sub(at, from - 1)
            split[#split + 1] = figures[tonumber(n)] or "?"
            at = to + 1
        end
        split[#split + 1] = marked:sub(at)
        pane.detailParts = split
        pane:SayDetail()
        call(pane.detailCard, "Show")
        call(pane, "Reflow")
        return ticking
    end

    function pane:PaintTotals()
        -- Totals of the sales listed now, so a search has its own. A sale bought back is listed but
        -- not counted.
        local sold, items, auction, standing, standingPriced, back = 0, 0, 0, 0, 0, 0
        local provider = pane.provider
        for _, id in ipairs(provider.index or {}) do
            local row = provider.rows[id] or {}
            if row.boughtBack then
                back = back + 1
            elseif row.totalCopper ~= nil then
                standing = standing + 1
                sold = sold + row.totalCopper
                items = items + row.qty
                if row.auction ~= nil then
                    auction = auction + row.auction
                    standingPriced = standingPriced + 1
                end
            end
        end
        -- A switched-off history and an empty range say so here and show no figure.
        local words, soldTotal, auctionTotal = nil, nil, nil
        if BBB.VENDOR_HISTORY_ENABLED == false then
            words = TEXT.off()
        elseif standing > 0 then
            if standing == 1 then
                words = label("VENDOR_TOTALS_ONE", "Total: 1 sale")
            else
                words = BBB.FormatLabel("VENDOR_TOTALS", "Total: %d sales, %d items",
                    standing, items)
            end
            soldTotal = sold
            if standingPriced > 0 then
                auctionTotal = auction
                -- An auction total over only some of the sales says over how many.
                if standingPriced < standing then
                    words = BBB.FormatLabel("VENDOR_TOTALS_JOIN", "%s · %s", words,
                        BBB.FormatLabel("VENDOR_TOTALS_PRICED", "%d of %d priced",
                            standingPriced, standing))
                end
            end
        end
        -- So "8 sales" in the title over "7 sales" here explains itself.
        if back > 0 and BBB.VENDOR_HISTORY_ENABLED ~= false then
            local note = BBB.FormatLabel("VENDOR_TOTALS_BACK", "%d bought back, not counted", back)
            words = words ~= nil and BBB.FormatLabel("VENDOR_TOTALS_JOIN", "%s · %s", words, note)
                or note
        end
        totals.soldCopper, totals.auctionCopper = soldTotal, auctionTotal
        if totals.label ~= nil then
            if words ~= nil then
                totals.label:SetResolver(function() return words end)
            else
                totals.label:Clear()
            end
        end
        call(totals, (words ~= nil or soldTotal ~= nil) and "Show" or "Hide")
        pane:PlaceTotals()
    end

    -- One closure for the pane's life, for the price retraction.
    local function refreshPane() pane:Refresh() end

    function pane:Refresh()
        pane.built = true
        pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
        local since = nil
        local now = serverNow(owner)
        for _, range in ipairs(RANGES) do
            if range.id == pane.range and range.seconds and now then since = now - range.seconds end
        end
        -- The clear press uses the same cutoff as the list, so it forgets exactly the sales the
        -- list does not show.
        pane.since = since
        local rows, quotes, priced = valuedRows(owner, since)
        pane.rows, pane.quotes = rows, quotes
        -- "No prices" only when that is the reason, asked about an item the tab already lists.
        pane.closed = #rows > 0 and priced == 0 and callable(owner.ItemPriceQuote)
            and owner:ItemPriceQuote(rows[1].itemId) == nil
        -- From the buyback list itself, so the Buyback pointer never names a sale that has scrolled
        -- off it.
        pane.inBuyback = owner:VendorBuybackRows()
        local selectedIndex = pane.selected and pane.selected.index or nil
        pane.selected = nil
        local summary = owner:VendorHistorySummary()
        -- The list's empty state reads this while it paints, so it is set before the rows are.
        pane.rangeEmpty = #rows == 0 and summary.held > 0
        pane.provider.columns = noPricePool(owner) and HISTORY_COLUMNS_UNPRICED
            or HISTORY_COLUMNS
        -- The list sends its search again here. It is not the player's typing, so the host is not
        -- told.
        pane.refreshing = true
        pane.provider:Fill(rows)
        if pane.list then pane.list:SetProvider(pane.provider) end
        pane.refreshing = nil
        local ordinal = nil
        for i, row in ipairs(rows) do
            if row.index == selectedIndex then ordinal, pane.selected = i, row end
        end
        if pane.list and callable(pane.list.SetSelection) then
            pane.mirroring = true
            pane.list:SetSelection(ordinal and { ordinal } or {})
            pane.mirroring = nil
        end

        pane:PaintTotals()
        local ticking = paintSource()
        -- Says how many kept sales the range leaves out. With none left out, the header's count
        -- already says it all.
        local held = summary.held
        local older = math.max(0, held - #rows)
        local kept = nil
        if older > 0 then
            kept = BBB.FormatLabel("VENDOR_KEPT_OLDER",
                "%d sales kept on this character, %d of them older than this range.",
                held, older)
        end
        pane.keptText = kept
        local full = nil
        local refused = summary.refused
        -- When this range already shows every sale kept, the clear press below has nothing to
        -- clear, so the sentence names a range that does.
        local range = nil
        if refused > 0 and owner:VendorHistoryClearCount(since) == 0 then
            range = pane.FreeingRange(now)
        end
        if refused > 0 then pane.cleared = nil end
        if range ~= nil and refused == 1 then
            full = BBB.FormatLabel("VENDOR_REFUSED_RANGE_ONE",
                "1 more was not recorded because the history is full. Choose %s above, then clear the older sales to record again.",
                range.text())
        elseif range ~= nil then
            full = BBB.FormatLabel("VENDOR_REFUSED_RANGE",
                "%d more were not recorded because the history is full. Choose %s above, then clear the older sales to record again.",
                refused, range.text())
        elseif refused == 1 then
            full = label("VENDOR_REFUSED_ONE",
                "1 more was not recorded because the history is full; clear the older sales below to record again.")
        elseif refused > 1 then
            full = BBB.FormatLabel("VENDOR_REFUSED",
                "%d more were not recorded because the history is full; clear the older sales below to record again.",
                refused)
        elseif pane.cleared ~= nil then
            -- The clear's own outcome, said until the player moves on.
            local count, wasFull = pane.cleared.count, pane.cleared.wasFull
            if wasFull and count == 1 then
                full = label("VENDOR_CLEARED_FULL_ONE", "Cleared 1 sale; new sales are kept again.")
            elseif wasFull then
                full = BBB.FormatLabel("VENDOR_CLEARED_FULL",
                    "Cleared %d sales; new sales are kept again.", count)
            elseif count == 1 then
                full = label("VENDOR_CLEARED_ONE", "Cleared 1 sale.")
            else
                full = BBB.FormatLabel("VENDOR_CLEARED", "Cleared %d sales.", count)
            end
        end
        say(pane.full, full)
        if pane.kept then pane.kept:SetResolver(function() return kept end) end
        paintClear()
        if pane:PaintDetail() then ticking = true end
        -- Ages that tick repaint themselves, so the retraction's slower repaint can leave an
        -- open-ended source alone.
        if #quotes > 0 and callable(UI.ArmPriceRetraction) then
            UI.ArmPriceRetraction(pane, refreshPane, ticking)
        elseif callable(UI.StandDownPriceRetraction) then
            UI.StandDownPriceRetraction(pane)
        end
        if ticking then
            tickAges(pane, function() return pane:PaintAges() end)
        else
            pane._ageGeneration = (pane._ageGeneration or 0) + 1
        end
        call(pane, "Reflow")
        return #rows
    end

    function pane:MetaText()
        pane.metaSaid = headWords()
        return pane.metaSaid
    end

    function pane:SearchBox() return pane.list and pane.list.search or nil end

    -- A sale repaints the visible tab. A clear's outcome line goes with the next change.
    listen(function()
        pane.cleared = nil
        local ok, shown = pcall(pane.IsVisible, pane)
        if ok and shown then pane:Refresh() end
    end)
    -- Every show reads again: a hidden tab hears no sale, and the retraction stands down there, so
    -- prices may have opened or closed meanwhile.
    hook(pane, "OnShow", function()
        if pane.built then pane:Refresh() end
    end)
    hook(pane, "OnHide", function()
        pane.cleared = nil
        disarmClear()
    end)
    return pane
end

-- ── The merchant's companion dock ───────────────────────────────────────────
--
-- UI/AHDock.lua mounts it beside the merchant window when `BBB:VendorDockShouldShow` answers true.

-- A row names its item with the count, then the whole stack's Vendor and Auction figures. A total
-- without its count reads as a unit price, so a long name is cut before the count ("Elixir of
-- Sup... ×20"). The item column's floor is a ten-letter name with the widest count. The Vendor
-- figure gives way only where that floor does not fit beside both figures. The separate stacks
-- ("(20 + 7)") are dropped before they cost a column or a letter of the name.
local WORTH_SAMPLE = "Copper Ore"
local ELLIPSIS = "..."

-- One resolver reads this slot, so measuring builds no closure.
local fitting = ""
local function fittingText() return fitting end

-- `lead`, the longest start of `text` that fits `room` with the ellipsis and `after`, cut between
-- characters. Nil where not even `least` characters fit.
local function cutWords(provider, lead, text, after, least, room)
    local stops = {}
    for i = 1, #text do
        local nextByte = text:byte(i + 1)
        if nextByte == nil or nextByte < 0x80 or nextByte > 0xBF then stops[#stops + 1] = i end
    end
    local best, lo, hi = nil, math.min(least, #stops), #stops
    while lo >= 1 and lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local words = lead .. text:sub(1, stops[mid]):gsub("%s+$", "") .. ELLIPSIS .. after
        if provider:measure(words) <= room then
            best, lo = words, mid + 1
        else
            hi = mid - 1
        end
    end
    return best
end

-- The count's words alone where no part of the name fits.
local function fitWords(provider, name, count, room)
    return cutWords(provider, "", name, count, 1, room) or count:match("^%s*(.-)$")
end

-- The fewest characters of the item's name a WoW Forever version's row keeps.
local VERSION_LEAST = 4

local function baseStart(base, n)
    local chars, i = 0, 0
    while i < #base and chars < n do
        i = i + 1
        local nextByte = base:byte(i + 1)
        if nextByte == nil or nextByte < 0x80 or nextByte > 0xBF then chars = chars + 1 end
    end
    return (base:sub(1, i):gsub("%s+$", ""))
end

-- What a dock row's Auction cell draws: "kept" (a kept row's word where the Vendor column that
-- holds it has given way, `vendorAway`), "bound" (Bound gear no auction can take says so in the
-- one word its row does not show), "seen" (a row named on its variant's last sighting says so in
-- words, never as a figure of the piece), "blank" (a junk row makes no auction claim, nor a row to
-- buy that nothing prices, nor any other kept row), else "figure" and its copper: the stack after
-- the house's cut, the figure both lists weigh against the vendor's (the Classic dock's rows carry
-- none, and draw the quote's own).
local function auctionDrawn(record, vendorAway)
    if record.kept == true then return vendorAway and "kept" or "blank" end
    if record.rule == "bound" then return "bound" end
    if record.seenUnit ~= nil then return "seen" end
    if record.auctionTotal == nil and (record.rule == "junk" or record.rule == "buy") then return "blank" end
    return "figure", record.auctionNet or record.auctionTotal
end

local function makeWorthProvider(host)
    local provider = { rows = {}, index = {}, names = {}, counts = {}, tails = {}, least = {},
        fits = {}, stacked = {}, plain = {}, bare = {} }
    provider.probe = UI.Label(host, { font = "body" })
    call(provider.probe, "Hide")
    -- With a WoW Forever version listed, the floor also holds that row's shortest words: the start
    -- of its item, the version's words whole and the count.
    local function floorSample(measure)
        local widest, width = "", 0
        for i = 1, #provider.rows do
            local count = provider.counts[provider:keyAt(i)]
            local each = count ~= nil and measure(count) or 0
            if each > width then widest, width = count, each end
        end
        local sample, most = WORTH_SAMPLE .. widest, nil
        for i = 1, #provider.rows do
            local key = provider:keyAt(i)
            local tails = provider.tails[key]
            if tails ~= nil then
                most = most or measure(sample)
                local words = baseStart(provider.names[key], VERSION_LEAST) .. ELLIPSIS .. " "
                    .. tails[#tails] .. provider.counts[key]
                local each = measure(words)
                if each > most then sample, most = words, each end
            end
        end
        return sample
    end
    local itemColumn = { key = "item", titleId = "ITEM", cell = "item", flex = true,
        sample = floorSample, sortable = false }
    local vendorColumn = { key = "vendor", titleKey = "VENDOR_COL_VENDOR_PAYS",
        titleFallback = "Vendor", cell = "money", sortable = false }
    -- Retail and WoW Forever show the stack after the house's cut, which the heading's hover says.
    local auctionColumn = { key = "auction", titleKey = "VENDOR_COL_AUCTION_DOCK",
        titleFallback = "Auction", cell = "money", hint = sell.offered() and TEXT.auctionCut or nil,
        sortable = false }
    local worthVendor = { key = "vendor", titleKey = "VENDOR_COL_VENDOR_PAYS",
        titleFallback = "Vendor", cell = "money", dropOrder = 1, sortable = false }
    provider.worthColumns = { itemColumn, worthVendor, auctionColumn }
    -- Here the Auction column gives way first and Vendor, what the sale brings, stays. Auction is
    -- not drawn where no row has a figure. Each list needs its own item column because each holds
    -- its own measures (`provider:Fit`).
    local sellItem = { key = "item", titleId = "ITEM", cell = "item", flex = true,
        sample = floorSample, sortable = false }
    local sellAuction = { key = "auction", titleKey = "VENDOR_COL_AUCTION_DOCK",
        titleFallback = "Auction", cell = "money", dropOrder = 1, hint = TEXT.auctionCut,
        sortable = false }
    provider.sellColumns = { sellItem, vendorColumn, sellAuction }
    provider.junkColumns = { sellItem, vendorColumn }
    -- The list to buy: what he asks for each line, and what as many cost at auction, before any cut.
    local buyItem = { key = "item", titleId = "ITEM", cell = "item", flex = true, sample = floorSample,
        sortable = false }
    local buyVendor = { key = "vendor", titleKey = "VENDOR_COL_VENDOR_PAYS", titleFallback = "Vendor",
        cell = "money", sortable = false }
    local buyAuction = { key = "auction", titleKey = "VENDOR_COL_AUCTION_DOCK", titleFallback = "Auction",
        cell = "money", dropOrder = 1, sortable = false }
    provider.buyColumns = { buyItem, buyVendor, buyAuction }
    provider.buyPlain = { buyItem, buyVendor }
    provider.columns = provider.worthColumns
    provider.cache = UI.RowCache(provider.columns)
    local function mostDrawn(drawn)
        local most = nil
        for _, row in ipairs(provider.rows) do
            local kind, copper = drawn(row)
            copper = kind == "figure" and tonumber(copper) or nil
            if copper ~= nil and (most == nil or copper > most) then most = copper end
        end
        return most
    end
    local function vendorDrawn(row)
        if row.kept == true then return "kept" end
        return "figure", row.vendorTotal
    end
    local function vendorMost() return mostDrawn(vendorDrawn) end
    local function auctionMost() return mostDrawn(auctionDrawn) end
    local function vendorWords()
        for _, row in ipairs(provider.rows) do
            if vendorDrawn(row) == "kept" then return TEXT.kept() end
        end
        return nil
    end
    local function auctionWords(measure)
        -- A Worth more row (it has no `rule`) counts Kept here too: that list can give Vendor up,
        -- and which column holds the word must move no column.
        local widest, most = nil, 0
        for _, row in ipairs(provider.rows) do
            local kind = auctionDrawn(row, row.rule == nil)
            local text = (kind == "bound" and TEXT.bound()) or (kind == "seen" and TEXT.seenCell())
                or (kind == "kept" and TEXT.kept()) or nil
            local width = text ~= nil and measure(text) or 0
            if width > most then widest, most = text, width end
        end
        return widest
    end
    local fitted = {
        sell = { held = "sellHeld", item = sellItem, vendor = vendorColumn, auction = sellAuction },
        worth = { held = "worthHeld", item = itemColumn, vendor = worthVendor,
            auction = auctionColumn },
        buy = { held = "buyHeld", item = buyItem, vendor = buyVendor, auction = buyAuction },
    }
    -- BOTH LISTS' MONEY COLUMNS TAKE THEIR OWN FIGURES' ROOM (Retail and WoW Forever), not the
    -- worst case of any amount, so the Auction figure that says why a row is listed stands
    -- wherever the item's floor leaves it room, and the names keep the room the figures do
    -- not use. A word a cell draws in a figure's place (Bound, Last seen, Kept) is measured
    -- beside the figures, and the coins at their named size, the size the client draws them at
    -- in a table. Every measure holds for the showing named `key` (the visit): a sale that
    -- shrinks a count or a figure moves no column. `list` is "sell", "worth" or "buy"; a nil `key`:
    -- none, as on the Classic dock.
    function provider:Fit(list, key)
        local set, fit = fitted[list], key ~= nil
        set.vendor.figures = fit and vendorMost or nil
        set.vendor.sample = fit and vendorWords or nil
        set.auction.figures = fit and auctionMost or nil
        set.auction.sample = fit and auctionWords or nil
        set.vendor.coinRoom = fit and 1 or nil
        set.auction.coinRoom = set.vendor.coinRoom
        local held = self[set.held]
        if key == nil then
            held = nil
        elseif held == nil or held.key ~= key then
            held = { key = key, measures = {} }
        end
        self[set.held] = held
        local measures = held and held.measures or nil
        set.item.hold, set.vendor.hold, set.auction.hold = measures, measures, measures
    end
    -- For a changed text scale or the next showing. Returns whether anything was held.
    function provider:ForgetHeld()
        local any = false
        for _, set in pairs(fitted) do
            local held = self[set.held]
            if held ~= nil then
                for slot in pairs(held.measures) do held.measures[slot] = nil end
                held.words, held.wordsWidth, any = nil, nil, true
            end
        end
        return any
    end
    -- The list to sell's stable id, else the row's place.
    function provider:keyAt(i)
        local row = self.rows[i]
        return row ~= nil and row.id or i
    end
    function provider:count() return #self.index end
    function provider:idFor(i) return self:keyAt(self.index[i]) end
    function provider:HasId(id)
        for i = 1, #self.rows do
            if self:keyAt(i) == id then return true end
        end
        return false
    end
    function provider:measure(text)
        fitting = text
        call(self.probe, "SetResolver", fittingText)
        fitting = ""
        return UI.TextWidth(self.probe, 0)
    end
    -- "×27 (20 + 7)" where the whole row fits, else the count alone.
    function provider:countFor(key, room)
        local stacked = self.stacked[key]
        if stacked == nil then return self.counts[key] end
        if self.bare[key] == nil then
            local plain = self.plain[key]
            self.bare[key] = self:measure(plain:sub(1, #plain - #self.counts[key]) .. stacked)
                > room
        end
        return self.bare[key] and self.counts[key] or stacked
    end
    -- A version row cut to `room` with `t` of its version words; nil where it does not fit.
    function provider:versionCut(key, t, room)
        return cutWords(self, "", self.names[key],
            " " .. self.tails[key][t] .. self:countFor(key, room), VERSION_LEAST, room)
    end

    -- Keeps the version's words whole, else as few as still tell it from the item's other rows,
    -- else the start of both parts.
    function provider:versionWords(key, room)
        local cuts, tails = self:versionCuts(key, room), self.tails[key]
        for k = 1, #cuts do
            if cuts[k] and (k > #tails or k <= #tails - self.least[key] + 1) then
                return cuts[k]
            end
        end
        return nil
    end
    -- In the order they are given up: fewer version words with more of the item's name, then the
    -- last resorts. False where a cut does not fit.
    function provider:versionCuts(key, room)
        local tails, out = self.tails[key], {}
        for t = #tails, 1, -1 do out[#out + 1] = self:versionCut(key, t, room) or false end
        for n = VERSION_LEAST, 1, -1 do
            out[#out + 1] = cutWords(self, baseStart(self.names[key], n) .. ELLIPSIS .. " ",
                tails[self.least[key]], self:countFor(key, room), 1, room) or false
        end
        return out
    end
    -- Rows at `group` draw the same words, so they are recut until they differ from each other and
    -- from every other row: the same cut for all where one works, else each its own. They stay
    -- alike where the cell has no room.
    function provider:apart(group, room, fits)
        local members, cuts, most = {}, {}, 0
        for g, i in ipairs(group) do
            local key = self:keyAt(i)
            members[key], cuts[g] = true, self:versionCuts(key, room)
            if #cuts[g] > most then most = #cuts[g] end
        end
        local function drawn(words, besides)
            for j = 1, #self.rows do
                local other = self:keyAt(j)
                if fits[other] == words and not besides[other] then return true end
            end
            return false
        end
        for k = 1, most do
            local seen, ok = {}, true
            for g = 1, #group do
                local words = cuts[g][k]
                if not words or seen[words] or drawn(words, members) then
                    ok = false
                    break
                end
                seen[words] = true
            end
            if ok then
                for g, i in ipairs(group) do fits[self:keyAt(i)] = cuts[g][k] end
                return
            end
        end
        for g, i in ipairs(group) do
            local key = self:keyAt(i)
            for _, words in ipairs(cuts[g]) do
                if words and not drawn(words, { [key] = true }) then
                    fits[key] = words
                    break
                end
            end
        end
    end
    -- Fits every row at once, because a version row whose words equal another's must be recut.
    function provider:fitAll(room)
        local fits = {}
        for i = 1, #self.rows do
            local key = self:keyAt(i)
            local words, count = self.cache:Get(i, "item"), self.counts[key]
            if words ~= nil and count ~= nil and self:measure(words) > room then
                count = self:countFor(key, room)
                local alone = count ~= self.stacked[key] and self.plain[key] or nil
                if alone ~= nil and self:measure(alone) <= room then
                    words = alone
                elseif self.tails[key] ~= nil then
                    words = self:versionWords(key, room)
                        or fitWords(self, self.names[key], count, room)
                else
                    words = fitWords(self, self.names[key], count, room)
                end
            end
            fits[key] = words or false
        end
        for i = 1, #self.rows do
            local key = self:keyAt(i)
            local group, alike = {}, 0
            for j = 1, #self.rows do
                local other = self:keyAt(j)
                if fits[other] == fits[key] then
                    alike = alike + 1
                    if self.tails[other] ~= nil then group[#group + 1] = j end
                end
            end
            if alike > 1 and group[1] == i then self:apart(group, room, fits) end
        end
        self.fits = fits
    end
    -- Kept per row until the room or the rows change.
    function provider:fitted(position, room)
        if self.fitRoom ~= room then
            self.fitRoom, self.fits, self.bare = room, {}, {}
            if self.versioned and self.probe then self:fitAll(room) end
        end
        local key = self:keyAt(position)
        local words = self.fits[key]
        if words ~= nil then return words or nil end
        words = self.cache:Get(position, "item")
        local count = self.counts[key]
        if words ~= nil and count ~= nil and self.probe and self:measure(words) > room then
            count = self:countFor(key, room)
            local alone = count ~= self.stacked[key] and self.plain[key] or nil
            if alone ~= nil and self:measure(alone) <= room then
                words = alone
            else
                words = fitWords(self, self.names[key], count, room)
            end
        end
        self.fits[key] = words
        return words
    end
    -- A scale change lays the list out without binding it again, so the next bind measures afresh.
    function provider:Refit() self.fitRoom = nil end
    -- Draws money without its spaces where those spaces would cut a row's words.
    function provider:HoldWords()
        local list = self.list
        if list == nil or not callable(list.HoldMoneyTight) then return end
        local widest, most = nil, -1
        for i = 1, #self.index do
            local words = self.cache:Get(i, "item")
            local width = type(words) == "string" and self.probe and self:measure(words) or -1
            if width > most then widest, most = words, width end
        end
        -- The widest words hold for the whole showing, like the list's other measures.
        local held = self.sellHeld
        if self.columns == self.worthColumns then
            held = self.worthHeld
        elseif self.columns == self.buyColumns or self.columns == self.buyPlain then
            held = self.buyHeld
        end
        if held ~= nil and widest ~= nil then
            if held.words ~= nil and held.wordsWidth > most then
                widest = held.words
            else
                held.words, held.wordsWidth = widest, most
            end
        end
        local room, need = tonumber((call(list, "GetWidth"))), nil
        if widest ~= nil and room ~= nil and room > 0 and callable(UI.ListDeclaredWidth) then
            local set = {}
            for _, column in ipairs(self.columns) do
                if column.key == "item" then
                    set[#set + 1] = { key = "item", titleId = column.titleId, cell = "item",
                        sample = widest }
                elseif call(list, "ColumnShown", column.key) ~= false then
                    set[#set + 1] = column
                end
            end
            need = tonumber((select(2, pcall(UI.ListDeclaredWidth, set))))
        end
        list:HoldMoneyTight(need ~= nil and need > room)
    end
    function provider:bind(row, i)
        local position = self.index[i]
        local cells = row.cells
        local record = position and self.rows[position] or nil
        if cells == nil or record == nil then return end
        local item = cells.item
        if item then
            -- The cell writes the client's name past the label's own latch, so the label may think
            -- it still shows these words while the screen shows the bare name. It is cleared first.
            -- A listed item is cached, so no late load redraws the name.
            local words = self.cache:Get(position, "item")
            item:SetItem(record.itemId, record.quality, words)
            -- The hover is that version's or piece's own tooltip, not the plain item's.
            call(item, "SetExactLink", (record.variant ~= nil or record.rule == "bound")
                and record.link or nil)
            local name = item.text
            local list = self.list
            if words ~= nil and list ~= nil and callable(item.NameInset) then
                local width = tonumber(list:ColumnWidth("item"))
                if width ~= nil then words = self:fitted(position, width - item:NameInset()) end
            end
            if words ~= nil and name ~= nil and call(name, "GetText") ~= words then
                call(name, "Clear")
                call(name, "SetUntrusted", words)
            end
            -- A kept row, and one the auction house sells for less: its name and icon muted. Set on
            -- every bind: rows are pooled.
            call(item, "SetMuted", record.kept == true or record.dearer == true)
        end
        -- Every cell is set on every bind: pooled rows move between the two lists.
        if cells.vendor then
            local vendorWord = vendorDrawn(record)
            call(cells.vendor, "SetInk", (vendorWord == "kept" or record.dearer) and "text.low" or "text.hi")
            if vendorWord == "kept" then
                cells.vendor:SetResolver(TEXT.kept)
            else
                cells.vendor:SetCopper(record.vendorTotal)
            end
        end
        -- Muted when the figure is the item's, not the version's own.
        local quote = record.quote
        call(cells.auction, "SetInk", (record.variant ~= nil and type(quote) == "table"
            and quote.variantExact ~= true) and "text.low" or "text.hi")
        local drawn, copper = auctionDrawn(record, call(self.list, "ColumnShown", "vendor") == false)
        if cells.auction and drawn == "kept" then
            call(cells.auction, "SetInk", "text.low")
            cells.auction:SetResolver(TEXT.kept)
        elseif cells.auction and drawn == "bound" then
            call(cells.auction, "SetInk", "text.low")
            cells.auction:SetResolver(TEXT.bound)
        elseif cells.auction and drawn == "seen" then
            call(cells.auction, "SetInk", "text.low")
            cells.auction:SetResolver(TEXT.seenCell)
        elseif cells.auction and drawn == "blank" then
            cells.auction:Clear()
        elseif cells.auction then
            cells.auction:SetCopper(copper)
        end
    end
    function provider:setFilter() return true end
    -- A line to buy says on its hover what needs it.
    function provider:hoverLines(_, i, write)
        local record = self.index[i] and self.rows[self.index[i]] or nil
        if record ~= nil and record.rule == "buy" then BBB:MerchantBuyWhy(record, write) end
    end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        self.names, self.counts, self.tails, self.least, self.fitRoom = {}, {}, {}, {}, nil
        self.stacked, self.plain, self.bare = {}, {}, {}
        self.versioned = false
        for i, row in ipairs(self.rows) do
            local name = row.name and BBB.SafeEcho(row.name, NAME_BYTES)
                or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", row.itemId)
            local stacks = sell.stacksDrawn(row)
            local plain = row.of ~= nil
                and BBB.FormatLabel("VENDOR_DOCK_ITEM_OF", "%s ×%d of %d", name, row.qty, row.of)
                or BBB.FormatLabel("VENDOR_DOCK_ITEM_COUNT", "%s ×%d", name, row.qty)
            local words = stacks ~= nil
                and BBB.FormatLabel("VENDOR_DOCK_ITEM_STACKS", "%s ×%d (%s)", name, row.qty,
                    stacks)
                or plain
            memo(self.cache, i, "item", words)
            -- The count's words are what follows the name; a translation that does not start with
            -- the name is never cut.
            if type(plain) == "string" and plain:sub(1, #name) == name and #plain > #name then
                local key = self:keyAt(i)
                self.names[key], self.counts[key] = name, plain:sub(#name + 1)
                if words ~= plain and type(words) == "string" and words:sub(1, #name) == name then
                    self.stacked[key], self.plain[key] = words:sub(#name + 1), plain
                end
                -- A version's own words ("of the Bear") tell two rows of one item apart, so a cut
                -- keeps them and shortens the item's name.
                local base = row.variant ~= nil and row.link ~= nil and itemFacts(row.itemId)
                local own = {}
                if base and #name > #base and name:sub(1, #base) == base then
                    for word in name:sub(#base + 1):gmatch("%S+") do own[#own + 1] = word end
                end
                if #own > 0 then
                    local tails = {}
                    for t = 1, #own do tails[t] = table.concat(own, " ", #own - t + 1) end
                    self.names[key], self.tails[key], self.versioned = base, tails, true
                end
            end
        end
        -- The fewest version words that still tell it from the item's other versions listed.
        for i = 1, #self.rows do
            local key = self:keyAt(i)
            local tails = self.tails[key]
            if tails ~= nil then
                local least = #tails
                for t = #tails, 1, -1 do
                    local shared = false
                    for j = 1, #self.rows do
                        local other = self:keyAt(j)
                        if j ~= i and self.tails[other] ~= nil
                            and self.names[other] == self.names[key] then
                            for _, tail in ipairs(self.tails[other]) do
                                if tail == tails[t] then shared = true end
                            end
                        end
                    end
                    if shared then break end
                    least = t
                end
                self.least[key] = least
            end
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        return #self.rows
    end
    return provider
end

-- An item the player carries, to ask the price surface whether any source is open; nil with empty
-- bags.
local function carriedItemId(bags)
    local _, held = next(bags.byKey)
    return held ~= nil and held.id or nil
end

-- Held while the section is on screen, so its own choice of tab does not override this one.
local function openVendorTab(tab)
    -- The player can hide the Vendor section; its press then stands greyed and says so.
    if callable(UI.SectionReachable) and not UI.SectionReachable("vendor") then return end
    if callable(BBB.ShowUIWindow) and BBB:ShowUIWindow() and callable(UI.WindowFrame) then
        local win = UI.WindowFrame()
        if win and callable(win.Select) then pcall(win.Select, win, "vendor") end
        if callable(BBB.SelectLogisticsTab) then
            pcall(BBB.SelectLogisticsTab, BBB, "vendor", tab, { hold = true })
        end
    end
end

-- ── The list to sell's press (Retail and WoW Forever) ───────────────────────
--
-- One press sells the row's first stack in bag order through VendorAdapter.lua's commit, called
-- inside the player's click. A selection change disarms the press, and only the paint that draws
-- the new line arms it. With no row picked the press is Sell all.
local saleBar = { UID = "local:vendor_sell:", FLIGHT_EVENTS = { "ITEM_LOCK_CHANGED",
    "BAG_UPDATE_DELAYED", "UI_ERROR_MESSAGE" }, TRY_REFUSED = { key = "VENDOR_DOCK_TRY_REFUSED",
    fallback = "The game refused Sell here; right-click the item in your bags." },
    -- The record each uid last handed the game, for the session, so a press left latched can be
    -- checked again.
    named = {} }

-- A sentence about a sale belongs to the stack, never to the row.
function saleBar.lineKey(prepared)
    if type(prepared) ~= "table" then return nil end
    return table.concat({ tostring(prepared.itemId), tostring(prepared.bag),
        tostring(prepared.slot), tostring(prepared.count) }, "|")
end

-- Needs an open visit, or nothing would record the sale.
function saleBar.wanted(container)
    return sell.offered() and container.tab == "sell" and BBB.VENDOR_HISTORY_ENABLED ~= false
        and visit ~= nil and visit.open == true
end

-- Nil where the row's first slot no longer holds the item listed.
function saleBar.stack(owner, row)
    local first = type(row) == "table" and type(row.slots) == "table" and row.slots[1] or nil
    if first == nil or not callable(owner.VendorSaleRead) then return nil end
    local ok, live = saleBar.noted(pcall(owner.VendorSaleRead, owner, first.bag, first.slot))
    if not ok or type(live) ~= "table" or live.itemId ~= row.itemId
        or positive(live.vendorUnit) == nil or positive(live.count) == nil then
        return nil
    end
    return live
end

-- What the press shows and hands to the commit. `verdict` lets the commit check the price over the
-- slot it reads.
function saleBar.prepared(owner, row, live)
    return { taskUid = saleBar.UID .. row.id, bag = live.bag, slot = live.slot,
        itemId = live.itemId, link = live.link, count = live.count,
        vendorUnit = live.vendorUnit, row = row,
        verdict = function(read) return owner:VendorSellVerdict(row, read) end }
end

function saleBar.signature(row, live)
    return table.concat({ row.id, live.bag, live.slot, live.count, live.vendorUnit,
        tostring(live.link), tostring(row.auctionUnit) }, "|")
end

-- "×20 of 47" where the row draws only its whole count, so the line and the row agree. `provider`
-- knows whether the row dropped its stacks.
function saleBar.stackWords(count, row, provider)
    local held = positive(row.qty)
    local alone = sell.stacksDrawn(row) == nil
        or (provider ~= nil and provider.bare[row.id] == true)
    if held ~= nil and held > count and alone then
        return BBB.FormatLabel("VENDOR_DOCK_STACK_OF", "×%d of %d", count, held)
    end
    return tostring(count)
end

function saleBar.rowById(container, id)
    local provider = container.provider
    for i = 1, id ~= nil and provider and #provider.rows or 0 do
        if provider.rows[i].id == id then return provider.rows[i] end
    end
    return nil
end

-- Takes a `pcall`'s answers and gives them back. An error caught in a press goes on the list that
-- `/bbb errors` opens: the bar can only say that there was one.
function saleBar.noted(ok, ...)
    if not ok and callable(BBB.NoteFault) then BBB.NoteFault("event", (...), "press") end
    return ok, ...
end

-- At the click: reads the slot again and compares it with what the press showed. Any difference
-- stops the press.
function saleBar.revalidate(owner, container, ctx)
    saleBar.takeBar(container, container.press)
    local shown = type(ctx) == "table" and ctx.prepared or nil
    if type(shown) ~= "table" then return false, { reason = "revalidation_raised", fields = {} } end
    local live = saleBar.stack(owner, shown.row)
    if live == nil or live.bag ~= shown.bag or live.slot ~= shown.slot
        or live.link ~= shown.link then
        return false, { reason = "item_changed", fields = {} }
    end
    -- A stack kept since the paint is refused by the commit in the row's own word, before a changed
    -- count or figure could offer a next press over it.
    if sell.keptItem(owner, live.itemId) then return saleBar.bindCommit(owner, container, shown) end
    local row, fields, reason = shown.row, {}, nil
    if live.count ~= shown.count then
        fields[1] = { key = "qty", was = shown.count, now = live.count, kind = "count" }
        reason = "qty_changed"
    elseif live.vendorUnit ~= shown.vendorUnit then
        fields[1] = { key = "unitPrice", was = shown.vendorUnit, now = live.vendorUnit,
            kind = "money" }
        reason = "price_changed"
    else
        -- A stack since locked, worthless or openable is left to the commit, which names that
        -- reason; the verdict would call it a changed item or price.
        local ok, holds, diff = true, true, nil
        if live.noValue == false and live.hasLoot == false
            and not BBB.Containers.playerHeld(live.bag, live.slot) then
            ok, holds, diff = saleBar.noted(pcall(owner.VendorSellVerdict, owner, row, live))
        end
        if not ok then return false, { reason = "revalidation_raised", fields = {} } end
        if holds ~= true then
            diff = type(diff) == "table" and diff or {}
            reason = type(diff.reason) == "string" and diff.reason or "price_changed"
            fields = type(diff.fields) == "table" and diff.fields or {}
            -- The stop shows the row as valued now, and its next press acts on these figures.
            row = nil
            if callable(owner.VendorSellListCarried) then
                for _, fresh in ipairs(owner:VendorSellListCarried()) do
                    if fresh.id == shown.row.id and fresh.kept ~= true then row = fresh end
                end
            end
        end
    end
    if reason ~= nil then
        local context = nil
        if row ~= nil and reason ~= "item_changed" then
            local fresh = saleBar.prepared(owner, row, live)
            context = { taskUid = ctx.taskUid, prepared = fresh, asOf = frameNow() }
            container.line = { sig = saleBar.signature(row, live), at = ctx.shownAt,
                prepared = fresh }
        end
        return false, { reason = reason, fields = fields, context = context }
    end
    return saleBar.bindCommit(owner, container, shown)
end

function saleBar.bindCommit(owner, container, shown)
    container.answer = nil
    if not owner:VendorSellBindCommit(container.seam, { prepared = shown,
        onResult = function(answer) container.answer = answer end }) then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    return true
end

-- Runs in the player's own click; the seam's bound OnClick is the commit.
function saleBar.perform(container, ctx)
    container.answer, container.refusal = nil, nil
    container.slotAt = frameNow()
    local handler = call(container.seam, "GetScript", "OnClick")
    if not callable(handler) then return false, "no_perform" end
    local ok = saleBar.noted(pcall(handler, container.seam, "LeftButton"))
    local answer = container.answer
    if not ok or type(answer) ~= "table" then
        -- The game may have taken the sale before the error, so the slot is remembered for a later
        -- check.
        saleBar.named[ctx.taskUid] = ctx.prepared
        return false, "commit_failed"
    end
    if answer.ok ~= true then
        container.refusal = answer.refusal
        local word = type(answer.refusal) == "table" and answer.refusal.reason or nil
        if word == "action_forbidden" or word == "action_blocked" then
            return false, "refused_by_client"
        end
        return false, word or "commit_failed"
    end
    if type(answer.call) == "string" then container.calls[1] = answer.call end
    -- One flight per row, so an unknown outcome on one is not dropped for another's sale.
    saleBar.named[ctx.taskUid] = ctx.prepared
    container.flights = container.flights or {}
    container.flights[ctx.taskUid] = { prepared = ctx.prepared, uid = ctx.taskUid,
        press = container.press }
    saleBar.hear(container, true)
    -- The game has the sale, so Keep greys from this click.
    saleBar.paintSlot(BBB, container, ctx.prepared and ctx.prepared.row, "pending")
    return true
end

-- Heard only while a sale is in flight. A lock event is read on the next frame, when the bags of
-- the same batch have reported.
function saleBar.hear(container, on)
    local frame = container.flightFrame
    if frame == nil and on and callable(_G.CreateFrame) then
        local ok, made = pcall(_G.CreateFrame, "Frame")
        if not ok or type(made) ~= "table" then return end
        frame = made
        container.flightFrame = frame
        call(frame, "SetScript", "OnEvent", function(_, event)
            if event == "ITEM_LOCK_CHANGED" then
                call(container, "RepaintSoon")
            else
                saleBar.observe(BBB, container, false, event)
            end
        end)
    end
    if frame == nil or container.hearing == on then return end
    container.hearing = on
    for _, event in ipairs(saleBar.FLIGHT_EVENTS) do
        pcall(on and frame.RegisterEvent or frame.UnregisterEvent, frame, event)
    end
end

--- `fn(words)` at each red error of the game's while it is set, nil to hear no more: MerchantBuy.lua's, while
--- a purchase of its own is in the air.
function BBB:VendorHearErrors(fn)
    local frame = saleBar.errorFrame
    if frame == nil and fn ~= nil and callable(_G.CreateFrame) then
        local ok, made = pcall(_G.CreateFrame, "Frame")
        frame = ok and type(made) == "table" and made or nil
        saleBar.errorFrame = frame
        call(frame, "SetScript", "OnEvent", function(_, _, _, words)
            if saleBar.onError ~= nil then pcall(saleBar.onError, BBB.PlainValue(words)) end
        end)
    end
    saleBar.onError = fn
    call(frame, fn ~= nil and "RegisterEvent" or "UnregisterEvent", "UI_ERROR_MESSAGE")
end

--- Tells MerchantBooks.lua each time the open merchant is asked for something by a call of the game's, whoever asks: his
--- window, a task of the website's, another addon or our press, which that file knows. A drag out of his window makes the
--- second call, which with 0 is a sale. The post-hooks change nothing; they stand from the first merchant on.
function BBB:VendorHearPurchases()
    if saleBar.hearsPurchases or not callable(_G.hooksecurefunc) or not callable(_G.BuyMerchantItem) then return end
    saleBar.hearsPurchases = true
    pcall(_G.hooksecurefunc, "BuyMerchantItem", function(index, count)
        pcall(BBB.MerchantAskedFor, BBB, BBB.PlainValue(index), BBB.PlainValue(count))
    end)
    pcall(_G.hooksecurefunc, "PickupMerchantItem", function(index)
        if BBB.PlainValue(index) ~= 0 then pcall(BBB.MerchantAskedFor, BBB, BBB.PlainValue(index)) end
    end)
    pcall(_G.hooksecurefunc, "BuybackItem", function() pcall(BBB.MerchantAskedBack, BBB) end)
end

function saleBar.pressOn(press, flight)
    local ctx = call(press, "Context")
    return type(ctx) == "table" and ctx.taskUid == flight.uid and ctx.prepared == flight.prepared
end

-- Reads each slot to learn what became of its sale; `heard` is the event that prompted it. A sale
-- the kit's deadline settled as `unknown` is unlatched once the slot gives an answer.
function saleBar.observe(owner, container, painting, heard)
    if container.flights == nil or next(container.flights) == nil
        or not callable(owner.VendorSaleOutcome) then
        return false
    end
    local moved = false
    for uid, flight in pairs(container.flights) do
        if saleBar.settleFlight(owner, container, flight, heard) then
            moved = true
            if flight.over then container.flights[uid] = nil end
        end
    end
    if next(container.flights) == nil then saleBar.hear(container, false) end
    -- The sale's bag and money events follow in this frame, so one later paint answers them all.
    if moved and not painting and callable(container.RepaintSoon) then
        container:RepaintSoon()
    end
    return moved
end

function saleBar.settleFlight(owner, container, flight, heard)
    local ok, word = saleBar.noted(pcall(owner.VendorSaleOutcome, owner, flight.prepared, heard))
    if not ok then word = "unknown" end
    if flight.run ~= nil then return saleBar.runWord(owner, container, flight, word) end
    if word == "pending" or word == "asking" then return false end
    local press = flight.press
    local mine = saleBar.pressOn(press, flight)
    local phase = call(press, "Phase")
    local open = mine and (phase == "pending" or phase == "blizzard_confirm")
    if word == "unknown" and not open and flight.latched then return false end
    if word == "confirmed" or word == "failed" then
        flight.over = true
        saleBar.named[flight.uid] = nil
        if callable(UI.ClearUnknownLatch) then UI.ClearUnknownLatch(flight.uid) end
    else
        flight.latched = true
    end
    local key = saleBar.lineKey(flight.prepared)
    if word == "confirmed" then
        if container.said ~= nil and container.said.key == key then container.said = nil end
    else
        local sentence = owner:VendorSaleOutcomeText(word)
        container.said = { key = key, kind = word == "unknown" and "unknown" or "disarmed",
            failed = word == "failed" or nil, because = function() return sentence end }
    end
    if open then
        call(press, "Settle", word, word == "failed" and "sale_failed" or nil)
    elseif word ~= "unknown" and mine then
        -- Lets go of a press the kit's deadline left latched, so the next paint can arm it.
        call(press, "Disarm")
        container.line = nil
    end
    return true
end

-- Before arming: a latch without a flight behind it is checked once against the slot its sale
-- named, and cleared if that answers.
function saleBar.readLatch(owner, container, uid)
    local flights = container.flights
    if (flights ~= nil and flights[uid] ~= nil) or not callable(UI.IsUnknownLatched)
        or not UI.IsUnknownLatched(uid) then
        return false
    end
    local named = saleBar.named[uid]
    if named == nil or not callable(owner.VendorSaleOutcome) then return false end
    local ok, word = pcall(owner.VendorSaleOutcome, owner, named)
    if not ok or (word ~= "confirmed" and word ~= "failed") then return false end
    saleBar.named[uid] = nil
    UI.ClearUnknownLatch(uid)
    return true
end

-- The addon's own Sell or, after the game refused a sale, the guided row whose try press brings
-- Sell back. `batch` asks for Sell all. A press still waiting on the game keeps its place.
function saleBar.mount(owner, container, batch)
    local bar = container.bar
    local mechanism = callable(UI.ConfirmMechanism) and UI.ConfirmMechanism("vendor_sell")
        or "insecure-call"
    if mechanism ~= "player-executes" then mechanism = "insecure-call" end
    container.presses = container.presses or {}
    local press = container.presses[mechanism]
    if press == nil then
        press = UI.ConfirmButton(bar.slots.primary, {
            family = "vendor_sell", mechanism = mechanism,
            key = "VENDOR_DOCK_SELL_PRESS", fallback = TEXT.sellPress(),
            width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
            guided = { instructionId = "GENERIC" },
            tryRefused = saleBar.TRY_REFUSED,
            actionBar = bar,
            -- Filled by each press, so the kit can recognise a refusal the client reports after the
            -- call returned.
            calls = container.calls,
            revalidate = function(ctx) return saleBar.revalidate(owner, container, ctx) end,
            -- The click reads the slot and figures again, so the age of the arming need not be
            -- checked.
            freshnessFromRevalidate = true,
            stages = { {
                perform = function(ctx) return saleBar.perform(container, ctx) end,
                -- Longer than the adapter's own window, so its read can say what happened first.
                deadlineFn = function()
                    return math.floor(BBB.StoredBound(BBB.VENDOR_SETTLE_SECONDS, 10)) + 1
                end,
            } },
            failureSentence = function(code)
                return saleBar.failureWords(owner, container, code)
            end,
            outcome = function(ctx, result, code)
                if result == "attempted" then
                    container.said = nil
                elseif result == "blocked" then
                    -- Keep greys while a stop shows its figures.
                    saleBar.paintSlot(owner, container,
                        saleBar.rowById(container, container.selectedId), "review")
                elseif result == "failed" and code ~= "refused_by_client" then
                    local sentence = saleBar.failureWords(owner, container, code)
                    container.said = { key = saleBar.lineKey(ctx and ctx.prepared),
                        kind = "disarmed", failed = true, fresh = true,
                        because = function() return sentence end }
                    -- Armed again a frame later: a stop the player clears in the game's own window
                    -- (its Merchant tab, an item on the cursor) raises no event we hear.
                    call(container, "RepaintSoon")
                elseif result == "unknown" and code == "no_outcome_observed" then
                    saleBar.observe(owner, container)
                end
            end,
            onMechanismChanged = function(_, moved)
                -- The try press brought Sell back, so the adapter's latch must go too.
                if moved ~= nil and moved ~= "player-executes" then owner:VendorClearSellLatch() end
                -- The row changes under the cursor inside this click, so what now stands there is
                -- held.
                container.slotAt = frameNow()
                if callable(container.Repaint) then container:Repaint() end
            end,
        })
        if press == nil then return nil end
        container.presses[mechanism] = press
        saleBar.hookLeave(container, press)
        if mechanism == "insecure-call" then
            container.batchPress = saleBar.buildBatch(owner, container, saleBar.ALL)
            saleBar.hookLeave(container, container.batchPress)
            container.gearPress = saleBar.buildBatch(owner, container, saleBar.GEAR)
            saleBar.hookLeave(container, container.gearPress)
            container.family = { press, container.batchPress, saleBar.widestAll }
            call(bar, "SetPrimaryFamily", container.family)
            -- Hidden until the bar mounts it.
            call(press, "Hide")
            call(container.batchPress, "Hide")
            call(container.gearPress, "Hide")
        end
    end
    if batch and mechanism == "insecure-call" and container.batchPress ~= nil then
        press = container.batchPress
    end
    local held = container.press
    local heldPhase = call(held, "Phase")
    if held ~= nil and held ~= press and (heldPhase == "pending" or heldPhase == "blizzard_confirm") then
        return held
    end
    if bar:Primary() ~= press then
        if container.press ~= nil and container.press ~= press then
            call(container.press, "Disarm")
        end
        bar:SetPrimary(press)
    end
    -- A press of another kind changes the row under the cursor, so what now stands there is held
    -- for the settle.
    if container.mechanism ~= nil and container.mechanism ~= mechanism then
        container.slotAt = frameNow()
    end
    container.press, container.mechanism = press, mechanism
    return press
end

function saleBar.failureWords(owner, container, code)
    if code == "sale_failed" then return owner:VendorSaleOutcomeText("failed") end
    local refusal = container.refusal
    local diff = type(refusal) == "table" and refusal.diff or { sale = true }
    return owner:VendorRefusalText(code, diff, "vendor_sell")
end

-- Built the first time the list to sell stands at a visit, and pinned at the dock's foot.
function saleBar.build(owner, container)
    if container.bar ~= nil then return container.bar end
    if not callable(UI.ActionBar) or not callable(UI.ConfirmButton) then return nil end
    local stack = container.stack
    -- `figureRow`: a long name is cut on a row of its own, so the figure beside the presses, which
    -- the line is for, always fits.
    local bar = UI.ActionBar(stack:Host(), { family = "vendor_sell", figureRow = true,
        coinRoom = BBB.Warband and UI.LIST_FIGURES_COIN_ROOM or nil })
    if bar == nil then return nil end
    container.bar = bar
    stack:Add(bar, { measure = true })
    if callable(bar.OnHeight) then
        pcall(bar.OnHeight, bar, function()
            if stack._barFlowing then return end
            stack._barFlowing = true
            pcall(saleBar.fit, container)
            stack._barFlowing = nil
        end)
    end
    container.barOpen = UI.Button(bar.slots.secondary, {
        kind = "secondary", width = 120, fit = true, minWidth = 90,
        key = "VENDOR_OPEN_HISTORY", fallback = TEXT.openHistory(),
        onClick = function()
            if saleBar.settling(container) then return end
            openVendorTab(container.openTab or "history")
        end,
    })
    call(container.barOpen, "SetWords",
        container.openTab == "plan" and TEXT.openTasks or TEXT.openHistory)
    -- Keep and Stop keeping over a picked row: they sell nothing and are undone in place.
    container.barKeep = UI.Button(bar.slots.secondary, {
        kind = "secondary", width = 120, fit = true, minWidth = 90,
        key = "BAG_SPACE_KEEP", fallback = TEXT.keep(),
        onClick = function() saleBar.keepPress(owner, container, true) end,
    })
    container.barOffer = UI.Button(bar.slots.secondary, {
        kind = "secondary", width = 120, fit = true, minWidth = 90,
        key = "VENDOR_DOCK_STOP_KEEPING", fallback = TEXT.stopKeeping(),
        onClick = function() saleBar.keepPress(owner, container, false) end,
    })
    -- Hidden until the slot takes one.
    call(container.barOpen, "Hide")
    call(container.barKeep, "Hide")
    call(container.barOffer, "Hide")
    -- THE COMMIT SEAM: never shown and takes no mouse; the sale's binder sets its click handler.
    container.seam = UI.Button(bar, { width = 1, height = 1 })
    call(container.seam, "EnableMouse", false)
    call(container.seam, "Hide")
    return bar
end

-- The header and two rows.
saleBar.LIST_FLOOR = 22 + 2 * 20

function saleBar.said(block)
    local text = block ~= nil and callable(block.GetText) and block:GetText() or nil
    return type(text) == "string" and text ~= ""
end

-- Where the one-line source line is cut, it falls back to shorter words and then to the age alone.
function saleBar.keepAge(container)
    if container.sourceAge == nil or call(container.source, "IsTruncated") ~= true then return end
    if container.sourceShort ~= nil then
        say(container.source, container.sourceShort)
        if call(container.source, "IsTruncated") ~= true then return end
    end
    say(container.source, container.sourceAge)
end

-- Returns whether the part was shown.
function saleBar.stepAside(block)
    if not saleBar.said(block) or call(block, "IsShown") == false then return false end
    call(block, "Hide")
    return true
end

-- What gives way, in this order, while the parts above the bar run past the dock's foot: long lines
-- cut to one line, then the visit line, then the list's floor. The tabs, the callout, the source
-- line and the bar never do.
saleBar.CUT = { "visit", "full", "tasks" }
saleBar.YIELDS = {
    function(c)
        local moved = false
        for _, key in ipairs(saleBar.CUT) do moved = call(c[key], "SetMaxLines", 1) or moved end
        return moved
    end,
    function(c) return saleBar.stepAside(c.visit) end,
    function(c, over)
        local spec = c.listSpec
        if spec.min <= 0 then return false end
        spec.min = math.max(0, spec.min - math.ceil(over))
        return true
    end,
}

-- Undoes every yield, then takes them again in order while the parts above still run past the foot.
function saleBar.fit(container)
    local stack = container.stack
    if container.yielded then
        container.yielded = nil
        container.listSpec.min = saleBar.LIST_FLOOR
        for _, key in ipairs(saleBar.CUT) do call(container[key], "SetMaxLines", nil) end
        call(container.visit, saleBar.said(container.visit) and "Show" or "Hide")
    end
    local need = tonumber((call(stack, "Reflow"))) or 0
    if not sell.offered() then return end
    saleBar.keepAge(container)
    local room = tonumber((call(stack, "Height"))) or 0
    if room <= 0 then return end
    for _, yield in ipairs(saleBar.YIELDS) do
        if need <= room + 0.5 then return end
        if yield(container, need - room) then
            container.yielded = true
            need = tonumber((call(stack, "Reflow"))) or 0
        end
    end
end

-- A sentence about Keep or Stop keeping belongs to the picked row.
function saleBar.keepKey(row) return "keep:" .. tostring(row and row.id) end

-- True just after the press in the slot changed: the click was meant for what stood there before,
-- so it does nothing.
function saleBar.settling(container)
    local now, at = frameNow(), container.slotAt
    if now ~= nil and at ~= nil and now - at < (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
        return true
    end
    return callable(UI.ConfirmJustClimbed) and UI.ConfirmJustClimbed("vendor_sell") == true
end

-- While the game has the sale, or a stop stands over a row not kept, Keep and Stop keeping are
-- greyed.
function saleBar.saleHolds(phase, kept)
    return phase == "pending" or phase == "blizzard_confirm" or (phase == "review" and not kept)
end

-- In guided mode the try press stands against the slot's left edge, so its three presses share one
-- width and a swap moves nothing. Returns whether the width changed.
function saleBar.slotWidths(container)
    local guided = container.mechanism == "player-executes"
    if not guided and container.slotWidth == nil then return false end
    local presses, widest = { container.barOpen, container.barKeep, container.barOffer }, 0
    for _, press in ipairs(presses) do
        widest = math.max(widest, tonumber((call(press, "FitWidth"))) or 0)
    end
    if guided then
        for _, press in ipairs(presses) do call(press, "SetWidth", widest) end
    else
        widest = nil
    end
    local moved = container.slotWidth ~= widest
    container.slotWidth = widest
    return moved
end

-- The panel turns between To sell and To buy by itself, so Sell takes Buy next's width and both
-- stand at one place, as long as Keep and Stop keeping still stand whole beside it. Only the
-- language, the text size and the panel's width decide, so no state moves it.
function saleBar.matchBuy(container)
    local bar, family = container.bar, container.family
    if family == nil or BBB.MERCHANT_BUY_ENABLED ~= true then return end
    local width = tonumber((call(bar, "GetWidth"))) or 0
    local key = width .. "|" .. tostring(call(container.barKeep, "FitWidth")) .. "|"
        .. tostring(call(container.barOffer, "FitWidth"))
    if width <= 0 or container.familyKey == key then return end
    container.familyKey, family[4] = key, "BUY_NEXT"
    call(bar, "SetPrimaryFamily", family)
    local need = call(bar, "PlacesNeed", { secondaries = { container.barKeep, container.barOffer } })
    if (tonumber(need) or 0) > width + 0.5 then
        family[4] = nil
        call(bar, "SetPrimaryFamily", family)
    end
end

-- The bar speaks for one press at a time: the one clicked last, until the next paint gives it back
-- to the primary. A stop the other press had left standing goes. Returns whether the bar changed
-- hands.
function saleBar.takeBar(container, press)
    local bar, gear = container.bar, container.gearPress
    if bar == nil or press == nil or gear == nil then return false end
    local other = press == gear and container.press or gear
    if other ~= press and call(other, "ActionBar") == bar then
        if call(other, "Phase") == "review" then
            call(other, "Disarm")
            -- Its line must stand on screen for the dwell again before it can be armed.
            if other == gear then
                container.gearLine = nil
            else
                container.line, container.batchLine = nil, nil
            end
        end
        call(other, "AttachActionBar", nil)
    end
    if call(press, "ActionBar") == bar then return false end
    call(press, "AttachActionBar", bar)
    return true
end

-- The phase while the gear press holds the bar with something to say: the game has its sale, or its
-- stop stands.
function saleBar.gearSpeaks(container)
    local gear = container.gearPress
    if gear == nil or call(gear, "ActionBar") ~= container.bar then return nil end
    local phase = call(gear, "Phase")
    return (phase == "pending" or phase == "blizzard_confirm" or phase == "review") and phase or nil
end

-- The bar's secondary slot. Nothing picked: Sell gear while outgrown gear can be sold, else Open
-- history or Open task list. A picked row: Keep, or Stop keeping for a kept one. Both are greyed
-- while a sale or its stop holds the bar's figures. Only Keep is also greyed while the kept list is
-- full; Stop keeping must stay, because it frees a place.
function saleBar.paintSlot(owner, container, row, phase)
    local bar = container.bar
    if bar == nil or container.barKeep == nil then return end
    saleBar.matchBuy(container)
    local want = container.barOpen
    if row ~= nil then
        want = row.kept and container.barOffer or container.barKeep
    elseif container.gear ~= nil and container.gearPress ~= nil then
        want = container.gearPress
    end
    local held = bar:Secondary()
    local resized = saleBar.slotWidths(container)
    if held ~= want or resized then
        if held ~= nil and held ~= want then container.slotAt = frameNow() end
        bar:SetSecondary(want)
    end
    if want == container.barOpen or want == container.gearPress then return end
    if saleBar.saleHolds(phase, row.kept) then
        call(want, "SetUIEnabled", false)
    elseif want == container.barKeep and callable(owner.BagSpaceKeptFull)
        and owner:BagSpaceKeptFull() then
        call(want, "SetReason", "BAG_SPACE_KEPT_FULL", TEXT.keptFull)
    else
        call(want, "SetUIEnabled", true)
    end
end

-- Everything is written and painted inside the click, so the slot's next press and Sell all's line
-- stand before a second click lands. If that next press is Sell gear it would sell other pieces, so
-- `gearHold` holds it. A refused write changes nothing and the bar says why. `foot` skips the
-- sale's phase, since no sale press stands there.
function saleBar.keepPress(owner, container, keep, foot)
    if saleBar.settling(container) then return end
    local row = saleBar.rowById(container, container.selectedId)
    if row == nil or (row.kept == true) == keep then return end
    if not foot and saleBar.saleHolds(call(container.press, "Phase"), not keep) then return end
    local write = keep and owner.BagSpaceKeep or owner.BagSpaceOfferAgain
    local ok, done, why = false, nil, nil
    if callable(write) then ok, done, why = saleBar.noted(pcall(write, owner, row.itemId)) end
    if not ok or done ~= true then
        local full = ok and why == "full"
        container.said = { key = saleBar.keepKey(row), kind = "disarmed", full = full or nil,
            because = full and TEXT.keptFull or TEXT.keepFailed }
        container:Repaint()
        return
    end
    container.said, container.selectedId = nil, nil
    container.gearHold = not foot or nil
    call(container.list, "SetSelection", {})
    container:Repaint()
end

-- The foot that stands in the bar's place in the worth-more list or with the history off. It shows
-- one press at a time, and a change of press holds all three for the settle. A refused Keep stands
-- greyed with its reason until the pick changes.
function saleBar.paintFoot(owner, container)
    if container.footKeep == nil then return end
    local row = saleBar.rowById(container, container.selectedId)
    local want = container.open
    if row ~= nil then want = row.kept and container.footStop or container.footKeep end
    if container.footShown ~= want then
        if container.footShown ~= nil then container.slotAt = frameNow() end
        container.footShown = want
        for _, press in ipairs({ container.open, container.footKeep, container.footStop }) do
            call(press, press == want and "Show" or "Hide")
        end
    end
    if want == container.open then return end
    local said = container.said
    if said ~= nil and said.key == saleBar.keepKey(row) and not said.full then
        call(want, "SetReason", "BAG_SPACE_KEEP_FAILED", "Could not save that.")
    elseif want == container.footKeep and callable(owner.BagSpaceKeptFull)
        and owner:BagSpaceKeptFull() then
        call(want, "SetReason", "BAG_SPACE_KEPT_FULL", TEXT.keptFull)
    else
        call(want, "SetUIEnabled", true)
    end
end

-- Drops the reason "Kept" once no kept row is picked; the press stays greyed until this paint arms
-- it or gives another reason.
function saleBar.letKeptGo(container)
    local press = container.keptReason
    container.keptReason = nil
    if press ~= nil and call(press, "Reason") == TEXT.kept() then
        call(press, "SetReason", nil)
        call(press, "SetUIEnabled", false)
    end
end

-- Greyed under the bar's own line, which is empty or shows the stacks of `batch`.
function saleBar.standDown(container, press, kind, model, batch)
    call(press, "Disarm")
    call(press, "SetUIEnabled", false)
    if batch ~= nil then
        saleBar.showLine(container, batch)
    else
        container.bar:ClearContext()
    end
    container.bar:SetState(kind, model)
end

-- Whether Sell gear takes the place of Open task list while no row is picked.
function saleBar.gearTakesPlace(owner, container, rows)
    return saleBar.wanted(container) and sell.unkeptStacks(rows, true) > 0
        and saleBar.switchedOff(owner) == nil and saleBar.batchOn(owner, {})
end

-- Whether what a press of several left to say (`said`) is still said with no stack left to sell: a
-- refusal's or a stack's that stayed, at its own visit, until the next sale.
function saleBar.saysLast(said)
    return said.key == "batch" and said.sold ~= nil and said.visit == visit and #visit.sales <= said.sold
end

-- Paints the bar where the list to sell stands at a visit, else the plain foot. A press the game
-- still has is left exactly as it is.
function saleBar.paint(owner, container)
    local bar = container.bar
    if not saleBar.wanted(container) then
        if bar ~= nil then
            -- A sale the game has keeps being watched and settles on its own events.
            for _, press in ipairs({ container.press or false, container.gearPress or false }) do
                local phase = press and call(press, "Phase")
                if press and phase ~= "pending" and phase ~= "blizzard_confirm" then
                    call(press, "Disarm")
                end
            end
            call(bar, "Hide")
            -- A hidden bar must hold no figure.
            call(bar, "ClearContext")
            call(bar.contextTotal, "Clear")
            container.line, container.batchLine, container.gearLine = nil, nil, nil
        end
        -- The list to buy has a bar of its own there (MerchantBuy.lua).
        if container.tab == "buy" then
            call(container.foot, "Hide")
            return
        end
        call(container.foot, "Show")
        saleBar.paintFoot(owner, container)
        return
    end
    bar = saleBar.build(owner, container)
    if bar == nil then return end
    call(container.foot, "Hide")
    call(bar, "Show")
    local row = saleBar.rowById(container, container.selectedId)
    if row ~= nil then container.batchHold = nil end
    local selling = sell.unkept(container.provider.rows)
    local off, reasonKey = saleBar.switchedOff(owner)
    local batch, gear = nil, nil
    if row == nil and selling > 0 and saleBar.batchOn(owner, container) then
        batch = saleBar.batch(owner, container, nil, saleBar.ALL)
        if #batch.entries == 0 then batch = nil end
    end
    -- The gear press stands beside whatever holds the primary's place, even a held press.
    if row == nil and selling > 0 and type(off) ~= "string" and saleBar.batchOn(owner, {}) then
        gear = saleBar.batch(owner, container, nil, saleBar.GEAR)
        if #gear.entries == 0 then gear = nil end
    end
    container.gear = gear
    local spoken = saleBar.gearSpeaks(container)
    if spoken == "pending" or spoken == "blizzard_confirm" then return end
    -- The gear press's stop stays while neither press's stacks have moved; Sell all stands armed
    -- beside it without a line.
    if spoken == "review" and gear ~= nil and container.gearLine ~= nil
        and container.gearLine.sig == gear.sig
        and (container.batchLine and container.batchLine.sig) == (batch and batch.sig) then
        if batch ~= nil and container.press == container.batchPress then
            saleBar.armBatch(owner, container, saleBar.ALL, batch, true)
        end
        -- Combat overwrote the stop's words on the bar, so once it ends the press says them again.
        if bar:State() == "combat" and not BBB.ActionKit.inCombat("open") then
            call(container.gearPress, "AttachActionBar", bar)
        end
        return
    end
    local press = saleBar.mount(owner, container, batch ~= nil)
    if press == nil then return end
    -- A line that comes back to the bar waits like a new one.
    if saleBar.takeBar(container, press) then call(press, "Dwell") end
    if row == nil or not row.kept then saleBar.letKeptGo(container) end
    local phase = call(press, "Phase")
    saleBar.paintSlot(owner, container, row, phase)
    saleBar.paintGear(owner, container, phase)
    if phase == "pending" or phase == "blizzard_confirm" then return end
    if type(off) == "string" then
        container.line, container.batchLine = nil, nil
        saleBar.standDown(container, press, "blocked", { becauseResolver = function() return off end })
        call(press, "SetReason", reasonKey, reasonKey ~= "RELEASE_OFF" and off or nil)
        return
    end
    if row == nil then
        container.line = nil
        if batch ~= nil and press == container.batchPress then
            return saleBar.paintBatch(owner, container, press, batch)
        end
        container.batchLine = nil
        local said = container.said
        if said ~= nil and said.key == "batch" and container.mechanism ~= "player-executes"
            and not BBB.ActionKit.inCombat("open") and (saleBar.saysLast(said)
                or selling > 0 and (said.sold == nil or said.visit == visit)) then
            -- What the last press left to say stands over what is left.
            saleBar.standDown(container, press, said.kind,
                { becauseResolver = said.because, failed = said.failed })
        elseif selling == 0 then
            -- The empty list already says why, or every row is kept.
            saleBar.standDown(container, press, "idle")
        elseif gear ~= nil then
            -- Only outgrown gear is listed, so the line is that press's own.
            saleBar.standDown(container, press, "idle", nil, gear)
        else
            saleBar.standDown(container, press, "disarmed", {
                titleResolver = container.mechanism == "player-executes" and TEXT.pickGuided
                    or TEXT.pickSale, becauseResolver = TEXT.silent, tone = "muted" })
        end
        return
    end
    container.batchLine = nil
    if row.kept then
        -- A kept row is never sold, so the press only says why a Keep or Stop keeping over it did
        -- nothing.
        container.line = nil
        local said = container.said
        if said ~= nil and said.key == saleBar.keepKey(row) then
            saleBar.standDown(container, press, said.kind, { becauseResolver = said.because })
        else
            saleBar.standDown(container, press, "idle")
        end
        call(press, "SetReason", "VENDOR_DOCK_KEPT", "Kept")
        container.keptReason = press
        return
    end
    local live = saleBar.stack(owner, row)
    if live == nil then
        -- The bags changed after the list was read; the next paint, on their own event, has the row
        -- as it stands.
        container.line = nil
        saleBar.standDown(container, press, "idle")
        saleBar.paintSlot(owner, container, row, call(press, "Phase"))
        return
    end
    if saleBar.readLatch(owner, container, saleBar.UID .. row.id) then
        -- The press was held over the latch just cleared, so its line and its dwell start again.
        if phase ~= "idle" then call(press, "Disarm") end
        container.line = nil
        phase = call(press, "Phase")
    end
    local sig = saleBar.signature(row, live)
    local line = container.line
    local ctx = call(press, "Context")
    local review = false
    if line == nil or line.sig ~= sig then
        -- A changed line disarms the press, and the kit's dwell starts again from this paint.
        line = { sig = sig, at = frameNow(), prepared = saleBar.prepared(owner, row, live) }
        container.line = line
        if phase ~= "idle" and phase ~= "done" then call(press, "Disarm") end
        phase = call(press, "Phase")
    elseif phase == "review" then
        review = true
    end
    local shown = line.prepared
    local words = saleBar.stackWords(shown.count, row, container.provider)
    -- Under a stop the line shows the stack the next press acts on.
    bar:SetContext({ item = shown.itemId, total = shown.vendorUnit * shown.count,
        qtyResolver = function() return words end })
    if review then return end
    if not (phase == "armed" and type(ctx) == "table" and ctx.prepared == shown) then
        press:SetContext({ taskUid = shown.taskUid, prepared = shown, asOf = frameNow(),
            shownAt = line.at })
    elseif container.mechanism == "player-executes" then
        -- The try press must hear that the refusal it was greyed for has gone.
        call(press, "Refresh")
    end
    -- The phase may have changed above: a stop let go offers Keep again, and a latch greys it.
    saleBar.paintSlot(owner, container, row, call(press, "Phase"))
    local said = container.said
    -- The refused stack may have gone from the row's first place; its sentence is still said over
    -- the next one.
    if said ~= nil and said.fresh then said.key = saleBar.lineKey(shown) end
    if said ~= nil and (said.key == saleBar.lineKey(shown) or said.key == saleBar.keepKey(row))
        and container.mechanism ~= "player-executes" and not BBB.ActionKit.inCombat("open") then
        bar:SetState(said.kind, { becauseResolver = said.because, failed = said.failed })
    end
end

-- ── Sell all: the bar's press with no row picked ────────────────────────────
--
-- Sells the cheapest stacks first, as many as there is room for, all inside the player's one click.
-- VendorAdapter.lua gives each stack its own final check and commit.

saleBar.BATCH_UID = saleBar.UID .. "batch"

function saleBar.sellAllWords() return label("VENDOR_DOCK_SELL_ALL", "Sell all") end
function saleBar.sellGearWords() return label("VENDOR_DOCK_SELL_GEAR", "Sell gear") end

-- Sell all takes goods and never gear; Sell gear takes outgrown soulbound gear. Each has its own
-- uid, container fields and words. Sell gear uses the bar's line only from its click on
-- (`saleBar.takeBar`).
saleBar.ALL = { uid = saleBar.BATCH_UID, press = "batchPress", line = "batchLine",
    caption = "batchCaption", key = "VENDOR_DOCK_SELL_ALL", words = saleBar.sellAllWords,
    counted = function(n) return BBB.FormatLabel("VENDOR_DOCK_SELL_ALL_N", "Sell all (%d)", n) end }
saleBar.GEAR = { uid = saleBar.UID .. "gear", press = "gearPress", line = "gearLine",
    caption = "gearCaption", key = "VENDOR_DOCK_SELL_GEAR", words = saleBar.sellGearWords, gear = true,
    counted = function(n) return BBB.FormatLabel("VENDOR_DOCK_SELL_GEAR_N", "Sell gear (%d)", n) end }

-- STACK_STOPS are said over the stack's name; other refusals are said in their own words.
-- STACK_STAYS means the stack is only still in the bags: the game is moving it, or no merchant
-- takes it.
saleBar.STACK_STOPS = { item_absent = true, variant_mismatch = true, variant_unresolved = true,
    qty_short = true, vendor_value_changed = true, quote_unavailable = true, revalidation_diff = true }
saleBar.STACK_STAYS = { slot_locked = true, destination_rejects_item = true }

-- How many stacks one press may take: the adapter's ceiling, held to the room on the Buyback tab.
-- One entry of the last reading must stay in place, so `diffBuyback` can still read every sale, and
-- no sale whose warning asks for a buyback may be pushed off.
function sell.batchRoom(owner)
    local ceiling = callable(owner.VendorBatchCeiling) and owner:VendorBatchCeiling() or 1
    -- A stack the client holds mid-move may be a sale the last reading does not show yet, so each
    -- takes one place.
    local moving = 0
    if visit ~= nil and visit.bags ~= nil then
        moving = visit.movingOver == visit.bags and visit.moving or visit.bags.locked or 0
    end
    local list = visit ~= nil and visit.buyback or nil
    local held = type(list) == "table" and #list or 0
    if held == 0 then return math.max(0, math.min(ceiling, BUYBACK_WINDOW - moving)) end
    local keep, keptMemo = held, {}
    for position = 1, held - 1 do
        for _, warning in ipairs(visit.warnings or {}) do
            local sale = warning.sale
            if type(sale) == "table" and entryNamesSale(list[position], sale, list[position].version)
                and sell.warningStands(owner, warning, keptMemo) then
                keep = position
                break
            end
        end
        if keep < held then break end
    end
    return math.max(0, math.min(ceiling, BUYBACK_WINDOW - 1 - held + keep - moving))
end

-- The bar gives its presses one width, so it needs the widest caption.
function saleBar.widestAll()
    local most = callable(BBB.VendorBatchCeiling) and BBB:VendorBatchCeiling() or 12
    return BBB.FormatLabel("VENDOR_DOCK_SELL_ALL_N", "Sell all (%d)", most)
end

-- Not in guided mode, and not while the pointer rests where a sale was just pressed (`batchHold`).
function saleBar.batchOn(owner, container)
    if BBB.VENDOR_DOCK_BATCH_ENABLED ~= true or container.batchHold then return false end
    if not callable(owner.VendorSellBindBatch) or not callable(owner.VendorSaleRead) then
        return false
    end
    local mechanism = callable(UI.ConfirmMechanism) and UI.ConfirmMechanism("vendor_sell")
        or "insecure-call"
    return mechanism == "insecure-call"
end

-- The cheapest first: later sales push the first off a full Buyback tab, and the game's own undo
-- brings back the last, dearest one.
function saleBar.cheaper(a, b)
    local av, bv = a.vendorUnit * a.count, b.vendorUnit * b.count
    if av ~= bv then return av < bv end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return sell.bagOrder(a, b)
end

-- The stacks this press sells now, each read live. A stack that no longer reads as its row's item,
-- or whose row has an unconfirmed sale, is counted but left out, so it does not hold up the others.
function saleBar.batch(owner, container, rows, lane)
    local room, listed, stacks = sell.batchRoom(owner), 0, {}
    for _, row in ipairs(rows or container.provider.rows or {}) do
        if row.kept ~= true and (row.rule == "bound") == (lane.gear == true) then
            local unconfirmed = callable(UI.IsUnknownLatched)
                and UI.IsUnknownLatched(saleBar.UID .. row.id)
            for _, slot in ipairs(type(row.slots) == "table" and row.slots or {}) do
                -- Locked since the rows were read.
                if not BBB.Containers.playerHeld(slot.bag, slot.slot) then
                    listed = listed + 1
                    if not unconfirmed then
                        stacks[#stacks + 1] = { row = row, itemId = row.itemId, bag = slot.bag,
                            slot = slot.slot, count = slot.count, vendorUnit = slot.vendorUnit }
                    end
                end
            end
        end
    end
    table.sort(stacks, saleBar.cheaper)
    local entries, parts, total, full = {}, {}, 0, false
    for _, stack in ipairs(stacks) do
        if #entries >= room then
            full = true
            break
        end
        local ok, live = saleBar.noted(pcall(owner.VendorSaleRead, owner, stack.bag, stack.slot))
        if ok and type(live) == "table" and live.itemId == stack.itemId
            and positive(live.vendorUnit) ~= nil and positive(live.count) ~= nil then
            local entry = saleBar.prepared(owner, stack.row, live)
            entry.live = live
            entries[#entries + 1] = entry
        end
    end
    table.sort(entries, saleBar.cheaper)
    for i, entry in ipairs(entries) do
        total = total + entry.vendorUnit * entry.count
        parts[i] = saleBar.signature(entry.row, entry.live)
    end
    parts[#parts + 1] = tostring(listed)
    return { entries = entries, listed = listed, total = total, full = full,
        sig = table.concat(parts, ";") }
end

-- "3 of 5 stacks" where the press takes fewer than are listed.
function saleBar.stacksWords(batch)
    local n = #batch.entries
    if batch.listed > n then
        return BBB.FormatLabel("VENDOR_BATCH_STACKS_OF", "%d of %d stacks", n, batch.listed)
    end
    if n == 1 then return label("VENDOR_BATCH_STACK_ONE", "1 stack") end
    return BBB.FormatLabel("VENDOR_BATCH_STACKS", "%d stacks", n)
end

function saleBar.stackName(entry)
    local row = type(entry) == "table" and entry.row or nil
    if row ~= nil and type(row.name) == "string" and row.name ~= "" then
        return BBB.SafeEcho(row.name, NAME_BYTES)
    end
    return BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", entry and entry.itemId or 0)
end

-- The press's hover: its stacks, dearest first, and why the rest wait. Sell gear also gives the
-- total, which the bar's line says only for Sell all.
function saleBar.batchTip(container, lane)
    local line = container[lane.line]
    local batch = line ~= nil and line.batch or nil
    if batch == nil or not lane.gear and container.press ~= container.batchPress then return nil end
    local out = {}
    for i = #batch.entries, 1, -1 do
        local entry = batch.entries[i]
        out[#out + 1] = lane.gear and saleBar.stackName(entry)
            or BBB.FormatLabel("VENDOR_DOCK_ITEM_COUNT", "%s ×%d", saleBar.stackName(entry),
                entry.count)
    end
    local total = lane.gear and coins(BBB, batch.total) or nil
    if total ~= nil then
        out[#out + 1] = BBB.FormatLabel("VENDOR_DOCK_GEAR_TOTAL", "%s in total", total)
    end
    if batch.full then
        out[#out + 1] = label("VENDOR_BATCH_TIP_ROOM",
            "One press sells only what fits on the Buyback tab.")
    end
    return table.concat(out, "\n")
end

-- Stacks the client holds mid-move: sales or moves on their way.
function saleBar.heldStacks()
    local containers = BBB.Containers
    local api = containers ~= nil and callable(containers.readApi) and containers.readApi() or nil
    if api == nil then return 0 end
    local record, held = {}, 0
    for _, bag in ipairs(containers.carriedBags()) do
        for slot = 1, containers.slotCountOf(api, bag, MAX_SLOTS) do
            if containers.readSlot(api, bag, slot, record) ~= nil and record.locked then
                held = held + 1
            end
        end
    end
    return held
end

-- At the click: reads every stack again and compares it with the line. Any difference stops the
-- press before the first sale, and the next press acts on the fresh stacks.
function saleBar.batchRevalidate(owner, container, ctx, lane)
    local taken = saleBar.takeBar(container, container[lane.press])
    local shown = type(ctx) == "table" and ctx.batch or nil
    if type(shown) ~= "table" then return false, { reason = "revalidation_raised", fields = {} } end
    -- From its click on, the bar's line is this press's.
    if taken then saleBar.showLine(container, shown) end
    if visit ~= nil and visit.open then
        visit.moving, visit.movingOver = saleBar.heldStacks(), visit.bags
    end
    -- Every rule is judged again, so a stack the list no longer takes drops out.
    local okList, rows = saleBar.noted(pcall(owner.VendorSellListCarried, owner))
    if not okList or type(rows) ~= "table" then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    local fresh = saleBar.batch(owner, container, rows, lane)
    local reason, fields, again = nil, {}, nil
    local still, units = {}, { 0, 0 }
    for _, entry in ipairs(fresh.entries) do
        still[entry.bag .. ":" .. entry.slot] = entry
        units[2] = units[2] + entry.count
    end
    -- A stack locked or kept since the line stood goes to the commit as shown; the commit refuses
    -- the whole press and names that reason.
    local keptRead = {}
    for _, was in ipairs(shown.entries) do
        if not still[was.bag .. ":" .. was.slot] and (BBB.Containers.playerHeld(was.bag, was.slot)
            or sell.keptItem(owner, was.itemId, keptRead)) then
            return saleBar.bindBatch(owner, container, shown)
        end
    end
    for _, was in ipairs(shown.entries) do
        units[1] = units[1] + was.count
        if reason == nil and not still[was.bag .. ":" .. was.slot] then
            local okRead, live = pcall(owner.VendorSaleRead, owner, was.bag, was.slot)
            local okVerdict, holds, diff = false, true, nil
            if okRead and type(live) == "table" then
                okVerdict, holds, diff = pcall(owner.VendorSellVerdict, owner, was.row, live)
            end
            -- A changed figure is named as the reason; a stack gone for any other cause only
            -- changes the count.
            if okVerdict and holds ~= true and type(diff) == "table"
                and (diff.reason == "auction_price_changed" or diff.reason == "price_changed") then
                reason = diff.reason
                fields = type(diff.fields) == "table" and diff.fields or {}
            end
        end
    end
    local counted = #fresh.entries ~= #shown.entries or units[1] ~= units[2]
    -- Compared stack by stack, because a changed figure can also change the order.
    local moved, priced, figure = false, false, nil
    for _, was in ipairs(shown.entries) do
        local now = still[was.bag .. ":" .. was.slot]
        if now == nil or was.link ~= now.link or was.itemId ~= now.itemId
            or was.row.id ~= now.row.id then
            moved = true
        elseif was.vendorUnit ~= now.vendorUnit then
            priced = true
        elseif figure == nil and was.row.auctionUnit ~= now.row.auctionUnit then
            figure = { was.row.auctionUnit, now.row.auctionUnit }
        end
    end
    if reason == nil then
        if counted then
            reason = "qty_changed"
        elseif moved then
            -- Another stack took one's place: the next press sells the line as it stands now.
            reason, again = "item_changed", true
        elseif priced then
            reason = "price_changed"
        elseif figure ~= nil then
            reason = "auction_price_changed"
            if figure[1] ~= nil and figure[2] ~= nil then
                fields[1] = { key = "auctionUnit", was = figure[1], now = figure[2], kind = "money" }
            end
        else
            for _, entry in ipairs(fresh.entries) do
                local ok, holds, diff = saleBar.noted(pcall(owner.VendorSellVerdict, owner,
                    entry.row, entry.live))
                if not ok then return false, { reason = "revalidation_raised", fields = {} } end
                if holds ~= true then
                    diff = type(diff) == "table" and diff or {}
                    reason = type(diff.reason) == "string" and diff.reason or "price_changed"
                    fields = type(diff.fields) == "table" and diff.fields or {}
                    break
                end
            end
        end
    end
    if reason ~= nil then
        -- Counts stacks where their number changed, else the units in them.
        if #fresh.entries ~= #shown.entries then
            fields[#fields + 1] = { key = "qty", was = #shown.entries, now = #fresh.entries,
                kind = "count" }
        elseif units[1] ~= units[2] then
            fields[#fields + 1] = { key = "qty", was = units[1], now = units[2], kind = "count" }
        end
        if fresh.total ~= shown.total then
            fields[#fields + 1] = { key = "totalPrice", was = shown.total, now = fresh.total,
                kind = "money" }
        end
        local context = nil
        if #fresh.entries > 0 then
            context = { taskUid = ctx.taskUid, batch = fresh, asOf = frameNow() }
            container[lane.line] = { sig = fresh.sig, at = ctx.shownAt, batch = fresh }
            -- What the next press acts on is on screen from the stop on.
            saleBar.showLine(container, fresh)
            saleBar.countPress(container, lane, fresh)
        end
        return false, { reason = reason, fields = fields, context = context, again = again }
    end
    return saleBar.bindBatch(owner, container, shown)
end

function saleBar.bindBatch(owner, container, shown)
    container.answer = nil
    if not owner:VendorSellBindBatch(container.seam, { batch = shown.entries,
        onResult = function(answer) container.answer = answer end }) then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    return true
end

-- Runs in the player's own click; the seam's bound OnClick is the commit. Each stack handed to the
-- game becomes a flight of one run.
function saleBar.batchPerform(container, ctx, lane)
    container.answer, container.refusal = nil, nil
    container.slotAt = frameNow()
    local handler = call(container.seam, "GetScript", "OnClick")
    if not callable(handler) then return false, "no_perform" end
    local ok = saleBar.noted(pcall(handler, container.seam, "LeftButton"))
    local answer = container.answer
    local entries = ctx.batch.entries
    if not ok or type(answer) ~= "table" then
        -- Any of the sales may have been made before the error, so the stacks are remembered for a
        -- later check.
        saleBar.named[ctx.taskUid] = entries
        return false, "commit_failed"
    end
    if (tonumber(answer.sold) or 0) <= 0 then
        container.refusal = answer.refusal
        local word = type(answer.refusal) == "table" and answer.refusal.reason or nil
        if word == "action_forbidden" or word == "action_blocked" then
            return false, "refused_by_client"
        end
        return false, word or "commit_failed"
    end
    if type(answer.call) == "string" then container.calls[1] = answer.call end
    local run = { uid = ctx.taskUid, shown = ctx.batch, list = entries, of = #entries,
        stopped = answer.stopped, words = {}, flights = {}, handed = {},
        press = container[lane.press], line = lane.line,
        before = visit ~= nil and #visit.sales or 0 }
    container.flights = container.flights or {}
    local handed = type(answer.handed) == "table" and answer.handed or {}
    for i = 1, math.min(tonumber(answer.sold) or 0, #entries) do
        local entry = entries[handed[i] or i]
        local key = table.concat({ entry.taskUid, entry.bag, entry.slot }, "|")
        local flight = { prepared = entry, uid = entry.taskUid, key = key, run = run,
            press = run.press }
        run.flights[#run.flights + 1] = flight
        run.handed[i] = entry
        container.flights[key] = flight
    end
    saleBar.named[ctx.taskUid] = run.handed
    saleBar.hear(container, true)
    -- One press of several at a time: the other is greyed until the game has answered.
    local other = lane.gear and container.press or container.gearPress
    if other ~= nil then
        call(other, "Disarm")
        call(other, "SetUIEnabled", false)
        container[lane.gear and "batchLine" or "gearLine"] = nil
    end
    return true
end

-- The press settles once, when the game has answered for every stack of the run.
function saleBar.runWord(owner, container, flight, word)
    local run = flight.run
    if word == "pending" or word == "asking" then return false end
    if word == "unknown" and flight.latched then return false end
    if word == "confirmed" or word == "failed" then flight.over = true else flight.latched = true end
    run.words[flight.key] = word
    for _, each in ipairs(run.flights) do
        if run.words[each.key] == nil then return true end
    end
    saleBar.settleRun(owner, container, run)
    return true
end

function saleBar.partialWords(run)
    return BBB.FormatLabel("VENDOR_BATCH_PARTIAL",
        "%d of %d sold; the rest are still in your bags.", run.sold or 0, run.of or 0)
end

-- Nil where every stack named was sold.
function saleBar.runWords(owner, run)
    local stopped = run.stopped
    local refusal = type(stopped) == "table" and stopped.refusal or nil
    local reason = type(refusal) == "table" and refusal.reason or nil
    if reason ~= nil and run.failed == 0 and not saleBar.STACK_STAYS[reason] then
        if saleBar.STACK_STOPS[reason] then
            return BBB.FormatLabel("VENDOR_BATCH_STOPPED_ITEM", "sold %d of %d; %s changed.",
                run.sold, run.of, saleBar.stackName(run.list[stopped.index]))
        end
        local clause = callable(owner.VendorRefusalText)
            and owner:VendorRefusalText(reason, refusal.diff, "vendor_sell") or nil
        if type(clause) == "string" then
            return BBB.FormatLabel("VENDOR_BATCH_STOPPED", "sold %d of %d; %s", run.sold, run.of,
                clause)
        end
    end
    if run.sold < run.of then return saleBar.partialWords(run) end
    return nil
end

function saleBar.settleRun(owner, container, run)
    local unknown, failed, sold = false, 0, 0
    for _, each in ipairs(run.flights) do
        local word = run.words[each.key]
        if word == "unknown" then
            unknown = true
        elseif word == "failed" then
            failed = failed + 1
        else
            sold = sold + 1
        end
    end
    run.failed, run.sold = failed, sold
    container.lastRun = run
    local released = false
    if not unknown then
        saleBar.named[run.uid] = nil
        released = callable(UI.ClearUnknownLatch) and UI.ClearUnknownLatch(run.uid) == true
    end
    local sentence = unknown and owner:VendorSaleOutcomeText("unknown") or saleBar.runWords(owner, run)
    local stayed = not unknown and run.stopped ~= nil
    container.said = sentence ~= nil and { key = "batch", kind = unknown and "unknown" or "disarmed",
        failed = (unknown or failed > 0 or run.stopped ~= nil) or nil,
        visit = stayed and visit or nil, sold = stayed and run.before + sold or nil,
        because = function() return sentence end } or nil
    local press = run.press
    local ctx = call(press, "Context")
    local phase = call(press, "Phase")
    if type(ctx) == "table" and ctx.batch == run.shown
        and (phase == "pending" or phase == "blizzard_confirm") then
        local result = unknown and "unknown" or (failed > 0 and "failed" or "confirmed")
        call(press, "Settle", result, result == "failed" and "batch_partial" or nil)
    elseif released and phase ~= "pending" and phase ~= "blizzard_confirm" then
        -- Lets go of a press the kit's deadline left latched, so the next paint can arm it.
        call(press, "Disarm")
        container[run.line] = nil
    end
end

-- Before arming: a latch without a run behind it is checked once against the stacks that press
-- handed the game, and cleared if each answers.
function saleBar.readBatchLatch(owner, container, uid)
    for _, flight in pairs(container.flights or {}) do
        if flight.run ~= nil then return false end
    end
    if not callable(UI.IsUnknownLatched) or not UI.IsUnknownLatched(uid) then return false end
    local named = saleBar.named[uid]
    if type(named) ~= "table" or not callable(owner.VendorSaleOutcome) then return false end
    for _, entry in ipairs(named) do
        local ok, word = pcall(owner.VendorSaleOutcome, owner, entry)
        if not ok or (word ~= "confirmed" and word ~= "failed") then return false end
    end
    saleBar.named[uid] = nil
    UI.ClearUnknownLatch(uid)
    return true
end

function saleBar.batchFailureWords(owner, container, code)
    if code == "batch_partial" and container.lastRun ~= nil then
        return saleBar.partialWords(container.lastRun)
    end
    return saleBar.failureWords(owner, container, code)
end

-- True also where the client cannot say.
function saleBar.under(press)
    return BBB.PlainValue((call(press, "IsMouseOver"))) ~= false
end

-- The picked row's last stack was sold: Sell all must not take the press's place under a resting
-- pointer, or a second click would sell everything.
function saleBar.holdUnder(container)
    if container.press ~= nil and saleBar.under(container.press) then container.batchHold = true end
end

-- Sell gear, brought under the pointer by a click on Keep or Stop keeping or by the last purchase
-- (`gearHold`), is drawn not ready until the pointer has left it once.
function saleBar.holdGear(container)
    -- Where it stands is known once the bar has its place.
    if container.gearHold and container.gear ~= nil then saleBar.fit(container) end
    if container.gear == nil or not saleBar.under(container.gearPress) then container.gearHold = nil end
    call(container.gearPress, "SetNotReady", container.gearHold == true)
end

function saleBar.hookLeave(container, press)
    hook(press, "OnLeave", function()
        if not container.batchHold and not container.gearHold then return end
        container.batchHold, container.gearHold = nil, nil
        call(container, "RepaintSoon")
    end)
end

-- While Sell gear's stop holds the bar's line, Sell all's sum is not on screen. A click on Sell all
-- then only brings its line back; the next click, after the dwell, sells.
function saleBar.takeLineBack(container)
    if saleBar.gearSpeaks(container) ~= "review" then return end
    local press, line = container.batchPress, container.batchLine
    saleBar.takeBar(container, press)
    if line ~= nil then saleBar.showLine(container, line.batch) end
    call(press, "Dwell")
    call(container, "RepaintSoon")
end

-- Built beside Sell in the same family, and drawn not ready while its line's dwell runs. Sell gear
-- stays off the bar's line until it is clicked.
function saleBar.buildBatch(owner, container, lane)
    local bar = container.bar
    local press = UI.ConfirmButton(lane.gear and bar.slots.secondary or bar.slots.primary, {
        family = "vendor_sell", mechanism = "insecure-call",
        kind = lane.gear and "secondary" or "primary",
        key = lane.key, fallback = lane.words(),
        width = lane.gear and 90 or UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        actionBar = not lane.gear and bar or nil,
        calls = container.calls,
        drawSettle = true,
        revalidate = function(ctx) return saleBar.batchRevalidate(owner, container, ctx, lane) end,
        freshnessFromRevalidate = true,
        stages = { {
            perform = function(ctx) return saleBar.batchPerform(container, ctx, lane) end,
            deadlineFn = function()
                return math.floor(BBB.StoredBound(BBB.VENDOR_SETTLE_SECONDS, 10)) + 1
            end,
        } },
        failureSentence = function(code)
            return saleBar.batchFailureWords(owner, container, code)
        end,
        outcome = function(_, result, code)
            if result == "attempted" then
                if container.said ~= nil and container.said.key == "batch" then container.said = nil end
            elseif result == "blocked" then
                -- The list follows the stop: a stack that dropped out leaves the rows, and an
                -- earlier press's words go.
                if container.said ~= nil and container.said.key == "batch" then
                    container.said.visit = nil
                end
                call(container, "RepaintSoon")
            elseif result == "failed" and code ~= "refused_by_client" and code ~= "batch_partial" then
                local sentence = saleBar.batchFailureWords(owner, container, code)
                container.said = { key = "batch", kind = "disarmed", failed = true, visit = visit,
                    sold = visit and #visit.sales, because = function() return sentence end }
                call(container, "RepaintSoon")
            elseif result == "unknown" and code == "no_outcome_observed" then
                saleBar.observe(owner, container)
            end
        end,
        onMechanismChanged = function(_, moved)
            if moved ~= nil and moved ~= "player-executes" then owner:VendorClearSellLatch() end
            container.slotAt = frameNow()
            if callable(container.Repaint) then container:Repaint() end
        end,
    })
    if press ~= nil then
        press._hintFn = function() return saleBar.batchTip(container, lane) end
        -- The kit says nothing on the bar at the end of combat for a press in the secondary place,
        -- so this repaints.
        if lane.gear then
            hook(press, "OnEvent", function(_, event)
                if event == "PLAYER_REGEN_ENABLED" then call(container, "RepaintSoon") end
            end)
        else
            hook(press, "PreClick", function() saleBar.takeLineBack(container) end)
        end
    end
    return press
end

function saleBar.showLine(container, batch)
    local words = saleBar.stacksWords(batch)
    container.bar:SetContext({ total = batch.total, qtyResolver = function() return words end })
end

function saleBar.countPress(container, lane, batch)
    local caption = lane.counted(#batch.entries)
    if container[lane.caption] == caption then return end
    container[lane.caption] = caption
    call(container[lane.press], "SetCaptionWords", function() return caption end)
    -- The bar measures its secondary only when it is laid out; its primary asks for that itself.
    if lane.gear then call(container.bar, "Layout") end
end

-- A changed line disarms the press and starts the dwell again. `quiet` keeps Sell all's line off
-- the bar. Returns the line's stacks, or nil while a stop stands over the same line.
function saleBar.armBatch(owner, container, lane, batch, quiet)
    local press = container[lane.press]
    local phase = call(press, "Phase")
    if saleBar.readBatchLatch(owner, container, lane.uid) then
        if phase ~= "idle" then call(press, "Disarm") end
        container[lane.line] = nil
        phase = call(press, "Phase")
    end
    local line = container[lane.line]
    local ctx = call(press, "Context")
    local review = false
    if line == nil or line.sig ~= batch.sig then
        line = { sig = batch.sig, at = frameNow(), batch = batch }
        container[lane.line] = line
        if phase ~= "idle" and phase ~= "done" then call(press, "Disarm") end
        phase = call(press, "Phase")
    elseif phase == "review" then
        review = true
    end
    local shown = line.batch
    if not lane.gear and not quiet then saleBar.showLine(container, shown) end
    saleBar.countPress(container, lane, shown)
    if review then return nil end
    if not (phase == "armed" and type(ctx) == "table" and ctx.batch == shown) then
        press:SetContext({ taskUid = lane.uid, batch = shown, asOf = frameNow(),
            shownAt = line.at })
    end
    return shown
end

function saleBar.paintBatch(owner, container, press, batch)
    if saleBar.armBatch(owner, container, saleBar.ALL, batch) == nil then return end
    local said = container.said
    -- A refusal is said only at its own visit, and no longer once a later press has stopped.
    if said ~= nil and said.key == "batch" and (said.sold == nil or said.visit == visit)
        and not BBB.ActionKit.inCombat("open") then
        container.bar:SetState(said.kind, { becauseResolver = said.because, failed = said.failed })
    end
end

-- Greyed while the game has the primary's sale.
function saleBar.paintGear(owner, container, phase)
    local press, gear = container.gearPress, container.gear
    if press == nil then return end
    if gear == nil then
        if container.gearLine ~= nil or call(press, "Phase") ~= "idle" then call(press, "Disarm") end
        container.gearLine = nil
    elseif phase == "pending" or phase == "blizzard_confirm" then
        call(press, "Disarm")
        call(press, "SetUIEnabled", false)
        container.gearLine = nil
    else
        saleBar.armBatch(owner, container, saleBar.GEAR, gear)
    end
    saleBar.holdGear(container)
end

-- Why Sell is switched off, and the key for the press's hover; nil while it is offered. Asks the
-- website's release switch, the dock's own and the family's.
function saleBar.switchedOff(owner)
    local off = callable(owner.ActionFamilyReleaseOffText)
        and owner:ActionFamilyReleaseOffText("vendor_sell") or nil
    if type(off) == "string" then return off, "RELEASE_OFF" end
    local word = nil
    if BBB.VENDOR_DOCK_SELL_ENABLED ~= true then
        word = "adapter_disabled"
    elseif callable(owner.VendorDescribe) then
        local ok, row = pcall(owner.VendorDescribe, owner, "vendor_sell")
        if ok and type(row) == "table" and row.available ~= true then
            word = row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported"
        end
    end
    if word == nil or not callable(owner.VendorRefusalText) then return nil end
    return owner:VendorRefusalText(word, { sale = true }, "vendor_sell"),
        word == "adapter_disabled" and "VENDOR_REFUSAL_SALE_DISABLED"
            or "VENDOR_REFUSAL_SALE_UNSUPPORTED"
end

-- Needs the history on, because that records the sales.
function sell.canSell(owner)
    return sell.offered() and BBB.VENDOR_HISTORY_ENABLED ~= false
        and saleBar.switchedOff(owner) == nil
end

--- While this is true, ItemLockBags.lua holds back the game's own Sell All Junk for a grey the
--- player keeps. False with the panel switched off.
function BBB:VendorSellsJunk()
    if not callable(UI.DockOffered) or not callable(UI.DockSwitchedOff) then return false end
    local ok, can = pcall(function()
        return sell.canSell(self) and saleBar.batchOn(self, {}) and UI.DockOffered("merchant")
            and not UI.DockSwitchedOff("merchant")
    end)
    return ok and can == true
end

function sell.settingsTab()
    local info = callable(BBB.PreferenceInfo) and BBB:PreferenceInfo("panel.merchant") or nil
    return type(info) == "table" and info.page or "game"
end

-- Why the list left `n` stacks out, in this list's words, else in Bag space's (`UI.LeftOutWords`).
-- "Bound" is a reason only while the list sells no soulbound gear.
sell.OUT_WORDS = {
    worth = function(n) return BBB.FormatLabel("VENDOR_OUT_WORTH", "%d worth more at auction", n) end,
    disenchant = function(n)
        return BBB.FormatLabel("VENDOR_OUT_DISENCHANT", "%d worth more disenchanted", n)
    end,
    upgrade = function(n)
        if n == 1 then return BBB.FormatLabel("VENDOR_OUT_UPGRADE_ONE", "%d upgrade for you", n) end
        return BBB.FormatLabel("VENDOR_OUT_UPGRADE", "%d upgrades for you", n)
    end,
    bound = function(n)
        if n == 1 then
            return BBB.FormatLabel("VENDOR_OUT_BOUND_ONE", "%d bound you may still want", n)
        end
        return BBB.FormatLabel("VENDOR_OUT_BOUND", "%d bound you may still want", n)
    end,
    damaged = function(n) return BBB.FormatLabel("VENDOR_OUT_DAMAGED", "%d damaged", n) end,
    enchanted = function(n) return BBB.FormatLabel("VENDOR_OUT_ENCHANTED", "%d enchanted", n) end,
    bought_back = function(n)
        return BBB.FormatLabel("VENDOR_OUT_BOUGHT_BACK", "%d you bought back", n)
    end,
    bought_here = function(n) return BBB.FormatLabel("VENDOR_OUT_BOUGHT_HERE", "%d bought here", n) end,
    junk_bag = function(n)
        return BBB.FormatLabel("VENDOR_OUT_JUNK_BAG", "%d in a bag whose junk you keep", n)
    end,
    unread = function(n) return BBB.FormatLabel("DESTROY_OUT_UNREAD", "%d not read yet", n) end,
}
function sell.outWords(why, n)
    local own, shared = sell.OUT_WORDS[why], UI.LeftOutWords
    if own ~= nil and (why ~= "bound" or sell.boundOn(BBB)) then return own(n) end
    return callable(shared) and shared(why == "needed" and "route" or why, n) or nil
end

-- How many item names a reason lists before the ellipsis.
sell.OUT_NAMES = 6

-- The hover over what the list left in the bags, from the last paint's reading: each reason with
-- its count and items. `headed` adds a first line with the total, for the tab, which does not show
-- it.
function sell.outEnter(owner, frame, container, headed)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or not callable(UI.TooltipLine) then return end
    local out = owner:VendorLeftOut(container.left, container.leftBags)
    if out.n == 0 or not pcall(tip.SetOwner, tip, frame, "ANCHOR_TOPLEFT") then return end
    if headed then UI.TooltipLine(tip, "title", TEXT.leftOut(out.n)) end
    for _, group in ipairs(out) do
        UI.TooltipLine(tip, "pair", sell.outWords(group.why, group.n))
        local names = {}
        for i, name in ipairs(group.names) do
            if i > sell.OUT_NAMES then
                names[#names] = names[#names] .. ELLIPSIS
                break
            end
            names[i] = BBB.SafeEcho(name, NAME_BYTES)
        end
        if #names > 0 then UI.TooltipLine(tip, "note", table.concat(names, ", "), nil, true) end
    end
    call(tip, "Show")
end

-- One paint's reading of the lists, each read at most once: `sell()` answers
-- BBB:VendorSellListCarried's three, `worth()` how many rows Worth more counts, `buy()` how many
-- materials Buy next takes and the rows of the list to buy.
function sell.reading(owner, bags, poolless)
    local rows, held, left, worth, takes, wanted
    return {
        buy = function()
            if takes == nil then takes, wanted = sell.toBuy(owner) end
            return takes, wanted
        end,
        sell = function()
            if rows == nil then rows, held, left = owner:VendorSellListCarried(bags) end
            return rows, held, left
        end,
        worth = function()
            if worth == nil then worth = poolless and 0 or owner:VendorWorthMoreCount(bags) end
            return worth
        end,
    }
end

-- The dock's tabs on Retail and WoW Forever, in the order they stand. `handle` is the
-- container's field for the tab's button, `words(count)` its caption, `count` its number, `holds`
-- whether it has a row to act on, both off one paint's reading (sell.reading), and `enter` its hover.
-- `passing`: the tab stands only while it holds one, last, so that its coming moves no other.
sell.TABS = {
    { id = "sell", handle = "tabSell", key = "VENDOR_DOCK_TAB_SELL", words = TEXT.tabSell,
      count = function(read) return sell.unkeptStacks((read.sell())) end,
      holds = function(read) return sell.unkept((read.sell())) > 0 end,
      enter = function(owner, button, container) sell.outEnter(owner, button, container, true) end },
    { id = "worth", handle = "tabWorth", key = "VENDOR_DOCK_TAB_WORTH", words = TEXT.tabWorth,
      count = function(read) return read.worth() end,
      holds = function(read) return read.worth() > 0 end,
      enter = function(_, button, container) sell.lockEnter(button, container.lockWorth) end },
    { id = "buy", handle = "tabBuy", key = "VENDOR_DOCK_TAB_BUY", words = TEXT.tabBuy, passing = true,
      count = function(read) return (read.buy()) end,
      holds = function(read) return (read.buy()) > 0 end,
      enter = function() end },
}

-- The order the dock looks for a tab to open on: selling first brings the gold and the room to buy with.
sell.OPENS = { "sell", "buy", "worth" }

-- The tab the dock opens on: the player's stored choice (BBB:VendorDockListsWorthMore) where it holds
-- a row to act on, else the first of sell.OPENS that does, else the stored one.
function sell.openingTab(owner, read)
    local stored, holds = owner:VendorDockListsWorthMore() and "worth" or "sell", {}
    for _, tab in ipairs(sell.TABS) do holds[tab.id] = tab.holds(read) end
    if holds[stored] then return stored end
    for _, id in ipairs(sell.OPENS) do
        if holds[id] then return id end
    end
    return stored
end

-- Whether, with nothing left to sell, nothing of a sale is in flight or still said over that list.
function sell.resting(container)
    if container.said ~= nil and saleBar.saysLast(container.said) or next(container.flights) ~= nil then
        return false
    end
    for _, press in ipairs({ container.press or false, container.gearPress or false }) do
        local phase = press and call(press, "Phase")
        if phase == "pending" or phase == "blizzard_confirm" or phase == "review" then return false end
    end
    return true
end

-- The tab this paint draws, `tab` the one on show: the list to buy once the last thing to sell has just
-- gone, and back once nothing is left to buy. Whichever press then stands under the pointer waits until
-- the pointer has left it, and a row picked there earlier is let go: its Sell would stand live.
function sell.turned(owner, container, read, tab)
    local selling = sell.unkept((read.sell())) > 0
    if tab == "buy" and (read.buy()) == 0 then
        tab = sell.openingTab(owner, read)
        if tab == "sell" and saleBar.under(container.buyPress) then
            container.batchHold, container.gearHold, container.sellPick = true, true, nil
        end
    elseif tab == "sell" and container.hadSale and not selling and (read.buy()) > 0 then
        if sell.resting(container) then
            -- Buy next may stand wider than Sell, under a pointer on the press beside it (MerchantBuyPaint).
            tab, container.buyHold = "buy", true
            container.said = nil
        else
            -- The turn waits for the sale's own last word.
            selling, container.turnDue = true, true
        end
    end
    container.hadSale = tab == "sell" and selling or nil
    return tab
end

-- A tab chosen here lasts for this showing; the stored choice only decides the tab the dock opens
-- on.
function sell.buildTabs(owner, container, stack, height)
    local row = UI.Frame(stack:Host(), { height = height })
    if row == nil then return end
    container.tabRow = row
    stack:Add(row, { measure = true })
    if callable(UI.ShowSettings) and callable(UI.IconButton) then
        container.settings = UI.IconButton(row, {
            glyph = "navSettings", size = height, glyphSize = 14,
            point = { "TOPRIGHT", row, "TOPRIGHT", 0, 0 },
            tooltipFn = TEXT.settingsTip,
            onClick = function() UI.ShowSettings(sell.settingsTab(), "panels") end,
        })
    end
    local tabs = {}
    for i, tab in ipairs(sell.TABS) do
        tabs[i] = { id = tab.id, key = tab.key, fallback = tab.words() }
    end
    container.counts = {}
    container.tabs = UI.TabBar(row, {
        tabs = tabs,
        room = function() return sell.tabRoom(container) end,
        point = { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        wrap = true,
        onSelect = function(id) sell.chooseTab(container, id) end,
    })
    local bar = container.tabs
    if bar == nil then return end
    -- Three tabs of a long language at a large text size stand in two lines.
    function row:ContentHeight() return (select(2, bar:Rows())) end
    for _, tab in ipairs(sell.TABS) do
        -- Kept on the container, because the bar holds its buttons in a table that a walk over
        -- frames does not reach.
        local button = bar.tabs[tab.id]
        container[tab.handle] = button
        call(button, "SetWords", function() return tab.words(container.counts[tab.id]) end)
        if tab.passing then call(button, "Hide") end
        hook(button, "OnEnter", function(self) tab.enter(owner, self, container) end)
        hook(button, "OnLeave", sell.lockLeave)
        -- A click on the open tab drops the picked row, so the press over the whole list comes
        -- back. The bar itself ignores that click.
        hook(button, "OnClick", function()
            local turned = container.turned
            container.turned = nil
            if not turned and container.tab == tab.id and container.selectedId ~= nil then
                call(container.list, "SetSelection", {})
            end
        end)
    end
    bar:Layout()
    call(row, "SetScript", "OnSizeChanged", function() bar:Layout() end)
end

-- The locked stacks the list leaves out, in the words the Destroy page and Bag space use.
function sell.lockEnter(tab, n)
    n = tonumber(n) or 0
    local tip = rawget(_G, "GameTooltip")
    if n <= 0 or type(tip) ~= "table" or not callable(UI.TooltipLine) then return end
    if not pcall(tip.SetOwner, tip, tab, "ANCHOR_TOPLEFT") then return end
    local words = label("ITEM_LOCK_REASON", "Locked")
    if callable(BBB.ItemLockMark) then words = BBB.ItemLockMark(words) end
    UI.TooltipLine(tip, "pair", BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, n))
    call(tip, "Show")
end

function sell.lockLeave(tab)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) == "table" and tab ~= nil and BBB.PlainValue(call(tip, "GetOwner")) == tab then
        call(tip, "Hide")
    end
end

-- What the settings press and the gap before it leave.
function sell.tabRoom(container)
    local width = tonumber((call(container.tabRow, "GetWidth"))) or 0
    if width <= 0 then width = UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end
    local press = tonumber((call(container.settings, "GetWidth"))) or 0
    if press > 0 then width = width - press - themeSpace("sm", 4) end
    return width
end

-- Selections made by the bar as it is built and by the paint find the list already shown, so they
-- do nothing.
function sell.chooseTab(container, id)
    if container.tabs == nil or container.tab == id then return end
    container.view, container.turned = id, true
    call(container, "Repaint")
end

function sell.countTabs(container, read)
    local moved = false
    for _, tab in ipairs(sell.TABS) do
        local n = tab.count(read)
        if container.counts[tab.id] ~= n then
            container.counts[tab.id], moved = n, true
            call(container[tab.handle], "Refresh")
            if tab.passing then call(container[tab.handle], n > 0 and "Show" or "Hide") end
        end
    end
    if moved then call(container.tabs, "Layout") end
end

variantRule.NAMES_MAX = 12
function variantRule.names(list)
    local lines = {}
    for i, piece in ipairs(list) do
        if i > variantRule.NAMES_MAX then
            lines[#lines + 1] = ELLIPSIS
            break
        end
        local name = piece.name and BBB.SafeEcho(piece.name, NAME_BYTES)
            or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", piece.itemId)
        lines[#lines + 1] = BBB.FormatLabel("VENDOR_DOCK_ITEM_COUNT", "%s ×%d", name, piece.qty)
    end
    return table.concat(lines, "\n")
end

-- The same hover over the list's empty sentence when that sentence counts these pieces. It is
-- hidden otherwise, because a shown frame takes the pointer.
function variantRule.holdAloneHover(container)
    local view = container.list and container.list.stateView
    local line = type(view) == "table" and view.because or nil
    local wanted = container.unpricedAlone ~= nil and line ~= nil
        and call(view, "IsShown") ~= false
    local hover = container.aloneHover
    if hover == nil and wanted and callable(UI.AttachTooltip) then
        hover = UI.Frame(view, {})
        if hover == nil then return end
        call(hover, "SetAllPoints", line)
        if not call(hover, "SetMouseMotionEnabled", true) then call(hover, "EnableMouse", true) end
        UI.AttachTooltip(hover, { bodyFn = function() return container.unpricedNames end })
        container.aloneHover = hover
    end
    call(hover, wanted and "Show" or "Hide")
end

-- The hover over an empty list's "3 left out": what was left, and why.
function sell.holdOutHover(owner, container)
    local view = container.list and container.list.stateView
    local line = type(view) == "table" and view.because or nil
    local wanted = container.outAlone == true and line ~= nil and call(view, "IsShown") ~= false
    if container.outHover == nil and wanted then
        local hover = UI.Frame(view, {})
        if hover == nil then return end
        call(hover, "SetAllPoints", line)
        if not call(hover, "SetMouseMotionEnabled", true) then call(hover, "EnableMouse", true) end
        hook(hover, "OnEnter", function(self) sell.outEnter(owner, self, container) end)
        hook(hover, "OnLeave", sell.lockLeave)
        container.outHover = hover
    end
    call(container.outHover, wanted and "Show" or "Hide")
end

-- Splits a sentence into `{ before, figure, after }` by formatting it with a mark in the figure's
-- place. Returns the whole sentence where a translation lost the mark.
sell.MARK = "\001"
function sell.figureParts(sentence, figure)
    local marked = sentence(sell.MARK)
    local at = marked:find(sell.MARK, 1, true)
    if at == nil then return sentence(figure) end
    return { marked:sub(1, at - 1), figure, marked:sub(at + #sell.MARK) }
end

-- The client can fold a line before a coin, so a figure may lose a coin to the next line. A figure
-- that would not end on the line it starts on gets a line of its own, measured with the client's
-- own fold on `probe`.
function sell.figureLine(probe, width, part)
    if type(part) ~= "table" then return part end
    local before, figure, after = part[1], part[2], part[3]
    if probe == nil or type(width) ~= "number" or width <= 1 or not before:find("%S") then
        return before .. figure .. after
    end
    call(probe, "SetWidth", width)
    fitting = before .. (figure:match("^[^|%s]+") or figure)
    call(probe, "SetResolver", fittingText)
    local starts = UI.TextHeight(probe, 0)
    fitting = before .. figure .. (after:match("^%S*") or "")
    call(probe, "SetResolver", fittingText)
    local ends = UI.TextHeight(probe, 0)
    -- A hidden region must not go on holding a figure.
    fitting = ""
    call(probe, "Clear")
    -- The client answers 0 for a string it has not folded yet, so there is nothing to decide by.
    if starts <= 0 or ends <= 0 or ends <= starts + 0.5 then return before .. figure .. after end
    return before:gsub("%s+$", "") .. "|n" .. figure .. after
end

-- Said again when the title's width changes, because where a figure falls changes with it.
function sell.sayTitle(callout)
    local width = tonumber((call(callout.title and callout.title.text, "GetWidth")))
    callout.saidWidth = width
    local parts = callout.parts
    if parts == nil then return say(callout.title, nil) end
    local out = {}
    for i, part in ipairs(parts) do out[i] = sell.figureLine(callout.probe, width, part) end
    say(callout.title, table.concat(out, "\n"))
end

local function buildDock(owner, container)
    if not widgetsReady() then return false end
    local stack = UI.Stack(container, {
        gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return false end
    container.stack = stack
    container.flights, container.calls = {}, {}
    function container:Fit() saleBar.fit(self) end
    local host = stack:Host()
    local rowHeight = themeRow("header", 22)
    if sell.offered() then sell.buildTabs(owner, container, stack, rowHeight) end
    container.visit = UI.TextBlock(host, { maxLines = 3, font = "body", color = "text.hi" })
    stack:Add(container.visit, { measure = true })
    container.full = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.mid" })
    stack:Add(container.full, { measure = true })
    -- Points at the task list's vendor rows, which the Vendor section works through. Retail and WoW
    -- Forever say it only where no press does.
    container.tasks = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.tasks, { measure = true })

    -- The glyph is there because a state is never shown by colour alone.
    local callout = UI.Frame(host, {})
    container.warning = callout
    callout.glyph = UI.Badge(callout, { width = 14, state = "warn",
        point = { "TOPLEFT", callout, "TOPLEFT", 0, -1 } })
    callout.title = UI.TextBlock(callout, { maxLines = 4, font = "body", color = "text.hi",
        point = { { "TOPLEFT", callout, "TOPLEFT", 18, 0 },
            { "TOPRIGHT", callout, "TOPRIGHT", 0, 0 } } })
    callout.next = UI.TextBlock(callout, { maxLines = 2, font = "small", color = "text.mid",
        point = { { "TOPLEFT", callout.title or callout, "BOTTOMLEFT", 0, -2 },
            { "TOPRIGHT", callout.title or callout, "BOTTOMRIGHT", 0, -2 } } })
    callout.age = UI.TextBlock(callout, { maxLines = 2, font = "small", color = "text.low",
        point = { { "TOPLEFT", callout.next or callout, "BOTTOMLEFT", 0, -2 },
            { "TOPRIGHT", callout.next or callout, "BOTTOMRIGHT", 0, -2 } } })
    if sell.offered() and callout.title then
        callout.probe = UI.Label(callout, { font = "body", wrap = true, maxLines = 8, width = 1 })
        call(callout.probe, "Hide")
        if callable(callout.title.HookScript) then
            pcall(callout.title.HookScript, callout.title, "OnSizeChanged", function()
                local width = tonumber((call(callout.title.text, "GetWidth")))
                if callout.parts ~= nil and width ~= callout.saidWidth then
                    sell.sayTitle(callout)
                end
            end)
        end
    end
    function callout:ContentHeight()
        if type(self.IsShown) == "function" and not self:IsShown() then return 0 end
        local h = 0
        for _, part in ipairs({ self.title, self.next, self.age }) do
            if part ~= nil and callable(part.ContentHeight) then
                local each = part:ContentHeight() or 0
                if each > 0 then h = h + each + 2 end
            end
        end
        return h
    end
    stack:Add(callout, { measure = true })
    -- The callout is measured while hidden, so its lines can fold differently once it has its
    -- width; the dock is then laid out again. Hooked, because the block's own size script folds its
    -- text.
    local function remeasure()
        if container.fitSoon then return end
        if callable(BBB.ClientAfter) and BBB.ClientAfter(0, function()
            container.fitSoon = nil
            pcall(saleBar.fit, container)
        end) then
            container.fitSoon = true
            return
        end
        call(stack, "ScheduleReflow")
    end
    for _, part in ipairs({ callout.title, callout.next, callout.age }) do
        if type(part) == "table" and callable(part.HookScript) then
            pcall(part.HookScript, part, "OnSizeChanged", remeasure)
        end
    end
    -- Only the Classic dock needs a heading; the tabs name the lists elsewhere.
    if not sell.offered() then
        local headRow = UI.Frame(host, { height = 16 })
        container.headRow = headRow
        container.heading = UI.Label(headRow, { font = "body", color = "text.head",
            point = { "LEFT", headRow, "LEFT", 0, 0 } })
        if container.heading then container.heading:SetResolver(TEXT.dockWorthMore) end
        stack:Add(headRow, { height = 16 })
    end
    container.list = UI.List(host, {
        -- Under a tab that names the list, the empty state needs no title.
        emptyState = { titleResolver = function()
                if sell.offered() then return nil end
                return TEXT.dockWorthMore()
            end,
            becauseResolver = function() return container.emptyText or TEXT.dockNothingWorth() end },
        -- What the list to buy has lit is what its press buys, so a click on such a line is that file's to answer.
        keepsPick = function(id) return container.tab == "buy" and owner:MerchantBuyClicked(container, id) end,
        -- By the row's stable id. Another pick disarms the press, and the paint that draws its line
        -- arms it again. Several at once are lit by the list to buy's own paint and are no pick.
        onSelectionChanged = function(list)
            local ok, ids = pcall(list.Selection, list)
            local id = ok and type(ids) == "table" and #ids == 1 and ids[1] or nil
            if id == container.selectedId then return end
            container.selectedId = id
            if container.tab == "buy" then
                owner:MerchantBuyPaint(container, true)
                return
            end
            container.said = nil
            if container.bar ~= nil or container.footKeep ~= nil then
                saleBar.paint(owner, container)
            end
        end,
    })
    container.provider = makeWorthProvider(host)
    container.provider.list = container.list
    -- The list fills the dock, so the source line and the press stay at its foot.
    if container.list then
        container.listSpec = { fill = true, min = saleBar.LIST_FLOOR }
        stack:Add(container.list, container.listSpec)
        if callable(container.list.HookScript) then
            pcall(container.list.HookScript, container.list, "OnSizeChanged", function()
                container.provider:HoldWords()
            end)
        end
    end
    function container:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        self.provider:Refit()
        if self.provider:ForgetHeld() then call(self.list, "SetProvider", self.provider) end
        self.provider:HoldWords()
        call(self.list, "Invalidate")
    end
    if callable(UI.OnThemeChange) then UI.OnThemeChange(container) end
    -- Why a realm without market prices lists nothing. In the worth-more list it also counts the
    -- WoW Forever pieces nothing could judge, named on its hover.
    container.noPool = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.noPool, { measure = true })
    if sell.offered() and container.noPool and callable(UI.AttachTooltip) then
        local hover = UI.Frame(container.noPool, {})
        call(hover, "SetAllPoints", container.noPool)
        if not call(hover, "SetMouseMotionEnabled", true) then call(hover, "EnableMouse", true) end
        UI.AttachTooltip(hover, { bodyFn = function() return container.unpricedNames end })
        container.unpricedHover = hover
    end
    -- Classic needs three lines to keep the age in view. Retail and WoW Forever show the age alone,
    -- with the whole sentence on the hover.
    container.source = UI.TextBlock(host, { maxLines = sell.offered() and 1 or 3,
        font = "small", color = "text.low" })
    stack:Add(container.source, { measure = true })
    if sell.offered() and container.source and callable(UI.AttachTooltip) then
        local hover = UI.Frame(container.source, {})
        call(hover, "SetAllPoints", container.source)
        if not call(hover, "SetMouseMotionEnabled", true) then call(hover, "EnableMouse", true) end
        UI.AttachTooltip(hover, { bodyFn = function() return container.sourceWhole end })
        container.sourceHover = hover
    end
    local foot = UI.Frame(host, { height = rowHeight })
    container.foot = foot
    -- Opens the task list while it holds a vendor task, else the history.
    container.open = UI.Button(foot, {
        kind = "secondary", width = 120, height = rowHeight, fit = true, minWidth = 120,
        key = "VENDOR_OPEN_HISTORY", fallback = TEXT.openHistory(),
        point = { "RIGHT", foot, "RIGHT", 0, 0 },
        onClick = function()
            if saleBar.settling(container) then return end
            openVendorTab(container.openTab or "history")
        end,
    })
    -- Keep or Stop keeping takes the same place over a picked row (Retail and WoW Forever).
    if sell.offered() then
        container.footKeep = UI.Button(foot, {
            kind = "secondary", width = 120, height = rowHeight, fit = true, minWidth = 120,
            key = "BAG_SPACE_KEEP", fallback = TEXT.keep(),
            point = { "RIGHT", foot, "RIGHT", 0, 0 },
            onClick = function() saleBar.keepPress(owner, container, true, true) end,
        })
        container.footStop = UI.Button(foot, {
            kind = "secondary", width = 120, height = rowHeight, fit = true, minWidth = 120,
            key = "VENDOR_DOCK_STOP_KEEPING", fallback = TEXT.stopKeeping(),
            point = { "RIGHT", foot, "RIGHT", 0, 0 },
            onClick = function() saleBar.keepPress(owner, container, false, true) end,
        })
        call(container.footKeep, "Hide")
        call(container.footStop, "Hide")
    end
    stack:Add(foot, { height = rowHeight })

    -- Returns whether the age counts seconds. Retail and WoW Forever show the age alone, with the
    -- whole sentence on the hover.
    local function paintSource()
        local text, ticking, single = ageSummary(owner, container.figures or {}, sell.offered())
        local sentence = nil
        if text ~= nil and single then
            sentence = BBB.FormatLabel("VENDOR_DOCK_SOURCE",
                "Auction values: min buyout or market value · %s", text)
        elseif text ~= nil then
            sentence = BBB.FormatLabel("VENDOR_DOCK_SOURCE_OLDEST",
                "Auction values: min buyout or market value · oldest price: %s",
                text)
        end
        container.sourceAge = sell.offered() and sentence ~= nil and text or nil
        -- Only when every figure the line dates is after the house's cut may the line say so; a
        -- callout's figures are not. The shorter form keeps the cut where the longer one does not
        -- fit.
        local afterCut = container.sourceAge ~= nil and container.afterCut == true
        container.sourceShort = afterCut and BBB.FormatLabel("VENDOR_DOCK_SOURCE_NET_SHORT",
            "Prices after AH cut: %s", text) or nil
        container.sourceWhole = (afterCut and sentence ~= nil)
            and (sentence .. "\n" .. TEXT.auctionCut()) or sentence
        if container.sourceAge ~= nil then
            if afterCut then
                say(container.source, BBB.FormatLabel("VENDOR_DOCK_SOURCE_NET_CUT",
                    "Auction prices after the cut: %s", text))
            else
                say(container.source, single
                    and BBB.FormatLabel("VENDOR_DOCK_SOURCE_CUT", "Auction prices: %s", text)
                    or BBB.FormatLabel("VENDOR_DOCK_SOURCE_OLDEST_CUT",
                        "Auction prices, oldest: %s", text))
            end
            saleBar.keepAge(container)
        else
            say(container.source, sentence)
        end
        call(container.sourceHover, sentence ~= nil and "Show" or "Hide")
        return ticking
    end

    -- Every warning is valued again now, so one whose price has closed or fallen below the
    -- threshold is gone. Returns the sentences, the figures they show, and whether a "buy it back"
    -- line must follow: while the Buyback tab holds one of these sales (a locked, kept or needed
    -- stack's sentence already says it). A last sighting states its own age and is not among the
    -- figures.
    local function warningLines(current)
        local lines, figures, back, keptMemo = {}, {}, false, {}
        for _, stored in ipairs(current and current.open and current.warnings or {}) do
            local sale = type(stored.sale) == "table" and stored.sale or nil
            -- Once its own reason has passed, the sale is judged like any other.
            local own = (stored.held or stored.kept or stored.needed)
                and itemLock.stands(owner, stored, keptMemo)
            local warning = not own and not (sale and sale.bound)
                and owner:VendorSaleWarning(stored.itemId, stored.qty, stored.vendorTotal,
                    stored.link, sale and sale.quality) or nil
            if own then
                lines[#lines + 1] = itemLock.soldLine(stored)
            elseif warning ~= nil then
                back = back or itemLock.inBuyback(sale)
                warning.name = stored.name
                local name = warning.name or itemFacts(warning.itemId)
                    or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", warning.itemId)
                local worth = coins(owner, warning.seenUnit or warning.auctionTotal)
                local ago = warning.seenUnit and variantRule.ago(owner, warning.seenAt)
                if worth ~= nil and ago then
                    lines[#lines + 1] = sell.figureParts(function(figure)
                        return BBB.FormatLabel("VENDOR_WARN_SEEN_AUCTION",
                            "%s ×%d: last-seen min buyout %s, %s", name, warning.qty, figure, ago)
                    end, worth)
                elseif worth ~= nil and warning.seenUnit == nil then
                    -- The item's figure, not this version's own, so the line says "any variant".
                    local anyVariant = warning.variant ~= nil and type(warning.quote) == "table"
                        and warning.quote.variantExact ~= true
                    lines[#lines + 1] = sell.offered() and sell.figureParts(function(figure)
                            if anyVariant then
                                return BBB.FormatLabel("VENDOR_WARN_WORTH_AUCTION_ANY_VARIANT",
                                    "%s ×%d: %s at auction, any variant", name, warning.qty, figure)
                            end
                            return BBB.FormatLabel("VENDOR_WARN_WORTH_AUCTION",
                                "%s ×%d is worth %s at auction", name, warning.qty, figure)
                        end, worth)
                        or BBB.FormatLabel("VENDOR_WARN_WORTH",
                            "%s ×%d is worth %s on the auction house", name, warning.qty, worth)
                    figures[#figures + 1] = warning
                end
            end
        end
        return lines, figures, back
    end

    -- Returns the figures it shows.
    local function paintWarnings()
        local lines, figures, back = warningLines(owner:VendorVisit())
        local shown = #lines > 0
        callout.parts = shown and lines or nil
        sell.sayTitle(callout)
        say(callout.next, shown and back and (sell.offered()
            and label("VENDOR_WARN_NEXT_BUYBACK", "Buy it back on the Buyback tab.")
            or label("VENDOR_WARN_NEXT", "Buy it back on the merchant's Buyback tab.")) or nil)
        local age, _, single = ageSummary(owner, figures, sell.offered())
        -- Here the age comes without words of its own, so the line says whose age it is.
        if age ~= nil and sell.offered() then
            age = single and BBB.FormatLabel("VENDOR_DOCK_SOURCE_CUT", "Auction prices: %s", age)
                or BBB.FormatLabel("VENDOR_DOCK_SOURCE_OLDEST_CUT", "Auction prices, oldest: %s", age)
        end
        say(callout.age, age)
        call(callout, shown and "Show" or "Hide")
        return figures
    end

    local function paint()
        local current = owner:VendorVisit()
        -- A sale bought back is counted beside the line instead.
        local standing, back, kept = {}, 0, 0
        for _, sale in ipairs(current and current.open and current.sales or {}) do
            if sale.boughtBack then
                back = back + 1
            else
                standing[#standing + 1] = sale
                kept = kept + sale.total
            end
        end
        -- Retail and WoW Forever speak of a visit only once something was sold or bought back; the
        -- Classic dock always has a line.
        local terse = sell.offered()
        local line
        if #standing == 1 then
            local sale = standing[1]
            local name = sale.name or itemFacts(sale.itemId)
                or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", sale.itemId)
            line = terse and BBB.FormatLabel("VENDOR_DOCK_SOLD_ONE", "Sold %s ×%d for %s",
                    name, sale.qty, coins(owner, kept) or "?")
                or BBB.FormatLabel("VENDOR_DOCK_VISIT_ONE", "This visit: sold %s ×%d for %s.",
                    name, sale.qty, coins(owner, kept) or "?")
        elseif #standing > 1 then
            local items = 0
            for _, sale in ipairs(standing) do items = items + sale.qty end
            line = terse and BBB.FormatLabel("VENDOR_DOCK_SOLD",
                    "Sold %d items in %d sales for %s", items, #standing,
                    coins(owner, kept) or "?")
                or BBB.FormatLabel("VENDOR_DOCK_VISIT",
                    "This visit: sold %d items in %d sales for %s.", items, #standing,
                    coins(owner, kept) or "?")
        elseif back > 0 then
            line = terse and label("VENDOR_DOCK_ALL_BACK", "Bought back everything you sold.")
                or label("VENDOR_DOCK_VISIT_ALL_BACK",
                    "This visit: you bought back everything you sold.")
        elseif not terse then
            line = label("VENDOR_DOCK_VISIT_NONE",
                "Nothing sold at this merchant yet; your sales are recorded as you make them.")
        end
        if back > 0 and #standing > 0 then
            local notCounted = BBB.FormatLabel("VENDOR_BOUGHT_BACK_NOT_COUNTED",
                "Bought back, not counted: %d.", back)
            line = terse and BBB.FormatLabel("VENDOR_TOTALS_JOIN", "%s · %s", line, notCounted)
                or (line .. " " .. notCounted)
        end
        -- A sale the full history could not keep is still counted here, and this line says it was
        -- not recorded.
        local unrecorded = current and current.open and current.unrecorded or 0
        local full = nil
        if unrecorded == 1 then
            full = terse and label("VENDOR_DOCK_FULL_ONE",
                    "History full: 1 sale not recorded; clear older sales.")
                or label("VENDOR_DOCK_UNRECORDED_ONE",
                    "Your vendor history is full, so this sale was not recorded; clear older sales in the Vendor section's History tab.")
        elseif unrecorded > 1 then
            full = terse and BBB.FormatLabel("VENDOR_DOCK_FULL",
                    "History full: %d sales not recorded; clear older sales.", unrecorded)
                or BBB.FormatLabel("VENDOR_DOCK_UNRECORDED",
                    "Your vendor history is full, so %d sales at this visit were not recorded; clear older sales in the Vendor section's History tab.",
                    unrecorded)
        end
        local poolless = noPricePool(owner)
        -- One reading of the bags for the whole paint.
        local bags = currentBags()
        local read = sell.reading(owner, bags, poolless)
        -- The tab chosen at this showing, by a click or once as the dock opened: it turns by itself
        -- only between the list to sell and the list to buy, as one of them runs out (sell.turned).
        local tab = "worth"
        if terse then
            tab = sell.turned(owner, container, read, container.view or sell.openingTab(owner, read))
            if call(container, "IsVisible") ~= false then container.view = tab end
        end
        local worth, buying = tab == "worth", tab == "buy"
        -- With the history off nothing records a sale, so the list has no press, and one line says
        -- so.
        if terse and BBB.VENDOR_HISTORY_ENABLED == false then
            line = nil
            full = tab == "sell" and TEXT.dockSellNoHistory() or nil
        end
        say(container.visit, line)
        say(container.full, full)
        -- Contained, so an error in another file's read does not cost the sale warnings below.
        local waiting = 0
        if callable(owner.LogisticsTaskListWaiting) then
            local ok, count = pcall(owner.LogisticsTaskListWaiting, owner, "vendor")
            waiting = ok and tonumber(count) or 0
        end
        local openTab = waiting > 0 and "plan" or "history"
        if container.openTab ~= openTab and container.open ~= nil then
            container.openTab = openTab
            call(container.open, "SetWords", openTab == "plan" and TEXT.openTasks
                or TEXT.openHistory)
            call(container.barOpen, "SetWords", openTab == "plan" and TEXT.openTasks
                or TEXT.openHistory)
        end
        if callable(UI.SectionPress) then
            UI.SectionPress(container.open, "vendor")
            UI.SectionPress(container.barOpen, "vendor")
        end
        local warned = paintWarnings()
        if container.tab ~= tab then
            -- A pick belongs to its list. The list to sell's pick waits for its tab to come back.
            if container.tab == "sell" then container.sellPick = container.selectedId end
            container.backPick = tab == "sell" and container.sellPick or nil
            container.tab = tab
            -- Cleared first, so the list's callback does not take this for the player's new pick.
            container.selectedId = nil
            if container.list and callable(container.list.SetSelection) then
                container.list:SetSelection({})
            end
            -- A stop standing over the other list's press goes with it.
            local phase = call(container.press, "Phase")
            if phase ~= "pending" and phase ~= "blizzard_confirm" then
                call(container.press, "Disarm")
            end
            container.line = nil
        end
        -- Also where the panel stays: a tab clicked as its last line goes is not the one on show.
        call(container.tabs, "Select", tab)
        container.outAlone = false
        local list, priced
        if worth then
            -- Without a price pool this list could never fill, so the reason stands in its place.
            container.poolless = poolless
            local unjudged = {}
            if poolless then
                list = {}
            else
                list, unjudged = owner:VendorWorthMoreCarried(bags, terse)
            end
            -- Both lists then show the figure they weigh against the vendor's price.
            if terse then
                for _, row in ipairs(list) do row.auctionNet = sell.afterCut(owner, row.auctionTotal) end
            end
            -- Rows without a figure on screen must not be dated by the source line.
            priced = {}
            for _, row in ipairs(list) do
                if row.seenUnit == nil and row.kept ~= true then priced[#priced + 1] = row end
            end
            -- While a piece nothing could judge is carried there is no all-clear. The line about it
            -- stands under the rows, or with no row in the all-clear's place.
            local clause = terse and type(unjudged) == "table" and #unjudged > 0
                and TEXT.unpricedVariants(#unjudged) or nil
            container.unpricedAlone = #list == 0 and clause or nil
            say(container.noPool, poolless
                and (terse and TEXT.noPricesShort() or TEXT.dockNoPrices())
                or (container.unpricedAlone == nil and clause) or nil)
            container.unpricedNames = clause and variantRule.names(unjudged) or nil
            container.listHidden = poolless
        elseif buying then
            container.poolless = false
            container.unpricedNames, container.unpricedAlone, container.listHidden = nil, nil, false
            list, priced = select(2, read.buy()), {}
            for _, row in ipairs(list) do
                if row.auctionTotal ~= nil then priced[#priced + 1] = row end
            end
        else
            -- This list stands on any realm: junk needs no price.
            container.poolless = false
            container.unpricedNames, container.unpricedAlone, container.listHidden = nil, nil, false
            list = read.sell()
            priced = {}
            for _, row in ipairs(list) do
                if row.rule == "priced" and row.kept ~= true then priced[#priced + 1] = row end
            end
        end
        call(container.unpricedHover, (container.unpricedNames and not container.unpricedAlone)
            and "Show" or "Hide")
        -- The quote is nil for every item exactly when no source is open, so any carried item will
        -- do.
        local anyOpen = #priced > 0
        if not anyOpen and not buying and not (poolless and not worth) and callable(owner.ItemPriceQuote) then
            local carried = carriedItemId(bags)
            anyOpen = carried ~= nil and owner:ItemPriceQuote(carried) ~= nil
        end
        if worth then
            if terse then
                container.emptyText = container.unpricedAlone
                    or (anyOpen and TEXT.worthNone() or TEXT.noPricesShort())
            else
                container.emptyText = anyOpen and TEXT.dockNothingWorth() or TEXT.dockNoPrices()
            end
            container.provider.columns = container.provider.worthColumns
        elseif buying then
            say(container.noPool, nil)
            container.provider.columns = #priced > 0 and container.provider.buyColumns
                or container.provider.buyPlain
        else
            -- An empty list says how many stacks it left; their reasons are on the hover.
            local out = #list == 0 and owner:VendorLeftOut((select(3, read.sell())), bags) or nil
            container.outAlone = out ~= nil and out.n > 0
            container.emptyText = container.outAlone and TEXT.leftOut(out.n) or TEXT.dockSellEmpty()
            say(container.noPool, (poolless and TEXT.dockSellNoPool())
                or (not anyOpen and TEXT.dockSellNoPrices()) or nil)
            -- Also drawn for outgrown gear, whose "Bound" there tells it from what Sell all takes.
            container.provider.columns = (#priced > 0 or sell.unkeptStacks(list, true) > 0)
                and container.provider.sellColumns or container.provider.junkColumns
        end
        if container.tabs ~= nil then
            container.left, container.leftBags = (select(3, read.sell())), bags
            container.lockWorth = poolless and 0 or sell.heldWorth(owner, bags)
            sell.countTabs(container, read)
        end
        -- On Retail and WoW Forever the Open task list press says this, so the line stands only
        -- while Sell gear has that place.
        local tasks = nil
        if waiting > 0 and (not terse or saleBar.gearTakesPlace(owner, container, list)) then
            tasks = waiting == 1 and label("VENDOR_DOCK_TASKS_ONE",
                    "Your task list has 1 vendor task, in the Vendor section.")
                or BBB.FormatLabel("VENDOR_DOCK_TASKS",
                    "Your task list has %d vendor tasks, in the Vendor section.", waiting)
        end
        say(container.tasks, tasks)
        -- An empty list's own state has the same words as the heading, so the heading goes.
        container.headWanted = #list > 0
        call(container.headRow, container.headWanted and "Show" or "Hide")
        call(container.list, container.listHidden and "Hide" or "Show")
        container.provider:Fill(list)
        container.provider:Fit(tab, terse and ((current and current.serial) or 0) or nil)
        if container.list then container.list:SetProvider(container.provider) end
        variantRule.holdAloneHover(container)
        sell.holdOutHover(owner, container)
        container.provider:HoldWords()
        if container.selectedId ~= nil and not container.provider:HasId(container.selectedId)
            and container.list and callable(container.list.SetSelection) then
            local said = container.said
            if not buying then saleBar.holdUnder(container) end
            container.list:SetSelection({})
            container.selectedId = nil
            -- The row may have gone for the very reason its press was refused, so that reason stays
            -- on screen until the next press or sale.
            if said ~= nil and said.fresh and visit ~= nil then
                container.said = { key = "batch", kind = said.kind, failed = said.failed,
                    because = said.because, visit = visit, sold = #visit.sales }
            end
        end
        local pick = container.backPick
        container.backPick = nil
        if pick ~= nil and container.provider:HasId(pick) and container.list
            and callable(container.list.SetSelection) then
            container.selectedId = pick
            container.list:SetSelection({ pick })
        end
        -- Only figures on screen may be dated.
        local figures = {}
        for _, row in ipairs(priced) do figures[#figures + 1] = row end
        for _, warning in ipairs(warned) do figures[#figures + 1] = warning end
        container.figures = figures
        container.afterCut = #priced > 0 and #warned == 0 and not buying
        local ticking = paintSource()
        -- Ages that tick repaint themselves, so the retraction's slower repaint can leave an
        -- open-ended source alone.
        if #figures > 0 and callable(UI.ArmPriceRetraction) then
            UI.ArmPriceRetraction(container, paint, ticking)
        elseif callable(UI.StandDownPriceRetraction) then
            UI.StandDownPriceRetraction(container)
        end
        if ticking then
            -- A source that closed since the last tick repaints everything.
            tickAges(container, function()
                local first = figures[1]
                if first ~= nil and callable(owner.ItemPriceQuote)
                    and owner:ItemPriceQuote(first.itemId) == nil then
                    paint()
                    return false
                end
                paintWarnings()
                return paintSource()
            end)
        else
            container._ageGeneration = (container._ageGeneration or 0) + 1
        end
        saleBar.observe(owner, container, true)
        if container.turnDue and sell.resting(container) then call(container, "RepaintSoon") end
        container.turnDue = nil
        -- The bar that goes makes its room first: a press is held or not by where it stands.
        local buys = terse and callable(owner.MerchantBuyPaint)
        if buys and not buying then owner:MerchantBuyPaint(container, false) end
        saleBar.paint(owner, container)
        if buys and buying then owner:MerchantBuyPaint(container, true, list) end
        saleBar.fit(container)
        if container.said ~= nil then container.said.fresh = nil end
    end

    function container:Repaint()
        local ok, shown = pcall(self.IsVisible, self)
        if ok and shown == false then
            -- The closed panel's tab counts what waits behind it.
            if callable(UI.DockWaitingMoved) then pcall(UI.DockWaitingMoved, "merchant") end
            return false
        end
        paint()
        return true
    end
    -- One paint per frame: a sale announces three times (bags, buyback list, money).
    local paintArmed = false
    local function paintSoon()
        paintArmed = false
        container:Repaint()
    end
    function container:RepaintSoon()
        if paintArmed then return end
        if callable(BBB.ClientAfter) and BBB.ClientAfter(0, paintSoon) then
            paintArmed = true
            return
        end
        self:Repaint()
    end
    listen(function() container:RepaintSoon() end)
    call(container, "SetScript", "OnShow", function(self) self:Repaint() end)
    call(container, "SetScript", "OnHide", function(self)
        -- The next showing starts afresh: its own tab, nothing picked, new measures.
        self.view, self.sellPick, self.batchHold, self.gearHold = nil, nil, nil, nil
        self.hadSale, self.buyHold, self.buyPicked = nil, nil, nil
        -- The id first, so the list's selection callback finds nothing changed.
        self.selectedId, self.said, self.footShown = nil, nil, nil
        call(self.list, "SetSelection", {})
        self.provider:ForgetHeld()
        warnUnlessDocked(owner)
    end)
    sell.docks[container] = true
    paint()
    return true
end

-- Changed in Settings: open docks turn at once, hidden ones when they next show.
sell.docks = setmetatable({}, { __mode = "k" })
function sell.modeChanged()
    for container in pairs(sell.docks) do
        container.view = nil
        pcall(container.Repaint, container)
    end
end
if callable(BBB.OnPreferenceChanged) then
    BBB:OnPreferenceChanged(function(id)
        if id == MODE_PREF then
            sell.modeChanged()
        elseif id == sell.BOUND_PREF and sell.offered() then
            for container in pairs(sell.docks) do pcall(container.Repaint, container) end
        end
    end)
end
-- A price source can open or close mid-visit, which changes what the list to sell holds.
for _, name in ipairs({ "RegisterPriceSourcesListener", "RegisterScanSnapshotListener" }) do
    if callable(BBB[name]) then
        BBB[name](BBB, function()
            if not sell.offered() then return end
            for container in pairs(sell.docks) do pcall(container.Repaint, container) end
        end)
    end
end
-- Worn gear, equipment sets and repairs change what the list offers without moving anything in the
-- bags. RegisterEvent raises on an event the client does not know.
if callable(BBB.BoundGearOffer) and callable(rawget(_G, "CreateFrame")) then
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if ok and type(frame) == "table" and callable(frame.SetScript)
        and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event)
            if event == "PLAYER_EQUIPMENT_CHANGED" and not sell.boundOn(BBB) then return end
            for container in pairs(sell.docks) do call(container, "RepaintSoon") end
        end)
        for _, event in ipairs({ "PLAYER_EQUIPMENT_CHANGED", "EQUIPMENT_SETS_CHANGED",
            "UPDATE_INVENTORY_DURABILITY" }) do
            pcall(frame.RegisterEvent, frame, event)
        end
    end
end
-- On the next frame, never inside the click that may have caused it, so that click's own refusal
-- stays on screen.
if type(BBB.BagSpace) == "table" and callable(BBB.BagSpace.onKeptChange) then
    BBB.BagSpace.onKeptChange(function()
        if not sell.offered() then return end
        for container in pairs(sell.docks) do call(container, "RepaintSoon") end
    end)
end
-- A changed need moves nothing in the bags either.
if callable(BBB.NeedsWatch) then
    BBB:NeedsWatch(function()
        for container in pairs(sell.docks) do call(container, "RepaintSoon") end
    end)
end

--- The entry `Dock:AddSurface` takes (UI/AHDock.lua).
function BBB:VendorDockSurface()
    return {
        tabKey = "VENDOR_DOCK_TAB", tabFallback = TEXT.dockTab(),
        build = function(container) return buildDock(BBB, container) end,
        -- The tab row stands in the heading's place (Retail and WoW Forever).
        headsItself = function() return sell.offered() end,
        contentWidth = function() return UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end,
        contentHeight = function(container)
            -- Both tabs get one height, with room for the heading's row and for the bar wherever it
            -- can stand.
            if sell.offered() then
                local height = 320 + themeRow("header", 22) + (UI.DOCK_NAV_GAP or 8)
                if BBB.VENDOR_HISTORY_ENABLED ~= false and callable(UI.ActionBarRestHeight) then
                    height = height + math.max(0, UI.ActionBarRestHeight(
                        UI.DOCK_COMPACT_CONTENT_WIDTH or 356, 1) - themeRow("header", 22))
                end
                return height
            end
            -- A dock without the list is only as tall as its lines.
            if type(container) == "table" and container.poolless and container.stack then
                local ok, height = pcall(container.stack.Reflow, container.stack)
                if ok and type(height) == "number" and height > 0 then
                    return math.ceil(height)
                end
            end
            return 320
        end,
    }
end
