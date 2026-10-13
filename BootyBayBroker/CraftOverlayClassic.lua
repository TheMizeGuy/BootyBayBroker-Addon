-- CraftOverlayClassic.lua — cost, sell value and profit inside the LEGACY profession
-- windows: the TradeSkillFrame of Classic Era, TBC and MoP Classic (each its own
-- variant of Blizzard_TradeSkillUI) and the separate CraftFrame (Blizzard_CraftUI)
-- the oldest clients open for Enchanting.
--
-- The window adapter half of the Blizzard profession-window overlay (owner
-- 2026-09-26). Everything it shares with the modern adapter — the recipe reads, the
-- money, the words, the widgets, the keepers and the load watcher — is
-- CraftOverlay.lua's, and this file registers with it through
-- `BBB:CraftOverlayRegister`. On every manifest and unannotated: it hooks a window
-- only where the client loaded one, so on a client without these windows it does
-- nothing at all.
--
-- WHAT IT DRAWS, AND WHERE (Gethe/wow-ui-source: Blizzard_TradeSkillUI on the
-- classic_era, classic_anniversary and classic branches, Blizzard_CraftUI's Vanilla
-- and TBC variants):
--
--   * a ROW CELL on each visible recipe row (TradeSkillSkill1..TRADE_SKILLS_DISPLAYED,
--     Craft1..CRAFTS_DISPLAYED): the profit, the loss, or an enchant's cost, right-
--     aligned at the row's right edge — left of MoP's skill-up counter where it
--     shows. A row whose own words leave less room than the figure needs shows no
--     figure: Blizzard's text is never covered.
--   * a DETAIL BLOCK in the detail pane's scroll child, under the reagent buttons:
--     profit or loss first (the pane is 176 tall, so the verdict has to sit above the
--     fold), then cost, sells for and the auction-house cut, each with its source and
--     age, or the one sentence saying why there are none. The pane's scroll range is
--     recomputed after it (`UpdateScrollChildRect`) whenever the block's height or
--     place changed, so the player scrolls to it the way they scroll to a long
--     reagent list — and only then, since every call runs Blizzard's scroll-range
--     handler over its scroll bar.
--
-- Both are painted from ONE paint (`BBB:CraftOverlayPaint`) whenever Blizzard repaints
-- the window — its list update and its selection — so the rows and the block always
-- stand or fall together, and again by the shared keepers when a price window ends.
-- A header or MoP subheader row, a linked or guild view, Beast Training (the craft
-- window when `CraftIsEnchanting` does not say yes) and a realm with no price pool
-- show nothing; plain Classic Era's block is the one "no market prices" line.
--
-- READ-ONLY TOWARD BLIZZARD: the game's Create button must run DoTradeSkill / DoCraft
-- from untainted code. This file attaches with `hooksecurefunc` only, assigns no
-- global, writes no field onto a Blizzard frame, moves no Blizzard region and calls no
-- Blizzard mutator; the one call it makes on a Blizzard frame beyond reading it is the
-- detail scroll frame's own `UpdateScrollChildRect`, the layout recompute Blizzard's
-- selection code makes itself — made only when the block's own layout changed, never
-- on a repaint that moved nothing (a scroll tick, a TRADE_SKILL_UPDATE). Every hook
-- runs under pcall, so a fault here can never stop the Blizzard function that called
-- it from finishing its caller's work.

local ADDON_NAME, BBB = ...

local function callable(value) return type(value) == "function" end

-- A Blizzard global, read without ever writing one.
local function global(name) return rawget(_G, name) end

-- A method call on anything that may not be a frame, contained: answers `ok, result`.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if not callable(fn) then return false end
    return pcall(fn, object, ...)
end

-- A method's numeric answer, or nil.
local function measure(object, method)
    local ok, value = call(object, method)
    value = ok and tonumber(value) or nil
    if value == nil or value ~= value then return nil end
    return value
end

local function shown(object)
    local ok, answer = call(object, "IsShown")
    return ok and (answer == true or answer == 1)
end

local function visible(object)
    local ok, answer = call(object, "IsVisible")
    return ok and (answer == true or answer == 1)
end

-- A client function's first answer, guarded, or nil.
local function ask(name, ...)
    local fn = global(name)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if ok then return value end
    return nil
end

