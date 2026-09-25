-- Crafting.lua — the in-game crafting section: its shell, its three tabs, and the
-- queue tab that renders the plan's `craft` tasks.
--
-- WHAT THIS FILE IS. Spec 05 section 9.3 gives it one job and no second: it owns
-- the shell's `crafting` section. It reads the plan's `craft` tasks THROUGH the
-- plan choke point, it renders them as a queue, and it opens ONE confirm pane over
-- the row the player selected. It performs NO client action: `CraftAdapter.lua` is
-- a later file registering its own `BBB.ACTION_ADAPTERS` entry, and this file
-- reaches it only through the registry accessors `Actions.lua` publishes. Until it
-- ships, the queue lists its tasks, names why none of them can start, and offers
-- no button — invariant 9's fail-visible rule, not a placeholder.
--
-- The Gather tab (ES-CRAFT-17) and the Materials / local bill-of-materials tab
-- (ES-CRAFT-18) are later blocks in this same file, and both are inside the fence
-- below. The Materials tab is the one surface here that begins somewhere other
-- than the plan: it reads `CraftSchematics.lua`'s own store, so it works on an
-- account with every consent lane off. Its block states why in full.
--
-- ── THE FOUR PROPERTIES THIS FILE EXISTS TO HOLD ────────────────────────────
--
--   1. ONE MONEY REGION, AND IT IS THE SELECTED TASK'S OWN.
--      `Bridge.currentBucket`, `Scanner.openScanPrices`, `HasPrices`,
--      `GetMinBuyout` and `GetMarketValue` appear nowhere in this file and no
--      call here can reach one. docs/workflow-plans-design.md section 4.2 lets an
--      execution surface render the CURRENT VALIDATED TASK's own attributed
--      numbers and nothing else, so:
--        (i)   no row selected ⇒ status, counts and item identity. No money
--              region exists in the tree at all, and the idle section — no plan
--              resident — has none either.
--        (ii)  a row selected ⇒ THAT task's four money leaves, each beside the
--              `srcs[]` legend entry its `source` index resolves to.
--        (iii) no queue-wide money aggregate, ever. The footer counts ROWS.
--      That is why the figures live on ONE confirm pane rather than in the list's
--      columns: a per-row money column over a sorted, searchable list is an
--      item-addressable price view whatever each cell's attribution says, and it
--      is the shape 4.2 forbids. `test_crafting_ui.lua`'s frame walk is the
--      enforcing artifact, and it walks MoneyFrame-shaped regions as well as
--      font strings, because on Classic a money figure is a coin-texture escape
--      rather than a sentence.
--
--   2. EVERY CONFIRM-PANE FIGURE COMES THROUGH `BBB:WorkflowActionTask`.
--      Spec 02's choke is the only reachable path to an `action` block, and its
--      gate 6 is the executable form of workflow-plans-design.md property 1:
--      every money-valued leaf, at any depth, resolves to a legend entry whose
--      name is non-empty and whose `asOf` is a valid safe integer, or the TASK IS
--      BLOCKED rather than rendered without it. A non-`ok` return renders the
--      reason and ZERO figures. `paintPane` below is the single call site, and
--      the suite proves the dependency by stubbing the accessor to refuse and
--      asserting the pane empties.
--
--   3. AN UNREADABLE ROW COSTS ITS OWN ROW. A plan is up to 200 tasks written by
--      a server this client cannot audit. A task whose `action` the choke refuses
--      still becomes a row, carrying its refusal word, because a refusal that
--      hid the task is the silence "fail visibly" exists to prevent; a task of a
--      kind this file does not route is passed over and counted.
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

-- ── The three tabs ──────────────────────────────────────────────────────────
local TABS = { "queue", "gather", "materials" }
BBB.CRAFTING_TABS = TABS

