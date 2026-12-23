-- CraftRows.lua — Retail and WoW Forever: what a recipe's row says on the Crafting pages beside its
-- figures: what holds it back besides its materials (a station, a tool, a cooldown), how long it
-- casts, how old its prices are, how it sells, and the order each view of the Recipes list opens
-- on. `_Mainline.toc` alone lists it, after Crafting.lua, whose private table it takes at load. It
-- crafts nothing, buys nothing and reads no price but a lacking item's.

local _, BBB = ...

local view = BBB._craftingShared
if type(view) ~= "table" then return end

local UI = BBB.UI
local label = BBB.LocaleLabel

local R = {}

local function callable(value) return type(value) == "function" end

-- ── What holds a recipe back ────────────────────────────────────────────────

--- What beside its materials keeps `row`, a record of the recipe `key` over the bags `carried`, from
--- being made now: `lacks`, the station and the tools it needs that are not here (BBB:CraftLacks), how
--- many they are, `lacking`, their figures by `memo` under `lackFigures`, and `asked` where the game
--- itself said so; and `cooling`, the seconds its cooldown still runs. Where the bags cover a craft and
--- the game has said nothing, a station may stand near and none of it is there: the row waits for its
--- window or its press as ever. A row lacking or cooling makes none now, a recipe with a cooldown one at a
--- time; `covers` keeps what the bags alone cover.
function view.holdBack(self, row, key, carried, memo)
    local recipe = callable(self.CraftBookRecipe) and self:CraftBookRecipe(key) or nil
    local lacks, answered = self:CraftLacks(key, carried)
    if #lacks > 0 and (answered or row.learnRow or (tonumber(row.makes) or 0) < 1) then
        row.lacks, row.lacking, row.asked, row.lackFigures = lacks, #lacks, answered, {}
        for index, need in ipairs(lacks) do
            row.lackFigures[index] = memo ~= nil and self:CraftQuote(need.itemId, memo, true) or false
        end
    end
    if row.learnRow then return end
    row.cooling = self:CraftCooling(key)
    row.covers = row.makes
    if row.makes == nil then return end
    if row.lacking ~= nil or row.cooling ~= nil then
        row.makes = 0
    elseif recipe ~= nil and recipe.cooldown ~= nil and row.makes > 1 then
        row.makes = 1
    end
end

-- This section, as a place that waits for what no event says (BBB:CraftLook).
R.PLACE = { visible = function() return view.active == true end, repaint = function() view.repaintSoon() end }

--- After a paint: the game is asked again each second about the recipe of a press on screen it greyed for
--- a need (`view.greyedFor`), and about each station and tool that a row of `rows` waits for alone, its
--- materials in the bags.
function view.lookAgain(self, rows)
    local wants, asked, seen = {}, {}, {}
    local function want(key)
        if key ~= nil and not asked[key] then
            asked[key] = true
            wants[#wants + 1] = { key = key, said = self:CraftNeedText(key) }
        end
    end
    want(view.greyedFor)
    for _, row in ipairs(rows or {}) do
        local waits = not row.learnRow and row.asked and (tonumber(row.covers) or 0) >= 1 and row.lacks or {}
        for _, need in ipairs(waits) do
            if not seen[need.itemId] then
                seen[need.itemId] = true
                want(row.recipeKey or row.key)
            end
        end
    end
    self:CraftLook(R.PLACE, wants)
end

--- Whether `row` is short of nothing but goods a merchant sells without limit (BBB:MerchantPriceFor) and
--- waits for nothing else: one stop away from being made. `sold` keeps what was asked, by item.
function view.merchantCovers(self, row, sold)
    if not row.readable or (tonumber(row.short) or 0) < 1 or row.lacking ~= nil or row.cooling ~= nil
        or not callable(self.MerchantPriceFor) or view.rowLocked(row) then
        return false
    end
    for _, reagent in ipairs(row.reagents) do
        local had = (tonumber(reagent.missing) or 0) <= 0
        for index = 0, #(reagent.alternatives or {}) do
            local id = index == 0 and reagent.itemId or reagent.alternatives[index]
            if not had and sold[id] == nil then sold[id] = self:MerchantPriceFor(id) ~= nil end
            had = had or sold[id]
        end
        if not had then return false end
    end
    return true
end

--- "Ready in 14 h" for `seconds` of a cooldown still to run, a minute at the least.
function view.readyIn(seconds)
    return BBB.FormatLabel("CRAFT_COOLDOWN_IN", "Ready in %s", BBB.AgeSpanText(math.max(60, seconds)))
end

--- Each thing `row` lacks beside its materials as its words count it ("1 × Loom").
function view.lackEntries(self, row)
    local out = {}
    for index = 1, row.lacking or 0 do
        out[index] = BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", 1,
            self:CraftReagentName({ itemId = row.lacks[index].itemId }))
    end
    return out
