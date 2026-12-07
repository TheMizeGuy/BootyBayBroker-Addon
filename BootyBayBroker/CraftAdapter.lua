-- CraftAdapter.lua — the craft family's write half, on every flavor: the one protected call
-- a player's own click authorises (Crafting.lua reads the plan and renders the queue).
-- All fourteen stop conditions run inside the click (a hardware event does not survive a
-- yield), and each stops and shows the difference, never re-aims: crafting the row next to
-- the one clicked is the worst outcome. One confirmation performs one batch and nothing
-- chains: no timer, event or OnUpdate path reaches the call. An unobserved batch mints no
-- `craft_observed` lot. Taint: it never writes, insecurely hooks or reads through
-- Blizzard's TradeSkillFrame / CraftFrame; a correlated refusal latches the family for the
-- session until `/bbb craft reset`.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION and resolved as a string at call time: the locale table
-- loads before this file but a label captured at load is nil on a build whose
-- locale file failed, and the shipped shape is the one every other module uses.
local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- ── The family, and the calls it can make ───────────────────────────────────

local FAMILY = "craft"

-- The client function each write verdict names, spelled as the refusal event would
-- name it. Passed to `BBB:ArmWorkflowAction` so a refusal blamed on another of this
-- addon's calls inside the same frame is not attributed to this one.
local WRITE_CALL = {
    modern = "C_TradeSkillUI.CraftRecipe",
    legacy = "DoTradeSkill",
    craft = "DoCraft",
}

-- ── The fourteen stop conditions (spec 05 §9.6 step 3) ──────────────────────
-- An array so the suite can walk it. Three conditions share `revalidation_diff` on
-- purpose: each means "an input this task was built on moved", and no consumer would act
-- on a private word differently.
BBB.CRAFT_STOP_CONDITIONS = {
    { n = 1, name = "plan_readable", reason = "plan_stale" },
    { n = 2, name = "revision_matches", reason = "revalidation_diff" },
    { n = 3, name = "assigned_character", reason = "wrong_character" },
    { n = 4, name = "market_matches", reason = "wrong_realm" },
    { n = 5, name = "profession_open", reason = "house_closed" },
    { n = 6, name = "recipe_known", reason = "recipe_unavailable" },
    { n = 7, name = "write_addressable", reason = "index_mismatch" },
    { n = 8, name = "slots_pinned", reason = "revalidation_diff" },
    { n = 9, name = "reagents_carried", reason = "insufficient_materials" },
    { n = 10, name = "off_cooldown", reason = "on_cooldown" },
    { n = 11, name = "bag_space", reason = "insufficient_bag_space" },
    { n = 12, name = "out_of_combat", reason = "in_combat" },
    { n = 13, name = "latch_clear", reason = "adapter_unsupported" },
    { n = 14, name = "casts_resolvable", reason = "revalidation_diff" },
}

-- ── The LOCAL lane, and the one condition that is only its ──────────────────
-- The crafting menu's plan-free lane (spec 05 §9.3) runs conditions 5-14 and replaces the
-- plan's four with condition 0, kept out of `CRAFT_STOP_CONDITIONS`: the selected row
-- still names this recipe in the client's own list, re-read this frame.

-- What one local request may carry, so a caller cannot smuggle a plan through it.
local MAX_LOCAL_REAGENTS = 12

-- Whether a guided row on the crafting pane shows its Enable press now; declared with the
-- press records further down this file.
local tryOffered

-- ── The refusal sentences this family owns ──────────────────────────────────
-- Only the words the shared logistics set has no sentence for, plus the shared words whose
-- shipped sentence is another lane's fact (`throttled`, `house_closed`, `client_refused`,
-- `adapter_unsupported`), said here in a crafter's terms.
local REFUSAL_TEXT = {
    on_cooldown = function()
        return label("CRAFT_BLOCKED_ON_COOLDOWN",
            "that recipe is still on cooldown.")
    end,
    recipe_unavailable = function()
        return label("CRAFT_BLOCKED_RECIPE_UNAVAILABLE",
            "this character no longer knows that recipe.")
    end,
    index_mismatch = function()
        return label("CRAFT_BLOCKED_INDEX_MISMATCH",
            "the profession list moved; reopen the window and try again.")
    end,
    insufficient_materials = function()
        return label("CRAFT_BLOCKED_INSUFFICIENT_MATERIALS",
            "you are not carrying every material this craft needs.")
    end,
    insufficient_bag_space = function()
        return label("CRAFT_BLOCKED_INSUFFICIENT_BAG_SPACE",
            "make a bag slot free first.")
    end,
    -- A material of which a carried stack is locked (condition 9a), where no name is to hand.
    player_locked = function()
        local words = label("ITEM_LOCK_REASON", "Locked")
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
    end,
    revalidation_diff = function()
        return label("CRAFT_BLOCKED_REVALIDATION_DIFF",
            "something about this craft moved; check the numbers and try again.")
    end,
    -- One batch at a time (`commit`), and a receipt queue with no room refuses the
    -- arm: the first clears by itself, the second at the reload that sends the queue.
    throttled = function()
        return label("CRAFT_BLOCKED_THROTTLED",
            "wait for the last craft to finish, then press again; if this keeps"
            .. " showing, reload.")
    end,
    -- Condition 5 answers this for no window and for the wrong one alike.
    house_closed = function()
        return label("CRAFT_BLOCKED_HOUSE_CLOSED",
            "open the profession window this craft needs.")
    end,
    client_refused = function()
        return label("CRAFT_BLOCKED_CLIENT_REFUSED",
            "the game refused that craft call; nothing was made.")
    end,
    -- The settlement's word for UNIT_SPELLCAST_FAILED: the game took the call and
    -- stopped the cast before it finished. Its own error text on screen is the
    -- reason; this says what that means for the player's bags.
    unknown_failure = function()
        return label("CRAFT_BLOCKED_CAST_FAILED",
            "the game stopped that craft, so nothing was made; its own message says why.")
    end,
    -- TWO causes, and a player can act on one of them: a session the game already
    -- refused a craft call in (the latch below, lifted by the guided row's Enable press or
    -- `/bbb craft reset`), and a
    -- version of WoW with no craft call this addon makes. Asked through the published
    -- reader at call time: the latch is declared further down this file. Enable is named
    -- only where it shows: the game's refusal holds it hidden until the reset gives it back.
    adapter_unsupported = function()
        if BBB:CraftLatched() then
            if tryOffered ~= nil and tryOffered() then
                return label("CRAFT_BLOCKED_LATCHED",
                    "the game refused a craft call this session; press Enable on the bar to"
                        .. " try once more, or type /bbb craft reset.")
            end
            return label("CRAFT_BLOCKED_LATCHED_RELOAD",
                "the game refused a craft call this session; craft it in the profession"
                    .. " window, or type /bbb craft reset to let the addon try again.")
        end
        return label("CRAFT_UNSUPPORTED_CLIENT",
            "this version of WoW has no crafting call the addon can make; craft it in the"
            .. " profession window.")
    end,
}

--- The player-facing sentence for a refusal word, or nil for one this build has no
--- sentence for. This family's own words first, then the shipped cross-lane set, and
--- nil rather than the token itself: a pane reading `index_mismatch` is a token
--- nobody proof-read, and one reading nothing is a test failure.
function BBB:CraftRefusalText(code)
    if type(code) ~= "string" or code == "" then return nil end
    local entry = REFUSAL_TEXT[code]
    if entry then return entry() end
    if type(self.LogisticsBlockedText) == "function" then
        local ok, text = pcall(self.LogisticsBlockedText, self, code, FAMILY)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return nil
end

-- ── The stops that have a sentence of their own ─────────────────────────────
-- The receipt keeps the wire word, but the sentence follows the condition that raised it
-- where a generic word hides what the player acts on: 0 (a search or collapsed category
-- narrowed the client's list), 5 (another player's book is open), 7 (an enchant), 8 (a
-- quality or optional slot this lane cannot fill) and 9 (names the short material).
local STOP_TEXT = {
    [0] = function()
        return label("CRAFT_BLOCKED_ROW_NOT_LISTED",
            "the profession window is not listing this recipe; clear its search or open"
                .. " its category.")
    end,
    [5] = function(diff)
        if diff.field ~= "foreign" then return nil end
        return label("CRAFT_BLOCKED_FOREIGN_BOOK",
            "this is another player's recipe book; open your own profession window.")
    end,
    -- The menu's own stand-down sentence for an enchant (Crafting.lua's `enchant`), so
    -- the row before a press and the stop a press would meet say one thing.
    [7] = function(diff)
        if diff.field ~= "requires_target" then return nil end
        return label("CRAFT_BLOCKED_ENCHANT_TARGET",
            "an enchant goes on an item you choose: cast it from the profession window,"
                .. " then click the item.")
    end,
    [8] = function()
        return label("CRAFT_BLOCKED_UNPINNED_SLOT",
            "this recipe has a material choice (a quality or an optional material); craft"
                .. " it in the profession window.")
    end,
    [9] = function(diff)
        local itemId = tonumber(tostring(diff.field or ""):match("^i:(%d+)"))
        local name = nil
        if itemId ~= nil and type(BBB.CraftReagentName) == "function" then
            local ok, text = pcall(BBB.CraftReagentName, BBB, { itemId = itemId })
            if ok and type(text) == "string" and text ~= "" then name = text end
        end
        -- An item the client has not named yet leaves the generic sentence standing:
        -- "you carry 1 loading…" names nothing.
        if name == label("CRAFT_ITEM_PENDING", "loading…") then name = nil end
        if name == nil or tonumber(diff.was) == nil or tonumber(diff.now) == nil then
            return nil
        end
        -- Where the craft draws on the banks, the count already holds their stock.
        if diff.banks then
            return BBB.FormatLabel("CRAFT_BLOCKED_MATERIAL_SHORT_BANKS",
                "you have %d %s in your bags and banks; this craft needs %d.",
                tonumber(diff.now), name, tonumber(diff.was))
        end
        return BBB.FormatLabel("CRAFT_BLOCKED_MATERIAL_SHORT",
            "you carry %d %s; this craft needs %d.", tonumber(diff.now), name,
            tonumber(diff.was))
    end,
    -- A recipe the client did not list whole at the click: what it would consume is unknown.
    ["9b"] = function(diff)
        if diff.field ~= "unread" then return nil end
        return label("CRAFT_BOM_MATS_UNREADABLE", "the game did not list what this takes.")
    end,
    -- The lock's mark and the material a carried stack of which is locked.
    ["9a"] = function(diff)
        local itemId = tonumber(tostring(diff.field or ""):match("^i:(%d+)"))
        local name = nil
        if itemId ~= nil and type(BBB.CraftReagentName) == "function" then
            local ok, text = pcall(BBB.CraftReagentName, BBB, { itemId = itemId })
            if ok and type(text) == "string" and text ~= "" then name = text end
        end
        if name == label("CRAFT_ITEM_PENDING", "loading…") then name = nil end
        local words = label("ITEM_LOCK_REASON", "Locked")
        if name ~= nil then
            words = BBB.FormatLabel("CRAFT_LOCKED_ITEM", "Locked: %s", name)
        end
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
    end,
}

-- The wire word a refusal is sent as where it is not its own: a lock is the player's
-- suppression, as every other lane sends it.
BBB.CRAFT_WIRE_REASONS = { player_locked = "locally_ignored" }

--- The sentence one stop shows: the condition's own where it has one (`STOP_TEXT`
--- above), the wire word's otherwise. `diff` is a revalidation's
--- `{ condition, field, was, now }`, or nil.
function BBB:CraftStopText(reason, diff)
    local entry = type(diff) == "table" and STOP_TEXT[diff.condition] or nil
    if entry ~= nil then
        local ok, text = pcall(entry, diff)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return self:CraftRefusalText(reason)
end

-- ── Small guards ────────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

-- A protected read of a client global. Returns nil for an absent one and for one
-- that raised, which are the same observation to every caller here.
local function clientRead(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return value
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- A COUNT the client just answered with, held to the shape a count can have.
-- `tonumber` hands 1/0 and 0/0 straight back and both are truthy, so a `for` bound
-- taken from one never ends and never reports. The idiom is CraftSchematics.lua's.
local function readCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

local function positiveInt(value)
    local n = readCount(value)
    if not n or n < 1 then return nil end
    return n
end

-- A protected call is legal only out of combat, and an unreadable predicate is a
-- fight: guessing otherwise performs a call the client refuses with nothing to say so.
local inCombat = ActionKit.inCombat

local function frameClock()
    local ok, value = guarded(_G.GetTime)
    if ok and type(BBB.PlainValue(value)) == "number" then return value end
    return nil
end

-- ── Tunables, read at CALL time ─────────────────────────────────────────────
-- All in Constants.lua and read per call, so lowering the cast ceiling is a constant change.

local function castCeiling()
    local n = positiveInt(BBB.CRAFT_MAX_CASTS_PER_CONFIRM)
    if not n then return 1 end
    return n
end

local function rescanWindow()
    return readCount(BBB.CRAFT_INDEX_RESCAN_WINDOW) or 0
end

local function observeTimeout()
    return positiveInt(BBB.CRAFT_OBSERVE_TIMEOUT) or 15
end

local function perCastSeconds()
    return positiveInt(BBB.CRAFT_OBSERVE_PER_CAST) or 5
end

-- Declared here, defined beside the recipe reads it needs (`castSeconds`).
local batchAllowance

-- ── The carried snapshot ────────────────────────────────────────────────────
-- Containers.lua's contained read over CraftSchematics.lua's `BBB:CraftCarriedBags`.

-- The one snapshot, memoized on a bag generation token that BAG_UPDATE /
-- BAG_UPDATE_DELAYED bump: conditions 9 and 11 and step 6's diff baseline share it, so
-- sequential clicks cost one walk each.
local bagGeneration = 0
local snapshot, snapshotGeneration = nil, -1

-- Forward-declared: the memo below arms it, since a memo with no BAG_UPDATE listener
-- behind it would answer a click with stale bags.
local ensureObserver

local function walkContainers()
    local out = { byId = {}, byKey = {}, free = 0, readable = false }
    local api = BBB.Containers.readApi()
    if api == nil then return out end
    out.readable = true
    out.modern = api.modern
    local bags = callable(BBB.CraftCarriedBags) and BBB:CraftCarriedBags() or { 0 }
    local scratch = {}
    for _, bag in ipairs(bags) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag) do
            local held = BBB.Containers.readSlot(api, bag, slot, scratch)
            -- A slot naming no item counts as free, as an empty one does.
            local id = held and held.itemId
            if id and held.count > 0 then
                out.byId[id] = (out.byId[id] or 0) + held.count
                if held.variant then
                    out.byKey[held.key] = (out.byKey[held.key] or 0) + held.count
                end
            else
                out.free = out.free + 1
            end
        end
    end
    return out
end

--- The carried snapshot every condition in one click shares. Two maps, because the
--- wire's reagent key means different things in its two forms: a plain `i:2589`
--- names the item however the client suffixed the stack, and a suffixed `i:2564:12`
--- names one variant of it.
function BBB:CraftContainerSnapshot()
    ensureObserver()
    if snapshot ~= nil and snapshotGeneration == bagGeneration then return snapshot end
    snapshot = walkContainers()
    snapshotGeneration = bagGeneration
    return snapshot
end

--- Drop the memo. Called by this file's own bag listener and by nothing else: a
--- caller that could invalidate on demand would be a second opinion about when the
--- player's bags moved.
local function invalidateSnapshot()
    bagGeneration = bagGeneration + 1
end

--- How many of `itemKey` the snapshot holds, under the two-form rule above.
local function carriedFor(shot, itemKey)
    if type(shot) ~= "table" or type(itemKey) ~= "string" then return 0 end
    if itemKey:match("^i:%d+:%d+$") then return shot.byKey[itemKey] or 0 end
    local id = tonumber(itemKey:match("^i:(%d+)$"))
    if not id then return 0 end
    return shot.byId[id] or 0
end

-- ── The WRITE verdict ───────────────────────────────────────────────────────

