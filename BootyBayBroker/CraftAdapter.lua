-- CraftAdapter.lua — the craft family's write half, on every flavor.
--
-- ── WHAT THIS FILE IS, AND WHAT IT REFUSES TO BE ────────────────────────────
--
-- `Crafting.lua` reads the plan and renders the queue; this file performs the ONE
-- protected call a player's own click authorises, and nothing else. The division is
-- the same one `Logistics.lua`/`MoveAdapter.lua` already draw, and it is what keeps
-- "which recipe is offered" and "what happens when the button is pressed" two
-- separately reviewable questions.
--
-- ── FOUR PROPERTIES THIS FILE EXISTS TO HOLD ────────────────────────────────
--
-- 1. FOURTEEN STOP CONDITIONS, ALL OF THEM INSIDE THE CLICK. A hardware event does
--    not survive a yield, so no condition may await an event, a `C_Timer` or a
--    `TRADE_SKILL_LIST_UPDATE` round trip. Every one of them is a STOP that shows a
--    difference rather than a substitution: a recipe whose index moved is refused,
--    never re-aimed, because "we crafted the row next to the one you clicked" is the
--    single worst outcome this family has.
--
-- 2. TWO FAMILY VERDICTS, NEVER ONE. The READ verdict is `CraftSchematics.lua`'s
--    (`BBB:CraftReadFamily`, liveness rather than symbol presence); the WRITE verdict
--    is this file's and is decided by CALLABILITY in its own order. The capability
--    matrix records `CraftRecipe` as having moved from `DoTradeSkill` in 7.0.3 while
--    MoP Classic's row badges `DoTradeSkill` with `C_TradeSkillUI` presence UNKNOWN:
--    the plausible 5.x reality is live modern reads with `DoTradeSkill` as the
--    working write, and one verdict would make every MoP craft fail at the call with
--    no fallback.
--
-- 3. ONE CONFIRMATION, ONE BATCH, AND NOTHING CHAINS. `casts` is
--    `math.min(BBB.CRAFT_MAX_CASTS_PER_CONFIRM, remaining)` — `math.min` rather than
--    `min(1, remaining)`, which evaluates to ZERO when nothing remains and no client
--    documents what a zero-cast call means. Condition 14 refuses `remaining < 1`
--    before that can arise. After the batch the NEXT craft needs the next click: no
--    timer, event handler or `OnUpdate` path in this file reaches the call. The
--    button re-enables only over an outcome somebody SAW — each batch keeps what it
--    settled on (`BBB:CraftBatchOutcome`), and the crafting section holds a row whose
--    batch ended `unknown` until the player says they checked.
--
-- 4. AN UNOBSERVED BATCH MINTS NOTHING. `craft_observed` is a COST-BASIS row on the
--    player's own books, so it is emitted once per OBSERVED batch and never for one
--    the client did not report — `action_result_observed{result:'unknown'}` already
--    records that something happened whose outcome we could not read, and a lot
--    minted on an unobserved craft is worse than a missing one. `client_refused` is
--    emitted only where a correlated `ADDON_ACTION_*` fired or the call itself
--    raised: a craft completing at t = 5.2 s is SLOW, not refused.
--
-- ── TAINT DISCIPLINE ────────────────────────────────────────────────────────
--
-- The capability matrix leaves `CraftRecipe`'s protection class open — no `#hwevent`
-- and no `#noscript` tag, only "requires untainted execution conditions" — while
-- recording that addon code starts inherently tainted and that taint survives to the
-- next reload. Calling from an `OnClick` addresses the hardware-event dimension
-- ONLY, so this file also never writes to, insecurely hooks, or reads through
-- Blizzard's `TradeSkillFrame` / `CraftFrame` globals or their secure children, and
-- creates its own frames rather than re-parenting one of theirs. There is no
-- workaround for a refusal and this file says so: a `SecureActionButtonTemplate`
-- attribute cannot express `CraftRecipe(id, casts)`, so a correlated refusal latches
-- the family to `adapter_unsupported` for the session and the surface degrades to
-- display-only until the player clears it with `/bbb craft reset`.
--
-- ── LOAD POSITION ───────────────────────────────────────────────────────────
--
-- Last of the addon's own sources, after `Crafting.lua` (whose confirm pane hosts
-- this file's button) and beside the two sibling adapters. That is OWNERSHIP rather
-- than a load-time dependency: every symbol either file takes from the other is
-- resolved at CALL time, which is also what makes the far side of `Locales\enUS.lua`
-- safe — the argument `Probe.lua`, `Verify.lua`, `Recorder.lua`, `Logistics.lua`,
-- `MoveAdapter.lua` and `MailAdapter.lua` all make.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION and resolved as a string at call time: the locale table
-- loads before this file but a label captured at load is nil on a build whose
-- locale file failed, and the shipped shape is the one every other module uses.
local label = BBB.LocaleLabel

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
--
-- Published as an ARRAY because the suite WALKS it: "fourteen conditions, one test
-- each" is a claim about a set, and a set nobody can enumerate is a claim nobody can
-- check. Each row carries the wire word its failure emits, and three of them share
-- `revalidation_diff` deliberately — a revision that moved, an unpinned slot the
-- compiler did not know about and a batch size the ceiling will not admit are all
-- "an input this task was built on is not what it was", and minting a private word
-- for each would put three tokens on the wire that no consumer can act on
-- differently.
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
--
-- Spec 05 §9.3 ships a second way into this file: the crafting menu's plan-free
-- craft lane, where the player picked a row out of the CLIENT's own list and there
-- is no plan, no task, no catalog, no price pool and no consent anywhere behind it.
-- §9.6 step 3 states the difference exactly — "the local lane runs 5-14 and
-- replaces 1-4 with 'the selected row still names this recipe in the client's own
-- list, re-read this frame'".
--
-- The lane's own check is condition 0 (`revalidation_diff`), NOT appended to the
-- fourteen: the shipped set is fourteen, and a lane that runs ten of them plus one
-- of its own must not change what every other reader of `CRAFT_STOP_CONDITIONS` is
-- told. The four it skips are each a question about a PLAN — is it readable, is the
-- revision still the one on screen, is the task this character's, is it this
-- realm's — and a lane with no plan has nothing to ask them of.

-- What one local request may carry, so a caller cannot smuggle a plan through it.
local MAX_LOCAL_REAGENTS = 12

-- ── The refusal sentences this family owns ──────────────────────────────────
--
-- CONSUMED FIRST, DECLARED SECOND. The words are the WIRE's and one sentence per
-- word already ships beside the logistics surface, so this table holds only the
-- codes that surface has no sentence for — the three crafting codes spec 05 §5.7
-- adds and the three spec 02 words this family reaches and the logistics lane does
-- not — plus the shared words whose shipped sentence is ANOTHER lane's fact. A
-- second translation of a word set that already ships is exactly what
-- 00-program.md §3.1's vocabulary rule forbids, and a craft press saying "the
-- auction house is busy with another sweep" is what it produces when taken too far:
-- `throttled`, `house_closed`, `client_refused` and `adapter_unsupported` are said
-- here in a crafter's terms, and `unknown_failure` — the settlement's word for a
-- cast the game stopped — has no other sentence at all.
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
    -- refused a craft call in (the latch below, lifted by `/bbb craft reset`), and a
    -- version of WoW with no craft call this addon makes. Asked through the published
    -- reader at call time: the latch is declared further down this file.
    adapter_unsupported = function()
        if BBB:CraftLatched() then
            return label("CRAFT_BLOCKED_LATCHED",
                "the game refused a craft call this session; type /bbb craft reset to"
                .. " allow another.")
        end
        return label("CRAFT_UNSUPPORTED_CLIENT",
            "this version of WoW has no crafting call the addon can make.")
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
        local ok, text = pcall(self.LogisticsBlockedText, self, code)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return nil
end

