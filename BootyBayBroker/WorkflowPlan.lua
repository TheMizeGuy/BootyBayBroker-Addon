-- WorkflowPlan.lua — the WORKFLOW_PLAN family: the website-authored task plan's ingest
-- (admission, sequence floor, identity), its read surface behind its own choke
-- (currentWorkflowPlan), the action eligibility choke and its deep validator, scope
-- matching, and the four rules around a guided action.
-- Invariants: the plan state and the action side table are file-locals no other shipped
-- file names; every read re-checks expiresAt at read time through currentWorkflowPlan;
-- nothing here reads a price.

local ADDON_NAME, BBB = ...

-- The one table Bridge.lua shares with this file, taken off BBB at load so no other addon
-- finds it: Bridge's three validators in, the ingest and withdrawal its live receive
-- calls out (below ResolveWorkflowPlans).
local planBridge = BBB._planBridge
BBB._planBridge = nil
local appInfoStore = planBridge.appInfoStore
local validExpiry = planBridge.validExpiry
local validSafeInteger = planBridge.validSafeInteger
-- The longest a plan's own stamps may span, generation to expiry: the price window's
-- ceiling, which covers the longest life the website gives a plan and an hour more.
local MAX_PLAN_LEAD_SECONDS = planBridge.MAX_STAMP_LEAD_SECONDS
-- And how far ahead of the clock a plan's generation instant may sit and still be read
-- or order plans: the website's clock is not the realm's.
local MAX_PLAN_STAMP_LEAD_SECONDS = planBridge.MAX_DELIVERY_LEAD_SECONDS

-- ── WORKFLOW_PLAN — the website-authored task plan ───────────────────────────
-- The helper renders one account-scoped `BBB:LoadData("WORKFLOW_PLAN", "plan", …)`
-- line; this section validates it fail-closed at every step, keeps it behind its own
-- monotonic sequence floor and renders it behind its own read-time expiry choke
-- (currentWorkflowPlan). Sibling machinery to the price family, not shared: a plan is
-- account-scoped, sequence- and expiry-shaped, delivered on every flavor, and never
-- consults HasPricePool, IN_GAME_PRICE_DELIVERY_ENABLED or currentBucket. A plan is
-- bounded, versioned, expiring DATA, decoded in the same sandbox as every chunk; no
-- accessor hands back anything executable.

-- The schema versions this build can display, as a map so a chunk naming 4 fails the
-- lookup; a chunk outside it is refused whole (`schema_unsupported`). Schema 3 adds
-- the `logistics` block, the per-task v3 fields, the `limits` echoes and the `action`
-- block.
local SUPPORTED_WORKFLOW_PLAN_SCHEMA_VERSIONS = { [1] = true, [2] = true, [3] = true }

-- The twelve task kinds this build can display, by name. An unknown kind skips that
-- row and is counted, never a crash or partial execution; `/bbb tasks` reports it.
local SUPPORTED_WORKFLOW_TASK_KINDS = {
    acknowledge = true, manual_note = true, restock_note = true,
    buy = true, post = true, cancel_scan = true, craft = true, gather = true,
    mail = true, vendor = true, move = true, destroy = true,
}

-- The nine kinds an `action` block is REQUIRED for; the other three forbid one. A row
-- on the wrong side is a compile bug or a hand edit, and is skipped.
local WORKFLOW_ACTION_KINDS = {
    buy = true, post = true, cancel_scan = true, craft = true, gather = true,
    mail = true, vendor = true, move = true, destroy = true,
}

-- Structural ceiling on tasks, over and above the plan's OWN declared
-- `maxTasksPerPlan` (also enforced): a hand-edited limits block must not
-- authorize an unbounded loop. Mirrors the helper renderer's MAX_WORKFLOW_TASKS.
local MAX_WORKFLOW_TASKS = 2000

-- Per-field byte bounds, mirroring the helper renderer's admission rules (savedvars.rs)
-- with UTF-8 slack where the renderer counts UTF-16 units (title/body/scopeValue
-- 120/500/128 units; at most three bytes per unit). `deviceRef` and identifiers are
-- ASCII and mirror exactly. A field past its bound skips that row.
local MAX_WORKFLOW_DEVICE_REF_BYTES = 64
local WORKFLOW_TASK_UID_LENGTH = 26
local MAX_WORKFLOW_IDENT_BYTES = 32
local MAX_WORKFLOW_TITLE_BYTES = 480
local MAX_WORKFLOW_BODY_BYTES = 2000
local MAX_WORKFLOW_SCOPE_VALUE_BYTES = 384
-- The two identity strings stay in the wire's UTF-16 units (byte slack would admit what
-- the helper refused): a bare character name (64) and a RegionCharacterKey (128).
local MAX_WORKFLOW_CHARACTER_UNITS = 64
local MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS = 128

-- THE CHUNK LENGTH GUARD. The plan decodes eagerly at load, so the raw chunk is checked
-- against `#chunk` BEFORE the sandboxed compile: over it, the chunk is refused whole as
-- `plan_rejected(truncated)` with nothing compiled. Mirrors the renderer's
-- MAX_WORKFLOW_PLAN_CHUNK_BYTES_V3 (savedvars.rs: 2 MiB plus a 256-byte envelope), in
-- bytes like `#`.
local MAX_WORKFLOW_PLAN_CHUNK_CHARS = 2097408

-- Structural ceilings on the v3 `action` surface, beside the plan's own echoed
-- `limits` (both apply, the lower wins), so a hand-edited chunk cannot authorize an
-- unbounded number of action blocks or nested elements.
local MAX_WORKFLOW_ACTION_TASKS = 200
-- The plan-wide sum of nested ACTION-array elements (the logistics block has its own
-- ceilings). Several times the server's bill at defaults; over it the plan is refused
-- WHOLE, never trimmed.
local MAX_WORKFLOW_ACTION_ENTRIES = 8000

-- Per-kind array ceilings, which double as the closed set of array names a kind may
-- carry: an array the renderer never writes is refused rather than walked. `srcs` (the
-- legend) is validated ahead of the walk and is absent here so it counts once.
local WORKFLOW_ACTION_ARRAYS = {
    buy         = { bonusIds = 8 },
    post        = { bonusIds = 8 },
    cancel_scan = { items = 200 },
    craft       = { reagents = 12, blockedByTaskUid = 4 },
    gather      = { sources = 6, bonusIds = 8 },
    mail        = { items = 12 },
    vendor      = { bonusIds = 8 },
    move        = { bonusIds = 8 },
    destroy     = { expectedOutputs = 6, bonusIds = 8 },
}

-- The per-task source legend (spec §5.4): at most six entries, index 0 reserved
-- for `literal`. Every money leaf's `source` is an index INTO it, so the legend
-- is what makes attribution checkable at all.
local MAX_WORKFLOW_LEGEND_ENTRIES = 6
local MAX_WORKFLOW_LEGEND_NAME_BYTES = 128
-- The highest legend index a money leaf may name, structurally. The RESOLVING
-- bound is the task's own legend length, which is stricter whenever the compiler
-- emitted fewer than six entries.
local MAX_WORKFLOW_MONEY_SOURCE = MAX_WORKFLOW_LEGEND_ENTRIES - 1

