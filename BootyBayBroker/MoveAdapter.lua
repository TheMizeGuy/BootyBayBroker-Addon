-- MoveAdapter.lua — the warehouse family's write half: one player-confirmed
-- container move, the six revalidation inputs that precede it, and the settle wait
-- that stands between one confirmation and the next.
--
-- WHAT THIS FILE IS. `Logistics.lua` reads the plan's `move` tasks and renders
-- them; this file is what turns ONE of those rows into ONE client call, and it is
-- the only place in the warehouse family that touches a container write. It
-- registers the `move` entry of `Actions.lua`'s adapter registry and answers the
-- eight fields that contract declares. It builds no frame a player sees, owns no
-- section, and renders nothing: the surface asks, this answers.
--
-- ── ONE CONFIRMATION, ONE MOVE, AND THE WAIT BETWEEN THEM ───────────────────
--
-- A move is a SERVER ROUND TRIP. The client locks the stack, asks the server, and
-- reports back on `ITEM_LOCK_CHANGED` / `BAG_UPDATE` / `BAG_UPDATE_DELAYED`; the
-- container tuple carries a lock cell precisely because a slot whose move is in
-- flight reads locked until the server answers. So inside one `OnClick` frame no
-- bag update can arrive, and a second move issued in that frame would revalidate
-- against PRE-MOVE state: the destination's free-slot count is stale by
-- construction and the pending lock transitions are unobserved. Two moves
-- computing the same free slot means the second drop SWAPS — a foreign item on the
-- cursor, a half-applied batch, and a bag-diff receipt wrong in both directions.
--
-- Conductor ruling B.9 and spec 07 §9.6 therefore ship ONE confirmation per move
-- with an explicit settle wait, and this file is where the wait lives:
-- `BBB:MoveArmable()` answers false from the moment the calls are issued until the
-- client has reported the batch. The events that clear it are OBSERVATIONS. They
-- clear a flag and nothing else — no handler here calls `commit`, schedules one,
-- or advances a queue, which is what makes "no timer invokes the next action"
-- (docs/workflow-plans-design.md §1.2 rule 2) a property of the code's shape.
--
-- ── THE SIX REVALIDATION INPUTS, RE-READ INSIDE THE CLICK ───────────────────
--
-- `MovePrepare` reads them once so a surface can render the row; `MoveCommit`
-- re-reads all six and compares against the prepared fingerprint before it calls
-- anything. A difference STOPS and returns the diff; it never falls through to a
-- neighbouring slot, never retries, and never performs a partial move.
--
--   1  the anchor slot's parsed key         variant_mismatch / item_absent
--   2  count − reservedQty >= qty           qty_short
--   3  the anchor slot is not locked        slot_locked
--   4  the destination has a free slot      destination_full
--   5  the plan still answers this task     plan_stale
--   6  the warband bank still accepts it    destination_rejects_item
--
-- `reservedQty` is the FLOOR the source must retain and never a discount on the
-- move: the compiler emits `qty` already net of reservations, so the guard is
-- `count − reservedQty >= qty` and the amount moved is exactly `qty`. Reading it
-- the other way makes the guard EASIER to pass the more stock is reserved, and
-- moves the reserved crafting materials away — the exact outcome the field exists
-- to prevent.
--
-- ── WHY A LOOP IS REFUSED WHOLE ─────────────────────────────────────────────
--
-- The server guarantees disjoint source and sink sets, but the `WORKFLOW_PLAN`
-- chunk lives in a file a local process can rewrite (workflow-plans-design §3.2).
-- A move set carrying both `A -> B` and `B -> A` for one item key is a set no
-- solver produced, so every move in that plan is refused BEFORE anything is
-- performed rather than one row at a time — a plan that disagrees with itself is
-- not a plan with one bad row in it.
--
-- ── WHAT THIS FILE DELIBERATELY DOES NOT DO ─────────────────────────────────
--
-- No bulk deposit. The client's own account-bank sweep deposits everything
-- eligible rather than the plan's selection, so it is unscopeable and this file
-- never names it. No merchant pickup, no sell call, no destroy call: those belong
-- to three sibling adapters and a source guard keeps each family's calls in its
-- own file. The guild bank is manual-only on every flavor — its READ is itself
-- unverified, and an adapter gated on a cell that must clear before the display is
-- trustworthy would hold the display hostage to a write experiment.
--
-- CLIENT SURFACE: the container read pair, the container pickup and split, the
-- cursor pair, the account-bank namespace, `ItemLocation` and `InCombatLockdown` —
-- every one feature-detected at CALL time and every call `pcall`ed, because this
-- file runs from a click handler the client does not wrap. The bank container map
-- is `Containers.lua`'s and is never re-derived here. Nothing here branches on the
-- flavor: an endpoint this client cannot resolve is refused by callability.

local ADDON_NAME, BBB = ...