-- ── The stops that have a sentence of their own ─────────────────────────────
--
-- The wire word is what a receipt carries, and three stops share one generic word
-- (`revalidation_diff`, `insufficient_materials`) while naming facts a player acts on
-- differently. So the SENTENCE a stop shows is chosen by the condition that raised
-- it, and the word it records is unchanged:
--
--   0  the client's list no longer names the row: a search or a collapsed category
--      in the game's own window narrows that list, and the generic "something moved"
--      sent the player to re-check numbers that had not moved — a Review press
--      repeated it for ever;
--   7  a recipe cast on a target (an enchant), which no craft call makes: the
--      `adapter_unsupported` word's own sentence is about a version of WoW;
--   8  a recipe with a quality or optional slot: this lane cannot pass a chosen tier
--      to the game's craft call, so every press stops, and the generic sentence said
--      nothing about why or where the craft can be made;
--   9  a material the bags do not hold enough of: the difference strip showed
--      "Quantity 4 -> 1" on a recipe of two materials, without naming which.
local STOP_TEXT = {
    [0] = function()
        return label("CRAFT_BLOCKED_ROW_NOT_LISTED",
            "the profession window is not listing this recipe; clear its search or open"
                .. " its category.")
    end,
    -- The menu's own stand-down sentence (Crafting.lua's `elsewhere`), so the row
    -- before a press and the stop a press would meet say one thing.
    [7] = function(diff)
        if diff.field ~= "requires_target" then return nil end
        return label("CRAFT_MADE_ELSEWHERE",
            "this recipe is made in the game's own window; this list cannot craft it.")
    end,
    [8] = function()
        return label("CRAFT_BLOCKED_UNPINNED_SLOT",
            "this recipe has a material choice (a quality or an optional material); craft"
                .. " it in the game's profession window.")
    end,
    [9] = function(diff)
        local itemId = tonumber(tostring(diff.field or ""):match("^i:(%d+)"))
        local name = nil
        if itemId ~= nil and type(BBB.CraftReagentName) == "function" then
            local ok, text = pcall(BBB.CraftReagentName, BBB, { itemId = itemId })
            if ok and type(text) == "string" and text ~= "" then name = text end
        end
        -- An item the client has not named yet leaves the generic sentence standing:
        -- "you carry 1 loading..." names nothing.
        if name == label("CRAFT_ITEM_PENDING", "loading...") then name = nil end
        if name == nil or tonumber(diff.was) == nil or tonumber(diff.now) == nil then
            return nil
        end
        return BBB.FormatLabel("CRAFT_BLOCKED_MATERIAL_SHORT",
            "you carry %d %s; this craft needs %d.", tonumber(diff.now), name,
            tonumber(diff.was))
    end,
}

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

-- Whether attribute configuration and a protected call are legal right now. An
-- ABSENT predicate reads as IN COMBAT, which is the fail-closed half: guessing "out
-- of combat" performs a call the client refuses, in the middle of a fight, with
-- nothing to say so.
local function inCombat()
    local f = _G.InCombatLockdown
    if not callable(f) then return true end
    local ok, value = pcall(f)
    if not ok then return true end
    return value and true or false
end

local function frameClock()
    local ok, value = guarded(_G.GetTime)
    if ok and type(value) == "number" then return value end
    return nil
end

-- ── Tunables, read at CALL time ─────────────────────────────────────────────
--
-- Every one of them lives in Constants.lua and is read here rather than latched at
-- load: ES-CRAFT-25 lowers the cast ceiling from a per-flavor table once the owner's
-- in-client checklist answers what a batch actually costs, and a value captured at
-- load would make that a code change in this file.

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

-- ── The container shim (spec 05 §9.4's stated third copy) ───────────────────
--
-- `Bags.lua`'s `Container` table is file-local and its own comment records that
-- `Inventory.lua` already keeps a second copy, so this file cannot reuse either and
-- would otherwise create a third silently. It is stated instead: the third copy is
-- here, both of its branches are pinned by `test_craft_adapter.lua`, and folding the
-- three onto one `BBB` accessor is a separate refactor no wave in this program
-- blocks on. The CARRIED containers it walks are CraftSchematics.lua's
-- `BBB:CraftCarriedBags`, the list Crafting.lua's own walk reads.

local function containerReader()
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.GetContainerNumSlots)
        and callable(ns.GetContainerItemInfo) then
        return {
            modern = true,
            slots = function(bag) return clientRead(ns.GetContainerNumSlots, bag) end,
            info = function(bag, slot)
                local info = clientRead(ns.GetContainerItemInfo, bag, slot)
                if type(info) ~= "table" then return nil end
                return info.itemID, tonumber(info.stackCount) or 0, info.hyperlink
            end,
        }
    end
    local slotFn, infoFn = _G.GetContainerNumSlots, _G.GetContainerItemInfo
    if not callable(slotFn) or not callable(infoFn) then return nil end
    return {
        modern = false,
        slots = function(bag) return clientRead(slotFn, bag) end,
        info = function(bag, slot)
            local ok, _, count, _, _, _, _, link, _, _, itemID = pcall(infoFn, bag, slot)
            if not ok then return nil end
            if itemID == nil and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            if itemID == nil then return nil end
            return itemID, tonumber(count) or 0, link
        end,
    }
end

-- THE ONE SNAPSHOT, memoized on a bag GENERATION token rather than on a timestamp.
-- Conditions 9 and 11 and step 6's diff baseline all read it, and the client is what
-- says it moved: `BAG_UPDATE` / `BAG_UPDATE_DELAYED` bump the token and the next read
-- walks. Sixty sequential clicks therefore cost sixty-one walks and not sixty times
-- five bags — the figure `test_craft_adapter.lua` measures.
local bagGeneration = 0
local snapshot, snapshotGeneration = nil, -1

-- Forward-declared because the memo below is what ARMS it: the invalidation half of
-- the observation frame is `BAG_UPDATE`, and a memo with no listener behind it would
-- answer a click with the bags the player had two minutes ago. Defined beside the
-- rest of the observation window, which is where its events belong.
local ensureObserver

local function walkContainers()
    local out = { byId = {}, byKey = {}, free = 0, readable = false }
    local reader = containerReader()
    if reader == nil then return out end
    out.readable = true
    out.modern = reader.modern
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    local bags = callable(BBB.CraftCarriedBags) and BBB:CraftCarriedBags() or { 0 }
    for _, bag in ipairs(bags) do
        local slots = readCount(reader.slots(bag)) or 0
        for slot = 1, slots do
            local id, count, link = reader.info(bag, slot)
            id = tonumber(id)
            if id and count and count > 0 then
                out.byId[id] = (out.byId[id] or 0) + count
                if callable(parser) then
                    local ok, parsedId, variant = pcall(parser, link)
                    if ok and parsedId == id and tonumber(variant)
                        and tonumber(variant) > 0 then
                        local key = ("i:%d:%d"):format(id, variant)
                        out.byKey[key] = (out.byKey[key] or 0) + count
                    end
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

-- Which client call this build can actually make, decided by CALLABILITY in its
-- own order and independently of the READ verdict. The family is `modern`,
-- `legacy` or `craft`, or nil where none answers, and the detail beside it is what
-- the verdict was made of.
--
-- `craft` is the second, separate enchanting API on the oldest clients, and it is
-- CAPTURE-AND-DISPLAY ONLY: an enchant produces no item — the cast applies to a
-- target chosen after it, with a Blizzard confirmation when the target is another
-- player's — so the `craft` action's shape cannot express one and step 6's
-- observation could never fire. It is still answered as the verdict, so `/bbb
-- craft` can name the call this client publishes rather than report none.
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
--
-- Condition 5's read, and the SAME read the crafting surface names the window with:
-- CraftSchematics.lua's `BBB:CraftOpenLine()`, resolved at call time. It names the
-- window through the documented modern profession info and treats the Classic
-- getters' closed-window sentinel ("UNKNOWN", 0, 0) as no window at all. That is the
-- local lane's only window gate — it has no plan choke in front of it — so a copy of
-- the read here that took any string for an open window let a shut one through.
-- The second answer is the window's expansion CHILD line where Retail names it apart
-- from the window (`BBB:CraftOpenLineNames`): the line a plan's recipe was captured on.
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

local function planState(self)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    if state.status ~= "active" then return nil end
    return state
end

-- The task RECORD, which is a different read from the action block: conditions 2, 3
-- and 4 are about the row's own identity and the choke's gate 4 has already tested
-- two of them. They are re-asserted here because the CLICK is where a difference has
-- to be shown, and because two alts on one realm sharing a profession pass every
-- other check while the reservation and the deficits belong to the other character.
local function taskRecord(self, taskUid)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    for index = 1, #tasks do
        local row = tasks[index]
        if type(row) == "table" and row.taskUid == taskUid then return row end
    end
    return nil
