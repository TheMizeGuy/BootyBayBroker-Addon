-- Moves stacks between the bags and the bank, one at a time. The server answers each move later, so
-- a second one made at once would check old slots and swap stacks. Nothing here runs on a timer:
-- the move list's run starts from a click and goes on only when the client reports each stack.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- How long to wait for the client to report a move.
BBB.MOVE_SETTLE_SECONDS = BBB.MOVE_SETTLE_SECONDS or 10

-- A broken slot count then ends the read instead of freezing the client.
BBB.MOVE_MAX_SLOTS_SCANNED = BBB.MOVE_MAX_SLOTS_SCANNED or 4096

-- A task list holds at most 200 action tasks and 2,000 planned moves.
BBB.MOVE_MAX_EDGES = BBB.MOVE_MAX_EDGES or 2200

-- Each word needs a sentence in `REFUSAL_TEXT` and must be in
-- `BBB.WORKFLOW_RECEIPT_REASON_CODES.task_blocked`, or have a row in `MOVE_WIRE_REASONS`.

local REFUSALS = {
    "plan_stale", "schema_unsupported", "validation_failed", "plan_inconsistent",
    "wrong_realm", "wrong_character",
    "adapter_disabled", "adapter_unsupported", "in_combat", "locally_ignored",
    "player_locked",
    "variant_mismatch", "item_absent", "qty_short", "slot_locked",
    "destination_full", "destination_rejects_item",
    "destination_unsupported", "house_closed",
    -- `cursor_busy`: the player was already holding something, which nothing here puts back.
    -- `cursor_stuck`: our own pickup stayed on the cursor, and the commit puts it back.
    "action_forbidden", "action_blocked", "client_refused", "cursor_busy",
    "cursor_stuck", "revalidation_diff",
}
BBB.MOVE_REFUSALS = REFUSALS

-- Only a move from the player's own rules (Warehouse.lua) answers these. Kept apart because such a
-- move sends no receipt, and `REFUSALS` holds only words a receipt can carry.
BBB.MOVE_LOCAL_REFUSALS = { "rule_satisfied", "run_active" }

-- Words the receipt format lacks, and what is sent instead.
BBB.MOVE_WIRE_REASONS = { cursor_busy = "cursor_stuck", player_locked = "locally_ignored" }

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end
for _, reason in ipairs(BBB.MOVE_LOCAL_REFUSALS) do REFUSAL_SET[reason] = true end

-- `unknown`: the client neither reported the move nor refused it, so the stack may have arrived.
-- Never report that as `failed`.
BBB.MOVE_OUTCOMES = { "confirmed", "failed", "unknown" }

-- No `guild_bank`: a move there is the player's to make by hand, and it is refused with its own
-- word.
BBB.MOVE_PERFORMABLE_ENDPOINTS = { "bags", "bank", "reagent_bank", "warband_bank" }

local PERFORMABLE = {}
for _, name in ipairs(BBB.MOVE_PERFORMABLE_ENDPOINTS) do PERFORMABLE[name] = true end

-- A refusal missing here shows no difference to the player.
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

local function callable(value)
    return type(value) == "function"
end

-- These reads run inside a click handler, where an error would reach Blizzard's own frame code.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return false, nil end
    return true, a, b, c
end

local function refuse(reason, detail)
    -- Catches a new refusal word that was not added to the list.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local diffFor = ActionKit.diffFor(DIFF_OF_REFUSAL)
local field = ActionKit.field

-- Called with "closed", so an unreadable combat state counts as being in combat.
local inCombat = ActionKit.inCombat

-- Without a clock a settle wait never times out, so a button is never armed early.
local serverNow = ActionKit.serverNow

-- ── The places a move can name ──────────────────────────────────────────────
--
-- Only reads here. The calls that move a stack are named inside `commit` alone, which a source
-- check enforces.

-- The reagent bank is container -3, below the floor `Containers.containerIndex` allows.
local REAGENT_BANK_FLOOR = -3

local function boundedIndex(value, floor)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < floor or n > BBB.Containers.MAX_CONTAINER_INDEX then return nil end
    return n
end

-- The warband bank's tabs, or nil where this client has none.
local function warbandContainers()
    local bank = _G.C_Bank
    if type(bank) ~= "table" or not callable(bank.FetchPurchasedBankTabIDs) then
        return nil
    end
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

