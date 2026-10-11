-- WorkflowReceipts.lua — the in-game half of the evidence lane (ECW-W1-10).
--
-- An append-only collector recording what actually happened to delivered
-- workflow plans, into `db.global.workflowReceipts`, under the FOURTH consent
-- lane (task-sync/receipts — Bridge:TaskSyncAllowed). Receipts are facts, not
-- commands: the addon records, the helper transmits (ECW-W1-08), the server
-- judges. Governing contracts: this repo's docs/workflow-plans-design.md §3.6
-- (naming and the Wave 1 subset are D14-pinned), and the backend spec
-- docs/specs/economy-workspace-sync-spine.md §2.6 + §3.4 (row shape,
-- idempotency-key derivation, event table) in TheMizeGuy/BootyBayBroker.
--
-- RECEIPT SCHEMA 2 EMITS NINE EVENTS AND ONLY NINE (economy-suite program
-- section 2.2, spec 02 section 5.7): `plan_loaded`, `plan_rejected`,
-- `task_acknowledged`, `task_shown`, `task_skipped`, `task_blocked`,
-- `action_attempted`, `action_result_observed`, `task_completed`. Schema 2
-- ACTIVATES the six the shipped vocabulary reserved and adds nothing — a
-- widening is a receipt schema-version bump on the wire, never a local edit,
-- and `RECEIPT_EVENTS_ALL == 9` is a regression pin both sides carry.
--
-- The eight LEDGER-evidence kinds (`post_observed`, `purchase_observed`, the
-- rest) are deliberately NOT here. Conductor ruling D-B.2 moved the player's
-- own money observations onto their own upload lane with their own consent
-- purpose, so `workflow_receipts` does not change shape at all: no
-- `observation_key`, no nullable `planSequence`, no tenth event. A money fact
-- that is both a task receipt and ledger evidence is recorded on BOTH lanes
-- independently, neither gated on the other's grant, and the lane split is
-- what makes the drop ladder's "an answer is never the row that goes" promise
-- structural rather than a priority ordering that has to hold under load.
--
-- WHAT A ROW CARRIES, and why the fields are frozen at creation. The server's
-- dedupe key is sha256_hex over the tuple (accountGeneration, planSequence,
-- taskUid-or-"-", event, clientObservedAtMillis, captureOrdinal) — backend
-- spec §3.4. The hash itself is computed by the HELPER at upload; what the
-- spec requires of this side is that every COMPONENT is fixed once, when the
-- row is created in SavedVariables, and stored with it — recomputing a
-- component later (a re-read clock above all) would mint a different key for
-- the same event and defeat the dedupe. `clientObservedAt` is stored in epoch
-- SECONDS, the unit every other stamp in this addon uses (BBB:ServerNow);
-- millis is the deterministic ×1000 of the stored value, so deriving it at
-- upload re-reads no clock and stays stable across retries and restarts.
-- `captureOrdinal` is the monotonic per-generation counter §3.4 demands:
-- persisted beside the queue, never reset on /reload or a clock change, reset
-- ONLY by account-generation rotation — the counter, not the clock, carries
-- uniqueness.
--
-- FLUSH SEMANTICS ARE SAVEDVARIABLES SEMANTICS: rows reach disk only on
-- /reload, logout or quit, like every other collector's data. A crash loses
-- rows not yet flushed. That is ACCEPTED Wave 1 behavior, documented here
-- rather than fixed — there is no live-flush API to fix it with, and durable
-- history lives on the website, not in SavedVariables (design §3.6).
--
-- GENERATION SCOPING (exit-matrix row 3, the addon half): the whole store —
-- rows, ordinal, dedupe watermarks — is scoped to one account generation. A
-- rotation resets it: evidence captured under the old account era is
-- discarded rather than carried, because the helper's drain is
-- generation-gated and would never ship it, and rows that can never ship are
-- dead weight in a budgeted file. Discarding unshipped rows at an account
-- boundary is the same accepted-loss family as the crash case above.
--
-- CONSENT: rows are written ONLY under an active 'tasks' grant
-- (Bridge:TaskSyncAllowed — `taskSyncEnabled` in desktop-written APP_INFO,
-- ADR 0022 D5 per-lane). No other lane's consent opens this one and this one
-- opens no other; plan DOWNLOAD and the `/bbb tasks` display are delivery,
-- not collection, and stay ungated. A revocation stops NEW captures and HOLDS
-- the queue (exit-matrix row 8: the helper stops draining; the server's
-- revocation floor blocks any pre-revocation row after a re-grant) — it does
-- not delete rows here, deliberately, so a re-grant does not find the
-- player's own answers erased.
--
-- THE QUEUE IS BOUNDED AND ITS OVERFLOW IS NOT A FREE CHOICE (design §3.6,
-- spec 02 §5.7c): the cap is the accepted plan's own declared
-- `receiptQueueMax` (validated at admission by Bridge), else the shipped
-- default below, both under a structural ceiling. FIVE of the nine events are
-- PROTECTED — `plan_rejected`, `task_acknowledged`, `task_skipped`,
-- `action_result_observed`, `task_completed` — because each is the player's
-- own answer, the addon's refusal, or an outcome the website has no other way
-- to learn, so none of them is ever the row that goes, even when honoring that
-- means the queue runs past the declared cap. The four droppable ones leave
-- through a FIVE-TIER ladder, oldest-first within each tier and tier N
-- exhausted before tier N+1; every drop increments a local overflow count that
-- is itself protected. The count is LOCAL: `/bbb tasks receipts` reports it, and
-- neither the helper nor the receipts envelope carries it to the website today
-- (design §3.6).
--
-- RECLAMATION IS WHY THE LADDER'S PROMISE IS KEEPABLE. With five of nine
-- events protected, an active seller's queue fills with undroppable rows in
-- days and then refuses every later row FOREVER — permanent, silent loss on an
-- owner-goal feature. The channel already exists: after a batch the server
-- accepts, the helper stamps `receiptsUploadedThrough = {deviceRef,
-- captureOrdinal, generation}` into `APP_INFO`, and this store prunes every
-- row at or below that stamp for that (deviceRef, generation). The rows captured
-- under the ref before a ~30-day token renewal are covered by their own stamps,
-- one per earlier ref (`receiptsUploadedThroughPriorRefs`), on the same terms, so a
-- renewal no longer strands its last session's rows in the queue for good. The
-- stamp is read through `BBB:UploadedThrough("receipts")`, which fails closed
-- WHOLE-STAMP: a malformed one reads as "no acknowledgement" and prunes
-- NOTHING, never as "prune everything" — a queue is far easier to re-send than
-- to un-delete. The two watermarks are excluded from `appInfoSemanticTuple`
-- for the same reason (Bridge.lua): a batch acknowledgement does not advance
-- `policySequence`, so every stamp arrives as an equal-sequence re-render, and
-- a tuple that carried it would refuse the whole payload and disarm every lane
-- because a queue drained.
--
-- THE CAPTURE FLOOR IS THE SECOND PRUNE, and it drops the opposite set: not what
-- the server has taken but what it will never be offered. On a grant the helper
-- records the highest `clientObservedAt` already on disk as the lane's capture
-- floor and delivers it as `receiptsCaptureFloor`; its send-time permit then
-- refuses every row at or below that value forever (`sync.rs`'s
-- `receipt_within_consent`, over a floor `settings.rs` only ever RAISES). Read
-- through `BBB:ReceiptsCaptureFloor()`, which answers 0 for every unknown, and
-- walked ONCE per advance against the persisted `receiptsPrunedFloor` mark. It is
-- not in conflict with the consent paragraph above: a revoked lane keeps rows a
-- re-grant can still ship, while a row under the monotonic floor can never ship
-- whatever the player decides next, so the walk consults the floor and nothing
-- else.

