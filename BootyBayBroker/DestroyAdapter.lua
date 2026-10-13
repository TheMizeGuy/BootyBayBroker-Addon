-- DestroyAdapter.lua — the destroy family's write half: one player-confirmed cast
-- that mills, prospects or disenchants one stack, the eligibility ladder that
-- precedes it, and the bag diff that is the only evidence it happened.
--
-- WHAT THIS FILE IS. `Logistics.lua` reads the plan's `destroy` tasks and renders
-- them; this file is what turns ONE of those rows into ONE client call, and it is
-- the only place in this addon that names the container use. It registers the
-- `destroy` entry of `Actions.lua`'s adapter registry and answers the eight fields
-- that contract declares. It builds no frame a player sees, owns no section, and
-- renders nothing: the surface asks, this answers.
--
-- ── WHY THIS FAMILY IS DIFFERENT FROM EVERY OTHER ONE ───────────────────────
--
-- It is the only IRREVERSIBLE family in the program and the least documented one:
-- the capability matrix's destroy section is wholly hypothesis-grade, and the
-- milling article carries no API content at all. So there are two candidate
-- mechanics rather than one, neither is asserted, and the choice between them is
-- made at CALL TIME by `type(f) == "function"` — never by the flavor, which is a
-- rule a test in `test_destroy_adapter.lua` enforces over this file's own source.
--
--   craft_target   `C_TradeSkillUI.CraftSalvage(spellId, 1, itemTarget)` where the
--                  target is an `ItemLocation` naming a bag slot — the item-targeted
--                  call the generated docs publish on live and forever. Offered ONLY
--                  for a spell whose `GetRecipeSchematic(spellId, false).recipeType`
--                  is `Enum.TradeskillRecipeType.Salvage`: a disenchant is a spell,
--                  not a recipe, and `CraftRecipe` cannot target an item at all (its
--                  fourth argument is a recipe LEVEL). One confirmed call.
--   cast_then_use  the PLAYER casts their own spell (this file never casts one),
--                  and only then may the container use name the target slot.
--
-- ── THE MOST DANGEROUS LINE IN THE DOMAIN ───────────────────────────────────
--
-- `UseContainerItem`'s meaning is CONDITIONAL on a pending targeting cursor. With
-- a milling cast pending it targets the stack and mills it; with nothing pending
-- it is the ordinary "use this item" — on an equippable it EQUIPS AND SOULBINDS,
-- on a consumable it consumes. The destroy candidate set is exactly "equippable
-- green or better ⇒ disenchant", which is the item class where a mis-sequenced
-- click destroys a bind-on-equip item's auction value irreversibly, on an action
-- the surface said would disenchant it.
--
-- So `SpellIsTargeting()` is a HARD precondition, checked immediately before the
-- call and never cached:
--   * it answers false ⇒ `no_pending_cast`, zero container calls, and the surface
--     renders "cast <spell> first";
--   * the call is ABSENT ⇒ `cast_then_use` is UNAVAILABLE. An unreadable
--     precondition is not a satisfied one, so the family falls through to fully
--     manual rather than to an optimistic call.
-- And it is not enough on its own: it says A cursor is pending, not whose, and with
-- another spell's cursor up (an enchanting scroll, another profession's spell) the
-- container use lands THAT spell on the slot. So the pending spell must be this
-- destroy's own, by `C_Spell.IsCurrentSpell` — anything else is `no_pending_cast`
-- with zero container calls, and a client with no such reader has no model B.
--
-- Fully manual is the EXPECTED v1 outcome rather than the exception: the container
-- use is reserved to secure code on every supported client, the two documented
-- forwards for it are a secure action button and a slash command, and this program
-- ships neither. The family therefore declares `player-executes` as its default
-- mechanism and the first player-confirmed attempt is what reports the truth,
-- visibly and with a receipt.
--
-- ── ONE CONFIRMATION IS ONE CAST ────────────────────────────────────────────
--
-- The cast count is pinned at one and stays one even where a client would batch:
-- five irreversible destroys on one confirmation is not the boundary this product
-- ships. A task's `qty` spans several casts, so each cast is its own confirmation
-- and the remainder renders as progress. Nothing here schedules the next one — the
-- file registers no timer and creates no `OnUpdate`, and its one event listener
-- clears flags and performs nothing, which is what makes "no timer invokes the next
-- action" a property of the code's shape rather than a promise.
--
-- ── THE VALUE GUARD ─────────────────────────────────────────────────────────
--
-- The plan carries the task's own `inputValueCopper`, `outputValueCopper`, signed
-- `marginCopper` and `confirmClass`, each an attributed money leaf. This file
-- re-reads all four and renders them BEFORE the click on a raised confirm class; a
-- negative margin BLOCKS, because a destroy the plan's own arithmetic says loses
-- money is a plan that disagrees with its own compile guard. An UNKNOWN margin is
-- not a negative one and not a zero: a destroy with no yield data ships its margin
-- in the wire's absence arm, the confirmation says so in words, and the player
-- decides.
--
-- ── WHAT THIS FILE DELIBERATELY DOES NOT DO ─────────────────────────────────
--
-- It never answers, dismisses or hides Blizzard's own confirmation: if a popup
-- appears the adapter waits for the player and reads the outcome from the bags. It
-- never casts a spell — the cast is the player's own hardware event, and naming it
-- here would make one press drive two protected steps. It names no other family's
-- calls: the pickup pair belongs to `MoveAdapter.lua`, the send to
-- `MailAdapter.lua`, the merchant calls to the vendor adapter. And it revalidates
-- no server-side protection: those are a compile-time exclusion carried as the
-- task's ABSENCE, so an excluded item has no row here to refuse.
--
-- CLIENT SURFACE: the container read pair, `SpellIsTargeting`,
-- `C_Spell.IsCurrentSpell` (the older `IsCurrentSpell` as its fallback),
-- `C_SpellBook.IsSpellInSpellBook` (the deprecated `IsSpellKnown` as its fallback),
-- `ItemLocation`, `C_TradeSkillUI.CraftSalvage` and `GetRecipeSchematic`,
-- `Enum.TradeskillRecipeType`, the container use and
-- `InCombatLockdown` — every one feature-detected at CALL time and every call
-- `pcall`ed, because this file runs from a click handler the client does not wrap.
-- The player's own spellcast events beside the bag sweep, each read past
-- `issecretvalue`: `UNIT_SPELLCAST_SUCCEEDED`, the guided row's evidence of the
-- player's own cast, and the start and stop events that end an attempted cast the
-- client stopped without waiting out the settle ceiling.
-- Nothing here branches on the flavor: a mechanic this client cannot resolve is
-- refused by callability.

