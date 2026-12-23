-- Mills, prospects or disenchants one stack per confirmed click, then reads the bags to learn
-- whether it happened. No timer or OnUpdate may reach a cast, and Blizzard's own confirmation popup
-- is never answered or hidden.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- ── Tunables ────────────────────────────────────────────────────────────────

-- How long to wait for a client that never reports what a cast did.
BBB.DESTROY_SETTLE_SECONDS = BBB.DESTROY_SETTLE_SECONDS or 10

-- How long a guided hand-off's bag reading counts unless a paint renews it
-- (`BBB:DestroyGuidedArm`).
BBB.DESTROY_GUIDED_SECONDS = BBB.DESTROY_GUIDED_SECONDS or 600

-- Bounds one bag walk, so a bad slot count cannot freeze the client.
BBB.DESTROY_MAX_SLOTS_SCANNED = BBB.DESTROY_MAX_SLOTS_SCANNED or 4096

-- One click is one cast, even where the client would accept more: a destroy cannot be undone.
local DESTROY_NUM_CASTS = 1

-- ── Closed vocabularies ─────────────────────────────────────────────────────

BBB.DESTROY_REFUSALS = {
    "adapter_disabled", "adapter_unsupported", "in_combat", "throttled",
    "plan_stale", "schema_unsupported", "validation_failed", "wrong_realm",
    "wrong_character", "house_closed", "client_refused",
    "mechanic_unavailable", "no_pending_cast", "spell_unknown",
    "item_absent", "variant_mismatch", "min_stack_short",
    "locally_ignored", "player_locked", "negative_margin",
    "destroy_in_flight", "revalidation_diff", "action_forbidden", "action_blocked",
    "call_refused_unattributed",
}

local REFUSAL_SET = {}
for _, reason in ipairs(BBB.DESTROY_REFUSALS) do REFUSAL_SET[reason] = true end

-- The word each refusal is reported as. The receipt store drops any word outside its own
-- `task_blocked` list.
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

-- `craft_target`: a salvage call that names the stack as its target. `cast_then_use`: the player
-- casts the spell, then the click uses the stack.
BBB.DESTROY_MECHANICS = { "craft_target", "cast_then_use" }

-- `unknown` is a normal answer: no event says a destroy completed, and an interrupted one fires the
-- same delayed bag update as a finished one.
BBB.DESTROY_OUTCOMES = { "confirmed", "failed", "unknown" }

-- What `DestroyState` answers. The two cast states belong to `cast_then_use`, `awaiting_confirm` to
-- `craft_target`.
BBB.DESTROY_STATES = {
    "idle", "task_selected", "awaiting_cast", "cast_pending", "awaiting_confirm",
    "in_flight", "observed",
}

-- Each refusal as the diff panel's word. One missing here reads as `revalidation_raised`.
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

