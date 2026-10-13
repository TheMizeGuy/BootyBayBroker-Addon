-- VendorAdapter.lua — the vendor family's two arms: a sell CHECKLIST the player
-- executes, and one player-confirmed purchase.
--
-- WHAT THIS FILE IS. `Logistics.lua` reads the plan's `vendor` tasks and renders
-- them; this file is what turns ONE of those rows into either a checked-off sale
-- the player performed in Blizzard's own window, or ONE merchant purchase. It
-- registers the two `vendor` entries of `Actions.lua`'s adapter registry and
-- answers the fields that contract declares. It builds no frame a player sees,
-- owns no section and renders nothing: the surface asks, this answers.
--
-- ── THE ADDON NEVER SELLS, AND THAT IS THE DESIGN ───────────────────────────
--
-- The capability matrix states it outright: addons cannot sell an item to a
-- vendor, because the container call that performs a sale is reserved to secure
-- code and refuses from any addon's own click. So the sell lane is a CHECKLIST —
-- identification, valuation, ordering, progress and safety — and the player makes
-- the sale in Blizzard's window. There is no `commit` on the sell entry at all,
-- which is the registry's own way of saying "this family prepares a list and
-- performs nothing": a `Sell next` button behind a no-op commit would be exactly
-- the misleading affordance the confirmation doctrine exists to prevent, so the
-- sell row's control is a non-action verb ("mark sold") and this file only
-- OBSERVES what the player did.
--
-- Four client calls could each turn this file into one that sells or re-buys, and
-- none of them is named anywhere in it: the container-use call (the sale itself,
-- and the destroy family's alone), the merchant-cursor call (the other documented
-- sell path), the bulk grey-item sale (unscopeable — it sells everything grey,
-- which is never the set the plan selected) and the buy-back call (buying back is
-- a purchase; this file shows the slot and the player clicks Blizzard's button).
-- LOG-18's source guard greps for those four names, and it must match them as
-- IDENTIFIERS with word boundaries rather than as bare substrings: two READ calls
-- this file legitimately makes — `GetNumBuybackItems` and `GetBuybackItemInfo` —
-- carry the fourth name inside their own longer identifier, and a substring grep
-- would flag the reads that PROVE the sale rather than the call that performs one.
--
-- ── THE BUY ARM IS ONE CALL, RE-DERIVED AND RE-PRICED INSIDE THE CLICK ───────
--
-- `BuyMerchantItem` is the one money-moving call in this domain, and it is named
-- exactly once, inside `commit`, in this file that registers an `OnClick`. Merchant
-- indices are POSITIONAL: a merchant whose list moved between the arm and the click
-- would sell a different item at the same index, so the index is re-derived from
-- the item's own identity every time and never carried across the click. The unit
-- price AND the resulting total are both re-read and compared against the task's
-- own attributed leaves; any difference stops with the diff. The spend fence is
-- `maxUnitCopper × qty`, computed here — the wire's `vendor` object carries no
-- total cap, and a fence that named a field the wire does not have would be no
-- fence at all. And a quantity is ALWAYS passed: from 4.1 onward, omitting it buys
-- a whole stack, so a task asking for five would buy five stacks.
--
-- ── WHAT THIS FILE DELIBERATELY DOES NOT DO ─────────────────────────────────
--
-- No protection revalidation. A protection ("never vendor this item") is a
-- COMPILE-TIME exclusion carried as the task's absence: nothing delivers one to
-- the client, no wire object has a field for one, and no reason code names one, so
-- a client-side check against a protection could only ever be a check against
-- nothing. What the player gets in game instead is their own skip list, read
-- through `BBB:LogisticsIgnored` and refused as `locally_ignored`.
--
-- No list-wide total, no per-row money and no sorting by value. A searchable,
-- value-sorted list of attributed prices is an item-addressable price view however
-- each cell is attributed, which is what the execution-surface fence forbids; the
-- rows this file hands the surface carry identity, quantity and state, and the
-- money belongs to the row the player selected.
--
-- CLIENT SURFACE: the container read pair, the merchant reads (both the legacy
-- positional getters and the modern namespace), the buy-back reads, the item's own
-- value, the junk counters, `GetMoney` and `InCombatLockdown`, and whether the bank,
-- guild bank, mailbox or trade window is shown (a guided purchase's context) — every
-- one feature-detected at CALL time and every call `pcall`ed, because this file runs
-- from a click handler the client does not wrap. Nothing here branches on the
-- flavor: a call this client does not publish is refused by callability.

local ADDON_NAME, BBB = ...

local label = BBB.LocaleLabel

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Each is `X or default` so a test can pin it and so a build that loads this file
-- twice keeps the first value (Constants.lua's stored-number rule).

-- How many container slots one bag walk may read. Five bags of 36 is well inside
-- it; the ceiling exists so a poisoned slot-count global is a refused walk rather
-- than a frozen client, which is the hazard `Containers.lua`'s bounds block states.
BBB.VENDOR_MAX_SLOTS_SCANNED = BBB.VENDOR_MAX_SLOTS_SCANNED or 4096

-- How many merchant rows one index re-derivation may read. A merchant page is ten
-- rows and the largest vendors run to a few hundred; the bound is what keeps a
-- poisoned count from walking forever inside a click handler.
BBB.VENDOR_MAX_MERCHANT_ROWS = BBB.VENDOR_MAX_MERCHANT_ROWS or 512

-- How many buy-back slots the undo window may show. The client keeps twelve; the
-- constant is read rather than assumed so a client that keeps fewer simply shows
-- fewer.
BBB.VENDOR_BUYBACK_WINDOW = BBB.VENDOR_BUYBACK_WINDOW or 12

-- How many vendor rows one list build may answer. The plan's own ceiling is 200
-- action tasks, so this is that number rather than one of its own.
BBB.VENDOR_MAX_ROWS = BBB.VENDOR_MAX_ROWS or 200

-- How long a purchase's observation window may stand before this file stops waiting
-- for a client that never reported. Long enough for a slow realm, short enough that
-- a player whose client went quiet is not left holding a dead button.
BBB.VENDOR_SETTLE_SECONDS = BBB.VENDOR_SETTLE_SECONDS or 10

-- How long a guided hand-off's reading of the bags stands without being renewed
-- (`BBB:VendorBuyGuidedArm`). The surface renews it on every paint where nothing has
-- moved, so this bounds the time a reading can go unlooked-at, not how long a player
-- may browse a merchant. Past it the reading counts nothing, and the next paint takes
-- a fresh one.
BBB.VENDOR_GUIDED_SECONDS = BBB.VENDOR_GUIDED_SECONDS or 600

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Published as ARRAYS because the surfaces iterate them, which is the rule every
-- other vocabulary in this program follows: a membership table alone gives a
-- readout nothing to walk. Every member is also a member of the wire's own
-- `task_blocked` set, and `test_vendor_adapter.lua` asserts that in one direction —
-- a word this file could answer but no receipt could carry renders as nothing.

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

-- The two registry entries this file owns. Published as an array because the
-- surface and `/bbb verify` walk it; the split is the registry's (`Actions.lua`
-- declares both) and this file only fills the slots.
BBB.VENDOR_FAMILIES = { "vendor_sell", "vendor_buy" }

-- The plan-choke word to ours. The choke answers in the wire's `task_blocked`
-- vocabulary and this is where the two meet: a reason naming a fact this surface
-- has a sentence for keeps its meaning, and everything else becomes
-- `adapter_unsupported` rather than travelling as a token nothing renders.
local CHOKE_REFUSALS = {
    plan_stale = "plan_stale",
    schema_unsupported = "schema_unsupported",
    validation_failed = "validation_failed",
    adapter_disabled = "adapter_disabled",
    adapter_unsupported = "adapter_unsupported",
    wrong_realm = "wrong_realm",
    wrong_character = "wrong_character",
    house_closed = "house_closed",
    in_combat = "in_combat",
    client_refused = "client_refused",
    wrong_generation = "adapter_unsupported",
}

-- Our refusal to spec 01's closed diff vocabulary, which is what the diff panel
-- renders. Two consumers, two vocabularies, one table — and a code with no diff
-- meaning maps to nothing rather than to a near miss.
local DIFF_OF_REFUSAL = {
    item_absent = "item_changed",
    variant_mismatch = "item_changed",
    variant_unresolved = "item_changed",
    qty_short = "qty_changed",
    slot_locked = "revalidation_raised",
    vendor_value_changed = "price_changed",
    quote_unavailable = "revalidation_raised",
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
    -- Unreachable today: every call site passes a literal from the set. It exists
    -- for the edit that adds a refusal and forgets the vocabulary, because a token
    -- no surface can map renders as nothing — the player is told the click did not
    -- happen without being told why.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local function field(key, was, now, kind)
    return { key = key, was = was, now = now, kind = kind or "text" }
end

-- The diff a stopped confirmation carries, in spec 01's closed shape. `fields` is
-- what the panel lists; a refusal with no field-level story still names its reason.
local function diffFor(reason, fields)
    return { reason = DIFF_OF_REFUSAL[reason] or "revalidation_raised", fields = fields or {} }
end

local function positive(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 then return nil end
    return math.floor(n)
end

-- Whether a protected call is legal right now. An ABSENT predicate reads as IN
-- COMBAT, which is the fail-closed half: guessing "out of combat" would run a call
-- the client refuses, mid-fight, with nothing to say so. `Actions.lua` reads the
-- same absence the same way.
local function inCombat()
    local f = _G.InCombatLockdown
    if not callable(f) then return true end
    local ok, value = pcall(f)
    if not ok then return true end
    return value and true or false
end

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
-- is what `describe` reports.

local function containerApi()
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.GetContainerNumSlots)
        and callable(ns.GetContainerItemInfo) then
        return { slots = ns.GetContainerNumSlots, info = ns.GetContainerItemInfo,
                 struct = true }
    end
    if callable(_G.GetContainerNumSlots) and callable(_G.GetContainerItemInfo) then
        return { slots = _G.GetContainerNumSlots, info = _G.GetContainerItemInfo,
                 struct = false }
    end
    return nil
end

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
        -- `MerchantItemInfo`'s OWN field names (MerchantFrameDocumentation.lua, live
        -- and forever), which are not the tuple's: the lot size is `stackCount` and
        -- the currency flag `hasExtendedCost` — exactly what Blizzard's own
        -- MerchantFrame.lua reads. Read under the tuple's names both were always
        -- absent, so a lot of five was priced as a lot of one and a gold-plus-currency
        -- row passed as gold only.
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

local function slotCount(api, bag)
    local ok, n = guarded(api.slots, bag)
    if not ok then return 0 end
    n = tonumber(n)
    if not n or n ~= n or n < 0 or n > BBB.VENDOR_MAX_SLOTS_SCANNED then return 0 end
    return math.floor(n)
end

-- One slot, normalized across the two generations. `nil` for an empty slot, which
-- is the client's own answer.
--
-- The variant key is `Containers.lua`'s parser and nothing else: the two shipped
-- inventory readers are variant-BLIND because they count stacks, and a base id is
-- the right key for counting — but anything that names a SPECIFIC stack needs the
-- variant, and there a guessed one is not a smaller answer, it is a wrong one.
local function readSlot(api, bag, slot)
    local count, locked, link
    if api.struct then
        local ok, info = pcall(api.info, bag, slot)
        if not ok or type(info) ~= "table" then return nil end
        count, locked, link = info.stackCount, info.isLocked, info.hyperlink
    else
        local ok, texture, itemCount, isLocked, _, _, _, hyperlink =
            pcall(api.info, bag, slot)
        if not ok or texture == nil then return nil end
        count, locked, link = itemCount, isLocked, hyperlink
    end
    local id, variant, representable = BBB.Containers.ParseItemLink(link)
    local key = nil
    if id ~= nil and representable then
        key = variant and ("i:" .. id .. ":" .. variant) or ("i:" .. id)
    end
    return {
        bag = bag,
        slot = slot,
        count = math.max(0, math.floor(tonumber(count) or 0)),
        locked = locked and true or false,
        key = key,
        readable = id ~= nil and representable,
        id = id,
    }
end

-- The bags this character carries. Derived HERE from `Containers.lua`'s own bounds
-- rather than borrowed from `Locations.lua`, for a coverage reason rather than a
-- design one: a capture on that file's locals would be nil on a build whose
-- `Locations.lua` did not load while this adapter did.
local function carriedContainers()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, count do bags[#bags + 1] = i end
    if containers.hasReagentBag() then
        -- THE TYPE at both depths. `Enum` is an ordinary global any addon in the
        -- chain can assign, and `_G.Enum and _G.Enum.BagIndex` reaches the index for
        -- every truthy value it can hold — where it raises, out of the walk every
        -- refusal on this adapter is derived from. Containers.lua's bankWalk states
        -- the same rule; the fallback below is what an absent enum already took.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and containers.containerIndex(bagIndex.ReagentBag)
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

-- ONE WALK OF THE BAGS, and every reader answers out of it. A list build asks about
-- up to 200 rows and a bag walk is ~40 container reads: resolving each row with its
-- own walk would be 8,000 reads per paint, on the path a section repaints whenever a
-- plan lands. The index is built once per question instead, which is the same shape
-- the shipping shopping surface had to be repaired into under the 200-task gate.
--
-- Two maps, because the refusals need two different questions answered:
--   byKey  the variant-strict key the plan named -> its largest stack and its total
--   byId   the base item id -> the first readable stack of ANOTHER variant, and the
--          first stack whose link this build's parser could not name
local function bagIndex(api, containers)
    local byKey, byId = {}, {}
    for _, bag in ipairs(containers) do
        local slots = slotCount(api, bag)
        for slot = 1, slots do
            local record = readSlot(api, bag, slot)
            if record then
                if record.key ~= nil then
                    local held = byKey[record.key]
                    if held == nil then
                        byKey[record.key] = { largest = record, total = record.count }
                    else
                        held.total = held.total + record.count
                        if record.count > held.largest.count then held.largest = record end
                    end
                end
                if record.id ~= nil then
                    local held = byId[record.id]
                    if held == nil then
                        held = {}
                        byId[record.id] = held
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

-- The best bag slot for `key`: the largest matching stack, the one the row points the
-- player at. The row wants `qty` sold in all and the player sells stack by stack in
-- Blizzard's window, so it is covered by everything the bags carry of the key and
-- short only when all of it together falls under `qty` — and the refusal says so
-- rather than pointing at a stack that cannot finish the task.
--
-- The two miss reports are separate on purpose: a link this build's parser cannot
-- name is a different refusal from an absent item, and telling a player their cloth
-- is gone while it sits in front of them is the worse of the two.
local function anchorFrom(index, key, qty)
    local held = index.byKey[key]
    local seen = held and held.largest or nil
    local best = (seen ~= nil and held.total >= qty) and seen or nil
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
-- The eleventh return of the client's item getter is what a vendor PAYS, and no
-- merchant call exposes it: the merchant reads price what it SELLS for. So the
-- sell arm's live figure comes from the item data or not at all, and "not at all"
-- is a refusal rather than a zero — an unpriced row rendered as "worth nothing"
-- is the one number a checklist must never invent.

local function itemGetter()
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.GetItemInfo) then return ns.GetItemInfo end
    if callable(_G.GetItemInfo) then return _G.GetItemInfo end
    return nil
end

-- What a vendor pays for one of `itemKey` on this client, and the item's name.
-- nil where the client has not cached the item yet — the honest answer, and the
-- one that makes the row wait rather than sell at a guess. Answers the unit price
-- in copper and the item's name together, or neither.
function BBB:VendorItemValue(itemKey)
    local getter = itemGetter()
    local id = itemIdOf(itemKey)
    if getter == nil or id == nil then return nil, nil end
    local ok, name, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getter, id)
    if not ok then return nil, nil end
    local copper = positive(sellPrice)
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

local function planState(self)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    if state.status ~= "active" then return nil end
    return state
end

-- The task's validated `action` block, through the plan choke and nowhere else.
-- `BBB:WorkflowActionTask` is the only reachable route to one, and the block it
-- answers is a fresh per-call copy that has already passed every eligibility gate.
-- The family it routes to is the block's own `direction`, so a sell arm asked about
-- a buy task refuses rather than valuing the wrong side of the trade.
local function actionFor(self, taskUid, wanted)
    if not callable(self.WorkflowActionTask) then return nil, "adapter_unsupported" end
    local ok, action, reason, family = pcall(self.WorkflowActionTask, self, taskUid)
    if not ok then return nil, "client_refused" end
    if action == nil then
        return nil, CHOKE_REFUSALS[reason] or "adapter_unsupported"
    end
    if family ~= wanted then return nil, "validation_failed" end
    return action, nil, family
end

-- The player's own "skip always" list, read through a feature-detected accessor so
-- the story that lands `/bbb logistics ignored` changes nothing here.
local function locallyIgnored(self, action)
    if not callable(self.LogisticsIgnored) then return false end
    local ok, ignored = pcall(self.LogisticsIgnored, self, action.itemKey)
    return ok and ignored == true
end

-- The task record itself, for its revision and its plan-side progress.
local function taskRecord(self, uid)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" and task.taskUid == uid then return task end
    end
    return nil
end

-- ── What a task has already bought or sold, kept across a reload ────────────
--
-- A merchant caps one purchase (`GetMerchantItemMaxStack`), so a task bigger than
-- that cap is several presses, one lot each. A press that re-read the WHOLE quantity
-- every time bought a lot, recorded it as the task's completion, and bought another
-- on the next press: a task for four bought six over three presses. So the buy arm
-- counts what the task has bought, buys at most what it still wants, and completes it
-- once, when the count reaches the task's own quantity.
--
-- The sell arm counts the same way. The site sends a sell task's WHOLE surplus as
-- one quantity, never split by stack, so a surplus of 40 over two stacks of 20 is
-- sold a stack at a time in Blizzard's window, each "mark sold" books what left the
-- bags, and the task completes once, when the sales reach its quantity.
--
-- PERSISTED, which closes the reload hole `CraftAdapter.lua` and `AHBuy.lua` close
-- the same way: a /reload flushes the receipts, but the plan resident after it is the
-- SAME plan (the helper publishes a new one only after reading that flush), so a count
-- held in a file-local table died with the reload and a finished task read as
-- untouched. What counts is the larger of the plan's own `progress.qty` (what the
-- server has receipts for) and this record (what the plan cannot know yet).
--
-- The PER-CHARACTER file, because the purchase is this character's and the
-- account-wide file is already past its constant budget (`CraftAdapter.lua` says the
-- same). One store per arm (`BOUGHT`, `SOLD`), one entry per task, reset by a new
-- revision, and bounded by the resident plan: an entry whose task the plan no longer
-- carries is dropped on the next write.
local PROGRESS_SV_GLOBAL = "BootyBayBrokerCharDB"
local BOUGHT, SOLD = "vendorBuyProgress", "vendorSellProgress"

