-- DestroyAdapter.lua — the destroy family's write half (spec 07 §9.7): one
-- player-confirmed cast that mills, prospects or disenchants one stack, the eligibility
-- ladder before it, and the bag diff that is the only evidence it happened. Registers
-- `destroy` in Actions.lua's registry and renders nothing.
--
-- The mechanic is chosen at call time by callability, never by flavor. One confirmation
-- is one cast: nothing here registers a timer or OnUpdate, and Blizzard's own
-- confirmation popup is never answered, dismissed or hidden.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- ── Tunables ────────────────────────────────────────────────────────────────
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.

-- How long a settle wait stands before the adapter stops waiting for a client that
-- never reported.
BBB.DESTROY_SETTLE_SECONDS = BBB.DESTROY_SETTLE_SECONDS or 10

-- How long a guided hand-off's reading of the bags stands without being renewed
-- (`BBB:DestroyGuidedArm`). The surface renews it on every paint where nothing has
-- moved, so this bounds the time a reading can go unlooked-at; past it the reading
-- counts nothing and the next paint takes a fresh one.
BBB.DESTROY_GUIDED_SECONDS = BBB.DESTROY_GUIDED_SECONDS or 600

-- How many container slots one bag walk may read: a poisoned slot-count global is a
-- refused walk rather than a frozen client.
BBB.DESTROY_MAX_SLOTS_SCANNED = BBB.DESTROY_MAX_SLOTS_SCANNED or 4096

-- The cast count, pinned at one. It is a named constant rather than a literal at
-- the call so that a grep answers the question the capability matrix leaves open:
-- whether ONE player action may drive several irreversible casts. It may not, on
-- any client, however many the client would accept.
local DESTROY_NUM_CASTS = 1

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Published as arrays, the shape every vocabulary in this program takes.

BBB.DESTROY_REFUSALS = {
    -- The three switches and the client's own shape.
    "adapter_disabled", "adapter_unsupported", "in_combat", "throttled",
    -- The plan, as this build reads it.
    "plan_stale", "schema_unsupported", "validation_failed", "wrong_realm",
    "wrong_character", "house_closed", "client_refused",
    -- The mechanic and the spell.
    "mechanic_unavailable", "no_pending_cast", "spell_unknown",
    -- The item, re-read at the slot the player was shown.
    "item_absent", "variant_mismatch", "min_stack_short",
    -- The player's own suppressions and the plan's own arithmetic.
    "locally_ignored", "player_locked", "negative_margin",
    -- The attempt.
    "destroy_in_flight", "revalidation_diff", "action_forbidden", "action_blocked",
    "call_refused_unattributed",
}

local REFUSAL_SET = {}
for _, reason in ipairs(BBB.DESTROY_REFUSALS) do REFUSAL_SET[reason] = true end

-- The wire word each refusal is reported as, in the `tasks` lane's closed
-- `task_blocked` vocabulary (a token the receipt lane cannot store never reaches the
-- site). Two rows are not the identity: `negative_margin` is `plan_inconsistent` (the
-- compiler refuses a negative margin), and `destroy_in_flight` is `throttled`.
BBB.DESTROY_WIRE_REASONS = {
    adapter_disabled = "adapter_disabled",
    adapter_unsupported = "adapter_unsupported",
    in_combat = "in_combat",
    throttled = "throttled",
    plan_stale = "plan_stale",
    schema_unsupported = "schema_unsupported",
    validation_failed = "validation_failed",
    wrong_realm = "wrong_realm",
    wrong_character = "wrong_character",
    house_closed = "house_closed",
    client_refused = "client_refused",
    mechanic_unavailable = "mechanic_unavailable",
    no_pending_cast = "no_pending_cast",
    spell_unknown = "spell_unknown",
    item_absent = "item_absent",
    variant_mismatch = "variant_mismatch",
    min_stack_short = "min_stack_short",
    locally_ignored = "locally_ignored",
    player_locked = "locally_ignored",
    negative_margin = "plan_inconsistent",
    destroy_in_flight = "throttled",
    revalidation_diff = "revalidation_diff",
    action_forbidden = "action_forbidden",
    action_blocked = "action_blocked",
    call_refused_unattributed = "call_refused_unattributed",
}

-- The two candidate mechanics. Neither is a flavor fact: both are resolved by
-- callability, and a client offering neither has a fully manual destroy family.
BBB.DESTROY_MECHANICS = { "craft_target", "cast_then_use" }

-- What the observation window can conclude. `unknown` is FIRST CLASS: there is no
-- "milling completed" event to read, an interrupted destroy fires the same delayed
-- update a successful one does, and a client still settling has told us nothing.
BBB.DESTROY_OUTCOMES = { "confirmed", "failed", "unknown" }

-- The state machine, in order. Named because a mis-sequenced step here is the one
-- kind this program cannot undo, and because two of the transitions are driven by
-- DIFFERENT hardware events: the player's own cast raises `awaiting_cast` to
-- `cast_pending`, and the player's click on the confirm control raises
-- `awaiting_confirm` to `in_flight`.
BBB.DESTROY_STATES = {
    "idle", "task_selected", "awaiting_cast", "cast_pending", "awaiting_confirm",
    "in_flight", "observed",
}

-- Our refusal to spec 01's closed diff vocabulary, which is what the diff panel
-- renders. A code with no diff meaning maps to nothing rather than to a near miss.
local DIFF_OF_REFUSAL = {
    item_absent = "item_changed",
    variant_mismatch = "item_changed",
    min_stack_short = "qty_changed",
    negative_margin = "revalidation_raised",
    no_pending_cast = "revalidation_raised",
    spell_unknown = "revalidation_raised",
    mechanic_unavailable = "revalidation_raised",
    plan_stale = "plan_stale",
    wrong_realm = "realm_changed",
    wrong_character = "realm_changed",
    client_refused = "revalidation_raised",
    action_forbidden = "revalidation_raised",
    action_blocked = "revalidation_raised",
}

-- The events that abort a standing destroy. A merchant window opening is a
-- different intent entirely; a world transition invalidates every bag reading; and
-- the delayed bag sweep is what closes the settle wait. None of them performs
-- anything.
local ABORT_EVENTS = { "MERCHANT_SHOW", "PLAYER_ENTERING_WORLD" }
local SETTLE_EVENT = "BAG_UPDATE_DELAYED"
-- The player's own finished cast: the guided row's evidence that a destroy happened.
local CAST_EVENT = "UNIT_SPELLCAST_SUCCEEDED"
-- The player's cast starting, noted so a stop can be matched to the cast it names.
local START_EVENT = "UNIT_SPELLCAST_START"
-- The client's word that a cast STOPPED without landing: interrupted (moving, struck,
-- cancelled) or refused as it began. Each ends a flight whose cast it names at once,
-- read by the bags; without one, a cast that never moves its stack waits out the
-- settle ceiling.
local STOP_EVENTS = {
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET",
}
local STOP_SET = {}
-- Every spellcast event the listener takes, each asked for the player alone.
local PLAYER_CAST_EVENTS = { CAST_EVENT, START_EVENT }
for _, event in ipairs(STOP_EVENTS) do
    STOP_SET[event] = true
    PLAYER_CAST_EVENTS[#PLAYER_CAST_EVENTS + 1] = event
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- A protected read. Returns ok plus the values and never a raise: every path here
-- is reached from a click handler the client does not wrap, so an unguarded raise
-- would reach Blizzard's own frame dispatch.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return false, nil end
    return true, a, b, c
end

local function refuse(reason, detail)
-- Unreachable while every call site passes a literal from the set; it guards the edit
-- that adds a refusal and forgets the vocabulary, whose token would render as nothing.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local field = ActionKit.field
local diffFor = ActionKit.diffFor(DIFF_OF_REFUSAL)

-- A protected call is legal only out of combat, and an unreadable predicate is a
-- fight: guessing otherwise runs a call the client refuses with nothing to say so.
local inCombat = ActionKit.inCombat

-- A clockless client's settle wait never times out: the direction that cannot re-arm
-- a button early.
local serverNow = ActionKit.serverNow

-- Whether the client marks `value` secret: a payload tainted code cannot compare. Retail
-- 12.x marks the spellcast events' payloads for every unit but the player (the
-- capability matrix's secret-values note), and a predicate that raised is read as a
-- yes, the direction that never compares one.
local function secret(value)
    local predicate = rawget(_G, "issecretvalue")
    if not callable(predicate) then return false end
    local ok, flagged = pcall(predicate, value)
    return not ok or flagged == true
end

local function boundedInt(value, floor, ceiling)
    local n = tonumber(value)
    if not n or n ~= n then return nil end
    n = math.floor(n)
    if n < floor or n > ceiling then return nil end
    return n
end

-- ── The container reads ─────────────────────────────────────────────────────
--
-- Containers.lua's (`readApi`, `slotCountOf`, `readSlot`, `carriedBags`), the read pair
-- only. The call that consumes a stack is resolved inside `commit` and named nowhere
-- else, so an idle panel, a dry run or a revalidation cannot reach it. A slot's `key` is
-- the variant key, never the variant-blind `itemID`: an unreadable link leaves `key =
-- nil` and the slot matches no task, so a suffixed green the plan never named is never
-- disenchanted. Its `itemId` (the link's id, then the client's) is what the bag diff
-- counts.

-- The base item id inside an `i:<id>[:<variant>]` key, or nil. Read so a slot the
-- parser could not name can be told apart from an ABSENT one: "your client will
-- not say what is in that slot" and "that item is not in your bags" are different
-- sentences with different fixes, and sending a player to look for a stack that is
-- sitting in front of them is the wrong one.
local function keyItemId(key)
    if type(key) ~= "string" then return nil end
    return tonumber(key:match("^i:(%d+)"))
end

-- The best stack for `key`: the largest that satisfies a whole cast on its own (one
-- confirmation is one cast on one slot, so a short stack is refused, never combined).
-- `seen` is the largest matching stack whatever its count, so the refusal can name the
-- numbers and the combine; `held` is every unlocked matching stack together, which says
-- whether a combine would reach one cast (a locked stack, such as a pending mail
-- attachment or a trade item, cannot be merged); `unreadable` is the largest same-base
-- stack whose link cannot be named, reported but never a candidate. A stack the player
-- holds is none of these, so a combine never moves or fills one; `kept` counts its units.
local function anchorSlot(api, containers, key, minStack, itemId)
    local best, seen, spare, unreadable = nil, nil, nil, nil
    local held, kept = 0, 0
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.DESTROY_MAX_SLOTS_SCANNED)
        for slot = 1, slots do
            local record = BBB.Containers.readSlot(api, bag, slot)
            if record and record.key == key and record.count > 0
                and BBB.Containers.playerHeld(bag, slot) then
                kept = kept + record.count
            elseif record and record.key == key and record.count > 0 then
                if not record.locked then held = held + record.count end
                if seen == nil or record.count > seen.count then
                    if seen ~= nil and (spare == nil or seen.count > spare.count) then
                        spare = seen
                    end
                    seen = record
                elseif spare == nil or record.count > spare.count then
                    spare = record
                end
                if record.count >= minStack
                    and (best == nil or record.count > best.count) then
                    best = record
                end
            elseif record and not record.readable and record.count > 0
                and itemId ~= nil and record.itemId == itemId then
                if unreadable == nil or record.count > unreadable.count then
                    unreadable = record
                end
            end
        end
    end
    return best, seen, spare, unreadable, held, kept
