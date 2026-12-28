-- Cost, sell value and profit inside the modern profession window (`ProfessionsFrame`, on Retail
-- and WoW Forever). To keep the game's code untainted, use only `hooksecurefunc`, `HookScript` and
-- its callback registries here, and keep notes about its frames in weak-keyed tables, never on the
-- frames.

local _, BBB = ...

-- Loaded on demand, on both clients.
local BLIZZARD_ADDON = "Blizzard_Professions"

-- ── Small guards ────────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

-- Calls a method of a game object; answers `ok, result` and never raises.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if not callable(fn) then return false end
    return pcall(fn, object, ...)
end

-- The client may answer a secret value, which raises in any comparison, hence `BBB.PlainValue`.
local function number(object, method, ...)
    local ok, value = call(object, method, ...)
    value = ok and tonumber(BBB.PlainValue(value)) or nil
    if value == nil or value ~= value then return nil end
    return value
end

local function isShown(object)
    local ok, shown = call(object, "IsShown")
    shown = ok and BBB.PlainValue(shown)
    return ok and (shown == true or shown == 1)
end

local function isVisible(object)
    local ok, visible = call(object, "IsVisible")
    if ok then
        visible = BBB.PlainValue(visible)
        return visible == true or visible == 1
    end
    return isShown(object)
end

local function part(object, key)
    if type(object) ~= "table" then return nil end
    local value = object[key]
    if type(value) == "table" then return value end
    return nil
end

local function rectOf(region)
    local left, right = number(region, "GetLeft"), number(region, "GetRight")
    local top, bottom = number(region, "GetTop"), number(region, "GetBottom")
    if not (left and right and top and bottom) then return nil end
    if right < left or top < bottom then return nil end
    return { left = left, right = right, top = top, bottom = bottom }
end

local function overlaps(a, b)
    return a.left < b.right and a.right > b.left and a.bottom < b.top and a.top > b.bottom
end

local function contents(frame, method)
    if not callable(frame[method]) then return {} end
    local ok, list = pcall(function() return { frame[method](frame) } end)
    return ok and list or {}
end

