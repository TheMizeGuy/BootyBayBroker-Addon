-- Actions.lua — the action-adapter registry, the only path to an economically
-- consequential call. Each adapter file owns one family's client calls and registers
-- six fields: family, enabled, describe (capability only), dryRun (a closed code, never
-- a number), arm and commit. The guarantee every family shares lives here:
--   * the family's own *Prepare revalidates, and its surface calls ArmAction then
--     CommitAction inside the SAME player click;
--   * an arm is refused in combat or without a clock, mints a one-shot token, and
--     expires ACTION_ARM_WINDOW_SECONDS (30 s) later, checked at read time;
--   * CommitAction consumes the token before the call, so one click is one action;
--   * nothing here registers an event, creates a frame or schedules: no timer acts.
-- It also publishes BBB.ActionKit, the scaffold the family files share.

local _, BBB = ...

local label = BBB.LocaleLabel

-- ── The closed vocabularies ─────────────────────────────────────────────────
-- Arrays, not sets, so a readout can walk them to assert every token it prints.

-- What a family's surface can be: `checklist` prepares a list and commits nothing;
-- `read_only` has no task kind at all.
BBB.ACTION_MODES = { "full", "checklist", "read_only" }

-- Why a family is or is not available. `consent_off` is deliberately absent: lane
-- consent governs recording, not acting. `not_loaded` (this build does not carry the
-- family) and `not_registered` (it does, but nothing has asked it yet) are different
-- facts with different next moves for the player.
BBB.ACTION_REASONS = {
    "ok", "kill_switch_off", "api_absent", "generation_mismatch", "frame_closed",
    "plan_absent", "plan_stale", "unverified_client", "not_loaded", "not_registered",
}

-- What a dry run answers. Closed, and never a number: a verdict that carried a
-- price would make an idle panel a price surface.
BBB.ACTION_DRY_RUN_CODES = {
    "ready", "no_task", "revalidation_diff", "funds_short", "cap_reached",
    "throttled", "blocked_protection", "listing_unknown", "panel_not_opened",
    "unknown",
}

-- The state ladder: declared (no adapter yet), probed (describe answered available),
-- armed, degraded (the client refused the call; guided manual is persisted), disabled.
BBB.ACTION_STATES = { "declared", "probed", "armed", "degraded", "disabled" }

-- HOW a family's commit is performed on this client.
--   insecure-call    our own ConfirmButton's OnClick carries the hardware event.
--   secure-forward   a SecureActionButtonTemplate whose attributes declare the action;
--                    the client performs it. No family declares one: none ships the
--                    attributes it would need.
--   player-executes  guided manual: the player clicks in Blizzard's own UI.
BBB.ACTION_MECHANISMS = { "insecure-call", "secure-forward", "player-executes" }

-- Why an arm or a commit was refused. Closed, and checked on the way out (`refuse`):
-- a surface renders nothing for a token it cannot map.
BBB.ACTION_ARM_REFUSALS = {
    "not_armed", "arm_superseded", "arm_expired", "in_combat", "no_clock",
    "kill_switch_off", "not_probed", "player_executes", "arm_failed",
    "commit_failed",
}

-- The verify record's row bound (one fixed-arity row per family, billed against the
-- SavedVariables constant budget), with headroom over the declared families.
BBB.MAX_ACTION_ADAPTER_ROWS = 16

-- How long an arm may stand: long enough to read a diff and decide, short enough that a
-- player who walked away re-runs the revalidation. `X or default`, like every tunable,
-- so a test's pinned value survives a second load.
BBB.ACTION_ARM_WINDOW_SECONDS = BBB.ACTION_ARM_WINDOW_SECONDS or 30

local function membership(list)
    local set = {}
    for _, name in ipairs(list) do set[name] = true end
    return set
end

-- Keys rather than a quoted array: a source guard flags any line pairing a quoted
-- generation with a flavor token.
local GENERATIONS = { legacy = true, modern = true, unknown = true, ["n/a"] = true }

local MODES = membership(BBB.ACTION_MODES)
local REASONS = membership(BBB.ACTION_REASONS)
local DRY_RUN_CODES = membership(BBB.ACTION_DRY_RUN_CODES)
local MECHANISMS = membership(BBB.ACTION_MECHANISMS)
local ARM_REFUSALS = membership(BBB.ACTION_ARM_REFUSALS)

-- ── The declared families ───────────────────────────────────────────────────
-- Declared here, registered by the adapter files, so the verify readout can print a
-- `not_loaded` row for a family whose file failed to load.
--   kinds        the wire task kinds that route here (packages/protocol
--                WORKFLOW_TASK_KINDS). `cancel_scan` routes to `cancel`; `vendor` to
--                two families, a sale (the merchant dock's press, beside the plan's
--                sell checklist) and a purchase, so each risk has its own kill switch.
--   evidence     the BBB.ACTION_EVIDENCE row; both vendor families share one.
--   mechanism    the default for a committing family, from its call's protection
--                class: `destroy` (a protected container use) starts guided; `move`
--                starts on the plain call (the pickup is AllowedWhenUntainted), and so
--                does `vendor_sell` (a container use at an open merchant sells, a
--                situation the client permits addon code), the same defaults as
--                UI/Confirm.lua's MECHANISM_DEFAULTS.
--   tryMechanism what the "try the button" affordance attempts: the plain call. A
--                refusal degrades the family and the stored record holds it.
--   house        an auction-house call: its mechanism record is also scoped by the
--                house generation (mechanismKey).
local FAMILIES = {
    buy = { mode = "full", kinds = { "buy" }, evidence = "buy", house = true,
            mechanism = "insecure-call", tryMechanism = "insecure-call" },
    post = { mode = "full", kinds = { "post" }, evidence = "post", house = true,
             mechanism = "insecure-call", tryMechanism = "insecure-call" },
    cancel = { mode = "full", kinds = { "cancel_scan" }, evidence = "cancel", house = true,
               mechanism = "insecure-call", tryMechanism = "insecure-call" },
    craft = { mode = "full", kinds = { "craft" }, evidence = "craft",
              mechanism = "insecure-call", tryMechanism = "insecure-call" },
    mail = { mode = "full", kinds = { "mail" }, evidence = "mail",
             mechanism = "insecure-call", tryMechanism = "insecure-call" },
    vendor_sell = { mode = "full", kinds = { "vendor" }, evidence = "vendor",
                    mechanism = "insecure-call", tryMechanism = "insecure-call" },
    vendor_buy = { mode = "full", kinds = { "vendor" }, evidence = "vendor",
                   mechanism = "insecure-call", tryMechanism = "insecure-call" },
    move = { mode = "full", kinds = { "move" }, evidence = "move",
             mechanism = "insecure-call", tryMechanism = "insecure-call" },
    destroy = { mode = "full", kinds = { "destroy" }, evidence = "destroy",
                mechanism = "player-executes", tryMechanism = "insecure-call" },
    gather = { mode = "checklist", kinds = { "gather" } },
    search = { mode = "read_only", kinds = {}, evidence = "search" },
    ledger = { mode = "read_only", kinds = {} },
    dashboard = { mode = "read_only", kinds = {} },
    shopping = { mode = "read_only", kinds = {} },
}
BBB.ACTION_FAMILIES = FAMILIES

