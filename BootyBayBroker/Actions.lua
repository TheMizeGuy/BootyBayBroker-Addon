-- The registry of action adapters: the only path to a call that spends money or moves items, and
-- `BBB.ActionKit`, which the family files share. No event or timer here: only a click acts.

local _, BBB = ...

local label = BBB.LocaleLabel

-- ── The closed vocabularies ───────────────────────────────────────────────────

-- `checklist` prepares a list and commits nothing; `read_only` has no task kind at all.
BBB.ACTION_MODES = { "full", "checklist", "read_only" }

-- `not_loaded`: this build does not carry the family. `not_registered`: it does, but nothing has
-- asked it yet. Upload consent is no reason here: it governs recording, not acting.
BBB.ACTION_REASONS = {
    "ok", "kill_switch_off", "api_absent", "generation_mismatch", "frame_closed",
    "plan_absent", "plan_stale", "unverified_client", "not_loaded", "not_registered",
}

-- Never a number, or an idle panel would show a price.
BBB.ACTION_DRY_RUN_CODES = {
    "ready", "no_task", "revalidation_diff", "funds_short", "cap_reached",
    "throttled", "blocked_protection", "listing_unknown", "panel_not_opened",
    "unknown",
}

-- `declared`: no adapter yet. `probed`: `describe` answered available. `degraded`: the client
-- refused the call, and guided manual is stored.
BBB.ACTION_STATES = { "declared", "probed", "armed", "degraded", "disabled" }

-- - `insecure-call`: our own button's OnClick carries the hardware event.
-- - `secure-forward`: a SecureActionButtonTemplate's attributes declare the action and the client
--   performs it. No family uses it.
-- - `player-executes`: guided manual, where the player clicks in Blizzard's own UI.
BBB.ACTION_MECHANISMS = { "insecure-call", "secure-forward", "player-executes" }

-- Checked on the way out (`refuse`): a surface shows nothing for a code it cannot map.
BBB.ACTION_ARM_REFUSALS = {
    "not_armed", "arm_superseded", "arm_expired", "in_combat", "no_clock",
    "kill_switch_off", "not_probed", "player_executes", "arm_failed",
    "commit_failed",
}

-- Rows of the verify record, one per family with room to spare.
BBB.MAX_ACTION_ADAPTER_ROWS = 16

-- Seconds: long enough to read what changed, short enough that a player who walked away must check
-- again.
BBB.ACTION_ARM_WINDOW_SECONDS = BBB.ACTION_ARM_WINDOW_SECONDS or 30

local function membership(list)
    local set = {}
    for _, name in ipairs(list) do set[name] = true end
    return set
end

-- Keys, not a quoted list: a source guard flags any line that pairs a quoted generation with a
-- flavor.
local GENERATIONS = { legacy = true, modern = true, unknown = true, ["n/a"] = true }

local MODES = membership(BBB.ACTION_MODES)
local REASONS = membership(BBB.ACTION_REASONS)
local DRY_RUN_CODES = membership(BBB.ACTION_DRY_RUN_CODES)
local MECHANISMS = membership(BBB.ACTION_MECHANISMS)
local ARM_REFUSALS = membership(BBB.ACTION_ARM_REFUSALS)

-- ── The declared families ─────────────────────────────────────────────────────
-- - Declared here, so `/bbb verify` has a row for a family whose file failed to load.
-- - `kinds`: wire task kinds. Two families take `vendor`, so each has its own kill switch.
-- - `mechanism`: the default; UI/Confirm.lua's own is never more permissive.
-- - `house`: an auction-house call, so its mechanism is also stored per house generation.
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

-- Task kinds with no `action` block, which route to no family.
BBB.ACTION_NOTE_KINDS = { "acknowledge", "manual_note", "restock_note" }

-- The families that show and never write. Each one's file registers it at load, so a manifest
-- without the file keeps `not_loaded`.
BBB.ACTION_READ_ONLY_SURFACES = { "search", "ledger", "dashboard", "shopping" }

-- Adapters that register on first use. `/bbb verify` and `/bbb probe` call every one of these
-- first, so they describe what this client has and not only what the player has opened.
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

-- ── Kill switches ─────────────────────────────────────────────────────────────
--
-- Four must agree: the master, the family's own, the adapter's `enabled()`, and the website's,
-- which can switch a family off for this release (`BBB:ActionFamilyReleaseOff`).
BBB.ACTION_ADAPTERS_ENABLED = true