-- Answers the readable containers, or nil and the refusal: `destination_unsupported` where this
-- client has no such place, `house_closed` where the bank is only shut.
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

    -- A bank container has zero slots until the player opens the bank.
    local readable = {}
    for _, bag in ipairs(containers) do
        if BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED) > 0 then
            readable[#readable + 1] = bag
        end
    end
    if #readable == 0 then return nil, "house_closed" end
    return readable
end

-- Slot reads shared by one public entry, which walks the same containers several times. Safe
-- because nothing moves a slot within one handler except `commit`, which drops the reads first.
-- Callers must not write to a shared record.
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
    -- An unreadable slot is not a free one.
    if held == "unreadable" then return nil, true end
    return held or nil
end

-- Kept here because `xpcall` in Lua 5.1 passes no arguments on.
local scopeEntry = {}

local function runScopeEntry()
    return scopeEntry.fn(scopeEntry.self, scopeEntry.arg)
end

-- `closeReadScope` raises the error again, which would lose the inner frames, so they travel in the
-- message.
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

-- Inside an open scope `fn` simply runs.
local function inReadScope(fn, self, arg)
    if readScope ~= nil then return fn(self, arg) end
    readScope = {}
    scopeEntry.fn, scopeEntry.self, scopeEntry.arg = fn, self, arg
    return closeReadScope(xpcall(runScopeEntry, keepTrace))
end

-- For a rule's move: the largest stack that covers `qty` alone, the largest at all, and the largest
-- the player locked, which is never moved.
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

-- Nil where the item data is not known. Then only a free slot will do, because an overfull merge
-- leaves the rest on the cursor.
local function stackCeiling(link)
    if type(link) ~= "string" then return nil end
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
-- A quiver, a soul, herb or mining bag and Retail's reagent bag take only their own kind, and a
-- drop there leaves the stack on the cursor. A special bag is used only when the match is certain.

-- Bitwise AND, for a client without the `bit` library.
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

-- 0 for an ordinary bag, the client's family bits for a special one, nil where the read raised.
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

-- 0 for an item no special bag takes, nil where the client will not say.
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

-- The only kind Retail's reagent bag takes: the seventeenth value of `GetItemInfo`.
local function craftingReagent(itemId)
    local ns = _G.C_Item
    local getter = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if not callable(getter) or itemId == nil then return nil end
    local answer = { pcall(getter, itemId) }
    if not answer[1] or answer[2] == nil then return nil end
    return answer[18] == true
end

local function bagTakes(bag, key)
    local itemId = type(key) == "string" and tonumber(key:match("^i:(%d+)")) or nil
    if bag == BBB.Containers.reagentBagIndex() then return craftingReagent(itemId) == true end
    local family = containerFamily(bag)
    if family == nil then return false end
    if family == 0 then return true end
    local kind = itemFamily(itemId)
    return kind ~= nil and kind > 0 and band(kind, family) ~= 0
end

--- For a press that must find room before it acts (DestroyLocal.lua).
function BBB.MoveBagTakes(bag, itemId) return bagTakes(bag, "i:" .. tostring(itemId)) == true end

-- A free slot, else a stack of the same key with room for all of it. A split needs a free slot
-- (`requireFree`). A merge answers the stack's `key` and `count` too, so the click can check that
-- it is still the same stack.
local function destinationSlot(api, containers, key, qty, exclude, requireFree)
    local merge
    local scratch = {}
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.MOVE_MAX_SLOTS_SCANNED)
        -- Asked once per bag, and only when it has a free slot.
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

-- Nil where a slot or its link cannot be read: that must not look like a stack that left.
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

-- Units in unlocked stacks, then units in stacks the player locked.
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

-- Locked units stay put, so they count toward the amount to keep and never toward the move.
local function routeRoom(free, kept, reserved)
    return math.min(free, free + kept - reserved)
end

--- Totals per variant key and per base item id, and the empty slots; nil and the refusal where the
--- place cannot be read. Warehouse.lua's rules use it.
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

local planState = ActionKit.planState
local actionFor = ActionKit.actionFor
local locallyIgnored = ActionKit.locallyIgnored
local taskRecord = ActionKit.taskRecord

-- ── What a task's move has already moved, kept across a reload ─────────────
--
-- The website may revise a task before it hears the last result. The count carries over only for
-- the same task and route.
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

-- Nil where no task list is loaded.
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

