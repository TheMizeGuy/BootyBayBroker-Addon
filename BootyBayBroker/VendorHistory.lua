-- VendorHistory.lua — what this character sold to merchants (every sale, what it fetched,
-- when and where, and what it would fetch on the auction house now): the capture, the
-- stores, the reads, the Vendor section's History tab, the merchant dock (and its list of
-- what to sell, on Retail and WoW Forever), and the warning before (and after) something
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

-- Captured as a FUNCTION: this file loads before the locale table exists.
local label = BBB.LocaleLabel

-- The history's own switch, the stored-bound idiom so AppData.lua can turn it off:
-- capture stops, and the view says it is switched off rather than showing an old
-- list as if it were current.
if BBB.VENDOR_HISTORY_ENABLED == nil then BBB.VENDOR_HISTORY_ENABLED = true end

local SV_GLOBAL = "BootyBayBrokerCharDB"

-- The structural ceiling under the published cap: a stored cap raised past it (by
-- hand, or by AppData.lua) still cannot grow the file past what the budget measured.
local ROWS_CEILING = 2000
-- The highest merchant and name index a stored row is read with: the interned lists are held
-- under them whatever cap is stored, so every row written reads back.
local MERCHANT_INDEX_MAX, NAME_INDEX_MAX = 1000, 100000
local NAME_BYTES = 64
local MERCHANT_BYTES = 48
-- Blizzard's buyback list holds this session's last twelve sales.
local BUYBACK_WINDOW = 12
local MAX_SLOTS = 4096
local MAX_MERCHANT_ROWS = 512

-- The warning: the auction house, net of its cut, pays at least WARN_RATIO times what a
-- vendor does for the stack, AND at least the player's minimum profit more (Settings;
-- `BBB:VendorWarnMinGain`). The cut stands in for the house's own when CraftQueue.lua's
-- reader is absent: the faction and modern houses take it on every client.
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

-- A string the client handed over, read past Retail's secret values: a secret is
-- string-shaped and still illegal to operate on, so it is refused before any match.
local function readable(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

-- Cut a string to `bytes` without splitting a UTF-8 character: a byte limit that cut
-- a Cyrillic or accented name mid-character would store a string the client cannot
-- draw.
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

-- The item's name, its quality and what a vendor pays for one, or nils while the
-- client has not cached it (a load is requested, which is a read).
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
-- The item data lists a price for some goods that every merchant turns down. WoW Forever's
-- shipped list names them (NoVendorData_Camelot.lua), and so does the bag's "no value" on a
-- carried stack, kept for the account (`global.merchantRefused`: ids, newest last) until a
-- stack of the item has a value again. The Classic manifests keep neither. What is kept speaks
-- where no stack is in hand; a carried stack's own flag goes first (`refusals.of`).
BBB.MERCHANT_REFUSED_MAX = 64
local refusals = { ids = nil, order = nil }

-- The ids kept, as a set: read once the account's file is open, nil until then. The shipped list
-- shows through it, so one read says whether anything refuses an item (stackSellValue).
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

-- Whether the item data lists a price for a stack, by its own link or else `itemId`, read
-- only where the client holds it: a read of any other would ask the server.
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

-- Keep that no merchant buys `itemId` (`refuses`), or that one does again. A refusal is kept
-- only against a price the item data lists for the stack (`link`) that showed it.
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

-- One slot of a walk over the carried bags: its "no value" is kept at once; that a merchant
-- buys an item once refused waits in `walk` for `refusals.settle`, since another stack of it
-- may still have none.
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

-- Whether no merchant buys a stack of `id` (a number): the shipped list first, then the stack's
-- own flag (`noValue` true or false), then, where that says nothing, what is kept of the item.
function refusals.of(id, noValue)
    if refusals.listed(id) then return true end
    noValue = BBB.PlainValue(noValue)
    if type(noValue) == "boolean" then return noValue end
    local ids = refusals.memory()
    return ids ~= nil and ids[id] == true
end

--- Whether no merchant buys `itemId`, whatever price the game's item data lists for it: on
--- WoW Forever's shipped list, or by what the bags said of a stack of it. A carried stack answers
--- for itself first, one a merchant buys included: named by `bag` and `slot`, or by `noValue`, its
--- flag where the caller has read it. Every vendor figure this addon states for a refused good is
--- 0. False for an item it cannot read.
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

--- Whether the goods no merchant buys are listed for this game (WoW Forever), so that the
--- game's own sell price stands for every other item with no sale of the player's behind it.
function BBB:MerchantRefusalsListed()
    return type(BBB.NoVendor) == "table"
end

--- Read what the carried bags say of each stack's value, before deals are judged. Asks the
--- server nothing.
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

-- The item data's own figure for one of `itemId`, whoever buys it.
function refusals.dataValue(itemId)
    local _, _, sellPrice = itemFacts(tonumber(itemId))
    if sellPrice == nil or sellPrice ~= sellPrice or sellPrice < 0 then return nil end
    return math.floor(sellPrice)
end

-- What a vendor pays for one of `itemId` (a number) on this client (the item data's own figure),
-- or nil where the client has not cached it. 0 means it cannot be sold. `noValue` is the flag of
-- the stack asked about, where there is one (`refusals.of`).
local function sellValue(itemId, noValue)
    if refusals.of(itemId, noValue) then return 0 end
    return refusals.dataValue(itemId)
end

-- What a vendor pays for one of the stack `link` names, else `sellValue(itemId)` where the
-- link is unreadable or answers nothing: on Retail an item's level comes from its link's
-- bonus ids, and so does what a vendor pays for it.
local function stackSellValue(itemId, link, noValue)
    -- Asked for every figure of every stack: one read where nothing refuses it. A flag may be a
    -- secret, which `type` alone may look at.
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

-- The WoW Forever price variant a stack's own link names for `itemId`, or nil.
local function linkPriceVariant(self, itemId, link)
    if type(link) ~= "string" then return nil end
    local containers = self.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if type(read) ~= "function" then return nil end
    local variant, linkId = read(link)
    if linkId == itemId then return variant end
    return nil
end

-- What a carried stack is valued under: its item, or the one version of it `variant` names.
local function stackKey(itemId, variant)
    if variant == nil then return itemId end
    return itemId .. ":" .. variant
end

local function linkName(link)
    return type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
end

-- The price variant a carried slot's link names, read once and kept on the slot's record.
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

-- The history store, or nil. A store whose ROWS are not readable is refused rather
-- than replaced: it is the player's history, and replacing it would lose every sale.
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

-- An interned string's index, or 0 where the list is full or the string is empty:
-- the row stays recordable, and the view reads the item's name from the client.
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

-- One persisted whole-number cell, `%.0f` never `%d`: PUC 5.1's `%d` casts through a
-- 32-bit C long on Windows WoW and wraps past 2^31 (a 214,748g sale). Zero is spelled by
-- hand, since `%.0f` writes -0 as "-0", which the price pattern does not read.
local function cell(value)
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

local function packRow(r)
    return table.concat({ cell(r.at), cell(r.itemId), cell(r.variant or 0), cell(r.qty),
        cell(r.unit), cell(r.total), cell(r.quality or 0), cell(r.flags or 0),
        cell(r.visit or 0), cell(r.merchant or 0), cell(r.name or 0) }, ",")
end

-- One stored row, validated field by field, or nil for a row this build cannot read
-- (a hand-edited or partially recovered file): it is skipped, never repaired.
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
    for _, value in pairs({ row.at, row.itemId, row.variant, row.qty, row.unit, row.total,
        row.quality, row.flags, row.visit, row.merchant, row.name }) do
        if value == nil then return nil end
    end
    return row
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
-- What a reader that asks rather than listens compares (BBB:VendorHistoryGeneration): it
-- moves on every change to the stored rows, a write, a buyback or a clear.
listeners.generation = 0

-- A surface asks to be told when the history or the visit changes. `fn` is called with
-- no arguments; a raise costs that listener, never the capture.
local function listen(fn)
    if callable(fn) then listeners[#listeners + 1] = fn end
end

local function announce()
    for _, fn in ipairs(listeners) do pcall(fn) end
end

-- The item lock's reads (ItemLock.lua, Retail and WoW Forever) for a sale heard after its
-- slot emptied: members attached below, beside the buyback reads they use.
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
        -- A cache: an unreadable one is simply started again.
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

-- How many the merchant holds: nil for no limit (the client's -1, or a client that does not
-- say), else the number; false where the client keeps it secret.
local function heldByMerchant(available)
    if type(available) == "nil" then return nil end
    local n = tonumber(BBB.PlainValue(available))
    if n == nil then return false end
    return n >= 0 and n or nil
end

-- Whether the item teaches a recipe, which takes one copy: by the client's word
-- (Enum.ItemClass.Recipe on every client), else by the shipped recipe book (WoW Forever).
local function teachesRecipe(itemId)
    local items = _G.C_Item
    local read = type(items) == "table" and items.GetItemInfoInstant or _G.GetItemInfoInstant
    local ok, _, _, _, _, _, class = guarded(read, itemId)
    if ok and BBB.PlainValue(class) == 9 then return true end
    local okBook, line = guarded(BBB.LevelingBookRecipeOfItem, BBB, itemId)
    return okBook and line ~= nil
end

--- The ids that go when `held`, a list of { id, at }, is longer than `cap`: goods no recipe of
--- the shipped book takes before one that is taken (WoW Forever), the oldest reading first.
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

-- Record what the open merchant charges for the goods he sells for gold without limit, each as
-- copper:when:-1 (the client's own word for no limit; a price kept from before the stock was read
-- has no third part). A row that also costs a currency is skipped: its gold figure is not the
-- whole price. Goods he holds a counted number of are no supply: they are not recorded, and lose
-- the price kept for them. A row he will not sell this character (a standing not reached) leaves
-- its item as it was. A teaching item alone keeps its price in both, for this character's own
-- learning, with a third part of 0: no supply. Answers what this side's other characters are told:
-- each item's price for one, false for counted goods.
local function recordMerchantPrices(self)
    local offers, kept = {}, {}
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
        if id ~= nil and positive(price) and not extended then
            local unit = math.floor(price / math.max(1, positive(stack) or 1) + 0.5)
            local held, refused = heldByMerchant(available), BBB.PlainValue(sold) == false
            local seen = unit > 0 and cell(unit) .. ":" .. cell(now) .. ":" or nil
            if held == nil and not refused then
                if seen then offers[id], kept[id] = unit, seen .. "-1" end
            elseif held ~= false and not offers[id] then
                if not refused then offers[id], kept[id] = false, kept[id] or false end
                if seen and (refused or held > 0) and teachesRecipe(id) then kept[id] = seen .. "0" end
            end
        end
    end
    for id, entry in pairs(kept) do store.prices[id] = entry or nil end
    -- Bounded: a cache the merchant writes again on the player's next visit.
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
    return offers
end

--- What a merchant last charged THIS character for one of `itemId`, and when that
--- was read: `copper, at`, or nil for an item no merchant has been seen selling. After them
--- whether he sells it without limit: false for a teaching item he had a few of or would not
--- sell this character yet, nothing for a price kept from before the stock was read. Crafting's
--- vendor source for reagents and recipe items a merchant sells.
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

-- One carried slot as the history keeps it, from Containers.readSlot's record: its
-- item (the link's id, else the client's), the variant (0 for none), count, name,
-- quality, whether it is bound (only a positive answer counts) and whether it has no value
-- (true, false, or nil where the client does not say).
-- nil for an empty or unreadable slot. Unlike the logistics key, `key` here falls back
-- to the base id: the history records what was sold, not which stack to touch. The
-- stack's own link stays in memory only, for the list to sell and its vendor figure.
local function historySlot(slotRead)
    if slotRead == nil or slotRead.itemId == nil then return nil end
    local id = slotRead.itemId
    local key = "i:" .. id
    if slotRead.variant then key = key .. ":" .. slotRead.variant end
    -- The client's own cached name first, for the history to show, and the link's
    -- bracketed text beside it: a buyback entry that carries only a name is matched
    -- against either.
    local link = slotRead.link
    local named = linkName(link)
    return {
        id = id, variant = slotRead.variant or 0, key = key,
        count = slotRead.count,
        name = itemFacts(id) or named, linkName = named,
        quality = slotRead.quality, bound = slotRead.bound == true,
        noValue = BBB.PlainValue(slotRead.noValue),
        bag = slotRead.bag, slot = slotRead.slot,
        link = link, readable = slotRead.readable,
    }
end

-- The carried bags, one walk: per key the total and the facts a sale is recorded
-- with, and a name -> key index for a buyback entry that carries only a name.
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

-- The link and variant of `held`'s stacks where every one names the same WoW Forever
-- version, else nil: a stack that left a reading holding one version was that version.
local function versionLink(held)
    local link, variant = nil, nil
    for _, slot in ipairs(held.slots) do
        local named = slotVariant(slot, held.id)
        if named == nil or (variant ~= nil and named ~= variant) then return nil end
        link, variant = slot.link, named
    end
    return link, variant
end

-- Blizzard's buyback list, or nil where this client offers no reader for it.
local function readBuyback()
    if not callable(_G.GetNumBuybackItems) or not callable(_G.GetBuybackItemInfo) then
        return nil
    end
    local okCount, n = guarded(_G.GetNumBuybackItems)
    n = okCount and positive(n) or 0
    local ns = _G.C_MerchantFrame
    local byId = type(ns) == "table" and callable(ns.GetBuybackItemID) and ns.GetBuybackItemID
        or nil
    local list = {}
    for index = 1, math.min(n, BUYBACK_WINDOW) do
        local ok, name, _, price, quantity = guarded(_G.GetBuybackItemInfo, index)
        name = ok and readable(name) or nil
        if name ~= nil then
            local entry = { name = name, price = positive(price) or 0,
                qty = positive(quantity) or 1 }
            if byId then
                local okId, id = guarded(byId, index)
                if okId then entry.itemId = positive(id) end
            end
            local okLink, link = guarded(_G.GetBuybackItemLink, index)
            link = okLink and readable(link) or nil
            -- The item it names, for a buyback whose sale no row or record holds.
            entry.linkId = link and tonumber(link:match("item:(%d+)")) or nil
            -- Kept only where it names a WoW Forever version: the sale is judged on it. A
            -- readable link naming none makes the entry a plain item.
            local version = link and linkPriceVariant(BBB, entry.itemId or entry.linkId, link) or nil
            if version then
                entry.link, entry.version = link, version
            elseif link then
                entry.plain = true
            end
            list[#list + 1] = entry
        end
    end
    return list
end

local function sameEntry(a, b)
    if a == nil or b == nil then return false end
    if a.qty ~= b.qty or a.price ~= b.price then return false end
    -- Two versions of one item at one count and price are two entries.
    if a.version ~= nil and b.version ~= nil and a.version ~= b.version then return false end
    if a.itemId ~= nil and b.itemId ~= nil then return a.itemId == b.itemId end
    return a.name == b.name
end

-- What changed in the buyback list (Blizzard's twelve-entry FIFO): the entries added
-- (sales) and removed (buybacks), or nil where it cannot be read with confidence. A full
-- list with nothing of the last reading surviving in place is not twelve new sales (a
-- client that replaces a slot in place looks exactly so); the money settles it instead.
local function diffBuyback(prev, cur)
    local n, m = #prev, #cur
    if m == n - 1 then
        for skip = 1, n do
            local match, j = true, 1
            for i = 1, n do
                if i ~= skip then
                    if not sameEntry(prev[i], cur[j]) then match = false break end
                    j = j + 1
                end
            end
            if match then return {}, { prev[skip] } end
        end
    end
    for drop = 0, n do
        local keep = n - drop
        if keep <= m then
            local match = true
            for i = 1, keep do
                if not sameEntry(prev[drop + i], cur[i]) then match = false break end
            end
            -- Entries scroll off the front only when the list is full, and a shift
            -- keeps at least one entry of the last reading to prove it was a shift.
            if match and (drop == 0 or (m >= BUYBACK_WINDOW and keep > 0)) then
                local added = {}
                for i = keep + 1, m do added[#added + 1] = cur[i] end
                return added, {}
            end
        end
    end
    return nil
end

-- ── Recording ───────────────────────────────────────────────────────────────

local visit = nil      -- the visit in progress, or the last one
-- How many visits this Lua session has opened: each visit's `serial`, which tells one visit
-- from the next where its sales cannot (a clear takes their rows and a later sale reuses one).
local visitsOpened = 0
-- The closed visits before `visit` that proved a sale, oldest first: `BBB:VendorVisit`
-- still answers for them by serial, so a sell row is still credited with their sales after
-- another merchant opened, and a buyback there still marks the sale in the visit that made
-- it. At most BUYBACK_WINDOW of them: with a sale each they fill the buyback list, so an
-- older visit's sale can no longer be bought back.
local pastVisits = {}
-- This session's recorded sales, oldest first, at most BUYBACK_WINDOW of them: the
-- list holds no more, so an older sale cannot still be in it.
local session = {}
-- The buyback list as this Lua session first read it: sales made before a /reload,
-- which the client's list keeps and `session` cannot know. A buyback of one of them is
-- matched to its stored row instead.
local inherited = nil
-- How far back a stored row is looked for when `session` does not hold the sale: an
-- entry still in the list has at most eleven later sales beside it, plus whatever was
-- bought back since, so the match is always among the newest few rows.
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

-- The store half of a sale: the new row's index, or nil and "full" where the history
-- is at its cap (nil alone for an unreadable store or a client with no clock).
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
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 64))),
            visit.merchant, MERCHANT_BYTES)
    end
    local flags = 0
    if sale.bound then flags = withFlag(flags, FLAG_BOUND) end
    if sale.byItemValue then flags = withFlag(flags, FLAG_ITEM_VALUE) end
    -- On WoW Forever a sold version is the one bonus id its link names: no link there
    -- carries the field the stack's own variant is read from.
    local row = {
        at = at, itemId = sale.itemId,
        variant = linkPriceVariant(self, sale.itemId, sale.link) or sale.variant or 0,
        qty = sale.qty,
        unit = math.floor(sale.total / sale.qty), total = sale.total,
        quality = sale.quality or 0, flags = flags,
        visit = visit and visit.ordinal or 0,
        merchant = visit and visit.merchantIndex or 0,
        name = intern(store.names, math.min(NAME_INDEX_MAX,
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_NAMES, 400))), sale.name, NAME_BYTES),
    }
    store.rows[#store.rows + 1] = packRow(row)
    listeners.generation = listeners.generation + 1
    return #store.rows
end

-- One ledger row through the money chokepoint, contained: a producer never pays for the
-- ledger's fault.
local function bookLedger(self, kind, itemId, name, qty, total)
    if not callable(self.RecordLedgerObservation) then return end
    pcall(self.RecordLedgerObservation, self, kind, {
        basis = "bag_diff", itemId = itemId, itemName = name, qty = qty,
        unitCopper = math.floor(total / qty), totalCopper = total,
    })
end

-- Whether the merchant dock is on screen, or (at the opening) will be. At the merchant's
-- opening this file hears MERCHANT_SHOW before the dock mounts, so the merchant dock's own
-- stored answer (UI.DOCK_OPEN_FIELD, which the mount itself reads) says whether it will.
-- The mount also stays shut on a visit with nothing to list, which the one caller at the
-- opening has already ruled out: a worth-more stack raises the dock in either list.
local function dockOnScreen(opening)
    local byId = UI.DockById
    if not callable(byId) then return false end
    local ok, dock = pcall(byId, "merchant")
    if not ok or type(dock) ~= "table" then return false end
    if callable(dock.IsOpen) and dock:IsOpen() then return true end
    if not opening or not (callable(dock.IsWired) and dock:IsWired()) then return false end
    -- The player's Settings switch keeps the panel off this visit altogether.
    if callable(UI.DockSwitchedOff) and UI.DockSwitchedOff("merchant") then return false end
    local read, state = pcall(UI.WindowState)
    if not read or type(state) ~= "table" then return false end
    local fields = UI.DOCK_OPEN_FIELD
    local field = type(fields) == "table" and fields.merchant or "merchantDockOpen"
    return state[field] ~= false
end

-- Whether the dock's callout, which says a sold stack's worth with the Buyback pointer, is
-- on screen: in either list.
local function calloutOnScreen() return dockOnScreen(false) end

-- The player's Settings switch for the warnings in chat (Core.lua's `chat` profile cell).
-- Off only on a stored `false`: an unreadable section is not "off".
local function vendorChatSwitchedOff(self)
    local ok, chat = pcall(self.ProfileTable, self, "chat")
    return ok and type(chat) == "table" and chat.vendor == false
end

-- A warning's stack as a chat line names it.
local function warningName(warning)
    return warning.name or itemFacts(warning.itemId)
        or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", warning.itemId)
end

-- The characters a player reads of a chat line, at most LINE_CHARS a line.
local LINE_CHARS = 100
local function chatChars(text)
    local _, count = tostring(text):gsub("[^\128-\191]", "")
    return count
end

