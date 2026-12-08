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
-- It also keeps `/bbb errors`, the session's list of the faults the addon's own
-- boundaries caught and the actions the client blocked or forbade it, for a bug report.

local ADDON_NAME, BBB = ...

-- ── Bounds ──────────────────────────────────────────────────────────────────
-- As Probe.lua's: the SavedVariables file is ONE chunk sharing an 18-bit constant
-- table, so the record is capped, and a run REPLACES it.

-- Refusals the client blamed on THIS addon; past the cap new rows are refused (the
-- first after a run is the one a diagnosis wants).
local MAX_REFUSAL_ROWS = 20
-- Refusals blamed on other addons: a ring of the newest five, since they are context
-- for what just happened, not evidence about us.
local MAX_FOREIGN_ROWS = 5
-- Every client-answered string goes through BBB.SafeEcho at this cap (a hooked getter
-- can answer a megabyte; `|` is stripped).
local MAX_TOKEN_BYTES = 40
-- One chat line's ceiling in bytes, applied to the composed line so no client answer
-- can widen it.
local VERIFY_LINE_MAX = 150
-- What a packed line's CELLS may take, the rest reserved for the block's wrapper, so
-- the byte cap never trims a cell off the end (a missing verdict reads as unrecorded).
local VERIFY_CELL_MAX = VERIFY_LINE_MAX - 30
local SEPARATOR = " · "

-- The default adapter-row cap; the live value is the registry's own constant, read at
-- call time (adapterRowCap).
local ADAPTER_ROWS_DEFAULT = 16

-- ── The vocabularies this file owns ─────────────────────────────────────────
-- Arrays, because test_action_verify.lua asserts every printed token is a member by
-- walking them. Reason, mode, dry-run verdict and evidence kind are Actions.lua's.

-- Whether a family can run, as a word like every other cell.
local AVAILABILITY = { "yes", "no" }

-- The auction-house verdicts; `n/a` fills the cell for a family with no house in it.
local GENERATIONS = { "legacy", "modern", "unknown", "n/a" }

-- WHICH rung of `BBB:AuctionGeneration`'s ladder (Constants.lua) answered, kept apart
-- from the verdict because "the client says legacy" and "no predicate" differ:
--   scanner    the scanner's deprecation latch is set (a latched realm is modern
--              whatever the raw predicate says).
--   answered   the client's own discriminator answered.
--   detected   feature detection over the two namespaces settled it (a predicate
--              that RAISED falls through to here).
--   ambiguous  detection could not settle it: the verdict is `unknown` and every
--              auction-house family is visibly off.
--   unreadable this build publishes no discriminator at all.
-- The verdict itself comes only from the shipped accessor; no auction-house symbol is
-- named here.
local GENERATION_EVIDENCE = {
    "scanner", "answered", "detected", "ambiguous", "unreadable",
}

-- The bridge's read-time plan verdict, COPIED, never recomputed. `unknown` is this
-- file's word for one a later bridge answers that this build does not know (`none`
-- would deny a plan that is there); an ABSENT plan surface is still `none`.
local PLAN_STATES = { "none", "active", "expired", "clockless", "unknown" }

-- A lane's RECORDING state, never an availability verdict; one cell per lane, since
-- "ledger granted, tasks revoked" is a real state.
local LANE_STATES = { "on", "off" }

-- The three upload lanes and their accessors. A lane whose accessor this build lacks
-- reports `off`. No family's availability moves with any of them (so `consent_off` is
-- no reason).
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

-- A named upvalue under pcall rather than a closure per call: `_G` can carry another
-- addon's metatable, and the slash handler is not wrapped.
local function readGlobal(name)
    return _G[name]
end

--- The value of a global, or nil where reading it raised. `name` is always a
--- literal spelled in this file, never a name taken from data.
local function globalValue(name)
    local ok, value = pcall(readGlobal, name)
    if not ok then return nil end
    return value
end

-- A value as a stable, untranslated token (`true`, `absent`, `50504`): the owner pastes
-- these and diffs runs across locales.
local function token(value)
    if value == nil then return "absent" end
    local kind = type(value)
    if kind == "boolean" then return value and "true" or "false" end
    if kind == "number" then
        -- NaN first: every comparison below would answer false.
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