end

-- How many of the base item the carried bags hold. The bag-diff verification's two
-- readings, and the only arithmetic this file does over the player's stock.
local function carriedCount(api, containers, itemId)
    local total, scratch = 0, {}
    for _, bag in ipairs(containers) do
        local slots = BBB.Containers.slotCountOf(api, bag, BBB.DESTROY_MAX_SLOTS_SCANNED)
        for slot = 1, slots do
            local record = BBB.Containers.readSlot(api, bag, slot, scratch)
            if record and record.itemId == itemId then total = total + record.count end
        end
    end
    return total
end

-- How many of the armed item the TARGETED slot holds now: the stack one confirmed
-- cast was aimed at, and the only one a cast in flight can move. An emptied slot, and
-- one now holding another item (a product can land where the stack was), hold none of
-- it. A slot whose link this build cannot name is read by its base id, the one fact
-- left to tell the stack from a stranger. Nil where the record names no slot.
local function targetCount(api, source, stable)
    if type(source) ~= "table" or source.bag == nil or source.slot == nil then return nil end
    if stable and type(source.slot) == "number" and source.slot > BBB.Containers.slotCountOf(
        api, source.bag, BBB.DESTROY_MAX_SLOTS_SCANNED, true) then return nil end
    local live, unread = BBB.Containers.readSlot(api, source.bag, source.slot, nil, stable)
    if stable and (unread or (live and live.locked)) then return nil end
    if live == nil then return 0 end
    if live.key ~= nil then return live.key == source.key and live.count or 0 end
    return live.itemId == source.itemId and live.count or 0
end

-- ── The two mechanics, selected by callability ──────────────────────────────

-- Model A, for ONE spell: the salvage call, the ItemLocation naming its target, and the
-- client's word that this spell IS a salvage recipe (the schematic's `recipeType`
-- against `Enum.TradeskillRecipeType.Salvage`, read at call time); milling, prospecting
-- and disenchant spells are not recipes. `CraftRecipe` is not a route: its fourth
-- argument is a recipe level, not a target.
local function salvageApi(spellId)
    if spellId == nil then return nil end
    local ns = _G.C_TradeSkillUI
    if type(ns) ~= "table" or not callable(ns.CraftSalvage)
        or not callable(ns.GetRecipeSchematic) then
        return nil
    end
    local location = _G.ItemLocation
    if type(location) ~= "table" or not callable(location.CreateFromBagAndSlot) then
        return nil
    end
    local enum = _G.Enum
    local kinds = type(enum) == "table" and enum.TradeskillRecipeType or nil
    local salvage = type(kinds) == "table" and kinds.Salvage or nil
    if type(salvage) ~= "number" then return nil end
    local ok, schematic = pcall(ns.GetRecipeSchematic, spellId, false)
    if not ok or type(schematic) ~= "table" or schematic.recipeType ~= salvage then
        return nil
    end
    return { location = location, call = ns.CraftSalvage }
end

-- Model B's precondition getter. The container use destroys only while a cast is
-- pending; with none it is the ordinary use, which equips and soulbinds an equippable
-- green. Absent, model B is unavailable rather than optimistic.
local function pendingCastGetter()
    local f = _G.SpellIsTargeting
    if not callable(f) then return nil end
    return f
end

-- Whether a targeting cursor is pending RIGHT NOW. Never cached: the whole point
-- of the check is that it is true at the instant of the call and not before.
-- Answers whether one is pending, or nil where this client publishes no getter.
local function castPending()
    local getter = pendingCastGetter()
    if getter == nil then return nil end
    local ok, value = pcall(getter)
    if not ok then return nil end
    -- A secret answer says nothing, and a truth test of one raises: only the client's own
    -- predicate (`secret`) reads the raw answer.
    if secret(value) then return nil end
    return BBB.PlainValue(value) and true or false
end

-- Model B's second precondition: whose cursor is pending. `SpellIsTargeting` says a
-- cursor is up, not which spell raised it; with an enchanting scroll's cursor pending
-- the container use enchants and binds the green instead. Absent, model B is
-- unavailable.
local function currentSpellGetter()
    local ns = _G.C_Spell
    if type(ns) == "table" and callable(ns.IsCurrentSpell) then return ns.IsCurrentSpell end
    local f = _G.IsCurrentSpell
    if callable(f) then return f end
    return nil
end

-- Whether this client's data holds `spellId` at all (not whether the character knows
-- it): true or false from the client's own spell lookup, nil where it publishes none.
local function spellExists(spellId)
    local ns = _G.C_Spell
    local lookup = (type(ns) == "table" and callable(ns.GetSpellInfo)) and ns.GetSpellInfo
        or (callable(_G.GetSpellInfo) and _G.GetSpellInfo or nil)
    if lookup == nil then return nil end
    local ok, info = pcall(lookup, spellId)
    if not ok then return nil end
    return info ~= nil
end

-- Whether the pending cursor is `spellId`'s own RIGHT NOW: a cursor pending AND the
-- client naming this spell as the current one. Never cached, for `castPending`'s
-- reason. False where either says no; nil where this client cannot say.
local function ourCastPending(spellId)
    local pending = castPending()
    if pending ~= true then return pending end
    local getter = currentSpellGetter()
    if getter == nil or spellId == nil then return nil end
    local ok, value = pcall(getter, spellId)
    if not ok then return nil end
    if secret(value) then return nil end
    return BBB.PlainValue(value) and true or false
end

-- The mechanic this client offers for `spellId` (a member of `BBB.DESTROY_MECHANICS`),
-- or nil plus `mechanic_unavailable`. Per spell, because whether an id names a salvage
-- recipe is the client's answer about that id; with no spell only the cast route can be
-- answered.
function BBB:DestroyMechanic(spellId)
    if salvageApi(spellId) ~= nil then return "craft_target" end
    -- A spell this client's own data does not hold (milling on a client from before
    -- Inscription) is no route, however the cast getters answer.
    if spellId ~= nil and spellExists(spellId) == false then
        return nil, "mechanic_unavailable"
    end
    if pendingCastGetter() ~= nil and currentSpellGetter() ~= nil
        and BBB.Containers.readApi() ~= nil then
        return "cast_then_use"
    end
    return nil, "mechanic_unavailable"
end

-- The three ways a stack is destroyed, by the spell that does it.
local METHOD_SPELLS = { { "disenchant", 13262 }, { "prospect", 31252 }, { "mill", 51005 } }

