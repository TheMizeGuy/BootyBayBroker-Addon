-- WorkflowReceipts.lua — the in-game half of the workflow-receipts evidence lane: an
-- append-only queue in `db.global.workflowReceipts` of what actually happened to delivered
-- plans, under the `tasks` consent. The addon records, the helper transmits, the server
-- judges (docs/workflow-plans-design.md §3.6; the backend sync spine spec §2.6 and §3.4).
--
-- Receipt schema 2 emits NINE events and only nine; a widening is a schema-version bump on
-- the wire, never a local edit. The ledger's money kinds are a separate lane with its own
-- consent; a money fact that is also a task receipt is recorded on both, independently.
--
-- Every idempotency component (generation, planSequence, taskUid, event, the capture
-- instant in epoch SECONDS, captureOrdinal) is FROZEN when the row is created; the helper
-- hashes them at upload. captureOrdinal is persisted and resets only on a generation
-- rotation, which resets the whole store. Rows reach disk only on /reload, logout or quit.
--
-- CONSENT: rows are written only under an active `tasks` grant (Bridge:TaskSyncAllowed,
-- per lane, ADR 0022 D5). A revocation stops new captures and HOLDS the queue, so a
-- re-grant does not find the player's answers erased. Plan download and /bbb tasks are
-- delivery, not collection, and stay ungated.
--
-- The queue is bounded: five events are PROTECTED (the player's answer, the addon's
-- refusal, an outcome the site cannot learn otherwise) and the other four leave through a
-- five-tier ladder. Two prunes keep that promise keepable: RECLAMATION drops rows the
-- helper acknowledged (`receiptsUploadedThrough`, per device ref and generation, failing
-- closed to "prune nothing"), and the CAPTURE FLOOR drops rows the helper will never send.

local _, BBB = ...