-- One function per tab, each holding its own literal key beside its own literal
-- fallback: the only shape `test_locales.lua`'s scanner reads, and the reason the
-- widget catalog's own vocabularies are written this way. The tab BAR is handed
-- the same (key, fallback) pairs through its spec, so one key carries one word to
-- both the tab and the heading below.
local TAB_TEXT = {
    queue = function() return label("CRAFT_TAB_QUEUE", "Queue") end,
    gather = function() return label("CRAFT_TAB_GATHER", "Gather") end,
    materials = function() return label("CRAFT_TAB_MATERIALS", "Materials") end,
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

-- The row-level vocabulary. Six words, every one reachable: `ready` (the choke
-- armed the row and its materials are carried), `short` (armed, materials are
-- not), `wrong-profession` (armed, but the window it needs is not the open one),
-- `blocked` (the choke refused this row and named a word), `disabled` (the
-- family's own switch is off, so no row can arm), `done` (every craft the task asked
-- for is counted — the plan's receipts or this character's record — so no press is
-- offered over it; the plan still lists it until the next sync drops it).
--
-- `on cooldown` is deliberately NOT here. The `craft` action carries no cooldown
-- field (spec 05 section 5.4) because the server drops a cooldown-blocked entry
-- at solve time, and a client-side cooldown read belongs to the adapter's
-- confirm-time revalidation, not to a queue paint. A status word this surface
-- cannot reach would be a word with no test behind it.
local ROW_STATUS = { "ready", "short", "wrong-profession", "blocked", "disabled", "done" }
BBB.CRAFT_ROW_STATUS = ROW_STATUS

local STATUS_TEXT = {
    ready = function() return label("CRAFT_STATUS_READY", "ready") end,
    ["wrong-profession"] = function()
        return label("CRAFT_STATUS_WRONG_PROFESSION", "wrong profession")
    end,
    blocked = function() return label("CRAFT_STATUS_BLOCKED", "blocked") end,
    disabled = function() return label("CRAFT_STATUS_DISABLED", "disabled") end,
    done = function() return label("CRAFT_STATUS_DONE", "done") end,
}

--- The word a row's Status cell renders. `short` takes the count of reagents this
--- character is short, because "short" alone tells a player nothing they can act
--- on and the number is already computed for the Have-mats cell.
function BBB:CraftRowStatusText(status, short)
    if status == "short" then
        return BBB.FormatLabel("CRAFT_STATUS_SHORT", "short %d", tonumber(short) or 0)
    end
    local entry = type(status) == "string" and STATUS_TEXT[status] or nil
    if not entry then return nil end
    return entry()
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

local function openProfession()
    if not callable(BBB.CraftOpenLine) then return nil end
    local ok, name = pcall(BBB.CraftOpenLine, BBB)
    if not ok then return nil end
    return professionName(name)
end

--- Which profession's window this client currently has open, or nil where no
--- client read answers. Published so the section's banner and the queue's own
--- ordering read one answer rather than two.
function BBB:CraftOpenProfession()
    return openProfession()
end

-- ── The carried container walk ──────────────────────────────────────────────
--
-- One walk per paint. Both container generations, feature-detected in falling
-- order of currency, and the CARRIED bags only: a craft consumes what is in the
-- player's bags, and the bank is a prerequisite the solver already turned into a
-- `move` task.
local MAX_BAG_INDEX = 5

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
    for bag = 0, MAX_BAG_INDEX do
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

--- The Recipe cell's string for one row, walking the ladder. Never `row.title`
--- and never `row.recipeName`: both are server-authored (section 9.3), and the
--- suite asserts neither appears in a rendered cell.
function BBB:CraftRecipeName(row)
    if type(row) ~= "table" then return nil end
    local named = clientRecipeName(row.spellId)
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

local FIELD_TEXT = {
    cost = function() return label("CRAFT_FIELD_COST", "Cost") end,
    revenue = function() return label("CRAFT_FIELD_REVENUE", "Revenue") end,
    cut = function() return label("CRAFT_FIELD_CUT", "AH cut") end,
    margin = function() return label("CRAFT_FIELD_MARGIN", "Margin") end,
    loss = function() return label("CRAFT_FIELD_MARGIN_LOSS", "Margin (loss)") end,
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
    local age = "?"
    if callable(self.ScanAgeText) then
        local ok, text = pcall(self.ScanAgeText, self, entry.asOf)
        if ok and type(text) == "string" then age = text end
    end
    return leaf.copper, BBB.FormatLabel("CRAFT_MONEY_SOURCE", "%s · %s", entry.name, age),
        leaf.copper < 0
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
    return BBB.FormatLabel("CRAFT_FIELD_CUT_RATE", "AH cut · %s%% of revenue",
        ("%.4g"):format(bps / 100))
end

-- ── The section's frames ────────────────────────────────────────────────────
--
-- Handles are kept on the CONTAINER and on the panes (non-underscore keys), which
-- is what makes the whole tree visible to the derived frame walk every price
-- fence in this program runs: a section that kept its regions only in a closure
-- would be invisible to the fence that is meant to read it.
local view = { reveal = {} }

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

-- The columns the queue carries. Header ids come from the widget catalog's shared
-- vocabulary (`UI.ColumnLabel`), never from keys minted here: one Status column
-- reads "Status" in every section, in every language. NO money column.
--
-- A TABLE (spec 2026-09-22 section 2.2): the recipe takes whatever width the other
-- three leave, and everything after it is right-aligned. The two counters are
-- numbers; the Status word follows them right-aligned too, because a list only
-- leaves four pixels between columns and a right-aligned "3/3" beside a
-- left-aligned "ready" read as the one phrase "3/3 ready". The Status cell carries a
-- WORD in every state: a refused row's sentence is the detail pane's to say, and in
-- a 110-px cell it was cut to "this client is not ve…". Each fixed width holds its
-- caption plus the sort arrow's inset at a translation 1.4x as wide ("Have mats"
-- needs 91 there), and its longest word ("wrong profession", 127).
local COLUMNS = {
    { key = "recipe", titleId = "RECIPE", flex = true, min = 140, cell = "text",
        sortable = true },
    { key = "make", titleId = "MAKE", width = 56, cell = "num", justify = "RIGHT",
        priority = 3 },
    { key = "mats", titleId = "HAVE_MATS", width = 92, cell = "text", justify = "RIGHT",
        priority = 2 },
    { key = "status", titleId = "STATUS", width = 130, cell = "text", justify = "RIGHT" },
}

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
local function rowRecord(self, task, carried, open)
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
        need = 0,
        met = 0,
        short = 0,
    }
    if action ~= nil then
        row.qty = tonumber(action.qty)
        -- What the task already has, counted by the adapter that books it — the rule
        -- its condition 14 subtracts. A task with nothing left is DONE, and the paint
        -- offers no press over it rather than one that could only refuse.
        if row.qty ~= nil and callable(self.CraftTaskProgress) then
            local ok, made = pcall(self.CraftTaskProgress, self, task)
            row.done = ok and (tonumber(made) or 0) >= row.qty or false
        end
        row.outputItemId = tonumber(tostring(action.outputItemKey or "")
            :match("^i:(%d+)"))
        row.outputQtyPerCraft = tonumber(action.outputQtyPerCraft)
        local recipe = type(action.recipe) == "table" and action.recipe or nil
        if recipe then
            row.spellId = tonumber(recipe.spellId)
            row.profession = recipe.profession
        end
        row.coverageIncomplete = action.coverageIncomplete == true
        -- The have/need walk. One entry per reagent, counted against the carried
        -- pool, and the totals the Status and Have-mats cells both read.
        local reagents = type(action.reagents) == "table" and action.reagents or {}
        row.reagents = {}
        for i = 1, #reagents do
            local entry = reagents[i]
            if type(entry) == "table" and type(entry.k) == "string" then
                local want = (tonumber(entry.q) or 0) * (row.qty or 1)
                local have = carriedFor(carried, entry.k)
                row.reagents[#row.reagents + 1] = {
                    itemKey = entry.k,
                    itemId = tonumber(entry.k:match("^i:(%d+)")),
                    need = want,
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
                end
            end
        end
    end
    -- The row's own status word, decided here so the cell, the sort and the
    -- badge cannot disagree about it.
    if row.blocked then
        row.status = "blocked"
    elseif row.done then
        row.status = "done"
    elseif open ~= nil and type(row.profession) == "string" and row.profession ~= open then
        row.status = "wrong-profession"
    elseif open == nil then
        row.status = "wrong-profession"
    elseif row.short > 0 then
        row.status = "short"
    else
        row.status = "ready"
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
    local open = openProfession()
    local rows, skipped = {}, 0
    for index = 1, #tasks do
        local task = tasks[index]
        if type(task) ~= "table" or type(task.taskUid) ~= "string" then
            skipped = skipped + 1
        elseif task.kind ~= QUEUE_KIND then
            skipped = skipped + 1
        else
            rows[#rows + 1] = rowRecord(self, task, carried, open)
        end
    end

    -- The grouping, expressed as the order: the open profession first, then the
    -- remaining professions by name, then the plan's own topological
    -- `displayOrder` inside each. `table.sort` is not stable, so the taskUid is
    -- the final tie-break and the order is total.
    table.sort(rows, function(a, b)
        local aOpen = (open ~= nil and a.profession == open) and 0 or 1
        local bOpen = (open ~= nil and b.profession == open) and 0 or 1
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
    local blocked = 0
    for i = 1, total do
        if rows[i].blocked then blocked = blocked + 1 end
    end
    if blocked > 0 then return "blocked", blocked, total end
    return "ready", nil, total
end

--- The sentence a state renders into the section's banner.
function BBB:CraftStateText(state, detail, total)
    if state == "no-plan" then
        return label("CRAFT_STATE_NO_PLAN",
            "no task list is loaded — sync the desktop app and reload.")
    elseif state == "no-tasks" then
        return label("CRAFT_STATE_NO_TASKS", "your task list has no crafts.")
    elseif state == "adapter-off" then
        return label("CRAFT_STATE_ADAPTER_OFF",
            "crafting is switched off in the addon.")
    elseif state == "not-verified" then
        return label("CRAFT_STATE_NOT_VERIFIED",
            "crafting is not confirmed on this game version yet.")
    elseif state == "window-closed" then
        return label("CRAFT_STATE_WINDOW_CLOSED",
            "open a profession window — the addon only sees what the game has shown it.")
    elseif state == "blocked" then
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
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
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
        local cache = self.cache
        cache:InvalidateAll()
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "recipe", owner:CraftRecipeName(row))
            memo(cache, i, "make", row.qty)
            memo(cache, i, "mats", ("%d/%d"):format(row.met, row.need))
            -- The row WORD, even for a refused row: the sentence naming why is the
            -- detail pane's, where it has the width to be read (see COLUMNS).
            memo(cache, i, "status", owner:CraftRowStatusText(row.status, row.short))
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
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
local PANE_MONEY_ROWS = 4
local PANE_REAGENT_ROWS = 6

-- THE PANE IS ONE MEASURED STACK (spec 2026-09-22 section 3.6): the title, the four
-- money rows, the reagents in columns, and the reason sentence, each taking the
-- height it needs and a cleared one taking none. So the pane is exactly as tall as
-- what it says, the list above it keeps the rest, and the press it used to carry in
-- its corner now lives in the queue's action bar below it.
local PANE_PADDING = 8
local PANE_GAP = 2
local PANE_TITLE_HEIGHT = 20
local PANE_MONEY_HEIGHT = 18
local PANE_REAGENT_HEIGHT = 16
-- Wide enough for the longest label the pane writes ("AH cut · 5% of revenue", and
-- "Margin (loss)") at the 1.4x text width a translated client carries.
local PANE_NAME_WIDTH = 190
local PANE_COLUMN_GAP = 8
-- Three reagents to a line wherever the widest of them fits a third of the pane, two
-- where it does not: the 528-px minimum well holds three short names and their
-- counters on one line, which is the line that keeps the queue four rows tall there
-- (spec section 3.6's compact table), and a long or translated name drops the pane
-- to two columns rather than being cut. Six reagents in two columns take three
-- lines, so three lines are built.
local PANE_REAGENT_COLUMNS = 3
local PANE_REAGENT_LINES = 3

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
-- spec section 2.3) plus the two spaces the LINE form this pane renders carries
-- between its three denominations, and never under the 120 it always had.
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
    local inner = (width or 0) - 2 * PANE_PADDING
    local widest = widestReagent(panel, count)
    local columns, columnWidth = 2, 0
    for n = PANE_REAGENT_COLUMNS, 2, -1 do
        columns = n
        columnWidth = math.floor((inner - (n - 1) * PANE_COLUMN_GAP) / n)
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
            local x = ((i - 1) % columns) * (columnWidth + PANE_COLUMN_GAP)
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
    pinAcross(panel, parent, PANE_TITLE_HEIGHT + 2 * PANE_PADDING)
    panel.stack = UI.Stack(panel, {
        padding = PANE_PADDING, gap = PANE_GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } },
    })
    local stack = panel.stack
    if stack == nil then return nil end
    local host = stack:Host()

    -- No point of its own: the stack pins it on both edges, so a long recipe name
    -- truncates at the pane's width instead of running past it.
    panel.title = UI.Label(host, { font = "head", color = "text.hi" })
    stack:Add(panel.title, { height = PANE_TITLE_HEIGHT })

    local valueWidth = paneValueWidth()
    local sourceLeft = PANE_NAME_WIDTH + PANE_COLUMN_GAP + valueWidth + PANE_COLUMN_GAP
    panel.rows = {}
    for i = 1, PANE_MONEY_ROWS do
        local line = UI.Frame(host, { height = PANE_MONEY_HEIGHT })
        local row = { line = line }
        row.name = UI.Label(line, {
            font = "body", color = "text.mid", width = PANE_NAME_WIDTH,
            point = { "LEFT", line, "LEFT", 0, 0 },
        })
        row.value = UI.MoneyText(line, {
            width = valueWidth,
            point = { "LEFT", line, "LEFT", PANE_NAME_WIDTH + PANE_COLUMN_GAP, 0 },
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
        stack:Add(line, { height = PANE_MONEY_HEIGHT })
    end

    panel.reagentLines = {}
    for index = 1, PANE_REAGENT_LINES do
        local line = UI.Frame(host, { height = PANE_REAGENT_HEIGHT })
        panel.reagentLines[index] = line
        panel["reagentLine" .. index] = line
        stack:Add(line, { height = PANE_REAGENT_HEIGHT })
    end
    panel.reagents = {}
    for i = 1, PANE_REAGENT_ROWS do
        -- Parented to the stack's host rather than to a line: which line a reagent
        -- sits on follows the pane's width, and a FontString keeps its parent.
        local reagent = UI.Label(host, { font = "small", color = "text.mid", width = 160 })
        panel.reagents[i] = reagent
        panel["reagent" .. i] = reagent
    end

    -- A wrapping sentence is measured at its width, so it is pinned across the pane
    -- from the start: the stack skips it while it is empty and would otherwise place
    -- it for the first time only after measuring it unwrapped.
    panel.because = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid",
        point = { { "TOPLEFT", host, "TOPLEFT", PANE_PADDING, 0 },
            { "TOPRIGHT", host, "TOPRIGHT", -PANE_PADDING, 0 } } })
    stack:Add(panel.because, { measure = true })

    -- What the queue's stack measures this pane at: its own stack's content.
    function panel:ContentHeight()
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
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        if row.name then row.name:SetUntrusted(nil) end
        if row.value then row.value:SetUntrusted(nil) end
        if row.source then row.source:SetUntrusted(nil) end
        setShown(row.line, false)
    end
    for i = 1, #panel.reagents do
        if panel.reagents[i] then panel.reagents[i]:SetUntrusted(nil) end
    end
    panel._reagentCount = 0
    layoutReagents(panel, 0)
    if panel.because then panel.because:SetUntrusted(nil) end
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
        if copper ~= nil and slot < PANE_MONEY_ROWS then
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
    for i = 1, PANE_REAGENT_ROWS do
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
                "some of these materials sit where we have not looked."))
        elseif row.status == "wrong-profession" then
            panel.because:SetUntrusted(self:CraftRowStatusText("wrong-profession"))
        elseif row.status == "short" then
            panel.because:SetUntrusted(self:CraftRowStatusText("short", row.short))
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
    { key = "status", titleId = "STATUS", width = 90, cell = "text", justify = "RIGHT" },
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
        return label("CRAFT_GATHER_NO_SELECTION", "select a row to tick it off.")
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
        return label("CRAFT_GATHER_NO_TASKS", "your task list has nothing to gather.")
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
        return self:CraftRowStatusText("blocked")
    elseif row.status == "done" then
        return label("CRAFT_GATHER_STATUS_DONE", "done")
    end
    local short = (tonumber(row.need) or 0) - (tonumber(row.have) or 0)
    if short < 0 then short = 0 end
    return BBB.FormatLabel("CRAFT_GATHER_STATUS_SHORT", "short %d", short)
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

local function recordGatherProgress(self, snapshot, rows)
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
            -- `unknown` is the honest word while the need is unmet — the outcome
            -- is not settled — and `confirmed` is what a row that closed reports.
            local result = row.done and "confirmed" or "unknown"
            -- NOTHING HAPPENED IS NOT PROGRESS: a row first seen at zero and not
            -- ticked has no observation to carry, and a receipt per gather task
            -- per plan saying "you have none" would spend the queue on silence.
            local worth = state ~= nil or qty > 0 or row.done == true
            -- The OBSERVATION changed when either half of it did: the count the
            -- bags answer, or whether that count settles the row. A paint that
            -- moved neither writes nothing, which is what keeps a list the player
            -- is scrolling from minting a receipt per frame.
            if worth and (state == nil or state.qty ~= qty or state.result ~= result) then
                if emitReceipt(self, "action_result_observed", {
                    planSequence = snapshot.planSequence,
                    deviceRef = snapshot.deviceRef,
                    taskUid = row.taskUid,
                    taskRevision = row.revision,
                    payload = { result = result, progress = { qty = qty } },
                }) then
                    emitted = emitted + 1
                end
                state = state or {}
                state.qty, state.result = qty, result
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
local function makeGatherProvider()
    local provider = {
        columns = GATHER_COLUMNS,
        cache = UI.RowCache(GATHER_COLUMNS),
        rows = {},
        index = {},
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
            if cell ~= nil then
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
        local cache = self.cache
        cache:InvalidateAll()
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "item", owner:CraftGatherItemName(row))
            memo(cache, i, "progress", owner:CraftGatherCounterText(row.have, row.need))
            memo(cache, i, "via", owner:CraftGatherViaText(row))
            memo(cache, i, "note", row.note)
            memo(cache, i, "status", owner:CraftGatherStatusText(row))
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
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
local function paintGatherTick(self, rows, selected)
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
        button:SetReason("CRAFT_GATHER_NO_SELECTION", "select a row to tick it off.")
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
    if view.gatherReason ~= nil then view.gatherReason:SetUntrusted(because) end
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