-- A closed server vocabulary rendered as data, bounded and charset-checked rather than
-- enumerated (the renderer's `workflow_vocab_ok`): it grows without this file, and
-- refusing a future member would strand the lane instead of a row.
local MAX_WORKFLOW_VOCAB_BYTES = 128

-- How deep the accept-time walk descends in one `action` block: the deepest legal
-- shape is four (`action -> items[] -> item -> min`), so six is slack and a hard stop.
local MAX_WORKFLOW_ACTION_DEPTH = 6

-- How deep the LOGISTICS copy descends: seven, one below the action walk's bound and
-- separate from it. The deepest legal shape is a move's own refusal, `logistics ->
-- sections -> section -> moves -> move -> blocked -> missing` (missing is a list), and
-- raising the shared action bound instead would loosen the accept-time walk.
local MAX_WORKFLOW_LOGISTICS_DEPTH = 7

-- The `logistics` block's own ceilings, mirroring the renderer (savedvars.rs
-- MAX_WORKFLOW_LOGISTICS_SECTIONS / _COVERAGE_ENTRIES / _MOVES). The optional
-- `blocked[]` beside `moves[]` gets its own budget of the same size, so a section whose
-- moves fill the ceiling can still say what it could not compose.
local MAX_WORKFLOW_LOGISTICS_SECTIONS = 64
local MAX_WORKFLOW_COVERAGE_ENTRIES = 32
local MAX_WORKFLOW_MOVES = 2000

-- The v3 `limits` echoes: account-set ceilings the addon bounds a chunk against rather
-- than a hardcoded twin. `maxCompiledEntries` is echoed though compiled entries are
-- never rendered, so a surface can say why a figure is not one it holds.
local WORKFLOW_V3_LIMIT_ECHOES = {
    "maxActionTasks", "maxCancelScanItems", "maxCancelScanTasks",
    "maxCompiledEntries", "maxLocationItemsPerBlock", "maxMoves",
    "maxTargetedSearchesPerVisit", "maxTaskMoneyCopper",
}

-- Plan state, FILE-LOCAL like priceIndex: a public field would hand the plan to any
-- addon without passing the read-time choke. No other shipped file may name these
-- (test_workflow_plan's token scan).
--   pendingWorkflowPlans — chunks decoded before AceDB opens SavedVariables, resolved
--                          by ResolveWorkflowPlans after the APP_INFO queue.
--   acceptedWorkflowPlan — the last chunk that passed every step; its `expiresAt` is
--                          enforced at READ time, like a price bucket's.
--   workflowPlanFault    — why the last chunk since that acceptance was refused, as
--                          { reason, sequence? } from the closed plan_rejected
--                          vocabulary (`expired` is a read-time status, never a
--                          refusal). A refusal never clobbers the accepted plan.
local pendingWorkflowPlans = nil
local acceptedWorkflowPlan = nil
local workflowPlanFault = nil

-- The admitted `action` blocks by taskUid, a SIDE TABLE rather than a field on the
-- records WorkflowTasks() hands out: the action block is the only part of the wire
-- that carries money, so the eligibility choke (WorkflowActionTask) is the only route
-- to one by construction. Rebuilt on every acceptance, so a vanished task leaves no
-- numbers reachable under its uid.
local workflowActionBlocks = {}

-- The eligibility choke's deep-validation verdicts per taskUid, rebuilt with the side
-- table on every acceptance so a verdict never outlives its plan. The block handed out
-- is copied fresh per call.
local workflowActionVerdicts = {}

-- The decoded chunk the resident plan was accepted from, kept for the unchanged-plan
-- check (workflowPlanUnchanged) and nothing else. The action blocks and the logistics
-- block are its own tables already, so it holds little beyond them.
local acceptedWorkflowPayload = nil

-- The one place the resident plan changes: an acceptance installs a plan and its action
-- blocks, a withdrawal installs none. The verdicts are rebuilt, never merged: a verdict
-- belongs to the plan it was reached on.
local function installWorkflowPlan(plan, actionBlocks, payload)
    acceptedWorkflowPlan = plan
    acceptedWorkflowPayload = payload
    workflowActionBlocks = actionBlocks
    workflowActionVerdicts = {}
end

-- The one acceptance seam: a single callback (WorkflowReceipts.lua installs it)
-- invoked at the one point a chunk is accepted and handed nothing; the collector reads
-- WorkflowPlanState. One slot, last registration wins. File-local, so the setter is
-- the only path.
local workflowPlanAcceptObserver = nil

-- Register (or, with a non-function, clear) the acceptance observer. It fires on every
-- acceptance, the equal-sequence re-render included, and on every delivery of the plan
-- in force (workflowPlanUnchanged); never on a refusal.
function BBB:SetWorkflowPlanAcceptObserver(fn)
    workflowPlanAcceptObserver = type(fn) == "function" and fn or nil
end

-- ── The plan's semantic identity (the equal-sequence valve) ──────────────────
-- The floor accepts an equal sequence only for the SAME plan (a helper re-rendering an
-- unchanged plan) and refuses different content as `sequence_regression`. Persisting
-- the plan verbatim would spend the SavedVariables budget, so a compact identity is
-- stored: a canonical, type-tagged, sorted-key serialization folded through two
-- polynomial hashes plus its length. That guards accidents, not a crafted collision,
-- which needs no defence: the chunk's writer already runs addon Lua. The rule prefix
-- changes whenever serialization does, so identities from two rules never compare
-- equal (fail closed); "v2" reaches into `action` blocks and the `logistics` section.
local WORKFLOW_IDENTITY_RULE = "v2"

-- One number, deterministically. Never tostring (%.14g corrupts 48-bit generations) and
-- never `%d` for the current rule (PUC 5.1 casts through a C long, 32 bits on Windows,
-- so values from 2^31 up collided): integral values use `%.0f`, zero is spelled by
-- hand, and NaN, infinities and fractions get fixed spellings. `legacy` reproduces the
-- older `%d` spelling for the one re-key the floor step performs.
local function canonicalNumber(v, legacy)
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == math.floor(v) and v > -2 ^ 53 and v < 2 ^ 53 then
        if legacy then
            -- The older spelling cast through the client's 32-bit integer: past its range
            -- the client's x86 cast answers the indefinite value, spelled here so the
            -- identity is the same on every host that computes it.
            if v >= 2 ^ 31 or v < -2 ^ 31 then return "-2147483648" end
            return ("%d"):format(v)
        end
        if v == 0 then return "0" end
        return ("%.0f"):format(v)
    end
    return ("%.17g"):format(v)
end

-- Serialize `value` into `parts`, deterministically: keys sorted (numbers then
-- strings), strings length-prefixed so no delimiter can be injected, scalars
-- type-tagged. Past depth 8 a fixed token stands in; non-string/number keys fold to one
-- token.
local function canonicalInto(parts, value, depth, legacy)
    local kind = type(value)
    if kind == "table" then
        if depth >= 8 then
            parts[#parts + 1] = "!deep;"
            return
        end
        local numberKeys, stringKeys, exotic = {}, {}, 0
        for key in pairs(value) do
            local keyKind = type(key)
            if keyKind == "number" then
                numberKeys[#numberKeys + 1] = key
            elseif keyKind == "string" then
                stringKeys[#stringKeys + 1] = key
            else
                exotic = exotic + 1
            end
        end
        table.sort(numberKeys)
        table.sort(stringKeys)
        parts[#parts + 1] = "t{"
        for _, key in ipairs(numberKeys) do
            parts[#parts + 1] = "[" .. canonicalNumber(key, legacy) .. "]="
            canonicalInto(parts, value[key], depth + 1, legacy)
        end
        for _, key in ipairs(stringKeys) do
            parts[#parts + 1] = "[" .. #key .. ":" .. key .. "]="
            canonicalInto(parts, value[key], depth + 1, legacy)
        end
        if exotic > 0 then parts[#parts + 1] = "!key;" end
        parts[#parts + 1] = "}"
    elseif kind == "string" then
        parts[#parts + 1] = "s" .. #value .. ":" .. value .. ";"
    elseif kind == "number" then
        parts[#parts + 1] = "n" .. canonicalNumber(value, legacy) .. ";"
    elseif kind == "boolean" then
        parts[#parts + 1] = value and "b1;" or "b0;"
    else
        parts[#parts + 1] = "!" .. kind .. ";"
    end
end

-- The identity string persisted beside the floor, plus the bytes it serialized. Both
-- hash states stay under 2^31, so every intermediate is exact in a double. THE VALUE
-- MUST NEVER MOVE for a given payload and rule: every login re-renders the resident
-- plan at the floor's sequence and compares, so a changed answer would drop the plan
-- (test_workflow_plan pins a literal). Bytes are read eight at a time, which changes
-- the cost and not the answer.
local function workflowPlanIdentity(payload, legacy)
    local parts = {}
    canonicalInto(parts, payload, 0, legacy)
    local text = table.concat(parts)
    local byte = string.byte
    local h1, h2 = 0, 0
    local length = #text
    local i = 1
    while i + 7 <= length do
        local a, b, c, d, e, f, g, h = byte(text, i, i + 7)
        h1 = (h1 * 31 + a) % 2147483647; h2 = (h2 * 131 + a) % 2147483629
        h1 = (h1 * 31 + b) % 2147483647; h2 = (h2 * 131 + b) % 2147483629
        h1 = (h1 * 31 + c) % 2147483647; h2 = (h2 * 131 + c) % 2147483629
        h1 = (h1 * 31 + d) % 2147483647; h2 = (h2 * 131 + d) % 2147483629
        h1 = (h1 * 31 + e) % 2147483647; h2 = (h2 * 131 + e) % 2147483629
        h1 = (h1 * 31 + f) % 2147483647; h2 = (h2 * 131 + f) % 2147483629
        h1 = (h1 * 31 + g) % 2147483647; h2 = (h2 * 131 + g) % 2147483629
        h1 = (h1 * 31 + h) % 2147483647; h2 = (h2 * 131 + h) % 2147483629
        i = i + 8
    end
    while i <= length do
        local value = byte(text, i)
        h1 = (h1 * 31 + value) % 2147483647
        h2 = (h2 * 131 + value) % 2147483629
        i = i + 1
    end
    return ("%s:%d:%d:%d"):format(WORKFLOW_IDENTITY_RULE, length, h1, h2), length
end

-- Whether two decoded chunks hold the same values, key for key, building nothing.
-- Past depth 16 the answer is "different", which costs only the full acceptance.
local function sameWorkflowValue(a, b, depth)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" or depth > 16 then return false end
    local count = 0
    for key, value in pairs(a) do
        if not sameWorkflowValue(value, b[key], depth + 1) then return false end
        count = count + 1
    end
    for _ in pairs(b) do
        count = count - 1
        if count < 0 then return false end
    end
    return count == 0
end

-- THE UNCHANGED PLAN. The desktop app renders the same list into AppData.lua and every
-- live slot until it changes, and re-accepting it would hash and validate the whole of
-- it again (and re-run the plan queue and the Tasks repaint). A chunk equal to the one
-- the resident plan was accepted from, under the same floor and generation, changes
-- nothing, so it is neither accepted nor refused. A standing fault takes the full path,
-- whose acceptance clears it.
local function workflowPlanUnchanged(g, payload, sequence, deviceRef, generation)
    local plan = acceptedWorkflowPlan
    if sequence == nil or plan == nil or acceptedWorkflowPayload == nil
        or workflowPlanFault ~= nil then
        return false
    end
    if plan.planSequence ~= sequence or plan.deviceRef ~= deviceRef
        or plan.accountGeneration ~= generation
        or g.workflowPlanSequenceFloor ~= sequence
        or g.workflowPlanFloorDeviceRef ~= deviceRef
        or g.workflowPlanFloorGeneration ~= generation
        or g.workflowPlanSemanticTuple ~= plan.floorIdentity then
        return false
    end
    return sameWorkflowValue(payload, acceptedWorkflowPayload, 0)
end

-- ── Per-task validation (fail closed per ROW, never per plan) ────────────────

-- A bare-identifier vocabulary value (`kind`, `scopeKind`): ASCII alphanumerics and
-- underscore, the helper's workflow_ident_ok rule.
local function workflowIdentOk(value)
    return type(value) == "string" and #value > 0 and #value <= MAX_WORKFLOW_IDENT_BYTES
        and value:find("^[%w_]+$") ~= nil
end

-- A non-negative safe integer — the priority/displayOrder/limit shape.
-- validSafeInteger (top of file) is its strictly-positive sibling.
local function workflowCount(v)
    return type(v) == "number" and v >= 0 and v < 2 ^ 53 and v == math.floor(v)
end

-- A bounded, non-empty disk-borne string.
local function workflowTextOk(value, maxBytes)
    return type(value) == "string" and #value > 0 and #value <= maxBytes
end

-- The workflow wire measures character fields in UTF-16 code units, and WoW's Lua has
-- no portable UTF-8 decoder, so this validates the bytes while counting (one unit up
-- to U+FFFF, two above), rejecting NUL and malformed, overlong, surrogate and
-- out-of-range sequences as the helper's Rust `&str` admission does.
local function workflowUtf8Continuation(value, index)
    local byte = value:byte(index)
    return byte ~= nil and byte >= 128 and byte <= 191
end

local function workflowUtf16TextOk(value, maxUnits)
    if type(value) ~= "string" or #value == 0 then return false end
    local units, index, length = 0, 1, #value
    while index <= length do
        local lead = value:byte(index)
        if lead >= 1 and lead <= 127 then
            units = units + 1
            index = index + 1
        elseif lead >= 194 and lead <= 223 then
            if not workflowUtf8Continuation(value, index + 1) then return false end
            units = units + 1
            index = index + 2
        elseif lead == 224 then
            local second = value:byte(index + 1)
            if not (second and second >= 160 and second <= 191
                    and workflowUtf8Continuation(value, index + 2)) then
                return false
            end
            units = units + 1
            index = index + 3
        elseif (lead >= 225 and lead <= 236) or (lead >= 238 and lead <= 239) then
            if not (workflowUtf8Continuation(value, index + 1)
                    and workflowUtf8Continuation(value, index + 2)) then
                return false
            end
            units = units + 1
            index = index + 3
        elseif lead == 237 then
            local second = value:byte(index + 1)
            if not (second and second >= 128 and second <= 159
                    and workflowUtf8Continuation(value, index + 2)) then
                return false
            end
            units = units + 1
            index = index + 3
        elseif lead == 240 then
            local second = value:byte(index + 1)
            if not (second and second >= 144 and second <= 191
                    and workflowUtf8Continuation(value, index + 2)
                    and workflowUtf8Continuation(value, index + 3)) then
                return false
            end
            units = units + 2
            index = index + 4
        elseif lead >= 241 and lead <= 243 then
            if not (workflowUtf8Continuation(value, index + 1)
                    and workflowUtf8Continuation(value, index + 2)
                    and workflowUtf8Continuation(value, index + 3)) then
                return false
            end
            units = units + 2
            index = index + 4
        elseif lead == 244 then
            local second = value:byte(index + 1)
            if not (second and second >= 128 and second <= 143
                    and workflowUtf8Continuation(value, index + 2)
                    and workflowUtf8Continuation(value, index + 3)) then
                return false
            end
            units = units + 2
            index = index + 4
        else
            return false
        end
        if units > maxUnits then return false end
    end
    return true
end

-- ── The accept-time `action` admission ──────────────────────────────────────
-- ACCEPT SHALLOW, VALIDATE DEEP ON REACH. At accept time only the envelope: the kind is
-- known and matches its task, arrays are dense and within their kind's ceiling, the
-- plan-wide entry budget holds, and every money leaf resolves to a legend entry. The
-- per-field work runs on first reach through the eligibility choke and is memoized.
-- The plan decodes eagerly at login (PUC 5.1 included), so accept-time work stays
-- O(tasks + entries), measured in interpreter-independent counts on `cost`:
--   nodes    — tables the walk enters;
--   fields   — value contracts checked (a check that can fail with a reason);
--   entries  — nested action-array elements, against MAX_WORKFLOW_ACTION_ENTRIES;
--   overflow — the entry budget was exceeded, which refuses the WHOLE plan.

-- One money leaf: `{copper, source}` attributed to a legend index, or `{reason}`.
-- `source` must resolve to an entry of THIS task's legend, or the task is blocked
-- whole: a figure with no source has no age and must never reach a frame. Sign is the
-- field's business (margins are negative); this bounds the magnitude to the exact
-- range.
local function admitWorkflowMoney(leaf, legendCount, cost)
    cost.nodes = cost.nodes + 1
    cost.fields = cost.fields + 1
    local keys = 0
    for _ in pairs(leaf) do keys = keys + 1 end
    local copper = leaf.copper
    if copper ~= nil then
        if keys ~= 2 then return false end
        if type(copper) ~= "number" or copper ~= math.floor(copper)
            or copper <= -2 ^ 53 or copper >= 2 ^ 53 then
            return false
        end
        local source = leaf.source
        return type(source) == "number" and source == math.floor(source)
            and source >= 0 and source <= MAX_WORKFLOW_MONEY_SOURCE
            and source < legendCount
    end
    return keys == 1 and workflowTextOk(leaf.reason, MAX_WORKFLOW_VOCAB_BYTES)
end

-- A money leaf rather than an ordinary object: the only shape in an `action` carrying
-- `copper` or `reason`.
local function looksLikeWorkflowMoney(value)
    return value.copper ~= nil or value.reason ~= nil
end

local admitWorkflowActionTable

-- One nested array: dense, within its kind's mirror, and billed to the
-- plan-wide entry budget.
local function admitWorkflowActionArray(node, cap, mirrors, legendCount, cost, depth)
    cost.nodes = cost.nodes + 1
    cost.fields = cost.fields + 1
    local declared = 0
    for key in pairs(node) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        declared = declared + 1
    end
    if declared > cap then return false end
    for index = 1, declared do
        local value = node[index]
        -- A hole is structural damage: ipairs would drop every later element.
        if value == nil then return false end
        cost.entries = cost.entries + 1
        if cost.entries > MAX_WORKFLOW_ACTION_ENTRIES then
            cost.overflow = true
            return false
        end
        if type(value) == "table" then
            if looksLikeWorkflowMoney(value) then
                if not admitWorkflowMoney(value, legendCount, cost) then return false end
            elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, depth + 1) then
                return false
            end
        end
    end
    return true
end

-- One object inside an `action` (`recipe`, `rule`, `variant`, `blocked`, an
-- array element). Keyed by name throughout: a table-valued key whose name is one
-- of the kind's mirrors is an array, a table carrying `copper`/`reason` is a
-- money leaf, and anything else is another object.
function admitWorkflowActionTable(node, mirrors, legendCount, cost, depth)
    if depth > MAX_WORKFLOW_ACTION_DEPTH then return false end
    cost.nodes = cost.nodes + 1
    for key, value in pairs(node) do
        -- An action object is keyed by NAME. A numeric key here is an array
        -- where the wire has an object, which the renderer cannot write.
        if not workflowIdentOk(key) then return false end
        if type(value) == "table" then
            local cap = mirrors[key]
            if cap then
                if not admitWorkflowActionArray(value, cap, mirrors, legendCount, cost, depth) then
                    return false
                end
            elseif looksLikeWorkflowMoney(value) then
                if not admitWorkflowMoney(value, legendCount, cost) then return false end
            elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, depth + 1) then
                return false
            end
        end
    end
    return true
end

-- The per-task source legend, validated before the walk that resolves against it.
-- Answers the entry count, or nil. An entry with an empty name or unreadable `asOf` is
-- refused rather than dropped: a figure's contract is number, source and age together.
local function workflowLegendCount(srcs, cost)
    if srcs == nil then return 0 end
    if type(srcs) ~= "table" then return nil end
    cost.nodes = cost.nodes + 1
    local declared = 0
    for key in pairs(srcs) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
        declared = declared + 1
    end
    if declared > MAX_WORKFLOW_LEGEND_ENTRIES then return nil end
    for index = 1, declared do
        local entry = srcs[index]
        if type(entry) ~= "table" then return nil end
        cost.nodes = cost.nodes + 1
        cost.fields = cost.fields + 1
        cost.entries = cost.entries + 1
        if cost.entries > MAX_WORKFLOW_ACTION_ENTRIES then
            cost.overflow = true
            return nil
        end
        if not workflowTextOk(entry.name, MAX_WORKFLOW_LEGEND_NAME_BYTES) then return nil end
        -- Epoch seconds here (savedvars.rs converts the wire's ISO-8601), held to the
        -- plan family's validExpiry.
        if not validExpiry(entry.asOf) then return nil end
    end
    return declared
end

-- Admit one task's `action` block, or nil for a block this build will not carry.
-- Returns the RAW block: the side table holds what the sandbox decoded, the
-- eligibility choke hands out a fresh copy, and nothing in between aliases it
-- into a record a caller can reach.
local function admitWorkflowAction(kind, raw, cost)
    if type(raw) ~= "table" then return nil end
    local mirrors = WORKFLOW_ACTION_ARRAYS[kind]
    if not mirrors then return nil end
    cost.nodes = cost.nodes + 1
    -- The block's own kind must agree with its task's: two halves describing different
    -- actions are refused, not guessed.
    cost.fields = cost.fields + 1
    if raw.kind ~= kind then return nil end
    local legendCount = workflowLegendCount(raw.srcs, cost)
    if legendCount == nil then return nil end
    for key, value in pairs(raw) do
        if not workflowIdentOk(key) then return nil end
        if key ~= "srcs" and key ~= "kind" then
            if type(value) == "table" then
                local cap = mirrors[key]
                if cap then
                    if not admitWorkflowActionArray(value, cap, mirrors, legendCount, cost, 1) then
                        return nil
                    end
                elseif looksLikeWorkflowMoney(value) then
                    if not admitWorkflowMoney(value, legendCount, cost) then return nil end
                elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, 1) then
                    return nil
                end
            end
        end
    end
    return raw
end

-- ── The `logistics` block ───────────────────────────────────────────────────
-- ENVELOPE ONLY at accept, like the action blocks (2,000 moves and 64 sections are too
-- much to validate on the login path): dense arrays of tables, each within its own
-- ceiling and the plan's echoed one (lower wins); the optional `blocked[]` beside
-- `moves[]` has its own budget of the same size.
local function admitWorkflowLogisticsArray(node, cap, cost)
    if type(node) ~= "table" then return nil end
    cost.nodes = cost.nodes + 1
    cost.fields = cost.fields + 1
    local declared = 0
    for key in pairs(node) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
        declared = declared + 1
    end
    if declared > cap then return nil end
    for index = 1, declared do
        if type(node[index]) ~= "table" then return nil end
    end
    return declared
end

local function admitWorkflowLogistics(raw, moveCap, cost)
    if type(raw) ~= "table" then return false end
    cost.nodes = cost.nodes + 1
    for key in pairs(raw) do
        if key ~= "sections" then return false end
    end
    local sections = raw.sections
    if type(sections) ~= "table" then return false end
    cost.nodes = cost.nodes + 1
    local declared = 0
    for key in pairs(sections) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        declared = declared + 1
    end
    if declared > MAX_WORKFLOW_LOGISTICS_SECTIONS then return false end
    local moves, blocked = 0, 0
    for index = 1, declared do
        local section = sections[index]
        if type(section) ~= "table" then return false end
        cost.nodes = cost.nodes + 1
        cost.fields = cost.fields + 1
        local coverage = admitWorkflowLogisticsArray(section.coverage, MAX_WORKFLOW_COVERAGE_ENTRIES, cost)
        if coverage == nil then return false end
        local sectionMoves = admitWorkflowLogisticsArray(section.moves, moveCap, cost)
        if sectionMoves == nil then return false end
        moves = moves + sectionMoves
        if section.blocked ~= nil then
            local sectionBlocked = admitWorkflowLogisticsArray(section.blocked, moveCap, cost)
            if sectionBlocked == nil then return false end
            blocked = blocked + sectionBlocked
        end
        if moves > moveCap or blocked > moveCap then return false end
    end
    return true, declared, moves, blocked
end

-- Validate one raw task row into a fresh record (a copy: the sandboxed payload is about
-- to be released), or nil for a row the renderer could not have written.
-- `schemaVersion` decides the v3 keys (`assignedCharacter`, `validUntil`, `progress`,
-- `action`): present only at 3, as the renderer's `workflow_task_in_contract` states.
local function workflowTaskRecord(raw, schemaVersion)
    if type(raw) ~= "table" then return nil end
    local uid = raw.taskUid
    if type(uid) ~= "string" or #uid ~= WORKFLOW_TASK_UID_LENGTH
        or not uid:find("^%w+$") then
        return nil
    end
    if not workflowIdentOk(raw.kind) then return nil end
    if not workflowIdentOk(raw.scopeKind) then return nil end
    if type(raw.title) ~= "string" or #raw.title == 0
        or #raw.title > MAX_WORKFLOW_TITLE_BYTES then
        return nil
    end
    if raw.body ~= nil
        and (type(raw.body) ~= "string" or #raw.body > MAX_WORKFLOW_BODY_BYTES) then
        return nil
    end
    if raw.scopeValue ~= nil
        and (type(raw.scopeValue) ~= "string"
            or #raw.scopeValue > MAX_WORKFLOW_SCOPE_VALUE_BYTES) then
        return nil
    end
    -- The game version the task was compiled for, where named: a vocabulary token,
    -- 1..32 bytes of letters, digits, `_` and `-`. Optional at every version; without
    -- it the scope compares as before (MatchesWorkflowScope).
    local scopeGameVersion = raw.scopeGameVersion
    if scopeGameVersion ~= nil
        and (type(scopeGameVersion) ~= "string" or #scopeGameVersion == 0
            or #scopeGameVersion > MAX_WORKFLOW_IDENT_BYTES
            or not scopeGameVersion:find("^[%w_%-]+$")) then
        return nil
    end
    if not validSafeInteger(raw.revision) then return nil end
    if not validSafeInteger(raw.listId) then return nil end
    if not workflowCount(raw.priority) then return nil end
    if not workflowCount(raw.displayOrder) then return nil end
    if raw.requestedQty ~= nil and not validSafeInteger(raw.requestedQty) then
        return nil
    end
    -- Below 3 a row carrying a v3 key is refused, not read with extra luggage.
    local assignedCharacter, validUntil, progress
    if schemaVersion == 3 then
        assignedCharacter = raw.assignedCharacter
        if assignedCharacter ~= nil
            and not workflowUtf16TextOk(assignedCharacter, MAX_WORKFLOW_CHARACTER_UNITS) then
            return nil
        end
        validUntil = raw.validUntil
        if validUntil ~= nil and not validExpiry(validUntil) then return nil end
        local rawProgress = raw.progress
        if rawProgress ~= nil then
            if type(rawProgress) ~= "table"
                or not workflowCount(rawProgress.qty)
                or not workflowCount(rawProgress.requestedQty)
                or type(rawProgress.interrupted) ~= "boolean" then
                return nil
            end
            progress = {
                qty = rawProgress.qty,
                requestedQty = rawProgress.requestedQty,
                interrupted = rawProgress.interrupted,
            }
        end
    elseif raw.assignedCharacter ~= nil or raw.validUntil ~= nil
        or raw.progress ~= nil or raw.action ~= nil then
        return nil
    end
    return {
        taskUid = uid,
        revision = raw.revision,
        listId = raw.listId,
        kind = raw.kind,
        title = raw.title,
        body = raw.body,
        scopeKind = raw.scopeKind,
        scopeValue = raw.scopeValue,
        scopeGameVersion = scopeGameVersion,
        requestedQty = raw.requestedQty,
        priority = raw.priority,
        displayOrder = raw.displayOrder,
        assignedCharacter = assignedCharacter,
        validUntil = validUntil,
        progress = progress,
    }
end

-- Record why a chunk was refused, in the closed vocabulary, WITHOUT touching the
-- accepted plan. Returns false so refusal sites read as one line. `deviceRef` is the
-- refused chunk's own origin ref, kept only in contract shape (the receipts collector
-- freezes it into the plan_rejected row); anything else records as nil.
local function recordWorkflowPlanFault(reason, sequence, deviceRef)
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_WORKFLOW_DEVICE_REF_BYTES then
        deviceRef = nil
    end
    workflowPlanFault = {
        reason = reason,
        sequence = validSafeInteger(sequence) and sequence or nil,
        deviceRef = deviceRef,
    }
    return false
end

local function queueWorkflowPlan(payload)
    if pendingWorkflowPlans == nil then pendingWorkflowPlans = {} end
    pendingWorkflowPlans[#pendingWorkflowPlans + 1] = payload
end

-- The choke's verdict as a word, defined with the read surface below.
local workflowPlanStatus

-- When the plan the floor stands for was generated, or nil: nothing recorded (a floor an
-- older build saved), no clock to hold it to, or a stamp ahead of the clock, which
-- orders nothing and would refuse every renewed ref's plan after it.
local function floorGeneratedAt(self, g)
    local at = g.workflowPlanFloorGeneratedAt
    if not validExpiry(at) then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or at > now + MAX_PLAN_STAMP_LEAD_SECONDS then
        return nil
    end
    return at
end

-- Validate and index one decoded WORKFLOW_PLAN payload, in the spec's step order.
-- Eager, like APP_INFO: one account-scoped key, so lazy decoding buys nothing.
local function applyWorkflowPlan(self, payload)
    -- The floor lives in db.global, which AppData.lua is sourced before, so a load-time
    -- chunk defers as APP_INFO does (resolved after the policy queue).
    local g = appInfoStore(self)
    if not g then
        queueWorkflowPlan(payload)
        return false
    end

    local sequence = payload.planSequence

    -- Step 2: schema version, before anything else is believed.
    if not SUPPORTED_WORKFLOW_PLAN_SCHEMA_VERSIONS[payload.schemaVersion] then
        return recordWorkflowPlanFault("schema_unsupported", sequence, payload.deviceRef)
    end

    -- Step 3: the account generation must EQUAL the recorded one. A client with
    -- no resolved generation (no APP_INFO ever, or one that was refused) cannot
    -- attribute the plan to the current account, and fails closed the same way.
    local generation = payload.accountGeneration
    if not validSafeInteger(generation) or generation ~= self:CollectionGeneration() then
        return recordWorkflowPlanFault("account_mismatch", sequence, payload.deviceRef)
    end

    -- The device ref is required — the floor is recorded against it (step 4) —
    -- and bounded like every disk-borne string here.
    local deviceRef = payload.deviceRef
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_WORKFLOW_DEVICE_REF_BYTES then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end

    -- A PRESENT sequence must be a positive safe integer (the same shape every
    -- ordering token in this file is held to); nil takes the legacy arm below.
    if sequence ~= nil and not validSafeInteger(sequence) then
        return recordWorkflowPlanFault("validation_failed", nil, payload.deviceRef)
    end

    -- The plan in force, delivered again: nothing to accept and nothing refused. The
    -- seam still hears it, so a delivery record a refused capture left owed (no clock,
    -- the lane off until this slot's policy) is retried as an acceptance would retry it.
    -- The delivery is a read of the plan state too, and the list may have expired since
    -- it was accepted: the receipts sweep records that (once; it is watermarked), as the
    -- acceptance's own arrival would have had it.
    if workflowPlanUnchanged(g, payload, sequence, deviceRef, generation) then
        if workflowPlanAcceptObserver then
            pcall(workflowPlanAcceptObserver)
        end
        if workflowPlanStatus(self) == "expired"
            and type(self.CaptureWorkflowPlanReceipts) == "function" then
            pcall(self.CaptureWorkflowPlanReceipts, self)
        end
        return false
    end

    -- A corrupt floor fails closed: with ordering unprovable every chunk is a possible
    -- regression.
    local floor = g.workflowPlanSequenceFloor
    local hasFloor = validSafeInteger(floor)
    if floor ~= nil and not hasFloor then
        return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
    end

    -- The floor is generation-scoped: a generation rotation starts with no floor.
    if hasFloor and g.workflowPlanFloorGeneration ~= generation then
        hasFloor = false
    end

    -- Step 4: the deviceRef before the floor. Sequences are per device, and the ~30-day
    -- token renewal mints a new ref whose sequence restarts at 1, so a changed ref
    -- resets the floor (in the raise at the foot, only if the chunk validates).
    local refChanged = hasFloor and g.workflowPlanFloorDeviceRef ~= deviceRef

    -- No sequence orders two refs, so the server's own stamp does: under another ref, a
    -- chunk generated before the plan the floor stands for is the older plan, and would
    -- otherwise come back over the newer one.
    if refChanged then
        local floorAt = floorGeneratedAt(self, g)
        local at = payload.generatedAt
        if floorAt and not (validExpiry(at) and at >= floorAt) then
            return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
        end
    end

    -- Step 5: the floor. Equal accepts ONLY the identical identity; an unsequenced chunk
    -- is valid only while no floor was EVER persisted (the raw value, so a rotation
    -- does not reopen it). The identity is computed only where it is read.
    -- THE ONE RE-KEY: a floor an older build stored in the wrapped `%d` spelling of
    -- this same payload is accepted once and re-keyed (see canonicalNumber); on a client
    -- whose `%d` does not wrap the two spellings agree.
    local identity, identityBytes, rekeyIdentity = nil, 0, false
    if sequence == nil then
        if g.workflowPlanSequenceFloor ~= nil then
            return recordWorkflowPlanFault("sequence_regression", nil, payload.deviceRef)
        end
    elseif hasFloor and not refChanged then
        if sequence < floor then
            return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
        end
        if sequence == floor then
            identity, identityBytes = workflowPlanIdentity(payload)
            if g.workflowPlanSemanticTuple ~= identity then
                if g.workflowPlanSemanticTuple ~= workflowPlanIdentity(payload, true) then
                    return recordWorkflowPlanFault("sequence_regression", sequence,
                        payload.deviceRef)
                end
                rekeyIdentity = true
            end
        end
    end

    -- Step 7: plan-level shape refuses the WHOLE chunk: an over-cap plan is one the
    -- server would not compile, and shipping a prefix would be silent truncation.
    -- `profileRevision` is optional; present-but-malformed refuses.
    local limits = payload.limits
    if type(limits) ~= "table"
        or not workflowCount(limits.maxTasksPerPlan)
        or not validSafeInteger(limits.receiptQueueMax) then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end

    -- The version-keyed envelope: `logistics` and the v3 `limits` echoes exist at
    -- schema 3 only (the renderer's SchemaShape), and both directions refuse.
    local isV3 = payload.schemaVersion == 3
    if (payload.logistics ~= nil) ~= isV3 then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end
    for _, name in ipairs(WORKFLOW_V3_LIMIT_ECHOES) do
        local echoed = limits[name]
        if (echoed ~= nil) ~= isV3 or (isV3 and not workflowCount(echoed)) then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
    end

    local rawTasks = payload.tasks
    if type(rawTasks) ~= "table" then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end
    -- The array must be DENSE before `#` or ipairs touches it (a hole would drop every
    -- later row uncounted): keys exactly 1..n.
    local declared = 0
    for key in pairs(rawTasks) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
        declared = declared + 1
    end
    for index = 1, declared do
        if rawTasks[index] == nil then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
    end
    if declared > math.min(limits.maxTasksPerPlan, MAX_WORKFLOW_TASKS) then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end
    local revision = payload.profileRevision
    if revision ~= nil then
        if type(revision) ~= "table"
            or not validSafeInteger(revision.profileId)
            or not validSafeInteger(revision.revisionSeq) then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
    end

    -- Step 8: fail closed per ROW only. A malformed row (corruption) and an unknown kind
    -- (version skew) are skipped and counted apart; the loop never breaks. Schema 3 adds
    -- `blocked`: a task whose `action` block fails admission, which this build
    -- understands and refuses to arm. Its action is never stored, so no figure reaches
    -- a frame from a half-admitted block.
    local tasks, malformed, unsupported, blocked = {}, 0, 0, 0
    local actionBlocks, actionTasks = {}, 0
    local cost = { nodes = 0, fields = 0, entries = 0, overflow = false }
    local actionTaskCap = MAX_WORKFLOW_ACTION_TASKS
    if isV3 then
        actionTaskCap = math.min(limits.maxActionTasks, MAX_WORKFLOW_ACTION_TASKS)
    end
    for _, raw in ipairs(rawTasks) do
        cost.nodes = cost.nodes + 1
        -- The row contract's field checks: twelve at every version, plus schema 3's
        -- three.
        cost.fields = cost.fields + (isV3 and 15 or 12)
        local record = workflowTaskRecord(raw, payload.schemaVersion)
        if not record then
            malformed = malformed + 1
        elseif not SUPPORTED_WORKFLOW_TASK_KINDS[record.kind] then
            unsupported = unsupported + 1
        elseif isV3 and WORKFLOW_ACTION_KINDS[record.kind] then
            -- The nine action kinds REQUIRE their block.
            local block = admitWorkflowAction(record.kind, raw.action, cost)
            if cost.overflow then
                -- A plan-wide ceiling refuses the whole plan.
                return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
            end
            if not block then
                blocked = blocked + 1
            else
                actionTasks = actionTasks + 1
                if actionTasks > actionTaskCap then
                    return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
                end
                actionBlocks[record.taskUid] = block
                tasks[#tasks + 1] = record
            end
        elseif raw.action ~= nil then
            -- A note kind carrying an action block disagrees with itself.
            blocked = blocked + 1
        else
            tasks[#tasks + 1] = record
        end
    end

    -- The logistics block after the tasks (their entries already billed), against the
    -- plan's echoed `maxMoves` and this build's own ceiling, lower wins.
    local logistics, sectionCount, moveCount, blockedMoveCount = nil, 0, 0, 0
    if isV3 then
        local ok, sections, moves, blockedMoves = admitWorkflowLogistics(
            payload.logistics, math.min(limits.maxMoves, MAX_WORKFLOW_MOVES), cost)
        if not ok then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
        logistics = payload.logistics
        sectionCount, moveCount, blockedMoveCount = sections, moves, blockedMoves
    end

    -- Display order: displayOrder, ties by wire position, sorted once here.
    local position = {}
    for i, record in ipairs(tasks) do position[record] = i end
    table.sort(tasks, function(a, b)
        if a.displayOrder ~= b.displayOrder then
            return a.displayOrder < b.displayOrder
        end
        return position[a] < position[b]
    end)

    -- The identity the floor is persisted beside, computed only now that the chunk
    -- has validated and only when the floor actually moves (the raise below).
    local raisesFloor = sequence ~= nil and (not hasFloor or refChanged or sequence > floor)
    if raisesFloor and identity == nil then
        identity, identityBytes = workflowPlanIdentity(payload)
    end

    -- Accepted. `expiresAt` and `generatedAt` are carried verbatim and checked at read
    -- time: an already-expired chunk still accepts (the floor advances) and never
    -- renders.
    installWorkflowPlan({
        schemaVersion = payload.schemaVersion,
        accountGeneration = generation,
        deviceRef = deviceRef,
        planSequence = sequence,
        generatedAt = payload.generatedAt,
        expiresAt = payload.expiresAt,
        profileRevision = revision and {
            profileId = revision.profileId,
            revisionSeq = revision.revisionSeq,
        } or nil,
        tasks = tasks,
        malformedTasks = malformed,
        unsupportedTasks = unsupported,
        blockedTasks = blocked,
        actionTasks = actionTasks,
        -- The raw block for the logistics surfaces, validated on reach; no accessor here
        -- hands it out.
        logistics = logistics,
        logisticsSections = sectionCount,
        logisticsMoves = moveCount,
        logisticsBlockedMoves = blockedMoveCount,
        -- The accept-time cost, reported rather than enforced (the task, action and
        -- entry caps bound it).
        acceptNodesVisited = cost.nodes,
        acceptFieldsValidated = cost.fields,
        acceptActionEntries = cost.entries,
        -- And the one accept-time cost those counters do not bill: the bytes the
        -- identity serialized and hashed (0 when this acceptance needed none).
        acceptIdentityBytes = identityBytes,
        limits = {
            maxTasksPerPlan = limits.maxTasksPerPlan,
            receiptQueueMax = limits.receiptQueueMax,
            -- The account's money ceiling (schema 3), which the eligibility choke bounds
            -- every money leaf against beside its own. Config, never rendered or handed
            -- out.
            maxTaskMoneyCopper = isV3 and limits.maxTaskMoneyCopper or nil,
            -- The targeted-search budget and the cancel-scan item count the rules at the
            -- foot of this file bound against; config values, never handed out.
            maxTargetedSearchesPerVisit =
                isV3 and limits.maxTargetedSearchesPerVisit or nil,
            maxCancelScanItems = isV3 and limits.maxCancelScanItems or nil,
        },
    }, actionBlocks, payload)
    -- The fault surface reads "refused since the last acceptance", so an
    -- acceptance clears it.
    workflowPlanFault = nil

    -- Raise (or reset, for a changed deviceRef or generation) the floor with everything
    -- the next comparison needs. An unsequenced acceptance persists nothing.
    if raisesFloor then
        g.workflowPlanSequenceFloor = sequence
        g.workflowPlanSemanticTuple = identity
        g.workflowPlanFloorDeviceRef = deviceRef
        g.workflowPlanFloorGeneration = generation
        g.workflowPlanFloorGeneratedAt = validExpiry(payload.generatedAt)
            and payload.generatedAt or nil
    elseif sequence ~= nil and validExpiry(payload.generatedAt) then
        -- The plan the floor stands for, accepted again (its identity covers the
        -- stamp): a floor an older build saved, or a damaged stamp, takes the plan's own.
        g.workflowPlanFloorGeneratedAt = payload.generatedAt
    end
    -- The admitted re-key: only the identity changes.
    if rekeyIdentity then g.workflowPlanSemanticTuple = identity end
    -- The floor's identity this plan stands under, so an unchanged delivery is proven
    -- against the floor as it is now (workflowPlanUnchanged).
    acceptedWorkflowPlan.floorIdentity = g.workflowPlanSemanticTuple
    -- The acceptance seam, after every acceptance effect, under its own pcall: an
    -- observer fault must not cost the acceptance or the remaining queue, nor be
    -- reported as a file fault.
    if workflowPlanAcceptObserver then
        pcall(workflowPlanAcceptObserver)
    end
    return true
end

-- Resolve plan chunks that arrived while SavedVariables were closed; called from
-- Core:OnInitialize after ResolveAppInfoPolicy.
function BBB:ResolveWorkflowPlans()
    if pendingWorkflowPlans == nil then return end
    local queue = pendingWorkflowPlans
    pendingWorkflowPlans = nil
    for _, payload in ipairs(queue) do
        applyWorkflowPlan(self, payload)
    end
end

-- What Bridge.lua's live receive reaches at call time: the length guard, the refusal
-- recorder, the ingest, the fault slot a refused live slot puts back, and the withdrawal.
planBridge.MAX_WORKFLOW_PLAN_CHUNK_CHARS = MAX_WORKFLOW_PLAN_CHUNK_CHARS
planBridge.recordWorkflowPlanFault = recordWorkflowPlanFault
planBridge.applyWorkflowPlan = applyWorkflowPlan
planBridge.planFault = function() return workflowPlanFault end
planBridge.restorePlanFault = function(fault) workflowPlanFault = fault end

-- A live slot with no task list: the state a login over the same file starts in. The
-- persisted floor stays, so an older chunk cannot come back. Answers whether a plan was
-- resident.
planBridge.withdrawWorkflowPlan = function()
    local withdrawn = acceptedWorkflowPlan ~= nil
    installWorkflowPlan(nil, {})
    return withdrawn
end

-- ── WORKFLOW_PLAN read surface — the plan family's OWN choke point ───────────

-- The accepted plan while the account generation in force is the one it was accepted
-- under; another account's plan, or one no generation can attribute, is no plan.
local function residentWorkflowPlan(self)
    local plan = acceptedWorkflowPlan
    if type(plan) ~= "table" then return nil end
    if plan.accountGeneration ~= self:CollectionGeneration() then return nil end
    return plan
end

-- THE ONE read-eligibility and expiry gate for the plan family: every surface that
-- renders task content reaches the accepted plan through currentWorkflowPlan
-- (test_workflow_plan enumerates them). Not currentBucket, and not gated by
-- HasPricePool: plans render on plain Era and Hardcore too. FAIL CLOSED like
-- windowIsOpen, restated rather than inherited: the plan is this account's
-- (residentWorkflowPlan), the stamp passes validExpiry, the clock is checked for
-- positivity and NaN in the choke itself, then `now < expiresAt`. And the plan's own
-- stamps: a generation instant is required, the two may span no more than
-- MAX_PLAN_LEAD_SECONDS (the website gives a plan a week at most), and the generation
-- may sit no more than MAX_PLAN_STAMP_LEAD_SECONDS ahead of the clock. A span past the
-- horizon is refused for good, never clamped; a generation still ahead reads as
-- expired until the clock reaches it, and the span then bounds what is left. An
-- expired plan stays resident and unreadable: the state accessor still names it, so
-- `/bbb tasks` can explain the expiry and the receipts collector can record it.
local function currentWorkflowPlan(self)
    if workflowPlanStatus(self) ~= "active" then return nil end
    return residentWorkflowPlan(self)
end

-- The choke's verdict as a word, for surfaces that explain rather than render:
--   "none"      — no plan is resident: none was accepted, a live slot withdrew it (a
--                 revocation arrives as absence), or it is another account's;
--   "active"    — the choke passes;
--   "expired"   — a stamp is invalid, absent or past the horizon, or a positive clock
--                 proves the window closed or the generation not yet reached (the span
--                 of the wire's plan_rejected(expired));
--   "clockless" — no usable clock, so the plan cannot be dated; distinct from expired
--                 so a clock hiccup never becomes a wire rejection.
-- The checks that need no clock come first, so a plan they refuse reads expired on a
-- clockless client too.
function workflowPlanStatus(self)
    local plan = residentWorkflowPlan(self)
    if not plan then return "none" end
    local expiresAt, generatedAt = plan.expiresAt, plan.generatedAt
    if not validExpiry(expiresAt) or not validExpiry(generatedAt) then return "expired" end
    if expiresAt - generatedAt > MAX_PLAN_LEAD_SECONDS then return "expired" end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 then return "clockless" end
    if now >= expiresAt then return "expired" end
    if generatedAt > now + MAX_PLAN_STAMP_LEAD_SECONDS then return "expired" end
    return "active"
end

-- The current plan's validated, display-ordered task records and the count of rows not
-- displayable (malformed + unsupported + blocked), or nil when the choke refuses. The
-- records are the bridge's own copies and never carry an `action` block.
function BBB:WorkflowTasks()
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    return plan.tasks, plan.malformedTasks + plan.unsupportedTasks + plan.blockedTasks
end

-- The bridge's plan state, for the receipts collector and `/bbb tasks`: a FRESH table
-- of metadata and verdicts, never task content.
--   status               — workflowPlanStatus's word
--   planSequence         — the resident plan's sequence (nil for legacy unsequenced, and
--                          with no resident plan), whatever its status, so an expiry row
--                          can be keyed by it
--   deviceRef / accountGeneration / expiresAt / generatedAt — the plan's stamps
--   taskCount, undisplayableTasks — displayable rows, and the rest
--   blockedTasks         — of the rest, tasks this build understood and refused to arm
--   actionTasks          — displayable rows carrying an admitted action block
--   schemaVersion        — the accepted chunk's version
--   logisticsSections / logisticsMoves / logisticsBlockedMoves — 0 below schema 3
--   acceptNodesVisited / acceptFieldsValidated / acceptActionEntries /
--   acceptIdentityBytes  — what accepting it cost
--   receiptQueueMax      — the plan's declared receipt queue ceiling
--   lastRejectedReason / lastRejectedSequence / lastRejectedDeviceRef — the most
--                          recent refusal since the last acceptance, in the closed
--                          plan_rejected vocabulary; never set by mere expiry.
function BBB:WorkflowPlanState()
    local state = { status = workflowPlanStatus(self) }
    -- "none" covers another account's plan, whose stamps are never handed out.
    local plan = state.status ~= "none" and acceptedWorkflowPlan or nil
    if plan then
        state.planSequence = plan.planSequence
        state.schemaVersion = plan.schemaVersion
        state.deviceRef = plan.deviceRef
        state.accountGeneration = plan.accountGeneration
        state.expiresAt = plan.expiresAt
        state.generatedAt = plan.generatedAt
        state.taskCount = #plan.tasks
        state.undisplayableTasks = plan.malformedTasks + plan.unsupportedTasks
            + plan.blockedTasks
        state.blockedTasks = plan.blockedTasks
        state.actionTasks = plan.actionTasks
        state.receiptQueueMax = plan.limits.receiptQueueMax
        state.logisticsSections = plan.logisticsSections
        state.logisticsMoves = plan.logisticsMoves
        state.logisticsBlockedMoves = plan.logisticsBlockedMoves
        state.acceptNodesVisited = plan.acceptNodesVisited
        state.acceptFieldsValidated = plan.acceptFieldsValidated
        state.acceptActionEntries = plan.acceptActionEntries
        state.acceptIdentityBytes = plan.acceptIdentityBytes
    end
    local fault = workflowPlanFault
    if type(fault) == "table" then
        state.lastRejectedReason = fault.reason
        state.lastRejectedSequence = fault.sequence
        state.lastRejectedDeviceRef = fault.deviceRef
    end
    return state
end

-- The no-vendor rule's runtime half, for task bodies only (WorkflowTaskBodyText): a body
-- that names a price-data vendor is not shown. Titles are not filtered here; they render
-- as written, bounded by SafeEcho. Spelled as case-blind patterns.
local WORKFLOW_BODY_REFUSED_SHAPES = {
    "%f[%w][Tt][Ss][Mm]%d*%f[%W]",
    "[Tt][Rr][Aa][Dd][Ee]%s*[Ss][Kk][Ii][Ll][Ll]%s*[Mm][Aa][Ss][Tt][Ee][Rr]",
    "[Bb][Ll][Ii][Zz][Zz][Aa][Rr][Dd]%S*%s*[Aa][Pp][Ii]%f[%W]",
    "[Gg][Aa][Mm][Ee]%s+[Dd][Aa][Tt][Aa]%s+[Aa][Pp][Ii]%f[%W]",
}

-- A task's website-authored body as one line a surface may show, or nil: escapes
-- stripped and bounded (SafeEcho), every run of control characters one space, so a body
-- cannot draw a second chat line, and nothing at all for a body naming a price-data
-- vendor. Text only, never a link: the surfaces render it as written.
function BBB:WorkflowTaskBodyText(task)
    local body = type(task) == "table" and task.body or nil
    if type(body) ~= "string" then return nil end
    body = BBB.SafeEcho(body, MAX_WORKFLOW_BODY_BYTES):gsub("%c+", " ")
    body = body:match("^%s*(.-)%s*$")
    if body == nil or body == "" then return nil end
    for i = 1, #WORKFLOW_BODY_REFUSED_SHAPES do
        if body:find(WORKFLOW_BODY_REFUSED_SHAPES[i]) then return nil end
    end
    return body
end

-- What `/bbb tasks` and `/bbb tasks ack` say with no plan resident, in the Tasks
-- section's own order: a client with no character lane (plain Classic Era) has no task
-- list to wait for, whoever writes the install; a standalone install (Bridge.lua
-- `IsStandalone`) waits on no delivery, so its sentence says where the player's own lists
-- are instead.
function BBB:WorkflowPlanNoneText()
    local laneOk, lane = true, true
    if type(self.IsCharacterUploadSupported) == "function" then
        laneOk, lane = pcall(self.IsCharacterUploadSupported, self)
    end
    if laneOk and not lane then
        return BBB.LocaleLabel("UI_TASKS_NONE_NO_LANE",
            "Task lists are not available on this version of WoW.")
    end
    local standaloneOk, standalone = false, false
    if type(self.IsStandalone) == "function" then
        standaloneOk, standalone = pcall(self.IsStandalone, self)
    end
    if standaloneOk and standalone == true then
        return BBB.LocaleLabel("CMD_TASKS_NONE_STANDALONE_HERE",
            "No task list is on this computer. The desktop app delivers them;"
            .. " your own lists are in Shopping, Auctioning and Crafting.")
    end
    return BBB.LocaleLabel("CMD_TASKS_NONE_HERE",
        "No task list is on this computer. /reload"
        .. " after the desktop app delivers one.")
end

-- `/bbb tasks`, the read-only list. Every sentence names the next step, and the delivery
-- ones carry the /reload (AppData.lua is read only at load). Titles and bodies are
-- file-borne text, so they pass through SafeEcho at their admission bounds
-- (MAX_WORKFLOW_TITLE_BYTES): a smaller display cap would cut valid multibyte titles.
function BBB:PrintWorkflowTasks()
    if not self.Print then return end
    local status = workflowPlanStatus(self)
    if status == "none" then
        self:Print(self:WorkflowPlanNoneText())
        return
    end
    if status == "expired" then
        -- The expired plan renders no content; WorkflowReceipts.lua records the
        -- plan_rejected(expired) row from the same state.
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
    local plan = currentWorkflowPlan(self)
    if not plan then return end -- unreachable: "active" is the choke's own verdict
    local undisplayable = plan.malformedTasks + plan.unsupportedTasks + plan.blockedTasks
    if #plan.tasks == 0 then
        -- An empty plan is a published removal, not "none". A list whose every row this
        -- build cannot show is not empty: the lines below lead.
        if undisplayable == 0 then
            self:Print(BBB.LocaleLabel("CMD_TASKS_EMPTY",
                "Your task list is empty: nothing is published for this account right now."))
        end
    else
        self:Print(BBB.FormatLabel("CMD_TASKS_HEADER",
            "Your task list: %d to do", #plan.tasks))
        for i, task in ipairs(plan.tasks) do
            self:Print("  " .. BBB.FormatLabel("CMD_TASKS_ROW", "%d. %s",
                i, BBB.SafeEcho(task.title, MAX_WORKFLOW_TITLE_BYTES)))
            local body = self:WorkflowTaskBodyText(task)
            if body ~= nil then self:Print("      " .. body) end
        end
    end
    -- The rows not shown, split into the two facts they are (Constants.lua's
    -- WorkflowUndisplayableText): an unreadable row needs a newer addon version, a
    -- row whose action this build refused at accept time does not.
    local lines = self:WorkflowUndisplayableText({
        undisplayableTasks = undisplayable,
        blockedTasks = plan.blockedTasks,
    })
    for _, line in ipairs(lines) do self:Print(line) end
end

-- ── The action-eligibility choke ────────────────────────────────────────────
-- BBB:WorkflowActionTask(taskUid) is the ONLY route to an `action` block, and it answers
-- a FRESH per-call copy built only after every gate below has passed. The blocks live
-- in the file-local side table (workflowActionBlocks), never on the records
-- WorkflowTasks() hands out: BBB is readable by every addon through AceAddon, and the
-- action block is the only part of the wire that carries money. This file makes no
-- economic write and calls no protected API; the adapters in Actions.lua's registry
-- act, and each reaches its task through here.

-- The task_blocked reasons THIS choke can emit, a subset of the wire's closed set: the
-- rest (insufficient_funds, revalidation_diff, action_forbidden, the quote codes) are
-- facts only an adapter's live revalidation observes. An array, so a readout can walk
-- it.
BBB.WORKFLOW_ACTION_BLOCK_REASONS = {
    "plan_stale", "schema_unsupported", "validation_failed", "adapter_disabled",
    "adapter_unsupported", "wrong_generation", "wrong_realm", "wrong_character",
    "house_closed", "in_combat", "client_refused",
}

local WORKFLOW_BLOCK_REASON_SET = {}
for _, reason in ipairs(BBB.WORKFLOW_ACTION_BLOCK_REASONS) do
    WORKFLOW_BLOCK_REASON_SET[reason] = true
end

-- Every refusal leaves through here, so a code outside the closed set never reaches a
-- surface (it would render as nothing). Unreachable today: every call site passes a
-- literal.
local function refuseAction(reason)
    if not WORKFLOW_BLOCK_REASON_SET[reason] then reason = "validation_failed" end
    return nil, reason
end

-- Which client window a family's call needs open (gate 5), per FAMILY (the two vendor
-- families share a merchant frame). Feature-detected by shape at call time: any one
-- candidate shown answers open; none shown, or none existing, is `house_closed` (fail
-- closed). `move`, `destroy` and `gather` need no window (bags are always readable; a
-- bank leg's frame is the move adapter's to state).
local WORKFLOW_ACTION_FRAMES = {
    buy         = { "AuctionHouseFrame", "AuctionFrame" },
    post        = { "AuctionHouseFrame", "AuctionFrame" },
    cancel      = { "AuctionHouseFrame", "AuctionFrame" },
    -- Three craft windows: Retail's ProfessionsFrame, Classic's TradeSkillFrame, and
    -- Vanilla/TBC's CraftFrame.
    craft       = { "ProfessionsFrame", "TradeSkillFrame", "CraftFrame" },
    mail        = { "MailFrame" },
    vendor_sell = { "MerchantFrame" },
    vendor_buy  = { "MerchantFrame" },
}

-- The families whose call is an auction-house call and must agree with the runtime
-- generation verdict (gate 0b). Stated, not derived from a flavor table (none may
-- exist).
local WORKFLOW_AH_FAMILIES = { buy = true, post = true, cancel = true }

-- How a family's commit is PERFORMED, which decides whether combat binds it (gate 0):
-- combat forbids writing secure attributes, not clicking a configured button.
--   ordinary_click    hardware-event-only calls any hardware OnClick satisfies.
--   secure_forward    a Blizzard button performs the call (the cancel shape).
--   secure_attribute  C_Container.UseContainerItem paths (the destroy cast, the
--                     container move): attributes are written before the click, which
--                     the client refuses in lockdown, so combat is `in_combat`. The
--                     vendor sale is a plain call from our own click, held here so a
--                     fight refuses it too, as the call's use branch is protected.
--   checklist         no commit at all.
-- test_workflow_actions holds this complete against BBB.ACTION_FAMILIES, so a new
-- family cannot default to "no combat gate".
local WORKFLOW_ACTION_EXECUTION_MODELS = {
    buy         = "ordinary_click",
    post        = "ordinary_click",
    cancel      = "secure_forward",
    craft       = "ordinary_click",
    mail        = "ordinary_click",
    vendor_buy  = "ordinary_click",
    vendor_sell = "secure_attribute",
    move        = "secure_attribute",
    destroy     = "secure_attribute",
    gather      = "checklist",
}

-- ── The deep validator's vocabulary ──────────────────────────────────────────
-- The enums below SELECT BEHAVIOUR (a direction, method, endpoint or duration picks a
-- client call or label), so an unknown member refuses the task. Data-only vocabularies
-- (an absence reason, a faction, a profession name) stay bounded strings under
-- MAX_WORKFLOW_VOCAB_BYTES, so a server-side addition strands one row, not the lane.
local function workflowEnum(...)
    local set = {}
    for _, name in ipairs({ ... }) do set[name] = true end
    return set
end

local WORKFLOW_BUY_MODES = workflowEnum("buyout", "bid")
local WORKFLOW_BUY_SOURCING = workflowEnum("ah", "vendor", "either")
local WORKFLOW_DURATION_CODES = workflowEnum("short", "medium", "long")
local WORKFLOW_CANCEL_RULES = workflowEnum("undercut", "below_min", "expiring", "all")
local WORKFLOW_CRAFT_TARGET_RULES = workflowEnum("none", "lowest_ilvl_match", "named_item")
local WORKFLOW_GATHER_VIA = workflowEnum("gather", "vendor", "craft", "buy")
local WORKFLOW_VENDOR_DIRECTIONS = workflowEnum("sell", "buy")
local WORKFLOW_VENDOR_SELL_REASONS = workflowEnum("below_vendor", "destroy_uneconomic",
    "restock_excess", "junk")
local WORKFLOW_VENDOR_BUY_REASONS = workflowEnum("restock_reagent", "restock_consumable",
    "cheaper_than_ah")
local WORKFLOW_VENDOR_REASONS = workflowEnum("below_vendor", "destroy_uneconomic",
    "restock_excess", "junk", "restock_reagent", "restock_consumable", "cheaper_than_ah")
local WORKFLOW_MOVE_ENDPOINTS = workflowEnum("bags", "bank", "reagent_bank",
    "warband_bank", "guild_bank")
local WORKFLOW_DESTROY_METHODS = workflowEnum("mill", "prospect", "disenchant")
local WORKFLOW_DESTROY_CONFIRM = workflowEnum("low", "high")

-- Numeric ceilings mirroring the wire's (packages/protocol/src/index.ts); int4 bounds
-- every int4-backed field.
local WORKFLOW_MAX_INT4 = 2147483647
-- The structural money ceiling; the plan's `limits.maxTaskMoneyCopper` may lower it
-- (both apply, the lower wins).
local WORKFLOW_MAX_TASK_MONEY_COPPER = 50000000000
-- The Pet Cage item every caged battle pet auctions as. A `battlePetSpeciesID`
-- beside any other key names a pet that key cannot be.
local WORKFLOW_BATTLE_PET_CAGE_KEY = "i:82800"

-- A canonical item key: `i:<itemId>` or `i:<itemId>:<suffixId>` (a Classic random
-- suffix), no leading zeros, with segment lengths checked separately because Lua
-- patterns have no bounded repetition.
local function workflowItemKeyOk(value)
    if type(value) ~= "string" or #value > MAX_WORKFLOW_IDENT_BYTES then return false end
    local id = value:match("^i:([1-9]%d*)$")
    if id then return #id <= 7 end
    local base, suffix = value:match("^i:([1-9]%d*):([1-9]%d*)$")
    if base then return #base <= 7 and #suffix <= 5 end
    return false
end

-- A Crockford base32 ULID: 26 characters, I/L/O/U excluded.
local function workflowUlidOk(value)
    return type(value) == "string" and #value == WORKFLOW_TASK_UID_LENGTH
        and value:find("^[0-9A-HJKMNP-TV-Z]+$") ~= nil
end

-- One money leaf at the depth the choke reaches: the SIGN (per field), the CEILING (the
-- plan's echo) and the legend RESOLUTION. A leaf whose source names no entry, or an
-- entry with no name or an unreadable stamp, blocks the TASK: a figure with no
-- provenance or age is never rendered.
local function workflowMoneyOk(leaf, signed, legend, ceiling)
    if type(leaf) ~= "table" then return false end
    local keys = 0
    for _ in pairs(leaf) do keys = keys + 1 end
    local copper = leaf.copper
    if copper == nil then
        return keys == 1 and workflowTextOk(leaf.reason, MAX_WORKFLOW_VOCAB_BYTES)
    end
    if keys ~= 2 then return false end
    if type(copper) ~= "number" or copper ~= math.floor(copper) then return false end
    if not signed and copper < 0 then return false end
    if copper > ceiling or copper < -ceiling then return false end
    local source = leaf.source
    if type(source) ~= "number" or source ~= math.floor(source) then return false end
    if source < 0 or source >= #legend then return false end
    local entry = legend[source + 1]
    return type(entry) == "table"
        and workflowTextOk(entry.name, MAX_WORKFLOW_LEGEND_NAME_BYTES)
        and validExpiry(entry.asOf)
end

local validateWorkflowValue

-- One nested array: dense (ipairs would validate a prefix of a holed table while the
-- copy hands out all of it), within its cap, every element against its descriptor.
local function validateWorkflowArray(node, spec, legend, ceiling, depth)
    if type(node) ~= "table" then return false end
    local declared = 0
    for key in pairs(node) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        declared = declared + 1
    end
    if declared > spec.cap then return false end
    for index = 1, declared do
        local value = node[index]
        if value == nil then return false end
        if not validateWorkflowValue(value, spec.of, legend, ceiling, depth + 1) then
            return false
        end
    end
    return true
end

-- One object, STRICT like the wire's schema: an unknown key was never written by the
-- renderer, so the task is refused rather than armed on the half that parsed.
local function validateWorkflowObject(node, spec, legend, ceiling, depth)
    if type(node) ~= "table" then return false end
    for key, value in pairs(node) do
        local field = spec.fields[key]
        if not field then return false end
        if not validateWorkflowValue(value, field, legend, ceiling, depth + 1) then
            return false
        end
    end
    for key, field in pairs(spec.fields) do
        if field.req and node[key] == nil then return false end
    end
    return true
end

function validateWorkflowValue(value, spec, legend, ceiling, depth)
    if depth > MAX_WORKFLOW_ACTION_DEPTH then return false end
    local shape = spec.t
    if shape == "int" then
        return type(value) == "number" and value == math.floor(value)
            and value >= spec.min and value <= spec.max
    elseif shape == "bool" then
        return type(value) == "boolean"
    elseif shape == "text" then
        return type(value) == "string" and #value > 0 and #value <= spec.bytes
            and (not spec.nonBlank or value:find("%S") ~= nil)
    elseif shape == "utf16Text" then
        return workflowUtf16TextOk(value, spec.units)
            and (not spec.nonBlank or value:find("%S") ~= nil)
    elseif shape == "vocab" then
        return workflowTextOk(value, MAX_WORKFLOW_VOCAB_BYTES)
    elseif shape == "enum" then
        return type(value) == "string" and spec.set[value] == true
    elseif shape == "itemKey" then
        return workflowItemKeyOk(value)
    elseif shape == "ulid" then
        return workflowUlidOk(value)
    elseif shape == "money" then
        return workflowMoneyOk(value, false, legend, ceiling)
    elseif shape == "smoney" then
        return workflowMoneyOk(value, true, legend, ceiling)
    elseif shape == "array" then
        return validateWorkflowArray(value, spec, legend, ceiling, depth)
    elseif shape == "object" then
        return validateWorkflowObject(value, spec, legend, ceiling, depth)
    end
    return false
end

-- ── The per-kind field table (00-program.md 2.1, mirrored field for field) ────
-- Text bounds are bytes where the wire counts UTF-16 units, at four bytes per unit, so
-- valid multibyte text is never refused. `kind` and `srcs` are absent from every row:
-- the discriminator is checked at accept time, and the legend is validated once ahead
-- of the walk.
local WORKFLOW_VARIANT_SPEC = {
    t = "object",
    fields = {
        itemLevel = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        itemSuffix = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        battlePetSpeciesID = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        bonusIds = { t = "array", cap = 8,
            of = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 } },
    },
}

local WORKFLOW_QTY = { t = "int", req = true, min = 1, max = WORKFLOW_MAX_INT4 }

local WORKFLOW_ACTION_FIELDS = {
    buy = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        mode = { t = "enum", req = true, set = WORKFLOW_BUY_MODES },
        maxUnitCopper = { t = "money", req = true },
        maxTotalCopper = { t = "money" },
        commodity = { t = "bool" },
        searchTerm = { t = "text", bytes = 63 },
        capMaxAgeSeconds = { t = "int", min = 3600, max = 2592000 },
        sourcing = { t = "enum", req = true, set = WORKFLOW_BUY_SOURCING },
        listName = { t = "text", req = true, bytes = 256 },
        blocked = { t = "object", fields = { reason = { t = "vocab", req = true } } },
    },
    post = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        stackSize = { t = "int", req = true, min = 1, max = 1000 },
        numStacks = { t = "int", req = true, min = 1, max = 1000 },
        keepQty = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        allowPartialStack = { t = "bool", req = true },
        unitBidCopper = { t = "money" },
        unitBuyoutCopper = { t = "money" },
        normalUnitCopper = { t = "money" },
        undercutCopper = { t = "money" },
        minUnitCopper = { t = "money" },
        maxUnitCopper = { t = "money" },
        durationCode = { t = "enum", req = true, set = WORKFLOW_DURATION_CODES },
        postCapQty = { t = "int", min = 0, max = WORKFLOW_MAX_INT4 },
        ignoreBelowTimeLeftBand = { t = "int", min = 1, max = 4 },
        excludeOwnListings = { t = "bool", req = true },
        postCapObservedCharacters = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        postCapTotalCharacters = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        -- The character a per-character post was selected for. Optional (the
        -- realm-faction sweep and a repost omit it); the post adapter refuses a
        -- mismatch at confirm time, since the task's own scope stays realm-faction.
        character = { t = "utf16Text", units = MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS },
    },
    cancel_scan = {
        operationName = { t = "text", req = true, bytes = 256 },
        rule = { t = "object", req = true, fields = {
            kind = { t = "enum", req = true, set = WORKFLOW_CANCEL_RULES },
            minUnitCopper = { t = "money" },
            undercutCopper = { t = "money" },
            expiringWithinBand = { t = "int", min = 1, max = 4 },
        } },
        items = { t = "array", req = true, cap = 200, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            min = { t = "money" },
            u = { t = "money" },
        } } },
        character = { t = "utf16Text", units = MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS },
    },
    craft = {
        recipe = { t = "object", req = true, fields = {
            spellId = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
            reagentSignature = { t = "text", req = true, bytes = 512 },
            name = { t = "text", req = true, bytes = 256 },
            nameLocale = { t = "text", bytes = 32 },
            profession = { t = "text", req = true, bytes = 128 },
        } },
        qty = { t = "int", req = true, min = 1, max = 1000 },
        reagents = { t = "array", req = true, cap = 12, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            q = { t = "int", req = true, min = 1, max = 1000 },
            s = { t = "int", min = 1, max = 12 },
            o = { t = "bool" },
            ql = { t = "int", min = 1, max = 3 },
        } } },
        outputItemKey = { t = "itemKey", req = true },
        outputQtyPerCraft = { t = "int", req = true, min = 1, max = 1000 },
        outputQuality = { t = "int", min = 1, max = 5 },
        applyConcentration = { t = "bool" },
        itemTargetRule = { t = "enum", req = true, set = WORKFLOW_CRAFT_TARGET_RULES },
        blockedByTaskUid = { t = "array", req = true, cap = 4, of = { t = "ulid" } },
        unitCostCopper = { t = "money", req = true },
        unitRevenueCopper = { t = "money", req = true },
        marginCopper = { t = "smoney", req = true },
        ahCutCopper = { t = "money", req = true },
        cutRateBps = { t = "int", req = true, min = 0, max = 10000 },
        coverageIncomplete = { t = "bool" },
    },
    gather = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        sources = { t = "array", req = true, cap = 6, of = { t = "object", fields = {
            via = { t = "enum", req = true, set = WORKFLOW_GATHER_VIA },
            est = { t = "money" },
        } } },
        note = { t = "text", req = true, bytes = 800 },
    },
    mail = {
        -- 128 UTF-16 units at four bytes per unit. Moves with MailAdapter.lua's
        -- MAX_RECIPIENT_BYTES.
        recipient = { t = "text", req = true, bytes = 512, nonBlank = true },
        recipientIsOwnCharacter = { t = "bool", req = true },
        items = { t = "array", req = true, cap = 12, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            q = { t = "int", req = true, min = 1, max = 1000 },
        } } },
        codCopper = { t = "money" },
        attachMoneyCopper = { t = "money" },
        subject = { t = "text", req = true, bytes = 256 },
        bodyText = { t = "text", bytes = 800 },
        recipientFaction = { t = "vocab", req = true },
        recipientGameVersion = { t = "vocab", req = true },
        recipientAssumed = { t = "bool", req = true },
        bindUnverified = { t = "bool", req = true },
    },
    vendor = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        direction = { t = "enum", req = true, set = WORKFLOW_VENDOR_DIRECTIONS },
        expectedUnitCopper = { t = "money" },
        maxUnitCopper = { t = "money" },
        reason = { t = "enum", req = true, set = WORKFLOW_VENDOR_REASONS },
        variantStrict = { t = "bool", req = true },
        thresholdCopper = { t = "money" },
    },
    move = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        from = { t = "enum", req = true, set = WORKFLOW_MOVE_ENDPOINTS },
        to = { t = "enum", req = true, set = WORKFLOW_MOVE_ENDPOINTS },
        character = { t = "utf16Text", units = MAX_WORKFLOW_CHARACTER_UNITS },
        variantStrict = { t = "bool", req = true },
        reservedQty = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        moveUid = { t = "ulid", req = true },
        bindUnverified = { t = "bool", req = true },
        guidedManual = { t = "bool", req = true },
    },
    destroy = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        method = { t = "enum", req = true, set = WORKFLOW_DESTROY_METHODS },
        expectedOutputs = { t = "array", req = true, cap = 6, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            per100 = { t = "int", req = true, min = 1, max = 100000 },
        } } },
        inputValueCopper = { t = "money", req = true },
        outputValueCopper = { t = "money", req = true },
        marginCopper = { t = "smoney", req = true },
        confirmClass = { t = "enum", req = true, set = WORKFLOW_DESTROY_CONFIRM },
        spellId = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        spellName = { t = "text", req = true, bytes = 192 },
        minStack = { t = "int", req = true, min = 1, max = 1000 },
    },
}

