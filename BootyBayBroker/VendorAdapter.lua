-- VendorAdapter.lua — the vendor family's two arms (spec 07): the sell arm, which is the
-- player-confirmed sale of carried stacks at an open merchant (the merchant dock's presses:
-- one stack, or a press of several, each stack its own sale) beside the plan's sell
-- checklist the player works in Blizzard's own window, and one player-confirmed purchase.
-- Registers `vendor_sell` and `vendor_buy` in Actions.lua's registry and renders nothing.
--
-- No merchant-cursor, bulk-junk or buy-back call is named anywhere in this file (a source
-- guard greps for them as identifiers). The container use is named once, inside the sale's
-- `commit`, after the final check; `BuyMerchantItem` once, inside `buyCommit`, with the
-- merchant index re-derived from the item's identity and an explicit quantity.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- ── Tunables ────────────────────────────────────────────────────────────────
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.

-- How many container slots one bag walk may read: a poisoned slot-count global is a
-- refused walk rather than a frozen client.
BBB.VENDOR_MAX_SLOTS_SCANNED = BBB.VENDOR_MAX_SLOTS_SCANNED or 4096

-- How many merchant rows one index re-derivation may read. A merchant page is ten
-- rows and the largest vendors run to a few hundred; the bound is what keeps a
-- poisoned count from walking forever inside a click handler.
BBB.VENDOR_MAX_MERCHANT_ROWS = BBB.VENDOR_MAX_MERCHANT_ROWS or 512

-- How many buy-back slots a sale's observation reads, newest first. The client keeps
-- twelve.
BBB.VENDOR_BUYBACK_WINDOW = BBB.VENDOR_BUYBACK_WINDOW or 12

-- How long a purchase's observation window may stand before this file stops waiting
-- for a client that never reported. Long enough for a slow realm, short enough that
-- a player whose client went quiet is not left holding a dead button.
BBB.VENDOR_SETTLE_SECONDS = BBB.VENDOR_SETTLE_SECONDS or 10

-- How long a guided hand-off's reading of the bags stands unrenewed
-- (`BBB:VendorBuyGuidedArm`); every paint where nothing moved renews it.
BBB.VENDOR_GUIDED_SECONDS = BBB.VENDOR_GUIDED_SECONDS or 600

-- The sale's own switch, the stored-bound idiom so AppData.lua can turn it off: it severs
-- the merchant dock's press and leaves the plan's sell checklist standing.
if BBB.VENDOR_DOCK_SELL_ENABLED == nil then BBB.VENDOR_DOCK_SELL_ENABLED = true end

-- The press of several's own switch, the same idiom: it severs that press alone and leaves
-- the one-stack Sell standing.
if BBB.VENDOR_DOCK_BATCH_ENABLED == nil then BBB.VENDOR_DOCK_BATCH_ENABLED = true end

-- How many stacks a press of several may sell: Blizzard's buyback list holds twelve, so no press
-- pushes a sale of its own off it (the next press may). A stored value may lower it, never raise it.
BBB.VENDOR_BATCH_MAX = BBB.VENDOR_BATCH_MAX or 12
local BATCH_CEILING = 12

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Every refusal is also a member of the wire's `task_blocked` set: a word no receipt
-- could carry renders as nothing.

local REFUSALS = {
    -- The plan side: the choke refused the task, or the plan disagrees with itself.
    "plan_stale", "schema_unsupported", "validation_failed", "wrong_realm",
    "wrong_character",
    -- The family side.
    "adapter_disabled", "adapter_unsupported", "in_combat", "locally_ignored",
    "house_closed", "throttled",
    -- The sell arm's exclusions.
    "item_absent", "variant_mismatch", "variant_unresolved", "qty_short",
    "slot_locked", "vendor_value_changed", "quote_unavailable",
    -- The sale's: another window would take the container use, the cursor is busy, or
    -- the slot holds a stack the press does not sell.
    "destination_unsupported", "cursor_stuck", "destination_rejects_item",
    -- The buy arm's exclusions.
    "merchant_extended_cost", "cap_exceeded", "insufficient_funds",
    -- The call itself.
    "action_forbidden", "action_blocked", "client_refused",
    "call_refused_unattributed", "revalidation_diff",
}
BBB.VENDOR_REFUSALS = REFUSALS

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end

-- What an observation window can conclude. `unknown` is FIRST CLASS: a client that
-- neither reported the purchase nor refused the call has told us nothing, and
-- collapsing that into `failed` would mint a false negative on a lane where the
-- gold may well have moved.
BBB.VENDOR_OUTCOMES = { "confirmed", "failed", "unknown" }

-- The two registry entries this file owns; the split is the registry's (Actions.lua
-- declares both).
BBB.VENDOR_FAMILIES = { "vendor_sell", "vendor_buy" }

-- Our refusal to spec 01's closed diff vocabulary, which the diff panel renders. A code
-- with no diff meaning maps to nothing rather than to a near miss.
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

-- A protected read. Returns ok plus the values and never a raise: every path here
-- is reached from a click handler the client does not wrap, so an unguarded raise
-- would reach Blizzard's own frame dispatch.
local function guarded(fn, ...)
    if not callable(fn) then return false end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok then return false end
    return true, a, b, c, d
end

local function refuse(reason, detail)
-- Unreachable while every call site passes a literal from the set; it guards the edit
-- that adds a refusal and forgets the vocabulary, whose token would render as nothing.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local field = ActionKit.field
local diffFor = ActionKit.diffFor(DIFF_OF_REFUSAL)

-- A stack the player locked: `locally_ignored` on the wire, said in the lock's own word.
local function heldDiff()
    local diff = diffFor("locally_ignored")
    diff.held = true
    return diff
end

-- A stack of an item the player keeps (BBB:VendorSellKept): `locally_ignored` on the wire,
-- said in the kept row's own word.
local function keptDiff()
    local diff = diffFor("locally_ignored")
    diff.kept = true
    return diff
end

-- Whether the list to sell keeps `itemId` from every sale, asked where VendorHistory.lua,
-- which loads after this file, answers; a read that raises is a doubt, so kept.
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

-- A protected call is legal only out of combat, and an unreadable predicate is a
-- fight: guessing otherwise runs a call the client refuses with nothing to say so.
local inCombat = ActionKit.inCombat

-- The base item id a `i:<id>[:<variant>]` key names, or nil. The one place this
-- file turns a wire key back into a client id, so a malformed key is refused once.
local function itemIdOf(key)
    if type(key) ~= "string" then return nil end
    local id = key:match("^i:(%d+)")
    return id and tonumber(id) or nil
end

-- ── The client surface, selected by callability ─────────────────────────────
--
-- Two generations, one shape, on every family below. NOTHING here branches on the
-- flavor: a client that publishes neither shape has no vendor family at all, which
-- is what `describe` reports. The container reads are Containers.lua's.

-- The merchant READ surface. The legacy getters are deprecated on current Retail
-- in favour of the namespace's struct form, so the namespace is preferred where it
-- answers and the positional tuple is the fallback — the same shape the container
-- pair takes, and for the same reason: one client cannot answer its reads modern
-- and its writes pre-10.0.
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

-- One merchant row, normalized across the two shapes. `nil` for a row this client
-- will not answer for, which is the only way an absent index is recognised.
local function readMerchantRow(api, index)
    if api.modern then
        local ok, info = guarded(api.struct, index)
        if not ok or type(info) ~= "table" then return nil end
        -- `MerchantItemInfo`'s own field names (MerchantFrameDocumentation.lua), not the
        -- tuple's: the lot size is `stackCount` and the currency flag `hasExtendedCost`,
        -- as Blizzard's MerchantFrame.lua reads them.
        return {
            index = index,
            price = tonumber(info.price),
            stack = tonumber(info.stackCount),
            available = tonumber(info.numAvailable),
            extendedCost = info.hasExtendedCost and true or false,
            purchasable = info.isPurchasable ~= false,
        }
    end
    -- The pre-10.0 tuple: name, texture, price, quantity, numAvailable,
    -- isPurchasable, isUsable, extendedCost, currencyID, spellID. Positions 3, 4,
    -- 5 and 8 are the four this file reads, and a Classic adapter reads them
    -- positionally or not at all.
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

-- The item key a merchant row is offering, or nil plus `false` where this client
-- will not say. An index alone is not an identity: without the link getter the buy
-- arm has no way to prove the row it is about to pay for is the row the plan named,
-- so an absent getter refuses rather than buying position 4 and hoping.
local function merchantKey(api, index)
    if not callable(api.link) then return nil, false end
    local ok, link = guarded(api.link, index)
    if not ok or type(link) ~= "string" then return nil, false end
    local id, variant, representable = BBB.Containers.ParseItemLink(link)
    if id == nil or not representable then return nil, false end
    if variant then return "i:" .. id .. ":" .. variant, true end
    return "i:" .. id, true
end

-- Whether the merchant window is open. The frame rather than the getters: a client
-- answers a shut merchant with nothing, and "the merchant is shut" and "this
-- client has no merchant API" are different sentences with different fixes.
local function merchantOpen()
    local frame = _G.MerchantFrame
    if type(frame) ~= "table" or not callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- The merchant row offering `itemKey`, found by the item's own identity, and whether
-- any row on the way was one this client would not name. Merchant indices are
-- POSITIONAL: the row at index 4 before a click is not necessarily the row at index 4
-- after it, so the item is what this file addresses and the index is only ever a
-- coordinate it has just recomputed.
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

-- One walk of the bags per question, and every reader answers out of it. Two maps,
-- because the refusals ask two questions:
--   byKey  the variant-strict key the plan named -> its largest stack and its total, and
--          the same over the stacks the player has not locked (`freeLargest`, `free`)
--          with the units of those they have (`heldUnits`)
--   byId   the base item id the slot's own link names -> the first readable stack of
--          ANOTHER variant, and the first stack whose link this build's parser could
--          not name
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
                    -- A stack the player locked is counted, never pointed at.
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

-- The best bag slot for `key`: the largest matching stack the player has not locked, which
-- the row points the player at. The player sells stack by stack, so the row is short only
-- when what the bags carry of the key outside a locked stack falls under `qty`. An
-- unnameable link is a different refusal from an absent item.
local function anchorFrom(index, key, qty)
    local held = index.byKey[key]
    local seen = held and held.largest or nil
    local best = (held ~= nil and held.free >= qty) and held.freeLargest or nil
    local id = itemIdOf(key)
    local other = (id ~= nil) and index.byId[id] or nil
    -- The variant miss is only ever consulted when NO stack of the wanted key was
    -- found, so every readable record under this base id is a different variant.
    return best, seen, other and other.unreadable or nil, other and other.variant or nil
