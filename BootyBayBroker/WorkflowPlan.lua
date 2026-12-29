-- The website's task list (the "plan"): how a delivered one is admitted and read, and whether one
-- of its tasks may run. It is not a price feature: never gate it on prices.

local ADDON_NAME, BBB = ...

-- The table `Bridge.lua` shares with this file, taken off `BBB` at load so no other addon finds it.
local planBridge = BBB._planBridge
BBB._planBridge = nil
local appInfoStore = planBridge.appInfoStore
local validExpiry = planBridge.validExpiry
local validSafeInteger = planBridge.validSafeInteger
-- How long a plan may last from generation to expiry: the week the website gives, plus an hour.
local MAX_PLAN_LEAD_SECONDS = planBridge.MAX_STAMP_LEAD_SECONDS
-- How far ahead of the realm's clock a plan's generation may lie: the website's clock differs.
local MAX_PLAN_STAMP_LEAD_SECONDS = planBridge.MAX_DELIVERY_LEAD_SECONDS

-- ── Admitting a plan ────────────────────────────────────────────────────────

-- Schema 3 adds the `action` blocks, the `logistics` block and more limits.
local SUPPORTED_WORKFLOW_PLAN_SCHEMA_VERSIONS = { [1] = true, [2] = true, [3] = true }

-- A task of any other kind is skipped and counted, so a newer website costs one row, not the list.
local SUPPORTED_WORKFLOW_TASK_KINDS = {
    acknowledge = true, manual_note = true, restock_note = true,
    buy = true, post = true, cancel_scan = true, craft = true, gather = true,
    mail = true, vendor = true, move = true, destroy = true,
}

-- The kinds that must carry an `action` block; the other three must not.
local WORKFLOW_ACTION_KINDS = {
    buy = true, post = true, cancel_scan = true, craft = true, gather = true,
    mail = true, vendor = true, move = true, destroy = true,
}

-- Applied beside the plan's own `maxTasksPerPlan`, which a hand-edited file could raise. The
-- desktop app's renderer holds the same limit.
local MAX_WORKFLOW_TASKS = 2000

-- Byte limits matching the desktop app's `workflow_plan.rs`. It counts text in UTF-16 units, so the
-- text limits here allow three or four bytes for each.
local MAX_WORKFLOW_DEVICE_REF_BYTES = 64
local WORKFLOW_TASK_UID_LENGTH = 26
local MAX_WORKFLOW_IDENT_BYTES = 32
local MAX_WORKFLOW_TITLE_BYTES = 480
local MAX_WORKFLOW_BODY_BYTES = 2000
local MAX_WORKFLOW_SCOPE_VALUE_BYTES = 384
-- In UTF-16 units, as on the wire: a character's name, and a `<REGION>:<Name>-<Realm>-<Faction>`
-- key.
local MAX_WORKFLOW_CHARACTER_UNITS = 64
local MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS = 128

-- Checked before the chunk is compiled, so an oversized one costs nothing at login. Equals the
-- renderer's `MAX_WORKFLOW_PLAN_CHUNK_BYTES_V3` (2 MiB plus 256 bytes).
local MAX_WORKFLOW_PLAN_CHUNK_CHARS = 2097408

-- Applied beside the plan's own `maxActionTasks`; the lower wins.
local MAX_WORKFLOW_ACTION_TASKS = 200
-- Array elements over all `action` blocks together. A plan above this is refused whole, never
-- trimmed.
local MAX_WORKFLOW_ACTION_ENTRIES = 8000

-- The arrays each kind may carry, with their caps; any other array is refused. `srcs` is checked
-- apart.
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

-- `srcs`, a task's legend, says where each amount came from and when. An amount's `source` is an
-- index into it, counted from 0.
local MAX_WORKFLOW_LEGEND_ENTRIES = 6
local MAX_WORKFLOW_LEGEND_NAME_BYTES = 128
local MAX_WORKFLOW_MONEY_SOURCE = MAX_WORKFLOW_LEGEND_ENTRIES - 1

-- For words the addon only shows. They are bounded but not listed here, so the website can add one
-- without breaking older addons.
local MAX_WORKFLOW_VOCAB_BYTES = 128

-- The deepest valid block has four levels.
local MAX_WORKFLOW_ACTION_DEPTH = 6

-- The deepest valid path is `logistics.sections[].moves[].blocked.missing`. Kept apart from the
-- action depth, which must not grow with it.
local MAX_WORKFLOW_LOGISTICS_DEPTH = 7

-- The same as the renderer's. A section's optional `blocked` list has a budget of its own, also
-- `MAX_WORKFLOW_MOVES`.
local MAX_WORKFLOW_LOGISTICS_SECTIONS = 64
local MAX_WORKFLOW_COVERAGE_ENTRIES = 32
local MAX_WORKFLOW_MOVES = 2000

-- Limits that a schema 3 plan must state and an older one must not.
local WORKFLOW_V3_LIMIT_ECHOES = {
    "maxActionTasks", "maxCancelScanItems", "maxCancelScanTasks",
    "maxCompiledEntries", "maxLocationItemsPerBlock", "maxMoves",
    "maxTargetedSearchesPerVisit", "maxTaskMoneyCopper",
}

-- File-local, because any addon can read `BBB` and would skip the expiry check.
-- `pendingWorkflowPlans` waits for SavedVariables to open; `workflowPlanFault` is the last refusal
-- since the last acceptance, `{ reason, sequence?, deviceRef? }`.
local pendingWorkflowPlans = nil
local acceptedWorkflowPlan = nil
local workflowPlanFault = nil

-- The `action` blocks by `taskUid`. Kept off the task records because they hold the plan's money:
-- the way to one is `WorkflowActionTask`.
local workflowActionBlocks = {}

-- Results of the full validation by `taskUid`, valid only for the resident plan.
local workflowActionVerdicts = {}

-- The decoded chunk of the resident plan, to compare the next delivery with.
local acceptedWorkflowPayload = nil

local function installWorkflowPlan(plan, actionBlocks, payload)
    acceptedWorkflowPlan = plan
    acceptedWorkflowPayload = payload
    workflowActionBlocks = actionBlocks
    workflowActionVerdicts = {}
    if plan and plan.planSequence and type(BBB.AddEventListener) == "function" then
        for _, action in pairs(actionBlocks) do
            if action.kind == "buy" or (action.kind == "vendor" and action.direction == "buy") then
                plan.purchases = true
                pcall(BBB.AddEventListener, BBB, "PLAYER_LOGOUT", "OnWorkflowPurse")
                break
            end
        end
    end
end

local workflowPlanAcceptObserver = nil

-- Called on every acceptance and every repeated delivery of the plan in force, never on a refusal.
-- There is one slot: the last registration wins.
function BBB:SetWorkflowPlanAcceptObserver(fn)
    workflowPlanAcceptObserver = type(fn) == "function" and fn or nil
end

-- ── The plan's identity ─────────────────────────────────────────────────────
--
-- An equal sequence is accepted only with the same content. The whole plan would be too big for
-- SavedVariables, so a hash is saved beside the floor. Change this prefix whenever the
-- serialization changes.
local WORKFLOW_IDENTITY_RULE = "v2"

-- Never `tostring`, which rounds past 14 digits, nor `%d`, which wraps past 2^31 where a C long has
-- 32 bits (Windows). `legacy` gives the old `%d` spelling, to recognise floors saved with it.
local function canonicalNumber(v, legacy)
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == math.floor(v) and v > -2 ^ 53 and v < 2 ^ 53 then
        if legacy then
            -- What the 32-bit client printed past its range, spelled out so that every host
            -- computes the same.
            if v >= 2 ^ 31 or v < -2 ^ 31 then return "-2147483648" end
            return ("%d"):format(v)
        end
        if v == 0 then return "0" end
        return ("%.0f"):format(v)
    end
    return ("%.17g"):format(v)
end

