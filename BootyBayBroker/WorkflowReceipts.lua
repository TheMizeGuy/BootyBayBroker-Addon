-- What became of the website's task list and its tasks, queued in `db.global.workflowReceipts` for
-- the desktop app to send. Written only while the player shares task results (`TaskSyncAllowed`).

local _, BBB = ...

BBB.WORKFLOW_RECEIPT_QUEUE_MAX = BBB.WORKFLOW_RECEIPT_QUEUE_MAX or 500

-- Holds whatever cap the plan declares, because every collector shares the saved file's size.
local MAX_WORKFLOW_RECEIPT_ROWS = 2000

-- For display only: the queue reads the local, so changing this changes nothing.
BBB.MAX_WORKFLOW_RECEIPT_ROWS = MAX_WORKFLOW_RECEIPT_ROWS

-- The wire accepts exactly these nine, so a new one has to be added there first.
BBB.WORKFLOW_RECEIPT_EVENTS = {
    "plan_loaded", "plan_rejected", "task_acknowledged", "task_shown",
    "task_skipped", "task_blocked", "action_attempted",
    "action_result_observed", "task_completed",
}

local WORKFLOW_EMITTED_EVENTS = {}
for _, event in ipairs(BBB.WORKFLOW_RECEIPT_EVENTS) do
    WORKFLOW_EMITTED_EVENTS[event] = true
end

-- These must not carry a `taskUid`; every other event must.
local PLAN_LEVEL_EVENTS = {
    plan_loaded = true,
    plan_rejected = true,
}

-- Never dropped from a full queue: the website cannot learn these any other way.
local PROTECTED_EVENTS = {
    plan_rejected = true,
    task_acknowledged = true,
    task_skipped = true,
    action_result_observed = true,
    task_completed = true,
}

-- After one of these, the task's earlier attempts and blocks may be dropped.
local RESOLVING_EVENTS = {
    action_result_observed = true,
    task_completed = true,
    task_skipped = true,
}

-- Dropped last. When a whole family cannot run, every task blocks and nothing resolves, so these
-- rows fill the queue themselves.
local CAPABILITY_REFUSALS = {
    adapter_unsupported = true,
    adapter_disabled = true,
    schema_unsupported = true,
}

-- The wire's closed reason codes for each event. The website must accept a word before it is
-- written here.
local PLAN_REJECTED_REASONS = {
    "schema_unsupported", "expired", "sequence_regression", "account_mismatch",
    "validation_failed", "truncated",
}

-- Some of these are reserved words that nothing writes.
local TASK_BLOCKED_REASONS = {
    "schema_unsupported", "validation_failed", "adapter_disabled",
    "adapter_unsupported", "action_forbidden", "action_blocked", "house_closed",
    "wrong_realm", "wrong_character", "item_absent", "insufficient_funds",
    "insufficient_materials", "insufficient_bag_space", "plan_stale",
    "revalidation_diff", "throttled", "client_refused", "in_combat",
    "quote_expired", "quote_unavailable", "awaiting_client_confirmation",
    "popup_pending", "wrong_generation",
    "on_cooldown", "recipe_unavailable", "index_mismatch",
    "variant_mismatch", "destination_unsupported", "staging_mismatch",
    "cod_not_clearable", "mechanic_unavailable", "min_stack_short",
    "destination_rejects_item", "no_pending_cast", "locally_ignored",
    "call_refused_unattributed",
    "qty_short", "slot_locked", "destination_full", "cursor_stuck",
    "staging_refused", "variant_unresolved", "spell_unknown",
    "plan_inconsistent", "merchant_extended_cost", "vendor_value_changed",
    "cap_exceeded",
    "harness_only", "price_entitlement_required",
}

-- `below_min` tells the website that the configured minimum price prevents the task, which
-- `price_moved` would not.
local TASK_SKIPPED_REASONS = {
    "player_skipped", "not_now", "price_moved", "already_done",
    "no_longer_wanted", "blocked_upstream", "below_min",
}

local ACTION_RESULT_REASONS = {
    "player_cancelled", "client_error", "throttled", "insufficient_funds",
    "outbid", "listing_gone", "price_changed", "bag_full", "interrupted",
    "unknown_failure", "quote_changed",
}

BBB.WORKFLOW_RECEIPT_REASON_CODES = {
    plan_loaded = {},
    plan_rejected = PLAN_REJECTED_REASONS,
    task_acknowledged = {},
    task_shown = {},
    task_skipped = TASK_SKIPPED_REASONS,
    task_blocked = TASK_BLOCKED_REASONS,
    action_attempted = {},
    action_result_observed = ACTION_RESULT_REASONS,
    task_completed = {},
}