local FAMILY_ENABLED = {}
for family in pairs(FAMILIES) do FAMILY_ENABLED[family] = true end
BBB.ACTION_FAMILY_ENABLED = FAMILY_ENABLED

-- The names the manifest's `disabledActionFamilies` may carry: the families that move money or
-- items. Any other name switches nothing off.
BBB.ACTION_RELEASE_SWITCH_FAMILIES = {
    "buy", "post", "cancel", "craft", "mail", "vendor_sell", "move", "destroy", "vendor_buy",
}
local RELEASE_SWITCHABLE = membership(BBB.ACTION_RELEASE_SWITCH_FAMILIES)

-- ── The evidence table ────────────────────────────────────────────────────────
--
-- A cell stays false until the family has been seen to work in that client. It switches nothing
-- off: false only reports `unverified_client`. WoW Forever has a column of its own, not Retail's.
local EVIDENCE_WRITE_FAMILIES = {
    "buy", "post", "cancel", "craft", "mail", "vendor", "move", "destroy",
}
local EVIDENCE_FLAVORS = {
    "Vanilla", "TBC", "Mists", "Mainline", "Forever",
}

-- Where a legacy auction call can raise AUCTION_HOUSE_SCRIPT_DEPRECATED. Era cannot load the modern
-- house; on TBC and MoP it differs between builds, so ask `BBB:AuctionGeneration` which one runs.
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

-- `live`: the owner can run this client.
BBB.ACTION_EVIDENCE_KIND = {
    Vanilla = "live", TBC = "live",
    Mists = "live", Mainline = "live", Forever = "live",
}

BBB.ACTION_EVIDENCE_VERDICTS = { "available", "unverified_client", "harness_only" }

-- A build this table does not place gets no column, and never Era's. `wrath` and `cata` ship no
-- manifest, so they are not placed.
local FLAVOR_KEY_BY_VERSION = {
    ["classic-era"] = "Vanilla",
    tbc = "TBC",
    mists = "Mists",
    retail = "Mainline",
    forever = "Forever",
}

-- ── Session state ─────────────────────────────────────────────────────────────
--
-- Never saved: a saved arm would let today's click commit yesterday's numbers.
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

-- A direct call: inside `pcall(entry.commit, prepared)` it would escape the source guard that keeps
-- every other file's commit behind a click.
local function runCommit(entry, prepared)
    return entry.commit(prepared)
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function refuse(code)
    -- Guards a refusal added without its entry in the vocabulary.
    if not ARM_REFUSALS[code] then
        code = "commit_failed"
    end
    return false, code
end

local function callable(value)
    return type(value) == "function"
end

-- Never raises: every path here runs from a click handler that the client does not wrap.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- ── The adapter kit ───────────────────────────────────────────────────────────
local Kit = {}
BBB.ActionKit = Kit

-- nil without a clock: an arm that cannot be timed would never expire.
function Kit.serverNow(addon)
    if not callable(addon.ServerNow) then return nil end
    local ok, value = pcall(addon.ServerNow, addon)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- `policy` is how a client that cannot answer reads. "closed" is in combat: guessing otherwise
-- would run a call the client refuses during a fight. "open" is out of combat, for a check that
-- only words a message while the client protects itself.
function Kit.inCombat(policy)
    local fn = _G.InCombatLockdown
    if not callable(fn) then return policy ~= "open" end
    local ok, value = pcall(fn)
    if not ok then return policy ~= "open" end
    return value and true or false
end

function Kit.field(key, was, now, kind)
    return { key = key, was = was, now = now, kind = kind or "text" }
end

-- A family's `diffFor(reason, fields)` over its own map from refusal to diff reason. `fields` is
-- what the panel lists.
function Kit.diffFor(map)
    return function(reason, fields)
        return { reason = map[reason] or "revalidation_raised", fields = fields or {} }
    end
end

-- nil where it cannot be read, and for a plan that is not active unless `anyStatus` is set.
function Kit.planState(addon, anyStatus)
    if not callable(addon.WorkflowPlanState) then return nil end
    local ok, state = pcall(addon.WorkflowPlanState, addon)
    if not ok or type(state) ~= "table" then return nil end
    if not anyStatus and state.status ~= "active" then return nil end
    return state
end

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

-- The plan's refusal words as a logistics family says them. One that no surface has a sentence for
-- becomes `adapter_unsupported`.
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

