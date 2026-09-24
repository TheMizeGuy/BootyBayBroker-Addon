-- Verify.lua — `/bbb verify`, the READ-ONLY action-capability readout (story
-- ES-HVR-13).
--
-- WHAT IT IS FOR. `/bbb probe` answers "what does this client export"; this command
-- answers the question the owner's in-client checklist actually asks: which of this
-- addon's action families can run on THIS client, why not where they cannot, and
-- what kind of evidence stands behind each answer. One command replaces a page of
-- hand-typed reads, and its output is a wall of closed tokens the owner pastes into
-- `docs/verification/in-client-<flavor>-<yyyymmdd>.md` and a later reader diffs.
--
-- THE BOUNDARY, AND IT IS THE WHOLE POINT. This file asks each registered family
-- what it CAN do and what it WOULD answer for an idle task. It reaches no further
-- rung of the adapter ladder, touches no auction house, no mailbox, no merchant, no
-- container and no trade skill, and puts NOTHING on the wire. That refusal is
-- enforced four ways rather than promised once:
--
--   1. THE NAMES ARE NOT HERE AT ALL. No restricted call is named anywhere in this
--      file — not in code, not in a comment — and neither are the three upper rungs
--      of the adapter ladder, as plain words. `test_action_verify.lua` runs that
--      grep mechanically over more than thirty names, with a negative-control
--      fixture the same matcher must flag. The rung words are banned as SUBSTRINGS,
--      which is why nothing here is ever described as being made ready, as being
--      handed over, or as being made live in the third of those spellings.
--   2. ONLY TWO RUNGS ARE EVER CALLED, through the registry's own two accessors
--      (`BBB:DescribeAction`, `BBB:DryRunAction`), both of which the registry
--      documents as pure client reads that may not issue a server request.
--   3. EVERY CROSS-FILE CALL IS pcall'ed INDIVIDUALLY, so one broken family costs
--      its own row. This file is reached from the one slash handler AceConsole does
--      NOT wrap, so a raise here would cost the whole command.
--   4. ZERO SERVER REQUESTS, ASSERTED BY COUNTER. The suite pins that a full run
--      leaves the legacy query count, the owned-auction query count, the modern
--      search call count and the client's own query-cooldown clock untouched. The
--      checklist runs this command several times a session, twice with the auction
--      house open, over fourteen families; a readout that quietly spent the
--      player's query budget would be a bug the readout itself hides.
--
-- WHY IT SHIPS IN ALL FIVE TOCs, INCLUDING THE ONE THAT DROPS THE COLLECTORS. Wrath
-- omits the uploading collectors because it has no ingest endpoint,
-- and the manifest separation is the point. This is not a collector: it uploads
-- nothing, joins no consent lane and issues no request. Workflow plans deliver on
-- all five flavors and action families load on all five, so the evidence readout is
-- needed on all five — and Wrath is precisely the flavor whose families are
-- enabled against HARNESS evidence rather than a live client, which is the
-- distinction this readout exists to keep visible.
--
-- NOT IN THE HELP LIST, deliberately, for the reason the probe states:
-- every row of `/bbb`'s command block is a command a player has a reason to type,
-- and this one answers a wall of capability tokens for a checklist.
--
-- THE RECORD IS LOCAL AND RIDES NO CONSENT LANE. It describes this client's own
-- capability surface plus the identity block the evidence is attributable by. There
-- is no lane to upload it on, and adding one would be a new lane with its own
-- consent. It lives under its own `verify` key so a probe run cannot overwrite it.

local ADDON_NAME, BBB = ...

-- ── Bounds ──────────────────────────────────────────────────────────────────
--
-- Mirroring `Probe.lua`'s discipline, and for its reason: a SavedVariables file is
-- ONE Lua chunk whose distinct literals share an 18-bit constant table, so a record
-- with no ceiling is one that can eventually cost the whole file its ability to
-- compile — taking exports, characters and the realm registry with it. A run
-- REPLACES the previous record rather than appending to it, so the section cannot
-- grow across runs however often the command is typed.

