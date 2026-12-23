-- Verify.lua — `/bbb verify`, the READ-ONLY action-capability readout, plus the four
-- `/bbb tasks` read-outs (adapters, receipts, support, search).
--
-- `/bbb verify` says which action families can run on THIS client, why not where they
-- cannot, and what evidence stands behind each answer, as closed tokens the owner
-- pastes into `docs/verification/in-client-<flavor>-<yyyymmdd>.md`. It asks each
-- family only what it CAN do and what it WOULD answer for an idle task, and puts
-- nothing on the wire:
--   1. No restricted call, and none of the three upper adapter rungs as a plain word,
--      appears anywhere in this file (test_action_verify.lua greps them as
--      SUBSTRINGS, with a negative control).
--   2. Only `BBB:DescribeAction` and `BBB:DryRunAction` are called, both pure reads.
--   3. Every cross-file call is pcall'd on its own: the slash handler is not wrapped.
--   4. The suite asserts by counter that a run issues zero server requests.
-- Ships in every TOC, absent from the help list (a checklist tool, not a player
-- command). The record is local, rides no consent lane, and lives under its own
-- `verify` key so a probe run cannot overwrite it.
--
-- It also keeps the session's list of the faults the addon's own boundaries caught and
-- the actions the client blocked or forbade it, for the report `/bbb errors` opens
-- (ErrorReport.lua).

local ADDON_NAME, BBB = ...

-- ── Bounds ──────────────────────────────────────────────────────────────────
--
-- The whole SavedVariables file is one Lua chunk with a limited constant table, so the record is
-- capped and each run replaces it.

-- Refusals the client blamed on this addon. The first ones matter most, so later ones are not kept.
local MAX_REFUSAL_ROWS = 20
-- Refusals blamed on other addons: the newest few, as context.
local MAX_FOREIGN_ROWS = 5
-- A getter another addon hooked can answer a megabyte.
local MAX_TOKEN_BYTES = 40
-- Bytes of one chat line.
local VERIFY_LINE_MAX = 150
-- Room for the line's own words, so the cap never cuts off a cell.
local VERIFY_CELL_MAX = VERIFY_LINE_MAX - 30
local SEPARATOR = " · "

-- Used where the registry gives no cap.
local ADAPTER_ROWS_DEFAULT = 16

-- ── The words this file owns ────────────────────────────────────────────────
--
-- Arrays, because `test_action_verify` walks them.

local AVAILABILITY = { "yes", "no" }

-- `n/a` is for a family that uses no auction house.
local GENERATIONS = { "legacy", "modern", "unknown", "n/a" }

-- What settled the auction house verdict:
-- - scanner: the client said its old auction house script is deprecated
-- - answered: the client's own predicate answered
-- - detected: the functions that exist settled it
-- - ambiguous: they did not, so the verdict is `unknown` and those families are off
-- - unreadable: this build has no `AuctionGeneration`
local GENERATION_EVIDENCE = {
    "scanner", "answered", "detected", "ambiguous", "unreadable",
}

-- The bridge's own words. `unknown` stands for one this build does not know; `none` would deny a
-- plan that is there.
local PLAN_STATES = { "none", "active", "expired", "clockless", "unknown" }

-- Whether the player shares this kind of record. It says nothing about what can run.
local LANE_STATES = { "on", "off" }

-- A missing accessor reports `off`.
local LANES = {
    { name = "tasks", accessor = "TaskSyncAllowed" },
    { name = "ledger", accessor = "LedgerSyncAllowed" },
    { name = "professions", accessor = "ProfessionsSyncAllowed" },
}

local function membership(list)
    local set = {}
    for _, name in ipairs(list) do set[name] = true end
    return set
end

local GENERATION_SET = membership(GENERATIONS)

-- ── Reading without trusting ────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- `_G` can carry another addon's metatable, so reading a global can raise, and nothing wraps the
-- slash handler.
local function readGlobal(name)
    return _G[name]
end

local function globalValue(name)
    local ok, value = pcall(readGlobal, name)
    if not ok then return nil end
    return value
end

