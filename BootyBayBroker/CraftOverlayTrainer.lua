-- CraftOverlayTrainer.lua — WoW Forever only: a gold mark on the trainer's rows the held leveling route
-- needs, a green profit where a craft earns and no route is held, and the rest on the row's hover.
-- Read-only toward Blizzard (CraftOverlay.lua's taint rule): post-hooks, and frames of ours alone.
local _, BBB = ...

local label = BBB.LocaleLabel

local O = {
    ADDON = "Blizzard_TrainerUI", PAINTER = "ClassTrainerFrame_InitServiceButton",
    PREF = "tooltip.recipe",
    -- The mark over the icon's lower right corner, and how strong its sign is for a later lesson: the
    -- plate behind it stays solid, so it reads on any icon.
    PLATE = 18, GLYPH = 14, HANG = 4, LATER = 0.55,
    -- The figure under the price: its place from the row's right edge and middle, the space kept
    -- to the requirement's words, and where those start and wrap in the game's row.
    INSET = 8, DROP = -8, GAP = 8, WORDS_LEFT = 48, WORDS_WIDTH = 240,
    MAX = 2 ^ 52,
    rows = setmetatable({}, { __mode = "k" }), frame = nil, paint = nil, due = false,
}

local function callable(value) return type(value) == "function" end

-- One of our own functions, contained: nil where it is absent or raises.
function O.ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

-- A method call on a Blizzard object, contained: `ok, result`, the result read plainly.
function O.call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if not callable(fn) then return false end
    local ok, value = pcall(fn, object, ...)
    return ok, ok and BBB.PlainValue(value) or nil
end

function O.number(object, method)
    local ok, value = O.call(object, method)
    value = ok and tonumber(value) or nil
    if value == nil or value ~= value then return nil end
    return value
end

function O.whole(value)
    if type(value) ~= "number" or value % 1 ~= 0 or math.abs(value) > O.MAX then return nil end
    return value
end

function O.visible(button)
    local ok, shown = O.call(button, "IsVisible")
    return ok and shown == true
end

-- ── One paint ───────────────────────────────────────────────────────────────

-- What the rows of one paint share: what the route needs, and the memo their figures are read
-- through, where the player has recipe figures switched on and the tooltip prices they hang under.
function O.newPaint()
    local paint = { needs = O.ask("TrainerNeeds"), drew = false }
    if O.ask("RecipeTooltipOffered") == true and O.ask("PreferenceUsable", O.PREF) == true
        and O.ask("Preference", O.PREF) == true then
        local memo = O.ask("CraftQuoteMemo", O.ask("CraftOverlayBasis"), nil, true)
        if type(memo) == "table" then
            paint.memo = memo
            paint.bought = setmetatable({ make = false }, { __index = memo, __newindex = memo })
        end
    end
    return paint
end

-- The rows the game hands over in one frame share that frame's paint.
function O.framePaint()
    local clock = rawget(_G, "GetTime")
    local ok, at = false, nil
    if callable(clock) then ok, at = pcall(clock) end
    at = ok and tonumber(BBB.PlainValue(at)) or nil
    if at == nil or O.frame ~= at or O.paint == nil then O.frame, O.paint = at, O.newPaint() end
    return O.paint
end

-- What a listed lesson is worth learning for: `{ from, to }` for a recipe the route needs; what the
-- route needs, with its `ceiling`, for the rank past that; or nil. A new profession is never one.
function O.needOf(service, paint)
    local needs = paint.needs
    if needs == nil or needs.state ~= "route" or service.line ~= needs.line or service.profession
        or service.kind == "used" then
        return nil
    end
    if service.spell ~= nil then return needs.recipes[service.spell] end
    if service.rank == nil or service.kind ~= "available" then return nil end
    return (service.rank == needs.rank or service.rank == needs.nextRank) and needs or nil
end

-- What one craft of a lesson's recipe earns (CraftRowMath's answer, its `profit` whole), or nil
-- where it makes no item, a price is missing or no price source is open.
function O.sumsOf(service, paint)
    if paint.memo == nil or service.spell == nil then return nil end
    local row = O.ask("LevelingBookRow", service.spell)
    if type(row) ~= "table" or row.produces ~= "item" then return nil end
    local sums = O.ask("CraftRowMath", { reagents = row.reagents, outputItemId = row.resultItemId,
        outputQty = row.resultQty, key = row.key, outlet = true }, paint.bought)
    if type(sums) ~= "table" or O.whole(sums.profit) == nil
        or O.ask("CraftQuotesUsable", paint.memo) ~= true then
        return nil
    end
    return sums
end

-- ── The mark and the figure ─────────────────────────────────────────────────

