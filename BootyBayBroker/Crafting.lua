-- The crafting section's shell and its four tabs: Queue, Recipes, Materials and Gather. It performs
-- no client action (`CraftAdapter.lua` owns every press) and reads no price itself: market figures
-- come from `CraftQueue.lua` with their source and age. The player's own queue and the plan's craft
-- tasks share one list and are never summed.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A function, never a resolved string: this file loads before the locale, so every label resolves
-- when it is called.
local label = BBB.LocaleLabel

-- ── The section's frames and private helpers ────────────────────────────────
--
-- Frame handles sit on plain keys, where the tests' frame walk can read them. This file's private
-- helpers hang here too, because the main chunk is at Lua's limit of 200 locals.
local view = { reveal = {}, empty = {}, emptyModels = {}, extras = {},
    emptyTitle = {
        queue = function() return label("CRAFT_QUEUE_EMPTY_TITLE", "Your queue is empty") end,
        recipes = function() return label("CRAFT_BOM_EMPTY_TITLE", "No recipes yet") end,
        materials = function()
            return label("CRAFT_NEEDS_EMPTY_TITLE", "No materials yet")
        end,
        gather = function() return label("CRAFT_GATHER_EMPTY_TITLE", "Nothing to gather") end,
        -- The Recipes tab's To learn view: nothing read yet, or nothing left.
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

-- WoW Forever's Professions key first opens the window on its overview, with no profession picked,
-- so "open a profession window" would ask for a window already shown.
function view.overviewShown()
    local frame = rawget(_G, "ProfessionsFrame")
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and BBB.PlainValue(shown) == true
end

-- ── The kill switch ─────────────────────────────────────────────────────────
--
-- `AppData.lua` loads last and can turn this off. A switched-off section still lists its tasks and
-- says why.
if BBB.CRAFTING_ENABLED == nil then BBB.CRAFTING_ENABLED = true end

-- Must match the id in `UI/Window.lua`'s nav rows; its registry refuses any other.
local SECTION_ID = "crafting"
BBB.CRAFTING_SECTION = SECTION_ID

-- `gather` tasks belong to the Gather tab and never reach the queue.
local QUEUE_KIND = "craft"
local QUEUE_FAMILY = "craft"

-- ── The four tabs ───────────────────────────────────────────────────────────
--
-- Gather is last, so hiding it (it shows only while the plan has gather tasks) leaves no gap.
local TABS = { "queue", "recipes", "materials", "gather" }

-- Each key stays a literal beside its literal fallback, which is what the locale scanner reads.
local TAB_TEXT = {
    queue = function() return label("CRAFT_TAB_QUEUE", "Queue") end,
    recipes = function() return label("CRAFT_TAB_RECIPES", "Recipes") end,
    materials = function() return label("CRAFT_TAB_MATERIALS", "Materials") end,
    gather = function() return label("CRAFT_TAB_GATHER", "Gather") end,
}

-- ── A row's status ──────────────────────────────────────────────────────────
--
-- `short` (`BBB:CraftRowStatusText` says how many): materials the craft cannot draw on, or a station or
-- tool. `parts`: everything short is something the queue makes first. `cooling`: the bags cover it but its
-- cooldown still runs. `elsewhere`: this section cannot press it (an enchant, a quality slot, the separate
-- enchanting window).
local STATUS_TEXT = {
    ready = function() return label("CRAFT_STATUS_READY", "Ready") end,
    parts = function() return label("CRAFT_STATUS_PARTS", "Make parts first") end,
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
    done = function() return label("CRAFT_STATUS_DONE", "Done") end,
    -- Why a blocked row is blocked: one short word per refusal, and "Blocked" for the rest.
    why = {
        wrong_character = function()
            return label("CRAFT_STATUS_OTHER_CHARACTER", "Other character")
        end,
        wrong_realm = function() return label("CRAFT_STATUS_OTHER_REALM", "Other realm") end,
        -- "Paused" when the switch is the one for this addon release.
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
        plan_stale = function() return label("CRAFT_STATUS_STALE", "List out of date") end,
        schema_unsupported = function()
            return label("CRAFT_STATUS_UNREADABLE", "Unreadable")
        end,
        validation_failed = function()
            return label("CRAFT_STATUS_UNREADABLE", "Unreadable")
        end,
        not_listed = function() return label("CRAFT_STATUS_NOT_LISTED", "Not listed") end,
        player_locked = function() return label("ITEM_LOCK_REASON", "Locked") end,
    },
    -- Never color alone: the badge also draws a mark for each tone.
    tone = {
        ready = "ok", done = "ok", short = "warn", blocked = "warn",
        ["wrong-profession"] = "info", ["no-window"] = "info", parts = "info",
        cooling = "info", elsewhere = "muted",
    },
}

--- `short` counts materials, not units; on the other tabs "Short N" counts units of one item.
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

function view.blockedWord(self, row)
    local code = type(row) == "table" and (row.why or row.reason) or nil
    local entry = type(code) == "string" and STATUS_TEXT.why[code] or nil
    if entry then return entry() end
    return self:CraftRowStatusText("blocked")
end

function view.statusTone(self, row)
    if type(row) ~= "table" then return "muted" end
    -- A task the bags cover part of reads "ready 2/3", and one press can start it.
    if row.status == "short" and (tonumber(row.covered) or 0) >= 1 then return "ok" end
    return STATUS_TEXT.tone[row.status] or "muted"
end

--- Done shares Ready's tone, so it needs a mark of its own.
function view.statusMark(row)
    if type(row) == "table" and row.status == "done" then return "done" end
    return nil
end

--- Over a row the bags cover only part of, it says how many of the queued crafts they cover,
--- because that is what a press crafts.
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

--- Whether a press over this row could start a craft now.
function BBB:CraftQueueRowStartable(row)
    if type(row) ~= "table" then return false end
    if row.status == "ready" then return true end
    return row.status == "short" and (tonumber(row.covered) or 0) >= 1
end

-- ── The refusal vocabulary ──────────────────────────────────────────────────
--
-- The craft adapter's sentence, which asks the shared ones too, else a generic one, so that a refusal
-- is never silent.
function BBB:CraftBlockedText(code)
    if type(code) ~= "string" or code == "" then return nil end
    -- Another player's book gets the sentence the press itself would give.
    if code == "foreign_book" and type(self.CraftStopText) == "function" then
        local ok, text = pcall(self.CraftStopText, self, "house_closed",
            { condition = 5, field = "foreign" })
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    if type(self.CraftRefusalText) == "function" then
        local ok, text = pcall(self.CraftRefusalText, self, code)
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
--
-- Every reader in this file goes through here, so an expired plan disappears everywhere on the next
-- paint.
local function planSnapshot(self)
    local reader = self.WorkflowPlanState
    if not callable(reader) then return nil end
    local ok, state = pcall(reader, self)
    if not ok or type(state) ~= "table" then return nil end
    if state.status ~= "active" then return nil end
    return state
end

function BBB:CraftPlanSequence()
    local snapshot = planSnapshot(self)
    return snapshot and snapshot.planSequence or nil
end

-- ── Which profession window is open ─────────────────────────────────────────
--
-- `CraftSchematics.lua` is the one reader, shared with the craft press, so both agree. Nil means no
-- profession window is open.
local function professionName(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

-- The second answer is Retail's expansion line. A plan row is on the open window when it names
-- either; the player's own rows go by the first.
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
--
-- Carried bags only. Banks count only in `view.haveFor`, where the client's craft call draws on
-- them.

--- `byId[itemId]` sums every variant of an item; `byKey["i:<id>:<variant>"]` counts one.
function BBB:CraftCarried()
    local out = { byId = {}, byKey = {}, heldById = {}, heldByKey = {}, readable = false }
    local api = BBB.Containers.readApi()
    if not api then return out end
    out.readable = true
    local bags = callable(self.CraftCarriedBags) and self:CraftCarriedBags() or { 0 }
    local scratch = {}
    for _, bag in ipairs(bags) do
        local size = BBB.Containers.sizeOf(bag)
        if size == nil then out.readable = false end
        for slot = 1, size or 0 do
            local stack, unread = BBB.Containers.readSlot(api, bag, slot, scratch, true)
            if unread then out.readable = false end
            local id = stack and stack.itemId
            if id and stack.count > 0 then
                local count, key, variant = stack.count, stack.key, stack.variant
                out.byId[id] = (out.byId[id] or 0) + count
                if variant then out.byKey[key] = (out.byKey[key] or 0) + count end
                -- Stacks the player locked are counted apart: owned, but never stock to plan with.
                if BBB.Containers.playerHeld(bag, slot) then
                    out.heldById[id] = (out.heldById[id] or 0) + count
                    if variant then out.heldByKey[key] = (out.heldByKey[key] or 0) + count end
                end
            end
        end
    end
    local last = view.carriedWhole
    if out.readable then
        view.carriedWhole = out
    elseif last ~= nil then
        out.byId, out.byKey, out.heldById, out.heldByKey = last.byId, last.byKey, last.heldById, last.heldByKey
    end
    return out
end

--- Units of `itemKey` in stacks the player locked. A key without a variant counts every variant.
function view.lockedFor(carried, itemKey)
    if type(carried) ~= "table" or type(itemKey) ~= "string" then return 0 end
    local byKey, byId = carried.heldByKey, carried.heldById
    if itemKey:match("^i:%d+:%d+$") then return type(byKey) == "table" and byKey[itemKey] or 0 end
    local id = tonumber(itemKey:match("^i:(%d+)$"))
    if not id or type(byId) ~= "table" then return 0 end
    return byId[id] or 0
end

--- Units outside the locked stacks, by the same rule.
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

--- What a craft can draw on: the craft press's own count, asked once per item per walk, less the
--- locked units, which that count includes. The second answer is true where it already holds the
--- banks' stock.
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

--- Whether a craft that uses this item could drain a stack the player locked. An unreadable answer
--- counts as yes.
function view.lockStops(itemKey)
    local id = type(itemKey) == "string" and tonumber(itemKey:match("^i:(%d+)")) or nil
    if id == nil then return false end
    local ok, stops = pcall(BBB.CraftLockStops, BBB, "i:" .. id)
    return not ok or stops == true
end

--- Checks every tier and alternative the slot takes, not only the item shown.
function view.slotLocked(reagent)
    if type(reagent) ~= "table" or reagent.optional then return false end
    if view.lockStops(reagent.itemKey) then return true end
    for _, other in ipairs(type(reagent.alternatives) == "table" and reagent.alternatives or {}) do
        if view.lockStops(("i:%d"):format(other)) then return true end
    end
    return false
end

function view.rowLocked(row)
    for _, reagent in ipairs(type(row) == "table" and row.reagents or {}) do
        if view.slotLocked(reagent) then return true end
    end
    return false
end

-- ── The name ladder ─────────────────────────────────────────────────────────
--
-- Names come from the client, never from the plan's text: its recipe name, else the result item's
-- cached name, else "loading" until `GET_ITEM_INFO_RECEIVED`. They are kept for the session and
-- never saved.
local resolvedNames = {}
local pendingNames = {}
local nameFrame, nameArmed = nil, false
local repaintQueue, scheduleRefresh

local function itemName(itemId)
    -- Another addon can leave a non-table in `_G.C_Item`, and indexing that raises before the
    -- pcall.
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

-- Registered only while a name is pending. The frame is unnamed because a named one becomes a
-- global.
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

--- Nil while the client has not loaded the name: the load is asked for, and the caller shows
--- "loading".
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
    local itemNs = _G.C_Item
    local loader = type(itemNs) == "table" and itemNs.RequestLoadItemDataByID or nil
    if callable(loader) then pcall(loader, itemId) end
    armNames(self)
    return nil
end

function BBB:CraftItemName(itemId)
    return resultItemName(self, tonumber(itemId))
end

--- Only the modern API answers by recipe id; the older ones address a recipe by the window's row
--- number.
local function clientRecipeName(spellId)
    if type(spellId) ~= "number" then return nil end
    local ns = _G.C_TradeSkillUI
    if type(ns) ~= "table" or not callable(ns.GetRecipeInfo) then return nil end
    local ok, info = pcall(ns.GetRecipeInfo, spellId)
    if not ok or type(info) ~= "table" then return nil end
    return professionName(info.name)
end

--- On the older clients this is the only name by id a queued recipe keeps once its window closes.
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

--- Never `row.title` or `row.recipeName`: the server wrote both. `row.clientName` is what the
--- client called the recipe in a profession window this session.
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
--
-- A closed list, so a new field in the plan cannot show itself. Only the margin can be negative;
-- the money formatter refuses a negative, so its sign becomes the label.
local MONEY_FIELDS = {
    { key = "unitCostCopper", label = "cost" },
    { key = "unitRevenueCopper", label = "revenue" },
    { key = "ahCutCopper", label = "cut" },
    { key = "marginCopper", label = "margin", signed = true },
}

-- A task's figures are per item made, so the labels say "each"; the player's own rows are per
-- craft.
local FIELD_TEXT = {
    cost = function() return label("CRAFT_FIELD_COST", "Cost each") end,
    revenue = function() return label("CRAFT_FIELD_REVENUE", "Sells for each") end,
    cut = function() return label("CRAFT_FIELD_CUT", "AH cut") end,
    margin = function() return label("CRAFT_FIELD_MARGIN", "Profit each") end,
    loss = function() return label("CRAFT_FIELD_MARGIN_LOSS", "Loss each") end,
}

local legendEntry = BBB.ActionKit.legendEntry

--- Returns the copper, the sentence naming its source and age, and whether it is negative. Nil
--- without a source, so no figure shows without one.
function BBB:CraftMoneyLine(action, key)
    if type(action) ~= "table" or type(key) ~= "string" then return nil end
    local leaf = action[key]
    if type(leaf) ~= "table" then return nil end
    if type(leaf.copper) ~= "number" then return nil end
    local entry = legendEntry(action, leaf)
    if entry == nil then return nil end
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

--- The plan gives the cut's rate without a source or age, so the rate shows in the label.
function view.cutLabel(self, action)
    local base = FIELD_TEXT.cut()
    if type(action) ~= "table" then return base end
    local bps = tonumber(action.cutRateBps)
    if bps == nil then return base end
    return self:CraftCutRateLabel(bps)
end

--- Whether the cut or the profit is exactly what the figures above it work out to; only then does
--- its line name no source of its own. The plan does not promise that it is.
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

local chooser = { line = nil, lines = {}, shown = false, WIDTH = 150, FLOOR = 96, ALL = "*" }

-- The shell deactivates a section only when another is selected, so a repaint without a click asks
-- this first.
local function sectionVisible()
    local container = view.container
    if type(container) ~= "table" or not callable(container.IsVisible) then return false end
    local ok, visible = pcall(container.IsVisible, container)
    return ok and visible == true
end

--- The badge follows the plan, the bags and the profession window, so it is refreshed while another
--- section shows too.
function view.announceBadge(self)
    if not callable(UI.RefreshSectionBadge) or not callable(UI.WindowFrame) then return end
    local ok, win = pcall(UI.WindowFrame)
    if not ok or type(win) ~= "table" or not callable(win.IsVisible) then return end
    local okShown, shown = pcall(win.IsVisible, win)
    if okShown and shown == true then pcall(UI.RefreshSectionBadge, SECTION_ID) end
end

--- Marks the row that Craft next acts on while nothing is selected.
function view.nextStatusText(self, word)
    return BBB.FormatLabel("CRAFT_STATUS_NEXT", "Next · %s", word)
end

--- The width the Status cell needs, or nil where nothing can be measured. Measured in the badge's
--- own face: the list's body-face `sample` is too wide at 1.4x text.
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
    -- The mark's slot and gap as `UI.Badge` lays them, then the word.
    local gap, theme = 2, UI.Theme
    if type(theme) == "table" and callable(theme.space) then
        local ok, step = pcall(theme.space, "xs")
        if ok and type(step) == "number" then gap = step end
    end
    return math.ceil((tonumber(UI.BADGE_GLYPH_SLOT) or 12) + gap + most)
end

-- The Age column's declared width. Each fill widens it to its longest age; on Retail and WoW
-- Forever up to this sample's width.
function view.ageWidth(classic) return BBB.FIRST_OPEN == true and 68 or classic end
view.AGE_SAMPLE = BBB.FIRST_OPEN == true and ("0"):rep(20) or nil

-- Profit is one craft's market profit for the player's own rows, and blank on a plan task. Age sits
-- before Profit and drops with it, so no figure stands without its source and age. A narrowing list
-- drops From, then Materials, then Queued, because the Status cell says the last two as well. One
-- that only fits while Age is under its `full` width also goes where a recipe's name needs that
-- room (`view.namesFirst`).
local COLUMNS = {
    { key = "recipe", titleId = "RECIPE", flex = true, min = 140, cell = "item",
        sortable = true },
    { key = "origin", titleId = "FROM", width = 76, cell = "text", priority = 7 },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age",
        width = view.ageWidth(116), fitSample = view.AGE_SAMPLE, cell = "text", priority = 4,
        color = "text.mid", required = true, full = 116 },
    { key = "make", titleKey = "CRAFT_COL_QUEUED", titleFallback = "Queued", width = 56,
        cell = "num", justify = "RIGHT", priority = 5 },
    { key = "mats", titleKey = "CRAFT_COL_MATS_ALL", titleFallback = "Materials",
        width = 92, cell = "text", justify = "RIGHT", priority = 6 },
    { key = "profit", titleKey = "CRAFT_COL_PROFIT", titleFallback = "Profit each",
        cell = "money", priority = 4, required = true },
    -- `lead` keeps the caption from running on from the column before it. 122 is the floor;
    -- `view.listColumns` widens it.
    { key = "status", titleId = "STATUS", width = 122, cell = "badge", lead = true },
}

-- The columns that a paint without a figure leaves out.
COLUMNS.figureKeys = { age = true, profit = true }

-- The lowest the name column's floor goes when its names are short.
view.FLEX_NAME_MIN = 96

-- The last set laid for each declared set, so an unchanged fill hands the list the same table.
view.laid = setmetatable({}, { __mode = "k" })
view.laidKept = {}

--- Where an item column's name starts: past the icon (a row less four) and the small gap.
function view.nameInset(column)
    if type(column) ~= "table" or column.cell ~= "item" then return 0 end
    return themeRow("regular", 20) - 4 + view.space("sm", 4)
end

--- Lays the list above the bar again in the same call when the bar's height changes.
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

--- Sanitized once at the fill, because the cell writes what it is handed.
function view.safeName(text)
    if type(text) ~= "string" or not callable(BBB.SafeEcho) then return text end
    return BBB.SafeEcho(text, tonumber(UI.UNTRUSTED_DEFAULT_BYTES) or 480)
end

function view.bindItem(cell, itemId, name)
    if type(cell) ~= "table" then return end
    if itemId ~= nil and callable(cell.BindItem) then
        cell:BindItem(itemId, name)
    elseif callable(cell.SetItem) then
        cell:SetItem(nil, nil, name, true)
    end
end

--- The figure and the age that dates it stand or go together: a list too narrow for both shows
--- neither, nor any column it would drop before them. While a resize is pending the list still has
--- its old size, so nothing is decided until the fit after it.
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
    -- The list has less room than it measured.
    provider.columns = view.queueDropped(provider)
    call(list, "SetProvider", provider)
end

--- False only when the list shows Age without Profit.
function view.figuresStand(list)
    return call(list, "ColumnShown", "profit") ~= false
        or call(list, "ColumnShown", "age") ~= true
end

--- The whole set while no width is known yet.
function view.queueSet(provider, width)
    if type(width) ~= "number" then return provider.laid end
    local rank = 1
    for _, column in ipairs(COLUMNS) do
        if COLUMNS.figureKeys[column.key] and (tonumber(column.priority) or 1) > rank then
            rank = tonumber(column.priority)
        end
    end
    return view.namesFirst(view.list, provider, COLUMNS, width, function(declared)
        return view.ladder(provider, declared, width, rank) or view.queueDropped(provider)
    end)
end

--- A NAME BEFORE A COLUMN, on the Queue and on Materials: what `fit(declared)` lays at `width`, less, one
--- drop rank after another, the columns that stand there only in the room Age leaves of its full width
--- (`full`), while the list cuts a name; never a figure or the age that dates it. Settled before `list` is
--- handed the set, so nothing is laid twice. The Recipes list has its own (`view.bomHoldNames`).
function view.namesFirst(list, provider, declared, width, fit)
    local set = fit(declared)
    if BBB.FIRST_OPEN ~= true or not callable(UI.ListShownFor) then return set end
    local least, name, full = 1, nil, nil
    for _, column in ipairs(declared) do
        if column.full ~= nil then least = tonumber(column.priority) or 1 end
        if column.flex then name = column end
    end
    local need = view.wordsNeed(provider, name.key, view.nameInset(name))
    for _, rank in ipairs(need ~= nil and view.dropRanks(declared) or {}) do
        if rank <= least then break end
        local ok, shown, widths = pcall(UI.ListShownFor, list, set, width)
        if not ok or shown == nil or (tonumber(widths[name.key]) or need) >= need then break end
        if full == nil then
            ok, full = pcall(UI.ListShownFor, list, fit(view.bomFull(declared)), width)
            if not ok or full == nil then break end
        end
        for _, column in ipairs(declared) do
            if column.priority == rank and shown[column.key] and not full[column.key] then
                set = fit(view.upToRank(declared, rank - 1))
            end
        end
    end
    return set
end

--- The width that the columns of drop rank `rank` or lower need at their floors, in the compact
--- money form the list takes before it drops a column. Nil where the list cannot say.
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

--- Lays `declared` for the highest drop rank whose columns (that rank and lower) fit `width` at
--- their floors, never below `least`; nil where none fits. Under the top rank the set is laid
--- again, so that only columns that stay pay for a wider name (`view.layRank`). A set that fits
--- with narrower gutters is taken before the next rank is tried (`view.leanSet`).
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

--- `set` with `owed` taken off the gutters before its `trim` columns of drop rank `rank` or lower.
--- All of those gutters go where the Recipes list at `width` would still drop one of that rank,
--- because the list's own room can be a little less than the floors say. Nil where the gutters do
--- not cover it.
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

--- `set` with `less` units taken off those gutters, starting with the column the list drops first.
--- One table per set, rank and amount, so that a repaint hands the list the same set.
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

--- Raises the badge's floor to the most that still fits: `UI.List` shrinks every floored column in
--- proportion, which would cut the badge's word beside columns with room to spare. Held per set,
--- rank and width, so a repaint hands the list the same table.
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

--- Lays `declared` over the provider's last fill, once per fill. Only columns of drop rank `rank`
--- or lower give room; nil means all of them.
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

--- The queue's set without Profit, its Age and every column that drops before them.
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

--- Hands a new fill to the list in one call, then checks how the list laid it out.
function view.queueHand(list, provider)
    local width = view.laidWidth(list)
    if not view.fitPending and width ~= nil then
        provider.columns = view.queueSet(provider, width)
    end
    list:SetProvider(provider)
    view.queueFit(list, provider, width)
end

--- A pane's list, bar and figures share one money form: compact as soon as the list or the bar
--- needs it. `groups` holds arrays of figure lines.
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

--- A resize can carry the list across its money form, so `form` runs again after every layout of
--- `pane`.
function view.holdPaneForm(pane, form)
    if type(pane) ~= "table" or not callable(pane.Reflow) then return end
    local base = pane.Reflow
    pane.Reflow = function(frame)
        local answer = base(frame)
        form()
        return answer
    end
end

function view.laidWidth(list)
    return tonumber(call(list, "LaidWidth")) or tonumber(call(list, "GetWidth"))
end

--- Must agree with how `UI.List` settles a column's floor.
function view.columnFloor(column)
    local width = tonumber(column.width) or 0
    local floor = tonumber(column.minWidth)
    if column.flex then return floor or tonumber(column.min) or width end
    if floor ~= nil and floor < width then return floor end
    return width
end

--- What a column's caption needs by the list's own measure: a set of that caption alone, less an
--- empty set. Nil where the list cannot say.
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

--- The blank a fixed text column has past its widest string and its caption: what it can give the
--- name without cutting either.
function view.wordSlack(column, widest)
    local width = tonumber(column.width) or 0
    if column.flex or column.cell ~= "text" or width <= 0 then return 0 end
    local caption = view.captionNeed(column)
    if caption == nil then return 0 end
    local need = math.max(math.ceil(widest(column.key)) + 4, math.ceil(caption))
    return width > need and width - need or 0
end

-- ── The columns one paint shows ─────────────────────────────────────────────
--
-- Fits the declared columns to what a paint drew. A wider name or badge is paid from the blank the
-- other columns leave, never by dropping one. `keptOnly` is a drop rank: only columns of that rank
-- or lower give. `cutCap` is the most a badge may be cut by.
function view.listColumns(self, columns, figures, cache, count, badge, keptOnly, cutCap)
    local drop = type(columns.figureKeys) == "table" and columns.figureKeys or {}
    local fit = type(columns.fitKeys) == "table" and columns.fitKeys or { age = true }
    local probe = view.ageProbe
    -- A `fit` that names other words: the cell says those where no column kept here says how the products
    -- sell (`view.bomUnlistedFit`), so it has room for either.
    local sells = false
    for _, column in ipairs(columns) do
        if column.key == "sold" then
            sells = (tonumber(column.priority) or 1) <= (tonumber(keptOnly) or math.huge)
                and not (callable(UI.ListColumnHidden) and UI.ListColumnHidden(view.bomList, "sold") == true)
        end
    end
    -- The widest string this fill wrote in one column, or 0 where nothing can measure. Stops at the
    -- first one at least `enough` wide.
    local function widest(key, enough)
        if probe == nil or not callable(UI.TextWidth) or cache == nil then return 0 end
        local most, measured = 0, {}
        local function measure(name)
            for index = 1, tonumber(count) or 0 do
                local text = cache:Get(index, name)
                if type(text) == "string" and not measured[text] then
                    measured[text] = true
                    probe:SetUntrusted(text)
                    local width = UI.TextWidth(probe, 0)
                    if width > most then most = width end
                    if enough ~= nil and most >= enough then break end
                end
            end
        end
        measure(key)
        if type(fit[key]) == "string" and not sells then measure(fit[key]) end
        probe:Clear()
        return most
    end
    -- What each column in `out` may give the name, by its place; `extra` sums what the widened
    -- columns took.
    local room, extra = {}, 0
    -- Which columns were widened, and the badge's widening still to be paid for.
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
                    -- Words narrower than the floor give the blank back before a figure drops,
                    -- never under the caption.
                    local floor = math.max(need, math.ceil(view.captionNeed(column) or declared))
                    if floor < declared then
                        local honest = {}
                        for key, value in pairs(column) do honest[key] = value end
                        honest.minWidth = floor
                        column = honest
                        changed = true
                    end
                end
            elseif fit[column.key] and declared > 0 then
                -- Four units over the measured string, because rounding in the client's own measure
                -- could cut the last glyph. At most twice the declared width, or the width of
                -- `fitSample`.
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
                    -- A `whole` column gives nothing to the name.
                    if not column.whole then
                        room[#out + 1] = need - declared
                        took[#out + 1] = true
                    end
                end
            end
            out[#out + 1] = column
        end
    end
    -- A column the list drops before that rank leaves no room there, so its blank pays nothing.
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
    -- Measured once, and only when something asks.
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
    -- Takes `owed` from the columns' room and lowers their floors by it: blank before words
    -- (`wordsToo`), the rightmost first, a column that dates a figure last; or in `order`, blank
    -- only. Returns what no column could give.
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
    -- The name column's floor. Short names lower it, never under `FLEX_NAME_MIN`. Longer names, and
    -- the icon beside them, raise it only where the other columns can give up the same room, so the
    -- floors never sum wider and no column drops for a name.
    local pay = 0
    if flexAt ~= nil then
        local key = out[flexAt].key
        local floor = tonumber(out[flexAt].minWidth) or tonumber(out[flexAt].min) or 0
        -- The widened columns' extra first; the blank of the word columns is measured only when
        -- that falls short.
        local cover = extra
        local function coverFor(cost)
            if cost > cover then cover = cover + measureSlack() end
            return cover
        end
        -- The floor the names take with `pad` units before each, and the rise past it.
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
        -- The column the list keeps longest pays first, because one it drops sooner gives its room
        -- only while it stands.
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
    -- The blank left after that goes too: a `trim` column's floor is its widest string or its
    -- caption, so no other column is dropped to keep that blank.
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

-- The room between two neighboring word columns, on top of the list's gap.
view.GUTTER = 8

--- Whether a column draws words from its left edge (a name, a sentence, a badge).
function view.wordColumn(column)
    if type(column) ~= "table" or column.justify == "RIGHT" then return false end
    return column.cell == "item" or column.cell == "text" or column.cell == "badge"
end

--- Of two columns with the same priority, the list drops the later one first.
function view.outlasts(payer, column, payerAt, columnAt)
    local p, c = tonumber(payer.priority) or 1, tonumber(column.priority) or 1
    if p == 1 then return true end
    return p < c or (p == c and payerAt <= columnAt)
end

--- Whether the column at `index` gets a gutter before it: two word columns side by side.
function view.takesGutter(out, index)
    local column = out[index]
    return view.wordColumn(out[index - 1]) and view.wordColumn(column) and column.cell ~= "item"
        and column.inset == nil and column.lead == nil and not column.flex
end

--- Puts up to `view.GUTTER` between two neighboring word columns, paid from the blank of a column
--- the list keeps as long, so no set gets wider and no column drops for it. Returns whether one was
--- laid.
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

local ORIGIN_TEXT = {
    ["local"] = function() return label("CRAFT_ORIGIN_LOCAL", "Yours") end,
    plan = function() return label("CRAFT_ORIGIN_PLAN", "Task list") end,
}

function BBB:CraftOriginText(origin)
    local entry = type(origin) == "string" and ORIGIN_TEXT[origin] or nil
    return entry and entry() or nil
end

-- `false` draws the muted mark: this paint prices things, but not this row. Nil draws nothing.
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

local function familyEnabled(self)
    if BBB.CRAFTING_ENABLED ~= true then return false end
    if not callable(self.ActionFamilyEnabled) then return false end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, QUEUE_FAMILY)
    return ok and enabled == true
end

--- `available` and `harness_only` are the registry's two clearing words; anything else counts as
--- unverified.
local function familyVerified(self)
    if not callable(self.ActionEvidence) then return false end
    local ok, verdict = pcall(self.ActionEvidence, self, QUEUE_FAMILY)
    if not ok then return false end
    return verdict == "available" or verdict == "harness_only"
end

--- Another player's book (linked, guild or order) can show under this character's profession name,
--- and every press over it stops at the craft adapter. A read that raises counts as no.
function view.foreignBook(self)
    if not callable(self.CraftForeignWindow) then return false end
    local ok, foreign = pcall(self.CraftForeignWindow, self)
    return ok and foreign == true
end

--- The row carries no money at all, so a queued row cannot show a figure.
local function rowRecord(self, task, carried, open, openChild, foreign)
    local action, reason = nil, nil
    if callable(self.WorkflowActionTask) then
        local ok, a, r = pcall(self.WorkflowActionTask, self, task.taskUid)
        if ok then action, reason = a, r end
    end
    -- A refused task still names its recipe, quantity and materials, read from the plan's checked
    -- block, which holds no money.
    local source = action
    if source == nil and callable(self.WorkflowTaskIdentity) then
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, task.taskUid)
        if ok and type(identity) == "table" then source = identity end
    end
    local row = {
        taskUid = task.taskUid,
        revision = task.revision,
        displayOrder = tonumber(task.displayOrder) or 0,
        reason = reason,
        blocked = action == nil,
        -- Set where the plan names a character, so that another character's row can say whose it
        -- is.
        assigned = type(task.assignedCharacter) == "string" and task.assignedCharacter
            or nil,
        need = 0,
        met = 0,
        short = 0,
    }
    if source ~= nil then
        if action and callable(self.CraftQualityForTask) then
            row.allocation = self:CraftQualityForTask(action)
        end
        row.qty = tonumber(source.qty)
        -- Counted by the adapter that books the crafts, so that a finished task offers no press
        -- that could only be refused.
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
        -- Counted as the press counts, for the crafts the task still wants, which is also what the
        -- Materials tab sums.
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
                    optional = entry.o == true and not row.allocation,
                    locked = view.lockedFor(carried, entry.k),
                }
                if entry.o ~= true or row.allocation then
                    row.need = row.need + 1
                    -- Locked units count as owned, never toward what can be made now.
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
        -- The batch one press may ask for: what is still wanted, up to what the bags cover. The
        -- adapter clamps it to the client's own limit.
        local left = row.remaining or 1
        if makes ~= nil and makes < left then left = makes end
        row.casts = left >= 1 and left or 1
        -- The "2" of "ready 2/3".
        row.covered = left > 0 and left or 0
        row.recipeKey = (row.spellId and ("s:%d"):format(row.spellId))
            or (row.outputItemId and ("i:%d"):format(row.outputItemId)) or nil
    end
    -- A closed window and the session's craft latch are answered before the task's scope, so the
    -- scope is asked here: this character's own task is waiting, not refused.
    local waitingOn = reason == "house_closed"
    if not waitingOn and reason == "adapter_unsupported" and callable(self.CraftLatched) then
        local ok, latched = pcall(self.CraftLatched, self)
        waitingOn = ok and latched == true
        -- The game itself refused a craft call this session.
        if waitingOn then row.why = "latched" end
    end
    if row.blocked and source ~= nil and waitingOn then
        local mine, axis = false, nil
        if callable(self.MatchesWorkflowScope) then
            local ok, matches, of = pcall(self.MatchesWorkflowScope, self, task.scopeKind,
                task.scopeValue, task.scopeGameVersion)
            mine, axis = ok and matches == true, of
        end
        if mine and task.assignedCharacter ~= nil then
            local ok, name = pcall(self.GetPlayerName, self)
            mine, axis = ok and name == task.assignedCharacter, "character"
        end
        row.waiting = mine
        -- The window gate answered first, but the row waits because the task is another character's
        -- or realm's.
        if not mine then row.why = axis == "character" and "wrong_character" or "wrong_realm" end
    end
    row.origin = "plan"
    -- Decided once here, so that the cell, the sort and the badge agree.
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
        -- The right window is open and the press is still refused.
        row.status = "blocked"
    elseif row.short > 0 then
        row.status = "short"
    else
        row.status = "ready"
    end
    -- A choice that the task did not name stays in the profession window.
    if (row.status == "ready" or row.status == "short") and view.rowSlotted(self, row) then
        row.slotted = true
        row.status = "elsewhere"
    end
    -- An enchant needs gear the player picks after the call, so every press here would be refused
    -- too.
    if (row.status == "ready" or row.status == "short") and view.rowTargetBound(self, row) then
        row.produces = "target"
        row.status = "elsewhere"
    end
    -- Another player's book blocks the press, but the task is still this character's, so its
    -- materials still count.
    if foreign and (row.status == "ready" or row.status == "short") then
        row.status, row.why = "blocked", "foreign_book"
        row.blocked, row.waiting = true, true
    end
    view.lockHolds(row)
    row.key = row.taskUid
    return row
end

--- A row with a material the player locked is blocked and counts toward nothing ready. Its locked
--- units still count as owned toward what the queue would buy.
function view.lockHolds(row)
    if row.status ~= "ready" and row.status ~= "short" then return end
    if view.rowLocked(row) then row.status, row.why = "blocked", "player_locked" end
end

function view.lockedCount(n)
    local words = label("ITEM_LOCK_REASON", "Locked")
    if callable(BBB.ItemLockMark) then words = BBB.ItemLockMark(words) end
    return BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, n)
end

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

-- The plan's craft tasks as rows, or nil without a plan. `carried` is the paint's own bag walk, so that
-- the Gather tab reads the same bags.
function BBB:CraftQueueRows(carried)
    if planSnapshot(self) == nil then return nil end
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end

    if type(carried) ~= "table" then carried = self:CraftCarried() end
    local open, openChild = openProfession()
    local foreign = view.foreignBook(self)
    local rows = {}
    for index = 1, #tasks do
        local task = tasks[index]
        if type(task) == "table" and type(task.taskUid) == "string" and task.kind == QUEUE_KIND then
            rows[#rows + 1] = rowRecord(self, task, carried, open, openChild, foreign)
        end
    end

    -- The open profession first, then by profession name and the plan's own order. `table.sort` is
    -- not stable, so the task id breaks ties.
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
    return rows
end

--- Returns the state, the blocked count, the total and the reason every blocked row shares.
function BBB:CraftQueueState(rows)
    if planSnapshot(self) == nil then return "no-plan" end
    if not familyEnabled(self) then return "adapter-off" end
    rows = rows or self:CraftQueueRows()
    local total = rows and #rows or 0
    if total == 0 then return "no-tasks", nil, 0 end
    -- The closed window comes first, because the player can fix it.
    if openProfession() == nil then return "window-closed", nil, total end
    -- Before the evidence check, which stops no press and must not hide a task that cannot start.
    local blocked, shared = view.blockedReading(rows)
    if blocked > 0 then return "blocked", blocked, total, shared end
    if not familyVerified(self) then return "not-verified", nil, total end
    return "ready", nil, total
end

--- How many rows are blocked, and the reason they all share: nil where they differ. A row with no
--- reason differs from one that has one.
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

--- `why` is the refusal every blocked task shares, or nil.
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
        -- The window may be on screen on its overview, with no profession picked.
        if view.overviewShown() then
            return label("CRAFT_STATE_PICK_PROFESSION",
                "In the Professions window, click one of your professions to craft from"
                    .. " this list.")
        end
        return label("CRAFT_STATE_WINDOW_CLOSED",
            "Open a profession window to craft from this list.")
    elseif state == "blocked" then
        -- The latch's sentence is the adapter's for `adapter_unsupported`.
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
        -- A missing evidence record stops no press, so it reads as ready; `/bbb craft` reports it.
        local open = openProfession()
        if open ~= nil then
            return BBB.FormatLabel("CRAFT_STATE_READY", "%s is open.", open)
        end
    end
    return nil
end

function BBB:CraftFooterText(total, ready)
    return BBB.FormatLabel("CRAFT_FOOTER", "%d queued · %d ready",
        tonumber(total) or 0, tonumber(ready) or 0)
end

-- ── The selection store ─────────────────────────────────────────────────────
--
-- Kept for the session. A task's is dropped when the plan is replaced; the player's own row (`q:`) is no
-- part of a plan.
local selection = { sequence = nil, key = nil }

function BBB:CraftSelected(sequence)
    local own = type(selection.key) == "string" and selection.key:match("^q:") ~= nil
    if sequence ~= nil and selection.sequence ~= sequence and not own then return nil end
    return selection.key
end

function view.setSelected(self, key, sequence)
    selection.sequence = sequence
    selection.key = key
    return true
end

-- ── Receipts ────────────────────────────────────────────────────────────────
--
-- `task_shown` is stored once per task revision and plan. A refusal of the whole family carries
-- `family`, so that it becomes one row and not one per task. A new sign-in is a new device and numbers its
-- lists from 1 again, so the number alone does not name a list.
local shownReceipts = { sequence = nil, device = nil, seen = {} }

local function emitReceipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

local function recordShown(self, snapshot, rows)
    if type(snapshot) ~= "table" or type(rows) ~= "table" then return 0 end
    if shownReceipts.sequence ~= snapshot.planSequence or shownReceipts.device ~= snapshot.deviceRef then
        shownReceipts.sequence, shownReceipts.device = snapshot.planSequence, snapshot.deviceRef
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
-- Every display string is built when the rows change, so a bind only reads and writes.
local function memoCell(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- Counts sort by number, since "10" sorts before "9" as text; a row without a count sorts last.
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
    -- "Never" and unknown sort last.
    payback = function(row) return type(row.payback) == "number" and row.payback or nil end,
    -- Rows without a margin sort last.
    margin = function(row)
        return type(BBB.CraftMargin) == "function" and BBB:CraftMargin(row) or nil
    end,
    -- By how many the bags make, then by the share of materials held.
    short = function(row)
        local need = tonumber(row.need) or 0
        if not row.readable or need <= 0 then return nil end
        return (tonumber(row.makes) or 0) + (tonumber(row.met) or 0) / need
    end,
    -- The newest price first; one without a date sorts last.
    age = function(row)
        if row.stamp == nil then row.stamp = view.ageStamp(row) or false end
        return row.stamp and -row.stamp or nil
    end,
} }

function view.queuedCrafts(rows)
    local count = 0
    for index = 1, #(rows or {}) do
        count = count + (COUNT_SORT.counts.make(rows[index]) or 0)
    end
    return count
end

-- `OrdinalFor` gives a row's place in the fill, `indexOfId` its place after sort and search, which
-- `UI.List:ScrollToId` asks for.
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
                    -- The word is the addon's own, never text off disk, so it goes through a
                    -- resolver. The tone and the word are built at the fill, so that a bind formats
                    -- nothing.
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

    --- Builds every string a bind will read, so that a bind allocates nothing.
    function provider:Fill(rows, owner)
        self.rows = rows or {}
        -- Fresh tables, so that a row can never show a figure left over from a larger fill.
        self.money = {}
        self.tones, self.words, self.marks = {}, {}, {}
        local cache = self.cache
        cache:InvalidateAll()
        local figures = false
        -- Each distinct Status word once, to size the column.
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
            memoCell(cache, i, "make", COUNT_SORT.counts.make(row))
            memoCell(cache, i, "mats", BBB.FormatLabel("CRAFT_QUEUE_MATS_ALL",
                "%d/%d for all", row.met or 0, row.need or 0))
            memoCell(cache, i, "origin", owner:CraftOriginText(row.origin))
            -- Only the word; the detail pane has the room to say why.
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
        -- What `view.layRank` lays the narrower sets from.
        self.fill = { figures = figures, badge = badge, count = #self.rows }
        self.ranked = { [COLUMNS] = { all = self.laid } }
        self.columns = self.laid
        return true
    end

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

--- The age of the row's prices, where its Age cell says less.
function view.ageHover(row, write)
    local said = type(row) == "table" and row.ageSaid or nil
    if said ~= nil then write:Text(UI.OpenOnCapital(said)) end
end

-- ── The confirm pane ────────────────────────────────────────────────────────
--
-- Every row is cleared on deselection, because the tests' frame walk reads hidden regions too. A
-- line and its gap are 20 units, except in the compact reagent table, which steps 18.
local PANE = {
    MONEY_ROWS = 5,
    -- As many as a plan may give a craft, two to a line at the least.
    REAGENT_ROWS = 12,
    PADDING = 8,
    GAP = 2,
    TITLE_HEIGHT = 18,
    MONEY_HEIGHT = 18,
    REAGENT_HEIGHT = 16,
    NAME_WIDTH = 190,
    -- How far a long material name may push the figure column.
    NAME_MAX = 290,
    COLUMN_GAP = 8,
    REAGENT_COLUMNS = 3,
    REAGENT_LINES = 6,
    MATERIAL_LINES = 8,
    QUEUED_ROW_HEIGHT = 24,
    HEAD_ICON = 16,
}

-- Lines are reused, so each paint sets the value's color again; no state gives the plain text
-- color.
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

-- Returns the line's text and whether the bags are short.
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

-- Lines are reused, so each paint sets the color again.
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

-- With nothing selected the title is a prompt, drawn as a hint and not as a heading.
function PANE.prompt(region, prompting)
    local theme = UI.Theme
    if type(region) ~= "table" or not callable(region.SetTextColor)
        or type(theme) ~= "table" or not callable(theme.color) then
        return
    end
    local ok, r, g, b = pcall(theme.color, prompting and "text.mid" or "text.head")
    if ok and r ~= nil then pcall(region.SetTextColor, region, r, g, b) end
end

local function setShown(frame, shown)
    if type(frame) ~= "table" then return end
    if shown then call(frame, "Show") else call(frame, "Hide") end
end

-- A stack never places a hidden child, so a pane hidden until a row is selected would have no width
-- to fold its sentences at on the first paint. The height only lets the width resolve; the stack
-- sets the real one.
local function pinAcross(frame, parent, height)
    call(frame, "SetPoint", "TOPLEFT", parent, "TOPLEFT", 0, 0)
    call(frame, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", 0, 0)
    call(frame, "SetHeight", height)
end

-- Room for the widest amount the table form can hold, plus a little before the words after it, and
-- never under 120.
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

-- One line: a name, its figure, then the figure's source and age to the pane's edge.
local function figureLine(host, height, nameWidth)
    local line = UI.Frame(host, { height = height })
    local valueWidth = paneValueWidth()
    local row = { line = line }
    row.name = UI.Label(line, {
        font = height > PANE.REAGENT_HEIGHT and "body" or "small", color = "text.mid",
        width = nameWidth, point = { "LEFT", line, "LEFT", 0, 0 },
    })
    -- Table money, so that the coins line up in a column and are spelled as in the list above.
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
    -- The stack sets a line's width after the paint that laid it, so the columns are laid again to
    -- that width.
    call(line, "HookScript", "OnSizeChanged", function(_, width)
        local laid = row.laid
        width = tonumber(width)
        if laid ~= nil and width ~= nil and width > 0 and laid.lineWidth ~= width then
            PANE.layNames(laid, laid.stepper, width)
        end
    end)
    return row
end

-- Makes the name column as wide as the widest name beside a figure, between `NAME_WIDTH` and
-- `NAME_MAX`. A line without a figure (`row.spans`) runs to the pane's edge. `stepper` is moved to
-- line up with the figures.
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
    -- The money column is as wide as the widest figure shown, so the sources after it keep the
    -- rest.
    local valueWidth, most, editable = 0, 0, false
    for _, row in ipairs(rows) do
        local value = row.value
        if row.type and call(row.type, "IsShown") then editable = true end
        if not row.spans and value ~= nil and callable(UI.TextWidth) then
            local need = math.ceil(UI.TextWidth(value, 0)) + PANE.COLUMN_GAP
            if need > most then most = need end
        end
    end
    if rows.ranked and most > PANE.COLUMN_GAP then
        -- Reserve the list's room for a gold, silver and copper icon in the detail too.
        most = most + 3 * math.ceil(UI.CoinSize() * (UI.LIST_FIGURES_COIN_ROOM - 1))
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

-- The name column gives way to the shortest form of any source: a figure's age is never cut to keep
-- a long name whole.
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

-- Takes the first of `row.sourceForms` (longest first) that fits; the last one stands even when it
-- does not.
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

-- The color is reset too, or it would carry over to the next row's figure.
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

-- At most half the tab's height and never under one line, so that a long recipe in the smallest
-- window still leaves its list a row. `rowsOver` is the height of what stands between the title and
-- the figures.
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

local function stackWidth(stack)
    if stack == nil or not callable(stack.Width) then return nil end
    local ok, width = pcall(stack.Width, stack)
    if ok and type(width) == "number" and width > 0 then return width end
    return nil
end

local function widestReagent(panel, count)
    local widest = 0
    if not callable(UI.TextWidth) then return widest end
    for i = 1, math.min(tonumber(count) or 0, #panel.reagents) do
        local width = UI.TextWidth(panel.reagents[i], 0)
        if width > widest then widest = width end
    end
    return widest
end

-- Three columns where the widest reagent fits, else two. The pane's own width comes first, because
-- its resize event runs before the stack inside has its new width.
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
    -- Where the tab has no room the last lines give way (`view.giveLines`), never the first.
    panel._reagentFewer = panel.fewer
    used = math.max(math.min(used, 1), used - (panel.fewer or 0))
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

-- An item's tooltip over the region that names the item.
function PANE.lineHover(parent, region)
    if region == nil or not callable(UI.ItemHover) then return nil end
    local hover = UI.ItemHover(parent, {})
    if hover ~= nil then call(hover, "SetAllPoints", region) end
    return hover
end

function PANE.hoverItem(hover, item)
    if hover ~= nil then hover:SetItem(item) end
end

-- The heading: the selected row's item art and name. The art is the hover frame's child, so that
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

--- The name starts past the item's art where it shows, else at the heading's edge.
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

-- The name ends before the press at the heading's right end (`panel.headEdge`), so that a long one
-- is cut short of it.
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
        row.source = UI.Label(line, {
            font = "small", color = "text.low",
            point = { { "LEFT", line, "LEFT", sourceLeft, 0 },
                { "RIGHT", line, "RIGHT", 0, 0 } },
        })
        row.valueWidth = valueWidth
        row.sourceHover = PANE.lineHover(line, row.source)
        panel.rows[i] = row
        -- Plain keys on the panel let the tests' frame walk reach these regions.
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
        -- Parented to the stack's host, because the line a reagent sits on changes with the pane's
        -- width and a FontString keeps its parent.
        local reagent = UI.Label(host, { font = "body", color = "text.mid", width = 160 })
        panel.reagents[i] = reagent
        panel["reagent" .. i] = reagent
        panel.reagentHovers[i] = PANE.lineHover(host, reagent)
    end

    -- The player's own rows show one material a line with its price, source and age. A plan task
    -- keeps the columns: a market price beside its own figures would mix the two.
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

    -- The queued quantity, on the player's own rows only: a plan task's quantity is the plan's. It
    -- edits the queue and nothing else, so there is nothing to confirm.
    local queuedRow = UI.Frame(host, { height = PANE.QUEUED_ROW_HEIGHT })
    panel.queuedRow = queuedRow
    panel.queuedLabel = UI.Label(queuedRow, {
        font = "body", color = "text.mid", width = PANE.NAME_WIDTH,
        point = { "LEFT", queuedRow, "LEFT", 0, 0 },
    })
    -- Never under one, since the bar's Remove takes a row off. It lines up with the figure column
    -- above.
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
        call(panel.queued.box, "HookScript", "OnTextChanged",
            function(_, userInput) view.queuedTyped(userInput) end)
        call(panel.queued.box, "HookScript", "OnEditFocusLost", function() scheduleRefresh() end)
    end
    stack:Add(queuedRow, { height = PANE.QUEUED_ROW_HEIGHT })
    setShown(queuedRow, false)

    -- Pinned across the pane from the start: the stack skips it while it is empty, and would
    -- otherwise measure it before it has a width.
    panel.because = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid",
        point = { { "TOPLEFT", host, "TOPLEFT", PANE.PADDING, 0 },
            { "TOPRIGHT", host, "TOPRIGHT", -PANE.PADDING, 0 } } })
    stack:Add(panel.because, { measure = true })

    -- The pane's measured height. Material lines past what the tab has room for are hidden.
    function panel:ContentHeight()
        local figureLines = 0
        for index = 1, #self.rows do
            local text = call(self.rows[index].name, "GetText")
            if type(text) == "string" and text ~= "" then figureLines = figureLines + 1 end
        end
        local cap = materialLineCap(view.panes and view.panes.queue or nil, figureLines,
            PANE.MATERIAL_LINES, PANE.MONEY_HEIGHT, PANE.QUEUED_ROW_HEIGHT + PANE.GAP)
        view.standLines(self, self._materialNames, self.materials, cap)
        if self._reagentFewer ~= self.fewer then layoutReagents(self, self._reagentCount) end
        return self.stack:Reflow()
    end
    call(panel, "SetScript", "OnSizeChanged", function(self, width)
        self._paneWidth = tonumber(width)
        layoutReagents(self, self._reagentCount)
    end)
    return panel
end

function PANE.headPress(panel, edge)
    if panel.headEdge == edge then return end
    panel.headEdge = edge
    if panel.headHover ~= nil then
        call(panel.headHover, "ClearAllPoints")
        call(panel.headHover, "SetPoint", "TOPLEFT", panel.head, "TOPLEFT", 0, 0)
        if edge ~= nil then
            -- Only to the heading's own foot, because the Hide is taller than the heading.
            call(panel.headHover, "SetPoint", "BOTTOMRIGHT", edge, "LEFT",
                -view.space("sm", 4), -PANE.TITLE_HEIGHT / 2)
        else
            call(panel.headHover, "SetPoint", "BOTTOMRIGHT", panel.head, "BOTTOMRIGHT", 0, 0)
        end
    end
    PANE.anchorTitle(panel, panel.titleInset or 0)
end

-- Clears the regions only; whether the press may be disarmed is the caller's choice. `stays` leaves the
-- queued count's line alone: hiding it takes the keyboard from a player who types and ends a held press.
local function clearPaneRegions(panel, stays)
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
    if stays then return end
    if panel.quality then
        UI.CraftQualityButton(panel)
        PANE.headPress(panel)
    end
    panel._queuedKey = nil
    if panel.queuedLabel then panel.queuedLabel:SetUntrusted(nil) end
    -- A count in a hidden region still counts as rendered, so the box is emptied too.
    if panel.queued and panel.queued.box then panel.queued.box:SetContents("") end
    setShown(panel.queuedRow, false)
end

-- What a paint may do to a lane's press; defined with the action bars below.
local disarmLane, armableLane, laneHeld, standDownLane, sayAgain

local function clearPane(disarm)
    local panel = view.pane
    if panel == nil then return end
    clearPaneRegions(panel)
    -- Disarmed, not only hidden: a hidden button that keeps its hold on the task would refuse the
    -- next selection of that row. A press in flight is left alone.
    if disarm ~= false then disarmLane(BBB, "queue") end
    setShown(panel, false)
end

--- Returns whether the row has an action, which decides whether the bar comes up. A refused task
--- shows its reason and no figure.
local function paintPane(self, row)
    local panel = view.pane
    if panel == nil then return false end
    clearPaneRegions(panel)
    if row == nil then return false end
    if not callable(self.WorkflowActionTask) then return false end
    local ok, action, reason = pcall(self.WorkflowActionTask, self, row.taskUid)
    setShown(panel, true)
    if panel.title then
        local title = self:CraftRecipeName(row)
        if row.allocation then title = self:CraftQualityText(row.allocation) .. BBB.JoinSeparator() .. title end
        panel.title:SetUntrusted(title)
    end
    PANE.headItem(panel, row.outputItemId)
    if not ok or type(action) ~= "table" then
        if panel.because then
            local because = nil
            -- Whose task it is comes before a window that opening would not help.
            if row.why == "wrong_character" or row.why == "wrong_realm" then reason = row.why end
            if reason == "wrong_character" and type(row.assigned) == "string" and row.assigned ~= "" then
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
            -- The formatter refuses a negative, so the label carries the sign.
            if target.value then
                target.value:SetCopper(negative and -copper or copper)
                PANE.tone(target.value, field.signed and (negative and "danger" or "ok") or nil)
            end
            -- A figure worked out from the ones above it names no source of its own.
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
            local name = row.allocation and view.bomReagentName(self, entry) or self:CraftReagentName(entry)
            local text, isShort = PANE.reagentText(name, entry.have + (tonumber(entry.locked) or 0), entry.need)
            line:SetUntrusted(text)
            PANE.shortTone(line, isShort)
            panel._reagentItems[i] = entry.itemId
            count = i
        end
    end
    panel._reagentCount = count
    layoutReagents(panel, count)
    panel.rows.ranked = row.allocation ~= nil
    PANE.layNames(panel.rows, nil)
    if panel.because then
        if row.coverageIncomplete then
            panel.because:SetUntrusted(label("CRAFT_COVERAGE_INCOMPLETE",
                "Some of these materials may be stored where the addon cannot count them."))
        elseif row.shares then
            panel.because:SetUntrusted(view.sharesText())
        -- For any other row the bar and the Status cell already say why it cannot start.
        elseif row.status == "short" then
            -- The same words as the row's Status cell.
            panel.because:SetUntrusted(self:CraftQueueStatusText(row))
        end
    end
    return true
end

function BBB:CraftReagentName(entry)
    if type(entry) ~= "table" then return "" end
    local resolved = resultItemName(self, entry.itemId)
    if resolved then return resolved end
    return label("CRAFT_ITEM_PENDING", "loading…")
end

-- ── The Gather tab ──────────────────────────────────────────────────────────
--
-- It shows no money: `sources[].est`, the task's one money figure, is never read. The family is
-- registered as a checklist with no press, because an unregistered one is answered `not_loaded`. A
-- tick only marks the list for this session.

-- Defined in the block below.
local recordGatherProgress, makeGatherProvider, paintGatherTick

do
    local GATHER_KIND = "gather"
    local GATHER_FAMILY = "gather"

    -- The website stores the count as a 32-bit integer and would refuse a larger one.
    local MAX_GATHER_PROGRESS_QTY = 2147483647

    -- Narrowing drops the note first, then the source.
    local GATHER_COLUMNS = {
        { key = "item", titleId = "ITEM", flex = true, min = 150, cell = "item",
            sortable = true },
        { key = "via", titleKey = "CRAFT_COL_SOURCE", titleFallback = "Source", width = 120,
            cell = "text", priority = 2 },
        { key = "note", titleId = "BECAUSE", width = 160, cell = "text", priority = 3 },
        { key = "progress", titleId = "PROGRESS", width = 84, cell = "text",
            justify = "RIGHT" },
        -- 120 is the floor; a wider word widens the column.
        { key = "status", titleId = "STATUS", width = 120, cell = "badge", lead = true },
    }

    -- ── The checklist adapter ───────────────────────────────────────────────────

    --- Without a bag read, counting zero would tell the player they own nothing.
    local function gatherReadable()
        return BBB.Containers.readApi() ~= nil
    end

    local gatherAdapter = {
        family = GATHER_FAMILY,
        -- Switching crafting off takes the checklist with it.
        enabled = function() return BBB.CRAFTING_ENABLED == true end,
        describe = function()
            if not gatherReadable() then
                return { available = false, reason = "api_absent", generation = "n/a" }
            end
            return { available = true, reason = "ok", generation = "n/a" }
        end,
        -- Never reached, because `BBB:ArmAction` refuses a family that is not `full`. False, so
        -- that a change that does reach it fails.
        arm = function() return false end,
    }

    -- The registry raises on a second entry for one family, and a raise here would stop the addon
    -- from loading.
    if callable(BBB.ActionAdapter) and callable(BBB.RegisterActionAdapter)
        and BBB:ActionAdapter(GATHER_FAMILY) == nil then
        pcall(BBB.RegisterActionAdapter, BBB, gatherAdapter)
    end

    -- ── The tick and the selection ──────────────────────────────────────────────
    --
    -- Kept for the session and dropped when the plan is replaced.
    local gatherTicks = { sequence = nil, marks = {} }
    local gatherSelection = { sequence = nil, key = nil }

    local function sweepGatherTicks(sequence)
        if gatherTicks.sequence == sequence then return false end
        gatherTicks.sequence = sequence
        gatherTicks.marks = {}
        return true
    end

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

    --- The row carries no money at all, so it cannot show a figure.
    local function gatherRecord(self, task, carried)
        local action, reason = nil, nil
        if callable(self.WorkflowActionTask) then
            local ok, a, r = pcall(self.WorkflowActionTask, self, task.taskUid)
            if ok then action, reason = a, r end
        end
        local row = {
            taskUid = task.taskUid,
            revision = task.revision,
            displayOrder = tonumber(task.displayOrder) or 0,
            reason = reason,
            blocked = action == nil,
            have = 0,
            need = 0,
        }
        if action ~= nil then
            row.itemId = tonumber(tostring(action.itemKey or ""):match("^i:(%d+)"))
            row.need = tonumber(action.qty) or 0
            -- Locked stacks count too: a gather task is about holding the item.
            row.have = carriedFor(carried, action.itemKey) + view.lockedFor(carried, action.itemKey)
            if type(action.note) == "string" and action.note ~= "" then
                row.note = action.note
            end
            -- Only `via` is read; the other field of a source is a money estimate.
            local sources = type(action.sources) == "table" and action.sources or {}
            local words = {}
            -- The same words `/bbb tasks` uses.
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
        -- Decided once here, so that the cell, the title row and the banner agree.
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

    -- The plan's gather tasks in its own order, or nil without a plan. A refused task still gets a row
    -- with its reason.
    function BBB:CraftGatherRows(carried)
        local snapshot = planSnapshot(self)
        if snapshot == nil then return nil end
        if not callable(self.WorkflowTasks) then return nil end
        local ok, tasks = pcall(self.WorkflowTasks, self)
        if not ok or type(tasks) ~= "table" then return nil end

        sweepGatherTicks(snapshot.planSequence)
        if type(carried) ~= "table" then carried = self:CraftCarried() end
        local rows = {}
        for index = 1, #tasks do
            local task = tasks[index]
            if type(task) == "table" and type(task.taskUid) == "string" and task.kind == GATHER_KIND then
                rows[#rows + 1] = gatherRecord(self, task, carried)
            end
        end
        -- `table.sort` is not stable, so the task id breaks ties.
        table.sort(rows, function(a, b)
            if a.displayOrder ~= b.displayOrder then
                return a.displayOrder < b.displayOrder
            end
            return a.taskUid < b.taskUid
        end)
        return rows
    end

    --- Returns the state, how many rows are blocked (or done, when none is), the total and how many are done.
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
        if blocked > 0 then return "blocked", blocked, total, done end
        return "gathering", done, total, done
    end

    function BBB:CraftGatherStateText(state, detail, total)
        if state == "no-plan" then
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

    function BBB:CraftGatherFooterText(total, done)
        return BBB.FormatLabel("CRAFT_GATHER_FOOTER", "%d to gather · %d done",
            tonumber(total) or 0, tonumber(done) or 0)
    end

    --- A blocked row says only a short word; the full sentence stands under the list when the row
    --- is selected.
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

    function view.gatherCounterText(self, have, need)
        return ("%d / %d"):format(tonumber(have) or 0, tonumber(need) or 0)
    end

    --- A refused row has no item to name, and says so instead of using the server's title.
    function view.gatherItemName(self, row)
        if type(row) ~= "table" then return nil end
        if row.itemId == nil then
            return label("CRAFT_GATHER_ITEM_UNKNOWN", "unreadable row")
        end
        local resolved = resultItemName(self, row.itemId)
        if resolved then return resolved end
        return label("CRAFT_ITEM_PENDING", "loading…")
    end

    function view.gatherViaText(self, row)
        if type(row) ~= "table" or row.via == nil then
            return label("CRAFT_GATHER_VIA_NONE", "no source given")
        end
        return row.via
    end

    -- ── The progress evidence ───────────────────────────────────────────────────
    --
    -- Stored once per task revision and count, so that scrolling stores nothing. A new plan starts
    -- over.
    local gatherProgress = { sequence = nil, device = nil, seen = {} }

    recordGatherProgress = function(self, snapshot, rows)
        if type(snapshot) ~= "table" or type(rows) ~= "table" then return 0 end
        if gatherProgress.sequence ~= snapshot.planSequence or gatherProgress.device ~= snapshot.deviceRef then
            gatherProgress.sequence, gatherProgress.device = snapshot.planSequence, snapshot.deviceRef
            gatherProgress.seen = {}
        end
        local emitted = 0
        for i = 1, #rows do
            local row = rows[i]
            -- A refused row was never counted, so it has no progress to report.
            if not row.blocked then
                local mark = row.taskUid .. "/" .. tostring(row.revision)
                local state = gatherProgress.seen[mark]
                local qty = math.floor(tonumber(row.have) or 0)
                -- NaN never equals itself, so it would look like a change on every paint.
                if qty ~= qty then qty = 0 end
                if qty < 0 then qty = 0 end
                if qty > MAX_GATHER_PROGRESS_QTY then qty = MAX_GATHER_PROGRESS_QTY end
                -- `confirmed` even when the count is below the need: the server keeps the largest
                -- count it is told, and `unknown` would mean an interruption. A row first seen at
                -- zero and not ticked has nothing to report.
                local worth = state ~= nil or qty > 0 or row.done == true
                -- Only a changed count is worth a receipt.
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

        -- As the counts of the other lists; a blocked row has none.
        local counts = {
            progress = function(row) return row.need > 0 and row.have / row.need or nil end,
            status = function(row)
                if row.blocked then return nil end
                return row.done and 0 or row.need - row.have
            end,
        }

        function provider:sort(key, dir)
            local read = counts[key]
            return self.cache:SortIndex(self.index, key, dir ~= "desc",
                read ~= nil and function(i) return read(self.rows[i]) end or nil)
        end

        function provider:setFilter(text)
            return self.cache:FilterIndex(self.index, #self.rows, "item", text)
        end

        function provider:Fill(rows, owner)
            self.rows = rows or {}
            self.tones, self.words, self.marks = {}, {}, {}
            local cache = self.cache
            cache:InvalidateAll()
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
            -- No figures and no ages here, so only the badge's width can change.
            self.columns = view.listColumns(owner, GATHER_COLUMNS, true, cache, #self.rows,
                view.badgeWidth(owner, said))
            return true
        end

        function provider:RowAtOrdinal(i) return self.rows[tonumber(i) or 0] end

        installLookups(provider)
        return provider
    end

    --- A greyed button always says why.
    paintGatherTick = function(self, rows, selected)
        local button = view.gatherTick
        if button == nil then return false end
        local row = nil
        if selected ~= nil then
            for i = 1, #rows do
                if rows[i].key == selected then row = rows[i] end
            end
        end
        local because = nil
        if row == nil then
            button:SetKey("CRAFT_GATHER_MARK_DONE", "Mark as done")
            button:SetReason("CRAFT_GATHER_NO_SELECTION", "Select a row to tick it off.")
            because = label("CRAFT_GATHER_NO_SELECTION", "Select a row to tick it off.")
        else
            button:SetReason(nil)
            if self:CraftGatherTicked(row.key) then
                button:SetKey("CRAFT_GATHER_MARK_UNDONE", "Clear tick")
            else
                button:SetKey("CRAFT_GATHER_MARK_DONE", "Mark as done")
            end
            -- No tick makes a blocked row done.
            if row.status == "blocked" then
                because = self:CraftBlockedText(row.reason)
                button:SetReason("CRAFT_BLOCKED_GENERIC", function() return because end)
            end
        end
        local bar = view.gatherReason
        if bar ~= nil and callable(bar.SetContext) then
            bar:SetContext({ noteResolver = because ~= nil and function() return because end
                or nil })
        end
        return true
    end

    function BBB:SelectCraftGatherRow(key)
        view.setGatherSelected(self, key, self:CraftPlanSequence())
        if not view.fromList then view.reveal.gather = true end
        self:RefreshCraftingSection()
        return true
    end

    --- A mark for this session and a repaint; no client call.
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
--
-- Every recipe this character knows, plus the window open now; it needs no plan. Readiness counts
-- only what the craft press can draw on; other stores and characters show as `withdraw` and
-- `retrieve` lines. The saved recipes are read only while this tab is on screen.

-- The widest of the set `texts`: a cell mixes figures and words, so its length does not say it.
function view.widestOf(texts, measure)
    local widest, most = "", 0
    for text in pairs(texts or {}) do
        local width = measure(text)
        if width > most then widest, most = text, width end
    end
    return widest
end

-- The Recipes list's columns. Narrowing drops the highest `priority` first; the profit and the age
-- that dates it share one, so neither stands alone. On Retail and WoW Forever a `trim` column first
-- shrinks to its widest string, and a column that stands only in the room this freed goes again for
-- a whole name or for the crosses (`view.bomExtras`). `full` is the width `view.bomFull` uses
-- instead of `width`. The Status sentence goes where it cannot stand beside the name and the
-- figures (`view.bomFit`).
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
    -- The To learn view's own columns: what learning costs, and the crafts that pay it back.
    { key = "learn", titleKey = "CRAFT_COL_LEARN", titleFallback = "Learn cost",
        cell = "money", priority = 3 },
    { key = "payback", titleKey = "CRAFT_COL_PAYBACK", titleFallback = "Pays back",
        width = 64, cell = "text", justify = "RIGHT", priority = 4, figure = true,
        sample = function(measure) return view.widestOf(view.paybackTexts, measure) end },
    -- How the product sells (`view.sellsCell`): the estimated sold per day, else how many are
    -- listed. For display only, so it has no sort. Where no row has an estimate it becomes the
    -- Market's Auctions column, which on the Known list stands only beside all the others
    -- (`view.COUNT_COLUMN`).
    { key = "sold", titleId = "SOLD", width = 44, cell = "text", justify = "RIGHT",
        priority = 5, sortable = false, figure = true,
        sample = function(measure) return view.widestOf(view.soldTexts, measure) end },
    -- Gives way before every other column, and stands only where it costs none a word.
    { key = "margin", titleKey = "CRAFT_COL_MARGIN", titleFallback = "Margin", width = 52,
        cell = "text", justify = "RIGHT", priority = 9, figure = true,
        sample = function() return view.marginSample or "" end,
        hint = function()
            return label("CRAFT_COL_MARGIN_HINT", "Profit each as a share of cost each.")
        end },
}
BOM_COLUMNS.figureKeys = { age = true, profit = true, cost = true, learn = true, payback = true,
    margin = true }
-- Sized to what they hold: the age and the shortfall sentence, which outlasts the
-- counters, so the counters give way to it before it cuts. The payback is measured from its
-- widest cell (`sample`) and gives way whole. The age's cell can say that nobody lists the product too
-- (`view.unlisted`, CraftRows.lua): the provider's `unlisted` words.
BOM_COLUMNS.fitKeys = { age = "unlisted", short = true }
-- To learn has nothing to make, so it has no made count.
BOM_COLUMNS.known = { "recipe", "profession", "short", "age", "profit", "cost", "margin", "makes",
    "sold" }
BOM_COLUMNS.toLearn = { "recipe", "profession", "age", "profit", "learn", "payback", "cost",
    "sold" }
-- The every-recipe view, whose Status says where each recipe stands.
BOM_COLUMNS.learnAll = { "recipe", "profession", "short", "age", "profit", "learn", "payback",
    "cost", "sold" }
BOM_COLUMNS.unsorted = { sold = true }
-- On Retail and WoW Forever a first press on these columns sorts the most first; every other column
-- starts ascending.
BOM_COLUMNS.firstSort = { profit = "desc", makes = "desc", short = "desc", margin = "desc" }
-- The Known list's crosses on Retail and WoW Forever: each row's own Hide, laid over its cell
-- (`view.bindHideCross`). In no declared set: `view.bomCrossFit` adds it last, only where it costs
-- no name or Status sentence a word and no other column its place. Only extras in
-- `view.CROSS_YIELDS` may go for it (`view.bomExtras`), because the Status cell says the made
-- count, and the detail pane and the row's hover say the cost.
view.HIDE_COLUMN = { key = "hide", cell = "num", width = 20, sortable = false, required = true }
view.CROSS_YIELDS, view.NO_YIELD = { "makes", "cost" }, {}
-- The extras that go, in this order, while the list cuts a recipe name or a Status sentence
-- (`view.bomHoldNames`).
view.NAME_YIELDS = { "makes", "cost", "sold", "profession" }
-- The sold column for a list where no row has an estimate: how many of each product are listed,
-- under the Market's Auctions caption.
function view.countColumn(column, priority)
    local out = {}
    for name, value in pairs(column) do out[name] = value end
    out.titleId, out.titleKey, out.titleFallback = nil, "MARKET_COL_AUCTIONS", "Auctions"
    out.priority = priority or column.priority
    return out
end
-- The Known list's count of auctions is in no declared set: `view.bomCountFit` adds it last, only
-- where it costs no other column its place and no name or Status sentence a word.
for _, column in ipairs(BOM_COLUMNS) do
    if column.key == "sold" then view.COUNT_COLUMN = view.countColumn(column, 10) end
end
-- The column set for each combination, held so that a repaint hands the list the same table.
-- `manyLines`: several professions. `withoutStatus`: for a list too narrow for the Status sentence.
-- `sold`: some row has an estimate, or "listed" for To learn's count of auctions. `learn`: the To
-- learn view, or "all" for its every-recipe view. `costed`: some row's learn cost is known.
-- `crossed`: the Known list with its crosses last. `margin`: some row has a margin.
view.bomColumnsFor = (function()
    local byKey, held = {}, {}
    for _, column in ipairs(BOM_COLUMNS) do byKey[column.key] = column end
    -- A copy of a column at another drop rank. A `whole` column gives none of its width to the
    -- recipe name.
    local function at(key, priority, whole)
        local out = {}
        for name, value in pairs(byKey[key]) do out[name] = value end
        out.priority, out.whole = priority, whole
        return out
    end
    -- Without its Status the Known list on Retail and WoW Forever keeps the declared ranks
    -- (`bare`), so Cost each outlasts the profession there.
    local known, bare = { profession = at("profession", 4) }, {}
    -- On To learn, the cost, the sold figure and the profession give way before the learn cost and
    -- its payback.
    local toLearn = { profession = at("profession", 5), sold = at("sold", 6), cost = at("cost", 7) }
    -- The every-recipe view shows where each recipe stands, so its Status never gives way.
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

--- The Recipes set for `width`: the whole set where the Status sentence fits uncut beside every
--- column that outlasts it, else a set laid again without it. The every-recipe view keeps its
--- Status and gives up every figure instead. On the Known list the sentence also goes where it
--- would push out a column that stood without the trimmed room (`view.statusCosts`). `crossed` asks
--- for the set with the crosses, less the columns it names; `full` for word columns at full width.
--- With no width yet: the laid set, or nil for `crossed`.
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
    -- A list too narrow for its figures and the age that dates them drops both.
    if flags.learn then return view.bomFigureless(provider, declared) end
    return view.layRank(provider, declared, 1)
end

--- `declared` with only its columns of drop rank `rank` or under, one table per set and rank.
function view.upToRank(declared, rank)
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
    return kept
end

--- `set` with its word columns at full width and without the sold column, once per set.
function view.bomFull(set)
    view.fullSets = view.fullSets or setmetatable({}, { __mode = "k" })
    local held = view.fullSets[set]
    if held ~= nil then return held end
    held = { figureKeys = set.figureKeys, fitKeys = set.fitKeys }
    for _, column in ipairs(set) do
        if column.trim or column.full then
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

--- Whether the Status sentence stands at `width` only in the room the trimmed word columns gave up,
--- and pushes out a column that stood without that room. The Margin does not count.
function view.statusCosts(provider, set, width)
    local full = view.fullShown(provider, width)
    if full == nil or full.short then return false end
    local ok, shown = pcall(UI.ListShownFor, view.bomList, set, width)
    for key in pairs(ok and shown ~= nil and full or {}) do
        if not shown[key] and key ~= "margin" then return true end
    end
    return false
end

--- The columns of `keys`, in that order, that the list shows at `width` only in the room its
--- trimmed word columns gave up. Cost each is not one of them where the full-width set shows the
--- profession, which takes as much room.
function view.bomExtras(list, provider, width, keys)
    local out, full = {}, view.fullShown(provider, width)
    for _, key in ipairs(full ~= nil and keys or {}) do
        if not (full[key] or key == "cost" and full.profession) and call(list, "ColumnShown", key) == true then
            out[#out + 1] = key
        end
    end
    return out
end

--- The width of the widest string in column `key`, plus `pad`: measured once per fill, nil where
--- nothing can measure.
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

function view.nameNeed(provider)
    return view.wordsNeed(provider, "recipe", view.nameInset(BOM_COLUMNS[1]) + 1)
end

--- How much of their words the Recipe and Status columns show now, by column.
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

function view.wordsKept(list, provider, held)
    local now = view.wordsHeld(list, provider)
    for key, width in pairs(held) do
        if now[key] == nil or now[key] < width - 0.01 then return false end
    end
    return true
end

function view.namesWhole(list, provider)
    local need, width = view.nameNeed(provider), tonumber(call(list, "ColumnWidth", "recipe"))
    return need == nil or width == nil or width >= need
end

-- The width that 95% of the names fit in, measured once per fill.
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

-- `set` with the Recipe column's floor lowered to what 95% of the names need, so that the
-- every-recipe view cuts its few longest names before a column goes.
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

-- Every name whole, except in the every-recipe view, where the few longest may be cut rather than
-- cost a column its place.
function view.namesHeld(list, provider)
    if (provider.flags or {}).learn ~= "all" then return view.namesWhole(list, provider) end
    local need, width = view.mostNamesNeed(provider), tonumber(call(list, "ColumnWidth", "recipe"))
    return need == nil or width == nil or width >= need
end

--- `declared` with only its columns of drop rank `rank` or lower, laid over the provider's last
--- fill with its gutters narrowed to fit `width` (`view.leanSet`). One table per set and rank, so
--- that a repaint hands the list the same set.
function view.bomUpTo(provider, declared, rank, width)
    local set = view.layRank(provider, view.upToRank(declared, rank), nil)
    for _, each in ipairs(width ~= nil and view.dropRanks(set) or {}) do
        local need = view.coreNeed(set, each)
        local lean = need ~= nil and view.leanSet(set, each, math.max(need - width, 0), width) or nil
        if lean ~= nil or need == nil or need <= width then return lean or set end
    end
    return set
end

--- Holds the To learn view to its own order: columns go, rank by rank, before a recipe name is cut,
--- and a list too narrow for both the figures and the age that dates them shows neither. The
--- every-recipe view lets its few longest names be cut (`view.namesHeld`) and never drops its
--- Status, the profit, the learn cost or the age for a name. Where the age has no room there, the
--- row's hover says it.
function view.bomHold(list, provider)
    local flags = provider.flags or {}
    if not flags.learn then return view.bomHoldNames(list, provider) end
    local declared = provider.declared
    -- Too narrow for the figures beside the Status: only the profession is left to give.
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
        -- The columns with the highest drop rank go first.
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

--- Takes the Known list's extras away, one more at a time, while the list cuts a recipe name or a
--- Status sentence. Where that is not enough, every extra ends up gone.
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

function view.bomWithout(provider, set, gone)
    provider.soldSets = provider.soldSets or {}
    local id = tostring(set) .. "|" .. table.concat(gone, ",")
    local held = provider.soldSets[id]
    if held ~= nil then return held end
    local left = {}
    for _, key in ipairs(gone) do left[key] = true end
    held = { figureKeys = set.figureKeys, fitKeys = set.fitKeys }
    for _, column in ipairs(set) do
        if left.sold and column.key == "age" then column = view.unlistedAge(provider, column) end
        if not left[column.key] then held[#held + 1] = column end
    end
    provider.soldSets[id] = held
    return held
end

-- The Age `column`, laid beside how the products sell, with the room to say that nobody lists one: that
-- column is about to go, and its own room is the wider.
function view.unlistedAge(provider, column)
    local need = provider.unlisted and view.wordsNeed(provider, "unlisted", 4) or 0
    if need <= view.columnFloor(column) then return column end
    local wide = {}
    for name, value in pairs(column) do wide[name] = value end
    wide.width, wide.minWidth = math.max(tonumber(column.width) or 0, need), need
    return wide
end

-- What gives way, in turn, so that a recipe name is not cut. `view.soldYields` counts 12 units for
-- each column's gap, on the generous side, so that only a set that could hold every name is tried.
view.SOLD_YIELDS = { { "makes" }, { "makes", "cost" }, { "makes", "cost", "sold" } }

function view.soldYields(list, gone, width)
    for _, key in ipairs(gone) do
        if call(list, "ColumnShown", key) == true then
            width = width + (tonumber(call(list, "ColumnWidth", key)) or 0) + 12
        end
    end
    return width
end

--- Also stands the Sold per day column where the list's own fit would not: only in the Recipe
--- column's spare room, with every other column still standing and every name whole. Where it does
--- not stand, the hover and the detail carry the estimate. Returns whether it stands.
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
        -- It stands beside a cut name: the columns ranked under it give way first, then it does,
        -- each only where that makes the names whole.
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
    -- A column the player hid stays in the set, so that the header's menu can offer it back; its
    -- mark in the id tells it from one the list dropped.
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
                -- The floor is the widest name, so that no name is cut.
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

--- The rows left by the search box, for the overview band; `rows` itself where the list holds
--- another reading.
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

--- Adds `column` only where the Recipe column's spare room holds it: every column shown now still
--- stands, in the same money form, and no name or Status sentence loses a word (`view.wordsKept`).
--- It goes after the column `after`, else last but before the crosses. A column the player hid
--- stays in the set, so that the header's menu can offer it back. Returns whether it stands.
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
                -- The floor comes down to the widest name, so that no name is cut.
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

--- Places the Margin column after the sold column and the crosses; only the count of auctions gives
--- way before it. It stands after Cost each, whose share it is, only where the crosses stand (if
--- the list draws them) and only beside every other column (`view.bomBeside`).
function view.bomMarginFit(list, provider)
    if provider.hideOn and call(list, "ColumnShown", "hide") ~= true then return end
    if BBB.FIRST_OPEN == true and call(list, "ColumnShown", "cost") ~= true then return end
    for _, column in ipairs((provider.flags or {}).margin and provider.declared or {}) do
        if column.key == "margin" then view.bomBeside(list, provider, column, "cost") end
    end
end

--- Places the count of auctions on the Known list, where no row has a sales estimate. It is the
--- first column to give way, so it stands only beside every column the list lays without it
--- (`view.bomBeside`). Returns whether it stands.
function view.bomCountFit(list, provider)
    if not (provider.flags or {}).counted or type(provider.columns) ~= "table" then return false end
    local stands = view.bomBeside(list, provider, view.COUNT_COLUMN)
    provider.soldRule = { stands = stands }
    return stands
end

--- Places Sold per day without the Margin column, which is placed last. Returns whether it stands.
function view.bomSlackFit(list, provider)
    local bare = view.bomMarginless(provider, provider.columns)
    if bare ~= provider.columns then
        provider.columns = bare
        call(list, "SetProvider", provider)
    end
    return view.bomSoldFit(list, provider)
end

--- Places the sold column, the crosses, the Margin and the count of auctions in that order, because
--- the later ones give way first. Returns whether the sold column or the count stands.
function view.bomPlace(list, provider, width)
    local sold = view.bomCrossFit(list, provider, width)
    view.bomMarginFit(list, provider)
    sold = view.bomCountFit(list, provider) or sold
    view.bomSkillFit(list, provider)
    if view.bomUnlistedFit ~= nil then view.bomUnlistedFit(list, provider) end
    return sold
end

--- Adds the crosses to the Known list where every other column still stands, in no tighter a money
--- form, and no name or Status sentence loses a word (`view.wordsKept`). Only the extras of
--- `view.CROSS_YIELDS` may go for them; the Margin and the count of auctions are placed afterwards.
--- Where the crosses do not fit, the detail pane's Hide does the same. Returns whether the sold
--- column stands.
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

function view.bomHand(list, provider)
    call(list, "SetProvider", provider)
    view.bomHold(list, provider)
    view.bomPlace(list, provider, view.laidWidth(list))
end

--- Without the figures, their age and Sold per day.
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

-- Why Craft has nothing to make: no recipe is picked, or its materials cannot be read.
function view.noRecipeText()
    return label("CRAFT_BOM_CRAFT_NONE", "select a recipe the game listed the materials for.")
end

-- ── The prerequisite vocabulary ─────────────────────────────────────────────
--
-- `WITHDRAW` is this character's own stores, `RETRIEVE` another character's, which only mail can
-- bring; the Warband bank is the account's. `equipped`, `auctions` and `unknown` are left out: a craft
-- cannot use or fetch that stock. So are the reagent bank, which no client has, and the guild bank,
-- which is never read.
local LOCATIONS = {
    WITHDRAW = { bank = true, mail = true },
    RETRIEVE = { bags = true, bank = true, mail = true },
    -- Places the client's own bank-inclusive count already holds, so a material counted with them
    -- names none of them to withdraw from.
    COUNTED = { bank = true, warband_bank = true },
}

-- Only these verdicts carry a reading; under any other, an empty list does not mean there is
-- nothing.
LOCATIONS.OBSERVING = { observed = true, partial = true }

LOCATIONS.TEXT = {
    bags = function() return label("CRAFT_BOM_LOC_BAGS", "bags") end,
    bank = function() return label("CRAFT_BOM_LOC_BANK", "bank") end,
    warband_bank = function()
        return label("CRAFT_BOM_LOC_WARBAND_BANK", "warband bank")
    end,
    mail = function() return label("CRAFT_BOM_LOC_MAIL", "mailbox") end,
}

-- With many characters the list of places under one material grows long, so it is capped.
local DETAIL = {
    ROWS = 8,
    MAX_PREREQ_ROWS = 6,
    TITLE_HEIGHT = PANE.TITLE_HEIGHT,
    LINE_HEIGHT = PANE.MONEY_HEIGHT,
    NOTE_HEIGHT = 16,
    FIGURE_ROWS = 5,
    NEED_LINES = 6,
}

-- ── The live window (CraftQueue.lua's walk) ─────────────────────────────────
--
-- Without it, the tab still lists the saved recipes.
local function liveRows(self)
    if not callable(self.CraftEnsureLive) then return nil, nil end
    local ok, rows = pcall(self.CraftEnsureLive, self)
    if not ok then return nil, nil end
    local line = callable(self.CraftLiveLine) and select(2, pcall(self.CraftLiveLine, self))
        or nil
    return rows, line
end

-- Nil until this session has walked the profession's window, which opening it does.
local function lineFamily(self, line)
    if type(line) ~= "string" or not callable(self.CraftLineFamily) then return nil end
    local ok, family = pcall(self.CraftLineFamily, self, line)
    if ok and type(family) == "string" then return family end
    return nil
end

-- ── One row ─────────────────────────────────────────────────────────────────

--- A material with no item id makes the whole list unreadable; the row then says so instead of
--- counting zero.
local function bomRecord(key, source, carried, line)
    local row = {
        key = key,
        outputItemId = tonumber(source.resultItemId),
        outputQty = tonumber(source.resultQty),
        -- A product the game gives no made count for is costed but never valued: counting it as one
        -- would show a wrong profit.
        qtyUnknown = source.qtyUnknown == true
            or (tonumber(source.resultItemId) ~= nil and tonumber(source.resultQty) == nil),
        clientName = professionName(source.name),
        spellId = tonumber(key:match("^s:(%d+)$")),
        -- Only a row of the open window has a list index, which `DoTradeSkill` needs; a saved row
        -- has none.
        line = line,
        index = line and tonumber(source.index) or nil,
        -- A `craft` row is the separate enchanting window's, which this section cannot craft from.
        family = line and source.family or nil,
        -- A `target` row is an enchant cast on gear the player picks afterwards, which no press
        -- here can make. A saved row never says so.
        produces = source.produces,
        -- An optional or finishing slot that the cost leaves out (Retail).
        optionalSlot = source.optionalSlot == true,
        allocation = source.allocation, qualityBlocked = source.qualityBlocked,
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
            -- A quality slot takes any of its tiers, so every tier carried counts. Where each tier
            -- needs its own count (`tierQty`), one tier fills the slot alone, so the crafts each
            -- tier covers are added up and said in the slot's own count. Locked units are counted
            -- the same way.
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
            -- Locked units count as owned, never toward what can be made now.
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
        -- Nothing was counted, so nothing is claimed.
        row.reagents = {}
        row.need, row.met, row.short = 0, 0, 0
        row.makes = nil
    else
        row.makes = makes or 0
    end
    return row
end

-- The shipped book's entry (WoW Forever), for a recipe no window has read yet.
function view.bookRow(key)
    return callable(BBB.CraftBookRow) and BBB:CraftBookRow(key) or nil
end

-- The live window's row first, then the saved one, then the shipped book. A live row with
-- unreadable materials takes the saved ones.
local function recipeRecord(key, liveRow, liveLine, held, carried, memo, entry)
    if callable(BBB.CraftQualityProject) then
        local token = entry and entry.allocation
        if liveRow then
            liveRow = BBB:CraftQualityProject(key, liveRow, memo, token, entry ~= nil)
        elseif held or token then
            held = BBB:CraftQualityProject(key, held or {}, memo, token, entry ~= nil)
        end
    end
    if type(liveRow) ~= "table" and type(held) ~= "table" then held = view.bookRow(key) end
    local row = nil
    if type(liveRow) == "table" then row = bomRecord(key, liveRow, carried, liveLine) end
    if type(held) == "table" and (row == nil or not row.readable) then
        local stored = bomRecord(key, held, carried, nil)
        if stored.readable or row == nil then
            if row ~= nil then
                -- The recipe is in the open window, so the row keeps the live identity, which the
                -- craft press reads again.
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

-- `typed` uses the prices the player typed for the recipe (Known rows only). A row with a craft
-- count counts its parts over all its crafts.
local function mathInput(row, typed)
    local reagents = {}
    for index = 1, #(row.reagents or {}) do
        local entry = row.reagents[index]
        reagents[index] = { itemId = entry.itemId, qty = entry.perCraft or entry.need,
            alternatives = entry.alternatives, tierQty = entry.tierQty,
            optional = entry.optional }
    end
    -- An unknown made count leaves the product out: cost only, never a value. A queued row's own
    -- key is the queue's, so the player's choices are found by the recipe's key.
    return { reagents = reagents, outputItemId = not row.qtyUnknown and row.outputItemId or nil,
        outputQty = row.outputQty or row.outputQtyPerCraft, key = row.recipeKey or row.key,
        crafts = row.crafts or (row.recipeKey ~= nil and row.remaining) or nil, ways = row.ways,
        outlet = true, typed = typed == true, allocation = row.allocation }
end

-- An enchant's product is left out, so that it is costed only: a Retail schematic can name the
-- vellum scroll as its output.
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

--- When a figure's price was seen: the merchant visit for a vendor price, else the quote's own
--- time. Nil where it has none.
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

--- The game's own list price of a merchant's good, which has no date.
function BBB.CraftFigureShipped(figure)
    return type(figure) == "table" and figure.basis == "vendor" and figure.at == nil
end

--- Whether `figure` replaces `oldest` as the price a sum's age names: the older of two dated ones,
--- a dated one before an undated one, and a merchant's list price last.
function BBB.CraftFigureOlder(figure, at, oldest, oldestAt)
    if oldest == nil then return true end
    if at ~= nil then return oldestAt == nil or at < oldestAt end
    return oldestAt == nil and BBB.CraftFigureShipped(oldest) and not BBB.CraftFigureShipped(figure)
end

-- A row is only as fresh as the oldest figure behind it.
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
    consider(BBB.CraftSaleFigure(sums))
    -- Leaves out which character visited the merchant; the price's own line says that.
    if oldest ~= nil and oldest.basis == "vendor" and oldest.shared then
        return { copper = oldest.copper, basis = "vendor", at = oldest.at }
    end
    return oldest
end

-- The tooltip's source and age, shortened for a column ("your scan · 3h ago"). Each form has its
-- own key, so that a translation can pick a short spelling. Retail and WoW Forever use
-- `view.ageCell` instead.
local function shortAgeText(self, figure)
    if type(figure) ~= "table" then return nil end
    local whole = self:CraftFigureText(figure, true)
    if whole == nil then return nil end
    if view.ageCell ~= nil then return view.ageCell(self, figure, whole) end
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

-- Whether the row has a known cost for its age to date; always true on the Classic manifests.
function view.costed(row)
    return BBB.FIRST_OPEN ~= true or type(row.math) ~= "table" or row.math.cost ~= nil
end

--- When the price that a row's Age cell names was seen, on any of the lists; nil where the cell names none or
--- one without a date.
function view.ageStamp(row)
    if not row.figures or row.part ~= nil then return nil end
    local costed, learn, stamp = view.costed(row), row.learnRow and row.learnFigure or nil, nil
    if type(learn) == "table" and learn.basis == "favor" then learn = learn.from end
    for _, figure in ipairs({ row.figure or false, learn or false, costed and oldestFigure(row.math) or false,
        costed and row.learnRow and row.stationFigure or false }) do
        local at = BBB:CraftFigureStamp(figure)
        if at ~= nil and (stamp == nil or at < stamp) then stamp = at end
    end
    return stamp
end

--- Returns the cell's text, and what the hover adds where the cell says less.
function BBB:CraftFigureAgeText(figure)
    return shortAgeText(self, figure)
end

--- The same for the oldest figure behind a row. On Retail and WoW Forever nil where the cost is not
--- known, since no figure shows.
function BBB:CraftRowAgeText(row)
    if type(row) ~= "table" or not row.figures or not view.costed(row) then return nil end
    if type(row.math) == "table" and row.math.sale == "vendor" then
        return view.vendorAge(self, row.math)
    end
    return shortAgeText(self, oldestFigure(row.math))
end

-- The product goes to a vendor, which has no age, so the age is that of the oldest other price.
-- `extra` is one more figure (a To learn row's cost). Retail and WoW Forever only: Classic sums name no
-- buyer.
function view.vendorAge(self, sums, extra)
    local oldest = oldestFigure(sums)
    if type(extra) == "table" then
        local at = self:CraftFigureStamp(extra)
        local held = oldest ~= nil and self:CraftFigureStamp(oldest) or nil
        if oldest == nil or (at ~= nil and (held == nil or at < held)) then oldest = extra end
    end
    local short, said = nil, nil
    if oldest ~= nil then short, said = shortAgeText(self, oldest) end
    return short or label("CRAFT_FIGURE_VENDOR", "vendor"), said
end

function view.learnAge(self, row)
    local sums = type(row.math) == "table" and view.costed(row) and row.math or nil
    if sums ~= nil and sums.sale == "vendor" then
        local figure = row.learnFigure
        return view.vendorAge(self, sums, figure and figure.basis == "favor" and figure.from or figure)
    end
    return row.ageText, row.ageSaid
end

-- Each recipe key this character knows, with its profession line.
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

-- What CraftLearn.lua's sources last said of the professions behind the list (its `more`), and `only`, the
-- one the list holds where there is no other.
view.learnMore = {}

-- The recipes this character could learn, priced like known ones but never "ready". Sorted without
-- reading a price: the open profession first, then the highest skill, then the key. The All view
-- lists each profession's whole book.
function view.learnRows(self, carried, memo)
    local all = view.learnAllShown(self)
    if not callable(self.CraftLearnSources) or not callable(self.CraftLearnOffered)
        or self:CraftLearnOffered() ~= true then
        return view.learnFiltered(self, {}, all), 0, 0
    end
    local ok, sources, read, unread, more = pcall(self.CraftLearnSources, self, memo, carried, all)
    view.learnMore = ok and type(more) == "table" and more or {}
    if not ok or type(sources) ~= "table" then return view.learnFiltered(self, {}, all), 0, 0 end
    view.learnMore.only = read == 1 and view.learnMore.unread == nil and #sources > 0 and sources[1].profession or nil
    -- Priced from bought materials only; nothing counts as made.
    local bought = view.boughtMemo(memo)
    local rows = {}
    for _, source in ipairs(sources) do
        if type(source) == "table" and type(source.key) == "string" then
            local row = bomRecord(source.key, source, carried, nil)
            row.profession = professionName(source.profession)
            row.learnRow, row.elsewhere = true, true
            row.learnSkill = tonumber(source.from)
                or (type(source.learn) == "table" and tonumber(source.learn.skill)) or nil
            row.learnTaught, row.learnItem = source.taught, source.scroll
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

-- The saved recipes are account-wide, so one is listed only when this character knows it. The live
-- window wins over the saved row, and the shipped book (WoW Forever) fills in what neither has.
-- Without `memo` the rows carry no figures. `learn` lists the recipes to learn instead, never mixed
-- with these.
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
            carried, memo)
        if row ~= nil then
            -- The profession from this character's own index, where no live window named it.
            if row.line == nil and type(known[key]) == "string" then
                row.knownLine = known[key]
            end
            if row.family == nil then row.family = lineFamily(self, row.line or row.knownLine) end
            row.profession = professionName(row.line) or professionName(row.knownLine)
            -- Made in the profession window, never by a press here: the separate window's recipe,
            -- an enchant, or one with a material choice.
            row.enchant = view.rowTargetBound(self, row)
            row.elsewhere = row.family == "craft" or row.enchant or view.rowSlotted(self, row)
            attachMath(self, row, memo, true)
            if view.holdBack ~= nil then view.holdBack(self, row, key, carried, memo) end
            rows[#rows + 1] = row
        end
        held[key], fresh[key] = nil, nil
        -- A caller that prices a whole book over several frames yields here (CraftOverviewFirst).
        if memo ~= nil and memo.turn ~= nil then memo.turn() end
    end
    -- Either every row shows figures or none does.
    local usable = memo ~= nil and callable(self.CraftQuotesUsable)
        and self:CraftQuotesUsable(memo) or false
    for index = 1, #rows do rows[index].figures = usable end
    -- The open profession first, then by name, then what can be made now, then what is closest.
    -- `pairs` has no order, so the key breaks ties.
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

--- The recipe `key` as a Recipes row, for one that no window has listed for the character played: what
--- the store or the shipped book says it takes, held against `carried` (none: another character's, held
--- against nothing) and priced by `memo`. Nil where neither says what it takes.
function BBB:CraftUnlistedRow(key, carried, memo)
    local held = callable(self.CraftSchematicFor) and self:CraftSchematicFor(key) or nil
    -- Another character's skill cannot be inferred from the character played.
    if not carried and held and callable(self.CraftQualityIsRanked) and self:CraftQualityIsRanked(key, held) then
        return nil
    end
    local row = recipeRecord(key, nil, nil, held, carried, memo)
    if row == nil or not row.readable then return nil end
    attachMath(self, row, memo)
    row.figures = memo ~= nil and callable(self.CraftQuotesUsable) and self:CraftQuotesUsable(memo) or false
    return row
end

-- WHAT CAN BE MADE NOW: what the bags cover and, on Retail and WoW Forever, what is short of nothing but
-- goods a merchant always has (`view.merchantCovers`, whose `sold` it takes). The tick, every count and the
-- Status's "Buy" go by it. The second answer is true for the merchant's half, kept on the row, which a
-- paint reads anew.
function view.canMake(self, row, sold)
    if (tonumber(row.makes) or 0) > 0 then return true, false end
    if row.buys == nil then
        row.buys = view.merchantCovers ~= nil and view.merchantCovers(self, row, sold or {}) or false
    end
    return row.buys, row.buys
end

-- What an empty Recipes page says to a character with no profession whose window lists recipes: there is none to
-- open. nil for any other, while that is not known, and off Retail and WoW Forever.
function view.learnsFirst(self)
    if not callable(self.ProfessionNoneToOpen) or self:ProfessionNoneToOpen() ~= true then return nil end
    return label("CRAFT_BOM_EMPTY_NO_PROFESSION", "Learn a crafting profession from a trainer first.")
end

--- The tab's state, plus the two numbers its sentences need. "You can make" counts what
--- the tick would keep (`view.canMake`): a recipe made in the profession window included.
function BBB:CraftBomState(rows)
    rows = rows or self:CraftBomRows()
    local total = rows and #rows or 0
    if total == 0 then return "no-recipes", 0, 0 end
    local makeable, sold = 0, {}
    for index = 1, total do
        if view.canMake(self, rows[index], sold) then makeable = makeable + 1 end
    end
    return "listing", total, makeable
end

function BBB:CraftBomStateText(state)
    if state == "no-recipes" then
        -- The game said the open window is another player's, so asking for a click would not help. The word
        -- stays on record once that window is shut.
        local okRefusal, refusal = false, nil
        if callable(self.CraftCaptureRefusal) then
            okRefusal, refusal = pcall(self.CraftCaptureRefusal, self)
        end
        if okRefusal and type(refusal) == "table" and openProfession() ~= nil then
            return label("CRAFT_BOM_EMPTY_FOREIGN",
                "The game marked the open profession window as another player's, so its"
                    .. " recipes were not listed.")
        end
        local learnFirst = view.learnsFirst(self)
        if learnFirst ~= nil then return learnFirst end
        -- WoW Forever's overview lists no recipe until the player clicks a profession.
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
    return nil
end

function BBB:CraftBomFooterText(total, makeable)
    local count = tonumber(total) or 0
    if count == 1 then
        return BBB.FormatLabel("CRAFT_BOM_FOOTER_ONE", "%d recipe · %d you can make",
            count, tonumber(makeable) or 0)
    end
    return BBB.FormatLabel("CRAFT_BOM_FOOTER", "%d recipes · %d you can make",
        count, tonumber(makeable) or 0)
end

--- The sentence while this realm has no prices, by cause. It says what to do in the game, and asks
--- for a scan only where the player's own scan is the one source.
function BBB:CraftNoFiguresText()
    local cause = nil
    if callable(self.CraftNoFiguresLapsedCause) then
        local ok, word = pcall(self.CraftNoFiguresLapsedCause, self)
        if ok then cause = word end
    end
    -- Prices this session showed and that have ended: never say "not yet".
    if cause == "lapsed" then
        return label("CRAFT_NO_PRICES_LAPSED", "Your prices have expired; the desktop app brings"
            .. " new ones. Counts and materials still work.")
    elseif cause == "lapsed_scan" then
        return label("CRAFT_NO_PRICES_LAPSED_SCAN",
            "Your prices have expired. Scan the auction house again to refresh them.")
    elseif cause == "lapsed_shut" then
        return label("CRAFT_OVERLAY_NO_PRICES_LAPSED", "Your prices have expired.")
    end
    if cause == "off" then
        return label("CRAFT_NO_PRICES_OFF",
            "Prices are switched off in the addon; counts and materials still work.")
    elseif cause == "identity" and callable(self.IdentityNoFiguresText) then
        return self:IdentityNoFiguresText()
    elseif cause == "no_pool" then
        return label("CRAFT_NO_PRICES_NO_POOL",
            "This realm has no market prices; counts and materials still work.")
    elseif cause == "no_scan" or cause == "delivered" or cause == "shut" then
        return label("CRAFT_NO_PRICES_NO_SCAN",
            "No market prices yet; counts and materials still work.")
    end
    return label("CRAFT_NO_PRICES",
        "No market prices here yet. Scan the auction house to see costs and profit.")
end

function view.bomReagentName(self, entry)
    if type(entry) ~= "table" then return "" end
    local named = professionName(entry.name) or self:CraftReagentName(entry)
    if not entry.alternatives and callable(self.CraftQualityReagentName) then
        return self:CraftQualityReagentName(entry.itemId, named)
    end
    return named
end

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
--- beside the ready word ("Ready · 2"); the row's hover says them all. Where a merchant always has all
--- that is missing it says to buy it (`view.canMake`).
function BBB:CraftBomShortText(row, compact)
    if type(row) ~= "table" then return nil end
    if not row.readable then
        return label("CRAFT_BOM_MATS_UNREADABLE",
            "the game did not list what this takes.")
    end
    -- The craft press stops on a locked material, so the cell says so.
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
    for _, entry in ipairs(row.lacking ~= nil and view.lackEntries(self, row) or {}) do
        parts[#parts + 1] = entry
    end
    local _, buys = view.canMake(self, row)
    if compact and #parts > 1 then
        if buys then return BBB.FormatLabel("CRAFT_BOM_BUY_MORE", "Buy %s +%d more", parts[1], #parts - 1) end
        return BBB.FormatLabel("CRAFT_BOM_SHORT_MORE", "Short %s +%d more", parts[1],
            #parts - 1)
    end
    if buys then return BBB.FormatLabel("CRAFT_BOM_BUY", "Buy %s", table.concat(parts, ", ")) end
    return BBB.FormatLabel("CRAFT_BOM_SHORT", "Short %s", table.concat(parts, ", "))
end

-- ── The prerequisite rows ───────────────────────────────────────────────────

--- Adds each wanted item's count to `into`. A block that was never read adds nothing.
local function bomBlockQty(block, wanted, into)
    if type(block) ~= "table" or not LOCATIONS.OBSERVING[block.cov] then return false end
    local rows = type(block.rows) == "table" and block.rows or {}
    local any = false
    for index = 1, #rows do
        local entry = rows[index]
        -- Every variant counts: a bare `i:<id>` names the item whatever its suffix.
        local itemId = type(entry) == "table" and tonumber(entry[1]) or nil
        if itemId ~= nil and wanted[itemId] then
            into[itemId] = (into[itemId] or 0) + (tonumber(entry[3]) or 0)
            any = true
        end
    end
    return any
end

--- The client's count under `GetItemCount`'s include flags. Nil where it gives none (no call, a
--- raise, a secret value).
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

--- What the client counts in this character's bank, or with `account` in the Warband bank, from
--- anywhere: its bank-inclusive count less the bags. Nil where it gives none.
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

--- What waits in this character's mailbox by item, off the reading every install keeps
--- (BBB:DashboardOwnMail, both its answers), on Retail and WoW Forever; nil on the Classic manifests,
--- where the location store alone holds one.
function view.ownMail(self)
    if BBB.FIRST_OPEN ~= true or not callable(self.DashboardOwnMail) then return nil end
    local ok, mail, sent = pcall(self.DashboardOwnMail, self)
    if not ok or type(mail) ~= "table" then return {}, {} end
    return mail, type(sent) == "table" and sent or {}
end

--- What the player's other characters of this side hold of `itemId` and could mail, on `found`: a
--- `retrieve` row a character and place with when it was read, no listing, no soulbound copy and nothing
--- that character needs itself (BBB:OwnHolders); none of what each buys for itself (BBB:OwnBuysItself).
--- Answers false while they are still being read after the login, and has the page ask again
--- (`view.othersUnread`).
function view.holdOthers(self, add, itemId)
    if callable(self.OwnBuysItself) and self:OwnBuysItself(itemId) then return true end
    local ok, rows, read = pcall(self.OwnHolders, self, itemId)
    for _, row in ipairs(ok and type(rows) == "table" and rows or {}) do
        local free = (tonumber(row.count) or 0) - (tonumber(row.bound) or 0) - (tonumber(row.kept) or 0)
        if row.place ~= "auctions" and free > 0 then
            add(itemId, { kind = "retrieve", location = row.place, qty = free, holder = row.character,
                name = row.character, at = row.at })
        end
    end
    if ok and read == false then view.othersUnread = true end
    return not (ok and read == false)
end

--- Where else on this account each wanted material is, as `{[itemId] = rows}`, and whether some
--- character's goods are still to be read: one walk of the location store for the whole pane.
--- On Retail and WoW Forever the banks are the client's own count, and the other characters
--- (`view.holdOthers`) and this one's mailbox (`view.ownMail`) are read on every install. On the Classic
--- manifests all of it is Locations.lua's record, which only the characters lane writes; where that holds
--- no reading of the bank the client's count stands in.
local function bomPositions(self, wanted)
    local found, unread = {}, false
    local others, mailed = callable(self.OwnHolders), view.ownMail(self)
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

    -- Who can mail this character on the Classic manifests: another character's stock arrives only
    -- by mail, which reaches the same realm, region and faction. Stock elsewhere is neither a
    -- `retrieve` row nor a holding that makes a material less short.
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
        if others or ownRealm == nil or type(key) ~= "string" then return false end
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

    -- Only the newest reading of the Warband bank counts: an older one may hold stock since moved
    -- to the bags, and adding readings of one bank would invent stock. A block that was not read
    -- replaces nothing.
    local shared = {}
    local ownBankRead, warbandRead = false, false
    -- The record is as old as the last visit, and a craft takes from a shut bank too, so on Retail and WoW
    -- Forever it stands only where the client gives no count.
    local first = BBB.FIRST_OPEN == true
    local function counted(itemId, account)
        return first and view.clientBankCount(itemId, account) ~= nil
    end
    for key, record in pairs(stored or {}) do
        if type(record) == "table" and type(record.blocks) == "table" then
            local identity = type(record.identity) == "table" and record.identity or {}
            local holder = professionName(identity.name)
            local mine = own ~= nil and key == own
            local reachable = not mine and holder ~= nil and mailable(key)
            for _, block in ipairs(record.blocks) do
                local where = type(block) == "table" and block.loc or nil
                if where == "warband_bank" then
                    if LOCATIONS.OBSERVING[block.cov] then
                        warbandRead = true
                        local scope = tostring(block.scope or "")
                        local at = tonumber(block.at) or tonumber(record.at) or 0
                        local newest = shared[scope]
                        if newest == nil or at > newest.at
                            or (at == newest.at
                                and tostring(key) > tostring(newest.key)) then
                            local seen = {}
                            bomBlockQty(block, wanted, seen)
                            shared[scope] = { at = at, key = key, seen = seen }
                        end
                    end
                elseif (mine and LOCATIONS.WITHDRAW[where] and not (where == "mail" and mailed ~= nil))
                    or (reachable and LOCATIONS.RETRIEVE[where]) then
                    if mine and where == "bank" and LOCATIONS.OBSERVING[block.cov] then
                        ownBankRead = true
                    end
                    local seen = {}
                    bomBlockQty(block, wanted, seen)
                    for itemId, qty in pairs(seen) do
                        if qty > 0 then
                            if not mine then
                                add(itemId, { kind = "retrieve", location = where,
                                    qty = qty, holder = holder })
                            elseif where == "mail" or not counted(itemId) then
                                add(itemId, { kind = "withdraw", location = where,
                                    qty = qty })
                            end
                        end
                    end
                end
            end
        end
    end
    for _, reading in pairs(shared) do
        for itemId, qty in pairs(reading.seen) do
            if qty > 0 and not counted(itemId, true) then
                add(itemId, { kind = "withdraw", location = "warband_bank", qty = qty })
            end
        end
    end
    for itemId in pairs(type(wanted) == "table" and wanted or {}) do
        local id = tonumber(itemId)
        if id and others and not view.holdOthers(self, add, id) then unread = true end
        local waiting, bought = 0, false
        if id and mailed ~= nil then waiting, bought = self:CraftMailCount(id) end
        if waiting > 0 then
            add(id, { kind = "withdraw", location = "mail", qty = waiting, coming = bought or nil })
        end
        local bank = id and (first or not ownBankRead) and view.clientBankCount(id) or nil
        if bank ~= nil and bank > 0 then
            add(id, { kind = "withdraw", location = "bank", qty = bank })
        end
        local warband = id and (first or not warbandRead) and view.clientBankCount(id, true) or nil
        if warband ~= nil and warband > 0 then
            add(id, { kind = "withdraw", location = "warband_bank", qty = warband })
        end
    end
    return found, unread
end

--- The rows a pane shows of `found`, bomPositions' answer, for one material: one a place, with what lies
--- there of every quality that fills its slot (`others`, the item ids beside `itemId`).
function view.placesOf(self, found, itemId, others)
    local list, byPlace = {}, {}
    local function take(id)
        for _, entry in ipairs(found[id] or {}) do
            local place = ("%s/%s/%s/%s"):format(entry.kind, entry.location, tostring(entry.holder),
                tostring(entry.coming))
            local held = byPlace[place]
            if held == nil then
                -- A copy: another slot can take the same item.
                held = {}
                for key, value in pairs(entry) do held[key] = value end
                byPlace[place], list[#list + 1] = held, held
            else
                held.qty = held.qty + entry.qty
                if entry.at ~= nil and (held.at == nil or entry.at < held.at) then held.at = entry.at end
            end
        end
    end
    take(itemId)
    for _, other in ipairs(type(others) == "table" and others or {}) do
        if other ~= itemId then take(other) end
    end
    -- What this character can walk to first, then the largest holding; the last two keep the order
    -- the same on every paint.
    table.sort(list, function(a, b)
        if a.kind ~= b.kind then return a.kind == "withdraw" end
        if a.qty ~= b.qty then return a.qty > b.qty end
        if a.location ~= b.location then return a.location < b.location end
        return tostring(a.holder) < tostring(b.holder)
    end)
    for index = #list, DETAIL.MAX_PREREQ_ROWS + 1, -1 do list[index] = nil end
    if callable(self.CallOwnCharacters) then self:CallOwnCharacters(list) end
    return list
end

--- What this account holds of each wanted item OUTSIDE this character's bags, as
--- `{ [itemId] = { bank = n, alts = n } }`: `bank` is this character's own bank and
--- mailbox (what it bought and has not collected included) plus the Warband bank,
--- `alts` what every other character could mail. `wanted` is
--- `{ [itemId] = true }`. One walk of the location store. The second answer is true while the other
--- characters' goods are still being read after the login: `alts` is then not known yet.
function BBB:CraftStoredCounts(wanted)
    local out = {}
    if type(wanted) ~= "table" then return out end
    local found, unread = bomPositions(self, wanted)
    for itemId, list in pairs(found) do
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
    return out, unread
end

--- Which of `wanted` (`{ [itemId] = true }`) this character has past its bags: `{ [itemId] = "bank" or
--- "mail" }`, its own bank or the account's by the client's count, else its mailbox or what it bought
--- and has not collected. One count an item, for a list that asks after every recipe item.
function BBB:CraftStoredPlaces(wanted)
    local out, mailed = {}, view.ownMail(self) or {}
    local coming = callable(self.BoughtComingItems) and self:BoughtComingItems() or {}
    for itemId in pairs(wanted) do
        local all = view.clientItemCount(itemId, true, false, true, true)
        if all ~= nil and all > 0 and all > (view.clientItemCount(itemId) or all) then
            out[itemId] = "bank"
        elseif (mailed[itemId] or 0) > 0 or (coming[itemId] or 0) > 0 then
            out[itemId] = "mail"
        end
    end
    return out
end

--- How many of an item wait in this character's mailbox: the larger of what its last reading holds and
--- what was bought and not collected, which tell of one mail, and what was mailed to it since that
--- reading on top. `but` leaves so many of the bought ones out. Second, whether the bought ones are the
--- larger.
function BBB:CraftMailCount(itemId, but)
    itemId = tonumber(itemId)
    if itemId == nil then return 0, false end
    local mail, sent = view.ownMail(self)
    local since = sent and tonumber(sent[itemId]) or 0
    local read = (mail and tonumber(mail[itemId]) or 0) - since
    local ok, coming = false, nil
    if callable(self.BoughtComing) then ok, coming = pcall(self.BoughtComing, self, itemId) end
    coming = (ok and tonumber(coming) or 0) - (tonumber(but) or 0)
    return math.max(read, coming) + since, coming > read
end

-- Where else on this account this one material is, as display rows, and whether some character's
-- goods are still to be read: `withdraw` for a store this character can walk to, `retrieve` for one
-- only another character can reach. `itemKey` is a canonical `i:<id>` or `i:<id>:<variant>`
-- key; `others` the ids of the other qualities that fill its slot, which count with it.
function BBB:CraftBomPrerequisites(itemKey, others)
    local itemId = tonumber(tostring(itemKey or ""):match("^i:(%d+)"))
    if itemId == nil then return {} end
    local wanted = { [itemId] = true }
    for _, other in ipairs(type(others) == "table" and others or {}) do wanted[other] = true end
    local found, unread = bomPositions(self, wanted)
    return view.placesOf(self, found, itemId, others), unread
end

--- How long ago another character's goods were read, once that is over a day ("6 d ago"), or nil.
function view.readAge(self, at)
    local now = callable(self.ServerNow) and tonumber(self:ServerNow()) or nil
    if type(at) ~= "number" or now == nil or now - at <= 86400 then return nil end
    return (BBB.AgeAgoText(now - at, { units = 1 }))
end

--- One prerequisite row's sentence, naming the location and — where the stock
--- belongs to somebody else — the holder, as a tooltip calls it (`called`), and the reading's age once
--- it is over a day old.
function BBB:CraftBomPrereqText(entry)
    if type(entry) ~= "table" then return nil end
    if entry.coming then
        return BBB.FormatLabel("SHOP_IN_MAIL", "%d in the mail", tonumber(entry.qty) or 0)
    end
    local resolver = LOCATIONS.TEXT[entry.location]
    local where = resolver and resolver() or nil
    if where == nil then return nil end
    if entry.kind == "retrieve" then
        local text = BBB.FormatLabel("CRAFT_BOM_RETRIEVE", "retrieve %d from %s's %s",
            tonumber(entry.qty) or 0, tostring(entry.called or entry.holder), where)
        local age = view.readAge(self, entry.at)
        return age ~= nil and text .. BBB.JoinSeparator() .. age or text
    end
    return BBB.FormatLabel("CRAFT_BOM_WITHDRAW", "withdraw %d from your %s",
        tonumber(entry.qty) or 0, where)
end

-- The quantity set on the Recipes tab; its setters are below.
local bomCraft

-- The detail's lines at `qty` crafts, because Queue and Shop this act on that quantity. A short
-- material is followed by where else the account holds it.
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
    -- One walk for every short material, not one per reagent.
    local wanted, short = {}, false
    -- Locked units count as held: what is short is what to fetch or buy.
    local function held(entry) return entry.have + (tonumber(entry.locked) or 0) end
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if entry.need * crafts > held(entry) then
            wanted[entry.itemId] = true
            for _, other in ipairs(entry.alternatives or {}) do wanted[other] = true end
            short = true
        end
    end
    for _, need in ipairs(row.lacks or {}) do
        for _, item in ipairs(need.items) do wanted[item] = true end
        short = true
    end
    local positions = short and bomPositions(self, wanted) or {}
    -- Missing stations and tools come first, because the pane gives up its last lines. One of each
    -- is enough for any count.
    for index, need in ipairs(row.lacks or {}) do
        lines[#lines + 1] = { short = true, itemId = need.itemId, figure = row.lackFigures[index] or nil,
            text = PANE.reagentText(self:CraftReagentName({ itemId = need.itemId }), 0, 1) }
        for _, item in ipairs(need.items) do
            for _, prereq in ipairs(view.placesOf(self, positions, item)) do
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
            for _, prereq in ipairs(view.placesOf(self, positions, entry.itemId, entry.alternatives)) do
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
--
-- Kept for the session. The key is a recipe key, so a new plan does not clear it.
local bomSelection = { key = nil }

-- Reset on every selection change. Queueing is limited only by `CRAFT_QUEUE_MAX_QTY`; a craft is
-- limited by the bags, which the line under the stepper says before the press.
bomCraft = { qty = 1 }

local function queueQtyMax()
    local n = tonumber(BBB.CRAFT_QUEUE_MAX_QTY)
    if n == nil or n ~= n or n < 1 or n ~= math.floor(n) then return 1000 end
    return n
end

-- Until the player sets a count, Retail and WoW Forever show what the queue holds, because Queue
-- and Shop this set the queue to the count shown. Elsewhere it is 1.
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
        -- Whether the pane has room for its estimate row is decided anew for each recipe
        -- (`view.holdSoldPlace`).
        view.soldAway = nil
    end
    bomSelection.key = key
    -- A recipe another surface asked for stands in the list until another is picked.
    if view.asked ~= key then view.asked, view.askedLine = nil, nil end
    return true
end

--- The most one Craft press may ask for: what the materials it can draw on allow, and at least one.
function BBB:CraftBomQtyCeiling(row)
    if type(row) ~= "table" then return 1 end
    local makes = tonumber(row.makes)
    if makes == nil or makes ~= makes or makes < 1 then return 1 end
    return math.floor(makes)
end

--- Returns the value that stands after the limits.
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

-- Why a press waits for a number typed and not entered; false is one that no queued recipe takes.
function view.editReason(draft)
    if draft == false then return BBB:CraftQueueRefusalText("qty_invalid") end
    return label("SHOP_BUY_DRAFT", "Press Enter to save your changes first.")
end

function view.recipeEditReason() return view.editReason(view.bomDraft) end

function view.typedCount(box)
    local n = tonumber(box:GetContents())
    return n ~= nil and n == math.floor(n) and n >= 1 and n <= queueQtyMax() and n or false
end

--- What stands typed over the count of the queued row `key` and is not entered: nil for nothing.
function view.queuedDraft(key)
    local panel = view.pane
    local stepper = panel ~= nil and panel.queued or nil
    if stepper == nil or key == nil or panel._queuedKey ~= key or not call(stepper.box, "HasFocus") then
        return nil
    end
    local n = view.typedCount(stepper.box)
    if n == stepper:GetValue() then return nil end
    return n
end

function view.queuedEditReason() return view.editReason(view.queuedDraft(view.queueLocalKey)) end

-- Craft next is armed for the count the queue holds, so it stands down at once. Shop missing in its place
-- takes the number itself.
function view.queuedTyped(userInput)
    if userInput == false then return end
    if view.shopHere == nil and view.queuedDraft(view.queueLocalKey) ~= nil then
        standDownLane(BBB, "queueLocal", "guided", view.queuedEditReason)
    end
    scheduleRefresh()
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
    local n = view.typedCount(box)
    if n == bomCraft.qty then n = nil end
    if n == view.bomDraft then return end
    view.bomDraft = n
    if n ~= nil then standDownLane(BBB, "recipes", "guided", view.recipeEditReason) end
    scheduleRefresh()
end

-- Limited by the quantity, the bags and this client's cast limit.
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

--- Says when one press makes fewer than asked. Where the shipped book times the recipe (WoW
--- Forever), it says how long the count takes instead. The second answer is for a bar with less
--- room.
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

-- The craft request for one row, or nil where its materials are unreadable. The adapter reads the
-- row again in the click and counts the materials itself.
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
        allocation = row.allocation and row.allocation.token,
        queued = row.origin == "local",
        applyConcentration = row.allocation and row.allocation.apply,
        spellId = row.spellId,
        itemId = row.outputItemId,
        index = row.index,
        -- Without the profession, the adapter could only stop on the list index instead of saying
        -- which window to open.
        profession = row.line or row.professionLine or row.knownLine,
        recipeName = self:CraftBomRecipeName(row),
        outputQtyPerCraft = tonumber(row.outputQty) or 1,
        reagents = reagents,
        qty = wanted,
        castLimit = self:CraftBomQtyCeiling(row),
    }
end

function BBB:SelectCraftBomRow(key)
    view.setBomSelected(self, key)
    view.recipesSaid = nil
    if not view.fromList then view.reveal.recipes = true end
    self:RefreshCraftingSection()
    return true
end

--- Opens the window on the recipe, even where a filter or search would hide it. Returns whether it
--- is on screen.
function BBB:ShowCraftRecipe(key)
    if not view.recipeKey(key) or not callable(self.ShowUIWindow) or not callable(UI.ShowSection)
        or (callable(UI.SectionHidden) and UI.SectionHidden(SECTION_ID))
        or self:ShowUIWindow() ~= true or UI.ShowSection(SECTION_ID) ~= true then
        return false
    end
    view.learnOn, chooser.line = false, nil
    view.setBomSelected(self, key)
    view.asked, view.recipesSaid, view.reveal.recipes = key, nil, true
    view.askedLine = callable(self.LevelingBookLineOfSpell)
        and self:LevelingBookLineOfSpell(tonumber(key:match("^s:(%d+)$"))) or nil
    return self:SelectCraftingTab("recipes")
end

--- A paint passes its own `rows`, so that the recipes are not walked twice.
local function bomSelectedRow(self, rows)
    local key = bomSelection.key
    if key == nil then return nil end
    if type(rows) ~= "table" then rows = self:CraftBomRows() end
    for index = 1, #rows do
        if rows[index].key == key then return rows[index] end
    end
    return nil
end

-- What `crafts` of `row` are short of after everything the account holds, since a stored stack is
-- fetched, not bought. For the Classic clients, where no material has qualities and none is made.
local function rowShortfall(self, row, crafts, memo)
    if type(row) ~= "table" or not row.readable or not callable(self.CraftNeeds) then
        return {}
    end
    local wanted = {}
    for _, entry in ipairs(row.reagents or {}) do wanted[entry.itemId] = true end
    if memo == nil and callable(self.CraftQuoteMemo) then
        memo = self:CraftQuoteMemo(view.basis, nil, true)
    end
    local ok, needs = pcall(self.CraftNeeds, self, { rows = { { recipe = mathInput(row), crafts = crafts } },
        carried = self:CraftCarried(), stored = self:CraftStoredCounts(wanted), memo = memo })
    if not ok or type(needs) ~= "table" then return {} end
    local out = {}
    for _, line in ipairs(needs.lines or {}) do
        if (tonumber(line.short) or 0) > 0 then
            out[#out + 1] = { itemId = line.itemId, short = line.short }
        end
    end
    return out
end

--- Whether the chosen quantity is short of something the account holds nowhere.
function BBB:CraftBomShopArmable(rows)
    local row = bomSelectedRow(self, rows)
    if row == nil or not row.readable then return false end
    if not callable(self.CraftShopShortfall) then return false end
    return #view.rowLines(self, row, view.bomDraft or bomCraft.qty) > 0
end

--- What must be bought, as `{ itemId, short }` lines. Retail and WoW Forever count as the queue
--- does.
function view.rowLines(self, row, crafts, memo)
    if view.rowPlan == nil then return rowShortfall(self, row, crafts, memo) end
    local plan = view.rowPlan(self, row, crafts, memo)
    return plan ~= nil and plan.lines or {}
end

-- Opens Shopping (Classic clients) on the first of `lines` that the list holds, else on its first
-- line.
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
-- shortfall handed over, in order, with what `left` (BBB:CraftShopQueue's) leaves off the list said over
-- it (Retail and WoW Forever).
local function openShoppingOn(self, listId, lines, left)
    -- A Shopping section the player hid is not opened; the current section repaints to say what was
    -- written.
    if callable(UI.SectionHidden) and UI.SectionHidden("shopping") then
        if callable(UI.RepaintOpenSection) then pcall(UI.RepaintOpenSection) end
        return false
    end
    local version = callable(self.GetGameVersion) and self:GetGameVersion() or nil
    if version ~= "retail" and version ~= "forever" then
        return view.openShoppingClassic(self, listId, lines)
    end
    if listId ~= nil and callable(self.ShoppingShowList) then
        local said, short = view.leftOffText(self, left)
        pcall(self.ShoppingShowList, self, listId, lines, said or "", short)
    end
    return callable(UI.ShowSection) and UI.ShowSection("shopping") == true
end

--- What a press left off the list because another of the player's characters has it, `left` as
--- BBB:CraftShopQueue answers it: "40 × Runecloth on Bankalt", the two largest and how many more there
--- are, each with how old that reading is once it is over a day; and the largest alone, for a line with
--- less room. nil for none.
function view.leftOffText(self, left)
    local held = {}
    for _, entry in ipairs(type(left) == "table" and left or {}) do
        local units, by = entry.units, {}
        view.holdOthers(self, function(_, row)
            local take = math.min(units, row.qty)
            units = units - take
            if take > 0 and by[row.holder] == nil then
                by[row.holder] = { name = row.holder, itemId = entry.itemId, units = 0, at = row.at }
                held[#held + 1] = by[row.holder]
            end
            if take > 0 then by[row.holder].units = by[row.holder].units + take end
        end, entry.itemId)
    end
    if #held == 0 then return nil end
    for index, each in ipairs(held) do each.index = index end
    table.sort(held, function(a, b)
        if a.units ~= b.units then return a.units > b.units end
        return a.index < b.index
    end)
    if callable(self.CallOwnCharacters) then self:CallOwnCharacters(held) end
    local function said(most)
        local parts = {}
        for index = 1, math.min(most, #held) do
            local each = held[index]
            local what = BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", each.units,
                self:CraftReagentName({ itemId = each.itemId }))
            local age = view.readAge(self, each.at)
            parts[index] = age ~= nil and BBB.FormatLabel("TOOLTIP_WHO_HOLDS_AGED", "%s on %s, %s", what,
                each.called or each.name, age)
                or BBB.FormatLabel("TOOLTIP_WHO_HOLDS", "%s on %s", what, each.called or each.name)
        end
        if #held > most then parts[#parts + 1] = ("+%d"):format(#held - most) end
        return table.concat(parts, BBB.JoinSeparator())
    end
    return said(2), said(1)
end

-- `lowered` and `removed` count the list lines the press took down or off.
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

--- Lists what the selected recipe is short of, then opens Shopping. On Retail and WoW Forever the
--- recipe is queued first and the list takes the whole queue's shortage. It writes the player's own
--- queue and list and buys nothing. Returns whether the list holds what is missing.
function BBB:CraftBomShopThis()
    if not view.finishRecipeQuantity() then return false end
    -- Priced as the pane is, so that a material the cost makes is shopped as its own materials.
    local memo = callable(self.CraftQuoteMemo) and self:CraftQuoteMemo(view.basis, nil, true) or nil
    local rows = self:CraftBomRows(nil, memo)
    local row = bomSelectedRow(self, rows)
    if row == nil then return false end
    local lines = view.rowLines(self, row, bomCraft.qty, memo)
    if #lines == 0 or not callable(self.CraftShopShortfall) then return false end
    local listId, added, sentence, lowered, removed, left
    if callable(self.CraftShopQueue) then
        local queued, why = view.queueAt(self, row, bomCraft.qty)
        if queued == nil then
            view.recipesSaid = why
            self:RefreshCraftingSection()
            return false
        end
        local short, heldOn
        listId, added, lowered, removed, short, heldOn, left = self:CraftShopQueue(row.key)
        -- A leveling route's list already holds all of it, so that list is opened.
        if heldOn ~= nil and added + lowered + removed == 0 then
            openShoppingOn(self, heldOn.id, lines, left)
            view.recipesSaid = view.shopAlready(heldOn.name)
            return true
        end
        lines = short or lines
        -- Nothing to list: another craft on the queue makes what this one lacks.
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
    openShoppingOn(self, listId, lines, left)
    -- Set again after the hand-off, because leaving the section clears it.
    view.recipesSaid = said
    return true
end

--- On Retail and WoW Forever the queue then holds exactly `qty`, however often this is pressed; the
--- Classic manifests add to it. Returns the count queued, or nil and the refusal's sentence.
function view.queueAt(self, row, qty)
    if not callable(self.CraftQueueAdd) then return nil end
    local key = row.key
    if not tostring(key):match("^[si]:%d+$") then
        return nil, self:CraftQueueRefusalText("recipe_invalid")
    end
    local line = row.line or row.knownLine
    if line == nil and callable(self.CraftKnownLineOf) then line = self:CraftKnownLineOf(key) end
    local queued, code, sentence
    local allocation = row.allocation and row.allocation.token
    local shown = view.qualityShown
    if row.qualityBlocked or (shown and shown.key == key and shown.token ~= allocation) then
        return nil, label("CRAFT_QUALITY_CHANGED", "Check quality and materials again.")
    end
    if BBB.FIRST_OPEN == true and self:CraftQueueQty(key) > 0 then
        queued, code, sentence = self:CraftQueueSet(key, qty, allocation)
    else
        -- The separate enchanting window's recipe is made by hand there; its spell name lets that
        -- cast count the queued row down.
        queued, code, sentence = self:CraftQueueAdd(key, qty, line,
            row.family == "craft" and row.clientName or nil, allocation)
    end
    if queued == nil then return nil, sentence or self:CraftQueueRefusalText(code) end
    -- From here on the count shown follows the queue.
    if key == bomSelection.key then bomCraft.own = nil end
    return queued
end

function view.queuedSaid(self, row, qty)
    return BBB.FormatLabel("CRAFT_QUEUED", "Queued: %s × %d. It is on the Queue tab.",
        self:CraftBomRecipeName(row), qty)
end

--- Returns the quantity queued, or nil, and the sentence the tab shows.
function BBB:CraftBomQueueThis()
    if not view.finishRecipeQuantity() then return nil end
    local memo = view.qualityShown and self:CraftQuoteMemo(view.basis, nil, true) or nil
    local rows = self:CraftBomRows(nil, memo)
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

function view.learnShown(self)
    return view.learnOn == true and view.learnChips ~= nil and view.chipsFit ~= false
end

--- `all` widens To learn to each profession's whole book (WoW Forever); nil keeps the last choice.
--- It is not saved, and the selection is cleared when the view changes. Returns false where the
--- client has no To learn view.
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

--- Open the window on the Recipes tab at profession `line`: on its recipe `key`, or with no key on
--- what `line` still has to learn, with no filter of that view left on. The recipe is listed whatever
--- the tab's search, floor and hidden recipes would leave out, until another is picked. Answers
--- whether the tab came up.
function BBB:OpenCraftRecipes(line, key)
    if callable(UI.SectionHidden) and UI.SectionHidden(SECTION_ID) then return false end
    if not (callable(self.ShowUIWindow) and self:ShowUIWindow() == true and callable(UI.ShowSection)
        and UI.ShowSection(SECTION_ID) == true) then
        return false
    end
    if view.bomList ~= nil then call(view.bomList, "ClearSearch") end
    view.learnOn, view.learnAll = key == nil and view.learnChips ~= nil, false
    if key == nil then
        view.learnFilter.source, view.learnFilter.bound, view.learnFilter.floor = nil, false, nil
    end
    chooser.line = type(line) == "string" and line ~= "" and line or nil
    chooser.named = chooser.line
    view.setBomSelected(self, key)
    view.asked = key
    view.recipesSaid = nil
    view.reveal.recipes = key ~= nil or nil
    return self:SelectCraftingTab("recipes")
end

-- Only WoW Forever's shipped book says how each recipe is taught.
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

function view.recipeCount(count)
    if count == 1 then return label("CRAFT_LEARN_FOOTER_ALL_ONE", "1 recipe") end
    return BBB.FormatLabel("CRAFT_LEARN_FOOTER_ALL", "%d recipes", count)
end

--- The To learn view's count on the title row: never money. The All view says how many of the
--- recipes of the professions in view the character knows ("Known 45 of 398"). The second answer, or nil, is
--- the count with what follows it (`view.learnFollows`).
function BBB:CraftLearnFooterText(total)
    local count = tonumber(total) or 0
    local line = chooser.narrowsTo()
    local said
    if view.learnAllShown(self) then
        local known, all = 0, 0
        for name, counts in pairs(view.learnCounts or {}) do
            if line == nil or name == line then known, all = known + counts.known, all + counts.total end
        end
        said = BBB.FormatLabel("CRAFT_LEARN_FOOTER_KNOWN", "Known %d of %d", known, all)
    elseif count == 1 then
        said = label("CRAFT_LEARN_FOOTER_ONE", "1 to learn")
    else
        said = BBB.FormatLabel("CRAFT_LEARN_FOOTER", "%d to learn", count)
    end
    local follows = view.learnFollows(line)
    return said, follows ~= nil and said .. BBB.JoinSeparator() .. follows or nil
end

-- What the title row says after that count: the profession the list lacks until its window was opened
-- once, else, with one profession in view (`line`, or the character's only one), the skill the next recipe
-- is learned at, "about" where no trainer has shown it.
function view.learnFollows(line)
    local more = view.learnMore
    if line == nil and more.unread ~= nil then
        return BBB.FormatLabel("CRAFT_LEARN_FOOTER_OPEN", "open %s once", more.unread)
    end
    local soonest = type(more.next) == "table" and more.next[line or more.only or false] or nil
    if soonest == nil then return nil end
    if soonest.sure then return BBB.FormatLabel("CRAFT_LEARN_FOOTER_NEXT", "next at %d", soonest.skill) end
    return BBB.FormatLabel("CRAFT_LEARN_FOOTER_NEXT_ABOUT", "next at about %d", soonest.skill)
end

-- Where one recipe of the All view stands, from its source (CraftLearn.lua's `state`, the
-- skill it is learned at and the character's): `row.learnStanding` its word's name and
-- `row.learnRank` what its Status cell sorts by, what can be had soonest first and known
-- last; `row.learnShort` the skill points still to go; `row.band` where it turns yellow and grey.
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
        row.learnShort = from - skill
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

-- The All view's word for where a recipe stands, for its Status cell; `whole` with how far a skill is.
function view.learnStateWord(row, whole)
    local standing = row.learnStanding
    if standing == "known" then return label("CRAFT_LEARN_STATE_KNOWN", "Known") end
    if standing == "now" then return label("CRAFT_LEARN_STATE_NOW", "Can learn now") end
    if standing == "item" then return label("CRAFT_LEARN_STATE_ITEM", "Needs recipe item") end
    if standing == "skill" and whole then
        return BBB.FormatLabel("CRAFT_LEARN_STATE_SKILL_LEFT", "Needs skill %d, %d to go",
            tonumber(row.learnSkill) or 0, row.learnShort)
    end
    if standing == "skill" then
        return BBB.FormatLabel("CRAFT_LEARN_STATE_SKILL", "Needs skill %d",
            tonumber(row.learnSkill) or 0)
    end
    if standing == "gated" then return label("CRAFT_LEARN_STATE_GATED", "Can't learn yet") end
    if standing == "none" then return label("CRAFT_LEARN_STATE_NONE", "No source") end
    return nil
end

function view.learnStateClause(row)
    local state = row.learnState
    if state == "no_source" then
        return label("CRAFT_LEARN_NONE_ITEM", "No recipe item for it is left in the game.")
    elseif state == "not_at_trainer" then
        return label("CRAFT_LEARN_NONE_TRAINER", "Your trainer's list leaves it out.")
    elseif state == "scroll_gated" or state == "other_side" then
        -- The route's own words for what holds it back: a side, a standing and its faction, a
        -- specialisation or a level.
        return callable(BBB.CraftLearnGateText) and BBB:CraftLearnGateText(row) or nil
    end
    return nil
end

-- What a To learn or All row's hover says of where its recipe stands, past the Status cell (`shown`): all
-- of it where the player put that column away, and how far the skill is where the cell had no room
-- (`view.bomSkillFit`).
function view.standingHover(provider, row, shown)
    if row.learnStanding == nil then return nil end
    if not shown then return view.learnStateWord(row, true) end
    if provider.skillWhole or row.learnShort == nil then return nil end
    if row.learnShort == 1 then return label("CRAFT_LEARN_SKILL_LEFT_ONE", "1 point to go") end
    return BBB.FormatLabel("CRAFT_LEARN_SKILL_LEFT", "%d points to go", row.learnShort)
end

-- The set `bare` with its Status column `need` wide, built once for both, so that a repaint hands the list the
-- set it holds.
function view.skillSet(provider, bare, need)
    provider.skillSets = provider.skillSets or setmetatable({}, { __mode = "k" })
    local held = provider.skillSets[bare]
    if held ~= nil and held.need == need then return held.set end
    local set = { figureKeys = bare.figureKeys, fitKeys = bare.fitKeys }
    for index, column in ipairs(bare) do
        if column.key == "short" then
            local wide = {}
            for key, value in pairs(column) do wide[key] = value end
            wide.width, wide.minWidth = need, need
            column = wide
        end
        set[index] = column
    end
    provider.skillSets[bare] = { need = need, set = set }
    return set
end

--- THE ROOM TO SAY HOW FAR A SKILL IS, on the All view: the Status column grows to hold "Needs skill 205, 12
--- to go" whole where the names' slack alone pays for it and every column stands as it did; else its
--- cells keep the short words and the rows' hovers say the rest (`view.standingHover`).
function view.bomSkillFit(list, provider)
    local before, bare = provider.skillWhole, provider.columns
    provider.skillWhole = nil
    local most, need = provider.fill and provider.fill.skill or nil, nil
    local width = tonumber(call(list, "ColumnWidth", "short"))
    if most ~= nil and width ~= nil and view.ageProbe ~= nil and callable(UI.TextWidth)
        and call(list, "ColumnShown", "short") == true then
        view.ageProbe:SetUntrusted(view.learnStateWord(most, true))
        need = UI.TextWidth(view.ageProbe, 0)
        need = math.ceil(need + (callable(UI.FaceRoom) and UI.FaceRoom(need) or 0))
        view.ageProbe:Clear()
    end
    local function rebind()
        if before ~= provider.skillWhole then call(list, "Refresh") end
    end
    if need == nil then return rebind() end
    if need <= width then
        provider.skillWhole = true
        return rebind()
    end
    local names, held = view.mostNamesNeed(provider), tonumber(call(list, "ColumnWidth", "recipe"))
    if names == nil or held == nil or held - names < need - width then return rebind() end
    local shown = {}
    for _, column in ipairs(bare) do shown[column.key] = call(list, "ColumnShown", column.key) == true end
    local tight = call(list, "MoneyTight")
    provider.columns, provider.skillWhole = view.skillSet(provider, bare, need), true
    call(list, "SetProvider", provider)
    local stands = call(list, "MoneyTight") == tight and view.namesHeld(list, provider)
    for key, was in pairs(shown) do stands = stands and (call(list, "ColumnShown", key) == true) == was end
    if not stands then
        provider.columns, provider.skillWhole = bare, nil
        call(list, "SetProvider", provider)
    end
end

view.emptyTitle.filtered = function()
    return label("CRAFT_LEARN_EMPTY_FILTERED_TITLE", "Hidden by your filters")
end

-- The To learn view's filters, each one that only hides: `floor` (copper) the recipes whose
-- profit per craft is under it, and on WoW Forever `source` "trainer"
-- or "item" hides the recipes taught the other way, "merchant" all but those whose recipe item a
-- merchant is known to sell, `bound` the ones whose product binds when picked up or whose recipe item
-- does out of reach (`view.itemOutOfReach`). A view, never a setting; their controls stand whenever the
-- view does.
view.learnFilter = { source = nil, bound = false, floor = nil }

--- Set one of the To learn view's filters (`which` "source", "bound" or "floor") and repaint.
--- Answers false for a filter or a value it does not take.
function BBB:SetCraftLearnFilter(which, value)
    if which == "source" then
        if value ~= nil and value ~= "trainer" and value ~= "item" and value ~= "merchant" then return false end
        view.learnFilter.source = value
    elseif which == "bound" then
        view.learnFilter.bound = value == true
    elseif which == "floor" then
        local copper = view.wholeCopper(value)
        if value ~= nil and copper == nil then return false end
        view.learnFilter.floor = copper
    else
        return false
    end
    self:RefreshCraftingSection()
    return true
end

function view.taughtBy(self, row, source)
    if source ~= "merchant" then return row.learnTaught == source end
    return row.learnItem ~= nil and callable(self.SellerKnown) and self:SellerKnown(row.learnItem)
end

-- Nil while the client loads the item's data; the paint after it arrives asks again.
function view.learnBinds(self, row)
    local item = tonumber(row.outputItemId)
    if item == nil or not callable(self.CraftLearnBindsOnPickup) then return nil end
    local binds = self:CraftLearnBindsOnPickup(item)
    if binds == nil then resultItemName(self, item) end
    return binds
end

-- `rows` less what the view's filters hide. Of the profession chosen, else of all, `view.learnHidden` counts
-- what they hid, `view.learnMost` what they could, and `view.learnSold` says whether a merchant is known to
-- sell one of those. On the All view `view.learnCounts` holds each profession's known and total recipes before
-- any filter. The chooser offers what is there before one too.
function view.learnFiltered(self, rows, all)
    view.learnHidden, view.learnMost, view.learnCounts, view.learnSold = 0, 0, nil, false
    chooser.offer(self:CraftBomProfessions(rows))
    local chosen = chooser.narrowsTo()
    local function counted(row) return chosen == nil or row.profession == chosen end
    if all then
        local counts = {}
        for _, row in ipairs(rows) do
            local line = row.profession or ""
            local held = counts[line]
            if held == nil then
                held = { known = 0, total = 0 }
                counts[line] = held
            end
            held.total = held.total + 1
            if row.learnStanding == "known" then held.known = held.known + 1 end
        end
        view.learnCounts = counts
    end
    if view.learnFilters == nil then return rows end
    local source, bound, floor = nil, false, view.learnFilter.floor
    if view.learnBook(self) then
        rows = view.learnKept(self, rows)
        source, bound = view.learnFilter.source, view.learnFilter.bound == true
        for _, row in ipairs(rows) do
            view.learnSold = view.learnSold or (counted(row) and view.taughtBy(self, row, "merchant"))
        end
    end
    for _, row in ipairs(rows) do
        if counted(row) then view.learnMost = view.learnMost + 1 end
    end
    if source == nil and not bound and floor == nil then return rows end
    local out = {}
    for _, row in ipairs(rows) do
        if (source ~= nil and not view.taughtBy(self, row, source)) or view.underFloor(row, floor)
            or (bound and (view.learnBinds(self, row) == true or view.itemOutOfReach(self, row))) then
            if counted(row) then view.learnHidden = view.learnHidden + 1 end
        else
            out[#out + 1] = row
        end
    end
    return out
end

-- An empty To learn view's title and line: every row hidden by the view's filters, nothing
-- read to list from (a profession whose window was never opened leaves its own unlisted), or
-- nothing left to learn, which claims nothing of a profession whose recipes nobody told of.
function view.learnEmpty(self, read, unread)
    local ok, version = false, nil
    if callable(self.GetGameVersion) then ok, version = pcall(self.GetGameVersion, self) end
    local forever = ok and version == "forever"
    if (view.learnHidden or 0) > 0 then return view.emptyTitle.filtered, nil end
    if (view.learnStruck or 0) > 0 then return view.emptyTitle.knownFiltered, nil end
    local none = (tonumber(read) or 0) == 0
    local learnFirst = none and view.learnsFirst(self) or nil
    if learnFirst ~= nil then return view.emptyTitle.unread, learnFirst end
    if none or view.learnMore.unread ~= nil then
        if forever and none then
            -- One is enough where the game's word then proves right (CraftLearn.lua's witness).
            return view.emptyTitle.unread, label("CRAFT_LEARN_EMPTY_FIRST",
                "Open one of your professions once to list what you can learn.")
        elseif forever then
            return view.emptyTitle.unread, label("CRAFT_LEARN_EMPTY_UNREAD",
                "Open each profession once to list what you can learn.")
        end
        return view.emptyTitle.unread, label("CRAFT_LEARN_EMPTY_RETAIL",
            "Open a profession window to list its recipes.")
    end
    if forever and (tonumber(unread) or 0) == 0 then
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

-- How a To learn row is learned, for its hover: where, and, where its Learn cost cell is not on screen,
-- what that says; on the All view also why it cannot be had and where it turns yellow and grey.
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
    local shown = call(view.bomList, "ColumnShown", "learn") == true
    local missing = row.figures and row.learnFigure == nil and not shown
    if learn.kind == "trainer" then
        local skill = tonumber(learn.skill) or 0
        out[1] = learn.seen and BBB.FormatLabel("CRAFT_LEARN_FROM_TRAINER", "Trainer at %d", skill)
            or BBB.FormatLabel("CRAFT_LEARN_FROM_TRAINER_ABOUT", "Trainer, about %d", skill)
        out[#out + 1] = view.heldWhere(row)
        if missing then out[#out + 1] = label("CRAFT_LEARN_NO_FEE", "Fee not seen yet") end
    elseif learn.kind == "item" and tonumber(learn.item) ~= nil then
        out[1] = BBB.FormatLabel("CRAFT_LEARN_FROM_ITEM", "Taught by %s",
            self:CraftReagentName({ itemId = tonumber(learn.item) }))
        local held = callable(self.CraftLearnHeldText) and self:CraftLearnHeldText(row) or nil
        local where = view.heldWhere(row)
        -- The merchant's line says his Favor, but not that he refused this character.
        if where ~= nil and view.where.favor ~= nil and select(2, self:LevelingFavorFact(learn.item)) ~= false then
            held = nil
        end
        if held ~= nil then
            -- What a merchant asks in Merchant's Favor says more than the cell.
            if not (shown and learn.held) then out[2] = held end
        elseif missing and where == nil then
            out[2] = row.learnWord or label("CRAFT_LEARN_NO_PRICE", "No price for it")
        end
        out[#out + 1] = where
    end
    return out
end

-- Read from the quote that values the product. `named` draws it bare, because the line already
-- carries the tooltip's label.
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

function view.soldLabel()
    return UI.OpenOnCapital(label("TOOLTIP_SOLD_PER_DAY", "est. sold per day"))
end

-- Whether an item's own tooltip, which a row's hover opens on, says its prices with their ages.
function view.tooltipPrices()
    return callable(BBB.PreferenceUsable) and BBB:PreferenceUsable("tooltip") and BBB:Preference("tooltip") == true
end

function view.soldHover(provider, id, write)
    if call(view.bomList, "ColumnShown", "sold") == true then return end
    -- The hover opens on the product's own tooltip, which already shows the estimate while its
    -- prices are on.
    local row = provider.rows[id]
    if type(row) == "table" and row.outputItemId ~= nil and view.tooltipPrices() then return end
    local cell = provider.cache:Get(id, "sold")
    if type(cell) ~= "string" or cell == "" or type(row) ~= "table" then return end
    local text = view.soldCell(BBB, row, true)
    if text ~= nil then return write:Pair(view.soldLabel(), text) end
    local listed, none, few = nil, nil, nil
    if view.listedText ~= nil then listed, none, few = view.listedText(row) end
    -- None and one or two are `view.saleHover`'s to say.
    if listed ~= nil and not none and not few then write:Text(UI.OpenOnCapital(listed)) end
end

-- ── The Recipes tab's own choices (Retail and WoW Forever) ──────────────────
--
-- The sort and the profit floor are saved in the profile (`craftRecipes`, nil once neither is set).
-- Hidden recipes are saved per character in the order hidden. Past the cap the oldest one that this
-- character no longer knows makes room, else the new one is refused. An entry this build cannot read
-- is kept.
BBB.CRAFT_HIDDEN_MAX = 200
view.HIDDEN_CEILING = 200
-- Only the Known view's order is saved.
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

--- The order the player last chose, else the most profit first.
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

-- Writes one choice (nil clears it) and keeps the others.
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

-- Whether a priced row makes less per craft than `floor` (copper, nil for none).
function view.underFloor(row, floor)
    return floor ~= nil and row.figures and type(row.profit) == "number" and row.profit < floor or false
end

--- The profit floor the Known list leaves rows under off, in copper, or nil.
function BBB:CraftBomFloor()
    if BBB.FIRST_OPEN ~= true then return nil end
    local raw = view.recipeChoices(self)
    return raw and view.wholeCopper(raw.floor) or nil
end

--- Nil clears it. Returns false for an amount that is not valid, and off Retail and WoW Forever.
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

-- `list` is every entry in order, `set` the keys this build can read. `writable` is false where
-- writing the list back would lose something. Nil where it cannot be read at all.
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

function BBB:CraftBomHidden()
    local out = {}
    local read = BBB.FIRST_OPEN == true and view.hiddenRead() or nil
    for _, key in ipairs(read and read.list or {}) do
        if read.set[key] then out[#out + 1] = key end
    end
    return out
end

-- Where in `read` the oldest recipe stands that this character knows no more: a profession dropped since left
-- it there, and no press reaches it. Nil where there is none, and on To learn's list, whose Show all takes all.
function view.hiddenGone(read, field)
    if field == "craftLearnHidden" then return nil end
    local known = {}
    for _, entry in ipairs(BBB:CraftKnownRecipes()) do known[entry.key] = true end
    if next(known) == nil then return nil end
    for index, key in ipairs(read.list) do
        if read.set[key] and not known[key] then return index end
    end
    return nil
end

-- Returns the locale key and its sentence, or nil where one more can be hidden.
function view.hideRefusal(read, field)
    if read == nil or not read.writable then
        return "CRAFT_BOM_HIDE_UNREADABLE", label("CRAFT_BOM_HIDE_UNREADABLE",
            "Your hidden recipes could not be read.")
    end
    if #read.list >= view.hiddenCap() and view.hiddenGone(read, field) == nil then
        return "CRAFT_BOM_HIDE_FULL", label("CRAFT_BOM_HIDE_FULL", "Your hidden list is full.")
    end
    return nil
end

--- `field` names the list to hide it on (Known's by default). Returns true, or false and why.
function BBB:HideCraftBomRecipe(key, field)
    if BBB.FIRST_OPEN ~= true or not view.recipeKey(key) then return false end
    local read = view.hiddenRead(field)
    local refused, why = view.hideRefusal(read, field)
    if refused == "CRAFT_BOM_HIDE_UNREADABLE" then return false, why end
    if not read.set[key] then
        if refused ~= nil then return false, why end
        if #read.list >= view.hiddenCap() then table.remove(read.list, view.hiddenGone(read, field)) end
        read.list[#read.list + 1] = key
        if not view.writeHidden(read.list, field) then return false end
    end
    if bomSelection.key == key then view.setBomSelected(self, nil) end
    self:RefreshCraftingSection()
    return true
end

--- Puts the hidden recipes of the set `keys` back, or every one where none is given. Entries this build
--- cannot read stay in the list.
function BBB:ShowCraftBomHidden(field, keys)
    if BBB.FIRST_OPEN ~= true then return false end
    local read = view.hiddenRead(field)
    if read == nil or not read.writable then return false end
    local kept = {}
    for _, key in ipairs(read.list) do
        if not read.set[key] or (keys ~= nil and not keys[key]) then kept[#kept + 1] = key end
    end
    if #kept ~= #read.list and not view.writeHidden(kept, field) then return false end
    self:RefreshCraftingSection()
    return true
end

function view.hideKey(self, key)
    local done, why = self:HideCraftBomRecipe(key, view.hiddenField(self))
    if not done and why ~= nil then
        view.recipesSaid = why
        self:RefreshCraftingSection()
    end
    return done
end

function view.hideSelected(self) return view.hideKey(self, bomSelection.key) end

-- One cross per pooled row. While hiding would be refused it is greyed and says why.
function view.bindHideCross(row, data, on, whyKey, why)
    local cell = row.cells and row.cells.hide or nil
    -- A pooled cell can still hold another column's figure.
    if cell ~= nil then call(cell, "SetUntrusted", nil) end
    local shown = on == true and cell ~= nil and type(data) == "table" and not data.learnRow
    local press = row.bomHide
    if press == nil and shown and not row.bomHideTried then
        row.bomHideTried = true
        press = callable(UI.IconButton) and UI.IconButton(row, { glyph = "close", size = 20,
            glyphSize = 10, tooltipFn = function() return label("CRAFT_BOM_HIDE", "Hide") end,
            onClick = function() view.hideRow(BBB, row) end }) or nil
        -- The cross takes only the hover: the row keeps the click and passes it to the press under
        -- the pointer.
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
-- now (`view.canMake`); `view.recipeUnder`, `view.recipeHidden`, `view.hiddenKeys` and
-- `view.hiddenNames` say what the first two held back, `view.makeableCount` how many can be made. Hides
-- only: no row's figure moves.
-- The To learn view and every other client keep their rows.
function view.recipeFilters(self, rows)
    view.recipeUnder, view.recipeHidden, view.hiddenKeys, view.hiddenNames = 0, 0, {}, nil
    if BBB.FIRST_OPEN ~= true or view.learnShown(self) then return rows end
    local read = view.hiddenRead()
    local set = read and read.set or {}
    local floor = self:CraftBomFloor()
    local out, names, only, sold = {}, {}, view.onlyMakeable(), {}
    view.makeableCount = 0
    for _, row in ipairs(rows) do
        local makeable = view.canMake(self, row, sold)
        if row.key == view.asked then
            if makeable then view.makeableCount = view.makeableCount + 1 end
            out[#out + 1] = row
        elseif set[row.key] then
            view.recipeHidden, view.hiddenKeys[row.key] = view.recipeHidden + 1, true
            names[#names + 1] = self:CraftBomRecipeName(row)
        elseif view.underFloor(row, floor) then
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

-- Extra words for the search: the names of the product, the recipe item and each material, where
-- the client has loaded them.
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

-- "Ready in" the time left, or "Ready" once a cooldown that was seen running is over; nil where
-- none was read. The open window is asked first, so that a cooldown started since it was walked
-- counts. The second answer is the seconds left.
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
    -- One was seen running, here or in what is kept for the app, and is over.
    if at == nil and ((type(seen) == "number" and seen <= now)
        or (stored ~= nil and (seen == false or stored <= now))) then
        at = now
    end
    if at == nil then return nil end
    if at <= now then return label("CRAFT_COOLDOWN_READY", "Ready") end
    local span = BBB.AgeSpanText(math.max(60, at - now), { units = 2 })
    if span == nil then return nil end
    return BBB.FormatLabel("CRAFT_COOLDOWN_IN", "Ready in %s", span), at - now
end

-- Nothing announces that time passes: a paint of `rows` that drew how long a cooldown still takes, and
-- `picked` over them, is followed by one for the moment that this reads differently. A row says it in one
-- unit and the detail in two; the last two minutes read "1 m" until the end.
function view.followCooling(self, rows, picked)
    local soonest = nil
    local function by(left, two)
        if left == nil then return end
        local unit = left >= 86400 and (two and 3600 or 86400) or left >= 3600 and not two and 3600 or 60
        local wait = left >= 120 and left % unit + 1 or left
        if soonest == nil or wait < soonest then soonest = wait end
    end
    for _, row in ipairs(rows or {}) do by(row.cooling) end
    if picked ~= nil then by(select(2, view.cooldownText(self, picked)), true) end
    local now, due = callable(self.ServerNow) and tonumber(self:ServerNow()) or nil, view.coolingDue
    if soonest == nil or now == nil then
        view.coolingDue = nil
        return
    end
    if due ~= nil and due.at > now and due.at <= now + soonest then return end
    local mine = { at = now + soonest }
    -- The server's clock counts whole seconds, hence half a one more.
    view.coolingDue = BBB.ClientAfter(soonest + 0.5, function()
        if view.coolingDue ~= mine then return end
        view.coolingDue = nil
        BBB:RefreshCraftingSection()
    end) and mine or nil
end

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

-- Where the tab cannot hold every material line, the Cooldown line gives way first, because the row
-- and the press say the same.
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
            -- The tab was measured with this line standing, so its room is one more line for the
            -- materials.
            if room then fewer = fewer - 1 end
        end
    end
    view.standLines(panel, panel.lines, panel.lineRows, cap, fewer)
end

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

-- The heading's name and hover end where the Hide starts.
function view.paintHidePress(panel, row)
    local press = type(panel) == "table" and panel.hide or nil
    if press == nil then return end
    local shown = row ~= nil and view.hideable(row)
    setShown(press, shown)
    local edge = shown and press or nil
    if callable(UI.CraftQualityButton) then
        edge = UI.CraftQualityButton(panel, row, edge) or edge
    end
    PANE.headPress(panel, edge)
end

-- ── The Recipes tab's provider ──────────────────────────────────────────────
local BOM_MONEY = { profit = true, cost = true, learn = true }

local function makeBomProvider()
    -- The cache also holds the words the search reads past the two named columns
    -- (`view.findText`), and what an Age cell says of a product nobody lists, each under a key no
    -- column draws.
    local keys = { { key = "find" }, { key = "unlisted" } }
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
                elseif key == "learn" and self.rows[id].learnCell ~= nil then
                    cell:SetUntrusted(self.rows[id].learnCell)
                elseif key == "short" and self.skillWhole and self.rows[id].learnShort ~= nil then
                    cell:SetUntrusted(view.learnStateWord(self.rows[id], true))
                elseif BOM_MONEY[key] then
                    bindMoney(cell, money and money[key])
                elseif BOM_COLUMNS[c].cell == "item" then
                    view.bindItem(cell, self.rows[id].outputItemId, cache:Get(id, key))
                elseif key == "age" then
                    local none = self.saysUnlisted and cache:Get(id, "unlisted") or nil
                    local ink = none ~= nil and "text.low" or BOM_COLUMNS[c].color
                    if cell._inkToken ~= ink then cell:SetInk(ink) end
                    cell:SetUntrusted(none or cache:Get(id, key))
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
        view.bindHideCross(row, self.rows[id], self.hideOn, self.hideWhyKey, self.hideWhy)
    end

    -- Says everything the recipe is short of, where the Status column is away or named only the
    -- first.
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
            local stands = view.standingHover(self, row, call(list, "ColumnShown", "short") == true)
            if stands ~= nil then write:Text(stands) end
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
        -- The age its cell gave up, unless the item's tooltip over the row says it.
        if self.saysUnlisted and self.cache:Get(id, "unlisted") ~= nil and not view.tooltipPrices() then
            write:Text(UI.OpenOnCapital(self.cache:Get(id, "age")))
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
        local row = provider.rows[i]
        -- Negated, so that the column's first press, most first, lists what can be had soonest.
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

    -- Typing a profession narrows the list too. Retail and WoW Forever also search what the recipe
    -- makes and uses.
    local searchColumns = BBB.FIRST_OPEN == true and { "recipe", "profession", "find" }
        or { "recipe", "profession" }

    -- A changed search repaints the section, because the overview band reads the rows the list
    -- shows. A repaint issues the same text again, which must not start another.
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
        self.hideWhyKey, self.hideWhy, self.unlisted = nil, nil, nil
        if self.hideOn then self.hideWhyKey, self.hideWhy = view.hideRefusal(view.hiddenRead()) end
        local soldTexts, paybackTexts, skill = {}, {}, nil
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
                -- `false` draws the muted mark: this paint prices things, but not this row.
                self.money[i] = { profit = row.profit or false, cost = row.cost or false }
                if row.learnRow then
                    -- A figure, the word in its place (`learnCell`), or the muted mark for a recipe item
                    -- nothing prices; nothing for a recipe known or taught by nothing.
                    self.money[i].learn = row.learnCost or false
                    if row.learn == nil then self.money[i].learn = nil end
                    row.learnCell = row.learnWord ~= nil and UI.OpenOnCapital(row.learnWord) or nil
                    flags.costed = flags.costed or row.learnFigure ~= nil
                    local payback = owner:CraftLearnPaybackText(row)
                    memoCell(cache, i, "payback", payback)
                    if payback ~= nil then paybackTexts[payback] = true end
                    local age, said = view.learnAge(owner, row)
                    memoCell(cache, i, "age", age)
                    row.ageSaid = said
                else
                    local age, said = owner:CraftRowAgeText(row)
                    memoCell(cache, i, "age", age)
                    row.ageSaid = said
                    if age ~= nil and view.unlisted ~= nil and view.unlisted(row) then
                        memoCell(cache, i, "unlisted", label("CRAFT_NONE_LISTED", "none listed"))
                        self.unlisted = true
                    end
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
                    soldTexts[sold] = true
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
            if row.learnShort ~= nil then
                skill = skill or { learnStanding = "skill", learnSkill = 0, learnShort = 0 }
                skill.learnSkill = math.max(skill.learnSkill, tonumber(row.learnSkill) or 0)
                skill.learnShort = math.max(skill.learnShort, row.learnShort)
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        view.soldTexts, view.paybackTexts = soldTexts, paybackTexts
        self.soldSets, self.marginSets, self.besides, self.fullKeys = nil, nil, nil, nil
        local several = #owner:CraftBomProfessions(self.rows) > 1
        self.several, self.flags = several, flags
        self.declared = view.bomColumnsFor(several, false, flags.sold, flags.learn, flags.costed, nil,
            flags.margin)
        self.crossedSet = self.hideOn and view.bomColumnsFor(several, false, flags.sold, flags.learn,
            flags.costed, true, flags.margin) or nil
        -- `view.layRank` lays its sets from this, so it is set first.
        self.fill = { figures = figures, count = #self.rows, skill = skill }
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

-- ── The Recipes tab's detail pane ─────────────────────────────────────────────
--
-- Every region is cleared on deselection, not only hidden: hidden regions are read too.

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
    valueMany = function(qty)
        return BBB.FormatLabel("CRAFT_OVERLAY_VALUE_MANY", "Sells for · %d made", qty)
    end,
    each = function() return label("CRAFT_FIGURE_EACH", "Each") end,
    cost_missing = function(name)
        return BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name)
    end,
}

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

    -- Handles on the panel too, because the test that guards money on screen follows only keys with
    -- no leading underscore.
    panel.figures = {}
    -- One more than the money lines, for the estimate where its column is away, one for where a
    -- trainer or a merchant stands on a client that can say it (`view.paintWhere`), one for a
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

    -- Pinned across from the start, so its first sentence is measured at its full width.
    panel.said = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid",
        point = { { "TOPLEFT", host, "TOPLEFT", PANE.PADDING, 0 },
            { "TOPRIGHT", host, "TOPRIGHT", -PANE.PADDING, 0 } } })
    stack:Add(panel.said, { measure = true })

    -- A line with nothing to say, or past what the tab's height allows, is hidden before the stack
    -- measures.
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

--- The adapter writes its own refusals here. This writes what it has no word for, such as nothing
--- being selected.
local function setLocalCraftReason(bar, text)
    local host = bar and bar.adapterHost or nil
    local region = type(host) == "table" and host.craftLocalReason or nil
    if region == nil or not callable(region.SetUntrusted) then return false end
    region:SetUntrusted(text)
    return true
end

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
    view.qualityShown = nil
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return end
    clearBomRegions(panel)
    view.finishRecipeQuantity(true)
    view.bomDraft = nil
    if view.bomStepper and view.bomStepper.box then view.bomStepper.box:SetContents("") end
    -- A press left armed over a cleared pane could craft a row the player cannot see. One in flight
    -- is left alone.
    if disarmLane(BBB, "recipes") then
        setLocalCraftReason(view.bomBar, view.noRecipeText())
    end
end

-- `forms`: shorter words for `source`, for a line too narrow for it (`view.sourceForms`). A nil
-- `copper` clears the line.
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

-- A figure's source words, led by its basis (min buyout or market value) where that is not the one
-- asked for. `always` leads with it in any case. Retail and WoW Forever only.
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

-- The shorter words a source steps down to on a narrow line (`PANE.fitSource`): its lead over the
-- short age, then the short age alone. `lead` is "oldest" (a sum's oldest price), "each" (one
-- unit's), "value" (what the product sells for) or nil (the figure's own).
function view.sourceForms(self, whole, figure, lead)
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

--- On Retail and WoW Forever a delivered price's source is its bare age (`view.figureWords`,
--- CraftRows.lua).
function view.figureText(self, figure)
    if view.figureWords ~= nil then return view.figureWords(self, figure) end
    return self:CraftFigureText(figure, true)
end

function view.oldestText(self, sums)
    return (self:CraftOldestText(sums, true, nil, view.figureWords))
end

function view.sectionEachText(self, figure)
    local text = view.basisLed(figure, view.figureText(self, figure))
    if text == nil then return label("CRAFT_FIGURE_EACH_BARE", "each") end
    return BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s", text)
end

function view.eachText(self, figure)
    local text = self:CraftFigureText(figure, true)
    if text == nil then return label("CRAFT_FIGURE_EACH_BARE", "each") end
    return BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s", text)
end

--- The part's switch already says "made" or "bought", so beside it a made part's words speak of the
--- oldest price behind it.
function view.saidFigure(row, part, figure)
    if view.flips(row, part) and figure.basis == "made" then return figure.from end
    return figure
end

function view.flips(row, part)
    return BBB.FIRST_OPEN == true and type(part) == "table" and part.flip == true
        and type(row) == "table" and tostring(row.key):match("^[si]:%d+$") ~= nil
end

-- A press over a line's figure or words must reach the window's least hit height, which is more
-- than the line's own. It hangs in an undrawn band over the line (`view.hitSlot`), so the line and
-- its words stay where they are. Lines stand 20 apart, so two bands meet and never overlap.
function view.hitFloor()
    return tonumber(UI.WINDOW_HIT_TARGET) or 20
end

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
    -- The band is shown again with its host even while its line is hidden, so it checks for itself.
    call(slot, "HookScript", "OnShow", follow)
    follow()
    row.hitSlot = slot
    return slot
end

function view.overWords(press, words)
    call(press, "ClearAllPoints")
    call(press, "SetPoint", "LEFT", words, "LEFT", 0, 0)
    call(press, "SetPoint", "RIGHT", words, "RIGHT", 0, 0)
    call(press, "SetHeight", view.hitFloor())
end

-- Switches a material between made and bought. A part that can only be made gets a greyed press
-- without a word of its own, whose hover says so.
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

-- A nil `part` hides the switch.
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

function view.flipWidth(row)
    local flip = row.flip
    if flip == nil or not flip._switch or not callable(UI.TextWidth) then return 0 end
    local words = UI.TextWidth(flip.caption, 0) or 0
    return math.ceil(words + (callable(UI.FaceRoom) and UI.FaceRoom(words) or 0)) + view.FLIP_ARROW
        + view.space("md", 8)
end

-- Answers the width the switch takes.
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

-- The choice lasts for the session and is never saved.
function view.flipPart(button)
    local held = button and button._flip
    local part = type(held) == "table" and held.part or nil
    if type(part) ~= "table" or part.flip ~= true or not callable(BBB.CraftSetMakeChoice) then
        return
    end
    if BBB:CraftSetMakeChoice(held.key, held.itemId, part.way == "made" and "buy" or "make") then
        BBB:RefreshCraftingSection()
        if callable(BBB.CraftOverlayRepaint) then BBB:CraftOverlayRepaint() end
        if callable(UI.RefreshTooltip) then UI.RefreshTooltip(button) end
    end
end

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

-- ── Prices the player types (Retail and WoW Forever) ──────────────────────────
--
-- A click on a material's or the product's figure opens one shared money box over it. Enter keeps
-- the amount, an empty box clears the price, leaving the box keeps nothing. A typed price counts
-- for that recipe on this character only (`craftTyped`). `view.typeEdit` is the price being typed:
-- `{ key, which, start, had }`.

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

function view.buildTypePress(row)
    if row.value == nil then return nil end
    local press = UI.Button(view.hitSlot(row), { kind = "ghost", border = false, size = "sm",
        onClick = function(button) view.typeOpen(BBB, button) end })
    if press == nil then return nil end
    view.overWords(press, row.value)
    -- Above the line's item hover, because an unpriced material's name stretches under this press.
    call(press, "SetFrameLevel", (tonumber(call(row.line, "GetFrameLevel")) or 1) + 2)
    press._hintFn = function()
        return label("CRAFT_TYPED_HINT", "Click to type your own price for one.")
    end
    setShown(press, false)
    return press
end

-- Runs at the start of every paint. The box stays only while the player types into the selected
-- recipe's line.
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
    if not row.allocation and not row.math.noOutput and row.outputItemId ~= nil and row.math.never ~= true then
        -- A line counting another way to sell shows no auction figure to start from.
        offer(panel.figures._valueLine, "product",
            BBB.CraftSaleWord(row.math) == nil and row.math.valueFigure or nil)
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

-- An empty box clears the price. An amount the box cannot read, or one that changes nothing, writes
-- nothing.
function view.typeCommit(self)
    local edit, box = view.typeEdit, view.typeBox
    view.typeEdit = nil
    if box ~= nil then setShown(box, false) end
    if type(edit) ~= "table" or box == nil then return end
    local copper = box:GetCopper()
    if box:IsValid() == true and (edit.had or (copper ~= nil and copper ~= edit.start)) then
        local ok, _, sentence = self:CraftSetTyped(edit.key, edit.which, copper)
        if not ok and copper == 0 then sentence = label("CRAFT_TYPED_REFUSE_LOW", "Type at least 1 copper.") end
        view.recipesSaid = not ok and sentence or nil
    end
    self:RefreshCraftingSection()
end

function view.typeCancel()
    if view.typeEdit == nil then return end
    view.typeEdit = nil
    if view.typeBox ~= nil then setShown(view.typeBox, false) end
end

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

-- ── Where the product sells (Retail and WoW Forever) ──────────────────────────
--
-- The profit line's hover: one craft's profit for each way to sell the product, the counted one
-- marked, and on WoW Forever the profit per hour of crafting. Every figure is the row's own.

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
    if sums.dustProfit ~= nil and self:CraftBreaksDown(tonumber(row.outputItemId)) then
        said[#said + 1] = mark(BBB.FormatLabel("CRAFT_OUTLET_DISENCHANT", "Disenchanted: %s",
            view.signedMoney(self, sums.dustProfit)), "disenchant")
    end
    if sums.faceProfit ~= nil then
        said[#said + 1] = BBB.FormatLabel("CRAFT_OUTLET_FACE", "Face to face, no cut: %s",
            view.signedMoney(self, sums.faceProfit))
    end
    local hour = view.perHourText(self, row)
    if hour ~= nil then said[#said + 1] = hour end
    if #said == 0 then return nil end
    -- This hover covers the profit line's own, so it says the oldest price too.
    local oldest = view.oldestText(self, sums)
    if oldest ~= nil then said[#said + 1] = oldest end
    return table.concat(said, "\n")
end

-- WoW Forever only: per hour at the shipped book's cast time, rounded as the farm figures are. nil
-- on a loss, for a recipe the book does not hold and for one that cools down, which nobody makes for an
-- hour.
function view.perHourText(self, row)
    local sums = type(row) == "table" and type(row.math) == "table" and row.math or nil
    local profit = sums and tonumber(sums.profit) or nil
    if profit == nil or profit <= 0 or not callable(BBB.FarmRound) or not callable(self.CraftSeconds)
        or not callable(self.CraftLearnBookOffered) or self:CraftLearnBookOffered() ~= true then
        return nil
    end
    local key = row.recipeKey or row.key
    local cast, recipe = self:CraftSeconds(key, sums), self:CraftBookRecipe(key)
    if cast == nil or (recipe ~= nil and recipe.cooldown ~= nil) then return nil end
    local shown = BBB.FarmRound(profit * 3600 / cast)
    local coins = shown ~= nil and callable(self.FormatMoneyIcons) and self:FormatMoneyIcons(shown)
        or nil
    if type(coins) ~= "string" then return nil end
    coins = coins:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    coins = coins:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "")
    return BBB.FormatLabel("CRAFT_OUTLET_PER_HOUR", "About %s an hour of crafting", coins)
end

function view.heldNote()
    local n = view.recipesHeld
    if type(n) ~= "number" or n < 1 then return nil end
    return BBB.FormatLabel("CRAFT_BOM_CARRIED", "%d in bags", n)
end

--- This file's pane parts, for a section in another file that draws the same pane (WoW Forever's
--- Leveling). `container` holds the hidden probe `badgeWidth` measures on when this section was
--- never built.
function BBB:CraftPaneKit(container, sectionId, repaint)
    if view.badgeProbe == nil and type(container) == "table" then
        view.badgeProbe = UI.Label(container, { font = "body", hideOnRefusal = false })
        call(view.badgeProbe, "Hide")
    end
    return {
        container = container, sectionId = sectionId,
        PANE = PANE, figureLine = figureLine, paintFigureLine = paintFigureLine, pinAcross = pinAcross,
        bindMoney = bindMoney, memoCell = memoCell, bindItem = view.bindItem,
        safeName = view.safeName, listColumns = view.listColumns,
        badgeWidth = view.badgeWidth, eachText = view.eachText,
        followBar = view.followBar, holdPaneForm = view.holdPaneForm,
        paneForm = view.paneForm, openShoppingOn = openShoppingOn, repaint = repaint,
    }
end

--- The words for the oldest figure behind a sum. `still` and `bare` are as in
--- `BBB:CraftFigureText`; `words(self, figure)` replaces it. Also answers the words without their
--- lead, and the figure's stamp.
function BBB:CraftOldestText(sums, still, bare, words)
    local figure, text = oldestFigure(sums), nil
    if figure ~= nil and words ~= nil then
        text = words(self, figure)
    elseif figure ~= nil then
        text = self:CraftFigureText(figure, still, bare)
    end
    if text == nil then return nil end
    -- A merchant's list price has no date, so a sum of those alone never says "oldest".
    if BBB.CraftFigureShipped(figure) then return text, text end
    return BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", text), text,
        self:CraftFigureStamp(figure)
end

-- Answers how many lines it wrote. A cost with an unpriced material names that material and never
-- counts it as zero. `crafts`: how many the pane counts its materials for.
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
    -- The name and what has no price, written by hand because `put` refuses a nil figure.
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
    -- The Recipes pane lays its presses and its hover over these two lines.
    rows._valueLine, rows._profitLine = nil, nil
    local before = slot
    local way = BBB.CraftSaleWord(sums)
    if sums.sale == "vendor" then
        -- What a vendor pays has no date and no cut.
        put(valueName, sums.vendor, way, nil)
    elseif way ~= nil then
        -- What its materials bring, the cut taken.
        local aged, short = view.figureText(self, sums.dustFigure), shortAgeText(self, sums.dustFigure)
        local words = aged ~= nil and way .. BBB.JoinSeparator() .. aged or way
        put(valueName, sums.dust, words, nil,
            { words, short ~= nil and way .. BBB.JoinSeparator() .. short or way, way })
    elseif sums.value ~= nil then
        local words = view.basisLed(sums.valueFigure, view.figureText(self, sums.valueFigure), true)
        local listed, none, few = nil, nil, nil
        if view.listedText ~= nil then listed, none, few = view.listedText(row) end
        if none or few then words = words ~= nil and words .. BBB.JoinSeparator() .. listed or listed end
        put(valueName, sums.value, words, nil, view.sourceForms(self, words, sums.valueFigure, "value"))
        put(self:CraftCutRateLabel(sums.cutBps), sums.cut, nil)
    elseif not sums.noOutput and tonumber(row.outputItemId) ~= nil then
        putMissing(valueName, tonumber(row.outputItemId))
    end
    if slot > before then rows._valueLine = rows[before + 1] end
    before = slot
    if sums.profit ~= nil then
        local negative = sums.profit < 0
        local each = negative and -sums.profit or sums.profit
        local oldest = view.oldestText(self, sums)
        local forms = view.sourceForms(self, oldest, oldestFigure(sums), "oldest")
        put(negative and FIGURE_TEXT.lossOne() or FIGURE_TEXT.profitOne(), each, oldest,
            negative and "danger" or "ok", forms)
        if slot > before then rows._profitLine = rows[before + 1] end
        -- Stations and tools still to get are taken off once. No total while one of them has no
        -- price.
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
-- or the recipe item, its figure and that figure's source and age, or why none stands. Right under it
-- who teaches or sells it, so both prices stand together, then the recipe item's own presses.
function view.paintLearnLine(self, panel, row, slot)
    slot = tonumber(slot) or 0
    local rows = panel.figures
    local learn = type(row.learn) == "table" and row.learn or nil
    local line = rows[slot + 1]
    if learn == nil or line == nil then return view.paintWhere(self, panel, row, slot) end
    if not row.figures then
        return view.paintLearnShop(self, rows, row, view.paintWhere(self, panel, row, slot))
    end
    local item = learn.kind == "item" and tonumber(learn.item) or nil
    local name = item and self:CraftReagentName({ itemId = item })
        or label("CRAFT_LEARN_TRAINER_FEE", "Trainer fee")
    local figure = row.learnFigure
    if type(figure) == "table" then
        local copper, dated = figure.copper, figure
        if figure.basis == "favor" then name, copper, dated = self:CraftLearnFavorLine(figure) end
        local words = view.basisLed(dated, view.figureText(self, dated))
        paintFigureLine(line, name, copper or 0, words, nil, view.sourceForms(self, words, dated))
        -- Favor that costs no gold is the whole price.
        if copper == nil and line.value then line.value:SetUntrusted(nil) end
    else
        if line.name then line.name:SetUntrusted(name) end
        if line.value then
            line.value:SetCopper(nil)
            PANE.tone(line.value, nil)
        end
        if line.source then
            line.source:SetUntrusted(item and (row.learnWord or label("TOOLTIP_VARIANT_UNPRICED", "no price"))
                or label("CRAFT_LEARN_UNSEEN", "not seen yet"))
        end
        setShown(line.line, true)
    end
    PANE.hoverItem(line.sourceHover, item)
    return view.paintLearnShop(self, rows, row, view.paintWhere(self, panel, row, slot + 1))
end

-- ── A To learn row's recipe item at the auction house ──────────────────────
-- A row taught by a recipe item the house can list, neither carried nor known, offers one
-- press on a figure row under its cost line: the item onto the crafting menu's own list and, at
-- an open house, the Shopping section opened on it and that section's own search of it.
-- It buys nothing. `view.learnShop` holds the frame, the row it stands for (`key`), the
-- figure row it is laid over and the sentence its last press left.
view.learnShop = {}

-- How much more Merchant's Favor the recipe costs than this character holds; nil where it costs
-- none or the client has no Favor tab.
function view.learnFavorMissing(self, row)
    local figure = type(row) == "table" and row.learnRow and row.learnFigure or nil
    if type(figure) ~= "table" or figure.basis ~= "favor" or not callable(self.FavorGet) then return nil end
    local missing = figure.favor - (self:FavorHeld() or 0)
    return missing > 0 and missing or nil
end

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

function view.buildLearnShop(host)
    local frame = UI.Frame(host, { height = PANE.MONEY_HEIGHT + 2 })
    if frame == nil then return nil end
    frame.press = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "CRAFT_LEARN_SHOP", fallback = "Shop recipe",
        point = { "RIGHT", frame, "RIGHT", 0, 0 }, onClick = function() view.learnShopPress(BBB) end })
    -- WoW Forever only: puts the item on Watch's own list, which is searched only once the player
    -- presses Start.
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

-- Answers the next free figure row.
function view.paintLearnShop(self, rows, row, slot)
    local held = view.learnShop
    local item, favor = view.learnShopItem(self, row), view.learnFavorMissing(self, row)
    local line = rows[slot + 1]
    if (item == nil and favor == nil) or line == nil then return slot end
    if held.key ~= row.key then held.key, held.said = row.key, nil end
    if held.frame == nil then
        held.frame = view.buildLearnShop(call(line.line, "GetParent") or line.line)
        if held.frame == nil then return slot end
        -- A handle on the detail, so that a test's walk over the frames reaches it.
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

-- Runs at the start of every paint. The sentence goes only when the selection changes.
function view.hideLearnShop()
    local held = view.learnShop
    if held.key ~= nil and held.key ~= bomSelection.key then held.key, held.said = nil, nil end
    held.shown = false
    if held.frame ~= nil then setShown(held.frame, false) end
end

function view.learnShopRows()
    return view.learnShop.shown == true and 1 or 0
end

-- nil where the reading fails.
function view.houseShut(self)
    if not callable(self.AHReady) then return nil end
    local ok, _, why = pcall(self.AHReady, self, "buy", true)
    if not ok then return nil end
    return why == "ah_closed"
end

--- Puts the recipe item on the crafting menu's shopping list, once, and opens Shopping on it unless
--- the auction house is shut. It buys nothing. Where the recipe costs Merchant's Favor that this
--- character lacks, it opens the Favor tab instead. Answers whether the item is on the list.
function view.learnShopPress(self)
    local held = view.learnShop
    local provider = view.bomProvider
    local row = held.key ~= nil and provider ~= nil and provider:RowFor(held.key) or nil
    local favor = view.learnFavorMissing(self, row)
    if favor ~= nil then return self:FavorGet(favor) end
    local item = view.learnShopItem(self, row)
    if item == nil or not callable(self.CraftShopShortfall) then return false end
    -- Read again at the press: a recipe item the character has since is not shopped for.
    local carried = callable(self.CraftCarried) and self:CraftCarried() or nil
    local byId = type(carried) == "table" and carried.byId or nil
    local place = type(byId) == "table" and (tonumber(byId[item]) or 0) > 0 and "bags"
        or self:CraftStoredPlaces({ [item] = true })[item]
    if place ~= nil then
        held.said = BBB.CraftHeldText(place)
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
    -- With the auction house shut there is nothing to search, so this page stays on screen.
    if view.houseShut(self) then
        self:RefreshCraftingSection()
        return true
    end
    openShoppingOn(self, listId, lines)
    return true
end

-- Watch loads on WoW Forever only.
function view.watchOffered(self)
    return callable(self.ShoppingWatchAdd) and callable(self.WatchState)
end

-- A line that names a version of the item does not count.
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

--- Puts the recipe item on Watch's own list with no max price. It searches nothing: Watch looks for
--- the item once the player presses Start. Answers whether the item is on the list.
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

-- ── Where a recipe is taught or its item sold (FerrymanLink.lua, WoW Forever) ─
-- The selected To learn row's trainer, or the merchant who sells its recipe item, asked once a
-- selection, and again once somebody was met or named, and held on `view.where` (`key` the row's, `item`
-- that recipe item, `gold` where a merchant's price is its cost, `forms` the place's words, `refused` and
-- `told` the clause a press left, the rest BBB:HoldPlace's), drawn on the figure row under the row's cost
-- line. A client without the lookup builds none of it.
view.where = { repaint = function() scheduleRefresh() end }

function view.takePlace()
    local held = view.where
    local ok, place
    if held.item ~= nil then
        ok, place = pcall(BBB.SellerPlace, BBB, held.item, held.gold)
    else
        ok, place = pcall(BBB.LearnPlace, BBB, held.profession, held.key)
    end
    BBB:HoldPlace(held, ok and place or nil, held.item == nil and held.profession or nil)
end

-- The held place's words, written again only once something they say moved. A merchant's carry his price
-- and its age where the row's cost line does not say them, but for one of the shared list, whose price
-- nobody was told. With no place, whom to ask for a trainer, where the skill is there; nothing for a
-- recipe item.
function view.wordWhere(self, row)
    local held = view.where
    local place, basis = held.place, type(row.learnFigure) == "table" and row.learnFigure.basis or nil
    local about = place or (held.item == nil and (row.learnStanding == nil or row.learnStanding == "now"))
    local age, copper, favor, dated = nil, nil, nil, basis == "vendor"
    if place ~= nil and place.sells then
        age = self:AgeSinceText(place.at)
        if place.favor ~= nil then
            favor = basis ~= "favor" and place.favor or nil
        elseif not dated and not place.gone and not place.shared then
            copper = (self:RecipeSellerAsks(held.item))
        end
    end
    if held.about == about and held.age == age and held.copper == copper and held.favor == favor
        and held.dated == dated then
        return
    end
    held.about, held.age, held.copper, held.favor, held.dated = about, age, copper, favor, dated
    if place ~= nil and not place.gone then
        place.asks = copper ~= nil and UI.FigureText(copper) or nil
        if favor ~= nil then
            place.asks = BBB.FormatLabel("CRAFT_LEARN_FAVOR_CELL", "%s Favor", view.grouped(favor))
        end
    end
    held.forms = about and self:PlaceForms(place, dated) or nil
end

-- Only where the lookup has already answered: a hover never asks.
function view.heldWhere(row)
    local held = view.where
    if held.key == nil or held.key ~= row.key or held.place == nil or held.forms == nil then return nil end
    return held.forms[1]
end

-- The press: where again, from where the player now stands, then what its caption said.
function view.travelWhere()
    local held = view.where
    if held.key == nil or not callable(BBB.TakeWay) then return end
    local way = held.travel
    local clause, refused
    view.takePlace()
    held.travel, clause, refused = BBB:TakeWay(way, held.place, held.item == nil and held.profession or nil)
    held.told, held.refused = not refused and clause or nil, nil
    if refused then
        local theme = UI.Theme
        local ok, warn = false, nil
        if type(theme) == "table" and callable(theme.state) then ok, warn = pcall(theme.state, "warn") end
        held.refused = (ok and type(warn) == "table" and warn.glyphText or "!") .. " " .. tostring(clause)
    end
    BBB:RefreshCraftingSection()
end

function view.buildWhere(host)
    if not callable(BBB.TrainerPlace) then return nil end
    local frame = UI.Frame(host, { height = PANE.MONEY_HEIGHT + 2 })
    if frame == nil then return nil end
    frame.press = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "TRAVEL_GO", fallback = "Directions",
        point = { "RIGHT", frame, "RIGHT", 0, 0 }, onClick = function() view.travelWhere() end })
    if frame.press ~= nil then
        frame.press._hintFn = function() return BBB.WayHint(view.where.travel) end
    end
    frame.saysWords = function() return frame.words end
    frame.text = UI.Label(frame, { font = "body", color = "text.mid",
        point = { { "LEFT", frame, "LEFT", 0, 0 },
            { "RIGHT", frame.press or frame, frame.press and "LEFT" or "RIGHT", -PANE.COLUMN_GAP, 0 } } })
    -- As figureLine: the row gets its width after the paint that wrote its words.
    call(frame, "HookScript", "OnSizeChanged", function() view.fitWhere(frame) end)
    setShown(frame, false)
    return frame
end

-- The held place goes only when the selection changes, so a repaint does not ask again.
function view.hideWhere(panel)
    local held = view.where
    if held.key ~= nil and held.key ~= bomSelection.key then held.key = nil end
    local where = panel and panel.where
    if where ~= nil then
        where.on = false
        setShown(where, false)
    end
end

-- Answers the next free figure row.
function view.paintWhere(self, panel, row, slot)
    local held, where = view.where, panel.where
    local learn = row.learnRow and type(row.learn) == "table" and row.learn or nil
    local item = learn ~= nil and learn.kind == "item" and learn.held ~= true and tonumber(learn.item) or nil
    if where == nil or learn == nil or (learn.kind ~= "trainer" and item == nil)
        or not callable(self.WayThere) then
        held.key = nil
        return slot
    end
    local gold = type(row.learnFigure) == "table" and row.learnFigure.basis == "vendor"
    if held.key ~= row.key or held.gold ~= gold or self:HeldPlaceOld(held, item == nil and row.profession or nil) then
        held.key, held.profession, held.item, held.gold = row.key, row.profession, item, gold
        held.refused, held.told = nil, nil
        view.takePlace()
    end
    view.wordWhere(self, row)
    local line = panel.figures[slot + 1]
    if held.forms == nil or line == nil then return slot end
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

-- The last press's clause, else the place in the longest of its forms the row holds beside the
-- press. Answers the figure rows it stands for, for the detail's line count.
function view.fitWhere(where)
    if where == nil or not where.on then return 0 end
    local held = view.where
    -- The press stands only where it can do what its caption says; the words take its room.
    local offered = held.travel ~= nil and where.press ~= nil
    if offered and where.caption ~= held.travel then
        where.caption = held.travel
        where.press:SetKey(BBB.WayCaption(held.travel))
    end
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
    -- Measured at every fit, because the face or the text size can change during a session.
    if offered then where.press:FitWidth() end
    PANE.shortTone(where.text, held.refused ~= nil)
    if held.refused ~= nil or held.told ~= nil then
        where.text:SetUntrusted(held.refused or held.told)
        return 1
    end
    local room = (tonumber(call(where, "GetWidth")) or 0)
        - (offered and ((tonumber(call(where.press, "GetWidth")) or 0) + PANE.COLUMN_GAP) or 0)
    for _, words in ipairs(held.forms or {}) do
        -- A price is drawn in coins, which are art; the names beside it were stripped of theirs.
        if held.place ~= nil and held.place.asks ~= nil then
            where.words = words
            where.text:SetResolver(where.saysWords)
        else
            where.text:SetUntrusted(words)
        end
        if room <= 0 or (tonumber(UI.TextWidth(where.text, 0)) or 0) <= room then return 1 end
    end
    return 1
end

-- ── Who else knows a To learn row's recipe (Retail and WoW Forever) ───────────
--
-- The account's other characters on this realm (`BBB:CraftKnownBy`): two names, then how many more.
-- For reading only; no price, sort or filter uses it.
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

-- Only where the list's Sold per day column is hidden. `panel.soldLine` is the row that says it.
function view.paintSoldLine(self, panel, row, slot)
    panel.soldLine = nil
    if call(view.bomList, "ColumnShown", "sold") == true or not row.figures then return end
    local text = view.soldCell(self, row, true)
    local line = panel.figures[(tonumber(slot) or 0) + 1]
    if text == nil or line == nil then return end
    if line.name then line.name:SetUntrusted(view.soldLabel()) end
    if line.value then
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

-- Shows the material lines that have text, at most `cap`, less the last `fewer` (else
-- `panel.fewer`) where the tab has no room. The first one always stays.
function view.standLines(panel, words, rows, cap, fewer)
    local said = 0
    for index = 1, math.min(cap, #rows) do
        local text = call(words[index], "GetText")
        if type(text) == "string" and text ~= "" then said = index end
    end
    said = math.max(math.min(said, 1), said - (fewer or panel.fewer or 0))
    for index = 1, #rows do setShown(rows[index].line, index <= said) end
    if panel.quality and panel.qualityEntries then
        local left = 0
        for index = said + 1, #panel.qualityEntries do
            if panel.qualityEntries[index].reagent then left = left + 1 end
        end
        local caption = label("CRAFT_QUALITY", "Quality")
        if left > 0 then
            caption = caption .. " " .. BBB.FormatLabel("UI_LAUNCHER_COOLDOWN_MORE", "+%d more", left)
        end
        panel.quality:SetUntrusted(caption)
    end
end

-- How far the height `content` that a pane was laid to runs past the pane.
function view.pastPane(frame, content)
    local function whole(value) return math.floor((tonumber(value) or 0) + 0.5) end
    return whole(content) - whole(frame:Height())
end

-- Lays the tab again without as many of the last material lines as it takes to keep the bar inside
-- the pane.
function view.giveLines(frame, base, panel, lineHeight, content)
    local over = view.pastPane(frame, content)
    if over <= 0 or panel == nil or call(panel, "IsShown") ~= true then return content end
    panel.fewer = math.ceil(over / (lineHeight + PANE.GAP))
    return base(frame)
end

-- Keeps the Queue's bar inside its pane: the totals line goes first, then the picked row's last
-- material lines.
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
        -- A task's materials stand in the compact table.
        local compact = panel ~= nil and (panel._reagentCount or 0) > 0
        return view.giveLines(frame, base, panel, compact and PANE.REAGENT_HEIGHT or PANE.MONEY_HEIGHT, content)
    end
end

-- Keeps the Recipes bar inside its pane: the estimate row goes first (the row's hover says it too),
-- then the last material lines. The choice holds until the pane's size or the bar's height changes,
-- so that repaints do not make the row come and go.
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

-- Only where the list's Pays back column, which says the same, is hidden.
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

function view.figureNote(self, row)
    if type(row) ~= "table" or not row.figures then return nil end
    if row.qualityBlocked then return label("CRAFT_QUALITY_CHANGED", "Check quality and materials again.") end
    if row.allocation then return self:CraftQualityText(row.allocation) end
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

local function paintBomDetail(self, rows, memo)
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return nil end
    clearBomRegions(panel)
    setShown(panel, #rows > 0)
    local key = bomSelection.key
    local row = nil
    if key ~= nil then
        for index = 1, #rows do
            if rows[index].key == key then row = rows[index] end
        end
    end
    view.qualityShown = row and row.allocation and { key = row.key, token = row.allocation.token } or nil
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
        local title = self:CraftBomRecipeName(row)
        if row.allocation and row.allocation.spend > 0 then
            title = self:CraftQualityText(row.allocation) .. BBB.JoinSeparator() .. title
        end
        panel.title:SetUntrusted(title)
        PANE.prompt(panel.title, false)
        PANE.headItem(panel, row.outputItemId)
    end
    local crafts = row.learnRow and 1 or view.bomDraft or bomCraft.qty
    if view.atCount ~= nil then row = view.atCount(self, row, crafts, memo) end
    local slot = paintFigures(self, panel.figures, row, crafts)
    slot = row.learnRow and view.paintLearnLine(self, panel, row, slot) or view.paintWhere(self, panel, row, slot)
    view.paintSoldLine(self, panel, row, slot)
    view.paintCooldownLine(self, panel, row, slot + (panel.soldLine ~= nil and 1 or 0))
    view.paintKnownBy(self, panel, row)
    local entries = detailEntries(self, row, crafts)
    panel.qualityEntries = row.allocation and entries or nil
    local laid = { ranked = row.allocation ~= nil }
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
            -- One unit's figure, while the counts beside it are for the whole quantity.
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
    if view.bomShop ~= nil then
        local short = false
        for _, entry in ipairs(entries) do short = short or (entry.reagent and entry.short) == true end
        if not self:CraftBomShopArmable(rows) then
            -- The bags are short and nothing is to buy: the lines above say where the rest is.
            if short then view.bomShop:SetReason("CRAFT_OVERLAY_SHOP_NONE", "Nothing to buy") end
        elseif view.othersUnread then
            view.bomShop:SetReason("UI_CONFIRM_NOT_READY", "ready in a moment.")
        else
            view.bomShop:SetReason(nil)
        end
    end
    if view.bomDraft == false then
        call(view.bomQueue, "SetReason", "CRAFT_QUEUE_REFUSE_QTY", view.recipeEditReason)
        call(view.bomShop, "SetReason", "CRAFT_QUEUE_REFUSE_QTY", view.recipeEditReason)
    end
    -- What the last press did, else what qualifies the figures. Why there are none is the banner's
    -- to say.
    local said = view.recipesSaid
    if said == nil then said = view.figureNote(self, row) end
    if panel.said then panel.said:SetUntrusted(said) end
    view.withBarHeld(view.bomBar, view.paintBomBar, self, row)
    return row
end

function view.paintBomBar(self, row)
    -- A recipe of the separate enchanting window, or an enchant cast on gear, cannot be crafted
    -- from here.
    local elsewhere = row.family == "craft" or row.enchant

    -- Such a row keeps Queue and Shop this, because its materials still count. Only the stepper
    -- goes.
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
        -- The game could not confirm the selected materials.
        standDownLane(self, "recipes", "guided", function()
            return self:CraftPressText(row.qualityBlocked and "quality" or "slotted")
        end)
    elseif request == nil then
        -- The material list cannot be read.
        standDownLane(self, "recipes", "guided", view.noRecipeText)
    elseif laneHeld("recipes", request.key) then
        view.bomHeld = standDownLane(self, "recipes", "unknown", function()
            return self:CraftPressText("unknown")
        end)
    elseif callable(self.CraftArmLocalConfirm)
        and armableLane(self, "recipes", request.key, request) then
        -- Under `pcall`, because an error here would leave the pane half drawn.
        local okArm, armed, refusal, diff =
            pcall(self.CraftArmLocalConfirm, self, request, "recipes")
        if not okArm then
            setLocalCraftReason(view.bomBar,
                label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet."))
        end
        local open, openChild = openProfession()
        local needs = row.profession
        local because = (view.waitsOnWindow(refusal) and needs ~= nil and needs ~= open
                and needs ~= openChild)
            and function()
                return BBB.FormatLabel("CRAFT_QUEUE_OPEN_LINE", "Open %s to craft this.", needs)
            end or nil
        local first = refusal == "insufficient_materials" and view.partsFirst ~= nil
            and view.partsFirst(self, row, bomCraft.qty) or nil
        if first ~= nil then because = function() return first end end
        -- Opening a window does not help a recipe on cooldown.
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


-- ── The player's own queue ────────────────────────────────────────────────────
--
-- `craftQueue` as rows beside the plan's, never summed with them: a task is crafted through the
-- plan lane, the player's own row through the local lane. An own row's key is `q:<recipe key>`, and
-- its counts are for the whole queued quantity.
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
    local row = recipeRecord(entry.key, liveRow, liveLine, held, carried, memo, entry)
    if row == nil then
        -- The game has not listed this recipe this session and the store does not hold it: the row
        -- stays and says so.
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
    -- For the whole remaining count. Locked units count as held.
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
    -- How many of the queued crafts the bags cover.
    row.covered = left > 0 and left or 0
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
        -- Opening a window does not help while the bags cover no craft.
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
    -- A saved allocation must still match the operation in the open book.
    if (row.status == "ready" or row.status == "short") and view.rowSlotted(self, row) then
        row.slotted = true
        row.status = "elsewhere"
    end
    -- Another player's book, open in the window, holds the rows of its own profession.
    if foreign and (row.status == "ready" or row.status == "short")
        and (open == nil or row.professionLine == nil or row.professionLine == open) then
        row.status, row.why = "blocked", "foreign_book"
    end
    if row.readable then view.lockHolds(row) end
    return row
end

--- The player's own rows (the open profession's first), then the plan's craft tasks in plan order.
--- On Retail and WoW Forever a part this character makes first stands ahead of the row that takes
--- it (CraftPlan.lua). Answers the rows and how many are the player's own, parts not counted.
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

-- What the bar asks once Clear queue was pressed over `count` recipes.
function view.clearQuestion(count)
    if count == 1 then
        return label("CRAFT_QUEUE_CLEAR_CONFIRM_ONE", "Clear this recipe? Press again to confirm.")
    end
    return BBB.FormatLabel("CRAFT_QUEUE_CLEAR_CONFIRM", "Clear all %d recipes? Press again to confirm.", count)
end

--- A queue holding only the plan's tasks shows the plan's state until its window is open and
--- nothing blocks it. `crafts` is the caller's own `view.shareMaterials` count, where it has one.
function BBB:CraftQueueBannerText(rows, localCount, state, detail, total, why, crafts)
    local count = type(rows) == "table" and #rows or 0
    if count == 0 then
        return label("CRAFT_QUEUE_EMPTY",
            "Pick a recipe on the Recipes tab, set how many, and press Queue.")
    end
    -- `not-verified` blocks nothing, so it reads as ready.
    if (tonumber(localCount) or 0) == 0 and state ~= "ready" and state ~= "not-verified" then
        return self:CraftStateText(state, detail, total, why)
    end
    local open = openProfession()
    if open == nil then
        -- The bar already names the window its next craft waits on, or what the picked row needs.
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
    -- Another player's book holds every row that could start, so the banner names the book. A row
    -- blocked for a reason of its own is not counted.
    if held > 0 then return self:CraftStateText("blocked", held, count, "foreign_book") end
    -- A task is crafted over its own pane, so the player must select it first.
    if task and view.pickNeeded(self, rows) then
        return BBB.FormatLabel("CRAFT_QUEUE_SELECT_TASK",
            "%s is open · select a task to craft it.", open)
    end
    -- Counts crafts, as the title row and the badge do.
    local made = tonumber(crafts) or view.shareMaterials(self, rows)
    if made == 0 and view.opensNext(self, rows) ~= nil then return nil end
    if made == 1 then
        return BBB.FormatLabel("CRAFT_QUEUE_READY_ONE", "%s is open · 1 craft ready.", open)
    end
    return BBB.FormatLabel("CRAFT_QUEUE_READY", "%s is open · %d crafts ready.", open, made)
end

--- How many crafts the bags cover across the queue, each material counted once in list order. A row
--- that an earlier one leaves short is marked `shares`. For the words only: a row's own counts and
--- its press use everything carried, because either row may be crafted first.
function view.shareMaterials(self, rows)
    -- A bare `i:N` reagent counts every variant of N, so a variant's need draws on that pool
    -- wherever a bare reagent names the item.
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

--- Crafts queued, and crafts the bags cover with each material counted once.
function BBB:CraftQueueCounts(rows)
    rows = type(rows) == "table" and rows or {}
    return view.queuedCrafts(rows), view.shareMaterials(self, rows)
end

function view.sharesText()
    return label("CRAFT_QUEUE_SHARES",
        "Another row in your queue uses the same materials: crafting one leaves less for"
            .. " the other.")
end

--- Craft next has nothing to act on: no row is selected and none of the player's own is ready.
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

-- What Craft next acts on with nothing selected. Never a plan's task, which is crafted only with
-- its own figures on screen. A row that another player's book holds stays the target, so that the
-- greyed press can say why. A recipe on cooldown gives way to any row that can go.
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
    -- With none ready, a row that a locked stack holds, so that the greyed press can say so.
    for index = 1, #rows do
        local row = rows[index]
        if row.origin == "local" and row.why == "player_locked" then return row end
    end
    return nil
end

--- Only the press's own check knows about a cooldown; no row's status does. Kept on the row, which
--- lives for one paint.
function view.stillCooling(self, row)
    if row.onCooldown ~= nil then return row.onCooldown end
    row.onCooldown = false
    if row.status == "ready" and callable(self.CraftLocalCanRun) then
        local ok, _, refusal = pcall(self.CraftLocalCanRun, self, self:CraftQueueLocalRequest(row))
        row.onCooldown = ok and refusal == "on_cooldown"
    end
    return row.onCooldown
end

--- The first of the player's own rows that waits for nothing but its profession's window,
--- preferring one whose window a press can open (`BBB:ProfessionCanOpen`). Kept on `rows`, so it is
--- read once a paint.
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

--- `house_closed` is also the adapter's word for a profession window that is shut.
function view.waitsOnWindow(refusal) return refusal == "house_closed" end

--- Limited to the crafts the bags cover.
function BBB:CraftQueueLocalRequest(row)
    if type(row) ~= "table" or row.origin ~= "local" then return nil end
    if row.family == "craft" or row.status == "elsewhere" then return nil end
    local request = self:CraftBomLocalRequest(row, row.remaining)
    if request == nil then return nil end
    request.castLimit = row.casts
    return request
end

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
    return view.figureNote(self, row)
end

-- Cost only: the queue uses the part up, so nothing is sold.
function view.partFigures(row)
    local sums = type(row.math) == "table" and row.math or {}
    return { figures = row.figures, math = { cost = sums.cost, missing = sums.missing,
        parts = sums.parts, noOutput = true } }
end

-- Reads no figure of the plan's. A part has no stepper, because its count is worked out from the
-- queue.
local function paintLocalPane(self, row)
    local panel = view.pane
    if panel == nil then return false end
    clearPaneRegions(panel, row ~= nil and row.part == nil and panel._queuedKey == row.recipeKey)
    if row == nil then return false end
    setShown(panel, true)
    if callable(UI.CraftQualityButton) then
        if panel.head and not panel.qualityHost and (row.allocation or row.qualityBlocked) then
            panel.qualityHost = view.hitSlot({ line = panel.head })
        end
        PANE.headPress(panel, UI.CraftQualityButton(panel, row))
    end
    if panel.title then
        local title = self:CraftRecipeName(row)
        if row.allocation then title = self:CraftQualityText(row.allocation) .. BBB.JoinSeparator() .. title end
        panel.title:SetUntrusted(title)
    end
    PANE.headItem(panel, row.outputItemId)
    paintFigures(self, panel.rows, row.part ~= nil and view.partFigures(row) or row, row.remaining)
    local entries = row.readable and detailEntries(self, row, row.remaining) or {}
    panel.qualityEntries = row.allocation and entries or nil
    local laid = { ranked = row.allocation ~= nil }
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
                -- One unit's figure, while the counts beside it are for the whole queued count.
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
    -- The bar already says why such a row cannot be crafted now.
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
        view.sayQueued(stepper, row.remaining)
    end
    return true
end

-- The count the queue holds, under what the player is typing over it.
function view.sayQueued(stepper, count)
    local box, was = stepper.box, stepper:GetValue()
    local typed = call(box, "HasFocus") and box:GetContents() or nil
    if typed ~= nil and was == count then return end
    stepper:SetValue(count, true)
    if typed ~= nil and typed ~= tostring(was) then box:SetContents(typed) end
end

-- ── The Materials tab: what the queue needs ───────────────────────────────────
--
-- The queue's materials against the bags, the banks and the other characters. `short` is what the
-- account holds nowhere. Read only while the tab is on screen.

-- A table: the material flexes with its price's age beside it; counts right-aligned, the
-- two money columns last. Narrowing drops the unit figure, then alts and bank, then bags,
-- and for a material's name as on the Queue (`view.namesFirst`); the age outlasts the cost
-- it describes.
local NEED_COLUMNS = {
    { key = "item", titleId = "ITEM", flex = true, min = 130, cell = "item",
        sortable = true },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age",
        width = view.ageWidth(116), fitSample = view.AGE_SAMPLE, cell = "text", priority = 2,
        color = "text.mid", required = true, full = 116 },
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
NEED_COLUMNS.figureKeys = { age = true, unit = true, shortCost = true }
local NEED_MONEY = { unit = true, shortCost = true }

--- The Materials list handed the set its `width` takes (its own where none is given): at a paint, and at a
--- resize (`moved`) only where that is another than the one it holds.
function view.needFit(list, provider, width, moved)
    width = tonumber(width) or view.laidWidth(list)
    local set = provider.laid
    if width ~= nil then
        set = view.namesFirst(list, provider, NEED_COLUMNS, width, function(declared)
            return view.layRank(provider, declared)
        end)
    end
    if moved and provider.columns == set then return end
    provider.columns = set
    call(list, "SetProvider", provider)
end

--- For CraftNeeds and CraftPlan.lua: `inputs`, each readable row's recipe and its crafts; `made`,
--- the units those crafts make for another craft; `priced` and `open`, how the player's own rows
--- count each material (`view.notePriced`); `wanted`, every item taken. A part worked out from
--- these rows is no input.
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
            -- On Retail and WoW Forever, what the queue makes itself does not have to be bought.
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
            local output = BBB.FIRST_OPEN == true and view.madeForOthers({ outputItemId = row.outputItemId,
                reagents = reagents }) or nil
            if output ~= nil then
                ask.made[output] = (ask.made[output] or 0) + crafts * (tonumber(row.outputQtyPerCraft) or 1)
            end
        end
    end
    return ask
end

--- The Materials tab's rows for a paint: `{ key, itemId, need, bags, bank, alts, short, figure, shortCost,
--- tiers }` per material, its counts over every quality in `tiers`, and the totals CraftQueue.lua summed. On
--- Retail and WoW Forever a part this character makes first is none of them: its materials are, so the
--- tab, its total and what Shop missing lists are one count (CraftPlan.lua). While the player's other
--- characters are still being read (`unread` on the totals) nothing says what they hold, nor what is
--- short without it and what that costs. `queueRows` is the paint's own `BBB:CraftQueueViewRows()` reading.
function BBB:CraftNeedsRows(carried, memo, queueRows)
    if not callable(self.CraftNeeds) then return {}, nil end
    local needs = nil
    if view.planOf ~= nil then
        local plan = view.planOf(self, queueRows, carried, memo)
        needs = plan ~= nil and plan.needs or nil
        if needs ~= nil then needs.unread = plan.unread end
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
        -- Keyed by the needs line, not the item: a quality slot's line and a plain slot's can name
        -- one item.
        rows[#rows + 1] = {
            key = "m:" .. tostring(line.key or line.itemId), itemId = line.itemId,
            pricedId = line.figure and line.pricedId or nil,
            need = line.need, bags = line.bags, bank = line.bank, alts = line.alts,
            short = line.short, figure = line.figure, shortCost = line.shortCost,
            locked = line.locked, figures = usable, tiers = line.tiers,
        }
    end
    needs.figures = usable
    -- What is short first. The unique key settles every tie.
    table.sort(rows, function(a, b)
        if (a.short > 0) ~= (b.short > 0) then return a.short > 0 end
        if a.short ~= b.short then return a.short > b.short end
        if a.need ~= b.need then return a.need > b.need end
        if a.itemId ~= b.itemId then return a.itemId < b.itemId end
        return a.key < b.key
    end)
    if needs.unread then
        needs.total, needs.unpriced = 0, 0
        for _, row in ipairs(rows) do
            row.alts = nil
            if row.short > 0 then row.short, row.shortCost = nil, nil end
        end
    end
    return rows, needs
end

--- A queue whose recipes the game has not listed this session is told which window to open, never
--- that it is empty.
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
    return nil
end

function BBB:CraftNeedsFooterText(total, short)
    local count = tonumber(total) or 0
    if count == 1 then
        return BBB.FormatLabel("CRAFT_NEEDS_FOOTER_ONE", "%d material · %d short",
            count, tonumber(short) or 0)
    end
    return BBB.FormatLabel("CRAFT_NEEDS_FOOTER", "%d materials · %d short",
        count, tonumber(short) or 0)
end

function view.needName(self, row)
    if type(row) ~= "table" then return nil end
    local name = self:CraftReagentName({ itemId = row.itemId })
    if callable(self.CraftQualityReagentName) and #(row.tiers or {}) <= 1 then
        return self:CraftQualityReagentName(row.itemId, name)
    end
    return name
end

local needSelection = { key = nil }

function BBB:SelectCraftNeedRow(key)
    needSelection.key = key
    view.needsSaid = nil
    if not view.fromList then view.reveal.materials = true end
    self:RefreshCraftingSection()
    return true
end

--- Brings the crafting menu's shopping list to what the queue is short of and opens Shopping on it;
--- on the Classic clients it only adds. It buys nothing. Answers whether the list holds what is
--- missing.
function view.needsShopThis(self)
    local lines, listId, added, sentence, lowered, removed, left, _
    if callable(self.CraftShopQueue) then
        listId, added, lowered, removed, lines, _, left = self:CraftShopQueue()
        -- Nothing is short and no list stands: nothing to say.
        if listId == nil and type(added) == "number" then return false end
        if listId == nil then sentence, lowered = lowered, nil end
    else
        lines = view.needsShopLines(view.needRows)
        if #lines == 0 or not callable(self.CraftShopShortfall) then return false end
        listId, added, sentence = self:CraftShopShortfall(lines)
    end
    local said = shopSaid(self, listId, added, added, sentence, lowered, removed)
    view.needsSaid = said
    if listId == nil then
        self:RefreshCraftingSection()
        return false
    end
    openShoppingOn(self, listId, lines, left)
    view.needsSaid = said
    return true
end

-- The Classic clients' list, where no plan is made of the queue: what the rows on screen are short of.
function view.needsShopLines(rows)
    local lines = {}
    for _, row in ipairs(rows or {}) do
        if (tonumber(row.short) or 0) > 0 then
            lines[#lines + 1] = { itemId = row.itemId, short = row.short }
        end
    end
    return lines
end

--- Offer a Shop missing press: live only while it would write something, else greyed with why.
--- `short` materials are missing, `writes` lines of the list would change, `heldOn` the leveling
--- route's list that holds them all, where one does (`view.shopWrites`). Not ready while the paint met
--- another character's goods still unread.
function view.offerShop(press, short, writes, heldOn)
    if view.othersUnread and short > 0 then
        press:SetReason("UI_CONFIRM_NOT_READY", "ready in a moment.")
    elseif writes > 0 then
        press:SetReason(nil)
    elseif short > 0 then
        press:SetReason("CRAFT_SHOP_ALREADY", function() return view.shopAlready(heldOn and heldOn.name) end)
    else
        press:SetReason("CRAFT_NEEDS_SHOP_NONE", "nothing on your queue is short.")
    end
end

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

    local function sortValue(i, key)
        if NEED_MONEY[key] then
            local held = provider.money[i] and provider.money[i][key]
            return type(held) == "number" and held or nil
        end
        if key == "age" then return COUNT_SORT.counts.age(provider.rows[i]) end
        return provider.rows[i][key]
    end

    function provider:sort(key, dir)
        return self.cache:SortIndex(self.index, key, dir ~= "desc", key ~= "item" and sortValue or nil)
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
                -- `false` draws the muted mark: short, and nothing prices it.
                local shortCost = nil
                if (row.short or 0) > 0 then shortCost = row.shortCost or false end
                self.money[i] = {
                    unit = row.figure and row.figure.copper or false,
                    shortCost = shortCost,
                }
                local age, said = owner:CraftFigureAgeText(row.figure)
                memoCell(cache, i, "age", age)
                row.ageSaid = said
                figures = true
            end
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        self.fill, self.ranked = { figures = figures, count = #self.rows }, nil
        self.laid = view.layRank(self, NEED_COLUMNS)
        self.columns = self.laid
        return true
    end

    -- Locked units are left out of the Bags cell and still count as held in the Short cell. What is short
    -- may stand with a merchant, whose line is said again once the client has named him.
    function provider:hoverLines(id, _, write)
        local row = self.rows[id]
        view.ageHover(row, write)
        local n = type(row) == "table" and tonumber(row.locked) or 0
        if n > 0 then write:Text(view.lockedCount(n)) end
        if type(row) == "table" and (tonumber(row.short) or 0) > 0 and callable(BBB.SellerLine) then
            self.heard = self.heard or function() call(view.needList, "Rehover") end
            write:Text(BBB:SellerLine(row.itemId, self.heard, nil,
                type(row.figure) == "table" and row.figure.basis == "vendor"))
        end
    end

    function provider:RowAtOrdinal(i) return self.rows[tonumber(i) or 0] end

    installLookups(provider)
    return provider
end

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
    -- Plain keys, by which the tests' frame walk reaches the line.
    panel.unitLine, panel.unitSource = panel.unit.line, panel.unit.source
    stack:Add(panel.unit.line, { height = PANE.MONEY_HEIGHT })
    -- No `PANE.layNames` runs over this line, so it shortens its own words: those of `figure`, else
    -- of the last one at a new `width`.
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
    local held, unread = self:CraftBomPrerequisites(("i:%d"):format(row.itemId), row.tiers)
    for _, prereq in ipairs(held) do
        local text = self:CraftBomPrereqText(prereq)
        if text ~= nil then lines[#lines + 1] = text end
    end
    if #lines == 0 and callable(self.OthersHoldText) then
        -- What another character needs itself, or each buys for itself, counts for nothing here and is still held.
        for _, id in ipairs(row.tiers or { row.itemId }) do
            local others, read = self:OthersHoldText(id)
            lines[#lines + 1] = others
            if read == false then unread, view.othersUnread = true, true end
        end
    end
    if #lines == 0 and not unread then
        -- The places CraftBomPrerequisites counts: this character's banks and mail,
        -- the account's shared banks, and the other characters. On the Classic manifests they are
        -- recorded only under the characters lane, so without it the empty answer claims nothing past
        -- the banks the client counts itself; an unreadable lane is read as closed.
        local okLane, lane = callable(self.OwnHolders), true
        if not okLane and callable(self.CharacterCollectionAllowed) then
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
    local said, dated = view.needsSaid, nil
    if figures and (said == nil or total ~= nil) then
        -- A total always names its oldest price. That a material has no price is said beside it,
        -- never in its place.
        local parts = {}
        for index = 1, #rows do
            if (rows[index].short or 0) > 0 then
                parts[#parts + 1] = { figure = rows[index].figure }
            end
        end
        dated = view.oldestText(self, { parts = parts })
        if (needs.unpriced or 0) > 0 then
            local unpriced = BBB.FormatLabel("CRAFT_NEEDS_UNPRICED", "plus %d with no price",
                needs.unpriced)
            dated = dated and (dated .. BBB.JoinSeparator() .. unpriced) or unpriced
        end
    end
    -- What the last press did comes after the words that date the total, and gives way to them.
    local note = dated and said and (dated .. BBB.JoinSeparator() .. said) or dated or said
    -- The bar puts this note straight after the total, so it needs a separator first.
    local lead = total ~= nil and (BBB.JoinSeparator():gsub("^%s+", "")) or ""
    -- Under an empty list the bar shows only while its press would take lines off the shopping
    -- list.
    setShown(footer, #(rows or {}) > 0 or writes > 0)
    if callable(footer.SetContext) then
        footer:SetContext({
            total = total,
            noteResolver = note ~= nil and function() return lead .. note end or nil,
            noteShort = dated ~= nil and said ~= nil and function() return lead .. dated end or nil,
        })
    end
end

-- ── The action bars and the adapter's presses ─────────────────────────────────
--
-- Three presses of CraftAdapter.lua's: the plan's task (`queue`), the player's own queued row
-- (`queueLocal`) and the Recipes tab's craft (`recipes`). The adapter writes its lines on a hidden
-- host (`bar.adapterHost`) and the bar says them. A paint never arms over a call in flight, a stop
-- the player has not read, a craft nobody saw end or a finished task.
local LANES = { "queue", "queueLocal", "recipes" }
local LANE_PRESS = {
    queue = { key = "craftNext", reason = "craftReason", batch = "craftBatch" },
    queueLocal = { key = "craftLocal", reason = "craftLocalReason", batch = "craftBatch" },
    recipes = { key = "craftLocal", reason = "craftLocalReason" },
}
local ADAPTER_LANE = { queueLocal = "queue", recipes = "recipes" }

local function laneBar(lane)
    if lane == "queue" then return view.bar end
    if lane == "queueLocal" then return view.queueLocalBar end
    return view.bomBar
end

-- The game has the call, so nothing a paint does may reach the press.
local IN_FLIGHT = { pending = true, blizzard_confirm = true }

-- In these states the adapter's own sentence wins, because the widget knows only that something
-- changed.
local ADAPTER_STOP_KINDS = { review = true, disarmed = true }

-- The press CraftArmConfirm arms and a click commits through, whichever frame it stands on.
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

-- Never disarm a press whose call is in flight: that would drop its deadline and enable it over its
-- own call. Answers whether it stood down.
disarmLane = function(self, lane)
    if laneInFlight(self, lane) then return false end
    local disarm = lane == "queue" and self.CraftDisarmConfirm or self.CraftDisarmLocalConfirm
    if callable(disarm) then pcall(disarm, self, ADAPTER_LANE[lane]) end
    return true
end

--- The crafts one press makes. This must match the adapter's own arithmetic: the quantity, limited
--- by the request's `castLimit` and this client's ceiling.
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

-- Whether the request a press holds still says what is on screen: the same batch and, for a task,
-- the same revision, else the same materials.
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
    if batch(held) ~= batch(fresh) or held.allocation ~= fresh.allocation then return false end
    if lane == "queue" then return held.taskRevision == fresh.taskRevision end
    return signature(held) == signature(fresh)
end

-- Never over a call in flight, nor over a stop shown for this row, unless `fresh` asks for another
-- batch, other materials or another revision. The stop is then about something no longer on screen,
-- and its Review press would ask for the old batch.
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

local function adapterLine(host, key)
    local region = type(host) == "table" and key ~= nil and host[key] or nil
    if region == nil or not callable(region.GetText) then return nil end
    local ok, text = pcall(region.GetText, region)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The adapter's reason where the press would refuse, else the batch it makes.
local function laneNote(lane)
    local bar = laneBar(lane)
    if bar == nil then return nil end
    if lane == "queueLocal" and view.clearArmed ~= nil then
        return view.clearQuestion(#view.clearArmed)
    end
    -- Shop missing stands in Craft next's place.
    if lane == "queueLocal" and view.shopHere ~= nil then
        if view.needsSaid ~= nil and view.shopHere.heldOn == nil then return view.needsSaid end
        return view.shopNote()
    end
    local spec = LANE_PRESS[lane]
    local batch = nil
    if lane == "recipes" then
        -- None beside the press that opens a window, because that one crafts nothing.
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
    -- The state line on screen already says the reason.
    if kind ~= nil and kind ~= "idle" and kind ~= "ready" then return batch end
    return adapterLine(bar.adapterHost, spec.reason) or batch
end

local function queueNote() return laneNote("queue") end
local function queueLocalNote() return laneNote("queueLocal") end
local function recipesNote() return laneNote("recipes") end

function view.makeNote()
    if view.recipesCast == nil or view.recipesCast ~= recipesNote() then return nil end
    return view.recipesShort
end

function view.shopNote()
    return view.shopHere ~= nil and view.shopHere.writes == 0
        and label("CRAFT_SHOP_ON_LIST", "Already on your list.") or nil
end

-- Shorter words for a bar without room, as a resolver. The question over Clear queue, and why a
-- press cannot start, have none.
function view.queueShort()
    if view.clearArmed ~= nil then return nil end
    if view.shopHere ~= nil then return view.shopNote end
    local ctx = view.pressText ~= nil and pressContext(lanePress(BBB, "queueLocal")) or nil
    local request = type(ctx) == "table" and ctx.request or nil
    local casts = view.requestBatch(BBB, request)
    if casts == nil or queueLocalNote() ~= view.pressText(BBB, request.key, casts) then return nil end
    return function() return BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES", "Each press makes %d.", casts) end
end

-- ── What the bar says about a press, where the adapter has no word ────────────
--
-- How the last press ended, or whether a row has a press at all. Whether the next click could run
-- is the adapter's to say.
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
    -- An enchant goes on an item the player picks after the cast, which no press here can do.
    enchant = function()
        return label("CRAFT_BLOCKED_ENCHANT_TARGET",
            "an enchant goes on an item you choose: cast it from the profession window,"
                .. " then click the item.")
    end,
    -- The adapter's own sentence for condition 8, so that the greyed press and a stopped one say
    -- the same.
    quality = function() return label("CRAFT_QUALITY_CHANGED", "Check quality and materials again.") end,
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

function BBB:CraftPressText(id)
    local entry = type(id) == "string" and PRESS_TEXT[id] or nil
    if entry == nil then return nil end
    return entry()
end

function view.elsewhereWord(row)
    if type(row) ~= "table" then return "elsewhere" end
    if row.qualityBlocked then return "quality" end
    if row.slotted then return "slotted" end
    if row.enchant or row.produces == "target" then return "enchant" end
    return "elsewhere"
end

--- A material choice the adapter cannot verify (condition 8).
function view.rowSlotted(self, row)
    if row and row.qualityBlocked then return true end
    if row and row.allocation then return false end
    local spellId = type(row) == "table" and tonumber(row.spellId) or nil
    if spellId == nil or not callable(self.CraftUnpinnedSlot) then return false end
    local ok, slot = pcall(self.CraftUnpinnedSlot, self, spellId)
    return ok and slot ~= nil
end

--- An enchant, cast on a target (condition 7 in CraftAdapter.lua). False where nothing can say.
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

-- ── What a lane holds for the row on screen ───────────────────────────────────
--
-- After a craft nobody saw end, the row stays greyed until the player presses "I checked my bags".
-- The widget holds a task for this (`UI.IsUnknownLatched`); a local craft has no task, so
-- `localUnknown` holds its recipe. `said` is a stop the game named: the press is offered again, and
-- the sentence stays until the player acts.
local localUnknown, localUnknownCount = {}, 0
local MAX_LOCAL_UNKNOWN = 64
local said = {}

local function pressKey(lane, ctx)
    if type(ctx) ~= "table" then return nil end
    if lane == "queue" then return ctx.taskUid end
    local request = ctx.request
    return type(request) == "table" and request.key or nil
end

local function holdLocalUnknown(key)
    if key == nil or localUnknown[key] then return end
    if localUnknownCount >= MAX_LOCAL_UNKNOWN then
        -- At the cap the whole set goes, as the widget's own does.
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
    -- One hold per recipe: the Recipes tab's press and the queue's craft the same thing.
    return localUnknown[key] == true
end

-- Written here only for a stop this file settles itself (`checkFlights`), and before the widget
-- renders it, because the bar says this line.
local function setLaneReason(lane, text)
    local bar = laneBar(lane)
    local host = bar and bar.adapterHost or nil
    local region = type(host) == "table" and host[LANE_PRESS[lane].reason] or nil
    if region == nil or not callable(region.SetUntrusted) then return false end
    return (pcall(region.SetUntrusted, region, text))
end

-- Greys the press and has the bar say why. Answers whether it stood down; it never does over a call
-- in flight.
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

-- Repeats what the bar said about the last press on `key`, over the press a paint has just armed
-- again. A stop about another row is dropped.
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
    -- Armed, and the adapter already knows that the press will stop (its window is shut, say): the
    -- bar says so before the click.
    local reason = adapterLine(bar.adapterHost, LANE_PRESS[lane].reason)
    if reason ~= nil and pressPhase(lanePress(BBB, lane)) == "armed" then
        pcall(bar.SetState, bar, "guided",
            { becauseResolver = because or function() return reason end })
    end
end

--- The adapter refused to arm because its own check fails. The press is greyed under that reason,
--- or under `because` where the caller can say more. Answers false where the adapter wrote no
--- reason.
function view.standDownRefused(self, lane, because, refusal, diff)
    view.repaintAfterCooldown(refusal, diff)
    if type(diff) == "table" and diff.condition == "10a" then view.greyedFor = diff.key end
    local bar = laneBar(lane)
    local reason = bar and adapterLine(bar.adapterHost, LANE_PRESS[lane].reason) or nil
    if reason == nil then return false end
    local stood = standDownLane(self, lane, "guided", because or function() return reason end)
    -- Standing down cleared the adapter's reason line, which the greyed press still needs.
    if stood then setLaneReason(lane, reason) end
    return stood
end

--- Puts the press that opens the profession's window in the craft press's place. The bar says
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

--- The section hears no event when a cooldown ends, so one repaint is timed for the seconds the
--- check said were left. It only repaints; the press still waits for the player. One wait at a
--- time, the soonest.
function view.repaintAfterCooldown(refusal, diff)
    if refusal ~= "on_cooldown" or type(diff) ~= "table" then return end
    local left = tonumber(diff.now)
    local now = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
    if left == nil or left <= 0 or now == nil then return end
    local due = now + left
    -- The same cooldown read on another frame, or a sooner one. The extra second absorbs rounding.
    local waiting = view.cooldownDue
    if waiting ~= nil and waiting > now and waiting <= due + 1 then return end
    view.cooldownDue = due
    if not BBB.ClientAfter(left, function()
        -- A sooner wait replaced this one, or the timer ran early.
        local at = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
        if view.cooldownDue ~= due or (at ~= nil and at + 0.25 < due) then return end
        view.cooldownDue = nil
        scheduleRefresh()
    end) then
        view.cooldownDue = nil
    end
end

-- The player's "I checked my bags". It lifts the hold and repaints, and the repaint arms the press
-- on a fresh reading.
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

-- The player's check while the row is held, else the slot's own press. Changed only when it
-- differs, because mounting redraws the press.
local function paintCheck(bar, held, check, other)
    if bar == nil or not callable(bar.SetSecondary) or not callable(bar.Secondary) then
        return
    end
    local wanted = other
    if held and check ~= nil then wanted = check end
    if bar:Secondary() == wanted then return end
    pcall(bar.SetSecondary, bar, wanted)
end

-- ── Following a craft to its outcome ──────────────────────────────────────────
--
-- A press is settled from what the adapter saw of the batch its click opened
-- (`BBB:CraftBatchOutcome`). `flights` holds that batch's number, by lane.
local flights = {}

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

-- Taken once per press. The press says "pending" a second time when a game window it waited behind
-- goes away, and by then the other lane may have opened a newer batch. Every arm makes a new
-- context table.
local function noteFlight(self, lane)
    local ctx = pressContext(lanePress(self, lane))
    local taken = flights[lane]
    if taken ~= nil and ctx ~= nil and taken.ctx == ctx then return end
    flights[lane] = { ctx = ctx, key = pressKey(lane, ctx), serial = batchSerial(self),
        latched = craftLatched(self) }
end

-- The adapter's own settlement. Without one the answer is `unknown`, never `cancelled`, which would arm
-- the press again over a craft that may have run.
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
    return "unknown"
end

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

-- The adapter watches one batch at a time, so an open one holds every lane.
local function checkFlights(self)
    if adapterBusy(self) then return false end
    local settled = false
    for i = 1, #LANES do
        local lane = LANES[i]
        local flight = flights[lane]
        local press = lanePress(self, lane)
        if IN_FLIGHT[pressPhase(press)] and callable(press.Settle) then
            local result, code, crafts = flightResult(self, flight)
            -- A recipe keyed by its product item counts down here; one keyed by its spell counts on
            -- its own casts in CraftQueue.lua. Doing both would count a craft twice.
            if result == "confirmed" and flight ~= nil and lane ~= "queue"
                and type(flight.key) == "string" and flight.key:match("^i:%d+$")
                and (crafts or 0) > 0 and callable(self.CraftQueueRecordCrafted) then
                pcall(self.CraftQueueRecordCrafted, self, flight.key, crafts)
            end
            local sentence = result == "failed" and code ~= "refused_by_client"
                and refusalSentence(self, code) or nil
            if sentence ~= nil then
                -- Set before the widget renders the stop, because the bar says this line.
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
            -- The press's own deadline ran out before the adapter answered (a slow cast). The
            -- answer lifts the hold now.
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

-- Every state the press shows goes through the bar's `SetState`, also the stop its own click
-- raised, which no paint here sees. So the adapter's reason goes in here, and the reading a
-- settlement needs is taken here.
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
            -- Every way to settle an unseen outcome passes here, so the local lane's row is held
            -- here.
            if lane ~= "queue" then
                holdLocalUnknown(pressKey(lane, pressContext(lanePress(BBB, lane))))
            end
            said[lane] = nil
            model = { becauseResolver = unknownText }
        end
        local answer = render(self, kind, model)
        -- With one of the game's popups on screen the press never says "pending" first.
        if IN_FLIGHT[kind] then
            said[lane] = nil
            noteFlight(BBB, lane)
        end
        local note = self.contextNote
        if note ~= nil and callable(note.Refresh) then pcall(note.Refresh, note) end
        return answer
    end
end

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
        -- The slot keeps one width under every word the press shows.
        call(bar, "SetPrimaryFamily", { press })
        if callable(bar.SetPrimary) then pcall(bar.SetPrimary, bar, press) end
        -- Built with the craft press, so that the page follows the profession window open and shut.
        if opens ~= nil and callable(BBB.CraftOpenPress) then BBB:CraftOpenPress(opens) end
    end
    return host
end

-- A press in flight keeps the context it was pressed over. `qty` resolves the count beside the
-- note.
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

-- ── Selection mirroring ───────────────────────────────────────────────────────
--
-- The section keeps its selection by key, the list by position. A selection made anywhere but by a
-- click on a row reaches the list at the next paint, which can scroll the row into view.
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
        -- The list announces the selection it is given, and the pick handlers must not hear that.
        view.mirroring = true
        pcall(list.SetSelection, list, ordinal ~= nil and { ordinal } or {})
        view.mirroring = nil
    end
    if reveal and ordinal ~= nil and callable(list.RevealId) then
        pcall(list.RevealId, list, ordinal, lane == "queue" or lane == "gather" or key == view.asked)
    end
end

local function listPick(list, provider)
    local ordinal
    if type(list) == "table" and callable(list.Selection) then
        local ok, ids = pcall(list.Selection, list)
        if ok and type(ids) == "table" then ordinal = ids[1] end
    end
    local row = ordinal ~= nil and provider ~= nil and provider:RowAtOrdinal(ordinal) or nil
    return row and row.key or nil
end

-- A list announces a selection by passing itself. Its ids are positions, which the provider maps to
-- the row's key. `fromList` says the row is on screen already, so nothing scrolls under the
-- pointer.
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

-- `LIST_MIN` is a header and one row, so the queue still shows a row at the smallest window,
-- 720x440.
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

-- The stack first, because it sizes the body that holds the tab.
local function reflowView()
    if view.stack ~= nil and callable(view.stack.Reflow) then
        pcall(view.stack.Reflow, view.stack)
    end
    local pane = view.panes and view.panes[view.tab] or nil
    if pane ~= nil and callable(pane.Reflow) then pcall(pane.Reflow, pane) end
end

-- ── The profession chooser (the Recipes tab) ──────────────────────────────────
--
-- Shown while the list holds two professions or more. A view, never a setting. A profession's name
-- is the client's own text, so it is passed as `untrusted`.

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
    chooser.button, chooser.after, chooser.parent = drop, after, tabRow
    setShown(drop, false)
    return drop
end

-- Retail and WoW Forever only; a view, never a setting. All needs the book that says how each
-- recipe is taught (WoW Forever).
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
    -- Held by the row's parent, because they can also stand on a row of their own under it
    -- (`view.placeLearnChips`).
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

function view.paintLearnChips()
    local chips = view.learnChips
    if chips == nil then return end
    view.learnChipsShown = view.tab == "recipes" and view.chipsFit ~= false
    setShown(chips, view.learnChipsShown)
    if not view.learnChipsShown then view.watchLearnChips(false) end
    view.showLearnRow()
    chips:Select(view.learnChipId(chips), true)
    view.paintLearnFilters()
end

function view.learnChipId(chips)
    if not view.learnOn then return "known" end
    return (view.learnAll == true and chips:Chip("all") ~= nil) and "all" or "learn"
end

-- The To learn and All views' own row over their list: where the book says how each recipe is
-- taught (WoW Forever) that and whether its product binds when picked up, then Min profit; and how many
-- rows they hide where that has room. Its controls run on to a second line where one cannot hold them.
function view.buildLearnFilters(host, pane, height)
    if BBB.FIRST_OPEN ~= true or not callable(UI.MoneyInput) then return nil end
    local row = UI.Frame(host, { height = height })
    if row == nil then return nil end
    row.line, row.lines = height, 1
    if view.learnBook(BBB) and callable(UI.ChipGroup) and callable(UI.CheckBox) then
        view.buildLearnTaught(row, height)
    end
    row.least = UI.Frame(row, { height = height })
    if row.least ~= nil then
        view.buildFloor(row.least, height, function() return view.learnFilter.floor end,
            function(self, copper) return self:SetCraftLearnFilter("floor", copper) end)
    end
    row.hidden = UI.Label(row, { font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "TOPLEFT", row, "TOPLEFT", 0, 0 }, { "TOPRIGHT", row, "TOPRIGHT", 0, 0 } } })
    function row:ContentHeight()
        return self.lines * self.line + (self.lines - 1) * themeSpace("sm", 4)
    end
    pane.learnFilters, view.learnFilters = row, row
    setShown(row, false)
    pane:Add(row, { measure = true })
    call(row, "HookScript", "OnSizeChanged", function() view.layLearnFilters() end)
    return row
end

-- That row's controls the recipe book answers: the source chips, the tick for what binds, and the press
-- that brings back the recipes put away.
function view.buildLearnTaught(row, height)
    row.source = UI.ChipGroup(row, {
        height = height, selected = view.learnFilter.source or "any",
        point = { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        chips = {
            { id = "any", key = "CRAFT_LEARN_FILTER_ANY", fallback = "Any source" },
            { id = "trainer", key = "CRAFT_LEARN_FILTER_TRAINER", fallback = "Trainer" },
            { id = "item", key = "CRAFT_LEARN_FILTER_ITEM", fallback = "Recipe item" },
            { id = "merchant", key = "VENDOR_COL_MERCHANT", fallback = "Merchant" },
        },
        onSelect = function(id)
            if id ~= nil then BBB:SetCraftLearnFilter("source", id ~= "any" and id or nil) end
        end,
    })
    if row.source ~= nil then row.source:SetChipShown("merchant", false) end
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
    -- The recipes put away with the detail's Hide. The filters' own count leaves them out.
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
end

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
    if row.least ~= nil then view.paintFloor(BBB, row.least) end
    view.layLearnFilters()
end

-- How wide the source chips are with the Merchant chip or without it, whichever way they stand now.
function view.sourceWidth(chips, with)
    local chip, width = chips:Chip("merchant"), chips:Width()
    if (call(chip, "IsShown") == true) == with then return width end
    local own = math.max(UI.CHIP_MIN_WIDTH, math.ceil(UI.TextWidth(chip.caption, 0) + 2 * themeSpace("md", 8)))
    return with and width + own or width - own
end

-- Left to right the view's own chips where they share the row, the source chips, the tick, Min profit and,
-- while some are put away, the press that brings them back, a control the line cannot hold starting the
-- next; how many the filters hide at the last line's right end, whose room is kept while they hide nothing,
-- so that no control moves as one of them does. Min profit keeps its words on the first line, else starts
-- the second; there it gives up its minus and plus, then its words, before a line more, and with no amount
-- in it stays away where it would start a fourth, which the list needs more. The Merchant chip stands while
-- it would keep a recipe of the view's, and is the first to go: only pressed does it start a third line.
-- A change in the lines reflows the pane once.
function view.layLearnFilters()
    local row = view.learnFilters
    if row == nil or not view.learnFiltersShown then return end
    local width = tonumber(call(row, "GetWidth")) or 0
    local gap, lineGap = themeSpace("md", 8), themeSpace("sm", 4)
    local start = view.learnShares and view.learnChipsShown and view.learnChips:Width() or 0
    local lines, x = 1, start
    local controls = {}
    for _, key in ipairs({ "source", "bound", "least" }) do controls[#controls + 1] = row[key] end
    local function widthOf(control)
        return callable(control.Width) and control:Width() or tonumber(call(control, "GetWidth")) or 0
    end
    -- The count said, and what it takes.
    local function say(count)
        row.hidden:SetUntrusted(count > 0 and BBB.FormatLabel("CRAFT_LEARN_HIDDEN", "%d hidden", count) or nil)
        return count > 0 and callable(UI.TextWidth) and math.ceil(UI.TextWidth(row.hidden, 0)) or 0
    end
    local most, hidden = tonumber(view.learnMost) or 0, tonumber(view.learnHidden) or 0
    local after = most > 0 and gap + say(10 ^ #tostring(most) - 1) or 0
    local need = say(hidden)
    if row.struck ~= nil then
        local struck = (view.learnStruck or 0) > 0
        setShown(row.struck, struck)
        if struck then
            row.struck:Refresh()
            controls[#controls + 1] = row.struck
            after = after + gap + widthOf(row.struck)
        end
    end
    local function place(control, w)
        if x > 0 and width > 0 and x + gap + w > width then lines, x = lines + 1, 0 end
        if x > 0 then x = x + gap end
        call(control, "ClearAllPoints")
        call(control, "SetPoint", "TOPLEFT", row, "TOPLEFT", x, -(lines - 1) * (row.line + lineGap))
        x = x + w
    end
    -- Answers the lines taken, the largest count's own included, which no filter pressed changes.
    local function lay(source)
        lines, x = 1, start
        for _, control in ipairs(controls) do
            if control == row.least then
                local room = width > 0 and width - after or math.huge
                local w = view.fitFloor(control, x > 0 and room - x - gap or room, lines == 1 and x > 0)
                local away = w == nil and x > 0 and lines > 2 and view.learnFilter.floor == nil
                if w == nil and not away then
                    if x > 0 then lines, x = lines + 1, 0 end
                    w = view.fitFloor(control, room) or view.fitFloor(control, math.huge, false, true)
                end
                setShown(control, not away)
                if not away then place(control, w) end
            else
                place(control, control == row.source and source or widthOf(control))
            end
        end
        return lines + (view.learnShares and width > 0 and x + after > width and 1 or 0)
    end
    if row.source ~= nil and row.source:Chip("merchant") ~= nil then
        local chips = row.source
        local with = view.sourceWidth(chips, true)
        local stands = view.learnFilter.source == "merchant" or (view.learnSold == true
            and (width <= 0 or with <= width) and lay(with) <= math.max(2, lay(view.sourceWidth(chips, false))))
        if (call(chips:Chip("merchant"), "IsShown") == true) ~= stands then chips:SetChipShown("merchant", stands) end
    end
    lay()
    -- Where the chips share the row, a count that does not fit takes the next line instead of going
    -- away.
    if need > 0 and view.learnShares and width > 0 and x + gap + need > width then lines, x = lines + 1, 0 end
    local y = -(lines - 1) * (row.line + lineGap) - row.line / 2
    call(row.hidden, "ClearAllPoints")
    call(row.hidden, "SetPoint", "LEFT", row, "TOPLEFT", x + gap, y)
    call(row.hidden, "SetPoint", "RIGHT", row, "TOPRIGHT", 0, y)
    setShown(row.hidden, hidden > 0 and (width <= 0 or x + gap + need <= width))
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

-- The chips stand beside the tabs, or on a row of their own under them where the profession chooser
-- or the search box's one-word hint would not fit beside them. To learn and All share that row with
-- their filters, and the chips keep their place on it. The chooser follows whatever stands to its
-- left.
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
end

-- A chip's press can bring the chooser into the row or take it away, which would move the chips.
-- They keep their place while the pointer rests on them and move once it has left.
function view.holdLearnPlace(place)
    local held = view.learnPlace
    local over = held ~= nil and place ~= held and view.learnChipsShown == true
        and BBB.PlainValue(call(view.learnChips, "IsMouseOver")) == true
    view.watchLearnChips(over)
    return over and held or place
end

-- `OnUpdate` runs only while a place is held for the pointer.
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

-- While the chips have no room the tab lists the known recipes. The To learn view returns with
-- them.
function view.fitLearnChips(fits)
    if view.chipsFit == fits then return end
    view.chipsFit = fits
    view.paintLearnChips()
    if view.learnOn then scheduleRefresh() end
end

function chooser.anchor(after, parent)
    local drop = chooser.button
    if drop == nil or after == nil or (chooser.after == after and chooser.parent == parent) then return end
    chooser.after = after
    call(drop, "ClearAllPoints")
    if chooser.parent ~= parent then
        chooser.parent = parent
        call(drop, "SetParent", parent)
    end
    call(drop, "SetPoint", "LEFT", after, "RIGHT", themeSpace("md", 8), 0)
end

-- The caption and the space the field keeps for its insets and chevron.
function chooser.need()
    local drop = chooser.button
    local caption = drop ~= nil and drop.caption or nil
    if caption == nil or not callable(UI.TextWidth) then return chooser.FLOOR end
    local width = tonumber(BBB.PlainValue(call(drop, "GetWidth")))
    local room = tonumber(BBB.PlainValue(call(caption, "GetWidth")))
    local need
    if width ~= nil and room ~= nil and room > 0 and room < width then
        need = UI.TextWidth(caption, 0) + width - room
    elseif callable(drop.FitWidth) then
        need = tonumber((drop:FitWidth()))
    end
    if need == nil then return chooser.FLOOR end
    return math.ceil(need)
end

function chooser.close()
    if chooser.button ~= nil then chooser.button:Close() end
end

-- A chooser the row has no room for keeps its choice but narrows nothing, so the list is never
-- narrowed with no control to undo it. The exception is a profession that another window's press
-- opened the page on (`chooser.named`).
function chooser.narrowsTo()
    if chooser.fits == false and chooser.named ~= chooser.line then return nil end
    return chooser.line
end

-- The professions to choose from. A choice whose profession is not among them is dropped.
function chooser.offer(lines)
    chooser.lines = lines
    local held = false
    for _, line in ipairs(lines) do
        if line == chooser.line then held = true end
    end
    if not held or #lines < 2 then chooser.line = nil end
end

function chooser.narrow(rows)
    local line = chooser.narrowsTo()
    if line == nil then return rows end
    local out = {}
    for _, row in ipairs(rows) do
        if row.profession == line then out[#out + 1] = row end
    end
    return out
end

-- The items are set only when the professions change, because setting them measures the list again.
function chooser.paint()
    local drop = chooser.button
    if drop == nil then return end
    chooser.wanted = view.tab == "recipes" and #chooser.lines >= 2
    chooser.shown = chooser.wanted and chooser.fits ~= false
    setShown(drop, chooser.shown)
    if not chooser.wanted then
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

-- Hiding or showing the chooser changes what it narrows, so the list follows on the next frame.
function chooser.fit(fits)
    if chooser.fits == fits then return end
    chooser.fits = fits
    chooser.shown = chooser.wanted == true and fits
    setShown(chooser.button, chooser.shown)
    if not chooser.shown then chooser.close() end
    if chooser.line ~= nil then scheduleRefresh() end
end

--- The open window's profession first, then by name.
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

--- A nil `line` lists every profession.
function BBB:SetCraftBomProfession(line)
    if line ~= nil and (type(line) ~= "string" or line == "") then return false end
    view.had, chooser.line, chooser.named = nil, line, nil
    chooser.close()
    self:RefreshCraftingSection()
    return true
end

-- ── The Recipes tab's filter row (Retail and WoW Forever) ─────────────────────
--
-- Over the Known list: the least profit to show, then how many recipes that floor leaves off and
-- how many this character hid, each a press that brings them back.
function view.buildFilterRow(pane, host, height)
    if BBB.FIRST_OPEN ~= true or pane == nil or not callable(UI.MoneyInput) then return nil end
    local row = UI.Frame(host, { height = height })
    if row == nil then return nil end
    pane.filterRow, view.filterRow = row, row
    view.buildFloor(row, height, BBB.CraftBomFloor, BBB.SetCraftBomFloor)
    row.under = UI.Button(row, { kind = "ghost", fit = true, height = height,
        onClick = function() view.filterClick(row.under, BBB.SetCraftBomFloor, nil) end })
    row.hidden = UI.Button(row, { kind = "ghost", fit = true, height = height,
        onClick = function() view.filterClick(row.hidden, BBB.ShowCraftBomHidden, nil, view.hiddenKeys) end })
    if callable(UI.AttachTooltip) then
        if row.under ~= nil then
            UI.AttachTooltip(row.under, { captionFn = view.floorWords, bodyFn = function()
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

-- A click of the player's on the strip, `action(BBB, ...)`: what it changes is laid around the
-- control clicked (`view.layFilterRow`). One inside another (the box let go by a step) hands the
-- outer one back.
function view.filterClick(control, action, ...)
    local outer = view.filterClicked
    view.filterClicked = control
    action(BBB, ...)
    view.filterClicked = outer
end

function view.floorWords() return label("CRAFT_BOM_MIN_PROFIT", "Min profit") end

-- Min profit on `row`: its words (`floorLabel`), its box (`floor`) and the kit's minus and plus beside it
-- (`floorDown`, `floorUp`), one step of view.FLOOR_STEPS a press. `read(BBB)` is the amount the row's view
-- holds, in copper or nil, and `write(BBB, copper)` sets it.
function view.buildFloor(row, height, read, write)
    row.floorRead, row.floorWrite = read, write
    row.floorLabel = UI.Label(row, { font = "small", color = "text.mid" })
    if row.floorLabel ~= nil then row.floorLabel:SetResolver(view.floorWords) end
    row.floor = UI.MoneyInput(row, { width = 110, height = height,
        onEnter = function() view.filterClick(row.floor, view.commitFloor, row) end,
        onChange = function() view.offerFloorEnds(BBB, row) end,
        onMode = function() scheduleRefresh() end })
    if row.floor ~= nil then
        call(row.floor.echo, "Hide")
        row.floor.echo = nil
        -- No example amount, because an empty box means no floor.
        if row.floor.placeholder ~= nil then row.floor.placeholder:Clear() end
        call(row.floor, "HookScript", "OnEditFocusLost", function()
            view.filterClick(row.floor, view.commitFloor, row)
        end)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(row.floor, { captionFn = view.floorWords, bodyFn = function()
                return label("CRAFT_BOM_MIN_PROFIT_HINT", "Recipes making less per craft leave the list.")
            end })
        end
    end
    if callable(UI.IconButton) then
        row.floorDown = UI.IconButton(row, { kind = "secondary", glyph = "minus", size = height,
            glyphSize = 12,
            onClick = function() view.filterClick(row.floorDown, view.stepFloor, row, -1) end })
        row.floorUp = UI.IconButton(row, { kind = "secondary", glyph = "plus", size = height,
            glyphSize = 12,
            onClick = function() view.filterClick(row.floorUp, view.stepFloor, row, 1) end })
    end
end

-- In copper: 10s, 50s, 1g, 2g, 5g, 10g, 20g, 50g.
view.FLOOR_STEPS = { 1000, 5000, 10000, 20000, 50000, 100000, 200000, 500000 }

-- The next step above `floor` (`dir` 1) or below it (-1), in copper, 0 being no floor. nil means
-- none, false that there is no step that way.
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

-- What a step on `row` starts from: what the box holds while it has the keyboard and reads it (empty
-- is none), else the floor; 0 for none.
function view.floorBase(self, row)
    local box = row.floor
    if box ~= nil and call(box, "HasFocus") == true and box:IsValid() == true then
        return box:GetCopper() or 0
    end
    return row.floorRead(self) or 0
end

function view.offerFloorEnds(self, row)
    local base = view.floorBase(self, row)
    if row.floorDown ~= nil then
        row.floorDown:SetReason(view.floorStep(base, -1) == false and "STEPPER_AT_MIN" or nil)
    end
    if row.floorUp ~= nil then
        row.floorUp:SetReason(view.floorStep(base, 1) == false and "STEPPER_AT_MAX" or nil)
    end
end

-- A typed amount is taken first, then the floor moves one step from it.
function view.stepFloor(self, row, dir)
    local box = row.floor
    if box ~= nil and call(box, "HasFocus") == true then
        call(box, "ClearFocus")
        view.commitFloor(self, row)
    end
    local step = view.floorStep(row.floorRead(self) or 0, dir)
    if step == false then return false end
    if box ~= nil then box:SetCopper(step) end
    return row.floorWrite(self, step)
end

-- An amount the box cannot read leaves the floor as it was, and the box shows that again; so does one
-- half-typed in a box put away under the caret, as `grid.typedUnseen` has it in UI/Window.lua.
function view.commitFloor(self, row)
    local box = row.floor
    if box == nil then return end
    local copper = box:GetCopper()
    if copper == nil and box:IsValid() ~= true or BBB.FIRST_OPEN == true and call(box, "IsVisible") == false then
        box:SetCopper(row.floorRead(self))
        return
    end
    if copper ~= row.floorRead(self) then row.floorWrite(self, copper) end
end

-- The box says the floor its view holds, but never over what the player is typing.
function view.paintFloor(self, row)
    local box = row.floor
    if box ~= nil and call(box, "HasFocus") ~= true then
        local floor = row.floorRead(self)
        if box:GetCopper() ~= floor or box:IsValid() ~= true then box:SetCopper(floor) end
    end
    view.offerFloorEnds(self, row)
end

-- What Min profit's words, its box, and its minus and plus take on `row`.
function view.floorRoom(row)
    local words = row.floorLabel ~= nil and math.ceil(UI.TextWidth(row.floorLabel, 0) or 0) or 0
    local box = row.floor ~= nil and (UI.MoneyInputWidth(row.floor, 110) or 110) or 0
    local ends = row.floorDown ~= nil and row.floorUp ~= nil
        and 2 * ((tonumber(call(row.floorDown, "GetWidth")) or 0) + themeSpace("xs", 2)) or 0
    return words, box, ends
end

-- What Min profit takes in `state`, which says whether its words (`named`) and its minus and plus (`ends`) stand.
function view.floorNeed(state, words, box, ends)
    return box + (state.ends and ends or 0) + (state.named and words > 0 and words + themeSpace("sm", 4) or 0)
end

-- Lay Min profit from the start of `row` in `state`: its words, its box between the minus and plus. Answers
-- where it ends.
function view.layFloor(row, state, words, box, ends)
    local named, stands = state.named == true and words > 0, state.ends == true and ends > 0
    setShown(row.floorLabel, named)
    setShown(row.floorDown, stands)
    setShown(row.floorUp, stands)
    local x = 0
    if named then
        call(row.floorLabel, "ClearAllPoints")
        call(row.floorLabel, "SetPoint", "LEFT", row, "LEFT", 0, 0)
        x = words + themeSpace("sm", 4)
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
        call(row.floorUp, "SetPoint", "LEFT", row, "LEFT", x + themeSpace("xs", 2), 0)
        x = x + ends / 2
    end
    return x
end

-- Min profit on a frame of its own, in the widest of its forms that `room` holds, with its words where `named`
-- asks for them, or in the least (`least`); answers what it takes, nil where none fits.
view.FLOOR_FORMS = { { named = true, ends = true }, { named = true }, { ends = true }, {} }
function view.fitFloor(frame, room, named, least)
    if not callable(UI.TextWidth) then return tonumber(call(frame, "GetWidth")) or 0 end
    local words, box, ends = view.floorRoom(frame)
    local chosen = least and view.FLOOR_FORMS[#view.FLOOR_FORMS] or nil
    for _, state in ipairs(view.FLOOR_FORMS) do
        if chosen == nil and (state.named or not named) and view.floorNeed(state, words, box, ends) <= room then
            chosen = state
        end
    end
    if chosen == nil then return nil end
    local need = view.layFloor(frame, chosen, words, box, ends)
    call(frame, "SetWidth", need)
    return need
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
    view.paintFloor(self, row)
    view.layFilterRow()
end

-- `short` is the count alone; the press's hover says the rest.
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

-- The strip's states, widest first. `ends`: the floor's minus and plus. `named`: the floor's words.
-- The rest say whether a count press or the tick shows its whole words, short ones or nothing.
-- Words go before a control does, and each control's hover says its whole words. An `on` state is
-- only for a tick that is set, which outlasts the minus and plus. The press for hidden recipes goes
-- last, because nothing else brings one back. The box always stays.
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

-- The states while the pointer rests on the strip, where only what stands right of the control
-- clicked may change.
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

-- Nothing moves under the pointer. While it rests on the strip, only the player's own click there
-- lays the strip again, and then only right of the control clicked. Every other change waits until
-- the pointer has left (`view.watchFilterRow`). Otherwise the first state of `view.FILTER_LADDER`
-- that fits is used.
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
    local gap = themeSpace("md", 8)
    local words, box, ends = view.floorRoom(row)
    local offered = { under = row.under ~= nil and (view.recipeUnder or 0) > 0,
        hidden = row.hidden ~= nil and (view.recipeHidden or 0) > 0 }
    local presses = { { key = "under", press = row.under }, { key = "hidden", press = row.hidden } }
    -- Where the presses end when laid from `from` in `state`; it also sets their words. Presses up
    -- to and including `after` stay as they are.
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
    -- Notes in `rights` where each shown press ends.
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
        -- The press clicked and what stands left of it keep their place. A press that goes leaves
        -- its room empty.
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
    -- Measuring sets each press's words, so it runs once more for the state chosen.
    local function need(state)
        return pressesNeed(state, view.floorNeed(state, words, box, ends)) + view.makeableNeed(row, state.tick)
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
    local x = view.layFloor(row, chosen, words, box, ends)
    row.laid = { width = width, edge = x, rights = {} }
    layPresses(chosen, x, nil, row.laid.rights)
end

-- `OnUpdate` runs only while a new layout waits for the pointer to leave.
function view.watchFilterRow(row, on)
    if (row.watching == true) == (on == true) then return end
    row.watching = on == true or nil
    call(row, "SetScript", "OnUpdate", on and function(self)
        if BBB.PlainValue(call(self, "IsMouseOver")) ~= true then view.layFilterRow() end
    end or nil)
end

-- Only the player's press on a column head stores an order: for the view on screen, and on the
-- Known view also as the order it opens on. A paint sorts through `view.bomSortBy`
-- (`view.sortView`, CraftRows.lua), which stores nothing.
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
        -- Whether the overview band stands depends on the order.
        scheduleRefresh()
        return answer
    end
end

-- ── The Queue tab's totals (Retail and WoW Forever) ───────────────────────────
--
-- What is left to buy and what the player's own rows bring, dated by the oldest price behind
-- either. What one queued craft makes for another is neither bought nor sold. No line where none of
-- the player's own rows is priced, and no profit where one of them is not.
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

-- Shares `memo`'s prices but counts nothing as made, so that one paint still reads each item once.
function view.boughtMemo(memo)
    if type(memo) ~= "table" then return memo end
    return setmetatable({ make = false }, { __index = memo, __newindex = memo })
end

-- nil where the recipe makes no item, or takes its own product as a material.
function view.madeForOthers(input)
    local output = tonumber(input.outputItemId)
    for _, reagent in ipairs(output ~= nil and input.reagents or {}) do
        if tonumber(reagent.itemId) == output then return nil end
    end
    return output
end

-- Notes how the player's own rows count a material. `priced[id]`: the made part where every row
-- makes it at one figure, "bought" where every row buys it, false where they differ. `open[id]`:
-- the part where the price alone decides in every row, because CraftPlan.lua then decides over all
-- of them together. Two makers or two costs give no answer.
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

-- One own row by the figures it shows. The units it makes for other crafts are added to `made`. A
-- row with no figure on screen has no `sums`.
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

-- What a slot still buys once the queue's own crafts fill it (taken from `pool`): units, or whole
-- crafts for a slot whose qualities take counts of their own. The second answer says which.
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

-- Buys what the queue's own crafts do not make and sells what no queued craft takes. A row that
-- makes no item (an enchant) counts as unpriced. Answers the profit, the rows priced and unpriced,
-- and the figures behind it.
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
            elseif leaving > 0 and sale == "disenchant" then
                profit = profit + math.floor(leaving * flow.sums.dust / per)
                parts[#parts + 1] = { figure = flow.sums.dustFigure }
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

--- `{ toBuy, profit, stamp }`, or nil where none of the player's own rows is priced. `profit` pays
--- for each station and tool still to get once, and is nil where any part of it has no price.
--- `toBuy` is the Materials tab's total, nil where nothing is short.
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
    -- Read by `view.holdQueueFit`, which hides the line where the pane has no room.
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

-- Only while the plan carries gather tasks.
local function gatherShown()
    return view.gatherShown == true
end

local function visibleTabs()
    return gatherShown() and #TABS or #TABS - 1
end

--- Fit the title row: the heading as wide as its words, never under its declared width,
--- and the counts in what is left (they keep their whole width; the heading gives way
--- down to its declared width), in the longest of their forms (`view.metaForms`) it holds. Runs with the
--- search boxes.
function view.fitHeading(self, rowWidth)
    local heading, meta = view.heading, view.meta
    if heading == nil or not callable(UI.TextWidth) then return nil end
    for index, text in ipairs(meta ~= nil and rowWidth ~= nil and view.metaForms or {}) do
        meta:SetUntrusted(text)
        if index == #view.metaForms or math.ceil(UI.TextWidth(meta, 0)) + METRICS.HEADING_WIDTH
            + themeSpace("md", 8) <= rowWidth then
            break
        end
    end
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

-- The least a search box takes: its one-word hint beside its icon.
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

-- Once a tab that comes and goes stands in the bar, the tabs leave the search box the room of its one
-- word: tighter, then in two rows, the tab row as tall as they are and the box beside the first. Without
-- one they keep one row at their own padding.
function view.layTabs(rowWidth)
    local tabs, place = view.tabs, view.tabPlace
    if tabs == nil or place == nil or not callable(tabs.Rows) then return end
    local room = nil
    for _, extra in ipairs(rowWidth ~= nil and view.extras or {}) do
        if extra.offered ~= nil and extra.seated then
            room = rowWidth - view.searchFloor() - themeSpace("sm", 4)
        end
    end
    if view.tabsRoom ~= room then
        view.tabsRoom = room
        tabs:Layout()
    end
    local _, tall = tabs:Rows()
    if place.height ~= tall then
        place.height = tall
        for _, name in pairs(SEARCH_LIST) do
            local list = view[name]
            local box = list ~= nil and callable(list.SearchBox) and list:SearchBox() or nil
            if box ~= nil then
                call(box, "ClearAllPoints")
                call(box, "SetPoint", "RIGHT", view.tabRow, "TOPRIGHT", 0, -themeRow("header", 22) / 2)
            end
        end
        call(view.stack, "ScheduleReflow")
    end
end

-- The boxes share the tab row's right end, and only the one of the tab on screen shows. With the To
-- learn chips, the profession chooser and then the chips give way before the box loses its one-word
-- hint.
local function paintSearchBoxes()
    local rowWidth = view.tabRowWidth or stackWidth(view.stack)
    view.fitHeading(BBB, rowWidth)
    view.layTabs(rowWidth)
    -- The tabs are as wide as their words, so the room left is read off the bar.
    local tabsWidth = view.tabs ~= nil and tonumber(call(view.tabs, "GetWidth")) or nil
    if tabsWidth == nil then
        local tabs = visibleTabs()
        tabsWidth = tabs * METRICS.TAB_WIDTH + (tabs - 1) * themeSpace("sm", 4)
    end
    local room = rowWidth and (rowWidth - tabsWidth - themeSpace("sm", 4)) or nil
    local floor = view.learnChips ~= nil and room ~= nil and view.searchFloor() or nil
    if floor ~= nil then
        -- Move the chips down if that lets the chooser or the search hint fit.
        local gap = themeSpace("md", 8)
        local chipsRoom = view.learnChips:Width() + gap
        local need = chooser.wanted and chooser.need() or nil
        if view.tab == "recipes" then
            local beside = room - chipsRoom >= floor
            -- Where they would cost the box its one word, the three chips take a row of their own, and
            -- two do where a tab that comes and goes took the room.
            local own = not beside
                and (view.learnChips:Chip("all") ~= nil or view.tabsRoom ~= nil)
            view.fitLearnChips(beside or own)
            view.placeLearnChips(view.holdLearnPlace((own or (beside and need ~= nil
                and room - chipsRoom - gap - floor < need and room - gap - floor >= need))
                and "row" or "beside"))
        end
        local inline = view.learnChipsShown and view.learnPlace ~= "row"
        if inline then room = room - chipsRoom end
        if chooser.wanted then
            -- Above the minimum width, Known can share its existing row with a long caption.
            local available = room - gap - floor
            local below = available < need and view.learnRowShown
                and (tonumber(BBB.PlainValue(call(view.window, "GetWidth"))) or 0) > UI.WINDOW_MIN_WIDTH
            chooser.anchor((inline or below) and view.learnChips or view.tabs,
                below and view.learnRow or view.tabRow)
            if below then available = rowWidth - chipsRoom end
            local width = math.min(math.max(chooser.WIDTH, need), math.floor(available))
            chooser.fit(width >= need)
            if chooser.shown then
                if chooser.width ~= width then
                    chooser.width = width
                    call(chooser.button, "SetWidth", width)
                end
                if not below then room = room - width - gap end
            end
        end
    elseif room ~= nil and chooser.shown then
        room = room - chooser.WIDTH - themeSpace("md", 8)
    end
    for _, extra in ipairs(room ~= nil and view.extras or {}) do
        if view.tab == extra.id and callable(extra.room) then
            room = room - extra.room(room, floor or view.searchFloor())
        end
    end
    for i = 1, #TABS do
        local tab = TABS[i]
        local list = view[SEARCH_LIST[tab]]
        local box = list and callable(list.SearchBox) and list:SearchBox() or nil
        if box ~= nil then
            local wanted = tab == view.tab and callable(list.IsFilterable)
                and list:IsFilterable() == true
            if wanted and floor ~= nil and room < floor then
                -- No room for even one word: the box goes and keeps its query for when it returns.
                wanted = false
            end
            setShown(box, wanted)
            if wanted and room ~= nil then
                -- Measured on the hidden probe, because the box itself may be showing its one word.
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
                -- An unchanged width fires no size event, and the hint may have changed (a locale
                -- that arrived since).
                call(box, "FitPlaceholder")
            end
        end
    end
end

-- The last tab, so hiding it leaves no gap. If it was on screen, the queue takes its place.
local function paintGatherTab(self, hasTasks)
    local wanted = hasTasks == true
    if view.gatherShown == wanted then return end
    view.gatherShown = wanted
    local tabs = view.tabs
    if tabs ~= nil and callable(tabs.SetTabShown) then
        tabs:SetTabShown("gather", wanted)
    end
    if not wanted and view.tab == "gather" then view.landOnQueue() end
end

-- The tab on screen left the bar: the player stands on the queue.
function view.landOnQueue()
    view.tab = "queue"
    for i = 1, #TABS do
        local pane = view.panes and view.panes[TABS[i]] or nil
        if pane ~= nil then setShown(pane, TABS[i] == "queue") end
    end
    if view.tabs ~= nil then call(view.tabs, "Select", "queue") end
    if view.heading ~= nil then call(view.heading, "Refresh") end
end

-- A tab of another file's that stands only while it has something to show (`offered`) comes and goes
-- as Gather does.
function view.seatExtras(self)
    for _, extra in ipairs(view.extras) do
        if callable(extra.offered) then
            local ok, on = pcall(extra.offered, self)
            on = ok and on == true
            if extra.seated ~= on then
                extra.seated = on
                call(view.tabs, "SetTabShown", extra.id, on)
            end
            if not on and view.tab == extra.id then view.landOnQueue() end
        end
    end
end

-- ── Keeping figures honest while the section is shown ─────────────────────────
--
-- A paint that drew figures arms one repaint for the end of the price window
-- (`UI.ArmPriceRetraction`); one that drew none stands it down.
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

--- Shop missing takes Craft next's place when the player has a row of their own, no listed row can
--- be crafted now, the row under the bar waits for materials only, and the queue is short of
--- something. A plan's tasks alone ask for no price. Answers `{ short, writes, heldOn }`
--- (`view.shopWrites`) or nil.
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

-- Seconds until a press that changed under the pointer at `at` takes a click, so that the second click of
-- a pair never lands on it: Shop missing where Craft next has just stood, Remove over another row.
function view.dwellLeft(at)
    if at == nil then return 0 end
    local now = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
    local left = now ~= nil and at + (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4) - now or 0
    return left > 0 and left or 0
end

--- Puts Shop missing in the bar's primary slot, or gives the slot back to the craft press, which
--- then takes no click for a moment.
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
    local left = view.dwellLeft(view.shopStoodAt)
    if left > 0 then
        call(press, "SetUIEnabled", false)
        BBB.ClientAfter(left, function() scheduleRefresh() end)
    end
end

-- One of two bars is shown: the plan's over a selected task, the local one over the player's own
-- row (selected, or the next ready one).
local function paintQueueBars(self, rows, queueRow)
    local planRow = queueRow ~= nil and queueRow.origin == "plan" and queueRow or nil
    local localRow = nil
    if queueRow ~= nil and queueRow.origin == "local" then
        localRow = queueRow
    elseif queueRow == nil then
        localRow = nextLocalRow(rows)
    end

    local armable = planRow ~= nil and paintPane(self, planRow) or false
    view.withBarHeld(view.bar, view.paintPlanBar, self, planRow, armable)
    view.withBarHeld(view.queueLocalBar, view.paintLocalBar, self, localRow, planRow, queueRow)
    if queueRow ~= nil and queueRow.origin == "local" then paintLocalPane(self, queueRow) end
    if planRow == nil and (queueRow == nil or queueRow.origin ~= "local") then
        local panel = view.pane
        if panel ~= nil then
            clearPaneRegions(panel)
            setShown(panel, false)
        end
    end
end

--- `armable`: the task's pane has an action.
function view.paintPlanBar(self, planRow, armable)
    local held = false
    if planRow ~= nil then
        if not armable then
            disarmLane(self, "queue")
        elseif planRow.status == "done" then
            standDownLane(self, "queue", "done", function()
                return self:CraftPressText("done")
            end)
        elseif planRow.status == "elsewhere" then
            local word = view.elsewhereWord(planRow)
            standDownLane(self, "queue", "guided", function()
                return self:CraftPressText(word)
            end)
        elseif laneHeld("queue", planRow.taskUid) then
            held = standDownLane(self, "queue", "unknown", unknownText)
        elseif armableLane(self, "queue", planRow.taskUid,
                { castLimit = planRow.casts, taskRevision = planRow.revision,
                    allocation = planRow.allocation and planRow.allocation.token })
            and callable(self.CraftArmConfirm) then
            -- Arming crafts nothing; only the player's click does.
            pcall(self.CraftArmConfirm, self, planRow)
            sayAgain("queue", planRow.taskUid)
        end
    else
        said.queue = nil
        disarmLane(self, "queue")
    end
    -- No item on the bar, because the pane above names it.
    paintBar(self, view.bar, "queue", armable or laneInFlight(self, "queue"), nil, queueNote)
    paintCheck(view.bar, held, view.checkQueue, nil)
end

function view.paintLocalBar(self, localRow, planRow, queueRow)
    local localHeld, localShown = false, false
    view.queueLocalKey = localRow and localRow.recipeKey or nil
    -- A part's row is worked out from the queue: there is nothing of the player's to remove.
    local removes = localRow and localRow.part == nil and localRow.recipeKey or nil
    if view.queueRemoveKey ~= nil and view.queueRemoveKey ~= removes then
        view.queueRemoveAt = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
    end
    view.queueRemoveKey = removes
    if view.shopHere ~= nil then
        localShown = true
        said.queueLocal = nil
        disarmLane(self, "queueLocal")
    elseif localRow ~= nil then
        localShown = true
        local request = self:CraftQueueLocalRequest(localRow)
        if not queueRow and localRow.allocation and localRow.allocation.apply then
            standDownLane(self, "queueLocal", "guided", function()
                return label("CRAFT_QUALITY_SELECT", "Select the recipe to spend Concentration.")
            end)
        elseif localRow.status == "elsewhere" then
            local word = view.elsewhereWord(localRow)
            standDownLane(self, "queueLocal", "guided", function()
                return self:CraftPressText(word)
            end)
        elseif request == nil then
            -- Stood down, not only disarmed: a disarmed press keeps its colour and its hit area, so
            -- it would look live and do nothing.
            standDownLane(self, "queueLocal", "guided", function()
                return localBecause(self, localRow)
            end)
        elseif laneHeld("queueLocal", request.key) then
            localHeld = standDownLane(self, "queueLocal", "unknown", unknownText)
        elseif view.queuedDraft(request.key) ~= nil then
            standDownLane(self, "queueLocal", "guided", view.queuedEditReason)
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
            -- Opening a window does not help a recipe on cooldown.
            local cooling = localRow.status == "cooling"
            if cooling then because = function() return view.readyIn(localRow.cooling) end end
            -- The pane right above already says what is missing.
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
    -- Clear queue asks once, because it cannot be undone, and takes the danger kind while the next
    -- press would clear.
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
    -- The item only while nothing is selected, when it is the one name the bar has for the row that
    -- Craft next and Remove act on.
    paintBar(self, view.queueLocalBar, "queueLocal",
        (planRow == nil and localShown) or laneInFlight(self, "queueLocal"),
        (queueRow == nil and localRow and view.clearArmed == nil and view.shopHere == nil)
            and localRow.outputItemId or nil, queueLocalNote)
    paintCheck(view.queueLocalBar, localHeld, view.checkQueueLocal, view.queueRemove)
    view.seatShop(self)
    view.craftStood = localShown and view.shopHere == nil
end

--- Lays `bar` out once, whatever `paint` does: each of its setters lays it out again. Only for one
--- bar's own setters, because a pane or list painted inside would be sized against a bar height not
--- laid yet.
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

function view.chosenRow(self, rows)
    local snap = planSnapshot(self)
    local key = self:CraftSelected(snap and snap.planSequence or nil)
    for index = 1, #rows do
        if key ~= nil and rows[index].key == key then return rows[index] end
    end
    return nil
end

--- Answers false for a section the player has never opened.
function BBB:RefreshCraftingSection()
    -- The badge may have moved even if the section was never built.
    view.announceBadge(self)
    if view.container == nil then return false end

    -- A hidden section repaints when it is shown. It still settles a press in flight, which would
    -- otherwise time out as "unknown".
    if not sectionVisible() then
        view.dirty = true
        checkFlights(self)
        return false
    end
    view.dirty = false
    view.seatExtras(self)
    -- Set again by this paint where a press is still greyed for something the player lacks;
    -- `view.lookAgain` reads it.
    view.greyedFor, view.othersUnread = nil, nil
    checkFlights(self)

    -- One reading of the bags and one price memo for every tab, so that all figures and counts
    -- agree.
    local carried = self:CraftCarried()
    -- The profession window's basis, so that one recipe has one figure everywhere.
    local basis = callable(self.CraftOverlayBasis) and self:CraftOverlayBasis() or nil
    view.basis = basis
    local memo = callable(self.CraftQuoteMemo) and self:CraftQuoteMemo(basis, nil, true) or nil
    -- Whatever tab is on screen, because the queue's rows use the names and list places this reads.
    -- A walk already done costs nothing.
    if callable(self.CraftEnsureLive) then pcall(self.CraftEnsureLive, self) end

    local planRows = self:CraftQueueRows(carried) or {}
    local state, detail, total, why = self:CraftQueueState(planRows)
    local rows, localCount = self:CraftQueueViewRows(carried, memo, planRows)
    local crafts = view.shareMaterials(self, rows)
    local chosen = view.chosenRow(self, rows)
    view.shopHere = view.tab == "queue" and view.shopPlace(self, rows, chosen, carried, memo) or nil
    local text = view.shopHere == nil and self:CraftQueueBannerText(rows, localCount, state,
        detail, total, why, crafts) or nil
    -- An empty list says the banner's sentence itself.
    if view.emptyTab("queue", #rows, view.emptyTitle.queue, text,
            view.showRecipes) and view.tab == "queue" then
        text = nil
    end

    -- Read on every paint, because its progress evidence is about the bags, not about the open tab.
    local gathered = self:CraftGatherRows(carried) or {}
    local gatherState, gatherDetail, gatherTotal, gatherDone = self:CraftGatherState(gathered)
    paintGatherTab(self, #gathered > 0)
    view.emptyTab("gather", #gathered, view.emptyTitle.gather, nil)
    if view.tab == "gather" then
        text = self:CraftGatherStateText(gatherState, gatherDetail, gatherTotal)
    end

    -- Read only while the tab is on screen; leaving it clears the detail.
    local bomTotal, bomMakeable = 0, 0
    local bomRow, waiting = nil, nil
    local pricesOpen = false
    if view.tab == "recipes" then
        local learning = view.learnShown(self)
        view.followQueue(self, bomSelection.key)
        local bomRows, read, unread = self:CraftBomRows(carried, memo, learning)
        if not learning and view.askedUnread(self) then bomRows = {} end
        local bomState, bomCount = self:CraftBomState(bomRows)
        pricesOpen = memo ~= nil and self:CraftQuotesUsable(memo)
        local title = view.emptyTitle.recipes
        if learning then
            title, text = view.learnEmpty(self, read, unread)
            if #bomRows > 0 then text = nil end
        else
            text = self:CraftBomStateText(bomState)
        end
        local opens = nil
        if #bomRows == 0 and (not learning or title == view.emptyTitle.unread) then
            opens, text = view.opensUnread(self, text)
        end
        if view.emptyTab("recipes", #bomRows, title, text, opens) then
            text = nil
        elseif not pricesOpen then
            text = (text ~= nil and (text .. " ") or "") .. self:CraftNoFiguresText()
        end
        -- To learn offers its professions before its filters (`view.learnFiltered`).
        if not learning then chooser.offer(self:CraftBomProfessions(bomRows)) end
        bomRows = chooser.narrow(bomRows)
        if learning and #bomRows == 0 and bomState == "listing" then
            view.emptyTab("recipes", 0, title, nil)
        end
        local _, shownCount = self:CraftBomState(bomRows)
        if bomState == "listing" and chooser.line ~= nil and (shownCount or 0) < (bomCount or 0) then
            local narrowed = BBB.FormatLabel("CRAFT_BOM_LISTING_NARROWED",
                "%d of %d recipes · %s.", shownCount or 0, bomCount or 0, chooser.line)
            text = narrowed .. (text ~= nil and (" " .. text) or "")
        end
        bomRows = view.recipeFilters(self, bomRows)
        if #bomRows == 0 and (shownCount or 0) > 0 then
            view.emptyTab("recipes", 0, view.emptyTitle.knownFiltered, nil)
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

    local needTotal, needShort = 0, 0
    if view.tab == "materials" then
        local needRows, needs = self:CraftNeedsRows(carried, memo, rows)
        view.needRows = needRows
        needTotal = #needRows
        for index = 1, #needRows do
            if (needRows[index].short or 0) > 0 then needShort = needShort + 1 end
        end
        if needs ~= nil and needs.unread then needShort = nil end
        pricesOpen = memo ~= nil and self:CraftQuotesUsable(memo)
        text = self:CraftNeedsStateText(needRows, rows)
        if view.emptyTab("materials", needTotal,
                view.emptyTitle.materials, text, #rows == 0 and view.showRecipes or nil) then
            text = nil
        elseif not pricesOpen then
            text = (text ~= nil and (text .. " ") or "") .. self:CraftNoFiguresText()
        end
        if view.needProvider and view.needList then
            view.needProvider:Fill(needRows, self)
            view.needFit(view.needList, view.needProvider)
        end
        paintNeedsDetail(self, needRows)
        view.withBarHeld(view.needFooter, paintNeedsFooter, self, needRows, needs, rows)
        view.needForm()
        mirrorSelection(view.needList, view.needProvider, needSelection.key, "materials")
    else
        view.needRows = nil
    end

    local extraShown, extraText, extraCounts, extraFigures = view.paintExtras(self, carried)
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
    -- Any change to the player's own queue drops the question.
    if view.clearArmed and (view.tab ~= "queue" or #view.clearArmed ~= localCount
        or not view.sameQueue(self:CraftQueueLocalRows())) then
        view.clearArmed = nil
    end
    if view.banner then view.banner:SetUntrusted(text) end

    if view.provider and view.list then
        -- "next" in the Status cell marks the row Craft next acts on. It is no selection.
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
    if view.meta then
        view.metaForms = nil
        if view.tab == "gather" then
            view.meta:SetUntrusted(self:CraftGatherFooterText(gatherTotal, gatherDone))
        elseif view.tab == "recipes" then
            local count = nil
            if bomTotal > 0 then
                if view.learnShown(self) then
                    local whole
                    count, whole = self:CraftLearnFooterText(bomTotal)
                    if whole ~= nil then view.metaForms = { whole, count } end
                elseif view.filterRow ~= nil and view.makeableFits ~= false then
                    count = view.recipeCount(bomTotal)
                else
                    count = self:CraftBomFooterText(bomTotal, bomMakeable)
                end
            end
            view.meta:SetUntrusted(count)
        elseif view.tab == "materials" then
            view.meta:SetUntrusted(needTotal > 0 and needShort ~= nil
                and self:CraftNeedsFooterText(needTotal, needShort) or nil)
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
        -- A gather row that was shown is recorded once per (taskUid, revision), like a craft row.
        recordShown(self, snapshot, gathered)
        recordGatherProgress(self, snapshot, gathered)
        if state == "adapter-off" then
            recordFamilyBlock(self, snapshot, "adapter_disabled", planRows)
        elseif (state == "not-verified" or state == "blocked") and not familyVerified(self) then
            -- Judged by the verdict, not by the state: a blocked task leads the banner, and the
            -- family's unverified record is still owed.
            recordFamilyBlock(self, snapshot, "adapter_unsupported", planRows)
        end
    end

    -- Never pin the shell's state view over this section: every tab works without a plan.
    local win = view.window
    if win ~= nil and callable(win.ClearSectionState) then
        pcall(win.ClearSectionState, win, SECTION_ID)
    end

    -- A task stays selected only while its plan stands, so that its figures leave with the plan.
    -- The player's own row keeps its `q:` key whatever the plan does.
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
    view.followCooling(self, waiting, bomRow)

    local gatherKey = sequence ~= nil and view.gatherSelected(self, sequence) or nil
    paintGatherTick(self, gathered, gatherKey)

    armRetraction(self, pricesOpen)

    -- Reflowed first: a row scrolled into view against the list's old height would be scrolled out
    -- again.
    reflowView()
    mirrorSelection(view.list, view.provider, queueRow and selected or nil, "queue")
    mirrorSelection(view.gatherList, view.gatherProvider, gatherKey, "gather")
    paintSearchBoxes()
    view.askOthersAgain()
    return true
end

--- After a paint that met another character's goods still unread (`view.holdOthers`): one more half a
--- second on, until they are read. One wait at a time, and none after any other paint.
function view.askOthersAgain()
    if not view.othersUnread or view.othersDue then return end
    view.othersDue = BBB.ClientAfter(0.5, function()
        view.othersDue = nil
        scheduleRefresh()
    end) and true or nil
end

repaintQueue = function(self) return self:RefreshCraftingSection() end

-- The profession window's switch and the Settings line change the basis here too.
if callable(BBB.OnPreferenceChanged) then
    BBB:OnPreferenceChanged(function(id)
        if id == "craft.market" then scheduleRefresh() end
    end)
end

--- Only a selected task puts the plan's figures on screen. A selection made anywhere but by a click
--- on the row scrolls the row into view.
function BBB:SelectCraftRow(key)
    view.clearArmed, view.needsSaid = nil, nil
    view.setSelected(self, key, self:CraftPlanSequence())
    if not view.fromList then view.reveal.queue = true end
    self:RefreshCraftingSection()
    -- The player's own pick: Remove waits for nothing.
    view.queueRemoveAt = nil
    return true
end

function view.queueRemoveShown(self)
    if view.dwellLeft(view.queueRemoveAt) > 0 then return false end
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

--- Clears the player's own rows; the plan's tasks stay. The first press asks, the second clears,
--- and only once the question has stood a moment, because a double-click is one intent. Answers how
--- many rows went.
function view.queueClearShown(self)
    if not callable(self.CraftQueueClear) then return 0 end
    -- Seconds. The least matches `CLEAR_CONFIRM_MIN_SECONDS` in VendorHistory.lua.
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

function BBB:SelectCraftingTab(id)
    local wanted = nil
    for i = 1, #TABS do
        if TABS[i] == id then wanted = id end
    end
    if wanted == nil then return false end
    view.clearArmed, view.had = nil, nil
    view.tab = wanted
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

--- For this showing of the section only: the tab, profession and view the player had (`view.had`)
--- come back once it is left, unless they pick one of the three meanwhile.
function BBB:ShowCraftProfession(line)
    if type(line) ~= "string" or line == "" then return false end
    local had = view.had or { tab = view.tab, line = chooser.line, named = chooser.named, learn = view.learnOn }
    -- No selection crosses from To learn to Known.
    if view.learnOn then view.setBomSelected(self, nil) end
    view.learnOn, chooser.line, chooser.named, view.askedLine = false, line, line, nil
    local shown = self:SelectCraftingTab("recipes")
    view.had = had
    return shown
end

-- `view.building` keeps this from painting, because the section is being left.
function view.giveBack(self)
    local had = view.had
    if had == nil then return end
    view.had, view.building = nil, true
    view.learnOn, chooser.line, chooser.named = had.learn, had.line, had.named
    self:SelectCraftingTab(had.tab)
    view.building = nil
end

-- ── Tabs of other files' ────────────────────────────────────────────────────

--- A tab another file adds before Gather (UI/FavorFrame.lua, UI/CooldownsFrame.lua), each taken once
--- and only before the section is built: `{ id, key, fallback, title(), build(pane, kit) -> its
--- list, paint(self, shown, carried) -> banner, counts, whether it drew a figure, room(room,
--- floor) -> the width it takes of the search box's room (optional), offered(self) -> whether it
--- stands in the bar now (none: always), leave(self) }`. Answers whether it was taken.
function BBB:RegisterCraftingPane(spec)
    if view.container ~= nil or TAB_TEXT[spec.id] ~= nil then return false end
    view.extras[#view.extras + 1] = spec
    table.insert(TABS, #TABS, spec.id)
    TAB_TEXT[spec.id], SEARCH_LIST[spec.id] = spec.title, spec.id .. "List"
    return true
end

function view.buildExtras(container, tabRow, height)
    for _, extra in ipairs(view.extras) do
        local kit = BBB:CraftPaneKit(container, SECTION_ID, scheduleRefresh)
        kit.tabs, kit.tabRow, kit.tabHeight = view.tabs, tabRow, height
        kit.searchWidth, kit.listMin = METRICS.SEARCH_WIDTH, METRICS.LIST_MIN
        view[SEARCH_LIST[extra.id]] = extra.build(view.panes[extra.id], kit)
    end
end

-- Each asked on every paint, so a tab off screen puts away what it stands in the tab row. One whose
-- paint raised shows nothing rather than the figures it held. Answers for the one on screen.
function view.paintExtras(self, carried)
    local on, text, count, figures = false, nil, nil, false
    for _, extra in ipairs(view.extras) do
        local shown = view.tab == extra.id
        local ok, banner, counts, drew = pcall(extra.paint, self, shown, carried)
        if not ok then BBB.ClientFault(banner) end
        if shown then
            setShown(view.panes[extra.id], ok)
            on, text, count, figures = true, ok and banner or nil, ok and counts or nil, ok and drew == true
        end
    end
    return on, text, count, figures
end

-- ── The registration seam ───────────────────────────────────────────────────

-- An empty list shows its title over one sentence on what to do in the game. One model per list,
-- read through resolvers; a list emptied by a search shows the kit's `noMatchState` instead.
local function quietEmptyState(tab)
    local model = {
        titleResolver = function() return view.emptyText(BBB, tab, "title") end,
        becauseResolver = function() return view.emptyText(BBB, tab, "because") end,
    }
    view.emptyModels[tab] = model
    return model
end

function view.emptyText(self, tab, part)
    local entry = view.empty[tab]
    if type(entry) ~= "table" then return nil end
    local value = entry[part]
    if type(value) == "function" then return value() end
    return value
end

--- Answers whether the tab's list is empty. `because` and `action` may be nil.
function view.emptyTab(tab, count, title, because, action)
    count = tonumber(count) or 0
    view.empty[tab] = { title = title, because = because }
    local model = view.emptyModels[tab]
    if model ~= nil then model.action = count == 0 and action or nil end
    return count == 0
end

-- Whether the recipe another surface asked for is of a profession no window has listed here yet: the
-- page is then that window's press.
function view.askedUnread(self)
    if view.askedLine ~= nil and (not callable(self.ProfessionNeverRead)
        or self:ProfessionNeverRead(view.askedLine) == nil) then
        view.askedLine = nil
    end
    return view.askedLine ~= nil
end

--- The empty Recipes page's next step, over what is known and what is left to learn: the press that
--- opens the first of the player's professions never read here (view.askedLine's, where one is asked
--- for), under the sentence that leaves the opening to it. `text` stands where none can open one or
--- the open window is another player's book; once the press opened no window, where the player opens
--- it stands beside it. Answers the press's model, or nil, and the sentence.
function view.opensUnread(self, text)
    if not callable(self.ProfessionNeverRead) or not callable(self.ProfessionOpenAction) then
        return nil, text
    end
    local name, line = self:ProfessionNeverRead(view.askedLine)
    if name == nil then return nil, text end
    -- The bars' own window presses repaint the page for this one too.
    view.openAction = view.openAction or self:ProfessionOpenAction()
    local can, missed = view.openAction:Aim(name, line)
    if not can then return nil, text end
    if missed then return view.openAction, self:CraftBomStateText("no-recipes") end
    if text == label("CRAFT_BOM_EMPTY_FOREVER",
        "In the Professions window, click one of your professions once to list its"
            .. " recipes here.") then
        text = label("CRAFT_BOM_EMPTY",
            "Open one of your professions once to list its recipes here.")
    end
    return view.openAction, text
end

--- The chosen tab takes the colour of what stands under it: the list's header band, or the list's
--- well while a state view replaces the table.
function view.followGround()
    local tabs = view.tabs
    if tabs == nil or not callable(tabs.SetGround) then return end
    local pane = view.panes and view.panes[view.tab] or nil
    local header = pane and pane.list and pane.list.header or nil
    local token = nil
    if header == nil or call(header, "IsShown") ~= true then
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

local function onContainerShow()
    if view.dirty then pcall(repaintQueue, BBB) end
end

local function openingTab(self)
    local rows = self:CraftQueueViewRows(nil, nil)
    if type(rows) == "table" and #rows > 0 then return "queue" end
    return "recipes"
end

-- Each press at the width of its widest words, so that the bar's sentence gets the room left. Clear
-- queue has two captions. The bars must be told the new widths.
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

    -- The tab bar selects its first tab while it is being built, before the panes and lists exist.
    -- `view.building` keeps that from painting.
    view.building = true
    local rowHeight = themeRow("nav", 24)
    local tabHeight = themeRow("header", 22)
    local gap = themeSpace("sm", 4)

    -- The tab row stands on the body with no gap, so that the chosen tab opens into the list.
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

    -- A hidden label in the list cells' face, which the ages are measured on.
    view.ageProbe = UI.Label(container, { hideOnRefusal = false })
    call(view.ageProbe, "Hide")
    -- The same in a badge's face (`view.badgeWidth`).
    view.badgeProbe = UI.Label(container, { font = "body", hideOnRefusal = false })
    call(view.badgeProbe, "Hide")

    local titleRow = UI.Frame(host, { height = rowHeight })
    container.titleRow = titleRow
    container.heading = UI.Label(titleRow, {
        font = "title", color = "text.hi", width = METRICS.HEADING_WIDTH,
        point = { "LEFT", titleRow, "LEFT", 0, 0 },
    })
    if container.heading then
        -- Names the tab too, because the shell's title bar does not. A resolver, because the text
        -- changes with the tab.
        container.heading:SetResolver(function()
            local tab = TAB_TEXT[view.tab]
            if tab == nil then return label("CRAFT_HEADING", "Crafting") end
            return BBB.FormatLabel("CRAFT_HEADING_TAB", "Crafting · %s", tab())
        end)
    end
    view.heading = container.heading
    -- Pinned left and right in one literal table, because the check for unbounded text reads it
    -- there.
    local metaAfter = container.heading or titleRow
    container.meta = UI.Label(titleRow, {
        font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "LEFT", metaAfter, container.heading and "RIGHT" or "LEFT",
                container.heading and gap or (METRICS.HEADING_WIDTH + gap), 0 },
            { "RIGHT", titleRow, "RIGHT", 0, 0 } },
    })
    view.meta = container.meta
    stack:Add(titleRow, { height = rowHeight })

    -- Pinned across from the start, so that its first sentence is measured at its full width.
    container.banner = UI.TextBlock(host, {
        maxLines = 2, font = "body", color = "text.mid",
        point = { { "TOPLEFT", host, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", host, "TOPRIGHT", 0, 0 } },
    })
    view.banner = container.banner
    stack:Add(container.banner, { measure = true, gap = "xs" })

    local tabRow = UI.Frame(host, { height = tabHeight })
    container.tabRow, view.tabRow = tabRow, tabRow
    -- Sized at every change of the row's width, not only at a paint.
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
    for _, extra in ipairs(view.extras) do table.insert(tabSpecs, #tabSpecs, extra) end
    view.tabPlace, view.tabsRoom = { height = tabHeight }, nil
    container.tabs = UI.TabBar(tabRow, {
        tabs = tabSpecs, ground = "bg.card",
        wrap = true, room = function() return view.tabsRoom end,
        point = { "TOPLEFT", tabRow, "TOPLEFT", 0, 0 },
        onSelect = function(id)
            if view.tab ~= id then chooser.named, view.askedLine = nil, nil end
            BBB:SelectCraftingTab(id)
        end,
    })
    view.tabs = container.tabs
    view.gatherShown = false
    if container.tabs ~= nil and callable(container.tabs.SetTabShown) then
        container.tabs:SetTabShown("gather", false)
        for _, extra in ipairs(view.extras) do
            extra.seated = extra.offered == nil
            if not extra.seated then container.tabs:SetTabShown(extra.id, false) end
        end
    end
    view.buildLearnChips(tabRow, container, tabHeight)
    chooser.build(tabRow, container, tabHeight)
    stack:Add(tabRow, view.tabPlace)

    local body = UI.Frame(host)
    container.body = body
    stack:Add(body, { fill = true, min = METRICS.BODY_MIN, gap = 0 })

    view.panes = {}
    for i = 1, #TABS do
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
            -- The name under which the columns the player hides are kept (UI.List).
            columnsId = columnsId,
            search = true, searchParent = tabRow, searchWidth = METRICS.SEARCH_WIDTH,
            searchPoint = { "RIGHT", tabRow, "RIGHT", 0, 0 },
            sectionId = SECTION_ID, emptyState = emptyState, stateFill = true,
            -- A search that matched nothing is no empty tab: the kit's own view says so and offers
            -- Clear search.
            noMatchState = true,
            onSelectionChanged = onPick,
            headerOpensUp = true,
        }
    end

    -- ── The Gather tab: its list and its tick row ─────────────────────────────────
    --
    -- Every handle hangs off the pane, so that the test that guards money on screen can reach it.
    local gatherPane = view.panes.gather
    if gatherPane ~= nil then
        local gatherHost = gatherPane:Host()
        gatherPane.list = UI.List(gatherHost,
            listOpts(onGatherPick, quietEmptyState("gather")))
        view.gatherList = gatherPane.list
        if gatherPane.list then
            gatherPane:Add(gatherPane.list, { fill = true, min = METRICS.LIST_MIN })
        end
        -- Never in the commit slot: a tick is only a mark on a checklist.
        local tickBar = UI.ActionBar(gatherHost, {})
        gatherPane.bar = tickBar
        if tickBar ~= nil then
            gatherPane.tick = UI.Button(tickBar.slots.secondary, {
                width = 130,
                key = "CRAFT_GATHER_MARK_DONE", fallback = "Mark as done",
                onClick = function() BBB:ToggleCraftGatherRow() end,
            })
            if gatherPane.tick ~= nil then tickBar:SetSecondary(gatherPane.tick) end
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
        if callable(BBB.CraftOverviewBuild) then
            BBB:CraftOverviewBuild(recipesPane, recipesHost, METRICS.LIST_MIN)
        end
        recipesPane.list = UI.List(recipesHost,
            listOpts(onBomPick, quietEmptyState("recipes"), "recipes"))
        view.bomList = recipesPane.list
        view.holdRecipeSort(recipesPane.list)
        if recipesPane.list then
            recipesPane:Add(recipesPane.list, { fill = true, min = METRICS.LIST_MIN, gap = "sm" })
            -- A new width can call for another set of columns.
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
                -- The detail and the hover say the estimate only where the column is hidden.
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
            recipesPane:Add(bar, { measure = true })
            view.followBar(bar, recipesPane)
            mountPress(bar, function(addon, frame)
                return addon:CraftMountLocalConfirm(frame, nil, "recipes")
            end, LANE_PRESS.recipes.key, ADAPTER_LANE.recipes)
            voiceBar(bar, "recipes")
            -- Queue and Shop this only edit lists, so there is nothing to confirm.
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
                detail.queue, detail.shop, detail.stepper = queue, shop, stepper
                if stepper ~= nil then
                    detail.qtyDown, detail.qtyUp = stepper.minus, stepper.plus
                    detail.qtyValue = stepper.box
                end
                detail.casts = bar.contextNote
            end
            -- A plain press, because it crafts nothing (`acknowledgeUnknown`).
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
            -- A resize can carry the list across the width a column needs beside a name.
            call(materialsPane.list, "HookScript", "OnSizeChanged", function(list, width)
                local provider = view.needProvider
                if provider ~= nil and provider.laid ~= nil then view.needFit(list, provider, width, true) end
            end)
        end
        materialsPane.detail = buildNeedsDetail(materialsHost)
        view.needDetail = materialsPane.detail
        if materialsPane.detail then
            materialsPane:Add(materialsPane.detail, { measure = true })
        end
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
    -- UI.List lays a new size out one frame after it hears it, so the fit asks the list then, once
    -- per resize.
    call(container.list, "HookScript", "OnSizeChanged", function(list)
        if view.fitPending then return end
        view.fitPending = true
        if not BBB.ClientAfter(0, function()
            view.fitPending = nil
            -- The section may have been rebuilt since, with a new list.
            if list == view.list then view.queueFit(list, view.provider) end
        end) then
            view.fitPending = nil
            view.queueFit(list, view.provider)
        end
    end)
    container.pane = buildPane(queueHost)
    view.pane = container.pane
    if queuePane ~= nil and container.pane then
        queuePane:Add(container.pane, { measure = true })
    end
    view.buildQueueTotals(queuePane, queueHost)
    local bar = UI.ActionBar(queueHost, { family = QUEUE_FAMILY })
    container.bar, view.bar = bar, bar
    if bar ~= nil then
        if queuePane ~= nil then
            queuePane.bar = bar
            queuePane:Add(bar, { measure = true })
            view.followBar(bar, queuePane)
            view.holdPaneForm(queuePane, view.queueForm)
            view.holdQueueFit(queuePane)
        end
        mountPress(bar, BBB.CraftMountConfirm, LANE_PRESS.queue.key)
        voiceBar(bar, "queue")
        local check = UI.Button(bar.slots.secondary, {
            width = 150, key = "CRAFT_UNKNOWN_CHECKED", fallback = "I checked my bags",
            onClick = function() acknowledgeUnknown("queue") end,
        })
        call(check, "Hide")
        container.check, view.checkQueue = check, check
        setShown(bar, false)
    end
    local localBar = UI.ActionBar(queueHost, { family = QUEUE_FAMILY })
    container.localBar, view.queueLocalBar = localBar, localBar
    if localBar ~= nil then
        if queuePane ~= nil then
            queuePane.localBar = localBar
            queuePane:Add(localBar, { measure = true })
            view.followBar(localBar, queuePane)
        end
        local remove = UI.Button(localBar.slots.secondary, {
            width = 90, key = "CRAFT_QUEUE_REMOVE", fallback = "Remove",
            onClick = function() view.queueRemoveShown(BBB) end,
        })
        if remove ~= nil then localBar:SetSecondary(remove) end
        container.remove, view.queueRemove = remove, remove
        -- A filled press, because SetKind moves only between the filled kinds and the armed one
        -- turns to danger.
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
        -- Stands in the craft press's place while nothing on the queue can be crafted
        -- (`view.shopPlace`).
        if view.shopWrites ~= nil then
            local shop = UI.Button(localBar.slots.primary, {
                kind = "primary", width = 120, key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing",
                onClick = function()
                    if view.shopHere == nil or view.dwellLeft(view.shopStoodAt) > 0 then return end
                    view.clearArmed = nil
                    -- Letting the box go enters a number still being typed.
                    local queued = view.pane and view.pane.queued or nil
                    call(queued and queued.box, "ClearFocus")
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
    view.buildExtras(container, tabRow, tabHeight)

    -- A list's header comes and goes with its state, and the chosen tab's colour follows it.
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
    -- The fitted column widths were measured in the old face, so a new text scale needs a repaint.
    -- Held on `view`, because the broadcast keeps its listeners weakly.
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
    return true
end

-- ── Repainting on a bag change, and following a craft ─────────────────────────
--
-- The cast events count only while a press is in flight. The end of a fight repaints too, because a
-- press greyed in combat has no bag change to wait for. On a frame of its own: AceEvent keeps one
-- callback per addon and event, and Inventory.lua holds BAG_UPDATE_DELAYED.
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
    -- Each in its own `pcall`, because `RegisterEvent` raises for an event this client does not
    -- have.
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

-- At most one repaint a frame; without a timer it runs at once. It also settles a press the adapter
-- has finished watching, even in a hidden section.
local refreshArmed = false

local function runScheduledRefresh()
    refreshArmed = false
    checkFlights(BBB)
    if sectionVisible() then
        pcall(repaintQueue, BBB)
    elseif view.container ~= nil then
        view.dirty = true
    end
    -- A section left with a press in flight kept listening for its outcome.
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

--- What this character holds was read again (BBB:NotifyDashboardItems), on Retail and WoW Forever: the counts
--- follow it a frame on. A mailbox emptied in one go is read half a second behind the bags it filled, and
--- no bag change follows it.
function BBB:CraftGoodsRead()
    if BBB.FIRST_OPEN == true and view.active then scheduleRefresh() end
end

--- A queued row counts as ready only while its profession is open, and closing one runs no repaint.
--- Read a frame later, once the client has put its window away.
function BBB:OnCraftingProfessionEdge()
    local timer = rawget(_G, "C_Timer")
    local after = type(timer) == "table" and timer.After or nil
    local announce = function() view.announceBadge(BBB) end
    if not callable(after) or not pcall(after, 0, announce) then announce() end
end

--- State, count and hover sentence, or nil. A warn badge counts the tasks that cannot start, an ok
--- badge the crafts the bags cover now.
function view.badgeReading(self)
    local rows = self:CraftQueueRows()
    local state, detail, total = self:CraftQueueState(rows)
    local all, own = self:CraftQueueViewRows(nil, nil, rows or {})
    -- Another player's book over the player's own rows: the same count as the banner's.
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

-- New data under the open section. Unlike `deactivate`, it keeps the selection, the pane and the
-- scroll.
entry.refresh = function()
    return BBB:RefreshCraftingSection()
end

entry.deactivate = function()
    view.active = nil
    -- A press in flight keeps the section listening; `runScheduledRefresh` stops it once the
    -- adapter has answered.
    if not anyPressInFlight() then disarmBagRepaint() end
    -- Dropped, so that a reopened section never shows a pane over a replaced plan. The gather ticks
    -- stay, because they are the player's own word about their bags.
    local sequence = BBB:CraftPlanSequence()
    view.setSelected(BBB, nil, sequence)
    view.setGatherSelected(BBB, nil, sequence)
    -- The hold on a craft nobody saw end stays: it is still unknown when the section reopens.
    said.queue, said.queueLocal, said.recipes = nil, nil, nil
    view.recipesSaid, view.needsSaid = nil, nil
    view.clearArmed, view.askedLine = nil, nil
    chooser.close()
    view.giveBack(BBB)
    clearPane()
    disarmLane(BBB, "queueLocal")
    for _, extra in ipairs(view.extras) do extra.leave(BBB) end
    if view.container ~= nil and callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, view.container)
    end
    return true
end

entry.badge = function()
    -- Listened for only from the first badge read, so a player who never opens the window has no
    -- listener. Through the shared fan-out, because AceEvent keeps one callback per addon and
    -- event.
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

entry.badgeText = function()
    local _, _, text = view.badgeReading(BBB)
    return text
end

BBB._seams.CraftingRenderedTab = function() return view.rendered end
BBB._seams.CraftingColumns = function()
    return { recipes = { unpack(BOM_COLUMNS) }, materials = { unpack(NEED_COLUMNS) } }
end

-- CraftRows.lua and CraftPlan.lua take this table at load (Retail and WoW Forever); the last of
-- them clears it.
if BBB.FIRST_OPEN == true then
    view.repaintSoon = scheduleRefresh
    BBB._craftingShared = view
end

-- At file scope: the window keeps a registration made before it opens.
if callable(UI.RegisterSection) then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end

-- Locking a stack moves nothing in the bags, so the counts and the badge follow the lock's own
-- notice.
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