local function progressStore(create, arm)
    local db = rawget(_G, PROGRESS_SV_GLOBAL)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[PROGRESS_SV_GLOBAL] = db
    end
    local store = db[arm]
    if type(store) ~= "table" then
        if not create then return nil end
        store = {}
        db[arm] = store
    end
    return store
end

-- What counts against a task: this character's own record under `revision`, or the
-- plan's own count where that is larger.
local function doneSoFar(arm, uid, revision, record)
    local done = 0
    local store = progressStore(false, arm)
    local entry = store and store[uid] or nil
    if type(entry) == "table" and entry.revision == revision then
        done = positive(entry.qty) or 0
    end
    local progress = type(record) == "table" and record.progress or nil
    local planned = type(progress) == "table" and positive(progress.qty) or 0
    if planned > done then done = planned end
    return done
end

-- Book `qty` more against a task and answer its new running total. The total starts
-- from what already counts (the plan's figure included), so a character whose own
-- record is empty does not re-buy what the plan already says was bought.
local function recordDone(self, arm, uid, revision, qty)
    local record = taskRecord(self, uid)
    local total = doneSoFar(arm, uid, revision, record) + qty
    local store = progressStore(true, arm)
    if store == nil then return total end
    store[uid] = { revision = revision, qty = total }
    local live = {}
    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            for i = 1, #tasks do
                local task = tasks[i]
                if type(task) == "table" and type(task.taskUid) == "string" then
                    live[task.taskUid] = true
                end
            end
        end
    end
    for key in pairs(store) do
        if key ~= uid and not live[key] then store[key] = nil end
    end
    return total
end

-- ── Attributed money ────────────────────────────────────────────────────────
--
-- A money leaf is `{copper, source}` or `{reason}`, and a leaf whose `source` does
-- not resolve to a legend entry with a name and an `asOf` BLOCKS its task and
-- renders nothing (spec 02's binding rule). So this returns three answers, not two:
-- the figure, "the plan says there is none" (an absence arm, which is legal), and
-- "the plan says there is one and its provenance is broken" — the last of which is
-- a refusal, because a cap with no source behind it is not a cap.

local function legendEntry(action, leaf)
    if type(leaf) ~= "table" or type(leaf.source) ~= "number" then return nil end
    local srcs = type(action) == "table" and action.srcs or nil
    if type(srcs) ~= "table" then return nil end
    local entry = srcs[leaf.source + 1]
    if type(entry) ~= "table" then return nil end
    if type(entry.name) ~= "string" or entry.name == "" then return nil end
    if type(entry.asOf) ~= "number" then return nil end
    return entry
end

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

local function receipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

local function blockedReceipt(self, prepared, reason)
    local state = planState(self)
    if state == nil or prepared == nil then return false end
    return receipt(self, "task_blocked", {
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        reasonCode = reason,
    })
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

-- One ledger row. A money fact that is both a receipt and ledger evidence is
-- recorded on BOTH lanes independently, and neither is gated on the other: a device
-- with `tasks` granted and `ledger` revoked still completes the task, and a device
-- with `ledger` granted still books the money. The basis is `bag_diff` on both
-- vendor kinds and this file has no other to offer: neither arm gets a client event
-- naming what moved, so the containers ARE the evidence.
local function ledgerRow(self, kind, row)
    if not callable(self.RecordLedgerObservation) then return false end
    local ok, stored = pcall(self.RecordLedgerObservation, self, kind, {
        basis = "bag_diff",
        itemId = row.itemId,
        itemName = row.itemName,
        qty = row.qty,
        unitCopper = row.unitCopper,
        totalCopper = row.totalCopper,
    })
    return ok and stored == true
end

-- ── The purchase's observation window ───────────────────────────────────────
--
-- A purchase publishes no per-call result: the client answers through the BAGS, and
-- a bag diff read in the same frame as the call reads PRE-purchase state. So the
-- window stands open until the client has reported a bag change (or long enough
-- that a client which never reports is not holding the button hostage), and until
-- then the honest answer is `unknown` rather than `failed` — collapsing the two
-- would mint a false negative on the one lane where the gold has already moved.
--
-- ARMED ONLY WHILE A PURCHASE IS OUTSTANDING, on a PRIVATE UNNAMED frame: `Bags.lua`
-- and the location sweep already consume `BAG_UPDATE_DELAYED` through the shared
-- fan-out, and AceEvent binds ONE callback per (addon, event), so a fan-out
-- registration here would silently replace whichever module registered first.
--
-- THE HANDLER SETS A FLAG AND DOES NOTHING ELSE. It performs no call, arms nothing
-- and never reaches `commit`: the next purchase is the player's decision, and an
-- event that advanced a queue would be the timer-driven action the confirmation
-- doctrine forbids.
local pending = nil
local settleFrame = nil
local settleArmed = false

local function armSettle(self, prepared)
    pending = { taskUid = prepared.taskUid, at = nil, reported = false }
    if callable(self.ServerNow) then
        local ok, now = pcall(self.ServerNow, self)
        if ok and type(now) == "number" then pending.at = now end
    end
    if settleFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function()
            if pending ~= nil then pending.reported = true end
        end)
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

-- Read-time expiry, exactly as the plan window and the arm window are read. A
-- clockless client has no expiry at all, which is the direction that cannot report
-- a purchase as failed before the client has answered.
local function settleDone(self)
    if pending == nil then return true end
    if pending.reported then return true end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_SETTLE_SECONDS, 10)))
    if callable(self.ServerNow) and pending.at ~= nil then
        local ok, now = pcall(self.ServerNow, self)
        if ok and type(now) == "number" and now - pending.at >= ceiling then
            pending.timedOut = true
            return true
        end
    end
    return false
