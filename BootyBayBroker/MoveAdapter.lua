-- MoveAdapter.lua — the warehouse family's write half (spec 07 §9.6): one
-- player-confirmed container move, the six revalidation inputs re-read inside the click,
-- and the settle wait between one confirmation and the next. Registers `move` in
-- Actions.lua's registry and renders nothing.
--
-- A move is a server round trip: a second move issued in the first one's frame would
-- revalidate against pre-move state and swap. So nothing here schedules a call, and this
-- file's one continuation, the move list's run, starts from a click and advances only on
-- each stack's own settle events.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- ── Tunables ────────────────────────────────────────────────────────────────
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.

-- How long a settle wait stands before the adapter stops waiting for a client that
-- never reported.
BBB.MOVE_SETTLE_SECONDS = BBB.MOVE_SETTLE_SECONDS or 10

-- How many container slots one endpoint walk may read: a poisoned slot-count global is
-- a refused walk rather than a frozen client.
BBB.MOVE_MAX_SLOTS_SCANNED = BBB.MOVE_MAX_SLOTS_SCANNED or 4096

-- How many move edges the loop check reads before it stops looking. The plan's own
-- ceiling is 200 action tasks and 2,000 solver moves, so this is the larger of the
-- two rather than a number of its own.
BBB.MOVE_MAX_EDGES = BBB.MOVE_MAX_EDGES or 2200

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Every refusal is also a member of the wire's `task_blocked` set: a word no receipt
-- could carry renders as nothing.

local REFUSALS = {
    -- The plan side: the choke refused the task, or the plan disagrees with itself.
    "plan_stale", "schema_unsupported", "validation_failed", "plan_inconsistent",
    "wrong_realm", "wrong_character",
    -- The family side.
    "adapter_disabled", "adapter_unsupported", "in_combat", "locally_ignored",
    "player_locked",
    -- The six revalidation inputs.
    "variant_mismatch", "item_absent", "qty_short", "slot_locked",
    "destination_full", "destination_rejects_item",
    -- The endpoints this client cannot perform at all.
    "destination_unsupported", "house_closed",
    -- The call itself. `cursor_busy` is the cursor the PLAYER was holding before
    -- anything was picked up (nothing is put back); `cursor_stuck` is what our own
    -- pickup left there, which the commit does put back.
    "action_forbidden", "action_blocked", "client_refused", "cursor_busy",
    "cursor_stuck", "revalidation_diff",
}
BBB.MOVE_REFUSALS = REFUSALS

-- The words only a LOCAL move (Warehouse.lua's rules) can answer, kept out of `REFUSALS`
-- because that list is held to the wire's `task_blocked` set and a local move writes no
-- receipt (`planOrigin`). `rule_satisfied`: the bags already hold what the rule asks;
-- `run_active`: a second press while a move list is still running.
BBB.MOVE_LOCAL_REFUSALS = { "rule_satisfied", "run_active" }

-- The wire word a refusal is REPORTED as, where it is not the refusal word itself.
-- Every other member of `REFUSALS` is its own member of the wire's `task_blocked`
-- set; `cursor_busy` has no wire word of its own, and an occupied cursor is exactly
-- what the wire's `cursor_stuck` records, so the site hears that while the player
-- reads a sentence that is true about their own cursor.
BBB.MOVE_WIRE_REASONS = { cursor_busy = "cursor_stuck", player_locked = "locally_ignored" }

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end
for _, reason in ipairs(BBB.MOVE_LOCAL_REFUSALS) do REFUSAL_SET[reason] = true end

-- What the observation window can conclude. `unknown` is FIRST CLASS: a client
-- that neither reported the batch nor refused the call has told us nothing, and
-- collapsing that into `failed` would mint a false negative on the one lane where
-- the stack may well have arrived.
BBB.MOVE_OUTCOMES = { "confirmed", "failed", "unknown" }

-- The four locations this adapter can actually address. `guild_bank` is absent by
-- design and is not an omission: it reaches the wire only with `guidedManual` set,
-- and this file refuses it with its own word so the surface can say why.
BBB.MOVE_PERFORMABLE_ENDPOINTS = { "bags", "bank", "reagent_bank", "warband_bank" }

local PERFORMABLE = {}
for _, name in ipairs(BBB.MOVE_PERFORMABLE_ENDPOINTS) do PERFORMABLE[name] = true end

-- Our refusal to spec 01's closed diff vocabulary, which the diff panel renders. A code
-- with no diff meaning maps to nothing rather than to a near miss.
local DIFF_OF_REFUSAL = {
    variant_mismatch = "item_changed",
    item_absent = "item_changed",
    qty_short = "qty_changed",
    slot_locked = "revalidation_raised",
    destination_full = "revalidation_raised",
    destination_rejects_item = "revalidation_raised",
    destination_unsupported = "revalidation_raised",
    plan_stale = "plan_stale",
    wrong_realm = "realm_changed",
    wrong_character = "realm_changed",
    plan_inconsistent = "revalidation_raised",
    cursor_busy = "revalidation_raised",
    cursor_stuck = "revalidation_raised",
    client_refused = "revalidation_raised",
    action_forbidden = "revalidation_raised",
    action_blocked = "revalidation_raised",
    rule_satisfied = "qty_changed",
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- A protected read. Returns ok plus the value and never a raise: every path here
-- is reached from a click handler the client does not wrap, so an unguarded raise
-- would reach Blizzard's own frame dispatch.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return false, nil end
    return true, a, b, c
end

local function refuse(reason, detail)
    -- Unreachable while every call site passes a literal from the set; it guards the
    -- edit that adds a refusal and forgets the vocabulary, whose token would render as
    -- nothing.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local diffFor = ActionKit.diffFor(DIFF_OF_REFUSAL)
local field = ActionKit.field

-- A protected call is legal only out of combat, and an unreadable predicate is a
-- fight: guessing otherwise runs a call the client refuses with nothing to say so.
local inCombat = ActionKit.inCombat

-- A clockless client's settle wait never times out: the direction that cannot re-arm
-- a button early.
local serverNow = ActionKit.serverNow

-- ── The endpoints, resolved to containers by callability ────────────────────
--
-- Every container read here is Containers.lua's (`readApi`, `slotCountOf`, `readSlot`,
-- the carried and bank maps). The read pair only: the two calls that move a stack are
-- resolved inside `commit` and named nowhere else (the movement guard admits a movement
-- symbol only inside a function named `commit`), so an idle panel, a dry run or a
-- revalidation cannot reach a container write.

-- The reagent bank (-3) sits below `Containers.containerIndex`'s floor (the main bank at
-- -1, which keeps every other walk off it), so this walk states its own floor.
local REAGENT_BANK_FLOOR = -3

local function boundedIndex(value, floor)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < floor or n > BBB.Containers.MAX_CONTAINER_INDEX then return nil end
    return n
end

-- The account-wide bank's tabs, or nil where this client has none. Derived by
-- callability through the namespace's own published list, exactly as the location
-- capture derives it: a client with no `C_Bank`, no `Account` bank type, or an
-- empty purchased-tab list simply has no warband destination.
local function warbandContainers()
    local bank = _G.C_Bank
    if type(bank) ~= "table" or not callable(bank.FetchPurchasedBankTabIDs) then
        return nil
    end
    -- The namespace's type at both depths, like the `_G.C_Bank` read two lines up.
    local bankEnum = _G.Enum
    local bankTypes = type(bankEnum) == "table" and bankEnum.BankType or nil
    local bankType = type(bankTypes) == "table" and bankTypes.Account or nil
    if boundedIndex(bankType, 0) == nil then return nil end
    local ok, tabs = guarded(bank.FetchPurchasedBankTabIDs, bankType)
    if not ok or type(tabs) ~= "table" then return nil end
    local out = {}
    for _, id in ipairs(tabs) do
        local index = BBB.Containers.containerIndex(id)
        if index then out[#out + 1] = index end
    end
    if #out == 0 then return nil end
    return out
end

-- The containers an endpoint names on this client, or nil plus the refusal:
-- `destination_unsupported` where the client has no such place, `house_closed` where its
-- window is shut, so a Classic player is never told to open a bank they do not have.
function BBB:MoveEndpoint(name)
    if not PERFORMABLE[name] then return nil, "destination_unsupported" end
    local api = BBB.Containers.readApi()
    if api == nil then return nil, "adapter_unsupported" end

    local containers
    if name == "bags" then
        containers = BBB.Containers.carriedBags()
    elseif name == "bank" then
        containers = BBB.Containers.bankContainersToScan()
        if #containers == 0 then return nil, "destination_unsupported" end
    elseif name == "reagent_bank" then
        local published = boundedIndex(_G.REAGENTBANK_CONTAINER, REAGENT_BANK_FLOOR)
        if published == nil then return nil, "destination_unsupported" end
        containers = { published }
    else
        containers = warbandContainers()
        if containers == nil then return nil, "destination_unsupported" end
    end

    -- Readability is the session, read through the client's own answer rather than
    -- through a belief of ours: a bank container reports zero slots until the
    -- player opens the bank, which is the same signal the location sweep uses.
    local readable = {}
    for _, bag in ipairs(containers) do
        if BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED) > 0 then
            readable[#readable + 1] = bag
        end
    end
    if #readable == 0 then return nil, "house_closed" end
    return readable
end

-- ── Reading the source and the destination ──────────────────────────────────

-- One public entry's slot reads, shared across its whole call tree: a run's settle, the
-- next stack's prepare and the click's re-check walk the same containers several times
-- over, and inside one synchronous handler nothing moves a slot but this file's own
-- write, which drops the shared reads first (`commit`). Closed when the entry that
-- opened it returns or raises, so a read in a later frame is always the client's.
-- Records and endpoint stocks read inside a scope are shared: callers never write them.
local readScope = nil

local function readSlot(api, bag, slot, into)
    local scope = readScope
    if scope == nil then return BBB.Containers.readSlot(api, bag, slot, into) end
    local byBag = scope[bag]
    if byBag == nil then
        byBag = {}
        scope[bag] = byBag
    end
    local held = byBag[slot]
    if held == nil then
        local record, unreadable = BBB.Containers.readSlot(api, bag, slot)
        held = record or (unreadable and "unreadable") or false
        byBag[slot] = held
    end
    -- An unreadable slot keeps its second answer: it is no free slot.
    if held == "unreadable" then return nil, true end
    return held or nil
end

-- The entry that opened the scope, read by the protected call that runs it: PUC 5.1's
-- xpcall hands no arguments on, and every entry here takes `(self, one)`.
local scopeEntry = {}

local function runScopeEntry()
    return scopeEntry.fn(scopeEntry.self, scopeEntry.arg)
end

-- A fault keeps the frames it was raised in: the re-raise below starts the stack the
-- client's error handler reads again, so the inner frames ride in the message.
local function keepTrace(fault)
    if type(fault) ~= "string" then return fault end
    local stack = rawget(_G, "debugstack")
    if callable(stack) then
        local ok, text = pcall(stack, 2)
        if ok and type(text) == "string" and text ~= "" then return fault .. "\n" .. text end
        return fault
    end
    local dbg = rawget(_G, "debug")
    if type(dbg) == "table" and callable(dbg.traceback) then
        local ok, text = pcall(dbg.traceback, fault, 2)
        if ok and type(text) == "string" then return text end
    end
    return fault
end

local function closeReadScope(ok, ...)
    readScope = nil
    scopeEntry.fn, scopeEntry.self, scopeEntry.arg = nil, nil, nil
    if not ok then error((...), 0) end
    return ...
end

-- Run `fn(self, arg)` with the reads shared; inside an open scope it simply runs, so
-- only the entry that opened it pays for the protected call.
local function inReadScope(fn, self, arg)
    if readScope ~= nil then return fn(self, arg) end
    readScope = {}
    scopeEntry.fn, scopeEntry.self, scopeEntry.arg = fn, self, arg
    return closeReadScope(xpcall(runScopeEntry, keepTrace))
end

-- The best source slot for `key`: the largest matching stack that satisfies the move on
-- its own (one confirmation is one call on one slot, never split across two). A plan
-- task's route asks for its next stack through `routeStack` instead. A stack the player
-- holds is never a source; the third answer is the largest of them.
local function anchorSlot(api, containers, key, qty, reserved)
    local best, seen, kept = nil, nil, nil
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED)
        for slot = 1, slots do
            local record = readSlot(api, bag, slot)
            if record and record.key == key and BBB.Containers.playerHeld(bag, slot) then
                if kept == nil or record.count > kept.count then kept = record end
            elseif record and record.key == key then
                if seen == nil or record.count > seen.count then seen = record end
                if record.count - reserved >= qty
                    and (best == nil or record.count > best.count) then
                    best = record
                end
            end
        end
    end
    return best, seen, kept
