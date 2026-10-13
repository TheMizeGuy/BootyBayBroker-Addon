-- VendorHistory.lua — what this character sold to merchants: every sale, what it
-- fetched, when and where, and what the same items would fetch on the auction house
-- NOW. Owner, 2026-09-25: "the vendor menu doesnt keep a history of items vendored
-- and thats supposed to be the entire point of it its not a task list". This file is
-- that history: the capture, the store, the reads, the Vendor section's History tab,
-- the merchant's companion dock and the warning before (and after) something worth
-- far more on the auction house goes to a vendor.
--
-- ── WHAT IT NEVER DOES ──────────────────────────────────────────────────────
--
-- It never sells, never buys back and never calls the merchant's bulk junk sale: the
-- player sells in Blizzard's own window and buys back on Blizzard's own Buyback tab,
-- and this file only READS what happened. No hook, no protected call, no container
-- write; tests/test_source_guards_logistics.lua bans the sell and buyback tokens here
-- as it does in every logistics file.
--
-- ── HOW A SALE IS SEEN ──────────────────────────────────────────────────────
--
-- Nothing in the client says "the player sold X". A sale is inferred one merchant
-- VISIT at a time, from three readings the client does give:
--
--   * the BUYBACK LIST — Blizzard's own record of this session's last twelve sales,
--     each with the price the merchant paid and the stack's quantity. A new entry
--     prices a sale by Blizzard's own figure. This is the primary evidence, and never
--     the only one: an entry is recorded only once this visit saw its stack leave the
--     bags (it waits for the drop, and is unconfirmed at the close without one), so a
--     list the client reorders or refills in place cannot record an older sale again.
--   * the CARRIED BAGS, by item and variant — a stack that left explains a buyback
--     entry, and names the item where the client gives the entry only a name.
--   * the MONEY — the only evidence left for a sale the buyback list cannot show
--     (more than twelve sold at once, or a client without the buyback getters): a
--     drop from the bags counts as a sale only when the money gained is EXACTLY what
--     a vendor pays for it. Anything else that left the bags — food eaten, an item
--     destroyed, a quest turned in, a sale mixed with a repair — is not recorded, and
--     is counted as unconfirmed for the visit rather than guessed at. A sale is never
--     recorded at zero.
--
-- A visit opens at MERCHANT_SHOW with the three readings as its baseline and settles
-- on MERCHANT_UPDATE, BAG_UPDATE_DELAYED and PLAYER_MONEY, on a private unnamed frame
-- (AceEvent keeps one callback per event per addon, and Gold.lua, Bags.lua and the
-- location sweep already hold those). A buyback — an entry leaving the list — marks
-- the matching sale "bought back" rather than deleting it. Everything is local: the
-- history is never uploaded, and it books no ledger row, so the ledger and dashboard
-- totals are exactly what they were.
--
-- ── THE STORES ──────────────────────────────────────────────────────────────
--
-- Both in the per-character file (`BootyBayBrokerCharDB`), billed in Collectors.lua's
-- LOCAL-FIRST block, never read by the helper:
--
--   vendorHistory = { v = 1, nextVisit = <n>, refused = <n>, names = { ... },
--       merchants = { ... }, rows = { "<at>,<itemId>,<variant>,<qty>,<unit>,<total>,
--       <quality>,<flags>,<visit>,<merchantIdx>,<nameIdx>", ... } }
--     PLAYER HISTORY, never evicted: at most BBB.VENDOR_HISTORY_MAX rows; item names
--     interned at most BBB.VENDOR_HISTORY_MAX_NAMES (64 bytes each) and merchants at
--     most BBB.VENDOR_HISTORY_MAX_MERCHANTS (48 bytes each). At the cap a new sale is
--     NOT recorded, `refused` counts how many were not, and the view says so in a
--     sentence. The player makes room by clearing the sales older than a range, or
--     all of them (`BBB:VendorHistoryClear`), never the addon on its own. `flags`: 1
--     the stack was bound, 2 bought back, 4 priced from the item's own vendor value
--     (the money path) rather than from the buyback list.
--   vendorPrices = { v = 1, prices = { [<itemId>] = "<copper>:<at>" } }
--     RE-CREATABLE: what a merchant charges for one of an item it sells, at most
--     BBB.VENDOR_PRICES_MAX items, captured whenever a merchant's list is read and
--     the oldest dropped first. Crafting reads it (`BBB:VendorPriceFor`).
--
-- No market price is ever saved: the auction-house column is read at display time.
--
-- ── THE PRICE FENCE ─────────────────────────────────────────────────────────
--
-- tests/support/price_fence.lua allows THIS file to read prices at the QUOTE tier,
-- and only for items the player's own history or bags hold — never an item looked up
-- by name. Every figure goes through `BBB:ItemUnitValue` (the owner's value rule: the
-- cheapest current min buyout, else the market value), names its source and age with
-- `BBB:PriceAgeText`, and vanishes when the window closes (`UI.ArmPriceRetraction`) or
-- the kill switch is off. The vendor figures are the player's own money and always
-- show. VendorAdapter.lua, Logistics.lua and UI/ViewLedger.lua stay off the list.

local ADDON_NAME, BBB = ...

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
local NAME_BYTES = 64
local MERCHANT_BYTES = 48
-- Blizzard's buyback list holds this session's last twelve sales.
local BUYBACK_WINDOW = 12
local MAX_SLOTS = 4096
local MAX_MERCHANT_ROWS = 512

-- The warning (the accepted default): worth five times the vendor price on the
-- auction house, AND at least one gold more for the stack.
local WARN_RATIO = 5
local WARN_MIN_GAIN = 10000
BBB.VENDOR_WARN_RATIO = WARN_RATIO
BBB.VENDOR_WARN_MIN_GAIN = WARN_MIN_GAIN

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
    if callable(isSecret) then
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
    if type(ns) == "table" and callable(ns.GetItemInfo) then return ns.GetItemInfo end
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

--- What a vendor pays for one of `itemId` on this client (the item data's own
--- figure), or nil where the client has not cached it. 0 means it cannot be sold.
function BBB:VendorSellValue(itemId)
    local _, _, sellPrice = itemFacts(tonumber(itemId))
    if sellPrice == nil or sellPrice ~= sellPrice or sellPrice < 0 then return nil end
    return math.floor(sellPrice)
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

-- One persisted whole-number cell. `%.0f`, NEVER `%d` (issue #484, Ledger.lua's
-- `token` and Scanner.lua's packed writer give the same rule): PUC 5.1's `%d` casts
-- through a C `long`, 32 bits on Windows WoW, and wraps past 2^31, so a sale of
-- 214,748g or more, or a merchant price past it (Retail's 5,000,000g Brutosaur), was
-- written negative and fell out of every read below. `%.0f` spells an integral
-- number exactly to 2^53 on every build, and reads back through the same
-- `tonumber` and `%d+` patterns a `%d` cell always did. Zero is spelled by hand: a -0
-- would come out "-0", which the price pattern does not read.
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
        visit = whole(f[9], 0, 2 ^ 31), merchant = whole(f[10], 0, 1000),
        name = whole(f[11], 0, 100000),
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

--- A surface asks to be told when the history or the visit changes. `fn` is called
--- with no arguments; a raise costs that listener, never the capture.
function BBB:VendorHistoryListen(fn)
    if callable(fn) then listeners[#listeners + 1] = fn end
end

local function announce()
    for _, fn in ipairs(listeners) do pcall(fn) end
end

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
            return tonumber(info.price), tonumber(info.stackCount), info.hasExtendedCost
        end
    end
    if callable(_G.GetMerchantNumItems) and callable(_G.GetMerchantItemInfo) then
        return function(index)
            local ok, name, _, price, quantity, _, _, _, extendedCost =
                guarded(_G.GetMerchantItemInfo, index)
            if not ok or name == nil then return nil end
            return tonumber(price), tonumber(quantity), extendedCost
        end
    end
    return nil
end

-- Record what the open merchant charges for the items it sells for gold. A row that
-- also costs a currency is skipped: its gold figure is not the whole price.
local function recordMerchantPrices(self)
    local read = merchantReader()
    if read == nil or not callable(_G.GetMerchantItemLink) then return 0 end
    local okCount, count = guarded(_G.GetMerchantNumItems)
    count = okCount and positive(count) or 0
    if count == 0 then return 0 end
    local now = serverNow(self)
    if now == nil then return 0 end
    local store = pricesStore(true)
    if store == nil then return 0 end
    local written = 0
    for index = 1, math.min(count, MAX_MERCHANT_ROWS) do
        local price, stack, extended = read(index)
        local okLink, link = guarded(_G.GetMerchantItemLink, index)
        local id = okLink and BBB.Containers.ParseItemLink(readable(link)) or nil
        if id ~= nil and positive(price) and not extended then
            local unit = math.floor(price / math.max(1, positive(stack) or 1) + 0.5)
            if unit > 0 then
                store.prices[id] = cell(unit) .. ":" .. cell(now)
                written = written + 1
            end
        end
    end
    -- Bounded, the oldest reading first: a cache the merchant writes again on the
    -- player's next visit.
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_PRICES_MAX, 300)))
    local held = 0
    for _ in pairs(store.prices) do held = held + 1 end
    while held > cap do
        local oldestId, oldestAt = nil, nil
        for id, value in pairs(store.prices) do
            local at = type(value) == "string" and tonumber(value:match(":(%d+)$")) or 0
            if oldestAt == nil or at < oldestAt then oldestId, oldestAt = id, at end
        end
        if oldestId == nil then break end
        store.prices[oldestId] = nil
        held = held - 1
    end
    return written
end

--- What a merchant last charged THIS character for one of `itemId`, and when that
--- was read: `copper, at`, or nil for an item no merchant has been seen selling.
--- Crafting's vendor source for reagents a merchant sells.
function BBB:VendorPriceFor(itemId)
    local store = pricesStore(false)
    local id = tonumber(itemId)
    if store == nil or id == nil then return nil end
    local value = store.prices[id]
    if type(value) ~= "string" then return nil end
    local copper, at = value:match("^(%d+):(%d+)$")
    copper, at = tonumber(copper), tonumber(at)
    if copper == nil or copper <= 0 then return nil end
    return copper, at
end

-- ── The client reads a visit is built from ──────────────────────────────────

local function containerApi()
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.GetContainerNumSlots)
        and callable(ns.GetContainerItemInfo) then
        return { slots = ns.GetContainerNumSlots, info = ns.GetContainerItemInfo, struct = true }
    end
    if callable(_G.GetContainerNumSlots) and callable(_G.GetContainerItemInfo) then
        return { slots = _G.GetContainerNumSlots, info = _G.GetContainerItemInfo, struct = false }
    end
    return nil
end

local function carriedBags()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, count do bags[#bags + 1] = i end
    if containers.hasReagentBag() then
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and containers.containerIndex(bagIndex.ReagentBag) or nil
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

local function slotCount(api, bag)
    local ok, n = guarded(api.slots, bag)
    n = ok and tonumber(n) or 0
    if not n or n ~= n or n < 0 or n > MAX_SLOTS then return 0 end
    return math.floor(n)
end

-- One carried slot: its item, variant, count, name (from the link), quality, and
-- whether it is bound or has no value. nil for an empty or unreadable slot.
local function readSlot(api, bag, slot)
    local count, link, quality, bound, noValue, itemId
    if api.struct then
        local ok, info = pcall(api.info, bag, slot)
        if not ok or type(info) ~= "table" then return nil end
        count, link, quality = info.stackCount, info.hyperlink, info.quality
        bound, noValue, itemId = info.isBound, info.hasNoValue, info.itemID
    else
        local ok, texture, itemCount, _, q, _, _, hyperlink, _, nv, id, isBound =
            pcall(api.info, bag, slot)
        if not ok or texture == nil then return nil end
        count, link, quality, noValue, itemId, bound = itemCount, hyperlink, q, nv, id, isBound
    end
    link = readable(link)
    local id, variant, representable = BBB.Containers.ParseItemLink(link)
    id = id or tonumber(itemId)
    if id == nil then return nil end
    local key = "i:" .. id
    if variant and representable then key = key .. ":" .. variant end
    -- The client's own cached name first, for the history to show, and the link's
    -- bracketed text beside it: a buyback entry that carries only a name is matched
    -- against either.
    local linkName = link and link:match("|h%[(.-)%]|h") or nil
    return {
        id = id, variant = (representable and variant) or 0, key = key,
        count = math.max(0, math.floor(tonumber(count) or 0)),
        name = itemFacts(id) or linkName, linkName = linkName,
        quality = tonumber(quality), bound = bound == true, noValue = noValue == true,
        bag = bag, slot = slot,
    }
end

-- The carried bags, one walk: per key the total and the facts a sale is recorded
-- with, and a name -> key index for a buyback entry that carries only a name.
local function snapshotBags()
    local api = containerApi()
    local out = { byKey = {}, byName = {} }
    if api == nil then return out end
    for _, bag in ipairs(carriedBags()) do
        for slot = 1, slotCount(api, bag) do
            local record = readSlot(api, bag, slot)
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
    return out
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
            list[#list + 1] = entry
        end
    end
    return list
end

local function sameEntry(a, b)
    if a == nil or b == nil then return false end
    if a.qty ~= b.qty or a.price ~= b.price then return false end
    if a.itemId ~= nil and b.itemId ~= nil then return a.itemId == b.itemId end
    return a.name == b.name
end

-- What changed in the buyback list: the entries added (sales) and removed (buybacks),
-- or nil where the change cannot be read with confidence — then nothing is recorded
-- from it and the baseline simply moves on.
--
-- The list is Blizzard's FIFO: a sale appends, and at twelve the oldest scrolls off
-- the front. A buyback removes one entry from anywhere.
--
-- A full list in which NOTHING of the last reading survives in place is not read as
-- twelve new sales: that match is trivially true of any two lists, so it is the least
-- confident reading there is (a client that replaces a slot in place, rather than
-- shifting, would produce exactly that). It answers nil, and whatever left the bags
-- is proved by the money at the visit's close instead.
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
        visit.merchantIndex = intern(store.merchants,
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 64)),
            visit.merchant, MERCHANT_BYTES)
    end
    local flags = 0
    if sale.bound then flags = withFlag(flags, FLAG_BOUND) end
    if sale.byItemValue then flags = withFlag(flags, FLAG_ITEM_VALUE) end
    local row = {
        at = at, itemId = sale.itemId, variant = sale.variant or 0, qty = sale.qty,
        unit = math.floor(sale.total / sale.qty), total = sale.total,
        quality = sale.quality or 0, flags = flags,
        visit = visit and visit.ordinal or 0,
        merchant = visit and visit.merchantIndex or 0,
        name = intern(store.names, math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_NAMES, 400)),
            sale.name, NAME_BYTES),
    }
    store.rows[#store.rows + 1] = packRow(row)
    return #store.rows
end

-- One proved sale. The visit's own bookkeeping and the warning come first and never
-- hang on the store: a history at its cap still warns about a sale worth far more on
-- the auction house, and the merchant dock still says what this visit sold — and that
-- the history could not keep it. Answers the row's index, or nil where the store
-- refused it.
local function recordSale(self, sale)
    if BBB.VENDOR_HISTORY_ENABLED == false then return nil end
    local index, why = writeRow(self, sale)
    if index ~= nil then
        session[#session + 1] = { index = index, itemId = sale.itemId, name = sale.name,
            entryName = sale.entryName, qty = sale.qty, total = sale.total }
        while #session > BUYBACK_WINDOW do table.remove(session, 1) end
    end
    if visit ~= nil then
        local made = { index = index, itemId = sale.itemId, qty = sale.qty,
            total = sale.total, bound = sale.bound, name = sale.name,
            entryName = sale.entryName }
        visit.sales[#visit.sales + 1] = made
        visit.proceeds = visit.proceeds + sale.total
        if index == nil and why == "full" then visit.unrecorded = visit.unrecorded + 1 end
        local warning = not sale.bound and self:VendorSaleWarning(sale.itemId, sale.qty,
            sale.total) or nil
        if warning ~= nil then
            warning.name = sale.name
            -- The sale it is about, so a buyback of that sale takes the warning with
            -- it (round-1 hunt LOGI-06).
            warning.sale = made
            visit.warnings[#visit.warnings + 1] = warning
            if callable(self.Print) then
                local text = self:VendorWarningText(warning, true)
                if text then pcall(self.Print, self, text) end
            end
        end
    end
    return index
end

-- Whether a buyback entry and a recorded sale are the same sale: quantity and price,
-- and the item by the client's own id where the entry carries one, by name otherwise.
local function entryNamesSale(entry, sale)
    if entry.qty ~= sale.qty or entry.price ~= sale.total then return false end
    if entry.itemId ~= nil then return sale.itemId == entry.itemId end
    return entry.name ~= nil and (sale.name == entry.name or sale.entryName == entry.name)
end

-- Whether stored row `row` is the sale `entry` names, and not already bought back.
local function rowNamedBy(store, row, entry)
    if row == nil or hasFlag(row.flags, FLAG_BOUGHT_BACK) then return false end
    if row.qty ~= entry.qty or row.total ~= entry.price then return false end
    if entry.itemId ~= nil then return row.itemId == entry.itemId end
    if entry.name == nil then return false end
    local stored = store.names and row.name > 0 and store.names[row.name] or nil
    return stored == entry.name or itemFacts(row.itemId) == entry.name
end

-- The newest stored row, among the last MATCH_ROWS, that `entry` names and `claimed`
-- does not hold, or nil.
local function newestRowFor(store, entry, claimed)
    local first = math.max(1, #store.rows - MATCH_ROWS + 1)
    for index = #store.rows, first, -1 do
        if not (claimed and claimed[index])
            and rowNamedBy(store, unpackRow(store.rows[index]), entry) then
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

local function flagBoughtBack(store, index)
    local row = unpackRow(store.rows[index])
    if row == nil or hasFlag(row.flags, FLAG_BOUGHT_BACK) then return false end
    row.flags = withFlag(row.flags, FLAG_BOUGHT_BACK)
    store.rows[index] = packRow(row)
    if visit ~= nil then
        visit.boughtBack = visit.boughtBack + 1
        -- This visit's own sale of that row stops counting as sold, and its warning
        -- stops asking the player to buy back what they just did (round-1 hunt
        -- LOGI-06).
        for _, sale in ipairs(visit.sales) do
            if sale.index == index then sale.boughtBack = true end
        end
    end
    return true
end

-- Mark the sale a buyback took back: the newest of this session's recorded sales the
-- entry names, or — for a sale made before a /reload, which the client's list kept —
-- the newest stored row it names. A sale this session made and never recorded is
-- never matched to an older row that merely looks like it.
local function markBoughtBack(entry)
    local store = historyStore(false)
    if store == nil then return false end
    for i = #session, 1, -1 do
        local sale = session[i]
        if entryNamesSale(entry, sale) and flagBoughtBack(store, sale.index) then
            table.remove(session, i)
            return true
        end
    end
    -- A sale this visit made that the full history could not keep has no row to
    -- flag, and is still this visit's sale bought back.
    if visit ~= nil then
        for i = #visit.sales, 1, -1 do
            local sale = visit.sales[i]
            if sale.index == nil and not sale.boughtBack and entryNamesSale(entry, sale) then
                sale.boughtBack = true
                visit.boughtBack = visit.boughtBack + 1
                return true
            end
        end
    end
    if takeFrom(inherited, entry) then
        local index = newestRowFor(store, entry)
        if index ~= nil then return flagBoughtBack(store, index) end
    end
    return false
end

-- The buyback list as last read: the live one while a merchant is open (or where no
-- visit was made yet this session), the visit's last reading once it closed.
local function lastBuyback()
    if visit ~= nil and not visit.open then return visit.buyback end
    return readBuyback() or (visit and visit.buyback) or nil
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

-- One buyback entry, taken as a sale ONLY with the proof: this visit saw its stack
-- leave the bags. Answers true where the entry is settled (recorded, or refused for
-- good), false where its drop has not been seen yet — the entry is then held and
-- tried again at the next reading, and at the visit's close it is unconfirmed rather
-- than recorded. An entry the client can reorder or replace is never, on its own, a
-- sale.
local function takeEntry(self, entry)
    local key = keyForEntry(entry)
    local pending = key and visit.pending[key] or 0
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
        itemId = id, variant = held and held.variant or 0, qty = entry.qty,
        total = entry.price, quality = held and held.quality or nil,
        bound = held and held.bound or false, name = (held and held.name) or entry.name,
        entryName = entry.name,
    })
    visit.recorded = visit.recorded + entry.price
    return true
end

-- The money path: every stack that left and no buyback entry explained is recorded
-- at the item's own vendor value, if and only if the money gained this visit that no
-- recorded sale accounts for is EXACTLY what the vendor pays for them. Anything short
-- of exact is not a sale this file can prove.
local function reconcile(self, final)
    local pendingQty, candidate, priced = 0, 0, true
    for key, qty in pairs(visit.pending) do
        if qty > 0 then
            pendingQty = pendingQty + qty
            local held = visit.seen[key]
            local unit = held and held.id and self:VendorSellValue(held.id) or nil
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
    if priced and candidate > 0 and gained == candidate then
        for key, qty in pairs(visit.pending) do
            if qty > 0 then
                local held = visit.seen[key]
                local unit = self:VendorSellValue(held.id)
                recordSale(self, { itemId = held.id, variant = held.variant, qty = qty,
                    total = unit * qty, quality = held.quality, bound = held.bound,
                    name = held.name, byItemValue = true })
                visit.recorded = visit.recorded + unit * qty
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

-- One settle: compare what the client says now with the visit's last reading.
local function settle(self, final)
    if visit == nil or not visit.open then return end
    local bags = snapshotBags()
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
            local expected = visit.expected[key] or 0
            local take = math.min(expected, drop)
            visit.expected[key] = expected - take
            if drop - take > 0 then visit.pending[key] = (visit.pending[key] or 0) + drop - take end
        end
    end
    visit.bags = bags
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
                if not takeFrom(visit.candidates, entry) then markBoughtBack(entry) end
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
    announce()
end

local function openVisit(self)
    if BBB.VENDOR_HISTORY_ENABLED == false then
        visit = nil
        return
    end
    local bags = snapshotBags()
    local seen = {}
    for key, held in pairs(bags.byKey) do seen[key] = held end
    local byName = {}
    for name, key in pairs(bags.byName) do byName[name] = key end
    visit = {
        open = true, openedAt = serverNow(self), merchant = merchantText(),
        openMoney = money(), bags = bags, seen = seen, byName = byName,
        buyback = readBuyback(), pending = {}, expected = {}, candidates = {}, sales = {},
        warnings = {}, proceeds = 0, recorded = 0, buybackCost = 0, boughtBack = 0,
        unconfirmed = 0, unrecorded = 0,
    }
    -- The first reading this session: whatever it holds was sold before a /reload.
    if inherited == nil then
        inherited = {}
        for i, entry in ipairs(visit.buyback or {}) do inherited[i] = entry end
    end
    pcall(recordMerchantPrices, self)
    announce()
end

local function closeVisit(self)
    if visit == nil or not visit.open then return end
    settle(self, true)
    visit.open = false
    announce()
end

-- ── The warning before a sale ───────────────────────────────────────────────
--
-- The owner asked for "a warning before vendoring something worth 5x more", and the
-- merchant dock that lists those stacks ships closed on the legacy house. So the
-- warning is said in chat as well, whatever the dock shows: at the merchant's opening,
-- one line per carried stack worth five times its vendor price on the auction house
-- (the largest gains first, at most BEFORE_LINES, then one line counting the rest),
-- and afterwards only for an item that comes into the bags while the merchant is
-- open. Each item is valued once per merchant visit, so selling does not re-read every
-- price in the bags. The history's own switch does not silence it: it is a warning,
-- not a record.
local BEFORE_LINES = 3
local looked = nil      -- the items valued at the merchant open now, or nil
local worthMore         -- assigned with the reads below

local function warnBefore(self)
    if looked == nil or not callable(self.Print) or worthMore == nil then return end
    local list = worthMore(self, nil, looked)
    for i = 1, math.min(#list, BEFORE_LINES) do
        local text = self:VendorWarningText(list[i], false)
        if text then pcall(self.Print, self, text) end
    end
    local more = #list - BEFORE_LINES
    if more == 1 then
        pcall(self.Print, self, label("VENDOR_WARN_BEFORE_MORE_ONE",
            "1 more item in your bags is worth five times its vendor price on the auction house; open the Vendor panel beside the merchant to see it."))
    elseif more > 1 then
        pcall(self.Print, self, BBB.FormatLabel("VENDOR_WARN_BEFORE_MORE",
            "%d more items in your bags are worth five times their vendor price on the auction house; open the Vendor panel beside the merchant to see them all.",
            more))
    end
end

-- The private frame. Created at load so capture needs no Init of its own and no
-- slot in Core's wiring; each registration is its own pcall, because RegisterEvent
-- raises on an event the client does not publish.
local CAPTURE_EVENTS = { "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE",
    "BAG_UPDATE_DELAYED", "PLAYER_MONEY" }

local function onCaptureEvent(event)
    if event == "MERCHANT_SHOW" then
        openVisit(BBB)
        looked = {}
        pcall(warnBefore, BBB)
    elseif event == "MERCHANT_CLOSED" then
        looked = nil
        closeVisit(BBB)
    else
        if visit ~= nil and visit.open then
            if event == "MERCHANT_UPDATE" then pcall(recordMerchantPrices, BBB) end
            settle(BBB, false)
        end
        if event == "BAG_UPDATE_DELAYED" and looked ~= nil then pcall(warnBefore, BBB) end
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

--- The recorded sales, NEWEST FIRST, as fresh tables: `index`, `at`, `itemId`,
--- `itemKey`, `variant`, `qty`, `unitCopper`, `totalCopper`, `quality`, `bound`,
--- `boughtBack`, `byItemValue`, `visit`, `merchant` (text or nil), `name` (or nil
--- while the client has not cached the item). `filter`: `since` (epoch seconds) and
--- `itemId`.
function BBB:VendorHistoryRows(filter)
    local out = {}
    local store = historyStore(false)
    if store == nil then return out end
    local since = type(filter) == "table" and tonumber(filter.since) or nil
    local only = type(filter) == "table" and tonumber(filter.itemId) or nil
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
                name = itemNameFor(store, row),
            }
        end
    end
    return out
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

-- This session's bookkeeping, pointed at the rows' new places after a clear:
-- `moved[old]` is a kept row's new index, and a row with no entry is gone. A session
-- sale whose row went has nothing left to mark bought back, so it leaves the session;
-- the visit's copy keeps the sale and loses the index, as one the history no longer
-- holds. The open visit's merchant is interned again, so its next sale names it.
local function afterClear(store, moved)
    local kept = {}
    for _, sale in ipairs(session) do
        local index = sale.index and moved[sale.index] or nil
        if index ~= nil then
            sale.index = index
            kept[#kept + 1] = sale
        end
    end
    session = kept
    if visit == nil then return end
    for _, sale in ipairs(visit.sales) do
        if sale.index ~= nil then sale.index = moved[sale.index] end
    end
    if visit.open and visit.ordinal ~= nil then
        visit.merchantIndex = intern(store.merchants,
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 64)),
            visit.merchant, MERCHANT_BYTES)
    end
end

--- Forget recorded sales on this character: the ones sold before `before` (epoch
--- seconds), keeping every later one, or all of them for nil. The player's own press,
--- behind a confirmation; the merchant prices and the ledger are untouched. A full
--- history records again once this makes room, so the count of sales it could not
--- keep is spent. Answers true and how many were forgotten, or false where there is
--- no history to clear.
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
    local nameCap = math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_NAMES, 400))
    local merchantCap = math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 64))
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

