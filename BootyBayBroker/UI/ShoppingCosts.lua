-- UI/ShoppingCosts.lua — what a shopping list costs, on Retail and WoW Forever: the list's Cost
-- column, in the Status column's place, and the chosen list's sum over Run the list. A line
-- read at the house costs what its remaining units cost up the listings, worked out by the buy
-- lane's own solver once, as its reading lands. One not read yet costs what the price held for
-- the item makes of it, drawn grey behind "~". Goods a merchant sells for less say what they cost
-- at him, and neither the sum nor Buy next takes them. What stops a line stays a word. It takes
-- the names UI/Shopping.lua shares and hands its own to UI/ShoppingFrames.lua on `own`; the
-- Classic manifests load no such file, and their column keeps its words.

local _, BBB = ...

local UI = BBB.UI
local label = BBB.LocaleLabel

local shopping = BBB._shoppingShared
local TEXT, COLS, own = shopping.TEXT, shopping.COLS, shopping.own
local call, ask, isLocal = shopping.call, shopping.ask, shopping.isLocal
local provider = shopping.provider

-- ── The words ───────────────────────────────────────────────────────────────

function TEXT.costAbout(money) return BBB.FormatLabel("SHOP_COST_ABOUT", "~%s", money) end
function TEXT.onlyListed(count, capped)
    if capped then return BBB.FormatLabel("SHOP_COST_ONLY_AT_MAX", "%d under max", count) end
    return BBB.FormatLabel("SHOP_COST_ONLY_LISTED", "Only %d listed", count)
end
function TEXT.costMerchant(money) return BBB.FormatLabel("SHOP_COST_MERCHANT", "Merchant %s", money) end
function TEXT.sumAbout(money) return BBB.FormatLabel("SHOP_SUM_ABOUT", "About %s", money) end
function TEXT.sumUnpriced(sum, count)
    return BBB.FormatLabel("SHOP_SUM_UNPRICED", "%s plus %d with no price", sum, count)
end

-- The words a Cost cell says in a figure's place, each with its tone's mark: the status
-- column's own, less the ones a figure replaces.
own.COST_WORDS = {
    bought = COLS.badge.bought, unconfirmed = COLS.badge.unconfirmed,
    skipped = COLS.badge.skipped, paused = COLS.badge.paused, blocked = COLS.badge.blocked,
    own_only = COLS.badge.own_only, partial_sample = COLS.badge.partial_sample,
    none_listed = COLS.badge.none_listed,
    over_max = { "muted", "SHOP_STEP_OVER", "Over max" },
}

-- ── The price held for a line ───────────────────────────────────────────────
--
-- Read once a write of the line or a change of the prices, never once a paint: a list holds up
-- to 150 lines.

own.yards = {}

-- The supported figure held for line `task`, the item's market value, else its min buyout
-- (own.worthOf), when it was read, and what a merchant asks for one: `{ figure, at, merchant }`,
-- each nil where nothing says. A synced row reads none. `peek` reads nothing new: nil for a line
-- not read yet.
function own.yardOf(task, peek)
    local uid = task.taskUid
    local yard = own.yards[uid]
    if yard ~= nil and yard.revision == task.revision then return yard end
    if peek then return nil end
    own.hearPrices()
    yard = { revision = task.revision }
    own.yards[uid] = yard
    if isLocal(task) and not task.deal then
        local quote = own.lineQuote(task)
        yard.figure = own.worthOf(quote)
        if yard.figure ~= nil then
            yard.at = tonumber((ask("QuoteFigureStamp", quote, yard.figure.basis)))
        end
        yard.merchant = own.askMerchant(task)
    end
    return yard
end

-- What a merchant asks for one of line `task`'s goods, of those he sells without limit
-- (BBB:MerchantPriceFor): `{ copper, at, other }`, `at` nil for a list price and `other` true
-- where another of the player's characters read it. nil for one version of a piece of gear.
function own.askMerchant(task)
    if (tonumber(task.suffix) or 0) ~= 0 then return nil end
    local copper, at, _, other = ask("MerchantPriceFor", task.itemId)
    copper = tonumber(copper)
    if copper == nil or copper <= 0 then return nil end
    return { copper = copper, at = tonumber(at), other = other == true }