-- Adds the rectangles of whatever stands on a material row: another addon can hang a figure there
-- that reaches past the row's edge.
local function rowExtras(row, into)
    for _, method in ipairs({ "GetRegions", "GetChildren" }) do
        for _, region in ipairs(contents(row, method)) do
            local rect = type(region) == "table" and isVisible(region) and rectOf(region) or nil
            if rect then into[#into + 1] = rect end
        end
    end
end

-- ── The window off the screen ───────────────────────────────────────────────
--
-- Another addon may keep `ProfessionsFrame` shown but out of sight (alpha 0, or moved off the
-- screen). Nothing is painted then, and a frame of ours checks every SECONDS until it is back.
local HOST = { SECONDS = 0.25 }

function HOST.frame() return rawget(_G, "ProfessionsFrame") end

function HOST.modern()
    if not callable(BBB.GetGameVersion) then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

-- Whether a paint may draw now. True as well for a window that does not read as shown.
function HOST.drawable()
    local window = HOST.frame()
    if type(window) ~= "table" or not HOST.modern() or not isShown(window) then return true end
    if BBB.OnScreen(window, true) then return true end
    HOST.watch()
    return false
end

function HOST.stop()
    local frame = HOST.watcher
    if frame ~= nil then pcall(frame.SetScript, frame, "OnUpdate", nil) end
    HOST.watching = false
end

function HOST.watch()
    if HOST.watching or not isShown(HOST.frame()) then return end
    local frame = HOST.watcher
    if frame == nil then
        local ok, made = pcall(rawget(_G, "CreateFrame") or error, "Frame")
        if not ok or type(made) ~= "table" or not callable(made.SetScript) then return end
        frame, HOST.watcher = made, made
    end
    local waited = 0
    HOST.watching = pcall(frame.SetScript, frame, "OnUpdate", function(_, elapsed)
        waited = waited + (tonumber(elapsed) or 0)
        if waited < HOST.SECONDS then return end
        waited = 0
        local window = HOST.frame()
        if not isShown(window) then return HOST.stop() end
        if not BBB.OnScreen(window, true) then return end
        HOST.stop()
        if callable(HOST.repaint) then pcall(HOST.repaint) end
    end)
end

-- Measured through `UI.TextWidth` where it is loaded: a modern client's `GetStringWidth` answers
-- the width a bounded region was cut to, not the whole string's.
local function stringWidth(region)
    if type(region) ~= "table" then return nil end
    local measure = type(BBB.UI) == "table" and BBB.UI.TextWidth or nil
    if callable(measure) then
        local ok, width = pcall(measure, region, 0)
        if ok and type(width) == "number" and width == width and width >= 0 then
            return width
        end
    end
    return number(region, "GetStringWidth")
end

-- ── What a row or the form shows ────────────────────────────────────────────

-- A tree node answers its data through `GetData`; a flat list hands over the data itself.
local function elementDataOf(elementData)
    if type(elementData) ~= "table" then return nil end
    if callable(elementData.GetData) then
        local ok, data = pcall(elementData.GetData, elementData)
        if ok and type(data) == "table" then return data end
        return nil
    end
    return elementData
end

local function recipeInfoOf(recipeID)
    local api = rawget(_G, "C_TradeSkillUI")
    local fn = type(api) == "table" and api.GetRecipeInfo or nil
    if not callable(fn) then return nil end
    local ok, info = pcall(fn, recipeID)
    if ok and type(info) == "table" then return info end
    return nil
end

-- Retail lists a ranked recipe at its first rank, while the row and the form show the highest rank
-- learnt. This walks `nextRecipeID` to that rank, as the game does.
local RANK_STEPS = 8

local function shownRecipeID(info)
    if type(info) ~= "table" then return nil end
    local id = tonumber(BBB.PlainValue(info.recipeID))
    if id == nil then return nil end
    local nextID, steps = tonumber(BBB.PlainValue(info.nextRecipeID)), 0
    while nextID ~= nil and steps < RANK_STEPS do
        local nextInfo = recipeInfoOf(nextID)
        if nextInfo == nil or BBB.PlainValue(nextInfo.learned) ~= true then break end
        id, nextID, steps = nextID, tonumber(BBB.PlainValue(nextInfo.nextRecipeID)), steps + 1
    end
    return id
end

-- `level` is the recipe level chosen on Retail's form; list rows pass none and get the default.
local function readRecipe(recipeID, level)
    if recipeID == nil or not callable(BBB.CraftReadRecipe) then return nil end
    local opts = level ~= nil and { recipeLevel = level } or nil
    local ok, record = pcall(BBB.CraftReadRecipe, BBB, "modern", recipeID, opts)
    if ok and type(record) == "table" then return record end
    return nil
end

-- On Forever no window event fills the crafting menu's recipe index, so the list on screen does.
-- The core decides whether a walk is due and limits how often.
local function nudge()
    if callable(BBB.CraftKnownNudge) then pcall(BBB.CraftKnownNudge, BBB) end
end

-- Waits a frame, because Forever flashes its crafting page before the overview replaces it. A walk
-- then would read no list and use up the core's once-a-second allowance.
local nudging = setmetatable({}, { __mode = "k" })

local function nudgeWhileShown(region)
    if type(region) ~= "table" or nudging[region] then return end
    local timers = rawget(_G, "C_Timer")
    local after = type(timers) == "table" and timers.After or nil
    if not callable(after) then return end
    nudging[region] = true
    local ok = pcall(after, 0, function()
        nudging[region] = nil
        if isVisible(region) then nudge() end
    end)
    if not ok then nudging[region] = nil end
end

-- ── The recipe list ─────────────────────────────────────────────────────────
--
-- The game narrows `Label` to what its icon and `Count` leave, so a long name fills the row and the
-- figure is then left out.

local ROW = { INSET = 4, GAP = 8, LOCK_GAP = 2, LABEL_LEFT = 21, END = 70, GROUND = 0.6,
    -- The game's own parts of a row.
    PARTS = { "SkillUps", "LockedIcon", "Label", "Count", "SelectedOverlay", "HighlightOverlay" } }
local CELL_OPTS = { height = 14 }

-- Rows that were ever given a cell. Category and divider rows come from the same pool: they are
-- cleared, and never given one.
local celled = setmetatable({}, { __mode = "k" })

local function rowCell(frame, create)
    if not create and not celled[frame] then return nil end
    if not callable(BBB.CraftOverlayRowCell) then return nil end
    local ok, cell = pcall(BBB.CraftOverlayRowCell, BBB, frame, CELL_OPTS)
    if not ok or type(cell) ~= "table" then return nil end
    celled[frame] = true
    return cell
end

local function placeCell(cell, frame)
    local lock = part(frame, "LockedIcon")
    if lock and isShown(lock) then
        cell:Place(lock, "RIGHT", "LEFT", -ROW.LOCK_GAP, 0)
    else
        cell:Place(frame, "RIGHT", "RIGHT", -ROW.INSET, 0)
    end
end

-- How wide a figure may be without touching the game's words, from measured positions or else from
-- the template's offsets. nil where neither can be read, and the figure then shows in full.
local function rowRoom(frame)
    local label, count = part(frame, "Label"), part(frame, "Count")
    local lock = part(frame, "LockedIcon")
    local locked = lock ~= nil and isShown(lock)
    local counted = count ~= nil and isShown(count)

    local textRight = number(label, "GetRight")
    if textRight and counted then
        local countRight = number(count, "GetRight")
        if countRight and countRight > textRight then textRight = countRight end
    end
    local edge
    if locked then edge = number(lock, "GetLeft") else edge = number(frame, "GetRight") end
    if textRight and edge then
        return edge - (locked and ROW.LOCK_GAP or ROW.INSET) - textRight - ROW.GAP
    end

    local width = number(frame, "GetWidth")
    if width == nil then return nil end
    local used = ROW.LABEL_LEFT
        + (number(label, "GetWidth") or stringWidth(label) or 0)
    if counted then used = used + (stringWidth(count) or 0) end
    local right = width - ROW.INSET
    if locked then right = width - (number(lock, "GetWidth") or 0) - ROW.LOCK_GAP end
    return right - used - ROW.GAP
end

local function askPlain(region, method)
    if not callable(region[method]) then return nil end
    local ok, answer = pcall(region[method], region)
    return ok and BBB.PlainValue(answer) or nil
end

-- Whether a region draws in the row's last END units. One nearly as wide as the row is a skin's
-- background, unless it is text aligned to that end.
local function writesAt(region, row)
    local rect = rectOf(region)
    if rect == nil or rect.right <= rect.left then return false end
    local text, side = nil, nil
    if askPlain(region, "GetObjectType") == "FontString" then
        text, side = askPlain(region, "GetText"), askPlain(region, "GetJustifyH")
    end
    if text == "" then return false end
    if rect.right - rect.left >= (row.right - row.left) * ROW.GROUND then return side == "RIGHT" end
    return rect.right > row.right - ROW.END and rect.left < row.right
end

-- Whether a region that is neither the game's nor ours (`own`) draws at the row's end, searching
-- child frames `deep` levels down.
local function endTaken(frame, row, own, deep)
    for _, region in ipairs(contents(frame, "GetRegions")) do
        if type(region) == "table" and not own[region] and isVisible(region) and writesAt(region, row) then
            return true
        end
    end
    for _, child in ipairs(deep > 0 and contents(frame, "GetChildren") or {}) do
        if type(child) == "table" and not own[child] and isVisible(child)
            and endTaken(child, row, own, deep - 1) then
            return true
        end
    end
    return false
end

-- Whether another addon writes at the row's right end, where our figure would cover it.
local function rowTaken(frame, cell)
    local row = rectOf(frame)
    if row == nil then return false end
    local own = { [cell.frame] = true }
    for _, key in ipairs(ROW.PARTS) do
        local region = part(frame, key)
        if region then own[region] = true end
    end
    return endTaken(frame, row, own, 2)
end

-- Only `frame` is set for a category, a divider, padding or an unlearnt recipe.
local function rowEntry(frame, elementData)
    local entry = { frame = frame }
    local data = elementDataOf(elementData)
    local info = type(data) == "table" and data.recipeInfo or nil
    if type(info) ~= "table" or info.learned ~= true then return entry end
    entry.id, entry.difficulty = shownRecipeID(info), info.relativeDifficulty
    entry.record = readRecipe(entry.id)
    return entry
end

-- The game sets a row's OnEnter anew each time it initializes the row, which drops our hook. So a
-- script is hooked again whenever its handler is not the one our hook left, and a hook from an
-- earlier pass stays silent.
local hovered = setmetatable({}, { __mode = "k" })
local HOVER_SCRIPTS = {
    { script = "OnEnter", says = "CraftOverlayRowEnter" },
    { script = "OnLeave", says = "CraftOverlayRowLeave" },
}

local function hoverRow(frame, model, drawn)
    if not callable(BBB.CraftOverlayRowHover) then return end
    pcall(BBB.CraftOverlayRowHover, BBB, frame, model, drawn)
    if model == nil or type(frame) ~= "table" or not callable(frame.HookScript) then return end
    local held = hovered[frame]
    if held == nil then
        held = {}
        hovered[frame] = held
    end
    for _, hook in ipairs(HOVER_SCRIPTS) do
        local readable, now = false, nil
        if callable(frame.GetScript) then readable, now = pcall(frame.GetScript, frame, hook.script) end
        local slot = held[hook.script]
        if slot == nil or not readable or now ~= slot.handler then
            slot = {}
            held[hook.script] = slot
            local mine = slot
            pcall(frame.HookScript, frame, hook.script, function(self)
                if (hovered[self] or {})[hook.script] ~= mine then return end
                if callable(BBB[hook.says]) then pcall(BBB[hook.says], BBB, self) end
            end)
            if callable(frame.GetScript) then
                local ok, left = pcall(frame.GetScript, frame, hook.script)
                slot.handler = ok and left or nil
            end
        end
    end
end

-- What the open window's recipes can still teach, read once per paint.
local function teachingOf(paint)
    if paint.teaching == nil then
        local ok, answer = false, nil
        if callable(BBB.CraftOverlayTeaching) and paint:ShowsRows() then
            ok, answer = pcall(BBB.CraftOverlayTeaching, BBB)
        end
        paint.teaching = ok and type(answer) == "table" and answer or false
    end
    return paint.teaching or nil
end

-- The core needs every row's money worked out before any row's words.
local function drawRows(paint, entries)
    local teaching = teachingOf(paint)
    for _, entry in ipairs(entries) do
        if entry.record and paint:ShowsRows() then entry.math = paint:Math(entry.record) end
    end
    for _, entry in ipairs(entries) do
        local model = entry.record and paint:Row(entry.math,
            teaching and teaching:Chance(entry.id, entry.difficulty) or nil) or nil
        local cell = rowCell(entry.frame, model ~= nil)
        local hover, drawn = nil, false
        if cell then
            if model then
                placeCell(cell, entry.frame)
                hover = model
                -- Words that find no room go on the row's hover instead, and all of them do where
                -- another addon writes at that end.
                if rowTaken(entry.frame, cell) then
                    cell:Clear()
                else
                    drawn = cell:SetFigure(model, rowRoom(entry.frame))
                end
            else
                cell:Clear()
            end
        end
        hoverRow(entry.frame, hover, drawn)
    end
end

local function newPaint()
    if not callable(BBB.CraftOverlayPaint) then return nil end
    local ok, paint = pcall(BBB.CraftOverlayPaint, BBB)
    if ok and type(paint) == "table" then return paint end
    return nil
end

-- A search or a long scroll hands over many rows in one frame, and they share that frame's paint.
local rowPaint = { at = nil, paint = nil }

local function framePaint()
    local fn = rawget(_G, "GetTime")
    local ok, at = false, nil
    if callable(fn) then ok, at = pcall(fn) end
    at = ok and tonumber(BBB.PlainValue(at)) or nil
    if at == nil or at ~= at then return newPaint() end
    if rowPaint.at ~= at or rowPaint.paint == nil then
        rowPaint.at, rowPaint.paint = at, newPaint()
    end
    return rowPaint.paint
end

-- The cells show no age, so the list arms only the removal of figures whose prices end, not the 1 s
-- tick.
local function paintList(box)
    if not HOST.drawable() then
        if isVisible(box) then nudge() end
        return
    end
    local paint = newPaint()
    rowPaint.paint = nil
    if paint == nil then return end
    local entries = {}
    call(box, "ForEachFrame", function(frame, elementData)
        entries[#entries + 1] = rowEntry(frame, elementData)
    end)
    drawRows(paint, entries)
    if callable(BBB.CraftOverlayOwner) and callable(BBB.CraftOverlayArm) then
        local owner = BBB:CraftOverlayOwner(box)
        if owner then
            BBB:CraftOverlayArm(owner, function() paintList(box) end, paint:Drew(), false)
        end
    end
    if isVisible(box) then nudge() end
end

-- At most one pass per frame, and one more LATE seconds on, because another addon may write on the
-- rows after that frame. Rows that arrive while the later pass is due make it arm one more, so only
-- one such timer runs at a time.
local LATE = 0.5
local pending = setmetatable({}, { __mode = "k" })
-- box -> 1 while a later pass is due, 2 when rows have come since it was armed.
local settling = setmetatable({}, { __mode = "k" })

-- Paints the list `delay` seconds on, after `done()`; false where the client has no timer.
local function passAfter(delay, box, done)
    local timers = rawget(_G, "C_Timer")
    local after = type(timers) == "table" and timers.After or nil
    return callable(after) and (pcall(after, delay, function()
        done()
        if isVisible(box) then paintList(box) end
    end))
end

local function lookLater(box)
    if settling[box] then
        settling[box] = 2
        return
    end
    settling[box] = 1
    local armed = passAfter(LATE, box, function()
        local again = settling[box] == 2
        settling[box] = nil
        if again and isVisible(box) then lookLater(box) end
    end)
    if not armed then settling[box] = nil end
end

local function schedulePass(box)
    if pending[box] then return end
    pending[box] = true
    if not passAfter(0, box, function() pending[box] = nil end) then
        pending[box] = nil
        paintList(box)
    end
    lookLater(box)
end

-- Draws this row at once, so a recycled row never shows its last recipe's figure, then schedules a
-- pass over the whole list.
local oneRow = {}

local function onRowInitialized(box, frame, elementData)
    if type(frame) ~= "table" then return end
    local paint = HOST.drawable() and framePaint() or nil
    if paint then
        oneRow[1] = rowEntry(frame, elementData)
        drawRows(paint, oneRow)
        oneRow[1] = nil
    end
    schedulePass(box)
end

-- ── The selected recipe ─────────────────────────────────────────────────────

-- 250 holds the longest translated source line (ruRU) and still fits Forever's form.
local BLOCK_WIDTH = 250
local PAD = 6
local MARGIN = 10
local SCAN_STEP = 6

-- Parts of the game's form that the block must not cover. `occupants` also scans the form's
-- children, which finds the rest where the client answers. A checkbox's words hang off it as `Text`
-- or `text`.
local FORM_PARTS = {
    "OutputIcon", "OutputText", "OutputSubText", "Description", "RequiredTools",
    "RecraftingOutputText", "RecraftingRequiredTools", "RecraftingDescription",
    "Cooldown", "MinimizedCooldown", "RecipeSourceButton", "FirstCraftBonus",
    "FavoriteButton", "Stars", "RecipeLevelBar", "RecipeLevelDropdown", "Reagents",
    "OptionalReagents", "FinishingReagents", "Concentrate", "Details",
    "TrackRecipeCheckbox", "AllocateBestQualityCheckbox", "recraftSlot", "enchantSlot",
    "salvageSlot",
}
local LABEL_KEYS = { "Text", "text", "Label" }
local REAGENT_PARTS = { "Reagents", "OptionalReagents", "FinishingReagents" }

-- form -> { recipeID, dirty, height, where, ... }; `dirty` asks for the block to be placed again.
local forms = setmetatable({}, { __mode = "k" })
-- form -> { holder, block, shelf } | false
local holders = setmetatable({}, { __mode = "k" })

local function formState(form)
    local state = forms[form]
    if state == nil then
        state = { dirty = true, height = 0 }
        forms[form] = state
    end
    return state
end

-- The backing shown only when the block hangs outside the window, where the game world would show
-- through. It uses the client's tooltip art, or a plain dark panel where that is missing.
local SHELF_BG = { 0.06, 0.05, 0.04, 0.94 }
local SHELF_EDGE = { 0.42, 0.36, 0.24, 1 }
local SHELF_ART_PAD = 10

-- Copies `TooltipDefaultLayout` from the game's Blizzard_SharedXML. A point is { point, relative
-- piece or nil for the holder, relative point, x, y }.
local TOOLTIP_ART = {
    { key = "TopLeftCorner", atlas = "Tooltip-NineSlice-CornerTopLeft",
        points = { { "TOPLEFT", nil, "TOPLEFT" } } },
    { key = "TopRightCorner", atlas = "Tooltip-NineSlice-CornerTopRight",
        points = { { "TOPRIGHT", nil, "TOPRIGHT" } } },
    { key = "BottomLeftCorner", atlas = "Tooltip-NineSlice-CornerBottomLeft",
        points = { { "BOTTOMLEFT", nil, "BOTTOMLEFT" } } },
    { key = "BottomRightCorner", atlas = "Tooltip-NineSlice-CornerBottomRight",
        points = { { "BOTTOMRIGHT", nil, "BOTTOMRIGHT" } } },
    { key = "TopEdge", atlas = "_Tooltip-NineSlice-EdgeTop",
        points = { { "TOPLEFT", "TopLeftCorner", "TOPRIGHT" },
            { "TOPRIGHT", "TopRightCorner", "TOPLEFT" } } },
    { key = "BottomEdge", atlas = "_Tooltip-NineSlice-EdgeBottom",
        points = { { "BOTTOMLEFT", "BottomLeftCorner", "BOTTOMRIGHT" },
            { "BOTTOMRIGHT", "BottomRightCorner", "BOTTOMLEFT" } } },
    { key = "LeftEdge", atlas = "!Tooltip-NineSlice-EdgeLeft",
        points = { { "TOPLEFT", "TopLeftCorner", "BOTTOMLEFT" },
            { "BOTTOMLEFT", "BottomLeftCorner", "TOPLEFT" } } },
    { key = "RightEdge", atlas = "!Tooltip-NineSlice-EdgeRight",
        points = { { "TOPRIGHT", "TopRightCorner", "BOTTOMRIGHT" },
            { "BOTTOMRIGHT", "BottomRightCorner", "TOPRIGHT" } } },
    { key = "Center", atlas = "Tooltip-NineSlice-Center", layer = "BACKGROUND",
        points = { { "TOPLEFT", "TopLeftCorner", "BOTTOMRIGHT", -4, 4 },
            { "BOTTOMRIGHT", "BottomRightCorner", "TOPLEFT", 4, -4 } } },
}

local function shelfTexture(holder, color, layer)
    local ok, texture = call(holder, "CreateTexture", nil, layer)
    if not ok or type(texture) ~= "table" then return nil end
    call(texture, "SetColorTexture", color[1], color[2], color[3], color[4])
    call(texture, "Hide")
    return texture
end

-- One physical pixel thick through the theme's hairline where the window kit is loaded, else one
-- unit.
local function shelfEdge(holder, from, to, axis)
    local ui = BBB.UI
    local theme = type(ui) == "table" and type(ui.Theme) == "table" and ui.Theme or nil
    local edge = nil
    if theme ~= nil and callable(theme.hairline) then
        local ok, made = pcall(theme.hairline, holder, { layer = "BORDER", axis = axis,
            points = { { from, holder, from }, { to, holder, to } } })
        if ok and type(made) == "table" then
            edge = made
            call(edge, "SetColorTexture", SHELF_EDGE[1], SHELF_EDGE[2], SHELF_EDGE[3],
                SHELF_EDGE[4])
            call(edge, "Hide")
        end
    end
    if edge == nil then
        edge = shelfTexture(holder, SHELF_EDGE, "BORDER")
        if edge == nil then return nil end
        call(edge, "SetPoint", from, holder, from, 0, 0)
        call(edge, "SetPoint", to, holder, to, 0, 0)
        call(edge, axis == "w" and "SetWidth" or "SetHeight", 1)
    end
    return edge
end

local function atlasKnown(name)
    local api = rawget(_G, "C_Texture")
    local fn = type(api) == "table" and api.GetAtlasInfo or nil
    if not callable(fn) then return false end
    local ok, info = pcall(fn, name)
    return ok and type(info) == "table"
end

local function tooltipGround(texture)
    local color = rawget(_G, "TOOLTIP_DEFAULT_BACKGROUND_COLOR")
    if type(color) ~= "table" or not callable(color.GetRGB) then return end
    local ok, r, g, b = pcall(color.GetRGB, color)
    if ok and type(r) == "number" and type(g) == "number" and type(b) == "number" then
        call(texture, "SetVertexColor", r, g, b, 1)
    end
end

-- nil where any atlas is missing: half a frame is never shown.
local function tooltipShelf(holder)
    for _, piece in ipairs(TOOLTIP_ART) do
        if not atlasKnown(piece.atlas) then return nil end
    end
    local made, shelf = {}, {}
    for _, piece in ipairs(TOOLTIP_ART) do
        local ok, texture = call(holder, "CreateTexture", nil, piece.layer or "BORDER")
        if not ok or type(texture) ~= "table" then return nil end
        call(texture, "Hide")
        if not call(texture, "SetAtlas", piece.atlas, true) then return nil end
        for _, spot in ipairs(piece.points) do
            local relative = spot[2] and made[spot[2]] or holder
            call(texture, "SetPoint", spot[1], relative, spot[3], spot[4] or 0, spot[5] or 0)
        end
        if piece.key == "Center" then tooltipGround(texture) end
        made[piece.key] = texture
        shelf[#shelf + 1] = texture
    end
    shelf.art = true
    return shelf
end

local function buildShelf(holder)
    local art = tooltipShelf(holder)
    if art ~= nil then return art end
    local shelf = {}
    local bg = shelfTexture(holder, SHELF_BG, "BACKGROUND")
    if bg then
        call(bg, "SetAllPoints", holder)
        shelf[#shelf + 1] = bg
    end
    local edges = {
        { "TOPLEFT", "TOPRIGHT", "h" }, { "BOTTOMLEFT", "BOTTOMRIGHT", "h" },
        { "TOPLEFT", "BOTTOMLEFT", "w" }, { "TOPRIGHT", "BOTTOMRIGHT", "w" },
    }
    for _, spec in ipairs(edges) do
        local edge = shelfEdge(holder, spec[1], spec[2], spec[3])
        if edge then shelf[#shelf + 1] = edge end
    end
    return shelf
end

local function showShelf(held, on)
    for _, texture in ipairs(held.shelf) do call(texture, on and "Show" or "Hide") end
end

-- Parented to the form, so it shows and hides with the crafting page. `false` in `holders` marks a
-- build that failed and is not tried again.
local function detailHolder(form)
    local held = holders[form]
    if held ~= nil then return held or nil end
    holders[form] = false
    local create = rawget(_G, "CreateFrame")
    if not callable(create) or not callable(BBB.CraftOverlayDetailBlock) then return nil end
    local ok, holder = pcall(create, "Frame", nil, form)
    if not ok or type(holder) ~= "table" then return nil end
    call(holder, "SetSize", BLOCK_WIDTH + 2 * PAD, 2 * PAD)
    call(holder, "SetPoint", "TOPLEFT", form, "TOPLEFT", 0, 0)
    call(holder, "Hide")
    local okBlock, block = pcall(BBB.CraftOverlayDetailBlock, BBB, holder, {
        width = BLOCK_WIDTH, anchor = holder, point = "TOPLEFT",
        relativePoint = "TOPLEFT", x = PAD, y = -PAD, switch = true, settings = true,
    })
    if not okBlock or type(block) ~= "table" then return nil end
    held = { holder = holder, block = block, shelf = buildShelf(holder), pad = PAD }
    holders[form] = held
    return held
end

local function padHolder(held, height, pad)
    held.w, held.h = BLOCK_WIDTH + 2 * pad, height + 2 * pad
    call(held.holder, "SetSize", held.w, held.h)
    if held.pad ~= pad then
        held.pad = pad
        call(held.block, "Place", held.holder, "TOPLEFT", "TOPLEFT", pad, -pad)
    end
end

-- Rectangles of everything the form shows, without `holder`, the regions in `skip` (their words
-- still count) and anything covering 60% of the form, which is background art. Also answers how
-- many shown regions gave no rectangle.
local function occupants(form, holder, formRect, skip)
    local out, seen, unread = {}, {}, 0
    local area = (formRect.right - formRect.left) * (formRect.top - formRect.bottom)
    local function add(region)
        if type(region) ~= "table" or seen[region] or region == holder then return end
        seen[region] = true
        if skip and skip[region] then return end
        if not isVisible(region) then return end
        local rect = rectOf(region)
        if rect == nil then
            unread = unread + 1
            return
        end
        local size = (rect.right - rect.left) * (rect.top - rect.bottom)
        if size <= 0 or size >= area * 0.6 then return end
        out[#out + 1] = rect
    end
    local function addWithWords(region)
        add(region)
        if type(region) == "table" then
            for _, key in ipairs(LABEL_KEYS) do add(part(region, key)) end
        end
    end
    for _, key in ipairs(FORM_PARTS) do addWithWords(part(form, key)) end
    for _, method in ipairs({ "GetChildren", "GetRegions" }) do
        if callable(form[method]) then
            local ok, list = pcall(function() return { form[method](form) } end)
            if ok then
                for _, region in ipairs(list) do addWithWords(region) end
            end
        end
    end
    return out, unread
end

local function reagentExtent(form)
    local extent = nil
    for _, key in ipairs(REAGENT_PARTS) do
        local container = part(form, key)
        local rect = container and isShown(container) and rectOf(container) or nil
        if rect then
            if extent == nil then
                extent = { left = rect.left, right = rect.right, top = rect.top,
                    bottom = rect.bottom }
            else
                if rect.left < extent.left then extent.left = rect.left end
                if rect.right > extent.right then extent.right = rect.right end
                if rect.top > extent.top then extent.top = rect.top end
                if rect.bottom < extent.bottom then extent.bottom = rect.bottom end
            end
        end
    end
    return extent
end

-- The window and the tabs on its right edge (Forever's profession tabs).
function HOST.withTabs()
    local window = HOST.frame()
    local out, tabs = { window }, { part(window, "ProfessionsOverviewTab") }
    for _, tab in ipairs(part(window, "rightProfessionTabs") or {}) do tabs[#tabs + 1] = tab end
    for _, tab in ipairs(tabs) do
        if isVisible(tab) then out[#out + 1] = tab end
    end
    return out
end

-- Right of the window and of any tab on its edge.
local function outsideLeft(formRect)
    local edge = formRect.right
    for _, frame in ipairs(HOST.withTabs()) do
        local rect = rectOf(frame)
        if rect and rect.right > edge then edge = rect.right end
    end
    return edge + 4
end

-- The offset is kept so that `stripRoom` can work out the holder's place from the form's.
local function anchorHolder(held, form, x, y)
    held.x, held.y = x, y
    call(held.holder, "ClearAllPoints")
    call(held.holder, "SetPoint", "TOPLEFT", form, "TOPLEFT", x, y)
end

-- Places the holder at the first free spot: under Retail's quality panel, below the materials,
-- beside them, down the form's right side, else on the shelf outside the window. Answers the spot's
-- name. `beside` holds the material cells' rectangles, to keep clear of. A form that cannot be
-- measured gets a place below the materials.
local function placeHolder(form, held, height, beside)
    local width = BLOCK_WIDTH + 2 * PAD
    local tall = height + 2 * PAD
    padHolder(held, height, PAD)

    local formRect = rectOf(form)
    if formRect ~= nil then
        local bounds = { left = formRect.left + MARGIN, right = formRect.right - MARGIN,
            top = formRect.top - MARGIN, bottom = formRect.bottom + MARGIN }
        local taken = occupants(form, held.holder, formRect)
        for _, rect in ipairs(beside or {}) do taken[#taken + 1] = rect end
        local function try(left, top)
            local rect = { left = left, right = left + width, top = top,
                bottom = top - tall }
            if rect.left < bounds.left or rect.right > bounds.right
                or rect.top > bounds.top or rect.bottom < bounds.bottom then
                return nil
            end
            for _, other in ipairs(taken) do
                if overlaps(rect, other) then return nil end
            end
            return rect
        end

        local spot, where = nil, nil
        local details = part(form, "Details")
        local detailsRect = details and isVisible(details) and rectOf(details) or nil
        if detailsRect then
            spot = try(detailsRect.right - width, detailsRect.bottom - MARGIN)
            where = "details"
        end
        local extent = reagentExtent(form)
        if spot == nil and extent then
            spot, where = try(extent.left - PAD, extent.bottom - MARGIN + PAD), "below"
        end
        if spot == nil and extent then
            spot, where = try(extent.right + MARGIN, extent.top + PAD), "beside"
        end
        if spot == nil then
            local x = bounds.right - width
            local y = extent and (extent.top + PAD) or bounds.top
            if y > bounds.top then y = bounds.top end
            while spot == nil and y - tall >= bounds.bottom do
                spot, where = try(x, y), "right"
                y = y - SCAN_STEP
            end
        end
        if spot then
            anchorHolder(held, form, spot.left - formRect.left, spot.top - formRect.top)
            showShelf(held, false)
            return where
        end
        padHolder(held, height, held.shelf.art and SHELF_ART_PAD or PAD)
        anchorHolder(held, form, outsideLeft(formRect) - formRect.left, 0)
        showShelf(held, true)
        return "outside"
    end

    showShelf(held, false)
    held.x, held.y = nil, nil
    call(held.holder, "ClearAllPoints")
    local below = nil
    for _, key in ipairs({ "OptionalReagents", "Reagents", "Description" }) do
        local region = part(form, key)
        if region and isShown(region) then
            below = region
            break
        end
    end
    if below then
        call(held.holder, "SetPoint", "TOPLEFT", below, "BOTTOMLEFT", -PAD, -MARGIN + PAD)
    else
        call(held.holder, "SetPoint", "TOPLEFT", form, "TOPLEFT", 28 - PAD, -120)
    end
    return "default"
end

-- The block keeps every figure's source and age, so with no room inside it moves out rather than
-- shrinks. Answers the height and the place.
local function fitBlock(form, held, detail, beside)
    local height = held.block:SetDetail(detail)
    return height, placeHolder(form, held, height, beside)
end

-- ── The selected recipe's materials ─────────────────────────────────────────
--
-- Each material's cost stands beside its own row in the game's list. Where any row has no free room
-- to its right, or the cost is incomplete, the block lists the materials instead, each with its own
-- source and age.

-- No gap of its own: the game's row ends six units past its name's box.
local PART_GAP = 0

-- material row -> the core's cell | false
local partCells = setmetatable({}, { __mode = "k" })

local function partCell(slot)
    local held = partCells[slot]
    if held ~= nil then return held or nil end
    partCells[slot] = false
    if not callable(BBB.CraftOverlayPartCell) then return nil end
    local ok, cell = pcall(BBB.CraftOverlayPartCell, BBB, slot)
    if not ok or type(cell) ~= "table" then return nil end
    partCells[slot] = cell
    return cell
end

local function clearParts()
    for _, cell in pairs(partCells) do
        if cell then cell:Clear() end
    end
end

-- The material rows on the form, each with the set of item ids its slot takes.
local function materialRows(form)
    local out = {}
    local ok, slots = call(form, "GetSlots")
    if not ok or type(slots) ~= "table" then return out end
    for _, slot in ipairs(slots) do
        if type(slot) == "table" and isShown(slot) then
            local ids = {}
            local okSchematic, schematic = call(slot, "GetReagentSlotSchematic")
            local reagents = okSchematic and type(schematic) == "table" and schematic.reagents
                or nil
            for _, reagent in ipairs(type(reagents) == "table" and reagents or {}) do
                local id = type(reagent) == "table"
                    and tonumber(BBB.PlainValue(reagent.itemID)) or nil
                if id ~= nil then ids[id] = true end
            end
            out[#out + 1] = { slot = slot, ids = ids }
        end
    end
    return out
end

-- Lets a repaint that changes no word skip the measuring.
local function partsKey(parts)
    local words = {}
    for index, model in ipairs(parts) do
        words[index] = ("%s:%s:%s"):format(tostring(model.itemId), tostring(model.money),
            tostring(model.each))
    end
    return table.concat(words, "|")
end

-- Answers `{ cell, slot, rect, model }` for each material, or nil when any one has no row, cell or
-- rectangle.
local function matchParts(rows, parts)
    local claimed, out = {}, {}
    for _, model in ipairs(parts) do
        local entry = nil
        for _, candidate in ipairs(rows) do
            if not claimed[candidate.slot] and candidate.ids[model.itemId] then
                entry = candidate
                break
            end
        end
        local cell = entry and partCell(entry.slot) or nil
        local rect = cell and rectOf(entry.slot) or nil
        if rect == nil then return nil end
        claimed[entry.slot] = true
        out[#out + 1] = { cell = cell, slot = entry.slot, rect = rect, model = model }
    end
    return out
end

-- Draws the materials beside their rows and answers the cells' rectangles; nil, with every cell
-- cleared, where they do not all fit.
local function layParts(form, held, state, detail)
    local parts = type(detail) == "table" and detail.costed == true and detail.parts or nil
    if type(parts) ~= "table" or #parts == 0 then
        clearParts()
        state.partsKey, state.parts, state.partRects = nil, nil, nil
        return nil
    end
    local key = partsKey(parts)
    if not state.dirty and state.partsKey == key and state.parts ~= nil then
        -- The game or another addon can move the rows without an event we hear (a description that
        -- loads late), so compare each row's place on the form.
        local formLeft, formTop = number(form, "GetLeft"), number(form, "GetTop")
        for _, entry in ipairs(state.parts) do
            local left, top = number(entry.slot, "GetLeft"), number(entry.slot, "GetTop")
            if left == nil or top == nil or formLeft == nil or formTop == nil
                or math.abs((left - formLeft) - entry.dx) > 0.5
                or math.abs((top - formTop) - entry.dy) > 0.5 then
                state.dirty = true
            end
        end
    end
    if not state.dirty and state.partsKey == key then
        -- Same words, same places: only the ages on the hover may have changed.
        for index, entry in ipairs(state.parts or {}) do entry.cell:Refresh(parts[index]) end
        return state.partRects
    end
    clearParts()
    state.partsKey, state.parts, state.partRects = key, nil, nil
    -- The block must be placed again around the new cells.
    state.dirty = true
    local formRect = rectOf(form)
    local rows = formRect and materialRows(form) or nil
    local laid = rows and matchParts(rows, parts) or nil
    if laid == nil then return nil end
    local width = 0
    for _, entry in ipairs(laid) do
        local needed = entry.cell:SetPart(entry.model)
        if needed > width then width = needed end
    end
    local extent = reagentExtent(form)
    -- A row's container is as wide as its heading, so it is no obstacle here; the rows themselves
    -- are.
    local containers = {}
    for _, name in ipairs(REAGENT_PARTS) do
        local container = part(form, name)
        if container then containers[container] = true end
    end
    local taken = occupants(form, held.holder, formRect, containers)
    for _, row in ipairs(rows) do
        local rect = rectOf(row.slot)
        if rect then taken[#taken + 1] = rect end
        rowExtras(row.slot, taken)
    end
    local rects = {}
    for _, entry in ipairs(laid) do
        local left = entry.rect.right + PART_GAP
        local right = left + width
        if extent and extent.left + BLOCK_WIDTH > right then right = extent.left + BLOCK_WIDTH end
        local middle = (entry.rect.top + entry.rect.bottom) / 2
        local half = entry.cell:Height() / 2
        local rect = { left = left, right = right, top = middle + half, bottom = middle - half }
        local free = rect.right <= formRect.right - MARGIN
        for _, other in ipairs(taken) do
            if free and overlaps(rect, other) then free = false end
        end
        if not free then
            for _, shown in ipairs(laid) do shown.cell:Clear() end
            return nil
        end
        entry.width = right - left
        rects[#rects + 1] = rect
    end
    for _, entry in ipairs(laid) do
        entry.cell:Place(entry.slot, PART_GAP, entry.width)
        entry.dx, entry.dy = entry.rect.left - formRect.left, entry.rect.top - formRect.top
    end
    state.parts, state.partRects = laid, rects
    return rects
end

-- Read afresh, because the window may have moved since the cells were laid.
local function cellRects(state, laid)
    if laid == nil then return nil end
    local out = {}
    for _, entry in ipairs(state.parts or {}) do
        local rect = rectOf(entry.cell.frame)
        if rect == nil then return laid end
        out[#out + 1] = rect
    end
    return out
end

-- nil on Forever, which has no recipe levels.
local function formLevel(form)
    local ok, raw = call(form, "GetCurrentRecipeLevel")
    if not ok or type(raw) == "nil" then return nil, ok end
    local level = tonumber(BBB.PlainValue(raw))
    if level == nil or level ~= level then return nil, false end
    return level, true
end

-- ── The strip ───────────────────────────────────────────────────────────────
--
-- Under the block: the next craft, then the open profession's known recipes with the most profit
-- per craft. Ranking walks the window's whole list, PER_TURN ids a frame and never inside a paint;
-- a paint prices only the KEEP best again, so the strip's figures match the rows'. FOOT is the
-- space kept clear under the last line.

local BEST = { LINES = 3, KEEP = 6, PER_TURN = 25, REFRESH = 60, NARROW = 180, FOOT = 6,
    INSIDE = { details = true, below = true, beside = true, right = true } }

local function clockNow()
    local fn = rawget(_G, "GetTime")
    if not callable(fn) then return nil end
    local ok, at = pcall(fn)
    at = ok and tonumber(BBB.PlainValue(at)) or nil
    if at == nil or at ~= at then return nil end
    return at
end

-- The recipe ids in the window's list, with its search and filters applied, and a signature that
-- changes when they do. Retail lists every expansion's.
local function bestCandidates()
    local api = rawget(_G, "C_TradeSkillUI")
    if type(api) ~= "table" then return {}, "" end
    local list = api.GetFilteredRecipeIDs
    if not callable(list) then list = api.GetAllRecipeIDs end
    if not callable(list) then return {}, "" end
    local ok, ids = pcall(list)
    ids = ok and BBB.PlainValue(ids) or nil
    if type(ids) ~= "table" then return {}, "" end
    local out, sum, most = {}, 0, BBB.StoredBound(BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE, 4000)
    for _, value in ipairs(ids) do
        if #out >= most then break end
        local id = tonumber(BBB.PlainValue(value))
        if id ~= nil and id == id then
            out[#out + 1] = id
            sum = (sum + id) % 2147483647
        end
    end
    return out, #out .. ":" .. sum
end

local function bestOrder(a, b)
    if a.copper ~= b.copper then return a.copper > b.copper end
    if a.name ~= b.name then return tostring(a.name) < tostring(b.name) end
    return (tonumber(a.recipeID) or 0) < (tonumber(b.recipeID) or 0)
end

-- One turn of the walk. Several ranks of a recipe lead to the same shown id, so `seen` counts it
-- once. A changed `epoch` means a newer walk has replaced this one.
local function bestTurn(form, best, epoch)
    if best.epoch ~= epoch then return end
    local walk = best.walk
    if walk == nil or not isVisible(form) then
        best.running = false
        return
    end
    local paint = walk.paint
    local last = math.min(#walk.ids, walk.cursor + BEST.PER_TURN - 1)
    for index = walk.cursor, last do
        local info = recipeInfoOf(walk.ids[index])
        if type(info) == "table" and BBB.PlainValue(info.learned) == true then
            local id = shownRecipeID(info)
            if id ~= nil and not walk.seen[id] then
                walk.seen[id] = true
                local record = readRecipe(id)
                local line = record and paint:BestLine(record, paint:Math(record)) or nil
                if line then
                    walk.found[#walk.found + 1] = line
                    table.sort(walk.found, bestOrder)
                    walk.found[BEST.KEEP + 1] = nil
                end
            end
        end
    end
    walk.cursor = last + 1
    if walk.cursor <= #walk.ids then
        if not BEST.after(form, best, epoch) then best.running = false end
        return
    end
    local ranked = {}
    if paint:Usable() then
        for index, line in ipairs(walk.found) do ranked[index] = line.recipeID end
    end
    best.running, best.walk = false, nil
    best.ranked, best.key, best.line, best.at = ranked, walk.key, walk.line, clockNow()
    if callable(BEST.paint) then pcall(BEST.paint, form) end
end

-- false where the client has no timer.
function BEST.after(form, best, epoch)
    local timers = rawget(_G, "C_Timer")
    local after = type(timers) == "table" and timers.After or nil
    if not callable(after) then return false end
    return (pcall(after, 0, function()
        if not pcall(bestTurn, form, best, epoch) then best.running = false end
    end))
end

local function bestWalk(form, best, key, line, ids)
    if best.running and best.walk ~= nil and best.walk.key == key then return end
    local paint = newPaint()
    if paint == nil then return end
    best.epoch = best.epoch + 1
    best.walk = { key = key, line = line, ids = ids, cursor = 1, seen = {}, found = {},
        paint = paint }
    best.running = true
    if not BEST.after(form, best, best.epoch) then
        best.running, best.walk = false, nil
        best.ranked, best.key, best.line, best.at = {}, key, line, clockNow()
    end
end

-- The last walk's ids stand while a new walk runs for the same profession, never for another.
local function bestRanked(form, state, paint)
    local best = state.best
    if best == nil then
        best = { ranked = {}, epoch = 0 }
        state.best = best
    end
    local ids, signature = bestCandidates()
    if #ids == 0 then return {} end
    local line = nil
    if callable(BBB.CraftOpenLine) then
        local ok, name = pcall(BBB.CraftOpenLine, BBB)
        if ok and type(name) == "string" then line = name end
    end
    local key = table.concat({ tostring(line), tostring(paint:Basis()), signature }, "|")
    local now = clockNow()
    if best.key ~= key or best.at == nil or (now ~= nil and now - best.at >= BEST.REFRESH) then
        bestWalk(form, best, key, line, ids)
    end
    if best.line ~= line then return {} end
    return best.ranked or {}
end

-- `named` is the recipe that a line above already names.
local function bestLines(form, state, paint, named)
    local lines = {}
    for _, id in ipairs(bestRanked(form, state, paint)) do
        local record = id ~= named and readRecipe(id) or nil
        local line = record and paint:BestLine(record, paint:Math(record)) or nil
        if line then lines[#lines + 1] = line end
    end
    table.sort(lines, bestOrder)
    for index = #lines, BEST.LINES + 1, -1 do lines[index] = nil end
    return lines
end

-- How many of `count` lines fit under the holder, each in a band at least NARROW wide that is clear
-- of the form's parts and the material cells. nil where none fits, unless `alone` allows the
-- heading by itself. Answers `{ lines, width, reach }`: `width` is clear on every line, and
-- `reach[i]` is how far line i alone may run, set only when every shown region could be measured.
local function stripRoom(form, held, strip, count, beside, alone)
    local formRect = rectOf(form)
    if formRect == nil or held.x == nil or held.y == nil or held.w == nil then return nil end
    local left, top = formRect.left + held.x, formRect.top + held.y - held.h
    if left < formRect.left + MARGIN then return nil end
    local taken, unread = occupants(form, held.holder, formRect)
    for _, rect in ipairs(beside or {}) do taken[#taken + 1] = rect end
    -- The clear width between two depths below the holder.
    local function band(from, to)
        local right = formRect.right - MARGIN
        for _, other in ipairs(taken) do
            if other.bottom < top - from and other.top > top - to and other.right > left
                and other.left < right then
                right = other.left
            end
        end
        return right - left - 2 * PAD
    end
    local room = { lines = 0, width = held.w - 2 * PAD, reach = {} }
    for index = 0, count do
        local from, to = index > 0 and strip:Height(index - 1) or 0, strip:Height(index)
        local clear = top - to >= formRect.bottom + BEST.FOOT and band(from, to) or 0
        if clear < BEST.NARROW then
            if index == 0 then return nil end
            break
        end
        room.lines, room.width = index, math.min(room.width, clear)
        room.reach[index] = unread == 0 and clear or nil
    end
    if room.lines == 0 and not alone then return nil end
    return room
end

-- Opens this addon's own window beside the game's. Never ask the client to open a recipe: that
-- would shut the window the player stands in.
function BEST.pick(model)
    if callable(BBB.CraftOverlayGo) then pcall(BBB.CraftOverlayGo, BBB, model.go, model.key, HOST.withTabs()) end
end

function BEST.strip(held)
    if held.best ~= nil then return held.best or nil end
    held.best = false
    if not callable(BBB.CraftOverlayBestStrip) then return nil end
    local ok, strip = pcall(BBB.CraftOverlayBestStrip, BBB, held.holder, { onPick = BEST.pick })
    if ok and type(strip) == "table" then held.best = strip end
    return held.best or nil
end

-- `leads.way` comes last, so it takes only room nothing else wants, and only when prices are
-- usable: without them it leads to an empty page. On the shelf, the holder grows to fit the strip.
local function drawStrip(form, held, state, paint, beside)
    local strip = BEST.strip(held)
    if strip == nil then return end
    local shelved = state.where == "outside"
    if shelved then padHolder(held, state.height, held.pad) end
    if paint == nil or state.height <= 0 or not paint:ShowsBest()
        or not (shelved or BEST.INSIDE[state.where]) then
        strip:Clear()
        return
    end
    local ok, leads = false, nil
    if callable(BBB.CraftOverlayLeads) then ok, leads = pcall(BBB.CraftOverlayLeads, BBB) end
    leads = ok and type(leads) == "table" and leads or {}
    local lines = { leads.next }
    if paint:Usable() then
        for _, line in ipairs(bestLines(form, state, paint, leads.next and leads.next.recipe)) do
            lines[#lines + 1] = line
        end
        lines[#lines + 1] = leads.way
    end
    local room = nil
    if #lines > 0 or leads.learn ~= nil then
        room = shelved and { width = BLOCK_WIDTH, lines = #lines }
            or stripRoom(form, held, strip, #lines, beside, leads.learn ~= nil)
    end
    if room == nil then
        strip:Clear()
        return
    end
    for index = #lines, room.lines + 1, -1 do lines[index] = nil end
    local height = strip:SetLines(lines, leads.learn, room)
    if shelved then
        padHolder(held, state.height + PAD + height, held.pad)
        strip:Place(held.block.frame, 0, -PAD)
    else
        strip:Place(held.holder, PAD)
    end
end

-- A click can beat the scheduled paint. Compare the whole allocation, including Concentration.
local function matchesForm(form, record)
    local level, readable = formLevel(form)
    if not readable or level ~= record.recipeLevel or not isVisible(form) then return false end
    local txn = BBB.PlainValue(BBB.ClientCall(form.GetTransaction, form))
    if type(txn) ~= "table" or number(txn, "GetRecipeID") ~= record.recipeID
        or BBB.PlainValue(BBB.ClientCall(txn.IsRecraft, txn)) ~= false then return false end
    local plan = BBB:CraftQualityRead(record.key, nil, nil, form, record.recipeLevel)
    return plan ~= nil and plan.token == record.allocation.token
end

-- Places the block again only when the form's layout may have moved (`dirty`) the block's height
-- changed, or the material cells came or went.
local function paintForm(form)
    if not HOST.drawable() then
        formState(form).dirty = true
        return
    end
    local held = detailHolder(form)
    if held == nil then return end
    local state = formState(form)
    local paint = newPaint()
    local detail = nil
    if state.recipeID and paint and paint:ShowsDetail() then
        local level, readable = formLevel(form)
        local record = readRecipe(state.recipeID, level)
        if record and (not record.qualityRecipe or readable) then
            if record.qualityRecipe then
                record.form, record.recipeLevel = form, level
                record.matchesForm = function() return matchesForm(form, record) end
            end
            detail = paint:Detail(record, paint:Math(record))
            record.form = nil
        end
    end
    local beside = layParts(form, held, state, detail)
    if detail ~= nil and beside == nil then paint:PartLines(detail) end
    local height = held.block:SetDetail(detail)
    if height > 0 then
        if state.dirty or state.height ~= height or state.where == nil
            or state.beside ~= (beside ~= nil) then
            height, state.where = fitBlock(form, held, detail, cellRects(state, beside))
            state.dirty = false
        end
        state.height, state.beside = height, beside ~= nil
        call(held.holder, "Show")
    else
        state.height = 0
        call(held.holder, "Hide")
    end
    drawStrip(form, held, state, paint, cellRects(state, beside))
    if paint then
        paint:Finish(held.block.frame, function() paintForm(form) end)
    elseif callable(BBB.CraftOverlayStandDown) then
        BBB:CraftOverlayStandDown(held.block.frame)
    end
end
BEST.paint = paintForm

-- Waits a frame, because the game reports an allocation while its quality dialog still covers the
-- rows and hides the dialog only after its callback returns.
local formPending = setmetatable({}, { __mode = "k" })

local function scheduleForm(form)
    formState(form).dirty = true
    if formPending[form] then return end
    local timers = rawget(_G, "C_Timer")
    local after = type(timers) == "table" and timers.After or nil
    if not callable(after) then
        pcall(paintForm, form)
        return
    end
    formPending[form] = true
    local ok = pcall(after, 0, function()
        formPending[form] = nil
        if isVisible(form) then pcall(paintForm, form) end
    end)
    if not ok then
        formPending[form] = nil
        pcall(paintForm, form)
    end
end

-- The game fills in an uncached description after Init and lays the form out again with no event we
-- hear, so the form is painted twice more after each Init.
local SETTLE_AFTER = { 0.5, 2 }

local function settleForm(form)
    local timers = rawget(_G, "C_Timer")
    local after = type(timers) == "table" and timers.After or nil
    if not callable(after) then return end
    local state = formState(form)
    state.settle = (state.settle or 0) + 1
    local turn = state.settle
    for _, delay in ipairs(SETTLE_AFTER) do
        pcall(after, delay, function()
            if state.settle ~= turn or not isVisible(form) then return end
            state.dirty = true
            pcall(paintForm, form)
        end)
    end
end

local function onFormInit(form, info, isRecraftOverride)
    local state = formState(form)
    state.recipeID = nil
    state.dirty = true
    -- A recraft remakes a crafted item, not a craft from the listed materials, so nothing is drawn
    -- over it. The game's Init decides it from more than its arguments and stores it as `isRecraft`.
    if type(info) == "table" and info.isRecraft ~= true and isRecraftOverride ~= true
        and form.isRecraft ~= true then
        state.recipeID = shownRecipeID(info)
    end
    paintForm(form)
    if state.recipeID ~= nil then nudgeWhileShown(form) end
end

local function onFormResized(form)
    local state = forms[form]
    local held = holders[form]
    if not state or not held or state.height <= 0 then return end
    state.dirty = true
    paintForm(form)
end

-- ── Hooks ───────────────────────────────────────────────────────────────────

-- Guards against hooking twice: the core offers an addon again until an install answers true.
local hooked = setmetatable({}, { __mode = "k" })

-- Read off the mixin's generated event table, or off the frame's own copy.
local function eventName(mixinName, object, name)
    local mixin = rawget(_G, mixinName)
    local events = type(mixin) == "table" and mixin.Event or nil
    local value = type(events) == "table" and events[name] or nil
    if type(value) ~= "string" then
        events = type(object) == "table" and object.Event or nil
        value = type(events) == "table" and events[name] or nil
    end
    if type(value) == "string" then return value end
    return nil
end

local function hookList(box)
    if hooked[box] then return true end
    local event = eventName("ScrollBoxListMixin", box, "OnInitializedFrame")
    if event == nil or not callable(box.RegisterCallback) then return false end
    -- The registry keeps one callback per owner and event, so the owner is a table of ours.
    local owner = {}
    local ok = pcall(box.RegisterCallback, box, event, function(_, frame, elementData)
        onRowInitialized(box, frame, elementData)
    end, owner)
    if not ok then return false end
    hooked[box] = true
    -- The window may have been open before the hook went in.
    paintList(box)
    return true
end

local function hookForm(form)
    if hooked[form] then return true end
    local hook = rawget(_G, "hooksecurefunc")
    if not callable(hook) or not callable(form.Init) then return false end
    -- `pcall` keeps a fault of ours out of the game's Init. Another addon's hook may run after this
    -- one and draw on the rows, so the form is painted again on the next frame.
    local ok = pcall(hook, form, "Init", function(self, info, isRecraftOverride)
        pcall(onFormInit, self, info, isRecraftOverride)
        if type(info) == "table" then
            pcall(scheduleForm, self)
            pcall(settleForm, self)
        end
    end)
    if not ok then return false end
    hooked[form] = true
    local function watch(name)
        local event = eventName("ProfessionsRecipeSchematicFormMixin", form, name)
        if event ~= nil and callable(form.RegisterCallback) then
            pcall(form.RegisterCallback, form, event, function() pcall(scheduleForm, form) end, {})
        end
    end
    watch("AllocationsModified")
    if callable(BBB.CraftQualityRead) then
        watch("UseBestQualityModified")
        -- Concentration is announced for every transaction, including order forms.
        local registry = rawget(_G, "EventRegistry")
        if type(registry) == "table" and callable(registry.RegisterCallback) then
            pcall(registry.RegisterCallback, registry, "Professions.TransactionUpdated", function(_, changed)
                changed = BBB.PlainValue(changed)
                if type(changed) == "table" and isVisible(form)
                    and rawequal(changed, BBB.PlainValue(BBB.ClientCall(form.GetTransaction, form))) then
                    pcall(scheduleForm, form)
                end
            end, {})
        end
    end
    if callable(form.HookScript) then
        pcall(form.HookScript, form, "OnSizeChanged", function(self)
            pcall(onFormResized, self)
        end)
    end
    -- The window may have been open before the hook went in.
    local okInfo, info = call(form, "GetRecipeInfo")
    if okInfo and type(info) == "table" then
        pcall(onFormInit, form, info, nil)
        pcall(scheduleForm, form)
    end
    return true
end

-- Forever's overview hands the window back to the crafting page on a profession click, so the page
-- coming into view repaints both the list and the form.
local function hookPage(page, box, form)
    if hooked[page] then return true end
    if not callable(page.HookScript) then return false end
    local ok = pcall(page.HookScript, page, "OnShow", function()
        if callable(BBB.CraftOverlayVisit) then pcall(BBB.CraftOverlayVisit, BBB) end
        if type(box) == "table" and hooked[box] then schedulePass(box) end
        if type(form) == "table" and hooked[form] then
            formState(form).dirty = true
            pcall(paintForm, form)
            -- Again once the page's layout has settled: figures that found no room now would stay
            -- out.
            pcall(scheduleForm, form)
        end
    end)
    if not ok then return false end
    hooked[page] = true
    return true
end

local function install(_, addonName)
    if addonName ~= BLIZZARD_ADDON then return false end
    local frame = rawget(_G, "ProfessionsFrame")
    local page = part(frame, "CraftingPage")
    if page == nil then return false end
    local box = part(part(page, "RecipeList"), "ScrollBox")
    local form = part(page, "SchematicForm")
    local any = false
    if box and hookList(box) then any = true end
    if form and hookForm(form) then any = true end
    if hookPage(page, box, form) then any = true end
    return any
end

-- `only` "form" leaves the list alone.
local function repaint(_, only)
    local page = part(rawget(_G, "ProfessionsFrame"), "CraftingPage")
    local box = part(part(page, "RecipeList"), "ScrollBox")
    local form = part(page, "SchematicForm")
    if only ~= "form" and box and hooked[box] and isVisible(box) then paintList(box) end
    if form and hooked[form] and isVisible(form) then paintForm(form) end
end
HOST.repaint = repaint

-- ── The capture hooks alone ─────────────────────────────────────────────────
--
-- With `BBB.CRAFT_OVERLAY_ENABLED` off nothing is painted. On WoW Forever the list showing is still
-- the only cue to fill the crafting menu's recipe index, so these hooks ask for that.

local captureHooked = setmetatable({}, { __mode = "k" })

local function capture(_, addonName)
    if addonName ~= BLIZZARD_ADDON then return false end
    local page = part(rawget(_G, "ProfessionsFrame"), "CraftingPage")
    local box = part(part(page, "RecipeList"), "ScrollBox")
    if page == nil or box == nil then return false end
    local any = false
    if captureHooked[box] then
        any = true
    else
        local event = eventName("ScrollBoxListMixin", box, "OnInitializedFrame")
        if event ~= nil and callable(box.RegisterCallback) then
            local ok = pcall(box.RegisterCallback, box, event, function()
                nudgeWhileShown(box)
            end, {})
            if ok then
                captureHooked[box] = true
                any = true
            end
        end
    end
    if captureHooked[page] then
        any = true
    elseif callable(page.HookScript) then
        local ok = pcall(page.HookScript, page, "OnShow", function()
            nudgeWhileShown(box)
        end)
        if ok then
            captureHooked[page] = true
            any = true
        end
    end
    -- The list may have been on screen before the hook went in.
    if any then nudgeWhileShown(box) end
    return any
end

if callable(BBB.CraftOverlayRegister) then
    BBB:CraftOverlayRegister({ id = "modern", addons = { BLIZZARD_ADDON },
        install = install, capture = capture, repaint = repaint })
end
