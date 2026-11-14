-- VendorHistory.lua — what this character sold to merchants (every sale, what it fetched,
-- when and where, and what it would fetch on the auction house now): the capture, the
-- stores, the reads, the Vendor section's History tab, the merchant dock, and the warning
-- before (and after) something worth far more at auction goes to a vendor.
-- It only reads: it never sells, buys back or calls the bulk junk sale (the logistics
-- source guards ban those tokens here). A sale is inferred per merchant visit from the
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

-- What a vendor pays for one of `itemId` on this client (the item data's own figure), or
-- nil where the client has not cached it. 0 means it cannot be sold.
local function sellValue(itemId)
    local _, _, sellPrice = itemFacts(tonumber(itemId))
    if sellPrice == nil or sellPrice ~= sellPrice or sellPrice < 0 then return nil end
    return math.floor(sellPrice)
end

-- What a vendor pays for one of the stack `link` names, else `sellValue(itemId)` where the
-- link is unreadable or answers nothing: on Retail an item's level comes from its link's
-- bonus ids, and so does what a vendor pays for it.
local function stackSellValue(itemId, link)
    link = readable(link)
    local getter = link and itemGetter()
    if getter ~= nil then
        local ok, _, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getter, link)
        sellPrice = ok and tonumber(sellPrice) or nil
        if sellPrice ~= nil and sellPrice == sellPrice and sellPrice >= 0
            and sellPrice < math.huge then
            return math.floor(sellPrice)
        end
    end
    return sellValue(itemId)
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

-- A surface asks to be told when the history or the visit changes. `fn` is called with
-- no arguments; a raise costs that listener, never the capture.
local function listen(fn)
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

-- One carried slot as the history keeps it, from Containers.readSlot's record: its
-- item (the link's id, else the client's), the variant (0 for none), count, name,
-- quality, and whether it is bound or has no value (only a positive answer counts).
-- nil for an empty or unreadable slot. Unlike the logistics key, `key` here falls back
-- to the base id: the history records what was sold, not which stack to touch.
local function historySlot(slotRead)
    if slotRead == nil or slotRead.itemId == nil then return nil end
    local id = slotRead.itemId
    local key = "i:" .. id
    if slotRead.variant then key = key .. ":" .. slotRead.variant end
    -- The client's own cached name first, for the history to show, and the link's
    -- bracketed text beside it: a buyback entry that carries only a name is matched
    -- against either.
    local link = slotRead.link
    local linkName = link and link:match("|h%[(.-)%]|h") or nil
    return {
        id = id, variant = slotRead.variant or 0, key = key,
        count = slotRead.count,
        name = itemFacts(id) or linkName, linkName = linkName,
        quality = slotRead.quality, bound = slotRead.bound == true,
        noValue = slotRead.noValue == true,
        bag = slotRead.bag, slot = slotRead.slot,
    }
end

-- The carried bags, one walk: per key the total and the facts a sale is recorded
-- with, and a name -> key index for a buyback entry that carries only a name.
local function snapshotBags()
    local api = BBB.Containers.readApi()
    local out = { byKey = {}, byName = {} }
    if api == nil then return out end
    local scratch = {}
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag, MAX_SLOTS) do
            local record = historySlot(BBB.Containers.readSlot(api, bag, slot, scratch))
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

-- One ledger row through the money chokepoint, contained: a producer never pays for the
-- ledger's fault.
local function bookLedger(self, kind, itemId, name, qty, total)
    if not callable(self.RecordLedgerObservation) then return end
    pcall(self.RecordLedgerObservation, self, kind, {
        basis = "bag_diff", itemId = itemId, itemName = name, qty = qty,
        unitCopper = math.floor(total / qty), totalCopper = total,
    })
end

-- Whether the merchant dock shows the carried stacks worth more and the sold stacks'
-- warnings. At the merchant's opening this file hears MERCHANT_SHOW before the dock
-- mounts, so the merchant dock's own stored answer (UI.DOCK_OPEN_FIELD, which the mount
-- itself reads) says whether it will. The mount also stays shut on a visit with nothing
-- to list, which the one caller at the opening has already ruled out.
local function dockListsWarnings(opening)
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