end

-- The same where `units` of them cost `total` at the house, more than he asks; else nil.
function own.merchantUnder(task, units, total)
    local sells = own.yardOf(task).merchant
    if sells == nil or sells.copper * units >= total then return nil end
    return sells
end

-- What he asks where line `task` is his to sell: for less than its reading's listings, else than
-- the price held, else with nothing listed or priced, and within the line's max price. nil for
-- any other line, and for one read here that the player asked for: a click on it, its name
-- picked in the finder, Search this item.
function own.merchantOf(task)
    local yard, uid = own.yardOf(task), task.taskUid
    local sells = yard.merchant
    if sells == nil or (task.capCopper ~= nil and sells.copper > task.capCopper) then return nil end
    local reading = own.readingOf(task)
    local cost = reading ~= nil and reading.cost or nil
    if cost ~= nil and cost.word == nil then
        if own.playerPicked == uid or own.asked == uid then return nil end
        return own.merchantUnder(task, cost.quantity, cost.totalCopper)
    elseif cost == nil and yard.figure ~= nil then
        return own.merchantUnder(task, 1, yard.figure.copper)
    end
    return sells
end

function own.dropYards() own.yards = {} end

-- Whether the player typed the line's max price: one a deal, a press or a copied list set is
-- not theirs in that sense (the Market's deals list stores its prices as typed ones).
function own.capIsTyped(task)
    return task.capCopper ~= nil and task.capBasis == "manual" and task.origin ~= "deals"
end

-- The dearest unit of line `task` that is not dear (BBB:AHBuyDearLimit), or nil where nothing
-- held says: no supported figure, one whose reading nobody can date (`yard.at` is then when it
-- was fetched), or one read longer ago than AH_BUY_HELD_FRESH_SECONDS.
function own.dearLimit(task, peek)
    local yard = own.yardOf(task, peek)
    local readAt = yard ~= nil and yard.figure ~= nil and tonumber(yard.figure.asOf) or nil
    local now = tonumber((ask("ServerNow")))
    if readAt == nil or now == nil or now - readAt > BBB.AH_BUY_HELD_FRESH_SECONDS then return nil end
    return ask("AHBuyDearLimit", yard.figure.copper, own.capIsTyped(task)), yard
end

-- ── A reading's cost ────────────────────────────────────────────────────────

-- What a reading that offers nothing to buy says of its line.
function own.emptyWord(task, result)
    if type(result.rows) == "table" and result.rows[1] ~= nil then return "blocked" end
    if result.soldOut ~= true then return "partial_sample" end
    if own.anyPrice(task) or ((tonumber(result.matched) or 0) == 0
        and (tonumber(result.bidOnlyCount) or 0) == 0) then
        return "none_listed"
    end
    return "over_max"
end

-- Whether a reading holds every unit its line may buy: the whole listing, or under a max price the
-- rows up to one past it, as they are read cheapest first.
local function holdsAll(result, capped)
    return result.whole == true or (capped and result.sortConfirmed == true
        and type(result.overCap) == "table" and result.overCap[1] ~= nil)
end

-- The cost of the reading just made for `task`, kept beside it: what the line's remaining
-- units cost up its listings (BBB:AHBuyCost), or the word that stands for none.
function own.noteCost(task, reading, fields)
    fields = fields or own.searchFields(task)
    if fields == nil then return end
    local rows = own.buyRows(reading.result)
    if rows[1] == nil then
        reading.cost = { word = own.emptyWord(task, reading.result) }
        return
    end
    local wanted = tonumber(fields.qty)
    local cost = ask("AHBuyCost", { itemId = rows[1].itemId, commodity = rows[1].commodity == true,
        rows = rows, wanted = wanted, capCopper = fields.capCopper })
    if type(cost) ~= "table" then
        reading.cost = { word = "partial_sample" }
        return
    end
    cost.wanted, cost.capped = wanted, fields.capCopper ~= nil
    cost.all = holdsAll(reading.result, cost.capped)
    reading.cost = cost
end

-- What the line's last search left where it kept no reading (every listing the player's own, a
-- search the house refused): the word that stands for it, or nil.
local LEFT_WORDS = { own_only = "own_only", partial_sample = "partial_sample", blocked = "blocked",
    none_at_cap = "over_max" }

