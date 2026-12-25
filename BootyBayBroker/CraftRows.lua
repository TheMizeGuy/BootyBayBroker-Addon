-- What a recipe's row says on the Crafting pages besides its figures (Retail and WoW Forever): what
-- holds it back, how long it casts, how old its prices are, how it sells, and the order of each
-- view. It must load after Crafting.lua, whose private table it takes.

local _, BBB = ...

local view = BBB._craftingShared
if type(view) ~= "table" then return end

local UI = BBB.UI
local label = BBB.LocaleLabel

local R = {}

local function callable(value) return type(value) == "function" end

-- ── What holds a recipe back ────────────────────────────────────────────────

--- Notes on `row` what besides materials stops it now: `lacks` (missing station and tools) and
--- `cooling` (seconds left on its cooldown). Where the bags cover a craft and the game has not
--- said, a station may stand near, so nothing is reported. `makes` is 0 while either stops it, and
--- at most 1 for a recipe that has a cooldown but is ready now; `covers` keeps what the bags allow.
--- `asked`: the game itself said so.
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

-- No event says when a station comes near, so `CraftLook` keeps asking for this section.
R.PLACE = { visible = function() return view.active == true end, repaint = function() view.repaintSoon() end }

--- Asks the game again each second about the recipe whose press is greyed, and about each station
--- or tool a row waits for while its materials are in the bags.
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
--- waits for nothing else: one stop away from being made. `sold` keeps what was asked, by item. Asked
--- through `view.canMake`, the one rule of what can be made.
function view.merchantCovers(self, row, sold)
    if row.learnRow or not row.readable or (tonumber(row.short) or 0) < 1 or row.lacking ~= nil or row.cooling ~= nil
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

function view.readyIn(seconds)
    return BBB.FormatLabel("CRAFT_COOLDOWN_IN", "Ready in %s", BBB.AgeSpanText(math.max(60, seconds)))
end

function view.lackEntries(self, row)
    local out = {}
    for index = 1, row.lacking or 0 do
        out[index] = BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", 1,
            self:CraftReagentName({ itemId = row.lacks[index].itemId }))
    end
    return out
end

--- On To learn: the station this craft needs, its price, and whether Pays back includes it.
function view.stationHover(self, row, write)
    if row.station == nil then return end
    local name = self:CraftReagentName({ itemId = row.station })
    local words = type(row.payback) == "number" and row.stationFigure ~= nil
        and BBB.FormatLabel("CRAFT_LEARN_STATION", "Pays back includes %s", name)
        or BBB.FormatLabel("CRAFT_LEVEL_NEEDS_TOOL", "Needs: %s", name)
    if row.stationFigure == nil then return write:Text(words) end
    write:Pair(words, self:FormatMoneyIcons(row.stationFigure.copper))
end