-- Which client call this build can make, decided by callability in its own order and
-- independently of the READ verdict (`BBB:CraftReadFamily`): MoP Classic may read through
-- the modern namespace while `DoTradeSkill` is its working write. `craft` (the oldest
-- clients' enchanting API) is capture-and-display only, named so `/bbb craft` can say so.
function BBB:CraftWriteFamily()
    local ns = rawget(_G, "C_TradeSkillUI")
    local detail = {
        modern = type(ns) == "table" and callable(ns.CraftRecipe) or false,
        legacy = callable(_G.DoTradeSkill),
        craft = callable(_G.DoCraft),
    }
    if detail.modern then return "modern", detail end
    if detail.legacy then return "legacy", detail end
    if detail.craft then return "craft", detail end
    return nil, detail
end

-- ── Which profession window is open ─────────────────────────────────────────
-- Condition 5's read, the same one the crafting surface names the window with
-- (`BBB:CraftOpenLine`), and the local lane's only window gate. The second answer is the
-- Retail expansion child line (`BBB:CraftOpenLineNames`).
local function openProfession()
    local read = callable(BBB.CraftOpenLineNames) and BBB.CraftOpenLineNames
        or BBB.CraftOpenLine
    if not callable(read) then return nil end
    local ok, name, child = pcall(read, BBB)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    if type(child) ~= "string" or child == "" then child = nil end
    return name, child
end

-- ── The plan side ───────────────────────────────────────────────────────────

local planState = ActionKit.planState

-- The task record. Conditions 2-4 re-assert the row's identity at the click, where a
-- difference must be shown: two alts on one realm sharing a profession pass every other
-- check while the reservation belongs to the other character.
local taskRecord = ActionKit.taskRecord

-- The validated `action` block, through the ONE choke every family reaches a task
-- through. A fresh per-call copy: this file holds no route back into the resident
-- plan.
local function actionFor(self, taskUid)
    if not callable(self.WorkflowActionTask) then return nil, "plan_stale" end
    local ok, action, reason = pcall(self.WorkflowActionTask, self, taskUid)
    if not ok then return nil, "validation_failed" end
    if type(action) ~= "table" then
        return nil, (type(reason) == "string" and reason) or "plan_stale"
    end
    return action, nil
end

-- ── The legacy index cache and its BOUNDED re-resolution ────────────────────
-- `DoTradeSkill` addresses a list index and a modern capture stores none, so a legacy
-- write needs an index-bearing walk this session. Per session and per line: the client
-- renumbers its list whenever the player filters or collapses a header.
local indexCache = {}

local function cacheKey(line, spellId, itemId)
    return ("%s/%s/%s"):format(tostring(line or ""), tostring(spellId or ""),
        tostring(itemId or ""))
end

-- What the row at `index` actually is, as the two identities a task can name. The
-- recipe link carries the spell id on every legacy client and the item link the
-- result — either is enough to say "this is the row you meant".
local function legacyRowIdentity(index)
    local link = clientRead(_G.GetTradeSkillRecipeLink, index)
    local spellId = nil
    if type(link) == "string" then
        spellId = tonumber(link:match("Henchant:(%d+)")) or tonumber(link:match("Hspell:(%d+)"))
    end
    local itemId = nil
    local itemLink = clientRead(_G.GetTradeSkillItemLink, index)
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if type(itemLink) == "string" and callable(parse) then
        local ok, parsed = pcall(parse, itemLink)
        if ok then itemId = tonumber(parsed) end
    end
    return spellId, itemId
end

local function legacyRowMatches(index, spellId, itemId)
    local rowSpell, rowItem = legacyRowIdentity(index)
    if spellId ~= nil and rowSpell ~= nil then return rowSpell == spellId end
    if itemId ~= nil and rowItem ~= nil then return rowItem == itemId end
    return false
end

-- ── The open list's seat map ────────────────────────────────────────────────
-- What a walk of the open list saw, by both identities, so a recipe never resolved this
-- session is addressable at all. Filled only by `BBB:CraftRememberIndex` and the one cold
-- sweep below; keyed by line and row count (a filtered list is another list), one held.
local seats = { line = nil, count = nil, swept = false, bySpell = {}, byItem = {} }

local function resetSeats(line, count)
    seats.line, seats.count, seats.swept = line, count, false
    seats.bySpell, seats.byItem = {}, {}
    return seats
end

local function seatsFor(line, count)
    if seats.line ~= line or seats.count ~= count then
        return resetSeats(line, count)
    end
    return seats
end

-- Each identity separately, since a task may name only one; first reading wins (the
-- earlier of a client duplicate is the row a player sees).
local function rememberSeat(held, spellId, itemId, index)
    local spell = positiveInt(spellId)
    local item = positiveInt(itemId)
    if spell ~= nil and held.bySpell[spell] == nil then held.bySpell[spell] = index end
    if item ~= nil and held.byItem[item] == nil then held.byItem[item] = index end
end

local function seatFor(held, spellId, itemId)
    if spellId ~= nil and held.bySpell[spellId] ~= nil then
        return held.bySpell[spellId]
    end
    if itemId ~= nil and held.byItem[itemId] ~= nil then return held.byItem[itemId] end
    return nil
end

-- A mapped seat is a hypothesis: a filter can move rows without changing their count, so
-- the row is re-read before it is handed back. Answers the seat and a stale flag.
local function checkedSeat(held, spellId, itemId, count)
    local seat = seatFor(held, spellId, itemId)
    if seat == nil then return nil, false end
    if seat > count or not legacyRowMatches(seat, spellId, itemId) then
        return nil, true
    end
    return seat, false
end

-- The one end-to-end reading of a list per (line, row count): a second cold miss on the
-- same list is a recipe it does not hold. The ceiling is in rows.
local COLD_SWEEP_MAX_ROWS = 1000

local function sweepSeats(held, count)
    held.swept = true
    local ceiling = count
    if ceiling > COLD_SWEEP_MAX_ROWS then ceiling = COLD_SWEEP_MAX_ROWS end
    for index = 1, ceiling do
        local rowSpell, rowItem = legacyRowIdentity(index)
        rememberSeat(held, rowSpell, rowItem, index)
    end
end

-- Resolve a legacy list index for the recipe the two identities name, bounded: a seat
-- already held is re-checked, then searched `BBB.CRAFT_INDEX_RESCAN_WINDOW` rows each
-- side, then refused (a re-filtered list is a difference to show); a recipe with no seat
-- is answered from the seat map, filled by one sweep if needed. Answers the index or nil.
local function resolveLegacyIndex(cached, spellId, itemId)
    -- A row with no identity at all cannot be found by any walk, so neither the
    -- window nor the sweep is spent looking for one.
    if spellId == nil and itemId == nil then return nil end
    local count = readCount(clientRead(_G.GetNumTradeSkills))
    if not count or count < 1 then return nil end
    local first = positiveInt(cached)
    if first ~= nil and first <= count and legacyRowMatches(first, spellId, itemId) then
        return first
    end
    local window = rescanWindow()
    local base = first or 1
    for offset = 1, window do
        local below = base - offset
        if below >= 1 and below <= count and legacyRowMatches(below, spellId, itemId) then
            return below
        end
        local above = base + offset
        if above <= count and legacyRowMatches(above, spellId, itemId) then
            return above
        end
    end
    local line = openProfession()
    local held = seatsFor(line, count)
    local seat, stale = checkedSeat(held, spellId, itemId, count)
    if stale then
        -- The map named a row this list does not hold under an unchanged row count: the
        -- player changed the list, so the map is dropped and swept afresh.
        held = resetSeats(line, count)
    end
    -- The sweep is for the COLD case only. A recipe that HAD a seat has already
    -- spent this list's whole re-resolution budget in the window above.
    if seat == nil and first == nil and not held.swept then
        sweepSeats(held, count)
        seat = checkedSeat(held, spellId, itemId, count)
    end
    return seat
end

--- Record the index a walk resolved, so the click path starts from a reading rather
--- than from row one. Published because CraftQueue.lua's walk is what reads the list;
--- this file never opens, filters or narrows the player's window.
function BBB:CraftRememberIndex(spellId, itemId, index)
    local resolved = positiveInt(index)
    if resolved == nil then return false end
    local line = openProfession()
    indexCache[cacheKey(line, spellId, itemId)] = resolved
    -- And into the open list's seat map, under each identity separately, so a task
    -- that names only one half of what the walk read still finds the seat.
    rememberSeat(seatsFor(line, readCount(clientRead(_G.GetNumTradeSkills))),
        spellId, itemId, resolved)
    return true
end

-- ── The recipe's own live reads ─────────────────────────────────────────────

-- Whether the recipe is still known, and whether its rank still satisfies it. The
-- modern namespace answers both; the legacy list carries only what the character
-- knows, so a row that re-resolved IS a known recipe there.
local function modernRecipeInfo(spellId)
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) ~= "table" or not callable(ns.GetRecipeInfo) or spellId == nil then
        return nil
    end
    local info = clientRead(ns.GetRecipeInfo, spellId)
    if type(info) ~= "table" then return nil end
    return info
end

-- The recipe's cooldown in seconds, or nil where no client read answered: absence is not
-- zero, which would let a queue start a craft the client refuses.
-- Whether the client flags `value` secret (Retail 12.x hands tainted code secret values in
-- other units' spellcast payloads and restricted cooldown reads; a secret raises on
-- comparison). A predicate that raises cannot vouch, so the value is not read.
local function secret(value)
    local predicate = rawget(_G, "issecretvalue")
    if not callable(predicate) then return false end
    local ok, flagged = pcall(predicate, value)
    return not ok or flagged == true
end

-- A number the client answered, or nil where it answered a secret or no number.
local function readableNumber(value)
    if secret(value) then return nil end
    local n = tonumber(value)
    if n == nil or n ~= n then return nil end
    return n
end

-- Whether this client's craft call also takes materials from the bank, the reagent bank
-- and the warband bank, as Blizzard's own `ItemUtil.GetCraftingReagentCount` counts them
-- for its Create button: the modern call always where the client publishes no
-- `ReagentsFromBankAllowed`, and only while it answers true where it does. The legacy
-- calls craft from the bags alone.
local function craftsFromBanks(writeFamily)
    if writeFamily ~= "modern" then return false end
    local allowed = rawget(_G, "ReagentsFromBankAllowed")
    if callable(allowed) then return clientRead(allowed) == true end
    return true
end

-- What the client counts toward a craft for a plain `i:<id>` key, bags and banks alike,
-- or nil where it does not answer. A suffixed key names one variant, which no count reads.
local function bankedCount(itemKey)
    local id = tonumber(itemKey:match("^i:(%d+)$"))
    if id == nil then return nil end
    local ns = rawget(_G, "C_Item")
    local count = type(ns) == "table" and ns.GetItemCount or rawget(_G, "GetItemCount")
    return readableNumber(clientRead(count, id, true, false, true, true))
end

--- How many of `itemKey` a craft on this client can draw on, given `carried`, the count
--- the bags hold: condition 9's count, and the one the crafting rows' readiness reads so
--- a row and its press agree. Where the craft call draws on the banks, a plain key takes
--- the client's own count when it is larger; elsewhere, and for a suffixed key or an
--- unanswered count, the bags'. The second answer is true when the client's count of
--- the banks was read, so their stock is already in the first.
function BBB:CraftMaterialCount(itemKey, carried)
    local have = tonumber(carried) or 0
    if type(itemKey) ~= "string" or not craftsFromBanks(self:CraftWriteFamily()) then
        return have, false
    end
    local counted = bankedCount(itemKey)
    if counted == nil then return have, false end
    if counted > have then return counted, true end
    return have, true
end

-- The base ids with a lock away from the bags, read once a frame for the rows that paint
-- (`fresh` reads them anew, as a press does); a read that raised names every id.
local awayMemo = { at = nil, ids = nil, failed = false }

local function awayLocked(id, fresh)
    local read = BBB.Containers.playerHeldAwayIds
    if not callable(read) then return false end
    local now = frameClock()
    if fresh or awayMemo.ids == nil or now == nil or awayMemo.at ~= now then
        awayMemo.ids, awayMemo.failed = read()
        awayMemo.at = now
    end
    return awayMemo.failed == true or (type(awayMemo.ids) == "table" and awayMemo.ids[id] == true)
end

-- Condition 9a's answer for one material: a carried stack of any version of it is locked,
-- or, where this client's craft call also draws on the banks (`craftsFromBanks`), a lock of
-- it is away from the bags, since a bank may hold it. The game, not the call, picks the
-- stacks a craft drains.
local function lockStopId(id, writeFamily, fresh)
    if BBB.Containers.playerHeldKey("i:" .. id) then return true end
    return craftsFromBanks(writeFamily) and awayLocked(id, fresh) or false
end

--- Whether a craft drawing on `itemKey` stops on the item lock (condition 9a), for a row
--- that would offer one.
function BBB:CraftLockStops(itemKey)
    local id = type(itemKey) == "string" and tonumber(itemKey:match("^i:(%d+)")) or nil
    if id == nil then return false end
    return lockStopId(id, self:CraftWriteFamily(), false) == true
end

-- How long a batch's casts past its first may take, in seconds: each cast's readable cast
-- time (`C_Spell.GetSpellInfo().castTime` or `GetSpellInfo`'s fourth return, in ms), else
-- `CRAFT_OBSERVE_PER_CAST`. A one-cast press adds nothing.
local function castSeconds(spellId)
    if spellId == nil then return nil end
    local ns = rawget(_G, "C_Spell")
    local millis = nil
    if type(ns) == "table" and callable(ns.GetSpellInfo) then
        local info = clientRead(ns.GetSpellInfo, spellId)
        if type(info) == "table" then millis = info.castTime end
    elseif callable(_G.GetSpellInfo) then
        local ok, _, _, _, castTime = pcall(_G.GetSpellInfo, spellId)
        if ok then millis = castTime end
    end
    if secret(millis) then return nil end
    millis = tonumber(millis)
    if millis == nil or millis ~= millis or millis <= 0 or millis >= 600000 then return nil end
    return math.ceil(millis / 1000)
end

batchAllowance = function(spellId, casts)
    local n = positiveInt(casts) or 1
    if n <= 1 then return 0 end
    return (n - 1) * (castSeconds(spellId) or perCastSeconds())
end

-- What is left of a spell cooldown reported as start and length: `start + duration -
-- GetTime()`, floored at zero (the spell reads answer when it began, the recipe reads what
-- remains). Without a frame clock, the whole length. nil where either is unreadable.
local function spellRemaining(start, duration)
    start, duration = readableNumber(start), readableNumber(duration)
    if start == nil or duration == nil then return nil end
    -- A cooldown that is not running answers a zero length (start and length both 0).
    if duration <= 0 then return 0 end
    local now = frameClock()
    if now == nil then return duration end
    local left = start + duration - now
    if left < 0 then left = 0 end
    return left
end

local function cooldownSeconds(spellId, index)
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) == "table" and callable(ns.GetRecipeCooldown) and spellId ~= nil then
        -- Answers `cooldown, isDayCooldown, charges, maxCharges`; like Blizzard's
        -- Professions.IsRecipeOnCooldown, a recipe with a charge left is not on cooldown.
        -- A client answering fewer values is judged on the first alone.
        local ok, cooldown, _, charges = pcall(ns.GetRecipeCooldown, spellId)
        local n = ok and readableNumber(cooldown) or nil
        if n ~= nil then
            local left = readableNumber(charges)
            if left ~= nil and left > 0 then return 0 end
            return n
        end
    end
    if callable(_G.GetTradeSkillCooldown) and index ~= nil then
        local n = readableNumber(clientRead(_G.GetTradeSkillCooldown, index))
        if n ~= nil then return n end
    end
    -- The namespaced spelling first: Retail moved `GetSpellCooldown` into `C_Spell`, whose
    -- answer is a SpellCooldownInfo table rather than four positional returns, so the two
    -- arms read differently. `isOnGCD` is no recipe's cooldown; `isActive == false` is not
    -- running.
    local spellNs = rawget(_G, "C_Spell")
    if type(spellNs) == "table" and callable(spellNs.GetSpellCooldown) and spellId ~= nil then
        local ok, info = pcall(spellNs.GetSpellCooldown, spellId)
        if ok and type(info) == "table" then
            if not secret(info.isOnGCD) and info.isOnGCD == true then return 0 end
            if not secret(info.isActive) and info.isActive == false then return 0 end
            local n = spellRemaining(info.startTime, info.duration)
            if n ~= nil then return n end
        end
    end
    if callable(_G.GetSpellCooldown) and spellId ~= nil then
        local ok, start, duration = pcall(_G.GetSpellCooldown, spellId)
        if ok then
            local n = spellRemaining(start, duration)
            if n ~= nil then return n end
        end
    end
    return nil
end