--- The visit in progress, or the last one this session: `open`, `merchant`, `sales`
--- (this visit's proved sales, oldest first; `index` is nil on one the history could
--- not keep, `boughtBack` true on one the player bought back), `proceeds` (every
--- sale's, bought back or not), `boughtBack`, `unconfirmed` (units that left the bags
--- and could not be proved sold), `unrecorded` (proved sales a full history refused)
--- and `warnings` (as they stood at each sale, the bought-back sales' left out: a
--- surface re-values them before showing any). nil before the first merchant this
--- session.
function BBB:VendorVisit()
    if visit == nil then return nil end
    local sales = {}
    for i, sale in ipairs(visit.sales) do
        sales[i] = { index = sale.index, itemId = sale.itemId, qty = sale.qty,
            total = sale.total, bound = sale.bound, name = sale.name,
            boughtBack = sale.boughtBack == true }
    end
    -- A warning whose sale was bought back is no longer this visit's to say.
    local warnings = {}
    for _, warning in ipairs(visit.warnings) do
        if not (type(warning.sale) == "table" and warning.sale.boughtBack) then
            warnings[#warnings + 1] = warning
        end
    end
    return {
        open = visit.open, merchant = visit.merchant, sales = sales,
        proceeds = visit.proceeds, boughtBack = visit.boughtBack,
        unconfirmed = visit.unconfirmed, unrecorded = visit.unrecorded or 0,
        warnings = warnings,
    }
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

--- What `qty` of `itemId` would fetch on the auction house now, through the owner's
--- value rule: `total, unit, basis, quote`, or nil where no source prices it (and
--- nil everything where no price source is open at all). A figure whose source and
--- age cannot be stated is no figure: it answers nil like an unpriced item.
function BBB:VendorAuctionValue(itemId, qty)
    if not callable(self.ItemUnitValue) then return nil end
    local unit, basis, quote = self:ItemUnitValue(itemId)
    if unit == nil or figureAge(self, quote, basis) == nil then return nil, nil, nil, quote end
    return unit * math.max(1, math.floor(tonumber(qty) or 1)), unit, basis, quote
end

--- The warning: `qty` of `itemId` sold (or about to be sold) for `vendorTotal`
--- would fetch at least five times that on the auction house, AND at least one gold
--- more. Answers `{ itemId, qty, auctionTotal, vendorTotal, unit, basis, quote }`,
--- or nil. `vendorTotal` defaults to the item's own vendor value.
function BBB:VendorSaleWarning(itemId, qty, vendorTotal)
    local id = tonumber(itemId)
    qty = math.max(1, math.floor(tonumber(qty) or 1))
    if id == nil then return nil end
    if vendorTotal == nil then
        local unit = self:VendorSellValue(id)
        vendorTotal = unit and unit * qty or nil
    end
    vendorTotal = tonumber(vendorTotal)
    if vendorTotal == nil or vendorTotal <= 0 then return nil end
    local total, unit, basis, quote = self:VendorAuctionValue(id, qty)
    if total == nil then return nil end
    if total >= WARN_RATIO * vendorTotal and total - vendorTotal >= WARN_MIN_GAIN then
        return { itemId = id, qty = qty, auctionTotal = total, vendorTotal = vendorTotal,
            unit = unit, basis = basis, quote = quote }
    end
    return nil
end

-- The carried stacks worth warning about, largest gain first, at most `limit` (all
-- of them for nil). `looked`, where given, is the set of items already valued this
-- merchant visit: those are skipped, and every item valued here joins it.
worthMore = function(self, limit, looked)
    local out = {}
    local bags = snapshotBags()
    local byId = {}
    for _, held in pairs(bags.byKey) do
        -- Stack by stack: one bound stack of an item says nothing about the others.
        for _, slot in ipairs(held.slots) do
            if not slot.bound and not slot.noValue
                and not (looked and looked[held.id]) then
                local entry = byId[held.id]
                if entry == nil then
                    entry = { itemId = held.id, qty = 0, name = held.name }
                    byId[held.id] = entry
                end
                entry.qty = entry.qty + slot.count
            end
        end
    end
    for id, entry in pairs(byId) do
        if looked then looked[id] = true end
        local warning = self:VendorSaleWarning(id, entry.qty)
        if warning ~= nil then
            warning.name = entry.name or itemFacts(id)
            out[#out + 1] = warning
        end
    end
    table.sort(out, function(a, b)
        local ga, gb = a.auctionTotal - a.vendorTotal, b.auctionTotal - b.vendorTotal
        if ga ~= gb then return ga > gb end
        return a.itemId < b.itemId
    end)
    if limit ~= nil then
        local cap = math.max(1, math.floor(tonumber(limit) or 20))
        for i = #out, cap + 1, -1 do out[i] = nil end
    end
    return out
end

--- The carried stacks the warning would fire for if they were sold: unbound items a
--- vendor buys, worth five times their vendor price and at least a gold more on the
--- auction house now. Largest gain first, at most `limit` (default 20). A read of the
--- player's own bags, never an item looked up by name.
function BBB:VendorWorthMoreCarried(limit)
    return worthMore(self, tonumber(limit) or 20)
end

--- The warning as a sentence. `after` says it about a sale already made, with the
--- Buyback pointer; otherwise it is the warning before the sale. The figure names
--- its source and age.
function BBB:VendorWarningText(warning, after, icons)
    if type(warning) ~= "table" then return nil end
    local name = warning.name or itemFacts(warning.itemId)
        or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", warning.itemId)
    -- Coin textures where a frame draws the sentence, the coin letters in chat.
    local format = (icons and callable(self.FormatMoneyIcons)) and self.FormatMoneyIcons
        or self.FormatMoney
    local worth = callable(format) and format(self, warning.auctionTotal) or nil
    local paid = callable(format) and format(self, warning.vendorTotal) or nil
    if worth == nil or paid == nil then return nil end
    local age = figureAge(self, warning.quote, warning.basis)
    local text
    if after then
        text = BBB.FormatLabel("VENDOR_WARN_SOLD",
            "You sold %s for %s; it is worth %s on the auction house now. Buy it back on the merchant's Buyback tab.",
            name, paid, worth)
    else
        text = BBB.FormatLabel("VENDOR_WARN_BEFORE",
            "%s: a vendor pays %s, the auction house %s now. Sell it there instead.",
            name, paid, worth)
    end
    if age ~= nil then
        text = BBB.FormatLabel("VENDOR_WARN_WITH_AGE", "%s (%s)", text, age)
    end
    return text
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE VIEW HALF — the History tab, and the merchant's companion dock
-- ════════════════════════════════════════════════════════════════════════════
--
-- Logistics.lua hosts the Vendor section and its Task list tab; the History tab and
-- the merchant dock are built here, because they show auction values and this is the
-- file the price fence lets read them. The vendor figures are the player's own money
-- and always show; every auction figure names its source and age and is gone when
-- the price window closes or the kill switch is off.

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
    emptyBecause = function()
        return label("VENDOR_EMPTY_BECAUSE",
            "Sell something to a merchant the usual way and it is listed here, with what it would fetch on the auction house now.")
    end,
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
        return label("VENDOR_VALUES_CLOSED",
            "No auction prices are open right now, so the Auction now column is empty.")
    end,
    boughtBack = function() return label("VENDOR_BOUGHT_BACK", "Bought back") end,
    bound = function() return label("VENDOR_BOUND", "Bound") end,
    colNote = function() return label("VENDOR_COL_NOTE", "Note") end,
    buybackPointer = function()
        return label("VENDOR_BUYBACK_POINTER",
            "It is still in this session's buyback list: buy it back on the merchant's Buyback tab.")
    end,
    clearNoneOlder = function() return label("VENDOR_CLEAR_NONE_OLDER", "No older sales") end,
    clearAllOne = function() return label("VENDOR_CLEAR_ALL_ONE", "Clear the 1 sale") end,
    clearOlderOne = function() return label("VENDOR_CLEAR_OLDER_ONE", "Clear 1 older sale") end,
    clearTip = function()
        return label("VENDOR_CLEAR_TIP",
            "Clears the sales older than the range chosen above and keeps the ones listed. With All chosen, it clears them all.")
    end,
    clearNoneWhy = function()
        return label("VENDOR_CLEAR_NONE_WHY",
            "Every sale kept is inside this range. Choose a shorter range to clear the older ones.")
    end,
    openHistory = function() return label("VENDOR_OPEN_HISTORY", "Open history") end,
    dockTab = function() return label("VENDOR_DOCK_TAB", "Vendor") end,
    dockWorthMore = function()
        return label("VENDOR_DOCK_WORTH_MORE", "Worth more on the auction house")
    end,
    dockNothingWorth = function()
        return label("VENDOR_DOCK_NOTHING_WORTH",
            "Nothing in your bags is worth five times its vendor price on the auction house right now.")
    end,
    dockNoPrices = function()
        return label("VENDOR_DOCK_NO_PRICES",
            "No auction prices are open right now, so nothing can be checked before you sell.")
    end,
}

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

-- The time a sale is shown with: the player's own clock, its day in the player's own
-- language — the Dashboard's short date, each month a locale key holding the whole
-- date, day included — and the relative age where the client has no date formatter.
-- A bare "09-04" read as 9 April to every reader whose dates put the day first
-- (round-1 hunt LOCALE-07). The keys are the Dashboard's (UI/ViewDashboard.lua), and
-- each resolver carries its literal key and fallback, the shape the locale scanner
-- reads.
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
    local month = tonumber(formatDate("%m", at))
    local day, clock = formatDate("%d", at), formatDate("%H:%M", at)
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

local function ageSummary(self, figures)
    local groups, order = {}, {}
    local firstStamp, single = nil, true
    for _, figure in ipairs(figures or {}) do
        local quote, market = figure.quote, figure.basis == "market"
        local source = type(quote) == "table"
            and (market and quote.marketSource or quote.source) or nil
        if source ~= nil then
            local kind = tostring(source) .. ((not market and quote.fromScan == true)
                and ":scan" or "")
            local asOf = tonumber(market and quote.marketAsOf or quote.asOf)
            local stamp = kind .. "@" .. tostring(asOf)
            if firstStamp == nil then
                firstStamp = stamp
            elseif stamp ~= firstStamp then
                single = false
            end
            local group = groups[kind]
            if group == nil then
                groups[kind] = { figure = figure, asOf = asOf }
                order[#order + 1] = kind
            elseif asOf ~= nil and (group.asOf == nil or asOf < group.asOf) then
                group.figure, group.asOf = figure, asOf
            end
        end
    end
    local parts, ticking = {}, false
    for _, kind in ipairs(order) do
        local figure = groups[kind].figure
        if callable(self.PriceAgeText) then
            local ok, text, tick = pcall(self.PriceAgeText, self, figure.quote,
                figure.basis == "market" and "market" or nil)
            if ok and type(text) == "string" and text ~= "" then
                parts[#parts + 1] = text
                if tick then ticking = true end
            end
        end
    end
    if #parts == 0 then return nil, false, single end
    return table.concat(parts, "; "), ticking, single
end

-- Whether one figure's age counts seconds (a WoW Forever figure).
local function figureTicks(self, quote, basis)
    if not callable(self.PriceAgeText) or type(quote) ~= "table" then return false end
    local ok, _, tick = pcall(self.PriceAgeText, self, quote,
        basis == "market" and "market" or nil)
    return ok and tick == true
end

-- A counting age is said again once a second while its surface is on screen — the
-- tooltip's own updater, and UI.SourceAgeChip's. ONE chain per frame, latched by a
-- generation: a repaint starts a new chain and the old one dies at its next wake, a
-- hidden frame's chain simply ends, and the OnShow repaint starts the next. `paint`
-- re-says words from the figures already read (it answers whether any still counts);
-- it never acts, and no price is re-read to say them.
local function tickAges(frame, paint)
    frame._ageGeneration = (frame._ageGeneration or 0) + 1
    local generation = frame._ageGeneration
    local after = BBB.ClientAfter
    if not callable(after) then return false end
    local function tick()
        if frame._ageGeneration ~= generation then return end
        local ok, shown = pcall(frame.IsVisible, frame)
        if not (ok and shown) then return end
        local fine, again = pcall(paint)
        if fine and again then after(1, tick) end
    end
    return after(1, tick) and true or false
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

-- A button caption that carries a count. UI.Button captions are locale keys, so the
-- key goes first (it makes the caption region, and the words are its translation),
-- then the counted words are written through the button's own SetText, the same sink
-- the key's Refresh writes through. The press is then sized to the words.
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

-- The words first and the figures last, so a left-aligned name never sits against a
-- right-aligned amount. The merchant cell names the merchant; where it stood is in
-- the sentence under the list, which has the room.
-- The widest date this client prints with its clock, measured rather than typed: a
-- fixed 84 units cut eight of nine dates at 1.4x text (flags-10). Every month's day
-- 28 at 23:59, the longest by character count in the language on screen.
local function widestWhen()
    local widest = ""
    for month = 1, #MONTH_DAY do
        local text = MONTH_DAY[month]("28") .. " 23:59"
        if #text > #widest then widest = text end
    end
    return widest ~= "" and widest or "Sep 28 23:59"
end

local HISTORY_COLUMNS = {
    { key = "when", titleKey = "VENDOR_COL_WHEN", titleFallback = "When", width = 76,
        sample = widestWhen, cell = "text", sortable = true },
    -- The item gives the date its room (its icon and hover name it).
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 96, sortable = true },
    -- The merchant drops first as the window narrows, and the note that marks a sale
    -- bought back outlives it (logistics-7): at 1.4x text the note dropped and a
    -- bought-back sale read exactly like one that stands.
    { key = "merchant", titleKey = "VENDOR_COL_MERCHANT", titleFallback = "Merchant",
        width = 136, cell = "text", priority = 3, dropOrder = 1 },
    { key = "note", titleKey = "VENDOR_COL_NOTE", titleFallback = "Note", width = 64,
        sample = function() return label("VENDOR_BOUGHT_BACK", "Bought back") end,
        maxWidth = 120, cell = "text", priority = 4, dropOrder = 2 },
    { key = "qty", titleId = "QTY", width = 36, cell = "num", justify = "RIGHT",
        sortable = true },
    { key = "sold", titleKey = "VENDOR_COL_SOLD", titleFallback = "Sold for", cell = "money",
        sortable = true },
    { key = "auction", titleKey = "VENDOR_COL_AUCTION", titleFallback = "Auction now",
        cell = "money", priority = 2, sortable = true },
}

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
    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local rows = self.rows
        table.sort(self.index, function(a, b)
            local av, bv
            if key == "when" then av, bv = rows[a].at, rows[b].at
            elseif key == "qty" then av, bv = rows[a].qty, rows[b].qty
            elseif key == "sold" then av, bv = rows[a].totalCopper, rows[b].totalCopper
            elseif key == "auction" then av, bv = rows[a].auction, rows[b].auction
            else av, bv = rows[a].name, rows[b].name end
            if av == bv then return a < b end
            if av == nil then return false end
            if bv == nil then return true end
            if ascending then return av < bv end
            return av > bv
        end)
        return true
    end
    -- Search narrows the player's OWN sales by name and merchant: it never looks an
    -- item up anywhere else.
    function provider:setFilter(text)
        local wanted = (type(text) == "string" and text ~= "") and text:lower() or nil
        self.filter = wanted
        local write = 0
        for i = 1, #self.rows do
            local row = self.rows[i]
            local keep = wanted == nil
            if not keep then
                for _, hay in ipairs({ row.name, row.merchant }) do
                    if type(hay) == "string" and hay:lower():find(wanted, 1, true) then
                        keep = true
                        break
                    end
                end
            end
            if keep then
                write = write + 1
                self.index[write] = i
            end
        end
        for i = write + 1, #self.index do self.index[i] = nil end
        return true
    end
    function provider:Fill(rows)
        self.rows = rows or {}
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
                local _, unit, basis, quote = self:VendorAuctionValue(row.itemId, 1)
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
function BBB:VendorHistoryBuildPane(parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not widgetsReady() then return nil end
    local owner = self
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

    -- The range chips: ONE segmented control (UI.ChipGroup), never a second strip of
    -- tabs under the section's own (logistics-7). Parented to the pane, so they show
    -- only while this tab does, and placed by `SetLoneTab`: in the section's tab row,
    -- at its left, while History is the one tab offered (the row then holds nothing
    -- else but the search box), else on a row of their own under the tabs.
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
                if pane.built then
                    pane:Refresh()
                    tellHost()
                end
            end,
        })
    end
    pane:Add(chipRow, { height = rowHeight })

    -- Where the chips sit. `lone` is the host's word that History is the section's
    -- only tab: the tab row is then free on its left, and the chips take it, which
    -- gives the table a row back.
    function pane:SetLoneTab(lone)
        lone = lone and opts.tabRow ~= nil
        if pane._lone == lone then return end
        pane._lone = lone
        local chips = pane.chips
        if chips ~= nil then
            call(chips, "ClearAllPoints")
            if lone then
                call(chips, "SetPoint", "LEFT", opts.tabRow, "LEFT", 0, 0)
            else
                call(chips, "SetPoint", "TOPLEFT", chipRow, "TOPLEFT", 0, 0)
            end
        end
        call(chipRow, lone and "Hide" or "Show")
        call(pane, "Reflow")
    end

    -- The source line: the one reading every Auction now figure came from, or each
    -- source's oldest, as one muted line above the figures it qualifies (decision 1:
    -- on screen beside them, never only in a tooltip). Two lines at most, for the
    -- longer languages.
    pane.source = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.low" })
    pane:Add(pane.source, { measure = true })

    pane.list = UI.List(host, {
        -- The box's hint is the kit's own (UI.SearchBox): the shared sentence where it
        -- fits, one word with the sentence on its hover where it does not.
        search = opts.tabRow ~= nil, searchParent = opts.tabRow, searchWidth = 160,
        searchPoint = opts.tabRow and { "RIGHT", opts.tabRow, "RIGHT", 0, 0 } or nil,
        -- A search that matched no sale says so and offers Clear search: "Nothing sold
        -- yet" over a history the search hid was untrue.
        noMatchState = true,
        -- A history with sales outside the range is not "nothing sold yet": the empty
        -- list says which of the two it is (`pane.rangeEmpty`, set by the repaint).
        emptyState = {
            titleResolver = function()
                if pane.rangeEmpty then return TEXT.emptyRangeTitle() end
                return TEXT.emptyTitle()
            end,
            becauseResolver = function()
                if pane.rangeEmpty then return TEXT.emptyRange() end
                return TEXT.emptyBecause()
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
    if pane.list then pane:Add(pane.list, { fill = true, min = 22 + 3 * 20 }) end

    -- THE TOTALS, as figures under their columns (logistics-7): what the sales that
    -- stand were sold for under Sold for, what they would fetch now under Auction now,
    -- full gold, silver and copper (decision 4), and on the left what they count and
    -- the sales bought back the totals leave out. A sentence used to carry both sums,
    -- wrapping and breaking its own words.
    local totals = UI.Frame(host, { height = rowHeight })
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
        return math.max(rowHeight, words + 4)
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
        for _, key in ipairs({ "sold", "auction" }) do
            local money, column = totals[key], columnOf(key)
            if money ~= nil then
                local shown = column ~= nil and column.shown ~= false and column.x ~= nil
                    and totals[key .. "Copper"] ~= nil
                if shown then
                    call(money, "ClearAllPoints")
                    call(money, "SetPoint", "LEFT", totals, "LEFT", column.x, 0)
                    call(money, "SetWidth", column.w or column.width or 80)
                    money:SetCopper(totals[key .. "Copper"])
                    call(money, "Show")
                    if first == nil or column.x < first then first = column.x end
                else
                    money:SetCopper(nil)
                    call(money, "Hide")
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

    -- The selected sale, in a sentence with its own figures' source and age.
    pane.detail = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.mid" })
    pane:Add(pane.detail, { measure = true })

    -- A full history's sentence: how many sales it could not keep, and what to do. Its
    -- own block above the foot, where it has two lines' room.
    pane.full = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    pane:Add(pane.full, { measure = true })

    -- The foot: how much of the store is used, and the clear press.
    --
    -- THE PRESS CLEARS WHAT THE RANGE DOES NOT SHOW. Under 24 hours, 7 days or 30
    -- days it forgets the sales older than the range and keeps every sale the list
    -- shows, so a player whose history filled makes room without losing the recent
    -- part; under Everything it forgets them all. Its caption names that scope and the
    -- count ("Clear 1200 older sales", "Clear all 1500 sales"), and the second press
    -- names the count again.
    --
    -- ONE LOOK FOR AN ARMED CLEAR (the final review's design-5): the press rests as the
    -- Ledger's clear does (secondary) and steps to the danger kind while it is armed,
    -- because the next press deletes history and must look it; armed by its caption
    -- alone, a ghost "Press again to clear 2" read as a quieter press than the one it
    -- replaced. Through the button's own SetKind, which moves between filled kinds.
    local paintClear
    local foot = UI.Frame(host, { height = rowHeight })
    pane.foot = foot
    pane.clear = UI.Button(foot, {
        kind = "secondary", width = CLEAR_MIN_WIDTH, height = rowHeight,
        tooltipKey = "VENDOR_CLEAR_TIP", tooltipFallback = TEXT.clearTip(),
        point = { "RIGHT", foot, "RIGHT", 0, 0 },
        onClick = function()
            -- Two presses: the first arms, the second clears. Anything else — a range,
            -- a row, a repaint, the tab hiding — stands it down again. The second
            -- press counts only once the "Press again" caption has been on screen a
            -- moment and not for long: a double-click is one intent, not two, and a
            -- press long after the arming is a new first press.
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
                owner:VendorHistoryClear(scope.before)
                paintClear()
                tellHost()
            else
                -- The first press, a press long after the arming, or a count that
                -- moved since the arming (the new count is said, and a further press
                -- is needed): armed with the count on screen.
                pane.clearArmed, pane.clearArmedAt, pane.clearArmedCount = true, now, count
                countedCaption(pane.clear, "VENDOR_CLEAR_AGAIN", "Press again to clear %d",
                    BBB.FormatLabel("VENDOR_CLEAR_AGAIN", "Press again to clear %d", count))
                call(pane.clear, "SetKind", "danger")
            end
        end,
    })
    pane.kept = UI.Label(foot, {
        font = "small", color = "text.low",
        point = { { "LEFT", foot, "LEFT", 0, 0 }, { "RIGHT", pane.clear or foot,
            pane.clear and "LEFT" or "RIGHT", -8, 0 } },
    })
    pane:Add(foot, { height = rowHeight })

    -- The press's words, from the store as it stands and the range on screen: its
    -- scope and its count, or — where the range already shows every sale kept — a
    -- greyed "No older sales" that says why. Hidden with nothing kept at all.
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
        if held == 0 then
            call(clear, "Hide")
            return
        end
        call(clear, "Show")
        if count == 0 then
            countedCaption(clear, "VENDOR_CLEAR_NONE_OLDER", TEXT.clearNoneOlder())
            call(clear, "SetReason", "VENDOR_CLEAR_NONE_WHY", TEXT.clearNoneWhy())
            return
        end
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
                        "Auction now: min buyout, else market value · %s", text)
                elseif text ~= nil then
                    sourceText = BBB.FormatLabel("VENDOR_VALUES_OLDEST",
                        "Auction now: min buyout, else market value · several readings (oldest: %s)",
                        text)
                end
            elseif pane.closed then
                sourceText = TEXT.closed()
            end
        end
        say(pane.source, sourceText)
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

    --- Paint the selected sale's sentence. Answers whether its age counts.
    function pane:PaintDetail()
        local row = pane.selected
        if row == nil then
            say(pane.detail, nil)
            call(pane, "Reflow")
            return false
        end
        local name = row.name or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", row.itemId)
        local parts = {}
        if row.merchantText then
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_SOLD_AT",
                "%s x%d sold to %s for %s (%s each).", name, row.qty, row.merchantText,
                coins(owner, row.totalCopper) or "?", coins(owner, row.unitCopper) or "?")
        else
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_SOLD",
                "%s x%d sold for %s (%s each).", name, row.qty,
                coins(owner, row.totalCopper) or "?", coins(owner, row.unitCopper) or "?")
        end
        local ticking = false
        if row.bound then
            parts[#parts + 1] = label("VENDOR_DETAIL_BOUND",
                "It was bound, so it could not have been listed on the auction house.")
        elseif row.auction ~= nil then
            local age = figureAge(owner, row.quote, row.basis)
            ticking = figureTicks(owner, row.quote, row.basis)
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_AUCTION",
                "On the auction house now: %s (%s each; %s).", coins(owner, row.auction) or "?",
                coins(owner, row.auctionUnit) or "?", age or "?")
        end
        if not row.boughtBack and pane.inBuyback and pane.inBuyback[row.index] then
            parts[#parts + 1] = TEXT.buybackPointer()
        end
        say(pane.detail, table.concat(parts, " "))
        call(pane, "Reflow")
        return ticking
    end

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
        pane.provider:Fill(rows)
        if pane.list then pane.list:SetProvider(pane.provider) end
        local ordinal = nil
        for i, row in ipairs(rows) do
            if row.index == selectedIndex then ordinal, pane.selected = i, row end
        end
        if pane.list and callable(pane.list.SetSelection) then
            pane.mirroring = true
            pane.list:SetSelection(ordinal and { ordinal } or {})
            pane.mirroring = nil
        end

        -- The band: the sales that stand. A sale bought back is listed, marked, and
        -- counted nowhere — neither in the money made nor in what it would fetch.
        local sold, items, auction, standing, standingPriced, back = 0, 0, 0, 0, 0, 0
        for _, row in ipairs(rows) do
            if row.boughtBack then
                back = back + 1
            else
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
        -- The sales the list shows and the totals leave out, said: the title row counts
        -- every listed sale, and "8 sales" over "7 sales" told the player nothing about
        -- the one missing (round-1 hunt LOGI-16).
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
        local ticking = paintSource()
        -- The foot.
        local summary = owner:VendorHistorySummary()
        local kept = BBB.FormatLabel("VENDOR_KEPT", "%d of %d sales kept on this character.",
            summary.held, summary.capacity)
        local full = nil
        if summary.refused == 1 then
            full = label("VENDOR_REFUSED_ONE",
                "1 more was not recorded because the history is full; pick a range and clear the older sales to record again.")
        elseif summary.refused > 1 then
            full = BBB.FormatLabel("VENDOR_REFUSED",
                "%d more were not recorded because the history is full; pick a range and clear the older sales to record again.",
                summary.refused)
        end
        say(pane.full, full)
        if pane.kept then pane.kept:SetResolver(function() return kept end) end
        paintClear()
        if #quotes > 0 and callable(UI.ArmPriceRetraction) then
            UI.ArmPriceRetraction(pane, function() pane:Refresh() end)
        elseif callable(UI.StandDownPriceRetraction) then
            UI.StandDownPriceRetraction(pane)
        end
        if pane:PaintDetail() then ticking = true end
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
        local count = #(pane.rows or {})
        if count == 1 then return BBB.FormatLabel("VENDOR_SALES_ONE", "%d sale", count) end
        return BBB.FormatLabel("VENDOR_SALES_MANY", "%d sales", count)
    end

    function pane:SearchBox() return pane.list and pane.list.search or nil end

    -- A sale landing while the tab shows repaints it; one landing while it does not
    -- marks it, and it catches up when it shows.
    self:VendorHistoryListen(function()
        local ok, shown = pcall(pane.IsVisible, pane)
        if ok and shown then pane:Refresh() else pane.dirty = true end
    end)
    -- EVERY SHOW RE-READS, not only a dirty one. The price window's retraction stands
    -- down while the tab is hidden (UI.ArmPriceRetraction), so a window that ended
    -- while the addon window was shut — or the kill switch thrown meanwhile — would
    -- otherwise bring the last figures back with an age that stopped counting. A
    -- window that OPENED meanwhile is picked up the same way.
    hook(pane, "OnShow", function()
        if pane.built then pane:Refresh() end
    end)
    hook(pane, "OnHide", disarmClear)
    return pane
end

-- ── The merchant's companion dock ───────────────────────────────────────────
--
-- UI/AHDock.lua mounts this beside the merchant window: this visit's sales, the
-- warning for anything sold that was worth far more on the auction house (with the
-- Buyback pointer), and — before the player sells — the carried stacks worth five
-- times their vendor price there.

-- The item with its icon and hover, as the History tab shows it. The Vendor and
-- Auction now figures are the whole carried stack's, so the count stays beside them
-- at the default text size: the item's floor is MEASURED, the icon and a nine-letter
-- name in the face on screen (never displayed, only measured), which at 1.0x fits the
-- dock's 356 units beside the count and two full-precision money columns. Where a
-- larger text scale widens the name and the money alike, the count and then the
-- vendor's price give way (flags-10) rather than the names being cut: the item and
-- what it would fetch are what the list is for. A typed floor (90, then 76) either
-- dropped the count at 1.0x or cut every name at 1.4x.
local WORTH_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, sample = "Linen Bag" },
    { key = "qty", titleId = "QTY", width = 36, cell = "num", justify = "RIGHT",
        priority = 3, dropOrder = 1 },
    { key = "vendor", titleKey = "VENDOR_COL_VENDOR_PAYS", titleFallback = "Vendor",
        cell = "money", priority = 2, dropOrder = 2 },
    { key = "auction", titleKey = "VENDOR_COL_AUCTION", titleFallback = "Auction now",
        cell = "money" },
}