-- The cross-field rules the shapes cannot state, mirrored from the wire's superRefine
-- so a task the compiler would refuse is refused here too.
local WORKFLOW_ACTION_RULES = {
    buy = function(block)
        -- Legacy `PlaceAuctionBid` takes a bid; the modern commodity path has no
        -- bid stage, so a bid there names a transaction no client performs.
        return not (block.mode == "bid" and block.commodity == true)
    end,
    post = function(block)
        -- With none of the three there is no figure to resolve to at confirm
        -- time, and the confirm-time clamp has no operand.
        return block.unitBidCopper ~= nil or block.unitBuyoutCopper ~= nil
            or block.normalUnitCopper ~= nil
    end,
    craft = function(block)
        -- An auction-house cut is a fraction OF the revenue figure, so two
        -- different legend entries would render a margin composed of numbers
        -- captured at two different instants.
        local cut, revenue = block.ahCutCopper, block.unitRevenueCopper
        if type(cut) ~= "table" or type(revenue) ~= "table" then return false end
        if cut.copper == nil or revenue.copper == nil then return true end
        return cut.source == revenue.source
    end,
    mail = function(block)
        -- SetSendMailCOD and SetSendMailMoney are exclusive in Blizzard's own send UI.
        return block.codCopper == nil or block.attachMoneyCopper == nil
    end,
    vendor = function(block)
        local allowed = block.direction == "sell"
            and WORKFLOW_VENDOR_SELL_REASONS or WORKFLOW_VENDOR_BUY_REASONS
        if not allowed[block.reason] then return false end
        -- Required on the buy arm so a vendor price change is a refusal the
        -- player sees rather than an overspend they do not.
        return block.direction ~= "buy" or block.maxUnitCopper ~= nil
    end,
    move = function(block)
        if (block.from == "guild_bank" or block.to == "guild_bank")
            and block.guidedManual ~= true then
            return false
        end
        if block.from == block.to then return false end
        -- `reservedQty` is the floor the source keeps, never a discount on the move:
        -- above the move quantity is arithmetic the compiler cannot produce.
        return block.reservedQty <= block.qty
    end,
}