function own.leftWord(task)
    local entry = own.runEntry(task.taskUid)
    if type(entry) ~= "table" or entry.revision ~= task.revision then return nil end
    if entry.status == "none_at_cap" and (entry.noneListed or own.anyPrice(task)) then
        return "none_listed"
    end
    return LEFT_WORDS[entry.status]
end

-- ── A row's cell ────────────────────────────────────────────────────────────

-- What the line's units left to buy come to at the price held for one, or nil with none held.
-- Under a max price no unit costs more than it.
function own.estimateOf(task, yard)
    if yard.figure == nil then return nil end
    local unit = yard.figure.copper
    if task.capCopper ~= nil and task.capCopper < unit then unit = task.capCopper end
    return unit * math.max(0, tonumber(task.remaining) or 0)
end

-- What the row's cell says, as its word's id: a word of own.COST_WORDS; "merchant", goods he
-- sells for less; "read", the cost of the reading that stands; "short", the cost of the fewer
-- units listed; "held", an estimate, from the price held or a reading past its window; or
-- "none", with nothing behind a figure; or "covered", a task the bags already hold enough for.
-- With it the copper the line adds to the sum, whether a unit of it is dear, the reading, and
-- `about`, what makes that copper no more than an estimate: "price", the price held (copper nil
-- where none is), or "reading". A line whose search nothing answered, or answered in part and
-- short of what it wants, says so and is one. `peek` answers "wait" where the held price would
-- have to be read.
function own.costOf(task, peek)
    local uid = task.taskUid
    if own.boughtOut(task) then return "bought" end
    if own.pendingUids[uid] or (uid == own.selectedUid()
        and BBB:ShoppingRenderState() == "unconfirmed") then
        return "unconfirmed"
    end
    if ask("ActionFamilyReleaseOff", "buy") == true then return "paused" end
    if BBB:ShoppingIsSkipped(uid) then return "skipped" end
    local yard = own.yardOf(task, peek)
    if yard == nil then return "wait" end
    if own.merchantOf(task) ~= nil then return "merchant" end
    if own.passed[uid] then return "skipped" end
    if own.stockBound(task) == 0 then return "covered" end
    if not isLocal(task) and uid == own.selectedUid()
        and own.planBlock(task, (BBB:ShoppingAction(uid))) ~= nil then
        return "blocked"
    end
    local reading, stands = own.readingOf(task)
    local cost = reading ~= nil and reading.cost or nil
    if cost ~= nil and cost.word == "partial_sample" then
        return cost.word, own.estimateOf(task, yard), nil, reading, "price"
    elseif cost ~= nil and cost.word ~= nil then
        return cost.word, nil, nil, reading
    end
    if cost ~= nil then
        local limit = own.dearLimit(task)
        local dear = limit ~= nil and cost.marginalUnitCopper > limit
        if cost.quantity < cost.wanted then
            if not cost.all then return "partial_sample", cost.totalCopper, dear, reading, "reading" end
            return "short", cost.totalCopper, dear, reading
        end
        return stands and "read" or "held", cost.totalCopper, dear, reading, not stands and "reading" or nil
    end
    local word = own.leftWord(task)
    if word == "blocked" or word == "partial_sample" then
        return word, own.estimateOf(task, yard), nil, nil, "price"
    end
    if word ~= nil then return word end
    if yard.figure == nil then return "none" end
    return "held", own.estimateOf(task, yard), nil, nil, "price"