end

--- A To learn row's hover for the camp station its craft needs and this character lacks: its price,
--- and that Pays back counts one where it does.
function view.stationHover(self, row, write)
    if row.station == nil then return end
    local name = self:CraftReagentName({ itemId = row.station })
    local words = type(row.payback) == "number" and row.stationFigure ~= nil
        and BBB.FormatLabel("CRAFT_LEARN_STATION", "Pays back includes %s", name)
        or BBB.FormatLabel("CRAFT_LEVEL_NEEDS_TOOL", "Needs: %s", name)
    if row.stationFigure == nil then return write:Text(words) end
    write:Pair(words, self:FormatMoneyIcons(row.stationFigure.copper))
end

--- What `crafts` crafts of `row` take once, however many they are: the price of the stations and tools they
--- and the parts made for them still need, as the queue's profit counts them (CraftPlan.lua's `toGet`), nil
--- where one has none; and the sums `row` is priced by with them, for the oldest price behind a batch that
--- pays for them.
function view.sumsWithLacks(self, row, crafts)
    local sums, parts, owed = row.math, {}, 0
    for index, part in ipairs(sums.parts or {}) do parts[index] = part end
    local plan = view.rowPlan(self, row, crafts)
    for _, item in ipairs(plan ~= nil and plan.toGet or {}) do
        local figure = self:CraftQuote(item, plan.memo, true)
        owed = owed ~= nil and figure ~= nil and owed + figure.copper or nil
        parts[#parts + 1] = { figure = figure }
    end
    return owed, { parts = parts, valueFigure = sums.valueFigure, sale = sums.sale }
end

-- ── How long it takes ───────────────────────────────────────────────────────

--- "5 m crafting", or nil under a minute.
function view.castingText(seconds)
    local span = BBB.AgeSpanText(seconds, { units = 2 })
    return span ~= nil and BBB.FormatLabel("CRAFT_LEVEL_CASTING", "%s crafting", span) or nil
end

--- "Each press makes 5 · 5 m crafting" for a press that makes `casts` of the recipe `key`, the bare
--- count under a minute or where the book does not time it.
function view.pressText(self, key, casts)
    local span = BBB.AgeSpanText((self:CraftSeconds(key) or 0) * casts, { units = 2 })
    if span == nil then return BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES", "Each press makes %d.", casts) end
    return BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES_TIME", "Each press makes %d · %s crafting", casts, span)
end

--- What the Recipes bar says of `wanted` crafts of `row` where the shipped book times them: how long
--- they take, the parts still to be made included (nil under a minute), or where the bags cover only
--- `makes` of them, with no station or tool still to get, what each press makes, and that without its
--- time for a bar with less room. The first answer is whether the book times the recipe.
function view.castNote(self, row, wanted, makes)
    local key = row.recipeKey or row.key
    local cast = self:CraftSeconds(key)
    if cast == nil then return false, nil end
    local covers = tonumber(row.covers) or 0
    if row.lacking == nil and covers >= 1 and makes < wanted then
        return true, view.pressText(self, key, makes),
            BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES", "Each press makes %d.", makes)
    end
    local seconds = cast * wanted
    local plan = covers < wanted and view.rowPlan(self, row, wanted) or nil
    for _, part in ipairs(plan ~= nil and plan.parts or {}) do
        seconds = seconds + (self:CraftSeconds(part.key) or 0) * part.crafts
    end
    return true, view.castingText(seconds)
end

-- ── How old a price is ──────────────────────────────────────────────────────

-- When the price behind `figure` was seen, and the one word its Age cell may carry: none for a
-- delivered price, else "scan", "trainer", "vendor", "made" or the first name of the player whose scan
-- it was. The third answer is true where that player has more of a name.
function R.seen(figure)
    if figure.basis == "made" then
        return type(figure.from) == "table" and R.seen(figure.from) or nil, label("CRAFT_FIGURE_MADE", "made")
    end
    if figure.basis == "vendor" then return tonumber(figure.at), label("CRAFT_FIGURE_VENDOR", "vendor") end
    if figure.basis == "trainer" then return tonumber(figure.at), label("CRAFT_FIGURE_TRAINER", "trainer") end
    local quote = type(figure.quote) == "table" and figure.quote or {}
    if figure.basis == "market" then return tonumber(quote.marketAsOf) end
    local at = tonumber(quote.asOf)
    if quote.source == "scan" or (quote.source == "continuous" and quote.fromScan == true) then
        return at, label("CRAFT_AGE_SCAN_WORD", "scan")
    end
    if quote.source == "peer" then
        local from = type(quote.peerFrom) == "string" and BBB.SafeEcho(quote.peerFrom, 48) or ""
        local first = from:match("^(%S+)%s")
        return from ~= "" and at or nil, first or from, first ~= nil
    end
    return at
end

--- An Age cell's words for one figure: how long ago its price was seen ("32 m ago") and at most one
--- word before it (`R.seen`); `whole`, the figure's own words, where that is not known. The second
--- answer is what the row's hover says for a cell that says less: the figure's whole words where a
--- player is named by the first name alone.
function view.ageCell(self, figure, whole)
    local at, word, more = R.seen(figure)
    if at == nil or at <= 0 or not callable(self.ScanAgeText) then return whole end
    local age = self:ScanAgeText(at)
    if word == nil then return age end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", word, age),
        more and view.figureWords(self, figure) or nil
end

--- A figure's source and age in a detail or a bar: CraftFigureText's words, a delivered price's
--- being its bare age ("16 m ago").
function view.figureWords(self, figure)
    if type(figure) ~= "table" then return nil end
    if figure.basis == "made" and type(figure.from) == "table" and figure.from.basis ~= "made" then
        local from = view.figureWords(self, figure.from)
        if from ~= nil then return BBB.FormatLabel("CRAFT_FIGURE_MADE_AGED", "made · %s", from) end
    end
    if type(figure.quote) ~= "table" or not callable(self.PriceAgeText) then
        return self:CraftFigureText(figure, true)
    end
    return (self:PriceAgeText(figure.quote, figure.basis == "market" and "market" or nil, true, true))
end

-- ── How it sells ────────────────────────────────────────────────────────────

-- The quote that values `row`'s product, where one does.
function R.quoteOf(row)
    local sums = type(row) == "table" and type(row.math) == "table" and row.math or nil
    local figure = sums ~= nil and (sums.quoteFigure or sums.valueFigure) or nil
    return type(figure) == "table" and type(figure.quote) == "table" and figure.quote or nil
end

--- How the product of a recipe priced by `sums` sells, for a line that names the recipe: about how many
--- a day ("~38/day"), else how many are listed ("44 listed"), or nil.
function BBB:CraftSellsText(sums)
    local row = { math = sums }
    local day = view.soldCell(self, row)
    if day ~= nil then return BBB.FormatLabel("CRAFT_OVERVIEW_SOLD", "%s/day", day) end
    return (view.listedText(row))
end

--- Whether a paying recipe, of the key `key` and priced by `sums`, may be named among those that pay
--- best: somebody lists its product now, or a vendor pays the figure it is counted at, and no
--- cooldown holds it back.
function BBB:CraftMayLead(key, sums)
    if sums.sale ~= "vendor" and select(2, view.listedText({ math = sums })) then return false end
    return self:CraftCooling(key) == nil
end

--- How `row`'s product stands at the auction house where no estimate of its sales does: "none
--- listed" where a delivery says so, else how many a delivery counted ("44 listed"), or with `bare` the
--- number alone; nil for the player's own scan, which holds no count. The second answer is true for
--- "none listed".
function view.listedText(row, bare)
    local quote = R.quoteOf(row)
    if quote == nil then return nil end
    -- The delivery's word goes by its own list: a newer scan that found one up says otherwise.
    if quote.notListed == true and quote.buyout == nil then
        return bare and "0" or label("CRAFT_NONE_LISTED", "none listed"), true
    end
    local count = tonumber(quote.auctions)
    if count == nil or count < 1 then return nil end
    count = view.grouped(count)
    return bare and count or BBB.FormatLabel("CRAFT_COUNT_LISTED", "%s listed", count)
end

--- Whether a row of `rows` has an estimate of its product's sales to show: their column is then Sold/day,
--- else the Market's Auctions.
function view.someSold(self, rows)
    for _, row in ipairs(rows) do
        if row.figures and view.soldCell(self, row) ~= nil then return true end
    end
    return false
end

--- The cell of `row` for how its product sells, under the tooltip's own Sold per day switch: "none listed"
--- over any estimate, since nothing stands for sale to be sold; then the estimate; then the count listed.
--- `counted`, where no row of the list has an estimate: the count alone, under Auctions.
function view.sellsCell(self, row, counted)
    if not callable(self.Preference) or self:Preference("tooltip.sold") ~= true then return nil end
    if counted then return (view.listedText(row, true)) end
    local listed, none = view.listedText(row)
    if none then return listed end
    return view.soldCell(self, row) or listed
end

--- A row's hover for where its product sells, where no cell says so (`said`: the Sold/day column
--- stands): to a vendor, at what one pays; or nowhere now, since nobody lists one.
function view.saleHover(self, row, write, said)
    local sums = row.figures and type(row.math) == "table" and row.math or nil
    if sums == nil then return end
    if sums.sale == "vendor" then
        write:Pair(BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s",
            label("CRAFT_FIGURE_VALUE", "Sells for"), label("CRAFT_FIGURE_TO_VENDOR", "to a vendor")),
            self:FormatMoneyIcons(sums.vendor))
        return
    end
    local listed, none = view.listedText(row)
    if none and not said then write:Text(UI.OpenOnCapital(listed)) end