-- Whether this recipe has a slot the compiler did not pin (a quality tier, an optional or
-- finishing slot): `craftingReagents` is never passed, which is legal only because this
-- condition refuses every such recipe. The second return says whether the client answered.
local function unpinnedSlot(spellId)
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) ~= "table" or not callable(ns.GetRecipeSchematic) or spellId == nil then
        return nil, false
    end
    local schematic = clientRead(ns.GetRecipeSchematic, spellId, false)
    if type(schematic) ~= "table" then return nil, false end
    local slots = schematic.reagentSlotSchematics
    if type(slots) ~= "table" then return nil, false end
    for index = 1, #slots do
        local slot = slots[index]
        local allowed = type(slot) == "table" and slot.reagents or nil
        if type(allowed) ~= "table" or #allowed ~= 1 then return index, true end
        if type(slot) == "table" and slot.required == false then return index, true end
    end
    return nil, true
end

-- Condition 8 read before any click, so the menu stands such rows down rather than arming
-- a press that can only stop. Memoized per spell for the session (a recipe's slots are its
-- definition), only answered reads; the click's own condition 8 re-reads every time.
local slottedRecipes = {}

--- The first slot of `spellId`'s recipe this lane cannot pin (a quality tier, an
--- optional or a finishing slot), or nil where every slot names one item or the
--- client publishes no schematic read.
function BBB:CraftUnpinnedSlot(spellId)
    local id = positiveInt(spellId)
    if id == nil then return nil end
    local held = slottedRecipes[id]
    if held == nil then
        local slot, answered = unpinnedSlot(id)
        if not answered then return nil end
        held = slot or false
        slottedRecipes[id] = held
    end
    return held or nil
end

-- Condition 7b read before any click, through the write family as the click asks it: a
-- legacy row by the walk's own reading (`legacyProduces`), a modern recipe from its
-- schematic, memoized per spell like the slot read above. Only answered reads are kept.
local targetRecipes = {}

local function liveTargetBound(self, key)
    if key == nil or not callable(self.CraftLiveRow) then return false end
    local ok, row = pcall(self.CraftLiveRow, self, key)
    return ok and type(row) == "table" and row.produces == "target"
end

--- Whether the recipe `spellId` (or, with none, the one making `outputItemId`) is
--- cast on a target rather than made, as condition 7b will judge it at the click.
--- False where this client's write family or its reads cannot say.
function BBB:CraftCastsOnTarget(spellId, outputItemId)
    local spell, item = positiveInt(spellId), positiveInt(outputItemId)
    local family = self:CraftWriteFamily()
    if family == "legacy" then
        return liveTargetBound(self, spell and ("s:%d"):format(spell))
            or liveTargetBound(self, item and ("i:%d"):format(item))
    end
    if family ~= "modern" or spell == nil or not callable(self.CraftTargetBound) then
        return false
    end
    local held = targetRecipes[spell]
    if held == nil then
        if modernRecipeInfo(spell) == nil then return false end
        local ok, bound = pcall(self.CraftTargetBound, self, "modern", spell)
        if not ok then return false end
        held = bound == true
        targetRecipes[spell] = held
    end
    return held
end

-- ── Progress, per task, kept across a reload ────────────────────────────────
-- Cumulative observed crafts, not casts issued. Persisted, because the plan resident
-- after a /reload is the same plan and file-local progress let a completed batch mint
-- `task_completed` twice (AHBuy.lua's `BBB:AHBuyRemaining` closes the same hole). What
-- remains is `requested - max(plan progress.qty, this record)`. Per character, one entry
-- per task, reset by a new revision, dropped once the plan no longer carries the task.
local function progressStore(create)
    return ActionKit.progressStore("craftProgress", create)
end

--- How many crafts of `taskUid` this character has booked, as the task's running
--- total at its last booking — under `revision` when one is named, since a new
--- revision is a new task shape and starts again.
function BBB:CraftProgress(taskUid, revision)
    if type(taskUid) ~= "string" then return 0 end
    local store = progressStore(false)
    local entry = store and store[taskUid] or nil
    if type(entry) ~= "table" then return 0 end
    if revision ~= nil and entry.revision ~= revision then return 0 end
    return readCount(entry.qty) or 0
end

-- The crafts the SERVER has receipts for, off the resident plan's task record.
local function planProgress(self, taskUid)
    local record = taskRecord(self, taskUid)
    local progress = record and record.progress or nil
    if type(progress) ~= "table" then return 0 end
    return readCount(progress.qty) or 0
end

-- The crafts that count against a task: the larger of the plan's count and this
-- character's own record. ONE rule, read by condition 14 and by the surface below.
local function countedCrafts(self, taskUid, revision, planned)
    local done = self:CraftProgress(taskUid, revision)
    if planned > done then done = planned end
    return done
end

local function craftsDone(self, taskUid, revision)
    return countedCrafts(self, taskUid, revision, planProgress(self, taskUid))
end

--- How many crafts count against the plan task `task` (condition 14's subtrahend), so a
--- surface can tell a finished task without a press. `task` is the plan's own task
--- record, handed in so a paint over many rows does not walk the plan per row.
function BBB:CraftTaskProgress(task)
    if type(task) ~= "table" or type(task.taskUid) ~= "string" then return 0 end
    local progress = type(task.progress) == "table" and readCount(task.progress.qty) or nil
    return countedCrafts(self, task.taskUid, tonumber(task.revision), progress or 0)
end

-- Book `crafts` observed crafts and answer the task's new running total, grown from
-- condition 14's own count (`craftsDone`) so a dropped record or an alt's progress never
-- reports less than the server holds.
local function recordProgress(self, taskUid, revision, crafts)
    local store = progressStore(true)
    if store == nil then return crafts end
    local qty = craftsDone(self, taskUid, revision) + crafts
    store[taskUid] = { revision = revision, qty = qty }
    -- Pruned only against a plan that answered and lists every task it holds: an expired plan
    -- or an unusable clock answers no list, a task the plan holds but cannot show (blocked,
    -- malformed, unsupported) is not on it, and the same tasks resident again must still read
    -- as done.
    if not callable(self.WorkflowTasks) then return qty end
    local ok, tasks, hidden = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" or hidden ~= 0 then return qty end
    local live = {}
    for index = 1, #tasks do
        local row = tasks[index]
        if type(row) == "table" and type(row.taskUid) == "string" then
            live[row.taskUid] = true
        end
    end
    for uid in pairs(store) do
        if uid ~= taskUid and not live[uid] then store[uid] = nil end
    end
    return qty
end

-- ── The session latch (spec 05 §9.4) ────────────────────────────────────────
-- A correlated refusal latches the family for the session (the taint refuses the next
-- call too); a stray uncorrelated refusal never sets it.
local latched, latchReason = false, nil

--- Whether this client has refused the craft family in this session, and the word it
--- refused with.
function BBB:CraftLatched()
    return latched, latchReason
end

-- Clear the latch. `/bbb craft reset` and the guided row's Enable press (the try press,
-- `buildPress`), and nothing else: the latch exists because the next call would be
-- refused too, so it takes a player's decision to spend another one. Answers whether a
-- latch was standing, and the word it had been set by.
function BBB:CraftClearLatch()
    local was = latchReason
    local standing = latched
    latched, latchReason = false, nil
    return standing, was
end

local function latch(self, reason)
    latched, latchReason = true, reason
    ActionKit.degrade(self, FAMILY, reason)
end

-- ── Receipts and the ledger row ─────────────────────────────────────────────

local receipt = ActionKit.receipt

-- A refusal receipt for a task, from whatever the caller happens to be holding. The
-- plan half is re-read where a caller has only a uid — a refusal that carried no
-- sequence would be a row the wire refuses, and losing the diagnosis is exactly what
-- "fail visibly" forbids. Only an active plan takes one, as ActionKit.blockedReceipt
-- has it for every other family; the prepared record's stamps still name its plan.
local function blockedReceipt(self, prepared, reason)
    if type(prepared) ~= "table" or type(prepared.taskUid) ~= "string" then
        return false
    end
    if planState(self) == nil then return false end
    local sequence, deviceRef = prepared.planSequence, prepared.deviceRef
    local revision = prepared.taskRevision
    if sequence == nil then
        local stamps = self:WorkflowReceiptStamps()
        if stamps == nil then return false end
        sequence, deviceRef = stamps.planSequence, stamps.deviceRef
    end
    if revision == nil then
        local record = taskRecord(self, prepared.taskUid)
        revision = record and tonumber(record.revision) or nil
    end
    return receipt(self, "task_blocked", {
        planSequence = sequence,
        deviceRef = deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = revision,
        reasonCode = BBB.CRAFT_WIRE_REASONS[reason] or reason,
    })
end

-- The money row. It rides the LEDGER lane, never the task lane, and it carries no
-- `taskUid` and no `planSequence` at all: a craft is a craft, the local lane emits
-- the same row with no plan resident, and a batch that completes after the plan
-- changed is still plan-independent evidence.
local function ledgerRow(self, details)
    if not callable(self.RecordLedgerObservation) then return false, "no_lane" end
    local ok, stored, word = pcall(self.RecordLedgerObservation, self,
        "craft_observed", details)
    if not ok then return false, "raised" end
    return stored == true, word
end

-- The client's own material list for the recipe at the address the call is made with
-- (`BBB:CraftReadRecipe`): `{ { id, qty, alternatives } }` and whether it read whole, or
-- nil where the client answered nothing. The lock and the materials are asked over what the
-- game consumes, never only over the list a request carries.
local function clientReagents(self, family, ref)
    if ref == nil or not callable(self.CraftReadRecipe) then return nil, false end
    local ok, record = pcall(self.CraftReadRecipe, self, family, ref)
    if not ok or type(record) ~= "table" or type(record.reagents) ~= "table" then
        return nil, false
    end
    local list = {}
    for _, entry in ipairs(record.reagents) do
        local id = type(entry) == "table" and positiveInt(entry.itemId) or nil
        if id ~= nil then
            list[#list + 1] = { id = id, qty = positiveInt(entry.qty),
                alternatives = entry.alternatives }
        end
    end
    return list, record.readable == true and #list == #record.reagents
end

-- Whether a request's materials, less the optional ones the call is never handed, are the
-- client's own, item for item and count for count (a variant suffix names its base item).
local function sameMaterials(reagents, client)
    local left = {}
    for _, entry in ipairs(client) do
        if entry.qty == nil or entry.alternatives ~= nil then return false end
        left[entry.id] = (left[entry.id] or 0) + entry.qty
    end
    for i = 1, #reagents do
        local entry = reagents[i]
        if type(entry) == "table" and entry.o ~= true then
            local id = type(entry.k) == "string" and tonumber(entry.k:match("^i:(%d+)")) or nil
            local qty = positiveInt(entry.q)
            if id == nil or qty == nil then return false end
            left[id] = (left[id] or 0) - qty
        end
    end
    for _, count in pairs(left) do
        if count ~= 0 then return false end
    end
    return true
end

-- ── The PLAN lane's four, and what the shared half needs from them ──────────
-- The two lanes differ in exactly these four conditions, so conditions 5-14 stay one body
-- reading one `inputs` table. Returns `inputs`, or nil with the wire word and a
-- `{ condition, field, was, now }` diff.
local function planInputs(self, request)
    if type(request.taskUid) ~= "string" then return nil, "validation_failed" end
    local uid = request.taskUid

    -- 1. The plan is valid and unexpired at READ time, and the choke admits the
    --    task. The choke's own word is kept where it has one: `wrong_generation`
    --    and `adapter_disabled` are facts a player can act on and `plan_stale` is
    --    what a refusal with no better word means.
    local state = planState(self)
    if state == nil then return nil, "plan_stale" end
    local action, reason = actionFor(self, uid)
    if action == nil then return nil, reason or "plan_stale" end

    local record = taskRecord(self, uid)
    if record == nil then return nil, "plan_stale" end

    -- 2. The revision the player is looking at is still the plan's.
    local shown = tonumber(request.taskRevision)
    local live = tonumber(record.revision)
    if shown ~= nil and live ~= nil and shown ~= live then
        return nil, "revalidation_diff",
            { condition = 2, field = "revision", was = shown, now = live }
    end

    -- 3. The task's assigned character is THIS character.
    if record.assignedCharacter ~= nil then
        local okName, name = guarded(self.GetPlayerName, self)
        if not okName then name = nil end
        if type(name) ~= "string" or name ~= record.assignedCharacter then
            return nil, "wrong_character",
                { condition = 3, field = "character",
                  was = record.assignedCharacter, now = name }
        end
    end

    -- 4. The task's scope is this client, by the predicate the choke's gate 4 reads
    --    (`MatchesWorkflowScope`), so the two cannot disagree. Another character on this
    --    market is `wrong_character`; every other refusal is `wrong_realm`.
    local okScope, inScope, axis = false, nil, nil
    if callable(self.MatchesWorkflowScope) then
        okScope, inScope, axis = pcall(self.MatchesWorkflowScope, self,
            record.scopeKind, record.scopeValue, record.scopeGameVersion)
    end
    if not okScope or inScope ~= true then
        if okScope and axis == "character" then
            local _, key = guarded(self.GetPlayerRegionCharacterKey, self)
            return nil, "wrong_character",
                { condition = 4, field = "character", was = record.scopeValue, now = key }
        end
        if okScope and axis == "realm" then
            local now
            if record.scopeKind == "character" then
                local _, key = guarded(self.GetPlayerRegionCharacterKey, self)
                now = key
            else
                local _, marketKey = guarded(self.GetMarketKey, self)
                local _, realmKey = guarded(self.GetRealmKey, self)
                now = marketKey or realmKey
            end
            return nil, "wrong_realm",
                { condition = 4, field = "realm", was = record.scopeValue, now = now }
        end
        if okScope and axis == "game_version" then
            -- `was` is the game version the task named that this client is not: its
            -- own `scopeGameVersion` where that is what disagreed (a realm or
            -- character key is never a version), else a game-version scope's value.
            local _, version = guarded(self.WorkflowScopeGameVersion, self)
            local was = record.scopeValue
            if record.scopeGameVersion ~= nil and record.scopeGameVersion ~= version then
                was = record.scopeGameVersion
            end
            return nil, "wrong_realm",
                { condition = 4, field = "game_version", was = was, now = version }
        end
        return nil, "wrong_realm", { condition = 4, field = "realm" }
    end

    -- A cast limit that is there and no positive whole number stops the press: read as none,
    -- it would let the batch run past the one the press stated.
    if request.castLimit ~= nil and positiveInt(request.castLimit) == nil then
        return nil, "validation_failed"
    end
    local recipe = type(action.recipe) == "table" and action.recipe or nil
    local stamps = self:WorkflowReceiptStamps(uid, live or shown) or {}
    return {
        lane = "plan",
        taskUid = uid,
        taskRevision = live or shown,
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        wantedProfession = recipe and recipe.profession or nil,
        recipeName = recipe and recipe.name or nil,
        spellId = positiveInt(recipe and recipe.spellId),
        outputItemId = tonumber(tostring(action.outputItemKey or ""):match("^i:(%d+)")),
        outputQtyPerCraft = positiveInt(action.outputQtyPerCraft) or 1,
        reagents = type(action.reagents) == "table" and action.reagents or {},
        requested = positiveInt(action.qty) or 1,
        -- The CALLER's own ceiling on this batch, carried as an INPUT so the
        -- re-derivation inside the click reads it too. See condition 14b.
        castLimit = positiveInt(request.castLimit),
        -- The plan's craft options, read by condition 8b.
        applyConcentration = action.applyConcentration == true,
        itemTargetRule = action.itemTargetRule,
    }
end

-- ── The LOCAL lane's inputs ─────────────────────────────────────────────────
-- No plan is read: this lane works with no website, helper, sync or consent. The request
-- is the surface's reading of a client row, held to a shape (bounded `i:` materials, a
-- spell id or result item, the quantity uncoerced); an unreadable material list is refused.
local function localInputs(self, request)
    local key = type(request.key) == "string" and request.key or nil
    local spellId = positiveInt(request.spellId)
    if spellId == nil and key ~= nil then
        spellId = positiveInt(tonumber(key:match("^s:(%d+)$")))
    end
    local outputItemId = positiveInt(request.itemId)
    if outputItemId == nil and key ~= nil then
        outputItemId = positiveInt(tonumber(key:match("^i:(%d+)$")))
    end

    local list = type(request.reagents) == "table" and request.reagents or {}
    if #list == 0 or #list > MAX_LOCAL_REAGENTS then
        return nil, "validation_failed"
    end
    local reagents = {}
    for index = 1, #list do
        local entry = list[index]
        local itemKey = type(entry) == "table" and entry.k or nil
        local qty = type(entry) == "table" and positiveInt(entry.q) or nil
        if type(itemKey) ~= "string" or not itemKey:match("^i:%d+")
            or qty == nil then
            return nil, "validation_failed"
        end
        reagents[index] = { k = itemKey, q = qty, o = entry.o == true }
    end

    -- A quantity or a cast limit that is there and not a count stops the press, as above.
    if (request.qty ~= nil and readCount(request.qty) == nil)
        or (request.castLimit ~= nil and positiveInt(request.castLimit) == nil) then
        return nil, "validation_failed"
    end

    -- No `taskUid` and no `planSequence` below: every receipt this file writes is guarded
    -- on one of them, so the local lane writes no task receipt by this table's shape.
    local profession = request.profession
    return {
        lane = "local",
        -- The request itself, so the click revalidates the same row the pane resolved.
        request = request,
        wantedProfession = type(profession) == "string" and profession or nil,
        recipeName = type(request.recipeName) == "string" and request.recipeName or nil,
        spellId = spellId,
        outputItemId = outputItemId,
        cachedIndex = positiveInt(request.index),
        outputQtyPerCraft = positiveInt(request.outputQtyPerCraft) or 1,
        reagents = reagents,
        -- UNCOERCED on purpose: `readCount` keeps a zero as a zero, and condition 14
        -- is what refuses it. Coercing a zero to one here would craft something the
        -- player asked for none of.
        requested = readCount(request.qty) or 1,
        castLimit = positiveInt(request.castLimit),
    }