--- The methods this client's data holds a spell for, in that order: on a client from
--- before prospecting or milling those are absent. Where the client publishes no spell
--- lookup every method is answered, as before.
function BBB:DestroyMethodsOffered()
    local out = {}
    for _, row in ipairs(METHOD_SPELLS) do
        if spellExists(row[2]) ~= false then out[#out + 1] = row[1] end
    end
    return out
end

-- ── The plan side ───────────────────────────────────────────────────────────

local planState = ActionKit.planState
local actionFor = ActionKit.actionFor
local taskRecord = ActionKit.taskRecord

-- ── What a task has already destroyed, kept across a reload ─────────────────
--
-- The plan resident after a /reload is the same plan, so what a task destroyed is kept
-- in the per-character file and a reload never re-offers a stack already destroyed.
-- What counts is the larger of the plan's `progress.qty` and this record, never their
-- sum. One entry per task, reset by a new revision, dropped once the plan no longer
-- carries the task.
local function progressStore(create)
    return ActionKit.progressStore("destroyProgress", create)
end

-- The cast in flight is kept too, as the entry's `pending` (the targeted stack's slot, key,
-- item and count, the cast's minStack, and the stamps of the plan it was made under), since its
-- settle is a file-local a /reload kills. What its slot holds now: "landed" (one cast fewer than
-- the stack), "whole" (the stack as it was), "moved" (anything else), or nil unread.
local function castReading(pending, stable)
    if type(pending) ~= "table" then return "moved" end
    local api = BBB.Containers.readApi()
    if api == nil then return nil end
    local qty = boundedInt(pending.qty, 1, 1000)
    local count = boundedInt(pending.count, 1, 1000000)
    if qty == nil or count == nil or qty > count then return "moved" end
    local now = targetCount(api, pending, stable)
    if stable and now == nil then return nil end
    if now == count - qty then return "landed" end
    if now == count then return "whole" end
    return "moved"
end

-- A sort can erase the evidence of a cast that landed. Reserve it locally, but never
-- report a presumption as a confirmed destroy.
local function castQuantity(pending, reading)
    if reading ~= "landed" and reading ~= "moved" then return 0 end
    return boundedInt(pending.qty, 1, 1000) or 0
end

-- An older file without a generation can prevent a repeat, but cannot authorize receipts.
local function belongsHere(self, entry)
    return type(entry) == "table" and (entry.collectionGeneration == nil
        or ActionKit.sameGeneration(self, entry))
end

local function progressBefore(self, uid, record, revision)
    if revision == nil then revision = type(record) == "table" and record.revision or nil end
    local progress = type(record) == "table" and record.revision == revision and record.progress
    local planned = type(progress) == "table" and boundedInt(progress.qty, 0, 1000000) or 0
    local store = progressStore(false)
    local entry = store and store[uid] or nil
    if not belongsHere(self, entry) or entry.revision ~= revision
        or (entry.pending ~= nil and not belongsHere(self, entry.pending)) then
        return planned, planned
    end
    return math.max(boundedInt(entry.qty, 0, 1000000) or 0, planned), planned, entry
end

local function destroyedSoFar(self, uid, record)
    local done, _, entry = progressBefore(self, uid, record)
    local pending = entry and entry.pending
    if pending then done = done + castQuantity(pending, castReading(pending)) end
    return done
end

-- A later grant can exclude part of a running total. Keep its earliest contributing
-- cast's time, so the local count survives without re-stamping private progress.
local function progressEntry(self, uid, revision, stamp)
    local done, reported, prior = progressBefore(self, uid, taskRecord(self, uid), revision)
    local at = stamp.capturedAt
    if ActionKit.canReportPending(self, prior) and ActionKit.canReportPending(self, stamp) then
        local known = math.min(done, boundedInt(prior.reportedQty, 0, 1000000) or 0)
        if known > reported then
            reported = known
            at = math.min(at, prior.capturedAt)
        end
    end
    return { revision = revision, qty = done, reportedQty = reported,
        collectionGeneration = stamp.collectionGeneration, taskSyncAllowed = stamp.taskSyncAllowed,
        capturedAt = at }
end

-- Drop the entries of tasks the resident plan no longer carries, `uid`'s aside. Pruned
-- only against a plan that answered: an expired plan or an unusable clock answers nil, and
-- the same tasks can be resident again before the site has read this settle's receipts.
local function prune(self, store, uid)
    if not callable(self.WorkflowTasks) then return end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return end
    local live = {}
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" and type(task.taskUid) == "string" then
            live[task.taskUid] = true
        end
    end
    for key in pairs(store) do
        if key ~= uid and not live[key] then store[key] = nil end
    end
end

-- A normal settle and a recovery both finish the press under its original terms.
local function finishCast(self, uid, revision, stamp, outcome, qty, recovered)
    if type(stamp) ~= "table" then return end
    local store = progressStore(true)
    if not belongsHere(self, stamp) then
        local held = store and store[uid]
        if type(held) == "table" and held.pending == stamp then store[uid] = nil end
        return
    end
    local entry = progressEntry(self, uid, revision, stamp)
    local before = entry.reportedQty
    local allowed = ActionKit.canReportPending(self, stamp)
    entry.qty = entry.qty + qty
    if allowed and outcome == "confirmed" then entry.reportedQty = before + qty end
    if store then
        store[uid] = entry
        if not recovered then prune(self, store, uid) end
    end
    if not allowed or stamp.planSequence == nil or stamp.deviceRef == nil or revision == nil then return end
    local frozen = { planSequence = stamp.planSequence, deviceRef = stamp.deviceRef,
        taskRevision = revision }
    local extra = { payload = { result = outcome } }
    if not recovered or outcome ~= "unknown" then
        extra.payload.progress = { qty = recovered and outcome == "failed" and 0 or entry.reportedQty }
    end
    if outcome == "failed" then extra.reasonCode = "interrupted" end
    ActionKit.taskReceipt(self, "action_result_observed", uid, extra, frozen)
    local wanted = boundedInt(stamp.requestedQty, 1, 1000000)
    if outcome == "confirmed" and wanted and before < wanted and entry.reportedQty >= wanted then
        ActionKit.taskReceipt(self, "task_completed", uid, nil, frozen)
    end
end

-- Every kept cast resolved on the bags as they read now, but `held` while its stack stands
-- whole: the cast in flight at a logout, which may yet land. A cast unread stays kept.
local function resolveKeptCasts(self, held, readings, inherited)
    local store = progressStore(false)
    if store == nil then return end
    local waiting = false
    for uid, entry in pairs(store) do
        if type(entry) == "table" and entry.pending ~= nil
            and (not inherited or inherited[entry.pending]) then
            local pending = entry.pending
            if not belongsHere(self, entry) or not belongsHere(self, pending) then
                store[uid] = nil
            else
                local reading = readings and readings[pending] or castReading(pending, inherited ~= nil)
                if reading == nil then
                    waiting = true
                elseif not (reading == "whole" and pending == held) then
                    local outcome = reading == "landed" and "confirmed"
                        or reading == "whole" and "failed" or "unknown"
                    finishCast(self, uid, entry.revision, pending, outcome,
                        castQuantity(pending, reading), true)
                end
            end
        end
    end
    return waiting
end

-- Keep the cast `prepared` just made as its task's `pending`, beside what counted before it,
-- the plan's figure included, so it is resolved on top of that figure even where the plan no
-- longer carries the task then.
local function keepCast(self, prepared, pending)
    prepared.pendingCast = pending
    local store = progressStore(true)
    if store == nil then return end
    local uid, revision = prepared.taskUid, prepared.taskRevision
    local entry = progressEntry(self, uid, revision, pending)
    entry.pending = pending
    store[uid] = entry
    prune(self, store, uid)
end

local locallyIgnored = ActionKit.locallyIgnored

-- Whether the spellbook says this character can perform the mechanic: `known`,
-- `unlearned`, or `unknown` where the client publishes no reader (the first attempt then
-- reports the truth). `C_SpellBook.IsSpellInSpellBook` first, asked with the deprecation
-- shim's own arguments; the `IsSpellKnown` global is the fallback. On WoW Forever the one
-- answer on Disenchant (BBB:CanDisenchant).
local function spellKnown(spellId)
    if spellId == 13262 and callable(BBB.CanDisenchant) then
        local can = BBB:CanDisenchant()
        if can == nil then return "unknown" end
        return can and "known" or "unlearned"
    end
    local book = _G.C_SpellBook
    local enum = _G.Enum
    local banks = type(enum) == "table" and enum.SpellBookSpellBank or nil
    local player = type(banks) == "table" and banks.Player or nil
    if type(book) == "table" and callable(book.IsSpellInSpellBook) and player ~= nil then
        local ok, raw = pcall(book.IsSpellInSpellBook, spellId, player, false)
        local value = nil
        if ok then value = BBB.PlainValue(raw) end
        if value ~= nil then return value and "known" or "unlearned" end
    end
    local f = _G.IsSpellKnown
    if not callable(f) then return "unknown" end
    local ok, raw = pcall(f, spellId)
    local value = nil
    if ok then value = BBB.PlainValue(raw) end
    if value == nil then return "unknown" end
    return value and "known" or "unlearned"
end

function BBB:DisenchantKnownState() return spellKnown(13262) end

-- ── The money leaves, read once and rendered as they arrived ────────────────
--
-- An unknown value is rendered as unknown, never as a zero.
local function moneyLeaf(leaf, legend)
    if type(leaf) ~= "table" then return { known = false } end
    if leaf.copper == nil then
        return { known = false, reason = leaf.reason }
    end
    local entry = type(legend) == "table" and legend[(tonumber(leaf.source) or 0) + 1] or nil
    return {
        known = true,
        copper = leaf.copper,
        source = leaf.source,
        name = type(entry) == "table" and entry.name or nil,
        asOf = type(entry) == "table" and entry.asOf or nil,
    }
end

-- ── The session's flight, its selection and its latch ───────────────────────
--
-- Per session and never saved: a saved selection would let yesterday's numbers be
-- confirmed by today's click, and a saved latch would outlive the patch that lifted it.
local selection = nil
local flight = nil
local latched = false

-- The player's own finished casts, by spell: a running count and when, so a guided
-- hand-off can ask whether ITS spell was cast since it was armed, and recently.
local castSeq = 0
local playerCasts = {}

-- The latest cast of a destroy spell the player STARTED, by its GUID, and a running
-- count of such starts. A stop names a cast by GUID, and once this flight's own cast
-- has started, a stop under another GUID is a different attempt: the client refuses a
-- second cast of the same spell while one runs, and that refusal is not this cast
-- ending. Only the selected or in-flight destroy's spell is noted, so this holds one.
local startSeq = 0
local lastStart = nil

local listenFrame = nil
local listening = false

--- Clear the latch. The "try the button again" affordance, and nothing else.
function BBB:DestroyClearLatch()
    latched = false
    return true
end

local function latch(self, reason)
    latched = true
    ActionKit.degrade(self, "destroy", reason)
end

-- The spell of the destroy standing now, in flight or selected, or nil.
local function standingSpell()
    local prepared = (flight ~= nil and flight.prepared)
        or (selection ~= nil and selection.prepared) or nil
    return type(prepared) == "table" and prepared.spellId or nil
end

-- The listener, on a private unnamed frame and armed only while something is selected
-- or in flight: AceEvent binds one callback per (addon, event), so a fan-out
-- registration here would replace Bags.lua's. The handler clears flags and performs
-- nothing; the next cast is the player's.
local function onListenEvent(_frame, event, unit, castGuid, spellId)
    if event == SETTLE_EVENT then
        if flight == nil then return end
        -- A closing sweep is this cast's report only once the targeted slot has moved,
        -- never the item's total (a bank or mail withdrawal mid-cast moves that too). A
        -- cast that never moves the stack closes on the stop events or the settle
        -- timeout, as `unknown`; a flight whose bags cannot be read closes on the sweep.
        local prepared = flight.prepared
        local source = type(prepared) == "table" and prepared.source or nil
        local api = BBB.Containers.readApi()
        local now = api ~= nil and targetCount(api, source) or nil
        if now == nil or type(source.count) ~= "number" or now ~= source.count then
            flight.reported = true
        end
        return
    end
    if event == CAST_EVENT then
        -- The player's own finished cast, noted and nothing more. Another unit's, or
        -- one whose payload this client marks secret, is not the player's.
        if secret(unit) or unit ~= "player" or secret(spellId) then return end
        local spell = tonumber(spellId)
        if spell == nil then return end
        castSeq = castSeq + 1
        -- One record per spell, rewritten in place: the listener stands for the session
        -- once a row armed it, and every cast in a fight passes through here.
        local cast = playerCasts[spell]
        if cast == nil then
            cast = {}
            playerCasts[spell] = cast
        end
        cast.seq = castSeq
        ActionKit.stampPending(BBB, cast)
        return
    end
    -- The player's own payloads, read past the secret marking as the finished cast's
    -- are; a stop or a start whose unit, spell or GUID cannot be compared is not one
    -- this file can attribute, and the settle ceiling stands for it.
    if event == START_EVENT or STOP_SET[event] then
        if secret(unit) or unit ~= "player" or secret(spellId) or secret(castGuid) then
            return
        end
        local spell = tonumber(spellId)
        if spell == nil or spell ~= standingSpell() then return end
        if event == START_EVENT then
            startSeq = startSeq + 1
            lastStart = { spell = spell, guid = castGuid, seq = startSeq }
            return
        end
        if flight == nil then return end
        -- This flight's own cast has started under a GUID, and the stop names another:
        -- a second attempt the client refused while this cast runs. Not this cast.
        local started = lastStart
        if started ~= nil and started.spell == spell and started.seq > (flight.startSeq or 0)
            and started.guid ~= castGuid then
            return
        end
        -- The cast stopped. The flight ends HERE rather than on the settle ceiling,
        -- and the bags say what it did: a stack untouched is nothing destroyed, the
        -- sentence an interruption earns, and a stack that did move is still counted.
        flight.reported = true
        return
    end
    -- An abort. A standing destroy that survived a merchant window or a world
    -- transition would be armed against a screen the player has left.
    selection = nil
    if flight ~= nil then flight.aborted = true end
end

local function listen()
    if listenFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", onListenEvent)
        listenFrame = frame
    end
    if listening then return end
    -- One pcall PER registration: `RegisterEvent` raises on an event a client does
    -- not publish, and a single protected block around the set would lose every
    -- registration after the first unknown one.
    pcall(listenFrame.RegisterEvent, listenFrame, SETTLE_EVENT)
    for _, event in ipairs(ABORT_EVENTS) do
        pcall(listenFrame.RegisterEvent, listenFrame, event)
    end
    -- The player's casts are asked for the player alone where the frame can say so:
    -- the client then hands over no other unit's payload to compare. The handler
    -- still filters the unit for a client whose frames cannot register per unit.
    for _, event in ipairs(PLAYER_CAST_EVENTS) do
        if callable(listenFrame.RegisterUnitEvent) then
            pcall(listenFrame.RegisterUnitEvent, listenFrame, event, "player")
        else
            pcall(listenFrame.RegisterEvent, listenFrame, event)
        end
    end
    listening = true
end

local function unlisten()
    if listenFrame and listening and callable(listenFrame.UnregisterEvent) then
        pcall(listenFrame.UnregisterEvent, listenFrame, SETTLE_EVENT)
        for _, event in ipairs(ABORT_EVENTS) do
            pcall(listenFrame.UnregisterEvent, listenFrame, event)
        end
        for _, event in ipairs(PLAYER_CAST_EVENTS) do
            pcall(listenFrame.UnregisterEvent, listenFrame, event)
        end
    end
    listening = false
end

-- An aborted flight is over too: its own event ended it.
local function settleDone(self)
    if flight ~= nil and flight.aborted then return true end
    return ActionKit.settleDone(self, flight, BBB.DESTROY_SETTLE_SECONDS)
end

-- Whether a confirmation may be armed now. An outstanding flight blocks the next one
-- until the surface closes it, because two casts sharing one observation window could
-- not be told apart. Answers false plus `destroy_in_flight` where not.
local function destroyArmable(self)
    if flight ~= nil then return false, "destroy_in_flight" end
    return true
end

--- The destroy still in flight, or nil. A read, and the only route a surface has
--- to the outstanding attempt's own facts.
function BBB:DestroyPending()
    if flight == nil then return nil end
    return {
        taskUid = flight.taskUid,
        reported = flight.reported and true or false,
        aborted = flight.aborted and true or false,
        timedOut = flight.timedOut and true or false,
    }
end

--- Name the task a surface has selected, before anything is revalidated. A read
--- and a note: nothing is prepared, nothing is armed and no client call is made.
function BBB:DestroySelectTask(taskUid)
    if type(taskUid) ~= "string" then return false end
    listen()
    selection = { taskUid = taskUid, prepared = nil }
    return true
end

--- Where this family stands, as one of `BBB.DESTROY_STATES`.
---
--- DERIVED at read time rather than stored, so a client whose targeting cursor
--- vanished between two questions answers the second one honestly instead of
--- replaying the first.
function BBB:DestroyState()
    if flight ~= nil then
        if settleDone(self) then return "observed" end
        return "in_flight"
    end
    if selection == nil then return "idle" end
    if selection.prepared == nil then return "task_selected" end
    if selection.prepared.mechanic == "cast_then_use" then
        if ourCastPending(selection.prepared.spellId) == true then return "cast_pending" end
        return "awaiting_cast"
    end
    return "awaiting_confirm"
end

-- ── Receipts ────────────────────────────────────────────────────────────────

local receipt = ActionKit.receipt

local function blockedReceipt(self, uid, revision, reason)
    -- The revision is REQUIRED on a task-level row and the refusal paths that run
    -- before a record exists do not carry one, so it is resolved here rather than
    -- at four call sites: a receipt refused for a missing field is a diagnostic the
    -- site never sees, which is the silence the whole lane exists to prevent.
    if revision == nil and uid ~= nil then
        local record = taskRecord(self, uid)
        revision = record and record.revision or nil
    end
    return ActionKit.blockedReceipt(self, uid, revision,
        BBB.DESTROY_WIRE_REASONS[reason] or "validation_failed")
end

-- ── describe: capability only ───────────────────────────────────────────────

--- What this family can do on this client right now. Pure client reads, never a
--- number and never a server request, so `/bbb verify` and an idle panel may call
--- it at any time.
function BBB:DestroyDescribe()
    self:DestroyEnsureAdapter()
    if not callable(self.ActionFamilyEnabled) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, "destroy")
    if not ok or enabled ~= true then
        return { available = false, reason = "kill_switch_off", generation = "n/a" }
    end
    if type(BBB.Containers) ~= "table" or not callable(BBB.Containers.ParseItemLink) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if BBB.Containers.readApi() == nil then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    -- A client offering NEITHER mechanic still has a destroy SECTION — the rows
    -- list, the values render and the player performs the cast themselves — so the
    -- family stays available and the per-item refusal is what names the gap.
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── The eligibility ladder ──────────────────────────────────────────────────
--
-- ONE function, for `prepare`'s record and for `commit`'s re-derivation inside the
-- click, so a destroy is never validated against something the click did not re-read.
local function revalidate(self, uid, previous)
    local action, reason = actionFor(self, uid, "destroy")
    if action == nil then return refuse(reason, diffFor(reason)) end
    if locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end

    -- The plan's own arithmetic, before any client read: a candidate the compiler's
    -- value guard should never have emitted is refused whole rather than rendered.
    local legend = action.srcs
    local margin = moneyLeaf(action.marginCopper, legend)
    if margin.known and margin.copper < 0 then
        return refuse("negative_margin", diffFor("negative_margin", {
            field("value", margin.copper, margin.copper, "money"),
        }))
    end

    -- The mechanic, per ITEM: the family may be fine while this row's spell is not
    -- resolvable on this client.
    local spellId = boundedInt(action.spellId, 1, 2147483647)
    if spellId == nil then
        return refuse("mechanic_unavailable", diffFor("mechanic_unavailable"))
    end
    local mechanic, mechanicReason = self:DestroyMechanic(spellId)
    if mechanic == nil then
        return refuse(mechanicReason, diffFor("mechanic_unavailable"))
    end
    local known = spellKnown(spellId)
    if known == "unlearned" then
        return refuse("spell_unknown", diffFor("spell_unknown"))
    end

    local api = BBB.Containers.readApi()
    if api == nil then return refuse("adapter_unsupported") end
    local containers = BBB.Containers.carriedBags()
    local minStack = boundedInt(action.minStack, 1, 1000) or 1

    -- What the task still wants, before any stack is read (the progress block above).
    -- A task destroyed in full is not offered again: the plan resident until the next
    -- sync still lists it, and that plan is what is out of date.
    local record = taskRecord(self, uid)
    local requested = boundedInt(action.qty, 1, 1000000) or minStack
    local done = destroyedSoFar(self, uid, record)
    if done >= requested then return refuse("plan_stale", diffFor("plan_stale")) end

    -- The stack, at the SLOT the confirmation was armed against where there is one.
    -- That order matters: the task's item may still exist elsewhere in the bags
    -- while the slot the player was SHOWN now holds something else, and destroying
    -- the other stack is not what they confirmed. Searching first would report that
    -- as "not there" or, worse, silently substitute a neighbour.
    local source
    if previous and previous.source then
        local live = BBB.Containers.readSlot(api, previous.source.bag, previous.source.slot)
        if live == nil then
            return refuse("item_absent", diffFor("item_absent", {
                field("item", previous.source.key, nil, "item"),
            }))
        end
        -- The slot holds SOMETHING this build cannot name. That is not an absent
        -- item and it is certainly not the armed one: an unreadable variant is
        -- reported as a difference, never resolved to the base item and cast on.
        if live.key == nil then
            return refuse("variant_mismatch", diffFor("variant_mismatch", {
                field("item", previous.source.key, nil, "item"),
            }))
        end
        if live.key ~= action.itemKey then
            return refuse("variant_mismatch", diffFor("variant_mismatch", {
                field("item", previous.source.key, live.key, "item"),
            }))
        end
        if live.count < minStack then
            return refuse("min_stack_short", diffFor("min_stack_short", {
                field("qty", minStack, live.count, "qty"),
            }))
        end
        source = live
    else
        local found, seen, spare, unreadable, held, kept = anchorSlot(api, containers,
            action.itemKey, minStack, keyItemId(action.itemKey))
        if found == nil and kept > 0 and held < minStack then
            if held + kept >= minStack then
                return refuse("player_locked", diffFor("player_locked", {
                    field("item", action.itemKey, nil, "item"),
                }))
            end
            local diff = diffFor("min_stack_short", {
                field("qty", minStack, held + kept, "qty"),
            })
            diff.short = { have = held + kept, need = minStack }
            return refuse("min_stack_short", diff)
        end
        if found == nil then
            if seen == nil then
                -- A stack of the same base id whose link this build cannot name is
                -- not an absent item: the fix is a client that answers, not a
                -- shopping trip, so the two carry different words — and the one
                -- word this family must never answer is "close enough".
                if unreadable ~= nil then
                    return refuse("variant_mismatch", diffFor("variant_mismatch", {
                        field("item", action.itemKey, nil, "item"),
                    }))
                end
                return refuse("item_absent", diffFor("item_absent", {
                    field("item", action.itemKey, nil, "item"),
                }))
            end
            -- The stack is there and it is unsplit rather than missing. Where the
            -- player's stacks together fill one cast, the refusal carries the FIX: an
            -- in-bags combine the player performs, with the destroy re-armed by the
            -- bag update that follows. Short in total, there is nothing to combine.
            local diff = diffFor("min_stack_short", {
                field("qty", minStack, seen.count, "qty"),
            })
            if held < minStack then
                -- Short in total: the sentence says how many the player has.
                diff.short = { have = held, need = minStack }
                return refuse("min_stack_short", diff)
            end
            diff.combine = {
                itemKey = action.itemKey,
                bag = seen.bag,
                slot = seen.slot,
                fromBag = spare and spare.bag or nil,
                fromSlot = spare and spare.slot or nil,
                have = seen.count,
                need = minStack,
            }
            return refuse("min_stack_short", diff)
        end
        source = found
    end

    return {
        action = action,
        api = api,
        containers = containers,
        mechanic = mechanic,
        spellId = spellId,
        spellKnown = known == "known" and "known" or "unknown",
        minStack = minStack,
        requested = requested,
        done = done,
        source = source,
        record = record,
        legend = legend,
        margin = margin,
    }
