-- CraftOverview.lua — the Recipes tab's overview on Retail and WoW Forever: how many of the
-- recipes its Known list holds pay at current prices, their median margin and the five that
-- make the most each and can be sold now, dated by the oldest price behind them; and each row's
-- margin, its profit per craft as a share of its cost per craft. `_Mainline.toc` alone lists
-- this file.
--
-- It reads no price of its own: every figure is a Recipes row's, priced through CraftQueue.lua's
-- quote (`BBB:CraftRowMath` under the profession window's basis, make-or-buy and the vendor's
-- price included), so the band and the list never disagree. It moves nothing, saves nothing and
-- decides nothing: UI/CraftOverviewBand.lua draws what it answers, the list's Margin column draws
-- `BBB:CraftMarginText`, and nothing else reads either.

local _, BBB = ...

if BBB.CRAFT_OVERVIEW_ENABLED == nil then BBB.CRAFT_OVERVIEW_ENABLED = true end

local O = {}

-- How many recipes the band names.
O.BEST = 5
BBB.CRAFT_OVERVIEW_BEST = O.BEST

function O.callable(value) return type(value) == "function" end

function O.number(value)
    return type(value) == "number" and value == value and value ~= math.huge
        and value ~= -math.huge
end

-- A Known row's profit and cost per craft as its list cells show them, or nil where the row
-- shows no profit: a To learn row, a paint with no figures, or a product nothing values.
function O.figures(row)
    if type(row) ~= "table" or row.figures ~= true or row.learnRow then return nil end
    if not O.number(row.profit) then return nil end
    return row.profit, O.number(row.cost) and row.cost or nil
end

--- A row's margin: its profit per craft as a percent of its cost per craft, or nil where it
--- shows no profit or costs nothing.
function BBB:CraftMargin(row)
    local profit, cost = O.figures(row)
    if profit == nil or cost == nil or cost <= 0 then return nil end
    return profit / cost * 100
end

-- A percent to the nearest whole, half away from zero.
function O.whole(percent)
    if percent >= 0 then return math.floor(percent + 0.5) end
    return -math.floor(-percent + 0.5)
end

--- A margin in the client's grouping ("34%", "-12%", "1,250%"), or nil for none.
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

--- The Recipes list's Margin cell for a row, or nil where it has none.
function BBB:CraftOverviewMarginCell(row)
    if BBB.CRAFT_OVERVIEW_ENABLED ~= true then return nil end
    return self:CraftMarginText(self:CraftMargin(row))
end

--- A Known row's hover, where the list's Margin column is away: its margin, once, under the
--- column's own head.
function BBB:CraftOverviewHover(row, columnShown, write)
    if columnShown or type(write) ~= "table" or not O.callable(write.Pair) then return end
    local text = self:CraftOverviewMarginCell(row)
    if text ~= nil then write:Pair(BBB.LocaleLabel("CRAFT_COL_MARGIN", "Margin"), text) end
end

-- One figure behind a row, held in `acc` where it is the oldest yet: a made material by the
-- price it was made from, as the row's own age cell dates it (Crafting.lua's `oldestFigure`).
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

-- Every price behind a row's figures: each material's, and the product's save where a vendor
-- pays most for it, which no price dates.
function O.dates(acc, row)
    local sums = type(row.math) == "table" and row.math or nil
    if sums == nil then return end
    for _, part in ipairs(type(sums.parts) == "table" and sums.parts or {}) do
        if type(part) == "table" then O.consider(acc, part.figure) end
    end
    if sums.sale ~= "vendor" then O.consider(acc, sums.valueFigure) end
end

-- The middle of `values` (sorted here): the mean of the two middle ones for an even count.
function O.median(values)
    local n = #values
    if n == 0 then return nil end
    table.sort(values)
    if n % 2 == 1 then return values[(n + 1) / 2] end
    return (values[n / 2] + values[n / 2 + 1]) / 2
end

-- Most profit per craft first; a tie by the greater margin, one with none after; then the key.
function O.before(a, b)
    if a.profit ~= b.profit then return a.profit > b.profit end
    if a.margin ~= b.margin then
        if a.margin == nil then return false end
        if b.margin == nil then return true end
        return a.margin > b.margin
    end
    return tostring(a.key) < tostring(b.key)
end

-- Every recipe this character knows, as the Known list holds them before its chooser and
-- filters, priced by the profession window's basis on a memo of their own.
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
--- has one), `best` the paying rows making the most each that may lead (`BBB:CraftMayLead`: never
--- a product nobody lists nor a craft cooling; at most BBB.CRAFT_OVERVIEW_BEST), `stamp` and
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

--- The band's head: how many pay of those priced, and their median margin where one stands.
function BBB:CraftOverviewHeadText(model)
    if type(model) ~= "table" then return nil end
    local median = self:CraftMarginText(model.median)
    if median ~= nil then
        return BBB.FormatLabel("CRAFT_OVERVIEW_HEAD", "%d of %d pay · median margin %s",
            model.paying, model.priced, median)
    end
    return BBB.FormatLabel("CRAFT_OVERVIEW_HEAD_BARE", "%d of %d pay", model.paying, model.priced)
end

--- The band's stamp: the oldest price behind its figures, or nil where none is dated; a merchant
--- by name alone where nothing but his list prices stand behind them.
function BBB:CraftOverviewStampText(model)
    if type(model) ~= "table" or model.ageText == nil then return nil end
    if O.callable(BBB.CraftFigureShipped) and BBB.CraftFigureShipped(model.oldest) then return model.ageText end
    return BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", model.ageText)
end