-- `BBB:WorkflowActionTask` is the only way to a task's `action` block: what it answers is a fresh
-- copy that has passed every eligibility check. A block routed to another family is refused.
-- Answers the block, nil and its family, or nil and the reason.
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

-- The player's own "skip always" list.
function Kit.locallyIgnored(addon, action)
    if not callable(addon.LogisticsIgnored) then return false end
    local ok, ignored = pcall(addon.LogisticsIgnored, addon, action.itemKey)
    return ok and ignored == true
end

function Kit.receipt(addon, event, details)
    if not callable(addon.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(addon.StoreWorkflowReceipt, addon, event, details)
    return ok and stored == true
end

-- Only for a task of the active plan.
function Kit.blockedReceipt(addon, uid, revision, reasonCode)
    if Kit.planState(addon) == nil or uid == nil then return false end
    if not callable(addon.WorkflowReceiptStamps) then return false end
    local details = addon:WorkflowReceiptStamps(uid, revision)
    if details == nil then return false end
    details.reasonCode = reasonCode
    return Kit.receipt(addon, "task_blocked", details)
end

-- The revision is the plan's own, because the server refuses a row whose revision the plan does not
-- have. nil for a task the plan no longer holds. A nil `taskUid` stamps a row about the whole plan.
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

-- A later login can have another linked account, consent or capture floor, so a pending attempt
-- keeps its own.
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

-- The stamps an attempt froze, or nil when they are not a whole set for this task. An outcome that
-- settles after its list expired or was replaced belongs to the list it was made under.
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

-- `frozen`, the stamps taken at the attempt, wins over what the plan holds now. A `local:` row is
-- not a plan task and writes nothing. For a refusal of one task put no `family` in `extra`: the
-- writer drops repeats by family, so one task's refusal would hide the next one's.
function Kit.taskReceipt(addon, event, taskUid, extra, frozen)
    if not callable(addon.StoreWorkflowReceipt) then return false end
    if type(taskUid) == "string" and taskUid:sub(1, 6) == "local:" then return false end
    local details = frozenStamps(frozen, taskUid) or Kit.planStamps(addon, taskUid)
    if not details then return false end
    for key, value in pairs(extra or {}) do details[key] = value end
    local ok, stored = pcall(addon.StoreWorkflowReceipt, addon, event, details)
    return ok and stored == true
end

-- The refusal events are global and name the addon and function at fault. Only the verdict on our
-- own call counts, or another addon's refusal would put this family on guided manual, in later
-- sessions too.
function Kit.refusalVerdict(addon, token)
    if not callable(addon.WorkflowActionRefusal) then return nil end
    local ok, verdict = pcall(addon.WorkflowActionRefusal, addon, token)
    if not ok or type(verdict) ~= "string" then return nil end
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

function Kit.armCall(addon, taskUid, call)
    if not callable(addon.ArmWorkflowAction) then return nil end
    local ok, token = pcall(addon.ArmWorkflowAction, addon, taskUid, call)
    if not ok then return nil end
    return token
end

-- Moves the family to guided manual in the registry and answers whether that was recorded. Each
-- family keeps its own latch and the rule that lifts it.
function Kit.degrade(addon, family, reason)
    if not callable(addon.DegradeActionMechanism) then return false end
    local ok, recorded = pcall(addon.DegradeActionMechanism, addon, family, reason)
    return ok and recorded == true
end

-- `countField` is the family's own count of what it performed, zero here. `guided`: the family is
-- held on guided manual.
function Kit.commitRefusal(prepared, reason, diff, countField, guided)
    return {
        ok = false,
        taskUid = prepared and prepared.taskUid or nil,
        [countField] = 0,
        refusal = { reason = reason, diff = diff },
        guided = guided or nil,
    }
end

-- Kept in the per-character file. nil when it does not exist and `create` is false.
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

-- Over once the client has reported, or after `bound` seconds, so that a client which never reports
-- does not hold the button. Without a clock it never expires, which cannot arm a button too early.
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

-- nil where it does not resolve; `leaf.source` counts from 0.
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

-- `registered` is the family file's own table of attempts, so a refused registration is not tried
-- again on every ask.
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

--- Raises on a malformed entry. Only a `full` family has a `commit`.
function BBB:RegisterActionAdapter(entry)
    assert(type(entry) == "table", "an adapter is a table of the declared fields")
    local family = entry.family
    assert(type(family) == "string" and FAMILIES[family],
        ("%s is not a declared action family"):format(tostring(family)))
    assert(ADAPTERS[family] == nil,
        ("%s already has an adapter; two for one family is a load-order bug")
            :format(family))
    -- The mode decides whether a commit is legal, so a file that could set it could grant itself
    -- one.
    assert(entry.mode == nil,
        ("%s must not declare a mode; the family table owns it"):format(family))

    local declared = FAMILIES[family]
    assert(MODES[declared.mode],
        ("%s declares the mode %q, which is not one of the three")
            :format(family, tostring(declared.mode)))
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

function BBB:ActionAdapter(family)
    return ADAPTERS[family]
end

--- For a surface that only shows things: registering it says that its file is in this build. It can
--- never act, because ArmAction and CommitAction refuse every family that is not `full`.
--- `opts.enabled` is the surface's own switch, `opts.generation` answers the house generation it
--- uses. Raises like RegisterActionAdapter.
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
        describe = function()
            local generation = "n/a"
            if callable(generationFn) then
                local ok, value = pcall(generationFn)
                if ok and type(value) == "string" then generation = value end
            end
            return { available = true, reason = "ok", generation = generation }
        end,
        dryRun = function() return "no_task" end,
        arm = function() return false end,
    })