end

--- The purchase still in flight, or nil. A read, and the only route a surface has to
--- the outstanding attempt's own facts.
function BBB:VendorBuyPending()
    if pending == nil then return nil end
    return {
        taskUid = pending.taskUid,
        reported = pending.reported and true or false,
        timedOut = pending.timedOut and true or false,
    }
end

-- ── The session latch (the buy arm's) ───────────────────────────────────────
--
-- A client that refused this family's purchase once refuses it again, and a lane
-- that re-attempted would spend the player's clicks proving it. Per SESSION and per
-- client; the registry persists the matching mechanism degrade so the surface offers
-- guided manual rather than a button that does nothing. The SELL arm has no latch
-- because it has no call to be refused.
local latched = false

--- Whether this client has refused the vendor purchase in this session.
function BBB:VendorLatched()
    return latched
end

--- Clear the latch. The "try the button again" affordance, and nothing else.
function BBB:VendorClearLatch()
    latched = false
    return true
end

local function latch(self, reason)
    latched = true
    if callable(self.DegradeActionMechanism) then
        pcall(self.DegradeActionMechanism, self, "vendor_buy", reason)
    end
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
        -- The sell arm needs the bags (to find the stack), the item value (to judge
        -- it) and nothing else: the sale itself is the player's, so no write call
        -- can be missing from this client.
        if containerApi() == nil or itemGetter() == nil then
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

-- ── The sell arm ────────────────────────────────────────────────────────────

-- The sell revalidation, in ONE function, called by `VendorSellRows` to state a
-- row's verdict and by `VendorSellPrepare` to build the confirmation. Two
-- implementations of "the same checks" is how a checklist comes to tick a row it
-- never actually validated.
--
-- `index` is an optional prebuilt bag walk: the list build hands its own in so a
-- 200-row paint costs ONE walk, and a single-row caller passes nothing and gets a
-- fresh one. Same checks either way — the argument moves where the walk happens,
-- never what it decides.
local function sellResolve(self, uid, index)
    local action, reason = actionFor(self, uid, "vendor_sell")
    if action == nil then return refuse(reason, diffFor(reason)) end
    if locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end

    local api = containerApi()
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
    local containers = carriedContainers()
    index = index or bagIndex(api, containers)
    local source, seen, unreadable, variant = anchorFrom(index, action.itemKey, remaining)
    if source == nil then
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
        return refuse("qty_short", diffFor("qty_short", {
            field("qty", remaining, carriedFrom(index, action.itemKey), "qty"),
        }))
    end
    -- A locked slot is a stack the server has not finished answering for, and a
    -- checklist that ticked it would be crediting a sale mid-flight.
    if source.locked then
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

    local live, itemName = self:VendorItemValue(action.itemKey)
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

-- The sale this row named, as the slots the window GAINED since the reading record it,
-- or nil. BY IDENTITY ONLY: where the client answers with an item id (Retail's own
-- getter) that id decides, and where it does not, the name does. There is no positional
-- fallback. It used to take the newest slot whatever it held, so a grey item sold
-- beside a task whose stack left the bags some other way booked the task's item at the
-- grey's price; a slot that names no sale of this item prices nothing, and the
-- observation falls back to the item's own value exactly as it does on a client with no
-- buy-back read at all.
--
-- EVERY gained slot that names the item counts, not only the newest. A surplus spans
-- stacks and one Mark as sold may follow several sales, one slot each, so the newest
-- slot alone booked two stacks' worth of Linen at one stack's price. The gained slots
-- are the top `held - heldBefore`, where Blizzard's own merchant frame reads the newest
-- sale; the answer is `{ index, price, quantity }`, the index the newest match's and the
-- price nil when any matched slot will not say what the vendor paid.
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

--- The buy-back window as the player can still undo it: the client's own slots,
--- bounded. A READ, and the reason this file never re-buys anything — the row names
--- the slot and the player clicks Blizzard's own control.
function BBB:VendorBuybackSlots()
    local held = buybackCount()
    if held == nil or held == 0 then return {} end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_BUYBACK_WINDOW, 12)))
    local out = {}
    for index = 1, math.min(held, ceiling) do
        local row = buybackRow(index)
        if row ~= nil then out[#out + 1] = row end
    end
    return out
end

-- Whether the plan's own sell selection is exactly this client's junk set. Where it
-- is, the surface says so and points at Blizzard's own bulk control — the one place
-- this addon is slower than the incumbent and the honest way to close the gap. Both
-- reads are read-only, and an absent pair simply means the affordance is not offered.
--
-- `rowCount` is the list build's own count, so a surface that already painted its
-- rows does not pay for a second walk to ask this question. The answer is
-- `{ matches, junkCount, enabled, rows }`, or nil where there is nothing to say.
function BBB:VendorJunkSet(rowCount)
    local ns = _G.C_MerchantFrame
    if type(ns) ~= "table" or not callable(ns.GetNumJunkItems)
        or not callable(ns.IsSellAllJunkEnabled) then
        return nil
    end
    local okCount, junk = guarded(ns.GetNumJunkItems)
    local okEnabled, enabled = guarded(ns.IsSellAllJunkEnabled)
    if not okCount or not okEnabled then return nil end
    local count = positive(junk) or 0
    local rows = positive(rowCount)
    if rows == nil then rows = #self:VendorSellRows() end
    return {
        junkCount = count,
        enabled = enabled and true or false,
        rows = rows,
        matches = enabled == true and count > 0 and count == rows,
    }
end

--- The sell checklist, ordered by item NAME rather than by value.
---
--- Value-descending would make this a ranked price list, which is the one shape the
--- execution-surface fence forbids however each figure is attributed; a name sort is
--- what a player scans a merchant window with anyway. Each row carries identity,
--- quantity and its own verdict — and NO money key at all, because a queued row
--- cannot render a figure it was never handed.
function BBB:VendorSellRows()
    self:VendorEnsureAdapter()
    local rows = {}
    if planState(self) == nil then return rows end
    if not callable(self.WorkflowTasks) then return rows end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return rows end

    local budget = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_MAX_ROWS, 200)))
    -- ONE bag walk for the whole paint, handed to every row's verdict. A walk per
    -- row is the O(n x slots) shape a 200-task plan turns into 8,000 container reads
    -- on the login paint.
    local api = containerApi()
    local walk = api and bagIndex(api, carriedContainers()) or nil
    for index = 1, #tasks do
        if #rows >= budget then break end
        local task = tasks[index]
        if type(task) == "table" and task.kind == "vendor"
            and type(task.taskUid) == "string" then
            local action, reason = actionFor(self, task.taskUid, "vendor_sell")
            if action ~= nil then
                local resolved, why = sellResolve(self, task.taskUid, walk)
                local _, name = self:VendorItemValue(action.itemKey)
                rows[#rows + 1] = {
                    taskUid = task.taskUid,
                    revision = task.revision,
                    itemKey = action.itemKey,
                    itemName = name,
                    qty = action.qty,
                    reason = action.reason,
                    state = resolved and "ready" or "blocked",
                    blocked = resolved == nil and why or nil,
                    bag = resolved and resolved.source.bag or nil,
                    slot = resolved and resolved.source.slot or nil,
                }
            elseif reason ~= "validation_failed" then
                -- A vendor task the choke refused for a reason that is about THIS
                -- client (a shut merchant, a stale plan) is still this section's
                -- row: a refusal never hides the task. A `validation_failed` here is
                -- the buy arm's task seen from the sell arm, and that one belongs to
                -- the other list rather than to this one.
                rows[#rows + 1] = {
                    taskUid = task.taskUid,
                    revision = task.revision,
                    state = "blocked",
                    blocked = reason,
                }
            end
        end
    end
    table.sort(rows, function(a, b)
        local an, bn = a.itemName or a.itemKey or "", b.itemName or b.itemKey or ""
        if an ~= bn then return an < bn end
        return (a.taskUid or "") < (b.taskUid or "")
    end)
    return rows
