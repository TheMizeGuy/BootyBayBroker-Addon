-- Crafting.lua — the in-game crafting section: its shell and its four tabs.
--
-- WHAT THIS FILE IS. The view of the crafting menu. Since the owner's 2026-09-25
-- local-first decision ("Work on there own and on the website", and of this very
-- menu: "the crafting menu in the bbb addon UI does nothing") it works on its own in
-- game, with no plan, no helper and every consent lane off, and it still takes the
-- website's craft tasks as an extra source when task sync delivers them:
--
--   Queue      the player's own queue (CraftQueue.lua's `craftQueue`) and the plan's
--              `craft` tasks, one list, two origins, never summed. "Craft next"
--              crafts the selected row, or the first ready one of the player's own.
--   Recipes    every recipe this character knows (CraftQueue.lua's `craftKnown`,
--              captured whenever a profession window opens) and the window open
--              right now: cost, profit and how many the bags make, a quantity, and
--              three presses — Craft, Queue and Shop missing.
--   Materials  the queue's bill of materials: need, bags, bank, alts, short, and what
--              the shortfall costs; "Shop missing" puts it on a shopping list.
--   Gather     the plan's `gather` tasks. Shown only while the plan carries some.
--
-- It performs NO client action. CraftAdapter.lua registers the `craft` family and
-- owns every press; this file arms a press over the row on screen and nothing else.
--
-- ── THE FOUR PROPERTIES THIS FILE EXISTS TO HOLD ────────────────────────────
--
--   1. EVERY FIGURE IS ATTRIBUTED, AND NONE IS READ HERE. The owner lifted the old
--      "no price accessor" rule for the in-game menus ("Yes, show prices") on the
--      condition that a menu inherits every gate the tooltip has. So this file names
--      no price reader at all — `tests/support/price_fence.lua` keeps it off the
--      allowlist — and every market figure it renders comes from CraftQueue.lua,
--      which reads the owner's value rule (cheapest min buyout, else market value)
--      once per item per paint, only for recipes this character knows and their
--      materials:
--        (i)   each figure is shown with its source and age (the tooltip's own
--              words) in the detail pane, and the list carries the age of the
--              oldest figure a row was computed from;
--        (ii)  no source open — the kill switch, a lapsed window, no delivery and no
--              sweep — means NO figure anywhere, and the banner says what to do in
--              game; a window that closes while the section is shown retracts every
--              figure (`UI.ArmPriceRetraction`);
--        (iii) a plan task's own four money leaves stay the plan's, each beside the
--              `srcs[]` legend entry it resolves to, and are never mixed into the
--              market arithmetic.
--      `test_crafting_ui.lua`'s frame walk is the enforcing artifact.
--
--   2. EVERY PLAN FIGURE COMES THROUGH `BBB:WorkflowActionTask`. Spec 02's choke is
--      the only reachable path to an `action` block, and its gate 6 is the
--      executable form of workflow-plans-design.md property 1: every money-valued
--      leaf, at any depth, resolves to a legend entry whose name is non-empty and
--      whose `asOf` is a valid safe integer, or the TASK IS BLOCKED rather than
--      rendered without it. A non-`ok` return renders the reason and ZERO plan
--      figures. `paintPane` below is the single call site.
--
--   3. AN UNREADABLE ROW COSTS ITS OWN ROW. A plan is up to 200 tasks written by
--      a server this client cannot audit. A task whose `action` the choke refuses
--      still becomes a row, carrying its refusal word, because a refusal that
--      hid the task is the silence "fail visibly" exists to prevent; a task of a
--      kind this file does not route is passed over and counted. A queued recipe
--      the game has not listed for this character keeps its row and says so.
--
--   4. EVERY CLIENT AND SIBLING CALL IS FEATURE-DETECTED AND CONTAINED. This
--      file loads on every flavor, ahead of an adapter that may not be in this
--      build at all and beside a shell that may predate the seam. Every call out
--      is `type(f) == "function"` then `pcall`.
--
-- ── WHY THE NAME LADDER, AND WHY IT IS NOT `task.title` ─────────────────────
--
-- Section 9.3 forbids rendering the plan's own `title` or `action.recipe.name` in
-- the Recipe column: both are server-authored text, and the client's own recipe
-- and item names are the ones that read correctly on a translated client. But
-- `GetItemInfo` returns nil for an item this client has not cached yet
-- (Names.lua:117-153 documents exactly that), so the column walks a ladder:
--
--   1. the client's own recipe name where the client can answer BY ID — the
--      modern `C_TradeSkillUI.GetRecipeInfo(spellId).name`;
--   2. the RESULT ITEM's cached name;
--   3. `C_Item.RequestLoadItemDataByID` (feature-detected) plus a one-shot
--      `GET_ITEM_INFO_RECEIVED` re-render, with the locale key CRAFT_ITEM_PENDING
--      on screen meanwhile.
--
-- Never blank, and never the server string. The legacy and Craft families publish
-- no by-id recipe read at all — their names are addressed by the window's own row
-- INDEX, which is a moving handle this surface deliberately does not hold (the
-- index-mismatch refusal is `CraftAdapter.lua`'s, at confirm time) — so on those
-- clients rung 2 is the answer, and the profession the row belongs to is named in
-- its Status cell rather than left to the name to imply.
--
-- ── WHY THE GROUPING IS AN ORDERING ─────────────────────────────────────────
--
-- Section 9.3 wants the queue grouped by profession with the open one first and
-- badged. Injected group-header ROWS would break the two properties the shell's
-- list is built on — a stable id per ordinal and a bind that constructs nothing —
-- so the grouping is expressed as the ORDER (open profession first, then
-- profession name, then the plan's own `displayOrder`), the banner names which
-- profession is open and how many queued rows belong to one that is not, and each
-- such row says `wrong profession` in its own Status cell rather than only on
-- click. Every fact the wireframe's grouping carries is on screen; none of it
-- costs the list its virtualization.
--
-- ── WHY THE HAVE/NEED COUNTERS ARE READ IN CLIENT ───────────────────────────
--
-- Section 5.4: the plan carries no per-reagent `onHand`. The counters come from
-- ONE carried container walk per paint, through the same container reads every
-- other surface in this addon uses, so the counter and the click cannot disagree
-- and a bag change between two syncs is visible immediately. The walk is per
-- PAINT, never per bind: `bind` reads memoized strings and nothing else, which is
-- what makes a sixty-row scroll cost nothing.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as FUNCTIONS, never as resolved strings: this file loads before
-- Locales\enUS.lua and every label here resolves at CALL time.
local label = BBB.LocaleLabel

-- ── The kill switch ─────────────────────────────────────────────────────────
--
-- This file's own master, under spec 08's `BBB.ACTION_ADAPTERS_ENABLED` and the
-- `craft` family's own registry vote. Default ON and FAIL-VISIBLE: a switched-off
-- surface still lists its tasks and says why nothing can start, because hiding
-- the task is the silence invariant 9 forbids. Declared with the stored-number
-- idiom so `AppData.lua` — which the desktop writes and which loads last — can
-- turn it off without this file being edited.
if BBB.CRAFTING_ENABLED == nil then BBB.CRAFTING_ENABLED = true end

-- The section id is the SHELL's (UI/Window.lua's nav rows), never a new one: the
-- window's registry refuses an id outside its own twelve. Published so a sibling
-- suite can DERIVE which seats a build has filled rather than transcribe them —
-- the shape `test_ui_sections.lua` already reads the logistics sections with.
local SECTION_ID = "crafting"
BBB.CRAFTING_SECTION = SECTION_ID

-- The task kind this section routes, and the action family it belongs to. One
-- kind, one family: `gather` tasks are the Gather tab's (ES-CRAFT-17) and are
-- deliberately not read here, so a `gather` row cannot reach the queue's pane.
local QUEUE_KIND = "craft"
local QUEUE_FAMILY = "craft"

-- ── The four tabs ───────────────────────────────────────────────────────────
--
-- In the order the tab bar lays them out. Gather is LAST so that hiding it — it is
-- shown only while the plan carries gather tasks — leaves no gap in the bar.
local TABS = { "queue", "recipes", "materials", "gather" }
BBB.CRAFTING_TABS = TABS

-- One function per tab, each holding its own literal key beside its own literal
-- fallback: the only shape `test_locales.lua`'s scanner reads, and the reason the
-- widget catalog's own vocabularies are written this way. The tab BAR is handed
-- the same (key, fallback) pairs through its spec, so one key carries one word to
-- both the tab and the heading below.
local TAB_TEXT = {
    queue = function() return label("CRAFT_TAB_QUEUE", "Queue") end,
    recipes = function() return label("CRAFT_TAB_RECIPES", "Recipes") end,
    materials = function() return label("CRAFT_TAB_MATERIALS", "Materials") end,
    gather = function() return label("CRAFT_TAB_GATHER", "Gather") end,
}

-- ── The queue's states ──────────────────────────────────────────────────────
--
-- Seven, each with its own sentence and none of them a blank well — the shipped
-- tab's failure and the owner's standing rejection. `window-closed` is separate
-- from `blocked` on purpose: "no profession window is open" is a thing the player
-- fixes in one click, and folding it into the choke's generic refusal would have
-- buried the one state that is actually actionable.
local STATES = {
    "no-plan", "no-tasks", "adapter-off", "not-verified", "window-closed",
    "blocked", "ready",
}
BBB.CRAFT_QUEUE_STATES = STATES

-- The row-level vocabulary. Eight words, every one reachable: `ready` (the choke
-- armed the row and its materials are carried), `short` (armed, materials are
-- not), `wrong-profession` (the window it needs is not the open one), `no-window`
-- (no profession window is open at all: a task of this character's the choke holds
-- only for that, or a row of the player's own), `blocked` (the choke refused this
-- row and named a word), `disabled` (the
-- family's own switch is off, so no row can arm), `done` (every craft the task asked
-- for is counted — the plan's receipts or this character's record — so no press is
-- offered over it; the plan still lists it until the next sync drops it), and
-- `elsewhere` (a recipe the craft lane cannot press, from the player's own queue or
-- the plan's: one made in the separate enchanting window of Vanilla and TBC, an
-- enchant cast on a target, or one with a quality slot — a planning row whose
-- materials still count, never armed).
--
-- `on cooldown` is deliberately NOT here. The `craft` action carries no cooldown
-- field (spec 05 section 5.4) because the server drops a cooldown-blocked entry
-- at solve time, and a client-side cooldown read belongs to the adapter's
-- confirm-time revalidation, not to a queue paint. A status word this surface
-- cannot reach would be a word with no test behind it.
local ROW_STATUS = { "ready", "short", "wrong-profession", "no-window", "blocked",
    "disabled", "done", "elsewhere" }
BBB.CRAFT_ROW_STATUS = ROW_STATUS

local STATUS_TEXT = {
    ready = function() return label("CRAFT_STATUS_READY", "Ready") end,
    elsewhere = function() return label("CRAFT_STATUS_ELSEWHERE", "Game window") end,
    ["wrong-profession"] = function()
        return label("CRAFT_STATUS_WRONG_PROFESSION", "Wrong profession")
    end,
    ["no-window"] = function() return label("CRAFT_STATUS_NO_WINDOW", "Window closed") end,
    blocked = function() return label("CRAFT_STATUS_BLOCKED", "Blocked") end,
    disabled = function() return label("CRAFT_STATUS_DISABLED", "Disabled") end,
    done = function() return label("CRAFT_STATUS_DONE", "Done") end,
    -- WHY A BLOCKED ROW IS BLOCKED, in the Status cell itself (crafting-1): a column of
    -- bare "blocked" told the player nothing until they selected each row, and the
    -- banner above said only how many. One short word per refusal the choke (or the
    -- player's own queue) can name, keyed by the wire's word; a word not named here
    -- keeps "blocked", and the pane under a selected row still says the whole sentence.
    -- A table under the status table rather than a local: this file's main chunk is at
    -- Lua's 200-local ceiling.
    why = {
        wrong_character = function()
            return label("CRAFT_STATUS_OTHER_CHARACTER", "Other character")
        end,
        wrong_realm = function() return label("CRAFT_STATUS_OTHER_REALM", "Other realm") end,
        adapter_disabled = function()
            return label("CRAFT_STATUS_SWITCHED_OFF", "Switched off")
        end,
        adapter_unsupported = function()
            return label("CRAFT_STATUS_UNCONFIRMED", "Not confirmed")
        end,
        latched = function() return label("CRAFT_STATUS_REFUSED", "Game refused") end,
        client_refused = function() return label("CRAFT_STATUS_REFUSED", "Game refused") end,
        plan_stale = function() return label("CRAFT_STATUS_STALE", "List out of date") end,
        wrong_generation = function()
            return label("CRAFT_STATUS_STALE", "List out of date")
        end,
        schema_unsupported = function()
            return label("CRAFT_STATUS_UNREADABLE", "Unreadable")
        end,
        validation_failed = function()
            return label("CRAFT_STATUS_UNREADABLE", "Unreadable")
        end,
        in_combat = function() return label("CRAFT_STATUS_IN_COMBAT", "In combat") end,
        not_listed = function() return label("CRAFT_STATUS_NOT_LISTED", "Not listed") end,
    },
    -- The badge tone each row status wears, glyph and hue (owner decision 4: never hue
    -- alone): a row one press can start is `ok`, one held by something the player fixes
    -- in the bags or on the wire is `warn`, one waiting on a window the player opens is
    -- `info` (the shared vocabulary's "waiting"), and one this lane never presses is
    -- `muted`.
    tone = {
        ready = "ok", done = "ok", short = "warn", blocked = "warn",
        ["wrong-profession"] = "info", ["no-window"] = "info",
        elsewhere = "muted", disabled = "muted",
    },
}

--- The word a row's Status cell renders. `short` takes the count of reagents this
--- character is short, because "short" alone tells a player nothing they can act
--- on and the number is already computed for the Have-mats cell.
function BBB:CraftRowStatusText(status, short)
    if status == "short" then
        return BBB.FormatLabel("CRAFT_STATUS_SHORT", "Short %d", tonumber(short) or 0)
    end
    local entry = type(status) == "string" and STATUS_TEXT[status] or nil
    if type(entry) ~= "function" then return nil end
    return entry()
end

--- The short word naming why a blocked row cannot start, for its Status cell: the
--- refusal the choke named (or the queue's own: a recipe the game has not listed, a
--- task for another character), else "blocked".
function BBB:CraftBlockedWord(row)
    local code = type(row) == "table" and (row.why or row.reason) or nil
    local entry = type(code) == "string" and STATUS_TEXT.why[code] or nil
    if entry then return entry() end
    return self:CraftRowStatusText("blocked")
end

--- The badge tone (a theme state) a queue or gather row's Status cell wears.
function BBB:CraftStatusTone(row)
    if type(row) ~= "table" then return "muted" end
    -- A task the bags cover part of reads "ready 2/3", and one press can start it.
    if row.status == "short" and (tonumber(row.covered) or 0) >= 1 then return "ok" end
    return STATUS_TEXT.tone[row.status] or "muted"
end

--- The Status cell of one queue row. The row's own word, except over a row the bags
--- cover only PART of: there it says how many of the crafts still queued they cover
--- ("ready 2/5"), whichever origin the row is. "ready" alone over a queue of five the
--- bags cover two of is the claim the Materials tab beside it contradicts, and "short 3"
--- alone hides that a press would craft two now — the plan lane's press crafts what
--- the bags cover (CraftAdapter.lua's condition 14b), and so does the local lane's.
--- The row's STATUS stays its lane's: a task the bags do not wholly cover is `short`
--- on the plan's own terms, a row of the player's own is `ready` once one craft is.
function BBB:CraftQueueStatusText(row)
    if type(row) ~= "table" then return nil end
    if row.status == "ready" or row.status == "short" then
        local queued = tonumber(row.remaining) or 0
        local covered = tonumber(row.covered) or 0
        if covered >= 1 and covered < queued then
            return BBB.FormatLabel("CRAFT_STATUS_READY_PART", "Ready %d/%d", covered, queued)
        end
    end
    if row.status == "blocked" then return self:CraftBlockedWord(row) end
    return self:CraftRowStatusText(row.status, row.short)
end

--- Whether a press over this queue row could start a craft now: a row whose Status
--- cell says ready, a task the bags cover part of ("ready 2/3") among them. The title
--- row's count, the banner's and the section badge's all read it, so none of them
--- disagrees with the cells.
function BBB:CraftQueueRowStartable(row)
    if type(row) ~= "table" then return false end
    if row.status == "ready" then return true end
    return row.status == "short" and (tonumber(row.covered) or 0) >= 1
end

-- ── The refusal vocabulary ──────────────────────────────────────────────────
--
-- CONSUMED, NEVER RE-DECLARED. The words are the WIRE's — the union of
-- `BBB.WORKFLOW_ACTION_BLOCK_REASONS` (the choke's eleven) and
-- `BBB.WORKFLOW_RULE_BLOCK_REASONS` (the cross-cutting rules') — and one sentence
-- per word already ships in the surface that landed first. A second copy here
-- would be fourteen parallel translations of one word set, which is exactly what
-- 00-program.md section 3.1's vocabulary rule forbids for the enum catalogs.
-- The CRAFT ADAPTER's own sentence is asked first (`CraftRefusalText`): it says the
-- few shared words whose shipped sentence names another lane's fact in a crafter's
-- terms, so the pane and the press beneath it cannot give one word two meanings.
-- Read through feature-detected accessors, so a build without either surface (or a
-- future one that renames it) degrades to the generic sentence rather than to
-- silence: "a reason word" is what section 9.3 requires of the pane, and the
-- generic one is still a reason.
function BBB:CraftBlockedText(code)
    if type(code) ~= "string" or code == "" then return nil end
    if type(self.CraftRefusalText) == "function" then
        local ok, text = pcall(self.CraftRefusalText, self, code)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    if type(self.LogisticsBlockedText) == "function" then
        local ok, text = pcall(self.LogisticsBlockedText, self, code)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet.")
end

-- ── Small guards ────────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return nil end
    local fn = object[method]
    if not callable(fn) then return nil end
    local ok, result = pcall(fn, object, a, b, c, d, e)
    if not ok then return nil end
    return result
end

local function themeRow(token, fallback)
    local theme = UI.Theme
    if type(theme) ~= "table" or not callable(theme.row) then return fallback end
    local ok, value = pcall(theme.row, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

local function widgetsReady()
    return callable(UI.List) and callable(UI.Label) and callable(UI.Frame)
        and callable(UI.RowCache) and callable(UI.Panel) and callable(UI.TabBar)
        and callable(UI.Stack) and callable(UI.TextBlock) and callable(UI.ActionBar)
end

-- ── The ONE read-time plan choke ────────────────────────────────────────────
--
-- Every reader in this file goes through here, so a plan whose window closed
-- while the shell was open answers `no-plan` on the next paint — on the queue,
-- on the badge and on an open confirm pane at once — because there is exactly
-- one place that can decide it. `test_crafting_ui.lua` greps this file for a
-- second `WorkflowPlanState` call site.
local function planSnapshot(self)
    local reader = self.WorkflowPlanState
    if not callable(reader) then return nil end
    local ok, state = pcall(reader, self)
    if not ok or type(state) ~= "table" then return nil end
    if state.status ~= "active" then return nil end
    return state
end

--- The resident plan's sequence, or nil where no plan is readable. Published so
--- the selection store keys against the same reading the queue paints from.
function BBB:CraftPlanSequence()
    local snapshot = planSnapshot(self)
    return snapshot and snapshot.planSequence or nil
end

-- ── Which profession window is open ─────────────────────────────────────────
--
-- CraftSchematics.lua's `BBB:CraftOpenLine()` is the ONE reader, shared with the
-- adapter's condition 5: it names the window through the documented modern profession
-- info and treats the Classic getters' closed-window sentinel as no window at all.
-- Absent every read, the answer is nil — "no profession window is open" — which is
-- the reading every row then inherits. Never a flavor table.
local function professionName(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

-- The second answer is the window's expansion CHILD line where Retail names it apart
-- from the window (`BBB:CraftOpenLineNames`). A plan task names the line its recipe
-- was captured on, which is that child there, so a plan row is on the open window
-- when it names either; the player's own rows key by the first alone.
local function openProfession()
    local read = callable(BBB.CraftOpenLineNames) and BBB.CraftOpenLineNames
        or BBB.CraftOpenLine
    if not callable(read) then return nil end
    local ok, name, child = pcall(read, BBB)
    if not ok then return nil end
    name = professionName(name)
    if name == nil then return nil end
    return name, professionName(child)
end

--- Which profession's window this client currently has open, or nil where no
--- client read answers. Published so the section's banner and the queue's own
--- ordering read one answer rather than two.
function BBB:CraftOpenProfession()
    return (openProfession())
end

-- ── The carried container walk ──────────────────────────────────────────────
--
-- One walk per paint. Both container generations, feature-detected in falling
-- order of currency, and the CARRIED bags only (CraftSchematics.lua's
-- `BBB:CraftCarriedBags`): a craft consumes what is in the player's bags, and the
-- bank is a prerequisite the solver already turned into a `move` task.
local function containerReader()
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.GetContainerNumSlots)
        and callable(ns.GetContainerItemInfo) then
        return {
            slots = function(bag)
                local ok, count = pcall(ns.GetContainerNumSlots, bag)
                return ok and tonumber(count) or 0
            end,
            info = function(bag, slot)
                local ok, info = pcall(ns.GetContainerItemInfo, bag, slot)
                if not ok or type(info) ~= "table" then return nil end
                return info.itemID, tonumber(info.stackCount) or 0, info.hyperlink
            end,
        }
    end
    local slotFn, infoFn = _G.GetContainerNumSlots, _G.GetContainerItemInfo
    if not callable(slotFn) or not callable(infoFn) then return nil end
    return {
        slots = function(bag)
            local ok, count = pcall(slotFn, bag)
            return ok and tonumber(count) or 0
        end,
        info = function(bag, slot)
            local ok, _, count, _, _, _, _, link, _, _, itemID = pcall(infoFn, bag, slot)
            if not ok then return nil end
            if itemID == nil and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            return itemID, tonumber(count) or 0, link
        end,
    }
end

--- What this character carries, as two maps: `byId[itemId]` totals every variant
--- of an id, and `byKey["i:<id>:<variant>"]` holds one variant alone.
---
--- BOTH, because the wire's reagent key means different things in its two forms.
--- A plain `i:2589` names the item however the client suffixed the stack the
--- player is holding, and a suffixed `i:2564:12` names one variant of it — the
--- distinction `CanonicalItemKeySchema` exists for and the one the confirm-time
--- revalidation enforces. A single map would have had to pick one reading.
function BBB:CraftCarried()
    local out = { byId = {}, byKey = {}, readable = false }
    local reader = containerReader()
    if not reader then return out end
    out.readable = true
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    local bags = callable(self.CraftCarriedBags) and self:CraftCarriedBags() or { 0 }
    for _, bag in ipairs(bags) do
        local slots = reader.slots(bag)
        -- A client-answered count that bounds a `for` is shape-checked before use:
        -- `tonumber` hands `1/0` straight back and `for i = 1, inf` never ends.
        if type(slots) == "number" and slots == slots and slots > 0
            and slots < math.huge and slots == math.floor(slots) then
            for slot = 1, slots do
                local id, count, link = reader.info(bag, slot)
                id = tonumber(id)
                if id and count > 0 then
                    out.byId[id] = (out.byId[id] or 0) + count
                    if callable(parser) then
                        local ok, parsedId, variant = pcall(parser, link)
                        if ok and parsedId == id and tonumber(variant)
                            and tonumber(variant) > 0 then
                            local key = ("i:%d:%d"):format(id, variant)
                            out.byKey[key] = (out.byKey[key] or 0) + count
                        end
                    end
                end
            end
        end
    end
    return out
end

--- How many of `itemKey` this character carries, under the two-form rule above.
local function carriedFor(carried, itemKey)
    if type(carried) ~= "table" or type(itemKey) ~= "string" then return 0 end
    if itemKey:match("^i:%d+:%d+$") then return carried.byKey[itemKey] or 0 end
    local id = tonumber(itemKey:match("^i:(%d+)$"))
    if not id then return 0 end
    return carried.byId[id] or 0
end

-- ── The name ladder ─────────────────────────────────────────────────────────
--
-- Session memory, never SavedVariables: a localized item name is the client's own
-- cache restated, and persisting it would spend the account file's constant-table
-- budget on data the client republishes for free on the next hover.
local resolvedNames = {}
local pendingNames = {}
local nameFrame, nameArmed = nil, false
local repaintQueue, scheduleRefresh

local function itemName(itemId)
    -- The namespace's TYPE before its first index: `_G.C_Item and _G.C_Item.X`
    -- short-circuits on nil and false alone, so any other value a co-resident addon
    -- left there raised on the index, ahead of the callable test and the pcall.
    local ns = _G.C_Item
    local reader = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if not callable(reader) then return nil end
    local ok, name = pcall(reader, itemId)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    return name
end

local function disarmNames()
    if not nameArmed or not nameFrame then return end
    if callable(nameFrame.UnregisterEvent) then
        pcall(nameFrame.UnregisterEvent, nameFrame, "GET_ITEM_INFO_RECEIVED")
    end
    nameArmed = false
end

-- ARMED ONLY WHILE A NAME IS PENDING, which is `AHSearch.lua`'s own rule for its
-- info wait and holds here for the same reason: nothing stays registered between
-- the request and the answer, and a session that never opens the section gains no
-- frame at all. The frame is UNNAMED — `CreateFrame` publishes every named frame
-- as a global, and this one has no business being one.
local function armNames(self)
    if nameArmed then return end
    if not nameFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, _event, itemId)
            local id = tonumber(itemId)
            if id == nil or not pendingNames[id] then return end
            local name = itemName(id)
            if name == nil then return end
            resolvedNames[id] = name
            pendingNames[id] = nil
            local any = false
            for _ in pairs(pendingNames) do any = true break end
            if not any then disarmNames() end
            -- ONE repaint for the whole burst: a queue of twenty uncached recipes
            -- used to cost twenty paints in the frames after the window opened.
            scheduleRefresh()
        end)
        nameFrame = frame
    end
    if not callable(nameFrame.RegisterEvent) then return end
    pcall(nameFrame.RegisterEvent, nameFrame, "GET_ITEM_INFO_RECEIVED")
    nameArmed = true
end

--- The client's own name for a result item, requesting the load where the client
--- publishes a way to ask and answering nil while it is still uncached. nil is
--- the caller's cue to render CRAFT_ITEM_PENDING: never blank, never the server
--- string, and never a placeholder that could be mistaken for an item.
local function resultItemName(self, itemId)
    if type(itemId) ~= "number" then return nil end
    local cached = resolvedNames[itemId]
    if cached then return cached end
    local name = itemName(itemId)
    if name then
        resolvedNames[itemId] = name
        pendingNames[itemId] = nil
        return name
    end
    pendingNames[itemId] = true
    -- The namespace's TYPE, as in `itemName` above: the callable test and the pcall
    -- below guard the CALL, and the index is one expression ahead of both.
    local itemNs = _G.C_Item
    local loader = type(itemNs) == "table" and itemNs.RequestLoadItemDataByID or nil
    if callable(loader) then pcall(loader, itemId) end
    armNames(self)
    return nil
end

--- Rung 1 of the ladder: the client's OWN recipe name, where this client answers
--- by id. Only the modern family does; the legacy and Craft families address a
--- recipe by the window's own row index, which this surface does not hold.
local function clientRecipeName(spellId)
    if type(spellId) ~= "number" then return nil end
    local ns = _G.C_TradeSkillUI
    if type(ns) ~= "table" or not callable(ns.GetRecipeInfo) then return nil end
    local ok, info = pcall(ns.GetRecipeInfo, spellId)
    if not ok or type(info) ~= "table" then return nil end
    return professionName(info.name)
end

--- The client's own SPELL name for a recipe addressed by spell id, where the client
--- publishes a by-id spell read: every flavor does, and on the legacy clients — whose
--- recipe reads are addressed by the window's row index — it is the one by-id name a
--- queued recipe has after the window closes. Feature-detected in falling order of
--- currency.
local function clientSpellName(spellId)
    if type(spellId) ~= "number" then return nil end
    local ns = _G.C_Spell
    if type(ns) == "table" and callable(ns.GetSpellName) then
        local ok, name = pcall(ns.GetSpellName, spellId)
        if ok and professionName(name) then return name end
    end
    if type(ns) == "table" and callable(ns.GetSpellInfo) then
        local ok, info = pcall(ns.GetSpellInfo, spellId)
        if ok and type(info) == "table" and professionName(info.name) then return info.name end
    end
    if callable(_G.GetSpellInfo) then
        local ok, name = pcall(_G.GetSpellInfo, spellId)
        if ok and professionName(name) then return name end
    end
    return nil
end

--- The Recipe cell's string for one row, walking the ladder. Never `row.title`
--- and never `row.recipeName`: both are server-authored (section 9.3), and the
--- suite asserts neither appears in a rendered cell. `row.clientName` is the
--- client's OWN name from a profession window this session (a local row carries it).
function BBB:CraftRecipeName(row)
    if type(row) ~= "table" then return nil end
    local named = clientRecipeName(row.spellId)
    if named then return named end
    named = professionName(row.clientName) or clientSpellName(row.spellId)
    if named then return named end
    local resolved = resultItemName(self, row.outputItemId)
    if resolved then return resolved end
    return label("CRAFT_ITEM_PENDING", "loading...")
end

-- ── The money leaves ────────────────────────────────────────────────────────
--
-- A CLOSED list, in the order the pane shows them: a leaf not named here has no
-- row, so a wire field added later cannot render itself into this pane without a
-- decision. `marginCopper` is the wire's only SIGNED leaf, and a loss is the
-- answer a crafter most needs — so its sign is carried out of the reader and
-- rendered as its own field label, because the addon's one money formatter
-- refuses a negative and would otherwise have shown a muted glyph where the most
-- important number belongs.
local MONEY_FIELDS = {
    { key = "unitCostCopper", label = "cost" },
    { key = "unitRevenueCopper", label = "revenue" },
    { key = "ahCutCopper", label = "cut" },
    { key = "marginCopper", label = "margin", signed = true },
}

-- THE OWN ROW'S NOUNS, PER ITEM (crafting-6). A task's pane said "Cost / Revenue /
-- Margin" where the player's own row for the same recipe, in the same pane, says "Cost
-- of one craft / Sells for / Profit per craft". The task's leaves are per output ITEM
-- (spec 05 section 6.4: unitCost = totalReagentCost / resultQtyPerCraft), so they keep
-- that unit and say it — "each" — rather than borrowing the per-craft labels, which
-- would mislabel every recipe that makes more than one. The cut's label is the own
-- row's own ("AH cut · 5%", `BBB:CraftCutRateLabel`).
local FIELD_TEXT = {
    cost = function() return label("CRAFT_FIELD_COST", "Cost each") end,
    revenue = function() return label("CRAFT_FIELD_REVENUE", "Sells for each") end,
    cut = function() return label("CRAFT_FIELD_CUT", "AH cut") end,
    margin = function() return label("CRAFT_FIELD_MARGIN", "Profit each") end,
    loss = function() return label("CRAFT_FIELD_MARGIN_LOSS", "Loss each") end,
}

--- The legend entry a money leaf's `source` index resolves to, or nil.
local function legendEntry(action, leaf)
    if type(leaf) ~= "table" or type(leaf.source) ~= "number" then return nil end
    local srcs = type(action) == "table" and action.srcs or nil
    if type(srcs) ~= "table" then return nil end
    local entry = srcs[leaf.source + 1]
    if type(entry) ~= "table" then return nil end
    if type(entry.name) ~= "string" or entry.name == "" then return nil end
    if type(entry.asOf) ~= "number" then return nil end
    return entry
end

--- One money row for the confirm pane: the copper figure, the sentence naming
--- where it came from and how old that is, and whether the figure is negative.
--- nil where the leaf carries an absence code or its legend entry does not
--- resolve — the pane renders NO figure there, rather than a number with nothing
--- behind it.
function BBB:CraftMoneyLine(action, key)
    if type(action) ~= "table" or type(key) ~= "string" then return nil end
    local leaf = action[key]
    if type(leaf) ~= "table" then return nil end
    if type(leaf.copper) ~= "number" then return nil end
    local entry = legendEntry(action, leaf)
    if entry == nil then return nil end
    -- The source in the player's words and its age in the one shared form, through the
    -- one source-name map (`BBB:SourceAttributionText`): "literal" — the wire's reserved
    -- name for a figure the rule itself spelled out — reads "your price", "dbmarket"
    -- reads "market value", and a custom source the player named passes as typed (the
    -- pane draws it through the sanitized setter).
    local source
    if callable(self.SourceAttributionText) then
        local ok, text = pcall(self.SourceAttributionText, self, entry.name, entry.asOf)
        if ok and type(text) == "string" then source = text end
    end
    if source == nil then return nil end
    return leaf.copper, source, leaf.copper < 0
end

--- The cut row's own LABEL, carrying the rate the cut was derived at.
---
--- `cutRateBps` is a bare integer on the wire (section 5.4's A8) rather than a
--- money leaf, because a percentage has no origin and no age of its own: the cut
--- indexes REVENUE's legend entry and the rate rides beside it. So the rate goes
--- in the row's label and the source chip stays revenue's — rendering the rate as
--- a chip of its own would have invented an `asOf` inside the mechanism whose
--- whole purpose is that no rendered number lies about where it came from.
function BBB:CraftCutLabel(action)
    local base = FIELD_TEXT.cut()
    if type(action) ~= "table" then return base end
    local bps = tonumber(action.cutRateBps)
    if bps == nil then return base end
    return self:CraftCutRateLabel(bps)
end

-- ── The section's frames ────────────────────────────────────────────────────
--
-- Handles are kept on the CONTAINER and on the panes (non-underscore keys), which
-- is what makes the whole tree visible to the derived frame walk every price
-- fence in this program runs: a section that kept its regions only in a closure
-- would be invisible to the fence that is meant to read it.
-- `empty` holds what each tab's empty list says this paint, and `emptyModels` the
-- model each list was built with (the empty-state section below).
local view = { reveal = {}, empty = {}, emptyModels = {},
    -- Each tab's empty title, and the press an empty queue (or Materials list) offers.
    emptyTitle = {
        queue = function() return label("CRAFT_QUEUE_EMPTY_TITLE", "Your queue is empty") end,
        recipes = function() return label("CRAFT_BOM_EMPTY_TITLE", "No recipes yet") end,
        materials = function()
            return label("CRAFT_NEEDS_EMPTY_TITLE", "No materials yet")
        end,
        gather = function() return label("CRAFT_GATHER_EMPTY_TITLE", "Nothing to gather") end,
    },
    showRecipes = {
        captionResolver = function() return label("CRAFT_SHOW_RECIPES", "Show recipes") end,
        onClick = function() BBB:SelectCraftingTab("recipes") end,
    },
}

-- The Recipes tab's profession chooser (its functions are with the layout, below).
local chooser = { line = nil, lines = {}, shown = false, WIDTH = 150, ALL = "*" }

-- Whether the section is on screen. The shell deactivates a section only when
-- another is selected, so the two paths that repaint it without a click — a settled
-- bag change, and the end of a paged window read — ask this first: a closed window
-- has no counter to keep current.
local function sectionVisible()
    local container = view.container
    if type(container) ~= "table" or not callable(container.IsVisible) then return false end
    local ok, visible = pcall(container.IsVisible, container)
    return ok and visible == true
end

--- Re-read the section's nav badge while the window is on screen. The badge reads the
--- plan, the carried bags and the profession window rather than this section's
--- frames, so it moves while the player looks at another section — and a section
--- never opened has no repaint to carry it. The shell re-reads every badge as it
--- opens. A method rather than a local: this file's main chunk is at Lua's
--- 200-local ceiling.
function BBB:AnnounceCraftingBadge()
    if not callable(UI.RefreshSectionBadge) or not callable(UI.WindowFrame) then return end
    local ok, win = pcall(UI.WindowFrame)
    if not ok or type(win) ~= "table" or not callable(win.IsVisible) then return end
    local okShown, shown = pcall(win.IsVisible, win)
    if okShown and shown == true then pcall(UI.RefreshSectionBadge, SECTION_ID) end
end

--- The "next" mark over a row's status word: the row Craft next acts on while nothing
--- is selected ("next · ready 2/5").
function BBB:CraftNextStatusText(word)
    return BBB.FormatLabel("CRAFT_STATUS_NEXT", "Next · %s", word)
end

--- The width a Status cell needs for its mark and the widest of `words`, or nil where
--- nothing can be measured (no word, or the section's probe is not built yet). The
--- words are the ones THIS fill wrote, so a column takes what the rows on screen need
--- and nothing for a word no row says: at the window's opening size the queue's recipe
--- column stands four units over its floor, and a column sized for the widest word it
--- could ever say ("rechazada por el juego") cost the Spanish client its Profit column
--- at the default text scale.
---
--- MEASURED IN THE BADGE'S OWN FACE, on a hidden probe: UI.Badge draws its word one
--- type step under the body, after a mark in a slot of its own. The list's own
--- measure for a badge column (`sample`) reads the word in the body face, which is
--- fifteen units too many at a 1.4x text scale — the units that cut "Flask of
--- Alchemical Chaos" in the recipe column beside it.
function BBB:CraftBadgeWidth(words)
    local probe = view.badgeProbe
    if type(words) ~= "table" or probe == nil or not callable(UI.TextWidth) then return nil end
    local most = 0
    for index = 1, #words do
        local text = words[index]
        if type(text) == "string" and text ~= "" then
            probe:SetUntrusted(text)
            local width = UI.TextWidth(probe, 0)
            if width > most then most = width end
        end
    end
    probe:Clear()
    if most <= 0 then return nil end
    -- The mark's slot and the gap after it (UI.Badge's own two), then the word, to
    -- the next whole unit. No slack on top: the badge does not bound its word, so
    -- nothing here can cut a glyph, and two spare units are two the recipe's name
    -- beside it has to give up ("Flask of Alchemical Chaos" missed by 0.9).
    local gap, theme = 2, UI.Theme
    if type(theme) == "table" and callable(theme.space) then
        local ok, step = pcall(theme.space, "xs")
        if ok and type(step) == "number" then gap = step end
    end
    return math.ceil((tonumber(UI.BADGE_GLYPH_SLOT) or 12) + gap + most)
end

-- The columns the queue carries. Header ids come from the widget catalog's shared
-- vocabulary (`UI.ColumnLabel`) where one exists: one Status column reads "Status" in
-- every section, in every language. The ones this file names itself are Age, Queued
-- and Profit.
--
-- A TABLE (spec 2026-09-22 section 2.2): the recipe takes whatever width the others
-- leave, and everything after it is right-aligned. The two counters are numbers; the
-- Status word follows them right-aligned too, because a list only leaves four pixels
-- between columns and a right-aligned "3/3" beside a left-aligned "ready" read as the
-- one phrase "3/3 ready". The Status cell carries a WORD in every state: a refused
-- row's sentence is the detail pane's to say, and in a 110-px cell it was cut to
-- "this client is not ve…". Each fixed width holds its caption plus the sort arrow's
-- inset at a translation 1.4x as wide ("Have mats" needs 91 there), and its longest
-- word ("wrong profession", 127).
--
-- PROFIT is one craft's market profit for the player's own rows (CraftQueue.lua's
-- arithmetic), beside the source and age of the oldest figure it was computed from,
-- and blank on a plan task's row, whose own attributed margin is the pane's to show
-- beside its legend — the two are never mixed. FROM names the row's origin, next to
-- the name it qualifies, so no right-aligned figure sits directly before a word.
--
-- A FIGURE NEVER STANDS WITHOUT ITS SOURCE AND AGE (owner 2026-09-25): the Age column
-- shares the Profit column's priority and sits BEFORE it, so when the width runs out
-- the list gives up the profit first and the age with it — never the age alone. It is
-- drawn in text.mid on every tab (crafting-10): the same phrase repeated down a column
-- at the recipe's weight read before the figures it qualifies. It
-- sits with the words, after the recipe and its origin, as the Recipes tab's does:
-- between the right-aligned counters it read as one phrase ("1/1 delivered"). Narrow,
-- the list gives up the origin first (a task-list row is the one with no profit, and
-- its pane says whose it is), then the profit and its age together, then the counters.
--
-- QUEUED, NOT MAKE. The Recipes tab's "Make" is how many the bags make; this column
-- is how many crafts are still queued, and one header meaning two things on two tabs
-- read "Make 5 · 3/3 · ready" over a queue the bags covered two of. How many of the
-- queued crafts the bags cover is the Status cell's ("ready 2/5"), and "Have mats"
-- counts the materials held for every queued craft. It keeps the 56 "Make" had, so
-- the recipe keeps its width at the shell's default size, and every shipped
-- translation of its caption is a word that fits there with the sort arrow.
local COLUMNS = {
    { key = "recipe", titleId = "RECIPE", flex = true, min = 140, cell = "text",
        sortable = true },
    { key = "origin", titleId = "FROM", width = 76, cell = "text", priority = 6 },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age", width = 116,
        cell = "text", priority = 4, color = "text.mid" },
    { key = "make", titleKey = "CRAFT_COL_QUEUED", titleFallback = "Queued", width = 56,
        cell = "num", justify = "RIGHT", priority = 3 },
    { key = "mats", titleId = "HAVE_MATS", width = 92, cell = "text", justify = "RIGHT",
        priority = 2 },
    { key = "profit", titleKey = "CRAFT_COL_PROFIT", titleFallback = "Profit",
        cell = "money", priority = 4 },
    -- A BADGE (crafting-1): the glyph and its hue say ready, held or waiting at a glance
    -- and the word says which (a blocked row names why), the shape every other task
    -- list's Status column has. Led, so its left-aligned caption does not run on from
    -- the right-aligned "Have mats" before it. 122 IS ITS FLOOR, not its width: the
    -- lead and the badge then take the 130 the word took, so a column of short words
    -- costs the Profit column nothing at the window's opening size, and a fill whose
    -- widest word needs more gets a wider column (`BBB:CraftListColumns`). At 122
    -- flat, "nächstes · bereit 2/5" ran past the list's edge at a 1.4x text scale and
    -- lost its last digit.
    { key = "status", titleId = "STATUS", width = 122, cell = "badge", lead = true },
}

-- The column headers this file names itself, spelled at a resolver so the locale
-- scanner sees each key beside its fallback (the column's `titleKey` is an opts field
-- it cannot read).
local COLUMN_TEXT = {
    profit = function() return label("CRAFT_COL_PROFIT", "Profit") end,
    cost = function() return label("CRAFT_COL_COST", "Cost") end,
    age = function() return label("CRAFT_COL_AGE", "Age") end,
    queued = function() return label("CRAFT_COL_QUEUED", "Queued") end,
    profession = function() return label("CRAFT_COL_PROFESSION", "Profession") end,
    bags = function() return label("CRAFT_COL_BAGS", "Bags") end,
    bank = function() return label("CRAFT_COL_BANK", "Bank") end,
    alts = function() return label("CRAFT_COL_ALTS", "Alts") end,
    short = function() return label("CRAFT_COL_SHORT", "Short") end,
    unit = function() return label("CRAFT_COL_UNIT", "Each") end,
    shortCost = function() return label("CRAFT_COL_SHORT_COST", "To buy") end,
}

--- A column header this section names itself, or nil. Published for the suite, which
--- reads each one the way the list resolves it.
function BBB:CraftColumnText(id)
    local entry = type(id) == "string" and COLUMN_TEXT[id] or nil
    return entry and entry() or nil
end

-- The figure columns of the queue: what a paint that drew no figure leaves out.
COLUMNS.figureKeys = { age = true, profit = true }

-- ── The columns one paint shows ─────────────────────────────────────────────
--
-- A declared column set fitted what a paint drew in three ways, all decided here,
-- once per paint (a list only re-lays when the set it is handed changes):
--
--   * A PAINT THAT DREW NO FIGURE LEAVES ITS FIGURE COLUMNS OUT (the set's
--     `figureKeys`). The Age and Profit columns sat empty — 212 units of the queue —
--     while a Classic enchant's name was cut in the Recipe column beside them, and on
--     plain Classic Era, which has no price pool, they were empty on every row for
--     good (CRAFT-13).
--   * THE AGE COLUMN IS AS WIDE AS THE WIDEST AGE THE PAINT WROTE, never under its
--     declared width. The declared width holds the English ages; a translated one
--     ("отскан. 20 мин назад", "scansionato 20 min fa") needs more, and an hour-old
--     one more again (LOCALE-18). Each distinct age is measured once, on one hidden
--     probe in the list cells' own face. A set may name other columns sized the same
--     way (`fitKeys`, the age alone by default), up to twice their declared width,
--     and others only on a paint that drew no figure (`fitBareKeys`): the Recipes
--     list's shortfall sentence, which the room an empty figure column gave back put
--     on screen, where its 150 cut "short 3 × Mycobloom, 1 × Crystal Vial". Beside
--     the figures that room is theirs, and a wider sentence is the column the list
--     drops first, so it went off screen where its 150 had stood (RV-CRAFT-03).
--   * A BADGE COLUMN IS AS WIDE AS ITS WIDEST WORD NEEDS, never under its declared
--     width and never over twice it: `badge` is what the fill measured for the Status
--     words it wrote (`BBB:CraftBadgeWidth`), or nil.
--   * THE NAME BEFORE THE SENTENCE (production-8). What a widened age or sentence
--     column took past its declared width is the first room the flex column (the
--     recipe or item name) gets back: where the widening covers it, the flex column's
--     floor rises to the widest name the paint wrote, and the widened column may
--     shrink by the same amount (its `minWidth`), which UI.List does before it cuts a
--     name or drops a column. "Enchant Ring - Devotion of Mastery" was cut by three
--     units beside a Because column 54 over its declared width. Where every name
--     already fits, the list lays exactly what it laid before; the widening gives back
--     no more than it took, so no column drops for it that did not drop before.
--
-- `cache` is the provider's row cache, `count` its row count. Answers the set to hand
-- the list: the declared one itself where nothing changes. A text scale that changes
-- under an open section repaints it (`view.themeListener`), so the fitted widths
-- follow the new face.
function BBB:CraftListColumns(columns, figures, cache, count, badge)
    local drop = type(columns.figureKeys) == "table" and columns.figureKeys or {}
    local fit = type(columns.fitKeys) == "table" and columns.fitKeys or { age = true }
    local fitBare = not figures and type(columns.fitBareKeys) == "table"
        and columns.fitBareKeys or {}
    local probe = view.ageProbe
    -- The widest string this paint wrote in one column, measured once per distinct
    -- string; 0 where nothing can measure. With `enough`, it stops at the first string
    -- that wide: past it the answer changes nothing.
    local function widest(key, enough)
        if probe == nil or not callable(UI.TextWidth) or cache == nil then return 0 end
        local most, measured = 0, {}
        for index = 1, tonumber(count) or 0 do
            local text = cache:Get(index, key)
            if type(text) == "string" and not measured[text] then
                measured[text] = true
                probe:SetUntrusted(text)
                local width = UI.TextWidth(probe, 0)
                if width > most then most = width end
                if enough ~= nil and most >= enough then break end
            end
        end
        probe:Clear()
        return most
    end
    -- What the age and sentence columns took past their declared widths: each one's
    -- place in `out` and its extra (see THE NAME BEFORE THE SENTENCE above).
    local widened, extra = {}, 0
    local out, changed = {}, false
    for index = 1, #columns do
        local column = columns[index]
        if not figures and drop[column.key] then
            changed = true
        else
            local declared = tonumber(column.width) or 0
            if column.cell == "badge" and declared > 0 then
                local need = tonumber(badge) or 0
                if need > 2 * declared then need = 2 * declared end
                if need > declared then
                    local wider = {}
                    for key, value in pairs(column) do wider[key] = value end
                    wider.width = need
                    column = wider
                    changed = true
                end
            elseif (fit[column.key] or fitBare[column.key]) and declared > 0 then
                -- A few units over the measured string, so a rounding step in the
                -- client's own measure never cuts the last glyph; never more than twice
                -- the declared width, past which the cell cuts its sentence as it did.
                local need = math.ceil(widest(column.key)) + 4
                if need > 2 * declared then need = 2 * declared end
                if need > declared + 4 then
                    local wider = {}
                    for key, value in pairs(column) do wider[key] = value end
                    wider.width = need
                    column = wider
                    changed = true
                    widened[#widened + 1] = { at = #out + 1, extra = need - declared }
                    extra = extra + need - declared
                end
            end
            out[#out + 1] = column
        end
    end
    if not changed then return columns end
    -- The name before the sentence: where what the widening took covers the whole
    -- rise, the flex column's floor rises to its widest name and the widened columns
    -- may give that much back (the rightmost first), so UI.List takes the room from
    -- them before it cuts the name. The list lays the name its floor plus whatever
    -- spare the row has, so the widening gives back only what that spare leaves short.
    -- A rise the widening cannot cover is not made: on a row with little spare it
    -- would drop a column, and on a 1.4x client it traded one cut name for an age cut
    -- on every row. One unit over the measure, not the sentence's four: the two share
    -- what the row has, and both fitted where four did not.
    local flexAt = nil
    for index = 1, #out do
        if out[index].flex and flexAt == nil then flexAt = index end
    end
    if flexAt ~= nil and extra > 0 then
        local flex = out[flexAt]
        local floor = tonumber(flex.minWidth) or tonumber(flex.min) or 0
        local raise = math.ceil(widest(flex.key, floor + extra)) + 1 - floor
        if raise > extra then raise = 0 end
        if raise > 0 then
            local named = {}
            for key, value in pairs(flex) do named[key] = value end
            named.minWidth = floor + raise
            out[flexAt] = named
            for index = #widened, 1, -1 do
                local entry = widened[index]
                local give = math.min(entry.extra, raise)
                out[entry.at].minWidth = out[entry.at].width - give
                raise = raise - give
            end
        end
    end
    return out
end

-- The origin word a queue row carries: the player's own, or the task list's.
local ORIGIN_TEXT = {
    ["local"] = function() return label("CRAFT_ORIGIN_LOCAL", "Yours") end,
    plan = function() return label("CRAFT_ORIGIN_PLAN", "Task list") end,
}

--- The word a queue row's From cell renders.
function BBB:CraftOriginText(origin)
    local entry = type(origin) == "string" and ORIGIN_TEXT[origin] or nil
    return entry and entry() or nil
end

-- Bind one money cell: a figure, the muted mark where this paint prices things and
-- not this row (`false`), or nothing at all where the paint shows no figure (nil).
-- Latched by the widget itself, so a scroll that rebinds the same value formats
-- nothing. SIGNED where the widget can say so: a recipe that sells under its cost has
-- a negative profit, which the one money formatter refuses — it fell to the muted
-- mark and a losing recipe read exactly like one with no price.
local function bindMoney(cell, value)
    if type(value) == "number" then
        if callable(cell.SetSignedCopper) then
            cell:SetSignedCopper(value)
        else
            cell:SetCopper(value)
        end
    elseif value == false then
        cell:SetCopper(nil)
    else
        cell:SetUntrusted(nil)
    end
end

-- ── Reading the plan ────────────────────────────────────────────────────────

--- Whether the `craft` family's switches are all on: this file's own master and
--- the family's registry vote.
local function familyEnabled(self)
    if BBB.CRAFTING_ENABLED ~= true then return false end
    if not callable(self.ActionFamilyEnabled) then return false end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, QUEUE_FAMILY)
    return ok and enabled == true
end

--- Whether the family's evidence verdict clears this client. Consumed from
--- `BBB.ACTION_EVIDENCE` through the registry accessor rather than re-declared,
--- and the two clearing words are the registry's own (`available` on a client
--- somebody has confirmed, `harness_only` where ruling B.6 keeps a family armed on
--- harness evidence rather than switching it off for a checklist nobody can run;
--- no shipped flavor produces that word since Wrath's manifest was retired on
--- 2026-09-24, owner: China only, not supported). Anything else, and an accessor
--- this build does not publish, reads as UNVERIFIED, which is the fail-closed
--- direction.
local function familyVerified(self)
    if not callable(self.ActionEvidence) then return false end
    local ok, verdict = pcall(self.ActionEvidence, self, QUEUE_FAMILY)
    if not ok then return false end
    return verdict == "available" or verdict == "harness_only"
end

--- One row record for the queue. Identity, quantity and state, with NO money key
--- at all: tier (i) of the fence above is a property of this table's SHAPE, so a
--- queued row cannot render a figure it was never handed.
local function rowRecord(self, task, carried, open, openChild)
    local action, reason = nil, nil
    if callable(self.WorkflowActionTask) then
        local ok, a, r = pcall(self.WorkflowActionTask, self, task.taskUid)
        if ok then action, reason = a, r end
    end
    -- A task the choke refused is still a recipe, a quantity and a list of materials:
    -- with no profession window open, or the family latched, every task row read
    -- "loading... · 0/0 · blocked" and its materials left the Materials tab. Those come
    -- from the plan's own validated block through `WorkflowTaskIdentity` — no money,
    -- nothing armed — so the row stays refused (`blocked`) and names what it is.
    local source = action
    if source == nil and callable(self.WorkflowTaskIdentity) then
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, task.taskUid)
        if ok and type(identity) == "table" then source = identity end
    end
    local row = {
        taskUid = task.taskUid,
        revision = task.revision,
        kind = task.kind,
        displayOrder = tonumber(task.displayOrder) or 0,
        reason = reason,
        blocked = action == nil,
        need = 0,
        met = 0,
        short = 0,
    }
    if source ~= nil then
        row.qty = tonumber(source.qty)
        -- What the task already has, counted by the adapter that books it — the rule
        -- its condition 14 subtracts. A task with nothing left is DONE, and the paint
        -- offers no press over it rather than one that could only refuse.
        local made = 0
        if row.qty ~= nil and callable(self.CraftTaskProgress) then
            local ok, counted = pcall(self.CraftTaskProgress, self, task)
            made = ok and (tonumber(counted) or 0) or 0
            row.done = made >= row.qty
        end
        row.remaining = row.qty and math.max(0, row.qty - made) or nil
        row.outputItemId = tonumber(tostring(source.outputItemKey or "")
            :match("^i:(%d+)"))
        row.outputQtyPerCraft = tonumber(source.outputQtyPerCraft)
        local recipe = type(source.recipe) == "table" and source.recipe or nil
        if recipe then
            row.spellId = tonumber(recipe.spellId)
            row.profession = recipe.profession
        end
        row.coverageIncomplete = source.coverageIncomplete == true
        -- The have/need walk. One entry per reagent, counted against the carried
        -- pool, and the totals the Status and Have-mats cells both read — for the
        -- crafts the task still WANTS, which is what the Materials tab sums: a task
        -- the game has counted two casts of is no longer short of their materials.
        local reagents = type(source.reagents) == "table" and source.reagents or {}
        row.reagents = {}
        local makes = nil
        for i = 1, #reagents do
            local entry = reagents[i]
            if type(entry) == "table" and type(entry.k) == "string" then
                local perCraft = tonumber(entry.q) or 0
                local want = perCraft * (row.remaining or row.qty or 1)
                local have = carriedFor(carried, entry.k)
                row.reagents[#row.reagents + 1] = {
                    itemKey = entry.k,
                    itemId = tonumber(entry.k:match("^i:(%d+)")),
                    need = want,
                    perCraft = perCraft,
                    have = have,
                    optional = entry.o == true,
                }
                if not (entry.o == true) then
                    row.need = row.need + 1
                    if have >= want then
                        row.met = row.met + 1
                    else
                        row.short = row.short + 1
                    end
                    if perCraft > 0 then
                        local possible = math.floor(have / perCraft)
                        if makes == nil or possible < makes then makes = possible end
                    end
                end
            end
        end
        -- The batch ONE press may ask for: what the task still wants, bounded by what
        -- the bags cover. The adapter clamps it to the flavor's cast ceiling, so this
        -- only ever matters where that ceiling is raised (WoW Forever's whole batch).
        local left = row.remaining or 1
        if makes ~= nil and makes < left then left = makes end
        row.casts = left >= 1 and left or 1
        -- How many of the crafts still wanted the bags cover: the "2" of "ready 2/3".
        row.covered = left > 0 and left or 0
        row.recipeKey = (row.spellId and ("s:%d"):format(row.spellId))
            or (row.outputItemId and ("i:%d"):format(row.outputItemId)) or nil
    end
    -- WAITING ON THIS CLIENT rather than refused: the choke's `house_closed` (no
    -- profession window), or the session's craft latch (`adapter_unsupported` while
    -- `CraftLatched`), over a task that is THIS character's — its materials are still
    -- wanted. Both gates answer before the scope gate does, so the scope is asked here
    -- through the choke's own predicate: a task for another character is not one whose
    -- materials this character's Materials tab should sum.
    local waitingOn = reason == "house_closed"
    if not waitingOn and reason == "adapter_unsupported" and callable(self.CraftLatched) then
        local ok, latched = pcall(self.CraftLatched, self)
        waitingOn = ok and latched == true
        -- The Status word names the latch rather than "not confirmed": the game itself
        -- refused a craft call this session.
        if waitingOn then row.why = "latched" end
    end
    if row.blocked and source ~= nil and waitingOn then
        local mine = false
        if callable(self.MatchesWorkflowScope) then
            local ok, matches = pcall(self.MatchesWorkflowScope, self, task.scopeKind,
                task.scopeValue, task.scopeGameVersion)
            mine = ok and matches == true
        end
        if mine and task.assignedCharacter ~= nil then
            local ok, name = pcall(self.GetPlayerName, self)
            mine = ok and name == task.assignedCharacter
        end
        row.waiting = mine
        -- The choke answered with its window gate before its scope gate, so the word it
        -- named ("open the profession window") is not why this row waits: it is another
        -- character's (or realm's) task, and the Status cell says that.
        if not mine then row.why = "wrong_character" end
    end
    row.origin = "plan"
    -- The row's own status word, decided here so the cell, the sort and the
    -- badge cannot disagree about it.
    if row.blocked and not row.waiting then
        row.status = "blocked"
    elseif row.done then
        row.status = "done"
    elseif open == nil then
        row.status = "no-window"
    elseif type(row.profession) == "string" and row.profession ~= open
        and row.profession ~= openChild then
        row.status = "wrong-profession"
    elseif row.waiting then
        -- The right window is open and the choke still refuses (the latch, or a
        -- window it cannot see): a refusal, said as one.
        row.status = "blocked"
    elseif row.short > 0 then
        row.status = "short"
    else
        row.status = "ready"
    end
    -- A recipe with a quality or optional slot: every press would stop at the
    -- adapter's condition 8, so the row stands down as the player's own does.
    if (row.status == "ready" or row.status == "short") and self:CraftRowSlotted(row) then
        row.slotted = true
        row.status = "elsewhere"
    end
    -- An enchant, cast on gear the player picks after the call: every press would stop
    -- at the adapter's condition 7, so the row stands down as the player's own row for
    -- the same recipe does — made in the game's own window, out of the ready counts.
    if (row.status == "ready" or row.status == "short") and self:CraftRowTargetBound(row) then
        row.produces = "target"
        row.status = "elsewhere"
    end
    row.key = row.taskUid
    return row
end

-- The queue's rows, in display order, plus the count this build could not read.
--
-- UNKNOWN KINDS ARE SKIPPED PER ROW: a task of another kind is passed over and
-- the walk continues. A task whose `action` the choke refuses still becomes a
-- row — carrying its refusal word — because a refusal never hides the task.
--
-- `carried` is the paint's own container walk, handed in so the queue and the
-- Gather tab read ONE bag: two walks in one paint are two answers a bag change
-- between them could separate. Absent, this walks for itself, which is what a
-- caller outside the paint (the section badge) gets, and it is a
-- `BBB:CraftCarried()` reading wherever one is handed in.
function BBB:CraftQueueRows(carried)
    if planSnapshot(self) == nil then return nil, 0 end
    if not callable(self.WorkflowTasks) then return nil, 0 end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil, 0 end

    if type(carried) ~= "table" then carried = self:CraftCarried() end
    local open, openChild = openProfession()
    local rows, skipped = {}, 0
    for index = 1, #tasks do
        local task = tasks[index]
        if type(task) ~= "table" or type(task.taskUid) ~= "string" then
            skipped = skipped + 1
        elseif task.kind ~= QUEUE_KIND then
            skipped = skipped + 1
        else
            rows[#rows + 1] = rowRecord(self, task, carried, open, openChild)
        end
    end

    -- The grouping, expressed as the order: the open profession first, then the
    -- remaining professions by name, then the plan's own topological
    -- `displayOrder` inside each. `table.sort` is not stable, so the taskUid is
    -- the final tie-break and the order is total.
    local function onOpen(name)
        return open ~= nil and name ~= nil and (name == open or name == openChild)
    end
    table.sort(rows, function(a, b)
        local aOpen = onOpen(a.profession) and 0 or 1
        local bOpen = onOpen(b.profession) and 0 or 1
        if aOpen ~= bOpen then return aOpen < bOpen end
        local aName = a.profession or ""
        local bName = b.profession or ""
        if aName ~= bName then return aName < bName end
        if a.displayOrder ~= b.displayOrder then
            return a.displayOrder < b.displayOrder
        end
        return a.taskUid < b.taskUid
    end)
    return rows, skipped
end

--- The queue's state, plus the two numbers its sentence needs.
function BBB:CraftQueueState(rows)
    if planSnapshot(self) == nil then return "no-plan" end
    if not familyEnabled(self) then return "adapter-off" end
    rows = rows or self:CraftQueueRows()
    local total = rows and #rows or 0
    if total == 0 then return "no-tasks", nil, 0 end
    -- A queue whose whole problem is a shut window names the WINDOW, not the
    -- report: "open a profession window" is a fix and "not confirmed on this game
    -- version" is not, and a player who sees the second first will not find the
    -- first. Spec 07's own section ordering makes the same call for `frame-not-open`.
    if openProfession() == nil then return "window-closed", nil, total end
    if not familyVerified(self) then return "not-verified", nil, total end
    -- The one reason every blocked task shares, if they share one: the banner then
    -- says it, so a list of "other character" rows is not explained only by a count.
    -- Compared against the FIRST blocked row's word, a missing one included: a row
    -- with no word followed by rows that share one is a mixed list in either order.
    local blocked, first, seen, mixed = 0, nil, false, false
    for i = 1, total do
        if rows[i].blocked then
            blocked = blocked + 1
            local word = rows[i].why or rows[i].reason
            if not seen then
                first, seen = word, true
            elseif first ~= word then
                mixed = true
            end
        end
    end
    if blocked > 0 then return "blocked", blocked, total, (not mixed) and first or nil end
    return "ready", nil, total
end

--- The sentence a state renders into the section's banner. `why` is the refusal every
--- blocked task shares (`CraftQueueState`'s fourth answer), or nil.
function BBB:CraftStateText(state, detail, total, why)
    if state == "no-plan" then
        return label("CRAFT_STATE_NO_PLAN",
            "No task list is loaded. Reload once the desktop app has fetched one.")
    elseif state == "no-tasks" then
        return label("CRAFT_STATE_NO_TASKS", "Your task list has no crafts.")
    elseif state == "adapter-off" then
        return label("CRAFT_STATE_ADAPTER_OFF",
            "Crafting is switched off in the addon.")
    elseif state == "not-verified" then
        return label("CRAFT_STATE_NOT_VERIFIED",
            "Crafting is not confirmed on this version of WoW yet.")
    elseif state == "window-closed" then
        return label("CRAFT_STATE_WINDOW_CLOSED",
            "Open a profession window to craft from this list.")
    elseif state == "blocked" then
        -- The latch's own sentence is the adapter's for `adapter_unsupported`.
        local reason = type(why) == "string"
            and self:CraftBlockedText(why == "latched" and "adapter_unsupported" or why)
            or nil
        if reason ~= nil then
            return BBB.FormatLabel("CRAFT_STATE_BLOCKED_BECAUSE",
                "%d of %d cannot start yet: %s", tonumber(detail) or 0,
                tonumber(total) or 0, reason)
        end
        return BBB.FormatLabel("CRAFT_STATE_BLOCKED", "%d of %d cannot start yet.",
            tonumber(detail) or 0, tonumber(total) or 0)
    elseif state == "ready" then
        local open = openProfession()
        if open ~= nil then
            return BBB.FormatLabel("CRAFT_STATE_READY", "%s is open.", open)
        end
    end
    return nil
end

--- The queue's counts, on the title row's right end (the old footer's line and
--- key): counts, never money.
function BBB:CraftFooterText(total, ready)
    return BBB.FormatLabel("CRAFT_FOOTER", "%d queued · %d ready",
        tonumber(total) or 0, tonumber(ready) or 0)
end

-- ── The selection store ─────────────────────────────────────────────────────
--
-- Session-local and keyed by the plan sequence it was made against, so a plan
-- replacement sweeps it BY CONSTRUCTION rather than by a sweep somebody has to
-- remember to run.
local selection = { sequence = nil, key = nil }

function BBB:CraftSelected(sequence)
    if sequence ~= nil and selection.sequence ~= sequence then return nil end
    return selection.key
end

function BBB:SetCraftSelected(key, sequence)
    selection.sequence = sequence
    selection.key = key
    return true
end

-- ── Receipts ────────────────────────────────────────────────────────────────
--
-- `task_shown` is this surface's own obligation (00-program.md section 2.2: the
-- event is emitted by each surface story), deduped per (taskUid, revision) per
-- plan so a re-paint of a queue the player is scrolling does not mint a receipt
-- per frame.
--
-- The FAMILY-WIDE facts — `adapter_disabled` and `adapter_unsupported` — carry
-- `family`, so the receipts collector's own dedupe folds them to one row per
-- generation (ES-WIRE-23 D-2). A per-TASK refusal deliberately omits it.
local shownReceipts = { sequence = nil, seen = {} }

local function emitReceipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

local function recordShown(self, snapshot, rows)
    if type(snapshot) ~= "table" or type(rows) ~= "table" then return 0 end
    if shownReceipts.sequence ~= snapshot.planSequence then
        shownReceipts.sequence = snapshot.planSequence
        shownReceipts.seen = {}
    end
    local emitted = 0
    for i = 1, #rows do
        local row = rows[i]
        local mark = row.taskUid .. "/" .. tostring(row.revision)
        if not shownReceipts.seen[mark] then
            shownReceipts.seen[mark] = true
            if emitReceipt(self, "task_shown", {
                planSequence = snapshot.planSequence,
                deviceRef = snapshot.deviceRef,
                taskUid = row.taskUid,
                taskRevision = row.revision,
            }) then
                emitted = emitted + 1
            end
        end
    end
    return emitted
end

local function recordFamilyBlock(self, snapshot, reason, rows)
    if type(snapshot) ~= "table" then return false end
    if type(rows) ~= "table" or #rows == 0 then return false end
    return emitReceipt(self, "task_blocked", {
        planSequence = snapshot.planSequence,
        deviceRef = snapshot.deviceRef,
        taskUid = rows[1].taskUid,
        taskRevision = rows[1].revision,
        reasonCode = reason,
        family = QUEUE_FAMILY,
    })
end

-- ── The provider ────────────────────────────────────────────────────────────
--
-- It OWNS the rows, memoizes every display string into the row cache when the
-- rows change, and its `bind` only reads and writes — never formats, concatenates
-- or constructs. That is what makes a scroll tick cost nothing, which is the
-- property `test_crafting_ui.lua` measures over a sixty-row queue.
--
-- ROWS ARE ADDRESSED BY ORDINAL, which is the row cache's own contract rather
-- than a preference: `UI.RowCache:Set` takes `tonumber(index)`, so a 26-character
-- ULID would memoize nothing and every cell would bind nil.
local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- The count columns, sorted by the NUMBER each shows rather than by its memoized
-- string: as text "10" sorts before "9", so a header click on Make or Queued ranked a
-- ten under a nine. A row with no count (a recipe whose materials could not be read,
-- a refused task) sorts last whichever way, as a money cell with no figure does.
-- "Have mats" sorts by the share of the materials held.
local COUNT_SORT = { counts = {
    make = function(row)
        if row.origin == "local" then return tonumber(row.remaining) end
        return tonumber(row.qty)
    end,
    makes = function(row) return tonumber(row.makes) end,
    mats = function(row)
        local need = tonumber(row.need) or 0
        if need <= 0 then return nil end
        return (tonumber(row.met) or 0) / need
    end,
} }

--- Sort `index` (ordinals into `rows`) by the count column `key` shows. Answers nil for
--- a column that is not a count, so the caller sorts it its own way.
function COUNT_SORT.sort(index, rows, key, ascending)
    local value = COUNT_SORT.counts[key]
    if value == nil then return nil end
    table.sort(index, function(a, b)
        local av, bv = value(rows[a]), value(rows[b])
        if av == bv then return a < b end
        if av == nil then return false end
        if bv == nil then return true end
        if ascending then return av < bv end
        return av > bv
    end)
    return true
end

-- The two lookups every provider in this file answers, installed once per provider.
-- Neither is on the bind path: both run on a paint or a selection, never per row.
--
--   OrdinalFor(key)  the ordinal a row's own key holds in this fill, or nil. The list
--                    addresses rows by ordinal, and a selection made by KEY — the
--                    Tasks section's jump, a slash arm, this section's own store —
--                    is mirrored into the list through it (spec section 2.2).
--   indexOfId(id)    the position an ordinal is SHOWN at after the list's own sort
--                    and search, or nil where the search hides it: the answer
--                    `UI.List:ScrollToId` asks a provider for before it walks one.
local function installLookups(provider)
    function provider:OrdinalFor(key)
        if key == nil then return nil end
        for i = 1, #self.rows do
            if self.rows[i].key == key then return i end
        end
        return nil
    end

    function provider:indexOfId(id)
        if id == nil then return nil end
        for i = 1, #self.index do
            if self.index[i] == id then return i end
        end
        return nil
    end
end

local function makeProvider(self)
    local provider = {
        columns = COLUMNS,
        cache = UI.RowCache(COLUMNS),
        rows = {},
        index = {},
        money = {},
        tones = {},
        words = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        for c = 1, #COLUMNS do
            local key = COLUMNS[c].key
            local cell = cells[key]
            if cell ~= nil then
                if COLUMNS[c].cell == "num" then
                    cell:SetNumber(cache:Get(id, key))
                elseif COLUMNS[c].cell == "money" then
                    bindMoney(cell, self.money[id])
                elseif COLUMNS[c].cell == "badge" then
                    -- The tone and the word's resolver built at the fill: a bind that
                    -- formats nothing. A resolver, because the word is the addon's own
                    -- (a locale string and a count), never text off disk.
                    cell:SetState(self.tones[id] or "muted")
                    if cell.text then cell.text:SetResolver(self.words[id]) end
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
    end

    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local cache = self.cache
        if key == "profit" then
            -- Money sorts by its copper, never by its rendered string; a row with no
            -- figure sorts last whichever way.
            local money = self.money
            table.sort(self.index, function(a, b)
                local av = type(money[a]) == "number" and money[a] or nil
                local bv = type(money[b]) == "number" and money[b] or nil
                if av == bv then return a < b end
                if av == nil then return false end
                if bv == nil then return true end
                if ascending then return av < bv end
                return av > bv
            end)
            return true
        end
        if COUNT_SORT.sort(self.index, self.rows, key, ascending) then return true end
        table.sort(self.index, function(a, b)
            local av, bv = cache:Get(a, key), cache:Get(b, key)
            if av == bv then return a < b end
            if av == nil then return false end
            if bv == nil then return true end
            if ascending then return av < bv end
            return av > bv
        end)
        return true
    end

    function provider:setFilter(text)
        local wanted = (type(text) == "string" and text ~= "") and text:lower() or nil
        local write = 0
        for i = 1, #self.rows do
            local keep = wanted == nil
            if not keep then
                local hay = self.cache:Get(i, "recipe")
                keep = type(hay) == "string" and hay:lower():find(wanted, 1, true) ~= nil
            end
            if keep then
                write = write + 1
                self.index[write] = i
            end
        end
        for i = write + 1, #self.index do self.index[i] = nil end
        return true
    end

    --- Refill from a fresh row set. EVERY string a bind will read is built here,
    --- once per data change, which is the half of the zero-allocation contract a
    --- structural counter cannot see.
    function provider:Fill(rows, owner)
        self.rows = rows or {}
        -- A fresh table per data change (never per bind): a figure a smaller fill no
        -- longer has must not be bound from the last one.
        self.money = {}
        self.tones, self.words = {}, {}
        local cache = self.cache
        cache:InvalidateAll()
        local figures = false
        -- Each distinct Status word this fill writes, once: the column is sized from
        -- the widest (`BBB:CraftBadgeWidth`).
        local said = {}
        for i = 1, #self.rows do
            local row = self.rows[i]
            self.tones[i] = owner:CraftStatusTone(row)
            local word = owner:CraftQueueStatusText(row)
            if self.nextKey ~= nil and row.key == self.nextKey then
                word = owner:CraftNextStatusText(word)
            end
            self.words[i] = function() return word end
            if word ~= nil and not said[word] then
                said[word] = true
                said[#said + 1] = word
            end
            memo(cache, i, "recipe", owner:CraftRecipeName(row))
            -- What is still QUEUED: a local row's count, a plan task's own qty.
            memo(cache, i, "make", COUNT_SORT.counts.make(row))
            memo(cache, i, "mats", ("%d/%d"):format(row.met or 0, row.need or 0))
            memo(cache, i, "origin", owner:CraftOriginText(row.origin))
            -- The row WORD, even for a refused row: the sentence naming why is the
            -- detail pane's, where it has the width to be read (see COLUMNS).
            memo(cache, i, "status", owner:CraftQueueStatusText(row))
            if row.origin == "local" then
                self.money[i] = row.figures and (row.profit or false) or nil
                if row.figures then
                    memo(cache, i, "age", owner:CraftRowAgeText(row))
                    figures = true
                end
            else
                self.money[i] = nil
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        self.columns = owner:CraftListColumns(COLUMNS, figures, cache, #self.rows,
            owner:CraftBadgeWidth(said))
        return true
    end

    function provider:RowAtOrdinal(i) return self.rows[tonumber(i) or 0] end

    function provider:RowFor(key)
        for i = 1, #self.rows do
            if self.rows[i].key == key then return self.rows[i] end
        end
        return nil
    end

    installLookups(provider)
    return provider
end

-- ── The confirm pane ────────────────────────────────────────────────────────
--
-- The ONE place in this file that builds a money region, and the only place tier
-- (ii) permits one. Every row it holds is CLEARED on deselection rather than left
-- standing: the frame walk reads a region's text whether it is shown or not, and
-- a hidden region still holding a figure is a figure this surface is still
-- rendering.
local PANE = {
    MONEY_ROWS = 4,
    REAGENT_ROWS = 6,
    PADDING = 8,
    GAP = 2,
    TITLE_HEIGHT = 20,
    MONEY_HEIGHT = 18,
    REAGENT_HEIGHT = 16,
    NAME_WIDTH = 190,
    COLUMN_GAP = 8,
    REAGENT_COLUMNS = 3,
    REAGENT_LINES = 3,
    MATERIAL_LINES = 8,
    -- The queued-quantity row a pane over one of the player's own rows carries.
    QUEUED_ROW_HEIGHT = 24,
}

-- The hue a figure line's VALUE takes: a state's (`ok` for a profit, `danger` for a
-- loss) on the pane's panel ground, where Theme's rule L2 allows one, else the text
-- colour every money region is built with. A line is reused for every figure, so
-- each paint states its hue rather than inheriting the last one's.
function PANE.tone(region, state)
    local theme = UI.Theme
    if type(region) ~= "table" or not callable(region.SetTextColor)
        or type(theme) ~= "table" then
        return
    end
    local r, g, b
    if state ~= nil and callable(theme.state) then
        local ok, entry = pcall(theme.state, state)
        if ok and type(entry) == "table" then r, g, b = entry.r, entry.g, entry.b end
    elseif callable(theme.color) then
        local ok, cr, cg, cb = pcall(theme.color, "text.hi")
        if ok then r, g, b = cr, cg, cb end
    end
    if r ~= nil then pcall(region.SetTextColor, region, r, g, b) end
end

-- A detail pane's title is the selected row's name in text.hi; with nothing selected
-- it is the prompt saying what selecting does, in text.mid, a hint rather than a
-- heading (crafting-3: "select a recipe" sat in the heading's weight).
function PANE.prompt(region, prompting)
    local theme = UI.Theme
    if type(region) ~= "table" or not callable(region.SetTextColor)
        or type(theme) ~= "table" or not callable(theme.color) then
        return
    end
    local ok, r, g, b = pcall(theme.color, prompting and "text.mid" or "text.hi")
    if ok and r ~= nil then pcall(region.SetTextColor, region, r, g, b) end
end

-- THE PANE IS ONE MEASURED STACK (spec 2026-09-22 section 3.6): the title, the four
-- money rows, the reagents in columns, and the reason sentence, each taking the
-- height it needs and a cleared one taking none. So the pane is exactly as tall as
-- what it says, the list above it keeps the rest, and the press it used to carry in
-- its corner now lives in the queue's action bar below it.
-- Wide enough for the longest label the pane writes ("AH cut · 5% of revenue", and
-- "Margin (loss)") at the 1.4x text width a translated client carries.
-- Three reagents to a line wherever the widest of them fits a third of the pane, two
-- where it does not: the 528-px minimum well holds three short names and their
-- counters on one line, which is the line that keeps the queue four rows tall there
-- (spec section 3.6's compact table), and a long or translated name drops the pane
-- to two columns rather than being cut. Six reagents in two columns take three
-- lines, so three lines are built.

-- Show or hide, through the guarded call every client reach in this file takes.
local function setShown(frame, shown)
    if type(frame) ~= "table" then return end
    if shown then call(frame, "Show") else call(frame, "Hide") end
end

-- Pin a frame across its parent from the start. A stack never places a hidden
-- child, and a pane that stays hidden until a row is selected would otherwise have
-- no width to fold its sentences at when the first paint measures them; the height
-- is the stack's to set, and the one given here only lets the width resolve.
local function pinAcross(frame, parent, height)
    call(frame, "SetPoint", "TOPLEFT", parent, "TOPLEFT", 0, 0)
    call(frame, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", 0, 0)
    call(frame, "SetHeight", height)
end

-- The money column: the measured worst case the table form holds (UI.MoneyColumnWidth,
-- spec section 2.3) plus a little room before the words that follow, and never under
-- the 120 it always had.
local function paneValueWidth()
    local width = 120
    if callable(UI.MoneyColumnWidth) then
        local ok, measured = pcall(UI.MoneyColumnWidth)
        if ok and type(measured) == "number" and measured + 8 > width then
            width = measured + 8
        end
    end
    return width
end

-- One figure line: a name, the figure in the measured money column, and the words
-- naming its source and age from the figure to the pane's edge. Built for the money
-- lines (a SourceAgeChip-free label, since a line may name a vendor price or the
-- oldest of several) and for the material lines of both panes that list them: the
-- Recipes tab's detail and the queue's pane over one of the player's own rows.
local function figureLine(host, height, nameWidth)
    local line = UI.Frame(host, { height = height })
    local valueWidth = paneValueWidth()
    local row = { line = line }
    row.name = UI.Label(line, {
        font = height > PANE.REAGENT_HEIGHT and "body" or "small", color = "text.mid",
        width = nameWidth, point = { "LEFT", line, "LEFT", 0, 0 },
    })
    -- TABLE money (R6): the figures stack in a column, so their coins line up and they
    -- are spelled as the list above spells them ("88s 00c", never "88s 0c").
    row.value = UI.MoneyText(line, {
        mode = "table", width = valueWidth,
        point = { "LEFT", line, "LEFT", nameWidth + PANE.COLUMN_GAP, 0 },
    })
    row.source = UI.Label(line, {
        font = "small", color = "text.low",
        point = { { "LEFT", line, "LEFT", nameWidth + 2 * PANE.COLUMN_GAP + valueWidth, 0 },
            { "RIGHT", line, "RIGHT", 0, 0 } },
    })
    return row
end

-- A cleared line keeps no hue either: the Queue pane's lines serve the player's own
-- row, whose verdict is drawn in its state's hue, and the task list's row, whose
-- figures state none, so a hue left standing would colour the next row's figure.
local function clearFigureLine(row)
    if row.name then row.name:SetUntrusted(nil) end
    if row.value then
        row.value:SetUntrusted(nil)
        PANE.tone(row.value, nil)
    end
    if row.source then row.source:SetUntrusted(nil) end
    setShown(row.line, false)
end

-- How many material lines a pane holding `figureLines` money lines may show: half the
-- tab's height, less the title, the money lines, the quantity row and the padding,
-- never more than `built` and never none (spec 2026-09-22 section 3.6: "detail (fill
-- 50%, <= 8 lines)"). At the 720x440 minimum a recipe with eight lines of
-- prerequisites would otherwise leave its list no row.
local function materialLineCap(pane, figureLines, built, lineHeight)
    local height = pane and callable(pane.Height) and pane:Height() or nil
    if type(height) ~= "number" or height <= 0 then return built end
    local fixed = PANE.TITLE_HEIGHT + PANE.QUEUED_ROW_HEIGHT + 2 * PANE.PADDING + 2 * PANE.GAP
        + (tonumber(figureLines) or 0) * (PANE.MONEY_HEIGHT + PANE.GAP)
    local cap = math.floor((height / 2 - fixed) / (lineHeight + PANE.GAP))
    if cap < 1 then cap = 1 end
    if cap > built then cap = built end
    return cap
end

-- The width a stack is laying its children out at, or nil before anything said.
local function stackWidth(stack)
    if stack == nil or not callable(stack.Width) then return nil end
    local ok, width = pcall(stack.Width, stack)
    if ok and type(width) == "number" and width > 0 then return width end
    return nil
end

-- The widest reagent line the pane is about to show, as the client measures it.
local function widestReagent(panel, count)
    local widest = 0
    if not callable(UI.TextWidth) then return widest end
    for i = 1, math.min(tonumber(count) or 0, #panel.reagents) do
        local width = UI.TextWidth(panel.reagents[i], 0)
        if width > widest then widest = width end
    end
    return widest
end

-- The reagents, in columns across as many lines as they need: as many columns as
-- hold the widest line, from three down to two. The pane's own width first (its
-- OnSizeChanged hands it over before the stack inside has heard), the stack's
-- second.
local function layoutReagents(panel, count)
    local lines = panel.reagentLines or {}
    local width = panel._paneWidth or stackWidth(panel.stack)
    local inner = (width or 0) - 2 * PANE.PADDING
    local widest = widestReagent(panel, count)
    local columns, columnWidth = 2, 0
    for n = PANE.REAGENT_COLUMNS, 2, -1 do
        columns = n
        columnWidth = math.floor((inner - (n - 1) * PANE.COLUMN_GAP) / n)
        if columnWidth >= widest then break end
    end
    if columnWidth < 60 then columnWidth = 60 end
    local used = math.ceil((tonumber(count) or 0) / columns)
    if used > #lines then used = #lines end
    for index = 1, #lines do setShown(lines[index], index <= used) end
    for i = 1, #panel.reagents do
        local reagent = panel.reagents[i]
        local lineIndex = math.ceil(i / columns)
        if i <= (tonumber(count) or 0) and lineIndex <= used then
            local x = ((i - 1) % columns) * (columnWidth + PANE.COLUMN_GAP)
            call(reagent, "ClearAllPoints")
            call(reagent, "SetPoint", "LEFT", lines[lineIndex], "LEFT", x, 0)
            call(reagent, "SetWidth", columnWidth)
            setShown(reagent, true)
        else
            setShown(reagent, false)
        end
    end
end

local function buildPane(parent)
    local panel = UI.Panel(parent, {})
    if panel == nil then return nil end
    pinAcross(panel, parent, PANE.TITLE_HEIGHT + 2 * PANE.PADDING)
    panel.stack = UI.Stack(panel, {
        padding = PANE.PADDING, gap = PANE.GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } },
    })
    local stack = panel.stack
    if stack == nil then return nil end
    local host = stack:Host()

    -- No point of its own: the stack pins it on both edges, so a long recipe name
    -- truncates at the pane's width instead of running past it.
    panel.title = UI.Label(host, { font = "head", color = "text.hi" })
    stack:Add(panel.title, { height = PANE.TITLE_HEIGHT })

    local valueWidth = paneValueWidth()
    local sourceLeft = PANE.NAME_WIDTH + PANE.COLUMN_GAP + valueWidth + PANE.COLUMN_GAP
    panel.rows = {}
    for i = 1, PANE.MONEY_ROWS do
        local line = UI.Frame(host, { height = PANE.MONEY_HEIGHT })
        local row = { line = line }
        row.name = UI.Label(line, {
            font = "body", color = "text.mid", width = PANE.NAME_WIDTH,
            point = { "LEFT", line, "LEFT", 0, 0 },
        })
        row.value = UI.MoneyText(line, {
            mode = "table", width = valueWidth,
            point = { "LEFT", line, "LEFT", PANE.NAME_WIDTH + PANE.COLUMN_GAP, 0 },
        })
        -- The attribution runs from the figure to the pane's edge: "literal · 10m
        -- ago" names where the figure came from, beside it (tier (ii) above).
        row.source = UI.Label(line, {
            font = "small", color = "text.low",
            point = { { "LEFT", line, "LEFT", sourceLeft, 0 },
                { "RIGHT", line, "RIGHT", 0, 0 } },
        })
        panel.rows[i] = row
        -- Handles on the panel too, so the derived frame walk reaches them: the
        -- fence follows non-underscore keys and an array under `rows` is one.
        panel["moneyRow" .. i] = line
        panel["name" .. i] = row.name
        panel["value" .. i] = row.value
        panel["source" .. i] = row.source
        stack:Add(line, { height = PANE.MONEY_HEIGHT })
    end

    panel.reagentLines = {}
    for index = 1, PANE.REAGENT_LINES do
        local line = UI.Frame(host, { height = PANE.REAGENT_HEIGHT })
        panel.reagentLines[index] = line
        panel["reagentLine" .. index] = line
        stack:Add(line, { height = PANE.REAGENT_HEIGHT })
    end
    panel.reagents = {}
    for i = 1, PANE.REAGENT_ROWS do
        -- Parented to the stack's host rather than to a line: which line a reagent
        -- sits on follows the pane's width, and a FontString keeps its parent.
        local reagent = UI.Label(host, { font = "small", color = "text.mid", width = 160 })
        panel.reagents[i] = reagent
        panel["reagent" .. i] = reagent
    end

    -- The material lines of a pane over one of the player's OWN rows: the Recipes tab's
    -- detail lines, one material to a line with its price for one beside the figure's
    -- source and age, and under a short one where else the account holds it — so the
    -- two panes say the same thing about the same recipe. A plan task's pane keeps the
    -- columns above: its figures are the plan's four attributed leaves, and a market
    -- price beside each of its materials would mix the two (property 1 (iii)).
    panel.materials = {}
    for index = 1, PANE.MATERIAL_LINES do
        local row = figureLine(host, PANE.REAGENT_HEIGHT, PANE.NAME_WIDTH)
        panel.materials[index] = row
        panel["material" .. index] = row.name
        panel["materialLine" .. index] = row.line
        panel["materialValue" .. index] = row.value
        panel["materialSource" .. index] = row.source
        stack:Add(row.line, { height = PANE.REAGENT_HEIGHT })
        setShown(row.line, false)
    end

    -- The queued quantity, on the pane of one of the player's own rows only (a plan
    -- task's quantity is the plan's). A list edit, so it writes the queue and nothing
    -- else: nothing economic happens, and there is nothing to confirm.
    local queuedRow = UI.Frame(host, { height = PANE.QUEUED_ROW_HEIGHT })
    panel.queuedRow = queuedRow
    panel.queuedLabel = UI.Label(queuedRow, {
        font = "body", color = "text.mid", width = PANE.NAME_WIDTH,
        point = { "LEFT", queuedRow, "LEFT", 0, 0 },
    })
    -- One less or one more of the row's queued crafts, never under one: taking a row
    -- off the queue is the bar's Remove, said as such. The kit's stepper (its ends grey
    -- at their limits, its box takes a typed count), its right edge on the figures'
    -- column above, so the count lines up with the numbers it qualifies.
    local valueRight = PANE.NAME_WIDTH + PANE.COLUMN_GAP + paneValueWidth()
    panel.queued = UI.Stepper(queuedRow, {
        min = 1, max = tonumber(BBB.CRAFT_QUEUE_MAX_QTY) or 1000, value = 1, width = 96,
        point = { "RIGHT", queuedRow, "LEFT", valueRight, 0 },
        onChange = function(qty)
            local key = panel._queuedKey
            if key == nil or not callable(BBB.CraftQueueSet) then return end
            BBB:CraftQueueSet(key, qty)
            view.clearArmed = nil
            BBB:RefreshCraftingSection()
        end,
    })
    if panel.queued ~= nil then
        panel.queuedDown, panel.queuedUp = panel.queued.minus, panel.queued.plus
    end
    stack:Add(queuedRow, { height = PANE.QUEUED_ROW_HEIGHT })
    setShown(queuedRow, false)

    -- A wrapping sentence is measured at its width, so it is pinned across the pane
    -- from the start: the stack skips it while it is empty and would otherwise place
    -- it for the first time only after measuring it unwrapped.
    panel.because = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid",
        point = { { "TOPLEFT", host, "TOPLEFT", PANE.PADDING, 0 },
            { "TOPRIGHT", host, "TOPRIGHT", -PANE.PADDING, 0 } } })
    stack:Add(panel.because, { measure = true })

    -- What the queue's stack measures this pane at: its own stack's content, with the
    -- material lines capped by the height the tab has first (the Recipes detail's
    -- rule): a line past the cap, or one with nothing to say, is hidden.
    function panel:ContentHeight()
        local figureLines = 0
        for index = 1, #self.rows do
            local text = call(self.rows[index].name, "GetText")
            if type(text) == "string" and text ~= "" then figureLines = figureLines + 1 end
        end
        local cap = materialLineCap(view.panes and view.panes.queue or nil, figureLines,
            PANE.MATERIAL_LINES, PANE.REAGENT_HEIGHT)
        for index = 1, #self.materials do
            local text = call(self.materials[index].name, "GetText")
            setShown(self.materials[index].line,
                index <= cap and type(text) == "string" and text ~= "")
        end
        return self.stack:Reflow()
    end
    -- The reagent columns follow the pane's width when the window is resized.
    call(panel, "SetScript", "OnSizeChanged", function(self, width)
        self._paneWidth = tonumber(width)
        layoutReagents(self, self._reagentCount)
    end)
    return panel
end

-- Every region the pane can leave a value in, CLEARED. The press is not touched here:
-- whether it may be disarmed is the caller's decision (see `disarmLane`).
local function clearPaneRegions(panel)
    if panel.title then panel.title:SetUntrusted(nil) end
    for i = 1, #panel.rows do clearFigureLine(panel.rows[i]) end
    for i = 1, #panel.reagents do
        if panel.reagents[i] then panel.reagents[i]:SetUntrusted(nil) end
    end
    for i = 1, #(panel.materials or {}) do clearFigureLine(panel.materials[i]) end
    panel._reagentCount = 0
    layoutReagents(panel, 0)
    if panel.because then panel.because:SetUntrusted(nil) end
    panel._queuedKey = nil
    if panel.queuedLabel then panel.queuedLabel:SetUntrusted(nil) end
    -- The stepper's box empties with the pane: a hidden region holding a count is a
    -- count this surface is still rendering. Its next SetValue writes it back.
    if panel.queued and panel.queued.box then panel.queued.box:SetContents("") end
    setShown(panel.queuedRow, false)
end

-- The press decisions a paint makes, defined with the action bars below: whether a
-- lane's press may be disarmed, whether it may be (re)armed, whether the row is held
-- by an outcome nobody saw, standing a press down with the bar saying why, and saying
-- again what the bar said about the last press over the one a paint re-armed.
local disarmLane, armableLane, laneHeld, standDownLane, sayAgain

local function clearPane(disarm)
    local panel = view.pane
    if panel == nil then return end
    clearPaneRegions(panel)
    -- DISARMED, not merely hidden: the confirm affordance holds the task it is armed
    -- for, so a hidden button that kept its hold would refuse the next selection of
    -- the same row with a reason the player cannot act on. `disarmLane` leaves a
    -- press whose call is in flight alone (A8-2).
    if disarm ~= false then disarmLane(BBB, "queue") end
    setShown(panel, false)
end

--- Paint the confirm pane for the selected row. Reads the row's OWN action block
--- through the choke — a second call, deliberately: the block is a fresh per-call
--- copy and this surface holds no route back into the resident plan.
---
--- A NON-`ok` RETURN RENDERS THE REASON AND ZERO FIGURES, which is section 9.3's
--- own sentence and the property the suite proves by stubbing the accessor. Answers
--- whether the row has an action at all, which is whether the bar comes up.
local function paintPane(self, row)
    local panel = view.pane
    if panel == nil then return false end
    clearPaneRegions(panel)
    if row == nil then return false end
    if not callable(self.WorkflowActionTask) then return false end
    local ok, action, reason = pcall(self.WorkflowActionTask, self, row.taskUid)
    setShown(panel, true)
    if panel.title then panel.title:SetUntrusted(self:CraftRecipeName(row)) end
    if not ok or type(action) ~= "table" then
        -- The reason word, and nothing else. No figure is written at all, so the
        -- pane cannot be carrying one from the last selection either.
        if panel.because then
            panel.because:SetUntrusted(self:CraftBlockedText(reason)
                or self:CraftBlockedText("validation_failed"))
        end
        return false
    end

    local slot = 0
    for i = 1, #MONEY_FIELDS do
        local field = MONEY_FIELDS[i]
        local copper, source, negative = self:CraftMoneyLine(action, field.key)
        if copper ~= nil and slot < PANE.MONEY_ROWS then
            slot = slot + 1
            local target = panel.rows[slot]
            local name
            if field.key == "ahCutCopper" then
                name = self:CraftCutLabel(action)
            else
                local text = FIELD_TEXT[(negative and field.signed) and "loss"
                    or field.label]
                name = text and text() or nil
            end
            if target.name and name then target.name:SetUntrusted(name) end
            -- The formatter refuses a negative, so the SIGN is carried by the
            -- field label and the magnitude by the figure.
            if target.value then
                target.value:SetCopper(negative and -copper or copper)
            end
            if target.source then target.source:SetUntrusted(source) end
            setShown(target.line, true)
        end
    end

    local reagents = row.reagents or {}
    local count = 0
    for i = 1, PANE.REAGENT_ROWS do
        local line = panel.reagents[i]
        local entry = reagents[i]
        if line and entry then
            line:SetUntrusted(BBB.FormatLabel("CRAFT_REAGENT_LINE", "%s  %d / %d",
                self:CraftReagentName(entry), entry.have, entry.need))
            count = i
        end
    end
    panel._reagentCount = count
    layoutReagents(panel, count)
    if panel.because then
        if row.coverageIncomplete then
            panel.because:SetUntrusted(label("CRAFT_COVERAGE_INCOMPLETE",
                "Some of these materials may be stored where the addon cannot count them."))
        -- Where the task is made elsewhere, or waits on a window, the bar under the
        -- pane says so (its stand-down, or the press that will stop), and the Status
        -- cell names it: the pane does not say it a second time (crafting-11).
        elseif row.status == "short" then
            -- The row's own Status cell, so the pane and the list say one thing about
            -- a task the bags cover part of ("ready 2/3").
            panel.because:SetUntrusted(self:CraftQueueStatusText(row))
        end
    end
    return true
end

--- A reagent's rendered name, walking the same ladder the Recipe cell does minus
--- its first rung: a reagent is an ITEM, so the client's item cache is the only
--- source there ever was.
function BBB:CraftReagentName(entry)
    if type(entry) ~= "table" then return "" end
    local resolved = resultItemName(self, entry.itemId)
    if resolved then return resolved end
    return label("CRAFT_ITEM_PENDING", "loading...")
end

-- ── The Gather tab ──────────────────────────────────────────────────────────
--
-- Spec 05 section 9.3's second tab: one row per `gather` task — the item, what the
-- plan wants, what this character is CARRYING right now, where the server says to
-- get it, and which recipes wanted it. It renders no money in any state, and that
-- is a property of its SHAPE rather than of a clearing pass:
--
--   * the row record carries no money key, exactly as the queue's does not;
--   * the column set declares no `money` cell and no money column id, so a figure
--     cannot be bound into a cell that does not exist;
--   * `sources[].est` — the ONE money leaf a `gather` action carries on the wire
--     (spec 05 section 5.4) — is deliberately never read. The row takes `via` off
--     each source and nothing else, so this is not a surface with no figure
--     available: it is a surface handed one and declining it, which is what
--     `test_craft_gather.lua` plants an estimate to prove.
--
-- WHY THIS FILE REGISTERS THE `gather` ADAPTER. Conflict C-10 settles `gather` as a
-- CHECKLIST family: it registers in `BBB.ACTION_ADAPTERS` with the family table's
-- own `mode = "checklist"` and no `commit`. The registration is what makes the READ
-- side work at all — the plan choke's gate 3 answers `not_loaded` for a family no
-- file registered, so without it every gather row would be blocked and the tab
-- would render counters it could not obtain. There is no separate adapter file to
-- hold it (spec 05 section 9.1 lists four crafting files and `CraftAdapter.lua` is
-- the `craft` family's), so it lands beside the one surface that consumes it.
--
-- WHY A TICK IS NOT AN ACTION. Ticking a gather row calls no client API, writes no
-- durable profile state and moves nothing: it is a checklist mark, held for this
-- session and keyed by the plan sequence it was made against, and its only outward
-- effect is the receipt evidence below. That is why the tab carries a plain button
-- rather than `UI.ConfirmButton` — there is nothing to confirm, and a confirm
-- affordance over a checklist would teach the player that ticking is an action.
--
-- WHY PROGRESS IS EVIDENCE AND NOT A TICK. `WorkflowTaskProgress` carries a `qty`
-- precisely so a partly satisfied row is not an all-or-nothing tick, so the count
-- that climbs emits `action_result_observed{progress={qty}}` — once per OBSERVED
-- COUNT rather than once per paint, because a player scrolling a list must not
-- mint a receipt per frame. `unknown` while the need is unmet is the honest word:
-- the outcome is not settled. `confirmed` is written when the row closes, beside
-- the `task_completed` a real `user_tasks` row earns.

-- Declared out here, defined in the block below: the three the paint reaches.
local recordGatherProgress, makeGatherProvider, paintGatherTick

do
    local GATHER_KIND = "gather"
    local GATHER_FAMILY = "gather"

    -- `workflow_receipts` bounds `progress.qty` at int4, and a value past it is a row
    -- the server refuses rather than a row to spend an ordinal on. A bag cannot hold
    -- that many of anything; the clamp is here so a client answering nonsense costs
    -- one clamped receipt instead of a refused one.
    local MAX_GATHER_PROGRESS_QTY = 2147483647

    -- Four states, none of them a blank well. `blocked` is separate from `gathering`
    -- because a refused row is a fact about this CLIENT and a short row is a fact
    -- about the player's bags, and one sentence for both would name neither.
    local GATHER_STATES = { "no-plan", "no-tasks", "blocked", "gathering" }
    BBB.CRAFT_GATHER_STATES = GATHER_STATES

    -- The row-level vocabulary. `done` (carried, or ticked by the player), `short`
    -- (neither), `blocked` (the choke refused the row and named a word).
    local GATHER_ROW_STATUS = { "done", "short", "blocked" }
    BBB.CRAFT_GATHER_ROW_STATUS = GATHER_ROW_STATUS

    -- Header ids come from the widget catalog's shared vocabulary, never from keys
    -- minted here. NO money column, and no `money` cell kind anywhere in the set.
    --
    -- A TABLE (spec 2026-09-22 section 2.2): the item takes the width the others
    -- leave, the words come next and the counter and the Status word last, both
    -- right-aligned — a right-aligned "40 / 400" directly before a left-aligned
    -- "gather it" read as one phrase across the four pixels between columns. Where the
    -- window is too narrow for all five the note goes first and the source second: the
    -- item, how many, and whether it is done are the three a gathering round cannot do
    -- without. The counter's 84 holds "Progress" plus the sort arrow's inset at a
    -- translation 1.4x as wide.
    local GATHER_COLUMNS = {
        { key = "item", titleId = "ITEM", flex = true, min = 150, cell = "text",
            sortable = true },
        { key = "via", titleId = "FROM", width = 120, cell = "text", priority = 2 },
        { key = "note", titleId = "BECAUSE", width = 160, cell = "text", priority = 3 },
        { key = "progress", titleId = "PROGRESS", width = 84, cell = "text",
            justify = "RIGHT" },
        -- A badge, as the queue's Status is (crafting-1): glyph, hue and the word;
        -- 120 is its floor, and a wider word widens it as it does that column.
        { key = "status", titleId = "STATUS", width = 120, cell = "badge", lead = true },
    }
    BBB.CRAFT_GATHER_COLUMNS = GATHER_COLUMNS

    -- The tick button's two captions and the sentence it carries when nothing is
    -- selected. BOTH spellings are needed and neither is redundant, for the reason
    -- UI/Shopping.lua states beside its own pair: the widget resolves a (key,
    -- fallback) pair at call time, and `test_locales.lua`'s scanner reads resolver
    -- ARGUMENTS only — so a key with only the setter spelling would ship orphaned,
    -- with its fallback never compared against the shipped value.
    local GATHER_CAPTION = {
        MARK = function() return label("CRAFT_GATHER_MARK_DONE", "Mark done") end,
        CLEAR = function() return label("CRAFT_GATHER_MARK_UNDONE", "Clear tick") end,
        NONE = function()
            return label("CRAFT_GATHER_NO_SELECTION", "Select a row to tick it off.")
        end,
    }

    --- The caption a control on the Gather tab carries, or nil for an id this build
    --- does not ship. nil rather than the id, for the reason `UI.ColumnLabel` gives.
    function BBB:CraftGatherCaption(id)
        local entry = type(id) == "string" and GATHER_CAPTION[id] or nil
        if not entry then return nil end
        return entry()
    end

    -- ── The checklist adapter ───────────────────────────────────────────────────

    --- Whether this client publishes a bag read at all. The family's ONE input: a
    --- client that cannot be asked what the player carries cannot count a gather row,
    --- and reporting that is the fail-visible answer — counting zero would tell the
    --- player they own nothing.
    local function gatherReadable()
        return containerReader() ~= nil
    end

    local gatherAdapter = {
        family = GATHER_FAMILY,
        -- This file's own master is the family's third vote, so `/bbb` switching
        -- crafting off severs the checklist with it.
        enabled = function() return BBB.CRAFTING_ENABLED == true end,
        describe = function()
            if not gatherReadable() then
                return { available = false, reason = "api_absent", generation = "n/a" }
            end
            return { available = true, reason = "ok", generation = "n/a" }
        end,
        -- The idle verdict, in the registry's closed vocabulary: a checklist is ready
        -- whenever the bags can be read, and `unknown` is the set's own word for a
        -- verdict this build cannot reach.
        dryRun = function()
            if not gatherReadable() then return "unknown" end
            return "ready"
        end,
        prepare = function(task) return { task = task } end,
        -- UNREACHABLE BY CONSTRUCTION: `BBB:ArmAction` refuses a family whose declared
        -- mode is not `full` before it calls this. Present because the contract asks
        -- for it, and answering false rather than true so an edit that ever made it
        -- reachable fails loudly instead of opening a window over a checklist.
        arm = function() return false end,
        observe = function() return nil end,
    }

    -- Registered at file scope, guarded on both halves: the registry RAISES on a
    -- second entry for one family, and a raise here would cost the addon its load.
    if callable(BBB.ActionAdapter) and callable(BBB.RegisterActionAdapter)
        and BBB:ActionAdapter(GATHER_FAMILY) == nil then
        pcall(BBB.RegisterActionAdapter, BBB, gatherAdapter)
    end

    -- ── The tick and the selection ──────────────────────────────────────────────
    --
    -- Both session-local and both keyed by the plan sequence they were made against,
    -- so a plan replacement sweeps them BY CONSTRUCTION rather than by a sweep
    -- somebody has to remember to run (the Wave 3 section 7.1 rule).
    local gatherTicks = { sequence = nil, marks = {} }
    local gatherSelection = { sequence = nil, key = nil }

    local function sweepGatherTicks(sequence)
        if gatherTicks.sequence == sequence then return false end
        gatherTicks.sequence = sequence
        gatherTicks.marks = {}
        return true
    end

    --- Whether the player has ticked this row off by hand.
    function BBB:CraftGatherTicked(key)
        if type(key) ~= "string" then return false end
        return gatherTicks.marks[key] == true
    end

    function BBB:SetCraftGatherTicked(key, on)
        if type(key) ~= "string" then return false end
        gatherTicks.marks[key] = on and true or nil
        return true
    end

    function BBB:CraftGatherSelected(sequence)
        if sequence ~= nil and gatherSelection.sequence ~= sequence then return nil end
        return gatherSelection.key
    end

    function BBB:SetCraftGatherSelected(key, sequence)
        gatherSelection.sequence = sequence
        gatherSelection.key = key
        return true
    end

    -- ── Reading the plan ────────────────────────────────────────────────────────

    --- One row record for the Gather tab. Identity and counters, with NO money key at
    --- all, so a gather row cannot render a figure it was never handed.
    local function gatherRecord(self, task, carried)
        local action, reason = nil, nil
        if callable(self.WorkflowActionTask) then
            local ok, a, r = pcall(self.WorkflowActionTask, self, task.taskUid)
            if ok then action, reason = a, r end
        end
        local row = {
            taskUid = task.taskUid,
            revision = task.revision,
            kind = task.kind,
            displayOrder = tonumber(task.displayOrder) or 0,
            reason = reason,
            blocked = action == nil,
            have = 0,
            need = 0,
        }
        if action ~= nil then
            row.itemKey = action.itemKey
            row.itemId = tonumber(tostring(action.itemKey or ""):match("^i:(%d+)"))
            row.need = tonumber(action.qty) or 0
            row.have = carriedFor(carried, action.itemKey)
            if type(action.note) == "string" and action.note ~= "" then
                row.note = action.note
            end
            -- `via` and nothing else. The sibling field on a source entry is the
            -- wire's money estimate, and this walk is written so that no expression
            -- here can reach it.
            local sources = type(action.sources) == "table" and action.sources or {}
            local words = {}
            -- The vocabulary is ES-WIRE-24's and is CONSUMED, never re-declared: one
            -- `via` code reads the same sentence here and in `/bbb tasks`. Read
            -- through a feature-detected accessor, so a build without it renders the
            -- "no source given" line rather than a raw wire token.
            local vocabulary = BBB.WorkflowEnumLabel
            for i = 1, #sources do
                local entry = sources[i]
                if type(entry) == "table" and callable(vocabulary) then
                    local ok, word = pcall(vocabulary, "gather_via", entry.via)
                    if ok and type(word) == "string" and word ~= "" then
                        words[#words + 1] = word
                    end
                end
            end
            if #words > 0 then row.via = table.concat(words, ", ") end
        end
        row.key = row.taskUid
        -- The row's own state, decided here so the cell, the footer and the banner
        -- cannot disagree about it.
        if row.blocked then
            row.status = "blocked"
        elseif row.have >= row.need or gatherTicks.marks[row.key] == true then
            row.done = true
            row.status = "done"
        else
            row.status = "short"
        end
        return row
    end

    -- The Gather tab's rows, in the plan's own display order, plus the count of
    -- tasks this tab does not route. A task whose `action` the choke refuses still
    -- becomes a row carrying its refusal word: a refusal never hides the task.
    -- `carried` is the paint's own `BBB:CraftCarried()` reading, or nil.
    function BBB:CraftGatherRows(carried)
        local snapshot = planSnapshot(self)
        if snapshot == nil then return nil, 0 end
        if not callable(self.WorkflowTasks) then return nil, 0 end
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if not ok or type(tasks) ~= "table" then return nil, 0 end

        sweepGatherTicks(snapshot.planSequence)
        if type(carried) ~= "table" then carried = self:CraftCarried() end
        local rows, skipped = {}, 0
        for index = 1, #tasks do
            local task = tasks[index]
            if type(task) ~= "table" or type(task.taskUid) ~= "string" then
                skipped = skipped + 1
            elseif task.kind ~= GATHER_KIND then
                skipped = skipped + 1
            else
                rows[#rows + 1] = gatherRecord(self, task, carried)
            end
        end
        -- `table.sort` is not stable, so the taskUid is the final tie-break and the
        -- order is total. No profession grouping here: a gather list is a shopping
        -- round, not a queue that needs a window open.
        table.sort(rows, function(a, b)
            if a.displayOrder ~= b.displayOrder then
                return a.displayOrder < b.displayOrder
            end
            return a.taskUid < b.taskUid
        end)
        return rows, skipped
    end

    --- The tab's state, plus the two numbers its sentence needs.
    function BBB:CraftGatherState(rows)
        if planSnapshot(self) == nil then return "no-plan" end
        rows = rows or self:CraftGatherRows()
        local total = rows and #rows or 0
        if total == 0 then return "no-tasks", 0, 0 end
        local blocked, done = 0, 0
        for i = 1, total do
            if rows[i].blocked then
                blocked = blocked + 1
            elseif rows[i].done then
                done = done + 1
            end
        end
        if blocked > 0 then return "blocked", blocked, total end
        return "gathering", done, total
    end

    --- The sentence a state renders into the section's banner.
    function BBB:CraftGatherStateText(state, detail, total)
        if state == "no-plan" then
            -- CONSUMED, not re-declared: the queue already ships one sentence for a
            -- plan that is not there, and a second translation of it would be two
            -- ways of saying one thing.
            return self:CraftStateText("no-plan")
        elseif state == "no-tasks" then
            return label("CRAFT_GATHER_NO_TASKS", "Your task list has nothing to gather.")
        elseif state == "blocked" then
            return BBB.FormatLabel("CRAFT_GATHER_BLOCKED",
                "%d of %d cannot be read in this version of WoW.",
                tonumber(detail) or 0, tonumber(total) or 0)
        elseif state == "gathering" then
            return BBB.FormatLabel("CRAFT_GATHER_PROGRESS", "%d of %d gathered.",
                tonumber(detail) or 0, tonumber(total) or 0)
        end
        return nil
    end

    --- The counts while the Gather tab is on screen, on the title row: never money.
    function BBB:CraftGatherFooterText(total, done)
        return BBB.FormatLabel("CRAFT_GATHER_FOOTER", "%d to gather · %d done",
            tonumber(total) or 0, tonumber(done) or 0)
    end

    --- The word a row's Status cell renders. `short` takes how many are still wanted,
    --- because "short" alone tells a player nothing they can act on.
    ---
    --- A blocked row says the one word the queue's cell says: the cell is a 90-pixel
    --- column, and the sentence that explains the block belongs to the line under the
    --- list, which renders it for the selected row (`paintGatherTick`) at a width
    --- that can hold it.
    function BBB:CraftGatherStatusText(row)
        if type(row) ~= "table" then return nil end
        if row.status == "blocked" then
            return self:CraftBlockedWord(row)
        elseif row.status == "done" then
            return label("CRAFT_GATHER_STATUS_DONE", "Done")
        end
        local short = (tonumber(row.need) or 0) - (tonumber(row.have) or 0)
        if short < 0 then short = 0 end
        return BBB.FormatLabel("CRAFT_GATHER_STATUS_SHORT", "Short %d", short)
    end

    --- The counter cell. The same `have / need` shape the queue's Have-mats column
    --- renders, formatted at the same place: in the provider's refill, never in a
    --- bind.
    function BBB:CraftGatherCounterText(have, need)
        return ("%d / %d"):format(tonumber(have) or 0, tonumber(need) or 0)
    end

    --- The Item cell's string, walking the queue's ladder minus its first rung: a
    --- gathered material is an ITEM, so the client's item cache is the only source
    --- there ever was. A row the choke refused has no item to name at all, and says
    --- so rather than borrowing the server's title.
    function BBB:CraftGatherItemName(row)
        if type(row) ~= "table" then return nil end
        if row.itemId == nil then
            return label("CRAFT_GATHER_ITEM_UNKNOWN", "unreadable row")
        end
        local resolved = resultItemName(self, row.itemId)
        if resolved then return resolved end
        return label("CRAFT_ITEM_PENDING", "loading...")
    end

    --- Where the server says to get it, as the shared enum vocabulary's own words.
    function BBB:CraftGatherViaText(row)
        if type(row) ~= "table" or row.via == nil then
            return label("CRAFT_GATHER_VIA_NONE", "no source given")
        end
        return row.via
    end

    -- ── The progress evidence ───────────────────────────────────────────────────
    --
    -- Keyed by (taskUid, revision) inside the plan sequence, so a repaint of a list
    -- the player is scrolling mints nothing and a NEW plan reopens the evidence.
    local gatherProgress = { sequence = nil, seen = {} }

    recordGatherProgress = function(self, snapshot, rows)
        if type(snapshot) ~= "table" or type(rows) ~= "table" then return 0 end
        if gatherProgress.sequence ~= snapshot.planSequence then
            gatherProgress.sequence = snapshot.planSequence
            gatherProgress.seen = {}
        end
        local emitted = 0
        for i = 1, #rows do
            local row = rows[i]
            -- A blocked row was handed no counters, so there is nothing observed to
            -- report about it. Its refusal is the queue-shaped `task_blocked` fact,
            -- not a progress reading of zero.
            if not row.blocked then
                local mark = row.taskUid .. "/" .. tostring(row.revision)
                local state = gatherProgress.seen[mark]
                local qty = math.floor(tonumber(row.have) or 0)
                -- `qty ~= qty` is the NaN test, and it is here rather than left to the
                -- receipt validator for a reason: a NaN compares unequal to ITSELF, so
                -- the change test below would fire on every paint and a refused row
                -- would be re-offered for the life of the plan.
                if qty ~= qty then qty = 0 end
                if qty < 0 then qty = 0 end
                if qty > MAX_GATHER_PROGRESS_QTY then qty = MAX_GATHER_PROGRESS_QTY end
                -- `confirmed`, with the count, whether or not it meets the need: what
                -- the bags hold is an observed fact, and the server keeps the largest
                -- count it is told (spec 02, Wave 3 D16). `unknown` is the wire's word
                -- for an INTERRUPTION (D15), on which the server stamps
                -- `interrupted_at`: an unmet checklist row reported with it had every
                -- later plan call a gather task nobody interrupted interrupted.
                -- Whether the row is settled is `task_completed`'s to say, below.
                -- NOTHING HAPPENED IS NOT PROGRESS: a row first seen at zero and not
                -- ticked has no observation to carry, and a receipt per gather task
                -- per plan saying "you have none" would spend the queue on silence.
                local worth = state ~= nil or qty > 0 or row.done == true
                -- The OBSERVATION changed when the count the bags answer did. A paint
                -- that moved nothing writes nothing, which is what keeps a list the
                -- player is scrolling from minting a receipt per frame.
                if worth and (state == nil or state.qty ~= qty) then
                    if emitReceipt(self, "action_result_observed", {
                        planSequence = snapshot.planSequence,
                        deviceRef = snapshot.deviceRef,
                        taskUid = row.taskUid,
                        taskRevision = row.revision,
                        payload = { result = "confirmed", progress = { qty = qty } },
                    }) then
                        emitted = emitted + 1
                    end
                    state = state or {}
                    state.qty = qty
                    gatherProgress.seen[mark] = state
                end
                if row.done and state ~= nil and not state.completed then
                    if emitReceipt(self, "task_completed", {
                        planSequence = snapshot.planSequence,
                        deviceRef = snapshot.deviceRef,
                        taskUid = row.taskUid,
                        taskRevision = row.revision,
                    }) then
                        state.completed = true
                        emitted = emitted + 1
                    end
                end
            end
        end
        return emitted
    end

    -- ── The Gather tab's provider ───────────────────────────────────────────────
    --
    -- The same contract the queue's provider holds: it OWNS the rows, memoizes every
    -- display string when the rows change, and its `bind` only reads and writes.
    makeGatherProvider = function()
        local provider = {
            columns = GATHER_COLUMNS,
            cache = UI.RowCache(GATHER_COLUMNS),
            rows = {},
            index = {},
            tones = {},
            words = {},
        }

        function provider:count() return #self.index end
        function provider:idFor(i) return self.index[i] end
        function provider:idIsStable() return true end

        function provider:bind(row, i)
            local id = self.index[i]
            local cells = row.cells
            if cells == nil or id == nil then return end
            local cache = self.cache
            for c = 1, #GATHER_COLUMNS do
                local key = GATHER_COLUMNS[c].key
                local cell = cells[key]
                if cell ~= nil and GATHER_COLUMNS[c].cell == "badge" then
                    cell:SetState(self.tones[id] or "muted")
                    if cell.text then cell.text:SetResolver(self.words[id]) end
                elseif cell ~= nil then
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end

        function provider:sort(key, dir)
            local ascending = dir ~= "desc"
            local cache = self.cache
            table.sort(self.index, function(a, b)
                local av, bv = cache:Get(a, key), cache:Get(b, key)
                if av == bv then return a < b end
                if av == nil then return false end
                if bv == nil then return true end
                if ascending then return av < bv end
                return av > bv
            end)
            return true
        end

        function provider:setFilter(text)
            local wanted = (type(text) == "string" and text ~= "") and text:lower() or nil
            local write = 0
            for i = 1, #self.rows do
                local keep = wanted == nil
                if not keep then
                    local hay = self.cache:Get(i, "item")
                    keep = type(hay) == "string" and hay:lower():find(wanted, 1, true) ~= nil
                end
                if keep then
                    write = write + 1
                    self.index[write] = i
                end
            end
            for i = write + 1, #self.index do self.index[i] = nil end
            return true
        end

        function provider:Fill(rows, owner)
            self.rows = rows or {}
            self.tones, self.words = {}, {}
            local cache = self.cache
            cache:InvalidateAll()
            -- The distinct Status words, for the column's width (as the queue's).
            local said = {}
            for i = 1, #self.rows do
                local row = self.rows[i]
                self.tones[i] = owner:CraftStatusTone(row)
                local word = owner:CraftGatherStatusText(row)
                self.words[i] = function() return word end
                if word ~= nil and not said[word] then
                    said[word] = true
                    said[#said + 1] = word
                end
                memo(cache, i, "item", owner:CraftGatherItemName(row))
                memo(cache, i, "progress", owner:CraftGatherCounterText(row.have, row.need))
                memo(cache, i, "via", owner:CraftGatherViaText(row))
                memo(cache, i, "note", row.note)
                memo(cache, i, "status", owner:CraftGatherStatusText(row))
                self.index[i] = i
            end
            for i = #self.rows + 1, #self.index do self.index[i] = nil end
            -- No figure column and no fitted age here: only the badge's width moves.
            self.columns = owner:CraftListColumns(GATHER_COLUMNS, true, cache, #self.rows,
                owner:CraftBadgeWidth(said))
            return true
        end

        function provider:RowAtOrdinal(i) return self.rows[tonumber(i) or 0] end

        function provider:RowFor(key)
            for i = 1, #self.rows do
                if self.rows[i].key == key then return self.rows[i] end
            end
            return nil
        end

        installLookups(provider)
        return provider
    end

    --- The tick control's caption and its greyed state. A control that greys without
    --- saying why is the silence invariant 9 forbids, so the reason travels with it.
    paintGatherTick = function(self, rows, selected)
        local button = view.gatherTick
        if button == nil then return false end
        local row = nil
        if selected ~= nil then
            for i = 1, #rows do
                if rows[i].key == selected then row = rows[i] end
            end
        end
        -- The sentence beside the control (spec section 3.6's "select a row to tick it
        -- off."): why it is greyed while nothing is selected, and the refused row's own
        -- reason where the row the player picked is one the choke refused — the Status
        -- cell carries only the word.
        local because = nil
        if row == nil then
            button:SetKey("CRAFT_GATHER_MARK_DONE", "Mark done")
            button:SetReason("CRAFT_GATHER_NO_SELECTION", "Select a row to tick it off.")
            because = self:CraftGatherCaption("NONE")
        else
            button:SetReason(nil)
            if self:CraftGatherTicked(row.key) then
                button:SetKey("CRAFT_GATHER_MARK_UNDONE", "Clear tick")
            else
                button:SetKey("CRAFT_GATHER_MARK_DONE", "Mark done")
            end
            if row.status == "blocked" then because = self:CraftBlockedText(row.reason) end
        end
        local bar = view.gatherReason
        if bar ~= nil and callable(bar.SetContext) then
            bar:SetContext({ noteResolver = because ~= nil and function() return because end
                or nil })
        end
        return true
    end

    --- Select (or deselect, with nil) a gather row, and repaint.
    function BBB:SelectCraftGatherRow(key)
        self:SetCraftGatherSelected(key, self:CraftPlanSequence())
        if not view.fromList then view.reveal.gather = true end
        self:RefreshCraftingSection()
        return true
    end

    --- Tick the selected gather row off, or clear a tick already on it. The whole of
    --- what this does is flip a session flag and repaint: no client call, no arm, no
    --- durable state. The receipt evidence follows from the repaint, like every other
    --- observation this file makes.
    function BBB:ToggleCraftGatherRow()
        local sequence = self:CraftPlanSequence()
        if sequence == nil then return false end
        local key = self:CraftGatherSelected(sequence)
        if key == nil then return false end
        self:SetCraftGatherTicked(key, not self:CraftGatherTicked(key))
        self:RefreshCraftingSection()
        return true
    end

    --- The state the Gather tab last painted, or nil where it has never been opened.
    function BBB:CraftGatherRenderedState() return view.gatherState end

end

-- ── The Recipes tab: what this character knows, and what it costs ───────────
--
-- Every recipe this CHARACTER knows — CraftQueue.lua's `craftKnown` index, captured
-- whenever a profession window opens — plus the window open right now, each with its
-- bill of materials (`CraftSchematics.lua`'s account-wide store, or the live window's
-- own reading), how many the bags make, and what one craft costs and earns. It is the
-- tab the section opens on while the queue is empty, and it works with no plan, no
-- helper and every consent lane off: nothing here is an upload collector's.
--
-- ── THE FOUR PROPERTIES ─────────────────────────────────────────────────────
--
--   1. FIGURES THROUGH CRAFTQUEUE.LUA ONLY, AND ONLY FOR KNOWN RECIPES. The row
--      record's money (`row.math`) is `BBB:CraftRowMath` over the row's own
--      materials and product, one memo per paint. No figure renders where the
--      paint's memo is not usable (no source open, or one closed mid-paint).
--
--   2. READINESS IS COUNTED AGAINST THE CARRIED POOL, AND STORED STOCK IS A
--      PREREQUISITE ROW. Spec 05 section 6.5 step 10: a craft consumes what is in
--      the player's bags, so that is the only pool `have` and "can make" count.
--      The same character's bank becomes a `withdraw` row naming the location, and
--      another character's stock a `retrieve` row naming the holder.
--
--   3. THE EMPTY STATE IS A SENTENCE. The client publishes no recipe list at all
--      until a profession window has been opened once, so a first-run player is
--      told the one thing they can act on rather than shown an empty well.
--
--   4. "SHOP THIS" WRITES THE PLAYER'S OWN LIST AND NOTHING ELSE. It puts what the
--      chosen quantity is short of on the crafting menu's shopping list
--      (`BBB:CraftShopShortfall`, ShoppingLists.lua) and opens the Shopping
--      section. It issues no auction-house query and spends no hardware event.
--
-- THE STORE IS READ ONLY WHILE THIS TAB IS ON SCREEN. The queue and the Gather tab
-- are read on every paint because both owe receipt evidence; this one emits NOTHING,
-- so a store walk behind a tab nobody is looking at is pure cost.

-- Two states, and neither is a blank well.
local BOM_STATES = { "no-recipes", "listing" }
BBB.CRAFT_BOM_STATES = BOM_STATES

-- A TABLE (spec 2026-09-22 section 2.2): the recipe names the row and takes the width
-- the others leave. Narrow, the list gives up the shortfall sentence first (the
-- detail pane spells out every material), then the have/need counter, the cost and
-- the made count, and keeps the profit: a crafter choosing what to make needs the
-- recipe and what it earns. The price AGE goes last of all, after the profit it
-- describes (it shares the profit's priority and sits before it, and the list drops
-- the later of two equals first), because a figure never stands without its source and
-- age. Money columns take the measured money width (UI.MoneyColumnWidth).
--
-- EVERY COLUMN SORTS (UI.List's default), and each by what it shows: the money columns
-- by their copper and the counts by their number (`COUNT_SORT`), a row with no figure
-- last whichever way — so a crafter ranks the list by profit, cost or how many the
-- bags make with one click on the header. The PROFESSION names the window a recipe is
-- made in: the list's own order groups by it (the open window's first), the chooser
-- beside the tabs narrows to one (`chooser`), and the search matches it. It goes after
-- the shortfall sentence when the width runs out: the grouping and the chooser still
-- say it.
local BOM_COLUMNS = {
    { key = "recipe", titleId = "RECIPE", flex = true, min = 150, cell = "text",
        sortable = true },
    { key = "profession", titleKey = "CRAFT_COL_PROFESSION", titleFallback = "Profession",
        width = 104, cell = "text", priority = 6 },
    { key = "short", titleId = "BECAUSE", width = 150, cell = "text", priority = 7 },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age", width = 132,
        cell = "text", priority = 2, color = "text.mid" },
    { key = "profit", titleKey = "CRAFT_COL_PROFIT", titleFallback = "Profit",
        cell = "money", priority = 2 },
    { key = "cost", titleKey = "CRAFT_COL_COST", titleFallback = "Cost",
        cell = "money", priority = 4 },
    { key = "makes", titleId = "MAKE", width = 56, cell = "num", justify = "RIGHT",
        priority = 3 },
    { key = "mats", titleId = "HAVE_MATS", width = 92, cell = "text", justify = "RIGHT",
        priority = 5 },
}
BBB.CRAFT_BOM_COLUMNS = BOM_COLUMNS
BOM_COLUMNS.figureKeys = { age = true, profit = true, cost = true }
-- The columns sized to what they hold: the price age on every paint, and the
-- shortfall sentence only on a paint that drew no figure, into the room the figure
-- columns left. Beside them a wider sentence is the column the list drops first
-- (priority 7), so there it keeps its declared width and cuts its sentence.
BOM_COLUMNS.fitKeys = { age = true }
BOM_COLUMNS.fitBareKeys = { short = true }

-- The tab's captions. BOTH spellings are needed and neither is redundant: the widget
-- resolves a (key, fallback) pair at call time and `test_locales.lua`'s scanner reads
-- resolver ARGUMENTS only, so a key with only the setter spelling would ship orphaned
-- with its fallback never compared against the shipped value.
local BOM_CAPTION = {
    SHOP = function() return label("CRAFT_BOM_SHOP", "Shop this") end,
    NONE = function()
        return label("CRAFT_RECIPE_SHOP_NONE", "select a recipe that is short of something.")
    end,
    QUEUE = function() return label("CRAFT_RECIPE_QUEUE", "Queue") end,
    QUEUE_NONE = function()
        return label("CRAFT_RECIPE_QUEUE_NONE", "select a recipe to queue it.")
    end,
    -- The local craft lane's own sentence.
    CRAFT_NONE = function()
        return label("CRAFT_BOM_CRAFT_NONE",
            "select a recipe the game listed the materials for.")
    end,
}

--- The caption a control on the Recipes tab carries, or nil for an id this build
--- does not ship. nil rather than the id, for the reason `UI.ColumnLabel` gives.
function BBB:CraftBomCaption(id)
    local entry = type(id) == "string" and BOM_CAPTION[id] or nil
    if not entry then return nil end
    return entry()
end

-- ── The prerequisite vocabulary ─────────────────────────────────────────────
--
-- Three CLOSED sets, and each is a different claim about one location:
--
--   WITHDRAW    this character's own stores, reachable by walking to them
--   SHARED      account-wide stores, counted ONCE whichever character's record
--               observed them — a warband bank four alts have each seen is one
--               warband bank, and summing four readings would invent stock
--   RETRIEVE    another character's stores, which reach this character only
--               through the mail
--
-- `equipped`, `auctions` and `unknown` are in none of them on purpose: worn gear
-- is not stock a craft can consume, a posted auction is not a place to fetch
-- from, and `unknown` is a capture OUTCOME rather than a location. Spec 05
-- section 6.5 step 10's own list. ESC-04 is why the guild bank appears here while its
-- CONTENTS are never collected — the vocabulary stays whole so a later lane that
-- collects them needs no new word — and the mailbox is the case that proved it: the
-- owner reversed that half of the ruling on 2026-09-25, Locations.lua's `mail` block
-- now carries Mail.lua's reading, and these rows name it without a line changing.
local LOCATIONS = {
    WITHDRAW = { bank = true, reagent_bank = true, mail = true },
    SHARED = { warband_bank = true, guild_bank = true },
    RETRIEVE = { bags = true, bank = true, reagent_bank = true, mail = true },
}

-- The two coverage verdicts that may carry rows at all. A `not_observed`,
-- `unsupported` or `disabled` block holds no reading, and treating its empty row
-- list as "you have none there" is the inverted claim Wave 3's four-valued
-- coverage exists to prevent.
LOCATIONS.OBSERVING = { observed = true, partial = true }

LOCATIONS.TEXT = {
    bags = function() return label("CRAFT_BOM_LOC_BAGS", "bags") end,
    bank = function() return label("CRAFT_BOM_LOC_BANK", "bank") end,
    reagent_bank = function()
        return label("CRAFT_BOM_LOC_REAGENT_BANK", "reagent bank")
    end,
    warband_bank = function()
        return label("CRAFT_BOM_LOC_WARBAND_BANK", "warband bank")
    end,
    mail = function() return label("CRAFT_BOM_LOC_MAIL", "mailbox") end,
    guild_bank = function() return label("CRAFT_BOM_LOC_GUILD_BANK", "guild bank") end,
}

-- One recipe's detail pane is bounded, and so is the prerequisite list under one
-- material: an account with twenty alts holding one reagent is twenty rows nobody
-- reads, and the largest holdings are the ones worth naming.
local DETAIL = {
    ROWS = 8,
    MAX_PREREQ_ROWS = 6,
    TITLE_HEIGHT = 20,
    LINE_HEIGHT = 16,
    STEPPER_HEIGHT = 24,
    FIGURE_ROWS = 4,
    NEED_LINES = 6,
}

-- ── The live window (CraftQueue.lua's walk) ─────────────────────────────────
--
-- The paged read of the open profession window moved to CraftQueue.lua with the
-- known-recipe index it feeds (`BBB:CraftEnsureLive`): ONE walk per window, one
-- bounded window per frame, the section repainted once when it ends. Read here
-- through the published accessors, feature-detected, so a build without the model
-- still lists what the store holds.
local function liveRows(self)
    if not callable(self.CraftEnsureLive) then return nil, nil end
    local ok, rows = pcall(self.CraftEnsureLive, self)
    if not ok then return nil, nil end
    local line = callable(self.CraftLiveLine) and select(2, pcall(self.CraftLiveLine, self))
        or nil
    return rows, line
end

-- The read family of a profession LINE as a window walked this session read it
-- (CraftQueue.lua), or nil. A stored row carries no family of its own, and the one
-- that matters — `craft`, the separate enchanting window — is a fact about the line:
-- the craft lane can only press where that line's window is open, and opening it is
-- what walks it, so the family is known wherever a press could be offered.
local function lineFamily(self, line)
    if type(line) ~= "string" or not callable(self.CraftLineFamily) then return nil end
    local ok, family = pcall(self.CraftLineFamily, self, line)
    if ok and type(family) == "string" then return family end
    return nil
end

-- ── One row ─────────────────────────────────────────────────────────────────

--- One bill-of-materials row. Its FIGURES are not here: `row.math` is attached by the
--- paint that owns the price memo, so a row read outside a paint carries none.
---
--- An UNREADABLE material list costs its own row rather than the recipe. A row
--- whose reagents the client answered with names and no item ids — a slot whose
--- item link did not resolve — cannot be counted against a bag, and counting it as
--- zero would tell the player they own none of something they may be carrying a
--- stack of. It keeps its row, its name and its honest sentence instead.
local function bomRecord(key, source, carried, line)
    local row = {
        key = key,
        outputItemId = tonumber(source.resultItemId),
        outputQty = tonumber(source.resultQty),
        -- A product the game named with no made count (CraftSchematics.lua's walk says
        -- so of a live row; a stored row's empty count means the same): costed, and
        -- never valued as one — a five-flask recipe valued as one showed a wrong profit.
        qtyUnknown = source.qtyUnknown == true
            or (tonumber(source.resultItemId) ~= nil and tonumber(source.resultQty) == nil),
        clientName = professionName(source.name),
        spellId = tonumber(key:match("^s:(%d+)$")),
        -- The two facts a LOCAL craft needs and a stored row cannot carry: the
        -- profession whose window published this row, and the client's own list
        -- INDEX. `DoTradeSkill` addresses an index and the packed store
        -- deliberately holds none (spec 05 §5.2's ASCII key grammar), so a row read
        -- out of the store starts the write lane's bounded re-resolution from
        -- nothing rather than from a seat that belonged to another session.
        line = line,
        index = line and tonumber(source.index) or nil,
        -- WHICH of the client's lists published the row, where the live window
        -- says (`CaptureCraftSchematics`: modern, legacy or craft). A `craft` row is
        -- the separate enchanting window's, which this lane cannot craft from: the
        -- legacy write addresses the trade-skill list, and the Craft API's own write is
        -- display-only (spec 05 section 9.7). A stored row carries none.
        family = line and source.family or nil,
        -- What the recipe MAKES, where the walk classified it (CraftSchematics.lua's
        -- `legacyProduces`): a "target" row is an enchant cast on gear chosen after
        -- it, which no craft press can make. The store never holds one.
        produces = source.produces,
        reagents = {},
        need = 0, met = 0, short = 0,
        readable = true,
    }
    local list = type(source.reagents) == "table" and source.reagents or {}
    if #list == 0 then row.readable = false end
    local makes = nil
    for index = 1, #list do
        local entry = list[index]
        local itemId = type(entry) == "table" and tonumber(entry.itemId) or nil
        local qty = type(entry) == "table" and tonumber(entry.qty) or nil
        if itemId == nil or qty == nil or qty <= 0 then
            row.readable = false
        else
            local itemKey = ("i:%d"):format(itemId)
            local have = carriedFor(carried, itemKey)
            -- A QUALITY slot takes any of its tiers, so every tier the player
            -- carries counts toward it (CraftSchematics.lua keeps them as
            -- `alternatives`). Counting the first tier alone is what called a player
            -- holding rank 3 herbs short of rank 1 ones.
            local alternatives = type(entry.alternatives) == "table" and entry.alternatives or {}
            local tiers = nil
            for tier = 1, #alternatives do
                local other = tonumber(alternatives[tier])
                if other ~= nil then
                    have = have + carriedFor(carried, ("i:%d"):format(other))
                    tiers = tiers or {}
                    tiers[#tiers + 1] = other
                end
            end
            local missing = qty - have
            if missing < 0 then missing = 0 end
            row.reagents[#row.reagents + 1] = {
                itemKey = itemKey, itemId = itemId, need = qty, have = have,
                missing = missing, name = professionName(entry.name),
                alternatives = tiers,
            }
            row.need = row.need + 1
            if missing == 0 then
                row.met = row.met + 1
            else
                row.short = row.short + 1
            end
            local possible = math.floor(have / qty)
            if makes == nil or possible < makes then makes = possible end
        end
    end
    if not row.readable then
        -- Nothing counted, so nothing is claimed: no counters, and no made count.
        row.reagents = {}
        row.need, row.met, row.short = 0, 0, 0
        row.makes = nil
    else
        row.makes = makes or 0
    end
    return row
end

-- One recipe as the section reads it, from the live window where it was seen (newer,
-- and carrying the client's own name) and the store behind it.
--
-- The STORE is the fallback, not the loser. A live row the client answered with
-- names and no item ids — a reagent link that did not resolve — is uncountable, and a
-- stored row under the same key was countable when it was written. So the stored
-- materials stand and the live NAME and identity ride on them, rather than a fresher
-- reading downgrading a row that worked.
local function recipeRecord(key, liveRow, liveLine, held, carried)
    local row = nil
    if type(liveRow) == "table" then row = bomRecord(key, liveRow, carried, liveLine) end
    if type(held) == "table" and (row == nil or not row.readable) then
        local stored = bomRecord(key, held, carried, nil)
        if stored.readable or row == nil then
            if row ~= nil then
                -- The live reading's IDENTITY rides across too, not only its name:
                -- this row IS in a window the player has shown, and the local lane's
                -- own condition re-reads it there.
                stored.clientName = row.clientName
                stored.line, stored.index = row.line, row.index
                stored.family = row.family
                stored.produces = row.produces
            end
            row = stored
        end
    end
    return row
end

-- The price math input for one row: its materials per craft and its product.
local function mathInput(row)
    local reagents = {}
    for index = 1, #(row.reagents or {}) do
        local entry = row.reagents[index]
        reagents[index] = { itemId = entry.itemId, qty = entry.perCraft or entry.need,
            alternatives = entry.alternatives, optional = entry.optional }
    end
    -- An unknown made count leaves the product out of the input, as
    -- `CraftMathForRecord` does for the overlay: cost only, never a value.
    return { reagents = reagents, outputItemId = not row.qtyUnknown and row.outputItemId or nil,
        outputQty = row.outputQty or row.outputQtyPerCraft }
end

-- Attach one paint's figures to a row: `row.math` (CraftQueue.lua's arithmetic) and
-- the figure fields the list binds. A row the client could not count carries none.
local function attachMath(self, row, memo)
    if memo == nil or not callable(self.CraftRowMath) or not row.readable then return end
    local input = mathInput(row)
    -- AN ENCHANT HAS NOTHING TO SELL. A Retail schematic types one while its output
    -- names the vellum scroll, and the walk leaves such a row unclassified (it stays
    -- in the schematic store), so the row is asked the question its press stands down
    -- on (`CraftRowTargetBound`, condition 7): cost only, as the profession-window
    -- overlay prices the same recipe.
    if input.outputItemId ~= nil and row.produces ~= "item" and row.family ~= "legacy"
        and row.family ~= "craft" and self:CraftRowTargetBound(row) then
        input.outputItemId = nil
    end
    local ok, result = pcall(self.CraftRowMath, self, input, memo)
    if ok and type(result) == "table" then
        row.math = result
        row.cost = result.cost
        row.profit = result.profit
    end
end

--- When one figure's price was seen: the merchant's visit for a vendor price, else
--- its quote's observation stamp (a market figure's own, where the quote has one).
--- nil where the figure carries none. Two figures with one stamp are one age, whatever
--- their words read at the moment: the profession-window block tells its age lines
--- apart by it (`Block:SetDetail`, CraftOverlay.lua).
function BBB:CraftFigureStamp(figure)
    if type(figure) ~= "table" then return nil end
    local at = figure.basis == "vendor" and figure.at
        or (type(figure.quote) == "table"
            and (figure.basis == "market" and figure.quote.marketAsOf or figure.quote.asOf))
        or nil
    return tonumber(at)
end

-- The figure a row's age cell names: the OLDEST figure it was computed from, which
-- is the one a player should judge the row's freshness by.
local function oldestFigure(sums)
    if type(sums) ~= "table" then return nil end
    local oldest, oldestAt = nil, nil
    local function consider(figure)
        if type(figure) ~= "table" then return end
        local at = BBB:CraftFigureStamp(figure)
        if oldest == nil or (at ~= nil and (oldestAt == nil or at < oldestAt)) then
            oldest, oldestAt = figure, at
        end
    end
    for _, part in ipairs(sums.parts or {}) do consider(part.figure) end
    consider(sums.valueFigure)
    return oldest
end

-- A list cell's source and age for one figure, in the TOOLTIP'S OWN WORDS
-- (`BBB:PriceAgeText`, through `BBB:CraftFigureText`), so a list, the pane beside it
-- and the tooltip say one thing about one price: "updated 30m ago" for a finite
-- delivery, "last scanned" for WoW Forever's continuous source, "your scan" for the
-- player's own sweep, the guildmate's or groupmate's name for their scan, "vendor" for
-- a merchant's price. The list used to say "delivered" of a price the pane beside it
-- said was "last scanned", which is the disagreement F3 exists to end.
--
-- SHORTENED, NOT REWORDED. The pane's sentences run wider than a list column — the
-- continuous one counts seconds ("last scanned 16 m 0 s ago"), the sweep's reads "from
-- your scan · updated 3h ago", a merchant's "vendor · seen 3h ago", and a translated
-- client's are longer still — so a cell keeps the source's word over the list's own
-- age ladder (`BBB:ScanAgeText`): "last scanned 16m ago", "your scan · 3h ago",
-- "Seller's scan · 20m ago", "vendor · 3h ago", "updated 30m ago". Each form is its own
-- key, so a translation picks the short spelling of the tooltip's word that fits a
-- column. A figure whose age the pane cannot state has none in the list either.
local function shortAgeText(self, figure)
    if type(figure) ~= "table" then return nil end
    local whole = self:CraftFigureText(figure, true)
    if whole == nil then return nil end
    local at, form
    if figure.basis == "vendor" then
        at, form = tonumber(figure.at), "vendor"
    else
        local quote = type(figure.quote) == "table" and figure.quote or nil
        if quote == nil then return whole end
        local market = figure.basis == "market"
        local source = market and quote.marketSource or quote.source
        at = tonumber(market and quote.marketAsOf or quote.asOf)
        if not market and (source == "scan"
            or (source == "continuous" and quote.fromScan == true)) then
            form = "scan"
        elseif not market and source == "peer" then
            form = "peer"
        elseif source == "continuous" then
            form = "continuous"
        elseif source == "delivered" then
            form = "delivered"
        else
            return whole
        end
    end
    if at == nil or at <= 0 or not callable(self.ScanAgeText) then return whole end
    local ok, age = pcall(self.ScanAgeText, self, at)
    if not ok or type(age) ~= "string" or age == "" then return whole end
    if form == "vendor" then
        return BBB.FormatLabel("CRAFT_AGE_VENDOR", "vendor · %s", age)
    elseif form == "peer" then
        local from = type(figure.quote.peerFrom) == "string"
            and BBB.SafeEcho(figure.quote.peerFrom, 48) or ""
        if from == "" then return whole end
        return BBB.FormatLabel("CRAFT_AGE_PEER", "%s's scan · %s", from, age)
    elseif form == "scan" then
        return BBB.FormatLabel("CRAFT_AGE_SCAN", "your scan · %s", age)
    elseif form == "continuous" then
        return BBB.FormatLabel("CRAFT_AGE_LAST_SCANNED", "last scanned %s", age)
    end
    return BBB.FormatLabel("CRAFT_AGE_UPDATED", "updated %s", age)
end

--- The source and age of one figure, short, for a list cell ("updated 30m ago").
function BBB:CraftFigureAgeText(figure)
    return shortAgeText(self, figure)
end

--- The source and age of the oldest figure behind a row, short, for a list cell.
function BBB:CraftRowAgeText(row)
    if type(row) ~= "table" or not row.figures then return nil end
    return shortAgeText(self, oldestFigure(row.math))
end

-- The keys this character knows, as a lookup, and each key's line.
local function knownLookup(self)
    local known = {}
    if not callable(self.CraftKnownRecipes) then return known end
    local ok, list = pcall(self.CraftKnownRecipes, self)
    if not ok or type(list) ~= "table" then return known end
    for _, entry in ipairs(list) do
        if type(entry) == "table" and type(entry.key) == "string" then
            known[entry.key] = entry.line or true
        end
    end
    return known
end

-- Every recipe this character knows, plus the window open right now, in a total
-- order.
--
-- The STORE is the durable half — bounded by `PROFESSIONS_MAX_OBSERVED_SCHEMATICS`,
-- account-wide, and written by whichever character last opened a window — so a
-- stored schematic is listed only for a key THIS character's index names: the store
-- holds an alt's recipes too, and a Craft press over a recipe this character does
-- not know could only stop. The LIVE window is the fresh half: it wins on a key
-- collision (it is newer, and carries the client's own recipe NAME, which the packed
-- store deliberately does not), and it carries the rows the store may not hold at
-- all — the name-tier rows and the separate Craft API's target-bound entries.
--
-- `carried` is a `BBB:CraftCarried()` reading; the walk happens here when absent.
-- `memo` is the paint's price memo, or nil for a read that wants no figures.
function BBB:CraftBomRows(carried, memo)
    if type(carried) ~= "table" then carried = self:CraftCarried() end
    local known = knownLookup(self)
    local held, fresh, order = {}, {}, {}
    if callable(self.CraftSchematicStore) then
        local ok, store = pcall(self.CraftSchematicStore, self)
        if ok and type(store) == "table" and type(store.rows) == "table" then
            for key, decoded in pairs(store.rows) do
                if type(key) == "string" and type(decoded) == "table" and known[key] then
                    held[key] = decoded
                    order[#order + 1] = key
                end
            end
        end
    end
    local live, liveLine = liveRows(self)
    if type(live) == "table" then
        for index = 1, #live do
            local entry = live[index]
            local key = type(entry) == "table" and entry.key or nil
            if type(key) == "string" then
                if held[key] == nil and fresh[key] == nil then
                    order[#order + 1] = key
                end
                fresh[key] = entry
            end
        end
    end

    local rows = {}
    for index = 1, #order do
        local key = order[index]
        local row = recipeRecord(key, fresh[key], fresh[key] and liveLine or nil, held[key],
            carried)
        if row ~= nil then
            -- The profession the recipe belongs to, for a row the live window did not
            -- name: the index the character's own window wrote.
            if row.line == nil and type(known[key]) == "string" then
                row.knownLine = known[key]
            end
            if row.family == nil then row.family = lineFamily(self, row.line or row.knownLine) end
            row.profession = professionName(row.line) or professionName(row.knownLine)
            attachMath(self, row, memo)
            rows[#rows + 1] = row
        end
        held[key], fresh[key] = nil, nil
    end
    -- The figures stand or fall together (CraftQueue.lua's memo rule).
    local usable = memo ~= nil and callable(self.CraftQuotesUsable)
        and self:CraftQuotesUsable(memo) or false
    for index = 1, #rows do rows[index].figures = usable end
    -- `pairs` over the store answers in no order at all, so the sort has to be TOTAL
    -- or the list reshuffles itself between two paints of the same data. GROUPED BY
    -- PROFESSION first — the window open right now first, then the rest by name, the
    -- queue's own rule — so a character with two professions reads each as one run
    -- rather than both interleaved. Inside a profession, what the player wants first is
    -- what they can make now, then what is closest to it; the key is unique, so it is
    -- the final tie-break and the order is total.
    local open = openProfession()
    table.sort(rows, function(a, b)
        local ap, bp = a.profession or "", b.profession or ""
        if ap ~= bp then
            local aOpen, bOpen = open ~= nil and ap == open, open ~= nil and bp == open
            if aOpen ~= bOpen then return aOpen end
            return ap < bp
        end
        local am = a.makes or -1
        local bm = b.makes or -1
        if am ~= bm then return am > bm end
        if a.short ~= b.short then return a.short < b.short end
        return a.key < b.key
    end)
    return rows
end

--- The tab's state, plus the two numbers its sentences need.
function BBB:CraftBomState(rows)
    rows = rows or self:CraftBomRows()
    local total = rows and #rows or 0
    if total == 0 then return "no-recipes", 0, 0 end
    local makeable = 0
    for index = 1, total do
        if (rows[index].makes or 0) > 0 then makeable = makeable + 1 end
    end
    return "listing", total, makeable
end

--- The sentence a state renders into the section's banner.
function BBB:CraftBomStateText(state, total)
    if state == "no-recipes" then
        -- The last capture refused because the game said the open window is another
        -- player's book (CraftQueue.lua's record): say so, rather than ask for a click
        -- that cannot help where that answer misfires over the player's own book.
        local okRefusal, refusal = false, nil
        if callable(self.CraftCaptureRefusal) then
            okRefusal, refusal = pcall(self.CraftCaptureRefusal, self)
        end
        if okRefusal and type(refusal) == "table" then
            return label("CRAFT_BOM_EMPTY_FOREIGN",
                "The game marked the open profession window as another player's, so its"
                    .. " recipes were not listed.")
        end
        -- WoW Forever, asked at call time: its Professions key opens an OVERVIEW that
        -- lists no recipe and fires no profession event, and the recipes appear only
        -- once the player clicks one, so its empty state names that click. (Inline, not
        -- a helper: this file's main chunk is at Lua's 200-local ceiling.)
        local ok, version = false, nil
        if callable(self.GetGameVersion) then ok, version = pcall(self.GetGameVersion, self) end
        if ok and version == "forever" then
            return label("CRAFT_BOM_EMPTY_FOREVER",
                "In the Professions window, click one of your professions once to list its"
                    .. " recipes here.")
        end
        return label("CRAFT_BOM_EMPTY",
            "Open one of your professions once to list its recipes here.")
    elseif state == "listing" then
        -- One key per count form: "1 recipes" is the English a one-form key wrote.
        local count = tonumber(total) or 0
        if count == 1 then
            return BBB.FormatLabel("CRAFT_BOM_LISTING_ONE",
                "%d recipe seen in your profession windows.", count)
        end
        return BBB.FormatLabel("CRAFT_BOM_LISTING",
            "%d recipes seen in your profession windows.", count)
    end
    return nil
end

--- The counts while the Recipes tab is on screen, on the title row: never money.
function BBB:CraftBomFooterText(total, makeable)
    local count = tonumber(total) or 0
    if count == 1 then
        return BBB.FormatLabel("CRAFT_BOM_FOOTER_ONE", "%d recipe · %d you can make",
            count, tonumber(makeable) or 0)
    end
    return BBB.FormatLabel("CRAFT_BOM_FOOTER", "%d recipes · %d you can make",
        count, tonumber(makeable) or 0)
end

--- The sentence the banner adds while no market source is open for this realm: what
--- to do in game, never where else to look, chosen by why (`CraftNoFiguresCause`).
--- One sentence per cause, each saying what is true; "scan the auction house" only
--- where a scan can price something.
function BBB:CraftNoFiguresText(cause)
    if cause == nil and callable(self.CraftNoFiguresCause) then
        local ok, word = pcall(self.CraftNoFiguresCause, self)
        if ok then cause = word end
    end
    if cause == "off" then
        return label("CRAFT_NO_PRICES_OFF",
            "Prices are switched off in the addon; counts and materials still work.")
    elseif cause == "no_pool" then
        return label("CRAFT_NO_PRICES_NO_POOL",
            "This realm has no market prices; counts and materials still work.")
    elseif cause == "no_scan" then
        return label("CRAFT_NO_PRICES_NO_SCAN",
            "No market prices yet; counts and materials still work.")
    end
    return label("CRAFT_NO_PRICES",
        "No market prices here yet. Scan the auction house to see costs and profit.")
end

--- A material's rendered name: the client's own word for it where the live
--- window answered one, and the item-cache ladder behind that.
function BBB:CraftBomReagentName(entry)
    if type(entry) ~= "table" then return "" end
    local named = professionName(entry.name)
    if named then return named end
    return self:CraftReagentName(entry)
end

--- The Recipe cell's string. The client's OWN recipe name where the live
--- window answered one, then the queue's ladder — never a server string, because this
--- surface never sees one.
function BBB:CraftBomRecipeName(row)
    if type(row) ~= "table" then return nil end
    local named = professionName(row.clientName)
    if named then return named end
    return self:CraftRecipeName(row)
end

--- The have/need counter cell, or nil where the materials could not be read.
function BBB:CraftBomMatsText(row)
    if type(row) ~= "table" or not row.readable then return nil end
    return ("%d/%d"):format(row.met, row.need)
end

--- The Because cell: what one cast is still short, item by item, or the ready
--- word. `ready` is CONSUMED from the queue's own vocabulary rather than
--- translated a second time — one word, one sentence, both tabs.
function BBB:CraftBomShortText(row)
    if type(row) ~= "table" then return nil end
    if not row.readable then
        return label("CRAFT_BOM_MATS_UNREADABLE",
            "the game did not list what this takes.")
    end
    if row.short == 0 then return self:CraftRowStatusText("ready") end
    local parts = {}
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if entry.missing > 0 then
            parts[#parts + 1] = BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s",
                entry.missing, self:CraftBomReagentName(entry))
        end
    end
    return BBB.FormatLabel("CRAFT_BOM_SHORT", "Short %s", table.concat(parts, ", "))
end

-- ── The prerequisite rows ───────────────────────────────────────────────────

--- What one location block observed of each wanted item id, as `{[itemId] = qty}`.
--- A block with a non-observing verdict answers nothing at all rather than zero.
local function bomBlockQty(block, wanted, into)
    if type(block) ~= "table" or not LOCATIONS.OBSERVING[block.cov] then return false end
    local rows = type(block.rows) == "table" and block.rows or {}
    local any = false
    for index = 1, #rows do
        local entry = rows[index]
        -- The row is the writer's own `{itemId, variant, qty}` triple, and EVERY
        -- variant of the id counts: a bare `i:<id>` names the item however the
        -- client suffixed the stack, which is the same reading the carried walk's
        -- `byId` map takes.
        local itemId = type(entry) == "table" and tonumber(entry[1]) or nil
        if itemId ~= nil and wanted[itemId] then
            into[itemId] = (into[itemId] or 0) + (tonumber(entry[3]) or 0)
            any = true
        end
    end
    return any
end

--- Where else on this account each WANTED material is, as `{[itemId] = rows}`.
---
--- ONE walk of the location store for the whole detail pane, never one per
--- material: the store is twenty characters wide and three thousand keys deep per
--- character, so asking it eight separate questions is eight full walks for one
--- selected recipe. `uncapped` keeps every holding (the Materials tab sums them);
--- the detail pane keeps the largest few.
---
--- Read from `Locations.lua`'s own SavedVariables record, which is why this
--- degrades to an empty answer rather than to a wrong one on a client with no
--- character lane (plain Era, Hardcore) and on an account that has never
--- consented to the characters lane. An absent reading is not a claim that
--- the player owns none.
local function bomPositions(self, wanted, uncapped)
    local found = {}
    if not callable(self.GlobalTable) then return found end
    local ok, stored = pcall(self.GlobalTable, self, "locations")
    if not ok or type(stored) ~= "table" then return found end

    local own = nil
    if callable(self.GetCharacterKey) then
        local read, key = pcall(self.GetCharacterKey, self)
        if read then own = key end
    end

    -- WHO CAN MAIL THIS CHARACTER. Another character's stock reaches this one only
    -- through the mail, and the mail reaches only a character on the same realm of the
    -- same region, of the same faction — MailAdapter.lua's own recipient rule, a
    -- faction the account's registry never recorded counting as a match there too.
    -- Stock an alt holds on another realm, or on the other faction, cannot be fetched,
    -- so it is neither a `retrieve` row nor a holding that makes a material less
    -- short: counting it had "Shop missing" buy less than the craft needs.
    local ownRealm = type(own) == "string" and own:match("^([^/]+/[^/]+)/") or nil
    local characters = nil
    do
        local read, chars = pcall(self.GlobalTable, self, "characters")
        if read and type(chars) == "table" then characters = chars end
    end
    local ownFaction = nil
    if callable(self.GetUploadFaction) then
        local read, faction = pcall(self.GetUploadFaction, self)
        if read and type(faction) == "string" and faction ~= "" then ownFaction = faction end
    end
    local function mailable(key)
        if ownRealm == nil or type(key) ~= "string" then return false end
        if key:match("^([^/]+/[^/]+)/") ~= ownRealm then return false end
        local entry = characters and characters[key] or nil
        local faction = type(entry) == "table" and entry.faction or nil
        if ownFaction ~= nil and type(faction) == "string" and faction ~= ownFaction then
            return false
        end
        return true
    end

    local function add(itemId, entry)
        local list = found[itemId]
        if list == nil then
            list = {}
            found[itemId] = list
        end
        list[#list + 1] = entry
    end

    -- ONE account-wide store per location and scope, whoever looked at it, holding
    -- what its NEWEST reading saw. Every character's record keeps its own reading of
    -- the one container, taken at that character's last visit, so the largest of
    -- them is as likely an alt's week-old count of stock since withdrawn — counted
    -- again in the bags that now carry it, and "Shop missing" under-bought by it.
    -- Summing two readings of one bank would invent stock. A newer block that did
    -- not observe the container is no reading and replaces nothing.
    local shared = {}
    for key, record in pairs(stored) do
        if type(record) == "table" and type(record.blocks) == "table" then
            local identity = type(record.identity) == "table" and record.identity or {}
            local holder = professionName(identity.name)
            local mine = own ~= nil and key == own
            local reachable = not mine and holder ~= nil and mailable(key)
            for _, block in ipairs(record.blocks) do
                local where = type(block) == "table" and block.loc or nil
                if LOCATIONS.SHARED[where] then
                    if LOCATIONS.OBSERVING[block.cov] then
                        local scope = where .. "/" .. tostring(block.scope or "")
                        local at = tonumber(block.at) or tonumber(record.at) or 0
                        local newest = shared[scope]
                        if newest == nil or at > newest.at
                            or (at == newest.at
                                and tostring(key) > tostring(newest.key)) then
                            local seen = {}
                            bomBlockQty(block, wanted, seen)
                            shared[scope] = { at = at, key = key, where = where,
                                seen = seen }
                        end
                    end
                elseif (mine and LOCATIONS.WITHDRAW[where])
                    or (reachable and LOCATIONS.RETRIEVE[where]) then
                    local seen = {}
                    bomBlockQty(block, wanted, seen)
                    for itemId, qty in pairs(seen) do
                        if qty > 0 then
                            if mine then
                                add(itemId, { kind = "withdraw", location = where,
                                    qty = qty })
                            else
                                add(itemId, { kind = "retrieve", location = where,
                                    qty = qty, holder = holder })
                            end
                        end
                    end
                end
            end
        end
    end
    for _, reading in pairs(shared) do
        for itemId, qty in pairs(reading.seen) do
            if qty > 0 then
                add(itemId, { kind = "withdraw", location = reading.where, qty = qty })
            end
        end
    end

    -- What the player can reach on their own feet first, then the biggest holding,
    -- then a total tie-break so two paints of one account agree.
    for _, list in pairs(found) do
        table.sort(list, function(a, b)
            if a.kind ~= b.kind then return a.kind == "withdraw" end
            if a.qty ~= b.qty then return a.qty > b.qty end
            if a.location ~= b.location then return a.location < b.location end
            return tostring(a.holder) < tostring(b.holder)
        end)
        if not uncapped then
            for index = #list, DETAIL.MAX_PREREQ_ROWS + 1, -1 do list[index] = nil end
        end
    end
    return found
end

--- What this account holds of each wanted item OUTSIDE this character's bags, as
--- `{ [itemId] = { bank = n, alts = n } }`: `bank` is this character's own bank,
--- reagent bank and mailbox plus the account-wide stores, `alts` every other
--- character's. `wanted` is `{ [itemId] = true }`. One walk of the location store.
function BBB:CraftStoredCounts(wanted)
    local out = {}
    if type(wanted) ~= "table" then return out end
    for itemId, list in pairs(bomPositions(self, wanted, true)) do
        local held = { bank = 0, alts = 0 }
        for _, entry in ipairs(list) do
            if entry.kind == "withdraw" then
                held.bank = held.bank + (tonumber(entry.qty) or 0)
            else
                held.alts = held.alts + (tonumber(entry.qty) or 0)
            end
        end
        out[itemId] = held
    end
    return out
end

-- Where else on this account this one material is, as display rows: `withdraw`
-- for a store this character can walk to, `retrieve` for one only another
-- character can reach. `itemKey` is a canonical `i:<id>` or `i:<id>:<variant>`
-- key.
function BBB:CraftBomPrerequisites(itemKey)
    local itemId = tonumber(tostring(itemKey or ""):match("^i:(%d+)"))
    if itemId == nil then return {} end
    return bomPositions(self, { [itemId] = true })[itemId] or {}
end

--- One prerequisite row's sentence, naming the location and — where the stock
--- belongs to somebody else — the holder.
function BBB:CraftBomPrereqText(entry)
    if type(entry) ~= "table" then return nil end
    local resolver = LOCATIONS.TEXT[entry.location]
    local where = resolver and resolver() or nil
    if where == nil then return nil end
    if entry.kind == "retrieve" then
        return BBB.FormatLabel("CRAFT_BOM_RETRIEVE", "retrieve %d from %s's %s",
            tonumber(entry.qty) or 0, tostring(entry.holder), where)
    end
    return BBB.FormatLabel("CRAFT_BOM_WITHDRAW", "withdraw %d from your %s",
        tonumber(entry.qty) or 0, where)
end

-- The quantity the Recipes tab is set to (declared here, described with its setters
-- below): the detail pane counts every material against it.
local bomCraft

-- The detail pane's lines for one row at `qty` crafts, as `{ text, figure?, reagent? }`:
-- every material with what the bags hold against what `qty` crafts take and — where
-- this paint prices it — its figure for ONE of it, and under each one `qty` crafts are
-- short of, where else this account is holding it.
--
-- AT THE STEPPER'S QUANTITY, because "Queue" and "Shop this" beside it act on that
-- quantity: a pane that counted one craft read every material as covered at "make 3"
-- while "Shop this" stood ready to buy the shortfall of three.
local function detailEntries(self, row, qty)
    local lines = {}
    if type(row) ~= "table" then return lines end
    if not row.readable then
        lines[1] = { text = label("CRAFT_BOM_MATS_UNREADABLE",
            "the game did not list what this takes.") }
        return lines
    end
    local crafts = math.floor(tonumber(qty) or 1)
    if crafts < 1 then crafts = 1 end
    -- ONE walk of the location store for the whole pane: every short material is
    -- asked for at once, rather than the store being re-walked per reagent.
    local wanted, short = {}, false
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if entry.need * crafts > entry.have then
            wanted[entry.itemId] = true
            short = true
        end
    end
    local positions = short and bomPositions(self, wanted) or {}
    local parts = {}
    if row.figures and type(row.math) == "table" then
        for _, part in ipairs(row.math.parts or {}) do parts[part.itemId] = part.figure end
    end

    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        local need = entry.need * crafts
        lines[#lines + 1] = {
            text = BBB.FormatLabel("CRAFT_REAGENT_LINE", "%s  %d / %d",
                self:CraftBomReagentName(entry), entry.have, need),
            figure = parts[entry.itemId],
            reagent = true,
        }
        if need > entry.have then
            for _, prereq in ipairs(positions[entry.itemId] or {}) do
                local text = self:CraftBomPrereqText(prereq)
                if text ~= nil then lines[#lines + 1] = { text = text } end
            end
        end
    end
    return lines
end

--- The detail pane's lines for one row at the Recipes tab's quantity (or `qty`): every
--- material with what the bags hold against what that many crafts take, and under each
--- one that is short, where else this account is holding it.
function BBB:CraftBomDetailLines(row, qty)
    local out = {}
    for index, entry in ipairs(detailEntries(self, row, qty or bomCraft.qty)) do
        out[index] = entry.text
    end
    return out
end

-- ── The selection, the quantity and the hand-offs ───────────────────────────
--
-- Session-local and NOT keyed by a plan sequence, unlike the queue's and the
-- Gather tab's: this tab has no plan to be swept by, and its key is a schematic
-- key that outlives every plan the account will ever load.
local bomSelection = { key = nil }

-- One number, session-local, reset on every selection change: the quantity the
-- player is looking at — what "Queue" adds and what "Craft" asks for.
--
-- QUEUEING IS PLANNING, SO THE QUANTITY IS NOT BOUNDED BY THE BAGS: it runs to the
-- queue's own row bound (`CRAFT_QUEUE_MAX_QTY`). A CRAFT is bounded by the bags,
-- and the request says so — its cast limit is what the carried pool covers — so a
-- stepper at twelve over bags holding three makes three, and the line under it
-- says exactly that before the press.
bomCraft = { qty = 1 }

local function queueQtyMax()
    local n = tonumber(BBB.CRAFT_QUEUE_MAX_QTY)
    if n == nil or n ~= n or n < 1 or n ~= math.floor(n) then return 1000 end
    return n
end

function BBB:CraftBomSelected() return bomSelection.key end

function BBB:SetCraftBomSelected(key)
    if bomSelection.key ~= key then bomCraft.qty = 1 end
    bomSelection.key = key
    return true
end

--- How many casts the CARRIED pool allows for `row`, floored at one: the most one
--- Craft press may ask for (spec 05 §6.5 step 10: the carried pool is the only one a
--- craft consumes).
function BBB:CraftBomQtyCeiling(row)
    if type(row) ~= "table" then return 1 end
    local makes = tonumber(row.makes)
    if makes == nil or makes ~= makes or makes < 1 then return 1 end
    return math.floor(makes)
end

--- The quantity the Recipes tab is set to.
function BBB:CraftBomQty() return bomCraft.qty end

--- Set it, clamped to one and to the queue's row bound. Answers the value that
--- actually stands, so a caller renders what the surface holds rather than what it
--- asked for.
function BBB:SetCraftBomQty(value)
    local wanted = tonumber(value)
    if wanted == nil or wanted ~= wanted then return bomCraft.qty end
    wanted = math.floor(wanted)
    if wanted < 1 then wanted = 1 end
    local ceiling = queueQtyMax()
    if wanted > ceiling then wanted = ceiling end
    bomCraft.qty = wanted
    return bomCraft.qty
end

--- Step it by `delta`, through the same clamp.
function BBB:StepCraftBomQty(delta)
    return self:SetCraftBomQty(bomCraft.qty + (tonumber(delta) or 0))
end

-- How many ONE Craft press makes for `row` at quantity `qty`: the quantity, bounded
-- by what the bags cover and by this client's cast ceiling.
local function pressMakes(row, qty)
    local wanted = tonumber(qty) or bomCraft.qty
    if wanted < 1 then wanted = 1 end
    local bags = BBB:CraftBomQtyCeiling(row)
    local ceiling = tonumber(BBB.CRAFT_MAX_CASTS_PER_CONFIRM) or 1
    if ceiling < 1 then ceiling = 1 end
    local makes = wanted
    if bags < makes then makes = bags end
    if ceiling < makes then makes = ceiling end
    return math.floor(makes)
end

--- What ONE press actually makes, said out loud whenever it is less than what the
--- player asked for.
---
--- `BBB.CRAFT_MAX_CASTS_PER_CONFIRM` bounds a CONFIRMATION and nothing chains
--- (spec 05 §9.6 step 8), and the bags bound it too, so a stepper reading twelve over
--- a button that makes one would be the surface lying about what the click does.
function BBB:CraftBomCastText(row, qty)
    local wanted = tonumber(qty) or bomCraft.qty
    if wanted < 1 then wanted = 1 end
    local makes = pressMakes(row, wanted)
    if wanted <= makes then
        return BBB.FormatLabel("CRAFT_BOM_MAKE", "Make %d", math.floor(wanted))
    end
    return BBB.FormatLabel("CRAFT_BOM_MAKE_CAPPED",
        "Make %d · each press makes %d", math.floor(wanted), makes)
end

-- The local lane's request for one bill-of-materials row, or nil for a row this
-- lane must not offer.
--
-- nil rather than a request the adapter would refuse, for a row whose material
-- list the client did not answer: a craft whose cost cannot be counted against the
-- bags is one this surface has no business arming, and the row already renders the
-- sentence that says why.
--
-- The material list is the SURFACE's reading — what the player was shown — and the
-- adapter counts it against a container snapshot taken inside the click, exactly
-- as the plan lane counts the compiler's list. What the adapter re-reads is the
-- row's IDENTITY (spec 05 §9.6's condition for this lane). The CAST LIMIT is what
-- the bags cover, so one press asks for no more than the player carries the
-- materials for (it only matters where the flavor's ceiling is raised).
--
-- `row` is a `BBB:CraftBomRows()` row; `qty` defaults to the stepper's own value.
function BBB:CraftBomLocalRequest(row, qty)
    if type(row) ~= "table" or not row.readable then return nil end
    if type(row.reagents) ~= "table" or #row.reagents == 0 then return nil end
    local reagents = {}
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if type(entry) ~= "table" or type(entry.itemKey) ~= "string" then return nil end
        reagents[index] = { k = entry.itemKey, q = entry.perCraft or entry.need }
    end
    local wanted = tonumber(qty) or bomCraft.qty
    return {
        key = row.recipeKey or row.key,
        spellId = row.spellId,
        itemId = row.outputItemId,
        index = row.index,
        -- The profession the row belongs to, whichever reading named it: a stored
        -- recipe of a window not open now carries it only as the index's line, and a
        -- request without it could only stop on the list index ("something moved")
        -- rather than say which window to open.
        profession = row.line or row.professionLine or row.knownLine,
        recipeName = self:CraftBomRecipeName(row),
        outputQtyPerCraft = tonumber(row.outputQty) or 1,
        reagents = reagents,
        qty = wanted,
        castLimit = self:CraftBomQtyCeiling(row),
    }
end

--- Select (or deselect, with nil) a Recipes row, and repaint.
function BBB:SelectCraftBomRow(key)
    self:SetCraftBomSelected(key)
    view.recipesSaid = nil
    if not view.fromList then view.reveal.recipes = true end
    self:RefreshCraftingSection()
    return true
end

--- The selected row, or nil.
---
--- `rows` is the caller's own reading, handed in so a paint that already built the
--- list does not build it again: the store is bounded at
--- `PROFESSIONS_MAX_OBSERVED_SCHEMATICS` rows, and three readers each walking it
--- once per paint is three walks of two thousand recipes for one selected row.
local function bomSelectedRow(self, rows)
    local key = bomSelection.key
    if key == nil then return nil end
    if type(rows) ~= "table" then rows = self:CraftBomRows() end
    for index = 1, #rows do
        if rows[index].key == key then return rows[index] end
    end
    return nil
end

-- Whether the local craft lane has a row to offer: a selection whose material
-- list this client actually answered.
--
-- Deliberately weaker than "can it run right now", and the difference is where the
-- refusal is SHOWN rather than a shortcut. An armed affordance renders the wire
-- word's own sentence beside it — short of materials, on cooldown, wrong window —
-- and a control greyed before it is armed would say nothing at all, which is the
-- silence the fail-visible rule forbids. The adapter is what refuses. `rows` is
-- the caller's own `BBB:CraftBomRows()` reading, or nil to walk for one.
function BBB:CraftBomCraftArmable(rows)
    local row = bomSelectedRow(self, rows)
    if row == nil then return false end
    return self:CraftBomLocalRequest(row) ~= nil
end

-- What `crafts` of `row` are short of, as the list API's lines, counted against
-- everything the account holds (a stored stack is fetched, not bought).
local function rowShortfall(self, row, crafts)
    if type(row) ~= "table" or not row.readable or not callable(self.CraftNeeds) then
        return {}
    end
    -- Every tier of a quality slot is wanted from the stores too: rank 3 herbs in the
    -- bank make rank 1 herbs no more short than the ones in the bags do.
    local wanted = {}
    for _, entry in ipairs(row.reagents or {}) do
        wanted[entry.itemId] = true
        for _, other in ipairs(type(entry.alternatives) == "table" and entry.alternatives or {}) do
            wanted[other] = true
        end
    end
    local ok, needs = pcall(self.CraftNeeds, self, {
        rows = { { recipe = mathInput(row), crafts = crafts } },
        carried = self:CraftCarried(),
        stored = self:CraftStoredCounts(wanted),
    })
    if not ok or type(needs) ~= "table" then return {} end
    local out = {}
    for _, line in ipairs(needs.lines or {}) do
        if (tonumber(line.short) or 0) > 0 then
            -- The tier the cost priced, where a price chose one (CraftNeeds' `pricedId`).
            out[#out + 1] = { itemId = line.pricedId or line.itemId, short = line.short }
        end
    end
    return out
end

--- Whether "Shop this" has anything to add: a selected row whose chosen quantity is
--- short of something the account holds nowhere. `rows` is the caller's own
--- `BBB:CraftBomRows()` reading, or nil to walk for one.
function BBB:CraftBomShopArmable(rows)
    local row = bomSelectedRow(self, rows)
    if row == nil or not row.readable then return false end
    if not callable(self.CraftShopShortfall) then return false end
    return #rowShortfall(self, row, bomCraft.qty) > 0
end

-- Open the Shopping section on the list the crafting menu just wrote, selecting the
-- first line it added where the section can be asked to. The player's own
-- navigation, recorded as one: the same call a sidebar click makes.
local function openShoppingOn(self, listId)
    local navigated = false
    if callable(UI.WindowFrame) then
        local ok, win = pcall(UI.WindowFrame)
        if ok and type(win) == "table" and callable(win.Select) then
            local selected = select(2, pcall(win.Select, win, "shopping", true))
            navigated = selected == "shopping"
        end
    end
    if listId ~= nil and callable(self.ShoppingLocalLists) and callable(self.ShoppingSelect) then
        local ok, lists = pcall(self.ShoppingLocalLists, self)
        if ok and type(lists) == "table" then
            for _, list in ipairs(lists) do
                if list.id == listId and type(list.lines) == "table" and list.lines[1] then
                    pcall(self.ShoppingSelect, self, list.lines[1].key)
                end
            end
        end
    end
    return navigated
end

-- The sentence a shopping hand-off leaves on the tab it was pressed on.
local function shopSaid(self, listId, added, code, sentence)
    if listId == nil then
        return sentence or self:CraftQueueRefusalText(code)
            or label("CRAFT_SHOP_FAILED", "Your shopping list could not be changed.")
    end
    if (tonumber(added) or 0) == 0 then
        return BBB.FormatLabel("CRAFT_SHOP_ALREADY",
            "Your list '%s' already has what this is short of.", self:CraftShopListName())
    end
    if tonumber(added) == 1 then
        return BBB.FormatLabel("CRAFT_SHOP_ADDED_ONE", "Added %d material to your list '%s'.",
            1, self:CraftShopListName())
    end
    return BBB.FormatLabel("CRAFT_SHOP_ADDED", "Added %d materials to your list '%s'.",
        tonumber(added) or 0, self:CraftShopListName())
end

--- "Shop this": put what the selected recipe, at the quantity on screen, is short of
--- on the crafting menu's shopping list, then open the Shopping section on it. It
--- writes the player's own list and nothing else: no auction-house query, no task,
--- no receipt, no hardware event. Answers whether it added or already had it.
function BBB:CraftBomShopThis()
    local rows = self:CraftBomRows()
    local row = bomSelectedRow(self, rows)
    if row == nil then return false end
    local lines = rowShortfall(self, row, bomCraft.qty)
    if #lines == 0 or not callable(self.CraftShopShortfall) then return false end
    local listId, added, sentence = self:CraftShopShortfall(lines)
    view.recipesSaid = shopSaid(self, listId, added, added, sentence)
    if listId == nil then
        self:RefreshCraftingSection()
        return false
    end
    openShoppingOn(self, listId)
    return true
end

--- "Queue": add the selected recipe, at the quantity on screen, to the player's own
--- queue under the profession it belongs to. A local list edit — nothing economic
--- happens, so there is nothing to confirm. Answers the row's new quantity, or nil
--- and the refusal's sentence, which the tab shows.
function BBB:CraftBomQueueThis()
    local rows = self:CraftBomRows()
    local row = bomSelectedRow(self, rows)
    if row == nil or not callable(self.CraftQueueAdd) then return nil end
    local key = row.key
    if not tostring(key):match("^[si]:%d+$") then
        view.recipesSaid = self:CraftQueueRefusalText("recipe_invalid")
        self:RefreshCraftingSection()
        return nil
    end
    local line = row.line or row.knownLine
    if line == nil and callable(self.CraftKnownLineOf) then line = self:CraftKnownLineOf(key) end
    local qty, code, sentence = self:CraftQueueAdd(key, bomCraft.qty, line)
    if qty == nil then
        view.recipesSaid = sentence or self:CraftQueueRefusalText(code)
    else
        view.recipesSaid = BBB.FormatLabel("CRAFT_QUEUED",
            "Queued: %s × %d. It is on the Queue tab.", self:CraftBomRecipeName(row), qty)
    end
    self:RefreshCraftingSection()
    return qty, view.recipesSaid
end

--- The state the Recipes tab last painted, or nil where it has never been opened.
function BBB:CraftBomRenderedState() return view.bomState end

-- ── The Recipes tab's provider ──────────────────────────────────────────────
--
-- The same contract the other providers hold: it OWNS the rows, memoizes every
-- display string when the rows change, and its `bind` only reads and writes.
local BOM_MONEY = { profit = true, cost = true }

local function makeBomProvider()
    local provider = {
        columns = BOM_COLUMNS,
        cache = UI.RowCache(BOM_COLUMNS),
        rows = {},
        index = {},
        money = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        local money = self.money[id]
        for c = 1, #BOM_COLUMNS do
            local key = BOM_COLUMNS[c].key
            local cell = cells[key]
            if cell ~= nil then
                if BOM_COLUMNS[c].cell == "num" then
                    cell:SetNumber(cache:Get(id, key))
                elseif BOM_MONEY[key] then
                    bindMoney(cell, money and money[key])
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
    end

    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local cache = self.cache
        if BOM_MONEY[key] then
            local money = self.money
            local function value(i)
                local held = money[i] and money[i][key]
                return type(held) == "number" and held or nil
            end
            table.sort(self.index, function(a, b)
                local av, bv = value(a), value(b)
                if av == bv then return a < b end
                if av == nil then return false end
                if bv == nil then return true end
                if ascending then return av < bv end
                return av > bv
            end)
            return true
        end
        if COUNT_SORT.sort(self.index, self.rows, key, ascending) then return true end
        table.sort(self.index, function(a, b)
            local av, bv = cache:Get(a, key), cache:Get(b, key)
            if av == bv then return a < b end
            if av == nil then return false end
            if bv == nil then return true end
            if ascending then return av < bv end
            return av > bv
        end)
        return true
    end

    -- The search reads the recipe's name and its profession's, so typing a
    -- profession narrows the list to it as the chooser does.
    function provider:setFilter(text)
        local wanted = (type(text) == "string" and text ~= "") and text:lower() or nil
        local write = 0
        for i = 1, #self.rows do
            local keep = wanted == nil
            if not keep then
                local name = self.cache:Get(i, "recipe")
                local line = self.cache:Get(i, "profession")
                keep = (type(name) == "string" and name:lower():find(wanted, 1, true) ~= nil)
                    or (type(line) == "string" and line:lower():find(wanted, 1, true) ~= nil)
            end
            if keep then
                write = write + 1
                self.index[write] = i
            end
        end
        for i = write + 1, #self.index do self.index[i] = nil end
        return true
    end

    function provider:Fill(rows, owner)
        self.rows = rows or {}
        self.money = {}
        local cache = self.cache
        cache:InvalidateAll()
        local figures = false
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "recipe", owner:CraftBomRecipeName(row))
            memo(cache, i, "profession", row.profession)
            memo(cache, i, "makes", row.makes)
            memo(cache, i, "mats", owner:CraftBomMatsText(row))
            memo(cache, i, "short", owner:CraftBomShortText(row))
            if row.figures then
                -- `false` is "this paint prices things, and not this": the muted mark.
                self.money[i] = { profit = row.profit or false, cost = row.cost or false }
                memo(cache, i, "age", owner:CraftRowAgeText(row))
                figures = true
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        self.columns = owner:CraftListColumns(BOM_COLUMNS, figures, cache, #self.rows)
        return true
    end

    function provider:RowAtOrdinal(i) return self.rows[tonumber(i) or 0] end

    function provider:RowFor(key)
        for i = 1, #self.rows do
            if self.rows[i].key == key then return self.rows[i] end
        end
        return nil
    end

    installLookups(provider)
    return provider
end

-- ── The Recipes tab's detail pane ───────────────────────────────────────────
--
-- Every region is CLEARED on deselection rather than left standing: the frame walk
-- reads a region's text whether it is shown or not, and a hidden region still
-- holding a line — or a figure — is one this surface is still rendering.
--
-- THE PANE IS ONE MEASURED STACK: the title, the four money lines for ONE craft (cost,
-- sells for, the auction-house cut, profit — each beside its source and age, and a
-- material or a product with no price named on its line), the materials counted
-- against the quantity on the stepper with each one's price for one, where else a
-- short one is held, the quantity, and the one sentence the last press left (or why
-- no figure is shown, by its cause). Its lines are CAPPED by the height the tab
-- has (spec section 3.6: "detail (fill 50%, <= 8 lines)"): at the 720x440 minimum a
-- recipe with eight lines of prerequisites would otherwise leave its list no row.

-- The four money lines, in the order the pane shows them. Each names the figure it
-- shows; the cut's name carries the rate the row assumed.
local FIGURE_TEXT = {
    cost = function() return label("CRAFT_FIGURE_COST", "Cost to make") end,
    value = function() return label("CRAFT_FIGURE_VALUE", "Sells for") end,
    profit = function() return label("CRAFT_FIGURE_PROFIT", "Profit") end,
    loss = function() return label("CRAFT_FIGURE_LOSS", "Loss") end,
    -- The same lines where the pane counts its materials for more than one craft:
    -- the money is ONE craft's, and "make 3" beside "Cost to make" read as three.
    costOne = function() return label("CRAFT_FIGURE_COST_ONE", "Cost of one craft") end,
    profitOne = function() return label("CRAFT_FIGURE_PROFIT_ONE", "Profit per craft") end,
    lossOne = function() return label("CRAFT_FIGURE_LOSS_ONE", "Loss per craft") end,
    -- A craft that makes several says how many its sale is for, as the overlay does.
    valueMany = function(qty)
        return BBB.FormatLabel("CRAFT_OVERLAY_VALUE_MANY", "Sells for · %d made", qty)
    end,
    each = function() return label("CRAFT_FIGURE_EACH", "Each") end,
    cost_missing = function(name)
        return BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name)
    end,
}

--- The cut line's name, with the rate the arithmetic assumed.
function BBB:CraftCutRateLabel(bps)
    return BBB.FormatLabel("CRAFT_FIGURE_CUT", "AH cut · %s%%",
        ("%.4g"):format((tonumber(bps) or 0) / 100))
end

local function buildBomDetail(parent)
    local panel = UI.Panel(parent, {})
    if panel == nil then return nil end
    pinAcross(panel, parent, DETAIL.TITLE_HEIGHT + 2 * PANE.PADDING)
    panel.stack = UI.Stack(panel, {
        padding = PANE.PADDING, gap = PANE.GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } },
    })
    local stack = panel.stack
    if stack == nil then return nil end
    local host = stack:Host()
    panel.title = UI.Label(host, { font = "head", color = "text.hi" })
    stack:Add(panel.title, { height = DETAIL.TITLE_HEIGHT })

    -- The four money lines. Handles on the panel too, so the derived frame walk
    -- reaches them: the fence follows non-underscore keys.
    panel.figures = {}
    for index = 1, DETAIL.FIGURE_ROWS do
        local row = figureLine(host, PANE.MONEY_HEIGHT, PANE.NAME_WIDTH)
        panel.figures[index] = row
        panel["figureLine" .. index] = row.line
        panel["figureName" .. index] = row.name
        panel["figureValue" .. index] = row.value
        panel["figureSource" .. index] = row.source
        stack:Add(row.line, { height = PANE.MONEY_HEIGHT })
        setShown(row.line, false)
    end

    -- The material and prerequisite lines. A line's text is the `lines[i]` label the
    -- suites read; a material line also carries its unit figure and that figure's
    -- source beside it.
    panel.lines = {}
    panel.lineRows = {}
    for index = 1, DETAIL.ROWS do
        local row = figureLine(host, DETAIL.LINE_HEIGHT, PANE.NAME_WIDTH)
        panel.lineRows[index] = row
        panel.lines[index] = row.name
        panel["line" .. index] = row.name
        panel["lineRow" .. index] = row.line
        panel["lineValue" .. index] = row.value
        panel["lineSource" .. index] = row.source
        stack:Add(row.line, { height = DETAIL.LINE_HEIGHT })
    end

    -- The quantity and the two presses it feeds are the tab's ACTION BAR's
    -- (crafting-7): the stepper, Queue and Shop this sit on one row beside the Craft
    -- press they share the quantity with (buildSection), where the shape spec 2026-09-22
    -- section 3.6 drew them. `qtyStepper`, `qtyDown`, `qtyUp`, `qtyValue`, `queue`,
    -- `shop` and `casts` are hung on this panel there, so a reader finds them here.

    -- The one sentence the tab's last press left ("Queued: …", "Added 3 materials…",
    -- or a refusal), or why no figure is shown. Pinned across from the start so its
    -- first sentence is measured at its width.
    panel.said = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid",
        point = { { "TOPLEFT", host, "TOPLEFT", PANE.PADDING, 0 },
            { "TOPRIGHT", host, "TOPRIGHT", -PANE.PADDING, 0 } } })
    stack:Add(panel.said, { measure = true })

    -- What the tab's stack measures this pane at, with the line cap the tab's own
    -- height allows applied first: a line past the cap, or one with nothing to say, is
    -- hidden, and a hidden child costs a stack nothing (and, never placed, is not a
    -- shown region with no anchor).
    function panel:ContentHeight()
        local figureLines = 0
        for index = 1, #self.figures do
            local text = call(self.figures[index].name, "GetText")
            if type(text) == "string" and text ~= "" then figureLines = figureLines + 1 end
        end
        local cap = materialLineCap(view.panes and view.panes.recipes or nil, figureLines,
            DETAIL.ROWS, DETAIL.LINE_HEIGHT)
        for index = 1, #self.lines do
            local text = call(self.lines[index], "GetText")
            setShown(self.lineRows[index].line,
                index <= cap and type(text) == "string" and text ~= "")
        end
        return self.stack:Reflow()
    end
    return panel
end

--- The local lane's reason line on a bar's host, written through the widget's own
--- setter. The ADAPTER writes a refusal's sentence there; this writes the one state
--- the adapter has no word for, because it is not a refusal at all — nothing is
--- selected yet.
local function setLocalCraftReason(bar, text)
    local host = bar and bar.adapterHost or nil
    local region = type(host) == "table" and host.craftLocalReason or nil
    if region == nil or not callable(region.SetUntrusted) then return false end
    region:SetUntrusted(text)
    return true
end

-- The three plain presses on the Recipes bar, greyed with their reason: a control
-- that greys without saying why is the silence invariant 9 forbids.
local function greyRecipePresses()
    local shop, queue = view.bomShop, view.bomQueue
    if shop ~= nil then
        shop:SetKey("CRAFT_BOM_SHOP", "Shop this")
        shop:SetReason("CRAFT_RECIPE_SHOP_NONE", "select a recipe that is short of something.")
    end
    if queue ~= nil then
        queue:SetKey("CRAFT_RECIPE_QUEUE", "Queue")
        queue:SetReason("CRAFT_RECIPE_QUEUE_NONE", "select a recipe to queue it.")
    end
end

-- Every region the detail can leave a value in, CLEARED; the press is the caller's.
local function clearBomRegions(panel)
    if panel.title then panel.title:SetUntrusted(nil) end
    for index = 1, #panel.figures do clearFigureLine(panel.figures[index]) end
    for index = 1, #panel.lineRows do
        local row = panel.lineRows[index]
        if row.name then row.name:SetUntrusted(nil) end
        if row.value then row.value:SetUntrusted(nil) end
        if row.source then row.source:SetUntrusted(nil) end
    end
    greyRecipePresses()
    view.recipesCast = nil
    -- As the queue pane's: the quantity box empties with the detail it serves.
    local stepper = view.bomStepper
    if stepper ~= nil and stepper.box ~= nil then stepper.box:SetContents("") end
    if panel.said then panel.said:SetUntrusted(nil) end
end

local function clearBomDetail()
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return end
    clearBomRegions(panel)
    -- The affordance loses its context here for the reason the confirm pane does:
    -- a button standing over a cleared pane could otherwise commit a row the player
    -- can no longer see. Its reason line then carries the same sentence the greyed
    -- presses beside it do. A press whose call is in flight is left alone, with its
    -- line (A8-2).
    if disarmLane(BBB, "recipes") then
        setLocalCraftReason(view.bomBar, BBB:CraftBomCaption("CRAFT_NONE"))
    end
end

-- Write one figure line: its name, its figure in `tone` (nil: the plain text colour),
-- and the words naming the figure's source. A nil copper clears the line.
local function paintFigureLine(row, name, copper, source, tone)
    if copper == nil then
        clearFigureLine(row)
        return false
    end
    if row.name then row.name:SetUntrusted(name) end
    if row.value then
        row.value:SetCopper(copper)
        PANE.tone(row.value, tone)
    end
    if row.source then row.source:SetUntrusted(source) end
    setShown(row.line, true)
    return true
end

--- A material's unit figure's words: "each", then its source and age.
function BBB:CraftEachText(figure)
    local text = self:CraftFigureText(figure, true)
    if text == nil then return label("CRAFT_FIGURE_EACH_BARE", "each") end
    return BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s", text)
end

--- The source-and-age words for the oldest figure behind a sum ("oldest price: …").
--- `still` as `BBB:CraftFigureText` takes it: true from a pane painted once. The second
--- answer is the source-and-age words alone, without "oldest price:", and the third
--- that figure's stamp (`BBB:CraftFigureStamp`), for a surface that compares two
--- figures' ages (the overlay block).
function BBB:CraftOldestText(sums, still)
    local figure = oldestFigure(sums)
    local text = figure and self:CraftFigureText(figure, still) or nil
    if text == nil then return nil end
    return BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", text), text,
        self:CraftFigureStamp(figure)
end

-- The four money lines for a row's figures, onto the pane's `figures` rows. Answers
-- how many it wrote. A cost the materials cannot all be priced for names the one
-- missing, and never counts it as zero. `crafts` is how many crafts the pane counts
-- its materials for: over one, the lines say theirs are one craft's.
local function paintFigures(self, rows, row, crafts)
    local sums = row.figures and row.math or nil
    for index = 1, #rows do clearFigureLine(rows[index]) end
    if type(sums) ~= "table" then return 0 end
    local slot = 0
    local function put(name, copper, source, tone)
        if slot >= #rows then return end
        if paintFigureLine(rows[slot + 1], name, copper, source, tone) then slot = slot + 1 end
    end
    -- The name and the reason, and no figure: a row whose `value` is nil shows the
    -- label alone, which is what `put` refuses — so it is written by hand. Said for a
    -- material with no price AND for a product with no price, so the player can tell
    -- which half of the arithmetic is missing rather than meeting a silent gap.
    local function putMissing(name, itemId)
        local line = rows[slot + 1]
        if line == nil then return end
        if line.name then line.name:SetUntrusted(name) end
        if line.source then
            line.source:SetUntrusted(FIGURE_TEXT.cost_missing(
                self:CraftReagentName({ itemId = itemId })))
        end
        if line.value then
            line.value:SetCopper(nil)
            PANE.tone(line.value, nil)
        end
        setShown(line.line, true)
        slot = slot + 1
    end
    local many = (tonumber(crafts) or 1) > 1
    local costName = many and FIGURE_TEXT.costOne() or FIGURE_TEXT.cost()
    if sums.cost ~= nil then
        put(costName, sums.cost, (self:CraftOldestText({ parts = sums.parts }, true)))
    elseif sums.missing ~= nil then
        putMissing(costName, sums.missing)
    end
    local made = tonumber(sums.outputQty) or 1
    local valueName = made > 1 and FIGURE_TEXT.valueMany(made) or FIGURE_TEXT.value()
    if sums.value ~= nil then
        put(valueName, sums.value, self:CraftFigureText(sums.valueFigure, true))
        put(self:CraftCutRateLabel(sums.cutBps), sums.cut, nil)
    elseif not sums.noOutput and tonumber(row.outputItemId) ~= nil then
        putMissing(valueName, tonumber(row.outputItemId))
    end
    if sums.profit ~= nil then
        -- The verdict in its state's hue, as the profession-window overlay draws it: a
        -- loss under "Loss" in the danger hue, a profit in the ok hue.
        local negative = sums.profit < 0
        local name
        if negative then
            name = many and FIGURE_TEXT.lossOne() or FIGURE_TEXT.loss()
        else
            name = many and FIGURE_TEXT.profitOne() or FIGURE_TEXT.profit()
        end
        put(name, negative and -sums.profit or sums.profit, self:CraftOldestText(sums, true),
            negative and "danger" or "ok")
    end
    return slot
end

--- The one sentence qualifying a row's figures, or nil: a product whose made count
--- the game did not give (costed, never valued as one), or a material the cost took
--- at a cheaper quality tier than the one the recipe lists. The profession-window
--- overlay's own two notes, in its own words.
function BBB:CraftFigureNote(row)
    if type(row) ~= "table" or not row.figures then return nil end
    if row.qtyUnknown and row.outputItemId ~= nil then
        return label("CRAFT_OVERLAY_QTY_UNKNOWN",
            "The game did not say how many this makes: cost only.")
    end
    local sums = type(row.math) == "table" and row.math or nil
    if sums ~= nil and type(sums.cost) == "number" then
        for _, part in ipairs(sums.parts or {}) do
            if part.pricedId ~= nil and part.pricedId ~= part.itemId then
                return label("CRAFT_OVERLAY_CHEAPEST_TIER",
                    "Cost uses the cheapest quality of each material.")
            end
        end
    end
    return nil
end

-- Paint the detail for the selected recipe and arm the local lane over it. Answers
-- the row it painted, or nil where nothing is selected.
local function paintBomDetail(self, rows)
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return nil end
    clearBomRegions(panel)
    -- No detail under an empty list: "select a recipe" over nothing to select is the
    -- void crafting-3 took down. The list's own empty view says what to do.
    setShown(panel, #rows > 0)
    local key = bomSelection.key
    local row = nil
    if key ~= nil then
        for index = 1, #rows do
            if rows[index].key == key then row = rows[index] end
        end
    end
    if row == nil then
        clearBomDetail()
        if panel.title then
            panel.title:SetUntrusted(label("CRAFT_BOM_NO_SELECTION",
                "Select a recipe to see its materials and costs."))
            PANE.prompt(panel.title, true)
        end
        return nil
    end
    if panel.title then
        panel.title:SetUntrusted(self:CraftBomRecipeName(row))
        PANE.prompt(panel.title, false)
    end
    paintFigures(self, panel.figures, row, bomCraft.qty)
    local entries = detailEntries(self, row, bomCraft.qty)
    for index = 1, #panel.lineRows do
        local entry = entries[index]
        local line = panel.lineRows[index]
        if line.name then line.name:SetUntrusted(entry and entry.text or nil) end
        local figure = entry and row.figures and entry.figure or nil
        if figure ~= nil then
            -- ONE of the material, and said so: the counts beside it are for the
            -- whole quantity on the stepper.
            line.value:SetCopper(figure.copper)
            line.source:SetUntrusted(self:CraftEachText(figure))
        else
            if line.value then line.value:SetUntrusted(nil) end
            if line.source then line.source:SetUntrusted(nil) end
        end
    end
    if view.bomQueue ~= nil and callable(self.CraftQueueAdd)
        and tostring(row.key):match("^[si]:%d+$") then
        view.bomQueue:SetReason(nil)
    end
    if view.bomShop ~= nil and self:CraftBomShopArmable(rows) then
        view.bomShop:SetReason(nil)
    end
    -- The sentence under the stepper: what the last press did, else what qualifies the
    -- figures (a made count the game did not give, a cheaper quality tier). Never why no
    -- figure is shown: the banner above already says that, and the pane said it twice.
    local said = view.recipesSaid
    if said == nil then said = self:CraftFigureNote(row) end
    if panel.said then panel.said:SetUntrusted(said) end

    -- The separate enchanting window's row (the Craft API, Vanilla and TBC). This
    -- lane cannot craft from that window — its write addresses the trade-skill list,
    -- and the Craft API's own is display-only (spec 05 section 9.7) — so neither the
    -- quantity stepper nor a live press is offered, rather than a craft that could only
    -- ever stop, and the bar says where the recipe is made. An enchant MoP Classic
    -- lists in the trade-skill window is the same recipe in another list, and so is
    -- one a modern schematic types: the call would put it on the cursor for the
    -- player's gear rather than make anything (`CraftRowTargetBound`, condition 7).
    local elsewhere = row.family == "craft" or self:CraftRowTargetBound(row)

    -- The stepper rides the bar's quiet presses while the row can be crafted here, and
    -- the bar's note says what one press makes. An enchant made in the game's own
    -- window has no stepper and no batch line, and its Craft press stands down.
    --
    -- IT KEEPS QUEUE, AND SHOP THIS UNDER ITS OWN RULE. The queue takes an enchant as a
    -- planning row ("game window" in its Status cell, never armed) whose materials the
    -- Materials tab still counts, so the press that plans it stays on the bar: one
    -- craft per press, the quantity a newly selected recipe always stands at, since the
    -- row has no stepper to raise it. The queue pane's own stepper changes it after.
    local bar = view.bomBar
    local wanted = elsewhere and "plan" or "craft"
    if bar ~= nil and callable(bar.SetTertiary) and view.bomTertiary ~= wanted then
        view.bomTertiary = wanted
        local presses = { view.bomShop }
        if not elsewhere then presses[2] = view.bomStepper end
        pcall(bar.SetTertiary, bar, presses)
    end
    if view.bomStepper ~= nil then view.bomStepper:SetValue(bomCraft.qty, true) end
    if not elsewhere then view.recipesCast = self:CraftBomCastText(row, bomCraft.qty) end
    local request = self:CraftBomLocalRequest(row, bomCraft.qty)
    if elsewhere then
        standDownLane(self, "recipes", "guided", function()
            return self:CraftPressText("elsewhere")
        end)
    elseif self:CraftRowSlotted(row) then
        -- A quality or optional slot this lane cannot fill: the stepper, Queue and
        -- Shop this still plan it, and the press stands down saying where it is made.
        standDownLane(self, "recipes", "guided", function()
            return self:CraftPressText("slotted")
        end)
    elseif request == nil then
        -- Nothing this lane may offer (an unreadable material list): the press
        -- stands down — greyed, not merely disarmed — with the sentence the row
        -- already carries.
        standDownLane(self, "recipes", "guided", function()
            return self:CraftBomCaption("CRAFT_NONE")
        end)
    elseif laneHeld("recipes", request.key) then
        view.bomHeld = standDownLane(self, "recipes", "unknown", function()
            return self:CraftPressText("unknown")
        end)
    elseif callable(self.CraftArmLocalConfirm)
        and armableLane(self, "recipes", request.key, request) then
        -- PCALL'd, like the queue tab's twin at CraftArmConfirm. This call sat
        -- unprotected inside a PAINT, so anything the adapter raised threw into the
        -- player's face and aborted the paint mid-way — the detail pane left
        -- half-drawn, with the title and lines already written and the stepper,
        -- casts line and affordance not.
        --
        -- AND A REASON, because the pcall alone would only convert that into the
        -- queue tab's silence: a dead control with no sentence beside it, which is
        -- what this addon's fail-visible rule forbids. When the arm RUNS it writes
        -- the refusal's own words into this same region; when it cannot run at all
        -- the pane writes the generic blocked sentence, which is still a reason word.
        if not pcall(self.CraftArmLocalConfirm, self, request, "recipes") then
            setLocalCraftReason(view.bomBar,
                label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet."))
        end
        sayAgain("recipes", request.key)
    end
    return row
end


-- ── The player's own queue ──────────────────────────────────────────────────
--
-- CraftQueue.lua's `craftQueue`, read as rows beside the plan's: one list, two
-- origins, NEVER SUMMED. A recipe the player queued and the task list also asks for
-- is two rows — the task's crafts go through the plan lane and mint its receipts,
-- the player's own go through the local lane and mint none — the same rule the
-- shopping menu keeps for a list line and a buy task (ShoppingLists.lua).
--
-- A queued row's key is `q:<recipe key>`, which cannot collide with a plan task's
-- 26-character uid. Its materials are the recipe's own (the live window's reading,
-- or the store's), and its figures are one craft's.
--
-- ITS COUNTERS ARE THE QUEUE'S, NOT ONE CRAFT'S. "Have mats" counts the materials the
-- bags hold for EVERY craft still queued, and the status says how many of those the
-- bags cover ("ready 2/5") wherever that is fewer than queued: a row counted for one
-- craft read "3/3 · ready" over a queue of five the bags covered two of, while the
-- Materials tab beside it said thirty of a material were short. `makes` (how many the
-- bags cover) still decides whether the row is ready at all, because one press crafts
-- what the bags cover and nothing more.
local QUEUE_KEY_PREFIX = "q:"

local function localQueueRecord(self, entry, carried, open)
    local liveRow, liveLine = nil, nil
    if callable(self.CraftLiveRow) then
        local ok, found, line = pcall(self.CraftLiveRow, self, entry.key)
        if ok then liveRow, liveLine = found, line end
    end
    local held = nil
    if callable(self.CraftSchematicFor) then
        local ok, decoded = pcall(self.CraftSchematicFor, self, entry.key)
        if ok then held = decoded end
    end
    local row = recipeRecord(entry.key, liveRow, liveLine, held, carried)
    if row == nil then
        -- A queued key the game has not listed for this character this session and
        -- the store does not hold: the row stays, and says so.
        row = { spellId = tonumber(entry.key:match("^s:(%d+)$")),
            outputItemId = tonumber(entry.key:match("^i:(%d+)$")),
            reagents = {}, need = 0, met = 0, short = 0, readable = false }
    end
    row.recipeKey = entry.key
    row.key = QUEUE_KEY_PREFIX .. entry.key
    row.origin = "local"
    row.qty = entry.qty
    row.remaining = entry.qty
    row.position = entry.position or 0
    row.professionLine = entry.line or row.line
    -- What the whole remaining count takes of each material, and what of that the bags
    -- are missing: the counters the list and the Because sentence read.
    if row.readable then
        row.met, row.short = 0, 0
        for _, reagent in ipairs(row.reagents) do
            reagent.perCraft = reagent.need
            reagent.total = reagent.need * entry.qty
            local missing = reagent.total - (tonumber(reagent.have) or 0)
            reagent.missing = missing > 0 and missing or 0
            if reagent.missing == 0 then
                row.met = row.met + 1
            else
                row.short = row.short + 1
            end
        end
    end
    local makes = tonumber(row.makes) or 0
    local left = entry.qty
    if makes < left then left = makes end
    row.casts = left >= 1 and left or 1
    -- How many of the queued crafts the bags cover: the "2" of "ready 2/5".
    row.covered = left > 0 and left or 0
    -- The separate enchanting window's recipe (the Craft API, Vanilla and TBC): the
    -- craft lane cannot press it (its write addresses the trade-skill list, and the
    -- Craft API's own is display-only), so the row stays a PLANNING row — its
    -- materials still count on the Materials tab — and is never offered a press. So
    -- does an enchant MoP Classic lists in the trade-skill window (`produces`
    -- "target"), or a modern schematic types (`CraftRowTargetBound`): the call would
    -- cast it on the player's gear rather than make it.
    if row.family == nil then row.family = lineFamily(self, row.professionLine) end
    if not row.readable then
        row.status = "blocked"
        row.why = "not_listed"
    elseif row.family == "craft" or self:CraftRowTargetBound(row) then
        row.status = "elsewhere"
    elseif open == nil then
        row.status = "no-window"
    elseif row.professionLine ~= nil and row.professionLine ~= open then
        row.status = "wrong-profession"
    elseif makes < 1 then
        row.status = "short"
    else
        row.status = "ready"
    end
    -- A recipe with a slot the player picks a quality or an optional material for
    -- (Retail): the lane cannot pass the choice to the game's craft call, so every
    -- press would stop. It is a planning row like the enchanting window's — made in
    -- the game's own window, out of the ready counts, never armed.
    if (row.status == "ready" or row.status == "short") and self:CraftRowSlotted(row) then
        row.slotted = true
        row.status = "elsewhere"
    end
    return row
end

--- The queue as the Queue tab lists it: the player's own rows first (the open
--- profession's first, then the player's order), then the plan's `craft` tasks in the
--- plan's own order. Answers the rows and how many are the player's own. `planRows`
--- is the paint's own `BBB:CraftQueueRows()` reading, or nil to read one; `memo` is
--- the paint's price memo, or nil for rows with no figures.
function BBB:CraftQueueViewRows(carried, memo, planRows)
    if type(carried) ~= "table" then carried = self:CraftCarried() end
    local open = openProfession()
    local locals = {}
    if callable(self.CraftQueueLocalRows) then
        local ok, entries = pcall(self.CraftQueueLocalRows, self)
        if ok and type(entries) == "table" then
            for _, entry in ipairs(entries) do
                local row = localQueueRecord(self, entry, carried, open)
                attachMath(self, row, memo)
                locals[#locals + 1] = row
            end
        end
    end
    local usable = memo ~= nil and callable(self.CraftQuotesUsable)
        and self:CraftQuotesUsable(memo) or false
    for index = 1, #locals do locals[index].figures = usable end
    table.sort(locals, function(a, b)
        local aOpen = (open ~= nil and a.professionLine == open) and 0 or 1
        local bOpen = (open ~= nil and b.professionLine == open) and 0 or 1
        if aOpen ~= bOpen then return aOpen < bOpen end
        if a.position ~= b.position then return a.position < b.position end
        return a.key < b.key
    end)
    if type(planRows) ~= "table" then planRows = self:CraftQueueRows(carried) or {} end
    local rows = {}
    for index = 1, #locals do rows[#rows + 1] = locals[index] end
    for index = 1, #planRows do rows[#rows + 1] = planRows[index] end
    return rows, #locals
end

-- The captions of the queue's two list edits and the Materials tab's hand-off, and
-- the sentences each greys with. Spelled at a resolver, beside the button opts that
-- hand the same pairs to the widget, for the reason `BOM_CAPTION` states.
local QUEUE_CAPTION = {
    REMOVE = function() return label("CRAFT_QUEUE_REMOVE", "Remove") end,
    REMOVE_NONE = function()
        return label("CRAFT_QUEUE_REMOVE_NONE", "select a row of your own to remove it.")
    end,
    CLEAR = function() return label("CRAFT_QUEUE_CLEAR", "Clear queue") end,
    -- The same press once it has asked: its second press is the one that clears.
    CLEAR_YES = function() return label("CRAFT_QUEUE_CLEAR_YES", "Yes, clear") end,
    -- What the first press asks, on the Queue tab's banner.
    CLEAR_CONFIRM = function(count)
        if count == 1 then
            return label("CRAFT_QUEUE_CLEAR_CONFIRM_ONE",
                "Take this recipe off your queue? Press again to confirm.")
        end
        return BBB.FormatLabel("CRAFT_QUEUE_CLEAR_CONFIRM",
            "Take all %d recipes off your queue? Press again to confirm.", count)
    end,
    SHOP = function() return label("CRAFT_NEEDS_SHOP", "Shop missing") end,
    SHOP_NONE = function()
        return label("CRAFT_NEEDS_SHOP_NONE", "nothing on your queue is short.")
    end,
}

--- The caption a queue or Materials control carries, or nil for an id this build
--- does not ship.
function BBB:CraftQueueCaption(id, count)
    local entry = type(id) == "string" and QUEUE_CAPTION[id] or nil
    if not entry then return nil end
    return entry(count)
end

--- The Queue tab's banner. A queue holding only the task list's crafts says what it
--- always said (`CraftStateText`); one holding the player's own says what to do next.
function BBB:CraftQueueBannerText(rows, localCount, state, detail, total, why)
    local count = type(rows) == "table" and #rows or 0
    if count == 0 then
        return label("CRAFT_QUEUE_EMPTY",
            "Pick a recipe on the Recipes tab, set how many, and press Queue.")
    end
    if (tonumber(localCount) or 0) == 0 then
        return self:CraftStateText(state, detail, total, why)
    end
    local open = openProfession()
    if open == nil then return self:CraftStateText("window-closed") end
    if not familyEnabled(self) then return self:CraftStateText("adapter-off") end
    local ready = 0
    for index = 1, count do
        if self:CraftQueueRowStartable(rows[index]) then ready = ready + 1 end
    end
    return BBB.FormatLabel("CRAFT_QUEUE_READY", "%s is open · %d ready to craft.", open, ready)
end

-- The first of the player's own rows that one press can craft now: the target of
-- "Craft next" while nothing is selected. Never a plan task's: a task is crafted
-- over the pane that shows its own attributed figures, so it is selected first.
local function nextLocalRow(rows)
    for index = 1, #rows do
        local row = rows[index]
        if row.origin == "local" and row.status == "ready" then return row end
    end
    return nil
end

--- The local lane's request for one of the player's own queue rows: the Recipes
--- tab's request, for what the row still wants, limited to what the bags cover.
function BBB:CraftQueueLocalRequest(row)
    if type(row) ~= "table" or row.origin ~= "local" then return nil end
    if row.family == "craft" or row.status == "elsewhere" then return nil end
    local request = self:CraftBomLocalRequest(row, row.remaining)
    if request == nil then return nil end
    request.castLimit = row.casts
    return request
end

-- The sentence a local row's pane closes on: why it cannot be crafted right now, in
-- terms of what to do in game.
local function localBecause(self, row)
    if not row.readable then
        local line = row.professionLine
        if line ~= nil then
            return BBB.FormatLabel("CRAFT_QUEUE_NOT_LISTED",
                "Open %s once so the game lists this recipe.", line)
        end
        return label("CRAFT_BOM_MATS_UNREADABLE", "the game did not list what this takes.")
    end
    if row.status == "elsewhere" then
        return self:CraftPressText(row.slotted and "slotted" or "elsewhere")
    end
    if row.status == "wrong-profession" or row.status == "no-window" then
        if row.professionLine ~= nil then
            return BBB.FormatLabel("CRAFT_QUEUE_OPEN_LINE", "Open %s to craft this.",
                row.professionLine)
        end
        return self:CraftStateText("window-closed")
    end
    if row.status == "short" then return self:CraftBomShortText(row) end
    -- What qualifies the figures, where one does. Why no figure is shown is the
    -- banner's to say, and the pane used to say it a second time under it.
    return self:CraftFigureNote(row)
end

-- Paint the pane for one of the player's own rows: its name, one craft's figures
-- beside their sources, every material against what the whole remaining count takes
-- with its price for one and, under a short one, where else the account holds it,
-- and the queued quantity. No plan figure is read: the row has no task.
--
-- THE RECIPES TAB'S OWN LINES (`detailEntries`), at the queued count rather than the
-- stepper's: one recipe read in the two panes says the same counts, the same prices
-- and the same prerequisites, and differs only in how many crafts it counts them for.
local function paintLocalPane(self, row)
    local panel = view.pane
    if panel == nil then return false end
    clearPaneRegions(panel)
    if row == nil then return false end
    setShown(panel, true)
    if panel.title then panel.title:SetUntrusted(self:CraftRecipeName(row)) end
    paintFigures(self, panel.rows, row, row.remaining)
    local entries = row.readable and detailEntries(self, row, row.remaining) or {}
    for index = 1, #panel.materials do
        local entry = entries[index]
        local line = panel.materials[index]
        if entry ~= nil then
            line.name:SetUntrusted(entry.text)
            local figure = row.figures and entry.figure or nil
            if figure ~= nil then
                -- ONE of the material, and said so: the counts beside it are for the
                -- whole queued count.
                line.value:SetCopper(figure.copper)
                line.source:SetUntrusted(self:CraftEachText(figure))
            end
            setShown(line.line, true)
        end
    end
    panel._reagentCount = 0
    layoutReagents(panel, 0)
    -- The bar under the pane says why a row made elsewhere, or waiting on a window,
    -- cannot be crafted now; the pane does not say it again (crafting-11).
    local echoed = row.status == "elsewhere" or row.status == "wrong-profession"
        or row.status == "no-window"
    if panel.because then
        panel.because:SetUntrusted((not echoed) and localBecause(self, row) or nil)
    end
    local stepper = panel.queued
    if stepper ~= nil then
        panel._queuedKey = row.recipeKey
        if panel.queuedLabel then
            panel.queuedLabel:SetUntrusted(label("CRAFT_QUEUE_QTY", "Queued"))
        end
        setShown(panel.queuedRow, true)
        stepper:SetValue(row.remaining, true)
    end
    return true
end

-- ── The Materials tab: what the queue needs ─────────────────────────────────
--
-- The queue's bill of materials, summed: every material the player's own rows still
-- need (and the task list's crafts, whose materials are the plan's own), against
-- what the bags carry, what this character's bank and the account-wide stores hold,
-- and what other characters hold — and what is SHORT, which is what the account holds
-- nowhere. "Shop missing" hands that to a shopping list. The figures are CraftQueue.lua's:
-- one unit figure per material and what the shortfall costs, each with its source.
--
-- Read only while its own tab is on screen, for the Recipes tab's reason.

-- A TABLE: the material names the row, the source and age of its price beside it (with
-- the words, as the other two tabs have it); the counts are numbers, right-aligned, and
-- the two money columns close it. Narrow, the unit figure goes first, then the alts
-- and bank counts, then the bags; need, short and what it costs stay, and the AGE
-- outlasts the cost it describes (it shares that column's priority and sits before
-- it, so the list drops the cost first).
local NEED_COLUMNS = {
    { key = "item", titleId = "ITEM", flex = true, min = 130, cell = "text",
        sortable = true },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age", width = 116,
        cell = "text", priority = 2, color = "text.mid" },
    { key = "need", titleId = "NEED", width = 52, cell = "num", justify = "RIGHT" },
    { key = "bags", titleKey = "CRAFT_COL_BAGS", titleFallback = "Bags", width = 52,
        cell = "num", justify = "RIGHT", priority = 3 },
    { key = "bank", titleKey = "CRAFT_COL_BANK", titleFallback = "Bank", width = 52,
        cell = "num", justify = "RIGHT", priority = 4 },
    { key = "alts", titleKey = "CRAFT_COL_ALTS", titleFallback = "Alts", width = 52,
        cell = "num", justify = "RIGHT", priority = 5 },
    { key = "short", titleKey = "CRAFT_COL_SHORT", titleFallback = "Short", width = 64,
        cell = "num", justify = "RIGHT" },
    { key = "unit", titleKey = "CRAFT_COL_UNIT", titleFallback = "Each", cell = "money",
        priority = 6 },
    { key = "shortCost", titleKey = "CRAFT_COL_SHORT_COST", titleFallback = "To buy",
        cell = "money", priority = 2 },
}
BBB.CRAFT_NEED_COLUMNS = NEED_COLUMNS
NEED_COLUMNS.figureKeys = { age = true, unit = true, shortCost = true }
local NEED_MONEY = { unit = true, shortCost = true }

--- The Materials tab's rows for a paint: `{ key, itemId, need, bags, bank, alts,
--- short, figure, shortCost }` per material, plus the totals CraftQueue.lua summed.
--- `queueRows` is the paint's own `BBB:CraftQueueViewRows()` reading.
function BBB:CraftNeedsRows(carried, memo, queueRows)
    local inputs, wanted = {}, {}
    local function want(itemId, alternatives)
        if itemId ~= nil then wanted[itemId] = true end
        for _, other in ipairs(type(alternatives) == "table" and alternatives or {}) do
            wanted[other] = true
        end
    end
    for _, row in ipairs(type(queueRows) == "table" and queueRows or {}) do
        local crafts = tonumber(row.remaining) or 0
        if row.origin == "local" and row.readable and crafts >= 1 then
            inputs[#inputs + 1] = { recipe = mathInput(row), crafts = crafts }
            for _, reagent in ipairs(row.reagents) do want(reagent.itemId, reagent.alternatives) end
        elseif row.origin == "plan" and (not row.blocked or row.waiting) and not row.done
            and crafts >= 1 then
            local reagents = {}
            for _, reagent in ipairs(row.reagents or {}) do
                if reagent.itemId ~= nil and (reagent.perCraft or 0) > 0 then
                    reagents[#reagents + 1] = { itemId = reagent.itemId,
                        qty = reagent.perCraft, optional = reagent.optional }
                    want(reagent.itemId)
                end
            end
            inputs[#inputs + 1] = { recipe = { reagents = reagents }, crafts = crafts }
        end
    end
    if #inputs == 0 or not callable(self.CraftNeeds) then return {}, nil end
    local stored = callable(self.CraftStoredCounts) and self:CraftStoredCounts(wanted) or {}
    local ok, needs = pcall(self.CraftNeeds, self, { rows = inputs, carried = carried,
        stored = stored, memo = memo })
    if not ok or type(needs) ~= "table" then return {}, nil end
    local usable = memo ~= nil and callable(self.CraftQuotesUsable)
        and self:CraftQuotesUsable(memo) or false
    local rows = {}
    for _, line in ipairs(needs.lines or {}) do
        rows[#rows + 1] = {
            key = ("m:%d"):format(line.itemId), itemId = line.itemId,
            pricedId = line.figure and line.pricedId or nil,
            need = line.need, bags = line.bags, bank = line.bank, alts = line.alts,
            short = line.short, figure = line.figure, shortCost = line.shortCost,
            figures = usable,
        }
    end
    needs.figures = usable
    -- What is short first, the largest shortfall leading; then the rest by need. The
    -- item id is unique, so the order is total.
    table.sort(rows, function(a, b)
        if (a.short > 0) ~= (b.short > 0) then return a.short > 0 end
        if a.short ~= b.short then return a.short > b.short end
        if a.need ~= b.need then return a.need > b.need end
        return a.itemId < b.itemId
    end)
    return rows, needs
end

--- The Materials tab's banner. `queueRows` is the paint's queue reading: a queue that
--- holds rows the game has not listed this session (nothing to count them from yet) is
--- told which window to open, never that it is empty.
function BBB:CraftNeedsStateText(rows, queueRows)
    local count = type(rows) == "table" and #rows or 0
    if count == 0 then
        local unlisted, line = false, nil
        for _, row in ipairs(type(queueRows) == "table" and queueRows or {}) do
            if row.origin == "local" and not row.readable then
                unlisted = true
                line = line or row.professionLine
            end
        end
        if unlisted and line ~= nil then
            return BBB.FormatLabel("CRAFT_NEEDS_NOT_LISTED",
                "Open %s once so the game lists what your queue takes.", line)
        elseif unlisted then
            return label("CRAFT_NEEDS_NOT_LISTED_ANY",
                "Open your profession windows once so the game lists what your queue takes.")
        end
        return label("CRAFT_NEEDS_EMPTY",
            "Queue a recipe and what it takes shows here: what you have, what is short,"
            .. " and what that costs.")
    end
    local short = 0
    for index = 1, count do
        if (rows[index].short or 0) > 0 then short = short + 1 end
    end
    if count == 1 then
        return BBB.FormatLabel("CRAFT_NEEDS_LISTING_ONE",
            "%d material for your queue · %d short.", count, short)
    end
    return BBB.FormatLabel("CRAFT_NEEDS_LISTING", "%d materials for your queue · %d short.",
        count, short)
end

--- The counts while the Materials tab is on screen, on the title row.
function BBB:CraftNeedsFooterText(total, short)
    local count = tonumber(total) or 0
    if count == 1 then
        return BBB.FormatLabel("CRAFT_NEEDS_FOOTER_ONE", "%d material · %d short",
            count, tonumber(short) or 0)
    end
    return BBB.FormatLabel("CRAFT_NEEDS_FOOTER", "%d materials · %d short",
        count, tonumber(short) or 0)
end

--- A material's rendered name, through the item-cache ladder.
function BBB:CraftNeedName(row)
    if type(row) ~= "table" then return nil end
    return self:CraftReagentName({ itemId = row.itemId })
end

local needSelection = { key = nil }

function BBB:CraftNeedSelected() return needSelection.key end

--- Select (or deselect, with nil) a material, and repaint.
function BBB:SelectCraftNeedRow(key)
    needSelection.key = key
    view.needsSaid = nil
    if not view.fromList then view.reveal.materials = true end
    self:RefreshCraftingSection()
    return true
end

--- "Shop missing" on the Materials tab: put everything the queue is short of on the
--- crafting menu's shopping list, then open the Shopping section on it. Writes the
--- player's own list and nothing else. Answers whether anything was added or was
--- already there.
function BBB:CraftNeedsShopThis()
    local rows = view.needRows
    if type(rows) ~= "table" then
        local queueRows = self:CraftQueueViewRows(self:CraftCarried(), nil)
        rows = self:CraftNeedsRows(self:CraftCarried(), nil, queueRows)
    end
    local lines = {}
    for _, row in ipairs(rows or {}) do
        if (row.short or 0) > 0 then
            -- The tier "To buy" priced, where a price chose one.
            lines[#lines + 1] = { itemId = row.pricedId or row.itemId, short = row.short }
        end
    end
    if #lines == 0 or not callable(self.CraftShopShortfall) then return false end
    local listId, second, sentence = self:CraftShopShortfall(lines)
    view.needsSaid = shopSaid(self, listId, second, second, sentence)
    if listId == nil then
        self:RefreshCraftingSection()
        return false
    end
    openShoppingOn(self, listId)
    return true
end

local function makeNeedsProvider()
    local provider = {
        columns = NEED_COLUMNS,
        cache = UI.RowCache(NEED_COLUMNS),
        rows = {},
        index = {},
        money = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        local money = self.money[id]
        for c = 1, #NEED_COLUMNS do
            local key = NEED_COLUMNS[c].key
            local cell = cells[key]
            if cell ~= nil then
                if NEED_COLUMNS[c].cell == "num" then
                    cell:SetNumber(cache:Get(id, key))
                elseif NEED_MONEY[key] then
                    bindMoney(cell, money and money[key])
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
    end

    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local rows = self.rows
        local numeric = key ~= "item" and key ~= "age"
        local cache = self.cache
        table.sort(self.index, function(a, b)
            local av, bv
            if key == "item" or key == "age" then
                av, bv = cache:Get(a, key), cache:Get(b, key)
            elseif NEED_MONEY[key] then
                av = self.money[a] and self.money[a][key]
                bv = self.money[b] and self.money[b][key]
                if type(av) ~= "number" then av = nil end
                if type(bv) ~= "number" then bv = nil end
            elseif numeric then
                av, bv = rows[a][key], rows[b][key]
            end
            if av == bv then return a < b end
            if av == nil then return false end
            if bv == nil then return true end
            if ascending then return av < bv end
            return av > bv
        end)
        return true
    end

    function provider:setFilter(text)
        local wanted = (type(text) == "string" and text ~= "") and text:lower() or nil
        local write = 0
        for i = 1, #self.rows do
            local keep = wanted == nil
            if not keep then
                local hay = self.cache:Get(i, "item")
                keep = type(hay) == "string" and hay:lower():find(wanted, 1, true) ~= nil
            end
            if keep then
                write = write + 1
                self.index[write] = i
            end
        end
        for i = write + 1, #self.index do self.index[i] = nil end
        return true
    end

    function provider:Fill(rows, owner)
        self.rows = rows or {}
        self.money = {}
        local cache = self.cache
        cache:InvalidateAll()
        local figures = false
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "item", owner:CraftNeedName(row))
            memo(cache, i, "need", row.need)
            memo(cache, i, "bags", row.bags)
            memo(cache, i, "bank", row.bank)
            memo(cache, i, "alts", row.alts)
            memo(cache, i, "short", row.short)
            if row.figures then
                -- A short material nothing prices is the muted mark (`false`), never a
                -- blank: `(short > 0) and (shortCost or false) or nil` turned its false
                -- into nil and left the cell empty.
                local shortCost = nil
                if (row.short or 0) > 0 then shortCost = row.shortCost or false end
                self.money[i] = {
                    unit = row.figure and row.figure.copper or false,
                    shortCost = shortCost,
                }
                -- The source and age of the one figure both money cells are made of.
                memo(cache, i, "age", owner:CraftFigureAgeText(row.figure))
                figures = true
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        self.columns = owner:CraftListColumns(NEED_COLUMNS, figures, cache, #self.rows)
        return true
    end

    function provider:RowAtOrdinal(i) return self.rows[tonumber(i) or 0] end

    function provider:RowFor(key)
        for i = 1, #self.rows do
            if self.rows[i].key == key then return self.rows[i] end
        end
        return nil
    end

    installLookups(provider)
    return provider
end

-- The Materials tab's detail: the selected material's name, its unit figure beside
-- its source and age, and where else the account holds it.

local function buildNeedsDetail(parent)
    local panel = UI.Panel(parent, {})
    if panel == nil then return nil end
    pinAcross(panel, parent, DETAIL.TITLE_HEIGHT + 2 * PANE.PADDING)
    panel.stack = UI.Stack(panel, {
        padding = PANE.PADDING, gap = PANE.GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } },
    })
    local stack = panel.stack
    if stack == nil then return nil end
    local host = stack:Host()
    panel.title = UI.Label(host, { font = "head", color = "text.hi" })
    stack:Add(panel.title, { height = DETAIL.TITLE_HEIGHT })
    panel.unit = figureLine(host, PANE.MONEY_HEIGHT, PANE.NAME_WIDTH)
    panel.unitLine = panel.unit.line
    panel.unitName, panel.unitValue, panel.unitSource =
        panel.unit.name, panel.unit.value, panel.unit.source
    stack:Add(panel.unit.line, { height = PANE.MONEY_HEIGHT })
    panel.lines = {}
    for index = 1, DETAIL.NEED_LINES do
        local line = UI.Label(host, { font = "small", color = "text.mid" })
        panel.lines[index] = line
        panel["line" .. index] = line
        stack:Add(line, { measure = true, min = DETAIL.LINE_HEIGHT })
    end
    function panel:ContentHeight()
        local cap = materialLineCap(view.panes and view.panes.materials or nil, 1,
            DETAIL.NEED_LINES, DETAIL.LINE_HEIGHT)
        for index = 1, #self.lines do
            local text = call(self.lines[index], "GetText")
            setShown(self.lines[index], index <= cap and type(text) == "string" and text ~= "")
        end
        return self.stack:Reflow()
    end
    return panel
end

local function paintNeedsDetail(self, rows)
    local panel = view.needDetail
    if panel == nil then return nil end
    -- Hidden under an empty list, as the Recipes tab's detail is.
    setShown(panel, #rows > 0)
    if panel.title then panel.title:SetUntrusted(nil) end
    clearFigureLine(panel.unit)
    for index = 1, #panel.lines do panel.lines[index]:SetUntrusted(nil) end
    local row = nil
    for index = 1, #rows do
        if rows[index].key == needSelection.key then row = rows[index] end
    end
    if row == nil then
        if panel.title then
            panel.title:SetUntrusted(label("CRAFT_NEEDS_NO_SELECTION",
                "Select a material to see where else you hold it."))
            PANE.prompt(panel.title, true)
        end
        return nil
    end
    if panel.title then
        panel.title:SetUntrusted(self:CraftNeedName(row))
        PANE.prompt(panel.title, false)
    end
    if row.figures and row.figure ~= nil then
        paintFigureLine(panel.unit, FIGURE_TEXT.each(), row.figure.copper,
            self:CraftFigureText(row.figure, true))
    end
    local lines = {}
    for _, prereq in ipairs(self:CraftBomPrerequisites(("i:%d"):format(row.itemId))) do
        local text = self:CraftBomPrereqText(prereq)
        if text ~= nil then lines[#lines + 1] = text end
    end
    if #lines == 0 then
        -- The places CraftBomPrerequisites counts: this character's banks and mail,
        -- the account's shared banks, and the other characters.
        lines[1] = label("CRAFT_NEEDS_HELD_NOWHERE",
            "None in your banks, your mail or on your other characters.")
    end
    for index = 1, #panel.lines do panel.lines[index]:SetUntrusted(lines[index]) end
    return row
end

-- The Materials tab's footer: its one press, and what the shortfall costs.
local function paintNeedsFooter(self, rows, needs)
    local footer = view.needFooter
    if footer == nil then return end
    local short = 0
    for index = 1, #(rows or {}) do
        if (rows[index].short or 0) > 0 then short = short + 1 end
    end
    local shop = footer.shop
    if shop ~= nil then
        shop:SetKey("CRAFT_NEEDS_SHOP", "Shop missing")
        if short > 0 and callable(self.CraftShopShortfall) then
            shop:SetReason(nil)
        else
            shop:SetReason("CRAFT_NEEDS_SHOP_NONE", "nothing on your queue is short.")
        end
    end
    local figures = type(needs) == "table" and needs.figures and short > 0
    local total = (figures and (needs.total or 0) > 0) and needs.total or nil
    local note = view.needsSaid
    if note == nil and figures then
        -- The total is a sum of figures, so it names the oldest of them — and where a
        -- short material has no price, says so BESIDE that age rather than in its
        -- place: a total missing its age is a figure with no source.
        local parts = {}
        for index = 1, #rows do
            if (rows[index].short or 0) > 0 then
                parts[#parts + 1] = { figure = rows[index].figure }
            end
        end
        note = self:CraftOldestText({ parts = parts }, true)
        if (needs.unpriced or 0) > 0 then
            local unpriced = BBB.FormatLabel("CRAFT_NEEDS_UNPRICED", "plus %d with no price",
                needs.unpriced)
            note = note and (note .. " · " .. unpriced) or unpriced
        end
        -- Set off from the total it follows: the bar lays the note straight after
        -- "… total", and unled it read on as "total oldest price: …".
        if total ~= nil and note ~= nil then note = "· " .. note end
    end
    -- The total of the list's To buy column and its age on the bar's context line,
    -- beside the press that buys it; no bar under a list with no row (its empty view
    -- says what to do).
    setShown(footer, #(rows or {}) > 0)
    if callable(footer.SetContext) then
        footer:SetContext({
            total = total,
            noteResolver = note ~= nil and function() return note end or nil,
        })
    end
end

-- ── The action bars and the adapter's presses ───────────────────────────────
--
-- SPEC 2026-09-22 SECTION 3.6: the queue and the Recipes tab end in a UI.ActionBar
-- whose primary slot holds CraftAdapter.lua's OWN press — THREE lanes, three presses:
-- the plan's task (`queue`), the player's own queued row (`queueLocal`, the queue's
-- second bar, shown instead of the first over a row of the player's own) and the
-- Recipes tab's craft (`recipes`). The two local lanes are two of the adapter's local
-- records (`CraftMountLocalConfirm(panel, point, lane)`), so one never commits what
-- the other resolved. The adapter's
-- API is unchanged — it is handed a panel-shaped frame and hangs its press, its
-- reason line and (the queue's) batch line off it — and this file does the rest:
--
--   * the press moves into the bar's primary slot (SetParent, then SetPrimary), where
--     the bar sizes and places it and renders its states;
--   * the two lines stay on the frame the adapter was handed, which the bar keeps
--     HIDDEN: they are placed for a standalone pane, beside and above a 150-px press,
--     and drawn there they would run over the bar's context line. Their WORDS are
--     the bar's: the batch (or the reason) as the context note, and the reason as the
--     state line's sentence where the press stood down or stopped;
--   * the handles stay on the host the adapter was handed (`bar.adapterHost`), the one
--     frame the adapter itself updates when its ladder rebuilds a press. The presses
--     are read through `BBB:CraftConfirmButton()` and `BBB:CraftLocalConfirmButton()`
--     and the lines through that host, never through a copy on a pane: a copy taken
--     at build went on holding the refused press after the rebuild replaced it.
--
-- NOTHING HERE PRESSES ANYTHING. Arming is CraftAdapter.lua's and the click is the
-- player's; this file decides only WHEN a paint may re-arm, which is never over a
-- press whose call is in flight (A8-2), never over a stop the player has not read
-- (A8-3), never over a craft nobody saw end until the player says they checked, and
-- never over a task with nothing left to craft.
local LANES = { "queue", "queueLocal", "recipes" }
local LANE_PRESS = {
    queue = { key = "craftNext", reason = "craftReason", batch = "craftBatch" },
    queueLocal = { key = "craftLocal", reason = "craftLocalReason", batch = "craftBatch" },
    recipes = { key = "craftLocal", reason = "craftLocalReason" },
}
-- The adapter's own name for each local lane's record.
local ADAPTER_LANE = { queueLocal = "queue", recipes = "recipes" }

-- The bar a lane's press stands in.
local function laneBar(lane)
    if lane == "queue" then return view.bar end
    if lane == "queueLocal" then return view.queueLocalBar end
    return view.bomBar
end

-- A press is in flight while the game has its call: pending, or waiting on the game's
-- own confirmation. Nothing a paint does may reach it then.
local IN_FLIGHT = { pending = true, blizzard_confirm = true }

-- The states whose sentence is the ADAPTER's refusal where it wrote one: the stop a
-- click's revalidation raised (the widget knows only that something changed) and the
-- stand-down a refused perform leaves.
local ADAPTER_STOP_KINDS = { review = true, disarmed = true }

-- The lane's press as the ADAPTER holds it: what CraftArmConfirm arms and a click
-- commits through, whichever frame it was mounted on.
local function lanePress(self, lane)
    local getter = lane == "queue" and self.CraftConfirmButton or self.CraftLocalConfirmButton
    if not callable(getter) then return nil end
    local ok, press = pcall(getter, self, ADAPTER_LANE[lane])
    if ok and type(press) == "table" then return press end
    return nil
end

local function pressPhase(press)
    if press == nil or not callable(press.Phase) then return nil end
    local ok, phase = pcall(press.Phase, press)
    if ok then return phase end
    return nil
end

local function pressContext(press)
    if press == nil or not callable(press.Context) then return nil end
    local ok, ctx = pcall(press.Context, press)
    if ok and type(ctx) == "table" then return ctx end
    return nil
end

local function laneInFlight(self, lane)
    return IN_FLIGHT[pressPhase(lanePress(self, lane))] == true
end

local function anyPressInFlight()
    for i = 1, #LANES do
        if laneInFlight(BBB, LANES[i]) then return true end
    end
    return false
end

-- Stand a lane's press down, unless its call is in flight: a disarm there voided the
-- press's deadline and refusal probe and re-enabled it over its own call. Answers
-- whether it stood down.
disarmLane = function(self, lane)
    if laneInFlight(self, lane) then return false end
    local disarm = lane == "queue" and self.CraftDisarmConfirm or self.CraftDisarmLocalConfirm
    if callable(disarm) then pcall(disarm, self, ADAPTER_LANE[lane]) end
    return true
end

--- The BATCH a request names: what one press over it asks the client for before the
--- click re-reads the bags — the quantity (a plan task's own remainder where the request
--- carries none), bounded by the request's cast limit and this client's cast ceiling.
--- `pressMakes`'s arithmetic and the adapter's own (`casts`, CraftAdapter.lua), so it
--- is the number the surface states beside the press. nil for no request. A method
--- rather than a local: this file's main chunk is at Lua's 200-local ceiling.
function BBB:CraftRequestBatch(request)
    if type(request) ~= "table" then return nil end
    local ceiling = tonumber(BBB.CRAFT_MAX_CASTS_PER_CONFIRM) or 1
    if ceiling ~= ceiling or ceiling < 1 then ceiling = 1 end
    local n = tonumber(request.qty) or ceiling
    local limit = tonumber(request.castLimit)
    if limit ~= nil and limit < n then n = limit end
    if ceiling < n then n = ceiling end
    if n < 1 then n = 1 end
    return math.floor(n)
end

-- Whether the request a press is HOLDING still says what the surface now states over
-- the same row: the same batch (`BBB:CraftRequestBatch`), the same materials and (a
-- task's) the same revision. The MATERIALS are what the request says the recipe
-- consumes per craft.
local function sameStatement(lane, held, fresh)
    if type(held) ~= "table" or type(fresh) ~= "table" then return true end
    local function batch(request) return BBB:CraftRequestBatch(request) end
    local function signature(request)
        local parts = {}
        local list = type(request.reagents) == "table" and request.reagents or {}
        for index = 1, #list do
            local entry = list[index]
            parts[index] = type(entry) == "table"
                and (tostring(entry.k) .. "x" .. tostring(entry.q)) or "?"
        end
        return table.concat(parts, ",")
    end
    if batch(held) ~= batch(fresh) then return false end
    if lane == "queue" then return held.taskRevision == fresh.taskRevision end
    return signature(held) == signature(fresh)
end

-- Whether a paint may (re)arm a lane's press over `rowKey`: never while its call is
-- in flight, and never over a stop it is showing for that same row — an incidental
-- repaint (a bag change, an item's name arriving) re-arming it erased the stop and
-- its reason before the player read them. Another row is the player moving on.
--
-- AND THE SAME ROW STATING A DIFFERENT BATCH IS THE PLAYER MOVING ON TOO. A stop keeps
-- the request the press was armed with, and the press's "Review" click re-runs THAT
-- request: after the player stepped the quantity from ten to two, the line under the
-- stepper said "make 2" while the click asked the client for ten — on WoW Forever,
-- where one press casts the whole batch, more crafts and materials than the player
-- confirmed. `fresh` is the request this paint would arm now; where the batch it states
-- (or the materials, or a task's revision) differs from the held one, the stop is about
-- something no longer on screen and the press is re-armed over what is.
armableLane = function(self, lane, rowKey, fresh)
    local press = lanePress(self, lane)
    local phase = pressPhase(press)
    if IN_FLIGHT[phase] then return false end
    if phase == "review" then
        local ctx = pressContext(press)
        local held
        if lane == "queue" then
            held = ctx and ctx.taskUid or nil
        else
            held = ctx and type(ctx.request) == "table" and ctx.request.key or nil
        end
        if held ~= nil and held == rowKey
            and sameStatement(lane, ctx and ctx.request or nil, fresh) then
            return false
        end
    end
    return true
end

-- One of the adapter's own lines, as text, or nil where it says nothing.
local function adapterLine(host, key)
    local region = type(host) == "table" and key ~= nil and host[key] or nil
    if region == nil or not callable(region.GetText) then return nil end
    local ok, text = pcall(region.GetText, region)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The context note a lane's bar carries: the adapter's reason where the press would
-- refuse, else the batch it makes. While the bar shows a stop the reason is already
-- its sentence, so the note keeps the batch alone.
--
-- THE QUEUE'S BATCH IS SAID IN THE SECTION'S OWN SENTENCE. The adapter's batch line
-- ("this makes 2.") was written to follow a name on a pane, and over a selected row
-- the bar carries no name (the pane above titles it), so the line stood alone as a
-- lower-case fragment. The adapter's line still decides WHETHER a batch is stated: it
-- writes one only over a press its own revalidation would run. The count is the
-- batch the press's request names (`BBB:CraftRequestBatch`), the adapter's own
-- arithmetic over the same request.
local function laneNote(lane)
    local bar = laneBar(lane)
    if bar == nil then return nil end
    local spec = LANE_PRESS[lane]
    local batch = nil
    if lane == "recipes" then
        -- The Recipes tab's own line for the quantity on its stepper ("Make 3 · each
        -- press makes 2").
        batch = view.recipesCast
    elseif spec.batch ~= nil and adapterLine(bar.adapterHost, spec.batch) ~= nil then
        local ctx = pressContext(lanePress(BBB, lane))
        local casts = BBB:CraftRequestBatch(ctx and ctx.request or nil)
        if casts ~= nil then
            batch = BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES", "This makes %d.", casts)
        end
    end
    local kind = callable(bar.State) and bar:State() or nil
    -- A state line on screen already says the reason (a stop, a stand-down, a press
    -- that will stop), so the note keeps the batch alone: one reason, said once
    -- (crafting-11).
    if kind ~= nil and kind ~= "idle" and kind ~= "ready" then return batch end
    return adapterLine(bar.adapterHost, spec.reason) or batch
end

local function queueNote() return laneNote("queue") end
local function queueLocalNote() return laneNote("queueLocal") end
local function recipesNote() return laneNote("recipes") end

-- ── What the bar says about a press, where the adapter has no word ──────────
--
-- Sentences the section says itself, because each is about how the LAST press ended
-- or whether a row has a press at all — never about whether the next click could
-- run, which is the adapter's question and the adapter's words. Plus the caption of
-- the player's own check: a key handed to a button through its opts is invisible to
-- the locale scanner, so the pair is spelled at a resolver here too.
local PRESS_TEXT = {
    unknown = function()
        return label("CRAFT_OUTCOME_UNKNOWN",
            "The game never said whether that craft happened."
            .. " Check your bags before crafting again.")
    end,
    done = function()
        return label("CRAFT_TASK_DONE", "this task is done; nothing is left to craft.")
    end,
    elsewhere = function()
        return label("CRAFT_MADE_ELSEWHERE",
            "this recipe is made in the game's own window; this list cannot craft it.")
    end,
    -- The craft adapter's own condition-8 sentence, so the stand-down before a press
    -- and the stop a press would meet say one thing.
    slotted = function()
        if callable(BBB.CraftStopText) then
            local ok, text = pcall(BBB.CraftStopText, BBB, "revalidation_diff",
                { condition = 8 })
            if ok and type(text) == "string" and text ~= "" then return text end
        end
        return BBB:CraftPressText("elsewhere")
    end,
    checked = function() return label("CRAFT_UNKNOWN_CHECKED", "I checked my bags") end,
}

--- A sentence the section's action bars say about a press: `unknown` (an outcome
--- nobody saw), `done` (a task whose crafts are all counted), `elsewhere` (a recipe
--- this lane cannot craft) and `slotted` (one whose quality slot it cannot fill), or
--- `checked`, the caption of the player's own check. nil for an id this build does
--- not ship.
function BBB:CraftPressText(id)
    local entry = type(id) == "string" and PRESS_TEXT[id] or nil
    if entry == nil then return nil end
    return entry()
end

--- Whether a row's recipe has a slot the craft lane cannot pin — a quality tier, an
--- optional or a finishing slot (CraftAdapter.lua's condition 8, read before any
--- press). Answers false where the recipe has no spell id or no adapter can say.
function BBB:CraftRowSlotted(row)
    local spellId = type(row) == "table" and tonumber(row.spellId) or nil
    if spellId == nil or not callable(self.CraftUnpinnedSlot) then return false end
    local ok, slot = pcall(self.CraftUnpinnedSlot, self, spellId)
    return ok and slot ~= nil
end

--- Whether a row's recipe is cast on a target (an enchant) rather than made — the
--- adapter's condition 7, read before any press. The walk's own `produces` answers
--- first, then the character's recipe index, which keeps what the walk read of the
--- recipe (CraftQueue.lua `BBB:CraftKnownOnTarget`): the client answers a Retail
--- recipe's type only while its profession is the loaded window, and a stored row is
--- read after another window opened or a /reload. Otherwise the adapter's reading of
--- the write family. False where none can say.
function BBB:CraftRowTargetBound(row)
    if type(row) ~= "table" then return false end
    if row.produces == "target" then return true end
    if tonumber(row.spellId) ~= nil and callable(self.CraftKnownOnTarget) then
        local ok, known = pcall(self.CraftKnownOnTarget, self,
            ("s:%d"):format(tonumber(row.spellId)))
        if ok and known == true then return true end
    end
    if not callable(self.CraftCastsOnTarget) then return false end
    local ok, bound = pcall(self.CraftCastsOnTarget, self, row.spellId, row.outputItemId)
    return ok and bound == true
end

local function unknownText() return BBB:CraftPressText("unknown") end

-- ── What a lane holds for the row on screen ─────────────────────────────────
--
-- Two things stand between a row and a re-armed press that are not the adapter's to
-- say, because each is about how the LAST press ended:
--
--   * AN OUTCOME NOBODY SAW. The craft may have happened — one of the game's own
--     windows held the press while the adapter's watch ran out, or the client said
--     nothing at all — so the lane HOLDS the row: the press stays down, greyed and
--     holding nothing, and the bar says what to check, until the player's own "I
--     checked my bags" lifts it. The confirm widget latches a TASK for exactly this
--     (`UI.IsUnknownLatched`), which is the plan press's hold; the two local
--     lanes (Recipes, and the queue's own rows) have no task, so this file holds the
--     RECIPE (`localUnknown`), one hold for both, bounded the way
--     the widget bounds its own. A press that re-armed by itself here is how one
--     craft gets made twice.
--   * A STOP THE GAME NAMED (`said`): a cast it refused. Nothing was made — that is
--     an observed outcome — so the press IS offered again, but the stop's sentence
--     stays on the bar through the repaint that re-arms it, until the player presses
--     again or moves to another row.
local localUnknown, localUnknownCount = {}, 0
local MAX_LOCAL_UNKNOWN = 64
local said = {}

-- The row a lane's press is armed over: the queue's task uid, the local lane's
-- recipe key.
local function pressKey(lane, ctx)
    if type(ctx) ~= "table" then return nil end
    if lane == "queue" then return ctx.taskUid end
    local request = ctx.request
    return type(request) == "table" and request.key or nil
end

local function holdLocalUnknown(key)
    if key == nil or localUnknown[key] then return end
    if localUnknownCount >= MAX_LOCAL_UNKNOWN then
        -- At the cap the set is dropped whole, as the widget drops its own: a
        -- half-remembered hold is worse than a stated forget.
        localUnknown, localUnknownCount = {}, 0
    end
    localUnknown[key] = true
    localUnknownCount = localUnknownCount + 1
end

local function releaseLocalUnknown(key)
    if key == nil or not localUnknown[key] then return end
    localUnknown[key] = nil
    localUnknownCount = localUnknownCount - 1
end

laneHeld = function(lane, key)
    if key == nil then return false end
    if lane == "queue" then
        return callable(UI.IsUnknownLatched) and UI.IsUnknownLatched(key) == true
    end
    -- ONE hold for a recipe, whichever local press made the craft nobody saw end:
    -- the Recipes tab's press and the queue's craft the same thing.
    return localUnknown[key] == true
end

-- The adapter's reason line on a lane's bar. Written here only for a stop this file
-- settles itself (`checkFlights`), and BEFORE the widget renders it: the bar voices
-- that line.
local function setLaneReason(lane, text)
    local bar = laneBar(lane)
    local host = bar and bar.adapterHost or nil
    local region = type(host) == "table" and host[LANE_PRESS[lane].reason] or nil
    if region == nil or not callable(region.SetUntrusted) then return false end
    return (pcall(region.SetUntrusted, region, text))
end

-- Stand a lane's press down over a row it must not act on — greyed and holding
-- nothing — with the bar saying why under the kind's own title. Never over a call in
-- flight (`disarmLane`). Answers whether it stood down.
standDownLane = function(self, lane, kind, because)
    if not disarmLane(self, lane) then return false end
    said[lane] = nil
    local press = lanePress(self, lane)
    if press ~= nil and callable(press.SetUIEnabled) then
        pcall(press.SetUIEnabled, press, false)
    end
    local bar = laneBar(lane)
    if bar ~= nil and callable(bar.SetState) then
        pcall(bar.SetState, bar, kind, { becauseResolver = because })
    end
    return true
end

-- Say again what the bar said about the last press on `key`, over the press a paint
-- just re-armed. A stop said about another row is dropped: the player moved on.
sayAgain = function(lane, key, because)
    local held = said[lane]
    if held ~= nil and held.key ~= key then
        said[lane] = nil
        held = nil
    end
    local bar = laneBar(lane)
    if bar == nil or not callable(bar.SetState) then return end
    if held ~= nil then
        pcall(bar.SetState, bar, held.kind, { becauseResolver = held.because })
        return
    end
    -- ARMED, AND THE ADAPTER ALREADY KNOWS THE PRESS WILL STOP (the profession window
    -- this craft needs is shut, say): the press stays armed so its click shows the
    -- stop, but the bar says so first, as the player's move under the warn glyph,
    -- rather than in the quiet note beside a gold press that looked ready (crafting-4).
    local reason = adapterLine(bar.adapterHost, LANE_PRESS[lane].reason)
    if reason ~= nil and pressPhase(lanePress(BBB, lane)) == "armed" then
        -- `because`, where the caller has a sentence naming more than the adapter's
        -- (the profession window by name).
        pcall(bar.SetState, bar, "guided",
            { becauseResolver = because or function() return reason end })
    end
end

-- The player's "I checked my bags": the ONLY way out of an outcome nobody saw, and
-- the re-review it stands for. It presses nothing and settles nothing. It lifts the
-- lane's hold on the row on screen and repaints, and the repaint arms the press over
-- a fresh reading: the next craft is still the player's next press, revalidated
-- inside that click like every other.
local function acknowledgeUnknown(lane)
    view.clearArmed = nil
    if lane == "queue" then
        local key = BBB:CraftSelected(BBB:CraftPlanSequence())
        if key ~= nil and callable(UI.ClearUnknownLatch) then
            pcall(UI.ClearUnknownLatch, key)
        end
    elseif lane == "queueLocal" then
        releaseLocalUnknown(view.queueLocalKey)
    else
        releaseLocalUnknown(bomSelection.key)
    end
    said[lane] = nil
    BBB:RefreshCraftingSection()
    return true
end

-- A bar's secondary slot: the player's check while the row on screen is held, and
-- the slot's own press otherwise (the Recipes tab's "Queue", the queue's "Remove";
-- nothing on the plan's bar). Swapped only when it changes, because a re-mount redraws the press.
local function paintCheck(bar, held, check, other)
    if bar == nil or not callable(bar.SetSecondary) or not callable(bar.Secondary) then
        return
    end
    local wanted = other
    if held and check ~= nil then wanted = check end
    if bar:Secondary() == wanted then return end
    pcall(bar.SetSecondary, bar, wanted)
end

-- ── Following a craft to its outcome ────────────────────────────────────────
--
-- The press's own pending window used to be voided by the repaint the craft's own
-- bag change caused (A8-2 above); with that gone the window runs to its end. The
-- press follows the adapter's own observation: the moment the adapter has closed its
-- window, the press is settled from what the adapter SETTLED ON for the batch this
-- press's click opened (`BBB:CraftBatchOutcome`). `flights` holds, per lane, that
-- batch's number, taken when the press went pending, and the readings a settlement
-- with no record behind it falls back on.
local flights = {}

local function craftProgress(self, taskUid, revision)
    if not callable(self.CraftProgress) then return 0 end
    local ok, crafts = pcall(self.CraftProgress, self, taskUid, revision)
    return (ok and tonumber(crafts)) or 0
end

local function craftLatched(self)
    if not callable(self.CraftLatched) then return false end
    local ok, latched = pcall(self.CraftLatched, self)
    return ok and latched == true
end

local function batchSerial(self)
    if not callable(self.CraftBatchSerial) then return nil end
    local ok, serial = pcall(self.CraftBatchSerial, self)
    if ok and type(serial) == "number" then return serial end
    return nil
end

-- The reading a settlement is read against, taken ONCE per press. The press says
-- "pending" a second time when one of the game's own windows it waited behind goes
-- away, and by then the other lane may have opened a newer batch — so a flight
-- already taken for the context this press holds is kept. A new arm is a new table.
local function noteFlight(self, lane)
    local ctx = pressContext(lanePress(self, lane))
    local taken = flights[lane]
    if taken ~= nil and ctx ~= nil and taken.ctx == ctx then return end
    local request = ctx and ctx.request or nil
    local flight = { lane = lane, ctx = ctx, key = pressKey(lane, ctx),
        serial = batchSerial(self), latched = craftLatched(self) }
    if type(request) == "table" then
        if lane == "queue" then
            flight.taskUid, flight.revision = request.taskUid, request.taskRevision
            flight.crafts = craftProgress(self, flight.taskUid, flight.revision)
        else
            flight.itemId = tonumber(request.itemId)
            if flight.itemId ~= nil then
                flight.carried = self:CraftCarried().byId[flight.itemId] or 0
            end
        end
    end
    flights[lane] = flight
end

-- What the adapter observed, in the widget's outcome words. The adapter's OWN
-- settlement of this press's batch is the answer: `confirmed` where it booked crafts,
-- `cancelled` for an interruption it saw, `failed` with its word for a cast the game
-- stopped, and `unknown` where its window closed on nothing. A client refusal that
-- latched the family is the widget's `refused_by_client`. With no settlement on
-- record, crafts the task booked (or, on the plan-free lane, the product the bags
-- gained) are still evidence of a craft, and nothing else is evidence of anything —
-- so the answer is `unknown`, NEVER `cancelled`: that word re-arms the press, and a
-- craft nobody saw end may have happened — the next press used to make it twice.
local function flightResult(self, flight)
    if flight == nil then return "unknown" end
    if craftLatched(self) and not flight.latched then return "failed", "refused_by_client" end
    if flight.serial ~= nil and callable(self.CraftBatchOutcome) then
        local ok, result, reason, crafts = pcall(self.CraftBatchOutcome, self, flight.serial)
        if ok and result == "failed" then return "failed", reason or "unknown_failure" end
        if ok and (result == "confirmed" or result == "cancelled" or result == "unknown") then
            return result, reason, tonumber(crafts)
        end
    end
    if flight.lane == "queue" then
        if flight.taskUid ~= nil
            and craftProgress(self, flight.taskUid, flight.revision) > (flight.crafts or 0) then
            return "confirmed"
        end
    elseif flight.itemId ~= nil then
        if (self:CraftCarried().byId[flight.itemId] or 0) > (flight.carried or 0) then
            return "confirmed"
        end
    end
    return "unknown"
end

-- The craft's own sentence for a word, or nil where it has none.
local function refusalSentence(self, code)
    if not callable(self.CraftRefusalText) then return nil end
    local ok, text = pcall(self.CraftRefusalText, self, code)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

local function adapterBusy(self)
    if not callable(self.CraftObserve) then return false end
    local ok, answer = pcall(self.CraftObserve, self)
    return ok and answer == "pending"
end

-- Settle every press whose call the adapter has finished observing. One batch at a
-- time for both lanes, so a window still open answers for both.
local function checkFlights(self)
    if adapterBusy(self) then return false end
    local settled = false
    for i = 1, #LANES do
        local lane = LANES[i]
        local flight = flights[lane]
        local press = lanePress(self, lane)
        if IN_FLIGHT[pressPhase(press)] and callable(press.Settle) then
            local result, code, crafts = flightResult(self, flight)
            -- A queued recipe keyed by its RESULT ITEM counts down here, on the crafts
            -- the adapter booked; a spell-keyed one counts on its own casts
            -- (CraftQueue.lua's cast watch), so no craft is ever counted twice.
            if result == "confirmed" and flight ~= nil and lane ~= "queue"
                and type(flight.key) == "string" and flight.key:match("^i:%d+$")
                and (crafts or 0) > 0 and callable(self.CraftQueueRecordCrafted) then
                pcall(self.CraftQueueRecordCrafted, self, flight.key, crafts)
            end
            local sentence = result == "failed" and code ~= "refused_by_client"
                and refusalSentence(self, code) or nil
            if sentence ~= nil then
                -- A stop the game NAMED, in the craft's own words: on the lane's reason
                -- line before the widget renders the stop (the bar voices that line),
                -- and kept for the repaint that offers the press again.
                setLaneReason(lane, sentence)
                said[lane] = {
                    key = pressKey(lane, pressContext(press)),
                    kind = "disarmed",
                    because = function() return refusalSentence(BBB, code) end,
                }
            end
            pcall(press.Settle, press, result, code)
            settled = true
        elseif flight ~= nil and laneHeld(lane, flight.key)
            and flightResult(self, flight) == "confirmed" then
            -- The press's own deadline gave up before the adapter answered (a slow
            -- cast); the adapter's observation is the fresh one that lifts the hold.
            if lane == "queue" then
                if callable(UI.ClearUnknownLatch) then
                    pcall(UI.ClearUnknownLatch, flight.key)
                end
            else
                releaseLocalUnknown(flight.key)
            end
        end
        flights[lane] = nil
    end
    return settled
end

-- The bar SPEAKS the adapter's lines. Every state the press renders arrives through
-- the bar's own SetState — including the stop its own click raised, which no paint of
-- this file sees — so that is where the adapter's reason becomes the sentence, where
-- the reading a settlement compares against is taken, and where the note is re-read.
local function voiceBar(bar, lane)
    if bar == nil or bar._craftVoiced or not callable(bar.SetState) then return end
    bar._craftVoiced = true
    local render = bar.SetState
    bar.SetState = function(self, kind, model)
        local reason = ADAPTER_STOP_KINDS[kind]
            and adapterLine(self.adapterHost, LANE_PRESS[lane].reason) or nil
        if reason ~= nil then
            model = {
                titleResolver = type(model) == "table" and model.titleResolver or nil,
                becauseResolver = function() return reason end,
            }
        elseif kind == "unknown" then
            -- AN OUTCOME NOBODY SAW, whichever path settled it — this file following
            -- the adapter, or the widget's own deadline — said in the craft's words.
            -- The local lane's row is held HERE, the one place both paths pass while
            -- the press still names what it was pressed over: the widget latches a
            -- task, and that lane has none.
            if lane ~= "queue" then
                holdLocalUnknown(pressKey(lane, pressContext(lanePress(BBB, lane))))
            end
            said[lane] = nil
            model = { becauseResolver = unknownText }
        end
        local answer = render(self, kind, model)
        if kind == "pending" then
            -- A new press is a new story: what the bar said about the last one goes.
            said[lane] = nil
            noteFlight(BBB, lane)
        end
        local note = self.contextNote
        if note ~= nil and callable(note.Refresh) then pcall(note.Refresh, note) end
        return answer
    end
end

-- Mount the adapter's press in a bar: its lines on a hidden host, the press in the
-- primary slot. Answers the host.
local function mountPress(bar, mount, key)
    if bar == nil or type(bar.slots) ~= "table" or not callable(mount) then return nil end
    local host = UI.Frame(bar)
    if host == nil then return nil end
    call(host, "Hide")
    bar.adapterHost = host
    pcall(mount, BBB, host)
    local press = host[key]
    if type(press) == "table" then
        call(press, "SetParent", bar.slots.primary)
        if callable(bar.SetPrimary) then pcall(bar.SetPrimary, bar, press) end
    end
    return host
end

-- Show or hide a bar, and give it the task's own context: its item and the note. A
-- press in flight keeps the context it was pressed over.
local function paintBar(self, bar, lane, shown, item, note)
    if bar == nil then return end
    setShown(bar, shown)
    if not callable(bar.SetContext) or laneInFlight(self, lane) then return end
    if shown then
        pcall(bar.SetContext, bar, { item = item, noteResolver = note })
    elseif callable(bar.ClearContext) then
        pcall(bar.ClearContext, bar)
    end
end

-- ── Selection mirroring (spec section 2.2) ──────────────────────────────────
--
-- The section's selection is its own store (by task key), and the list's highlight
-- is the list's (by ordinal). A selection changed anywhere but a row click — the
-- Tasks section's jump, a slash arm, a plan replacement that took the task away — is
-- mirrored into the list on the next paint, so the highlight is on the selected row
-- or on none; one made from elsewhere also scrolls the row into view.
local function mirrorSelection(list, provider, key, lane)
    local reveal = view.reveal[lane]
    view.reveal[lane] = nil
    if list == nil or provider == nil or not callable(provider.OrdinalFor) then return end
    if not callable(list.Selection) or not callable(list.SetSelection) then return end
    local ordinal = provider:OrdinalFor(key)
    local current = list:Selection()
    local same = (ordinal == nil and #current == 0)
        or (#current == 1 and current[1] == ordinal)
    if not same then
        -- LATCHED: the list announces the change it was handed, and the handler
        -- that turns an announcement into a selection must not hear its own echo.
        view.mirroring = true
        pcall(list.SetSelection, list, ordinal ~= nil and { ordinal } or {})
        view.mirroring = nil
    end
    if reveal and ordinal ~= nil and callable(list.VisibleRange)
        and callable(list.ScrollToId) then
        local index = provider:indexOfId(ordinal)
        local first, last = list:VisibleRange()
        if index ~= nil and (index < (first or 0) or index > (last or 0)) then
            pcall(list.ScrollToId, list, ordinal)
        end
    end
end

-- The key a list's announced selection names, through its provider.
local function listPick(list, provider)
    local ordinal
    if type(list) == "table" and callable(list.Selection) then
        local ok, ids = pcall(list.Selection, list)
        if ok and type(ids) == "table" then ordinal = ids[1] end
    end
    local row = ordinal ~= nil and provider ~= nil and provider:RowAtOrdinal(ordinal) or nil
    return row and row.key or nil
end

-- The three lists announce a selection by handing back THEMSELVES (UI/List.lua's
-- `announceSelection`), so the ids are read off the list — ORDINALS, which the
-- provider maps back to the row's own key. `fromList` tells the selection setters
-- the row is already on screen, so nothing scrolls under the player's pointer.
local function onQueuePick(list)
    if view.mirroring then return end
    view.fromList = true
    pcall(BBB.SelectCraftRow, BBB, listPick(list, view.provider))
    view.fromList = nil
end

local function onGatherPick(list)
    if view.mirroring then return end
    view.fromList = true
    pcall(BBB.SelectCraftGatherRow, BBB, listPick(list, view.gatherProvider))
    view.fromList = nil
end

local function onBomPick(list)
    if view.mirroring then return end
    -- A pick in the list is a click outside the chooser's open list.
    chooser.close()
    view.fromList = true
    pcall(BBB.SelectCraftBomRow, BBB, listPick(list, view.bomProvider))
    view.fromList = nil
end

local function onNeedPick(list)
    if view.mirroring then return end
    view.fromList = true
    pcall(BBB.SelectCraftNeedRow, BBB, listPick(list, view.needProvider))
    view.fromList = nil
end

-- ── Layout ──────────────────────────────────────────────────────────────────

-- The section's metrics (spec section 3.6 and section 1.3's section chrome). The
-- list floors are a header and one row, so the queue at the 720x440 minimum keeps a
-- row on screen with its pane and bar open; the body's is the floor under all three.
local METRICS = {
    HEADING_WIDTH = 200,
    TAB_WIDTH = 96,
    SEARCH_WIDTH = 210,
    SEARCH_ICON_ROOM = 34,
    LIST_MIN = 42,
    BODY_MIN = 120,
}

local function themeSpace(token, fallback)
    local theme = UI.Theme
    if type(theme) ~= "table" or not callable(theme.space) then return fallback end
    local ok, value = pcall(theme.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

-- Re-flow the section: the stack first, which sizes the body, then the tab on screen,
-- whose list takes what its pane and bar leave. Run on demand after every paint; a
-- resize reaches both on its own through OnSizeChanged.
local function reflowView()
    if view.stack ~= nil and callable(view.stack.Reflow) then
        pcall(view.stack.Reflow, view.stack)
    end
    local pane = view.panes and view.panes[view.tab] or nil
    if pane ~= nil and callable(pane.Reflow) then pcall(pane.Reflow, pane) end
end

-- ── The profession chooser (the Recipes tab) ────────────────────────────────
--
-- A character with two professions lists every recipe of both on one tab, so while the
-- Recipes tab is on screen and its list spans two professions or more, the tab row
-- carries a chooser beside the tabs: "All professions", then each profession the list
-- holds. Picking one narrows the list to that profession's recipes; the list's own
-- order already groups them (`BBB:CraftBomRows`). A view of the list, never a setting:
-- session-local, like the selection, and dropped when its profession leaves the list.
--
-- THE KIT'S DROPDOWN (crafting-2, flags-7): an input-styled field with a disclosure
-- mark, whose list marks the current profession with the selected row's accent bar.
-- The hand-built chooser it replaces wore the selected tab's own fill beside the tabs,
-- so "All professions" read as a second selected tab, and its popup marked no current
-- line. `dynamic`, because the professions a character's list holds arrive as its
-- windows are opened; a profession's name is the client's word, so it goes the
-- sanitized route (`untrusted`). Built once, hung off the tab row; its list rows grow
-- once and are reused.
--
-- AN OPEN LIST CLOSES ON A CLICK ANYWHERE ELSE. It stood open over the Age, Profit and
-- Cost heads and the first row through every repaint until the chooser itself was
-- clicked again. The kit's dropdown lays its one shared catcher under every open list
-- (UI.Dropdown), so a press anywhere else closes it, as a pick does; this file built a
-- second catcher of its own for that until the kit did it for every dropdown.
-- Nothing here reads a price.
-- (`chooser` itself is declared beside `view`, which the list picks above reach.)

-- "All professions" spelled at a resolver for the locale scanner (the item hands the
-- same pair to the dropdown).
function chooser.allText() return label("CRAFT_PROFESSION_ALL", "All professions") end

function chooser.build(tabRow, container, height)
    local anchor = view.tabs or tabRow
    local drop = UI.Dropdown(tabRow, {
        dynamic = true, width = chooser.WIDTH, height = height,
        point = { "LEFT", anchor, view.tabs and "RIGHT" or "LEFT", themeSpace("md", 8), 0 },
        onSelect = function(id)
            BBB:SetCraftBomProfession(id ~= chooser.ALL and id or nil)
        end,
    })
    if drop == nil then return nil end
    container.professionChooser, container.professionPopup = drop, drop.popup
    chooser.button, chooser.popup = drop, drop.popup
    setShown(drop, false)
    return drop
end

function chooser.isOpen()
    return chooser.button ~= nil and chooser.button:IsOpen() == true
end

function chooser.close()
    if chooser.button ~= nil then chooser.button:Close() end
end

-- Narrow a Recipes reading to the chosen profession, first learning which professions
-- it holds. A choice whose profession left the list is dropped.
function chooser.narrow(self, rows)
    chooser.lines = self:CraftBomProfessions(rows)
    local held = false
    for _, line in ipairs(chooser.lines) do
        if line == chooser.line then held = true end
    end
    if not held or #chooser.lines < 2 then chooser.line = nil end
    if chooser.line == nil then return rows end
    local out = {}
    for _, row in ipairs(rows) do
        if row.profession == chooser.line then out[#out + 1] = row end
    end
    return out
end

-- Show the chooser over the Recipes tab of a list that spans two professions, and
-- take it (and its list) away everywhere else. Its items are handed over only when the
-- professions change, so a repaint does not re-measure the list.
function chooser.paint()
    local drop = chooser.button
    if drop == nil then return end
    chooser.shown = view.tab == "recipes" and #chooser.lines >= 2
    setShown(drop, chooser.shown)
    if not chooser.shown then
        chooser.close()
        return
    end
    local signature = table.concat(chooser.lines, "\n")
    if chooser.signature ~= signature then
        chooser.signature = signature
        local items = { { id = chooser.ALL, key = "CRAFT_PROFESSION_ALL",
            fallback = "All professions" } }
        for _, line in ipairs(chooser.lines) do
            items[#items + 1] = { id = line, untrusted = line }
        end
        drop:SetItems(items, chooser.line or chooser.ALL)
    end
    drop:Select(chooser.line or chooser.ALL, true)
end

--- The professions a Recipes reading holds, the open window's first and then by name.
--- `rows` is a `BBB:CraftBomRows()` reading, or nil to take one.
function BBB:CraftBomProfessions(rows)
    if type(rows) ~= "table" then rows = self:CraftBomRows() end
    local seen, out = {}, {}
    for _, row in ipairs(rows) do
        local line = row.profession
        if type(line) == "string" and not seen[line] then
            seen[line] = true
            out[#out + 1] = line
        end
    end
    local open = openProfession()
    table.sort(out, function(a, b)
        if (a == open) ~= (b == open) then return a == open end
        return a < b
    end)
    return out
end

--- The profession the Recipes tab is narrowed to, or nil for every profession.
function BBB:CraftBomProfession() return chooser.line end

--- Narrow the Recipes tab to one profession (nil: every one), close the chooser and
--- repaint. Answers false for a value that names no profession.
function BBB:SetCraftBomProfession(line)
    if line ~= nil and (type(line) ~= "string" or line == "") then return false end
    chooser.line = line
    chooser.close()
    self:RefreshCraftingSection()
    return true
end

local SEARCH_LIST = { queue = "list", recipes = "bomList", materials = "needList",
    gather = "gatherList" }

-- Whether the Gather tab is in the bar: only while the plan carries gather tasks
-- (or while it is the tab on screen, so a plan that drops them cannot strand the
-- player on a tab that has gone).
local function gatherShown()
    return view.gatherShown == true
end

local function visibleTabs()
    return gatherShown() and #TABS or #TABS - 1
end

--- Fit the title row: the heading as wide as its words, never under its declared
--- width, and the tab's counts in what the row leaves beside it. The heading names
--- the tab on screen, and a translated one at a 1.4x text scale ("Herstellen ·
--- Warteschlange", 234 units) was cut at its typed 200 while the counts beside it used
--- a quarter of the row. The counts keep their own whole width: the heading gives way
--- to them, down to its declared width. Runs with the search boxes, which share the
--- section's width and change at the same moments (a paint, a tab, a resize).
function BBB:CraftFitHeading(rowWidth)
    local heading, meta = view.heading, view.meta
    if heading == nil or not callable(UI.TextWidth) then return nil end
    local width = math.ceil(UI.TextWidth(heading, 0))
    if width < METRICS.HEADING_WIDTH then width = METRICS.HEADING_WIDTH end
    if rowWidth ~= nil then
        local counts = meta ~= nil and math.ceil(UI.TextWidth(meta, 0)) or 0
        local most = rowWidth - themeSpace("sm", 4) - counts
        if width > most then
            width = most > METRICS.HEADING_WIDTH and most or METRICS.HEADING_WIDTH
        end
    end
    if heading._fitWidth ~= width then
        heading._fitWidth = width
        call(heading, "SetWidth", width)
    end
    return width
end

-- The lists' search boxes share the tab row's right end: the tab on screen's is
-- shown, the others hidden. Each is as wide as its hint needs where the row has the
-- room (a 1.4x-wide translation ran the shipped 160 px past the box and under its
-- magnifier), and never wider than the room the tabs leave. The HINT is the box's own
-- to fit (`UI.SearchBox:FitPlaceholder`): where even that room cannot hold the shared
-- sentence the box says the kit's one word and carries the sentence on its hover, and
-- it bounds the hint at the magnifier either way. This file only sizes the box.
local function paintSearchBoxes()
    local rowWidth = view.tabRowWidth or stackWidth(view.stack)
    BBB:CraftFitHeading(rowWidth)
    -- The tabs are as wide as their words (the bar's `fit`), so the room left is read
    -- off the bar itself.
    local tabsWidth = view.tabs ~= nil and tonumber(call(view.tabs, "GetWidth")) or nil
    if tabsWidth == nil then
        local tabs = visibleTabs()
        tabsWidth = tabs * METRICS.TAB_WIDTH + (tabs - 1) * themeSpace("sm", 4)
    end
    local room = rowWidth and (rowWidth - tabsWidth - themeSpace("sm", 4)) or nil
    -- The profession chooser shares the row with the tabs while it is up.
    if room ~= nil and chooser.shown then
        room = room - chooser.WIDTH - themeSpace("md", 8)
    end
    for i = 1, #TABS do
        local tab = TABS[i]
        local list = view[SEARCH_LIST[tab]]
        local box = list and callable(list.SearchBox) and list:SearchBox() or nil
        if box ~= nil then
            local wanted = tab == view.tab and callable(list.IsFilterable)
                and list:IsFilterable() == true
            setShown(box, wanted)
            if wanted and room ~= nil then
                -- What the whole sentence needs, measured on the section's hidden
                -- probe: the box's own hint may be standing at its one word.
                local need = 0
                local probe = view.ageProbe
                if probe ~= nil and callable(UI.TextWidth) and callable(UI.SearchPlaceholder) then
                    probe:SetUntrusted(UI.SearchPlaceholder())
                    need = UI.TextWidth(probe, 0) + METRICS.SEARCH_ICON_ROOM
                    probe:Clear()
                end
                local width = METRICS.SEARCH_WIDTH
                if need > width then width = need end
                if width > room then width = room end
                if width > 0 then call(box, "SetWidth", width) end
                -- A width that did not move fires no size change, and the sentence
                -- may have (a locale that arrived since): the box fits its hint again.
                call(box, "FitPlaceholder")
            end
        end
    end
end

-- Show the Gather tab in the bar or take it out. It is the LAST tab, so hiding it
-- leaves no gap; leaving it while it is on screen lands the player on the queue.
local function paintGatherTab(self, hasTasks)
    local wanted = hasTasks == true
    if view.gatherShown == wanted then return end
    view.gatherShown = wanted
    -- The kit's own way (bar:SetTabShown): the fitted bar and its rule close up round
    -- a hidden tab rather than keeping a Gather-sized slot.
    local tabs = view.tabs
    if tabs ~= nil and callable(tabs.SetTabShown) then
        tabs:SetTabShown("gather", wanted)
    end
    if not wanted and view.tab == "gather" then
        view.tab = "queue"
        for i = 1, #TABS do
            local pane = view.panes and view.panes[TABS[i]] or nil
            if pane ~= nil then setShown(pane, TABS[i] == "queue") end
        end
        if view.tabs ~= nil then call(view.tabs, "Select", "queue") end
        if view.heading ~= nil then call(view.heading, "Refresh") end
    end
end

-- ── Keeping figures honest while the section is shown ───────────────────────
--
-- A window that closes while the section is on screen must take its figures with
-- it, so a paint that drew any arms the shared retraction (`UI.ArmPriceRetraction`):
-- one repaint at the moment the open window ends, stood down on hide. A paint that
-- drew none stands it down.
local function armRetraction(self, drewFigures)
    local owner = view.container
    if owner == nil then return end
    if drewFigures and callable(UI.ArmPriceRetraction) then
        pcall(UI.ArmPriceRetraction, owner, function() BBB:RefreshCraftingSection() end)
    elseif callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, owner)
    end
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- The queue's two bars: the plan's press over a selected task, the local lane's over
-- the player's own row (selected, or the next ready one). One of the two is shown.
local function paintQueueBars(self, rows, queueRow)
    local planRow = queueRow ~= nil and queueRow.origin == "plan" and queueRow or nil
    local localRow = nil
    if queueRow ~= nil and queueRow.origin == "local" then
        localRow = queueRow
    elseif queueRow == nil then
        localRow = nextLocalRow(rows)
    end

    -- The plan lane: exactly as it always was, over a selected task only.
    local armable, held = false, false
    if planRow ~= nil then
        armable = paintPane(self, planRow)
        if not armable then
            disarmLane(self, "queue")
        elseif planRow.status == "done" then
            -- Every craft the task asked for is counted: no press is offered, and the
            -- bar says the task is done rather than letting a press find out.
            standDownLane(self, "queue", "done", function()
                return self:CraftPressText("done")
            end)
        elseif planRow.status == "elsewhere" then
            -- A quality or optional slot this lane cannot fill, or an enchant cast on
            -- a target: no press, and the bar says where the craft can be made.
            local word = planRow.slotted and "slotted" or "elsewhere"
            standDownLane(self, "queue", "guided", function()
                return self:CraftPressText(word)
            end)
        elseif laneHeld("queue", planRow.taskUid) then
            held = standDownLane(self, "queue", "unknown", unknownText)
        elseif armableLane(self, "queue", planRow.taskUid,
                { castLimit = planRow.casts, taskRevision = planRow.revision })
            and callable(self.CraftArmConfirm) then
            -- Arm the affordance for THIS row, and for no other. It never triggers a
            -- click: arming is what makes the player's own press reach a validated
            -- action, and a surface that could press it would be the automation the
            -- whole contract forbids.
            pcall(self.CraftArmConfirm, self, planRow)
            sayAgain("queue", planRow.taskUid)
        end
    else
        said.queue = nil
        disarmLane(self, "queue")
    end
    -- No item on the bar over a selected row: the pane above already titles it, and
    -- the bar's copy was cut at the bar's item width (crafting-11).
    paintBar(self, view.bar, "queue", armable or laneInFlight(self, "queue"), nil, queueNote)
    paintCheck(view.bar, held, view.checkQueue, nil)

    -- The local lane, over the player's own row.
    local localHeld, localShown = false, false
    view.queueLocalKey = localRow and localRow.recipeKey or nil
    if localRow ~= nil then
        localShown = true
        local request = self:CraftQueueLocalRequest(localRow)
        if localRow.status == "elsewhere" then
            -- The Recipes tab's own stand-down for the same recipe: no press, and the
            -- bar says where it is made (and, for a recipe with a quality slot, why).
            local word = localRow.slotted and "slotted" or "elsewhere"
            standDownLane(self, "queueLocal", "guided", function()
                return self:CraftPressText(word)
            end)
        elseif request == nil then
            -- STOOD DOWN, not merely disarmed: a disarmed press kept its full accent
            -- and its hit area, so the one over an unlisted or unreadable row looked
            -- live and did nothing when clicked. The bar says what to do instead.
            standDownLane(self, "queueLocal", "guided", function()
                return localBecause(self, localRow)
            end)
        elseif laneHeld("queueLocal", request.key) then
            localHeld = standDownLane(self, "queueLocal", "unknown", unknownText)
        elseif callable(self.CraftArmLocalConfirm)
            and armableLane(self, "queueLocal", request.key, request) then
            if not pcall(self.CraftArmLocalConfirm, self, request, "queue") then
                setLocalCraftReason(view.queueLocalBar,
                    label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet."))
            end
            sayAgain("queueLocal", request.key, (localRow.status == "wrong-profession"
                or localRow.status == "no-window") and function()
                    return localBecause(self, localRow)
                end or nil)
        end
    else
        said.queueLocal = nil
        disarmLane(self, "queueLocal")
    end
    -- Remove names the row the press is over, and greys with its reason without one.
    -- Clear queue asks once before it empties the player's queue (up to a hundred
    -- rows, no undo): its caption says the second press is the one that clears.
    -- ONE LOOK FOR AN ARMED CLEAR (final review design-5): the press rests secondary
    -- and steps to the danger kind while it is armed, as Vendor history's clear does
    -- (the Ledger swaps in a danger twin in the same place), because the next press
    -- deletes the player's own queue; armed by its caption alone, "Yes, clear" read as
    -- quiet as the press it replaced.
    local clear = view.queueClear
    if clear ~= nil then
        if view.clearArmed then
            clear:SetKey("CRAFT_QUEUE_CLEAR_YES", "Yes, clear")
            call(clear, "SetKind", "danger")
        else
            clear:SetKey("CRAFT_QUEUE_CLEAR", "Clear queue")
            call(clear, "SetKind", "secondary")
        end
    end
    local remove = view.queueRemove
    if remove ~= nil then
        remove:SetKey("CRAFT_QUEUE_REMOVE", "Remove")
        if localRow ~= nil then
            remove:SetReason(nil)
        else
            remove:SetReason("CRAFT_QUEUE_REMOVE_NONE", "select a row of your own to remove it.")
        end
    end
    -- The item only while nothing is selected: then it is the one name the bar has for
    -- the row Craft next and Remove act on (marked "next" in its Status cell).
    paintBar(self, view.queueLocalBar, "queueLocal",
        (planRow == nil and localShown) or laneInFlight(self, "queueLocal"),
        (queueRow == nil and localRow) and localRow.outputItemId or nil, queueLocalNote)
    paintCheck(view.queueLocalBar, localHeld, view.checkQueueLocal, view.queueRemove)
    -- The pane over the player's own row, where it is the one selected.
    if queueRow ~= nil and queueRow.origin == "local" then paintLocalPane(self, queueRow) end
    if planRow == nil and (queueRow == nil or queueRow.origin ~= "local") then
        local panel = view.pane
        if panel ~= nil then
            clearPaneRegions(panel)
            setShown(panel, false)
        end
    end
end

--- Repaint the section from what it reads RIGHT NOW. Safe to call on any build: a
--- section the player has never opened has no view and answers false.
function BBB:RefreshCraftingSection()
    -- Every reason to repaint is a reason the badge may have moved, built or not; a
    -- paint on screen re-reads it again through the shell's state clear below.
    self:AnnounceCraftingBadge()
    if view.container == nil then return false end

    -- THE REFRESH ECONOMY (spec 2026-09-22 section 2.9). A section nobody can see
    -- walks nothing: it marks itself dirty and repaints the moment it is on screen
    -- again (the container's OnShow). What it still does is follow a press already
    -- in flight: a craft that settled behind a closed window is settled, not left to
    -- time out into "unknown".
    if not sectionVisible() then
        view.dirty = true
        checkFlights(self)
        return false
    end
    view.dirty = false
    checkFlights(self)

    -- ONE container walk per paint, shared by every tab: the queue's counters, the
    -- Gather tab's, the recipes' and the materials' are the same read of the same
    -- bags, and two walks would be two answers a bag change between them could
    -- separate. ONE price memo per paint too (CraftQueue.lua), so a reagent five
    -- rows share is read once and the paint's figures stand or fall together.
    local carried = self:CraftCarried()
    local memo = callable(self.CraftQuoteMemo) and self:CraftQuoteMemo() or nil
    -- The open window is walked whatever tab is on screen: its rows carry the client's
    -- own names and list seats the queue's rows use. A walk already done costs nothing.
    if callable(self.CraftEnsureLive) then pcall(self.CraftEnsureLive, self) end

    -- ONE read of the plan per paint: the rows are read once and handed to the state,
    -- the provider, the counts, the pane and the receipts.
    local planRows = self:CraftQueueRows(carried) or {}
    local state, detail, total, why = self:CraftQueueState(planRows)
    view.state = state
    local rows, localCount = self:CraftQueueViewRows(carried, memo, planRows)
    view.queueRows = rows
    local text = self:CraftQueueBannerText(rows, localCount, state, detail, total, why)
    -- An empty queue's list says the banner's sentence itself, under its own title and
    -- beside a press that goes to the recipes; the banner is blank then (crafting-3).
    if self:CraftEmptyTab("queue", view.list, #rows, view.emptyTitle.queue, text,
            view.showRecipes) and view.tab == "queue" then
        text = nil
    end

    -- The Gather tab's rows are read on EVERY paint rather than only while it is the
    -- tab on screen: the progress evidence below is an observation of the player's
    -- bags, and one that happened only while a particular tab was open would be
    -- evidence about which tab they were looking at.
    local gathered = self:CraftGatherRows(carried) or {}
    local gatherState, gatherDone, gatherTotal = self:CraftGatherState(gathered)
    view.gatherState = gatherState
    paintGatherTab(self, #gathered > 0)
    -- The Gather tab is in the bar only while it has rows, so its list is empty only
    -- under a search, which says so.
    self:CraftEmptyTab("gather", view.gatherList, #gathered, view.emptyTitle.gather, nil)
    if view.tab == "gather" then
        text = self:CraftGatherStateText(gatherState, gatherDone, gatherTotal)
    end

    -- The Recipes tab's rows are read ONLY while it is on screen: they owe no
    -- evidence, so a store walk behind a tab nobody is looking at is pure cost.
    -- Leaving the tab clears its detail for the same reason the confirm pane is
    -- cleared: a hidden region still holding a line is a line this surface is still
    -- rendering.
    local bomTotal, bomMakeable = 0, 0
    local bomRow = nil
    local pricesOpen = false
    if view.tab == "recipes" then
        local bomRows = self:CraftBomRows(carried, memo)
        local bomState, bomCount = self:CraftBomState(bomRows)
        view.bomState = bomState
        pricesOpen = memo ~= nil and self:CraftQuotesUsable(memo)
        text = self:CraftBomStateText(bomState, bomCount)
        if self:CraftEmptyTab("recipes", view.bomList, #bomRows, view.emptyTitle.recipes,
                text) then
            text = nil
        elseif not pricesOpen then
            text = text .. " " .. self:CraftNoFiguresText()
        end
        -- The profession chooser narrows the list, its detail and the title row's
        -- counts; the banner keeps naming every recipe seen.
        bomRows = chooser.narrow(self, bomRows)
        local _, shownCount, makeable = self:CraftBomState(bomRows)
        bomTotal, bomMakeable = shownCount or 0, makeable or 0
        if view.bomProvider and view.bomList then
            view.bomProvider:Fill(bomRows, self)
            view.bomList:SetProvider(view.bomProvider)
        end
        bomRow = paintBomDetail(self, bomRows)
        mirrorSelection(view.bomList, view.bomProvider, bomSelection.key, "recipes")
    else
        clearBomDetail()
    end
    chooser.paint()
    paintBar(self, view.bomBar, "recipes",
        (view.tab == "recipes" and bomRow ~= nil) or laneInFlight(self, "recipes"),
        nil, recipesNote)
    paintCheck(view.bomBar, view.tab == "recipes" and view.bomHeld,
        view.checkRecipes, view.bomQueue)

    -- The Materials tab, likewise only while it is on screen.
    local needTotal, needShort = 0, 0
    if view.tab == "materials" then
        local needRows, needs = self:CraftNeedsRows(carried, memo, rows)
        view.needRows = needRows
        needTotal = #needRows
        for index = 1, #needRows do
            if (needRows[index].short or 0) > 0 then needShort = needShort + 1 end
        end
        pricesOpen = memo ~= nil and self:CraftQuotesUsable(memo)
        text = self:CraftNeedsStateText(needRows, rows)
        if self:CraftEmptyTab("materials", view.needList, needTotal,
                view.emptyTitle.materials, text, #rows == 0 and view.showRecipes or nil) then
            text = nil
        elseif not pricesOpen then
            text = text .. " " .. self:CraftNoFiguresText()
        end
        if view.needProvider and view.needList then
            view.needProvider:Fill(needRows, self)
            view.needList:SetProvider(view.needProvider)
        end
        paintNeedsDetail(self, needRows)
        paintNeedsFooter(self, needRows, needs)
        mirrorSelection(view.needList, view.needProvider, needSelection.key, "materials")
    else
        view.needRows = nil
    end

    if view.tab == "queue" and localCount > 0 then
        local anyFigures = false
        for index = 1, #rows do
            if rows[index].origin == "local" and rows[index].figures then anyFigures = true end
        end
        if not anyFigures then text = text .. " " .. self:CraftNoFiguresText() end
        pricesOpen = anyFigures
    end
    -- A Clear queue press that asked is dropped by any change to the player's queue
    -- (every other action on the tab drops it where it happens).
    if view.clearArmed ~= nil and (view.tab ~= "queue" or view.clearArmed ~= localCount) then
        view.clearArmed = nil
    end
    if view.clearArmed ~= nil then text = self:CraftQueueCaption("CLEAR_CONFIRM", localCount) end
    if view.banner then view.banner:SetUntrusted(text) end

    if view.provider and view.list then
        -- THE ROW CRAFT NEXT ACTS ON IS MARKED (crafting-8). With nothing selected the
        -- press is armed over the first ready row of the player's own, and Remove acts
        -- on it too; its Status cell says "next" so the screen points at it. A word in
        -- the cell, never a selection: the selection store is the player's.
        local chosen = nil
        do
            local snap = planSnapshot(self)
            local key = self:CraftSelected(snap and snap.planSequence or nil)
            for index = 1, #rows do
                if key ~= nil and rows[index].key == key then chosen = rows[index] end
            end
        end
        local target = (view.tab == "queue" and chosen == nil) and nextLocalRow(rows) or nil
        view.provider.nextKey = target and target.key or nil
        view.provider:Fill(rows, self)
        view.list:SetProvider(view.provider)
    end
    if view.gatherProvider and view.gatherList then
        view.gatherProvider:Fill(gathered, self)
        view.gatherList:SetProvider(view.gatherProvider)
    end
    -- "Ready" as the Status cells say it (`CraftQueueRowStartable`).
    local ready = 0
    for i = 1, #rows do
        if self:CraftQueueRowStartable(rows[i]) then ready = ready + 1 end
    end
    -- The counts ride the title row (spec section 3.6): the tab's own, never money.
    if view.meta then
        if view.tab == "gather" then
            view.meta:SetUntrusted(self:CraftGatherFooterText(gatherTotal, gatherDone))
        elseif view.tab == "recipes" then
            view.meta:SetUntrusted(self:CraftBomFooterText(bomTotal, bomMakeable))
        elseif view.tab == "materials" then
            view.meta:SetUntrusted(self:CraftNeedsFooterText(needTotal, needShort))
        else
            view.meta:SetUntrusted(self:CraftFooterText(#rows, ready))
        end
    end

    local snapshot = planSnapshot(self)
    if snapshot ~= nil then
        recordShown(self, snapshot, planRows)
        -- A gather row is a row this surface SHOWED too, so it earns the same
        -- event through the same per-(taskUid, revision) dedupe.
        recordShown(self, snapshot, gathered)
        recordGatherProgress(self, snapshot, gathered)
        if state == "adapter-off" then
            recordFamilyBlock(self, snapshot, "adapter_disabled", planRows)
        elseif state == "not-verified" then
            recordFamilyBlock(self, snapshot, "adapter_unsupported", planRows)
        end
    end

    -- The shell's own state view is never pinned over this section: every tab works
    -- with NO plan at all, so a state view across the container would hide the
    -- working half to explain the idle one. The banner carries the sentence instead.
    local win = view.window
    if win ~= nil and callable(win.ClearSectionState) then
        pcall(win.ClearSectionState, win, SECTION_ID)
    end

    -- THE QUEUE'S SELECTION. A plan task's key is the plan sequence's: no plan means
    -- no selected TASK, stated rather than left to the row lookup, so a plan that
    -- expired under an open pane clears it because the selection is gone. A row of
    -- the player's own is kept by its `q:` key whatever the plan does.
    local sequence = snapshot and snapshot.planSequence or nil
    local selected = self:CraftSelected(sequence)
    if selected ~= nil and not tostring(selected):match("^q:") and sequence == nil then
        selected = nil
    end
    local queueRow = (selected ~= nil and view.provider) and view.provider:RowFor(selected)
        or nil
    if view.tab == "queue" then
        paintQueueBars(self, rows, queueRow)
    else
        said.queue, said.queueLocal = nil, nil
        clearPane()
        disarmLane(self, "queueLocal")
        paintBar(self, view.bar, "queue", laneInFlight(self, "queue"), nil, queueNote)
        paintBar(self, view.queueLocalBar, "queueLocal", laneInFlight(self, "queueLocal"),
            nil, queueLocalNote)
    end

    local gatherKey = sequence ~= nil and self:CraftGatherSelected(sequence) or nil
    paintGatherTick(self, gathered, gatherKey)

    -- A paint that drew a market figure keeps it honest while shown. (An empty list's
    -- view needs no centring here: UI.List centres its state views itself.)
    armRetraction(self, pricesOpen)

    -- REFLOWED BEFORE THE SELECTION IS MIRRORED. A pane this paint just filled takes
    -- its height from the list above it, and a row scrolled into view against the
    -- list's old height was scrolled straight back out by the reflow that followed:
    -- the jump from the Tasks section landed on a list whose selected row sat below
    -- its last visible one.
    reflowView()
    mirrorSelection(view.list, view.provider, queueRow and selected or nil, "queue")
    mirrorSelection(view.gatherList, view.gatherProvider, gatherKey, "gather")
    paintSearchBoxes()
    return true
end

repaintQueue = function(self) return self:RefreshCraftingSection() end

--- Select (or deselect, with nil) a queue row, and repaint. A plan task's selection
--- is the only path that puts the plan's attributed figures on screen. A selection
--- made anywhere but a click on the row (the Tasks section's jump) scrolls the row
--- into view.
function BBB:SelectCraftRow(key)
    view.clearArmed = nil
    self:SetCraftSelected(key, self:CraftPlanSequence())
    if not view.fromList then view.reveal.queue = true end
    self:RefreshCraftingSection()
    return true
end

--- "Remove": take the player's own row the queue bar is over off the queue. A local
--- list edit, so there is nothing to confirm. Answers whether a row went.
function BBB:CraftQueueRemoveShown()
    view.clearArmed = nil
    local key = view.queueLocalKey
    if key == nil or not callable(self.CraftQueueRemove) then return false end
    local ok = self:CraftQueueRemove(key)
    if ok and self:CraftSelected(self:CraftPlanSequence()) == QUEUE_KEY_PREFIX .. key then
        self:SetCraftSelected(nil, self:CraftPlanSequence())
    end
    self:RefreshCraftingSection()
    return ok == true
end

--- "Clear queue": take every row of the player's own off the queue. The plan's
--- tasks are the task list's, and stay. Answers how many rows went.
---
--- TWO PRESSES: the first asks (the banner says how many would go, the caption says
--- the next press clears) and removes nothing; the second clears. Anything else done
--- on the tab in between — a selection, a tab, Remove, a quantity step, a change to
--- the queue — drops the question. The second press counts only once the question
--- has stood a moment: the client fires OnClick for both halves of a double-click,
--- which is one intent, not an answer (Vendor History's Clear holds the same).
function BBB:CraftQueueClearShown()
    if not callable(self.CraftQueueClear) then return 0 end
    -- Seconds; VendorHistory.lua's CLEAR_CONFIRM_MIN_SECONDS.
    local confirmMinSeconds = 0.4
    local count = 0
    if callable(self.CraftQueueLocalRows) then
        local ok, rows = pcall(self.CraftQueueLocalRows, self)
        if ok and type(rows) == "table" then count = #rows end
    end
    if count == 0 then
        view.clearArmed = nil
        return 0
    end
    local now = nil
    if callable(_G.GetTime) then
        local ok, value = pcall(_G.GetTime)
        if ok and type(value) == "number" and value == value then now = value end
    end
    if view.clearArmed ~= count then
        view.clearArmed, view.clearArmedAt = count, now
        self:RefreshCraftingSection()
        return 0
    end
    local armedAt = view.clearArmedAt
    if now ~= nil and armedAt ~= nil and now - armedAt < confirmMinSeconds then
        return 0
    end
    view.clearArmed = nil
    local removed = self:CraftQueueClear()
    local selected = self:CraftSelected(self:CraftPlanSequence())
    if selected ~= nil and tostring(selected):match("^q:") then
        self:SetCraftSelected(nil, self:CraftPlanSequence())
    end
    self:RefreshCraftingSection()
    return tonumber(removed) or 0
end

--- Show one of the tabs. Selecting a tab that is not the queue drops the confirm
--- pane's figures, because a pane standing over a hidden list is a figure the player
--- cannot relate to anything on screen.
function BBB:SelectCraftingTab(id)
    local wanted = nil
    for i = 1, #TABS do
        if TABS[i] == id then wanted = id end
    end
    if wanted == nil then return false end
    view.clearArmed = nil
    view.tab = wanted
    view.tabChosen = true
    for i = 1, #TABS do
        local pane = view.panes and view.panes[TABS[i]] or nil
        if pane ~= nil then setShown(pane, TABS[i] == wanted) end
    end
    if view.tabs ~= nil then call(view.tabs, "Select", wanted) end
    if view.heading ~= nil then call(view.heading, "Refresh") end
    paintSearchBoxes()
    if view.building then return true end
    self:RefreshCraftingSection()
    return true
end

--- The tab on screen.
function BBB:CraftingTab() return view.tab end

--- Whether the Gather tab is in the bar right now.
function BBB:CraftingGatherTabShown() return gatherShown() end

--- The section's own frames, for a sibling surface and for the frame walk.
function BBB:CraftingSectionFrame() return view.container end

--- One tab's pane, for the frame walk that has to reach a tab the player has not
--- selected: an unselected pane is HIDDEN, never destroyed, and a hidden region
--- still carrying a figure is a figure this surface is still rendering.
function BBB:CraftingTabFrame(id) return view.panes and view.panes[id] or nil end

--- The state the section last painted, or nil where it has never been opened.
function BBB:CraftRenderedState() return view.state end

-- ── The registration seam ───────────────────────────────────────────────────

-- THE EMPTY TAB IS A DESIGNED STATE (crafting-3, journey-4). Each tab's list, while it
-- has no row, shows its own title ("Your queue is empty", "No recipes yet") over the
-- one sentence that says what to do in game, and a press where the window can do it
-- ("Show recipes"). That sentence used to sit in the quiet banner above five column
-- heads over a muted "Nothing here yet": the generic words in the prominent spot and
-- the useful ones in the quiet one. Now the banner is blank in that state, the heads
-- are taken down and the detail pane under an empty list is hidden.
--
-- The model is built once per list and read through resolvers, so each paint only
-- writes `view.empty[tab]` (and the model's press) before it hands the list its rows.
-- A list emptied by its search box says that instead, in the kit's own view (the
-- lists' `noMatchState`: "No matches" and a Clear search press): its rows are there.
local function quietEmptyState(tab)
    local model = {
        titleResolver = function() return BBB:CraftEmptyText(tab, "title") end,
        becauseResolver = function() return BBB:CraftEmptyText(tab, "because") end,
    }
    view.emptyModels[tab] = model
    return model
end

--- What a tab's empty list says this paint: `part` "title" or "because". nil for a
--- part the tab says nothing in.
function BBB:CraftEmptyText(tab, part)
    local said = view.empty[tab]
    if type(said) ~= "table" then return nil end
    local value = said[part]
    if type(value) == "function" then return value() end
    return value
end

--- Say what a tab's list shows while it has no row (`because` a sentence or nil,
--- `action` the model's press or nil), take its column heads down while it has none,
--- and answer whether it is empty. `count` is the rows the paint read for it.
function BBB:CraftEmptyTab(tab, list, count, title, because, action)
    count = tonumber(count) or 0
    view.empty[tab] = { title = title, because = because }
    local model = view.emptyModels[tab]
    if model ~= nil then model.action = count == 0 and action or nil end
    -- No heads over a void: a list with no row has no column to name.
    if type(list) == "table" then setShown(list.header, count > 0) end
    return count == 0
end

-- The container is shown with its window; a section that went dirty while it was not
-- catches up then. Hoisted: one handler for the life of the file.
local function onContainerShow()
    if view.dirty then pcall(repaintQueue, BBB) end
end

-- The tab the section OPENS on: the queue where it holds anything, the recipes
-- otherwise — so a player with nothing queued lands on what they can make, never on
-- an empty list.
local function openingTab(self)
    local rows = self:CraftQueueViewRows(nil, nil)
    if type(rows) == "table" and #rows > 0 then return "queue" end
    return "recipes"
end

local function buildSection(self, container, win)
    view.container, view.window = container, win
    if not widgetsReady() then return true end

    -- The tab bar selects its first tab as it is constructed, and that selection
    -- calls back into `SelectCraftingTab` before the panes, the list and the
    -- provider exist. The latch makes that callback a no-op rather than a paint
    -- of a half-built tree; `activate` runs the first real paint.
    view.building = true
    local rowHeight = themeRow("nav", 24)
    local tabHeight = themeRow("header", 22)
    local gap = themeSpace("sm", 4)

    -- THE SECTION IS ONE MEASURED STACK (spec 2026-09-22 section 3.6): the title row,
    -- the tab row, a banner that takes no room while it is empty, and a body whose
    -- panes each end in their own list, detail and bar. Nothing is placed at a hand-
    -- typed y: the body follows the window, and each tab's list takes what the rest
    -- of its tab leaves.
    local stack = UI.Stack(container, {
        gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then
        view.building = nil
        return true
    end
    container.stack, view.stack = stack, stack
    local host = stack:Host()

    -- The hidden probe `BBB:CraftListColumns` measures the lists' ages on: a label in
    -- the list cells' own face, never shown (a measured string is cleared at once).
    view.ageProbe = UI.Label(container, { hideOnRefusal = false })
    call(view.ageProbe, "Hide")
    -- Its twin in the face a badge draws its word in (`BBB:CraftBadgeWidth`).
    view.badgeProbe = UI.Label(container, { font = "small", hideOnRefusal = false })
    call(view.badgeProbe, "Hide")

    -- The title row: the section and the tab on screen, and the tab's own counts. The
    -- name at the title step UI.SectionHeader draws every section's in (design-1): at
    -- the head step it shrank a step from the sections beside it.
    local titleRow = UI.Frame(host, { height = rowHeight })
    container.titleRow = titleRow
    container.heading = UI.Label(titleRow, {
        font = "title", color = "text.hi", width = METRICS.HEADING_WIDTH,
        point = { "LEFT", titleRow, "LEFT", 0, 0 },
    })
    if container.heading then
        -- The section names itself AND the tab on screen: the shell's title bar
        -- carries neither, so a screenshot of one pane would otherwise be
        -- unidentifiable. Resolved at CALL time, and re-resolved on every tab
        -- change, because the locale table does not exist while this runs.
        container.heading:SetResolver(function()
            local tab = TAB_TEXT[view.tab]
            if tab == nil then return label("CRAFT_HEADING", "Crafting") end
            return BBB.FormatLabel("CRAFT_HEADING_TAB", "Crafting · %s", tab())
        end)
    end
    view.heading = container.heading
    -- The counts start where the heading ends (`BBB:CraftFitHeading` sizes it).
    -- Pinned left and right in one literal table (the width-bound lint reads it):
    -- after the heading when there is one, else where the heading would end.
    local metaAfter = container.heading or titleRow
    container.meta = UI.Label(titleRow, {
        font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "LEFT", metaAfter, container.heading and "RIGHT" or "LEFT",
                container.heading and gap or (METRICS.HEADING_WIDTH + gap), 0 },
            { "RIGHT", titleRow, "RIGHT", 0, 0 } },
    })
    view.meta = container.meta
    stack:Add(titleRow, { height = rowHeight })

    -- The tab row: the tabs on the left, and the tab on screen's own search box at its
    -- right end rather than in the list's header, where it sat over the columns (the
    -- Ledger's lesson, spec section 3.11).
    local tabRow = UI.Frame(host, { height = tabHeight })
    container.tabRow, view.tabRow = tabRow, tabRow
    -- The search boxes share this row's right end, so they are sized from its width
    -- whenever it changes, not only on the next paint.
    call(tabRow, "SetScript", "OnSizeChanged", function(_, width)
        view.tabRowWidth = tonumber(width)
        paintSearchBoxes()
    end)
    container.tabs = UI.TabBar(tabRow, {
        tabs = {
            { id = "queue", key = "CRAFT_TAB_QUEUE", fallback = "Queue" },
            { id = "recipes", key = "CRAFT_TAB_RECIPES", fallback = "Recipes" },
            { id = "materials", key = "CRAFT_TAB_MATERIALS", fallback = "Materials" },
            { id = "gather", key = "CRAFT_TAB_GATHER", fallback = "Gather" },
        },
        -- As wide as their words, as every section's tabs are (the kit's `fit`).
        fit = true, tabWidth = METRICS.TAB_WIDTH,
        point = { "TOPLEFT", tabRow, "TOPLEFT", 0, 0 },
        onSelect = function(id) BBB:SelectCraftingTab(id) end,
    })
    view.tabs = container.tabs
    -- The Gather tab starts OUT of the bar: the first paint puts it in where the plan
    -- carries gather tasks.
    view.gatherShown = false
    if container.tabs ~= nil and callable(container.tabs.SetTabShown) then
        container.tabs:SetTabShown("gather", false)
    end
    -- The Recipes tab's profession chooser, beside the tabs; out of the row until a
    -- paint finds the list spans two professions.
    chooser.build(tabRow, container, tabHeight)
    stack:Add(tabRow, { height = tabHeight })

    -- The banner: one sentence, always in the tree, taking no room while it is
    -- empty. A REGION rather than a state view, because the section never replaces
    -- its own tab bar. Pinned across the section from the start so the first
    -- sentence it is given is measured at its width.
    container.banner = UI.TextBlock(host, {
        maxLines = 2, font = "body", color = "text.mid",
        point = { { "TOPLEFT", host, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", host, "TOPRIGHT", 0, 0 } },
    })
    view.banner = container.banner
    stack:Add(container.banner, { measure = true })

    local body = UI.Frame(host)
    container.body = body
    stack:Add(body, { fill = true, min = METRICS.BODY_MIN })

    view.panes = {}
    for i = 1, #TABS do
        local pane = UI.Stack(body, {
            gap = "sm",
            point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } },
        })
        view.panes[TABS[i]] = pane
        container["pane_" .. TABS[i]] = pane
    end

    local function listOpts(onPick, emptyState)
        return {
            search = true, searchParent = tabRow, searchWidth = METRICS.SEARCH_WIDTH,
            searchPoint = { "RIGHT", tabRow, "RIGHT", 0, 0 },
            sectionId = SECTION_ID, emptyState = emptyState,
            -- A search that matched nothing is not an empty tab: the kit's view says
            -- so and offers Clear search.
            noMatchState = true,
            onSelectionChanged = onPick,
        }
    end

    -- ── The Gather tab: its list and its tick row ───────────────────────────
    --
    -- Every handle hangs off the pane rather than off a closure, which is what makes
    -- the whole tree visible to the derived frame walk the money fence runs.
    local gatherPane = view.panes.gather
    if gatherPane ~= nil then
        local gatherHost = gatherPane:Host()
        gatherPane.list = UI.List(gatherHost,
            listOpts(onGatherPick, quietEmptyState("gather")))
        view.gatherList = gatherPane.list
        if gatherPane.list then
            gatherPane:Add(gatherPane.list, { fill = true, min = METRICS.LIST_MIN })
        end
        -- The tick in the kit's action bar, at its right end where every tab keeps its
        -- action (crafting-7): a plain press, never the commit slot (a tick is a
        -- checklist mark, not an action), and the sentence about it as the context.
        local tickBar = UI.ActionBar(gatherHost, {})
        gatherPane.tickRow, gatherPane.bar = tickBar, tickBar
        if tickBar ~= nil then
            gatherPane.tick = UI.Button(tickBar.slots.secondary, {
                width = 130,
                key = "CRAFT_GATHER_MARK_DONE", fallback = "Mark done",
                onClick = function() BBB:ToggleCraftGatherRow() end,
            })
            if gatherPane.tick ~= nil then tickBar:SetSecondary(gatherPane.tick) end
            gatherPane.tickReason = tickBar.contextNote
            gatherPane:Add(tickBar, { measure = true })
        end
        view.gatherTick, view.gatherReason = gatherPane.tick, tickBar
        view.gatherProvider = makeGatherProvider()
    end

    -- ── The Recipes tab: its list, its detail and its bar ─────────────────
    local recipesPane = view.panes.recipes
    if recipesPane ~= nil then
        local recipesHost = recipesPane:Host()
        recipesPane.list = UI.List(recipesHost,
            listOpts(onBomPick, quietEmptyState("recipes")))
        view.bomList = recipesPane.list
        if recipesPane.list then
            recipesPane:Add(recipesPane.list, { fill = true, min = METRICS.LIST_MIN })
        end
        recipesPane.detail = buildBomDetail(recipesHost)
        view.bomDetail = recipesPane.detail
        if recipesPane.detail then
            recipesPane:Add(recipesPane.detail, { measure = true })
        end
        local bar = UI.ActionBar(recipesHost, { family = QUEUE_FAMILY })
        recipesPane.bar, view.bomBar = bar, bar
        if bar ~= nil then
            recipesPane:Add(bar, { measure = true })
            mountPress(bar, function(addon, frame)
                return addon:CraftMountLocalConfirm(frame, nil, "recipes")
            end, LANE_PRESS.recipes.key)
            voiceBar(bar, "recipes")
            -- ONE ACTION ROW (crafting-7, spec 2026-09-22 section 3.6): the quantity,
            -- "Shop this" and "Queue" share the bar with the Craft press they feed, the
            -- stepper nearest the presses that read it. Queue and Shop this are plain
            -- presses: a list edit and the player's own shopping list, nothing to
            -- confirm. The stepper is the kit's (its ends grey at their limits).
            local queue = UI.Button(bar.slots.secondary, {
                width = 90, key = "CRAFT_RECIPE_QUEUE", fallback = "Queue",
                onClick = function() BBB:CraftBomQueueThis() end,
            })
            local shop = UI.Button(bar.slots.tertiary, {
                width = 110, key = "CRAFT_BOM_SHOP", fallback = "Shop this",
                onClick = function() BBB:CraftBomShopThis() end,
            })
            local stepper = UI.Stepper(bar.slots.tertiary, {
                min = 1, max = queueQtyMax(), value = 1, width = 96,
                onChange = function(value)
                    BBB:SetCraftBomQty(value)
                    BBB:RefreshCraftingSection()
                end,
            })
            recipesPane.queue, view.bomQueue = queue, queue
            recipesPane.shop, view.bomShop = shop, shop
            recipesPane.stepper, view.bomStepper = stepper, stepper
            if queue ~= nil then bar:SetSecondary(queue) end
            view.bomTertiary = "craft"
            bar:SetTertiary({ shop, stepper })
            local detail = recipesPane.detail
            if detail ~= nil then
                detail.queue, detail.shop, detail.qtyStepper = queue, shop, stepper
                detail.stepper = stepper
                if stepper ~= nil then
                    detail.qtyDown, detail.qtyUp = stepper.minus, stepper.plus
                    detail.qtyValue = stepper.box
                end
                -- What one press makes is the bar's note now.
                detail.casts = bar.contextNote
            end
            -- The player's check for a local craft nobody saw finish
            -- (`acknowledgeUnknown`): a plain press, because nothing economic happens
            -- on it, and the secondary only while the selected row is held.
            local check = UI.Button(bar.slots.secondary, {
                width = 150, key = "CRAFT_UNKNOWN_CHECKED", fallback = "I checked my bags",
                onClick = function() acknowledgeUnknown("recipes") end,
            })
            call(check, "Hide")
            recipesPane.check, view.checkRecipes = check, check
            setShown(bar, false)
        end
        view.bomProvider = makeBomProvider()
        clearBomDetail()
    end

    -- ── The Materials tab: its list, its detail and its footer ────────────
    local materialsPane = view.panes.materials
    if materialsPane ~= nil then
        local materialsHost = materialsPane:Host()
        materialsPane.list = UI.List(materialsHost,
            listOpts(onNeedPick, quietEmptyState("materials")))
        view.needList = materialsPane.list
        if materialsPane.list then
            materialsPane:Add(materialsPane.list, { fill = true, min = METRICS.LIST_MIN })
        end
        materialsPane.detail = buildNeedsDetail(materialsHost)
        view.needDetail = materialsPane.detail
        if materialsPane.detail then
            materialsPane:Add(materialsPane.detail, { measure = true })
        end
        -- THE TAB'S ACTION IN THE PLACE EVERY TAB KEEPS IT (crafting-7): the kit's action
        -- bar at the foot, Shop missing at its right end, and what the shortfall costs
        -- with the age of its oldest price as the bar's context. Shop missing is a plain
        -- press, not the gold commit slot: it writes the player's own shopping list.
        -- `footer` keeps its name, and its `shop` and `note` handles.
        local footer = UI.ActionBar(materialsHost, {})
        materialsPane.footer, view.needFooter = footer, footer
        if footer ~= nil then
            footer.shop = UI.Button(footer.slots.secondary, {
                width = 130, key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing",
                onClick = function() BBB:CraftNeedsShopThis() end,
            })
            if footer.shop ~= nil then footer:SetSecondary(footer.shop) end
            footer.note = footer.contextNote
            materialsPane:Add(footer, { measure = true })
        end
        view.needProvider = makeNeedsProvider()
    end

    -- ── The queue: its list, its pane and its two bars ─────────────────────
    local queuePane = view.panes.queue
    local queueHost = queuePane and queuePane:Host() or host
    container.list = UI.List(queueHost,
        listOpts(onQueuePick, quietEmptyState("queue")))
    view.list = container.list
    if queuePane ~= nil then
        queuePane.list = container.list
        if container.list then queuePane:Add(container.list, { fill = true, min = METRICS.LIST_MIN }) end
    end
    container.pane = buildPane(queueHost)
    view.pane = container.pane
    if queuePane ~= nil and container.pane then
        queuePane:Add(container.pane, { measure = true })
    end
    local bar = UI.ActionBar(queueHost, { family = QUEUE_FAMILY })
    container.bar, view.bar = bar, bar
    if bar ~= nil then
        if queuePane ~= nil then
            queuePane.bar = bar
            queuePane:Add(bar, { measure = true })
        end
        mountPress(bar, BBB.CraftMountConfirm, LANE_PRESS.queue.key)
        voiceBar(bar, "queue")
        -- The player's check for a craft nobody saw finish: the bar's secondary only
        -- while the selected task is held.
        local check = UI.Button(bar.slots.secondary, {
            width = 150, key = "CRAFT_UNKNOWN_CHECKED", fallback = "I checked my bags",
            onClick = function() acknowledgeUnknown("queue") end,
        })
        call(check, "Hide")
        container.check, view.checkQueue = check, check
        setShown(bar, false)
    end
    -- The second bar: the local lane's press over the player's own row, with its two
    -- list edits (Remove the row, Clear the player's queue).
    local localBar = UI.ActionBar(queueHost, { family = QUEUE_FAMILY })
    container.localBar, view.queueLocalBar = localBar, localBar
    if localBar ~= nil then
        if queuePane ~= nil then
            queuePane.localBar = localBar
            queuePane:Add(localBar, { measure = true })
        end
        local remove = UI.Button(localBar.slots.secondary, {
            width = 90, key = "CRAFT_QUEUE_REMOVE", fallback = "Remove",
            onClick = function() BBB:CraftQueueRemoveShown() end,
        })
        if remove ~= nil then localBar:SetSecondary(remove) end
        container.remove, view.queueRemove = remove, remove
        -- A filled press, so its armed paint can step it to danger (SetKind moves
        -- between the filled kinds only).
        local clear = UI.Button(localBar.slots.tertiary, {
            kind = "secondary", width = 110, key = "CRAFT_QUEUE_CLEAR",
            fallback = "Clear queue",
            onClick = function() BBB:CraftQueueClearShown() end,
        })
        if clear ~= nil and callable(localBar.SetTertiary) then localBar:SetTertiary({ clear }) end
        container.clear, view.queueClear = clear, clear
        mountPress(localBar, function(addon, frame)
            return addon:CraftMountLocalConfirm(frame, nil, "queue")
        end, LANE_PRESS.queueLocal.key)
        voiceBar(localBar, "queueLocal")
        local check = UI.Button(localBar.slots.secondary, {
            width = 150, key = "CRAFT_UNKNOWN_CHECKED", fallback = "I checked my bags",
            onClick = function() acknowledgeUnknown("queueLocal") end,
        })
        call(check, "Hide")
        container.localCheck, view.checkQueueLocal = check, check
        setShown(localBar, false)
    end
    if view.pane then clearPane(false) end

    view.provider = makeProvider(self)
    view.building = nil
    call(container, "SetScript", "OnShow", onContainerShow)
    -- A text scale that changes under the section: the fitted column widths (the ages,
    -- the Status words) were measured in the old face, so one repaint measures them
    -- again. Held on the view, because the broadcast keeps its listeners weakly.
    if view.themeListener == nil and callable(UI.OnThemeChange) then
        view.themeListener = { OnThemeChanged = function(_, kind)
            if kind == nil or kind == "scale" then scheduleRefresh() end
        end }
        pcall(UI.OnThemeChange, view.themeListener)
    end
    self:SelectCraftingTab(openingTab(self))
    view.tabChosen = nil
    return true
end

-- ── Repainting on the player's own bag change, and following a craft ────────
--
-- The have/need counters are read in client precisely so a bag change between two
-- syncs is visible at once — and nothing repainted on one, so the counters, the
-- ready/short statuses and the gather ticks held the last paint until the player
-- clicked, even right after a craft consumed the stack they were counting.
--
-- `BAG_UPDATE_DELAYED` is the client's own debounce: it fires once, after a burst
-- of per-bag updates settles, so one repaint per settled change is the whole cost.
-- The cast events are heard only while a press is in flight: the adapter settles a
-- craft on one of them, and the press follows it the frame after (see
-- `checkFlights`). Every one of them SCHEDULES the repaint rather than running it,
-- so a cast and its bag change are one paint, taken after the adapter has read them.
--
-- On a PRIVATE UNNAMED frame, armed only while the section is active (or a press of
-- its is in flight): Inventory.lua binds this event through AceEvent and the
-- location sweep through the shared fan-out, and AceEvent keeps ONE callback per
-- (addon, event), so a registration there would silently replace one of theirs.
local CAST_EVENTS = {
    "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED",
    "UPDATE_TRADESKILL_CAST_STOPPED",
}
local UNIT_CAST_EVENTS = {
    UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_INTERRUPTED = true,
    UNIT_SPELLCAST_FAILED = true,
}

local eventFrame, eventsArmed = nil, false

local function onViewEvent(_, event)
    if event == "BAG_UPDATE_DELAYED" or anyPressInFlight() then scheduleRefresh() end
end

local function armBagRepaint()
    if eventsArmed then return end
    if eventFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", onViewEvent)
        eventFrame = frame
    end
    -- Each registration its own pcall: `RegisterEvent` raises on an event this
    -- client does not publish. The unit-scoped three are asked for the player alone
    -- where the frame can say so.
    if pcall(eventFrame.RegisterEvent, eventFrame, "BAG_UPDATE_DELAYED") then
        eventsArmed = true
    end
    for i = 1, #CAST_EVENTS do
        local name = CAST_EVENTS[i]
        if UNIT_CAST_EVENTS[name] and callable(eventFrame.RegisterUnitEvent) then
            pcall(eventFrame.RegisterUnitEvent, eventFrame, name, "player")
        else
            pcall(eventFrame.RegisterEvent, eventFrame, name)
        end
    end
end

local function disarmBagRepaint()
    if not eventsArmed or eventFrame == nil then return end
    if callable(eventFrame.UnregisterEvent) then
        pcall(eventFrame.UnregisterEvent, eventFrame, "BAG_UPDATE_DELAYED")
        for i = 1, #CAST_EVENTS do
            pcall(eventFrame.UnregisterEvent, eventFrame, CAST_EVENTS[i])
        end
    end
    eventsArmed = false
end

-- ONE repaint per frame for everything that is not the player's own press: a burst
-- of item names arriving, a bag change, a cast ending (spec section 2.9). Each sets
-- the pending flag; the frame after runs one paint — and first settles a press whose
-- call the adapter has finished observing, whether or not anyone can see the section.
-- Where the client publishes no timer the work runs in the call.
local refreshArmed = false

local function runScheduledRefresh()
    refreshArmed = false
    checkFlights(BBB)
    if sectionVisible() then
        pcall(repaintQueue, BBB)
    elseif view.container ~= nil then
        view.dirty = true
    end
    -- A section left while a press was in flight kept listening for its outcome;
    -- once nothing is in flight, it stands the listener down.
    if not view.active and not anyPressInFlight() then disarmBagRepaint() end
end

scheduleRefresh = function()
    if refreshArmed then return true end
    refreshArmed = true
    local timer = rawget(_G, "C_Timer")
    local after = type(timer) == "table" and timer.After or nil
    if not callable(after) or not pcall(after, 0, runScheduledRefresh) then
        refreshArmed = false
        runScheduledRefresh()
    end
    return true
end

--- The profession window's edges re-read the badge as well: a queued row counts as
--- ready only while a profession is open, and closing one runs no repaint. One frame
--- later, so the client has put its window away before the badge asks. Wired through
--- Collectors' fan-out on the first badge read (`entry.badge`).
function BBB:OnCraftingProfessionEdge()
    local timer = rawget(_G, "C_Timer")
    local after = type(timer) == "table" and timer.After or nil
    local announce = function() BBB:AnnounceCraftingBadge() end
    if not callable(after) or not pcall(after, 0, announce) then announce() end
end

--- What the section's nav badge says right now: its state, its count, and the
--- sentence for the row's hover. nil where nothing here calls for attention.
---
--- THE COUNT IS THE STATE'S OWN (shell-4). A warn badge counts the tasks that cannot
--- start, and an ok badge the rows one press could craft now, the player's own and
--- the task list's alike. It used to count every queued row under the ok mark ("+ 4"
--- beside a title row reading "4 queued · 2 ready") and nothing under the warn one.
--- A queue with no row a press could craft carries no ok mark: a row is startable only
--- while its profession window is open, so the mark still follows the window.
---
--- One walk, for the reason the refresh states: the badge is recomputed on every
--- section selection and on every state pin. The hover's words are the section's own:
--- the banner's count of the tasks that cannot start (without the reason they share,
--- which the banner has the width for and a one-line hover has not), the title row's
--- counts otherwise.
function BBB:CraftingBadgeReading()
    local rows = self:CraftQueueRows()
    local state, detail, total = self:CraftQueueState(rows)
    if state == "blocked" then
        return "warn", detail, self:CraftStateText(state, detail, total)
    end
    local all = self:CraftQueueViewRows(nil, nil, rows or {})
    local ready = 0
    for index = 1, #all do
        if self:CraftQueueRowStartable(all[index]) then ready = ready + 1 end
    end
    if ready > 0 then return "ok", ready, self:CraftFooterText(#all, ready) end
    return nil
end

local entry = {}

entry.build = function(container, win)
    return buildSection(BBB, container, win)
end

entry.activate = function()
    view.active = true
    armBagRepaint()
    return BBB:RefreshCraftingSection()
end

-- New data under the open section (a live slot's prices or plan, a paste): a repaint
-- in place, keeping the selection, the pane and the scroll that `deactivate` drops.
entry.refresh = function()
    return BBB:RefreshCraftingSection()
end

entry.deactivate = function()
    view.active = nil
    -- A press in flight keeps the section listening until the adapter has answered
    -- for it; the listener stands itself down on the first repaint after.
    if not anyPressInFlight() then disarmBagRepaint() end
    -- Selection is dropped on the way out, so a section reopened later cannot
    -- come back with a confirm pane standing over a plan that has since been
    -- replaced. The gather selection goes with it for the same reason, and the
    -- TICKS deliberately do not: a checklist mark is the player's answer about
    -- their own bags and survives closing the window, up to the plan replacement
    -- that sweeps it.
    local sequence = BBB:CraftPlanSequence()
    BBB:SetCraftSelected(nil, sequence)
    BBB:SetCraftGatherSelected(nil, sequence)
    -- What the bars said about a last press goes with the selection it was about. An
    -- outcome nobody saw does NOT: it is still unknown when the section reopens.
    said.queue, said.queueLocal, said.recipes = nil, nil, nil
    view.recipesSaid, view.needsSaid = nil, nil
    view.clearArmed = nil
    chooser.close()
    clearPane()
    disarmLane(BBB, "queueLocal")
    -- No figure outlives the section it was drawn on.
    if view.container ~= nil and callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, view.container)
    end
    return true
end

entry.badge = function()
    -- The first badge read is the window's first build, and from then on the
    -- profession window's edges re-read this badge. Through the fan-out, never a
    -- bare RegisterEvent; a player who never opens the window arms no listener.
    if not view.professionEdges and callable(BBB.AddEventListener) then
        view.professionEdges = true
        for _, event in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE",
            "CRAFT_SHOW", "CRAFT_CLOSE" }) do
            pcall(BBB.AddEventListener, BBB, event, "OnCraftingProfessionEdge")
        end
    end
    local state, count = BBB:CraftingBadgeReading()
    return state, count
end

-- The row's hover says the badge in the section's own words (`CraftingBadgeReading`).
entry.badgeText = function()
    local _, _, text = BBB:CraftingBadgeReading()
    return text
end

-- File scope, the way UI/ViewDashboard.lua and Logistics.lua register: the seam
-- is order-tolerant in both directions, so a registration made before the player
-- ever opens the window is held and applied on the selection that builds the
-- host. It answers nil under the shell's kill switch and false on an entry it
-- cannot use; neither raises and neither is worth a chat line.
if callable(UI.RegisterSection) then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end