end

-- The stack ceiling for a merge, or nil where the item data will not say; nil makes only
-- a free slot a destination, since an overflowing merge leaves the remainder on the
-- cursor (`cursor_stuck`).
local function stackCeiling(link)
    if type(link) ~= "string" then return nil end
    -- The namespace's TYPE before its first index: a truthy non-table in `_G.C_Item`
    -- raises on the index rather than falling through.
    local ns = _G.C_Item
    local getter = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if not callable(getter) then return nil end
    local ok, _, _, _, _, _, _, _, stack = pcall(getter, link)
    if not ok then return nil end
    local n = tonumber(stack)
    if not n or n ~= n or n < 1 then return nil end
    return math.floor(n)
end

-- ── Which bags take the item ────────────────────────────────────────────────
--
-- A free slot is a destination only in a bag that takes the item: a quiver, ammo pouch,
-- soul, herb, enchanting or mining bag, or Retail's reagent bag, takes only its kind,
-- and a drop there leaves the stack on the cursor. A bag whose kind cannot be read is an
-- ordinary one; a special bag whose match cannot be proved is skipped.

-- Bitwise AND of two non-negative whole numbers: the client's `bit` library where it
-- has one, arithmetic otherwise.
local function band(a, b)
    local lib = rawget(_G, "bit")
    if type(lib) == "table" and callable(lib.band) then
        local ok, value = pcall(lib.band, a, b)
        if ok and type(value) == "number" then return value end
    end
    local result, place = 0, 1
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then result = result + place end
        a, b, place = math.floor(a / 2), math.floor(b / 2), place * 2
    end
    return result
end

-- A container's kind: 0 for an ordinary bag, the client's family bits otherwise, or
-- nil where the read raised.
local function containerFamily(bag)
    local ns = _G.C_Container
    local reader = (type(ns) == "table" and callable(ns.GetContainerNumFreeSlots))
        and ns.GetContainerNumFreeSlots or _G.GetContainerNumFreeSlots
    if not callable(reader) then return 0 end
    local ok, _, family = pcall(reader, bag)
    if not ok then return nil end
    family = tonumber(family)
    if family == nil or family ~= family or family <= 0 or family == math.huge then return 0 end
    return math.floor(family)
end

-- The item's kind bits (0 for an item no special bag takes), or nil where the client
-- will not say.
local function itemFamily(itemId)
    local ns = _G.C_Item
    local reader = (type(ns) == "table" and callable(ns.GetItemFamily)) and ns.GetItemFamily
        or _G.GetItemFamily
    if not callable(reader) or itemId == nil then return nil end
    local ok, family = pcall(reader, itemId)
    family = ok and tonumber(family) or nil
    if family == nil or family ~= family or family < 0 or family == math.huge then return nil end
    return math.floor(family)
end

-- Whether the item is a crafting reagent, the one kind Retail's reagent bag takes:
-- the item data's seventeenth answer, or nil where the client will not say.
local function craftingReagent(itemId)
    local ns = _G.C_Item
    local getter = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if not callable(getter) or itemId == nil then return nil end
    local answer = { pcall(getter, itemId) }
    if not answer[1] or answer[2] == nil then return nil end
    return answer[18] == true
end

-- Whether a free slot in `bag` can take `key`'s item.
local function bagTakes(bag, key)
    local itemId = type(key) == "string" and tonumber(key:match("^i:(%d+)")) or nil
    if bag == BBB.Containers.reagentBagIndex() then return craftingReagent(itemId) == true end
    local family = containerFamily(bag)
    if family == nil then return false end
    if family == 0 then return true end
    local kind = itemFamily(itemId)
    return kind ~= nil and kind > 0 and band(kind, family) ~= 0
end

--- Whether a free slot in the carried `bag` can take `itemId`: for a press that looks for a place for
--- what it will bring before it acts (DestroyLocal.lua).
function BBB.MoveBagTakes(bag, itemId) return bagTakes(bag, "i:" .. tostring(itemId)) == true end

-- A free slot, or a stack of the same key with room for the whole quantity. A free slot
-- always wins, and with `requireFree` (a split, which cannot swap) it is the only
-- answer. A merge answer carries its occupant's `key` and `count`, so the click
-- re-checks the stack it chose rather than only the coordinates.
local function destinationSlot(api, containers, key, qty, exclude, requireFree)
    local merge
    local scratch = {}
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED)
        -- Asked once per bag, and only where the bag has a free slot to offer.
        local takes = nil
        for slot = 1, slots do
            local skip = exclude and exclude.bag == bag and exclude.slot == slot
            if not skip then
                local record, unreadable = readSlot(api, bag, slot, scratch)
                if record == nil then
                    if not unreadable and takes == nil then takes = bagTakes(bag, key) end
                    if not unreadable and takes then return { bag = bag, slot = slot, free = true } end
                elseif not requireFree and merge == nil and record.key == key
                    and not record.locked and not BBB.Containers.playerHeld(bag, slot) then
                    local ceiling = stackCeiling(record.link)
                    if ceiling and record.count + qty <= ceiling then
                        merge = { bag = bag, slot = slot, free = false,
                                  key = record.key, count = record.count }
                    end
                end
            end
        end
    end
    return merge
end

-- Missing item links and unreadable slots do not prove a departure.
local function endpointCount(api, containers, key)
    local total, scratch = 0, {}
    local id = tonumber(key:match("^i:(%d+)"))
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED)
        for slot = 1, slots do
            local record, unreadable = readSlot(api, bag, slot, scratch)
            if unreadable or (record and record.key == nil
                and (record.itemId == nil or record.itemId == id)) then return nil end
            if record and record.key == key then
                if record.count < 1 or record.count == math.huge then return nil end
                total = total + record.count
            end
        end
    end
    return total
end

-- How much of `key` an endpoint can give: the units in stacks the player does not hold,
-- then the units in stacks they do.
local function movableCount(api, containers, key)
    local free, kept, scratch = 0, 0, {}
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED)
        for slot = 1, slots do
            local record = readSlot(api, bag, slot, scratch)
            if record and record.key == key then
                if BBB.Containers.playerHeld(bag, slot) then
                    kept = kept + record.count
                else
                    free = free + record.count
                end
            end
        end
    end
    return free, kept
end

-- What a route may take of the source and still keep its floor: units the player holds
-- stay, so they count toward the floor and never toward the move.
local function routeRoom(free, kept, reserved)
    return math.min(free, free + kept - reserved)
end