end

-- ── The conditions, in one function ─────────────────────────────────────────
-- Run by `prepare` and again by `commit` inside the click; the lane is decided at the top
-- and condition 5 down is identical. `request` is `{ taskUid, taskRevision }` or a local
-- request; returns the resolved call, or nil, the wire word and a diff.
local function revalidate(self, request)
    local function stop(reason, diff)
        return nil, reason, diff
    end

    if type(request) ~= "table" then return stop("validation_failed") end

    -- The lane is decided ONCE, here, and the two resolvers share a signature so
    -- neither can be reached by the other's door.
    local resolve = request.lane == "local" and localInputs or planInputs
    local inputs, reason, diff = resolve(self, request)
    if inputs == nil then return stop(reason or "validation_failed", diff) end

    -- 5. The correct trade-skill line is open, with its own word ("no profession window"
    --    is a one-click fix). A Retail window names its profession and its expansion
    --    child; matching either is the right window.
    local open, openChild = openProfession()
    if open == nil then
        return stop("house_closed", { condition = 5, field = "profession" })
    end
    local wanted = inputs.wantedProfession
    if type(wanted) == "string" and wanted ~= "" and wanted ~= open
        and wanted ~= openChild then
        return stop("house_closed",
            { condition = 5, field = "profession", was = wanted, now = openChild or open })
    end
    -- A linked, guild or crafting-order book opens in the same window under the same
    -- profession name, and its list resolves the recipe: only the player's own is pressed.
    if callable(self.CraftForeignRead) then
        local ok, read = pcall(self.CraftForeignRead, self)
        if ok and type(read) == "string" then
            return stop("house_closed", { condition = 5, field = "foreign", now = read })
        end
    end

    local writeFamily = self:CraftWriteFamily()
    if writeFamily == nil or writeFamily == "craft" then
        -- The Craft API is capture-and-display only in this wave, on every flavor
        -- that has it: an enchant leaves no item behind, so the action's shape
        -- cannot express it and step 6's observation could never fire.
        return stop("adapter_unsupported", { condition = 7, field = "write_family" })
    end

    local spellId = inputs.spellId
    local outputItemId = inputs.outputItemId

    -- 0. The local lane's own condition: the selected row still names this recipe in the
    --    client's list, re-read this frame. Asked after condition 5, since reading the
    --    list needs a window open. A row with no addressable identity falls to condition 7.
    if inputs.lane == "local" then
        local named = true
        if writeFamily == "modern" then
            named = spellId == nil or modernRecipeInfo(spellId) ~= nil
        elseif spellId ~= nil or outputItemId ~= nil then
            local key = cacheKey(open, spellId, outputItemId)
            local seat = resolveLegacyIndex(inputs.cachedIndex or indexCache[key],
                spellId, outputItemId)
            named = seat ~= nil
            -- Cached where it resolved, so condition 7's own re-resolution starts
            -- from a reading rather than walking the window a second time.
            if seat ~= nil then indexCache[key] = seat end
        end
        if not named then
            return stop("revalidation_diff", { condition = 0, field = "row" })
        end
    end

    -- 6. The recipe is still known, and rank still satisfies it.
    local info = modernRecipeInfo(spellId)
    if info ~= nil then
        if info.learned == false then
            return stop("recipe_unavailable", { condition = 6, field = "recipe" })
        end
        local rank, maxRank = tonumber(info.learnedRank), tonumber(info.maxRank)
        if rank ~= nil and maxRank ~= nil and rank < 1 then
            return stop("recipe_unavailable",
                { condition = 6, field = "rank", was = maxRank, now = rank })
        end
    end

    -- 7. The write family can ADDRESS this recipe: modern needs a non-nil spell id,
    --    legacy needs the cached index to re-resolve inside the bounded window.
    local index = nil
    if writeFamily == "modern" then
        if spellId == nil then
            return stop("index_mismatch", { condition = 7, field = "spellId" })
        end
        if info == nil then
            return stop("recipe_unavailable", { condition = 6, field = "recipe" })
        end
    else
        local key = cacheKey(open, spellId, outputItemId)
        index = resolveLegacyIndex(indexCache[key], spellId, outputItemId)
        if index == nil then
            return stop("index_mismatch",
                { condition = 7, field = "index", was = indexCache[key] })
        end
        indexCache[key] = index
    end

    -- 7b. The recipe makes something: an enchant is cast on gear picked after the call,
    --     so the call would fill the cursor and step 6 never observe. Classified by
    --     CraftSchematics.lua's rule so the menu and the click agree.
    if callable(self.CraftTargetBound) then
        local ref = writeFamily == "modern" and spellId or index
        local ok, bound = pcall(self.CraftTargetBound, self, writeFamily, ref)
        if ok and bound == true then
            return stop("adapter_unsupported",
                { condition = 7, field = "requires_target" })
        end
    end

    -- 8. No unpinned reagent slot the compiler did not know about.
    local slot = unpinnedSlot(spellId)
    if slot ~= nil then
        return stop("revalidation_diff",
            { condition = 8, field = "slot", now = slot })
    end

    -- 8b. No craft option this lane cannot apply: neither craft call takes a
    --     concentration flag or an item target, so a task priced with either would be a
    --     different craft.
    if inputs.applyConcentration == true then
        return stop("validation_failed",
            { condition = "8b", field = "applyConcentration", was = true })
    end
    local rule = inputs.itemTargetRule
    if rule ~= nil and rule ~= "none" then
        return stop("validation_failed",
            { condition = "8b", field = "itemTargetRule", was = rule })
    end

    -- 14a. The batch size, before the carried walk (condition 9 counts `q x casts`). A
    --      local batch subtracts no progress; a plan task's takes the larger of the plan's
    --      count and this character's record.
    local requested = inputs.requested
    local done = 0
    if inputs.taskUid ~= nil then
        done = craftsDone(self, inputs.taskUid, inputs.taskRevision)
    end
    local remaining = requested - done
    if remaining < 1 then
        return stop("revalidation_diff",
            { condition = 14, field = "remaining", was = requested, now = done })
    end
    local casts = math.min(castCeiling(), remaining)
    -- 14b. The caller's own limit on this batch, applied here because `commit` re-derives
    --      every condition: a limit written onto a prepared row would be recomputed away.
    --      A limit only lowers.
    local limit = positiveInt(inputs.castLimit)
    if limit ~= nil and limit < casts then casts = limit end
    if casts < 1 then
        return stop("revalidation_diff",
            { condition = 14, field = "casts", now = casts })
    end

    -- 9a. No material the item lock holds (`lockStopId`), of the request's list or of the
    --     client's own. An optional material, which the call is never handed, is not asked.
    local reagents = inputs.reagents
    for i = 1, #reagents do
        local entry = reagents[i]
        if type(entry) == "table" and type(entry.k) == "string" and entry.o ~= true then
            local id = tonumber(entry.k:match("^i:(%d+)"))
            if id ~= nil and lockStopId(id, writeFamily, true) then
                return stop("player_locked", { condition = "9a", field = entry.k })
            end
        end
    end
    local client, whole = clientReagents(self, writeFamily,
        writeFamily == "modern" and spellId or index)
    for _, entry in ipairs(client or {}) do
        local ids = { entry.id }
        for _, other in ipairs(type(entry.alternatives) == "table" and entry.alternatives or {}) do
            ids[#ids + 1] = positiveInt(other)
        end
        for _, id in ipairs(ids) do
            if lockStopId(id, writeFamily, true) then
                return stop("player_locked", { condition = "9a", field = "i:" .. id })
            end
        end
    end

    -- 9. Reagents >= q x casts, from the ONE snapshot this click shares, matched on the
    --    FULL item key including the variant suffix; where the craft call draws on the
    --    banks too, a plain key the bags fall short on takes the client's own count
    --    (`BBB:CraftMaterialCount`, which the crafting rows count with).
    local shot = self:CraftContainerSnapshot()
    for i = 1, #reagents do
        local entry = reagents[i]
        if type(entry) == "table" and type(entry.k) == "string" then
            local need = (positiveInt(entry.q) or 0) * casts
            local have, banks = carriedFor(shot, entry.k), false
            if entry.o ~= true and have < need then
                have, banks = self:CraftMaterialCount(entry.k, have)
            end
            if entry.o ~= true and have < need then
                return stop("insufficient_materials", { condition = 9, field = entry.k,
                    was = need, now = have, banks = banks == true or nil })
            end
        end
    end

    -- 10. No cooldown. An unreadable cooldown is not a cooldown of zero, and it is
    --     not a refusal either: absence means no client read answered, which is the
    --     state most Classic clients are in.
    local cooldown = cooldownSeconds(spellId, index)
    if cooldown ~= nil and cooldown > 0 then
        return stop("on_cooldown",
            { condition = 10, field = "cooldown", now = cooldown })
    end

    -- 11. At least one free bag slot, from the same snapshot.
    if shot.readable and shot.free < 1 then
        return stop("insufficient_bag_space",
            { condition = 11, field = "free", now = shot.free })
    end

    -- 12. Not in combat. An unreadable predicate reads as in combat.
    if inCombat("closed") then return stop("in_combat", { condition = 12 }) end

    -- 13. The session refusal latch is clear.
    if latched then
        return stop("adapter_unsupported",
            { condition = 13, field = "latch", now = latchReason })
    end

    -- 9b, asked last: the client's recipe read whole, and the request's materials the ones it
    --     consumes. A slot it did not read may take a locked stack, and a list compiled against
    --     another recipe is not crafted.
    if not whole then
        return stop("revalidation_diff", { condition = "9b", field = "unread" })
    end
    if not sameMaterials(reagents, client) then
        return stop("revalidation_diff", { condition = "9b", field = "reagents" })
    end

    return {
        lane = inputs.lane,
        request = inputs.request,
        taskUid = inputs.taskUid,
        taskRevision = inputs.taskRevision,
        planSequence = inputs.planSequence,
        deviceRef = inputs.deviceRef,
        writeFamily = writeFamily,
        call = WRITE_CALL[writeFamily],
        spellId = spellId,
        index = index,
        recipeName = inputs.recipeName,
        profession = open,
        outputItemId = outputItemId,
        outputQtyPerCraft = inputs.outputQtyPerCraft,
        requestedQty = requested,
        remaining = remaining,
        casts = casts,
        castLimit = inputs.castLimit,
        reagents = reagents,
        clientReagents = client,
        snapshot = shot,
        asOf = frameClock(),
    }, nil, nil
end

--- The local-lane spelling of a request, stamped so a caller cannot reach the plan
--- lane through this door and cannot attach a task to a craft that has none. A
--- COPY: the surface's own table stays the surface's.
local function asLocal(request)
    if type(request) ~= "table" then return nil end
    local copy = {}
    for key, value in pairs(request) do copy[key] = value end
    copy.lane = "local"
    copy.taskUid, copy.taskRevision = nil, nil
    return copy
end

-- ── The observation window (spec 05 §9.6 step 6) ────────────────────────────
-- Primary: the three spellcast outcomes for unit "player", and the start that names our
-- cast's GUID; secondary: each generation's list events. The bag diff sizes the lot
-- (`observedOutput`) as evidence, floored at 0 and capped at what the casts could yield.
-- It books no reagent list.
local OBSERVE_EVENTS = {
    "UNIT_SPELLCAST_START",
    "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED",
    "UPDATE_TRADESKILL_CAST_STOPPED", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_UPDATE",
    "UPDATE_TRADESKILL_RECAST", "BAG_UPDATE", "BAG_UPDATE_DELAYED",
}

-- The events whose payload names a unit, and so the ones a frame can be asked to
-- deliver for the player alone.
local PLAYER_UNIT_EVENTS = {
    UNIT_SPELLCAST_START = true,
    UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_INTERRUPTED = true,
    UNIT_SPELLCAST_FAILED = true,
}

local observer = nil
local pending = nil

-- ── Every batch, numbered, and how it ended ─────────────────────────────────
-- `CraftSettle` runs inside the observation frame, so its answer is kept under the number
-- `commit` gave the window; a surface reads the outcome of the batch its own click opened.
-- A handful of numbers is every answer a surface can still be asking for.
local BATCH_OUTCOMES_KEPT = 8
local batchSerial = 0
local batchOutcomes = {}

--- The number of the newest batch window this session opened, 0 before the first.
function BBB:CraftBatchSerial()
    return batchSerial
end

--- What batch `serial` settled on — a member of `BBB.WORKFLOW_RECEIPT_RESULTS`, the
--- reason word its receipt carried, and the crafts it booked — or nil for a number
--- never opened, one whose window is still open, and one too old to be kept.
function BBB:CraftBatchOutcome(serial)
    local kept = type(serial) == "number" and batchOutcomes[serial] or nil
    if kept == nil then return nil end
    return kept.result, kept.reasonCode, kept.crafts
end

-- The size of the lot this batch produced: the bag diff, floored at 0 and capped at what
-- the casts could yield; where the diff says nothing, the plan's declared yield for the
-- crafts the batch settled on (a lot with no size is a cost basis with nothing to divide).
local function observedOutput(row, after, crafts)
    local ceiling = row.casts * row.outputQtyPerCraft
    if row.outputItemId ~= nil then
        local before = row.snapshot.byId[row.outputItemId] or 0
        local now = after.byId[row.outputItemId] or 0
        local gained = now - before
        if gained > 0 then
            if gained > ceiling then return ceiling end
            return gained
        end
    end
    return crafts * row.outputQtyPerCraft
end

-- Close the observation window and record what happened. Idempotent: a second call
-- with nothing pending answers nil, which is what makes the read-time deadline and
-- the completion signal two paths to ONE settlement rather than two settlements.
-- The result is a member of `BBB.WORKFLOW_RECEIPT_RESULTS`.
function BBB:CraftSettle()
    local row = pending
    if row == nil then return nil end
    pending = nil

    local after = self:CraftContainerSnapshot()
    local crafts = row.completed
    if crafts > row.casts then crafts = row.casts end
    if crafts < 0 then crafts = 0 end

    local result, reasonCode
    if row.refused ~= nil then
        -- `client_refused` is emitted ONLY where a correlated ADDON_ACTION_* fired
        -- or the call itself raised — never merely because the window elapsed.
        result, reasonCode = "failed", "client_error"
    elseif crafts > 0 then
        -- Confirmed even where the batch was cut short: what the client reported
        -- completing, completed. A partial batch is a smaller `progress.qty`, and
        -- calling it `cancelled` would tell the site to re-queue crafts that
        -- already happened.
        result, reasonCode = "confirmed", nil
    elseif row.interrupted then
        result, reasonCode = "cancelled", "interrupted"
    elseif row.failed then
        result, reasonCode = "failed", "unknown_failure"
    else
        -- No signal registered on this client. `unknown` is the honest answer and it
        -- is NOT failure: a craft that completes at t = 5.2 s is slow, and inferring
        -- completion from an empty bag diff is what a non-item craft always produces.
        result, reasonCode = "unknown", nil
    end

    if row.serial ~= nil then
        batchOutcomes[row.serial] = { result = result, reasonCode = reasonCode,
            crafts = crafts }
        batchOutcomes[row.serial - BATCH_OUTCOMES_KEPT] = nil
    end

    -- Booked before the receipt: `progress.qty` is the task's running total, not this
    -- batch's, since the server keeps max(stored, reported). Condition 14's `craftsDone`,
    -- held to the receipt's int4 bound.
    if crafts > 0 and row.taskUid ~= nil then
        recordProgress(self, row.taskUid, row.taskRevision, crafts)
    end
    local total = crafts
    if row.taskUid ~= nil then
        total = craftsDone(self, row.taskUid, row.taskRevision)
        if total > 2147483647 then total = 2147483647 end
    end

    if row.planSequence ~= nil then
        receipt(self, "action_result_observed", {
            planSequence = row.planSequence,
            deviceRef = row.deviceRef,
            taskUid = row.taskUid,
            taskRevision = row.taskRevision,
            payload = { result = result, progress = { qty = total } },
            reasonCode = reasonCode,
        })
    end

    if crafts > 0 and row.taskUid ~= nil and row.planSequence ~= nil
        and total >= row.requestedQty then
        receipt(self, "task_completed", {
            planSequence = row.planSequence,
            deviceRef = row.deviceRef,
            taskUid = row.taskUid,
            taskRevision = row.taskRevision,
        })
    end

    -- The money row, once per OBSERVED batch. An unobserved one emits NOTHING —
    -- not `crafts: 0` — because a lot minted on a craft nobody observed is a cost
    -- basis the server will attach real reagent purchases to.
    if crafts > 0 then
        ledgerRow(self, {
            basis = "client_event",
            crafts = crafts,
            outputItemId = row.outputItemId,
            outputQty = observedOutput(row, after, crafts),
            recipeName = row.recipeName,
            recipeSpellId = row.spellId,
        })
    end
    return result, crafts
end

-- Whose cast this is. The player casts other spells while a craft is in flight, each a
-- UNIT_SPELLCAST_SUCCEEDED on "player", so the window matches the recipe's spell id (the
-- payload's third argument). Nil-tolerant on both sides: with no spell id to compare,
-- every signal counts rather than every craft settling `unknown`.
local function castIsOurs(unit, spellId)
    -- A unit this client flags as secret cannot be read, so it is not the player's.
    if secret(unit) or unit ~= "player" then return false end
    if pending == nil or pending.spellId == nil then return true end
    local reported = readableNumber(spellId)
    if reported == nil then return true end
    return reported == pending.spellId
end

-- Whether a FAILED or INTERRUPTED ends our cast. Once our cast has started, a stop under
-- another GUID is a second attempt the client refused while ours runs (the window's own
-- Create, a macro), not our cast ending; before any start, it is our call failing to
-- begin. A GUID that cannot be compared counts, as `castIsOurs` counts a spell id.
local function stopIsOurs(unit, guid, spellId)
    if not castIsOurs(unit, spellId) then return false end
    local started = pending.castGUID
    if started == nil or guid == nil or secret(guid) then return true end
    return guid == started
end

-- How much of the named product the bags gained since the batch's snapshot; nil where the
-- batch names none or the bags cannot be read.
local function productGained(row)
    if row.outputItemId == nil or type(row.snapshot) ~= "table" then return nil end
    local ok, after = pcall(BBB.CraftContainerSnapshot, BBB)
    if not ok or type(after) ~= "table" or type(after.byId) ~= "table" then return nil end
    local before = type(row.snapshot.byId) == "table" and row.snapshot.byId[row.outputItemId]
        or 0
    return (after.byId[row.outputItemId] or 0) - before
end

-- Whether the last cast's product has landed, so the batch may settle on its completion.
-- A one-cast batch takes any bag change in the window; a batch waits until the bags settled
-- once per cast or the named product is there in full (an earlier cast's change would book
-- the lot one short), else for the bag update after the last cast, the deadline backstop.
local function lastLotLanded(row)
    if row.casts <= 1 then return row.sawBags == true end
    if (row.bagRounds or 0) >= row.casts then return true end
    local gained = productGained(row)
    return gained ~= nil and gained >= row.casts * (row.outputQtyPerCraft or 1)
end

-- How many crafts' materials have left the carried bags since the batch's snapshot, where every
-- material the request names counts the same; nil where they disagree (one drawn from a bank,
-- saved by the craft or used elsewhere), where it names none or the bags cannot be read.
local function materialCasts(row)
    local list = row.reagents
    if type(list) ~= "table" or type(row.snapshot) ~= "table" then return nil end
    local ok, after = pcall(BBB.CraftContainerSnapshot, BBB)
    if not ok or type(after) ~= "table" then return nil end
    local casts = nil
    for i = 1, #list do
        local entry = list[i]
        local qty = type(entry) == "table" and entry.o ~= true and positiveInt(entry.q) or nil
        if qty ~= nil then
            local gone = math.floor((carriedFor(row.snapshot, entry.k) - carriedFor(after, entry.k)) / qty)
            if casts == nil then casts = gone elseif gone ~= casts then return nil end
        end
    end
    return casts
end

-- Whether a batch the client stopped may settle. Where its materials and its item both show more
-- crafts than the client reported, a report is still to come and settles the batch; where both
-- show exactly the reported crafts, the batch is whole, however its bag rounds came. Otherwise
-- the bags have settled once per reported cast.
local function stoppedLanded(row)
    local made = materialCasts(row)
    local gained = made ~= nil and productGained(row) or nil
    if gained ~= nil then
        local lot = row.completed * (row.outputQtyPerCraft or 1)
        if made > row.completed and gained > lot then return false end
        if made == row.completed and gained == lot then return true end
    end
    return (row.bagRounds or 0) >= row.completed
end

-- Each counted cast pushes the deadline a cast's length plus the observation timeout past
-- now, so a long batch is not settled while the client is still casting.
local function extendDeadline(row)
    local now = frameClock()
    if now == nil or row.deadline == nil then return end
    local left = row.casts - row.completed
    local wanted = now + observeTimeout() + (left > 0 and (row.perCast or 0) or 0)
    if wanted > row.deadline then row.deadline = wanted end
end

-- The plan lane's casts, kept a moment so CraftQueue.lua's cast watch can tell them from
-- the player's own (one list, two origins, never summed). The two frames hear one event
-- in either order, so this keeps the last few counted cast GUIDs beside the pending lane.
local PLAN_CASTS_KEPT = 8
local planCasts = {}
-- A counted plan cast whose GUID the client handed back unreadable: its spell and the frame it
-- was heard in, which is the frame the cast watch hears the same event in.
local planCastUnnamed = { spell = nil, at = nil }

local function rememberPlanCast(guid, spellId)
    if pending == nil or pending.lane ~= "plan" then return end
    if guid == nil or secret(guid) then
        -- Known again by its spell alone, so a cast whose spell cannot be read is not kept.
        local spell = readableNumber(spellId)
        if spell ~= nil then planCastUnnamed.spell, planCastUnnamed.at = spell, frameClock() end
        return
    end
    planCasts[#planCasts + 1] = guid
    if #planCasts > PLAN_CASTS_KEPT then table.remove(planCasts, 1) end
end

-- A window past its deadline that no read has closed yet. It closes before it hears
-- anything more: a cast after the deadline may be the player's own, from the
-- profession window, and the read-time close would not have counted it.
local function windowLapsed()
    local now = frameClock()
    return now ~= nil and pending.deadline ~= nil and now >= pending.deadline
end

-- The observation frame's handler. It RECORDS and settles; it never acts, and it
-- never issues the next call — that is the property "nothing chains" is made of.
local function onObserveEvent(_, event, a1, a2, a3)
    if event == "BAG_UPDATE" or event == "BAG_UPDATE_DELAYED" then
        invalidateSnapshot()
        if pending == nil then return end
        if windowLapsed() then
            BBB:CraftSettle()
            return
        end
        pending.sawBags = true
        -- The settle the completed batch was waiting for: `DoTradeSkill` reports the cast
        -- inside the call and the bags change in a later packet. BAG_UPDATE_DELAYED, not
        -- BAG_UPDATE, which fires per bag before the frame coalesces.
        if event == "BAG_UPDATE_DELAYED" then
            pending.bagRounds = (pending.bagRounds or 0) + 1
            -- A batch the client stopped short of its count (`stopped`, below)
            -- settles once the bags have settled once per cast it reported.
            if pending.completed >= pending.casts
                or (pending.stopped and stoppedLanded(pending)) then
                BBB:CraftSettle()
            end
        end
        return
    end
    if pending == nil then return end
    if windowLapsed() then
        BBB:CraftSettle()
        return
    end
    if event == "UNIT_SPELLCAST_START" then
        -- Only a start of the recipe's own spell names our cast; each cast of a batch
        -- starts under its own GUID, so the latest is the one running.
        if castIsOurs(a1, a3) and pending.spellId ~= nil
            and readableNumber(a3) == pending.spellId
            and type(a2) == "string" and not secret(a2) then
            pending.castGUID = a2
        end
        return
    end
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        if not castIsOurs(a1, a3) then return end
        pending.sawSignal = true
        pending.completed = pending.completed + 1
        -- The cast that ran is over: the next cast of the batch names itself with its
        -- own START, and a stop before that is our next call failing to begin.
        pending.castGUID = nil
        rememberPlanCast(a2, a3)
        -- A batch whose last lot already landed settles HERE, which is the order a
        -- client that reports the cast late takes; one whose bags have not moved
        -- waits for the branch above, backstopped by the read-time deadline.
        if (pending.completed >= pending.casts and lastLotLanded(pending))
            or (pending.stopped and stoppedLanded(pending)) then
            BBB:CraftSettle()
            return
        end
        extendDeadline(pending)
        return
    end
    if event == "UNIT_SPELLCAST_FAILED" then
        if not stopIsOurs(a1, a2, a3) then return end
        pending.sawSignal = true
        pending.failed = true
        BBB:CraftSettle()
        return
    end
    if event == "UNIT_SPELLCAST_INTERRUPTED" then
        if not stopIsOurs(a1, a2, a3) then return end
        pending.sawSignal = true
        pending.interrupted = true
        BBB:CraftSettle()
        return
    end
    if event == "UPDATE_TRADESKILL_CAST_STOPPED" then
        pending.sawSignal = true
        -- The end of every modern batch, fired in the last cast's frame before its product
        -- reaches the bags (Blizzard's crafting page takes its cast bar down here). After a
        -- reported cast it only marks the batch ending; a later bag update settles it
        -- (`stoppedLanded`). A stop before any cast is a cancelled batch.
        if pending.completed > 0 then
            pending.stopped = true
            return
        end
        pending.interrupted = true
        BBB:CraftSettle()
        return
    end
    -- The two list events are the secondary signal: they say the client did
    -- something, never how much of it, so they mark the window and settle nothing.
    pending.sawSignal = true
end

-- The observation frame, built on the first question this family is asked, not at load:
-- a player who never opens the crafting section pays for no frame. The container snapshot
-- arms it too, since its memo is invalidated by this frame's BAG_UPDATE half.
ensureObserver = function()
    if observer ~= nil then return true end
    if not callable(_G.CreateFrame) then return false end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" then return false end
    observer = frame
    if callable(frame.SetScript) then
        pcall(frame.SetScript, frame, "OnEvent", onObserveEvent)
    end
    if callable(frame.RegisterEvent) then
        -- Each registration under its own pcall (RegisterEvent raises on an unknown
        -- event). The spellcast events are registered for the player alone where the
        -- frame can (Retail 12.x marks other units' payloads secret); `castIsOurs` filters too.
        for index = 1, #OBSERVE_EVENTS do
            local name = OBSERVE_EVENTS[index]
            if PLAYER_UNIT_EVENTS[name] and callable(frame.RegisterUnitEvent) then
                pcall(frame.RegisterUnitEvent, frame, name, "player")
            else
                pcall(frame.RegisterEvent, frame, name)
            end
        end
    end
    return true
end

-- The session's shared protection listener, armed immediately before a protected call:
-- Probe.lua's is armed only by `/bbb probe`, and arming at load would put a frame on every
-- client that loads this file.
local function armRefusalChannel(self)
    if callable(self.ArmProtectionListener) then
        pcall(self.ArmProtectionListener, self)
    end
end

--- Register the family with the adapter registry. Called from `Core.lua`'s enable
--- ladder, and deliberately the ONLY thing that happens at enable: this family
--- builds no frame and takes no registration until a player actually reaches for it.
function BBB:InitCraftAdapter()
    return self:CraftEnsureAdapter()
end

-- ── describe: capability only ───────────────────────────────────────────────

--- What this family can do on this client right now. Pure client reads, never a
--- number and never a server request, so `/bbb verify` and an idle panel may call it
--- at any time.
function BBB:CraftDescribe()
    self:CraftEnsureAdapter()
    if not callable(self.ActionFamilyEnabled) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, FAMILY)
    if not ok or enabled ~= true then
        return { available = false, reason = "kill_switch_off", generation = "n/a" }
    end
    local writeFamily = self:CraftWriteFamily()
    if writeFamily == nil or writeFamily == "craft" then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if latched then
        return { available = false, reason = "unverified_client", generation = "n/a" }
    end
    if openProfession() == nil then
        return { available = false, reason = "frame_closed", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── dryRun: the idle verdict, as a closed code ──────────────────────────────

--- The idle verdict for a task, as a member of `BBB.ACTION_DRY_RUN_CODES` and never
--- a number: a verdict carrying a figure would make an idle panel a price surface.
function BBB:CraftDryRun(task)
    local uid = type(task) == "table" and task.taskUid or task
    if type(uid) ~= "string" then return "no_task" end
    local row = self:CraftDescribe()
    if not row.available then
        if row.reason == "frame_closed" then return "panel_not_opened" end
        if latched then return "blocked_protection" end
        return "unknown"
    end
    local resolved, reason = revalidate(self, { taskUid = uid })
    if resolved ~= nil then return "ready" end
    if reason == "house_closed" then return "panel_not_opened" end
    if reason == "adapter_unsupported" then return "blocked_protection" end
    if reason == "plan_stale" then return "revalidation_diff" end
    if reason == "insufficient_materials" or reason == "insufficient_bag_space"
        or reason == "player_locked"
        or reason == "revalidation_diff" or reason == "wrong_character"
        or reason == "wrong_realm" or reason == "recipe_unavailable"
        or reason == "index_mismatch" or reason == "on_cooldown" then
        return "revalidation_diff"
    end
    return "unknown"
end

-- ── The two named entry points (spec 05 §9.4) ───────────────────────────────

-- Whether this task could run right now, and the wire word for why not. Reads only:
-- no protected call, no client write, no receipt. Answers whether it could, and
-- the wire reason code where it could not.
function BBB:CraftTaskCanRun(task)
    local uid = type(task) == "table" and task.taskUid or task
    local revision = type(task) == "table" and task.taskRevision or nil
    -- The row's own cast limit, so the batch this answers with is the batch the
    -- press will make rather than the ceiling's.
    local limit = type(task) == "table" and task.castLimit or nil
    if type(uid) ~= "string" then return false, "validation_failed" end
    if not callable(self.ActionFamilyEnabled) then return false, "adapter_unsupported" end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, FAMILY)
    if not ok or enabled ~= true then return false, "adapter_disabled" end
    local resolved, reason, diff = revalidate(self, { taskUid = uid, taskRevision = revision,
        castLimit = limit })
    -- A refusal's diff rides out as a FOURTH return, so the arm can say the stop's own
    -- sentence (`BBB:CraftStopText`) rather than only its wire word's.
    if resolved == nil then return false, reason, nil, diff end
    -- The resolved batch rides out as a third return, so the confirm pane can state it.
    return true, nil, resolved
end

-- ── prepare ─────────────────────────────────────────────────────────────────

-- The full live revalidation, run before the confirmation is offered. Answers the
-- prepared record, or the refusal word and — where an input moved — the diff.
function BBB:CraftPrepare(request)
    if type(request) ~= "table" then return nil, "validation_failed" end
    return revalidate(self, request)
end

-- ── The local lane's named entry ────────────────────────────────────────────

-- Whether the selected row could be crafted now, and the wire word for why not. Reads
-- only. The kill switch is asked first, by name, as `CraftTaskCanRun` does: one switch
-- takes both lanes down.
function BBB:CraftLocalCanRun(request)
    if type(request) ~= "table" then return false, "validation_failed" end
    if not callable(self.ActionFamilyEnabled) then return false, "adapter_unsupported" end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, FAMILY)
    if not ok or enabled ~= true then return false, "adapter_disabled" end
    local resolved, reason, diff = revalidate(self, asLocal(request))
    if resolved == nil then return false, reason, nil, diff end
    -- The resolved batch rides out as a THIRD return, as `CraftTaskCanRun`'s does, so
    -- a press can state the batch it will make from the pass that computed it.
    return true, nil, resolved
end

-- ── commit: the one place a craft call is reachable ─────────────────────────

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return ActionKit.commitRefusal(prepared, reason, diff, "casts", latched)
end

-- Only OUR call's refusal latches the family (ActionKit.refusalVerdict).
local refusalVerdict = ActionKit.refusalVerdict

-- THE ONE FUNCTION IN THIS FILE THAT NAMES A CRAFT CALL. Everything above prepares
-- it and everything below observes it.
local function performCraft(family, resolved)
    -- The lock asked again beside the call, so no reordering above can reach a craft over a
    -- material it holds. The third answer says it stopped.
    local ids = {}
    for _, entry in ipairs(type(resolved.reagents) == "table" and resolved.reagents or {}) do
        local id = type(entry) == "table" and entry.o ~= true and type(entry.k) == "string"
            and tonumber(entry.k:match("^i:(%d+)")) or nil
        if id ~= nil then ids[#ids + 1] = id end
    end
    for _, entry in ipairs(type(resolved.clientReagents) == "table" and resolved.clientReagents
        or {}) do
        ids[#ids + 1] = entry.id
        for _, other in ipairs(type(entry.alternatives) == "table" and entry.alternatives or {}) do
            ids[#ids + 1] = positiveInt(other)
        end
    end
    for _, id in ipairs(ids) do
        if BBB.Containers.playerHeldKey("i:" .. id)
            or (craftsFromBanks(family) and awayLocked(id, true)) then
            return false, false, true
        end
    end
    if family == "modern" then
        local ns = rawget(_G, "C_TradeSkillUI")
        if type(ns) ~= "table" or not callable(ns.CraftRecipe) then return false, true end
        -- `craftingReagents` is deliberately NOT passed, which is legal only because
        -- condition 8 has already refused every recipe with an unpinned slot.
        local ok = pcall(ns.CraftRecipe, resolved.spellId, resolved.casts)
        return true, not ok
    end
    if not callable(_G.DoTradeSkill) then return false, true end
    local ok = pcall(_G.DoTradeSkill, resolved.index, resolved.casts)
    return true, not ok
end

local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end

    -- The kill switches, first and every time: a family switched off between the arm
    -- and the click performs nothing, and the receipt says which switch it was.
    local row = self:CraftDescribe()
    if not row.available then
        local reason = "adapter_unsupported"
        if row.reason == "kill_switch_off" then reason = "adapter_disabled" end
        if row.reason == "frame_closed" then reason = "house_closed" end
        return commitRefusal(self, prepared, reason)
    end

    -- The receipt queue, asked BEFORE anything economic happens. A queue full of
    -- money rows means the evidence for this craft could not be kept, and refusing
    -- to arm is the only branch that neither drops evidence nor grows the file.
    if callable(self.WorkflowReceiptCapacity) then
        local ok, capacity = pcall(self.WorkflowReceiptCapacity, self)
        if ok and type(capacity) == "table" and capacity.full == true then
            return commitRefusal(self, prepared, "throttled")
        end
    end

    -- A batch in flight is not a second click's business. A window past its deadline is
    -- closed first (a click is a read), or a client that never reports a bag change would
    -- hold the family unarmable.
    if pending ~= nil then self:CraftObserve() end
    if pending ~= nil then
        return commitRefusal(self, prepared, "throttled")
    end

    -- The same row is revalidated inside the click that was resolved outside it, and the
    -- cast limit rides along, since `revalidate` recomputes `casts` from the ceiling.
    local limit = positiveInt(prepared.castLimit)
    local resolved, reason, diff
    if prepared.lane == "local" then
        local request = prepared.request
        if limit ~= nil and type(request) == "table" and request.castLimit ~= limit then
            -- A COPY: the surface's own table stays the surface's.
            local carried = {}
            for key, value in pairs(request) do carried[key] = value end
            carried.castLimit = limit
            request = carried
        end
        resolved, reason, diff = revalidate(self, request)
    else
        resolved, reason, diff = revalidate(self, {
            taskUid = prepared.taskUid, taskRevision = prepared.taskRevision,
            castLimit = limit,
        })
    end
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end

    if resolved.planSequence ~= nil then
        receipt(self, "action_attempted", {
            planSequence = resolved.planSequence,
            deviceRef = resolved.deviceRef,
            taskUid = resolved.taskUid,
            taskRevision = resolved.taskRevision,
        })
    end

    -- The session's ONE refusal listener, armed HERE rather than at load: a client
    -- that reports a refusal reports it AFTER the call, so the channel has to be
    -- open before this line and not one frame earlier.
    armRefusalChannel(self)
    ensureObserver()

    local token = nil
    if callable(self.ArmWorkflowAction) then
        local ok, armed = pcall(self.ArmWorkflowAction, self, resolved.taskUid,
            resolved.call)
        if ok then token = armed end
    end

    -- The window opens BEFORE the call: the client may report a completion inside
    -- the call itself, and a window opened afterwards would miss it. It takes the
    -- next batch number first, so a settlement inside the call is kept under it.
    batchSerial = batchSerial + 1
    local perCast = castSeconds(resolved.spellId) or perCastSeconds()
    pending = {
        serial = batchSerial,
        -- Which lane pressed: the queue's cast watch reads it (`CraftCastIsPlanLane`).
        lane = resolved.lane,
        perCast = perCast,
        bagRounds = 0,
        taskUid = resolved.taskUid,
        taskRevision = resolved.taskRevision,
        planSequence = resolved.planSequence,
        deviceRef = resolved.deviceRef,
        casts = resolved.casts,
        requestedQty = resolved.requestedQty,
        outputItemId = resolved.outputItemId,
        outputQtyPerCraft = resolved.outputQtyPerCraft,
        recipeName = resolved.recipeName,
        spellId = resolved.spellId,
        snapshot = resolved.snapshot,
        -- Read by `stoppedLanded` to tell a craft not yet reported from a proc.
        reagents = resolved.reagents,
        completed = 0,
        failed = false,
        interrupted = false,
        sawSignal = false,
        startedAt = frameClock(),
        deadline = (frameClock() or 0) + observeTimeout()
            + batchAllowance(resolved.spellId, resolved.casts),
    }

    local made, raised, locked = performCraft(resolved.writeFamily, resolved)

    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end
    if locked then
        pending = nil
        return commitRefusal(self, resolved, "player_locked", { condition = "9a" })
    end

    if refused ~= nil or raised then
        if pending ~= nil then pending.refused = refused or "client_refused" end
        -- The latch only: `commitRefusal` mints the click's one `task_blocked`, and a
        -- second one here put two rows on the wire for one refused click.
        if refused ~= nil then latch(self, refused) end
        self:CraftSettle()
        return commitRefusal(self, resolved, refused or "client_refused")
    end
    if not made then
        pending = nil
        return commitRefusal(self, resolved, "adapter_unsupported")
    end

    -- The batch may already have settled inside the call on a client that reports
    -- synchronously, which is why the answer is read back rather than assumed.
    return {
        ok = true,
        taskUid = resolved.taskUid,
        casts = resolved.casts,
        call = resolved.call,
        settled = pending == nil,
        refusal = nil,
    }
end

-- Perform ONE batch. Reachable from a real `OnClick` and from nowhere else: no
-- timer, event handler or `OnUpdate` path in this file reaches it, and nothing
-- chains — the next craft needs the next click. The result is
-- `{ ok, taskUid, casts, call, refusal, guided }`.
function BBB:CraftCommit(prepared)
    return commit(self, prepared)
end

--- Bind a control's click to this family's commit: the one place a click reaches the
--- craft call, since the file that makes a protected call must be reachable from the
--- click. `context.prepared` is what the press resolved; `context.onResult`, when present,
--- is handed the commit's answer (a raise inside it is contained).
function BBB:CraftBindCommit(button, context)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = BBB:CraftCommit(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- ── observe ─────────────────────────────────────────────────────────────────

--- What the client has said so far about the batch `prepared` named. Reads only, and
--- the read-time deadline is what closes a window nobody reported on — the same
--- shape the registry's arm window and the plan choke both take.
function BBB:CraftObserve()
    if pending == nil then return nil end
    local now = frameClock()
    if now ~= nil and pending.deadline ~= nil and now >= pending.deadline then
        local result = self:CraftSettle()
        return result
    end
    return "pending"
end

--- Whether a player cast of `spellId` (GUID `castGUID`) belongs to a batch the PLAN
--- lane pressed: its window is open for that spell, or it counted that very cast a
--- moment ago. Reads only. CraftQueue.lua's cast watch asks it so a task's craft never
--- also counts down the player's own queued row for the same recipe. A window past its
--- deadline claims no new cast, whether or not a read has closed it yet.
function BBB:CraftCastIsPlanLane(spellId, castGUID)
    local id = readableNumber(spellId)
    local named = castGUID ~= nil and not secret(castGUID)
    -- A cast with neither a spell nor a GUID that can be read is nobody's.
    if id == nil and not named then return false end
    if named then
        for index = 1, #planCasts do
            if planCasts[index] == castGUID then return true end
        end
    elseif planCastUnnamed.at ~= nil and planCastUnnamed.at == frameClock()
        and planCastUnnamed.spell ~= nil and id == planCastUnnamed.spell then
        return true
    end
    if pending == nil or pending.lane ~= "plan" or windowLapsed() then return false end
    return pending.spellId == nil or id == nil or id == pending.spellId
end

-- ── The registry entry ──────────────────────────────────────────────────────
-- Registered lazily on the first question: `RegisterActionAdapter` asserts a nil slot in
-- per-session state, so claiming it at load would refuse every later registration.
local registered = {}

--- Register the craft family with `Actions.lua` if it is not already there.
--- Idempotent and never raises.
function BBB:CraftEnsureAdapter()
    return ActionKit.ensureFamily(self, FAMILY, function()
        return {
            family = FAMILY,
            -- The family's own third vote, under the registry's master and per-family
            -- switches: the crafting surface's kill switch takes this family down too,
            -- because a switched-off surface must not leave a live commit behind.
            enabled = function() return BBB.CRAFTING_ENABLED ~= false end,
            describe = function() return BBB:CraftDescribe() end,
            dryRun = function(task) return BBB:CraftDryRun(task) end,
            prepare = function(request) return BBB:CraftPrepare(request) end,
            -- Nothing is configured on a secure frame for this family: the craft call is
            -- an ordinary call from our own OnClick, so the arm is bookkeeping the
            -- registry owns and this answers that it has nothing of its own to do.
            arm = function() return true end,
            commit = function(prepared) return BBB:CraftCommit(prepared) end,
            observe = function() return BBB:CraftObserve() end,
        }
    end, registered)
end

-- ── The confirm affordance on the crafting pane ─────────────────────────────
-- The button is this file's (it makes the protected call); the pane is Crafting.lua's,
-- handed here, and nothing else on it is touched.
local confirm = { button = nil, reason = nil, batch = nil, panel = nil, prepared = nil,
    spec = nil, seam = nil }

-- The local lane's own affordances, the Recipes tab's (`recipes`) and the queue's local
-- rows' (`queue`), each its own record: one record would let a press on one tab commit
-- whatever the other last resolved. The plan lane's `confirm` above is a third.
local DEFAULT_LOCAL_LANE = "recipes"
local localConfirms = {}
-- Defined with the press that opens a profession's window, further down this file.
local withdrawOpen

local function localRecord(lane)
    if type(lane) ~= "string" or lane == "" then lane = DEFAULT_LOCAL_LANE end
    local record = localConfirms[lane]
    if record == nil then
        record = { button = nil, reason = nil, panel = nil, prepared = nil, spec = nil,
            seam = nil }
        localConfirms[lane] = record
    end
    return record
end

-- Asked of the press itself: the widget decides when its Enable press is offered, and
-- with no crafting pane built (`/bbb craft` with the window shell off) there is none.
tryOffered = function()
    local function shows(record)
        local try = type(record.button) == "table" and record.button.tryMechanism or nil
        if type(try) ~= "table" or not callable(try.IsShown) then return false end
        local ok, shown = pcall(try.IsShown, try)
        return ok and shown == true
    end
    if shows(confirm) then return true end
    for _, record in pairs(localConfirms) do
        if shows(record) then return true end
    end
    return false
end

local function setReasonText(record, text)
    local region = record.reason
    if region == nil or not callable(region.SetUntrusted) then return false end
    local ok = pcall(region.SetUntrusted, region, text)
    return ok
end

-- The batch line, a region apart from the reason: the player confirms the batch the press
-- will actually make (the resolved `casts`, not the ceiling), and a row that cannot run
-- states none. The Recipes tab's record has no batch region (its pane's `casts` cell says
-- it), so this answers false there.
local function setBatchText(record, text)
    local region = record.batch
    if region == nil or not callable(region.SetUntrusted) then return false end
    local ok = pcall(region.SetUntrusted, region, text)
    return ok
end

local function batchLine(casts)
    local n = positiveInt(casts)
    if n == nil then return nil end
    return BBB.FormatLabel("CRAFT_BATCH_SIZE", "This press makes %d.", n)
end

-- ── The difference a stop draws ─────────────────────────────────────────────
-- The diff fields the bar's diff panel can label (UI/Confirm.lua's closed set): a
-- revision as the plan's age, a reagent line as needed against held. Others stop on the
-- sentence alone.
local DIFF_FIELD_FOR = {
    revision = { key = "planFreshness", kind = "count" },
}
local REAGENT_FIELD = { key = "qty", kind = "count" }

-- What a stop hands the confirm widget: the craft's own word as the reason (the bar says
-- it in the adapter's sentence), and the moved field where the panel can draw one.
local function stopDiff(word, diff)
    local fields = {}
    if type(diff) == "table" then
        local field = diff.field
        local shape = DIFF_FIELD_FOR[field]
        if shape == nil and type(field) == "string" and field:match("^i:%d+") then
            shape = REAGENT_FIELD
        end
        if shape ~= nil and diff.was ~= nil and diff.now ~= nil and diff.was ~= diff.now then
            fields[1] = { key = shape.key, kind = shape.kind, was = diff.was, now = diff.now }
        end
    end
    return { reason = word, fields = fields }
end

-- ── The commit seam ─────────────────────────────────────────────────────────
-- The confirm press's OnClick is the widget's own, so the craft call is bound through
-- `BBB:CraftBindCommit` onto a hidden, mouse-less seam button whose click the press's
-- `perform` runs inside the player's own. Answers the commit's table, or nil.
local function pressSeam(record)
    local seam = record.seam
    if seam == nil then
        if not callable(UI.Button) or type(record.panel) ~= "table" then return nil end
        local ok, made = pcall(UI.Button, record.panel, { width = 1, height = 1 })
        if not ok or type(made) ~= "table" then return nil end
        if callable(made.EnableMouse) then pcall(made.EnableMouse, made, false) end
        if callable(made.Hide) then pcall(made.Hide, made) end
        record.seam = made
        seam = made
    end
    local answer = nil
    local bound = BBB:CraftBindCommit(seam, {
        prepared = record.prepared,
        onResult = function(result) answer = result end,
    })
    if not bound or not callable(seam.GetScript) then return nil end
    local handler = seam:GetScript("OnClick")
    if not callable(handler) then return nil end
    handler(seam, "LeftButton")
    return answer
end

-- A press given hooks (`BBB:CraftLocalPressHooks`) follows the batch its own click opened
-- (`record.serial`): its wait lasts while the adapter's window for that batch is open, and
-- it settles on the adapter's own answer once the window closes, so a long batch never
-- reads as an outcome nobody saw. Answers whether it settled.
local function settleFollowed(record)
    local press, serial = record.button, record.serial
    if press == nil or serial == nil or not callable(press.Settle)
        or not callable(press.Phase) then
        return false
    end
    local okPhase, phase = pcall(press.Phase, press)
    if not okPhase or (phase ~= "pending" and phase ~= "blizzard_confirm") then return false end
    if pending ~= nil and pending.serial == serial then BBB:CraftObserve() end
    if pending ~= nil and pending.serial == serial then return false end
    record.serial = nil
    local kept = batchOutcomes[serial]
    local result = kept and kept.result or "unknown"
    local code = kept and kept.reasonCode or nil
    if result == "failed" then setReasonText(record, BBB:CraftRefusalText(code)) end
    pcall(press.Settle, press, result, code)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.settled) then pcall(hooks.settled, result, code) end
    return true
end

-- Whether the press stands inside the settle time of taking the window-opening press's place.
-- A swap the frame clock could not date (`false`), or a now it cannot read, is still settling.
local function swapSettling(record)
    local at, now = record.swapAt, frameClock()
    if at == nil then return false end
    if at == false or now == nil then return true end
    return now - at < (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0)
end

-- What a following press's click would craft, as one value, for the widget's stood rule: a
-- press with hooks acts only once its recipe, count, limit and window have stood on screen.
local function pressFigures(record, ctx)
    local request = record.hooks ~= nil and type(ctx) == "table" and ctx.request or nil
    if type(request) ~= "table" then return nil end
    return table.concat({ tostring(request.key), tostring(request.qty), tostring(request.castLimit),
        tostring(request.profession) }, "|")
end

local function followWatching(record)
    if record.serial == nil then return false end
    if pending ~= nil and pending.serial == record.serial and not windowLapsed() then
        return true
    end
    return settleFollowed(record)
end

-- A press with hooks asks its surface last, inside the click and ahead of anything queued or
-- made, whether what the press was armed from still stands (`hooks.check`); false, or a raise,
-- stops the click there with the family's changed-input stop.
local function hooksHold(record)
    local hooks = record.hooks
    if hooks == nil or not callable(hooks.check) then return true end
    local ok, holds = pcall(hooks.check)
    return ok and holds ~= false
end

-- The press's `perform`. A refusal the client attributed to this call is the ladder's
-- `refused_by_client`, so the widget degrades the family and the press is rebuilt as
-- the guided row (the adapter has already latched); every other refusal is the
-- craft's own word, said on the reason line before the widget renders the stop. A press
-- with hooks runs its `before` inside the click ahead of the commit, and its `after`
-- once the commit opened a batch.
local function performFor(record)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.before) then pcall(hooks.before) end
    record.serial = nil
    local opened = batchSerial
    local result = pressSeam(record)
    if type(result) ~= "table" then return false, "no_perform" end
    if result.ok then
        if hooks ~= nil and batchSerial > opened then
            record.serial = batchSerial
            if callable(hooks.after) then pcall(hooks.after, batchSerial, record.prepared) end
        end
        setReasonText(record, nil)
        return true
    end
    local word = type(result.refusal) == "table" and result.refusal.reason or nil
    local diff = type(result.refusal) == "table" and result.refusal.diff or nil
    setReasonText(record, BBB:CraftStopText(word, diff))
    if word == "action_blocked" or word == "action_forbidden" then
        return false, "refused_by_client"
    end
    return false, word or "client_error"
end

-- How the press ended, heard by the file that owns it: a failure the craft has a sentence
-- for is said on the reason line whichever path settled it; a finished, cancelled or
-- unknown batch clears an earlier sentence. `attempted` and `blocked` are the click's own.
local function outcomeFor(record)
    return function(_ctx, result, code)
        if result == "attempted" or result == "blocked" then return end
        if result == "failed" then
            local text = BBB:CraftRefusalText(code)
            if text ~= nil then setReasonText(record, text) end
            return
        end
        setReasonText(record, nil)
    end
end

local remountConfirm

-- One builder for both affordances; the lanes differ only in the request and the pane's
-- handles. Answers the press, or nil where the widget refused to build one.
local function buildPress(record, panel, spec)
    local mechanism = "insecure-call"
    if callable(UI.ConfirmMechanism) then
        local ok, answer = pcall(UI.ConfirmMechanism, FAMILY)
        if ok and type(answer) == "string" then mechanism = answer end
    end
    local ok, button = pcall(UI.ConfirmButton, panel, {
        family = FAMILY,
        mechanism = mechanism,
        -- The queue's presses craft its NEXT row; the Recipes tab's crafts the recipe
        -- on screen and says so in its own word (`BBB:CraftMountLocalConfirm`).
        caption = spec.captionKey == nil and "CRAFT_NEXT" or nil,
        key = spec.captionKey, fallback = spec.captionFallback,
        width = spec.width or 150,
        point = spec.point,
        -- The guided fallback, declared at build: this family is player-executes on the
        -- modern generation, and a confirmation without it refuses to build there, leaving
        -- the queue with no affordance. The generic instruction is `UI.GuidedText`'s.
        guided = { instructionId = "GENERIC" },
        -- Cache-only by contract: every read below is one the client already holds,
        -- and the asynchronous half — opening a profession window, walking a list —
        -- belongs to the surface, before the click.
        revalidate = function(ctx)
            local request = ctx and ctx.request or {}
            local resolved, reason, diff = revalidate(BBB, request)
            if resolved ~= nil and not hooksHold(record) then
                resolved, reason, diff = nil, "revalidation_diff", nil
            end
            if resolved ~= nil then
                record.prepared = resolved
                return true
            end
            setReasonText(record, BBB:CraftStopText(reason, diff))
            -- A refusal at the click is a `task_blocked` receipt (spec 05 §5.7); at an arm
            -- or paint it mints nothing. A local request has no task to block.
            blockedReceipt(BBB, request, reason)
            return false, stopDiff(reason, diff)
        end,
        perform = function() return performFor(record) end,
        outcome = outcomeFor(record),
        -- A press that follows its own batch waits while it runs (`followWatching`).
        stillWatching = function() return followWatching(record) end,
        -- Drawn not ready while it settles where the window-opening press stood, and a
        -- following press while what it would craft has not stood (`pressFigures`).
        drawSettle = function() return record.hooks ~= nil or swapSettling(record) end,
        figuresOf = function(ctx) return pressFigures(record, ctx) end,
        -- Heard twice over: the Enable press moving the family UP (the player's decision
        -- to spend another call, which lifts the session latch as `/bbb craft reset`
        -- does), and a client refusal moving it back DOWN, which does not.
        onMechanismChanged = function(_, moved)
            if moved ~= nil and moved ~= "player-executes" then BBB:CraftClearLatch() end
            remountConfirm(record)
        end,
    })
    if not ok or button == nil then return nil end
    return button
end

local function mountConfirm(record, panel, spec)
    if type(panel) ~= "table" then return false end
    if record.button ~= nil and record.panel == panel then return true end
    if not callable(UI.ConfirmButton) or not callable(UI.Label) then return false end
    record.panel, record.spec = panel, spec
    local button = buildPress(record, panel, spec)
    if button == nil then
        record.panel = nil
        return false
    end
    record.button = button
    panel[spec.buttonKey] = button
    local okReason, region = pcall(UI.Label, panel, {
        font = "small", color = "text.low", wrap = true,
        point = { "BOTTOMRIGHT", button, "BOTTOMLEFT", -8, 0 },
    })
    if okReason and region ~= nil then
        record.reason = region
        panel[spec.reasonKey] = region
    end
    -- The batch line, above the button: it describes what the press does. Only the
    -- queue's lane has a key for it.
    if spec.batchKey ~= nil then
        local okBatch, batch = pcall(UI.Label, panel, {
            font = "small", color = "text.mid",
            point = { "BOTTOMRIGHT", button, "TOPRIGHT", 0, 4 },
        })
        if okBatch and batch ~= nil then
            record.batch = batch
            panel[spec.batchKey] = batch
        end
    end
    return true
end

-- Point one of the adapter's lines at the press it describes again: a rebuilt press
-- is a new frame to stand beside.
local function reanchor(region, point, press, relative, x, y)
    if region == nil or not callable(region.ClearAllPoints)
        or not callable(region.SetPoint) then
        return
    end
    pcall(region.ClearAllPoints, region)
    pcall(region.SetPoint, region, point, press, relative, x, y)
end

-- The ladder reaches the press: the widget reads its mechanism once at build, so the press
-- is rebuilt for the mechanism the family answers now, takes the old one's slot, and the
-- crafting section is asked to paint; the old press lets its task go. At most once per
-- move of the family's record.
remountConfirm = function(record)
    local old, panel, spec = record.button, record.panel, record.spec
    if old == nil or type(panel) ~= "table" or type(spec) ~= "table" then return false end
    local fresh = buildPress(record, panel, spec)
    if fresh == nil then return false end
    local bar = nil
    if callable(old.ActionBar) then
        local ok, held = pcall(old.ActionBar, old)
        if ok and type(held) == "table" then bar = held end
    end
    if callable(old.Disarm) then pcall(old.Disarm, old) end
    if callable(old.Hide) then pcall(old.Hide, old) end
    record.button, record.prepared = fresh, nil
    panel[spec.buttonKey] = fresh
    reanchor(record.reason, "BOTTOMRIGHT", fresh, "BOTTOMLEFT", -8, 0)
    reanchor(record.batch, "BOTTOMRIGHT", fresh, "TOPRIGHT", 0, 4)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.place) then
        if bar ~= nil and callable(fresh.AttachActionBar) then pcall(fresh.AttachActionBar, fresh, bar) end
        if not record.openShown then pcall(hooks.place, fresh) end
    elseif bar ~= nil and callable(bar.SetPrimary) then
        local slot = type(bar.slots) == "table" and bar.slots.primary or nil
        if slot ~= nil and callable(fresh.SetParent) then
            pcall(fresh.SetParent, fresh, slot)
        end
        if callable(bar.SetPrimaryFamily) then pcall(bar.SetPrimaryFamily, bar, { fresh }) end
        pcall(bar.SetPrimary, bar, fresh)
    end
    if callable(BBB.RefreshCraftingSection) then pcall(BBB.RefreshCraftingSection, BBB) end
    return true
end

--- Build the "Craft next" affordance under the QUEUE's confirm `panel`. Idempotent,
--- never raises, and answers false on a build with no widget catalog at all.
function BBB:CraftMountConfirm(panel)
    return mountConfirm(confirm, panel, {
        point = { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", -8, 8 },
        buttonKey = "craftNext", reasonKey = "craftReason", batchKey = "craftBatch",
    })
end

--- Build the same affordance for the LOCAL lane: under the Recipes tab's bar by
--- default, or the queue's local rows' when `lane` is "queue". `point` is the
--- caller's because the pane already carries the shipped "Shop this" hand-off in the
--- corner this one would otherwise land on.
function BBB:CraftMountLocalConfirm(panel, point, lane)
    if type(panel) ~= "table" then return false end
    -- The queue's local press states its batch on a line of its own, as the plan
    -- lane's does: the queue has no stepper line to say it for it.
    local recipes = lane ~= "queue"
    return mountConfirm(localRecord(lane), panel, {
        width = 120,
        point = point or { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", -8, 8 },
        buttonKey = "craftLocal", reasonKey = "craftLocalReason",
        batchKey = lane == "queue" and "craftBatch" or nil,
        -- The Recipes press says "Craft", the queue's the family's "Craft next". The
        -- fallback goes through a resolver call: the locale scanner reads no opts field.
        captionKey = recipes and "CRAFT_PRESS_CRAFT" or nil,
        captionFallback = recipes and label("CRAFT_PRESS_CRAFT", "Craft") or nil,
    })
end

--- Arm the affordance for the row the pane is painting. Never triggers a click.
function BBB:CraftArmConfirm(row)
    if confirm.button == nil then return false end
    if type(row) ~= "table" or type(row.taskUid) ~= "string" then
        return self:CraftDisarmConfirm()
    end
    confirm.prepared = nil
    -- The batch comes from the same revalidation the arm runs, and the row's cast limit is
    -- threaded through both the batch line and the button's request, so the pane and the
    -- click state one number.
    local limit = positiveInt(row.casts)
    local ok, reason, resolved, diff = self:CraftTaskCanRun({ taskUid = row.taskUid,
        taskRevision = row.revision, castLimit = limit })
    setReasonText(confirm, ok and nil or self:CraftStopText(reason, diff))
    setBatchText(confirm, ok and resolved and batchLine(resolved.casts) or nil)
    if not callable(confirm.button.SetContext) then return false end
    local armed = pcall(confirm.button.SetContext, confirm.button, {
        taskUid = row.taskUid,
        request = { taskUid = row.taskUid, taskRevision = row.revision,
            castLimit = limit },
        asOf = frameClock(),
    })
    return armed and true or false
end

--- Arm the local affordance for the Materials row the pane paints, and render the
--- refusal's sentence where it cannot run. The context carries no `taskUid`, keeping the
--- catalog's one-armed-button-per-task register out of a lane with no tasks. A refused
--- arm answers `false, reason, diff`, the check's own word and diff, so the surface can
--- tell when the check may pass again.
function BBB:CraftArmLocalConfirm(request, lane)
    local record = localRecord(lane)
    if record.button == nil then return false end
    if type(request) ~= "table" then return self:CraftDisarmLocalConfirm(lane) end
    record.prepared = nil
    local ok, reason, resolved, diff = self:CraftLocalCanRun(request)
    setReasonText(record, ok and nil or self:CraftStopText(reason, diff))
    -- The batch this press makes, where the lane's host carries a batch line (the
    -- queue's does; the Recipes tab states its batch in its own stepper line).
    setBatchText(record, ok and resolved and batchLine(resolved.casts) or nil)
    -- A check that already fails is said on the reason line and never armed on the
    -- addon's own press: a click could only stop, under a "something changed" that
    -- nothing did. The surface stands the press down with that sentence; its next paint
    -- arms it once the check passes. The guided row is armed regardless: it has no
    -- click, and it is what follows the player's own craft.
    local guided = false
    if callable(record.button.Mechanism) then
        local okMechanism, mechanism = pcall(record.button.Mechanism, record.button)
        guided = okMechanism and mechanism == "player-executes"
    end
    if not ok and not guided then
        if callable(record.button.Disarm) then pcall(record.button.Disarm, record.button) end
        return false, reason, diff
    end
    -- The press stands in its own place again where the window-opening press stood.
    withdrawOpen(record)
    if not callable(record.button.SetContext) then return false end
    -- A press with hooks re-reads its whole input inside the click (the craft's own check, then
    -- `hooks.check`), so no age of its arm proves anything more.
    local armed = pcall(record.button.SetContext, record.button, {
        request = asLocal(request),
        asOf = frameClock(),
        shownAt = swapSettling(record) and record.swapAt or nil,
        freshnessFromRevalidate = record.hooks ~= nil,
    })
    return armed and true or false
end

--- Drop a LOCAL affordance's context, so a button standing over a cleared detail
--- pane cannot commit a row the player can no longer see.
function BBB:CraftDisarmLocalConfirm(lane)
    local record = localRecord(lane)
    record.prepared = nil
    setReasonText(record, nil)
    setBatchText(record, nil)
    withdrawOpen(record)
    if record.button == nil or not callable(record.button.Disarm) then
        return false
    end
    pcall(record.button.Disarm, record.button)
    return true
end

--- A local affordance itself (the Recipes tab's by default), for the frame walk and
--- for the suite.
function BBB:CraftLocalConfirmButton(lane) return localRecord(lane).button end

--- A local lane's press moved on screen: from any state a click could craft from (armed, a stop it
--- drew, stale) it takes no click until it has stood where it now stands the settle time, drawn not
--- ready meanwhile, its context and a stop's words kept. Answers whether it was held.
function BBB:CraftLocalPressMoved(lane)
    local press = localRecord(lane).button
    if press == nil or not callable(press.Dwell) then return false end
    local ok, held = pcall(press.Dwell, press)
    return ok and held == true
end

--- Give a local lane's press four things of its own: `hooks.check()`, asked inside the click
--- after the craft's own check, whose false stops the click there; `hooks.before()`, run inside
--- the click ahead of the commit; `hooks.after(serial, prepared)`, once the commit opened
--- batch `serial`; and `hooks.settled(result, code)`, once that batch's press settled
--- on the adapter's answer. A lane with hooks follows its own batch (`followWatching`).
function BBB:CraftLocalPressHooks(lane, hooks)
    localRecord(lane).hooks = type(hooks) == "table" and hooks or nil
    return true
end

--- Settle a following lane's press where the batch its click opened has closed, from
--- what the adapter settled on. Reads only; answers whether it settled.
function BBB:CraftSettleLocalPress(lane)
    return settleFollowed(localRecord(lane))
end

-- ── The press that opens a profession's window ──────────────────────────────
-- On Retail and WoW Forever a local press whose profession window is not open gives its
-- place to this one: a click opens that window through the client's own call, and the
-- craft press comes back with the next arm (`withdrawOpen`). One a lane, built in the bar
-- the craft press stands in.

-- Whether that press is offered, read at each offer. Ships off until its in-client steps are
-- read: off, a surface says what the refusal's line says, as on a client that opens no window.
if BBB.CRAFT_OPEN_PRESS_ENABLED == nil then BBB.CRAFT_OPEN_PRESS_ENABLED = false end

-- The client's call that opens a profession's window, or nil where this client has none
-- or is neither Retail nor WoW Forever.
local function openCall()
    if not callable(BBB.GetGameVersion) then return nil end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if not ok or (version ~= "retail" and version ~= "forever") then return nil end
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) ~= "table" or not callable(ns.OpenTradeSkill) then return nil end
    return ns.OpenTradeSkill
end

-- The skill line the game names this character's profession by: its own answer for the
-- slot named `name` or holding `lineId`; nil where no slot of this character's is it.
local function professionLine(name, lineId)
    local list, info = rawget(_G, "GetProfessions"), rawget(_G, "GetProfessionInfo")
    if callable(list) and callable(info) then
        local slots = { pcall(list) }
        -- Slots past an empty one: the read leaves holes, so the walk is bounded, not `#`.
        for i = 2, 13 do
            local index = BBB.PlainValue(slots[i])
            if type(index) == "number" then
                local ok, pname, _, _, _, _, _, skillLine = pcall(info, index)
                pname, skillLine = BBB.PlainValue(pname), BBB.PlainValue(skillLine)
                if ok and positiveInt(skillLine) ~= nil
                    and ((name ~= nil and pname == name) or skillLine == lineId) then
                    return skillLine
                end
            end
        end
    end
    return nil
end

--- Whether a press can open a profession's window on this client.
function BBB:CraftCanOpenProfession()
    return openCall() ~= nil
end

--- Open this character's profession `name` (its skill line `lineId` where the caller has
--- one) from the player's own click. Answers true, or false and `in_combat`,
--- `adapter_unsupported` or `client_refused`.
function BBB:CraftOpenProfession(name, lineId)
    local open = openCall()
    if open == nil then return false, "adapter_unsupported" end
    if inCombat("closed") then return false, "in_combat" end
    local line = professionLine(name, lineId)
    if line == nil then return false, "adapter_unsupported" end
    local ok, answered = pcall(open, line)
    if not ok or BBB.PlainValue(answered) == false then return false, "client_refused" end
    return true
end

local function openWords(record)
    return BBB.FormatLabel("CRAFT_OPEN_PROFESSION", "Open %s", record.openName or "")
end

local function onOpenClick(record)
    local press = record.open
    local ok, opened, why = pcall(BBB.CraftOpenProfession, BBB, record.openName,
        record.openLine)
    if ok and opened then return end
    if press == nil then return end
    if why == "in_combat" then
        press:SetReason("IN_COMBAT")
    else
        press:SetReason("CRAFT_BLOCKED_HOUSE_CLOSED", function()
            return BBB:CraftRefusalText("house_closed")
        end)
    end
end

-- A fight greys the press and its end gives it back while it is still offered.
local function onOpenEvent(record, event)
    local press = record.open
    if press == nil then return end
    if event == "PLAYER_REGEN_DISABLED" then
        press:SetReason("IN_COMBAT")
    elseif event == "PLAYER_REGEN_ENABLED" and record.openName ~= nil then
        press:SetReason(nil)
    end
end

-- Where a lane's press stands: a surface that places its own (`hooks.place`, a press beside
-- others) is handed the press to show; every other press is its bar's primary.
local function showInPlace(record, press)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.place) then
        pcall(hooks.place, press)
        return
    end
    local bar = record.bar
    if bar == nil or not callable(bar.SetPrimary) or bar:Primary() == press then return end
    if press ~= nil and callable(press.SetParent) and type(bar.slots) == "table" then
        pcall(press.SetParent, press, bar.slots.primary)
    end
    pcall(bar.SetPrimary, bar, press)
