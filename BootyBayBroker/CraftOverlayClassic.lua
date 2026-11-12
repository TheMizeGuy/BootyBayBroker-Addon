-- CraftOverlayClassic.lua — cost, sell value and profit inside the legacy profession
-- windows: TradeSkillFrame (Classic Era, TBC, MoP Classic) and the Enchanting CraftFrame.
-- The window adapter half of the overlay; the reads, money, words and widgets are
-- CraftOverlay.lua's, reached through `BBB:CraftOverlayRegister`. One paint
-- (`BBB:CraftOverlayPaint`) draws a cell per visible recipe row and a detail block
-- under the reagents, so the two stand or fall together.
-- Read-only toward Blizzard: the Create button must run DoTradeSkill / DoCraft from
-- untainted code, so this file only post-hooks (`hooksecurefunc`, under pcall), writes no
-- global or Blizzard frame field, and calls only the detail scroll frame's own
-- `UpdateScrollChildRect`, and only when the block's layout changed.

local _, BBB = ...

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
-- The trade-skill and craft windows differ only in names; MoP's extra row regions
-- ($parentCount, $parentNumSkillUps) are read only where they exist.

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
-- The figure sits at the row's right edge, left of MoP's skill-up counter or the craft
-- window's training-point column, and shows only where the gap after the row's text
-- holds it. An unmeasurable row assumes the widest text edge, so it errs toward no figure.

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

-- A row with a figure hands it to its own hover, which says it where the row had no room
-- or the block is switched off (`CraftOverlayRowEnter`): hooked once, post-hook only.
local hovered = setmetatable({}, { __mode = "k" })

local function hoverRow(frame, model, drawn)
    if not callable(BBB.CraftOverlayRowHover) then return end
    pcall(BBB.CraftOverlayRowHover, BBB, frame, model, drawn)
    if model == nil or hovered[frame] or type(frame) ~= "table"
        or not callable(frame.HookScript) then
        return
    end
    hovered[frame] = true
    pcall(frame.HookScript, frame, "OnEnter", function(self)
        if callable(BBB.CraftOverlayRowEnter) then pcall(BBB.CraftOverlayRowEnter, BBB, self) end
    end)
    pcall(frame.HookScript, frame, "OnLeave", function(self)
        if callable(BBB.CraftOverlayRowLeave) then pcall(BBB.CraftOverlayRowLeave, BBB, self) end
    end)
end

-- Paint one row's cell: place it, then show `model` only where it fits.
local function paintRow(entry, model)
    local button, name = entry.button, entry.name
    local cell = BBB:CraftOverlayRowCell(button, CELL_OPTS)
    if cell == nil then return end
    if model == nil then
        cell:Clear()
        hoverRow(button, nil)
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
    hoverRow(button, model, cell:SetFigure(model, edge - right - ROW.GAP))
end

-- ── The detail block ────────────────────────────────────────────────────────
-- Hangs under the shown reagent buttons, two to a row (Blizzard's XML hangs reagent 7
-- under reagent 6, so 7 and 8 make a fourth row); with none, under the label, the
-- description or the icon.

local BLOCK_WIDTH = 280
local BLOCK_GAP = 8
local REAGENT_HEIGHT, REAGENT_SPACING = 41, 2
-- The verdict names its age on its own row where both fit: the pane is short, and the
-- line under the verdict is the one its fold cuts first.
local BLOCK_OPTS = { width = BLOCK_WIDTH, ageInHeadline = true }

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

    -- Every row's money first, then the selected recipe's: one memo, one verdict. A part
    -- the player switched off is not worked out.
    local rows = {}
    local displayed = tonumber(global(spec.displayed)) or 8
    for i = 1, displayed do
        local name = spec.rows .. i
        local button = global(name)
        if type(button) == "table" then
            local entry = { button = button, name = name }
            local index = measure(button, "GetID")
            if paint:ShowsRows() and shown(button) and index ~= nil and index >= 1
                and index <= total then
                entry.result = paint:Math(BBB:CraftReadRecipe(spec.family, index))
            end
            rows[#rows + 1] = entry
        end
    end
    local record, result
    local selected = tonumber(ask(spec.selection))
    if paint:ShowsDetail() and selected ~= nil and selected >= 1 and selected <= total then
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
-- Each window function is post-hooked once per session. The list update is the one every
-- Blizzard path ends on, so the window counts as hooked once that hook is in.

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

-- Both windows painted now; a window not on screen paints nothing (paintWindow).
function adapter.repaint()
    for key in pairs(WINDOWS) do repaints[key]() end
end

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
