-- MoveAdapter.lua — the warehouse family's write half: one player-confirmed
-- container move, the six revalidation inputs that precede it, and the settle wait
-- that stands between one confirmation and the next.
--
-- WHAT THIS FILE IS. `Logistics.lua` reads the plan's `move` tasks and renders
-- them, `Warehouse.lua` computes the moves the player's own rules want; this file is
-- what turns ONE of those rows into ONE client call, and it is the only place in the
-- warehouse family that touches a container write. It registers the `move` entry of
-- `Actions.lua`'s adapter registry and answers the eight fields that contract
-- declares. It builds no frame a player sees, owns no section, and renders nothing:
-- the surface asks, this answers.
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
-- client has reported the batch. The settle wait's events are OBSERVATIONS: they
-- clear a flag and nothing else, and no timer anywhere in this file schedules a
-- call, which is what makes "no timer invokes the next action"
-- (docs/workflow-plans-design.md §1.2 rule 2) a property of the code's shape.
--
-- ONE AMENDMENT, the owner's (2026-09-25): at the bank ONE press may run the whole
-- move list, each next stack issued only after the previous one's batch reported and
-- the whole of it stopping on any change. That continuation is the move list's run
-- below `MoveBindCommit`; it starts only from a player's click, advances only on the
-- client's own settle events, and re-checks every stack as the per-stack press did.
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
-- to prevent. A plan task is a ROUTE over as many stacks as it takes (the progress
-- block below `locallyIgnored`), so for it `count` is everything the source holds
-- of the item and `qty` what the route still wants, and each confirmation moves the
-- next stack of it.
--
-- ── WHY A LOOP IS REFUSED WHOLE ─────────────────────────────────────────────
--
-- The server guarantees disjoint source and sink sets, but the `WORKFLOW_PLAN`
-- chunk lives in a file a local process can rewrite (workflow-plans-design §3.2).
-- A move set carrying both `A -> B` and `B -> A` for one item key is a set no
-- solver produced, so every move in that plan is refused BEFORE anything is
-- performed rather than one row at a time — a plan that disagrees with itself is
-- not a plan with one bad row in it. The set is THIS character's: the site solves
-- each governed scope on its own, so another realm's or another alt's section
-- moving the same item the other way is not a loop (`sectionTakesUs`).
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