local REASON_SETS = {}
for event, codes in pairs(BBB.WORKFLOW_RECEIPT_REASON_CODES) do
    local set = {}
    for _, code in ipairs(codes) do set[code] = true end
    REASON_SETS[event] = set
end

-- `unknown` is a real outcome: the legacy auction house reports no result for an action.
BBB.WORKFLOW_RECEIPT_RESULTS = { "confirmed", "failed", "cancelled", "unknown" }

local RECEIPT_RESULTS = {}
for _, result in ipairs(BBB.WORKFLOW_RECEIPT_RESULTS) do
    RECEIPT_RESULTS[result] = true
end

local RESULTS_REQUIRING_REASON = { failed = true, cancelled = true }

-- Equal to the one in `WorkflowPlan.lua`.
local WORKFLOW_TASK_UID_LENGTH = 26

-- The website stores these numbers as int4 and refuses a larger one.
local MAX_RECEIPT_INT4 = 2147483647

-- Equal to the one in `WorkflowPlan.lua`.
local MAX_WORKFLOW_DEVICE_REF_BYTES = 64

-- The family becomes part of a saved key, so it is bounded.
local MAX_RECEIPT_FAMILY_BYTES = 32

local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

local function readDbGlobal(db)
    return db.global
end

-- A block or a skip without a code is still evidence, so there it is optional.
local function reasonRequirement(event, payload)
    local codes = BBB.WORKFLOW_RECEIPT_REASON_CODES[event]
    if not codes or #codes == 0 then return "forbidden" end
    if event == "plan_rejected" then return "required" end
    if event == "action_result_observed" then
        local result = type(payload) == "table" and payload.result or nil
        return RESULTS_REQUIRING_REASON[result] and "required" or "forbidden"
    end
    return "optional"
end

-- Returns a copy, and whether the payload is valid. Only `action_result_observed` carries one.
local function validatePayload(event, payload)
    if event ~= "action_result_observed" then
        if payload ~= nil then return nil, false end
        return nil, true
    end
    if type(payload) ~= "table" then return nil, false end
    if not RECEIPT_RESULTS[payload.result] then return nil, false end
    local copy = { result = payload.result }
    local progress = payload.progress
    if progress ~= nil then
        if type(progress) ~= "table" then return nil, false end
        local qty = progress.qty
        -- Also refuses NaN.
        if type(qty) ~= "number" or qty < 0 or qty > MAX_RECEIPT_INT4
            or qty ~= math.floor(qty) then
            return nil, false
        end
        for key in pairs(progress) do
            if key ~= "qty" then return nil, false end
        end
        copy.progress = { qty = qty }
    end
    for key in pairs(payload) do
        if key ~= "result" and key ~= "progress" then return nil, false end
    end
    return copy, true
end

-- ── One refusal for a whole family ──────────────────────────────────────────
--
-- A family this client cannot run would otherwise write a row for every task. Only a caller that
-- names a `family` takes part. The sequence is `%.0f`, because `%d` wraps past 2^31 and `tostring`
-- rounds.
local function blockMarkKey(sequence, deviceRef, family, reason)
    return family .. ":" .. (reason or "-") .. ":" .. ("%.0f"):format(sequence)
        .. ":" .. deviceRef
end

-- A new plan sequence clears the marks, which keeps them few without a cap.
local function blockMarked(store, sequence, deviceRef, family, reason)
    if store.blockMarkSeq ~= sequence then return false end
    return store.blockMarks[blockMarkKey(sequence, deviceRef, family, reason)] == true
end

local function markBlock(store, sequence, deviceRef, family, reason)
    if store.blockMarkSeq ~= sequence then
        store.blockMarks, store.blockMarkSeq = {}, sequence
    end
    store.blockMarks[blockMarkKey(sequence, deviceRef, family, reason)] = true
end

-- Cleared by a new sequence and also by their number, since one sequence can be refused under
-- several refs. Clearing costs at most one duplicate row.
local MAX_FAULT_MARKS = 24

local function faultMarked(store, sequence, key)
    if store.faultMarkSeq ~= sequence then return false end
    return type(store.faultMarks) == "table" and store.faultMarks[key] == true
end

local function markFault(store, sequence, key)
    if store.faultMarkSeq ~= sequence or type(store.faultMarks) ~= "table" then
        store.faultMarks, store.faultMarkSeq = {}, sequence
    end
    local held = 0
    for _ in pairs(store.faultMarks) do held = held + 1 end
    if held >= MAX_FAULT_MARKS then store.faultMarks = {} end
    store.faultMarks[key] = true
end