end

-- A figure as the column and the sum write it: every coin, an empty lower one left out. Where that
-- has no room, `gone` 1 rounds its copper away and 2 its silver too; nil with no larger coin left.
function own.costText(copper, gone)
    local grain = gone == 2 and 10000 or gone == 1 and 100 or nil
    if grain ~= nil then
        if copper < grain then return nil end
        copper = math.floor(copper / grain + 0.5) * grain
    end
    return UI.FigureText(copper) or ""
end

-- The cell row `index` draws, into its memo: the token, the words and their ink, the mark's
-- glyph and tone; `figure`, the amount in those words, and `narrow`, narrowForms' answer.
local function fillCell(cell, task, peek)
    local token, copper, dear, reading, about = own.costOf(task, peek)
    cell.token, cell.copper, cell.dear, cell.about = token, copper, dear == true, about
    cell.key, cell.fallback, cell.status, cell.tone, cell.ink = nil, nil, nil, nil, "text.hi"
    cell.figure, cell.narrow = nil, nil
    local text = ""
    local word = own.COST_WORDS[token]
    if word ~= nil then
        cell.tone, cell.key, cell.fallback, cell.status = word[1], word[2], word[3], word[4]
    elseif token == "read" or token == "held" then
        cell.figure, text = copper, own.costText(copper)
        if token == "held" then text, cell.ink = TEXT.costAbout(text), "text.low" end
        if cell.dear then cell.tone = "warn" end
    elseif token == "short" then
        text = TEXT.onlyListed(reading.cost.quantity, reading.cost.capped)
        cell.tone = cell.dear and "warn" or "info"
    elseif token == "merchant" then
        cell.figure = own.merchantOf(task).copper * (tonumber(task.remaining) or 0)
        text = TEXT.costMerchant(own.costText(cell.figure))
    elseif token == "none" or token == "covered" then
        text, cell.ink = UI.MONEY_MISSING, "text.low"
    end
    if cell.key ~= nil then text = label(cell.key, cell.fallback) end
    cell.text = text
    return cell
end