end

local function openPress(record)
    if record.open ~= nil then return record.open end
    local craft = record.button
    local bar = record.bar
    if bar == nil and craft ~= nil and callable(craft.ActionBar) then
        local ok, held = pcall(craft.ActionBar, craft)
        if ok and type(held) == "table" then bar = held end
    end
    local parent = craft ~= nil and callable(craft.GetParent) and craft:GetParent() or nil
    -- A press its surface places (`hooks.place`) stands where the surface puts it, so a second
    -- place of a lane, the Leveling step banner's, needs no bar of its own.
    local placed = record.hooks ~= nil and callable(record.hooks.place) and parent ~= nil
    if type(bar) ~= "table" or type(bar.slots) ~= "table" then
        if not placed then return nil end
        bar = nil
    end
    if not callable(UI.Button) then return nil end
    local ok, press = pcall(UI.Button, parent or bar.slots.primary, { kind = "primary",
        width = (record.spec and record.spec.width) or 120,
        onClick = function() onOpenClick(record) end })
    if not ok or type(press) ~= "table" then return nil end
    if callable(press.Hide) then pcall(press.Hide, press) end
    press._hintFn = function()
        return BBB.FormatLabel("CRAFT_OPEN_PROFESSION_HINT", "Opens your %s window.",
            record.openName or "")
    end
    if callable(press.SetScript) and callable(press.RegisterEvent) then
        pcall(press.SetScript, press, "OnEvent", function(_, event) onOpenEvent(record, event) end)
        pcall(press.RegisterEvent, press, "PLAYER_REGEN_DISABLED")
        pcall(press.RegisterEvent, press, "PLAYER_REGEN_ENABLED")
    end
    record.open, record.bar = press, bar
    -- A primary's slot holds one width for both presses.
    if bar ~= nil and callable(bar.Primary) and bar:Primary() == craft
        and callable(bar.SetPrimaryFamily) then
        pcall(bar.SetPrimaryFamily, bar, { craft, press })
    end
    return press