--- What an endpoint holds, as a read: per variant-strict key its total, largest stack and
--- stack count; per base item id the keys that carry it and their sum; and how many
--- slots stand empty. Nil plus the endpoint's refusal where the place cannot be read.
--- Warehouse.lua's rules read the same walk the move is checked against.
local function endpointStock(self, name)
    local containers, reason = self:MoveEndpoint(name)
    if containers == nil then return nil, reason end
    local api = BBB.Containers.readApi()
    if api == nil then return nil, "adapter_unsupported" end
    local byKey, byId, free, scratch = {}, {}, 0, {}
    for _, bag in ipairs(containers) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED) do
            local record = readSlot(api, bag, slot, scratch)
            if record == nil then
                free = free + 1
            elseif record.key ~= nil and BBB.Containers.playerHeld(bag, slot) then
                -- Counted as there, never as stock a rule may move.
                local id = tonumber(record.key:match("^i:(%d+)"))
                if id ~= nil then
                    local base = byId[id] or { total = 0, keys = {} }
                    byId[id] = base
                    base.total = base.total + record.count
                    base.heldStacks = (base.heldStacks or 0) + 1
                end
            elseif record.key ~= nil then
                local held = byKey[record.key]
                if held == nil then
                    held = { total = 0, largest = 0, stacks = 0, locked = false }
                    byKey[record.key] = held
                    local id = tonumber(record.key:match("^i:(%d+)"))
                    if id ~= nil then
                        local base = byId[id]
                        if base == nil then
                            base = { total = 0, keys = {} }
                            byId[id] = base
                        end
                        base.keys[#base.keys + 1] = record.key
                    end
                end
                held.total = held.total + record.count
                held.stacks = held.stacks + 1
                if record.count > held.largest then held.largest = record.count end
                if record.locked then held.locked = true end
                local id = tonumber(record.key:match("^i:(%d+)"))
                if id ~= nil and byId[id] ~= nil then
                    byId[id].total = byId[id].total + record.count
                end
            end
        end
    end
    for _, base in pairs(byId) do table.sort(base.keys) end
    return { byKey = byKey, byId = byId, free = free }
end

function BBB:MoveEndpointStock(name)
    local scope = readScope
    local kept = scope ~= nil and scope.stock ~= nil and scope.stock[name] or nil
    if kept ~= nil then return kept[1], kept[2] end
    local stock, reason = endpointStock(self, name)
    if scope ~= nil and readScope == scope then
        scope.stock = scope.stock or {}
        scope.stock[name] = { stock, reason }
    end
    return stock, reason
end

-- ── The plan side ───────────────────────────────────────────────────────────

local planState = ActionKit.planState
local actionFor = ActionKit.actionFor
local locallyIgnored = ActionKit.locallyIgnored
local taskRecord = ActionKit.taskRecord

-- ── What a plan move has already moved, kept across a reload ────────────────
--
-- The site may revise a task before it hears the last result. Carry the count
-- only for the same task and route, including the source's reservation.
local function progressStore(create)
    return ActionKit.progressStore("moveProgress", create)
end

local function wholeCount(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n == math.huge then return 0 end
    return math.floor(n)
end

local function routeKey(action)
    if type(action) ~= "table" or not action.moveUid then return nil end
    return table.concat({ action.moveUid, action.itemKey, action.from, action.to,
        action.requestedQty or action.qty, action.reservedQty }, "|")
end

local function progressEntry(uid, revision, route)
    local store = progressStore(false)
    local entry = store and store[uid] or nil
    if type(entry) ~= "table" then return nil end
    if entry.collectionGeneration ~= nil and not ActionKit.sameGeneration(BBB, entry) then return nil end
    if entry.route ~= nil and route ~= nil then
        if entry.route ~= route then return nil end
        if entry.revision ~= revision and not ActionKit.sameGeneration(BBB, entry) then return nil end
    elseif entry.revision ~= revision then
        return nil
    end
    return entry
end

local function plannedQty(record)
    local progress = type(record) == "table" and record.progress or nil
    return type(progress) == "table" and wholeCount(progress.qty) or 0
end

local function beginStack(self, prepared, pending)
    local uid, revision = prepared.taskUid, prepared.taskRevision
    local route = routeKey(prepared)
    local prior = progressEntry(uid, revision, route)
    local planned = prepared.plannedQty or 0
    local reported, captured = planned, pending.capturedAt
    if ActionKit.canReportPending(self, prior) and ActionKit.canReportPending(self, pending)
        and wholeCount(prior.reportedQty) > planned then
        reported = wholeCount(prior.reportedQty)
        captured = math.min(prior.capturedAt, captured)
    end
    return { revision = revision, route = route, pending = pending,
        qty = math.max(planned, wholeCount(prior and prior.qty)), reportedQty = reported,
        collectionGeneration = pending.collectionGeneration, capturedAt = captured,
        taskSyncAllowed = pending.taskSyncAllowed }
end

-- The resident plan's task revisions by uid; nil where no plan answers.
local function planRevisions(self)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    local out = {}
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" and type(task.taskUid) == "string" then
            out[task.taskUid] = task.revision
        end
    end
    return out
end

-- A lagging plan can omit a route and bring it back. Reserve room before
-- the call, retaining every pending stack and the resident plan's counts.
local MAX_KEPT_ROUTES = 2000

local function keylessStack(pending)
    return type(pending) == "table" and pending.key == nil and pending.from == nil and pending.to == nil
        and pending.collectionGeneration == nil and pending.deviceRef == nil and pending.planSequence == nil
        and type(pending.qty) == "number" and type(pending.source) == "number"
        and type(pending.destination) == "number" and type(pending.bag) == "number"
        and type(pending.slot) == "number"
end

local function keylessAction(self, uid, entry, revision)
    if not entry or not revision or revision ~= entry.revision or entry.route ~= nil
        or entry.collectionGeneration ~= nil or not keylessStack(entry.pending) then return nil end
    local ok, action = guarded(self.WorkflowTaskIdentity, self, uid)
    if ok and type(action) == "table" and action.kind == "move" then return action end
end

-- Older entries omit the plan's base. Keep it locally, capped at the
-- request in case the plan already acknowledges the stack.
local function localTotal(self, uid, entry, record, planned, added)
    local legacy = keylessAction(self, uid, entry, record and record.revision)
    if legacy then planned = plannedQty(record) end
    local total = math.max(planned, wholeCount(entry and entry.qty)) + added
    return legacy and math.min(legacy.qty, total) or total
end

-- The whole stack protects against a second move. Only proven units captured
-- under this grant can be included in the next cumulative receipt.
local function movedSoFar(uid, record, action)
    local entry = progressEntry(uid, record and record.revision, routeKey(action))
    local pending = entry and entry.pending
    return localTotal(BBB, uid, entry, record, plannedQty(record),
        type(pending) == "table" and wholeCount(pending.qty) or 0)
end

local function progressSlot(self, uid, revision, resolving)
    local store = progressStore(false)
    if not store then return uid end
    local current = store[uid]
    if type(current) == "table" and current.pending ~= nil
        and not (resolving and resolving[current.pending]) then
        -- A revalidated newer revision can replace an unidentifiable
        -- pre-upgrade record on success. None of its units transfer.
        if keylessStack(current.pending) and current.route == nil and current.collectionGeneration == nil
            and type(current.revision) == "number" and type(revision) == "number"
            and revision > current.revision then return uid end
        return nil
    end
    if current ~= nil then return uid end
    local count = 0
    for _ in pairs(store) do count = count + 1 end
    if count < MAX_KEPT_ROUTES then return uid end
    local live, oldest, at = planRevisions(self) or {}
    for key, held in pairs(store) do
        if not live[key] and not (type(held) == "table" and held.pending ~= nil) then
            local when = wholeCount(type(held) == "table" and held.capturedAt)
            if oldest == nil or when < at then oldest, at = key, when end
        end
    end
    return oldest
end

local function writeProgress(self, uid, entry, slot)
    local store = progressStore(true)
    if store == nil or store[uid] == entry then return end
    slot = slot or progressSlot(self, uid, entry.revision)
    if slot == nil then return end
    if slot ~= uid then store[slot] = nil end
    store[uid] = entry
end

-- The reading applies to the original task even if its plan has expired.
local function bookStack(self, uid, entry, counted, credit)
    local pending = entry.pending
    local record = taskRecord(self, uid)
    local planned = 0
    if record and record.revision == entry.revision and ActionKit.sameGeneration(self, pending) then
        self:MoveEnsureAdapter()
        if entry.route == routeKey(actionFor(self, uid, "move")) then planned = plannedQty(record) end
    end
    local before = planned
    if ActionKit.canReportPending(self, entry) then
        before = math.max(planned, wholeCount(entry.reportedQty))
    else
        entry.capturedAt = pending.capturedAt
    end
    entry.qty = localTotal(self, uid, entry, record, planned, counted)
    entry.reportedQty = ActionKit.canReportPending(self, pending) and before + credit or 0
    entry.pending = nil
    return before, entry.reportedQty
end

-- A kept stack is read where its settle no longer can be: at the logout, on both places as they
-- read then; at the first world after a /reload, where a shut bank reads nothing; and at the next
-- commit once the plan no longer carries its task. Read on both places, one that left whole is
-- confirmed, one that left in part books that part, and one that never left is dropped as failed.
-- Read on one, what left it (or reached it) is booked under an unknown result and the stack
-- presumed landed whole, the lane's rule for a lost stack.

-- What a kept stack's places read now against the counts it was kept with: "flight" (the slot it
-- left still locked, so the server has not answered), "landed", "part" (both moved by the same
-- units, fewer than the stack), "unmoved" (neither, both read), "unproven" (nothing moved on the
-- one place read) or "moved"; nil where neither place reads. Second, the units every place read
-- agrees moved, up to the stack.
local function stackReading(pending)
    if type(pending) ~= "table" or type(pending.key) ~= "string" then return nil end
    local qty = wholeCount(pending.qty)
    local api = BBB.Containers.readApi()
    if qty < 1 or api == nil then return nil end
    local from = type(pending.from) == "string" and BBB:MoveEndpoint(pending.from) or nil
    local to = type(pending.to) == "string" and BBB:MoveEndpoint(pending.to) or nil
    if from == nil and to == nil then return nil end
    if from and type(pending.bag) == "number" and type(pending.slot) == "number" then
        if BBB.Containers.slotCountOf(api, pending.bag, BBB.MOVE_MAX_SLOTS_SCANNED) < pending.slot then
            return nil
        end
        local slot = readSlot(api, pending.bag, pending.slot)
        if slot and slot.locked then return "flight", 0 end
    end
    local source = from and endpointCount(api, from, pending.key)
    local destination = to and endpointCount(api, to, pending.key)
    if (from and (not source or not pending.source))
        or (to and (not destination or not pending.destination)) then return nil end
    local left = source and wholeCount(pending.source) - source
    local arrived = destination and destination - wholeCount(pending.destination)
    if (not left or left <= 0) and (not arrived or arrived <= 0) then
        return (from and to) and "unmoved" or "unproven", 0
    end
    if left == qty and arrived == qty then return "landed", qty end
    if left and left == arrived and left > 0 and left < qty then return "part", left end
    return "moved", math.max(0, math.min(qty, left or qty, arrived or qty))
end

-- A lost settle reports only the units seen to move, under the original stamps.
local function resolveStack(self, uid, entry, reading, credit)
    local pending = entry.pending
    local counted = (reading == "part" or reading == "unmoved") and credit or wholeCount(pending.qty)
    local before, reported = bookStack(self, uid, entry, counted, credit)
    if not ActionKit.canReportPending(self, pending) or pending.planSequence == nil
        or pending.deviceRef == nil or entry.revision == nil then return end
    local frozen = { planSequence = pending.planSequence, deviceRef = pending.deviceRef,
        taskRevision = entry.revision }
    local extra = { payload = { result = "unknown", progress = { qty = reported } } }
    if reading == "landed" then
        extra.payload.result = "confirmed"
    elseif reading == "unmoved" then
        extra = { payload = { result = "failed", progress = { qty = 0 } }, reasonCode = "interrupted" }
    end
    ActionKit.taskReceipt(self, "action_result_observed", uid, extra, frozen)
    local wanted = wholeCount(pending.requestedQty)
    if before < wanted and reported >= wanted then
        ActionKit.taskReceipt(self, "task_completed", uid, nil, frozen)
    end
end

-- Older records kept just the slot, take and two counts. A matching live
-- task can supply the endpoints, never a receipt grant for that attempt.
local function stackIdentity(self, uid, entry, revision)
    local pending = entry.pending
    local action = keylessAction(self, uid, entry, revision)
    if not action then return pending end
    return { key = action.itemKey, from = action.from, to = action.to, qty = pending.qty,
        bag = pending.bag, slot = pending.slot, source = pending.source, destination = pending.destination }
end

-- A guided drag has no commit. Remember the pre-drag evidence so its bag
-- event can never answer an older attempt, even for another route.
local beforeDrag = setmetatable({}, { __mode = "k" })

local function resolveKeptStacks(self, held, nextKey, preparing, carried)
    local store = progressStore(false)
    if store == nil then return true end
    local revisions = planRevisions(self)
    for uid, entry in pairs(store) do
        local pending = type(entry) == "table" and entry.pending
        if type(pending) == "table" and (not carried or carried[pending]) then
            local revision = revisions and revisions[uid]
            local gone = revisions ~= nil and revision ~= entry.revision
            local stack = stackIdentity(self, uid, entry, revision)
            local frozen = beforeDrag[pending]
            local overlaps = nextKey ~= nil and (frozen and frozen.key or stack.key) == nextKey
            if overlaps or not nextKey or (gone and not preparing) then
                local reading, credit
                if frozen then
                    reading, credit = frozen.reading, frozen.credit
                else
                    reading, credit = stackReading(stack)
                end
                if overlaps and (reading == nil or reading == "flight" or reading == "unproven") then
                    return false
                end
                if preparing then
                    beforeDrag[pending] = { key = nextKey, reading = reading, credit = credit }
                elseif reading == "landed" or reading == "part" or reading == "moved"
                    or (reading == "unmoved" and pending ~= held) then
                    resolveStack(self, uid, entry, reading, credit)
                elseif gone and reading == "unproven" and pending ~= held then
                    resolveStack(self, uid, entry, "moved", 0)
                end
            end
        end
    end
    return true
end

-- A plan task's route: its quantity, what has landed, and what it still wants. Nil
-- for a task that has landed in full, which is not moved again: the plan resident
-- until the next sync still lists it, and that plan is what is out of date.
local function planRoute(self, uid, qty, action)
    local record = taskRecord(self, uid)
    local done = movedSoFar(uid, record, action)
    if done >= qty then return nil end
    return { total = qty, done = done, remaining = qty - done }
end

-- The next stack of a plan route: the largest stack of `key` at the source, and how many
-- of it this confirmation moves (what the route still wants, or the whole stack). The
-- source keeps `reserved` under everything it holds of the key. Answers the stack and
-- its take (nil where short or absent), then the largest stack and the source's units in
-- stacks the player does not hold and in those they do.
local function routeStack(api, containers, key, remaining, reserved)
    local largest = anchorSlot(api, containers, key, 1, 0)
    local free, kept = movableCount(api, containers, key)
    if largest == nil then return nil, nil, nil, 0, kept end
    if routeRoom(free, kept, reserved) < remaining then
        return nil, nil, largest, free, kept
    end
    return largest, math.min(remaining, largest.count), largest, free, kept
end

-- ── The local side: the player's own warehouse rules ────────────────────────
--
-- A move can also come from an in-game rule ("keep 20 in bags, rest to bank"), resolved
-- through `BBB:WarehouseLocalAction` and re-derived from the live containers at prepare
-- and again inside the click. It writes no receipt: the receipt lane is evidence about
-- the plan's tasks, and `planOrigin` is the gate every receipt below passes.
local LOCAL_REFUSALS = {
    rule_satisfied = "rule_satisfied",
    rule_gone = "rule_satisfied",
    house_closed = "house_closed",
    destination_unsupported = "destination_unsupported",
    adapter_unsupported = "adapter_unsupported",
}

local function localActionFor(self, key)
    if type(key) ~= "string" or key == "" then return nil, "validation_failed" end
    if not callable(self.WarehouseLocalAction) then return nil, "adapter_unsupported" end
    local ok, action, reason = pcall(self.WarehouseLocalAction, self, key)
    if not ok then return nil, "client_refused" end
    if type(action) ~= "table" then
        return nil, LOCAL_REFUSALS[reason] or "rule_satisfied"
    end
    return action
end

-- The action a request names: the plan's task by uid, or a local rule's move by its
-- key. ONE resolver so prepare and the click's re-check cannot read two routes.
local function resolveAction(self, request)
    if type(request) ~= "table" then return nil, "validation_failed" end
    if type(request.localKey) == "string" then return localActionFor(self, request.localKey) end
    return actionFor(self, request.taskUid, "move")
end

-- Whether a prepared record is the plan's, and so may speak on the receipt lane.
local function planOrigin(prepared)
    return type(prepared) == "table" and prepared.origin ~= "local"
end

-- ── The loop refusal, computed once per plan ────────────────────────────────
--
-- Memoized on the plan sequence: a verdict carried across a sync would answer about a
-- move set this client no longer holds.
local loopVerdict = { sequence = nil, ok = true }

local function edgeKey(itemKey, from, to)
    return itemKey .. "|" .. from .. ">" .. to
end

-- One guarded identity read, nil where the client will not say.
local function ownValue(self, method)
    if not callable(self[method]) then return nil end
    local ok, value = pcall(self[method], self)
    if ok and type(value) == "string" and value ~= "" then return value end
    return nil
end

-- Whether a logistics section's governed scope takes in this character. The site
-- promises loop freedom only inside one scope, and one device's plan carries a section
-- for every realm and alt it serves. The game version is compared first (a realm key
-- names none: Era and MoP Classic share realm names), then the market through
-- `MatchesWorkflowScope` with its region, then the character by name. A section whose
-- scope cannot be read is counted, the direction that refuses more.
local function sectionTakesUs(self, scope, player, region)
    if type(scope) ~= "table" then return true end
    local own = ownValue(self, "WorkflowScopeGameVersion")
    if own ~= nil and scope.gameVersion ~= nil and scope.gameVersion ~= own then
        return false
    end
    local matches = self.MatchesWorkflowScope
    if scope.realmFaction ~= nil then
        if scope.region ~= nil and region ~= nil and scope.region ~= region then
            return false
        end
        if callable(matches) then
            local ok, ours = pcall(matches, self, "realm_faction", scope.realmFaction)
            if ok and not ours then return false end
        end
    elseif scope.gameVersion ~= nil and callable(matches) then
        local ok, ours = pcall(matches, self, "game_version", scope.gameVersion)
        if ok and not ours then return false end
    end
    if scope.character ~= nil and player ~= nil and scope.character ~= player then
        return false
    end
    return true
end

--- Whether a logistics section's governed `scope` takes in THIS character, by the
--- loop check's own predicate (`sectionTakesUs`). Published for the plan's other
--- reader of its sections, the Warehouse note, so the note and the loop check agree
--- on whose section is whose.
function BBB:MoveSectionTakesUs(scope)
    return sectionTakesUs(self, scope, ownValue(self, "GetPlayerName"),
        ownValue(self, "GetCharacterRegion"))
end

-- Every move edge this plan carries for this character, from both sources: the action
-- tasks the choke hands out, and the solver's `moves[]` in the sections that take this
-- character in (`character` nil for a warband or guild bank every character reaches),
-- read through Logistics.lua's validated reader rather than a second one.
local function collectEdges(self, state)
    local edges, count = {}, 0
    local budget = math.max(1, math.floor(BBB.StoredBound(BBB.MOVE_MAX_EDGES, 2200)))

    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            for i = 1, #tasks do
                if count >= budget then break end
                local task = tasks[i]
                if type(task) == "table" and task.kind == "move"
                    and type(task.taskUid) == "string" then
                    local action = actionFor(self, task.taskUid, "move")
                    if action then
                        count = count + 1
                        edges[edgeKey(action.itemKey, action.from, action.to)] = true
                    end
                end
            end
        end
    end

    if callable(self.LogisticsPlanSections) then
        local ok, sections = pcall(self.LogisticsPlanSections, self)
        if ok and type(sections) == "table" then
            local player = ownValue(self, "GetPlayerName")
            local region = ownValue(self, "GetCharacterRegion")
            for i = 1, #sections do
                local section = sections[i]
                local moves = type(section) == "table" and section.moves or nil
                if type(moves) == "table"
                    and sectionTakesUs(self, section.scope, player, region) then
                    for j = 1, #moves do
                        if count >= budget then break end
                        local move = moves[j]
                        if type(move) == "table" and (move.character == nil
                            or player == nil or move.character == player) then
                            count = count + 1
                            edges[edgeKey(move.itemKey, move.from, move.to)] = true
                        end
                    end
                end
            end
        end
    end
    return edges
end

-- Whether this plan's move set is self-consistent. False for a plan carrying both
-- `A -> B` and `B -> A` for one item key, which is the client-side loop refusal:
-- the whole set is refused before anything is performed. Answers whether the set
-- is consistent, and where it is not the reason word `plan_inconsistent`.
function BBB:MovePlanVerdict()
    -- The edge walk reads every move task through the plan choke, and the choke's
    -- adapter gate answers `not_loaded` until this family has taken its registry
    -- slot — so a verdict asked before anything else would see an empty move set
    -- and answer "consistent" about a plan it never read.
    self:MoveEnsureAdapter()
    local state = planState(self)
    if state == nil then return false, "plan_stale" end
    if loopVerdict.sequence == state.planSequence then
        return loopVerdict.ok, loopVerdict.ok and nil or "plan_inconsistent"
    end
    local edges = collectEdges(self, state)
    local ok = true
    for key in pairs(edges) do
        local itemKey, from, to = key:match("^(.-)|(.-)>(.*)$")
        if itemKey and edges[edgeKey(itemKey, to, from)] then ok = false end
    end
    loopVerdict.sequence, loopVerdict.ok = state.planSequence, ok
    return ok, ok and nil or "plan_inconsistent"
end

-- ── The settle wait ─────────────────────────────────────────────────────────
--
-- Armed only while a move is in flight, on a private unnamed frame: AceEvent binds one
-- callback per (addon, event), so a fan-out registration would replace Bags.lua's. The
-- handler clears a flag and performs nothing; the next move is the player's.
local settle = nil
local settleFrame = nil
local settleArmed = false

local function disarmSettle()
    if settleFrame and settleArmed and callable(settleFrame.UnregisterEvent) then
        pcall(settleFrame.UnregisterEvent, settleFrame, "ITEM_LOCK_CHANGED")
        pcall(settleFrame.UnregisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    end
    settleArmed = false
end

-- Has every slot the move addressed stopped reporting locked? Asked on the lock
-- transitions and again on the delayed sweep: the client fires the lock transitions
-- first and the sweep last, but a sweep is also what any OTHER bag activity closes, so
-- a sweep counts as this move's only once this reading says its slots are free.
local function locksCleared()
    if settle == nil then return false end
    local api = BBB.Containers.readApi()
    if api == nil then return true end
    local scratch = {}
    for _, cell in ipairs(settle.slots) do
        local record = readSlot(api, cell.bag, cell.slot, scratch)
        if record and record.locked then return false end
    end
    return true
end

-- The one observation both listeners make: the batch reported. Each makes it itself,
-- since the client dispatches one event to two frames in an undocumented order. A
-- closing sweep is this move's report only once the slots it addressed are unlocked:
-- one heard while the stack is still locked would settle an unanswered move as failed.
local function observeSettle(event)
    if settle == nil then return end
    if event == "BAG_UPDATE_DELAYED" or event == "ITEM_LOCK_CHANGED" then
        if locksCleared() then settle.reported = true end
    end
end

local function armSettle(self, prepared, slots)
    settle = {
        taskUid = prepared.taskUid,
        at = serverNow(self),
        slots = slots,
        prepared = prepared,
    }
    if settleFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event)
            observeSettle(event)
        end)
        settleFrame = frame
    end
    if settleArmed then return end
    -- One `pcall` per registration: `RegisterEvent` raises on an event the client
    -- does not publish, and a client with no lock event still settles through the
    -- timeout below rather than holding the button forever.
    pcall(settleFrame.RegisterEvent, settleFrame, "ITEM_LOCK_CHANGED")
    pcall(settleFrame.RegisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    settleArmed = true
end

local function settleDone(self)
    return ActionKit.settleDone(self, settle, BBB.MOVE_SETTLE_SECONDS)
end

-- The move list's run, declared here because the arming question reads it: a run
-- still working through its stacks owns the containers until it ends, and no other
-- confirmation may arm over it. `runIssuing` is the run's own window, the few lines
-- in which it prepares and commits its next stack itself. The run's machinery is
-- below `commit`.
local run = nil
local runIssuing = false

local function runLive()
    return run ~= nil and (run.status == "running" or run.status == "stopping")
end

-- Whether a confirmation may be armed right now. Answers that, and where it is
-- not, the reason word — `slot_locked` while a move is still in flight.
function BBB:MoveArmable()
    if not settleDone(self) then return false, "slot_locked" end
    if runLive() and not runIssuing then return false, "slot_locked" end
    return true
end

--- The move still in flight, or nil. A read, and the only route a surface has to
--- the outstanding attempt's own facts.
function BBB:MovePending()
    if settle == nil then return nil end
    return {
        taskUid = settle.taskUid,
        reported = settle.reported and true or false,
        timedOut = settle.timedOut and true or false,
    }
end

-- ── The session latch ───────────────────────────────────────────────────────
--
-- Per session and per client; the registry persists the matching mechanism degrade so
-- the surface offers guided manual rather than a button that does nothing.
local latched = false

--- Clear the latch. The "try the button again" affordance, and nothing else.
function BBB:MoveClearLatch()
    latched = false
    return true
end

local function latch(self, reason)
    latched = true
    ActionKit.degrade(self, "move", reason)
end

-- ── Receipts ────────────────────────────────────────────────────────────────

local receipt = ActionKit.receipt

-- A receipt about a PLAN task, and never about a local move (`planOrigin`).
local function planReceipt(self, prepared, event, details)
    if not planOrigin(prepared) then return false end
    if not ActionKit.canReportPending(self, prepared.pendingStack or prepared.guidedStack) then return false end
    return receipt(self, event, details)
end

local function blockedReceipt(self, prepared, reason)
    if prepared == nil or not planOrigin(prepared) then return false end
    return ActionKit.blockedReceipt(self, prepared.taskUid, prepared.taskRevision,
        BBB.MOVE_WIRE_REASONS[reason] or reason)
end

-- ── describe: capability only ───────────────────────────────────────────────

--- What this family can do on this client right now. Pure client reads, never a
--- number and never a server request, so `/bbb verify` and an idle panel may call
--- it at any time.
function BBB:MoveDescribe()
    self:MoveEnsureAdapter()
    if not callable(self.ActionFamilyEnabled) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, "move")
    if not ok or enabled ~= true then
        return { available = false, reason = "kill_switch_off", generation = "n/a" }
    end
    if type(BBB.Containers) ~= "table" or not callable(BBB.Containers.ParseItemLink) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if BBB.Containers.readApi() == nil then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── dryRun: the idle verdict, as a closed code ──────────────────────────────