local ADDON_NAME, BBB = ...

-- The shipped queue cap, matching the backend spec §9 default ("Receipt queue
-- in SavedVariables: 500 rows — ~2.5 plans' worth of events survive an
-- offline stretch"). Read through BBB.StoredBound at use, like every other
-- tunable this addon ships: AppData.lua loads after this file and may carry a
-- deliberate override, and an unreadable override must fall back to the
-- shipped value rather than unbounding the queue.
BBB.WORKFLOW_RECEIPT_QUEUE_MAX = BBB.WORKFLOW_RECEIPT_QUEUE_MAX or 500

-- Structural ceiling over the plan-declared cap, mirroring Bridge's
-- MAX_WORKFLOW_TASKS: the declared `receiptQueueMax` is validated to be a
-- positive safe integer, which still admits 2^52, and a hand-edited limits
-- block must not authorize an unbounded table in a file whose node budget is
-- shared with every other collector (Collectors.lua documents the sum).
local MAX_WORKFLOW_RECEIPT_ROWS = 2000

-- A READ-ONLY mirror of the ceiling, published so a readout surface can print
-- it. Deliberately not a tunable: every admission reads the upvalue above, so
-- an AppData.lua that assigns this key after load changes what a surface
-- PRINTS and nothing about what the queue DOES. Lowering a shipped structural
-- ceiling would meet an existing over-cap queue with no stated behaviour,
-- which is why it is not a lever at all (spec 02 §5.7c).
BBB.MAX_WORKFLOW_RECEIPT_ROWS = MAX_WORKFLOW_RECEIPT_ROWS

-- The nine events of receipt schema 2, in the wire's own order. Published as
-- an ARRAY because surfaces iterate it (Actions.lua's vocabularies state the
-- same rule): a membership table alone gives a readout nothing to walk.
-- Extending it is a receipt schema-version bump on the wire contract, never a
-- local edit.
BBB.WORKFLOW_RECEIPT_EVENTS = {
    "plan_loaded", "plan_rejected", "task_acknowledged", "task_shown",
    "task_skipped", "task_blocked", "action_attempted",
    "action_result_observed", "task_completed",
}

local WORKFLOW_EMITTED_EVENTS = {}
for _, event in ipairs(BBB.WORKFLOW_RECEIPT_EVENTS) do
    WORKFLOW_EMITTED_EVENTS[event] = true
end

-- The two events §5.7's table marks "taskUid: forbidden". Stated as its own
-- set because the coherence rule below runs in BOTH directions: a plan-level
-- event carrying a task would be classified server-side as if it were an
-- acknowledgement, and a task-level event naming no task describes nothing the
-- site can act on.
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

-- The events that END a task's story. Tier 3 reads this set as "the attempt is
-- implied by its own result" and tier 4 as "the block was resolved" — spec
-- §5.7c words them differently and both name this same set, so it is declared
-- once rather than twice with a chance to disagree.
local RESOLVING_EVENTS = {
    action_result_observed = true,
    task_completed = true,
    task_skipped = true,
}

-- Tier 5's victims: the refusals that say a family cannot run on this client
-- at all. Under a capability storm every task blocks with NO terminal event,
-- so tiers 1-4 yield nothing and the queue would refuse the newcomer — which
-- is the player's own answer, exactly the row the ladder promised never to
-- drop. Tier 5 makes the storm's own rows the victims instead.
local CAPABILITY_REFUSALS = {
    adapter_unsupported = true,
    adapter_disabled = true,
    schema_unsupported = true,
}

-- The per-event reason vocabularies, mirroring the wire's
-- `RECEIPT_REASON_CODES_BY_EVENT` member for member. One `reason_code` column,
-- four disjoint sets, five events that carry none — and the five are listed
-- explicitly rather than defaulted, so an event added to the vocabulary
-- without a decision fails this annotation instead of inheriting "no codes" by
-- accident. A code outside its OWN event's set is a row the server refuses per
-- row as malformed, so it is refused here first: no arbitrary error strings or
-- Lua text cross the wire.
local PLAN_REJECTED_REASONS = {
    "schema_unsupported", "expired", "sequence_regression", "account_mismatch",
    "validation_failed", "truncated",
}

-- Spec 02 §5.7c's twenty-three, then spec 05's crafting three, spec 07's
-- logistics sets, and the two program tokens: `harness_only` (ruling B.6 —
-- a family enabled against harness rather than live-client evidence
-- receipts that third state rather than claiming a verification nobody
-- performed; no shipped flavor produces it any more, which `Actions.lua`
-- explains) and `price_entitlement_required` (ESC-02's reserved
-- fallback arm, which the compiler does not emit today but the addon needs a
-- word for the day it does).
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

-- The player-owned outcomes. `below_min` is spec 03's: an auctioning floor
-- refusal is that domain's most common skip, and reporting `price_moved` for
-- it tells the site something true but useless — it cannot learn the task is
-- unexecutable at the configured floor and re-ships it.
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

-- The one payload the vocabulary carries, and the only one §5.7c's node budget
-- bills. `unknown` is a first-class outcome rather than a failure: the legacy
-- AH lane publishes no per-action result signal at all, so "the click happened
-- and the client said nothing" is what honestly happened, and collapsing it
-- into `failed` would mint a false negative exactly where the ledger lane's
-- `confirm_time_unverified` basis exists to stay honest.
BBB.WORKFLOW_RECEIPT_RESULTS = { "confirmed", "failed", "cancelled", "unknown" }

local RECEIPT_RESULTS = {}
for _, result in ipairs(BBB.WORKFLOW_RECEIPT_RESULTS) do
    RECEIPT_RESULTS[result] = true
end

-- The two results that REQUIRE a reason code; every other result forbids one.
-- Collapsing "forbidden" into "not required" is how a confirmed purchase comes
-- to carry `outbid`: the union CHECK admits the value, nothing downstream
-- reads it, and the row becomes an audit trail no consumer can act on.
local RESULTS_REQUIRING_REASON = { failed = true, cancelled = true }

-- The wire's ULID length, as Bridge's task validator spells it. Re-declared
-- rather than shared because Bridge deliberately keeps its plan machinery
-- file-local; the shape rule is the wire contract's, not Bridge's.
local WORKFLOW_TASK_UID_LENGTH = 26

-- `workflow_receipts.task_revision` is a plain `integer`, and `progress.qty`
-- is bounded the same way: a value past int4 is a row PostgreSQL refuses, not
-- a row to spend an ordinal on.
local MAX_RECEIPT_INT4 = 2147483647

-- Mirrors Bridge's MAX_WORKFLOW_DEVICE_REF_BYTES: the ref is ASCII on the
-- wire, so the byte cap mirrors the renderer's bound exactly.
local MAX_WORKFLOW_DEVICE_REF_BYTES = 64

-- The adapter-family token a caller names when it wants the family-wide
-- emission dedupe below. It never reaches the wire — it is a local key
-- component only — but it IS persisted inside a mark key, so it is bounded and
-- colon-free like every other component of one.
local MAX_RECEIPT_FAMILY_BYTES = 32

-- The positive-safe-integer shape every ordering token and identifier in the
-- plan family is held to (Bridge.lua's validSafeInteger; Names.lua applies
-- the same shape to item ids). The 2^53 bound is where integer identity in a
-- double ends.
local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

local function readDbGlobal(db)
    return db.global
end

-- Is a reason code required, permitted or forbidden on this row? Three states
-- rather than a pair of booleans, because three is what the vocabulary
-- actually has:
--
--   * forbidden for the five events whose set is empty;
--   * required for `plan_rejected` (the shipped rule, and the wire's own
--     reason_code CHECK);
--   * conditional for `action_result_observed` — required when the result is
--     `failed` or `cancelled`, forbidden otherwise;
--   * optional for `task_blocked` and `task_skipped`. The wire states a set
--     for each and never a requirement, and a refusal the addon could not name
--     is still evidence the site can render as "blocked, reason unreported" —
--     refusing it here would drop the row instead of the missing word.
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

-- The per-event payload contract, mirroring the wire's
-- `RECEIPT_PAYLOAD_SCHEMAS`. Returns the value to STORE plus whether the shape
-- was admissible — a copy rather than the caller's table, because the payload
-- is frozen with the row exactly as every other idempotency component is, and
-- a caller that reused its table would otherwise rewrite delivered evidence.
--
-- Strict on both arms: the eight silent events say nothing about themselves,
-- which is a claim worth being able to enforce, and an unknown key inside the
-- ninth is a shape the server refuses per row.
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
        -- `qty ~= math.floor(qty)` also refuses NaN, whose floor is itself NaN
        -- and which compares unequal to everything including itself.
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
-- Spec 02 §9.4: a family with no evidence for a flavor is
-- `adapter_unsupported`, VISIBLY — but once per (generation, deviceRef,
-- planSequence, family, reason) rather than once per task. §9.4 sends every
-- task kind to every flavor, so on a client whose probe fails all 200 action
-- tasks block with no terminal event; without this the storm is 200 rows and
-- tier 5 is the only thing standing between it and the player's own answer.
-- Deduping at EMISSION makes the storm a handful of rows in the first place,
-- and the ladder stays the second, independent protection.
--
-- The dedupe is opt-in per call: a caller that names a `family` is asserting
-- "this is a fact about the family, not about the task", which is exactly the
-- distinction the choke draws between `adapter_unsupported` (family-wide) and
-- `validation_failed` (one row's own shape). A per-task refusal names no
-- family and is never folded.
--
-- The generation is the store's own scope, so the key carries the other three
-- components. Unambiguous by construction: the family is `^[%w_]+$` and the
-- reason is a closed bare identifier, so neither can contain the separator,
-- and everything after the third colon is the ref verbatim. The sequence
-- renders through `%d` rather than tostring, whose `%.14g` corrupts the upper
-- reaches of the safe-integer range (Bridge's canonicalNumber states the rule).
local function blockMarkKey(sequence, deviceRef, family, reason)
    return family .. ":" .. (reason or "-") .. ":" .. ("%d"):format(sequence)
        .. ":" .. deviceRef
end

-- The marks are scoped to ONE plan sequence at a time: a new sequence is a new
-- question, so its first mark clears the table. That is what bounds the marks
-- in a budgeted file without a cap that would silently stop deduping — a
-- session's worth of plans cannot accumulate marks, because only the newest
-- sequence's are ever held.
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

-- The APPLY-FAULT marks, bounded the way the block marks above are and for the
-- same reason. The span they dedupe is "since the last acceptance", which an
-- install the helper cannot satisfy never ends: a rotation whose APP_INFO
-- cannot land mints one `account_mismatch` per /reload at an advancing
-- sequence, no acceptance ever clears the table, and it took one persisted
-- entry per reload for as long as the mismatch stood — in a file whose node
-- budget Collectors.lua bills.
--
-- TWO BOUNDS, because the key carries three components and a scope closes only
-- one of them:
--   * a new SEQUENCE clears the table. A later sequence is a new question and
--     no key of the older one can ever match again — the sequence is IN the
--     key — so the clear costs no dedupe at all.
--   * a COUNT ceiling clears it too, which is what bounds the remaining axis:
--     one sequence can be refused by more than one origin ref, and the ref is
--     in the key because a renewed device's refusal at an already-marked pair
--     is a distinct observation. Clearing costs at most one duplicate row per
--     re-marked identity, whose idempotency key is still unique — the same
--     "bookkeeping heals at use" tolerance `receiptStore` states below, and the
--     alternative is the unbounded growth this ceiling exists to stop.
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

-- PEEK at the store without creating or resetting anything: the existing
-- `workflowReceipts` sub-table, but only when it is a table AND already
-- scoped to the CURRENT account generation — a store carrying another era's
-- scope is stale bookkeeping the next real write will reset, and reading its
-- watermarks or marks would apply one era's dedupe decisions to another's
-- evidence. Used by every read-side consumer (dedupe checks, mark clearing)
-- so that observing plan state never writes bookkeeping into SavedVariables
-- for an install that has recorded nothing.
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
-- A `task_acknowledged` row is the player's answer to a note, and the Tasks section
-- reads it (`BBB:WorkflowTaskAcknowledged`) to show that note `done`. The
-- reclamation walk below takes the row once the helper has delivered it — and the
-- site, which marks the task complete, keeps it in the plan it delivers (the plan
-- compiler's task overlay ANNOTATES a published task, it never omits one), so a
-- reader of the rows alone showed the note `waiting` again, asking the player to
-- acknowledge an answer the site already held. So the walk leaves one mark per
-- delivered answer: the task's uid keyed to the revision answered.
--
-- ONE COPY AT A TIME. A mark is written only as the walk removes its row, so the
-- answer is held by the queue or by the mark and never by both; while the row
-- stands it is the record, which is what `/bbb tasks ack`'s duplicate check reads.
-- A row the capture floor drops leaves NO mark: the helper will never send it, so
-- the site never learns the answer and the note honestly asks again.
--
-- BOUNDED TWICE. Marks for tasks the resident plan no longer carries are dropped
-- whenever new ones are written — a note that left the plan is shown nowhere — and
-- a count ceiling keeps the newest where no plan is resident to prune against. The
-- worst either costs is a note reading `waiting` again, which is the state before
-- this record existed. A generation rotation resets them with the rest of the store.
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

-- Record the answers one walk took. `answers` is the walk's own list of the
-- `task_acknowledged` rows it removed, oldest first.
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
-- Drop every row the helper has already delivered, against the
-- `receiptsUploadedThrough` stamp `BBB:UploadedThrough` validated. Three rules,
-- each of which is the fail-closed direction:
--
--   * the stamp's `generation` must equal the store's own. A stamp naming
--     another era cannot order this era's rows, and the drain is
--     generation-gated anyway, so a mismatch prunes NOTHING;
--   * a row is reclaimed only when it was captured under the stamp's OWN
--     `deviceRef`. A queue mixing two device refs (the ~30-day renewal) is
--     partitioned by row, exactly as the emission watermarks are, so one
--     device's acknowledgement never deletes another's unsent evidence;
--   * an unreadable stamp is `nil` from the accessor, which reads as "no
--     acknowledgement" and prunes nothing — never as "prune everything". A
--     queue is far easier to re-send than to un-delete.
--
-- The validated stamp for THIS store's generation, or nil. Read once per store
-- touch and handed to both consumers below, so the ordinal floor and the prune
-- can never be looking at two different acknowledgements.
local function uploadedStamp(self, store)
    if type(self.UploadedThrough) ~= "function" then return nil end
    local ok, stamp = pcall(self.UploadedThrough, self, "receipts")
    if not ok or type(stamp) ~= "table" then return nil end
    if stamp.generation ~= store.generation then return nil end
    return stamp
end

-- THE REFS BEFORE THE RENEWAL. The stamp above names the device's CURRENT origin
-- ref, so by the second rule it never covers a row captured under the ref in force
-- before the ~30-day token renewal, and those rows are uploaded (the server resolves
-- an expired ref to its device) but were never reclaimed: at least the last session
-- before every renewal, mostly protected rows the ladder cannot take, until the queue
-- stood at its cap and every plan money surface refused to arm. The helper renders
-- one stamp per earlier ref still holding rows in a store that reads the file
-- (`BBB:UploadedThroughPriorRefs`), each resolved under the same per-store cap as the
-- current one, and every one of them is applied on exactly the terms above: its own
-- generation, its own ref, at or below its own ordinal. The validated list for THIS
-- store's generation, or nil where it holds none.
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

-- The earlier refs' stamps as the one string the walk remembers them by, so a
-- re-render carrying the same list walks nothing. `ref:ordinal` joined by commas is
-- unambiguous: a ref is lowercase hex and an ordinal an integer. `%.0f`, never `%d`
-- (issue #484), because the ordinal is a safe integer and `%d` wraps past 2^31 on a
-- 32-bit `long`.
local function priorMemo(prior)
    local parts = {}
    for index, stamp in ipairs(prior) do
        parts[index] = stamp.deviceRef .. ":" .. ("%.0f"):format(stamp.captureOrdinal)
    end
    return table.concat(parts, ",")
end

-- THE ORDINAL NEVER RESTARTS BELOW AN ACKNOWLEDGEMENT. `APP_INFO` survives a
-- SavedVariables loss that the store does not (the Forever beta client writes the
-- account file and never loads it back, and a crash loses an unflushed one), so a
-- fresh store can meet a stamp naming ordinals it is about to mint again. Those
-- rows would read as already delivered: the walk below prunes them before the
-- helper ever reads them, and a re-used ordinal is also a re-used component of the
-- server's dedupe key. Resuming one past the stamp keeps the counter monotonic
-- across the loss. A FLOOR, never a rewind — a stamp at or below the counter moves
-- nothing — and deliberately blind to the stamp's device ref, because the ordinal
-- space is the generation's, shared by every ref that captured into it. Gaps are
-- harmless: monotonicity, not density, carries the uniqueness. Every earlier ref's
-- stamp is a floor too: a store that lost its file while an old plan is still
-- resident mints under that plan's old ref, and its stamp would reclaim those rows.
local function resumeOrdinal(store, stamp, prior)
    if stamp ~= nil and validSafeInteger(stamp.captureOrdinal)
        and stamp.captureOrdinal >= store.nextOrdinal then
        store.nextOrdinal = stamp.captureOrdinal + 1
    end
    if prior ~= nil then
        for _, earlier in ipairs(prior) do resumeOrdinal(store, earlier, nil) end
    end
end

-- Whether the walk below has a stamp to apply. The stamps are remembered so the walk
-- runs on a CHANGE rather than on every admission: the helper re-renders `APP_INFO`
-- every sync cycle, and a scan of a ceiling-sized queue per write would be the
-- store's dominant cost for no new information.
local function reclaimDue(store, stamp, prior)
    if stamp ~= nil and (store.reclaimedRef ~= stamp.deviceRef
        or store.reclaimedOrdinal ~= stamp.captureOrdinal) then
        return true
    end
    return prior ~= nil and store.reclaimedPriorRefs ~= priorMemo(prior)
end

-- Whether one held row is one the stamp says the server has taken. The same
-- predicate for the walk and for `survivingRows`, so a reading and the prune
-- cannot disagree about which rows go.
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

-- The walk. Every `task_acknowledged` row it takes leaves its mark (see "Delivered
-- acknowledgements" above).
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

-- ── The capture-floor prune (spec 02 §5.7c, WIRE-23 D-4) ─────────────────────
--
-- Reclamation drops what the server HAS taken. This drops what it will never be
-- offered. On a grant the helper records the highest `clientObservedAt` already
-- on disk as the lane's capture floor and delivers it as `receiptsCaptureFloor`;
-- its own send-time permit then refuses every row at or below that value
-- (`sync.rs`'s `receipt_within_consent` sends only `observed_at > floor`, over a
-- floor `settings.rs` only ever RAISES). Those rows are therefore undrainable in
-- every future policy state — and, with five of the nine events protected,
-- undroppable by the ladder too, so without this walk a re-granted lane would
-- carry a permanently narrowed queue full of rows nothing can ever ship.
--
-- AT OR BELOW, not below: the drain's own exclusion is `observed_at > floor`, so
-- the boundary row is one the helper will not send either, and a stricter
-- comparison here would leave exactly one undrainable row per advance behind.
--
-- ONCE PER ADVANCE, against a mark persisted beside the reclamation's, for the
-- same reason that one remembers its stamp: the helper re-renders `APP_INFO`
-- every sync cycle, so a walk per store touch would scan a ceiling-sized queue
-- for no new information. The mark also refuses to move DOWN — a lower floor is a
-- downgraded helper or a hand-edited file, its rows already went at the higher
-- one, and lowering the mark would re-arm the walk for every later re-render.
--
-- WHY THIS IS NOT THE REVOCATION HOLD. A revoked lane keeps its rows on purpose
-- (the header's consent paragraph: a re-grant must not find the player's own
-- answers erased), and that is consistent with this drop rather than in tension
-- with it: those rows can still ship after a re-grant, while a row at or below
-- the monotonic capture floor cannot, whatever the player decides next. So the
-- walk deliberately does NOT consult consent — the floor alone decides.
--
-- FAIL CLOSED TOWARD KEEPING EVIDENCE, twice: an unreadable floor is no floor and
-- prunes nothing (the reader answers 0 for every unknown, and 0 is not a walkable
-- floor), and a row whose own `clientObservedAt` is out of contract is kept,
-- because a row that cannot prove it is below the floor is not proven undrainable.
-- The walk writes NO receipt of its own: the server learns nothing from a row
-- saying rows it was never offered went away, and minting one would spend the
-- budget the walk exists to free.
--
-- The floor this store has still to walk, or nil where there is none to walk: no
-- reader, an unreadable floor, or one at or below the persisted mark.
local function floorDue(self, store)
    if type(self.ReceiptsCaptureFloor) ~= "function" then return nil end
    local ok, floor = pcall(self.ReceiptsCaptureFloor, self)
    if not ok or not validSafeInteger(floor) then return nil end
    local mark = store.receiptsPrunedFloor
    if validSafeInteger(mark) and floor <= mark then return nil end
    return floor
end

-- Whether one held row sits at or below the floor. Shared with `survivingRows`
-- for the reason `deliveredUnder` is.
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

-- The rows a held store WOULD keep once `receiptStore` ran its two walks, found
-- without running either: the same stamp, the same floor, the same two predicates,
-- and no write. Neither walk is ordered against the other in what it keeps — each
-- drops rows by its own predicate — so one pass over both is the pair. Where
-- neither has anything pending, which is the steady state (each runs once per
-- advance and remembers it), the store's own array is handed back and the read
-- allocates nothing; a caller only ever reads it.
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

-- The writable store, created on first use and RESET whenever the recorded
-- generation is not the current one. That reset is the §3.4 rule that
-- captureOrdinal "resets only on account-generation rotation", and it takes
-- the rows and watermarks with it (see the header's generation-scoping
-- paragraph). A first use and a rotation are deliberately the same branch: a
-- store that names no generation, a corrupt one, and another era's are all
-- states whose bookkeeping cannot order the current era's rows.
--
-- Two corruption postures, split on what the field carries:
--   * `nextOrdinal` or `rows` corrupt UNDER A MATCHING generation fails
--     CLOSED (no capture): the ordinal is the uniqueness carrier of the
--     server's dedupe key, and a counter that cannot prove it has not been
--     rewound cannot prove non-reuse — the same "AppData cannot decide how to
--     repair its own rollback guard" posture both sequence floors take. The
--     rows array is evidence; replacing it with {} would be the repair
--     destroying what it repairs.
--   * dedupe bookkeeping (`faultMarks`, the watermark pairs, `overflow`)
--     heals at use: the worst a healed mark costs is one duplicate row whose
--     idempotency key is still unique, while failing closed over bookkeeping
--     would wedge the whole lane over state that is not evidence.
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
    -- The ordinal floor BEFORE the prune: a row minted from here on is above the
    -- acknowledgement the prune is about to apply, whatever the counter held.
    local stamp, prior = uploadedStamp(self, store), priorStamps(self, store)
    resumeOrdinal(store, stamp, prior)
    reclaimUploaded(self, store, stamp, prior)
    -- AFTER the reclamation, and the order is the statement: what the server has
    -- already taken leaves as delivered evidence, and only what remains is
    -- measured against the floor.
    pruneCaptureFloor(self, store)
    return store
end

-- Has (deviceRef, sequence) moved PAST the recorded watermark, i.e. should a
-- once-per-sequence row be emitted for it? A missing or corrupt watermark
-- reads as "no watermark" — emit, and the successful write overwrites it with
-- in-contract values, so corruption heals toward at most one duplicate row
-- rather than toward a silently suppressed one. Sequences are monotonic per
-- (generation, deviceRef) by the plan floor's own rule, which is what lets a
-- single (ref, seq) pair stand in for a table of every sequence ever seen; a
-- changed ref starts a new space exactly as the floor's D15 renewal arm does.
local function pastWatermark(ref, seq, deviceRef, sequence)
    if type(ref) ~= "string" or not validSafeInteger(seq) then return true end
    if ref ~= deviceRef then return true end
    return sequence > seq
end

-- One bounded, non-finite-proof increment for the overflow counter
-- (bookkeeping, so it heals — see receiptStore). The finite-check idiom is
-- OwnedAuctions' ownedCount: NaN is truthy and defeats arithmetic forever,
-- and an infinity absorbs every later increment.
local function bumpOverflow(store)
    local n = tonumber(store.overflow)
    if not n or n ~= n or n < 0 or n >= math.huge then n = 0 end
    store.overflow = n + 1
end

-- The queue cap for this write: the accepted plan's own declared
-- `receiptQueueMax` when one is resident (Bridge validated it at admission;
-- re-checked here because a gate does not inherit its contract from a
-- producer in another file), else the shipped default — both under the
-- structural ceiling.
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

-- The index of the row the ladder takes next, or nil when no tier yields one.
-- Spec 02 §5.7c's five tiers, oldest-first inside each and tier N exhausted
-- before tier N+1:
--
--   1. `plan_loaded` — the server reconstructs it from its own delivery record.
--   2. `task_shown` — a display fact; any later event for the same task already
--      implies the row was rendered.
--   3. an `action_attempted` whose task already carries a resolving event — the
--      attempt is implied by its own result.
--   4. a `task_blocked` whose task carries a LATER resolving event — the block
--      was resolved, and "later" is load-bearing: a terminal row BEFORE the
--      block is a different task episode, not this block's answer.
--   5. a `task_blocked` naming a CAPABILITY refusal, unconditionally (see
--      CAPABILITY_REFUSALS).
--
-- The resolution index is built once and only when tiers 1-2 came up empty, so
-- the common case — a queue with a delivery row in it — costs one scan.
local function ladderVictim(rows)
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "plan_loaded" then return i end
    end
    for i, held in ipairs(rows) do
        if type(held) == "table" and held.event == "task_shown" then return i end
    end

    -- The HIGHEST index per task, not the first: tier 4 asks whether a
    -- resolving row comes after the block, and a task with one before it and
    -- one after it is resolved.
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

-- Admit one row against the cap, implementing §3.6's overflow policy and
-- §5.7c's ladder verbatim: at the cap, run the ladder until the newcomer fits;
-- a PROTECTED newcomer with nothing left to take appends past the declared cap
-- rather than dropping the one copy of the player's answer, up to the
-- structural ceiling, where it too is refused and counted; an UNPROTECTED
-- newcomer with nothing to take is itself the drop. Every drop and every
-- refusal bumps the overflow count. Returns whether the row was appended.
local function admitRow(store, cap, row)
    local rows = store.rows
    -- A plan may LOWER the declared cap below the queue's standing size, so
    -- one eviction per admission would hold the queue at its old size
    -- forever; eviction repeats until the newcomer fits under the CURRENT
    -- cap or no tier yields a victim.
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
        -- The structural ceiling is the one bound protection does not cross:
        -- past it the file itself is the thing at risk, and the refusal is
        -- what `/bbb tasks receipts` reports.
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
-- Every receipt row enters SavedVariables through here and nowhere else: the
-- acceptance observer, the plan-state sweep and the acknowledge action are
-- TRIGGERS that decide WHEN to write; this is the gate that decides WHETHER a
-- write is admissible at all — closed event subset, wire shape, 'tasks'
-- consent, a usable clock, a readable generation-scoped store, the queue cap.
-- Public in the StoreOwnedAuctions naming tradition (the store is
-- SavedVariables, readable by anything on the machine already, so a method
-- hides nothing an upvalue would). Returns true, or false plus a closed
-- refusal word for the caller and the suite.
--
--   event   — one of WORKFLOW_EMITTED_EVENTS, checked FIRST: the subset is a
--             wire-contract fact, not a consent outcome, and must refuse the
--             same way on every install.
--   details — { planSequence, deviceRef, taskUid?, taskRevision?, reasonCode?,
--             payload?, family? }.
--             `deviceRef` is the CAPTURE-TIME origin ref (section 3.4's
--             originDeviceRef), frozen per row because the helper batches one
--             origin per upload and the bearer renews (~30 days) while queued
--             evidence does not — a drain-time stamp would attribute rows
--             captured before a renewal to the wrong device.
--             The seven TASK-level events require the uid/revision pair (the
--             wire's own CHECK constraints pair them, in both directions); the
--             two plan-level events refuse one, because a row shaped like both
--             event classes at once is a row the wire would refuse and, worse,
--             one the server would classify as if it were an acknowledgement.
--             `reasonCode` is required for `plan_rejected`, forbidden for the
--             five silent events, conditional for `action_result_observed` and
--             optional for `task_blocked`/`task_skipped` — a refusal the addon
--             could not name is still evidence the site renders.
--             `payload` belongs to `action_result_observed` and to nothing
--             else. `family` is LOCAL: it never reaches the wire and exists
--             only to key the family-wide emission dedupe below.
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
        -- `[%w_]`, not `%w`: two declared families (`vendor_sell`, `vendor_buy`)
        -- carry an underscore, and a token rule that refused them dropped the
        -- vendor section's family-wide refusal without a word. Still colon-free,
        -- which is the property the mark key actually depends on.
        if type(family) ~= "string" or #family == 0
            or #family > MAX_RECEIPT_FAMILY_BYTES or not family:find("^[%w_]+$") then
            return false, "invalid_family"
        end
    end
    if not self:TaskSyncAllowed() then return false, "consent" end
    -- The clock is a KEY COMPONENT (clientObservedAtMillis derives from it),
    -- so a clockless client cannot mint a row at all — fail closed, exactly
    -- as both read-time chokes treat an unknown clock. The stamp is floored
    -- to whole seconds so the frozen component is integral and the millis
    -- derivation is exact.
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
        -- Stored ONLY where the vocabulary carries one. The eight silent
        -- events render `{}` on the wire, and the helper defaults it, so
        -- keeping an empty table per row here would spend a node and a table
        -- field on every row of a queue whose budget is measured.
        payload = payload,
        -- Frozen idempotency components (§3.4): the generation the store is
        -- scoped to, the capture instant, and the persisted ordinal.
        accountGeneration = store.generation,
        clientObservedAt = math.floor(now),
        captureOrdinal = store.nextOrdinal,
        deviceRef = deviceRef,
    }
    if not admitRow(store, queueCap(self), row) then return false, "overflow" end
    if family then markBlock(store, sequence, deviceRef, family, reason) end
    -- Consumed only by an actual append, AFTER admission: a refused row spends
    -- no ordinal (gaps are harmless — monotonicity, not density, carries the
    -- uniqueness — but an unspent counter keeps the simplest invariant:
    -- nextOrdinal is always one past the highest ordinal ever stored).
    store.nextOrdinal = store.nextOrdinal + 1
    return true
end

-- ── plan_loaded — the acceptance observer ────────────────────────────────────
--
-- Fired by Bridge's narrow acceptance seam on EVERY accepted chunk, the
-- idempotent equal-sequence retry included, and handed NOTHING: everything
-- the row needs is on the public state accessor, so the seam exposes no plan
-- content at all. Emission is once per (generation, deviceRef, sequence) —
-- the helper re-renders an unchanged plan every sync cycle and every /reload
-- re-sources AppData.lua, so emitting per acceptance would fill the queue
-- with copies of the one event the server can already reconstruct from its
-- delivery record. The watermark advances ONLY on a successful write, so a
-- capture refused here (consent off, no clock, overflow) is retried by the
-- next acceptance of the same sequence rather than silently skipped forever.
--
-- Two rows the observer deliberately does NOT emit:
--   * a LEGACY unsequenced plan — `workflow_receipts.plan_sequence` is NOT
--     NULL on the wire, so no compliant row exists for it; the legacy arm
--     predates the receipts lane by construction.
--   * a plan whose recorded generation is not the CURRENT policy generation —
--     unreachable from this synchronous seam (acceptance just proved
--     equality), kept as a belt because a row mixing one era's sequence space
--     with another era's key component would be misattributed evidence.
local function onWorkflowPlanAccepted()
    local self = BBB
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    -- An acceptance ends the "refused since the last acceptance" span the
    -- fault surface describes, so the apply-fault dedupe marks end with it: a
    -- LATER refusal is new evidence even at a (reason, sequence) pair already
    -- reported once. Peek only — an install with no store has nothing to
    -- clear, and clearing must not create bookkeeping.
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
    local ok = self:StoreWorkflowReceipt("plan_loaded",
        { planSequence = sequence, deviceRef = ref })
    if ok then
        local store = peekStore(self)
        if store then
            store.loadedRef, store.loadedSeq = ref, sequence
        end
    end
end

-- ── plan_rejected — the plan-state sweep ─────────────────────────────────────
--
-- Reads Bridge's queryable plan state ONCE and writes whatever rejection
-- evidence it implies. Runs at resolve/boot (Core:OnInitialize, after the
-- plan queue resolves) and on every `/bbb tasks` read — the acknowledge
-- action included — because the two states it captures are read-time facts:
--
--   * the APPLY-TIME fault half: `lastRejectedReason` is the most recent
--     chunk REFUSED since the last acceptance, in the closed vocabulary
--     (truncated, sequence_regression, account_mismatch, schema_unsupported,
--     validation_failed). One row per (reason, sequence) pair between
--     acceptances — a broken file re-refused on every boot is one fact, not
--     one fact per boot — and the marks clear on the next acceptance (see the
--     observer). A refusal that cannot NAME its sequence (a truncated chunk's
--     fault carries none; some validation failures likewise) produces NO row:
--     `plan_sequence` is NOT NULL on the wire, and there is no honest number
--     to put there. The fault is still player-visible — the once-per-type
--     chat report and the `/bbb tasks` state both carry it — so the skip
--     loses wire evidence, never the player's signal.
--
--   * the EXPIRED half (exit-matrix row 1, the receipt half): an accepted
--     plan whose read-time choke reports "expired" — the window a positive
--     clock proves closed, or a stamp that is absent or out of contract —
--     produces exactly ONE plan_rejected(expired) row per plan sequence,
--     however many reads observe it and however many sessions re-accept the
--     same resident chunk. The watermark persists in the store, so a /reload
--     does not re-emit; it advances only on a successful write, so a refused
--     capture retries at the next read. "clockless" is deliberately NOT
--     mapped here: a clock hiccup is not the plan's own end, and only
--     "expired" spans the wire's plan_rejected(expired) reason.
--
-- An expiry no read ever observes writes no row: receipts record what the
-- addon OBSERVED, and a plan that expired unwatched is the server's own
-- delivery record to reason about.
function BBB:CaptureWorkflowPlanReceipts()
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    local generation = self:CollectionGeneration()
    if not generation then return end

    -- The fault row's origin is the REFUSED CHUNK's own recorded ref
    -- (lastRejectedDeviceRef) — a fault about one device's delivery must not
    -- be attributed to whatever plan happens to be resident. A refusal whose
    -- chunk could not honestly name a ref (truncated, wrong shape) writes no
    -- row, exactly as one that names no sequence: the wire requires both,
    -- and the player's signal (chat report + /bbb tasks state) survives
    -- either skip.
    local reason, faultSeq = state.lastRejectedReason, state.lastRejectedSequence
    if REASON_SETS.plan_rejected[reason] and validSafeInteger(faultSeq)
        and type(state.lastRejectedDeviceRef) == "string" then
        -- The mark key is the full receipt identity — reason, sequence AND
        -- origin ref: D15 renewal restarts the sequence space at 1, so the
        -- renewed device's refusal at an already-marked (reason, sequence)
        -- pair is a distinct observation, not a repeat. Unambiguous with the
        -- ref LAST: reasons are closed bare identifiers (no colon), the
        -- sequence renders through %d — never tostring, whose %.14g corrupts
        -- the upper reaches of the safe-integer range (Bridge's
        -- canonicalNumber states the rule) — and everything after the second
        -- colon is the ref verbatim, whatever bytes it carries.
        local key = reason .. ":" .. ("%d"):format(faultSeq)
            .. ":" .. state.lastRejectedDeviceRef
        local held = peekStore(self)
        -- Scoped to the OFFENDING sequence, not to the whole span since the
        -- last acceptance: the two bounds are argued at `markFault`.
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
            local ok = self:StoreWorkflowReceipt("plan_rejected",
                { planSequence = state.planSequence, reasonCode = "expired",
                    deviceRef = state.deviceRef })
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

-- Has this exact (taskUid, revision) already been acknowledged this
-- generation? Answered from the ROWS themselves rather than a side table:
-- task_acknowledged is a protected class the overflow policy never drops, so
-- within one generation the row IS the durable record, and a separate marker
-- would be a second copy that could disagree with it. Rows are disk-borne, so
-- each is shape-checked before it is believed.
local function alreadyAcknowledged(store, uid, revision)
    for _, row in ipairs(store.rows) do
        if type(row) == "table" and row.event == "task_acknowledged"
            and row.taskUid == uid and row.taskRevision == revision then
            return true
        end
    end
    return false
end

-- Has the player answered this exact task revision? The DISPLAY question, which the
-- Tasks section asks to show a note `done` or `waiting` (UI/ViewTasks.lua's
-- `acknowledged`). True for a standing `task_acknowledged` row or for the mark a
-- delivered one left (see "Delivered acknowledgements" above) — so a note stays
-- answered after the helper drained the answer, where the site keeps showing it.
--
-- READ-ONLY, through the peek: asking creates, resets and walks nothing. The store
-- is read AS ITS NEXT TOUCH WILL LEAVE IT, so the answer does not flip when that
-- touch runs: a row a pending acknowledgement is about to take answers yes (the walk
-- marks it), and one only a pending capture floor is about to drop answers no (the
-- helper will never send it, so the site never learns the answer).
--
-- DELIBERATELY NOT the duplicate check `/bbb tasks ack` makes. That one answers
-- "does this device still hold the answer?" from the rows alone, and once the
-- helper delivered it the server is the authority on a repeat (a second answer is
-- recorded and the server files it as audit-only).
--
-- TWO ANSWERS: whether the player answered, and whether the helper has DELIVERED
-- that answer — a mark, or a row the pending acknowledgement is about to take. The
-- second is what the section's done sentence turns on: an answer still queued here
-- goes out with the next /reload or logout, and a delivered one needs neither.
-- false, false for anything that is not a uid and a whole revision.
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
            -- The reclamation runs ahead of the floor walk and marks what it takes,
            -- so a row it is about to take is answered whatever the floor says.
            if stamp ~= nil and deliveredUnder(row, stamp) then return true, true end
            if not (floor ~= nil and fencedBy(row, floor)) then answered = true end
        end
    end
    return answered, false
end

-- ── task_acknowledged — the `/bbb tasks ack <number>` action ─────────────────
--
-- The Wave 1 completion signal (design §3.9): the player marks a rendered
-- task acknowledged, the row flushes with the next /reload or logout, the
-- helper uploads it, the website shows it. `indexArg` is the digits captured
-- by Core's slash arm — the DISPLAY number `/bbb tasks` prints, resolved
-- against the same validated, display-ordered records the printer renders, so
-- the number the player read and the task they acknowledge cannot drift.
--
-- Every arm prints what happened and what to do next, resolved at CALL time
-- like every label in this addon (Locales/enUS.lua loads after other files).
-- The no-content arms reuse the `/bbb tasks` sentences verbatim — one state,
-- one spelling, whichever command surfaced it. Reaching the task list through
-- BBB:WorkflowTasks means the acknowledgement inherits the read-time choke:
-- an expired or clockless plan offers nothing to acknowledge, and the sweep
-- at the head of this function is what turns a discovered expiry into its
-- exit-row-1 receipt in the same keystroke.
function BBB:AcknowledgeWorkflowTask(indexArg)
    if not self.Print then return end
    -- The acknowledge attempt IS a read of the plan state.
    self:CaptureWorkflowPlanReceipts()
    local index = tonumber(indexArg)
    if not index or index < 1 or index ~= math.floor(index) then
        self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_USAGE",
            "acknowledge which task? type /bbb tasks ack <number> — the numbers"
            .. " are on /bbb tasks"))
        return
    end
    if type(self.WorkflowPlanState) ~= "function" then return end
    local state = self:WorkflowPlanState()
    if type(state) ~= "table" then return end
    local status = state.status
    if status == "none" then
        -- `/bbb tasks`'s own sentence (Bridge.lua `PrintWorkflowTasks`), standalone
        -- variant included: Bridge.lua's `BBB:IsStandalone`, feature-detected.
        local standalone = false
        if type(self.IsStandalone) == "function" then
            local ok, answer = pcall(self.IsStandalone, self)
            standalone = ok and answer == true
        end
        if standalone then
            self:Print(BBB.LocaleLabel("CMD_TASKS_NONE_STANDALONE",
                "no task list is on this device — the desktop app delivers them; your own"
                .. " lists are in Shopping, Auctioning and Crafting"))
            return
        end
        self:Print(BBB.LocaleLabel("CMD_TASKS_NONE",
            "no task list is on this device — /reload after the desktop app"
            .. " delivers one"))
        return
    end
    if status == "expired" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_EXPIRED",
            "your task list has expired — the desktop app fetches a fresh one;"
            .. " /reload picks it up"))
        return
    end
    if status == "clockless" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_NO_CLOCK",
            "the game has not given a time yet, so the task list cannot be shown"))
        return
    end
    local tasks = self:WorkflowTasks()
    if not tasks then return end -- unreachable: "active" is the choke's own verdict
    local task = tasks[index]
    if type(task) ~= "table" then
        self:Print(BBB.FormatLabel("CMD_TASKS_ACK_NO_SUCH",
            "there is no task %d on your list — /bbb tasks shows the numbers", index))
        return
    end
    if not self:TaskSyncAllowed() then
        self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_NO_CONSENT",
            "task sync is off, so acknowledgements are not recorded — turn it on"
            .. " in the desktop app"))
        return
    end
    local held = peekStore(self)
    if held and alreadyAcknowledged(held, task.taskUid, task.revision) then
        self:Print(BBB.FormatLabel("CMD_TASKS_ACK_ALREADY",
            "task %d is already acknowledged — /reload or log out to sync.", index))
        return
    end
    local ok = self:StoreWorkflowReceipt("task_acknowledged", {
        planSequence = state.planSequence,
        taskUid = task.taskUid,
        taskRevision = task.revision,
        deviceRef = state.deviceRef,
    })
    if ok then
        self:Print(BBB.FormatLabel("CMD_TASKS_ACK_OK",
            "task %d acknowledged — /reload or log out to sync.", index))
    else
        -- Reachable, not decorative: a legacy unsequenced plan has no wire
        -- sequence to key the row by, a clock can fail between the choke's
        -- read and this write, and a store can be unreadable. The player
        -- asked for something and it did not happen; the fault tail is the
        -- same next-action every other fault print in this addon carries.
        self:Print(BBB.LocaleLabel("CMD_TASKS_ACK_FAILED",
            "the acknowledgement could not be recorded")
            .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com."))
    end
end

-- Register with Bridge's acceptance seam at FILE LOAD: plans can only be
-- ACCEPTED once SavedVariables are open (a load-time chunk queues and
-- resolves in Core:OnInitialize), and every addon file is sourced long before
-- that, so file-scope registration cannot miss an acceptance. Guarded for the
-- raw-repo build the same way Names.lua's call sites are.
if type(BBB.SetWorkflowPlanAcceptObserver) == "function" then
    BBB:SetWorkflowPlanAcceptObserver(onWorkflowPlanAccepted)
end

-- The queue cap this lane ENFORCES: the accepted plan's declared
-- `receiptQueueMax` when one is resident, else the shipped default, both under
-- the structural ceiling.
--
-- WHY IT IS PUBLISHED SEPARATELY from `WorkflowReceiptCapacity` below, which
-- already answers `cap`. That reading walks `receiptStore`, which CREATES and
-- heals the sub-table — right for an arming path that is about to write, wrong
-- for a diagnostic: `/bbb tasks receipts` peeks precisely so that observing a
-- queue does not mint bookkeeping in SavedVariables for an install that has
-- recorded nothing. This entry touches no store at all, so the read-out can
-- name the number the gate enforces without becoming a write.
--
-- ONE derivation, two callers: `WorkflowReceiptCapacity` computes its `cap`
-- from the same `queueCap`, so the arming gate and the read-out cannot answer
-- a player with two different capacities for one queue (BBB-430-101).
--
-- Answers that cap as a number; there is no unreadable case, because every
-- fallback in the derivation ends at the shipped default.
function BBB:WorkflowReceiptQueueCap()
    return queueCap(self)
end

-- The three readings `WorkflowReceiptCapacity` and `WorkflowReceiptCapacityPeek`
-- below both answer with, spelled once so the gate and the view cannot drift.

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
        -- At the declared cap with nothing the ladder may take. A protected
        -- newcomer would still be admitted past the cap up to the structural
        -- ceiling — that is the promise this file keeps to money rows — but the
        -- surface that is about to CREATE those rows stops here instead.
        full = held >= cap and not droppable,
    }