-- The task kinds that carry no `action` block and route to no family. Named rather
-- than derived, so a kind that stops being a note has to be moved here by hand and
-- the set-equality test names it either way.
BBB.ACTION_NOTE_KINDS = { "acknowledge", "manual_note", "restock_note" }

-- The families that render and never write. No readout reads this list (both iterate
-- BBB.ACTION_FAMILIES); test_action_adapter_contract holds it equal to the read_only
-- families. Each surface's file registers its row at load through
-- RegisterReadOnlySurface, so a TOC without the file keeps `not_loaded`.
BBB.ACTION_READ_ONLY_SURFACES = { "search", "ledger", "dashboard", "shopping" }

-- The idempotent "register if you have not already" door each lazily-registering
-- adapter publishes, by family. `/bbb verify` and `/bbb probe` knock on all of them
-- first, so they describe the families this client has rather than the ones whose
-- window the player opened. The vendor families share one door.
BBB.ACTION_ENSURE_METHODS = {
    buy = "AHBuyEnsureAdapter",
    craft = "CraftEnsureAdapter",
    destroy = "DestroyEnsureAdapter",
    mail = "MailEnsureAdapter",
    move = "MoveEnsureAdapter",
    vendor_buy = "VendorEnsureAdapter",
    vendor_sell = "VendorEnsureAdapter",
}