-- The shipped queue cap (the backend spec's 500-row default), read through StoredBound.
BBB.WORKFLOW_RECEIPT_QUEUE_MAX = BBB.WORKFLOW_RECEIPT_QUEUE_MAX or 500

-- Structural ceiling over the plan-declared cap: `receiptQueueMax` is validated only as a
-- positive safe integer, and the file's node budget is shared with every collector.
local MAX_WORKFLOW_RECEIPT_ROWS = 2000

-- A READ-ONLY mirror of the ceiling for readouts: admissions read the upvalue, so an
-- AppData.lua assignment changes what a surface prints and nothing the queue does.
BBB.MAX_WORKFLOW_RECEIPT_ROWS = MAX_WORKFLOW_RECEIPT_ROWS

-- The nine events of receipt schema 2, in the wire's order, as an array surfaces iterate.
BBB.WORKFLOW_RECEIPT_EVENTS = {
    "plan_loaded", "plan_rejected", "task_acknowledged", "task_shown",
    "task_skipped", "task_blocked", "action_attempted",
    "action_result_observed", "task_completed",
}

local WORKFLOW_EMITTED_EVENTS = {}
for _, event in ipairs(BBB.WORKFLOW_RECEIPT_EVENTS) do
    WORKFLOW_EMITTED_EVENTS[event] = true
end

-- The two plan-level events, which forbid a taskUid; the rule runs both ways, since a
-- plan-level row with a task would be classified as an acknowledgement.
local PLAN_LEVEL_EVENTS = {
    plan_loaded = true,
    plan_rejected = true,
}

-- The five events the overflow ladder never takes: the player's own answer,
-- the addon's refusal, or an observed outcome with no other route to the site.
local PROTECTED_EVENTS = {
    plan_rejected = true,
    task_acknowledged = true,
    task_skipped = true,
    action_result_observed = true,
    task_completed = true,
}

-- The events that END a task's story, read by tiers 3 and 4 of the ladder.
local RESOLVING_EVENTS = {
    action_result_observed = true,
    task_completed = true,
    task_skipped = true,
}

-- Tier 5's victims: capability refusals. In a capability storm every task blocks with no
-- terminal event, so tiers 1-4 yield nothing and the storm's own rows must go instead.
local CAPABILITY_REFUSALS = {
    adapter_unsupported = true,
    adapter_disabled = true,
    schema_unsupported = true,
}

-- The per-event reason vocabularies, mirroring the wire's RECEIPT_REASON_CODES_BY_EVENT.
-- The five events with no codes are listed explicitly, and a code outside its own event's
-- set is refused here, so no arbitrary strings cross the wire.
local PLAN_REJECTED_REASONS = {
    "schema_unsupported", "expired", "sequence_regression", "account_mismatch",
    "validation_failed", "truncated",
}

-- Spec 02 §5.7c's codes, spec 05's crafting three, spec 07's logistics sets, and two
-- program tokens: `harness_only` and `price_entitlement_required`, reserved words no
-- shipped path emits today.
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

-- The player-owned outcomes. `below_min` tells the site a task cannot run at the
-- configured floor, which `price_moved` would not.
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

-- The one payload the vocabulary carries. `unknown` is a first-class outcome: the legacy
-- AH lane publishes no per-action result, and calling that `failed` would be false.
BBB.WORKFLOW_RECEIPT_RESULTS = { "confirmed", "failed", "cancelled", "unknown" }

local RECEIPT_RESULTS = {}
for _, result in ipairs(BBB.WORKFLOW_RECEIPT_RESULTS) do
    RECEIPT_RESULTS[result] = true
end

-- The two results that REQUIRE a reason code; every other result forbids one.
local RESULTS_REQUIRING_REASON = { failed = true, cancelled = true }

-- The wire's ULID length, re-declared because WorkflowPlan.lua keeps its machinery
-- file-local.
local WORKFLOW_TASK_UID_LENGTH = 26

-- Postgres int4: a value past it is a row the server refuses, not one to spend an
-- ordinal on.
local MAX_RECEIPT_INT4 = 2147483647

-- Mirrors WorkflowPlan.lua's MAX_WORKFLOW_DEVICE_REF_BYTES (an ASCII ref).
local MAX_WORKFLOW_DEVICE_REF_BYTES = 64

-- The adapter-family token a caller names for the family-wide emission dedupe: local only,
-- but persisted inside a mark key, so bounded and colon-free.
local MAX_RECEIPT_FAMILY_BYTES = 32

-- The positive-safe-integer shape every ordering token and identifier is held to.
local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

local function readDbGlobal(db)
    return db.global
end

-- Is a reason code required, permitted or forbidden on this row? Forbidden for the five
-- silent events; required for `plan_rejected`; for `action_result_observed` required on
-- `failed` or `cancelled` and forbidden otherwise; optional for `task_blocked` and
-- `task_skipped`, since an unnamed refusal is still evidence.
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

-- The per-event payload contract (the wire's RECEIPT_PAYLOAD_SCHEMAS). Returns a COPY to
-- store, frozen with the row like every idempotency component, and whether the shape was
-- admissible. Strict both ways: the eight silent events carry nothing, and an unknown key
-- in the ninth is refused.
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

-- ── The family-wide emission dedupe ──────────────────────────────────────────
--
-- A family with no evidence for a flavor is `adapter_unsupported` visibly, but once per
-- (generation, deviceRef, planSequence, family, reason) rather than once per task, so a
-- failed probe does not become hundreds of rows. Opt-in: a caller naming a `family` asserts
-- the fact is about the family; a per-task refusal names none. The mark key is
-- unambiguous (family `^[%w_]+$`, a closed reason, the ref last) and the sequence renders
-- through `%.0f`, never tostring's `%.14g` or `%d`, which wraps past 2^31.
local function blockMarkKey(sequence, deviceRef, family, reason)
    return family .. ":" .. (reason or "-") .. ":" .. ("%.0f"):format(sequence)
        .. ":" .. deviceRef
end

-- The marks are scoped to ONE plan sequence: a new sequence clears them, which bounds them
-- without a cap that would silently stop deduping.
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

-- The APPLY-FAULT marks, bounded twice: a new SEQUENCE clears them (no older key can match
-- again), and a COUNT ceiling clears them too, since one sequence can be refused under
-- several origin refs. A clear costs at most one duplicate row with a unique key.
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

-- PEEK at the store without creating or resetting it: the sub-table only when it is
-- scoped to the CURRENT generation, so another era's marks never decide this era's
-- evidence and observing plan state never writes bookkeeping.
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

-- ── Delivered acknowledgements ───────────────────────────────────────────────
--
-- A `task_acknowledged` row is the player's answer to a note, and the Tasks section shows
-- the note `done` from it. Reclamation takes the row once delivered while the site keeps
-- the task in the plan, so the walk leaves one mark per delivered answer (uid keyed to the
-- revision): the answer is held by the queue or the mark, never both. A row the capture
-- floor drops leaves no mark, since the site never learns it. Marks for tasks the
-- resident plan no longer carries are dropped, and a count ceiling keeps the newest.
local MAX_ACK_MARKS = 200

-- A READ-ONLY mirror, like `BBB.MAX_WORKFLOW_RECEIPT_ROWS` and for its reason.
BBB.MAX_WORKFLOW_ACK_MARKS = MAX_ACK_MARKS

-- The resident plan's task uids as a set, or nil where no plan answers.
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

-- Record the answers one walk took, oldest first.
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
        -- Past the ceiling with nothing to prune against: keep this walk's newest.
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

-- Whether one removed row is an answer worth a mark: an in-contract acknowledgement.
local function answerRow(held)
    return type(held) == "table" and held.event == "task_acknowledged"
        and type(held.taskUid) == "string" and validSafeInteger(held.taskRevision)
end

-- ── Reclamation over APP_INFO ────────────────────────────────────────────────
--
-- Drop every row the helper has delivered, against the validated
-- `receiptsUploadedThrough` stamp: only for the store's own generation, only rows captured
-- under the stamp's own deviceRef (a queue can mix refs across a token renewal), and an
-- unreadable stamp prunes nothing. A queue is easier to re-send than to un-delete.
--
-- The validated stamp for THIS store's generation, read once per touch so the ordinal
-- floor and the prune see the same acknowledgement.
local function uploadedStamp(self, store)
    if type(self.UploadedThrough) ~= "function" then return nil end
    local ok, stamp = pcall(self.UploadedThrough, self, "receipts")
    if not ok or type(stamp) ~= "table" then return nil end
    if stamp.generation ~= store.generation then return nil end
    return stamp
end

-- The stamps for the refs in force before a token renewal, which the current stamp never
-- covers (BBB:UploadedThroughPriorRefs), each applied on the same terms; without them the
-- last session before every renewal stayed queued for good.
local function priorStamps(self, store)
    if type(self.UploadedThroughPriorRefs) ~= "function" then return nil end
    local ok, stamps = pcall(self.UploadedThroughPriorRefs, self, "receipts")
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

-- The earlier refs' stamps as one remembered string, so an unchanged re-render walks
-- nothing. `%.0f`, never `%d`, which wraps past 2^31 on a 32-bit long.
local function priorMemo(prior)
    local parts = {}
    for index, stamp in ipairs(prior) do
        parts[index] = stamp.deviceRef .. ":" .. ("%.0f"):format(stamp.captureOrdinal)
    end
    return table.concat(parts, ",")
end

-- THE ORDINAL NEVER RESTARTS BELOW AN ACKNOWLEDGEMENT: APP_INFO can survive a
-- SavedVariables loss the store does not, and re-minting acknowledged ordinals would both
-- reclaim the new rows unsent and re-use a dedupe key component. A floor, never a rewind,
-- across every ref's stamp, since the ordinal space is the generation's. Gaps are harmless.
local function resumeOrdinal(store, stamp, prior)
    if stamp ~= nil and validSafeInteger(stamp.captureOrdinal)
        and stamp.captureOrdinal >= store.nextOrdinal then
        store.nextOrdinal = stamp.captureOrdinal + 1
    end
    if prior ~= nil then
        for _, earlier in ipairs(prior) do resumeOrdinal(store, earlier, nil) end
    end
end

-- Whether the walk has a NEW stamp to apply: the helper re-renders APP_INFO every sync, so
-- walking on every admission would be the store's dominant cost.
local function reclaimDue(store, stamp, prior)
    if stamp ~= nil and (store.reclaimedRef ~= stamp.deviceRef
        or store.reclaimedOrdinal ~= stamp.captureOrdinal) then
        return true
    end
    return prior ~= nil and store.reclaimedPriorRefs ~= priorMemo(prior)
end

-- Whether one row is one the stamp says the server has taken; shared with survivingRows.
local function deliveredUnder(held, stamp)
    return type(held) == "table"
        and held.deviceRef == stamp.deviceRef
        and validSafeInteger(held.captureOrdinal)
        and held.captureOrdinal <= stamp.captureOrdinal
end

-- The same question over the current stamp and every earlier ref's.
local function deliveredUnderAny(held, stamp, prior)
    if stamp ~= nil and deliveredUnder(held, stamp) then return true end
    if prior ~= nil then
        for _, earlier in ipairs(prior) do
            if deliveredUnder(held, earlier) then return true end
        end
    end
    return false
end

-- The walk; every `task_acknowledged` row it takes leaves its mark.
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

-- ── The capture-floor prune ──────────────────────────────────────────────────
--
-- Reclamation drops what the server HAS taken; this drops what it will never be offered.
-- On a grant the helper records the highest `clientObservedAt` on disk as the capture
-- floor and its send permit refuses every row AT OR BELOW it forever (sync.rs
-- receipt_within_consent). With five events protected, those rows would otherwise sit
-- undroppable. Walked once per advance against a persisted mark that never moves down.
-- It ignores consent on purpose: a revoked lane's rows can ship after a re-grant, these
-- cannot. Fail closed toward keeping evidence: an unreadable floor walks nothing, and a
-- row whose own stamp is out of contract is kept. The walk writes no receipt of its own.
--
-- The floor this store has still to walk, or nil.
local function floorDue(self, store)
    if type(self.ReceiptsCaptureFloor) ~= "function" then return nil end
    local ok, floor = pcall(self.ReceiptsCaptureFloor, self)
    if not ok or not validSafeInteger(floor) then return nil end
    local mark = store.receiptsPrunedFloor
    if validSafeInteger(mark) and floor <= mark then return nil end
    return floor
end

-- Whether one row sits at or below the floor; shared with survivingRows.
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

-- The rows a held store WOULD keep once both walks ran, found without running either (the
-- same predicates, no write). Where neither has anything pending, the store's own array is
-- returned; a caller only reads it.
local function survivingRows(self, store)
    local stamp, prior = uploadedStamp(self, store), priorStamps(self, store)
    if not reclaimDue(store, stamp, prior) then stamp, prior = nil, nil end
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

-- The writable store, created on first use and RESET whenever its generation is not the
-- current one, rows and watermarks included (captureOrdinal resets only on rotation). Two
-- corruption postures: `nextOrdinal` or `rows` corrupt under a matching generation fail
-- CLOSED (a counter that cannot prove it was not rewound cannot prove non-reuse, and the
-- rows are evidence); the dedupe bookkeeping heals at use, costing at most one duplicate
-- row with a unique key.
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
    -- The ordinal floor BEFORE the prune.
    local stamp, prior = uploadedStamp(self, store), priorStamps(self, store)
    resumeOrdinal(store, stamp, prior)
    reclaimUploaded(self, store, stamp, prior)
    -- AFTER the reclamation: what the server took leaves as delivered first.
    pruneCaptureFloor(self, store)
    return store
end

-- Has (deviceRef, sequence) moved PAST the recorded watermark? A missing or corrupt
-- watermark reads as none, so corruption heals toward at most one duplicate row. Sequences
-- are monotonic per (generation, deviceRef), so one pair stands for every sequence seen.
local function pastWatermark(ref, seq, deviceRef, sequence)
    if type(ref) ~= "string" or not validSafeInteger(seq) then return true end
    if ref ~= deviceRef then return true end
    return sequence > seq
end

-- One bounded, non-finite-proof increment of the overflow counter.
local function bumpOverflow(store)
    local n = tonumber(store.overflow)
    if not n or n ~= n or n < 0 or n >= math.huge then n = 0 end
    store.overflow = n + 1
end

-- The queue cap for this write: the resident plan's `receiptQueueMax` (re-checked here),
-- else the shipped default, both under the structural ceiling.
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

-- The index of the row the ladder takes next, or nil. Five tiers, oldest first within
-- each, tier N exhausted before N+1:
--   1. `plan_loaded`, which the server reconstructs from its delivery record;
--   2. `task_shown`, implied by any later event of the task;
--   3. an `action_attempted` whose task carries a resolving event;
--   4. a `task_blocked` whose task carries a LATER resolving event (an earlier one is a
--      different episode);
--   5. a `task_blocked` naming a CAPABILITY refusal, unconditionally.
-- The resolution index is built only when tiers 1-2 yield nothing.
local function ladderVictim(rows)
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "plan_loaded" then return i end
    end
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "task_shown" then return i end
    end

    -- The HIGHEST index per task: tier 4 asks whether a resolution comes after the block.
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

-- Admit one row against the cap: run the ladder until the newcomer fits; a PROTECTED
-- newcomer with nothing to take appends past the declared cap, up to the structural
-- ceiling; an unprotected one is itself the drop. Every drop and refusal is counted.
local function admitRow(store, cap, row)
    local rows = store.rows
    -- A plan may LOWER the cap below the queue's size, so eviction repeats until the
    -- newcomer fits or no tier yields a victim.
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
        -- Protection never crosses the structural ceiling: past it the file is at risk.
        if #rows >= MAX_WORKFLOW_RECEIPT_ROWS then
            bumpOverflow(store)
            return false
        end
    end
    rows[#rows + 1] = row
    return true
end

-- ── The one admission chokepoint ─────────────────────────────────────────────
--
-- Every receipt row enters SavedVariables here. Producers decide WHEN; this decides
-- WHETHER: the closed event subset FIRST, then the wire shape, `tasks` consent, a usable
-- clock, a readable generation-scoped store and the cap. Returns true, or false and a
-- closed refusal word.
--
--   event   — one of WORKFLOW_EMITTED_EVENTS.
--   details — { planSequence, deviceRef, taskUid?, taskRevision?, reasonCode?, payload?,
--             family? }. `deviceRef` is the CAPTURE-TIME origin ref, frozen per row
--             because the bearer renews while queued rows do not. Task-level events
--             require the uid/revision pair and plan-level ones refuse it. `payload`
--             belongs to `action_result_observed` alone. `family` is local, for the
--             family-wide dedupe.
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
    local family = details.family
    if family ~= nil then
        -- `[%w_]`: families such as `vendor_sell` carry an underscore. Still colon-free.
        if type(family) ~= "string" or #family == 0
            or #family > MAX_RECEIPT_FAMILY_BYTES or not family:find("^[%w_]+$") then
            return false, "invalid_family"
        end
    end
    if not self:TaskSyncAllowed() then return false, "consent" end
    -- The clock is a KEY COMPONENT, so a clockless client mints nothing. Floored to whole
    -- seconds so the millis derivation is exact.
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
        -- Stored only where the vocabulary carries one: the helper defaults `{}`.
        payload = payload,
        -- Frozen idempotency components: generation, capture instant, ordinal.
        accountGeneration = store.generation,
        clientObservedAt = math.floor(now),
        captureOrdinal = store.nextOrdinal,
        deviceRef = deviceRef,
    }
    if not admitRow(store, queueCap(self), row) then return false, "overflow" end
    if family then markBlock(store, sequence, deviceRef, family, reason) end
    -- Consumed only by an append, so nextOrdinal stays one past the highest ever stored.
    store.nextOrdinal = store.nextOrdinal + 1
    return true
end

-- The stamps a receipt carries: the resident plan's sequence and device ref, paired with
-- the task's uid and revision (both nil for a plan-level row). A fresh table, or nil when
-- the plan state cannot be read or names no sequence (NOT NULL on the wire).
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

-- ── plan_loaded — the acceptance observer ────────────────────────────────────
--
-- Fired by WorkflowPlan.lua's acceptance seam on every accepted chunk, and on every
-- delivery of the plan already in force, and handed nothing.
-- Emitted once per (generation, deviceRef, sequence): the helper re-renders an unchanged
-- plan every sync. The watermark advances only on a successful write, so a refused capture
-- retries at the next acceptance. A legacy unsequenced plan emits nothing (plan_sequence is
-- NOT NULL on the wire), and neither does a plan from another generation.
local function onWorkflowPlanAccepted()
    local self = BBB
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    -- An acceptance ends the "refused since the last acceptance" span, so the apply-fault
    -- marks end with it. Peek only.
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

-- ── plan_rejected — the plan-state sweep ─────────────────────────────────────
--
-- Reads WorkflowPlan.lua's plan state once and writes the rejection evidence it implies,
-- at boot and on every /bbb tasks read:
--   * the APPLY-TIME fault: one row per (reason, sequence, ref) between acceptances. A
--     refusal that cannot name its sequence or ref writes no row (both are required on
--     the wire); the player still sees the fault in chat and /bbb tasks.
--   * EXPIRY: exactly one plan_rejected(expired) row per plan sequence, however many reads
--     observe it, through a persisted watermark that advances only on a successful write.
--     "clockless" is not an expiry.
-- An expiry no read observes writes nothing.
function BBB:CaptureWorkflowPlanReceipts()
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    local generation = self:CollectionGeneration()
    if not generation then return end

    -- The fault row's origin is the REFUSED chunk's own ref (lastRejectedDeviceRef), never
    -- the resident plan's; a chunk that names none writes no row.
    local reason, faultSeq = state.lastRejectedReason, state.lastRejectedSequence
    if REASON_SETS.plan_rejected[reason] and validSafeInteger(faultSeq)
        and type(state.lastRejectedDeviceRef) == "string" then
        -- The mark key is the receipt identity: reason, sequence and ref (a renewal
        -- restarts sequences at 1). Unambiguous with the ref last; the sequence renders
        -- through %.0f, never tostring.
        local key = reason .. ":" .. ("%.0f"):format(faultSeq)
            .. ":" .. state.lastRejectedDeviceRef
        local held = peekStore(self)
        -- Scoped to the offending sequence (see markFault).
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

-- Whether a task kind is one of the note kinds (Actions.lua's ACTION_NOTE_KINDS, read at
-- call time), the only ones the player acknowledges. Unpublished, nothing is.
local function isNoteKind(kind)
    local list = BBB.ACTION_NOTE_KINDS
    if type(list) ~= "table" then return false end
    for i = 1, #list do
        if list[i] == kind then return true end
    end
    return false
end

-- Has this (taskUid, revision) been acknowledged this generation? Answered from the rows:
-- task_acknowledged is protected, so within a generation the row is the durable record.
-- Disk-borne rows are shape-checked first.
local function alreadyAcknowledged(store, uid, revision)
    for _, row in ipairs(store.rows) do
        if type(row) == "table" and row.event == "task_acknowledged"
            and row.taskUid == uid and row.taskRevision == revision then
            return true
        end
    end
    return false
end

-- Has the player answered this task revision? The DISPLAY question (UI/ViewTasks.lua):
-- true for a standing row or a delivered answer's mark. Read-only, through the peek, and
-- read as the next touch will leave the store, so the answer does not flip when it runs.
-- Not the /bbb tasks ack duplicate check, which reads the rows alone. Two answers: whether
-- the player answered, and whether the helper has delivered it. false, false for anything
-- that is not a uid and a whole revision.
function BBB:WorkflowTaskAcknowledged(taskUid, revision)
    if type(taskUid) ~= "string" or not validSafeInteger(revision) then
        return false, false
    end
    local store = peekStore(self)
    if not store or type(store.rows) ~= "table" then return false, false end
    local marks = store.ackMarks
    if type(marks) == "table" and marks[taskUid] == revision then return true, true end
    local stamp = uploadedStamp(self, store)
    if not reclaimDue(store, stamp) then stamp = nil end
    local floor = floorDue(self, store)
    local answered = false
    for _, row in ipairs(store.rows) do
        if type(row) == "table" and row.event == "task_acknowledged"
            and row.taskUid == taskUid and row.taskRevision == revision then
            -- The reclamation runs first and marks what it takes, whatever the floor says.
            if stamp ~= nil and deliveredUnder(row, stamp) then return true, true end
            if not (floor ~= nil and fencedBy(row, floor)) then answered = true end
        end
    end
    return answered, false
end

-- ── task_acknowledged — the `/bbb tasks ack <number>` action ─────────────────
--
-- The player acknowledges a rendered task by the DISPLAY number /bbb tasks printed,
-- resolved against the same validated, display-ordered records, so the number read and
-- the task acknowledged cannot drift. Every arm prints what happened and what to do next.
-- Through BBB:WorkflowTasks, so the read-time choke applies: an expired plan offers nothing.
function BBB:AcknowledgeWorkflowTask(indexArg, shown)
    if not self.Print then return end
    -- The acknowledge attempt IS a read of the plan state.
    self:CaptureWorkflowPlanReceipts()
    local index = tonumber(indexArg)
    -- A number past 32 bits is none the list holds, nor one the client's %d can say.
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
        -- /bbb tasks's own sentence, the no-lane and standalone variants included.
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
    -- A task_acknowledged row is the player's answer to a note, and the website reads it
    -- as the task done: an action task is done by doing it, so it takes no answer here,
    -- as the window offers Acknowledge only on a note.
    if not isNoteKind(task.kind) then
        self:Print(BBB.FormatLabel("CMD_TASKS_ACK_NOT_NOTE",
            "Task %d is not a note, so it takes no acknowledgement: the window's Tasks"
            .. " section shows where to do it.", index))
        return
    end
    if not self:TaskSyncAllowed() then
        -- Off only where the desktop app's own policy says so; no policy, or one this
        -- account era cannot read, is not a switch the player turned (UI/ViewTasks.lua).
        local policy = BBB.appInfo
        if type(policy) == "table" and policy.taskSyncEnabled == false then
            self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_SYNC_OFF",
                "Results of tasks you run in game is off in the desktop app's Settings,"
                .. " under Characters and gold, so acknowledgements are not kept."))
        else
            self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_SYNC_UNKNOWN",
                "The desktop app has not turned on Results of tasks you run in game, so"
                .. " acknowledgements are not kept."))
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
        -- A press on the Tasks section is answered by its own row.
        if not shown then
            self:Print(BBB.FormatLabel("CMD_TASKS_ACK_OK",
                "Task %d acknowledged. /reload or log out to sync.", index))
        end
    else
        -- Reachable: a legacy plan has no sequence, a clock can fail, a store can be
        -- unreadable.
        self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_FAILED",
            "The acknowledgement could not be recorded")
            .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com."))
    end