function O.markFrame(button, held)
    if held.mark ~= nil then return held.mark or nil end
    held.mark = false
    local UI = BBB.UI
    local create = rawget(_G, "CreateFrame")
    if type(UI) ~= "table" or not callable(UI.Glyph) or not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, button)
    if not ok or type(frame) ~= "table" then return nil end
    O.call(frame, "SetSize", O.PLATE, O.PLATE)
    local icon = type(button.icon) == "table" and button.icon or nil
    if icon ~= nil then
        O.call(frame, "SetPoint", "BOTTOMRIGHT", icon, "BOTTOMRIGHT", O.HANG, -O.HANG)
    else
        O.call(frame, "SetPoint", "LEFT", button, "LEFT", 0, 0)
    end
    if type(UI.Material) == "table" and callable(UI.Material.dot) then
        pcall(UI.Material.dot, frame, { size = O.PLATE, token = "edge.window", layer = "BACKGROUND" })
    end
    local fine, glyph = pcall(UI.Glyph, frame, "navLeveling", { size = O.GLYPH, token = "accent",
        point = { "CENTER", frame, "CENTER", 0, 0 } })
    if not fine or glyph == nil then
        O.call(frame, "Hide")
        return nil
    end
    held.mark, held.glyph = frame, glyph
    return frame
end

function O.drawMark(button, held, need, bright)
    local frame = need ~= nil and O.markFrame(button, held) or held.mark or nil
    if frame == nil then return end
    if need == nil then
        O.call(frame, "Hide")
        return
    end
    O.call(held.glyph, "SetAlpha", bright and 1 or O.LATER)
    O.call(frame, "Show")
end

-- How wide a figure may be on this row without touching the requirement's words, which wrap to a
-- second line under the price where they are longer than their box; nil where nothing measures.
function O.room(button)
    local words = type(button.subText) == "table" and button.subText or nil
    local used = 0
    local measure = type(BBB.UI) == "table" and BBB.UI.TextWidth or nil
    if words ~= nil then
        local ok, width = false, nil
        if callable(measure) then ok, width = pcall(measure, words, 0) end
        used = ok and tonumber(width) or O.number(words, "GetStringWidth") or O.WORDS_WIDTH
        if used >= (O.number(words, "GetWidth") or O.WORDS_WIDTH) then return 0 end
    end
    local left, right = O.number(words, "GetLeft"), O.number(button, "GetRight")
    if left == nil or right == nil then left, right = O.WORDS_LEFT, O.number(button, "GetWidth") end
    if right == nil then return nil end
    return right - O.INSET - left - used - O.GAP
end

-- The profit, or the word alone where the amount has no room: a bare row reads as one to skip.
function O.drawFigure(button, held, sums)
    if sums == nil and held.cell == nil then return false end
    held.cell = held.cell or O.ask("CraftOverlayRowCell", button,
        { height = 14, point = "RIGHT", relativePoint = "RIGHT", x = -O.INSET, y = O.DROP })
    if held.cell == nil then return false end
    local money = sums and O.ask("CraftOverlayMoney", sums.profit) or nil
    if money == nil then
        held.cell:Clear()
        return false
    end
    local room = O.room(button)
    return held.cell:SetFigure({ text = BBB.FormatLabel("TRAINER_ROW_PROFIT", "Profit %s", money),
        tone = "profit" }, room)
        or held.cell:SetFigure({ text = label("CRAFT_FIGURE_PROFIT", "Profit"), tone = "profit" }, room)
end

-- One row as this paint has it: the route's mark, or with no route held the profit of a recipe
-- that earns; neither where the lesson is known, or while the route is being worked out.
function O.draw(button, paint)
    local held = O.rows[button]
    if held == nil then
        held = {}
        O.rows[button] = held
    end
    local ok, index = O.call(button, "GetID")
    local service = ok and O.ask("LevelingTrainerService", index) or nil
    local need, sums = nil, nil
    if service ~= nil and paint.needs ~= nil and service.kind ~= "used" then
        need = O.needOf(service, paint)
        if paint.needs.state == "none" then sums = O.sumsOf(service, paint) end
        if sums ~= nil and sums.profit <= 0 then sums = nil end
    end
    O.drawMark(button, held, need, service ~= nil and service.kind == "available")
    if sums ~= nil then paint.drew = true end
    O.drawFigure(button, held, sums)
end

-- ── The row's hover ─────────────────────────────────────────────────────────

function O.moneyText(copper)
    local text = O.ask("FormatMoneyIcons", copper)
    return type(text) == "string" and text or nil
end