end

-- How much of `key` the bags hold, out of the same one walk. The bag-diff
-- verification's two readings, and the only arithmetic this file does over the
-- player's stock.
local function carriedFrom(index, key)
    local held = index.byKey[key]
    return held and held.total or 0
end

local function carriedCount(api, containers, key)
    return carriedFrom(bagIndex(api, containers), key)
end

-- ── The item's own value ────────────────────────────────────────────────────
--
-- What a vendor pays is the item getter's eleventh return; no merchant call exposes it.
-- Where the client has none the sell arm refuses rather than render a zero.

local function itemGetter()
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.GetItemInfo) then return ns.GetItemInfo end
    if callable(_G.GetItemInfo) then return _G.GetItemInfo end
    return nil
end

-- What a vendor pays for one of `itemKey` on this client, and the item's name.
-- nil where the client has not cached the item yet — the honest answer, and the
-- one that makes the row wait rather than sell at a guess — or no merchant buys the stack
-- `source` a sale would take, or the item where there is none (BBB:MerchantRefuses). Answers
-- the unit price in copper and the item's name together, or neither.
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
        -- Ask the client to load it. A load request is a READ that answers later
        -- through `GET_ITEM_INFO_RECEIVED`; it moves nothing and confirms nothing,
        -- so the row simply becomes preparable on the next question the player asks.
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
-- The family the choke routes a task to is the block's own `direction`, so a sell arm
-- asked about a buy task refuses rather than valuing the wrong side of the trade.
local actionFor = ActionKit.actionFor
local locallyIgnored = ActionKit.locallyIgnored
local taskRecord = ActionKit.taskRecord

-- ── The guided hand-off: what the player's own purchase could have caused ───
--
-- On guided manual the player buys in Blizzard's window and this checks the purchase
-- arrived. It counts only a change that purchase could have caused: the task's item
-- arriving while a merchant offering it is open and no other window an item arrives
-- through (bank, guild bank, mailbox, trade) is, against the bags as they read when the
-- surface armed the hand-off, inside its window.
local OTHER_ITEM_SOURCES = { "BankFrame", "GuildBankFrame", "MailFrame", "TradeFrame" }

local function frameShown(name)
    local frame = _G[name]
    if type(frame) ~= "table" or not callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- Whether an arrival of `itemKey` here can be a purchase of it: a merchant open and
-- offering it, and no other window an item arrives through open beside it.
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

-- Read-time expiry. A client with no clock has no window to stand inside, so its
-- reading counts nothing rather than standing forever.
local function handoffLapsed(self, at)
    local now = serverNow(self)
    if now == nil or type(at) ~= "number" then return true end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_GUIDED_SECONDS, 600)))
    return now - at > ceiling
end

-- ── What a task has already bought or sold, kept across a reload ────────────
--
-- A merchant caps one purchase (`GetMerchantItemMaxStack`), so a big buy task is several
-- presses, one lot each; a sell task's whole surplus is sold a stack at a time, each
-- "mark sold" booking what left the bags. Each arm counts what its task has done, acts
-- only on what it still wants, and completes it once. Kept in the per-character file,
-- because the plan resident after a /reload is the same plan: what counts is the larger
-- of the plan's `progress.qty` and this record. One store per arm, one entry per task,
-- reset by a new revision, dropped once the plan no longer carries the task.
local BOUGHT, SOLD = "vendorBuyProgress", "vendorSellProgress"

local function progressStore(create, arm)
    return ActionKit.progressStore(arm, create)
end

-- Kept purchases whose window closed unknown this session: their late reading decides what
-- arrived, in the purchase's own context, so the bags alone count them only past a /reload.
local lateRead = setmetatable({}, { __mode = "k" })
-- A live plan change can remove a task before its own merchant delivers.
-- Keep that observation for this visit, within the same saved-lot budget.
local departed = {}
local MAX_PENDING_LOTS = 201

-- The purchase in flight is kept too, as the buy entry's `pending` (the item, what the bags
-- carried of it as the click read them, the lot, and the plan's stamps and the prices it was
-- made under), since its settle is a file-local a /reload kills. What the bags carry of the item
-- over that reading now, or nil unread.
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

-- Until it is resolved, a kept purchase counts what the bags show of it, up to the lot.
local function lotLanded(pending, current)
    if not ActionKit.sameGeneration(BBB, pending) or lateRead[pending] then return 0 end
    local qty, rise = positive(pending.qty), lotRise(pending, current)
    if qty == nil or rise == nil or rise <= 0 then return 0 end
    return math.min(rise, qty)
end

-- What a task has booked locally, its entry, and the plan's own progress.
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

-- What counts against a task: what it has booked, and its kept purchase where the bags show it.
local function doneSoFar(arm, uid, revision, record)
    local done, entry = bookedSoFar(arm, uid, revision, record)
    return done + lotLanded(entry and entry.pending)
end

local function taskKinds(self)
    if not callable(self.WorkflowTasks) then return end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return end
    local live = {}
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" and type(task.taskUid) == "string" then
            live[task.taskUid] = task.kind
        end
    end
    return live
end

-- Only a new purchase can displace an unresolved lot. Its validated v3
-- task list bounds the pending entries by the plan's action-task cap.
local function prune(self, store, uid, replacement)
    local live = replacement or taskKinds(self)
    if not live or not store then return end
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

-- Keep the earliest contributing receipt time. A new grant can exclude
-- the cumulative evidence while the local total still prevents a repeat.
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

-- Keep the purchase `prepared` just made as its task's `pending`, beside what it had booked
-- before, the plan's figure included, so it is resolved on top of that figure even where the
-- plan no longer carries the task then.
local function keepLot(self, prepared, pending, live)
    prepared.keptLot = pending
    if pending.carried == nil then return end
    local store = progressStore(true, BOUGHT)
    if store == nil then return end
    local uid, revision = prepared.taskUid, prepared.taskRevision
    prune(self, store, uid, live)
    local entry = buyEntry(self, uid, revision, pending)
    entry.pending = pending
    store[uid] = entry
end

-- A settled purchase's own `pending` goes: what it bought is read off the bags at its settle.
local function dropLot(uid, kept)
    if type(kept) ~= "table" then return end
    lateRead[kept] = nil
    local store = progressStore(false, BOUGHT)
    local entry = store and store[uid] or nil
    if type(entry) == "table" and entry.pending == kept then entry.pending = nil end
end

-- What a late reading credited of a kept purchase is no longer kept: the lot shrinks by it, and
-- goes once whole.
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

-- ── Attributed money ────────────────────────────────────────────────────────
--
-- A money leaf is `{copper, source}` or `{reason}`. A leaf whose source does not resolve
-- to a named, dated legend entry blocks its task (spec 02): a cap with no source behind
-- it is not a cap.

local legendEntry = ActionKit.legendEntry

-- One attributed money leaf out of an action block: the figure in copper, or nil
-- where the leaf carries none. The second answer is the BLOCKED flag — true when a
-- figure is present but unattributable, which is the one case a caller must not
-- render and must not read as absent either.
local function moneyLeaf(action, key)
    local leaf = type(action) == "table" and action[key] or nil
    if type(leaf) ~= "table" then return nil, false end
    local copper = positive(leaf.copper)
    if copper == nil then return nil, false end
    if legendEntry(action, leaf) == nil then return nil, true end
    return copper, false
end

-- ── Receipts and the evidence queue ─────────────────────────────────────────

local receipt = ActionKit.receipt

local function blockedReceipt(self, prepared, reason)
    if prepared == nil then return false end
    return ActionKit.blockedReceipt(self, prepared.taskUid, prepared.taskRevision, reason)
end

-- The gate every family that creates money rows reads before it arms. A device
-- whose evidence queue is at its cap with nothing droppable is losing the record of
-- what the player spent and earned, and refusing to arm is the only branch that
-- neither drops evidence nor grows the file without bound. Both vendor arms create
-- ledger rows, so both ask.
local function evidenceFull(self)
    if not callable(self.WorkflowReceiptCapacity) then return false end
    local ok, capacity = pcall(self.WorkflowReceiptCapacity, self)
    if not ok or type(capacity) ~= "table" then return false end
    return capacity.full == true
end

-- One ledger row. Receipts and ledger rows are recorded on their own lanes, neither
-- gated on the other. The basis is `bag_diff`: neither arm gets a client event naming
-- what moved, so the containers are the evidence.
local function ledgerRow(self, kind, row)
    if not callable(self.RecordLedgerObservation) then return false end
    local ok, stored = pcall(self.RecordLedgerObservation, self, kind, {
        basis = "bag_diff",
        itemId = row.itemId,
        itemName = row.itemName,
        qty = row.qty,
        unitCopper = row.unitCopper,
        totalCopper = row.totalCopper,
        observedAt = row.observedAt,
    })
    return ok and stored == true
end

-- ── A purchase kept across a session's end ──────────────────────────────────

-- What `n` units of a kept purchase cost: the lot's own total for all of it, else its unit
-- price times them, never past that total.
local function lotSpend(kept, n)
    local whole, unit = positive(kept.totalCopper), positive(kept.unitCopper)
    if whole ~= nil and n >= (positive(kept.qty) or 0) then return whole end
    if unit == nil then return nil end
    if whole ~= nil and unit * n > whole then return whole end
    return unit * n
end

-- The direct, late and recovered paths report the same running total. A quiet
-- credit is a precaution against rebuying an uncertain lot, never evidence.
local function creditPurchase(self, uid, revision, lot, qty, spent, itemName, quiet)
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
    if type(lot.capturedAt) ~= "number" then return entry.qty, false end
    local ledgered = ledgerRow(self, "vendor_purchase_observed", {
        itemId = itemIdOf(lot.key or lot.itemKey), itemName = itemName, qty = qty,
        unitCopper = positive(lot.unitCopper), totalCopper = spent, observedAt = lot.ledgerAt or lot.capturedAt })
    return entry.qty, ledgered
end