local ADDON_NAME, BBB = ...

local label = BBB.LocaleLabel

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Each is `X or default` so a test can pin it and so a build that loads this file
-- twice keeps the first value (Constants.lua's stored-number rule).

-- How long a settle wait may stand before the adapter stops waiting for a client
-- that never reported. Long enough for a slow realm, short enough that a player
-- whose client went quiet is not left holding a dead button.
BBB.DESTROY_SETTLE_SECONDS = BBB.DESTROY_SETTLE_SECONDS or 10

-- How long a guided hand-off's reading of the bags stands without being renewed
-- (`BBB:DestroyGuidedArm`). The surface renews it on every paint where nothing has
-- moved, so this bounds the time a reading can go unlooked-at; past it the reading
-- counts nothing and the next paint takes a fresh one.
BBB.DESTROY_GUIDED_SECONDS = BBB.DESTROY_GUIDED_SECONDS or 600

-- How many container slots one bag walk may read. Five bags of 36 is well inside
-- it; the ceiling exists so a poisoned slot-count global is a refused walk rather
-- than a frozen client, which is the hazard Containers.lua's own bounds block
-- already states.
BBB.DESTROY_MAX_SLOTS_SCANNED = BBB.DESTROY_MAX_SLOTS_SCANNED or 4096

-- The cast count, pinned at one. It is a named constant rather than a literal at
-- the call so that a grep answers the question the capability matrix leaves open:
-- whether ONE player action may drive several irreversible casts. It may not, on
-- any client, however many the client would accept.
local DESTROY_NUM_CASTS = 1

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Published as ARRAYS because the surfaces iterate them, which is the rule every
-- other vocabulary in this program follows: a membership table alone gives a
-- readout nothing to walk.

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
    -- The player's own suppression and the plan's own arithmetic.
    "locally_ignored", "negative_margin",
    -- The attempt.
    "destroy_in_flight", "revalidation_diff", "action_forbidden", "action_blocked",
    "call_refused_unattributed",
}

local REFUSAL_SET = {}
for _, reason in ipairs(BBB.DESTROY_REFUSALS) do REFUSAL_SET[reason] = true end

-- The wire word each refusal is REPORTED as, on the `tasks` lane's closed
-- `task_blocked` vocabulary. Declared as data rather than resolved at each
-- emission site because the vocabulary is closed and this addon does not own it: a
-- token the receipt lane cannot store is a refusal the site never sees.
--
-- TWO ROWS ARE NOT THE IDENTITY MAP, and each is a deliberate reading of a word
-- the shipped vocabulary does not carry:
--   * `negative_margin` -> `plan_inconsistent`. The compiler's own value guard
--     refuses a negative-margin candidate, so one that arrived here is a plan that
--     disagrees with the arithmetic that produced it.
--   * `destroy_in_flight` -> `throttled`. One destroy is in flight at a time, and
--     the second click is refused locally rather than lost inside the client.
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
    -- Unreachable today: every call site passes a literal from the set. It exists
    -- for the edit that adds a refusal and forgets the vocabulary, because a token
    -- no surface can map renders as nothing — the player is told the click did not
    -- happen without being told why.
    if not REFUSAL_SET[reason] then reason = "client_refused" end
    return nil, reason, detail
end

local function field(key, was, now, kind)
    return { key = key, was = was, now = now, kind = kind or "text" }
end

local function diffFor(reason, fields)
    return { reason = DIFF_OF_REFUSAL[reason] or "revalidation_raised", fields = fields or {} }
end

-- Whether a protected call is legal right now. An ABSENT predicate reads as IN
-- COMBAT, which is the fail-closed half: guessing "out of combat" would run a call
-- the client refuses, mid-fight, with nothing to say so. `Actions.lua` and
-- `Bridge.lua`'s own gate read the same absence the same way.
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

-- ── The container surface, selected by callability ──────────────────────────
--
-- Two generations, one shape, and NOTHING here branches on the flavor: a client
-- publishing neither read pair has no destroy family at all, which is what
-- `describe` reports. THE READ PAIR ONLY — the call that consumes a stack is
-- resolved inside `commit` and is named nowhere else in this file, which is the
-- shipped movement guard's own rule and the reason an idle panel, a dry run and a
-- revalidation cannot reach it even by mistake.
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
    n = boundedInt(n, 0, BBB.DESTROY_MAX_SLOTS_SCANNED)
    return n or 0
end

-- One slot, normalized across the two generations.
--
-- TWO ANSWERS, deliberately, and they are answers to two different questions. The
-- parsed link is the VARIANT key and is what names the exact stack a confirmation
-- was armed against; `itemId` is the base id the bag DIFF counts, because a diff
-- counts stacks and a base id is the right key for counting.
--
-- The key is `Containers.lua`'s parser and NOTHING ELSE — never the struct's own
-- `itemID` field, which is variant-blind. That file's header states the contract
-- and every sibling honours it (MoveAdapter.lua:306, VendorAdapter.lua:328): what
-- MOVES, SELLS or DESTROYS a specific stack needs the variant, and there a guessed
-- one is not a smaller answer but a wrong one. An unreadable link therefore leaves
-- `key = nil` and the slot matches no task at all. Filling it in from `itemID`
-- would key a NEGATIVE field 7 (a Classic random property) or a bonus-id list to
-- the bare base item, and this is the family where anchoring on that stack
-- disenchants a suffixed green the plan never named, priced against the plain
-- item's own `inputValueCopper`, with nothing to give back.
local function readSlot(api, bag, slot)
    local count, locked, link, itemId
    if api.struct then
        local ok, info = pcall(api.info, bag, slot)
        if not ok or type(info) ~= "table" then return nil end
        count, locked, link, itemId =
            info.stackCount, info.isLocked, info.hyperlink, info.itemID
    else
        -- The pre-10.0 tuple: texture, itemCount, locked, quality, readable,
        -- lootable, itemLink, isFiltered, noValue, itemID, isBound. A Classic
        -- adapter reads it positionally or not at all.
        local ok, texture, itemCount, isLocked, _, _, _, hyperlink, _, _, id =
            pcall(api.info, bag, slot)
        if not ok or texture == nil then return nil end
        count, locked, link, itemId = itemCount, isLocked, hyperlink, id
    end
    local parsed, variant, representable = BBB.Containers.ParseItemLink(link)
    local key = nil
    if parsed ~= nil and representable then
        key = variant and ("i:" .. parsed .. ":" .. variant) or ("i:" .. parsed)
    end
    return {
        bag = bag,
        slot = slot,
        count = math.max(0, math.floor(tonumber(count) or 0)),
        locked = locked and true or false,
        key = key,
        readable = parsed ~= nil and representable,
        itemId = tonumber(parsed) or tonumber(itemId),
    }