end

-- ── dryRun: the idle verdict, as a closed code ──────────────────────────────

--- The idle verdict for a task. Local reads only — no server request, no protected
--- call, no commit — and it answers a member of `BBB.ACTION_DRY_RUN_CODES`, never a
--- number: a verdict carrying a figure would make an idle panel a price surface.
function BBB:DestroyDryRun(task)
    local uid = type(task) == "table" and task.taskUid or task
    if type(uid) ~= "string" then return "no_task" end
    local row = self:DestroyDescribe()
    if not row.available then return "unknown" end
    if latched then return "blocked_protection" end
    local armable = destroyArmable(self)
    if not armable then return "throttled" end

    local resolved, reason = revalidate(self, uid, nil)
    if resolved == nil then
        if reason == "plan_stale" then return "revalidation_diff" end
        if reason == "house_closed" then return "panel_not_opened" end
        if reason == "in_combat" then return "blocked_protection" end
        if reason == "locally_ignored" or reason == "player_locked"
            or reason == "negative_margin" or reason == "min_stack_short" or reason == "item_absent"
            or reason == "variant_mismatch" then
            return "revalidation_diff"
        end
        return "unknown"
    end
    -- Model B needs the player's own cast of THIS destroy's spell before anything may
    -- be armed, and saying so as a verdict is what lets the surface render the
    -- instruction rather than a live button.
    if resolved.mechanic == "cast_then_use" and ourCastPending(resolved.spellId) ~= true then
        return "blocked_protection"
    end
    return "ready"
