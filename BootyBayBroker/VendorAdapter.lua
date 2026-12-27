-- The vendor's two actions, `vendor_sell` and `vendor_buy`: selling carried stacks at an open
-- merchant and buying from one, each only from the player's press. It draws nothing. No comment
-- here may name a client call that sells, buys back or moves items: a test counts those names in
-- the whole file.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- ── Tunables ────────────────────────────────────────────────────────────────

-- Bounds one walk of the bags, so that a broken slot count cannot freeze the client.
BBB.VENDOR_MAX_SLOTS_SCANNED = BBB.VENDOR_MAX_SLOTS_SCANNED or 4096

-- Bounds one search of the merchant's rows for the same reason; the largest vendors have a few
-- hundred.
BBB.VENDOR_MAX_MERCHANT_ROWS = BBB.VENDOR_MAX_MERCHANT_ROWS or 512

-- How many buyback slots are read, newest first. The client keeps twelve.
BBB.VENDOR_BUYBACK_WINDOW = BBB.VENDOR_BUYBACK_WINDOW or 12

-- How long to wait for the client to report a purchase before the button is free again.
BBB.VENDOR_SETTLE_SECONDS = BBB.VENDOR_SETTLE_SECONDS or 10

-- How long a bag reading for a purchase the player makes by hand stays valid. A paint that finds
-- the bags unchanged renews it.
BBB.VENDOR_GUIDED_SECONDS = BBB.VENDOR_GUIDED_SECONDS or 600

-- Switches off selling from the panel; the plan's sell checklist stays.
if BBB.VENDOR_DOCK_SELL_ENABLED == nil then BBB.VENDOR_DOCK_SELL_ENABLED = true end

-- Switches off only the press that sells several stacks.
if BBB.VENDOR_DOCK_BATCH_ENABLED == nil then BBB.VENDOR_DOCK_BATCH_ENABLED = true end

-- Blizzard's buyback list holds twelve, so one press never pushes a sale of its own off it. A
-- stored value may lower this, never raise it.
BBB.VENDOR_BATCH_MAX = BBB.VENDOR_BATCH_MAX or 12
local BATCH_CEILING = 12

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Every word here must also be in the website's `task_blocked` set, or a receipt cannot carry it.

local REFUSALS = {
    -- The task was refused, or the plan contradicts itself.
    "plan_stale", "schema_unsupported", "validation_failed", "wrong_realm",
    "wrong_character",
    -- The switches, the client and the moment.
    "adapter_disabled", "adapter_unsupported", "in_combat", "locally_ignored",
    "house_closed", "throttled",
    -- The sell checklist's own.
    "item_absent", "variant_mismatch", "variant_unresolved", "qty_short",
    "slot_locked", "vendor_value_changed", "quote_unavailable",
    -- The panel's sale: another window would take the stack, the cursor is busy, or the slot holds
    -- something this press does not sell.
    "destination_unsupported", "cursor_stuck", "destination_rejects_item",
    -- The purchase's own.
    "merchant_extended_cost", "cap_exceeded", "insufficient_funds",
    -- The client call's own.
    "action_forbidden", "action_blocked", "client_refused",
    "call_refused_unattributed", "revalidation_diff",
}
BBB.VENDOR_REFUSALS = REFUSALS

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end

-- Each refusal as the reason the difference panel shows.
local DIFF_OF_REFUSAL = {
    item_absent = "item_changed",
    variant_mismatch = "item_changed",
    variant_unresolved = "item_changed",
    qty_short = "qty_changed",
    slot_locked = "revalidation_raised",
    vendor_value_changed = "price_changed",
    quote_unavailable = "revalidation_raised",
    destination_unsupported = "revalidation_raised",
    cursor_stuck = "revalidation_raised",
    destination_rejects_item = "item_changed",
    merchant_extended_cost = "revalidation_raised",
    cap_exceeded = "cap_changed",
    insufficient_funds = "funds_changed",
    plan_stale = "plan_stale",
    wrong_realm = "realm_changed",
    wrong_character = "realm_changed",
    house_closed = "revalidation_raised",
    client_refused = "revalidation_raised",
    call_refused_unattributed = "revalidation_raised",
    action_forbidden = "revalidation_raised",
    action_blocked = "revalidation_raised",
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- Takes a `pcall`'s answers and gives them back. An error caught in a press goes on the list that
-- `/bbb errors` opens: the bar can only say that there was one.
local function noted(ok, ...)
    if not ok and callable(BBB.NoteFault) then BBB.NoteFault("event", (...), "press") end
    return ok, ...
end

-- Answers ok and the values, never a raise: these paths run inside a click, which the client does
-- not protect.
local function guarded(fn, ...)
    if not callable(fn) then return false end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok then return false end
    return true, a, b, c, d
end

local function refuse(reason, detail)
-- Catches a new refusal that was not added to the vocabulary, which would show as nothing.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local field = ActionKit.field
local diffFor = ActionKit.diffFor(DIFF_OF_REFUSAL)

-- A stack the player locked: `locally_ignored` in a receipt, "Locked" on screen.
local function heldDiff()
    local diff = diffFor("locally_ignored")
    diff.held = true
    return diff
end

-- An item the player keeps: `locally_ignored` in a receipt, "Kept" on screen.
local function keptDiff()
    local diff = diffFor("locally_ignored")
    diff.kept = true
    return diff
end

-- Whether the player keeps `itemId` from every sale. A read that raises counts as kept.
-- `VendorHistory.lua`, which answers, loads after this file.
local function keptItem(self, itemId)
    if not callable(self.VendorSellKept) then return false end
    local ok, kept = pcall(self.VendorSellKept, self, itemId)
    return not ok or kept ~= false
end

local function positive(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 then return nil end
    return math.floor(n)
end

local inCombat = ActionKit.inCombat

-- The base item id of an `i:<id>[:<variant>]` key, or nil.
local function itemIdOf(key)
    if type(key) ~= "string" then return nil end
    local id = key:match("^i:(%d+)")
    return id and tonumber(id) or nil
end

-- ── The client's merchant calls ─────────────────────────────────────────────
--
-- Chosen by which functions exist, never by the game version.

-- Retail and WoW Forever read a row through `C_MerchantFrame` alone, the Classic clients through the
-- older getter.
local function merchantApi()
    local ns = _G.C_MerchantFrame
    local api = nil
    if type(ns) == "table" and callable(ns.GetItemInfo) and callable(_G.GetMerchantNumItems) then
        api = { count = _G.GetMerchantNumItems, struct = ns.GetItemInfo, modern = true }
    elseif callable(_G.GetMerchantNumItems) and callable(_G.GetMerchantItemInfo) then
        api = { count = _G.GetMerchantNumItems, info = _G.GetMerchantItemInfo, modern = false }
    end
    if api == nil then return nil end
    api.link = _G.GetMerchantItemLink
    api.maxStack = _G.GetMerchantItemMaxStack
    return api
end

-- nil for a row the client does not answer for.
local function readMerchantRow(api, index)
    if api.modern then
        local ok, info = guarded(api.struct, index)
        if not ok or type(info) ~= "table" then return nil end
        -- The struct's names differ from the tuple's: the lot size is `stackCount` and the currency
        -- flag `hasExtendedCost`.
        return {
            index = index,
            price = tonumber(info.price),
            stack = tonumber(info.stackCount),
            available = tonumber(info.numAvailable),
            extendedCost = info.hasExtendedCost and true or false,
            purchasable = info.isPurchasable ~= false,
        }
    end
    -- The older tuple: name, texture, price, quantity, numAvailable, isPurchasable, isUsable,
    -- extendedCost, currencyID, spellID.
    local ok, name, _, price, quantity, numAvailable, isPurchasable, _, extendedCost =
        pcall(api.info, index)
    if not ok or name == nil then return nil end
    return {
        index = index,
        price = tonumber(price),
        stack = tonumber(quantity),
        available = tonumber(numAvailable),
        extendedCost = extendedCost and true or false,
        purchasable = isPurchasable ~= false,
    }
end

-- The item key of a merchant row, or nil and false where the client will not say. An index alone
-- does not prove which item is bought, so a row without a link is refused.
local function merchantKey(api, index)
    if not callable(api.link) then return nil, false end
    local ok, link = guarded(api.link, index)
    if not ok or type(link) ~= "string" then return nil, false end
    local id, variant, representable = BBB.Containers.ParseItemLink(link)
    if id == nil or not representable then return nil, false end
    if variant then return "i:" .. id .. ":" .. variant, true end
    return "i:" .. id, true
end

-- Asks the frame, because the getters answer nothing both at a closed merchant and where they do
-- not exist.
local function merchantOpen()
    local frame = _G.MerchantFrame
    if type(frame) ~= "table" or not callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- Finds a merchant row by its item, because indices shift between clicks. The second answer says
-- whether some row on the way could not be named.
local function merchantRowFor(api, itemKey)
    local okCount, count = guarded(api.count)
    local rows = okCount and positive(count) or 0
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_MAX_MERCHANT_ROWS, 512)))
    local unreadable = false
    for index = 1, math.min(rows or 0, ceiling) do
        local key, readable = merchantKey(api, index)
        if key == nil and not readable then
            unreadable = true
        elseif key == itemKey then
            local found = readMerchantRow(api, index)
            if found ~= nil then return found, unreadable end
        end
    end
    return nil, unreadable
end

-- One row of the open merchant's as it stands, for BBB:MerchantRows: every answer read plain, and
-- one the client keeps to itself never taken for "no". nil where it does not say which item it is.
local function merchantOffer(api, index)
    local okLink, link = guarded(api.link, index)
    link = okLink and BBB.PlainValue(link) or nil
    if type(link) ~= "string" then link = nil end
    local id, version = BBB.Containers.ParseItemLink(link)
    version = version or BBB.Containers.PriceVariantOf(link)
    -- The client names the item before its data, and so its link, has loaded.
    local okId, own = guarded(_G.GetMerchantItemID, index)
    id = okId and positive(BBB.PlainValue(own)) or id
    if id == nil then return nil end
    local name, price, lot, stock, sold, extended
    if api.modern then
        local ok, info = guarded(api.struct, index)
        if not ok or type(info) ~= "table" then return nil end
        name, price, lot, stock = info.name, info.price, info.stackCount, info.numAvailable
        sold = BBB.PlainValue(info.isPurchasable) == true
        extended = BBB.PlainValue(info.hasExtendedCost) ~= false
    else
        local ok, said, _, copper, quantity, available, purchasable, _, currency = pcall(api.info, index)
        if not ok or said == nil then return nil end
        name, price, lot, stock = said, copper, quantity, available
        sold, extended = purchasable ~= false, currency and true or false
    end
    -- -1 is the client's own word for no end of them.
    local held = nil
    if type(stock) ~= "nil" then
        held = tonumber(BBB.PlainValue(stock)) or false
        if held and held < 0 then held = nil end
    end
    name = BBB.PlainValue(name)
    return {
        index = index, itemId = id, link = link, version = version,
        name = type(name) == "string" and name ~= "" and name or nil,
        price = positive(BBB.PlainValue(price)) or 0,
        lot = math.max(1, positive(BBB.PlainValue(lot)) or 1),
        stock = held, sold = sold, extended = extended,
    }
end

--- What is left of goods a merchant sells `lot` at a time, in units. No client says whether his count is
--- of lots or of units: under one lot it can only be of lots, and from there on it is taken for units,
--- which never promises goods he does not have.
function BBB.MerchantStockUnits(stock, lot)
    return stock < lot and stock * lot or stock
end

--- What the open merchant sells, read now and in his order: `{ { index, itemId, link, version, name,
--- price, lot, stock, sold, extended } }`. `price` is copper for one lot of `lot` units, 0 where he
--- asks no gold or the client does not say; `stock` how many he has left, nil for no end of them, false
--- where the client does not say; `version` the version of its item the link names; `sold` whether he
--- sells it to this character; `extended` whether a currency is, or may be, part of the price. Empty
--- with no merchant open.
function BBB:MerchantRows()
    local api = merchantApi()
    local okCount, count = false, nil
    if api ~= nil then okCount, count = guarded(api.count) end
    count = okCount and positive(BBB.PlainValue(count)) or 0
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_MAX_MERCHANT_ROWS, 512)))
    local out = {}
    for index = 1, math.min(count, ceiling) do out[#out + 1] = merchantOffer(api, index) end
    return out
end

-- One walk of the bags, in two maps:
-- - `byKey`: per exact item key, the total and the largest stack, the same over the stacks the
--   player has not locked (`free`, `freeLargest`), and the units in locked ones (`heldUnits`)
-- - `byId`: per base item id, the first readable stack, and the first whose link could not be read
local function bagIndex(api, containers)
    local byKey, byId = {}, {}
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.VENDOR_MAX_SLOTS_SCANNED)
        for slot = 1, slots do
            local record = BBB.Containers.readSlot(api, bag, slot)
            if record then
                if record.key ~= nil then
                    local entry = byKey[record.key]
                    if entry == nil then
                        entry = { total = 0, free = 0, heldUnits = 0 }
                        byKey[record.key] = entry
                    end
                    entry.total = entry.total + record.count
                    if entry.largest == nil or record.count > entry.largest.count then
                        entry.largest = record
                    end
                    -- A locked stack is counted but never offered.
                    if BBB.Containers.playerHeld(bag, slot) then
                        entry.heldUnits = entry.heldUnits + record.count
                    else
                        entry.free = entry.free + record.count
                        if entry.freeLargest == nil or record.count > entry.freeLargest.count then
                            entry.freeLargest = record
                        end
                    end
                end
                if record.linkId ~= nil then
                    local held = byId[record.linkId]
                    if held == nil then
                        held = {}
                        byId[record.linkId] = held
                    end
                    if record.readable then
                        held.variant = held.variant or record
                    else
                        held.unreadable = held.unreadable or record
                    end
                end
            end
        end
    end
    return { byKey = byKey, byId = byId }
end

-- The largest unlocked stack of `key`, if the unlocked ones hold at least `qty`; then the largest
-- of any, an unreadable stack of the same item, and another variant of it.
local function anchorFrom(index, key, qty)
    local held = index.byKey[key]
    local seen = held and held.largest or nil
    local best = (held ~= nil and held.free >= qty) and held.freeLargest or nil
    local id = itemIdOf(key)
    local other = (id ~= nil) and index.byId[id] or nil
    -- The caller uses these two only when no stack of `key` was found.
    return best, seen, other and other.unreadable or nil, other and other.variant or nil
end

local function carriedFrom(index, key)
    local held = index.byKey[key]
    return held and held.total or 0
end

local function carriedCount(api, containers, key)
    return carriedFrom(bagIndex(api, containers), key)
end

-- ── What a vendor pays ──────────────────────────────────────────────────────
--
-- It is the eleventh return of the item getter; no merchant call tells it.

local function itemGetter()
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.GetItemInfo) then return ns.GetItemInfo end
    if callable(_G.GetItemInfo) then return _G.GetItemInfo end
    return nil
end