end

-- Everything a "mark sold" tick needs, and nothing it does not.
--
-- Reads only. Nothing here writes to the store, emits a receipt or touches a
-- client call: the SALE is the player's, performed in Blizzard's own window, and
-- this is the reading taken immediately before it so the observation afterwards has
-- something to diff against.
--
-- The answer is the prepared record, or the refusal — a member of
-- `BBB.VENDOR_REFUSALS` — and, where an input moved, the diff in spec 01's closed
-- shape.
function BBB:VendorSellPrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:VendorDescribe("vendor_sell")
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat() then return refuse("in_combat", diffFor("in_combat")) end
    -- The evidence queue, asked BEFORE the player is told to sell: a sale whose
    -- record cannot be kept is one the site will never learn about, and a checklist
    -- that ticked it anyway would be losing the money evidence silently.
    if evidenceFull(self) then return refuse("throttled", diffFor("throttled")) end

    local resolved, reason, diff = sellResolve(self, uid)
    if resolved == nil then return nil, reason, diff end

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

    return {
        taskUid = uid,
        family = "vendor_sell",
        taskRevision = task and task.revision or nil,
        planSequence = state and state.planSequence or nil,
        deviceRef = state and state.deviceRef or nil,
        itemKey = resolved.itemKey,
        itemId = resolved.itemId,
        itemName = resolved.itemName,
        -- The task's own quantity, what it had sold before this reading, and what it
        -- still wanted then (the progress block above).
        qty = resolved.qty,
        done = resolved.done,
        remaining = resolved.remaining,
        source = { bag = resolved.source.bag, slot = resolved.source.slot,
                   count = resolved.source.count },
        expectedUnitCopper = resolved.expectedUnitCopper,
        thresholdCopper = resolved.thresholdCopper,
        liveUnitCopper = resolved.liveUnitCopper,
        before = {
            carried = carriedFrom(resolved.index, resolved.itemKey),
            buyback = buybackCount(),
        },
    }