end

-- ── prepare: the full live revalidation ─────────────────────────────────────

local function preparedFrom(self, uid, resolved)
    local stamps = planState(self) and self:WorkflowReceiptStamps(uid) or {}
    local action = resolved.action
    local legend = resolved.legend
    return {
        taskUid = uid,
        taskRevision = resolved.record and resolved.record.revision or nil,
        collectionGeneration = self:CollectionGeneration(),
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        itemKey = action.itemKey,
        method = action.method,
        spellId = resolved.spellId,
        spellName = action.spellName,
        spellKnown = resolved.spellKnown,
        minStack = resolved.minStack,
        qty = resolved.requested,
        remainingQty = math.max(0, resolved.requested - resolved.done),
        casts = DESTROY_NUM_CASTS,
        confirmClass = action.confirmClass,
        mechanic = resolved.mechanic,
        inputValue = moneyLeaf(action.inputValueCopper, legend),
        outputValue = moneyLeaf(action.outputValueCopper, legend),
        margin = resolved.margin,
        source = { bag = resolved.source.bag, slot = resolved.source.slot,
                   count = resolved.source.count, key = resolved.source.key,
                   itemId = resolved.source.itemId },
        progress = { qty = resolved.done, requestedQty = resolved.requested },
        before = { carried = carriedCount(resolved.api, resolved.containers,
                                          resolved.source.itemId) },
    }
end

--- Of the destroy tasks `taskUids` names, the set the lock alone stands in the way of: no
--- stack the player has not locked makes one cast and the locked ones would, as `revalidate`
--- reads it before it refuses `player_locked`. Read from the bags whatever else would refuse
--- the task, so a task cast by hand is left out too; the Destroy section leaves these out.
function BBB:DestroyHeldOnly(taskUids)
    local out = {}
    local api = BBB.Containers.readApi()
    if type(taskUids) ~= "table" or api == nil then return out end
    local containers = BBB.Containers.carriedBags()
    for _, uid in ipairs(taskUids) do
        local action = type(uid) == "string" and actionFor(self, uid, "destroy") or nil
        if type(action) == "table" and type(action.itemKey) == "string" then
            local minStack = boundedInt(action.minStack, 1, 1000) or 1
            local found, _, _, _, held, kept = anchorSlot(api, containers, action.itemKey,
                minStack, keyItemId(action.itemKey))
            if found == nil and kept > 0 and held < minStack and held + kept >= minStack then
                out[uid] = true
            end
        end
    end
    return out
end

-- Everything a confirmation needs. Reads only (no store write, receipt or protected
-- call), and `DestroyCommit` runs the same ladder again inside the click. Answers the
-- prepared record, or a `BBB.DESTROY_REFUSALS` member and, where an input moved, the
-- diff.
function BBB:DestroyPrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:DestroyDescribe()
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat("closed") then return refuse("in_combat", diffFor("in_combat")) end
    local armable, armReason = destroyArmable(self)
    if not armable then return refuse(armReason, diffFor(armReason)) end
    if latched then return refuse("adapter_unsupported", diffFor("adapter_unsupported")) end

    -- The receipt queue, asked before anything irreversible is offered: a destroy whose
    -- evidence cannot be kept is refused. Through the collector's peek, which creates
    -- nothing on a paint; `commit` asks the gate itself inside the click.
    local capacityOf = self.WorkflowReceiptCapacityPeek
    if not callable(capacityOf) then capacityOf = self.WorkflowReceiptCapacity end
    if callable(capacityOf) then
        local ok, capacity = pcall(capacityOf, self)
        if ok and type(capacity) == "table" and capacity.full == true then
            return refuse("throttled", diffFor("throttled"))
        end
    end

    -- A refusal here is answered, never recorded: the surface asks on every paint, so a
    -- receipt here would be one `task_blocked` row per repaint. The block a press ran
    -- into is recorded by `commitRefusal`.
    local resolved, reason, diff = revalidate(self, uid, nil)
    if resolved == nil then return nil, reason, diff end

    local prepared = preparedFrom(self, uid, resolved)
    listen()
    selection = { taskUid = uid, prepared = prepared }
    return prepared
end

-- ── The confirmation copy ───────────────────────────────────────────────────

--- The unknown word. One spelling, so a surface cannot mint a second one and a
--- test can assert the substitution never happened.
function BBB:DestroyUnknownText()
    return label("DESTROY_VALUE_UNKNOWN", "unknown")