-- Not translated, so runs from different languages can be compared.
local function token(value)
    if value == nil then return "absent" end
    local kind = type(value)
    if kind == "boolean" then return value and "true" or "false" end
    if kind == "number" then
        -- NaN first: every comparison below is false for it.
        if value ~= value then return "nan" end
        if value == math.huge then return "inf" end
        if value == -math.huge then return "-inf" end
        if value == math.floor(value) and value >= -2147483648 and value <= 2147483647 then
            return ("%d"):format(value)
        end
        return ("%.4g"):format(value)
    end
    if kind ~= "string" then return kind end
    local safe = BBB.SafeEcho and BBB.SafeEcho(value, MAX_TOKEN_BYTES) or value
    if safe == "" then return "empty" end
    return safe
end

-- On failure `pcall` returns the error text, which must not pass for a value.
local function guarded(self, method, ...)
    local f = self[method]
    if not callable(f) then return false, nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return false, nil end
    return true, value
end

-- Nil where it is absent, raised or not finite.
local function guardedNumber(self, method)
    local ok, value = guarded(self, method)
    if not ok or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

-- ── The private frame ───────────────────────────────────────────────────────
--
-- Unnamed, because a named frame is a global any addon can take. Not AceEvent's either: a bare
-- registration there replaces another module's callback. `Probe.lua` listens for refusals too; this
-- one keeps other addons' refusals apart from ours.
local verifyFrame

local function ensureFrame()
    if verifyFrame then return verifyFrame end
    local create = globalValue("CreateFrame")
    if not callable(create) then return nil end
    local made, frame = pcall(create, "Frame")
    if not made or type(frame) ~= "table" then return nil end
    verifyFrame = frame
    return verifyFrame
end

-- ── The session's error list ────────────────────────────────────────────────
--
-- Each distinct fault once, in memory only. The client's error handler is never set or wrapped: the
-- client would then blame this addon for other addons' faults.

local ERROR_ROWS_MAX = 30
local ERROR_TEXT_BYTES = 240
local errorLog = { rows = {}, index = {}, dropped = 0 }

-- The kinds a fault is noted under.
local ERROR_KINDS = membership({ "startup", "command", "event", "data", "blocked", "forbidden" })

local function clockNow()
    local read = globalValue("time")
    if not callable(read) then return nil end
    local ok, now = pcall(read)
    now = BBB.PlainValue(now)
    if ok and type(now) == "number" and now == now then return now end
    return nil
end