end

-- The base item id inside an `i:<id>[:<variant>]` key, or nil. Read so a slot the
-- parser could not name can be told apart from an ABSENT one: "your client will
-- not say what is in that slot" and "that item is not in your bags" are different
-- sentences with different fixes, and sending a player to look for a stack that is
-- sitting in front of them is the wrong one.
local function keyItemId(key)
    if type(key) ~= "string" then return nil end
    return tonumber(key:match("^i:(%d+)"))
end

-- The bags a destroy reaches, and nothing else: a destroy operates over the
-- carried containers alone, which is what the compiler emits candidates over.
--
-- Derived HERE rather than borrowed from `Locations.lua` for a coverage reason
-- rather than a design one: a capture on that file's locals would be nil on a build
-- whose `Locations.lua` did not load while this adapter did. Every bound is
-- `Containers.lua`'s, so the two cannot disagree about how wide a walk may be.
local function carriedContainers()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, count do bags[#bags + 1] = i end
    if containers.hasReagentBag() then
        -- THE TYPE at both depths. `Enum` is an ordinary global any addon in the
        -- chain can assign, and `_G.Enum and _G.Enum.BagIndex` reaches the index for
        -- every truthy value it can hold — where it raises, out of the walk this
        -- adapter's stack search starts from. Containers.lua's bankWalk states the
        -- same rule; the fallback below is what an absent enum already took.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and containers.containerIndex(bagIndex.ReagentBag)
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

-- The best stack for `key`: the largest one that can satisfy a whole cast on its
-- own. ONE confirmation is ONE cast on ONE slot, so a stack short of `minStack` is
-- refused rather than combined behind the player's back — and `seen` carries the
-- largest matching stack whatever its count, so the refusal can name the numbers
-- and offer the combine instead of saying "not there".
--
-- `unreadable` is the fourth answer and it is never a candidate: the largest stack
-- of the same BASE item whose link this build could not name. It exists so an
-- unnameable stack can be REPORTED rather than either destroyed as if it were the
-- plain item or reported absent while it sits in the bags — the same three-way
-- split VendorAdapter.lua's own anchor makes.
local function anchorSlot(api, containers, key, minStack, itemId)
    local best, seen, spare, unreadable = nil, nil, nil, nil
    for _, bag in ipairs(containers) do
        local slots = slotCount(api, bag)
        for slot = 1, slots do
            local record = readSlot(api, bag, slot)
            if record and record.key == key and record.count > 0 then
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
    return best, seen, spare, unreadable
end

-- How many of the base item the carried bags hold. The bag-diff verification's two
-- readings, and the only arithmetic this file does over the player's stock.
local function carriedCount(api, containers, itemId)
    local total = 0
    for _, bag in ipairs(containers) do
        local slots = slotCount(api, bag)
        for slot = 1, slots do
            local record = readSlot(api, bag, slot)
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
local function targetCount(api, source)
    if type(source) ~= "table" or source.bag == nil or source.slot == nil then return nil end
    local live = readSlot(api, source.bag, source.slot)
    if live == nil then return 0 end
    if live.key ~= nil then return live.key == source.key and live.count or 0 end
    return live.itemId == source.itemId and live.count or 0
end

-- ── The two mechanics, selected by callability ──────────────────────────────

-- Model A, for ONE spell: the salvage call, the item location that names its
-- target, and the client's own word that this spell IS a salvage recipe. Every
-- piece is needed. The call performs the destroy and the location is its target,
-- so a client with one and not the other has no craft route; and the schematic is
-- what separates a salvage recipe from a spell — milling, prospecting and
-- disenchant spell ids are not tradeskill recipes, and handing one to the salvage
-- call is a destroy that never happens.
--
-- `CraftRecipe` is deliberately NOT a route. On live and forever its fourth
-- argument is `recipeLevel` (a luaIndex), so the ItemLocation this family once
-- passed there either raised or was ignored, and the commit then answered `ok` for
-- a destroy that never happened.
--
-- The recipe type is read off `Enum.TradeskillRecipeType.Salvage` at call time and
-- never assumed: a client that publishes the call but not the enumeration has not
-- told us which number means salvage.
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

-- Model B's precondition getter, and the whole reason model B is expressible at
-- all. Its ABSENCE makes the model unavailable rather than optimistic: the
-- container use means "destroy this" only while a cast is pending, and a client
-- that cannot be asked has not answered yes.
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
    return value and true or false
end

-- Model B's SECOND precondition: WHOSE cursor is pending. `SpellIsTargeting` says a
-- cursor is up, not which spell raised it, and with an enchanting scroll's cursor (or
-- another profession's spell) pending the container use lands THAT spell on the slot
-- — the green the surface said it would disenchant gets enchanted and bound instead.
-- `C_Spell.IsCurrentSpell` ("currently being cast or is queued to be cast") is
-- documented on every client tree this addon ships for; the older global stands in
-- where only it exists. Its absence makes model B unavailable, for the reason the
-- first precondition's does.
local function currentSpellGetter()
    local ns = _G.C_Spell
    if type(ns) == "table" and callable(ns.IsCurrentSpell) then return ns.IsCurrentSpell end
    local f = _G.IsCurrentSpell
    if callable(f) then return f end
    return nil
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
    return value and true or false
end

-- The mechanic this client offers for `spellId`, or nil plus `mechanic_unavailable`.
--
-- Selected by callability at CALL time and never by the flavor: a test over this
-- file's source fails a flavor-keyed branch outright, because a flavor table is a
-- claim about clients nobody ran this on. The mechanic is a member of
-- `BBB.DESTROY_MECHANICS`, and the refusal beside it is `mechanic_unavailable`.
--
-- PER SPELL, because the craft route is: whether a spell id names a salvage recipe
-- is the client's answer about that id. Asked with no spell, only the cast route
-- can be answered.
function BBB:DestroyMechanic(spellId)
    if salvageApi(spellId) ~= nil then return "craft_target" end
    if pendingCastGetter() ~= nil and currentSpellGetter() ~= nil
        and containerApi() ~= nil then
        return "cast_then_use"
    end
    return nil, "mechanic_unavailable"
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
    if family ~= "destroy" then return nil, "validation_failed" end
    return action
end

-- The task record itself, for its revision and its plan-side progress.
local function taskRecord(self, uid)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    for i = 1, #tasks do
        if tasks[i].taskUid == uid then return tasks[i] end
    end
    return nil
end

-- ── What a task has already destroyed, kept across a reload ─────────────────
--
-- A task's `qty` spans several casts, and what they destroyed is counted here. The
-- count was a file-local for the session, and the plan resident after a /reload is
-- the SAME plan, its own progress fixed until the site recompiles: "mill 5 herbs",
-- milled and reloaded, read "0 of 5" and was offered at full quantity again — a
-- destructive action presented as work still to do. So it is PERSISTED the way
-- `VendorAdapter.lua`'s buy arm and `CraftAdapter.lua` persist theirs, and what counts
-- is the larger of the plan's own `progress.qty` (what the server has receipts for)
-- and this record (what the plan cannot know yet) — never their sum, which counted a
-- recompiled plan's progress twice.
--
-- The PER-CHARACTER file, because the casts are this character's. One entry per
-- task, reset by a new revision, and bounded by the resident plan: an entry whose
-- task the plan no longer carries is dropped on the next write.
local PROGRESS_SV_GLOBAL = "BootyBayBrokerCharDB"

local function progressStore(create)
    local db = rawget(_G, PROGRESS_SV_GLOBAL)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[PROGRESS_SV_GLOBAL] = db
    end
    local store = db.destroyProgress
    if type(store) ~= "table" then
        if not create then return nil end
        store = {}
        db.destroyProgress = store
    end
    return store
end

-- What counts against a task: this character's own record under the task's
-- revision, or the plan's own count where that is larger.
local function destroyedSoFar(uid, record)
    local revision = type(record) == "table" and record.revision or nil
    local done = 0
    local store = progressStore(false)
    local entry = store and store[uid] or nil
    if type(entry) == "table" and entry.revision == revision then
        done = boundedInt(entry.qty, 0, 1000000) or 0
    end
    local progress = type(record) == "table" and record.progress or nil
    local planned = type(progress) == "table" and boundedInt(progress.qty, 0, 1000000) or 0
    if planned > done then done = planned end
    return done
end

-- Book `qty` more against a task and answer its new running total.
local function recordDestroyed(self, uid, qty)
    local record = taskRecord(self, uid)
    local total = destroyedSoFar(uid, record) + qty
    local store = progressStore(true)
    if store == nil then return total end
    store[uid] = { revision = type(record) == "table" and record.revision or nil, qty = total }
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
    return total
end

-- The player's own "skip always" list, read through a feature-detected accessor so
-- the story that lands `/bbb logistics ignored` changes nothing here.
local function locallyIgnored(self, action)
    if not callable(self.LogisticsIgnored) then return false end
    local ok, ignored = pcall(self.LogisticsIgnored, self, action.itemKey)
    return ok and ignored == true
end

-- Whether the spellbook says this character can perform the mechanic. The read is
-- feature-detected and hypothesis-grade: a client that answers FALSE has told us
-- the cast cannot happen, and one that publishes no reader has told us nothing —
-- refusing on absence would disable the family for a fact nobody established, so
-- the record carries `unknown` and the first attempt reports the truth.
--
-- THE NAMESPACE FIRST. `IsSpellKnown` is a deprecation shim on every client
-- (Deprecated_SpellBook.lua, loaded only while the `loadDeprecationFallbacks` CVar
-- is on and due to go "at the next expansion") that forwards to
-- `C_SpellBook.IsSpellInSpellBook(id, Enum.SpellBookSpellBank.Player, false)` —
-- which Retail, Forever, MoP, Era and Anniversary all publish. That call is asked
-- with the shim's own arguments, and the global stays as the fallback for a client
-- that publishes only it.
-- @return string `known` | `unlearned` | `unknown`
local function spellKnown(spellId)
    local book = _G.C_SpellBook
    local enum = _G.Enum
    local banks = type(enum) == "table" and enum.SpellBookSpellBank or nil
    local player = type(banks) == "table" and banks.Player or nil
    if type(book) == "table" and callable(book.IsSpellInSpellBook) and player ~= nil then
        local ok, value = pcall(book.IsSpellInSpellBook, spellId, player, false)
        if ok and value ~= nil then return value and "known" or "unlearned" end
    end
    local f = _G.IsSpellKnown
    if not callable(f) then return "unknown" end
    local ok, value = pcall(f, spellId)
    if not ok or value == nil then return "unknown" end
    return value and "known" or "unlearned"
end

-- ── The money leaves, read once and rendered as they arrived ────────────────
--
-- A money leaf is either an attributed figure or the wire's absence arm carrying a
-- closed reason. Both are first class here: an unknown value is rendered as
-- unknown, never as a zero, which is the one substitution a destroy confirmation
-- must never make.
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
-- All three are per SESSION and none is saved: a saved selection would let
-- yesterday's numbers be confirmed by today's click, and a saved latch would make
-- a client's one refusal permanent across a patch that lifted it. What a task has
-- destroyed is the one fact that IS saved (the progress block above).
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

--- Whether this client has refused the destroy family in this session.
function BBB:DestroyLatched()
    return latched
end

--- Clear the latch. The "try the button again" affordance, and nothing else.
function BBB:DestroyClearLatch()
    latched = false
    return true
end

local function latch(self, reason)
    latched = true
    if callable(self.DegradeActionMechanism) then
        pcall(self.DegradeActionMechanism, self, "destroy", reason)
    end
end

-- The spell of the destroy standing now, in flight or selected, or nil.
local function standingSpell()
    local prepared = (flight ~= nil and flight.prepared)
        or (selection ~= nil and selection.prepared) or nil
    return type(prepared) == "table" and prepared.spellId or nil
end

-- The listener. ARMED ONLY WHILE SOMETHING IS SELECTED OR IN FLIGHT, on a PRIVATE
-- UNNAMED frame: `Bags.lua` and the location sweep already consume
-- `BAG_UPDATE_DELAYED` through the shared fan-out, and AceEvent binds ONE callback
-- per (addon, event) — so a fan-out registration here would silently replace
-- whichever module registered first, and the failure would be another lane going
-- quiet rather than anything visible on this one.
--
-- THE HANDLER CLEARS FLAGS AND DOES NOTHING ELSE. It performs no call, arms
-- nothing and never reaches the commit: the whole reason the wait exists is that
-- the NEXT cast is the player's decision.
local function onListenEvent(_frame, event, unit, castGuid, spellId)
    if event == SETTLE_EVENT then
        if flight == nil then return end
        -- A closing sweep is THIS cast's report only once the stack it was aimed at
        -- has moved. Any other bag activity closes a sweep of its own, and one heard
        -- mid-cast read the stack untouched, closed the flight as `failed`, and left
        -- the cast that then completed uncounted, so the task offered the same
        -- irreversible destroy again. The TARGETED slot, never the item's total: five
        -- more of the same herb out of the bank or the mail mid-cast move the total
        -- and not the stack, and read by the total they closed the flight uncounted
        -- all the same. A cast that never moves the stack closes on the client's word
        -- that it stopped (the stop events below) or, failing that, on the settle
        -- wait's own timeout, as `unknown`. A flight this file cannot read the bags
        -- for has only the sweep to go on, as before.
        local prepared = flight.prepared
        local source = type(prepared) == "table" and prepared.source or nil
        local api = containerApi()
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
        playerCasts[spell] = { seq = castSeq, at = serverNow(BBB) }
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

-- Read-time expiry, exactly as the plan window and the registry's arm window are
-- read: the wait ends when the client reported, or when it has stood long enough
-- that a client which never reports is not holding the button hostage.
local function settleDone(self)
    if flight == nil then return true end
    if flight.reported or flight.aborted then return true end
    local now = serverNow(self)
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.DESTROY_SETTLE_SECONDS, 10)))
    if now ~= nil and flight.at ~= nil and now - flight.at >= ceiling then
        flight.timedOut = true
        return true
    end
    return false