--- The idle verdict for a task. Local reads only — no server request, no protected
--- call, no commit — and it answers a member of `BBB.ACTION_DRY_RUN_CODES`, never
--- a number: a verdict carrying a figure would make an idle panel a price surface.
function BBB:MoveDryRun(task)
    local uid = type(task) == "table" and task.taskUid or task
    if type(uid) ~= "string" then return "no_task" end
    local row = self:MoveDescribe()
    if not row.available then return "unknown" end
    if latched then return "blocked_protection" end
    if not self:MoveArmable() then return "throttled" end

    local action, reason = actionFor(self, uid, "move")
    if action == nil then
        if reason == "house_closed" then return "panel_not_opened" end
        if reason == "plan_stale" then return "revalidation_diff" end
        return "unknown"
    end
    if locallyIgnored(self, action) then return "revalidation_diff" end
    local ok = self:MovePlanVerdict()
    if not ok then return "revalidation_diff" end

    local api = BBB.Containers.readApi()
    local from, fromReason = self:MoveEndpoint(action.from)
    if from == nil then
        if fromReason == "house_closed" then return "panel_not_opened" end
        return "unknown"
    end
    local to, toReason = self:MoveEndpoint(action.to)
    if to == nil then
        if toReason == "house_closed" then return "panel_not_opened" end
        return "unknown"
    end
    local reserved = math.max(0, math.floor(tonumber(action.reservedQty) or 0))
    local qty = math.max(1, math.floor(tonumber(action.qty) or 1))
    local route = planRoute(self, uid, qty, action)
    if route == nil then return "revalidation_diff" end
    local source, take = routeStack(api, from, action.itemKey, route.remaining, reserved)
    if source == nil then return "revalidation_diff" end
    if destinationSlot(api, to, action.itemKey, take, source, source.count > take) == nil then
        return "revalidation_diff"
    end
    return "ready"
end