local label = BBB.LocaleLabel

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Each is `X or default` so a test can pin it and so a build that loads this file
-- twice keeps the first value (Constants.lua's stored-number rule).

-- How long a settle wait may stand before the adapter stops waiting for a client
-- that never reported. Long enough for a slow realm, short enough that a player
-- whose client went quiet is not left holding a dead button for a minute.
BBB.MOVE_SETTLE_SECONDS = BBB.MOVE_SETTLE_SECONDS or 10

-- How many container slots one endpoint walk may read. Six bank tabs of 98 plus
-- five bags is well inside it; the ceiling exists so a poisoned slot-count global
-- is a refused walk rather than a frozen client, which is the hazard
-- `Containers.lua`'s own bounds block already states.
BBB.MOVE_MAX_SLOTS_SCANNED = BBB.MOVE_MAX_SLOTS_SCANNED or 4096

-- How many move edges the loop check reads before it stops looking. The plan's own
-- ceiling is 200 action tasks and 2,000 solver moves, so this is the larger of the
-- two rather than a number of its own.
BBB.MOVE_MAX_EDGES = BBB.MOVE_MAX_EDGES or 2200

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Published as ARRAYS because the surfaces iterate them, which is the rule every
-- other vocabulary in this program follows: a membership table alone gives a
-- readout nothing to walk. Every member is also a member of the wire's own
-- `task_blocked` set, and `test_move_adapter.lua` asserts that in one direction —
-- a word this file could answer but no receipt could carry renders as nothing.

local REFUSALS = {
    -- The plan side: the choke refused the task, or the plan disagrees with itself.
    "plan_stale", "schema_unsupported", "validation_failed", "plan_inconsistent",
    "wrong_realm", "wrong_character",
    -- The family side.
    "adapter_disabled", "adapter_unsupported", "in_combat", "locally_ignored",
    -- The six revalidation inputs.
    "variant_mismatch", "item_absent", "qty_short", "slot_locked",
    "destination_full", "destination_rejects_item",
    -- The endpoints this client cannot perform at all.
    "destination_unsupported", "house_closed",
    -- The call itself. `cursor_busy` is the cursor the PLAYER was holding before
    -- anything was picked up (nothing is put back); `cursor_stuck` is what our own
    -- pickup left there, which the commit does put back.
    "action_forbidden", "action_blocked", "client_refused", "cursor_busy",
    "cursor_stuck", "revalidation_diff",
}
BBB.MOVE_REFUSALS = REFUSALS

-- The wire word a refusal is REPORTED as, where it is not the refusal word itself.
-- Every other member of `REFUSALS` is its own member of the wire's `task_blocked`
-- set; `cursor_busy` has no wire word of its own, and an occupied cursor is exactly
-- what the wire's `cursor_stuck` records, so the site hears that while the player
-- reads a sentence that is true about their own cursor.
BBB.MOVE_WIRE_REASONS = { cursor_busy = "cursor_stuck" }

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end

-- What the observation window can conclude. `unknown` is FIRST CLASS: a client
-- that neither reported the batch nor refused the call has told us nothing, and
-- collapsing that into `failed` would mint a false negative on the one lane where
-- the stack may well have arrived.
BBB.MOVE_OUTCOMES = { "confirmed", "failed", "unknown" }

-- The four locations this adapter can actually address. `guild_bank` is absent by
-- design and is not an omission: it reaches the wire only with `guidedManual` set,
-- and this file refuses it with its own word so the surface can say why.
BBB.MOVE_PERFORMABLE_ENDPOINTS = { "bags", "bank", "reagent_bank", "warband_bank" }

local PERFORMABLE = {}
for _, name in ipairs(BBB.MOVE_PERFORMABLE_ENDPOINTS) do PERFORMABLE[name] = true end

-- The plan-choke word to ours. The choke answers in the wire's `task_blocked`
-- vocabulary and this is where the two meet: a reason naming a fact this surface
-- has a sentence for keeps its meaning, and everything else becomes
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

-- Our refusal to spec 01's closed diff vocabulary, which is what the diff panel
-- renders. Two consumers, two vocabularies, one table — and a code with no diff
-- meaning maps to nothing rather than to a near miss, because a panel that said
-- "that listing is no longer there" about a locked bag slot is worse than one that
-- says only what the row's own sentence already said.
local DIFF_OF_REFUSAL = {
    variant_mismatch = "item_changed",
    item_absent = "item_changed",
    qty_short = "qty_changed",
    slot_locked = "revalidation_raised",
    destination_full = "revalidation_raised",
    destination_rejects_item = "revalidation_raised",
    destination_unsupported = "revalidation_raised",
    plan_stale = "plan_stale",
    wrong_realm = "realm_changed",
    wrong_character = "realm_changed",
    plan_inconsistent = "revalidation_raised",
    cursor_busy = "revalidation_raised",
    cursor_stuck = "revalidation_raised",
    client_refused = "revalidation_raised",
    action_forbidden = "revalidation_raised",
    action_blocked = "revalidation_raised",
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- A protected read. Returns ok plus the value and never a raise: every path here
-- is reached from a click handler the client does not wrap, so an unguarded raise
-- would reach Blizzard's own frame dispatch.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return false, nil end
    return true, a, b, c
end

local function refuse(reason, detail)
    -- Unreachable today: every call site passes a literal from the set. It exists
    -- for the edit that adds a refusal and forgets the vocabulary, because a token
    -- no surface can map renders as nothing — the player is told the click did not
    -- happen without being told why.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

-- The diff a stopped confirmation carries, in spec 01's closed shape. `fields` is
-- what the panel lists; a refusal with no field-level story still names its reason.
local function diffFor(reason, fields)
    return { reason = DIFF_OF_REFUSAL[reason] or "revalidation_raised", fields = fields or {} }
end

local function field(key, was, now, kind)
    return { key = key, was = was, now = now, kind = kind or "text" }
end

-- Whether attribute configuration and a protected call are legal right now. An
-- ABSENT predicate reads as IN COMBAT, which is the fail-closed half: guessing
-- "out of combat" would run a call the client refuses, mid-fight, with nothing to
-- say so. `Actions.lua` reads the same absence the same way.
local function inCombat()
    local f = _G.InCombatLockdown
    if not callable(f) then return true end
    local ok, value = pcall(f)
    if not ok then return true end
    return value and true or false
end

-- The clock, or nil. A settle wait with no clock has no expiry, and this file
-- treats a clockless client as one whose wait never times out rather than one
-- whose wait is already over — the direction that cannot re-arm a button early.
local function serverNow(self)
    if not callable(self.ServerNow) then return nil end
    local ok, value = pcall(self.ServerNow, self)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- ── The container surface, selected by callability ──────────────────────────
--
-- Two generations, one shape. The pre-10.0 client publishes positional globals and
-- the modern one a namespace, and NOTHING here branches on the flavor: a client
-- that publishes neither has no move family at all, which is what `describe`
-- reports.
--
-- THE READ PAIR ONLY. The two calls that MOVE a stack are resolved inside `commit`
-- and are named nowhere else in this file, which is the shipped movement guard's
-- own rule (`test_action_adapter_contract.lua`: a movement symbol may appear only
-- inside a function named `commit`, in a file that registers a click). That is not
-- a lint being satisfied — it is the reason an idle panel, a dry run and a
-- revalidation cannot reach a container write even by mistake. The consequence is
-- stated rather than hidden: an absent WRITE pair is reported by the first
-- player-confirmed attempt, visibly and with a receipt, exactly as the arming
-- ruling says an [H] write semantic must be.
local function containerApi()
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.GetContainerNumSlots)
        and callable(ns.GetContainerItemInfo) then
        return { slots = ns.GetContainerNumSlots, info = ns.GetContainerItemInfo,
                 struct = true, modern = true }
    end
    if callable(_G.GetContainerNumSlots) and callable(_G.GetContainerItemInfo) then
        return { slots = _G.GetContainerNumSlots, info = _G.GetContainerItemInfo,
                 struct = false, modern = false }
    end
    return nil
end

local function slotCount(api, bag)
    local ok, n = guarded(api.slots, bag)
    if not ok then return 0 end
    n = tonumber(n)
    if not n or n ~= n or n < 0 or n > BBB.MOVE_MAX_SLOTS_SCANNED then return 0 end
    return math.floor(n)
end

-- One slot, normalized across the two generations. `nil` for an empty slot, which
-- is the client's own answer and the only way a free destination is recognised.
--
-- The variant key is `Containers.lua`'s parser and nothing else: the two shipped
-- inventory readers are variant-BLIND because they count stacks, and a base id is
-- the right key for counting — but anything that MOVES a specific stack needs the
-- variant, and there a guessed one is not a smaller answer, it is a wrong one.
local function readSlot(api, bag, slot)
    local count, locked, link
    if api.struct then
        local ok, info = pcall(api.info, bag, slot)
        if not ok or type(info) ~= "table" then return nil end
        count, locked, link = info.stackCount, info.isLocked, info.hyperlink
    else
        -- The pre-10.0 tuple: texture, itemCount, locked, quality, readable,
        -- lootable, itemLink, ... Position 3 is the lock cell and position 7 the
        -- link, and a Classic adapter reads them positionally or not at all.
        local ok, texture, itemCount, isLocked, _, _, _, hyperlink =
            pcall(api.info, bag, slot)
        if not ok or texture == nil then return nil end
        count, locked, link = itemCount, isLocked, hyperlink
    end
    local id, variant, representable = BBB.Containers.ParseItemLink(link)
    local key = nil
    if id ~= nil and representable then
        key = variant and ("i:" .. id .. ":" .. variant) or ("i:" .. id)
    end
    return {
        bag = bag,
        slot = slot,
        count = math.max(0, math.floor(tonumber(count) or 0)),
        locked = locked and true or false,
        key = key,
        readable = id ~= nil and representable,
    }
end

-- ── The endpoints, resolved to containers by callability ────────────────────
--
-- The BANK map is `Containers.lua`'s single copy and is never re-derived here: it
-- carries the one flavor fact this addon's container code is permitted (shared
-- client binaries export `Enum.BagIndex` members a flavor does not have), and a
-- second copy would be a second chance to scan the wrong containers.
--
-- The other three lists are derived HERE rather than borrowed from `Locations.lua`
-- for a coverage reason rather than a design one: that file is absent from the
-- Wrath manifest (it is an uploading collector and that client has no ingest
-- endpoint) while this adapter loads on all five, so a capture on its locals would
-- be nil on Wrath alone, the flavor with no client anyone here can run to notice.
-- Every bound below is `Containers.lua`'s, so the two cannot disagree about how
-- wide a walk may be.