end

-- Whether a confirmation may be armed right now.
--
-- An outstanding flight blocks the next one whether or not it has settled, and
-- that is deliberate: the surface has to CLOSE it — read the bag diff, record the
-- result — before another cast is offered, because two casts sharing one
-- observation window would have one bag reading between them and no way to say
-- which of them moved it.
--
-- Answers whether a confirmation is armable, and where it is not the reason word
-- `destroy_in_flight`.
function BBB:DestroyArmable()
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

local function receipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

local function blockedReceipt(self, uid, revision, reason)
    local state = planState(self)
    if state == nil or uid == nil then return false end
    -- The revision is REQUIRED on a task-level row and the refusal paths that run
    -- before a record exists do not carry one, so it is resolved here rather than
    -- at four call sites: a receipt refused for a missing field is a diagnostic the
    -- site never sees, which is the silence the whole lane exists to prevent.
    if revision == nil then
        local record = taskRecord(self, uid)
        revision = record and record.revision or nil
    end
    return receipt(self, "task_blocked", {
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        taskUid = uid,
        taskRevision = revision,
        reasonCode = BBB.DESTROY_WIRE_REASONS[reason] or "validation_failed",
    })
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
    if containerApi() == nil then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    -- A client offering NEITHER mechanic still has a destroy SECTION — the rows
    -- list, the values render and the player performs the cast themselves — so the
    -- family stays available and the per-item refusal is what names the gap.
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── The eligibility ladder ──────────────────────────────────────────────────
--
-- ONE function, called by `prepare` to build the record a surface renders and by
-- `commit` to re-derive it inside the click. Two implementations of "the same
-- checks" is how a confirmed destroy comes to have been validated against
-- something the click never re-read — and this is the family where that costs an
-- item nobody can give back.
local function revalidate(self, uid, previous)
    local action, reason = actionFor(self, uid)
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

    local api = containerApi()
    if api == nil then return refuse("adapter_unsupported") end
    local containers = carriedContainers()
    local minStack = boundedInt(action.minStack, 1, 1000) or 1

    -- What the task still wants, before any stack is read (the progress block above).
    -- A task destroyed in full is not offered again: the plan resident until the next
    -- sync still lists it, and that plan is what is out of date.
    local record = taskRecord(self, uid)
    local requested = boundedInt(action.qty, 1, 1000000) or minStack
    local done = destroyedSoFar(uid, record)
    if done >= requested then return refuse("plan_stale", diffFor("plan_stale")) end

    -- The stack, at the SLOT the confirmation was armed against where there is one.
    -- That order matters: the task's item may still exist elsewhere in the bags
    -- while the slot the player was SHOWN now holds something else, and destroying
    -- the other stack is not what they confirmed. Searching first would report that
    -- as "not there" or, worse, silently substitute a neighbour.
    local source
    if previous and previous.source then
        local live = readSlot(api, previous.source.bag, previous.source.slot)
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
        local found, seen, spare, unreadable = anchorSlot(api, containers,
            action.itemKey, minStack, keyItemId(action.itemKey))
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
            -- The stack is there and it is unsplit rather than missing, so the
            -- refusal carries the FIX: an in-bags combine the player performs
            -- through the same confirmed path, with the destroy re-armed behind it.
            local diff = diffFor("min_stack_short", {
                field("qty", minStack, seen.count, "qty"),
            })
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
    local armable = self:DestroyArmable()
    if not armable then return "throttled" end

    local resolved, reason = revalidate(self, uid, nil)
    if resolved == nil then
        if reason == "plan_stale" then return "revalidation_diff" end
        if reason == "house_closed" then return "panel_not_opened" end
        if reason == "in_combat" then return "blocked_protection" end
        if reason == "locally_ignored" or reason == "negative_margin"
            or reason == "min_stack_short" or reason == "item_absent"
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
    local state = planState(self)
    local action = resolved.action
    local legend = resolved.legend
    return {
        taskUid = uid,
        taskRevision = resolved.record and resolved.record.revision or nil,
        planSequence = state and state.planSequence or nil,
        deviceRef = state and state.deviceRef or nil,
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

-- Everything a confirmation needs, and nothing it does not.
--
-- Reads only. Nothing here writes to the store, emits a receipt or touches a
-- protected call, so a surface may run it to decide whether to offer a button —
-- and `DestroyCommit` runs the same ladder AGAIN inside the click handler, which
-- is the whole point of a *final* revalidation.
--
-- The `request` is `{ taskUid }`. The answer is the prepared record, or the
-- refusal — a member of `BBB.DESTROY_REFUSALS` — and, where an input moved, the
-- diff in spec 01's closed shape.
function BBB:DestroyPrepare(request)
    local uid = type(request) == "table" and request.taskUid or request
    if type(uid) ~= "string" then return refuse("validation_failed") end
    local row = self:DestroyDescribe()
    if not row.available then
        return refuse(row.reason == "kill_switch_off" and "adapter_disabled"
            or "adapter_unsupported")
    end
    if inCombat() then return refuse("in_combat", diffFor("in_combat")) end
    local armable, armReason = self:DestroyArmable()
    if not armable then return refuse(armReason, diffFor(armReason)) end
    if latched then return refuse("adapter_unsupported", diffFor("adapter_unsupported")) end

    -- The receipt queue, asked BEFORE anything irreversible is offered. A queue
    -- full of rows the ladder cannot drop means the evidence for this destroy could
    -- not be kept — and an irreversible action whose evidence is lost is the one
    -- case where refusing to arm is strictly better than proceeding.
    --
    -- Through the collector's PEEK, which answers what the gate would and creates
    -- nothing: this is asked on every paint, and the gate's store walk mints the
    -- receipt store in the account file of an install that has recorded nothing.
    -- `commit` asks the gate itself inside the click, where the rows are written.
    local capacityOf = self.WorkflowReceiptCapacityPeek
    if not callable(capacityOf) then capacityOf = self.WorkflowReceiptCapacity end
    if callable(capacityOf) then
        local ok, capacity = pcall(capacityOf, self)
        if ok and type(capacity) == "table" and capacity.full == true then
            return refuse("throttled", diffFor("throttled"))
        end
    end

    -- A refusal here is ANSWERED, never recorded. The destroy surface asks this on
    -- every paint to decide whether to offer its press, so a receipt minted here was
    -- one `task_blocked` row per repaint for a task nobody pressed. The block a
    -- player's press ran into is recorded by the commit that met it
    -- (`commitRefusal`), which is where Move and Vendor record theirs.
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

-- The facts a confirmation renders, as data rather than as a sentence, so a
-- surface can lay them out and a test can assert what they say.
--
-- `needsValueConfirmation` is the raised confirm class: a high-value or
-- bind-unknown candidate has to NAME its input value and its expected margin
-- before the click, which is the decision the incumbent's destroying tab exists
-- to make and the one this family cannot undo afterwards.
--
-- The answer is one table: `{ confirmClass, inputValue, outputValue, margin,
-- marginKnown, needsValueConfirmation }`.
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
    return { qty = destroyedSoFar(taskUid, record), requestedQty = requested }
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
        "combine your stacks: %d of %d needed for one go",
        tonumber(step.have) or 0, tonumber(step.need) or 0)