-- The words only a LOCAL move can answer (Warehouse.lua's rules, owner 2026-09-25).
-- Kept out of `REFUSALS` because that list is held, member for member, to the wire's
-- own `task_blocked` set, and a local move never reaches the wire: it writes no
-- receipt at all (see `planOrigin`). `rule_satisfied` is the rule no longer wanting
-- the move — the bags already hold what it asks for — and `run_active` is a second
-- press while one press's move list is still working through its stacks.
BBB.MOVE_LOCAL_REFUSALS = { "rule_satisfied", "run_active" }

-- The wire word a refusal is REPORTED as, where it is not the refusal word itself.
-- Every other member of `REFUSALS` is its own member of the wire's `task_blocked`
-- set; `cursor_busy` has no wire word of its own, and an occupied cursor is exactly
-- what the wire's `cursor_stuck` records, so the site hears that while the player
-- reads a sentence that is true about their own cursor.
BBB.MOVE_WIRE_REASONS = { cursor_busy = "cursor_stuck" }

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end
for _, reason in ipairs(BBB.MOVE_LOCAL_REFUSALS) do REFUSAL_SET[reason] = true end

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
    rule_satisfied = "qty_changed",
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
-- for a coverage reason rather than a design one: a capture on that file's locals
-- would be nil on a build whose `Locations.lua` did not load while this adapter did.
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

-- The reagent bag's container index on a client that has one, else nil.
local function reagentBagIndex()
    local containers = BBB.Containers
    if not containers.hasReagentBag() then return nil end
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    -- The namespace's type as well as the value's: containerIndex validates what
    -- the enum published, never the namespace it was read from.
    local enum = _G.Enum
    local bagIndex = type(enum) == "table" and enum.BagIndex or nil
    local published = type(bagIndex) == "table"
        and containers.containerIndex(bagIndex.ReagentBag) or nil
    return published or (count + 1)
end

local function carriedContainers()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, count do bags[#bags + 1] = i end
    local reagent = reagentBagIndex()
    if reagent ~= nil then bags[#bags + 1] = reagent end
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
-- move whose quantity no single stack carries is short rather than split across
-- two — and the refusal says so instead of moving half of it. A plan task's route
-- asks for its next stack through `routeStack` instead, one confirmation per stack.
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

-- ── Which bags take the item ────────────────────────────────────────────────
--
-- A free slot is a destination only in a bag that takes the item. A quiver, an ammo
-- pouch, a soul, herb, enchanting or mining bag (the legacy house's clients, and
-- special bags in a bank) and Retail's reagent bag each take only their own kind:
-- a drop there fails with the stack left on the cursor, and every retry would pick the
-- same slot, so a list could never finish while the ordinary bags are full. Both reads
-- are the client's own and feature-detected; a bag whose kind cannot be read is still
-- an ordinary one (the reading every client has published since before this addon),
-- while a special bag whose match cannot be proved is skipped.

-- Bitwise AND of two non-negative whole numbers: the client's `bit` library where it
-- has one, arithmetic otherwise.
local function band(a, b)
    local lib = rawget(_G, "bit")
    if type(lib) == "table" and callable(lib.band) then
        local ok, value = pcall(lib.band, a, b)
        if ok and type(value) == "number" then return value end
    end
    local result, place = 0, 1
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then result = result + place end
        a, b, place = math.floor(a / 2), math.floor(b / 2), place * 2
    end
    return result
end

-- A container's kind: 0 for an ordinary bag, the client's family bits otherwise, or
-- nil where the read raised.
local function containerFamily(bag)
    local ns = _G.C_Container
    local reader = (type(ns) == "table" and callable(ns.GetContainerNumFreeSlots))
        and ns.GetContainerNumFreeSlots or _G.GetContainerNumFreeSlots
    if not callable(reader) then return 0 end
    local ok, _, family = pcall(reader, bag)
    if not ok then return nil end
    family = tonumber(family)
    if family == nil or family ~= family or family <= 0 or family == math.huge then return 0 end
    return math.floor(family)
end

-- The item's kind bits (0 for an item no special bag takes), or nil where the client
-- will not say.
local function itemFamily(itemId)
    local ns = _G.C_Item
    local reader = (type(ns) == "table" and callable(ns.GetItemFamily)) and ns.GetItemFamily
        or _G.GetItemFamily
    if not callable(reader) or itemId == nil then return nil end
    local ok, family = pcall(reader, itemId)
    family = ok and tonumber(family) or nil
    if family == nil or family ~= family or family < 0 or family == math.huge then return nil end
    return math.floor(family)
end

-- Whether the item is a crafting reagent, the one kind Retail's reagent bag takes:
-- the item data's seventeenth answer, or nil where the client will not say.
local function craftingReagent(itemId)
    local ns = _G.C_Item
    local getter = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if not callable(getter) or itemId == nil then return nil end
    local answer = { pcall(getter, itemId) }
    if not answer[1] or answer[2] == nil then return nil end
    return answer[18] == true
end

-- Whether a free slot in `bag` can take `key`'s item.
local function bagTakes(bag, key)
    local itemId = type(key) == "string" and tonumber(key:match("^i:(%d+)")) or nil
    if bag == reagentBagIndex() then return craftingReagent(itemId) == true end
    local family = containerFamily(bag)
    if family == nil then return false end
    if family == 0 then return true end
    local kind = itemFamily(itemId)
    return kind ~= nil and kind > 0 and band(kind, family) ~= 0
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
        -- Asked once per bag, and only where the bag has a free slot to offer.
        local takes = nil
        for slot = 1, slots do
            local skip = exclude and exclude.bag == bag and exclude.slot == slot
            if not skip then
                local record = readSlot(api, bag, slot)
                if record == nil then
                    if takes == nil then takes = bagTakes(bag, key) end
                    if takes then return { bag = bag, slot = slot, free = true } end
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

--- What an endpoint holds, as a READ: per variant-strict key its total, its largest
--- stack and how many stacks carry it, and per base item id the keys that carry it
--- and their sum, plus how many slots stand empty. `nil` plus the endpoint's own
--- refusal where the place cannot be read (`house_closed` for a shut bank).
---
--- Published for the warehouse rules (Warehouse.lua), which decide what a move list
--- wants from the same slot reads the move itself is checked against: two readers of
--- one bank would be two answers about how much of an item is in it. One walk, bounded
--- by `MOVE_MAX_SLOTS_SCANNED` through `slotCount`, and no write anywhere near it.
function BBB:MoveEndpointStock(name)
    local containers, reason = self:MoveEndpoint(name)
    if containers == nil then return nil, reason end
    local api = containerApi()
    if api == nil then return nil, "adapter_unsupported" end
    local byKey, byId, free = {}, {}, 0
    for _, bag in ipairs(containers) do
        for slot = 1, slotCount(api, bag) do
            local record = readSlot(api, bag, slot)
            if record == nil then
                free = free + 1
            elseif record.key ~= nil then
                local held = byKey[record.key]
                if held == nil then
                    held = { total = 0, largest = 0, stacks = 0, locked = false }
                    byKey[record.key] = held
                    local id = tonumber(record.key:match("^i:(%d+)"))
                    if id ~= nil then
                        local base = byId[id]
                        if base == nil then
                            base = { total = 0, keys = {} }
                            byId[id] = base
                        end
                        base.keys[#base.keys + 1] = record.key
                    end
                end
                held.total = held.total + record.count
                held.stacks = held.stacks + 1
                if record.count > held.largest then held.largest = record.count end
                if record.locked then held.locked = true end
                local id = tonumber(record.key:match("^i:(%d+)"))
                if id ~= nil and byId[id] ~= nil then
                    byId[id].total = byId[id].total + record.count
                end
            end
        end
    end
    for _, base in pairs(byId) do table.sort(base.keys) end
    return { byKey = byKey, byId = byId, free = free }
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

-- The task record itself, for its revision and its plan-side progress.
local function taskRecord(self, uid)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" and task.taskUid == uid then return task end
    end
    return nil
end

-- ── What a plan move has already moved, kept across a reload ────────────────
--
-- The site's solver sends ONE move per route, never split by stack: "keep 0 Copper
-- Ore in bags" over two stacks of 20 is one task of 40. One confirmation is still
-- one stack, so a plan task is a ROUTE the way a rule's is: moved stack by stack,
-- each press taking what the next stack gives, and complete once what landed reaches
-- the task's own quantity. A task that asked for one stack of 40 was refused as short
-- while the player held all 40, and could never be run.
--
-- What landed is PERSISTED, the way `VendorAdapter.lua`'s buy arm persists what it
-- bought: the plan resident after a /reload is the same plan, so a count held in a
-- file-local died with the reload and a half-moved task read as untouched. What
-- counts is the larger of the plan's own `progress.qty` (what the server has receipts
-- for) and this record (what the plan cannot know yet). The per-character file, one
-- entry per task, reset by a new revision and bounded by the resident plan: an entry
-- whose task the plan no longer carries is dropped on the next write.
local PROGRESS_SV_GLOBAL = "BootyBayBrokerCharDB"

local function progressStore(create)
    local db = rawget(_G, PROGRESS_SV_GLOBAL)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[PROGRESS_SV_GLOBAL] = db
    end
    local store = db.moveProgress
    if type(store) ~= "table" then
        if not create then return nil end
        store = {}
        db.moveProgress = store
    end
    return store
end

local function wholeCount(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n == math.huge then return 0 end
    return math.floor(n)
end

-- THE STACK IN FLIGHT IS PERSISTED TOO, as the entry's `pending`: the confirmed
-- quantity, both places' counts just before it, and the slot it left. Its settle is
-- a file-local that a /reload kills, and one that outruns MOVE_SETTLE_SECONDS
-- records `unknown` before the stack lands; either way the running total never heard
-- of it, the route read the whole remainder again with the stack's source still
-- holding it, and the next Move all moved that much more. A pending stack counts
-- against its route until its settle confirms it (it becomes part of `qty`) or
-- proves it failed (it is dropped). One whose settle was lost is resolved by its
-- task's next confirmation: both places exactly where they stood and its slot
-- unlocked prove it never moved, and anything else is presumed to have landed, the
-- direction that moves less.

-- This character's record of a task under `revision`: what landed, and the stack in
-- flight or nil.
local function progressEntry(uid, revision)
    local store = progressStore(false)
    local entry = store and store[uid] or nil
    if type(entry) ~= "table" or entry.revision ~= revision then return 0, nil end
    local pending = type(entry.pending) == "table" and entry.pending or nil
    return wholeCount(entry.qty), pending
end

local function plannedQty(record)
    local progress = type(record) == "table" and record.progress or nil
    return type(progress) == "table" and wholeCount(progress.qty) or 0
end

-- What counts against a task: this character's own record under `revision`, its
-- stack in flight included, or the plan's own count where that is larger.
local function movedSoFar(uid, revision, record)
    local landed, pending = progressEntry(uid, revision)
    local done = landed + (pending and wholeCount(pending.qty) or 0)
    local planned = plannedQty(record)
    if planned > done then done = planned end
    return done
end

-- Write a task's record: what landed and the stack in flight, and drop the entries
-- of tasks the resident plan no longer carries.
local function writeProgress(self, uid, revision, landed, pending)
    local store = progressStore(true)
    if store == nil then return end
    store[uid] = { revision = revision, qty = landed, pending = pending }
    local live = {}
    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            for i = 1, #tasks do
                local task = tasks[i]
                if type(task) == "table" and type(task.taskUid) == "string" then
                    live[task.taskUid] = true
                end
            end
        end
    end
    for key in pairs(store) do
        if key ~= uid and not live[key] then store[key] = nil end
    end
end

-- Book the stack `prepared` confirmed as landed, `qty` of it, and answer the task's
-- running totals before and after it. The stack's own pending entry becomes part of
-- what landed; another stack's still pending (one whose settle was never recorded)
-- is presumed landed rather than forgotten.
local function recordMoved(self, prepared, qty)
    local uid, revision = prepared.taskUid, prepared.taskRevision
    local landed, pending = progressEntry(uid, revision)
    if pending ~= nil and pending ~= prepared.pendingStack then
        landed = landed + wholeCount(pending.qty)
    end
    local planned = plannedQty(taskRecord(self, uid))
    local before = landed > planned and landed or planned
    local total = before + qty
    writeProgress(self, uid, revision, total, nil)
    return before, total
end

-- A stack its settle proved never moved: drop it from the running total, if it is
-- still the one pending.
local function dropPending(self, prepared)
    local landed, pending = progressEntry(prepared.taskUid, prepared.taskRevision)
    if pending == nil or pending ~= prepared.pendingStack then return end
    writeProgress(self, prepared.taskUid, prepared.taskRevision, landed, nil)
end

-- What a task has landed once an earlier stack whose settle was lost is resolved
-- against the places as they stand now, just before the next stack (the block above).
local function landedBeforeNext(uid, revision, api, from, to, key)
    local landed, pending = progressEntry(uid, revision)
    if pending == nil then return landed end
    local slot = readSlot(api, pending.bag, pending.slot)
    local unmoved = endpointCount(api, from, key) == pending.source
        and endpointCount(api, to, key) == pending.destination
        and not (slot ~= nil and slot.locked)
    if unmoved then return landed end
    return landed + wholeCount(pending.qty)
end

-- A plan task's route: its quantity, what has landed, and what it still wants. Nil
-- for a task that has landed in full, which is not moved again: the plan resident
-- until the next sync still lists it, and that plan is what is out of date.
local function planRoute(self, uid, qty)
    local record = taskRecord(self, uid)
    local revision = record and record.revision or nil
    local done = movedSoFar(uid, revision, record)
    if done >= qty then return nil end
    return { total = qty, done = done, remaining = qty - done }
end

-- The next stack of a plan route: the largest stack of `key` at the source, and how
-- many of it this ONE confirmation moves — what the route still wants, or the whole
-- stack where that is less. The reservation is the floor the SOURCE keeps, so it is
-- held against everything the source holds of the key: the route is short when the
-- source cannot give what it still wants and keep `reserved` behind. Answers the
-- source stack and how many it gives (both nil where the route is short or the item
-- is absent), then the largest stack and the source's total for a refusal to name.
local function routeStack(api, containers, key, remaining, reserved)
    local largest = anchorSlot(api, containers, key, 1, 0)
    if largest == nil then return nil, nil, nil, 0 end
    local held = endpointCount(api, containers, key)
    if held - reserved < remaining then return nil, nil, largest, held end
    return largest, math.min(remaining, largest.count), largest, held
end

-- ── The local side: the player's own warehouse rules ────────────────────────
--
-- Since the owner's local-first decision (2026-09-25) a move can come from an
-- in-game RULE as well as from the plan: "keep 20 in bags, rest to bank". Such a
-- move has no task, no plan sequence and no place in the plan's loop check, so it is
-- resolved through `BBB:WarehouseLocalAction` rather than through the plan choke —
-- and it is re-derived from the live containers EVERY time, at prepare and again
-- inside the click, which is what makes "the rule still wants this move" one of the
-- inputs the final check reads.
--
-- IT WRITES NO RECEIPT. The receipt lane is evidence about the PLAN's tasks and a
-- row there needs a plan sequence and a task uid; a local move has neither, and a
-- record copied onto it from whatever plan happens to be resident would be false
-- evidence in a quarantined lane. `planOrigin` is the one gate every receipt below
-- passes through.
local LOCAL_REFUSALS = {
    rule_satisfied = "rule_satisfied",
    rule_gone = "rule_satisfied",
    house_closed = "house_closed",
    destination_unsupported = "destination_unsupported",
    adapter_unsupported = "adapter_unsupported",
}

local function localActionFor(self, key)
    if type(key) ~= "string" or key == "" then return nil, "validation_failed" end
    if not callable(self.WarehouseLocalAction) then return nil, "adapter_unsupported" end
    local ok, action, reason = pcall(self.WarehouseLocalAction, self, key)
    if not ok then return nil, "client_refused" end
    if type(action) ~= "table" then
        return nil, LOCAL_REFUSALS[reason] or "rule_satisfied"
    end
    return action
end

-- The action a request names: the plan's task by uid, or a local rule's move by its
-- key. ONE resolver so prepare and the click's re-check cannot read two routes.
local function resolveAction(self, request)
    if type(request) ~= "table" then return nil, "validation_failed" end
    if type(request.localKey) == "string" then return localActionFor(self, request.localKey) end
    return actionFor(self, request.taskUid)
end

-- Whether a prepared record is the plan's, and so may speak on the receipt lane.
local function planOrigin(prepared)
    return type(prepared) == "table" and prepared.origin ~= "local"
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

-- One guarded identity read, nil where the client will not say.
local function ownValue(self, method)
    if not callable(self[method]) then return nil end
    local ok, value = pcall(self[method], self)
    if ok and type(value) == "string" and value ~= "" then return value end
    return nil
end

-- Whether a logistics section's governed scope takes in THIS character. The site
-- solves each scope on its own and promises loop freedom only inside one, and one
-- device's plan carries a section for every realm and alt it serves: an alt on
-- another realm pulling Copper Ore out of ITS bank while this character banks its
-- own is two scopes, not a loop, and reading them as one refused every plan move on
-- both. The scope is compared the way the task choke compares a task's (its market
-- through `MatchesWorkflowScope`, and its region beside it, since one realm-faction
-- name is two auction houses in US and EU), else its game version, and its
-- character by name. A section with no scope readable is counted, which is the
-- direction that refuses more rather than less.
--
-- The game version is compared FIRST, whatever else the scope names. A realm key
-- names no game version (Classic Era and the MoP Classic realms share names such as
-- Mankrik and Pagle) and the helper writes one plan into every install, so an Era
-- section moving a same-named character's ore out of the bank refused every MoP plan
-- move as a loop. It is compared only where this client can place itself: one that
-- cannot keeps counting the section, the refuse-more direction again.
local function sectionTakesUs(self, scope, player, region)
    if type(scope) ~= "table" then return true end
    local own = ownValue(self, "WorkflowScopeGameVersion")
    if own ~= nil and scope.gameVersion ~= nil and scope.gameVersion ~= own then
        return false
    end
    local matches = self.MatchesWorkflowScope
    if scope.realmFaction ~= nil then
        if scope.region ~= nil and region ~= nil and scope.region ~= region then
            return false
        end
        if callable(matches) then
            local ok, ours = pcall(matches, self, "realm_faction", scope.realmFaction)
            if ok and not ours then return false end
        end
    elseif scope.gameVersion ~= nil and callable(matches) then
        local ok, ours = pcall(matches, self, "game_version", scope.gameVersion)
        if ok and not ours then return false end
    end
    if scope.character ~= nil and player ~= nil and scope.character ~= player then
        return false
    end
    return true
end

--- Whether a logistics section's governed `scope` takes in THIS character, by the
--- loop check's own predicate (`sectionTakesUs`). Published for the plan's other
--- reader of its sections, the Warehouse note, so the note and the loop check agree
--- on whose section is whose.
function BBB:MoveSectionTakesUs(scope)
    return sectionTakesUs(self, scope, ownValue(self, "GetPlayerName"),
        ownValue(self, "GetCharacterRegion"))
end

-- Every move edge this plan carries for THIS character, from BOTH sources: the
-- action tasks the choke will hand out (which it already holds to this realm and
-- character), and the solver's own `moves[]` inside the plan's `logistics` block —
-- the sections whose scope takes this character in (`sectionTakesUs`), and in them
-- the moves between this character's own places or a shared one (`character` is nil
-- for a warband or guild bank every character reaches). The second is read through
-- `Logistics.lua`'s validated reader rather than through the bridge, because
-- per-entry validation of that block is that file's and a second reader would be a
-- second answer about which entries are admissible.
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
            local player = ownValue(self, "GetPlayerName")
            local region = ownValue(self, "GetCharacterRegion")
            for i = 1, #sections do
                local section = sections[i]
                local moves = type(section) == "table" and section.moves or nil
                if type(moves) == "table"
                    and sectionTakesUs(self, section.scope, player, region) then
                    for j = 1, #moves do
                        if count >= budget then break end
                        local move = moves[j]
                        if type(move) == "table" and (move.character == nil
                            or player == nil or move.character == player) then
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

-- Has every slot the move addressed stopped reporting locked? Asked on the lock
-- transitions and again on the delayed sweep: the client fires the lock transitions
-- first and the sweep last, but a sweep is also what any OTHER bag activity closes, so
-- a sweep counts as this move's only once this reading says its slots are free.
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

-- The one observation both listeners below make: the batch reported. A function of
-- its own because the move list's run (further down) hears the same two events on a
-- frame of its own, and the client dispatches one event to two frames in an order
-- nobody documents — so each makes the observation itself rather than trusting the
-- other to have made it first.
--
-- A closing sweep is THIS move's report only once the slots it addressed are unlocked
-- again, the rule the run below reads for the same reason: any other bag activity
-- closes a sweep of its own, and one heard while the stack is still locked read both
-- places unchanged and settled a move the server had not answered as `failed`.
local function observeSettle(event)
    if settle == nil then return end
    if event == "BAG_UPDATE_DELAYED" or event == "ITEM_LOCK_CHANGED" then
        if locksCleared() then settle.reported = true end
    end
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
            observeSettle(event)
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

-- The move list's run, declared here because the arming question reads it: a run
-- still working through its stacks owns the containers until it ends, and no other
-- confirmation may arm over it. `runIssuing` is the run's own window, the few lines
-- in which it prepares and commits its next stack itself. The run's machinery is
-- below `commit`.
local run = nil
local runIssuing = false

local function runLive()
    return run ~= nil and (run.status == "running" or run.status == "stopping")
end

-- Whether a confirmation may be armed right now. Answers that, and where it is
-- not, the reason word — `slot_locked` while a move is still in flight.
function BBB:MoveArmable()
    if not settleDone(self) then return false, "slot_locked" end
    if runLive() and not runIssuing then return false, "slot_locked" end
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

-- A receipt about a PLAN task, and never about a local move (`planOrigin`).
local function planReceipt(self, prepared, event, details)
    if not planOrigin(prepared) then return false end
    return receipt(self, event, details)
end

local function blockedReceipt(self, prepared, reason)
    local state = planState(self)
    if state == nil or prepared == nil or not planOrigin(prepared) then return false end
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
    local route = planRoute(self, uid, qty)
    if route == nil then return "revalidation_diff" end
    local source, take = routeStack(api, from, action.itemKey, route.remaining, reserved)
    if source == nil then return "revalidation_diff" end
    if destinationSlot(api, to, action.itemKey, take, source, source.count > take) == nil then
        return "revalidation_diff"
    end
    return "ready"
end

-- ── The six revalidation inputs ─────────────────────────────────────────────
--
-- ONE function, called by `prepare` to build the fingerprint and by `commit` to
-- re-derive it. Two implementations of "the same six checks" is how a confirmed
-- move comes to have been validated against something the click never re-read.
--
-- `request` is `{ taskUid }` for the plan's move and `{ localKey }` for a rule's.
local function revalidate(self, request, previous)
    local action, reason = resolveAction(self, request)
    -- Input 5: the plan (or the rule) still answers this move.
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

    -- A PLAN task is a route (the progress block above): what it still wants is its
    -- quantity less what has landed, and one landed in full refuses as the stale plan
    -- it is. A rule's `qty` is already its next stack's share of the rule's own live
    -- `want`, so it is read as it always was.
    local route = nil
    if type(request.localKey) ~= "string" then
        route = planRoute(self, request.taskUid, qty)
        if route == nil then return refuse("plan_stale", diffFor("plan_stale")) end
    end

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
        if route ~= nil then
            -- The route moves what the player CONFIRMED from this stack and not a
            -- figure re-chosen inside the click, and the source still keeps its floor
            -- under everything the route wants.
            local take = math.floor(tonumber(previous.qty) or 0)
            if take < 1 then take = math.min(route.remaining, live.count) end
            local held = endpointCount(api, from, action.itemKey)
            if take > route.remaining or live.count < take
                or held - reserved < route.remaining then
                return refuse("qty_short", diffFor("qty_short", {
                    field("qty", take, math.max(0, math.min(live.count, held - reserved)),
                        "qty"),
                    field("reserved", reserved, reserved, "qty"),
                }))
            end
            qty = take
        elseif live.count - reserved < qty then
            return refuse("qty_short", diffFor("qty_short", {
                field("qty", qty, math.max(0, live.count - reserved), "qty"),
                field("reserved", reserved, reserved, "qty"),
            }))
        end
        source = live
    elseif route ~= nil then
        -- No armed slot yet: the route's next stack. `largest` is there whatever
        -- the route still wants, so a short route refuses with the numbers rather
        -- than with "not there", and names the reservation.
        local found, take, largest, held = routeStack(api, from, action.itemKey,
            route.remaining, reserved)
        if largest == nil then
            return refuse("item_absent",
                diffFor("item_absent", { field("item", action.itemKey, nil, "item") }))
        end
        if found == nil then
            return refuse("qty_short", diffFor("qty_short", {
                field("qty", route.remaining, math.max(0, held - reserved), "qty"),
                field("reserved", reserved, reserved, "qty"),
            }))
        end
        if found.locked then
            return refuse("slot_locked", diffFor("slot_locked", {
                field("qty", found.count, found.count, "qty"),
            }))
        end
        source, qty = found, take
    else
        -- A rule's move with no armed slot yet: the largest stack that can satisfy
        -- the move on its own. `seen` is the largest matching stack whatever its
        -- count, so a short stack refuses with the numbers rather than with "not
        -- there".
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
        route = route,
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
-- The `request` is `{ taskUid, taskRevision? }` for the plan's move, or
-- `{ localKey }` for a move the player's own warehouse rule wants (Warehouse.lua).
-- The answer is the prepared record, or the refusal — a member of
-- `BBB.MOVE_REFUSALS` or `BBB.MOVE_LOCAL_REFUSALS` — and, where an input moved, the
-- diff in spec 01's closed shape.
--
-- A LOCAL record carries `origin = "local"`, its `localKey` and the rule's `want`
-- (how many the rule still wants moved along this route, all stacks together), and
-- NO plan sequence, device or task: it is not a task, and the plan's loop check is
-- not asked about it because a rule moves an item one way only (Warehouse.lua).
--
-- A PLAN record's `qty` is this one stack's, and `requestedQty` and `remaining` are
-- its task's route: the task's own quantity, and what it still wanted before this
-- stack (the progress block above).
function BBB:MovePrepare(request)
    local localKey = type(request) == "table" and request.localKey or nil
    local uid = type(request) == "table" and request.taskUid or request
    if type(localKey) ~= "string" and type(uid) ~= "string" then
        return refuse("validation_failed")
    end
    local row = self:MoveDescribe()
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat() then return refuse("in_combat", diffFor("in_combat")) end
    if not self:MoveArmable() then
        return refuse("slot_locked", diffFor("slot_locked"))
    end
    if type(localKey) == "string" then
        local resolved, reason, diff = revalidate(self, { localKey = localKey }, nil)
        if resolved == nil then return nil, reason, diff end
        return {
            origin = "local",
            localKey = localKey,
            want = math.max(0, math.floor(tonumber(resolved.action.want) or resolved.qty)),
            itemKey = resolved.itemKey,
            qty = resolved.qty,
            reservedQty = resolved.reservedQty,
            from = resolved.action.from,
            to = resolved.action.to,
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
    local consistent, loopReason = self:MovePlanVerdict()
    if not consistent then
        return refuse(loopReason, diffFor(loopReason))
    end

    local resolved, reason, diff = revalidate(self, { taskUid = uid }, nil)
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
        -- The route this stack belongs to: the task's own quantity, and what it still
        -- wanted before this stack.
        requestedQty = resolved.route and resolved.route.total or nil,
        remaining = resolved.route and resolved.route.remaining or nil,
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
    local request
    if prepared.origin == "local" then
        -- A rule's move is not the plan's, so the plan's loop check has nothing to
        -- say about it: a rule moves each item one way (Warehouse.lua).
        request = { localKey = prepared.localKey }
    else
        local consistent, loopReason = self:MovePlanVerdict()
        if not consistent then return commitRefusal(self, prepared, loopReason) end
        request = { taskUid = prepared.taskUid }
    end

    local resolved, reason, diff = revalidate(self, request, prepared)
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

    -- A plan route's stack is held as pending (the progress block above), so the
    -- running total knows of it whether or not its settle is ever heard. What an
    -- earlier lost stack did, and both places' counts, are read BEFORE this stack's
    -- call and written once the drop is made.
    local landed, pendingStack = nil, nil
    if planOrigin(prepared) and resolved.route ~= nil then
        landed = landedBeforeNext(prepared.taskUid, prepared.taskRevision, api,
            resolved.from, resolved.to, resolved.itemKey)
        pendingStack = {
            qty = resolved.qty,
            source = endpointCount(api, resolved.from, resolved.itemKey),
            destination = endpointCount(api, resolved.to, resolved.itemKey),
            bag = resolved.source.bag,
            slot = resolved.source.slot,
        }
    end

    planReceipt(self, prepared, "action_attempted", {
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
        planReceipt(self, prepared, "action_result_observed", {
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
        planReceipt(self, prepared, "action_result_observed", {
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
    if pendingStack ~= nil then
        writeProgress(self, prepared.taskUid, prepared.taskRevision, landed, pendingStack)
        prepared.pendingStack = pendingStack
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

-- ── The move list: ONE press, each next stack on the last one's settle ───────
--
-- The owner's decision of 2026-09-25 (the local-first overhaul spec's Warehouse
-- default, and its "Still binding" list): at the bank ONE press runs the whole move
-- list, "event-advanced (each stack only after the previous settled), never on a
-- timer, stopping on any change". It is the one continuation after a press this
-- product allows, and only because a container move asks the client for no hardware
-- event of its own — every purchase, post, cancel, craft and mail is still a press
-- per action.
--
-- HOW IT HOLDS THE THREE RULES THE PER-STACK PRESS HELD:
--
--   * ONE MOVE AT A TIME. The next stack is prepared and committed only after the
--     previous one's batch REPORTED (`settleDone`), exactly the settle wait that held
--     the second press before. Nothing pipelines inside a frame, which is the defect
--     that loses items when a queue issues its next call against containers that
--     still describe the state before its own first move.
--   * NO TIMER. The run advances from the client's own ITEM_LOCK_CHANGED /
--     BAG_UPDATE_DELAYED on a private frame, and from nothing else: this file still
--     names no timer facility and no OnUpdate. A client that goes quiet leaves the
--     run waiting; the next event it hears after the settle wait expires ends it.
--   * STOP ON ANY CHANGE. Every stack is prepared afresh — the six inputs, and for a
--     rule's move the rule's own live `want` — and compared with what the press
--     REVIEWED: an item, route or count that moved, a bank that closed, combat, a
--     cursor in use, a refusal, a switch turned off, an outcome that was not a
--     confirmed arrival. The run stops there with the reason and the difference, and
--     the player presses again over the list as it now reads.
--
-- IT STARTS ONLY FROM A PLAYER'S CLICK. `startRun` is a local reachable from one
-- place, the OnClick `BBB:MoveRunBindCommit` installs, so no event, timer or other
-- file can begin a run; the private frame below only ever continues one a click
-- began. And the degrade ladder is untouched: a stack the client refuses latches the
-- family and degrades it to guided manual inside `commit`, as every press always did,
-- and the run ends there.
local RUN_EVENTS = { "ITEM_LOCK_CHANGED", "BAG_UPDATE_DELAYED", "BANKFRAME_CLOSED",
    "PLAYER_REGEN_DISABLED" }
local runFrame = nil
local runRegistered = false
local observeRun -- the run frame's handler, defined below `startRun`

-- The run as a reader sees it: a copy, never the live table.
local function runSnapshot()
    if run == nil then return nil end
    local steps = {}
    for i, step in ipairs(run.steps) do
        steps[i] = { key = step.key, itemKey = step.itemKey, from = step.from, to = step.to,
            qty = step.qty, stacks = step.stacks, remaining = step.remaining,
            origin = step.origin }
    end
    return {
        status = run.status, reason = run.reason, diff = run.diff,
        index = run.index, steps = steps, moved = run.moved, stacks = run.stacks,
        completed = run.completed, wanted = run.wanted,
    }
end

local function tell(callback, ...)
    if callable(callback) then pcall(callback, ...) end
end

local function registerRun(on)
    if runFrame == nil then
        if not callable(_G.CreateFrame) then return false end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return false end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then
            return false
        end
        frame:SetScript("OnEvent", function(_frame, event)
            observeRun(BBB, event)
        end)
        runFrame = frame
    end
    if on and not runRegistered then
        for _, event in ipairs(RUN_EVENTS) do pcall(runFrame.RegisterEvent, runFrame, event) end
        runRegistered = true
    elseif not on and runRegistered then
        if callable(runFrame.UnregisterEvent) then
            for _, event in ipairs(RUN_EVENTS) do
                pcall(runFrame.UnregisterEvent, runFrame, event)
            end
        end
        runRegistered = false
    end
    return true
end

-- End the run, once, and say so to the press that began it.
local function endRun(status, reason, diff)
    if not runLive() then return false end
    run.status, run.reason, run.diff = status, reason, diff
    registerRun(false)
    tell(run.onEnd, runSnapshot())
    return true
end

-- The request a step is prepared from: the rule's move by key, the plan's by uid.
local function stepRequest(step)
    if step.localKey ~= nil then return { localKey = step.localKey } end
    return { taskUid = step.taskUid }
end

-- What moved between the list the player reviewed and the move the step now
-- prepares, or nil. Every step is compared on how many it still WANTS along its
-- route — the reviewed figure less what this run has already moved — because that is
-- the number the player agreed to: a rule's live `want`, and a plan task's quantity
-- less what has landed (`remaining`; a record without one is a single stack).
local function stepDrift(step, prepared)
    if prepared.itemKey ~= step.itemKey then
        return diffFor("variant_mismatch", { field("item", step.itemKey, prepared.itemKey, "item") })
    end
    if prepared.from ~= step.from or prepared.to ~= step.to then
        return diffFor("plan_stale")
    end
    local now
    if step.localKey ~= nil then
        now = prepared.want
    else
        now = prepared.remaining or prepared.qty
    end
    if now ~= step.remaining then
        return diffFor("qty_short", { field("qty", step.remaining, now, "qty") })
    end
    return nil
end

-- Prepare, check and commit the current step's next stack. Answers the commit's own
-- answer, or a refusal answer where the step could not go.
local function issue(self)
    local step = run.steps[run.index]
    runIssuing = true
    local prepared, reason, diff = self:MovePrepare(stepRequest(step))
    runIssuing = false
    if prepared == nil then
        endRun("stopped", reason, diff)
        return { ok = false, moved = 0, refusal = { reason = reason, diff = diff } }
    end
    local drift = stepDrift(step, prepared)
    if drift ~= nil then
        endRun("stopped", "revalidation_diff", drift)
        return { ok = false, moved = 0, refusal = { reason = "revalidation_diff", diff = drift } }
    end
    runIssuing = true
    -- Through the one public commit, the same door every press uses.
    local okCommit, answer = pcall(self.MoveCommit, self, prepared)
    runIssuing = false
    if not okCommit then answer = nil end
    if type(answer) ~= "table" or answer.ok ~= true then
        local refusal = type(answer) == "table" and answer.refusal or nil
        endRun("stopped", refusal and refusal.reason or "client_refused",
            refusal and refusal.diff or nil)
        return answer
    end
    run.current = prepared
    run.reported = false
    tell(run.onStep, runSnapshot())
    return answer
end

-- The one path that begins a run, and it is reached only from the OnClick below.
local function startRun(self, context)
    if runLive() then
        return { ok = false, moved = 0, refusal = { reason = "run_active",
            diff = diffFor("run_active") } }
    end
    local steps = {}
    for _, step in ipairs(type(context.steps) == "table" and context.steps or {}) do
        if type(step) == "table" and type(step.itemKey) == "string"
            and (type(step.localKey) == "string" or type(step.taskUid) == "string") then
            local qty = math.max(0, math.floor(tonumber(step.qty) or 0))
            if qty > 0 then
                -- How many stacks the reviewed row said it was, carried so a surface
                -- counting the run's steps says the number the player reviewed rather
                -- than one per row (round-1 hunt LOGI-07). Display only: the run moves
                -- stack by stack whatever it says.
                local stacks = math.floor(tonumber(step.stacks) or 1)
                steps[#steps + 1] = {
                    key = step.key, localKey = step.localKey, taskUid = step.taskUid,
                    itemKey = step.itemKey, from = step.from, to = step.to,
                    qty = qty, stacks = stacks >= 1 and stacks or 1, remaining = qty,
                    origin = type(step.localKey) == "string" and "local" or "plan",
                }
            end
        end
    end
    if #steps == 0 then
        return { ok = false, moved = 0, refusal = { reason = "rule_satisfied",
            diff = diffFor("rule_satisfied") } }
    end
    local wanted = 0
    for _, step in ipairs(steps) do wanted = wanted + step.qty end
    run = {
        status = "running", steps = steps, index = 1, moved = 0, stacks = 0,
        completed = 0, wanted = wanted,
        onStep = context.onStep, onEnd = context.onEnd,
    }
    registerRun(true)
    return issue(self)
end

--- Bind a press to the move list. The surface owns the press's look and its
--- review; this file owns what its click DOES: begin the run, commit the first
--- stack inside that click, and continue on each stack's own settle.
---
--- `context.steps` is the list the player REVIEWED, in order: each
--- `{ key, itemKey, from, to, qty, stacks?, localKey | taskUid }`, where `qty` is how
--- many that row moves in all: a rule's route, or what a plan task still wants
--- (`BBB:MoveProgress`), and `stacks` how many stacks the row said that was (display
--- only).
--- `context.onResult(answer)` hears the click's own answer (the first stack's
--- commit), `context.onStep(state)` each stack issued and settled, and
--- `context.onEnd(state)` the run's end: `status` "done" or "stopped", and a stop's
--- `reason` word and `diff`.
function BBB:MoveRunBindCommit(button, context)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = startRun(BBB, context)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

--- The run, as it stands: nil before the first one, then its last state — `status`
--- ("running", "stopping", "done", "stopped"), how many stacks and items moved, the
--- step it is on, and a stop's reason and difference.
function BBB:MoveRunState()
    return runSnapshot()
end

--- The player's own Stop. The stack already with the game still lands and is
--- recorded; nothing after it is issued. Answers whether there was a run to stop.
function BBB:MoveRunStop()
    if run == nil or run.status ~= "running" then return false end
    if run.current == nil then return endRun("stopped", "player_stopped") end
    run.status = "stopping"
    return true
end

-- The run's observation: the handler its private frame calls, and nothing else
-- calls it. It settles the stack in flight once the client has reported it, and only
-- then — while a click began this run and nothing has stopped it — prepares and
-- commits the next. A file-local, so no other file can reach it: the suite drives it
-- exactly as the client does, by firing the events.
observeRun = function(self, event)
    if not runLive() then return false end
    observeSettle(event)
    -- A shut bank is remembered: the stack in flight can no longer be read back out
    -- of it, and the sentence the run ends on is "open your bank", not "unknown".
    if event == "BANKFRAME_CLOSED" then run.bankClosed = true end
    -- The client reports a stack's LOCK inside the very call that moved it: an event
    -- heard while the run is issuing is its own move starting, never a settle.
    if runIssuing then return false end
    -- A STACK'S REPORT IS THE END OF ITS OWN SWEEP: BAG_UPDATE_DELAYED, with every
    -- slot that stack touched unlocked again. A stack issued from inside one sweep's
    -- events is followed, in that same dispatch, by the rest of the sweep that
    -- reported the stack BEFORE it — the other unlocks, the bag updates, the closing
    -- BAG_UPDATE_DELAYED. Read as this stack's report they would settle a move the
    -- server has not answered, which is the pipelining defect in another shape. The
    -- lock cell is what tells them apart: the client holds this stack's own slots
    -- locked until the server has answered for them, so a sweep's end that finds
    -- them still locked is somebody else's, and the run waits for its own.
    if run.current ~= nil then
        if event == "BAG_UPDATE_DELAYED" and locksCleared() then run.reported = true end
        -- The run's own reading is the one it settles on, and the settle wait is told
        -- so, since another listener may have marked it off the previous sweep.
        if run.reported and settle ~= nil then settle.reported = true end
    end
    -- Combat ends the run: nothing more is issued, and the stack already with the
    -- game is still settled and counted below.
    if event == "PLAYER_REGEN_DISABLED" or inCombat() then
        if run.status ~= "stopping" then
            run.status = "stopping"
            run.reason = "in_combat"
        end
        if run.current == nil then return endRun("stopped", run.reason) end
    end
    local current = run.current
    if current ~= nil then
        if not run.reported and not settleDone(self) then return false end
        if not run.reported and settle ~= nil and not settle.timedOut then return false end
        run.current = nil
        local outcome, detail = self:MoveSettleOutcome(current)
        local moved = math.max(0, math.floor(tonumber(detail and detail.moved) or 0))
        if outcome ~= "confirmed" then
            if run.bankClosed then return endRun("stopped", "house_closed") end
            return endRun("stopped", outcome == "failed" and "client_refused" or "unknown")
        end
        local step = run.steps[run.index]
        run.moved = run.moved + moved
        run.stacks = run.stacks + 1
        -- A rule's route and a plan task's alike run until they want nothing more:
        -- the site sends a plan task as one route over as many stacks as it takes.
        step.remaining = math.max(0, step.remaining - moved)
        if step.remaining <= 0 then
            run.completed = run.completed + 1
            run.index = run.index + 1
        end
        tell(run.onStep, runSnapshot())
    end
    if run.status == "stopping" then
        return endRun("stopped", run.reason or "player_stopped")
    end
    if run.index > #run.steps then return endRun("done") end
    -- A shut bank ends the run before anything else is asked of it, with the
    -- sentence the step would have given.
    if event == "BANKFRAME_CLOSED" then return endRun("stopped", "house_closed") end
    issue(self)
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
    -- A plan task's running total, and whether this stack is the one that reached it
    -- (the progress block above). The wire keeps `progress_qty = max(stored,
    -- reported)`, so a stack reports the TOTAL after it rather than its own size: two
    -- stacks of 20 reported as "20" and "20" would leave the site at 20. A record with
    -- no route (one built before the route existed) completes on its one stack.
    local reached = outcome == "confirmed"
    local wanted = math.floor(tonumber(prepared.requestedQty) or 0)
    if outcome == "confirmed" and planOrigin(prepared) and wanted > 0 then
        local before, total = recordMoved(self, prepared, moved)
        reached = before < wanted and total >= wanted
        prepared.progress = { qty = total, requestedQty = wanted }
        details.payload.progress.qty = total
    elseif outcome == "failed" and planOrigin(prepared) then
        -- Both places read exactly as they did and the client answered: the stack
        -- never moved, so it no longer counts against its route. An `unknown` keeps
        -- it pending (the progress block above).
        dropPending(self, prepared)
    end
    planReceipt(self, prepared, "action_result_observed", details)
    -- ONCE, on the stack that reached the task's quantity: a stack short of it is
    -- progress, and one after it is not a second completion.
    if reached then
        planReceipt(self, prepared, "task_completed", {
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

--- What a plan move task has moved and what it asks for: `{ qty, requestedQty }`, or
--- nil for a task the resident plan does not carry. `qty` counts a stack still in
--- flight or whose settle was lost, as the route itself does. A READ, and the move
--- list's source for how much of a task is still to move whether or not the bank is
--- open to prepare against.
function BBB:MoveProgress(taskUid)
    if type(taskUid) ~= "string" then return nil end
    self:MoveEnsureAdapter()
    local record = taskRecord(self, taskUid)
    if record == nil then return nil end
    local requested = nil
    local action = actionFor(self, taskUid)
    if type(action) == "table" then requested = wholeCount(action.qty) end
    if (requested == nil or requested == 0) and type(record.progress) == "table" then
        requested = wholeCount(record.progress.requestedQty)
    end
    return {
        qty = movedSoFar(taskUid, record.revision, record),
        requestedQty = requested or 0,
    }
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
            "your task list is out of date; reload once the desktop app has fetched a new one.")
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
            "your task list moves the same item both ways; none of it will be run.")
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
    -- The two words only a local move answers (`BBB.MOVE_LOCAL_REFUSALS`).
    rule_satisfied = function()
        return label("MOVE_REFUSAL_RULE_SATISFIED",
            "your bags already hold what this rule asks for.")
    end,
    run_active = function()
        return label("MOVE_REFUSAL_RUN_ACTIVE",
            "the move list is still working; let it finish or press Stop.")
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