end

--- Runs every published `*EnsureAdapter` once, so that a readout describes the families this client
--- has. Answers how many were reached.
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

--- A family that registers at file load publishes no `*EnsureAdapter`, so this answers false for
--- it.
local function familyFileLoaded(self, family)
    local method = BBB.ACTION_ENSURE_METHODS[family]
    return method ~= nil and callable(self[method])
end

-- With a published `*EnsureAdapter` the file is here and has not been asked yet; without one,
-- nothing tells it from an absent file.
local function absentReason(self, family)
    return familyFileLoaded(self, family) and "not_registered" or "not_loaded"
end

--- A fresh array, empty for a note kind or an unknown one.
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

--- The desktop app brings the website's list. Once a list has switched a family off, only a
--- strictly newer accepted one gives it back (`HelperActionFamilyDisabled`). An install without the
--- app is never switched off.
function BBB:ActionFamilyReleaseOff(family)
    return releaseOff(self, family)
end

function BBB:ActionFamiliesReleaseOff()
    local out = {}
    for _, family in ipairs(BBB.ACTION_RELEASE_SWITCH_FAMILIES) do
        if releaseOff(self, family) then out[#out + 1] = family end
    end
    table.sort(out)
    return out
end

--- Said in place of a surface's own switched-off line; nil when the family is not switched off.
--- `standalone` starts it with a capital, for a line of its own.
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

--- The adapter is asked last, so a family that is switched off costs no client read.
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

--- nil where the build cannot be placed.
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

--- Takes the client as an argument, so a caller can ask about one it is not running on. A nil
--- `flavorKey` is a build that cannot be placed.
function BBB:ActionEvidenceVerdict(family, flavorKey, cell)
    local declared = FAMILIES[family]
    local row = declared and declared.evidence and EVIDENCE[declared.evidence]
    -- A family that commits nothing, or a flavor outside the table, needs no evidence.
    if not row then return "available" end
    if flavorKey == nil then return "unverified_client" end
    if row[flavorKey] == nil then return "available" end
    if cell ~= true then return "unverified_client" end
    local kind = BBB.ACTION_EVIDENCE_KIND[flavorKey]
    -- No shipped row is `harness`, but the wire and the website know this verdict.
    if kind == "harness" then return "harness_only" end
    if kind == "live" then return "available" end
    return "unverified_client"
end

function BBB:ActionEvidence(family)
    local declared = FAMILIES[family]
    if not declared then return nil end
    local flavorKey = self:ActionFlavorKey()
    local row = declared.evidence and EVIDENCE[declared.evidence]
    local cell = row and flavorKey and row[flavorKey] or false
    return self:ActionEvidenceVerdict(family, flavorKey, cell)
end

-- ── Mechanism records ─────────────────────────────────────────────────────────
--
-- UI/Confirm.lua reads and writes these records through this file, so the button and the arm agree.
-- The saved file travels between clients, so the key names the flavor. Only an auction-house family
-- adds the house generation: it can change during a session, and any other family would then forget
-- a recorded refusal.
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

-- nil when the saved file cannot be read; `sessionMechanisms` then holds a refusal for this
-- session.
local function mechanismStore(self)
    if not callable(self.GlobalTable) then return nil end
    local ok, store = pcall(self.GlobalTable, self, "actionMechanism")
    if not ok or type(store) ~= "table" then return nil end
    return store
end

-- A read never creates the table: a surface asks at every paint.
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

--- What this client has shown about the family, or nil. Separate from ActionMechanism, because
--- UI/Confirm.lua falls back to a default of its own.
function BBB:StoredActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return nil end
    local key = mechanismKey(self, family)
    local store = storedMechanisms(self)
    local remembered = (store and store[key]) or sessionMechanisms[key]
    -- A stored forward for a family that has none is an old record and counts as none.
    -- UI/Confirm.lua does the same.
    if remembered == "secure-forward" and declared.tryMechanism ~= "secure-forward" then
        return nil
    end
    if MECHANISMS[remembered] then return remembered end
    return nil
end

--- The stored answer, else the declared default; nil for a family that commits nothing.
function BBB:ActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return nil end
    local remembered = self:StoredActionMechanism(family)
    if remembered ~= nil then return remembered end
    return declared.mechanism
end

--- Refuses `player-executes`: falling back must also disarm and say why, which
--- DegradeActionMechanism does.
function BBB:RememberActionMechanism(family, mechanism)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return false end
    if not MECHANISMS[mechanism] or mechanism == "player-executes" then return false end
    rememberMechanism(self, family, mechanism)
    degraded[family] = nil
    return true
end

--- The client refused the call. Guided manual is stored and the arm dropped, so that the next click
--- does not repeat the call. `reason` is the client's own word.
function BBB:DegradeActionMechanism(family, reason)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return false end
    rememberMechanism(self, family, "player-executes")
    degraded[family] = true
    armed[family] = nil
    setState(family, "degraded", reason)
    return true
end

--- The player asked for the button back. The family is probed again, because ArmAction arms only a
--- `probed` one.
function BBB:UpgradeActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.tryMechanism == nil then return false end
    rememberMechanism(self, family, declared.tryMechanism)
    degraded[family] = nil
    -- The kill switch or the open window may have changed since the refusal.
    if ADAPTERS[family] ~= nil then self:DescribeAction(family) end
    return true
end

-- ── The lifecycle ───────────────────────────────────────────────────────────

-- Expiry is decided when the arm is read. The expired record stays, so that a late click hears that
-- the time ran out and not that nothing was armed.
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

--- nil for an undeclared family. Reading it expires a standing arm.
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

--- Never asks the server and never answers a figure. nil for an undeclared family.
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
    -- An answer outside the closed sets reads as `api_absent`, so no free text reaches a record.
    if not ok or type(answer) ~= "table" or not REASONS[answer.reason]
        or (answer.mode ~= nil and answer.mode ~= declared.mode) then
        row.available, row.reason, row.describeFailed = false, "api_absent", true
        setState(family, "disabled", "api_absent")
        return row
    end

    row.available = answer.available == true
    row.reason = answer.reason
    -- Only a known generation, so no free text reaches the verify record.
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

--- Anything outside the closed set, an error included, becomes `unknown`.
function BBB:DryRunAction(family, task)
    if not FAMILIES[family] then return nil end
    if not self:ActionFamilyEnabled(family) then return "unknown" end
    local entry = ADAPTERS[family]
    if entry == nil then return "unknown" end
    local ok, code = guarded(entry.dryRun, task)
    if not ok or not DRY_RUN_CODES[code] then return "unknown" end
    return code
end

--- Call it inside the click that will commit. Answers the one-shot token CommitAction needs, or
--- false and a code from the closed refusal set.
function BBB:ArmAction(family, prepared)
    local declared = FAMILIES[family]
    if not declared then return refuse("not_probed") end
    if not self:ActionFamilyEnabled(family) then return refuse("kill_switch_off") end
    local entry = ADAPTERS[family]
    if entry == nil then return refuse("not_probed") end
    if declared.mode ~= "full" then return refuse("not_probed") end

    local state = self:ActionState(family)

    -- The player makes this call in Blizzard's UI, so there is nothing to arm. Checked before the
    -- level, so that the stored fact gives one answer in the session of the refusal and after a
    -- /reload.
    if self:ActionMechanism(family) == "player-executes"
        and (state.level == "probed" or state.level == "degraded") then
        return refuse("player_executes")
    end
    if state.level ~= "probed" then return refuse("not_probed") end
    if Kit.inCombat("closed") then return refuse("in_combat") end

    local now = Kit.serverNow(self)
    if now == nil then return refuse("no_clock") end

    -- A false or nil verdict gives no token. The adapter's second answer is dropped, so that every
    -- refusal stays one a surface can put in words.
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

--- Call it only from a real OnClick. It consumes the arm, so one confirmation performs one action.
--- Answers true and the adapter's result, or false and the refusal code.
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

    -- Consumed before the call: a commit that raised half way would otherwise leave the arm
    -- standing, and the next click would run it again.
    armed[family] = nil
    setState(family, "probed", "ok")

    local entry = ADAPTERS[family]
    if entry == nil then return refuse("not_probed") end
    local ok, result = pcall(runCommit, entry, arm.prepared)
    if not ok then return refuse("commit_failed") end
    return true, result
end

-- ── Words for the closed reason set ───────────────────────────────────────────
--
-- Functions, because the locale file loads after this one.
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
    -- Every manifest loads every family's file, so this must not say that the game version lacks
    -- the action.
    not_loaded = function()
        return label("ACTION_REASON_NOT_LOADED",
            "the addon has not loaded this action")
    end,
    not_registered = function()
        return label("ACTION_REASON_NOT_REGISTERED",
            "open this action's section to set it up")
    end,
    -- The one arm refusal that lasts, so it has a reason sentence too (`AHPostRowText` uses it).
    player_executes = function()
        return label("ACTION_REASON_PLAYER_EXECUTES",
            "the game does not let addons do this; do it yourself and this list updates")
    end,
}