end

-- ── commit: the one place a destroy call is reachable ───────────────────────

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared and prepared.taskUid or nil,
        prepared and prepared.taskRevision or nil, reason)
    return {
        ok = false,
        taskUid = prepared and prepared.taskUid or nil,
        casts = 0,
        mechanic = prepared and prepared.mechanic or nil,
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

-- THE ONE FUNCTION IN THIS FILE THAT NAMES A DESTROY CALL, and it is named `commit`
-- because that is the only frame the shipped movement guard admits a container use
-- in. Everything above prepares this call and everything below observes it.
--
-- The two mechanics are resolved HERE and nowhere else, for the reason every other
-- adapter resolves its write pair inside its own commit: an absent write is
-- reported by the first player-confirmed attempt, visibly and with a receipt,
-- rather than by a capability claim a read-only probe cannot make.
local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end
    -- The kill switches, first and every time. A family switched off between the
    -- arm and the click performs nothing, and the receipt says which switch it was.
    local row = self:DestroyDescribe()
    if not row.available then
        return commitRefusal(self, prepared,
            row.reason == "kill_switch_off" and "adapter_disabled" or "adapter_unsupported")
    end
    if latched then return commitRefusal(self, prepared, "adapter_unsupported") end
    if inCombat() then return commitRefusal(self, prepared, "in_combat") end
    local armable, armReason = self:DestroyArmable()
    if not armable then return commitRefusal(self, prepared, armReason) end

    -- The receipt queue, re-asked INSIDE the click. `DestroyPrepare` asks the same
    -- question before the button is offered, but the other lanes keep emitting
    -- rows and the queue can fill in the gap between the arm and the press — and
    -- an arm-time answer is not a click-time one. This is the only irreversible
    -- family: a destroy whose `action_attempted` and `action_result_observed`
    -- rows are dropped is an item gone with no evidence that it went, so the
    -- click refuses rather than performing it. CraftAdapter.lua:1550 re-asks the
    -- same question in its own commit for the same reason.
    if callable(self.WorkflowReceiptCapacity) then
        local okCapacity, capacity = pcall(self.WorkflowReceiptCapacity, self)
        if okCapacity and type(capacity) == "table" and capacity.full == true then
            return commitRefusal(self, prepared, "throttled")
        end
    end

    -- The confirmation the player was shown has to still be standing: an abort
    -- dropped it, and a click that arrived afterwards is confirming a screen that
    -- is no longer there.
    if selection == nil or selection.taskUid ~= prepared.taskUid then
        return commitRefusal(self, prepared, "revalidation_diff")
    end

    local resolved, reason, diff = revalidate(self, prepared.taskUid, prepared)
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end
    if resolved.mechanic ~= prepared.mechanic then
        return commitRefusal(self, prepared, "revalidation_diff")
    end
    -- The stack as the CLICK read it, the reading the cast's flight is measured from:
    -- the same slot and item the player was shown (the ladder just proved both), but
    -- a merge in between can have grown it, and measured from the arm-time count the
    -- first sweep would read that growth as the cast's own movement.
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

    -- The call's own answer is KEPT. A call that raised did not destroy anything,
    -- and discarding the raise is how a failed salvage opened the settle window and
    -- answered `ok = true, casts = 1` for a destroy that never happened.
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

-- Perform ONE cast. Reachable from a real `OnClick` and from nowhere else: no
-- timer, event handler or `OnUpdate` in this file reaches it, and the settle wait
-- exists precisely so the NEXT cast is the player's decision rather than a
-- consequence of this one.
--
-- Re-runs the whole eligibility ladder first and STOPS on any difference, with the
-- diff and zero client calls.
--
-- `prepared` is what `DestroyPrepare` answered; the result is
-- `{ ok, taskUid, casts, call, mechanic, refusal, guided }`.
function BBB:DestroyCommit(prepared)
    return commit(self, prepared)
end

-- ── The click that reaches it ───────────────────────────────────────────────

--- Bind a confirm control to this family's commit. The surface owns the button's
--- look and its arming; this file owns what its click DOES, because the file that
--- destroys a player's item is the file that must be reachable from the click that
--- destroyed it.
---
--- Bound to this file's own commit rather than through `BBB:CommitAction`, and that
--- is the family's declared mechanism rather than a shortcut: `destroy` ships
--- `player-executes`, so the registry's `ArmAction` refuses it by design and there
--- is no token to consume until the player takes the try-the-button affordance.
--- One click still performs one cast, because the flight — not an arm token — is
--- what holds the second one.
---
--- `context.prepared` is what `DestroyPrepare` answered. `context.onResult`, when
--- present, is handed the click's answer (`DestroyCommit`'s own table, refusal and
--- diff included): a client ignores what an OnClick returns, so without it a refused
--- destroy is a press that silently did nothing. A raise inside it is contained.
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
-- On guided manual (the shipped default) the player mills, prospects or disenchants
-- in the game's own UI and this list checks it happened. It checked the bags alone,
-- against a reading the row's prepare had taken and never retaken, so five herbs moved
-- to the bank completed "mill 5". A bag that shrank is not a destroy: the destroy's own
-- signal is the player's cast of the task's OWN spell, finished since the surface ARMED
-- the hand-off and within a settle window of the stack leaving, and then the stack
-- leaving by exactly one cast's count. A client that reports no such cast has given no
-- honest signal, and the answer there is `unknown`.