end

withdrawOpen = function(record)
    record.openName, record.openLine = nil, nil
    if record.open == nil or not record.openShown then return false end
    record.openShown = false
    -- The craft press now stands where the player just clicked: it takes no click until it
    -- has stood there the settle time (`ctx.shownAt`), drawn not ready meanwhile.
    record.swapAt = frameClock() or false
    showInPlace(record, record.button)
    return true
end

--- Build a lane's window-opening press, hidden, in the bar its craft press stands in, so
--- the bar holds one place for both. Answers the press, or nil.
function BBB:CraftOpenPress(lane)
    if BBB.CRAFT_OPEN_PRESS_ENABLED ~= true then return nil end
    return openPress(localRecord(lane))
end

--- Put the press that opens profession `name` (skill line `lineId`, where known) in a
--- lane's craft press's place, greyed in a fight. Answers whether it stands; false where
--- this client opens no window.
function BBB:CraftOfferOpen(lane, name, lineId)
    if BBB.CRAFT_OPEN_PRESS_ENABLED ~= true then return false end
    if openCall() == nil or type(name) ~= "string" or name == "" then return false end
    -- Only a profession this character has: a window the game names no line of is not one.
    if professionLine(name, lineId) == nil then return false end
    local record = localRecord(lane)
    local press = openPress(record)
    if press == nil then return false end
    local bar = record.bar
    local moved = record.openName ~= name or not record.openShown
    record.openName, record.openLine = name, positiveInt(lineId)
    if moved then
        press:SetUntrusted(openWords(record))
        if bar ~= nil and callable(bar.Primary) and bar:Primary() == record.button
            and callable(bar.SetPrimaryFamily) then
            pcall(bar.SetPrimaryFamily, bar, { record.button, press })
        end
    end
    if moved then
        record.openShown = true
        showInPlace(record, press)
    end
    if inCombat("closed") then press:SetReason("IN_COMBAT") else press:SetReason(nil) end
    -- The press says what the refusal's line would have.
    setReasonText(record, nil)
    return true