local function vendorPaysText() return label("VENDOR_COL_VENDOR_PAYS", "Vendor") end

local function makeWorthProvider()
    local provider = { columns = WORTH_COLUMNS, cache = UI.RowCache(WORTH_COLUMNS),
        rows = {}, index = {} }
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        if cells.item then cells.item:SetItem(record.itemId, nil, self.cache:Get(id, "item")) end
        if cells.qty then cells.qty:SetNumber(self.cache:Get(id, "qty")) end
        if cells.vendor then cells.vendor:SetCopper(record.vendorTotal) end
        if cells.auction then cells.auction:SetCopper(record.auctionTotal) end
    end
    function provider:sort() return false end
    function provider:setFilter() return true end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        for i, row in ipairs(self.rows) do
            memo(self.cache, i, "item", row.name and BBB.SafeEcho(row.name, 64)
                or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", row.itemId))
            memo(self.cache, i, "qty", row.qty)
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        return #self.rows
    end
    return provider
end

-- One item the player carries, or nil: what the dock asks the price surface about
-- to learn whether any source is open, so it never names an item it was not handed.
local function carriedItemId()
    local bags = snapshotBags()
    for _, held in pairs(bags.byKey) do return held.id end
    return nil
end

local function openHistory()
    if callable(BBB.ShowUIWindow) and BBB:ShowUIWindow() and callable(UI.WindowFrame) then
        local win = UI.WindowFrame()
        if win and callable(win.Select) then pcall(win.Select, win, "vendor") end
    end
end

local function buildDock(self, container)
    if not widgetsReady() then return false end
    local owner = self
    local stack = UI.Stack(container, {
        gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return false end
    container.stack = stack
    local host = stack:Host()
    local rowHeight = themeRow("header", 22)
    container.visit = UI.TextBlock(host, { maxLines = 3, font = "body", color = "text.hi" })
    stack:Add(container.visit, { measure = true })
    -- A history that is full, on its own muted line under the visit's (logistics-12):
    -- appended to the visit's white sentence it made six lines of prose.
    container.full = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.mid" })
    stack:Add(container.full, { measure = true })

    -- THE WARNING, AS A CALLOUT (logistics-12): the warn glyph beside it, so the state
    -- is never carried by hue alone (spec 1.4 rule 1); a title per item saying what it
    -- is worth on the auction house, without the sale the visit line above already
    -- says; the next step; and the figures' source and age as a muted line of their own
    -- (decision 1: on screen, beside the figure). Full gold, silver and copper.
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
    local headRow = UI.Frame(host, { height = 16 })
    container.headRow = headRow
    container.heading = UI.Label(headRow, { font = "small", color = "text.mid",
        point = { "LEFT", headRow, "LEFT", 0, 0 } })
    if container.heading then container.heading:SetResolver(TEXT.dockWorthMore) end
    stack:Add(headRow, { height = 16 })
    container.list = UI.List(host, {
        emptyState = { titleResolver = TEXT.dockWorthMore,
            becauseResolver = function() return container.emptyText or TEXT.dockNothingWorth() end },
    })
    container.provider = makeWorthProvider()
    if container.list then stack:Add(container.list, { fill = true, min = 22 + 2 * 20 }) end
    -- Three lines in the dock's 356 units: the oldest-figure sentence ends on the age,
    -- which two lines cut in French, Spanish and Russian (round-1 hunt LOCALE-03).
    container.source = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.low" })
    stack:Add(container.source, { measure = true })
    local foot = UI.Frame(host, { height = rowHeight })
    container.foot = foot
    container.open = UI.Button(foot, {
        kind = "secondary", width = 120, height = rowHeight,
        key = "VENDOR_OPEN_HISTORY", fallback = TEXT.openHistory(),
        point = { "LEFT", foot, "LEFT", 0, 0 }, onClick = openHistory,
    })
    stack:Add(foot, { height = rowHeight })

    -- The source line under the list, from the figures on screen now. Answers whether
    -- its age counts.
    local function paintSource()
        local text, ticking, single = ageSummary(owner, container.figures or {})
        if text ~= nil and single then
            say(container.source, BBB.FormatLabel("VENDOR_DOCK_SOURCE",
                "Auction values: min buyout, else market value · %s", text))
        elseif text ~= nil then
            say(container.source, BBB.FormatLabel("VENDOR_DOCK_SOURCE_OLDEST",
                "Auction values: min buyout, else market value · several readings (oldest: %s)",
                text))
        else
            say(container.source, nil)
        end
        return ticking
    end

    -- This visit's warnings, VALUED NOW: each is asked again rather than repainted from
    -- the figure it carried at the sale, so one whose price window has since closed (or
    -- whose item fell below the threshold, or the kill switch) is simply gone. Answers
    -- the sentences and the figures they show.
    local function warningLines(visit)
        local lines, figures = {}, {}
        for _, stored in ipairs(visit and visit.open and visit.warnings or {}) do
            local warning = owner:VendorSaleWarning(stored.itemId, stored.qty, stored.vendorTotal)
            if warning ~= nil then
                warning.name = stored.name
                local name = warning.name or itemFacts(warning.itemId)
                    or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", warning.itemId)
                local worth = coins(owner, warning.auctionTotal)
                if worth ~= nil then
                    lines[#lines + 1] = BBB.FormatLabel("VENDOR_WARN_WORTH",
                        "%s x%d is worth %s on the auction house", name, warning.qty, worth)
                    figures[#figures + 1] = warning
                end
            end
        end
        return lines, figures
    end

    -- The callout, from the warnings valued now; hidden, every line cleared, with
    -- none. Answers the figures it shows.
    local function paintWarnings()
        local lines, figures = warningLines(owner:VendorVisit())
        local shown = #lines > 0
        say(callout.title, shown and table.concat(lines, "\n") or nil)
        say(callout.next, shown and label("VENDOR_WARN_NEXT",
            "Buy it back on the merchant's Buyback tab.") or nil)
        local age = shown and ageSummary(owner, figures) or nil
        say(callout.age, age)
        call(callout, shown and "Show" or "Hide")
        return figures
    end

    local function paint()
        local visit = owner:VendorVisit()
        -- The sales that stand: one the player bought back is not sold, and is counted
        -- beside the line instead (round-1 hunt LOGI-06).
        local standing, back, kept = {}, 0, 0
        for _, sale in ipairs(visit and visit.open and visit.sales or {}) do
            if sale.boughtBack then
                back = back + 1
            else
                standing[#standing + 1] = sale
                kept = kept + sale.total
            end
        end
        local line
        if #standing == 1 then
            local sale = standing[1]
            line = BBB.FormatLabel("VENDOR_DOCK_VISIT_ONE",
                "This visit: sold %s x%d for %s.",
                sale.name or itemFacts(sale.itemId)
                    or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", sale.itemId),
                sale.qty, coins(owner, kept) or "?")
        elseif #standing > 1 then
            local items = 0
            for _, sale in ipairs(standing) do items = items + sale.qty end
            line = BBB.FormatLabel("VENDOR_DOCK_VISIT",
                "This visit: sold %d items in %d sales for %s.", items, #standing,
                coins(owner, kept) or "?")
        elseif back > 0 then
            line = label("VENDOR_DOCK_VISIT_ALL_BACK",
                "This visit: you bought back everything you sold.")
        else
            line = label("VENDOR_DOCK_VISIT_NONE",
                "Nothing sold at this merchant yet; your sales are recorded as you make them.")
        end
        if back > 0 and #standing > 0 then
            line = line .. " " .. BBB.FormatLabel("VENDOR_BOUGHT_BACK_NOT_COUNTED",
                "Bought back, not counted: %d.", back)
        end
        -- A sale the full history could not keep is still this visit's, and the line
        -- that counts it says so.
        local unrecorded = visit and visit.open and visit.unrecorded or 0
        local full = nil
        if unrecorded == 1 then
            full = label("VENDOR_DOCK_UNRECORDED_ONE",
                "Your vendor history is full, so this sale was not recorded; clear older sales in the Vendor section's History tab.")
        elseif unrecorded > 1 then
            full = BBB.FormatLabel("VENDOR_DOCK_UNRECORDED",
                "Your vendor history is full, so %d sales at this visit were not recorded; clear older sales in the Vendor section's History tab.",
                unrecorded)
        end
        say(container.visit, line)
        say(container.full, full)
        local warned = paintWarnings()
        local list = owner:VendorWorthMoreCarried(20)
        -- Whether ANY price source is open, asked about an item the player carries:
        -- the quote is nil exactly when none is, whatever the item.
        local anyOpen = #list > 0
        if not anyOpen and callable(owner.ItemPriceQuote) then
            local carried = carriedItemId()
            anyOpen = carried ~= nil and owner:ItemPriceQuote(carried) ~= nil
        end
        container.emptyText = anyOpen and TEXT.dockNothingWorth() or TEXT.dockNoPrices()
        -- The heading names the list; an empty list's own state carries the same
        -- words, so the heading steps aside rather than say them twice.
        call(container.headRow, #list > 0 and "Show" or "Hide")
        container.provider:Fill(list)
        if container.list then container.list:SetProvider(container.provider) end
        -- Only figures on screen now: the carried list and the warnings valued now.
        local figures = {}
        for _, warning in ipairs(list) do figures[#figures + 1] = warning end
        for _, warning in ipairs(warned) do figures[#figures + 1] = warning end
        container.figures = figures
        local ticking = paintSource()
        if #figures > 0 and callable(UI.ArmPriceRetraction) then
            UI.ArmPriceRetraction(container, function() paint() end)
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
        call(stack, "Reflow")
    end

    function container:Repaint()
        local ok, shown = pcall(self.IsVisible, self)
        if ok and shown == false then
            self.dirty = true
            return false
        end
        self.dirty = nil
        paint()
        return true
    end
    owner:VendorHistoryListen(function() container:Repaint() end)
    call(container, "SetScript", "OnShow", function(self) self:Repaint() end)
    paint()
    return true
end

--- The merchant dock's surface entry (UI/AHDock.lua's `Dock:AddSurface` contract).
function BBB:VendorDockSurface()
    return {
        tabKey = "VENDOR_DOCK_TAB", tabFallback = TEXT.dockTab(),
        build = function(container) return buildDock(BBB, container) end,
        contentWidth = function() return UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end,
        contentHeight = function() return 320 end,
    }
end