-- The reagent bank sits BELOW `Containers.containerIndex`'s floor, which is the
-- main bank at -1 precisely because the keyring (-2) and the reagent bank (-3)
-- must be refused by every other walk in this addon. This is one of the two walks
-- whose subject is that container, so it states its own floor against the shared
-- ceiling rather than widening it.
local REAGENT_BANK_FLOOR = -3

local function boundedIndex(value, floor)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < floor or n > BBB.Containers.MAX_CONTAINER_INDEX then return nil end
    return n
end

local function carriedContainers()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, count do bags[#bags + 1] = i end
    if containers.hasReagentBag() then
        -- The namespace's type as well as the value's: containerIndex validates what
        -- the enum published, never the namespace it was read from.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and containers.containerIndex(bagIndex.ReagentBag) or nil
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

-- The account-wide bank's tabs, or nil where this client has none. Derived by
-- callability through the namespace's own published list, exactly as the location
-- capture derives it: a client with no `C_Bank`, no `Account` bank type, or an
-- empty purchased-tab list simply has no warband destination.
local function warbandContainers()
    local bank = _G.C_Bank
    if type(bank) ~= "table" or not callable(bank.FetchPurchasedBankTabIDs) then
        return nil
    end
    -- The namespace's type at both depths, like the `_G.C_Bank` read two lines up.
    local bankEnum = _G.Enum
    local bankTypes = type(bankEnum) == "table" and bankEnum.BankType or nil
    local bankType = type(bankTypes) == "table" and bankTypes.Account or nil
    if boundedIndex(bankType, 0) == nil then return nil end
    local ok, tabs = guarded(bank.FetchPurchasedBankTabIDs, bankType)
    if not ok or type(tabs) ~= "table" then return nil end
    local out = {}
    for _, id in ipairs(tabs) do
        local index = BBB.Containers.containerIndex(id)
        if index then out[#out + 1] = index end
    end
    if #out == 0 then return nil end
    return out
end

-- The containers an endpoint names on THIS client, or nil plus the refusal.
--
-- Two different refusals, deliberately: `destination_unsupported` says this client
-- has no such place at all (a compile or routing defect the player can neither fix
-- nor retry), and `house_closed` says the place exists and its window is shut.
-- Collapsing them would tell a Classic player to open a bank they do not have.
--
-- `name` is one of the wire's move endpoints; the answer is that endpoint's
-- containers, or one of those two refusal words instead of them.
function BBB:MoveEndpoint(name)
    if not PERFORMABLE[name] then return nil, "destination_unsupported" end
    local api = containerApi()
    if api == nil then return nil, "adapter_unsupported" end

    local containers
    if name == "bags" then
        containers = carriedContainers()
    elseif name == "bank" then
        containers = BBB.Containers.bankContainersToScan()
        if #containers == 0 then return nil, "destination_unsupported" end
    elseif name == "reagent_bank" then
        local published = boundedIndex(_G.REAGENTBANK_CONTAINER, REAGENT_BANK_FLOOR)
        if published == nil then return nil, "destination_unsupported" end
        containers = { published }
    else
        containers = warbandContainers()
        if containers == nil then return nil, "destination_unsupported" end
    end

    -- Readability is the session, read through the client's own answer rather than
    -- through a belief of ours: a bank container reports zero slots until the
    -- player opens the bank, which is the same signal the location sweep uses.
    local readable = {}
    for _, bag in ipairs(containers) do
        if slotCount(api, bag) > 0 then readable[#readable + 1] = bag end
    end
    if #readable == 0 then return nil, "house_closed" end
    return readable
end

-- ── Reading the source and the destination ──────────────────────────────────

-- The best source slot for `key` in `containers`: the largest matching stack that
-- can satisfy the move on its own. ONE confirmation is ONE call on ONE slot, so a
-- task whose quantity no single stack carries is short rather than split across
-- two — and the refusal says so instead of moving half of it.
local function anchorSlot(api, containers, key, qty, reserved)
    local best, seen = nil, nil
    for _, bag in ipairs(containers) do
        local slots = slotCount(api, bag)
        for slot = 1, slots do
            local record = readSlot(api, bag, slot)
            if record and record.key == key then
                if seen == nil or record.count > seen.count then seen = record end
                if record.count - reserved >= qty
                    and (best == nil or record.count > best.count) then
                    best = record
                end
            end
        end
    end
    return best, seen
end

-- The stack ceiling for a merge, or nil where this client will not say. The
-- container reads publish no per-slot ceiling on either generation, so the answer
-- comes from the item data or not at all — and "not at all" means only a FREE slot
-- is a destination. That is the fail-closed direction: a merge that overflowed
-- would leave the remainder on the cursor, which is the `cursor_stuck` failure
-- this adapter exists to avoid rather than to report.
local function stackCeiling(link)
    if type(link) ~= "string" then return nil end
    -- The namespace's TYPE before its first index, like containerApi above: a truthy
    -- non-table in `_G.C_Item` raises on the index rather than falling through.
    local ns = _G.C_Item
    local getter = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if not callable(getter) then return nil end
    local ok, _, _, _, _, _, _, _, stack = pcall(getter, link)
    if not ok then return nil end
    local n = tonumber(stack)
    if not n or n ~= n or n < 1 then return nil end
    return math.floor(n)
end

-- The link a slot answers with, for the one read that needs the item's own data
-- rather than its key. Kept beside `readSlot` rather than folded into it: every
-- other caller wants the parsed key, and carrying the raw string on 4,000 slot
-- records to serve one merge check would be an allocation per slot per walk.
local function slotLink(api, bag, slot)
    if api.struct then
        local ok, info = pcall(api.info, bag, slot)
        if not ok or type(info) ~= "table" then return nil end
        return info.hyperlink
    end
    local ok, texture, _, _, _, _, _, hyperlink = pcall(api.info, bag, slot)
    if not ok or texture == nil then return nil end
    return hyperlink
end

-- A free slot, or a stack of the same key with room for the whole quantity. A free
-- slot always wins, and with `requireFree` it is the ONLY answer: a split cannot
-- swap, because the client has nowhere to put the occupant while the rest of the
-- source stack is still in the source slot — so a split onto an occupied slot
-- leaves the remainder on the cursor, which is the one outcome this file must never
-- produce.
--
-- A MERGE answer carries its occupant's `key` and `count`, because the merge branch
-- chose a STACK and not a coordinate: `free = false` alone is a fingerprint the
-- click cannot re-check, and a destination re-checked only for emptiness and its
-- lock is one that drops on whatever now sits in those coordinates.
local function destinationSlot(api, containers, key, qty, exclude, requireFree)
    local merge
    for _, bag in ipairs(containers) do
        local slots = slotCount(api, bag)
        for slot = 1, slots do
            local skip = exclude and exclude.bag == bag and exclude.slot == slot
            if not skip then
                local record = readSlot(api, bag, slot)
                if record == nil then
                    return { bag = bag, slot = slot, free = true }
                elseif not requireFree and merge == nil and record.key == key
                    and not record.locked then
                    local ceiling = stackCeiling(slotLink(api, bag, slot))
                    if ceiling and record.count + qty <= ceiling then
                        merge = { bag = bag, slot = slot, free = false,
                                  key = record.key, count = record.count }
                    end
                end
            end
        end
    end
    return merge
end

-- How much of `key` an endpoint holds. The bag-diff verification's two readings,
-- and the only arithmetic this file does over the player's stock.
local function endpointCount(api, containers, key)
    local total = 0
    for _, bag in ipairs(containers) do
        local slots = slotCount(api, bag)
        for slot = 1, slots do
            local record = readSlot(api, bag, slot)
            if record and record.key == key then total = total + record.count end
        end
    end
    return total
end

-- ── The plan side ───────────────────────────────────────────────────────────

local function planState(self)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    if state.status ~= "active" then return nil end
    return state
end

-- The task's validated `action` block, through the plan choke and nowhere else.
-- `BBB:WorkflowActionTask` is the only reachable route to one, and the block it
-- answers is a fresh per-call copy that has already passed every eligibility gate.
local function actionFor(self, taskUid)
    if not callable(self.WorkflowActionTask) then return nil, "adapter_unsupported" end
    local ok, action, reason, family = pcall(self.WorkflowActionTask, self, taskUid)
    if not ok then return nil, "client_refused" end
    if action == nil then
        return nil, CHOKE_REFUSALS[reason] or "adapter_unsupported"
    end
    if family ~= "move" then return nil, "validation_failed" end
    return action
end

-- The player's own "skip always" list, read through a feature-detected accessor so
-- the story that lands `/bbb logistics ignored` changes nothing here.
local function locallyIgnored(self, action)
    if not callable(self.LogisticsIgnored) then return false end
    local ok, ignored = pcall(self.LogisticsIgnored, self, action.itemKey)
    return ok and ignored == true
end

-- ── The loop refusal, computed once per plan ────────────────────────────────
--
-- Memoized on the plan SEQUENCE rather than cached outright: a new plan is a new
-- question, and a verdict carried across a sync would answer about a move set this
-- client no longer holds.
local loopVerdict = { sequence = nil, ok = true }

local function edgeKey(itemKey, from, to)
    return itemKey .. "|" .. from .. ">" .. to
end

-- Every move edge this plan carries, from BOTH sources: the action tasks the choke
-- will hand out, and the solver's own `moves[]` inside the plan's `logistics`
-- block. The second is read through `Logistics.lua`'s validated reader rather than
-- through the bridge, because per-entry validation of that block is that file's and
-- a second reader would be a second answer about which entries are admissible.
local function collectEdges(self, state)
    local edges, count = {}, 0
    local budget = math.max(1, math.floor(BBB.StoredBound(BBB.MOVE_MAX_EDGES, 2200)))

    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            for i = 1, #tasks do
                if count >= budget then break end
                local task = tasks[i]
                if type(task) == "table" and task.kind == "move"
                    and type(task.taskUid) == "string" then
                    local action = actionFor(self, task.taskUid)
                    if action then
                        count = count + 1
                        edges[edgeKey(action.itemKey, action.from, action.to)] = true
                    end
                end
            end
        end
    end

    if callable(self.LogisticsPlanSections) then
        local ok, sections = pcall(self.LogisticsPlanSections, self)
        if ok and type(sections) == "table" then
            for i = 1, #sections do
                local moves = type(sections[i]) == "table" and sections[i].moves or nil
                if type(moves) == "table" then
                    for j = 1, #moves do
                        if count >= budget then break end
                        local move = moves[j]
                        if type(move) == "table" then
                            count = count + 1
                            edges[edgeKey(move.itemKey, move.from, move.to)] = true
                        end
                    end
                end
            end
        end
    end
    return edges
end

-- Whether this plan's move set is self-consistent. False for a plan carrying both
-- `A -> B` and `B -> A` for one item key, which is the client-side loop refusal:
-- the whole set is refused before anything is performed. Answers whether the set
-- is consistent, and where it is not the reason word `plan_inconsistent`.
function BBB:MovePlanVerdict()
    -- The edge walk reads every move task through the plan choke, and the choke's
    -- adapter gate answers `not_loaded` until this family has taken its registry
    -- slot — so a verdict asked before anything else would see an empty move set
    -- and answer "consistent" about a plan it never read.
    self:MoveEnsureAdapter()
    local state = planState(self)
    if state == nil then return false, "plan_stale" end
    if loopVerdict.sequence == state.planSequence then
        return loopVerdict.ok, loopVerdict.ok and nil or "plan_inconsistent"
    end
    local edges = collectEdges(self, state)
    local ok = true
    for key in pairs(edges) do
        local itemKey, from, to = key:match("^(.-)|(.-)>(.*)$")
        if itemKey and edges[edgeKey(itemKey, to, from)] then ok = false end
    end
    loopVerdict.sequence, loopVerdict.ok = state.planSequence, ok
    return ok, ok and nil or "plan_inconsistent"
end

-- ── The settle wait ─────────────────────────────────────────────────────────
--
-- ARMED ONLY WHILE A MOVE IS IN FLIGHT, on a PRIVATE UNNAMED frame. `Bags.lua` and
-- the location sweep already consume `BAG_UPDATE_DELAYED` through the shared
-- fan-out, and AceEvent binds ONE callback per (addon, event) — so a fan-out
-- registration here would silently replace whichever module registered first, and
-- the failure would be another lane going quiet rather than anything visible on
-- this one.
--
-- THE HANDLER CLEARS A FLAG AND DOES NOTHING ELSE. It performs no call, arms
-- nothing, and never reaches `MoveCommit`: the whole reason this wait exists is
-- that the NEXT move is the player's decision, and an event that advanced a queue
-- would be exactly the timer-driven action the confirmation doctrine forbids.
local settle = nil
local settleFrame = nil
local settleArmed = false

local function disarmSettle()
    if settleFrame and settleArmed and callable(settleFrame.UnregisterEvent) then
        pcall(settleFrame.UnregisterEvent, settleFrame, "ITEM_LOCK_CHANGED")
        pcall(settleFrame.UnregisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    end
    settleArmed = false
end

-- Has every slot the move addressed stopped reporting locked? The batch's own
-- end-of-sweep event answers the same question more cheaply, and either is enough:
-- the client fires the lock transitions first and the delayed sweep last, so a
-- re-read after either is a re-read of a world the server has answered for.
local function locksCleared()
    if settle == nil then return false end
    local api = containerApi()
    if api == nil then return true end
    for _, cell in ipairs(settle.slots) do
        local record = readSlot(api, cell.bag, cell.slot)
        if record and record.locked then return false end
    end
    return true
end

local function armSettle(self, prepared, slots)
    settle = {
        taskUid = prepared.taskUid,
        at = serverNow(self),
        slots = slots,
        prepared = prepared,
    }
    if settleFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event)
            if settle == nil then return end
            if event == "BAG_UPDATE_DELAYED" then
                settle.reported = true
            elseif event == "ITEM_LOCK_CHANGED" then
                if locksCleared() then settle.reported = true end
            end
        end)
        settleFrame = frame
    end
    if settleArmed then return end
    -- One `pcall` per registration: `RegisterEvent` raises on an event the client
    -- does not publish, and a client with no lock event still settles through the
    -- timeout below rather than holding the button forever.
    pcall(settleFrame.RegisterEvent, settleFrame, "ITEM_LOCK_CHANGED")
    pcall(settleFrame.RegisterEvent, settleFrame, "BAG_UPDATE_DELAYED")
    settleArmed = true
end

-- Read-time expiry, exactly as the plan window and the arm window are read: the
-- wait ends when the client reported, or when it has stood long enough that a
-- client which never reports is not holding the button hostage. A clockless client
-- has no expiry at all, which is the direction that cannot re-arm early.
local function settleDone(self)
    if settle == nil then return true end
    if settle.reported then return true end
    local now = serverNow(self)
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.MOVE_SETTLE_SECONDS, 10)))
    if now ~= nil and settle.at ~= nil and now - settle.at >= ceiling then
        settle.timedOut = true
        return true
    end
    return false