local function bookLot(self, uid, entry, credit, quiet)
    local kept = entry.pending
    entry.pending, lateRead[kept] = nil, nil
    if credit > 0 and ActionKit.sameGeneration(self, kept) then
        creditPurchase(self, uid, entry.revision, kept, credit, lotSpend(kept, credit), nil, quiet)
    end
end

local pending

-- Resolve previous sessions first. A live late reading stays with its own task,
-- unless the next call would overwrite that task's only record.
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

-- Only the rise seen before the next successful call belongs to the previous
-- observation. Keep that reading for the old row, even if the player uses it.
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

-- ── The purchase's observation window ───────────────────────────────────────
--
-- A purchase publishes no per-call result and a same-frame bag diff reads pre-purchase
-- state, so the window stands until a bag sweep shows the bought item's count moved or
-- the window times out, and until then the answer is `unknown`, never `failed`. Armed
-- only while a purchase is outstanding, on a private unnamed frame: AceEvent binds one
-- callback per (addon, event), so a fan-out registration would replace Bags.lua's. The
-- handler reads the bags, sets a flag and performs nothing; the next purchase is the
-- player's.
local settleFrame = nil
local settleArmed = false

-- A loot or another stack moving closes a sweep too, so a sweep is this purchase's
-- report only once the bought item's count has left the reading the observation diffs
-- against: one heard before the lot landed would read the purchase as nothing bought.
-- A purchase whose bags cannot be read closes on the sweep.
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
    -- One `pcall` per registration: `RegisterEvent` raises on an event the client
    -- does not publish, and a client with no delayed bag sweep still settles through
    -- the timeout below rather than holding the button forever.
    pcall(settleFrame.RegisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    settleArmed = true
end

local function disarmSettle()
    if settleFrame and settleArmed and callable(settleFrame.UnregisterEvent) then
        pcall(settleFrame.UnregisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    end
    settleArmed = false
end

-- A clockless client has no expiry at all, the direction that cannot report a
-- purchase as failed before the client has answered.
local function settleDone(self)
    return ActionKit.settleDone(self, pending, BBB.VENDOR_SETTLE_SECONDS)
end

-- ── The session latches, one per arm ────────────────────────────────────────
--
-- Per session and per client; the registry persists the matching mechanism degrade so
-- the surface offers guided manual. A refused purchase degrades `vendor_buy` alone and a
-- refused sale `vendor_sell` alone.
local latched = false
local saleLatched = false

--- Clear the buy arm's latch. The "try the button again" affordance, and nothing else.
function BBB:VendorClearLatch()
    latched = false
    return true
end

--- Clear the sale's latch: its "try the button again" affordance, and nothing else.
function BBB:VendorClearSellLatch()
    saleLatched = false
    return true
end

--- Whether the client refused a sale of ours this session, so the press stays guided.
function BBB:VendorSaleLatched()
    return saleLatched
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
-- Each `{ taskUid, bag, slot, itemId, link, count, at, batch }` from the call until one read
-- of its slot answers what became of it (`resolveSale`). Only the stacks of one press of
-- several (`batch`, that press's token) stand in flight together; otherwise one vendor
-- write is in flight at a time: a purchase's window diffs the bags a sale is emptying, and
-- the other way round.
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

-- Whether the sale's observation window has ended. A clockless client's never does.
local function saleWindowEnded(self, held)
    if held.over then return true end
    local now = ActionKit.serverNow(self)
    if now == nil or type(held.at) ~= "number" then return false end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_SETTLE_SECONDS, 10)))
    return now - held.at >= ceiling
end

-- What became of the sale `held` names, by one read of its slot: `confirmed` once the
-- stack left it, `asking` while the stack waits on the cursor for the game's question,
-- `pending` while it is locked or unchanged inside the window, `failed` unchanged and
-- unlocked after the bags settled on a cycled lock, the red error, the question's answer
-- or the window's end,
-- `unknown` still locked or changed in place when the window ended. Every word but
-- `pending` and `asking` ends the sale in flight.
local resolveSale

-- Whether no sale of ours is still in flight, the stacks of the press `batch` names aside.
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

-- ── describe: capability only ───────────────────────────────────────────────

local function familyEnabled(self, family)
    if not callable(self.ActionFamilyEnabled) then return false, "api_absent" end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not ok or enabled ~= true then return false, "kill_switch_off" end
    return true
end

-- What one vendor arm can do on this client right now. Pure client reads, never a
-- number and never a server request, so `/bbb verify` and an idle panel may call it
-- at any time. `family` is `vendor_sell` or `vendor_buy`.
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
        -- The sell arm needs the bags (to find the stack) and the item value (to judge
        -- it). The checklist's sale is the player's; the press's container use is
        -- resolved inside its commit, which refuses where the client has none.
        if BBB.Containers.readApi() == nil or itemGetter() == nil then
            return { available = false, reason = "api_absent", generation = "n/a" }
        end
        return { available = true, reason = "ok", generation = "n/a" }
    end
    -- The buy arm needs the merchant reads, the identity getter and the one call.
    local api = merchantApi()
    if api == nil or not callable(api.link) or not callable(_G.BuyMerchantItem) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── The sell checklist (the plan's sell rows) ───────────────────────────────

-- A merchant visit's sales that sell rows have already accounted for, per item key, by
-- position in the visit's own list (VendorHistory.lua's `BBB:VendorVisit`), so a sale counts
-- toward a task once. One table of positions per visit, under the visit's `serial`.
local soldCredit = {}

-- The `i:<id>[:<variant>]` key a visit's sale names, as a sell row names its item.
local function saleKey(sale)
    local variant = positive(sale.variant) or 0
    if variant > 0 then return "i:" .. tostring(sale.itemId) .. ":" .. variant end
    return "i:" .. tostring(sale.itemId)
end

-- The history's visit as it reads now (its answer for `serial`, where one is asked for), or
-- nil: none, or one with no serial to tell it from the next.
local function currentVisit(self, serial)
    if not callable(self.VendorVisit) then return nil end
    local ok, visit = pcall(self.VendorVisit, self, serial)
    if not ok or type(visit) ~= "table" or type(visit.sales) ~= "table"
        or visit.serial == nil then
        return nil
    end
    return visit
end

-- The visit of `serial` as it reads now, open or closed, or nil once the history no longer
-- holds it: what a visit proved outlasts the next merchant's opening.
local function visitOf(self, serial)
    if serial == nil then return nil end
    local visit = currentVisit(self, serial)
    if visit == nil or visit.serial ~= serial then return nil end
    return visit
end

-- The positions credited in visit `serial`. A visit met for the first time drops the
-- positions of the visits the history no longer holds.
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

-- The sales a row credited, per item key, while the buyback list can still hold them: `{
-- serial, at, qty }`, the visit, the sale's place in its list and the units credited. A
-- credited sale bought back since is owed: the next sales of its item make it up before any
-- counts toward a task.
local credited = {}

-- The units of `itemKey` credited and bought back since: what the next sales make up.
local function owedOf(self, itemKey)
    local owed = 0
    for _, entry in ipairs(credited[itemKey] or {}) do
        -- A visit the history no longer holds can no longer be bought back from.
        local visit = visitOf(self, entry.serial)
        local sale = visit and visit.sales[entry.at] or nil
        if type(sale) == "table" then
            local standing = not sale.boughtBack and positive(sale.qty) or 0
            if standing < entry.qty then owed = owed + entry.qty - standing end
        end
    end
    return owed
end

-- `qty` and `proceeds` less `owed` of their units, at their own price.
local function lessOwed(qty, proceeds, owed)
    if owed <= 0 or qty <= 0 then return qty, proceeds end
    local kept = math.max(0, qty - owed)
    return kept, math.floor(proceeds * kept / qty)
end

-- The proven sales of `itemKey` in `visit`'s list from position `from` through `through`,
-- bought-back ones aside: their count and what the vendor paid.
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

-- The visit open when each sell task's row was first read: `{ revision, serial }` per task.
-- From that visit on, what the history proved sold of the row's item is the task's to
-- claim, at whichever merchant it was sold and however many opened before the press.
local sellSince = {}

-- Note that task `uid`'s row was read under visit `serial`. The first reading of a task's
-- revision stands; the tasks the plan no longer lists are dropped with it.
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

-- The proven sales of `itemKey` no sell row has credited yet, bought-back ones aside: the
-- open visit's and, for a row read before (`since`, the serial of the visit it was first
-- read under), those of the earlier visits from that one on that the history still holds.
-- `{ qty, proceeds, ranges, visit, through }`: `ranges` the list positions read, one
-- `{ visit, from, through }` per visit, and `visit`, `through` the open visit's serial and
-- how far its list runs. nil with no open visit (the history switched off, or no merchant
-- open).
local function priorSales(self, itemKey, since)
    if type(itemKey) ~= "string" then return nil end
    local visit = currentVisit(self)
    if visit == nil or visit.open ~= true then return nil end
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
    -- What credited sales bought back since owe comes off first.
    prior.qty, prior.proceeds = lessOwed(prior.qty, prior.proceeds, owedOf(self, itemKey))
    return prior
end

-- The prior sales a held sell reading counted, read again now: a sale the player has since
-- bought back, or another row has credited, is no longer one to credit, and a visit the
-- history no longer holds proves none. What credited sales bought back owe (`owedOf`) comes
-- off them first. Never more than the reading counted. Answers `{ qty, proceeds, owed }`,
-- `owed` what they leave owed for the sales after the reading, or nil.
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

-- Whether a reading's sale is the history's to prove and book: the history is on, and a
-- visit was open when the reading was taken. Otherwise no visit will book it, and the
-- press observes and books the sale itself.
local function visitProves(prepared)
    return BBB.VENDOR_HISTORY_ENABLED ~= false and type(prepared.visit) == "table"
end

-- Every sale of the row's item its reading counted is accounted for once a row recorded
-- one: the reading's visit through its end (a reading no visit covers accounts for the
-- open visit's), and the prior sales of each earlier visit it read. What was owed is made up
-- by them, and each is kept as credited (`credited`).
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
    -- A sale older than the buyback list's twelve entries can no longer be bought back.
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_BUYBACK_WINDOW, 12)))
    while #list > cap do table.remove(list, 1) end
    credited[key] = list
end