-- Read-time expiry. A client with no clock has no window to stand inside, so its
-- reading counts nothing rather than standing forever.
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
    if now == nil or cast.at == nil then return false end
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.DESTROY_SETTLE_SECONDS, 10)))
    return now - cast.at <= ceiling
end

--- Arm the guided hand-off on `prepared`: the reading of the bags the player's own
--- destroy is measured against, and the point after which a cast counts. The surface
--- calls it when it hands the row to the player and again on every paint after,
--- passing the record the standing hand-off is on as `standing` so it moves onto this
--- paint's reading. A standing hand-off whose bags have not moved is renewed (it loses
--- nothing); one whose bags HAVE moved is left for the observation that will judge
--- the move; a lapsed one is replaced. Answers whether one stands.
function BBB:DestroyGuidedArm(prepared, standing)
    if type(prepared) ~= "table" or prepared.attempted == true then return false end
    if type(standing) == "table" and standing ~= prepared
        and type(standing.handoff) == "table" then
        prepared.handoff = standing.handoff
    end
    local api = containerApi()
    local itemId = type(prepared.source) == "table" and prepared.source.itemId or nil
    if api == nil or itemId == nil then
        prepared.handoff = nil
        return false
    end
    -- The player's cast is only heard while the listener stands.
    listen()
    local carried = carriedCount(api, carriedContainers(), itemId)
    local handoff = prepared.handoff
    if type(handoff) == "table" and not handoffLapsed(self, handoff) then
        if handoff.carried == carried then handoff.at = serverNow(self) end
        return true
    end
    prepared.handoff = { carried = carried, at = serverNow(self), castSeq = castSeq }
    return true