-- Strings carry their length, so no content can imitate a delimiter.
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

-- The answer for a given payload and rule must never change: every login compares it with the saved
-- one, and a difference drops the plan. Both hashes stay below 2^31, so a double holds every step
-- exactly.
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
    return ("%s:%d:%d:%d"):format(WORKFLOW_IDENTITY_RULE, length, h1, h2)
end

-- Past depth 16 the answer is "different", which only costs a full acceptance.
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

-- The desktop app writes the same plan again until it changes, and accepting it anew would hash and
-- validate all of it. After a refusal the full path runs, because accepting clears the fault.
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

-- ── One task row ────────────────────────────────────────────────────────────

-- The renderer's `workflow_ident_ok` rule.
local function workflowIdentOk(value)
    return type(value) == "string" and #value > 0 and #value <= MAX_WORKFLOW_IDENT_BYTES
        and value:find("^[%w_]+$") ~= nil
end

local function workflowCount(v)
    return type(v) == "number" and v >= 0 and v < 2 ^ 53 and v == math.floor(v)
end

local function workflowTextOk(value, maxBytes)
    return type(value) == "string" and #value > 0 and #value <= maxBytes
end

-- Counts UTF-16 units, as the wire does, and refuses malformed UTF-8. The client's Lua has no
-- decoder for it.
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

-- ── Admitting an `action` block ─────────────────────────────────────────────
--
-- Only the envelope is checked here, because the whole plan is decoded at login; the fields are
-- checked when a task is first used. `cost` counts the array elements of all blocks (`entries`);
-- `overflow` refuses the whole plan.

-- `{ copper, source }`, or `{ reason }` where there is no amount. An amount without a source has no
-- age, so it blocks the task.
local function admitWorkflowMoney(leaf, legendCount)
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

-- The `blocked` object of a `buy` also holds only a `reason`, and passes as the same shape.
local function looksLikeWorkflowMoney(value)
    return value.copper ~= nil or value.reason ~= nil
end

local admitWorkflowActionTable

local function admitWorkflowActionArray(node, cap, mirrors, legendCount, cost, depth)
    local declared = 0
    for key in pairs(node) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        declared = declared + 1
    end
    if declared > cap then return false end
    for index = 1, declared do
        local value = node[index]
        -- `ipairs` would silently stop at a hole.
        if value == nil then return false end
        cost.entries = cost.entries + 1
        if cost.entries > MAX_WORKFLOW_ACTION_ENTRIES then
            cost.overflow = true
            return false
        end
        if type(value) == "table" then
            if looksLikeWorkflowMoney(value) then
                if not admitWorkflowMoney(value, legendCount) then return false end
            elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, depth + 1) then
                return false
            end
        end
    end
    return true
end

function admitWorkflowActionTable(node, mirrors, legendCount, cost, depth)
    if depth > MAX_WORKFLOW_ACTION_DEPTH then return false end
    for key, value in pairs(node) do
        -- A numeric key is an array where the wire has an object.
        if not workflowIdentOk(key) then return false end
        if type(value) == "table" then
            local cap = mirrors[key]
            if cap then
                if not admitWorkflowActionArray(value, cap, mirrors, legendCount, cost, depth) then
                    return false
                end
            elseif looksLikeWorkflowMoney(value) then
                if not admitWorkflowMoney(value, legendCount) then return false end
            elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, depth + 1) then
                return false
            end
        end
    end
    return true
end

-- Returns the number of entries, or nil. One entry without a name or a date refuses the whole
-- legend, because its amounts could not be traced.
local function workflowLegendCount(srcs, cost)
    if srcs == nil then return 0 end
    if type(srcs) ~= "table" then return nil end
    local declared = 0
    for key in pairs(srcs) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
        declared = declared + 1
    end
    if declared > MAX_WORKFLOW_LEGEND_ENTRIES then return nil end
    for index = 1, declared do
        local entry = srcs[index]
        if type(entry) ~= "table" then return nil end
        cost.entries = cost.entries + 1
        if cost.entries > MAX_WORKFLOW_ACTION_ENTRIES then
            cost.overflow = true
            return nil
        end
        if not workflowTextOk(entry.name, MAX_WORKFLOW_LEGEND_NAME_BYTES) then return nil end
        -- Epoch seconds: the renderer converts the wire's ISO dates.
        if not validExpiry(entry.asOf) then return nil end
    end
    return declared
end

-- Returns the raw block, which must not leave this file: `WorkflowActionTask` hands out copies.
local function admitWorkflowAction(kind, raw, cost)
    if type(raw) ~= "table" then return nil end
    local mirrors = WORKFLOW_ACTION_ARRAYS[kind]
    if not mirrors then return nil end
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
                    if not admitWorkflowMoney(value, legendCount) then return nil end
                elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, 1) then
                    return nil
                end
            end
        end
    end
    return raw
end

-- The other character a task is planned for, by name; nil for this one. The scope of a task that works
-- one character's goods or auctions stays the market's, which every character of the player's there has,
-- and the wire lets no other scope than a character's own carry `assignedCharacter`: the action is all
-- that names him, a move's by the bare name and the others' by his key.
local function workflowPlannedElsewhere(self, kind, block)
    local who = block.character
    if type(who) ~= "string" then return nil end
    local name = kind == "move" and who or who:match("^%u%u:([^%-]+)%-")
    if not workflowUtf16TextOk(name, MAX_WORKFLOW_CHARACTER_UNITS) then return nil end
    local ok, own = pcall(self.GetPlayerName, self)
    return not (ok and name == own) and name or nil
end

-- ── The `logistics` block ───────────────────────────────────────────────────
--
-- Only the envelope is checked here too; `Logistics.lua` validates the entries.
local function admitWorkflowLogisticsArray(node, cap)
    if type(node) ~= "table" then return nil end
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

local function admitWorkflowLogistics(raw, moveCap)
    if type(raw) ~= "table" then return false end
    for key in pairs(raw) do
        if key ~= "sections" then return false end
    end
    local sections = raw.sections
    if type(sections) ~= "table" then return false end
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
        local coverage = admitWorkflowLogisticsArray(section.coverage, MAX_WORKFLOW_COVERAGE_ENTRIES)
        if coverage == nil then return false end
        local sectionMoves = admitWorkflowLogisticsArray(section.moves, moveCap)
        if sectionMoves == nil then return false end
        moves = moves + sectionMoves
        if section.blocked ~= nil then
            local sectionBlocked = admitWorkflowLogisticsArray(section.blocked, moveCap)
            if sectionBlocked == nil then return false end
            blocked = blocked + sectionBlocked
        end
        if moves > moveCap or blocked > moveCap then return false end
    end
    return true
end

-- Returns a copy, or nil for a malformed row. The v3 keys are allowed at schema 3 only, as in the
-- renderer's `workflow_task_in_contract`.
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
    -- The game version the task was made for; see `MatchesWorkflowScope`.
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
        kind = raw.kind,
        title = raw.title,
        body = raw.body,
        scopeKind = raw.scopeKind,
        scopeValue = raw.scopeValue,
        scopeGameVersion = scopeGameVersion,
        requestedQty = raw.requestedQty,
        displayOrder = raw.displayOrder,
        assignedCharacter = assignedCharacter,
        validUntil = validUntil,
        progress = progress,
    }
end

-- Always returns false. `reason` is a `plan_rejected` code, and `deviceRef` is the refused chunk's
-- own, for its receipt.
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

local workflowPlanStatus

-- When the plan behind the saved floor was generated, or nil if unknown. A date ahead of the clock
-- counts as unknown, or it would refuse every plan that comes under a new `deviceRef`.
local function floorGeneratedAt(self, g)
    local at = g.workflowPlanFloorGeneratedAt
    if not validExpiry(at) then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or at > now + MAX_PLAN_STAMP_LEAD_SECONDS then
        return nil
    end
    return at
end