-- Never creates or resets the store. nil when it belongs to another account generation.
local function peekStore(self)
    local generation = self:CollectionGeneration()
    if not generation then return nil end
    local db = self.db
    if not db then return nil end
    local ok, g = pcall(readDbGlobal, db)
    if not ok or type(g) ~= "table" then return nil end
    local store = g.workflowReceipts
    if type(store) ~= "table" then return nil end
    if store.generation ~= generation then return nil end
    return store
end

-- ── Answers already delivered ───────────────────────────────────────────────
--
-- A delivered acknowledgement leaves the queue while its note is still on the list, so a mark
-- (`taskUid` to revision) keeps the note shown as done. A row dropped by the capture floor leaves
-- none, because the website never learns of it.
local MAX_ACK_MARKS = 200

local function residentTaskUids(self)
    if type(self.WorkflowTasks) ~= "function" then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    local set = {}
    for _, task in ipairs(tasks) do
        if type(task) == "table" and type(task.taskUid) == "string" then
            set[task.taskUid] = true
        end
    end
    return set
end

-- `answers` runs from oldest to newest.
local function markDelivered(self, store, answers)
    if #answers == 0 then return end
    local marks = type(store.ackMarks) == "table" and store.ackMarks or {}
    for _, row in ipairs(answers) do marks[row.taskUid] = row.taskRevision end
    local resident = residentTaskUids(self)
    if resident ~= nil then
        for uid in pairs(marks) do
            if not resident[uid] then marks[uid] = nil end
        end
    end
    local held = 0
    for _ in pairs(marks) do held = held + 1 end
    if held > MAX_ACK_MARKS then
        -- Still too many: keep the newest of this batch.
        marks, held = {}, 0
        for index = #answers, 1, -1 do
            local row = answers[index]
            if marks[row.taskUid] == nil then
                if held >= MAX_ACK_MARKS then break end
                marks[row.taskUid] = row.taskRevision
                held = held + 1
            end
        end
    end
    store.ackMarks = next(marks) ~= nil and marks or nil
end

local function answerRow(held)
    return type(held) == "table" and held.event == "task_acknowledged"
        and type(held.taskUid) == "string" and validSafeInteger(held.taskRevision)
end

-- ── Dropping delivered rows ─────────────────────────────────────────────────
--
-- Only rows of the stamp's own `deviceRef` and generation go, and an unreadable stamp drops
-- nothing: a row is easier to send twice than to restore.
local function uploadedStamp(self, store)
    if type(self.UploadedThrough) ~= "function" then return nil end
    local ok, stamp = pcall(self.UploadedThrough, self)
    if not ok or type(stamp) ~= "table" then return nil end
    if stamp.generation ~= store.generation then return nil end
    return stamp
end

