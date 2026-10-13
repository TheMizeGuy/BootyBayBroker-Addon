-- CraftOverlayModern.lua — cost, sell value and profit inside the MODERN profession
-- window: the ProfessionsFrame (Blizzard_Professions) that Retail and WoW Forever
-- share, Forever through its own layout of the same frame.
--
-- The window adapter half of the Blizzard profession-window overlay (owner
-- 2026-09-26). Everything it shares with the legacy adapter — the recipe reads, the
-- money, the words, the widgets, the keepers, the load watcher and the WoW Forever
-- capture nudge (`BBB:CraftKnownNudge`) — is CraftOverlay.lua's, and this file
-- registers with it through `BBB:CraftOverlayRegister`. On every manifest and
-- unannotated: it hooks the window only where the client loaded it, so on a client
-- without it this file does nothing at all.
--
-- WHAT IT DRAWS, in the two places the window shows a recipe
-- (Blizzard_ProfessionsTemplates on the live and forever branches):
--
--   * THE RECIPE LIST. `CraftingPage.RecipeList.ScrollBox` is a pooled tree list: a
--     row frame is handed a different recipe as the list scrolls or refilters, and
--     the list announces each hand-over through its own `OnInitializedFrame`
--     callback. Each learnt recipe row gets one compact figure at its right edge —
--     the profit, or the cost for an enchant — and only where the row's own words
--     leave room for it. The figure is re-derived on every hand-over, so a recycled
--     row never shows the recipe it held before.
--   * THE SELECTED RECIPE. `CraftingPage.SchematicForm:Init(recipeInfo)` draws it;
--     a post-hook draws the detail block — profit on its title row, then cost, sells
--     for and auction-house cut, each with its source and age — in the first free
--     place inside the form: under Retail's quality panel, below the materials,
--     beside them; where the full block fits none of those (Forever's narrow form
--     under four materials), the same lines with one age there, the oldest price's;
--     then anywhere down the form's right side; and only where even that does not
--     fit, on a small shelf hung outside the window's right edge. A
--     recraft (however Blizzard's Init came to it) and Runeforging show nothing, and
--     the block reads the recipe at the level the form shows.
--
-- RETAIL AND FOREVER DIFFER, and the reads cover both without asking which is which:
-- Retail lists unlearnt recipes (nothing is drawn on one), ranks a recipe (the
-- highest learnt rank is what the row and the form show, so it is what is priced),
-- offers quality tiers (CraftRowMath costs a slot at its cheapest priced tier) and
-- optional slots (not a material the recipe needs); Forever lists learnt recipes
-- only, opens on an overview page that hides the crafting page, and fires no window
-- event on a profession click — so the list showing is when this file asks the core
-- to fill the crafting menu's recipe index (`BBB:CraftKnownNudge`).
--
-- READ-ONLY TOWARD BLIZZARD (the taint rule CraftOverlay.lua's header states): the
-- only ways in are `hooksecurefunc` on the form's own `Init`, `HookScript`, and the
-- list's and the form's own callback registries. Nothing here replaces a Blizzard
-- global or method, writes a field onto a Blizzard frame or data table, moves a
-- Blizzard region or calls a Blizzard mutator. What this file keeps about a Blizzard
-- frame it keeps HERE, in weak-keyed tables, and every region it draws is its own.
--
-- PRICES: none named here. Every figure is the core's paint over CraftQueue.lua's
-- arithmetic (tests/support/price_fence.lua keeps this file off its allowlist).

local ADDON_NAME, BBB = ...

-- The Blizzard addon the window lives in (LoadOnDemand on both clients).
local BLIZZARD_ADDON = "Blizzard_Professions"

-- ── Small guards ────────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

-- A method call on a Blizzard object, contained: answers `ok, result`.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if not callable(fn) then return false end
    return pcall(fn, object, ...)
end

-- A method's numeric answer, or nil for anything that is not a real number.
local function number(object, method, ...)
    local ok, value = call(object, method, ...)
    value = ok and tonumber(value) or nil
    if value == nil or value ~= value then return nil end
    return value
end

local function isShown(object)
    local ok, shown = call(object, "IsShown")
    return ok and (shown == true or shown == 1)
end

local function isVisible(object)
    local ok, visible = call(object, "IsVisible")
    if ok then return visible == true or visible == 1 end
    return isShown(object)
end

local function part(object, key)
    if type(object) ~= "table" then return nil end
    local value = object[key]
    if type(value) == "table" then return value end
    return nil
end

-- A region's WHOLE string width, through the kit's one measure where it is loaded
-- (UI.TextWidth reads the unbounded width first: a modern client answers
-- GetStringWidth with the width a bounded region was cut to), else the region's own
-- read. nil where neither answers a number. A read only, on Blizzard's regions too.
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

-- A list element's data: a tree node answers it through GetData, a flat list hands
-- over the table itself.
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

-- A ranked recipe (Retail) is listed once, at its first rank, and both the row and
-- the form show the HIGHEST rank the character has learnt (Blizzard's own
-- `Professions.GetHighestLearnedRecipe` walks `nextRecipeID` while it is learnt). The
-- same walk here, through the read API only, so the figure is that rank's.
local RANK_STEPS = 8

local function shownRecipeID(info)
    if type(info) ~= "table" then return nil end
    local id = tonumber(info.recipeID)
    if id == nil then return nil end
    local nextID, steps = tonumber(info.nextRecipeID), 0
    while nextID ~= nil and steps < RANK_STEPS do
        local nextInfo = recipeInfoOf(nextID)
        if nextInfo == nil or nextInfo.learned ~= true then break end
        id, nextID, steps = nextID, tonumber(nextInfo.nextRecipeID), steps + 1
    end
    return id
end

-- `level` is the recipe level the form shows (Retail's RecipeLevelDropdown), read
-- off the form; the list rows pass none and read the default level.
local function readRecipe(recipeID, level)
    if recipeID == nil or not callable(BBB.CraftReadRecipe) then return nil end
    local opts = level ~= nil and { recipeLevel = level } or nil
    local ok, record = pcall(BBB.CraftReadRecipe, BBB, "modern", recipeID, opts)
    if ok and type(record) == "table" then return record end
    return nil
end

-- The crafting menu's recipe index, filled from the list on screen where no window
-- event reached it (Forever). The core decides whether a walk is owed and throttles.
local function nudge()
    if callable(BBB.CraftKnownNudge) then pcall(BBB.CraftKnownNudge, BBB) end
end

-- The same, one frame on and only if `region` is still on screen: Forever's window
-- shows its crafting page for a moment before its overview replaces it, and a walk
-- asked for then would read no list and spend the core's once-a-second allowance the
-- profession click needs.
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
-- The row template (ProfessionsRecipeListRecipeTemplate, identical on both clients):
-- a 20-tall button whose `Label` starts right of a 26-wide `SkillUps` button hung at
-- x = -9, with the craftable `Count` (" [3] ") right after the label, and a
-- `LockedIcon` pinned to the right edge on a disabled recipe. Its Init narrows the
-- label to what the row leaves beside the icon and the count — so a long name takes
-- the row, and then the figure does not show rather than sit over it.

local ROW = { INSET = 4, GAP = 8, LOCK_GAP = 2, LABEL_LEFT = 21 }

-- Row frames that were ever given a cell, so a category or divider row taken from
-- the same pool is cleared and never handed one.
local celled = setmetatable({}, { __mode = "k" })

local function rowCell(frame, create)
    if not create and not celled[frame] then return nil end
    if not callable(BBB.CraftOverlayRowCell) then return nil end
    local ok, cell = pcall(BBB.CraftOverlayRowCell, BBB, frame, { height = 14 })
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

-- How wide a figure may be on this row without touching the game's own words:
-- measured where the client places things, else from the template's own offsets.
-- nil where neither can be read (the figure is then shown as it is).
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

-- One row as the paint needs it: the frame, and the record of the learnt recipe it
-- shows (none for a category, a divider, padding or an unlearnt recipe).
local function rowEntry(frame, elementData)
    local entry = { frame = frame }
    local data = elementDataOf(elementData)
    local info = type(data) == "table" and data.recipeInfo or nil
    if type(info) ~= "table" or info.learned ~= true then return entry end
    entry.record = readRecipe(shownRecipeID(info))
    return entry
end

-- Two phases, as the core asks: every row's money first, then every row's words.
local function drawRows(paint, entries)
    for _, entry in ipairs(entries) do
        if entry.record then entry.math = paint:Math(entry.record) end
    end
    for _, entry in ipairs(entries) do
        local model = entry.math and paint:Cell(entry.math) or nil
        local cell = rowCell(entry.frame, model ~= nil)
        if cell then
            if model then
                placeCell(cell, entry.frame)
                -- The core sizes the cell's own frame to the figure it shows.
                cell:SetFigure(model, rowRoom(entry.frame))
            else
                cell:Clear()
            end
        end
    end
end

local function newPaint()
    if not callable(BBB.CraftOverlayPaint) then return nil end
    local ok, paint = pcall(BBB.CraftOverlayPaint, BBB)
    if ok and type(paint) == "table" then return paint end
    return nil
end

-- Every row on screen, in one paint, and the list's keeper armed on an addon frame
-- under the list. The cells carry no age, so the list asks for the retraction only,
-- never the 1 s tick (the detail block, which names ages, keeps that).
local function paintList(box)
    local paint = newPaint()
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

-- One pass per frame at most, whatever number of rows the list handed over in it.
local pending = setmetatable({}, { __mode = "k" })

local function schedulePass(box)
    if pending[box] then return end
    local timers = rawget(_G, "C_Timer")
    local after = type(timers) == "table" and timers.After or nil
    if not callable(after) then
        paintList(box)
        return
    end
    pending[box] = true
    local ok = pcall(after, 0, function()
        pending[box] = nil
        if isVisible(box) then paintList(box) end
    end)
    if not ok then
        pending[box] = nil
        paintList(box)
    end
end

-- A row handed a (possibly different) element: its own figure at once, so a
-- recycled row never shows the last recipe's, then one pass over the whole list for
-- the figures to stand together and the keeper to be armed.
local function onRowInitialized(box, frame, elementData)
    if type(frame) ~= "table" then return end
    local paint = newPaint()
    if paint then drawRows(paint, { rowEntry(frame, elementData) }) end
    schedulePass(box)
end

-- ── The selected recipe ─────────────────────────────────────────────────────

-- The block's own width, and the space kept around it: its host (the holder) is an
-- addon frame this file places, with PAD inside it on every side. 250 holds the
-- longest source line the translations write at a normal age (ruRU's "самая старая
-- цена: отсканировано 16 м. 0 с. назад") and still fits Forever's narrow form.
local BLOCK_WIDTH = 250
local PAD = 6
local MARGIN = 10
local SCAN_STEP = 6

-- The regions of Blizzard's form (the schematic template on both clients) a block
-- must not cover. The generic child scan below catches the rest where the client
-- answers it; a checkbox's words hang off it as its `Text`/`text`.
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

-- form -> { recipeID, dirty, height, where, compact } — what the form was last
-- given, and how its block was last laid.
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

-- The shelf: a plain dark panel with a thin edge, shown only when the block hangs
-- outside the window, where the world behind it would otherwise show through.
local SHELF_BG = { 0.06, 0.05, 0.04, 0.94 }
local SHELF_EDGE = { 0.42, 0.36, 0.24, 1 }

local function shelfTexture(holder, color, layer)
    local ok, texture = call(holder, "CreateTexture", nil, layer)
    if not ok or type(texture) ~= "table" then return nil end
    call(texture, "SetColorTexture", color[1], color[2], color[3], color[4])
    call(texture, "Hide")
    return texture
end

local function buildShelf(holder)
    local shelf = {}
    local bg = shelfTexture(holder, SHELF_BG, "BACKGROUND")
    if bg then
        call(bg, "SetAllPoints", holder)
        shelf[#shelf + 1] = bg
    end
    local edges = {
        { "TOPLEFT", "TOPRIGHT", nil, 1 }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, 1 },
        { "TOPLEFT", "BOTTOMLEFT", 1, nil }, { "TOPRIGHT", "BOTTOMRIGHT", 1, nil },
    }
    for _, spec in ipairs(edges) do
        local edge = shelfTexture(holder, SHELF_EDGE, "BORDER")
        if edge then
            call(edge, "SetPoint", spec[1], holder, spec[1], 0, 0)
            call(edge, "SetPoint", spec[2], holder, spec[2], 0, 0)
            if spec[3] then call(edge, "SetWidth", spec[3]) end
            if spec[4] then call(edge, "SetHeight", spec[4]) end
            shelf[#shelf + 1] = edge
        end
    end
    return shelf
end

local function showShelf(held, on)
    for _, texture in ipairs(held.shelf) do call(texture, on and "Show" or "Hide") end
end

-- The holder and its block for `form`, built once: an unnamed addon frame under the
-- form, so it shows and hides with the crafting page, and the core's block inside it.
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
        relativePoint = "TOPLEFT", x = PAD, y = -PAD,
    })
    if not okBlock or type(block) ~= "table" then return nil end
    held = { holder = holder, block = block, shelf = buildShelf(holder) }
    holders[form] = held
    return held
end

-- Everything Blizzard's form is showing, as rectangles: its known parts and their
-- words, and whatever else the client lists as its children or regions, less the
-- art the whole form wears (a background, the nine-slice) and the holder itself.
local function occupants(form, holder, formRect)
    local out, seen = {}, {}
    local area = (formRect.right - formRect.left) * (formRect.top - formRect.bottom)
    local function add(region)
        if type(region) ~= "table" or seen[region] or region == holder then return end
        seen[region] = true
        if not isVisible(region) then return end
        local rect = rectOf(region)
        if rect == nil then return end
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
    return out
end

-- The shown material containers' extent: their left, top and right, and the lowest
-- bottom among them.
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

-- Where the shelf goes when the form has no room: right of the window and of any
-- tab hung on its right edge (Forever's profession tabs), level with the form's top.
local function outsideLeft(formRect)
    local edge = formRect.right
    local frame = rawget(_G, "ProfessionsFrame")
    local frameRect = rectOf(frame)
    if frameRect and frameRect.right > edge then edge = frameRect.right end
    local tabs = { part(frame, "ProfessionsOverviewTab") }
    local list = part(frame, "rightProfessionTabs")
    for _, tab in ipairs(list or {}) do tabs[#tabs + 1] = tab end
    for _, tab in ipairs(tabs) do
        if isVisible(tab) then
            local rect = rectOf(tab)
            if rect and rect.right > edge then edge = rect.right end
        end
    end
    return edge + 4
end

local function anchorHolder(held, form, x, y)
    call(held.holder, "ClearAllPoints")
    call(held.holder, "SetPoint", "TOPLEFT", form, "TOPLEFT", x, y)
end

-- Place the holder for a block `height` tall. Measured, it takes the first free
-- place in the order a reader's eye looks for it: under Retail's quality panel,
-- below the materials, beside them (the three NAMED places, each lined up with
-- something the form draws), anywhere down the form's right side; and with none
-- free, the shelf outside the window. `reach` bounds how far it may go: "named" stops
-- after the three named places and "inside" after the scan, each answering nil with
-- the holder left where it was; nil goes on to the shelf. Unmeasured (a client that
-- answers no geometry), below the materials, which is where the form keeps the most
-- room. Answers where it went: "details", "below", "beside", "right", "outside" or
-- "default".
local function placeHolder(form, held, height, reach)
    local width = BLOCK_WIDTH + 2 * PAD
    local tall = height + 2 * PAD
    call(held.holder, "SetSize", width, tall)

    local formRect = rectOf(form)
    if formRect ~= nil then
        local bounds = { left = formRect.left + MARGIN, right = formRect.right - MARGIN,
            top = formRect.top - MARGIN, bottom = formRect.bottom + MARGIN }
        local taken = occupants(form, held.holder, formRect)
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
        if spot == nil and reach ~= "named" then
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
        if reach ~= nil then return nil end
        anchorHolder(held, form, outsideLeft(formRect) - formRect.left, 0)
        showShelf(held, true)
        return "outside"
    end

    showShelf(held, false)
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

local COMPACT = { compact = true }

-- Lay `detail` and find it a place. In order: the full block at a named place; the
-- same lines with one source line (the oldest price's, `Block:SetDetail`'s compact
-- form) at a named place — Forever's narrow form under four materials has room for
-- the lines and not for every age under them; then each form again anywhere down the
-- form's right side; else the full block on the shelf outside the window. Answers the
-- height laid, where it went, and whether it is the compact form.
--
-- THE COMPACT BLOCK IN ITS PLACE BEFORE THE FULL ONE OUT OF IT. The scan finds room
-- wherever the right side has some, level with nothing: a block two ages tall landed
-- 67 units right of the materials' edge on the four-material recipe while every other
-- recipe's block hung under them. The block's place is what a player learns, so it
-- gives up its extra age lines (the verdict keeps the oldest) before it moves.
local function fitBlock(form, held, detail)
    local height = held.block:SetDetail(detail)
    local where = placeHolder(form, held, height, "named")
    if where ~= nil then return height, where, false end
    -- Only a detail with an age line to give up has a shorter form to try.
    local compactHeight = held.block:SetDetail(detail, COMPACT)
    local shorter = compactHeight < height
    if shorter then
        where = placeHolder(form, held, compactHeight, "named")
        if where ~= nil then return compactHeight, where, true end
    end
    height = held.block:SetDetail(detail)
    where = placeHolder(form, held, height, "inside")
    if where ~= nil then return height, where, false end
    if shorter then
        compactHeight = held.block:SetDetail(detail, COMPACT)
        where = placeHolder(form, held, compactHeight, "inside")
        if where ~= nil then return compactHeight, where, true end
        height = held.block:SetDetail(detail)
    end
    return height, placeHolder(form, held, height), false
end

-- The recipe level the form shows, read through the form's own getter (Retail's
-- recipe-level dropdown; nil on Forever, which has no levels).
local function formLevel(form)
    local ok, level = call(form, "GetCurrentRecipeLevel")
    level = ok and tonumber(level) or nil
    if level == nil or level ~= level then return nil end
    return level
end

-- Draw the selected recipe's block, and re-place it where the form's layout may have
-- moved (a new recipe, a changed allocation, a resize) or the block's height changed.
local function paintForm(form)
    local held = detailHolder(form)
    if held == nil then return end
    local state = formState(form)
    local record = readRecipe(state.recipeID, state.recipeID and formLevel(form) or nil)
    local paint = newPaint()
    local detail = nil
    if paint and record then detail = paint:Detail(record, paint:Math(record)) end
    local height = held.block:SetDetail(detail, state.compact and COMPACT or nil)
    if height > 0 then
        if state.dirty or state.height ~= height or state.where == nil then
            height, state.where, state.compact = fitBlock(form, held, detail)
            state.dirty = false
        end
        state.height = height
        call(held.holder, "Show")
    else
        state.height = 0
        state.compact = false
        call(held.holder, "Hide")
    end
    if paint then
        paint:Finish(held.block.frame, function() paintForm(form) end)
    elseif callable(BBB.CraftOverlayStandDown) then
        BBB:CraftOverlayStandDown(held.block.frame)
    end
end

-- Whether the form, its Init finished, is showing a RECRAFT. Blizzard's Init decides
-- that from more than its arguments (ProfessionsRecipeSchematicFormMixin:Init, live
-- and forever branches): recraft transition data with no override
-- (Professions.TransitionToRecraft opens the recipe, and the crafting page's Init
-- selects it with a plain recipe info), and a re-Init of a transaction that is
-- already a recraft (the recipe-level dropdown, the recraft allocation path). It
-- stores the answer as the form's `isRecraft`, which this post-hook reads; where a
-- client keeps no such field, the transaction's own `IsRecraft`. Reads only.
local function formRecrafting(form)
    local stored = form.isRecraft
    if stored ~= nil then return stored == true end
    local ok, transaction = call(form, "GetTransaction")
    if not ok or type(transaction) ~= "table" then return false end
    local okRecraft, recraft = call(transaction, "IsRecraft")
    return okRecraft and recraft == true
end

local function onFormInit(form, info, isRecraftOverride)
    local state = formState(form)
    state.recipeID = nil
    state.dirty = true
    -- A recraft shows a crafted item being remade, not a craft from the listed
    -- materials: nothing is drawn over it.
    if type(info) == "table" and info.isRecraft ~= true and isRecraftOverride ~= true
        and not formRecrafting(form) then
        state.recipeID = shownRecipeID(info)
    end
    paintForm(form)
    if state.recipeID ~= nil then nudgeWhileShown(form) end
end

local function onFormResized(form)
    local state = forms[form]
    local held = holders[form]
    if not state or not held or state.height <= 0 then return end
    state.height, state.where, state.compact = fitBlock(form, held, held.block.detail)
    state.dirty = false
end

-- ── Hooks ───────────────────────────────────────────────────────────────────

-- Every Blizzard object hooked, so nothing is hooked twice (the core offers an addon
-- until an install answers true; a second offer, or a re-registration, finds these).
local hooked = setmetatable({}, { __mode = "k" })

-- A callback event's name off the mixin's generated table (the frame carries a copy).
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
    -- The registration's owner is a table of ours: the registry keeps one callback
    -- per owner and event, and this is the only one.
    local owner = {}
    local ok = pcall(box.RegisterCallback, box, event, function(_, frame, elementData)
        onRowInitialized(box, frame, elementData)
    end, owner)
    if not ok then return false end
    hooked[box] = true
    -- The rows already on screen: the window was open before the hook went in.
    paintList(box)
    return true
end

local function hookForm(form)
    if hooked[form] then return true end
    local hook = rawget(_G, "hooksecurefunc")
    if not callable(hook) or not callable(form.Init) then return false end
    local ok = pcall(hook, form, "Init", function(self, info, isRecraftOverride)
        onFormInit(self, info, isRecraftOverride)
    end)
    if not ok then return false end
    hooked[form] = true
    local event = eventName("ProfessionsRecipeSchematicFormMixin", form,
        "AllocationsModified")
    if event ~= nil and callable(form.RegisterCallback) then
        pcall(form.RegisterCallback, form, event, function()
            formState(form).dirty = true
            paintForm(form)
        end, {})
    end
    if callable(form.HookScript) then
        pcall(form.HookScript, form, "OnSizeChanged", function(self)
            onFormResized(self)
        end)
    end
    -- The recipe already on the form, where the window was open before the hook.
    local okInfo, info = call(form, "GetRecipeInfo")
    if okInfo and type(info) == "table" then onFormInit(form, info, nil) end
    return true
end

-- The crafting page coming back into view (Forever's overview hands the window back
-- to it on a profession click): one list pass (which nudges the index while the list
-- is still on screen a frame later) and the form re-placed.
local function hookPage(page, box, form)
    if hooked[page] then return true end
    if not callable(page.HookScript) then return false end
    local ok = pcall(page.HookScript, page, "OnShow", function()
        if type(box) == "table" and hooked[box] then schedulePass(box) end
        if type(form) == "table" and hooked[form] then
            formState(form).dirty = true
            paintForm(form)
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

-- ── The capture hooks alone ─────────────────────────────────────────────────
--
-- With the core's release lever off (`BBB.CRAFT_OVERLAY_ENABLED`), nothing is painted
-- and no painting hook goes in — but the crafting menu's recipe index still has to
-- fill on WoW Forever, where the list showing is its only cue. So the lever-off
-- install is the list's hand-over callback and the crafting page's OnShow, each
-- asking only for the nudge (one frame on, while the list is still on screen): no
-- hook on the form, no frame of the addon's under the window.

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
    -- The list already on screen when the hook went in.
    if any then nudgeWhileShown(box) end
    return any
end

if callable(BBB.CraftOverlayRegister) then
    BBB:CraftOverlayRegister({ id = "modern", addons = { BLIZZARD_ADDON },
        install = install, capture = capture })
end