end

-- What the client actually did with the stack this row named, by BAG DIFF plus the
-- buy-back appearance. No client write, no state change, and `unknown` is the
-- honest answer while nothing has moved — it is not failure. The outcome is a
-- member of `BBB.VENDOR_OUTCOMES`, with the detail
-- `{ sold, proceeds, unitCopper, buybackIndex }` beside it.
function BBB:VendorSellObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = containerApi()
    if api == nil then return "unknown" end
    local containers = carriedContainers()
    local now = carriedCount(api, containers, prepared.itemKey)
    local before = (prepared.before and prepared.before.carried) or 0
    local sold = before - now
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
                -- The gained slots do not account for everything that left the bags: a
                -- full window pushed its oldest slot out as a sale landed, so the count
                -- grew by less than the sales. The slots still say what the vendor pays
                -- a unit, and the bag diff is the sale's evidence, so it is priced at
                -- that unit times what was sold rather than at the slots' own sum.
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

-- Record the sale the player performed. The sell row's control is a NON-ACTION
-- verb and this is what it runs: an observation, its result receipt (and the
-- completion, on the sale that reaches the task's quantity) and one ledger row. It
-- performs no client call, and nothing here begins the next row. Answers the outcome
-- word it recorded, with the observation's detail beside it; a confirmed record also
-- carries the task's running total as `prepared.progress`.
function BBB:VendorSellRecord(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    if prepared.recorded then return prepared.recorded, prepared.recordedDetail end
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
    -- The task's running total, and whether this sale is the one that reached it (the
    -- progress block above). The wire keeps `progress_qty = max(stored, reported)`, so
    -- a sale reports the TOTAL after it rather than its own size, exactly as a
    -- purchase's lot does.
    local wanted = positive(prepared.qty) or 0
    local before = doneSoFar(SOLD, prepared.taskUid, prepared.taskRevision,
        taskRecord(self, prepared.taskUid))
    local total = recordDone(self, SOLD, prepared.taskUid, prepared.taskRevision, sold)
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
    prepared.ledgered = ledgerRow(self, "vendor_sale_observed", {
        itemId = prepared.itemId,
        itemName = prepared.itemName,
        qty = sold,
        unitCopper = detail.unitCopper,
        totalCopper = detail.proceeds,
    })
    prepared.recorded, prepared.recordedDetail = outcome, detail
    return outcome, detail
end

--- Bind the sell row's control. It is NOT a commit and it is not bound like one:
--- the button records what the player already did, so the file that owns the
--- observation owns the press that reads it.
---
--- `context.prepared` is what `VendorSellPrepare` answered. `context.onResult`, when
--- present, is handed what the press recorded (`VendorSellRecord`'s outcome and its
--- detail); a raise inside it is contained.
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

-- The buy revalidation, in ONE function, called by `VendorBuyPrepare` to build the
-- confirmation and by `commit` to re-derive it INSIDE the click. Two implementations
-- of "the same checks" is how a confirmed purchase comes to have been validated
-- against a merchant list the click never re-read.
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

    -- THE SPEND FENCE IS `maxUnitCopper × qty`, COMPUTED HERE, because the wire's
    -- `vendor` object carries no total cap at all — `maxTotalCopper` is the `buy`
    -- object's field, and a fence that named a field this object does not have would
    -- be no fence. Held per lot: a lot inside `cap × lot` for every lot keeps the
    -- task's whole spend inside `cap × qty`. One comparison, not two: the per-unit
    -- form is strictly implied by it (a price ceilinged per unit can never total less
    -- than the ceiling times the quantity), so a second check would be a branch no
    -- input can reach. The diff names both figures because the player recognises the
    -- per-unit one.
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

--- Everything a purchase confirmation needs, and nothing it does not.
---
--- Reads only. Nothing here writes to the store, emits a receipt or touches the
--- purchase call, so a surface may run it to decide whether to arm a button — and
--- `VendorBuyCommit` runs the same checks AGAIN inside the click handler, which is
--- the whole point of a *final* revalidation.
function BBB:VendorBuyPrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:VendorDescribe("vendor_buy")
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if latched then return refuse("adapter_unsupported") end
    if inCombat() then return refuse("in_combat", diffFor("in_combat")) end
    if evidenceFull(self) then return refuse("throttled", diffFor("throttled")) end
    -- A purchase already in flight is not a second click's business: one
    -- confirmation buys one lot, and the next needs the client to have answered for
    -- this one — otherwise the second revalidation reads a bag the first one is
    -- still filling.
    if not settleDone(self) then return refuse("throttled", diffFor("throttled")) end

    local resolved, reason, diff = buyResolve(self, uid)
    if resolved == nil then return nil, reason, diff end

    local state = planState(self)
    local api = containerApi()
    return {
        taskUid = uid,
        family = "vendor_buy",
        taskRevision = resolved.taskRevision,
        planSequence = state and state.planSequence or nil,
        deviceRef = state and state.deviceRef or nil,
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
            carried = api and carriedCount(api, carriedContainers(), resolved.itemKey) or nil,
            money = resolved.funds,
        },
    }