-- The stamps of earlier refs. The current stamp never covers their rows, which would otherwise stay
-- queued for good.
local function priorStamps(self, store)
    if type(self.UploadedThroughPriorRefs) ~= "function" then return nil end
    local ok, stamps = pcall(self.UploadedThroughPriorRefs, self)
    if not ok or type(stamps) ~= "table" then return nil end
    local kept = {}
    for _, stamp in ipairs(stamps) do
        if type(stamp) == "table" and stamp.generation == store.generation then
            kept[#kept + 1] = stamp
        end
    end
    if #kept == 0 then return nil end
    return kept
end

-- Remembered so that the same stamps are not applied twice. `%.0f`, because `%d` wraps past 2^31
-- where a C long has 32 bits.
local function priorMemo(prior)
    local parts = {}
    for index, stamp in ipairs(prior) do
        parts[index] = stamp.deviceRef .. ":" .. ("%.0f"):format(stamp.captureOrdinal)
    end
    return table.concat(parts, ",")
end

-- The desktop app remembers what it sent even when SavedVariables are lost. New rows must start
-- above that, or they would count as delivered and be dropped unsent. Gaps do no harm.
local function resumeOrdinal(store, stamp, prior)
    if stamp ~= nil and validSafeInteger(stamp.captureOrdinal)
        and stamp.captureOrdinal >= store.nextOrdinal then
        store.nextOrdinal = stamp.captureOrdinal + 1
    end
    if prior ~= nil then
        for _, earlier in ipairs(prior) do resumeOrdinal(store, earlier, nil) end
    end
end

-- The same stamp arrives with every sync, and walking the queue for each would be this store's main
-- cost.
local function reclaimDue(store, stamp, prior)
    if stamp ~= nil and (store.reclaimedRef ~= stamp.deviceRef
        or store.reclaimedOrdinal ~= stamp.captureOrdinal) then
        return true
    end
    return prior ~= nil and store.reclaimedPriorRefs ~= priorMemo(prior)
end

local function deliveredUnder(held, stamp)
    return type(held) == "table"
        and held.deviceRef == stamp.deviceRef
        and validSafeInteger(held.captureOrdinal)
        and held.captureOrdinal <= stamp.captureOrdinal
end

local function deliveredUnderAny(held, stamp, prior)
    if stamp ~= nil and deliveredUnder(held, stamp) then return true end
    if prior ~= nil then
        for _, earlier in ipairs(prior) do
            if deliveredUnder(held, earlier) then return true end
        end
    end
    return false
end

-- The stamps a walk of this store would still apply, for the reads that answer as the store
-- will stand after it: this sign-in's and the earlier ones', or nil and nil.
local function dueStamps(self, store)
    local stamp, prior = uploadedStamp(self, store), priorStamps(self, store)
    if not reclaimDue(store, stamp, prior) then return nil, nil end
    return stamp, prior
end

local function reclaimUploaded(self, store, stamp, prior)
    if not reclaimDue(store, stamp, prior) then return end
    local kept, answers = {}, {}
    for _, held in ipairs(store.rows) do
        if not deliveredUnderAny(held, stamp, prior) then
            kept[#kept + 1] = held
        elseif answerRow(held) then
            answers[#answers + 1] = held
        end
    end
    store.rows = kept
    if stamp ~= nil then
        store.reclaimedRef = stamp.deviceRef
        store.reclaimedOrdinal = stamp.captureOrdinal
    end
    if prior ~= nil then store.reclaimedPriorRefs = priorMemo(prior) end
    markDelivered(self, store, answers)
end

-- ── Dropping rows that will never be sent ───────────────────────────────────
--
-- When the player turns sharing on, the desktop app sets a floor at the newest row on disk and
-- never sends a row at or below it. Protected rows there would fill the queue for good. An
-- unreadable floor or row date drops nothing. Returns the floor still to apply, or nil.
local function floorDue(self, store)
    if type(self.ReceiptsCaptureFloor) ~= "function" then return nil end
    local ok, floor = pcall(self.ReceiptsCaptureFloor, self)
    if not ok or not validSafeInteger(floor) then return nil end
    local mark = store.receiptsPrunedFloor
    if validSafeInteger(mark) and floor <= mark then return nil end
    return floor
end

local function fencedBy(held, floor)
    return type(held) == "table"
        and validSafeInteger(held.clientObservedAt)
        and held.clientObservedAt <= floor
end

local function pruneCaptureFloor(self, store)
    local floor = floorDue(self, store)
    if floor == nil then return end
    local kept = {}
    for _, held in ipairs(store.rows) do
        if not fencedBy(held, floor) then kept[#kept + 1] = held end
    end
    store.rows = kept
    store.receiptsPrunedFloor = floor
end

-- The rows that would be left after both prunes, without writing anything. This can be the store's
-- own array, so only read it.
local function survivingRows(self, store)
    local stamp, prior = dueStamps(self, store)
    local floor = floorDue(self, store)
    if stamp == nil and prior == nil and floor == nil then return store.rows end
    local kept = {}
    for _, held in ipairs(store.rows) do
        local gone = deliveredUnderAny(held, stamp, prior)
            or (floor ~= nil and fencedBy(held, floor))
        if not gone then kept[#kept + 1] = held end
    end
    return kept
end

-- Created on first use, and reset for a new account generation. A damaged `nextOrdinal` or `rows`
-- refuses every write, because an ordinal must never repeat. Damaged marks heal, which costs at
-- most one duplicate row.
local function receiptStore(self)
    local generation = self:CollectionGeneration()
    if not generation then return nil end
    if type(self.GlobalTable) ~= "function" then return nil end
    local store = self:GlobalTable("workflowReceipts")
    if not store then return nil end
    if store.generation ~= generation then
        store.generation = generation
        store.nextOrdinal = 1
        store.rows = {}
        store.overflow = 0
        store.faultMarks, store.faultMarkSeq = {}, nil
        store.blockMarks, store.blockMarkSeq = {}, nil
        store.loadedRef, store.loadedSeq = nil, nil
        store.expiredRef, store.expiredSeq = nil, nil
        store.reclaimedRef, store.reclaimedOrdinal = nil, nil
        store.reclaimedPriorRefs = nil
        store.receiptsPrunedFloor = nil
        store.ackMarks = nil
    end
    if not validSafeInteger(store.nextOrdinal) then return nil end
    if type(store.rows) ~= "table" then return nil end
    if type(store.faultMarks) ~= "table" then
        store.faultMarks, store.faultMarkSeq = {}, nil
    end
    if type(store.blockMarks) ~= "table" then
        store.blockMarks, store.blockMarkSeq = {}, nil
    end
    local stamp, prior = uploadedStamp(self, store), priorStamps(self, store)
    resumeOrdinal(store, stamp, prior)
    reclaimUploaded(self, store, stamp, prior)
    -- After the delivered rows, so that an answer the website has still leaves its mark.
    pruneCaptureFloor(self, store)
    return store
end

-- A damaged mark counts as none, which costs at most one duplicate row. Sequences only rise under
-- one ref, so one pair stands for all earlier ones.
local function pastWatermark(ref, seq, deviceRef, sequence)
    if type(ref) ~= "string" or not validSafeInteger(seq) then return true end
    if ref ~= deviceRef then return true end
    return sequence > seq
end

local function bumpOverflow(store)
    local n = tonumber(store.overflow)
    if not n or n ~= n or n < 0 or n >= math.huge then n = 0 end
    store.overflow = n + 1
end

local function queueCap(self)
    local declared = nil
    if type(self.WorkflowPlanState) == "function" then
        local state = self:WorkflowPlanState()
        if type(state) == "table" then declared = state.receiptQueueMax end
    end
    local cap = validSafeInteger(declared) and declared
        or BBB.StoredBound(BBB.WORKFLOW_RECEIPT_QUEUE_MAX, 500)
    if cap > MAX_WORKFLOW_RECEIPT_ROWS then cap = MAX_WORKFLOW_RECEIPT_ROWS end
    if cap < 1 then cap = 1 end
    return cap
end

-- What a full queue gives up, oldest first within each step: `plan_loaded`, which the website knows
-- from its own delivery; `task_shown`, which any later event implies; an attempt whose task has a
-- result; a block with a LATER result, since an earlier one belongs to another try; and last the
-- refusals of a whole family.
local function ladderVictim(rows)
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "plan_loaded" then return i end
    end
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "task_shown" then return i end
    end

    -- The last index, to tell whether a result came after the block.
    local resolvedAt = {}
    for i, held in ipairs(rows) do
        if type(held) == "table" and RESOLVING_EVENTS[held.event]
            and type(held.taskUid) == "string" then
            resolvedAt[held.taskUid] = i
        end
    end

    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "action_attempted"
            and type(held.taskUid) == "string" and resolvedAt[held.taskUid] then
            return i
        end
    end
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "task_blocked"
            and type(held.taskUid) == "string" then
            local at = resolvedAt[held.taskUid]
            if at and at > i then return i end
        end
    end
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "task_blocked"
            and CAPABILITY_REFUSALS[held.reasonCode] then
            return i
        end
    end
    return nil
end

-- A protected row may go over the plan's cap, up to `MAX_WORKFLOW_RECEIPT_ROWS`. Every lost row is
-- counted.
local function admitRow(store, cap, row)
    local rows = store.rows
    -- A new plan can lower the cap, so several rows may have to go.
    while #rows >= cap do
        local evict = ladderVictim(rows)
        if not evict then break end
        table.remove(rows, evict)
        bumpOverflow(store)
    end
    if #rows >= cap then
        if not PROTECTED_EVENTS[row.event] then
            bumpOverflow(store)
            return false
        end
        if #rows >= MAX_WORKFLOW_RECEIPT_ROWS then
            bumpOverflow(store)
            return false
        end
    end
    rows[#rows + 1] = row
    return true
end

-- The account generation each list of this session came under, by device ref and sequence. An answer
-- settles by the stamps of its press, and by then a live slot may have brought another generation,
-- which must not get it. The ref alone does not tell: another choice of WoW accounts keeps it.
local listGeneration = {}

local function listKey(deviceRef, sequence) return ("%.0f:"):format(sequence) .. deviceRef end

--- The account generation a list of this session came under, or nil. An attempt that is saved to be
--- answered after a reload keeps it, and hands it back as `accountGeneration`.
function BBB:WorkflowListGeneration(deviceRef, sequence)
    if type(deviceRef) ~= "string" or not validSafeInteger(sequence) then return nil end
    return listGeneration[listKey(deviceRef, sequence)]
end

-- ── Storing a receipt ───────────────────────────────────────────────────────
--
-- The only way in. Returns true, or false and the reason. `details` is `{ planSequence, deviceRef,
-- taskUid?, taskRevision?, reasonCode?, payload?, family?, accountGeneration? }`. `deviceRef` is the
-- one the plan came under, because it can change before the row is sent. A `family` stores the
-- refusal once for all its tasks.
function BBB:StoreWorkflowReceipt(event, details)
    if not WORKFLOW_EMITTED_EVENTS[event] then return false, "unsupported_event" end
    if type(details) ~= "table" then return false, "invalid_details" end
    local sequence = details.planSequence
    if not validSafeInteger(sequence) then return false, "invalid_sequence" end
    local uid, revision = details.taskUid, details.taskRevision
    if PLAN_LEVEL_EVENTS[event] then
        if uid ~= nil or revision ~= nil then return false, "invalid_task" end
    else
        if type(uid) ~= "string" or #uid ~= WORKFLOW_TASK_UID_LENGTH
            or not uid:find("^%w+$") then
            return false, "invalid_task"
        end
        if not validSafeInteger(revision) or revision > MAX_RECEIPT_INT4 then
            return false, "invalid_task"
        end
    end
    local payload, payloadOk = validatePayload(event, details.payload)
    if not payloadOk then return false, "invalid_payload" end
    local reason = details.reasonCode
    if reason ~= nil and not REASON_SETS[event][reason] then
        return false, "invalid_reason"
    end
    local requirement = reasonRequirement(event, payload)
    if requirement == "required" and reason == nil then return false, "invalid_reason" end
    if requirement == "forbidden" and reason ~= nil then return false, "invalid_reason" end
    local deviceRef = details.deviceRef
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_WORKFLOW_DEVICE_REF_BYTES then
        return false, "invalid_device"
    end
    local made = details.accountGeneration or self:WorkflowListGeneration(deviceRef, sequence)
    if made ~= nil and made ~= self:CollectionGeneration() then return false, "generation" end
    local family = details.family
    if family ~= nil then
        if type(family) ~= "string" or #family == 0
            or #family > MAX_RECEIPT_FAMILY_BYTES or not family:find("^[%w_]+$") then
            return false, "invalid_family"
        end
    end
    if not self:TaskSyncAllowed() then return false, "consent" end
    -- The time is part of the row's identity, so without a clock nothing is stored. Whole seconds
    -- convert to milliseconds exactly.
    local now = self:ServerNow()
    if type(now) ~= "number" or now <= 0 then return false, "no_clock" end
    local store = receiptStore(self)
    if not store then return false, "store_unreadable" end
    if family and blockMarked(store, sequence, deviceRef, family, reason) then
        return false, "deduped"
    end
    local row = {
        event = event,
        planSequence = sequence,
        taskUid = uid,
        taskRevision = revision,
        reasonCode = reason,
        payload = payload,
        -- These identify the row to the website and must never change once stored.
        accountGeneration = store.generation,
        clientObservedAt = math.floor(now),
        captureOrdinal = store.nextOrdinal,
        deviceRef = deviceRef,
    }
    if not admitRow(store, queueCap(self), row) then return false, "overflow" end
    if family then markBlock(store, sequence, deviceRef, family, reason) end
    -- Only after the row is stored, so that `nextOrdinal` stays one past the highest.
    store.nextOrdinal = store.nextOrdinal + 1
    return true
end

-- What every receipt names: the plan's sequence and ref, and the task's uid and revision (none for
-- a row about the plan). nil when the plan has no sequence, which the wire requires.
function BBB:WorkflowReceiptStamps(taskUid, revision)
    if type(self.WorkflowPlanState) ~= "function" then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" or state.planSequence == nil then return nil end
    return {
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        taskUid = taskUid,
        taskRevision = revision,
    }
end

-- ── The plan arrived ────────────────────────────────────────────────────────
--
-- Runs on every acceptance and repeated delivery, but writes one row for each plan. The mark moves
-- only once a row is stored, so a refused one is tried again.
local function onWorkflowPlanAccepted()
    local self = BBB
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    -- These marks count refusals since the last acceptance, so they end here.
    local held = peekStore(self)
    if held and ((type(held.faultMarks) == "table" and next(held.faultMarks) ~= nil)
        or held.faultMarkSeq ~= nil) then
        held.faultMarks, held.faultMarkSeq = {}, nil
    end
    local sequence = state.planSequence
    if not validSafeInteger(sequence) then return end
    if state.accountGeneration ~= self:CollectionGeneration() then return end
    local ref = state.deviceRef
    if type(ref) ~= "string" then return end
    listGeneration[listKey(ref, sequence)] = state.accountGeneration
    if held and not pastWatermark(held.loadedRef, held.loadedSeq, ref, sequence) then
        return
    end
    local details = self:WorkflowReceiptStamps()
    local ok = details ~= nil and self:StoreWorkflowReceipt("plan_loaded", details)
    if ok then
        local store = peekStore(self)
        if store then
            store.loadedRef, store.loadedSeq = ref, sequence
        end
    end
end

-- ── The plan was refused or has expired ─────────────────────────────────────
--
-- One row for each refusal and one for each expired plan, however often this runs. A refusal
-- without a sequence or ref writes none, because the wire requires both. A missing clock is not an
-- expiry.
function BBB:CaptureWorkflowPlanReceipts()
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    local generation = self:CollectionGeneration()
    if not generation then return end

    -- The refused chunk's own ref, never the resident plan's.
    local reason, faultSeq = state.lastRejectedReason, state.lastRejectedSequence
    if REASON_SETS.plan_rejected[reason] and validSafeInteger(faultSeq)
        and type(state.lastRejectedDeviceRef) == "string" then
        -- The ref belongs in the key, because sequences start again at 1 under a new one.
        local key = reason .. ":" .. ("%.0f"):format(faultSeq)
            .. ":" .. state.lastRejectedDeviceRef
        local held = peekStore(self)
        local marked = held and faultMarked(held, faultSeq, key)
        if not marked then
            local ok = self:StoreWorkflowReceipt("plan_rejected",
                { planSequence = faultSeq, reasonCode = reason,
                    deviceRef = state.lastRejectedDeviceRef })
            if ok then
                local store = peekStore(self)
                if store then markFault(store, faultSeq, key) end
            end
        end
    end

    if state.status == "expired" and validSafeInteger(state.planSequence)
        and type(state.deviceRef) == "string"
        and state.accountGeneration == generation then
        local held = peekStore(self)
        if not held or pastWatermark(held.expiredRef, held.expiredSeq,
            state.deviceRef, state.planSequence) then
            local details = self:WorkflowReceiptStamps()
            if details then details.reasonCode = "expired" end
            local ok = details ~= nil and self:StoreWorkflowReceipt("plan_rejected", details)
            if ok then
                local store = peekStore(self)
                if store then
                    store.expiredRef = state.deviceRef
                    store.expiredSeq = state.planSequence
                end
            end
        end
    end
end

-- Only a note is acknowledged; other work is done by doing it.
local function isNoteKind(kind)
    local list = BBB.ACTION_NOTE_KINDS
    if type(list) ~= "table" then return false end
    for i = 1, #list do
        if list[i] == kind then return true end
    end
    return false
end

-- Only queued rows count. Once one is delivered, a repeated answer is stored again and the website
-- recognises it as a repeat.
local function alreadyAcknowledged(store, uid, revision)
    for _, row in ipairs(store.rows) do
        if type(row) == "table" and row.event == "task_acknowledged"
            and row.taskUid == uid and row.taskRevision == revision then
            return true
        end
    end
    return false
end

-- Whether the player answered this revision, and whether that answer was delivered. For display: it
-- writes nothing, and it already takes prunes into account that have not run yet.
function BBB:WorkflowTaskAcknowledged(taskUid, revision)
    if type(taskUid) ~= "string" or not validSafeInteger(revision) then
        return false, false
    end
    local store = peekStore(self)
    if not store or type(store.rows) ~= "table" then return false, false end
    local marks = store.ackMarks
    if type(marks) == "table" and marks[taskUid] == revision then return true, true end
    local stamp, prior = dueStamps(self, store)
    local floor = floorDue(self, store)
    local answered = false
    for _, row in ipairs(store.rows) do
        if type(row) == "table" and row.event == "task_acknowledged"
            and row.taskUid == taskUid and row.taskRevision == revision then
            -- Delivered rows are pruned first and leave a mark, whatever the floor says.
            if deliveredUnderAny(row, stamp, prior) then return true, true end
            if not (floor ~= nil and fencedBy(row, floor)) then answered = true end
        end
    end
    return answered, false
end

-- ── /bbb tasks ack <number> ─────────────────────────────────────────────────
--
-- The number is the one `/bbb tasks` printed. `shown` means a press in the Tasks section, whose own
-- row answers the player.
function BBB:AcknowledgeWorkflowTask(indexArg, shown)
    if not self.Print then return end
    -- An expiry is recorded when something reads the plan, and this does.
    self:CaptureWorkflowPlanReceipts()
    local index = tonumber(indexArg)
    -- The client's `%d` cannot print a larger number.
    if not index or index < 1 or index ~= math.floor(index) or index >= 2 ^ 31 then
        self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_USAGE",
            "Acknowledge which task? Type /bbb tasks ack"
            .. " <number>. The numbers are on /bbb tasks."))
        return
    end
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    local status = state.status
    if status == "none" then
        if type(self.WorkflowPlanNoneText) == "function" then
            self:Print(self:WorkflowPlanNoneText())
        end
        return
    end
    if status == "expired" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_EXPIRED",
            "Your task list has expired. The desktop app"
            .. " fetches a fresh one; /reload picks it up."))
        return
    end
    if status == "clockless" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_NO_CLOCK",
            "The game has not given a time yet, so the task list cannot be shown."))
        return
    end
    local tasks = self:WorkflowTasks()
    if not tasks then return end -- unreachable: "active" is the choke's own verdict
    local task = tasks[index]
    if type(task) ~= "table" then
        self:Print(BBB.FormatLabel("CMD_TASKS_ACK_NO_SUCH",
            "There is no task %d on your list. /bbb tasks shows the numbers.", index))
        return
    end
    -- The website takes an acknowledgement as "done", so only a note can get one.
    if not isNoteKind(task.kind) then
        self:Print(BBB.FormatLabel("CMD_TASKS_ACK_NOT_NOTE",
            "Task %d is something to do, not a note to acknowledge. The window's Tasks"
            .. " section shows where to do it.", index))
        return
    end
    if not self:TaskSyncAllowed() then
        -- Say "turn on" only when the desktop app reported it off: a missing policy is not the
        -- player's choice.
        local policy = BBB.appInfo
        if type(policy) == "table" and policy.taskSyncEnabled == false then
            self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_SYNC_OFF",
                "To acknowledge tasks, turn on \"Results of tasks you run in game\" in the"
                .. " desktop app and /reload."))
        else
            self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_SYNC_UNKNOWN",
                "To acknowledge tasks, \"Results of tasks you run in game\" must be on in the"
                .. " desktop app."))
        end
        return
    end
    local held = peekStore(self)
    if held and alreadyAcknowledged(held, task.taskUid, task.revision) then
        if not shown then
            self:Print(BBB.FormatLabel("CMD_TASKS_ACK_ALREADY",
                "Task %d is already acknowledged. /reload or log out to sync.", index))
        end
        return
    end
    local details = self:WorkflowReceiptStamps(task.taskUid, task.revision)
    local ok = details ~= nil and self:StoreWorkflowReceipt("task_acknowledged", details)
    if ok then
        if not shown then
            self:Print(BBB.FormatLabel("CMD_TASKS_ACK_OK",
                "Task %d acknowledged. /reload or log out to sync.", index))
        end
    else
        -- This can happen: an old plan has no sequence, the clock can be missing, the store can be
        -- damaged.
        self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_FAILED",
            "The acknowledgement could not be recorded")
            .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com."))
    end