-- ── The six revalidation inputs ─────────────────────────────────────────────
--
-- ONE function, for `prepare`'s fingerprint and `commit`'s re-derivation: the anchor
-- slot's key, its count less `reservedQty`, its lock, a free destination slot, the plan
-- still answering the task, and the warband bank accepting the item. `request` is
-- `{ taskUid }` for the plan's move and `{ localKey }` for a rule's.
local function revalidate(self, request, previous)
    local action, reason = resolveAction(self, request)
    -- Input 5: the plan (or the rule) still answers this move.
    if action == nil then return refuse(reason, diffFor(reason)) end
    -- The skip list is about task list rows: a rule the player wrote still moves its item.
    if type(request.localKey) ~= "string" and locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end

    local api = BBB.Containers.readApi()
    if api == nil then return refuse("adapter_unsupported") end

    -- The two endpoints refuse differently: a `to` this client cannot address is
    -- `destination_unsupported`, a `from` is `adapter_unsupported` (the player is not
    -- sent looking the wrong way); a shut window is `house_closed` on either side.
    local from, fromReason = self:MoveEndpoint(action.from)
    if from == nil then
        if fromReason == "destination_unsupported" then fromReason = "adapter_unsupported" end
        return refuse(fromReason, diffFor(fromReason))
    end
    local to, toReason = self:MoveEndpoint(action.to)
    if to == nil then return refuse(toReason, diffFor(toReason)) end

    -- `reservedQty` is the floor the source keeps, never a discount on the move: the
    -- compiler's `qty` is already net of it, so the guard is `count − reservedQty >= qty`.
    local qty = math.max(1, math.floor(tonumber(action.qty) or 1))
    local reserved = math.max(0, math.floor(tonumber(action.reservedQty) or 0))

    -- A plan task is a route: it still wants its quantity less what has landed, and one
    -- landed in full refuses as the stale plan it is. A rule's `qty` is already its next
    -- stack's share of the rule's live `want`.
    local route = nil
    if type(request.localKey) ~= "string" then
        route = planRoute(self, request.taskUid, qty, action)
        if route == nil then return refuse("plan_stale", diffFor("plan_stale")) end
    end

    -- Inputs 1, 2 and 3, at the SLOT the confirmation was armed against where there
    -- is one. That order matters: the task's item may still exist elsewhere in the
    -- bag while the slot the player was SHOWN now holds something else, and moving
    -- the other stack is not what they confirmed. Searching first would report that
    -- as "not there" or, worse, silently substitute a neighbouring stack.
    local source
    if previous and previous.source then
        local live = readSlot(api, previous.source.bag, previous.source.slot)
        if live == nil or live.key ~= action.itemKey then
            return refuse("variant_mismatch", diffFor("variant_mismatch", {
                field("item", previous.source.key, live and live.key or nil, "item"),
            }))
        end
        -- Input 3: the slot is not locked. A locked slot is a stack the server has
        -- not finished answering for, and the client refuses a locked item anyway.
        if live.locked then
            return refuse("slot_locked", diffFor("slot_locked", {
                field("qty", previous.source.count, live.count, "qty"),
            }))
        end
        if route ~= nil then
            -- The route moves what the player CONFIRMED from this stack and not a
            -- figure re-chosen inside the click, and the source still keeps its floor
            -- under everything the route wants.
            local take = math.floor(tonumber(previous.qty) or 0)
            if take < 1 then take = math.min(route.remaining, live.count) end
            local free, kept = movableCount(api, from, action.itemKey)
            local room = routeRoom(free, kept, reserved)
            if take <= route.remaining and live.count >= take and room < route.remaining
                and free + kept - reserved >= route.remaining then
                return refuse("player_locked", diffFor("player_locked", {
                    field("item", action.itemKey, action.itemKey, "item"),
                }))
            end
            if take > route.remaining or live.count < take or room < route.remaining then
                return refuse("qty_short", diffFor("qty_short", {
                    field("qty", take, math.max(0, math.min(live.count, room)), "qty"),
                    field("reserved", reserved, reserved, "qty"),
                }))
            end
            qty = take
        elseif live.count - reserved < qty then
            return refuse("qty_short", diffFor("qty_short", {
                field("qty", qty, math.max(0, live.count - reserved), "qty"),
                field("reserved", reserved, reserved, "qty"),
            }))
        end
        source = live
    elseif route ~= nil then
        -- No armed slot yet: the route's next stack. `largest` is there whatever
        -- the route still wants, so a short route refuses with the numbers rather
        -- than with "not there", and names the reservation.
        local found, take, largest, free, kept = routeStack(api, from, action.itemKey,
            route.remaining, reserved)
        if found == nil and kept > 0 and free + kept - reserved >= route.remaining then
            return refuse("player_locked", diffFor("player_locked", {
                field("item", action.itemKey, action.itemKey, "item"),
            }))
        end
        if largest == nil and kept == 0 then
            return refuse("item_absent",
                diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
        end
        if found == nil then
            return refuse("qty_short", diffFor("qty_short", {
                field("qty", route.remaining, math.max(0, routeRoom(free, kept, reserved)), "qty"),
                field("reserved", reserved, reserved, "qty"),
            }))
        end
        if found.locked then
            return refuse("slot_locked", diffFor("slot_locked", {
                field("qty", found.count, found.count, "qty"),
            }))
        end
        source, qty = found, take
    else
        -- A rule's move with no armed slot yet: the largest stack that can satisfy
        -- the move on its own. `seen` is the largest matching stack whatever its
        -- count, so a short stack refuses with the numbers rather than with "not
        -- there".
        local found, seen, kept = anchorSlot(api, from, action.itemKey, qty, reserved)
        if found == nil and kept ~= nil and kept.count - reserved >= qty then
            return refuse("player_locked", diffFor("player_locked", {
                field("item", action.itemKey, action.itemKey, "item"),
            }))
        end
        if found == nil then
            if seen == nil and kept == nil then
                return refuse("item_absent",
                    diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
            end
            -- The stack is there and it is short. The refusal NAMES the
            -- reservation, so a player is not told they are short of stock they
            -- can see.
            return refuse("qty_short", diffFor("qty_short", {
                field("qty", qty, math.max(0, (seen and seen.count or 0) - reserved), "qty"),
                field("reserved", reserved, reserved, "qty"),
            }))
        end
        if found.locked then
            return refuse("slot_locked", diffFor("slot_locked", {
                field("qty", found.count, found.count, "qty"),
            }))
        end
        source = found
    end

    -- Input 6, for a warband destination only, one code for every way it fails (the
    -- player's fix is the same): without it the client bounces the item with no reason
    -- code and the receipt claims a move that never happened.
    if action.to == "warband_bank" then
        local allowed, why = self:MoveWarbandAllows(action, source)
        if not allowed then
            return refuse("destination_rejects_item",
                diffFor("destination_rejects_item", { field("item", why, why, "text") }))
        end
    end

    -- A merge onto a stack held since the arm is the lock's refusal, never a full bag:
    -- the re-chosen destination below would skip it and answer destination_full.
    local shown = previous and previous.destination or nil
    if type(shown) == "table" and not shown.free
        and BBB.Containers.playerHeld(shown.bag, shown.slot) then
        return refuse("player_locked", diffFor("player_locked", {
            field("item", action.itemKey, action.itemKey, "item"),
        }))
    end

    -- Input 4: a free slot, or a stack of the same key with room for all of it.
    local split = source.count > qty
    local destination = destinationSlot(api, to, action.itemKey, qty, source, split)
    if destination == nil then
        return refuse("destination_full", diffFor("destination_full", {
            field("qty", qty, 0, "qty"),
        }))
    end

    return {
        action = action,
        api = api,
        from = from,
        to = to,
        qty = qty,
        reservedQty = reserved,
        itemKey = action.itemKey,
        source = source,
        destination = destination,
        split = split,
        route = route,
    }
end

-- Whether the account-wide bank accepts this item, and why not: `bind_unverified` (the
-- bind class is a server inference, not a fact to move on), `call_absent` (the failure
-- it guards is silent, so an absent call refuses) or `client_refused`.
function BBB:MoveWarbandAllows(action, source)
    if type(action) == "table" and action.bindUnverified == true then
        return false, "bind_unverified"
    end
    local bank = _G.C_Bank
    if type(bank) ~= "table" or not callable(bank.IsItemAllowedInBankType) then
        return false, "call_absent"
    end
    -- The namespace's type at both depths, like the `_G.C_Bank` read two lines up.
    local bankEnum = _G.Enum
    local bankTypes = type(bankEnum) == "table" and bankEnum.BankType or nil
    local bankType = type(bankTypes) == "table" and bankTypes.Account or nil
    if bankType == nil then return false, "call_absent" end
    local location = _G.ItemLocation
    if type(location) ~= "table" or not callable(location.CreateFromBagAndSlot) then
        return false, "call_absent"
    end
    -- A static METHOD defined with a colon on every branch (Blizzard_ObjectAPI's
    -- ItemLocation.lua): the table goes in as `self`, or the bag lands in `self` and
    -- the handle names the wrong slot.
    local okHandle, handle = guarded(location.CreateFromBagAndSlot, location,
        source.bag, source.slot)
    if not okHandle or handle == nil then return false, "call_absent" end
    local ok, allowed = guarded(bank.IsItemAllowedInBankType, bankType, handle)
    if not ok then return false, "call_absent" end
    if allowed ~= true then return false, "client_refused" end
    return true
end

-- ── prepare: the full live revalidation ─────────────────────────────────────

-- Everything a confirmation needs. Reads only; `MoveCommit` runs the same six checks
-- again inside the click. `request` is `{ taskUid, taskRevision? }` for the plan's move
-- or `{ localKey }` for a warehouse rule's. Answers the prepared record, or a
-- `BBB.MOVE_REFUSALS` / `BBB.MOVE_LOCAL_REFUSALS` member and, where an input moved, the
-- diff. A local record carries `origin = "local"`, its `localKey` and the rule's `want`,
-- and no plan sequence or task; a plan record's `qty` is this stack's, and
-- `requestedQty` and `remaining` are its task's route.
local function prepareMove(self, request)
    local localKey = type(request) == "table" and request.localKey or nil
    local uid = type(request) == "table" and request.taskUid or request
    if type(localKey) ~= "string" and type(uid) ~= "string" then
        return refuse("validation_failed")
    end
    local row = self:MoveDescribe()
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat("closed") then return refuse("in_combat", diffFor("in_combat")) end
    if not self:MoveArmable() then
        return refuse("slot_locked", diffFor("slot_locked"))
    end
    if type(localKey) == "string" then
        local resolved, reason, diff = revalidate(self, { localKey = localKey }, nil)
        if resolved == nil then return nil, reason, diff end
        return {
            origin = "local",
            localKey = localKey,
            want = math.max(0, math.floor(tonumber(resolved.action.want) or resolved.qty)),
            itemKey = resolved.itemKey,
            qty = resolved.qty,
            reservedQty = resolved.reservedQty,
            from = resolved.action.from,
            to = resolved.action.to,
            source = { bag = resolved.source.bag, slot = resolved.source.slot,
                       count = resolved.source.count, key = resolved.source.key },
            destination = { bag = resolved.destination.bag, slot = resolved.destination.slot,
                            free = resolved.destination.free,
                            key = resolved.destination.key,
                            count = resolved.destination.count },
            split = resolved.split,
            before = {
                source = endpointCount(resolved.api, resolved.from, resolved.itemKey),
                destination = endpointCount(resolved.api, resolved.to, resolved.itemKey),
            },
        }
    end
    local consistent, loopReason = self:MovePlanVerdict()
    if not consistent then
        return refuse(loopReason, diffFor(loopReason))
    end

    local resolved, reason, diff = revalidate(self, { taskUid = uid }, nil)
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

    if not resolveKeptStacks(self, nil, resolved.itemKey, true)
        or not progressSlot(self, uid, task and task.revision, beforeDrag) then
        return refuse("slot_locked", diffFor("slot_locked"))
    end
    local stamps = state and self:WorkflowReceiptStamps(uid) or {}
    return {
        taskUid = uid,
        taskRevision = task and task.revision or nil,
        plannedQty = plannedQty(task),
        guidedStack = ActionKit.stampPending(self, {}, resolved.route.total),
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        itemKey = resolved.itemKey,
        qty = resolved.qty,
        -- The route this stack belongs to: the task's own quantity, and what it still
        -- wanted before this stack.
        requestedQty = resolved.route and resolved.route.total or nil,
        remaining = resolved.route and resolved.route.remaining or nil,
        reservedQty = resolved.reservedQty,
        from = resolved.action.from,
        to = resolved.action.to,
        moveUid = resolved.action.moveUid,
        source = { bag = resolved.source.bag, slot = resolved.source.slot,
                   count = resolved.source.count, key = resolved.source.key },
        destination = { bag = resolved.destination.bag, slot = resolved.destination.slot,
                        free = resolved.destination.free,
                        key = resolved.destination.key,
                        count = resolved.destination.count },
        split = resolved.split,
        before = {
            source = endpointCount(resolved.api, resolved.from, resolved.itemKey),
            destination = endpointCount(resolved.api, resolved.to, resolved.itemKey),
        },
    }
end

function BBB:MovePrepare(request)
    return inReadScope(prepareMove, self, request)
end

-- With the bank shut a move out of the bags is judged on the bags alone, where every lock
-- stands: the stacks not held fall short of what the route still wants and the held ones
-- would make it up.
local function heldOnlyInBags(self, taskUid)
    if not callable(self.WorkflowTaskIdentity) then return false end
    local ok, identity = pcall(self.WorkflowTaskIdentity, self, taskUid)
    if not ok or type(identity) ~= "table" or identity.from ~= "bags"
        or type(identity.itemKey) ~= "string" then
        return false
    end
    local api = BBB.Containers.readApi()
    local bags = self:MoveEndpoint("bags")
    if api == nil or bags == nil then return false end
    local route = planRoute(self, taskUid, math.max(1, math.floor(tonumber(identity.qty) or 1)),
        actionFor(self, taskUid, "move"))
    if route == nil then return false end
    local free, kept = movableCount(api, bags, identity.itemKey)
    return kept > 0 and free < route.remaining and free + kept >= route.remaining
end

local function heldOnly(self, taskUids)
    local out = {}
    for _, taskUid in ipairs(taskUids) do
        if type(taskUid) == "string" then
            local _, reason = prepareMove(self, { taskUid = taskUid })
            if reason == "player_locked"
                or (reason == "house_closed" and heldOnlyInBags(self, taskUid)) then
                out[taskUid] = true
            end
        end
    end
    return out
end

--- Whether the lock alone refuses a plan move: the stacks not held cannot cover its
--- route, read on the bags alone while the bank is shut. The Warehouse list reads it and
--- leaves the row out. Given a list of task uids, the set of those it refuses, every route
--- read over one walk.
function BBB:MoveHeldOnly(taskUid)
    if type(taskUid) == "table" then return inReadScope(heldOnly, self, taskUid) end
    if type(taskUid) ~= "string" then return false end
    return inReadScope(heldOnly, self, { taskUid })[taskUid] == true
end

-- ── commit: the one place a container write is reachable ────────────────────

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return ActionKit.commitRefusal(prepared, reason, diff or diffFor(reason), "moved", latched)
end

-- Only OUR call's refusal latches the family (ActionKit.refusalVerdict).
local refusalVerdict = ActionKit.refusalVerdict

-- THE ONE FUNCTION IN THIS FILE THAT NAMES A CONTAINER WRITE, and it is named
-- `commit` because that is the only frame the shipped movement guard admits one
-- in. Everything above prepares this call and everything below observes it.
local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    if planOrigin(prepared) then
        local current = ActionKit.planStamps(self, prepared.taskUid)
        if not ActionKit.sameGeneration(self, prepared.guidedStack) or not current
            or current.taskRevision ~= prepared.taskRevision or current.planSequence ~= prepared.planSequence
            or current.deviceRef ~= prepared.deviceRef then
            return ActionKit.commitRefusal(prepared, "plan_stale", diffFor("plan_stale"), "moved", latched)
        end
    end
    -- The kill switches, first and every time. A family switched off between the
    -- arm and the click performs nothing, and the receipt says which switch it was.
    local row = self:MoveDescribe()
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat("closed") then return commitRefusal(self, prepared, "in_combat") end
    if not self:MoveArmable() then return commitRefusal(self, prepared, "slot_locked") end
    local request
    if prepared.origin == "local" then
        -- A rule's move is not the plan's, so the plan's loop check has nothing to
        -- say about it: a rule moves each item one way (Warehouse.lua).
        request = { localKey = prepared.localKey }
    else
        local consistent, loopReason = self:MovePlanVerdict()
        if not consistent then return commitRefusal(self, prepared, loopReason) end
        request = { taskUid = prepared.taskUid }
    end

    local resolved, reason, diff = revalidate(self, request, prepared)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end

    -- The destination the player was shown, re-checked rather than re-chosen: a
    -- slot that filled between the arm and the click is a difference to show, not
    -- a neighbouring slot to substitute.
    local live, liveUnreadable = readSlot(resolved.api, prepared.destination.bag,
        prepared.destination.slot)
    if prepared.destination.free and (live ~= nil or liveUnreadable) then
        return commitRefusal(self, prepared, "destination_full",
            diffFor("destination_full", { field("qty", resolved.qty, 0, "qty") }))
    end
    if live ~= nil and live.locked then
        return commitRefusal(self, prepared, "slot_locked",
            diffFor("slot_locked", { field("qty", resolved.qty, 0, "qty") }))
    end

    -- A merge destination is a specific stack, so its occupant's key and room are
    -- re-checked: a replaced stack would be swapped, and an overgrown one would strand
    -- the remainder while the result reported the whole quantity moved.
    if not prepared.destination.free then
        local liveKey = live and live.key or nil
        if liveKey ~= prepared.destination.key then
            return commitRefusal(self, prepared, "variant_mismatch",
                diffFor("variant_mismatch", {
                    field("item", prepared.destination.key, liveKey, "item"),
                }))
        end
        -- Re-read the ceiling from the LIVE slot rather than carrying the prepared
        -- one: the room is the item's fact and this is the final revalidation. An
        -- unreadable ceiling refuses, which is the same fail-closed direction
        -- `destinationSlot` takes when the item data will not answer at all.
        local ceiling = stackCeiling(live.link)
        if ceiling == nil or live.count + resolved.qty > ceiling then
            return commitRefusal(self, prepared, "destination_full",
                diffFor("destination_full", {
                    field("qty", prepared.destination.count, live.count, "qty"),
                }))
        end
    end

    -- Neither the stack picked up nor a stack it would merge into may be one the player
    -- holds.
    if BBB.Containers.playerHeld(resolved.source.bag, resolved.source.slot)
        or (not prepared.destination.free and BBB.Containers.playerHeld(
            prepared.destination.bag, prepared.destination.slot)) then
        return commitRefusal(self, prepared, "player_locked")
    end

    -- The cursor has to be empty before a pickup: a cursor already holding
    -- something means the next drop places THAT, and the stack this task named
    -- never moves. It is the PLAYER's item and nothing here puts it back, so the
    -- refusal is `cursor_busy` — `cursor_stuck`'s sentence says the cursor was
    -- cleared, which is true only of the post-pickup check below. A spell waiting
    -- for its target counts too: the client would cast it on the stack picked up.
    local okHeld, carriedKind = guarded(_G.GetCursorInfo)
    if (okHeld and carriedKind ~= nil) or BBB.Containers.cursorVerdict() == "cursor_busy" then
        return commitRefusal(self, prepared, "cursor_busy")
    end

    -- The WRITE pair, resolved here and nowhere else. Selected by callability on
    -- the same namespace the reads came from, so one client shape cannot answer its
    -- reads modern and its writes pre-10.0.
    local api = resolved.api
    local pickup, split, call
    if api.modern then
        local ns = _G.C_Container
        pickup, split = ns.PickupContainerItem, ns.SplitContainerItem
        call = resolved.split and "C_Container.SplitContainerItem"
            or "C_Container.PickupContainerItem"
    else
        pickup, split = _G.PickupContainerItem, _G.SplitContainerItem
        call = resolved.split and "SplitContainerItem" or "PickupContainerItem"
    end
    if not callable(pickup) then
        return commitRefusal(self, prepared, "adapter_unsupported")
    end
    if resolved.split and not callable(split) then
        return commitRefusal(self, prepared, "adapter_unsupported")
    end

    -- Resolve earlier attempts before this move can change the same counts.
    if not resolveKeptStacks(self, nil, resolved.itemKey) then
        return commitRefusal(self, prepared, "slot_locked")
    end
    local entry, progressKey
    if planOrigin(prepared) and resolved.route ~= nil then
        progressKey = progressSlot(self, prepared.taskUid, prepared.taskRevision)
        if progressKey == nil then return commitRefusal(self, prepared, "slot_locked") end
        local pending = ActionKit.stampPending(self, {
            qty = resolved.qty,
            key = resolved.itemKey,
            from = resolved.action.from,
            to = resolved.action.to,
            source = endpointCount(api, resolved.from, resolved.itemKey),
            destination = endpointCount(api, resolved.to, resolved.itemKey),
            bag = resolved.source.bag,
            slot = resolved.source.slot,
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
        }, prepared.requestedQty)
        entry = beginStack(self, prepared, pending)
        prepared.pendingStack, prepared.moveEntry = pending, entry
    end

    planReceipt(self, prepared, "action_attempted", {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
    })

    local token = nil
    if callable(self.ArmWorkflowAction) then
        local okToken, armed = pcall(self.ArmWorkflowAction, self, prepared.taskUid, call)
        if okToken then token = armed end
    end

    -- The call chain: whole stack is a pickup, a partial is a split, and both end
    -- in the drop. Two calls, one confirmation, one stack. Every read after them is live.
    readScope = nil
    if resolved.split then
        guarded(split, resolved.source.bag, resolved.source.slot, resolved.qty)
    else
        guarded(pickup, resolved.source.bag, resolved.source.slot)
    end

    local refused = refusalVerdict(self, token)
    if refused then
        if callable(self.DisarmWorkflowAction) then
            pcall(self.DisarmWorkflowAction, self, token)
        end
        latch(self, refused)
        if callable(_G.ClearCursor) then guarded(_G.ClearCursor) end
        planReceipt(self, prepared, "action_result_observed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            payload = { result = "failed", progress = { qty = 0 } },
            reasonCode = "client_error",
        })
        return commitRefusal(self, prepared, refused)
    end

    -- Did the pickup actually take? A cursor the client never filled means the
    -- drop below would place nothing, and reporting that as a move is the silent
    -- failure the whole observation half exists to prevent.
    local carried
    if callable(_G.GetCursorInfo) then
        local okCursor, kind = guarded(_G.GetCursorInfo)
        carried = okCursor and kind ~= nil
    else
        local after = BBB.Containers.readSlot(api, resolved.source.bag, resolved.source.slot)
        carried = after ~= nil and after.locked
    end
    if not carried then
        if callable(self.DisarmWorkflowAction) then
            pcall(self.DisarmWorkflowAction, self, token)
        end
        planReceipt(self, prepared, "action_result_observed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            payload = { result = "failed", progress = { qty = 0 } },
            reasonCode = "client_error",
        })
        return commitRefusal(self, prepared, "client_refused")
    end

    guarded(pickup, prepared.destination.bag, prepared.destination.slot)

    local stuck = false
    if callable(_G.GetCursorInfo) then
        local okCursor, kind = guarded(_G.GetCursorInfo)
        stuck = okCursor and kind ~= nil
    end
    if stuck and callable(_G.ClearCursor) then guarded(_G.ClearCursor) end
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end

    armSettle(self, prepared, {
        { bag = resolved.source.bag, slot = resolved.source.slot },
        { bag = prepared.destination.bag, slot = prepared.destination.slot },
    })

    if stuck then
        return commitRefusal(self, prepared, "cursor_stuck")
    end
    if entry ~= nil then
        writeProgress(self, prepared.taskUid, entry, progressKey)
        if callable(self.AddEventListener) then
            pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnMoveLogout")
        end
    end
    return {
        ok = true,
        taskUid = prepared.taskUid,
        moved = resolved.qty,
        call = call,
        refusal = nil,
    }
end

-- Perform ONE move, from a real `OnClick` only: no timer, event or OnUpdate in this file
-- reaches it. Re-runs all six inputs first and stops on any difference with zero
-- container calls. Answers `{ ok, taskUid, moved, call, refusal, guided }`.
function BBB:MoveCommit(prepared)
    return inReadScope(commit, self, prepared)
end

-- ── The click that reaches it ───────────────────────────────────────────────

--- Bind a confirm control to this family's commit: the surface owns the button's look
--- and arming, this file what its click does. Bound to the commit directly rather than
--- through `BBB:CommitAction`: `move` ships `player-executes`, so the registry refuses
--- its arm, and the settle wait is what holds a second move. `context.onResult`, when
--- present, is handed the click's answer (a client ignores an OnClick's return).
function BBB:MoveBindCommit(button, context)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = BBB:MoveCommit(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- ── The move list: ONE press, each next stack on the last one's settle ───────
--
-- At the bank one press runs the whole move list, a continuation beside the item lock's
-- put-back, because a container move needs no hardware event of its own. It keeps the
-- per-stack press's rules: one move at a time (the next is prepared and committed only
-- after the last batch reported), no timer (it advances only on ITEM_LOCK_CHANGED /
-- BAG_UPDATE_DELAYED on a private frame, and a client gone quiet leaves it waiting), and
-- a stop on any change (each stack is prepared afresh and compared with what the press
-- reviewed). `startRun` is reachable only from the OnClick `MoveRunBindCommit` installs,
-- and a refused stack latches the family inside `commit` and ends the run.
local RUN_EVENTS = { "ITEM_LOCK_CHANGED", "BAG_UPDATE_DELAYED", "BANKFRAME_CLOSED",
    "PLAYER_REGEN_DISABLED" }