-- What the reading's visit proved sold of the row's item: its sales after the reading that
-- no row has credited since, bought-back ones aside, plus the prior sales the reading held.
-- `{ qty, proceeds }`, or nil where the history no longer holds the reading's visit.
local function visitProof(self, prepared)
    local visit = visitOf(self, prepared.visit.serial)
    if visit == nil then return nil end
    local from = math.max(positive(prepared.visit.through) or 0,
        creditOf(self, visit.serial)[prepared.itemKey] or 0)
    local qty, proceeds = visitSales(visit, prepared.itemKey, from + 1, #visit.sales)
    -- What is owed beyond what the sales before the reading make up now comes off these.
    local prior = heldPrior(self, prepared)
    qty, proceeds = lessOwed(qty, proceeds, prior and prior.owed or owedOf(self, prepared.itemKey))
    if prior ~= nil then qty, proceeds = qty + prior.qty, proceeds + prior.proceeds end
    return { qty = qty, proceeds = proceeds }
end

-- The sell revalidation, in ONE function, called by `VendorSellPrepare` to build the
-- confirmation and by the dry run.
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
    -- WHAT THE TASK STILL WANTS SOLD (the progress block above). A task this
    -- character has already sold in full is not offered again: the plan resident until
    -- the next sync still lists it, and that plan is what is out of date.
    local record = taskRecord(self, uid)
    local done = doneSoFar(SOLD, uid, record and record.revision or nil, record)
    local remaining = qty - done
    if remaining <= 0 then return refuse("plan_stale", diffFor("plan_stale")) end
    local index = bagIndex(api, BBB.Containers.carriedBags())
    -- What this visit already sold of the item counts first: a player who sold at the
    -- merchant before selecting the row has done that much of it, and the bags need hold
    -- only the rest. So does what the visits since the row was first read sold.
    local since = sellSince[uid]
    since = since ~= nil and since.revision == (record and record.revision or nil)
        and since.serial or nil
    local prior = priorSales(self, action.itemKey, since)
    local fromPrior = prior ~= nil and math.min(prior.qty, remaining) or 0
    local want = remaining - fromPrior
    local source, seen, unreadable, variant = nil, true, nil, nil
    if want > 0 then
        source, seen, unreadable, variant = anchorFrom(index, action.itemKey, want)
    end
    if want > 0 and source == nil then
        if seen == nil then
            -- A slot holding the same base id whose link this build cannot name is
            -- not an absent item: the fix is a client that answers, not a shopping
            -- trip, so the two carry different words.
            if unreadable ~= nil then
                return refuse("variant_unresolved", diffFor("variant_unresolved", {
                    field("item", action.itemKey, nil, "item"),
                }))
            end
            -- And a readable stack of ANOTHER variant is a third fact: the item is
            -- there, in the wrong version of itself, and selling it would be selling
            -- something the plan did not name.
            if variant ~= nil then
                return refuse("variant_mismatch", diffFor("variant_mismatch", {
                    field("item", action.itemKey, variant.key, "item"),
                }))
            end
            return refuse("item_absent",
                diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
        end
        -- What the unlocked stacks cannot cover stands only in a stack the player locked.
        local carried = index.byKey[action.itemKey]
        if carried.heldUnits > 0 and carried.total >= want then
            return refuse("locally_ignored", heldDiff())
        end
        return refuse("qty_short", diffFor("qty_short", {
            field("qty", want, carriedFrom(index, action.itemKey), "qty"),
        }))
    end
    -- A locked slot is a stack the server has not finished answering for, and a
    -- checklist that ticked it would be crediting a sale mid-flight.
    if source ~= nil and source.locked then
        return refuse("slot_locked", diffFor("slot_locked", {
            field("qty", source.count, source.count, "qty"),
        }))
    end

    local expected, expectedBlocked = moneyLeaf(action, "expectedUnitCopper")
    local threshold, thresholdBlocked = moneyLeaf(action, "thresholdCopper")
    if expectedBlocked or thresholdBlocked then
        -- A figure whose provenance does not resolve blocks its task and renders
        -- nothing. Selling against it would be acting on a number the player could
        -- not have been shown.
        return refuse("validation_failed", diffFor("validation_failed"))
    end

    local live, itemName = itemValue(self, action.itemKey, source)
    if live == nil and threshold ~= nil then
        -- Nothing to judge the sale by. `quote_unavailable` rather than a zero: an
        -- uncached item has no value on this client YET, and the row becomes
        -- preparable again once the client answers.
        return refuse("quote_unavailable", diffFor("quote_unavailable", {
            field("unit_price", threshold, nil, "money"),
        }))
    end
    if live ~= nil and threshold ~= nil and live >= threshold then
        -- The item is worth at least what the plan was willing to lose it for. The
        -- compile decided at one moment and the client answers at another, so the
        -- exclusion is checked HERE, at the click, and it stops.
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
        source = source,
        expectedUnitCopper = expected,
        thresholdCopper = threshold,
        liveUnitCopper = live,
        -- The earlier sales this row may credit: their count, capped at what the task
        -- still wants, what the vendor paid for that many, and where they stand in each
        -- visit's list: kept at none where they only make up what is owed (`owedOf`), so
        -- the press marks them credited all the same.
        prior = prior ~= nil and #prior.ranges > 0 and {
            qty = fromPrior,
            proceeds = fromPrior > 0 and math.floor(prior.proceeds * fromPrior / prior.qty) or 0,
            ranges = prior.ranges,
        } or nil,
        -- The visit open at this reading and how far its list ran: the sales after that
        -- position are the ones the press may confirm (`visitProof`).
        visit = prior ~= nil and { serial = prior.visit, through = prior.through } or nil,
    }
end

-- How many buy-back slots the client is holding, bounded. The read is optional on
-- every client: an absent one means progress falls back to the bag diff alone.
local function buybackCount()
    if not callable(_G.GetNumBuybackItems) then return nil end
    local ok, n = guarded(_G.GetNumBuybackItems)
    if not ok then return nil end
    return positive(n)
end

-- One buy-back row, or nil. The tuple is the client's and this file reads it by the
-- documented position, which is the only way a Classic client answers at all.
local function buybackRow(index)
    if not callable(_G.GetBuybackItemInfo) then return nil end
    local ok, name, texture, price, quantity = guarded(_G.GetBuybackItemInfo, index)
    if not ok or name == nil then return nil end
    local row = {
        index = index,
        name = type(name) == "string" and name or nil,
        texture = texture,
        price = positive(price),
        quantity = positive(quantity) or 1,
    }
    -- Retail's own id getter, where it exists: an id is a stronger match than a
    -- name across locales, and its absence simply leaves the name to match on.
    local ns = _G.C_MerchantFrame
    if type(ns) == "table" and callable(ns.GetBuybackItemID) then
        local okId, id = guarded(ns.GetBuybackItemID, index)
        if okId then row.itemId = tonumber(id) end
    end
    return row
end

-- The sale this row named, as the buy-back slots the window gained since the reading, or
-- nil. By identity only (the item id where Retail's getter answers, else the name), never
-- by position: a slot that names no sale of this item prices nothing. Every gained slot
-- naming the item counts, since one "mark sold" may follow several sales. Answers
-- `{ index, price, quantity }`: the newest match's index, and a nil price when any
-- matched slot will not say what the vendor paid.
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
            if sale == nil then sale = { index = row.index, price = 0, quantity = 0 } end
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

-- Everything a "mark sold" tick needs: the reading taken just before the player's own
-- sale, for the observation to diff against. Reads only, and notes the visit a task's row
-- was first read under (`readSince`). Answers the prepared record, or a
-- `BBB.VENDOR_REFUSALS` member and, where an input moved, the diff.
function BBB:VendorSellPrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:VendorDescribe("vendor_sell")
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat("closed") then return refuse("in_combat", diffFor("in_combat")) end
    -- The evidence queue, asked BEFORE the player is told to sell: a sale whose
    -- record cannot be kept is one the site will never learn about, and a checklist
    -- that ticked it anyway would be losing the money evidence silently.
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
        -- The task's own quantity, what it had sold before this reading, and what it
        -- still wanted then (the progress block above).
        qty = resolved.qty,
        done = resolved.done,
        remaining = resolved.remaining,
        source = resolved.source ~= nil and { bag = resolved.source.bag,
            slot = resolved.source.slot, count = resolved.source.count } or nil,
        prior = resolved.prior,
        visit = resolved.visit,
        expectedUnitCopper = resolved.expectedUnitCopper,
        thresholdCopper = resolved.thresholdCopper,
        liveUnitCopper = resolved.liveUnitCopper,
        before = {
            carried = carriedFrom(resolved.index, resolved.itemKey),
            buyback = buybackCount(),
        },
    }
end