-- The player's Settings switch for the warnings in chat (Core.lua's `chat` profile cell).
-- Off only on a stored `false`: an unreadable section is not "off".
local function vendorChatSwitchedOff(self)
    local ok, chat = pcall(self.ProfileTable, self, "chat")
    return ok and type(chat) == "table" and chat.vendor == false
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
    if index ~= nil then
        session[#session + 1] = { index = index, itemId = sale.itemId, name = sale.name,
            entryName = sale.entryName, qty = sale.qty, total = sale.total, visit = visit }
        while #session > BUYBACK_WINDOW do table.remove(session, 1) end
    end
    if visit ~= nil then
        local made = { index = index, itemId = sale.itemId, variant = sale.variant or 0,
            qty = sale.qty, total = sale.total, bound = sale.bound, name = sale.name,
            entryName = sale.entryName }
        visit.sales[#visit.sales + 1] = made
        visit.proceeds = visit.proceeds + sale.total
        if index == nil and why == "full" then visit.unrecorded = visit.unrecorded + 1 end
        local warning = not sale.bound and self:VendorSaleWarning(sale.itemId, sale.qty,
            sale.total) or nil
        if warning ~= nil then
            warning.name = sale.name
            -- The sale it is about, so a buyback of that sale takes the warning with it.
            warning.sale = made
            visit.warnings[#visit.warnings + 1] = warning
            -- In chat only where the merchant dock, whose callout says it with the same
            -- Buyback pointer, is not on screen, and the player's chat switch lets it.
            if callable(self.Print) and not dockListsWarnings(false)
                and not vendorChatSwitchedOff(self) then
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

-- `made` is the visit that sold the row, where it is not this one.
local function flagBoughtBack(store, index, made)
    local row = unpackRow(store.rows[index])
    if row == nil or hasFlag(row.flags, FLAG_BOUGHT_BACK) then return false end
    row.flags = withFlag(row.flags, FLAG_BOUGHT_BACK)
    store.rows[index] = packRow(row)
    if visit ~= nil then visit.boughtBack = visit.boughtBack + 1 end
    made = made or visit
    if made ~= nil then
        -- That visit's own sale of the row stops counting as sold, and its warning stops
        -- asking for a buyback that already happened.
        for _, sale in ipairs(made.sales) do
            if sale.index == index then sale.boughtBack = true end
        end
    end
    return true
end

-- Mark the sale a buyback took back: the newest of this session's recorded sales the
-- entry names, or — for a sale made before a /reload, which the client's list kept —
-- the newest stored row it names. A sale this session made and never recorded is
-- never matched to an older row that merely looks like it. A buyback of this visit's own
-- sale nets out of what the visit books at its end; one of an earlier visit's sale this
-- session books the purchase back; one of an inherited sale books nothing, since the
-- session that made the sale booked it and this one cannot tell it was not already.
local function markBoughtBack(self, entry)
    local store = historyStore(false)
    if store == nil then return false end
    for i = #session, 1, -1 do
        local sale = session[i]
        if entryNamesSale(entry, sale) and flagBoughtBack(store, sale.index, sale.visit) then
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
            if sale.index == nil and not sale.boughtBack and entryNamesSale(entry, sale) then
                sale.boughtBack = true
                visit.boughtBack = visit.boughtBack + 1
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
            if sale.index == nil and not sale.boughtBack and entryNamesSale(entry, sale) then
                sale.boughtBack = true
                if visit ~= nil then visit.boughtBack = visit.boughtBack + 1 end
                bookLedger(self, "vendor_purchase_observed", sale.itemId, sale.name,
                    entry.qty, entry.price)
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

-- Whether buyback `entry` names units a press's money proof already recorded (`reconcile`):
-- the entry arrived after the press, so it comes off those units and is no second sale. A
-- merchant pays one price per unit, so the entry is told by its item and that price.
local function takeProved(entry)
    for key, qty in pairs(visit.proved) do
        local held = visit.seen[key]
        local named = held ~= nil and (entry.itemId ~= nil and held.id == entry.itemId
            or entry.itemId == nil and visit.byName[entry.name] == key)
        if named and qty >= entry.qty
            and (sellValue(held.id) or 0) * entry.qty == entry.price then
            visit.proved[key] = qty > entry.qty and qty - entry.qty or nil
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
            local unit = held and held.id and sellValue(held.id) or nil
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
        -- Before the visit's end, a readable buyback list can still show these stacks'
        -- entries: the units are kept for `takeProved` to meet them.
        local listed = not final and visit.buyback ~= nil
        for key, qty in pairs(visit.pending) do
            if qty > 0 then
                local held = visit.seen[key]
                local unit = sellValue(held.id)
                recordSale(self, { itemId = held.id, variant = held.variant, qty = qty,
                    total = unit * qty, quality = held.quality, bound = held.bound,
                    name = held.name, byItemValue = true })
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
    announce()
end

local function openVisit(self)
    -- Only a visit that closed has booked its sales, and only a booked sale may be credited.
    if visit ~= nil and not visit.open and #visit.sales > 0 then
        pastVisits[#pastVisits + 1] = visit
        while #pastVisits > BUYBACK_WINDOW do table.remove(pastVisits, 1) end
    end
    if BBB.VENDOR_HISTORY_ENABLED == false then
        visit = nil
        return
    end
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
        sales = {}, warnings = {}, proceeds = 0, recorded = 0, buybackCost = 0, boughtBack = 0,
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

local function closeVisit(self)
    if visit == nil or not visit.open then return end
    settle(self, true)
    visit.open = false
    bookVisit(self)
    announce()
end

-- ── The warning before a sale ───────────────────────────────────────────────
-- Said in chat where the merchant dock, which lists the same stacks, is not on screen:
-- at the merchant's opening, one line per carried stack the warning fires for (largest
-- profit first, at most BEFORE_LINES), then only for items arriving while it is open.
-- Each item is valued once per visit and named in chat once per session; the history's
-- switch does not silence it, the player's chat switch (`vendorChatSwitchedOff`) does.
local BEFORE_LINES = 3
local looked = nil      -- the items valued at the merchant open now, or nil
local toldInChat = {}   -- the items this session's chat has already warned about
local worthMore         -- assigned with the reads below

-- Whether a panel beside the merchant is there to list what chat leaves out: this install
-- has one (UI/AHDock.lua) and the player has not switched it off.
local function panelListsTheRest()
    if not callable(UI.DockOffered) or not callable(UI.DockSwitchedOff) then return false end
    local okOffered, offered = pcall(UI.DockOffered, "merchant")
    local okOff, off = pcall(UI.DockSwitchedOff, "merchant")
    return okOffered and offered == true and okOff and off == false
end

local function tellInChat(self, list)
    if vendorChatSwitchedOff(self) then return end
    local fresh = {}
    for _, warning in ipairs(list) do
        if not toldInChat[warning.itemId] then fresh[#fresh + 1] = warning end
    end
    local named = math.min(#fresh, BEFORE_LINES)
    for i = 1, named do
        local text = self:VendorWarningText(fresh[i], false)
        if text then pcall(self.Print, self, text) end
    end
    -- With no panel to list the rest, only the items named count as told, so the rest are
    -- named at a later visit.
    local panel = panelListsTheRest()
    for i = 1, panel and #fresh or named do toldInChat[fresh[i].itemId] = true end
    local more = #fresh - BEFORE_LINES
    if more > 0 and not panel then
        if more == 1 then
            pcall(self.Print, self, label("VENDOR_WARN_BEFORE_MORE_ONE_NO_PANEL",
                "1 more item in your bags would bring far more on the auction house."))
        else
            pcall(self.Print, self, BBB.FormatLabel("VENDOR_WARN_BEFORE_MORE_NO_PANEL",
                "%d more items in your bags would bring far more on the auction house.", more))
        end
    elseif more == 1 then
        pcall(self.Print, self, label("VENDOR_WARN_BEFORE_MORE_ONE",
            "1 more item in your bags would bring far more on the auction house; open the BootyBayBroker panel beside the merchant to see it."))
    elseif more > 1 then
        pcall(self.Print, self, BBB.FormatLabel("VENDOR_WARN_BEFORE_MORE",
            "%d more items in your bags would bring far more on the auction house; open the BootyBayBroker panel beside the merchant to see them all.",
            more))
    end
end

-- The stacks still untold, said in chat where the dock that was to list them is not on
-- screen after all: one that never mounted, or one a merchant-replacement addon took
-- down with the merchant's window. A frame later, so a plain close (whose
-- MERCHANT_CLOSED can follow the window's hide) ends the visit first and says nothing.
local function warnUnlessDocked(self)
    -- Keyed on the visit's own `looked`, which the history's switch leaves standing.
    local at = looked
    if at == nil or not callable(BBB.ClientAfter) then return end
    BBB.ClientAfter(0, function()
        if looked ~= at or worthMore == nil or not callable(self.Print)
            or dockListsWarnings(false) then
            return
        end
        pcall(function() tellInChat(self, worthMore(self, nil)) end)
    end)
end

local function warnBefore(self, opening)
    if looked == nil or not callable(self.Print) or worthMore == nil then return end
    local list = worthMore(self, nil, looked)
    if #list == 0 then return end
    if dockListsWarnings(opening) then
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
        openVisit(BBB)
        looked = {}
        pcall(warnBefore, BBB, true)
    elseif event == "MERCHANT_CLOSED" or event == "PLAYER_LOGOUT" then
        looked = nil
        closeVisit(BBB)
    else
        if visit ~= nil and visit.open then
            if event == "MERCHANT_UPDATE" then pcall(recordMerchantPrices, BBB) end
            settle(BBB, false, event == "BAG_UPDATE_DELAYED")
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

--- The recorded sales, newest first, as fresh tables (`index`, `at`, `itemId`, `itemKey`,
--- `variant`, `qty`, `unitCopper`, `totalCopper`, `quality`, `bound`, `boughtBack`,
--- `byItemValue`, `visit`, `merchant`, `name`). `filter`: `since` and `itemId`.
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

-- This session's bookkeeping, pointed at the rows' new places after a clear (`moved[old]`
-- is a kept row's new index). A session sale whose row went leaves the session; its
-- visit's copy keeps the sale without an index. The open visit's merchant is re-interned.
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
        visit.merchantIndex = intern(store.merchants,
            math.floor(BBB.StoredBound(BBB.VENDOR_HISTORY_MAX_MERCHANTS, 64)),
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

-- The WoW Forever price variant a stack's own link names for `itemId`, or nil.
local function linkPriceVariant(self, itemId, link)
    local containers = self.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if type(link) ~= "string" or type(read) ~= "function" then return nil end
    local variant, linkId = read(link)
    if linkId == itemId then return variant end
    return nil
end

-- The same figure with another player's left out, for a verdict that tells the player to
-- do something with their goods: a guildmate's or groupmate's figure is shown and named
-- (Bridge.lua ItemPriceQuote's `own*` fields), never what such a verdict stands on, so a
-- peer-led buyout gives way to the player's own sources'. ItemUnitValue's answers, over a
-- copy of the quote whose leading figure and provenance are those sources'.
local function ownUnitValue(self, itemId, variant)
    local unit, basis, quote = self:ItemUnitValue(itemId, nil, variant)
    if type(quote) ~= "table" or quote.fromPeer ~= true then return unit, basis, quote end
    local own = {}
    for key, value in pairs(quote) do own[key] = value end
    local buyout = tonumber(quote.ownBuyout)
    own.buyout = (buyout ~= nil and buyout > 0) and buyout or nil
    own.fromScan = own.buyout ~= nil and quote.ownFromScan == true
    own.source, own.asOf = quote.ownSource, quote.ownAsOf
    own.fromPeer, own.peerFrom = false, nil
    own.buyoutUnsupported = quote.ownBuyoutUnsupported == true
    if own.buyout and not own.buyoutUnsupported then return own.buyout, "buyout", own end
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

-- What the auction house keeps of a sale, in basis points: CraftQueue.lua's reading of
-- this house (the neutral house's larger cut included), else the common cut.
local function cutBps(self)
    if callable(self.CraftCutBps) then
        local ok, bps = pcall(self.CraftCutBps, self)
        bps = ok and tonumber(bps) or nil
        if bps ~= nil and bps == bps and bps >= 0 and bps < 10000 then return bps end
    end
    return WARN_CUT_BPS
end

-- The warning's test with the house's cut and the player's minimum already read, so a
-- pass over every carried stack reads them once.
local function judgeSale(self, itemId, qty, vendorTotal, bps, minGain)
    local id = tonumber(itemId)
    qty = math.max(1, math.floor(tonumber(qty) or 1))
    if id == nil then return nil end
    if vendorTotal == nil then
        local unit = sellValue(id)
        vendorTotal = unit and unit * qty or nil
    end
    vendorTotal = tonumber(vendorTotal)
    if vendorTotal == nil or vendorTotal <= 0 then return nil end
    local total, _, basis, quote = auctionValue(self, id, qty, true)
    if total == nil then return nil end
    local net = total - math.floor(total * bps / 10000)
    local profit = net - vendorTotal
    if net >= WARN_RATIO * vendorTotal and profit >= minGain then
        -- Eight fields with the name a caller adds: one more doubles every table's hash.
        return { itemId = id, qty = qty, auctionTotal = total, vendorTotal = vendorTotal,
            profit = profit, basis = basis, quote = quote }
    end
    return nil
end

--- The warning: `qty` of `itemId` sold (or about to be sold) for `vendorTotal` would,
--- once the auction house took its cut, bring at least twice that AND at least the
--- player's minimum profit more (`BBB:VendorWarnMinGain`). Answers `{ itemId, qty,
--- auctionTotal, vendorTotal, profit, basis, quote }`, or nil: `auctionTotal` is
--- the quote's own figure for the stack (the one a surface shows, with its source and
--- age), `profit` what it brings over the vendor after the cut. `vendorTotal` defaults
--- to the item's own vendor value.
function BBB:VendorSaleWarning(itemId, qty, vendorTotal)
    return judgeSale(self, itemId, qty, vendorTotal, cutBps(self), (self:VendorWarnMinGain()))
end

--- What a vendor pays for one of `itemId` (0 where none buys it), or nil while the client
--- has not cached the item. With `link`, a stack's own link, the figure is that stack's
--- (an item's level changes it), falling back to the id's where the link answers nothing.
function BBB:VendorSellValue(itemId, link)
    return stackSellValue(itemId, link)
end

--- `count` of `itemId` (one where none is given) at auction against a vendor, measured as
--- the warning measures a sale (the player's own sources, the house's cut taken on the
--- whole): `total, net, vendor`, the auction figure a surface shows for that many, the same
--- after the cut, and what a vendor pays for them. nil where nothing prices the item, its
--- source and age cannot be stated, or its vendor value is unread. With `link`, the vendor
--- figure is that stack's (BBB:VendorSellValue), and the auction figure is the WoW
--- Forever price variant's the link names (Containers.PriceVariantOf) wherever the
--- delivery holds one, else the item id's.
function BBB:AuctionOverVendor(itemId, link, count)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local qty = tonumber(count) or 1
    if qty ~= qty or qty < 1 then qty = 1 end
    qty = math.floor(qty)
    local vendor = stackSellValue(id, link)
    if vendor == nil then return nil end
    local total = auctionValue(self, id, qty, true, linkPriceVariant(self, id, link))
    if total == nil then return nil end
    return total, total - math.floor(total * cutBps(self) / 10000), vendor * qty
end

--- What `count` of `itemId` (one where none is given) brings by each outlet, off the
--- player's own sources: `vendor, figures`. `vendor` is what a vendor pays for that many
--- (0 where none buys it, nil while the item is unread, the stack `link` names deciding);
--- `figures` is nil where no figure can be stated, else `{ buyoutNet, marketNet, quote,
--- exact }` (`exact`: the figures are the price variant's the link names, not the item's):
--- each net is that figure for the count after the house's cut taken once on the whole,
--- present only where the quote supports it and its source and age can be stated, and
--- `quote` is the player's own sources' quote both are read from.
function BBB:StackSaleFigures(itemId, link, count)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local qty = tonumber(count) or 1
    if qty ~= qty or qty < 1 or qty == math.huge then qty = 1 end
    qty = math.floor(qty)
    local unit = stackSellValue(id, link)
    local vendor = unit and unit * qty or nil
    if not callable(self.ItemUnitValue) then return vendor, nil end
    local _, _, quote = ownUnitValue(self, id, linkPriceVariant(self, id, link))
    if type(quote) ~= "table" then return vendor, nil end
    local bps = cutBps(self)
    local buyout, market = tonumber(quote.buyout), tonumber(quote.market)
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
    return vendor, { buyoutNet = buyoutNet, marketNet = marketNet, quote = quote,
        exact = quote.variantExact == true }
end

-- The carried bags as they stand: the open visit's own reading, since every bag change at
-- a merchant settles the visit (and announces) before anything else reads them; a fresh
-- walk away from one.
local function currentBags()
    if visit ~= nil and visit.open and visit.bags ~= nil then return visit.bags end
    return snapshotBags()
end

-- The carried items a vendor would buy and the auction house could take, by id with
-- the count carried, skipping the ids `seen` holds.
local function carriedSellable(seen)
    local byId = {}
    for _, held in pairs(currentBags().byKey) do
        -- Stack by stack: one bound stack of an item says nothing about the others.
        for _, slot in ipairs(held.slots) do
            if not slot.bound and not slot.noValue
                and not (seen and seen[held.id]) then
                local entry = byId[held.id]
                if entry == nil then
                    entry = { itemId = held.id, qty = 0, name = held.name }
                    byId[held.id] = entry
                end
                entry.qty = entry.qty + slot.count
            end
        end
    end
    return byId
end

local function byProfit(a, b)
    if a.profit ~= b.profit then return a.profit > b.profit end
    return a.itemId < b.itemId
end

-- The carried stacks worth warning about, largest profit first, at most `limit` (all
-- of them for nil). `seen`, where given, is the set of items already valued this
-- merchant visit: those are skipped, and every item valued here joins it.
worthMore = function(self, limit, seen)
    local out = {}
    local bps, minGain = cutBps(self), (self:VendorWarnMinGain())
    for id, entry in pairs(carriedSellable(seen)) do
        if seen then seen[id] = true end
        local warning = judgeSale(self, id, entry.qty, nil, bps, minGain)
        if warning ~= nil then
            warning.name = entry.name or itemFacts(id)
            out[#out + 1] = warning
        end
    end
    table.sort(out, byProfit)
    if limit ~= nil then
        local cap = math.max(1, math.floor(tonumber(limit) or 20))
        for i = #out, cap + 1, -1 do out[i] = nil end
    end
    return out
end

--- The carried stacks the warning would fire for if they were sold: unbound items a
--- vendor buys that would bring at least twice as much on the auction house after its
--- cut, and the player's minimum profit more. Largest profit first, at most `limit`
--- (default 20). A read of the player's own bags, never an item looked up by name.
function BBB:VendorWorthMoreCarried(limit)
    return worthMore(self, tonumber(limit) or 20)
end

--- Whether the merchant dock has anything to say at this visit: a carried stack the
--- warning would fire for, or (asked later in the visit) a sold stack's warning or a sale
--- the full history could not keep, which the dock must keep showing. Asked once at the
--- merchant's opening by the dock's show edge; it reads the visit's own bag reading, so
--- it walks no bags there, and it stops at the first stack that qualifies.
function BBB:VendorDockShouldShow()
    if visit ~= nil and visit.open then
        if (visit.unrecorded or 0) > 0 then return true end
        for _, warning in ipairs(visit.warnings) do
            if not (type(warning.sale) == "table" and warning.sale.boughtBack) then
                return true
            end
        end
    end
    local bps, minGain = cutBps(self), (self:VendorWarnMinGain())
    for id, entry in pairs(carriedSellable(nil)) do
        if judgeSale(self, id, entry.qty, nil, bps, minGain) ~= nil then return true end
    end
    return false
end

--- The warning as a sentence. `after` says it about a sale already made, with the
--- Buyback pointer; otherwise it is the warning before the sale. The auction figure
--- carries its source and age beside it; nil where the age cannot be stated, since a
--- figure that cannot name its age is not shown.
function BBB:VendorWarningText(warning, after, icons)
    if type(warning) ~= "table" then return nil end
    local name = warning.name or itemFacts(warning.itemId)
        or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", warning.itemId)
    -- Coin textures where a frame draws the sentence, the coin letters in chat.
    local worth, paid
    if icons and callable(self.FormatMoneyIcons) then
        worth = self:FormatMoneyIcons(warning.auctionTotal)
        paid = self:FormatMoneyIcons(warning.vendorTotal)
    elseif callable(self.FormatChatMoney) then
        worth = self:FormatChatMoney(warning.auctionTotal)
        paid = self:FormatChatMoney(warning.vendorTotal)
    end
    local age = figureAge(self, warning.quote, warning.basis)
    if worth == nil or paid == nil or age == nil then return nil end
    if after then
        return BBB.FormatLabel("VENDOR_WARN_SOLD",
            "You sold %s for %s; it is worth %s on the auction house (%s). Buy it back on the merchant's Buyback tab.",
            name, paid, worth, age)
    end
    return BBB.FormatLabel("VENDOR_WARN_BEFORE",
        "%s: a vendor pays %s, the auction house %s (%s). Sell it there instead.",
        name, paid, worth, age)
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
    openTasks = function() return label("VENDOR_OPEN_TASKS", "Open task list") end,
    dockTab = function() return label("VENDOR_DOCK_TAB", "Vendor") end,
    dockWorthMore = function()
        return label("VENDOR_DOCK_WORTH_MORE", "Worth more on the auction house")
    end,
    -- The rule in force, from its own numbers: the player sets the minimum.
    dockNothingWorth = function()
        return BBB.FormatLabel("VENDOR_DOCK_NOTHING_WORTH",
            "Nothing in your bags would bring %d× its vendor price and at least %s more on the auction house, after its cut.",
            WARN_RATIO, coins(BBB, (BBB:VendorWarnMinGain())) or "?")
    end,
    dockNoPrices = function()
        return BBB:VendorNoFiguresText()
            or label("VENDOR_DOCK_NO_PRICES",
                "No market prices here yet. Scan the auction house to check these before you sell.")
    end,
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
-- `BBB:FigureAgeSummary`; no words where it is absent.
local function ageSummary(self, figures)
    if not callable(self.FigureAgeSummary) then return nil, false, true end
    return self:FigureAgeSummary(figures)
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
local function widestSold(measure)
    local best, widest, seen = nil, -1, {}
    for _, row in ipairs(filled.rows) do
        local name = callable(UI.ItemName) and UI.ItemName(row.itemId) or nil
        name = name or row.name
        if type(name) == "string" and not seen[name] then
            seen[name] = true
            local width = measure(name)
            if width > widest then best, widest = name, width end
        end
    end
    return best
end

local HISTORY_COLUMNS = {
    { key = "when", titleKey = "VENDOR_COL_WHEN", titleFallback = "When", width = 76,
        sample = widestWhen, cell = "text", sortable = true },
    -- The item gives the date its room (its icon and hover name it).
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 96, sortable = true,
        want = widestSold },
    -- The merchant drops first as the window narrows; the bought-back note outlives it.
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
    -- The totals follow the search as it narrows the list.
    local narrow = pane.provider.setFilter
    function pane.provider:setFilter(text)
        local answer = narrow(self, text)
        if pane.built and callable(pane.PaintTotals) then pane:PaintTotals() end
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
    if card ~= nil then
        function card.ContentHeight()
            local h = pane.detail and pane.detail:ContentHeight() or 0
            if h <= 0 then return 0 end
            return h + 2 * pad
        end
        -- The stack tells a measured child its width before it measures it: the
        -- sentence folds at the card's inside.
        function card.SetTextWidth(_, width)
            if pane.detail == nil or tonumber(width) == nil then return false end
            return pane.detail:SetTextWidth(width - 2 * inset)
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
    pane:Add(foot, { height = pressHeight })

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

    --- Paint the selected sale's sentence. Answers whether its age counts.
    function pane:PaintDetail()
        local row = pane.selected
        if row == nil then
            say(pane.detail, nil)
            call(pane.detailCard, "Hide")
            call(pane, "Reflow")
            return false
        end
        local name = row.name or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", row.itemId)
        local parts = {}
        if row.merchantText then
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_SOLD_AT",
                "%s ×%d sold to %s for %s (%s each).", name, row.qty, row.merchantText,
                coins(owner, row.totalCopper) or "?", coins(owner, row.unitCopper) or "?")
        else
            parts[#parts + 1] = BBB.FormatLabel("VENDOR_DETAIL_SOLD",
                "%s ×%d sold for %s (%s each).", name, row.qty,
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

        pane:PaintTotals()
        local ticking = paintSource()
        -- The foot.
        -- What the character keeps, and how much of it this range leaves out: the
        -- header counts the range, the totals the sales that stand in it.
        local summary = owner:VendorHistorySummary()
        local held = tonumber(summary.held) or 0
        local older = math.max(0, held - #rows)
        local kept
        if older > 0 then
            kept = BBB.FormatLabel("VENDOR_KEPT_OLDER",
                "%d sales kept on this character, %d of them older than this range.",
                held, older)
        elseif held == 1 then
            kept = label("VENDOR_KEPT_ONE", "1 sale kept on this character.")
        else
            kept = BBB.FormatLabel("VENDOR_KEPT", "%d sales kept on this character.", held)
        end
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
        local count = #(pane.rows or {})
        if count == 1 then return BBB.FormatLabel("VENDOR_SALES_ONE", "%d sale", count) end
        return BBB.FormatLabel("VENDOR_SALES_MANY", "%d sales", count)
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
-- auction (with the Buyback pointer), and the carried stacks the warning fires for.

-- The item with its count ("Linen Cloth ×40"), then the whole stack's Vendor and Auction
-- figures. The figures are the stack's, and a total without its count reads as a unit
-- price, so a name too long for its cell gives way to an ellipsis before the count
-- ("Elixir of Sup... ×20"), fitted in the face on screen; only a cell narrower than the
-- count alone, the list's last resort, could cut the count.
-- THE VENDOR RULE: the item's floor is a ten-letter name with the widest count listed;
-- the vendor's figure gives way only where the dock cannot hold that floor beside both
-- figures, and a longer name is cut to the room that leaves.
local WORTH_SAMPLE = "Copper Ore"
local ELLIPSIS = "..."

-- The probe's words while one is measured (List.lua's measure pattern: one resolver
-- reading a file-level slot, so a measure builds no closure).
local fitting = ""
local function fittingText() return fitting end

-- The longest start of `name` that fits `room` cut to the ellipsis with `count` (the
-- count's own words, " ×20") after it, cut between characters; the count's words alone
-- where no start of the name fits.
local function fitWords(provider, name, count, room)
    local stops = {}
    for i = 1, #name do
        local nextByte = name:byte(i + 1)
        if nextByte == nil or nextByte < 0x80 or nextByte > 0xBF then stops[#stops + 1] = i end
    end
    local best, lo, hi = nil, 1, #stops
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local words = name:sub(1, stops[mid]):gsub("%s+$", "") .. ELLIPSIS .. count
        if provider:measure(words) <= room then
            best, lo = words, mid + 1
        else
            hi = mid - 1
        end
    end
    return best or count:match("^%s*(.-)$")
end

local function makeWorthProvider(host)
    local provider = { rows = {}, index = {}, names = {}, counts = {}, fits = {} }
    provider.probe = UI.Label(host, { font = "body" })
    call(provider.probe, "Hide")
    local function floorSample(measure)
        local widest, width = "", 0
        for i = 1, #provider.rows do
            local count = provider.counts[i]
            local each = count ~= nil and measure(count) or 0
            if each > width then widest, width = count, each end
        end
        return WORTH_SAMPLE .. widest
    end
    provider.columns = {
        { key = "item", titleId = "ITEM", cell = "item", flex = true, sample = floorSample },
        { key = "vendor", titleKey = "VENDOR_COL_VENDOR_PAYS", titleFallback = "Vendor",
            cell = "money", dropOrder = 1 },
        { key = "auction", titleKey = "VENDOR_COL_AUCTION_DOCK", titleFallback = "Auction",
            cell = "money" },
    }
    provider.cache = UI.RowCache(provider.columns)
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end
    function provider:measure(text)
        fitting = text
        call(self.probe, "SetResolver", fittingText)
        fitting = ""
        return UI.TextWidth(self.probe, 0)
    end
    -- Row `id`'s words for an item cell whose name has `room`: whole where they fit,
    -- else cut. Kept per row until the room or the rows change.
    function provider:fitted(id, room)
        if self.fitRoom ~= room then self.fitRoom, self.fits = room, {} end
        local words = self.fits[id]
        if words ~= nil then return words end
        words = self.cache:Get(id, "item")
        local count = self.counts[id]
        if words ~= nil and count ~= nil and self.probe and self:measure(words) > room then
            words = fitWords(self, self.names[id], count, room)
        end
        self.fits[id] = words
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
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        local item = cells.item
        if item then
            -- The cell draws the client's name; the name and count go over it through
            -- the cell's own label. A listed item is cached (its vendor price is item
            -- data), so the cell has no load pending that would redraw the bare name.
            -- Cleared first: the cell writes its name past the label's latch, so the
            -- label may still hold these words while the screen holds the bare name.
            local words = self.cache:Get(id, "item")
            item:SetItem(record.itemId, nil, words)
            local name = item.text
            local list = self.list
            if words ~= nil and list ~= nil and callable(item.NameInset) then
                local width = tonumber(list:ColumnWidth("item"))
                if width ~= nil then words = self:fitted(id, width - item:NameInset()) end
            end
            if words ~= nil and name ~= nil and call(name, "GetText") ~= words then
                call(name, "Clear")
                call(name, "SetUntrusted", words)
            end
        end
        if cells.vendor then cells.vendor:SetCopper(record.vendorTotal) end
        if cells.auction then cells.auction:SetCopper(record.auctionTotal) end
    end
    function provider:sort() return false end
    function provider:setFilter() return true end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        self.names, self.counts, self.fitRoom = {}, {}, nil
        for i, row in ipairs(self.rows) do
            local name = row.name and BBB.SafeEcho(row.name, 64)
                or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", row.itemId)
            local words = BBB.FormatLabel("VENDOR_DOCK_ITEM_COUNT", "%s ×%d", name, row.qty)
            memo(self.cache, i, "item", words)
            -- The count's own words are what follows the name; a phrase that does not
            -- open on the name is never cut.
            if type(words) == "string" and words:sub(1, #name) == name and #words > #name then
                self.names[i], self.counts[i] = name, words:sub(#name + 1)
            end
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
    local bags = currentBags()
    local _, held = next(bags.byKey)
    return held ~= nil and held.id or nil
end

-- The dock's press: the window's Vendor section on the tab the dock names, held while the
-- section is on screen so its own choice does not override it, and never kept past that.
local function openVendorTab(tab)
    if callable(BBB.ShowUIWindow) and BBB:ShowUIWindow() and callable(UI.WindowFrame) then
        local win = UI.WindowFrame()
        if win and callable(win.Select) then pcall(win.Select, win, "vendor") end
        if callable(BBB.SelectLogisticsTab) then
            pcall(BBB.SelectLogisticsTab, BBB, "vendor", tab, { hold = true })
        end
    end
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
    local host = stack:Host()
    local rowHeight = themeRow("header", 22)
    container.visit = UI.TextBlock(host, { maxLines = 3, font = "body", color = "text.hi" })
    stack:Add(container.visit, { measure = true })
    -- A full history on its own muted line under the visit's, not appended to its sentence.
    container.full = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.mid" })
    stack:Add(container.full, { measure = true })
    -- The dock lists this visit only: its pointer at the task list's vendor rows, which
    -- the Vendor section lists and works.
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
    -- was hidden) moves what follows it: the stack measures the callout once more.
    -- Hooked only: the block's own size script re-folds its text.
    local function remeasure() call(stack, "ScheduleReflow") end
    for _, part in ipairs({ callout.title, callout.next, callout.age }) do
        if type(part) == "table" and callable(part.HookScript) then
            pcall(part.HookScript, part, "OnSizeChanged", remeasure)
        end
    end
    local headRow = UI.Frame(host, { height = 16 })
    container.headRow = headRow
    container.heading = UI.Label(headRow, { font = "body", color = "text.head",
        point = { "LEFT", headRow, "LEFT", 0, 0 } })
    if container.heading then container.heading:SetResolver(TEXT.dockWorthMore) end
    stack:Add(headRow, { height = 16 })
    container.list = UI.List(host, {
        emptyState = { titleResolver = TEXT.dockWorthMore,
            becauseResolver = function() return container.emptyText or TEXT.dockNothingWorth() end },
    })
    container.provider = makeWorthProvider(host)
    container.provider.list = container.list
    -- The list's well fills the dock, so the source line and the press stand at its foot.
    if container.list then
        stack:Add(container.list, { fill = true, min = 22 + 2 * 20 })
        if callable(container.list.HookScript) then
            pcall(container.list.HookScript, container.list, "OnSizeChanged", function()
                container.provider:HoldWords()
            end)
        end
    end
    function container:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        self.provider:Refit()
        self.provider:HoldWords()
        call(self.list, "Invalidate")
    end
    if callable(UI.OnThemeChange) then UI.OnThemeChange(container) end
    -- Where the list stands on a realm with no market prices, why it does not: one muted line.
    container.noPool = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.noPool, { measure = true })
    -- Three lines in the dock's 356 units, so the oldest-figure sentence keeps its age.
    container.source = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.low" })
    stack:Add(container.source, { measure = true })
    local foot = UI.Frame(host, { height = rowHeight })
    container.foot = foot
    -- The press goes where the dock points: the task list while it has a vendor task to
    -- work, the history otherwise. As wide as its words ask, at the foot's right as every
    -- dock's presses stand.
    container.open = UI.Button(foot, {
        kind = "secondary", width = 120, height = rowHeight, fit = true, minWidth = 120,
        key = "VENDOR_OPEN_HISTORY", fallback = TEXT.openHistory(),
        point = { "RIGHT", foot, "RIGHT", 0, 0 },
        onClick = function() openVendorTab(container.openTab or "history") end,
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
    local function warningLines(current)
        local lines, figures = {}, {}
        for _, stored in ipairs(current and current.open and current.warnings or {}) do
            local warning = owner:VendorSaleWarning(stored.itemId, stored.qty, stored.vendorTotal)
            if warning ~= nil then
                warning.name = stored.name
                local name = warning.name or itemFacts(warning.itemId)
                    or BBB.FormatLabel("VENDOR_ITEM_FALLBACK", "Item %d", warning.itemId)
                local worth = coins(owner, warning.auctionTotal)
                if worth ~= nil then
                    lines[#lines + 1] = BBB.FormatLabel("VENDOR_WARN_WORTH",
                        "%s ×%d is worth %s on the auction house", name, warning.qty, worth)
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
        local line
        if #standing == 1 then
            local sale = standing[1]
            line = BBB.FormatLabel("VENDOR_DOCK_VISIT_ONE",
                "This visit: sold %s ×%d for %s.",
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
        local unrecorded = current and current.open and current.unrecorded or 0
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
        -- Contained: a raise in another file's read must not cost the sale warnings below.
        local waiting = 0
        if callable(owner.LogisticsTaskListWaiting) then
            local read, count = pcall(owner.LogisticsTaskListWaiting, owner, "vendor")
            waiting = read and tonumber(count) or 0
        end
        local tasks = nil
        if waiting == 1 then
            tasks = label("VENDOR_DOCK_TASKS_ONE",
                "Your task list has 1 vendor task, in the Vendor section.")
        elseif waiting > 1 then
            tasks = BBB.FormatLabel("VENDOR_DOCK_TASKS",
                "Your task list has %d vendor tasks, in the Vendor section.", waiting)
        end
        say(container.tasks, tasks)
        local openTab = waiting > 0 and "plan" or "history"
        if container.openTab ~= openTab and container.open ~= nil then
            container.openTab = openTab
            call(container.open, "SetWords", openTab == "plan" and TEXT.openTasks
                or TEXT.openHistory)
        end
        local warned = paintWarnings()
        -- With no price pool the list of stacks worth more could never fill: the dock
        -- keeps this visit's line, the reason in the list's place, and the history press.
        local poolless = noPricePool(owner)
        container.poolless = poolless
        say(container.noPool, poolless and TEXT.dockNoPrices() or nil)
        local list = poolless and {} or owner:VendorWorthMoreCarried(20)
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
        call(container.list, poolless and "Hide" or "Show")
        container.provider:Fill(list)
        if container.list then container.list:SetProvider(container.provider) end
        container.provider:HoldWords()
        -- Only figures on screen now: the carried list and the warnings valued now.
        local figures = {}
        for _, warning in ipairs(list) do figures[#figures + 1] = warning end
        for _, warning in ipairs(warned) do figures[#figures + 1] = warning end
        container.figures = figures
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
    -- One paint per frame: a sale announces three times (bags, buyback list, money).
    local paintArmed = false
    local function paintSoon()
        paintArmed = false
        container:Repaint()
    end
    listen(function()
        if paintArmed then return end
        if callable(BBB.ClientAfter) and BBB.ClientAfter(0, paintSoon) then
            paintArmed = true
            return
        end
        container:Repaint()
    end)
    call(container, "SetScript", "OnShow", function(self) self:Repaint() end)
    call(container, "SetScript", "OnHide", function() warnUnlessDocked(owner) end)
    paint()
    return true
end

--- The merchant dock's surface entry (UI/AHDock.lua's `Dock:AddSurface` contract).
function BBB:VendorDockSurface()
    return {
        tabKey = "VENDOR_DOCK_TAB", tabFallback = TEXT.dockTab(),
        build = function(container) return buildDock(BBB, container) end,
        contentWidth = function() return UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end,
        contentHeight = function(container)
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