--- What is bought once however many are made: the price of missing stations and tools, nil where
--- one has no price. Second, the row's sums with those parts, from which the oldest price is shown.
function view.sumsWithLacks(self, row, crafts)
    local sums, parts, owed = row.math, {}, 0
    for index, part in ipairs(sums.parts or {}) do parts[index] = part end
    local plan = view.rowPlan(self, row, crafts)
    for _, item in ipairs(plan ~= nil and plan.toGet or {}) do
        local figure = self:CraftQuote(item, plan.memo, true)
        owed = owed ~= nil and figure ~= nil and owed + figure.copper or nil
        parts[#parts + 1] = { figure = figure }
    end
    return owed, { parts = parts, valueFigure = sums.valueFigure, dustFigure = sums.dustFigure, sale = sums.sale }
end

-- ── How long it takes ───────────────────────────────────────────────────────

function view.castingText(seconds)
    local span = BBB.AgeSpanText(seconds, { units = 2 })
    return span ~= nil and BBB.FormatLabel("CRAFT_LEVEL_CASTING", "%s crafting", span) or nil
end

function view.pressText(self, key, casts)
    local span = BBB.AgeSpanText((self:CraftSeconds(key) or 0) * casts, { units = 2 })
    if span == nil then return BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES", "Each press makes %d.", casts) end
    return BBB.FormatLabel("CRAFT_QUEUE_PRESS_MAKES_TIME", "Each press makes %d · %s crafting", casts, span)
end

--- Whether the book knows the cast time, then what the Recipes bar says: the time for `wanted`
--- crafts with their parts, or what each press makes where the bags cover only `makes`. Third, that
--- text without its time, for a narrow bar.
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

-- When the price was seen, and one word for its source: none for a delivered price, or the first
-- name of the player whose scan it was. Third, true where that name was shortened.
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

--- Second answer: the full words for the hover, where the cell shows only a player's first name.
function view.ageCell(self, figure, whole)
    local at, word, more = R.seen(figure)
    if at == nil or at <= 0 or not callable(self.ScanAgeText) then return whole end
    local age = self:ScanAgeText(at)
    if word == nil then return age end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", word, age),
        more and view.figureWords(self, figure) or nil
end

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

function R.quoteOf(row)
    local sums = type(row) == "table" and type(row.math) == "table" and row.math or nil
    local figure = sums ~= nil and (sums.quoteFigure or sums.valueFigure) or nil
    return type(figure) == "table" and type(figure.quote) == "table" and figure.quote or nil
end

--- How the product of a recipe priced by `sums` sells, for a line that names the recipe: "to a vendor" or
--- "disenchanted" where its figure counts that, else about how many a day ("~38/day"), else how many
--- are listed ("44 listed"), or nil.
function BBB:CraftSellsText(sums)
    local way = BBB.CraftSaleWord(sums)
    if way ~= nil then return way end
    local row = { math = sums }
    local day = view.soldCell(self, row)
    if day ~= nil then return BBB.FormatLabel("CRAFT_OVERVIEW_SOLD", "%s/day", day) end
    return (view.listedText(row))
end

--- Whether a paying recipe, of the key `key` and priced by `sums`, may be named among those that pay
--- best: its product is listed now, and as more than one or two whose price nobody else holds to, or
--- the figure it is counted at needs no buyer of it, and no cooldown holds it back.
function BBB:CraftMayLead(key, sums)
    if BBB.CraftSaleWord(sums) == nil then
        local _, none, few = view.listedText({ math = sums })
        if none or few then return false end
    end
    return self:CraftCooling(key) == nil
end

-- Listed as often as this at most, a product's price is one or two sellers' wish.
R.FEW_LISTED = 2

--- How `row`'s product stands at the auction house where no estimate of its sales does: "none
--- listed" where a delivery says so, else how many a delivery counted ("44 listed"), or with `bare` the
--- number alone; nil for the player's own scan, which holds no count. The second answer is true for
--- "none listed", the third for one or two.
function view.listedText(row, bare)
    local quote = R.quoteOf(row)
    if quote == nil then return nil end
    -- A newer scan that found one contradicts the delivered "none listed", so a buyout wins.
    if quote.notListed == true and quote.buyout == nil then
        return bare and "0" or label("CRAFT_NONE_LISTED", "none listed"), true
    end
    local count = tonumber(quote.auctions)
    if count == nil or count < 1 then return nil end
    local few = count <= R.FEW_LISTED
    count = view.grouped(count)
    return bare and count or BBB.FormatLabel("CRAFT_COUNT_LISTED", "%s listed", count), nil, few
end

--- Whether nobody lists what `row` makes, and its figure waits for a buyer there: the age of a price nobody
--- asks tells nothing.
function view.unlisted(row)
    return BBB.CraftSaleWord(row.math) == nil and select(2, view.listedText(row)) == true
end

--- After the list's columns are laid: where none of them says how the products sell, the Age cell of a row
--- nobody lists the product of says that (`provider.saysUnlisted`), its rows bound again where that moved.
function view.bomUnlistedFit(list, provider)
    local says = provider.unlisted and list:ColumnShown("sold") ~= true or nil
    if says == provider.saysUnlisted then return end
    provider.saysUnlisted = says
    list:Refresh()
end

--- Decides whether the column is Sold/day or Auctions.
function view.someSold(self, rows)
    for _, row in ipairs(rows) do
        if row.figures and view.soldCell(self, row) ~= nil then return true end
    end
    return false
end

--- The cell of `row` for how its product sells, under the tooltip's own Sold per day switch: "none listed"
--- over any estimate, since nothing stands for sale to be sold, and "1 listed" or "2 listed", since that
--- many hold its price up; then the estimate; then the count listed.
--- `counted`, where no row of the list has an estimate: the count alone, under Auctions.
function view.sellsCell(self, row, counted)
    if not callable(self.Preference) or self:Preference("tooltip.sold") ~= true then return nil end
    if counted then return (view.listedText(row, true)) end
    local listed, none, few = view.listedText(row)
    if none or few then return listed end
    return view.soldCell(self, row) or listed
end

--- A row's hover for where its product sells, where no cell says so (`said`: the Sold/day column
--- stands): to a vendor, at what one pays, or disenchanted, at what its materials bring after the cut; or
--- nowhere now, since nobody lists one, or how few do.
function view.saleHover(self, row, write, said)
    local sums = row.figures and type(row.math) == "table" and row.math or nil
    if sums == nil then return end
    local way = BBB.CraftSaleWord(sums)
    if way ~= nil then
        write:Pair(BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s",
            label("CRAFT_FIGURE_VALUE", "Sells for"), way),
            self:FormatMoneyIcons(sums.sale == "vendor" and sums.vendor or sums.dust))
        return
    end
    local listed, none, few = view.listedText(row)
    if (none or few) and not said then write:Text(UI.OpenOnCapital(listed)) end
end