end

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return {
        ok = false,
        taskUid = prepared and prepared.taskUid or nil,
        bought = 0,
        refusal = { reason = reason, diff = diff or diffFor(reason) },
        guided = latched or nil,
    }
end

-- The verdict the client gave OUR call, and only ours. The refusal events are
-- global and carry the offending addon and function name, so time alone would
-- attribute any other addon's refusal inside the window to this call — and the latch
-- would then make the misattribution durable.
local function refusalVerdict(self, token)
    if not callable(self.WorkflowActionRefusal) then return nil end
    local ok, verdict = pcall(self.WorkflowActionRefusal, self, token)
    if not ok or type(verdict) ~= "string" then return nil end
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

-- THE ONE FUNCTION IN THIS FILE THAT NAMES A PURCHASE, and it is named `commit`
-- because that is the only frame the shipped movement guard admits a writer in.
-- Everything above prepares this call and everything below observes it.
local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    -- The kill switches, first and every time. A family switched off between the arm
    -- and the click performs nothing, and the receipt says which switch it was.
    local row = self:VendorDescribe("vendor_buy")
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat() then return commitRefusal(self, prepared, "in_combat") end
    if evidenceFull(self) then return commitRefusal(self, prepared, "throttled") end
    if not settleDone(self) then return commitRefusal(self, prepared, "throttled") end

    local resolved, reason, diff = buyResolve(self, prepared.taskUid)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end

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
    prepared.attempted = true
    prepared.unitCopper = resolved.unitCopper
    prepared.totalCopper = resolved.totalCopper
    prepared.buyQty = resolved.buyQty
    armSettle(self, prepared)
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

--- Perform ONE purchase. Reachable from a real `OnClick` and from nowhere else: no
--- timer, event handler or `OnUpdate` in this file reaches it, and the next purchase
--- is the player's decision rather than a consequence of this one.
---
--- Re-derives the merchant index, re-reads both prices and re-checks the fence, the
--- funds and the switches first, and STOPS on any difference with the diff and zero
--- purchases.
function BBB:VendorBuyCommit(prepared)
    return commit(self, prepared)
end

--- Bind a confirm control to the buy arm's commit. The surface owns the button's
--- look and its arming; this file owns what its click DOES, because the file that
--- spends a player's gold is the file that must be reachable from the click that
--- spent it.
---
--- `context.prepared` is what `VendorBuyPrepare` answered. `context.onResult`, when
--- present, is handed the click's answer (`VendorBuyCommit`'s own table, refusal and
--- diff included): a client ignores what an OnClick returns, so without it a refused
--- purchase is a press that silently did nothing. A raise inside it is contained.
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

-- ── The guided hand-off: what the player's own purchase could have caused ───
--
-- On guided manual the player buys in Blizzard's window and this list checks the
-- purchase arrived. It may count only a change that purchase could have caused: the
-- task's own item arriving while a merchant offering it is open and no other window
-- an item arrives through is (the bank, the guild bank, the mailbox, a trade), against
-- the bags as they read when the surface ARMED the hand-off, inside its window. The
-- reading used to be whatever the row's prepare had taken, never retaken, so four
-- Linen taken out of the bank completed the task and booked a 400-copper purchase.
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

local function serverNow(self)
    if not callable(self.ServerNow) then return nil end
    local ok, now = pcall(self.ServerNow, self)
    if not ok or type(now) ~= "number" then return nil end
    return now
end

-- Read-time expiry. A client with no clock has no window to stand inside, so its
-- reading counts nothing rather than standing forever.
local function handoffLapsed(self, handoff)
    local now = serverNow(self)
    if now == nil or type(handoff.at) ~= "number" then return true end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.VENDOR_GUIDED_SECONDS, 600)))
    return now - handoff.at > ceiling