-- A caged battle pet auctions as the Pet Cage item, so `battlePetSpeciesID` beside any
-- other key names a pet that key cannot be. A variant with no `itemKey` claims nothing
-- (the wire's own reading).
local function workflowVariantAgrees(block)
    local variant = block.variant
    if type(variant) ~= "table" or variant.battlePetSpeciesID == nil then return true end
    if block.itemKey == nil then return true end
    return block.itemKey == WORKFLOW_BATTLE_PET_CAGE_KEY
end

-- Gate 6, whole: the block walked to a bounded depth, every field's type, range
-- and byte bound, every array within its mirror, every money leaf attributed --
-- and then the kind's own cross-field rules.
local function validateWorkflowActionBlock(kind, block, ceiling)
    local fields = WORKFLOW_ACTION_FIELDS[kind]
    if type(fields) ~= "table" or type(block) ~= "table" then return false end
    local legend = block.srcs
    if legend == nil then
        legend = {}
    elseif type(legend) ~= "table" then
        return false
    end
    for key, value in pairs(block) do
        if key ~= "kind" and key ~= "srcs" then
            local spec = fields[key]
            if not spec then return false end
            if not validateWorkflowValue(value, spec, legend, ceiling, 1) then return false end
        end
    end
    for key, spec in pairs(fields) do
        if spec.req and block[key] == nil then return false end
    end
    if not workflowVariantAgrees(block) then return false end
    local rule = WORKFLOW_ACTION_RULES[kind]
    return not rule or rule(block) == true
end

-- Gate 6b: `durationCode` resolution, `post` only. The duration enum is a recorded
-- source conflict (PostAuction documents 2/8/24 h; StartAuction and
-- C_AuctionHouse.PostItem 12/24/48 h), so the client's own table is read first and the
-- RESOLVED HOURS are what a confirmation shows:
--   1. AUCTION_DURATION_ONE/_TWO/_THREE, the client's localized strings (the hours are
--      the leading number);
--   2. BBB.AUCTION_DURATIONS[generation], by the runtime generation verdict, which has a
--      `modern` row only (12/24/48 on every modern house).
-- Both failing is `client_refused`: the family is supported, one lookup is missing.
local WORKFLOW_DURATION_BAND = { short = 1, medium = 2, long = 3 }
local WORKFLOW_LEGACY_DURATION_GLOBALS = {
    "AUCTION_DURATION_ONE", "AUCTION_DURATION_TWO", "AUCTION_DURATION_THREE",
}