-- The name a sale of the item is booked under; nil while the client has not loaded it.
local function itemNameOf(itemId)
    local getter = itemGetter()
    if getter == nil or itemId == nil then return nil end
    local ok, name = pcall(getter, itemId)
    name = ok and BBB.PlainValue(name) or nil
    return type(name) == "string" and name ~= "" and name or nil
end

-- What a vendor pays for one, in copper, and the item's name. The price is nil while the client has
-- not loaded the item, or where no merchant buys the stack `source` (`BBB:MerchantRefuses`).
local function itemValue(self, itemKey, source)
    local getter = itemGetter()
    local id = itemIdOf(itemKey)
    if getter == nil or id == nil then return nil, nil end
    local ok, name, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getter, id)
    if not ok then return nil, nil end
    local copper = positive(sellPrice)
    if callable(self.MerchantRefuses)
        and self:MerchantRefuses(id, source and source.bag, source and source.slot) then
        copper = nil
    end
    if copper == nil then
        -- Asks the client to load the item. The answer comes later with `GET_ITEM_INFO_RECEIVED`,
        -- and the row can then be prepared.
        local loader = _G.C_Item
        if type(loader) == "table" and callable(loader.RequestLoadItemDataByID) then
            guarded(loader.RequestLoadItemDataByID, id)
        end
        return nil, type(name) == "string" and name or nil
    end
    return copper, type(name) == "string" and name or nil
end

-- ── The plan side ───────────────────────────────────────────────────────────

local planState = ActionKit.planState
-- Refuses a task that belongs to the other action, buy or sell.
local actionFor = ActionKit.actionFor
local locallyIgnored = ActionKit.locallyIgnored
local taskRecord = ActionKit.taskRecord

-- ── Purchases the player makes in Blizzard's window ─────────────────────────
--
-- An item arriving counts as the task's purchase only while a merchant offering it is open and none
-- of these windows, which also bring items, is.
local OTHER_ITEM_SOURCES = { "BankFrame", "GuildBankFrame", "MailFrame", "TradeFrame" }

local function frameShown(name)
    local frame = _G[name]
    if type(frame) ~= "table" or not callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

local function purchaseContext(itemKey)
    if not merchantOpen() then return false end
    for _, name in ipairs(OTHER_ITEM_SOURCES) do
        if frameShown(name) then return false end
    end
    local api = merchantApi()
    if api == nil or not callable(api.link) then return false end
    return merchantRowFor(api, itemKey) ~= nil
end

local serverNow = ActionKit.serverNow

-- Without a clock the reading counts as expired, so that it cannot stand forever.
local function handoffLapsed(self, at)
    local now = serverNow(self)
    if now == nil or type(at) ~= "number" then return true end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_GUIDED_SECONDS, 600)))
    return now - at > ceiling
end

-- ── What a task has already bought or sold, kept across a reload ────────────
--
-- A task can take several purchases or sales. After a reload the old plan is still loaded, so what
-- a task has done is the larger of the plan's `progress.qty` and this record. Kept per character,
-- one entry per task; a new revision starts it again.
local BOUGHT, SOLD = "vendorBuyProgress", "vendorSellProgress"

local function progressStore(create, arm)
    return ActionKit.progressStore(arm, create)
end

-- Purchases whose result was still unknown when the wait ended, and which may arrive later in this
-- session. Until then the bags alone do not count them. `lateTab` is the length of the Buyback tab
-- as each was last read.
local lateRead = setmetatable({}, { __mode = "k" })
local lateTab = setmetatable({}, { __mode = "k" })
-- Purchases still awaited whose task a new plan removed, kept for this merchant visit. The limit is
-- the plan's 200 action tasks and one more.
local departed = {}
local MAX_PENDING_LOTS = 201

-- A purchase in flight is saved as the entry's `pending`, because a reload ends the wait for it.
-- Answers how far the bags have risen since the click, or nil where they cannot be read.
local function lotRise(pending, current)
    if type(pending) ~= "table" or type(pending.key) ~= "string" then return nil end
    local frozen = positive(pending.frozenQty) or 0
    if frozen > 0 then return frozen end
    if handoffLapsed(BBB, pending.lateFrom) then return 0 end
    local carried = positive(pending.carried)
    if carried == nil then return nil end
    if current ~= nil then return current - carried end
    local api = BBB.Containers.readApi()
    if api == nil then return nil end
    return carriedCount(api, BBB.Containers.carriedBags(), pending.key) - carried
end

-- What the bags show of an unresolved purchase, never more than was ordered.
local function lotLanded(pending, current)
    if not ActionKit.sameGeneration(BBB, pending) or lateRead[pending] then return 0 end
    local qty, rise = positive(pending.qty), lotRise(pending, current)
    if qty == nil or rise == nil or rise <= 0 then return 0 end
    return math.min(rise, qty)
end

-- What is recorded for a task, its entry, and the plan's own figure.
local function bookedSoFar(arm, uid, revision, record)
    local store = progressStore(false, arm)
    local entry = store and store[uid] or nil
    if type(entry) ~= "table" or entry.revision ~= revision or (arm == BOUGHT
        and entry.collectionGeneration ~= nil and not ActionKit.sameGeneration(BBB, entry)) then
        entry = nil
    end
    local progress = type(record) == "table" and (arm ~= BOUGHT
        or (record.kind == "vendor" and record.revision == revision)) and record.progress or nil
    local planned = type(progress) == "table" and positive(progress.qty) or 0
    return math.max(positive(entry and entry.qty) or 0, planned), entry, planned
end

-- What counts against a task, an unresolved purchase included as far as the bags show it.
local function doneSoFar(arm, uid, revision, record)
    local done, entry = bookedSoFar(arm, uid, revision, record)
    return done + lotLanded(entry and entry.pending)
end

-- The kind of each task the plan shows, and how many it holds that it cannot show.
local function taskKinds(self)
    if not callable(self.WorkflowTasks) then return end
    local ok, tasks, hidden = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return end
    local live = {}
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" and type(task.taskUid) == "string" then
            live[task.taskUid] = task.kind
        end
    end
    return live, hidden
end

-- Drops entries of tasks the plan no longer has. One with an unresolved purchase goes only when a
-- new purchase needs the room (`replacement`). A task the plan cannot show may come back whole, so
-- while there is one the others go only to make room.
local function prune(self, store, uid, replacement)
    local live, hidden = taskKinds(self)
    if not live or not store then return end
    local count = store[uid] == nil and 1 or 0
    for _ in pairs(store) do count = count + 1 end
    if hidden ~= 0 and count <= MAX_PENDING_LOTS then return end
    for key, entry in pairs(store) do
        local kept = type(entry) == "table" and entry.pending or nil
        if key ~= uid and live[key] ~= "vendor" and (replacement or not kept) then
            if kept then
                if lateRead[kept] then departed[key] = entry end
                lateRead[kept] = nil
            end
            store[key] = nil
        end
    end
end

local function recordSold(self, uid, revision, qty)
    local total = bookedSoFar(SOLD, uid, revision, taskRecord(self, uid)) + qty
    local store = progressStore(true, SOLD)
    if store == nil then return total end
    store[uid] = { revision = revision, qty = total }
    prune(self, store, uid)
    return total
end

-- Keeps the earliest time of what it sums up, so that a newer consent can exclude the older part
-- from reports, while the local total still prevents buying twice.
local function buyEntry(self, uid, revision, stamp)
    local done, prior, reported = bookedSoFar(BOUGHT, uid, revision, taskRecord(self, uid))
    local at = stamp.capturedAt
    if ActionKit.canReportPending(self, prior) and ActionKit.canReportPending(self, stamp) then
        local known = math.min(done, positive(prior.reportedQty) or 0)
        if known > reported then
            reported, at = known, math.min(prior.capturedAt, at)
        end
    end
    return { revision = revision, qty = done, pending = prior and prior.pending, reportedQty = reported,
        collectionGeneration = stamp.collectionGeneration, taskSyncAllowed = stamp.taskSyncAllowed,
        capturedAt = at }
end

-- Saves the purchase just made as its task's `pending`, on top of what was already recorded, so
-- that it can be resolved even after the plan drops the task.
local function keepLot(self, prepared, pending)
    prepared.keptLot = pending
    if pending.carried == nil then return end
    local store = progressStore(true, BOUGHT)
    if store == nil then return end
    local uid, revision = prepared.taskUid, prepared.taskRevision
    prune(self, store, uid, true)
    local entry = buyEntry(self, uid, revision, pending)
    entry.pending = pending
    store[uid] = entry
end

local function dropLot(uid, kept)
    if type(kept) ~= "table" then return end
    lateRead[kept] = nil
    local store = progressStore(false, BOUGHT)
    local entry = store and store[uid] or nil
    if type(entry) == "table" and entry.pending == kept then entry.pending = nil end
end

-- Takes what a late reading credited off the saved purchase, and drops it once nothing is left.
local function shrinkLot(uid, kept, bought, spent)
    local left = (positive(kept.qty) or 0) - bought
    if left <= 0 or kept.frozenQty > 0 then
        dropLot(uid, kept)
        return
    end
    kept.qty, kept.carried = left, (positive(kept.carried) or 0) + bought
    local whole = positive(kept.totalCopper)
    if whole ~= nil then kept.totalCopper = math.max(0, whole - (spent or 0)) end
end

-- ── Money with a named source ───────────────────────────────────────────────

local legendEntry = ActionKit.legendEntry

-- A money field in copper, or nil. The second answer is true when there is a figure whose source
-- cannot be named: neither show it nor treat it as missing.
local function moneyLeaf(action, key)
    local leaf = type(action) == "table" and action[key] or nil
    if type(leaf) ~= "table" then return nil, false end
    local copper = positive(leaf.copper)
    if copper == nil then return nil, false end
    if legendEntry(action, leaf) == nil then return nil, true end
    return copper, false
end

-- ── Receipts and ledger rows ────────────────────────────────────────────────

local receipt = ActionKit.receipt

local function blockedReceipt(self, prepared, reason)
    if prepared == nil then return false end
    return ActionKit.blockedReceipt(self, prepared.taskUid, prepared.taskRevision, reason)
end

-- Whether the queue of receipts is full. Both actions then refuse, because the record of the
-- player's gold would be lost.
local function evidenceFull(self)
    if not callable(self.WorkflowReceiptCapacity) then return false end
    local ok, capacity = pcall(self.WorkflowReceiptCapacity, self)
    if not ok or type(capacity) ~= "table" then return false end
    return capacity.full == true
end

-- `bag_diff`: no client event names what moved, so the bags are the evidence.
local function ledgerRow(self, kind, row)
    if not callable(self.RecordLedgerObservation) then return end
    pcall(self.RecordLedgerObservation, self, kind, {
        basis = "bag_diff",
        itemId = row.itemId,
        itemName = row.itemName,
        qty = row.qty,
        unitCopper = row.unitCopper,
        totalCopper = row.totalCopper,
        observedAt = row.observedAt,
    })
end

-- ── A purchase kept across a session's end ──────────────────────────────────

-- What `n` units of a saved purchase cost, never more than its total.
local function lotSpend(kept, n)
    local whole, unit = positive(kept.totalCopper), positive(kept.unitCopper)
    if whole ~= nil and n >= (positive(kept.qty) or 0) then return whole end
    if unit == nil then return nil end
    if whole ~= nil and unit * n > whole then return whole end
    return unit * n
end

-- Every way a purchase is confirmed ends here, so all report the same running total, which it
-- answers. `quiet` counts it locally against buying twice, without reporting a purchase nobody
-- proved.
local function creditPurchase(self, uid, revision, lot, qty, spent, quiet)
    local entry = buyEntry(self, uid, revision, lot)
    local report = not quiet and ActionKit.canReportPending(self, lot)
        and lot.planSequence ~= nil and lot.deviceRef ~= nil and revision ~= nil
    local before = entry.reportedQty
    entry.qty = entry.qty + qty
    if report then entry.reportedQty = before + qty end
    local store = progressStore(true, BOUGHT)
    if store then store[uid] = entry end
    if quiet then return entry.qty end
    if report then
        local frozen = { planSequence = lot.planSequence, deviceRef = lot.deviceRef,
            taskRevision = revision }
        ActionKit.taskReceipt(self, "action_result_observed", uid,
            { payload = { result = "confirmed", progress = { qty = entry.reportedQty } } }, frozen)
        local wanted = positive(lot.requestedQty) or 0
        if before < wanted and entry.reportedQty >= wanted then
            ActionKit.taskReceipt(self, "task_completed", uid, nil, frozen)
        end
    end
    if type(lot.capturedAt) ~= "number" then return entry.qty end
    local itemId = itemIdOf(lot.key or lot.itemKey)
    -- The merchant's own record leaves these units out, but for those it booked as he closed.
    local left = qty
    if itemId ~= nil and callable(self.MerchantBooksClaim) then
        local ok, had = pcall(self.MerchantBooksClaim, self, itemId, qty)
        left = qty - math.min(qty, ok and positive(had) or 0)
    end
    if left == 0 and qty > 0 then return entry.qty end
    if left < qty and spent ~= nil then spent = math.floor(spent * left / qty + 0.5) end
    ledgerRow(self, "vendor_purchase_observed", {
        itemId = itemId, itemName = itemNameOf(itemId), qty = left,
        unitCopper = positive(lot.unitCopper), totalCopper = spent, observedAt = lot.ledgerAt or lot.capturedAt })
    return entry.qty
end

local function bookLot(self, uid, entry, credit, quiet)
    local kept = entry.pending
    entry.pending, lateRead[kept] = nil, nil
    if credit > 0 and ActionKit.sameGeneration(self, kept) then
        creditPurchase(self, uid, entry.revision, kept, credit, lotSpend(kept, credit), quiet)
    end
end

local pending

-- Settles purchases left over from earlier sessions. One of this session waits for its own late
-- reading, unless the next purchase would overwrite its only record. Answers whether the next
-- purchase may go ahead.
local function resolveKeptLots(self, nextBuy, live)
    local store = progressStore(false, BOUGHT)
    if store == nil then return true end
    for uid, entry in pairs(departed) do
        if not store[uid] then
            store[uid], lateRead[entry.pending] = entry, uid
        end
        departed[uid] = nil
    end
    local ready, count = true, 0
    for uid, entry in pairs(store) do
        local kept = type(entry) == "table" and entry.pending or nil
        if kept ~= nil and (not ActionKit.sameGeneration(self, kept)
            or type(kept.key) ~= "string" or positive(kept.carried) == nil) then
            store[uid] = nil
        elseif kept and not (pending and pending.prepared.keptLot == kept) then
            local active = lateRead[kept] and kept.frozenQty == 0
            local displaced = nextBuy and (uid == nextBuy.taskUid or live[uid] ~= "vendor")
            if active and handoffLapsed(self, kept.lateFrom) then
                dropLot(uid, kept)
            elseif not active or displaced then
                local rise = lotRise(kept)
                if rise == nil then
                    if displaced or (nextBuy and kept.key == nextBuy.itemKey) then ready = false end
                elseif not active or rise > 0 then
                    if active and not purchaseContext(kept.key) then rise = 0 end
                    bookLot(self, uid, entry, math.max(0, math.min(rise, positive(kept.qty) or 0)))
                end
            end
            if nextBuy and uid ~= nextBuy.taskUid and entry.pending then count = count + 1 end
        end
    end
    return ready and count < MAX_PENDING_LOTS