end

--- A lane's window-opening press, for the frame walk and the suite.
function BBB:CraftOpenButton(lane) return localRecord(lane).open end

-- ── The stop of a batch at its step's end ───────────────────────────────────
-- The game's own stop of its repeat ends a batch after the cast in hand. Only a batch a
-- following press opened is ever stopped (`BBB:CraftStopBatch`), never one the player
-- started in the game's window. A stop the game refuses is not tried again this session.

local stopRefused = false

local function stopCall()
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) == "table" and callable(ns.StopRecipeRepeat) then
        return ns.StopRecipeRepeat, "C_TradeSkillUI.StopRecipeRepeat"
    end
    if callable(_G.StopTradeSkillRepeat) then
        return _G.StopTradeSkillRepeat, "StopTradeSkillRepeat"
    end
    return nil, nil
end

--- Whether a batch can be stopped on this client this session.
function BBB:CraftCanStopBatch()
    return not stopRefused and stopCall() ~= nil
end

--- Stop batch `serial` where it still runs, casts `spellId` and was opened by a
--- following press's click. Answers true, or false and `no_batch`,
--- `adapter_unsupported` or `client_refused`.
function BBB:CraftStopBatch(serial, spellId)
    if pending == nil or serial == nil or pending.serial ~= serial or windowLapsed() then
        return false, "no_batch"
    end
    if spellId ~= nil and pending.spellId ~= spellId then return false, "no_batch" end
    local followed = false
    for _, record in pairs(localConfirms) do
        if record.hooks ~= nil and record.serial == serial then followed = true end
    end
    if not followed then return false, "no_batch" end
    local stop, name = stopCall()
    if stop == nil or stopRefused then return false, "adapter_unsupported" end
    local token = ActionKit.armCall(self, nil, name)
    local ok = pcall(stop)
    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then pcall(self.DisarmWorkflowAction, self, token) end
    if not ok or refused ~= nil then
        stopRefused = true
        return false, "client_refused"
    end
    return true