end

-- Whether a confirmation may be armed right now. Answers that, and where it is
-- not, the reason word — `slot_locked` while a move is still in flight.
function BBB:MoveArmable()
    if not settleDone(self) then return false, "slot_locked" end
    return true
end

--- The move still in flight, or nil. A read, and the only route a surface has to
--- the outstanding attempt's own facts.
function BBB:MovePending()
    if settle == nil then return nil end
    return {
        taskUid = settle.taskUid,
        reported = settle.reported and true or false,
        timedOut = settle.timedOut and true or false,
    }
end

-- ── The session latch ───────────────────────────────────────────────────────
--
-- A client that refused this family's container call once refuses it again, and a
-- lane that re-attempted would spend the player's clicks proving it. Per SESSION
-- and per client; the registry persists the matching mechanism degrade so the
-- surface offers guided manual rather than a button that does nothing.
local latched = false

--- Whether this client has refused the move family in this session.
function BBB:MoveLatched()
    return latched
end

--- Clear the latch. The "try the button again" affordance, and nothing else.
function BBB:MoveClearLatch()
    latched = false
    return true
end

local function latch(self, reason)
    latched = true
    if callable(self.DegradeActionMechanism) then
        pcall(self.DegradeActionMechanism, self, "move", reason)
    end
end