local function applyWorkflowPlan(self, payload)
    -- `AppData.lua` runs before SavedVariables open, so a plan read at load waits for
    -- `ResolveWorkflowPlans`.
    local g = appInfoStore(self)
    if not g then
        queueWorkflowPlan(payload)
        return false
    end

    local sequence = payload.planSequence

    if not SUPPORTED_WORKFLOW_PLAN_SCHEMA_VERSIONS[payload.schemaVersion] then
        return recordWorkflowPlanFault("schema_unsupported", sequence, payload.deviceRef)
    end

    -- Also refuses while no account generation is known, because the plan cannot be matched to an
    -- account.
    local generation = payload.accountGeneration
    if not validSafeInteger(generation) or generation ~= self:CollectionGeneration() then
        return recordWorkflowPlanFault("account_mismatch", sequence, payload.deviceRef)
    end

    local deviceRef = payload.deviceRef
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_WORKFLOW_DEVICE_REF_BYTES then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end

    -- A plan without a sequence is an old one, handled below.
    if sequence ~= nil and not validSafeInteger(sequence) then
        return recordWorkflowPlanFault("validation_failed", nil, payload.deviceRef)
    end

    -- The plan in force, delivered again. The observer runs so that a receipt it could not write
    -- before is retried. The list may also have expired since, which the receipts record once.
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

    -- With a damaged floor no order can be proven, so everything is refused.
    local floor = g.workflowPlanSequenceFloor
    local hasFloor = validSafeInteger(floor)
    if floor ~= nil and not hasFloor then
        return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
    end

    -- A new account generation starts with no floor.
    if hasFloor and g.workflowPlanFloorGeneration ~= generation then
        hasFloor = false
    end

    -- Sequences count per `deviceRef`, and a new sign-in can bring a new one that starts again at
    -- 1.
    local refChanged = hasFloor and g.workflowPlanFloorDeviceRef ~= deviceRef

    -- Sequences of two refs do not compare, so the generation date decides. Otherwise an older plan
    -- could replace a newer one.
    if refChanged then
        local floorAt = floorGeneratedAt(self, g)
        local at = payload.generatedAt
        if floorAt and not (validExpiry(at) and at >= floorAt) then
            return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
        end
    end

    -- An equal sequence needs the same identity. A plan without a sequence passes only if no floor
    -- was ever saved; that reads the raw value, so a new generation does not reopen it. A floor
    -- saved in the old `%d` spelling is accepted once and rewritten.
    local identity, rekeyIdentity = nil, false
    if sequence == nil then
        if g.workflowPlanSequenceFloor ~= nil then
            return recordWorkflowPlanFault("sequence_regression", nil, payload.deviceRef)
        end
    elseif hasFloor and not refChanged then
        if sequence < floor then
            return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
        end
        if sequence == floor then
            identity = workflowPlanIdentity(payload)
            if g.workflowPlanSemanticTuple ~= identity then
                if g.workflowPlanSemanticTuple ~= workflowPlanIdentity(payload, true) then
                    return recordWorkflowPlanFault("sequence_regression", sequence,
                        payload.deviceRef)
                end
                rekeyIdentity = true
            end
        end
    end

    -- A plan over its cap is refused whole: a shortened list would pass for all of it.
    local limits = payload.limits
    if type(limits) ~= "table"
        or not workflowCount(limits.maxTasksPerPlan)
        or not validSafeInteger(limits.receiptQueueMax) then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end

    -- `logistics` and the v3 limits must be there at schema 3 and absent below it.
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
    -- The keys must be exactly 1..n: `#` and `ipairs` would silently drop the rows after a hole.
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

    -- A bad row costs itself, never the plan. `malformed` is damage, `unsupported` a kind this
    -- build does not know, `blocked` an action that was not admitted.
    local tasks, malformed, unsupported, blocked = {}, 0, 0, 0
    local actionBlocks, actionTasks = {}, 0
    local cost = { entries = 0, overflow = false }
    local actionTaskCap = MAX_WORKFLOW_ACTION_TASKS
    if isV3 then
        actionTaskCap = math.min(limits.maxActionTasks, MAX_WORKFLOW_ACTION_TASKS)
    end
    for _, raw in ipairs(rawTasks) do
        local record = workflowTaskRecord(raw, payload.schemaVersion)
        if not record then
            malformed = malformed + 1
        elseif not SUPPORTED_WORKFLOW_TASK_KINDS[record.kind] then
            unsupported = unsupported + 1
        elseif isV3 and WORKFLOW_ACTION_KINDS[record.kind] then
            local block = admitWorkflowAction(record.kind, raw.action, cost)
            if cost.overflow then
                return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
            end
            if not block then
                blocked = blocked + 1
            else
                actionTasks = actionTasks + 1
                if actionTasks > actionTaskCap then
                    return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
                end
                record.assignedCharacter = record.assignedCharacter
                    or workflowPlannedElsewhere(self, record.kind, block)
                actionBlocks[record.taskUid] = block
                tasks[#tasks + 1] = record
            end
        elseif raw.action ~= nil then
            -- A note must not carry an action.
            blocked = blocked + 1
        else
            tasks[#tasks + 1] = record
        end
    end

    if isV3 and not admitWorkflowLogistics(
        payload.logistics, math.min(limits.maxMoves, MAX_WORKFLOW_MOVES)) then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end

    -- `table.sort` is not stable, so ties keep the wire's order through `position`.
    local position = {}
    for i, record in ipairs(tasks) do position[record] = i end
    table.sort(tasks, function(a, b)
        if a.displayOrder ~= b.displayOrder then
            return a.displayOrder < b.displayOrder
        end
        return position[a] < position[b]
    end)

    -- Computed only now, because the hash is worth its cost only for a valid plan that moves the
    -- floor.
    local raisesFloor = sequence ~= nil and (not hasFloor or refChanged or sequence > floor)
    if raisesFloor and identity == nil then
        identity = workflowPlanIdentity(payload)
    end

    -- The dates are checked at every read, not here: an expired plan is accepted, moves the floor
    -- and never shows.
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
        -- Raw; `WorkflowLogistics` hands out copies.
        logistics = payload.logistics,
        limits = {
            maxTasksPerPlan = limits.maxTasksPerPlan,
            receiptQueueMax = limits.receiptQueueMax,
            -- Lowers this file's own ceiling on every amount of money.
            maxTaskMoneyCopper = isV3 and limits.maxTaskMoneyCopper or nil,
            maxTargetedSearchesPerVisit =
                isV3 and limits.maxTargetedSearchesPerVisit or nil,
        },
    }, actionBlocks, payload)
    workflowPlanFault = nil

    if raisesFloor then
        g.workflowPlanSequenceFloor = sequence
        g.workflowPlanSemanticTuple = identity
        g.workflowPlanFloorDeviceRef = deviceRef
        g.workflowPlanFloorGeneration = generation
        g.workflowPlanFloorGeneratedAt = validExpiry(payload.generatedAt)
            and payload.generatedAt or nil
    elseif sequence ~= nil and validExpiry(payload.generatedAt) then
        -- The floor's own plan again: fill in a date that an older build did not save or that was
        -- damaged.
        g.workflowPlanFloorGeneratedAt = payload.generatedAt
    end
    if rekeyIdentity then g.workflowPlanSemanticTuple = identity end
    -- Lets `workflowPlanUnchanged` notice that the floor has moved since.
    acceptedWorkflowPlan.floorIdentity = g.workflowPlanSemanticTuple
    -- An observer that raises must not stop the acceptance or the rest of the queue.
    if workflowPlanAcceptObserver then
        pcall(workflowPlanAcceptObserver)
    end
    return true
end