-- ── The Materials tab: the local bill of materials ──────────────────────────
--
-- Spec 05 section 9.3's third tab, and the only surface in this section that
-- begins somewhere other than the plan. The queue and the Gather tab both open by
-- asking the plan choke for a resident plan and paint a banner when there is none;
-- this one opens at `CraftSchematics.lua`'s own store — the account-wide bill of
-- materials the CLIENT published while a profession window was open — plus the
-- live enumeration of the window that is open right now.
--
-- WHY THAT MATTERS RATHER THAN BEING A DETAIL. A materials view that needed an
-- upload collector — `Professions.lua`, `Locations.lua`, `Inventory.lua` — would be
-- the blank well the owner rejected for every player who has not consented to a
-- lane, not synced a plan, or not reloaded since the desktop last wrote one.
-- `CraftSchematics.lua` is in every TOC precisely so this view is on every flavor.
--
-- ── THE FOUR PROPERTIES ─────────────────────────────────────────────────────
--
--   1. NO MONEY, AND NOT BY A CLEARING PASS. The tab declares no money column id
--      and no `money` cell kind, builds no `UI.MoneyText`, and its row record
--      carries no money key — the same shape argument the Gather tab makes.
--      docs/workflow-plans-design.md section 4.2 governs a surface that renders a
--      task's numbers; this one renders a COUNT of items the player is holding
--      against a count the client itself published, and no figure of any kind.
--
--   2. READINESS IS COUNTED AGAINST THE CARRIED POOL, AND STORED STOCK IS A
--      PREREQUISITE ROW. Spec 05 section 6.5 step 10: a craft consumes what is in
--      the player's bags, so that is the only pool `have` may count. The same
--      character's bank becomes a `withdraw` row naming the location, and another
--      character's stock a `retrieve` row naming the holder — display rows, both
--      of them, because delta requests R1/R2 to the logistics lane are not in this
--      wave and a row that pretended to move something would be a button with no
--      call behind it.
--
--   3. THE EMPTY STATE IS A SENTENCE. The client publishes no recipe list at all
--      until a profession window has been opened once, so a first-run player is
--      told the one thing they can act on rather than shown an empty well.
--
--   4. "SHOP THIS" IS NAVIGATION AND NOTHING ELSE. It switches the shell to the
--      Shopping section and selects that item's `buy` task. It issues no
--      auction-house query, creates no task and spends no hardware event: spec 05
--      section 9.3 reconciles the wireframe's `[ send to list ]` in the one
--      direction this client has a channel for.
--
-- WHY THIS TAB IS READ ONLY WHILE IT IS ON SCREEN. The other two are read on every
-- paint because both owe receipt evidence — an observation that happened only
-- while a particular tab was open would be evidence about which tab the player was
-- looking at. This one emits NOTHING, so a store walk behind a tab nobody is
-- looking at is pure cost.

-- Two states, and neither is a blank well.
local BOM_STATES = { "no-recipes", "listing" }
BBB.CRAFT_BOM_STATES = BOM_STATES

-- Header ids come from the widget catalog's shared vocabulary, never from keys
-- minted here. NO money column, and no `money` cell kind anywhere in the set.
--
-- A TABLE (spec 2026-09-22 section 2.2): the recipe names the row and takes the
-- width the others leave; the shortfall ("short 3 × Mycobloom, 1 × Crystal Vial",
-- 276 px at a translation 1.4x as wide) holds a fixed 280 after it; the two counters
-- come last, right-aligned, so no right-aligned number sits directly before a
-- left-aligned word. A narrow window gives up the counters before either text —
-- the made count first — because the shortfall already says "ready" or what is
-- missing, and the detail pane under the list spells out every material.
local BOM_COLUMNS = {
    { key = "recipe", titleId = "RECIPE", flex = true, min = 200, cell = "text",
        sortable = true },
    { key = "short", titleId = "BECAUSE", width = 280, cell = "text" },
    { key = "makes", titleId = "MAKE", width = 56, cell = "num", justify = "RIGHT",
        priority = 3 },
    { key = "mats", titleId = "HAVE_MATS", width = 92, cell = "text", justify = "RIGHT",
        priority = 2 },
}
BBB.CRAFT_BOM_COLUMNS = BOM_COLUMNS

-- The hand-off's two captions. BOTH spellings are needed and neither is
-- redundant, for the reason the Gather tab's pair states beside it: the widget
-- resolves a (key, fallback) pair at call time and `test_locales.lua`'s scanner
-- reads resolver ARGUMENTS only, so a key with only the setter spelling would ship
-- orphaned with its fallback never compared against the shipped value.
local BOM_CAPTION = {
    SHOP = function() return label("CRAFT_BOM_SHOP", "Shop this") end,
    NONE = function()
        return label("CRAFT_BOM_SHOP_NONE",
            "select a recipe that is short something on your shopping list.")
    end,
    -- The local craft lane's own three. The stepper's two glyphs are captions like
    -- any other rather than literals in the frame builder, for the reason the pair
    -- above states: a key with only the setter spelling ships orphaned.
    QTY_LESS = function() return label("CRAFT_BOM_QTY_LESS", "−") end,
    QTY_MORE = function() return label("CRAFT_BOM_QTY_MORE", "+") end,
    CRAFT_NONE = function()
        return label("CRAFT_BOM_CRAFT_NONE",
            "select a recipe the game listed the materials for.")
    end,
}

--- The caption a control on the Materials tab carries, or nil for an id this
--- build does not ship. nil rather than the id, for the reason `UI.ColumnLabel`
--- gives.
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
local BOM_WITHDRAW_LOCATIONS = { bank = true, reagent_bank = true, mail = true }
local BOM_SHARED_LOCATIONS = { warband_bank = true, guild_bank = true }
local BOM_RETRIEVE_LOCATIONS = {
    bags = true, bank = true, reagent_bank = true, mail = true,
}

-- The two coverage verdicts that may carry rows at all. A `not_observed`,
-- `unsupported` or `disabled` block holds no reading, and treating its empty row
-- list as "you have none there" is the inverted claim Wave 3's four-valued
-- coverage exists to prevent.
local BOM_OBSERVING = { observed = true, partial = true }