-- pcall's second return is the ERROR MESSAGE on failure, also a string, so the success
-- flag is read first: otherwise an error text would be stored as a realm key.
local function guarded(self, method, ...)
    local f = self[method]
    if not callable(f) then return false, nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return false, nil end
    return true, value
end

-- The method's number, or nil where it is absent, raised, or not finite.
local function guardedNumber(self, method)
    local ok, value = guarded(self, method)
    if not ok or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

-- ── The private frame ───────────────────────────────────────────────────────
-- UNNAMED (a named frame is a global any addon can take) and never AceEvent's frame
-- (a bare registration there replaces another module's callback). A SECOND refusal
-- listener beside Probe.lua's, on purpose: this one splits refusals by the addon the
-- client blamed, so other addons' refusals cannot fill our rows. Both frames receive
-- every event; neither takes anything from the other.
local verifyFrame

local function ensureFrame()
    if verifyFrame then return verifyFrame end
    -- Through the guarded read: a bare `_G.X` under a hostile `__index` raises.
    local create = globalValue("CreateFrame")
    if not callable(create) then return nil end
    local made, frame = pcall(create, "Frame")
    if not made or type(frame) ~= "table" then return nil end
    verifyFrame = frame
    return verifyFrame
end

-- ── The session's error list ────────────────────────────────────────────────
-- Each distinct fault once, with its count and when it was first and last seen, in the
-- order first seen; past the cap a new one is only counted. Held in memory alone: nothing
-- is saved or uploaded, and the client's error handler is never set or wrapped, since a
-- handler of ours would have the client blame this addon for other addons' faults.

local ERROR_ROWS_MAX = 30
local ERROR_TEXT_BYTES = 240
local errorLog = { rows = {}, index = {}, dropped = 0 }

-- The kinds a fault is noted under, each the word its row leads with.
local ERROR_KINDS = {
    startup = function() return BBB.LocaleLabel("ERRORS_KIND_STARTUP", "Startup") end,
    command = function() return BBB.LocaleLabel("ERRORS_KIND_COMMAND", "Command") end,
    event = function() return BBB.LocaleLabel("ERRORS_KIND_EVENT", "Event") end,
    data = function() return BBB.LocaleLabel("ERRORS_KIND_DATA", "Data") end,
    blocked = function() return BBB.LocaleLabel("ERRORS_KIND_BLOCKED", "Blocked") end,
    forbidden = function() return BBB.LocaleLabel("ERRORS_KIND_FORBIDDEN", "Forbidden") end,
}

local function clockNow()
    local read = globalValue("time")
    if not callable(read) then return nil end
    local ok, now = pcall(read)
    now = BBB.PlainValue(now)
    if ok and type(now) == "number" and now == now then return now end
    return nil
end

local function clockText(at)
    local format = globalValue("date")
    if type(at) ~= "number" or not callable(format) then return "?" end
    local ok, text = pcall(format, "%H:%M:%S", at)
    if ok and type(text) == "string" and text ~= "" then return text end
    return "?"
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

--- Note one fault on the session's error list: `kind` one of ERROR_KINDS' names, `fault`
--- the error, `where` (optional) what raised it. Never raises: every boundary calls it
--- from its own failure path.
function BBB.NoteFault(kind, fault, where)
    -- The list is read on Retail and WoW Forever alone.
    if BBB.FIRST_OPEN ~= true then return end
    pcall(noteFault, kind, fault, where)
end

-- ── The refusal channel ─────────────────────────────────────────────────────

local PROTECTION_EVENTS = { "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }

-- This session's refusals. The stored record REFERENCES these tables, so a refusal
-- provoked after a run still reaches SavedVariables at the next flush.
local refusals = {}
local foreignRows = {}
local foreignCount = 0
local listenerLive
-- The record last stored, so the foreign COUNTER (a number, not shareable by
-- reference) stays current between runs.
local storedRecord
-- The listener runs from load for the error list; the record takes refusals only from
-- the first run on.
local recording = false

local function noteRefusal(_, event, addon, action)
    addon, action = BBB.PlainValue(addon), BBB.PlainValue(action)
    if addon == ADDON_NAME then
        BBB.NoteFault(event == "ADDON_ACTION_FORBIDDEN" and "forbidden" or "blocked",
            action == nil and "?" or action)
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

-- Register once per session. RegisterEvent raises on an event the client does not
-- publish, so a pcall'd registration is a safe existence test.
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

-- Which rung of `BBB:AuctionGeneration`'s ladder answered, settled from the addon's
-- own accessors plus that verdict, never a second reading of the discriminator.
local function generationVerdict(self)
    if not callable(self.AuctionGeneration) then return "unknown", "unreadable" end
    local ok, verdict = pcall(self.AuctionGeneration, self)
    if not ok or not GENERATION_SET[verdict] then return "unknown", "unreadable" end

    -- Rung 1: the AUCTION_HOUSE_SCRIPT_DEPRECATED latch Scanner.lua owns, only where
    -- SET (the ladder's own rung 1). Not IsAuctionHouseScannable, which answers on every
    -- flavor carrying Scanner.lua whatever decided the verdict.
    if callable(self.AuctionScriptDeprecated) then
        local okLatch, latched = pcall(self.AuctionScriptDeprecated, self)
        if okLatch and latched then return verdict, "scanner" end
    end
    -- Rung 2: the client's discriminator. Only whether it answered is consulted: the
    -- verdict above is the single reading of it.
    local predicate = globalValue("IsUsingLegacyAuctionClient")
    if callable(predicate) and pcall(predicate) then
        return verdict, "answered"
    end
    -- Rung 3: feature detection, whose outcome the verdict itself reports.
    if verdict == "unknown" then return verdict, "ambiguous" end
    return verdict, "detected"
end

-- ── Line rendering ──────────────────────────────────────────────────────────

-- Every printed line passes through here, making the byte ceiling and `|` stripping
-- properties of the surface.
local function emit(self, text)
    self:Print(BBB.SafeEcho(text, VERIFY_LINE_MAX))
end

-- Pack `name=verdict` cells into lines under the ceiling, each handed to its block's
-- renderer. `render` is a closure rather than a key passed through parameters because
-- test_locales.lua finds each inline fallback only at a resolver CALL; a key routed
-- through a helper would escape that check.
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

-- Whether a file has registered for this family, through the registry's accessor.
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
    -- Sorted, not a hand-kept list that could drift from the registry; diffing two
    -- runs needs only a stable order.
    table.sort(out)
    return out
end

-- One family's row; each registry call is pcall'd, so a broken family costs its row.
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
    -- A dry run only where it means something: not for an unavailable family, nor a
    -- read-only surface (no task kind).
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
    -- Matched by walking the declared set, so an unknown word becomes `unknown`.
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
    -- Started BEFORE the walk, so a refusal the walk provokes is caught.
    startListening()
    recording = true

    -- Knock on the lazily-registering families once (Actions.lua
    -- EnsureActionAdapters, shared with `/bbb probe`), so the readout answers for the
    -- client rather than for the windows this session opened.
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

    -- The identity block from Probe.lua's CapabilityIdentity, so the two surfaces
    -- agree on the client; absent or raising leaves every cell `absent`.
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

    -- One row per declared family, bounded; what the bound drops is COUNTED and
    -- printed.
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
    -- SECONDS REMAINING, not the stamp: whether the plan outlives the session is the
    -- question. The stamp stays in the RECORD. Omitted where the clock is unreadable
    -- (an unknown remainder is not zero).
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
    -- Two facts that always exist, so a sentence rather than packed cells.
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

    -- A fresh install's all-`not_loaded` rows say it once; the RECORD still carries
    -- every family, uniform for diffing.
    if record.loadedAdapters == 0 then
        emit(self, "  " .. BBB.LocaleLabel("VERIFY_NO_ADAPTERS",
            "No action adapter has registered on this"
            .. " client; every family reads as absent."))
    else
        local families = {}
        for family in pairs(record.adapters) do families[#families + 1] = family end
        table.sort(families)
        -- One renderer for every row, closing over the moving family name.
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

-- Replace the stored record, never append. Nil where no database could be reached,
-- which the closing line reports instead of claiming a record.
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

--- The five caps this readout is built against, as a fresh table.
BBB._seams.ActionVerifyLimits = function()
    return {
        adapters = BBB.StoredBound(BBB.MAX_ACTION_ADAPTER_ROWS, ADAPTER_ROWS_DEFAULT),
        refusals = MAX_REFUSAL_ROWS,
        foreign = MAX_FOREIGN_ROWS,
        tokenBytes = MAX_TOKEN_BYTES,
        line = VERIFY_LINE_MAX,
    }
end

--- This file's vocabularies as fresh copies.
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

--- `/bbb verify`: read this client, print the result, replace the local record. Never
--- raises (the slash handler is not wrapped).
function BBB:RunActionVerify()
    local record = buildRecord(self)
    printRecord(self, record)
    local stored = storeRecord(self, record)
    -- SavedVariables flush only on /reload, logout or quit, so the line says what puts
    -- the record on disk.
    emit(self, stored
        and BBB.LocaleLabel("VERIFY_RECORDED",
            "Copy the lines above into the in-client checklist; /reload"
            .. " or log out also writes them to SavedVariables.")
        or BBB.LocaleLabel("VERIFY_NOT_RECORDED",
            "Copy the lines above into the in-client checklist."
            .. " This client could not store the record."))
end

-- A row's line: its kind's word, then how often and when, then the fault itself.
local function errorLine(row)
    local kind = ERROR_KINDS[row.kind]()
    if row.count == 1 then
        return "  " .. BBB.FormatLabel("ERRORS_ROW_ONCE", "%s at %s: %s", kind,
            clockText(row.first), row.text)
    end
    return "  " .. BBB.FormatLabel("ERRORS_ROW", "%s %d times, first at %s, last at %s: %s",
        kind, row.count, clockText(row.first), clockText(row.last), row.text)
end

--- `/bbb errors` lists this session's faults and opens the feedback address ready to copy;
--- `/bbb errors clear` empties the list. Answers false for any other word.
function BBB:PrintErrorLog(arg)
    if arg == "clear" then
        errorLog.rows, errorLog.index, errorLog.dropped = {}, {}, 0
        self:Print(BBB.LocaleLabel("ERRORS_CLEARED", "Error list cleared."))
        return true
    end
    if arg ~= "" then return false end
    local rows = errorLog.rows
    if #rows == 0 and errorLog.dropped == 0 then
        self:Print(BBB.LocaleLabel("ERRORS_NONE", "No errors this session."))
        return true
    end
    local lines = { BBB.FormatLabel("ERRORS_HEADER", "Errors this session, version %s:",
        BBB.SafeEcho(BBB.version or "?", MAX_TOKEN_BYTES)) }
    for i = 1, #rows do lines[#lines + 1] = errorLine(rows[i]) end
    if errorLog.dropped > 0 then
        lines[#lines + 1] = "  " .. BBB.FormatLabel("ERRORS_DROPPED", "%d more not kept.",
            errorLog.dropped)
    end
    -- The Help tab's own copy box, where the window can open it.
    local address = type(BBB.FEEDBACK_URL) == "string" and BBB.FEEDBACK_URL or BBB.WEBSITE_URL
    local ui, opened = BBB.UI, false
    if type(ui) == "table" and callable(ui.ShowWebsiteAddress) and type(address) == "string" then
        local ok, shown = pcall(ui.ShowWebsiteAddress, address)
        opened = ok and shown == true
    end
    if opened then
        lines[#lines + 1] = BBB.LocaleLabel("ERRORS_REPORT_BOX",
            "To report them, copy the address in the box.")
    else
        lines[#lines + 1] = BBB.FormatLabel("ERRORS_REPORT_AT", "Report them at %s.",
            (tostring(address or ""):gsub("^%a+://", "")))
    end
    if callable(self.PrintReport) then
        self:PrintReport(lines)
    else
        for _, line in ipairs(lines) do self:Print(line) end
    end
    return true
end

-- ── The four `/bbb tasks` read-outs ────────────────────────────────────────
-- Each reads accessors other files publish, feature-detected, because a raise inside
-- the slash handler costs the whole `/bbb` surface. An unreadable subject is reported,
-- never shown as zero.

--- Ask a published accessor for a table, or nil where it is absent or raised.
local function guardedTable(self, method)
    local fn = self[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, self)
    if not ok or type(value) ~= "table" then return nil end
    return value
end

--- Peek at a db.global sub-table without creating it: unlike BBB:GlobalTable, a
--- diagnostic must not write bookkeeping into SavedVariables. A corrupt section reads
--- as absent.
local function peekGlobal(self, name)
    local db = self.db
    if type(db) ~= "table" then return nil end
    local ok, section = pcall(function() return db.global[name] end)
    if not ok or type(section) ~= "table" then return nil end
    return section
end

--- `/bbb tasks adapters` — every declared action family and the state it is in.
function BBB:PrintWorkflowAdapters()
    if not self.Print then return end
    local families = BBB.ACTION_FAMILIES
    if type(families) ~= "table" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_ADAPTERS_NONE",
            "No action family is loaded at all."))
        return
    end
    self:Print(BBB.LocaleLabel("CMD_TASKS_ADAPTER_HEADER",
        "Action families here:"))
    -- Knock on every lazily registered family first, as /bbb verify and /bbb probe do,
    -- so the readout answers for the client rather than for the windows this session
    -- opened.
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
        -- The registry's own answer: both switches, this release's switch-off and the
        -- adapter's own vote.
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

--- `/bbb tasks receipts` — both evidence queues, their caps and their overflow. A
--- standalone install (Bridge.lua `IsStandalone`) has no app to wait for, so the header
--- is skipped, and its ledger line is the local store's own count and refusals.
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

    -- BBB.MAX_WORKFLOW_RECEIPT_ROWS mirrors the collector's structural ceiling; a build
    -- whose collector never loaded publishes none (the else branch below).
    local ceiling = tonumber(BBB.MAX_WORKFLOW_RECEIPT_ROWS)
    if ceiling then
        local receipts = peekGlobal(self, "workflowReceipts")
        local rows = 0
        if receipts and type(receipts.rows) == "table" then rows = #receipts.rows end
        -- The denominator is the cap the receipt gate enforces (the plan's
        -- `receiptQueueMax`, else the shipped default), read through the collector's
        -- pure cap accessor because the capacity reading creates the store.
        local cap = ceiling
        if type(self.WorkflowReceiptQueueCap) == "function" then
            local okCap, published = pcall(self.WorkflowReceiptQueueCap, self)
            published = okCap and tonumber(published) or nil
            if published and published > 0 then cap = published end
        end
        self:Print(indent .. BBB.FormatLabel("CMD_TASKS_RECEIPT_QUEUE",
            "task receipts: %d of %d", rows, cap))
        -- The ceiling is said on its own line where it differs: protected rows (the
        -- player's answer, a refusal, an observed outcome) are kept past the cap up to it.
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
        -- The local store, in the footer's own words: its count against its own cap and
        -- the days a row is kept, and the rows a full store could not keep.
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
                    "%d more row could not be recorded because the ledger on this computer"
                    .. " is full.", refused)
                or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
                    "%d more rows could not be recorded because the ledger on this computer"
                    .. " is full.", refused))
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
            "your own transaction evidence: %d of %d", tonumber(ledger.rows) or 0,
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

