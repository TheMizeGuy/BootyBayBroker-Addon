-- What a shopping list costs (Retail and WoW Forever): the Cost column, in the Status column's
-- place, and the list's sum over Run the list. An estimate is drawn grey behind "~".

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

-- The words a cell says in a figure's place, each with its tone's mark: the status column's, less
-- those a figure replaces.
own.COST_WORDS = {
    bought = COLS.badge.bought, unconfirmed = COLS.badge.unconfirmed,
    skipped = COLS.badge.skipped, paused = COLS.badge.paused, blocked = COLS.badge.blocked,
    own_only = COLS.badge.own_only, partial_sample = COLS.badge.partial_sample,
    none_listed = COLS.badge.none_listed,
    over_max = { "muted", "SHOP_STEP_OVER", "Over max" },
}

-- ── The price held for a line ──
--
-- Read at the first use after the line is written or the prices change, then kept in `own.yards`.
-- It is not read again at every paint: a list holds up to 150 lines.

own.yards = {}

-- `{ figure, at, merchant }`: the price held, when it was read, and what a merchant asks for one,
-- each nil where nothing says. A synced row reads none. `peek` answers nil for a line not read yet.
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
    end
    if isLocal(task) and (not task.deal or task.feed ~= nil) then yard.merchant = own.askMerchant(task) end
    return yard
end

-- `{ copper, at, other }`: `at` is nil for a list price, and `other` is true where another of the
-- player's characters read it. Nil for one version of a piece of gear.
function own.askMerchant(task)
    if task.retailKey or (tonumber(task.suffix) or 0) ~= 0 then return nil end
    local copper, at, _, other = ask("MerchantPriceFor", task.itemId)
    copper = tonumber(copper)
    if copper == nil or copper <= 0 then return nil end
    return { copper = copper, at = tonumber(at), other = other == true }
end

-- The same where `units` of them cost `total` at the house, more than he asks; else nil. `hand`: the
-- price of the merchant the player stands at, in the place of the one held.
function own.merchantUnder(task, units, total, hand)
    local sells = hand or own.yardOf(task).merchant
    if sells == nil or sells.copper * units >= total then return nil end
    return sells
end

-- What he asks where only the dearer units of `fill`, a press's on line `task`, cost more than that: the
-- press stops there and leaves him the rest. Nil for any other fill.
function own.merchantStop(task, fill)
    local sells = type(fill) == "table" and own.yardOf(task).merchant or nil
    if sells == nil or fill.marginalUnitCopper <= sells.copper or fill.cheapestUnitCopper > sells.copper then
        return nil
    end
    return sells.copper
end