-- Protection refusals this session that the client blamed on THIS addon. Pruned by
-- refusing NEW rows rather than dropping old ones: the FIRST refusal after a run is
-- the one a diagnosis wants.
local MAX_REFUSAL_ROWS = 20
-- Refusals the client blamed on somebody else, kept as a genuine ring — newest
-- five, oldest dropped. The opposite rule to the list above, and deliberately so:
-- these rows are CONTEXT for what just happened rather than evidence about us, and
-- the useful context is the most recent.
local MAX_FOREIGN_ROWS = 5
-- Any client-answered string reaching a chat line or the record goes through
-- BBB.SafeEcho at this cap: an addon that hooked a getter can answer a megabyte,
-- and SafeEcho also strips the `|` that would otherwise smuggle a UI escape into a
-- line the owner is about to paste into a document.
local MAX_TOKEN_BYTES = 40
-- One rendered chat line's ceiling, in bytes. WoW's chat frame wraps a long line
-- into a wall with no hierarchy, and a wrapped wall is exactly what a transcriber
-- cannot read off. Applied to the composed line rather than trusted, so no hostile
-- client answer can widen it.
local VERIFY_LINE_MAX = 150
-- What the CELLS of a packed line may take, with the rest reserved for the wrapper
-- the block's own template puts around them — two spaces of indent plus a noun
-- ("other addons: ") or a family name and a colon. Packing to the full ceiling and
-- then letting the byte cap trim the result would silently cut a cell off the end
-- of a transcript, which is the one failure this readout cannot afford: a missing
-- verdict reads as a verdict nobody recorded.
local VERIFY_CELL_MAX = VERIFY_LINE_MAX - 30
local SEPARATOR = " · "

-- The default adapter-row cap. The live value is the REGISTRY's own constant, read
-- at call time (see `adapterRowCap`), so the readout and `Actions.lua` cannot come
-- to hold two different numbers about the same table.
local ADAPTER_ROWS_DEFAULT = 16

-- ── The vocabularies this file owns ─────────────────────────────────────────
--
-- Arrays rather than sets, because the merge gate ITERATES them: the acceptance is
-- that every token the readout prints is asserted to be a member of a declared set
-- by walking the set, and a membership table alone gives nothing to walk. The four
-- borrowed vocabularies — reason, mode, dry-run verdict and evidence kind — are
-- declared once in `Actions.lua` and are consumed by id here, never re-declared.

-- Whether a family can run at all. Two words rather than a bare boolean, so a
-- transcribed row reads the same as every other cell on it.
local AVAILABILITY = { "yes", "no" }

-- What the auction-house discriminator can answer. `n/a` is the fourth because a
-- family with no auction house in it still has a cell to fill.
local GENERATIONS = { "legacy", "modern", "unknown", "n/a" }

-- HOW that verdict was reached — a separate field on purpose, because "this client
-- says legacy" and "this client publishes no predicate" are different facts about
-- the realm and a transcript has to keep them apart.
--
-- The token names the rung of the shipped ladder (`BBB:AuctionGeneration`, in
-- Constants.lua) that ANSWERED, and the set follows that ladder rather than any
-- other reading of it:
--   scanner    the scanner's own predicate, which carries the deprecation latch —
--              a realm it has already latched is modern however the raw predicate
--              answers, so a transcript reading `answered` there would send its
--              reader looking for a client predicate nobody consulted.
--   answered   the client's own discriminator answered.
--   detected   neither of those settled it and feature detection over the two
--              namespaces did. A predicate that RAISED lands here too: the ladder
--              does not stop at a raise, it falls through, and this cell names the
--              rung that answered rather than the rung that failed.
--   ambiguous  feature detection could not settle it either (both namespaces or
--              neither), so the verdict is `unknown` and every auction-house family
--              is switched off visibly rather than routed on a guess.
--   unreadable this build publishes no discriminator at all.
--
-- NOTHING HERE RE-DERIVES THE VERDICT. The routing answer comes from the shipped
-- accessor and from nowhere else; this cell is settled from which of the addon's
-- own accessors could have spoken, plus that verdict — which is why no auction-house
-- symbol is named in this file at all.
local GENERATION_EVIDENCE = {
    "scanner", "answered", "detected", "ambiguous", "unreadable",
}

-- The bridge's own read-time plan verdict, COPIED rather than recomputed: two
-- answers to "is this plan fresh" is one answer too many, and the checklist has to
-- read the one the surfaces actually obey.
--
-- The first four are the bridge's own vocabulary. `unknown` is this file's, for a
-- word a later bridge answers that this build does not know: the alternative is to
-- fall back on `none`, which would report "no task list is on this device" about a
-- plan that is sitting right there — a diagnostic that lies is worse than one that
-- says it cannot tell. An ABSENT plan surface is still `none`, because a build with
-- no plan machinery genuinely has no plan.
local PLAN_STATES = { "none", "active", "expired", "clockless", "unknown" }

-- A lane's RECORDING state, and never an availability verdict. Three independent
-- purposes means three cells: one string could not say "ledger granted, tasks
-- revoked", which is a state a live install reaches the moment one is withdrawn.
local LANE_STATES = { "on", "off" }