end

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
--
-- `DoTradeSkill` addresses a LIST INDEX and a modern capture stores `s:<recipeID>`
-- keys with no index, so a legacy write needs an index-bearing walk to have run for
-- this line in this session. The cache is per SESSION and per line name: the client
-- renumbers its own list whenever the player filters or collapses a header, so an
-- index is a reading of one moment rather than a property of a recipe.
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
--
-- WHAT A WALK OF THE OPEN LIST SAW, as the two identities a task can name. It is
-- what makes a recipe this session has never resolved addressable AT ALL: the cache
-- above only ever holds seats a resolution already found, so a plan task starts
-- from `nil` and a window around row one can never reach a recipe seated at 41 of a
-- hundred — which is where most of them are on every real profession list.
--
-- Filled from two places and no others: `BBB:CraftRememberIndex`, which the
-- schematic walk hands its own row positions to, and the one cold sweep below.
-- Keyed by the open LINE and the ROW COUNT together, so a list the player filtered
-- is a different list rather than a stale map read as a fresh one, and only ONE
-- list's map is held: the client shows one window at a time.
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

-- Each identity SEPARATELY, because a task may name only one of them: the cache key
-- above is the pair, so a seat recorded under both halves would be invisible to a
-- task carrying just the spell id. First reading wins — a list holding one recipe
-- twice is the client's own duplicate and the earlier row is the one a player sees.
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

-- A mapped seat is a HYPOTHESIS, never an answer: a filter can move rows without
-- changing how many there are, so the row is re-read before it is handed back.
-- Handing one out unchecked would be the wrong craft rather than a refusal.
-- Answers the seat, and the STALE flag — true where the map named a row this list
-- does not hold.
local function checkedSeat(held, spellId, itemId, count)
    local seat = seatFor(held, spellId, itemId)
    if seat == nil then return nil, false end
    if seat > count or not legacyRowMatches(seat, spellId, itemId) then
        return nil, true
    end
    return seat, false
end

-- The one end-to-end reading of a list this session takes per list. It is a cost,
-- and it is paid ONCE per (line, row count): a second cold miss against the same
-- list is a recipe that list does not hold, and reading four hundred rows again to
-- say so twice is the stall the rescan window exists to prevent. The ceiling is
-- stated in rows rather than inherited from the window, which means something else.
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

-- Resolve a legacy list index for the recipe the two identities name.
--
-- BOUNDED BY CONSTRUCTION, in two different ways for two different questions.
-- RE-resolving a seat we already had is the cached index first, then outward across
-- `BBB.CRAFT_INDEX_RESCAN_WINDOW` rows on each side, then REFUSE: a recipe that
-- moved further than that is a list the player has re-filtered, which is a
-- difference to show rather than a row to hunt for. Resolving a recipe with NO seat
-- at all is a different question — there is nothing to have moved — and it is
-- answered from the seat map, filling it with one sweep of the open list if the
-- walk that would have filled it has not run. Answers that index, or nil for
-- either refusal.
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
        -- The map named a row this list does not hold, under a row count that did
        -- not move: it is a reading of a list the player has since changed. Dropped,
        -- so the sweep below takes a fresh one rather than a second reader trusting
        -- the same wrong seat.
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
--- than from row one. Published because `Crafting.lua`'s own capture is what walks
--- the list; this file never opens, filters or narrows the player's window.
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

-- The recipe's cooldown in seconds, or nil where NO client read answered. Absence is
-- not zero: 0 means "ready now", which is the one answer that would let a queue
-- start a craft the client refuses.
-- Whether the client flags `value` SECRET. Retail 12.x hands tainted code secret
-- values in the spellcast payloads of units other than the player and in cooldown
-- reads under restriction, and a secret raises on comparison and arithmetic. Asked
-- through the client's own predicate, feature-detected; a predicate that raises
-- cannot vouch for the value, so the value is not read either.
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

-- How long a BATCH's casts past its first may take, in seconds: the recipe's own
-- readable cast time each (the modern `C_Spell.GetSpellInfo` table's `castTime`, or the
-- older positional `GetSpellInfo`'s fourth return, both in milliseconds), else
-- `CRAFT_OBSERVE_PER_CAST`. A one-cast press adds nothing, so every flavor that casts
-- one per press keeps exactly the window it always had.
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

-- What is LEFT of a spell cooldown the client reported as a start and a total length:
-- `start + duration - GetTime()`, floored at zero. The spell reads answer when a
-- cooldown began and how long it is, unlike the recipe reads, which answer the
-- seconds remaining — so returning `duration` called a transmute twenty hours into
-- its day-long cooldown a whole day away. A client with no frame clock gets the
-- whole length, the cautious reading. nil where either figure is unreadable.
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
        -- The read answers `cooldown, isDayCooldown, charges, maxCharges`, and
        -- Blizzard's own Professions.IsRecipeOnCooldown calls a recipe with a CHARGE
        -- left not on cooldown: the first return is then the recharge of the next
        -- charge, and the recipe crafts now. A client answering fewer values, or a
        -- charge count it cannot vouch for, is judged on the first return alone.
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
    -- The NAMESPACED spelling first. Retail moved `GetSpellCooldown` into `C_Spell`
    -- in 11.0.0 and left the bare global behind as a deprecation shim; a 12.x client
    -- is expected to have retired the shim, so a reader that knows only the global
    -- reads nothing there. `C_Spell.GetSpellCooldown(spellIdentifier)` answers a
    -- SpellCooldownInfo TABLE — `{ startTime, duration, isEnabled, isActive,
    -- isOnGCD, modRate, ... }` — rather than the global's four positional returns
    -- (warcraft.wiki.gg/wiki/API_C_Spell.GetSpellCooldown), which is why the two arms
    -- read their answer differently and why a shared one would be wrong on both.
    -- `isOnGCD` is the second-and-a-half every cast shares, which is no recipe's
    -- cooldown; `isActive == false` is a cooldown that is not running.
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

-- Whether this recipe reports a reagent slot the compiler did not know about: a slot
-- whose allowed set is not exactly one item id — a quality tier, an optional or a
-- finishing slot — makes one recipe several distinct costs, and `craftingReagents`
-- is deliberately not passed, which is legal ONLY because this condition refuses
-- every recipe with one. The second return says whether the client answered at all
-- (a schematic with its slot list): nil with `false` is a read that said nothing,
-- which the surfaces' memo below must not keep as "no slot".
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

-- The surfaces' reading of condition 8 BEFORE any click: a recipe with a slot the
-- player chooses a quality or an optional material for stops every press at
-- condition 8, so the crafting menu stands its rows down — greyed, out of the ready
-- counts, the bar saying where it can be made — rather than arming a press that can
-- only stop. Memoized per spell for the session, because a recipe's slots are its
-- definition and the menu asks once per queued row per paint; the click's own
-- condition 8 re-reads the client every time. Only a read the client ANSWERED is
-- kept: a schematic it could not give yet is asked for again on the next paint,
-- rather than standing for "no choice" for the rest of the session.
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

-- The surfaces' reading of condition 7b BEFORE any click: an enchant is cast on gear
-- the player picks after the call, so every press over one stops there, and the menu
-- stands its rows down in advance rather than arming a press that can only refuse.
-- Asked through the WRITE family, as the click asks it. A legacy list is answered by
-- the walk's own reading of the row (CraftQueue.lua's live rows, classified by
-- CraftSchematics.lua's `legacyProduces`, the rule condition 7b re-reads at the
-- resolved index), so a paint makes no client read for it. A modern recipe is asked
-- of the schematic, memoized per spell for the session as the slot read above is: a
-- recipe's type is its definition. Only a read the client ANSWERED is kept.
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
--
-- Cumulative OBSERVED crafts, not casts issued: `task_completed` is a claim that the
-- player has what they asked for, and issuing a call is not evidence that a craft
-- happened.
--
-- PERSISTED, and that is the fix for the reload hole. A /reload flushes the
-- receipts, but the plan resident after it is the SAME plan — the helper publishes a
-- new one only after reading that flush, and the game reads it only at the next
-- reload — so progress held in a file-local table died with the reload, condition 14
-- answered "one remains" again and a completed batch minted `task_completed` twice.
-- `AHBuy.lua` closes the same hole the same way (`BBB:AHBuyRemaining`). What remains
-- is `requested - max(the plan's own progress.qty, this record)`: the plan carries
-- what the server has receipts for, and this carries what the plan cannot yet know.
--
-- The PER-CHARACTER file, because a craft is this character's (condition 3) and the
-- account-wide file is already past its constant budget (decision 18). One entry per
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
    local store = db.craftProgress
    if type(store) ~= "table" then
        if not create then return nil end
        store = {}
        db.craftProgress = store
    end
    return store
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