-- Called once SavedVariables are open, after `ResolveAppInfoPolicy`, which settles the account
-- generation.
function BBB:ResolveWorkflowPlans()
    local db = type(BBB.CharacterDb) == "function" and BBB.CharacterDb()
    if type(self.AddEventListener) == "function" then
        if db and db.workflowPurse ~= nil then
            pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnWorkflowPurse")
        end
        -- The first list may arrive in the session that crashes.
        if self:TaskSyncAllowed() then
            pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnWorkflowPurse")
        end
    end
    if pendingWorkflowPlans == nil then return end
    local queue = pendingWorkflowPlans
    pendingWorkflowPlans = nil
    for _, payload in ipairs(queue) do
        applyWorkflowPlan(self, payload)
    end
end

-- What `Bridge.lua` calls when a plan reaches a running game.
planBridge.MAX_WORKFLOW_PLAN_CHUNK_CHARS = MAX_WORKFLOW_PLAN_CHUNK_CHARS
planBridge.recordWorkflowPlanFault = recordWorkflowPlanFault
planBridge.applyWorkflowPlan = applyWorkflowPlan
planBridge.planFault = function() return workflowPlanFault end
planBridge.restorePlanFault = function(fault) workflowPlanFault = fault end

-- The desktop app takes a plan away by delivering none. The saved floor stays, so an older plan
-- cannot come back. Returns whether there was a plan.
planBridge.withdrawWorkflowPlan = function()
    local withdrawn = acceptedWorkflowPlan ~= nil
    installWorkflowPlan(nil, {})
    return withdrawn
end

-- ── Reading the plan ────────────────────────────────────────────────────────

-- nil also for a plan of another account, or when the account is not known.
local function residentWorkflowPlan(self)
    local plan = acceptedWorkflowPlan
    if type(plan) ~= "table" then return nil end
    if plan.accountGeneration ~= self:CollectionGeneration() then return nil end
    return plan
end

-- The only way to a task's content: every surface reads the plan through here. Never add a price
-- condition, because plans also work where nothing prices items.
local function currentWorkflowPlan(self)
    if workflowPlanStatus(self) ~= "active" then return nil end
    return residentWorkflowPlan(self)
end

-- Whether the plan can be read, and if not, why:
-- - `none`: there is no plan, or it is another account's
-- - `expired`: past its date, or its dates are invalid, too far apart or ahead of the clock
-- - `clockless`: no clock yet; not `expired`, which would be recorded as a rejection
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

-- The tasks in display order and the number of rows that cannot be shown, or nil without a readable
-- plan. The records are the plan's own, for reading only, and hold no `action` block.
function BBB:WorkflowTasks()
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    return plan.tasks, plan.malformedTasks + plan.unsupportedTasks + plan.blockedTasks
end

-- A fresh table about the plan, never its content. An expired plan keeps its sequence and dates
-- here, so that a receipt can name it. The `lastRejected` fields hold the last refusal since an
-- acceptance; expiry does not set them.
function BBB:WorkflowPlanState()
    local state = { status = workflowPlanStatus(self) }
    -- `none` includes another account's plan, whose details must not be handed out.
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
        state.receiptQueueMax = plan.limits.receiptQueueMax
    end
    local fault = workflowPlanFault
    if type(fault) == "table" then
        state.lastRejectedReason = fault.reason
        state.lastRejectedSequence = fault.sequence
        state.lastRejectedDeviceRef = fault.deviceRef
    end
    return state
end

-- A task body that names a price-data vendor is not shown. Titles are not checked.
local WORKFLOW_BODY_REFUSED_SHAPES = {
    "%f[%w][Tt][Ss][Mm]%d*%f[%W]",
    "[Tt][Rr][Aa][Dd][Ee]%s*[Ss][Kk][Ii][Ll][Ll]%s*[Mm][Aa][Ss][Tt][Ee][Rr]",
    "[Bb][Ll][Ii][Zz][Zz][Aa][Rr][Dd]%S*%s*[Aa][Pp][Ii]%f[%W]",
    "[Gg][Aa][Mm][Ee]%s+[Dd][Aa][Tt][Aa]%s+[Aa][Pp][Ii]%f[%W]",
}

local WORKFLOW_BODY_CODES = { vendor = "vendor_reason", destroy = "destroy_method" }
local WORKFLOW_BODY_PLACES = {
    bags = function() return BBB.LocaleLabel("LOGISTICS_PLACE_BAGS", "bags") end,
    bank = function() return BBB.LocaleLabel("LOGISTICS_PLACE_BANK", "bank") end,
    reagent_bank = function() return BBB.LocaleLabel("LOGISTICS_PLACE_REAGENT_BANK", "reagent bank") end,
    warband_bank = function() return BBB.LocaleLabel("LOGISTICS_PLACE_WARBAND_BANK", "warband bank") end,
    guild_bank = function() return BBB.LocaleLabel("LOGISTICS_PLACE_GUILD_BANK", "guild bank") end,
}

-- The website writes these texts in its own codes, with whose task it is behind them: a merchant task's
-- reason ("restock_excess · Averys"), a destroy task's method, a move's two places ("guild_bank → bags"),
-- and in a note about a bank rule the bank. Any other text is somebody's own and stays.
local function workflowBodyWords(kind, body)
    local codes, whose = body:match("^(.-)( · .*)$")
    codes, whose = codes or body, whose or ""
    local said = nil
    if WORKFLOW_BODY_CODES[kind] ~= nil then
        said = BBB.WorkflowEnumLabel(WORKFLOW_BODY_CODES[kind], codes)
    elseif kind == "move" then
        local from, to = codes:match("^([%l_]+) → ([%l_]+)$")
        from, to = WORKFLOW_BODY_PLACES[from or ""], WORKFLOW_BODY_PLACES[to or ""]
        said = from and to and from() .. " → " .. to() or nil
    elseif kind == "manual_note" and codes:find("_", 1, true) and WORKFLOW_BODY_PLACES[codes] then
        said = WORKFLOW_BODY_PLACES[codes]()
    end
    return said ~= nil and said .. whose or body
end

-- The body as one line, or nil. Control characters become spaces, so the text cannot start a second
-- chat line.
function BBB:WorkflowTaskBodyText(task)
    local body = type(task) == "table" and task.body or nil
    if type(body) ~= "string" then return nil end
    body = BBB.SafeEcho(body, MAX_WORKFLOW_BODY_BYTES):gsub("%c+", " ")
    body = body:match("^%s*(.-)%s*$")
    if body == nil or body == "" then return nil end
    for i = 1, #WORKFLOW_BODY_REFUSED_SHAPES do
        if body:find(WORKFLOW_BODY_REFUSED_SHAPES[i]) then return nil end
    end
    return workflowBodyWords(task.kind, body)
end

-- Plain Classic Era gets no task lists, and a standalone install waits for no delivery, so each has
-- a sentence of its own.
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

-- Titles are echoed at their admission limit, because a smaller one would cut valid multibyte
-- titles.
function BBB:PrintWorkflowTasks()
    if not self.Print then return end
    local status = workflowPlanStatus(self)
    if status == "none" then
        self:Print(self:WorkflowPlanNoneText())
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
    local plan = currentWorkflowPlan(self)
    if not plan then return end -- unreachable: "active" is the choke's own verdict
    local undisplayable = plan.malformedTasks + plan.unsupportedTasks + plan.blockedTasks
    if #plan.tasks == 0 then
        -- The website publishes an empty list to clear the old one. A list whose rows all cannot be
        -- shown is not empty; the lines below speak for it.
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
    -- An unreadable row needs a newer addon, a refused action does not, so each gets its own line.
    local lines = self:WorkflowUndisplayableText({
        undisplayableTasks = undisplayable,
        blockedTasks = plan.blockedTasks,
    })
    for _, line in ipairs(lines) do self:Print(line) end
end

-- ── Whether a task may run ──────────────────────────────────────────────────
--
-- `WorkflowActionTask` is the only way to an `action` block and always returns a fresh copy,
-- because every addon can read `BBB` and the block holds money.