local runFrame = nil
local runRegistered = false
local observeRun -- the run frame's handler, defined below `startRun`

-- The run as a reader sees it: a copy, never the live table.
local function runSnapshot()
    if run == nil then return nil end
    local steps = {}
    for i, step in ipairs(run.steps) do
        steps[i] = { key = step.key, itemKey = step.itemKey, from = step.from, to = step.to,
            qty = step.qty, stacks = step.stacks, remaining = step.remaining,
            origin = step.origin }
    end
    return {
        status = run.status, reason = run.reason, diff = run.diff,
        index = run.index, steps = steps, moved = run.moved, stacks = run.stacks,
        completed = run.completed, wanted = run.wanted,
    }
end

local function tell(callback, ...)
    if callable(callback) then pcall(callback, ...) end
end

local function registerRun(on)
    if runFrame == nil then
        if not callable(_G.CreateFrame) then return false end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return false end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then
            return false
        end
        frame:SetScript("OnEvent", function(_frame, event)
            inReadScope(observeRun, BBB, event)
        end)
        runFrame = frame
    end
    if on and not runRegistered then
        for _, event in ipairs(RUN_EVENTS) do pcall(runFrame.RegisterEvent, runFrame, event) end
        runRegistered = true
    elseif not on and runRegistered then
        if callable(runFrame.UnregisterEvent) then
            for _, event in ipairs(RUN_EVENTS) do
                pcall(runFrame.UnregisterEvent, runFrame, event)
            end
        end
        runRegistered = false
    end
    return true