-- What the client actually did with the stack this row named: what the reading's merchant
-- visit proved sold (`visitProof`) where the history proves the reading's sales, else by BAG
-- DIFF plus the buy-back appearance. No client write, no state change, and `unknown` is
-- the honest answer while nothing has moved or been proved — it is not failure. The
-- outcome is a member of `BBB.VENDOR_OUTCOMES`, with the detail
-- `{ sold, proceeds, unitCopper, buybackIndex }` beside it.
function BBB:VendorSellObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    if visitProves(prepared) then
        local proof = visitProof(self, prepared)
        if proof == nil or proof.qty <= 0 then return "unknown", { sold = 0 } end
        local detail = { sold = proof.qty, proceeds = proof.proceeds }
        if proof.proceeds % proof.qty == 0 then detail.unitCopper = proof.proceeds / proof.qty end
        return "confirmed", detail
    end
    local api = BBB.Containers.readApi()
    if api == nil then return "unknown" end
    local containers = BBB.Containers.carriedBags()
    local now = carriedCount(api, containers, prepared.itemKey)
    local before = (prepared.before and prepared.before.carried) or 0
    local sold = before - now
    -- The visit's sales from before this row's reading, which the history proved and
    -- priced, stand beside the bag diff (`sellResolve`'s prior), as the visit reads now.
    local prior = heldPrior(self, prepared)
    if prior ~= nil and prior.qty > 0 then
        local bagged = sold > 0 and sold or 0
        local detail = { sold = bagged + prior.qty }
        if bagged == 0 then
            detail.proceeds = prior.proceeds
            return "confirmed", detail
        end
        local outcome, rest = self:VendorSellObserve({ itemKey = prepared.itemKey,
            itemId = prepared.itemId, itemName = prepared.itemName,
            liveUnitCopper = prepared.liveUnitCopper, before = prepared.before })
        if outcome ~= "confirmed" then return outcome, detail end
        detail.proceeds = (rest.proceeds or 0) + prior.proceeds
        detail.buybackIndex = rest.buybackIndex
        return "confirmed", detail
    end
    if sold <= 0 then return "unknown", { sold = 0 } end

    local detail = { sold = sold }
    -- The buy-back slots are Blizzard's own record of what it just bought from the
    -- player, so they are both the confirmation and the price: the slots' prices are
    -- what the vendor paid. Where the read is absent the bag diff still confirms the
    -- sale and the item's own value prices it.
    local heldBefore = prepared.before and prepared.before.buyback or nil
    local held = buybackCount()
    if held ~= nil and heldBefore ~= nil and held > heldBefore then
        local sale = buybackSale(prepared.itemId, prepared.itemName, heldBefore, held)
        if sale ~= nil then
            detail.buybackIndex = sale.index
            local unit = nil
            if sale.price ~= nil and sale.quantity > 0 and sale.price % sale.quantity == 0 then
                unit = sale.price / sale.quantity
            end
            if sale.price ~= nil and sale.quantity == sold then
                detail.proceeds = sale.price
                detail.unitCopper = unit
            elseif unit ~= nil then
                -- The gained slots account for less than left the bags (a full window
                -- pushed its oldest slot out), so the sale is priced at the slots' unit
                -- times what the bag diff says was sold.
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
        -- The stack left the bags and this client will not say for how much. That is
        -- a sale nobody can book, so it is reported as unknown rather than booked at
        -- an invented price.
        return "unknown", detail
    end
    return "confirmed", detail
end

--- Whether a held sell reading (`VendorSellPrepare`'s record, kept from before the
--- player's sale) no longer stands at the open merchant: the bags hold more of the item
--- than it read (a buy-back or a loot moved the baseline up), it was taken under another
--- visit than the one open now (or under none), or a sale it counted as prior was bought
--- back. A fresh reading then counts again what the visits since the row was first read
--- sold (`priorSales`), so nothing the player sold since is lost; at a closed merchant the
--- held reading stays.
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
    local prior = prepared.prior
    if type(prior) ~= "table" then return false end
    local live = heldPrior(self, prepared)
    return live == nil or live.qty < prior.qty
end

--- Of the sell tasks `taskUids` names, the set the lock alone stands in the way of, at a
--- merchant or away from one: the stacks the player has not locked fall short of what the task
--- still wants, and the locked ones would make it up. The Vendor section leaves these out.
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
            if prior ~= nil then want = want - math.min(prior.qty, want) end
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

-- Record the sale the player performed: the observation, its result receipt (and the
-- completion, on the sale that reaches the task's quantity) and, for a sale no visit
-- covers, one ledger row. No client call, and nothing here begins the next row. Answers
-- the outcome word and the observation's detail; a confirmed record also carries
-- `prepared.progress`.
function BBB:VendorSellRecord(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    if prepared.recorded then return prepared.recorded, prepared.recordedDetail end
    -- The visit is brought up to what the client shows now before its proof is read, so a
    -- sale whose events have not arrived yet is not missed.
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
        -- Nothing observed. The row stays where it is, the surface says "this has
        -- not happened yet", and no money is booked for a sale nobody can see.
        details.payload = { result = "unknown" }
        receipt(self, "action_result_observed", details)
        prepared.recorded, prepared.recordedDetail = outcome, detail
        return outcome, detail
    end

    local sold = math.max(1, math.floor(detail.sold or 0))
    -- The sales its reading counted are this record's now, so no later row counts them.
    creditSales(self, prepared)
    -- The task's running total, and whether this sale is the one that reached it (the
    -- progress block above). The wire keeps `progress_qty = max(stored, reported)`, so
    -- a sale reports the TOTAL after it rather than its own size, exactly as a
    -- purchase's lot does.
    local wanted = positive(prepared.qty) or 0
    local before = doneSoFar(SOLD, prepared.taskUid, prepared.taskRevision,
        taskRecord(self, prepared.taskUid))
    local total = recordSold(self, prepared.taskUid, prepared.taskRevision, sold)
    local reached = wanted > 0 and before < wanted and total >= wanted
    prepared.progress = { qty = total, requestedQty = wanted }
    details.payload = { result = "confirmed", progress = { qty = total } }
    receipt(self, "action_result_observed", details)
    -- ONCE, on the sale that reached the task's quantity: a stack short of it is
    -- progress, and one after it is not a second completion.
    if reached then
        receipt(self, "task_completed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
        })
    end
    -- The visit that proved the sale books it when it ends, so the press books the money
    -- only for a sale no visit covers (`visitProves`): one sale, one row.
    prepared.ledgered = not visitProves(prepared)
        and ledgerRow(self, "vendor_sale_observed", {
            itemId = prepared.itemId,
            itemName = prepared.itemName,
            qty = sold,
            unitCopper = detail.unitCopper,
            totalCopper = detail.proceeds,
        })
        or false
    prepared.recorded, prepared.recordedDetail = outcome, detail
    return outcome, detail
end

--- Bind the sell row's control. Not a commit: the button records what the player
--- already did, so the file that owns the observation owns the press.
--- `context.onResult`, when present, is handed what the press recorded.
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

-- The buy revalidation, in ONE function, for `VendorBuyPrepare`'s confirmation and for
-- `buyCommit`'s re-derivation inside the click.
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
    local expected, expectedBlocked = moneyLeaf(action, "expectedUnitCopper")
    if capBlocked or expectedBlocked or cap == nil then
        -- The wire makes `maxUnitCopper` required on the buy arm precisely so this
        -- fence can never be absent, and a figure whose provenance does not resolve
        -- is not a fence either.
        return refuse("validation_failed", diffFor("validation_failed"))
    end

    -- WHAT THE TASK STILL WANTS. A task this character has already bought in full is
    -- not bought again: the plan resident until the next sync still lists it, and
    -- that plan is what is out of date.
    local record = taskRecord(self, uid)
    local revision = record and record.revision or nil
    local done = doneSoFar(BOUGHT, uid, revision, record)
    local remaining = qty - done
    if remaining <= 0 then return refuse("plan_stale", diffFor("plan_stale")) end

    -- THE INDEX IS RE-DERIVED, EVERY TIME (`merchantRowFor`).
    local found, unreadable = merchantRowFor(api, action.itemKey)
    if found == nil then
        if unreadable then
            -- An index alone is not an identity. A merchant whose links this client
            -- will not answer for is one this arm refuses rather than paying at a
            -- position it cannot name.
            return refuse("variant_unresolved", diffFor("variant_unresolved", {
                field("item", action.itemKey, nil, "item"),
            }))
        end
        return refuse("item_absent",
            diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
    end

    -- A currency cost is a different transaction from the one the plan priced: the
    -- task is denominated in copper, and an extended cost row cannot be checked
    -- against it at all.
    if found.extendedCost then
        return refuse("merchant_extended_cost", diffFor("merchant_extended_cost"))
    end
    if not found.purchasable then
        return refuse("item_absent", diffFor("item_absent", {
            field("item", action.itemKey, nil, "item"),
        }))
    end

    -- Limited stock. The client's own answer, where it gives one: -1 is unlimited.
    -- Measured against what the task still wants, which this merchant has to cover.
    local available = found.available
    if available ~= nil and available >= 0 and available < remaining then
        return refuse("qty_short", diffFor("qty_short", {
            field("qty", remaining, math.max(0, available), "qty"),
        }))
    end

    -- THE LOT this ONE confirmation buys: what the task still wants, never more than
    -- the client's own per-purchase ceiling where it publishes one. Always passed
    -- explicitly — omitting it buys a whole stack on every client since 4.1. Every
    -- figure below is the lot's, because the lot is what this press pays for.
    local buyQty = remaining
    if callable(api.maxStack) then
        local okStack, maxStack = guarded(api.maxStack, found.index)
        local ceilingQty = okStack and positive(maxStack) or nil
        if ceilingQty ~= nil and ceilingQty > 0 and ceilingQty < buyQty then
            buyQty = ceilingQty
        end
    end

    -- The merchant prices a STACK; the plan prices a unit. Dividing is the only way
    -- the two meet, and a price that does not divide evenly is rounded UP so a
    -- rounding error can never make a purchase look cheaper than it is.
    local stack = math.max(1, found.stack or 1)
    local price = positive(found.price)
    if price == nil then
        return refuse("quote_unavailable", diffFor("quote_unavailable"))
    end
    local unit = math.ceil(price / stack)
    local total = math.ceil(price * buyQty / stack)

    -- Both figures, compared against the task's own attributed leaves. Unit AND
    -- total: a per-unit price that still matches while the stack size moved changes
    -- what the player pays, and the doctrine names both.
    if expected ~= nil and (unit ~= expected or total ~= expected * buyQty) then
        return refuse("revalidation_diff", diffFor("revalidation_diff", {
            field("unit_price", expected, unit, "money"),
            field("total_price", expected * buyQty, total, "money"),
        }))
    end

    -- The spend fence is `maxUnitCopper × qty`, computed here: the wire's `vendor`
    -- object carries no total cap. Held per lot, which keeps the task's whole spend
    -- inside `cap × qty`; the per-unit check is implied by it. The diff names both
    -- figures because the player recognises the per-unit one.
    if total > cap * buyQty then
        return refuse("cap_exceeded", diffFor("cap_exceeded", {
            field("unit_price", cap, unit, "money"),
            field("total_price", cap * buyQty, total, "money"),
        }))
    end

    -- Funds. An ABSENT `GetMoney` refuses: a purchase this file cannot prove is
    -- affordable is one it does not attempt, which is the fail-closed direction.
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
        maxUnitCopper = cap,
        expectedUnitCopper = expected,
        funds = purse,
        taskRevision = revision,
    }
end

--- Everything a purchase confirmation needs. Reads only; `VendorBuyCommit` runs the
--- same checks again inside the click.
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
    -- A purchase already in flight is not a second click's business: one
    -- confirmation buys one lot, and the next needs the client to have answered for
    -- this one — otherwise the second revalidation reads a bag the first one is
    -- still filling.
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
        index = resolved.index,
        qty = resolved.qty,
        done = resolved.done,
        remaining = resolved.remaining,
        buyQty = resolved.buyQty,
        unitCopper = resolved.unitCopper,
        totalCopper = resolved.totalCopper,
        maxUnitCopper = resolved.maxUnitCopper,
        expectedUnitCopper = resolved.expectedUnitCopper,
        funds = resolved.funds,
        before = {
            carried = api and carriedCount(api, BBB.Containers.carriedBags(), resolved.itemKey)
                or nil,
            money = resolved.funds,
        },
    }
end

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return ActionKit.commitRefusal(prepared, reason, diff or diffFor(reason), "bought", latched)
end

-- Only OUR call's refusal latches the family (ActionKit.refusalVerdict).
local refusalVerdict = ActionKit.refusalVerdict

-- THE ONE FUNCTION IN THIS FILE THAT NAMES A PURCHASE. Named `buyCommit`: the shipped
-- movement guard admits a container symbol only in a function named exactly `commit`,
-- and that name is the sale's.
local function buyCommit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    if not ActionKit.sameGeneration(self, prepared) then
        return commitRefusal(self, nil, "plan_stale")
    end
    -- The kill switches, first and every time. A family switched off between the arm
    -- and the click performs nothing, and the receipt says which switch it was.
    local row = self:VendorDescribe("vendor_buy")
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat("closed") then return commitRefusal(self, prepared, "in_combat") end
    if not settleDone(self) or not saleSettled(self) then
        return commitRefusal(self, prepared, "throttled")
    end
    if pending then self:VendorBuySettle(pending.prepared) end
    local state = planState(self)
    local live = state and state.schemaVersion == 3 and taskKinds(self)
    if not live or live[prepared.taskUid] ~= "vendor" then
        return commitRefusal(self, prepared, "plan_stale")
    end
    if not resolveKeptLots(self, prepared, live) then
        return commitRefusal(self, prepared, "throttled")
    end
    if evidenceFull(self) then return commitRefusal(self, prepared, "throttled") end

    local resolved, reason, diff = buyResolve(self, prepared.taskUid)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end
    if resolved.taskRevision ~= prepared.taskRevision or resolved.itemKey ~= prepared.itemKey then
        return commitRefusal(self, prepared, "plan_stale")
    end

    -- The figures the player was SHOWN, re-checked against the ones the click just
    -- re-derived. A merchant that re-priced between the arm and the click is a
    -- difference to show, not a purchase to make.
    if prepared.unitCopper ~= nil and resolved.unitCopper ~= prepared.unitCopper then
        return commitRefusal(self, prepared, "revalidation_diff",
            diffFor("revalidation_diff", {
                field("unit_price", prepared.unitCopper, resolved.unitCopper, "money"),
            }))
    end
    -- And the lot: a task that moved on between the arm and the click (a lot the
    -- player bought by hand, a merchant ceiling that changed) buys a different
    -- quantity from the one on screen, which is a difference to show.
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
    if older and carried == nil then return commitRefusal(self, prepared, "throttled") end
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

    -- ONE call, with an EXPLICIT quantity. Without the second argument a stacked
    -- item purchases a whole stack, so a task asking for five would buy five stacks
    -- of five — the one failure in this file that costs the player gold silently.
    local performed = _G.BuyMerchantItem
    if not callable(performed) then
        if callable(self.DisarmWorkflowAction) then
            pcall(self.DisarmWorkflowAction, self, token)
        end
        return commitRefusal(self, prepared, "adapter_unsupported")
    end
    local called, ok, why = guarded(performed, resolved.index, resolved.buyQty)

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
    -- The client answered our call with a refusal of its own, which is a VISIBLE
    -- failure rather than a silent one — and it is not a protection refusal, so no
    -- family is latched for it.
    if called and ok == false then
        local word = why == "insufficient_funds" and "insufficient_funds" or "client_refused"
        receipt(self, "action_result_observed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            payload = { result = "failed", progress = { qty = 0 } },
            reasonCode = "client_error",
        })
        return commitRefusal(self, prepared, word)
    end
    if not called then
        return commitRefusal(self, prepared, "client_refused")
    end

    prepared.index = resolved.index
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
    keepLot(self, prepared, lot, live)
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