-- The three upload lanes, each with the accessor that answers for it. A lane whose
-- accessor this build does not ship reports `off`, which is the honest reading:
-- nothing records on a lane that does not exist here. It is still only a RECORDING
-- fact — no family's availability moves with any of them, which is why `consent_off`
-- is not a member of the reason set at all.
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

-- The two-step every client-global read here goes through, split into a named
-- upvalue and a `pcall` of it rather than a closure per call: `_G` can carry a
-- metatable another addon installed, so even an index can raise, and this file is
-- reached from the one slash handler AceConsole does not wrap.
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

-- A value as a stable, transcribable token. Deliberately NOT prose: the owner
-- pastes these into an evidence file and a later reader diffs two runs, so `true`,
-- `absent` and `50504` have to mean the same thing in every locale. That is also
-- why nothing here is translated — a token is not a sentence.
local function token(value)
    if value == nil then return "absent" end
    local kind = type(value)
    if kind == "boolean" then return value and "true" or "false" end
    if kind == "number" then
        -- NaN first: it is the one number that is not equal to itself, so every
        -- comparison below would answer false and `%d` would render garbage.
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

-- `pcall`'s SECOND return is the value on success and THE ERROR MESSAGE on failure,
-- and an error message is a string. So a `type(x) == "string"` guard placed after
-- `select(2, pcall(...))` accepts "Verify.lua:123: attempt to index a nil value" as
-- a realm key — a fabricated observation, printed and persisted, on exactly the
-- hostile-client path these guards exist for. The success flag is therefore read
-- FIRST and separately, in the one place it can still be told apart from the value.
local function guarded(self, method, ...)
    local f = self[method]
    if not callable(f) then return false, nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return false, nil end
    return true, value
end

-- The method's number, or nil where it is absent, raised, or answered anything that
-- is not a finite number — NaN and both infinities included: each is a number by
-- `type` and none of them is a timestamp.
local function guardedNumber(self, method)
    local ok, value = guarded(self, method)
    if not ok or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

-- ── The private frame ───────────────────────────────────────────────────────
--
-- UNNAMED, always. `CreateFrame` publishes every NAMED frame as a global, and an
-- addon global left behind is a leak the test runner fails on — but the reason that
-- rule exists is the live client: a named frame is a handle any other addon in the
-- session can take. It is also never AceEvent's shared frame, which binds ONE
-- callback per (addon, event), so a bare registration there would silently REPLACE
-- whatever module already owned the event.
--
-- IT IS A SECOND LISTENER, AND THAT IS DELIBERATE. `Probe.lua` owns the session's
-- unfiltered refusal record and publishes it through `BBB:LastProtectionRefusal`.
-- This readout needs a different thing: the bounded set SPLIT by which addon the
-- client blamed, because taint attribution is unreliable and a twenty-row list with
-- no source filter fills up with other addons' refusals — after which a checklist
-- paste-back attributes them to us. Two frames both receive a client event, so
-- neither listener takes anything away from the other, and this one registers
-- nothing the probe's does not already listen for.
local verifyFrame

local function ensureFrame()
    if verifyFrame then return verifyFrame end
    -- Read through the guarded global helper like every other client read here: a
    -- bare `_G.X` under a hostile `__index` raises out of an unwrapped handler.
    local create = globalValue("CreateFrame")
    if not callable(create) then return nil end
    local made, frame = pcall(create, "Frame")
    if not made or type(frame) ~= "table" then return nil end
    verifyFrame = frame
    return verifyFrame
end

-- ── The refusal channel ─────────────────────────────────────────────────────