-- Whether this session rewrote the declaration: the helper reads it off disk, which
-- holds the older one until SavedVariables flush.
local declarationRewritten = false

--- Publish the declaration (Core.lua's OnEnable, and `/bbb tasks support`), remembering
--- for the session whether the stored one changed. Answers PublishWorkflowSupport's.
function BBB:DeclareWorkflowSupport()
    local changed = self:PublishWorkflowSupport()
    if changed == true then declarationRewritten = true end
    return changed
end

--- `/bbb tasks support` — the schema declaration this build writes for the helper.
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
    -- A raising or absent reader is not standalone, so the line stands.
    local standalone = false
    if type(self.IsStandalone) == "function" then
        local ok, alone = pcall(self.IsStandalone, self)
        standalone = ok and alone == true
    end
    if changed == nil then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SUPPORT_UNWRITTEN",
            "The declaration for the desktop app could not be stored."))
    elseif declarationRewritten and not standalone then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SUPPORT_STALE",
            "The desktop app is still reading an older"
            .. " declaration. /reload or log out to publish this one."))
    end
end

--- `/bbb tasks search` — the visit's targeted-search budget and who holds the slot.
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
        -- No allowance binds on this client: the count alone.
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
    -- The client has one query slot; who holds it decides whether a task can search.
    local coordinator = guardedTable(self, "AHCoordinatorState")
    if not coordinator then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SEARCH_SLOT_UNREADABLE",
            "and who holds the auction house query slot cannot be read"))
        return
    end
    -- Who holds the slot, as the coordinator reports it (an item key names what is
    -- looked up, never a price). A held slot with nothing readable gets its own word
    -- rather than printing "nil".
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

-- The refusal listener from load on Retail and WoW Forever (FirstOpen.lua loads before this
-- file there alone), so the error list hears a blocked or forbidden action whenever it comes.
-- An event registration costs nothing a frame.
if BBB.FIRST_OPEN == true then startListening() end
