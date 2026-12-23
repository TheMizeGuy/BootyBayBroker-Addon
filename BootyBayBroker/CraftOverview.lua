-- The Recipes tab's overview on Retail and WoW Forever: how many known recipes pay, their median
-- margin and the best five. It reads no price of its own, only the rows' figures, so the band and
-- the list cannot disagree.

local _, BBB = ...

if BBB.CRAFT_OVERVIEW_ENABLED == nil then BBB.CRAFT_OVERVIEW_ENABLED = true end

local O = {}

O.BEST = 5
BBB.CRAFT_OVERVIEW_BEST = O.BEST

function O.callable(value) return type(value) == "function" end

function O.number(value)
    return type(value) == "number" and value == value and value ~= math.huge
        and value ~= -math.huge
end

-- Nil where the row shows no profit: a To learn row, a paint with no figures, or a product nothing
-- values.
function O.figures(row)
    if type(row) ~= "table" or row.figures ~= true or row.learnRow then return nil end
    if not O.number(row.profit) then return nil end
    return row.profit, O.number(row.cost) and row.cost or nil
end

--- Profit per craft as a percent of cost per craft, or nil where the row shows no profit or costs
--- nothing.
function BBB:CraftMargin(row)
    local profit, cost = O.figures(row)
    if profit == nil or cost == nil or cost <= 0 then return nil end
    return profit / cost * 100
end

-- Rounds half away from zero.
function O.whole(percent)
    if percent >= 0 then return math.floor(percent + 0.5) end
    return -math.floor(-percent + 0.5)
end

function BBB:CraftMarginText(percent)
    if not O.number(percent) then return nil end
    local n = O.whole(percent)
    local digits = ("%.0f"):format(math.abs(n))
    if O.callable(BBB.GroupDigits) then
        local ok, grouped = pcall(BBB.GroupDigits, digits)
        if ok and type(grouped) == "string" then digits = grouped end
    end
    return BBB.FormatLabel("CRAFT_MARGIN_PERCENT", "%s%%", (n < 0 and "-" or "") .. digits)
end

function BBB:CraftOverviewMarginCell(row)
    if BBB.CRAFT_OVERVIEW_ENABLED ~= true then return nil end
    return self:CraftMarginText(self:CraftMargin(row))
end

--- Writes a Known row's margin on its hover where the list has no room for the Margin column.
function BBB:CraftOverviewHover(row, columnShown, write)
    if columnShown or type(write) ~= "table" or not O.callable(write.Pair) then return end
    local text = self:CraftOverviewMarginCell(row)
    if text ~= nil then write:Pair(BBB.LocaleLabel("CRAFT_COL_MARGIN", "Margin"), text) end
end

-- Keeps `figure` in `acc` if it is the oldest yet. A made material is dated by the price it was
-- made from, as the row's own age cell dates it.
function O.consider(acc, figure)
    if type(figure) == "table" and figure.basis == "made" then figure = figure.from end
    if type(figure) ~= "table" then return end
    local at = nil
    if O.callable(BBB.CraftFigureStamp) then
        local ok, stamp = pcall(BBB.CraftFigureStamp, BBB, figure)
        if ok and O.number(stamp) then at = stamp end
    end
    local older = BBB.CraftFigureOlder
    if O.callable(older) and older(figure, at, acc.figure, acc.at) then acc.figure, acc.at = figure, at end
end

-- Every price behind a row's figures: each material's, and the one its product is counted at
-- (BBB.CraftSaleFigure).
function O.dates(acc, row)
    local sums = type(row.math) == "table" and row.math or nil
    if sums == nil then return end
    for _, part in ipairs(type(sums.parts) == "table" and sums.parts or {}) do
        if type(part) == "table" then O.consider(acc, part.figure) end
    end
    O.consider(acc, BBB.CraftSaleFigure(sums))
end

-- Sorts `values` in place.
function O.median(values)
    local n = #values
    if n == 0 then return nil end
    table.sort(values)
    if n % 2 == 1 then return values[(n + 1) / 2] end
    return (values[n / 2] + values[n / 2 + 1]) / 2
end

function O.before(a, b)
    if a.profit ~= b.profit then return a.profit > b.profit end
    if a.margin ~= b.margin then
        if a.margin == nil then return false end
        if b.margin == nil then return true end
        return a.margin > b.margin
    end
    return tostring(a.key) < tostring(b.key)
end

-- Every recipe this character knows, before the Known list's chooser and filters.
function O.knownRows(self)
    if not O.callable(self.CraftBomRows) or not O.callable(self.CraftQuoteMemo) then return nil end
    local basis = O.callable(self.CraftOverlayBasis) and self:CraftOverlayBasis() or nil
    local ok, rows = pcall(function()
        return self:CraftBomRows(nil, self:CraftQuoteMemo(basis, nil, true))
    end)
    return ok and type(rows) == "table" and rows or nil