end

-- ── The order each view opens on, and keeps ─────────────────────────────────
-- Known, To learn and All each open on an order of their own and keep the one the player gave them
-- for the session; Known's is stored besides (`view.storedSort`). To learn opens on what pays back
-- soonest where the client says what learning costs, All on what can be had soonest.
view.sorts = {}

R.OPENS = {
    known = function() return { key = "profit", dir = "desc" } end,
    all = function() return { key = "short", dir = "desc" } end,
    learn = function(self)
        if view.learnBook(self) then return { key = "payback", dir = "asc" } end
        return { key = "profit", dir = "desc" }
    end,
}

--- The view of the Recipes list on screen: "known", "learn" or "all".
function view.viewName(self)
    local flag = view.learnFlag(self)
    return flag == false and "known" or flag == "all" and "all" or "learn"
end

--- Keep `list` in the order of the view on screen: the one the player gave that view, while its
--- column stands, else the one it opens on (whose own column a narrow list may have dropped). A view
--- never takes the order of the one the player came from.
function view.sortView(self, list)
    local name = view.viewName(self)
    local want = view.sorts[name] or (name == "known" and view.storedSort(self)) or nil
    if want == nil or list:ColumnShown(want.key) ~= true then want = R.OPENS[name](self) end
    if list:SortKey() == want.key and list:SortDirection() == want.dir then return end
    view.bomSortBy(list, want.key, want.dir)
