-- UI/CraftOverviewBand.lua — the band over the Recipes tab's Known list on Retail and WoW Forever
-- (CraftOverview.lua's model): how many of the listed recipes pay and their median margin, the
-- oldest price behind them, and the five that make the most each, each with its profit per craft
-- and how it sells. `_Mainline.toc` alone lists this file.
--
-- It draws only what the model answers and reads no price. A recipe's own press selects its row
-- on the list; nothing here sorts, filters, moves money or saves. The band stands only where the
-- pane holds it whole beside everything else: it gives way before any other part of the pane
-- (`B.room`), and nothing it draws is ever cut.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

local B = {
    PAD = 8,
    LINE = 20,
    ICON = 16,
    -- Between one recipe and the next on a line, and between a recipe's parts.
    APART = 14,
    NEAR = 4,
}

function B.callable(value) return type(value) == "function" end

function B.call(frame, method, ...)
    if type(frame) ~= "table" or not B.callable(frame[method]) then return nil end
    local ok, a = pcall(frame[method], frame, ...)
    if not ok then return nil end
    return a
end

function B.shown(frame, shown)
    if type(frame) ~= "table" then return end
    if shown then B.call(frame, "Show") else B.call(frame, "Hide") end
end

function B.space(token, fallback)
    local theme = UI.Theme
    if type(theme) ~= "table" or not B.callable(theme.space) then return fallback end
    local ok, value = pcall(theme.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

-- What a region's words take across, to the next whole unit, with the client's face room.
function B.need(region)
    if region == nil or not B.callable(UI.TextWidth) then return 0 end
    local words = UI.TextWidth(region, 0) or 0
    if words <= 0 then return 0 end
    local room = B.callable(UI.FaceRoom) and UI.FaceRoom(words) or 0
    return math.ceil(words) + room
end

function B.put(region, x, y, width)
    if not B.placing then return end
    B.call(region, "ClearAllPoints")
    B.call(region, "SetPoint", "TOPLEFT", B.band, "TOPLEFT", x, -y)
    B.call(region, "SetWidth", math.max(1, width))
    B.call(region, "SetHeight", B.LINE)
end

-- The band laid at `width`: the head and the stamp on one line where both fit, else the stamp
-- on its own; then "Best" and the recipes after it, as many to a line as fit whole. Answers its
-- height, and records in `B.whole` whether every part stands whole. Its parts move only with
-- `place`, once the pane has laid it at that height (`B.hold`): a measure alone moves nothing.
function B.lay(width, place)
    B.placing = place == true
    local band, model = B.band, B.model
    B.whole = false
    if band == nil or model == nil or type(width) ~= "number" or width <= 0 then return 0 end
    local pad, gap = B.PAD, B.space("md", 8)
    local inner = width - 2 * pad
    local whole = inner > 0
    local y = pad
    local head, stamp = B.need(band.head), B.need(band.stamp)
    if head > inner then whole = false end
    B.put(band.head, pad, y, math.min(head, inner))
    if stamp > 0 then
        if head + gap + stamp > inner then
            y = y + B.LINE
            if stamp > inner then whole = false end
            B.put(band.stamp, pad, y, math.min(stamp, inner))
        else
            B.put(band.stamp, pad + inner - stamp, y, stamp)
        end
    end
    y = y + B.LINE
    local count = #model.best
    if count > 0 then
        y = y + B.space("xs", 2)
        local named = B.need(band.bestName)
        B.put(band.bestName, pad, y, named)
        local start = pad + named + gap
        local room = pad + inner - start
        local x = start
        for index = 1, count do
            local entry = band.best[index]
            local cell = B.call(entry.cell, "NameInset") or 0
            cell = cell + B.need(entry.cell.text)
            local profit, sells = B.need(entry.profit), B.need(entry.sells)
            local wide = cell + B.NEAR + profit + (sells > 0 and (B.NEAR + sells) or 0)
            if wide > room then whole = false end
            if x > start and x + wide > pad + inner then
                y = y + B.LINE
                x = start
            end
            B.put(entry.cell, x, y, cell)
            B.put(entry.profit, x + cell + B.NEAR, y, profit)
            if sells > 0 then B.put(entry.sells, x + cell + B.NEAR + profit + B.NEAR, y, sells) end
            x = x + wide + B.APART
        end
        y = y + B.LINE
    end
    B.whole = whole
    return y + pad
end

-- The words the band's hover adds under its head.
function B.hint()
    return label("CRAFT_OVERVIEW_HINT", "Of the listed recipes with a profit figure, how many"
        .. " make more than they cost. Margin is profit each over cost each.")
end

--- Build the band into the Recipes pane's stack, between its filter row and its list (call it
--- before the list is added). `floor` is the list's least height, which the band never costs.
function BBB:CraftOverviewBuild(pane, host, floor)
    if BBB.CRAFT_OVERVIEW_ENABLED ~= true or type(pane) ~= "table" or not B.callable(pane.Add)
        or not B.callable(UI.Panel) then
        return nil
    end
    local band = UI.Panel(host, {})
    if band == nil then return nil end
    B.band, B.floor = band, tonumber(floor) or 0
    pane.overview = band
    band.head = UI.Label(band, { font = "body", color = "text.hi" })
    band.stamp = UI.Label(band, { font = "small", color = "text.low" })
    band.bestName = UI.Label(band, { font = "small", color = "text.mid" })
    if band.bestName ~= nil then
        band.bestName:SetResolver(function() return label("CRAFT_OVERVIEW_BEST", "Best") end)
    end
    band.best = {}
    for index = 1, BBB.CRAFT_OVERVIEW_BEST or 5 do
        local entry = {}
        entry.cell = UI.ItemCell(band, { size = B.ICON, height = B.LINE,
            onClick = function() B.pick(index) end })
        entry.profit = UI.MoneyText(band, { justify = "LEFT", mode = "table" })
        entry.sells = UI.Label(band, { font = "small", color = "text.mid" })
        band.best[index] = entry
        -- Handles the price fences' frame walk follows.
        band["bestCell" .. index], band["bestProfit" .. index] = entry.cell, entry.profit
        band["bestSells" .. index] = entry.sells
    end
    if B.callable(UI.AttachTooltip) then
        UI.AttachTooltip(band, { captionFn = function() return B.headText end, bodyFn = B.hint })
    end
    band.SetTextWidth = function(_, width) B.width = tonumber(width) end
    band.ContentHeight = function()
        local ok, height = pcall(B.lay, B.width)
        B.placing = false
        if not ok then
            B.whole = false
            return 0
        end
        return height
    end
    B.shown(band, false)
    pane:Add(band, { measure = true })
    B.hold(pane)
    return band
end

-- A press on one of the five: its recipe's row selected on the list.
function B.pick(index)
    local entry = B.model and B.model.best[index] or nil
    if entry == nil or not B.callable(BBB.SelectCraftBomRow) then return end
    pcall(BBB.SelectCraftBomRow, BBB, entry.key)
end

-- What a part of the pane stands at now: its laid height, none while it is hidden.
function B.laid(frame)
    if B.call(frame, "IsShown") ~= true then return 0 end
    return tonumber(frame._stackHeight) or 0
end

-- Whether the pane, laid with the band, holds it whole beside everything else: nothing runs
-- past the pane, and the list keeps its least height even when the selected recipe's detail
-- takes the half of the pane its material lines may fill and the bar under it stands at rest,
-- so picking a recipe never takes the band away and moves the list under the pointer.
function B.room(pane, content)
    local height = tonumber(B.call(pane, "Height")) or 0
    if height <= 0 or not B.whole then return false end
    if math.floor(content + 0.5) > math.floor(height + 0.5) then return false end
    local list = pane.list
    local listHeight = type(list) == "table" and tonumber(list._stackHeight) or nil
    if listHeight == nil then return false end
    local reserve = math.max(0, height / 2 - B.laid(pane.detail))
    local bar = B.laid(pane.bar)
    if bar <= 0 and B.callable(UI.ActionBarRestHeight) then
        local rest = tonumber(UI.ActionBarRestHeight(B.call(pane, "Width"), 1)) or 0
        reserve = reserve + rest + B.space("md", 8)
    end
    return listHeight - reserve >= B.floor
end

-- The pane's reflow, laid with the band first and again without it where it cannot stand.
function B.hold(pane)
    if not B.callable(pane.Reflow) then return end
    local base = pane.Reflow
    pane.Reflow = function(frame)
        local band = B.band
        if band == nil or B.model == nil then
            B.shown(band, false)
            return base(frame)
        end
        B.shown(band, true)
        local content = base(frame)
        if not B.room(frame, content) then
            B.shown(band, false)
            content = base(frame)
        else
            pcall(B.lay, B.width, true)
            B.placing = false
        end
        return content
    end
end

-- Every region the band can leave a value in, cleared.
function B.clear(band)
    band.head:SetUntrusted(nil)
    band.stamp:SetUntrusted(nil)
    for _, entry in ipairs(band.best) do
        if entry.cell ~= nil and B.callable(entry.cell.SetItem) then entry.cell:SetItem(nil) end
        B.shown(entry.cell, false)
        entry.profit:SetUntrusted(nil)
        entry.sells:SetUntrusted(nil)
        B.shown(entry.profit, false)
        B.shown(entry.sells, false)
    end
end

--- Paint the band over `rows`, the Recipes rows the Known list holds this paint, or clear it
--- (nil: another tab or view, or no figures). The pane's next reflow decides whether it stands.
function BBB:CraftOverviewPaint(rows)
    local band = B.band
    if band == nil then return nil end
    local model = type(rows) == "table" and self:CraftOverviewModel(rows) or nil
    B.model = model
    B.clear(band)
    if model == nil then
        B.headText = nil
        B.shown(band, false)
        return nil
    end
    B.headText = self:CraftOverviewHeadText(model)
    band.head:SetUntrusted(B.headText)
    local stamp = self:CraftOverviewStampText(model)
    B.shown(band.stamp, stamp ~= nil)
    band.stamp:SetUntrusted(stamp)
    B.shown(band.bestName, #model.best > 0)
    for index, best in ipairs(model.best) do
        local entry = band.best[index]
        local row = best.row
        local name = B.callable(self.CraftBomRecipeName) and self:CraftBomRecipeName(row) or nil
        local id = tonumber(row.outputItemId)
        if id ~= nil and B.callable(entry.cell.BindItem) then
            entry.cell:BindItem(id, name)
        else
            entry.cell:SetItem(nil, nil, name, true)
        end
        B.shown(entry.cell, true)
        B.shown(entry.profit, true)
        entry.profit:SetCopper(best.profit)
        local sells = B.callable(self.CraftSellsText) and self:CraftSellsText(row.math) or nil
        B.shown(entry.sells, sells ~= nil)
        entry.sells:SetUntrusted(sells)
    end
    return model
end

--- The model the band was last painted with, or nil (tests and the pictures read it).
function BBB:CraftOverviewShown()
    return B.model
end