-- ── Receipts ────────────────────────────────────────────────────────────────

local function receipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

local function blockedReceipt(self, prepared, reason)
    local state = planState(self)
    if state == nil or prepared == nil then return false end
    return receipt(self, "task_blocked", {
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        reasonCode = BBB.MOVE_WIRE_REASONS[reason] or reason,
    })
end

-- ── describe: capability only ───────────────────────────────────────────────

--- What this family can do on this client right now. Pure client reads, never a
--- number and never a server request, so `/bbb verify` and an idle panel may call
--- it at any time.
function BBB:MoveDescribe()
    self:MoveEnsureAdapter()
    if not callable(self.ActionFamilyEnabled) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, "move")
    if not ok or enabled ~= true then
        return { available = false, reason = "kill_switch_off", generation = "n/a" }
    end
    if type(BBB.Containers) ~= "table" or not callable(BBB.Containers.ParseItemLink) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if containerApi() == nil then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── dryRun: the idle verdict, as a closed code ──────────────────────────────

--- The idle verdict for a task. Local reads only — no server request, no protected
--- call, no commit — and it answers a member of `BBB.ACTION_DRY_RUN_CODES`, never
--- a number: a verdict carrying a figure would make an idle panel a price surface.
function BBB:MoveDryRun(task)
    local uid = type(task) == "table" and task.taskUid or task
    if type(uid) ~= "string" then return "no_task" end
    local row = self:MoveDescribe()
    if not row.available then return "unknown" end
    if latched then return "blocked_protection" end
    if not self:MoveArmable() then return "throttled" end

    local action, reason = actionFor(self, uid)
    if action == nil then
        if reason == "house_closed" then return "panel_not_opened" end
        if reason == "plan_stale" then return "revalidation_diff" end
        return "unknown"
    end
    if locallyIgnored(self, action) then return "revalidation_diff" end
    local ok = self:MovePlanVerdict()
    if not ok then return "revalidation_diff" end

    local api = containerApi()
    local from, fromReason = self:MoveEndpoint(action.from)
    if from == nil then
        if fromReason == "house_closed" then return "panel_not_opened" end
        return "unknown"
    end
    local to, toReason = self:MoveEndpoint(action.to)
    if to == nil then
        if toReason == "house_closed" then return "panel_not_opened" end
        return "unknown"
    end
    local reserved = math.max(0, math.floor(tonumber(action.reservedQty) or 0))
    local qty = math.max(1, math.floor(tonumber(action.qty) or 1))
    local source = anchorSlot(api, from, action.itemKey, qty, reserved)
    if source == nil then return "revalidation_diff" end
    if destinationSlot(api, to, action.itemKey, qty, source, source.count > qty) == nil then
        return "revalidation_diff"
    end
    return "ready"
end