--- How many crafts count against the plan task `task` — exactly what condition 14
--- subtracts from the quantity it asked for, so a surface can tell a task with
--- nothing left from one it can offer a press over without spending a press to find
--- out. `task` is the plan's own task RECORD (`taskUid`, `revision`, and the
--- `progress` the server has receipts for), handed in by a caller already holding it:
--- a queue paint over sixty rows must not walk the plan once per row.
function BBB:CraftTaskProgress(task)
    if type(task) ~= "table" or type(task.taskUid) ~= "string" then return 0 end
    local progress = type(task.progress) == "table" and readCount(task.progress.qty) or nil
    return countedCrafts(self, task.taskUid, tonumber(task.revision), progress or 0)
end

-- Book `crafts` observed crafts and answer the task's new running total. The total
-- grows from condition 14's own count (`craftsDone`) rather than from this record
-- alone: a record dropped while the plan lacked the task, or a realm task an alt
-- already advanced, would restart below what the server holds, and the receipt's
-- `progress.qty` would then report less than the task has.
local function recordProgress(self, taskUid, revision, crafts)
    local store = progressStore(true)
    if store == nil then return crafts end
    local qty = craftsDone(self, taskUid, revision) + crafts
    store[taskUid] = { revision = revision, qty = qty }
    local live = {}
    if callable(self.WorkflowTasks) then
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if ok and type(tasks) == "table" then
            for index = 1, #tasks do
                local row = tasks[index]
                if type(row) == "table" and type(row.taskUid) == "string" then
                    live[row.taskUid] = true
                end
            end
        end
    end
    for uid in pairs(store) do
        if uid ~= taskUid and not live[uid] then store[uid] = nil end
    end
    return qty
end

-- ── The session latch (spec 05 §9.4) ────────────────────────────────────────
--
-- A correlated refusal latches the family for the SESSION, because a session-long
-- taint will refuse the next call too and a lane that re-attempted would spend the
-- player's clicks proving it. A stray uncorrelated refusal — another addon's, or one
-- no live token could claim — never sets it.
local latched, latchReason = false, nil

--- Whether this client has refused the craft family in this session, and the word it
--- refused with.
function BBB:CraftLatched()
    return latched, latchReason
end

-- Clear the latch. `/bbb craft reset` and the disabled pane's own affordance, and
-- nothing else: the latch exists because the next call would be refused too, so it
-- takes a player's decision to spend another one. Answers whether a latch was
-- standing, and the word it had been set by.
function BBB:CraftClearLatch()
    local was = latchReason
    local standing = latched
    latched, latchReason = false, nil
    return standing, was
end

local function latch(self, reason)
    latched, latchReason = true, reason
    if callable(self.DegradeActionMechanism) then
        pcall(self.DegradeActionMechanism, self, FAMILY, reason)
    end
end

-- ── Receipts and the ledger row ─────────────────────────────────────────────

local function receipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

-- A refusal receipt for a task, from whatever the caller happens to be holding. The
-- plan half is re-read where a caller has only a uid — a refusal that carried no
-- sequence would be a row the wire refuses, and losing the diagnosis is exactly what
-- "fail visibly" forbids.
local function blockedReceipt(self, prepared, reason)
    if type(prepared) ~= "table" or type(prepared.taskUid) ~= "string" then
        return false
    end
    local sequence, deviceRef = prepared.planSequence, prepared.deviceRef
    local revision = prepared.taskRevision
    if sequence == nil then
        local state = planState(self)
        if state == nil then return false end
        sequence, deviceRef = state.planSequence, state.deviceRef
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
        reasonCode = reason,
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