end

--- Drop the affordance's context. Called when the pane clears, so a button standing
--- over a cleared pane cannot commit a row the player can no longer see.
function BBB:CraftDisarmConfirm()
    confirm.prepared = nil
    setReasonText(confirm, nil)
    setBatchText(confirm, nil)
    if confirm.button == nil or not callable(confirm.button.Disarm) then return false end
    pcall(confirm.button.Disarm, confirm.button)
    return true
end

--- The affordance itself, for the frame walk and for the suite.
function BBB:CraftConfirmButton() return confirm.button end

-- ── The slash readout (`/bbb craft`, `/bbb craft reset`) ────────────────────

-- The closed word set the `/bbb craft…` arm accepts, read by Core.lua's arm at call time,
-- so the vocabulary is stated once and `/bbb craftx` never enters the arm. The empty
-- string is the read-only `/bbb craft`.
BBB.CRAFT_SLASH_WORDS = {
    [""] = true,
    reset = true,
}

-- The ladder's lines for which window recipes are read from and crafts are made through,
-- and for the family's registry state, in the player's words rather than the registry's
-- tokens. No window answers no line: the lines after it say what to do.
local LADDER_FAMILY = {
    read = {
        modern = function()
            return label("CMD_CRAFT_READS_MODERN", "Recipes are read from the Professions window.")
        end,
        legacy = function()
            return label("CMD_CRAFT_READS_LEGACY", "Recipes are read from the trade skill window.")
        end,
        craft = function()
            return label("CMD_CRAFT_READS_CRAFT", "Recipes are read from the enchanting window.")
        end,
    },
    write = {
        modern = function()
            return label("CMD_CRAFT_WRITES_MODERN",
                "Crafts are made through the Professions window.")
        end,
        legacy = function()
            return label("CMD_CRAFT_WRITES_LEGACY",
                "Crafts are made through the trade skill window.")
        end,
        craft = function()
            return label("CMD_CRAFT_WRITES_CRAFT", "Crafts are made through the enchanting window.")
        end,
    },
}

-- `state` is the registry's `{ level, reason }` row. Only the switch reads as switched
-- off: a shut window, the session latch and a client with no craft call are each said by
-- their own line, so they answer nil here.
local function ladderStateWord(state)
    local level = type(state) == "table" and state.level or "declared"
    if level == "disabled" then
        if state.reason ~= "kill_switch_off" then return nil end
        return label("CMD_CRAFT_STATE_OFF", "Crafting from your list is switched off.")
    elseif level == "degraded" then
        return label("CMD_CRAFT_STATE_GUIDED",
            "The addon's craft press is off for this session; craft in the profession"
                .. " window.")
    end
    return label("CMD_CRAFT_STATE_ON", "Crafting from your list is on.")
end

-- The read-only status ladder, and the latch reset. Prints; performs nothing.
-- `arg` is the whitespace-stripped remainder of the command.
function BBB:CraftSlashCommand(arg)
    if not callable(self.Print) then return false end
    if arg == "reset" then
        -- The latch's word (`action_blocked` or `action_forbidden`) means one thing to a
        -- player, so the sentence says the game refused a craft call and shows no token.
        local standing = self:CraftClearLatch()
        if standing then
            -- The press the refusal withheld comes back as the player's Enable: the
            -- reset is the player's decision to spend another call.
            if callable(UI.ForgetMechanismRefusal) then pcall(UI.ForgetMechanismRefusal, FAMILY) end
            if callable(UI.RepaintOpenSection) then pcall(UI.RepaintOpenSection) end
            self:Print(label("CRAFT_LATCH_CLEARED",
                "Crafting is allowed again; the game had refused a craft call"
                .. " this session."))
        else
            self:Print(label("CMD_CRAFT_LATCH_NONE",
                "Nothing to reset: the game has not refused a craft this session."))
        end
        return true
    end
    if arg ~= "" then return false end

    -- The shell first, where it opens; gated on the outcome, since the opener exists on
    -- every load and answers false under its kill switch.
    if callable(self.ShowUIWindow) and callable(UI.WindowFrame) then
        local ok, shown = pcall(self.ShowUIWindow, self)
        if ok and shown then
            local win = UI.WindowFrame()
            if type(win) == "table" and callable(win.Select) then
                pcall(win.Select, win, BBB.CRAFTING_SECTION or "crafting")
            end
            return true
        end
    end

    local read = "none"
    if callable(self.CraftReadFamily) then
        local okRead, family = pcall(self.CraftReadFamily, self)
        if okRead and type(family) == "string" then read = family end
    end
    local write = self:CraftWriteFamily() or "none"
    local line = LADDER_FAMILY.read[read]
    if line ~= nil then self:Print(line()) end
    line = LADDER_FAMILY.write[write]
    if line ~= nil then self:Print(line()) end

    local open = openProfession()
    if open == nil then
        self:Print(label("CRAFT_PROFESSION_NOT_OPEN", "Open a profession window first."))
    end
    if write == "none" or write == "craft" then
        self:Print(label("CRAFT_UNSUPPORTED_CLIENT",
            "this version of WoW has no crafting call the addon can make; craft it in the"
            .. " profession window."))
    end

    -- The whole queue the section lists — the player's own rows and the plan's — where
    -- the section publishes it, the plan's alone otherwise.
    local rows = nil
    if callable(self.CraftQueueViewRows) then
        local ok, all = pcall(self.CraftQueueViewRows, self)
        if ok and type(all) == "table" then rows = all end
    end
    if rows == nil and callable(self.CraftQueueRows) then rows = self:CraftQueueRows() end
    if callable(self.CraftFooterText) and callable(self.CraftQueueCounts) then
        self:Print(self:CraftFooterText(self:CraftQueueCounts(rows)))
    end

    -- Described first: the registry's row is whatever the last description left, and a
    -- switch thrown since then would still read as on.
    if callable(self.DescribeAction) then pcall(self.DescribeAction, self, FAMILY) end
    local state = nil
    if callable(self.ActionState) then
        local okState, answer = pcall(self.ActionState, self, FAMILY)
        if okState and type(answer) == "table" then state = answer end
    end
    local stateLine = ladderStateWord(state)
    if stateLine ~= nil then self:Print(stateLine) end
    -- No in-game check is recorded for this version yet. It gates nothing, so it is said
    -- here rather than over the window's armed press.
    if callable(self.ActionEvidence) then
        local okVerdict, verdict = pcall(self.ActionEvidence, self, FAMILY)
        if okVerdict and verdict == "unverified_client" then
            self:Print(label("CRAFT_STATE_NOT_VERIFIED",
                "Crafting is not confirmed on this version of WoW yet."))
        end
    end
    -- The latch in the refusal's own words, with what the player can do, rather than the
    -- refusal word the choke recorded. This ladder prints only where the shell did not
    -- open, so there is no bar and no Enable press to name.
    if latched then
        self:Print(label("CRAFT_BLOCKED_LATCHED_RELOAD",
            "the game refused a craft call this session; craft it in the profession"
                .. " window, or type /bbb craft reset to let the addon try again."))
    end
    return true
end

-- The away locks' memo is dropped on any change to the locks.
if type(BBB.Containers) == "table" and callable(BBB.Containers.onLockChange) then
    BBB.Containers.onLockChange(function() awayMemo.ids = nil end)
end