local function noteFault(kind, fault, where)
    if ERROR_KINDS[kind] == nil then return end
    local named, text = pcall(tostring, fault)
    if not named or type(text) ~= "string" then text = "?" end
    if type(where) == "string" and where ~= "" then text = where .. ": " .. text end
    text = BBB.SafeEcho(text, ERROR_TEXT_BYTES)
    local key = kind .. "\0" .. text
    local now = clockNow()
    local row = errorLog.index[key]
    if row ~= nil then
        row.count = row.count + 1
        row.last = now or row.last
        return
    end
    if #errorLog.rows >= ERROR_ROWS_MAX then
        errorLog.dropped = errorLog.dropped + 1
        return
    end
    row = { kind = kind, text = text, count = 1, first = now, last = now }
    errorLog.rows[#errorLog.rows + 1] = row
    errorLog.index[key] = row
end

--- Notes one fault: `kind` is a key of `ERROR_KINDS`, `where` what raised it. Never raises, because
--- callers are already handling a failure.
function BBB.NoteFault(kind, fault, where)
    -- `/bbb errors` exists on Retail and WoW Forever only.
    if BBB.FIRST_OPEN ~= true then return end
    pcall(noteFault, kind, fault, where)
end

--- The list as the report reads it: each `{ kind, text, count, first, last }`, in the order first
--- seen, and how many faults past the cap were only counted. Shared: read only.
function BBB:ErrorLogRows() return errorLog.rows, errorLog.dropped end

function BBB:ClearErrorLog()
    errorLog.rows, errorLog.index, errorLog.dropped = {}, {}, 0
end

-- ── The refusal channel ─────────────────────────────────────────────────────

local PROTECTION_EVENTS = { "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }

-- The stored record holds these same tables, so a refusal after a run is still saved.
local refusals = {}
local foreignRows = {}
local foreignCount = 0
local listenerLive
-- Kept because the count of foreign refusals is a number, which the record cannot share by
-- reference.
local storedRecord
-- The error list listens from load; the record takes refusals only from the first run on.
local recording = false

local function noteRefusal(_, event, addon, action)
    addon, action = BBB.PlainValue(addon), BBB.PlainValue(action)
    if addon == ADDON_NAME then
        BBB.NoteFault(event == "ADDON_ACTION_FORBIDDEN" and "forbidden" or "blocked",
            action == nil and "?" or action)
        if callable(BBB.SayActionBlocked) then pcall(BBB.SayActionBlocked, BBB) end
    end
    if not recording then return end
    if addon == ADDON_NAME then
        if #refusals >= MAX_REFUSAL_ROWS then return end
        refusals[#refusals + 1] = { event = token(event), action = token(action) }
        return
    end
    foreignCount = foreignCount + 1
    foreignRows[#foreignRows + 1] = { addon = token(addon), action = token(action) }
    if #foreignRows > MAX_FOREIGN_ROWS then table.remove(foreignRows, 1) end
    if type(storedRecord) == "table" then
        storedRecord.otherAddonRefusals = foreignCount
    end
end

-- `RegisterEvent` raises on an event the client does not have, so each call also tests that it
-- exists.
local function startListening()
    if listenerLive then return listenerLive end
    local frame = ensureFrame()
    if not frame or not callable(frame.RegisterEvent) then return nil end
    if callable(frame.SetScript) then
        pcall(frame.SetScript, frame, "OnEvent", noteRefusal)
    end
    local state = {}
    for _, name in ipairs(PROTECTION_EVENTS) do
        state[name] = pcall(frame.RegisterEvent, frame, name) and "live" or "unknown"
    end
    listenerLive = state
    return state
end

-- ── The generation ladder's evidence half ───────────────────────────────────

-- Returns the verdict and which step of `BBB:AuctionGeneration` settled it.
local function generationVerdict(self)
    if not callable(self.AuctionGeneration) then return "unknown", "unreadable" end
    local ok, verdict = pcall(self.AuctionGeneration, self)
    if not ok or not GENERATION_SET[verdict] then return "unknown", "unreadable" end

    -- Step 1: the scanner's deprecation mark, only where set. `IsAuctionHouseScannable` would not
    -- do: it answers on every edition with a scanner.
    if callable(self.AuctionScriptDeprecated) then
        local okLatch, latched = pcall(self.AuctionScriptDeprecated, self)
        if okLatch and latched then return verdict, "scanner" end
    end
    -- Step 2: only whether the predicate answered matters; the verdict already holds what it said.
    local predicate = globalValue("IsUsingLegacyAuctionClient")
    if callable(predicate) and pcall(predicate) then
        return verdict, "answered"
    end
    -- Step 3: what the existing functions showed, which the verdict reports.
    if verdict == "unknown" then return verdict, "ambiguous" end
    return verdict, "detected"
end

-- ── Line rendering ──────────────────────────────────────────────────────────

-- Every line of `/bbb verify` goes through here, so each is cut to size and cleaned of `|`.
local function emit(self, text)
    self:Print(BBB.SafeEcho(text, VERIFY_LINE_MAX))
end

-- Packs cells into lines under the limit. `render` is a closure, because `test_locales` finds a
-- fallback text only at the call that resolves it.
local function emitCells(self, cells, render)
    local line
    for _, cell in ipairs(cells) do
        if line == nil then
            line = cell
        elseif #line + #SEPARATOR + #cell > VERIFY_CELL_MAX then
            emit(self, "  " .. render(line))
            line = cell
        else
            line = line .. SEPARATOR .. cell
        end
    end
    if line then emit(self, "  " .. render(line)) end
end

-- ── Building the record ─────────────────────────────────────────────────────

local function adapterRowCap()
    return BBB.StoredBound(BBB.MAX_ACTION_ADAPTER_ROWS, ADAPTER_ROWS_DEFAULT)
end

local function familyIsLoaded(self, family)
    if not callable(self.ActionAdapter) then return false end
    local ok, entry = pcall(self.ActionAdapter, self, family)
    return ok and entry ~= nil
end

local function sortedFamilies(self)
    local out = {}
    local families = BBB.ACTION_FAMILIES
    if type(families) ~= "table" then return out end
    for family in pairs(families) do out[#out + 1] = family end
    -- Sorted, so two runs can be compared.
    table.sort(out)
    return out
end

-- A broken family costs only its own row.
local function describeFamily(self, family)
    local ok, row = pcall(self.DescribeAction, self, family)
    if not ok or type(row) ~= "table" then
        return { available = false, reason = "api_absent", generation = "n/a",
            mode = "read_only", evidence = "unverified_client" }
    end
    local out = {
        available = row.available == true,
        reason = row.reason,
        generation = GENERATION_SET[row.generation] and row.generation or "n/a",
        mode = row.mode,
        evidence = row.evidence,
    }
    -- Read-only families have no task to try.
    if out.available and out.mode ~= "read_only" then
        local asked, code = pcall(self.DryRunAction, self, family, nil)
        out.dryRun = asked and code or nil
    end
    return out
end

local function laneConsent(self)
    local out = {}
    for _, lane in ipairs(LANES) do
        local ok, allowed = guarded(self, lane.accessor)
        out[lane.name] = (ok and allowed == true) and "on" or "off"
    end
    return out
end

local function planBlock(self, record)
    record.planState = "none"
    record.planFresh = false
    local ok, state = guarded(self, "WorkflowPlanState")
    if not ok or type(state) ~= "table" then return end
    -- A word this build does not know stays `unknown`.
    local status = state.status
    record.planState = "unknown"
    for _, name in ipairs(PLAN_STATES) do
        if status == name then record.planState = name end
    end
    record.planFresh = record.planState == "active"
    if type(state.planSequence) == "number" then record.planSequence = state.planSequence end
    if type(state.expiresAt) == "number" then record.planExpiresAt = state.expiresAt end
end

local function buildRecord(self)
    -- Before the walk, so a refusal it provokes is noted.
    startListening()
    recording = true

    -- Some families register only when their window opens. This registers them all, so the answer
    -- is about the client and not about the windows opened so far.
    if callable(self.EnsureActionAdapters) then pcall(self.EnsureActionAdapters, self) end

    local record = {
        at = guardedNumber(self, "ServerNow"),
        version = BBB.version,
        build = "absent", interface = "absent", projectId = "absent",
        realm = "absent", faction = "absent", gameVersion = "absent",
        refusals = refusals,
        otherAddonRows = foreignRows,
        otherAddonRefusals = foreignCount,
    }

    -- From `Probe.lua`, so both commands name the client alike.
    local ok, id = guarded(self, "CapabilityIdentity")
    if ok and type(id) == "table" then
        record.build = token(id.build)
        record.interface = type(id.interface) == "number" and id.interface or "absent"
        record.projectId = type(id.projectId) == "number" and id.projectId or token(id.projectId)
        record.realm = token(id.realm)
        record.faction = token(id.faction)
        record.gameVersion = token(id.gameVersion)
    end

    record.generation, record.generationEvidence = generationVerdict(self)
    record.laneConsent = laneConsent(self)
    planBlock(self, record)

    -- Families past the cap are counted, not dropped unseen.
    local cap = adapterRowCap()
    local rows, kept, dropped, loaded = {}, 0, 0, 0
    for _, family in ipairs(sortedFamilies(self)) do
        if familyIsLoaded(self, family) then loaded = loaded + 1 end
        if kept >= cap then
            dropped = dropped + 1
        else
            rows[family] = describeFamily(self, family)
            kept = kept + 1
        end
    end
    record.adapters = rows
    record.loadedAdapters = loaded
    record.droppedAdapters = dropped > 0 and dropped or nil
    return record
end

-- ── Output ──────────────────────────────────────────────────────────────────

local function identityCells(record)
    return {
        "v" .. token(record.version),
        token(record.gameVersion),
        "build " .. token(record.build),
        "interface " .. token(record.interface),
        "project " .. token(record.projectId),
        "key " .. token(record.realm),
        "faction " .. token(record.faction),
    }
end

local function planCells(record)
    local cells = { "state=" .. record.planState }
    if record.planSequence then cells[#cells + 1] = "seq=" .. token(record.planSequence) end
    -- Seconds left, because that is what the reader wants; the record keeps the timestamp. Left out
    -- where the clock does not read, since unknown is not zero.
    if record.planExpiresAt and record.at then
        local left = record.planExpiresAt - record.at
        if left < 0 then left = 0 end
        cells[#cells + 1] = "expiresIn=" .. token(math.floor(left))
    end
    cells[#cells + 1] = "fresh=" .. token(record.planFresh)
    return cells
end

local function adapterCells(row)
    local cells = {
        "avail=" .. (row.available and "yes" or "no"),
        "reason=" .. token(row.reason),
        "gen=" .. token(row.generation),
        "mode=" .. token(row.mode),
        "evidence=" .. token(row.evidence),
    }
    if row.dryRun then cells[#cells + 1] = "dry=" .. token(row.dryRun) end
    return cells
end

local function printRecord(self, record)
    emit(self, BBB.LocaleLabel("VERIFY_HEADER",
        "Action verify: it reads this client and changes nothing."))
    emitCells(self, identityCells(record), function(line)
        return BBB.FormatLabel("VERIFY_IDENTITY", "identity: %s", line)
    end)
    emit(self, "  " .. BBB.FormatLabel("VERIFY_GENERATION",
        "auction generation: %s (evidence: %s)",
        record.generation, record.generationEvidence))
    emitCells(self, planCells(record), function(line)
        return BBB.FormatLabel("VERIFY_PLAN", "task list: %s", line)
    end)

    local lanes = {}
    for _, lane in ipairs(LANES) do
        lanes[#lanes + 1] = lane.name .. "=" .. record.laneConsent[lane.name]
    end
    emitCells(self, lanes, function(line)
        return BBB.FormatLabel("VERIFY_LANES", "lanes: %s", line)
    end)

    -- One sentence instead of a row of `not_loaded` per family; the record keeps them all.
    if record.loadedAdapters == 0 then
        emit(self, "  " .. BBB.LocaleLabel("VERIFY_NO_ADAPTERS",
            "None of the addon's actions loaded, so none of them can run. Reinstall the addon."))
    else
        local families = {}
        for family in pairs(record.adapters) do families[#families + 1] = family end
        table.sort(families)
        local leader
        local function renderRow(line)
            return BBB.FormatLabel("VERIFY_ADAPTER_ROW", "%s: %s", leader, line)
        end
        for _, family in ipairs(families) do
            leader = family
            emitCells(self, adapterCells(record.adapters[family]), renderRow)
        end
    end

    local seen = {}
    for _, row in ipairs(record.refusals) do
        seen[#seen + 1] = row.event .. "/" .. row.action
    end
    if #seen == 0 then seen[1] = "none" end
    emitCells(self, seen, function(line)
        return BBB.FormatLabel("VERIFY_REFUSAL_ROW", "refusals: %s", line)
    end)

    local foreign = { "count=" .. token(record.otherAddonRefusals) }
    for _, row in ipairs(record.otherAddonRows) do
        foreign[#foreign + 1] = row.addon .. "/" .. row.action
    end
    emitCells(self, foreign, function(line)
        return BBB.FormatLabel("VERIFY_FOREIGN_REFUSAL_ROW", "other addons: %s", line)
    end)
end

-- Replaces the stored record. Nil where there is no database.
local function storeRecord(self, record)
    if not callable(self.GlobalTable) then return nil end
    local ok, store = pcall(self.GlobalTable, self, "verify")
    if not ok or type(store) ~= "table" then return nil end
    for key in pairs(store) do store[key] = nil end
    for key, value in pairs(record) do store[key] = value end
    storedRecord = store
    return true
end

-- ── The published surface ───────────────────────────────────────────────────

BBB._seams.ActionVerifyLimits = function()
    return {
        adapters = BBB.StoredBound(BBB.MAX_ACTION_ADAPTER_ROWS, ADAPTER_ROWS_DEFAULT),
        refusals = MAX_REFUSAL_ROWS,
        foreign = MAX_FOREIGN_ROWS,
        tokenBytes = MAX_TOKEN_BYTES,
        line = VERIFY_LINE_MAX,
    }
end

--- Copies, so a test cannot change the originals.
BBB._seams.ActionVerifyVocabularies = function()
    local function copy(list)
        local out = {}
        for index, value in ipairs(list) do out[index] = value end
        return out
    end
    return {
        availability = copy(AVAILABILITY),
        generation = copy(GENERATIONS),
        generationEvidence = copy(GENERATION_EVIDENCE),
        planState = copy(PLAN_STATES),
        lane = copy(LANE_STATES),
    }
end

--- Must not raise: nothing wraps the slash handler.
function BBB:RunActionVerify()
    local record = buildRecord(self)
    printRecord(self, record)
    local stored = storeRecord(self, record)
    -- The client writes SavedVariables only on /reload, logout or quit.
    emit(self, stored
        and BBB.LocaleLabel("VERIFY_RECORDED",
            "/reload or logging out saves the lines above to SavedVariables.")
        or BBB.LocaleLabel("VERIFY_NOT_RECORDED",
            "Copy the lines above into the in-client checklist."
            .. " This client could not store the record."))
end

-- ── The four `/bbb tasks` read-outs ────────────────────────────────────────
--
-- Every call is guarded, because a raise in the slash handler would cost the whole `/bbb` command.
-- What cannot be read is said so, never shown as zero.

local function guardedTable(self, method)
    local fn = self[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, self)
    if not ok or type(value) ~= "table" then return nil end
    return value
end

--- Reads a `db.global` table without creating it, which `BBB:GlobalTable` would do.
local function peekGlobal(self, name)
    local db = self.db
    if type(db) ~= "table" then return nil end
    local ok, section = pcall(function() return db.global[name] end)
    if not ok or type(section) ~= "table" then return nil end
    return section
end

--- `/bbb tasks adapters`
function BBB:PrintWorkflowAdapters()
    if not self.Print then return end
    local families = BBB.ACTION_FAMILIES
    if type(families) ~= "table" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_ADAPTERS_NONE",
            "No task action can run this session."))
        return
    end
    self:Print(BBB.LocaleLabel("CMD_TASKS_ADAPTER_HEADER",
        "Task actions on this game version:"))
    -- Some families register only when their window opens, so all are registered first.
    if type(self.EnsureActionAdapters) == "function" then pcall(self.EnsureActionAdapters, self) end
    local names = {}
    for family in pairs(families) do names[#names + 1] = family end
    table.sort(names)
    for _, family in ipairs(names) do
        local registered = false
        if type(self.ActionAdapter) == "function" then
            local okAdapter, adapter = pcall(self.ActionAdapter, self, family)
            registered = okAdapter and adapter ~= nil
        end
        local on = false
        if type(self.ActionFamilyEnabled) == "function" then
            local okOn, answer = pcall(self.ActionFamilyEnabled, self, family)
            on = okOn and answer == true
        end
        local state
        if not registered then
            state = BBB.LocaleLabel("CMD_TASKS_ADAPTER_UNSUPPORTED", "not offered here")
        elseif on then
            state = BBB.LocaleLabel("CMD_TASKS_ADAPTER_ON", "on")
        else
            state = BBB.LocaleLabel("CMD_TASKS_ADAPTER_OFF", "switched off")
        end
        self:Print("  " .. BBB.FormatLabel("CMD_TASKS_ADAPTER_STATE", "%s: %s",
            family, state))
    end
end

--- `/bbb tasks receipts`. Without a desktop app nothing waits for one, so that header is left out
--- and the ledger line is the local store's.
function BBB:PrintWorkflowQueues()
    if not self.Print then return end
    local standalone = false
    if type(self.IsStandalone) == "function" then
        local ok, answer = pcall(self.IsStandalone, self)
        standalone = ok and answer == true
    end
    local indent = standalone and "" or "  "
    if not standalone then
        self:Print(BBB.LocaleLabel("CMD_TASKS_QUEUES_HEADER",
            "Evidence waiting for the desktop app:"))
    end

    -- Absent where the receipt collector did not load.
    local ceiling = tonumber(BBB.MAX_WORKFLOW_RECEIPT_ROWS)
    if ceiling then
        local receipts = peekGlobal(self, "workflowReceipts")
        local rows = 0
        if receipts and type(receipts.rows) == "table" then rows = #receipts.rows end
        -- The cap in force, which a plan can set. `WorkflowReceiptQueueCap` only reads it; asking
        -- for the capacity would create the store.
        local cap = ceiling
        if type(self.WorkflowReceiptQueueCap) == "function" then
            local okCap, published = pcall(self.WorkflowReceiptQueueCap, self)
            published = okCap and tonumber(published) or nil
            if published and published > 0 then cap = published end
        end
        self:Print(indent .. BBB.FormatLabel("CMD_TASKS_RECEIPT_QUEUE",
            "task results waiting for the desktop app: %d (limit %d)",
            rows, cap))
        -- Receipts that must not be lost (the player's answer, a refusal, an observed outcome) are
        -- kept past the cap, up to this ceiling.
        if cap < ceiling then
            self:Print(indent .. BBB.FormatLabel("CMD_TASKS_RECEIPT_CEILING",
                "receipts this addon must not drop are kept past that, up to %d",
                ceiling))
        end
        local dropped = receipts and tonumber(receipts.overflow) or 0
        if dropped > 0 then
            self:Print(indent .. (dropped == 1
                and BBB.FormatLabel("CMD_TASKS_RECEIPT_OVERFLOW_ONE",
                    "%d task receipt was dropped because the queue was full", dropped)
                or BBB.FormatLabel("CMD_TASKS_RECEIPT_OVERFLOW",
                    "%d task receipts were dropped because the queue was full", dropped)))
        end
    else
        self:Print(indent .. BBB.LocaleLabel("CMD_TASKS_RECEIPT_UNREADABLE",
            "task receipts: that queue cannot be read"))
    end

    local ledger = guardedTable(self, "LedgerState")
    if ledger and ledger.localOnly == true then
        -- The same texts as the Ledger section's footer.
        local rows = tonumber(ledger.rows) or 0
        local capacity = tonumber(ledger.localCapacity) or tonumber(ledger.capacity) or 0
        local days = tonumber(ledger.retainDays) or 0
        self:Print(rows == 1
            and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_RETAINED_ONE",
                "%d row of %d kept on this computer. Rows older than %d days are removed.",
                rows, capacity, days)
            or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_RETAINED_MANY",
                "%d rows of %d kept on this computer. Rows older than %d days are removed.",
                rows, capacity, days))
        local history = tonumber(ledger.priorRows) or 0
        if history > 0 then
            self:Print(BBB.FormatLabel("UI_LEDGER_FOOTER_APP_HISTORY",
                "Rows recorded while the desktop app was connected also stay on this computer: %d.",
                history))
        end
        local refused = tonumber(ledger.localRefused) or 0
        if refused > 0 then
            self:Print(refused == 1
                and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
                    "The Ledger is full: %d entry was not recorded.", refused)
                or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
                    "The Ledger is full: %d entries were not recorded.", refused))
        end
        local unkeyable = tonumber(ledger.unkeyable) or 0
        if unkeyable > 0 then
            self:Print(unkeyable == 1
                and BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE_ONE",
                    "%d invoice was seen but not recorded:"
                    .. " the game gives no server time", unkeyable)
                or BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE",
                    "%d invoices were seen but not recorded:"
                    .. " the game gives no server time", unkeyable))
        end
    elseif ledger then
        self:Print(indent .. BBB.FormatLabel("CMD_TASKS_LEDGER_QUEUE",
            "your transactions: %d kept (limit %d)", tonumber(ledger.rows) or 0,
            tonumber(ledger.capacity) or 0))
        local lost = tonumber(ledger.overflowLost) or 0
        if lost > 0 then
            self:Print(indent .. (lost == 1
                and BBB.FormatLabel("CMD_TASKS_LEDGER_OVERFLOW_ONE",
                    "%d row was dropped because the queue was full", lost)
                or BBB.FormatLabel("CMD_TASKS_LEDGER_OVERFLOW",
                    "%d rows were dropped because the queue was full", lost)))
        end
        local unkeyable = tonumber(ledger.unkeyable) or 0
        if unkeyable > 0 then
            self:Print(indent .. (unkeyable == 1
                and BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE_ONE",
                    "%d invoice was seen but not recorded:"
                    .. " the game gives no server time", unkeyable)
                or BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE",
                    "%d invoices were seen but not recorded:"
                    .. " the game gives no server time", unkeyable)))
        end
    else
        self:Print(indent .. BBB.LocaleLabel("CMD_TASKS_LEDGER_UNREADABLE",
            "your own transaction evidence: that queue cannot be read"))
    end
end

-- Set when this session changed the declaration. The desktop app reads it from disk, where the old
-- one stays until the client saves.
local declarationRewritten = false

--- Publishes what this build can read, for the desktop app. Returns what `PublishWorkflowSupport`
--- does.
function BBB:DeclareWorkflowSupport()
    local changed = self:PublishWorkflowSupport()
    if changed == true then declarationRewritten = true end
    return changed
end

--- `/bbb tasks support`
function BBB:PrintWorkflowSupport()
    if not self.Print then return end
    local declared = self:WorkflowSupportDeclaration()
    self:Print(BBB.FormatLabel("CMD_TASKS_SUPPORT_LINE",
        "addon %s reads task lists %s, receipts %s, ledger %s, professions %s",
        tostring(declared.addonVersion),
        table.concat(declared.planSchemaVersions, ","),
        table.concat(declared.receiptSchemaVersions, ","),
        table.concat(declared.ledgerSchemaVersions, ","),
        table.concat(declared.professionsSchemaVersions, ",")))
    local changed = self:DeclareWorkflowSupport()
    local standalone = false
    if type(self.IsStandalone) == "function" then
        local ok, alone = pcall(self.IsStandalone, self)
        standalone = ok and alone == true
    end
    if changed == nil then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SUPPORT_UNWRITTEN",
            "This addon could not tell the desktop app what it reads."))
    elseif declarationRewritten and not standalone then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SUPPORT_STALE",
            "The desktop app still has older details about what this addon can read."
            .. " /reload or log out to update them."))
    end
end

--- `/bbb tasks search`
function BBB:PrintWorkflowSearchBudget()
    if not self.Print then return end
    local budget = self.WorkflowSearchBudget
    if type(budget) ~= "function" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_SEARCH_UNREADABLE",
            "The auction house search budget cannot be read."))
        return
    end
    local ok, spent, ceiling, remaining = pcall(budget, self)
    if ok and type(spent) == "number" and ceiling == nil and remaining == nil then
        -- This client has no limit on searches.
        self:Print(BBB.FormatLabel("CMD_TASKS_SEARCH_COUNT",
            "auction house searches this visit: %d", spent))
    elseif not ok or type(spent) ~= "number" or type(ceiling) ~= "number" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_SEARCH_UNREADABLE",
            "The auction house search budget cannot be read."))
        return
    else
        remaining = tonumber(remaining) or math.max(0, ceiling - spent)
        if remaining <= 0 then
            self:Print(BBB.FormatLabel("CMD_TASKS_SEARCH_BUDGET_SPENT",
                "No auction house searches left this visit (%d of %d); reopen it to search"
                .. " again.", spent, ceiling))
        else
            self:Print(BBB.FormatLabel("CMD_TASKS_SEARCH_REMAINING",
                "auction house searches this visit: %d of %d used", spent, ceiling))
        end
    end
    -- The client has one query slot, so its holder decides whether a task can search.
    local coordinator = guardedTable(self, "AHCoordinatorState")
    if not coordinator then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SEARCH_SLOT_UNREADABLE",
            "who is using the auction house search: unknown"))
        return
    end
    -- A held slot with nothing readable gets its own word instead of "nil".
    local active = coordinator.active
    local holder = nil
    if type(active) == "table" then
        local subject = active.itemKey or active.id
        if active.band ~= nil then
            holder = tostring(active.band) .. " " .. tostring(subject or "?")
        elseif subject ~= nil then
            holder = tostring(subject)
        else
            holder = BBB.LocaleLabel("CMD_TASKS_SEARCH_SLOT_HELD", "held, unreadable")
        end
    end
    self:Print("  " .. BBB.FormatLabel("CMD_TASKS_SEARCH_SLOT",
        "auction house query slot: %s", holder
            and BBB.SafeEcho(holder, BBB.ECHO_MAX)
            or BBB.LocaleLabel("CMD_TASKS_SEARCH_SLOT_FREE", "free")))
end

-- `FIRST_OPEN` is set only on Retail and WoW Forever, by a file loaded before this one. Listening
-- from load lets the error list hear every refusal.
if BBB.FIRST_OPEN == true then startListening() end