--- Perform ONE purchase, from a real `OnClick` only: no timer, event or OnUpdate in this
--- file reaches it. Re-derives the index, re-reads both prices and re-checks the fence,
--- the funds and the switches first, and stops on any difference with zero purchases.
function BBB:VendorBuyCommit(prepared)
    return buyCommit(self, prepared)
end

--- Bind a confirm control to the buy arm's commit: the surface owns the button's look
--- and arming, this file what its click does. `context.onResult`, when present, is
--- handed the click's answer (a client ignores an OnClick's return).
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

-- What a GUIDED purchase cost, from the merchant's own quote on the row: the lot's
-- total where the player bought exactly the lot the confirmation priced, else the
-- per-unit quote times what arrived. Per unit is rounded UP by `buyResolve`, the
-- direction that never books a purchase cheaper than it was. Nil where nothing
-- arrived or the row carries no quote.
local function guidedSpend(prepared, bought)
    if bought <= 0 then return nil end
    if bought == prepared.buyQty and positive(prepared.totalCopper) ~= nil then
        return prepared.totalCopper
    end
    local unit = positive(prepared.unitCopper)
    if unit == nil then return nil end
    return unit * bought
end

local awaitingBags = false

-- The guided baseline ends the inherited observation of this item. Other
-- items may still be arriving and keep their first sweep.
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

--- Arm the guided hand-off on `prepared`: the bag reading the player's own purchase is
--- measured against. Called on every paint with the standing record as `standing`:
--- unmoved bags renew it, moved bags leave it for the observation, a lapsed one is
--- replaced. Out of context (no merchant offering the item, or another arrival window
--- open) it arms nothing and clears what it held. Answers whether one stands.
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
        carried = carried, itemKey = prepared.itemKey, taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision, deviceRef = prepared.deviceRef, planSequence = prepared.planSequence,
        buyQty = prepared.buyQty, unitCopper = prepared.unitCopper, totalCopper = prepared.totalCopper,
    }, prepared.qty)
    return true
end

-- What the client did with the purchase `prepared` named, by bag diff: a purchase
-- publishes no per-call result, so `unknown` is the answer while the bags have not
-- moved. An attempted record is read once the window closed. A guided one counts the
-- item arriving in the purchase's own context against the armed reading, `confirmed`
-- however much of the task it covers, and is never `failed`; a reading the row cannot
-- own comes back marked `discard` so the surface re-arms. Answers a
-- `BBB.VENDOR_OUTCOMES` member and `{ bought, spent }`.
function BBB:VendorBuyObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = BBB.Containers.readApi()
    if api == nil then return "unknown" end
    -- The window first: a diff read before the client reported is over pre-purchase
    -- state. A guided row waits too, since a purchase of ours may be filling the bags.
    if not settleDone(self) then return "unknown" end
    local now = carriedCount(api, BBB.Containers.carriedBags(), prepared.itemKey)
    if prepared.attempted ~= true then
        local handoff = prepared.handoff
        if type(handoff) ~= "table" then return "unknown", { bought = 0 } end
        if handoff.consumed or not ActionKit.sameGeneration(self, handoff)
            or handoffLapsed(self, handoff.capturedAt) or not purchaseContext(prepared.itemKey) then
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
        -- The LOT the client agreed to, however much more arrived: another of the
        -- item landing in the same window is not this call's, and counting it would
        -- move the task past what its presses bought.
        detail.bought = math.min(bought, prepared.buyQty or bought)
        return "confirmed", detail
    end
    if bought == 0 then
        -- Nothing arrived and nothing was refused. A client that never reported has
        -- told us nothing at all, which is not the same statement as "it failed".
        if pending ~= nil and pending.timedOut then return "unknown", detail end
        return "failed", detail
    end
    return "unknown", detail
end

-- Close the outstanding purchase and record what the client did. Called by the surface
-- after the merchant reported, never by a timer. A guided row records only a purchase
-- it observed (result, completion and ledger row, no `action_attempted`); until the
-- bags show it the row stays open. Answers the outcome word and the detail.
function BBB:VendorBuySettle(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    if prepared.settled then return prepared.settled, prepared.settledDetail end
    local outcome, detail = self:VendorBuyObserve(prepared)
    local guided = prepared.attempted ~= true
    if guided and outcome ~= "confirmed" then return outcome, detail end
    -- Still in flight: the window has not closed, so there is nothing to record yet.
    -- Answering here rather than emitting an `unknown` result is what keeps one
    -- confirmation to one result row.
    if outcome == "unknown" and pending ~= nil and not pending.reported
        and not pending.timedOut then
        return outcome, detail
    end
    local lot = guided and prepared.handoff or prepared.keptLot
    local valid = ActionKit.sameGeneration(self, lot)
    if not valid then outcome, detail = "unknown", nil end
    if valid and outcome == "unknown" then
        lot.lateFrom = serverNow(self)
        lateRead[lot] = prepared.taskUid
    else
        dropLot(prepared.taskUid, prepared.keptLot)
    end
    if outcome == "confirmed" then
        if guided then
            -- The first rise dates the purchase. A reading that straddles a
            -- new grant cannot establish which side of its floor the rise fell on.
            lot.consumed = true
            lot.taskSyncAllowed = ActionKit.canReportPending(self, lot)
            if lot.capturedAt <= self:LedgerCaptureFloor() then lot.ledgerAt = lot.capturedAt end
            lot.capturedAt = lot.observedAt
        end
        local revision = lot.taskRevision or prepared.taskRevision
        local total, ledgered = creditPurchase(self, prepared.taskUid, revision, lot,
            detail.bought, detail.spent or lot.totalCopper, prepared.itemName)
        if revision == prepared.taskRevision then
            prepared.progress = { qty = total, requestedQty = lot.requestedQty }
        end
        prepared.ledgered = ledgered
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
            -- An unknown result carries no progress, even zero.
            details.payload = { result = "unknown" }
        end
        if report then receipt(self, "action_result_observed", details) end
    end
    prepared.settled, prepared.settledDetail = outcome, detail
    -- The window is the ATTEMPTED purchase's own: a guided row never opened one, and
    -- closing it here would take down a purchase of ours still being observed.
    if not guided then
        if pending and pending.previous then lateRead[pending.previous] = nil end
        pending = nil
        disarmSettle()
    end
    return outcome, detail
end

--- A purchase of ours that settled `unknown` (the window closed before the bags moved),
--- read again on each later bag reading. What has arrived since its own before-reading, in
--- the purchase's own context (the merchant offering the item open, no other window an
--- item arrives through), is credited as a superseding result: capped at the lot, less
--- what this purchase was already credited (`lateBought`), so a lot that lands over
--- several readings is credited once, whole. Answers `confirmed` and `{ bought, spent }`
--- for the part this reading adds, `unknown` while nothing more has arrived, or `lapsed`
--- once no reading can be this purchase's any more (the context or the window gone, or
--- the lot credited whole).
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
    local bought = math.min(rise, kept.qty)
    if bought <= 0 then return "unknown" end
    local reached = lateDone + bought
    -- Two explicit reads of the same task can race. The later lot must
    -- start beyond anything this reading just credited.
    if pending and pending.previous == kept then
        local fresh = pending.prepared
        pending.before = pending.before + bought
        fresh.before.carried, fresh.keptLot.carried = pending.before, pending.before
        pending.reported = false
    end
    -- The lot's spend across its credits: each books what the credits so far come to less
    -- what the earlier ones booked, never past the lot's own total.
    local whole = positive(prepared.totalCopper)
    local function spentFor(n)
        local spent = guidedSpend(prepared, n)
        if spent ~= nil and whole ~= nil and spent > whole then spent = whole end
        return spent
    end
    local spent = spentFor(reached)
    if spent ~= nil then spent = spent - (spentFor(lateDone) or 0) end
    local detail = { bought = bought, spent = spent }
    shrinkLot(prepared.taskUid, kept, bought, spent)
    local total, ledgered = creditPurchase(self, prepared.taskUid, prepared.taskRevision,
        kept, bought, spent, prepared.itemName)
    prepared.progress = { qty = total, requestedQty = kept.requestedQty }
    prepared.ledgered = ledgered
    prepared.lateBought = reached
    prepared.settled = "confirmed"
    prepared.settledDetail = { bought = reached, spent = spentFor(reached) }
    return "confirmed", detail