-- ── The PLAN lane's four, and what the shared half needs from them ──────────
--
-- Split out of `revalidate` when the local lane landed. The two lanes differ in
-- EXACTLY these four conditions and in nothing below them, so the difference lives
-- in one function each and conditions 5-14 stay ONE body reading one `inputs`
-- table. Two implementations of "the same fourteen checks" is how a confirmed craft
-- comes to have been validated against something the click never re-read.
--
-- @return table|nil inputs what conditions 5-14 read
-- @return string|nil reason the wire word the failure emits
-- @return table|nil diff `{ condition, field, was, now }`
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

    -- 4. The task's scope is this client, read by the predicate the choke's own
    --    gate 4 reads (Bridge's `MatchesWorkflowScope`), so the two cannot disagree
    --    about a scope: a realm-faction key in its three readings (market key, data
    --    key, the site's display spelling), a character key, a game version. A
    --    character scope that names this market and another character is
    --    `wrong_character`; every other refusal, an unknown scope kind included, is
    --    `wrong_realm`.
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

    local recipe = type(action.recipe) == "table" and action.recipe or nil
    return {
        lane = "plan",
        taskUid = uid,
        taskRevision = live or shown,
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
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
--
-- No plan is read here, and that is the point rather than an omission: this lane
-- exists so crafting works with the website unreachable, the helper never
-- installed, no `/reload` since the last sync and every consent lane off.
--
-- The request is the SURFACE's reading of a row the client published, so it is held
-- to a shape rather than trusted: a bounded material list of `i:` keys with
-- positive quantities, an identity that is either a spell id or a result item, and
-- a quantity that is passed through UNCOERCED so condition 14 can still refuse a
-- request for nothing. An unreadable material list is refused outright — a craft
-- whose cost cannot be counted against the bags is one this lane must not offer.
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

    -- NO `taskUid` and NO `planSequence` are set below, and their absence is load
    -- bearing: every receipt this file writes is guarded on one of the two, so
    -- "zero task-lane receipts" is a fact about this table's SHAPE rather than a
    -- branch somebody has to keep remembering to write.
    local profession = request.profession
    return {
        lane = "local",
        -- The request itself, kept so the CLICK can revalidate the same thing the
        -- pane resolved. The plan lane re-derives from a task uid; a lane with no
        -- task has nothing else to name its row by, and a commit that revalidated
        -- something else is exactly the gap the conditions exist to close.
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
--
-- Called by `prepare` to build the confirmation and by `commit` to re-derive it
-- INSIDE the click. The lane is decided once, at the top, and everything from
-- condition 5 down runs identically for both.
--
-- @param request table `{ taskUid, taskRevision }` or a local-lane request
-- @return table|nil resolved everything the call needs
-- @return string|nil reason the wire word the failure emits
-- @return table|nil diff `{ condition, field, was, now }`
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

    -- 5. The correct trade-skill line is open. "No profession window is open" is a
    --    thing the player fixes in one click, so it is its own word rather than the
    --    generic refusal.
    --    A Retail window answers two names, its profession and the expansion child
    --    line it shows; the task names the line its recipe was captured on, and
    --    matching either is the right window.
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

    local writeFamily = self:CraftWriteFamily()
    if writeFamily == nil or writeFamily == "craft" then
        -- The Craft API is capture-and-display only in this wave, on every flavor
        -- that has it: an enchant leaves no item behind, so the action's shape
        -- cannot express it and step 6's observation could never fire.
        return stop("adapter_unsupported", { condition = 7, field = "write_family" })
    end

    local spellId = inputs.spellId
    local outputItemId = inputs.outputItemId

    -- 0. THE LOCAL LANE'S OWN CONDITION, and the whole of what replaces the plan's
    --    four: the row the player selected still names THIS recipe in the client's
    --    own list, re-read in this frame.
    --
    --    It is asked AFTER condition 5 rather than in the plan's four's position,
    --    and the ordering is forced rather than chosen: reading the client's list
    --    needs a window open, and "no profession window" already has a word a
    --    player can act on. Asking first would answer `revalidation_diff` for a
    --    client whose only problem is a shut window.
    --
    --    A row with NO addressable identity is not this condition's refusal — there
    --    is nothing to re-read — and falls through to condition 7, whose question
    --    that is.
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

    -- 7b. The recipe MAKES something. An enchant — MoP Classic lists them in the
    --     trade-skill window, and a modern schematic types them — is cast on gear the
    --     player picks after the call, so the call would put it on the cursor rather
    --     than craft, and step 6's observation could never fire. Spec 05 §9.7: a
    --     requires-target entry answers `adapter_unsupported`, classified by
    --     CraftSchematics.lua's own rule so the menu and this click agree.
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

    -- 8b. No craft option this lane cannot apply. The call is `CraftRecipe(spellId,
    --     casts)` or `DoTradeSkill(index, casts)`, and neither takes a concentration
    --     flag or an item target: a task whose plan priced its craft WITH
    --     concentration, or against a target rule other than `none`, would be crafted
    --     as a different craft from the one it priced. It stops before the call, and
    --     the diff names the option; the game's own window can apply both.
    if inputs.applyConcentration == true then
        return stop("validation_failed",
            { condition = "8b", field = "applyConcentration", was = true })
    end
    local rule = inputs.itemTargetRule
    if rule ~= nil and rule ~= "none" then
        return stop("validation_failed",
            { condition = "8b", field = "itemTargetRule", was = rule })
    end

    -- 14a. The batch size, resolved BEFORE the carried walk because condition 9
    --      counts `q x casts` and a walk against an unresolved batch would compare
    --      against the wrong number. A local batch has no cumulative progress to
    --      subtract: there is no task for a second click to be the rest of. A plan
    --      task's is the larger of the plan's own count and this character's
    --      record, which is what survives a reload of the same plan.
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
    -- 14b. The CALLER's own limit on this batch, applied HERE rather than by a
    --      caller writing over a prepared row: `commit` re-derives every condition
    --      inside the click, so a number written onto `prepared.casts` alone is
    --      recomputed straight back up to the ceiling and the client is asked for a
    --      batch the player never confirmed. A limit only ever lowers.
    local limit = positiveInt(inputs.castLimit)
    if limit ~= nil and limit < casts then casts = limit end
    if casts < 1 then
        return stop("revalidation_diff",
            { condition = 14, field = "casts", now = casts })
    end

    -- 9. Carried reagents >= q x casts, from the ONE snapshot this click shares,
    --    matched on the FULL item key including the variant suffix.
    local shot = self:CraftContainerSnapshot()
    local reagents = inputs.reagents
    for i = 1, #reagents do
        local entry = reagents[i]
        if type(entry) == "table" and type(entry.k) == "string" then
            local need = (positiveInt(entry.q) or 0) * casts
            local have = carriedFor(shot, entry.k)
            if entry.o ~= true and have < need then
                return stop("insufficient_materials",
                    { condition = 9, field = entry.k, was = need, now = have })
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
    if inCombat() then return stop("in_combat", { condition = 12 }) end

    -- 13. The session refusal latch is clear.
    if latched then
        return stop("adapter_unsupported",
            { condition = 13, field = "latch", now = latchReason })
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
--
-- PRIMARY are the three spellcast events filtered to unit "player": they are the
-- most broadly available completion signals the client has. Secondary are each
-- generation's own list events. Corroboration is the bag diff, which sizes the lot
-- the batch produced (`observedOutput`) — and it is EVIDENCE rather than authority,
-- so that size is the observed increase floored at 0 and capped at what the casts
-- could yield.
--
-- The diff books no REAGENT list. A `craft_observed` row has no cell for one — the
-- server assembles a crafted lot's cost basis from the reagents the plan named and
-- the ledger rows that bought them, and the helper sends `reagents: None` — so an
-- array built here was handed to the ledger's chokepoint and dropped there.
local OBSERVE_EVENTS = {
    "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED",
    "UPDATE_TRADESKILL_CAST_STOPPED", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_UPDATE",
    "UPDATE_TRADESKILL_RECAST", "BAG_UPDATE", "BAG_UPDATE_DELAYED",
}

-- The events whose payload names a unit, and so the ones a frame can be asked to
-- deliver for the player alone.
local PLAYER_UNIT_EVENTS = {
    UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_INTERRUPTED = true,
    UNIT_SPELLCAST_FAILED = true,
}

local observer = nil
local pending = nil

-- ── Every batch, numbered, and how it ended ─────────────────────────────────
--
-- The press a surface hangs on a batch has to END the way the batch ended, and a
-- settlement reached from a client event hands its answer to nobody: `CraftSettle`
-- runs inside the observation frame's handler. So every window `commit` opens takes
-- the next number, and `CraftSettle` keeps what that window settled on under it. A
-- surface reads the number when its press goes pending and the outcome once the
-- window has closed — the batch ITS click opened, never merely the latest, because
-- one of the game's own windows can hold a press while the other lane's batch runs.
--
-- Bounded, because a press waits on one batch at a time: a handful of numbers is
-- every answer a surface can still be asking for.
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

-- The size of the lot this batch produced. The bag diff first, because that is what
-- the client actually did — floored at 0 and capped at what the casts could yield,
-- since a diff is EVIDENCE and not authority. Where the diff says nothing (a client
-- that reported the casts and no bag change, or a craft whose result never lands in
-- a bag) the plan's own declared yield stands in for the casts we DID observe: a lot
-- with no size is a cost basis with nothing to divide by, and zero would be a claim
-- that the craft produced nothing. `crafts` is what the batch settled on: a batch the
-- game stopped part-way declares the yield of the casts it made, never of the batch.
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

    -- The batch is booked BEFORE its receipt, because `progress.qty` is the task's
    -- running total and never this batch's: the server keeps max(stored, reported)
    -- (spec 02, Wave 3 D16), so a batch count on a one-cast-per-press client reported
    -- 1, 1, 1 and the site held a three-craft task at one for ever. The total is
    -- condition 14's own rule (`craftsDone`), held to the receipt's int4 bound.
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

-- WHOSE CAST THIS IS. The unit filter alone is not identity: the player casts other
-- spells while a craft is in flight — a bandage, a drink, a buff, a mount — and each
-- one is a `UNIT_SPELLCAST_SUCCEEDED` on unit "player". Counting those advanced
-- `completed` past crafts the client never made, which settles the batch early and
-- mints a `craft_observed` lot the server attaches real reagent purchases to. The
-- payload carries the spell at its THIRD argument (unitTarget, castGUID, spellID),
-- so the recipe's own spell id is what the window matches on.
--
-- NIL-TOLERANT ON BOTH SIDES, deliberately. A row with no spell id (the local lane
-- resolves an item key without one) and a client that reports no spell id have both
-- told us nothing to filter with, and refusing every signal there would turn every
-- craft on such a client into `unknown` — a worse answer than the one this filter
-- exists to prevent. Where both are known the match is exact.
local function castIsOurs(unit, spellId)
    -- A unit this client flags as secret cannot be read, so it is not the player's.
    if secret(unit) or unit ~= "player" then return false end
    if pending == nil or pending.spellId == nil then return true end
    local reported = readableNumber(spellId)
    if reported == nil then return true end
    return reported == pending.spellId
end

-- Whether the LAST cast's product has already landed, so the batch may settle on its
-- completion signal. A one-cast batch keeps the rule it always had: any bag change
-- inside the window is that cast's. A BATCH needs more, because the bag change a
-- previous cast caused is still "seen" when the last cast reports — settling on it
-- read the diff one lot short and booked a `craft_observed` row with fewer items than
-- the batch made (every WoW Forever batch press). So a batch settles here only once
-- the client has settled its bags once per cast, or the product it names is already
-- in the bags in full; otherwise it waits for the bag update after the last cast
-- (`onObserveEvent`'s first branch), with the read-time deadline as the backstop.
local function lastLotLanded(row)
    if row.casts <= 1 then return row.sawBags == true end
    if (row.bagRounds or 0) >= row.casts then return true end
    if row.outputItemId == nil or type(row.snapshot) ~= "table" then return false end
    local ok, after = pcall(BBB.CraftContainerSnapshot, BBB)
    if not ok or type(after) ~= "table" or type(after.byId) ~= "table" then return false end
    local before = type(row.snapshot.byId) == "table" and row.snapshot.byId[row.outputItemId]
        or 0
    local gained = (after.byId[row.outputItemId] or 0) - before
    return gained >= row.casts * (row.outputQtyPerCraft or 1)
end

-- A cast the window counted keeps it open for the casts still to come: each one
-- pushes the deadline to a cast's length plus the observation timeout past NOW. The
-- window fixed at the click assumed no time between casts, so a long WoW Forever
-- batch reached it while the client was still casting and settled mid-batch — the
-- press offered again over a craft in flight, and the lot booked short.
local function extendDeadline(row)
    local now = frameClock()
    if now == nil or row.deadline == nil then return end
    local left = row.casts - row.completed
    local wanted = now + observeTimeout() + (left > 0 and (row.perCast or 0) or 0)
    if wanted > row.deadline then row.deadline = wanted end
end

-- The plan lane's casts, remembered for a moment so CraftQueue.lua's cast watch can
-- tell them from the player's own: "one list, two origins, never summed" means a
-- task's craft must not also count down the player's own row for that recipe. The
-- two frames hear one event in whichever order the client delivers it, so this keeps
-- the last few cast GUIDs the plan lane counted (the watch asking AFTER this window
-- counted it) beside the pending lane itself (asked BEFORE).
local PLAN_CASTS_KEPT = 8
local planCasts = {}

local function rememberPlanCast(guid)
    if pending == nil or pending.lane ~= "plan" or guid == nil or secret(guid) then return end
    planCasts[#planCasts + 1] = guid
    if #planCasts > PLAN_CASTS_KEPT then table.remove(planCasts, 1) end
end

-- The observation frame's handler. It RECORDS and settles; it never acts, and it
-- never issues the next call — that is the property "nothing chains" is made of.
local function onObserveEvent(_, event, a1, a2, a3)
    if event == "BAG_UPDATE" or event == "BAG_UPDATE_DELAYED" then
        invalidateSnapshot()
        if pending == nil then return end
        pending.sawBags = true
        -- THE SETTLE THE COMPLETED BATCH WAS WAITING FOR. `DoTradeSkill` reports the
        -- cast inside the call on every legacy client and the bags change in a later
        -- packet, so a batch settled on the completion alone diffed the pre-call
        -- snapshot against itself and the output fell through to the declared
        -- ceiling (BBB-430-97). `BAG_UPDATE_DELAYED` rather
        -- than `BAG_UPDATE` because the client fires one per bag and coalesces at
        -- the end of the frame — settling on the first would read half a diff.
        if event == "BAG_UPDATE_DELAYED" then
            pending.bagRounds = (pending.bagRounds or 0) + 1
            -- A batch the client stopped short of its count (`stopped`, below)
            -- settles once the bags have settled once per cast it reported.
            if pending.completed >= pending.casts
                or (pending.stopped and pending.bagRounds >= pending.completed) then
                BBB:CraftSettle()
            end
        end
        return
    end
    if pending == nil then return end
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        if not castIsOurs(a1, a3) then return end
        pending.sawSignal = true
        pending.completed = pending.completed + 1
        rememberPlanCast(a2)
        -- A batch whose last lot already landed settles HERE, which is the order a
        -- client that reports the cast late takes; one whose bags have not moved
        -- waits for the branch above, backstopped by the read-time deadline.
        if pending.completed >= pending.casts and lastLotLanded(pending) then
            BBB:CraftSettle()
            return
        end
        extendDeadline(pending)
        return
    end
    if event == "UNIT_SPELLCAST_FAILED" then
        if not castIsOurs(a1, a3) then return end
        pending.sawSignal = true
        pending.failed = true
        BBB:CraftSettle()
        return
    end
    if event == "UNIT_SPELLCAST_INTERRUPTED" then
        if not castIsOurs(a1, a3) then return end
        pending.sawSignal = true
        pending.interrupted = true
        BBB:CraftSettle()
        return
    end
    if event == "UPDATE_TRADESKILL_CAST_STOPPED" then
        pending.sawSignal = true
        -- THE END OF EVERY MODERN BATCH, not only an interruption: Blizzard's own
        -- crafting page takes its cast bar down on this event (`Cleanup`, live and
        -- forever branches), and the client fires it in the frame of the last cast,
        -- before that cast's product reaches the bags. Settled here, a WoW Forever
        -- batch diffed the bags one lot short and booked a `craft_observed` row with
        -- fewer items than it made. So a stop behind a reported cast only marks the
        -- batch as ending: the bag update after it settles it (`onObserveEvent`'s
        -- first branch), as does a cast the client reports after the stop, with the
        -- read-time deadline as the backstop. A stop before any cast is still the
        -- cancelled batch it always was.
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

-- The observation frame, built on the FIRST question this family is asked and not
-- at load. A player who never opens the crafting section pays for no frame and no
-- nine registrations — the shape `UI/Widgets.lua` takes for the refusal channel and
-- `mock/tradeskill.lua` takes for its own cast delivery. It is armed from the
-- container snapshot as well as from the commit, because the snapshot's memo is
-- invalidated by this frame's `BAG_UPDATE` half: a memo with no listener behind it
-- would answer a click with the bags the player had two minutes ago.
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
        -- Each registration is its OWN pcall: RegisterEvent RAISES on an event this
        -- client does not publish, and one absent name must not cost the other
        -- eight.
        --
        -- The three spellcast events are asked for the PLAYER alone where the frame
        -- can say so: Retail 12.x marks their payloads secret for every other unit,
        -- and a frame registered for all of them would be handed those payloads to
        -- compare. `castIsOurs` still filters the unit for a client whose frames
        -- cannot register per unit.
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

-- The session's shared protection listener, armed immediately before a protected
-- call and not one frame earlier. `Probe.lua`'s listener is file-local and armed
-- from `/bbb probe` alone, so a session where the player never typed it would report
-- a refusal as a timeout with the wrong reason code — but arming at load would put a
-- frame on every client that merely LOADS this file, which is every client.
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
    local limit = type(task) == "table" and positiveInt(task.castLimit) or nil
    if type(uid) ~= "string" then return false, "validation_failed" end
    if not callable(self.ActionFamilyEnabled) then return false, "adapter_unsupported" end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, FAMILY)
    if not ok or enabled ~= true then return false, "adapter_disabled" end
    local resolved, reason, diff = revalidate(self, { taskUid = uid, taskRevision = revision,
        castLimit = limit })
    -- A refusal's diff rides out as a FOURTH return, so the arm can say the stop's own
    -- sentence (`BBB:CraftStopText`) rather than only its wire word's.
    if resolved == nil then return false, reason, nil, diff end
    -- The resolved batch rides out as a THIRD return rather than as a second call:
    -- the confirm pane states the batch it will make (ES-CRAFT-25) and this is the
    -- pass that computed it. Additive, so the two-value callers are unaffected.
    return true, nil, resolved
end

-- ── prepare ─────────────────────────────────────────────────────────────────

-- The full live revalidation, run before the confirmation is offered. Answers the
-- prepared record, or the refusal word and — where an input moved — the diff.
function BBB:CraftPrepare(request)
    if type(request) ~= "table" then return nil, "validation_failed" end
    return revalidate(self, request)
end

-- ── The local lane's two named entries ──────────────────────────────────────

-- Whether the row the player selected (a recipe, or a queued row of their own) could
-- be crafted right now, and the wire word for why not. Reads only. The kill switch is asked FIRST
-- and by name, exactly as `CraftTaskCanRun` asks it: one switch takes both lanes
-- down, because a switched-off family must not leave a live commit behind on the
-- one tab that needs no plan to reach it. Answers whether it could, and the wire
-- reason code where it could not.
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

-- The full live revalidation for a local row, run before the confirmation is
-- offered. The result is the SAME prepared shape the plan lane produces, so
-- `BBB:CraftCommit` is one function for both lanes rather than two. Answers the
-- prepared record, or the refusal word and — where an input moved — the diff.
function BBB:CraftLocalPrepare(request)
    local shaped = asLocal(request)
    if shaped == nil then return nil, "validation_failed" end
    return revalidate(self, shaped)
end

-- ── commit: the one place a craft call is reachable ─────────────────────────

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return {
        ok = false,
        taskUid = prepared and prepared.taskUid or nil,
        casts = 0,
        refusal = { reason = reason, diff = diff },
        guided = latched or nil,
    }
end

-- The verdict the client gave OUR call, and only ours. The refusal events are global
-- and carry the offending addon and function name, so time alone would attribute any
-- other addon's refusal inside the window to this call — and the latch would then
-- make the misattribution durable.
local function refusalVerdict(self, token)
    if not callable(self.WorkflowActionRefusal) then return nil end
    local ok, verdict = pcall(self.WorkflowActionRefusal, self, token)
    if not ok or type(verdict) ~= "string" then return nil end
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

-- THE ONE FUNCTION IN THIS FILE THAT NAMES A CRAFT CALL. Everything above prepares
-- it and everything below observes it.
local function performCraft(family, resolved)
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

    -- A batch already in flight is not a second click's business: one confirmation
    -- performs one batch, and the next needs the next click.
    --
    -- A window whose DEADLINE has passed is closed first, and a click is a read: the
    -- completed batch now waits for its bag update, so a client that reported the
    -- cast and never a bag change would otherwise hold the family unarmable until
    -- something else happened to read the window.
    if pending ~= nil then self:CraftObserve() end
    if pending ~= nil then
        return commitRefusal(self, prepared, "throttled")
    end

    -- The SAME thing is revalidated inside the click that was resolved outside it,
    -- named the way its own lane names a row: the plan lane by task uid, the local
    -- lane by the player's own request. A commit that re-derived from something
    -- else would be the gap the conditions exist to close.
    --
    -- The cast LIMIT rides across with it. `revalidate` recomputes `casts` from the
    -- ceiling and what remains, so a limit the arm resolved under has to be part of
    -- what the click re-derives from or the press makes a bigger batch than the pane
    -- stated (BBB-430-32).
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
        completed = 0,
        failed = false,
        interrupted = false,
        sawSignal = false,
        startedAt = frameClock(),
        deadline = (frameClock() or 0) + observeTimeout()
            + batchAllowance(resolved.spellId, resolved.casts),
    }

    local made, raised = performCraft(resolved.writeFamily, resolved)

    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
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

--- Bind a control's click to this family's commit. The one place a click reaches
--- the craft call: the confirm press below presses a seam bound through here inside
--- the player's own click, because this file owns what a click DOES — the file that
--- makes a protected call is the file that must be reachable from the click that
--- made it. One click still performs one batch: the observation window, not this
--- binding, is what holds the next one.
---
--- `context.prepared` is what the press's revalidation resolved. `context.onResult`,
--- when present, is handed the commit's own answer (a client ignores what an OnClick
--- returns); a raise inside it is contained.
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
--- also counts down the player's own queued row for the same recipe.
function BBB:CraftCastIsPlanLane(spellId, castGUID)
    if castGUID ~= nil and not secret(castGUID) then
        for index = 1, #planCasts do
            if planCasts[index] == castGUID then return true end
        end
    end
    if pending == nil or pending.lane ~= "plan" then return false end
    local id = readableNumber(spellId)
    return pending.spellId == nil or id == nil or id == pending.spellId
end

-- ── The registry entry ──────────────────────────────────────────────────────
--
-- REGISTERED LAZILY, on the first question anybody asks this family.
-- `RegisterActionAdapter` asserts a nil slot and the registry is per-SESSION state,
-- so a family that claimed its slot at load would refuse every later registration
-- for it — including the ones the sibling surfaces' suites make to describe a client
-- this file is not the subject of.
local registered = false

--- Register the craft family with `Actions.lua` if it is not already there.
--- Idempotent and never raises.
function BBB:CraftEnsureAdapter()
    if not callable(self.RegisterActionAdapter) then return false end
    if callable(self.ActionAdapter) then
        local ok, held = guarded(self.ActionAdapter, self, FAMILY)
        if ok and held ~= nil then
            registered = true
            return true
        end
    end
    if registered then return false end
    registered = true
    pcall(self.RegisterActionAdapter, self, {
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
    })
    return self:ActionAdapter(FAMILY) ~= nil
end

-- ── The confirm affordance on the crafting pane ─────────────────────────────
--
-- The BUTTON is this file's because the file that makes the protected call is the
-- file that must be reachable from the click that made it; the PANE is
-- `Crafting.lua`'s and is handed here rather than reached for. Nothing else about
-- the pane is touched: the four money rows, the reagent lines and the reason line
-- the price fence walks are exactly where that file put them.
local confirm = { button = nil, reason = nil, batch = nil, panel = nil, prepared = nil,
    spec = nil, seam = nil }

-- The LOCAL lane's own affordances: the Recipes tab's (the default, `recipes`) and
-- the queue's local rows' (`queue`). Each its own record rather than a second context
-- on one button, because the panes are on screen at different times over DIFFERENT
-- prepared rows: one record would let a press on one tab commit whatever the other
-- last resolved. The plan lane's `confirm` above is a third.
local DEFAULT_LOCAL_LANE = "recipes"
local localConfirms = {}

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

local function setReasonText(record, text)
    local region = record.reason
    if region == nil or not callable(region.SetUntrusted) then return false end
    local ok = pcall(region.SetUntrusted, region, text)
    return ok
end

-- The batch line, and why it is a SEPARATE region from the reason (ES-CRAFT-25).
--
-- `BBB.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR` may raise this client's ceiling from one
-- to N once the owner's in-client checklist answers what a batch actually costs,
-- and the assisted-execution contract is that the player confirms THIS action: a
-- pane reading "Craft next" over a call that makes five would be a confirmation for
-- something they were never shown. So the pane states the batch it will actually
-- make, and it is the resolved `casts` rather than the ceiling — a task with two
-- left under a ceiling of four makes two.
--
-- Beside the reason rather than inside it because they answer different questions
-- and are true at different times: the reason says why this cannot start, the batch
-- says what starting it does. A row that cannot run states NO batch, which is
-- `Crafting.lua` §9.3's own rule that a non-`ok` revalidation renders no figure.
--
-- Takes the record like `setReasonText` does: the QUEUE's two presses (the plan's and
-- the player's own rows') carry this line; the Recipes tab's local affordance
-- (ES-CRAFT-24) states its batch through that pane's own `casts` cell, so its record
-- simply has no batch region and this answers false there.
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
--
-- The fields of this family's own diff (`{ condition, field, was, now }`) that the
-- bar's diff panel can name: UI/Widgets.lua's ten field keys are a closed set, and a
-- field the panel cannot label is not drawn. A revision is the plan's age, as
-- Shopping draws it; a reagent line (`i:<id>`) is the count the batch needs against
-- the count the bags hold. The profession, the recipe, the cooldown and a free bag
-- slot have no key, and their stop is the craft's own sentence alone.
local DIFF_FIELD_FOR = {
    revision = { key = "planFreshness", kind = "count" },
}
local REAGENT_FIELD = { key = "qty", kind = "count" }

-- What a stop hands the confirm widget: the craft's OWN word as the reason, and the
-- field its diff moved where the panel can draw one. The word stays this family's
-- rather than a catalog near-miss because the bar states a craft stop in the
-- adapter's sentence (the reason line beside the press, written just before this
-- answer), and a stop that said `revalidation_raised` claimed an error the addon
-- never hit — with no field, it drew an empty strip.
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
--
-- The confirm press's OnClick is the widget's own — the freshness belt, the unknown
-- latch, the revalidation, the pending window — so the craft call cannot be bound
-- onto the press itself. It is bound through `BBB:CraftBindCommit` onto a SEAM, a
-- button that is never shown and takes no mouse, and the press's `perform` runs the
-- seam's click inside the player's own: the commit happens under that hardware event,
-- through the one binder this file publishes, and nowhere else. `Logistics.lua`'s
-- presses reach their adapters the same way. Answers the commit's own table, or nil
-- where no seam could be built or bound.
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

-- The press's `perform`. A refusal the client attributed to this call is the ladder's
-- `refused_by_client`, so the widget degrades the family and the press is rebuilt as
-- the guided row (the adapter has already latched); every other refusal is the
-- craft's own word, said on the reason line before the widget renders the stop.
local function performFor(record)
    local result = pressSeam(record)
    if type(result) ~= "table" then return false, "no_perform" end
    if result.ok then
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

-- How the press ENDED, heard by the file that owns it. The reason line is what the
-- bar voices on a stop and what its context note reads, so every ending keeps it in
-- step with the press: a failure the craft has a sentence for is said in those words
-- whichever path settled it — this press's perform, the widget's refusal probe, or
-- the crafting section following what `CraftObserve` saw — a failure it has none for
-- leaves the line as the click wrote it, and a finished, cancelled or unknown batch
-- clears a sentence an earlier click left. `attempted` and `blocked` belong to the
-- click itself, whose perform and revalidation have already written their line.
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

-- ONE builder for both affordances. The lane difference is the request the button
-- carries and the handles the pane hangs it off; everything else — the mechanism
-- read, the cache-only revalidation, the perform that routes through the seam, the
-- reason line beside it — is identical, and a second copy is how two buttons on one
-- family come to disagree about what a refusal renders. Answers the press, or nil
-- where the widget refused to build one.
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
        -- on screen and says so in its own word (`BBB:CraftPressCaption`).
        caption = spec.captionKey == nil and "CRAFT_NEXT" or nil,
        key = spec.captionKey, fallback = spec.captionFallback,
        width = spec.width or 150,
        point = spec.point,
        -- THE GUIDED FALLBACK, DECLARED AT BUILD, because the mechanism is a
        -- RUNTIME answer per (family, flavor, generation) and this family takes
        -- player-executes on the modern generation. A confirmation built without
        -- it refuses to build there at all, and `mountConfirm` then clears
        -- `record.panel` — leaving the queue with NO affordance and no sentence,
        -- instead of the display-only + guided-manual arm this lane degrades to.
        -- The sentence is the catalog's generic one: `UI.GuidedText` owns the
        -- instructions the widget layer ships, and a key spelled here would be
        -- invisible to the locale scanner (a key handed to a widget through an
        -- opts field is not a resolver call).
        guided = { instructionId = "GENERIC" },
        -- Cache-only by contract: every read below is one the client already holds,
        -- and the asynchronous half — opening a profession window, walking a list —
        -- belongs to the surface, before the click.
        revalidate = function(ctx)
            local request = ctx and ctx.request or {}
            local resolved, reason, diff = revalidate(BBB, request)
            if resolved ~= nil then
                record.prepared = resolved
                return true
            end
            setReasonText(record, BBB:CraftStopText(reason, diff))
            -- A refusal AT THE CLICK is a receipt (spec 05 §5.7: a precondition
            -- fails => `task_blocked`), where the same refusal at an arm or a paint
            -- is the surface asking a question and mints nothing. The local lane's
            -- request carries no task, so it has no `task_blocked` to mint and this
            -- answers false there.
            blockedReceipt(BBB, request, reason)
            return false, stopDiff(reason, diff)
        end,
        perform = function() return performFor(record) end,
        outcome = outcomeFor(record),
        onMechanismChanged = function() remountConfirm(record) end,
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
    -- The batch line, above the button rather than beside it: it describes what the
    -- press does, so it reads before the press rather than after the caption. Only
    -- the lane whose spec names a key for it gets one (the queue's); the local lane's
    -- pane already says what one press makes in its own `casts` cell.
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

-- THE LADDER REACHES THE PRESS. The widget reads its mechanism once, when the press
-- is built, so a family the client refused (the widget's degrade, after the adapter
-- latched) kept a pressable button that dead-ended in the registry's arm gate, and a
-- guided row whose try press the player used kept standing until a reload. The press
-- is rebuilt for the mechanism the family answers NOW, takes the old one's place —
-- in the bar's primary slot where it stood in one — and the crafting section is asked
-- to paint, which is what arms the new press over the row the player selected. The
-- old press lets its task go and comes down: WoW frames are never destroyed, and this
-- runs at most once per move of the family's record.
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
    if bar ~= nil and callable(bar.SetPrimary) then
        local slot = type(bar.slots) == "table" and bar.slots.primary or nil
        if slot ~= nil and callable(fresh.SetParent) then
            pcall(fresh.SetParent, fresh, slot)
        end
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
    return mountConfirm(localRecord(lane), panel, {
        width = 120,
        point = point or { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", -8, 8 },
        buttonKey = "craftLocal", reasonKey = "craftLocalReason",
        batchKey = lane == "queue" and "craftBatch" or nil,
        captionKey = lane ~= "queue" and "CRAFT_PRESS_CRAFT" or nil,
        captionFallback = lane ~= "queue" and "Craft" or nil,
    })
end

--- The caption a lane's press carries at rest: "Craft next" over the queue (the
--- plan's lane and the player's own rows), "Craft" on the Recipes tab, whose press
--- crafts the recipe on screen rather than the next of anything. Spelled at a resolver
--- so the locale scanner reads the key beside its fallback; the press is handed the
--- same pair through its opts.
function BBB:CraftPressCaption(lane)
    if lane == "queue" and type(UI.ConfirmCaption) == "function" then
        return UI.ConfirmCaption("CRAFT_NEXT")
    end
    return label("CRAFT_PRESS_CRAFT", "Craft")
end

--- Arm the affordance for the row the pane is painting. Never triggers a click.
function BBB:CraftArmConfirm(row)
    if confirm.button == nil then return false end
    if type(row) ~= "table" or type(row.taskUid) ~= "string" then
        return self:CraftDisarmConfirm()
    end
    confirm.prepared = nil
    -- The resolved batch comes out of the SAME revalidation the arm already runs:
    -- a second pass would double the click-path cost the suite measures, and two
    -- passes could disagree about the row the player is looking at.
    -- The row's own cast limit, threaded through BOTH the verdict that writes the
    -- batch line and the request the button carries, so the number the pane states
    -- and the number the click asks the client for are ONE number.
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

--- Arm the LOCAL affordance for the Materials row the pane is painting, and render
--- the refusal's own SENTENCE where it cannot run. A control that greys without
--- saying why is the silence this addon's fail-visible rule forbids.
---
--- The context carries NO `taskUid`, which is what keeps the widget catalog's
--- one-armed-button-per-task register out of a lane that has no tasks at all.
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
    if not callable(record.button.SetContext) then return false end
    local armed = pcall(record.button.SetContext, record.button, {
        request = asLocal(request),
        asOf = frameClock(),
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
    if record.button == nil or not callable(record.button.Disarm) then
        return false
    end
    pcall(record.button.Disarm, record.button)
    return true
end

--- A local affordance itself (the Recipes tab's by default), for the frame walk and
--- for the suite.
function BBB:CraftLocalConfirmButton(lane) return localRecord(lane).button end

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

-- THE CLOSED WORD SET THE `/bbb craft…` ARM ACCEPTS, published from here because
-- this file is the one that ACTS on the words. `Core.lua`'s arm reads this table at
-- call time and enters on a member and on nothing else, so the vocabulary is stated
-- ONCE: a word added here is accepted by the ladder with no edit to the handler, and
-- a word dropped here reaches the command list like every other unusable subcommand.
--
-- BBB-430-124 is what the single spelling is for. The arm's capture takes any
-- trailing letters, so `/bbb craftx` and `/bbb crafting` used to enter it and be
-- answered "crafting is not available on this client." — a claim about the CLIENT'S
-- CAPABILITY, on a client where `/bbb craft reset` works. R2-UI-G closed the arm to
-- the two words but had to spell them in `Core.lua`, leaving one vocabulary in two
-- files: the shape that produces exactly that class of defect the next time a word
-- moves. This is the same set, in the file that owns it.
--
-- The EMPTY STRING is a member, and deliberately: `/bbb craft` is the read-only form
-- and `CraftSlashCommand` acts on it exactly as it acts on `reset`. Anything else
-- the ladder answers false for, which is the property the suite asserts both ways.
BBB.CRAFT_SLASH_WORDS = {
    [""] = true,
    reset = true,
}

-- The read-only status ladder, and the latch reset. Prints; performs nothing.
-- `arg` is the whitespace-stripped remainder of the command.
function BBB:CraftSlashCommand(arg)
    if not callable(self.Print) then return false end
    if arg == "reset" then
        -- The reason the latch held is the choke's refusal word (`action_blocked` or
        -- `action_forbidden`, refusalVerdict's only two), and it was printed as that
        -- token. Both mean one thing to a player — the game refused a craft call —
        -- so the sentence says that and carries no token.
        local standing = self:CraftClearLatch()
        if standing then
            self:Print(label("CRAFT_LATCH_CLEARED",
                "Crafting is allowed again; the game had refused a craft call"
                .. " this session."))
        else
            self:Print(label("CMD_CRAFT_LATCH_NONE",
                "The craft family is not latched."))
        end
        return true
    end
    if arg ~= "" then return false end

    -- The shell first, where it opens: the ladder is what a player gets when the
    -- window is unavailable, not a second surface competing with it. Gated on the
    -- OUTCOME rather than on the method, which is the `/bbb` arm's own rule — the
    -- shell publishes its opener on every load and answers false under its kill
    -- switch, so asking whether the method exists would say nothing.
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
    self:Print(BBB.FormatLabel("CMD_CRAFT_FAMILIES",
        "crafting: read %s · write %s", read, write))

    local open = openProfession()
    if open == nil then
        self:Print(label("CRAFT_PROFESSION_NOT_OPEN", "Open a profession window first."))
    end
    if write == "none" or write == "craft" then
        self:Print(label("CRAFT_UNSUPPORTED_CLIENT",
            "this version of WoW has no crafting call the addon can make."))
    end

    -- The whole queue the section lists — the player's own rows and the plan's — where
    -- the section publishes it, the plan's alone otherwise.
    local rows = nil
    if callable(self.CraftQueueViewRows) then
        local ok, all = pcall(self.CraftQueueViewRows, self)
        if ok and type(all) == "table" then rows = all end
    end
    if rows == nil and callable(self.CraftQueueRows) then rows = self:CraftQueueRows() end
    local ready = 0
    for index = 1, (rows and #rows or 0) do
        if rows[index].status == "ready" then ready = ready + 1 end
    end
    if callable(self.CraftFooterText) then
        self:Print(self:CraftFooterText(rows and #rows or 0, ready))
    end

    local state = "declared"
    if callable(self.ActionState) then
        local okState, answer = pcall(self.ActionState, self, FAMILY)
        if okState and type(answer) == "table" then state = answer.level end
    end
    self:Print(BBB.FormatLabel("CMD_CRAFT_ADAPTER", "adapter: %s", tostring(state)))
    -- The latch in the refusal's own words, with the command that lifts it, rather
    -- than the refusal word the choke recorded.
    if latched then
        self:Print(label("CRAFT_BLOCKED_LATCHED",
            "the game refused a craft call this session; type /bbb craft reset to"
            .. " allow another."))
    end
    return true
end