-- The `task_blocked` codes this check can give. The adapters find the others at the press.
BBB.WORKFLOW_ACTION_BLOCK_REASONS = {
    "plan_stale", "schema_unsupported", "validation_failed", "adapter_disabled",
    "adapter_unsupported", "wrong_generation", "wrong_realm", "wrong_character",
    "house_closed", "in_combat", "client_refused",
}

local WORKFLOW_BLOCK_REASON_SET = {}
for _, reason in ipairs(BBB.WORKFLOW_ACTION_BLOCK_REASONS) do
    WORKFLOW_BLOCK_REASON_SET[reason] = true
end

-- A code outside the set would show as nothing on a surface.
local function refuseAction(reason)
    if not WORKFLOW_BLOCK_REASON_SET[reason] then reason = "validation_failed" end
    return nil, reason
end

-- The client windows a family's call needs; one of them shown is enough. `move`, `destroy` and
-- `gather` need none here, and the move adapter checks for the bank itself.
local WORKFLOW_ACTION_FRAMES = {
    buy         = { "AuctionHouseFrame", "AuctionFrame" },
    post        = { "AuctionHouseFrame", "AuctionFrame" },
    cancel      = { "AuctionHouseFrame", "AuctionFrame" },
    -- In order: Retail, Classic, and a second window that only Vanilla and TBC have.
    craft       = { "ProfessionsFrame", "TradeSkillFrame", "CraftFrame" },
    mail        = { "MailFrame" },
    vendor_sell = { "MerchantFrame" },
    vendor_buy  = { "MerchantFrame" },
}

local WORKFLOW_AH_FAMILIES = { buy = true, post = true, cancel = true }

-- Decides whether combat refuses a family: only `secure_attribute` does. It marks the families that
-- use the container calls, which the client may refuse in a fight; no attribute is written.
-- `test_workflow_actions` wants a row for every family with a task kind, so none can miss the
-- combat check.
local WORKFLOW_ACTION_EXECUTION_MODELS = {
    buy         = "ordinary_click",
    post        = "ordinary_click",
    cancel      = "ordinary_click",
    craft       = "ordinary_click",
    mail        = "ordinary_click",
    vendor_buy  = "ordinary_click",
    vendor_sell = "secure_attribute",
    move        = "secure_attribute",
    destroy     = "secure_attribute",
    gather      = "checklist",
}

-- ── Checking the fields ─────────────────────────────────────────────────────
--
-- Only words that choose behaviour are listed here, and an unknown one refuses the task. Words the
-- addon only shows are bounded text (`MAX_WORKFLOW_VOCAB_BYTES`).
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

-- The website stores these numbers as int4.
local WORKFLOW_MAX_INT4 = 2147483647
-- 5 million gold. The plan's `limits.maxTaskMoneyCopper` may lower it.
local WORKFLOW_MAX_TASK_MONEY_COPPER = 50000000000
-- The Pet Cage: every caged battle pet is auctioned as this item.
local WORKFLOW_BATTLE_PET_CAGE_KEY = "i:82800"

-- `i:<itemId>` or, with a Classic random suffix, `i:<itemId>:<suffixId>`. Lua patterns cannot bound
-- a repetition, so the lengths are checked apart.
local function workflowItemKeyOk(value)
    if type(value) ~= "string" or #value > MAX_WORKFLOW_IDENT_BYTES then return false end
    local id = value:match("^i:([1-9]%d*)$")
    if id then return #id <= 7 end
    local base, suffix = value:match("^i:([1-9]%d*):([1-9]%d*)$")
    if base then return #base <= 7 and #suffix <= 5 end
    return false
end

-- Crockford base32, which leaves out I, L, O and U.
local function workflowUlidOk(value)
    return type(value) == "string" and #value == WORKFLOW_TASK_UID_LENGTH
        and value:find("^[0-9A-HJKMNP-TV-Z]+$") ~= nil
end

-- `signed` allows a negative amount, such as a margin. An amount whose source has no name or date
-- fails the task.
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

-- An unknown key fails the task: acting on the part we understand could do the wrong thing.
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