-- ── The two windows ─────────────────────────────────────────────────────────
--
-- Everything that differs between the trade-skill window and the craft window is a
-- NAME: the frame, its rows and their count, the detail pane's regions, the selection
-- read, and the reagent buttons' inset from the "Reagents:" label (TradeSkillReagent1
-- sits 5 left of it, CraftReagent1 flush). The three trade-skill variants share every
-- name; MoP's extra row regions ($parentCount, $parentNumSkillUps) are read where they
-- exist, which is only on MoP.

local WINDOWS = {
    tradeskill = {
        family = "legacy",
        frame = "TradeSkillFrame",
        rows = "TradeSkillSkill",
        displayed = "TRADE_SKILLS_DISPLAYED",
        count = "GetNumTradeSkills",
        selection = "GetTradeSkillSelectionIndex",
        child = "TradeSkillDetailScrollChildFrame",
        scroll = "TradeSkillDetailScrollFrame",
        reagents = "TradeSkillReagent",
        reagentMax = "MAX_TRADE_SKILL_REAGENTS",
        label = "TradeSkillReagentLabel",
        description = "TradeSkillDescription",
        icon = "TradeSkillSkillIcon",
        reagentInset = 5,
        hooks = { "TradeSkillFrame_Update", "TradeSkillFrame_SetSelection" },
    },
    craft = {
        family = "craft",
        frame = "CraftFrame",
        rows = "Craft",
        displayed = "CRAFTS_DISPLAYED",
        count = "GetNumCrafts",
        selection = "GetCraftSelectionIndex",
        child = "CraftDetailScrollChildFrame",
        scroll = "CraftDetailScrollFrame",
        reagents = "CraftReagent",
        reagentMax = "MAX_CRAFT_REAGENTS",
        label = "CraftReagentLabel",
        description = "CraftDescription",
        icon = "CraftIcon",
        reagentInset = 0,
        hooks = { "CraftFrame_Update", "CraftFrame_SetSelection" },
    },
}

local WINDOW_OF_ADDON = { Blizzard_TradeSkillUI = "tradeskill", Blizzard_CraftUI = "craft" }

-- ── Room on a row ───────────────────────────────────────────────────────────
--
-- A legacy row is a 293-wide button (323 on Vanilla and TBC while the list's scroll bar
-- is hidden) whose text starts 21 in, right of the +/- art (41 on a MoP row under a
-- subheader; 3 on a craft list with no categories). What
-- the row already shows, left to right: its text — the name, with " [n]" on Vanilla
-- and TBC — then MoP's separate "[n]" count 2 after it and the craft window's
-- "(Rank n)" 10 after it; on the right, MoP's skill-up counter (26 wide, 2 in) and
-- the craft window's training-point column (15 in). The figure goes at the right edge,
-- left of whatever is there, and shows only where the gap between the two holds it.
--
-- Where the client can place both regions (GetLeft answers a number) the text's real
-- left edge is read; where it cannot, the widest left edge the variant can draw is
-- assumed, so an unmeasurable row errs toward showing no figure, never toward one
-- over Blizzard's words.

local ROW = {
    WIDTH = 293, TEXT_LEFT = 21, MISTS_INDENT = 20, CELL_INSET = 4, GAP = 8,
    COUNT_GAP = 2, SUBTEXT_GAP = 10, SKILLUP_INSET = 2, SKILLUP_WIDTH = 26,
    SKILLUP_GAP = 4, COST_INSET = 15,
}

local CELL_OPTS = { point = "RIGHT", relativePoint = "RIGHT", x = -ROW.CELL_INSET, y = 0,
    height = 14, font = "GameFontHighlightSmall" }

local function words(region)
    local ok, text = call(region, "GetText")
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return text
end

-- A region's WHOLE string width, through the kit's one measure where it is loaded
-- (UI.TextWidth reads the unbounded width first, which is the same number on these
-- legacy clients and the uncut one on a modern engine), else the region's own read.
local function stringWidth(region)
    local kit = type(BBB.UI) == "table" and BBB.UI.TextWidth or nil
    if callable(kit) then
        local ok, width = pcall(kit, region, 0)
        if ok and type(width) == "number" and width == width and width >= 0 then
            return width
        end
    end
    return measure(region, "GetStringWidth") or 0
end