end

-- A logout cuts a live call short. If some of its lot may already have been
-- used, count it locally without claiming proof of a purchase.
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

--- PLAYER_LOGOUT, which a /reload fires too, through the Collectors fan-out ahead of the
--- saved-data budget: the purchase in flight settles on the bags as they read now, its window
--- ending with the session, so what has not arrived is unknown and never failed.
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

-- A /reload leaves the bags intact. On login the first world can precede
-- the bags, so read them at their first sweep, the next press or logout.
local function onRecoveryEvent(frame, event, _, reloading)
    if event == "MERCHANT_CLOSED" then
        departed = {}
        for lot, uid in pairs(lateRead) do
            if lot.frozenQty == 0 then dropLot(uid, lot) end
        end
        -- End a cold read before loot away from the merchant can claim it.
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
        end
    end
end

--- What a buy task has bought and what it asks for: `{ qty, requestedQty }`, or nil
--- for a task the resident plan does not carry. A READ, and the surface's source for
--- the quantity still to buy whether or not a merchant is open to prepare against.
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

-- ── The sale: one carried stack, sold at an open merchant from a press ──────
--
-- The merchant dock's press on Retail and WoW Forever. One press sells one bag slot
-- through one container use, made by `commit` after the final check: the switches, the
-- visit, the merchant session, nothing else that would take the use, one live read of the
-- slot against what the press showed, and the dock's own verdict over that read. This
-- file reads no price: the verdict is the caller's function. The press books nothing;
-- the open visit (VendorHistory.lua) records the sale and books it when the merchant
-- closes.

local SALE_UID_PREFIX = "local:vendor_sell:"

-- The windows Blizzard's own bag click hands a stack to ahead of the merchant
-- (ContainerFrameItemButton_OnClick), and the others of that kind.
local SALE_HAZARD_FRAMES = {
    "BankFrame", "GuildBankFrame", "MailFrame", "TradeFrame", "AuctionHouseFrame",
    "AuctionFrame", "ItemUpgradeFrame", "ObliterumForgeFrame", "ChallengesKeystoneFrame",
    "AzeriteRespecFrame", "RuneforgeFrame", "ScrappingMachineFrame", "ItemInteractionFrame",
    "VoidStorageFrame", "ItemSocketingFrame", "ProfessionsCustomerOrdersFrame",
}

-- The interactions that take a bag click whether or not their frame is drawn, by
-- Enum.PlayerInteractionType member; a member this client lacks is skipped.
local SALE_HAZARD_INTERACTIONS = {
    "TradePartner", "Banker", "GuildBanker", "CharacterBanker", "AccountBanker",
    "MailInfo", "Auctioneer", "BlackMarketAuctioneer", "VoidStorageBanker",
    "ObliterumForge", "ScrappingMachine", "AzeriteRespec", "ItemInteraction",
    "LegendaryCrafting", "ItemUpgrade", "ProfessionsCustomerOrder", "ProfessionsCustomerOrders",
}

-- The legacy slot tuple's sixth return (lootable), passed through.
local function noteLoot(note, ...)
    note((select(6, ...)))
    return ...
end

--- Whether a vendor would take the stack in (`bag`, `slot`) back as a refund rather than buy
--- it, by Blizzard's own test (ContainerFrame_GetExtendedPriceString): a refund time with
--- an item, money or currency cost behind it. Answers true or false, or nil and "absent"
--- (no read on this client) or "raised" (a read that raised or answered something else).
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

-- Whether the stack is below full durability, where a merchant pays less than the item's
-- price: true, false (a stack that never wears has none), or nil where the read is absent, raised or
-- kept to itself by the client.
local function saleDamaged(bag, slot)
    local ns = _G.C_Container
    local fn = type(ns) == "table" and ns.GetContainerItemDurability or nil
    if not callable(fn) then fn = _G.GetContainerItemDurability end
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

--- One live read of the carried slot (`bag`, `slot`) for a sale, or nil and a refusal
--- word. Answers `{ bag, slot, itemId, link, count, locked, noValue, hasLoot, quality,
--- bound, vendorUnit, refundable, damaged }`: `noValue` and `hasLoot` as the client gave them,
--- nil for a secret, `bound` as given, `vendorUnit` what a merchant who buys this stack pays for
--- one (`BBB:VendorSellValue`; `noValue` says whether he does), `refundable` and `damaged` true,
--- false or nil where the client will not say.
function BBB:VendorSaleRead(bag, slot)
    bag, slot = tonumber(bag), tonumber(slot)
    if bag == nil or slot == nil then return nil, "validation_failed" end
    local api = BBB.Containers.readApi()
    if api == nil then return nil, "adapter_unsupported" end
    local loot = nil
    local function note(value) loot = value end
    local reader = { modern = api.modern, info = function(b, s)
        if api.modern then
            local info = api.info(b, s)
            if type(info) == "table" then loot = info.hasLoot end
            return info
        end
        return noteLoot(note, api.info(b, s))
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

-- A refused sale's record. The diff says it is a sale's, so the surface's sentence is
-- said in sale words (VendorRefusalText).
local function saleRefusal(prepared, reason, diff)
    local shaped = diff or diffFor(reason)
    shaped = { reason = shaped.reason, fields = shaped.fields or {}, sale = true,
        held = shaped.held, kept = shaped.kept, where = shaped.where }
    return ActionKit.commitRefusal(prepared, reason, shaped, "sold", saleLatched)
end

-- A sale the merchant window stopped: `where` is the state of it that did ("buyback",
-- "repair"), so the sentence names that one alone; nil where the window says nothing.
local function sessionRefusal(prepared, reason, where)
    local diff = diffFor(reason)
    diff.where = where
    return saleRefusal(prepared, reason, diff)
end

local function fieldOf(holder, key)
    return holder[key]
end

-- The final check's first two steps: the switches, the latch, combat, no vendor write in
-- flight but the stacks of this press of several, and an open visit with the history on
-- (the visit is what records the sale).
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

-- The merchant session (step 3) and nothing else taking the container use (step 4). A
-- hazard read that is absent or raises refuses. A refusal by the merchant window's own
-- Buyback tab or repair mode answers which, second.
local function saleSession()
    if not merchantOpen() then return "house_closed" end
    local okTab, tab = pcall(fieldOf, _G.MerchantFrame, "selectedTab")
    -- Blizzard's own frame field: a secret there is no tab at all.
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

    -- A frame this client never loaded passes; one it cannot ask refuses.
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

-- Step 5: the live slot against the record the press showed. Answers the reason and its
-- fields, or nil.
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

-- THE ONE FUNCTION IN THIS FILE THAT NAMES THE CONTAINER USE. Named `commit` because that
-- is the only frame the shipped movement guard admits a container symbol in; the call is
-- resolved here as a plain upvalue, never inside a closure or a loop. One call a stack:
-- whatever the dock's row sums, this sells the one slot the record names, after that
-- stack's whole final check. A press of several is this function once a stack, called by
-- `sellBatch` inside the one click; `batch` is that press's token.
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
    -- The slot the call names, taken before the verdict sees the record.
    local bag, slot, count = live.bag, live.slot, live.count

    if not callable(prepared.verdict) then return saleRefusal(prepared, "quote_unavailable") end
    local okVerdict, holds, verdictDiff = pcall(prepared.verdict, live)
    if not okVerdict then return saleRefusal(prepared, "revalidation_diff") end
    if holds ~= true then
        local fieldsMoved = type(verdictDiff) == "table" and type(verdictDiff.fields) == "table"
            and verdictDiff.fields or {}
        local said = type(verdictDiff) == "table" and verdictDiff.reason or nil
        return saleRefusal(prepared, "revalidation_diff", {
            reason = type(said) == "string" and said or "price_changed", fields = fieldsMoved })
    end

    local useCall, call
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.UseContainerItem) then
        useCall, call = ns.UseContainerItem, "C_Container.UseContainerItem"
    elseif callable(_G.UseContainerItem) then
        useCall, call = _G.UseContainerItem, "UseContainerItem"
    else
        return saleRefusal(prepared, "adapter_unsupported")
    end
    local token = ActionKit.armCall(self, prepared.taskUid, call)
    local called = guarded(useCall, bag, slot)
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