local function workflowDurationHours(self, code)
    local band = WORKFLOW_DURATION_BAND[code]
    if not band then return nil end

    local legacy = _G[WORKFLOW_LEGACY_DURATION_GLOBALS[band]]
    if type(legacy) == "string" then
        local hours = tonumber(legacy:match("%d+"))
        if hours and hours > 0 then return hours end
    elseif type(legacy) == "number" and legacy > 0 then
        return legacy
    end

    local shipped = BBB.AUCTION_DURATIONS
    if type(shipped) == "table" and type(self.AuctionGeneration) == "function" then
        local ok, generation = pcall(self.AuctionGeneration, self)
        if ok and type(generation) == "string" then
            local row = shipped[generation]
            if type(row) == "table" and type(row[code]) == "number" and row[code] > 0 then
                return row[code]
            end
        end
    end
    return nil
end

-- A bounded deep copy, the ONLY thing that leaves the side table: a caller may mutate
-- its snapshot freely. `maxDepth` is a parameter because an action block's deepest
-- path (capped at the walk's six) and the logistics block's (seven) differ.
local function copyWorkflowAction(node, depth, maxDepth)
    maxDepth = maxDepth or MAX_WORKFLOW_ACTION_DEPTH
    if depth > maxDepth then return nil end
    local out = {}
    for key, value in pairs(node) do
        if type(value) == "table" then
            out[key] = copyWorkflowAction(value, depth + 1, maxDepth)
        else
            out[key] = value
        end
    end
    return out
end

-- Is the family's window open (gate 5)? Any candidate frame shown answers yes;
-- an absent global, a frame that answers nothing, or a raise all read as CLOSED.
local function workflowFrameOpen(family)
    local candidates = WORKFLOW_ACTION_FRAMES[family]
    if not candidates then return true end
    for _, name in ipairs(candidates) do
        local frame = _G[name]
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            if ok and shown then return true end
        end
    end
    return false
end

-- ── One realm, two spellings ────────────────────────────────────────────────
-- Every identity key runs through GetUploadRealmName, which strips spaces, hyphens and
-- periods ("ClassicBetaPvP2"), while the website composes task scopes and region-
-- character keys from the DISPLAY spelling ("Classic Beta PvP 2"; economyScopeSet.ts).
-- So the display reading is accepted as an ADDITIONAL reading beside the normalized
-- one, the shape gate 4 takes for the market/data key pair; published here so the
-- auction adapters share one resolver.

-- The realm as the client spells it, or nil (re-checked here: a scoped copy of the
-- addon table may lack GetDisplayRealmName's guarantees).
local function displayRealmSpelling(self)
    local ok, realm = pcall(self.GetDisplayRealmName, self)
    if not ok or type(realm) ~= "string" or realm:match("^%s*$") then return nil end
    return realm
end

-- `<DisplayRealm>-<Faction>`: the market key in the site's spelling, or nil when
-- this client cannot answer either half.
local function displayMarketKey(self)
    local realm = displayRealmSpelling(self)
    if not realm then return nil end
    local ok, faction = pcall(self.GetFactionKey, self)
    if not ok or type(faction) ~= "string" or faction == "" then return nil end
    return realm .. "-" .. faction
end

--- Does `scopeValue` name this character's market in the client's own spelling of the
--- realm? Published for AHPost's queue build, whose realm gate must accept exactly the
--- readings gate 4 accepts. A predicate, not a key accessor.
function BBB:MatchesDisplayRealmScope(scopeValue)
    if type(scopeValue) ~= "string" or scopeValue == "" then return false end
    return displayMarketKey(self) == scopeValue
end

-- `<REGION>:<Name>-<DisplayRealm>-<Faction>`, or nil: the NORMALIZED key (built by its
-- own accessor, which answers every identity question) with only its realm segment
-- re-spelled, so an unresolved identity still refuses and the two cannot drift.
local function displayCharacterKey(self, normalized)
    local realmOk, realm = pcall(self.GetUploadRealmName, self)
    local factionOk, faction = pcall(self.GetUploadFaction, self)
    if not realmOk or type(realm) ~= "string" or realm == "" then return nil end
    if not factionOk or type(faction) ~= "string" or faction == "" then return nil end
    local display = displayRealmSpelling(self)
    if not display then return nil end
    local tail = "-" .. realm .. "-" .. faction
    -- Anything but the normalized tail is a constructor this does not mirror: refuse
    -- rather than re-spell the name.
    if #normalized <= #tail or normalized:sub(-#tail) ~= tail then return nil end
    return normalized:sub(1, #normalized - #tail) .. "-" .. display .. "-" .. faction
end

--- Does `candidate` name THIS character, in either spelling of its realm? An identity
--- this client cannot resolve refuses, as an exact-match comparison would.
function BBB:MatchesPlayerRegionCharacterKey(candidate)
    if type(candidate) ~= "string" or candidate == "" then return false end
    local ok, normalized = pcall(self.GetPlayerRegionCharacterKey, self)
    if not ok or type(normalized) ~= "string" or normalized == "" then return false end
    if candidate == normalized then return true end
    return candidate == displayCharacterKey(self, normalized)
end

-- ── The four scope kinds a task can carry ───────────────────────────────────
-- The wire's WorkflowTaskScope is `account`, `game_version`, `realm_faction` and
-- `character` (`assignedCharacter` only on a character scope). One predicate answers
-- all four, so the choke, the adapters' revalidations and the render-time filters
-- agree.

-- `<Realm>-<Faction>` against this client's market in three readings: the market key,
-- the data key (the bare realm on Retail) and the display spelling.
local function realmFactionScopeMatches(self, value)
    if type(value) ~= "string" or value == "" then return false end
    -- The known-realm keys where IdentityRepair.lua supplies them: with no realm known they
    -- answer nil, where GetMarketKey and GetRealmKey would answer the placeholder's key.
    local marketOf = type(self.KnownMarketKey) == "function" and self.KnownMarketKey
        or self.GetMarketKey
    local realmOf = type(self.KnownRealmKey) == "function" and self.KnownRealmKey
        or self.GetRealmKey
    local marketOk, marketKey = pcall(marketOf, self)
    if marketOk and marketKey ~= nil and marketKey == value then return true end
    local realmOk, realmKey = pcall(realmOf, self)
    if realmOk and realmKey ~= nil and realmKey == value then return true end
    local displayKey = displayMarketKey(self)
    return displayKey ~= nil and displayKey == value
end

local CHARACTER_SCOPE_REGIONS = { US = true, EU = true, KR = true, TW = true }
local CHARACTER_SCOPE_FACTIONS = { Alliance = true, Horde = true, Neutral = true }

-- A character scope `<REGION>:<Name>-<Realm>-<Faction>` split into region, name and the
-- `<Realm>-<Faction>` remainder, or nil. The backend's grammar: the first `:` ends the
-- region; a name carries no hyphen (a Forever first and last name join with a space),
-- so the first hyphen ends it; the faction is the last hyphen's tail.
local function parseCharacterScope(value)
    if type(value) ~= "string" then return nil end
    local region, rest = value:match("^(%u%u):(.+)$")
    if not region or not CHARACTER_SCOPE_REGIONS[region] then return nil end
    local name, realmFaction = rest:match("^([^%-]+)%-(.+)$")
    if not name then return nil end
    local realm, faction = realmFaction:match("^(.+)%-(%a+)$")
    if not realm or not CHARACTER_SCOPE_FACTIONS[faction] then return nil end
    return region, name, realmFaction
end

-- true, or false and the axis that refused: "realm" (another region or market, or a
-- value this build cannot parse) or "character" (this market, another name).
local function characterScopeMatches(self, value)
    local region, name, realmFaction = parseCharacterScope(value)
    if not region then return false, "realm" end
    -- The addon's own UPLOAD region, base code: never the display fallback, so a
    -- client that cannot resolve its region has no key to compare and refuses.
    local regionOk, own = pcall(self.GetCharacterRegion, self)
    if not regionOk or own ~= region then return false, "realm" end
    if not realmFactionScopeMatches(self, realmFaction) then return false, "realm" end
    local nameOk, player = pcall(self.GetPlayerName, self)
    if not nameOk or type(player) ~= "string" or player ~= name then
        return false, "character"
    end
    return true
end

-- The game-version half of a compiled scope, in the wire's own vocabulary
-- (`WORKFLOW_SCOPE_GAME_VERSIONS`, position for position with `WORKFLOW_FLAVORS`),
-- which is NOT the addon's pool slug: MoP is `mop-classic` there, TBC `tbc-classic`
-- and Season of Discovery `sod-classic`.
local WORKFLOW_SCOPE_GAME_VERSION_BY_FLAVOR = {
    mainline = "retail", mists = "mop-classic", tbc = "tbc-classic",
    sod = "sod-classic", classic_era = "classic_era", wrath = "wrath",
    cata = "cata", forever = "forever",
}

-- This client's game-version scope value, or nil, read through Ledger.lua's
-- UploadFlavorAndRegion, the one translation into the wire's flavour vocabulary.
local function ownScopeGameVersion(self)
    if type(self.UploadFlavorAndRegion) ~= "function" then return nil end
    local ok, flavor = pcall(self.UploadFlavorAndRegion, self)
    if not ok then return nil end
    return WORKFLOW_SCOPE_GAME_VERSION_BY_FLAVOR[flavor]
end

--- This client's value for a `game_version` task scope, or nil when the client
--- cannot be placed. Published so a refusal can show the value it compared against.
function BBB:WorkflowScopeGameVersion()
    return ownScopeGameVersion(self)
end

--- Does a task scoped (`scopeKind`, `scopeValue`) belong on THIS client? true, or false
--- and the axis that refused: "realm", "character", "game_version" or "scope" (an
--- unknown scope kind, which may belong to another realm). `assignedCharacter` is the
--- caller's second question.
--- `scopeGameVersion` (the version the plan compiled the task for) is checked first
--- whatever the kind: realm names repeat across game versions (Mankrik, Pagle) and the
--- helper writes one account plan into every install. A plan without it compares as
--- before.
function BBB:MatchesWorkflowScope(scopeKind, scopeValue, scopeGameVersion)
    if scopeGameVersion ~= nil then
        local own = ownScopeGameVersion(self)
        if own == nil or own ~= scopeGameVersion then return false, "game_version" end
    end
    if scopeKind == "account" then return true end
    if scopeKind == "realm_faction" then
        if realmFactionScopeMatches(self, scopeValue) then return true end
        return false, "realm"
    end
    if scopeKind == "character" then return characterScopeMatches(self, scopeValue) end
    if scopeKind == "game_version" then
        local own = ownScopeGameVersion(self)
        if own ~= nil and own == scopeValue then return true end
        return false, "game_version"
    end
    return false, "scope"
end

-- The adapter family a task kind routes to, from the registry's `kinds` map; `vendor`
-- routes to two, picked by the block's `direction` (anything else names neither).
local function workflowActionFamily(self, kind, block)
    if kind == "vendor" then
        local direction = type(block) == "table" and block.direction or nil
        if direction == "sell" then return "vendor_sell" end
        if direction == "buy" then return "vendor_buy" end
        return nil
    end
    if type(self.ActionFamiliesForKind) ~= "function" then return nil end
    local ok, families = pcall(self.ActionFamiliesForKind, self, kind)
    if not ok or type(families) ~= "table" then return nil end
    return families[1]
end

-- A task's block and its record in the resident plan, or nil for either. The ONE
-- index of the side table: the choke below and the identity half it shares its
-- block with (`WorkflowTaskIdentity`) both read it through here.
local function workflowTaskEntry(plan, taskUid)
    local block = workflowActionBlocks[taskUid]
    for _, candidate in ipairs(plan.tasks) do
        if candidate.taskUid == taskUid then return block, candidate end
    end
    return block, nil
end

-- Gate 6, memoized per task while the plan is resident, so the action block and its
-- identity half share one verdict.
local function workflowActionShapeOk(plan, record, block, taskUid)
    local verdict = workflowActionVerdicts[taskUid]
    if verdict == nil then
        local ceiling = WORKFLOW_MAX_TASK_MONEY_COPPER
        local echoed = plan.limits and plan.limits.maxTaskMoneyCopper
        if type(echoed) == "number" and echoed < ceiling then ceiling = echoed end
        verdict = validateWorkflowActionBlock(record.kind, block, ceiling) and "ok" or "failed"
        workflowActionVerdicts[taskUid] = verdict
    end
    return verdict == "ok"
end

-- The validated `action` block for `taskUid`, as a fresh per-call copy, once every gate
-- passes, plus the adapter family; or nil and the `task_blocked` reason. Gate 1 runs
-- first (no task without a plan); combat and the generation latch still precede every
-- adapter, scope and shape question.
--   1  no readable plan (absent, another account's,       plan_stale
--      expired, clockless)
--      or the task past its own `validUntil`
--   0  a secure-attribute family in combat lockdown       in_combat
--   0b an auction family with no settled generation       wrong_generation
--   2  the family's kill switch is off                    adapter_disabled
--   3  the capability probe refuses the family here       adapter_unsupported
--   4  the task's scope is another market, region or      wrong_realm
--      game version, or a scope this build cannot read,
--      or an auction task at a neutral auction house
--      its character scope or assignedCharacter names     wrong_character
--      another character
--   5  the window the family's call needs is shut         house_closed
--   6  the block fails deep validation                    validation_failed
--   6b `durationCode` resolves against no client source   client_refused
-- Gate 4's neutral-house half answers a fourth value, `nil, "wrong_realm", nil,
-- "neutral_house"`, so a surface can say the house is neutral
-- (WorkflowNeutralHouseText) rather than that the task belongs elsewhere. Gate 3's
-- `adapter_unsupported` answers the capability probe's own word (BBB.ACTION_REASONS) as
-- its fourth value.
function BBB:WorkflowActionTask(taskUid)
    if type(taskUid) ~= "string" then return refuseAction("validation_failed") end

    local plan = currentWorkflowPlan(self)
    if not plan then return refuseAction("plan_stale") end

    local block, record = workflowTaskEntry(plan, taskUid)

    if block == nil then
        -- A row in the plan with no block is a note kind (which forbids one); a uid
        -- not in the plan was refused at accept or belongs to another plan.
        if record then return refuseAction("schema_unsupported") end
        return refuseAction("validation_failed")
    end
    -- Unreachable: record and block are appended together; refused, not asserted.
    if not record then return refuseAction("validation_failed") end

    -- Gate 1, the task's own half: past its own `validUntil` a task is stale whatever
    -- the plan's window; an unanswering clock is stale too.
    if record.validUntil ~= nil then
        local now = self:ServerNow()
        if type(now) ~= "number" or now ~= now or now >= record.validUntil then
            return refuseAction("plan_stale")
        end
    end

    local family = workflowActionFamily(self, record.kind, block)
    if not family then return refuseAction("validation_failed") end

    -- Gate 0, only for the families that write attributes: a container path cannot in
    -- lockdown, while an ordinary hardware OnClick is unaffected. An unreadable
    -- predicate is a fight ("closed"). Actions.lua loads after this file, so the kit is
    -- read at call time.
    if WORKFLOW_ACTION_EXECUTION_MODELS[family] == "secure_attribute"
        and BBB.ActionKit.inCombat("closed") then
        return refuseAction("in_combat")
    end

    -- Gate 0b: the sole discriminator, whose deprecation latch answers `modern` however
    -- the raw globals read; `unknown` (both or neither namespace) disarms every auction
    -- family with a specific visible reason.
    if WORKFLOW_AH_FAMILIES[family] then
        local generation
        if type(self.AuctionGeneration) == "function" then
            local ok, verdict = pcall(self.AuctionGeneration, self)
            if ok then generation = verdict end
        end
        if generation ~= "legacy" and generation ~= "modern" then
            return refuseAction("wrong_generation")
        end
    end

    -- Gate 2: one family per kind, so one lookup answers all three switch votes.
    if type(self.ActionFamilyEnabled) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local enabledOk, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not enabledOk or enabled ~= true then return refuseAction("adapter_disabled") end

    -- Gate 3: the capability probe. A registry reason the wire has a word for keeps it;
    -- everything else is `adapter_unsupported`, with the probe's own word as the fourth
    -- answer, so a surface can tell a refusal latched this session from an absent API.
    if type(self.DescribeAction) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local describeOk, describe = pcall(self.DescribeAction, self, family)
    if not describeOk or type(describe) ~= "table" then
        return refuseAction("adapter_unsupported")
    end
    if describe.available ~= true then
        local reason = describe.reason
        if reason == "generation_mismatch" then return refuseAction("wrong_generation") end
        if reason == "frame_closed" then return refuseAction("house_closed") end
        if reason == "plan_absent" or reason == "plan_stale" then
            return refuseAction("plan_stale")
        end
        if reason == "kill_switch_off" then return refuseAction("adapter_disabled") end
        return nil, "adapter_unsupported", nil, type(reason) == "string" and reason or nil
    end

    -- Gate 4: the task's scope (MatchesWorkflowScope, all four kinds, a task compiled
    -- for another game version included) and then its assigned character. Fails closed
    -- on a scope this build cannot compare. A realm-faction key is accepted in three
    -- readings (the market key, the data key, the display spelling), since the site
    -- scopes `<Realm>-<Faction>` on every flavor while GetRealmKey drops the faction off
    -- Classic. This market and another character is `wrong_character`.
    local scopeOk, inScope, axis = pcall(self.MatchesWorkflowScope, self,
        record.scopeKind, record.scopeValue, record.scopeGameVersion)
    if not scopeOk or inScope ~= true then
        return refuseAction(scopeOk and axis == "character" and "wrong_character"
            or "wrong_realm")
    end
    if record.assignedCharacter ~= nil then
        local nameOk, name = pcall(self.GetPlayerName, self)
        if not nameOk or type(name) ~= "string" or name ~= record.assignedCharacter then
            return refuseAction("wrong_character")
        end
    end
    -- A neutral goblin house (Booty Bay, Gadgetzan, Everlook) is not the market any task
    -- is scoped to (a task names a faction market), so an auction task there would post,
    -- buy or cancel against the wrong market. Only a POSITIVE reading
    -- (BBB:IsNeutralAuctionHouse) refuses; absent or raising does not.
    if WORKFLOW_AH_FAMILIES[family] and type(self.IsNeutralAuctionHouse) == "function" then
        local neutralOk, neutral = pcall(self.IsNeutralAuctionHouse, self)
        if neutralOk and neutral == true then
            return nil, "wrong_realm", nil, "neutral_house"
        end
    end

    -- Gate 5.
    if not workflowFrameOpen(family) then return refuseAction("house_closed") end

    -- Gate 6, memoized (`workflowActionShapeOk`).
    if not workflowActionShapeOk(plan, record, block, taskUid) then
        return refuseAction("validation_failed")
    end

    -- Gate 6b.
    if record.kind == "post" and workflowDurationHours(self, block.durationCode) == nil then
        return refuseAction("client_refused")
    end

    return copyWorkflowAction(block, 1), nil, family
end

--- The sentence for the choke's neutral-house refusal, shared by the post row, the
--- auctioning bar and the buy lane. Resolved at call time.
function BBB:WorkflowNeutralHouseText()
    return BBB.LocaleLabel("AH_TASK_NEUTRAL_HOUSE",
        "this auction house is a neutral one; the task is for your faction's house")
end

--- The resolved posting duration in HOURS for a semantic `durationCode`, or nil
--- where no client source answers. Published so a confirmation surface renders
--- the same number gate 6b resolved rather than resolving a second one.
function BBB:WorkflowActionDurationHours(code)
    return workflowDurationHours(self, code)
end

-- ── A task's identity half, readable with its window shut ────────────────────
-- WHAT A ROW IS, without what it may DO: the item, quantity, recipient or recipe, so a
-- list painted while the family's window is shut or the craft family is latched can
-- still describe its rows. Answered under gate 1 (a readable plan) and gate 6 (the
-- block validated) only; it arms nothing, and every press still goes through
-- WorkflowActionTask. NO MONEY, BY SHAPE: the answer is built from a closed list of
-- identity fields, so no money leaf at any depth has a path out.
local WORKFLOW_IDENTITY = {
    -- Scalars, copied as they are.
    fields = { "itemKey", "qty", "direction", "recipient", "from", "to", "method",
        "moveUid", "outputItemKey", "outputQtyPerCraft", "coverageIncomplete" },
    -- The recipe object, and the two lists of objects, each cut to the keys named.
    recipe = { "spellId", "profession" },
    lists = { reagents = { "k", "q", "o", "s", "ql" }, items = { "k", "q" } },
}

function WORKFLOW_IDENTITY.pick(node, keys)
    local out = {}
    for _, key in ipairs(keys) do
        local value = node[key]
        if value ~= nil and type(value) ~= "table" then out[key] = value end
    end
    return out
end

--- A plan task's IDENTITY: `{ kind, itemKey?, qty?, direction?, recipient?, from?,
--- to?, method?, moveUid?, outputItemKey?, outputQtyPerCraft?, coverageIncomplete?,
--- recipe? = { spellId?, profession? }, reagents? = { { k, q, o?, s?, ql? } },
--- items? = { { k, q? } } }` — or nil where the plan is unreadable, the task carries no
--- action block, or its block failed validation. A fresh copy per call, with no money
--- key at any depth, answered whatever the task's window, scope or family switch say.
function BBB:WorkflowTaskIdentity(taskUid)
    if type(taskUid) ~= "string" then return nil end
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    local block, record = workflowTaskEntry(plan, taskUid)
    if block == nil or record == nil then return nil end
    if not workflowActionShapeOk(plan, record, block, taskUid) then return nil end
    local out = WORKFLOW_IDENTITY.pick(block, WORKFLOW_IDENTITY.fields)
    out.kind = record.kind
    if type(block.recipe) == "table" then
        out.recipe = WORKFLOW_IDENTITY.pick(block.recipe, WORKFLOW_IDENTITY.recipe)
    end
    for name, keys in pairs(WORKFLOW_IDENTITY.lists) do
        local list = block[name]
        if type(list) == "table" then
            local copy = {}
            for index = 1, #list do
                local entry = list[index]
                copy[index] = type(entry) == "table" and WORKFLOW_IDENTITY.pick(entry, keys)
                    or {}
            end
            out[name] = copy
        end
    end
    return out
end

--- A LOCAL action block (built in game from the player's own list, rule or bag row, not
--- read from a plan) held to every plan-choke gate that is not ABOUT the plan. Returns
--- a fresh deep copy of the validated block, nil and `family`; or nil and the
--- `task_blocked` reason.
---   0   a secure-attribute family in combat lockdown           in_combat
---   0b  an auction family with no settled house generation     wrong_generation
---   2   the family's kill switch is off                        adapter_disabled
---   3   the capability probe refuses the family here           adapter_unsupported
---                                                              (or its own word)
---   5   the window the family's call needs is shut             house_closed
---   6   the block fails deep validation under the ceiling      validation_failed
---       (WORKFLOW_MAX_TASK_MONEY_COPPER; no plan echo to lower it)
---   6b  a post's `durationCode` resolves against no source     client_refused
--- No gate 1 (no plan) and no gate 4 (built on this character from this client's own
--- reads, which is the scope by construction). It never touches the plan's blocks or
--- memo. The block is validated as the task kind the registry routes `family` from;
--- money leaves are the plan's attributed shape against the block's own `srcs` legend.
function BBB:LocalActionTask(family, block)
    if type(family) ~= "string" or type(block) ~= "table" then
        return refuseAction("validation_failed")
    end
    local families = BBB.ACTION_FAMILIES
    local declared = type(families) == "table" and families[family] or nil
    local kinds = type(declared) == "table" and declared.kinds or nil
    local kind = type(kinds) == "table" and kinds[1] or nil
    if type(kind) ~= "string" or WORKFLOW_ACTION_FIELDS[kind] == nil then
        return refuseAction("validation_failed")
    end
    -- The one kind that routes to two families picks between them on the block's
    -- own `direction`; a block offered under the other family is refused on shape.
    if workflowActionFamily(self, kind, block) ~= family then
        return refuseAction("validation_failed")
    end

    -- Gate 0.
    if WORKFLOW_ACTION_EXECUTION_MODELS[family] == "secure_attribute"
        and BBB.ActionKit.inCombat("closed") then
        return refuseAction("in_combat")
    end

    -- Gate 0b.
    if WORKFLOW_AH_FAMILIES[family] then
        local generation
        if type(self.AuctionGeneration) == "function" then
            local ok, verdict = pcall(self.AuctionGeneration, self)
            if ok then generation = verdict end
        end
        if generation ~= "legacy" and generation ~= "modern" then
            return refuseAction("wrong_generation")
        end
    end

    -- Gate 2.
    if type(self.ActionFamilyEnabled) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local enabledOk, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not enabledOk or enabled ~= true then return refuseAction("adapter_disabled") end

    -- Gate 3, mapped as the plan choke maps it minus the two plan words (a local block
    -- has no plan to be absent or stale).
    if type(self.DescribeAction) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local describeOk, describe = pcall(self.DescribeAction, self, family)
    if not describeOk or type(describe) ~= "table" then
        return refuseAction("adapter_unsupported")
    end
    if describe.available ~= true then
        local reason = describe.reason
        if reason == "generation_mismatch" then return refuseAction("wrong_generation") end
        if reason == "frame_closed" then return refuseAction("house_closed") end
        if reason == "kill_switch_off" then return refuseAction("adapter_disabled") end
        return refuseAction("adapter_unsupported")
    end

    -- Gate 5.
    if not workflowFrameOpen(family) then return refuseAction("house_closed") end

    -- Gate 6. Not memoized: a local block has no uid to key a verdict by, and the
    -- surface rebuilds it on every edit.
    if not validateWorkflowActionBlock(kind, block, WORKFLOW_MAX_TASK_MONEY_COPPER) then
        return refuseAction("validation_failed")
    end

    -- Gate 6b.
    if kind == "post" and workflowDurationHours(self, block.durationCode) == nil then
        return refuseAction("client_refused")
    end

    return copyWorkflowAction(block, 1), nil, family
end

--- The readable plan's `logistics` block as a fresh per-call copy, or nil (also below
--- schema 3). Read through currentWorkflowPlan like the other accessors, so an expired
--- plan has no logistics either. The RAW admitted block: only its envelope was checked
--- at accept, and Logistics.lua's LogisticsAdmitSections validates each entry,
--- counting what it drops. Copied with this block's own depth cap (seven, a move's own
--- refusal); anything nested deeper comes back nil and is dropped by the reader.
function BBB:WorkflowLogistics()
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    if type(plan.logistics) ~= "table" then return nil end
    return copyWorkflowAction(plan.logistics, 1, MAX_WORKFLOW_LOGISTICS_DEPTH)
end

-- ═══════════════════════════════════════════════════════════════════════════
-- THE CROSS-CUTTING RULES
-- ═══════════════════════════════════════════════════════════════════════════
-- The choke answers "may this task arm at all"; these four answer questions that span
-- EVERY lane, kept here so eight families cannot implement one rule eight ways:
--   1. The targeted-search budget: sixty searches per auction-house VISIT, shared by
--      every lane, lowered by the plan's maxTargetedSearchesPerVisit echo, on every
--      client but Retail and WoW Forever, where no count of searches ends a visit
--      (Constants.lua `AHVisitUncounted`). A scan in flight outranks every targeted
--      search on every client; exhaustion is `throttled` plus one printed sentence; NO
--      TIMER RETRIES (reopening the house is the next event).
--   2. The ADDON_ACTION_* correlation. Both events fire for ANY addon's violation,
--      carry the addon and function, and arrive with no correlation to a call, so a
--      pending-action token is set immediately before the protected call and cleared
--      on the next frame; an event is attributed only when it names this addon while
--      the token is live. Everything else reads `unknown`.
--   3. The generation verdict, consumed and never re-derived, the client's deprecation
--      latch final. An arm made under one generation stops holding when it moves
--      (`wrong_generation`).
--   4. The cancel-scan cursor: a sweep can end short of its last item (200 items cannot
--      finish in a sixty-search visit, and on any client a Stop or the house closing
--      ends one), so a resume point is kept as CLIENT state, generation-scoped, keyed by
--      the resident plan's sequence, bounded by the action-task ceiling, dropped when the
--      sequence advances.
-- None of this reads the action side table: WorkflowActionTask stays its only reader.

-- The task_blocked words THESE rules can emit, a second subset of the wire's closed set,
-- kept apart from WORKFLOW_ACTION_BLOCK_REASONS (eligibility answers) because these name
-- facts only a spend, a client refusal or a moved verdict produces. `wrong_generation`
-- is in both: the choke refuses an unsettled generation, these rules a moved one.
BBB.WORKFLOW_RULE_BLOCK_REASONS = {
    "throttled", "wrong_generation", "action_forbidden", "action_blocked",
}

-- ── Rule 1: the targeted-search budget ──────────────────────────────────────
-- The wire's ECONOMY_MAX_TARGETED_SEARCHES_PER_VISIT: legacy has ONE shared query slot,
-- so sixty legacy queries is a minute of slot occupancy per visit against the sweep that
-- earns the realm's price grant. On Retail and WoW Forever the client's own gate and the
-- coordinator's rolling window pace every search, so no allowance binds there.
local WORKFLOW_SEARCH_BUDGET_DEFAULT = 60

-- Whether the exhaustion sentence was said for the current spend; cleared when the
-- budget has room again (AUCTION_HOUSE_SHOW resets the coordinator's counter), so once
-- per visit.
local workflowSearchAnnounced = false

-- The resident plan's echo of a config ceiling, or nil. A local, so the plan choke keeps
-- exactly the accessors the enumeration guard counts.
local function workflowPlanCeiling(self, name)
    local plan = currentWorkflowPlan(self)
    local limits = plan and plan.limits
    local value = limits and limits[name]
    if type(value) == "number" and value >= 0 then return value end
    return nil
end

-- The coordinator's visit counter, read at call time (AHCoordinator.lua loads after
-- this file); without it nothing has been spent. The third answer: the coordinator
-- answered and named no ceiling, so no allowance binds on this client. An absent or
-- raising reader is not that answer.
local function workflowSearchSpend(self)
    if type(self.AHVisitSearchBudget) ~= "function" then return nil, nil, false end
    local ok, spent, ceiling = pcall(self.AHVisitSearchBudget, self)
    if not ok then return nil, nil, false end
    local unbound = ceiling == nil
    if type(spent) ~= "number" then spent = nil end
    if type(ceiling) ~= "number" then ceiling = nil end
    return spent, ceiling, unbound
end

-- Is the contribution sweep holding the slot? Where no scanner is loaded this reads as
-- false rather than raising.
local function workflowScanInFlight(self)
    if type(self.GetScanProgress) ~= "function" then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    if not ok or type(progress) ~= "table" then return false end
    return progress.running == true
end

-- This visit's targeted-search budget: spent, the shared ceiling (the coordinator's or
-- the plan's echo, the lower wins) and what is left; where no allowance binds, the spend
-- and two nils.
function BBB:WorkflowSearchBudget()
    local spent, hostCeiling, unbound = workflowSearchSpend(self)
    if unbound then
        spent = spent or 0
        if spent < 0 then spent = 0 end
        return spent, nil, nil
    end
    local ceiling = WORKFLOW_SEARCH_BUDGET_DEFAULT
    if type(hostCeiling) == "number" and hostCeiling >= 0 then ceiling = hostCeiling end
    local echoed = workflowPlanCeiling(self, "maxTargetedSearchesPerVisit")
    if echoed ~= nil and echoed < ceiling then ceiling = echoed end
    spent = spent or 0
    if spent < 0 then spent = 0 end
    local remaining = ceiling - spent
    if remaining < 0 then remaining = 0 end
    return spent, ceiling, remaining
end

-- May a lane spend one targeted search now? Two refusals, one word: a sweep in flight
-- is contention (the budget is untouched), an exhausted budget ends the visit and is
-- said once. Neither arms a timer: reopening the auction house restores the budget.
-- Where no allowance binds only the sweep refuses. Answers whether a search is allowed,
-- and `throttled` where it is not.
function BBB:WorkflowSearchAllowed()
    if workflowScanInFlight(self) then return false, "throttled" end
    local spent, ceiling, remaining = self:WorkflowSearchBudget()
    if remaining == nil or remaining > 0 then
        workflowSearchAnnounced = false
        return true, nil
    end
    if not workflowSearchAnnounced then
        workflowSearchAnnounced = true
        if type(self.Print) == "function" then
            pcall(self.Print, self, BBB.FormatLabel("CMD_TASKS_SEARCH_BUDGET_SPENT",
                "No auction house searches left this visit (%d of %d); reopen it to search again.",
                spent, ceiling))
        end
    end
    return false, "throttled"
end

-- ── Rule 2: the `ADDON_ACTION_*` correlation ────────────────────────────────
-- Which event carries which client fact, kept apart because "not right now" and
-- "tainted code may not, ever" lead the player to different actions.
local WORKFLOW_REFUSAL_EVENTS = {
    ADDON_ACTION_BLOCKED = "action_blocked",
    ADDON_ACTION_FORBIDDEN = "action_forbidden",
}
local WORKFLOW_REFUSAL_EVENT_ORDER = {
    "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
}

-- The tie-break in frame-clock seconds, the secondary half of attribution: on a client
-- with no timer facility the token cannot be cleared on the next frame, so a refusal
-- minutes later is not read as the current call's. No clock falls back to liveness.
local WORKFLOW_REFUSAL_WINDOW = 1

local workflowActionToken = nil
local workflowRefusalChannel = nil

-- Is this payload naming US? Equality, never a prefix (BootyBayBrokerInventoryExport is
-- a real sibling addon), and case-folded, because the client publishes no contract for
-- the form and a miss would fall through to `unknown` silently.
local function workflowOwnAddon(name)
    if type(name) ~= "string" then return false end
    local trimmed = name:match("^%s*(.-)%s*$")
    if trimmed == ADDON_NAME then return true end
    return trimmed:lower() == ADDON_NAME:lower()
end

-- The blocked call's bare name. The client reports the function's own name and
-- nothing says whether it carries its namespace (`Probe.lua` records the triple
-- verbatim without asserting a form), so both spellings normalise to the same
-- token and an adapter may arm with either.
local function workflowCallName(value)
    if type(value) ~= "string" then return nil end
    local trimmed = value:match("^%s*(.-)%s*$")
    if trimmed == "" then return nil end
    return trimmed:match("([%w_]+)$")
end

local function workflowFrameClock()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" then return value end
    return nil
end

local function workflowTokenInWindow(token)
    local at = token.at
    if type(at) ~= "number" then return true end
    local now = workflowFrameClock()
    if now == nil then return true end
    return (now - at) <= WORKFLOW_REFUSAL_WINDOW
end

-- Arm the session's refusal listener; idempotent, never raises. Through the Collectors
-- fan-out at priority 10 (a bare RegisterEvent would replace another module's
-- callback), one pcall per event (RegisterEvent raises on an unpublished event).
-- Answers `{ [event] = "armed"|"unknown" }`, or nil with no fan-out to register through.
function BBB:ArmWorkflowRefusalChannel()
    if workflowRefusalChannel then return workflowRefusalChannel end
    if type(self.AddEventListener) ~= "function" then return nil end
    local armed = {}
    for _, event in ipairs(WORKFLOW_REFUSAL_EVENT_ORDER) do
        local ok = pcall(self.AddEventListener, self, event,
            "OnWorkflowActionRefusal", 10)
        armed[event] = ok and "armed" or "unknown"
    end
    workflowRefusalChannel = armed
    return armed
end

-- Set the pending-action token immediately before a protected call. One token is live
-- at a time (one click, one call), cleared on the next frame where a timer facility
-- exists. `call` is the client function in either spelling; the caller keeps the token
-- to ask afterwards whether the client refused THIS call.
function BBB:ArmWorkflowAction(taskUid, call)
    self:ArmWorkflowRefusalChannel()
    local token = {
        taskUid = type(taskUid) == "string" and taskUid or nil,
        call = workflowCallName(call),
        generation = self:WorkflowActionGeneration(),
        at = workflowFrameClock(),
        live = true,
    }
    workflowActionToken = token
    local timer = _G.C_Timer
    local after = type(timer) == "table" and timer.After or nil
    if type(after) == "function" then
        pcall(after, 0, function()
            token.live = false
            if workflowActionToken == token then workflowActionToken = nil end
        end)
    end
    return token
end

-- Clear a token by hand, for an adapter that knows its call is over before the
-- frame ends. Idempotent. Answers whether this token was the live one.
function BBB:DisarmWorkflowAction(token)
    if type(token) ~= "table" then return false end
    token.live = false
    if workflowActionToken == token then
        workflowActionToken = nil
        return true
    end
    return false
end

--- The fan-out handler. Records at most one refusal per token and acts on none.
function BBB:OnWorkflowActionRefusal(event, addonName, action)
    local word = WORKFLOW_REFUSAL_EVENTS[event]
    if not word then return end
    -- Another addon's violation never changes our verdict.
    if not workflowOwnAddon(addonName) then return end
    local token = workflowActionToken
    if type(token) ~= "table" or token.live ~= true
        or not workflowTokenInWindow(token) then
        return
    end
    local named = workflowCallName(action)
    if token.call ~= nil and named ~= nil and named ~= token.call then
        -- Our addon, our frame, another call: still not this one. Attributing it
        -- would convert a purchase that may have succeeded into a refusal.
        return
    end
    token.refusal = {
        reason = word,
        event = event,
        call = named,
        at = workflowFrameClock(),
    }
end

-- What the client said about the call the token `BBB:ArmWorkflowAction` returned
-- armed: the verdict `action_blocked`, `action_forbidden` or `unknown`, with
-- `{ event, call, at }` beside it for an attributed refusal.
function BBB:WorkflowActionRefusal(token)
    if type(token) ~= "table" then return "unknown", nil end
    local refusal = token.refusal
    if type(refusal) ~= "table" then return "unknown", nil end
    return refusal.reason, {
        event = refusal.event, call = refusal.call, at = refusal.at,
    }
end

-- ── Rule 3: the generation verdict, consumed and latched ────────────────────

-- The auction-house generation the action lanes act on, CONSUMED and never re-derived:
-- the coordinator's view (AHCoordinator.lua adds the session's deprecation latch, final
-- over every rung) where that file loads, else Constants.lua's AuctionGeneration
-- ladder. Answers `legacy`, `modern` or `unknown`, and which copy answered.
function BBB:WorkflowActionGeneration()
    if type(self.AHGeneration) == "function" then
        local ok, verdict = pcall(self.AHGeneration, self)
        if ok and type(verdict) == "string" then return verdict, "coordinator" end
    end
    if type(self.AuctionGeneration) == "function" then
        local ok, verdict = pcall(self.AuctionGeneration, self)
        if ok and type(verdict) == "string" then return verdict, "ladder" end
    end
    return "unknown", "unreadable"
end

-- Does an arm still describe this client? A task armed under `legacy` is refused with
-- `wrong_generation` once the client says the legacy script is not what the realm
-- runs. A token that recorded no verdict holds (absence is not a disagreement).
function BBB:WorkflowActionArmHolds(token)
    if type(token) ~= "table" then return false, nil end
    if token.generation == nil then return true, nil end
    if self:WorkflowActionGeneration() ~= token.generation then
        return false, "wrong_generation"
    end
    return true, nil
end

-- ── Rule 4: the cancel-scan cursor ──────────────────────────────────────────
-- `db.global.workflowScanCursor = { generation, sequences = { [planSequence] =
-- { [taskUid] = { nextIndex, lastVisitAt } } } }`. Exactly one sequence is resident:
-- an advance drops the table whole, which bounds the store by the action-task ceiling.
local MAX_WORKFLOW_SCAN_CURSOR_TASKS = MAX_WORKFLOW_ACTION_TASKS

-- The structural twin of the wire's ECONOMY_CANCEL_SCAN_MAX_ITEMS; the plan's
-- `limits.maxCancelScanItems` applies too and the lower wins.
local MAX_WORKFLOW_CANCEL_SCAN_ITEMS = 200

-- The scope token while the account generation is unreadable: zero is outside the
-- wire's positive-integer contract, so it never collides, and the store is dropped when
-- a real generation arrives.
local WORKFLOW_CURSOR_UNSCOPED = 0

-- The resident plan and its sequence when the uid names a task on it, or nil (no plan,
-- an expired plan, or a uid it does not carry has no worklist to resume).
local function workflowCursorScope(self, taskUid)
    if type(taskUid) ~= "string" then return nil end
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    local sequence = plan.planSequence
    if not validSafeInteger(sequence) then return nil end
    for _, task in ipairs(plan.tasks) do
        if task.taskUid == taskUid then return plan, sequence end
    end
    return nil
end

-- The cursor rows for `sequence`, dropping the whole table on a generation rotation or
-- a sequence change: a recompiled plan is a different worklist under the same uid. The
-- drop happens at the first touch after the advance, read or write, since no event
-- marks the advance.
local function workflowCursorRows(self, sequence)
    local store = self:GlobalTable("workflowScanCursor")
    if type(store) ~= "table" then return nil end
    local generation = self:CollectionGeneration() or WORKFLOW_CURSOR_UNSCOPED
    if store.generation ~= generation or type(store.sequences) ~= "table" then
        store.generation = generation
        store.sequences = {}
    end
    local rows = store.sequences[sequence]
    if type(rows) ~= "table" then
        store.sequences = {}
        rows = {}
        store.sequences[sequence] = rows
    end
    return rows
end

-- Where the sweep for `taskUid` resumes, and when it last ran: the next index --
-- 1 for an unvisited worklist, nil with no plan -- and the server clock at the
-- last advance.
function BBB:WorkflowScanCursor(taskUid)
    local plan, sequence = workflowCursorScope(self, taskUid)
    if not plan then return nil end
    local rows = workflowCursorRows(self, sequence)
    local row = rows and rows[taskUid]
    if type(row) ~= "table" or not validSafeInteger(row.nextIndex) then return 1, nil end
    local lastVisitAt = row.lastVisitAt
    return row.nextIndex, type(lastVisitAt) == "number" and lastVisitAt or nil
end

-- Record where the next visit resumes. Monotonic within a sequence (a lower index would
-- loop over the same head while later items stayed unreachable), except where a sweep
-- starts a new pass over a worklist it swept to the end (`restart`); a recompile restarts
-- as a new sequence. `nextIndex` runs 1..(items + 1), the ceiling meaning "swept".
-- Answers the recorded index, or nil and `plan_stale`, `out_of_range`, `regression`,
-- `cursor_full` or `unwritable`.
function BBB:AdvanceWorkflowScanCursor(taskUid, nextIndex, restart)
    local plan, sequence = workflowCursorScope(self, taskUid)
    if not plan then return nil, "plan_stale" end
    if not validSafeInteger(nextIndex) or nextIndex < 1 then
        return nil, "out_of_range"
    end
    local ceiling = MAX_WORKFLOW_CANCEL_SCAN_ITEMS
    local echoed = plan.limits and plan.limits.maxCancelScanItems
    if type(echoed) == "number" and echoed < ceiling then ceiling = echoed end
    if nextIndex > ceiling + 1 then return nil, "out_of_range" end
    local rows = workflowCursorRows(self, sequence)
    if not rows then return nil, "unwritable" end
    local row = rows[taskUid]
    if restart ~= true and type(row) == "table" and validSafeInteger(row.nextIndex)
        and nextIndex < row.nextIndex then
        return nil, "regression"
    end
    if type(row) ~= "table" then
        local held = 0
        for _ in pairs(rows) do held = held + 1 end
        if held >= MAX_WORKFLOW_SCAN_CURSOR_TASKS then return nil, "cursor_full" end
        row = {}
        rows[taskUid] = row
    end
    row.nextIndex = nextIndex
    row.lastVisitAt = self:ServerNow()
    return nextIndex, nil
end