-- How far a region's text reaches to the right of where it starts: its glyphs, cut
-- to the region's own width where Blizzard set one. 0 for an empty or hidden region.
local function reach(region)
    if words(region) == nil or not shown(region) then return 0 end
    local width = stringWidth(region)
    local box = measure(region, "GetWidth")
    if box ~= nil and box > 0 and box < width then width = box end
    return width
end

local function rowText(button, name)
    local ok, region = call(button, "GetFontString")
    if ok and type(region) == "table" then return region end
    return global(name .. "Text")
end

-- Where the row's text starts, measured from the row's left edge.
local function textLeft(button, text, mists)
    local rowLeft, left = measure(button, "GetLeft"), measure(text, "GetLeft")
    if rowLeft ~= nil and left ~= nil then return left - rowLeft end
    return ROW.TEXT_LEFT + (mists and ROW.MISTS_INDENT or 0)
end

-- The cell's anchor and the x its right edge reaches, from the row's left edge.
local function cellEdge(button, name, width)
    local skillup = global(name .. "NumSkillUps")
    if type(skillup) == "table" and shown(skillup) then
        local left, rowLeft = measure(skillup, "GetLeft"), measure(button, "GetLeft")
        local edge
        if left ~= nil and rowLeft ~= nil then
            edge = left - rowLeft
        else
            edge = width - ROW.SKILLUP_INSET - (measure(skillup, "GetWidth") or ROW.SKILLUP_WIDTH)
        end
        return skillup, "LEFT", -ROW.SKILLUP_GAP, edge - ROW.SKILLUP_GAP
    end
    local cost = reach(global(name .. "Cost"))
    if cost > 0 then
        local inset = ROW.COST_INSET + cost + ROW.GAP
        return button, "RIGHT", -inset, width - inset
    end
    return button, "RIGHT", -ROW.CELL_INSET, width - ROW.CELL_INSET
end

-- Paint one row's cell: place it, then show `model` only where it fits.
local function paintRow(entry, model)
    local button, name = entry.button, entry.name
    local cell = BBB:CraftOverlayRowCell(button, CELL_OPTS)
    if cell == nil then return end
    if model == nil then
        cell:Clear()
        return
    end
    local width = measure(button, "GetWidth") or ROW.WIDTH
    local anchor, relativePoint, x, edge = cellEdge(button, name, width)
    cell:Place(anchor, "RIGHT", relativePoint, x, 0)
    local text = rowText(button, name)
    local count = global(name .. "Count")
    local right = textLeft(button, text, type(count) == "table") + reach(text)
    local extra = reach(count)
    if extra > 0 then right = right + ROW.COUNT_GAP + extra end
    extra = reach(global(name .. "SubText"))
    if extra > 0 then right = right + ROW.SUBTEXT_GAP + extra end
    -- The core sizes the cell's own frame to the figure it shows.
    cell:SetFigure(model, edge - right - ROW.GAP)
end

-- ── The detail block ────────────────────────────────────────────────────────
--
-- Under the reagent buttons, aligned with the "Reagents:" label. The buttons stack two
-- to a row below reagent 1 (41 tall, 2 apart; Blizzard's XML hangs reagent 7 under
-- reagent 6, so 7 and 8 still make a fourth row), so the block hangs from reagent 1 by
-- as many rows as are shown. With no reagent shown it hangs from the label, the
-- description or the icon, whichever the pane shows.

local BLOCK_WIDTH = 280
local BLOCK_GAP = 8
local REAGENT_HEIGHT, REAGENT_SPACING = 41, 2
local BLOCK_OPTS = { width = BLOCK_WIDTH }

-- Place the block, and answer where it went as a short key (what it hangs from and
-- how far down), so a repaint can tell a moved block from one that stayed put.
local function placeBlock(spec, block, child)
    local last = 0
    local max = tonumber(global(spec.reagentMax)) or 8
    for index = 1, max do
        if shown(global(spec.reagents .. index)) then last = index end
    end
    local first = global(spec.reagents .. "1")
    if last > 0 and type(first) == "table" then
        local rows = math.floor((last + 1) / 2)
        local height = measure(first, "GetHeight") or REAGENT_HEIGHT
        local y = -((rows - 1) * (height + REAGENT_SPACING)) - BLOCK_GAP
        block:Place(first, "TOPLEFT", "BOTTOMLEFT", spec.reagentInset, y)
        return "reagents:" .. y
    end
    for _, name in ipairs({ spec.label, spec.description }) do
        local region = global(name)
        if type(region) == "table" and shown(region) and words(region) ~= nil then
            block:Place(region, "TOPLEFT", "BOTTOMLEFT", 0, -BLOCK_GAP)
            return name
        end
    end
    local icon = global(spec.icon)
    if type(icon) == "table" then
        block:Place(icon, "TOPLEFT", "BOTTOMLEFT", 0, -BLOCK_GAP)
        return "icon"
    end
    block:Place(child, "TOPLEFT", "TOPLEFT", 8, -50)
    return "child"