-- The camp station a lesson's recipe is made at: `{ name, held, figure }`, `held` where the
-- character carries its item, `figure` the item's price where one is known; nil for none.
function O.stationOf(service, paint)
    local line = O.ask("LevelingBookLine", service.line)
    local recipe = type(line) == "table" and type(line.bySpell) == "table" and line.bySpell[service.spell] or nil
    local entry = recipe ~= nil and recipe.station ~= nil and O.ask("LevelingBookStation", recipe.station) or nil
    local item = type(entry) == "table" and entry.item or nil
    if item == nil then return nil end
    local carried = O.ask("CraftCarried")
    local count = type(carried) == "table" and type(carried.byId) == "table" and tonumber(carried.byId[item]) or 0
    local out = { name = O.ask("CraftReagentName", { itemId = item }) or tostring(item), held = count > 0 }
    local figure = not out.held and paint.memo ~= nil and O.ask("CraftQuote", item, paint.memo, true) or nil
    if type(figure) == "table" and O.whole(figure.copper) ~= nil then out.figure = figure end
    return out
end

-- How soon one craft's profit pays for the lesson, its station included where that is still to
-- buy; nil at no profit, for a lesson that costs nothing or a station with no price.
function O.paybackText(service, sums, station)
    local buys = station ~= nil and not station.held
    if buys and station.figure == nil then return nil end
    local cost = service.fee + (buys and station.figure.copper or 0)
    if cost <= 0 or sums.profit <= 0 then return nil end
    local crafts = O.ask("CraftPaybackCrafts", cost, sums.profit)
    if crafts == nil then return nil end
    local text = label("TOOLTIP_RECIPE_PAYBACK_ONE", "pays for itself on the first craft")
    if crafts > 1 then
        local count = ("%.0f"):format(crafts)
        if callable(BBB.GroupDigits) then count = BBB.GroupDigits(count) or count end
        text = BBB.FormatLabel("TOOLTIP_RECIPE_PAYBACK", "pays for itself in %s crafts", count)
    end
    if not buys then return text end
    return BBB.FormatLabel("TRAINER_HOVER_WITH_STATION", "%s, %s included", text, station.name)
end