-- `build(name)`'s chat line, `name` cut on a character's edge with an ellipsis for its end
-- where the whole would run past LINE_CHARS: the name gives way first.
local function namedLine(build, name)
    local line = build(name)
    local over = chatChars(line) - LINE_CHARS
    if over <= 0 then return line end
    local keep, out = chatChars(name) - over - 1, {}
    for char in name:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if #out >= keep then break end
        out[#out + 1] = char
    end
    return build(table.concat(out) .. "…")
end

-- The stackKeys a sold-stack line has named this session: a second sale of one says no more.
local soldSaid = {}

-- The key a sale's line is said under: once an item, a locked stack's, a kept item's and a
-- needed one's line apart.
local function saidKeyOf(warning)
    return (warning.held and "held:" or warning.kept and "kept:" or warning.needed and "needed:" or "")
        .. stackKey(warning.itemId, warning.variant)
end

-- Whether the bags as they stand hold fewer of `itemId` than the character still needs and some of
-- it is then to be bought (Needs.lua): a sale that leaves enough for the need, in the bags or in
-- the bank, takes nothing it needed.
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

-- One proved sale. The visit's bookkeeping, the warning and the ledger row never hang on
-- the store, so a full history still warns, still books the money and the dock still says
-- what this visit sold. Answers the row's index, or nil where the store refused it.
local function recordSale(self, sale)
    if BBB.VENDOR_HISTORY_ENABLED == false then return nil end
    if visit == nil then
        bookLedger(self, "vendor_sale_observed", sale.itemId, sale.name, sale.qty, sale.total)
    end
    local index, why = writeRow(self, sale)
    -- Named as the version its link names, as the warning about it is. `version` is that
    -- version's id, else the stack's own, as writeRow stores a row's.
    local version = linkPriceVariant(self, sale.itemId, sale.link) or sale.variant or 0
    if index ~= nil then
        session[#session + 1] = { index = index, itemId = sale.itemId, name = sale.name,
            entryName = sale.entryName, qty = sale.qty, total = sale.total, visit = visit,
            version = version }
        while #session > BUYBACK_WINDOW do table.remove(session, 1) end
    end
    if visit ~= nil then
        local made = { index = index, itemId = sale.itemId, variant = sale.variant or 0,
            version = version,
            qty = sale.qty, total = sale.total, bound = sale.bound, quality = sale.quality,
            name = linkName(sale.link) or sale.name, entryName = sale.entryName,
            byItemValue = sale.byItemValue }
        visit.sales[#visit.sales + 1] = made
        visit.proceeds = visit.proceeds + sale.total
        if index == nil and why == "full" then visit.unrecorded = visit.unrecorded + 1 end
        -- A stack the player locked is named for that, whatever it is worth; then an item the
        -- player keeps, then one the character still needs (no press of the dock sells either, so
        -- this sale was made by hand), in place of its worth-more warning: one line a sale.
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
            -- The sale it is about, so a buyback of that sale takes the warning with it.
            warning.sale = made
            visit.warnings[#visit.warnings + 1] = warning
            -- In chat only where the merchant dock, whose callout says it with the same
            -- Buyback pointer, is not on screen, and the player's chat switch lets it:
            -- in one line for every sale a settle proves (`sayUnsaid`), once an item.
            local said = saidKeyOf(warning)
            if callable(self.Print) and not calloutOnScreen() and not vendorChatSwitchedOff(self) then
                if not soldSaid[said] then
                    soldSaid[said] = true
                    visit.unsaid[#visit.unsaid + 1] = warning
                else
                    -- Lineless only because its item's line is owed or said: the one sale
                    -- that may take a waiting line's place when that line's sale is bought back.
                    warning.lineless = true
                end
            end
        end
    end
    return index
end

-- Whether a sale's own reason still stands: a locked stack's always, a kept item's while it is
-- kept (`itemLock.keeps`, the lists' reading, below), a needed one's while the bags are short.
function itemLock.stands(self, warning, memo)
    if warning.held then return true end
    if warning.needed then return itemLock.short(self, warning.itemId) end
    return itemLock.keeps(self, warning.itemId, memo)
end

-- The sales warned of since the last line. A locked stack's sale, then a kept item's, then a
-- needed one's, is a turn's one line and the rest wait for the next; then the rest in one: the
-- first by name, the rest counted.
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
                -- Kept or needed no more by its turn: the item's worth-more warning joins the rest
                -- where one names its sale (never a bound one) and that line is not owed or said
                -- yet.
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
    visit.saidSale = true
    visit.unsaid = {}
    local more = #unsaid - 1
    pcall(self.Print, self, namedLine(function(name)
        if more == 0 then
            return BBB.FormatLabel("VENDOR_WARN_SOLD", "Buy back %s: worth more at auction.", name)
        end
        return BBB.FormatLabel("VENDOR_WARN_SOLD_MANY",
            "Buy back %s and %d more: worth more at auction.", name, more)
    end, warningName(unsaid[1])))
end

-- Whether a buyback entry names a recorded sale's item: by the client's own id where the
-- entry carries one, by name otherwise; `version`, the one the entry's link names, where
-- both it and the sale name one.
local function entryNamesItem(entry, sale, version)
    if (version or 0) ~= 0 and (sale.version or 0) ~= 0 and sale.version ~= version then return false end
    if entry.itemId ~= nil then return sale.itemId == entry.itemId end
    return entry.name ~= nil and (sale.name == entry.name or sale.entryName == entry.name)
end

-- Whether a buyback entry and a recorded sale are the same sale: quantity, price and item.
local function entryNamesSale(entry, sale, version)
    if entry.qty ~= sale.qty or entry.price ~= sale.total then return false end
    return entryNamesItem(entry, sale, version)
end

-- Which stack of `sale` buyback `entry` is: its place among the stacks the sale's entries
-- showed (`takeProved`), 0 for one among the units none has shown, nil for neither.
local function stackOf(sale, entry)
    local shown, at = 0, nil
    for i, qty in ipairs(sale.stacks or {}) do
        shown = shown + qty
        if at == nil and qty == entry.qty then at = i end
    end
    if at ~= nil then return at end
    return entry.qty <= sale.qty - shown and 0 or nil
end

-- Whether buyback `entry` is one stack of `sale`, which the money proved for several stacks
-- at once (a full list showed none of their entries): fewer of its units at its price each,
-- and a stack the sale can still hold.
local function entryNamesPart(entry, sale, version)
    if not sale.byItemValue or sale.boughtBack or entry.qty >= sale.qty then return false end
    if entry.price * sale.qty ~= sale.total * entry.qty then return false end
    if stackOf(sale, entry) == nil then return false end
    return entryNamesItem(entry, sale, version)
end

-- Whether stored row `row` is the sale `entry` names, and not already bought back;
-- `version`, the one the entry's link names, where both it and the row name one.
local function rowNamedBy(store, row, entry, version)
    if row == nil or hasFlag(row.flags, FLAG_BOUGHT_BACK) then return false end
    if row.qty ~= entry.qty or row.total ~= entry.price then return false end
    if (version or 0) ~= 0 and (row.variant or 0) ~= 0 and row.variant ~= version then return false end
    if entry.itemId ~= nil then return row.itemId == entry.itemId end
    if entry.name == nil then return false end
    local stored = store.names and row.name > 0 and store.names[row.name] or nil
    return stored == entry.name or itemFacts(row.itemId) == entry.name
end

-- The newest stored row, among the last MATCH_ROWS, that `entry` names and `claimed`
-- does not hold, or nil.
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

-- Take the first entry that is the same sale as `entry` out of `list`.
local function takeFrom(list, entry)
    if type(list) ~= "table" then return false end
    for i = 1, #list do
        if sameEntry(list[i], entry) then
            table.remove(list, i)
            return true
        end
    end
    return false
end

-- The oldest sale of the item `said` names that is still sold and had no line only because
-- that item's line was owed, whichever visit this session still holds recorded it; nil for none.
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

-- A waiting line whose sale was bought back goes at once: a lineless sale of its item still
-- sold takes its place, else a later sale may have one.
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

-- A buyback at the open visit of a sale made elsewhere (an earlier visit, or before a /reload):
-- the list to sell leaves the item out for the rest of the visit (sell.boughtBackHere).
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
    if visit ~= nil then visit.boughtBack = visit.boughtBack + 1 end
    made = made or visit
    local here = false
    if made ~= nil then
        -- That visit's own sale of the row stops counting as sold, and its warning stops
        -- asking for a buyback that already happened.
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

-- One stack of `sale`, a sale of visit `made` the money proved for several, bought back as
-- `entry`: its units come off the sale, its stored row, its session record and its warning.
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

-- Mark the sale a buyback took back: the newest of this session's recorded sales the
-- entry names, or — for a sale made before a /reload, which the client's list kept —
-- the newest stored row it names. A sale this session made and never recorded is
-- never matched to an older row that merely looks like it. A buyback of this visit's own
-- sale nets out of what the visit books at its end; one of an earlier visit's sale this
-- session books the purchase back; one of an inherited sale books nothing, since the
-- session that made the sale booked it and this one cannot tell it was not already.
local function markBoughtBack(self, entry)
    -- The version the entry's own link names is the one bought back, however its sale was named.
    local id = entry.itemId or entry.linkId
    local named = id ~= nil and linkPriceVariant(self, id, entry.link) or nil
    if named ~= nil then keepBoughtBack(id .. ":" .. named) end
    -- A store whose rows cannot be read flags no row; the visits' own sales are still read.
    local store = historyStore(false)
    for i = #session, 1, -1 do
        local sale = session[i]
        if store ~= nil and entryNamesSale(entry, sale, named)
            and flagBoughtBack(store, sale.index, sale.visit) then
            table.remove(session, i)
            if sale.visit ~= visit then
                bookLedger(self, "vendor_purchase_observed", sale.itemId, sale.name,
                    entry.qty, entry.price)
            end
            return true
        end
    end
    -- A sale this visit made that the full history could not keep has no row to
    -- flag, and is still this visit's sale bought back.
    if visit ~= nil then
        for i = #visit.sales, 1, -1 do
            local sale = visit.sales[i]
            if sale.index == nil and not sale.boughtBack and entryNamesSale(entry, sale, named) then
                sale.boughtBack = true
                visit.boughtBack = visit.boughtBack + 1
                unqueueBoughtBack()
                return true
            end
        end
    end
    -- An earlier visit's sale the history could not keep has no row either; that visit
    -- booked it, so the purchase is booked back.
    for v = #pastVisits, 1, -1 do
        local sales = pastVisits[v].sales
        for i = #sales, 1, -1 do
            local sale = sales[i]
            if sale.index == nil and not sale.boughtBack and entryNamesSale(entry, sale, named) then
                sale.boughtBack = true
                if visit ~= nil then visit.boughtBack = visit.boughtBack + 1 end
                keepBoughtBack(sale.itemId .. ":" .. sale.version)
                unqueueBoughtBack()
                bookLedger(self, "vendor_purchase_observed", sale.itemId, sale.name,
                    entry.qty, entry.price)
                return true
            end
        end
    end
    -- One stack of a sale the money proved for several at once comes off that sale; an
    -- earlier visit booked the whole, so the purchase is booked back.
    local visits = { visit }
    for v = #pastVisits, 1, -1 do visits[#visits + 1] = pastVisits[v] end
    for _, made in ipairs(visits) do
        for i = #made.sales, 1, -1 do
            local sale = made.sales[i]
            if entryNamesPart(entry, sale, named) then
                takePart(store, made, sale, entry)
                if visit ~= nil then visit.boughtBack = visit.boughtBack + 1 end
                keepBoughtBack(sale.itemId .. ":" .. sale.version)
                if made ~= visit then
                    bookLedger(self, "vendor_purchase_observed", sale.itemId, sale.name,
                        entry.qty, entry.price)
                end
                return true
            end
        end
    end
    if takeFrom(inherited, entry) then
        local index = store ~= nil and newestRowFor(store, entry, nil, named) or nil
        if index ~= nil then return flagBoughtBack(store, index) end
        -- A sale from before the /reload that the history could not keep: nothing to flag, and
        -- still the player's to keep at this visit.
        if id ~= nil then keepBoughtBack(id .. ":" .. (named or 0)) end
    end
    return false
end

-- The buyback list as last read: the live one while a merchant is open (or where no
-- visit was made yet this session), the visit's last reading once it closed.
local function lastBuyback()
    if visit ~= nil and not visit.open then return visit.buyback end
    return readBuyback() or (visit and visit.buyback) or nil
end

-- The lock's own table where ItemLock.lua loaded, else nil.
function itemLock.api()
    local lock = rawget(BBB, "ItemLock")
    return type(lock) == "table" and lock or nil
end

-- The GUIDs of the locks carried now, as a set.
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

-- A lock pressed or released mid-visit: the dock lists afresh, and a lock pressed since the
-- last reading still names its stack's sale.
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

-- The stacks of `key` that left between the visit's last reading (`prev`) and this one
-- (`now`) and were locked: a slot that still holds the key kept its stack, since a merchant
-- takes a locked stack only whole and a stack that shrank was used or split. An emptied
-- slot is asked through the lock last seen in it, which counts only where it was carried
-- at the last reading or pressed since.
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

-- The locked stack a recorded sale sold, taken off the visit's list, or nil: one of
-- exactly its count, or for a sale the money proved (which sums every unit of the key that
-- left) one no larger.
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

-- Whether the merchant's buyback list still holds `sale`, or a stack of one the money proved.
function itemLock.inBuyback(sale)
    if type(sale) ~= "table" or sale.boughtBack then return false end
    for _, entry in ipairs(lastBuyback() or {}) do
        if entryNamesSale(entry, sale) or entryNamesPart(entry, sale) then return true end
    end
    return false
end

-- Why a needed item's sale is to be bought back, by what still needs it.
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

-- A locked stack's sale, a kept item's (`warning.kept`) or one's the character still needs
-- (`warning.needed`), as one line: buy it back while the list holds it. `chat`: fitted to a
-- chat line.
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

--- The stored rows whose sale is still in the merchant's buyback list, as a set of
--- row indexes: this session's sales the last reading still holds, and the sales a
--- /reload left in it. Read off the last buyback reading, so a sale long scrolled
--- off the list is never pointed at.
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
            if entryNamesSale(live[j], sale) then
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
            local index = newestRowFor(store, live[j], out)
            if index ~= nil then out[index] = true end
        end
    end
    return out
end

-- The version link the units pending for `key` left as, or nil where it is not known.
local function leftLink(key)
    local link = visit.left[key]
    return type(link) == "string" and link or nil
end

-- Whether bound units of `prev` left the bags by `now`, wherever a stack moved: a sale is
-- bound by the stacks that left, not by every stack of its key, which on WoW Forever every
-- version of an item shares.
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

-- Whether the units pending for `key` left as a bound stack; `held`'s own flag where no drop
-- of the key was read.
local function saleBound(key, held)
    local bound = visit.leftBound[key]
    if bound == nil then return held ~= nil and held.bound or false end
    return bound
end

-- The bag key a buyback entry names: by the client's own id where it gave one, and
-- by name otherwise, preferring a key whose stack is known to have left.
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

-- Whether buyback `entry` names units a press's money proof already recorded (`reconcile`):
-- the entry arrived after the press, so it comes off those units and is no second sale. A
-- merchant pays one price per unit, so the entry is told by its item and that price.
local function takeProved(entry)
    for key, qty in pairs(visit.proved) do
        local held = visit.seen[key]
        local named = held ~= nil and (entry.itemId ~= nil and held.id == entry.itemId
            or entry.itemId == nil and visit.byName[entry.name] == key)
        if named and qty >= entry.qty
            and (sellValue(held.id, held.noValue) or 0) * entry.qty == entry.price then
            visit.proved[key] = qty > entry.qty and qty - entry.qty or nil
            -- The entry is a stack of the oldest sale the money proved with room for it.
            for _, sale in ipairs(visit.sales) do
                local shown = 0
                for _, units in ipairs(sale.stacks or {}) do shown = shown + units end
                if sale.byItemValue and sale.itemId == held.id
                    and (sale.variant or 0) == (held.variant or 0)
                    and shown + entry.qty <= sale.qty then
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

-- One buyback entry, taken as a sale only with the proof that this visit saw its stack
-- leave the bags. Answers true where settled, false where the drop is not seen yet (held,
-- and unconfirmed at the visit's close): a reorderable entry alone is never a sale.
local function takeEntry(self, entry)
    local key = keyForEntry(entry)
    local pending = key and visit.pending[key] or 0
    -- A stack of exactly the entry's size that has left the bags is the entry's own; short
    -- of that, the entry names units the money already proved before it names a new sale.
    if pending ~= entry.qty and takeProved(entry) then return true end
    if pending <= 0 then return false end
    local take = math.min(pending, entry.qty)
    visit.pending[key] = pending - take
    -- The rest of the stack's drop, still to come in a later reading, is this sale's.
    visit.expected[key] = (visit.expected[key] or 0) + (entry.qty - take)
    local held = visit.seen[key]
    local id = held and held.id or tonumber(key:match("^i:(%d+)"))
    if id == nil or entry.price <= 0 then
        -- A sale for nothing is not a sale this history records.
        visit.unconfirmed = visit.unconfirmed + entry.qty
        return true
    end
    recordSale(self, {
        key = key, itemId = id, variant = held and held.variant or 0, qty = entry.qty,
        total = entry.price, quality = held and held.quality or nil,
        bound = saleBound(key, held), name = (held and held.name) or entry.name,
        entryName = entry.name,
        link = entry.link or (not entry.plain and leftLink(key)) or nil,
    })
    visit.recorded = visit.recorded + entry.price
    return true
end

-- The money path: every stack that left and no buyback entry explained is recorded
-- at the item's own vendor value, if and only if the money gained this visit that no
-- recorded sale accounts for is EXACTLY what the vendor pays for them, as it stands or with
-- what the visit's repairs took (`visit.repairs`, MerchantRepairs.lua) put back. Anything short
-- of exact is not a sale this file can prove.
local function reconcile(self, final)
    local pendingQty, candidate, priced = 0, 0, true
    for key, qty in pairs(visit.pending) do
        if qty > 0 then
            pendingQty = pendingQty + qty
            local held = visit.seen[key]
            local unit = held and held.id and sellValue(held.id, held.noValue) or nil
            if unit == nil or unit <= 0 or (held and held.noValue) then
                priced = false
            else
                candidate = candidate + unit * qty
            end
        end
    end
    if pendingQty == 0 then return end
    local now = money()
    local gained = (now ~= nil and visit.openMoney ~= nil)
        and (now - visit.openMoney - visit.recorded + visit.buybackCost) or nil
    local repairs = visit.repairs or 0
    if priced and candidate > 0 and gained ~= nil
        and (gained == candidate or gained + repairs == candidate) then
        -- Before the visit's end, a readable buyback list can still show these stacks'
        -- entries: the units are kept for `takeProved` to meet them.
        local listed = not final and visit.buyback ~= nil
        for key, qty in pairs(visit.pending) do
            if qty > 0 then
                local held = visit.seen[key]
                local unit = sellValue(held.id, held.noValue)
                recordSale(self, { key = key, itemId = held.id, variant = held.variant, qty = qty,
                    total = unit * qty, quality = held.quality, bound = saleBound(key, held),
                    name = held.name, byItemValue = true, link = leftLink(key) })
                visit.recorded = visit.recorded + unit * qty
                if listed then visit.proved[key] = (visit.proved[key] or 0) + qty end
            end
        end
        visit.pending = {}
        return
    end
    if final then
        visit.unconfirmed = visit.unconfirmed + pendingQty
        visit.pending = {}
    end
end

-- One settle: compare what the client says now with the visit's last reading. The bags are
-- walked again only at the close and on BAG_UPDATE_DELAYED, which follows every bag change;
-- the money and the buyback list settle against the visit's reading, and a drop they
-- arrive ahead of is met by its candidate at that event. While units a press's money proved
-- wait on their entries (`visit.proved`) every settle walks the bags: an arriving entry is
-- told from the next sale's by whether a stack has left for it (`takeEntry`).
local function settle(self, final, bagsMoved)
    if visit == nil or not visit.open then return end
    -- Kept at every settle but the last: a merchant whose opening ends this visit, its own close
    -- never heard, has already begun the count anew.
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
    for key, prev in pairs(visit.bags.byKey) do
        local now = bags.byKey[key]
        local drop = prev.count - (now and now.count or 0)
        if drop > 0 then
            itemLock.left(key, prev, now)
            local expected = visit.expected[key] or 0
            local take = math.min(expected, drop)
            visit.expected[key] = expected - take
            if drop - take > 0 then
                -- The version every unit pending for the key left as, else false (unknown).
                local link, variant = versionLink(prev)
                local was = visit.left[key]
                if (visit.pending[key] or 0) > 0 and (link == nil or type(was) ~= "string"
                    or linkPriceVariant(BBB, prev.id, was) ~= variant) then
                    link = nil
                end
                visit.left[key] = link or false
                visit.leftBound[key] = boundStackLeft(prev, now)
                    or ((visit.pending[key] or 0) > 0 and visit.leftBound[key] == true)
                visit.pending[key] = (visit.pending[key] or 0) + drop - take
            end
        end
    end
    visit.bags = bags
    visit.locks = itemLock.carried()
    -- The list is read only while the merchant is open. At the close it is NOT read
    -- again: no buyback can follow the close, and a client that answers an empty list
    -- once its merchant is gone would otherwise read as every sale bought back at once.
    local listed = visit.buyback ~= nil
    local buyback = (not final) and readBuyback() or nil
    local added = nil
    if buyback ~= nil then
        local removed
        added, removed = diffBuyback(visit.buyback or {}, buyback)
        if added ~= nil then
            for _, entry in ipairs(removed) do
                visit.buybackCost = visit.buybackCost + entry.price
                -- An entry that carries only a name is the item it named in the bags.
                if entry.itemId == nil then
                    local key = keyForEntry(entry)
                    local held = key and visit.seen[key] or nil
                    entry.itemId = held and held.id or nil
                end
                -- An entry still waiting on its drop was never recorded: it simply
                -- goes. Anything else is a recorded sale bought back.
                if not takeFrom(visit.candidates, entry) then markBoughtBack(self, entry) end
            end
        end
        listed = true
        visit.buyback = buyback
    end
    if listed then
        -- The entries still waiting on their drop, oldest first, then this reading's.
        local waiting = visit.candidates
        visit.candidates = {}
        for _, entry in ipairs(waiting) do
            if not takeEntry(self, entry) then visit.candidates[#visit.candidates + 1] = entry end
        end
        for _, entry in ipairs(added or {}) do
            if not takeEntry(self, entry) then visit.candidates[#visit.candidates + 1] = entry end
        end
        -- With the buyback list readable, the money path waits for the visit's end:
        -- a stack whose entry has not arrived yet must not be recorded twice.
        if final then
            for _, entry in ipairs(visit.candidates) do
                visit.unconfirmed = visit.unconfirmed + entry.qty
            end
            visit.candidates = {}
            reconcile(self, true)
        end
    else
        reconcile(self, final)
    end
    if not final then sayUnsaid(self) end
    announce()
end

local closeVisit

-- Read and record what the open merchant asks, and keep what this visit saw for its close. Goods
-- first seen counted leave what this side's other characters were told at once: until the close
-- this character would be answered by them.
local function readOffers(self)
    local ok, offers = pcall(recordMerchantPrices, self)
    local few = {}
    for id, unit in pairs(ok and offers or {}) do
        if not unit and visit.offers[id] ~= false then few[id] = false end
        visit.offers[id] = unit
    end
    if callable(self.MerchantGoodsSeen) then pcall(self.MerchantGoodsSeen, self, few) end
end

local function openVisit(self)
    -- A merchant opened with no close heard since ends the visit still open, booking it.
    if visit ~= nil and visit.open then closeVisit(self) end
    -- Only a visit that closed has booked its sales, and only a booked sale may be credited.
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
        open = true, serial = visitsOpened, openedAt = serverNow(self),
        merchant = merchantText(), openMoney = money(), bags = bags, seen = seen, byName = byName,
        buyback = readBuyback(), pending = {}, expected = {}, proved = {}, candidates = {},
        left = {}, leftBound = {},
        sales = {}, warnings = {}, unsaid = unsaid, proceeds = 0, recorded = 0, buybackCost = 0,
        boughtBack = 0, unconfirmed = 0, unrecorded = 0, backKeys = {},
        locks = itemLock.carried(), heldLeft = {}, offers = {},
    }
    itemLock.listen()
    -- The first reading this session: whatever it holds was sold before a /reload.
    if inherited == nil then
        inherited = {}
        for i, entry in ipairs(visit.buyback or {}) do inherited[i] = entry end
    end
    readOffers(self)
    announce()
end

-- What the visit sold, net of its own buybacks, as one money-ledger row per item: a
-- merchant pays one price per unit of an item, so nothing is lost by the sum, and a vendor
-- run of many stacks costs the ledger one row per item rather than one per stack.
local function bookVisit(self)
    local totals, order = {}, {}
    for _, sale in ipairs(visit.sales) do
        if not sale.boughtBack then
            local held = totals[sale.itemId]
            if held == nil then
                held = { name = sale.name, qty = 0, total = 0 }
                totals[sale.itemId] = held
                order[#order + 1] = sale.itemId
            end
            held.qty = held.qty + sale.qty
            held.total = held.total + sale.total
        end
    end
    for _, itemId in ipairs(order) do
        local held = totals[itemId]
        bookLedger(self, "vendor_sale_observed", itemId, held.name, held.qty, held.total)
    end
end

function closeVisit(self)
    if visit == nil or not visit.open then return end
    settle(self, true)
    visit.open = false
    bookVisit(self)
    -- Retail and WoW Forever: what he asked, for this side's other characters.
    if callable(self.MerchantGoodsSeen) then pcall(self.MerchantGoodsSeen, self, visit.offers) end
    -- The next line owed, once closed: read off the visit's last buyback reading, not the empty
    -- list a client answers once its merchant is gone. The rest follow, one a turn.
    pcall(sayUnsaid, self)
    announce()
end

-- ── The warning before a sale ───────────────────────────────────────────────
-- Said in chat only where the merchant dock is not on screen: its Worth more tab counts the
-- same stacks in either list. One line at the merchant's opening for the carried stacks no
-- line has named this session, then one for items arriving while it is open. Each item, a
-- WoW Forever version apart from its item, is valued once per visit; the history's switch
-- does not silence it, the player's chat switch (`vendorChatSwitchedOff`) does.
local looked = nil      -- the stackKeys valued at the merchant open now, or nil
local toldInChat = {}   -- the stackKeys this session's chat has already warned about
local worthMore         -- assigned with the reads below
-- How a WoW Forever piece with no price of its own is judged: its members are attached
-- below, beside the reads and the dock that use them.
local variantRule = {}

local function chatKey(warning)
    return stackKey(warning.itemId, warning.variant)
end

-- `list` is ordered largest gain first, so the stack named is the one most worth keeping.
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

-- The stacks still untold, said in chat where the dock that was to show them is not on
-- screen after all: one that never mounted, or one taken down mid-visit (by the player, or
-- by a merchant-replacement addon with the merchant's window). A frame later, so a plain
-- close (whose MERCHANT_CLOSED can follow the window's hide) ends the visit first and says
-- nothing.
local function warnUnlessDocked(self)
    -- Keyed on the visit's own `looked`, which the history's switch leaves standing.
    local at = looked
    if at == nil or not callable(BBB.ClientAfter) then return end
    BBB.ClientAfter(0, function()
        if looked ~= at or worthMore == nil or not callable(self.Print)
            or dockOnScreen(false) then
            return
        end
        pcall(function() tellInChat(self, worthMore(self, nil)) end)
    end)
end

local function warnBefore(self, opening)
    if looked == nil or not callable(self.Print) or worthMore == nil then return end
    local list = worthMore(self, nil, looked)
    if #list == 0 then return end
    if dockOnScreen(opening) then
        -- At the opening that is a prediction: the dock mounts after this file hears it.
        if opening then warnUnlessDocked(self) end
        return
    end
    tellInChat(self, list)
end

-- The private frame. Created at load so capture needs no Init of its own and no
-- slot in Core's wiring; each registration is its own pcall, because RegisterEvent
-- raises on an event the client does not publish.
-- PLAYER_LOGOUT ends a visit still open at a /reload or logout, before the flush, so its
-- sales are booked.
local CAPTURE_EVENTS = { "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE",
    "BAG_UPDATE_DELAYED", "PLAYER_MONEY", "PLAYER_LOGOUT" }

local function onCaptureEvent(event)
    if event == "MERCHANT_SHOW" then
        -- The game's refusal of the dock's Sell lasts the visit it was met at: the next
        -- visit offers the try press again.
        if BBB.FIRST_OPEN == true and callable(UI.ForgetMechanismRefusal) then
            pcall(UI.ForgetMechanismRefusal, "vendor_sell")
        end
        openVisit(BBB)
        looked = {}
        pcall(warnBefore, BBB, true)
    elseif event == "MERCHANT_CLOSED" or event == "PLAYER_LOGOUT" then
        looked = nil
        closeVisit(BBB)
    else
        local saidSale = false
        if visit ~= nil and visit.open then
            if event == "MERCHANT_UPDATE" then readOffers(BBB) end
            visit.saidSale = nil
            settle(BBB, false, event == "BAG_UPDATE_DELAYED")
            saidSale = visit ~= nil and visit.saidSale == true
        elseif visit ~= nil and event ~= "MERCHANT_UPDATE" then
            -- The lines the visit's last turns could not hold, one a turn after its close.
            pcall(sayUnsaid, BBB)
        end
        -- One line a turn: where this update's sale was just said, a stack that arrived
        -- with it waits for the next bag update or the next merchant.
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
                if not fine then visit = nil end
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

--- The recorded sales, newest first, as fresh tables (`index`, `at`, `itemId`, `itemKey`,
--- `variant`, `qty`, `unitCopper`, `totalCopper`, `quality`, `bound`, `boughtBack`,
--- `byItemValue`, `visit`, `merchant`, `name`). `filter`: `since`, `itemId`, and `names`,
--- false to leave `name` out, which asks the client for no item data.
function BBB:VendorHistoryRows(filter)
    local out = {}
    local store = historyStore(false)
    if store == nil then return out end
    local since = type(filter) == "table" and tonumber(filter.since) or nil
    local only = type(filter) == "table" and tonumber(filter.itemId) or nil
    local named = not (type(filter) == "table" and filter.names == false)
    for index = #store.rows, 1, -1 do
        local row = unpackRow(store.rows[index])
        if row ~= nil and (since == nil or row.at >= since)
            and (only == nil or row.itemId == only) then
            local merchant = row.merchant > 0 and store.merchants and store.merchants[row.merchant]
                or nil
            out[#out + 1] = {
                index = index, at = row.at, itemId = row.itemId,
                itemKey = row.variant > 0 and ("i:" .. row.itemId .. ":" .. row.variant)
                    or ("i:" .. row.itemId),
                variant = row.variant, qty = row.qty, unitCopper = row.unit,
                totalCopper = row.total, quality = row.quality,
                bound = hasFlag(row.flags, FLAG_BOUND),
                boughtBack = hasFlag(row.flags, FLAG_BOUGHT_BACK),
                byItemValue = hasFlag(row.flags, FLAG_ITEM_VALUE),
                visit = row.visit,
                merchant = type(merchant) == "string" and merchant or nil,
                name = named and itemNameFor(store, row) or nil,
            }
        end
    end
    return out
end

--- What a merchant last paid this character for one of `itemId` of the version `variant`
--- (0 or nil for none): the newest recorded sale the buyback list priced and nothing bought
--- back, as `unitCopper, at`; nil where none is held or the history is off. A sale proved
--- by the money alone proves a sum, never this item's own price.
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

--- Moves on every change to the stored rows: a reader that keeps what it read of them
--- reads them again when this has moved.
function BBB:VendorHistoryGeneration()
    return listeners.generation
end

--- Totals over the recorded sales since `since` (all of them for nil): `sales`
--- (rows), `items` (units), `proceeds` (copper, bought-back sales left out),
--- `boughtBack` (rows), plus the store's `held`, `capacity` and `refused` counts.
function BBB:VendorHistorySummary(since)
    local out = { sales = 0, items = 0, proceeds = 0, boughtBack = 0, held = 0,
        capacity = rowCap(), refused = 0 }
    local store = historyStore(false)
    if store == nil then return out end
    out.held = #store.rows
    out.refused = whole(store.refused, 0, 2 ^ 31) or 0
    for _, row in ipairs(self:VendorHistoryRows({ since = since })) do
        out.sales = out.sales + 1
        if row.boughtBack then
            out.boughtBack = out.boughtBack + 1
        else
            out.items = out.items + row.qty
            out.proceeds = out.proceeds + row.totalCopper
        end
    end
    return out
end

--- How many recorded sales `VendorHistoryClear(before)` would forget: the ones sold
--- before `before` (epoch seconds), or every stored row for nil. A row this build
--- cannot read has no age, so only the full clear counts (and takes) it.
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

-- This session's bookkeeping, pointed at the rows' new places after a clear (`moved[old]`
-- is a kept row's new index). A session sale whose row went leaves the session; its
-- visit's copy keeps the sale without an index. The open visit's merchant is re-interned.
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
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 64))),
            visit.merchant, MERCHANT_BYTES)
    end
end

--- Forget recorded sales on this character sold before `before` (epoch seconds), or all
--- for nil: the player's own confirmed press. Merchant prices and the ledger are
--- untouched, and the refused-sales count is spent. Answers true and the count, or false.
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
    -- The kept rows' names and merchants are interned afresh, so the strings only the
    -- forgotten sales used free their slots as well. A row this build cannot read is
    -- kept exactly as it was: it has no age to judge.
    local nameCap = math.min(NAME_INDEX_MAX,
        math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_NAMES, 400)))
    local merchantCap = math.min(MERCHANT_INDEX_MAX,
        math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 64)))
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
                    and intern(keptNames, nameCap, name, NAME_BYTES) or 0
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

--- The visit in progress, or this session's last: `open`, `serial` (this session's count of
--- visits at this one, never renumbered), `merchant`, `sales` (oldest first; `index` nil
--- where the history could not keep one, `variant` 0 for none), `proceeds`, `boughtBack`,
--- `unconfirmed` (units not proved sold), `unrecorded` (proved sales a full history
--- refused) and `warnings` (as at each sale; re-value before showing). nil before any.
--- With `serial`, the visit of that serial instead: the same one, or an earlier visit that
--- proved a sale and is still held (`pastVisits`), as its sales read now; nil for any other.
--- `before` is the serial of the newest held visit earlier than the one answered, or nil.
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
    -- A warning whose sale was bought back is no longer this visit's to say.
    local warnings = {}
    for _, warning in ipairs(of.warnings) do
        if not (type(warning.sale) == "table" and warning.sale.boughtBack) then
            warnings[#warnings + 1] = warning
        end
    end
    return {
        open = of.open, serial = of.serial, merchant = of.merchant, sales = sales,
        proceeds = of.proceeds, boughtBack = of.boughtBack,
        unconfirmed = of.unconfirmed, unrecorded = of.unrecorded or 0,
        warnings = warnings, before = before and before.serial or nil,
    }
end

--- Bring the open visit up to what the bags, the buyback list and the money say now: the
--- sell press asks before it reads what the visit proved, so a sale whose events have not
--- arrived yet still counts. A buyback list with room always shows a sale's entry, so a
--- stack it does not explain yet waits for that entry, as at any other settle. A full list
--- can hide one (`diffBuyback`): there the press follows a finished sale, a stack the list
--- does not explain is proved now by the money, as the visit's end would prove it, and an
--- entry that still shows for it afterwards settles against that sale (`takeProved`). It
--- books nothing; the visit books at its end. Answers whether a visit is open.
function BBB:VendorVisitSettle()
    if visit == nil or not visit.open then return false end
    local fine = pcall(function()
        settle(self, false, true)
        if visit.buyback ~= nil and #visit.buyback >= BUYBACK_WINDOW then
            reconcile(self, false)
            sayUnsaid(self)
        end
    end)
    if not fine then visit = nil end
    announce()
    return visit ~= nil
end

-- ── Prices: the quote tier, and only for the player's own items ─────────────

-- The source-and-age sentence of ONE figure: the quote's leading figure, or its
-- market value's own provenance where the value rule fell back to the market value.
-- Nil where there is nothing to state, and then the figure is not shown at all.
local function figureAge(self, quote, basis)
    if not callable(self.PriceAgeText) or type(quote) ~= "table" then return nil end
    local ok, text = pcall(self.PriceAgeText, self, quote, basis == "market" and "market" or nil)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The same figure with another player's left out, for a verdict that tells the player to
-- do something with their goods: a guildmate's or groupmate's figure is shown and named,
-- never what such a verdict stands on, so a peer-led buyout gives way to the player's own
-- sources'. ItemUnitValue's answers, over the quote with it left out (BBB:OwnItemPriceQuote).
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

-- What `qty` of `itemId` would fetch at auction now through `BBB:ItemUnitValue`:
-- `total, unit, basis, quote`, or nil where nothing prices it or its source and age
-- cannot be stated. `own` measures it off the player's own sources (ownUnitValue);
-- `variant` is a WoW Forever price variant (ItemPriceQuote's).
local function auctionValue(self, itemId, qty, own, variant)
    if not callable(self.ItemUnitValue) then return nil end
    local unit, basis, quote
    if own then
        unit, basis, quote = ownUnitValue(self, itemId, variant)
    else
        unit, basis, quote = self:ItemUnitValue(itemId)
    end
    if unit == nil or figureAge(self, quote, basis) == nil then return nil, nil, nil, quote end
    return unit * math.max(1, math.floor(tonumber(qty) or 1)), unit, basis, quote
end

--- What one of `itemId` is worth at auction off the player's own sources, as the warning
--- measures a sale: `unit, basis, quote`, BBB:ItemUnitValue's answers with another player's
--- figure left out, or nil where nothing prices it or its source and age cannot be stated.
function BBB:OwnUnitValue(itemId, variant)
    local _, unit, basis, quote = auctionValue(self, itemId, 1, true, variant)
    return unit, basis, quote
end

-- ── The player's minimum profit (Settings) ──────────────────────────────────

local function minGainValid(value)
    return type(value) == "number" and whole(value, 0, BBB.VENDOR_WARN_MIN_GAIN_MAX) ~= nil
end

-- A shared upvalue, not a closure per read: every carried item's warning asks.
local function readMinGain(section) return section.warnMinGain end

--- The least profit, in copper for the whole stack and net of the auction house's cut,
--- that the vendor warning and the merchant dock's list ask before they name an item:
--- the player's stored choice where it is readable and valid, the shipped 3 silver
--- otherwise. Answers `copper, isDefault`.
function BBB:VendorWarnMinGain()
    local stored = callable(self.ProfileTable) and self:ProfileTable("vendor") or nil
    if stored ~= nil then
        local ok, value = pcall(readMinGain, stored)
        if ok and value ~= nil and minGainValid(value) then return value, false end
    end
    return BBB.VENDOR_WARN_MIN_GAIN_DEFAULT, true
end

--- The shipped minimum profit, in copper: what the Settings page puts back.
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

--- Set the minimum profit (`copper`, a whole number from 0 to
--- `BBB.VENDOR_WARN_MIN_GAIN_MAX`). Answers true, or nil, the refusal word (`invalid`,
--- `unreadable`) and the sentence the Settings row renders. Refused rather than clamped;
--- the merchant surfaces on screen repaint under the new minimum.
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
        -- Created only where there is nothing there: a scalar in its place is a stored
        -- choice this build cannot read, and overwriting it would decide for the player.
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

--- Put the minimum profit back to the shipped default by clearing the stored choice, so
--- `BBB:VendorWarnMinGain` answers the default again and follows it if it changes.
--- Answers true, or false where the vendor settings cannot be read.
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

-- What the auction house keeps of a sale, in basis points: the cut every comparison with
-- what a vendor pays assumes (AHPost.lua's AHPostVendorCutBps, a WoW Forever goblin house's
-- unread cut taken at the goblin rate), else CraftQueue.lua's reading of this house, else
-- the common cut.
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

-- A WoW Forever variant's last sighting where it may still raise the warning: its min
-- buyout and when, else nil. The one read of it here; it raises a warning and clears none.
-- The desktop app's sightings alone: an earlier scan of the player's own is shown and offered,
-- and judges no sale.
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

-- How long ago a last sighting was, in the tooltip's words ("3 d ago"), or nil.
function variantRule.ago(self, at)
    local now = serverNow(self)
    if now == nil or type(at) ~= "number" or at > now then return nil end
    local text = BBB.AgeAgoText(now - at)
    return type(text) == "string" and text or nil
end

-- The warning's test with the house's cut and the player's minimum already read, so a
-- pass over every carried stack reads them once. A `link` naming a WoW Forever version
-- judges that version: its own figure and what a vendor pays for the stack. `variant`, where
-- given, is the one the link names, already read. A figure that is not the version's own
-- (its item's, then its last sighting, which no `poor` stack asks) may raise the warning
-- and never clears it: where neither does, the second answer is true. With no `vendorTotal` the
-- caller holds stacks a merchant buys (carriedSellable), whatever is kept of their item.
local function judgeSale(self, itemId, qty, vendorTotal, bps, minGain, link, variant, poor)
    local id = tonumber(itemId)
    qty = math.max(1, math.floor(tonumber(qty) or 1))
    if id == nil then return nil end
    if variant == nil then variant = linkPriceVariant(self, id, link) end
    if vendorTotal == nil then
        local unit = variant and stackSellValue(id, link, false) or sellValue(id, false)
        vendorTotal = unit and unit * qty or nil
    end
    vendorTotal = tonumber(vendorTotal)
    if vendorTotal == nil or vendorTotal <= 0 then return nil end
    local total, _, basis, quote = auctionValue(self, id, qty, true, variant)
    if total ~= nil then
        local net = total - math.floor(total * bps / 10000)
        local profit = net - vendorTotal
        if net >= WARN_RATIO * vendorTotal and profit >= minGain then
            -- Eight fields with the name a caller adds: one more doubles every table's hash,
            -- so the link and its variant are kept only where it names a version.
            local warning = { itemId = id, qty = qty, auctionTotal = total,
                vendorTotal = vendorTotal, profit = profit, basis = basis, quote = quote }
            if variant ~= nil then warning.link, warning.variant = link, variant end
            return warning
        end
    end
    if variant == nil or poor or type(quote) ~= "table" or quote.variantExact == true then
        return nil
    end
    local copper, at = variantRule.seen(self, id, variant)
    if copper ~= nil then
        local seenTotal = copper * qty
        local net = seenTotal - math.floor(seenTotal * bps / 10000)
        local profit = net - vendorTotal
        if net >= WARN_RATIO * vendorTotal and profit >= minGain then
            -- No auction figure, basis or quote: nothing can draw or date it as one.
            return { itemId = id, qty = qty, vendorTotal = vendorTotal, profit = profit,
                seenUnit = copper, seenAt = at, link = link, variant = variant }
        end
    end
    return nil, true
end

--- The warning: `qty` of `itemId` sold (or about to be sold) for `vendorTotal` would,
--- once the auction house took its cut, bring at least twice that AND at least the
--- player's minimum profit more (`BBB:VendorWarnMinGain`). Answers `{ itemId, qty,
--- auctionTotal, vendorTotal, profit, basis, quote }`, or nil: `auctionTotal` is
--- the quote's own figure for the stack (the one a surface shows, with its source and
--- age), `profit` what it brings over the vendor after the cut. `vendorTotal` defaults
--- to the item's own vendor value. With `link`, the stack's own, a WoW Forever version it
--- names is judged on its own figure (BBB:AuctionOverVendor's) and its own vendor value, and
--- the warning carries the link as `link` and its variant as `variant`. Where that version
--- has no figure of its own and the item's names nothing, a stack whose `quality` is not
--- poor (0) is judged on the version's last sighting: such a warning is `{ itemId, qty,
--- vendorTotal, profit, seenUnit, seenAt, link, variant }`, a unit min buyout and when it
--- was seen, and no auction figure. A second answer, true, says nothing judged a version
--- that has no figure of its own.
function BBB:VendorSaleWarning(itemId, qty, vendorTotal, link, quality)
    if vendorTotal == nil and self:MerchantRefuses(itemId) then return nil end
    return judgeSale(self, itemId, qty, vendorTotal, cutBps(self), (self:VendorWarnMinGain()),
        link, nil, tonumber(quality) == 0)
end

--- What a vendor pays for one of `itemId` (0 where none buys it), or nil while the client
--- has not cached the item. With `link`, a stack's own link, the figure is that stack's
--- (an item's level changes it), falling back to the id's where the link answers nothing.
--- `noValue` is a carried stack's own flag, as its slot read it: a stack in hand answers for
--- itself before what is kept of its item (BBB:MerchantRefuses).
function BBB:VendorSellValue(itemId, link, noValue)
    return stackSellValue(tonumber((BBB.PlainValue(itemId))), link, noValue)
end

--- `count` of `itemId` (one where none is given) at auction against a vendor, measured as
--- the warning measures a sale (the player's own sources, the house's cut taken on the
--- whole): `total, net, vendor`, the auction figure a surface shows for that many, the same
--- after the cut, and what a vendor pays for them. nil where nothing prices the item, its
--- source and age cannot be stated, or its vendor value is unread. With `link`, the vendor
--- figure is that stack's (BBB:VendorSellValue, `noValue` too), and the auction figure is the
--- WoW Forever price variant's the link names (Containers.PriceVariantOf) wherever the
--- delivery holds one, else the item id's.
function BBB:AuctionOverVendor(itemId, link, count, noValue)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local qty = tonumber(count) or 1
    if qty ~= qty or qty < 1 then qty = 1 end
    qty = math.floor(qty)
    local vendor = stackSellValue(id, link, noValue)
    if vendor == nil then return nil end
    local total = auctionValue(self, id, qty, true, linkPriceVariant(self, id, link))
    if total == nil then return nil end
    return total, total - math.floor(total * cutBps(self) / 10000), vendor * qty
end

-- The list to sell's private helpers (below), kept in one table: this file is near Lua's
-- local ceiling.
local sell = {}

-- Whether one unit at `figure` (nil for none) brings less than `limit` once the house keeps
-- `bps` of it, on the exact share, as AHPost.lua's vendor floor measures a post: the one
-- reading of "a vendor pays more", whatever the count.
function sell.netsUnder(figure, limit, bps)
    return figure == nil or figure * (10000 - bps) < limit * 10000
end

-- A stack's auction figure after the house's cut, taken once on the whole as the list to sell
-- takes it, or nil.
function sell.afterCut(self, total)
    total = tonumber(total)
    if total == nil then return nil end
    return total - math.floor(total * cutBps(self) / 10000)
end

--- What `count` of `itemId` (one where none is given) brings by each outlet, off the
--- player's own sources: `vendor, figures, vendorPaysMore`. `vendor` is what a vendor pays
--- for that many (0 where none buys it, nil while the item is unread, the stack `link` names
--- deciding); `figures` is nil where no figure can be stated, else `{ buyoutNet, marketNet,
--- quote, exact }` (`exact`: the figures are the price variant's the link names, not the
--- item's): each net is that figure for the count after the house's cut taken once on the
--- whole, present only where the quote supports it as a value (a min buyout far under its own
--- reading's level is not one: the sweep's level stands in where the quote holds one) and its
--- source and age can be stated, and
--- `quote` is the player's own sources' quote both are read from. `vendorPaysMore`, with
--- `figures`, is true where a vendor pays more than every figure stated brings after the
--- house's cut on the exact share the list to sell weighs (a net rounds the cut down once on
--- the whole stack, so it can stand level with the vendor where the share is under it).
--- `noValue` is the stack's own flag (BBB:VendorSellValue).
function BBB:StackSaleFigures(itemId, link, count, noValue)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local qty = tonumber(count) or 1
    if qty ~= qty or qty < 1 or qty == math.huge then qty = 1 end
    qty = math.floor(qty)
    local unit = stackSellValue(id, link, noValue)
    local vendor = unit and unit * qty or nil
    if not callable(self.ItemUnitValue) then return vendor, nil end
    local _, _, quote = ownUnitValue(self, id, linkPriceVariant(self, id, link))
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

-- The carried bags as they stand: the open visit's own reading, since every bag change at
-- a merchant settles the visit (and announces) before anything else reads them; a fresh
-- walk away from one.
local function currentBags()
    if visit ~= nil and visit.open and visit.bags ~= nil then return visit.bags end
    return snapshotBags()
end

-- `bags` where it is a reading (one paint's), else the bags as they stand.
local function readingOr(bags)
    if type(bags) == "table" and type(bags.byKey) == "table" then return bags end
    return currentBags()
end

-- The carried items a vendor would buy and the auction house could take, by stackKey with
-- the count carried, skipping the keys `seen` holds: a WoW Forever version is an item of its
-- own, with the link and the name its stacks show. `poor` is true where any carried stack of
-- the key, bound or not, is poor quality: the game's own junk, which the list to sell's junk
-- rule takes and a last sighting therefore never judges. `bags`, where given, is a reading
-- the caller already took (one per paint). A stack the player locked is left out, or with
-- `lockedOnly` is the only kind taken; each entry counts its stacks. An item the player keeps
-- (sell.keptKnown) is left out too, so every read built on this is quiet about it, or with
-- `withKept` is taken marked `kept`; the lock is asked first. So is a stack the character still
-- needs (sell.kept), whatever `withKept`. `memo` is the list to sell's, where it asks.
local function carriedSellable(seen, bags, lockedOnly, withKept, memo)
    local byKey, poor = {}, {}
    memo = memo or {}
    for _, held in pairs(readingOr(bags).byKey) do
        local kept = not lockedOnly and sell.keptKnown(BBB, held.id, memo)
        -- Stack by stack: one bound stack of an item says nothing about the others.
        for _, slot in ipairs(held.slots) do
            local variant = slotVariant(slot, held.id)
            local key = stackKey(held.id, variant)
            if slot.quality == 0 then poor[key] = true end
            if not slot.bound and not refusals.of(held.id, slot.noValue) and not (seen and seen[key])
                and (withKept or not kept)
                and BBB.Containers.playerHeld(slot.bag, slot.slot) == (lockedOnly == true)
                and (lockedOnly or not sell.kept(BBB, slot, memo)) then
                local entry = byKey[key]
                if entry == nil then
                    entry = { itemId = held.id, qty = 0, stacks = 0, name = held.name,
                        quality = slot.quality, kept = kept or nil }
                    if variant ~= nil then
                        entry.link, entry.variant = slot.link, variant
                        entry.name = slot.linkName or held.name
                    end
                    byKey[key] = entry
                end
                entry.qty = entry.qty + slot.count
                entry.stacks = entry.stacks + 1
            end
        end
    end
    for key, entry in pairs(byKey) do entry.poor = poor[key] == true end
    return byKey
end

-- A warning on a figure first, largest profit first; then one on a last sighting, by item:
-- a sighting orders nothing.
local function byProfit(a, b)
    local aSeen, bSeen = a.seenUnit ~= nil, b.seenUnit ~= nil
    if aSeen ~= bSeen then return bSeen end
    if not aSeen and a.profit ~= b.profit then return a.profit > b.profit end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.link or "") < (b.link or "")
end

-- The dock's Worth more rows: every kept row after every row not kept, each side byProfit.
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

-- The carried stacks worth warning about, as byProfit orders them, at most `limit` (all
-- of them for nil), and then every WoW Forever piece nothing judged (judgeSale's second
-- answer) as `{ itemId, variant, link, qty, name }`, by name. `seen`, where given, is the
-- set of items already valued this merchant visit: those are skipped, and every item
-- valued here joins it. `bags` as carriedSellable's. An item the player keeps is left out, or
-- with `withKept` (the dock's own list, where the list to sell is offered) is a row marked
-- `kept` after every other; there each row also carries a stable string `id`.
worthMore = function(self, limit, seen, bags, withKept)
    local out, unjudged = {}, {}
    local bps, minGain = cutBps(self), (self:VendorWarnMinGain())
    withKept = withKept == true and sell.offered()
    for key, entry in pairs(carriedSellable(seen, bags, nil, withKept)) do
        if seen then seen[key] = true end
        local warning, open = judgeSale(self, entry.itemId, entry.qty, nil, bps, minGain,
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
    if limit ~= nil then
        local cap = math.max(1, math.floor(tonumber(limit) or 20))
        for i = #out, cap + 1, -1 do out[i] = nil end
    end
    return out, unjudged
end

--- The carried stacks the warning would fire for if they were sold: unbound items a
--- vendor buys that would bring at least twice as much on the auction house after its
--- cut, and the player's minimum profit more. Largest profit first, at most `limit`
--- (default 20); a WoW Forever piece named by its version's last sighting (`seenUnit`, as
--- BBB:VendorSaleWarning's) after those named on a figure, by item id. A read of the
--- player's own bags, never an item looked up by name. `bags` is the dock's own reading of
--- them for one paint, where it has one. A second answer lists the WoW Forever pieces above poor quality whose
--- version has no figure of its own and that nothing named, `{ itemId, variant, link, qty,
--- name }`, by name: nothing here says whether a vendor pays them what they are worth. An item
--- on Bag space's kept list (where it reads, and the list to sell is offered) is left out, or
--- with `withKept` is a row marked `kept = true` after every other, each side in that order,
--- the cap counting both; each row then carries a stable string `id`.
function BBB:VendorWorthMoreCarried(limit, bags, withKept)
    return worthMore(self, tonumber(limit) or 20, nil, bags, withKept)
end

--- How many carried items the warning would fire for now, off the visit's own bag reading
--- (or `bags`, as VendorWorthMoreCarried's): an item the player keeps is not counted.
function BBB:VendorWorthMoreCount(bags)
    return #worthMore(self, nil, nil, bags)
end

-- ── The list to sell (Retail and WoW Forever) ───────────────────────────────
-- Where FirstOpen.lua loaded, the merchant dock lists by default what a merchant is the better
-- way out for: a stack every one of whose own figures brings less than the vendor's price once
-- the house takes its cut, and junk until the auction house brings the shipped Minimum profit (or
-- the player's lower one) more on the count carried. BBB:VendorIsBetter is that line, and
-- BBB:StackSellAdvice, which the tooltip's word and the bag ring follow, asks it too. The
-- worth-more list is the player's switch.
-- Neither list can name a stack the other names: the warning asks the player's Minimum profit,
-- never less than the junk's line, on the same count, figure and vendor price; a version's last
-- sighting, which no list to sell asks, judges no poor-quality stack.

local MODE_PREF = "panel.merchant.worthMore"

-- The one gate: the list to sell exists only where FirstOpen.lua loaded, asked at call time.
function sell.offered() return BBB.FIRST_OPEN == true end

--- Whether the merchant dock lists the carried stacks worth more at auction rather than the
--- list to sell: always on the Classic manifests, the player's choice elsewhere (unset is
--- the list to sell).
function BBB:VendorDockListsWorthMore()
    if not sell.offered() then return true end
    local ok, section = pcall(self.ProfileTable, self, "merchantdock")
    return ok and type(section) == "table" and section.worthMore == true
end

--- Once per profile, return the opening tab to the list to sell: two panel presses once
--- wrote the same cell the Settings switch now owns, so a stored true may never have been
--- the player's choice. The marker beside it keeps the reset from ever running again.
function BBB:SettleVendorDockOpening()
    if not sell.offered() then return end
    local section = self:ProfileTable("merchantdock")
    if section == nil or section.worthMoreReset == true then return end
    section.worthMore = nil
    section.worthMoreReset = true
end

--- Choose the merchant dock's list (`on`: the stacks worth more): the Settings switch's own
--- cell, written through its entry, so the page and an open dock follow at once. Answers
--- true, or false and why.
function BBB:SetVendorDockListsWorthMore(on)
    if not callable(self.SetPreference) then return false end
    return self:SetPreference(MODE_PREF, on == true)
end

local function containerApi()
    local ns = _G.C_Container
    return type(ns) == "table" and ns or nil
end

-- Whether a vendor would take the stack back as a refund rather than buy it, by the sale's
-- own reader (BBB:VendorStackRefundable). A read that raises keeps it off the list; a client
-- without the read has nothing refundable.
function sell.refundable(bag, slot)
    if not callable(BBB.VendorStackRefundable) then return false end
    local refundable, why = BBB:VendorStackRefundable(bag, slot)
    if refundable == nil then return why ~= "absent" end
    return refundable
end

-- Whether the stack is worn: a vendor pays less for it than the item data says. A stack that never
-- wears has no durability; one the client has and keeps to itself is a doubt.
function sell.damaged(bag, slot)
    local ns = containerApi()
    if ns == nil or not callable(ns.GetContainerItemDurability) then return false end
    local ok, rawNow, rawMost = pcall(ns.GetContainerItemDurability, bag, slot)
    if not ok then return true end
    local now, most = tonumber((BBB.PlainValue(rawNow))), tonumber((BBB.PlainValue(rawMost)))
    if now == nil or most == nil then return type(rawNow) ~= "nil" or type(rawMost) ~= "nil" end
    return most > 0 and now < most
end

--- Whether the stack in (bag, slot) is worn, so a vendor pays less for it than its item
--- says: the list to sell's own reading, true where the client will not say.
function BBB:VendorStackDamaged(bag, slot)
    return sell.damaged(bag, slot)
end

-- Whether the player told the game to leave this bag's junk out of its junk sale, read once
-- per bag into `memo`. A read that raises, or that the client keeps to itself, keeps the junk.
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

-- The item's class and subclass, once a memo: nil where the client does not say.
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

-- What the slot itself calls a quest item or a quest's start, or an open quest asks for by name.
-- Never the item's class: goods no quest wants carry it.
function sell.forQuest(self, id, bag, slot, memo)
    if memo.quests[id] == nil then
        memo.quests[id] = callable(self.QuestAsksFor) and self:QuestAsksFor(id) == true
    end
    if memo.quests[id] then return true end
    local read = type(BBB.BoundGear) == "table" and BBB.BoundGear.questFlag or nil
    return callable(read) and read(bag, slot) ~= false
end

-- Whether the stack opens (a clam, a lockbox), which the sale refuses: a press would open it.
function sell.opens(bag, slot)
    local ns = containerApi()
    if ns == nil or not callable(ns.GetContainerItemInfo) then return false end
    local ok, info = pcall(ns.GetContainerItemInfo, bag, slot)
    if not ok then return true end
    return type(info) == "table" and BBB.PlainValue(info.hasLoot) ~= false
end

-- Why a stack is held off the list whatever a merchant pays for it, or nil; `slot` is a record
-- of this file's or of Containers.readSlot's. Any doubt holds it.
function sell.heldOff(self, slot, memo)
    local id, bag, at = slot.id or slot.itemId, slot.bag, slot.slot
    local class, subclass = sell.class(id, memo)
    if sell.forQuest(self, id, bag, at, memo) then return "quest" end
    local tools = BBB.BAG_SPACE_TOOL_IDS
    if type(tools) == "table" and tools[id] or (class == 2 and subclass == 20) then return "tool" end
    -- While something the character may need cannot be read, all waits but what no quest, craft or
    -- route takes: junk, and soulbound gear.
    local needs = sell.needs(self, memo)
    if (memo.needUnread or needs and needs.unread == true) and slot.quality ~= 0
        and BBB.PlainValue(slot.bound) ~= true then
        return "unread"
    end
    -- Only what can be worn is in a set or carries an enchant or a gem: goods never wait on those
    -- reads.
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
--- slot, as Containers.readSlot answers it), or nil: "quest", "tool", "equipment_set", "enchanted"
--- (an enchant or a gem), "unreadable" (gear whose link does not parse), "opens", "refundable",
--- "damaged", "junk_bag" (junk in a bag the player keeps out of junk selling), or "unread" (what the
--- character needs, or the stack, cannot be read). The tooltip's word asks it too, so "Vendor it"
--- never stands on what the list leaves out.
function BBB:VendorHeldOff(held)
    local ok, why = pcall(sell.heldOff, self, held, sell.memo())
    if ok then return why end
    return "unread"
end

--- The one line "Vendor it" and the list to sell stand on: whether a merchant is the better way
--- out for a stack of `quality`. True where he pays more than every figure brings (`paysMore`,
--- BBB:StackSaleFigures' third answer), and for poor quality until the auction house brings the
--- Minimum profit more: `net`, the larger figure's for the count carried after the cut, against
--- `vendor`, what a merchant pays for that many. The shipped amount, or the player's where that is
--- less: a higher one asks more of a trip to the auction house and gives no grey away.
function BBB:VendorIsBetter(quality, vendor, net, paysMore)
    if paysMore == true then return true end
    return quality == 0
        and net - vendor < math.min((self:VendorWarnMinGain()), (self:VendorWarnMinGainDefault()))
end

-- What a stack is listed under: its item id, or its own link where that names a version
-- of the item (BagHighlight.lua's countKey, whose file only Retail and WoW Forever load).
function sell.key(itemId, link)
    if type(link) ~= "string" then return itemId end
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parse) then return link end
    local ok, id, variant, representable = pcall(parse, link)
    if ok and id == itemId and variant == nil and representable == true then return itemId end
    return link
end

-- Whether no auction listing can take the stack; a build without the reader cannot say, so
-- the stack is not offered as one the auction house prices lower.
function sell.neverListed(self, slot, memo)
    if not callable(self.SlotNeverListable) then return true end
    local ok, never = pcall(self.SlotNeverListable, self, slot.bag, slot.slot, slot.id,
        slot.bound, memo)
    return not ok or never ~= false
end

-- The player's own figures for one of `itemId` (of the WoW Forever version `variant` names,
-- where given): the leading unit, its basis and quote, and the quote's market value where it
-- stands supported.
function sell.figures(self, itemId, variant)
    if not callable(self.ItemUnitValue) then return nil end
    local unit, basis, quote = ownUnitValue(self, itemId, variant)
    local market = type(quote) == "table" and quote.marketUnsupported ~= true
        and tonumber(quote.market) or nil
    if market ~= nil and market <= 0 then market = nil end
    return unit, basis, quote, market
end

-- The bar every own figure is held to: the lower of the stack's and the item's vendor price,
-- for a stack a merchant buys.
function sell.limit(itemId, vendorUnit)
    local base = sellValue(itemId, false)
    return (base ~= nil and base > 0 and base < vendorUnit) and base or vendorUnit
end

-- Whether the player bought this item (and version) back at the open visit, whichever visit
-- or session sold it: theirs to keep for the visit, so no list offers it again.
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
    -- The version its link names, as each sale's is; the stack's own only where it names none.
    local variant = slotVariant(slot) or slot.variant
    if variant == nil then
        local parse = BBB.Containers and BBB.Containers.ParseItemLink
        local ok, parsed = false, nil
        if callable(parse) and type(slot.link) == "string" then
            local read, _, inLink = pcall(parse, slot.link)
            ok, parsed = read, inLink
        end
        variant = ok and parsed or 0
    end
    return memo.back[slot.id .. ":" .. variant] == true
end

-- What the character still needs of the bags (BBB:NeededStacks, Retail and WoW Forever), false for
-- nothing: read once a memo, so the list reads the bags once and the click's own verdict reads them
-- again.
function sell.needs(self, memo)
    if memo.keep == nil then
        local ok, walk = true, nil
        if callable(self.NeededStacks) then ok, walk = pcall(self.NeededStacks, self) end
        memo.keep = ok and type(walk) == "table" and type(walk.kept) == "table" and walk or false
        memo.needUnread = not ok
    end
    return memo.keep
end

-- Whether the character still needs the stack, and yes where that read raises.
function sell.kept(self, slot, memo)
    local needs = sell.needs(self, memo)
    if memo.needUnread then return true end
    local row = needs and needs.kept[slot.bag]
    return type(row) == "table" and row[slot.slot] ~= nil
end

-- Bag space's kept list as a set of ids, read once a memo into `memo.keptIds`; false where
-- it cannot be read or the read raises.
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

-- May the list SELL `itemId`? Not where the player keeps it on Bag space's kept list, and
-- not on any doubt: true too for an id that is no number and where the list cannot be read.
function sell.keptItem(self, itemId, memo)
    itemId = tonumber(itemId)
    if itemId == nil or itemId ~= itemId then return true end
    local ids = sell.keptRead(self, memo or {})
    return ids == false or ids[itemId] == true
end

-- May the dock stay QUIET about `itemId`? Only where the list to sell is offered and the kept
-- list reads and holds it: false on any doubt, the other way from sell.keptItem, so an unknown
-- never silences a warning. Never asked whether something may be sold.
function sell.keptKnown(self, itemId, memo)
    itemId = tonumber(itemId)
    if not sell.offered() or itemId == nil or itemId ~= itemId then return false end
    local ok, ids = pcall(sell.keptRead, self, memo or {})
    return ok and ids ~= false and ids[itemId] == true
end

itemLock.keeps = sell.keptKnown

-- Whether a visit's stored warning still stands: none once its sale is bought back; a kept
-- item's while it is still kept and a needed one's while the bags are short of it, else where
-- its sale is still worth more (never a bound one), as the callout values it; any other as
-- stored.
function sell.warningStands(self, warning, memo)
    local sale = type(warning.sale) == "table" and warning.sale or nil
    if sale ~= nil and sale.boughtBack then return false end
    if not (warning.kept or warning.needed) or itemLock.stands(self, warning, memo) then return true end
    if sale ~= nil and sale.bound then return false end
    return self:VendorSaleWarning(warning.itemId, warning.qty, warning.vendorTotal, warning.link,
        sale and sale.quality) ~= nil
end

--- Whether the list to sell keeps `itemId` from every sale: on Bag space's kept list, read
--- afresh, and true on any doubt; false wherever the list to sell is not offered.
function BBB:VendorSellKept(itemId)
    if not sell.offered() then return false end
    local ok, kept = pcall(sell.keptItem, self, itemId, {})
    return not ok or kept ~= false
end

--- Whether the merchant dock stays quiet about `itemId`, which the player keeps: only where
--- the list to sell is offered and Bag space's kept list reads and holds it; false on any
--- doubt. Never whether it may be sold (BBB:VendorSellKept).
function BBB:VendorSellKeptKnown(itemId)
    local ok, known = pcall(sell.keptKnown, self, itemId, {})
    return ok and known == true
end

-- How many of the stack's item, or of the version it names, the worth-more list counts: read once
-- a memo, off the reading it was made for. The stack's own count where none is counted.
function sell.carriedCount(slot, memo, variant)
    if memo.carried == nil then
        memo.carried = carriedSellable(nil, memo.bags, nil, true, memo)
    end
    local entry = memo.carried[stackKey(slot.id, variant)]
    return entry and entry.qty or slot.count or 1
end

-- What the stack's item, or the version it names, brings at auction beside what a merchant pays
-- (`vendorUnit`), once a key a memo: { unit, basis, quote, own, under, net, pays }, empty with no
-- figure to state, or `undated` where one is held whose age nothing can say (a delivery stamped
-- ahead of the realm's clock). `own` is false for a version wearing its item's figure, `under`
-- true where every figure brings less than the vendor's price; `net`, of the larger figure, and
-- `pays` are for the count carried.
function sell.sale(self, slot, memo, vendorUnit)
    local id = slot.id
    local key = sell.key(id, slot.link)
    local sale = memo.sales[key]
    if sale ~= nil then return sale end
    sale = {}
    memo.sales[key] = sale
    if memo.bps == nil then memo.bps = cutBps(self) end
    local bps, variant = memo.bps, slotVariant(slot)
    local unit, basis, quote, market = sell.figures(self, id, variant)
    if unit == nil then return sale end
    if figureAge(self, quote, basis) == nil then
        sale.undated = true
        return sale
    end
    -- The vendor price the warning weighs: a WoW Forever version's own, else the item's.
    local limit = variant ~= nil and vendorUnit or sell.limit(id, vendorUnit)
    local count = sell.carriedCount(slot, memo, variant)
    sale.unit, sale.basis, sale.quote = unit, basis, quote
    sale.own = key == id or quote.variantExact == true
        or (callable(self.ItemRollsSuffixes) and self:ItemRollsSuffixes(id) == false)
    sale.under = sell.netsUnder(unit, limit, bps) and sell.netsUnder(market, limit, bps)
    -- One cheap listing leads the quote; the market value beside it says what the item brings.
    local best = math.max(unit, market or 0) * count
    sale.net = best - math.floor(best * bps / 10000)
    sale.pays = limit * count
    return sale
end

-- The rule that takes a stack a merchant buys at `vendorUnit`: "junk", "bound" (true fifth where
-- the kept list alone holds the piece off) or "priced" with its auction unit, basis and quote.
-- nil where none does, and why. `want` asks one rule alone.
function sell.ruleOf(self, slot, memo, want, vendorUnit)
    if sell.boughtBackHere(slot, memo) then return nil, "bought_back" end
    if sell.kept(self, slot, memo) then
        return nil, memo.needUnread and "unread"
            or sell.forQuest(self, slot.id, slot.bag, slot.slot, memo) and "quest" or "needed"
    end
    if slot.quality == 0 then
        if want ~= nil and want ~= "junk" then return nil end
        -- No auction takes a bound stack, so nothing is weighed against its vendor price.
        local sale = not slot.bound and sell.sale(self, slot, memo, vendorUnit) or nil
        -- A price held is no junk's, whatever cannot be said of it yet.
        if sale ~= nil and sale.undated then return nil, "unpriced" end
        if sale ~= nil and sale.unit ~= nil
            and not self:VendorIsBetter(0, sale.pays, sale.net, sale.under) then
            return nil, "worth"
        end
        return "junk"
    elseif slot.bound then
        -- Outgrown soulbound gear no auction can take: judged on the piece alone, never a price.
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

-- What the one answer for a stack (BBB:StackSellAdvice) has against selling it here, as the
-- reason it is left out, or nil: its word, else its reason for having none (better than the worn
-- piece, worth more in materials, or "unread": the answer failed). Priced goods need its "vendor".
-- Junk and a bound piece need none: with neither word nor reason nothing is known to be better. A
-- word this list does not know is none of a merchant's.
sell.BETTER = { auction = "worth", disenchant = "disenchant", keep = "needed" }
function sell.betterWay(self, slot, rule)
    if not callable(self.StackSellAdvice) then return rule == "priced" and "unpriced" or nil end
    local word, why = self:StackSellAdvice(slot.id, slot.bag, slot.slot)
    if word == "vendor" then return nil end
    if word ~= nil then return sell.BETTER[word] or "unread" end
    return why or rule == "priced" and "unpriced" or nil
end

-- How the list to sell takes one carried slot (`historySlot`'s record): `rule` ("priced",
-- "junk" or "bound"), the vendor's unit price, and for "priced" the auction unit, basis and
-- quote; nil where it leaves the stack out, `memo.why` then the reason of one a merchant would
-- buy (sell.OUT_WORDS). `want` asks one rule alone. `memo` is one reading's (sell.memo); a kept
-- item answers nil unless `memo.drawKept`, which hears its rule and a sixth answer, true.
function sell.judge(self, slot, memo, want)
    memo.why = nil
    if slot.id == nil or slot.noValue == true then return nil end
    local vendorUnit = stackSellValue(slot.id, slot.link, slot.noValue)
    if vendorUnit == nil or vendorUnit <= 0 then return nil end
    local rule, unit, basis, quote, kept = sell.ruleOf(self, slot, memo, want, vendorUnit)
    local why = unit
    if rule ~= nil then why = sell.heldOff(self, slot, memo) end
    -- A stack the player locked is never listed; `memo.held` counts those the list would hold.
    if BBB.Containers.playerHeld(slot.bag, slot.slot) then
        if rule ~= nil and why == nil then memo.held = (memo.held or 0) + 1 end
        why = "player_locked"
    end
    if rule == nil or why ~= nil then
        memo.why = why
        return nil
    end
    -- A kept item is never offered: only a memo that draws kept rows (`drawKept`) hears the
    -- rule it would have, and that it is kept.
    if kept or sell.keptItem(self, slot.id, memo) then
        if memo.drawKept then return rule, vendorUnit, unit, basis, quote, true end
        memo.why = "kept"
        return nil
    end
    memo.why = sell.betterWay(self, slot, rule)
    if memo.why ~= nil then return nil end
    return rule, vendorUnit, unit, basis, quote
end

-- One reading's: SlotNeverListable's memo (`never`), the bags' junk flags (`kept`), item classes,
-- what quests ask for and what each key brings, and beside them the kept list (`keptIds`), the
-- needed stacks (`keep`), the counts carried and BoundGear.lua's reads as they are asked.
-- `bags` is the reading the counts are of, the bags as they stand for nil.
function sell.memo(bags)
    return { never = {}, kept = {}, class = {}, quests = {}, sales = {}, bags = bags }
end

-- Whether the list to sell offers outgrown bound gear: the player's switch (Preferences.lua),
-- where BoundGear.lua loaded.
sell.BOUND_PREF = "panel.merchant.boundGear"
function sell.boundOn(self)
    return sell.offered() and callable(self.BoundGearOffer) and callable(self.Preference)
        and self:Preference(sell.BOUND_PREF) == true
end

--- Whether that switch is on until the player chooses: on WoW Forever alone.
function BBB:VendorBoundGearDefault()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

-- Priced rows first, then junk, then bound gear, which a press of its own sells.
sell.RANK = { priced = 1, junk = 2, bound = 3 }

function sell.bagOrder(a, b)
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

-- Every kept row after every row not kept, each in the list's own order.
function sell.rowOrder(a, b)
    if (a.kept == true) ~= (b.kept == true) then return b.kept == true end
    if a.rule ~= b.rule then return (sell.RANK[a.rule] or 4) < (sell.RANK[b.rule] or 4) end
    if a.vendorTotal ~= b.vendorTotal then return a.vendorTotal > b.vendorTotal end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return a.id < b.id
end

--- The list to sell, off the visit's own bag reading: one row per item and rule, `{ id,
--- rule ("priced", "junk" or "bound"), itemId, link (nil for a plain item; a bound row's
--- always its piece's), variant (the WoW Forever version the link names, or nil), name, qty,
--- vendorTotal, auctionTotal, auctionNet and auctionUnit ("priced" only), basis, quote, slots }`,
--- `auctionNet` the stack's auction figure after the house's cut, taken once on the whole as
--- BBB:AuctionOverVendor takes it, `quality` the item's, `id` a stable string and `slots` the
--- qualifying stacks in bag order (`{ bag, slot, count, link, vendorUnit }`). Priced rows first,
--- then junk, then bound gear, each by vendor total, largest first; no cap. An item on Bag
--- space's kept list (read afresh each call) keeps its row and id, marked `kept = true`, after
--- every row not kept. Empty on the Classic manifests.
--- `bags` as VendorWorthMoreCarried's. Second answer: how many stacks the player locked the
--- list would otherwise hold. Third: every other carried stack a merchant would buy, as
--- `{ slot, why }`, its reading's record and the reason the list leaves it out.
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
        -- A bound row is its piece's own: each is judged by its own item level.
        local own = hit.rule == "bound" and type(slot.link) == "string"
        local version = key ~= slot.id or own
        local id = (hit.rule == "priced" and "p:" or hit.rule == "bound" and "b:" or "j:")
            .. (version and (slot.link:match("|H(item:[^|]+)|h") or slot.link) or tostring(slot.id))
        local row = byId[id]
        if row == nil then
            row = { id = id, rule = hit.rule, itemId = slot.id,
                link = version and slot.link or nil,
                variant = version and slotVariant(slot) or nil,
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

-- How many of `rows` the player has not kept: whether the bar has anything to offer.
function sell.unkept(rows)
    local n = 0
    for _, row in ipairs(rows or {}) do
        if row.kept ~= true then n = n + 1 end
    end
    return n
end

-- How many stacks `rows` hold in rows not kept: the To sell tab's number, Sell all's own
-- wherever one press takes them all. Outgrown gear is none of them, or with `gear` all.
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

-- A row of the list to sell holding two to this many stacks draws each after its whole count.
sell.STACKS_DRAWN = 3

-- Those stacks' counts in bag order ("20 + 7": the first is the stack a press of Sell sells),
-- or nil where the row draws its whole count alone.
function sell.stacksDrawn(row)
    local slots = type(row) == "table" and row.slots or nil
    if type(slots) ~= "table" or #slots < 2 or #slots > sell.STACKS_DRAWN then return nil end
    local counts = {}
    for i, slot in ipairs(slots) do counts[i] = tostring(slot.count) end
    return table.concat(counts, " + ")
end

-- How many stacks of each key (stackKey) the worth-more list names, or with `lockedOnly` would
-- name had the player not locked them; a kept item's row is one of them.
function sell.worthKeys(self, bags, lockedOnly)
    local bps, minGain, keys = cutBps(self), (self:VendorWarnMinGain()), {}
    for key, entry in pairs(carriedSellable(nil, bags, lockedOnly, not lockedOnly)) do
        if judgeSale(self, entry.itemId, entry.qty, nil, bps, minGain, entry.link,
            entry.variant, entry.poor) ~= nil then
            keys[key] = entry.stacks
        end
    end
    return keys
end

-- How many stacks the player locked the worth-more list would otherwise name: those of the
-- items the warning would fire for.
function sell.heldWorth(self, bags)
    local n = 0
    for _, stacks in pairs(sell.worthKeys(self, bags, true)) do n = n + stacks end
    return n
end

-- What a stack is, which keeps it off the list at any price: said over the price or the bind that
-- left it out as well.
sell.IDENTITY = { quest = true, tool = true, equipment_set = true, enchanted = true, opens = true }

-- What the list to sell left in the bags (`left`, BBB:VendorSellListCarried's third answer of the
-- reading `bags`) by reason, the largest first: `n` stacks in all and { why, n, names } each. A
-- stack the worth-more tab holds, or counts as locked on its own hover, is that tab's.
function sell.leftOut(self, left, bags)
    local out, byWhy, memo = { n = 0 }, {}, sell.memo(bags)
    if type(left) ~= "table" or #left == 0 then return out end
    table.sort(left, function(a, b) return sell.bagOrder(a.slot, b.slot) end)
    local open, locked = sell.worthKeys(self, bags), sell.worthKeys(self, bags, true)
    for _, entry in ipairs(left) do
        local slot, why = entry.slot, entry.why
        local key = stackKey(slot.id, slotVariant(slot))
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
            local name = slotVariant(slot) and slot.linkName or slot.name or slot.linkName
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

--- What the merchant's list to sell leaves in the bags as they stand, by reason: { n, { why, n,
--- names }, ... }, the largest first. Every carried stack a merchant would buy is on that list, on
--- the worth-more list, a kept row of either, or counted here once.
function BBB:VendorLeftOut(bags)
    if not sell.offered() then return { n = 0 } end
    bags = readingOr(bags)
    local _, _, left = self:VendorSellListCarried(bags)
    return sell.leftOut(self, left, bags)
end

--- The sale's price half, asked at the click over the slot as read live (`live`: `bag`,
--- `slot`, `itemId`, `link`, `count`, `quality`, `bound`, `vendorUnit`): whether `row`'s own
--- rule still holds for it, judged afresh on the count carried, with the auction figure the row
--- showed. Answers true, or false and a diff `{ reason, fields }`: `auction_price_changed` where
--- an own figure moved, came or went and that takes it off the list or off the figure shown (its
--- `auctionUnit` field where it moved from one figure to another), `item_changed` where the
--- stack no longer qualifies otherwise, `revalidation_raised` for a record it cannot read.
function BBB:VendorSellVerdict(row, live)
    if not sell.offered() or type(row) ~= "table" or type(live) ~= "table"
        or sell.RANK[row.rule] == nil then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    local id = tonumber(live.itemId)
    if id == nil or id ~= row.itemId then return false, { reason = "item_changed", fields = {} } end
    local slot = { id = id, bag = live.bag, slot = live.slot, link = live.link, count = live.count,
        quality = tonumber(live.quality), bound = live.bound == true,
        -- That no merchant takes it is the sale's own check to say, which keeps that stack alone.
        noValue = false }
    local memo = sell.memo()
    local ok, rule, _, unit = pcall(sell.judge, self, slot, memo, row.rule)
    if not ok then return false, { reason = "revalidation_raised", fields = {} } end
    if rule ~= nil and unit == row.auctionUnit then return true end
    -- A priced row stops on any other figure than its own; junk, which showed none, only on one
    -- that now says to auction it, or that came with no age to say.
    local byFigure = memo.why == "worth" or memo.why == "unpriced"
    local priced = row.rule == "priced" and (rule ~= nil or byFigure)
    if not priced and not (row.rule == "junk" and byFigure) then
        return false, { reason = "item_changed", fields = {} }
    end
    local sale, fields = memo.sales[sell.key(id, slot.link)], {}
    local now = sale ~= nil and sale.own and sale.unit or nil
    -- A figure that came or went has no pair to draw: the stop's sentence says it.
    if priced and now ~= nil and row.auctionUnit ~= nil and now ~= row.auctionUnit then
        fields[1] = { key = "auctionUnit", was = row.auctionUnit, now = now, kind = "money" }
    end
    return false, { reason = "auction_price_changed", fields = fields }
end

-- How long carried greys wait to raise the panel, for another addon's junk sale to take them first.
sell.JUNK_WAIT = 1

--- Whether the merchant dock has anything to say at this visit: a carried stack the
--- warning would fire for, or (asked later in the visit) a sold stack's warning or a sale
--- the full history could not keep, which the dock must keep showing; and with the list to
--- sell offered, a stack a merchant is the better way out for: one the auction house prices
--- lower, or, with the player's switch on, outgrown bound gear the game offers no sale of. Asked
--- once at the merchant's opening by the dock's show edge; it reads the visit's own bag reading,
--- so it walks no bags there, and it stops at the first stack that qualifies.
--- Greys alone answer false and, where a press of ours can sell them, how many seconds later to ask
--- again with `junk` true: that says yes only while as many are still carried, so a sale another
--- addon makes as the merchant opens never raises the panel.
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
        if judgeSale(self, entry.itemId, entry.qty, nil, bps, minGain, entry.link,
            entry.variant, entry.poor) ~= nil then
            return true
        end
    end
    -- Every list stands in the dock where the list to sell is offered, whichever it opens on.
    if not sell.offered() then return false end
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

--- How many carried stacks wait for the panel's Sell all, for the tab under the merchant's window
--- while the panel is closed (UI/AHDock.lua): 0 with no merchant open or no Sell to press.
function BBB:VendorDockWaiting()
    if visit == nil or not visit.open or not sell.canSell(self) then return 0 end
    return sell.unkeptStacks((self:VendorSellListCarried(currentBags())))
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE VIEW HALF — the History tab, and the merchant's companion dock
-- ════════════════════════════════════════════════════════════════════════════
-- Built here because they show auction values and this is the file the price fence lets
-- read them. Vendor figures are the player's own money and always show.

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

-- One line of `token` in `region`, as the kit's text block caps its lines.
local function lineHeight(region, token)
    local height = tonumber((call(region, "GetLineHeight")))
    if height ~= nil and height > 0 then return height end
    local size = 12
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.font) then
        local ok, descriptor = pcall(theme.font, token)
        if ok and type(descriptor) == "table" and type(descriptor.size) == "number" then
            size = descriptor.size
        end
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
        -- Cleared, not only hidden: a figure left in a hidden block is still a
        -- figure this surface holds.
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
    -- The rule in force, from its own numbers: the player sets the minimum.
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
    -- An empty list to sell: nothing a merchant would buy is carried, or how many stacks it left.
    dockSellEmpty = function()
        return label("VENDOR_DOCK_SELL_EMPTY", "Nothing to sell here.")
    end,
    leftOut = function(n) return BBB.FormatLabel("BAG_SPACE_LEFT_OUT", "%d left out", n) end,
    -- The list to sell with the vendor history off: why it has no Sell press.
    dockSellNoHistory = function()
        return label("VENDOR_DOCK_SELL_NO_HISTORY", "Sell needs the vendor history, which is off.")
    end,
    dockSellNoPrices = function()
        -- Only where a scan of the player's own is what prices this realm, and none was made yet.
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
    -- The two tabs over the dock's lists (Retail and WoW Forever), each with its list's
    -- count: a count, never a figure, and none at zero.
    tabSell = function(count)
        if (count or 0) <= 0 then return label("VENDOR_DOCK_TAB_SELL", "To sell") end
        return BBB.FormatLabel("VENDOR_DOCK_TAB_SELL_COUNT", "To sell (%d)", count)
    end,
    tabWorth = function(count)
        if (count or 0) <= 0 then return label("VENDOR_DOCK_TAB_WORTH", "Worth more") end
        return BBB.FormatLabel("VENDOR_DOCK_TAB_WORTH_COUNT", "Worth more (%d)", count)
    end,
    settingsTip = function()
        local tab = sell.settingsTab() == "sections" and label("UI_SETTINGS_TAB_SECTIONS", "Sections")
            or label("UI_SETTINGS_TAB_GAME", "In game")
        return BBB.FormatLabel("VENDOR_DOCK_SETTINGS_TIP", "Opens Settings: %s", tab)
    end,
    sellPress = function() return label("VENDOR_DOCK_SELL_PRESS", "Sell") end,
    -- The bar's whole line while no row is selected: the title alone, no sentence.
    pickSale = function() return label("VENDOR_DOCK_PICK", "Select an item to sell.") end,
    -- The same, once the game refused the addon's Sell: the player sells by hand.
    pickGuided = function()
        return label("VENDOR_DOCK_PICK_GUIDED", "Right-click a listed item in your bags to sell it.")
    end,
    -- The guided row's try press, greyed after the game refused Sell at this merchant
    -- (saleBar.TRY_REFUSED is the same pair).
    tryRefused = function()
        return label("VENDOR_DOCK_TRY_REFUSED",
            "The game refused Sell here; right-click the item in your bags.")
    end,
    -- Retail and WoW Forever's shorter words for lines the Classic dock keeps as they were.
    worthNone = function()
        return label("VENDOR_DOCK_WORTH_NONE", "Nothing you carry is worth far more at auction.")
    end,
    -- The WoW Forever pieces nothing judged: the Worth more tab's one muted line.
    unpricedVariants = function(count)
        if count == 1 then
            return label("VENDOR_UNPRICED_VARIANTS_ONE", "No price for 1 variant you carry.")
        end
        return BBB.FormatLabel("VENDOR_UNPRICED_VARIANTS", "No price for %d variants you carry.",
            count)
    end,
    seenCell = function() return label("VENDOR_DOCK_SEEN_CELL", "Last seen") end,
    -- A kept row's Vendor cell; the bar's press over a picked row, Bag space's Keep; and its
    -- press over a picked kept row, which takes the item off the kept list and sells nothing.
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

--- Why no auction figure shows, where the player's own scan is not the one source
--- (`BBB:NoFiguresReasonText`), else nil: the surface then names the scan.
function BBB:VendorNoFiguresText()
    if type(self.NoFiguresReasonText) ~= "function" then return nil end
    local ok, text = pcall(self.NoFiguresReasonText, self)
    return ok and type(text) == "string" and text or nil
end

--- One of this file's words for the host: "tabHistory", "tabPlan".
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

-- The time a sale is shown with: the player's clock and its day in the player's language
-- (the Dashboard's month keys, each holding the whole date), so "09-04" is never read as
-- 9 April; the relative age where the client has no date formatter.
local MONTH_DAY = {
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JAN", "Jan %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_FEB", "Feb %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAR", "Mar %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_APR", "Apr %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAY", "May %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUN", "Jun %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUL", "Jul %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_AUG", "Aug %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_SEP", "Sep %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_OCT", "Oct %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_NOV", "Nov %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_DEC", "Dec %s", day) end,
}

local function formatDate(format, at)
    local fn = _G.date
    if not callable(fn) then return nil end
    local ok, text = pcall(fn, format, at)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

local function whenText(self, at)
    -- The kit's stamp where the window's kit loaded: the time alone for a sale today, the
    -- day and time for another day, the day and year for another year.
    if callable(UI.WhenText) then
        local ok, text = pcall(UI.WhenText, at, serverNow(self))
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    local month = tonumber(formatDate("%m", at))
    -- The kit's day and clock where the window's kit loaded (UI/Widgets.lua): no leading
    -- zero, and the clock the player chose; the plain forms otherwise.
    local kit = callable(UI.DayText) and callable(UI.ClockText)
    local day = kit and UI.DayText(at) or formatDate("%d", at)
    local clock = kit and UI.ClockText(at) or formatDate("%H:%M", at)
    local render = month and MONTH_DAY[month]
    if render and day and clock then
        return render(day) .. " " .. clock
    end
    if callable(self.ScanAgeText) then
        local ok, text = pcall(self.ScanAgeText, self, at)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

-- The source-and-age words for the figures on screen, through Warehouse.lua's shared
-- `BBB:FigureAgeSummary` (`bare` as its own); no words where it is absent.
local function ageSummary(self, figures, bare)
    if not callable(self.FigureAgeSummary) then return nil, false, true end
    return self:FigureAgeSummary(figures, bare)
end

-- Whether one figure's age counts seconds (a WoW Forever figure).
local function figureTicks(self, quote, basis)
    if not callable(self.PriceAgeText) or type(quote) ~= "table" then return false end
    local ok, _, tick = pcall(self.PriceAgeText, self, quote,
        basis == "market" and "market" or nil)
    return ok and tick == true
end

-- A counting age re-said once a second while its surface shows, through Warehouse.lua's
-- shared `BBB.TickFigureAges`.
local function tickAges(frame, paint)
    if not callable(BBB.TickFigureAges) then return false end
    return BBB.TickFigureAges(frame, paint)
end

-- Hook a frame's script where the client can, and set it where it cannot.
local function hook(frame, script, fn)
    if type(frame) ~= "table" then return end
    if callable(frame.HookScript) then
        pcall(frame.HookScript, frame, script, fn)
    else
        call(frame, "SetScript", script, fn)
    end
end

-- The clear press's second press: not within a double-click of the first, and not
-- long after it (then it arms again instead).
local CLEAR_CONFIRM_MIN_SECONDS = 0.4
local CLEAR_CONFIRM_MAX_SECONDS = 10

-- The clear press is as wide as its words ask, between these.
local CLEAR_MIN_WIDTH = 150
local CLEAR_MAX_WIDTH = 300
local CLEAR_PAD = 12

-- A button caption that carries a count: the locale key first (it makes the caption
-- region), then the counted words through the button's own SetText; sized to the words.
local function countedCaption(button, key, fallback, text)
    if type(button) ~= "table" then return end
    call(button, "SetKey", key, fallback)
    if type(text) == "string" then
        call(button, "SetText", text)
        if type(button._ownCaption) == "table" then call(button._ownCaption, "SetText", text) end
    end
    local region = button.caption
    local need = (callable(UI.TextWidth) and region ~= nil) and UI.TextWidth(region, 0) or 0
    local width = math.max(CLEAR_MIN_WIDTH, math.min(CLEAR_MAX_WIDTH,
        math.ceil(need + 2 * CLEAR_PAD)))
    call(button, "SetWidth", width)
    if region ~= nil then call(region, "SetWidth", width - 4) end
end

-- The client's frame clock, or nil where it has none.
local function frameNow()
    if not callable(_G.GetTime) then return nil end
    local ok, value = pcall(_G.GetTime)
    if ok and type(value) == "number" and value == value then return value end
    return nil
end

-- ── The History list ────────────────────────────────────────────────────────

-- Words first and figures last, so a left-aligned name never sits against an amount.
-- The widest date this client prints with its clock, measured in the language on screen
-- rather than typed, so 1.4x text does not cut it: the kit's stamp (every month, a
-- two-digit day, the player's clock) where the window's kit loaded and the list hands its
-- measure over; day 28 at 23:59 of every month otherwise.
local function widestWhen(measure)
    if callable(UI.WidestStamp) and callable(measure) then
        local ok, width, text = pcall(UI.WidestStamp, measure)
        if ok and type(width) == "number" and width > 0 and type(text) == "string" then
            return text
        end
    end
    local widest = ""
    for month = 1, #MONTH_DAY do
        local text = MONTH_DAY[month]("28") .. " 23:59"
        if #text > #widest then widest = text end
    end
    return widest ~= "" and widest or "Sep 28 23:59"
end

-- The rows the history list last filled from, and the widest name their item cells draw
-- (the client's for the id, else the sale's own): the Item column's `want`, so the names
-- keep their room from the decoration (UI/List.lua).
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
    return callable(UI.ItemName) and UI.ItemName(row.itemId) or row.name
end
local function merchantName(row) return row.merchantName end
local function widestSold(measure) return widestOf(measure, soldName) end
local function widestMerchant(measure) return widestOf(measure, merchantName) end

local HISTORY_COLUMNS = {
    { key = "when", titleKey = "VENDOR_COL_WHEN", titleFallback = "When", width = 76,
        sample = widestWhen, cell = "text", sortable = true },
    -- The item gives the date its room (its icon and hover name it).
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 88, sortable = true,
        want = widestSold },
    -- The merchant drops first as the window narrows; the bought-back note outlives it. He takes
    -- the room his name needs: a fixed width cost the column in a language with wider captions.
    { key = "merchant", titleKey = "VENDOR_COL_MERCHANT", titleFallback = "Merchant",
        width = 64, sample = widestMerchant, maxWidth = 136, cell = "text", priority = 3,
        dropOrder = 1 },
    { key = "note", titleKey = "VENDOR_COL_NOTE", titleFallback = "Note", width = 64,
        sample = function() return label("VENDOR_BOUGHT_BACK", "Bought back") end,
        maxWidth = 120, cell = "text", priority = 4, dropOrder = 2 },
    -- As wide as its caption: "Menge" is wider than any count under it.
    { key = "qty", titleId = "QTY", width = 36, sample = "1000", cell = "num", justify = "RIGHT",
        sortable = true },
    { key = "sold", titleKey = "VENDOR_COL_SOLD", titleFallback = "Sold for", cell = "money",
        sortable = true },
    { key = "auction", titleKey = "VENDOR_COL_AUCTION", titleFallback = "Auction now",
        cell = "money", priority = 2, sortable = true },
}

-- The same columns where no price source can ever open on this realm (plain Classic
-- Era): an Auction now column that could never fill is not drawn.
local HISTORY_COLUMNS_UNPRICED = {}
for _, column in ipairs(HISTORY_COLUMNS) do
    if column.key ~= "auction" then
        HISTORY_COLUMNS_UNPRICED[#HISTORY_COLUMNS_UNPRICED + 1] = column
    end
end

-- Whether this realm has no price source at all, asked only once the client names its
-- region (an unresolved identity is not a realm without prices). An own-sweep market
-- (LocalSweepOnlyMarket) has no pool, but the player's scan prices it.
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
    function provider:idIsStable() return true end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        local cache = self.cache
        if cells.when then cells.when:SetUntrusted(cache:Get(id, "when")) end
        if cells.item then cells.item:SetItem(record.itemId) end
        if cells.qty then cells.qty:SetNumber(cache:Get(id, "qty")) end
        if cells.sold then cells.sold:SetCopper(record.totalCopper) end
        if cells.auction then cells.auction:SetCopper(record.auction) end
        if cells.merchant then cells.merchant:SetUntrusted(cache:Get(id, "merchant")) end
        if cells.note then cells.note:SetUntrusted(cache:Get(id, "note")) end
    end
    -- Every column sorts by the sale's own field, any column without one by the item's
    -- name; none of them by a cached string.
    local sortField = { when = "at", qty = "qty", sold = "totalCopper", auction = "auction" }
    local function rowField(i, field) return provider.rows[i][field] end
    local function sortValue(i, key) return rowField(i, sortField[key] or "name") end
    function provider:sort(key, dir)
        return self.cache:SortIndex(self.index, key, dir ~= "desc", sortValue)
    end
    -- Search narrows the player's OWN sales by name and merchant: it never looks an
    -- item up anywhere else.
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

-- The history rows in a range, each valued NOW (never a saved price): the auction
-- value of what was sold, or nil where no source prices it. One quote per item.
local function valuedRows(self, since)
    local rows = self:VendorHistoryRows({ since = since })
    local quotes, byItem, priced, unpriced = {}, {}, 0, 0
    for _, row in ipairs(rows) do
        row.whenText = whenText(self, row.at)
        row.merchantText = row.merchant and BBB.SafeEcho(row.merchant, 48) or nil
        -- "Name (Zone)" as captured: the list's cell carries the name alone.
        row.merchantName = row.merchantText
            and (row.merchantText:match("^(.-) %([^()]*%)$") or row.merchantText) or nil
        if row.boughtBack then
            row.noteText = TEXT.boughtBack()
        elseif row.bound then
            row.noteText = TEXT.bound()
        end
        if row.name then row.name = BBB.SafeEcho(row.name, 64) end
        if not row.bound then
            local cached = byItem[row.itemId]
            if cached == nil then
                local _, unit, basis, quote = auctionValue(self, row.itemId, 1)
                cached = { itemId = row.itemId, unit = unit, basis = basis, quote = quote }
                byItem[row.itemId] = cached
                if unit ~= nil then quotes[#quotes + 1] = cached end
            end
            if cached.unit ~= nil then
                row.auction = cached.unit * row.qty
                row.auctionUnit = cached.unit
                row.quote = cached.quote
                row.basis = cached.basis
                priced = priced + 1
            else
                unpriced = unpriced + 1
            end
        end
    end
    return rows, quotes, priced, unpriced
end

--- Build the History tab into `parent` (the Vendor section's body, Logistics.lua).
--- Answers the pane, whose `Refresh()` repaints it from the store. `opts.tabRow` is
--- where its search box sits.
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

    -- The host hears a change its title row counts — a range chosen, sales cleared —
    -- and repaints the section, which reads this pane's MetaText again.
    local function tellHost()
        if callable(opts.onChange) then pcall(opts.onChange) end
    end

    -- The title row's count: the range's sales, and under a search the ones it lists of
    -- them, as the Ledger's head counts a search.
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

    -- The range chips: one segmented control (UI.ChipGroup), parented to the pane and
    -- placed by `SetLoneTab`: in the section's tab row while History is the only tab,
    -- else on a row of their own under the tabs.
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

    -- Where the chips sit: on the section's tab row, so they and the table under them
    -- keep one place whether or not a task list stands beside History. `lone` is the
    -- host's word that History is the only tab: the row is free on its left and the
    -- chips take it. Beside a second tab they follow the tabs, a group's gap after them,
    -- while the row holds tabs, chips and the search box; where it cannot, they take a
    -- row of their own under the tabs.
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
    -- The row's room moves with the window: the chips are placed again for it.
    hook(opts.tabRow, "OnSizeChanged", function()
        if pane._lone ~= nil then pane:SetLoneTab(pane._lone) end
    end)

    -- The source line: the one reading every Auction now figure came from, or each
    -- source's oldest, on screen above the figures it qualifies; two lines at most. Its
    -- first line is kept while it says nothing, so the table under it never moves.
    pane.source = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.low" })
    if pane.source ~= nil then
        local measure = pane.source.ContentHeight
        -- Held at one line of its face, as tall as one line it says, not the taller leading.
        function pane.source.ContentHeight(block)
            local h = measure(block)
            local _, size = call(block.text, "GetFont")
            local line = tonumber(size) or lineHeight(block.text, "small")
            return h > line and h or line
        end
    end
    pane:Add(pane.source, { measure = true })

    pane.list = UI.List(host, {
        -- The box's hint is the kit's own (UI.SearchBox): the shared sentence where it
        -- fits, one word with the sentence on its hover where it does not.
        search = opts.tabRow ~= nil, searchParent = opts.tabRow, searchWidth = 160,
        searchPoint = opts.tabRow and { "RIGHT", opts.tabRow, "RIGHT", 0, 0 } or nil,
        -- A search that matched no sale says so and offers Clear search: "Nothing sold
        -- yet" over a history the search hid was untrue.
        noMatchState = true, stateFill = true,
        -- A history with sales outside the range is not "nothing sold yet": the empty
        -- list says which of the two it is (`pane.rangeEmpty`, set by the repaint).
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
        -- The history reads newest first, which is the order the arrow marks.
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
    -- The totals follow the search as it narrows the list, and so does the title row's count
    -- it stands under: the host is told a turn later, once the list has recorded the search
    -- (its repaint hands the list's own search back to this provider). Only a new search on
    -- the tab on screen tells it: the host's repaint reads prices.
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

    -- The totals as figures under their columns (Sold for, Auction now; full gold, silver
    -- and copper), with the count and the bought-back sales they leave out on the left.
    -- On a card of its own: the table's foot band, raised off the well above it.
    local totals = UI.Frame(host, { height = rowHeight, material = "card" })
    pane.totals = totals
    totals.sold = UI.MoneyText(totals, { mode = "table", justify = "RIGHT", width = 80 })
    totals.auction = UI.MoneyText(totals, { mode = "table", justify = "RIGHT", width = 80 })
    -- Two lines where the figures leave the words too little room (a longer language,
    -- larger text); the row grows with them and the figures stay centred beside them.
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

    -- Each figure under its own column, at the list's resolved x and width (a column
    -- the narrowing window dropped takes its figure with it, cleared), and the words
    -- on the left stopping short of the first figure. Run after every repaint and
    -- every resize of the list, which is when the columns move.
    local function columnOf(key)
        for _, column in ipairs(pane.list and pane.list._columns or {}) do
            if column.key == key then return column end
        end
        return nil
    end
    function pane:PlaceTotals()
        local first = nil
        -- Spelled as the list above spells its money columns (`MoneyTight`).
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
    -- The list is sized through its own seam by the stack's fill slot (UI/List.lua
    -- `SetListSize`), which lays its columns out: the figures follow on the same call.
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

    -- The selected sale, in a sentence with its own figures' source and age, on a card of
    -- its own whose words start at the totals band's inset. Shown only while it says one.
    local inset, pad = UI.LIST_LEFT_GUTTER or 8, themeSpace("md", 8)
    local card = UI.Frame(host, { material = "card" })
    pane.detailCard = card
    pane.detail = UI.TextBlock(card or host, { maxLines = 3, font = "small", color = "text.mid",
        point = card and { { "TOPLEFT", card, "TOPLEFT", inset, -pad },
            { "TOPRIGHT", card, "TOPRIGHT", -inset, -pad } } or nil })
    -- The fold's reading of the sentence (`sell.figureLine`), in the sentence's own face.
    pane.detailProbe = UI.Label(card or host, { font = "small", wrap = true, maxLines = 8,
        width = 1 })
    call(pane.detailProbe, "Hide")
    if card ~= nil then
        function card.ContentHeight()
            local h = pane.detail and pane.detail:ContentHeight() or 0
            if h <= 0 then return 0 end
            return h + 2 * pad
        end
        -- The stack tells a measured child its width before it measures it: the
        -- sentence folds at the card's inside, and is said again where a figure falls.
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

    -- A full history's sentence: how many sales it could not keep, and what to do. Its
    -- own block above the foot, where it has two lines' room.
    pane.full = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    pane:Add(pane.full, { measure = true, gap = "md" })

    -- The foot: how much of the store is used, and the clear press. It clears what the
    -- range does not show (older than 24 hours, 7 or 30 days; all under Everything),
    -- naming scope and count. It rests as a secondary press and steps to the danger kind
    -- while armed, since the next press deletes history.
    local paintClear
    local pressHeight = themeRow("bar", 24)
    local foot = UI.Frame(host, { height = pressHeight })
    pane.foot = foot
    pane.clear = UI.Button(foot, {
        kind = "secondary", width = CLEAR_MIN_WIDTH, height = pressHeight,
        tooltipKey = "VENDOR_CLEAR_TIP", tooltipFallback = TEXT.clearTip(),
        point = { "RIGHT", foot, "RIGHT", 0, 0 },
        onClick = function()
            -- Two presses: the first arms, the second clears; anything else stands it
            -- down. The second counts only after "Press again" has shown a moment and not
            -- for long: a double-click is one intent, a late press a new first press.
            local scope = pane.clearScope
            if scope == nil then return end
            local now = frameNow()
            local armedAt = pane.clearArmed and pane.clearArmedAt or nil
            local age = (armedAt and now) and (now - armedAt) or nil
            -- Every press counts the scope's sales afresh: the press clears exactly
            -- the sales its caption counted, or it clears nothing.
            local count = owner:VendorHistoryClearCount(scope.before)
            if count == 0 then
                pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
                paintClear()
            elseif pane.clearArmed and age ~= nil and age < CLEAR_CONFIRM_MIN_SECONDS then
                return
            elseif pane.clearArmed and count == pane.clearArmedCount and (age == nil
                or age <= CLEAR_CONFIRM_MAX_SECONDS) then
                pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
                -- The rows are renumbered, so the selection is let go rather than
                -- followed to whichever sale takes its place.
                pane.selected = nil
                local store = historyStore(false)
                local wasFull = store ~= nil and (whole(store.refused, 0, 2 ^ 31) or 0) > 0
                local _, removed = owner:VendorHistoryClear(scope.before)
                pane.cleared = { count = tonumber(removed) or count, wasFull = wasFull }
                pane:Refresh()
                tellHost()
            else
                -- The first press, a press long after the arming, or a count that
                -- moved since the arming (the new count is said, and a further press
                -- is needed): armed with the count on screen.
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
    -- The stack's own gap: a wider one takes a whole row from the list at the default window.
    -- With no count to say and nothing to clear, the foot takes no room.
    function foot.ContentHeight()
        if pane.keptText == nil and call(pane.clear, "IsShown") ~= true then return 0 end
        return pressHeight
    end
    pane:Add(foot, { measure = true })

    -- The press's words, from the store as it stands and the range on screen: its
    -- scope and its count. Hidden where it has nothing to clear.
    paintClear = function()
        local clear = pane.clear
        if clear == nil then return end
        -- Every paint is a disarmed press: the armed look goes with the arming.
        call(clear, "SetKind", "secondary")
        local before = pane.since
        -- The store's own row count: the summary would read every sale's name to
        -- say the same number.
        local held = owner:VendorHistoryClearCount(nil)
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

    -- The clear press, stood down: an armed clear that outlived the moment it was
    -- pressed in would wipe the history on one stray press later.
    local function disarmClear()
        if not pane.clearArmed then return end
        pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
        paintClear()
    end
    pane.DisarmClear = disarmClear

    -- The range whose clear frees room in a full history when the one on screen cannot:
    -- the longest that leaves a sale out (so the clear takes the fewest), else All.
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

    -- The source line: the one reading every figure came from, or each source's
    -- oldest figure; or why the column is empty. Answers whether its age counts.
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
        -- Shown while empty too: it keeps its line (its ContentHeight above).
        call(pane.source, "Show")
        return ticking
    end

    -- Say the lines that carry an age again, from the figures already read: the tick's
    -- repaint. A source that has closed since (the kill switch) is caught here too —
    -- then the whole tab repaints, and the figures go.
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

    -- The selected sale's sentence at the card's width: a figure the fold would cut starts
    -- the next line, with the bracket before it (`sell.figureLine`, the dock's rule).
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

    --- Paint the selected sale's sentence. Answers whether its age counts.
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
        -- Each figure goes in as a mark, so the sentence is kept as its words and figures.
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
        -- The band: the sales that stand among the ones listed now (the range's, or
        -- those a search left), so a search's figures are its own. A sale bought back
        -- is listed, marked, and counted nowhere.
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
        -- The totals row: the figures under their columns, and on its left what they
        -- count. A switched-off history and an empty range say so there instead, and
        -- carry no figure.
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
                -- An Auction now total over some of the sales says over how many.
                if standingPriced < standing then
                    words = BBB.FormatLabel("VENDOR_TOTALS_JOIN", "%s · %s", words,
                        BBB.FormatLabel("VENDOR_TOTALS_PRICED", "%d of %d priced",
                            standingPriced, standing))
                end
            end
        end
        -- Name the listed sales the totals leave out, so "8 sales" over "7 sales"
        -- explains itself.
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

    -- The retraction's repaint, one closure for the pane's life.
    local function refreshPane() pane:Refresh() end

    --- Repaint from the store: the range's sales, valued now.
    function pane:Refresh()
        pane.built = true
        pane.dirty = nil
        -- A repaint stands an armed clear down; the foot below says its words again.
        pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = nil, nil, nil
        local since = nil
        local now = serverNow(owner)
        for _, range in ipairs(RANGES) do
            if range.id == pane.range and range.seconds and now then since = now - range.seconds end
        end
        -- The range's cutoff as the list below applies it: the clear press forgets
        -- exactly the sales older than it, which the list does not show.
        pane.since = since
        local rows, quotes, priced = valuedRows(owner, since)
        pane.rows, pane.quotes = rows, quotes
        -- "No auction prices are open" only when that is the reason, asked about an
        -- item the tab already lists.
        pane.closed = #rows > 0 and priced == 0 and callable(owner.ItemPriceQuote)
            and owner:ItemPriceQuote(rows[1].itemId) == nil
        -- The sales the merchant's buyback list still holds, for the Buyback pointer:
        -- read off the list itself, so a sale that scrolled off it is never pointed at.
        pane.inBuyback = owner:VendorBuybackRows()
        local selectedIndex = pane.selected and pane.selected.index or nil
        pane.selected = nil
        -- Read by the list's empty state as it paints, so set before it is handed rows.
        pane.rangeEmpty = #rows == 0 and owner:VendorHistorySummary().held > 0
        pane.provider.columns = noPricePool(owner) and HISTORY_COLUMNS_UNPRICED
            or HISTORY_COLUMNS
        -- The search the list re-issues here is not the player's: it tells the host nothing.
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
        -- The foot: how much of what the character keeps this range leaves out. Where it
        -- leaves nothing out, the header's count is the whole store and the foot says none.
        local summary = owner:VendorHistorySummary()
        local held = tonumber(summary.held) or 0
        local older = math.max(0, held - #rows)
        local kept = nil
        if older > 0 then
            kept = BBB.FormatLabel("VENDOR_KEPT_OLDER",
                "%d sales kept on this character, %d of them older than this range.",
                held, older)
        end
        pane.keptText = kept
        local full = nil
        local refused = tonumber(summary.refused) or 0
        -- Where this range already shows every sale kept, the press below has nothing to
        -- clear, so the sentence names the range that does.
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
            -- The press's own outcome, said until the player moves on.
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
        -- A tab whose ages tick moves them itself: an open-ended source then has nothing
        -- for the retraction's coarse repaint to do.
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

    --- The count the section's title row shows while this tab is up.
    function pane:MetaText()
        pane.metaSaid = headWords()
        return pane.metaSaid
    end

    function pane:SearchBox() return pane.list and pane.list.search or nil end

    -- A sale landing while the tab shows repaints it; one landing while it does not
    -- marks it, and it catches up when it shows.
    -- A clear's own outcome line goes with the next change to the history.
    listen(function()
        pane.cleared = nil
        local ok, shown = pcall(pane.IsVisible, pane)
        if ok and shown then pane:Refresh() else pane.dirty = true end
    end)
    -- Every show re-reads: the retraction stands down while the tab is hidden, so a window
    -- that ended or opened (or a kill switch thrown) meanwhile must be picked up.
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
-- UI/AHDock.lua mounts this beside the merchant window when `BBB:VendorDockShouldShow`
-- answers true: this visit's sales, the warning for anything sold worth far more at
-- auction (with the Buyback pointer), and the carried stacks the warning fires for, or on
-- Retail and WoW Forever by default the list to sell (`BBB:VendorSellListCarried`).

-- The item with its count ("Linen Cloth ×40"), then the whole stack's Vendor and Auction
-- figures. The figures are the stack's, and a total without its count reads as a unit
-- price, so a name too long for its cell gives way to an ellipsis before the count
-- ("Elixir of Sup... ×20"), fitted in the face on screen; only a cell narrower than the
-- count alone, the list's last resort, could cut the count.
-- THE VENDOR RULE: the item's floor is a ten-letter name with the widest count listed;
-- the vendor's figure gives way only where the dock cannot hold that floor beside both
-- figures, and a longer name is cut to the room that leaves. The count is the whole count:
-- a row's stacks ("(20 + 7)") never cost a column or a letter of its name, and where its whole
-- words do not fit the row draws what it would with its stacks merged (provider:countFor).
local WORTH_SAMPLE = "Copper Ore"
local ELLIPSIS = "..."

-- The probe's words while one is measured (List.lua's measure pattern: one resolver
-- reading a file-level slot, so a measure builds no closure).
local fitting = ""
local function fittingText() return fitting end

-- `lead`, then the longest start of `text` of at least `least` characters that fits `room`
-- cut to the ellipsis with `after` behind it, cut between characters; nil where none fits.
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

-- The longest start of `name` that fits `room` cut to the ellipsis with `count` (the
-- count's own words, " ×20") after it; the count's words alone where no start of the name
-- fits.
local function fitWords(provider, name, count, room)
    return cutWords(provider, "", name, count, 1, room) or count:match("^%s*(.-)$")
end

-- A WoW Forever version's row keeps at least this many characters of its item's name.
local VERSION_LEAST = 4

-- The first `n` characters of `base`.
local function baseStart(base, n)
    local chars, i = 0, 0
    while i < #base and chars < n do
        i = i + 1
        local nextByte = base:byte(i + 1)
        if nextByte == nil or nextByte < 0x80 or nextByte > 0xBF then chars = chars + 1 end
    end
    return (base:sub(1, i):gsub("%s+$", ""))
end

-- What a dock row's Auction cell draws: "kept" (a kept Worth more row says Kept in the money
-- column that list never gives up), "bound" (Bound gear no auction can take says so in the
-- one word its row does not show), "seen" (a row named on its variant's last sighting says so in
-- words, never as a figure of the piece), "blank" (a junk row makes no auction claim, nor a kept
-- row of the list to sell, whose Vendor cell says Kept), else
-- "figure" and its copper: the stack after the house's cut, the figure both lists weigh against
-- the vendor's (the Classic dock's rows carry none, and draw the quote's own). A Worth more row
-- has no `rule`.
local function auctionDrawn(record)
    if record.kept == true then return record.rule == nil and "kept" or "blank" end
    if record.rule == "bound" then return "bound" end
    if record.seenUnit ~= nil then return "seen" end
    if record.auctionTotal == nil and record.rule == "junk" then return "blank" end
    return "figure", record.auctionNet or record.auctionTotal
end

local function makeWorthProvider(host)
    local provider = { rows = {}, index = {}, names = {}, counts = {}, tails = {}, least = {},
        fits = {}, stacked = {}, plain = {}, bare = {} }
    provider.probe = UI.Label(host, { font = "body" })
    call(provider.probe, "Hide")
    -- A list holding a WoW Forever version also floors the item at that row's words: the
    -- start of its item, the ellipsis, the version's words whole and the count.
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
        sample = floorSample }
    local vendorColumn = { key = "vendor", titleKey = "VENDOR_COL_VENDOR_PAYS",
        titleFallback = "Vendor", cell = "money" }
    -- The Auction heading's hover on Retail and WoW Forever: both lists' figure is the stack
    -- after the house's cut.
    local auctionColumn = { key = "auction", titleKey = "VENDOR_COL_AUCTION_DOCK",
        titleFallback = "Auction", cell = "money", hint = sell.offered() and TEXT.auctionCut or nil }
    local worthVendor = { key = "vendor", titleKey = "VENDOR_COL_VENDOR_PAYS",
        titleFallback = "Vendor", cell = "money", dropOrder = 1 }
    provider.worthColumns = { itemColumn, worthVendor, auctionColumn }
    -- The list to sell keeps the Vendor figure, what the sale brings: the Auction one gives
    -- way first, and is not drawn where no row listed carries one. Where it stands it is the
    -- stack after the house's cut, the figure the list's rule weighs against the vendor's.
    -- Its own item column: each list holds its own measures (provider:Fit).
    local sellItem = { key = "item", titleId = "ITEM", cell = "item", flex = true,
        sample = floorSample }
    local sellAuction = { key = "auction", titleKey = "VENDOR_COL_AUCTION_DOCK",
        titleFallback = "Auction", cell = "money", dropOrder = 1, hint = TEXT.auctionCut }
    provider.sellColumns = { sellItem, vendorColumn, sellAuction }
    provider.junkColumns = { sellItem, vendorColumn }
    provider.columns = provider.worthColumns
    provider.cache = UI.RowCache(provider.columns)
    -- The widest figure a cell draws over the rows listed (`drawn` answers as auctionDrawn).
    local function mostDrawn(drawn)
        local most = nil
        for _, row in ipairs(provider.rows) do
            local kind, copper = drawn(row)
            copper = kind == "figure" and tonumber(copper) or nil
            if copper ~= nil and (most == nil or copper > most) then most = copper end
        end
        return most
    end
    -- A kept row of the list to sell draws its word in its Vendor cell; a kept Worth more
    -- row draws nothing there.
    local function vendorDrawn(row)
        if row.kept == true then return row.rule ~= nil and "kept" or "blank" end
        return "figure", row.vendorTotal
    end
    local function vendorMost() return mostDrawn(vendorDrawn) end
    local function auctionMost() return mostDrawn(auctionDrawn) end
    -- The word a Vendor cell draws in a figure's place, where a row listed draws it, or nil.
    local function vendorWords()
        for _, row in ipairs(provider.rows) do
            if vendorDrawn(row) == "kept" then return TEXT.kept() end
        end
        return nil
    end
    -- The widest word an Auction cell draws in a figure's place, or nil.
    local function auctionWords(measure)
        local widest, most = nil, 0
        for _, row in ipairs(provider.rows) do
            local kind = auctionDrawn(row)
            local text = (kind == "bound" and TEXT.bound()) or (kind == "seen" and TEXT.seenCell())
                or (kind == "kept" and TEXT.kept()) or nil
            local width = text ~= nil and measure(text) or 0
            if width > most then widest, most = text, width end
        end
        return widest
    end
    -- Each list's columns and the slot its measures are held in.
    local fitted = {
        sell = { held = "sellHeld", item = sellItem, vendor = vendorColumn, auction = sellAuction },
        worth = { held = "worthHeld", item = itemColumn, vendor = worthVendor,
            auction = auctionColumn },
    }
    -- BOTH LISTS' MONEY COLUMNS TAKE THEIR OWN FIGURES' ROOM (Retail and WoW Forever), not the
    -- worst case of any amount, so the Auction figure that says why a row is listed stands
    -- wherever the item's floor leaves it room, and the names keep the room the figures do
    -- not use. A word a cell draws in a figure's place (Bound, Last seen, Kept) is measured
    -- beside the figures, and the coins at their named size, the size the client draws them at
    -- in a table. Every measure holds for the showing named `key` (the visit): a sale that
    -- shrinks a count or a figure moves no column. `list` is "sell" or "worth"; a nil `key`:
    -- neither, as on the Classic dock.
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
    -- What either list holds is measured afresh: a text scale, or the next showing. Answers
    -- whether anything was held.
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
    -- A row's key: the list to sell's stable string id, else its place (the worth-more list).
    function provider:keyAt(i)
        local row = self.rows[i]
        return row ~= nil and row.id or i
    end
    function provider:count() return #self.index end
    function provider:idFor(i) return self:keyAt(self.index[i]) end
    function provider:idIsStable() return true end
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
    -- The words after a row's name in `room`: its whole count and its stacks ("×27 (20 + 7)")
    -- where the row's whole words fit, else its whole count alone, as the row draws with its
    -- stacks merged: the stacks never cost the name a letter. Held per row with the room's fits.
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
    -- A version row cut to `room`, `t` of its words kept: its item's start (at least
    -- VERSION_LEAST characters), the ellipsis, those words whole and the count; nil where
    -- that does not fit.
    function provider:versionCut(key, t, room)
        return cutWords(self, "", self.names[key],
            " " .. self.tails[key][t] .. self:countFor(key, room), VERSION_LEAST, room)
    end

    -- A version row's words in `room`: the version's words whole, else as few as still tell
    -- it from the other rows of its item (`least`), else the last resort: the item's start
    -- (down to one character), then the start of those words cut where they meet the count.
    function provider:versionWords(key, room)
        local cuts, tails = self:versionCuts(key, room), self.tails[key]
        for k = 1, #cuts do
            if cuts[k] and (k > #tails or k <= #tails - self.least[key] + 1) then
                return cuts[k]
            end
        end
        return nil
    end
    -- Every cut of a version row in `room`, false where one does not fit, in the order they
    -- are given up: fewer of its words with more of its item's name, then the last resorts.
    function provider:versionCuts(key, room)
        local tails, out = self.tails[key], {}
        for t = #tails, 1, -1 do out[#out + 1] = self:versionCut(key, t, room) or false end
        for n = VERSION_LEAST, 1, -1 do
            out[#out + 1] = cutWords(self, baseStart(self.names[key], n) .. ELLIPSIS .. " ",
                tails[self.least[key]], self:countFor(key, room), 1, room) or false
        end
        return out
    end
    -- The version rows at `group`, which draw the same words, widened until they read apart
    -- from each other and from every other row: the same cut for each where one does it, else
    -- each in turn its first cut no other row draws. Where the cell holds none they stay.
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
    -- Every row's words in `room`, for a list holding a version: where a version row draws
    -- the words of another row, the version rows drawing them take words of their own.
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
    -- The words of the row at `position` for an item cell whose name has `room`: whole where
    -- they fit, else cut. Kept per row until the room or the rows change.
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
    -- A scale change re-lays the list without binding it again: the words are fitted
    -- afresh in the new face at the next bind.
    function provider:Refit() self.fitRoom = nil end
    -- The coins held compact where their spaces would cut a row's words: the shown columns,
    -- the item's at the widest row's words, spaced, past the list's width (the Market's rule).
    function provider:HoldWords()
        local list = self.list
        if list == nil or not callable(list.HoldMoneyTight) then return end
        local widest, most = nil, -1
        for i = 1, #self.index do
            local words = self.cache:Get(i, "item")
            local width = type(words) == "string" and self.probe and self:measure(words) or -1
            if width > most then widest, most = words, width end
        end
        -- Each list's widest words hold for the showing with its other measures.
        local held = self.sellHeld
        if self.columns == self.worthColumns then held = self.worthHeld end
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
            -- The cell draws the client's name; the name and count go over it through
            -- the cell's own label. A listed item is cached (its vendor price is item
            -- data), so the cell has no load pending that would redraw the bare name.
            -- Cleared first: the cell writes its name past the label's latch, so the
            -- label may still hold these words while the screen holds the bare name.
            local words = self.cache:Get(position, "item")
            -- The name in its quality's colour, on the two clients whose rows carry it.
            item:SetItem(record.itemId, record.quality, words)
            -- A version row's hover is that version's own tooltip, which says whose price
            -- its Auction figure is; a bound row's is its piece's, item level and all.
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
            -- A kept row: its name and icon muted. Set on every bind: rows are pooled.
            call(item, "SetMuted", record.kept == true)
        end
        -- A kept row says so in the money column its list never gives way, in the muted ink:
        -- the list to sell's Vendor cell, Worth more's Auction cell. Every cell is set on every
        -- bind: pooled rows move between the two lists.
        if cells.vendor then
            local vendorWord = vendorDrawn(record)
            call(cells.vendor, "SetInk", vendorWord == "kept" and "text.low" or "text.hi")
            if vendorWord == "kept" then
                cells.vendor:SetResolver(TEXT.kept)
            elseif vendorWord == "blank" then
                cells.vendor:Clear()
            else
                cells.vendor:SetCopper(record.vendorTotal)
            end
        end
        -- A WoW Forever version the delivery holds no figure for is judged by its item's,
        -- the other variants' price: drawn in the muted ink, never as its own.
        local quote = record.quote
        call(cells.auction, "SetInk", (record.variant ~= nil and type(quote) == "table"
            and quote.variantExact ~= true) and "text.low" or "text.hi")
        -- A last sighting's hover, the variant's own tooltip, gives that min buyout and age.
        local drawn, copper = auctionDrawn(record)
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
    function provider:sort() return false end
    function provider:setFilter() return true end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        self.names, self.counts, self.tails, self.least, self.fitRoom = {}, {}, {}, {}, nil
        self.stacked, self.plain, self.bare = {}, {}, {}
        self.versioned = false
        for i, row in ipairs(self.rows) do
            local name = row.name and BBB.SafeEcho(row.name, 64)
                or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", row.itemId)
            local stacks = sell.stacksDrawn(row)
            local plain = BBB.FormatLabel("VENDOR_DOCK_ITEM_COUNT", "%s ×%d", name, row.qty)
            local words = stacks ~= nil
                and BBB.FormatLabel("VENDOR_DOCK_ITEM_STACKS", "%s ×%d (%s)", name, row.qty,
                    stacks)
                or plain
            memo(self.cache, i, "item", words)
            -- The count's own words are what follows the name; a phrase that does not
            -- open on the name is never cut. A row of a few stacks keeps its whole count's
            -- words beside them, which it draws where its stacks give way.
            if type(plain) == "string" and plain:sub(1, #name) == name and #plain > #name then
                local key = self:keyAt(i)
                self.names[key], self.counts[key] = name, plain:sub(#name + 1)
                if words ~= plain and type(words) == "string" and words:sub(1, #name) == name then
                    self.stacked[key], self.plain[key] = words:sub(#name + 1), plain
                end
                -- A WoW Forever version's own words ("of the Bear") are what tells two
                -- rows of one item apart: a cut keeps them and takes from the item's name.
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
        -- How few of a version's words still tell it from every other version of its item.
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

-- One item the player carries in `bags` (the paint's reading), or nil: what the dock asks
-- the price surface about to learn whether any source is open, so it never names an item
-- it was not handed.
local function carriedItemId(bags)
    local _, held = next(bags.byKey)
    return held ~= nil and held.id or nil
end

-- The dock's press: the window's Vendor section on the tab the dock names, held while the
-- section is on screen so its own choice does not override it, and never kept past that.
local function openVendorTab(tab)
    -- A Vendor section the player hid is not opened (the press stands greyed, saying so).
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
-- Select a row, press Sell: one press sells the row's first stack in bag order through
-- VendorAdapter.lua's own commit, bound to a seam and called inside the player's click.
-- The bar's line states that stack and nothing else; a selection change disarms the press,
-- and only the paint that draws the new line arms it. With no row picked the press is Sell
-- all (below). The visit records every sale.
local saleBar = { UID = "local:vendor_sell:", FLIGHT_EVENTS = { "ITEM_LOCK_CHANGED",
    "BAG_UPDATE_DELAYED", "UI_ERROR_MESSAGE" }, TRY_REFUSED = { key = "VENDOR_DOCK_TRY_REFUSED",
    fallback = "The game refused Sell here; right-click the item in your bags." },
    -- The record each press last handed the game, by its uid, for the session: what a
    -- latch left standing is read again by.
    named = {} }

-- What a sentence about a sale stands over: the stack itself, never the row.
function saleBar.lineKey(prepared)
    if type(prepared) ~= "table" then return nil end
    return table.concat({ tostring(prepared.itemId), tostring(prepared.bag),
        tostring(prepared.slot), tostring(prepared.count) }, "|")
end

-- The bar stands only where the list to sell stands and a visit is there to record a sale.
function saleBar.wanted(container)
    return sell.offered() and container.tab == "sell" and BBB.VENDOR_HISTORY_ENABLED ~= false
        and visit ~= nil and visit.open == true
end

-- The selected row's stack the press sells, read live, or nil where its first slot no
-- longer holds the item the row listed.
function saleBar.stack(owner, row)
    local first = type(row) == "table" and type(row.slots) == "table" and row.slots[1] or nil
    if first == nil or not callable(owner.VendorSaleRead) then return nil end
    local ok, live = pcall(owner.VendorSaleRead, owner, first.bag, first.slot)
    if not ok or type(live) ~= "table" or live.itemId ~= row.itemId
        or positive(live.vendorUnit) == nil or positive(live.count) == nil then
        return nil
    end
    return live
end

-- The record the press shows and hands the commit: one slot, its own reads, and the price
-- half of the final check as a verdict over the slot the click reads.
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

-- The line's count: the one stack a press sells, which a row of a few stacks draws first, and
-- against the row's whole count where the row draws only that (`provider` says where its
-- stacks gave way), so the line and the row agree.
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

-- The click-time half: the slot read again against what the press showed, then the
-- verdict. A difference stops the press over a context the next press would act on.
function saleBar.revalidate(owner, container, ctx)
    saleBar.takeBar(container, container.press)
    local shown = type(ctx) == "table" and ctx.prepared or nil
    if type(shown) ~= "table" then return false, { reason = "revalidation_raised", fields = {} } end
    local live = saleBar.stack(owner, shown.row)
    if live == nil or live.bag ~= shown.bag or live.slot ~= shown.slot
        or live.link ~= shown.link then
        return false, { reason = "item_changed", fields = {} }
    end
    -- A stack kept since the paint is the sale's own commit's to refuse, in the row's word,
    -- before any count or figure could offer a stop's next press over it.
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
        -- A stack locked since the paint, one that lost its sale value or one that opens is the
        -- sale's own commit's to refuse, in its own words: the verdict would read it as an item or
        -- a price that changed.
        local ok, holds, diff = true, true, nil
        if live.noValue == false and live.hasLoot == false
            and not BBB.Containers.playerHeld(live.bag, live.slot) then
            ok, holds, diff = pcall(owner.VendorSellVerdict, owner, row, live)
        end
        if not ok then return false, { reason = "revalidation_raised", fields = {} } end
        if holds ~= true then
            diff = type(diff) == "table" and diff or {}
            reason = type(diff.reason) == "string" and diff.reason or "price_changed"
            fields = type(diff.fields) == "table" and diff.fields or {}
            -- The row as it is valued now: the stop's next press acts over these figures.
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

-- Hands the shown record to the sale's commit, which reads its stack again.
function saleBar.bindCommit(owner, container, shown)
    container.answer = nil
    if not owner:VendorSellBindCommit(container.seam, { prepared = shown,
        onResult = function(answer) container.answer = answer end }) then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    return true
end

-- The press in the player's own click: the seam's bound OnClick, which is the commit.
function saleBar.perform(container, ctx)
    container.answer, container.refusal = nil, nil
    container.slotAt = frameNow()
    local handler = call(container.seam, "GetScript", "OnClick")
    if not callable(handler) then return false, "no_perform" end
    local ok = pcall(handler, container.seam, "LeftButton")
    local answer = container.answer
    if not ok or type(answer) ~= "table" then
        -- The call may have been made: the latch the kit sets is read again by this slot.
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
    -- One flight per row: a sale left unknown on one row is never dropped for another's.
    saleBar.named[ctx.taskUid] = ctx.prepared
    container.flights = container.flights or {}
    container.flights[ctx.taskUid] = { prepared = ctx.prepared, uid = ctx.taskUid,
        press = container.press }
    saleBar.hear(container, true)
    -- The game has the sale: Keep stands greyed over it from this click.
    saleBar.paintSlot(BBB, container, ctx.prepared and ctx.prepared.row, "pending")
    return true
end

-- The events a sale in flight answers on beyond the history's own: a lock that cycled (read
-- on the next frame, so the batch's own bag reports are in), the bags' settle, and the
-- merchant's red error. Heard only while a sale is in flight.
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

-- Whether the press stands over `flight`'s own sale (its context is that record).
function saleBar.pressOn(press, flight)
    local ctx = call(press, "Context")
    return type(ctx) == "table" and ctx.taskUid == flight.uid and ctx.prepared == flight.prepared
end

-- What became of each sale in flight, by one read of its slot (BBB:VendorSaleOutcome);
-- `heard` is the event the read follows. A press the game still has is settled here; one
-- the kit's own deadline settled `unknown` has its latch cleared once the slot says what
-- happened.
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
    -- The sale's own bag and money events follow on this frame: one paint answers them all.
    if moved and not painting and callable(container.RepaintSoon) then
        container:RepaintSoon()
    end
    return moved
end

function saleBar.settleFlight(owner, container, flight, heard)
    local ok, word = pcall(owner.VendorSaleOutcome, owner, flight.prepared, heard)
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
        -- A press the kit's deadline left latched is let go, so the next paint arms it.
        call(press, "Disarm")
        container.line = nil
    end
    return true
end

-- Before a row's press is armed: a latch its uid carries with no flight of this dock behind
-- it is read once over the slot that sale named, and let go once that answers.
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

-- The press for this client's mechanism, built once each: the addon's own Sell, or, once the
-- game refused a sale, the guided row whose try press brings it back. `batch` asks for Sell
-- all in the sale's own place. A press the game still has keeps that place.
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
            -- The call the commit made, filled in by each press (saleBar.perform), so the
            -- kit hears a refusal the client reports after the call returned.
            calls = container.calls,
            revalidate = function(ctx) return saleBar.revalidate(owner, container, ctx) end,
            -- The click reads the slot and the figures again, so the arm's age proves
            -- nothing more.
            freshnessFromRevalidate = true,
            stages = { {
                perform = function(ctx) return saleBar.perform(container, ctx) end,
                -- Past the adapter's own window, so its read can say what happened.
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
                    -- A stop's figures are the sale's: Keep stands greyed under them.
                    saleBar.paintSlot(owner, container,
                        saleBar.rowById(container, container.selectedId), "review")
                elseif result == "failed" and code ~= "refused_by_client" then
                    local sentence = saleBar.failureWords(owner, container, code)
                    container.said = { key = saleBar.lineKey(ctx and ctx.prepared),
                        kind = "disarmed", failed = true, fresh = true,
                        because = function() return sentence end }
                    -- The press arms again under its sentence on the next frame: a stop
                    -- the player clears in Blizzard's own window (its Merchant tab, a
                    -- cursor) raises no event of ours.
                    call(container, "RepaintSoon")
                elseif result == "unknown" and code == "no_outcome_observed" then
                    saleBar.observe(owner, container)
                end
            end,
            onMechanismChanged = function(_, moved)
                -- The try press moving the sale up lifts the adapter's latch with it.
                if moved ~= nil and moved ~= "player-executes" then owner:VendorClearSellLatch() end
                -- The row re-lays inside this click: what now stands under it is held.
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
            call(bar, "SetPrimaryFamily", { press, container.batchPress, saleBar.widestAll })
            -- Each stands only once the bar mounts it in its place.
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
    -- A mechanism this mount is the first to stand (the press that held the bar settled
    -- after the turn) re-lays the row: what stands under it now is held.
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

-- The bar, built the first time the list to sell stands at a visit: hugging and pinned at
-- the dock's foot as the bank dock's, its secondary the dock's own Open press.
function saleBar.build(owner, container)
    if container.bar ~= nil then return container.bar end
    if not callable(UI.ActionBar) or not callable(UI.ConfirmButton) then return nil end
    local stack = container.stack
    -- A long name is cut on a row of the line's own rather than the line losing its figure
    -- beside the presses: the line states what the press pays.
    local bar = UI.ActionBar(stack:Host(), { family = "vendor_sell", figureRow = true })
    if bar == nil then return nil end
    container.bar = bar
    stack:Add(bar, { measure = true, pin = "bottom" })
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
    -- The slot's presses over a picked row, each at its own caption's width, as Bag space
    -- stands its Keep: they move nothing and are undone in place.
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
    -- Each stands only once the slot takes it.
    call(container.barOpen, "Hide")
    call(container.barKeep, "Hide")
    call(container.barOffer, "Hide")
    -- THE COMMIT SEAM: never shown, takes no mouse; the sale's binder sets its click.
    container.seam = UI.Button(bar, { width = 1, height = 1 })
    call(container.seam, "EnableMouse", false)
    call(container.seam, "Hide")
    return bar
end

-- The list's floor: its header and two rows.
saleBar.LIST_FLOOR = 22 + 2 * 20

function saleBar.said(block)
    local text = block ~= nil and callable(block.GetText) and block:GetText() or nil
    return type(text) == "string" and text ~= ""
end

-- The one-line source line keeps its age in view: where its words are cut, the age alone.
function saleBar.keepAge(container)
    if container.sourceAge == nil or call(container.source, "IsTruncated") ~= true then return end
    if container.sourceShort ~= nil then
        say(container.source, container.sourceShort)
        if call(container.source, "IsTruncated") ~= true then return end
    end
    say(container.source, container.sourceAge)
end

-- Hide a shown part: whether it was shown.
function saleBar.stepAside(block)
    if not saleBar.said(block) or call(block, "IsShown") == false then return false end
    call(block, "Hide")
    return true
end

-- Where the parts above the bar need more than the dock has, they give way in this order,
-- each only while the stack still runs past the foot: the visit, full and task lines cut to one
-- line, the visit line, and last the list's floor. The tab row, the callout, the one-line
-- source line and the bar never give way; a cut line keeps the whole on its hover.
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

-- Lay the dock out with the bar held at its foot: every yield undone, then taken again in
-- saleBar.YIELDS's order for as long as the parts above run past the foot.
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

-- What a sentence about a Keep or a Stop keeping stands over: the picked row.
function saleBar.keepKey(row) return "keep:" .. tostring(row and row.id) end

-- Whether a press of the secondary slot falls within the settle of the slot's last move:
-- its press changed, the sale's mechanism changed, the primary was pressed, or the family
-- climbed. That click was meant for what stood there before, and does nothing.
function saleBar.settling(container)
    local now, at = frameNow(), container.slotAt
    if now ~= nil and at ~= nil and now - at < (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
        return true
    end
    return callable(UI.ConfirmJustClimbed) and UI.ConfirmJustClimbed("vendor_sell") == true
end

-- Whether the sale's press holds the bar's figures (the game has the sale, or a stop stands
-- over a row not kept): Keep and Stop keeping then stand greyed and do nothing.
function saleBar.saleHolds(phase, kept)
    return phase == "pending" or phase == "blizzard_confirm" or (phase == "review" and not kept)
end

-- Guided, the try press stands against the slot's left edge: the slot's three presses take
-- one width, the widest of their own, so a swap moves nothing beside the slot. Elsewhere
-- each keeps its own. Answers whether the slot's width moved.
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

-- The bar says one press's state at a time: the one clicked last takes it (its stop, its wait, its
-- outcome), a stop the other had left standing goes, and the next paint hands it back to the press
-- in the primary's place (saleBar.paint). Answers whether it changed hands.
function saleBar.takeBar(container, press)
    local bar, gear = container.bar, container.gearPress
    if bar == nil or press == nil or gear == nil then return false end
    local other = press == gear and container.press or gear
    if other ~= press and call(other, "ActionBar") == bar then
        if call(other, "Phase") == "review" then
            call(other, "Disarm")
            -- What it had stopped on stands its dwell again before it is armed over it.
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

-- Whether the gear press speaks on the bar and still has something to say there: the game has its
-- sale, or its stop stands.
function saleBar.gearSpeaks(container)
    local gear = container.gearPress
    if gear == nil or call(gear, "ActionBar") ~= container.bar then return nil end
    local phase = call(gear, "Phase")
    return (phase == "pending" or phase == "blizzard_confirm" or phase == "review") and phase or nil
end

-- The bar's secondary slot. With nothing picked: Sell gear while outgrown gear is listed and can
-- be sold (`container.gear`, its stacks), else Open history (or Open task list). Keep over a picked
-- row not kept, Stop keeping over a kept one. At the slot's one right edge, each at its own fitted
-- width (one width in guided mode). Greyed while the game has a sale or a stop stands over the row:
-- the bar's figures are the sale's; Keep also while the kept list is full, saying so.
function saleBar.paintSlot(owner, container, row, phase)
    local bar = container.bar
    if bar == nil or container.barKeep == nil then return end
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

-- Keep (`keep`) or Stop keeping over the picked row, only where the row's state is the
-- press's own: the kept list written, the pick let go and the dock painted inside the click,
-- so the slot's next press and Sell all's line stand before a second click lands. Where that next
-- press is Sell gear it sells other pieces than the row: saleBar.holdGear holds it. Refused,
-- nothing changes and the pick stays, the bar (or the foot's press) saying why. The foot's
-- (`foot`) asks no sale's phase: no sale press stands there.
function saleBar.keepPress(owner, container, keep, foot)
    if saleBar.settling(container) then return end
    local row = saleBar.rowById(container, container.selectedId)
    if row == nil or (row.kept == true) == keep then return end
    if not foot and saleBar.saleHolds(call(container.press, "Phase"), not keep) then return end
    local write = keep and owner.BagSpaceKeep or owner.BagSpaceOfferAgain
    local ok, done, why = false, nil, nil
    if callable(write) then ok, done, why = pcall(write, owner, row.itemId) end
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

-- The dock's own foot, where it stands in the bar's place (Worth more, or the history off):
-- Open history (or Open task list) with nothing picked, Keep over a picked row not kept, Stop
-- keeping over a kept one, one at a time at its right edge, each at its own width; a change of
-- press holds all three for the settle. A refused Keep or Stop keeping stands greyed, saying
-- why, until the pick changes; Keep also while the kept list is full.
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

-- A press stood down over a kept row lets "Kept" go once no kept row is picked: still
-- greyed, with nothing to say until this paint arms it or says why it stands down.
function saleBar.letKeptGo(container)
    local press = container.keptReason
    container.keptReason = nil
    if press ~= nil and call(press, "Reason") == TEXT.kept() then
        call(press, "SetReason", nil)
        call(press, "SetUIEnabled", false)
    end
end

-- Stand the press down under the bar's own line, greyed: an empty one, or the stacks of `batch`.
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

-- Whether Sell gear takes the place of Open task list wherever no row of `rows` is picked.
function saleBar.gearTakesPlace(owner, container, rows)
    return saleBar.wanted(container) and sell.unkeptStacks(rows, true) > 0
        and saleBar.switchedOff(owner) == nil and saleBar.batchOn(owner, {})
end

-- Paint the foot: the bar where the list to sell stands at a visit, today's foot elsewhere.
-- A press the game has is left exactly as it stands.
function saleBar.paint(owner, container)
    local bar = container.bar
    if not saleBar.wanted(container) then
        if bar ~= nil then
            -- A sale the game has keeps its observation; it settles on its own events.
            for _, press in ipairs({ container.press or false, container.gearPress or false }) do
                local phase = press and call(press, "Phase")
                if press and phase ~= "pending" and phase ~= "blizzard_confirm" then
                    call(press, "Disarm")
                end
            end
            call(bar, "Hide")
            -- A hidden bar keeps no figure of the list it stood over.
            call(bar, "ClearContext")
            call(bar.contextTotal, "Clear")
            container.line, container.batchLine, container.gearLine = nil, nil, nil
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
    -- Kept rows are drawn and never offered: with only those, nothing is to select.
    local selling = sell.unkept(container.provider.rows)
    local off, reasonKey = saleBar.switchedOff(owner)
    local batch, gear = nil, nil
    if row == nil and selling > 0 and saleBar.batchOn(owner, container) then
        batch = saleBar.batch(owner, container, nil, saleBar.ALL)
        if #batch.entries == 0 then batch = nil end
    end
    -- The gear press stands beside whatever holds the primary's place, a held one included.
    if row == nil and selling > 0 and type(off) ~= "string" and saleBar.batchOn(owner, {}) then
        gear = saleBar.batch(owner, container, nil, saleBar.GEAR)
        if #gear.entries == 0 then gear = nil end
    end
    container.gear = gear
    local spoken = saleBar.gearSpeaks(container)
    if spoken == "pending" or spoken == "blizzard_confirm" then return end
    -- Its stop stands while neither press's stacks have moved since; Sell all stands armed beside
    -- it, off the line.
    if spoken == "review" and gear ~= nil and container.gearLine ~= nil
        and container.gearLine.sig == gear.sig
        and (container.batchLine and container.batchLine.sig) == (batch and batch.sig) then
        if batch ~= nil and container.press == container.batchPress then
            saleBar.armBatch(owner, container, saleBar.ALL, batch, true)
        end
        -- A fight said so over the stop: once it is over the press says the stop again.
        if bar:State() == "combat" and not BBB.ActionKit.inCombat("open") then
            call(container.gearPress, "AttachActionBar", bar)
        end
        return
    end
    local press = saleBar.mount(owner, container, batch ~= nil)
    if press == nil then return end
    saleBar.takeBar(container, press)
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
            and not BBB.ActionKit.inCombat("open") and (said.sold == nil or said.visit == visit)
            and (selling > 0 or said.sold ~= nil and #visit.sales <= said.sold) then
            -- What the last press left to say stands over what is left; with no stack left to sell,
            -- only a refusal's or a stack's that stayed, until the next sale.
            saleBar.standDown(container, press, said.kind,
                { becauseResolver = said.because, failed = said.failed })
        elseif selling == 0 then
            -- Nothing to select: the empty list already says why, or every row is kept.
            saleBar.standDown(container, press, "idle")
        elseif gear ~= nil then
            -- Outgrown gear alone: the line is its press's own.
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
        -- A kept row is never sold: the press stands down quiet, whatever stood over the row
        -- before, and says only why a Keep or a Stop keeping over it did nothing.
        container.line = nil
        local said = container.said
        if said ~= nil and said.key == saleBar.keepKey(row) then
            saleBar.standDown(container, press, said.kind, { becauseResolver = said.because })
        else
            saleBar.standDown(container, press, "idle")
        end
        -- Greyed, it says why in the row's own word on its hover; the bar stays quiet.
        call(press, "SetReason", "VENDOR_DOCK_KEPT", "Kept")
        container.keptReason = press
        return
    end
    local live = saleBar.stack(owner, row)
    if live == nil then
        -- The bags moved under the reading the list was filled from; the next paint, on
        -- their own event, has the row as it stands.
        container.line = nil
        saleBar.standDown(container, press, "idle")
        saleBar.paintSlot(owner, container, row, call(press, "Phase"))
        return
    end
    if saleBar.readLatch(owner, container, saleBar.UID .. row.id) then
        -- The press stood held over that latch; the line is drawn afresh with its dwell.
        if phase ~= "idle" then call(press, "Disarm") end
        container.line = nil
        phase = call(press, "Phase")
    end
    local sig = saleBar.signature(row, live)
    local line = container.line
    local ctx = call(press, "Context")
    local review = false
    if line == nil or line.sig ~= sig then
        -- A new line: nothing armed over the last one stands, and the press waits out the
        -- kit's dwell from this paint.
        line = { sig = sig, at = frameNow(), prepared = saleBar.prepared(owner, row, live) }
        container.line = line
        if phase ~= "idle" and phase ~= "done" then call(press, "Disarm") end
        phase = call(press, "Phase")
    elseif phase == "review" then
        review = true
    end
    local shown = line.prepared
    local words = saleBar.stackWords(shown.count, row, container.provider)
    -- In a stop, the line states the stack the next press acts on (the stop's own context).
    bar:SetContext({ item = shown.itemId, total = shown.vendorUnit * shown.count,
        qtyResolver = function() return words end })
    if review then return end
    if not (phase == "armed" and type(ctx) == "table" and ctx.prepared == shown) then
        press:SetContext({ taskUid = shown.taskUid, prepared = shown, asOf = frameNow(),
            shownAt = line.at })
    elseif container.mechanism == "player-executes" then
        -- The guided row's try press follows the refusal it stood greyed over.
        call(press, "Refresh")
    end
    -- The slot follows the phase the line left: a stop let go offers Keep again, and one
    -- the press went into of itself (an unknown latch) greys it.
    saleBar.paintSlot(owner, container, row, call(press, "Phase"))
    local said = container.said
    -- The stack refused a moment ago may have left the row to its next one: said on over that.
    if said ~= nil and said.fresh then said.key = saleBar.lineKey(shown) end
    if said ~= nil and (said.key == saleBar.lineKey(shown) or said.key == saleBar.keepKey(row))
        and container.mechanism ~= "player-executes" and not BBB.ActionKit.inCombat("open") then
        bar:SetState(said.kind, { becauseResolver = said.because, failed = said.failed })
    end
end

-- ── Sell all: the bar's press with no row picked ────────────────────────────
-- Up to the list's room in stacks, the cheapest first, through VendorAdapter.lua's press of
-- several: each stack sold by the sale's own commit after its own final check, all inside the
-- player's one click. The line states the stacks and the vendor's total for them.

saleBar.BATCH_UID = saleBar.UID .. "batch"

function saleBar.sellAllWords() return label("VENDOR_DOCK_SELL_ALL", "Sell all") end
function saleBar.sellGearWords() return label("VENDOR_DOCK_SELL_GEAR", "Sell gear") end

-- The two presses of several, one over the goods and one over outgrown soulbound gear, which no
-- Sell all ever takes: each with its uid, the container's fields for its press, line and caption,
-- and its words. Sell gear stands in the secondary's place and says its state on the bar only from
-- its click on (saleBar.takeBar).
saleBar.ALL = { uid = saleBar.BATCH_UID, press = "batchPress", line = "batchLine",
    caption = "batchCaption", key = "VENDOR_DOCK_SELL_ALL", words = saleBar.sellAllWords,
    counted = function(n) return BBB.FormatLabel("VENDOR_DOCK_SELL_ALL_N", "Sell all (%d)", n) end }
saleBar.GEAR = { uid = saleBar.UID .. "gear", press = "gearPress", line = "gearLine",
    caption = "gearCaption", key = "VENDOR_DOCK_SELL_GEAR", words = saleBar.sellGearWords, gear = true,
    counted = function(n) return BBB.FormatLabel("VENDOR_DOCK_SELL_GEAR_N", "Sell gear (%d)", n) end }

-- The refusals about the stack itself, said over its name; any other is said in its clause. A stack
-- that only stayed, unchanged, is one of the rest: the game still moves it, or no merchant takes it.
saleBar.STACK_STOPS = { item_absent = true, variant_mismatch = true, variant_unresolved = true,
    qty_short = true, vendor_value_changed = true, quote_unavailable = true, revalidation_diff = true }
saleBar.STACK_STAYS = { slot_locked = true, destination_rejects_item = true }

-- How many stacks one press may take at this visit: the adapter's ceiling, held to the room
-- the Buyback tab leaves. One entry of its last reading stays in place, so the visit still
-- reads every sale of the press off the tab (diffBuyback), and no sale whose warning still
-- asks the player to buy it back is pushed off it.
function sell.batchRoom(owner)
    local ceiling = callable(owner.VendorBatchCeiling) and owner:VendorBatchCeiling() or 1
    -- A carried stack the client holds mid-move may be a sale the tab's last reading cannot
    -- show yet: each takes one place, so even all of them landing pushes nothing off. Counted
    -- by the visit's last walk of the bags, or by a click since it (saleBar.batchRevalidate).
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
            if type(sale) == "table" and entryNamesSale(list[position], sale)
                and sell.warningStands(owner, warning, keptMemo) then
                keep = position
                break
            end
        end
        if keep < held then break end
    end
    return math.max(0, math.min(ceiling, BUYBACK_WINDOW - 1 - held + keep - moving))
end

-- The widest caption Sell all wears, for the bar's one press width.
function saleBar.widestAll()
    local most = callable(BBB.VendorBatchCeiling) and BBB:VendorBatchCeiling() or 12
    return BBB.FormatLabel("VENDOR_DOCK_SELL_ALL_N", "Sell all (%d)", most)
end

-- Whether Sell all is offered: its switch, the sale's own press (not the guided row), the
-- binder, and no hold over a pointer that has just sold.
function saleBar.batchOn(owner, container)
    if BBB.VENDOR_DOCK_BATCH_ENABLED ~= true or container.batchHold then return false end
    if not callable(owner.VendorSellBindBatch) or not callable(owner.VendorSaleRead) then
        return false
    end
    local mechanism = callable(UI.ConfirmMechanism) and UI.ConfirmMechanism("vendor_sell")
        or "insecure-call"
    return mechanism == "insecure-call"
end

-- The cheapest stack first, the dearest last: of a press's sales the later ones push the cheapest off
-- a full Buyback tab first, and the game's own undo of the last sale brings back the dearest.
function saleBar.cheaper(a, b)
    local av, bv = a.vendorUnit * a.count, b.vendorUnit * b.count
    if av ~= bv then return av < bv end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return sell.bagOrder(a, b)
end

-- The stacks `lane`'s press sells now, each read live: the cheapest of its rows' stacks not held,
-- up to the room, in the order they sell. A stack that no longer reads as its row's item, and
-- those of a row whose last sale is still unconfirmed, are counted and left out: none holds up
-- the others. A kept row is none of a press's, sold or counted.
function saleBar.batch(owner, container, rows, lane)
    local room, listed, stacks = sell.batchRoom(owner), 0, {}
    for _, row in ipairs(rows or container.provider.rows or {}) do
        if row.kept ~= true and (row.rule == "bound") == (lane.gear == true) then
            local unconfirmed = callable(UI.IsUnknownLatched)
                and UI.IsUnknownLatched(saleBar.UID .. row.id)
            for _, slot in ipairs(type(row.slots) == "table" and row.slots or {}) do
                -- A stack held since the rows were read is no stack of this press.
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
        local ok, live = pcall(owner.VendorSaleRead, owner, stack.bag, stack.slot)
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

-- The line's count: the stacks the press sells, and of how many listed where it takes fewer.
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
        return BBB.SafeEcho(row.name, 64)
    end
    return BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", entry and entry.itemId or 0)
end

-- A press of several's hover: each stack it sells, one a line, the dearest first as the list has
-- them, and where the room held some back, why the rest wait. Sell gear's names its pieces and,
-- under them, what they bring, which the bar's line says only of Sell all.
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

-- How many carried stacks the client holds mid-move: sales or moves on their way.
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

-- The click-time half: every stack read again against the line, then each one's verdict.
-- A difference stops the press before any sale, over the stacks the next press would sell.
function saleBar.batchRevalidate(owner, container, ctx, lane)
    local taken = saleBar.takeBar(container, container[lane.press])
    local shown = type(ctx) == "table" and ctx.batch or nil
    if type(shown) ~= "table" then return false, { reason = "revalidation_raised", fields = {} } end
    -- The line states what this press sells from its click on.
    if taken then saleBar.showLine(container, shown) end
    if visit ~= nil and visit.open then
        visit.moving, visit.movingOver = saleBar.heldStacks(), visit.bags
    end
    -- The list as it stands now, each rule judged afresh: a stack it no longer takes is out.
    local okList, rows = pcall(owner.VendorSellListCarried, owner)
    if not okList or type(rows) ~= "table" then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    local fresh = saleBar.batch(owner, container, rows, lane)
    local reason, fields = nil, {}
    local still, units = {}, { 0, 0 }
    for _, entry in ipairs(fresh.entries) do
        still[entry.bag .. ":" .. entry.slot] = entry
        units[2] = units[2] + entry.count
    end
    -- A stack locked or kept since the line stood is the press's own commit's to refuse
    -- whole, in the lock's or the row's word, as the one-stack sale's is: the line goes to it
    -- as it was shown.
    local keptRead = {}
    for _, was in ipairs(shown.entries) do
        if not still[was.bag .. ":" .. was.slot] and (BBB.Containers.playerHeld(was.bag, was.slot)
            or sell.keptItem(owner, was.itemId, keptRead)) then
            return saleBar.bindBatch(owner, container, shown)
        end
    end
    for _, was in ipairs(shown.entries) do
        units[1] = units[1] + was.count
        -- A stack the list let go: why, by its own row as it was shown.
        if reason == nil and not still[was.bag .. ":" .. was.slot] then
            local okRead, live = pcall(owner.VendorSaleRead, owner, was.bag, was.slot)
            local okVerdict, holds, diff = false, true, nil
            if okRead and type(live) == "table" then
                okVerdict, holds, diff = pcall(owner.VendorSellVerdict, owner, was.row, live)
            end
            -- A figure that moved names the stop; a stack gone for any other cause is a count.
            if okVerdict and holds ~= true and type(diff) == "table"
                and (diff.reason == "auction_price_changed" or diff.reason == "price_changed") then
                reason = diff.reason
                fields = type(diff.fields) == "table" and diff.fields or {}
            end
        end
    end
    local counted = #fresh.entries ~= #shown.entries or units[1] ~= units[2]
    -- Each stack against itself: a figure that moved may move its place in the order.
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
            reason = "item_changed"
        elseif priced then
            reason = "price_changed"
        elseif figure ~= nil then
            reason = "auction_price_changed"
            if figure[1] ~= nil and figure[2] ~= nil then
                fields[1] = { key = "auctionUnit", was = figure[1], now = figure[2], kind = "money" }
            end
        else
            for _, entry in ipairs(fresh.entries) do
                local ok, holds, diff = pcall(owner.VendorSellVerdict, owner, entry.row, entry.live)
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
        -- The stacks where their number moved, else the units the stacks hold.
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
            -- What the next press acts on stands on screen from the stop on.
            saleBar.showLine(container, fresh)
            saleBar.countPress(container, lane, fresh)
        end
        return false, { reason = reason, fields = fields, context = context }
    end
    return saleBar.bindBatch(owner, container, shown)
end

-- Hands the shown line to the press of several, whose commit reads every stack again.
function saleBar.bindBatch(owner, container, shown)
    container.answer = nil
    if not owner:VendorSellBindBatch(container.seam, { batch = shown.entries,
        onResult = function(answer) container.answer = answer end }) then
        return false, { reason = "revalidation_raised", fields = {} }
    end
    return true
end

-- The press in the player's own click: the seam's bound OnClick, which is the press of
-- several. Each stack it handed the game is a flight of one run, read from its own slot.
function saleBar.batchPerform(container, ctx, lane)
    container.answer, container.refusal = nil, nil
    container.slotAt = frameNow()
    local handler = call(container.seam, "GetScript", "OnClick")
    if not callable(handler) then return false, "no_perform" end
    local ok = pcall(handler, container.seam, "LeftButton")
    local answer = container.answer
    local entries = ctx.batch.entries
    if not ok or type(answer) ~= "table" then
        -- Any of the calls may have been made: the latch the kit sets is read again by them.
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
    -- One press of several at a time: the other stands greyed until the game has answered.
    local other = lane.gear and container.press or container.gearPress
    if other ~= nil then
        call(other, "Disarm")
        call(other, "SetUIEnabled", false)
        container[lane.gear and "batchLine" or "gearLine"] = nil
    end
    return true
end

-- One stack of a run: its word is kept, and the press settles once, when no stack of the
-- run is still with the game.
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

-- What a settled run says over the next line, or nil where it sold every stack it named.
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

-- The run's outcome: the press settled once over it, and what it says kept over the next line.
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
        -- A press the kit's deadline left latched is let go, so the next paint arms it.
        call(press, "Disarm")
        container[run.line] = nil
    end
end

-- Before a press of several is armed: a latch its uid carries with no run of this dock behind it
-- is read once over the stacks that press handed the game, and let go once each answers.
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

-- Whether the pointer stands on `press`, or the client cannot say where it stands.
function saleBar.under(press)
    return BBB.PlainValue((call(press, "IsMouseOver"))) ~= false
end

-- A row the player picked just went from the list (its last stack sold): while the pointer
-- stands on the press, Sell all does not take that press's place under it.
function saleBar.holdUnder(container)
    if container.press ~= nil and saleBar.under(container.press) then container.batchHold = true end
end

-- Sell gear, brought under the pointer by a click on Keep or Stop keeping (`gearHold`), is drawn not
-- ready until the pointer has left it once.
function saleBar.holdGear(container)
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

-- Sell gear's stop holds the bar's line, so Sell all beside it sells for a sum that is not on screen:
-- a click on it then only gives it the line back, and its next one, once that has stood, sells.
function saleBar.takeLineBack(container)
    if saleBar.gearSpeaks(container) ~= "review" then return end
    local press, line = container.batchPress, container.batchLine
    saleBar.takeBar(container, press)
    if line ~= nil then saleBar.showLine(container, line.batch) end
    call(press, "Dwell")
    call(container, "RepaintSoon")
end

-- A press of several, built beside Sell: the same family, its lane's own uid, drawn not ready while
-- its line's dwell stands. Sell gear is the secondary's kind and stands off the bar's line until it
-- is clicked.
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
                -- The list itself follows the stop: a stack it let go leaves the rows, and a
                -- stop with nothing left to sell stands the press down, saying no earlier one.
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
        -- The fight's end gives a press off the primary's place no word of its own on the bar.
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

-- The bar's line for `batch`: its stacks and the vendor's total.
function saleBar.showLine(container, batch)
    local words = saleBar.stacksWords(batch)
    container.bar:SetContext({ total = batch.total, qtyResolver = function() return words end })
end

-- `lane`'s caption for `batch`: how many stacks its press sells.
function saleBar.countPress(container, lane, batch)
    local caption = lane.counted(#batch.entries)
    if container[lane.caption] == caption then return end
    container[lane.caption] = caption
    call(container[lane.press], "SetCaptionWords", function() return caption end)
    -- The bar fits its secondary only when it is laid out; its primary asks for that itself.
    if lane.gear then call(container.bar, "Layout") end
end

-- A press of several armed over `batch`: a new line disarms it and the kit's dwell starts again from
-- this paint. Sell all's line is drawn on the bar, but for `quiet`. Answers the line's stacks, or nil
-- where a stop stands over the same line.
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

-- The bar with no row picked and Sell all offered.
function saleBar.paintBatch(owner, container, press, batch)
    if saleBar.armBatch(owner, container, saleBar.ALL, batch) == nil then return end
    local said = container.said
    -- A refusal (the record that counts the visit's sales) is said at its own visit only, and no
    -- longer once a later press of several has stopped.
    if said ~= nil and said.key == "batch" and (said.sold == nil or said.visit == visit)
        and not BBB.ActionKit.inCombat("open") then
        container.bar:SetState(said.kind, { becauseResolver = said.because, failed = said.failed })
    end
end

-- Sell gear beside it, while outgrown gear stands to be sold: held greyed while the game has the
-- primary's sale (`phase`).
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

-- The sentence a switch that takes Sell away says and the press's hover key, or nil while
-- Sell is offered: the website's release switch, the dock's own and the family's, asked
-- before any press.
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

-- Whether the panel's Sell can stand at a merchant: the history on, which records its sales, and
-- no switch that takes selling away.
function sell.canSell(owner)
    return sell.offered() and BBB.VENDOR_HISTORY_ENABLED ~= false
        and saleBar.switchedOff(owner) == nil
end

--- Whether the merchant panel's Sell all can take the carried greys, whether or not the panel is
--- open now: while it can, the game's own Sell All Junk is held back for a grey the player keeps
--- (ItemLockBags.lua). False with the panel switched off.
function BBB:VendorSellsJunk()
    if not callable(UI.DockOffered) or not callable(UI.DockSwitchedOff) then return false end
    local ok, can = pcall(function()
        return sell.canSell(self) and saleBar.batchOn(self, {}) and UI.DockOffered("merchant")
            and not UI.DockSwitchedOff("merchant")
    end)
    return ok and can == true
end

-- The Settings tab this panel's switches stand on (Preferences.lua's `panel.merchant`).
function sell.settingsTab()
    local info = callable(BBB.PreferenceInfo) and BBB:PreferenceInfo("panel.merchant") or nil
    return type(info) == "table" and info.page or "game"
end

-- Why the list left a stack out, for `n` of them: this list's own words, else Bag space's
-- (UI/BagSpaceFrame.lua's UI.LeftOutWords). "Bound" alone is a reason only while the list sells no
-- soulbound gear.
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

-- The items a reason names on the hover before the ellipsis.
sell.OUT_NAMES = 6

-- The hover over what the list to sell left in the bags, off the last paint's reading: each reason
-- with its count, its items' names under it, the largest first. Under the tab, which says no count
-- of its own (`headed`), a first line does. Nothing where nothing was left out.
function sell.outEnter(owner, frame, container, headed)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or not callable(UI.TooltipLine) then return end
    local out = sell.leftOut(owner, container.left, container.leftBags)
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
            names[i] = BBB.SafeEcho(name, 64)
        end
        if #names > 0 then UI.TooltipLine(tip, "note", table.concat(names, ", "), nil, true) end
    end
    call(tip, "Show")
end

-- One paint's reading of both lists, each read at most once: `sell()` answers
-- BBB:VendorSellListCarried's three, `worth()` how many rows Worth more counts.
function sell.reading(owner, bags, poolless)
    local rows, held, left, worth
    return {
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

-- The dock's tabs on Retail and WoW Forever, in the order they stand and open. `handle` is the
-- container's field for the tab's button, `words(count)` its caption, `count` its number, `holds`
-- whether it has a row to act on, both off one paint's reading (sell.reading), and `enter` its hover.
sell.TABS = {
    { id = "sell", handle = "tabSell", key = "VENDOR_DOCK_TAB_SELL", words = TEXT.tabSell,
      count = function(read) return sell.unkeptStacks((read.sell())) end,
      holds = function(read) return sell.unkept((read.sell())) > 0 end,
      enter = function(owner, button, container) sell.outEnter(owner, button, container, true) end },
    { id = "worth", handle = "tabWorth", key = "VENDOR_DOCK_TAB_WORTH", words = TEXT.tabWorth,
      count = function(read) return read.worth() end,
      holds = function(read) return read.worth() > 0 end,
      enter = function(_, button, container) sell.lockEnter(button, container.lockWorth) end },
}

-- The tab the dock opens on: the player's stored choice (BBB:VendorDockListsWorthMore) where it holds
-- a row to act on, else the first in their order that does, else the stored one.
function sell.openingTab(owner, read)
    local stored = owner:VendorDockListsWorthMore() and "worth" or "sell"
    for _, alone in ipairs({ true, false }) do
        for _, tab in ipairs(sell.TABS) do
            if (tab.id == stored or not alone) and tab.holds(read) then return tab.id end
        end
    end
    return stored
end

-- The dock's first row on Retail and WoW Forever: a tab for each list and, at its end, the
-- press that opens this panel's settings. A tab chosen is this showing's view only; the
-- stored choice (BBB:VendorDockListsWorthMore) is the tab the dock opens on.
function sell.buildTabs(owner, container, stack, height)
    local row = UI.Frame(stack:Host(), { height = height })
    if row == nil then return end
    container.tabRow = row
    stack:Add(row, { height = height })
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
        fit = true,
        room = function() return sell.tabRoom(container) end,
        point = { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        onSelect = function(id) sell.chooseTab(container, id) end,
    })
    local bar = container.tabs
    if bar == nil then return end
    for _, tab in ipairs(sell.TABS) do
        -- Direct handles: the bar keeps its buttons in a table a frame walk does not descend.
        local button = bar.tabs[tab.id]
        container[tab.handle] = button
        call(button, "SetWords", function() return tab.words(container.counts[tab.id]) end)
        hook(button, "OnEnter", function(self) tab.enter(owner, self, container) end)
        hook(button, "OnLeave", sell.lockLeave)
        -- A click on the tab already open lets a picked row go, so its press over the whole list
        -- is back: the bar itself takes no notice of that click.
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

-- The Worth more tab's hover while its list leaves out `n` locked stacks, in the words the Destroy
-- page's and Bag space's hovers use; nothing while it leaves none out.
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

-- The tabs' room on their row: what the settings press and a gap before it leave.
function sell.tabRoom(container)
    local width = tonumber((call(container.tabRow, "GetWidth"))) or 0
    if width <= 0 then width = UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end
    local press = tonumber((call(container.settings, "GetWidth"))) or 0
    if press > 0 then width = width - press - themeSpace("sm", 4) end
    return width
end

-- A tab pressed: that list, for this showing. The bar's own first selection, made as it is
-- built, and the paint's own selection both find the list already shown.
function sell.chooseTab(container, id)
    if container.tabs == nil or container.tab == id then return end
    container.view, container.turned = id, true
    call(container, "Repaint")
end

-- Each tab's count, laid out again only when one moved.
function sell.countTabs(container, read)
    local moved = false
    for _, tab in ipairs(sell.TABS) do
        local n = tab.count(read)
        if container.counts[tab.id] ~= n then
            container.counts[tab.id], moved = n, true
            call(container[tab.handle], "Refresh")
        end
    end
    if moved then call(container.tabs, "Layout") end
end

-- The pieces the Worth more tab's muted line counts, one a line with its count, for the
-- line's hover: the first twelve, then the ellipsis where more are carried.
variantRule.NAMES_MAX = 12
function variantRule.names(list)
    local lines = {}
    for i, piece in ipairs(list) do
        if i > variantRule.NAMES_MAX then
            lines[#lines + 1] = ELLIPSIS
            break
        end
        local name = piece.name and BBB.SafeEcho(piece.name, 64)
            or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", piece.itemId)
        lines[#lines + 1] = BBB.FormatLabel("VENDOR_DOCK_ITEM_COUNT", "%s ×%d", name, piece.qty)
    end
    return table.concat(lines, "\n")
end

-- The same hover over the list's own empty sentence while that sentence counts them: made
-- over the state view's line the first time it is wanted, and shown only while it is (the
-- game gives a hidden frame no pointer).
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

-- The hover over an empty list to sell's "3 left out": what it left, and why. Made over the state
-- view's line the first time it is wanted, and shown only while it is.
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

-- A callout line holding one money figure, kept as `{ before, figure, after }`: `sentence`
-- is called with a mark in the figure's place. The whole sentence where the mark is lost.
sell.MARK = "\001"
function sell.figureParts(sentence, figure)
    local marked = sentence(sell.MARK)
    local at = marked:find(sell.MARK, 1, true)
    if at == nil then return sentence(figure) end
    return { marked:sub(1, at - 1), figure, marked:sub(at + #sell.MARK) }
end

-- One such line at `width`: where the figure, set after the words before it, would not end
-- on the line it starts on, it starts a line of its own. The client folds at a space and
-- before a coin that runs past the edge, so a figure left to the fold can lose a coin to
-- the next line. Read with the client's own fold on `probe`, the title's hidden twin.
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
    -- Emptied: a figure left in a hidden region is still one this surface holds.
    fitting = ""
    call(probe, "Clear")
    -- A live client answers 0 for a string it has not folded yet: no reading, no break.
    if starts <= 0 or ends <= 0 or ends <= starts + 0.5 then return before .. figure .. after end
    return before:gsub("%s+$", "") .. "|n" .. figure .. after
end

-- The callout's title from the lines its paint left, at the title's width now: said again
-- when the title takes another width, since where a figure falls moves with it.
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
    local host = stack:Host()
    local rowHeight = themeRow("header", 22)
    if sell.offered() then sell.buildTabs(owner, container, stack, rowHeight) end
    container.visit = UI.TextBlock(host, { maxLines = 3, font = "body", color = "text.hi" })
    stack:Add(container.visit, { measure = true })
    -- A full history on its own muted line under the visit's, not appended to its sentence.
    container.full = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.mid" })
    stack:Add(container.full, { measure = true })
    -- The dock lists this visit only: its pointer at the task list's vendor rows, which
    -- the Vendor section lists and works. Retail and WoW Forever say it only where no press does.
    container.tasks = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.tasks, { measure = true })

    -- The warning as a callout: the warn glyph (state never by hue alone), a title per
    -- item saying its auction worth, the next step, and the figures' source and age on a
    -- muted line of their own.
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
    -- A line that folds again once the callout has its width (it is measured while it
    -- was hidden) moves what follows it: the dock is laid out once more, the bar held at
    -- its foot. Hooked only: the block's own size script re-folds its text.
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
    -- The Classic dock names its one list over it; the tabs name both elsewhere.
    if not sell.offered() then
        local headRow = UI.Frame(host, { height = 16 })
        container.headRow = headRow
        container.heading = UI.Label(headRow, { font = "body", color = "text.head",
            point = { "LEFT", headRow, "LEFT", 0, 0 } })
        if container.heading then container.heading:SetResolver(TEXT.dockWorthMore) end
        stack:Add(headRow, { height = 16 })
    end
    container.list = UI.List(host, {
        -- Under a tab that names the list, its empty state is the one clause.
        emptyState = { titleResolver = function()
                if sell.offered() then return nil end
                return TEXT.dockWorthMore()
            end,
            becauseResolver = function() return container.emptyText or TEXT.dockNothingWorth() end },
        -- The row the player picked, by its stable id. Another pick disarms the press, and
        -- the paint that draws its line arms it again.
        onSelectionChanged = function(list)
            local ok, ids = pcall(list.Selection, list)
            local id = ok and type(ids) == "table" and ids[1] or nil
            if id == container.selectedId then return end
            container.selectedId = id
            container.said = nil
            if container.bar ~= nil or container.footKeep ~= nil then
                saleBar.paint(owner, container)
            end
        end,
    })
    container.provider = makeWorthProvider(host)
    container.provider.list = container.list
    -- The list's well fills the dock, so the source line and the press stand at its foot.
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
    -- Where the list stands on a realm with no market prices, why it does not: one muted line.
    -- On Worth more it also counts the WoW Forever pieces nothing judged, named on its hover.
    container.noPool = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.noPool, { measure = true })
    if sell.offered() and container.noPool and callable(UI.AttachTooltip) then
        local hover = UI.Frame(container.noPool, {})
        call(hover, "SetAllPoints", container.noPool)
        if not call(hover, "SetMouseMotionEnabled", true) then call(hover, "EnableMouse", true) end
        UI.AttachTooltip(hover, { bodyFn = function() return container.unpricedNames end })
        container.unpricedHover = hover
    end
    -- Classic: three lines in the dock's 356 units, so the oldest-figure sentence keeps its
    -- age. Retail and WoW Forever: one line, the age; the whole sentence on its hover.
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
    -- The press goes where the dock points: the task list while it has a vendor task to
    -- work, the history otherwise. As wide as its words ask, at the foot's right as every
    -- dock's presses stand.
    container.open = UI.Button(foot, {
        kind = "secondary", width = 120, height = rowHeight, fit = true, minWidth = 120,
        key = "VENDOR_OPEN_HISTORY", fallback = TEXT.openHistory(),
        point = { "RIGHT", foot, "RIGHT", 0, 0 },
        onClick = function()
            if saleBar.settling(container) then return end
            openVendorTab(container.openTab or "history")
        end,
    })
    -- Over a picked row the foot offers Keep or Stop keeping in the same place (Retail and WoW
    -- Forever), one at a time (saleBar.paintFoot).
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

    -- The source line under the list, from the figures on screen now. Answers whether
    -- its age counts. On Retail and WoW Forever the line is the age alone and the whole
    -- sentence, which names the figure read, is its hover.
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
        -- Where every figure the line dates is a stack after the house's cut (either list's,
        -- with no callout over it), the line says so, and a shorter form keeps the
        -- cut where the longer one does not fit. Its age is the oldest figure's, which the
        -- hover names as such.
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

    -- This visit's warnings, VALUED NOW: each is asked again rather than repainted from
    -- the figure it carried at the sale, so one whose price window has since closed (or
    -- whose item fell below the threshold, or the kill switch) is simply gone. Answers
    -- the sentences (on Retail and WoW Forever as sell.figureParts keeps them), the figures
    -- they show, and whether a line leaves its next step unsaid: a locked, kept or needed
    -- stack's own line says to buy it back. A last sighting's line says its own age and is no
    -- figure the source line dates.
    local function warningLines(current)
        local lines, figures, back, keptMemo = {}, {}, false, {}
        for _, stored in ipairs(current and current.open and current.warnings or {}) do
            local sale = type(stored.sale) == "table" and stored.sale or nil
            -- A kept item's sale while it is still kept, or a needed one's while it is still
            -- short; once it is not, any other sale.
            local own = (stored.held or stored.kept or stored.needed)
                and itemLock.stands(owner, stored, keptMemo)
            local warning = not own and not (sale and sale.bound)
                and owner:VendorSaleWarning(stored.itemId, stored.qty, stored.vendorTotal,
                    stored.link, sale and sale.quality) or nil
            if own then
                lines[#lines + 1] = itemLock.soldLine(stored)
            elseif warning ~= nil then
                back = true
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
                    -- A WoW Forever version judged by its item's figure: it is any variant's.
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

    -- The callout, from the warnings valued now; hidden, every line cleared, with
    -- none. Answers the figures it shows.
    local function paintWarnings()
        local lines, figures, back = warningLines(owner:VendorVisit())
        local shown = #lines > 0
        callout.parts = shown and lines or nil
        sell.sayTitle(callout)
        say(callout.next, shown and back and (sell.offered()
            and label("VENDOR_WARN_NEXT_BUYBACK", "Buy it back on the Buyback tab.")
            or label("VENDOR_WARN_NEXT", "Buy it back on the merchant's Buyback tab.")) or nil)
        local age, _, single = ageSummary(owner, figures, sell.offered())
        -- Retail and WoW Forever: the minutes alone, so the line says whose they are.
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
        -- The sales that stand: one bought back is counted beside the line instead.
        local standing, back, kept = {}, 0, 0
        for _, sale in ipairs(current and current.open and current.sales or {}) do
            if sale.boughtBack then
                back = back + 1
            else
                standing[#standing + 1] = sale
                kept = kept + sale.total
            end
        end
        -- Retail and WoW Forever say a visit only once it has a sale or a buy-back to state,
        -- in one short clause; the Classic dock keeps its lines.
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
        -- A sale the full history could not keep is still this visit's, and the line
        -- that counts it says so.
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
        -- One reading of the bags for the whole paint: the visit's own, or one walk where
        -- no visit is open.
        local bags = currentBags()
        local read = sell.reading(owner, bags, poolless)
        -- The tab chosen at this showing, by a click or once as the dock opened: it never turns by
        -- itself while it is open.
        local tab = "worth"
        if terse then
            tab = container.view or sell.openingTab(owner, read)
            if call(container, "IsVisible") ~= false then container.view = tab end
        end
        local worth = tab == "worth"
        -- With the history off nothing is recorded, and the list to sell has no press: one
        -- muted line says so under that list, and nothing else does.
        if terse and BBB.VENDOR_HISTORY_ENABLED == false then
            line = nil
            full = (not worth) and TEXT.dockSellNoHistory() or nil
        end
        say(container.visit, line)
        say(container.full, full)
        -- Contained: a raise in another file's read must not cost the sale warnings below.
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
            -- The other list: nothing picked in this one stands for a row of that one. The
            -- list to sell's pick, and what a sale's outcome said over it, wait for its tab.
            if container.tab == "sell" then container.sellPick = container.selectedId end
            container.backPick = tab == "sell" and container.sellPick or nil
            container.tab, container.worth = tab, worth
            call(container.tabs, "Select", tab)
            -- Cleared first, so letting the pick go is not read as the player's new pick.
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
        container.outAlone = false
        local list, priced
        if worth then
            -- With no price pool the list of stacks worth more could never fill: the dock
            -- keeps this visit's line, the reason in the list's place, and the history press.
            container.poolless = poolless
            local unjudged = {}
            if poolless then
                list = {}
            else
                -- With the list to sell offered, a kept item's row is drawn too, after the rest.
                list, unjudged = owner:VendorWorthMoreCarried(20, bags, terse)
            end
            -- Retail and WoW Forever draw each stack after the house's cut, as the list to sell
            -- does: both weigh the auction against the vendor under one Auction heading.
            if terse then
                for _, row in ipairs(list) do row.auctionNet = sell.afterCut(owner, row.auctionTotal) end
            end
            -- A row named by a last sighting, or kept, shows no figure, so no source line dates it.
            priced = {}
            for _, row in ipairs(list) do
                if row.seenUnit == nil and row.kept ~= true then priced[#priced + 1] = row end
            end
            -- The pieces nothing judged: one muted line, and no all-clear while one is carried.
            -- Under the rows it is a line of its own; with no row it stands where the
            -- all-clear would, as the list's own empty sentence.
            local clause = terse and type(unjudged) == "table" and #unjudged > 0
                and TEXT.unpricedVariants(#unjudged) or nil
            container.unpricedAlone = #list == 0 and clause or nil
            say(container.noPool, poolless
                and (terse and TEXT.noPricesShort() or TEXT.dockNoPrices())
                or (container.unpricedAlone == nil and clause) or nil)
            container.unpricedNames = clause and variantRule.names(unjudged) or nil
            container.listHidden = poolless
        else
            -- The list to sell stands on any realm: its junk rows need no price.
            container.poolless = false
            container.unpricedNames, container.unpricedAlone, container.listHidden = nil, nil, false
            list = read.sell()
            -- A kept row draws no auction figure, so no source line dates it.
            priced = {}
            for _, row in ipairs(list) do
                if row.rule == "priced" and row.kept ~= true then priced[#priced + 1] = row end
            end
        end
        call(container.unpricedHover, (container.unpricedNames and not container.unpricedAlone)
            and "Show" or "Hide")
        -- Whether ANY price source is open, asked about an item the player carries:
        -- the quote is nil exactly when none is, whatever the item.
        local anyOpen = #priced > 0
        if not anyOpen and not (poolless and not worth) and callable(owner.ItemPriceQuote) then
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
        else
            -- An empty list says how many stacks a merchant would buy it left, their reasons on
            -- its hover.
            local out = #list == 0 and sell.leftOut(owner, (select(3, read.sell())), bags) or nil
            container.outAlone = out ~= nil and out.n > 0
            container.emptyText = container.outAlone and TEXT.leftOut(out.n) or TEXT.dockSellEmpty()
            say(container.noPool, (poolless and TEXT.dockSellNoPool())
                or (not anyOpen and TEXT.dockSellNoPrices()) or nil)
            -- The Auction column stands for its figures, and for the word that tells outgrown gear
            -- from the goods Sell all takes.
            container.provider.columns = (#priced > 0 or sell.unkeptStacks(list, true) > 0)
                and container.provider.sellColumns or container.provider.junkColumns
        end
        -- Each tab carries its list's count: the worth-more one is the warning's carrier. Its
        -- hover counts the stacks the player locked that the list leaves out. To sell counts
        -- the stacks of its rows not kept, as Sell all does, and its hover what it left.
        if container.tabs ~= nil then
            container.left, container.leftBags = (select(3, read.sell())), bags
            container.lockWorth = poolless and 0 or sell.heldWorth(owner, bags)
            sell.countTabs(container, read)
        end
        -- Retail and WoW Forever leave the tasks to the dock's own press, which then reads Open task
        -- list: a line says them only while Sell gear has that press's place.
        local tasks = nil
        if waiting > 0 and (not terse or saleBar.gearTakesPlace(owner, container, list)) then
            tasks = waiting == 1 and label("VENDOR_DOCK_TASKS_ONE",
                    "Your task list has 1 vendor task, in the Vendor section.")
                or BBB.FormatLabel("VENDOR_DOCK_TASKS",
                    "Your task list has %d vendor tasks, in the Vendor section.", waiting)
        end
        say(container.tasks, tasks)
        -- The heading names the list; an empty list's own state carries the same
        -- words, so the heading steps aside rather than say them twice.
        container.headWanted = #list > 0
        call(container.headRow, container.headWanted and "Show" or "Hide")
        call(container.list, container.listHidden and "Hide" or "Show")
        container.provider:Fill(list)
        container.provider:Fit(worth and "worth" or "sell",
            terse and ((current and current.serial) or 0) or nil)
        if container.list then container.list:SetProvider(container.provider) end
        variantRule.holdAloneHover(container)
        sell.holdOutHover(owner, container)
        container.provider:HoldWords()
        -- A row picked that this fill no longer lists is let go.
        if container.selectedId ~= nil and not container.provider:HasId(container.selectedId)
            and container.list and callable(container.list.SetSelection) then
            local said = container.said
            saleBar.holdUnder(container)
            container.list:SetSelection({})
            container.selectedId = nil
            -- The list may let the row go for what its press was refused for: said on, over what
            -- stands now, until the next press or sale.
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
        -- Only figures on screen now: the priced rows listed and the warnings valued now.
        local figures = {}
        for _, row in ipairs(priced) do figures[#figures + 1] = row end
        for _, warning in ipairs(warned) do figures[#figures + 1] = warning end
        container.figures = figures
        container.afterCut = #priced > 0 and #warned == 0
        local ticking = paintSource()
        -- Ages that tick are moved by the tick below: an open-ended source then has
        -- nothing for the retraction's coarse repaint to do.
        if #figures > 0 and callable(UI.ArmPriceRetraction) then
            UI.ArmPriceRetraction(container, paint, ticking)
        elseif callable(UI.StandDownPriceRetraction) then
            UI.StandDownPriceRetraction(container)
        end
        if ticking then
            -- The tick re-says the ages; a source that closed since repaints it all.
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
        saleBar.paint(owner, container)
        saleBar.fit(container)
        if container.said ~= nil then container.said.fresh = nil end
    end

    function container:Repaint()
        local ok, shown = pcall(self.IsVisible, self)
        if ok and shown == false then
            self.dirty = true
            -- A closed panel's tab counts what waits behind it (BBB:VendorDockWaiting).
            if callable(UI.DockWaitingMoved) then pcall(UI.DockWaitingMoved, "merchant") end
            return false
        end
        self.dirty = nil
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
        -- The next showing chooses its tab again, with nothing picked, measured afresh.
        self.view, self.sellPick, self.batchHold, self.gearHold = nil, nil, nil, nil
        -- The id first: the list's own selection callback then finds nothing changed.
        self.selectedId, self.said, self.footShown = nil, nil, nil
        call(self.list, "SetSelection", {})
        self.provider:ForgetHeld()
        warnUnlessDocked(owner)
    end)
    sell.docks[container] = true
    paint()
    return true
end

-- A change of the tab the dock opens on, from Settings: every dock built turns to it at once
-- (a hidden one when it next shows).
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
-- A price source that opens or closes mid-visit (a live slot, a paste) changes which
-- stacks the list to sell holds, junk withheld for a figure included: it repaints then.
if callable(BBB.RegisterPriceSourcesListener) then
    BBB:RegisterPriceSourcesListener(function()
        if not sell.offered() then return end
        for container in pairs(sell.docks) do pcall(container.Repaint, container) end
    end)
end
-- What is worn decides which bound gear the list offers; a piece put in an equipment set is held off
-- it, and a damaged one until it is repaired, which the guild may pay. None of it moves a thing in
-- the bags, so each change repaints the list. Only where BoundGear.lua loaded; RegisterEvent raises
-- on an event the client does not publish.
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
-- A Keep or Offer again made anywhere (Bag space, the Destroy page) repaints every dock on
-- the next frame, never inside the click it may land in: that click's own refusal stands.
if type(BBB.BagSpace) == "table" and callable(BBB.BagSpace.onKeptChange) then
    BBB.BagSpace.onKeptChange(function()
        if not sell.offered() then return end
        for container in pairs(sell.docks) do call(container, "RepaintSoon") end
    end)
end
-- So does a change of what the character still needs, which moves nothing in the bags.
if callable(BBB.NeedsWatch) then
    BBB:NeedsWatch(function()
        for container in pairs(sell.docks) do call(container, "RepaintSoon") end
    end)
end

--- The merchant dock's surface entry (UI/AHDock.lua's `Dock:AddSurface` contract).
function BBB:VendorDockSurface()
    return {
        tabKey = "VENDOR_DOCK_TAB", tabFallback = TEXT.dockTab(),
        build = function(container) return buildDock(BBB, container) end,
        -- Retail and WoW Forever: the tab row is the pane's first row, in the heading's place.
        headsItself = function() return sell.offered() end,
        contentWidth = function() return UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end,
        contentHeight = function(container)
            -- One height on both tabs: the row the dock's heading took, and the bar's rest
            -- over the plain foot wherever the list to sell's bar can stand.
            if sell.offered() then
                local height = 320 + themeRow("header", 22) + (UI.DOCK_NAV_GAP or 8)
                if BBB.VENDOR_HISTORY_ENABLED ~= false and callable(UI.ActionBarRestHeight) then
                    height = height + math.max(0, UI.ActionBarRestHeight(
                        UI.DOCK_COMPACT_CONTENT_WIDTH or 356, 1) - themeRow("header", 22))
                end
                return height
            end
            -- A dock without the list is as tall as what it still says.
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