end

-- scroll child -> the block layout the pane's scroll range was last recomputed for.
local laidOut = setmetatable({}, { __mode = "k" })

local function paintDetail(spec, paint, record, result)
    local child = global(spec.child)
    if type(child) ~= "table" then return end
    local block = BBB:CraftOverlayDetailBlock(child, BLOCK_OPTS)
    if block == nil then return end
    local detail = paint:Detail(record, result)
    local where = detail ~= nil and placeBlock(spec, block, child) or "hidden"
    local layout = where .. "|" .. tostring(block:SetDetail(detail))
    -- The pane's range, recomputed only for a block that grew, shrank, moved, came or
    -- went. Blizzard's own selection code recomputes it for the reagents on Vanilla,
    -- TBC and the craft window, before this post-hook lays the block; MoP's never does.
    if laidOut[child] ~= layout then
        laidOut[child] = layout
        call(global(spec.scroll), "UpdateScrollChildRect")
    end
end

-- ── A paint of one window ───────────────────────────────────────────────────

local repaints = {}

local function paintWindow(key)
    local spec = WINDOWS[key]
    local frame = global(spec.frame)
    if type(frame) ~= "table" or not visible(frame) then return end
    local paint = BBB:CraftOverlayPaint()
    local total = tonumber(ask(spec.count)) or 0

    -- Every row's money first, then the selected recipe's: one memo, one verdict.
    local rows = {}
    local displayed = tonumber(global(spec.displayed)) or 8
    for i = 1, displayed do
        local name = spec.rows .. i
        local button = global(name)
        if type(button) == "table" then
            local entry = { button = button, name = name }
            local index = measure(button, "GetID")
            if shown(button) and index ~= nil and index >= 1 and index <= total then
                entry.result = paint:Math(BBB:CraftReadRecipe(spec.family, index))
            end
            rows[#rows + 1] = entry
        end
    end
    local record, result
    local selected = tonumber(ask(spec.selection))
    if selected ~= nil and selected >= 1 and selected <= total then
        record = BBB:CraftReadRecipe(spec.family, selected)
        result = paint:Math(record)
    end

    for _, entry in ipairs(rows) do
        paintRow(entry, entry.result ~= nil and paint:Cell(entry.result) or nil)
    end
    paintDetail(spec, paint, record, result)
    paint:Finish(BBB:CraftOverlayOwner(frame), repaints[key])
end

for key in pairs(WINDOWS) do
    repaints[key] = function() pcall(paintWindow, key) end
end

-- ── Installing ──────────────────────────────────────────────────────────────
--
-- Each window function is post-hooked ONCE for the session, whatever order the
-- Blizzard addon and this one loaded in, however often the core offers the addon.
-- The list update is the one every Blizzard path ends on (open, click, scroll, a
-- TRADE_SKILL_UPDATE / CRAFT_UPDATE), so the window counts as hooked once it is; the
-- selection hook paints the detail pane the moment the player picks a recipe.

local hooked = {}

local function hookOnce(name, handler)
    if hooked[name] then return true end
    local hook = global("hooksecurefunc")
    if not callable(hook) or not callable(global(name)) then return false end
    local ok = pcall(hook, name, handler)
    if ok then hooked[name] = true end
    return ok == true
end

local adapter = { id = "classic", addons = { "Blizzard_TradeSkillUI", "Blizzard_CraftUI" } }

function adapter.install(_, addonName)
    local key = WINDOW_OF_ADDON[addonName]
    local spec = key and WINDOWS[key]
    if spec == nil then return false end
    local handler = repaints[key]
    local update = hookOnce(spec.hooks[1], handler)
    hookOnce(spec.hooks[2], handler)
    -- A window another addon loaded and opened before this one started.
    if update then handler() end
    return update
end

BBB:CraftOverlayRegister(adapter)