-- What he asks where line `task` is his to sell: for less than its reading's listings, else than
-- the price held, else with nothing listed or priced, and within the line's max price. nil for
-- any other line, and for one read here that the player asked for: a click on it, its name
-- picked in the finder, Search this item. With `hand` (own.merchantUnder's) the player stands at
-- him, whatever they asked for at the house.
function own.merchantOf(task, hand)
    local yard, uid = own.yardOf(task), task.taskUid
    local sells = hand or yard.merchant
    if sells == nil or (task.capCopper ~= nil and sells.copper > task.capCopper) then return nil end
    local reading = own.readingOf(task)
    local cost = reading ~= nil and reading.cost or nil
    if cost ~= nil and cost.word == nil then
        if hand == nil and (own.playerPicked == uid or own.asked == uid) then return nil end
        return own.merchantUnder(task, cost.quantity, cost.totalCopper, hand)
    elseif cost == nil and task.feed ~= nil then
        -- A feed's row not read yet costs what its tab says.
        return own.merchantUnder(task, task.offer.qty, task.feed:cost(task.offer), hand)
    elseif cost == nil and yard.figure ~= nil then
        return own.merchantUnder(task, 1, yard.figure.copper, hand)
    end
    return sells
end

--- What the open lines of the player's own lists leave to the merchant at hand (own.merchantOf at the
--- price he asks): `asks` is `{ [itemId] = copper for one }`, the answer `{ [itemId] = { units, keys,
--- lists, pressed, over } }`: the units those lines still want past what the player took off them as held
--- (own.leftOf), their keys and the names of their lists, in list order; `pressed`, what a press of ours
--- wrote of it (BBB:BoughtOnLine), `{ list, units, spare }` a line; `over`, true where he asks more than a
--- max price the player typed. A line for one version of an
--- item, one the player skipped and one with a purchase not yet confirmed ask nothing of him, nor does a list
--- a press on another character wrote, for that one's need.
function BBB:ShoppingAtMerchant(asks)
    local out, waiting = {}, {}
    for _, held in ipairs(ask("AHBuyPending", { market = true }) or {}) do
        if type(held.taskUid) == "string" then waiting[held.taskUid] = true end
    end
    for _, list in ipairs(own.lists()) do
        for _, line in ipairs(not list.others and list.lines or {}) do
            local copper = not line.retailKey and (tonumber(line.suffix) or 0) == 0 and tonumber(asks[line.itemId]) or nil
            local task = copper ~= nil and copper > 0 and shopping.taskByUid(line.key) or nil
            local wants = task ~= nil and own.leftOf(task) or 0
            if wants > 0 and not waiting[line.key] and not self:ShoppingIsSkipped(line.key) then
                local asked = out[line.itemId] or { units = 0, keys = {}, lists = {}, pressed = {} }
                if own.merchantOf(task, { copper = copper }) ~= nil then
                    out[line.itemId] = asked
                    asked.units = asked.units + wants
                    asked.keys[#asked.keys + 1] = line.key
                    if asked.lists[#asked.lists] ~= list.name then asked.lists[#asked.lists + 1] = list.name end
                    local ours, spare = ask("BoughtOnLine", line)
                    if ours ~= nil and ours > 0 then
                        asked.pressed[#asked.pressed + 1] = { list = list.name, units = ours, spare = spare }
                    end
                elseif self:ShoppingCapIsTyped(task) and copper > task.capCopper then
                    out[line.itemId], asked.over = asked, true
                end
            end
        end
    end
    return out
end

function own.dropYards() own.yards, own.stopsRead = {}, nil end

-- What one of line `task`'s item costs this character to make, where making `units` of them is the better
-- way than `total` for them (BBB:CraftMadeEach), and, where the crafting menu's press wrote the line, what
-- the crafts it is for stop paying at (BBB:CraftStopsPaying): each read once, as the price held for the
-- line is, and nil where nothing says.
function own.craftFigures(task, units, total)
    if not isLocal(task) or task.deal or task.retailKey or (tonumber(task.suffix) or 0) ~= 0 then return nil, nil end
    local yard = own.yardOf(task)
    if yard.stops == nil then
        yard.stops = false
        if own.pressWrote(task) and task.listName == ask("CraftShopListName") then
            own.stopsRead = own.stopsRead or ask("CraftStopsPaying") or {}
            yard.stops = tonumber(own.stopsRead[task.itemId]) or false
        end
    end
    if yard.madeUnits ~= units or yard.madeTotal ~= total then
        yard.madeUnits, yard.madeTotal = units, total
        yard.made = tonumber((ask("CraftMadeEach", task.itemId, units, total)))
    end
    return yard.made, yard.stops or nil
end

-- The most a unit may cost before it is dear. Nil where nothing says: no supported figure, or one
-- undated or older than `AH_BUY_HELD_FRESH_SECONDS`.
function own.dearLimit(task, peek)
    local yard = own.yardOf(task, peek)
    -- A deal is dear past the most that still pays its profit, whatever anybody else asks, and past what
    -- one brings on the house's answer.
    if task.deal and task.feed ~= nil then return math.min(task.capCopper, task.offer.most or task.capCopper), yard end
    local readAt = yard ~= nil and yard.figure ~= nil and tonumber(yard.figure.asOf) or nil
    local now = tonumber((ask("ServerNow")))
    if readAt == nil or now == nil or now - readAt > BBB.AH_BUY_HELD_FRESH_SECONDS then return nil end
    return ask("AHBuyDearLimit", yard.figure.copper, BBB:ShoppingCapIsTyped(task)), yard
end

-- ── A reading's cost ────────────────────────────────────────────────────────

function own.emptyWord(task, result)
    if type(result.rows) == "table" and result.rows[1] ~= nil then return "blocked" end
    if result.soldOut ~= true then return "partial_sample" end
    if own.anyPrice(task) or ((tonumber(result.matched) or 0) == 0
        and (tonumber(result.bidOnlyCount) or 0) == 0) then
        return "none_listed"
    end
    return "over_max"
end

-- Rows are read cheapest first, so one row past the max price proves that every row under it is
-- held.
local function holdsAll(result, capped)
    return result.whole == true or (capped and result.sortConfirmed == true
        and type(result.overCap) == "table" and result.overCap[1] ~= nil)
end

-- Kept on the reading, so it is worked out once: the cost, or the word that stands for none.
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

-- The word for a last search that kept no reading, as when every listing is the player's own.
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

-- Under a max price no unit costs more than it.
function own.estimateOf(task, yard)
    if yard.figure == nil then return nil end
    local unit = yard.figure.copper
    if task.capCopper ~= nil and task.capCopper < unit then unit = task.capCopper end
    return unit * math.max(0, own.leftOf(task))
end

-- Answers the cell's word, the copper it adds to the sum, whether a unit is dear, the reading, and
-- `about`: why the copper is only an estimate, "price" (the price held) or "reading". Words besides
-- `own.COST_WORDS`: "merchant"; "read", the cost of a standing reading; "held", an estimate;
-- "short", fewer units listed than wanted; "covered", the bags hold enough; "none", no figure.
-- `peek` answers "wait" where the held price is not read yet.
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

-- `gone` 1 rounds the copper away and 2 the silver too, for a cell with no room; nil with no larger
-- coin left.
function own.costText(copper, gone)
    local grain = gone == 2 and 10000 or gone == 1 and 100 or nil
    if grain ~= nil then
        if copper < grain then return nil end
        copper = math.floor(copper / grain + 0.5) * grain
    end
    return UI.FigureText(copper) or ""
end

-- `cell.figure` is the amount in the words, and `cell.narrow` keeps `narrowForms`' answer.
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
        cell.figure = own.merchantOf(task).copper * own.leftOf(task)
        text = TEXT.costMerchant(own.costText(cell.figure))
    elseif token == "none" or token == "covered" then
        text, cell.ink = UI.MONEY_MISSING, "text.low"
    end
    if cell.key ~= nil then text = label(cell.key, cell.fallback) end
    cell.text = text
    return cell
end

-- The shorter forms of a cost cell, the widest first: a merchant's figure without his name (the
-- row's hover has it), then the figure with its copper rounded away, then its silver too. Empty for
-- a cell of words alone.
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

-- Only one list of the player's own has a sum: a synced row reads no price held. Every list at once
-- can hold ten times as many lines, so there a price is read only for a row on screen.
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
    own.summed = listKey ~= nil and listKey ~= "synced"
    own.sum = own.summed and own.sumOf(target) or nil
end

-- The word is the cell's, so the list's own status cache holds none.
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

-- The widest the column grows, its mark's room, and the room its words have where nothing needs
-- more. `own.widestSaid` is the widest text while this list is up, so a row that says less moves
-- nothing.
local COST_WIDTH, MARK_ROOM = 160, 14
local STEADY_ROOM = UI.SHOPPING_LIST_STATUS_MAX_WIDTH - MARK_ROOM
own.widestSaid = {}

-- The widest text the rows hold now, each as the column at its widest would draw it.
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

-- Samples that fit the steady room, then the widest thing a row of this list has said.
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

-- Whether the item's own tooltip, which leads the row's hover, already draws that figure.
local function tooltipSays(basis)
    return ask("Preference", "tooltip") == true
        and ask("Preference", basis == "market" and "tooltip.market" or "tooltip.buyout") == true
        and (ask("Preference", "tooltip.key") or "always") == "always"
end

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

-- Says the hovered row again: the client has named a merchant of the shared list.
function own.hoverAgain()
    for _, view in ipairs(shopping.views) do call(view.list, "Rehover") end
end

-- What a merchant asks for one, who and where he is and how long ago one of the player's characters
-- met him; with nobody met on record, how long ago it was read, and that another character was asked it,
-- then, as a sentence of its own because the price is not his, who sells it by the shared list. Where no
-- merchant's price is known, who sells it all the same.
local function merchantLines(write, task)
    local sells = own.yardOf(task).merchant
    if sells == nil then
        if isLocal(task) and not task.deal and not task.retailKey and (tonumber(task.suffix) or 0) == 0 then
            write:Text((ask("SellerLine", task.itemId, own.hoverAgain)))
        end
        return
    end
    write:Text(UI.OpenOnCapital(TEXT.fillMerchant(sells.copper)))
    local who, met = ask("SellerSaid", task.itemId, sells.copper)
    local now, at = tonumber((ask("ServerNow"))), who ~= nil and met or sells.at
    local age = at ~= nil and now ~= nil and BBB.AgeAgoText(math.max(0, now - at)) or nil
    if type(age) == "string" then
        if who ~= nil then
            age = who .. BBB.JoinSeparator() .. age
        elseif sells.other then
            age = label("TRAINER_FEE_BY_OTHER", "seen by another character") .. BBB.JoinSeparator() .. age
        end
        write:Age(age)
    end
    if who == nil then write:Text((ask("SellerListed", task.itemId, own.hoverAgain))) end
end

function provider:hoverLines(_, index, write)
    local task = self.rows[index]
    if task == nil then return end
    if task.retailKey then write:Text((own.versionName(task.itemId, nil, task.retailKey))) end
    local token, copper, dear, reading = own.costOf(task)
    houseLines(write, task, token, copper, dear, reading)
    if token ~= "bought" then merchantLines(write, task) end
end

-- ── The sum ─────────────────────────────────────────────────────────────────

-- `about`: part of it is an estimate; `unpriced`: the lines with no figure; `at`: the oldest price
-- an estimate rests on. Nil for a list with no figure.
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

function own.sumAge(sum)
    local now = tonumber((ask("ServerNow")))
    if sum.at == nil or now == nil then return nil end
    local age = BBB.AgeAgoText(math.max(0, now - sum.at))
    return type(age) == "string" and age or nil
end

-- `named` where it stands away from Run the list: over the picked item's name a bare amount would
-- read as that item's price. `gone` as `own.costText` takes it.
function own.sumText(sum, named, gone)
    local said = own.costText(sum.copper, gone)
    if sum.about then
        said = TEXT.sumAbout(said)
    elseif named then
        said = TEXT.total() .. " " .. said
    end
    -- With unpriced lines the words keep to one line, and the age stands on the hover.
    if sum.unpriced > 0 then return TEXT.sumUnpriced(said, sum.unpriced) end
    local age = sum.about and own.sumAge(sum) or nil
    return age ~= nil and said .. BBB.JoinSeparator() .. age or said
end

-- Red where the player carries less than the sum. Answers whether there was one to draw.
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

-- Rounds away the smallest coins until the words keep to one line; words that fold even then keep
-- every coin.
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

-- The age under the sum counts minutes: one repaint a minute while the list is on screen.
function own.ageSumSoon()
    if own.sumTicking or type(BBB.ClientAfter) ~= "function" then return end
    own.sumTicking = true
    BBB.ClientAfter(60, function()
        own.sumTicking = nil
        if own.shopInSight() then own.scheduleRefresh() end
    end)
end

-- A merchant's prices are read again as his window closes.
local visits = type(_G.CreateFrame) == "function" and _G.CreateFrame("Frame") or nil
if visits ~= nil and pcall(visits.RegisterEvent, visits, "MERCHANT_CLOSED") then
    visits:SetScript("OnEvent", function() own.pricesMoved() end)
end