-- ── The order each view opens on, and keeps ─────────────────────────────────
--
-- Each view keeps the order the player gave it for the session; Known's is also saved.
view.sorts = {}

R.OPENS = {
    known = function() return { key = "profit", dir = "desc" } end,
    all = function() return { key = "short", dir = "desc" } end,
    learn = function(self)
        if view.learnBook(self) then return { key = "payback", dir = "asc" } end
        return { key = "profit", dir = "desc" }
    end,
}

function view.viewName(self)
    local flag = view.learnFlag(self)
    return flag == false and "known" or flag == "all" and "all" or "learn"
end

--- The player's own order while its column is on screen, else the one the view opens on. A view
--- never takes over another view's order.
function view.sortView(self, list)
    local name = view.viewName(self)
    local want = view.sorts[name] or (name == "known" and view.storedSort(self)) or nil
    if want == nil or list:ColumnShown(want.key) ~= true then want = R.OPENS[name](self) end
    if list:SortKey() == want.key and list:SortDirection() == want.dir then return end
    view.bomSortBy(list, want.key, want.dir)
end

--- What a To learn row's Pays back sorts by, `down` where the list runs from most crafts to fewest:
--- among equals the bigger profit first; one that costs nothing (its item in the bags, Merchant's Favor
--- a crate pays for itself) as no craft at all; one that pays at a cost not yet known after every
--- number; and one that never pays last (nil), whichever way the list runs.
function view.paybackSort(row, down)
    local profit = type(row.profit) == "number" and row.profit or 0
    if profit <= 0 then return nil end
    local crafts = type(row.payback) == "number" and row.payback or nil
    if crafts == nil and row.station == nil and type(row.learnFigure) == "table"
        and row.learnFigure.copper == 0 then
        crafts = 0
    end
    if crafts == nil then crafts = down and -2 or 1e9 end
    -- Between 0 and 1, and smaller for a bigger profit, so it only breaks ties.
    local tie = 1 - profit / (profit + 10000)
    return down and crafts - tie or crafts + tie
end

-- ── The band over the Known list ────────────────────────────────────────────

--- Not over the most profit first order, whose first rows it would repeat. The band waits until the
--- pointer has left the headers, so that the list does not move under a click.
function view.bandWanted(list)
    local wanted = not (list:SortKey() == "profit" and list:SortDirection() == "desc")
    local over = view.bandOn ~= nil and wanted ~= view.bandOn
        and BBB.PlainValue(list.header:IsMouseOver()) == true
    R.watchHeads(list, over)
    if over then return view.bandOn end
    view.bandOn = wanted
    return wanted
end

-- No event says when the pointer leaves, so look once a frame while waiting.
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

--- For this session only.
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

--- The width the tick needs in the filter row, with its gap: `say` is its full words, "short", or
--- nil for none.
function view.makeableNeed(row, say)
    local tick = row.makeable
    if tick == nil or say == nil then return 0 end
    tick.short = say == "short"
    tick:Refresh()
    return tick:Measure() + view.space("md", 8)
end

--- Without room the tick is hidden and filters nothing: a list must never be narrowed with no
--- control to undo it.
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

function view.onlyMakeable() return view.makeable == true and view.makeableFits ~= false end

-- ── Recipes put away on To learn ────────────────────────────────────────────

--- Known has its own list of hidden recipes, because learning a recipe takes it off the other.
function view.hiddenField(self) return view.learnShown(self) and "craftLearnHidden" or "craftHidden" end

--- Whether `row` can be hidden with the detail's Hide: any known recipe, and one still to learn where
--- the view has the press that brings it back (WoW Forever).
function view.hideable(row)
    if not row.learnRow then return true end
    return view.learnFilters ~= nil and view.learnFilters.struck ~= nil and row.learnStanding ~= "known"
end

--- A set of recipe keys, and how many.
function BBB:CraftLearnPutAway()
    local read = view.learnBook(self) and view.hiddenRead("craftLearnHidden") or nil
    return read ~= nil and read.set or {}, read ~= nil and #read.list or 0
end

--- Leaves out the recipes put away; `learnStruck` counts them and `struckNames` names them.
function view.learnKept(self, rows)
    view.learnStruck, view.struckNames = 0, nil
    if view.learnFilters == nil or view.learnFilters.struck == nil then return rows end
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

--- For the "Hide bind on pickup" filter: the recipe item binds, is not in the bags, has no price in
--- gold or Favor and no merchant known to sell it, so nothing says how to get it.
function view.itemOutOfReach(self, row)
    local learn = type(row.learn) == "table" and row.learn or nil
    return row.figures == true and row.learnStanding ~= "known" and learn ~= nil and learn.kind == "item"
        and learn.bop == true and learn.held ~= true and row.learnFigure == nil and row.learnWhy ~= "sold"
        and not (callable(self.CraftLearnFavorText) and self:CraftLearnFavorText(learn.item) ~= nil)
end