-- Either one leaves the screen the destroy was armed on, so a standing destroy ends.
local ABORT_EVENTS = { "MERCHANT_SHOW", "PLAYER_ENTERING_WORLD" }
local SETTLE_EVENT = "BAG_UPDATE_DELAYED"
-- The player's own finished cast: the guided row's evidence that a destroy happened.
local CAST_EVENT = "UNIT_SPELLCAST_SUCCEEDED"
-- Noted so a stop can be matched to the cast it names.
local START_EVENT = "UNIT_SPELLCAST_START"
-- A cast that stopped without landing: interrupted (moving, struck, cancelled) or refused as it
-- began. Without one of these, a cast that never moves its stack waits out the settle time.
local STOP_EVENTS = {
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET",
}
local STOP_SET = {}
local PLAYER_CAST_EVENTS = { CAST_EVENT, START_EVENT }
for _, event in ipairs(STOP_EVENTS) do
    STOP_SET[event] = true
    PLAYER_CAST_EVENTS[#PLAYER_CAST_EVENTS + 1] = event
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return false, nil end
    return true, a, b, c
end

local function refuse(reason, detail)
-- Guards the edit that adds a refusal and forgets the list: its word would render as nothing.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local field = ActionKit.field
local diffFor = ActionKit.diffFor(DIFF_OF_REFUSAL)

local inCombat = ActionKit.inCombat

local serverNow = ActionKit.serverNow

-- Whether the client marks `value` secret, which addon code cannot compare. Retail marks the
-- spellcast payloads of every unit but the player. A predicate that raised counts as a yes.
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
-- A slot's `key` names the exact variant. An unreadable link leaves it nil and matches no task, so
-- a suffixed green the task never named is never disenchanted. The bag diff counts by `itemId`.

-- The base item id in an `i:<id>[:<variant>]` key. It tells a stack whose link is unreadable from
-- an item that is not in the bags.
local function keyItemId(key)
    if type(key) ~= "string" then return nil end
    return tonumber(key:match("^i:(%d+)"))
end

-- Returns `best`, the largest stack that covers one whole cast; `seen` and `spare`, the two largest
-- of any size; `unreadable`, the largest stack of the same base item whose link cannot be read;
-- `held`, the units in stacks the client has not locked (a stack in a mail or a trade cannot be
-- combined); and `kept`, the units in stacks the player locked, which count in none of the others.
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

-- How many of the armed item are left in the slot the cast was aimed at. Another item there counts
-- as none, since a product can land where the stack was; an unreadable link is matched by its base
-- id. Nil when the slot cannot be read.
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

-- Only for a spell the client itself calls a salvage recipe; the milling, prospecting and
-- disenchanting spells are not recipes. `CraftRecipe` is no substitute: its fourth argument is a
-- recipe level, not a target.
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

-- With no cast pending, using a container item is the ordinary use, which equips and soulbinds an
-- equippable green. Without this getter `cast_then_use` is therefore unavailable.
local function pendingCastGetter()
    local f = _G.SpellIsTargeting
    if not callable(f) then return nil end
    return f
end

-- Never cache this: it must hold at the instant of the call. Nil where the client cannot say.
local function castPending()
    local getter = pendingCastGetter()
    if getter == nil then return nil end
    local ok, value = pcall(getter)
    if not ok then return nil end
    -- A truth test of a secret value raises.
    if secret(value) then return nil end
    return BBB.PlainValue(value) and true or false
end

-- `SpellIsTargeting` says a cursor is up, not whose. With an enchanting scroll's cursor pending,
-- the container use would enchant and bind the green instead.
local function currentSpellGetter()
    local ns = _G.C_Spell
    if type(ns) == "table" and callable(ns.IsCurrentSpell) then return ns.IsCurrentSpell end
    local f = _G.IsCurrentSpell
    if callable(f) then return f end
    return nil
end

-- Whether this client's data holds the spell at all, not whether the character knows it. Nil where
-- the client has no lookup.
local function spellExists(spellId)
    local ns = _G.C_Spell
    local lookup = (type(ns) == "table" and callable(ns.GetSpellInfo)) and ns.GetSpellInfo
        or (callable(_G.GetSpellInfo) and _G.GetSpellInfo or nil)
    if lookup == nil then return nil end
    local ok, info = pcall(lookup, spellId)
    if not ok then return nil end
    return info ~= nil
end

-- Whether the pending cursor is this spell's own. Never cache it; nil where the client cannot say.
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

-- Asked per spell, because only the client can say whether an id is a salvage recipe. With no
-- spell, only `cast_then_use` can be answered.
function BBB:DestroyMechanic(spellId)
    if salvageApi(spellId) ~= nil then return "craft_target" end
    -- The client does not have the spell, such as milling from before Inscription, however the cast
    -- getters answer.
    if spellId ~= nil and spellExists(spellId) == false then
        return nil, "mechanic_unavailable"
    end
    if pendingCastGetter() ~= nil and currentSpellGetter() ~= nil
        and BBB.Containers.readApi() ~= nil then
        return "cast_then_use"
    end
    return nil, "mechanic_unavailable"
end

local METHOD_SPELLS = { { "disenchant", 13262 }, { "prospect", 31252 }, { "mill", 51005 } }

--- The methods whose spell this client has, or all of them where it has no spell lookup.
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
-- The task list is the same after a /reload, so each task's count is saved per character and a
-- destroyed stack is not offered again. What counts is the larger of the list's `progress.qty` and
-- this record, never their sum. A new revision resets an entry. A cast in flight is saved as the
-- entry's `pending`, because a /reload loses `flight`.
local function progressStore(create)
    return ActionKit.progressStore("destroyProgress", create)
end

-- What a saved cast's target slot holds now: `landed` (one cast fewer), `whole` (unchanged),
-- `moved` (anything else), or nil when unread.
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

-- A bag sort can hide whether the cast landed. `moved` counts here, so the task is not offered
-- twice, but is never reported as a confirmed destroy.
local function castQuantity(pending, reading)
    if reading ~= "landed" and reading ~= "moved" then return 0 end
    return boundedInt(pending.qty, 1, 1000) or 0
end

-- An entry from an older file has no generation. It can prevent a repeat but cannot send receipts.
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

-- A running total keeps the time of its earliest cast. A newer time would report progress made
-- before the player's current permission to sync.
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

-- Prune only against a task list that answered. An expired list or an unreadable clock answers nil,
-- and the same tasks can return before the site has read these receipts.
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

-- Shared by the normal settle and the recovery of a saved cast; both report under the stamps the
-- cast was made with.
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

-- Settles every saved cast from the bags as they read now, except `held` while its stack stands
-- whole: that cast may still land. Answers true while one could not be read.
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

-- Saves the cast just made with the count before it, the task list's figure included, so it settles
-- correctly even after the list drops the task.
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

-- `unknown` where the client has no reader; the first attempt then shows the truth.
-- `BBB:CanDisenchant`, loaded on WoW Forever only, decides Disenchant there.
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

-- ── The money leaves ────────────────────────────────────────────────────────
--
-- An unknown value is shown as unknown, never as zero.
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
-- Never saved: today's click must not confirm yesterday's numbers, and a saved latch would outlive
-- the patch that lifted it.
local selection = nil
local flight = nil
local latched = false

-- The player's finished casts by spell, with a running count and a time, so a guided hand-off can
-- ask whether its spell was cast since it was armed.
local castSeq = 0
local playerCasts = {}

-- The latest destroy cast the player started, and a running count of starts. The client refuses a
-- second cast of the same spell while one runs, and that refusal names another GUID.
local startSeq = 0
local lastStart = nil

local listenFrame = nil
local listening = false

function BBB:DestroyClearLatch()
    latched = false
    return true
end

local function latch(self, reason)
    latched = true
    ActionKit.degrade(self, "destroy", reason)
end

local function standingSpell()
    local prepared = (flight ~= nil and flight.prepared)
        or (selection ~= nil and selection.prepared) or nil
    return type(prepared) == "table" and prepared.spellId or nil
end

-- A private frame, because AceEvent keeps one callback per addon and event: registering there would
-- replace Bags.lua's. The handler only notes what happened and must never cast.
local function onListenEvent(_frame, event, unit, castGuid, spellId)
    if event == SETTLE_EVENT then
        if flight == nil then return end
        -- A bag update reports this cast only once the targeted slot has moved; a bank or mail
        -- withdrawal moves the item's total too. If the bags cannot be read, the update ends the
        -- flight.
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
        -- Another unit's cast, or one with a secret payload, is not the player's.
        if secret(unit) or unit ~= "player" or secret(spellId) then return end
        local spell = tonumber(spellId)
        if spell == nil then return end
        castSeq = castSeq + 1
        -- One record per spell, rewritten in place: every cast in a fight passes through here.
        local cast = playerCasts[spell]
        if cast == nil then
            cast = {}
            playerCasts[spell] = cast
        end
        cast.seq = castSeq
        ActionKit.stampPending(BBB, cast)
        return
    end
    -- A start or stop with a secret payload cannot be matched to a cast, so the settle time covers
    -- it.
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
        -- The stop names a second attempt the client refused while this cast runs.
        local started = lastStart
        if started ~= nil and started.spell == spell and started.seq > (flight.startSeq or 0)
            and started.guid ~= castGuid then
            return
        end
        -- End the flight now rather than at the settle time; the bags say what the cast did.
        flight.reported = true
        return
    end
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
    -- `RegisterEvent` raises on an event this client does not have, so each call gets its own
    -- pcall.
    pcall(listenFrame.RegisterEvent, listenFrame, SETTLE_EVENT)
    for _, event in ipairs(ABORT_EVENTS) do
        pcall(listenFrame.RegisterEvent, listenFrame, event)
    end
    -- Asked for the player alone where the frame can, so no other unit's payload arrives.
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

local function settleDone(self)
    if flight ~= nil and flight.aborted then return true end
    return ActionKit.settleDone(self, flight, BBB.DESTROY_SETTLE_SECONDS)
end

-- One flight at a time: two casts in one observation window could not be told apart.
local function destroyArmable(self)
    if flight ~= nil then return false, "destroy_in_flight" end
    return true
end

function BBB:DestroyPending()
    if flight == nil then return nil end
    return {
        taskUid = flight.taskUid,
        reported = flight.reported and true or false,
        aborted = flight.aborted and true or false,
        timedOut = flight.timedOut and true or false,
    }
end

function BBB:DestroySelectTask(taskUid)
    if type(taskUid) ~= "string" then return false end
    listen()
    selection = { taskUid = taskUid, prepared = nil }
    return true
end

--- Worked out at each call, because a targeting cursor can vanish between two questions.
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
    -- A task's receipt is refused without its revision, and some refusals come before the record is
    -- read.
    if revision == nil and uid ~= nil then
        local record = taskRecord(self, uid)
        revision = record and record.revision or nil
    end
    return ActionKit.blockedReceipt(self, uid, revision,
        BBB.DESTROY_WIRE_REASONS[reason] or "validation_failed")
end

-- ── describe: capability only ───────────────────────────────────────────────

--- Local reads only, so `/bbb verify` and an idle panel may call it at any time.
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
    -- With neither mechanic the family stays available: the player destroys by hand, and each row's
    -- refusal says why there is no button.
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── The eligibility ladder ──────────────────────────────────────────────────
--
-- `prepare` and `commit` both run this, so a click relies on nothing it did not read again.
local function revalidate(self, uid, previous)
    local action, reason = actionFor(self, uid, "destroy")
    if action == nil then return refuse(reason, diffFor(reason)) end
    if locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end

    -- The task list should never carry a loss; one that does is refused.
    local legend = action.srcs
    local margin = moneyLeaf(action.marginCopper, legend)
    if margin.known and margin.copper < 0 then
        return refuse("negative_margin", diffFor("negative_margin", {
            field("value", margin.copper, margin.copper, "money"),
        }))
    end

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

    -- A task destroyed in full stays in the task list until the next sync, so it is refused here.
    local record = taskRecord(self, uid)
    local requested = boundedInt(action.qty, 1, 1000000) or minStack
    local done = destroyedSoFar(self, uid, record)
    if done >= requested then return refuse("plan_stale", diffFor("plan_stale")) end

    -- Read the slot the player was shown, and never search for another: the item may also be
    -- elsewhere in the bags, and destroying that stack is not what they confirmed.
    local source
    if previous and previous.source then
        local live = BBB.Containers.readSlot(api, previous.source.bag, previous.source.slot)
        if live == nil then
            return refuse("item_absent", diffFor("item_absent", {
                field("item", previous.source.key, nil, "item"),
            }))
        end
        -- An unreadable link counts as a difference; never treat it as the base item and cast on
        -- it.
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
                -- The stack may be there with a link the client cannot read, so do not say the item
                -- is missing.
                if unreadable ~= nil then
                    return refuse("variant_mismatch", diffFor("variant_mismatch", {
                        field("item", action.itemKey, nil, "item"),
                    }))
                end
                return refuse("item_absent", diffFor("item_absent", {
                    field("item", action.itemKey, nil, "item"),
                }))
            end
            -- No single stack covers one cast. Where the stacks together do, the refusal offers a
            -- combine, which the player does in the bags.
            local diff = diffFor("min_stack_short", {
                field("qty", minStack, seen.count, "qty"),
            })
            if held < minStack then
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

--- Local reads only. Answers a word from `BBB.ACTION_DRY_RUN_CODES`, never a number, so an idle
--- panel shows no price.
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
    -- The player must cast this spell first; this verdict lets the surface say so instead of
    -- showing a live button.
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

--- The tasks that only the player's own item lock stops: the unlocked stacks do not make one cast,
--- and with the locked ones they would. The Destroy section leaves these out.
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

-- Makes no cast and records nothing; `DestroyCommit` checks everything again inside the click.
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

    -- A destroy whose receipts cannot be kept is not offered. The peek creates nothing, so a
    -- repaint may ask it.
    local capacityOf = self.WorkflowReceiptCapacityPeek
    if not callable(capacityOf) then capacityOf = self.WorkflowReceiptCapacity end
    if callable(capacityOf) then
        local ok, capacity = pcall(capacityOf, self)
        if ok and type(capacity) == "table" and capacity.full == true then
            return refuse("throttled", diffFor("throttled"))
        end
    end

    -- Answer a refusal here, never record it: the surface asks on every paint. `commitRefusal`
    -- records the one a press ran into.
    local resolved, reason, diff = revalidate(self, uid, nil)
    if resolved == nil then return nil, reason, diff end

    local prepared = preparedFrom(self, uid, resolved)
    listen()
    selection = { taskUid = uid, prepared = prepared }
    return prepared
end

-- ── The confirmation copy ───────────────────────────────────────────────────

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

-- With `needsValueConfirmation`, the confirmation names the stack's value and the expected gain
-- before the click.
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

function BBB:DestroyConfirmText(prepared)
    local facts = self:DestroyConfirmFacts(prepared)
    if facts == nil then return nil end
    return BBB.FormatLabel("DESTROY_CONFIRM_VALUE",
        "this stack is worth %s; the expected gain is %s",
        facts.inputValue, facts.margin)
end

function BBB:DestroyProgress(taskUid)
    if type(taskUid) ~= "string" then return nil end
    local record = taskRecord(self, taskUid)
    local requested = 0
    if record and type(record.progress) == "table" then
        requested = math.max(0, math.floor(tonumber(record.progress.requestedQty) or 0))
    end
    return { qty = destroyedSoFar(self, taskUid, record), requestedQty = requested }
end

function BBB:DestroyProgressText(taskUid)
    local progress = self:DestroyProgress(taskUid)
    if progress == nil then return nil end
    return BBB.FormatLabel("DESTROY_PROGRESS", "%d of %d destroyed",
        progress.qty, progress.requestedQty)
end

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

local refusalVerdict = ActionKit.refusalVerdict

-- Keep the name `commit`: the movement guard test accepts a container use only directly inside a
-- function called that.
local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    if not ActionKit.sameGeneration(self, prepared) then
        return commitRefusal(self, nil, "plan_stale")
    end
    -- Checked again at the click: a switch can go off after the arm.
    local row = self:DestroyDescribe()
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat("closed") then return commitRefusal(self, prepared, "in_combat") end
    local armable, armReason = destroyArmable(self)
    if not armable then return commitRefusal(self, prepared, armReason) end

    -- Do this before the checks below: settling an earlier cast can use the last receipt slot or
    -- finish the task.
    resolveKeptCasts(self)

    -- Asked again inside the click, since the queue can fill after the arm: a destroy whose
    -- receipts are dropped is an item gone with no record.
    if callable(self.WorkflowReceiptCapacity) then
        local okCapacity, capacity = pcall(self.WorkflowReceiptCapacity, self)
        if okCapacity and type(capacity) == "table" and capacity.full == true then
            return commitRefusal(self, prepared, "throttled")
        end
    end

    -- An abort clears the selection, and a click after it confirms a screen that is gone.
    if selection == nil or selection.taskUid ~= prepared.taskUid then
        return commitRefusal(self, prepared, "revalidation_diff")
    end

    local resolved, reason, diff = revalidate(self, prepared.taskUid, prepared)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end
    if resolved.mechanic ~= prepared.mechanic then
        return commitRefusal(self, prepared, "revalidation_diff")
    end
    -- Measure from the stack as the click read it: a merge since the arm would look like the cast's
    -- own movement.
    if type(prepared.source) == "table" then prepared.source.count = resolved.source.count end
    if type(prepared.before) == "table" then
        prepared.before.carried = carriedCount(resolved.api, resolved.containers,
            resolved.source.itemId)
    end

    -- Hold both calls in plain locals, never in a closure: the movement guard test rejects a
    -- container use inside an anonymous function, the shape of a deferred call.
    local bag, slot = resolved.source.bag, resolved.source.slot
    if BBB.Containers.playerHeld(bag, slot) then
        return commitRefusal(self, prepared, "player_locked", diffFor("player_locked"))
    end
    local craftCall, useCall, target, call

    if resolved.mechanic == "craft_target" then
        local craft = salvageApi(resolved.spellId)
        if craft == nil then return commitRefusal(self, prepared, "mechanic_unavailable") end
        -- `CreateFromBagAndSlot` is static but defined with a colon. Without the table as `self`,
        -- the arguments shift and the salvage targets the wrong slot.
        local okTarget, handle = guarded(craft.location.CreateFromBagAndSlot, craft.location,
            bag, slot)
        if not okTarget or handle == nil then
            return commitRefusal(self, prepared, "mechanic_unavailable")
        end
        target, craftCall, call = handle, craft.call, "C_TradeSkillUI.CraftSalvage"
    else
        -- Read right before the call, never cached. With no cursor pending, the use below equips
        -- and soulbinds an equippable green; with another spell's cursor, it lands that spell on
        -- the slot.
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
    -- Read before the call: the client may announce this cast's start inside it or a frame later.
    local startsBefore = startSeq

    local called
    if craftCall ~= nil then
        -- CraftSalvage(recipeSpellID, numCasts, itemTarget): the count is casts, never the task's
        -- quantity.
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
    -- The call raised without a protection refusal, so nothing was destroyed. The family does not
    -- latch, and the next press may try again.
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

    -- `attempted` tells `DestroyObserve` to measure this click's cast, not the player's own.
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

-- Call this from a real `OnClick` only, never from a timer, an event or OnUpdate.
function BBB:DestroyCommit(prepared)
    return commit(self, prepared)
end

-- ── The click that reaches it ───────────────────────────────────────────────

--- Bound to the commit directly, not through `BBB:CommitAction`: `destroy` starts as a
--- `player-executes` family, whose arm the registry refuses. The client ignores what an OnClick
--- returns, so `context.onResult` receives the answer.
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
-- The player destroys in the game's own UI, and a bank move shrinks the bags too. The evidence is
-- therefore a recent cast of the task's spell since the hand-off was armed and a drop of exactly
-- one cast's count. Anything else is `unknown`.

-- Without a clock there is no window, so the reading counts nothing.
local function handoffLapsed(self, handoff)
    local now = serverNow(self)
    if now == nil or type(handoff.at) ~= "number" then return true end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.DESTROY_GUIDED_SECONDS, 600)))
    return now - handoff.at > ceiling