local BOM_LOCATION_TEXT = {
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
local BOM_DETAIL_ROWS = 8
local BOM_MAX_PREREQ_ROWS = 6

-- ── The live window ─────────────────────────────────────────────────────────
--
-- ONE walk per profession WINDOW, never per paint. The client republishes the
-- same list for as long as one window is open, and `CaptureCraftSchematics`
-- carries its own ceiling (`PROFESSIONS_MAX_IDS_SCANNED_PER_LINE`) rather than one
-- minted here — so the memo below bounds how OFTEN the walk runs and the capture
-- bounds how far it goes.
--
-- AND ONE BOUNDED WINDOW PER FRAME. The walk used to take the whole list in the
-- paint that first showed the tab: up to four thousand rows at five client calls
-- and two per reagent each, in one frame. `Professions.lua` pages this same reader
-- under a per-turn budget for exactly that reason, and this walk takes the same
-- budget (`PROFESSIONS_ROWS_PER_TICK` rows a read): the paint reads the first
-- window, each following frame reads the next through a zero-delay timer — a
-- READ, which is all a timer may pace — and the section repaints once, when the
-- walk ends. A client with no timer finishes the walk on later paints instead.
--
-- The rows are kept after the window closes, deliberately: the empty state's own
-- sentence says the client shows us its list once, and a view that forgot the
-- moment the player shut the window would contradict it. `epoch` names one walk,
-- so a continuation scheduled for a window the player has since left does nothing.
local bomLive = { line = nil, rows = nil, cursor = 1, done = false, pending = false,
    epoch = 0 }

local function rowsPerRead()
    local n = tonumber(BBB.StoredBound(BBB.PROFESSIONS_ROWS_PER_TICK, 10))
    if not n or n ~= n or n < 1 or n == math.huge then return 10 end
    return math.floor(n)
end

-- How many of the window's indexes one read accounted for: the rows it produced plus
-- the four kinds of index the walk visits and cannot turn into one. The reader
-- partitions its window that way (see `CaptureCraftSchematics`), so the next read
-- starts exactly where this one stopped.
local function coveredRows(result)
    local skipped = type(result.skipped) == "table" and result.skipped or {}
    return (tonumber(result.read) or 0) + (tonumber(skipped.header) or 0)
        + (tonumber(skipped.unlearnt) or 0) + (tonumber(skipped.unreadableLearned) or 0)
        + (tonumber(skipped.unreadable) or 0)
end

-- The write lane addresses a legacy list by INDEX, and this walk is the only place
-- in the addon that reads the client's own list POSITIONS: the packed schematic
-- store deliberately holds none (spec 05 §5.2's ASCII key grammar). So the seats it
-- saw are handed to `CraftAdapter.lua` here rather than left for a click to
-- re-derive from row one — which is what it was doing, addressing nothing past the
-- rescan window around the first row (PR #430 finding BBB-430-05).
--
-- Feature-detected and pcall'd like every other cross-module reach in this file: a
-- build whose adapter did not load still gets its bill of materials.
local function rememberBomSeats(self, rows)
    if not callable(self.CraftRememberIndex) then return 0 end
    local seeded = 0
    for position = 1, #rows do
        local row = rows[position]
        local index = type(row) == "table" and tonumber(row.index) or nil
        local spellId = type(row) == "table" and tonumber(row.recipeID) or nil
        local itemId = type(row) == "table" and tonumber(row.resultItemId) or nil
        if index ~= nil and (spellId ~= nil or itemId ~= nil) then
            local ok, stored = pcall(self.CraftRememberIndex, self, spellId, itemId,
                index)
            if ok and stored then seeded = seeded + 1 end
        end
    end
    return seeded
end

-- One window of the open list, appended to the walk and its seats handed over.
local function readBomWindow(self)
    if not callable(self.CaptureCraftSchematics) then
        bomLive.done = true
        return
    end
    local window = rowsPerRead()
    local read, result = pcall(self.CaptureCraftSchematics, self,
        { limit = window, startIndex = bomLive.cursor })
    if not read or type(result) ~= "table" or type(result.rows) ~= "table" then
        bomLive.done = true
        return
    end
    bomLive.rows = bomLive.rows or {}
    for index = 1, #result.rows do bomLive.rows[#bomLive.rows + 1] = result.rows[index] end
    rememberBomSeats(self, result.rows)
    local covered = coveredRows(result)
    bomLive.cursor = bomLive.cursor + covered
    -- A window that covered fewer indexes than it asked for is the end of the list.
    if covered < window then bomLive.done = true end
end

-- The rest of the walk, one window per frame, and ONE repaint when it ends. Nothing
-- here reaches a craft: it reads the client's list and redraws the tab.
local function continueBomLive(self)
    if bomLive.done or bomLive.pending then return end
    local timer = rawget(_G, "C_Timer")
    local after = type(timer) == "table" and timer.After or nil
    if not callable(after) then return end
    local epoch = bomLive.epoch
    bomLive.pending = true
    local scheduled = pcall(after, 0, function()
        if bomLive.epoch ~= epoch then return end
        bomLive.pending = false
        readBomWindow(self)
        if not bomLive.done then return continueBomLive(self) end
        if sectionVisible() and view.tab == "materials" then pcall(repaintQueue, self) end
    end)
    if not scheduled then bomLive.pending = false end
end

local function ensureBomLive(self)
    if not callable(self.CraftReadFamily) then return bomLive.rows end
    local ok, family = pcall(self.CraftReadFamily, self)
    if not ok or family == nil or family == "none" then return bomLive.rows end
    -- Keyed by the OPEN LINE, so switching from Alchemy to Tailoring re-reads and
    -- scrolling the same window does not. A client that answers a live family and
    -- no line name still gets one walk, keyed by the family.
    local line = openProfession() or family
    if bomLive.line ~= line then
        bomLive.line, bomLive.rows = line, {}
        bomLive.cursor, bomLive.done, bomLive.pending = 1, false, false
        bomLive.epoch = bomLive.epoch + 1
    end
    if not bomLive.done and not bomLive.pending then
        readBomWindow(self)
        continueBomLive(self)
    end
    return bomLive.rows
end

-- ── One row ─────────────────────────────────────────────────────────────────

--- One bill-of-materials row, with NO money key at all: property 1 is a fact
--- about this table's SHAPE, so a row cannot render a figure it was never handed.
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
            for tier = 1, #alternatives do
                local other = tonumber(alternatives[tier])
                if other ~= nil then
                    have = have + carriedFor(carried, ("i:%d"):format(other))
                end
            end
            local missing = qty - have
            if missing < 0 then missing = 0 end
            row.reagents[#row.reagents + 1] = {
                itemKey = itemKey, itemId = itemId, need = qty, have = have,
                missing = missing, name = professionName(entry.name),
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

-- Every recipe this account's own client has shown us, in a total order.
--
-- The STORE is the durable half — bounded by `PROFESSIONS_MAX_OBSERVED_SCHEMATICS`
-- and written by whichever character last swept — and the LIVE window is the
-- fresh half. The live reading wins on a key collision for two reasons: it is
-- newer, and it carries the client's own recipe NAME, which the packed store
-- deliberately does not (spec 05 section 5.2: a localized name does not fit an
-- ASCII key). It also carries the rows the store may not hold at all — the
-- name-tier rows and the separate Craft API's target-bound entries — which is the
-- half that makes this view work on a client with an enchanting window open.
--
-- `carried` is a `BBB:CraftCarried()` reading; the walk happens here when it is
-- absent.
function BBB:CraftBomRows(carried)
    if type(carried) ~= "table" then carried = self:CraftCarried() end
    local held, fresh, order = {}, {}, {}
    if callable(self.CraftSchematicStore) then
        local ok, store = pcall(self.CraftSchematicStore, self)
        if ok and type(store) == "table" and type(store.rows) == "table" then
            for key, decoded in pairs(store.rows) do
                if type(key) == "string" and type(decoded) == "table" then
                    held[key] = decoded
                    order[#order + 1] = key
                end
            end
        end
    end
    local live = ensureBomLive(self)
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
        local row = nil
        if fresh[key] ~= nil then
            row = bomRecord(key, fresh[key], carried, bomLive.line)
        end
        -- The STORE is the fallback, not the loser. A live row the client answered
        -- with names and no item ids — a reagent link that did not resolve — is
        -- uncountable, and a stored row under the same key was countable when it
        -- was written. So the stored materials stand and the live NAME rides on
        -- them, rather than a fresher reading downgrading a row that worked.
        if held[key] ~= nil and (row == nil or not row.readable) then
            local stored = bomRecord(key, held[key], carried, nil)
            if stored.readable or row == nil then
                if row ~= nil then
                    -- The live reading's IDENTITY rides across too, not only its
                    -- name: this row IS in the window the player has open, and the
                    -- local lane's own condition re-reads it there.
                    stored.clientName = row.clientName
                    stored.line, stored.index = row.line, row.index
                    stored.family = row.family
                end
                row = stored
            end
        end
        if row ~= nil then rows[#rows + 1] = row end
        held[key], fresh[key] = nil, nil
    end
    -- `pairs` over the store answers in no order at all, so the sort has to be
    -- TOTAL or the list reshuffles itself between two paints of the same data.
    -- What the player wants first is what they can make now, then what is closest
    -- to it; the key is unique, so it is the final tie-break and the order is
    -- total.
    table.sort(rows, function(a, b)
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
        return label("CRAFT_BOM_EMPTY",
            "open a profession window once — the addon only sees what the game has shown it.")
    elseif state == "listing" then
        return BBB.FormatLabel("CRAFT_BOM_LISTING",
            "%d recipes seen in your profession windows.", tonumber(total) or 0)
    end
    return nil
end

--- The counts while the Materials tab is on screen, on the title row: never money.
function BBB:CraftBomFooterText(total, makeable)
    return BBB.FormatLabel("CRAFT_BOM_FOOTER", "%d recipes · %d you can make",
        tonumber(total) or 0, tonumber(makeable) or 0)
end

--- A material's rendered name: the client's own word for it where the live
--- window answered one, and the item-cache ladder behind that.
function BBB:CraftBomReagentName(entry)
    if type(entry) ~= "table" then return "" end
    local named = professionName(entry.name)
    if named then return named end
    return self:CraftReagentName(entry)
end

--- The Recipe cell's string. The client's OWN recipe name where the live window
--- answered one, then the queue's ladder — never a server string, because this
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
    return BBB.FormatLabel("CRAFT_BOM_SHORT", "short %s", table.concat(parts, ", "))
end

-- ── The prerequisite rows ───────────────────────────────────────────────────

--- What one location block observed of each wanted item id, as `{[itemId] = qty}`.
--- A block with a non-observing verdict answers nothing at all rather than zero.
local function bomBlockQty(block, wanted, into)
    if type(block) ~= "table" or not BOM_OBSERVING[block.cov] then return false end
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
--- selected recipe.
---
--- Read from `Locations.lua`'s own SavedVariables record, which is why this
--- degrades to an empty answer rather than to a wrong one on a client with no
--- character lane (plain Era, Hardcore) and on an account that has never
--- consented to the characters lane. An absent reading is not a claim that
--- the player owns none.
local function bomPositions(self, wanted)
    local found = {}
    if not callable(self.GlobalTable) then return found end
    local ok, stored = pcall(self.GlobalTable, self, "locations")
    if not ok or type(stored) ~= "table" then return found end

    local own = nil
    if callable(self.GetCharacterKey) then
        local read, key = pcall(self.GetCharacterKey, self)
        if read then own = key end
    end

    local function add(itemId, entry)
        local list = found[itemId]
        if list == nil then
            list = {}
            found[itemId] = list
        end
        list[#list + 1] = entry
    end

    -- ONE account-wide store per location, whoever looked at it. The largest
    -- reading is the most recently complete one; summing two characters' readings
    -- of one bank would invent stock.
    local shared = {}
    for key, record in pairs(stored) do
        if type(record) == "table" and type(record.blocks) == "table" then
            local identity = type(record.identity) == "table" and record.identity or {}
            local holder = professionName(identity.name)
            local mine = own ~= nil and key == own
            for _, block in ipairs(record.blocks) do
                local where = type(block) == "table" and block.loc or nil
                local eligible = BOM_SHARED_LOCATIONS[where]
                    or (mine and BOM_WITHDRAW_LOCATIONS[where])
                    or (not mine and holder ~= nil and BOM_RETRIEVE_LOCATIONS[where])
                if eligible then
                    local seen = {}
                    bomBlockQty(block, wanted, seen)
                    for itemId, qty in pairs(seen) do
                        if qty > 0 then
                            if BOM_SHARED_LOCATIONS[where] then
                                local held = shared[where]
                                if held == nil then
                                    held = {}
                                    shared[where] = held
                                end
                                if (held[itemId] or 0) < qty then held[itemId] = qty end
                            elseif mine then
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
    for where, held in pairs(shared) do
        for itemId, qty in pairs(held) do
            add(itemId, { kind = "withdraw", location = where, qty = qty })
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
        for index = #list, BOM_MAX_PREREQ_ROWS + 1, -1 do list[index] = nil end
    end
    return found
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
    local resolver = BOM_LOCATION_TEXT[entry.location]
    local where = resolver and resolver() or nil
    if where == nil then return nil end
    if entry.kind == "retrieve" then
        return BBB.FormatLabel("CRAFT_BOM_RETRIEVE", "retrieve %d from %s's %s",
            tonumber(entry.qty) or 0, tostring(entry.holder), where)
    end
    return BBB.FormatLabel("CRAFT_BOM_WITHDRAW", "withdraw %d from your %s",
        tonumber(entry.qty) or 0, where)
end

--- The detail pane's lines for one row: every material with its live counter, and
--- under each one that is short, where else this account is holding it.
function BBB:CraftBomDetailLines(row)
    local lines = {}
    if type(row) ~= "table" then return lines end
    if not row.readable then
        lines[1] = label("CRAFT_BOM_MATS_UNREADABLE",
            "the game did not list what this takes.")
        return lines
    end
    -- ONE walk of the location store for the whole pane: every short material is
    -- asked for at once, rather than the store being re-walked per reagent.
    local wanted, short = {}, false
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if entry.missing > 0 then
            wanted[entry.itemId] = true
            short = true
        end
    end
    local positions = short and bomPositions(self, wanted) or {}

    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        lines[#lines + 1] = BBB.FormatLabel("CRAFT_REAGENT_LINE", "%s  %d / %d",
            self:CraftBomReagentName(entry), entry.have, entry.need)
        if entry.missing > 0 then
            for _, prereq in ipairs(positions[entry.itemId] or {}) do
                local text = self:CraftBomPrereqText(prereq)
                if text ~= nil then lines[#lines + 1] = text end
            end
        end
    end
    return lines
end

-- ── The selection and the hand-off ──────────────────────────────────────────
--
-- Session-local and NOT keyed by a plan sequence, unlike the queue's and the
-- Gather tab's: this tab has no plan to be swept by, and its key is a schematic
-- key that outlives every plan the account will ever load.
local bomSelection = { key = nil }

-- ── The local craft lane's quantity ─────────────────────────────────────────
--
-- One number and the ceiling it is clamped against, both session-local and both
-- reset on every selection change: a stepper left at twelve from a recipe the
-- player has a bag of materials for would offer a batch condition 9 refuses the
-- moment it lands on one they are short of.
--
-- The CEILING is re-derived on the paint that follows a selection rather than read
-- here, because deriving it takes the row and this file's rule is one walk of the
-- store per paint (`bomSelectedRow`'s own comment): a setter that walked two
-- thousand recipes per button press would spend the walk on every step of a
-- stepper the player is holding down.
local bomCraft = { qty = 1, ceiling = 1 }

function BBB:CraftBomSelected() return bomSelection.key end

function BBB:SetCraftBomSelected(key)
    if bomSelection.key ~= key then bomCraft.qty, bomCraft.ceiling = 1, 1 end
    bomSelection.key = key
    return true
end

--- How many casts the CARRIED pool allows for `row`, floored at one.
---
--- Bounded by the player's own bags rather than by a number minted here: spec 05
--- §6.5 step 10 makes the carried pool the only one a craft consumes, so a stepper
--- that went past it would be an affordance for a batch this lane refuses.
function BBB:CraftBomQtyCeiling(row)
    if type(row) ~= "table" then return 1 end
    local makes = tonumber(row.makes)
    if makes == nil or makes ~= makes or makes < 1 then return 1 end
    return math.floor(makes)
end

--- The quantity the local lane will ask for.
function BBB:CraftBomQty() return bomCraft.qty end

--- Set it, clamped to one and to the selected row's ceiling. Answers the value that
--- actually stands, so a caller renders what the surface holds rather than what it
--- asked for.
function BBB:SetCraftBomQty(value)
    local wanted = tonumber(value)
    if wanted == nil or wanted ~= wanted then return bomCraft.qty end
    wanted = math.floor(wanted)
    if wanted < 1 then wanted = 1 end
    if wanted > bomCraft.ceiling then wanted = bomCraft.ceiling end
    bomCraft.qty = wanted
    return bomCraft.qty
end

--- Step it by `delta`, through the same clamp.
function BBB:StepCraftBomQty(delta)
    return self:SetCraftBomQty(bomCraft.qty + (tonumber(delta) or 0))
end

--- What ONE press actually makes, said out loud whenever the ceiling is below what
--- the player asked for.
---
--- `BBB.CRAFT_MAX_CASTS_PER_CONFIRM` bounds a CONFIRMATION and nothing chains
--- (spec 05 §9.6 step 8), so a stepper reading twelve over a button that makes one
--- would be the surface lying about what the click does. The queue's Make column
--- carries the same sentence for the same reason.
function BBB:CraftBomCastText(row, qty)
    local wanted = tonumber(qty) or bomCraft.qty
    if wanted < 1 then wanted = 1 end
    local ceiling = tonumber(BBB.CRAFT_MAX_CASTS_PER_CONFIRM) or 1
    if ceiling < 1 then ceiling = 1 end
    if wanted <= ceiling then
        return BBB.FormatLabel("CRAFT_BOM_MAKE", "make %d", math.floor(wanted))
    end
    return BBB.FormatLabel("CRAFT_BOM_MAKE_CAPPED",
        "make %d · this click makes %d", math.floor(wanted), math.floor(ceiling))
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
-- row's IDENTITY (spec 05 §9.6's condition for this lane).
--
-- `row` is a `BBB:CraftBomRows()` row; `qty` defaults to the stepper's own value.
function BBB:CraftBomLocalRequest(row, qty)
    if type(row) ~= "table" or not row.readable then return nil end
    if type(row.reagents) ~= "table" or #row.reagents == 0 then return nil end
    local reagents = {}
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if type(entry) ~= "table" or type(entry.itemKey) ~= "string" then return nil end
        reagents[index] = { k = entry.itemKey, q = entry.need }
    end
    return {
        key = row.key,
        spellId = row.spellId,
        itemId = row.outputItemId,
        index = row.index,
        profession = row.line,
        recipeName = self:CraftBomRecipeName(row),
        outputQtyPerCraft = tonumber(row.outputQty) or 1,
        reagents = reagents,
        qty = tonumber(qty) or bomCraft.qty,
    }
end

--- Select (or deselect, with nil) a materials row, and repaint.
function BBB:SelectCraftBomRow(key)
    self:SetCraftBomSelected(key)
    if not view.fromList then view.reveal.materials = true end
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

-- Whether the hand-off has somewhere to go: a selected row that is short
-- something, and a shopping list with at least one buy task this character may
-- work.
--
-- DELIBERATELY WEAKER THAN THE TARGET BELOW, and the difference is a client fact
-- rather than a shortcut. A `buy` task's own item key lives in its `action`
-- block, and spec 02's choke refuses that block with `house_closed` while the
-- auction house is shut (gate 5) — so on a client at a forge, nothing here can
-- say WHICH task addresses this reagent, and the shipped shopping list is
-- item-blind there for the same reason. Arming on the target alone would grey the
-- one affordance that is pure navigation exactly where a crafter stands.
--
-- `rows` is the caller's own `BBB:CraftBomRows()` reading, or nil to walk for one;
-- the answer is whether the hand-off is armable.
function BBB:CraftBomShopArmable(rows)
    local row = bomSelectedRow(self, rows)
    if row == nil or row.short == 0 then return false end
    if not callable(self.ShoppingTasks) then return false end
    local ok, tasks = pcall(self.ShoppingTasks, self)
    return ok and type(tasks) == "table" and #tasks > 0
end

-- The buy task the selected row's first purchasable deficit resolves to, or nil
-- where this client cannot say (see above).
--
-- ONE action-block read per BUY TASK, never per material: the list is the
-- account's own shopping list and a deficit walk that re-read it per reagent
-- would be quadratic on the one press this surface has. The block is read for its
-- `itemKey` and for nothing else — the same door the queue's rows go through,
-- and the money leaves beside it are never touched.
--
-- `rows` is the caller's own `BBB:CraftBomRows()` reading, or nil to walk for one;
-- the answer is that task's uid and the item id it addresses, or neither.
function BBB:CraftBomShopTarget(rows)
    local row = bomSelectedRow(self, rows)
    if row == nil then return nil end
    if not callable(self.ShoppingTasks) or not callable(self.ShoppingAction) then
        return nil
    end
    local ok, tasks = pcall(self.ShoppingTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    local byItem = {}
    for index = 1, #tasks do
        local task = tasks[index]
        local uid = type(task) == "table" and task.taskUid or nil
        if type(uid) == "string" then
            local read, action = pcall(self.ShoppingAction, self, uid)
            if read and type(action) == "table" then
                local itemId = tonumber(tostring(action.itemKey or ""):match("^i:(%d+)"))
                if itemId and byItem[itemId] == nil then byItem[itemId] = uid end
            end
        end
    end
    for index = 1, #row.reagents do
        local entry = row.reagents[index]
        if entry.missing > 0 and byItem[entry.itemId] ~= nil then
            return byItem[entry.itemId], entry.itemId
        end
    end
    return nil
end

--- The deficit hand-off. NAVIGATION, and the whole of what it does: it switches
--- the shell to the Shopping section, and selects that item's `buy` task where
--- this client can name it. It issues no query, creates no task, mints no receipt
--- and spends no hardware event — spec 05 section 9.3 reconciles spec 01's
--- `[ send to list ]` in the one direction this client has a channel for, and
--- delta request S1 is the other.
---
--- The unselected landing is not silence: the destination is the shopping list
--- itself, which carries its own state for a client whose auction house is shut —
--- the same state its own rows are already in there.
function BBB:CraftBomShopThis()
    -- ONE reading, shared by the two questions this press asks of it.
    local rows = self:CraftBomRows()
    if not self:CraftBomShopArmable(rows) then return false end
    local navigated = false
    if callable(UI.WindowFrame) then
        local ok, win = pcall(UI.WindowFrame)
        -- `true` records it as the player's own navigation, because it is one: the
        -- same call the sidebar row makes when they click Shopping themselves.
        if ok and type(win) == "table" and callable(win.Select) then
            local selected = select(2, pcall(win.Select, win, "shopping", true))
            navigated = selected == "shopping"
        end
    end
    local uid = self:CraftBomShopTarget(rows)
    if uid ~= nil and callable(self.ShoppingSelect) then
        pcall(self.ShoppingSelect, self, uid)
    end
    return navigated
end

--- The state the Materials tab last painted, or nil where it has never been
--- opened.
function BBB:CraftBomRenderedState() return view.bomState end

-- ── The Materials tab's provider ────────────────────────────────────────────
--
-- The same contract the other two providers hold: it OWNS the rows, memoizes every
-- display string when the rows change, and its `bind` only reads and writes.
local function makeBomProvider()
    local provider = {
        columns = BOM_COLUMNS,
        cache = UI.RowCache(BOM_COLUMNS),
        rows = {},
        index = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        for c = 1, #BOM_COLUMNS do
            local key = BOM_COLUMNS[c].key
            local cell = cells[key]
            if cell ~= nil then
                if BOM_COLUMNS[c].cell == "num" then
                    cell:SetNumber(cache:Get(id, key))
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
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

    function provider:Fill(rows, owner)
        self.rows = rows or {}
        local cache = self.cache
        cache:InvalidateAll()
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "recipe", owner:CraftBomRecipeName(row))
            memo(cache, i, "makes", row.makes)
            memo(cache, i, "mats", owner:CraftBomMatsText(row))
            memo(cache, i, "short", owner:CraftBomShortText(row))
            self.index[i] = i
        end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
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

-- ── The Materials tab's detail pane ─────────────────────────────────────────
--
-- Every region is CLEARED on deselection rather than left standing, for the reason
-- the confirm pane states: the frame walk reads a region's text whether it is
-- shown or not, and a hidden region still holding a line is a line this surface is
-- still rendering. There is no money region here to clear — there is none to
-- build — and the clearing pass exists so a stale MATERIAL cannot outlive its row.
-- The detail's own metrics. Its lines are CAPPED by the height the tab has (spec
-- section 3.6: "detail (fill 50%, <= 8 lines)"): at the 720x440 minimum a recipe
-- with eight lines of prerequisites would otherwise leave its list no row at all.
local BOM_TITLE_HEIGHT = 20
local BOM_LINE_HEIGHT = 16
local BOM_STEPPER_HEIGHT = 24

-- How many detail lines the tab can give the pane: half its height, less the title,
-- the stepper and the padding, never more than the pane builds and never none.
local function bomLineCap(pane)
    local height = pane and callable(pane.Height) and pane:Height() or nil
    if type(height) ~= "number" or height <= 0 then return BOM_DETAIL_ROWS end
    local fixed = BOM_TITLE_HEIGHT + BOM_STEPPER_HEIGHT + 2 * PANE_PADDING + 2 * PANE_GAP
    local cap = math.floor((height / 2 - fixed) / (BOM_LINE_HEIGHT + PANE_GAP))
    if cap < 1 then cap = 1 end
    if cap > BOM_DETAIL_ROWS then cap = BOM_DETAIL_ROWS end
    return cap
end

local function buildBomDetail(parent)
    local panel = UI.Panel(parent, {})
    if panel == nil then return nil end
    pinAcross(panel, parent, BOM_TITLE_HEIGHT + 2 * PANE_PADDING)
    panel.stack = UI.Stack(panel, {
        padding = PANE_PADDING, gap = PANE_GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } },
    })
    local stack = panel.stack
    if stack == nil then return nil end
    local host = stack:Host()
    panel.title = UI.Label(host, { font = "head", color = "text.hi" })
    stack:Add(panel.title, { height = BOM_TITLE_HEIGHT })
    panel.lines = {}
    for index = 1, BOM_DETAIL_ROWS do
        -- Measured: a cleared line takes no space, so a two-material recipe is a
        -- two-line pane.
        local line = UI.Label(host, { font = "small", color = "text.mid" })
        panel.lines[index] = line
        -- Handles on the panel too, so the derived frame walk reaches them: the
        -- fence follows non-underscore keys and an array under `lines` is one.
        panel["line" .. index] = line
        stack:Add(line, { measure = true, min = BOM_LINE_HEIGHT })
    end

    -- ── The local craft lane's quantity (spec 05 §9.3) ───────────────────────
    --
    -- A stepper and the sentence saying what one click makes, on the pane's last
    -- line; the press itself is CraftAdapter.lua's, in the tab's action bar below.
    -- The readout is a COUNT cell — `UI.Value`, never `UI.MoneyText`, which this tab
    -- builds nowhere at all. That is property 1 restated in the one place a later
    -- edit would be tempted to break it.
    local stepper = UI.Frame(host, { height = BOM_STEPPER_HEIGHT })
    panel.stepper = stepper
    panel.qtyDown = UI.Button(stepper, {
        width = 24, key = "CRAFT_BOM_QTY_LESS", fallback = "−",
        point = { "LEFT", stepper, "LEFT", 0, 0 },
        onClick = function()
            BBB:StepCraftBomQty(-1)
            BBB:RefreshCraftingSection()
        end,
    })
    panel.qtyValue = UI.Value(stepper, {
        width = 34, justify = "CENTER",
        point = { "LEFT", stepper, "LEFT", 28, 0 },
    })
    panel.qtyUp = UI.Button(stepper, {
        width = 24, key = "CRAFT_BOM_QTY_MORE", fallback = "+",
        point = { "LEFT", stepper, "LEFT", 66, 0 },
        onClick = function()
            BBB:StepCraftBomQty(1)
            BBB:RefreshCraftingSection()
        end,
    })
    panel.casts = UI.Label(stepper, {
        font = "small", color = "text.mid",
        point = { { "LEFT", stepper, "LEFT", 98, 0 },
            { "RIGHT", stepper, "RIGHT", 0, 0 } },
    })
    stack:Add(stepper, { height = BOM_STEPPER_HEIGHT })

    -- What the tab's stack measures this pane at, with the line cap the tab's own
    -- height allows applied first: a line past the cap, or one with nothing to say, is
    -- hidden, and a hidden child costs a stack nothing (and, never placed, is not a
    -- shown region with no anchor).
    function panel:ContentHeight()
        local cap = bomLineCap(view.panes and view.panes.materials or nil)
        for index = 1, #self.lines do
            local line = self.lines[index]
            local text = call(line, "GetText")
            setShown(line, index <= cap and type(text) == "string" and text ~= "")
        end
        return self.stack:Reflow()
    end
    return panel
end

--- The local lane's reason line, written through the widget's own setter. The
--- ADAPTER writes a refusal's sentence there; this writes the one state the adapter
--- has no word for, because it is not a refusal at all — nothing is selected yet.
--- Read off the Materials bar's host, where the adapter hung it.
local function setLocalCraftReason(text)
    local host = view.bomBar and view.bomBar.adapterHost or nil
    local region = type(host) == "table" and host.craftLocalReason or nil
    if region == nil or not callable(region.SetUntrusted) then return false end
    region:SetUntrusted(text)
    return true
end

-- Every region the detail can leave a value in, CLEARED; the press is the caller's.
local function clearBomRegions(panel)
    if panel.title then panel.title:SetUntrusted(nil) end
    for index = 1, #panel.lines do
        if panel.lines[index] then panel.lines[index]:SetUntrusted(nil) end
    end
    local button = view.bomShop
    if button ~= nil then
        -- GREYED WITH ITS REASON, never greyed alone: a control that greys without
        -- saying why is the silence invariant 9 forbids.
        button:SetKey("CRAFT_BOM_SHOP", "Shop this")
        button:SetReason("CRAFT_BOM_SHOP_NONE",
            "select a recipe that is short something on your shopping list.")
    end
    if panel.qtyValue then panel.qtyValue:SetNumber(nil) end
    if panel.casts then panel.casts:SetUntrusted(nil) end
    setShown(panel.stepper, false)
end

local function clearBomDetail()
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return end
    clearBomRegions(panel)
    -- The affordance loses its context here for the reason the confirm pane does:
    -- a button standing over a cleared pane could otherwise commit a row the player
    -- can no longer see. Its reason line then carries the same sentence the greyed
    -- hand-off beside it does. A press whose call is in flight is left alone, with
    -- its line (A8-2).
    if disarmLane(BBB, "materials") then
        setLocalCraftReason(BBB:CraftBomCaption("CRAFT_NONE"))
    end
end

-- Paint the detail for the selected recipe and arm the local lane over it. Answers
-- the row it painted, or nil where nothing is selected.
local function paintBomDetail(self, rows)
    view.bomHeld = false
    local panel = view.bomDetail
    if panel == nil then return nil end
    clearBomRegions(panel)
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
                "select a recipe to see what it takes."))
        end
        return nil
    end
    if panel.title then panel.title:SetUntrusted(self:CraftBomRecipeName(row)) end
    local lines = self:CraftBomDetailLines(row)
    for index = 1, #panel.lines do
        if panel.lines[index] then panel.lines[index]:SetUntrusted(lines[index]) end
    end
    if view.bomShop ~= nil and self:CraftBomShopArmable(rows) then
        view.bomShop:SetReason(nil)
    end

    -- The separate enchanting window's row (the Craft API, Vanilla and TBC). This
    -- lane cannot craft from that window — its write addresses the trade-skill list,
    -- and the Craft API's own is display-only (spec 05 section 9.7) — so neither the
    -- quantity stepper nor the press is offered, rather than a craft that could only
    -- ever stop, and the bar says where the recipe is made.
    local elsewhere = row.family == "craft"

    -- The local lane. The ceiling is re-derived HERE, from the row this paint
    -- already holds, and the standing quantity is pulled back under it: bags that
    -- shrank between two paints must not leave a stepper offering a batch the
    -- carried pool no longer covers.
    local ceiling = self:CraftBomQtyCeiling(row)
    bomCraft.ceiling = ceiling
    if bomCraft.qty > ceiling then bomCraft.qty = ceiling end
    if not elsewhere then
        setShown(panel.stepper, true)
        if panel.qtyValue then panel.qtyValue:SetNumber(bomCraft.qty) end
        if panel.casts then
            panel.casts:SetUntrusted(self:CraftBomCastText(row, bomCraft.qty))
        end
    end
    local request = self:CraftBomLocalRequest(row, bomCraft.qty)
    if elsewhere then
        standDownLane(self, "materials", "guided", function()
            return self:CraftPressText("elsewhere")
        end)
    elseif request == nil then
        -- Nothing this lane may offer (an unreadable material list): the press
        -- stands down with the sentence the row already carries.
        if disarmLane(self, "materials") then
            setLocalCraftReason(self:CraftBomCaption("CRAFT_NONE"))
        end
    elseif laneHeld("materials", row.key) then
        view.bomHeld = standDownLane(self, "materials", "unknown", function()
            return self:CraftPressText("unknown")
        end)
    elseif callable(self.CraftArmLocalConfirm) and armableLane(self, "materials", row.key) then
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
        if not pcall(self.CraftArmLocalConfirm, self, request) then
            setLocalCraftReason(
                label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet."))
        end
        sayAgain("materials", row.key)
    end
    return row
end

-- ── The action bars and the adapter's presses ───────────────────────────────
--
-- SPEC 2026-09-22 SECTION 3.6: the queue and the Materials tab each end in a
-- UI.ActionBar whose primary slot holds CraftAdapter.lua's OWN press. The adapter's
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
local LANES = { "queue", "materials" }
local LANE_PRESS = {
    queue = { key = "craftNext", reason = "craftReason", batch = "craftBatch" },
    materials = { key = "craftLocal", reason = "craftLocalReason" },
}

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
    local ok, press = pcall(getter, self)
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
    return laneInFlight(BBB, "queue") or laneInFlight(BBB, "materials")
end

-- Stand a lane's press down, unless its call is in flight: a disarm there voided the
-- press's deadline and refusal probe and re-enabled it over its own call. Answers
-- whether it stood down.
disarmLane = function(self, lane)
    if laneInFlight(self, lane) then return false end
    local disarm = lane == "queue" and self.CraftDisarmConfirm or self.CraftDisarmLocalConfirm
    if callable(disarm) then pcall(disarm, self) end
    return true
end

-- Whether a paint may (re)arm a lane's press over `rowKey`: never while its call is
-- in flight, and never over a stop it is showing for that same row — an incidental
-- repaint (a bag change, an item's name arriving) re-arming it erased the stop and
-- its reason before the player read them. Another row is the player moving on.
armableLane = function(self, lane, rowKey)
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
        if held ~= nil and held == rowKey then return false end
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
local function laneNote(lane)
    local bar = lane == "queue" and view.bar or view.bomBar
    if bar == nil then return nil end
    local spec = LANE_PRESS[lane]
    local batch = spec.batch ~= nil and adapterLine(bar.adapterHost, spec.batch) or nil
    local kind = callable(bar.State) and bar:State() or nil
    if ADAPTER_STOP_KINDS[kind] then return batch end
    return adapterLine(bar.adapterHost, spec.reason) or batch
end

local function queueNote() return laneNote("queue") end
local function materialsNote() return laneNote("materials") end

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
            "the game never said whether that craft happened. Check your bags before"
            .. " crafting again.")
    end,
    done = function()
        return label("CRAFT_TASK_DONE", "this task is done; nothing is left to craft.")
    end,
    elsewhere = function()
        return label("CRAFT_MADE_ELSEWHERE",
            "this recipe is made in the game's own window; this list cannot craft it.")
    end,
    checked = function() return label("CRAFT_UNKNOWN_CHECKED", "I checked my bags") end,
}

--- A sentence the section's action bars say about a press: `unknown` (an outcome
--- nobody saw), `done` (a task whose crafts are all counted) and `elsewhere` (a recipe
--- this lane cannot craft), or `checked`, the caption of the player's own check. nil
--- for an id this build does not ship.
function BBB:CraftPressText(id)
    local entry = type(id) == "string" and PRESS_TEXT[id] or nil
    if entry == nil then return nil end
    return entry()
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
--     (`UI.IsUnknownLatched`), which is the queue's hold; the Materials tab's local
--     lane has no task, so this file holds its ROW (`localUnknown`), bounded the way
--     the widget bounds its own. A press that re-armed by itself here is how one
--     craft gets made twice.
--   * A STOP THE GAME NAMED (`said`): a cast it refused. Nothing was made — that is
--     an observed outcome — so the press IS offered again, but the stop's sentence
--     stays on the bar through the repaint that re-arms it, until the player presses
--     again or moves to another row.
local localUnknown, localUnknownCount = {}, 0
local MAX_LOCAL_UNKNOWN = 64
local said = { queue = nil, materials = nil }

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
    return localUnknown[key] == true
end

-- The adapter's reason line on a lane's bar. Written here only for a stop this file
-- settles itself (`checkFlights`), and BEFORE the widget renders it: the bar voices
-- that line.
local function setLaneReason(lane, text)
    local bar = lane == "queue" and view.bar or view.bomBar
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
    local bar = lane == "queue" and view.bar or view.bomBar
    if bar ~= nil and callable(bar.SetState) then
        pcall(bar.SetState, bar, kind, { becauseResolver = because })
    end
    return true
end

-- Say again what the bar said about the last press on `key`, over the press a paint
-- just re-armed. A stop said about another row is dropped: the player moved on.
sayAgain = function(lane, key)
    local held = said[lane]
    if held == nil then return end
    if held.key ~= key then
        said[lane] = nil
        return
    end
    local bar = lane == "queue" and view.bar or view.bomBar
    if bar ~= nil and callable(bar.SetState) then
        pcall(bar.SetState, bar, held.kind, { becauseResolver = held.because })
    end
end

-- The player's "I checked my bags": the ONLY way out of an outcome nobody saw, and
-- the re-review it stands for. It presses nothing and settles nothing. It lifts the
-- lane's hold on the row on screen and repaints, and the repaint arms the press over
-- a fresh reading: the next craft is still the player's next press, revalidated
-- inside that click like every other.
local function acknowledgeUnknown(lane)
    if lane == "queue" then
        local key = BBB:CraftSelected(BBB:CraftPlanSequence())
        if key ~= nil and callable(UI.ClearUnknownLatch) then
            pcall(UI.ClearUnknownLatch, key)
        end
    else
        releaseLocalUnknown(bomSelection.key)
    end
    said[lane] = nil
    BBB:RefreshCraftingSection()
    return true
end

-- A bar's secondary slot: the player's check while the row on screen is held, and
-- the slot's own press otherwise (the Materials tab's "Shop this"; nothing on the
-- queue's bar). Swapped only when it changes, because a re-mount redraws the press.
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
        local ok, result, reason = pcall(self.CraftBatchOutcome, self, flight.serial)
        if ok and result == "failed" then return "failed", reason or "unknown_failure" end
        if ok and (result == "confirmed" or result == "cancelled" or result == "unknown") then
            return result, reason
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
            local result, code = flightResult(self, flight)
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
            if lane == "materials" then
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
    view.fromList = true
    pcall(BBB.SelectCraftBomRow, BBB, listPick(list, view.bomProvider))
    view.fromList = nil
end

-- ── Layout ──────────────────────────────────────────────────────────────────

-- The section's metrics (spec section 3.6 and section 1.3's section chrome). The
-- list floors are a header and one row, so the queue at the 720x440 minimum keeps a
-- row on screen with its pane and bar open; the body's is the floor under all three.
local HEADING_WIDTH = 200
local TAB_WIDTH = 96
local SEARCH_WIDTH = 210
local SEARCH_ICON_ROOM = 34
local LIST_MIN = 42
local BODY_MIN = 120
local TICK_ROW_HEIGHT = 24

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

local SEARCH_LIST = { queue = "list", gather = "gatherList", materials = "bomList" }

-- The hint a search box shows where the shared one cannot fit: one word. The
-- shift-click still works whichever hint is up; only the sentence saying so is cut.
local function searchHintShort()
    return label("CRAFT_SEARCH_SHORT", "search")
end

-- Latched on the resolver, so a paint that keeps the hint writes nothing.
local function setHint(hint, resolver)
    if hint._craftHint == resolver then return end
    hint._craftHint = resolver
    pcall(hint.SetResolver, hint, resolver)
end

-- The three lists' search boxes share the tab row's right end: the tab on screen's
-- is shown, the other two hidden. Each is as wide as its hint needs where the row
-- has the room (a 1.4x-wide translation ran the shipped 160 px past the box and
-- under its magnifier), and never wider than the room the tabs leave. Where even
-- that room cannot hold the shared sentence (the 720x440 minimum under a 1.4x-wide
-- translation leaves 228 px for a 277-px need) the box says one word instead, and
-- the hint is BOUNDED either way: it ends where the magnifier begins, so it can
-- never run under the glyph or out of the box.
local function paintSearchBoxes()
    local rowWidth = view.tabRowWidth or stackWidth(view.stack)
    local room = rowWidth and (rowWidth - (3 * TAB_WIDTH + 3 * themeSpace("sm", 4))) or nil
    for i = 1, #TABS do
        local tab = TABS[i]
        local list = view[SEARCH_LIST[tab]]
        local box = list and callable(list.SearchBox) and list:SearchBox() or nil
        if box ~= nil then
            local wanted = tab == view.tab and callable(list.IsFilterable)
                and list:IsFilterable() == true
            setShown(box, wanted)
            if wanted and room ~= nil then
                local hint = box.placeholder
                local canHint = type(hint) == "table" and callable(hint.SetResolver)
                    and callable(UI.TextWidth) and callable(UI.SearchPlaceholder)
                local need = 0
                if canHint then
                    setHint(hint, UI.SearchPlaceholder)
                    need = UI.TextWidth(hint, 0) + SEARCH_ICON_ROOM
                end
                local width = SEARCH_WIDTH
                if need > width then width = need end
                if width > room then width = room end
                if width > 0 then call(box, "SetWidth", width) end
                if canHint then
                    if need > width then setHint(hint, searchHintShort) end
                    if width > SEARCH_ICON_ROOM then
                        call(hint, "SetWidth", width - SEARCH_ICON_ROOM)
                    end
                end
            end
        end
    end
end

-- ── Painting ────────────────────────────────────────────────────────────────

--- Repaint the section from the plan as it reads RIGHT NOW. Safe to call on any
--- build: a section the player has never opened has no view and answers false.
function BBB:RefreshCraftingSection()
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

    -- ONE walk per paint: the rows are read once and handed to the state, the
    -- provider, the counts, the pane and the receipts. Reading a row calls the
    -- plan choke, so five readers would be five times the login paint's cost.
    -- ONE container walk per paint, shared by every tab: the queue's Have-mats
    -- counters, the Gather tab's and the bill of materials' are the same read of
    -- the same bags, and two walks would be two answers a bag change between them
    -- could separate. Where a plan is resident at all, because with no rows to
    -- count against the walk is pure cost on a section the player opened to read a
    -- banner — OR where the Materials tab is on screen, which is the one surface
    -- here that counts against the bags with no plan in the client at all.
    local carried = nil
    if planSnapshot(self) ~= nil or view.tab == "materials" then
        carried = self:CraftCarried()
    end
    local rows = self:CraftQueueRows(carried) or {}
    local state, detail, total = self:CraftQueueState(rows)
    view.state = state
    local text = self:CraftStateText(state, detail, total)

    -- The Gather tab's rows are read on EVERY paint rather than only while it is
    -- the tab on screen: the progress evidence below is an observation of the
    -- player's bags, and one that happened only while a particular tab was open
    -- would be evidence about which tab they were looking at.
    local gathered = self:CraftGatherRows(carried) or {}
    local gatherState, gatherDone, gatherTotal = self:CraftGatherState(gathered)
    view.gatherState = gatherState

    -- ONE banner, three vocabularies, and the tab on screen decides which sentence
    -- it carries: "your task list has no crafts" over a full gather list is a
    -- sentence about the other tab.
    if view.tab == "gather" then
        text = self:CraftGatherStateText(gatherState, gatherDone, gatherTotal)
    end

    -- The bill of materials is read ONLY while its own tab is on screen. The other
    -- two are read on every paint because both owe receipt evidence; this one
    -- emits none at all, so a store walk behind a tab nobody is looking at is pure
    -- cost. Leaving the tab clears its detail for the same reason the confirm pane
    -- is cleared: a hidden region still holding a line is a line this surface is
    -- still rendering.
    local bomTotal, bomMakeable = 0, 0
    local bomRow = nil
    if view.tab == "materials" then
        local bomRows = self:CraftBomRows(carried)
        local bomState, bomCount, makeable = self:CraftBomState(bomRows)
        view.bomState = bomState
        bomTotal, bomMakeable = bomCount or 0, makeable or 0
        text = self:CraftBomStateText(bomState, bomCount)
        if view.bomProvider and view.bomList then
            view.bomProvider:Fill(bomRows, self)
            view.bomList:SetProvider(view.bomProvider)
        end
        bomRow = paintBomDetail(self, bomRows)
        mirrorSelection(view.bomList, view.bomProvider, bomSelection.key, "materials")
    else
        clearBomDetail()
    end
    paintBar(self, view.bomBar, "materials",
        (view.tab == "materials" and bomRow ~= nil) or laneInFlight(self, "materials"),
        bomRow and bomRow.outputItemId or nil, materialsNote)
    paintCheck(view.bomBar, view.tab == "materials" and view.bomHeld,
        view.checkMaterials, view.bomShop)
    if view.banner then view.banner:SetUntrusted(text) end

    if view.provider and view.list then
        view.provider:Fill(rows, self)
        view.list:SetProvider(view.provider)
    end
    if view.gatherProvider and view.gatherList then
        view.gatherProvider:Fill(gathered, self)
        view.gatherList:SetProvider(view.gatherProvider)
    end
    local ready = 0
    for i = 1, #rows do
        if rows[i].status == "ready" then ready = ready + 1 end
    end
    -- The counts ride the title row (spec section 3.6): the tab's own, never money.
    if view.meta then
        if view.tab == "gather" then
            view.meta:SetUntrusted(self:CraftGatherFooterText(gatherTotal, gatherDone))
        elseif view.tab == "materials" then
            view.meta:SetUntrusted(self:CraftBomFooterText(bomTotal, bomMakeable))
        else
            view.meta:SetUntrusted(self:CraftFooterText(#rows, ready))
        end
    end

    local snapshot = planSnapshot(self)
    if snapshot ~= nil then
        recordShown(self, snapshot, rows)
        -- A gather row is a row this surface SHOWED too, so it earns the same
        -- event through the same per-(taskUid, revision) dedupe.
        recordShown(self, snapshot, gathered)
        recordGatherProgress(self, snapshot, gathered)
        if state == "adapter-off" then
            recordFamilyBlock(self, snapshot, "adapter_disabled", rows)
        elseif state == "not-verified" then
            recordFamilyBlock(self, snapshot, "adapter_unsupported", rows)
        end
    end

    -- The shell's own state view is never pinned over this section. Two of the
    -- three tabs work with NO plan at all (the local bill of materials is the
    -- whole crafting section on a client with no sync lane), so a state view
    -- across the container would hide the working half to explain the idle one.
    -- The banner carries the sentence instead, and the tab bar stays reachable.
    local win = view.window
    if win ~= nil and callable(win.ClearSectionState) then
        pcall(win.ClearSectionState, win, SECTION_ID)
    end

    -- NO PLAN MEANS NO SELECTION, stated rather than left to the row lookup: a
    -- plan that expired under an open pane must clear it because the selection is
    -- gone, not because the provider happens to be empty this paint.
    local sequence = snapshot and snapshot.planSequence or nil
    local selected = sequence ~= nil and self:CraftSelected(sequence) or nil
    local queueRow = (selected ~= nil and view.provider) and view.provider:RowFor(selected)
        or nil
    local armable, held = false, false
    if view.tab == "queue" and queueRow ~= nil then
        armable = paintPane(self, queueRow)
        if not armable then
            disarmLane(self, "queue")
        elseif queueRow.status == "done" then
            -- Every craft the task asked for is counted: no press is offered, and the
            -- bar says the task is done rather than letting a press find out.
            standDownLane(self, "queue", "done", function()
                return self:CraftPressText("done")
            end)
        elseif laneHeld("queue", queueRow.taskUid) then
            held = standDownLane(self, "queue", "unknown", unknownText)
        elseif armableLane(self, "queue", queueRow.taskUid)
            and callable(self.CraftArmConfirm) then
            -- Arm the affordance for THIS row, and for no other. It never triggers a
            -- click: arming is what makes the player's own press reach a validated
            -- action, and a surface that could press it would be the automation the
            -- whole contract forbids.
            pcall(self.CraftArmConfirm, self, queueRow)
            sayAgain("queue", queueRow.taskUid)
        end
    else
        said.queue = nil
        clearPane()
    end
    paintBar(self, view.bar, "queue", armable or laneInFlight(self, "queue"),
        queueRow and queueRow.outputItemId or nil, queueNote)
    paintCheck(view.bar, held, view.checkQueue, nil)

    local gatherKey = sequence ~= nil and self:CraftGatherSelected(sequence) or nil
    paintGatherTick(self, gathered, gatherKey)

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

--- Select (or deselect, with nil) a queue row, and repaint. THIS is the only
--- path that puts a money region on screen, which is what makes tier (ii) a
--- property of the code's shape rather than of a reviewer's attention. A selection
--- made anywhere but a click on the row (the Tasks section's jump) scrolls the row
--- into view.
function BBB:SelectCraftRow(key)
    self:SetCraftSelected(key, self:CraftPlanSequence())
    if not view.fromList then view.reveal.queue = true end
    self:RefreshCraftingSection()
    return true
end

--- Show one of the three tabs. Selecting a tab that is not the queue drops the
--- confirm pane's figures, because a pane standing over a hidden list is a
--- figure the player cannot relate to anything on screen.
function BBB:SelectCraftingTab(id)
    local wanted = nil
    for i = 1, #TABS do
        if TABS[i] == id then wanted = id end
    end
    if wanted == nil then return false end
    view.tab = wanted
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

--- The section's own frames, for a sibling surface and for the frame walk.
function BBB:CraftingSectionFrame() return view.container end

--- One tab's pane, for the frame walk that has to reach a tab the player has not
--- selected: an unselected pane is HIDDEN, never destroyed, and a hidden region
--- still carrying a figure is a figure this surface is still rendering.
function BBB:CraftingTabFrame(id) return view.panes and view.panes[id] or nil end

--- The state the section last painted, or nil where it has never been opened.
function BBB:CraftRenderedState() return view.state end

-- ── The registration seam ───────────────────────────────────────────────────

-- The model every tab's list shows while empty: the shared title alone. The banner
-- above already says why the tab is empty in that tab's own words (spec section
-- 3.16's crafting row: CRAFT_STATE_NO_TASKS, CRAFT_STATE_NO_PLAN and their Gather and
-- Materials counterparts). The shared crafting sentence ("nothing is in the craft
-- queue") would be wrong on Gather and Materials, and on the queue it was a second,
-- vaguer copy of the banner right under it.
local function quietEmptyState()
    if not callable(UI.StateModel) then return nil end
    local ok, model = pcall(UI.StateModel, "empty", SECTION_ID)
    if not ok or type(model) ~= "table" then return nil end
    model.becauseResolver, model.nextResolver = nil, nil
    return model
end

-- The container is shown with its window; a section that went dirty while it was not
-- catches up then. Hoisted: one handler for the life of the file.
local function onContainerShow()
    if view.dirty then pcall(repaintQueue, BBB) end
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

    -- The title row: the section and the tab on screen, and the tab's own counts.
    local titleRow = UI.Frame(host, { height = rowHeight })
    container.titleRow = titleRow
    container.heading = UI.Label(titleRow, {
        font = "head", color = "text.hi", width = HEADING_WIDTH,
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
    container.meta = UI.Label(titleRow, {
        font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "LEFT", titleRow, "LEFT", HEADING_WIDTH + gap, 0 },
            { "RIGHT", titleRow, "RIGHT", 0, 0 } },
    })
    view.meta = container.meta
    stack:Add(titleRow, { height = rowHeight })

    -- The tab row: the three tabs on the left, and the tab on screen's own search box
    -- at its right end rather than in the list's header, where it sat over the
    -- columns (the Ledger's lesson, spec section 3.11).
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
            { id = "gather", key = "CRAFT_TAB_GATHER", fallback = "Gather" },
            { id = "materials", key = "CRAFT_TAB_MATERIALS", fallback = "Materials" },
        },
        width = 3 * TAB_WIDTH + 2 * gap, tabWidth = TAB_WIDTH,
        point = { "TOPLEFT", tabRow, "TOPLEFT", 0, 0 },
        onSelect = function(id) BBB:SelectCraftingTab(id) end,
    })
    view.tabs = container.tabs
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
    stack:Add(body, { fill = true, min = BODY_MIN })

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
            search = true, searchParent = tabRow, searchWidth = SEARCH_WIDTH,
            searchPoint = { "RIGHT", tabRow, "RIGHT", 0, 0 },
            sectionId = SECTION_ID, emptyState = emptyState,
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
        gatherPane.list = UI.List(gatherHost, listOpts(onGatherPick, quietEmptyState()))
        view.gatherList = gatherPane.list
        if gatherPane.list then
            gatherPane:Add(gatherPane.list, { fill = true, min = LIST_MIN })
        end
        local tickRow = UI.Frame(gatherHost, { height = TICK_ROW_HEIGHT })
        gatherPane.tickRow = tickRow
        gatherPane.tick = UI.Button(tickRow, {
            width = 130,
            key = "CRAFT_GATHER_MARK_DONE", fallback = "Mark done",
            point = { "LEFT", tickRow, "LEFT", 0, 0 },
            onClick = function() BBB:ToggleCraftGatherRow() end,
        })
        view.gatherTick = gatherPane.tick
        gatherPane.tickReason = UI.TextBlock(tickRow, {
            maxLines = 1, font = "small", color = "text.mid",
            point = { { "LEFT", tickRow, "LEFT", 130 + 2 * gap, 0 },
                { "RIGHT", tickRow, "RIGHT", 0, 0 } },
        })
        view.gatherReason = gatherPane.tickReason
        gatherPane:Add(tickRow, { height = TICK_ROW_HEIGHT })
        view.gatherProvider = makeGatherProvider()
    end

    -- ── The Materials tab: its list, its detail and its bar ────────────────
    local materialsPane = view.panes.materials
    if materialsPane ~= nil then
        local materialsHost = materialsPane:Host()
        materialsPane.list = UI.List(materialsHost, listOpts(onBomPick, quietEmptyState()))
        view.bomList = materialsPane.list
        if materialsPane.list then
            materialsPane:Add(materialsPane.list, { fill = true, min = LIST_MIN })
        end
        materialsPane.detail = buildBomDetail(materialsHost)
        view.bomDetail = materialsPane.detail
        if materialsPane.detail then
            materialsPane:Add(materialsPane.detail, { measure = true })
        end
        local bar = UI.ActionBar(materialsHost, { family = QUEUE_FAMILY })
        materialsPane.bar, view.bomBar = bar, bar
        if bar ~= nil then
            materialsPane:Add(bar, { measure = true })
            -- "Shop this" is NAVIGATION (see CraftBomShopThis), so it is a plain press,
            -- the bar's secondary, beside the craft it can stock.
            local shop = UI.Button(bar.slots.secondary, {
                width = 110, key = "CRAFT_BOM_SHOP", fallback = "Shop this",
                onClick = function() BBB:CraftBomShopThis() end,
            })
            if shop ~= nil then bar:SetSecondary(shop) end
            materialsPane.shop, view.bomShop = shop, shop
            if materialsPane.detail then materialsPane.detail.shop = shop end
            mountPress(bar, BBB.CraftMountLocalConfirm, LANE_PRESS.materials.key)
            voiceBar(bar, "materials")
            -- The player's check for a local craft nobody saw finish
            -- (`acknowledgeUnknown`): a plain press, because nothing economic happens
            -- on it, and the secondary only while the selected row is held.
            local check = UI.Button(bar.slots.secondary, {
                width = 150, key = "CRAFT_UNKNOWN_CHECKED", fallback = "I checked my bags",
                onClick = function() acknowledgeUnknown("materials") end,
            })
            call(check, "Hide")
            materialsPane.check, view.checkMaterials = check, check
            setShown(bar, false)
        end
        view.bomProvider = makeBomProvider()
        clearBomDetail()
    end

    -- ── The queue: its list, its confirm pane and its bar ──────────────────
    local queuePane = view.panes.queue
    local queueHost = queuePane and queuePane:Host() or host
    container.list = UI.List(queueHost, listOpts(onQueuePick, quietEmptyState()))
    view.list = container.list
    if queuePane ~= nil then
        queuePane.list = container.list
        if container.list then queuePane:Add(container.list, { fill = true, min = LIST_MIN }) end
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
        -- The player's check for a craft nobody saw finish, as on the Materials tab:
        -- the bar's secondary only while the selected task is held.
        local check = UI.Button(bar.slots.secondary, {
            width = 150, key = "CRAFT_UNKNOWN_CHECKED", fallback = "I checked my bags",
            onClick = function() acknowledgeUnknown("queue") end,
        })
        call(check, "Hide")
        container.check, view.checkQueue = check, check
        setShown(bar, false)
    end
    if view.pane then clearPane(false) end

    view.provider = makeProvider(self)
    view.building = nil
    call(container, "SetScript", "OnShow", onContainerShow)
    self:SelectCraftingTab("queue")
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

local entry = {}

entry.build = function(container, win)
    return buildSection(BBB, container, win)
end

entry.activate = function()
    view.active = true
    armBagRepaint()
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
    said.queue, said.materials = nil, nil
    clearPane()
    return true
end

entry.badge = function()
    -- One walk here too, for the reason the refresh states: the badge is
    -- recomputed on every section selection and on every state pin.
    local rows = BBB:CraftQueueRows()
    local state = BBB:CraftQueueState(rows)
    if state == "blocked" then return "warn" end
    if state == "ready" then return "ok", rows and #rows or nil end
    return nil
end

-- File scope, the way UI/ViewDashboard.lua and Logistics.lua register: the seam
-- is order-tolerant in both directions, so a registration made before the player
-- ever opens the window is held and applied on the selection that builds the
-- host. It answers nil under the shell's kill switch and false on an entry it
-- cannot use; neither raises and neither is worth a chat line.
if callable(UI.RegisterSection) then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end