-- What `drawn` says where its words have no room, the first that fits: a merchant's figure without
-- his name, which the row's hover has, then a figure with the copper rounded away, then the silver
-- too. Empty for a cell of words alone.
local function narrowForms(drawn)
    local forms = drawn.narrow
    if forms ~= nil then return forms end
    forms = {}
    drawn.narrow = forms
    if drawn.figure == nil then return forms end
    if drawn.token == "merchant" then forms[1] = own.costText(drawn.figure) end
    for gone = 1, 2 do
        local text = own.costText(drawn.figure, gone)
        if text ~= nil then forms[#forms + 1] = drawn.token == "held" and TEXT.costAbout(text) or text end
    end
    return forms
end

-- After the list's refill: every row's cell, and the sum of the one list on show, where it is the
-- player's own: a synced row reads no price held, so its list's cost is not known. Every list
-- at once can hold ten times as many lines, so there a price is read only for a row on screen.
function own.refillCosts(target)
    local rows = target.rows
    local listKey = rows[1] ~= nil and rows[1].listKey or nil
    for index = 2, #rows do
        if rows[index].listKey ~= listKey then listKey = nil break end
    end
    own.heldShown = false
    for index, task in ipairs(rows) do
        local memo = target.memo[index]
        local cell = fillCell(memo.cell or {}, task, listKey == nil)
        memo.cell = cell
        if (cell.about ~= nil and cell.copper ~= nil) or cell.token == "wait" then own.heldShown = true end
    end
    -- Whether the rows are a list that has a sum, for the strip once a run ended (paintRunStrip).
    own.summed = listKey ~= nil and listKey ~= "synced"
    own.sum = own.summed and own.sumOf(target) or nil
end

-- A row's word is its cell's, so the list's own status cache holds none.
function own.costToken() return "waiting" end

function provider:bindCost(cell, index, task)
    local memo = self.memo[index]
    local drawn = memo ~= nil and memo.cell or nil
    if drawn == nil or type(cell.SetGlyph) ~= "function" then return end
    if drawn.token == "wait" then fillCell(drawn, task, false) end
    local mark = drawn.tone ~= nil and (drawn.status ~= nil and UI.StatusGlyphName(drawn.status)
        or UI.StateGlyphName(drawn.tone)) or nil
    if cell._costMark ~= mark or cell._costTone ~= drawn.tone or mark ~= nil then
        cell._costMark, cell._costTone = mark, drawn.tone
        cell:SetGlyph(mark, drawn.tone)
    end
    cell._costText = drawn.text
    if cell._costWords == nil then
        cell._costWords = function() return cell._costText or "" end
    end
    cell:SetResolver(cell._costWords)
    if drawn.figure ~= nil and UI.TextWidth(cell.text, 0) > cell._room then
        for _, form in ipairs(narrowForms(drawn)) do
            cell._costText = form
            cell:SetResolver(cell._costWords)
            if UI.TextWidth(cell.text, 0) <= cell._room then break end
        end
    end
    cell:SetInk(drawn.ink)
end

-- ── The column ──────────────────────────────────────────────────────────────

-- The widest the column grows, and the part of a cell its mark takes. The room its words have
-- where nothing in it needs more, as in the status column; and the widest its rows have said while
-- this list is up, so a row that says less moves nothing.
local COST_WIDTH, MARK_ROOM = 160, 14
local STEADY_ROOM = UI.SHOPPING_LIST_STATUS_MAX_WIDTH - MARK_ROOM
own.widestSaid = {}

-- The widest its rows hold now, each as the column at its widest has room for it.
local function costFloor(measure)
    local widest, best = nil, -1
    local function across(text) return type(measure) == "function" and measure(text) or #text end
    for index = 1, #provider.rows do
        local memo = provider.memo[index]
        local cell = memo ~= nil and memo.cell or nil
        local text = cell ~= nil and cell.text or ""
        local width = across(text)
        if cell ~= nil and cell.figure ~= nil and width > COST_WIDTH - MARK_ROOM then
            for _, form in ipairs(narrowForms(cell)) do
                text, width = form, across(form)
                if width <= COST_WIDTH - MARK_ROOM then break end
            end
        end
        if width > best then widest, best = text, width end
    end
    return widest
end

-- The widest a cell may have to hold: a word, a count of units listed, a figure in tens of gold with
-- its copper or in hundreds without, inside the steady room, and past it what a row of this list has
-- said.
local function widestCost(measure)
    local widest, best = "", -1
    local function see(text, room)
        local width = type(measure) == "function" and measure(text) or #text
        if width > best and width <= room then widest, best = text, width end
    end
    for _, word in pairs(own.COST_WORDS) do see(label(word[2], word[3]), STEADY_ROOM) end
    see(TEXT.onlyListed(88, false), STEADY_ROOM)
    see(TEXT.costAbout(own.costText(888888)), STEADY_ROOM)
    see(TEXT.costAbout(own.costText(8888800)), STEADY_ROOM)
    local said = own.widestSaid
    see(said.filter == own.filter and said.text or "", math.huge)
    see(costFloor(measure) or "", math.huge)
    own.widestSaid = { filter = own.filter, text = widest }
    return widest
end

local COST_COLUMN = { cell = "glyph", titleKey = "SHOP_COL_COST", titleFallback = "Cost",
    glyphGap = 0, sample = widestCost, floorSample = costFloor, maxWidth = COST_WIDTH }
for _, column in ipairs(provider.columns) do
    if column.key == "status" then
        column.titleId = nil
        for name, value in pairs(COST_COLUMN) do column[name] = value end
    end
end

-- ── A row's hover ───────────────────────────────────────────────────────────

-- Whether the item's own tooltip, which leads the row's hover, already draws that figure with
-- its source and age.
local function tooltipSays(basis)
    return ask("Preference", "tooltip") == true
        and ask("Preference", basis == "market" and "tooltip.market" or "tooltip.buyout") == true
        and (ask("Preference", "tooltip.key") or "always") == "always"
end

-- What the units listed cost where the row counts them, how dear the dearest is where the row
-- wears the warning mark, how long ago it was read, and the price an estimate rests on where the
-- tooltip does not say it.
local function houseLines(write, task, token, copper, dear, reading)
    if token == "short" then
        write:Pair(TEXT.onlyListed(reading.cost.quantity, reading.cost.capped), own.costText(copper))
    end
    if dear then write:Text(own.dearText(reading.cost.marginalUnitCopper, own.yardOf(task).figure)) end
    local at, now = reading ~= nil and tonumber(reading.at) or nil, own.frameClock()
    if at ~= nil and now ~= nil then
        local age = BBB.AgeAgoText(math.max(0, now - at))
        if type(age) == "string" then
            write:Text(UI.OpenOnCapital(BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age)))
        end
        return
    end
    local yard = token == "held" and own.yardOf(task) or nil
    if yard == nil or yard.figure == nil or tooltipSays(yard.figure.basis) then return end
    local market = yard.figure.basis == "market"
    write:Pair(market and label("SHOP_MARKET_VALUE", "Market value")
        or label("SHOP_LOWEST_BUYOUT", "Min buyout"), own.costText(yard.figure.copper))
    write:Age(own.heldAgeText(yard.figure, true))