end

-- Registered with WorkflowPlan.lua's acceptance seam at FILE LOAD: plans are accepted
-- only once SavedVariables are open, long after every file is sourced.
if type(BBB.SetWorkflowPlanAcceptObserver) == "function" then
    BBB:SetWorkflowPlanAcceptObserver(onWorkflowPlanAccepted)
end

-- The queue cap this lane ENFORCES, as a number. Published separately from
-- WorkflowReceiptCapacity because that one walks receiptStore, which creates and heals the
-- store; a diagnostic must not. One derivation (queueCap) for both.
function BBB:WorkflowReceiptQueueCap()
    return queueCap(self)
end

-- The readings WorkflowReceiptCapacity and its peek both answer with, spelled once.

-- The revoked arm's reading.
local function revokedCapacity(self)
    local held = peekStore(self)
    local rows = held and type(held.rows) == "table" and #held.rows or 0
    return { rows = rows, cap = queueCap(self), ceiling = MAX_WORKFLOW_RECEIPT_ROWS,
        droppable = false, full = false }
end

-- No store can be read at all.
local function unreadableCapacity()
    return { rows = 0, cap = 0, ceiling = MAX_WORKFLOW_RECEIPT_ROWS,
        droppable = false, full = false }
end

-- The one derivation over the rows a reader holds: the counts and the predicate.
local function capacityOver(self, rows)
    local cap = queueCap(self)
    local held = #rows
    local droppable = ladderVictim(rows) ~= nil
    return {
        rows = held,
        cap = cap,
        ceiling = MAX_WORKFLOW_RECEIPT_ROWS,
        droppable = droppable,
        -- At the cap with nothing the ladder may take: a protected newcomer would still be
        -- admitted, but a surface about to CREATE money rows stops here.
        full = held >= cap and not droppable,
    }
end

-- Whether this queue can still take a money row, and the numbers behind the answer:
-- `{ rows, cap, ceiling, droppable, full }`. A queue full of protected rows makes the
-- money surfaces stop arming and ask for a /reload (which lets the helper drain), the one
-- branch that neither drops evidence nor grows the file. `full` is false where no store
-- can be read (nothing is captured, and one lane must not gate another) and on a revoked
-- lane (the store refuses new rows anyway, and a reload cannot help); that arm reads
-- through the peek.
function BBB:WorkflowReceiptCapacity()
    if type(self.TaskSyncAllowed) == "function" and not self:TaskSyncAllowed() then
        return revokedCapacity(self)
    end
    local store = receiptStore(self)
    if not store then return unreadableCapacity() end
    return capacityOver(self, store.rows)
end

-- The same answer, READ-ONLY: nothing created, reset, healed or walked, for a view that
-- only repaints (the gate's walk minted a store on every repaint). The same five fields
-- in every state, mirroring the gate's answers; a held store is counted through
-- survivingRows, so a pending acknowledgement or floor reads as applied.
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