end

-- ── observe: what the client actually did ───────────────────────────────────

-- The outcome of the cast `prepared` named, by BAG DIFF.
--
-- There is no documented "milling completed" event, and an interrupted destroy
-- fires the same delayed bag update a successful one does — so the only honest
-- way to tell them apart is to count the stack again. `unknown` is the answer
-- while the client is still settling, and it is not failure. The outcome is a
-- member of `BBB.DESTROY_OUTCOMES`, with the detail `{ destroyed, before, after }`
-- beside it.
--
-- TWO KINDS OF RECORD ARRIVE HERE. An ATTEMPTED one is the cast `commit` made from
-- the player's click, and the bag diff after it is its evidence. A GUIDED one was
-- never attempted, and its evidence is the guided hand-off above: the player's own
-- cast of the task's spell, then one cast's count leaving, against the reading the
-- surface armed. A reading this row cannot own (the window past, the stack moved with
-- no such cast) comes back marked `discard`, so the surface re-arms rather than
-- carries it.
function BBB:DestroyObserve(prepared)
    if type(prepared) ~= "table" then return "unknown" end
    local api = containerApi()
    if api == nil then return "unknown" end
    if not settleDone(self) then return "unknown" end
    local after = carriedCount(api, carriedContainers(), prepared.source and prepared.source.itemId)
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
    -- An attempted cast is measured at the stack it was aimed at, the reading its
    -- flight settles on: the item's total also moves for a bank withdrawal or a mail
    -- attachment taken mid-cast, and read by the total the cast that landed beside one
    -- counted nothing and was offered again.
    -- A record naming no counted stack (one `prepare` never built) has only the
    -- item's total to go on.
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
    local destroyed = math.max(0, math.floor((detail and detail.destroyed) or 0))
    -- Whether the task had been done before this cast, so a completion is recorded
    -- ONCE, on the cast that reached its quantity.
    local before = self:DestroyProgress(prepared.taskUid)
    if outcome == "confirmed" then recordDestroyed(self, prepared.taskUid, destroyed) end
    local progress = self:DestroyProgress(prepared.taskUid)
    local details = {
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        payload = { result = outcome, progress = { qty = progress and progress.qty or 0 } },
    }
    if outcome == "failed" then details.reasonCode = "interrupted" end
    receipt(self, "action_result_observed", details)
    -- A task completes when every cast it asked for is done, not when one is: the
    -- quantity bounds the work and the confirmation bounds the permission.
    if outcome == "confirmed" and progress ~= nil
        and progress.requestedQty > 0 and progress.qty >= progress.requestedQty
        and (before == nil or before.qty < progress.requestedQty) then
        receipt(self, "task_completed", {
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
        })
    end
    flight = nil
    selection = nil
    unlisten()
    return outcome, detail