end

-- What a merchant asks for one, how long ago, and that another character was asked it.
local function merchantLines(write, task)
    local sells = own.yardOf(task).merchant
    if sells == nil then return end
    write:Text(UI.OpenOnCapital(TEXT.fillMerchant(sells.copper)))
    local now = tonumber((ask("ServerNow")))
    local age = sells.at ~= nil and now ~= nil and BBB.AgeAgoText(math.max(0, now - sells.at)) or nil
    if type(age) ~= "string" then return end
    if sells.other then
        age = label("TRAINER_FEE_BY_OTHER", "seen by another character") .. BBB.JoinSeparator() .. age
    end
    write:Age(age)
end

-- Under the item's tooltip: where the row's figure comes from, and what a merchant asks.
function provider:hoverLines(_, index, write)
    local task = self.rows[index]
    if task == nil then return end
    local token, copper, dear, reading = own.costOf(task)
    houseLines(write, task, token, copper, dear, reading)
    if token ~= "bought" then merchantLines(write, task) end
end

-- ── The sum ─────────────────────────────────────────────────────────────────

-- What the list's lines still to buy cost together: `copper`, `about` where any of it is an
-- estimate, `unpriced` the lines with nothing behind a figure, `at` the oldest price an
-- estimate rests on. nil for a list with no figure. A line the house was read to hold nothing
-- for adds nothing; one short of units adds what is listed.
function own.sumOf(target)
    local sum = { copper = 0, about = false, unpriced = 0, priced = 0 }
    for index, task in ipairs(target.rows) do
        local cell = target.memo[index].cell
        if cell.copper ~= nil then
            sum.copper, sum.priced = sum.copper + cell.copper, sum.priced + 1
            sum.about = sum.about or cell.about ~= nil
            local at = cell.about == "price" and own.yardOf(task).at or nil
            if at ~= nil and (sum.at == nil or at < sum.at) then sum.at = at end
        elseif cell.token == "none" or cell.about ~= nil then
            sum.unpriced = sum.unpriced + 1
        end
    end
    if sum.priced == 0 or sum.copper <= 0 then return nil end
    return sum
end

-- How long ago the oldest price under the sum was read: "24 m ago".
function own.sumAge(sum)
    local now = tonumber((ask("ServerNow")))
    if sum.at == nil or now == nil then return nil end
    local age = BBB.AgeAgoText(math.max(0, now - sum.at))
    return type(age) == "string" and age or nil