local KIND_TO_FAMILIES = {}
for family, declared in pairs(FAMILIES) do
    for _, kind in ipairs(declared.kinds) do
        KIND_TO_FAMILIES[kind] = KIND_TO_FAMILIES[kind] or {}
        local row = KIND_TO_FAMILIES[kind]
        row[#row + 1] = family
    end
end

-- ── Kill switches ───────────────────────────────────────────────────────────
-- Both ship on. The master is one flip for a support conversation; the per-family table
-- switches one family off without the rest; an adapter's own `enabled()` is a third
-- vote; the fourth is the website's, which switches a family off for this addon
-- release without shipping another (ActionFamilyReleaseOff). All four must agree.
BBB.ACTION_ADAPTERS_ENABLED = true

local FAMILY_ENABLED = {}
for family in pairs(FAMILIES) do FAMILY_ENABLED[family] = true end
BBB.ACTION_FAMILY_ENABLED = FAMILY_ENABLED

-- The names the addon manifest's `disabledActionFamilies` may carry: the families
-- that move money or items. Any other name in the list switches nothing off.
BBB.ACTION_RELEASE_SWITCH_FAMILIES = {
    "buy", "post", "cancel", "craft", "mail", "vendor_sell", "move", "destroy", "vendor_buy",
}
local RELEASE_SWITCHABLE = membership(BBB.ACTION_RELEASE_SWITCH_FAMILIES)

-- ── The evidence table ──────────────────────────────────────────────────────
-- The eight write families by the four TOC flavors and WoW Forever (a client of its
-- own, not Retail's), plus `search` where a legacy call can raise the deprecation
-- modal. Every cell ships false and flips in the commit that lands its
-- docs/verification/in-client-evidence-<flavor>-<yyyymmdd>.md. No cell gates a family:
-- false reports `unverified_client` in a diagnostic and switches nothing off.
local EVIDENCE_WRITE_FAMILIES = {
    "buy", "post", "cancel", "craft", "mail", "vendor", "move", "destroy",
}
local EVIDENCE_FLAVORS = {
    "Vanilla", "TBC", "Mists", "Mainline", "Forever",
}

-- The flavors where a legacy auction call can meet AUCTION_HOUSE_SCRIPT_DEPRECATED.
-- Era cannot load the modern house; for TBC and MoP the line moves between builds, so
-- both are gated whatever a given build says. Which house a realm actually runs is
-- still BBB:AuctionGeneration's answer.
local SEARCH_GATED_FLAVORS = { "TBC", "Mists" }

local EVIDENCE = {}
for _, family in ipairs(EVIDENCE_WRITE_FAMILIES) do
    local row = {}
    for _, flavor in ipairs(EVIDENCE_FLAVORS) do row[flavor] = false end
    EVIDENCE[family] = row
end
do
    local row = {}
    for _, flavor in ipairs(SEARCH_GATED_FLAVORS) do row[flavor] = false end
    EVIDENCE.search = row
end
BBB.ACTION_EVIDENCE = EVIDENCE

-- Which kind of evidence a flavor can produce: every shipped flavor has a client an
-- owner can run, so every row is `live`.
BBB.ACTION_EVIDENCE_KIND = {
    Vanilla = "live", TBC = "live",
    Mists = "live", Mainline = "live", Forever = "live",
}

BBB.ACTION_EVIDENCE_VERDICTS = { "available", "unverified_client", "harness_only" }

-- The evidence column a game-version slug belongs to. An unplaced build gets no key
-- (never Era's cells). WoW Forever is placed and has its own column; `wrath` and `cata`
-- ship no manifest, so they take the unplaced answer.
local FLAVOR_KEY_BY_VERSION = {
    ["classic-era"] = "Vanilla",
    tbc = "TBC",
    mists = "Mists",
    retail = "Mainline",
    forever = "Forever",
}

-- ── Session state ───────────────────────────────────────────────────────────
-- Per session, never saved: a saved arm would let yesterday's numbers be committed by
-- today's click.
local ADAPTERS = {}
BBB.ACTION_ADAPTERS = ADAPTERS

local states = {}
local armed = {}
local degraded = {}
local sessionMechanisms = {}
local armSequence = 0

local REQUIRED_FIELDS = {
    "family", "enabled", "describe", "dryRun", "arm", "commit",
}

-- The one place an adapter's commit is CALLED. A call rather than
-- `pcall(entry.commit, prepared)`, which would launder it past the source guard that
-- keeps every other file's commit behind a click.
local function runCommit(entry, prepared)
    return entry.commit(prepared)
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function refuse(code)
    -- Unreachable today: guards a refusal added without its vocabulary entry.
    if not ARM_REFUSALS[code] then
        code = "commit_failed"
    end
    return false, code
end

local function callable(value)
    return type(value) == "function"
end

-- A protected call into an adapter: ok plus the value, never a raise, because every
-- path here runs from a click handler the client does not wrap.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- ── The adapter kit ─────────────────────────────────────────────────────────
-- The scaffold every family file shares, published as BBB.ActionKit so a family
-- carries only its own revalidation and client calls. Each function takes the addon
-- object it reads through explicitly: the auction and mail lanes pass `BBB`, the
-- logistics and craft lanes `self`.
local Kit = {}
BBB.ActionKit = Kit

-- The clock, or nil. An arm window with no clock has no expiry, and an arm that
-- never expires is exactly the staleness the confirmation doctrine forbids.
function Kit.serverNow(addon)
    if not callable(addon.ServerNow) then return nil end
    local ok, value = pcall(addon.ServerNow, addon)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- The one combat probe. `policy` is what a client that cannot answer (no predicate,
-- or one that raises) reads as. "closed": in combat, where guessing otherwise runs a
-- call or writes attributes the client refuses mid-fight. "open": out of combat,
-- where the client's own protection enforces and the check only words a message.
function Kit.inCombat(policy)
    local fn = _G.InCombatLockdown
    if not callable(fn) then return policy ~= "open" end
    local ok, value = pcall(fn)
    if not ok then return policy ~= "open" end
    return value and true or false
end

-- One field of a stopped confirmation's diff.
function Kit.field(key, was, now, kind)
    return { key = key, was = was, now = now, kind = kind or "text" }
end

-- A family's `diffFor(reason, fields)` over its own refusal-to-diff map: the diff a
-- stopped confirmation carries, in spec 01's closed shape. `fields` is what the panel
-- lists; a refusal with no field-level story still names its reason.
function Kit.diffFor(map)
    return function(reason, fields)
        return { reason = map[reason] or "revalidation_raised", fields = fields or {} }
    end
end

-- The plan state, or nil where it cannot be read. A plan that is not active reads as
-- none unless `anyStatus` asks for it whatever its status.
function Kit.planState(addon, anyStatus)
    if not callable(addon.WorkflowPlanState) then return nil end
    local ok, state = pcall(addon.WorkflowPlanState, addon)
    if not ok or type(state) ~= "table" then return nil end
    if not anyStatus and state.status ~= "active" then return nil end
    return state
end

-- The task record itself, for its revision and its plan-side progress.
function Kit.taskRecord(addon, uid)
    if not callable(addon.WorkflowTasks) then return nil end
    local ok, tasks = pcall(addon.WorkflowTasks, addon)
    if not ok or type(tasks) ~= "table" then return nil end
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" and task.taskUid == uid then return task end
    end
    return nil
end

-- The plan-choke word to a logistics family's own. The choke answers in the wire's
-- `task_blocked` vocabulary and this is where the two meet: a reason naming a fact the
-- surface has a sentence for keeps its meaning, and everything else becomes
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

-- The task's validated `action` block, through the plan choke and nowhere else.
-- `BBB:WorkflowActionTask` is the only reachable route to one, and the block it
-- answers is a fresh per-call copy that has already passed every eligibility gate. A
-- block the choke routes to another family than `family` is refused. Answers the
-- block, nil and the family it routed to.
function Kit.actionFor(addon, taskUid, family)
    if not callable(addon.WorkflowActionTask) then return nil, "adapter_unsupported" end
    local ok, action, reason, routed = pcall(addon.WorkflowActionTask, addon, taskUid)
    if not ok then return nil, "client_refused" end
    if action == nil then
        return nil, CHOKE_REFUSALS[reason] or "adapter_unsupported"
    end
    if routed ~= family then return nil, "validation_failed" end
    return action, nil, routed
end

-- The player's own "skip always" list, through a feature-detected accessor.
function Kit.locallyIgnored(addon, action)
    if not callable(addon.LogisticsIgnored) then return false end
    local ok, ignored = pcall(addon.LogisticsIgnored, addon, action.itemKey)
    return ok and ignored == true
end

-- One receipt through the writer, never a raise.
function Kit.receipt(addon, event, details)
    if not callable(addon.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(addon.StoreWorkflowReceipt, addon, event, details)
    return ok and stored == true
end

-- A `task_blocked` row for a task of the active plan, stamped by the plan
-- (BBB:WorkflowReceiptStamps), or false.
function Kit.blockedReceipt(addon, uid, revision, reasonCode)
    if Kit.planState(addon) == nil or uid == nil then return false end
    if not callable(addon.WorkflowReceiptStamps) then return false end
    local details = addon:WorkflowReceiptStamps(uid, revision)
    if details == nil then return false end
    details.reasonCode = reasonCode
    return Kit.receipt(addon, "task_blocked", details)
end

-- A receipt's stamps for `taskUid` as the plan holds it NOW: the wire pairs uid and
-- revision in both directions, and a row carrying a revision the plan does not have is
-- a row the server refuses, so the revision is the plan's own and a uid it does not
-- carry has no stamps. A nil uid stamps a plan-level row.
function Kit.planStamps(addon, taskUid)
    if not callable(addon.WorkflowReceiptStamps) then return nil end
    local stamps = addon:WorkflowReceiptStamps(taskUid)
    if stamps == nil then return nil end
    if taskUid ~= nil and callable(addon.WorkflowTasks) then
        local tasksOk, tasks = pcall(addon.WorkflowTasks, addon)
        if tasksOk and type(tasks) == "table" then
            for _, task in ipairs(tasks) do
                if task.taskUid == taskUid then stamps.taskRevision = task.revision break end
            end
        end
        if stamps.taskRevision == nil then return nil end
    end
    return stamps
end

-- A later login can have a different linked account, grant or capture floor.
function Kit.stampPending(addon, pending, requestedQty)
    pending.collectionGeneration = addon:CollectionGeneration()
    pending.taskSyncAllowed = addon:TaskSyncAllowed()
    pending.capturedAt = Kit.serverNow(addon)
    pending.requestedQty = requestedQty
    return pending
end

function Kit.sameGeneration(addon, pending)
    return type(pending) == "table" and pending.collectionGeneration ~= nil
        and pending.collectionGeneration == addon:CollectionGeneration()
end

function Kit.canReportPending(addon, pending)
    return Kit.sameGeneration(addon, pending) and pending.taskSyncAllowed == true
        and addon:TaskSyncAllowed() and type(pending.capturedAt) == "number"
        and pending.capturedAt < 2 ^ 53 and pending.capturedAt == math.floor(pending.capturedAt)
        and pending.capturedAt > addon:ReceiptsCaptureFloor()
end

-- The stamps an attempt froze when it was made, as a fresh receipt table, or nil when
-- `frozen` is not a whole set for this task: an outcome settling after its list expired
-- or was replaced belongs to the list the attempt was made under, as AHBuy's rows do.
local function frozenStamps(frozen, taskUid)
    if type(frozen) ~= "table" or frozen.planSequence == nil or frozen.deviceRef == nil then
        return nil
    end
    if taskUid ~= nil and (frozen.taskRevision == nil
        or (frozen.taskUid ~= nil and frozen.taskUid ~= taskUid)) then
        return nil
    end
    return {
        planSequence = frozen.planSequence,
        deviceRef = frozen.deviceRef,
        taskUid = taskUid,
        taskRevision = taskUid ~= nil and frozen.taskRevision or nil,
    }
end

-- One receipt about `taskUid`, stamped by planStamps, with `extra`'s fields merged in.
-- `frozen` (optional: planSequence, taskRevision, deviceRef, as planStamps answered at
-- the attempt) stamps it instead, whatever the plan holds now. A row the bags made
-- (`local:`) is not a plan task and writes nothing. The auction lanes pass no `family`:
-- the writer's family key dedupes family-WIDE facts, and a per-task refusal folded into
-- it would let one task's refusal suppress the next's.
function Kit.taskReceipt(addon, event, taskUid, extra, frozen)
    if not callable(addon.StoreWorkflowReceipt) then return false end
    if type(taskUid) == "string" and taskUid:sub(1, 6) == "local:" then return false end
    local details = frozenStamps(frozen, taskUid) or Kit.planStamps(addon, taskUid)
    if not details then return false end
    for key, value in pairs(extra or {}) do details[key] = value end
    local ok, stored = pcall(addon.StoreWorkflowReceipt, addon, event, details)
    return ok and stored == true
end

-- The verdict the client gave OUR call, and only ours. The refusal events are global
-- and carry the offending addon and function name, so time alone would attribute any
-- other addon's refusal inside the window to this call — and a latch would then make
-- the misattribution durable.
function Kit.refusalVerdict(addon, token)
    if not callable(addon.WorkflowActionRefusal) then return nil end
    local ok, verdict = pcall(addon.WorkflowActionRefusal, addon, token)
    if not ok or type(verdict) ~= "string" then return nil end
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

-- The pending-action token one protected call is made under, or nil.
function Kit.armCall(addon, taskUid, call)
    if not callable(addon.ArmWorkflowAction) then return nil end
    local ok, token = pcall(addon.ArmWorkflowAction, addon, taskUid, call)
    if not ok then return nil end
    return token
end

-- The registry half of a family's refusal latch: degrade the family to guided manual.
-- Answers whether the registry recorded it. Each family keeps its own latch and the
-- rule that lifts it.
function Kit.degrade(addon, family, reason)
    if not callable(addon.DegradeActionMechanism) then return false end
    local ok, recorded = pcall(addon.DegradeActionMechanism, addon, family, reason)
    return ok and recorded == true
end

-- What a refused commit hands its surface: nothing performed (`countField`, the
-- family's own count, is zero), the refusal with its diff, and whether the family is
-- latched to guided manual.
function Kit.commitRefusal(prepared, reason, diff, countField, guided)
    return {
        ok = false,
        taskUid = prepared and prepared.taskUid or nil,
        [countField] = 0,
        refusal = { reason = reason, diff = diff },
        guided = guided or nil,
    }
end

-- A family's progress store in the per-character file (`key` names the family's own),
-- or nil when it does not exist and `create` is false.
function Kit.progressStore(key, create)
    local db = rawget(_G, "BootyBayBrokerCharDB")
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G.BootyBayBrokerCharDB = db
    end
    local store = db[key]
    if type(store) ~= "table" then
        if not create then return nil end
        store = {}
        db[key] = store
    end
    return store
end

-- Whether a family's settle `wait` is over, decided at read time like the plan window
-- and the arm window: the client reported, or the wait has stood long enough (`bound`
-- seconds, StoredBound) that a client which never reports is not holding the button
-- hostage. A clockless client has no expiry at all, the direction that cannot re-arm
-- a button early.
function Kit.settleDone(addon, wait, bound)
    if wait == nil then return true end
    if wait.reported then return true end
    local now = Kit.serverNow(addon)
    local ceiling = math.max(1, math.floor(BBB.StoredBound(bound, 10)))
    if now ~= nil and wait.at ~= nil and now - wait.at >= ceiling then
        wait.timedOut = true
        return true
    end
    return false
end

-- The legend entry a money leaf's `source` index resolves to, or nil.
function Kit.legendEntry(action, leaf)
    if type(leaf) ~= "table" or type(leaf.source) ~= "number" then return nil end
    local srcs = type(action) == "table" and action.srcs or nil
    if type(srcs) ~= "table" then return nil end
    local entry = srcs[leaf.source + 1]
    if type(entry) ~= "table" then return nil end
    if type(entry.name) ~= "string" or entry.name == "" then return nil end
    if type(entry.asOf) ~= "number" then return nil end
    return entry
end

-- Register the adapter `build()` answers for `family` unless the registry already
-- holds one: idempotent and never raises. `registered` is the family file's own table
-- of attempts, so a refused registration is not retried on every ask.
function Kit.ensureFamily(addon, family, build, registered)
    if not callable(addon.RegisterActionAdapter) then return false end
    if callable(addon.ActionAdapter) then
        local ok, held = pcall(addon.ActionAdapter, addon, family)
        if ok and held ~= nil then
            registered[family] = true
            return true
        end
    end
    if registered[family] then return false end
    registered[family] = true
    pcall(addon.RegisterActionAdapter, addon, build())
    return addon:ActionAdapter(family) ~= nil
end

local function setState(family, level, reason)
    states[family] = { level = level, reason = reason }
end

-- ── Registration ────────────────────────────────────────────────────────────

--- Register one family's adapter. Raises on a malformed entry: the only caller is an
--- adapter file at load, where a silent rejection would read as a packaging failure.
--- `entry` holds the six declared fields, or five for a family with no commit.
function BBB:RegisterActionAdapter(entry)
    assert(type(entry) == "table", "an adapter is a table of the declared fields")
    local family = entry.family
    assert(type(family) == "string" and FAMILIES[family],
        ("%s is not a declared action family"):format(tostring(family)))
    assert(ADAPTERS[family] == nil,
        ("%s already has an adapter; two for one family is a load-order bug")
            :format(family))
    -- An adapter may not re-declare its family's mode. The mode decides whether a
    -- commit is even legal, so a file that could set it could grant itself one.
    assert(entry.mode == nil,
        ("%s must not declare a mode; the family table owns it"):format(family))

    local declared = FAMILIES[family]
    assert(MODES[declared.mode],
        ("%s declares the mode %q, which is not one of the three")
            :format(family, tostring(declared.mode)))
    -- `family` already found the declared row, so the loop skips it.
    for _, field in ipairs(REQUIRED_FIELDS) do
        if field == "commit" then
            if declared.mode == "full" then
                assert(callable(entry.commit),
                    ("%s is a write family and needs a commit"):format(family))
            else
                assert(entry.commit == nil,
                    ("%s is a %s family and must not carry a commit")
                        :format(family, declared.mode))
            end
        elseif field ~= "family" then
            assert(callable(entry[field]),
                ("%s needs a %s function"):format(family, field))
        end
    end

    ADAPTERS[family] = entry
    setState(family, "declared", "ok")
    return entry
end

--- The registered adapter for `family`, or nil where no file registered one.
function BBB:ActionAdapter(family)
    return ADAPTERS[family]
end

--- Register a READ-ONLY surface's row from the file that carries it. The registration
--- is the signal that the file is in this build (without it `absentReason` answers
--- `not_loaded`). It opens no execution path: the family must be declared read_only,
--- carries no commit, ArmAction and CommitAction refuse any non-`full` family, no task
--- kind routes to it, and its `arm` answers false anyway. `opts.enabled` is the
--- surface's own kill switch (read at call time); `opts.generation` answers the house
--- generation it routes by. Raises like RegisterActionAdapter.
function BBB:RegisterReadOnlySurface(family, opts)
    local declared = FAMILIES[family]
    assert(declared and declared.mode == "read_only",
        ("%s is not a declared read-only surface"):format(tostring(family)))
    opts = type(opts) == "table" and opts or {}
    local enabledFn, generationFn = opts.enabled, opts.generation
    return self:RegisterActionAdapter({
        family = family,
        enabled = function()
            if not callable(enabledFn) then return true end
            return enabledFn() ~= false
        end,
        -- Capability only: the file is here, so the surface is available.
        describe = function()
            local generation = "n/a"
            if callable(generationFn) then
                local ok, value = pcall(generationFn)
                if ok and type(value) == "string" then generation = value end
            end
            return { available = true, reason = "ok", generation = generation }
        end,
        -- A read-only surface has no task kind, so there is never a task to judge.
        dryRun = function() return "no_task" end,
        arm = function() return false end,
    })
end

--- Knock on every published `*EnsureAdapter` once, each feature-detected and pcall'd
--- on its own, so a read-only readout describes the families this client HAS. Answers
--- how many doors were reached.
function BBB:EnsureActionAdapters()
    local knocked, reached = {}, 0
    for _, method in pairs(BBB.ACTION_ENSURE_METHODS) do
        if not knocked[method] then
            knocked[method] = true
            if callable(self[method]) then
                reached = reached + 1
                pcall(self[method], self)
            end
        end
    end
    return reached
end

--- Whether this family's adapter file is in the build: its published `*EnsureAdapter`
--- exists exactly where the file loaded. A family that registers at file load has no
--- door, so it answers false.
local function familyFileLoaded(self, family)
    local method = BBB.ACTION_ENSURE_METHODS[family]
    return method ~= nil and callable(self[method])
end

-- Which absence this is for a declared family with no adapter: a published door means
-- the file is here but not asked yet (`not_registered`); no door is indistinguishable
-- from an absent file (`not_loaded`).
local function absentReason(self, family)
    return familyFileLoaded(self, family) and "not_registered" or "not_loaded"
end

--- The families a wire task kind routes to, as a fresh array. Empty for the note
--- kinds and for anything the wire does not ship.
function BBB:ActionFamiliesForKind(kind)
    local out = {}
    for index, family in ipairs(KIND_TO_FAMILIES[kind] or {}) do out[index] = family end
    return out
end

-- ── Kill switches ───────────────────────────────────────────────────────────

local function releaseOff(self, family)
    if not RELEASE_SWITCHABLE[family] then return false end
    if not callable(self.HelperActionFamilyDisabled) then return false end
    local ok, off = pcall(self.HelperActionFamilyDisabled, self, family)
    return ok and off == true
end

--- Whether the website has switched `family` off for this addon release: the desktop
--- app carries the manifest's `disabledActionFamilies` into APP_INFO. Any list the
--- session read takes the family away, a refused payload's and a live slot's included,
--- and only a strictly newer accepted policy gives it back (HelperActionFamilyDisabled's
--- held set). Only ever takes a press away, and never on a standalone install.
function BBB:ActionFamilyReleaseOff(family)
    return releaseOff(self, family)
end

--- The families switched off for this addon release, sorted, as a fresh array.
function BBB:ActionFamiliesReleaseOff()
    local out = {}
    for _, family in ipairs(BBB.ACTION_RELEASE_SWITCH_FAMILIES) do
        if releaseOff(self, family) then out[#out + 1] = family end
    end
    table.sort(out)
    return out
end

--- The sentence a surface says in place of its own switched-off line when `family` is
--- switched off for this addon release, or nil when it is not. `standalone` raises it
--- to open on a capital, for a line that draws it on its own.
function BBB:ActionFamilyReleaseOffText(family, standalone)
    if not releaseOff(self, family) then return nil end
    local text = label("ACTION_REASON_RELEASE_OFF",
        "this is paused for now; do it in the game's own window meanwhile.")
    local shell = BBB.UI
    if standalone and type(shell) == "table" and callable(shell.OpenOnCapital) then
        local ok, raised = pcall(shell.OpenOnCapital, text)
        if ok and type(raised) == "string" then text = raised end
    end
    return text
end

--- Whether every switch above `family` is on. The adapter's own vote is asked last, so
--- a switched-off family costs no client read.
function BBB:ActionFamilyEnabled(family)
    if not FAMILIES[family] then return false end
    if BBB.ACTION_ADAPTERS_ENABLED ~= true then return false end
    if FAMILY_ENABLED[family] ~= true then return false end
    if releaseOff(self, family) then return false end
    local entry = ADAPTERS[family]
    if entry == nil then return true end
    local ok, value = guarded(entry.enabled)
    if not ok then return false end
    return value ~= false
end

-- ── Evidence ────────────────────────────────────────────────────────────────

--- The TOC flavor this client is, or nil where its build cannot be placed.
function BBB:ActionFlavorKey()
    if callable(self.UnmappedInterface) then
        local ok, unmapped = pcall(self.UnmappedInterface, self)
        if ok and unmapped then return nil end
    end
    if not callable(self.GetGameVersion) then return nil end
    local ok, version = pcall(self.GetGameVersion, self)
    if not ok then return nil end
    return FLAVOR_KEY_BY_VERSION[version]
end

--- The verdict a family's evidence cell resolves to, from explicit arguments so a
--- caller can ask about a client it is not running on (`flavorKey` nil = unplaced).
function BBB:ActionEvidenceVerdict(family, flavorKey, cell)
    local declared = FAMILIES[family]
    local row = declared and declared.evidence and EVIDENCE[declared.evidence]
    -- Ungated: a family with no commit, or one whose flavor is outside the gate,
    -- has nothing an evidence file could say about it.
    if not row then return "available" end
    if flavorKey == nil then return "unverified_client" end
    if row[flavorKey] == nil then return "available" end
    if cell ~= true then return "unverified_client" end
    local kind = BBB.ACTION_EVIDENCE_KIND[flavorKey]
    -- No shipped row is `harness`; `harness_only` stays in the closed verdict set the
    -- wire and the site share, so it keeps a mapping.
    if kind == "harness" then return "harness_only" end
    if kind == "live" then return "available" end
    return "unverified_client"
end

--- The verdict for `family` on the client this session is running on.
function BBB:ActionEvidence(family)
    local declared = FAMILIES[family]
    if not declared then return nil end
    local flavorKey = self:ActionFlavorKey()
    local row = declared.evidence and EVIDENCE[declared.evidence]
    local cell = row and flavorKey and row[flavorKey] or false
    return self:ActionEvidenceVerdict(family, flavorKey, cell)
end

-- ── Mechanism records ───────────────────────────────────────────────────────
-- THE ONE STORE: UI/Confirm.lua builds the button and this file gates the arm, so the
-- widget catalog reads and writes these records through StoredActionMechanism,
-- RememberActionMechanism and DegradeActionMechanism. Its own per-generation default
-- for an unobserved family is never more permissive than the one declared here.
-- One flat string key per row. The saved file travels between installs of one account,
-- so an auction-house family is scoped by flavor, house generation and family; every
-- other family by flavor and family alone (the generation can flip mid-session, and a
-- key carrying it forgot a recorded refusal at the flip).
local function mechanismKey(self, family)
    local flavorKey = self:ActionFlavorKey() or "unplaced"
    local declared = FAMILIES[family]
    if not (declared and declared.house) then
        return flavorKey .. "/" .. family
    end
    local generation = "unknown"
    if callable(self.AuctionGeneration) then
        local ok, value = pcall(self.AuctionGeneration, self)
        if ok and type(value) == "string" then generation = value end
    end
    return flavorKey .. "/" .. generation .. "/" .. family
end

-- The persisted store, or nil when SavedVariables are unreadable; sessionMechanisms
-- then holds a degradation for this session.
local function mechanismStore(self)
    if not callable(self.GlobalTable) then return nil end
    local ok, store = pcall(self.GlobalTable, self, "actionMechanism")
    if not ok or type(store) ~= "table" then return nil end
    return store
end

-- The same store for a read, which makes none: a surface asks at every paint, and only an answer of the
-- client's is worth a table in the saved file.
local function readMechanisms(addon) return addon.db.global.actionMechanism end
local function storedMechanisms(self)
    local ok, store = pcall(readMechanisms, self)
    return ok and type(store) == "table" and store or nil
end

local function rememberMechanism(self, family, mechanism)
    local key = mechanismKey(self, family)
    sessionMechanisms[key] = mechanism
    local store = mechanismStore(self)
    if store then store[key] = mechanism end
end

--- What has been OBSERVED about this family on this client, or nil. Separate from
--- ActionMechanism because the widget catalog falls back to a different default.
function BBB:StoredActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return nil end
    local key = mechanismKey(self, family)
    local store = storedMechanisms(self)
    local remembered = (store and store[key]) or sessionMechanisms[key]
    -- A stored forward for a family that declares none (an older destroy record) reads
    -- as no record, the widget catalog's rule too.
    if remembered == "secure-forward" and declared.tryMechanism ~= "secure-forward" then
        return nil
    end
    if MECHANISMS[remembered] then return remembered end
    return nil
end

--- How this family's commit is performed on this client: the persisted answer where
--- one has been observed, the declared default otherwise, and nil for a family that
--- commits nothing.
function BBB:ActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return nil end
    local remembered = self:StoredActionMechanism(family)
    if remembered ~= nil then return remembered end
    return declared.mechanism
end

--- Record a mechanism the client did NOT refuse (the widget catalog's upgrade writes
--- through here). Refuses `player-executes`: a degrade must also disarm and say why,
--- which is DegradeActionMechanism.
function BBB:RememberActionMechanism(family, mechanism)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return false end
    if not MECHANISMS[mechanism] or mechanism == "player-executes" then return false end
    rememberMechanism(self, family, mechanism)
    degraded[family] = nil
    return true
end

--- The client refused this family's call here. Fall back to guided manual, persist
--- it, and disarm — the next click must not re-run a call the client just refused.
--- `reason` is the client's own word for the refusal, kept as the state's reason.
function BBB:DegradeActionMechanism(family, reason)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return false end
    rememberMechanism(self, family, "player-executes")
    degraded[family] = true
    armed[family] = nil
    setState(family, "degraded", reason)
    return true
end

--- The player asked for the button back: move the family to its `tryMechanism`,
--- persist it, and RE-PROBE, because a degrade parked it at `degraded` and ArmAction
--- arms only a `probed` family.
function BBB:UpgradeActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.tryMechanism == nil then return false end
    rememberMechanism(self, family, declared.tryMechanism)
    degraded[family] = nil
    -- Re-asked rather than asserted: the kill switch or the open window may have
    -- changed since the refusal.
    if ADAPTERS[family] ~= nil then self:DescribeAction(family) end
    return true
end

-- ── The lifecycle ───────────────────────────────────────────────────────────

-- The standing arm, or nil. Expiry is decided at READ time and the expired record is
-- kept, so a late click says "your window closed" rather than "you never armed".
local function currentArm(self, family)
    local arm = armed[family]
    if arm == nil then return nil end
    if arm.expired then return arm end
    local now = Kit.serverNow(self)
    if now == nil or now >= arm.expiresAt then
        arm.expired = true
        if states[family] and states[family].level == "armed" then
            setState(family, "probed", "arm_expired")
        end
    end
    return arm
end

--- This family's state row `{ level, reason }`, or nil for an undeclared family.
--- Reading it expires a standing arm.
function BBB:ActionState(family)
    if not FAMILIES[family] then return nil end
    currentArm(self, family)
    local row = states[family]
    if row == nil then
        if ADAPTERS[family] then return { level = "declared", reason = "ok" } end
        return { level = "declared", reason = absentReason(self, family) }
    end
    return { level = row.level, reason = row.reason }
end

--- Capability only: what this family can do on this client now, never a server request
--- or a number. Answers `{ family, available, reason, mode, generation, evidence }`, or
--- nil for an undeclared family.
function BBB:DescribeAction(family)
    local declared = FAMILIES[family]
    if not declared then return nil end
    local row = {
        family = family,
        mode = declared.mode,
        generation = "n/a",
        evidence = self:ActionEvidence(family),
    }

    if not self:ActionFamilyEnabled(family) then
        row.available, row.reason = false, "kill_switch_off"
        setState(family, "disabled", "kill_switch_off")
        return row
    end

    local entry = ADAPTERS[family]
    if entry == nil then
        local reason = absentReason(self, family)
        row.available, row.reason = false, reason
        setState(family, "declared", reason)
        return row
    end

    local ok, answer = guarded(entry.describe)
    -- A raise, a non-table, a reason outside the closed set or a contradicting mode is
    -- reported as `api_absent` with describeFailed set: no free text reaches a record.
    if not ok or type(answer) ~= "table" or not REASONS[answer.reason]
        or (answer.mode ~= nil and answer.mode ~= declared.mode) then
        row.available, row.reason, row.describeFailed = false, "api_absent", true
        setState(family, "disabled", "api_absent")
        return row
    end

    row.available = answer.available == true
    row.reason = answer.reason
    -- Only a generation the discriminator can answer; free text never reaches the
    -- verify record.
    if GENERATIONS[answer.generation] then row.generation = answer.generation end
    if not row.available then
        setState(family, "disabled", row.reason)
    elseif degraded[family] then
        setState(family, "degraded", row.reason)
    else
        setState(family, "probed", row.reason)
    end
    return row
end

--- The idle verdict for a task as a closed code; anything else (a raise, a number, a
--- sentence) becomes `unknown`.
function BBB:DryRunAction(family, task)
    if not FAMILIES[family] then return nil end
    if not self:ActionFamilyEnabled(family) then return "unknown" end
    local entry = ADAPTERS[family]
    if entry == nil then return "unknown" end
    local ok, code = guarded(entry.dryRun, task)
    if not ok or not DRY_RUN_CODES[code] then return "unknown" end
    return code
end

--- Configure the family's attributes and open the arm window, inside the click that
--- will commit. Answers the one-shot token CommitAction needs, or false and a member of
--- the closed arm-refusal set.
function BBB:ArmAction(family, prepared)
    local declared = FAMILIES[family]
    if not declared then return refuse("not_probed") end
    if not self:ActionFamilyEnabled(family) then return refuse("kill_switch_off") end
    local entry = ADAPTERS[family]
    if entry == nil then return refuse("not_probed") end
    if declared.mode ~= "full" then return refuse("not_probed") end

    local state = self:ActionState(family)

    -- Guided manual is a different mechanism, not a degraded arm: no attributes are
    -- written for a call the player makes in Blizzard's UI. Checked before the level,
    -- with `degraded` admitted, so the one persisted fact answers `player_executes`
    -- both in the session that saw the refusal and after a /reload.
    if self:ActionMechanism(family) == "player-executes"
        and (state.level == "probed" or state.level == "degraded") then
        return refuse("player_executes")
    end
    if state.level ~= "probed" then return refuse("not_probed") end
    if Kit.inCombat("closed") then return refuse("in_combat") end

    local now = Kit.serverNow(self)
    if now == nil then return refuse("no_clock") end

    -- Both halves: the call did not raise AND the adapter's verdict is truthy. A false
    -- or nil verdict mints no token. The adapter's second return is not consumed: the
    -- refusal set stays closed so a surface can always render it.
    local ok, verdict = guarded(entry.arm, prepared)
    if not ok or not verdict then return refuse("arm_failed") end

    armSequence = armSequence + 1
    local token = ("%s:%d:%d"):format(family, armSequence, now)
    armed[family] = {
        token = token,
        prepared = prepared,
        expiresAt = now + BBB.ACTION_ARM_WINDOW_SECONDS,
        expired = false,
    }
    setState(family, "armed", "ok")
    return token
end

--- Perform the family's single protected call. Reachable only from a real OnClick, and
--- it CONSUMES the arm: one confirmation performs one action. Answers true and the
--- adapter's result, or false and the refusal code.
function BBB:CommitAction(family, token)
    local declared = FAMILIES[family]
    if not declared or declared.mode ~= "full" then return refuse("not_armed") end
    if not self:ActionFamilyEnabled(family) then return refuse("kill_switch_off") end

    local arm = currentArm(self, family)
    if arm == nil then return refuse("not_armed") end
    if arm.expired then
        if arm.token == token then return refuse("arm_expired") end
        return refuse("arm_superseded")
    end
    if arm.token ~= token then return refuse("arm_superseded") end

    -- Consumed BEFORE the call, not after: a commit that raised half way through
    -- would otherwise leave the arm standing and let the next click run it again.
    armed[family] = nil
    setState(family, "probed", "ok")

    local entry = ADAPTERS[family]
    if entry == nil then return refuse("not_probed") end
    local ok, result = pcall(runCommit, entry, arm.prepared)
    if not ok then return refuse("commit_failed") end
    return true, result
end

-- ── Words for the closed reason set ─────────────────────────────────────────
-- One sentence per reason, consumed by id everywhere. Functions, because
-- Locales\enUS.lua loads after this file.
local REASON_TEXT = {
    ok = function() return label("ACTION_REASON_OK", "ready") end,
    kill_switch_off = function()
        return label("ACTION_REASON_KILL_SWITCH_OFF", "this action is switched off")
    end,
    api_absent = function()
        return label("ACTION_REASON_API_ABSENT", "the game does not offer that action")
    end,
    generation_mismatch = function()
        return label("ACTION_REASON_GENERATION_MISMATCH",
            "this action does not work with this realm's auction house")
    end,
    frame_closed = function()
        return label("ACTION_REASON_FRAME_CLOSED", "open the window this action needs")
    end,
    plan_absent = function()
        return label("ACTION_REASON_PLAN_ABSENT", "no task list is loaded")
    end,
    plan_stale = function()
        return label("ACTION_REASON_PLAN_STALE", "your task list is out of date; the next one from"
            .. " the desktop app can load on its own, or right away after a reload")
    end,
    unverified_client = function()
        return label("ACTION_REASON_UNVERIFIED_CLIENT",
            "this action has not been tested on this game version yet")
    end,
    -- Every declared family's adapter file is in every TOC, so this never claims the
    -- game version lacks the action.
    not_loaded = function()
        return label("ACTION_REASON_NOT_LOADED",
            "the addon has not loaded this action")
    end,
    not_registered = function()
        return label("ACTION_REASON_NOT_REGISTERED",
            "open this action's section to set it up")
    end,
    -- The one arm refusal that is a durable client fact rather than a moment, so it
    -- also has a reason sentence (AHPostRowText falls through to this map).
    player_executes = function()
        return label("ACTION_REASON_PLAYER_EXECUTES",
            "the game does not let addons do this; do it yourself and this list updates")
    end,
}

--- The player-facing sentence for a reason, or nil outside the closed set (a surface
--- must never render the raw token).
function BBB:ActionReasonText(reason)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

-- ── Words for the closed ARM-REFUSAL set ────────────────────────────────────
-- "Why did the click you just made not happen", so each sentence names the NEXT MOVE
-- rather than restating the refusal. Functions, like the map above.
local REFUSAL_TEXT = {
    -- Consumed by a commit, dropped by a degrade, or never made: the action restarts at
    -- the button, which re-runs the whole revalidation.
    not_armed = function()
        return label("ACTION_ARM_REFUSAL_NOT_ARMED",
            "nothing is set up to confirm; press the button again to start this action.")
    end,
    -- One arm per family. A second row armed after this one, so the click the
    -- player is making now belongs to the row they armed last.
    arm_superseded = function()
        return label("ACTION_ARM_REFUSAL_ARM_SUPERSEDED",
            "another action was set up after this one; press this row's button again.")
    end,
    -- Pressing again re-reads the numbers.
    arm_expired = function()
        return label("ACTION_ARM_REFUSAL_ARM_EXPIRED",
            "this confirmation ran out of time; press the button again to re-check the numbers.")
    end,
    -- The client refuses an attribute write in lockdown. The fight ends by itself,
    -- so the instruction is a wait and a second press, not a setting.
    in_combat = function()
        return label("ACTION_ARM_REFUSAL_IN_COMBAT",
            "you are in combat; leave the fight and press the button again.")
    end,
    -- No clock, no expiry; the clock answers within seconds of a login.
    no_clock = function()
        return label("ACTION_ARM_REFUSAL_NO_CLOCK",
            "the game has not given a time yet; wait a moment, then press the button again.")
    end,
    -- A switch, not a fault: `/bbb verify` says which families are on.
    kill_switch_off = function()
        return label("ACTION_ARM_REFUSAL_KILL_SWITCH_OFF",
            "this action is switched off; /bbb verify lists what is switched on.")
    end,
    -- The catch-all: an adapter that never loaded, a probe not yet run, or a family the
    -- client refused earlier. Both moves are named, cheapest first.
    not_probed = function()
        return label("ACTION_ARM_REFUSAL_NOT_PROBED",
            "this action is not ready here; open the"
            .. " window again, and /bbb verify says why.")
    end,
    -- One sentence and key for both sets.
    player_executes = REASON_TEXT.player_executes,
    -- Nothing was written or spent, so a second press is safe.
    arm_failed = function()
        return label("ACTION_ARM_REFUSAL_ARM_FAILED",
            "this action could not be set up; press the button"
            .. " again, and /bbb verify if it keeps failing.")
    end,
    -- The call was made and raised, so whether it acted is unknown: inviting a second
    -- press would invite a second purchase.
    commit_failed = function()
        return label("ACTION_ARM_REFUSAL_COMMIT_FAILED",
            "the game did not answer that action; check whether"
            .. " it went through before pressing again.")
    end,
}

--- The player-facing sentence for an arm refusal. ALWAYS words, unlike
--- ActionReasonText: the caller is a click that already failed, so anything outside the
--- set gets the generic sentence.
function BBB:ActionArmRefusalText(code)
    local entry = type(code) == "string" and REFUSAL_TEXT[code] or nil
    if not entry then
        return label("ACTION_ARM_REFUSAL_UNKNOWN",
            "that action did not happen; press the button again to try it.")
    end
    return entry()
end