-- An older task list can drop a route and a later one bring it back, so many are kept. A stack
-- still in flight is never dropped to make room.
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

-- Entries from an older build lack what the task list had already counted. Capped at the request,
-- because the list may include this stack by now.
local function localTotal(self, uid, entry, record, planned, added)
    local legacy = keylessAction(self, uid, entry, record and record.revision)
    if legacy then planned = plannedQty(record) end
    local total = math.max(planned, wholeCount(entry and entry.qty)) + added
    return legacy and math.min(legacy.qty, total) or total
end

-- Counts a stack still in flight as moved, so it is never moved twice. Receipts report proven units
-- alone.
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
        -- A newer revision may replace an older build's record that cannot be matched to a stack.
        -- None of its units carry over.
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

-- Books to the original task, even if its task list has expired.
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

-- A stack is kept when the session or the task ends before its move is settled. Read at both
-- places, it is booked as whole, as the part that left, or as failed. Read at only one, because the
-- bank is shut, the result is unknown and the route counts the whole stack as moved.

-- - `flight`: its slot is still locked, so the server has not answered.
-- - `landed`, `part`: both places moved by the same units, all of the stack or fewer.
-- - `unmoved`: neither moved, both read; `unproven`: the same, but only one was read.
-- - `moved`: anything else. Nil where neither place could be read.
-- The second answer is the units that all places read agree on.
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

-- Reports only the units seen to move, under the original task's stamps.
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

-- An older build's record lacks the item and the places. A matching task supplies them, but never
-- the right to send a receipt.
local function stackIdentity(self, uid, entry, revision)
    local pending = entry.pending
    local action = keylessAction(self, uid, entry, revision)
    if not action then return pending end
    return { key = action.itemKey, from = action.from, to = action.to, qty = pending.qty,
        bag = pending.bag, slot = pending.slot, source = pending.source, destination = pending.destination }
end

-- A drag by hand has no commit. The reading from before it is kept, so its bag event cannot answer
-- an older attempt.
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

-- Nil once the task has fully landed: the task list still names it until the next one arrives.
local function planRoute(self, uid, qty, action)
    local record = taskRecord(self, uid)
    local done = movedSoFar(uid, record, action)
    if done >= qty then return nil end
    return { total = qty, done = done, remaining = qty - done }
end

-- The largest stack and how many of it to move, both nil when the route cannot be covered; then the
-- largest stack anyway, and the unlocked and locked units. The source keeps `reserved` over all it
-- holds.
local function routeStack(api, containers, key, remaining, reserved)
    local largest = anchorSlot(api, containers, key, 1, 0)
    local free, kept = movableCount(api, containers, key)
    if largest == nil then return nil, nil, nil, 0, kept end
    if routeRoom(free, kept, reserved) < remaining then
        return nil, nil, largest, free, kept
    end
    return largest, math.min(remaining, largest.count), largest, free, kept
end

-- ── The player's own warehouse rules ────────────────────────────────────────
--
-- A move can also come from a rule such as "keep 20 in bags, rest to bank". It is worked out from
-- the live bags, once at prepare and again in the click, and sends no receipt, because receipts are
-- about task-list moves.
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

-- Used by both prepare and the click's re-check, so they cannot read two different routes.
local function resolveAction(self, request)
    if type(request) ~= "table" then return nil, "validation_failed" end
    if type(request.localKey) == "string" then return localActionFor(self, request.localKey) end
    return actionFor(self, request.taskUid, "move")
end

-- Only a task list's move may send receipts.
local function planOrigin(prepared)
    return type(prepared) == "table" and prepared.origin ~= "local"
end

-- ── Refusing a task list that moves an item back and forth ─────────────────
--
-- Kept per task list, or a verdict would outlive the list it is about.
local loopVerdict = { sequence = nil, ok = true }

local function edgeKey(itemKey, from, to)
    return itemKey .. "|" .. from .. ">" .. to
end

local function ownValue(self, method)
    if not callable(self[method]) then return nil end
    local ok, value = pcall(self[method], self)
    if ok and type(value) == "string" and value ~= "" then return value end
    return nil
end

-- One task list holds sections for every realm and character, and only the moves within one are
-- free of loops. The game version is compared first, because Era and MoP Classic share realm names.
-- A section that cannot be read counts as ours, which refuses more.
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