end

--- What a To learn row's Pays back sorts by, `down` where the list runs from most crafts to fewest:
--- among equals the bigger profit first; a recipe item already in the bags, which costs nothing, as
--- no craft at all; one that pays at a cost not yet known after every number; and one that never pays
--- last (nil), whichever way the list runs.
function view.paybackSort(row, down)
    local profit = type(row.profit) == "number" and row.profit or 0
    if profit <= 0 then return nil end
    local crafts = type(row.payback) == "number" and row.payback or nil
    if crafts == nil and row.station == nil and type(row.learnFigure) == "table"
        and row.learnFigure.basis == "held" then
        crafts = 0
    end
    if crafts == nil then crafts = down and -2 or 1e9 end
    -- Under one, and less the more it earns.
    local tie = 1 - profit / (profit + 10000)
    return down and crafts - tie or crafts + tie
end

-- ── The band over the Known list ────────────────────────────────────────────

--- Whether the overview band stands over `list`: in any order but the most profit first, whose own
--- first rows it would repeat. A head pressed leaves the list where it is: the band comes or goes
--- once the pointer has left the heads.
function view.bandWanted(list)
    local wanted = not (list:SortKey() == "profit" and list:SortDirection() == "desc")
    local over = view.bandOn ~= nil and wanted ~= view.bandOn
        and BBB.PlainValue(list.header:IsMouseOver()) == true
    R.watchHeads(list, over)
    if over then return view.bandOn end
    view.bandOn = wanted
    return wanted
end

-- While the band waits for the pointer, one script a frame looks for it to leave the heads.
function R.watchHeads(list, on)
    if (view.headsWatched == true) == on then return end
    view.headsWatched = on
    list.header:SetScript("OnUpdate", on and function(header)
        if BBB.PlainValue(header:IsMouseOver()) ~= true then
            R.watchHeads(list, false)
            view.repaintSoon()
        end
    end or nil)
end

-- ── Only what I can make ────────────────────────────────────────────────────