local PROTECTION_EVENTS = { "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }

-- The refusals seen this session. These are the tables the stored record
-- REFERENCES, so an append here reaches SavedVariables at the next flush without
-- the player re-running anything — a session's whole point, since the checklist
-- provokes its refusals AFTER the readout has been transcribed.
local refusals = {}
local foreignRows = {}
local foreignCount = 0
local listenerLive
-- The record this session last stored, so the foreign COUNTER — a number, which
-- cannot be shared by reference the way the two lists are — stays current between
-- runs.
local storedRecord

local function noteRefusal(_, event, addon, action)
    if addon == ADDON_NAME then
        -- Refuses new rows rather than dropping old ones: the first refusal after a
        -- run is the one a diagnosis wants.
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

-- Register the listener once per session. `Frame:RegisterEvent` raises on an event
-- the client does not publish, which makes a pcall'd registration a safe existence
-- test — the same property `Mail.lua` and `OwnedAuctions.lua` already rely on.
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

-- Which rung of `BBB:AuctionGeneration`'s ladder answered. Settled from the
-- addon's OWN accessors plus that verdict, and from no client auction symbol: a
-- second reading of the discriminator here would be a second answer to the one
-- question every auction-house family routes on.
local function generationVerdict(self)
    if not callable(self.AuctionGeneration) then return "unknown", "unreadable" end
    local ok, verdict = pcall(self.AuctionGeneration, self)
    if not ok or not GENERATION_SET[verdict] then return "unknown", "unreadable" end

    -- Rung 1: the AUCTION_HOUSE_SCRIPT_DEPRECATED latch Scanner.lua owns, and only
    -- where it is SET — which is the ladder's own rung 1 (Constants.lua), so the two
    -- ask one question.
    --
    -- It used to read `IsAuctionHouseScannable`, and that predicate is TOTAL: it
    -- answers on every flavor whose TOC carries Scanner.lua, whatever decided the
    -- verdict. So Vanilla, TBC and Mists printed `scanner` while rung 2 or rung 3
    -- had done the deciding, and a transcriber reading `legacy (evidence: scanner)`
    -- would look for a latch that was never set. The VERDICT was right throughout;
    -- only the attribution was wrong.
    if callable(self.AuctionScriptDeprecated) then
        local ok, latched = pcall(self.AuctionScriptDeprecated, self)
        if ok and latched then return verdict, "scanner" end
    end
    -- Rung 2: the client's own discriminator. Its ANSWER is not consulted — only
    -- whether it had one — because the verdict above is the single reading of it
    -- this addon makes.
    local predicate = globalValue("IsUsingLegacyAuctionClient")
    if callable(predicate) and pcall(predicate) then
        return verdict, "answered"
    end
    -- Rung 3: feature detection, whose outcome the verdict itself reports.
    if verdict == "unknown" then return verdict, "ambiguous" end
    return verdict, "detected"
end

-- ── Line rendering ──────────────────────────────────────────────────────────

-- Every printed line passes through here, which is what makes the byte ceiling a
-- property of the surface rather than of each call site — and strips the `|` a
-- client answer could otherwise smuggle into a transcript.
local function emit(self, text)
    self:Print(BBB.SafeEcho(text, VERIFY_LINE_MAX))
end

-- Pack `name=verdict` cells into lines no wider than the ceiling, handing each
-- finished line to its block's own renderer — so a transcriber reading a wrapped
-- block never has to look upward to know what a cell belongs to.
--
-- `render` is a CLOSURE rather than a locale key and a fallback passed through as
-- arguments, and that is a deliberate trade against this file's own no-closures-in-
-- a-loop habit. `test_locales.lua` pins every inline fallback against the shipped
-- English by scanning for a `("KEY", "fallback"` pair inside a resolver CALL, so a
-- key routed through a helper's parameters is a key the gate cannot see — and an
-- unseen key is one a translator is never asked to translate and nobody notices has
-- drifted. Five short-lived closures per command, once, is the cost.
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

-- Whether a file has registered for this family. Asked through the registry's own
-- accessor rather than by reading its table, so a build that changes how the
-- registry stores its entries changes one place.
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
    -- Sorted rather than transcribed into a second ordered family list: a hand-kept
    -- order here would be a second family set that could drift from the registry,
    -- and a transcriber diffing two runs needs only that the order is STABLE.
    table.sort(out)
    return out
end

-- One family's row. Every registry call is pcall'ed on its own, so a broken build
-- of one family costs its own line and nothing else.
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
    -- A dry run is asked only where there is something to ask: an unavailable
    -- family has no idle verdict, and a read-only surface has no task kind at all.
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
    -- Matched against the declared set by walking it, so a word this build does not
    -- know becomes `unknown` rather than silently reading as "no plan".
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
    -- Started BEFORE the walk, so a refusal the walk itself provokes is caught. It
    -- registers two events on the private frame and does nothing else.
    startListening()

    -- Five families register LAZILY, from their own surfaces, and each publishes an
    -- idempotent entry point for exactly this caller. Knocked on ONCE here, at the top
    -- of the pass, so the readout answers for the client rather than for the windows
    -- this session happened to open: without it a fresh login reported buy, move,
    -- vendor_sell and destroy as `not_loaded` on a client that supports all four, and
    -- for Wrath — the flavor with no client anyone here can run — that readout IS
    -- the evidence file. The resolver lives in `Actions.lua` beside the family table so
    -- this surface and `/bbb probe` cannot come to know a different set.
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

    -- The identity block the evidence is attributable by, taken from the accessor
    -- the probe publishes so the two surfaces cannot disagree about which client
    -- they are on. Absent or raising degrades every cell to the `absent` token.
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

    -- One row per declared family, bounded. The cap is stated headroom rather than
    -- slack: a fifteenth family must not silently truncate a checklist's readout,
    -- so what the bound drops is COUNTED and printed rather than lost.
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
    -- SECONDS REMAINING rather than the stamp itself, and rounded to nothing: the
    -- question a player types this command to answer is whether the plan outlives
    -- this session, and an epoch is a number they would have to subtract from a
    -- clock they cannot see. The absolute stamp stays in the RECORD, which is what a
    -- later run is diffed against. Omitted outright where the clock is unreadable —
    -- an unknown remainder is not zero.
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
        "action verify — it reads this client and changes nothing."))
    emitCells(self, identityCells(record), function(line)
        return BBB.FormatLabel("VERIFY_IDENTITY", "identity: %s", line)
    end)
    -- Fixed arity, so this one carries its values inline rather than as packed
    -- cells: two facts that always both exist read better as a sentence, and there
    -- is nothing here for a wrap to split.
    emit(self, "  " .. BBB.FormatLabel("VERIFY_GENERATION",
        "auction generation: %s (evidence: %s)",
        record.generation, record.generationEvidence))
    emitCells(self, planCells(record), function(line)
        return BBB.FormatLabel("VERIFY_PLAN", "plan: %s", line)
    end)

    local lanes = {}
    for _, lane in ipairs(LANES) do
        lanes[#lanes + 1] = lane.name .. "=" .. record.laneConsent[lane.name]
    end
    emitCells(self, lanes, function(line)
        return BBB.FormatLabel("VERIFY_LANES", "lanes: %s", line)
    end)

    -- Fourteen identical `not_loaded` rows are a wall a transcriber cannot read, so
    -- the state a fresh install is in says it once. The RECORD still carries every
    -- family, because the machine half is what a later run is diffed against and it
    -- has to stay uniform.
    if record.loadedAdapters == 0 then
        emit(self, "  " .. BBB.LocaleLabel("VERIFY_NO_ADAPTERS",
            "no action adapter has registered on this client — every family reads"
            .. " as absent."))
    else
        local families = {}
        for family in pairs(record.adapters) do families[#families + 1] = family end
        table.sort(families)
        -- ONE renderer for every row, closing over a name the loop moves, rather
        -- than a closure per family: the leading cell is the only thing that
        -- differs between fourteen rows.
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

-- Replace the stored record, never append to it: a run describes THIS client now,
-- and a second run of the same command must not double the section's size.
-- Answers whether the record was stored, and nil where no database could be reached
-- — which the closing chat line reports rather than claiming a record that does not
-- exist.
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

--- The record for this client, without printing and without storing. The machine
--- half of the command, for the merge gate and for whatever later surface needs the
--- answers rather than the chat block.
function BBB:ActionVerifySummary()
    return buildRecord(self)
end

--- The five caps this readout is built against, as a fresh table. Published rather
--- than transcribed into the gate, for the reason the probe publishes its descriptor
--- table: a copy in a test cannot falsify what it copies.
function BBB.ActionVerifyLimits()
    return {
        adapters = BBB.StoredBound(BBB.MAX_ACTION_ADAPTER_ROWS, ADAPTER_ROWS_DEFAULT),
        refusals = MAX_REFUSAL_ROWS,
        foreign = MAX_FOREIGN_ROWS,
        tokenBytes = MAX_TOKEN_BYTES,
        line = VERIFY_LINE_MAX,
    }
end

--- The vocabularies this file owns, as fresh copies, so the gate can assert
--- membership by walking them rather than by holding a second transcript of each.
function BBB.ActionVerifyVocabularies()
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

--- `/bbb verify` — read this client, print the result, and replace the local
--- record. Total by contract: it never raises, because the slash handler that
--- reaches it is the one AceConsole does not wrap.
function BBB:RunActionVerify()
    local record = buildRecord(self)
    printRecord(self, record)
    local stored = storeRecord(self, record)
    -- SavedVariables flush ONLY on /reload, logout or quit — never live, never on
    -- login. A player told "it was recorded" and then shown an empty file would read
    -- that as a bug in the addon rather than as the client's write model, so the
    -- line that claims the record names what has to happen for it to exist on disk.
    emit(self, stored
        and BBB.LocaleLabel("VERIFY_RECORDED",
            "copy the lines above into the in-client checklist;"
            .. " /reload or log out also writes them to SavedVariables.")
        or BBB.LocaleLabel("VERIFY_NOT_RECORDED",
            "copy the lines above into the in-client checklist — this client could"
            .. " not store the record."))
end