--- Shared with the Warehouse note, so both agree on whose section is whose.
function BBB:MoveSectionTakesUs(scope)
    return sectionTakesUs(self, scope, ownValue(self, "GetPlayerName"),
        ownValue(self, "GetCharacterRegion"))
end

-- From the tasks and from the planned moves in this character's sections. A move without a
-- character is for a bank every character reaches.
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

-- Answers false and `plan_inconsistent` when one item moves both A to B and B to A: then no move of
-- the list is made.
function BBB:MovePlanVerdict()
    -- Until the family is registered the task check answers `not_loaded`, and the list would look
    -- empty and consistent.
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
-- On its own frame: AceEvent keeps one callback per addon and event, so registering through it
-- would replace the one in Bags.lua.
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

-- `BAG_UPDATE_DELAYED` also fires for other bag activity, so it counts as this move's only once its
-- slots are unlocked.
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

-- Called by both listeners, because the client does not say which frame hears an event first.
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
    -- One `pcall` each: `RegisterEvent` raises on an event the client does not know. Without them
    -- the wait ends by its timeout.
    pcall(settleFrame.RegisterEvent, settleFrame, "ITEM_LOCK_CHANGED")
    pcall(settleFrame.RegisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    settleArmed = true
end

local function settleDone(self)
    return ActionKit.settleDone(self, settle, BBB.MOVE_SETTLE_SECONDS)
end

-- The move list's run. While it is live no other move may be armed; `runIssuing` is set while the
-- run itself prepares and commits a stack.
local run = nil
local runIssuing = false

local function runLive()
    return run ~= nil and (run.status == "running" or run.status == "stopping")
end

-- Answers false and `slot_locked` while a move or a run is under way.
function BBB:MoveArmable()
    if not settleDone(self) then return false, "slot_locked" end
    if runLive() and not runIssuing then return false, "slot_locked" end
    return true
end

--- The move still in flight, or nil.
function BBB:MovePending()
    if settle == nil then return nil end
    return {
        taskUid = settle.taskUid,
        reported = settle.reported and true or false,
        timedOut = settle.timedOut and true or false,
    }
end

-- ── Switched off for this session after a client refusal ───────────────────
--
-- `degrade` saves it as well, so the page offers the drag by hand instead of a dead button.
local latched = false

--- The player's own "try the button again".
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

--- Asks the server nothing.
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

--- Answers a member of `BBB.ACTION_DRY_RUN_CODES`, from local reads alone.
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

-- ── The checks before a move ────────────────────────────────────────────────
--
-- One function for prepare and for the click, so both check the same things. `previous` is the
-- prepared record, given in the click.
local function revalidate(self, request, previous)
    local action, reason = resolveAction(self, request)
    if action == nil then return refuse(reason, diffFor(reason)) end
    -- The skip list is for task-list rows; the player's own rule still moves its item.
    if type(request.localKey) ~= "string" and locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end

    local api = BBB.Containers.readApi()
    if api == nil then return refuse("adapter_unsupported") end

    -- A source this client lacks gets another word, or the player would look at the destination.
    local from, fromReason = self:MoveEndpoint(action.from)
    if from == nil then
        if fromReason == "destination_unsupported" then fromReason = "adapter_unsupported" end
        return refuse(fromReason, diffFor(fromReason))
    end
    local to, toReason = self:MoveEndpoint(action.to)
    if to == nil then return refuse(toReason, diffFor(toReason)) end

    -- `reservedQty` stays at the source. The task's `qty` already allows for it, so never subtract
    -- it from the move.
    local qty = math.max(1, math.floor(tonumber(action.qty) or 1))
    local reserved = math.max(0, math.floor(tonumber(action.reservedQty) or 0))

    -- A task that has fully landed is refused as out of date. A rule's `qty` is already its next
    -- stack.
    local route = nil
    if type(request.localKey) ~= "string" then
        route = planRoute(self, request.taskUid, qty, action)
        if route == nil then return refuse("plan_stale", diffFor("plan_stale")) end
    end

    -- Checked at the slot the player was shown. The item may still lie elsewhere, but moving that
    -- stack is not what they confirmed.
    local source
    if previous and previous.source then
        local live = readSlot(api, previous.source.bag, previous.source.slot)
        if live == nil or live.key ~= action.itemKey then
            return refuse("variant_mismatch", diffFor("variant_mismatch", {
                field("item", previous.source.key, live and live.key or nil, "item"),
            }))
        end
        -- The server has not answered for a locked slot yet.
        if live.locked then
            return refuse("slot_locked", diffFor("slot_locked", {
                field("qty", previous.source.count, live.count, "qty"),
            }))
        end
        if route ~= nil then
            -- Moves what the player confirmed, never an amount chosen again inside the click.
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
        -- `largest` is answered even for a short route, so the refusal can show numbers instead of
        -- "not there".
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
        -- `seen` is the largest stack even when it is short, for the same reason.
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
            -- Names the amount kept back, so the player is not told to be short of stock they can
            -- see.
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

    -- Without this check the client returns the item silently and we would report a move that never
    -- happened.
    if action.to == "warband_bank" then
        local allowed, why = self:MoveWarbandAllows(action, source)
        if not allowed then
            return refuse("destination_rejects_item",
                diffFor("destination_rejects_item", { field("item", why, why, "text") }))
        end
    end

    -- The stack to merge into was locked since. Said here, because the search below would skip it
    -- and answer `destination_full`.
    local shown = previous and previous.destination or nil
    if type(shown) == "table" and not shown.free
        and BBB.Containers.playerHeld(shown.bag, shown.slot) then
        return refuse("player_locked", diffFor("player_locked", {
            field("item", action.itemKey, action.itemKey, "item"),
        }))
    end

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

-- Answers false and why. An absent call refuses too, because the failure it guards against is
-- silent.
function BBB:MoveWarbandAllows(action, source)
    if type(action) == "table" and action.bindUnverified == true then
        return false, "bind_unverified"
    end
    local bank = _G.C_Bank
    if type(bank) ~= "table" or not callable(bank.IsItemAllowedInBankType) then
        return false, "call_absent"
    end
    local bankEnum = _G.Enum
    local bankTypes = type(bankEnum) == "table" and bankEnum.BankType or nil
    local bankType = type(bankTypes) == "table" and bankTypes.Account or nil
    if bankType == nil then return false, "call_absent" end
    local location = _G.ItemLocation
    if type(location) ~= "table" or not callable(location.CreateFromBagAndSlot) then
        return false, "call_absent"
    end
    -- A method: without `location` as its first argument the bag lands in `self` and the handle
    -- names the wrong slot.
    local okHandle, handle = guarded(location.CreateFromBagAndSlot, location,
        source.bag, source.slot)
    if not okHandle or handle == nil then return false, "call_absent" end
    local ok, allowed = guarded(bank.IsItemAllowedInBankType, bankType, handle)
    if not ok then return false, "call_absent" end
    if allowed ~= true then return false, "client_refused" end
    return true
end

-- ── prepare: the full live revalidation ─────────────────────────────────────

-- `request` is `{ taskUid }` for a task or `{ localKey }` for a rule. Answers the prepared record,
-- or nil, the refusal and what changed. For a task `qty` is this stack's, `requestedQty` and
-- `remaining` the whole route's; a rule's record has `origin = "local"` and `want`.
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
        -- The task's whole amount, and what it still wanted before this stack.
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

-- With the bank shut only the bags can be read, and every lock is on a stack in the bags.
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

--- Whether the item lock alone refuses a task's move; the Warehouse list hides such rows. Given a
--- list of uids, answers the set.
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

-- Only a refusal of our own call switches the family off.
local refusalVerdict = ActionKit.refusalVerdict

-- The only function that may name a call that moves an item; a source check looks for the name
-- `commit`.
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
    -- A family may have been switched off since the arm.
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
        -- A rule moves each item one way only, so the loop check does not apply.
        request = { localKey = prepared.localKey }
    else
        local consistent, loopReason = self:MovePlanVerdict()
        if not consistent then return commitRefusal(self, prepared, loopReason) end
        request = { taskUid = prepared.taskUid }
    end

    local resolved, reason, diff = revalidate(self, request, prepared)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end

    -- The destination the player was shown is checked, not chosen again.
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

    -- A different stack there would be swapped, and a fuller one would leave the rest on the
    -- cursor.
    if not prepared.destination.free then
        local liveKey = live and live.key or nil
        if liveKey ~= prepared.destination.key then
            return commitRefusal(self, prepared, "variant_mismatch",
                diffFor("variant_mismatch", {
                    field("item", prepared.destination.key, liveKey, "item"),
                }))
        end
        -- Read again from the live slot; an unknown limit refuses.
        local ceiling = stackCeiling(live.link)
        if ceiling == nil or live.count + resolved.qty > ceiling then
            return commitRefusal(self, prepared, "destination_full",
                diffFor("destination_full", {
                    field("qty", prepared.destination.count, live.count, "qty"),
                }))
        end
    end

    if BBB.Containers.playerHeld(resolved.source.bag, resolved.source.slot)
        or (not prepared.destination.free and BBB.Containers.playerHeld(
            prepared.destination.bag, prepared.destination.slot)) then
        return commitRefusal(self, prepared, "player_locked")
    end

    -- A drop would place what the player is already holding, so it stays theirs: `cursor_busy`, not
    -- `cursor_stuck`, whose sentence says it was put back. A spell waiting for a target counts too,
    -- because the client would cast it on the stack.
    local okHeld, carriedKind = guarded(_G.GetCursorInfo)
    if (okHeld and carriedKind ~= nil) or BBB.Containers.cursorVerdict() == "cursor_busy" then
        return commitRefusal(self, prepared, "cursor_busy")
    end

    -- Taken from the same namespace as the reads, so one client's shapes are never mixed.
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

    -- Earlier attempts are settled first, because this move changes the counts they are judged by.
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

    -- Pick up or split, then drop. The shared reads end here: everything after is read live.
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

    -- An empty cursor means that nothing was picked up, and the drop would report a move that never
    -- happened.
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

-- Call it from a real `OnClick`. The one other caller is the move list's run, which a click
-- started. Answers `{ ok, taskUid, moved, call, refusal, guided }`.
function BBB:MoveCommit(prepared)
    return inReadScope(commit, self, prepared)
end

--- Not through `BBB:CommitAction`: `move` ships as `player-executes`, so the registry would refuse
--- to arm it. The settle wait holds back a second move. `context.onResult` gets the answer, because
--- the client ignores what an OnClick returns.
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

-- ── The move list: one press, then each stack when the last one lands ──────
--
-- A container move needs no click of its own, so one press at the bank may run the reviewed list.
-- Each stack is prepared afresh and compared with what the player reviewed; any difference, refusal
-- or fight ends the run. It goes on only from bag events, never from a timer, so a silent client
-- leaves it waiting.
local RUN_EVENTS = { "ITEM_LOCK_CHANGED", "BAG_UPDATE_DELAYED", "BANKFRAME_CLOSED",
    "PLAYER_REGEN_DISABLED" }
local runFrame = nil
local runRegistered = false
local observeRun -- the run frame's handler, defined below `startRun`

-- A copy, never the live table.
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

local function endRun(status, reason, diff)
    if not runLive() then return false end
    run.status, run.reason, run.diff = status, reason, diff
    registerRun(false)
    tell(run.onEnd, runSnapshot())
    return true
end

local function stepRequest(step)
    if step.localKey ~= nil then return { localKey = step.localKey } end
    return { taskUid = step.taskUid }
end

-- Compares what the step still wants with the reviewed amount less what this run has moved: that is
-- what the player agreed to.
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

-- Answers the commit's answer or a refusal.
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

-- Reached only from the OnClick below.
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
                -- Display only: how many stacks the reviewed row showed.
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

--- `context.steps` is the reviewed list in order: `{ key, itemKey, from, to, qty, stacks?, localKey
--- | taskUid }`, where `qty` is all the row still has to move (for a task, `BBB:MoveProgress`).
--- `onResult(answer)` hears the first stack, `onStep(state)` each stack issued and settled, and
--- `onEnd(state)` the end, with `status` "done" or "stopped" and a stop's `reason` and `diff`.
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

--- Nil before the first run, then its latest state.
function BBB:MoveRunState()
    return runSnapshot()
end

--- The stack already with the game still lands and is recorded. Answers whether there was a run to
--- stop.
function BBB:MoveRunStop()
    if run == nil or run.status ~= "running" then return false end
    if run.current == nil then return endRun("stopped", "player_stopped") end
    run.status = "stopping"
    return true
end

-- Settles the stack in flight once the client has reported it, then issues the next.
observeRun = function(self, event)
    if not runLive() then return false end
    observeSettle(event)
    -- Remembered, because the stack in flight can no longer be read there and the run should end on
    -- "open your bank".
    if event == "BANKFRAME_CLOSED" then run.bankClosed = true end
    -- The client reports the lock inside the call that moves the stack, so an event heard here is
    -- our own move starting.
    if runIssuing then return false end
    -- The rest of the last stack's events may arrive after the next one was issued. They must not
    -- settle it, and its slots stay locked until the server answers.
    if run.current ~= nil then
        if event == "BAG_UPDATE_DELAYED" and locksCleared() then run.reported = true end
        -- Another listener may have marked the wait from the last stack's events.
        if run.reported and settle ~= nil then settle.reported = true end
    end
    -- Nothing more is issued in a fight; the stack already with the game is still counted.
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
        -- One row may take several stacks.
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
    if event == "BANKFRAME_CLOSED" then return endRun("stopped", "house_closed") end
    issue(self)
    return true
end

-- ── observe: what the client actually did ───────────────────────────────────

-- A move has no success event, so both places are counted again and compared with the counts from
-- before. Answers the outcome and `{ moved, sourceDelta, destinationDelta }`; `unknown` while the
-- client has not reported yet.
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
        -- Nothing moved: `failed` once the client has reported, `unknown` if it never did.
        return settle ~= nil and settle.timedOut and "unknown" or "failed", detail
    end
    return "unknown", detail
end

function BBB:MoveObserve(prepared)
    return inReadScope(observeMove, self, prepared)
end

-- Records what the client did. Call it after the settle.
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
    -- Still in flight: recording now would give one confirmation two results.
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
    -- The website keeps the largest number reported, so each stack reports the task's running total
    -- and not its own size.
    local reached = outcome == "confirmed"
    local wanted = math.floor(tonumber(prepared.requestedQty) or 0)
    -- The server moved only part of the stack: that part is booked and the route offers the rest.
    local part = outcome == "unknown" and type(detail) == "table"
        and detail.sourceDelta == detail.destinationDelta
        and moved > 0 and moved < (tonumber(prepared.qty) or 0)
    local entry = prepared.moveEntry
    if entry and entry.pending ~= attempt then return outcome, detail end
    if (outcome == "confirmed" or part) and planOrigin(prepared) and wanted > 0 then
        -- A drag by hand settles without a commit of ours.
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
    -- Once, on the stack that reaches the task's amount.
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

--- `/reload` fires `PLAYER_LOGOUT` too. The last chance to read a stack still in flight.
function BBB:OnMoveLogout()
    local prepared = settle ~= nil and settle.prepared or nil
    inReadScope(resolveKeptStacks, self, type(prepared) == "table" and prepared.pendingStack or nil)
end

-- At a fresh login the bags may still be arriving, so wait for the first `BAG_UPDATE_DELAYED`. Only
-- stacks kept from the last session are read then, never one moved since.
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

--- `{ qty, requestedQty }`, or nil for a task the list does not hold. `qty` counts a stack still in
--- flight. Works with the bank shut.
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

-- Functions, because `Locales\enUS.lua` loads after this file. Keep the literal key beside its
-- fallback: a test scans for that shape.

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
    rule_satisfied = function()
        return label("MOVE_REFUSAL_RULE_SATISFIED",
            "your bags already hold what this rule asks for.")
    end,
    run_active = function()
        return label("MOVE_REFUSAL_RUN_ACTIVE",
            "the move list is still working; let it finish or press Stop.")
    end,
}

--- Nil for an unknown word, so no raw token reaches the player.
function BBB:MoveRefusalText(reason)
    local entry = type(reason) == "string" and REFUSAL_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- Shown when the client refuses the call: the player drags the stack and this file checks it.
function BBB:MoveGuidedText()
    return label("MOVE_GUIDED_DRAG",
        "drag the stack yourself and this list moves on once the stack is in place.")
end

local registered = {}

function BBB:MoveEnsureAdapter()
    return ActionKit.ensureFamily(self, "move", function()
        return {
            family = "move",
            -- The logistics switch takes this family down too.
            enabled = function() return BBB.LOGISTICS_ENABLED ~= false end,
            describe = function() return BBB:MoveDescribe() end,
            dryRun = function(task) return BBB:MoveDryRun(task) end,
            prepare = function(request) return BBB:MovePrepare(request) end,
            -- No secure frame is involved, so there is nothing to set up.
            arm = function() return true end,
            commit = function(prepared) return BBB:MoveCommit(prepared) end,
            observe = function(prepared) return BBB:MoveObserve(prepared) end,
        }
    end, registered)
end