end

-- The cast must also be recent: milling another stack some time before these were banked is not
-- this task's destroy.
local function castSince(self, spellId, handoff)
    local cast = spellId ~= nil and playerCasts[spellId] or nil
    if type(cast) ~= "table" or cast.seq <= (handoff.castSeq or 0) then return false end
    local now = serverNow(self)
    if now == nil or cast.capturedAt == nil then return false end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.DESTROY_SETTLE_SECONDS, 10)))
    return now - cast.capturedAt <= ceiling
end

--- Called on every paint. A standing reading is renewed while the bags are unmoved, left for
--- `DestroyObserve` once they move, and replaced when it has lapsed.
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
    -- The player's next cast can change a saved cast's slot, so read it now, but write nothing
    -- until a cast lands.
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

-- Answers a word from `BBB.DESTROY_OUTCOMES` and the counts behind it. `discard` marks a guided
-- reading that cannot be this task's destroy, so the surface takes a fresh one.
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
    -- Measured at the targeted stack, because a bank or mail withdrawal during the cast moves the
    -- item's total too.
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
        -- A client that never reported has told us nothing, which is not a failure.
        if flight ~= nil and flight.timedOut then return "unknown", detail end
        return "failed", detail
    end
    return "unknown", detail
end

-- The surface calls this after the settle, never a timer.
function BBB:DestroySettleOutcome(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local outcome, detail = self:DestroyObserve(prepared)
    -- No call of ours was made for a guided record, so a destroy not yet seen may still come.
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

--- A /reload fires PLAYER_LOGOUT too. A cast in flight whose stack still stands whole stays saved,
--- since it may yet land.
function BBB:OnDestroyLogout()
    local prepared = flight ~= nil and flight.prepared or nil
    resolveKeptCasts(self, type(prepared) == "table" and prepared.pendingCast or nil)
end

-- A /reload keeps the bags readable. At a login, wait for the first readable bag update and settle
-- only the casts saved before it, since a click may start a new one first.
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
-- Functions, because `Locales\enUS.lua` loads after this file. Keep each literal key beside its
-- fallback: the locale test scans for that shape.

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
    -- Shown where no combine can fill one go, or the armed stack shrank, so it asks for no step.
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

--- Nil for a word outside the list, so a raw token never reaches the player.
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

-- The name comes from the task list file, so its escapes are stripped. 192 bytes is that list's own
-- limit for it.
local SPELL_NAME_BYTES = 192
local function spellText(name)
    return BBB.SafeEcho(name, SPELL_NAME_BYTES)
end

--- Names the spell and the item so the player can do it by hand, never the bag's index, which is
--- the game's own number.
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

--- The cast is the player's own press; this addon never makes it.
function BBB:DestroyCastFirstText(prepared)
    local name = type(prepared) == "table" and prepared.spellName or prepared
    return BBB.FormatLabel("DESTROY_CAST_FIRST", "cast %s first", spellText(name))
end

-- ── The registry entry ──────────────────────────────────────────────────────
--
-- Registered on the first question, not at load: `RegisterActionAdapter` accepts one registration
-- per family, so a claim at load would refuse every later one.
local registered = {}

function BBB:DestroyEnsureAdapter()
    return ActionKit.ensureFamily(self, "destroy", function()
        return {
            family = "destroy",
            -- The logistics surface's switch turns this family off too: a surface that is off must
            -- not leave a live commit.
            enabled = function() return BBB.LOGISTICS_ENABLED ~= false end,
            describe = function() return BBB:DestroyDescribe() end,
            dryRun = function(task) return BBB:DestroyDryRun(task) end,
            prepare = function(request) return BBB:DestroyPrepare(request) end,
            -- Nothing to configure: these are ordinary calls from our own OnClick, with no secure
            -- frame.
            arm = function() return true end,
            commit = function(prepared) return BBB:DestroyCommit(prepared) end,
            observe = function(prepared) return BBB:DestroyObserve(prepared) end,
        }
    end, registered)
end