end

-- End the run, once, and say so to the press that began it.
local function endRun(status, reason, diff)
    if not runLive() then return false end
    run.status, run.reason, run.diff = status, reason, diff
    registerRun(false)
    tell(run.onEnd, runSnapshot())
    return true
end

-- The request a step is prepared from: the rule's move by key, the plan's by uid.
local function stepRequest(step)
    if step.localKey ~= nil then return { localKey = step.localKey } end
    return { taskUid = step.taskUid }
end

-- What moved between the list the player reviewed and the move the step now
-- prepares, or nil. Every step is compared on how many it still WANTS along its
-- route — the reviewed figure less what this run has already moved — because that is
-- the number the player agreed to: a rule's live `want`, and a plan task's quantity
-- less what has landed (`remaining`; a record without one is a single stack).
local function stepDrift(step, prepared)
    if prepared.itemKey ~= step.itemKey then
        return diffFor("variant_mismatch", { field("item", step.itemKey, prepared.itemKey, "item") })
    end
    if prepared.from ~= step.from or prepared.to ~= step.to then
        return diffFor("plan_stale")
    end
    local now
    if step.localKey ~= nil then
        now = prepared.want
    else
        now = prepared.remaining or prepared.qty
    end
    if now ~= step.remaining then
        return diffFor("qty_short", { field("qty", step.remaining, now, "qty") })
    end
    return nil
end

-- Prepare, check and commit the current step's next stack. Answers the commit's own
-- answer, or a refusal answer where the step could not go.
local function issue(self)
    local step = run.steps[run.index]
    runIssuing = true
    local prepared, reason, diff = self:MovePrepare(stepRequest(step))
    runIssuing = false
    if prepared == nil then
        endRun("stopped", reason, diff)
        return { ok = false, moved = 0, refusal = { reason = reason, diff = diff } }
    end
    local drift = stepDrift(step, prepared)
    if drift ~= nil then
        endRun("stopped", "revalidation_diff", drift)
        return { ok = false, moved = 0, refusal = { reason = "revalidation_diff", diff = drift } }
    end
    runIssuing = true
    -- Through the one public commit, the same door every press uses.
    local okCommit, answer = pcall(self.MoveCommit, self, prepared)
    runIssuing = false
    if not okCommit then answer = nil end
    if type(answer) ~= "table" or answer.ok ~= true then
        local refusal = type(answer) == "table" and answer.refusal or nil
        endRun("stopped", refusal and refusal.reason or "client_refused",
            refusal and refusal.diff or nil)
        return answer
    end
    run.current = prepared
    run.reported = false
    tell(run.onStep, runSnapshot())
    return answer
end

-- The one path that begins a run, and it is reached only from the OnClick below.
local function startRun(self, context)
    if runLive() then
        return { ok = false, moved = 0, refusal = { reason = "run_active",
            diff = diffFor("run_active") } }
    end
    local steps = {}
    for _, step in ipairs(type(context.steps) == "table" and context.steps or {}) do
        if type(step) == "table" and type(step.itemKey) == "string"
            and (type(step.localKey) == "string" or type(step.taskUid) == "string") then
            local qty = math.max(0, math.floor(tonumber(step.qty) or 0))
            if qty > 0 then
                -- How many stacks the reviewed row said it was, so a surface counts the
                -- run's steps as the player reviewed them. Display only.
                local stacks = math.floor(tonumber(step.stacks) or 1)
                steps[#steps + 1] = {
                    key = step.key, localKey = step.localKey, taskUid = step.taskUid,
                    itemKey = step.itemKey, from = step.from, to = step.to,
                    qty = qty, stacks = stacks >= 1 and stacks or 1, remaining = qty,
                    origin = type(step.localKey) == "string" and "local" or "plan",
                }
            end
        end
    end
    if #steps == 0 then
        return { ok = false, moved = 0, refusal = { reason = "rule_satisfied",
            diff = diffFor("rule_satisfied") } }
    end
    local wanted = 0
    for _, step in ipairs(steps) do wanted = wanted + step.qty end
    run = {
        status = "running", steps = steps, index = 1, moved = 0, stacks = 0,
        completed = 0, wanted = wanted,
        onStep = context.onStep, onEnd = context.onEnd,
    }
    registerRun(true)
    return issue(self)
end

--- Bind a press to the move list. The surface owns the press's look and its
--- review; this file owns what its click DOES: begin the run, commit the first
--- stack inside that click, and continue on each stack's own settle.
---
--- `context.steps` is the list the player REVIEWED, in order: each
--- `{ key, itemKey, from, to, qty, stacks?, localKey | taskUid }`, where `qty` is how
--- many that row moves in all: a rule's route, or what a plan task still wants
--- (`BBB:MoveProgress`), and `stacks` how many stacks the row said that was (display
--- only).
--- `context.onResult(answer)` hears the click's own answer (the first stack's
--- commit), `context.onStep(state)` each stack issued and settled, and
--- `context.onEnd(state)` the run's end: `status` "done" or "stopped", and a stop's
--- `reason` word and `diff`.
function BBB:MoveRunBindCommit(button, context)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = startRun(BBB, context)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

--- The run, as it stands: nil before the first one, then its last state — `status`
--- ("running", "stopping", "done", "stopped"), how many stacks and items moved, the
--- step it is on, and a stop's reason and difference.
function BBB:MoveRunState()
    return runSnapshot()
end

--- The player's own Stop. The stack already with the game still lands and is
--- recorded; nothing after it is issued. Answers whether there was a run to stop.
function BBB:MoveRunStop()
    if run == nil or run.status ~= "running" then return false end
    if run.current == nil then return endRun("stopped", "player_stopped") end
    run.status = "stopping"
    return true
end

-- The run's observation: the handler its private frame calls, and nothing else
-- calls it. It settles the stack in flight once the client has reported it, and only
-- then — while a click began this run and nothing has stopped it — prepares and
-- commits the next. A file-local, so no other file can reach it: the suite drives it
-- exactly as the client does, by firing the events.
observeRun = function(self, event)
    if not runLive() then return false end
    observeSettle(event)
    -- A shut bank is remembered: the stack in flight can no longer be read back out
    -- of it, and the sentence the run ends on is "open your bank", not "unknown".
    if event == "BANKFRAME_CLOSED" then run.bankClosed = true end
    -- The client reports a stack's LOCK inside the very call that moved it: an event
    -- heard while the run is issuing is its own move starting, never a settle.
    if runIssuing then return false end
    -- A stack's report is the end of its own sweep: BAG_UPDATE_DELAYED with every slot it
    -- touched unlocked again. A stack issued inside one sweep's events is followed in the
    -- same dispatch by the rest of that sweep, which must not settle it; the client holds
    -- the stack's own slots locked until the server has answered for them.
    if run.current ~= nil then
        if event == "BAG_UPDATE_DELAYED" and locksCleared() then run.reported = true end
        -- The run's own reading is the one it settles on, and the settle wait is told
        -- so, since another listener may have marked it off the previous sweep.
        if run.reported and settle ~= nil then settle.reported = true end
    end
    -- Combat ends the run: nothing more is issued, and the stack already with the
    -- game is still settled and counted below.
    if event == "PLAYER_REGEN_DISABLED" or inCombat("closed") then
        if run.status ~= "stopping" then
            run.status = "stopping"
            run.reason = "in_combat"
        end
        if run.current == nil then return endRun("stopped", run.reason) end
    end
    local current = run.current
    if current ~= nil then
        if not run.reported and not settleDone(self) then return false end
        if not run.reported and settle ~= nil and not settle.timedOut then return false end
        run.current = nil
        local outcome, detail = self:MoveSettleOutcome(current)
        local moved = math.max(0, math.floor(tonumber(detail and detail.moved) or 0))
        if outcome ~= "confirmed" then
            if run.bankClosed then return endRun("stopped", "house_closed") end
            return endRun("stopped", outcome == "failed" and "client_refused" or "unknown")
        end
        local step = run.steps[run.index]
        run.moved = run.moved + moved
        run.stacks = run.stacks + 1
        -- A rule's route and a plan task's alike run until they want nothing more:
        -- the site sends a plan task as one route over as many stacks as it takes.
        step.remaining = math.max(0, step.remaining - moved)
        if step.remaining <= 0 then
            run.completed = run.completed + 1
            run.index = run.index + 1
        end
        tell(run.onStep, runSnapshot())
    end
    if run.status == "stopping" then
        return endRun("stopped", run.reason or "player_stopped")
    end
    if run.index > #run.steps then return endRun("done") end
    -- A shut bank ends the run before anything else is asked of it, with the
    -- sentence the step would have given.
    if event == "BANKFRAME_CLOSED" then return endRun("stopped", "house_closed") end
    issue(self)
    return true
end

-- ── observe: what the client actually did ───────────────────────────────────