end

local function moneyText(self, leaf)
    if type(leaf) ~= "table" or leaf.known ~= true then return self:DestroyUnknownText() end
    if not callable(self.FormatMoneyIcons) then return tostring(leaf.copper) end
    local ok, text = pcall(self.FormatMoneyIcons, self, leaf.copper)
    if not ok or type(text) ~= "string" then return tostring(leaf.copper) end
    return text
end

-- The facts a confirmation renders, as data. `needsValueConfirmation` is the raised
-- confirm class, which names the input value and the expected margin before the click.
-- Answers `{ confirmClass, inputValue, outputValue, margin, marginKnown,
-- needsValueConfirmation }`.
function BBB:DestroyConfirmFacts(prepared)
    if type(prepared) ~= "table" then return nil end
    return {
        confirmClass = prepared.confirmClass,
        inputValue = moneyText(self, prepared.inputValue),
        outputValue = moneyText(self, prepared.outputValue),
        margin = moneyText(self, prepared.margin),
        marginKnown = type(prepared.margin) == "table" and prepared.margin.known == true,
        needsValueConfirmation = prepared.confirmClass == "high",
    }
end

--- The one sentence a confirmation renders. Resolved at CALL time, because
--- `Locales\enUS.lua` loads after this file and a label resolved at load is nil for
--- the session.
function BBB:DestroyConfirmText(prepared)
    local facts = self:DestroyConfirmFacts(prepared)
    if facts == nil then return nil end
    return BBB.FormatLabel("DESTROY_CONFIRM_VALUE",
        "this stack is worth %s; the expected gain is %s",
        facts.inputValue, facts.margin)
end

--- What the player has destroyed against this task: the plan's own count, or this
--- character's saved running total where that is larger (the progress block above).
function BBB:DestroyProgress(taskUid)
    if type(taskUid) ~= "string" then return nil end
    local record = taskRecord(self, taskUid)
    local requested = 0
    if record and type(record.progress) == "table" then
        requested = math.max(0, math.floor(tonumber(record.progress.requestedQty) or 0))
    end
    return { qty = destroyedSoFar(self, taskUid, record), requestedQty = requested }
end

--- The progress sentence, with its own plural forms: "1 stack" and "12 stacks" are
--- two strings, and a surface that concatenated a count onto one of them would ship
--- the wrong one half the time.
function BBB:DestroyProgressText(taskUid)
    local progress = self:DestroyProgress(taskUid)
    if progress == nil then return nil end
    return BBB.FormatLabel("DESTROY_PROGRESS", "%d of %d destroyed",
        progress.qty, progress.requestedQty)
end

--- The combine step a `min_stack_short` refusal offers, as a sentence.
function BBB:DestroyCombineText(step)
    if type(step) ~= "table" then return nil end
    return BBB.FormatLabel("DESTROY_COMBINE_STACKS",
        "your largest stack has %d of the %d needed for one go; combine your stacks first.",
        tonumber(step.have) or 0, tonumber(step.need) or 0)
end

-- ── commit: the one place a destroy call is reachable ───────────────────────

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared and prepared.taskUid or nil,
        prepared and prepared.taskRevision or nil, reason)
    local result = ActionKit.commitRefusal(prepared, reason, diff or diffFor(reason),
        "casts", latched)
    result.mechanic = prepared and prepared.mechanic or nil
    return result
end

-- Only OUR call's refusal latches the family (ActionKit.refusalVerdict).
local refusalVerdict = ActionKit.refusalVerdict

-- The one function in this file that names a destroy call, named `commit` because that
-- is the only frame the shipped movement guard admits a container use in. Both
-- mechanics are resolved here, so an absent write is reported by the first confirmed
-- attempt rather than by a probe.
local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    if not ActionKit.sameGeneration(self, prepared) then
        return commitRefusal(self, nil, "plan_stale")
    end
    -- The kill switches, first and every time. A family switched off between the
    -- arm and the click performs nothing, and the receipt says which switch it was.
    local row = self:DestroyDescribe()
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat("closed") then return commitRefusal(self, prepared, "in_combat") end
    local armable, armReason = destroyArmable(self)
    if not armable then return commitRefusal(self, prepared, armReason) end

    -- Recovery can use the last receipt slot or finish the task.
    resolveKeptCasts(self)

    -- The receipt queue, re-asked inside the click (it can fill between arm and press):
    -- a destroy whose attempt and result rows are dropped is an item gone with no
    -- evidence, so the click refuses. CraftAdapter's commit re-asks for the same reason.
    if callable(self.WorkflowReceiptCapacity) then
        local okCapacity, capacity = pcall(self.WorkflowReceiptCapacity, self)
        if okCapacity and type(capacity) == "table" and capacity.full == true then
            return commitRefusal(self, prepared, "throttled")
        end
    end

    -- The confirmation the player was shown must still stand: after an abort, a click
    -- confirms a screen that is gone.
    if selection == nil or selection.taskUid ~= prepared.taskUid then
        return commitRefusal(self, prepared, "revalidation_diff")
    end

    local resolved, reason, diff = revalidate(self, prepared.taskUid, prepared)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end
    if resolved.mechanic ~= prepared.mechanic then
        return commitRefusal(self, prepared, "revalidation_diff")
    end
    -- The stack as the click read it is the flight's baseline: a merge since the arm
    -- would otherwise read as the cast's own movement.
    if type(prepared.source) == "table" then prepared.source.count = resolved.source.count end
    if type(prepared.before) == "table" then
        prepared.before.carried = carriedCount(resolved.api, resolved.containers,
            resolved.source.itemId)
    end

    -- THE TWO CALLS, RESOLVED HERE AND NAMED NOWHERE ELSE — and resolved as plain
    -- upvalues rather than through a closure, deliberately: the shipped movement
    -- guard reads the INNERMOST enclosing function of every container symbol, and a
    -- `function() ... end` wrapper would put the call inside an anonymous frame,
    -- which is exactly the shape a deferred call takes.
    local bag, slot = resolved.source.bag, resolved.source.slot
    if BBB.Containers.playerHeld(bag, slot) then
        return commitRefusal(self, prepared, "player_locked", diffFor("player_locked"))
    end
    local craftCall, useCall, target, call

    if resolved.mechanic == "craft_target" then
        local craft = salvageApi(resolved.spellId)
        if craft == nil then return commitRefusal(self, prepared, "mechanic_unavailable") end
        -- A static METHOD defined with a colon (Blizzard_ObjectAPI's ItemLocation.lua):
        -- the table goes in as `self`, or the bag lands in `self` and the salvage
        -- targets the wrong slot.
        local okTarget, handle = guarded(craft.location.CreateFromBagAndSlot, craft.location,
            bag, slot)
        if not okTarget or handle == nil then
            return commitRefusal(self, prepared, "mechanic_unavailable")
        end
        target, craftCall, call = handle, craft.call, "C_TradeSkillUI.CraftSalvage"
    else
        -- THE HARD PRECONDITION. Read immediately before the call and never
        -- cached: with no targeting cursor pending, the container use below is the
        -- ordinary "use this item" and equips and soulbinds an equippable green —
        -- and with ANOTHER spell's cursor pending it lands that spell on the slot.
        -- Both are this destroy's own cast not being pending, and both touch nothing.
        if ourCastPending(resolved.spellId) ~= true then
            return commitRefusal(self, prepared, "no_pending_cast",
                diffFor("no_pending_cast"))
        end
        local ns = _G.C_Container
        if type(ns) == "table" and callable(ns.UseContainerItem) then
            useCall, call = ns.UseContainerItem, "C_Container.UseContainerItem"
        elseif callable(_G.UseContainerItem) then
            useCall, call = _G.UseContainerItem, "UseContainerItem"
        else
            return commitRefusal(self, prepared, "mechanic_unavailable")
        end
    end

    local pending = ActionKit.stampPending(self, {
        bag = bag, slot = slot, key = resolved.source.key, itemId = resolved.source.itemId,
        count = resolved.source.count, qty = resolved.minStack,
        planSequence = prepared.planSequence, deviceRef = prepared.deviceRef,
    }, resolved.requested)

    receipt(self, "action_attempted", {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
    })

    local token = nil
    if callable(self.ArmWorkflowAction) then
        local okToken, armed = pcall(self.ArmWorkflowAction, self, prepared.taskUid, call)
        if okToken then token = armed end
    end
    -- The count of noted cast starts BEFORE the call: a start past it is this call's own
    -- cast, whether the client announces it inside the call or a frame later.
    local startsBefore = startSeq

    -- The call's own answer is kept: a call that raised destroyed nothing, so it opens
    -- no settle window and never answers `ok`.
    local called
    if craftCall ~= nil then
        -- CraftSalvage(recipeSpellID, numCasts, itemTarget): the target is the third
        -- argument and the only one after the count this family passes — a salvage
        -- consumes the targeted stack, not a reagent set. The cast count is the
        -- pinned one and never the task's quantity.
        called = guarded(craftCall, resolved.spellId, DESTROY_NUM_CASTS, target)
    else
        called = guarded(useCall, bag, slot)
    end

    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end
    if refused then
        latch(self, refused)
        receipt(self, "action_result_observed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            payload = { result = "failed", progress = { qty = 0 } },
            reasonCode = "client_error",
        })
        return commitRefusal(self, prepared, refused)
    end
    -- A raise the client did NOT attribute as a protection refusal: the call did
    -- not run (a type the client rejects, a recipe it will not salvage), so nothing
    -- was destroyed and there is nothing for a settle window to observe. It is not
    -- a protection verdict either, so the family does not latch — the next press
    -- is free to try again — but this press says what happened, on both lanes.
    if not called then
        receipt(self, "action_result_observed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            payload = { result = "failed", progress = { qty = 0 } },
            reasonCode = "client_error",
        })
        return commitRefusal(self, prepared, "client_refused")
    end

    -- The window opens AFTER the call rather than before it, and that is the
    -- honest order for this family: there is no completion event to miss, and the
    -- only evidence is the bag reading `prepare` already took. The record is marked
    -- ATTEMPTED: our own call is its signal, where a guided record's is the player's
    -- cast (`DestroyObserve`).
    prepared.attempted = true
    flight = {
        taskUid = prepared.taskUid,
        at = serverNow(self),
        prepared = prepared,
        call = call,
        startSeq = startsBefore,
    }
    keepCast(self, prepared, pending)
    if callable(self.AddEventListener) then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnDestroyLogout")
    end
    listen()

    return {
        ok = true,
        taskUid = prepared.taskUid,
        casts = DESTROY_NUM_CASTS,
        call = call,
        mechanic = resolved.mechanic,
        refusal = nil,
    }