--- Bind a press to the sale: the surface owns the button's look and arming, this file
--- what its click does. `context.prepared` is the record the press showed, `{ taskUid =
--- "local:vendor_sell:<row id>", bag, slot, itemId, link, count, vendorUnit, verdict }`,
--- where `verdict(live)` answers true, or false and `{ reason, fields }` over the slot
--- the click just read. `context.onResult`, when present, is handed the click's answer.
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

--- How many stacks one press of several may sell: `BBB.VENDOR_BATCH_MAX` held to 1..12, and
--- to the client's own buyback page where it publishes a smaller one.
function BBB:VendorBatchCeiling()
    local most = math.floor(BBB.StoredBound(BBB.VENDOR_BATCH_MAX, BATCH_CEILING))
    most = math.max(1, math.min(BATCH_CEILING, most))
    local page = tonumber(BBB.PlainValue(rawget(_G, "BUYBACK_ITEMS_PER_PAGE")))
    if page ~= nil and page >= 1 and page < most then most = math.floor(page) end
    return most
end

-- Why a stack only stays while a press of several sells the others: no merchant takes it now, or
-- the game is still moving it.
local SALE_STAYS = { destination_rejects_item = true, slot_locked = true }

-- A press of several: `commit` once a stack, in the order the press listed them, inside the
-- one click. A stack that has changed stops the press before any sale; one that only cannot
-- sell stays in the bags and the others go. Once they are going, the first whose check refuses,
-- or that the game asks its own question about, ends it there. The list is never trimmed: the
-- count the press showed is the count, so a list past the ceiling is refused whole.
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
    -- The switches and the merchant first, then every stack read against what the press
    -- showed before the first sale: one that moved or is held stops the whole press in the
    -- one-stack sale's own words; one no merchant takes now, or the game still moves, stays.
    local gate = saleGate(self, list[1])
    if gate ~= nil then return saleRefusal(list[1], gate) end
    local where
    gate, where = saleSession()
    if gate ~= nil then return sessionRefusal(list[1], gate, where) end
    local going, stays = {}, nil
    for index, entry in ipairs(list) do
        local okRead, live, why = pcall(self.VendorSaleRead, self, entry.bag, entry.slot)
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
        -- No read past a stack's container use can raise, so a raise is before this stack's
        -- use: the press ends here with what it handed over.
        local okCommit, answer = pcall(commit, self, entry, token)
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
            local okRead, word = pcall(resolveSale, self, held)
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
    -- The stacks were handed over in `going`'s order, as far as `sold` says.
    local out = { ok = sold > 0, taskUid = list[1].taskUid, sold = sold, of = #list,
        call = call, handed = going, stopped = stopped or (stays and stays.stopped) or nil }
    if sold == 0 and stopped ~= nil then
        out.refusal = stopped.refusal or saleRefusal(list[stopped.index], "revalidation_diff").refusal
        out.guided = stopped.guided
    end
    return out
end

--- Bind a press of several: `context.batch` is the list of records the press showed, each
--- the shape `VendorSellBindCommit`'s `prepared` takes, in the order they sell. The click's
--- answer is `{ ok, sold, of, call, handed, stopped }`: `sold` stacks handed to the game of
--- the `of` named, `handed` their indexes in that order, and `stopped` `{ index, refusal,
--- guided, asking }` where a stack ended the press or, with none, the first that could not sell
--- and stayed; with nothing sold it also carries the first refusal as a one-stack press's does.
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

-- `heard` is the client event the read follows: a stack whose lock cycled is failed only on
-- a read after the bags settled (BAG_UPDATE_DELAYED), since nothing says the client empties
-- a sold slot before it announces the unlock; the merchant's red error (UI_ERROR_MESSAGE)
-- answers at once for a stack that never moved.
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
    elseif ended or held.asking or heard == "UI_ERROR_MESSAGE"
        or (held.sawLock and heard == "BAG_UPDATE_DELAYED") then
        word = "failed"
    else
        word = "pending"
    end
    if word ~= "pending" then dropFlight(held) end
    return word
end

--- What a pressed sale came to, by one live read of the slot `prepared` names: `confirmed`
--- (the stack left it), `failed` (it is unchanged and unlocked: on a read after the bags
--- settled once its lock cycled, after the merchant's red error, once the game's question
--- was answered, or at the window's end), `pending` (still locked, or none of those yet),
--- `asking` (the stack is on the cursor for the game's own question) or `unknown` (still
--- locked, or changed in place, at the window's end). `heard`, where given, is the client
--- event this read follows (`BAG_UPDATE_DELAYED` or `UI_ERROR_MESSAGE`). Keeps no timer:
--- the dock asks on its events. A record no sale of ours is in flight for is read as past
--- its window.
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

-- ── dryRun: the idle verdict, as a closed code ──────────────────────────────

--- The idle verdict for a task. Local reads only — no server request, no client
--- write, no commit — and it answers a member of `BBB.ACTION_DRY_RUN_CODES`, never a
--- number: a verdict carrying a figure would make an idle panel a price surface.
function BBB:VendorDryRun(family, task)
    local uid = type(task) == "table" and task.taskUid or task
    if type(uid) ~= "string" then return "no_task" end
    local row = self:VendorDescribe(family)
    if not row.available then return "unknown" end
    if family == "vendor_buy" and latched then return "blocked_protection" end
    if evidenceFull(self) then return "throttled" end
    if family == "vendor_buy" and not settleDone(self) then return "throttled" end

    local resolved, reason
    if family == "vendor_sell" then
        resolved, reason = sellResolve(self, uid)
    else
        resolved, reason = buyResolve(self, uid)
    end
    if resolved ~= nil then return "ready" end
    if reason == "house_closed" then return "panel_not_opened" end
    if reason == "insufficient_funds" then return "funds_short" end
    if reason == "cap_exceeded" then return "cap_reached" end
    if reason == "quote_unavailable" then return "listing_unknown" end
    if reason == "locally_ignored" then return "blocked_protection" end
    if reason == "plan_stale" or reason == "vendor_value_changed"
        or reason == "revalidation_diff" or reason == "item_absent"
        or reason == "qty_short" or reason == "variant_mismatch"
        or reason == "variant_unresolved" or reason == "slot_locked"
        or reason == "merchant_extended_cost" then
        return "revalidation_diff"
    end
    return "unknown"
end

-- ── The rendered words ──────────────────────────────────────────────────────
--
-- One-line functions because `Locales\enUS.lua` loads after this file; each keeps its
-- literal key beside its fallback, the shape `test_locales.lua`'s scanner reads.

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
    -- `family` is the arm that refused: the release's sentence only for the arm the
    -- website switched off, never for its sibling.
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
    throttled = function()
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

-- The sale's own sentences, where the shared ones above speak of a purchase, a task list
-- or the record's room. A reason not here is said by REFUSAL_TEXT.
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
    -- `diff.where` names the state of the merchant window that stopped the sale.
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

-- Only a sale is refused with these three, so their shared sentence is the sale's.
REFUSAL_TEXT.destination_unsupported = SALE_TEXT.destination_unsupported
REFUSAL_TEXT.cursor_stuck = SALE_TEXT.cursor_stuck
REFUSAL_TEXT.destination_rejects_item = SALE_TEXT.destination_rejects_item

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a row reading `qty_short` is a typo
--- shipped to a player, and one reading nothing is a typo caught in a test. `diff` is
--- the refusal's diff: a sale's (`diff.sale`, every refusal the sale's commit answers)
--- is said in sale words. `family` is the vendor arm that refused.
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

--- The sentence for a pressed sale's outcome that the visit line does not say: `failed`
--- and `unknown` (`BBB:VendorSaleOutcome`), or nil for any other word.
function BBB:VendorSaleOutcomeText(outcome)
    if outcome == "failed" then return SALE_TEXT.client_refused() end
    if outcome == "unknown" then
        return label("VENDOR_REFUSAL_SALE_UNKNOWN", "check your bags before pressing again.")
    end
    return nil
end

--- What to tell a player whose client refused the purchase, and one working the sell
--- checklist: the player performs the trade in Blizzard's own window. `count`, where
--- passed, is how many the buy task still wants, since a task sold in lots is several
--- purchases.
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
-- Registered lazily, on the first question asked of this family: the registry is
-- per-session and `RegisterActionAdapter` asserts a nil slot. Two entries: `vendor_sell`'s
-- commit is the sale's own `commit`, so a registry arm reaches every one of its checks,
-- and `vendor_buy`'s commit is the only purchase call this domain makes.
local registered = { vendor_sell = false, vendor_buy = false }

--- Register both vendor families with `Actions.lua` if they are not already there.
--- Idempotent and never raises. Published so `/bbb verify` and the surface can ask
--- for either row without performing anything.
function BBB:VendorEnsureAdapter()
    if not callable(self.RegisterActionAdapter) then return false end
    -- The family's own third vote, under the registry's master and per-family
    -- switches: the logistics surface's kill switch also takes both arms down,
    -- because a switched-off surface must not leave a live commit behind.
    local enabled = function() return BBB.LOGISTICS_ENABLED ~= false end
    local sell = ActionKit.ensureFamily(self, "vendor_sell", function()
        return {
            family = "vendor_sell",
            enabled = enabled,
            describe = function() return BBB:VendorDescribe("vendor_sell") end,
            dryRun = function(task) return BBB:VendorDryRun("vendor_sell", task) end,
            prepare = function(request) return BBB:VendorSellPrepare(request) end,
            -- The sale is an ordinary call from our own OnClick, so the arm is
            -- bookkeeping the registry owns and this has nothing of its own to configure.
            arm = function() return true end,
            commit = function(prepared) return commit(BBB, prepared) end,
            observe = function(prepared) return BBB:VendorSellObserve(prepared) end,
        }
    end, registered)
    local buy = ActionKit.ensureFamily(self, "vendor_buy", function()
        return {
            family = "vendor_buy",
            enabled = enabled,
            describe = function() return BBB:VendorDescribe("vendor_buy") end,
            dryRun = function(task) return BBB:VendorDryRun("vendor_buy", task) end,
            prepare = function(request) return BBB:VendorBuyPrepare(request) end,
            -- The purchase is an ordinary call from our own OnClick, so the arm is
            -- bookkeeping the registry owns and this answers that it has nothing of its
            -- own to configure.
            arm = function() return true end,
            commit = function(prepared) return BBB:VendorBuyCommit(prepared) end,
            observe = function(prepared) return BBB:VendorBuyObserve(prepared) end,
        }
    end, registered)
    return sell and buy
end