end

-- ── The rendered words ──────────────────────────────────────────────────────
--
-- One sentence per refusal, each a one-line FUNCTION because `Locales\enUS.lua`
-- loads after this file: a label resolved at load is nil for the session. The
-- literal key sits beside its literal fallback at a resolver call, which is the
-- only shape `test_locales.lua`'s scanner reads.

local REFUSAL_TEXT = {
    adapter_disabled = function()
        return label("DESTROY_REFUSAL_ADAPTER_DISABLED",
            "destroying is switched off in the addon.")
    end,
    adapter_unsupported = function()
        return label("DESTROY_REFUSAL_ADAPTER_UNSUPPORTED",
            "the game does not offer the call this destroy needs.")
    end,
    in_combat = function()
        return label("DESTROY_REFUSAL_IN_COMBAT", "not while you are in combat.")
    end,
    throttled = function()
        return label("DESTROY_REFUSAL_THROTTLED",
            "there is no room to record this one; reload to send what is waiting.")
    end,
    plan_stale = function()
        return label("DESTROY_REFUSAL_PLAN_STALE",
            "your task list is out of date; reload once the desktop app has fetched a new one.")
    end,
    schema_unsupported = function()
        return label("DESTROY_REFUSAL_SCHEMA_UNSUPPORTED",
            "the addon does not understand that destroy yet; update it.")
    end,
    validation_failed = function()
        return label("DESTROY_REFUSAL_VALIDATION_FAILED",
            "that destroy did not survive checking and will not be offered.")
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
            "the game offers no way to do that from a"
            .. " button; destroy it yourself.")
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
    min_stack_short = function()
        return label("DESTROY_REFUSAL_MIN_STACK_SHORT",
            "that stack is too small for one go; combine it first.")
    end,
    locally_ignored = function()
        return label("DESTROY_REFUSAL_LOCALLY_IGNORED",
            "you asked this addon to skip this item.")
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
            "the game blocked that call from an addon; do it yourself and this list follows.")
    end,
    action_blocked = function()
        return label("DESTROY_REFUSAL_ACTION_BLOCKED",
            "the game blocked that call here; do it yourself and this list follows.")
    end,
    call_refused_unattributed = function()
        return label("DESTROY_REFUSAL_CALL_REFUSED_UNATTRIBUTED",
            "the game did nothing and did not say why.")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a row reading `min_stack_short` is a typo
--- shipped to a player, and one reading nothing is a typo caught in a test.
function BBB:DestroyRefusalText(reason)
    local entry = type(reason) == "string" and REFUSAL_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- What to tell a player whose client will not perform the call. Guided manual is
--- the shipped fallback rather than an error state: this addon identifies, values,
--- orders and verifies, and the player performs the destroy in Blizzard's own UI.
--- Named to the slot and the spell, because "do it yourself" without the two is an
--- instruction nobody can follow.
function BBB:DestroyGuidedText(prepared)
    if type(prepared) ~= "table" then
        return label("DESTROY_GUIDED_PLAIN",
            "do it yourself from your bags; this list checks it happened.")
    end
    return BBB.FormatLabel("DESTROY_GUIDED_SLOT",
        "cast %s yourself and pick bag %d slot %d; this list checks it happened.",
        tostring(prepared.spellName), tonumber(prepared.source and prepared.source.bag) or 0,
        tonumber(prepared.source and prepared.source.slot) or 0)
end

--- The instruction for a `no_pending_cast` refusal: the cast is the player's own
--- hardware event and this addon never makes it.
function BBB:DestroyCastFirstText(prepared)
    local name = type(prepared) == "table" and prepared.spellName or prepared
    return BBB.FormatLabel("DESTROY_CAST_FIRST", "cast %s first", tostring(name))
end

-- ── The registry entry ──────────────────────────────────────────────────────
--
-- REGISTERED LAZILY, on the first question anybody asks this family, which is
-- `AHBuy.lua`'s and `MoveAdapter.lua`'s shape and one the registry's contract
-- allows beside a file-load registration. The registry is per-SESSION state and
-- `RegisterActionAdapter` asserts a nil slot, so a family that claimed its slot at
-- load would refuse every later registration for it — including the ones the
-- surfaces' own suites make to describe a client this file is not the subject of.
local registered = false

--- Register the destroy family with `Actions.lua` if it is not already there.
--- Idempotent and never raises. Published so `/bbb verify` and the surface can ask
--- for the family's row without performing anything.
function BBB:DestroyEnsureAdapter()
    if not callable(self.RegisterActionAdapter) then return false end
    if callable(self.ActionAdapter) then
        local ok, held = guarded(self.ActionAdapter, self, "destroy")
        if ok and held ~= nil then
            registered = true
            return true
        end
    end
    if registered then return false end
    registered = true
    pcall(self.RegisterActionAdapter, self, {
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
    })
    return self:ActionAdapter("destroy") ~= nil
end