end

-- Units that arrived before the next purchase of the same item belong to the previous one. Must be
-- read before that purchase is made.
local function precedingLot(key)
    local store = progressStore(false, BOUGHT)
    for kept, uid in pairs(lateRead) do
        local entry = store and store[uid]
        if entry and entry.pending == kept and kept.frozenQty == 0 and kept.key == key then
            local rise = purchaseContext(kept.key) and lotRise(kept) or 0
            return uid, kept, math.max(0, math.min(rise or 0, kept.qty)), entry.revision
        end
    end
end

-- ── Waiting for a purchase ──────────────────────────────────────────────────
--
-- The client reports no result for a purchase, and the bags still read as before in the same frame.
-- So the answer is `unknown` until a bag update shows the item's count changed, or the wait ends. A
-- frame of its own, because AceEvent keeps one handler per event for the whole addon and `Bags.lua`
-- holds this one.
local settleFrame = nil
local settleArmed = false

-- Other bag changes fire this event too, so it counts only once the bought item's count has moved.
-- If the bags cannot be read, the first event counts.
local function onSettleEvent()
    if pending == nil or pending.reported then return end
    local api = BBB.Containers.readApi()
    local now = api ~= nil and carriedCount(api, BBB.Containers.carriedBags(), pending.itemKey)
        or nil
    if now == nil or type(pending.before) ~= "number" or now ~= pending.before then
        pending.reported = true
    end
end

local function armSettle(self, prepared)
    pending = {
        taskUid = prepared.taskUid,
        at = nil,
        reported = false,
        itemKey = prepared.itemKey,
        before = type(prepared.before) == "table" and prepared.before.carried or nil,
        prepared = prepared,
    }
    if callable(self.ServerNow) then
        local ok, now = pcall(self.ServerNow, self)
        if ok and type(now) == "number" then pending.at = now end
    end
    if settleFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", onSettleEvent)
        settleFrame = frame
    end
    if settleArmed then return end
    -- `RegisterEvent` raises on an event the client does not have; the timeout still ends the wait.
    pcall(settleFrame.RegisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    settleArmed = true
end

local function disarmSettle()
    if settleFrame and settleArmed and callable(settleFrame.UnregisterEvent) then
        pcall(settleFrame.UnregisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    end
    settleArmed = false
end

-- Without a clock the wait never times out, so a purchase is never called failed too early.
local function settleDone(self)
    return ActionKit.settleDone(self, pending, BBB.VENDOR_SETTLE_SECONDS)
end

-- ── The session latches ─────────────────────────────────────────────────────
--
-- Once the client blocks a call, that action stays off for the session and the player trades by
-- hand. Buying and selling latch separately.
local latched = false
local saleLatched = false

--- Lets the player try the buy button again.
function BBB:VendorClearLatch()
    latched = false
    return true
end

--- Lets the player try the sale again.
function BBB:VendorClearSellLatch()
    saleLatched = false
    return true
end

local function latch(self, reason)
    latched = true
    ActionKit.degrade(self, "vendor_buy", reason)
end

local function saleLatch(self, reason)
    saleLatched = true
    ActionKit.degrade(self, "vendor_sell", reason)
end

-- ── The sales in flight ─────────────────────────────────────────────────────
--
-- Each is `{ taskUid, bag, slot, itemId, link, count, at, batch }` until a read of its slot settles
-- it. Only the stacks of one press (`batch`) may be in flight together. A sale and a purchase never
-- are, because both are read off the same bags.
local saleFlights = {}

local function dropFlight(held)
    for i = #saleFlights, 1, -1 do
        if saleFlights[i] == held then table.remove(saleFlights, i) end
    end
end

local function flightOf(uid, bag, slot)
    for i = #saleFlights, 1, -1 do
        local held = saleFlights[i]
        if held.taskUid == uid and held.bag == bag and held.slot == slot then return held end
    end
    return nil
end

-- Without a clock it never ends.
local function saleWindowEnded(self, held)
    if held.over then return true end
    local now = ActionKit.serverNow(self)
    if now == nil or type(held.at) ~= "number" then return false end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_SETTLE_SECONDS, 10)))
    return now - held.at >= ceiling
end

-- Defined below, because `saleSettled` needs it here.
local resolveSale

-- Whether no sale is in flight, leaving aside the stacks of the press `batch`.
local function saleSettled(self, batch)
    local held = {}
    for i, flight in ipairs(saleFlights) do held[i] = flight end
    for _, flight in ipairs(held) do
        if batch == nil or flight.batch ~= batch then
            local word = resolveSale(self, flight)
            if word == "pending" or word == "asking" then return false end
        end
    end
    return true
end

-- ── describe: what this client can do ───────────────────────────────────────

local function familyEnabled(self, family)
    if not callable(self.ActionFamilyEnabled) then return false, "api_absent" end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not ok or enabled ~= true then return false, "kill_switch_off" end
    return true
end