-- The outcome of the move `prepared` named, by bag diff of both endpoints against the
-- readings `prepare` took: a move publishes no success event. `unknown` while the client
-- settles is not failure. The only state touched is the settle wait's read-time expiry.
-- Answers a `BBB.MOVE_OUTCOMES` member and `{ moved, sourceDelta, destinationDelta }`.
local function observeMove(self, prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = BBB.Containers.readApi()
    if api == nil then return "unknown" end
    local from = self:MoveEndpoint(prepared.from)
    local to = self:MoveEndpoint(prepared.to)
    if from == nil or to == nil then return "unknown" end
    if not settleDone(self) then return "unknown" end

    local sourceNow = endpointCount(api, from, prepared.itemKey)
    local destinationNow = endpointCount(api, to, prepared.itemKey)
    local before = prepared.pendingStack or prepared.before
    if not sourceNow or not destinationNow or not before or not before.source
        or not before.destination then return "unknown" end
    local sourceDelta = before.source - sourceNow
    local destinationDelta = destinationNow - before.destination
    local detail = {
        moved = destinationDelta,
        sourceDelta = sourceDelta,
        destinationDelta = destinationDelta,
    }
    if destinationDelta == prepared.qty and sourceDelta == prepared.qty then
        return "confirmed", detail
    end
    if destinationDelta == 0 and sourceDelta == 0 then
        -- Nothing moved and nothing was refused. `failed` presumes an observed
        -- refusal; this is "the client did nothing and did not say why", which is
        -- a different sentence to the player.
        return settle ~= nil and settle.timedOut and "unknown" or "failed", detail
    end
    return "unknown", detail
end

function BBB:MoveObserve(prepared)
    return inReadScope(observeMove, self, prepared)
end

-- Close the outstanding move and record what the client did. Called by the
-- surface AFTER the settle, never by a timer: the receipt is a statement about a
-- move the player made, and nothing here begins the next one. Answers the outcome
-- word it recorded.
local function settleMove(self, prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local outcome, detail = self:MoveObserve(prepared)
    local attempt = prepared.pendingStack or prepared.guidedStack
    if planOrigin(prepared) and not ActionKit.sameGeneration(self, attempt) then
        if settle and settle.prepared == prepared then
            settle = nil
            disarmSettle()
        end
        return outcome, detail
    end
    -- Still in flight: the window has not closed, so there is nothing to record
    -- yet. Answering here rather than emitting an `unknown` result is what keeps
    -- one confirmation to one result row.
    if outcome == "unknown" and settle ~= nil and not settle.reported
        and not settle.timedOut then
        return outcome, detail
    end
    local moved = detail and math.min(wholeCount(detail.sourceDelta),
        wholeCount(detail.destinationDelta), wholeCount(prepared.qty)) or 0
    local details = {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        payload = { result = outcome, progress = { qty = moved } },
    }
    if outcome == "failed" then details.reasonCode = "interrupted" end
    -- A plan task's running total, and whether this stack is the one that reached it
    -- (the progress block above). The wire keeps `progress_qty = max(stored,
    -- reported)`, so a stack reports the TOTAL after it rather than its own size: two
    -- stacks of 20 reported as "20" and "20" would leave the site at 20. A record with
    -- no route (one built before the route existed) completes on its one stack.
    local reached = outcome == "confirmed"
    local wanted = math.floor(tonumber(prepared.requestedQty) or 0)
    -- A stack the server made only part of: both places moved by the same units, fewer than
    -- the stack, and those landed. Booked as they are, so the route offers the rest.
    local part = outcome == "unknown" and type(detail) == "table"
        and detail.sourceDelta == detail.destinationDelta
        and moved > 0 and moved < (tonumber(prepared.qty) or 0)
    local entry = prepared.moveEntry
    if entry and entry.pending ~= attempt then return outcome, detail end
    if (outcome == "confirmed" or part) and planOrigin(prepared) and wanted > 0 then
        -- A guided move can reach its settle without a successful addon call.
        if not entry then
            if not resolveKeptStacks(self, nil, prepared.itemKey) then return "unknown", detail end
            entry = beginStack(self, prepared, attempt)
            prepared.moveEntry = entry
        end
        local before, reported = bookStack(self, prepared.taskUid, entry, moved, moved)
        writeProgress(self, prepared.taskUid, entry)
        reached = before < wanted and reported >= wanted
        prepared.progress = { qty = entry.qty, requestedQty = wanted }
        details.payload.progress.qty = reported
    elseif outcome == "failed" and entry then
        entry.pending = nil
    end
    planReceipt(self, prepared, "action_result_observed", details)
    -- ONCE, on the stack that reached the task's quantity: a stack short of it is
    -- progress, and one after it is not a second completion.
    if reached then
        planReceipt(self, prepared, "task_completed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
        })
    end
    settle = nil
    disarmSettle()
    return outcome, detail
end

function BBB:MoveSettleOutcome(prepared)
    return inReadScope(settleMove, self, prepared)
end

-- ── A stack the session ends on ─────────────────────────────────────────────

--- PLAYER_LOGOUT, which a /reload fires too, through the Collectors fan-out ahead of the
--- saved-data budget: every kept stack, the one in flight included, is read where its settle no
--- longer can be.
function BBB:OnMoveLogout()
    local prepared = settle ~= nil and settle.prepared or nil
    inReadScope(resolveKeptStacks, self, type(prepared) == "table" and prepared.pendingStack or nil)
end

-- Cold bags may still be arriving. Only stacks carried into this login
-- belong to its first sweep, never a fresh call made before the sweep.
local function onWorldEntered(frame, _, _, reloading)
    pcall(frame.UnregisterEvent, frame, "PLAYER_ENTERING_WORLD")
    local store = progressStore(false)
    if store == nil then return end
    local kept = {}
    for _, entry in pairs(store) do
        if type(entry) == "table" and type(entry.pending) == "table" then kept[entry.pending] = true end
    end
    if not next(kept) then return end
    if BBB.PlainValue(reloading) == true then
        inReadScope(resolveKeptStacks, BBB)
    else
        frame:SetScript("OnEvent", function()
            pcall(frame.UnregisterEvent, frame, "BAG_UPDATE_DELAYED")
            frame:SetScript("OnEvent", nil)
            inReadScope(function(self) resolveKeptStacks(self, nil, nil, false, kept) end, BBB)
        end)
        pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
    end
    if callable(BBB.AddEventListener) then
        pcall(BBB.AddEventListener, BBB, "PLAYER_LOGOUT", "OnMoveLogout")
    end
end

do
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.RegisterEvent)
            and callable(frame.SetScript) then
            frame:SetScript("OnEvent", onWorldEntered)
            pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
        end
    end
end

--- What a plan move task has moved and what it asks for: `{ qty, requestedQty }`, or
--- nil for a task the resident plan does not carry. `qty` counts a stack still in
--- flight or whose settle was lost, as the route itself does. A READ, and the move
--- list's source for how much of a task is still to move whether or not the bank is
--- open to prepare against.
function BBB:MoveProgress(taskUid)
    if type(taskUid) ~= "string" then return nil end
    self:MoveEnsureAdapter()
    local record = taskRecord(self, taskUid)
    if record == nil then return nil end
    local requested = nil
    local action = actionFor(self, taskUid, "move")
    if type(action) == "table" then requested = wholeCount(action.qty) end
    if (requested == nil or requested == 0) and type(record.progress) == "table" then
        requested = wholeCount(record.progress.requestedQty)
    end
    return {
        qty = movedSoFar(taskUid, record, action),
        requestedQty = requested or 0,
    }
end

-- ── The rendered words ──────────────────────────────────────────────────────
--
-- One-line functions because `Locales\enUS.lua` loads after this file; each keeps its
-- literal key beside its fallback, the shape `test_locales.lua`'s scanner reads.

local REFUSAL_TEXT = {
    plan_stale = function()
        return label("MOVE_REFUSAL_PLAN_OUT_OF_DATE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload.")
    end,
    schema_unsupported = function()
        return label("MOVE_REFUSAL_SCHEMA_UNSUPPORTED",
            "the addon does not understand that move yet; update the addon.")
    end,
    validation_failed = function()
        return label("MOVE_REFUSAL_VALIDATION_FAILED",
            "that move failed the addon's checks, so it is not offered.")
    end,
    plan_inconsistent = function()
        return label("MOVE_REFUSAL_PLAN_INCONSISTENT",
            "your task list moves the same item back and forth, so none of its moves will be"
            .. " made.")
    end,
    wrong_realm = function()
        return label("MOVE_REFUSAL_WRONG_REALM", "that move belongs to another realm.")
    end,
    wrong_character = function()
        return label("MOVE_REFUSAL_WRONG_CHARACTER",
            "that move belongs to another character.")
    end,
    adapter_disabled = function()
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("move"))
            or label("MOVE_REFUSAL_ADAPTER_DISABLED", "moving is switched off.")
    end,
    adapter_unsupported = function()
        return label("MOVE_REFUSAL_ADAPTER_UNSUPPORTED",
            "the game does not offer the call this move needs.")
    end,
    in_combat = function()
        return label("MOVE_REFUSAL_IN_COMBAT", "not while you are in combat.")
    end,
    locally_ignored = function()
        return label("MOVE_REFUSAL_LOCALLY_IGNORED", "you asked this addon to skip this item.")
    end,
    player_locked = function()
        return label("ITEM_LOCK_REASON", "Locked")
    end,
    variant_mismatch = function()
        return label("MOVE_REFUSAL_VARIANT_MISMATCH",
            "that slot no longer holds the item this move named.")
    end,
    item_absent = function()
        return label("MOVE_REFUSAL_ITEM_ABSENT", "that item is not where this move expected it.")
    end,
    qty_short = function()
        return label("MOVE_REFUSAL_QTY_SHORT",
            "that stack is too small: moving this many would dip into the amount you keep.")
    end,
    slot_locked = function()
        return label("MOVE_REFUSAL_SLOT_LOCKED",
            "the game is still moving that stack; wait for it to land.")
    end,
    destination_full = function()
        return label("MOVE_REFUSAL_DESTINATION_FULL", "there is no room for it where it is going.")
    end,
    destination_rejects_item = function()
        return label("MOVE_REFUSAL_DESTINATION_REJECTS_ITEM",
            "that bank will not take this item.")
    end,
    destination_unsupported = function()
        return label("MOVE_REFUSAL_DESTINATION_UNSUPPORTED",
            "the game has nowhere of that kind to move it to.")
    end,
    house_closed = function()
        return label("MOVE_REFUSAL_HOUSE_CLOSED", "open your bank to work through this list.")
    end,
    action_forbidden = function()
        return label("MOVE_REFUSAL_ACTION_FORBIDDEN",
            "the game does not let addons do this; drag it yourself and this list updates.")
    end,
    action_blocked = function()
        return label("MOVE_REFUSAL_ACTION_BLOCKED",
            "the game blocked this; drag it yourself and this list updates.")
    end,
    client_refused = function()
        return label("MOVE_REFUSAL_CLIENT_REFUSED", "the game did not pick that stack up.")
    end,
    cursor_busy = function()
        return label("MOVE_REFUSAL_CURSOR_BUSY",
            "your cursor is holding something; put it down, then press again.")
    end,
    cursor_stuck = function()
        return label("MOVE_REFUSAL_CURSOR_STUCK",
            "something was left on your cursor; it has been put back.")
    end,
    revalidation_diff = function()
        return label("MOVE_REFUSAL_REVALIDATION_DIFF",
            "something changed since this was checked; look at the difference first.")
    end,
    -- The two words only a local move answers (`BBB.MOVE_LOCAL_REFUSALS`).
    rule_satisfied = function()
        return label("MOVE_REFUSAL_RULE_SATISFIED",
            "your bags already hold what this rule asks for.")
    end,
    run_active = function()
        return label("MOVE_REFUSAL_RUN_ACTIVE",
            "the move list is still working; let it finish or press Stop.")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a row reading `qty_short` is a typo
--- shipped to a player, and one reading nothing is a typo caught in a test.
function BBB:MoveRefusalText(reason)
    local entry = type(reason) == "string" and REFUSAL_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- What to tell a player whose client refused the call. Guided manual is the
--- shipped fallback rather than an error state: this addon identifies, values,
--- orders and verifies, and the player performs the drag in Blizzard's own UI.
function BBB:MoveGuidedText()
    return label("MOVE_GUIDED_DRAG",
        "drag the stack yourself and this list moves on once the stack is in place.")
end

-- ── The registry entry ──────────────────────────────────────────────────────
--
-- Registered lazily, on the first question asked of this family: the registry is
-- per-session and `RegisterActionAdapter` asserts a nil slot, so a load-time claim would
-- refuse every later registration for it. The entry is thin: this file's own entry
-- points carry the checks, the call chain and the settle.
local registered = {}

--- Register the move family with `Actions.lua` if it is not already there.
--- Idempotent and never raises. Published so `/bbb verify` and the surface can ask
--- for the family's row without performing anything.
function BBB:MoveEnsureAdapter()
    return ActionKit.ensureFamily(self, "move", function()
        return {
            family = "move",
            -- The family's own third vote, under the registry's master and per-family
            -- switches: the logistics surface's kill switch also takes this family
            -- down, because a switched-off surface must not leave a live commit behind.
            enabled = function() return BBB.LOGISTICS_ENABLED ~= false end,
            describe = function() return BBB:MoveDescribe() end,
            dryRun = function(task) return BBB:MoveDryRun(task) end,
            prepare = function(request) return BBB:MovePrepare(request) end,
            -- Nothing is configured on a secure frame for this family: the container
            -- calls are ordinary calls from our own OnClick, so the arm is bookkeeping
            -- the registry owns and this answers that it has nothing of its own to do.
            arm = function() return true end,
            commit = function(prepared) return BBB:MoveCommit(prepared) end,
            observe = function(prepared) return BBB:MoveObserve(prepared) end,
        }
    end, registered)
end