-- ── The six revalidation inputs ─────────────────────────────────────────────
--
-- ONE function, called by `prepare` to build the fingerprint and by `commit` to
-- re-derive it. Two implementations of "the same six checks" is how a confirmed
-- move comes to have been validated against something the click never re-read.
local function revalidate(self, uid, previous)
    local action, reason = actionFor(self, uid)
    -- Input 5: the plan still answers this task.
    if action == nil then return refuse(reason, diffFor(reason)) end
    if locallyIgnored(self, action) then
        return refuse("locally_ignored", diffFor("locally_ignored"))
    end

    local api = containerApi()
    if api == nil then return refuse("adapter_unsupported") end

    -- The two endpoints, and their refusals are NOT the same word. A `to` this
    -- client cannot address is `destination_unsupported`, whose sentence is about
    -- where the stack was going; a `from` it cannot address is a client that cannot
    -- perform this move at all, and telling the player there is "nowhere of that
    -- kind to move it to" about the place it is coming FROM is a sentence that
    -- sends them looking in the wrong direction. A shut window is `house_closed` on
    -- either side, because "open your bank" is the same fix either way.
    local from, fromReason = self:MoveEndpoint(action.from)
    if from == nil then
        if fromReason == "destination_unsupported" then fromReason = "adapter_unsupported" end
        return refuse(fromReason, diffFor(fromReason))
    end
    local to, toReason = self:MoveEndpoint(action.to)
    if to == nil then return refuse(toReason, diffFor(toReason)) end

    local qty = math.max(1, math.floor(tonumber(action.qty) or 1))
    local reserved = math.max(0, math.floor(tonumber(action.reservedQty) or 0))

    -- Inputs 1, 2 and 3, at the SLOT the confirmation was armed against where there
    -- is one. That order matters: the task's item may still exist elsewhere in the
    -- bag while the slot the player was SHOWN now holds something else, and moving
    -- the other stack is not what they confirmed. Searching first would report that
    -- as "not there" or, worse, silently substitute a neighbouring stack.
    local source
    if previous and previous.source then
        local live = readSlot(api, previous.source.bag, previous.source.slot)
        if live == nil or live.key ~= action.itemKey then
            return refuse("variant_mismatch", diffFor("variant_mismatch", {
                field("item", previous.source.key, live and live.key or nil, "item"),
            }))
        end
        -- Input 3: the slot is not locked. A locked slot is a stack the server has
        -- not finished answering for, and the client refuses a locked item anyway.
        if live.locked then
            return refuse("slot_locked", diffFor("slot_locked", {
                field("qty", previous.source.count, live.count, "qty"),
            }))
        end
        if live.count - reserved < qty then
            return refuse("qty_short", diffFor("qty_short", {
                field("qty", qty, math.max(0, live.count - reserved), "qty"),
                field("reserved", reserved, reserved, "qty"),
            }))
        end
        source = live
    else
        -- No armed slot yet: find the largest stack that can satisfy the move on
        -- its own. `seen` is the largest matching stack whatever its count, so a
        -- short stack refuses with the numbers rather than with "not there".
        local found, seen = anchorSlot(api, from, action.itemKey, qty, reserved)
        if found == nil then
            if seen == nil then
                return refuse("item_absent",
                    diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
            end
            -- The stack is there and it is short. The refusal NAMES the
            -- reservation, so a player is not told they are short of stock they
            -- can see.
            return refuse("qty_short", diffFor("qty_short", {
                field("qty", qty, math.max(0, seen.count - reserved), "qty"),
                field("reserved", reserved, reserved, "qty"),
            }))
        end
        if found.locked then
            return refuse("slot_locked", diffFor("slot_locked", {
                field("qty", found.count, found.count, "qty"),
            }))
        end
        source = found
    end

    -- Input 6, for a warband destination only. Three ways to fail and one code for
    -- all of them, because the player's fix is the same in each: the client refuses
    -- this item at that bank. Without it the Retail warband route passes every
    -- other check, performs the drop, and the client bounces the item with NO
    -- reason code available — `destination_full` cannot fire, the destination is
    -- not full — and the receipt claims a confirmed move that never happened.
    if action.to == "warband_bank" then
        local allowed, why = self:MoveWarbandAllows(action, source)
        if not allowed then
            return refuse("destination_rejects_item",
                diffFor("destination_rejects_item", { field("item", why, why, "text") }))
        end
    end

    -- Input 4: a free slot, or a stack of the same key with room for all of it.
    local split = source.count > qty
    local destination = destinationSlot(api, to, action.itemKey, qty, source, split)
    if destination == nil then
        return refuse("destination_full", diffFor("destination_full", {
            field("qty", qty, 0, "qty"),
        }))
    end

    return {
        action = action,
        api = api,
        from = from,
        to = to,
        qty = qty,
        reservedQty = reserved,
        itemKey = action.itemKey,
        source = source,
        destination = destination,
        split = split,
    }
end

-- Whether the account-wide bank accepts this item, and why not where it does not.
--
-- `bindUnverified` refuses on its own: the warband branch is taken exactly when
-- the item's bind class is a server INFERENCE, and an inference is not a fact to
-- move a stack on. An ABSENT call refuses too — the warband route is refused
-- rather than attempted — because the failure it guards against is silent.
--
-- Answers whether the item is allowed, and where it is not, why: one of
-- `bind_unverified`, `call_absent` or `client_refused`.
function BBB:MoveWarbandAllows(action, source)
    if type(action) == "table" and action.bindUnverified == true then
        return false, "bind_unverified"
    end
    local bank = _G.C_Bank
    if type(bank) ~= "table" or not callable(bank.IsItemAllowedInBankType) then
        return false, "call_absent"
    end
    -- The namespace's type at both depths, like the `_G.C_Bank` read two lines up.
    local bankEnum = _G.Enum
    local bankTypes = type(bankEnum) == "table" and bankEnum.BankType or nil
    local bankType = type(bankTypes) == "table" and bankTypes.Account or nil
    if bankType == nil then return false, "call_absent" end
    local location = _G.ItemLocation
    if type(location) ~= "table" or not callable(location.CreateFromBagAndSlot) then
        return false, "call_absent"
    end
    -- A static METHOD defined with a colon on every branch (Blizzard_ObjectAPI's
    -- ItemLocation.lua): the table goes in as `self`, or the bag lands in `self` and
    -- the handle names the wrong slot.
    local okHandle, handle = guarded(location.CreateFromBagAndSlot, location,
        source.bag, source.slot)
    if not okHandle or handle == nil then return false, "call_absent" end
    local ok, allowed = guarded(bank.IsItemAllowedInBankType, bankType, handle)
    if not ok then return false, "call_absent" end
    if allowed ~= true then return false, "client_refused" end
    return true
end

-- ── prepare: the full live revalidation ─────────────────────────────────────

-- Everything a confirmation needs, and nothing it does not.
--
-- Reads only. Nothing here writes to the store, emits a receipt or touches a
-- protected call, so a surface may run it to decide whether to arm a button and
-- `MoveCommit` runs the same six checks AGAIN inside the click handler — which is
-- the whole point of a *final* revalidation.
--
-- The `request` is `{ taskUid, taskRevision? }`. The answer is the prepared
-- record, or the refusal — a member of `BBB.MOVE_REFUSALS` — and, where an input
-- moved, the diff in spec 01's closed shape.
function BBB:MovePrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:MoveDescribe()
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat() then return refuse("in_combat", diffFor("in_combat")) end
    if not self:MoveArmable() then
        return refuse("slot_locked", diffFor("slot_locked"))
    end
    local consistent, loopReason = self:MovePlanVerdict()
    if not consistent then
        return refuse(loopReason, diffFor(loopReason))
    end

    local resolved, reason, diff = revalidate(self, uid, nil)
    if resolved == nil then return nil, reason, diff end

    local state = planState(self)
    local task = nil
    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            for i = 1, #tasks do
                if tasks[i].taskUid == uid then task = tasks[i] end
            end
        end
    end

    return {
        taskUid = uid,
        taskRevision = task and task.revision or nil,
        planSequence = state and state.planSequence or nil,
        deviceRef = state and state.deviceRef or nil,
        itemKey = resolved.itemKey,
        qty = resolved.qty,
        reservedQty = resolved.reservedQty,
        from = resolved.action.from,
        to = resolved.action.to,
        moveUid = resolved.action.moveUid,
        source = { bag = resolved.source.bag, slot = resolved.source.slot,
                   count = resolved.source.count, key = resolved.source.key },
        destination = { bag = resolved.destination.bag, slot = resolved.destination.slot,
                        free = resolved.destination.free,
                        key = resolved.destination.key,
                        count = resolved.destination.count },
        split = resolved.split,
        before = {
            source = endpointCount(resolved.api, resolved.from, resolved.itemKey),
            destination = endpointCount(resolved.api, resolved.to, resolved.itemKey),
        },
    }
end

-- ── commit: the one place a container write is reachable ────────────────────

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return {
        ok = false,
        taskUid = prepared and prepared.taskUid or nil,
        moved = 0,
        refusal = { reason = reason, diff = diff or diffFor(reason) },
        guided = latched or nil,
    }
end

-- The verdict the client gave OUR call, and only ours. The refusal events are
-- global and carry the offending addon and function name, so time alone would
-- attribute any other addon's refusal inside the window to this call — and the
-- latch would then make the misattribution durable.
local function refusalVerdict(self, token)
    if not callable(self.WorkflowActionRefusal) then return nil end
    local ok, verdict = pcall(self.WorkflowActionRefusal, self, token)
    if not ok or type(verdict) ~= "string" then return nil end
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

-- THE ONE FUNCTION IN THIS FILE THAT NAMES A CONTAINER WRITE, and it is named
-- `commit` because that is the only frame the shipped movement guard admits one
-- in. Everything above prepares this call and everything below observes it.
local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    -- The kill switches, first and every time. A family switched off between the
    -- arm and the click performs nothing, and the receipt says which switch it was.
    local row = self:MoveDescribe()
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat() then return commitRefusal(self, prepared, "in_combat") end
    if not self:MoveArmable() then return commitRefusal(self, prepared, "slot_locked") end
    local consistent, loopReason = self:MovePlanVerdict()
    if not consistent then return commitRefusal(self, prepared, loopReason) end

    local resolved, reason, diff = revalidate(self, prepared.taskUid, prepared)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end

    -- The destination the player was shown, re-checked rather than re-chosen: a
    -- slot that filled between the arm and the click is a difference to show, not
    -- a neighbouring slot to substitute.
    local live = readSlot(resolved.api, prepared.destination.bag, prepared.destination.slot)
    if prepared.destination.free and live ~= nil then
        return commitRefusal(self, prepared, "destination_full",
            diffFor("destination_full", { field("qty", resolved.qty, 0, "qty") }))
    end
    if live ~= nil and live.locked then
        return commitRefusal(self, prepared, "slot_locked",
            diffFor("slot_locked", { field("qty", resolved.qty, 0, "qty") }))
    end

    -- A MERGE destination is a specific STACK, so emptiness and the lock are only
    -- half of it: the occupant's own key and its remaining room are what made those
    -- coordinates a destination, and `revalidate` above answered about the endpoint
    -- as it is NOW rather than about the slot the player was shown. Without this
    -- comparison a slot whose stack was replaced is SWAPPED — the drop displaces an
    -- item the player never named — and one whose stack grew past its ceiling merges
    -- what fits and strands the rest, while the result still reports the whole
    -- quantity moved. Both are writes no confirmation covers, so both stop here.
    if not prepared.destination.free then
        local liveKey = live and live.key or nil
        if liveKey ~= prepared.destination.key then
            return commitRefusal(self, prepared, "variant_mismatch",
                diffFor("variant_mismatch", {
                    field("item", prepared.destination.key, liveKey, "item"),
                }))
        end
        -- Re-read the ceiling from the LIVE slot rather than carrying the prepared
        -- one: the room is the item's fact and this is the final revalidation. An
        -- unreadable ceiling refuses, which is the same fail-closed direction
        -- `destinationSlot` takes when the item data will not answer at all.
        local ceiling = stackCeiling(slotLink(resolved.api, prepared.destination.bag,
            prepared.destination.slot))
        if ceiling == nil or live.count + resolved.qty > ceiling then
            return commitRefusal(self, prepared, "destination_full",
                diffFor("destination_full", {
                    field("qty", prepared.destination.count, live.count, "qty"),
                }))
        end
    end

    -- The cursor has to be empty before a pickup: a cursor already holding
    -- something means the next drop places THAT, and the stack this task named
    -- never moves. It is the PLAYER's item and nothing here puts it back, so the
    -- refusal is `cursor_busy` — `cursor_stuck`'s sentence says the cursor was
    -- cleared, which is true only of the post-pickup check below.
    if callable(_G.GetCursorInfo) then
        local okCursor, kind = guarded(_G.GetCursorInfo)
        if okCursor and kind ~= nil then
            return commitRefusal(self, prepared, "cursor_busy")
        end
    end

    -- The WRITE pair, resolved here and nowhere else. Selected by callability on
    -- the same namespace the reads came from, so one client shape cannot answer its
    -- reads modern and its writes pre-10.0.
    local api = resolved.api
    local pickup, split, call
    if api.modern then
        local ns = _G.C_Container
        pickup, split = ns.PickupContainerItem, ns.SplitContainerItem
        call = resolved.split and "C_Container.SplitContainerItem"
            or "C_Container.PickupContainerItem"
    else
        pickup, split = _G.PickupContainerItem, _G.SplitContainerItem
        call = resolved.split and "SplitContainerItem" or "PickupContainerItem"
    end
    if not callable(pickup) then
        return commitRefusal(self, prepared, "adapter_unsupported")
    end
    if resolved.split and not callable(split) then
        return commitRefusal(self, prepared, "adapter_unsupported")
    end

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

    -- The call chain: whole stack is a pickup, a partial is a split, and both end
    -- in the drop. Two calls, one confirmation, one stack.
    if resolved.split then
        guarded(split, resolved.source.bag, resolved.source.slot, resolved.qty)
    else
        guarded(pickup, resolved.source.bag, resolved.source.slot)
    end

    local refused = refusalVerdict(self, token)
    if refused then
        if callable(self.DisarmWorkflowAction) then
            pcall(self.DisarmWorkflowAction, self, token)
        end
        latch(self, refused)
        if callable(_G.ClearCursor) then guarded(_G.ClearCursor) end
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

    -- Did the pickup actually take? A cursor the client never filled means the
    -- drop below would place nothing, and reporting that as a move is the silent
    -- failure the whole observation half exists to prevent.
    local carried = false
    if callable(_G.GetCursorInfo) then
        local okCursor, kind = guarded(_G.GetCursorInfo)
        carried = okCursor and kind ~= nil
    else
        local after = readSlot(api, resolved.source.bag, resolved.source.slot)
        carried = after ~= nil and after.locked
    end
    if not carried then
        if callable(self.DisarmWorkflowAction) then
            pcall(self.DisarmWorkflowAction, self, token)
        end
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

    guarded(pickup, prepared.destination.bag, prepared.destination.slot)

    local stuck = false
    if callable(_G.GetCursorInfo) then
        local okCursor, kind = guarded(_G.GetCursorInfo)
        stuck = okCursor and kind ~= nil
    end
    if stuck and callable(_G.ClearCursor) then guarded(_G.ClearCursor) end
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end

    armSettle(self, prepared, {
        { bag = resolved.source.bag, slot = resolved.source.slot },
        { bag = prepared.destination.bag, slot = prepared.destination.slot },
    })

    if stuck then
        return commitRefusal(self, prepared, "cursor_stuck")
    end
    return {
        ok = true,
        taskUid = prepared.taskUid,
        moved = resolved.qty,
        call = call,
        refusal = nil,
    }
end

-- Perform ONE move. Reachable from a real `OnClick` and from nowhere else: no
-- timer, event handler or `OnUpdate` in this file reaches it, and the settle wait
-- above exists precisely so the NEXT move is the player's decision rather than a
-- consequence of this one.
--
-- Re-runs all six revalidation inputs first and STOPS on any difference, with the
-- diff and zero container calls.
--
-- `prepared` is what `MovePrepare` answered; the result is
-- `{ ok, taskUid, moved, call, refusal, guided }`.
function BBB:MoveCommit(prepared)
    return commit(self, prepared)
end

-- ── The click that reaches it ───────────────────────────────────────────────

--- Bind a confirm control to this family's commit. The surface owns the button's
--- look and its arming; this file owns what its click DOES, because the file that
--- picks a player's stack up is the file that must be reachable from the click
--- that picked it up.
---
--- Bound to this file's own commit rather than through `BBB:CommitAction`, and that
--- is the family's declared mechanism rather than a shortcut: `move` ships
--- `player-executes`, so the registry's `ArmAction` refuses it by design and there
--- is no token to consume until the player takes the try-the-button affordance.
--- One click still performs one move, because the settle wait — not an arm token —
--- is what holds the second one.
---
--- `context.prepared` is what `MovePrepare` answered. `context.onResult`, when
--- present, is handed the click's answer (`MoveCommit`'s own table, refusal and
--- diff included): a client ignores what an OnClick returns, so without it a refused
--- click is a press that silently did nothing. A raise inside it is contained.
function BBB:MoveBindCommit(button, context)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = BBB:MoveCommit(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- ── observe: what the client actually did ───────────────────────────────────

-- The outcome of the move `prepared` named, by BAG DIFF. No client WRITE, and the
-- only state it touches is the settle wait's own read-time expiry — the same shape
-- the registry's arm window and the plan choke both take, so every caller
-- inherits one expiry decision rather than each re-implementing it.
--
-- A move publishes no success event of its own — the whole result is observable
-- through the containers after the batch — so this compares the two endpoint
-- counts against the readings `prepare` took. `unknown` is the honest answer
-- while the client is still settling, and it is not failure. The outcome is a
-- member of `BBB.MOVE_OUTCOMES`, with the detail
-- `{ moved, sourceDelta, destinationDelta }` beside it.
function BBB:MoveObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = containerApi()
    if api == nil then return "unknown" end
    local from = self:MoveEndpoint(prepared.from)
    local to = self:MoveEndpoint(prepared.to)
    if from == nil or to == nil then return "unknown" end
    if not settleDone(self) then return "unknown" end

    local sourceNow = endpointCount(api, from, prepared.itemKey)
    local destinationNow = endpointCount(api, to, prepared.itemKey)
    local sourceDelta = (prepared.before and prepared.before.source or 0) - sourceNow
    local destinationDelta = destinationNow - (prepared.before and prepared.before.destination or 0)
    local detail = {
        moved = destinationDelta,
        sourceDelta = sourceDelta,
        destinationDelta = destinationDelta,
    }
    if destinationDelta == prepared.qty and sourceDelta == prepared.qty then
        return "confirmed", detail
    end
    if destinationDelta == 0 and sourceDelta == 0 then
        -- Nothing moved and nothing was refused. `failed` presumes an observed
        -- refusal; this is "the client did nothing and did not say why", which is
        -- a different sentence to the player.
        return settle ~= nil and settle.timedOut and "unknown" or "failed", detail
    end
    return "unknown", detail
end

-- Close the outstanding move and record what the client did. Called by the
-- surface AFTER the settle, never by a timer: the receipt is a statement about a
-- move the player made, and nothing here begins the next one. Answers the outcome
-- word it recorded.
function BBB:MoveSettleOutcome(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local outcome, detail = self:MoveObserve(prepared)
    -- Still in flight: the window has not closed, so there is nothing to record
    -- yet. Answering here rather than emitting an `unknown` result is what keeps
    -- one confirmation to one result row.
    if outcome == "unknown" and settle ~= nil and not settle.reported
        and not settle.timedOut then
        return outcome, detail
    end
    local moved = math.max(0, math.floor((detail and detail.moved) or 0))
    local details = {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        payload = { result = outcome, progress = { qty = moved } },
    }
    if outcome == "failed" then details.reasonCode = "interrupted" end
    receipt(self, "action_result_observed", details)
    if outcome == "confirmed" then
        receipt(self, "task_completed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
        })
    end
    settle = nil
    disarmSettle()
    return outcome, detail
end

-- ── The rendered words ──────────────────────────────────────────────────────
--
-- One sentence per refusal, each a one-line FUNCTION because `Locales\enUS.lua`
-- loads after this file: a label resolved at load is nil for the session. The
-- literal key sits beside its literal fallback at a resolver call, which is the
-- only shape `test_locales.lua`'s scanner reads.

local REFUSAL_TEXT = {
    plan_stale = function()
        return label("MOVE_REFUSAL_PLAN_STALE",
            "this plan is out of date; sync the helper and reload.")
    end,
    schema_unsupported = function()
        return label("MOVE_REFUSAL_SCHEMA_UNSUPPORTED",
            "the addon does not understand that move yet; update it.")
    end,
    validation_failed = function()
        return label("MOVE_REFUSAL_VALIDATION_FAILED",
            "that move did not survive checking and will not be offered.")
    end,
    plan_inconsistent = function()
        return label("MOVE_REFUSAL_PLAN_INCONSISTENT",
            "this plan moves the same item both ways; none of it will be run.")
    end,
    wrong_realm = function()
        return label("MOVE_REFUSAL_WRONG_REALM", "that move belongs to another realm.")
    end,
    wrong_character = function()
        return label("MOVE_REFUSAL_WRONG_CHARACTER",
            "that move belongs to another character.")
    end,
    adapter_disabled = function()
        return label("MOVE_REFUSAL_ADAPTER_DISABLED", "moving is switched off.")
    end,
    adapter_unsupported = function()
        return label("MOVE_REFUSAL_ADAPTER_UNSUPPORTED",
            "the game does not offer the call this move needs.")
    end,
    in_combat = function()
        return label("MOVE_REFUSAL_IN_COMBAT", "not while you are in combat.")
    end,
    locally_ignored = function()
        return label("MOVE_REFUSAL_LOCALLY_IGNORED", "you asked this addon to skip this item.")
    end,
    variant_mismatch = function()
        return label("MOVE_REFUSAL_VARIANT_MISMATCH",
            "that slot no longer holds the item this move named.")
    end,
    item_absent = function()
        return label("MOVE_REFUSAL_ITEM_ABSENT", "that item is not where this move expected it.")
    end,
    qty_short = function()
        return label("MOVE_REFUSAL_QTY_SHORT",
            "that stack is short once the amount held back is left behind.")
    end,
    slot_locked = function()
        return label("MOVE_REFUSAL_SLOT_LOCKED",
            "the game is still moving that stack; wait for it to land.")
    end,
    destination_full = function()
        return label("MOVE_REFUSAL_DESTINATION_FULL", "there is no room for it where it is going.")
    end,
    destination_rejects_item = function()
        return label("MOVE_REFUSAL_DESTINATION_REJECTS_ITEM",
            "that bank will not take this item.")
    end,
    destination_unsupported = function()
        return label("MOVE_REFUSAL_DESTINATION_UNSUPPORTED",
            "the game has nowhere of that kind to move it to.")
    end,
    house_closed = function()
        return label("MOVE_REFUSAL_HOUSE_CLOSED", "open your bank to work through this list.")
    end,
    action_forbidden = function()
        return label("MOVE_REFUSAL_ACTION_FORBIDDEN",
            "the game blocked that call from an addon; drag it yourself and this list follows.")
    end,
    action_blocked = function()
        return label("MOVE_REFUSAL_ACTION_BLOCKED",
            "the game blocked that call here; drag it yourself and this list follows.")
    end,
    client_refused = function()
        return label("MOVE_REFUSAL_CLIENT_REFUSED", "the game did not pick that stack up.")
    end,
    cursor_busy = function()
        return label("MOVE_REFUSAL_CURSOR_BUSY",
            "your cursor is holding something; put it down, then press again.")
    end,
    cursor_stuck = function()
        return label("MOVE_REFUSAL_CURSOR_STUCK",
            "something was left on your cursor; it has been put back.")
    end,
    revalidation_diff = function()
        return label("MOVE_REFUSAL_REVALIDATION_DIFF",
            "something changed since this was checked; look at the difference first.")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a row reading `qty_short` is a typo
--- shipped to a player, and one reading nothing is a typo caught in a test.
function BBB:MoveRefusalText(reason)
    local entry = type(reason) == "string" and REFUSAL_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- What to tell a player whose client refused the call. Guided manual is the
--- shipped fallback rather than an error state: this addon identifies, values,
--- orders and verifies, and the player performs the drag in Blizzard's own UI.
function BBB:MoveGuidedText()
    return label("MOVE_GUIDED_DRAG",
        "drag the stack yourself; this list checks it landed and moves on.")
end

-- ── The registry entry ──────────────────────────────────────────────────────
--
-- REGISTERED LAZILY, on the first question anybody asks this family, which is
-- `AHBuy.lua`'s shape and the one the registry's own contract allows beside a
-- file-load registration. The registry is per-SESSION state and
-- `RegisterActionAdapter` asserts a nil slot, so a family that claimed its slot at
-- load would refuse every later registration for it — including the ones the
-- surfaces' own suites make to describe a client this file is not the subject of.
-- The first moment this lane's answer could matter is the first moment it is
-- asked, and that is where it takes the slot.
--
-- The eight fields are the contract. They are thin on purpose: this file's own
-- entry points carry the six checks, the call chain and the settle, and the
-- registry's job is that the plan choke can see a family that exists here.
local registered = false

--- Register the move family with `Actions.lua` if it is not already there.
--- Idempotent and never raises. Published so `/bbb verify` and the surface can ask
--- for the family's row without performing anything.
function BBB:MoveEnsureAdapter()
    if not callable(self.RegisterActionAdapter) then return false end
    if callable(self.ActionAdapter) then
        local ok, held = guarded(self.ActionAdapter, self, "move")
        if ok and held ~= nil then
            registered = true
            return true
        end
    end
    if registered then return false end
    registered = true
    pcall(self.RegisterActionAdapter, self, {
        family = "move",
        -- The family's own third vote, under the registry's master and per-family
        -- switches: the logistics surface's kill switch also takes this family
        -- down, because a switched-off surface must not leave a live commit behind.
        enabled = function() return BBB.LOGISTICS_ENABLED ~= false end,
        describe = function() return BBB:MoveDescribe() end,
        dryRun = function(task) return BBB:MoveDryRun(task) end,
        prepare = function(request) return BBB:MovePrepare(request) end,
        -- Nothing is configured on a secure frame for this family: the container
        -- calls are ordinary calls from our own OnClick, so the arm is bookkeeping
        -- the registry owns and this answers that it has nothing of its own to do.
        arm = function() return true end,
        commit = function(prepared) return BBB:MoveCommit(prepared) end,
        observe = function(prepared) return BBB:MoveObserve(prepared) end,
    })
    return self:ActionAdapter("move") ~= nil
end