-- Whether `family` works on this client. Reads only, never a price and no server request, so an
-- idle panel may ask at any time.
function BBB:VendorDescribe(family)
    self:VendorEnsureAdapter()
    if family ~= "vendor_sell" and family ~= "vendor_buy" then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    local enabled, why = familyEnabled(self, family)
    if not enabled then
        return { available = false, reason = why, generation = "n/a" }
    end
    if type(BBB.Containers) ~= "table" or not callable(BBB.Containers.ParseItemLink) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if family == "vendor_sell" then
        -- The sale's own call is looked for only at the click, which refuses where the client has
        -- none.
        if BBB.Containers.readApi() == nil or itemGetter() == nil then
            return { available = false, reason = "api_absent", generation = "n/a" }
        end
        return { available = true, reason = "ok", generation = "n/a" }
    end
    local api = merchantApi()
    if api == nil or not callable(api.link) or not callable(_G.BuyMerchantItem) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── The sell checklist (the plan's sell rows) ───────────────────────────────

-- Per visit and item key, how far into the visit's list of sales the sell rows have already
-- counted, so that a sale counts for one task only.
local soldCredit = {}

local function saleKey(sale)
    local variant = positive(sale.variant) or 0
    if variant > 0 then return "i:" .. tostring(sale.itemId) .. ":" .. variant end
    return "i:" .. tostring(sale.itemId)
end

-- The merchant visit `VendorHistory.lua` holds (the one of `serial`, if given), or nil.
local function currentVisit(self, serial)
    if not callable(self.VendorVisit) then return nil end
    local ok, visit = pcall(self.VendorVisit, self, serial)
    if not ok or type(visit) ~= "table" or type(visit.sales) ~= "table"
        or visit.serial == nil then
        return nil
    end
    return visit
end

-- The visit of `serial`, open or closed, or nil once the history dropped it.
local function visitOf(self, serial)
    if serial == nil then return nil end
    local visit = currentVisit(self, serial)
    if visit == nil or visit.serial ~= serial then return nil end
    return visit
end

-- The counted positions of one visit. A new visit clears out those the history no longer holds.
local function creditOf(self, serial)
    local through = soldCredit[serial]
    if through == nil then
        for held in pairs(soldCredit) do
            if visitOf(self, held) == nil then soldCredit[held] = nil end
        end
        through = {}
        soldCredit[serial] = through
    end
    return through
end

-- Sales already credited to a task, per item key: `{ serial, at, qty }`. If the player buys one
-- back, the next sales of that item make up for it before they count for a task.
local credited = {}

-- How many credited units the player has since bought back.
local function owedOf(self, itemKey)
    local owed = 0
    for _, entry in ipairs(credited[itemKey] or {}) do
        -- What was sold at a visit the history has dropped can no longer be bought back.
        local visit = visitOf(self, entry.serial)
        local sale = visit and visit.sales[entry.at] or nil
        if type(sale) == "table" then
            local standing = not sale.boughtBack and positive(sale.qty) or 0
            if standing < entry.qty then owed = owed + entry.qty - standing end
        end
    end
    return owed
end

-- Takes the owed units off a quantity and its proceeds.
local function lessOwed(qty, proceeds, owed)
    if owed <= 0 or qty <= 0 then return qty, proceeds end
    local kept = math.max(0, qty - owed)
    return kept, math.floor(proceeds * kept / qty)
end

-- The sales of `itemKey` between two positions of a visit, without those bought back: units and
-- copper.
local function visitSales(visit, itemKey, from, through)
    local qty, proceeds = 0, 0
    for i = from, math.min(through, #visit.sales) do
        local sale = visit.sales[i]
        if type(sale) == "table" and not sale.boughtBack and saleKey(sale) == itemKey then
            qty = qty + (positive(sale.qty) or 0)
            proceeds = proceeds + (positive(sale.total) or 0)
        end
    end
    return qty, proceeds
end

-- The visit during which each sell task's row was first read. Sales from that visit on count for
-- the task, at whichever merchant they were made.
local sellSince = {}

-- Only the first reading of a task's revision counts. Also drops tasks the plan no longer has.
local function readSince(self, uid, serial)
    local record = taskRecord(self, uid)
    local revision = record and record.revision or nil
    local held = sellSince[uid]
    if held ~= nil and held.revision == revision then return end
    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            local live = {}
            for i = 1, #tasks do
                local task = tasks[i]
                if type(task) == "table" and type(task.taskUid) == "string" then
                    live[task.taskUid] = true
                end
            end
            for key in pairs(sellSince) do
                if not live[key] then sellSince[key] = nil end
            end
        end
    end
    sellSince[uid] = { revision = revision, serial = serial }
end

-- Sales of `itemKey` that no task has claimed: this visit's, and those of earlier visits back to
-- `since`. Answers `{ qty, proceeds, ranges, visit, through }`, where `ranges` holds the positions
-- read per visit; nil without an open visit, or with `ended` without any.
local function priorSales(self, itemKey, since, ended)
    if type(itemKey) ~= "string" then return nil end
    local visit = currentVisit(self)
    if visit == nil or (visit.open ~= true and not ended) then return nil end
    local prior = { qty = 0, proceeds = 0, ranges = {}, visit = visit.serial,
        through = #visit.sales }
    while visit ~= nil do
        local from = (creditOf(self, visit.serial)[itemKey] or 0) + 1
        local qty, proceeds = visitSales(visit, itemKey, from, #visit.sales)
        if qty > 0 then
            prior.qty, prior.proceeds = prior.qty + qty, prior.proceeds + proceeds
            prior.ranges[#prior.ranges + 1] = { visit = visit.serial, from = from,
                through = #visit.sales }
        end
        local before = visit.before
        visit = since ~= nil and before ~= nil and before >= since
            and visitOf(self, before) or nil
    end
    prior.qty, prior.proceeds = lessOwed(prior.qty, prior.proceeds, owedOf(self, itemKey))
    return prior
end

-- What an earlier session sold for a task and the player had not marked as sold when it ended.
local function unmarkedSales(uid, revision)
    local _, entry = bookedSoFar(SOLD, uid, revision)
    return positive(entry and entry.unmarked) or 0
end

-- The visits end with the session, and with them what tells a sale that waits for its mark. `beyond`: what
-- went of the item past what its tasks wanted.
local function keepUnmarked(self)
    local taken, beyond = {}, {}
    for uid, since in pairs(sellSince) do
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, uid)
        local key = ok and type(identity) == "table" and identity.itemKey or nil
        local prior = priorSales(self, key, since.serial, true)
        if prior ~= nil then
            local record = taskRecord(self, uid)
            local left = (positive(identity.qty) or 0) - bookedSoFar(SOLD, uid, since.revision, record)
                - unmarkedSales(uid, since.revision)
            local units = math.max(0, math.min(prior.qty - (taken[key] or 0), left))
            taken[key] = (taken[key] or 0) + units
            if units + unmarkedSales(uid, since.revision) > 0 then
                local store = progressStore(true, SOLD)
                local entry = store and store[uid]
                if type(entry) ~= "table" or entry.revision ~= since.revision then
                    entry = { revision = since.revision, qty = 0 }
                end
                entry.unmarked = (positive(entry.unmarked) or 0) + units
                if store then store[uid] = entry end
                beyond[key] = { entry = entry, qty = prior.qty - taken[key] }
            end
        end
    end
    for _, rest in pairs(beyond) do rest.entry.beyond = (positive(rest.entry.beyond) or 0) + rest.qty end
end

--- `units` of a sale from before the /reload were bought back: off what went beyond the tasks for the item, then off
--- what they keep for their mark, whichever of them had been marked.
function BBB:VendorUnmarkedBack(itemId, variant, units)
    local plain = "i:" .. tostring(itemId)
    local version = plain .. ":" .. tostring(variant)
    for _, kept in ipairs({ "beyond", "unmarked" }) do
        for uid, entry in pairs(progressStore(false, SOLD) or {}) do
            local held = type(entry) == "table" and positive(entry[kept]) or 0
            if held > 0 and units > 0 then
                local ok, identity = pcall(self.WorkflowTaskIdentity, self, uid)
                local key = ok and type(identity) == "table" and identity.itemKey or nil
                if key == plain or key == version then
                    local take = math.min(units, held)
                    entry[kept], units = held - take, units - take
                end
            end
        end
    end
end

-- Counts a reading's earlier sales again, because the player may have bought one back or another
-- row claimed it. Never more than the reading counted. `owed` is what later sales must still make
-- up.
local function heldPrior(self, prepared)
    local prior = prepared.prior
    if type(prior) ~= "table" or type(prior.ranges) ~= "table" then return nil end
    local qty, proceeds = 0, 0
    for _, range in ipairs(prior.ranges) do
        local visit = visitOf(self, range.visit)
        if visit ~= nil then
            local from = math.max(range.from,
                (creditOf(self, visit.serial)[prepared.itemKey] or 0) + 1)
            local sold, paid = visitSales(visit, prepared.itemKey, from, range.through)
            qty, proceeds = qty + sold, proceeds + paid
        end
    end
    local owed = owedOf(self, prepared.itemKey)
    local kept, paid = lessOwed(qty, proceeds, owed)
    local credit = math.min(kept, positive(prior.qty) or 0)
    return { qty = credit, proceeds = credit > 0 and math.floor(paid * credit / kept) or 0,
        owed = math.max(0, owed - qty) }
end

-- Whether the visit's history proves and records this sale. Otherwise the press reads it off the
-- bags and records it itself.
local function visitProves(prepared)
    return BBB.VENDOR_HISTORY_ENABLED ~= false and type(prepared.visit) == "table"
end

-- Marks every sale this record covers as counted, so that no later row claims it.
local function creditSales(self, prepared)
    local key = prepared.itemKey
    local list = {}
    for _, entry in ipairs(credited[key] or {}) do
        local held = visitOf(self, entry.serial)
        local sale = held and held.sales[entry.at] or nil
        local standing = type(sale) == "table" and not sale.boughtBack and positive(sale.qty) or 0
        if standing > 0 then
            entry.qty = math.min(entry.qty, standing)
            list[#list + 1] = entry
        end
    end
    local function credit(held, through)
        local marks = creditOf(self, held.serial)
        for at = (marks[key] or 0) + 1, math.min(through, #held.sales) do
            local sale = held.sales[at]
            if type(sale) == "table" and not sale.boughtBack and saleKey(sale) == key then
                list[#list + 1] = { serial = held.serial, at = at, qty = positive(sale.qty) or 0 }
            end
        end
        if (marks[key] or 0) < through then marks[key] = through end
    end
    local visit
    if visitProves(prepared) then
        visit = visitOf(self, prepared.visit.serial)
    else
        visit = currentVisit(self)
        if visit ~= nil and visit.open ~= true then visit = nil end
    end
    if visit ~= nil then credit(visit, #visit.sales) end
    local prior = prepared.prior
    if type(prior) == "table" and type(prior.ranges) == "table" then
        for _, range in ipairs(prior.ranges) do
            local earlier = visitOf(self, range.visit)
            if earlier ~= nil then credit(earlier, range.through) end
        end
    end
    -- The buyback list holds twelve; an older sale cannot be bought back.
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_BUYBACK_WINDOW, 12)))
    while #list > cap do table.remove(list, 1) end
    credited[key] = list
end

-- What the visit shows as sold since the reading, plus the earlier sales the reading held; nil
-- where the history dropped the visit.
local function visitProof(self, prepared)
    local visit = visitOf(self, prepared.visit.serial)
    if visit == nil then return nil end
    local from = math.max(positive(prepared.visit.through) or 0,
        creditOf(self, visit.serial)[prepared.itemKey] or 0)
    local qty, proceeds = visitSales(visit, prepared.itemKey, from + 1, #visit.sales)
    -- Buybacks the earlier sales could not make up come off these.
    local prior = heldPrior(self, prepared)
    qty, proceeds = lessOwed(qty, proceeds, prior and prior.owed or owedOf(self, prepared.itemKey))
    if prior ~= nil then qty, proceeds = qty + prior.qty, proceeds + prior.proceeds end
    return { qty = qty, proceeds = proceeds }
end

-- Every check of a sell row.
local function sellResolve(self, uid)
    local action, reason = actionFor(self, uid, "vendor_sell")
    if action == nil then return refuse(reason, diffFor(reason)) end
    if locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end

    local api = BBB.Containers.readApi()
    if api == nil then return refuse("adapter_unsupported") end
    if not merchantOpen() then return refuse("house_closed", diffFor("house_closed")) end

    local qty = math.max(1, math.floor(tonumber(action.qty) or 1))
    -- A task already sold in full is refused: the old plan lists it until the next sync.
    local record = taskRecord(self, uid)
    local done = doneSoFar(SOLD, uid, record and record.revision or nil, record)
    local remaining = qty - done
    if remaining <= 0 then return refuse("plan_stale", diffFor("plan_stale")) end
    local index = bagIndex(api, BBB.Containers.carriedBags())
    -- Sales the player made before opening the row count first; the bags need to hold only the
    -- rest.
    local since = sellSince[uid]
    since = since ~= nil and since.revision == (record and record.revision or nil)
        and since.serial or nil
    local prior = priorSales(self, action.itemKey, since)
    local unmarked = prior ~= nil and math.min(unmarkedSales(uid, record and record.revision or nil), remaining) or 0
    local fromPrior = prior ~= nil and math.min(prior.qty, remaining - unmarked) or 0
    local want = remaining - unmarked - fromPrior
    local source, seen, unreadable, variant = nil, true, nil, nil
    if want > 0 then
        source, seen, unreadable, variant = anchorFrom(index, action.itemKey, want)
    end
    if want > 0 and source == nil then
        if seen == nil then
            -- The item may be there under a link this client cannot read, which is not the same as
            -- missing.
            if unreadable ~= nil then
                return refuse("variant_unresolved", diffFor("variant_unresolved", {
                    field("item", action.itemKey, nil, "item"),
                }))
            end
            -- Another variant is a different item from the one the plan named.
            if variant ~= nil then
                return refuse("variant_mismatch", diffFor("variant_mismatch", {
                    field("item", action.itemKey, variant.key, "item"),
                }))
            end
            return refuse("item_absent",
                diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
        end
        -- Only a locked stack could cover the rest.
        local carried = index.byKey[action.itemKey]
        if carried.heldUnits > 0 and carried.total >= want then
            return refuse("locally_ignored", heldDiff())
        end
        return refuse("qty_short", diffFor("qty_short", {
            field("qty", want, carriedFrom(index, action.itemKey), "qty"),
        }))
    end
    -- The client locks a slot while the server is still moving it, so a sale may be under way.
    if source ~= nil and source.locked then
        return refuse("slot_locked", diffFor("slot_locked", {
            field("qty", source.count, source.count, "qty"),
        }))
    end

    local _, expectedBlocked = moneyLeaf(action, "expectedUnitCopper")
    local threshold, thresholdBlocked = moneyLeaf(action, "thresholdCopper")
    if expectedBlocked or thresholdBlocked then
        -- A price without a named source was never shown to the player, so nothing is sold against
        -- it.
        return refuse("validation_failed", diffFor("validation_failed"))
    end

    local live, itemName = itemValue(self, action.itemKey, source)
    if live == nil and threshold ~= nil then
        -- The client has not loaded the item yet; the row works once it has.
        return refuse("quote_unavailable", diffFor("quote_unavailable", {
            field("unit_price", threshold, nil, "money"),
        }))
    end
    if live ~= nil and threshold ~= nil and live >= threshold then
        -- The item is now worth as much as the plan's limit or more, so it is no longer one to
        -- vendor.
        return refuse("vendor_value_changed", diffFor("vendor_value_changed", {
            field("unit_price", threshold, live, "money"),
        }))
    end

    return {
        index = index,
        qty = qty,
        done = done,
        remaining = remaining,
        itemKey = action.itemKey,
        itemId = itemIdOf(action.itemKey),
        itemName = itemName,
        liveUnitCopper = live,
        -- Kept even at a quantity of 0, when these sales only make up for buybacks, so that the
        -- press still marks them as counted.
        prior = prior ~= nil and #prior.ranges > 0 and {
            qty = fromPrior,
            proceeds = fromPrior > 0 and math.floor(prior.proceeds * fromPrior / prior.qty) or 0,
            ranges = prior.ranges,
        } or nil,
        unmarked = unmarked,
        -- Sales after this position are the ones the press may confirm.
        visit = prior ~= nil and { serial = prior.visit, through = prior.through } or nil,
    }
end

-- nil where the client has no such read; the bags alone then show progress.
local function buybackCount()
    if not callable(_G.GetNumBuybackItems) then return nil end
    local ok, n = guarded(_G.GetNumBuybackItems)
    if not ok then return nil end
    return positive(n)
end

-- Whether the Buyback tab lost an entry since it held `before`: goods that came in may then be the
-- player's own, bought back.
local function boughtBackSince(before)
    local now = buybackCount()
    return before ~= nil and now ~= nil and now < before
end

local function buybackRow(index)
    if not callable(_G.GetBuybackItemInfo) then return nil end
    local ok, name, _, price, quantity = guarded(_G.GetBuybackItemInfo, index)
    if not ok or name == nil then return nil end
    local row = {
        name = type(name) == "string" and name or nil,
        price = positive(price),
        quantity = positive(quantity) or 1,
    }
    -- The id is safer than the name, which stands in where the client gives none.
    local ns = _G.C_MerchantFrame
    if type(ns) == "table" and callable(ns.GetBuybackItemID) then
        local okId, id = guarded(ns.GetBuybackItemID, index)
        if okId then row.itemId = tonumber(id) end
    end
    return row
end

-- The buyback slots gained since the reading that name this item, added up; nil if there are none.
-- Matched by id or name, never by position. The price is nil if any of them has none.
local function buybackSale(itemId, itemName, heldBefore, held)
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_BUYBACK_WINDOW, 12)))
    local floor = math.max(1, heldBefore + 1, held - ceiling + 1)
    local sale = nil
    for index = held, floor, -1 do
        local row = buybackRow(index)
        local matched = row ~= nil and (
            (itemId ~= nil and row.itemId ~= nil and row.itemId == itemId)
            or (row.itemId == nil and itemName ~= nil and row.name == itemName))
        if matched then
            if sale == nil then sale = { price = 0, quantity = 0 } end
            sale.quantity = sale.quantity + row.quantity
            if sale.price ~= nil and row.price ~= nil then
                sale.price = sale.price + row.price
            else
                sale.price = nil
            end
        end
    end
    return sale
end

-- The reading taken before the player sells, to compare against afterwards. Answers the record, or
-- a refusal and, where something changed, the difference.
function BBB:VendorSellPrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:VendorDescribe("vendor_sell")
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat("closed") then return refuse("in_combat", diffFor("in_combat")) end
    -- Asked before the player is told to sell: a sale that cannot be recorded would be lost.
    if evidenceFull(self) then return refuse("throttled", diffFor("throttled")) end

    local resolved, reason, diff = sellResolve(self, uid)
    if resolved == nil then return nil, reason, diff end
    if resolved.visit ~= nil then readSince(self, uid, resolved.visit.serial) end

    local state = planState(self)
    local task = nil
    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            for i = 1, #tasks do
                if tasks[i].taskUid == uid then task = tasks[i] end
            end
        end
    end

    local stamps = state and self:WorkflowReceiptStamps(uid) or {}
    return {
        taskUid = uid,
        family = "vendor_sell",
        taskRevision = task and task.revision or nil,
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        itemKey = resolved.itemKey,
        itemId = resolved.itemId,
        itemName = resolved.itemName,
        -- What the task asks for, had sold before this reading, and still wants.
        qty = resolved.qty,
        done = resolved.done,
        remaining = resolved.remaining,
        prior = resolved.prior,
        unmarked = resolved.unmarked,
        visit = resolved.visit,
        liveUnitCopper = resolved.liveUnitCopper,
        before = {
            carried = carriedFrom(resolved.index, resolved.itemKey),
            buyback = buybackCount(),
        },
    }
end

-- What was sold since the reading: from the visit's history where it covers the sale, else from the
-- bags and the buyback list. `unknown` means nothing has moved yet, not a failure. Answers the
-- outcome and `{ sold, proceeds, unitCopper }`.
function BBB:VendorSellObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    if visitProves(prepared) then
        local proof = visitProof(self, prepared)
        -- One bought back since the reading no longer counts.
        local unmarked = math.min(positive(prepared.unmarked) or 0,
            unmarkedSales(prepared.taskUid, prepared.taskRevision))
        if proof == nil or proof.qty + unmarked <= 0 then return "unknown", { sold = 0 } end
        local detail = { sold = proof.qty + unmarked, proceeds = proof.proceeds }
        if proof.qty <= 0 then return "confirmed", detail end
        if proof.proceeds % proof.qty == 0 then detail.unitCopper = proof.proceeds / proof.qty end
        return "confirmed", detail
    end
    local api = BBB.Containers.readApi()
    if api == nil then return "unknown" end
    local containers = BBB.Containers.carriedBags()
    local now = carriedCount(api, containers, prepared.itemKey)
    local before = (prepared.before and prepared.before.carried) or 0
    local sold = before - now
    if sold <= 0 then return "unknown", { sold = 0 } end

    local detail = { sold = sold }
    -- The buyback list shows what the vendor really paid. Without it, the item's vendor price is
    -- used.
    local heldBefore = prepared.before and prepared.before.buyback or nil
    local held = buybackCount()
    if held ~= nil and heldBefore ~= nil and held > heldBefore then
        local sale = buybackSale(prepared.itemId, prepared.itemName, heldBefore, held)
        if sale ~= nil then
            local unit = nil
            if sale.price ~= nil and sale.quantity > 0 and sale.price % sale.quantity == 0 then
                unit = sale.price / sale.quantity
            end
            if sale.price ~= nil and sale.quantity == sold then
                detail.proceeds = sale.price
                detail.unitCopper = unit
            elseif unit ~= nil then
                -- A full buyback list dropped its oldest slot, so the unit price is multiplied by
                -- what left the bags.
                detail.unitCopper = unit
                detail.proceeds = unit * sold
            end
        end
    end
    if detail.proceeds == nil and prepared.liveUnitCopper ~= nil then
        detail.unitCopper = prepared.liveUnitCopper
        detail.proceeds = prepared.liveUnitCopper * sold
    end
    if detail.proceeds == nil then
        -- Sold, but the price is not known, so nothing is recorded at an invented one.
        return "unknown", detail
    end
    return "confirmed", detail
end

--- Whether a kept reading must be taken again: the bags hold more than it saw, another visit is
--- open, or a sale it counted was bought back. At a closed merchant it stays.
function BBB:VendorSellHeldStale(prepared)
    if type(prepared) ~= "table" or not merchantOpen() then return false end
    local api = BBB.Containers.readApi()
    if api == nil then return false end
    local before = (prepared.before and prepared.before.carried) or 0
    if carriedCount(api, BBB.Containers.carriedBags(), prepared.itemKey) > before then
        return true
    end
    local visit = currentVisit(self)
    local open = visit ~= nil and visit.open == true and visit.serial or nil
    local read = type(prepared.visit) == "table" and prepared.visit.serial or nil
    if open ~= read then return true end
    if (positive(prepared.unmarked) or 0) > unmarkedSales(prepared.taskUid, prepared.taskRevision) then return true end
    local prior = prepared.prior
    if type(prior) ~= "table" then return false end
    local live = heldPrior(self, prepared)
    return live == nil or live.qty < prior.qty
end

--- The sell tasks among `taskUids` that only the player's lock holds up, as a set. The Vendor
--- section leaves them out.
function BBB:VendorSellHeldOnly(taskUids)
    local out = {}
    local api = BBB.Containers.readApi()
    if type(taskUids) ~= "table" or api == nil or not callable(self.WorkflowTaskIdentity) then
        return out
    end
    local index = nil
    for _, uid in ipairs(taskUids) do
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, uid)
        identity = ok and type(identity) == "table" and identity or nil
        if identity ~= nil and identity.direction == "sell" and type(identity.itemKey) == "string" then
            local record = taskRecord(self, uid)
            local revision = record and record.revision or nil
            local qty = math.max(1, math.floor(tonumber(identity.qty) or 1))
            local want = qty - doneSoFar(SOLD, uid, revision, record)
            local since = sellSince[uid]
            since = since ~= nil and since.revision == revision and since.serial or nil
            local prior = priorSales(self, identity.itemKey, since)
            if prior ~= nil then want = math.max(0, want - prior.qty - unmarkedSales(uid, revision)) end
            index = index or bagIndex(api, BBB.Containers.carriedBags())
            local carried = index.byKey[identity.itemKey]
            if want > 0 and carried ~= nil and carried.heldUnits > 0 and carried.free < want
                and carried.total >= want then
                out[uid] = true
            end
        end
    end
    return out
end

-- Records a sale the player made: the receipt, the completion on the sale that reaches the task's
-- quantity, and a ledger row where no visit records it. Makes no client call.
function BBB:VendorSellRecord(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    if prepared.recorded then return prepared.recorded, prepared.recordedDetail end
    -- A sale's events can arrive late, so the visit is brought up to date first.
    if visitProves(prepared) and callable(self.VendorVisitSettle) then
        pcall(self.VendorVisitSettle, self)
    end
    local outcome, detail = self:VendorSellObserve(prepared)
    local details = {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
    }
    if outcome ~= "confirmed" then
        -- Nothing seen: the row stays open and no money is recorded.
        details.payload = { result = "unknown" }
        receipt(self, "action_result_observed", details)
        prepared.recorded, prepared.recordedDetail = outcome, detail
        return outcome, detail
    end

    local sold = math.max(1, math.floor(detail.sold or 0))
    creditSales(self, prepared)
    -- A receipt carries the running total, not this sale's size, because the website keeps the
    -- larger of the stored and the reported figure.
    local wanted = positive(prepared.qty) or 0
    local before = doneSoFar(SOLD, prepared.taskUid, prepared.taskRevision,
        taskRecord(self, prepared.taskUid))
    local total = recordSold(self, prepared.taskUid, prepared.taskRevision, sold)
    local reached = wanted > 0 and before < wanted and total >= wanted
    prepared.progress = { qty = total, requestedQty = wanted }
    details.payload = { result = "confirmed", progress = { qty = total } }
    receipt(self, "action_result_observed", details)
    -- Only on the sale that reaches the quantity, so a task completes once.
    if reached then
        receipt(self, "task_completed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
        })
    end
    -- A visit records its own sales when it ends, so a row here as well would count the sale twice.
    if not visitProves(prepared) then
        ledgerRow(self, "vendor_sale_observed", {
            itemId = prepared.itemId,
            itemName = prepared.itemName,
            qty = sold,
            unitCopper = detail.unitCopper,
            totalCopper = detail.proceeds,
        })
    end
    prepared.recorded, prepared.recordedDetail = outcome, detail
    return outcome, detail
end

--- Binds the sell row's button, which records a sale the player already made. `context.onResult`
--- gets the outcome.
function BBB:VendorSellBindMark(button, context)
    self:VendorEnsureAdapter()
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local outcome, detail = BBB:VendorSellRecord(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, outcome, detail) end
        return outcome, detail
    end)
    return true
end

-- ── The buy arm ─────────────────────────────────────────────────────────────

-- Every check of a purchase, for the confirmation and again inside the click.
local function buyResolve(self, uid)
    local action, reason = actionFor(self, uid, "vendor_buy")
    if action == nil then return refuse(reason, diffFor(reason)) end
    if locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end
    if not merchantOpen() then return refuse("house_closed", diffFor("house_closed")) end

    local api = merchantApi()
    if api == nil or not callable(api.link) then
        return refuse("adapter_unsupported")
    end

    local qty = math.max(1, math.floor(tonumber(action.qty) or 1))
    local cap, capBlocked = moneyLeaf(action, "maxUnitCopper")
    local _, expectedBlocked = moneyLeaf(action, "expectedUnitCopper")
    if capBlocked or expectedBlocked or cap == nil then
        -- Without a price limit whose source is known, nothing is bought.
        return refuse("validation_failed", diffFor("validation_failed"))
    end

    -- A task already bought in full is refused: the old plan lists it until the next sync.
    local record = taskRecord(self, uid)
    local revision = record and record.revision or nil
    local done = doneSoFar(BOUGHT, uid, revision, record)
    local remaining = qty - done
    if remaining <= 0 then return refuse("plan_stale", diffFor("plan_stale")) end

    local found, unreadable = merchantRowFor(api, action.itemKey)
    if found == nil then
        if unreadable then
            -- A merchant row the client will not name is never bought by its position.
            return refuse("variant_unresolved", diffFor("variant_unresolved", {
                field("item", action.itemKey, nil, "item"),
            }))
        end
        return refuse("item_absent",
            diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
    end

    -- A price in another currency cannot be checked against a plan in copper.
    if found.extendedCost then
        return refuse("merchant_extended_cost", diffFor("merchant_extended_cost"))
    end
    if not found.purchasable then
        return refuse("item_absent", diffFor("item_absent", {
            field("item", action.itemKey, nil, "item"),
        }))
    end

    -- Limited stock; -1 means unlimited.
    local stack = math.max(1, found.stack or 1)
    local available = found.available
    if available ~= nil and available >= 0 then
        available = BBB.MerchantStockUnits(available, stack)
        if available < remaining then
            return refuse("qty_short", diffFor("qty_short", { field("qty", remaining, available, "qty") }))
        end
    end

    -- What this press buys: what the task still wants, up to the client's limit for one purchase.
    -- The figures below are for this amount.
    local buyQty = remaining
    if callable(api.maxStack) then
        local okStack, maxStack = guarded(api.maxStack, found.index)
        local ceilingQty = okStack and positive(maxStack) or nil
        if ceilingQty ~= nil and ceilingQty > 0 and ceilingQty < buyQty then
            buyQty = ceilingQty
        end
    end

    -- The merchant prices a stack and the plan a unit. Rounded up, so that a purchase never looks
    -- cheaper than it is.
    local price = positive(found.price)
    if price == nil then
        return refuse("quote_unavailable", diffFor("quote_unavailable"))
    end
    local unit = math.ceil(price / stack)
    local total = math.ceil(price * buyQty / stack)

    -- The task's max price alone limits what he may ask: its expected price is the website's figure,
    -- and he may ask this character less. The plan has no limit on the total, so it is the unit
    -- limit times the amount.
    if total > cap * buyQty then
        return refuse("cap_exceeded", diffFor("cap_exceeded", {
            field("unit_price", cap, unit, "money"),
            field("total_price", cap * buyQty, total, "money"),
        }))
    end

    -- Without `GetMoney` the purchase is refused, because nothing proves the player can afford it.
    local okMoney, money = guarded(_G.GetMoney)
    local purse = okMoney and positive(money) or nil
    if purse == nil or purse < total then
        return refuse("insufficient_funds", diffFor("insufficient_funds", {
            field("funds", total, purse or 0, "money"),
        }))
    end

    return {
        index = found.index,
        itemKey = action.itemKey,
        itemId = itemIdOf(action.itemKey),
        qty = qty,
        done = done,
        remaining = remaining,
        buyQty = buyQty,
        unitCopper = unit,
        totalCopper = total,
        lotCopper = price,
        lotUnits = stack,
        taskRevision = revision,
    }
end

--- What a purchase confirmation shows. Reads only; the click runs the same checks again.
function BBB:VendorBuyPrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:VendorDescribe("vendor_buy")
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if latched then return refuse("adapter_unsupported") end
    if inCombat("closed") then return refuse("in_combat", diffFor("in_combat")) end
    if evidenceFull(self) then return refuse("throttled", diffFor("throttled")) end
    -- One purchase at a time: a second would be measured on bags the first is still filling.
    if not settleDone(self) then return refuse("throttled", diffFor("throttled")) end

    local resolved, reason, diff = buyResolve(self, uid)
    if resolved == nil then return nil, reason, diff end

    local stamps = planState(self) and self:WorkflowReceiptStamps(uid) or {}
    local api = BBB.Containers.readApi()
    return {
        taskUid = uid,
        family = "vendor_buy",
        collectionGeneration = self:CollectionGeneration(),
        taskRevision = resolved.taskRevision,
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        itemKey = resolved.itemKey,
        itemId = resolved.itemId,
        qty = resolved.qty,
        done = resolved.done,
        remaining = resolved.remaining,
        buyQty = resolved.buyQty,
        unitCopper = resolved.unitCopper,
        totalCopper = resolved.totalCopper,
        lotCopper = resolved.lotCopper,
        lotUnits = resolved.lotUnits,
        before = {
            carried = api and carriedCount(api, BBB.Containers.carriedBags(), resolved.itemKey)
                or nil,
        },
    }
end

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return ActionKit.commitRefusal(prepared, reason, diff or diffFor(reason), "bought", latched)
end

-- An earlier sale or purchase is still settling. The task is not stuck, so the website hears nothing.
local function buyWaits(prepared)
    return ActionKit.commitRefusal(prepared, "throttled", diffFor("throttled"), "bought", latched)
end

-- Counts only a refusal of our own call, never another addon's.
local refusalVerdict = ActionKit.refusalVerdict

-- The only function that buys. It is not named `commit`, because a test allows a container call
-- only in a function of that name, and that is the sale's.
local function buyCommit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    if not ActionKit.sameGeneration(self, prepared) then
        return commitRefusal(self, nil, "plan_stale")
    end
    -- Checked first at every click, because a switch may have been thrown since the confirmation.
    local row = self:VendorDescribe("vendor_buy")
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat("closed") then return commitRefusal(self, prepared, "in_combat") end
    if not settleDone(self) or not saleSettled(self) then return buyWaits(prepared) end
    if pending then self:VendorBuySettle(pending.prepared) end
    local state = planState(self)
    local live = state and state.schemaVersion == 3 and taskKinds(self)
    if not live or live[prepared.taskUid] ~= "vendor" then
        return commitRefusal(self, prepared, "plan_stale")
    end
    if not resolveKeptLots(self, prepared, live) then return buyWaits(prepared) end
    if evidenceFull(self) then return commitRefusal(self, prepared, "throttled") end

    local resolved, reason, diff = buyResolve(self, prepared.taskUid)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end
    if resolved.taskRevision ~= prepared.taskRevision or resolved.itemKey ~= prepared.itemKey then
        return commitRefusal(self, prepared, "plan_stale")
    end

    -- The merchant changed the price the player was shown, so show the difference and buy nothing.
    if prepared.unitCopper ~= nil and resolved.unitCopper ~= prepared.unitCopper then
        return commitRefusal(self, prepared, "revalidation_diff",
            diffFor("revalidation_diff", {
                field("unit_price", prepared.unitCopper, resolved.unitCopper, "money"),
            }))
    end
    -- The same for an amount that changed.
    if prepared.buyQty ~= nil and resolved.buyQty ~= prepared.buyQty then
        return commitRefusal(self, prepared, "revalidation_diff",
            diffFor("revalidation_diff", {
                field("qty", prepared.buyQty, resolved.buyQty, "qty"),
            }))
    end
    if prepared.buyQty ~= nil and resolved.totalCopper ~= nil
        and prepared.totalCopper ~= nil and resolved.totalCopper ~= prepared.totalCopper then
        return commitRefusal(self, prepared, "revalidation_diff",
            diffFor("revalidation_diff", {
                field("total_price", prepared.totalCopper, resolved.totalCopper, "money"),
            }))
    end

    local api = BBB.Containers.readApi()
    local carried = api and carriedCount(api, BBB.Containers.carriedBags(), resolved.itemKey)
        or nil
    local oldUid, older, rise, oldRevision = precedingLot(resolved.itemKey)
    if older and carried == nil then return buyWaits(prepared) end
    local lot = ActionKit.stampPending(self, { key = resolved.itemKey, carried = carried,
        qty = resolved.buyQty, planSequence = prepared.planSequence, deviceRef = prepared.deviceRef,
        unitCopper = resolved.unitCopper, totalCopper = resolved.totalCopper, frozenQty = 0 }, resolved.qty)
    lot.lateFrom = lot.capturedAt

    receipt(self, "action_attempted", {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
    })

    local token = nil
    if callable(self.ArmWorkflowAction) then
        local okToken, armed = pcall(self.ArmWorkflowAction, self, prepared.taskUid,
            "BuyMerchantItem")
        if okToken then token = armed end
    end

    -- Always pass the quantity: without it the client buys a whole stack, which costs the player
    -- gold unseen.
    local performed = _G.BuyMerchantItem
    if not callable(performed) then
        if callable(self.DisarmWorkflowAction) then
            pcall(self.DisarmWorkflowAction, self, token)
        end
        return commitRefusal(self, prepared, "adapter_unsupported")
    end
    local called = guarded(performed, resolved.index, resolved.buyQty)
    if callable(self.MerchantTaskAsked) then pcall(self.MerchantTaskAsked, self) end

    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end
    if refused then
        latch(self, refused)
        receipt(self, "action_result_observed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            payload = { result = "failed", progress = { qty = 0 } },
            reasonCode = "client_error",
        })
        return commitRefusal(self, prepared, refused)
    end
    if not called then
        return commitRefusal(self, prepared, "client_refused")
    end

    prepared.before.carried = carried
    prepared.attempted = true
    prepared.unitCopper = resolved.unitCopper
    prepared.totalCopper = resolved.totalCopper
    prepared.buyQty = resolved.buyQty
    armSettle(self, prepared)
    if older then
        if oldUid == prepared.taskUid and oldRevision == prepared.taskRevision then
            pending.previous = older
        elseif rise > 0 then
            older.frozenQty = rise
        else
            dropLot(oldUid, older)
        end
    end
    keepLot(self, prepared, lot)
    if callable(self.AddEventListener) then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnVendorBuyLogout")
    end
    return {
        ok = true,
        taskUid = prepared.taskUid,
        bought = resolved.buyQty,
        call = "BuyMerchantItem",
        unitCopper = resolved.unitCopper,
        totalCopper = resolved.totalCopper,
        refusal = nil,
    }
end

--- Makes one purchase, only from a real `OnClick`. Checks everything again first and buys nothing
--- if anything differs.
function BBB:VendorBuyCommit(prepared)
    return buyCommit(self, prepared)
end

--- Binds a confirm button to the purchase. `context.onResult` gets the answer, because the client
--- ignores what an `OnClick` returns.
function BBB:VendorBuyBindCommit(button, context)
    self:VendorEnsureAdapter()
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = BBB:VendorBuyCommit(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- What `bought` units of a purchase from the press cost at the price it was made at; nil where nothing
-- arrived or there is no price.
local function pressSpend(prepared, bought)
    if bought <= 0 then return nil end
    if bought == prepared.buyQty and positive(prepared.totalCopper) ~= nil then
        return prepared.totalCopper
    end
    local unit = positive(prepared.unitCopper)
    if unit == nil then return nil end
    return unit * bought
end

-- What a purchase made by hand cost, at what the merchant asks for his lot: his price for one is rounded up.
local function guidedSpend(handoff, bought)
    if bought <= 0 then return nil end
    return math.floor(handoff.lotCopper * bought / handoff.lotUnits + 0.5)
end

local awaitingBags = false
-- The reading a purchase by hand is measured against, as it was last taken.
local armedReading = nil

-- A new reading for a purchase by hand closes the wait for an earlier one of the same item. Other
-- items may still be arriving and keep theirs.
local function settleBeforeHandoff(self, key, carried)
    if not awaitingBags then return end
    local store = progressStore(false, BOUGHT)
    if not store then return end
    for uid, entry in pairs(store) do
        local kept = type(entry) == "table" and entry.pending or nil
        if type(kept) == "table" and kept.key == key and not lateRead[kept]
            and not (pending and pending.prepared.keptLot == kept) then
            bookLot(self, uid, entry, lotLanded(kept, carried))
        end
    end
end

--- Takes the bag reading that a purchase by hand is measured against. Runs at every paint:
--- unchanged bags renew it, changed bags leave it for the observation, an expired one is replaced.
--- Answers whether a reading stands; none does away from a merchant offering the item.
function BBB:VendorBuyGuidedArm(prepared, standing)
    if type(prepared) ~= "table" or prepared.attempted == true then return false end
    local api = BBB.Containers.readApi()
    if api == nil or not ActionKit.sameGeneration(self, prepared) or not purchaseContext(prepared.itemKey) then
        prepared.handoff = nil
        return false
    end
    local carried = carriedCount(api, BBB.Containers.carriedBags(), prepared.itemKey)
    local handoff = type(standing) == "table" and standing.handoff or prepared.handoff
    if ActionKit.sameGeneration(self, handoff) and not handoff.consumed
        and handoff.taskUid == prepared.taskUid and handoff.itemKey == prepared.itemKey
        and handoff.carried ~= carried and not handoffLapsed(self, handoff.capturedAt) then
        handoff.observedAt = handoff.observedAt or serverNow(self)
        prepared.handoff = handoff
        return true
    end
    settleBeforeHandoff(self, prepared.itemKey, carried)
    prepared.handoff = ActionKit.stampPending(self, {
        carried = carried, tab = buybackCount(), itemKey = prepared.itemKey, taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision, deviceRef = prepared.deviceRef, planSequence = prepared.planSequence,
        lotCopper = prepared.lotCopper, lotUnits = prepared.lotUnits, unitCopper = prepared.unitCopper,
    }, prepared.qty)
    armedReading = prepared.handoff
    return true
end

--- `units` of the item came that no task's purchase brought: the merchant panel's own press ordered them, or a
--- sale was bought back (MerchantBooks.lua). The readings that would take them for theirs start past them.
function BBB:VendorBuyOthersCame(itemId, units)
    local key, api = "i:" .. tostring(itemId), BBB.Containers.readApi()
    if api == nil then return end
    local now = carriedCount(api, BBB.Containers.carriedBags(), key)
    local function skip(lot)
        local from = positive(lot.carried)
        if from ~= nil then lot.carried = from + math.max(0, math.min(units, now - from)) end
    end
    for _, entry in pairs(progressStore(false, BOUGHT) or {}) do
        local kept = type(entry) == "table" and entry.pending or nil
        if type(kept) == "table" and kept.key == key then skip(kept) end
    end
    if armedReading ~= nil and armedReading.itemKey == key then skip(armedReading) end
    if pending ~= nil and pending.itemKey == key and type(pending.before) == "number" then
        skip(pending.prepared.before)
        pending.before = pending.prepared.before.carried
        pending.reported = now ~= pending.before
    end
end

-- What came of a purchase, read off the bags. One made by hand counts only what arrives at the
-- merchant, and is never `failed`. `discard` in the detail asks the caller to take a new reading.
-- Answers the outcome and `{ bought, spent }`.
function BBB:VendorBuyObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = BBB.Containers.readApi()
    if api == nil then return "unknown" end
    -- Before the client reports, the bags still show the old state. A row bought by hand waits too,
    -- because a purchase of ours may be filling the bags.
    if not settleDone(self) then return "unknown" end
    local now = carriedCount(api, BBB.Containers.carriedBags(), prepared.itemKey)
    if prepared.attempted ~= true then
        local handoff = prepared.handoff
        if type(handoff) ~= "table" then return "unknown", { bought = 0 } end
        if handoff.consumed or not ActionKit.sameGeneration(self, handoff)
            or handoffLapsed(self, handoff.capturedAt) or not purchaseContext(prepared.itemKey)
            or boughtBackSince(handoff.tab) then
            return "unknown", { bought = 0, discard = true }
        end
        local arrived = now - handoff.carried
        local detail = { bought = arrived, spent = guidedSpend(handoff, arrived) }
        if arrived > 0 then
            handoff.observedAt = handoff.observedAt or serverNow(self)
            return "confirmed", detail
        end
        if arrived < 0 then detail.discard = true end
        return "unknown", detail
    end
    local before = prepared.before and prepared.before.carried or nil
    if before == nil then return "unknown" end
    local bought = now - before
    local detail = { bought = bought, spent = prepared.totalCopper }
    if bought >= (prepared.buyQty or 0) and bought > 0 then
        -- Never more than was ordered: more of the same item may have arrived from elsewhere.
        detail.bought = math.min(bought, prepared.buyQty or bought)
        return "confirmed", detail
    end
    if bought == 0 then
        -- The client never reported, which does not prove a failure.
        if pending ~= nil and pending.timedOut then return "unknown", detail end
        return "failed", detail
    end
    return "unknown", detail
end

-- Closes a purchase and records what came of it. One made by hand is recorded only once the bags
-- show it; until then its row stays open.
function BBB:VendorBuySettle(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    if prepared.settled then return prepared.settled, prepared.settledDetail end
    local outcome, detail = self:VendorBuyObserve(prepared)
    local guided = prepared.attempted ~= true
    if guided and outcome ~= "confirmed" then return outcome, detail end
    -- Still waiting. Reporting `unknown` now would give one purchase two results.
    if outcome == "unknown" and pending ~= nil and not pending.reported
        and not pending.timedOut then
        return outcome, detail
    end
    local lot = guided and prepared.handoff or prepared.keptLot
    local valid = ActionKit.sameGeneration(self, lot)
    if not valid then outcome, detail = "unknown", nil end
    if valid and outcome == "unknown" then
        lot.lateFrom = serverNow(self)
        lateRead[lot], lateTab[lot] = prepared.taskUid, buybackCount()
    else
        dropLot(prepared.taskUid, prepared.keptLot)
    end
    if outcome == "confirmed" then
        if guided then
            -- The first rise dates the purchase. If a new consent began between the reading and
            -- that rise, nothing says on which side of it the purchase fell, so the older time is
            -- used for the ledger.
            lot.consumed = true
            lot.taskSyncAllowed = ActionKit.canReportPending(self, lot)
            if lot.capturedAt <= self:LedgerCaptureFloor() then lot.ledgerAt = lot.capturedAt end
            lot.capturedAt = lot.observedAt
        end
        local revision = lot.taskRevision or prepared.taskRevision
        local total = creditPurchase(self, prepared.taskUid, revision, lot,
            detail.bought, detail.spent or lot.totalCopper)
        if revision == prepared.taskRevision then
            prepared.progress = { qty = total, requestedQty = lot.requestedQty }
        end
        if guided then prune(self, progressStore(true, BOUGHT), prepared.taskUid) end
    else
        local report = ActionKit.canReportPending(self, lot)
        local details = { planSequence = lot.planSequence, deviceRef = lot.deviceRef,
            taskUid = prepared.taskUid, taskRevision = prepared.taskRevision }
        if outcome == "failed" then
            details.payload = { result = "failed", progress = { qty = 0 } }
            details.reasonCode = "interrupted"
            if report then blockedReceipt(self, prepared, "call_refused_unattributed") end
            prepared.refusal = "call_refused_unattributed"
        else
            -- An unknown result must carry no progress, not even zero.
            details.payload = { result = "unknown" }
        end
        if report then receipt(self, "action_result_observed", details) end
    end
    prepared.settled, prepared.settledDetail = outcome, detail
    -- A row bought by hand never opened the wait, so it must not close it: a purchase of ours may
    -- still be waited for.
    if not guided then
        if pending and pending.previous then lateRead[pending.previous] = nil end
        pending = nil
        disarmSettle()
    end
    return outcome, detail
end

--- Reads a purchase that settled `unknown` again at each later bag update, and credits only what is
--- new, up to the amount ordered. Answers `confirmed` with `{ bought, spent }` for the new part,
--- `unknown` while nothing more has arrived, or `lapsed` once nothing more can count.
function BBB:VendorBuyLateSettle(prepared)
    if type(prepared) ~= "table" or prepared.attempted ~= true then return "lapsed" end
    local lateDone = positive(prepared.lateBought) or 0
    if prepared.settled ~= (lateDone > 0 and "confirmed" or "unknown") then return "lapsed" end
    local lot = positive(prepared.buyQty)
    if lot ~= nil and lateDone >= lot then return "lapsed" end
    local kept = prepared.keptLot
    if not lateRead[kept] then
        local left = departed[prepared.taskUid]
        if left and left.pending == kept then departed[prepared.taskUid] = nil end
        return "lapsed"
    end
    if not ActionKit.sameGeneration(self, kept) or (kept.frozenQty == 0
        and (handoffLapsed(self, kept.lateFrom) or not purchaseContext(kept.key))) then
        dropLot(prepared.taskUid, kept)
        return "lapsed"
    end
    local rise = lotRise(kept)
    if rise == nil then
        dropLot(prepared.taskUid, kept)
        return "lapsed"
    end
    -- What came as an entry left the Buyback tab was the player's own.
    local back = boughtBackSince(lateTab[kept])
    lateTab[kept] = buybackCount()
    if back and kept.frozenQty == 0 and rise > 0 then kept.carried, rise = kept.carried + rise, 0 end
    local bought = math.min(rise, kept.qty)
    if bought <= 0 then return "unknown" end
    local reached = lateDone + bought
    -- A newer purchase of the same item is waiting too, so its starting count moves past what this
    -- one just took.
    if pending and pending.previous == kept then
        local fresh = pending.prepared
        pending.before = pending.before + bought
        fresh.before.carried, fresh.keptLot.carried = pending.before, pending.before
        pending.reported = false
    end
    -- Each part costs the total so far less what was already recorded, so rounding never adds up to
    -- more than the whole.
    local whole = positive(prepared.totalCopper)
    local function spentFor(n)
        local spent = pressSpend(prepared, n)
        if spent ~= nil and whole ~= nil and spent > whole then spent = whole end
        return spent
    end
    local spent = spentFor(reached)
    if spent ~= nil then spent = spent - (spentFor(lateDone) or 0) end
    local detail = { bought = bought, spent = spent }
    shrinkLot(prepared.taskUid, kept, bought, spent)
    local total = creditPurchase(self, prepared.taskUid, prepared.taskRevision,
        kept, bought, spent)
    prepared.progress = { qty = total, requestedQty = kept.requestedQty }
    prepared.lateBought = reached
    prepared.settled = "confirmed"
    prepared.settledDetail = { bought = reached, spent = spentFor(reached) }
    return "confirmed", detail
end

-- At logout a purchase that arrived only in part is counted whole, locally and without a receipt:
-- the player may already have used some of it.
local function endKeptLots(self, cut)
    resolveKeptLots(self)
    local store = progressStore(false, BOUGHT)
    if store == nil then return end
    for uid, entry in pairs(store) do
        local kept = type(entry) == "table" and entry.pending or nil
        if kept and lateRead[kept] then
            local rise = lotRise(kept)
            if kept ~= cut and (handoffLapsed(self, kept.lateFrom) or not purchaseContext(kept.key)) then
                bookLot(self, uid, entry, 0)
            elseif rise and rise >= kept.qty then
                bookLot(self, uid, entry, kept.qty)
            elseif kept == cut and rise and rise > 0 then
                bookLot(self, uid, entry, kept.qty, true)
            elseif rise and rise > 0 then
                local spent = lotSpend(kept, rise)
                shrinkLot(uid, kept, rise, spent)
                creditPurchase(self, uid, entry.revision, kept, rise, spent)
            elseif rise then
                kept.carried = kept.carried + rise
            end
        end
    end
end

--- `PLAYER_LOGOUT`, which a reload fires too. A purchase in flight settles on the bags as they are;
--- what has not arrived is unknown, never failed. Runs before the saved data is trimmed.
function BBB:OnVendorBuyLogout()
    local open = pending
    local prepared = open ~= nil and open.prepared or nil
    local cut = nil
    if type(prepared) == "table" and prepared.settled == nil then
        open.reported, open.timedOut = true, true
        self:VendorBuySettle(prepared)
        if prepared.settled == "unknown" then cut = prepared.keptLot end
    end
    endKeptLots(self, cut)
end

-- After a reload the bags can be read at once. After a login they may not be there yet, so wait for
-- their first update.
local function onRecoveryEvent(frame, event, _, reloading)
    if event == "PLAYER_LOGOUT" then return keepUnmarked(BBB) end
    if event == "MERCHANT_CLOSED" then
        departed = {}
        for lot, uid in pairs(lateRead) do
            if lot.frozenQty == 0 then dropLot(uid, lot) end
        end
        -- Settle at the merchant's close, before loot picked up elsewhere could count as the
        -- purchase.
        if not awaitingBags then return end
    end
    if event ~= "PLAYER_ENTERING_WORLD" then
        awaitingBags = false
        pcall(frame.UnregisterEvent, frame, "BAG_UPDATE_DELAYED")
        resolveKeptLots(BBB)
        return
    end
    pcall(frame.UnregisterEvent, frame, "PLAYER_ENTERING_WORLD")
    local store = progressStore(false, BOUGHT)
    if store == nil then return end
    local kept = false
    for _, entry in pairs(store) do
        if type(entry) == "table" and entry.pending ~= nil then kept = true end
    end
    if not kept then return end
    if BBB.PlainValue(reloading) == true then
        resolveKeptLots(BBB)
    else
        awaitingBags = true
        pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
    end
    if callable(BBB.AddEventListener) then
        pcall(BBB.AddEventListener, BBB, "PLAYER_LOGOUT", "OnVendorBuyLogout")
    end
end

do
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.RegisterEvent)
            and callable(frame.SetScript) then
            frame:SetScript("OnEvent", onRecoveryEvent)
            pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
            pcall(frame.RegisterEvent, frame, "MERCHANT_CLOSED")
            pcall(frame.RegisterEvent, frame, "PLAYER_LOGOUT")
        end
    end
end

--- What a buy task has bought and asks for, or nil for a task the plan does not have. Works without
--- an open merchant.
function BBB:VendorBuyProgress(taskUid)
    if type(taskUid) ~= "string" then return nil end
    local record = taskRecord(self, taskUid)
    if record == nil then return nil end
    local requested = nil
    local action = actionFor(self, taskUid, "vendor_buy")
    if type(action) == "table" then requested = positive(action.qty) end
    if requested == nil and type(record.progress) == "table" then
        requested = positive(record.progress.requestedQty)
    end
    return {
        qty = doneSoFar(BOUGHT, taskUid, record.revision, record),
        requestedQty = requested or 0,
    }
end

-- ── The sale: a carried stack, sold at an open merchant from a press ────────
--
-- On Retail and WoW Forever. It reads no market price: whether the stack should still be sold is
-- the caller's `verdict`. The open visit (`VendorHistory.lua`) records the sale.

local SALE_UID_PREFIX = "local:vendor_sell:"

-- While one of these is open, a click on a bag item may go to it and not to the merchant.
local SALE_HAZARD_FRAMES = {
    "BankFrame", "GuildBankFrame", "MailFrame", "TradeFrame", "AuctionHouseFrame",
    "AuctionFrame", "ItemUpgradeFrame", "ObliterumForgeFrame", "ChallengesKeystoneFrame",
    "AzeriteRespecFrame", "RuneforgeFrame", "ScrappingMachineFrame", "ItemInteractionFrame",
    "VoidStorageFrame", "ItemSocketingFrame", "ProfessionsCustomerOrdersFrame",
}

-- These take a bag click even while their frame is hidden. Names from `Enum.PlayerInteractionType`;
-- one the client lacks is skipped.
local SALE_HAZARD_INTERACTIONS = {
    "TradePartner", "Banker", "GuildBanker", "CharacterBanker", "AccountBanker",
    "MailInfo", "Auctioneer", "BlackMarketAuctioneer", "VoidStorageBanker",
    "ObliterumForge", "ScrappingMachine", "AzeriteRespec", "ItemInteraction",
    "LegendaryCrafting", "ItemUpgrade", "ProfessionsCustomerOrder",
}

--- Whether a vendor would refund the stack instead of buying it, by the test Blizzard's bag code
--- uses. Answers true or false, or nil and "absent" (no such read) or "raised".
function BBB:VendorStackRefundable(bag, slot)
    local ns = _G.C_Container
    if type(ns) ~= "table" or not callable(ns.GetContainerItemPurchaseInfo) then
        return nil, "absent"
    end
    local ok, info = pcall(ns.GetContainerItemPurchaseInfo, bag, slot, false)
    if not ok then return nil, "raised" end
    if info == nil then return false end
    if type(info) ~= "table" then return nil, "raised" end
    if info.refundSeconds == nil then return false end
    return not (info.itemCount == 0 and info.money == 0 and info.currencyCount == 0)
end

-- A merchant pays less for a damaged item than its listed price. nil where the client will not say;
-- an item that never wears is false.
local function saleDamaged(bag, slot)
    local ns = _G.C_Container
    local fn = type(ns) == "table" and ns.GetContainerItemDurability or nil
    if not callable(fn) then return nil end
    local ok, rawNow, rawMost = pcall(fn, bag, slot)
    if not ok then return nil end
    local current, maximum = tonumber((BBB.PlainValue(rawNow))), tonumber((BBB.PlainValue(rawMost)))
    if current == nil or maximum == nil then
        if type(rawNow) == "nil" and type(rawMost) == "nil" then return false end
        return nil
    end
    return current < maximum
end

--- Reads one slot for a sale, or answers nil and a refusal. `vendorUnit` is what a merchant pays
--- for one. `noValue` and `hasLoot` are nil when the client answered with a secret; `refundable`
--- and `damaged` are nil where it will not say.
function BBB:VendorSaleRead(bag, slot)
    bag, slot = tonumber(bag), tonumber(slot)
    if bag == nil or slot == nil then return nil, "validation_failed" end
    local api = BBB.Containers.readApi()
    if api == nil then return nil, "adapter_unsupported" end
    local loot = nil
    local reader = { modern = true, info = function(b, s)
        local info = api.info(b, s)
        if type(info) == "table" then loot = info.hasLoot end
        return info
    end }
    local record = BBB.Containers.readSlot(reader, bag, slot)
    if record == nil then return nil, "item_absent" end
    local unit, noValue = nil, BBB.PlainValue(record.noValue)
    if callable(self.VendorSellValue) then
        local flag = noValue
        if flag == true then flag = false end
        local ok, value = pcall(self.VendorSellValue, self, record.itemId, record.link, flag)
        if ok then unit = positive(value) end
    end
    return {
        bag = bag, slot = slot, itemId = record.itemId, link = record.link,
        count = record.count, locked = record.locked, noValue = noValue,
        hasLoot = BBB.PlainValue(loot), quality = record.quality, bound = record.bound,
        vendorUnit = unit, refundable = (self:VendorStackRefundable(bag, slot)),
        damaged = saleDamaged(bag, slot),
    }
end

-- `sale` makes `VendorRefusalText` use the sale's sentences.
local function saleRefusal(prepared, reason, diff)
    local shaped = diff or diffFor(reason)
    shaped = { reason = shaped.reason, fields = shaped.fields or {}, sale = true,
        held = shaped.held, kept = shaped.kept, where = shaped.where }
    return ActionKit.commitRefusal(prepared, reason, shaped, "sold", saleLatched)
end

-- `where` is "buyback" or "repair" when that state of the merchant window stopped the sale.
local function sessionRefusal(prepared, reason, where)
    local diff = diffFor(reason)
    diff.where = where
    return saleRefusal(prepared, reason, diff)
end

local function fieldOf(holder, key)
    return holder[key]
end

-- The first checks of a sale: switches, combat, nothing else in flight, and an open visit, because
-- the visit records the sale.
local function saleGate(self, prepared, batch)
    if type(prepared.taskUid) ~= "string"
        or prepared.taskUid:sub(1, #SALE_UID_PREFIX) ~= SALE_UID_PREFIX
        or type(prepared.link) ~= "string" or positive(prepared.count) == nil
        or positive(prepared.vendorUnit) == nil then
        return "validation_failed"
    end
    if BBB.VENDOR_DOCK_SELL_ENABLED ~= true then return "adapter_disabled" end
    if BBB.FIRST_OPEN ~= true then return "adapter_unsupported" end
    local row = self:VendorDescribe("vendor_sell")
    if not row.available then
        return row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported"
    end
    if saleLatched then return "adapter_unsupported" end
    if inCombat("closed") then return "in_combat" end
    if not saleSettled(self, batch) or not settleDone(self) then return "throttled" end
    if BBB.VENDOR_HISTORY_ENABLED == false then return "adapter_unsupported" end
    local visit = currentVisit(self)
    if visit == nil or visit.open ~= true then return "house_closed" end
    return nil
end

-- The merchant's own tab is open and nothing else would take the stack. A check the client cannot
-- answer refuses. The second answer is "buyback" or "repair".
local function saleSession()
    if not merchantOpen() then return "house_closed" end
    local okTab, tab = pcall(fieldOf, _G.MerchantFrame, "selectedTab")
    -- The client may answer with a secret, which counts as no tab.
    tab = BBB.PlainValue(tab)
    if okTab and tab == 2 then return "house_closed", "buyback" end
    if not okTab or tab ~= 1 then return "house_closed" end
    local manager, enum = _G.C_PlayerInteractionManager, _G.Enum
    local kinds = type(enum) == "table" and enum.PlayerInteractionType or nil
    local asks = type(manager) == "table" and manager.IsInteractingWithNpcOfType or nil
    if not callable(asks) or type(kinds) ~= "table" or kinds.Merchant == nil then
        return "adapter_unsupported"
    end
    local okMerchant, atMerchant = pcall(asks, kinds.Merchant)
    if not okMerchant then return "adapter_unsupported" end
    if atMerchant ~= true then return "house_closed" end
    local okRepair, repairing = guarded(_G.InRepairMode)
    if not okRepair then return "adapter_unsupported" end
    if repairing then return "house_closed", "repair" end

    -- A frame the client never loaded is no danger; one that cannot be asked refuses the sale.
    for _, name in ipairs(SALE_HAZARD_FRAMES) do
        local frame = _G[name]
        if frame ~= nil then
            local isShown = type(frame) == "table" and frame.IsShown or nil
            if not callable(isShown) then return "adapter_unsupported" end
            local okShown, shown = pcall(isShown, frame)
            if not okShown then return "adapter_unsupported" end
            if shown then return "destination_unsupported" end
        end
    end
    for _, name in ipairs(SALE_HAZARD_INTERACTIONS) do
        local kind = kinds[name]
        if kind ~= nil then
            local ok, live = pcall(asks, kind)
            if not ok then return "adapter_unsupported" end
            if live == true then return "destination_unsupported" end
        end
    end
    local okSpell, targeting = guarded(_G.SpellIsTargeting)
    if not okSpell then return "adapter_unsupported" end
    if targeting then return "cursor_stuck" end
    local okCursor, held = guarded(_G.GetCursorInfo)
    if not okCursor then return "adapter_unsupported" end
    if held ~= nil then return "cursor_stuck" end
    return nil
end

-- Compares the slot now with what the press showed. Answers the refusal and its fields, or nil.
local function saleSlotDiff(prepared, live)
    if live == nil then
        return "item_absent", { field("item", prepared.link, nil, "item") }
    end
    if live.itemId ~= prepared.itemId or live.link ~= prepared.link then
        return "variant_mismatch", { field("item", prepared.link, live.link, "item") }
    end
    if live.count ~= prepared.count then
        return "qty_short", { field("qty", prepared.count, live.count, "qty") }
    end
    if live.locked ~= false then
        return "slot_locked", { field("qty", live.count, live.count, "qty") }
    end
    if live.noValue ~= false or live.hasLoot ~= false then
        return "destination_rejects_item", { field("item", prepared.link, live.link, "item") }
    end
    if live.vendorUnit == nil then
        return "quote_unavailable", { field("unit_price", prepared.vendorUnit, nil, "money") }
    end
    if live.vendorUnit ~= prepared.vendorUnit then
        return "vendor_value_changed",
            { field("unit_price", prepared.vendorUnit, live.vendorUnit, "money") }
    end
    if live.vendorUnit <= 0 then
        return "destination_rejects_item", { field("unit_price", prepared.vendorUnit, 0, "money") }
    end
    if live.refundable == nil or live.damaged == nil then return "adapter_unsupported", nil end
    if live.refundable or live.damaged then
        return "destination_rejects_item", { field("item", prepared.link, live.link, "item") }
    end
    return nil
end

-- The only function that sells, one slot per call and only after all its checks. Keep the name
-- `commit`: a test allows the container call in no other function, and never inside a closure or a
-- loop. `batch` marks the stacks of one press.
local function commit(self, prepared, batch)
    if type(prepared) ~= "table" then return saleRefusal(nil, "validation_failed") end
    local reason = saleGate(self, prepared, batch)
    if reason ~= nil then return saleRefusal(prepared, reason) end
    local where
    reason, where = saleSession()
    if reason ~= nil then return sessionRefusal(prepared, reason, where) end

    local live, why = self:VendorSaleRead(prepared.bag, prepared.slot)
    if live == nil and why ~= "item_absent" then return saleRefusal(prepared, why) end
    local fields
    reason, fields = saleSlotDiff(prepared, live)
    if reason ~= nil then
        return saleRefusal(prepared, reason, fields and diffFor(reason, fields) or nil)
    end
    if BBB.Containers.playerHeld(live.bag, live.slot) then
        return saleRefusal(prepared, "locally_ignored", heldDiff())
    end
    if keptItem(self, live.itemId) then
        return saleRefusal(prepared, "locally_ignored", keptDiff())
    end
    -- Taken before the verdict is handed the record, which it could change.
    local bag, slot, count = live.bag, live.slot, live.count

    if not callable(prepared.verdict) then return saleRefusal(prepared, "quote_unavailable") end
    local okVerdict, holds, verdictDiff = noted(pcall(prepared.verdict, live))
    if not okVerdict then return saleRefusal(prepared, "revalidation_diff") end
    if holds ~= true then
        local fieldsMoved = type(verdictDiff) == "table" and type(verdictDiff.fields) == "table"
            and verdictDiff.fields or {}
        local said = type(verdictDiff) == "table" and verdictDiff.reason or nil
        return saleRefusal(prepared, "revalidation_diff", {
            reason = type(said) == "string" and said or "price_changed", fields = fieldsMoved })
    end

    local ns, call = _G.C_Container, "C_Container.UseContainerItem"
    if type(ns) ~= "table" or not callable(ns.UseContainerItem) then
        return saleRefusal(prepared, "adapter_unsupported")
    end
    local token = ActionKit.armCall(self, prepared.taskUid, call)
    local called = guarded(ns.UseContainerItem, bag, slot)
    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end
    if refused then
        saleLatch(self, refused)
        return saleRefusal(prepared, refused)
    end
    if not called then return saleRefusal(prepared, "client_refused") end

    saleFlights[#saleFlights + 1] = { taskUid = prepared.taskUid, bag = bag, slot = slot,
        itemId = prepared.itemId, link = prepared.link, count = count, at = serverNow(self),
        batch = batch }
    return { ok = true, taskUid = prepared.taskUid, sold = count, call = call,
        bag = bag, slot = slot, refusal = nil }
end

--- Binds a button to the sale. `context.prepared` is what the press showed: `{ taskUid =
--- "local:vendor_sell:<row id>", bag, slot, itemId, link, count, vendorUnit, verdict }`.
--- `verdict(live)` answers true, or false and `{ reason, fields }`. `context.onResult` gets the
--- answer.
function BBB:VendorSellBindCommit(button, context)
    self:VendorEnsureAdapter()
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = commit(BBB, context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

--- How many stacks one press may sell: at most 12, or the client's buyback page if that is smaller.
function BBB:VendorBatchCeiling()
    local most = math.floor(BBB.StoredBound(BBB.VENDOR_BATCH_MAX, BATCH_CEILING))
    most = math.max(1, math.min(BATCH_CEILING, most))
    local page = tonumber(BBB.PlainValue(rawget(_G, "BUYBACK_ITEMS_PER_PAGE")))
    if page ~= nil and page >= 1 and page < most then most = math.floor(page) end
    return most
end

-- Refusals that leave their stack in the bags while the others are sold; any other stops the whole
-- press.
local SALE_STAYS = { destination_rejects_item = true, slot_locked = true }

-- Sells several stacks inside one click, in the order shown. A list over the limit is refused whole
-- and never shortened, because the player agreed to the number on the button. Once stacks are
-- going, the first refusal or question from the game ends the press.
local function sellBatch(self, list)
    if type(list) ~= "table" or #list == 0 or #list > self:VendorBatchCeiling() then
        return saleRefusal(nil, "validation_failed")
    end
    local named = {}
    for _, entry in ipairs(list) do
        if type(entry) ~= "table" then return saleRefusal(nil, "validation_failed") end
        local key = tostring(entry.bag) .. ":" .. tostring(entry.slot)
        if named[key] then return saleRefusal(nil, "validation_failed") end
        named[key] = true
    end
    if BBB.VENDOR_DOCK_BATCH_ENABLED ~= true then return saleRefusal(list[1], "adapter_disabled") end
    if not saleSettled(self) or not settleDone(self) then
        return saleRefusal(list[1], "throttled")
    end
    -- Every stack is checked before the first is sold, so a changed one stops the press with
    -- nothing sold.
    local gate = saleGate(self, list[1])
    if gate ~= nil then return saleRefusal(list[1], gate) end
    local where
    gate, where = saleSession()
    if gate ~= nil then return sessionRefusal(list[1], gate, where) end
    local going, stays = {}, nil
    for index, entry in ipairs(list) do
        local okRead, live, why = noted(pcall(self.VendorSaleRead, self, entry.bag, entry.slot))
        local reason, fields, diff
        if not okRead then
            reason = "revalidation_diff"
        elseif live == nil and why ~= "item_absent" then
            reason = why
        else
            reason, fields = saleSlotDiff(entry, live)
            if reason == nil and BBB.Containers.playerHeld(live.bag, live.slot) then
                reason, diff = "locally_ignored", heldDiff()
            elseif reason == nil and keptItem(self, live.itemId) then
                reason, diff = "locally_ignored", keptDiff()
            end
        end
        if reason == nil then
            going[#going + 1] = index
        else
            local out = saleRefusal(entry, reason,
                diff or (fields and diffFor(reason, fields)) or nil)
            out.of, out.stopped = #list, { index = index, refusal = out.refusal }
            if not SALE_STAYS[reason] then return out end
            stays = stays or out
        end
    end
    if #going == 0 then return stays end
    local token, sold, call, stopped = {}, 0, nil, nil
    for _, index in ipairs(going) do
        local entry = list[index]
        -- Nothing after the sale's own call can raise, so this stack was not sold.
        local okCommit, answer = noted(pcall(commit, self, entry, token))
        if not okCommit then
            stopped = { index = index, raised = true }
            break
        end
        if answer.ok ~= true then
            stopped = { index = index, refusal = answer.refusal, guided = answer.guided }
            break
        end
        sold, call = sold + 1, answer.call
        local held = flightOf(answer.taskUid, answer.bag, answer.slot)
        if held ~= nil then
            local okRead, word = noted(pcall(resolveSale, self, held))
            if not okRead then
                stopped = { index = index, raised = true }
                break
            end
            if word == "asking" then
                stopped = { index = index, asking = true }
                break
            end
        end
    end
    -- The first `sold` entries of `going` were handed over.
    local out = { ok = sold > 0, taskUid = list[1].taskUid, sold = sold, of = #list,
        call = call, handed = going, stopped = stopped or (stays and stays.stopped) or nil }
    if sold == 0 and stopped ~= nil then
        out.refusal = stopped.refusal or saleRefusal(list[stopped.index], "revalidation_diff").refusal
        out.guided = stopped.guided
    end
    return out
end

--- Binds a button to `context.batch`, a list of records like `VendorSellBindCommit`'s, in the order
--- they sell. The answer is `{ ok, sold, of, call, handed, stopped }`: `sold` of `of` stacks went
--- to the game, `handed` lists their indexes, and `stopped` is the stack that ended the press or
--- the first that stayed. With nothing sold it also has the first refusal.
function BBB:VendorSellBindBatch(button, context)
    self:VendorEnsureAdapter()
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = sellBatch(BBB, context.batch)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- `heard` is the event this read follows. After a slot's lock came and went, only a read on
-- `BAG_UPDATE_DELAYED` may say `failed`, because the client may unlock a sold slot before it
-- empties it. A red `UI_ERROR_MESSAGE` settles at once only a stack that never moved: it does not
-- say which stack it is about.
resolveSale = function(self, held, heard)
    local okCursor, kind, cursorId = guarded(_G.GetCursorInfo)
    if okCursor and kind == "item" and tonumber(cursorId) == held.itemId then
        held.asking = true
        return "asking"
    end
    local live = self:VendorSaleRead(held.bag, held.slot)
    local ended = saleWindowEnded(self, held)
    local word
    if live == nil or live.itemId ~= held.itemId or live.link ~= held.link then
        word = "confirmed"
    elseif live.locked then
        held.sawLock = true
        word = ended and "unknown" or "pending"
    elseif live.count ~= held.count then
        word = ended and "unknown" or "pending"
    elseif ended or held.asking
        or heard == (held.sawLock and "BAG_UPDATE_DELAYED" or "UI_ERROR_MESSAGE") then
        word = "failed"
    else
        word = "pending"
    end
    if word ~= "pending" then dropFlight(held) end
    return word
end

--- What came of a sale, by a read of its slot:
--- - `confirmed`: the stack is gone; `failed`: it is still there, unchanged and unlocked
--- - `pending`: not settled yet; `asking`: it is on the cursor while the game asks its own question
--- - `unknown`: still locked, or its count changed, when the wait ended
--- There is no timer; the panel asks on its own events.
function BBB:VendorSaleOutcome(prepared, heard)
    if type(prepared) ~= "table" or tonumber(prepared.bag) == nil
        or tonumber(prepared.slot) == nil then
        return "unknown"
    end
    local held = flightOf(prepared.taskUid, tonumber(prepared.bag), tonumber(prepared.slot))
    if held == nil then
        held = { bag = tonumber(prepared.bag), slot = tonumber(prepared.slot),
            itemId = prepared.itemId, link = prepared.link, count = prepared.count,
            over = true }
    end
    return resolveSale(self, held, heard)
end

-- ── The rendered words ──────────────────────────────────────────────────────
--
-- Functions, because `Locales\enUS.lua` loads after this file. Each keeps its literal key beside
-- its fallback for `test_locales.lua`.

local REFUSAL_TEXT = {
    plan_stale = function()
        return label("VENDOR_REFUSAL_PLAN_OUT_OF_DATE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload.")
    end,
    schema_unsupported = function()
        return label("VENDOR_REFUSAL_SCHEMA_UNSUPPORTED",
            "the addon does not understand that vendor row yet; update the addon.")
    end,
    validation_failed = function()
        return label("VENDOR_REFUSAL_VALIDATION_FAILED",
            "that vendor task failed the addon's checks, so it is not offered.")
    end,
    wrong_realm = function()
        return label("VENDOR_REFUSAL_WRONG_REALM", "that row belongs to another realm.")
    end,
    wrong_character = function()
        return label("VENDOR_REFUSAL_WRONG_CHARACTER",
            "that row belongs to another character.")
    end,
    -- The website can switch off buying and selling separately; its sentence is used only for the
    -- one it switched off.
    adapter_disabled = function(family)
        local released = family ~= nil and BBB.ActionFamilyReleaseOffText
            and BBB:ActionFamilyReleaseOffText(family)
        return released
            or label("VENDOR_REFUSAL_ADAPTER_DISABLED", "vendoring is switched off.")
    end,
    adapter_unsupported = function()
        return label("VENDOR_REFUSAL_ADAPTER_UNSUPPORTED",
            "the game does not offer the call this row needs.")
    end,
    in_combat = function()
        return label("VENDOR_REFUSAL_IN_COMBAT", "not while you are in combat.")
    end,
    locally_ignored = function()
        return label("VENDOR_REFUSAL_LOCALLY_IGNORED",
            "you asked this addon to skip this item.")
    end,
    house_closed = function()
        return label("VENDOR_REFUSAL_HOUSE_CLOSED",
            "open a merchant to work through this list.")
    end,
    -- Either the receipt queue is full, or an earlier sale or purchase is still settling.
    throttled = function()
        if not evidenceFull(BBB) then
            return label("VENDOR_REFUSAL_SALE_IN_FLIGHT", "wait for the last sale or purchase.")
        end
        return label("VENDOR_REFUSAL_THROTTLED",
            "there is no room to record this; /reload or log out, then try again once the"
                .. " desktop app has synced.")
    end,
    item_absent = function()
        return label("VENDOR_REFUSAL_ITEM_ABSENT",
            "that item is not where this row expected it.")
    end,
    variant_mismatch = function()
        return label("VENDOR_REFUSAL_VARIANT_MISMATCH",
            "that slot no longer holds the item this row named.")
    end,
    variant_unresolved = function()
        return label("VENDOR_REFUSAL_VARIANT_UNRESOLVED",
            "the game will not say which item that is.")
    end,
    qty_short = function()
        return label("VENDOR_REFUSAL_QTY_SHORT", "there is not that much of it here.")
    end,
    slot_locked = function()
        return label("VENDOR_REFUSAL_SLOT_LOCKED",
            "the game is still moving that stack; wait for it to land.")
    end,
    vendor_value_changed = function()
        return label("VENDOR_REFUSAL_VALUE_CHANGED",
            "this item is now worth more than your task list's limit for vendoring it.")
    end,
    quote_unavailable = function()
        return label("VENDOR_REFUSAL_QUOTE_UNAVAILABLE",
            "the game has not said what that is worth yet.")
    end,
    merchant_extended_cost = function()
        return label("VENDOR_REFUSAL_EXTENDED_COST",
            "that one costs currency rather than gold.")
    end,
    cap_exceeded = function()
        return label("VENDOR_REFUSAL_CAP_EXCEEDED",
            "that costs more than your max price.")
    end,
    insufficient_funds = function()
        return label("VENDOR_REFUSAL_INSUFFICIENT_FUNDS", "you cannot afford that.")
    end,
    action_forbidden = function()
        return label("VENDOR_REFUSAL_ACTION_FORBIDDEN",
            "the game does not let addons do this; buy it yourself and this list updates.")
    end,
    action_blocked = function()
        return label("VENDOR_REFUSAL_ACTION_BLOCKED",
            "the game blocked this; buy it yourself and this list updates.")
    end,
    client_refused = function()
        return label("VENDOR_REFUSAL_CLIENT_REFUSED", "the game did not make that purchase.")
    end,
    call_refused_unattributed = function()
        return label("VENDOR_REFUSAL_CALL_REFUSED_UNATTRIBUTED",
            "the game did nothing and gave no reason; buy it yourself and this list updates.")
    end,
    revalidation_diff = function()
        return label("VENDOR_REFUSAL_REVALIDATION_DIFF",
            "something changed since this was checked; look at the difference first.")
    end,
}

-- A sale's own sentences, where the shared ones speak of a purchase or a task list.
local SALE_TEXT = {
    adapter_disabled = function(family)
        local released = family ~= nil and BBB.ActionFamilyReleaseOffText
            and BBB:ActionFamilyReleaseOffText(family)
        return released or label("VENDOR_REFUSAL_SALE_DISABLED", "selling is switched off.")
    end,
    adapter_unsupported = function()
        return label("VENDOR_REFUSAL_SALE_UNSUPPORTED",
            "not available here; right-click the item in your bags.")
    end,
    house_closed = function(_, diff)
        local where = type(diff) == "table" and diff.where or nil
        if where == "buyback" then
            return label("VENDOR_REFUSAL_SALE_BUYBACK_TAB",
                "the merchant window is on its Buyback tab. Click its Merchant tab first.")
        elseif where == "repair" then
            return label("VENDOR_REFUSAL_SALE_REPAIR_MODE",
                "repair mode is on. Turn repair mode off first.")
        end
        return label("VENDOR_REFUSAL_SALE_HOUSE_CLOSED",
            "selling works only on the merchant's Merchant tab, with repair mode off.")
    end,
    destination_unsupported = function()
        return label("VENDOR_REFUSAL_SALE_OTHER_WINDOW", "close the other window first.")
    end,
    cursor_stuck = function()
        return label("VENDOR_REFUSAL_SALE_CURSOR", "clear your cursor first.")
    end,
    qty_short = function()
        return label("VENDOR_REFUSAL_SALE_COUNT",
            "the stack size changed; check the difference.")
    end,
    vendor_value_changed = function()
        return label("VENDOR_REFUSAL_SALE_VALUE",
            "the merchant's price changed; check the difference.")
    end,
    destination_rejects_item = function()
        return label("VENDOR_REFUSAL_SALE_NOT_SOLD_HERE",
            "no longer on this list; check your bags.")
    end,
    throttled = function()
        return label("VENDOR_REFUSAL_SALE_IN_FLIGHT", "wait for the last sale or purchase.")
    end,
    action_forbidden = function()
        return label("VENDOR_REFUSAL_SALE_BLOCKED",
            "the game blocked the addon's sale; right-click the item in your bags.")
    end,
    call_refused_unattributed = function()
        return label("VENDOR_REFUSAL_SALE_SILENT",
            "the game did nothing; right-click the item in your bags.")
    end,
    client_refused = function()
        return label("VENDOR_REFUSAL_SALE_FAILED",
            "the game did not sell this stack. Right-click it in your bags.")
    end,
}

SALE_TEXT.action_blocked = SALE_TEXT.action_forbidden

-- Only a sale is refused for these reasons.
REFUSAL_TEXT.destination_unsupported = SALE_TEXT.destination_unsupported
REFUSAL_TEXT.cursor_stuck = SALE_TEXT.cursor_stuck
REFUSAL_TEXT.destination_rejects_item = SALE_TEXT.destination_rejects_item

--- The sentence for a refusal, or nil for an unknown word, so that a raw code never reaches the
--- player. `family` is the action that refused.
function BBB:VendorRefusalText(reason, diff, family)
    if type(reason) ~= "string" then return nil end
    local entry = REFUSAL_TEXT[reason]
    if not entry then return nil end
    if reason == "locally_ignored" and type(diff) == "table" and diff.held == true then
        return label("ITEM_LOCK_REASON", "Locked")
    end
    if reason == "locally_ignored" and type(diff) == "table" and diff.kept == true then
        return label("VENDOR_DOCK_KEPT", "Kept")
    end
    if type(diff) == "table" and diff.sale == true and SALE_TEXT[reason] then
        entry = SALE_TEXT[reason]
    end
    return entry(family, diff)
end

--- Only `failed` and `unknown` have a sentence; the visit's own line says the rest.
function BBB:VendorSaleOutcomeText(outcome)
    if outcome == "failed" then return SALE_TEXT.client_refused() end
    if outcome == "unknown" then
        return label("VENDOR_REFUSAL_SALE_UNKNOWN", "check your bags before pressing again.")
    end
    return nil
end

--- Tells the player to trade in Blizzard's own window. `count` is how many the buy task still
--- wants.
function BBB:VendorGuidedText(direction, count)
    if direction == "buy" then
        local left = positive(count)
        if left == 1 then
            return BBB.FormatLabel("VENDOR_GUIDED_BUY_ONE",
                "buy %d from the merchant yourself; this list moves on"
                .. " once it is in your bags.", left)
        elseif left ~= nil and left > 1 then
            return BBB.FormatLabel("VENDOR_GUIDED_BUY_MANY",
                "buy %d from the merchant yourself; this list moves on"
                .. " once they are in your bags.", left)
        end
        return label("VENDOR_GUIDED_BUY",
            "buy it from the merchant yourself; this list moves on once it is in your bags.")
    end
    return label("VENDOR_GUIDED_SELL",
        "sell it at the merchant yourself; this list moves on once it is sold.")
end

-- ── The registry entries ────────────────────────────────────────────────────
--
-- Registered at the first question, not at load. `RegisterActionAdapter` raises on a family that is
-- already registered.
local registered = { vendor_sell = false, vendor_buy = false }

--- Registers both families unless they already are. Never raises.
function BBB:VendorEnsureAdapter()
    if not callable(self.RegisterActionAdapter) then return false end
    -- The logistics pages' switch stops both actions too, so that no working button outlives its
    -- page.
    local enabled = function() return BBB.LOGISTICS_ENABLED ~= false end
    local sell = ActionKit.ensureFamily(self, "vendor_sell", function()
        return {
            family = "vendor_sell",
            enabled = enabled,
            describe = function() return BBB:VendorDescribe("vendor_sell") end,
            -- Nothing to set up: the sale is an ordinary call from our own `OnClick`.
            arm = function() return true end,
            commit = function(prepared) return commit(BBB, prepared) end,
        }
    end, registered)
    local buy = ActionKit.ensureFamily(self, "vendor_buy", function()
        return {
            family = "vendor_buy",
            enabled = enabled,
            describe = function() return BBB:VendorDescribe("vendor_buy") end,
            -- Nothing to set up: the purchase is an ordinary call from our own `OnClick`.
            arm = function() return true end,
            commit = function(prepared) return BBB:VendorBuyCommit(prepared) end,
        }
    end, registered)
    return sell and buy
end