end

--- The overview of `rows` (the Recipes rows the Known list holds; every known recipe where
--- nil): `{ priced, paying, median, best = { { key, row, profit, margin } }, stamp, oldest,
--- ageText }`, or nil where no row shows a profit. `priced` counts the rows with a profit,
--- `paying` those whose profit is over nothing, `median` their margins' middle (nil where none
--- has one), `best` the paying rows making the most each that may lead (`BBB:CraftMayLead`: never a
--- product nobody lists, or one or two do, nor a craft cooling; at most BBB.CRAFT_OVERVIEW_BEST), `stamp` and
--- `oldest` the oldest price behind every priced row and `ageText` its words.
function BBB:CraftOverviewModel(rows)
    if BBB.CRAFT_OVERVIEW_ENABLED ~= true then return nil end
    if rows == nil then rows = O.knownRows(self) end
    if type(rows) ~= "table" then return nil end
    local model = { priced = 0, paying = 0, best = {} }
    local margins, paying, acc = {}, {}, {}
    for _, row in ipairs(rows) do
        local profit = O.figures(row)
        if profit ~= nil then
            model.priced = model.priced + 1
            O.dates(acc, row)
            if profit > 0 then
                model.paying = model.paying + 1
                local margin = self:CraftMargin(row)
                if margin ~= nil then margins[#margins + 1] = margin end
                if not O.callable(self.CraftMayLead) or self:CraftMayLead(row.key, row.math) then
                    paying[#paying + 1] = { key = row.key, row = row, profit = profit, margin = margin }
                end
            end
        end
    end
    if model.priced == 0 then return nil end
    model.median = O.median(margins)
    table.sort(paying, O.before)
    for index = 1, math.min(O.BEST, #paying) do model.best[index] = paying[index] end
    model.stamp, model.oldest = acc.at, acc.figure
    if acc.figure ~= nil and O.callable(self.CraftFigureAgeText) then
        local ok, text = pcall(self.CraftFigureAgeText, self, acc.figure)
        if ok and type(text) == "string" and text ~= "" then model.ageText = text end
    end
    return model
end

--- The recipe the band names first over every profession, whatever chip, search or tick the list
--- stands under, less the ones the player hid and those under their profit floor: `{ key, row,
--- profit, margin, oldest }`, `oldest` the oldest figure behind that profit, or nil where none pays.
--- `turn`, where given, runs after every recipe priced, outside any pcall: a caller that spreads the
--- pricing over frames yields in it.
function BBB:CraftOverviewFirst(turn)
    if BBB.CRAFT_OVERVIEW_ENABLED ~= true or not O.callable(self.CraftBomRows)
        or not O.callable(self.CraftQuoteMemo) then
        return nil
    end
    local memo = self:CraftQuoteMemo(O.callable(self.CraftOverlayBasis) and self:CraftOverlayBasis() or nil,
        nil, true)
    memo.turn = turn
    local rows, kept, hidden = self:CraftBomRows(nil, memo), {}, {}
    memo.turn = nil
    for _, key in ipairs(self:CraftBomHidden()) do hidden[key] = true end
    local floor = self:CraftBomFloor() or 0
    for _, row in ipairs(rows) do
        if not hidden[row.key] and (O.figures(row) or -1) >= floor then kept[#kept + 1] = row end
    end
    local model = self:CraftOverviewModel(kept)
    local best = model and model.best[1] or nil
    if best == nil then return nil end
    local alone = self:CraftOverviewModel({ best.row })
    return { key = best.key, row = best.row, profit = best.profit, margin = best.margin,
        oldest = alone and alone.oldest or nil }
end

function BBB:CraftOverviewHeadText(model)
    if type(model) ~= "table" then return nil end
    local median = self:CraftMarginText(model.median)
    if median ~= nil then
        return BBB.FormatLabel("CRAFT_OVERVIEW_HEAD", "%d of %d pay · median margin %s",
            model.paying, model.priced, median)
    end
    return BBB.FormatLabel("CRAFT_OVERVIEW_HEAD_BARE", "%d of %d pay", model.paying, model.priced)
end

--- Nil where no figure is dated. A merchant's shipped list price has no age, so his name stands
--- alone.
function BBB:CraftOverviewStampText(model)
    if type(model) ~= "table" or model.ageText == nil then return nil end
    if O.callable(BBB.CraftFigureShipped) and BBB.CraftFigureShipped(model.oldest) then return model.ageText end
    return BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", model.ageText)
end
