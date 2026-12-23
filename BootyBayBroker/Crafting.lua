-- Crafting.lua — the in-game crafting section, its shell and its four tabs: Queue (the
-- player's own queue and the plan's `craft` tasks, one list, two origins, never summed;
-- only the banner's ready count takes the materials they share once, for its words),
-- Recipes (every recipe this character knows), Materials (the queue's bill of materials)
-- and Gather (the plan's `gather` tasks, shown only while it carries some). It works with
-- no plan, helper or consent, performs no client action (CraftAdapter.lua owns every
-- press), and reads no price itself: market figures come from CraftQueue.lua with their
-- source and age, and none shows while no source is open. Plan figures come only through
-- `BBB:WorkflowActionTask` (one call site, `paintPane`). An unreadable row costs only its
-- own row; every client and sibling call is feature-detected and contained.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as FUNCTIONS, never as resolved strings: this file loads before
-- Locales\enUS.lua and every label here resolves at CALL time.
local label = BBB.LocaleLabel

-- ── The section's frames and private helpers ────────────────────────────────
-- Handles live on the container and panes (non-underscore keys) so the price fences'
-- frame walk can read the tree. `empty` holds what each tab's empty list says this paint,
-- `emptyModels` the model each list was built with. This file's private helpers hang
-- here too (`view.blockedWord`, ...): the main chunk is at Lua's 200-local ceiling.
local view = { reveal = {}, empty = {}, emptyModels = {},
    -- Each tab's empty title, and the press an empty queue (or Materials list) offers.
    emptyTitle = {
        queue = function() return label("CRAFT_QUEUE_EMPTY_TITLE", "Your queue is empty") end,
        recipes = function() return label("CRAFT_BOM_EMPTY_TITLE", "No recipes yet") end,
        materials = function()
            return label("CRAFT_NEEDS_EMPTY_TITLE", "No materials yet")
        end,
        gather = function() return label("CRAFT_GATHER_EMPTY_TITLE", "Nothing to gather") end,
        -- The Recipes tab's To learn view: nothing read to list from, or nothing left.
        unread = function()
            return label("CRAFT_LEARN_EMPTY_UNREAD_TITLE", "Nothing to list yet")
        end,
        learn = function() return label("CRAFT_LEARN_EMPTY_TITLE", "Nothing to learn") end,
    },
    showRecipes = {
        captionResolver = function() return label("CRAFT_SHOW_RECIPES", "Show recipes") end,
        onClick = function() BBB:SelectCraftingTab("recipes") end,
    },
}

-- Whether the Professions window is on screen with no profession open in it: WoW
-- Forever's Professions key opens it on its overview the first time each session, and
-- "open a profession window" would ask for a window already shown. Feature-detected.
function view.overviewShown()
    local frame = rawget(_G, "ProfessionsFrame")
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and BBB.PlainValue(shown) == true
end

-- ── The kill switch ─────────────────────────────────────────────────────────
-- This file's master under `BBB.ACTION_ADAPTERS_ENABLED` and the `craft` family's vote:
-- fail-visible (a switched-off surface still lists its tasks and says why), in the stored
-- idiom so AppData.lua, which loads last, can turn it off.
if BBB.CRAFTING_ENABLED == nil then BBB.CRAFTING_ENABLED = true end

-- The shell's section id (UI/Window.lua's nav rows); its registry refuses any other.
local SECTION_ID = "crafting"
BBB.CRAFTING_SECTION = SECTION_ID

-- The task kind this section routes. `gather` tasks are the Gather tab's and never reach
-- the queue's pane.
local QUEUE_KIND = "craft"
local QUEUE_FAMILY = "craft"

-- ── The four tabs ───────────────────────────────────────────────────────────
--
-- In the order the tab bar lays them out. Gather is LAST so that hiding it — it is
-- shown only while the plan carries gather tasks — leaves no gap in the bar.
local TABS = { "queue", "recipes", "materials", "gather" }
BBB.CRAFTING_TABS = TABS

-- One function per tab, each with its literal key beside its literal fallback (the shape
-- the locale scanner reads); the tab bar is handed the same pairs.
local TAB_TEXT = {
    queue = function() return label("CRAFT_TAB_QUEUE", "Queue") end,
    recipes = function() return label("CRAFT_TAB_RECIPES", "Recipes") end,
    materials = function() return label("CRAFT_TAB_MATERIALS", "Materials") end,
    gather = function() return label("CRAFT_TAB_GATHER", "Gather") end,
}

-- ── The queue's states ──────────────────────────────────────────────────────
-- Seven, each with its own sentence. `window-closed` is apart from `blocked` because "no
-- profession window is open" is a one-click fix.
local STATES = {
    "no-plan", "no-tasks", "adapter-off", "not-verified", "window-closed",
    "blocked", "ready",
}
BBB.CRAFT_QUEUE_STATES = STATES

-- The row-level vocabulary, every word reachable: `ready`, `short` (materials the craft
-- cannot draw on, or a station or tool), `parts` (every material short is one the queue
-- makes first, CraftPlan.lua), `cooling` (the bags cover it and its cooldown still runs),
-- `wrong-profession`, `no-window`, `blocked` (the choke named a word), `disabled` (the
-- family's switch is off), `done` (every asked craft is counted) and `elsewhere` (a recipe
-- this lane cannot press: the separate enchanting window, an enchant, a quality slot).
local ROW_STATUS = { "ready", "short", "parts", "cooling", "wrong-profession", "no-window",
    "blocked", "disabled", "done", "elsewhere" }
BBB.CRAFT_ROW_STATUS = ROW_STATUS

local STATUS_TEXT = {
    ready = function() return label("CRAFT_STATUS_READY", "Ready") end,
    parts = function() return label("CRAFT_STATUS_PARTS", "Make parts first") end,
    -- A row says for how long (`view.readyIn`).
    cooling = function() return label("CRAFT_COOLDOWN", "Cooldown") end,
    elsewhere = function()
        return label("CRAFT_STATUS_ELSEWHERE", "Profession window")
    end,
    ["wrong-profession"] = function()
        return label("CRAFT_STATUS_WRONG_PROFESSION", "Wrong profession")
    end,
    ["no-window"] = function()
        if view.overviewShown() then
            return label("CRAFT_STATUS_PICK_PROFESSION", "Pick a profession")
        end
        return label("CRAFT_STATUS_NO_WINDOW", "Window closed")
    end,
    blocked = function() return label("CRAFT_STATUS_BLOCKED", "Blocked") end,
    disabled = function() return label("CRAFT_STATUS_SWITCHED_OFF", "Switched off") end,
    done = function() return label("CRAFT_STATUS_DONE", "Done") end,
    -- Why a blocked row is blocked, in its Status cell: one short word per refusal word;
    -- an unnamed word keeps "blocked". A table under the status table, not a local: the
    -- main chunk is at Lua's 200-local ceiling.
    why = {
        wrong_character = function()
            return label("CRAFT_STATUS_OTHER_CHARACTER", "Other character")
        end,
        wrong_realm = function() return label("CRAFT_STATUS_OTHER_REALM", "Other realm") end,
        -- Paused, where the switch is the one for this addon release (the banner's word).
        adapter_disabled = function()
            if type(BBB.ActionFamilyReleaseOff) == "function"
                and BBB:ActionFamilyReleaseOff("craft") then
                return label("CRAFT_STATUS_PAUSED", "Paused")
            end
            return label("CRAFT_STATUS_SWITCHED_OFF", "Switched off")
        end,
        adapter_unsupported = function()
            return label("CRAFT_STATUS_BY_HAND", "Craft by hand")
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
        player_locked = function() return label("ITEM_LOCK_REASON", "Locked") end,
    },
    -- The badge tone each row status wears, glyph and hue (never hue alone): startable
    -- `ok`, held by the bags or the wire `warn`, waiting on a window `info`, never pressed
    -- by this lane `muted`.
    tone = {
        ready = "ok", done = "ok", short = "warn", blocked = "warn",
        ["wrong-profession"] = "info", ["no-window"] = "info", parts = "info",
        cooling = "info", elsewhere = "muted", disabled = "muted",
    },
}

--- The word a row's Status cell renders. `short` takes how many of the recipe's
--- materials this character is short of, said as materials ("2 materials short"):
--- "Short N" on the other tabs counts units of one item.
function BBB:CraftRowStatusText(status, short)
    if status == "short" then
        local count = tonumber(short) or 0
        if count == 1 then
            return BBB.FormatLabel("CRAFT_STATUS_SHORT_ONE", "%d material short", count)
        end
        return BBB.FormatLabel("CRAFT_STATUS_SHORT", "%d materials short", count)
    end
    local entry = type(status) == "string" and STATUS_TEXT[status] or nil
    if type(entry) ~= "function" then return nil end
    return entry()
end

--- The short word naming why a blocked row cannot start, for its Status cell: the
--- refusal the choke named (or the queue's own: a recipe the game has not listed, a
--- task for another character), else "blocked".
function view.blockedWord(self, row)
    local code = type(row) == "table" and (row.why or row.reason) or nil
    local entry = type(code) == "string" and STATUS_TEXT.why[code] or nil
    if entry then return entry() end
    return self:CraftRowStatusText("blocked")
end

--- The badge tone (a theme state) a queue or gather row's Status cell wears.
function view.statusTone(self, row)
    if type(row) ~= "table" then return "muted" end
    -- A task the bags cover part of reads "ready 2/3", and one press can start it.
    if row.status == "short" and (tonumber(row.covered) or 0) >= 1 then return "ok" end
    return STATUS_TEXT.tone[row.status] or "muted"
end

--- The kit status whose own mark a Status cell wears, or nil for its tone's: Done shares
--- Ready's tone, and the mark tells them apart without the word.
function view.statusMark(row)
    if type(row) == "table" and row.status == "done" then return "done" end
    return nil
end

--- The Status cell of one queue row: the row's own word, except over a row the bags
--- cover only part of, where it says how many of the queued crafts they cover ("ready
--- 2/5"), since a press crafts what the bags cover. The row's status stays its lane's.
function BBB:CraftQueueStatusText(row)
    if type(row) ~= "table" then return nil end
    if row.status == "ready" or row.status == "short" then
        local queued = tonumber(row.remaining) or 0
        local covered = tonumber(row.covered) or 0
        if covered >= 1 and covered < queued then
            return BBB.FormatLabel("CRAFT_STATUS_READY_PART", "Ready %d/%d", covered, queued)
        end
    end
    if row.status == "blocked" then return view.blockedWord(self, row) end
    if row.status == "cooling" and row.cooling ~= nil then return view.readyIn(row.cooling) end
    return self:CraftRowStatusText(row.status, (tonumber(row.short) or 0) + (row.lacking or 0))
end

--- Whether a press over this queue row could start a craft now (its cell says ready,
--- "ready 2/3" included). The title row, the badge and the banner count the crafts these
--- rows cover, each material taken once (`view.shareMaterials`).
function BBB:CraftQueueRowStartable(row)
    if type(row) ~= "table" then return false end
    if row.status == "ready" then return true end
    return row.status == "short" and (tonumber(row.covered) or 0) >= 1
end

-- ── The refusal vocabulary ──────────────────────────────────────────────────
-- Consumed, never re-declared: the wire's words (`BBB.WORKFLOW_ACTION_BLOCK_REASONS` and
-- `BBB.WORKFLOW_RULE_BLOCK_REASONS`) already have sentences in the shipped surfaces. The
-- craft adapter's own sentence (`CraftRefusalText`) is asked first; a build with neither
-- degrades to the generic sentence, never to silence.
function BBB:CraftBlockedText(code)
    if type(code) ~= "string" or code == "" then return nil end
    -- The queue's word for another player's book: the press's own condition-5 sentence.
    if code == "foreign_book" and type(self.CraftStopText) == "function" then
        local ok, text = pcall(self.CraftStopText, self, "house_closed",
            { condition = 5, field = "foreign" })
        if ok and type(text) == "string" and text ~= "" then return text end
    end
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

local function call(object, method, ...)
    if type(object) ~= "table" then return nil end
    local fn = object[method]
    if not callable(fn) then return nil end
    local ok, result = pcall(fn, object, ...)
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
-- Every reader in this file goes through here, so an expired plan answers `no-plan` on
-- the next paint everywhere at once: the one `WorkflowPlanState` call site.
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
-- CraftSchematics.lua's `BBB:CraftOpenLine()` is the one reader, shared with the
-- adapter's condition 5; nil means no profession window is open. Never a flavor table.
local function professionName(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

-- The second answer is the Retail expansion child line (`BBB:CraftOpenLineNames`): a plan
-- row is on the open window when it names either; the player's own rows key by the first.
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

-- ── The carried container walk ──────────────────────────────────────────────
-- One walk per paint, over the carried bags only (`BBB:CraftCarriedBags`). A row's
-- readiness counts what the craft press counts (`view.haveFor`): the bags, and the banks
-- only where the client's craft call draws on them. Every read is Containers.lua's,
-- contained.

--- What this character carries, as `byId[itemId]` (every variant summed) and
--- `byKey["i:<id>:<variant>"]` (one variant): a plain `i:2589` names the item however the
--- stack is suffixed, a suffixed `i:2564:12` one variant of it.
function BBB:CraftCarried()
    local out = { byId = {}, byKey = {}, heldById = {}, heldByKey = {}, readable = false }
    local api = BBB.Containers.readApi()
    if not api then return out end
    out.readable = true
    local bags = callable(self.CraftCarriedBags) and self:CraftCarriedBags() or { 0 }
    local scratch = {}
    for _, bag in ipairs(bags) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag) do
            local stack = BBB.Containers.readSlot(api, bag, slot, scratch)
            local id = stack and stack.itemId
            if id and stack.count > 0 then
                local count, key, variant = stack.count, stack.key, stack.variant
                out.byId[id] = (out.byId[id] or 0) + count
                if variant then out.byKey[key] = (out.byKey[key] or 0) + count end
                -- A stack the player locked is counted apart: kept, never stock to plan with.
                if BBB.Containers.playerHeld(bag, slot) then
                    out.heldById[id] = (out.heldById[id] or 0) + count
                    if variant then out.heldByKey[key] = (out.heldByKey[key] or 0) + count end
                end
            end
        end
    end
    return out
end

--- How many units of `itemKey` in this character's bags stand in stacks the player locked,
--- under the two-form rule above.
function view.lockedFor(carried, itemKey)
    if type(carried) ~= "table" or type(itemKey) ~= "string" then return 0 end
    local byKey, byId = carried.heldByKey, carried.heldById
    if itemKey:match("^i:%d+:%d+$") then return type(byKey) == "table" and byKey[itemKey] or 0 end
    local id = tonumber(itemKey:match("^i:(%d+)$"))
    if not id or type(byId) ~= "table" then return 0 end
    return byId[id] or 0
end

--- How many of `itemKey` this character carries outside the stacks it locked, under the
--- two-form rule above.
local function carriedFor(carried, itemKey)
    if type(carried) ~= "table" or type(itemKey) ~= "string" then return 0 end
    local all
    if itemKey:match("^i:%d+:%d+$") then
        all = carried.byKey[itemKey] or 0
    else
        local id = tonumber(itemKey:match("^i:(%d+)$"))
        if not id then return 0 end
        all = carried.byId[id] or 0
    end
    local free = all - view.lockedFor(carried, itemKey)
    return free > 0 and free or 0
end

--- How many of `itemKey` a craft can draw on: the carried count, through the press's own
--- condition 9 count (`BBB:CraftMaterialCount`), asked once per item per walk, less the
--- units in stacks the player locked, which that count holds. The second answer is true
--- where that count already holds the banks' stock.
function view.haveFor(carried, itemKey)
    local have = carriedFor(carried, itemKey)
    if type(carried) ~= "table" or type(itemKey) ~= "string"
        or not callable(BBB.CraftMaterialCount) then
        return have, false
    end
    carried.counted = carried.counted or {}
    local known = carried.counted[itemKey]
    if known == nil then
        local locked = view.lockedFor(carried, itemKey)
        local all = have + locked
        local ok, n, banks = pcall(BBB.CraftMaterialCount, BBB, itemKey, all)
        n = ok and tonumber(n) or nil
        if n == nil or n ~= n or n < all then n = all end
        known = { n = n - locked, banks = ok and banks == true }
        carried.counted[itemKey] = known
    end
    return known.n, known.banks
end

--- Whether a craft the game draws `itemKey` for may drain a stack the player locked: the
--- press's own stop (`BBB:CraftLockStops`), else any carried stack of the item locked.
function view.lockStops(itemKey)
    local id = type(itemKey) == "string" and tonumber(itemKey:match("^i:(%d+)")) or nil
    if id == nil then return false end
    if callable(BBB.CraftLockStops) then
        local ok, stops = pcall(BBB.CraftLockStops, BBB, "i:" .. id)
        return not ok or stops == true
    end
    return BBB.Containers.playerHeldKey("i:" .. id) == true
end

--- Whether the lock holds a material slot: its item or any tier or alternative it takes.
function view.slotLocked(reagent)
    if type(reagent) ~= "table" or reagent.optional then return false end
    if view.lockStops(reagent.itemKey) then return true end
    for _, other in ipairs(type(reagent.alternatives) == "table" and reagent.alternatives or {}) do
        if view.lockStops(("i:%d"):format(other)) then return true end
    end
    return false
end

--- Whether the press over `row` stops on the lock for one of its materials.
function view.rowLocked(row)
    for _, reagent in ipairs(type(row) == "table" and row.reagents or {}) do
        if view.slotLocked(reagent) then return true end
    end
    return false
end

-- ── The name ladder ─────────────────────────────────────────────────────────
-- A row's name is the client's, never the plan's server-authored text: the client's own
-- recipe name by id (modern only), else the result item's cached name, else a load request
-- with CRAFT_ITEM_PENDING shown until GET_ITEM_INFO_RECEIVED (`GetItemInfo` answers nil for
-- an uncached item). Session memory only: persisting the client's cache spends the budget.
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

-- Armed only while a name is pending (AHSearch.lua's rule), so nothing stays registered
-- between request and answer. The frame is unnamed: a named frame becomes a global.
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
            if next(pendingNames) == nil then disarmNames() end
            -- One repaint for the whole burst.
            scheduleRefresh()
            -- The profession window names the same materials.
            if BBB.FIRST_OPEN == true and callable(BBB.CraftOverlayNamesArrived) then
                pcall(BBB.CraftOverlayNamesArrived, BBB)
            end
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

--- The client's own name for item `itemId`, or nil while it is not loaded: the load is asked for, and
--- nothing is said in its place.
function BBB:CraftItemName(itemId)
    return resultItemName(self, tonumber(itemId))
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

--- The client's own spell name for a recipe addressed by spell id: on the legacy clients,
--- whose recipe reads go by row index, the one by-id name a queued recipe keeps after the
--- window closes. Feature-detected in falling order of currency.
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
    return label("CRAFT_ITEM_PENDING", "loading…")
end

-- ── The money leaves ────────────────────────────────────────────────────────
-- A closed list in the pane's order, so a later wire field cannot render itself.
-- `marginCopper` is the only signed leaf: its sign is carried out and rendered as its own
-- label, since the money formatter refuses a negative.
local MONEY_FIELDS = {
    { key = "unitCostCopper", label = "cost" },
    { key = "unitRevenueCopper", label = "revenue" },
    { key = "ahCutCopper", label = "cut" },
    { key = "marginCopper", label = "margin", signed = true },
}

-- A task's leaves are per output item (spec 05 §6.4: unitCost = totalReagentCost /
-- resultQtyPerCraft), so their labels say "each" rather than borrow the per-craft labels
-- of the player's own rows. The cut's label is `BBB:CraftCutRateLabel`'s.
local FIELD_TEXT = {
    cost = function() return label("CRAFT_FIELD_COST", "Cost each") end,
    revenue = function() return label("CRAFT_FIELD_REVENUE", "Sells for each") end,
    cut = function() return label("CRAFT_FIELD_CUT", "AH cut") end,
    margin = function() return label("CRAFT_FIELD_MARGIN", "Profit each") end,
    loss = function() return label("CRAFT_FIELD_MARGIN_LOSS", "Loss each") end,
}

local legendEntry = BBB.ActionKit.legendEntry

--- One money row for the confirm pane: the copper, the sentence naming its source and
--- age, and whether it is negative; nil where the leaf carries an absence code or its
--- legend entry does not resolve, so no figure renders without its source.
function BBB:CraftMoneyLine(action, key)
    if type(action) ~= "table" or type(key) ~= "string" then return nil end
    local leaf = action[key]
    if type(leaf) ~= "table" then return nil end
    if type(leaf.copper) ~= "number" then return nil end
    local entry = legendEntry(action, leaf)
    if entry == nil then return nil end
    -- The source in the player's words through `BBB:TaskSourceText` (a figure the task
    -- list set reads "set by your task list", "dbmarket" "market value"); a custom name
    -- is drawn sanitized.
    local source
    local reader = callable(self.TaskSourceText) and self.TaskSourceText
        or self.SourceAttributionText
    if callable(reader) then
        local ok, text = pcall(reader, self, entry.name, entry.asOf)
        if ok and type(text) == "string" then source = text end
    end
    if source == nil then return nil end
    return leaf.copper, source, leaf.copper < 0
end

--- The cut row's label, carrying the rate it was derived at. `cutRateBps` is a bare
--- integer on the wire with no origin or age, so it rides in the label beside revenue's
--- source rather than as a chip that would invent an `asOf`.
function view.cutLabel(self, action)
    local base = FIELD_TEXT.cut()
    if type(action) ~= "table" then return base end
    local bps = tonumber(action.cutRateBps)
    if bps == nil then return base end
    return self:CraftCutRateLabel(bps)
end

--- Whether the cut or the profit leaf is the figures above it worked out, the one case
--- where its line names no source of its own: the cut the revenue at `cutRateBps`
--- (half-up, spec 05 § 6.4), the profit the revenue less the cut and the cost. The
--- wire does not promise either.
function view.workedOut(action, key)
    local function copperOf(leafKey)
        local leaf = action[leafKey]
        return type(leaf) == "table" and type(leaf.copper) == "number" and leaf.copper or nil
    end
    local revenue, cut = copperOf("unitRevenueCopper"), copperOf("ahCutCopper")
    if revenue == nil or cut == nil then return false end
    if key == "ahCutCopper" then
        local bps = tonumber(action.cutRateBps)
        return bps ~= nil and cut == math.floor(revenue * bps / 10000 + 0.5)
    end
    local cost = copperOf("unitCostCopper")
    return key == "marginCopper" and cost ~= nil and copperOf(key) == revenue - cut - cost
end

-- The Recipes tab's profession chooser (its functions are with the layout, below).
local chooser = { line = nil, lines = {}, shown = false, WIDTH = 150, FLOOR = 96, ALL = "*" }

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

--- Re-read the section's nav badge while the window is on screen: the badge reads the
--- plan, the bags and the profession window, so it moves while another section shows.
function view.announceBadge(self)
    if not callable(UI.RefreshSectionBadge) or not callable(UI.WindowFrame) then return end
    local ok, win = pcall(UI.WindowFrame)
    if not ok or type(win) ~= "table" or not callable(win.IsVisible) then return end
    local okShown, shown = pcall(win.IsVisible, win)
    if okShown and shown == true then pcall(UI.RefreshSectionBadge, SECTION_ID) end
end

--- The "next" mark over a row's status word: the row Craft next acts on while nothing
--- is selected ("next · ready 2/5").
function view.nextStatusText(self, word)
    return BBB.FormatLabel("CRAFT_STATUS_NEXT", "Next · %s", word)
end

--- The width a Status cell needs for its mark and the widest of `words` this fill wrote,
--- or nil where nothing can be measured. Measured in the badge's own face on a hidden
--- probe (UI.Badge draws one type step under the body, after its mark), not the list's
--- body-face `sample`, which overshoots at 1.4x text.
function view.badgeWidth(self, words)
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
    -- The mark's slot and gap (UI.Badge's own), then the word, to the next whole unit; no
    -- slack, since the badge does not bound its word and every unit is the name's.
    local gap, theme = 2, UI.Theme
    if type(theme) == "table" and callable(theme.space) then
        local ok, step = pcall(theme.space, "xs")
        if ok and type(step) == "number" then gap = step end
    end
    return math.ceil((tonumber(UI.BADGE_GLYPH_SLOT) or 12) + gap + most)
end

-- An Age column's declared width, which each fill widens to its longest age: on Retail and WoW
-- Forever an age and at most one word, up to this sample's width at the text size in force, elsewhere
-- its source's words too.
function view.ageWidth(classic) return BBB.FIRST_OPEN == true and 68 or classic end
view.AGE_SAMPLE = BBB.FIRST_OPEN == true and ("0"):rep(20) or nil

-- The columns the queue carries, headed from `UI.ColumnLabel` where it has the word. A
-- table: the recipe flexes, everything after it right-aligned. Profit is one craft's
-- market profit for the player's own rows, blank on a plan task's (whose margin is the
-- pane's, beside its legend). Age shares Profit's priority and sits before it, and a list
-- too narrow for Profit drops Age with it (`view.queueFit`): a figure never stands without
-- its source and age, nor an age beside no figure. Queued counts the crafts still queued
-- (the Recipes tab's Make is what bags make); Materials, how many of the recipe's
-- materials the bags hold for every one of them (the Status cell counts the crafts the
-- bags cover, or the materials short).
-- A narrowing list drops From, then Materials, then Queued (the Status cell says both:
-- "ready 2/5", "2 materials short") before the one money column and its age.
local COLUMNS = {
    { key = "recipe", titleId = "RECIPE", flex = true, min = 140, cell = "item",
        sortable = true },
    { key = "origin", titleId = "FROM", width = 76, cell = "text", priority = 7 },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age",
        width = view.ageWidth(116), fitSample = view.AGE_SAMPLE, cell = "text", priority = 4,
        color = "text.mid", required = true },
    { key = "make", titleKey = "CRAFT_COL_QUEUED", titleFallback = "Queued", width = 56,
        cell = "num", justify = "RIGHT", priority = 5 },
    { key = "mats", titleKey = "CRAFT_COL_MATS_ALL", titleFallback = "Materials",
        width = 92, cell = "text", justify = "RIGHT", priority = 6 },
    { key = "profit", titleKey = "CRAFT_COL_PROFIT", titleFallback = "Profit each",
        cell = "money", priority = 4, required = true },
    -- A badge, led so its caption does not run on from "Have mats". 122 is its floor:
    -- `view.listColumns` widens it to the widest word this fill wrote.
    { key = "status", titleId = "STATUS", width = 122, cell = "badge", lead = true },
}

-- The figure columns of the queue: what a paint that drew no figure leaves out.
COLUMNS.figureKeys = { age = true, profit = true }

-- The narrowest a flex name column's floor is lowered to when its names are short
-- (`view.listColumns`).
view.FLEX_NAME_MIN = 96

-- The set `view.listColumns` last laid for each declared set, so a fill that moves nothing
-- hands the list the table it already holds; `laidKept` the same per kept rank.
view.laid = setmetatable({}, { __mode = "k" })
view.laidKept = {}

--- Where an item column's name starts in its cell: past the list's icon (a row less four)
--- and the kit's small gap. 0 for any other column.
function view.nameInset(column)
    if type(column) ~= "table" or column.cell ~= "item" then return 0 end
    return themeRow("regular", 20) - 4 + view.space("sm", 4)
end

--- A bar that tells its host its height (`bar:OnHeight`) has its pane's stack lay the
--- list above to its top in the same call; a bar without it is laid out as before, by the
--- stack it re-flows itself.
function view.followBar(bar, stack)
    if type(bar) ~= "table" or not callable(bar.OnHeight) or type(stack) ~= "table" then
        return false
    end
    return (pcall(bar.OnHeight, bar, function()
        if stack._barFlowing then return end
        stack._barFlowing = true
        call(stack, "Reflow")
        stack._barFlowing = nil
    end))
end

function view.space(token, fallback)
    local theme = UI.Theme
    if type(theme) ~= "table" or not callable(theme.space) then return fallback end
    local ok, step = pcall(theme.space, token)
    if ok and type(step) == "number" then return step end
    return fallback
end

--- A row's name as an item column's cell draws it, off disk or not: through the sanitizer
--- once at the fill, since the cell writes what it is handed.
function view.safeName(text)
    if type(text) ~= "string" or not callable(BBB.SafeEcho) then return text end
    return BBB.SafeEcho(text, tonumber(UI.UNTRUSTED_DEFAULT_BYTES) or 480)
end

--- Bind an item column's cell: the row's own name beside its item's icon, or the name
--- alone where the row names no item.
function view.bindItem(cell, itemId, name)
    if type(cell) ~= "table" then return end
    if itemId ~= nil and callable(cell.BindItem) then
        cell:BindItem(itemId, name)
    elseif callable(cell.SetItem) then
        cell:SetItem(nil, nil, name, true)
    end
end

--- The queue list's figure and the age that dates it stand or go together: of the drop
--- ranks down to theirs, the list takes the set laid for the most columns whose floors fit
--- its width (`view.ladder`), so the name's rise is paid only by columns that stand there;
--- a list too narrow for the figures takes the set without both, never Age alone, and
--- without every column the list drops before them, so the room they leave is not handed
--- to a column of less worth. While a resize waits for the list to lay its new size out
--- (`view.fitPending`), the layout is the old size's and decides nothing: the fit after
--- it does.
function view.queueFit(list, provider, width)
    if type(list) ~= "table" or type(provider) ~= "table" or type(provider.laid) ~= "table" then
        return
    end
    if view.fitPending then return end
    width = tonumber(width) or view.laidWidth(list)
    local set = view.queueSet(provider, width)
    if provider.columns ~= set then
        provider.columns = set
        call(list, "SetProvider", provider)
    end
    if view.figuresStand(list) then return end
    -- The list's own room is less than its measure (a search box in its header).
    provider.columns = view.queueDropped(provider)
    call(list, "SetProvider", provider)
end

--- Whether the queue list shows Profit each, or drops its Age with it on its own.
function view.figuresStand(list)
    return call(list, "ColumnShown", "profit") ~= false
        or call(list, "ColumnShown", "age") ~= true
end

--- The set the queue list takes at `width` (`view.queueFit`): the whole laid set where
--- no width is known yet.
function view.queueSet(provider, width)
    if type(width) ~= "number" then return provider.laid end
    local rank = 1
    for _, column in ipairs(COLUMNS) do
        if COLUMNS.figureKeys[column.key] and (tonumber(column.priority) or 1) > rank then
            rank = tonumber(column.priority)
        end
    end
    return view.ladder(provider, COLUMNS, width, rank) or view.queueDropped(provider)
end

--- What `set`'s columns of drop rank `rank` or lower need across by the list's own fit:
--- each at its floor, in the compact money form the list takes before it drops a column.
--- nil where the list cannot say.
function view.coreNeed(set, rank)
    if not callable(UI.ListDeclaredWidth) then return nil end
    local core = {}
    for _, column in ipairs(set) do
        if (tonumber(column.priority) or 1) <= rank then
            local floor = view.columnFloor(column)
            if not column.flex and floor ~= column.width then
                local copy = {}
                for key, value in pairs(column) do copy[key] = value end
                copy.width, copy.minWidth = floor, nil
                column = copy
            end
            core[#core + 1] = column
        end
    end
    local ok, need = pcall(UI.ListDeclaredWidth, core, nil, true)
    if ok and type(need) == "number" then return need end
    return nil
end

--- The drop ranks of `set`'s columns, highest first.
function view.dropRanks(set)
    local ranks, known = {}, {}
    for _, column in ipairs(set) do
        local priority = tonumber(column.priority) or 1
        if priority > 1 and not known[priority] then ranks[#ranks + 1], known[priority] = priority, true end
    end
    table.sort(ranks, function(a, b) return a > b end)
    return ranks
end

--- THE RANK LADDER. Of `declared`'s drop ranks, highest first and none under `least`, the
--- set laid for the first whose columns (that rank and under) fit `width` at their floors:
--- the whole set's own lay at the top rank, else the one whose name's rise only those
--- columns pay (`view.layRank`), so a payer the list drops first never leaves the rise to
--- push out a column it keeps; one that fits with less gutter gives that first
--- (`view.leanSet`). nil where none fits.
function view.ladder(provider, declared, width, least)
    for index, rank in ipairs(view.dropRanks(declared)) do
        if rank < (least or 1) then break end
        local set = view.layRank(provider, declared, index > 1 and rank or nil)
        local need = view.coreNeed(set, rank)
        if need == nil or need <= width then
            return need ~= nil and view.leanSet(set, rank, 0, width) or view.badgeWhole(set, rank, width)
        end
        local lean = view.leanSet(set, rank, need - width, width)
        if lean ~= nil then return lean end
    end
    return nil
end

--- `set` with the gutters before its `trim` columns of drop rank `rank` or under narrower by `owed`, or
--- gone where the Recipes list at `width` would still drop one of that rank: its own room can be a
--- little less than the floors say. nil where it has no such gutter, or they do not come to it.
function view.leanSet(set, rank, owed, width)
    local total = 0
    for _, column in ipairs(set) do
        if column.trim and (tonumber(column.priority) or 1) <= rank then total = total + (tonumber(column.inset) or 0) end
    end
    if total == 0 or not callable(UI.ListShownFor) then return nil end
    local function stands(each)
        local ok, shown = pcall(UI.ListShownFor, view.bomList, each, width)
        if not ok or shown == nil then return true end
        for _, column in ipairs(each) do
            if (tonumber(column.priority) or 1) <= rank and not shown[column.key]
                and not (callable(UI.ListColumnHidden) and UI.ListColumnHidden(view.bomList, column.key) == true) then
                return false
            end
        end
        return true
    end
    owed = math.ceil(owed)
    for _, less in ipairs(owed < total and { owed, total } or { owed }) do
        local each = less <= total and view.lessGutter(set, rank, less) or nil
        if each ~= nil and stands(each) then return each end
    end
    return nil
end

--- `set` with `less` units taken off those gutters, the one of the column the list drops first giving
--- first; one table per set, rank and room, so a repaint hands the list the set it holds.
function view.lessGutter(set, rank, less)
    if less <= 0 then return set end
    view.leanSets = view.leanSets or setmetatable({}, { __mode = "k" })
    view.leanSets[set] = view.leanSets[set] or {}
    local id = rank .. ":" .. less
    local lean = view.leanSets[set][id]
    if lean ~= nil then return lean end
    lean = {}
    local order = {}
    for key, value in pairs(set) do lean[key] = value end
    for index, column in ipairs(set) do
        if column.trim and (tonumber(column.inset) or 0) > 0 and (tonumber(column.priority) or 1) <= rank then
            order[#order + 1] = index
        end
    end
    table.sort(order, function(a, b)
        local pa, pb = tonumber(set[a].priority) or 1, tonumber(set[b].priority) or 1
        if pa ~= pb then return pa > pb end
        return a > b
    end)
    for _, index in ipairs(order) do
        if less > 0 then
            local copy = {}
            for key, value in pairs(set[index]) do copy[key] = value end
            local give = math.min(copy.inset, less)
            copy.inset, less = copy.inset > give and copy.inset - give or nil, less - give
            lean[index] = copy
        end
    end
    view.leanSets[set][id] = lean
    return lean
end

--- `set` with its badge's floor raised to the most the floors of `rank` still fit `width`
--- with (its width where they fit whole): UI.List shrinks every floored column in
--- proportion to its give, so a floor lower than the badge needed cut its word beside
--- columns with blank to spare. The answer is held per set, rank and width, so a repaint
--- hands the list the same table.
function view.badgeWhole(set, rank, width)
    view.wholeSets = view.wholeSets or setmetatable({}, { __mode = "k" })
    local held = view.wholeSets[set]
    if held ~= nil and held.rank == rank and held.width == width then return held.set end
    local out = set
    for index, column in ipairs(set) do
        local floor, full = tonumber(column.minWidth), tonumber(column.width) or 0
        if column.cell == "badge" and floor ~= nil and floor < full then
            local whole = {}
            for i, entry in ipairs(set) do whole[i] = entry end
            local copy = {}
            for key, value in pairs(column) do copy[key] = value end
            copy.minWidth = nil
            whole[index] = copy
            local need = view.coreNeed(whole, rank)
            -- A unit under what fits, so a rounding step never drops a column for it.
            local raised = need ~= nil and full - math.max(0, math.ceil(need - width) + 1) or floor
            if need ~= nil and need <= width then
                out = whole
            elseif raised > floor then
                copy.minWidth = raised
                out = whole
            end
        end
    end
    view.wholeSets[set] = { rank = rank, width = width, set = out }
    return out
end

--- `declared` laid over the provider's last fill with only the columns of drop rank `rank`
--- or under paying (`view.listColumns`' keptOnly; nil: every column), once per fill.
function view.layRank(provider, declared, rank)
    local ranked = provider.ranked
    if ranked == nil then
        ranked = {}
        provider.ranked = ranked
    end
    local sets = ranked[declared]
    if sets == nil then
        sets = {}
        ranked[declared] = sets
    end
    local key = rank or "all"
    local set = sets[key]
    if set == nil then
        local fill = provider.fill or {}
        local cap = nil
        for _, column in ipairs(provider.laid or {}) do
            if column.cell == "badge" then
                cap = (tonumber(column.width) or 0) - (tonumber(column.minWidth) or column.width or 0)
            end
        end
        set = view.listColumns(BBB, declared, fill.figures, provider.cache, fill.count or 0,
            fill.badge, rank, cap)
        if (provider.flags or {}).learn == "all" then set = view.mostNamesFloor(provider, set) end
        sets[key] = set
    end
    return set
end

--- The queue's set without Profit each and its Age, and without every column the list
--- drops before them (`view.queueFit`), its name paid only by the columns that stay.
function view.queueDropped(provider)
    local sets = provider.ranked and provider.ranked[COLUMNS]
    if sets ~= nil and sets.dropped ~= nil then return sets.dropped end
    local laid = view.layRank(provider, COLUMNS, 1)
    local rank = 1
    for _, column in ipairs(laid) do
        if COLUMNS.figureKeys[column.key] and (tonumber(column.priority) or 1) > rank then
            rank = tonumber(column.priority)
        end
    end
    local kept = {}
    for _, column in ipairs(laid) do
        if not COLUMNS.figureKeys[column.key] and (tonumber(column.priority) or 1) <= rank then
            kept[#kept + 1] = column
        end
    end
    provider.ranked[COLUMNS].dropped = kept
    return kept
end

--- A paint's fresh fill handed to the queue list in one call: the set its width takes
--- where the width is known (`view.queueSet`), else the whole set, and `view.queueFit`
--- checks the list's own layout of it.
function view.queueHand(list, provider)
    local width = view.laidWidth(list)
    if not view.fitPending and width ~= nil then
        provider.columns = view.queueSet(provider, width)
    end
    list:SetProvider(provider)
    view.queueFit(list, provider, width)
end

--- ONE PANE, ONE MONEY FORM: the pane's list and bar take the compact form where either
--- needs it (UI.PaneMoneyTight), and the detail's figures beside them spell it (`groups`:
--- arrays of figure lines, a line's `value` its money). Answers the form.
function view.paneForm(list, bar, groups)
    if not callable(UI.PaneMoneyTight) then return nil end
    local tight = UI.PaneMoneyTight(list, bar) == true
    for _, group in ipairs(groups or {}) do
        for _, row in pairs(group) do
            if type(row) == "table" then call(row.value, "SetTight", tight) end
        end
    end
    return tight
end

-- Each tab's one form: its list, its bar and its detail's figures.
function view.bomForm()
    local panel = view.bomDetail
    return view.paneForm(view.bomList, view.bomBar, panel and { panel.figures, panel.lineRows })
end

function view.needForm()
    local panel = view.needDetail
    return view.paneForm(view.needList, view.needFooter, panel and { { panel.unit } })
end

function view.queueForm()
    local panel = view.pane
    return view.paneForm(view.list, view.bar, panel and { panel.rows })
end

--- The pane's form taken again on every layout of `pane` (a resize carries the list
--- across its form there), in the same call; `form` applies it.
function view.holdPaneForm(pane, form)
    if type(pane) ~= "table" or not callable(pane.Reflow) then return end
    local base = pane.Reflow
    pane.Reflow = function(frame)
        local answer = base(frame)
        form()
        return answer
    end
end

--- The width a list lays its columns at, else its frame's.
function view.laidWidth(list)
    return tonumber(call(list, "LaidWidth")) or tonumber(call(list, "GetWidth"))
end

--- A declared column's floor as the list settles it: a flex column's `minWidth` or `min`,
--- a fixed one's `minWidth` where it is under the width, else the width.
function view.columnFloor(column)
    local width = tonumber(column.width) or 0
    local floor = tonumber(column.minWidth)
    if column.flex then return floor or tonumber(column.min) or width end
    if floor ~= nil and floor < width then return floor end
    return width
end

--- What a column's caption needs by the list's own measure (the header's face, and the
--- sort arrow's room where it sorts): a set of that caption alone, less an empty set.
--- nil where the list cannot say.
function view.captionNeed(column)
    if not callable(UI.ListDeclaredWidth) then return nil end
    local okBare, bare = pcall(UI.ListDeclaredWidth, {})
    local okOne, one = pcall(UI.ListDeclaredWidth, { { key = column.key,
        titleId = column.titleId, titleKey = column.titleKey,
        titleFallback = column.titleFallback, sortable = column.sortable, sample = "" } })
    if not okBare or not okOne or type(bare) ~= "number" or type(one) ~= "number" then
        return nil
    end
    return one - bare
end

--- The blank a fixed word column leaves past its widest written string (`widest`, with the
--- widening's four units over it) and past its caption: what it may give a flex name
--- without cutting either. 0 for any other column.
function view.wordSlack(column, widest)
    local width = tonumber(column.width) or 0
    if column.flex or column.cell ~= "text" or width <= 0 then return 0 end
    local caption = view.captionNeed(column)
    if caption == nil then return 0 end
    local need = math.max(math.ceil(widest(column.key)) + 4, math.ceil(caption))
    return width > need and width - need or 0
end

-- ── The columns one paint shows ─────────────────────────────────────────────
-- Fits the declared set to what a paint drew: a paint with no figure leaves its figure
-- columns out (`figureKeys`); the age column (and other `fitKeys`, or `fitBareKeys` on a
-- bare paint) widens to the widest string written, up to twice its width, or to its `fitSample`
-- where that draws wider; a badge column
-- to `badge`'s measure. A word column gives the flex name its blank (`view.wordSlack`),
-- then a widened column what it took (its `minWidth`), never more: blank costs nothing,
-- a widening is words. A badge's widening is paid from the blank left, before any gutter
-- is laid from it, and may be cut by what blank could not pay before a column drops.
-- `keptOnly`, a drop rank: only the columns of that rank or under give (the ones a list
-- that keeps that rank still shows), so no column the list keeps there drops for the name
-- where the others are gone; a badge's words narrower than its floor give the blank back
-- too. `cutCap`: the most a badge is cut by (a narrower rank's set cuts its word no more
-- than the whole set does; past that a column goes first). Answers the set to hand the
-- list (the declared one where nothing changes).
function view.listColumns(self, columns, figures, cache, count, badge, keptOnly, cutCap)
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
    -- What each column in `out` may give the flex name, by its place: a widened column
    -- what it took past its declared width (`extra` sums them), a word column its blank.
    local room, extra = {}, 0
    -- The columns whose room is their own widening, and the badge's widening still owed.
    local took, badgeAt, badgeCost = {}, nil, 0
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
                    badgeAt, badgeCost = #out + 1, need - declared
                elseif keptOnly and need > 0 then
                    -- Kept only: words narrower than the floor give the blank back before
                    -- a figure drops, never under the caption.
                    local floor = math.max(need, math.ceil(view.captionNeed(column) or declared))
                    if floor < declared then
                        local honest = {}
                        for key, value in pairs(column) do honest[key] = value end
                        honest.minWidth = floor
                        column = honest
                        changed = true
                    end
                end
            elseif (fit[column.key] or fitBare[column.key]) and declared > 0 then
                -- A few units over the measured string, so a rounding step in the
                -- client's own measure never cuts the last glyph; never more than twice
                -- the declared width, past which the cell cuts its sentence as it did.
                local need, most = math.ceil(widest(column.key)) + 4, 2 * declared
                if need > most and column.fitSample ~= nil then
                    probe:SetUntrusted(column.fitSample)
                    most = math.max(most, math.ceil(UI.TextWidth(probe, 0)))
                    probe:Clear()
                end
                if need > most then need = most end
                if need > declared + 4 then
                    local wider = {}
                    for key, value in pairs(column) do wider[key] = value end
                    wider.width = need
                    column = wider
                    changed = true
                    -- A `whole` column's words pay for no name.
                    if not column.whole then
                        room[#out + 1] = need - declared
                        took[#out + 1] = true
                    end
                end
            end
            out[#out + 1] = column
        end
    end
    -- Kept only: a column the list drops before that rank leaves no room where the rank
    -- needs it, so its blank pays nothing.
    local rank = tonumber(keptOnly)
    local function pays(column)
        return rank == nil or (tonumber(column.priority) or 1) <= rank
    end
    for index, given in pairs(room) do
        if pays(out[index]) then extra = extra + given else room[index] = 0 end
    end
    local flexAt = nil
    for index = 1, #out do
        if out[index].flex and flexAt == nil then flexAt = index end
    end
    -- The blank each word column leaves, measured once and only where something asks.
    local slackMeasured = false
    local function measureSlack()
        if slackMeasured then return 0 end
        slackMeasured = true
        local found = 0
        for index = 1, #out do
            if room[index] == nil and index ~= flexAt then
                room[index] = pays(out[index]) and view.wordSlack(out[index], widest) or 0
                found = found + room[index]
            end
        end
        return found
    end
    -- `owed` taken from the columns' room, each lowering its floor by its share: blank
    -- before words (`wordsToo`), and within each rightmost first, a sentence before the
    -- age that dates a figure; or in `order`, blank alone. Answers what no column could
    -- give.
    local function settle(owed, wordsToo, order)
        local function take(index)
            local give = math.min(room[index], owed)
            local given = {}
            for k, value in pairs(out[index]) do given[k] = value end
            given.minWidth = (tonumber(given.minWidth) or given.width) - give
            out[index] = given
            room[index] = room[index] - give
            owed = owed - give
        end
        if order ~= nil then
            for _, index in ipairs(order) do
                if owed > 0 and (room[index] or 0) > 0 and not took[index] then take(index) end
            end
            return owed
        end
        for pass = 1, wordsToo and 4 or 2 do
            for index = #out, 1, -1 do
                local aged = drop[out[index].key] == true
                if owed > 0 and (room[index] or 0) > 0 and aged == (pass % 2 == 0)
                    and (took[index] == true) == (pass > 2) then
                    take(index)
                end
            end
        end
        return owed
    end
    -- THE NAME'S FLOOR. A flex name column whose every name this fill wrote is narrower
    -- than its floor lowers it to the widest (never under FLEX_NAME_MIN), so a short
    -- deficit is paid from blank rather than by dropping a column. A name past the floor
    -- rises to its words where what the widened columns took and the blank the word
    -- columns leave cover the rise, and those columns give that much back; a rise they
    -- cannot cover is not made. An item column's names stand past their icon, and the
    -- icon's room is paid the same way over the floor the bare names take; where it cannot
    -- be, the bare names' floor stands. The floors never sum wider, so no column drops for
    -- a name or its icon.
    local pay = 0
    if flexAt ~= nil then
        local key = out[flexAt].key
        local floor = tonumber(out[flexAt].minWidth) or tonumber(out[flexAt].min) or 0
        -- The room the others can give: the widened columns' extra, then (measured once,
        -- where that falls short) the blank each word column leaves.
        local cover = extra
        local function coverFor(cost)
            if cost > cover then cover = cover + measureSlack() end
            return cover
        end
        -- The floor the names take with `pad` units before each, and the rise past it,
        -- measured exactly only up to what the others could cover.
        local function ask(pad)
            local words = widest(key, floor - pad)
            if words <= 0 then return floor, 0 end
            local need = math.ceil(words) + pad
            local names = math.max(need + 4, view.FLEX_NAME_MIN)
            if names < floor then return names, 0 end
            if need + 1 <= floor then return floor, 0 end
            need = math.ceil(widest(key, floor + coverFor(need + 1 - floor) + 1 - pad)) + pad
            return floor, need + 1 - floor
        end
        local bare, bareRise = ask(0)
        local art, artRise = bare, bareRise
        local inset = view.nameInset(out[flexAt])
        if inset > 0 then art, artRise = ask(inset) end
        local cost, floorTo = art + artRise - bare, bare
        if cost <= 0 or cost <= coverFor(cost) then
            floorTo, pay = art + artRise, math.max(cost, 0)
        elseif bareRise > 0 and bareRise <= coverFor(bareRise) then
            floorTo, pay = bare + bareRise, bareRise
        end
        if floorTo ~= floor then
            local named = {}
            for k, value in pairs(out[flexAt]) do named[k] = value end
            named.minWidth = floorTo
            out[flexAt] = named
            changed = true
        end
    end
    if pay > 0 then
        changed = true
        measureSlack()
        settle(pay, true)
    end
    if badgeCost > 0 then
        measureSlack()
        -- From the column the list keeps longest first: a column it drops sooner leaves
        -- the badge its room only while it stands.
        local order = {}
        for index = 1, #out do order[index] = index end
        table.sort(order, function(a, b)
            local pa, pb = tonumber(out[a].priority) or 1, tonumber(out[b].priority) or 1
            if pa ~= pb then return pa < pb end
            return a < b
        end)
        local unpaid = settle(badgeCost, false, order)
        if cutCap ~= nil and unpaid > cutCap then unpaid = cutCap end
        if unpaid > 0 then
            local cut = {}
            for k, value in pairs(out[badgeAt]) do cut[k] = value end
            cut.minWidth = cut.width - unpaid
            out[badgeAt] = cut
        end
    end
    if view.layGutters(out, widest) then changed = true end
    -- What blank is left then: a `trim` column's floor is its widest word or its caption, so no other column
    -- leaves for the want of it.
    for index, column in ipairs(out) do
        local floor = column.trim and column.width - view.wordSlack(column, widest) or nil
        if floor ~= nil and floor < (tonumber(column.minWidth) or column.width) then
            local trimmed = {}
            for key, value in pairs(column) do trimmed[key] = value end
            trimmed.minWidth = floor
            out[index], changed = trimmed, true
        end
    end
    if not changed then return columns end
    -- A fill that moved nothing hands the list the set it already holds.
    local memo = view.laid
    if rank ~= nil then
        memo = view.laidKept[rank] or setmetatable({}, { __mode = "k" })
        view.laidKept[rank] = memo
    end
    local held = memo[columns]
    if view.sameSet(out, held) then return held end
    memo[columns] = out
    return out
end

--- Whether two laid sets lay the same columns at the same widths, floors and gutters.
function view.sameSet(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
    for index = 1, #a do
        local x, y = a[index], b[index]
        if x.key ~= y.key or x.width ~= y.width or x.minWidth ~= y.minWidth
            or x.inset ~= y.inset then
            return false
        end
    end
    return true
end

-- The room a word column after another word column keeps before it, over the list's gap.
view.GUTTER = 8

--- Whether a column draws words from its left edge (a name, a sentence, a badge).
function view.wordColumn(column)
    if type(column) ~= "table" or column.justify == "RIGHT" then return false end
    return column.cell == "item" or column.cell == "text" or column.cell == "badge"
end

--- Whether the list keeps `payer` at least as long as `column`: a lower drop rank, or the
--- same rank and earlier, since the list drops the later of a tie first.
function view.outlasts(payer, column, payerAt, columnAt)
    local p, c = tonumber(payer.priority) or 1, tonumber(column.priority) or 1
    if p == 1 then return true end
    return p < c or (p == c and payerAt <= columnAt)
end

--- Whether the column at `index` stands a gutter off the one before it: words after words.
function view.takesGutter(out, index)
    local column = out[index]
    return view.wordColumn(out[index - 1]) and view.wordColumn(column) and column.cell ~= "item"
        and column.inset == nil and column.lead == nil and not column.flex
end

--- THE GUTTERS: a word column after a word column stands up to view.GUTTER off it, paid
--- by narrowing a word column the list keeps as long (itself first) by its blank, width
--- and floor alike, so no set sums wider at any width and no column drops for the room.
--- Answers whether a gutter was laid.
function view.layGutters(out, widest)
    local laid = false
    -- The gutter of the column the list keeps longest is paid first.
    local turns = {}
    for index = 2, #out do turns[#turns + 1] = index end
    table.sort(turns, function(a, b)
        local pa, pb = tonumber(out[a].priority) or 1, tonumber(out[b].priority) or 1
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    for _, index in ipairs(turns) do
        local column = out[index]
        if view.takesGutter(out, index) then
            local need, plan = view.GUTTER, {}
            local order = { index }
            for at = 1, #out do
                if at ~= index then order[#order + 1] = at end
            end
            for _, at in ipairs(order) do
                local payer = out[at]
                if need > 0 and payer.cell == "text" and not payer.flex
                    and tonumber(payer.width) ~= nil and view.outlasts(payer, column, at, index) then
                    local given = payer.width - (tonumber(payer.minWidth) or payer.width)
                    local spare = view.wordSlack(payer, widest) - given
                    if spare > 0 then
                        plan[at] = math.min(spare, need)
                        need = need - plan[at]
                    end
                end
            end
            local inset = view.GUTTER - need
            if inset >= 2 then
                for at, give in pairs(plan) do
                    local copy = {}
                    for k, value in pairs(out[at]) do copy[k] = value end
                    copy.width = copy.width - give
                    if tonumber(copy.minWidth) ~= nil then copy.minWidth = copy.minWidth - give end
                    out[at] = copy
                end
                local copy = {}
                for k, value in pairs(out[index]) do copy[k] = value end
                copy.inset = inset
                out[index] = copy
                laid = true
            end
        end
    end
    return laid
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

-- Bind one money cell: a figure, the muted mark where this paint prices things but not
-- this row (`false`), or nothing (nil). Latched by the widget; signed where it can say
-- so, so a losing recipe does not read like an unpriced one.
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

--- Whether the family's evidence verdict clears this client: `available` or
--- `harness_only` (the registry's two clearing words). Anything else, or no accessor,
--- reads as unverified, the fail-closed direction.
local function familyVerified(self)
    if not callable(self.ActionEvidence) then return false end
    local ok, verdict = pcall(self.ActionEvidence, self, QUEUE_FAMILY)
    if not ok then return false end
    return verdict == "available" or verdict == "harness_only"
end

--- Whether the open profession window shows another player's book (linked, guild or
--- order) under this character's profession name: every press over it stops at the craft
--- adapter's condition 5. A predicate that raises has not said so.
function view.foreignBook(self)
    if not callable(self.CraftForeignWindow) then return false end
    local ok, foreign = pcall(self.CraftForeignWindow, self)
    return ok and foreign == true
end

--- One row record for the queue. Identity, quantity and state, with NO money key
--- at all: tier (i) of the fence above is a property of this table's SHAPE, so a
--- queued row cannot render a figure it was never handed. `foreign` is
--- `view.foreignBook`, read once per paint.
local function rowRecord(self, task, carried, open, openChild, foreign)
    local action, reason = nil, nil
    if callable(self.WorkflowActionTask) then
        local ok, a, r = pcall(self.WorkflowActionTask, self, task.taskUid)
        if ok then action, reason = a, r end
    end
    -- A task the choke refused is still a recipe, a quantity and materials, read from the
    -- plan's validated block (`WorkflowTaskIdentity`: no money, nothing armed), so it
    -- stays `blocked` and names what it is.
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
        -- Whose task it is, where the plan names a character: another character's row
        -- says whose (`CRAFT_BLOCKED_WRONG_CHARACTER_NAMED`).
        assigned = type(task.assignedCharacter) == "string" and task.assignedCharacter
            or nil,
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
        -- The have/need walk. One entry per reagent, counted as the press counts it
        -- (`view.haveFor`), and the totals the Status and Have-mats cells both read — for the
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
                local have = view.haveFor(carried, entry.k)
                row.reagents[#row.reagents + 1] = {
                    itemKey = entry.k,
                    itemId = tonumber(entry.k:match("^i:(%d+)")),
                    need = want,
                    perCraft = perCraft,
                    have = have,
                    optional = entry.o == true,
                    locked = view.lockedFor(carried, entry.k),
                }
                if entry.o ~= true then
                    row.need = row.need + 1
                    -- Locked units are the player's own: held toward what is missing, never
                    -- toward what can be made now.
                    if have + row.reagents[#row.reagents].locked >= want then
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
    -- Waiting on this client rather than refused: no profession window (`house_closed`)
    -- or the session's craft latch, over a task that is this character's. Both gates
    -- answer before the scope gate, so the scope is asked here through the choke's predicate.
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
    if (row.status == "ready" or row.status == "short") and view.rowSlotted(self, row) then
        row.slotted = true
        row.status = "elsewhere"
    end
    -- An enchant, cast on gear the player picks after the call: every press would stop
    -- at the adapter's condition 7, so the row stands down as the player's own row for
    -- the same recipe does — made in the game's own window, out of the ready counts.
    if (row.status == "ready" or row.status == "short") and view.rowTargetBound(self, row) then
        row.produces = "target"
        row.status = "elsewhere"
    end
    -- Another player's book: a row it would let start is blocked on the press's own stop.
    -- The task is still this character's, so it waits and its materials still count.
    if foreign and (row.status == "ready" or row.status == "short") then
        row.status, row.why = "blocked", "foreign_book"
        row.blocked, row.waiting = true, true
    end
    view.lockHolds(row)
    row.key = row.taskUid
    return row
end

--- A row a press would start, or show short, while the lock holds one of its materials stops
--- on the press's own lock stop: it stays listed, says Locked, and counts toward nothing
--- ready. The locked units still count as held toward what the queue would buy.
function view.lockHolds(row)
    if row.status ~= "ready" and row.status ~= "short" then return end
    if view.rowLocked(row) then row.status, row.why = "blocked", "player_locked" end
end

--- The lock's count in the Destroy page's form: its mark and word, and the units.
function view.lockedCount(n)
    local words = label("ITEM_LOCK_REASON", "Locked")
    if callable(BBB.ItemLockMark) then words = BBB.ItemLockMark(words) end
    return BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, n)
end

--- What a row's hover says of the lock: each material and the units of it the lock keeps,
--- then, where the press stops on the lock, the way out.
function view.lockHover(self, row, write)
    if type(row) ~= "table" or type(row.reagents) ~= "table" then return end
    local stops = row.why == "player_locked"
    for _, reagent in ipairs(row.reagents) do
        local n = tonumber(reagent.locked) or 0
        if n > 0 then write:Pair(view.bomReagentName(self, reagent), view.lockedCount(n)) end
        if not stops and view.slotLocked(reagent) then stops = true end
    end
    if stops then
        write:Text(label("CRAFT_LOCKED_TIP", "Unlock it, or craft in the game's own window."))
    end
end

-- The queue's rows, in display order, plus the count this build could not read: a task
-- of another kind is skipped per row, a refused one still becomes a row. `carried` is the
-- paint's own walk, so the queue and the Gather tab read one bag; absent, this walks.
function BBB:CraftQueueRows(carried)
    if planSnapshot(self) == nil then return nil, 0 end
    if not callable(self.WorkflowTasks) then return nil, 0 end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil, 0 end

    if type(carried) ~= "table" then carried = self:CraftCarried() end
    local open, openChild = openProfession()
    local foreign = view.foreignBook(self)
    local rows, skipped = {}, 0
    for index = 1, #tasks do
        local task = tasks[index]
        if type(task) ~= "table" or type(task.taskUid) ~= "string" then
            skipped = skipped + 1
        elseif task.kind ~= QUEUE_KIND then
            skipped = skipped + 1
        else
            rows[#rows + 1] = rowRecord(self, task, carried, open, openChild, foreign)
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
    -- A queue whose whole problem is a shut window names the window: "open a profession
    -- window" is a fix, "not confirmed on this game version" is not.
    if openProfession() == nil then return "window-closed", nil, total end
    -- The blocked count before the evidence verdict: an unrecorded check gates no press,
    -- so it must not hide a task that cannot start from the banner and the badge.
    local blocked, shared = view.blockedReading(rows)
    if blocked > 0 then return "blocked", blocked, total, shared end
    if not familyVerified(self) then return "not-verified", nil, total end
    return "ready", nil, total
end

--- How many rows are blocked, and the one reason every blocked row shares (nil for
--- none or a mixed list): the banner then says it, so a list of "other character" rows
--- is not explained only by a count. Compared against the FIRST blocked row's word, a
--- missing one included: a row with no word followed by rows that share one is mixed.
function view.blockedReading(rows)
    local blocked, first, seen, mixed = 0, nil, false, false
    for i = 1, #rows do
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
    return blocked, (not mixed) and first or nil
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
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("craft", true))
            or label("CRAFT_STATE_ADAPTER_OFF", "Crafting is switched off in the addon.")
    elseif state == "window-closed" then
        -- Only "no profession open": the window may be on screen on its overview.
        if view.overviewShown() then
            return label("CRAFT_STATE_PICK_PROFESSION",
                "In the Professions window, click one of your professions to craft from"
                    .. " this list.")
        end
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
    elseif state == "ready" or state == "not-verified" then
        -- An evidence cell nobody has recorded gates nothing (the press stays armed), so
        -- it reads as ready; `/bbb craft` reports it.
        local open = openProfession()
        if open ~= nil then
            return BBB.FormatLabel("CRAFT_STATE_READY", "%s is open.", open)
        end
    end
    return nil
end

--- The queue's counts, on the title row's right end (the old footer's line and
--- key): crafts queued and crafts ready, never money.
function BBB:CraftFooterText(total, ready)
    return BBB.FormatLabel("CRAFT_FOOTER", "%d queued · %d ready",
        tonumber(total) or 0, tonumber(ready) or 0)
end

-- ── The selection store ─────────────────────────────────────────────────────
-- Session-local and keyed by the plan sequence, so a replaced plan sweeps it.
local selection = { sequence = nil, key = nil }

function BBB:CraftSelected(sequence)
    if sequence ~= nil and selection.sequence ~= sequence then return nil end
    return selection.key
end

function view.setSelected(self, key, sequence)
    selection.sequence = sequence
    selection.key = key
    return true
end

-- ── Receipts ────────────────────────────────────────────────────────────────
-- `task_shown` is this surface's obligation, deduped per (taskUid, revision) per plan.
-- The family-wide facts (`adapter_disabled`, `adapter_unsupported`) carry `family` so the
-- collector folds them to one row per generation; a per-task refusal omits it.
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
-- It owns the rows and memoizes every display string when they change, so `bind` only
-- reads and writes. Rows are addressed by ordinal (`UI.RowCache:Set` takes
-- `tonumber(index)`).
local function memoCell(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- The count columns sort by number, not by memoized string ("10" sorts before "9"); a
-- row with no count sorts last either way. "Have mats" sorts by the share held.
local COUNT_SORT = { counts = {
    make = function(row)
        if row.origin == "local" then return tonumber(row.remaining) end
        return tonumber(row.remaining) or tonumber(row.qty)
    end,
    makes = function(row) return tonumber(row.makes) end,
    mats = function(row)
        local need = tonumber(row.need) or 0
        if need <= 0 then return nil end
        return (tonumber(row.met) or 0) / need
    end,
    -- A To learn row's payback: its crafts, "never" and unknown last.
    payback = function(row) return type(row.payback) == "number" and row.payback or nil end,
    -- A Known row's margin (CraftOverview.lua), none last.
    margin = function(row)
        return type(BBB.CraftMargin) == "function" and BBB:CraftMargin(row) or nil
    end,
    -- The Recipes Status cell: how many the bags make, then the share of materials held.
    short = function(row)
        local need = tonumber(row.need) or 0
        if not row.readable or need <= 0 then return nil end
        return (tonumber(row.makes) or 0) + (tonumber(row.met) or 0) / need
    end,
} }

--- How many crafts the queue holds: its Queued cells summed.
function view.queuedCrafts(rows)
    local count = 0
    for index = 1, #(rows or {}) do
        count = count + (COUNT_SORT.counts.make(rows[index]) or 0)
    end
    return count
end

-- The two lookups every provider here answers, off the bind path: `OrdinalFor(key)`, the
-- ordinal a row's key holds in this fill (a key selection is mirrored into the list
-- through it), and `indexOfId(id)`, where an ordinal shows after sort and search, or nil
-- (`UI.List:ScrollToId` asks it).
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

local function makeProvider()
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
                elseif COLUMNS[c].cell == "item" then
                    view.bindItem(cell, self.rows[id].outputItemId, cache:Get(id, key))
                elseif COLUMNS[c].cell == "badge" then
                    -- The tone and the word's resolver built at the fill: a bind that
                    -- formats nothing. A resolver, because the word is the addon's own
                    -- (a locale string and a count), never text off disk.
                    cell:SetState(self.tones[id] or "muted", nil, nil, self.marks[id])
                    if cell.text then cell.text:SetResolver(self.words[id]) end
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
    end

    -- Money sorts by its copper, never by its rendered string.
    local function sortValue(i, key)
        if key == "profit" then
            local held = provider.money[i]
            return type(held) == "number" and held or nil
        end
        return COUNT_SORT.counts[key](provider.rows[i])
    end

    function provider:sort(key, dir)
        local special = key == "profit" or COUNT_SORT.counts[key] ~= nil
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            special and sortValue or nil)
    end

    function provider:setFilter(text)
        return self.cache:FilterIndex(self.index, #self.rows, "recipe", text)
    end

    --- Refill from a fresh row set. EVERY string a bind will read is built here,
    --- once per data change, which is the half of the zero-allocation contract a
    --- structural counter cannot see.
    function provider:Fill(rows, owner)
        self.rows = rows or {}
        -- A fresh table per data change (never per bind): a figure a smaller fill no
        -- longer has must not be bound from the last one.
        self.money = {}
        self.tones, self.words, self.marks = {}, {}, {}
        local cache = self.cache
        cache:InvalidateAll()
        local figures = false
        -- Each distinct Status word this fill writes, once: the column is sized from
        -- the widest (`view.badgeWidth`).
        local said = {}
        for i = 1, #self.rows do
            local row = self.rows[i]
            self.tones[i] = view.statusTone(owner, row)
            self.marks[i] = view.statusMark(row)
            local word = owner:CraftQueueStatusText(row)
            if self.nextKey ~= nil and row.key == self.nextKey then
                word = view.nextStatusText(owner, word)
            end
            self.words[i] = function() return word end
            if word ~= nil and not said[word] then
                said[word] = true
                said[#said + 1] = word
            end
            memoCell(cache, i, "recipe", view.safeName(owner:CraftRecipeName(row)))
            -- What is still QUEUED: a local row's count, the crafts a plan task still wants.
            memoCell(cache, i, "make", COUNT_SORT.counts.make(row))
            memoCell(cache, i, "mats", BBB.FormatLabel("CRAFT_QUEUE_MATS_ALL",
                "%d/%d for all", row.met or 0, row.need or 0))
            memoCell(cache, i, "origin", owner:CraftOriginText(row.origin))
            -- The row WORD, even for a refused row: the sentence naming why is the
            -- detail pane's, where it has the width to be read (see COLUMNS).
            memoCell(cache, i, "status", owner:CraftQueueStatusText(row))
            if row.origin == "local" and row.part == nil then
                self.money[i] = row.figures and (row.profit or false) or nil
                if row.figures then
                    local age, ageSaid = owner:CraftRowAgeText(row)
                    memoCell(cache, i, "age", age)
                    row.ageSaid = ageSaid
                    figures = true
                end
            else
                -- A part is made for the queue, never sold.
                self.money[i] = nil
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        local badge = view.badgeWidth(owner, said)
        self.laid = view.listColumns(owner, COLUMNS, figures, cache, #self.rows, badge)
        -- What `view.layRank` lays each narrower rank's set from, once it is asked.
        self.fill = { figures = figures, badge = badge, count = #self.rows }
        self.ranked = { [COLUMNS] = { all = self.laid } }
        self.columns = self.laid
        return true
    end

    -- A row's hover names the part it waits for, then what the lock keeps of its materials and
    -- the way out.
    function provider:hoverLines(id, _, write)
        local waits = view.waitsText ~= nil and view.waitsText(BBB, self.rows[id]) or nil
        if waits ~= nil then write:Text(waits) end
        view.ageHover(self.rows[id], write)
        view.lockHover(BBB, self.rows[id], write)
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

--- A row's hover for the age of its prices, where its Age cell says less of them.
function view.ageHover(row, write)
    local said = type(row) == "table" and row.ageSaid or nil
    if said ~= nil then write:Text(UI.OpenOnCapital(said)) end
end

-- ── The confirm pane ────────────────────────────────────────────────────────
-- The one place this file builds a money region (tier (ii)). Every row is cleared on
-- deselection: the frame walk reads hidden regions too.
-- One pitch for every line of a detail: a line and its gap are 20 units, the heading's
-- included; only the compact reagent table (a task's materials in columns) steps 18.
local PANE = {
    MONEY_ROWS = 5,
    REAGENT_ROWS = 6,
    PADDING = 8,
    GAP = 2,
    TITLE_HEIGHT = 18,
    MONEY_HEIGHT = 18,
    REAGENT_HEIGHT = 16,
    NAME_WIDTH = 190,
    -- How far a long material line may push the figure column (`PANE.layNames`).
    NAME_MAX = 290,
    COLUMN_GAP = 8,
    REAGENT_COLUMNS = 3,
    REAGENT_LINES = 3,
    MATERIAL_LINES = 8,
    -- The queued-quantity row a pane over one of the player's own rows carries.
    QUEUED_ROW_HEIGHT = 24,
    -- The heading's item art: the list rows' icon, a line of the heading's face.
    HEAD_ICON = 16,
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

-- One material line's words: its count held over the count needed, and where the bags
-- hold too few, how many short behind the warn glyph. Answers the text and whether short.
function PANE.reagentText(name, have, need)
    have, need = tonumber(have) or 0, tonumber(need) or 0
    if need <= have then
        return BBB.FormatLabel("CRAFT_REAGENT_LINE", "%s  %d / %d", name, have, need), false
    end
    local theme = UI.Theme
    local ok, warn = false, nil
    if type(theme) == "table" and callable(theme.state) then ok, warn = pcall(theme.state, "warn") end
    local glyph = ok and type(warn) == "table" and warn.glyphText or "!"
    return glyph .. " " .. BBB.FormatLabel("CRAFT_REAGENT_LINE_SHORT",
        "%s  %d / %d · short %d", name, have, need, need - have), true
end

-- A material line's name in the warn hue while it is short, else the text colour it was
-- built with; a reused line states its hue on every paint.
function PANE.shortTone(region, short)
    local theme = UI.Theme
    if type(region) ~= "table" or not callable(region.SetTextColor)
        or type(theme) ~= "table" then
        return
    end
    local r, g, b
    if short and callable(theme.state) then
        local ok, entry = pcall(theme.state, "warn")
        if ok and type(entry) == "table" then r, g, b = entry.r, entry.g, entry.b end
    elseif callable(theme.color) then
        local ok, cr, cg, cb = pcall(theme.color, "text.mid")
        if ok then r, g, b = cr, cg, cb end
    end
    if r ~= nil then pcall(region.SetTextColor, region, r, g, b) end
end

-- A detail pane's title is the selected row's name in the heading register; with nothing
-- selected it is the prompt, in text.mid, a hint rather than a heading.
function PANE.prompt(region, prompting)
    local theme = UI.Theme
    if type(region) ~= "table" or not callable(region.SetTextColor)
        or type(theme) ~= "table" or not callable(theme.color) then
        return
    end
    local ok, r, g, b = pcall(theme.color, prompting and "text.mid" or "text.head")
    if ok and r ~= nil then pcall(region.SetTextColor, region, r, g, b) end
end

-- The pane is one measured stack (title, money rows, reagents in columns, reason), each
-- part taking the height it needs, so the list above keeps the rest. Reagents run three
-- to a line where the widest fits a third of the pane, else two.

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

-- One figure line: a name, the figure in the measured money column, and its source and
-- age to the pane's edge. For the money lines and the material lines of both panes.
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
    row.valueWidth = valueWidth
    -- The stack hands a line its new width after the paint that laid it: its pane lays
    -- its columns again to that width.
    call(line, "HookScript", "OnSizeChanged", function(_, width)
        local laid = row.laid
        width = tonumber(width)
        if laid ~= nil and width ~= nil and width > 0 and laid.lineWidth ~= width then
            PANE.layNames(laid, laid.stepper, width)
        end
    end)
    return row
end

-- The name column one pane paint lays: as wide as the widest name beside a figure,
-- between NAME_WIDTH and NAME_MAX, so a short material's count is not cut; a line that
-- carries no figure (`row.spans`: a prerequisite, an unpriced material) runs to the
-- pane's edge. The value and source columns, and `stepper`, follow the name column.
function PANE.layNames(rows, stepper, lineWidth)
    lineWidth = tonumber(lineWidth)
        or (rows[1] ~= nil and tonumber(call(rows[1].line, "GetWidth"))) or 0
    rows.lineWidth, rows.stepper = lineWidth, stepper
    local width = PANE.NAME_WIDTH
    for _, row in ipairs(rows) do
        row.laid = rows
        local text = not row.spans and row.name and call(row.name, "GetText") or nil
        if type(text) == "string" and text ~= "" and callable(UI.TextWidth) then
            local need = math.ceil(UI.TextWidth(row.name, 0)) + 4
            if need > width then width = need end
        end
    end
    if width > PANE.NAME_MAX then width = PANE.NAME_MAX end
    -- The money column as wide as the widest figure it holds now, never over the worst
    -- case it reserves: the sources after it keep the rest. With no figure, the 120 it had.
    local valueWidth, most, editable = 0, 0, false
    for _, row in ipairs(rows) do
        local value = row.value
        if row.type and call(row.type, "IsShown") then editable = true end
        if not row.spans and value ~= nil and callable(UI.TextWidth) then
            local need = math.ceil(UI.TextWidth(value, 0)) + PANE.COLUMN_GAP
            if need > most then most = need end
        end
    end
    if most <= PANE.COLUMN_GAP then most = 120 end
    if editable then most = math.max(most, view.hitFloor()) end
    width = PANE.keepSources(rows, width, most, lineWidth)
    for _, row in ipairs(rows) do
        local line = row.line
        valueWidth = math.min(most, tonumber(row.valueWidth) or paneValueWidth())
        call(row.name, "ClearAllPoints")
        call(row.name, "SetPoint", "LEFT", line, "LEFT", 0, 0)
        if row.spans then
            call(row.name, "SetPoint", "RIGHT", line, "RIGHT", 0, 0)
        else
            call(row.name, "SetWidth", width)
        end
        call(row.value, "ClearAllPoints")
        call(row.value, "SetPoint", "LEFT", line, "LEFT", width + PANE.COLUMN_GAP, 0)
        call(row.value, "SetWidth", valueWidth)
        local left = width + 2 * PANE.COLUMN_GAP + valueWidth
        left = left + view.layFlip(row, left)
        call(row.source, "ClearAllPoints")
        call(row.source, "SetPoint", "LEFT", line, "LEFT", left, 0)
        call(row.source, "SetPoint", "RIGHT", line, "RIGHT", 0, 0)
        PANE.fitSource(row, lineWidth, left)
    end
    local holder = stepper ~= nil and call(stepper, "GetParent") or nil
    if holder ~= nil then
        call(stepper, "ClearAllPoints")
        call(stepper, "SetPoint", "RIGHT", holder, "LEFT",
            width + PANE.COLUMN_GAP + (valueWidth > 0 and valueWidth or paneValueWidth()), 0)
    end
    return width
end

-- The name column gives back what the shortest words of any source lack, down to its
-- floor: a figure's age is never cut to keep a long name whole.
function PANE.keepSources(rows, width, most, lineWidth)
    if lineWidth <= 0 or not callable(UI.TextWidth) then return width end
    local need = 0
    for _, row in ipairs(rows) do
        local forms = row.sourceForms
        if type(forms) == "table" and #forms > 0 and row.source ~= nil then
            row.source:SetUntrusted(forms[#forms])
            local drawn = math.ceil(UI.TextWidth(row.source, 0)) + view.flipWidth(row)
            if drawn > need then need = drawn end
        end
    end
    if need <= 0 then return width end
    local cap = math.floor(lineWidth - 2 * PANE.COLUMN_GAP - most - need)
    if cap < width then width = math.max(PANE.NAME_WIDTH, cap) end
    return width
end

-- A source its line cannot hold whole steps down its shorter words (`row.sourceForms`,
-- the whole sentence first) to the first that fits; the last stands whatever.
function PANE.fitSource(row, lineWidth, left)
    local forms = row.sourceForms
    if type(forms) ~= "table" or row.source == nil or not callable(UI.TextWidth) then return end
    if type(lineWidth) ~= "number" or lineWidth <= 0 then return end
    local room = lineWidth - left
    for index = 1, #forms do
        row.source:SetUntrusted(forms[index])
        if UI.TextWidth(row.source, 0) <= room then return end
    end
end

-- A cleared line keeps no hue either: the Queue pane's lines serve the player's own
-- row, whose verdict is drawn in its state's hue, and the task list's row, whose
-- figures state none, so a hue left standing would colour the next row's figure.
local function clearFigureLine(row)
    PANE.hoverItem(row.hover, nil)
    PANE.hoverItem(row.sourceHover, nil)
    if row.name then row.name:SetUntrusted(nil) end
    if row.value then
        row.value:SetUntrusted(nil)
        PANE.tone(row.value, nil)
    end
    if row.source then row.source:SetUntrusted(nil) end
    row.sourceForms = nil
    setShown(row.line, false)
end

-- How many material lines a pane with `figureLines` money lines may show: half the tab's
-- height less the rest, at most `built`, never none, so a long recipe at the 720x440
-- minimum still leaves its list a row. `rowsOver`: what the pane stands between its title
-- and its figures (the queue pane's queued row), none by default.
local function materialLineCap(pane, figureLines, built, lineHeight, rowsOver)
    local height = pane and callable(pane.Height) and pane:Height() or nil
    if type(height) ~= "number" or height <= 0 then return built end
    local fixed = PANE.TITLE_HEIGHT + 2 * PANE.PADDING + PANE.GAP + (tonumber(rowsOver) or 0)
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
    local hovers, items = panel.reagentHovers or {}, panel._reagentItems or {}
    for i = 1, #panel.reagents do
        local reagent = panel.reagents[i]
        local lineIndex = math.ceil(i / columns)
        if i <= (tonumber(count) or 0) and lineIndex <= used then
            local x = ((i - 1) % columns) * (columnWidth + PANE.COLUMN_GAP)
            call(reagent, "ClearAllPoints")
            call(reagent, "SetPoint", "LEFT", lines[lineIndex], "LEFT", x, 0)
            call(reagent, "SetWidth", columnWidth)
            setShown(reagent, true)
            PANE.hoverItem(hovers[i], items[i])
        else
            setShown(reagent, false)
            PANE.hoverItem(hovers[i], nil)
        end
    end
end

-- An item's tooltip over a region that names one item (a material line's words, a
-- figure's "no price for" source): sized to the region, away until a paint names the item.
function PANE.lineHover(parent, region)
    if region == nil or not callable(UI.ItemHover) then return nil end
    local hover = UI.ItemHover(parent, {})
    if hover ~= nil then call(hover, "SetAllPoints", region) end
    return hover
end

-- The item a hover answers for (an id, nil for none), where the surface built one.
function PANE.hoverItem(hover, item)
    if hover ~= nil then hover:SetItem(item) end
end

-- A detail's heading row: the selected row's item art at the heading's height, and the
-- name (`panel.title`, pinned to the row's right edge so a long one truncates) beside it.
-- The whole row answers a hover with the item's tooltip; the art is the hover's child, so
-- the two never stand as siblings over one spot.
function PANE.buildHead(panel, host, stack)
    local head = UI.Frame(host, { height = PANE.TITLE_HEIGHT })
    if head == nil then
        panel.title = UI.Label(host, { font = "head", color = "text.head" })
        stack:Add(panel.title, { height = PANE.TITLE_HEIGHT })
        return
    end
    panel.head = head
    panel.headHover = callable(UI.ItemHover) and UI.ItemHover(head, { point = {
        { "TOPLEFT", head, "TOPLEFT", 0, 0 }, { "BOTTOMRIGHT", head, "BOTTOMRIGHT", 0, 0 } } })
        or nil
    local size = PANE.HEAD_ICON
    panel.icon = callable(UI.ItemCell) and UI.ItemCell(panel.headHover or head, { size = size,
        width = size, showName = false, mouse = false,
        point = { "LEFT", head, "LEFT", 0, 0 } }) or nil
    setShown(panel.icon, false)
    panel.title = UI.Label(head, { font = "head", color = "text.head",
        point = { { "LEFT", head, "LEFT", 0, 0 }, { "RIGHT", head, "RIGHT", 0, 0 } } })
    stack:Add(head, { height = PANE.TITLE_HEIGHT })
end

--- The heading's item art for `itemId` (nil for none): the name starts past it where it
--- shows, at the heading's edge where the row names no item or the client draws none.
function PANE.headItem(panel, itemId)
    local icon, title, head = panel and panel.icon, panel and panel.title, panel and panel.head
    if title == nil or head == nil then return end
    PANE.hoverItem(panel.headHover, itemId)
    local shown = false
    if icon ~= nil then
        if itemId ~= nil then icon:BindItem(itemId) else icon:SetItem(nil) end
        shown = itemId ~= nil and icon:ShowsIcon() == true
        setShown(icon, shown)
    end
    PANE.anchorTitle(panel, shown and (PANE.HEAD_ICON + view.space("sm", 4)) or 0)
end

-- The heading's name from `inset` to the heading's right edge, or to the press standing
-- there (`panel.headEdge`, the Recipes detail's Hide), so a long name truncates before it.
function PANE.anchorTitle(panel, inset)
    local title, head, edge = panel.title, panel.head, panel.headEdge
    if title == nil or head == nil then return end
    if panel.titleInset == inset and panel.titleEdge == edge then return end
    panel.titleInset, panel.titleEdge = inset, edge
    call(title, "ClearAllPoints")
    call(title, "SetPoint", "LEFT", head, "LEFT", inset, 0)
    if edge ~= nil then
        call(title, "SetPoint", "RIGHT", edge, "LEFT", -view.space("sm", 4), 0)
    else
        call(title, "SetPoint", "RIGHT", head, "RIGHT", 0, 0)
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

    PANE.buildHead(panel, host, stack)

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
        row.valueWidth = valueWidth
        row.sourceHover = PANE.lineHover(line, row.source)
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
    panel.reagentHovers, panel._reagentItems = {}, {}
    for i = 1, PANE.REAGENT_ROWS do
        -- Parented to the stack's host rather than to a line: which line a reagent
        -- sits on follows the pane's width, and a FontString keeps its parent.
        local reagent = UI.Label(host, { font = "body", color = "text.mid", width = 160 })
        panel.reagents[i] = reagent
        panel["reagent" .. i] = reagent
        panel.reagentHovers[i] = PANE.lineHover(host, reagent)
    end

    -- The material lines over one of the player's own rows: one material a line with its
    -- price for one, source and age, and where else the account holds a short one. A plan
    -- task's pane keeps the columns: a market price beside its leaves would mix the two.
    panel.materials, panel._materialNames = {}, {}
    for index = 1, PANE.MATERIAL_LINES do
        local row = figureLine(host, PANE.MONEY_HEIGHT, PANE.NAME_WIDTH)
        panel._materialNames[index] = row.name
        row.hover = PANE.lineHover(row.line, row.name)
        panel.materials[index] = row
        panel["material" .. index] = row.name
        panel["materialLine" .. index] = row.line
        panel["materialValue" .. index] = row.value
        panel["materialSource" .. index] = row.source
        stack:Add(row.line, { height = PANE.MONEY_HEIGHT })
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
    -- One less or one more of the row's queued crafts, never under one (removal is the
    -- bar's Remove); the stepper's right edge aligns with the figure column above.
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
            PANE.MATERIAL_LINES, PANE.MONEY_HEIGHT, PANE.QUEUED_ROW_HEIGHT + PANE.GAP)
        view.standLines(self, self._materialNames, self.materials, cap)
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
    PANE.headItem(panel, nil)
    for i = 1, #panel.rows do clearFigureLine(panel.rows[i]) end
    for i = 1, #panel.reagents do
        if panel.reagents[i] then panel.reagents[i]:SetUntrusted(nil) end
        if panel._reagentItems then panel._reagentItems[i] = nil end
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
    -- Disarmed, not merely hidden: a hidden button keeping its task hold would refuse the
    -- next selection of the same row. `disarmLane` leaves a press in flight alone.
    if disarm ~= false then disarmLane(BBB, "queue") end
    setShown(panel, false)
end

--- Paint the confirm pane for the selected row, reading its own action block through the
--- choke (a fresh per-call copy). A non-`ok` return renders the reason and zero figures.
--- Answers whether the row has an action, which is whether the bar comes up.
local function paintPane(self, row)
    local panel = view.pane
    if panel == nil then return false end
    clearPaneRegions(panel)
    if row == nil then return false end
    if not callable(self.WorkflowActionTask) then return false end
    local ok, action, reason = pcall(self.WorkflowActionTask, self, row.taskUid)
    setShown(panel, true)
    if panel.title then panel.title:SetUntrusted(self:CraftRecipeName(row)) end
    PANE.headItem(panel, row.outputItemId)
    if not ok or type(action) ~= "table" then
        -- The reason word, and nothing else. No figure is written at all, so the
        -- pane cannot be carrying one from the last selection either.
        if panel.because then
            local because = nil
            if (reason == "wrong_character" or row.why == "wrong_character")
                and type(row.assigned) == "string" and row.assigned ~= "" then
                because = BBB.FormatLabel("CRAFT_BLOCKED_WRONG_CHARACTER_NAMED",
                    "that task belongs to %s.", row.assigned)
            end
            panel.because:SetUntrusted(because or self:CraftBlockedText(reason)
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
                name = view.cutLabel(self, action)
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
                -- The verdict in its state's hue, as the player's own rows draw theirs.
                PANE.tone(target.value, field.signed and (negative and "danger" or "ok") or nil)
            end
            -- A cut or a profit worked out from the figures above it names no source of
            -- its own.
            if target.source then
                target.source:SetUntrusted(view.workedOut(action, field.key) and "" or source)
            end
            setShown(target.line, true)
        end
    end

    local reagents = row.reagents or {}
    local count = 0
    for i = 1, PANE.REAGENT_ROWS do
        local line = panel.reagents[i]
        local entry = reagents[i]
        if line and entry then
            local text, isShort = PANE.reagentText(self:CraftReagentName(entry),
                entry.have + (tonumber(entry.locked) or 0), entry.need)
            line:SetUntrusted(text)
            PANE.shortTone(line, isShort)
            panel._reagentItems[i] = entry.itemId
            count = i
        end
    end
    panel._reagentCount = count
    layoutReagents(panel, count)
    PANE.layNames(panel.rows, nil)
    if panel.because then
        if row.coverageIncomplete then
            panel.because:SetUntrusted(label("CRAFT_COVERAGE_INCOMPLETE",
                "Some of these materials may be stored where the addon cannot count them."))
        elseif row.shares then
            panel.because:SetUntrusted(view.sharesText())
        -- Made elsewhere or waiting on a window: the bar and the Status cell say so, and
        -- the pane does not repeat it.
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
    return label("CRAFT_ITEM_PENDING", "loading…")
end

-- ── The Gather tab ──────────────────────────────────────────────────────────
-- One row per `gather` task: the item, what the plan wants, what this character carries,
-- where to get it, which recipes want it. No money in any state by shape: no money key
-- or cell, and `sources[].est` (the action's one money leaf) is never read.
-- This file registers the `gather` checklist adapter (`mode = "checklist"`, no `commit`):
-- the choke's gate 3 answers `not_loaded` for an unregistered family. A tick is a session
-- checklist mark, not an action, so it is a plain button. A climbing count emits
-- `action_result_observed{progress={qty}}` once per observed count; `confirmed` on close.

-- Declared out here, defined in the block below: the three the paint reaches.
local recordGatherProgress, makeGatherProvider, paintGatherTick

do
    local GATHER_KIND = "gather"
    local GATHER_FAMILY = "gather"

    -- `workflow_receipts` bounds `progress.qty` at int4; the clamp costs a nonsense
    -- answer one clamped receipt instead of a refused one.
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

    -- Headed from the shared vocabulary; no money column or cell. A table: the item
    -- flexes, the words next, the counter and Status last, right-aligned. Narrowing drops
    -- the note first and the source second.
    local GATHER_COLUMNS = {
        { key = "item", titleId = "ITEM", flex = true, min = 150, cell = "item",
            sortable = true },
        { key = "via", titleKey = "CRAFT_COL_SOURCE", titleFallback = "Source", width = 120,
            cell = "text", priority = 2 },
        { key = "note", titleId = "BECAUSE", width = 160, cell = "text", priority = 3 },
        { key = "progress", titleId = "PROGRESS", width = 84, cell = "text",
            justify = "RIGHT" },
        -- A badge, as the queue's Status is; 120 is its floor, and a wider word widens it
        -- as it does that column.
        { key = "status", titleId = "STATUS", width = 120, cell = "badge", lead = true },
    }
    BBB.CRAFT_GATHER_COLUMNS = GATHER_COLUMNS

    -- The tick button's two captions and its idle sentence, as resolver calls (what the
    -- locale scanner reads) beside the (key, fallback) pairs the widget takes.
    local GATHER_CAPTION = {
        MARK = function() return label("CRAFT_GATHER_MARK_DONE", "Mark as done") end,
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

    --- Whether this client publishes a bag read at all: without one a gather row cannot be
    --- counted, and counting zero would tell the player they own nothing.
    local function gatherReadable()
        return BBB.Containers.readApi() ~= nil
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
        -- Unreachable: `BBB:ArmAction` refuses a non-`full` family first. False, so an
        -- edit that made it reachable fails loudly.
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
    -- Session-local and keyed by the plan sequence, so a replaced plan sweeps them.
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

    function view.setGatherTicked(self, key, on)
        if type(key) ~= "string" then return false end
        gatherTicks.marks[key] = on and true or nil
        return true
    end

    function view.gatherSelected(self, sequence)
        if sequence ~= nil and gatherSelection.sequence ~= sequence then return nil end
        return gatherSelection.key
    end

    function view.setGatherSelected(self, key, sequence)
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
            -- What the player holds, locked stacks included: a gather task is about holding it.
            row.have = carriedFor(carried, action.itemKey) + view.lockedFor(carried, action.itemKey)
            if type(action.note) == "string" and action.note ~= "" then
                row.note = action.note
            end
            -- `via` and nothing else. The sibling field on a source entry is the
            -- wire's money estimate, and this walk is written so that no expression
            -- here can reach it.
            local sources = type(action.sources) == "table" and action.sources or {}
            local words = {}
            -- The `via` vocabulary is consumed (one sentence here and in `/bbb tasks`),
            -- through a feature-detected accessor; without it, the "no source" line.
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
                "%d of %d gather tasks are blocked. Select one to see why.",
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

    --- The word a row's Status cell renders. `short` takes how many are still wanted; a
    --- blocked row says only the word, and the sentence goes under the list for the
    --- selected row (`paintGatherTick`).
    function view.gatherStatusText(self, row)
        if type(row) ~= "table" then return nil end
        if row.status == "blocked" then
            return view.blockedWord(self, row)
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
    function view.gatherCounterText(self, have, need)
        return ("%d / %d"):format(tonumber(have) or 0, tonumber(need) or 0)
    end

    --- The Item cell's string, walking the queue's ladder minus its first rung: a
    --- gathered material is an ITEM, so the client's item cache is the only source
    --- there ever was. A row the choke refused has no item to name at all, and says
    --- so rather than borrowing the server's title.
    function view.gatherItemName(self, row)
        if type(row) ~= "table" then return nil end
        if row.itemId == nil then
            return label("CRAFT_GATHER_ITEM_UNKNOWN", "unreadable row")
        end
        local resolved = resultItemName(self, row.itemId)
        if resolved then return resolved end
        return label("CRAFT_ITEM_PENDING", "loading…")
    end

    --- Where the server says to get it, as the shared enum vocabulary's own words.
    function view.gatherViaText(self, row)
        if type(row) ~= "table" or row.via == nil then
            return label("CRAFT_GATHER_VIA_NONE", "no source given")
        end
        return row.via
    end

    -- ── The progress evidence ───────────────────────────────────────────────────
    -- Keyed by (taskUid, revision) inside the plan sequence: a scroll mints nothing and a
    -- new plan reopens the evidence.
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
                -- The NaN test, here because NaN compares unequal to itself: the change
                -- test below would fire on every paint.
                if qty ~= qty then qty = 0 end
                if qty < 0 then qty = 0 end
                if qty > MAX_GATHER_PROGRESS_QTY then qty = MAX_GATHER_PROGRESS_QTY end
                -- `confirmed` with the count whether or not it meets the need: the server
                -- keeps the largest count it is told. `unknown` is the wire's interruption
                -- word, never an unmet checklist row's. A row first seen at zero and not
                -- ticked has nothing to report.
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
    -- The queue provider's contract: it owns the rows and memoizes every display string.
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
                    cell:SetState(self.tones[id] or "muted", nil, nil, self.marks[id])
                    if cell.text then cell.text:SetResolver(self.words[id]) end
                elseif cell ~= nil and GATHER_COLUMNS[c].cell == "item" then
                    view.bindItem(cell, self.rows[id].itemId, cache:Get(id, key))
                elseif cell ~= nil then
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end

        function provider:sort(key, dir)
            return self.cache:SortIndex(self.index, key, dir ~= "desc")
        end

        function provider:setFilter(text)
            return self.cache:FilterIndex(self.index, #self.rows, "item", text)
        end

        function provider:Fill(rows, owner)
            self.rows = rows or {}
            self.tones, self.words, self.marks = {}, {}, {}
            local cache = self.cache
            cache:InvalidateAll()
            -- The distinct Status words, for the column's width (as the queue's).
            local said = {}
            for i = 1, #self.rows do
                local row = self.rows[i]
                self.tones[i] = view.statusTone(owner, row)
                self.marks[i] = view.statusMark(row)
                local word = view.gatherStatusText(owner, row)
                self.words[i] = function() return word end
                if word ~= nil and not said[word] then
                    said[word] = true
                    said[#said + 1] = word
                end
                memoCell(cache, i, "item", view.safeName(view.gatherItemName(owner, row)))
                memoCell(cache, i, "progress", view.gatherCounterText(owner, row.have, row.need))
                memoCell(cache, i, "via", view.gatherViaText(owner, row))
                memoCell(cache, i, "note", row.note)
                memoCell(cache, i, "status", view.gatherStatusText(owner, row))
                self.index[i] = i
            end
            for i = #self.rows + 1, #self.index do self.index[i] = nil end
            -- No figure column and no fitted age here: only the badge's width moves.
            self.columns = view.listColumns(owner, GATHER_COLUMNS, true, cache, #self.rows,
                view.badgeWidth(owner, said))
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
        -- The sentence beside the control: why it is greyed with nothing selected, or the
        -- refused row's own reason (the Status cell carries only the word).
        local because = nil
        if row == nil then
            button:SetKey("CRAFT_GATHER_MARK_DONE", "Mark as done")
            button:SetReason("CRAFT_GATHER_NO_SELECTION", "Select a row to tick it off.")
            because = self:CraftGatherCaption("NONE")
        else
            button:SetReason(nil)
            if self:CraftGatherTicked(row.key) then
                button:SetKey("CRAFT_GATHER_MARK_UNDONE", "Clear tick")
            else
                button:SetKey("CRAFT_GATHER_MARK_DONE", "Mark as done")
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
        view.setGatherSelected(self, key, self:CraftPlanSequence())
        if not view.fromList then view.reveal.gather = true end
        self:RefreshCraftingSection()
        return true
    end

    --- Tick the selected gather row off, or clear its tick: a session flag and a repaint,
    --- no client call. The receipt evidence follows from the repaint.
    function BBB:ToggleCraftGatherRow()
        local sequence = self:CraftPlanSequence()
        if sequence == nil then return false end
        local key = view.gatherSelected(self, sequence)
        if key == nil then return false end
        view.setGatherTicked(self, key, not self:CraftGatherTicked(key))
        self:RefreshCraftingSection()
        return true
    end

end

-- ── The Recipes tab: what this character knows, and what it costs ───────────
-- Every recipe this character knows (CraftQueue.lua's `craftKnown`) plus the window open
-- now, each with its bill of materials, how many the bags make, and one craft's cost and
-- profit. It works with no plan, helper or consent. Figures come only through
-- `BBB:CraftRowMath`, one memo per paint; readiness counts the carried pool only (spec 05
-- §6.5 step 10), with the bank and alts as `withdraw` / `retrieve` rows. "Shop this"
-- writes the player's own list and nothing else. The store is read only while this tab is
-- on screen: unlike the queue and Gather, it owes no receipt evidence.

-- Two states, and neither is a blank well.
local BOM_STATES = { "no-recipes", "listing" }
BBB.CRAFT_BOM_STATES = BOM_STATES

-- A table: the recipe flexes. Narrowing keeps the profit and the price age that dates it
-- (same priority, never one without the other), then the Status cell, then the profession, how the
-- product sells, the cost and the made count the Status cell already says ("Ready · 2"); the materials
-- held are the Status cell's too ("Short 3 × Mycobloom"). On Retail and WoW Forever a word column comes
-- down to its widest word before any column goes (`trim`), and a column that stands only in the room
-- they gave up from their full widths (`full`, else the width) is the first to go again, for a recipe's
-- name and for the crosses (`view.bomExtras`). Where the Status sentence cannot stand beside
-- the name and the figures, it gives way to the counters (`view.bomFit`). The profession column stands
-- only while the list holds several professions (`view.bomColumnsFor`): over one it would repeat one
-- word on every row. Every column sorts by what it shows (copper, `COUNT_SORT`). The profession column
-- groups, filters (`chooser`) and searches.
local BOM_COLUMNS = {
    { key = "recipe", titleId = "RECIPE", flex = true, min = 150, cell = "item",
        sortable = true },
    { key = "profession", titleKey = "CRAFT_COL_PROFESSION", titleFallback = "Profession",
        width = 104, cell = "text", priority = 8, trim = BBB.FIRST_OPEN == true },
    { key = "short", titleId = "STATUS", width = 150, cell = "text", priority = 3,
        trim = BBB.FIRST_OPEN == true },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age",
        width = view.ageWidth(132), fitSample = view.AGE_SAMPLE, cell = "text", priority = 2,
        color = "text.mid", required = true, trim = BBB.FIRST_OPEN == true, full = 132 },
    { key = "profit", titleKey = "CRAFT_COL_PROFIT", titleFallback = "Profit each",
        cell = "money", priority = 2, required = true },
    { key = "cost", titleKey = "CRAFT_COL_COST", titleFallback = "Cost each",
        cell = "money", priority = 6 },
    { key = "makes", titleId = "MAKE", width = 56, cell = "num", justify = "RIGHT",
        priority = 7 },
    -- The To learn view's own two: what learning costs, and the crafts that pay it back,
    -- which gives way first (the row's hover says it then).
    { key = "learn", titleKey = "CRAFT_COL_LEARN", titleFallback = "Learn cost",
        cell = "money", priority = 3 },
    { key = "payback", titleKey = "CRAFT_COL_PAYBACK", titleFallback = "Pays back",
        width = 64, cell = "text", justify = "RIGHT", priority = 4, figure = true,
        sample = function() return view.paybackSample or "" end },
    -- How the product sells (`view.sellsCell`): its delivered sold per day estimate
    -- (Tooltip.lua SoldPerDayCell), else how many are listed. Display only, as wide as its caption
    -- and widest cell, and no sort; the cost each and the made count, which the pane and the Status
    -- cell say too, give way before it. Where no row has an estimate it is the Market's Auctions, which on
    -- Known stands beside the other columns or not at all (`view.COUNT_COLUMN`).
    { key = "sold", titleId = "SOLD", width = 44, cell = "text", justify = "RIGHT",
        priority = 5, sortable = false, figure = true,
        sample = function() return view.soldSample or "" end },
    -- The Known list's profit each over cost each (CraftOverview.lua): it gives way before
    -- every other column, and stands only where it costs none a word (`view.bomMarginFit`).
    { key = "margin", titleKey = "CRAFT_COL_MARGIN", titleFallback = "Margin", width = 52,
        cell = "text", justify = "RIGHT", priority = 9, figure = true,
        sample = function() return view.marginSample or "" end,
        hint = function()
            return label("CRAFT_COL_MARGIN_HINT", "Profit each as a share of cost each.")
        end },
}
BBB.CRAFT_BOM_COLUMNS = BOM_COLUMNS
BOM_COLUMNS.figureKeys = { age = true, profit = true, cost = true, learn = true, payback = true,
    margin = true }
-- Sized to what they hold: the age and the shortfall sentence, which outlasts the
-- counters, so the counters give way to it before it cuts. The payback is measured from its
-- widest cell (`sample`) and gives way whole.
BOM_COLUMNS.fitKeys = { age = true, short = true }
-- Each view's columns in their order: Known, and To learn, which has nothing to make.
BOM_COLUMNS.known = { "recipe", "profession", "short", "age", "profit", "cost", "margin", "makes",
    "sold" }
BOM_COLUMNS.toLearn = { "recipe", "profession", "age", "profit", "learn", "payback", "cost",
    "sold" }
-- The To learn view's every-recipe view: its Status cell says where each recipe stands.
BOM_COLUMNS.learnAll = { "recipe", "profession", "short", "age", "profit", "learn", "payback",
    "cost", "sold" }
-- What no caption press may order the rows by.
BOM_COLUMNS.unsorted = { sold = true }
-- On Retail and WoW Forever, the columns a first press orders most first (UI.List's
-- `firstSort`): the profit, how many the bags make, the Status cell that counts them and the
-- margin. Every other column opens ascending.
BOM_COLUMNS.firstSort = { profit = "desc", makes = "desc", short = "desc", margin = "desc" }
-- The Known list's column of crosses (Retail and WoW Forever): each row's own Hide, a press laid
-- over its cell (`view.bindHideCross`). Last, with no caption, nothing to sort by, and in no
-- declared set: it is added only where it costs no name or Status sentence a word, nor another column its
-- place (`view.bomCrossFit`), but for the made count and the cost each where those are extras
-- (`view.bomExtras`): the Status cell says the one, the pane and the row's hover the other.
view.HIDE_COLUMN = { key = "hide", cell = "num", width = 20, sortable = false, required = true }
view.CROSS_YIELDS, view.NO_YIELD = { "makes", "cost" }, {}
-- What goes again, in turn, for a recipe name the list cuts, where it is an extra.
view.NAME_YIELDS = { "makes", "cost", "sold", "profession" }
-- `column`, how the product sells, for a list where no row has an estimate: how many of each product are
-- listed, under the Market's Auctions.
function view.countColumn(column, priority)
    local out = {}
    for name, value in pairs(column) do out[name] = value end
    out.titleId, out.titleKey, out.titleFallback = nil, "MARKET_COL_AUCTIONS", "Auctions"
    out.priority = priority or column.priority
    return out
end
-- The Known list's. In no declared set: it is added last, only where it costs no other column its place, nor
-- a name or a Status sentence a word (`view.bomCountFit`).
for _, column in ipairs(BOM_COLUMNS) do
    if column.key == "sold" then view.COUNT_COLUMN = view.countColumn(column, 10) end
end
-- The set a list of one profession (`several` false) or of several lays; without the
-- Status sentence (`withoutStatus`), which `view.bomFit` hands a list too narrow for it;
-- with the Sold per day column only where some row has an estimate (`sold`, or "listed" for the To learn
-- view's count of auctions); and the To learn view's (`learn` true, or "all" for its every-recipe view with
-- each row's word), with its Learn cost and Pays back only where some row's learn cost is known (`costed`);
-- and the Known list's with its crosses last (`crossed`), which `view.bomPlace` tries, and with
-- its Margin column only where some row has a margin (`margin`).
-- One table per combination, so a repaint hands the list the set it already holds.
view.bomColumnsFor = (function()
    local byKey, held = {}, {}
    for _, column in ipairs(BOM_COLUMNS) do byKey[column.key] = column end
    -- A column at another drop rank; `whole`: its words are paid for by no name.
    local function at(key, priority, whole)
        local out = {}
        for name, value in pairs(byKey[key]) do out[name] = value end
        out.priority, out.whole = priority, whole
        return out
    end
    -- On Retail and WoW Forever the cost each outlasts the profession where the Status has given way.
    local known, bare = { profession = at("profession", 4) }, {}
    -- On To learn the cost each, how the product sells and the profession give way before what
    -- learning costs and its payback, the view's own figures.
    local toLearn = { profession = at("profession", 5), sold = at("sold", 6), cost = at("cost", 7) }
    -- The every-recipe view is for where each recipe stands: its Status leaves at no width, then come the
    -- profit, what learning costs, the age, the payback and the profession.
    local everyRecipe = { short = at("short", 1, true), age = at("age", 4, true), payback = at("payback", 5),
        profession = at("profession", 6), sold = at("sold", 7), cost = at("cost", 8) }
    local function leaves(key, flags)
        if key == "profession" then return not flags[1] end
        if key == "short" then return flags[2] end
        if key == "sold" then return not flags[3] end
        if key == "learn" or key == "payback" then return not flags[5] end
        if key == "margin" then return not flags[8] end
        return false
    end
    return function(manyLines, withoutStatus, sold, learn, costed, crossed, margin)
        local all = learn == "all"
        local flags = { manyLines == true, withoutStatus == true, sold == true or sold == "listed",
            learn == true or all, (learn == true or all) and costed == true, all,
            crossed == true and not (learn == true or all), margin == true }
        local id = table.concat({ tostring(flags[1]), tostring(flags[2]), tostring(flags[3]),
            tostring(flags[4]), tostring(flags[5]), tostring(flags[6]), tostring(flags[7]),
            tostring(flags[8]), tostring(sold == "listed") }, "|")
        local set = held[id]
        if set ~= nil then return set end
        set = { figureKeys = BOM_COLUMNS.figureKeys, fitKeys = BOM_COLUMNS.fitKeys }
        local order = all and BOM_COLUMNS.learnAll or (flags[4] and BOM_COLUMNS.toLearn)
            or BOM_COLUMNS.known
        local own = all and everyRecipe or flags[4] and toLearn
            or flags[2] and BBB.FIRST_OPEN == true and bare or known
        for _, key in ipairs(order) do
            if not leaves(key, flags) then
                local column = own[key] or byKey[key]
                set[#set + 1] = key == "sold" and sold == "listed" and view.countColumn(column) or column
            end
        end
        if flags[7] then set[#set + 1] = view.HIDE_COLUMN end
        held[id] = set
        return set
    end
end)()

--- The Recipes set the list lays at `width`: the whole set where the Status sentence
--- stands uncut beside every column that outlasts it (the name, the figures and the age
--- that dates them), else the set without it, laid again without it, so the cost and
--- the made count it would push out keep their place; the every-recipe view keeps its Status, and
--- where not even the profit stands beside it gives every figure. Each judged as the list fits, rank
--- by rank (`view.ladder`), and on the Known list the sentence never stands for a column that stood
--- without the room its word columns gave up (`view.statusCosts`). The whole laid set where no width is
--- known yet. With `crossed`, the same
--- over the Known list's set with its crosses and without the columns it names (`view.bomPlace`), nil
--- with no width; with `full`, the set with its word columns at their full widths.
function view.bomFit(provider, width, crossed, full)
    local declared = crossed and provider.crossedSet or provider.declared
    if type(width) ~= "number" or width <= 0 or type(declared) ~= "table" then
        return not crossed and provider.laid or nil
    end
    local function without(set)
        if full then set = view.bomFull(set) end
        return crossed and #crossed > 0 and view.bomWithout(provider, set, crossed) or set
    end
    declared = without(declared)
    local status = nil
    for _, column in ipairs(provider.laid) do
        if column.key == "short" then status = column end
    end
    local flags = provider.flags or {}
    if status ~= nil then
        local set = not (crossed and provider.statusGone == width)
            and view.ladder(provider, declared, width, tonumber(status.priority) or 1) or nil
        if not crossed and not full then
            provider.statusGone = set ~= nil and not flags.learn and view.statusCosts(provider, set, width)
                and width or nil
            if provider.statusGone ~= nil then set = nil end
        end
        if set ~= nil then return set end
        if flags.learn == "all" then return view.bomFigureless(provider, declared) end
        declared = without(view.bomColumnsFor(provider.several, true, flags.sold, flags.learn,
            flags.costed, crossed ~= nil, flags.margin))
    end
    local set = view.ladder(provider, declared, width)
    if set ~= nil then return set end
    -- The To learn view's ages are wider (a trainer's visit): a list too narrow for its
    -- figures and the age that dates them takes the set without both.
    if flags.learn then return view.bomFigureless(provider, declared) end
    return view.layRank(provider, declared, 1)
end

--- `set` with its word columns at their full widths and without how the product sells, once per set.
function view.bomFull(set)
    view.fullSets = view.fullSets or setmetatable({}, { __mode = "k" })
    local held = view.fullSets[set]
    if held ~= nil then return held end
    held = { figureKeys = set.figureKeys, fitKeys = set.fitKeys }
    for _, column in ipairs(set) do
        if column.trim then
            local wide = {}
            for name, value in pairs(column) do wide[name] = value end
            wide.trim, wide.width = nil, column.full or column.width
            column = wide
        end
        if column.key ~= "sold" then held[#held + 1] = column end
    end
    view.fullSets[set] = held
    return held
end

--- What the list shows at `width` with its word columns at their full widths (`view.bomFull`), once per
--- fill and width; nil where it cannot say.
function view.fullShown(provider, width)
    if BBB.FIRST_OPEN ~= true or not callable(UI.ListShownFor) then return nil end
    if provider.fullWidth ~= width or provider.fullKeys == nil then
        local ok, shown = pcall(UI.ListShownFor, view.bomList, view.bomFit(provider, width, nil, true), width)
        provider.fullWidth, provider.fullKeys = width, ok and shown or nil
    end
    return provider.fullKeys
end

--- Whether the Status sentence, which `set` shows at `width` only in the room the word columns gave up,
--- stands there for a column that stood without that room.
function view.statusCosts(provider, set, width)
    local full = view.fullShown(provider, width)
    if full == nil or full.short then return false end
    local ok, shown = pcall(UI.ListShownFor, view.bomList, set, width)
    for key in pairs(ok and shown ~= nil and full or {}) do
        if not shown[key] and key ~= "margin" then return true end
    end
    return false
end

--- The columns of `keys`, in that order, that the list shows at `width` only in the room its word columns
--- gave up: with those at their full widths it would not. The cost each counts as shown there where the
--- profession is, which takes as much room.
function view.bomExtras(list, provider, width, keys)
    local out, full = {}, view.fullShown(provider, width)
    for _, key in ipairs(full ~= nil and keys or {}) do
        if not (full[key] or key == "cost" and full.profession) and call(list, "ColumnShown", key) == true then
            out[#out + 1] = key
        end
    end
    return out
end

--- What the widest string the provider's last fill wrote in column `key` takes across it, to
--- the next whole unit, plus `pad`: measured once per fill and key; nil where nothing can measure.
function view.wordsNeed(provider, key, pad)
    local fill = provider.fill
    if type(fill) ~= "table" then return nil end
    fill.widest = fill.widest or {}
    local most = fill.widest[key]
    if most == nil then
        local probe, cache = view.ageProbe, provider.cache
        most = 0
        if probe ~= nil and callable(UI.TextWidth) and cache ~= nil then
            local measured = {}
            for index = 1, tonumber(fill.count) or 0 do
                local text = cache:Get(index, key)
                if type(text) == "string" and not measured[text] then
                    measured[text] = true
                    probe:SetUntrusted(text)
                    local width = UI.TextWidth(probe, 0)
                    if width > most then most = width end
                end
            end
            probe:Clear()
        end
        fill.widest[key] = most
    end
    if most <= 0 then return nil end
    return math.ceil(most) + pad
end

--- What the widest recipe name takes across its column: its words past the item's icon.
function view.nameNeed(provider)
    return view.wordsNeed(provider, "recipe", view.nameInset(BOM_COLUMNS[1]) + 1)
end

--- How much of the Known list's words its Recipe and Status columns show now: each shown
--- column's width up to what its widest string takes (a name past the item's icon).
function view.wordsHeld(list, provider)
    local held = {}
    local needs = { recipe = view.wordsNeed(provider, "recipe", view.nameInset(BOM_COLUMNS[1])),
        short = view.wordsNeed(provider, "short", 0) }
    for key, need in pairs(needs) do
        if call(list, "ColumnShown", key) == true then
            local width = tonumber(call(list, "ColumnWidth", key)) or 0
            held[key] = need ~= nil and math.min(width, need) or width
        end
    end
    return held
end

--- Whether the list still shows every word `view.wordsHeld` read in `held`.
function view.wordsKept(list, provider, held)
    local now = view.wordsHeld(list, provider)
    for key, width in pairs(held) do
        if now[key] == nil or now[key] < width - 0.01 then return false end
    end
    return true
end

-- Whether every recipe name stands whole in the list's Recipe column.
function view.namesWhole(list, provider)
    local need, width = view.nameNeed(provider), tonumber(call(list, "ColumnWidth", "recipe"))
    return need == nil or width == nil or width >= need
end

-- What all the names but the longest twentieth take across their column, measured once per fill; nil
-- where nothing can measure.
function view.mostNamesNeed(provider)
    local fill, probe, cache = provider.fill, view.ageProbe, provider.cache
    if type(fill) ~= "table" or probe == nil or cache == nil or not callable(UI.TextWidth) then return nil end
    if fill.mostNames == nil then
        local widths, measured = {}, {}
        for index = 1, tonumber(fill.count) or 0 do
            local text = cache:Get(index, "recipe")
            if type(text) == "string" then
                if measured[text] == nil then
                    probe:SetUntrusted(text)
                    measured[text] = UI.TextWidth(probe, 0)
                end
                widths[#widths + 1] = measured[text]
            end
        end
        probe:Clear()
        table.sort(widths)
        local most = widths[math.ceil(#widths * 0.95)] or 0
        fill.mostNames = most > 0 and math.ceil(most) + view.nameInset(BOM_COLUMNS[1]) + 1 or false
    end
    return fill.mostNames or nil
end

-- `set` with the Recipe column's floor at what those names take, where that is less: the every-recipe view
-- cuts its few longest names before a column goes.
function view.mostNamesFloor(provider, set)
    local need = view.mostNamesNeed(provider)
    need = need ~= nil and math.max(need, view.FLEX_NAME_MIN) or nil
    local out = {}
    for name, value in pairs(set) do out[name] = value end
    for index, column in ipairs(set) do
        if column.flex and need ~= nil and need < view.columnFloor(column) then
            local named = {}
            for name, value in pairs(column) do named[name] = value end
            named.minWidth = need
            out[index] = named
            return out
        end
    end
    return set
end

-- Whether the list's columns leave the names their words: every name, or on the every-recipe view all
-- but the longest few, so that one long name among a hundred costs no column its place.
function view.namesHeld(list, provider)
    if (provider.flags or {}).learn ~= "all" then return view.namesWhole(list, provider) end
    local need, width = view.mostNamesNeed(provider), tonumber(call(list, "ColumnWidth", "recipe"))
    return need == nil or width == nil or width >= need
end

--- `declared` with only its columns of drop rank `rank` or under, laid over the provider's
--- last fill, its gutters as narrow as `width` asks (`view.leanSet`): one table per set and rank, so
--- a repaint hands the list the set it holds.
function view.bomUpTo(provider, declared, rank, width)
    view.upTo = view.upTo or setmetatable({}, { __mode = "k" })
    local sets = view.upTo[declared]
    if sets == nil then
        sets = {}
        view.upTo[declared] = sets
    end
    local kept = sets[rank]
    if kept == nil then
        kept = { figureKeys = declared.figureKeys, fitKeys = declared.fitKeys }
        for _, column in ipairs(declared) do
            if (tonumber(column.priority) or 1) <= rank then kept[#kept + 1] = column end
        end
        sets[rank] = kept
    end
    local set = view.layRank(provider, kept, nil)
    for _, each in ipairs(width ~= nil and view.dropRanks(set) or {}) do
        local need = view.coreNeed(set, each)
        local lean = need ~= nil and view.leanSet(set, each, math.max(need - width, 0), width) or nil
        if lean ~= nil or need == nil or need <= width then return lean or set end
    end
    return set
end

--- Hold the To learn view to its own order of giving way: a column goes before a recipe
--- name or a figure is cut, rank by rank, and a list too narrow for its figures and the age
--- that dates them takes the set without both. The every-recipe view cuts its few longest names
--- instead (`view.namesHeld`); its Status, the profit, what learning costs and the age go for none, and
--- where the width holds no age beside them the row's hover says it.
function view.bomHold(list, provider)
    local flags = provider.flags or {}
    if not flags.learn then return view.bomHoldNames(list, provider) end
    local declared = provider.declared
    -- Too narrow for the figures beside the Status: the profession alone is left to give.
    if flags.learn == "all" and provider.columns == view.bomFigureless(provider, declared) then
        if provider.several and not view.namesHeld(list, provider) then
            provider.columns = view.bomWithout(provider, provider.columns, { "profession" })
            call(list, "SetProvider", provider)
        end
        return
    end
    local ranks, seen, least = {}, {}, flags.learn == "all" and 4 or 2
    for _, column in ipairs(declared or {}) do
        local priority = tonumber(column.priority) or 1
        if priority > least and not seen[priority] then
            seen[priority] = true
            ranks[#ranks + 1] = priority
        end
    end
    table.sort(ranks, function(a, b) return a > b end)
    local index = 1
    while not view.namesHeld(list, provider) and ranks[index] ~= nil do
        -- Every rank down to the one under this: the columns that drop first go first.
        local below = ranks[index + 1] or least
        provider.columns = view.bomUpTo(provider, declared, below, view.laidWidth(list))
        call(list, "SetProvider", provider)
        index = index + 1
    end
    if flags.learn == "all" or call(list, "ColumnShown", "profit") == call(list, "ColumnShown", "age") then
        return
    end
    local bare = view.bomFigureless(provider, declared)
    if provider.columns == bare then return end
    provider.columns = bare
    call(list, "SetProvider", provider)
end

--- Whether every recipe name and Status sentence the list shows stands whole.
function view.wordsWhole(list, provider)
    if not view.namesWhole(list, provider) then return false end
    local need = call(list, "ColumnShown", "short") == true and view.wordsNeed(provider, "short", 0) or 0
    return need <= (tonumber(call(list, "ColumnWidth", "short")) or need)
end

--- The Known list's extras go again, one more at a time, while the list cuts a recipe's name or a Status
--- sentence; where that keeps not all of them whole every extra goes.
function view.bomHoldNames(list, provider)
    local before, gone = provider.columns, {}
    while type(before) == "table" and not view.wordsWhole(list, provider) do
        -- Asked anew each time: the room one leaves can let another in.
        local extra = view.bomExtras(list, provider, view.laidWidth(list), view.NAME_YIELDS)[1]
        if extra == nil then return end
        gone[#gone + 1] = extra
        provider.columns = view.bomWithout(provider, before, gone)
        call(list, "SetProvider", provider)
    end
end

-- `set` without the columns `gone` names, once per set and names.
function view.bomWithout(provider, set, gone)
    provider.soldSets = provider.soldSets or {}
    local id = tostring(set) .. "|" .. table.concat(gone, ",")
    local held = provider.soldSets[id]
    if held ~= nil then return held end
    local left = {}
    for _, key in ipairs(gone) do left[key] = true end
    held = { figureKeys = set.figureKeys, fitKeys = set.fitKeys }
    for _, column in ipairs(set) do
        if not left[column.key] then held[#held + 1] = column end
    end
    provider.soldSets[id] = held
    return held
end

-- What gives way, in turn, to a recipe name the columns cut: the made count, the cost each, then
-- how the product sells. `view.soldYields` answers what each would leave the name, a column's gap
-- beside it counted generously, so only a set that could hold every name whole is laid.
view.SOLD_YIELDS = { { "makes" }, { "makes", "cost" }, { "makes", "cost", "sold" } }

function view.soldYields(list, gone, width)
    for _, key in ipairs(gone) do
        if call(list, "ColumnShown", key) == true then
            width = width + (tonumber(call(list, "ColumnWidth", key)) or 0) + 12
        end
    end
    return width
end

--- THE SOLD PER DAY COLUMN'S PLACE. The list's own fit lays it by its rank; it also stands
--- wherever the columns standing without it all still stand and every recipe name stays whole
--- beside it, its room taken from the Recipe column's slack alone. Where it stands the hover and
--- the detail say nothing of it; where it does not, both carry the estimate. Answers whether it
--- stands.
function view.bomSoldFit(list, provider)
    local flags = provider.flags or {}
    local rule = { stands = false }
    provider.soldRule = rule
    if not flags.sold then return false end
    rule.recipe = tonumber(call(list, "ColumnWidth", "recipe"))
    rule.sold = tonumber(call(list, "ColumnWidth", "sold"))
    rule.need = view.nameNeed(provider)
    if call(list, "ColumnShown", "sold") == true then
        if view.namesWhole(list, provider) then
            rule.stands = true
            return true
        end
        -- Standing by its rank beside a name the columns cut: those that rank under it give way
        -- first, then it does, each only where that keeps the names whole.
        local before, tried = provider.columns, false
        local leaves = {}
        for index, gone in ipairs(view.SOLD_YIELDS) do
            leaves[index] = view.soldYields(list, gone, rule.recipe or 0)
        end
        for index, gone in ipairs(view.SOLD_YIELDS) do
            if leaves[index] > (rule.recipe or 0) and leaves[index] >= (rule.need or 0) then
                provider.columns, tried = view.bomWithout(provider, before, gone), true
                call(list, "SetProvider", provider)
                if view.namesWhole(list, provider) then
                    rule.stands = call(list, "ColumnShown", "sold") == true
                    return rule.stands
                end
            end
        end
        if tried then
            provider.columns = before
            call(list, "SetProvider", provider)
        end
        rule.stands = true
        return true
    end
    -- A column the player hid stays in the set, laid out hidden, so the header's menu can
    -- still offer it back; the set's id tells it apart from one the list dropped.
    local standing, keys, ids = {}, {}, {}
    for _, column in ipairs(provider.columns or {}) do
        local shown = call(list, "ColumnShown", column.key) == true
        local hidden = not shown and callable(UI.ListColumnHidden)
            and UI.ListColumnHidden(list, column.key) == true
        if column.key ~= "sold" and (shown or hidden) then
            standing[#standing + 1] = column
            if shown then keys[#keys + 1] = column.key end
            ids[#ids + 1] = hidden and ("-" .. column.key) or column.key
        end
    end
    rule.standing = table.concat(keys, ",")
    if rule.recipe == nil or rule.sold == nil or rule.need == nil then return false end
    rule.slack = rule.recipe - rule.need
    if rule.slack < rule.sold then return false end
    local sold = nil
    for _, column in ipairs(provider.declared or {}) do
        if column.key == "sold" then sold = column end
    end
    if sold == nil then return false end
    local id = table.concat(ids, ",") .. "|" .. rule.need
    provider.soldSets = provider.soldSets or {}
    local set = provider.soldSets[id]
    if set == nil then
        set = { figureKeys = provider.columns.figureKeys, fitKeys = provider.columns.fitKeys }
        for _, column in ipairs(standing) do
            if column.key == "recipe" then
                -- The names keep their words: the column's floor is the widest of them.
                local floor = {}
                for key, value in pairs(column) do floor[key] = value end
                floor.min, floor.minWidth = rule.need, rule.need
                column = floor
            end
            set[#set + 1] = column
        end
        set[#set + 1] = sold
        provider.soldSets[id] = set
    end
    local before = provider.columns
    provider.columns = set
    call(list, "SetProvider", provider)
    local stands = call(list, "ColumnShown", "sold") == true and view.namesWhole(list, provider)
    for _, key in ipairs(keys) do
        stands = stands and call(list, "ColumnShown", key) == true
    end
    if not stands then
        provider.columns = before
        call(list, "SetProvider", provider)
        return false
    end
    rule.stands = true
    return true
end

--- The Known list's rows as the list shows them after its search box, the overview band's rows:
--- `rows` itself where the list holds another reading or has none.
function view.bomShown(rows)
    local provider = view.bomProvider
    if provider == nil or provider.rows ~= rows or type(provider.index) ~= "table" then
        return rows
    end
    local shown = {}
    for k = 1, #provider.index do shown[k] = rows[provider.index[k]] end
    return shown
end

--- `set` without the columns placed last, the Margin and the count of auctions, once per set; `set`
--- itself where it has neither.
function view.bomMarginless(provider, set)
    provider.marginSets = provider.marginSets or {}
    local held = provider.marginSets[set]
    if held ~= nil then return held end
    local function late(column) return column.key == "margin" or column == view.COUNT_COLUMN end
    held = set
    for _, column in ipairs(set) do
        if late(column) then held = nil end
    end
    if held == nil then
        held = { figureKeys = set.figureKeys, fitKeys = set.fitKeys }
        for _, column in ipairs(set) do
            if not late(column) then held[#held + 1] = column end
        end
    end
    provider.marginSets[set] = held
    return held
end

--- Whether the list takes `column` beside what it shows: every column it shows without it still
--- stands, in the same money form, and every recipe name and Status sentence keeps every word it shows
--- (`view.wordsKept`), its room the Recipe column's slack alone. It is laid after the column `after`
--- names, else last but for the crosses; one the player hid stays in the set, hidden, so the header's
--- menu can offer it back. Answers whether it stands.
function view.bomBeside(list, provider, column, after)
    local bare, need = provider.columns, view.nameNeed(provider)
    if need == nil then return false end
    local function shown()
        local keys = {}
        for _, each in ipairs(provider.columns) do
            if each ~= column and call(list, "ColumnShown", each.key) == true then keys[#keys + 1] = each.key end
        end
        return table.concat(keys, ",")
    end
    local standing, tight, words = shown(), call(list, "MoneyTight"), view.wordsHeld(list, provider)
    provider.besides = provider.besides or {}
    local id = tostring(bare) .. "|" .. need .. "|" .. column.titleKey
    local set = provider.besides[id]
    if set == nil then
        set = { figureKeys = bare.figureKeys, fitKeys = bare.fitKeys }
        local placed = false
        for _, each in ipairs(bare) do
            if each.key == "recipe" and need < view.columnFloor(each) then
                -- The names keep their words: the column's floor comes down to the widest.
                local floor = {}
                for key, value in pairs(each) do floor[key] = value end
                floor.min, floor.minWidth = need, need
                each = floor
            end
            if each.key == "hide" and not placed then
                set[#set + 1], placed = column, true
            end
            set[#set + 1] = each
            if each.key == after then
                set[#set + 1], placed = column, true
            end
        end
        if not placed then set[#set + 1] = column end
        provider.besides[id] = set
    end
    provider.columns = set
    call(list, "SetProvider", provider)
    local stands = call(list, "ColumnShown", column.key) == true
    local hidden = not stands and callable(UI.ListColumnHidden)
        and UI.ListColumnHidden(list, column.key) == true
    if (stands or hidden) and shown() == standing and call(list, "MoneyTight") == tight
        and view.wordsKept(list, provider, words) then
        return stands
    end
    provider.columns = bare
    call(list, "SetProvider", provider)
    return false
end

--- THE MARGIN COLUMN'S PLACE. Laid after the Sold per day column and the crosses have taken what
--- they may, it gives way before every other column but the count of auctions: it stands after Cost
--- each, whose share it is, only where the crosses stand (where the list draws them) and only beside
--- every other column (`view.bomBeside`). Answers whether it stands.
function view.bomMarginFit(list, provider)
    local rule = { stands = false }
    provider.marginRule = rule
    local before = provider.columns
    if type(before) ~= "table" then return false end
    local bare = view.bomMarginless(provider, before)
    if bare ~= before then
        provider.columns = bare
        call(list, "SetProvider", provider)
    end
    if provider.hideOn and call(list, "ColumnShown", "hide") ~= true then return false end
    if BBB.FIRST_OPEN == true and call(list, "ColumnShown", "cost") ~= true then return false end
    for _, column in ipairs((provider.flags or {}).margin and provider.declared or {}) do
        if column.key == "margin" then rule.stands = view.bomBeside(list, provider, column, "cost") end
    end
    return rule.stands
end

--- THE COUNT OF AUCTIONS' PLACE on the Known list, where no row has an estimate of its product's sales: the
--- first to give way of all, it stands only beside every column the list lays without it
--- (`view.bomBeside`). Answers whether it stands.
function view.bomCountFit(list, provider)
    if not (provider.flags or {}).counted or type(provider.columns) ~= "table" then return false end
    local stands = view.bomBeside(list, provider, view.COUNT_COLUMN)
    provider.soldRule = { stands = stands }
    return stands
end

--- The Sold per day column's place over the set without the Margin column, which is placed
--- last (`view.bomPlace`). Answers whether the Sold per day column stands.
function view.bomSlackFit(list, provider)
    local bare = view.bomMarginless(provider, provider.columns)
    if bare ~= provider.columns then
        provider.columns = bare
        call(list, "SetProvider", provider)
    end
    return view.bomSoldFit(list, provider)
end

--- The Sold per day column's place, the crosses', then the Margin column's and the count of auctions',
--- which give way before them all. Answers whether the column of how the products sell stands.
function view.bomPlace(list, provider, width)
    local sold = view.bomCrossFit(list, provider, width)
    view.bomMarginFit(list, provider)
    return view.bomCountFit(list, provider) or sold
end

--- THE COLUMN OF CROSSES' PLACE. The first to give way but for the Margin column, the count of auctions and
--- those extras of `view.CROSS_YIELDS`: the Known list takes its set with the crosses last, laid and with
--- the Sold per day column placed as the set without them is, only where every other column it shows without
--- them still stands, in no tighter a money form, and every recipe name and Status sentence keeps every word it
--- shows without them (`view.wordsKept`). The detail's Hide does the same work wherever they do not.
--- Answers whether the Sold per day column stands.
function view.bomCrossFit(list, provider, width)
    local bare = provider.columns
    local sold = view.bomSlackFit(list, provider)
    if not provider.hideOn or type(bare) ~= "table" then return sold end
    local function shown()
        local keys = {}
        for _, column in ipairs(provider.columns or {}) do
            keys[column.key] = call(list, "ColumnShown", column.key) == true or nil
        end
        return keys
    end
    local without, tight = shown(), call(list, "MoneyTight")
    local words = view.wordsHeld(list, provider)
    local extras, yields = view.bomExtras(list, provider, width, view.CROSS_YIELDS), {}
    for tried = 0, #extras do
        yields[tried] = extras[tried]
        local crossed = view.bomFit(provider, width, tried > 0 and yields or view.NO_YIELD)
        if type(crossed) ~= "table" then return sold end
        provider.columns = crossed
        call(list, "SetProvider", provider)
        view.bomHoldNames(list, provider)
        local stood, now = view.bomSlackFit(list, provider), shown()
        for _, key in ipairs(yields) do now[key] = true end
        local kept = now.hide == true
        for key in pairs(without) do kept = kept and now[key] == true end
        if kept and (tight or call(list, "MoneyTight") ~= true) and view.wordsKept(list, provider, words) then
            return stood
        end
    end
    provider.columns = bare
    call(list, "SetProvider", provider)
    return view.bomSlackFit(list, provider)
end

--- Hand the Recipes list its set, then hold it to its order of giving way and give the Sold per
--- day column, the Margin column and the column of crosses their places.
function view.bomHand(list, provider)
    call(list, "SetProvider", provider)
    view.bomHold(list, provider)
    view.bomPlace(list, provider, view.laidWidth(list))
end

--- `declared` without its figure columns and their age, laid over the provider's last fill
--- with only the columns that stay paying, once per fill.
function view.bomFigureless(provider, declared)
    local sets = provider.ranked and provider.ranked[declared]
    if sets ~= nil and sets.figureless ~= nil then return sets.figureless end
    local kept = { figureKeys = declared.figureKeys, fitKeys = declared.fitKeys }
    for _, column in ipairs(declared) do
        if not BOM_COLUMNS.figureKeys[column.key] and column.key ~= "sold" then
            kept[#kept + 1] = column
        end
    end
    local laid = view.layRank(provider, kept, 1)
    sets = provider.ranked and provider.ranked[declared]
    if sets ~= nil then sets.figureless = laid end
    return laid
end

-- The tab's captions, as resolver calls (what the locale scanner reads) beside the
-- (key, fallback) pairs the widget takes.
local BOM_CAPTION = {
    SHOP = function() return label("CRAFT_BOM_SHOP", "Shop this") end,
    NONE = function()
        return label("CRAFT_RECIPE_SHOP_NONE", "select a recipe with missing materials.")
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
-- Three closed sets, each a different claim about a location: WITHDRAW (this character's
-- own stores), SHARED (account-wide stores, counted once whoever observed them) and
-- RETRIEVE (another character's, reachable only by mail). `equipped`, `auctions` and
-- `unknown` are in none: not stock a craft can consume or fetch.
local LOCATIONS = {
    WITHDRAW = { bank = true, reagent_bank = true, mail = true },
    SHARED = { warband_bank = true, guild_bank = true },
    RETRIEVE = { bags = true, bank = true, reagent_bank = true, mail = true },
    -- The places the client's own bank-inclusive count holds (`BBB:CraftMaterialCount`):
    -- a material counted with them names none of them as a withdraw.
    COUNTED = { bank = true, reagent_bank = true, warband_bank = true },
}

-- The two coverage verdicts that may carry rows; any other block holds no reading, and
-- its empty list is not "you have none there".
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
    TITLE_HEIGHT = PANE.TITLE_HEIGHT,
    -- A material line and the figure lines above it step alike (PANE's pitch); the
    -- Materials tab's sentences under its one figure keep the note step.
    LINE_HEIGHT = PANE.MONEY_HEIGHT,
    NOTE_HEIGHT = 16,
    STEPPER_HEIGHT = 24,
    FIGURE_ROWS = 5,
    NEED_LINES = 6,
}

-- ── The live window (CraftQueue.lua's walk) ─────────────────────────────────
-- Read through CraftQueue.lua's published accessors (`BBB:CraftEnsureLive`),
-- feature-detected, so a build without the model still lists what the store holds.
local function liveRows(self)
    if not callable(self.CraftEnsureLive) then return nil, nil end
    local ok, rows = pcall(self.CraftEnsureLive, self)
    if not ok then return nil, nil end
    local line = callable(self.CraftLiveLine) and select(2, pcall(self.CraftLiveLine, self))
        or nil
    return rows, line
end

-- The read family of a profession line as a window walked this session read it, or nil.
-- The family that matters (`craft`, the separate enchanting window) is known wherever a
-- press could be offered, since opening the window is what walks it.
local function lineFamily(self, line)
    if type(line) ~= "string" or not callable(self.CraftLineFamily) then return nil end
    local ok, family = pcall(self.CraftLineFamily, self, line)
    if ok and type(family) == "string" then return family end
    return nil
end

-- ── One row ─────────────────────────────────────────────────────────────────

--- One bill-of-materials row; `row.math` is attached by the paint that owns the price
--- memo. An unreadable material list (a reagent with no item id) keeps its row and its
--- sentence rather than counting zero of something the player may carry.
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
        -- The two facts a local craft needs and a stored row lacks: the profession whose
        -- window published the row, and the client's list index (`DoTradeSkill` addresses
        -- an index; the store holds none, so a stored row resolves from nothing).
        line = line,
        index = line and tonumber(source.index) or nil,
        -- Which client list published the row (modern, legacy or craft), where the live
        -- window says; a `craft` row is the enchanting window's, which this lane cannot
        -- craft from.
        family = line and source.family or nil,
        -- What the recipe MAKES, where the walk classified it (CraftSchematics.lua's
        -- `legacyProduces`): a "target" row is an enchant cast on gear chosen after
        -- it, which no craft press can make. The store never holds one.
        produces = source.produces,
        -- An optional or finishing slot the walk left out of the cost (Retail).
        optionalSlot = source.optionalSlot == true,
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
            local have, banked = view.haveFor(carried, itemKey)
            local locked = view.lockedFor(carried, itemKey)
            -- A quality slot takes any of its tiers (`alternatives`), so every tier the
            -- player carries counts toward it. Where the tiers take counts of their own
            -- (`tierQty`), one tier fills the slot alone: what is held is the crafts each
            -- tier's stock fills, said in the slot's own count.
            -- The locked units are counted the same way, toward the crafts they fill (`owned`).
            local counts = type(entry.tierQty) == "table" and entry.tierQty or nil
            local per = counts and (tonumber(counts[itemId]) or qty) or nil
            local crafts = per and math.floor(have / per) or 0
            local owned = per and math.floor((have + locked) / per) or 0
            local alternatives = type(entry.alternatives) == "table" and entry.alternatives or {}
            local tiers = nil
            for tier = 1, #alternatives do
                local other = tonumber(alternatives[tier])
                if other ~= nil then
                    local held = view.haveFor(carried, ("i:%d"):format(other))
                    local kept = view.lockedFor(carried, ("i:%d"):format(other))
                    have, locked = have + held, locked + kept
                    if counts then
                        local each = tonumber(counts[other]) or qty
                        crafts = crafts + math.floor(held / each)
                        owned = owned + math.floor((held + kept) / each)
                    end
                    tiers = tiers or {}
                    tiers[#tiers + 1] = other
                end
            end
            if counts then have, locked = crafts * qty, (owned - crafts) * qty end
            -- Locked units are held toward what is missing, never toward what can be made now.
            local missing = qty - have - locked
            if missing < 0 then missing = 0 end
            row.reagents[#row.reagents + 1] = {
                itemKey = itemKey, itemId = itemId, need = qty, have = have,
                missing = missing, name = professionName(entry.name),
                alternatives = tiers, tierQty = counts, banked = banked, locked = locked,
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

-- The shipped book's own reading of recipe `key` (WoW Forever), or nil: what a recipe no window
-- has read, one learned at a trainer with its window shut, is made of.
function view.bookRow(key)
    return callable(BBB.CraftBookRow) and BBB:CraftBookRow(key) or nil
end

-- One recipe as the section reads it: the live window's row (newer, with the client's
-- name) over the store, over the shipped book. A live row with an unreadable material list
-- keeps the stored materials, and the live name and identity ride on them.
local function recipeRecord(key, liveRow, liveLine, held, carried)
    if type(liveRow) ~= "table" and type(held) ~= "table" then held = view.bookRow(key) end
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

-- The price math input for one row: its materials per craft and its product, which counts
-- where it sells best; `typed` takes the prices the player typed for it (a Known row alone). A queued
-- row, or one shown at a count (`view.atCount`), counts its parts over all its crafts.
local function mathInput(row, typed)
    local reagents = {}
    for index = 1, #(row.reagents or {}) do
        local entry = row.reagents[index]
        reagents[index] = { itemId = entry.itemId, qty = entry.perCraft or entry.need,
            alternatives = entry.alternatives, tierQty = entry.tierQty,
            optional = entry.optional }
    end
    -- An unknown made count leaves the product out of the input, as
    -- `CraftMathForRecord` does for the overlay: cost only, never a value.
    -- A queued row's own key is the queue's; the recipe's finds the player's flips.
    return { reagents = reagents, outputItemId = not row.qtyUnknown and row.outputItemId or nil,
        outputQty = row.outputQty or row.outputQtyPerCraft, key = row.recipeKey or row.key,
        crafts = row.crafts or (row.recipeKey ~= nil and row.remaining) or nil, ways = row.ways,
        outlet = true, typed = typed == true }
end

-- Attach one paint's figures to a row: `row.math` (CraftQueue.lua's arithmetic) and
-- the figure fields the list binds. A row the client could not count carries none.
-- A row's math input with an enchant's product left out: a Retail schematic may type one
-- while its output names the vellum scroll, so the row is asked `view.rowTargetBound` and
-- costed only, as the profession-window overlay prices it.
function view.rowInput(self, row, typed)
    local input = mathInput(row, typed)
    if input.outputItemId ~= nil and row.produces ~= "item" and row.family ~= "legacy"
        and row.family ~= "craft" and view.rowTargetBound(self, row) then
        input.outputItemId = nil
    end
    return input
end

local function attachMath(self, row, memo, typed)
    if memo == nil or not callable(self.CraftRowMath) or not row.readable then return end
    local input = view.rowInput(self, row, typed)
    local ok, result = pcall(self.CraftRowMath, self, input, memo)
    if ok and type(result) == "table" then
        row.math = result
        row.cost = result.cost
        row.profit = result.profit
    end
end

--- When one figure's price was seen: the merchant's visit for a vendor price, else its
--- quote's stamp (Bridge.lua QuoteFigureStamp: an undated delivery by its fetch); nil
--- where it has none. Two figures with one stamp are one age (the overlay block's
--- `Block:SetDetail` compares them).
function BBB:CraftFigureStamp(figure)
    if type(figure) ~= "table" then return nil end
    if figure.basis == "made" then
        return type(figure.from) == "table" and figure.from.basis ~= "made"
            and self:CraftFigureStamp(figure.from) or nil
    end
    if figure.basis == "vendor" or figure.basis == "trainer" then return tonumber(figure.at) end
    if type(figure.quote) ~= "table" or not callable(self.QuoteFigureStamp) then return nil end
    return self:QuoteFigureStamp(figure.quote, figure.basis == "market" and "market" or nil)
end

--- Whether a figure is the game's list price of a merchant's good, which was read on no day.
function BBB.CraftFigureShipped(figure)
    return type(figure) == "table" and figure.basis == "vendor" and figure.at == nil
end

--- Whether `figure`, seen at `at`, goes before `oldest`, seen at `oldestAt`, as the price a sum's
--- age names: the older of two with a day, one with a day before any without, and a merchant's list
--- price after all others, so that a sum takes his name only where every price in it is his.
function BBB.CraftFigureOlder(figure, at, oldest, oldestAt)
    if oldest == nil then return true end
    if at ~= nil then return oldestAt == nil or at < oldestAt end
    return oldestAt == nil and BBB.CraftFigureShipped(oldest) and not BBB.CraftFigureShipped(figure)
end

-- The figure a row's age cell names: the OLDEST figure it was computed from, which
-- is the one a player should judge the row's freshness by.
local function oldestFigure(sums)
    if type(sums) ~= "table" then return nil end
    local oldest, oldestAt = nil, nil
    local function consider(figure)
        if type(figure) == "table" and figure.basis == "made" then figure = figure.from end
        if type(figure) ~= "table" then return end
        local at = BBB:CraftFigureStamp(figure)
        if BBB.CraftFigureOlder(figure, at, oldest, oldestAt) then oldest, oldestAt = figure, at end
    end
    for _, part in ipairs(sums.parts or {}) do consider(part.figure) end
    -- A product a vendor pays most for is dated by nothing.
    if sums.sale ~= "vendor" then consider(sums.valueFigure) end
    -- A sum's stamp says when a merchant was asked, and leaves which character was to the price's
    -- own line.
    if oldest ~= nil and oldest.basis == "vendor" and oldest.shared then
        return { copper = oldest.copper, basis = "vendor", at = oldest.at }
    end
    return oldest
end

-- A list cell's source and age for one figure, in the tooltip's own words shortened for
-- a column (`BBB:ScanAgeText`'s ladder): "updated 30m ago", "your scan · 3h ago",
-- "<Name>'s scan · 20m ago", "vendor · 3h ago". Each form is its own key so a
-- translation can pick a short spelling. No age in the pane, none here. On Retail and WoW
-- Forever the age and at most one word instead (`view.ageCell`, CraftRows.lua).
local function shortAgeText(self, figure)
    if type(figure) ~= "table" then return nil end
    local whole = self:CraftFigureText(figure, true)
    if whole == nil then return nil end
    if view.ageCell ~= nil then return view.ageCell(self, figure, whole) end
    if figure.basis == "made" then
        local from = type(figure.from) == "table" and figure.from.basis ~= "made"
            and shortAgeText(self, figure.from) or nil
        return from and BBB.FormatLabel("CRAFT_FIGURE_MADE_AGED", "made · %s", from) or whole
    end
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
        return BBB.FormatLabel("CRAFT_AGE_LAST_SCANNED", "updated %s", age)
    end
    return BBB.FormatLabel("CRAFT_AGE_UPDATED", "updated %s", age)
end

-- Whether a row's Cost and Profit cells hold figures its Age may date; always so on the Classic manifests.
function view.costed(row)
    return BBB.FIRST_OPEN ~= true or type(row.math) ~= "table" or row.math.cost ~= nil
end

--- The source and age of one figure, short, for a list cell ("updated 30m ago"), and what the row's
--- hover says where the cell says less (`view.ageCell`).
function BBB:CraftFigureAgeText(figure)
    return shortAgeText(self, figure)
end

--- The source and age of the oldest figure behind a row, short, for a list cell, and its hover's words
--- as CraftFigureAgeText answers them. On Retail and WoW Forever a row whose cost is not known shows no
--- figure for an age to date.
function BBB:CraftRowAgeText(row)
    if type(row) ~= "table" or not row.figures or not view.costed(row) then return nil end
    if type(row.math) == "table" and row.math.sale == "vendor" then
        return view.vendorAge(self, row.math)
    end
    return shortAgeText(self, oldestFigure(row.math))
end

-- A row whose product a vendor pays most for: the oldest price of the rest, as any row's, then
-- where the product sells, which has no age of its own (on Retail and WoW Forever the row's hover
-- says it, `view.saleHover`); `extra` is one more figure behind it (a To learn row's cost).
function view.vendorAge(self, sums, extra)
    local oldest = oldestFigure(sums)
    if type(extra) == "table" then
        local at = self:CraftFigureStamp(extra)
        local held = oldest ~= nil and self:CraftFigureStamp(oldest) or nil
        if oldest == nil or (at ~= nil and (held == nil or at < held)) then oldest = extra end
    end
    local short, said = nil, nil
    if oldest ~= nil then short, said = shortAgeText(self, oldest) end
    if view.ageCell ~= nil then return short or label("CRAFT_FIGURE_VENDOR", "vendor"), said end
    local vendor = label("CRAFT_FIGURE_TO_VENDOR", "to a vendor")
    if short == nil then return vendor end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", short, vendor)
end

-- A To learn row's age cell: the attach's words, else the vendor's where it counts.
function view.learnAge(self, row)
    local sums = type(row.math) == "table" and view.costed(row) and row.math or nil
    if sums ~= nil and sums.sale == "vendor" then
        local figure = row.learnFigure
        return view.vendorAge(self, sums, figure and figure.basis == "favor" and figure.from or figure)
    end
    return row.ageText, row.ageSaid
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

-- The recipes this character could learn (CraftLearn.lua's sources) as Recipes rows, each
-- priced as a known one is, with its learn half: `rows, read, unread`, in a total order
-- that reads no price: profession (the open window's first), the skill it is learned at
-- (highest first), then key. Nothing here is made, so no row is ever "ready". The All view
-- lists every recipe of each profession's book instead, each with where it stands; the
-- view's filters then hide what they name (`view.learnFiltered`).
function view.learnRows(self, carried, memo)
    if not callable(self.CraftLearnSources) or not callable(self.CraftLearnOffered)
        or self:CraftLearnOffered() ~= true then
        return {}, 0, 0
    end
    local all = view.learnAllShown(self)
    local ok, sources, read, unread = pcall(self.CraftLearnSources, self, memo, carried, all)
    if not ok or type(sources) ~= "table" then return {}, 0, 0 end
    -- A recipe to learn prices its own materials, product and recipe item alone: nothing made.
    local bought = view.boughtMemo(memo)
    local rows = {}
    for _, source in ipairs(sources) do
        if type(source) == "table" and type(source.key) == "string" then
            local row = bomRecord(source.key, source, carried, nil)
            row.profession = professionName(source.profession)
            row.learnRow, row.elsewhere = true, true
            row.learnSkill = tonumber(source.from)
                or (type(source.learn) == "table" and tonumber(source.learn.skill)) or nil
            row.learnTaught = source.taught
            if all then view.learnStand(row, source) end
            attachMath(self, row, bought)
            if view.holdBack ~= nil then view.holdBack(self, row, row.key, carried, bought) end
            if callable(self.CraftLearnAttach) then
                pcall(self.CraftLearnAttach, self, row, bought, source.learn)
            end
            rows[#rows + 1] = row
        end
    end
    local usable = memo ~= nil and callable(self.CraftQuotesUsable)
        and self:CraftQuotesUsable(memo) or false
    for index = 1, #rows do rows[index].figures = usable end
    rows = view.learnFiltered(self, rows, all)
    local open = openProfession()
    table.sort(rows, function(a, b)
        local ap, bp = a.profession or "", b.profession or ""
        if ap ~= bp then
            local aOpen, bOpen = open ~= nil and ap == open, open ~= nil and bp == open
            if aOpen ~= bOpen then return aOpen end
            return ap < bp
        end
        local as, bs = a.learnSkill or -1, b.learnSkill or -1
        if as ~= bs then return as > bs end
        return a.key < b.key
    end)
    return rows, tonumber(read) or 0, tonumber(unread) or 0
end

-- Every recipe this character knows plus the window open now, in a total order. The
-- store is account-wide, so a stored schematic is listed only for a key this character's
-- index names; the live window wins a key collision (newer, with the client's name) and
-- adds rows the store lacks; a known recipe neither has read is the shipped book's (WoW
-- Forever). `carried` is a `BBB:CraftCarried()` reading (walked when
-- absent); `memo` the paint's price memo, or nil for no figures. `learn` lists the
-- recipes it could learn instead, never mixed with these (`view.learnRows`).
function BBB:CraftBomRows(carried, memo, learn)
    if type(carried) ~= "table" then carried = self:CraftCarried() end
    if type(memo) == "table" then memo.carried = memo.carried or carried end
    if learn == true then return view.learnRows(self, carried, memo) end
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
    for key in pairs(known) do
        if held[key] == nil and fresh[key] == nil then
            held[key] = view.bookRow(key)
            if held[key] ~= nil then order[#order + 1] = key end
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
            -- Made in the profession window, not by a press here: the separate window's
            -- recipe, an enchant, or one with a material choice. Never "ready" here.
            row.enchant = view.rowTargetBound(self, row)
            row.elsewhere = row.family == "craft" or row.enchant or view.rowSlotted(self, row)
            attachMath(self, row, memo, true)
            if view.holdBack ~= nil then view.holdBack(self, row, key, carried, memo) end
            rows[#rows + 1] = row
        end
        held[key], fresh[key] = nil, nil
    end
    -- The figures stand or fall together (CraftQueue.lua's memo rule).
    local usable = memo ~= nil and callable(self.CraftQuotesUsable)
        and self:CraftQuotesUsable(memo) or false
    for index = 1, #rows do rows[index].figures = usable end
    -- `pairs` has no order, so the sort is total: by profession (the open window first,
    -- then by name), then what can be made now, then what is closest; the key breaks ties.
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

--- The tab's state, plus the two numbers its sentences need. "You can make" counts what
--- the Make cells count: a recipe made in the profession window included.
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
        -- WoW Forever opens an overview that lists no recipe and fires no profession event
        -- until the player clicks one, so its empty state names that click. Inline: the
        -- main chunk is at Lua's 200-local ceiling.
        local ok, version = false, nil
        if callable(self.GetGameVersion) then ok, version = pcall(self.GetGameVersion, self) end
        if ok and version == "forever" then
            return label("CRAFT_BOM_EMPTY_FOREVER",
                "In the Professions window, click one of your professions once to list its"
                    .. " recipes here.")
        end
        return label("CRAFT_BOM_EMPTY",
            "Open one of your professions once to list its recipes here.")
    end
    -- A listing says nothing the title row's counts do not.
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
--- where the player's own scan is the one source.
function BBB:CraftNoFiguresText(cause)
    if cause == nil and callable(self.CraftNoFiguresLapsedCause) then
        local ok, word = pcall(self.CraftNoFiguresLapsedCause, self)
        if ok then cause = word end
    end
    -- Prices this session showed and that ended: said as ended, never "not yet".
    if cause == "lapsed" then
        return label("CRAFT_NO_PRICES_LAPSED", "Your prices have expired; the desktop app brings"
            .. " new ones. Counts and materials still work.")
    elseif cause == "lapsed_scan" then
        return label("CRAFT_NO_PRICES_LAPSED_SCAN",
            "Your prices have expired. Scan the auction house again to refresh them.")
    end
    if cause == "off" then
        return label("CRAFT_NO_PRICES_OFF",
            "Prices are switched off in the addon; counts and materials still work.")
    elseif cause == "identity" and callable(self.IdentityNoFiguresText) then
        return self:IdentityNoFiguresText()
    elseif cause == "no_pool" then
        return label("CRAFT_NO_PRICES_NO_POOL",
            "This realm has no market prices; counts and materials still work.")
    elseif cause == "no_scan" or cause == "delivered" then
        return label("CRAFT_NO_PRICES_NO_SCAN",
            "No market prices yet; counts and materials still work.")
    end
    return label("CRAFT_NO_PRICES",
        "No market prices here yet. Scan the auction house to see costs and profit.")
end

--- A material's rendered name: the client's own word for it where the live
--- window answered one, and the item-cache ladder behind that.
function view.bomReagentName(self, entry)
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

--- The Status cell: what one cast is still short, item by item, or the ready
--- word. `ready` is CONSUMED from the queue's own vocabulary rather than
--- translated a second time — one word, one sentence, both tabs. `compact` (the list
--- cell) names the first material and counts the rest, and says how many the bags make
--- beside the ready word ("Ready · 2"); the row's hover says them all.
function BBB:CraftBomShortText(row, compact)
    if type(row) ~= "table" then return nil end
    if not row.readable then
        return label("CRAFT_BOM_MATS_UNREADABLE",
            "the game did not list what this takes.")
    end
    -- The press's own lock stop, as the queue's Status cell says it; the hover names the units.
    if not row.learnRow and view.rowLocked(row) then return label("ITEM_LOCK_REASON", "Locked") end
    if row.short == 0 and row.lacking == nil then
        if row.cooling ~= nil then return view.readyIn(row.cooling) end
        local word = self:CraftRowStatusText(row.elsewhere and "elsewhere" or "ready")
        local makes = tonumber(row.makes) or 0
        if compact and makes > 0 then
            return BBB.FormatLabel("CRAFT_BOM_STATUS_MAKES", "%s · %d", word, makes)
        end
        return word
    end
    local parts = {}
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if entry.missing > 0 then
            parts[#parts + 1] = BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s",
                entry.missing, view.bomReagentName(self, entry))
        end
    end
    -- The station and the tools it lacks count among them.
    for _, entry in ipairs(row.lacking ~= nil and view.lackEntries(self, row) or {}) do
        parts[#parts + 1] = entry
    end
    if compact and #parts > 1 then
        return BBB.FormatLabel("CRAFT_BOM_SHORT_MORE", "Short %s +%d more", parts[1],
            #parts - 1)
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

--- What the client counts of `itemId` under GetItemCount's include flags, or nil where it
--- gives no count (no call, a raise, a secret).
function view.clientItemCount(itemId, ...)
    local ns = rawget(_G, "C_Item")
    local read = type(ns) == "table" and ns.GetItemCount or nil
    if not callable(read) then read = rawget(_G, "GetItemCount") end
    if not callable(read) then return nil end
    local ok, n = pcall(read, itemId, ...)
    n = ok and tonumber(BBB.PlainValue(n)) or nil
    if n == nil or n ~= n then return nil end
    return n
end

--- This character's own bank and reagent bank, or with `account` the Warband bank, as the
--- client counts them wherever the player stands: its bank-inclusive count less the bags'.
--- nil where the client gives no count.
function view.clientBankCount(itemId, account)
    local bags = view.clientItemCount(itemId)
    if bags == nil then return nil end
    local with
    if account then
        with = view.clientItemCount(itemId, false, false, false, true)
    else
        with = view.clientItemCount(itemId, true, false, true)
    end
    if with == nil then return nil end
    return with > bags and with - bags or 0
end

--- What this character bought and has not collected, on `found`'s holdings of `itemId`: the
--- mailbox's reading and Bought.lua's record tell of one mail, so the larger stands and never
--- the sum. A record past the reading is an entry of its own, `coming`.
function view.countComing(self, found, itemId)
    if itemId == nil or not callable(self.BoughtComing) then return end
    local ok, coming = pcall(self.BoughtComing, self, itemId)
    coming = ok and tonumber(coming) or 0
    if coming < 1 then return end
    local list, read = found[itemId] or {}, 0
    for _, entry in ipairs(list) do
        if entry.kind == "withdraw" and entry.location == "mail" then read = read + entry.qty end
    end
    if coming <= read then return end
    for index = #list, 1, -1 do
        if list[index].kind == "withdraw" and list[index].location == "mail" then
            table.remove(list, index)
        end
    end
    list[#list + 1] = { kind = "withdraw", location = "mail", qty = coming, coming = true }
    found[itemId] = list
end

--- Where else on this account each wanted material is, as `{[itemId] = rows}`: one walk
--- of the location store for the whole pane. `uncapped` keeps every holding (the
--- Materials tab sums them). Read from Locations.lua's record, which only the characters
--- lane writes; where it holds no reading of this character's bank or of the Warband bank,
--- the client's own count of it stands in, so a standalone install fetches what it banked.
local function bomPositions(self, wanted, uncapped)
    local found = {}
    local stored = nil
    if callable(self.GlobalTable) then
        local ok, read = pcall(self.GlobalTable, self, "locations")
        if ok and type(read) == "table" then stored = read end
    end

    local own = nil
    if callable(self.GetCharacterKey) then
        local read, key = pcall(self.GetCharacterKey, self)
        if read then own = key end
    end

    -- Who can mail this character: another character's stock arrives only by mail, which
    -- reaches one side (OwnCharacters.lua), or where no side is told the same realm, region and
    -- faction. Stock elsewhere, or a character's the player forgot, is neither a `retrieve` row
    -- nor a holding that makes a material less short.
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
        if callable(self.CharacterForgotten) and self:CharacterForgotten(key) then return false end
        if callable(self.OnThisSide) then
            local side = self:OnThisSide(key)
            if side ~= nil then return side end
        end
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

    -- One account-wide store per location and scope, holding what its newest reading saw:
    -- an older reading may count stock since withdrawn into the bags, and summing readings
    -- of one bank would invent stock. A newer block that did not observe replaces nothing.
    local shared = {}
    local ownBankRead, warbandRead = false, false
    for key, record in pairs(stored or {}) do
        if type(record) == "table" and type(record.blocks) == "table" then
            local identity = type(record.identity) == "table" and record.identity or {}
            local holder = professionName(identity.name)
            local mine = own ~= nil and key == own
            local reachable = not mine and holder ~= nil and mailable(key)
            for _, block in ipairs(record.blocks) do
                local where = type(block) == "table" and block.loc or nil
                if LOCATIONS.SHARED[where] then
                    if LOCATIONS.OBSERVING[block.cov] then
                        if where == "warband_bank" then warbandRead = true end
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
                    if mine and (where == "bank" or where == "reagent_bank")
                        and LOCATIONS.OBSERVING[block.cov] then
                        ownBankRead = true
                    end
                    local seen = {}
                    bomBlockQty(block, wanted, seen)
                    if where == "mail" and callable(self.MailOnWayCounts) then
                        -- What the player mailed to it since (MailOnWay.lua).
                        for itemId, qty in pairs(self:MailOnWayCounts(key)) do
                            if wanted[itemId] then seen[itemId] = (seen[itemId] or 0) + qty end
                        end
                    end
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
    for itemId in pairs(type(wanted) == "table" and wanted or {}) do
        local id = tonumber(itemId)
        view.countComing(self, found, id)
        local bank = id and not ownBankRead and view.clientBankCount(id) or nil
        if bank ~= nil and bank > 0 then
            add(id, { kind = "withdraw", location = "bank", qty = bank })
        end
        local warband = id and not warbandRead and view.clientBankCount(id, true) or nil
        if warband ~= nil and warband > 0 then
            add(id, { kind = "withdraw", location = "warband_bank", qty = warband })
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
--- reagent bank and mailbox (what it bought and has not collected included) plus the
--- account-wide stores, `alts` every other character's. `wanted` is `{ [itemId] = true }`.
--- One walk of the location store.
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
    if entry.coming then
        return BBB.FormatLabel("SHOP_IN_MAIL", "%d in the mail", tonumber(entry.qty) or 0)
    end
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

-- The detail pane's lines for one row at `qty` crafts (`{ text, figure?, reagent? }`):
-- each material held against what `qty` crafts take, its figure for one where priced,
-- and under a short one where else the account holds it. At the stepper's quantity,
-- because "Queue" and "Shop this" act on it.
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
    -- A material's line counts the units the player holds, locked ones included: what is
    -- short is what to fetch or buy.
    local function held(entry) return entry.have + (tonumber(entry.locked) or 0) end
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if entry.need * crafts > held(entry) then
            wanted[entry.itemId] = true
            short = true
        end
    end
    for _, need in ipairs(row.lacks or {}) do
        for _, item in ipairs(need.items) do wanted[item] = true end
        short = true
    end
    local positions = short and bomPositions(self, wanted) or {}
    -- The station and the tools that are not here, first, since the pane gives up its last
    -- lines: one of each, whatever the count, and where the account has one.
    for index, need in ipairs(row.lacks or {}) do
        lines[#lines + 1] = { short = true, itemId = need.itemId, figure = row.lackFigures[index] or nil,
            text = PANE.reagentText(self:CraftReagentName({ itemId = need.itemId }), 0, 1) }
        for _, item in ipairs(need.items) do
            for _, prereq in ipairs(positions[item] or {}) do
                lines[#lines + 1] = { text = self:CraftBomPrereqText(prereq) }
            end
        end
    end
    local parts = {}
    if row.figures and type(row.math) == "table" then
        for _, part in ipairs(row.math.parts or {}) do parts[part.itemId] = part end
    end

    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        local need = entry.need * crafts
        local said, isShort = PANE.reagentText(view.bomReagentName(self, entry), held(entry),
            need)
        local part = parts[entry.itemId]
        lines[#lines + 1] = {
            text = said,
            short = isShort,
            figure = part and part.figure,
            part = part,
            reagent = true,
            itemId = entry.itemId,
        }
        if need > held(entry) then
            for _, prereq in ipairs(positions[entry.itemId] or {}) do
                local counted = entry.banked and prereq.kind == "withdraw"
                    and LOCATIONS.COUNTED[prereq.location]
                local text = not counted and self:CraftBomPrereqText(prereq) or nil
                if text ~= nil then lines[#lines + 1] = { text = text } end
            end
        end
    end
    return lines
end

-- ── The selection, the quantity and the hand-offs ───────────────────────────
-- Session-local and not keyed by a plan sequence: the key is a schematic key.
local bomSelection = { key = nil }

-- The quantity the player is looking at, session-local, reset on every selection change.
-- Queueing is planning, bounded only by `CRAFT_QUEUE_MAX_QTY`; a craft is bounded by the
-- bags (its cast limit), and the line under the stepper says so before the press.
bomCraft = { qty = 1 }

local function queueQtyMax()
    local n = tonumber(BBB.CRAFT_QUEUE_MAX_QTY)
    if n == nil or n ~= n or n < 1 or n ~= math.floor(n) then return 1000 end
    return n
end

-- The count of a recipe the player set none for (`bomCraft.own`): on Retail and WoW Forever, where Queue
-- and Shop this set the queue to the count shown, what the queue holds of it, however that moves; else 1.
function view.followQueue(self, key)
    if BBB.FIRST_OPEN ~= true or bomCraft.own or key == nil or view.bomDraft ~= nil then return end
    local queued = callable(self.CraftQueueQty) and self:CraftQueueQty(key) or 0
    bomCraft.qty = queued > 0 and queued or 1
end

function view.setBomSelected(self, key)
    if bomSelection.key ~= key then
        view.finishRecipeQuantity(true)
        bomCraft.qty, bomCraft.own = 1, nil
        view.followQueue(self, key)
        -- Whether the pane holds its estimate row is this recipe's to say (`view.holdSoldPlace`).
        view.soldAway = nil
    end
    bomSelection.key = key
    -- A recipe another surface asked for stands in the list until another is picked.
    if view.asked ~= key then view.asked = nil end
    return true
end

--- How many casts the materials a craft can draw on allow for `row` (`view.haveFor`),
--- floored at one: the most one Craft press may ask for.
function BBB:CraftBomQtyCeiling(row)
    if type(row) ~= "table" then return 1 end
    local makes = tonumber(row.makes)
    if makes == nil or makes ~= makes or makes < 1 then return 1 end
    return math.floor(makes)
end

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
    bomCraft.qty, bomCraft.own = wanted, true
    return bomCraft.qty
end

function view.recipeEditReason()
    if view.bomDraft == false then return BBB:CraftQueueRefusalText("qty_invalid") end
    return label("SHOP_BUY_DRAFT", "Press Enter to save your changes first.")
end

function view.finishRecipeQuantity(discard)
    local stepper = view.bomStepper
    local box = stepper and stepper.box
    if not call(box, "HasFocus") then return true end
    if discard then
        view.bomDraft = nil
        stepper:SetValue(bomCraft.qty, true)
    elseif view.bomDraft == false then
        return false
    end
    call(box, "ClearFocus")
    return true
end

function view.recipeTyped(box, userInput)
    if userInput == false or not call(box, "HasFocus") or not bomSelection.key then return end
    local n = tonumber(box:GetContents())
    if not n or n ~= math.floor(n) or n < 1 or n > queueQtyMax() then n = false end
    if n == bomCraft.qty then n = nil end
    if n == view.bomDraft then return end
    view.bomDraft = n
    if n ~= nil then standDownLane(BBB, "recipes", "guided", view.recipeEditReason) end
    scheduleRefresh()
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

--- What one press actually makes, said whenever it is less than what was asked:
--- `BBB.CRAFT_MAX_CASTS_PER_CONFIRM` and the bags both bound a confirmation. Where the shipped book
--- times the recipe (WoW Forever), how long the count takes instead (`view.castNote`), and under a
--- minute the count alone, nil for one. The second answer is what a bar without the room says.
function BBB:CraftBomCastText(row, qty)
    local wanted = tonumber(qty) or bomCraft.qty
    if wanted < 1 then wanted = 1 end
    local makes = pressMakes(row, wanted)
    if view.castNote ~= nil then
        local timed, text, short = view.castNote(self, row, math.floor(wanted), makes)
        if timed then return text or view.makeText(wanted), short or view.makeText(wanted) end
    end
    if wanted <= makes then
        return BBB.FormatLabel("CRAFT_BOM_MAKE", "Make %d", math.floor(wanted))
    end
    return BBB.FormatLabel("CRAFT_BOM_MAKE_CAPPED",
        "Make %d · each press makes %d", math.floor(wanted), makes), view.makeText(wanted)
end

-- "Make 15", or nil for a count of one.
function view.makeText(count)
    count = math.floor(tonumber(count) or 1)
    return count > 1 and BBB.FormatLabel("CRAFT_BOM_MAKE", "Make %d", count) or nil
end

-- The local lane's request for one bill-of-materials row, or nil for a row this lane
-- must not offer (an unanswered material list, whose sentence the row already shows). The
-- materials are what the player was shown; the adapter re-reads the row's identity in
-- the click and counts them against its own snapshot. The cast limit is what the bags
-- cover. `qty` defaults to the stepper's value.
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
    view.setBomSelected(self, key)
    view.recipesSaid = nil
    if not view.fromList then view.reveal.recipes = true end
    self:RefreshCraftingSection()
    return true
end

--- Our window on the Recipes tab with the known recipe `key` picked, whatever its list's
--- filters or a search hold back. Answers whether it is on screen there.
function BBB:ShowCraftRecipe(key)
    if not view.recipeKey(key) or not callable(self.ShowUIWindow) or not callable(UI.ShowSection)
        or (callable(UI.SectionHidden) and UI.SectionHidden(SECTION_ID))
        or self:ShowUIWindow() ~= true or UI.ShowSection(SECTION_ID) ~= true then
        return false
    end
    view.learnOn, chooser.line = false, nil
    view.setBomSelected(self, key)
    view.asked, view.recipesSaid, view.reveal.recipes = key, nil, true
    return self:SelectCraftingTab("recipes")
end

--- The selected row, or nil. `rows` is the caller's own reading, so a paint walks the
--- store once.
local function bomSelectedRow(self, rows)
    local key = bomSelection.key
    if key == nil then return nil end
    if type(rows) ~= "table" then rows = self:CraftBomRows() end
    for index = 1, #rows do
        if rows[index].key == key then return rows[index] end
    end
    return nil
end

-- What `crafts` of `row` are short of, as the list API's lines, counted against
-- everything the account holds (a stored stack is fetched, not bought), each tier by the
-- basis the pane priced it with (`memo`, else one on the window's basis).
local function rowShortfall(self, row, crafts, memo)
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
    -- A material the cost made is shopped as what its maker takes (CraftMakeRows).
    local sums = row.figures and row.math or nil
    local made = callable(self.CraftMadeItems) and self:CraftMadeItems(sums) or {}
    for id in pairs(made) do wanted[id] = true end
    local carried, stored = self:CraftCarried(), self:CraftStoredCounts(wanted)
    local rows, covered = { { recipe = mathInput(row), crafts = crafts } }, {}
    if next(made) ~= nil and callable(self.CraftMakeRows) then
        rows, covered = self:CraftMakeRows(rows[1].recipe, crafts, sums, carried, stored)
    end
    if memo == nil and callable(self.CraftQuoteMemo) then
        memo = self:CraftQuoteMemo(view.basis, nil, true)
    end
    local ok, needs = pcall(self.CraftNeeds, self, { rows = rows, carried = carried,
        stored = stored, memo = memo })
    if not ok or type(needs) ~= "table" then return {} end
    local out = {}
    for _, line in ipairs(needs.lines or {}) do
        if (tonumber(line.short) or 0) > 0 and not covered[line.itemId]
            and not covered[line.pricedId or line.itemId] then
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
    return #view.rowLines(self, row, view.bomDraft or bomCraft.qty) > 0
end

--- What `crafts` crafts of `row` alone must buy, `{ itemId, short }` an item: by the queue's own
--- count on Retail and WoW Forever (CraftPlan.lua), else `rowShortfall`'s.
function view.rowLines(self, row, crafts, memo)
    if view.rowPlan == nil then return rowShortfall(self, row, crafts, memo) end
    local plan = view.rowPlan(self, row, crafts, memo)
    return plan ~= nil and plan.lines or {}
end

-- The Classic clients' hand-off: the window turned to Shopping, the lists on show as they were,
-- with the first of `lines` picked that the list holds, else its first line.
function view.openShoppingClassic(self, listId, lines)
    local ok, win = pcall(UI.WindowFrame)
    local turned = ok and type(win) == "table" and callable(win.Select)
        and select(2, pcall(win.Select, win, "shopping", true)) == "shopping"
    for _, list in ipairs(callable(self.ShoppingLocalLists) and self:ShoppingLocalLists() or {}) do
        if list.id == listId and type(list.lines) == "table" and list.lines[1] then
            local keyOf, key = {}, nil
            for _, line in ipairs(list.lines) do
                local id = tonumber(line.itemId)
                if id ~= nil and keyOf[id] == nil then keyOf[id] = line.key end
            end
            for _, short in ipairs(type(lines) == "table" and lines or {}) do
                key = key or keyOf[tonumber(short.itemId) or 0]
            end
            pcall(self.ShoppingSelect, self, key or list.lines[1].key)
        end
    end
    return turned == true
end

-- Shopping where it is shown (our tab at an open auction house, else the window), on the list
-- the crafting menu just wrote and a line of it still to buy: the first of `lines`, the
-- shortfall handed over, in order (Retail and WoW Forever).
local function openShoppingOn(self, listId, lines)
    -- A Shopping section the player hid is neither opened nor has a line picked in it: the
    -- section the press stands in repaints, saying what the press wrote.
    if callable(UI.SectionHidden) and UI.SectionHidden("shopping") then
        if callable(UI.RepaintOpenSection) then pcall(UI.RepaintOpenSection) end
        return false
    end
    local version = callable(self.GetGameVersion) and self:GetGameVersion() or nil
    if version ~= "retail" and version ~= "forever" then
        return view.openShoppingClassic(self, listId, lines)
    end
    if listId ~= nil and callable(self.ShoppingShowList) then
        pcall(self.ShoppingShowList, self, listId, lines)
    end
    return callable(UI.ShowSection) and UI.ShowSection("shopping") == true
end

-- The sentence a shopping hand-off leaves on the tab it was pressed on. `lowered` and `removed`:
-- the lines the press took down with the queue, or off the list.
local function shopSaid(self, listId, added, code, sentence, lowered, removed)
    if listId == nil then
        return sentence or self:CraftQueueRefusalText(code)
            or label("CRAFT_SHOP_FAILED",
                "Your shopping list could not be changed. Type /reload, then try again.")
    end
    local down, gone = tonumber(lowered) or 0, tonumber(removed) or 0
    if down > 0 or gone > 0 then
        return view.loweredSaid(self:CraftShopListName(), tonumber(added) or 0, down, gone)
    end
    if (tonumber(added) or 0) == 0 then
        return BBB.FormatLabel("CRAFT_SHOP_ALREADY",
            "Your list '%s' already has every missing material.", self:CraftShopListName())
    end
    if tonumber(added) == 1 then
        return BBB.FormatLabel("CRAFT_SHOP_ADDED_ONE", "Added %d material to your list '%s'.",
            1, self:CraftShopListName())
    end
    return BBB.FormatLabel("CRAFT_SHOP_ADDED", "Added %d materials to your list '%s'.",
        tonumber(added) or 0, self:CraftShopListName())
end

-- What a press that lowered or took off lines of its own says, with what it added.
function view.loweredSaid(name, added, lowered, removed)
    local said
    if added > 0 and lowered > 0 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_ADDED_LOWERED",
            "Added %d and lowered %d materials on your list '%s'.", added, lowered, name)
    elseif added == 1 then
        said = BBB.FormatLabel("CRAFT_SHOP_ADDED_ONE", "Added %d material to your list '%s'.", 1, name)
    elseif added > 1 then
        said = BBB.FormatLabel("CRAFT_SHOP_ADDED", "Added %d materials to your list '%s'.", added, name)
    elseif lowered == 1 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_LOWERED_ONE", "Lowered 1 material on your list '%s'.", name)
    elseif lowered > 1 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_LOWERED", "Lowered %d materials on your list '%s'.",
            lowered, name)
    elseif removed == 1 then
        return BBB.FormatLabel("CRAFT_LEVEL_SHOP_REMOVED_ONE", "Removed 1 material from your list '%s'.", name)
    else
        return BBB.FormatLabel("CRAFT_LEVEL_SHOP_REMOVED", "Removed %d materials from your list '%s'.",
            removed, name)
    end
    if removed > 0 then
        said = said .. " " .. BBB.FormatLabel("CRAFT_LEVEL_SHOP_REMOVED_MORE", "%s removed.",
            tostring(removed))
    end
    return said
end

--- "Shop this": put what the selected recipe, at the quantity on screen, is short of
--- on the crafting menu's shopping list, then open the Shopping section on it. On Retail
--- and WoW Forever the recipe goes on the player's queue at that count first, and what its crafts take
--- is listed at the whole queue's shortage (`BBB:CraftShopQueue`). It writes the player's
--- own queue and list and nothing else: no auction-house query, no task, no receipt, no
--- hardware event. Answers whether the list holds what is missing.
function BBB:CraftBomShopThis()
    if not view.finishRecipeQuantity() then return false end
    -- Priced as the pane is, so a material its cost made is shopped as its maker's.
    local memo = callable(self.CraftQuoteMemo) and self:CraftQuoteMemo(view.basis, nil, true) or nil
    local rows = self:CraftBomRows(nil, memo)
    local row = bomSelectedRow(self, rows)
    if row == nil then return false end
    local lines = view.rowLines(self, row, bomCraft.qty, memo)
    if #lines == 0 or not callable(self.CraftShopShortfall) then return false end
    local listId, added, sentence, lowered, removed
    if callable(self.CraftShopQueue) then
        local queued, why = view.queueAt(self, row, bomCraft.qty)
        if queued == nil then
            view.recipesSaid = why
            self:RefreshCraftingSection()
            return false
        end
        local short, heldOn
        listId, added, lowered, removed, short, heldOn = self:CraftShopQueue(row.key)
        -- A leveling route's list holds all of it: that list is the one to open.
        if heldOn ~= nil and added + lowered + removed == 0 then
            openShoppingOn(self, heldOn.id, lines)
            view.recipesSaid = view.shopAlready(heldOn.name)
            return true
        end
        lines = short or lines
        -- No list and nothing for one: another craft on the queue makes what this one lacks.
        if listId == nil and type(added) == "number" then
            view.recipesSaid = view.queuedSaid(self, row, bomCraft.qty)
            self:RefreshCraftingSection()
            return true
        end
        -- A refusal's third answer is its sentence.
        if listId == nil then sentence, lowered = lowered, nil end
    else
        listId, added, sentence = self:CraftShopShortfall(lines)
    end
    local said = shopSaid(self, listId, added, added, sentence, lowered, removed)
    view.recipesSaid = said
    if listId == nil then
        self:RefreshCraftingSection()
        return false
    end
    openShoppingOn(self, listId, lines)
    -- After the hand-off: leaving the section drops what it said, and this sentence is
    -- for the player's return.
    view.recipesSaid = said
    return true
end

--- Put `row`'s recipe on the player's own queue at `qty` crafts, under the profession it belongs
--- to. On Retail and WoW Forever that is the count it then holds, however often it is pressed;
--- on the Classic manifests the count is added to what is queued. Answers the count queued, or nil
--- and the refusal's sentence.
function view.queueAt(self, row, qty)
    if not callable(self.CraftQueueAdd) then return nil end
    local key = row.key
    if not tostring(key):match("^[si]:%d+$") then
        return nil, self:CraftQueueRefusalText("recipe_invalid")
    end
    local line = row.line or row.knownLine
    if line == nil and callable(self.CraftKnownLineOf) then line = self:CraftKnownLineOf(key) end
    local queued, code, sentence
    if BBB.FIRST_OPEN == true and self:CraftQueueQty(key) > 0 then
        queued, code, sentence = self:CraftQueueSet(key, qty)
    else
        -- The separate enchanting window's recipe is made by hand there; the name it casts
        -- under lets that cast count the queued row down.
        queued, code, sentence = self:CraftQueueAdd(key, qty, line,
            row.family == "craft" and row.clientName or nil)
    end
    if queued == nil then return nil, sentence or self:CraftQueueRefusalText(code) end
    -- The count shown is the queue's now, and follows it.
    if key == bomSelection.key then bomCraft.own = nil end
    return queued
end

-- "Queued: … It is on the Queue tab."
function view.queuedSaid(self, row, qty)
    return BBB.FormatLabel("CRAFT_QUEUED", "Queued: %s × %d. It is on the Queue tab.",
        self:CraftBomRecipeName(row), qty)
end

--- "Queue": the selected recipe on the player's own queue at the quantity on screen
--- (`view.queueAt`). A local list edit — nothing economic happens, so there is nothing to
--- confirm. Answers the row's quantity, or nil and the refusal's sentence, which the tab
--- shows.
function BBB:CraftBomQueueThis()
    if not view.finishRecipeQuantity() then return nil end
    local rows = self:CraftBomRows()
    local row = bomSelectedRow(self, rows)
    if row == nil then return nil end
    local qty, sentence = view.queueAt(self, row, bomCraft.qty)
    if qty == nil then
        view.recipesSaid = sentence
    else
        view.recipesSaid = view.queuedSaid(self, row, qty)
    end
    self:RefreshCraftingSection()
    return qty, view.recipesSaid
end

-- ── The Recipes tab's To learn view ─────────────────────────────────────────

-- Whether the tab lists the recipes this character could learn: the player's chip, on a
-- client that offers it (the chips stand only there).
function view.learnShown(self)
    return view.learnOn == true and view.learnChips ~= nil and view.chipsFit ~= false
end

--- Show the recipes this character could learn (true) or the ones it knows, and repaint;
--- `all` true widens To learn to every recipe of each profession's book (WoW Forever),
--- false narrows it to the recipes the skill reaches, nil keeps the last choice. A view,
--- never a setting; no selection crosses from Known to To learn or back. Answers false
--- where the client offers no To learn view.
function BBB:SetCraftBomLearn(on, all)
    on = on == true
    if on and view.learnChips == nil then return false end
    view.had, chooser.named = nil, nil
    if view.learnOn ~= on then
        view.learnOn = on
        view.setBomSelected(self, nil)
        view.recipesSaid = nil
    end
    if all ~= nil then view.learnAll = all == true end
    self:RefreshCraftingSection()
    return true
end

--- Open the window on the Recipes tab at profession `line`: on its recipe `key`, its count at one,
--- or with no key on what `line` still has to learn, `all` true on every recipe of its book, with no
--- filter of that view left on. The recipe is listed whatever the tab's search, floor and hidden
--- recipes would leave out, until another is picked. Answers whether the tab came up.
function BBB:OpenCraftRecipes(line, key, all)
    if callable(UI.SectionHidden) and UI.SectionHidden(SECTION_ID) then return false end
    if not (callable(self.ShowUIWindow) and self:ShowUIWindow() == true and callable(UI.ShowSection)
        and UI.ShowSection(SECTION_ID) == true) then
        return false
    end
    if view.bomList ~= nil then call(view.bomList, "ClearSearch") end
    view.learnOn, view.learnAll = key == nil and view.learnChips ~= nil, key == nil and all == true
    if key == nil then view.learnFilter.source, view.learnFilter.bound = nil, false end
    chooser.line = type(line) == "string" and line ~= "" and line or nil
    chooser.named = chooser.line
    view.setBomSelected(self, key)
    view.asked = key
    view.recipesSaid = nil
    view.reveal.recipes = key ~= nil or nil
    return self:SelectCraftingTab("recipes")
end

-- Whether the tab lists every recipe of each profession's book: the All chip, on the client
-- whose book says how each recipe is taught (WoW Forever).
function view.learnAllShown(self)
    return view.learnAll == true and view.learnShown(self) and view.learnBook(self)
end

function view.learnBook(self)
    if not callable(self.CraftLearnBookOffered) then return false end
    local ok, offered = pcall(self.CraftLearnBookOffered, self)
    return ok and offered == true
end

-- The provider's `learn` flag: false on Known, true on To learn, "all" on its All view.
function view.learnFlag(self)
    if not view.learnShown(self) then return false end
    return view.learnAllShown(self) and "all" or true
end

-- "12 recipes", for a title row whose tab says the rest elsewhere.
function view.recipeCount(count)
    if count == 1 then return label("CRAFT_LEARN_FOOTER_ALL_ONE", "1 recipe") end
    return BBB.FormatLabel("CRAFT_LEARN_FOOTER_ALL", "%d recipes", count)
end

--- The To learn view's count on the title row: never money. The All view says how many of
--- the profession in view's recipes the character knows ("Known 45 of 398"), else how many
--- recipes it lists.
function BBB:CraftLearnFooterText(total)
    local count = tonumber(total) or 0
    if view.learnAllShown(self) then
        local line = chooser.narrowsTo() or view.learnOnly
        local counts = line ~= nil and view.learnCounts and view.learnCounts[line] or nil
        if counts ~= nil then
            return BBB.FormatLabel("CRAFT_LEARN_FOOTER_KNOWN", "Known %d of %d", counts.known,
                counts.total)
        end
        return view.recipeCount(count)
    end
    if count == 1 then return label("CRAFT_LEARN_FOOTER_ONE", "1 to learn") end
    return BBB.FormatLabel("CRAFT_LEARN_FOOTER", "%d to learn", count)
end

-- Where one recipe of the All view stands, from its source (CraftLearn.lua's `state`, the
-- skill it is learned at and the character's): `row.learnStanding` its word's name and
-- `row.learnRank` what its Status cell sorts by, what can be had soonest first and known
-- last; `row.band` where it turns yellow and grey.
function view.learnStand(row, source)
    local state, from, skill = source.state, tonumber(source.from), tonumber(source.skill)
    local learn = type(source.learn) == "table" and source.learn or nil
    local standing, rank
    if state == "known" then
        standing, rank = "known", 6
    elseif state == "no_source" or state == "not_at_trainer" or state == "other_side" then
        standing, rank = "none", 5
    elseif from ~= nil and skill ~= nil and from > skill then
        standing, rank = "skill", 3 + from / 1000
    elseif state == "scroll_gated" then
        standing, rank = "gated", 4
    elseif learn ~= nil and learn.kind == "item" and learn.held ~= true then
        standing, rank = "item", 2
    else
        standing, rank = "now", 1
    end
    row.learnState, row.learnStanding, row.learnRank = state, standing, rank
    local yellow, grey = tonumber(source.yellow), tonumber(source.grey)
    row.band = yellow ~= nil and grey ~= nil and { yellow, grey } or nil
end

-- The All view's word for where a recipe stands, for its Status cell.
function view.learnStateWord(row)
    local standing = row.learnStanding
    if standing == "known" then return label("CRAFT_LEARN_STATE_KNOWN", "Known") end
    if standing == "now" then return label("CRAFT_LEARN_STATE_NOW", "Can learn now") end
    if standing == "item" then return label("CRAFT_LEARN_STATE_ITEM", "Needs recipe item") end
    if standing == "skill" then
        return BBB.FormatLabel("CRAFT_LEARN_STATE_SKILL", "Needs skill %d",
            tonumber(row.learnSkill) or 0)
    end
    if standing == "gated" then return label("CRAFT_LEARN_STATE_GATED", "Can't learn yet") end
    if standing == "none" then return label("CRAFT_LEARN_STATE_NONE", "No source") end
    return nil
end

-- Why a recipe of the All view cannot be had, in one clause, for its hover.
function view.learnStateClause(row)
    local state = row.learnState
    if state == "no_source" then
        return label("CRAFT_LEARN_NONE_ITEM", "No recipe item for it is left in the game.")
    elseif state == "not_at_trainer" then
        return label("CRAFT_LEARN_NONE_TRAINER", "Your trainer's list leaves it out.")
    elseif state == "scroll_gated" or state == "other_side" then
        -- The route's own words for what holds it back: a side, or a standing and its faction.
        local why = callable(BBB.CraftLearnGateText) and BBB:CraftLearnGateText(row) or nil
        if why ~= nil or state == "other_side" then return why end
        return label("CRAFT_LEARN_GATED", "Its recipe item has a requirement you do not meet.")
    end
    return nil
end

view.emptyTitle.filtered = function()
    return label("CRAFT_LEARN_EMPTY_FILTERED_TITLE", "Hidden by your filters")
end

-- The To learn view's filters (WoW Forever), each one that only hides: `source` "trainer"
-- or "item" hides the recipes taught the other way, `bound` the ones whose product binds
-- when picked up or whose recipe item does out of reach (`view.itemOutOfReach`). A view, never a
-- setting; their controls stand whenever the view does.
view.learnFilter = { source = nil, bound = false }

--- Set one of the To learn view's filters (`which` "source" or "bound") and repaint.
--- Answers false for a filter or a value it does not take.
function BBB:SetCraftLearnFilter(which, value)
    if which == "source" then
        if value ~= nil and value ~= "trainer" and value ~= "item" then return false end
        view.learnFilter.source = value
    elseif which == "bound" then
        view.learnFilter.bound = value == true
    else
        return false
    end
    self:RefreshCraftingSection()
    return true
end

-- Whether a row's product binds when picked up: the client's item data, asked to load where
-- it is not yet, the paint that follows its arrival reading it again (`resultItemName`).
function view.learnBinds(self, row)
    local item = tonumber(row.outputItemId)
    if item == nil or not callable(self.CraftLearnBindsOnPickup) then return nil end
    local binds = self:CraftLearnBindsOnPickup(item)
    if binds == nil then resultItemName(self, item) end
    return binds
end

-- `rows` less what the view's filters hide, counting it on `view.learnHidden`; on the All
-- view each profession's known and total recipes before any filter on `view.learnCounts`,
-- and `view.learnOnly` the profession where the rows hold one.
function view.learnFiltered(self, rows, all)
    view.learnHidden, view.learnCounts, view.learnOnly = 0, nil, nil
    if all then
        local counts, names = {}, 0
        for _, row in ipairs(rows) do
            local line = row.profession or ""
            local held = counts[line]
            if held == nil then
                held = { known = 0, total = 0 }
                counts[line], names = held, names + 1
                view.learnOnly = line
            end
            held.total = held.total + 1
            if row.learnStanding == "known" then held.known = held.known + 1 end
        end
        view.learnCounts = counts
        if names ~= 1 then view.learnOnly = nil end
    end
    if view.learnFilters == nil or not view.learnBook(self) then return rows end
    rows = view.learnKept(self, rows)
    local source, bound = view.learnFilter.source, view.learnFilter.bound == true
    if source == nil and not bound then return rows end
    local out = {}
    for _, row in ipairs(rows) do
        if (source ~= nil and row.learnTaught ~= source)
            or (bound and (view.learnBinds(self, row) == true or view.itemOutOfReach(self, row))) then
            view.learnHidden = view.learnHidden + 1
        else
            out[#out + 1] = row
        end
    end
    return out
end

-- An empty To learn view's title and line: every row hidden by the view's filters, nothing
-- read to list from (a profession whose recipes were never read leaves its own unlisted), or
-- nothing left to learn.
function view.learnEmpty(self, read, unread)
    local ok, version = false, nil
    if callable(self.GetGameVersion) then ok, version = pcall(self.GetGameVersion, self) end
    local forever = ok and version == "forever"
    if (view.learnHidden or 0) > 0 then return view.emptyTitle.filtered, nil end
    if (view.learnStruck or 0) > 0 then return view.emptyTitle.knownFiltered, nil end
    if (tonumber(read) or 0) == 0 or (tonumber(unread) or 0) > 0 then
        if forever then
            return view.emptyTitle.unread, label("CRAFT_LEARN_EMPTY_UNREAD",
                "Open each profession once to list what you can learn.")
        end
        return view.emptyTitle.unread, label("CRAFT_LEARN_EMPTY_RETAIL",
            "Open a profession window to list its recipes.")
    end
    if forever then
        return view.emptyTitle.learn, label("CRAFT_LEARN_EMPTY",
            "Every recipe your skill reaches is learned.")
    end
    return view.emptyTitle.learn, nil
end

function view.grouped(n)
    local text = ("%.0f"):format(n)
    if not callable(BBB.GroupDigits) then return text end
    local ok, out = pcall(BBB.GroupDigits, text)
    return ok and type(out) == "string" and out or text
end

-- How a To learn row is learned, for its hover: where, and why no cost is known; on the All
-- view also why it cannot be had and where it turns yellow and grey.
function view.learnHow(self, row)
    local out = view.learnHowTaught(self, row)
    if row.learnStanding ~= nil then
        out[#out + 1] = view.learnStateClause(row)
        if row.band ~= nil then
            out[#out + 1] = BBB.FormatLabel("CRAFT_LEARN_BAND", "Yellow at %d · grey at %d",
                row.band[1], row.band[2])
        end
    end
    return out
end

function view.learnHowTaught(self, row)
    local learn = type(row.learn) == "table" and row.learn or nil
    local out = {}
    if learn == nil then return out end
    local missing = row.figures and row.learnFigure == nil
    if learn.kind == "trainer" then
        out[1] = BBB.FormatLabel("CRAFT_LEARN_FROM_TRAINER", "Trainer at %d",
            tonumber(learn.skill) or 0)
        out[#out + 1] = view.heldWhere(row)
        if missing then out[#out + 1] = label("CRAFT_LEARN_NO_FEE", "Fee not seen yet") end
    elseif learn.kind == "item" and tonumber(learn.item) ~= nil then
        out[1] = BBB.FormatLabel("CRAFT_LEARN_FROM_ITEM", "Taught by %s",
            self:CraftReagentName({ itemId = tonumber(learn.item) }))
        local held = callable(self.CraftLearnHeldText) and self:CraftLearnHeldText(row) or nil
        if held ~= nil then
            out[2] = held
        elseif missing then
            out[2] = label("CRAFT_LEARN_NO_PRICE", "No price for it")
        end
    end
    return out
end

-- The product's sold per day estimate for its row (Tooltip.lua SoldPerDayCell), or nil:
-- read off the quote that values the product, which nothing else here reads it from.
-- `named`: it stands beside the tooltip's own term, so it is drawn bare as the tooltip
-- draws it; a cell under the short head keeps its mark.
function view.soldCell(self, row, named)
    if not callable(self.SoldPerDayCell) then return nil end
    local sums = type(row.math) == "table" and row.math or nil
    local figure = sums and (sums.quoteFigure or sums.valueFigure) or nil
    local quote = type(figure) == "table" and figure.quote or nil
    if type(quote) ~= "table" then return nil end
    local ok, text = pcall(self.SoldPerDayCell, self, quote, named == true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The tooltip's own term for the estimate, as a line's label.
function view.soldLabel()
    return UI.OpenOnCapital(label("TOOLTIP_SOLD_PER_DAY", "est. sold per day"))
end

-- A row's estimate on its hover, one line under its others, where its column is away.
function view.soldHover(provider, id, write)
    if call(view.bomList, "ColumnShown", "sold") == true then return end
    -- The row's hover opens on its product's own tooltip, whose price block says the
    -- estimate under the same switches while that tooltip's prices are on.
    local row = provider.rows[id]
    if type(row) == "table" and row.outputItemId ~= nil and callable(BBB.PreferenceUsable)
        and BBB:PreferenceUsable("tooltip") and BBB:Preference("tooltip") == true then
        return
    end
    local cell = provider.cache:Get(id, "sold")
    if type(cell) ~= "string" or cell == "" or type(row) ~= "table" then return end
    local text = view.soldCell(BBB, row, true)
    if text ~= nil then return write:Pair(view.soldLabel(), text) end
    local listed, none = nil, nil
    if view.listedText ~= nil then listed, none = view.listedText(row) end
    if listed ~= nil and not none then write:Text(UI.OpenOnCapital(listed)) end
end

-- ── The Recipes tab's own choices (Retail and WoW Forever) ──────────────────
-- The order the list opens on and the profit floor are the profile's
-- (`db.profile.craftRecipes`, `{ sort = "<key>:<dir>", floor = <copper> }`, written whole and
-- nil once neither is set); the recipes this character hid are its own
-- (`BootyBayBrokerCharDB.craftHidden`, and `craftLearnHidden` for those put away from To learn,
-- each a plain list of recipe keys in the order hidden: the player's word, so never evicted,
-- refused past its cap and nil when empty, an entry this build cannot read kept in place). None is
-- read on any other client.
BBB.CRAFT_HIDDEN_MAX = 200
view.HIDDEN_CEILING = 200
-- The Known view's columns an order may be stored for.
view.SORT_KEYS = { recipe = true, profession = true, short = true, age = true, profit = true,
    cost = true, makes = true, margin = true }
view.emptyTitle.knownFiltered = function()
    return label("CRAFT_BOM_FILTERED_TITLE", "Nothing left to show")
end

function view.recipeChoices(self)
    local db = self.db
    local ok, raw = pcall(function() return db.profile.craftRecipes end)
    if ok and type(raw) == "table" then return raw end
    return nil
end

--- The order the Recipes list opens on: the one the player last pressed, else the most
--- profit first.
function view.storedSort(self)
    local raw = view.recipeChoices(self)
    local sort = raw and raw.sort or nil
    local key, dir = nil, nil
    if type(sort) == "string" and #sort <= 24 then key, dir = sort:match("^(%a+):(%a+)$") end
    if key ~= nil and view.SORT_KEYS[key] and (dir == "asc" or dir == "desc") then
        return { key = key, dir = dir }
    end
    return { key = "profit", dir = "desc" }
end

-- One field of the profile's choices written (nil clears it), the others kept as stored.
function view.saveRecipeChoice(self, field, value)
    local db = self.db
    if type(db) ~= "table" then return false end
    local copy = {}
    local read = pcall(function()
        for key, held in pairs(view.recipeChoices(self) or {}) do copy[key] = held end
    end)
    if not read then return false end
    copy[field] = value
    if next(copy) == nil then copy = nil end
    return (pcall(function() db.profile.craftRecipes = copy end))
end

-- A whole amount of copper up to the game's gold cap, or nil.
function view.wholeCopper(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n > 99999999999 or n % 1 ~= 0 then return nil end
    return n
end

--- The profit floor the Recipes tab leaves rows under off its list, in copper, or nil.
function BBB:CraftBomFloor()
    if BBB.FIRST_OPEN ~= true then return nil end
    local raw = view.recipeChoices(self)
    return raw and view.wholeCopper(raw.floor) or nil
end

--- Set the floor (copper, or nil for none) and repaint. False off Retail and WoW Forever and
--- for an amount that is not one.
function BBB:SetCraftBomFloor(copper)
    if BBB.FIRST_OPEN ~= true then return false end
    if copper ~= nil then
        copper = view.wholeCopper(copper)
        if copper == nil then return false end
    end
    if copper ~= self:CraftBomFloor() and not view.saveRecipeChoice(self, "floor", copper) then
        return false
    end
    self:RefreshCraftingSection()
    return true
end

function view.hiddenCap()
    local cap = BBB.StoredBound(BBB.CRAFT_HIDDEN_MAX, view.HIDDEN_CEILING)
    return math.max(0, math.min(math.floor(cap), view.HIDDEN_CEILING))
end

function view.recipeKey(key)
    return type(key) == "string" and #key <= 12 and key:match("^[si]:%d+$") ~= nil
end

-- A stored list, Known's (`craftHidden`) or the one `field` names: `list`, every entry in order,
-- `set`, the recipe keys this build reads, and `writable`, false where the table holds more than
-- a list this build writes back whole. nil where it cannot be read at all.
function view.hiddenRead(field)
    local db = callable(BBB.CharacterDb) and BBB.CharacterDb() or nil
    local raw = type(db) == "table" and db[field or "craftHidden"] or nil
    local out = { list = {}, set = {}, writable = true }
    if raw == nil then return out end
    if type(raw) ~= "table" then return nil end
    local ok = pcall(function()
        local n, keys = 0, 0
        for _ in pairs(raw) do keys = keys + 1 end
        while n < 2 * view.HIDDEN_CEILING and raw[n + 1] ~= nil do n = n + 1 end
        out.writable = keys == n
        for i = 1, n do
            out.list[i] = raw[i]
            if view.recipeKey(raw[i]) then out.set[raw[i]] = true end
        end
    end)
    if not ok then return nil end
    return out
end

function view.writeHidden(list, field)
    local db = callable(BBB.CharacterDb) and BBB.CharacterDb(#list > 0) or nil
    if type(db) ~= "table" then return #list == 0 end
    local copy = nil
    if #list > 0 then
        copy = {}
        for i = 1, #list do copy[i] = list[i] end
    end
    db[field or "craftHidden"] = copy
    if callable(BBB.CraftOverlayChanged) then BBB:CraftOverlayChanged() end
    return true
end

--- The recipe keys this character hid from the Recipes tab, in the order hidden.
function BBB:CraftBomHidden()
    local out = {}
    local read = BBB.FIRST_OPEN == true and view.hiddenRead() or nil
    for _, key in ipairs(read and read.list or {}) do
        if read.set[key] then out[#out + 1] = key end
    end
    return out
end

-- Why hiding a recipe not yet hidden is refused over `read` (view.hiddenRead), as the locale
-- key and its sentence, or nil where it is taken.
function view.hideRefusal(read)
    if read == nil or not read.writable then
        return "CRAFT_BOM_HIDE_UNREADABLE", label("CRAFT_BOM_HIDE_UNREADABLE",
            "Your hidden recipes could not be read.")
    end
    if #read.list >= view.hiddenCap() then
        return "CRAFT_BOM_HIDE_FULL", label("CRAFT_BOM_HIDE_FULL", "Your hidden list is full.")
    end
    return nil
end

--- Hide one recipe from the Recipes tab's Known list, or put it away on the list of its own
--- `field` names (To learn's, `view.hiddenField`), and repaint: true, or false and why.
function BBB:HideCraftBomRecipe(key, field)
    if BBB.FIRST_OPEN ~= true or not view.recipeKey(key) then return false end
    local read = view.hiddenRead(field)
    local refused, why = view.hideRefusal(read)
    if refused == "CRAFT_BOM_HIDE_UNREADABLE" then return false, why end
    if not read.set[key] then
        if refused ~= nil then return false, why end
        read.list[#read.list + 1] = key
        if not view.writeHidden(read.list, field) then return false end
    end
    if bomSelection.key == key then view.setBomSelected(self, nil) end
    self:RefreshCraftingSection()
    return true
end

--- Put every recipe this character hid from Known (or on the list `field` names) back on the
--- Recipes tab and repaint.
function BBB:ShowCraftBomHidden(field)
    if BBB.FIRST_OPEN ~= true then return false end
    local read = view.hiddenRead(field)
    if read == nil or not read.writable then return false end
    local kept = {}
    for _, key in ipairs(read.list) do
        if not read.set[key] then kept[#kept + 1] = key end
    end
    if #kept ~= #read.list and not view.writeHidden(kept, field) then return false end
    self:RefreshCraftingSection()
    return true
end

-- The Hide press over the selected recipe, and a row's cross; a refusal is the detail's sentence.
function view.hideKey(self, key)
    local done, why = self:HideCraftBomRecipe(key, view.hiddenField(self))
    if not done and why ~= nil then
        view.recipesSaid = why
        self:RefreshCraftingSection()
    end
    return done
end

function view.hideSelected(self) return view.hideKey(self, bomSelection.key) end

-- A Known row's cross, over its cell in the column of crosses: one press hides that row's
-- recipe, as the detail's Hide does; while a hide would be refused it stands greyed, saying
-- why (`whyKey`, `why`: view.hideRefusal). Built once a pooled row.
function view.bindHideCross(row, data, on, whyKey, why)
    local cell = row.cells and row.cells.hide or nil
    -- A pooled cell comes to this column with another column's figure.
    if cell ~= nil then call(cell, "SetUntrusted", nil) end
    local shown = on == true and cell ~= nil and type(data) == "table" and not data.learnRow
    local press = row.bomHide
    if press == nil and shown and not row.bomHideTried then
        row.bomHideTried = true
        press = callable(UI.IconButton) and UI.IconButton(row, { glyph = "close", size = 20,
            glyphSize = 10, tooltipFn = function() return label("CRAFT_BOM_HIDE", "Hide") end,
            onClick = function() view.hideRow(BBB, row) end }) or nil
        -- The hover alone: the row keeps the click and hands it to the press under the
        -- pointer (UI.List's `_cellPress`).
        if press ~= nil and callable(press.SetMouseClickEnabled) then
            call(press, "SetMouseClickEnabled", false)
            call(press, "SetMouseMotionEnabled", true)
            row._cellPress = press
        end
        row.bomHide = press
    end
    if press == nil then return end
    if shown and press.bomCell ~= cell then
        press.bomCell = cell
        call(press, "ClearAllPoints")
        call(press, "SetPoint", "CENTER", cell, "CENTER", 0, 0)
    end
    if shown and callable(press.SetReason) then press:SetReason(whyKey, whyKey ~= nil and why or nil) end
    setShown(press, shown)
end

function view.hideRow(self, row)
    local provider = view.bomProvider
    local id = type(row) == "table" and callable(row.Id) and row:Id() or nil
    local data = id ~= nil and provider ~= nil and provider:RowAtOrdinal(id) or nil
    if type(data) ~= "table" or data.learnRow then return false end
    return view.hideKey(self, data.key)
end

-- A Known reading less the recipes this character hid, those whose profit per craft is under the
-- floor, where the paint priced them, and, while the tick asks for it, those that cannot be made
-- now, with what a merchant always has (`view.merchantCovers`) counted as had; `view.recipeUnder`,
-- `view.recipeHidden` and `view.hiddenNames` say what the first two held
-- back, `view.makeableCount` how many can be made. Hides only: no row's figure moves. The To
-- learn view and every other client keep their rows.
function view.recipeFilters(self, rows)
    view.recipeUnder, view.recipeHidden, view.hiddenNames = 0, 0, nil
    if BBB.FIRST_OPEN ~= true or view.learnShown(self) then return rows end
    local read = view.hiddenRead()
    local set = read and read.set or {}
    local floor = self:CraftBomFloor()
    local out, names, only, sold = {}, {}, view.onlyMakeable(), {}
    view.makeableCount = 0
    for _, row in ipairs(rows) do
        local makeable = (tonumber(row.makes) or 0) > 0 or view.merchantCovers(self, row, sold)
        if row.key == view.asked then
            if makeable then view.makeableCount = view.makeableCount + 1 end
            out[#out + 1] = row
        elseif set[row.key] then
            view.recipeHidden = view.recipeHidden + 1
            names[#names + 1] = self:CraftBomRecipeName(row)
        elseif floor ~= nil and row.figures and type(row.profit) == "number"
            and row.profit < floor then
            view.recipeUnder = view.recipeUnder + 1
        else
            if makeable then view.makeableCount = view.makeableCount + 1 end
            if makeable or not only then out[#out + 1] = row end
        end
    end
    if #names > 0 then
        table.sort(names)
        view.hiddenNames = table.concat(names, "\n")
    end
    return out
end

-- What the search reads past the recipe's and profession's names: the names of what it makes,
-- of the recipe item a To learn row is taught by and of each material, from names the client
-- already gave (a name still loading adds nothing). Retail and WoW Forever only.
function view.findText(self, row)
    if BBB.FIRST_OPEN ~= true or type(row) ~= "table" then return nil end
    local names = {}
    local function add(itemId, name)
        if type(name) ~= "string" or name == "" then
            name = tonumber(itemId) ~= nil and resultItemName(self, tonumber(itemId)) or nil
        end
        if type(name) == "string" and name ~= "" then names[#names + 1] = name end
    end
    add(row.outputItemId)
    local learn = type(row.learn) == "table" and row.learn or nil
    if learn ~= nil and learn.kind == "item" then add(learn.item) end
    for _, reagent in ipairs(row.reagents or {}) do add(reagent.itemId, reagent.name) end
    if #names == 0 then return nil end
    return table.concat(names, "\n")
end

-- When a known recipe's cooldown ends, by the one answer its row, the hover and the press go by
-- (BBB:CraftCooling): "Ready in" the time left in the client's own units, or "Ready" where one was
-- read running and is over. The open window is asked about this recipe first, so one begun since it
-- was walked counts. nil for a recipe with none read, a To learn row and every other client.
function view.cooldownText(self, row)
    local spell = type(row) == "table" and tonumber(row.spellId) or nil
    if BBB.FIRST_OPEN ~= true or spell == nil or row.learnRow then return nil end
    local now = callable(self.ServerNow) and tonumber(self:ServerNow()) or nil
    if now == nil then return nil end
    local key, seen, stored = "s:" .. spell, nil, nil
    if callable(self.CraftRecipeCooldown) then
        local ok, answer = pcall(self.CraftRecipeCooldown, self, spell)
        if ok then seen = answer end
    end
    local left = callable(self.CraftCooling) and self:CraftCooling(key) or nil
    local at = left ~= nil and now + left or nil
    if at == nil and callable(self.CooldownReady) and self:CooldownReady(key) then at = now end
    if at == nil and callable(self.ProfessionCooldowns) then
        local ok, ready = pcall(self.ProfessionCooldowns, self)
        stored = ok and type(ready) == "table" and tonumber(ready[spell]) or nil
    end
    -- One read running here or for the app, and over since.
    if at == nil and ((type(seen) == "number" and seen <= now)
        or (stored ~= nil and (seen == false or stored <= now))) then
        at = now
    end
    if at == nil then return nil end
    if at <= now then return label("CRAFT_COOLDOWN_READY", "Ready") end
    local span = BBB.AgeSpanText(math.max(60, at - now), { units = 2 })
    if span == nil then return nil end
    return BBB.FormatLabel("CRAFT_COOLDOWN_IN", "Ready in %s", span)
end

-- The selected known recipe's cooldown, on the detail's next free figure line, which
-- `panel.cooldownLine` holds while it says it.
function view.paintCooldownLine(self, panel, row, slot)
    local text = view.cooldownText(self, row)
    local line = panel.figures[(tonumber(slot) or 0) + 1]
    panel.cooldownLine = text ~= nil and line or nil
    if text == nil or line == nil then return end
    if line.name then line.name:SetUntrusted(label("CRAFT_COOLDOWN", "Cooldown")) end
    if line.value then line.value:SetUntrusted(nil) end
    if line.source then line.source:SetUntrusted(text) end
    setShown(line.line, true)
end

-- The detail's material lines under `figureLines` others (`view.standLines`). Where its tab cannot
-- hold them all, the Cooldown line gives way first: the row and the press say as much, and nothing
-- else says a material.
function view.standMaterials(panel, figureLines)
    local pane, wanted = view.panes and view.panes.recipes or nil, 0
    for index = 1, #panel.lines do
        local text = call(panel.lines[index], "GetText")
        if type(text) == "string" and text ~= "" then wanted = wanted + 1 end
    end
    local cap = materialLineCap(pane, figureLines, DETAIL.ROWS, DETAIL.LINE_HEIGHT)
    local line, fewer = panel.cooldownLine, panel.fewer or 0
    if line ~= nil then
        local room = cap >= wanted
        setShown(line.line, room and fewer == 0)
        if not room or fewer > 0 then
            cap = materialLineCap(pane, figureLines - 1, DETAIL.ROWS, DETAIL.LINE_HEIGHT)
            -- It stood as the tab was measured, so its room is one line the materials keep.
            if room then fewer = fewer - 1 end
        end
    end
    view.standLines(panel, panel.lines, panel.lineRows, cap, fewer)
end

-- The detail's Hide, at its heading's right end over a recipe the player may hide (`view.hideable`,
-- Retail and WoW Forever), at the window's hit floor and centred on the heading.
function view.buildHidePress(panel)
    local head = type(panel) == "table" and panel.head or nil
    if BBB.FIRST_OPEN ~= true or head == nil then return nil end
    local press = UI.Button(view.hitSlot({ line = head }), { kind = "ghost", fit = true,
        height = view.hitFloor(), key = "CRAFT_BOM_HIDE", fallback = "Hide",
        point = { "RIGHT", head, "RIGHT", 0, 0 }, onClick = function() view.hideSelected(BBB) end })
    if press == nil then return nil end
    panel.hide = press
    call(press, "FitWidth")
    setShown(press, false)
    return press
end

-- Stand the Hide over such a recipe, and the heading's name and hover end where it starts.
function view.paintHidePress(panel, row)
    local press = type(panel) == "table" and panel.hide or nil
    if press == nil then return end
    local shown = row ~= nil and view.hideable(row)
    setShown(press, shown)
    local edge = shown and press or nil
    if panel.headEdge == edge then return end
    panel.headEdge = edge
    if panel.headHover ~= nil then
        call(panel.headHover, "ClearAllPoints")
        call(panel.headHover, "SetPoint", "TOPLEFT", panel.head, "TOPLEFT", 0, 0)
        if edge ~= nil then
            -- To the heading's own foot: the Hide stands taller than the heading.
            call(panel.headHover, "SetPoint", "BOTTOMRIGHT", edge, "LEFT",
                -view.space("sm", 4), -PANE.TITLE_HEIGHT / 2)
        else
            call(panel.headHover, "SetPoint", "BOTTOMRIGHT", panel.head, "BOTTOMRIGHT", 0, 0)
        end
    end
    PANE.anchorTitle(panel, panel.titleInset or 0)
end

-- ── The Recipes tab's provider ──────────────────────────────────────────────
-- The providers' contract: it owns the rows and memoizes every display string.
local BOM_MONEY = { profit = true, cost = true, learn = true }

local function makeBomProvider()
    -- The cache also holds the words the search reads past the two named columns
    -- (`view.findText`), under a key no column draws.
    local keys = { { key = "find" } }
    for _, column in ipairs(BOM_COLUMNS) do keys[#keys + 1] = column end
    local provider = {
        columns = BOM_COLUMNS,
        cache = UI.RowCache(keys),
        rows = {},
        index = {},
        money = {},
    }
    if BBB.FIRST_OPEN == true then
        provider.firstSort = BOM_COLUMNS.firstSort
        provider.defaultSort = view.storedSort(BBB)
    end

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
                elseif key == "learn" and self.rows[id].learnFavor ~= nil then
                    cell:SetUntrusted(self.rows[id].learnFavor)
                elseif BOM_MONEY[key] then
                    bindMoney(cell, money and money[key])
                elseif BOM_COLUMNS[c].cell == "item" then
                    view.bindItem(cell, self.rows[id].outputItemId, cache:Get(id, key))
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
        view.bindHideCross(row, self.rows[id], self.hideOn, self.hideWhyKey, self.hideWhy)
    end

    -- The row's hover says everything a recipe is short of: where its column gave way to
    -- the figures and the age that dates them, and where the cell named the first only.
    function provider:hoverLines(id, _, write)
        local list = view.bomList
        local row = self.rows[id]
        if list == nil or type(row) ~= "table" then return end
        view.ageHover(row, write)
        if row.learnRow then
            -- A figure's age, where the All view had no room for its column.
            local age = row.figures and row.ageSaid == nil and row.ageText or nil
            if age ~= nil and call(list, "ColumnShown", "age") ~= true and call(list, "ColumnShown", "profit") == true then
                write:Text(UI.OpenOnCapital(age))
            end
            -- The All view's word, where the player put its Status column away.
            if row.learnStanding ~= nil and call(list, "ColumnShown", "short") ~= true then
                local word = view.learnStateWord(row)
                if word ~= nil then write:Text(word) end
            end
            for _, line in ipairs(view.learnHow(BBB, row)) do write:Text(UI.OpenOnCapital(line)) end
            if view.stationHover ~= nil then
                view.stationHover(BBB, row, write)
                view.saleHover(BBB, row, write, call(list, "ColumnShown", "sold") == true)
            end
            local said = view.learnSaid(row)
            if said ~= nil then write:Text(said) end
            view.soldHover(self, id, write)
            return
        end
        local text = self.cache:Get(id, "short")
        local whole = (tonumber(row.short) or 0) + (row.lacking or 0) > 1
            and BBB:CraftBomShortText(row) or nil
        local said = whole or text
        if call(list, "ColumnShown", "short") ~= false and (whole == nil or whole == text) then
            said = nil
        end
        if type(said) == "string" and said ~= "" then write:Text(UI.OpenOnCapital(said)) end
        if BBB.FIRST_OPEN == true and row.figures and row.cost ~= nil and call(list, "ColumnShown", "cost") ~= true then
            write:Pair(label("CRAFT_COL_COST", "Cost each"), BBB:FormatMoneyIcons(row.cost))
        end
        if view.saleHover ~= nil then
            view.saleHover(BBB, row, write, call(list, "ColumnShown", "sold") == true)
        end
        if callable(BBB.CraftOverviewHover) then
            BBB:CraftOverviewHover(row, call(list, "ColumnShown", "margin") == true, write)
        end
        view.soldHover(self, id, write)
        view.lockHover(BBB, row, write)
    end

    -- Money sorts by its copper, a count by its number.
    local function sortValue(i, key)
        if BOM_MONEY[key] then
            local held = provider.money[i] and provider.money[i][key]
            return type(held) == "number" and held or nil
        end
        -- The All view's Status cell sorts by where each recipe stands.
        local row = provider.rows[i]
        -- Negated: the column's first press, most first, lists what can be had soonest.
        if key == "short" and type(row) == "table" and row.learnRank ~= nil then
            return -row.learnRank
        end
        return COUNT_SORT.counts[key](row)
    end

    function provider:sort(key, dir)
        if BOM_COLUMNS.unsorted[key] then return false end
        if key == "payback" and view.paybackSort ~= nil then
            return self.cache:SortIndex(self.index, key, dir ~= "desc", function(i)
                return view.paybackSort(provider.rows[i], dir == "desc")
            end)
        end
        local special = BOM_MONEY[key] or COUNT_SORT.counts[key] ~= nil
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            special and sortValue or nil)
    end

    -- The search reads the recipe's name and its profession's, so typing a
    -- profession narrows the list to it as the chooser does; on Retail and WoW Forever also
    -- the names of what the recipe makes and uses.
    local searchColumns = BBB.FIRST_OPEN == true and { "recipe", "profession", "find" }
        or { "recipe", "profession" }

    -- A search the player changed repaints the section, so the overview band reads the rows
    -- the list then shows (`view.bomShown`); a repaint's own re-issue of the same text does not.
    function provider:setFilter(text)
        local done = self.cache:FilterIndex(self.index, #self.rows, searchColumns, text)
        local typed = type(text) == "string" and text or ""
        if done and self.searched ~= nil and self.searched ~= typed then scheduleRefresh() end
        self.searched = typed
        return done
    end

    function provider:Fill(rows, owner)
        self.rows = rows or {}
        self.money = {}
        local cache = self.cache
        cache:InvalidateAll()
        local figures = false
        local flags = { sold = false, learn = view.learnFlag(owner), costed = false }
        self.hideOn = BBB.FIRST_OPEN == true and not flags.learn
        self.hideWhyKey, self.hideWhy = nil, nil
        if self.hideOn then self.hideWhyKey, self.hideWhy = view.hideRefusal(view.hiddenRead()) end
        local widest, paybackWidest = "", ""
        view.marginSample = nil
        local counted = view.someSold ~= nil and not view.someSold(owner, self.rows)
        for i = 1, #self.rows do
            local row = self.rows[i]
            memoCell(cache, i, "recipe", view.safeName(owner:CraftBomRecipeName(row)))
            memoCell(cache, i, "profession", row.profession)
            memoCell(cache, i, "makes", row.makes)
            memoCell(cache, i, "short", row.learnStanding ~= nil and view.learnStateWord(row)
                or owner:CraftBomShortText(row, true))
            memoCell(cache, i, "find", view.findText(owner, row))
            if row.figures then
                -- `false` is "this paint prices things, and not this": the muted mark.
                self.money[i] = { profit = row.profit or false, cost = row.cost or false }
                if row.learnRow then
                    self.money[i].learn = row.learnCost or false
                    flags.costed = flags.costed or row.learnFigure ~= nil
                    local payback = owner:CraftLearnPaybackText(row)
                    memoCell(cache, i, "payback", payback)
                    if type(payback) == "string" and #payback > #paybackWidest then
                        paybackWidest = payback
                    end
                    local age, said = view.learnAge(owner, row)
                    memoCell(cache, i, "age", age)
                    row.ageSaid = said
                else
                    local age, said = owner:CraftRowAgeText(row)
                    memoCell(cache, i, "age", age)
                    row.ageSaid = said
                end
                local sold
                if view.sellsCell ~= nil then
                    sold = view.sellsCell(owner, row, counted)
                else
                    sold = view.soldCell(owner, row)
                end
                if sold ~= nil then
                    memoCell(cache, i, "sold", sold)
                    if counted and not flags.learn then
                        flags.counted = true
                    else
                        flags.sold = counted and "listed" or true
                    end
                    if #sold > #widest then widest = sold end
                end
                local margin = callable(owner.CraftOverviewMarginCell)
                    and owner:CraftOverviewMarginCell(row) or nil
                if margin ~= nil then
                    memoCell(cache, i, "margin", margin)
                    flags.margin = true
                    if #margin > #(view.marginSample or "") then view.marginSample = margin end
                end
                figures = true
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        view.soldSample, view.paybackSample = widest, paybackWidest
        self.soldSets, self.marginSets, self.besides, self.fullKeys = nil, nil, nil, nil
        local several = #owner:CraftBomProfessions(self.rows) > 1
        self.several, self.flags = several, flags
        self.declared = view.bomColumnsFor(several, false, flags.sold, flags.learn, flags.costed, nil,
            flags.margin)
        self.crossedSet = self.hideOn and view.bomColumnsFor(several, false, flags.sold, flags.learn,
            flags.costed, true, flags.margin) or nil
        -- What `view.layRank` lays each rank's set from, once it is asked.
        self.fill = { figures = figures, count = #self.rows }
        self.laid, self.ranked = nil, nil
        self.laid = view.layRank(self, self.declared)
        self.columns = view.bomFit(self, view.laidWidth(view.bomList))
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
-- Every region is cleared on deselection (the frame walk reads hidden regions too). One
-- measured stack: title, one craft's four money lines with source and age, the materials
-- at the stepper's quantity, where a short one is held, and the last press's sentence;
-- lines capped by the tab's height.

-- The four money lines, in the order the pane shows them; the cut's carries the rate.
-- The money is ONE craft's whatever the stepper says, so the labels say so at every
-- quantity, and the verdict for the whole quantity is a line of its own.
local FIGURE_TEXT = {
    cost = function() return label("CRAFT_FIGURE_COST", "Cost per craft") end,
    value = function() return label("CRAFT_FIGURE_VALUE", "Sells for") end,
    profitOne = function() return label("CRAFT_FIGURE_PROFIT_ONE", "Profit per craft") end,
    lossOne = function() return label("CRAFT_FIGURE_LOSS_ONE", "Loss per craft") end,
    profitMany = function(crafts)
        return BBB.FormatLabel("CRAFT_FIGURE_PROFIT_MANY", "Profit for %d", crafts)
    end,
    lossMany = function(crafts)
        return BBB.FormatLabel("CRAFT_FIGURE_LOSS_MANY", "Loss for %d", crafts)
    end,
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
    PANE.buildHead(panel, host, stack)

    -- The four money lines. Handles on the panel too, so the derived frame walk
    -- reaches them: the fence follows non-underscore keys.
    panel.figures = {}
    -- One more than the money lines, for the estimate where its column is away, one for
    -- where a trainer stands on a client that can say it (`view.paintWhere`), one for a
    -- To learn row's recipe item press where the book teaches by item (`view.paintLearnShop`),
    -- and on Retail and WoW Forever one for a recipe's cooldown (`view.paintCooldownLine`), one
    -- for the press that clears its typed prices (`view.paintTypedRow`) and one for who else
    -- knows a To learn row's recipe (`view.paintKnownBy`).
    for index = 1, DETAIL.FIGURE_ROWS + (callable(BBB.TrainerPlace) and 2 or 1)
        + (view.learnBook(BBB) and 1 or 0) + (BBB.FIRST_OPEN == true and 3 or 0) do
        local row = figureLine(host, PANE.MONEY_HEIGHT, PANE.NAME_WIDTH)
        row.sourceHover = PANE.lineHover(row.line, row.source)
        panel.figures[index] = row
        panel["figureLine" .. index] = row.line
        panel["figureName" .. index] = row.name
        panel["figureValue" .. index] = row.value
        panel["figureSource" .. index] = row.source
        stack:Add(row.line, { height = PANE.MONEY_HEIGHT })
        setShown(row.line, false)
    end
    panel.where = view.buildWhere(host)

    -- The material and prerequisite lines. A line's text is the `lines[i]` label the
    -- suites read; a material line also carries its unit figure and that figure's
    -- source beside it.
    panel.lines = {}
    panel.lineRows = {}
    for index = 1, DETAIL.ROWS do
        local row = figureLine(host, DETAIL.LINE_HEIGHT, PANE.NAME_WIDTH)
        row.hover = PANE.lineHover(row.line, row.name)
        row.flip = view.buildFlip(row)
        panel["lineFlip" .. index] = row.flip
        panel.lineRows[index] = row
        panel.lines[index] = row.name
        panel["line" .. index] = row.name
        panel["lineRow" .. index] = row.line
        panel["lineValue" .. index] = row.value
        panel["lineSource" .. index] = row.source
        stack:Add(row.line, { height = DETAIL.LINE_HEIGHT })
    end
    view.buildTypes(panel, host)

    -- The quantity, Queue and Shop this live on the tab's action bar beside Craft
    -- (buildSection hangs `qtyStepper`, `qtyDown`, `qtyUp`, `qtyValue`, `queue`, `shop`
    -- and `casts` on this panel).

    -- The one sentence the tab's last press left, or why no figure is shown. Pinned
    -- across from the start so its first sentence is measured at its width.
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
        figureLines = figureLines + view.fitWhere(self.where) + view.learnShopRows()
            + view.typedRows()
        view.standMaterials(self, figureLines)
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
        shop:SetReason("CRAFT_RECIPE_SHOP_NONE", "select a recipe with missing materials.")
    end
    if queue ~= nil then
        queue:SetKey("CRAFT_RECIPE_QUEUE", "Queue")
        queue:SetReason("CRAFT_RECIPE_QUEUE_NONE", "select a recipe to queue it.")
    end
end

-- Every region the detail can leave a value in, CLEARED; the press is the caller's.
local function clearBomRegions(panel)
    panel.soldLine, panel.cooldownLine = nil, nil
    view.hideWhere(panel)
    view.hideLearnShop()
    if panel.title then panel.title:SetUntrusted(nil) end
    PANE.headItem(panel, nil)
    for index = 1, #panel.figures do clearFigureLine(panel.figures[index]) end
    for index = 1, #panel.lineRows do
        local row = panel.lineRows[index]
        PANE.hoverItem(row.hover, nil)
        view.paintFlip(row, nil, nil)
        if row.name then row.name:SetUntrusted(nil) end
        if row.value then row.value:SetUntrusted(nil) end
        if row.source then row.source:SetUntrusted(nil) end
    end
    view.hideTypes(panel)
    greyRecipePresses()
    view.recipesCast, view.recipesShort = nil, nil
    if panel.said then panel.said:SetUntrusted(nil) end
end

local function clearBomDetail()
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return end
    clearBomRegions(panel)
    view.finishRecipeQuantity(true)
    view.bomDraft = nil
    if view.bomStepper and view.bomStepper.box then view.bomStepper.box:SetContents("") end
    -- The affordance loses its context (a button over a cleared pane could commit a row
    -- the player cannot see) and its line says what the greyed presses say. A press in
    -- flight is left alone.
    if disarmLane(BBB, "recipes") then
        setLocalCraftReason(view.bomBar, BBB:CraftBomCaption("CRAFT_NONE"))
    end
end

-- Write one figure line: its name, its figure in `tone` (nil: the plain text colour),
-- and the words naming the figure's source, with `forms` the shorter ones its line may
-- step down to (`view.sourceForms`). A nil copper clears the line.
local function paintFigureLine(row, name, copper, source, tone, forms)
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
    row.sourceForms = forms
    setShown(row.line, true)
    return true
end

-- A figure's source words in this section, led by its basis where the paint asked the
-- other one (the profession window's own rule): the min buyout of an item with no market
-- value or with a newer scan of the player's, or the reverse. Never a merchant's or a trainer's, never off Retail and WoW Forever.
-- `always`: led by it whatever was asked, for what the product sells for.
function view.basisLed(figure, words, always)
    local asked = view.basis
    if BBB.FIRST_OPEN ~= true or type(figure) ~= "table" or (asked == nil and not always)
        or (figure.basis ~= "buyout" and figure.basis ~= "market")
        or (figure.basis == asked and not always) then
        return words
    end
    local word = figure.basis == "market" and label("SHOP_MARKET_VALUE", "Market value")
        or label("SHOP_LOWEST_BUYOUT", "Min buyout")
    if words == nil then return word end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", word, words)
end

-- The shorter words a detail's source steps down to where its line cannot hold the whole
-- sentence (`PANE.fitSource`): its lead over the list's short age, then that short age
-- alone, which is what the list's Age cell says. `lead` is "oldest" (a sum's oldest
-- price), "each" (one unit's), "value" (what the product sells for) or nil (the figure's own,
-- led by its basis where it is not the one asked).
function view.sourceForms(self, whole, figure, lead)
    -- Retail and WoW Forever only: the Classic manifests keep the whole sentence.
    if BBB.FIRST_OPEN ~= true or whole == nil or type(figure) ~= "table" then return nil end
    local short = shortAgeText(self, figure)
    if short == nil then return nil end
    local led = view.basisLed(figure, short, lead == "value")
    if lead == "oldest" and not BBB.CraftFigureShipped(figure) then
        led = BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", short)
    elseif lead == "each" then
        led = BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s", led)
    end
    return { whole, led, short }
end

--- A figure's source and age in this section's details and bars: on Retail and WoW Forever a
--- delivered price's is its bare age (`view.figureWords`, CraftRows.lua).
function view.figureText(self, figure)
    if view.figureWords ~= nil then return view.figureWords(self, figure) end
    return self:CraftFigureText(figure, true)
end

--- "oldest price: …" for the oldest figure behind `sums`, in those words.
function view.oldestText(self, sums)
    return (self:CraftOldestText(sums, true, nil, view.figureWords))
end

--- A material's unit figure's words in this section: "each", then its basis where the paint
--- asked the other one, its source and age.
function view.sectionEachText(self, figure)
    local text = view.basisLed(figure, view.figureText(self, figure))
    if text == nil then return label("CRAFT_FIGURE_EACH_BARE", "each") end
    return BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s", text)
end

--- A material's unit figure's words: "each", then its source and age.
function view.eachText(self, figure)
    local text = self:CraftFigureText(figure, true)
    if text == nil then return label("CRAFT_FIGURE_EACH_BARE", "each") end
    return BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s", text)
end

--- The figure a material line's words speak of: a part's switch says made or bought already, so
--- beside it a made part's are the oldest price's behind it. Else the line's own.
function view.saidFigure(row, part, figure)
    if view.flips(row, part) and figure.basis == "made" then return figure.from end
    return figure
end

-- Whether `part` of the selected `row` can be counted made or bought, and so has the switch.
function view.flips(row, part)
    return BBB.FIRST_OPEN == true and type(part) == "table" and part.flip == true
        and type(row) == "table" and tostring(row.key):match("^[si]:%d+$") ~= nil
end

-- A press with no words of its own over a line's figure or words stands at the window's hit
-- floor, centred on the line, while the line keeps its height and every word stays where it
-- is: it hangs in a band of that height over the line (`view.hitSlot`), a sibling of the
-- line that draws nothing, takes no mouse and shows and hides with it. Lines stand 20 apart,
-- so two lines' bands meet and never overlap.
function view.hitFloor()
    return tonumber(UI.WINDOW_HIT_TARGET) or 20
end

-- `row.line`'s band, built once; the line itself where the client cannot build one.
function view.hitSlot(row)
    if row.hitSlot ~= nil then return row.hitSlot end
    local line = row.line
    local host = call(line, "GetParent")
    local slot = host ~= nil and UI.Frame(host, {}) or nil
    if slot == nil then
        row.hitSlot = line
        return line
    end
    local rise = math.max(0, (view.hitFloor() - (tonumber(call(line, "GetHeight")) or 0)) / 2)
    call(slot, "SetPoint", "TOPLEFT", line, "TOPLEFT", 0, rise)
    call(slot, "SetPoint", "BOTTOMRIGHT", line, "BOTTOMRIGHT", 0, -rise)
    local function follow() setShown(slot, call(line, "IsShown") == true) end
    call(line, "HookScript", "OnShow", follow)
    call(line, "HookScript", "OnHide", follow)
    -- Shown with its host while its line stays hidden, it puts itself away.
    call(slot, "HookScript", "OnShow", follow)
    follow()
    row.hitSlot = slot
    return slot
end

-- `press` across `words` at the hit floor, centred on them.
function view.overWords(press, words)
    call(press, "ClearAllPoints")
    call(press, "SetPoint", "LEFT", words, "LEFT", 0, 0)
    call(press, "SetPoint", "RIGHT", words, "RIGHT", 0, 0)
    call(press, "SetHeight", view.hitFloor())
end

-- A material line's switch between made and bought, on Retail and WoW Forever: the word and a
-- small arrow before the line's other words, a click counting the part the other way. Over a part
-- that can only be made it is no switch: a greyed press with no word of its own over the line's
-- words, whose hover says so.
function view.buildFlip(row)
    if BBB.FIRST_OPEN ~= true or row.source == nil then return nil end
    local flip = UI.Button(view.hitSlot(row), { kind = "ghost", border = false, size = "sm",
        font = "small", textColor = "text.mid", justify = "LEFT", captionLeft = 0,
        captionRight = view.FLIP_ARROW - view.space("md", 8),
        onClick = function(button) view.flipPart(button) end })
    if flip == nil then return nil end
    flip.arrow = callable(UI.Glyph) and UI.Glyph(flip, "chevronDown", { size = view.FLIP_ARROW,
        token = "text.mid", point = { "RIGHT", flip, "RIGHT", 0, 0 } }) or nil
    flip._hintFn = function() return view.flipBody(BBB, flip) end
    setShown(flip, false)
    return flip
end
view.FLIP_ARROW = 12
view.flipWords = {
    made = function() return label("CRAFT_FIGURE_MADE", "made") end,
    bought = function() return label("CRAFT_FIGURE_BOUGHT", "bought") end,
}

-- The switch on `line` for `part` of the selected `row` (nil puts it away).
function view.paintFlip(line, row, part)
    local flip = line and line.flip
    if flip == nil then return end
    local made = type(part) == "table" and part.made ~= nil and type(row) == "table"
    local switch = made and view.flips(row, part)
    flip._flip = made and { key = row.key, itemId = part.itemId, part = part } or nil
    flip._switch = switch
    flip:SetWords(switch and view.flipWords[part.way == "made" and "made" or "bought"] or nil)
    if made then flip:SetUIEnabled(switch) end
    setShown(flip.arrow, switch)
    setShown(flip, made)
end

-- What a line's switch takes before its words, its gap included; 0 where it has none.
function view.flipWidth(row)
    local flip = row.flip
    if flip == nil or not flip._switch or not callable(UI.TextWidth) then return 0 end
    local words = UI.TextWidth(flip.caption, 0) or 0
    return math.ceil(words + (callable(UI.FaceRoom) and UI.FaceRoom(words) or 0)) + view.FLIP_ARROW
        + view.space("md", 8)
end

-- Lay a line's switch at `left` on the line, or its wordless press over the line's words; answers
-- what the switch takes.
function view.layFlip(row, left)
    local flip, taken = row.flip, view.flipWidth(row)
    if flip == nil then return 0 end
    if taken == 0 then
        view.overWords(flip, row.source)
        return 0
    end
    call(flip, "ClearAllPoints")
    call(flip, "SetPoint", "LEFT", row.line, "LEFT", left, 0)
    call(flip, "SetWidth", taken - view.space("md", 8))
    call(flip, "SetHeight", view.hitFloor())
    return taken
end

-- The press: the other way for this material, for the rest of the session, and every
-- figure painted again under it.
function view.flipPart(button)
    local held = button and button._flip
    local part = type(held) == "table" and held.part or nil
    if type(part) ~= "table" or part.flip ~= true or not callable(BBB.CraftSetMakeChoice) then
        return
    end
    if BBB:CraftSetMakeChoice(held.key, held.itemId, part.way == "made" and "buy" or "make") then
        BBB:RefreshCraftingSection()
        -- The profession window's figures for the recipe follow at once.
        if callable(BBB.CraftOverlayRepaint) then BBB:CraftOverlayRepaint() end
        if callable(UI.RefreshTooltip) then UI.RefreshTooltip(button) end
    end
end

-- The flip's hover: how the line's figure is made, whether the other way is cheaper, and
-- the other way's figure with its source and age.
function view.flipBody(self, button)
    local held = button and button._flip
    local part = type(held) == "table" and held.part or nil
    if type(part) ~= "table" or part.made == nil then return nil end
    local said = {}
    if part.way == "made" then
        said[1] = label("CRAFT_MAKE_TIP_MADE",
            "Counted as made. \"Shop this\" lists its materials.")
    end
    if part.flip ~= true then return said[1] end
    if part.way ~= part.cheaper then
        said[#said + 1] = label("CRAFT_MAKE_TIP_DEARER", "The other way is cheaper.")
    end
    local other = part.way == "made" and part.bought or part.made
    local money = callable(self.FormatMoneyIcons) and self:FormatMoneyIcons(other.copper)
        or tostring(other.copper)
    local words = view.figureText(self, other.basis == "made" and other.from or other)
        or label("TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN", "age unknown")
    if part.way == "made" then
        said[#said + 1] = BBB.FormatLabel("CRAFT_MAKE_TIP_TO_BUY",
            "Click to count it bought: %s each, %s.", money, words)
    else
        said[#said + 1] = BBB.FormatLabel("CRAFT_MAKE_TIP_TO_MAKE",
            "Click to count it made: %s each, %s.", money, words)
    end
    return table.concat(said, " ")
end

-- ── Prices the player types (Retail and WoW Forever) ────────────────────────
-- On a known recipe's pane each material's figure and the product's can be typed over: a
-- press with no word of its own over the line's figure opens one shared money box there,
-- Enter keeps what it holds (an empty box clears that price) and leaving the box keeps
-- nothing. A typed price is that recipe's alone, on this character (CraftQueue.lua's
-- `craftTyped`), and "Clear typed prices" clears all of the recipe's. `view.typeEdit` is the
-- price being typed: `{ key, which, start, had }`.

function view.buildTypes(panel, host)
    if BBB.FIRST_OPEN ~= true then return end
    for index = 1, #panel.figures do
        local row = panel.figures[index]
        row.type = view.buildTypePress(row)
        panel["figureType" .. index] = row.type
    end
    for index = 1, #panel.lineRows do
        local row = panel.lineRows[index]
        row.type = view.buildTypePress(row)
        panel["lineType" .. index] = row.type
    end
    if callable(UI.MoneyInput) then
        local box = UI.MoneyInput(host, { width = 110, height = PANE.MONEY_HEIGHT,
            onEnter = function() view.typeCommit(BBB) end,
            onMode = function() scheduleRefresh() end })
        if box ~= nil then
            call(box.echo, "Hide")
            box.echo = nil
            if box.placeholder ~= nil then box.placeholder:Clear() end
            call(box, "HookScript", "OnEditFocusLost", function() view.typeCancel() end)
            setShown(box, false)
            panel.typeBox, view.typeBox = box, box
        end
    end
    local clear = UI.Frame(host, { height = PANE.MONEY_HEIGHT + 2 })
    if clear ~= nil then
        clear.press = UI.Button(clear, { kind = "ghost", size = "sm", font = "small", fit = true,
            key = "CRAFT_TYPED_CLEAR", fallback = "Clear typed prices",
            point = { "RIGHT", clear, "RIGHT", 0, 0 },
            onClick = function() view.clearTyped(BBB) end })
        setShown(clear, false)
        panel.typedClear, view.typedClear = clear, clear
    end
    panel.outlets = view.buildOutlets(host)
end

-- A line's press over its figure, which opens the box there.
function view.buildTypePress(row)
    if row.value == nil then return nil end
    local press = UI.Button(view.hitSlot(row), { kind = "ghost", border = false, size = "sm",
        onClick = function(button) view.typeOpen(BBB, button) end })
    if press == nil then return nil end
    view.overWords(press, row.value)
    -- Over the line's item hover, which an unpriced material's name stretches under it.
    call(press, "SetFrameLevel", (tonumber(call(row.line, "GetFrameLevel")) or 1) + 2)
    press._hintFn = function()
        return label("CRAFT_TYPED_HINT", "Click to type your own price for one.")
    end
    setShown(press, false)
    return press
end

-- Put the presses away at the start of every paint; the box stays only while the player
-- types into the selected recipe's line.
function view.hideTypes(panel)
    view.hideTypeList(panel.figures)
    view.hideTypeList(panel.lineRows)
    view.typedShown = false
    if view.typedClear ~= nil then setShown(view.typedClear, false) end
    view.outletsRow = nil
    if panel.outlets ~= nil then setShown(panel.outlets, false) end
    local edit, box = view.typeEdit, view.typeBox
    if box ~= nil and not (edit ~= nil and edit.key == bomSelection.key
        and call(box, "HasFocus") == true) then
        view.typeEdit = nil
        setShown(box, false)
    end
end

function view.hideTypeList(list)
    for index = 1, #(list or {}) do
        local press = list[index].type
        if press ~= nil then
            if press._priceEdit ~= nil then press._priceEdit.key = nil end
            setShown(press, false)
        end
    end
end

-- Offer a press over the product's figure and each material's on a known recipe's pane.
function view.paintTypes(self, panel, row, entries)
    if BBB.FIRST_OPEN ~= true or row.learnRow or not row.figures or type(row.math) ~= "table"
        or not callable(self.CraftTyped) or not tostring(row.key):match("^[si]:%d+$") then
        return
    end
    local key = row.key
    local function offer(line, which, figure)
        local press = line and line.type
        if press == nil then return end
        local typed = self:CraftTyped(key, which)
        local held = press._priceEdit or {}
        held.key, held.which, held.had, held.line = key, which, typed ~= nil, line
        held.start = typed or (type(figure) == "table" and figure.copper or nil)
        press._priceEdit = held
        setShown(press, true)
    end
    -- A product that can never be listed has no auction price to type.
    if not row.math.noOutput and row.outputItemId ~= nil and row.math.never ~= true then
        -- A line counting the vendor shows no auction figure to start from.
        offer(panel.figures._valueLine, "product",
            row.math.sale ~= "vendor" and row.math.valueFigure or nil)
    end
    for index = 1, #panel.lineRows do
        local entry = entries[index]
        if entry ~= nil and entry.reagent and entry.part ~= nil then
            offer(panel.lineRows[index], entry.itemId, entry.part.figure)
        end
    end
end

function view.typeOpen(self, button)
    local held = button and button._priceEdit
    local box = view.typeBox
    if type(held) ~= "table" or held.key == nil or box == nil or held.line == nil then return end
    view.typeEdit = { key = held.key, which = held.which, start = held.start, had = held.had }
    call(box, "ClearAllPoints")
    call(box, "SetPoint", "LEFT", held.line.value, "LEFT", 0, 0)
    call(box, "SetFrameLevel", (tonumber(call(held.line.line, "GetFrameLevel")) or 1) + 10)
    box:SetCopper(held.start)
    setShown(box, true)
    call(box, "SetFocus")
end

-- Enter: what the box holds becomes the recipe's price for that line, an empty box clears
-- it, and an amount the box cannot read or that changes nothing writes nothing.
function view.typeCommit(self)
    local edit, box = view.typeEdit, view.typeBox
    view.typeEdit = nil
    if box ~= nil then setShown(box, false) end
    if type(edit) ~= "table" or box == nil then return end
    local copper = box:GetCopper()
    if box:IsValid() == true and (edit.had or (copper ~= nil and copper ~= edit.start)) then
        local ok, _, sentence = self:CraftSetTyped(edit.key, edit.which, copper)
        if not ok then view.recipesSaid = sentence end
    end
    self:RefreshCraftingSection()
end

function view.typeCancel()
    if view.typeEdit == nil then return end
    view.typeEdit = nil
    if view.typeBox ~= nil then setShown(view.typeBox, false) end
end

-- "Clear typed prices", on the first free figure row, over a known recipe with a typed price.
function view.paintTypedRow(self, panel, row)
    local frame = view.typedClear
    if frame == nil or row.learnRow or not row.figures or not callable(self.CraftTypedCount)
        or self:CraftTypedCount(row.key) < 1 then
        return
    end
    local line = nil
    for index = 1, #panel.figures do
        if call(panel.figures[index].line, "IsShown") ~= true then
            line = panel.figures[index]
            break
        end
    end
    if line == nil then return end
    setShown(line.line, true)
    call(frame, "SetParent", line.line)
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPLEFT", line.line, "TOPLEFT", 0, 1)
    call(frame, "SetPoint", "BOTTOMRIGHT", line.line, "BOTTOMRIGHT", 0, -1)
    if frame.press and callable(frame.press.FitWidth) then frame.press:FitWidth() end
    view.typedShown = true
    setShown(frame, true)
end

function view.typedRows()
    return view.typedShown == true and 1 or 0
end

function view.clearTyped(self)
    local key = bomSelection.key
    if key == nil or not callable(self.CraftClearTyped) then return false end
    view.typeCancel()
    local cleared = self:CraftClearTyped(key)
    self:RefreshCraftingSection()
    return cleared
end

-- ── Where the product sells, on the verdict's hover (Retail and WoW Forever) ─
-- The pane's profit line answers the pointer with each way the product could be sold, one
-- craft's profit each, the one the figures count marked; on WoW Forever also the profit an
-- hour of crafting. No price is read here: every figure is the row's own math.

function view.buildOutlets(host)
    if not callable(UI.AttachTooltip) then return nil end
    local frame = UI.Frame(host, {})
    if frame == nil then return nil end
    call(frame, "EnableMouse", true)
    call(frame, "SetMouseClickEnabled", false)
    UI.AttachTooltip(frame, { bodyFn = function() return view.outletsBody(BBB) end })
    setShown(frame, false)
    return frame
end

function view.paintOutlets(self, panel, row)
    local frame = panel.outlets
    local line = panel.figures._profitLine
    local sums = row.figures and type(row.math) == "table" and row.math or nil
    if frame == nil or line == nil or sums == nil or sums.sale == nil then return end
    view.outletsRow = row
    call(frame, "ClearAllPoints")
    call(frame, "SetAllPoints", line.line)
    call(frame, "SetFrameLevel", (tonumber(call(line.line, "GetFrameLevel")) or 1) + 5)
    setShown(frame, true)
end

function view.signedMoney(self, copper)
    local text = callable(self.FormatMoneyIcons) and self:FormatMoneyIcons(math.abs(copper)) or nil
    if type(text) ~= "string" then text = tostring(math.abs(copper)) end
    return copper < 0 and ("-" .. text) or text
end

function view.outletsBody(self)
    local row = view.outletsRow
    local sums = type(row) == "table" and type(row.math) == "table" and row.math or nil
    if sums == nil then return nil end
    local said = {}
    local function mark(text, outlet)
        if sums.sale ~= outlet then return text end
        return BBB.FormatLabel("CRAFT_OUTLET_COUNTED", "%s · counted", text)
    end
    if sums.auctionProfit ~= nil then
        said[#said + 1] = mark(BBB.FormatLabel("CRAFT_OUTLET_AUCTION", "At auction after the cut: %s",
            view.signedMoney(self, sums.auctionProfit)), "auction")
    end
    if sums.vendorProfit ~= nil then
        said[#said + 1] = mark(BBB.FormatLabel("CRAFT_OUTLET_VENDOR", "To a vendor: %s",
            view.signedMoney(self, sums.vendorProfit)), "vendor")
    end
    if sums.faceProfit ~= nil then
        said[#said + 1] = BBB.FormatLabel("CRAFT_OUTLET_FACE", "Face to face, no cut: %s",
            view.signedMoney(self, sums.faceProfit))
    end
    local hour = view.perHourText(self, row)
    if hour ~= nil then said[#said + 1] = hour end
    if #said == 0 then return nil end
    -- The profit line's own hover is under this one: its oldest price is said here too.
    local oldest = view.oldestText(self, sums)
    if oldest ~= nil then said[#said + 1] = oldest end
    return table.concat(said, "\n")
end

-- On WoW Forever, the counted profit an hour of crafting at the shipped book's cast time for
-- the recipe, rounded as every farm figure is (BBB.FarmRound); nil on a loss, for a recipe
-- the book does not hold, and on every other client.
function view.perHourText(self, row)
    local sums = type(row) == "table" and type(row.math) == "table" and row.math or nil
    local profit = sums and tonumber(sums.profit) or nil
    if profit == nil or profit <= 0 or not callable(BBB.FarmRound) or not callable(self.CraftSeconds)
        or not callable(self.CraftLearnBookOffered) or self:CraftLearnBookOffered() ~= true then
        return nil
    end
    local cast = self:CraftSeconds(row.recipeKey or row.key, sums)
    if cast == nil then return nil end
    local shown = BBB.FarmRound(profit * 3600 / cast)
    local coins = shown ~= nil and callable(self.FormatMoneyIcons) and self:FormatMoneyIcons(shown)
        or nil
    if type(coins) ~= "string" then return nil end
    coins = coins:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    coins = coins:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "")
    return BBB.FormatLabel("CRAFT_OUTLET_PER_HOUR", "About %s an hour of crafting", coins)
end

-- How many of the selected known recipe's product the character carries, beside the
-- stepper (`view.recipesHeld`, set by each paint); nil for none.
function view.heldNote()
    local n = view.recipesHeld
    if type(n) ~= "number" or n < 1 then return nil end
    return BBB.FormatLabel("CRAFT_BOM_CARRIED", "%d in bags", n)
end

--- This file's own figure lines, detail metrics and helpers, for a section of another
--- file that draws a pane like this one's (WoW Forever's Leveling), so its detail matches
--- the Recipes detail and a change to one moves both. `container` holds the hidden probe
--- `badgeWidth` measures on where this section was never built; `repaint` is the
--- caller's own. Built here, past every helper it names.
function BBB:CraftPaneKit(container, sectionId, repaint)
    if view.badgeProbe == nil and type(container) == "table" then
        view.badgeProbe = UI.Label(container, { font = "body", hideOnRefusal = false })
        call(view.badgeProbe, "Hide")
    end
    return {
        container = container, sectionId = sectionId,
        PANE = PANE, DETAIL = DETAIL,
        figureLine = figureLine, paintFigureLine = paintFigureLine,
        clearFigureLine = clearFigureLine, pinAcross = pinAcross, setShown = setShown,
        bindMoney = bindMoney, memoCell = memoCell, bindItem = view.bindItem,
        safeName = view.safeName, listColumns = view.listColumns,
        badgeWidth = view.badgeWidth, eachText = view.eachText,
        followBar = view.followBar, holdPaneForm = view.holdPaneForm,
        paneForm = view.paneForm, openShoppingOn = openShoppingOn, shopSaid = shopSaid,
        repaint = repaint,
    }
end

--- The source-and-age words for the oldest figure behind a sum ("oldest price: …"), with
--- `still` and `bare` as `BBB:CraftFigureText` takes them, or by `words(self, figure)` where given.
--- Also answers the words alone and that figure's stamp, for a surface comparing two figures' ages
--- (the overlay block).
function BBB:CraftOldestText(sums, still, bare, words)
    local figure, text = oldestFigure(sums), nil
    if figure ~= nil and words ~= nil then
        text = words(self, figure)
    elseif figure ~= nil then
        text = self:CraftFigureText(figure, still, bare)
    end
    if text == nil then return nil end
    -- A merchant's list price was read on no day: a sum of those alone names him, never an oldest.
    if BBB.CraftFigureShipped(figure) then return text, text end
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
    local function put(name, copper, source, tone, forms)
        if slot >= #rows then return end
        if paintFigureLine(rows[slot + 1], name, copper, source, tone, forms) then
            slot = slot + 1
        end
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
            PANE.hoverItem(line.sourceHover, itemId)
        end
        if line.value then
            line.value:SetCopper(nil)
            PANE.tone(line.value, nil)
        end
        setShown(line.line, true)
        slot = slot + 1
    end
    local count = math.floor(tonumber(crafts) or 1)
    local costName = FIGURE_TEXT.cost()
    if sums.cost ~= nil then
        local bought = { parts = sums.parts }
        local words = view.oldestText(self, bought)
        put(costName, sums.cost, words, nil,
            view.sourceForms(self, words, oldestFigure(bought), "oldest"))
    elseif sums.missing ~= nil then
        putMissing(costName, sums.missing)
    end
    local made = tonumber(sums.outputQty) or 1
    local valueName = made > 1 and FIGURE_TEXT.valueMany(made) or FIGURE_TEXT.value()
    -- Which lines hold the product's figure and the verdict, for the Recipes pane's presses
    -- and hover over them.
    rows._valueLine, rows._profitLine = nil, nil
    local before = slot
    if sums.sale == "vendor" then
        -- What a vendor pays has no source to date and no cut.
        put(valueName, sums.vendor, label("CRAFT_FIGURE_TO_VENDOR", "to a vendor"), nil)
    elseif sums.value ~= nil then
        local words = view.basisLed(sums.valueFigure, view.figureText(self, sums.valueFigure), true)
        local listed, none = nil, nil
        if view.listedText ~= nil then listed, none = view.listedText(row) end
        if none then words = words ~= nil and words .. BBB.JoinSeparator() .. listed or listed end
        put(valueName, sums.value, words, nil, view.sourceForms(self, words, sums.valueFigure, "value"))
        put(self:CraftCutRateLabel(sums.cutBps), sums.cut, nil)
    elseif not sums.noOutput and tonumber(row.outputItemId) ~= nil then
        putMissing(valueName, tonumber(row.outputItemId))
    end
    if slot > before then rows._valueLine = rows[before + 1] end
    before = slot
    if sums.profit ~= nil then
        -- The verdict in its state's hue, as the profession-window overlay draws it: a
        -- loss under "Loss" in the danger hue, a profit in the ok hue.
        local negative = sums.profit < 0
        local each = negative and -sums.profit or sums.profit
        local oldest = view.oldestText(self, sums)
        local forms = view.sourceForms(self, oldest, oldestFigure(sums), "oldest")
        put(negative and FIGURE_TEXT.lossOne() or FIGURE_TEXT.profitOne(), each, oldest,
            negative and "danger" or "ok", forms)
        if slot > before then rows._profitLine = rows[before + 1] end
        -- What the quantity counted for comes to, so nobody multiplies in their head: the
        -- stations and the tools still to get taken off once, and not said while one has no price.
        local owed, paid = 0, nil
        if view.sumsWithLacks ~= nil and not row.learnRow then owed, paid = view.sumsWithLacks(self, row, count) end
        if owed ~= nil and owed > 0 then
            local total = sums.profit * count - owed
            local words = view.oldestText(self, paid)
            put(total < 0 and FIGURE_TEXT.lossMany(count) or FIGURE_TEXT.profitMany(count),
                math.abs(total), words, total < 0 and "danger" or "ok",
                view.sourceForms(self, words, oldestFigure(paid), "oldest"))
        elseif count > 1 and owed ~= nil then
            put(negative and FIGURE_TEXT.lossMany(count) or FIGURE_TEXT.profitMany(count),
                each * count, oldest, negative and "danger" or "ok", forms)
        end
    end
    return slot
end

-- A To learn row's cost line, in the figure row after the craft's own: the trainer's fee
-- or the recipe item, its figure and that figure's source and age, or why none stands.
function view.paintLearnLine(self, rows, row, slot)
    slot = tonumber(slot) or 0
    local learn = type(row.learn) == "table" and row.learn or nil
    local line = rows[slot + 1]
    if learn == nil or line == nil then return slot end
    if not row.figures then return view.paintLearnShop(self, rows, row, slot) end
    local item = learn.kind == "item" and tonumber(learn.item) or nil
    local name = item and self:CraftReagentName({ itemId = item })
        or label("CRAFT_LEARN_TRAINER_FEE", "Trainer fee")
    local figure = row.learnFigure
    if type(figure) == "table" then
        local copper, dated = figure.copper, figure
        if figure.basis == "favor" then name, copper, dated = self:CraftLearnFavorLine(figure) end
        local words = view.basisLed(dated, view.figureText(self, dated))
        paintFigureLine(line, name, copper, words, nil, view.sourceForms(self, words, dated))
    else
        if line.name then line.name:SetUntrusted(name) end
        if line.value then
            line.value:SetCopper(nil)
            PANE.tone(line.value, nil)
        end
        if line.source then
            line.source:SetUntrusted(item and label("TOOLTIP_VARIANT_UNPRICED", "no price")
                or label("CRAFT_LEARN_UNSEEN", "not seen yet"))
        end
        setShown(line.line, true)
    end
    PANE.hoverItem(line.sourceHover, item)
    return view.paintLearnShop(self, rows, row, slot + 1)
end

-- ── A To learn row's recipe item at the auction house ──────────────────────
-- A row taught by a recipe item the house can list, neither carried nor known, offers one
-- press on the figure row under its cost line: the item onto the crafting menu's own list and, at
-- an open house, the Shopping section opened on it and that section's own search of it.
-- It buys nothing. `view.learnShop` holds the frame, the row it stands for (`key`), the
-- figure row it is laid over and the sentence its last press left.
view.learnShop = {}

-- The Merchant's Favor `row`'s recipe costs past what this character holds, where that is what it
-- costs and the Favor tab is there to earn it on, or nil.
function view.learnFavorMissing(self, row)
    local figure = type(row) == "table" and row.learnRow and row.learnFigure or nil
    if type(figure) ~= "table" or figure.basis ~= "favor" or not callable(self.FavorGet) then return nil end
    local missing = figure.favor - (self:FavorHeld() or 0)
    return missing > 0 and missing or nil
end

-- The recipe item `row` offers to shop for, or nil.
function view.learnShopItem(self, row)
    if type(row) ~= "table" or not row.learnRow or row.learnStanding == "known" then return nil end
    local learn = type(row.learn) == "table" and row.learn or nil
    if learn == nil or learn.kind ~= "item" or learn.held == true or learn.bop == true then
        return nil
    end
    local item = tonumber(learn.item)
    if item == nil or item < 1 or item % 1 ~= 0 then return nil end
    if callable(self.CraftLearnBindsOnPickup) and self:CraftLearnBindsOnPickup(item) == true then
        return nil
    end
    return item
end

-- The press and the sentence beside it, laid over a figure row a unit taller on each side.
function view.buildLearnShop(host)
    local frame = UI.Frame(host, { height = PANE.MONEY_HEIGHT + 2 })
    if frame == nil then return nil end
    frame.press = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "CRAFT_LEARN_SHOP", fallback = "Shop recipe",
        point = { "RIGHT", frame, "RIGHT", 0, 0 }, onClick = function() view.learnShopPress(BBB) end })
    -- On WoW Forever, Watch's own list takes the item too, for Watch to find on its Start.
    if view.watchOffered(BBB) then
        frame.watch = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
            key = "CRAFT_LEARN_WATCH", fallback = "Watch",
            point = { "RIGHT", frame.press or frame, frame.press and "LEFT" or "RIGHT",
                -PANE.COLUMN_GAP, 0 },
            onClick = function() view.learnWatchPress(BBB) end })
    end
    local left = frame.watch or frame.press
    frame.text = UI.Label(frame, { font = "small", color = "text.mid",
        point = { { "LEFT", frame, "LEFT", 0, 0 },
            { "RIGHT", left or frame, left and "LEFT" or "RIGHT", -PANE.COLUMN_GAP, 0 } } })
    setShown(frame, false)
    return frame
end

-- The press for `row` on the figure row after `slot`: answers the next free slot.
function view.paintLearnShop(self, rows, row, slot)
    local held = view.learnShop
    local item, favor = view.learnShopItem(self, row), view.learnFavorMissing(self, row)
    local line = rows[slot + 1]
    if (item == nil and favor == nil) or line == nil then return slot end
    if held.key ~= row.key then held.key, held.said = row.key, nil end
    if held.frame == nil then
        held.frame = view.buildLearnShop(call(line.line, "GetParent") or line.line)
        if held.frame == nil then return slot end
        -- A handle on the detail, so the frame walk reaches it.
        if view.bomDetail ~= nil then view.bomDetail.learnShop = held.frame end
    end
    local frame = held.frame
    setShown(line.line, true)
    if held.line ~= line then
        held.line = line
        call(frame, "SetParent", line.line)
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", line.line, "TOPLEFT", 0, 1)
        call(frame, "SetPoint", "BOTTOMRIGHT", line.line, "BOTTOMRIGHT", 0, -1)
    end
    if frame.text then frame.text:SetUntrusted(held.said) end
    if frame.press and favor ~= nil then
        frame.press:SetKey("CRAFT_LEARN_GET_FAVOR", "Get Favor")
    elseif frame.press then
        frame.press:SetKey("CRAFT_LEARN_SHOP", "Shop recipe")
    end
    if frame.watch then setShown(frame.watch, item ~= nil) end
    if frame.press and callable(frame.press.FitWidth) then frame.press:FitWidth() end
    if frame.watch and callable(frame.watch.FitWidth) then frame.watch:FitWidth() end
    held.shown = true
    setShown(frame, true)
    return slot + 1
end

-- Put away at the start of every paint; its sentence goes only with its selection.
function view.hideLearnShop()
    local held = view.learnShop
    if held.key ~= nil and held.key ~= bomSelection.key then held.key, held.said = nil, nil end
    held.shown = false
    if held.frame ~= nil then setShown(held.frame, false) end
end

-- The figure rows the press stands for, for the detail's line count.
function view.learnShopRows()
    return view.learnShop.shown == true and 1 or 0
end

-- Whether the auction house is known to be shut: true, false, or nil where the reading fails.
function view.houseShut(self)
    if not callable(self.AHReady) then return nil end
    local ok, _, why = pcall(self.AHReady, self, "buy", true)
    if not ok then return nil end
    return why == "ah_closed"
end

--- The To learn row's press: its recipe item onto the crafting menu's shopping list (once: an
--- item the list already holds is not added again) and, unless the auction house is shut, Shopping
--- opened on its line, which reads it there. Writes the player's own list and nothing else; no
--- purchase. Answers whether the line stands on the list. For a recipe that costs Merchant's Favor
--- this character lacks, the Favor tab in its place, on the crate to earn it with.
function view.learnShopPress(self)
    local held = view.learnShop
    local provider = view.bomProvider
    local row = held.key ~= nil and provider ~= nil and provider:RowFor(held.key) or nil
    local favor = view.learnFavorMissing(self, row)
    if favor ~= nil then return self:FavorGet(favor) end
    local item = view.learnShopItem(self, row)
    if item == nil or not callable(self.CraftShopShortfall) then return false end
    -- Read again at the press: a recipe item that reached the bags since is not shopped for.
    local carried = callable(self.CraftCarried) and self:CraftCarried() or nil
    local byId = type(carried) == "table" and carried.byId or nil
    if type(byId) == "table" and (tonumber(byId[item]) or 0) > 0 then
        held.said = label("CRAFT_LEARN_HELD", "In your bags")
        self:RefreshCraftingSection()
        return false
    end
    local lines = { { itemId = item, short = 1 } }
    local listId, added, sentence = self:CraftShopShortfall(lines)
    if listId == nil then
        held.said = shopSaid(self, nil, nil, added, sentence)
        self:RefreshCraftingSection()
        return false
    end
    local name, list = self:CraftReagentName({ itemId = item }), self:CraftShopListName()
    if (tonumber(added) or 0) > 0 then
        held.said = BBB.FormatLabel("CRAFT_LEARN_SHOP_ADDED", "Added %s to your list '%s'.", name, list)
    else
        held.said = BBB.FormatLabel("CRAFT_LEARN_SHOP_ALREADY", "Your list '%s' already has %s.",
            list, name)
    end
    -- With the auction house shut there is nothing to search: the list on screen stays.
    if view.houseShut(self) then
        self:RefreshCraftingSection()
        return true
    end
    openShoppingOn(self, listId, lines)
    return true
end

-- Whether Watch's list takes items here: WoW Forever, where Watch loads.
function view.watchOffered(self)
    return callable(self.ShoppingWatchAdd) and callable(self.WatchState)
end

-- Whether Watch's list already holds `item` as an item, no version named.
function view.watchListed(self, item)
    if not callable(self.ShoppingLocalWatchList) then return false end
    local ok, list = pcall(self.ShoppingLocalWatchList, self)
    if not ok or type(list) ~= "table" or type(list.lines) ~= "table" then return false end
    for _, line in ipairs(list.lines) do
        if type(line) == "table" and tonumber(line.itemId) == item and line.suffix == nil then
            return true
        end
    end
    return false
end

--- The To learn row's Watch press: its recipe item onto Watch's own list with no max price,
--- through the call Watch's finder makes (BBB:ShoppingWatchAdd), once. It searches nothing:
--- Watch looks for it on the player's own Start. Answers whether the item stands on the list.
function view.learnWatchPress(self)
    local held = view.learnShop
    local provider = view.bomProvider
    local row = held.key ~= nil and provider ~= nil and provider:RowFor(held.key) or nil
    local item = view.learnShopItem(self, row)
    if item == nil or not view.watchOffered(self) then return false end
    local name = self:CraftReagentName({ itemId = item })
    local listed = view.watchListed(self, item)
    if listed then
        held.said = BBB.FormatLabel("CRAFT_LEARN_WATCH_ALREADY", "Watch's list already has %s.", name)
    else
        local ok, key, code = pcall(self.ShoppingWatchAdd, self, item)
        listed = ok and key ~= nil
        if listed then
            held.said = BBB.FormatLabel("CRAFT_LEARN_WATCH_ADDED", "Added %s to Watch's list.", name)
        else
            held.said = ok and callable(self.WatchRefusalText) and self:WatchRefusalText(code) or nil
        end
    end
    self:RefreshCraftingSection()
    return listed
end

-- ── Where a trainer's recipe is taught (FerrymanLink.lua, WoW Forever) ────────
-- The selected To learn row's trainer, asked once a selection through BBB:TrainerPlace and
-- held on `view.where` (`key` the row's, `place`, `forms` its words, `refused` the clause
-- a refused trip left), drawn on the figure row under the row's cost line with the press
-- that hands the trip on. A client without the lookup builds none of it.
view.where = {}

function view.takePlace(profession)
    local held = view.where
    local ok, place = pcall(BBB.LearnPlace, BBB, profession, held.key)
    held.place = ok and type(place) == "table" and place or nil
    held.forms = nil
    if held.place ~= nil and callable(BBB.PlaceWhereText) then
        held.forms = { BBB:PlaceWhereText(held.place, 1), BBB:PlaceWhereText(held.place, 2),
            BBB:PlaceWhereText(held.place, 3) }
    end
    -- Whether a trip can be handed over: Ferryman may answer where with no Go to take one.
    held.travel = held.place ~= nil and callable(BBB.TravelOffered) and BBB:TravelOffered() == true
end

-- The held place's words for `row`'s hover, only where its lookup already answered.
function view.heldWhere(row)
    local held = view.where
    if held.key == nil or held.key ~= row.key or held.forms == nil then return nil end
    return held.forms[1]
end

-- The press: where again, from where the player now stands, then the trip.
function view.travelWhere()
    local held = view.where
    if held.key == nil or not callable(BBB.TrainerPlace) then return end
    view.takePlace(held.profession)
    held.refused = nil
    local taken = nil
    if held.place ~= nil and held.travel and callable(BBB.TravelTo) then
        taken = BBB:TravelTo(held.place, held.place.name)
    end
    -- nil: no trip offered after all, which is no refusal.
    if taken == nil then held.travel = false end
    if taken == false then
        local theme = UI.Theme
        local ok, warn = false, nil
        if type(theme) == "table" and callable(theme.state) then ok, warn = pcall(theme.state, "warn") end
        local said = callable(BBB.TravelRefusedText) and BBB:TravelRefusedText() or ""
        held.refused = (ok and type(warn) == "table" and warn.glyphText or "!") .. " " .. said
    end
    BBB:RefreshCraftingSection()
end

-- The words and the press, laid over a figure row a unit taller on each side so the press
-- stands at a control's height.
function view.buildWhere(host)
    if not callable(BBB.TrainerPlace) then return nil end
    local frame = UI.Frame(host, { height = PANE.MONEY_HEIGHT + 2 })
    if frame == nil then return nil end
    frame.press = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "TRAVEL_GO", fallback = "Directions",
        point = { "RIGHT", frame, "RIGHT", 0, 0 }, onClick = function() view.travelWhere() end })
    frame.text = UI.Label(frame, { font = "body", color = "text.mid",
        point = { { "LEFT", frame, "LEFT", 0, 0 },
            { "RIGHT", frame.press or frame, frame.press and "LEFT" or "RIGHT", -PANE.COLUMN_GAP, 0 } } })
    setShown(frame, false)
    return frame
end

-- Put away at the start of every paint. The held place goes only with its selection, so a
-- repaint, a delivery or another tab asks nothing, and selecting the row again asks once.
function view.hideWhere(panel)
    local held = view.where
    if held.key ~= nil and held.key ~= bomSelection.key then held.key = nil end
    local where = panel and panel.where
    if where ~= nil then
        where.on = false
        setShown(where, false)
    end
end

-- The where line for the selected `row` on the figure row after `slot`: answers the next
-- free slot.
function view.paintWhere(self, panel, row, slot)
    local held, where = view.where, panel.where
    local learn = row.learnRow and type(row.learn) == "table" and row.learn or nil
    if where == nil or learn == nil or learn.kind ~= "trainer" or not callable(self.TrainerPlace) then
        held.key = nil
        return slot
    end
    if held.key ~= row.key then
        held.key, held.profession, held.refused = row.key, row.profession, nil
        view.takePlace(row.profession)
    end
    local line = panel.figures[slot + 1]
    if held.place == nil or line == nil then return slot end
    setShown(line.line, true)
    if where.row ~= line then
        where.row = line
        call(where, "SetParent", line.line)
        call(where, "ClearAllPoints")
        call(where, "SetPoint", "TOPLEFT", line.line, "TOPLEFT", 0, 1)
        call(where, "SetPoint", "BOTTOMRIGHT", line.line, "BOTTOMRIGHT", 0, -1)
    end
    where.on = true
    setShown(where, true)
    view.fitWhere(where)
    return slot + 1
end

-- The refusal's clause, else the place in the longest of its forms the row holds beside the
-- press (the zone gives way first, then the distance). Answers the figure rows it stands
-- for, for the detail's line count.
function view.fitWhere(where)
    if where == nil or not where.on then return 0 end
    local held = view.where
    -- The press stands only where a trip can be handed over; the words take its room.
    local offered = held.travel == true and where.press ~= nil
    if where.offered ~= offered then
        where.offered = offered
        setShown(where.press, offered)
        call(where.text, "ClearAllPoints")
        call(where.text, "SetPoint", "LEFT", where, "LEFT", 0, 0)
        if offered then
            call(where.text, "SetPoint", "RIGHT", where.press, "LEFT", -PANE.COLUMN_GAP, 0)
        else
            call(where.text, "SetPoint", "RIGHT", where, "RIGHT", 0, 0)
        end
    end
    -- Measured again at each fit: a face or text size changed in the session moves it.
    if offered then where.press:FitWidth() end
    PANE.shortTone(where.text, held.refused ~= nil)
    if held.refused ~= nil then
        where.text:SetUntrusted(held.refused)
        return 1
    end
    local room = (tonumber(call(where, "GetWidth")) or 0)
        - (offered and ((tonumber(call(where.press, "GetWidth")) or 0) + PANE.COLUMN_GAP) or 0)
    for index = 1, 3 do
        local words = held.forms and held.forms[index]
        if words ~= nil then
            where.text:SetUntrusted(words)
            if room <= 0 or index == 3 or (tonumber(UI.TextWidth(where.text, 0)) or 0) <= room then
                return 1
            end
        end
    end
    return 1
end

-- ── Who else knows a To learn row's recipe (Retail and WoW Forever) ─────────
-- One muted line on a figure row of its own in the selected To learn row's detail: the other
-- characters of this account and realm that know the recipe (CraftQueue.lua's
-- BBB:CraftKnownBy), two names and how many more, each the client's own text bounded and
-- stripped of its escapes; nothing where nobody else does. No price, sort, filter or decision
-- reads it.
view.KNOWN_BY_NAME_BYTES = 48

function view.knownByText(self, row)
    if not row.learnRow or BBB.FIRST_OPEN ~= true or not callable(self.CraftKnownBy) then return nil end
    local ok, names = pcall(self.CraftKnownBy, self, row.key)
    if not ok or type(names) ~= "table" then return nil end
    local shown = {}
    for _, name in ipairs(names) do
        if #shown >= 2 then break end
        local safe = type(name) == "string" and BBB.SafeEcho(name, view.KNOWN_BY_NAME_BYTES) or ""
        if safe ~= "" then shown[#shown + 1] = safe end
    end
    if #shown == 0 then return nil end
    local text = table.concat(shown, ", ")
    if #names > #shown then text = ("%s +%d"):format(text, #names - #shown) end
    return text
end

-- On the first figure row no other line of the detail took.
function view.paintKnownBy(self, panel, row)
    local text = view.knownByText(self, row)
    if text == nil then return end
    for index = 1, #panel.figures do
        local line = panel.figures[index]
        if call(line.line, "IsShown") ~= true then
            if line.name then line.name:SetUntrusted(label("CRAFT_LEARN_KNOWN_BY", "Known by")) end
            if line.value then line.value:SetUntrusted(nil) end
            if line.source then line.source:SetUntrusted(text) end
            setShown(line.line, true)
            return
        end
    end
end

-- The selected row's estimate in its detail, once, in the figure row after its own, where
-- the list's Sold per day column is away. `panel.soldLine` holds that row while it says it.
function view.paintSoldLine(self, panel, row, slot)
    panel.soldLine = nil
    if call(view.bomList, "ColumnShown", "sold") == true or not row.figures then return end
    local text = view.soldCell(self, row, true)
    local line = panel.figures[(tonumber(slot) or 0) + 1]
    if text == nil or line == nil then return end
    if line.name then line.name:SetUntrusted(view.soldLabel()) end
    if line.value then
        -- How many are listed now follows it ("38 · 296 listed") where the figure column holds both.
        local listed, none = nil, nil
        if view.listedText ~= nil then listed, none = view.listedText(row) end
        line.value:SetUntrusted(listed ~= nil and not none and text .. BBB.JoinSeparator() .. listed or text)
        if UI.TextWidth(line.value, 0) + PANE.COLUMN_GAP > line.valueWidth then line.value:SetUntrusted(text) end
        PANE.tone(line.value, nil)
    end
    if line.source then line.source:SetUntrusted(nil) end
    setShown(line.line, true)
    panel.soldLine = line
end

-- A pane's material lines (`rows`, each `words` its text): those that say something stand, `cap` at
-- most, less the last ones where the tab holds no more (`fewer`, else `panel.fewer`,
-- `view.giveLines`), the first always.
function view.standLines(panel, words, rows, cap, fewer)
    local said = 0
    for index = 1, math.min(cap, #rows) do
        local text = call(words[index], "GetText")
        if type(text) == "string" and text ~= "" then said = index end
    end
    said = math.max(math.min(said, 1), said - (fewer or panel.fewer or 0))
    for index = 1, #rows do setShown(rows[index].line, index <= said) end
end

-- How far `content`, what a tab's pane was laid to, runs past the pane, in whole units.
function view.pastPane(frame, content)
    local function whole(value) return math.floor((tonumber(value) or 0) + 0.5) end
    return whole(content) - whole(frame:Height())
end

-- `content` as `base` laid it, or laid again with as many of the detail `panel`'s last material
-- lines away as bring the tab's bar back inside the pane.
function view.giveLines(frame, base, panel, lineHeight, content)
    local over = view.pastPane(frame, content)
    if over <= 0 or panel == nil or call(panel, "IsShown") ~= true then return content end
    panel.fewer = math.ceil(over / (lineHeight + PANE.GAP))
    return base(frame)
end

-- The Queue's bar never leaves its pane: where the pane cannot hold its parts, the queue's totals
-- line gives way, then the picked row's last material lines.
function view.holdQueueFit(pane)
    if type(pane) ~= "table" or not callable(pane.Reflow) then return end
    local base = pane.Reflow
    pane.Reflow = function(frame)
        local panel, totals = view.pane, view.queueTotals
        if panel ~= nil then panel.fewer = nil end
        local wanted = totals ~= nil and totals.wanted == true
        if wanted then setShown(totals, true) end
        local content = base(frame)
        if wanted and view.pastPane(frame, content) > 0 then
            setShown(totals, false)
            content = base(frame)
        end
        return view.giveLines(frame, base, panel, PANE.MONEY_HEIGHT, content)
    end
end

-- Where the Recipes pane cannot hold its parts, the detail's estimate row gives way before the
-- bar leaves the pane: the row's hover says it. Decided at the pane's size and the bar's height
-- and held until one of them moves, so no repaint brings it back and takes it away again. Where
-- that is not enough, or there is no such row, the last material lines give way.
function view.holdSoldPlace(pane)
    if type(pane) ~= "table" or not callable(pane.Reflow) then return end
    local base = pane.Reflow
    local function whole(value) return math.floor((tonumber(value) or 0) + 0.5) end
    local function key(frame)
        return ("%d:%d:%d"):format(whole(frame:Width()), whole(frame:Height()),
            whole(view.bomBar ~= nil and call(view.bomBar, "GetHeight") or 0))
    end
    pane.Reflow = function(frame)
        local panel = view.bomDetail
        local line = panel ~= nil and panel.soldLine or nil
        if panel ~= nil then panel.fewer = nil end
        if line ~= nil and view.soldAway ~= nil then setShown(line.line, false) end
        local content = base(frame)
        if view.soldAway ~= nil and view.soldAway ~= key(frame) then
            view.soldAway = nil
            if line ~= nil then
                setShown(line.line, true)
                content = base(frame)
            end
        end
        if line ~= nil and view.soldAway == nil and view.pastPane(frame, content) > 0 then
            view.soldAway = key(frame)
            setShown(line.line, false)
            content = base(frame)
        end
        return view.giveLines(frame, base, panel, DETAIL.LINE_HEIGHT, content)
    end
end

-- A To learn row's payback said on its hover, only where the list's Pays back column gave
-- way: the cell already says it where it stands.
function view.learnSaid(row)
    if call(view.bomList, "ColumnShown", "payback") == true then return nil end
    local payback = row.payback
    if payback == 1 then
        return label("CRAFT_LEARN_SAID_ONE", "Pays for itself on the first craft.")
    end
    if type(payback) == "number" then
        return BBB.FormatLabel("CRAFT_LEARN_SAID", "Pays for itself in %s crafts.",
            view.grouped(payback))
    end
    return nil
end

--- The one sentence qualifying a row's figures, or nil: a product whose made count
--- the game did not give (costed, never valued as one), or a material the cost took
--- at a cheaper quality tier than the one the recipe lists. The profession-window
--- overlay's own two notes, in its own words.
function view.figureNote(self, row)
    if type(row) ~= "table" or not row.figures then return nil end
    if row.qtyUnknown and row.outputItemId ~= nil then
        return label("CRAFT_OVERLAY_QTY_UNKNOWN",
            "The game did not say how many this makes: cost only.")
    end
    local sums = type(row.math) == "table" and row.math or nil
    if sums == nil or type(sums.cost) ~= "number" then return nil end
    local notes = {}
    for _, part in ipairs(sums.parts or {}) do
        if part.pricedId ~= nil and part.pricedId ~= part.itemId then
            notes[1] = label("CRAFT_OVERLAY_CHEAPEST_TIER",
                "Cost uses the cheapest quality of each material.")
            break
        end
    end
    if row.optionalSlot then
        notes[#notes + 1] = label("CRAFT_OVERLAY_OPTIONAL_UNCOSTED",
            "Cost leaves out optional materials.")
    end
    return #notes > 0 and table.concat(notes, " ") or nil
end

-- Paint the detail for the selected recipe and arm the local lane over it. Answers
-- the row it painted, or nil where nothing is selected.
local function paintBomDetail(self, rows, memo)
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return nil end
    clearBomRegions(panel)
    -- No detail under an empty list; the list's own empty view says what to do.
    setShown(panel, #rows > 0)
    local key = bomSelection.key
    local row = nil
    if key ~= nil then
        for index = 1, #rows do
            if rows[index].key == key then row = rows[index] end
        end
    end
    view.paintHidePress(panel, row)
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
        PANE.headItem(panel, row.outputItemId)
    end
    local crafts = row.learnRow and 1 or view.bomDraft or bomCraft.qty
    if view.atCount ~= nil then row = view.atCount(self, row, crafts, memo) end
    local slot = paintFigures(self, panel.figures, row, crafts)
    if row.learnRow then slot = view.paintLearnLine(self, panel.figures, row, slot) end
    slot = view.paintWhere(self, panel, row, slot)
    view.paintSoldLine(self, panel, row, slot)
    view.paintCooldownLine(self, panel, row, slot + (panel.soldLine ~= nil and 1 or 0))
    view.paintKnownBy(self, panel, row)
    local entries = detailEntries(self, row, crafts)
    local laid = {}
    for index = 1, #panel.figures do laid[#laid + 1] = panel.figures[index] end
    for index = 1, #panel.lineRows do
        local entry = entries[index]
        local line = panel.lineRows[index]
        if line.name then
            line.name:SetUntrusted(entry and entry.text or nil)
            PANE.shortTone(line.name, entry ~= nil and entry.short)
        end
        PANE.hoverItem(line.hover, entry and entry.itemId or nil)
        local figure = entry and row.figures and entry.figure or nil
        line.spans = entry ~= nil and figure == nil
        line.sourceForms = nil
        if figure ~= nil then
            -- ONE of the material, and said so: the counts beside it are for the
            -- whole quantity on the stepper.
            line.value:SetCopper(figure.copper)
            local said = view.saidFigure(row, entry.part, figure)
            local words = view.sectionEachText(self, said)
            line.source:SetUntrusted(words)
            line.sourceForms = view.sourceForms(self, words, said, "each")
        else
            if line.value then line.value:SetUntrusted(nil) end
            if line.source then line.source:SetUntrusted(nil) end
        end
        view.paintFlip(line, row, figure ~= nil and entry.part or nil)
        laid[#laid + 1] = line
    end
    view.paintTypes(self, panel, row, entries)
    view.paintTypedRow(self, panel, row)
    view.paintOutlets(self, panel, row)
    PANE.layNames(laid, nil)
    if row.learnRow then
        -- No press stands over a recipe the character has not learned.
        disarmLane(self, "recipes")
        return row
    end
    if view.bomQueue ~= nil and callable(self.CraftQueueAdd)
        and tostring(row.key):match("^[si]:%d+$") then
        view.bomQueue:SetReason(nil)
    end
    if view.bomShop ~= nil and self:CraftBomShopArmable(rows) then
        view.bomShop:SetReason(nil)
    end
    if view.bomDraft == false then
        call(view.bomQueue, "SetReason", "CRAFT_QUEUE_REFUSE_QTY", view.recipeEditReason)
        call(view.bomShop, "SetReason", "CRAFT_QUEUE_REFUSE_QTY", view.recipeEditReason)
    end
    -- The sentence under the stepper: what the last press did, else what qualifies the
    -- figures (a made count the game did not give, a cheaper quality tier). Never why no
    -- figure is shown: the banner above already says that, and the pane said it twice.
    local said = view.recipesSaid
    if said == nil then said = view.figureNote(self, row) end
    if panel.said then panel.said:SetUntrusted(said) end
    view.withBarHeld(view.bomBar, view.paintBomBar, self, row)
    return row
end

--- The Recipes tab's bar over the selected row: its presses, the stepper and the press's
--- arm or stand-down, laid out once (`view.withBarHeld`).
function view.paintBomBar(self, row)
    -- A recipe this lane cannot craft (the separate enchanting window, or an enchant cast
    -- on gear: `view.rowTargetBound`): no stepper and no live press, and the bar says
    -- where it is made.
    local elsewhere = row.family == "craft" or row.enchant

    -- The stepper rides the bar while the row can be crafted here. An enchant keeps Queue
    -- (a planning row whose materials still count, one craft per press) and Shop this
    -- under its own rule.
    local bar = view.bomBar
    local wanted = elsewhere and "plan" or "craft"
    if bar ~= nil and callable(bar.SetTertiary) and view.bomTertiary ~= wanted then
        view.bomTertiary = wanted
        local presses = { view.bomShop }
        if not elsewhere then presses[2] = view.bomStepper end
        pcall(bar.SetTertiary, bar, presses)
    end
    if view.bomStepper and not call(view.bomStepper.box, "HasFocus") then
        view.bomStepper:SetValue(bomCraft.qty, true)
    end
    if view.bomDraft ~= nil then
        standDownLane(self, "recipes", "guided", view.recipeEditReason)
        return
    end
    if not elsewhere then
        view.recipesCast, view.recipesShort = self:CraftBomCastText(row, bomCraft.qty)
    end
    local request = self:CraftBomLocalRequest(row, bomCraft.qty)
    if elsewhere then
        standDownLane(self, "recipes", "guided", function()
            return self:CraftPressText(view.elsewhereWord(row))
        end)
    elseif view.rowSlotted(self, row) then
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
        -- Under pcall, as the queue tab's twin: a raise inside a paint would leave the
        -- pane half drawn. On a raise the pane writes the generic blocked sentence, so the
        -- dead control still has a reason beside it.
        local okArm, armed, refusal, diff =
            pcall(self.CraftArmLocalConfirm, self, request, "recipes")
        if not okArm then
            setLocalCraftReason(view.bomBar,
                label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet."))
        end
        -- A recipe that waits on a window which is not the open one: the bar names it.
        local open, openChild = openProfession()
        local needs = row.profession
        local because = (view.waitsOnWindow(refusal) and needs ~= nil and needs ~= open
                and needs ~= openChild)
            and function()
                return BBB.FormatLabel("CRAFT_QUEUE_OPEN_LINE", "Open %s to craft this.", needs)
            end or nil
        -- Short of parts the bags can make and of nothing else: the bar names what to make first.
        local first = refusal == "insufficient_materials" and view.partsFirst ~= nil
            and view.partsFirst(self, row, bomCraft.qty) or nil
        if first ~= nil then because = function() return first end end
        -- No window helps a craft on its cooldown: the bar says when it is ready.
        if row.cooling ~= nil then because = function() return view.readyIn(row.cooling) end end
        if not (okArm and ((row.cooling == nil
                    and view.offerOpen(self, "recipes", needs, because, refusal, diff))
                or (armed == false
                    and view.standDownRefused(self, "recipes", because, refusal, diff)))) then
            view.repaintAfterCooldown(refusal, diff)
            sayAgain("recipes", request.key, because)
        end
    end
end


-- ── The player's own queue ──────────────────────────────────────────────────
-- CraftQueue.lua's `craftQueue` as rows beside the plan's: one list, two origins, never
-- summed (a task's crafts go through the plan lane, the player's through the local lane).
-- A queued row's key is `q:<recipe key>`, never a 26-character task uid. Its counters are
-- the whole queued count's ("ready 2/5"); `makes` decides whether it is ready at all.
local QUEUE_KEY_PREFIX = "q:"

local function localQueueRecord(self, entry, carried, open, foreign, memo)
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
                - (tonumber(reagent.locked) or 0)
            reagent.missing = missing > 0 and missing or 0
            if reagent.missing == 0 then
                row.met = row.met + 1
            else
                row.short = row.short + 1
            end
        end
    end
    if view.holdBack ~= nil and row.readable then
        view.holdBack(self, row, entry.key, carried, memo)
    end
    local makes = tonumber(row.makes) or 0
    local left = entry.qty
    if makes < left then left = makes end
    row.casts = left >= 1 and left or 1
    -- How many of the queued crafts the bags cover: the "2" of "ready 2/5".
    row.covered = left > 0 and left or 0
    -- A recipe this lane cannot press (the enchanting window's, or an enchant cast on
    -- gear) stays a planning row: its materials count, and it is never offered a press.
    if row.family == nil then row.family = lineFamily(self, row.professionLine) end
    row.enchant = view.rowTargetBound(self, row)
    if not row.readable then
        row.status = "blocked"
        row.why = "not_listed"
    elseif row.family == "craft" or row.enchant then
        row.status = "elsewhere"
    elseif row.cooling ~= nil and row.lacking == nil and (tonumber(row.covers) or 0) >= 1 then
        row.status = "cooling"
    elseif BBB.FIRST_OPEN == true and makes < 1 then
        -- No window helps a craft the bags cover none of.
        row.status = "short"
    elseif open == nil then
        row.status = "no-window"
    elseif row.professionLine ~= nil and row.professionLine ~= open then
        row.status = "wrong-profession"
    elseif makes < 1 then
        row.status = "short"
    else
        row.status = "ready"
    end
    -- A recipe with a quality or optional slot (Retail) is a planning row too: the lane
    -- cannot pass the choice to the craft call.
    if (row.status == "ready" or row.status == "short") and view.rowSlotted(self, row) then
        row.slotted = true
        row.status = "elsewhere"
    end
    -- Another player's book holds the rows of its own profession on the press's own stop
    -- (`rowRecord`'s rule).
    if foreign and (row.status == "ready" or row.status == "short")
        and (open == nil or row.professionLine == nil or row.professionLine == open) then
        row.status, row.why = "blocked", "foreign_book"
    end
    if row.readable then view.lockHolds(row) end
    return row
end

--- The queue as the Queue tab lists it: the player's own rows (open profession first)
--- then the plan's `craft` tasks in plan order; on Retail and WoW Forever each part this
--- character makes first stands ahead of the row that takes it (CraftPlan.lua). Answers the
--- rows and how many are the player's own, the parts not among them. `planRows` is the
--- paint's `BBB:CraftQueueRows()` reading; `memo` its memo.
function BBB:CraftQueueViewRows(carried, memo, planRows)
    if type(carried) ~= "table" then carried = self:CraftCarried() end
    if type(memo) == "table" then memo.carried = memo.carried or carried end
    local open = openProfession()
    local foreign = view.foreignBook(self)
    local locals = {}
    if callable(self.CraftQueueLocalRows) then
        local ok, entries = pcall(self.CraftQueueLocalRows, self)
        if ok and type(entries) == "table" then
            for _, entry in ipairs(entries) do
                local row = localQueueRecord(self, entry, carried, open, foreign, memo)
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
    if view.withParts ~= nil then
        rows = view.withParts(self, rows, carried, memo, open, foreign)
    end
    return rows, #locals
end
view.queueRecord, view.attachMath = localQueueRecord, attachMath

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
    -- What the first press asks, on its bar beside the press that answers it.
    CLEAR_CONFIRM = function(count)
        if count == 1 then
            return label("CRAFT_QUEUE_CLEAR_CONFIRM_ONE",
                "Clear this recipe? Press again to confirm.")
        end
        return BBB.FormatLabel("CRAFT_QUEUE_CLEAR_CONFIRM",
            "Clear all %d recipes? Press again to confirm.", count)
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

--- The Queue tab's banner. A queue holding only the task list's crafts says its state
--- (`CraftStateText`) until its window is open and nothing blocks it; from there, as one
--- holding the player's own, it says what to do next. `crafts` is the paint's own
--- `view.shareMaterials` count over these rows, taken here where a caller hands none.
function BBB:CraftQueueBannerText(rows, localCount, state, detail, total, why, crafts)
    local count = type(rows) == "table" and #rows or 0
    if count == 0 then
        return label("CRAFT_QUEUE_EMPTY",
            "Pick a recipe on the Recipes tab, set how many, and press Queue.")
    end
    -- `not-verified` gates nothing, so it reads as a ready queue here.
    if (tonumber(localCount) or 0) == 0 and state ~= "ready" and state ~= "not-verified" then
        return self:CraftStateText(state, detail, total, why)
    end
    local open = openProfession()
    if open == nil then
        -- The bar names the window its next craft waits on, or what the picked row needs.
        if view.opensNext(self, rows) ~= nil
            or (callable(self.ProfessionCanOpen) and not view.pickNeeded(self, rows)) then
            return nil
        end
        return self:CraftStateText("window-closed")
    end
    if not familyEnabled(self) then return self:CraftStateText("adapter-off") end
    local task, held = false, 0
    for index = 1, count do
        local row = rows[index]
        if self:CraftQueueRowStartable(row) then task = task or row.origin == "plan" end
        if row.why == "foreign_book" then held = held + 1 end
    end
    -- Another player's book holds every row that could start: the banner names the book
    -- rather than counting crafts no press can make, and counts only the rows it holds,
    -- never one blocked on its own word.
    if held > 0 then return self:CraftStateText("blocked", held, count, "foreign_book") end
    -- A task is crafted over its own pane, so with nothing selected and no row of the
    -- player's own ready, no press shows until the player picks one: the banner asks.
    if task and view.pickNeeded(self, rows) then
        return BBB.FormatLabel("CRAFT_QUEUE_SELECT_TASK",
            "%s is open · select a task to craft it.", open)
    end
    -- Crafts, as the title row and the badge count them; the unit is said.
    local made = tonumber(crafts) or view.shareMaterials(self, rows)
    if made == 0 and view.opensNext(self, rows) ~= nil then return nil end
    if made == 1 then
        return BBB.FormatLabel("CRAFT_QUEUE_READY_ONE", "%s is open · 1 craft ready.", open)
    end
    return BBB.FormatLabel("CRAFT_QUEUE_READY", "%s is open · %d crafts ready.", open, made)
end

--- How many crafts the bags cover across the queue, each material counted once: the rows
--- take what they need in list order, and a startable row an earlier one leaves short is
--- marked `shares` (said in its pane). Every paint runs it, whatever the banner says. For
--- the words only: a row's own counts, its press and its batch read the whole carried
--- pool, since either row may be crafted first.
function view.shareMaterials(self, rows)
    -- One pool per item as the rows count it (`view.haveFor`): a bare `i:N` reagent holds
    -- every variant of N, so a variant's own need draws on that pool wherever a bare
    -- reagent names the item, and keeps its own only where none does.
    local bare = {}
    for index = 1, #rows do
        for _, reagent in ipairs(rows[index].reagents or {}) do
            local key = reagent.itemKey
            if type(key) == "string" and key:match("^i:%d+$") then
                bare[key] = tonumber(reagent.have) or 0
            end
        end
    end
    local function poolKey(reagent)
        local key = reagent.itemKey
        if type(key) ~= "string" or reagent.optional then return nil end
        if (tonumber(reagent.perCraft) or 0) <= 0 then return nil end
        local base = key:match("^(i:%d+):%d+$")
        if base ~= nil and bare[base] ~= nil then return base end
        return key
    end
    local pool, crafts = {}, 0
    for index = 1, #rows do
        local row = rows[index]
        row.shares = nil
        if self:CraftQueueRowStartable(row) then
            local fit = tonumber(row.covered) or 0
            for _, reagent in ipairs(row.reagents or {}) do
                local key = poolKey(reagent)
                if key ~= nil then
                    if pool[key] == nil then
                        pool[key] = bare[key] or tonumber(reagent.have) or 0
                    end
                    local can = math.floor(pool[key] / tonumber(reagent.perCraft))
                    if can < fit then fit = can end
                end
            end
            if fit < (tonumber(row.covered) or 0) then row.shares = true end
            for _, reagent in ipairs(row.reagents or {}) do
                local key = poolKey(reagent)
                if key ~= nil then pool[key] = pool[key] - fit * tonumber(reagent.perCraft) end
            end
            crafts = crafts + fit
        end
    end
    return crafts
end

--- The queue's two counts, as the title row and the badge take them: crafts queued, and
--- the crafts the bags cover with each material taken once. `/bbb craft` prints them.
function BBB:CraftQueueCounts(rows)
    rows = type(rows) == "table" and rows or {}
    return view.queuedCrafts(rows), view.shareMaterials(self, rows)
end

--- What a row's pane says where another row in the queue draws on the same materials.
function view.sharesText()
    return label("CRAFT_QUEUE_SHARES",
        "Another row in your queue uses the same materials: crafting one leaves less for"
            .. " the other.")
end

--- Whether Craft next has no row to act on: no listed row is selected, and none of the
--- player's own is ready (the row `nextLocalRow` would pick).
function view.pickNeeded(self, rows)
    local snapshot = planSnapshot(self)
    local key = self:CraftSelected(snapshot and snapshot.planSequence or nil)
    for index = 1, #rows do
        local row = rows[index]
        if key ~= nil and row.key == key then return false end
        if row.origin == "local" and row.status == "ready" then return false end
    end
    return true
end

-- The first of the player's own rows that one press can craft now: the target of
-- "Craft next" while nothing is selected. Never a plan task's: a task is crafted
-- over the pane that shows its own attributed figures, so it is selected first. A row
-- another player's book holds, with the bags covering a craft, stays the target, so the
-- press stands greyed over it saying whose book is open. A recipe still cooling gives way
-- to any row that can go, now or once its window is open.
local function nextLocalRow(rows)
    local cooling = nil
    for index = 1, #rows do
        local row = rows[index]
        if row.origin == "local" and (row.status == "ready"
            or (row.why == "foreign_book" and (tonumber(row.covered) or 0) >= 1)) then
            if not view.stillCooling(BBB, row) then return row end
            cooling = cooling or row
        end
    end
    local waiting = view.opensNext(BBB, rows) or cooling
    if waiting ~= nil then return waiting end
    -- With none ready, a row a lock holds is the target, so the press stands greyed over it
    -- on the lock's stop rather than over nothing.
    for index = 1, #rows do
        local row = rows[index]
        if row.origin == "local" and row.why == "player_locked" then return row end
    end
    return nil
end

--- Whether the press's own check stops a "ready" row on its recipe's cooldown, which no row's
--- status knows. Kept on the row, which is one paint's own.
function view.stillCooling(self, row)
    if row.onCooldown ~= nil then return row.onCooldown end
    row.onCooldown = false
    if row.status == "ready" and callable(self.CraftLocalCanRun) then
        local ok, _, refusal = pcall(self.CraftLocalCanRun, self, self:CraftQueueLocalRequest(row))
        row.onCooldown = ok and refusal == "on_cooldown"
    end
    return row.onCooldown
end

--- The first of the player's own rows that waits on nothing but its profession's window, as the
--- press's own check judges it, and whose window a press can open (`BBB:ProfessionCanOpen`); where
--- it can open none, the first that waits, which keeps its sentence. nil on a client without that
--- press; read once a paint.
function view.opensNext(self, rows)
    if type(rows) ~= "table" or not callable(self.ProfessionCanOpen)
        or not callable(self.CraftLocalCanRun) then
        return nil
    end
    if rows.opensNext ~= nil then return rows.opensNext or nil end
    rows.opensNext = false
    for index = 1, #rows do
        local row = rows[index]
        if row.origin == "local" and (row.status == "no-window" or row.status == "wrong-profession")
            and (tonumber(row.covered) or 0) >= 1 and not view.rowSlotted(self, row) then
            local opens = self:ProfessionCanOpen(row.professionLine)
            if opens or not rows.opensNext then
                local ok, _, refusal, _, diff = pcall(self.CraftLocalCanRun, self,
                    self:CraftQueueLocalRequest(row))
                if ok and refusal == "house_closed" and not view.foreignDiff(diff) then
                    rows.opensNext = row
                    if opens then return row end
                end
            end
        end
    end
    return rows.opensNext or nil
end

function view.foreignDiff(diff) return type(diff) == "table" and diff.field == "foreign" end

--- Whether an arm the adapter answered `refusal` to waits on a profession's window.
function view.waitsOnWindow(refusal) return refusal == "house_closed" end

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
    if row.status == "elsewhere" then return self:CraftPressText(view.elsewhereWord(row)) end
    if row.status == "wrong-profession" or row.status == "no-window" then
        if row.professionLine ~= nil then
            return BBB.FormatLabel("CRAFT_QUEUE_OPEN_LINE", "Open %s to craft this.",
                row.professionLine)
        end
        return self:CraftStateText("window-closed")
    end
    if row.waits ~= nil then return view.waitsText(self, row) end
    if row.status == "short" then return self:CraftBomShortText(row) end
    -- What qualifies the figures, where one does; why none is shown is the banner's.
    return view.figureNote(self, row)
end

-- A part's figures: what one craft of it costs, and no sale, since the queue uses it up.
function view.partFigures(row)
    local sums = type(row.math) == "table" and row.math or {}
    return { figures = row.figures, math = { cost = sums.cost, missing = sums.missing,
        parts = sums.parts, noOutput = true } }
end

-- Paint the pane for one of the player's own rows: its name, one craft's figures with
-- their sources, the Recipes tab's own material lines (`detailEntries`) at the queued
-- count, and the queued quantity (none over a part, whose count is worked out). No plan figure
-- is read.
local function paintLocalPane(self, row)
    local panel = view.pane
    if panel == nil then return false end
    clearPaneRegions(panel)
    if row == nil then return false end
    setShown(panel, true)
    if panel.title then panel.title:SetUntrusted(self:CraftRecipeName(row)) end
    PANE.headItem(panel, row.outputItemId)
    paintFigures(self, panel.rows, row.part ~= nil and view.partFigures(row) or row, row.remaining)
    local entries = row.readable and detailEntries(self, row, row.remaining) or {}
    local laid = {}
    for index = 1, #panel.rows do laid[#laid + 1] = panel.rows[index] end
    for index = 1, #panel.materials do
        local entry = entries[index]
        local line = panel.materials[index]
        line.spans = false
        line.sourceForms = nil
        if entry ~= nil then
            line.name:SetUntrusted(entry.text)
            PANE.shortTone(line.name, entry.short)
            PANE.hoverItem(line.hover, entry.itemId)
            local figure = row.figures and entry.figure or nil
            if figure ~= nil then
                -- ONE of the material, and said so: the counts beside it are for the
                -- whole queued count.
                line.value:SetCopper(figure.copper)
                local words = view.sectionEachText(self, figure)
                line.source:SetUntrusted(words)
                line.sourceForms = view.sourceForms(self, words, figure, "each")
            else
                line.spans = true
            end
            setShown(line.line, true)
        end
        laid[#laid + 1] = line
    end
    PANE.layNames(laid, panel.queued)
    panel._reagentCount = 0
    layoutReagents(panel, 0)
    -- The bar under the pane says why a row made elsewhere, or waiting on a window,
    -- cannot be crafted now; the pane does not say it again.
    local echoed = row.status == "elsewhere" or row.status == "wrong-profession"
        or row.status == "no-window"
    if panel.because then
        local because = (not echoed) and localBecause(self, row) or nil
        if row.shares then because = view.sharesText() end
        panel.because:SetUntrusted(because)
    end
    local stepper = panel.queued
    if stepper ~= nil and row.part == nil then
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
-- The queue's bill of materials summed against the bags, this character's bank and the
-- account-wide stores, and other characters; `short` is what the account holds nowhere,
-- and "Shop missing" hands it to a shopping list. Read only while its tab is on screen.

-- A table: the material flexes with its price's age beside it; counts right-aligned, the
-- two money columns last. Narrowing drops the unit figure, then alts and bank, then bags;
-- the age outlasts the cost it describes.
local NEED_COLUMNS = {
    { key = "item", titleId = "ITEM", flex = true, min = 130, cell = "item",
        sortable = true },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age",
        width = view.ageWidth(116), fitSample = view.AGE_SAMPLE, cell = "text", priority = 2,
        color = "text.mid", required = true },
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

--- What the queue's rows take, as CraftNeeds and CraftPlan.lua read it: `inputs`, each readable
--- row's recipe and its crafts (the player's own and the tasks still to craft); `made`, the units
--- those crafts make for another craft; `priced` and `open`, how the player's own rows count each
--- material (`view.notePriced`); and `wanted`, every item any of them takes. A part worked out from
--- these rows is not one of them.
function view.needsInputs(self, queueRows)
    local ask = { inputs = {}, made = {}, priced = {}, open = {}, wanted = {} }
    local function want(itemId, alternatives)
        if itemId ~= nil then ask.wanted[itemId] = true end
        for _, other in ipairs(type(alternatives) == "table" and alternatives or {}) do
            ask.wanted[other] = true
        end
    end
    for _, row in ipairs(type(queueRows) == "table" and queueRows or {}) do
        local crafts = tonumber(row.remaining) or 0
        if row.origin == "local" and row.part == nil and row.readable and crafts >= 1 then
            local input = view.rowInput(self, row)
            ask.inputs[#ask.inputs + 1] = { recipe = input, crafts = crafts, covered = row.short == 0 }
            for _, reagent in ipairs(row.reagents) do want(reagent.itemId, reagent.alternatives) end
            for _, part in ipairs(type(row.math) == "table" and row.math.parts or {}) do
                view.notePriced(ask.priced, ask.open, part.itemId, part)
            end
            -- On Retail and WoW Forever what the player's own crafts make is none of what the
            -- queue needs bought.
            local output = BBB.FIRST_OPEN == true and view.madeForOthers(input) or nil
            if output ~= nil then
                ask.made[output] = (ask.made[output] or 0) + crafts * (tonumber(input.outputQty) or 1)
            end
        elseif row.origin == "plan" and (not row.blocked or row.waiting) and not row.done
            and crafts >= 1 then
            local reagents = {}
            for _, reagent in ipairs(row.reagents or {}) do
                if reagent.itemId ~= nil and (reagent.perCraft or 0) > 0 then
                    reagents[#reagents + 1] = { itemId = reagent.itemId,
                        qty = reagent.perCraft, optional = reagent.optional }
                    want(reagent.itemId)
                    view.notePriced(ask.priced, ask.open, reagent.itemId, nil)
                end
            end
            ask.inputs[#ask.inputs + 1] = { recipe = { reagents = reagents }, crafts = crafts }
            -- What a task still makes is none of what the queue needs made or bought either.
            local output = BBB.FIRST_OPEN == true and view.madeForOthers({ outputItemId = row.outputItemId,
                reagents = reagents }) or nil
            if output ~= nil then
                ask.made[output] = (ask.made[output] or 0) + crafts * (tonumber(row.outputQtyPerCraft) or 1)
            end
        end
    end
    return ask
end

--- The Materials tab's rows for a paint: `{ key, itemId, need, bags, bank, alts,
--- short, figure, shortCost }` per material, and the totals CraftQueue.lua summed. On Retail and
--- WoW Forever a part this character makes first is none of them: its materials are, so the
--- tab, its total and what Shop missing lists are one count (CraftPlan.lua). `queueRows` is the
--- paint's own `BBB:CraftQueueViewRows()` reading.
function BBB:CraftNeedsRows(carried, memo, queueRows)
    if not callable(self.CraftNeeds) then return {}, nil end
    local needs = nil
    if view.planOf ~= nil then
        local plan = view.planOf(self, queueRows, carried, memo)
        needs = plan ~= nil and plan.needs or nil
    else
        local ask = view.needsInputs(self, queueRows)
        if #ask.inputs > 0 then
            local stored = callable(self.CraftStoredCounts) and self:CraftStoredCounts(ask.wanted) or {}
            local ok, counted = pcall(self.CraftNeeds, self, { rows = ask.inputs, carried = carried,
                stored = stored, memo = memo, made = ask.made, priced = ask.priced })
            needs = ok and counted or nil
        end
    end
    if type(needs) ~= "table" then return {}, nil end
    local usable = memo ~= nil and callable(self.CraftQuotesUsable)
        and self:CraftQuotesUsable(memo) or false
    local rows = {}
    for _, line in ipairs(needs.lines or {}) do
        -- By the needs line, never the item: a tier slot's line and a plain slot's can
        -- name one item.
        rows[#rows + 1] = {
            key = "m:" .. tostring(line.key or line.itemId), itemId = line.itemId,
            pricedId = line.figure and line.pricedId or nil,
            need = line.need, bags = line.bags, bank = line.bank, alts = line.alts,
            short = line.short, figure = line.figure, shortCost = line.shortCost,
            locked = line.locked, figures = usable,
        }
    end
    needs.figures = usable
    -- What is short first, the largest shortfall leading; then the rest by need. The
    -- row key is unique, so the order is total.
    table.sort(rows, function(a, b)
        if (a.short > 0) ~= (b.short > 0) then return a.short > 0 end
        if a.short ~= b.short then return a.short > b.short end
        if a.need ~= b.need then return a.need > b.need end
        if a.itemId ~= b.itemId then return a.itemId < b.itemId end
        return a.key < b.key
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
            "Queue a recipe to see what it takes.")
    end
    -- A listing says nothing the title row's counts do not.
    return nil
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
function view.needName(self, row)
    if type(row) ~= "table" then return nil end
    return self:CraftReagentName({ itemId = row.itemId })
end

local needSelection = { key = nil }

--- Select (or deselect, with nil) a material, and repaint.
function BBB:SelectCraftNeedRow(key)
    needSelection.key = key
    view.needsSaid = nil
    if not view.fromList then view.reveal.materials = true end
    self:RefreshCraftingSection()
    return true
end

--- "Shop missing": bring the crafting menu's shopping list to what the queue is short of
--- (`BBB:CraftShopQueue`; on the Classic manifests it only adds), then open the Shopping section
--- on it. Writes the player's own list and nothing else. Answers whether the list holds what is
--- missing.
function view.needsShopThis(self)
    local lines, listId, added, sentence, lowered, removed
    if callable(self.CraftShopQueue) then
        listId, added, lowered, removed, lines = self:CraftShopQueue()
        -- Nothing is short and no list stands: nothing to say.
        if listId == nil and type(added) == "number" then return false end
        if listId == nil then sentence, lowered = lowered, nil end
    else
        lines = view.needsShopLines(self, view.needRows)
        if #lines == 0 or not callable(self.CraftShopShortfall) then return false end
        listId, added, sentence = self:CraftShopShortfall(lines)
    end
    local said = shopSaid(self, listId, added, added, sentence, lowered, removed)
    view.needsSaid = said
    if listId == nil then
        self:RefreshCraftingSection()
        return false
    end
    openShoppingOn(self, listId, lines)
    view.needsSaid = said
    return true
end

-- What Shop missing lists where no plan is made of the queue (the Classic manifests): each line of
-- the last paint's `rows`, else of a fresh count, still short, at the tier To buy priced.
function view.needsShopLines(self, rows)
    if type(rows) ~= "table" then
        local carried = self:CraftCarried()
        local memo = callable(self.CraftQuoteMemo) and self:CraftQuoteMemo(view.basis, nil, true) or nil
        rows = self:CraftNeedsRows(carried, memo, (self:CraftQueueViewRows(carried, memo)))
    end
    local lines = {}
    for _, row in ipairs(rows) do
        if (tonumber(row.short) or 0) > 0 then
            lines[#lines + 1] = { itemId = row.pricedId or row.itemId, short = row.short }
        end
    end
    return lines
end

--- Offer a Shop missing press: live only while it would write something, else greyed with why.
--- `short` materials are missing, `writes` lines of the list would change, `heldOn` the leveling
--- route's list that holds them all, where one does (`view.shopWrites`).
function view.offerShop(press, short, writes, heldOn)
    if writes > 0 then
        press:SetReason(nil)
    elseif short > 0 then
        press:SetReason("CRAFT_SHOP_ALREADY", function() return view.shopAlready(heldOn and heldOn.name) end)
    else
        press:SetReason("CRAFT_NEEDS_SHOP_NONE", "nothing on your queue is short.")
    end
end

-- That the shopping list `name`, the crafting menu's where none is given, holds it all.
function view.shopAlready(name)
    return BBB.FormatLabel("CRAFT_SHOP_ALREADY",
        "Your list '%s' already has every missing material.", name or BBB:CraftShopListName())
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
                elseif NEED_COLUMNS[c].cell == "item" then
                    view.bindItem(cell, self.rows[id].itemId, cache:Get(id, key))
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
    end

    -- The item and its age sort by their words; every other column by the figure the
    -- row holds, money by its copper.
    local function sortValue(i, key)
        if NEED_MONEY[key] then
            local held = provider.money[i] and provider.money[i][key]
            return type(held) == "number" and held or nil
        end
        return provider.rows[i][key]
    end

    function provider:sort(key, dir)
        local words = key == "item" or key == "age"
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            not words and sortValue or nil)
    end

    function provider:setFilter(text)
        return self.cache:FilterIndex(self.index, #self.rows, "item", text)
    end

    function provider:Fill(rows, owner)
        self.rows = rows or {}
        self.money = {}
        local cache = self.cache
        cache:InvalidateAll()
        local figures = false
        for i = 1, #self.rows do
            local row = self.rows[i]
            memoCell(cache, i, "item", view.safeName(view.needName(owner, row)))
            memoCell(cache, i, "need", row.need)
            memoCell(cache, i, "bags", row.bags)
            memoCell(cache, i, "bank", row.bank)
            memoCell(cache, i, "alts", row.alts)
            memoCell(cache, i, "short", row.short)
            if row.figures then
                -- A short material nothing prices is the muted mark (`false`), never blank.
                local shortCost = nil
                if (row.short or 0) > 0 then shortCost = row.shortCost or false end
                self.money[i] = {
                    unit = row.figure and row.figure.copper or false,
                    shortCost = shortCost,
                }
                -- The source and age of the one figure both money cells are made of.
                local age, said = owner:CraftFigureAgeText(row.figure)
                memoCell(cache, i, "age", age)
                row.ageSaid = said
                figures = true
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        self.columns = view.listColumns(owner, NEED_COLUMNS, figures, cache, #self.rows)
        return true
    end

    -- A material's hover names the units the lock keeps: its Bags cell leaves them out, its
    -- Short cell counts them as held.
    function provider:hoverLines(id, _, write)
        local row = self.rows[id]
        view.ageHover(row, write)
        local n = type(row) == "table" and tonumber(row.locked) or 0
        if n > 0 then write:Text(view.lockedCount(n)) end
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
    PANE.buildHead(panel, host, stack)
    panel.unit = figureLine(host, PANE.MONEY_HEIGHT, PANE.NAME_WIDTH)
    panel.unitLine = panel.unit.line
    panel.unitName, panel.unitValue, panel.unitSource =
        panel.unit.name, panel.unit.value, panel.unit.source
    stack:Add(panel.unit.line, { height = PANE.MONEY_HEIGHT })
    -- The line stands alone, so no PANE.layNames steps its words down where they do not fit:
    -- those of `figure` just painted, else of the last one at a new `width`.
    function panel.fitUnit(figure, width)
        local unit = panel.unit
        if figure ~= nil then
            unit.sourceForms = view.sourceForms(BBB, call(unit.source, "GetText"), figure)
        end
        PANE.fitSource(unit, tonumber(width) or call(unit.line, "GetWidth"),
            PANE.NAME_WIDTH + 2 * PANE.COLUMN_GAP + unit.valueWidth)
    end
    call(panel.unit.line, "HookScript", "OnSizeChanged", function(_, width) panel.fitUnit(nil, width) end)
    panel.lines = {}
    for index = 1, DETAIL.NEED_LINES do
        local line = UI.Label(host, { font = "small", color = "text.mid" })
        panel.lines[index] = line
        panel["line" .. index] = line
        stack:Add(line, { measure = true, min = DETAIL.NOTE_HEIGHT })
    end
    function panel:ContentHeight()
        local cap = materialLineCap(view.panes and view.panes.materials or nil, 1,
            DETAIL.NEED_LINES, DETAIL.NOTE_HEIGHT)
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
    PANE.headItem(panel, nil)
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
        panel.title:SetUntrusted(view.needName(self, row))
        PANE.prompt(panel.title, false)
        PANE.headItem(panel, row.itemId)
    end
    if row.figures and row.figure ~= nil then
        paintFigureLine(panel.unit, FIGURE_TEXT.each(), row.figure.copper,
            view.figureText(self, row.figure))
    end
    panel.fitUnit(row.figures and row.figure or nil)
    local lines = {}
    for _, prereq in ipairs(self:CraftBomPrerequisites(("i:%d"):format(row.itemId))) do
        local text = self:CraftBomPrereqText(prereq)
        if text ~= nil then lines[#lines + 1] = text end
    end
    if #lines == 0 then
        -- The places CraftBomPrerequisites counts: this character's banks and mail,
        -- the account's shared banks, and the other characters. Recorded only under the
        -- characters lane, so without it the empty answer claims nothing past the banks the
        -- client counts itself; an unreadable lane is read as closed.
        local okLane, lane = false, nil
        if callable(self.CharacterCollectionAllowed) then
            okLane, lane = pcall(self.CharacterCollectionAllowed, self)
        end
        if okLane and lane == true then
            lines[1] = label("CRAFT_NEEDS_HELD_NOWHERE",
                "None in your banks, your mail or on your other characters.")
        elseif view.clientBankCount(row.itemId) ~= nil then
            lines[1] = label("CRAFT_NEEDS_BANK_ONLY",
                "None in your banks. This list does not count your mail or other characters.")
        else
            lines[1] = label("CRAFT_NEEDS_NOT_COUNTED",
                "This list does not count your banks, mail or other characters.")
        end
    end
    for index = 1, #panel.lines do panel.lines[index]:SetUntrusted(lines[index]) end
    return row
end

-- The Materials tab's footer: its one press, and what the shortfall costs. `queued` is the
-- paint's queue reading.
local function paintNeedsFooter(self, rows, needs, queued)
    local footer = view.needFooter
    if footer == nil then return end
    local short = 0
    for index = 1, #(rows or {}) do
        if (rows[index].short or 0) > 0 then short = short + 1 end
    end
    local shop, writes = footer.shop, 0
    if shop ~= nil then
        shop:SetKey("CRAFT_NEEDS_SHOP", "Shop missing")
        local missing, heldOn = short, nil
        writes = callable(self.CraftShopShortfall) and short or 0
        if view.shopWrites ~= nil then
            missing, writes, heldOn = view.shopWrites(self, queued, queued ~= nil and queued.plan or nil)
        end
        view.offerShop(shop, missing, writes, heldOn)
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
        note = view.oldestText(self, { parts = parts })
        if (needs.unpriced or 0) > 0 then
            local unpriced = BBB.FormatLabel("CRAFT_NEEDS_UNPRICED", "plus %d with no price",
                needs.unpriced)
            note = note and (note .. BBB.JoinSeparator() .. unpriced) or unpriced
        end
        -- Set off from the total it follows: the bar lays the note straight after
        -- "… total", and unled it read on as "total oldest price: …".
        if total ~= nil and note ~= nil then note = (BBB.JoinSeparator():gsub("^%s+", "")) .. note end
    end
    -- The total of the list's To buy column and its age on the bar's context line,
    -- beside the press that buys it; no bar under a list with no row (its empty view
    -- says what to do), unless the press would still take lines of its own off the shopping list.
    setShown(footer, #(rows or {}) > 0 or writes > 0)
    if callable(footer.SetContext) then
        footer:SetContext({
            total = total,
            noteResolver = note ~= nil and function() return note end or nil,
        })
    end
end

-- ── The action bars and the adapter's presses ───────────────────────────────
-- Three lanes, three presses of CraftAdapter.lua's in a UI.ActionBar's primary slot: the
-- plan's task (`queue`), the player's own queued row (`queueLocal`) and the Recipes tab's
-- craft (`recipes`); the two local lanes are separate adapter records. The adapter's
-- reason and batch lines stay on its hidden host (`bar.adapterHost`), which the adapter
-- updates when its ladder rebuilds a press; the bar voices their words. Nothing here
-- presses anything: a paint never re-arms over a call in flight, a stop the player has
-- not read, a craft nobody saw end, or a task with nothing left.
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

--- The batch a request names: its quantity (a plan task's remainder where it carries
--- none), bounded by its cast limit and this client's ceiling, the adapter's own
--- arithmetic. nil for no request.
function view.requestBatch(self, request)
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
-- the same row: the same batch (`view.requestBatch`), the same materials and (a
-- task's) the same revision. The MATERIALS are what the request says the recipe
-- consumes per craft.
local function sameStatement(lane, held, fresh)
    if type(held) ~= "table" or type(fresh) ~= "table" then return true end
    local function batch(request) return view.requestBatch(BBB, request) end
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

-- Whether a paint may (re)arm a lane's press over `rowKey`: never while its call is in
-- flight, and never over a stop it shows for that row, unless `fresh` (the request this
-- paint would arm) states a different batch, materials or revision: the stop is then
-- about something no longer on screen, and a Review click would ask for the old batch.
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
-- refuse, else the batch it makes (in the section's own sentence, counted by
-- `view.requestBatch`, and only where the adapter's own batch line says one). While
-- a stop shows, the note keeps the batch alone.
local function laneNote(lane)
    local bar = laneBar(lane)
    if bar == nil then return nil end
    -- A Clear queue press that asked: its question stands beside the press that answers.
    if lane == "queueLocal" and view.clearArmed ~= nil then
        return BBB:CraftQueueCaption("CLEAR_CONFIRM", #view.clearArmed)
    end
    -- Shop missing in Craft next's place: what its last press did, else why it is greyed, in the few
    -- words the bar has room for; its hover names the list.
    if lane == "queueLocal" and view.shopHere ~= nil then
        if view.needsSaid ~= nil and view.shopHere.heldOn == nil then return view.needsSaid end
        return view.shopNote()
    end
    local spec = LANE_PRESS[lane]
    local batch = nil
    if lane == "recipes" then
        -- The Recipes tab's own line for the quantity on its stepper ("Make 3 · each
        -- press makes 2"); none beside the press that opens a window, which makes nothing.
        local opens = callable(BBB.CraftOpenButton) and BBB:CraftOpenButton(ADAPTER_LANE[lane]) or nil
        if opens == nil or bar:Primary() ~= opens then batch = view.recipesCast end
    elseif spec.batch ~= nil and adapterLine(bar.adapterHost, spec.batch) ~= nil then
        local ctx = pressContext(lanePress(BBB, lane))
        local casts = view.requestBatch(BBB, ctx and ctx.request or nil)
        if casts ~= nil and view.pressText ~= nil and lane == "queueLocal" then
            batch = view.pressText(BBB, ctx.request.key, casts)
        elseif casts ~= nil then
            batch = BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES", "Each press makes %d.", casts)
        end
    end
    local kind = callable(bar.State) and bar:State() or nil
    -- A state line on screen already says the reason, so the note keeps the batch alone.
    if kind ~= nil and kind ~= "idle" and kind ~= "ready" then return batch end
    return adapterLine(bar.adapterHost, spec.reason) or batch
end

local function queueNote() return laneNote("queue") end
local function queueLocalNote() return laneNote("queueLocal") end
local function recipesNote() return laneNote("recipes") end

-- What the Recipes bar says where it has no room for the words on what a press makes.
function view.makeNote()
    if view.recipesCast == nil or view.recipesCast ~= recipesNote() then return nil end
    return view.recipesShort
end

-- Beside Shop missing in Craft next's place: that nothing is left to list.
function view.shopNote()
    return view.shopHere ~= nil and view.shopHere.writes == 0
        and label("CRAFT_SHOP_ON_LIST", "Already on your list.") or nil
end

-- What the queue's bar says where it has no room for its words, as a resolver: beside Shop missing its
-- few, else what a press makes without the time it takes. The question over Clear queue and why a
-- press cannot start have no shorter form.
function view.queueShort()
    if view.clearArmed ~= nil then return nil end
    if view.shopHere ~= nil then return view.shopNote end
    local ctx = view.pressText ~= nil and pressContext(lanePress(BBB, "queueLocal")) or nil
    local request = type(ctx) == "table" and ctx.request or nil
    local casts = view.requestBatch(BBB, request)
    if casts == nil or queueLocalNote() ~= view.pressText(BBB, request.key, casts) then return nil end
    return function() return BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES", "Each press makes %d.", casts) end
end

-- ── What the bar says about a press, where the adapter has no word ──────────
-- Sentences about how the last press ended or whether a row has a press, never whether
-- the next click could run (the adapter's question), plus the player's check caption,
-- spelled at a resolver for the locale scanner.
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
            "this recipe is made in the profession window; this list cannot craft it.")
    end,
    -- An enchant goes on an item the player picks after the cast, which no press here can
    -- do: the why, then where.
    enchant = function()
        return label("CRAFT_BLOCKED_ENCHANT_TARGET",
            "an enchant goes on an item you choose: cast it from the profession window,"
                .. " then click the item.")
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

--- A sentence the section's bars say about a press (`unknown`, `done`, `elsewhere`,
--- `enchant`, `slotted`) or the `checked` caption; nil for an id this build does not ship.
function BBB:CraftPressText(id)
    local entry = type(id) == "string" and PRESS_TEXT[id] or nil
    if entry == nil then return nil end
    return entry()
end

--- Which stand-down sentence a row made in the profession window takes: a material
--- choice, an enchant (cast on an item), or the separate window's recipe.
function view.elsewhereWord(row)
    if type(row) ~= "table" then return "elsewhere" end
    if row.slotted then return "slotted" end
    if row.enchant or row.produces == "target" then return "enchant" end
    return "elsewhere"
end

--- Whether a row's recipe has a slot the craft lane cannot pin — a quality tier, an
--- optional or a finishing slot (CraftAdapter.lua's condition 8, read before any
--- press). Answers false where the recipe has no spell id or no adapter can say.
function view.rowSlotted(self, row)
    local spellId = type(row) == "table" and tonumber(row.spellId) or nil
    if spellId == nil or not callable(self.CraftUnpinnedSlot) then return false end
    local ok, slot = pcall(self.CraftUnpinnedSlot, self, spellId)
    return ok and slot ~= nil
end

--- Whether a row's recipe is cast on a target (an enchant), the adapter's condition 7
--- read before any press: the walk's `produces`, then the recipe index's reading
--- (`BBB:CraftKnownOnTarget`), then the adapter's write family. False where none can say.
function view.rowTargetBound(self, row)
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
-- Two things about how the last press ended keep a press from re-arming. An outcome
-- nobody saw holds the row (press down, greyed) until the player's "I checked my bags":
-- the widget latches a task for this (`UI.IsUnknownLatched`), and for the task-less local
-- lanes this file holds the recipe (`localUnknown`), bounded like the widget's. A stop the
-- game named (`said`) re-offers the press but keeps its sentence until the player acts.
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
    -- Armed, and the adapter already knows the press will stop (its profession window is
    -- shut, say): the click still shows the stop, but the bar says so first as the
    -- player's move under the warn glyph.
    local reason = adapterLine(bar.adapterHost, LANE_PRESS[lane].reason)
    if reason ~= nil and pressPhase(lanePress(BBB, lane)) == "armed" then
        -- `because`, where the caller has a sentence naming more than the adapter's
        -- (the profession window by name).
        pcall(bar.SetState, bar, "guided",
            { becauseResolver = because or function() return reason end })
    end
end

--- A local lane whose arm the adapter refused because its own check already fails
--- (`BBB:CraftArmLocalConfirm` answered false over a reason line): the press stands down
--- greyed under that sentence, or `because` where the caller names more (the profession
--- window by name), rather than resting armed over a click certain to stop. Answers
--- false where the adapter wrote no reason, which leaves the lane to `sayAgain`.
--- `refusal` and `diff` are the arm's own; a cooldown waits for its end
--- (`view.repaintAfterCooldown`).
function view.standDownRefused(self, lane, because, refusal, diff)
    view.repaintAfterCooldown(refusal, diff)
    if type(diff) == "table" and diff.condition == "10a" then view.greyedFor = diff.key end
    local bar = laneBar(lane)
    local reason = bar and adapterLine(bar.adapterHost, LANE_PRESS[lane].reason) or nil
    if reason == nil then return false end
    local stood = standDownLane(self, lane, "guided", because or function() return reason end)
    -- The stand-down's disarm clears the adapter's reason line; the greyed press keeps it.
    if stood then setLaneReason(lane, reason) end
    return stood
end

--- The craft press's place given to the press that opens the window the craft waits on, for
--- profession `line`, where this client and character have one. The bar then says nothing more, or
--- `because` once that press opened no window. Answers whether it stands.
function view.offerOpen(self, lane, line, because, refusal, diff)
    if refusal ~= "house_closed" or view.foreignDiff(diff) or not callable(self.CraftOfferOpen) then
        return false
    end
    local stands, missed = self:CraftOfferOpen(ADAPTER_LANE[lane], line)
    if not stands then return false end
    call(laneBar(lane), "SetState", missed and "guided" or "idle",
        missed and { becauseResolver = because } or nil)
    return true
end

--- A press greyed on a recipe cooldown: the cooldown's end is no event the section hears,
--- so one repaint is armed for the seconds the check said were left. It repaints and
--- nothing more; the press it arms still waits for the player. One wait at a time, the
--- soonest kept; a repaint that finds the cooldown still running waits again.
function view.repaintAfterCooldown(refusal, diff)
    if refusal ~= "on_cooldown" or type(diff) ~= "table" then return end
    local left = tonumber(diff.now)
    local now = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
    if left == nil or left <= 0 or now == nil then return end
    local due = now + left
    -- A wait already due no later is the same cooldown read on another frame (the second
    -- of slack absorbs the rounding), or a sooner one whose repaint asks again.
    local waiting = view.cooldownDue
    if waiting ~= nil and waiting > now and waiting <= due + 1 then return end
    view.cooldownDue = due
    if not BBB.ClientAfter(left, function()
        -- A wait superseded by a sooner one repaints nothing, nor does a timer run before
        -- its time: the client fires none early, and one that did would only wait again.
        local at = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
        if view.cooldownDue ~= due or (at ~= nil and at + 0.25 < due) then return end
        view.cooldownDue = nil
        scheduleRefresh()
    end) then
        view.cooldownDue = nil
    end
end

-- The player's "I checked my bags": the only way out of an outcome nobody saw. It
-- presses and settles nothing; it lifts the lane's hold and repaints, and the repaint arms
-- the press over a fresh reading.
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
-- The press is settled from what the adapter settled on for the batch its own click
-- opened (`BBB:CraftBatchOutcome`), the moment the adapter closes its window. `flights`
-- holds per lane that batch's number and the fallback readings.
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

-- What the adapter observed, in the widget's outcome words: its own settlement of this
-- press's batch, or `refused_by_client` for a latching refusal. With no settlement, booked
-- crafts (or, locally, a gained product) are evidence of a craft and nothing else is: the
-- answer is `unknown`, never `cancelled`, which would re-arm over a craft that may have run.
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
            -- An outcome nobody saw, whichever path settled it, said in the craft's words.
            -- The local lane's row is held here, the one place both paths pass.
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
local function mountPress(bar, mount, key, opens)
    if bar == nil or type(bar.slots) ~= "table" or not callable(mount) then return nil end
    local host = UI.Frame(bar)
    if host == nil then return nil end
    call(host, "Hide")
    bar.adapterHost = host
    pcall(mount, BBB, host)
    local press = host[key]
    if type(press) == "table" then
        call(press, "SetParent", bar.slots.primary)
        -- The slot at one width under every word the press wears.
        call(bar, "SetPrimaryFamily", { press })
        if callable(bar.SetPrimary) then pcall(bar.SetPrimary, bar, press) end
        -- The press that opens its window is built with it, on `opens`, the adapter's lane, so
        -- the page follows that window open and shut.
        if opens ~= nil and callable(BBB.CraftOpenPress) then BBB:CraftOpenPress(opens) end
    end
    return host
end

-- Show or hide a bar, and give it the task's own context: its item, the note and the count
-- beside them (`qty`, a resolver). A press in flight keeps the context it was pressed over.
local function paintBar(self, bar, lane, shown, item, note, qty)
    if bar == nil then return end
    setShown(bar, shown)
    if not callable(bar.SetContext) or laneInFlight(self, lane) then return end
    if shown then
        local short = nil
        if lane == "recipes" and view.castNote ~= nil then
            short = view.makeNote
        elseif lane == "queueLocal" then
            short = view.queueShort()
        end
        pcall(bar.SetContext, bar, { item = item, noteResolver = note, qtyResolver = qty, noteShort = short })
    elseif callable(bar.ClearContext) then
        pcall(bar.ClearContext, bar)
    end
end

-- ── Selection mirroring (spec section 2.2) ──────────────────────────────────
-- The section's selection is its own store (by key), the list's highlight the list's (by
-- ordinal): a selection changed anywhere but a row click is mirrored on the next paint,
-- and one made from elsewhere scrolls the row into view.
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
    if reveal and ordinal ~= nil and callable(list.RevealId) then
        pcall(list.RevealId, list, ordinal, lane == "queue" or lane == "gather" or key == view.asked)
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
-- Above the floor a list takes the whole height its pane leaves it.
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
-- While the Recipes list spans two professions or more, the tab row carries the kit's
-- dropdown ("All professions", then each profession) narrowing the list: a view, never a
-- setting, dropped when its profession leaves. `dynamic` (professions arrive as windows
-- open) and `untrusted` (a profession name is the client's word). Reads no price.
-- (`chooser` itself is declared beside `view`, which the list picks above reach.)

-- "All professions" spelled at a resolver for the locale scanner (the item hands the
-- same pair to the dropdown).
function chooser.allText() return label("CRAFT_PROFESSION_ALL", "All professions") end

function chooser.build(tabRow, container, height)
    local after = view.learnChips or view.tabs
    local drop = UI.Dropdown(tabRow, {
        dynamic = true, width = chooser.WIDTH, height = height,
        point = { "LEFT", after or tabRow, after and "RIGHT" or "LEFT", themeSpace("md", 8), 0 },
        onSelect = function(id)
            BBB:SetCraftBomProfession(id ~= chooser.ALL and id or nil)
        end,
    })
    if drop == nil then return nil end
    container.professionChooser, container.professionPopup = drop, drop.popup
    chooser.button, chooser.popup, chooser.after = drop, drop.popup, after
    setShown(drop, false)
    return drop
end

-- The Recipes tab's Known / To learn chips, and All where the book says how each recipe is
-- taught (WoW Forever), right of the tabs and left of the chooser, on a client that lists
-- recipes to learn (Retail and WoW Forever): a view, never a setting.
function view.buildLearnChips(tabRow, container, height)
    if not callable(UI.ChipGroup) or not callable(BBB.CraftLearnOffered) then return nil end
    local ok, offered = pcall(BBB.CraftLearnOffered, BBB)
    if not ok or offered ~= true then return nil end
    local specs = {
        { id = "known", key = "CRAFT_LEARN_KNOWN", fallback = "Known" },
        { id = "learn", key = "CRAFT_LEARN_TO_LEARN", fallback = "To learn" },
    }
    if view.learnBook(BBB) then
        specs[3] = { id = "all", key = "CRAFT_LEARN_ALL", fallback = "All" }
    end
    -- Held by the row's own parent: they stand in the tab row or on a row of their own
    -- under it (`view.placeLearnChips`).
    local chips = UI.ChipGroup(call(tabRow, "GetParent") or tabRow, {
        height = height, selected = not view.learnOn and "known"
            or (view.learnAll and specs[3] ~= nil and "all") or "learn",
        point = { "LEFT", view.tabs or tabRow, view.tabs and "RIGHT" or "LEFT",
            themeSpace("md", 8), 0 },
        chips = specs,
        onSelect = function(id)
            BBB:SetCraftBomLearn(id == "learn" or id == "all", id == "all")
        end,
    })
    if chips == nil then return nil end
    container.learnChips, view.learnChips = chips, chips
    setShown(chips, false)
    return chips
end

-- The chips stand on the Recipes tab alone, where the row has room for them beside the
-- search box (`view.fitLearnChips`), on the view the tab shows.
function view.paintLearnChips()
    local chips = view.learnChips
    if chips == nil then return end
    view.learnChipsShown = view.tab == "recipes" and view.chipsFit ~= false
    setShown(chips, view.learnChipsShown)
    -- Chips put away hold no place for the pointer.
    if not view.learnChipsShown then view.watchLearnChips(false) end
    view.showLearnRow()
    chips:Select(view.learnChipId(chips), true)
    view.paintLearnFilters()
end

-- The chip the view stands on: Known, To learn, or All where the chips offer it.
function view.learnChipId(chips)
    if not view.learnOn then return "known" end
    return (view.learnAll == true and chips:Chip("all") ~= nil) and "all" or "learn"
end

-- The To learn and All views' own row over their list (WoW Forever): the filters, how a
-- recipe is taught and whether its product binds when picked up; and how many rows they hide
-- where that has room. Its controls run on to a second line where one cannot hold them.
-- Built only where the book says how each recipe is taught.
function view.buildLearnFilters(host, pane, height)
    if not view.learnBook(BBB) or not callable(UI.ChipGroup) or not callable(UI.CheckBox) then
        return nil
    end
    local row = UI.Frame(host, { height = height })
    if row == nil then return nil end
    row.line, row.lines = height, 1
    row.source = UI.ChipGroup(row, {
        height = height, selected = view.learnFilter.source or "any",
        point = { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        chips = {
            { id = "any", key = "CRAFT_LEARN_FILTER_ANY", fallback = "Any source" },
            { id = "trainer", key = "CRAFT_LEARN_FILTER_TRAINER", fallback = "Trainer" },
            { id = "item", key = "CRAFT_LEARN_FILTER_ITEM", fallback = "Recipe item" },
        },
        onSelect = function(id)
            if id ~= nil then BBB:SetCraftLearnFilter("source", id ~= "any" and id or nil) end
        end,
    })
    row.bound = UI.CheckBox(row, { row = true, fit = true, faceRoom = true, height = height,
        key = "CRAFT_LEARN_FILTER_BOUND", fallback = "Hide bind on pickup",
        checked = view.learnFilter.bound == true,
        onToggle = function(on) BBB:SetCraftLearnFilter("bound", on) end })
    if row.bound ~= nil then
        row.bound._hintFn = function()
            return label("CRAFT_LEARN_FILTER_BOUND_TIP",
                "Hides recipes whose product binds when picked up, and recipe items that bind and"
                    .. " have no price.")
        end
    end
    -- The recipes put away with the detail's Hide, all back at a press; the filters' own count
    -- beside it never holds them.
    row.struck = UI.Button(row, { kind = "ghost", fit = true, height = height,
        onClick = function() BBB:ShowCraftBomHidden("craftLearnHidden") end })
    if row.struck ~= nil then
        row.struck:SetWords(function()
            return BBB.FormatLabel("CRAFT_BOM_HIDDEN", "%d hidden · Show all", view.learnStruck or 0)
        end)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(row.struck, {
                captionFn = function() return label("CRAFT_BOM_HIDDEN_HEAD", "Hidden recipes") end,
                bodyFn = function() return view.struckNames end })
        end
        setShown(row.struck, false)
    end
    row.hidden = UI.Label(row, { font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "TOPLEFT", row, "TOPLEFT", 0, 0 }, { "TOPRIGHT", row, "TOPRIGHT", 0, 0 } } })
    -- The stack measures it: one line of controls, or two.
    function row:ContentHeight()
        return self.lines * self.line + (self.lines - 1) * themeSpace("sm", 4)
    end
    pane.learnFilters, view.learnFilters = row, row
    setShown(row, false)
    pane:Add(row, { measure = true })
    call(row, "HookScript", "OnSizeChanged", function() view.layLearnFilters() end)
    return row
end

-- The filters' row on the To learn view of the Recipes tab, with what the view holds.
function view.paintLearnFilters()
    local row = view.learnFilters
    if row == nil then return end
    local shown = view.tab == "recipes" and view.learnShown(BBB)
    if view.learnFiltersShown ~= shown then
        view.learnFiltersShown = shown
        setShown(row, shown)
        if view.learnPlace ~= nil then view.placeLearnChips(view.learnPlace) end
        local pane = view.panes and view.panes.recipes or nil
        if pane ~= nil and callable(pane.Reflow) then pcall(pane.Reflow, pane) end
    end
    if not shown then return end
    if row.source ~= nil then row.source:Select(view.learnFilter.source or "any", true) end
    if row.bound ~= nil then row.bound:SetChecked(view.learnFilter.bound == true) end
    view.layLearnFilters()
end

-- Left to right the view's own chips where they share the row, the source chips, the box and, while some
-- are put away, the press that brings them back, a control the line cannot hold starting the next; how
-- many the filters hide at the last line's right end only where it has room.
-- A change in the lines reflows the pane once.
function view.layLearnFilters()
    local row = view.learnFilters
    if row == nil or not view.learnFiltersShown then return end
    local width = tonumber(call(row, "GetWidth")) or 0
    local gap, lineGap = themeSpace("md", 8), themeSpace("sm", 4)
    local lines, x = 1, view.learnShares and view.learnChipsShown and view.learnChips:Width() or 0
    local controls = { row.source, row.bound }
    if row.struck ~= nil then
        local struck = (view.learnStruck or 0) > 0
        setShown(row.struck, struck)
        if struck then
            row.struck:Refresh()
            controls[#controls + 1] = row.struck
        end
    end
    for _, control in ipairs(controls) do
        local w = callable(control.Width) and control:Width() or tonumber(call(control, "GetWidth")) or 0
        if x > 0 and width > 0 and x + gap + w > width then lines, x = lines + 1, 0 end
        if x > 0 then x = x + gap end
        call(control, "ClearAllPoints")
        call(control, "SetPoint", "TOPLEFT", row, "TOPLEFT", x, -(lines - 1) * (row.line + lineGap))
        x = x + w
    end
    local hidden = tonumber(view.learnHidden) or 0
    local text = hidden > 0 and BBB.FormatLabel("CRAFT_LEARN_HIDDEN", "%d hidden", hidden) or nil
    row.hidden:SetUntrusted(text)
    local need = text ~= nil and callable(UI.TextWidth) and math.ceil(UI.TextWidth(row.hidden, 0)) or 0
    -- Sharing the row costs the count no place: it takes the next line then.
    if need > 0 and view.learnShares and width > 0 and x + gap + need > width then lines, x = lines + 1, 0 end
    local y = -(lines - 1) * (row.line + lineGap) - row.line / 2
    call(row.hidden, "ClearAllPoints")
    call(row.hidden, "SetPoint", "LEFT", row, "TOPLEFT", x + gap, y)
    call(row.hidden, "SetPoint", "RIGHT", row, "TOPRIGHT", 0, y)
    setShown(row.hidden, text ~= nil and (width <= 0 or x + gap + need <= width))
    if row.lines ~= lines then
        row.lines = lines
        local pane = view.panes and view.panes.recipes or nil
        if pane ~= nil and callable(pane.Reflow) and not view.learnFiltersFlowing then
            view.learnFiltersFlowing = true
            pcall(pane.Reflow, pane)
            view.learnFiltersFlowing = nil
        end
    end
end

-- Where the chips stand: beside the tabs, or on a row of their own under them at the
-- Recipes pane's top where the chooser could not stand whole beside them, or All could not
-- stand beside the search box's one word (as the Vendor section's range chips take one). To learn and
-- All share that row with their filters, the chips in the same place. The chooser follows whatever
-- stands left of it.
function view.placeLearnChips(place)
    local chips, row = view.learnChips, view.learnRow
    if chips == nil then return end
    if row == nil then place = "beside" end
    local shares = place == "row" and view.learnFiltersShown == true
    if view.learnPlace ~= place or view.learnShares ~= shares then
        view.learnPlace, view.learnShares = place, shares
        call(chips, "ClearAllPoints")
        if place == "row" then
            call(chips, "SetPoint", "TOPLEFT", shares and view.learnFilters or row, "TOPLEFT", 0, 0)
        else
            call(chips, "SetPoint", "LEFT", view.tabs or view.tabRow,
                view.tabs and "RIGHT" or "LEFT", themeSpace("md", 8), 0)
        end
        view.showLearnRow()
        view.layLearnFilters()
    end
    chooser.anchor(view.learnChipsShown and place ~= "row" and chips or view.tabs)
end

-- A chip's press can bring the chooser into the row or take it away, which would move the
-- chips between the tab row and their own row under the pointer: while it rests on them they
-- keep their place, and they are laid again once it has left them.
function view.holdLearnPlace(place)
    local held = view.learnPlace
    local over = held ~= nil and place ~= held and view.learnChipsShown == true
        and BBB.PlainValue(call(view.learnChips, "IsMouseOver")) == true
    view.watchLearnChips(over)
    return over and held or place
end

-- While a place is held for the pointer, one script a frame looks for it to leave the chips.
function view.watchLearnChips(on)
    local chips = view.learnChips
    if chips == nil or (chips.watching == true) == (on == true) then return end
    chips.watching = on == true or nil
    call(chips, "SetScript", "OnUpdate", on and function(self)
        if BBB.PlainValue(call(self, "IsMouseOver")) ~= true then
            view.watchLearnChips(false)
            scheduleRefresh()
        end
    end or nil)
end

function view.showLearnRow()
    local row = view.learnRow
    if row == nil then return end
    local shown = view.learnChipsShown == true and view.learnPlace == "row" and not view.learnShares
    if view.learnRowShown == shown then return end
    view.learnRowShown = shown
    setShown(row, shown)
    local pane = view.panes and view.panes.recipes or nil
    if pane ~= nil and callable(pane.Reflow) then pcall(pane.Reflow, pane) end
end

-- Whether the chips stand, beside the search box's one word or on a row of their own. While
-- they are away the To learn view waits, and the tab lists the known recipes; it returns
-- with them.
function view.fitLearnChips(fits)
    if view.chipsFit == fits then return end
    view.chipsFit = fits
    view.paintLearnChips()
    if view.learnOn then scheduleRefresh() end
end

-- Stand the chooser a group's gap after `after`: the chips while they share its row, else
-- the tabs.
function chooser.anchor(after)
    local drop = chooser.button
    if drop == nil or after == nil or chooser.after == after then return end
    chooser.after = after
    call(drop, "ClearAllPoints")
    call(drop, "SetPoint", "LEFT", after, "RIGHT", themeSpace("md", 8), 0)
end

-- The width the chooser's caption stands whole at, never over its own: its words plus the
-- room the field keeps beside them, read off the field as it is laid.
function chooser.need()
    local drop = chooser.button
    local caption = drop ~= nil and drop.caption or nil
    if caption == nil or not callable(UI.TextWidth) then return chooser.FLOOR end
    local width = tonumber(call(drop, "GetWidth"))
    local room = tonumber(call(caption, "GetWidth"))
    local need
    if width ~= nil and room ~= nil and room > 0 and room < width then
        need = UI.TextWidth(caption, 0) + width - room
    elseif callable(drop.FitWidth) then
        need = tonumber((drop:FitWidth()))
    end
    if need == nil then return chooser.FLOOR end
    return math.min(chooser.WIDTH, math.ceil(need))
end

function chooser.isOpen()
    return chooser.button ~= nil and chooser.button:IsOpen() == true
end

function chooser.close()
    if chooser.button ~= nil then chooser.button:Close() end
end

-- The profession the list is narrowed to now. A chooser the row has no room for keeps its choice, and
-- the list lists every profession until it stands again: nothing is narrowed with no control to undo
-- it. One that another window's press opened the page on (`chooser.named`) stands without it, until
-- the player presses another tab or one of the view's chips.
function chooser.narrowsTo()
    if chooser.fits == false and chooser.named ~= chooser.line then return nil end
    return chooser.line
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
    local line = chooser.narrowsTo()
    if line == nil then return rows end
    local out = {}
    for _, row in ipairs(rows) do
        if row.profession == line then out[#out + 1] = row end
    end
    return out
end

-- Show the chooser over the Recipes tab of a list that spans two professions, and
-- take it (and its list) away everywhere else. Its items are handed over only when the
-- professions change, so a repaint does not re-measure the list.
function chooser.paint()
    local drop = chooser.button
    if drop == nil then return end
    chooser.wanted = view.tab == "recipes" and #chooser.lines >= 2
    chooser.shown = chooser.wanted and chooser.fits ~= false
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

-- Whether the row has room for the chooser (`paintSearchBoxes` measures it). A change
-- shows or hides it, and where a profession is chosen the list follows on the next frame.
function chooser.fit(fits)
    if chooser.fits == fits then return end
    chooser.fits = fits
    chooser.shown = chooser.wanted == true and fits
    setShown(chooser.button, chooser.shown)
    if not chooser.shown then chooser.close() end
    if chooser.line ~= nil then scheduleRefresh() end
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

--- Narrow the Recipes tab to one profession (nil: every one), close the chooser and
--- repaint. Answers false for a value that names no profession.
function BBB:SetCraftBomProfession(line)
    if line ~= nil and (type(line) ~= "string" or line == "") then return false end
    view.had, chooser.line, chooser.named = nil, line, nil
    chooser.close()
    self:RefreshCraftingSection()
    return true
end

-- ── The Recipes tab's filter row (Retail and WoW Forever) ───────────────────
-- Over the Known list: the profit floor's box, then, where they hold rows back, how many the
-- floor leaves off and how many this character hid, each a press that puts them back. Out of
-- the pane on the To learn view, and never built on any other client.
function view.buildFilterRow(pane, host, height)
    if BBB.FIRST_OPEN ~= true or pane == nil or not callable(UI.MoneyInput) then return nil end
    local row = UI.Frame(host, { height = height })
    if row == nil then return nil end
    pane.filterRow, view.filterRow = row, row
    local function words() return label("CRAFT_BOM_MIN_PROFIT", "Min profit") end
    row.floorLabel = UI.Label(row, { font = "small", color = "text.mid" })
    if row.floorLabel ~= nil then row.floorLabel:SetResolver(words) end
    row.floor = UI.MoneyInput(row, { width = 110, height = height,
        onEnter = function() view.filterClick(row.floor, view.commitFloor) end,
        onChange = function() view.offerFloorEnds(BBB) end,
        onMode = function() scheduleRefresh() end })
    if row.floor ~= nil then
        call(row.floor.echo, "Hide")
        row.floor.echo = nil
        -- An empty box is no floor: no example amount stands in it.
        if row.floor.placeholder ~= nil then row.floor.placeholder:Clear() end
        call(row.floor, "HookScript", "OnEditFocusLost", function()
            view.filterClick(row.floor, view.commitFloor)
        end)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(row.floor, { captionFn = words, bodyFn = function()
                return label("CRAFT_BOM_MIN_PROFIT_HINT", "Recipes making less per craft leave the list.")
            end })
        end
    end
    -- The floor's stepper, the kit's minus and plus beside its box: one step of
    -- view.FLOOR_STEPS a press.
    if callable(UI.IconButton) then
        row.floorDown = UI.IconButton(row, { kind = "secondary", glyph = "minus", size = height,
            glyphSize = 12,
            onClick = function() view.filterClick(row.floorDown, view.stepFloor, -1) end })
        row.floorUp = UI.IconButton(row, { kind = "secondary", glyph = "plus", size = height,
            glyphSize = 12,
            onClick = function() view.filterClick(row.floorUp, view.stepFloor, 1) end })
    end
    row.under = UI.Button(row, { kind = "ghost", fit = true, height = height,
        onClick = function() view.filterClick(row.under, BBB.SetCraftBomFloor, nil) end })
    row.hidden = UI.Button(row, { kind = "ghost", fit = true, height = height,
        onClick = function() view.filterClick(row.hidden, BBB.ShowCraftBomHidden) end })
    if callable(UI.AttachTooltip) then
        if row.under ~= nil then
            UI.AttachTooltip(row.under, { captionFn = words, bodyFn = function()
                return label("CRAFT_BOM_UNDER_HINT", "Clears the min profit.")
            end })
        end
        if row.hidden ~= nil then
            UI.AttachTooltip(row.hidden, {
                captionFn = function() return label("CRAFT_BOM_HIDDEN_HEAD", "Hidden recipes") end,
                bodyFn = function() return view.hiddenNames end })
        end
    end
    view.buildMakeable(row, height)
    setShown(row.under, false)
    setShown(row.hidden, false)
    setShown(row, false)
    pane:Add(row, { height = height })
    call(row, "SetScript", "OnSizeChanged", function() view.layFilterRow() end)
    return row
end

-- A click of the player's on the strip, `action(BBB, arg)`: what it changes is laid around the
-- control clicked (`view.layFilterRow`). One inside another (the box let go by a step) hands the
-- outer one back.
function view.filterClick(control, action, arg)
    local outer = view.filterClicked
    view.filterClicked = control
    action(BBB, arg)
    view.filterClicked = outer
end

-- Min profit's fixed steps past none, in copper: 10s, 50s, 1g, 2g, 5g, 10g, 20g, 50g.
view.FLOOR_STEPS = { 1000, 5000, 10000, 20000, 50000, 100000, 200000, 500000 }

-- The step past `floor` (copper, 0 for none) one way: the next above it (`dir` 1), or below
-- it (-1; nil, none, below the first), or false where there is none that way.
function view.floorStep(floor, dir)
    local steps = view.FLOOR_STEPS
    if dir > 0 then
        for _, step in ipairs(steps) do
            if step > floor then return step end
        end
        return false
    end
    if floor <= 0 then return false end
    local below = nil
    for _, step in ipairs(steps) do
        if step < floor then below = step end
    end
    return below
end

-- What a step starts from: what the box holds while it has the keyboard and reads it (empty
-- is none), else the floor; 0 for none.
function view.floorBase(self)
    local box = view.filterRow and view.filterRow.floor or nil
    if box ~= nil and call(box, "HasFocus") == true and box:IsValid() == true then
        return box:GetCopper() or 0
    end
    return self:CraftBomFloor() or 0
end

-- Each end offered while a step that way moves the amount, else greyed with the kit
-- stepper's own reason.
function view.offerFloorEnds(self)
    local row = view.filterRow
    if row == nil then return end
    local base = view.floorBase(self)
    if row.floorDown ~= nil then
        row.floorDown:SetReason(view.floorStep(base, -1) == false and "STEPPER_AT_MIN" or nil)
    end
    if row.floorUp ~= nil then
        row.floorUp:SetReason(view.floorStep(base, 1) == false and "STEPPER_AT_MAX" or nil)
    end
end

-- An end pressed: what the box holds is taken first, as the kit's stepper takes a typed
-- figure, then the floor moves one step and the list filters at once.
function view.stepFloor(self, dir)
    local box = view.filterRow and view.filterRow.floor or nil
    if box ~= nil and call(box, "HasFocus") == true then
        call(box, "ClearFocus")
        view.commitFloor(self)
    end
    local step = view.floorStep(self:CraftBomFloor() or 0, dir)
    if step == false then return false end
    if box ~= nil then box:SetCopper(step) end
    return self:SetCraftBomFloor(step)
end

-- The typed floor, taken when the keyboard leaves the box or Enter is pressed: an amount the
-- box cannot read leaves the floor as it was, and the box says it again.
function view.commitFloor(self)
    local box = view.filterRow and view.filterRow.floor or nil
    if box == nil then return end
    local copper = box:GetCopper()
    if copper == nil and box:IsValid() ~= true then
        box:SetCopper(self:CraftBomFloor())
        return
    end
    if copper ~= self:CraftBomFloor() then self:SetCraftBomFloor(copper) end
end

function view.paintFilterRow(self)
    local row = view.filterRow
    if row == nil then return end
    local shown = view.tab == "recipes" and not view.learnShown(self)
    if view.filterShown ~= shown then
        view.filterShown = shown
        setShown(row, shown)
    end
    if not shown then return end
    local box = row.floor
    if box ~= nil and call(box, "HasFocus") ~= true then
        local floor = self:CraftBomFloor()
        if box:GetCopper() ~= floor or box:IsValid() ~= true then box:SetCopper(floor) end
    end
    view.offerFloorEnds(self)
    view.layFilterRow()
end

-- A count press's words: how many it holds back and what the press does, or the count alone
-- (`short`), the press's hover then saying the rest.
function view.filterWords(row, press, short)
    if press == row.under then
        local count = view.recipeUnder or 0
        if short then return BBB.FormatLabel("CRAFT_BOM_UNDER_SHORT", "%d under", count) end
        return BBB.FormatLabel("CRAFT_BOM_UNDER", "%d under · Show", count)
    end
    local count = view.recipeHidden or 0
    if short then return BBB.FormatLabel("CRAFT_BOM_HIDDEN_SHORT", "%d hidden", count) end
    return BBB.FormatLabel("CRAFT_BOM_HIDDEN", "%d hidden · Show all", count)
end

-- The strip's states, widest first: whether the floor's minus and plus and its words stand, and
-- what each count press and the tick at the right end say (whole words, short ones, or nothing).
-- Words give way before a control: the tick says less, then the under press, then the hidden recipes',
-- whose whole words say that a press shows them (each one's hover says its whole words), then the
-- floor's words go (the box's hover names it); then the tick goes, one that is on (`on`) only after the
-- minus and plus; the hidden recipes' press, the only way back to one, is the last to leave. The box
-- stays.
view.FILTER_LADDER = {
    { ends = true, named = true, under = "whole", hidden = "whole", tick = "whole" },
    { ends = true, named = true, under = "whole", hidden = "whole", tick = "short" },
    { ends = true, named = true, under = "short", hidden = "whole", tick = "whole" },
    { ends = true, named = true, under = "short", hidden = "whole", tick = "short" },
    { ends = true, named = true, under = "short", hidden = "short", tick = "whole" },
    { ends = true, named = true, under = "short", hidden = "short", tick = "short" },
    { ends = true, under = "short", hidden = "short", tick = "whole" },
    { ends = true, under = "short", hidden = "short", tick = "short" },
    { under = "short", hidden = "short", tick = "short", on = true },
    { ends = true, under = "short", hidden = "short" },
    { under = "short", hidden = "short" },
    { hidden = "short" },
    {},
}

-- While the pointer rests on the strip, the presses' and the tick's states from the edge of what
-- stays where it stands: a tick that is off gives way first, then the under press, and the hidden
-- recipes' press, which stood in the same room before, never leaves.
view.FILTER_HELD = {
    { under = "whole", hidden = "whole", tick = "whole" },
    { under = "whole", hidden = "whole", tick = "short" },
    { under = "short", hidden = "whole", tick = "whole" },
    { under = "short", hidden = "whole", tick = "short" },
    { under = "short", hidden = "short", tick = "whole" },
    { under = "short", hidden = "short", tick = "short" },
    { hidden = "short", tick = "short", on = true },
    { under = "short", hidden = "short" },
    { hidden = "short" },
    {},
}

-- The row from its left: the floor's words, its box between the stepper's minus and plus,
-- then each count press the paint offers, and the tick at its right end (`view.layMakeable`), in the
-- first state of `view.FILTER_LADDER` the row holds; the box's hover still names the floor and each
-- press's hover says its whole words.
-- NOTHING MOVES UNDER THE POINTER: while it is anywhere on the strip, the strip is laid again
-- only for a change the player's own click on it made (`view.filterClicked`), and then only
-- right of the control clicked, which keeps its place with everything left of it; else once
-- the pointer has left the strip (`view.watchFilterRow`).
function view.layFilterRow()
    local row = view.filterRow
    if row == nil or not callable(UI.TextWidth) then return end
    local clicked = view.filterClicked
    local width = tonumber(call(row, "GetWidth")) or 0
    local laid = row.laid
    local over = laid ~= nil and laid.width == width and call(row, "IsVisible") == true
        and BBB.PlainValue(call(row, "IsMouseOver")) == true
    view.watchFilterRow(row, over)
    if over and (clicked == nil or clicked == row.makeable) then return end
    local gap, small = themeSpace("md", 8), themeSpace("sm", 4)
    local words = row.floorLabel ~= nil and math.ceil(UI.TextWidth(row.floorLabel, 0) or 0) or 0
    local box = row.floor ~= nil and (UI.MoneyInputWidth(row.floor, 110) or 110) or 0
    local xs = themeSpace("xs", 2)
    local stepped = row.floorDown ~= nil and row.floorUp ~= nil
    local ends = stepped and 2 * ((tonumber(call(row.floorDown, "GetWidth")) or 0) + xs) or 0
    local offered = { under = row.under ~= nil and (view.recipeUnder or 0) > 0,
        hidden = row.hidden ~= nil and (view.recipeHidden or 0) > 0 }
    local presses = { { key = "under", press = row.under }, { key = "hidden", press = row.hidden } }
    -- Where each press laid from `from` on in `state` ends, each press's words set to it;
    -- `after`, the press the laying starts past (the ones before it are left as they stand).
    local function pressesNeed(state, from, after)
        local x, past = from, after == nil
        for _, each in ipairs(presses) do
            local say, press = offered[each.key] and state[each.key] or nil, each.press
            if past and say ~= nil then
                local short = say == "short"
                press:SetWords(function() return view.filterWords(row, press, short) end)
                x = x + gap + press:FitWidth()
            end
            past = past or press == after
        end
        return x
    end
    -- Lay them so, noting where each shown one ends in `rights`.
    local function layPresses(state, from, after, rights)
        local x, past = from, after == nil
        for _, each in ipairs(presses) do
            local press = each.press
            if past then
                local up = offered[each.key] and state[each.key] ~= nil
                setShown(press, up)
                rights[press] = nil
                if up then
                    call(press, "ClearAllPoints")
                    call(press, "SetPoint", "LEFT", row, "LEFT", x + gap, 0)
                    x = x + gap + (tonumber(call(press, "GetWidth")) or 0)
                    rights[press] = x
                end
            elseif press == after and not offered[each.key] then
                setShown(press, false)
            end
            past = past or press == after
        end
    end
    if over then
        -- The press clicked keeps its place, and those left of it; a press gone leaves its room.
        local after = (clicked == row.under or clicked == row.hidden) and clicked or nil
        local from = after ~= nil and laid.rights[after] or laid.edge
        if from == nil then return end
        local chosen = view.FILTER_HELD[#view.FILTER_HELD]
        for _, state in ipairs(view.FILTER_HELD) do
            if (not state.on or view.makeable)
                and pressesNeed(state, from, after) + view.makeableNeed(row, state.tick) <= width then
                chosen = state
                break
            end
        end
        pressesNeed(chosen, from, after)
        layPresses(chosen, from, after, laid.rights)
        view.layMakeable(row, width, chosen.tick)
        return
    end
    -- What the row takes in `state`, each press's words set to it.
    local function need(state)
        local left = box + (state.ends and ends or 0)
            + (state.named and words > 0 and words + small or 0)
        return pressesNeed(state, left) + view.makeableNeed(row, state.tick)
    end
    local ladder = view.FILTER_LADDER
    local chosen = ladder[1]
    if width > 0 then
        chosen = ladder[#ladder]
        for _, state in ipairs(ladder) do
            if (not state.on or view.makeable) and need(state) <= width then
                chosen = state
                break
            end
        end
    end
    need(chosen)
    view.layMakeable(row, width, chosen.tick)
    local named, stands = chosen.named == true and words > 0, stepped and chosen.ends == true
    setShown(row.floorLabel, named)
    setShown(row.floorDown, stands)
    setShown(row.floorUp, stands)
    local x = 0
    if named then
        call(row.floorLabel, "ClearAllPoints")
        call(row.floorLabel, "SetPoint", "LEFT", row, "LEFT", 0, 0)
        x = words + small
    end
    if stands then
        call(row.floorDown, "ClearAllPoints")
        call(row.floorDown, "SetPoint", "LEFT", row, "LEFT", x, 0)
        x = x + ends / 2
    end
    if row.floor ~= nil then
        call(row.floor, "ClearAllPoints")
        call(row.floor, "SetPoint", "LEFT", row, "LEFT", x, 0)
        call(row.floor, "SetWidth", box)
        x = x + box
    end
    if stands then
        call(row.floorUp, "ClearAllPoints")
        call(row.floorUp, "SetPoint", "LEFT", row, "LEFT", x + xs, 0)
        x = x + ends / 2
    end
    row.laid = { width = width, edge = x, rights = {} }
    layPresses(chosen, x, nil, row.laid.rights)
end

-- While a layout of the strip is owed to the pointer resting on it, one script a frame looks
-- for the pointer to leave the strip, then lays it again; none runs otherwise.
function view.watchFilterRow(row, on)
    if (row.watching == true) == (on == true) then return end
    row.watching = on == true or nil
    call(row, "SetScript", "OnUpdate", on and function(self)
        if BBB.PlainValue(call(self, "IsMouseOver")) ~= true then view.layFilterRow() end
    end or nil)
end

-- The player's own press on a Recipes head is the one write of the order the view on screen
-- keeps, and on the Known view, for a Known column, of the order it opens on; the order a paint
-- puts on the list (`view.sortView`, CraftRows.lua) goes through the list's own SortBy and writes
-- nothing.
function view.holdRecipeSort(list)
    if BBB.FIRST_OPEN ~= true or type(list) ~= "table" or not callable(list.SortBy) then return end
    local sortBy = list.SortBy
    view.bomSortBy = sortBy
    list.SortBy = function(self, key, dir)
        local answer = sortBy(self, key, dir)
        if not answer then return answer end
        local way = call(self, "SortDirection") == "desc" and "desc" or "asc"
        view.sorts[view.viewName(BBB)] = { key = key, dir = way }
        if view.SORT_KEYS[key] and not view.learnShown(BBB) then
            local sort = ("%s:%s"):format(key, way)
            local held = view.recipeChoices(BBB)
            if not (held ~= nil and held.sort == sort) then
                view.saveRecipeChoice(BBB, "sort", sort)
            end
        end
        -- The overview band stands or not by the order.
        scheduleRefresh()
        return answer
    end
end

-- ── The Queue tab's totals (Retail and WoW Forever) ─────────────────────────
-- One line under the queue's detail: what its crafts' materials still to buy cost and what the
-- player's own rows bring, dated by the oldest price behind either. Both are the queue's own:
-- every material bought (nothing made), and what one queued craft takes of what another makes
-- neither bought nor sold. No line where none of the player's own rows is priced; no profit
-- where one of them is not.
function view.buildQueueTotals(pane, host)
    if BBB.FIRST_OPEN ~= true or pane == nil then return nil end
    local line = UI.Frame(host, { height = PANE.MONEY_HEIGHT })
    if line == nil then return nil end
    pane.totals, view.queueTotals = line, line
    line.buyName = UI.Label(line, { font = "small", color = "text.mid" })
    line.buy = UI.MoneyText(line, { justify = "LEFT" })
    line.profitName = UI.Label(line, { font = "small", color = "text.mid" })
    line.profit = UI.MoneyText(line, { justify = "LEFT" })
    line.stamp = UI.Label(line, { font = "small", color = "text.low", justify = "LEFT" })
    setShown(line, false)
    pane:Add(line, { height = PANE.MONEY_HEIGHT })
    call(line, "SetScript", "OnSizeChanged", function() view.layQueueTotals() end)
    return line
end

-- `memo`'s own reads, with CraftRowMath making nothing (CraftQueue.lua's `make`), so one
-- paint reads each item once whichever asks.
function view.boughtMemo(memo)
    if type(memo) ~= "table" then return memo end
    return setmetatable({ make = false }, { __index = memo, __newindex = memo })
end

-- A recipe's product, or nil where it makes none or names it among its own materials: what
-- its crafts make for another craft of the queue.
function view.madeForOthers(input)
    local output = tonumber(input.outputItemId)
    for _, reagent in ipairs(output ~= nil and input.reagents or {}) do
        if tonumber(reagent.itemId) == output then return nil end
    end
    return output
end

-- One material of the player's own rows in `priced` (item id -> how they count it): the made
-- part where every row taking it makes it at one figure, "bought" where every one buys it,
-- false where they differ. Where the price alone decides in every one of them the part is in `open`
-- too, since what they take together decides then (CraftPlan.lua), and rows of unlike counts never
-- differ; two makers, or two costs, are no one answer.
function view.notePriced(priced, open, itemId, part)
    local id = tonumber(itemId)
    if id == nil then return end
    local figure = type(part) == "table" and part.figure or nil
    local way = type(figure) == "table" and figure.basis == "made" and part or "bought"
    local held = priced[id]
    local free = type(part) == "table" and part.flip == true and part.choice == nil
    if held == nil or not free then open[id] = free and part or false end
    if held ~= nil and open[id] then
        local made = open[id].made
        if made.maker ~= part.made.maker or made.copper ~= part.made.copper then
            open[id], priced[id] = false, false
        end
        return
    end
    if held == nil then
        priced[id] = way
    elseif held ~= false and held ~= way and (held == "bought" or way == "bought"
        or held.figure.copper ~= way.figure.copper or held.pricedId ~= way.pricedId) then
        priced[id] = false
    end
end

-- One own queue row as the totals read it, by the figures the row itself shows (its
-- `math`, make-or-buy included): its crafts, input and sums, and the units of its product it
-- makes, added to `made` (item id -> units) where another craft could take them. A row with no
-- figure on screen, or none the client could count, carries no sums.
function view.queueFlow(self, row, made)
    local flow = { crafts = tonumber(row.remaining) or 0 }
    local sums = row.figures and row.readable and type(row.math) == "table" and row.math or nil
    if sums == nil then return flow end
    local input = view.rowInput(self, row)
    if sums.noOutput then input.outputItemId = nil end
    flow.input, flow.sums = input, sums
    local output = tonumber(input.outputItemId)
    if output ~= nil and flow.crafts > 0 then
        flow.output, flow.units = output, flow.crafts * (tonumber(sums.outputQty) or 1)
        if view.madeForOthers(input) ~= nil then made[output] = (made[output] or 0) + flow.units end
    end
    return flow
end

-- What one slot of `crafts` crafts still buys once the queue's own crafts' units in `pool`
-- fill it (taken from the pool): units of its priced tier, or whole crafts for a slot whose
-- tiers take counts of their own.
function view.queueSlotLeft(reagent, crafts, pool)
    local qty = tonumber(reagent.qty) or 0
    local ids = { tonumber(reagent.itemId) }
    for _, other in ipairs(type(reagent.alternatives) == "table" and reagent.alternatives or {}) do
        ids[#ids + 1] = tonumber(other)
    end
    local counts = type(reagent.tierQty) == "table" and reagent.tierQty or nil
    local left = counts and crafts or crafts * qty
    for _, id in ipairs(ids) do
        local per = counts and (tonumber(counts[id]) or qty) or 1
        local have = id and pool[id] or 0
        if left > 0 and per >= 1 and have >= per then
            local take = math.min(left, math.floor(have / per))
            pool[id] = have - take * per
            left = left - take
        end
    end
    return left, counts ~= nil
end

-- The queue's profit over `flows` and what they make (`made`): each slot's materials the
-- queue's own crafts do not make, at the row's own figure, and each product no queued craft
-- takes, sold where the row counts it. A row that makes no item (an enchant) leaves it unpriced.
-- Answers the profit, the rows priced and unpriced, and the figures behind it.
function view.queueProfit(flows, made)
    local pool, parts, profit, priced, unpriced = {}, {}, 0, 0, 0
    for id, units in pairs(made) do pool[id] = units end
    for _, flow in ipairs(flows) do
        flow.ok = flow.sums ~= nil and flow.output ~= nil
        local reagents, at = flow.ok and flow.input.reagents or {}, 1
        for _, part in ipairs(flow.ok and flow.sums.parts or {}) do
            local reagent = reagents[at]
            while reagent ~= nil and (type(reagent) ~= "table" or reagent.optional == true
                or tonumber(reagent.itemId) ~= part.itemId) do
                at = at + 1
                reagent = reagents[at]
            end
            at = at + 1
            local left, crafts = 0, false
            if reagent ~= nil then left, crafts = view.queueSlotLeft(reagent, flow.crafts, pool) end
            if reagent == nil or (left > 0 and part.figure == nil) then
                flow.ok = false
            elseif left > 0 then
                profit = profit - left * part.figure.copper * (crafts and part.qty or 1)
                parts[#parts + 1] = { figure = part.figure }
            end
        end
    end
    local taken = {}
    for id, units in pairs(made) do taken[id] = units - (pool[id] or 0) end
    for _, flow in ipairs(flows) do
        if flow.ok and flow.output ~= nil then
            local share = math.min(flow.units, taken[flow.output] or 0)
            taken[flow.output] = (taken[flow.output] or 0) - share
            local leaving = flow.units - share
            local per, sale = tonumber(flow.sums.outputQty) or 1, flow.sums.sale
            if leaving > 0 and sale == "vendor" then
                profit = profit + math.floor(leaving * flow.sums.vendor / per)
            elseif leaving > 0 and (sale ~= "auction" or flow.sums.value == nil) then
                flow.ok = false
            elseif leaving > 0 then
                profit = profit + math.floor(leaving * (flow.sums.value - flow.sums.cut) / per)
                parts[#parts + 1] = { figure = flow.sums.valueFigure }
            end
        end
        if flow.ok then priced = priced + 1 else unpriced = unpriced + 1 end
    end
    return profit, priced, unpriced, parts
end

--- The Queue tab's two totals over `rows` (a `BBB:CraftQueueViewRows` reading) and the
--- paint's `carried` and `memo`: `{ toBuy, profit, stamp }`, or nil where no row of the
--- player's own is priced. `profit` is the sum of the player's own rows as each shows it, but
--- for the units one queued craft makes and another takes: those are neither sold by their
--- maker nor paid for by the craft that takes them, the maker's own materials counted once; and each
--- station and tool the queue still has to get is paid for once, as the picked row's profit pays for
--- its own; nil where a row of the player's own, or one of those, leaves it unpriced. `toBuy` is the
--- Materials tab's total, nil where nothing is short.
function BBB:CraftQueueTotals(rows, carried, memo)
    local flows, made = {}, {}
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        if row.origin == "local" and row.part == nil then
            flows[#flows + 1] = view.queueFlow(self, row, made)
        end
    end
    local profit, priced, unpriced, parts = view.queueProfit(flows, made)
    if priced == 0 then return nil end
    local needRows, needs = self:CraftNeedsRows(carried, memo, rows)
    local toBuy, more = nil, nil
    for _, item in ipairs(rows.plan ~= nil and rows.plan.toGet or {}) do
        local figure = self:CraftQuote(item, memo, true)
        profit = profit ~= nil and figure ~= nil and profit - figure.copper or nil
    end
    if type(needs) == "table" and needs.figures and (tonumber(needs.total) or 0) > 0 then
        toBuy = needs.total
        for _, need in ipairs(needRows) do
            if (need.short or 0) > 0 then parts[#parts + 1] = { figure = need.figure } end
        end
        if (tonumber(needs.unpriced) or 0) > 0 then
            more = BBB.FormatLabel("CRAFT_NEEDS_UNPRICED", "plus %d with no price", needs.unpriced)
        end
    end
    if toBuy == nil and unpriced > 0 then return nil end
    local stamp = view.oldestText(self, { parts = parts })
    if more ~= nil then stamp = stamp ~= nil and (stamp .. BBB.JoinSeparator() .. more) or more end
    return { toBuy = toBuy, profit = unpriced == 0 and profit or nil, stamp = stamp }
end

function view.paintQueueTotals(self, rows, carried, memo)
    local line = view.queueTotals
    if line == nil then return end
    local sums = view.tab == "queue" and self:CraftQueueTotals(rows, carried, memo) or nil
    -- What the pane lays, unless it has no room for it (`view.holdQueueFit`).
    line.wanted = sums ~= nil
    setShown(line, sums ~= nil)
    if sums == nil then return end
    line.buyName:SetUntrusted(label("CRAFT_COL_SHORT_COST", "To buy"))
    line.buy:SetCopper(sums.toBuy)
    setShown(line.buyName, sums.toBuy ~= nil)
    setShown(line.buy, sums.toBuy ~= nil)
    local loss = sums.profit ~= nil and sums.profit < 0
    line.profitName:SetUntrusted(loss and label("CRAFT_QUEUE_TOTAL_LOSS", "Loss")
        or label("CRAFT_QUEUE_TOTAL_PROFIT", "Profit"))
    line.profit:SetCopper(sums.profit ~= nil and (loss and -sums.profit or sums.profit) or nil)
    setShown(line.profitName, sums.profit ~= nil)
    setShown(line.profit, sums.profit ~= nil)
    line.stamp:SetUntrusted(sums.stamp)
    view.layQueueTotals()
end

-- The line from its left: each name and its figure, then the stamp to the line's end.
function view.layQueueTotals()
    local line = view.queueTotals
    if line == nil or not callable(UI.TextWidth) then return end
    local gap, small = themeSpace("md", 8), themeSpace("sm", 4)
    local x = 0
    for _, pair in ipairs({ { line.buyName, line.buy }, { line.profitName, line.profit } }) do
        if call(pair[2], "IsShown") == true then
            for index = 1, 2 do
                local region = pair[index]
                local words = UI.TextWidth(region, 0) or 0
                local width = math.ceil(words)
                if index == 1 and callable(UI.FaceRoom) then width = width + UI.FaceRoom(words) end
                call(region, "ClearAllPoints")
                call(region, "SetPoint", "LEFT", line, "LEFT", x, 0)
                call(region, "SetWidth", width)
                x = x + width + (index == 1 and small or gap)
            end
        end
    end
    call(line.stamp, "ClearAllPoints")
    call(line.stamp, "SetPoint", "LEFT", line, "LEFT", x, 0)
    call(line.stamp, "SetPoint", "RIGHT", line, "RIGHT", 0, 0)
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

--- Fit the title row: the heading as wide as its words, never under its declared width,
--- and the counts in what is left (they keep their whole width; the heading gives way
--- down to its declared width). Runs with the search boxes.
function view.fitHeading(self, rowWidth)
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

-- The least a search box takes: its one-word hint beside its icon, measured on the
-- section's hidden probe; its declared width where nothing measures.
function view.searchFloor()
    local probe = view.ageProbe
    if probe == nil or not callable(UI.TextWidth) or not callable(UI.SearchShortPlaceholder) then
        return METRICS.SEARCH_WIDTH
    end
    probe:SetUntrusted(UI.SearchShortPlaceholder())
    local need = UI.TextWidth(probe, 0) + METRICS.SEARCH_ICON_ROOM
    probe:Clear()
    return math.ceil(need)
end

-- The lists' search boxes share the tab row's right end; only the tab on screen's shows.
-- Each is as wide as its hint needs within the room the tabs leave; the hint itself is the
-- box's to fit (`UI.SearchBox:FitPlaceholder`). On a client with the To learn chips, the
-- profession chooser and then the chips give way before the box goes under its one word
-- (`chooser.fit`, `view.fitLearnChips`, `view.placeLearnChips`); elsewhere the row is laid as it
-- always was.
local function paintSearchBoxes()
    local rowWidth = view.tabRowWidth or stackWidth(view.stack)
    view.fitHeading(BBB, rowWidth)
    -- The tabs are as wide as their words (the bar's `fit`), so the room left is read
    -- off the bar itself.
    local tabsWidth = view.tabs ~= nil and tonumber(call(view.tabs, "GetWidth")) or nil
    if tabsWidth == nil then
        local tabs = visibleTabs()
        tabsWidth = tabs * METRICS.TAB_WIDTH + (tabs - 1) * themeSpace("sm", 4)
    end
    local room = rowWidth and (rowWidth - tabsWidth - themeSpace("sm", 4)) or nil
    local floor = view.learnChips ~= nil and room ~= nil and view.searchFloor() or nil
    if floor ~= nil then
        -- The chooser narrows, never under its caption's words, and goes; then the chips take
        -- a row of their own, or go where there is no All (Retail): the search box keeps the
        -- room its one word needs. Where the chips stand beside the box but the chooser stands
        -- whole only once they leave, they take that row too.
        local gap = themeSpace("md", 8)
        local chipsRoom = view.learnChips:Width() + gap
        local need = chooser.wanted and chooser.need() or nil
        if view.tab == "recipes" then
            local beside = room - chipsRoom >= floor
            -- Where they would cost the box its one word, the three chips take a row of their own.
            local own = not beside and view.learnChips:Chip("all") ~= nil
            view.fitLearnChips(beside or own)
            view.placeLearnChips(view.holdLearnPlace((own or (beside and need ~= nil
                and room - chipsRoom - gap - floor < need and room - gap - floor >= need))
                and "row" or "beside"))
        end
        if view.learnChipsShown and view.learnPlace ~= "row" then
            room = room - chipsRoom
        end
        if chooser.wanted then
            local width = math.min(chooser.WIDTH, math.floor(room - gap - floor))
            chooser.fit(width >= need)
            if chooser.shown then
                if chooser.width ~= width then
                    chooser.width = width
                    call(chooser.button, "SetWidth", width)
                end
                room = room - width - themeSpace("md", 8)
            end
        end
    elseif room ~= nil and chooser.shown then
        room = room - chooser.WIDTH - themeSpace("md", 8)
    end
    if room ~= nil and view.extra ~= nil and view.tab == view.extra.id then
        room = room - view.extra.room(room, floor or view.searchFloor())
    end
    for i = 1, #TABS do
        local tab = TABS[i]
        local list = view[SEARCH_LIST[tab]]
        local box = list and callable(list.SearchBox) and list:SearchBox() or nil
        if box ~= nil then
            local wanted = tab == view.tab and callable(list.IsFilterable)
                and list:IsFilterable() == true
            if wanted and floor ~= nil and room < floor then
                -- No room beside the tabs alone for its one word: the box steps away and keeps
                -- its query, which it shows again when it comes back.
                wanted = false
            end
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
-- A paint that drew figures arms the shared retraction (`UI.ArmPriceRetraction`), one
-- repaint when the open window ends; a paint that drew none stands it down.
local function armRetraction(self, drewFigures)
    if drewFigures and callable(self.CraftNoteFiguresShown) then self:CraftNoteFiguresShown() end
    local owner = view.container
    if owner == nil then return end
    if drewFigures and callable(UI.ArmPriceRetraction) then
        pcall(UI.ArmPriceRetraction, owner, function() BBB:RefreshCraftingSection() end)
    elseif callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, owner)
    end
end

-- ── Painting ────────────────────────────────────────────────────────────────

--- Whether Shop missing takes Craft next's place on the Queue tab: some row is the player's own (a
--- plan's tasks alone ask for no price), no listed row can be crafted now, the row the bar is over
--- (`chosen`, nil for none) waits on materials and nothing else, and the queue is short of something.
--- Answers `{ short, writes, heldOn }` (`view.shopWrites`), or nil.
function view.shopPlace(self, rows, chosen, carried, memo)
    if view.queueShop == nil or view.shopWrites == nil or laneInFlight(self, "queueLocal") then
        return nil
    end
    local own = false
    for index = 1, #rows do
        if self:CraftQueueRowStartable(rows[index]) then return nil end
        own = own or (rows[index].origin == "local" and rows[index].part == nil)
    end
    if not own then return nil end
    local over = chosen or nextLocalRow(rows)
    if over ~= nil and (over.origin ~= "local" or (over.status ~= "short" and over.status ~= "parts")
        or laneHeld("queueLocal", over.recipeKey)) then
        return nil
    end
    local short, writes, heldOn = view.shopWrites(self, rows, view.planOf(self, rows, carried, memo))
    if short == 0 and writes == 0 then return nil end
    return { short = short, writes = writes, heldOn = heldOn }
end

-- The seconds left of the settle time Shop missing stands not ready in where Craft next stood at
-- the last paint, so the second click of a pair never lands on it; 0 once it has passed.
function view.shopDwell()
    local at = view.shopStoodAt
    if at == nil then return 0 end
    local now = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
    local left = now ~= nil and at + (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4) - now or 0
    return left > 0 and left or 0
end

--- Stand Shop missing in the local bar's primary slot for `view.shopHere`, or give the slot back
--- to the craft press where it has left, which then takes no click until it has stood there a moment.
function view.seatShop(self)
    local bar, press, here = view.queueLocalBar, view.queueShop, view.shopHere
    if bar == nil or press == nil or not callable(bar.Primary) then return end
    if here == nil then
        view.shopStoodAt = nil
        if bar:Primary() == press then
            call(bar, "SetPrimary", lanePress(self, "queueLocal"))
            if callable(self.CraftLocalPressMoved) then self:CraftLocalPressMoved("queue") end
        end
        return
    end
    if bar:Primary() ~= press then
        view.shopStoodAt = view.craftStood and tonumber(BBB.ClientCall(rawget(_G, "GetTime"))) or nil
        call(bar, "SetPrimary", press)
        call(bar, "SetState", "idle")
    end
    view.offerShop(press, here.short, here.writes, here.heldOn)
    local left = view.shopDwell()
    if left > 0 then
        call(press, "SetUIEnabled", false)
        BBB.ClientAfter(left, function() scheduleRefresh() end)
    end
end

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
    local armable = planRow ~= nil and paintPane(self, planRow) or false
    view.withBarHeld(view.bar, view.paintPlanBar, self, planRow, armable)
    view.withBarHeld(view.queueLocalBar, view.paintLocalBar, self, localRow, planRow, queueRow)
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

--- The plan lane's bar over a selected task (`armable`: its pane has an action), laid
--- out once (`view.withBarHeld`).
function view.paintPlanBar(self, planRow, armable)
    local held = false
    if planRow ~= nil then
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
            local word = view.elsewhereWord(planRow)
            standDownLane(self, "queue", "guided", function()
                return self:CraftPressText(word)
            end)
        elseif laneHeld("queue", planRow.taskUid) then
            held = standDownLane(self, "queue", "unknown", unknownText)
        elseif armableLane(self, "queue", planRow.taskUid,
                { castLimit = planRow.casts, taskRevision = planRow.revision })
            and callable(self.CraftArmConfirm) then
            -- Arm the affordance for this row only; arming never triggers a click.
            pcall(self.CraftArmConfirm, self, planRow)
            sayAgain("queue", planRow.taskUid)
        end
    else
        said.queue = nil
        disarmLane(self, "queue")
    end
    -- No item on the bar over a selected row: the pane above already titles it.
    paintBar(self, view.bar, "queue", armable or laneInFlight(self, "queue"), nil, queueNote)
    paintCheck(view.bar, held, view.checkQueue, nil)
end

--- The local lane's bar over the player's own row (selected, or the next ready one),
--- with its Remove and Clear queue presses, laid out once (`view.withBarHeld`).
function view.paintLocalBar(self, localRow, planRow, queueRow)
    local localHeld, localShown = false, false
    view.queueLocalKey = localRow and localRow.recipeKey or nil
    -- A part's row is worked out from the queue: there is nothing of the player's to remove.
    view.queueRemoveKey = localRow and localRow.part == nil and localRow.recipeKey or nil
    if view.shopHere ~= nil then
        localShown = true
        said.queueLocal = nil
        disarmLane(self, "queueLocal")
    elseif localRow ~= nil then
        localShown = true
        local request = self:CraftQueueLocalRequest(localRow)
        if localRow.status == "elsewhere" then
            -- The Recipes tab's own stand-down for the same recipe: no press, and the
            -- bar says where it is made (and, for a recipe with a quality slot, why).
            local word = view.elsewhereWord(localRow)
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
            local okArm, armed, refusal, diff =
                pcall(self.CraftArmLocalConfirm, self, request, "queue")
            if not okArm then
                setLocalCraftReason(view.queueLocalBar,
                    label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet."))
            end
            local because = (view.waitsOnWindow(refusal)
                and (localRow.status == "wrong-profession" or localRow.status == "no-window"))
                and function() return localBecause(self, localRow) end or nil
            -- No window helps a craft on its cooldown: the bar says when it is ready.
            local cooling = localRow.status == "cooling"
            if cooling then because = function() return view.readyIn(localRow.cooling) end end
            -- What a row short of materials or waiting for its parts lacks stands in the pane right
            -- over the bar: the press greys, and the bar does not say it again.
            if BBB.FIRST_OPEN == true and okArm and armed == false
                and (localRow.status == "short" or localRow.status == "parts") then
                standDownLane(self, "queueLocal", "idle")
            elseif not (okArm
                and ((not cooling and view.offerOpen(self, "queueLocal", localRow.professionLine,
                        because, refusal, diff))
                    or (armed == false
                        and view.standDownRefused(self, "queueLocal", because, refusal, diff)))) then
                view.repaintAfterCooldown(refusal, diff)
                sayAgain("queueLocal", request.key, because)
            end
        end
    else
        said.queueLocal = nil
        disarmLane(self, "queueLocal")
    end
    -- Remove names the row the press is over, or greys with its reason. Clear queue asks
    -- once (up to a hundred rows, no undo): it rests secondary and steps to the danger
    -- kind while armed, since the next press deletes the player's queue.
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
        if view.queueRemoveKey ~= nil then
            remove:SetReason(nil)
        else
            remove:SetReason("CRAFT_QUEUE_REMOVE_NONE", "select a row of your own to remove it.")
        end
    end
    -- The item only while nothing is selected: then it is the one name the bar has for
    -- the row Craft next and Remove act on (marked "next" in its Status cell).
    paintBar(self, view.queueLocalBar, "queueLocal",
        (planRow == nil and localShown) or laneInFlight(self, "queueLocal"),
        (queueRow == nil and localRow and view.clearArmed == nil and view.shopHere == nil)
            and localRow.outputItemId or nil, queueLocalNote)
    paintCheck(view.queueLocalBar, localHeld, view.checkQueueLocal, view.queueRemove)
    view.seatShop(self)
    view.craftStood = localShown and view.shopHere == nil
end

--- Run `paint(...)` with `bar`'s layout held and released once, whatever `paint` does:
--- each of a bar's setters re-lays it whole (UI.ActionBar HoldLayout). Around one bar's
--- own setters only, never a pane or list paint, which would size itself against a bar
--- height not yet laid. Answers `paint`'s first answer.
function view.withBarHeld(bar, paint, a, b, c, d)
    if type(bar) ~= "table" or not callable(bar.HoldLayout)
        or not callable(bar.ReleaseLayout) then
        return paint(a, b, c, d)
    end
    bar:HoldLayout()
    local ok, result = pcall(paint, a, b, c, d)
    bar:ReleaseLayout()
    if not ok then error(result, 0) end
    return result
end

--- The queue row the player has selected, or nil.
function view.chosenRow(self, rows)
    local snap = planSnapshot(self)
    local key = self:CraftSelected(snap and snap.planSequence or nil)
    for index = 1, #rows do
        if key ~= nil and rows[index].key == key then return rows[index] end
    end
    return nil
end

--- Repaint the section from what it reads RIGHT NOW. Safe to call on any build: a
--- section the player has never opened has no view and answers false.
function BBB:RefreshCraftingSection()
    -- Every reason to repaint is a reason the badge may have moved, built or not; a
    -- paint on screen re-reads it again through the shell's state clear below.
    view.announceBadge(self)
    if view.container == nil then return false end

    -- A section nobody can see walks nothing: it marks itself dirty and repaints on show.
    -- It still follows a press in flight, so a craft settled behind a closed window is
    -- settled rather than timed out into "unknown".
    if not sectionVisible() then
        view.dirty = true
        checkFlights(self)
        return false
    end
    view.dirty = false
    -- A press greyed for a need the game names asks again (`view.lookAgain`); this paint says so anew.
    view.greyedFor = nil
    checkFlights(self)

    -- One container walk and one price memo per paint, shared by every tab, so the
    -- figures and counters stand or fall together.
    local carried = self:CraftCarried()
    -- Priced by the profession window's basis, so no two crafting figures for one recipe
    -- disagree.
    local basis = callable(self.CraftOverlayBasis) and self:CraftOverlayBasis() or nil
    view.basis = basis
    local memo = callable(self.CraftQuoteMemo) and self:CraftQuoteMemo(basis, nil, true) or nil
    -- The open window is walked whatever tab is on screen: its rows carry the client's
    -- own names and list seats the queue's rows use. A walk already done costs nothing.
    if callable(self.CraftEnsureLive) then pcall(self.CraftEnsureLive, self) end

    -- ONE read of the plan per paint: the rows are read once and handed to the state,
    -- the provider, the counts, the pane and the receipts.
    local planRows = self:CraftQueueRows(carried) or {}
    local state, detail, total, why = self:CraftQueueState(planRows)
    local rows, localCount = self:CraftQueueViewRows(carried, memo, planRows)
    view.queueRows = rows
    local crafts = view.shareMaterials(self, rows)
    local chosen = view.chosenRow(self, rows)
    view.shopHere = view.tab == "queue" and view.shopPlace(self, rows, chosen, carried, memo) or nil
    -- With Shop missing the next step, no window and no count of crafts is.
    local text = view.shopHere == nil and self:CraftQueueBannerText(rows, localCount, state,
        detail, total, why, crafts) or nil
    -- An empty queue's list says the banner's sentence itself, under its own title and
    -- beside a press that goes to the recipes; the banner is blank then.
    if view.emptyTab(self, "queue", view.list, #rows, view.emptyTitle.queue, text,
            view.showRecipes) and view.tab == "queue" then
        text = nil
    end

    -- The Gather tab's rows are read on every paint: its progress evidence is about the
    -- player's bags, not about which tab was open.
    local gathered = self:CraftGatherRows(carried) or {}
    local gatherState, gatherDone, gatherTotal = self:CraftGatherState(gathered)
    paintGatherTab(self, #gathered > 0)
    -- The Gather tab is in the bar only while it has rows, so its list is empty only
    -- under a search, which says so.
    view.emptyTab(self, "gather", view.gatherList, #gathered, view.emptyTitle.gather, nil)
    if view.tab == "gather" then
        text = self:CraftGatherStateText(gatherState, gatherDone, gatherTotal)
    end

    -- The Recipes tab's rows are read only while it is on screen (they owe no evidence);
    -- leaving it clears its detail.
    local bomTotal, bomMakeable = 0, 0
    local bomRow, waiting = nil, nil
    local pricesOpen = false
    if view.tab == "recipes" then
        -- Known, or the recipes this character could learn (the tab's chip): never both.
        local learning = view.learnShown(self)
        view.followQueue(self, bomSelection.key)
        local bomRows, read, unread = self:CraftBomRows(carried, memo, learning)
        local bomState, bomCount = self:CraftBomState(bomRows)
        pricesOpen = memo ~= nil and self:CraftQuotesUsable(memo)
        local title = view.emptyTitle.recipes
        if learning then
            title, text = view.learnEmpty(self, read, unread)
            if #bomRows > 0 then text = nil end
        else
            text = self:CraftBomStateText(bomState, bomCount)
        end
        local opens = nil
        if #bomRows == 0 and (not learning or title == view.emptyTitle.unread) then
            opens, text = view.opensUnread(self, text)
        end
        if view.emptyTab(self, "recipes", view.bomList, #bomRows, title, text, opens) then
            text = nil
        elseif not pricesOpen then
            text = (text ~= nil and (text .. " ") or "") .. self:CraftNoFiguresText()
        end
        -- The profession chooser narrows the list, its detail, the title row's counts and
        -- the banner, which then says how many of every recipe seen it shows.
        bomRows = chooser.narrow(self, bomRows)
        local _, shownCount = self:CraftBomState(bomRows)
        if bomState == "listing" and chooser.line ~= nil and (shownCount or 0) < (bomCount or 0) then
            local narrowed = BBB.FormatLabel("CRAFT_BOM_LISTING_NARROWED",
                "%d of %d recipes · %s.", shownCount or 0, bomCount or 0, chooser.line)
            text = narrowed .. (text ~= nil and (" " .. text) or "")
        end
        -- Then the recipes this character hid and those under the profit floor (Retail and
        -- WoW Forever, the Known view): the list, its detail and the counts follow.
        bomRows = view.recipeFilters(self, bomRows)
        if #bomRows == 0 and (shownCount or 0) > 0 then
            view.emptyTab(self, "recipes", view.bomList, 0, view.emptyTitle.knownFiltered, nil)
        end
        local _, listed, makeable = self:CraftBomState(bomRows)
        bomTotal, bomMakeable = listed or 0, makeable or 0
        if view.bomProvider and view.bomList then
            view.bomProvider:Fill(bomRows, self)
            view.bomHand(view.bomList, view.bomProvider)
            if view.bomSortBy ~= nil then view.sortView(self, view.bomList) end
        end
        if callable(self.CraftOverviewPaint) then
            self:CraftOverviewPaint(not learning and pricesOpen and view.bandWanted(view.bomList)
                and view.bomShown(bomRows) or nil)
        end
        waiting, bomRow = bomRows, paintBomDetail(self, bomRows, memo)
        view.recipesHeld = nil
        if BBB.FIRST_OPEN == true and bomRow ~= nil and not bomRow.learnRow
            and type(carried) == "table" and type(carried.byId) == "table" then
            view.recipesHeld = tonumber(carried.byId[tonumber(bomRow.outputItemId) or 0])
        end
        view.bomForm()
        mirrorSelection(view.bomList, view.bomProvider, bomSelection.key, "recipes")
    else
        clearBomDetail()
        view.bandOn = nil
        if callable(self.CraftOverviewPaint) then self:CraftOverviewPaint(nil) end
    end
    chooser.paint()
    view.paintLearnChips()
    view.paintFilterRow(self)
    paintBar(self, view.bomBar, "recipes",
        (view.tab == "recipes" and bomRow ~= nil and not bomRow.learnRow)
            or laneInFlight(self, "recipes"),
        nil, recipesNote, view.heldNote)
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
        if view.emptyTab(self, "materials", view.needList, needTotal,
                view.emptyTitle.materials, text, #rows == 0 and view.showRecipes or nil) then
            text = nil
        elseif not pricesOpen then
            text = (text ~= nil and (text .. " ") or "") .. self:CraftNoFiguresText()
        end
        if view.needProvider and view.needList then
            view.needProvider:Fill(needRows, self)
            view.needList:SetProvider(view.needProvider)
        end
        paintNeedsDetail(self, needRows)
        view.withBarHeld(view.needFooter, paintNeedsFooter, self, needRows, needs, rows)
        -- The To buy column, the footer's total and the unit figure: one money form.
        view.needForm()
        mirrorSelection(view.needList, view.needProvider, needSelection.key, "materials")
    else
        view.needRows = nil
    end

    local extraShown, extraText, extraCounts, extraFigures = view.paintExtra(self, carried)
    if extraShown then text, pricesOpen = extraText, extraFigures end

    if view.tab == "queue" and localCount > 0 then
        local anyFigures = false
        for index = 1, #rows do
            if rows[index].origin == "local" and rows[index].figures then anyFigures = true end
        end
        if not anyFigures then
            text = (text ~= nil and (text .. " ") or "") .. self:CraftNoFiguresText()
        end
        pricesOpen = anyFigures
    end
    -- A Clear queue press that asked is dropped by any change to the player's queue
    -- (every other action on the tab drops it where it happens).
    if view.clearArmed and (view.tab ~= "queue" or #view.clearArmed ~= localCount
        or not view.sameQueue(self:CraftQueueLocalRows())) then
        view.clearArmed = nil
    end
    if view.banner then view.banner:SetUntrusted(text) end

    if view.provider and view.list then
        -- The row Craft next acts on is marked "next" in its Status cell when nothing is
        -- selected; a word in the cell, never a selection.
        local target = (view.tab == "queue" and chosen == nil) and nextLocalRow(rows) or nil
        view.provider.nextKey = target and target.key or nil
        view.provider:Fill(rows, self)
        view.queueHand(view.list, view.provider)
        view.queueForm()
    end
    if view.gatherProvider and view.gatherList then
        view.gatherProvider:Fill(gathered, self)
        view.gatherList:SetProvider(view.gatherProvider)
    end
    -- The counts ride the title row (spec section 3.6): the tab's own, never money. The
    -- queue's are crafts, as the banner and the badge count them.
    if view.meta then
        if view.tab == "gather" then
            view.meta:SetUntrusted(self:CraftGatherFooterText(gatherTotal, gatherDone))
        elseif view.tab == "recipes" then
            -- An empty list's state says it; "0 recipes" over it says nothing more.
            local count = nil
            if bomTotal > 0 then
                if view.learnShown(self) then
                    count = self:CraftLearnFooterText(bomTotal)
                elseif view.filterRow ~= nil and view.makeableFits ~= false then
                    count = view.recipeCount(bomTotal)
                else
                    count = self:CraftBomFooterText(bomTotal, bomMakeable)
                end
            end
            view.meta:SetUntrusted(count)
        elseif view.tab == "materials" then
            view.meta:SetUntrusted(needTotal > 0 and self:CraftNeedsFooterText(needTotal, needShort)
                or nil)
        elseif extraShown then
            view.meta:SetUntrusted(extraCounts)
        else
            view.meta:SetUntrusted(self:CraftFooterText(view.queuedCrafts(rows), crafts))
        end
    end
    view.rendered = view.tab or "queue"

    local snapshot = planSnapshot(self)
    if snapshot ~= nil then
        recordShown(self, snapshot, planRows)
        -- A gather row is a row this surface SHOWED too, so it earns the same
        -- event through the same per-(taskUid, revision) dedupe.
        recordShown(self, snapshot, gathered)
        recordGatherProgress(self, snapshot, gathered)
        if state == "adapter-off" then
            recordFamilyBlock(self, snapshot, "adapter_disabled", planRows)
        elseif (state == "not-verified" or state == "blocked") and not familyVerified(self) then
            -- The verdict, not the state word: a blocked task leads the banner but
            -- leaves the family's unverified fact owed.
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
    view.paintQueueTotals(self, rows, carried, memo)
    if view.tab == "queue" then
        waiting = rows
        paintQueueBars(self, rows, queueRow)
    else
        said.queue, said.queueLocal = nil, nil
        clearPane()
        disarmLane(self, "queueLocal")
        paintBar(self, view.bar, "queue", laneInFlight(self, "queue"), nil, queueNote)
        paintBar(self, view.queueLocalBar, "queueLocal", laneInFlight(self, "queueLocal"),
            nil, queueLocalNote)
    end

    if view.lookAgain ~= nil then view.lookAgain(self, waiting) end

    local gatherKey = sequence ~= nil and view.gatherSelected(self, sequence) or nil
    paintGatherTick(self, gathered, gatherKey)

    -- A paint that drew a market figure keeps it honest while shown. (An empty list's
    -- view needs no centring here: UI.List centres its state views itself.)
    armRetraction(self, pricesOpen)

    -- Reflowed before the selection is mirrored: a row scrolled into view against the
    -- list's old height would be scrolled back out by the reflow.
    reflowView()
    mirrorSelection(view.list, view.provider, queueRow and selected or nil, "queue")
    mirrorSelection(view.gatherList, view.gatherProvider, gatherKey, "gather")
    paintSearchBoxes()
    return true
end

repaintQueue = function(self) return self:RefreshCraftingSection() end

-- The profession window's basis prices this section too: a press of its switch, or of the
-- Settings line, repaints the section on the next frame.
if callable(BBB.OnPreferenceChanged) then
    BBB:OnPreferenceChanged(function(id)
        if id == "craft.market" then scheduleRefresh() end
    end)
end

--- Select (or deselect, with nil) a queue row, and repaint. A plan task's selection
--- is the only path that puts the plan's attributed figures on screen. A selection
--- made anywhere but a click on the row (the Tasks section's jump) scrolls the row
--- into view.
function BBB:SelectCraftRow(key)
    view.clearArmed, view.needsSaid = nil, nil
    view.setSelected(self, key, self:CraftPlanSequence())
    if not view.fromList then view.reveal.queue = true end
    self:RefreshCraftingSection()
    return true
end

--- "Remove": take the player's own row the queue bar is over off the queue. A local
--- list edit, so there is nothing to confirm. Answers whether a row went.
function view.queueRemoveShown(self)
    view.clearArmed = nil
    local key = view.queueRemoveKey
    if key == nil or not callable(self.CraftQueueRemove) then return false end
    local ok = self:CraftQueueRemove(key)
    if ok and self:CraftSelected(self:CraftPlanSequence()) == QUEUE_KEY_PREFIX .. key then
        view.setSelected(self, nil, self:CraftPlanSequence())
    end
    self:RefreshCraftingSection()
    return ok == true
end

function view.sameQueue(rows)
    local armed = view.clearArmed
    if not armed or #armed ~= #rows then return false end
    for i, row in ipairs(rows) do
        local old = armed[i]
        if old.key ~= row.key or old.qty ~= row.qty or old.line ~= row.line then return false end
    end
    return true
end

function view.disarmClear()
    if not view.clearArmed then return end
    view.clearArmed = nil
    BBB:RefreshCraftingSection()
end

--- "Clear queue": take every row of the player's own off the queue (the plan's tasks
--- stay). Two presses: the first asks and removes nothing, the second clears; anything
--- else on the tab drops the question, and the second counts only after it has stood a
--- moment (a double-click is one intent). Answers how many rows went.
function view.queueClearShown(self)
    if not callable(self.CraftQueueClear) then return 0 end
    -- Seconds; VendorHistory.lua's CLEAR_CONFIRM_MIN_SECONDS.
    local confirmMinSeconds, confirmMaxSeconds = 0.4, 10
    local okRows, rows = pcall(self.CraftQueueLocalRows, self)
    if not okRows or type(rows) ~= "table" or #rows == 0 then
        view.clearArmed = nil
        return 0
    end
    local now = nil
    if callable(_G.GetTime) then
        local ok, value = pcall(_G.GetTime)
        if ok and type(value) == "number" and value == value then now = value end
    end
    local armedAt = view.clearArmed and view.clearArmed.at
    local age = now and armedAt and now - armedAt
    if not view.sameQueue(rows) or (age and (age < 0 or age > confirmMaxSeconds)) then
        view.clearArmed, rows.at = rows, now
        UI.ExpireConfirmation(view, confirmMaxSeconds, view.disarmClear)
        self:RefreshCraftingSection()
        return 0
    end
    if age and age < confirmMinSeconds then return 0 end
    view.clearArmed = nil
    local removed = self:CraftQueueClear()
    local selected = self:CraftSelected(self:CraftPlanSequence())
    if selected ~= nil and tostring(selected):match("^q:") then
        view.setSelected(self, nil, self:CraftPlanSequence())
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
    view.clearArmed, view.had = nil, nil
    view.tab = wanted
    view.tabChosen = true
    for i = 1, #TABS do
        local pane = view.panes and view.panes[TABS[i]] or nil
        if pane ~= nil then setShown(pane, TABS[i] == wanted) end
    end
    if view.tabs ~= nil then call(view.tabs, "Select", wanted) end
    view.followGround()
    if view.heading ~= nil then call(view.heading, "Refresh") end
    paintSearchBoxes()
    if view.building then return true end
    self:RefreshCraftingSection()
    return true
end

--- Show the recipes of profession `line` this character knows, for this showing of the section
--- alone (`view.had`): the tab, the profession and the view the player had are back once it is
--- left, unless they pick one of the three meanwhile. Answers false for no profession.
function BBB:ShowCraftProfession(line)
    if type(line) ~= "string" or line == "" then return false end
    local had = view.had or { tab = view.tab, line = chooser.line, named = chooser.named, learn = view.learnOn }
    -- No selection crosses from To learn to Known.
    if view.learnOn then view.setBomSelected(self, nil) end
    view.learnOn, chooser.line, chooser.named = false, line, line
    local shown = self:SelectCraftingTab("recipes")
    view.had = had
    return shown
end

-- What the player had before that showing, put back unpainted: the section is being left.
function view.giveBack(self)
    local had = view.had
    if had == nil then return end
    view.had, view.building = nil, true
    view.learnOn, chooser.line, chooser.named = had.learn, had.line, had.named
    self:SelectCraftingTab(had.tab)
    view.building = nil
end

-- ── A tab of another file's ─────────────────────────────────────────────────

--- One tab another file adds before Gather (UI/FavorFrame.lua), taken once and only before the
--- section is built: `{ id, key, fallback, title(), build(pane, kit) -> its list, paint(self,
--- shown, carried) -> banner, counts, whether it drew a figure, room(room, floor) -> the width it
--- takes of the search box's room, leave(self) }`. Answers whether it was taken.
function BBB:RegisterCraftingPane(spec)
    if view.extra ~= nil or view.container ~= nil or TAB_TEXT[spec.id] ~= nil then return false end
    view.extra = spec
    table.insert(TABS, #TABS, spec.id)
    TAB_TEXT[spec.id], SEARCH_LIST[spec.id] = spec.title, "extraList"
    return true
end

function view.buildExtra(container, tabRow, height)
    local extra = view.extra
    if extra == nil then return end
    local kit = BBB:CraftPaneKit(container, SECTION_ID, scheduleRefresh)
    kit.tabs, kit.tabRow, kit.tabHeight = view.tabs, tabRow, height
    kit.searchWidth, kit.listMin = METRICS.SEARCH_WIDTH, METRICS.LIST_MIN
    view.extraList = extra.build(view.panes[extra.id], kit)
end

-- Asked on every paint, so a tab off screen puts away what it stands in the tab row. One whose
-- paint raised shows nothing rather than the figures it held.
function view.paintExtra(self, carried)
    local extra = view.extra
    if extra == nil then return false end
    local shown = view.tab == extra.id
    local ok, banner, counts, drew = pcall(extra.paint, self, shown, carried)
    if not ok then BBB.ClientFault(banner) end
    if shown then setShown(view.panes[extra.id], ok) end
    return shown, ok and banner or nil, ok and counts or nil, ok and drew == true
end

-- ── The registration seam ───────────────────────────────────────────────────

-- The empty tab is a designed state: the list shows its own title over the one sentence
-- saying what to do in game (and a press where the window can do it); the banner stays
-- blank, the heads come down, the detail pane hides. The model is built once per list
-- and read through resolvers; a list emptied by search shows the kit's `noMatchState`.
local function quietEmptyState(tab)
    local model = {
        titleResolver = function() return view.emptyText(BBB, tab, "title") end,
        becauseResolver = function() return view.emptyText(BBB, tab, "because") end,
    }
    view.emptyModels[tab] = model
    return model
end

--- What a tab's empty list says this paint: `part` "title" or "because". nil for a
--- part the tab says nothing in.
function view.emptyText(self, tab, part)
    local entry = view.empty[tab]
    if type(entry) ~= "table" then return nil end
    local value = entry[part]
    if type(value) == "function" then return value() end
    return value
end

--- Say what a tab's list shows while it has no row (`because` a sentence or nil,
--- `action` the model's press or nil), take its column heads down while it has none,
--- and answer whether it is empty. `count` is the rows the paint read for it.
function view.emptyTab(self, tab, list, count, title, because, action)
    count = tonumber(count) or 0
    view.empty[tab] = { title = title, because = because }
    local model = view.emptyModels[tab]
    if model ~= nil then model.action = count == 0 and action or nil end
    -- No heads over a void: a list with no row has no column to name.
    if type(list) == "table" then setShown(list.header, count > 0) end
    return count == 0
end

--- The empty Recipes page's next step, over what is known and what is left to learn: the press that
--- opens the first of the player's professions never read here, under the sentence that leaves the
--- opening to it. `text` stands where none can open one or the open window is another player's
--- book; once the press opened no window, where the player opens it stands beside it. Answers the
--- press's model, or nil, and the sentence.
function view.opensUnread(self, text)
    if not callable(self.ProfessionNeverRead) or not callable(self.ProfessionOpenAction) then
        return nil, text
    end
    local name, line = self:ProfessionNeverRead()
    if name == nil then return nil, text end
    -- The bars' own window presses repaint the page for this one too.
    view.openAction = view.openAction or self:ProfessionOpenAction()
    local can, missed = view.openAction:Aim(name, line)
    if not can then return nil, text end
    if missed then return view.openAction, self:CraftBomStateText("no-recipes", 0) end
    if text == label("CRAFT_BOM_EMPTY_FOREVER",
        "In the Professions window, click one of your professions once to list its"
            .. " recipes here.") then
        text = label("CRAFT_BOM_EMPTY",
            "Open one of your professions once to list its recipes here.")
    end
    return view.openAction, text
end

--- The chosen tab opens into what is under it: the list's header band while the list
--- shows its table, the list's well while a state stands in for it (the band comes down
--- with the heads). Run whenever the band comes or goes and on every tab change.
function view.followGround()
    local tabs = view.tabs
    if tabs == nil or not callable(tabs.SetGround) then return end
    local pane = view.panes and view.panes[view.tab] or nil
    local header = pane and pane.list and pane.list.header or nil
    local token = nil
    -- A pane that stands something of its own under the tab says what it opens into.
    if pane ~= nil and callable(pane.opensInto) then
        token = pane:opensInto()
    elseif header == nil or call(header, "IsShown") ~= true then
        local theme, recipe = UI.Theme, nil
        if type(theme) == "table" and callable(theme.material) then
            local ok, found = pcall(theme.material, "well")
            if ok then recipe = found end
        end
        token = type(recipe) == "table" and recipe.ground or "bg.well"
    end
    if view.ground == token then return end
    view.ground = token
    tabs:SetGround(token)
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

-- The bars' plain presses at the wider of their words, and at that width under each:
-- the line beside them says its sentence in the room a wider floor would have taken.
-- Clear queue's two words, Queue's and Shop this's one; the bars take the widths again.
function view.fitQuiet()
    local clear, shop = view.queueClear, view.bomShop
    if type(clear) == "table" and callable(clear.FitWidth) then
        clear:SetKey("CRAFT_QUEUE_CLEAR_YES", "Yes, clear")
        local width = clear:FitWidth()
        clear:SetKey("CRAFT_QUEUE_CLEAR", "Clear queue")
        width = math.max(width, clear:FitWidth())
        if view.clearArmed then clear:SetKey("CRAFT_QUEUE_CLEAR_YES", "Yes, clear") end
        call(clear, "SetWidth", width)
        local bar = view.queueLocalBar
        if type(bar) == "table" and callable(bar.SetTertiary) then bar:SetTertiary({ clear }) end
    end
    local queue = view.bomQueue
    if type(queue) == "table" and callable(queue.FitWidth) then
        call(queue, "SetWidth", queue:FitWidth())
        local bar = view.bomBar
        if type(bar) == "table" and callable(bar.SetSecondary) then bar:SetSecondary(queue) end
    end
    if type(shop) == "table" and callable(shop.FitWidth) then
        call(shop, "SetWidth", shop:FitWidth())
        local bar = view.bomBar
        if type(bar) == "table" and callable(bar.SetTertiary) then
            local presses = { shop }
            if view.bomTertiary ~= "plan" then presses[2] = view.bomStepper end
            bar:SetTertiary(presses)
        end
    end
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

    -- The section is one measured stack: the title row, a banner that takes no room while
    -- empty, the tab row, and a body whose panes each end in their list, detail and bar.
    -- The tab row stands on the body with no gap, so the chosen tab opens into the list.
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

    -- The hidden probe `view.listColumns` measures the lists' ages on: a label in
    -- the list cells' own face, never shown (a measured string is cleared at once).
    view.ageProbe = UI.Label(container, { hideOnRefusal = false })
    call(view.ageProbe, "Hide")
    -- Its twin in the face a badge draws its word in (`view.badgeWidth`).
    view.badgeProbe = UI.Label(container, { font = "body", hideOnRefusal = false })
    call(view.badgeProbe, "Hide")

    -- The title row: the section and the tab on screen (in UI.SectionHeader's title
    -- step), and the tab's own counts.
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
    -- The counts start where the heading ends (`view.fitHeading` sizes it).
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
    -- The title's own sentence, held under it closer than the tabs are.
    stack:Add(container.banner, { measure = true, gap = "xs" })

    -- The tab row: the tabs on the left, the tab on screen's search box at its right end
    -- (not in the list's header, over the columns).
    local tabRow = UI.Frame(host, { height = tabHeight })
    container.tabRow, view.tabRow = tabRow, tabRow
    -- The search boxes share this row's right end, so they are sized from its width
    -- whenever it changes, not only on the next paint.
    call(tabRow, "SetScript", "OnSizeChanged", function(_, width)
        view.tabRowWidth = tonumber(width)
        paintSearchBoxes()
    end)
    local tabSpecs = {
        { id = "queue", key = "CRAFT_TAB_QUEUE", fallback = "Queue" },
        { id = "recipes", key = "CRAFT_TAB_RECIPES", fallback = "Recipes" },
        { id = "materials", key = "CRAFT_TAB_MATERIALS", fallback = "Materials" },
        { id = "gather", key = "CRAFT_TAB_GATHER", fallback = "Gather" },
    }
    if view.extra ~= nil then table.insert(tabSpecs, #tabSpecs, view.extra) end
    container.tabs = UI.TabBar(tabRow, {
        tabs = tabSpecs,
        -- As wide as their words, as every section's tabs are (the kit's `fit`). The
        -- chosen tab wears the list's header band, the surface it opens into.
        fit = true, tabWidth = METRICS.TAB_WIDTH, ground = "bg.card",
        point = { "TOPLEFT", tabRow, "TOPLEFT", 0, 0 },
        onSelect = function(id)
            if view.tab ~= id then chooser.named = nil end
            BBB:SelectCraftingTab(id)
        end,
    })
    view.tabs = container.tabs
    -- The Gather tab starts OUT of the bar: the first paint puts it in where the plan
    -- carries gather tasks.
    view.gatherShown = false
    if container.tabs ~= nil and callable(container.tabs.SetTabShown) then
        container.tabs:SetTabShown("gather", false)
    end
    -- The Recipes tab's To learn chips and profession chooser, beside the tabs; the
    -- chooser out of the row until a paint finds the list spans two professions.
    view.buildLearnChips(tabRow, container, tabHeight)
    chooser.build(tabRow, container, tabHeight)
    stack:Add(tabRow, { height = tabHeight })

    local body = UI.Frame(host)
    container.body = body
    stack:Add(body, { fill = true, min = METRICS.BODY_MIN, gap = 0 })

    view.panes = {}
    for i = 1, #TABS do
        -- The list's well, the detail card and the action band are separate surfaces.
        local pane = UI.Stack(body, {
            gap = "md",
            point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } },
        })
        view.panes[TABS[i]] = pane
        container["pane_" .. TABS[i]] = pane
    end

    local function listOpts(onPick, emptyState, columnsId)
        return {
            -- The columns the player hides, kept under this name (UI.List `columnsId`).
            columnsId = columnsId,
            search = true, searchParent = tabRow, searchWidth = METRICS.SEARCH_WIDTH,
            searchPoint = { "RIGHT", tabRow, "RIGHT", 0, 0 },
            sectionId = SECTION_ID, emptyState = emptyState, stateFill = true,
            -- A search that matched nothing is not an empty tab: the kit's view says
            -- so and offers Clear search.
            noMatchState = true,
            onSelectionChanged = onPick,
            -- The tab bar stands on the list's band: the chosen tab opens into it.
            headerOpensUp = true,
        }
    end

    -- ── The Gather tab: its list and its tick row ───────────────────────────
    -- Every handle hangs off the pane, so the money fence's frame walk can see the tree.
    local gatherPane = view.panes.gather
    if gatherPane ~= nil then
        local gatherHost = gatherPane:Host()
        gatherPane.list = UI.List(gatherHost,
            listOpts(onGatherPick, quietEmptyState("gather")))
        view.gatherList = gatherPane.list
        if gatherPane.list then
            gatherPane:Add(gatherPane.list, { fill = true, min = METRICS.LIST_MIN })
        end
        -- The tick at the action bar's right end: a plain press, never the commit slot (a
        -- tick is a checklist mark), with its sentence as the context.
        local tickBar = UI.ActionBar(gatherHost, {})
        gatherPane.tickRow, gatherPane.bar = tickBar, tickBar
        if tickBar ~= nil then
            gatherPane.tick = UI.Button(tickBar.slots.secondary, {
                width = 130,
                key = "CRAFT_GATHER_MARK_DONE", fallback = "Mark as done",
                onClick = function() BBB:ToggleCraftGatherRow() end,
            })
            if gatherPane.tick ~= nil then tickBar:SetSecondary(gatherPane.tick) end
            gatherPane.tickReason = tickBar.contextNote
            gatherPane:Add(tickBar, { measure = true })
            view.followBar(tickBar, gatherPane)
        end
        view.gatherTick, view.gatherReason = gatherPane.tick, tickBar
        view.gatherProvider = makeGatherProvider()
    end

    -- ── The Recipes tab: its list, its detail and its bar ─────────────────
    local recipesPane = view.panes.recipes
    if recipesPane ~= nil then
        local recipesHost = recipesPane:Host()
        -- The To learn chips' own row, shown only while they stand on it, and the To learn
        -- view's filters.
        if view.learnChips ~= nil then
            local learnRow = UI.Frame(recipesHost, { height = tabHeight })
            recipesPane.learnRow, view.learnRow = learnRow, learnRow
            if learnRow ~= nil then
                setShown(learnRow, false)
                recipesPane:Add(learnRow, { height = tabHeight })
            end
            view.buildLearnFilters(recipesHost, recipesPane, tabHeight)
        end
        view.buildFilterRow(recipesPane, recipesHost, tabHeight)
        -- The overview band over the Known list (UI/CraftOverviewBand.lua), Retail and WoW Forever.
        if callable(BBB.CraftOverviewBuild) then
            BBB:CraftOverviewBuild(recipesPane, recipesHost, METRICS.LIST_MIN)
        end
        recipesPane.list = UI.List(recipesHost,
            listOpts(onBomPick, quietEmptyState("recipes"), "recipes"))
        view.bomList = recipesPane.list
        view.holdRecipeSort(recipesPane.list)
        if recipesPane.list then
            recipesPane:Add(recipesPane.list, { fill = true, min = METRICS.LIST_MIN, gap = "sm" })
            -- A resize can carry the list across the width a rank's set needs.
            call(recipesPane.list, "HookScript", "OnSizeChanged", function(list, width)
                local provider = view.bomProvider
                if provider == nil or provider.laid == nil then return end
                local fitted = view.bomFit(provider, tonumber(width))
                local stood = provider.soldRule and provider.soldRule.stands
                if fitted ~= provider.columns then
                    provider.columns = fitted
                    call(list, "SetProvider", provider)
                end
                view.bomHold(list, provider)
                -- The detail and the hover say the estimate only where the column is away.
                if view.bomPlace(list, provider, tonumber(width)) ~= (stood == true) then
                    scheduleRefresh()
                end
            end)
        end
        recipesPane.detail = buildBomDetail(recipesHost)
        view.bomDetail = recipesPane.detail
        view.buildHidePress(recipesPane.detail)
        if recipesPane.detail then
            recipesPane:Add(recipesPane.detail, { measure = true })
        end
        local bar = UI.ActionBar(recipesHost, { family = QUEUE_FAMILY })
        recipesPane.bar, view.bomBar = bar, bar
        view.holdPaneForm(recipesPane, view.bomForm)
        view.holdSoldPlace(recipesPane)
        if bar ~= nil then
            recipesPane:Add(bar, { measure = true, pin = "bottom" })
            view.followBar(bar, recipesPane)
            mountPress(bar, function(addon, frame)
                return addon:CraftMountLocalConfirm(frame, nil, "recipes")
            end, LANE_PRESS.recipes.key, ADAPTER_LANE.recipes)
            voiceBar(bar, "recipes")
            -- One action row: the quantity stepper, "Shop this" and "Queue" share the bar
            -- with the Craft press they feed. Queue and Shop this are plain presses: a
            -- list edit and the player's own shopping list, nothing to confirm.
            local queue = UI.Button(bar.slots.secondary, {
                width = 90, key = "CRAFT_RECIPE_QUEUE", fallback = "Queue",
                onClick = function() BBB:CraftBomQueueThis() end,
            })
            local shop = UI.Button(bar.slots.tertiary, {
                width = 110, key = "CRAFT_BOM_SHOP", fallback = "Shop this",
                onClick = function() BBB:CraftBomShopThis() end,
            })
            -- At the bar's own press height, so the row stands as one; mounted, it
            -- follows the bar's row as the bar's width moves it.
            local stepper = UI.Stepper(bar.slots.tertiary, {
                min = 1, max = queueQtyMax(), value = 1, width = 96,
                height = callable(bar.PressHeight) and bar:PressHeight() or themeRow("bar", 24),
                onChange = function(value)
                    view.bomDraft = nil
                    BBB:SetCraftBomQty(value)
                    BBB:RefreshCraftingSection()
                end,
            })
            if stepper and stepper.box then
                call(stepper.box, "HookScript", "OnTextChanged", view.recipeTyped)
                call(stepper.box, "HookScript", "OnEditFocusLost", function()
                    if view.bomDraft ~= nil then
                        view.bomDraft = nil
                        scheduleRefresh()
                    end
                end)
            end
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
            listOpts(onNeedPick, quietEmptyState("materials"), "materials"))
        view.needList = materialsPane.list
        if materialsPane.list then
            materialsPane:Add(materialsPane.list, { fill = true, min = METRICS.LIST_MIN })
        end
        materialsPane.detail = buildNeedsDetail(materialsHost)
        view.needDetail = materialsPane.detail
        if materialsPane.detail then
            materialsPane:Add(materialsPane.detail, { measure = true })
        end
        -- The tab's action at the foot: Shop missing at the bar's right end (a plain
        -- press: it writes the player's own list), the shortfall's cost and oldest price's
        -- age as the context. `footer` keeps its `shop` and `note` handles.
        local footer = UI.ActionBar(materialsHost, {})
        materialsPane.footer, view.needFooter = footer, footer
        if footer ~= nil then
            footer.shop = UI.Button(footer.slots.secondary, {
                width = 130, key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing",
                onClick = function() view.needsShopThis(BBB) end,
            })
            if footer.shop ~= nil then footer:SetSecondary(footer.shop) end
            footer.note = footer.contextNote
            materialsPane:Add(footer, { measure = true })
            view.followBar(footer, materialsPane)
        end
        view.holdPaneForm(materialsPane, view.needForm)
        view.needProvider = makeNeedsProvider()
    end

    -- ── The queue: its list, its pane and its two bars ─────────────────────
    local queuePane = view.panes.queue
    local queueHost = queuePane and queuePane:Host() or host
    container.list = UI.List(queueHost,
        listOpts(onQueuePick, quietEmptyState("queue"), "queue"))
    view.list = container.list
    if queuePane ~= nil then
        queuePane.list = container.list
        if container.list then
            queuePane:Add(container.list, { fill = true, min = METRICS.LIST_MIN })
        end
    end
    -- A resize can carry the list across the width Profit each needs; Age goes with it.
    -- UI.List lays a new size out a frame after it hears it, so the fit asks the list
    -- then, once per resize, over the layout at the new width.
    call(container.list, "HookScript", "OnSizeChanged", function(list)
        if view.fitPending then return end
        view.fitPending = true
        if not BBB.ClientAfter(0, function()
            view.fitPending = nil
            -- A section rebuilt since has a list of its own.
            if list == view.list then view.queueFit(list, view.provider) end
        end) then
            view.fitPending = nil
            view.queueFit(list, view.provider)
        end
    end)
    container.pane = buildPane(queueHost)
    view.pane = container.pane
    -- The list's well takes every unit its detail and bars leave, so a short queue's room
    -- is the well's own, under its rows; the detail sits on the bars at the foot.
    if queuePane ~= nil and container.pane then
        queuePane:Add(container.pane, { measure = true })
    end
    view.buildQueueTotals(queuePane, queueHost)
    local bar = UI.ActionBar(queueHost, { family = QUEUE_FAMILY })
    container.bar, view.bar = bar, bar
    if bar ~= nil then
        if queuePane ~= nil then
            queuePane.bar = bar
            queuePane:Add(bar, { measure = true, pin = "bottom" })
            view.followBar(bar, queuePane)
            view.holdPaneForm(queuePane, view.queueForm)
            view.holdQueueFit(queuePane)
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
            queuePane:Add(localBar, { measure = true, pin = "bottom" })
            view.followBar(localBar, queuePane)
        end
        local remove = UI.Button(localBar.slots.secondary, {
            width = 90, key = "CRAFT_QUEUE_REMOVE", fallback = "Remove",
            onClick = function() view.queueRemoveShown(BBB) end,
        })
        if remove ~= nil then localBar:SetSecondary(remove) end
        container.remove, view.queueRemove = remove, remove
        -- A filled press, so its armed paint can step it to danger (SetKind moves
        -- between the filled kinds only).
        local clear = UI.Button(localBar.slots.tertiary, {
            kind = "secondary", width = 110, key = "CRAFT_QUEUE_CLEAR",
            fallback = "Clear queue",
            onClick = function() view.queueClearShown(BBB) end,
        })
        container.clear, view.queueClear = clear, clear
        view.fitQuiet()
        mountPress(localBar, function(addon, frame)
            return addon:CraftMountLocalConfirm(frame, nil, "queue")
        end, LANE_PRESS.queueLocal.key, ADAPTER_LANE.queueLocal)
        voiceBar(localBar, "queueLocal")
        -- Shop missing, in the craft press's place while nothing on the queue can be crafted
        -- (`view.shopPlace`); the slot at one width under both.
        if view.shopWrites ~= nil then
            local shop = UI.Button(localBar.slots.primary, {
                kind = "primary", width = 120, key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing",
                onClick = function()
                    if view.shopHere == nil or view.shopDwell() > 0 then return end
                    view.clearArmed = nil
                    view.needsShopThis(BBB)
                end,
            })
            call(shop, "Hide")
            container.queueShop, view.queueShop = shop, shop
            call(localBar, "SetPrimaryFamily", { lanePress(self, "queueLocal"), shop })
        end
        local check = UI.Button(localBar.slots.secondary, {
            width = 150, key = "CRAFT_UNKNOWN_CHECKED", fallback = "I checked my bags",
            onClick = function() acknowledgeUnknown("queueLocal") end,
        })
        call(check, "Hide")
        container.localCheck, view.checkQueueLocal = check, check
        setShown(localBar, false)
    end
    if view.pane then clearPane(false) end
    view.buildExtra(container, tabRow, tabHeight)

    -- A list's band comes and goes with its state (the kit's own, and a search that
    -- matched nothing), and the chosen tab's ground follows it.
    view.ground = nil
    for i = 1, #TABS do
        local header = view.panes[TABS[i]] and view.panes[TABS[i]].list
            and view.panes[TABS[i]].list.header or nil
        call(header, "HookScript", "OnShow", view.followGround)
        call(header, "HookScript", "OnHide", view.followGround)
    end

    view.provider = makeProvider()
    view.building = nil
    call(container, "SetScript", "OnShow", onContainerShow)
    -- A text scale that changes under the section: the fitted column widths (the ages,
    -- the Status words) were measured in the old face, so one repaint measures them
    -- again, every rank's set with them. Held on the view, because the broadcast keeps
    -- its listeners weakly.
    if view.themeListener == nil and callable(UI.OnThemeChange) then
        view.themeListener = { OnThemeChanged = function(_, kind)
            if kind == nil or kind == "scale" then
                view.fitQuiet()
                scheduleRefresh()
            end
        end }
        pcall(UI.OnThemeChange, view.themeListener)
    end
    self:SelectCraftingTab(openingTab(self))
    view.tabChosen = nil
    return true
end

-- ── Repainting on the player's own bag change, and following a craft ────────
-- The have/need counters are read in client so a bag change shows at once: one repaint
-- per BAG_UPDATE_DELAYED (the client's own debounce). The cast events are heard only
-- while a press is in flight, and each schedules the repaint, so a cast and its bag
-- change are one paint. A fight's end repaints too: a press greyed in combat
-- (`view.standDownRefused`) has no bag change to wait for. On a private unnamed frame,
-- armed only while the section is active: AceEvent keeps one callback per (addon,
-- event), and Inventory.lua holds this one.
local HEARD_EVENTS = {
    "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED",
    "UPDATE_TRADESKILL_CAST_STOPPED", "PLAYER_REGEN_ENABLED",
}
local UNIT_CAST_EVENTS = {
    UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_INTERRUPTED = true,
    UNIT_SPELLCAST_FAILED = true,
}

local eventFrame, eventsArmed = nil, false

local function onViewEvent(_, event)
    if event == "BAG_UPDATE_DELAYED" or event == "PLAYER_REGEN_ENABLED"
        or anyPressInFlight() then
        scheduleRefresh()
    end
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
    for i = 1, #HEARD_EVENTS do
        local name = HEARD_EVENTS[i]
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
        for i = 1, #HEARD_EVENTS do
            pcall(eventFrame.UnregisterEvent, eventFrame, HEARD_EVENTS[i])
        end
    end
    eventsArmed = false
end

-- One repaint per frame for everything but the player's own press; the frame after first
-- settles a press whose call the adapter has finished observing, seen or not. Without a
-- timer the work runs in the call.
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
    local announce = function() view.announceBadge(BBB) end
    if not callable(after) or not pcall(after, 0, announce) then announce() end
end

--- What the section's nav badge says now: state, count and hover sentence, or nil. A
--- warn badge counts tasks that cannot start; an ok badge the crafts the bags cover now,
--- as the title row and the banner count them (startable only while its profession
--- window is open). One walk per read.
function view.badgeReading(self)
    local rows = self:CraftQueueRows()
    local state, detail, total = self:CraftQueueState(rows)
    local all, own = self:CraftQueueViewRows(nil, nil, rows or {})
    -- Another player's book over the player's own rows: the banner's count, every row it holds
    -- (`CraftQueueBannerText`).
    if (tonumber(own) or 0) > 0 and openProfession() ~= nil and familyEnabled(self) then
        local held = 0
        for index = 1, #all do
            if all[index].why == "foreign_book" then held = held + 1 end
        end
        if held > 0 then
            return "warn", held, self:CraftStateText("blocked", held, #all, "foreign_book")
        end
    end
    if state == "blocked" then
        return "warn", detail, self:CraftStateText(state, detail, total)
    end
    local ready = view.shareMaterials(self, all)
    if ready > 0 then
        return "ok", ready, self:CraftFooterText(view.queuedCrafts(all), ready)
    end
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
    -- The selections are dropped on the way out, so a reopened section never shows a pane
    -- over a replaced plan; the gather ticks stay (the player's answer about their bags)
    -- until the plan replacement sweeps them.
    local sequence = BBB:CraftPlanSequence()
    view.setSelected(BBB, nil, sequence)
    view.setGatherSelected(BBB, nil, sequence)
    -- What the bars said about a last press goes with the selection it was about. An
    -- outcome nobody saw does NOT: it is still unknown when the section reopens.
    said.queue, said.queueLocal, said.recipes = nil, nil, nil
    view.recipesSaid, view.needsSaid = nil, nil
    view.clearArmed = nil
    chooser.close()
    view.giveBack(BBB)
    clearPane()
    disarmLane(BBB, "queueLocal")
    if view.extra ~= nil then view.extra.leave(BBB) end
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
    local state, count = view.badgeReading(BBB)
    return state, count
end

-- The row's hover says the badge in the section's own words (`view.badgeReading`).
entry.badgeText = function()
    local _, _, text = view.badgeReading(BBB)
    return text
end

-- The tab the section's last paint drew, or nil where it has never been painted.
BBB._seams.CraftingRenderedTab = function() return view.rendered end

-- CraftRows.lua and CraftPlan.lua take this file's private table at load, on Retail and WoW
-- Forever; the last of them puts it away.
if BBB.FIRST_OPEN == true then
    view.repaintSoon = scheduleRefresh
    BBB._craftingShared = view
end

-- File scope, as UI/ViewDashboard.lua and Logistics.lua register: the seam holds a
-- registration made before the window opens. Nil under the shell's kill switch, false
-- on an unusable entry; neither raises.
if callable(UI.RegisterSection) then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end

-- A lock pressed or released moves nothing in the bags: the counts follow its notice on the
-- next frame, as a bag change's do, and so does the nav badge.
if type(BBB.Containers) == "table" and callable(BBB.Containers.onLockChange) then
    BBB.Containers.onLockChange(function()
        scheduleRefresh()
        if view.lockBadgeDue then return end
        view.lockBadgeDue = true
        local function announce()
            view.lockBadgeDue = nil
            view.announceBadge(BBB)
        end
        if not BBB.ClientAfter(0, announce) then announce() end
    end)
end