end

-- Perform ONE cast, from a real `OnClick` only: nothing in this file reaches it from a
-- timer, event or OnUpdate. Re-runs the whole ladder first and stops on any difference
-- with zero client calls. Answers `{ ok, taskUid, casts, call, mechanic, refusal,
-- guided }`.
function BBB:DestroyCommit(prepared)
    return commit(self, prepared)
end

-- ── The click that reaches it ───────────────────────────────────────────────

--- Bind a confirm control to this family's commit: the surface owns the button's look
--- and arming, this file what its click does. Bound to the commit directly rather than
--- through `BBB:CommitAction`: `destroy` ships `player-executes`, so the registry
--- refuses its arm, and the flight is what holds a second cast. `context.onResult`,
--- when present, is handed the click's answer (a client ignores an OnClick's return).
function BBB:DestroyBindCommit(button, context)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = BBB:DestroyCommit(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- ── The guided hand-off: what the player's own destroy could have caused ────
--
-- On guided manual the player destroys in the game's own UI and this checks it
-- happened. A shrunk bag is not a destroy (a bank move shrinks it too): the evidence is
-- the player's cast of the task's own spell since the hand-off was armed, then the stack
-- leaving by exactly one cast's count within the settle window. Anything else is
-- `unknown`.

-- Read-time expiry. A client with no clock has no window, so its reading counts nothing.
local function handoffLapsed(self, handoff)
    local now = serverNow(self)
    if now == nil or type(handoff.at) ~= "number" then return true end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.DESTROY_GUIDED_SECONDS, 600)))
    return now - handoff.at > ceiling
end

-- Whether the player finished a cast of `spellId` since `handoff` was armed, and
-- recently enough to be the cast that moved the stack now leaving: a mill of another
-- stack a while before five of these were banked is not their destroy.
local function castSince(self, spellId, handoff)
    local cast = spellId ~= nil and playerCasts[spellId] or nil
    if type(cast) ~= "table" or cast.seq <= (handoff.castSeq or 0) then return false end
    local now = serverNow(self)
    if now == nil or cast.capturedAt == nil then return false end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.DESTROY_SETTLE_SECONDS, 10)))
    return now - cast.capturedAt <= ceiling
end

--- Arm the guided hand-off on `prepared`: the bag reading the player's own destroy is
--- measured against, and the point after which a cast counts. Called on every paint
--- with the standing record as `standing`: unmoved bags renew it, moved bags leave it
--- for the observation, and a lapsed one is replaced. Answers whether one stands.
function BBB:DestroyGuidedArm(prepared, standing)
    if not ActionKit.sameGeneration(self, prepared) or prepared.attempted == true then return false end
    if type(standing) == "table" and standing ~= prepared
        and ActionKit.sameGeneration(self, standing.handoff) then
        prepared.handoff = standing.handoff
    end
    local api = BBB.Containers.readApi()
    local itemId = type(prepared.source) == "table" and prepared.source.itemId or nil
    if api == nil or itemId == nil then
        prepared.handoff = nil
        return false
    end
    -- The player's cast is only heard while the listener stands.
    listen()
    local carried = carriedCount(api, BBB.Containers.carriedBags(), itemId)
    local handoff = prepared.handoff
    if type(handoff) == "table" and not handoffLapsed(self, handoff) then
        if handoff.carried == carried then handoff.at = serverNow(self) end
        return true
    end
    handoff = { carried = carried, at = serverNow(self), castSeq = castSeq,
        planSequence = prepared.planSequence, deviceRef = prepared.deviceRef,
        collectionGeneration = prepared.collectionGeneration, requestedQty = prepared.qty }
    -- The player's next cast can change a kept cast's slot. Read it before that happens,
    -- but write nothing until a cast actually lands.
    for _, entry in pairs(progressStore(false) or {}) do
        if type(entry) == "table" and type(entry.pending) == "table" then
            handoff.readings = handoff.readings or {}
            handoff.readings[entry.pending] = castReading(entry.pending)
        end
    end
    prepared.handoff = handoff
    return true
end

-- ── observe: what the client actually did ───────────────────────────────────

-- The outcome of the cast `prepared` named, by bag diff: no event says a destroy
-- completed, and an interrupted one fires the same bag update. `unknown` while the
-- client settles is not failure. An attempted record's evidence is the diff after the
-- click; a guided one's is the hand-off above, and a reading the row cannot own comes
-- back marked `discard` so the surface re-arms. Answers a `BBB.DESTROY_OUTCOMES` member
-- and `{ destroyed, before, after }`.
function BBB:DestroyObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = BBB.Containers.readApi()
    if api == nil then return "unknown" end
    if not settleDone(self) then return "unknown" end
    local after = carriedCount(api, BBB.Containers.carriedBags(),
        prepared.source and prepared.source.itemId)
    if prepared.attempted ~= true then
        local handoff = prepared.handoff
        if type(handoff) ~= "table" then return "unknown", { destroyed = 0 } end
        if handoffLapsed(self, handoff) then
            return "unknown", { destroyed = 0, discard = true }
        end
        local destroyed = handoff.carried - after
        local detail = { destroyed = destroyed, before = handoff.carried, after = after }
        if destroyed == prepared.minStack and castSince(self, prepared.spellId, handoff) then
            return "confirmed", detail
        end
        if destroyed ~= 0 then detail.discard = true end
        return "unknown", detail
    end
    -- An attempted cast is measured at the stack it was aimed at, never the item's total
    -- (a bank or mail withdrawal mid-cast moves that too). A record naming no counted
    -- stack has only the total to go on.
    local before = type(prepared.source) == "table" and tonumber(prepared.source.count) or nil
    local target = before ~= nil and targetCount(api, prepared.source) or nil
    if target ~= nil then
        after = target
    else
        before = (prepared.before and prepared.before.carried) or 0
    end
    local destroyed = before - after
    local detail = { destroyed = destroyed, before = before, after = after }
    if destroyed == prepared.minStack then return "confirmed", detail end
    if destroyed == 0 then
        -- Nothing left the bags. `failed` presumes an observed refusal; a client
        -- that never reported at all has told us nothing, which is a different
        -- sentence to the player.
        if flight ~= nil and flight.timedOut then return "unknown", detail end
        return "failed", detail
    end
    return "unknown", detail
end

-- Close the outstanding cast and record what the client did. Called by the surface
-- AFTER the settle, never by a timer: the receipt is a statement about a destroy
-- the player made, and nothing here begins the next one. Answers the outcome word
-- it recorded.
function BBB:DestroySettleOutcome(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local outcome, detail = self:DestroyObserve(prepared)
    -- A GUIDED record records only a destroy it OBSERVED: no call of ours was made, so
    -- a destroy not yet seen is one still to come rather than a result to report.
    if prepared.attempted ~= true and outcome ~= "confirmed" then return outcome, detail end
    if outcome == "unknown" and flight ~= nil and not settleDone(self) then
        return outcome, detail
    end
    local stamp = prepared.pendingCast
    if prepared.attempted ~= true then
        stamp = prepared.handoff
        if stamp.readings then resolveKeptCasts(self, nil, stamp.readings) end
        local cast = playerCasts[prepared.spellId]
        stamp.capturedAt = cast.capturedAt
        stamp.taskSyncAllowed = cast.taskSyncAllowed and cast.collectionGeneration == stamp.collectionGeneration
    end
    local destroyed = outcome == "confirmed" and detail.destroyed or 0
    finishCast(self, prepared.taskUid, prepared.taskRevision, stamp, outcome, destroyed, false)
    flight = nil
    selection = nil
    unlisten()
    return outcome, detail
end

-- ── A cast the session ends on ─────────────────────────────────────────────

--- PLAYER_LOGOUT, which a /reload fires too, through the Collectors fan-out ahead of the
--- saved-data budget: the cast in flight is read where its settle no longer can be, and every
--- kept cast is resolved, but one whose stack still stands whole, which may yet land.
function BBB:OnDestroyLogout()
    local prepared = flight ~= nil and flight.prepared or nil
    resolveKeptCasts(self, type(prepared) == "table" and prepared.pendingCast or nil)
end

-- A reload preserves the bags. At login, wait for their first readable sweep and keep
-- only the attempts seen on entry. A click before that sweep may start a new cast.
local function onWorldEntered(frame, _, _, reloading)
    pcall(frame.UnregisterEvent, frame, "PLAYER_ENTERING_WORLD")
    local store = progressStore(false)
    if store == nil or flight ~= nil then return end
    local inherited = {}
    for _, entry in pairs(store) do
        if type(entry) == "table" and type(entry.pending) == "table" then
            inherited[entry.pending] = true
        end
    end
    if next(inherited) == nil then return end
    if BBB.PlainValue(reloading) == true then
        resolveKeptCasts(BBB)
    else
        frame:SetScript("OnEvent", function(listener, event)
            if event ~= SETTLE_EVENT then return end
            -- A guided cast may itself have triggered this sweep.
            local prepared = selection and selection.prepared
            local handoff = prepared and prepared.handoff
            local readings = handoff and castSince(BBB, prepared.spellId, handoff) and handoff.readings
            if resolveKeptCasts(BBB, nil, readings, inherited) then return end
            pcall(listener.UnregisterEvent, listener, SETTLE_EVENT)
            listener:SetScript("OnEvent", nil)
        end)
        pcall(frame.RegisterEvent, frame, SETTLE_EVENT)
    end
    if callable(BBB.AddEventListener) then
        pcall(BBB.AddEventListener, BBB, "PLAYER_LOGOUT", "OnDestroyLogout")
    end
end

do
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.RegisterEvent)
            and callable(frame.SetScript) then
            frame:SetScript("OnEvent", onWorldEntered)
            pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
        end
    end