--- The tick at the right end of the Known list's filter row: the list keeps only what can be made
--- now, and the tick says how many recipes that is. This session's alone.
function view.buildMakeable(row, height)
    local tick
    tick = UI.CheckBox(row, { row = true, faceRoom = true, height = height,
        onToggle = function(on)
            view.filterClick(tick, function(self)
                view.makeable = on
                self:RefreshCraftingSection()
            end)
        end })
    if tick == nil then return end
    row.makeable = tick
    local function whole()
        return BBB.FormatLabel("CRAFT_BOM_MAKEABLE", "Only what I can make (%d)", view.makeableCount or 0)
    end
    tick:SetWords(function()
        if tick.short ~= true then return whole() end
        return BBB.FormatLabel("CRAFT_BOM_MAKEABLE_SHORT", "Can make (%d)", view.makeableCount or 0)
    end)
    tick._hintFn = function() return tick.short and whole() or nil end
end

--- What the tick and the gap before it take of the filter row in `say`: its whole words, its short
--- ones, or nothing.
function view.makeableNeed(row, say)
    local tick = row.makeable
    if tick == nil or say == nil then return 0 end
    tick.short = say == "short"
    tick:Refresh()
    return tick:Measure() + view.space("md", 8)
end

--- Lay the tick so at the right end of a filter row `width` wide. A row with no room for it draws none
--- and filters nothing by it: never a list narrowed with no control to undo it.
function view.layMakeable(row, width, say)
    local tick = row.makeable
    if tick == nil then return end
    local need = view.makeableNeed(row, say or "short") - view.space("md", 8)
    tick:SetChecked(view.makeable == true)
    tick:SetUIEnabled(view.makeable == true or (view.makeableCount or 0) > 0)
    tick:SetWidth(need)
    tick:ClearAllPoints()
    tick:SetPoint("LEFT", row, "LEFT", math.max(0, width - need), 0)
    if say ~= nil then tick:Show() else tick:Hide() end
    if view.makeableFits ~= (say ~= nil) then
        view.makeableFits = say ~= nil
        if view.makeable then view.repaintSoon() end
    end
end

--- Whether the Known list is narrowed to what can be made now.
function view.onlyMakeable() return view.makeable == true and view.makeableFits ~= false end

-- ── Recipes put away on To learn ────────────────────────────────────────────

--- Where the character keeps the recipes hidden from the view on screen: Known's apart from those put
--- away on To learn and All, which a recipe leaves by being learned.
function view.hiddenField(self) return view.learnShown(self) and "craftLearnHidden" or "craftHidden" end

--- Whether `row` can be hidden with the detail's Hide: any known recipe, and one still to learn where
--- the view has the row of filters whose press brings it back (WoW Forever).
function view.hideable(row)
    if not row.learnRow then return true end
    return view.learnFilters ~= nil and row.learnStanding ~= "known"
end

--- The recipes this character put away from To learn, as a set of their keys, and how many: for a
--- count of that view taken elsewhere.
function BBB:CraftLearnPutAway()
    local read = view.learnBook(self) and view.hiddenRead("craftLearnHidden") or nil
    return read ~= nil and read.set or {}, read ~= nil and #read.list or 0
end

--- `rows` of the To learn or All view without the recipes put away, counting them on
--- `view.learnStruck` and naming them on `view.struckNames`.
function view.learnKept(self, rows)
    view.learnStruck, view.struckNames = 0, nil
    if view.learnFilters == nil then return rows end
    local read = view.hiddenRead("craftLearnHidden")
    local set = read ~= nil and read.set or {}
    if next(set) == nil then return rows end
    local out, names = {}, {}
    for _, row in ipairs(rows) do
        if set[row.key] and row.learnStanding ~= "known" then
            names[#names + 1] = self:CraftBomRecipeName(row)
        else
            out[#out + 1] = row
        end
    end
    table.sort(names)
    view.learnStruck, view.struckNames = #names, table.concat(names, "\n")
    return out
end

--- Whether "Hide bind on pickup" hides `row`, a recipe not known yet, for its recipe item: one that
--- binds, is not in the bags and has no price in gold or Favor, so nothing says what it takes to have.
function view.itemOutOfReach(self, row)
    local learn = type(row.learn) == "table" and row.learn or nil
    return row.figures == true and row.learnStanding ~= "known" and learn ~= nil and learn.kind == "item"
        and learn.bop == true and learn.held ~= true and row.learnFigure == nil
        and not (callable(self.CraftLearnFavorText) and self:CraftLearnFavorText(learn.item) ~= nil)
end