end

--- Arm the guided hand-off on `prepared`: the reading of the bags the player's own
--- purchase is measured against. The surface calls it when it hands the row to the
--- player and again on every paint after, passing the record the standing hand-off
--- is on as `standing` so it moves onto this paint's reading (and the quote the
--- observation books at is the one on screen). A standing hand-off whose bags have not
--- moved is renewed (it loses nothing); one whose bags HAVE moved is left for the
--- observation that will judge the move; a lapsed one is replaced. Out of context — no
--- merchant offering the item, or another window an item arrives through open — it
--- arms nothing and clears any hand-off it held. Answers whether one stands.
function BBB:VendorBuyGuidedArm(prepared, standing)
    if type(prepared) ~= "table" or prepared.attempted == true then return false end
    if type(standing) == "table" and standing ~= prepared
        and type(standing.handoff) == "table" then
        prepared.handoff = standing.handoff
    end
    local api = containerApi()
    if api == nil or not purchaseContext(prepared.itemKey) then
        prepared.handoff = nil
        return false
    end
    local carried = carriedCount(api, carriedContainers(), prepared.itemKey)
    local handoff = prepared.handoff
    if type(handoff) == "table" and not handoffLapsed(self, handoff) then
        if handoff.carried == carried then handoff.at = serverNow(self) end
        return true
    end
    prepared.handoff = { carried = carried, at = serverNow(self) }
    return true
end

-- What the client actually did with the purchase `prepared` named, by BAG DIFF. No
-- client write, and no state of its own: a purchase publishes no per-call result,
-- so the containers are the evidence and `unknown` is the honest answer while they
-- have not moved. The outcome is a member of `BBB.VENDOR_OUTCOMES`, with the
-- detail `{ bought, spent }` beside it.
--
-- TWO KINDS OF RECORD ARRIVE HERE. An ATTEMPTED one is the purchase `commit` made
-- from the player's click, read once the window below closed. A GUIDED one was never
-- attempted: on guided manual — the shipped default, and where a refused call
-- degrades to — the player buys in Blizzard's own window and `VendorGuidedText`
-- promises that this list checks it arrived. No call of ours was made, so what counts
-- is the guided hand-off (`BBB:VendorBuyGuidedArm`): the item arriving in the
-- purchase's own context, against the reading the surface armed, is a lot the player
-- bought — `confirmed`, however much of the task it covers, because the merchant's
-- per-purchase ceiling binds the player's hand too. No hand-off, nothing arrived, or
-- a reading that lapsed or left its context is `unknown`, and a reading this row
-- cannot own (the context gone, the window past, the bag shrunk) comes back marked
-- `discard` so the surface re-arms rather than carries it. Never `failed`: a player
-- who has not bought yet has not failed, and no call of ours was refused.
function BBB:VendorBuyObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = containerApi()
    if api == nil then return "unknown" end
    -- The window first: a diff read before the client reported is a diff over
    -- PRE-purchase state, and reporting that as a failure is the false negative this
    -- window exists to prevent. A guided row waits on it too: a purchase of ours in
    -- flight is filling the same bags the player's own purchase is measured in.
    if not settleDone(self) then return "unknown" end
    local now = carriedCount(api, carriedContainers(), prepared.itemKey)
    if prepared.attempted ~= true then
        local handoff = prepared.handoff
        if type(handoff) ~= "table" then return "unknown", { bought = 0 } end
        if handoffLapsed(self, handoff) or not purchaseContext(prepared.itemKey) then
            return "unknown", { bought = 0, discard = true }
        end
        local arrived = now - handoff.carried
        local detail = { bought = arrived, spent = guidedSpend(prepared, arrived) }
        if arrived > 0 then return "confirmed", detail end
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

-- Close the outstanding purchase and record what the client did. Called by the
-- surface AFTER the merchant reported, never by a timer: the receipt is a statement
-- about a purchase the player made, and nothing here begins the next one. Answers
-- the outcome word it recorded, with the observation's detail beside it.
--
-- A GUIDED row (see `VendorBuyObserve`) records only a purchase it OBSERVED, the
-- way the move and destroy rows' guided observations do: the result, the
-- completion and the ledger row, and no `action_attempted` — the player made the
-- purchase, not this file. Until the bags show it there is nothing to record, and
-- the row stays open for the purchase still to come.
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
    local details = {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
    }
    local bought = math.max(0, math.floor((detail and detail.bought) or 0))
    -- The task's running total, and whether this lot is the one that reached it. The
    -- wire keeps `progress_qty = max(stored, reported)`, so a lot reports the TOTAL
    -- after it rather than its own size: two lots of two reported as "2" and "2"
    -- would leave the site at two.
    local wanted = positive(prepared.qty) or 0
    local reached = false
    if outcome == "confirmed" then
        local before = doneSoFar(BOUGHT, prepared.taskUid, prepared.taskRevision,
            taskRecord(self, prepared.taskUid))
        local total = recordDone(self, BOUGHT, prepared.taskUid, prepared.taskRevision, bought)
        reached = wanted > 0 and before < wanted and total >= wanted
        prepared.progress = { qty = total, requestedQty = wanted }
        details.payload = { result = "confirmed", progress = { qty = total } }
    elseif outcome == "failed" then
        details.payload = { result = "failed", progress = { qty = 0 } }
        details.reasonCode = "interrupted"
        -- THE SILENT NO-OP, and it is reported rather than left as a blank row. An
        -- ATTRIBUTED refusal never reaches here — `commit` answers that one and the
        -- window is never armed — so a window that closed with the call made, no
        -- error, no payload and nothing in the bags is exactly the case §10.3 names:
        -- the client did nothing and did not say why. Fail-visible on the action,
        -- fail-closed on the latch: no family is latched for an unattributed refusal.
        blockedReceipt(self, prepared, "call_refused_unattributed")
        prepared.refusal = "call_refused_unattributed"
    else
        -- UNKNOWN IS NOT ZERO: no `progress` field at all, and the task stays where
        -- it is so the surface can say "check your bags".
        details.payload = { result = "unknown" }
    end
    receipt(self, "action_result_observed", details)
    if outcome == "confirmed" then
        -- ONCE, on the lot that reached the task's quantity: a lot short of it is
        -- progress, and a lot after it is not a second completion.
        if reached then
            receipt(self, "task_completed", {
                planSequence = prepared.planSequence,
                deviceRef = prepared.deviceRef,
                taskUid = prepared.taskUid,
                taskRevision = prepared.taskRevision,
            })
        end
        prepared.ledgered = ledgerRow(self, "vendor_purchase_observed", {
            itemId = prepared.itemId,
            itemName = prepared.itemName,
            qty = bought,
            unitCopper = prepared.unitCopper,
            -- The observation's own figure: the lot this file bought on an attempted
            -- row (the same `totalCopper`), what arrived on a guided one.
            totalCopper = (detail and detail.spent) or prepared.totalCopper,
        })
    end
    prepared.settled, prepared.settledDetail = outcome, detail
    -- The window is the ATTEMPTED purchase's own: a guided row never opened one, and
    -- closing it here would take down a purchase of ours still being observed.
    if not guided then
        pending = nil
        disarmSettle()
    end
    return outcome, detail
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