end

-- `named` where it stands away from Run the list: right over the picked item's name an amount
-- with no word would read as that item's price. `gone` as own.costText takes it.
function own.sumText(sum, named, gone)
    local said = own.costText(sum.copper, gone)
    if sum.about then
        said = TEXT.sumAbout(said)
    elseif named then
        said = TEXT.total() .. " " .. said
    end
    -- With lines nothing prices the words keep to one line, and the age stands on the hover.
    if sum.unpriced > 0 then return TEXT.sumUnpriced(said, sum.unpriced) end
    local age = sum.about and own.sumAge(sum) or nil
    return age ~= nil and said .. BBB.JoinSeparator() .. age or said
end

-- The sum in the strip's sentence over Run the list, or with that press in the header (`named`),
-- in the refusal's red where the player does not carry it. Answers whether there was one to draw.
function own.paintSum(strip, named)
    local sum = own.sum
    if sum == nil then return false end
    strip._sum, strip._sumNamed, strip._sumGone = sum, named == true, 0
    strip.progress:SetResolver(function() return own.sumText(sum, strip._sumNamed, strip._sumGone) end)
    local purse = own.purse()
    own.inkSum(strip, purse ~= nil and sum.copper > purse)
    if strip.sumHover == nil then
        local hover = UI.Frame(strip, {})
        if hover == nil then return true end
        strip.sumHover = hover
        call(hover, "SetAllPoints", strip.progress)
        UI.AttachTooltip(hover, {
            captionFn = function()
                local shown = own.sum
                return shown ~= nil and own.sumText(shown, strip._sumNamed) or nil
            end,
            bodyFn = function()
                local shown = own.sum
                return shown ~= nil and shown.unpriced > 0 and own.sumAge(shown) or nil
            end,
        })
    end
    call(strip.sumHover, sum.unpriced > 0 and sum.at ~= nil and "Show" or "Hide")
    if sum.about and sum.at ~= nil then own.ageSumSoon() end
    return true
end

-- The sum in the strip laid out `width` across: every coin where the words keep to one line so, else
-- its smallest rounded away, then the next. Words that fold even then keep them all.
function own.fitSum(strip, width)
    local sum = strip._sum
    if sum == nil then return end
    local function fits(gone)
        if strip._sumGone ~= gone then
            strip._sumGone = gone
            strip.progress:Refresh()
        end
        return UI.TextWidth(strip.progress.text, 0) <= width
    end
    for gone = 0, 2 do
        if gone > 0 and own.costText(sum.copper, gone) == nil then break end
        if fits(gone) then return end
    end
    fits(0)
end

-- The strip saying something else: its own ink back, and no hover over it.
function own.hideSum(strip)
    strip._sum = nil
    if strip.sumHover ~= nil then call(strip.sumHover, "Hide") end
    own.inkSum(strip, false)
end

function own.inkSum(strip, over)
    local words = type(strip.progress) == "table" and strip.progress.text or nil
    if words == nil or type(UI.Theme) ~= "table" then return end
    if over then
        local hue = UI.Theme.state("danger")
        call(words, "SetTextColor", hue.r, hue.g, hue.b, 1)
    else
        call(words, "SetTextColor", UI.Theme.color("text.mid"))
    end
end

-- The age under the sum counts minutes: one repaint a minute while a mount is on screen.
function own.ageSumSoon()
    if own.sumTicking or type(BBB.ClientAfter) ~= "function" then return end
    own.sumTicking = true
    BBB.ClientAfter(60, function()
        own.sumTicking = nil
        if own.shopInSight() then own.scheduleRefresh() end
    end)
end

-- What a merchant asks is read again as his window closes, with every other price held.
local visits = type(_G.CreateFrame) == "function" and _G.CreateFrame("Frame") or nil
if visits ~= nil and pcall(visits.RegisterEvent, visits, "MERCHANT_CLOSED") then
    visits:SetScript("OnEvent", function() own.pricesMoved() end)
end