--- nil outside the closed set; never show the raw code.
function BBB:ActionReasonText(reason)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

-- ── Words for the closed arm-refusal set ──────────────────────────────────────
--
-- Each sentence says what to do next.
local REFUSAL_TEXT = {
    -- Consumed, dropped by a refusal, or never made. The button runs the whole check again.
    not_armed = function()
        return label("ACTION_ARM_REFUSAL_NOT_ARMED",
            "nothing is set up to confirm; press the button again to start this action.")
    end,
    -- One arm per family: another row was armed after this one.
    arm_superseded = function()
        return label("ACTION_ARM_REFUSAL_ARM_SUPERSEDED",
            "another action was set up after this one; press this row's button again.")
    end,
    arm_expired = function()
        return label("ACTION_ARM_REFUSAL_ARM_EXPIRED",
            "this confirmation ran out of time; press the button again to re-check the numbers.")
    end,
    -- The client refuses attribute writes in combat.
    in_combat = function()
        return label("ACTION_ARM_REFUSAL_IN_COMBAT",
            "you are in combat; leave the fight and press the button again.")
    end,
    -- The clock answers within seconds of a login.
    no_clock = function()
        return label("ACTION_ARM_REFUSAL_NO_CLOCK",
            "the game has not given a time yet; wait a moment, then press the button again.")
    end,
    kill_switch_off = function()
        return label("ACTION_ARM_REFUSAL_KILL_SWITCH_OFF",
            "this action is switched off; /bbb verify lists what is switched on.")
    end,
    -- An adapter that never loaded, a probe not yet run, or a call the client refused earlier.
    not_probed = function()
        return label("ACTION_ARM_REFUSAL_NOT_PROBED",
            "this action is not ready here; open the"
            .. " window again, and /bbb verify says why.")
    end,
    player_executes = REASON_TEXT.player_executes,
    -- Nothing was spent, so a second press is safe.
    arm_failed = function()
        return label("ACTION_ARM_REFUSAL_ARM_FAILED",
            "this action could not be set up; press the button"
            .. " again, and /bbb verify if it keeps failing.")
    end,
    -- The call was made and raised, so it may have acted. Never invite a second press here: it
    -- could buy twice.
    commit_failed = function()
        return label("ACTION_ARM_REFUSAL_COMMIT_FAILED",
            "the game did not answer that action; check whether"
            .. " it went through before pressing again.")
    end,
}

--- Always answers words, unlike ActionReasonText: the click has already failed, so an unknown code
--- gets the general sentence.
function BBB:ActionArmRefusalText(code)
    local entry = type(code) == "string" and REFUSAL_TEXT[code] or nil
    if not entry then
        return label("ACTION_ARM_REFUSAL_UNKNOWN",
            "that action did not happen; press the button again to try it.")
    end
    return entry()
end