--- A read-only view of both arms, for `/bbb verify`, the surface and the harness.
--- Fresh tables only, and never a figure: this is a diagnostic, not a panel.
function BBB:VendorState()
    self:VendorEnsureAdapter()
    local sell = self:VendorDescribe("vendor_sell")
    local buy = self:VendorDescribe("vendor_buy")
    return {
        registered = callable(self.ActionAdapter)
            and self:ActionAdapter("vendor_sell") ~= nil
            and self:ActionAdapter("vendor_buy") ~= nil or false,
        sell = { available = sell.available, reason = sell.reason },
        buy = { available = buy.available, reason = buy.reason },
        latched = latched,
        inFlight = pending ~= nil and not settleDone(self),
        merchantOpen = merchantOpen(),
        buybackSlots = #self:VendorBuybackSlots(),
        mechanism = callable(self.ActionMechanism)
            and self:ActionMechanism("vendor_buy") or nil,
    }
end

-- ── The rendered words ──────────────────────────────────────────────────────
--
-- One sentence per refusal, each a one-line FUNCTION because `Locales\enUS.lua`
-- loads after this file: a label resolved at load is nil for the session. The
-- literal key sits beside its literal fallback at a resolver call, which is the only
-- shape `test_locales.lua`'s scanner reads.

local REFUSAL_TEXT = {
    plan_stale = function()
        return label("VENDOR_REFUSAL_PLAN_STALE",
            "your task list is out of date; reload once the desktop app has fetched a new one.")
    end,
    schema_unsupported = function()
        return label("VENDOR_REFUSAL_SCHEMA_UNSUPPORTED",
            "the addon does not understand that vendor row yet; update it.")
    end,
    validation_failed = function()
        return label("VENDOR_REFUSAL_VALIDATION_FAILED",
            "that vendor row did not survive checking and will not be offered.")
    end,
    wrong_realm = function()
        return label("VENDOR_REFUSAL_WRONG_REALM", "that row belongs to another realm.")
    end,
    wrong_character = function()
        return label("VENDOR_REFUSAL_WRONG_CHARACTER",
            "that row belongs to another character.")
    end,
    adapter_disabled = function()
        return label("VENDOR_REFUSAL_ADAPTER_DISABLED",
            "vendoring is switched off.")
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
            "there is no room to record this yet; /reload or log out so the desktop app"
                .. " can collect what is waiting.")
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
            "this is worth more than your task list was willing to lose it for.")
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
            "the game blocked that call from an addon; buy it yourself and this list follows.")
    end,
    action_blocked = function()
        return label("VENDOR_REFUSAL_ACTION_BLOCKED",
            "the game blocked that call here; buy it yourself and this list follows.")
    end,
    client_refused = function()
        return label("VENDOR_REFUSAL_CLIENT_REFUSED", "the game did not make that purchase.")
    end,
    call_refused_unattributed = function()
        return label("VENDOR_REFUSAL_CALL_REFUSED_UNATTRIBUTED",
            "the game did nothing and did not say why; buy it yourself and this list follows.")
    end,
    revalidation_diff = function()
        return label("VENDOR_REFUSAL_REVALIDATION_DIFF",
            "something changed since this was checked; look at the difference first.")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a row reading `qty_short` is a typo
--- shipped to a player, and one reading nothing is a typo caught in a test.
function BBB:VendorRefusalText(reason)
    local entry = type(reason) == "string" and REFUSAL_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- What to tell a player whose client refused the purchase, and what to tell one
--- working the sell checklist. Guided manual is the shipped shape on the sell side
--- rather than an error state: this addon identifies, values, orders and verifies,
--- and the player performs the sale in Blizzard's own window.
---
--- `count`, where a surface passes one, is how many the buy task still wants: the
--- instruction names it, since a task a merchant sells in lots is several purchases
--- and the player is owed the number rather than the whole task's quantity again.
function BBB:VendorGuidedText(direction, count)
    if direction == "buy" then
        local left = positive(count)
        if left == 1 then
            return BBB.FormatLabel("VENDOR_GUIDED_BUY_ONE",
                "buy %d from the merchant yourself; this list checks it arrived and"
                .. " moves on.", left)
        elseif left ~= nil and left > 1 then
            return BBB.FormatLabel("VENDOR_GUIDED_BUY_MANY",
                "buy %d from the merchant yourself; this list checks they arrived and"
                .. " moves on.", left)
        end
        return label("VENDOR_GUIDED_BUY",
            "buy it from the merchant yourself; this list checks it arrived and moves on.")
    end
    return label("VENDOR_GUIDED_SELL",
        "sell it at the merchant yourself; this list checks it went and moves on.")
end

-- ── The registry entries ────────────────────────────────────────────────────
--
-- REGISTERED LAZILY, on the first question anybody asks this family, which is
-- `AHBuy.lua`'s shape and the one the registry's own contract allows beside a
-- file-load registration. The registry is per-SESSION state and
-- `RegisterActionAdapter` asserts a nil slot, so a family that claimed its slot at
-- load would refuse every later registration for it — including the ones the
-- surfaces' own suites make to describe a client this file is not the subject of.
--
-- TWO ENTRIES, and the split is the point: `vendor_sell` carries NO commit, because
-- the registry's contract defines a commit as the single protected call made from a
-- real click and a checklist has neither. `vendor_buy` carries one, and it is the
-- only purchase call this domain makes.
local registered = { vendor_sell = false, vendor_buy = false }

local function ensureFamily(self, family, entry)
    if callable(self.ActionAdapter) then
        local ok, held = guarded(self.ActionAdapter, self, family)
        if ok and held ~= nil then
            registered[family] = true
            return true
        end
    end
    if registered[family] then return false end
    registered[family] = true
    pcall(self.RegisterActionAdapter, self, entry)
    return self:ActionAdapter(family) ~= nil
end

--- Register both vendor families with `Actions.lua` if they are not already there.
--- Idempotent and never raises. Published so `/bbb verify` and the surface can ask
--- for either row without performing anything.
function BBB:VendorEnsureAdapter()
    if not callable(self.RegisterActionAdapter) then return false end
    -- The family's own third vote, under the registry's master and per-family
    -- switches: the logistics surface's kill switch also takes both arms down,
    -- because a switched-off surface must not leave a live commit behind.
    local enabled = function() return BBB.LOGISTICS_ENABLED ~= false end
    local sell = ensureFamily(self, "vendor_sell", {
        family = "vendor_sell",
        enabled = enabled,
        describe = function() return BBB:VendorDescribe("vendor_sell") end,
        dryRun = function(task) return BBB:VendorDryRun("vendor_sell", task) end,
        prepare = function(request) return BBB:VendorSellPrepare(request) end,
        -- Nothing is configured on a secure frame for this arm, and nothing ever
        -- will be: there is no call to arm. The registry refuses to arm a checklist
        -- family anyway, so this answers that it has nothing of its own to do.
        arm = function() return true end,
        observe = function(prepared) return BBB:VendorSellObserve(prepared) end,
    })
    local buy = ensureFamily(self, "vendor_buy", {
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
    })
    return sell and buy
end