end

-- Whether this queue can still take a money row, and the numbers behind the
-- answer.
--
-- WHY A PREDICATE EXISTS AT ALL. Five of the nine events are protected and the
-- ladder can only take the other four, so a queue that fills with money rows has
-- a stated behaviour and it is not "grow forever": the surfaces that are ABOUT to
-- spend money stop arming and tell the player to `/reload`, which is what flushes
-- SavedVariables and lets the helper drain them. Refusing to arm is the only
-- branch that neither drops money evidence nor grows the file without bound, and
-- it is a pre-attempt refusal, so it writes nothing itself.
--
-- READ-ONLY and cheap enough for an arming path: the reclamation the store runs
-- on read is the same one an admission would run, so a queue the helper has
-- already drained answers `full = false` on the next question rather than after
-- the next write.
--
-- `full` is FALSE where no store can be read at all — no generation, no
-- SavedVariables, an unreadable table. Nothing is being captured there, so
-- nothing can be lost, and refusing to buy over a queue that does not exist would
-- gate one lane on another's state (ADR 0022 D5: never).
--
-- `full` is FALSE on a REVOKED lane too, for the same reason. A revocation holds
-- the queue and the helper stops draining it, so a queue that stood at its cap
-- with only protected rows would read full for ever — every money arm refusing
-- and telling the player to reload, which cannot help — while the store itself
-- refuses every new row for `consent`, so no evidence can be lost. The counts are
-- read through the PEEK on that arm: a surface asking whether it may arm must not
-- create or heal bookkeeping for a lane that is capturing nothing.
--
-- The answer is one table, `{ rows, cap, ceiling, droppable, full }`: the numbers
-- the paragraphs above are about, plus the predicate itself.
function BBB:WorkflowReceiptCapacity()
    if type(self.TaskSyncAllowed) == "function" and not self:TaskSyncAllowed() then
        return revokedCapacity(self)
    end
    local store = receiptStore(self)
    if not store then return unreadableCapacity() end
    return capacityOver(self, store.rows)
end

-- The same answer, READ-ONLY: what `WorkflowReceiptCapacity` would say to this
-- question, with nothing created, reset, healed or walked.
--
-- WHY A SECOND ENTRY RATHER THAN A FLAG ON THE FIRST. That reading walks
-- `receiptStore`, which is right for a surface about to CREATE rows — the store it
-- builds is the one the write lands in. A view that only repaints is not about to
-- write, and on an install that has recorded nothing the walk minted a
-- `workflowReceipts` table in the account file every time the view asked (A6-17:
-- the Mail pane repaints its state on every inbox update). A view reads this; an
-- arming path keeps the gate.
--
-- THE SAME FIVE FIELDS IN EVERY STATE, by mirroring each of the gate's answers
-- rather than deriving a second capacity: no generation, no readable
-- `db.global`, or a counter or rows array the gate would refuse under the current
-- generation answers the unreadable reading; no store yet, or another era's, is the
-- EMPTY queue the gate's own create-or-reset would leave; and a held store is
-- counted through `survivingRows`, so an acknowledgement or a capture floor that
-- `APP_INFO` delivered and no touch has applied yet reads as already applied — the
-- view and the gate never disagree about one queue while the walks wait for the
-- next real touch.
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