end

-- ── The rendered words ──────────────────────────────────────────────────────
--
-- One-line functions because `Locales\enUS.lua` loads after this file; each keeps its
-- literal key beside its fallback, the shape `test_locales.lua`'s scanner reads.

local REFUSAL_TEXT = {
    adapter_disabled = function()
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("destroy"))
            or label("DESTROY_REFUSAL_ADAPTER_DISABLED", "destroying is switched off in the addon.")
    end,
    adapter_unsupported = function()
        return label("DESTROY_REFUSAL_ADAPTER_UNSUPPORTED",
            "the addon cannot do this, so do it yourself from your bags.")
    end,
    in_combat = function()
        return label("DESTROY_REFUSAL_IN_COMBAT", "not while you are in combat.")
    end,
    throttled = function()
        return label("DESTROY_REFUSAL_THROTTLED",
            "there is no room to record this; /reload or log out, then try again once the"
                .. " desktop app has synced.")
    end,
    plan_stale = function()
        return label("DESTROY_REFUSAL_PLAN_OUT_OF_DATE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload.")
    end,
    schema_unsupported = function()
        return label("DESTROY_REFUSAL_SCHEMA_UNSUPPORTED",
            "the addon does not understand that destroy yet; update the addon.")
    end,
    validation_failed = function()
        return label("DESTROY_REFUSAL_VALIDATION_FAILED",
            "that destroy failed the addon's checks, so it is not offered.")
    end,
    wrong_realm = function()
        return label("DESTROY_REFUSAL_WRONG_REALM", "that destroy belongs to another realm.")
    end,
    wrong_character = function()
        return label("DESTROY_REFUSAL_WRONG_CHARACTER",
            "that destroy belongs to another character.")
    end,
    house_closed = function()
        return label("DESTROY_REFUSAL_HOUSE_CLOSED", "open the window this destroy needs.")
    end,
    client_refused = function()
        return label("DESTROY_REFUSAL_CLIENT_REFUSED", "the game did not perform that destroy.")
    end,
    mechanic_unavailable = function()
        return label("DESTROY_REFUSAL_MECHANIC_UNAVAILABLE",
            "no button can do this; do it yourself.")
    end,
    no_pending_cast = function()
        return label("DESTROY_REFUSAL_NO_PENDING_CAST",
            "cast the spell first; nothing was touched.")
    end,
    spell_unknown = function()
        return label("DESTROY_REFUSAL_SPELL_UNKNOWN",
            "this character has not learned that spell.")
    end,
    item_absent = function()
        return label("DESTROY_REFUSAL_ITEM_ABSENT",
            "that item is not where this destroy expected it.")
    end,
    variant_mismatch = function()
        return label("DESTROY_REFUSAL_VARIANT_MISMATCH",
            "that slot no longer holds the item this destroy named.")
    end,
    -- Names the shortfall only: this sentence stands where no combine can fill one
    -- go (or where the armed stack shrank), so it asks for no step.
    min_stack_short = function()
        return label("DESTROY_REFUSAL_MIN_STACK_SHORT",
            "not enough of this item for one go.")
    end,
    locally_ignored = function()
        return label("DESTROY_REFUSAL_LOCALLY_IGNORED",
            "you asked this addon to skip this item.")
    end,
    player_locked = function()
        return label("ITEM_LOCK_REASON", "Locked")
    end,
    negative_margin = function()
        return label("DESTROY_REFUSAL_NEGATIVE_MARGIN",
            "your task list expects that to lose money; it will not be offered.")
    end,
    destroy_in_flight = function()
        return label("DESTROY_REFUSAL_DESTROY_IN_FLIGHT",
            "the last one has not finished; wait for your bags to settle.")
    end,
    revalidation_diff = function()
        return label("DESTROY_REFUSAL_REVALIDATION_DIFF",
            "something changed since this was checked; look at the difference first.")
    end,
    action_forbidden = function()
        return label("DESTROY_REFUSAL_ACTION_FORBIDDEN",
            "the game does not let addons do this; do it yourself and this list updates.")
    end,
    action_blocked = function()
        return label("DESTROY_REFUSAL_ACTION_BLOCKED",
            "the game blocked this; do it yourself and this list updates.")
    end,
    call_refused_unattributed = function()
        return label("DESTROY_REFUSAL_CALL_REFUSED_UNATTRIBUTED",
            "the game did nothing and gave no reason; do it yourself and this list updates.")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a row reading `min_stack_short` is a typo
--- shipped to a player, and one reading nothing is a typo caught in a test. `diff` is
--- the refusal's own: a `min_stack_short` that offers a combine says the combine.
function BBB:DestroyRefusalText(reason, diff)
    if reason == "min_stack_short" and type(diff) == "table"
        and type(diff.combine) == "table" then
        return self:DestroyCombineText(diff.combine)
    end
    if reason == "min_stack_short" and type(diff) == "table"
        and type(diff.short) == "table" then
        return BBB.FormatLabel("DESTROY_REFUSAL_MIN_STACK_SHORT_COUNTS",
            "you have %d of this item; one go needs %d.",
            tonumber(diff.short.have) or 0, tonumber(diff.short.need) or 0)
    end
    local entry = type(reason) == "string" and REFUSAL_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

-- The client's name for an item id, or nil: the bags' own items are always known to it.
local function itemNameOf(id)
    if type(id) ~= "number" then return nil end
    local items = _G.C_Item
    for _, reader in ipairs({ type(items) == "table" and items.GetItemNameByID or false,
        type(items) == "table" and items.GetItemInfo or false, _G.GetItemInfo or false }) do
        if type(reader) == "function" then
            local ok, name = pcall(reader, id)
            if ok and type(name) == "string" and name ~= "" then return name end
        end
    end
    return nil
end

-- The plan's spell name is file-borne text: escapes stripped and one line, at the plan's
-- own `spellName` bound.
local SPELL_NAME_BYTES = 192
local function spellText(name)
    return BBB.SafeEcho(name, SPELL_NAME_BYTES)
end

--- What to tell a player whose client will not perform the call. Guided manual is
--- the shipped fallback rather than an error state: this addon identifies, values,
--- orders and verifies, and the player performs the destroy in Blizzard's own UI.
--- Named to the spell and the item, because "do it yourself" without the two is an
--- instruction nobody can follow; never a container's index, which is the game's.
function BBB:DestroyGuidedText(prepared)
    local name = type(prepared) == "table"
        and itemNameOf(prepared.source and prepared.source.itemId) or nil
    if name == nil then
        return label("DESTROY_GUIDED_PLAIN",
            "do it yourself from your bags; this list updates once it is done.")
    end
    return BBB.FormatLabel("DESTROY_GUIDED_SLOT",
        "cast %s yourself, then pick the %s in your bags; this list updates once it is done.",
        spellText(prepared.spellName), name)
end

--- The instruction for a `no_pending_cast` refusal: the cast is the player's own
--- hardware event and this addon never makes it.
function BBB:DestroyCastFirstText(prepared)
    local name = type(prepared) == "table" and prepared.spellName or prepared
    return BBB.FormatLabel("DESTROY_CAST_FIRST", "cast %s first", spellText(name))
end

-- ── The registry entry ──────────────────────────────────────────────────────
--
-- Registered lazily, on the first question asked of this family: the registry is
-- per-session and `RegisterActionAdapter` asserts a nil slot, so a load-time claim would
-- refuse every later registration for it.
local registered = {}

--- Register the destroy family with `Actions.lua` if it is not already there.
--- Idempotent and never raises. Published so `/bbb verify` and the surface can ask
--- for the family's row without performing anything.
function BBB:DestroyEnsureAdapter()
    return ActionKit.ensureFamily(self, "destroy", function()
        return {
            family = "destroy",
            -- The family's own third vote, under the registry's master and per-family
            -- switches: the logistics surface's kill switch also takes this family
            -- down, because a switched-off surface must not leave a live commit behind.
            enabled = function() return BBB.LOGISTICS_ENABLED ~= false end,
            describe = function() return BBB:DestroyDescribe() end,
            dryRun = function(task) return BBB:DestroyDryRun(task) end,
            prepare = function(request) return BBB:DestroyPrepare(request) end,
            -- Nothing is configured on a secure frame for this family: the calls are
            -- ordinary calls from our own OnClick, so the arm is bookkeeping the
            -- registry owns and this answers that it has nothing of its own to do.
            arm = function() return true end,
            commit = function(prepared) return BBB:DestroyCommit(prepared) end,
            observe = function(prepared) return BBB:DestroyObserve(prepared) end,
        }
    end, registered)
end