-- ── The fields of each kind ─────────────────────────────────────────────────
--
-- The wire's schema, field for field. Text limits are bytes, four for each UTF-16 unit of the wire,
-- so valid text is never refused. `kind` and `srcs` are checked elsewhere.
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
-- Set when the task was planned for one character (`workflowPlannedElsewhere`).
local WORKFLOW_PLANNED_FOR = { t = "utf16Text", units = MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS }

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
        -- The press compares the whole key.
        character = WORKFLOW_PLANNED_FOR,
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
        character = WORKFLOW_PLANNED_FOR,
    },
    craft = {
        recipe = { t = "object", req = true, fields = {
            spellId = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
            reagentSignature = { t = "text", req = true, bytes = 512 },
            name = { t = "text", req = true, bytes = 256 },
            nameLocale = { t = "text", bytes = 32 },
            profession = { t = "text", req = true, bytes = 192 },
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
        -- Keep equal to `MAX_RECIPIENT_BYTES` in `MailAdapter.lua`.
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
        character = WORKFLOW_PLANNED_FOR,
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
        character = WORKFLOW_PLANNED_FOR,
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
        character = WORKFLOW_PLANNED_FOR,
    },
}

-- Rules between fields, the same as the wire's.
local WORKFLOW_ACTION_RULES = {
    buy = function(block)
        -- The modern commodity purchase has no bid.
        return not (block.mode == "bid" and block.commodity == true)
    end,
    post = function(block)
        -- Without any of the three there is no price to post at.
        return block.unitBidCopper ~= nil or block.unitBuyoutCopper ~= nil
            or block.normalUnitCopper ~= nil
    end,
    craft = function(block)
        -- The cut is a share of the revenue, so both must come from the same reading. Otherwise the
        -- margin would mix two moments.
        local cut, revenue = block.ahCutCopper, block.unitRevenueCopper
        if type(cut) ~= "table" or type(revenue) ~= "table" then return false end
        if cut.copper == nil or revenue.copper == nil then return true end
        return cut.source == revenue.source
    end,
    mail = function(block)
        -- The client's own mail window allows a charge or attached money, not both.
        return block.codCopper == nil or block.attachMoneyCopper == nil
    end,
    vendor = function(block)
        local allowed = block.direction == "sell"
            and WORKFLOW_VENDOR_SELL_REASONS or WORKFLOW_VENDOR_BUY_REASONS
        if not allowed[block.reason] then return false end
        -- Without a maximum, a vendor's higher price would be paid unseen.
        return block.direction ~= "buy" or block.maxUnitCopper ~= nil
    end,
    move = function(block)
        if (block.from == "guild_bank" or block.to == "guild_bank")
            and block.guidedManual ~= true then
            return false
        end
        if block.from == block.to then return false end
        -- `reservedQty` is what must stay at the source, never a discount on the move.
        return block.reservedQty <= block.qty
    end,
}

-- A caged pet is auctioned as the Pet Cage, so a pet species beside any other item contradicts
-- itself.
local function workflowVariantAgrees(block)
    local variant = block.variant
    if type(variant) ~= "table" or variant.battlePetSpeciesID == nil then return true end
    if block.itemKey == nil then return true end
    return block.itemKey == WORKFLOW_BATTLE_PET_CAGE_KEY
end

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

-- The hours behind a post's `durationCode`. Auction houses differ (2/8/24 or 12/24/48), so the
-- client's own labels, which start with the hours, are asked first. `BBB.AUCTION_DURATIONS` answers
-- for the modern house only.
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

-- Callers may change what they get. The logistics block nests one level deeper than an action,
-- hence `maxDepth`.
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
--
-- Our own keys drop spaces, hyphens and periods ("ClassicBetaPvP2"), while the website writes the
-- realm as the client shows it ("Classic Beta PvP 2"). Both are accepted.

local function displayRealmSpelling(self)
    local ok, realm = pcall(self.GetDisplayRealmName, self)
    if not ok or type(realm) ~= "string" or realm:match("^%s*$") then return nil end
    return realm
end

-- `<Realm>-<Faction>` in the website's spelling, or nil.
local function displayMarketKey(self)
    local realm = displayRealmSpelling(self)
    if not realm then return nil end
    local ok, faction = pcall(self.GetFactionKey, self)
    if not ok or type(faction) ~= "string" or faction == "" then return nil end
    return realm .. "-" .. faction
end

-- Our own key with only its realm respelled, so a character the client cannot identify is still
-- refused.
local function displayCharacterKey(self, normalized)
    local realmOk, realm = pcall(self.GetUploadRealmName, self)
    local factionOk, faction = pcall(self.GetUploadFaction, self)
    if not realmOk or type(realm) ~= "string" or realm == "" then return nil end
    if not factionOk or type(faction) ~= "string" or faction == "" then return nil end
    local display = displayRealmSpelling(self)
    if not display then return nil end
    local tail = "-" .. realm .. "-" .. faction
    -- An unexpected shape: refuse, or part of the name could be respelled.
    if #normalized <= #tail or normalized:sub(-#tail) ~= tail then return nil end
    return normalized:sub(1, #normalized - #tail) .. "-" .. display .. "-" .. faction
end

--- Whether `candidate` is this character, in either spelling of the realm.
function BBB:MatchesPlayerRegionCharacterKey(candidate)
    if type(candidate) ~= "string" or candidate == "" then return false end
    local ok, normalized = pcall(self.GetPlayerRegionCharacterKey, self)
    if not ok or type(normalized) ~= "string" or normalized == "" then return false end
    if candidate == normalized then return true end
    return candidate == displayCharacterKey(self, normalized)
end

-- ── Whom a task is for ──────────────────────────────────────────────────────

local SCOPE_REGIONS = { US = true, EU = true, KR = true, TW = true }

-- A region good enough to show prices can still be a guess. Only a settled match may act.
local function scopeRegionMatches(self, region)
    return SCOPE_REGIONS[region] == true and BBB.ClientCall(self.GetCharacterRegion, self) == region
        and BBB.ClientCall(self.RegionUnsettled, self) == false
end

-- `value` may be the market key, the data key (the bare realm on Retail) or the website's spelling.
local function realmFactionScopeMatches(self, value)
    if type(value) ~= "string" or value == "" then return false end
    if value:find(":", 1, true) then
        local region, market = value:match("^(%u%u):([^:]+)$")
        if not scopeRegionMatches(self, region) then return false end
        value = market
    end
    -- While the realm is unknown, the `Known` keys answer nil. The others answer a placeholder's
    -- key, which must not match.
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

local CHARACTER_SCOPE_FACTIONS = { Alliance = true, Horde = true, Neutral = true }

-- Splits `<REGION>:<Name>-<Realm>-<Faction>`. A name holds no hyphen but a realm may, so the name
-- ends at the first and the faction follows the last. WoW Forever joins first and last name with a
-- space.
local function parseCharacterScope(value)
    if type(value) ~= "string" then return nil end
    local region, rest = value:match("^(%u%u):(.+)$")
    if not region then return nil end
    local name, realmFaction = rest:match("^([^%-]+)%-([^:]+)$")
    if not name then return nil end
    local realm, faction = realmFaction:match("^(.+)%-(%a+)$")
    if not realm or not CHARACTER_SCOPE_FACTIONS[faction] then return nil end
    return region, name, realmFaction
end

-- true, or false and what differs: `realm` (also for a value we cannot read) or `character`.
local function characterScopeMatches(self, value)
    local region, name, realmFaction = parseCharacterScope(value)
    if not scopeRegionMatches(self, region) then return false, "realm" end
    if not realmFactionScopeMatches(self, realmFaction) then return false, "realm" end
    local nameOk, player = pcall(self.GetPlayerName, self)
    if not nameOk or type(player) ~= "string" or player ~= name then
        return false, "character"
    end
    return true
end

-- The website's words for game versions in a scope. They are not our price pool names.
local WORKFLOW_SCOPE_GAME_VERSION_BY_FLAVOR = {
    mainline = "retail", mists = "mop-classic", tbc = "tbc-classic",
    sod = "sod-classic", classic_era = "classic_era", wrath = "wrath",
    cata = "cata", forever = "forever",
}

local function ownScopeGameVersion(self)
    if type(self.UploadFlavorAndRegion) ~= "function" then return nil end
    local ok, flavor = pcall(self.UploadFlavorAndRegion, self)
    if not ok then return nil end
    return WORKFLOW_SCOPE_GAME_VERSION_BY_FLAVOR[flavor]
end

function BBB:WorkflowScopeGameVersion()
    return ownScopeGameVersion(self)
end

--- Whether a task belongs on this client: true, or false and `realm`, `character`, `game_version`
--- or `scope` (an unknown kind). The game version is checked for every kind, because realm names
--- repeat across versions and the desktop app writes one plan into every install. The caller checks
--- `assignedCharacter`.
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

-- `vendor` is the one kind with two families; the block's `direction` picks one.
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

-- Returns the raw block, then the task's record; either may be nil.
local function workflowTaskEntry(plan, taskUid)
    local block = workflowActionBlocks[taskUid]
    for _, candidate in ipairs(plan.tasks) do
        if candidate.taskUid == taskUid then return block, candidate end
    end
    return block, nil
end

-- A crash loses the whole session, including its receipts. Compare only at the first world entry:
-- a later loading screen would mistake this session's spending for a lost purchase.
local purse = {}

-- Whether a purchase of this list still waits for its answer.
function purse.open(self)
    for uid, action in pairs(workflowActionBlocks) do
        local family = action.kind == "buy" and "buy" or action.direction == "buy" and "vendor_buy" or nil
        if family and self:WorkflowPurchaseReview(uid, family) then return true end
    end
    return false
end

function BBB:OnWorkflowPurse(event)
    if event == "PLAYER_ENTERING_WORLD" then
        if purse.entered then return end
        purse.entered = true
        local db = BBB.CharacterDb()
        local last = db and db.workflowPurse
        if db then db.workflowPurse = nil end
        purse.saved = last
        if type(last) ~= "table" or not workflowCount(last.copper) or not workflowCount(last.planSequence)
            or type(last.owner) ~= "string" or last.owner ~= self:GetCharacterKey()
            or last.accountGeneration ~= self:CollectionGeneration() then return end
        local gold = BBB.ClientCall(self.LocalGoldNow, self)
        if workflowCount(gold) and (gold ~= last.copper or last.pending == true) then
            purse.last, purse.checked = last, {}
            if gold ~= last.copper then purse.loginAt = self:ServerNow() end
        end
    elseif event == "PLAYER_LOGOUT" then
        local generation, plan = self:CollectionGeneration(), currentWorkflowPlan(self)
        if not generation or not (plan and plan.purchases or self:TaskSyncAllowed()) then return end
        local owner, gold = self:GetCharacterKey(), BBB.ClientCall(self.LocalGoldNow, self, true)
        if not owner or not workflowCount(gold) then
            -- There is no balance to compare with, so the earlier one stays.
            BBB.CharacterDb(true).workflowPurse = purse.saved
            return
        end
        local stamp = { owner = owner, copper = gold, accountGeneration = generation, planSequence = 0 }
        if plan and plan.planSequence then
            stamp.deviceRef, stamp.planSequence = plan.deviceRef, plan.planSequence
            if plan.purchases and purse.open(self) then stamp.pending = true end
        end
        BBB.CharacterDb(true).workflowPurse = stamp
    end
end

-- A higher number than the saved one came into the game after the save, so the lost session may have had it.
function purse.matches(plan, last)
    if last.planSequence == 0 then
        if last.deviceRef ~= nil then return false end
    elseif last.deviceRef ~= plan.deviceRef then
        return false
    elseif last.planSequence == plan.planSequence then
        return true
    end
    return plan.planSequence > last.planSequence and validExpiry(purse.loginAt)
        and plan.generatedAt <= purse.loginAt
end

-- The revision to ask about, or nil. Only a press over its own question answers it.
function BBB:WorkflowPurchaseReview(taskUid, family, answered)
    local last = purse.last
    if not last or (family ~= "buy" and family ~= "vendor_buy") then return nil end
    local plan = currentWorkflowPlan(self)
    if not plan or not plan.purchases or not purse.matches(plan, last)
        or plan.accountGeneration ~= last.accountGeneration or self:GetCharacterKey() ~= last.owner then return nil end
    local block, task = workflowTaskEntry(plan, taskUid)
    if not task or not block or workflowActionFamily(self, task.kind, block) ~= family then return nil end
    if answered == task.revision then purse.checked[taskUid] = answered end
    if purse.checked[taskUid] ~= task.revision then return task.revision end
    return nil
end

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

-- Whether a task of the plan may run now: a fresh copy of its `action` block, nil and the family,
-- or nil and a `task_blocked` code (`docs/addon/tasks.md` explains the codes). Combat and an
-- unknown auction house are reported before anything about the task's scope or fields. A fourth
-- value explains two refusals: `neutral_house`, and for `adapter_unsupported` the word of the
-- capability check.
function BBB:WorkflowActionTask(taskUid)
    if type(taskUid) ~= "string" then return refuseAction("validation_failed") end

    local plan = currentWorkflowPlan(self)
    if not plan then return refuseAction("plan_stale") end

    local block, record = workflowTaskEntry(plan, taskUid)

    if block == nil then
        -- A note is in the plan but has no action. Any other `taskUid` was refused or belongs to
        -- another plan.
        if record then return refuseAction("schema_unsupported") end
        return refuseAction("validation_failed")
    end
    -- Cannot happen: a record and its block are stored together.
    if not record then return refuseAction("validation_failed") end

    -- A task can expire before its plan, and without a clock it counts as expired.
    if record.validUntil ~= nil then
        local now = self:ServerNow()
        if type(now) ~= "number" or now ~= now or now >= record.validUntil then
            return refuseAction("plan_stale")
        end
    end

    local family = workflowActionFamily(self, record.kind, block)
    if not family then return refuseAction("validation_failed") end

    -- Only the families that use the container calls. A client that cannot tell counts as in
    -- combat. `Actions.lua` loads after this file, so its kit is read here, at the call.
    if WORKFLOW_ACTION_EXECUTION_MODELS[family] == "secure_attribute"
        and BBB.ActionKit.inCombat("closed") then
        return refuseAction("in_combat")
    end

    -- `unknown` means the client shows both auction house APIs or neither, so no auction task may
    -- run.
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

    if type(self.ActionFamilyEnabled) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local enabledOk, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not enabledOk or enabled ~= true then return refuseAction("adapter_disabled") end

    -- The capability check's own word goes along as the fourth value, so a surface can tell a
    -- refusal this session from a missing client call.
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
        return nil, "adapter_unsupported", nil, type(reason) == "string" and reason or nil
    end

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
    -- A neutral goblin house is a market of its own, so a task there would trade on the wrong one.
    -- Only a definite answer refuses.
    if WORKFLOW_AH_FAMILIES[family] and type(self.IsNeutralAuctionHouse) == "function" then
        local neutralOk, neutral = pcall(self.IsNeutralAuctionHouse, self)
        if neutralOk and neutral == true then
            return nil, "wrong_realm", nil, "neutral_house"
        end
    end

    if not workflowFrameOpen(family) then return refuseAction("house_closed") end

    if not workflowActionShapeOk(plan, record, block, taskUid) then
        return refuseAction("validation_failed")
    end

    if record.kind == "post" and workflowDurationHours(self, block.durationCode) == nil then
        return refuseAction("client_refused")
    end

    return copyWorkflowAction(block, 1), nil, family
end

function BBB:WorkflowNeutralHouseText()
    return BBB.LocaleLabel("AH_TASK_NEUTRAL_HOUSE",
        "this auction house is a neutral one; the task is for your faction's house")
end

--- Hours, or nil. A confirmation must show this figure, so the player agrees to what was checked.
function BBB:WorkflowActionDurationHours(code)
    return workflowDurationHours(self, code)
end

-- ── What a task is, without what it may do ──────────────────────────────────
--
-- Lets a list describe a row while its window is shut. Only the fields named here are copied, so no
-- amount of money can get out this way.
local WORKFLOW_IDENTITY = {
    fields = { "itemKey", "qty", "direction", "recipient", "from", "to", "method",
        "moveUid", "outputItemKey", "outputQtyPerCraft", "coverageIncomplete" },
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

--- The item, quantity, recipient or recipe of a task as a fresh copy without money, or nil when the
--- plan cannot be read or the action is invalid. It does not say whether the task may run.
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

--- The checks of `WorkflowActionTask` for a block built in the game from the player's own list,
--- rule or bags, without those about the plan and the scope. `block` has the shape of a plan's
--- action, `srcs` included.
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
    -- Refuses a `vendor` block whose `direction` belongs to the other family.
    if workflowActionFamily(self, kind, block) ~= family then
        return refuseAction("validation_failed")
    end

    if WORKFLOW_ACTION_EXECUTION_MODELS[family] == "secure_attribute"
        and BBB.ActionKit.inCombat("closed") then
        return refuseAction("in_combat")
    end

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

    if type(self.ActionFamilyEnabled) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local enabledOk, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not enabledOk or enabled ~= true then return refuseAction("adapter_disabled") end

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

    if not workflowFrameOpen(family) then return refuseAction("house_closed") end

    -- Not cached: the block has no uid, and the surface rebuilds it on every edit.
    if not validateWorkflowActionBlock(kind, block, WORKFLOW_MAX_TASK_MONEY_COPPER) then
        return refuseAction("validation_failed")
    end

    if kind == "post" and workflowDurationHours(self, block.durationCode) == nil then
        return refuseAction("client_refused")
    end

    return copyWorkflowAction(block, 1), nil, family
end

--- A fresh copy of the raw `logistics` block, or nil. Its entries are unchecked;
--- `LogisticsAdmitSections` validates them.
function BBB:WorkflowLogistics()
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    if type(plan.logistics) ~= "table" then return nil end
    return copyWorkflowAction(plan.logistics, 1, MAX_WORKFLOW_LOGISTICS_DEPTH)
end

-- ── Rules every kind of action shares ───────────────────────────────────────

-- The `task_blocked` codes of these rules. Unlike `WORKFLOW_ACTION_BLOCK_REASONS`, they come from a
-- search, a refusal by the client or a changed auction house.
BBB.WORKFLOW_RULE_BLOCK_REASONS = {
    "throttled", "wrong_generation", "action_forbidden", "action_blocked",
}

-- ── Searches for one item ───────────────────────────────────────────────────
--
-- The wire's `ECONOMY_MAX_TARGETED_SEARCHES_PER_VISIT`. The legacy house has one query slot for
-- everything, so sixty searches take about a minute from the scan.
local WORKFLOW_SEARCH_BUDGET_DEFAULT = 60

-- Cleared when the budget has room again, so the player is told once a visit.
local workflowSearchAnnounced = false

local function workflowPlanCeiling(self, name)
    local plan = currentWorkflowPlan(self)
    local limits = plan and plan.limits
    local value = limits and limits[name]
    if type(value) == "number" and value >= 0 then return value end
    return nil
end

-- Spent, ceiling, and whether no ceiling applies (Retail and WoW Forever). `AHCoordinator.lua`
-- loads after this file, so its counter is looked up at the call.
local function workflowSearchSpend(self)
    if type(self.AHVisitSearchBudget) ~= "function" then return nil, nil, false end
    local ok, spent, ceiling = pcall(self.AHVisitSearchBudget, self)
    if not ok then return nil, nil, false end
    local unbound = ceiling == nil
    if type(spent) ~= "number" then spent = nil end
    if type(ceiling) ~= "number" then ceiling = nil end
    return spent, ceiling, unbound
end

local function workflowScanInFlight(self)
    if type(self.GetScanProgress) ~= "function" then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    if not ok or type(progress) ~= "table" then return false end
    return progress.running == true
end

-- Spent, ceiling and what is left; the last two are nil where no ceiling applies.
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

-- A running market scan goes first, which only the legacy house has. No timer retries a refused
-- search: reopening the auction house restores the budget.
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

-- ── What the client says about a blocked call ───────────────────────────────
--
-- `BLOCKED` means not right now, `FORBIDDEN` never from an addon.
local WORKFLOW_REFUSAL_EVENTS = {
    ADDON_ACTION_BLOCKED = "action_blocked",
    ADDON_ACTION_FORBIDDEN = "action_forbidden",
}
local WORKFLOW_REFUSAL_EVENT_ORDER = {
    "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
}

-- Seconds. Where no timer can clear the token on the next frame, a later event is not about our
-- call.
local WORKFLOW_REFUSAL_WINDOW = 1

local workflowActionToken = nil
-- The last token armed, kept once it is cleared.
local workflowLastToken = nil
local workflowRefusalChannel = nil

-- Whole names only: `BootyBayBrokerInventoryExport` is another addon of ours. Case is ignored
-- because the client does not document the form of the name.
local function workflowOwnAddon(name)
    if type(name) ~= "string" then return false end
    local trimmed = name:match("^%s*(.-)%s*$")
    if trimmed == ADDON_NAME then return true end
    return trimmed:lower() == ADDON_NAME:lower()
end

-- The client does not document whether it names the function with its namespace, so only the last
-- part counts. It writes `CancelAuction()`, and `UNKNOWN()` for a call it cannot name.
local function workflowCallName(value)
    if type(value) ~= "string" then return nil end
    local named = value:gsub("%(.*$", ""):match("([%w_]+)%s*$")
    return named ~= "UNKNOWN" and named or nil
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

-- Through the shared listeners, because a bare `RegisterEvent` would replace another module's
-- callback. It raises on an event the client does not know, so each has its own `pcall`.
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

-- Call this right before a protected call. The client's events fire for any addon and are tied to
-- no call, so a refusal counts only while this token lives, until the next frame. Keep the token
-- and ask `WorkflowActionRefusal` afterwards.
function BBB:ArmWorkflowAction(taskUid, call)
    self:ArmWorkflowRefusalChannel()
    local token = {
        taskUid = type(taskUid) == "string" and taskUid or nil,
        call = workflowCallName(call),
        generation = self:WorkflowActionGeneration(),
        at = workflowFrameClock(),
        live = true,
    }
    workflowActionToken, workflowLastToken = token, token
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

-- For a call that is over before the frame ends. Returns whether this token was the live one.
function BBB:DisarmWorkflowAction(token)
    if type(token) ~= "table" then return false end
    token.live = false
    if workflowActionToken == token then
        workflowActionToken = nil
        return true
    end
    return false
end

function BBB:OnWorkflowActionRefusal(event, addonName, action)
    local word = WORKFLOW_REFUSAL_EVENTS[event]
    if not word then return end
    if not workflowOwnAddon(addonName) then return end
    local token = workflowActionToken
    if type(token) ~= "table" or token.live ~= true
        or not workflowTokenInWindow(token) then
        return
    end
    local named = workflowCallName(action)
    if token.call ~= nil and named ~= nil and named ~= token.call then
        -- Another call of ours. Counting it would report a purchase that may have succeeded as
        -- refused.
        return
    end
    token.refusal = {
        reason = word,
        event = event,
        call = named,
        at = workflowFrameClock(),
    }
end

-- `action_blocked`, `action_forbidden` or `unknown`. `unknown` means the client named no refusal,
-- not that the call worked.
function BBB:WorkflowActionRefusal(token)
    if type(token) ~= "table" then return "unknown", nil end
    local refusal = token.refusal
    if type(refusal) ~= "table" then return "unknown", nil end
    return refusal.reason, {
        event = refusal.event, call = refusal.call, at = refusal.at,
    }
end

--- Whether a refusal heard now may be that of a call one of our presses just made, which that press
--- answers for where it stands (ErrorReport.lua says the others in chat).
function BBB:WorkflowActionJustMade()
    return workflowLastToken ~= nil and workflowTokenInWindow(workflowLastToken)
end

-- ── Which auction house ─────────────────────────────────────────────────────

-- The coordinator goes first, because it remembers for the session that the client called the
-- legacy house deprecated. The second value says who answered.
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

-- False once the auction house differs from the one the token was armed under. A token that
-- recorded none holds.
function BBB:WorkflowActionArmHolds(token)
    if type(token) ~= "table" then return false, nil end
    if token.generation == nil then return true, nil end
    if self:WorkflowActionGeneration() ~= token.generation then
        return false, "wrong_generation"
    end
    return true, nil
end

-- ── Where a cancel scan goes on ─────────────────────────────────────────────
--
-- A scan can end before its last auction, so its place is saved in `db.global.workflowScanCursor`: `{
-- generation, sequences = { [planSequence] = { ["<taskUid>|<character>"] = { nextIndex } } } }`. Only
-- one sequence is kept.
local MAX_WORKFLOW_SCAN_CURSOR_TASKS = MAX_WORKFLOW_ACTION_TASKS

-- Stands for an unknown account generation; real ones are positive.
local WORKFLOW_CURSOR_UNSCOPED = 0

-- nil when no readable plan carries this task.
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

-- A new generation or sequence drops every row: a recompiled plan is another list under the same
-- `taskUid`.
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

-- Every character of the task's market runs it over a list of auctions of his own.
local function workflowCursorKey(self, taskUid)
    local ok, who = pcall(self.KnownCharacterKey or self.GetCharacterKey, self)
    return taskUid .. "|" .. (ok and type(who) == "string" and who or "")
end

-- The index to go on at: 1 for a new list, nil without a plan.
function BBB:WorkflowScanCursor(taskUid)
    local plan, sequence = workflowCursorScope(self, taskUid)
    if not plan then return nil end
    local rows = workflowCursorRows(self, sequence)
    local row = rows and rows[workflowCursorKey(self, taskUid)]
    if type(row) ~= "table" or not validSafeInteger(row.nextIndex) then return 1 end
    return row.nextIndex
end

-- The index only moves forward, or a scan would repeat the first auctions and never reach the later
-- ones; `restart` sets it anywhere: to the top after a complete pass, or back by those that have left.
-- Returns the index, or nil and `plan_stale`, `out_of_range`, `regression`, `cursor_full` or
-- `unwritable`.
function BBB:AdvanceWorkflowScanCursor(taskUid, nextIndex, restart)
    local plan, sequence = workflowCursorScope(self, taskUid)
    if not plan then return nil, "plan_stale" end
    -- The lane counts auctions, not the task's items: one item can be in any number of them.
    if not validSafeInteger(nextIndex)
        or nextIndex > BBB.StoredBound(BBB.AH_OWNED_MAX_ROWS, 2000) + 1 then
        return nil, "out_of_range"
    end
    local rows = workflowCursorRows(self, sequence)
    if not rows then return nil, "unwritable" end
    local key = workflowCursorKey(self, taskUid)
    local row = rows[key]
    if restart ~= true and type(row) == "table" and validSafeInteger(row.nextIndex)
        and nextIndex < row.nextIndex then
        return nil, "regression"
    end
    if type(row) ~= "table" then
        local held = 0
        for _ in pairs(rows) do held = held + 1 end
        if held >= MAX_WORKFLOW_SCAN_CURSOR_TASKS then return nil, "cursor_full" end
        row = {}
        rows[key] = row
    end
    row.nextIndex = nextIndex
    return nextIndex, nil
end