end

-- At load is early enough: plans are accepted only once SavedVariables are open.
if type(BBB.SetWorkflowPlanAcceptObserver) == "function" then
    BBB:SetWorkflowPlanAcceptObserver(onWorkflowPlanAccepted)
end

-- For diagnostics. `WorkflowReceiptCapacity` creates and repairs the store, which a readout must
-- not do.
function BBB:WorkflowReceiptQueueCap()
    return queueCap(self)
end

local function revokedCapacity(self)
    local held = peekStore(self)
    local rows = held and type(held.rows) == "table" and #held.rows or 0
    return { rows = rows, cap = queueCap(self), full = false }
end

local function unreadableCapacity()
    return { rows = 0, cap = 0, full = false }
end

local function capacityOver(self, rows)
    local cap = queueCap(self)
    local held = #rows
    return {
        rows = held,
        cap = cap,
        -- A protected row would still fit, but a surface about to handle gold stops here.
        full = held >= cap and ladderVictim(rows) == nil,
    }
end

-- Whether the queue can still take the result of an action with gold. On `full` the surfaces stop
-- and ask for a /reload, after which the desktop app can empty the queue. It is false when nothing
-- can be recorded anyway (no store, or sharing is off), because a /reload would not help.
function BBB:WorkflowReceiptCapacity()
    if type(self.TaskSyncAllowed) == "function" and not self:TaskSyncAllowed() then
        return revokedCapacity(self)
    end
    local store = receiptStore(self)
    if not store then return unreadableCapacity() end
    return capacityOver(self, store.rows)
end

-- The same without creating, repairing or pruning anything, for views that repaint. Prunes that
-- have not run yet are counted as done.
function BBB:WorkflowReceiptCapacityPeek()
    if type(self.TaskSyncAllowed) == "function" and not self:TaskSyncAllowed() then
        return revokedCapacity(self)
    end
    if not self:CollectionGeneration() or type(self.GlobalTable) ~= "function" then
        return unreadableCapacity()
    end
    local db = self.db
    if not db then return unreadableCapacity() end
    local ok, g = pcall(readDbGlobal, db)
    if not ok or type(g) ~= "table" then return unreadableCapacity() end
    local store = peekStore(self)
    if not store then return capacityOver(self, {}) end
    if not validSafeInteger(store.nextOrdinal) or type(store.rows) ~= "table" then
        return unreadableCapacity()
    end
    return capacityOver(self, survivingRows(self, store))
end