--- What a row's hover adds under the game's tooltip, as `{ role, text, figure }` lines of the
--- shared tooltip writer: empty for a lesson with nothing to say.
function O.linesOf(service, paint)
    local out = {}
    local function put(role, text, figure)
        if type(text) == "string" and text ~= "" then out[#out + 1] = { role, text, figure } end
    end
    put("line", label("CRAFT_OVERLAY_TITLE", "BootyBayBroker"))
    local need = O.needOf(service, paint)
    if need ~= nil and service.spell == nil then
        put("title", need.rank ~= nil
            and BBB.FormatLabel("TRAINER_HOVER_ROUTE_RANK", "Your route needs it to pass %d.", need.ceiling)
            or BBB.FormatLabel("CRAFT_LEVEL_HOW_RANK", "Train the next rank to pass %d.", need.ceiling))
    elseif need ~= nil then
        put("title", BBB.FormatLabel("TRAINER_HOVER_ROUTE", "Your route needs it from %d to %d.", need.from, need.to))
    end
    -- Prices, on the key the player holds them back for (Tooltip.lua's).
    if paint.memo ~= nil and service.spell ~= nil and service.kind ~= "used"
        and O.ask("TooltipKeyHeld") == true then
        local dated = {}
        local station = O.stationOf(service, paint)
        if station ~= nil then
            local figure = station.held and label("CRAFT_LEARN_HELD", "In your bags")
                or station.figure ~= nil and O.moneyText(station.figure.copper) or nil
            put("pair", BBB.FormatLabel("CRAFT_LEVEL_NEEDS_TOOL", "Needs: %s", station.name), figure)
            if station.figure ~= nil then dated[1] = { figure = station.figure } end
        end
        local sums = O.sumsOf(service, paint)
        if sums ~= nil then
            local words = sums.profit >= 0 and label("TOOLTIP_RECIPE_PROFIT", "profit per craft")
                or label("TOOLTIP_RECIPE_LOSS", "loss per craft")
            if sums.sale == "vendor" then
                words = BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", words,
                    label("CRAFT_FIGURE_TO_VENDOR", "to a vendor"))
            end
            put("pair", words, O.moneyText(math.abs(sums.profit)))
            put("pair", O.paybackText(service, sums, station))
            for _, part in ipairs(sums.parts) do dated[#dated + 1] = part end
        end
        if #dated > 0 then
            put("note", (O.ask("CraftOldestText", { parts = dated, sale = sums and sums.sale,
                valueFigure = sums and sums.valueFigure }, true)))
        end
    end
    if #out == 1 then return {} end
    return out
end

function O.tooltip()
    local tip = rawget(_G, "GameTooltip")
    return type(tip) == "table" and tip or nil
end

-- The frame a tooltip stands for now, or nil.
function O.ownerOf(tip)
    if not callable(tip.GetOwner) then return nil end
    local ok, owner = pcall(tip.GetOwner, tip)
    owner = ok and BBB.PlainValue(owner) or nil
    return type(owner) == "table" and owner or nil
end

-- What the hover of a row says now, and the same as one text to tell a change by.
function O.wordsOf(button)
    local ok, index = O.call(button, "GetID")
    local service = ok and O.ask("LevelingTrainerService", index) or nil
    local lines, all = service ~= nil and O.linesOf(service, O.framePaint()) or {}, {}
    for i, line in ipairs(lines) do all[i] = line[2] .. "\t" .. tostring(line[3]) end
    return lines, table.concat(all, "\n")
end

-- The game filled its tooltip, or filled it again: ours go under its own lines where a trainer's row
-- owns it.
function O.onTooltip(tip)
    local write = type(BBB.UI) == "table" and BBB.UI.TooltipLine or nil
    local button = tip == O.tooltip() and callable(write) and O.ownerOf(tip) or nil
    local held = button ~= nil and O.rows[button] or nil
    if held == nil then return end
    local lines
    lines, held.said = O.wordsOf(button)
    for _, line in ipairs(lines) do write(tip, line[1], line[2], line[3]) end
end

-- A row under a resting pointer whose hover would say something else by now: the game fills its
-- tooltip again, as its own row painter does, and ours are under it once.
function O.sayLate(button, held)
    local tip = O.tooltip()
    if held.said == nil or tip == nil then return end
    local okShown, shown = O.call(tip, "IsShown")
    if not (okShown and shown == true) or O.ownerOf(tip) ~= button then return end
    local _, now = O.wordsOf(button)
    if now == held.said then return end
    local ok, index = O.call(button, "GetID")
    if ok then O.call(tip, "SetTrainerService", index) end
end

-- ── Following the window ────────────────────────────────────────────────────

--- Every row on screen again, in one paint, with the retraction armed where a figure shows.
function O.repaint()
    O.frame = nil
    local paint = O.framePaint()
    for button, held in pairs(O.rows) do
        if O.visible(button) then
            O.draw(button, paint)
            O.sayLate(button, held)
        end
    end
    local owner = O.ask("CraftOverlayOwner", rawget(_G, "ClassTrainerFrame"))
    if owner ~= nil then O.ask("CraftOverlayArm", owner, O.repaint, paint.drew, false) end
end

function O.schedule()
    if O.due then return end
    O.due = true
    local function run()
        O.due = false
        O.repaint()
    end
    if not (callable(BBB.ClientAfter) and BBB.ClientAfter(0, run)) then run() end
end

-- The game filled a row: ours at once, so a recycled row never keeps the last lesson's, then one
-- pass over them all for the keeper.
function O.onRow(button)
    if type(button) ~= "table" then return end
    O.draw(button, O.framePaint())
    O.schedule()
end

-- The key tooltip prices may wait for went down or up: a row under the pointer says them or not.
function O.watchKey()
    local create = rawget(_G, "CreateFrame")
    local ok, frame = pcall(create or error, "Frame")
    if not ok or type(frame) ~= "table" or not callable(frame.SetScript) then return end
    frame:SetScript("OnEvent", function()
        local tip = O.tooltip()
        if tip ~= nil and O.rows[O.ownerOf(tip) or false] ~= nil then O.schedule() end
    end)
    O.call(frame, "RegisterEvent", "MODIFIER_STATE_CHANGED")
end

function O.install()
    local hook = rawget(_G, "hooksecurefunc")
    if not callable(hook) or not callable(rawget(_G, O.PAINTER)) then return false end
    if not pcall(hook, O.PAINTER, O.onRow) then return false end
    local processor, enum = rawget(_G, "TooltipDataProcessor"), rawget(_G, "Enum")
    local types = type(enum) == "table" and enum.TooltipDataType or nil
    if type(processor) == "table" and callable(processor.AddTooltipPostCall) and type(types) == "table" then
        -- A lesson reads as the spell it teaches, or as the item that spell makes.
        for _, kind in ipairs({ types.Spell or false, types.Item or false }) do
            if kind then pcall(processor.AddTooltipPostCall, kind, O.onTooltip) end
        end
    end
    O.ask("TrainerNeedsWatch", O.repaint)
    O.watchKey()
    return true
end

if callable(BBB.CraftOverlayRegister) then
    BBB:CraftOverlayRegister({ id = "trainer", addons = { O.ADDON }, install = O.install, repaint = O.repaint })
end
