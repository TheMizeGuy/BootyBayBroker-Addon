-- UI/ViewProfit.lua — the Ledger's Profit view on Retail and WoW Forever: this character's
-- realised profit for one week or one month, as Ledger.lua's BBB:LedgerProfit answers it from
-- the character's own records (each sale matched to what its units cost; no market price is
-- read anywhere here). UI/ViewLedger.lua owns the section and its header and shows this pane in
-- its place while its Profit chip stands chosen. The Share press puts one line in the chat box
-- for the player to send, as the game puts a link there; it sends nothing itself.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION: UI files load before the locale table exists.
local label = BBB.LocaleLabel

-- Everything this file keeps, in one table.
local P = {
    PERIODS = { "week", "lastweek", "month", "lastmonth" },
    period = "week",
    TILES = { "profit", "spent", "cut", "gains" },
    TILE_PAD = 8,
    TILE_MIN = 120,
    HEAD_HEIGHT = 22,
    LIST_MIN = 22 + 3 * 20,
    NAME_BYTES = 96,
    text = {},
}
local T = P.text

-- ── Words ───────────────────────────────────────────────────────────────────

function T.chip() return label("UI_PROFIT_CHIP", "Profit") end
function T.week() return label("UI_PROFIT_WEEK", "This week") end
function T.lastweek() return label("UI_PROFIT_LAST_WEEK", "Last week") end
function T.month() return label("UI_PROFIT_MONTH", "This month") end
function T.lastmonth() return label("UI_PROFIT_LAST_MONTH", "Last month") end
function T.share() return label("UI_PROFIT_SHARE", "Share") end
function T.shareTip() return label("UI_PROFIT_SHARE_TIP", "Puts this line in your chat box to send.") end
function T.shareNoChat() return label("UI_PROFIT_SHARE_NO_CHAT", "Open your chat box, then press again.") end
function T.shareNothing() return label("UI_PROFIT_SHARE_NOTHING", "No sale matched to a cost in this period.") end
function T.tileProfit() return label("UI_PROFIT_TILE_PROFIT", "Profit") end
function T.tileSpent() return label("UI_PROFIT_TILE_SPENT", "Spent") end
function T.tileCut() return label("UI_PROFIT_TILE_CUT", "House's cut") end
function T.tileGains() return label("UI_PROFIT_TILE_GAINS", "Gains") end
function T.returnText(percent) return BBB.FormatLabel("UI_PROFIT_RETURN", "%s return", percent) end
function T.noCost() return label("UI_PROFIT_NO_COST", "No cost on record") end
function T.purchases(n)
    if n == 1 then return BBB.FormatLabel("UI_PROFIT_PURCHASES_ONE", "%d purchase", n) end
    return BBB.FormatLabel("UI_PROFIT_PURCHASES", "%d purchases", n)
end
function T.deposits(money) return BBB.FormatLabel("UI_PROFIT_DEPOSITS", "Deposits %s", money) end
function T.depositsBack(money)
    return BBB.FormatLabel("UI_PROFIT_DEPOSITS_BACK", "Deposits back %s", money)
end
function T.losses(n)
    if n == 1 then return BBB.FormatLabel("UI_PROFIT_LOSSES_ONE", "%d loss", n) end
    return BBB.FormatLabel("UI_PROFIT_LOSSES", "%d losses", n)
end
function T.tipProfit()
    return label("UI_PROFIT_TIP_PROFIT", "Sales after the cut, less what the units sold cost you.")
end
function T.tipGains()
    return label("UI_PROFIT_TIP_GAINS", "Items that sold for more than they cost you; losses sold for less.")
end
function T.tipUnmatched(money)
    return BBB.FormatLabel("UI_PROFIT_TIP_UNMATCHED", "Not counted: %s from units with no cost on record.",
        money)
end
function T.tipUsed(n)
    return BBB.FormatLabel("UI_PROFIT_TIP_USED", "%d units left with no sale.", n)
end
function T.emptyTitle() return label("UI_PROFIT_EMPTY_TITLE", "No sales in this period") end
function T.emptyText()
    return label("UI_PROFIT_EMPTY", "Your sales show here, matched to what the items cost you.")
end
function T.metaText(span, n)
    if n == 1 then return BBB.FormatLabel("UI_PROFIT_META_ONE", "%s · %d sale", span, n) end
    return BBB.FormatLabel("UI_PROFIT_META_MANY", "%s · %d sales", span, n)
end
function T.metaFrom(meta, day)
    return BBB.FormatLabel("UI_PROFIT_META_FROM", "%s · records from %s", meta, day)
end
function T.span(first, last) return BBB.FormatLabel("UI_PROFIT_SPAN", "%s – %s", first, last) end
function T.shareLine(span, money, percent)
    return BBB.FormatLabel("UI_PROFIT_SHARE_LINE", "BootyBayBroker · %s: %s profit, %s return",
        span, money, percent)
end
function T.shareLinePlain(span, money)
    return BBB.FormatLabel("UI_PROFIT_SHARE_LINE_PLAIN", "BootyBayBroker · %s: %s profit", span, money)
end
function T.colBrought() return label("UI_PROFIT_COL_BROUGHT", "Brought") end
function T.colCost() return label("UI_PROFIT_COL_COST", "Cost") end
function T.colReturn() return label("UI_PROFIT_COL_RETURN", "Return") end
function T.fromMore(word, n) return BBB.FormatLabel("UI_PROFIT_FROM_MORE", "%s +%d", word, n) end

-- Where a sale's units came from, by the model's origin word.
P.FROM = {
    shopping = function() return label("UI_PROFIT_FROM_SHOPPING", "Shopping") end,
    watch = function() return label("UI_PROFIT_FROM_WATCH", "Watch") end,
    watch_deals = function() return label("UI_PROFIT_FROM_WATCH_DEALS", "Watch deals") end,
    market_deals = function() return label("UI_PROFIT_FROM_MARKET_DEALS", "Market deals") end,
    house = function() return label("UI_PROFIT_FROM_HOUSE", "Auction house") end,
    frame = function() return label("UI_PROFIT_FROM_FRAME", "Game's window") end,
    vendor = function() return label("UI_PROFIT_FROM_VENDOR", "Merchant") end,
    crafted = function() return label("UI_PROFIT_FROM_CRAFTED", "Crafted") end,
    looted = function() return label("UI_PROFIT_FROM_LOOTED", "Looted") end,
    mailed = function() return label("UI_PROFIT_FROM_MAILED", "Mailed in") end,
    unpriced = function() return label("UI_PROFIT_FROM_UNPRICED", "Bought, no price") end,
    none = function() return label("UI_PROFIT_FROM_NONE", "No record") end,
}
-- The order an item's origins are named in where two hold as many units.
P.FROM_ORDER = { "shopping", "watch", "watch_deals", "market_deals", "house", "frame", "vendor",
    "crafted", "looted", "mailed", "unpriced", "none" }

P.CHIP_TEXT = { week = T.week, lastweek = T.lastweek, month = T.month, lastmonth = T.lastmonth }
P.TILE_TEXT = { profit = T.tileProfit, spent = T.tileSpent, cut = T.tileCut, gains = T.tileGains }

-- The list's columns. A narrow window drops Brought, then Cost, then From, each said on the
-- row's hover; Item, Sold and Profit never drop.
P.COLUMNS = {
    { key = "item", titleId = "ITEM", width = 118, min = 118, flex = true, cell = "item",
        priority = 1 },
    { key = "sold", titleKey = "UI_PROFIT_COL_SOLD", titleFallback = "Sold", width = 44,
        cell = "num", justify = "RIGHT", priority = 1, sample = "99999" },
    { key = "from", titleKey = "UI_PROFIT_COL_FROM", titleFallback = "From", width = 96,
        cell = "text", priority = 2, maxWidth = 150 },
    { key = "brought", titleKey = "UI_PROFIT_COL_BROUGHT", titleFallback = "Brought",
        cell = "money", priority = 4 },
    { key = "cost", titleKey = "UI_PROFIT_COL_COST", titleFallback = "Cost", cell = "money",
        priority = 3 },
    { key = "profit", titleKey = "UI_PROFIT_COL_PROFIT", titleFallback = "Profit", cell = "money",
        priority = 1 },
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return false end
    local ok, result = pcall(object[method], object, ...)
    if not ok then return false end
    return true, result
end

local function space(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or not callable(t.space) then return fallback end
    local ok, value = pcall(t.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

local function writeText(region, text)
    if type(region) ~= "table" or not callable(region.SetResolver) then return false end
    region._profitText = text
    if region._profitFn == nil then
        local owner = region
        region._profitFn = function() return owner._profitText end
    end
    return (pcall(region.SetResolver, region, region._profitFn))
end

local function clear(region) return call(region, "SetUntrusted", nil) end

local function textWidth(region)
    if not callable(UI.TextWidth) then return 0 end
    local ok, value = pcall(UI.TextWidth, region, 0)
    if not ok or type(value) ~= "number" or value ~= value or value < 0 then return 0 end
    return value
end

local function textHeight(region, minimum)
    if not callable(UI.TextHeight) then return minimum or 0 end
    local ok, value = pcall(UI.TextHeight, region, minimum)
    if not ok or type(value) ~= "number" or value ~= value then return minimum or 0 end
    return value
end

-- Money as the window draws it: coins, the magnitude; `signed` leads a loss with a minus and
-- a gain with a plus.
local function money(copper, signed)
    if type(copper) ~= "number" or not callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper < 0 and -copper or copper)
    if not ok or type(text) ~= "string" then return nil end
    if signed and copper < 0 then return "-" .. text end
    if signed and copper > 0 then return "+" .. text end
    return text
end

-- Money as chat carries it: letters, never coin art; signed the same way.
local function chatMoney(copper)
    if type(copper) ~= "number" or not callable(BBB.FormatChatMoney) then return nil end
    local ok, text = pcall(BBB.FormatChatMoney, BBB, copper < 0 and -copper or copper)
    if not ok or type(text) ~= "string" then return nil end
    if copper < 0 then return "-" .. text end
    if copper > 0 then return "+" .. text end
    return text
end

-- A whole percent, rounded half away from zero; past 999 it reads ">999%", so a line that
-- carries one keeps its length. A return is never under -100%: no sale brings less than nothing.
function P.percent(ratio)
    if type(ratio) ~= "number" or ratio ~= ratio or ratio == -math.huge then return nil end
    local whole = ratio < 0 and -math.floor(-ratio * 100 + 0.5) or math.floor(ratio * 100 + 0.5)
    if whole > 999 then return ">999%" end
    return ("%d%%"):format(whole)
end

-- The return on what the sold units cost, or nil where nothing sold had a cost.
function P.returnOf(model)
    if type(model) ~= "table" or (model.matchedCost or 0) <= 0 then return nil end
    return P.percent(model.realised / model.matchedCost)
end

-- ── Dates ───────────────────────────────────────────────────────────────────

-- A day in the player's own language, in the Dashboard's words for it ("Nov 25").
P.MONTH_DAY = {
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JAN", "Jan %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_FEB", "Feb %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAR", "Mar %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_APR", "Apr %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAY", "May %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUN", "Jun %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUL", "Jul %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_AUG", "Aug %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_SEP", "Sep %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_OCT", "Oct %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_NOV", "Nov %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_DEC", "Dec %s", day) end,
}

local function dayWords(date)
    local render = type(date) == "table" and P.MONTH_DAY[date.month] or nil
    if render == nil then return nil end
    return render(tostring(date.day))
end

-- The period's span: "Nov 25 – Dec 1", or "Nov 1 – 30" inside one month.
function P.spanText(model)
    local period = type(model) == "table" and model.period or nil
    if type(period) ~= "table" then return nil end
    local first = dayWords(period.first)
    if first == nil or type(period.last) ~= "table" then return nil end
    local last
    if period.last.month == period.first.month and period.last.year == period.first.year then
        last = tostring(period.last.day)
    else
        last = dayWords(period.last)
    end
    if last == nil then return nil end
    return T.span(first, last)
end

--- The line the Share press puts in the chat box, or nil where the period matched no sale to
--- a cost (a profit of nothing is no line to send).
function P.shareLine(model)
    if type(model) ~= "table" or (model.matchedCost or 0) <= 0 then return nil end
    local span, figure = P.spanText(model), chatMoney(model.realised)
    if span == nil or figure == nil then return nil end
    local percent = P.returnOf(model)
    if percent ~= nil then return T.shareLine(span, figure, percent) end
    return T.shareLinePlain(span, figure)
end

-- Put `text` in the chat box the way the Market's Share does (UI/MarketItem.lua's
-- UI.PutInChatLine): the open chat line, else one opened. Never a send. Answers whether the
-- client took it.
function P.toChat(text)
    if not callable(UI.PutInChatLine) then return false end
    local ok, took = pcall(UI.PutInChatLine, text)
    return ok and took == true
end

-- ── The model on screen ─────────────────────────────────────────────────────

function P.read(periodId)
    if not callable(BBB.LedgerProfit) then return nil end
    local ok, model = pcall(BBB.LedgerProfit, BBB, periodId)
    if ok and type(model) == "table" then return model end
    return nil
end

-- Names arriving from the client repaint the pane once, on the next frame, while it shows.
function P.refreshSoon()
    if P.pending then return end
    local timer = rawget(_G, "C_Timer")
    local function run()
        P.pending = nil
        local pane = P.pane
        local ok, shown = call(pane, "IsShown")
        if ok and shown then pane:Refresh() end
    end
    if type(timer) ~= "table" or not callable(timer.After) then return run() end
    P.pending = true
    if not pcall(timer.After, 0, run) then P.pending = nil end
end

-- An item's words: the client's for its id, else the kept name, else "Item <id>".
function P.itemText(itemId, stored)
    if itemId ~= nil and callable(UI.ItemName) then
        P.arrived = P.arrived or function() P.refreshSoon() end
        local ok, name = pcall(UI.ItemName, itemId, P.arrived)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    if type(stored) == "string" and stored ~= "" and callable(BBB.SafeEcho) then
        local ok, safe = pcall(BBB.SafeEcho, stored, P.NAME_BYTES)
        if ok and type(safe) == "string" then return safe end
    end
    if itemId ~= nil then return BBB.FormatLabel("MAIL_HISTORY_ITEM_FALLBACK", "Item %d", itemId) end
    return P.FROM.none()
end

-- An item's origins, most units first, as `{ origin, units }`.
function P.origins(from)
    local list = {}
    for i, origin in ipairs(P.FROM_ORDER) do
        local units = type(from) == "table" and from[origin] or nil
        if type(units) == "number" and units > 0 then
            list[#list + 1] = { origin = origin, units = units, i = i }
        end
    end
    table.sort(list, function(a, b)
        if a.units ~= b.units then return a.units > b.units end
        return a.i < b.i
    end)
    return list
end

-- The From cell: the origin most units came from, and how many others there are.
function P.fromText(from)
    local list = P.origins(from)
    if #list == 0 then return nil end
    local word = P.FROM[list[1].origin]()
    if #list == 1 then return word end
    return T.fromMore(word, #list - 1)
end

-- ── The list's provider ─────────────────────────────────────────────────────

local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

function P.makeProvider()
    local provider = { columns = P.COLUMNS, cache = UI.RowCache(P.COLUMNS), rows = {},
        index = {} }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        self.index = {}
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(self.cache, i, "item", row.itemText)
            memo(self.cache, i, "sold", row.units)
            memo(self.cache, i, "from", P.fromText(row.from))
            self.index[i] = i
        end
        return #self.rows
    end

    -- A row's figure for a money column; Profit and Cost only where some units had a cost.
    function provider:figure(record, key)
        if key == "brought" then return record.proceeds end
        if record.matched <= 0 then return nil end
        if key == "cost" then return record.cost end
        if key == "profit" then return record.realised end
        return nil
    end

    function provider:bind(row, i)
        local id, cells = self.index[i], row.cells
        local record = id ~= nil and self.rows[id] or nil
        if cells == nil or record == nil then return end
        if cells.item ~= nil then
            if record.itemId ~= nil then
                cells.item:SetItem(record.itemId, nil, self.cache:Get(id, "item"))
            else
                cells.item:SetItem(nil, nil, self.cache:Get(id, "item"), true)
            end
        end
        if cells.sold ~= nil then cells.sold:SetNumber(record.units) end
        if cells.from ~= nil then cells.from:SetUntrusted(self.cache:Get(id, "from")) end
        for _, key in ipairs({ "brought", "cost", "profit" }) do
            local cell = cells[key]
            if cell ~= nil then
                local copper = self:figure(record, key)
                if key == "profit" and copper ~= nil and callable(cell.SetSignedCopper) then
                    cell:SetSignedCopper(copper)
                else
                    cell:SetCopper(copper)
                end
            end
        end
    end

    function provider:sort(key, dir)
        local rows = self.rows
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            (key ~= "item" and key ~= "from") and function(i)
                if key == "sold" then return rows[i].units end
                return provider:figure(rows[i], key)
            end or nil)
    end

    function provider:RowAtOrdinal(ordinal) return self.rows[tonumber(ordinal) or 0] end

    -- Under the item's own tooltip: a figure a narrow window dropped, the return, and where
    -- every unit sold came from.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        local list = P.pane and P.pane.list or nil
        local function dropped(key)
            if list == nil or not callable(list.ColumnShown) then return false end
            local ok, shown = pcall(list.ColumnShown, list, key)
            return ok and shown == false
        end
        if dropped("brought") then write:Pair(T.colBrought(), money(record.proceeds)) end
        if record.matched > 0 then
            if dropped("cost") then write:Pair(T.colCost(), money(record.cost)) end
            local percent = record.cost > 0 and P.percent(record.realised / record.cost) or nil
            if percent ~= nil then write:Pair(T.colReturn(), percent) end
        end
        for _, entry in ipairs(P.origins(record.from)) do
            write:Pair(P.FROM[entry.origin](), tostring(entry.units))
        end
    end

    return provider
end

-- ── The card ────────────────────────────────────────────────────────────────

local function buildTile(card, key, index)
    local cell = {}
    cell.tile = UI.Panel(card, { width = 160, height = 64,
        point = { "TOPLEFT", card, "TOPLEFT", 0, 0 } })
    if cell.tile == nil then return nil end
    local tile, pad = cell.tile, P.TILE_PAD
    cell.name = UI.Label(tile, { font = "small", color = "text.head", wrap = true, maxLines = 2,
        width = 120, point = { "TOPLEFT", tile, "TOPLEFT", pad, -pad } })
    call(cell.name, "SetResolver", P.TILE_TEXT[key])
    cell.value = UI.MoneyText(tile, { mode = "table", font = "numLarge", width = 120,
        justify = "LEFT", point = { "TOPLEFT", tile, "TOPLEFT", pad, -pad } })
    cell.sub = UI.Label(tile, { font = "small", color = "text.low", wrap = true, maxLines = 3,
        width = 120, point = { "TOPLEFT", tile, "TOPLEFT", pad, -pad } })
    tile.name, tile.value, tile.sub = cell.name, cell.value, cell.sub
    if callable(UI.AttachTooltip) then
        call(tile, "EnableMouse", true)
        pcall(UI.AttachTooltip, tile, { captionFn = P.TILE_TEXT[key],
            bodyFn = function() return P.tileTip(key) end })
    end
    card["tile" .. index] = tile
    card.cells[key] = cell
    return cell
end

-- A tile's hover: what its figure means, and for Profit what each press earned and the units
-- that left with no sale (what units with no cost brought is the note under the list's).
function P.tileTip(key)
    local model = P.pane and P.pane.model or nil
    if key == "gains" then return T.tipGains() end
    if key ~= "profit" then return nil end
    local lines = { T.tipProfit() }
    if model ~= nil then
        for _, origin in ipairs(P.FROM_ORDER) do
            local held = model.byOrigin and model.byOrigin[origin] or nil
            local figure = held and money(held.realised, true) or nil
            if figure ~= nil then lines[#lines + 1] = P.FROM[origin]() .. ": " .. figure end
        end
        if (model.used or 0) > 0 then lines[#lines + 1] = T.tipUsed(model.used) end
    end
    return table.concat(lines, "\n")
end

-- The tiles across the card's width: four in a row where each keeps P.TILE_MIN and its figure
-- whole, two by two where not, and the smaller number face where even two cut a figure.
function P.layoutCard(card, width)
    if card == nil or type(width) ~= "number" or width <= 0 then return end
    local gap = space("sm", 4)
    local pad = P.TILE_PAD
    local function widest()
        local most = 0
        for _, key in ipairs(P.TILES) do
            local w = textWidth(card.cells[key] and card.cells[key].value)
            if w > most then most = w end
        end
        return most
    end
    local t = UI.Theme
    local function dress(token)
        if card._face == token or type(t) ~= "table" or not callable(t.applyFont) then return end
        card._face = token
        for _, key in ipairs(P.TILES) do
            local cell = card.cells[key]
            if cell ~= nil then pcall(t.applyFont, cell.value, token) end
        end
    end
    dress("numLarge")
    local need = widest()
    local across = 4
    local tileW = math.floor((width - 3 * gap) / 4)
    if tileW < P.TILE_MIN or need > tileW - 2 * pad then
        across = 2
        tileW = math.floor((width - gap) / 2)
    end
    if need > tileW - 2 * pad then dress("num") end
    local captionH, rowH = 0, {}
    for _, key in ipairs(P.TILES) do
        local cell = card.cells[key]
        if cell ~= nil then
            call(cell.name, "SetWidth", tileW - 2 * pad)
            local h = textHeight(cell.name, 12)
            if h > captionH then captionH = h end
        end
    end
    local y = 0
    for i, key in ipairs(P.TILES) do
        local cell = card.cells[key]
        if cell ~= nil then
            local col = (i - 1) % across
            local rowIndex = math.floor((i - 1) / across)
            local inner = tileW - 2 * pad
            call(cell.value, "SetWidth", inner)
            call(cell.sub, "SetWidth", inner)
            local yy = pad + captionH + space("xs", 2)
            call(cell.value, "ClearAllPoints")
            call(cell.value, "SetPoint", "TOPLEFT", cell.tile, "TOPLEFT", pad, -yy)
            yy = yy + textHeight(cell.value, 18) + space("xs", 2)
            call(cell.sub, "ClearAllPoints")
            call(cell.sub, "SetPoint", "TOPLEFT", cell.tile, "TOPLEFT", pad, -yy)
            yy = yy + textHeight(cell.sub, 12) + pad
            rowH[rowIndex] = math.max(rowH[rowIndex] or 0, yy)
            cell._col, cell._row = col, rowIndex
        end
    end
    for i, key in ipairs(P.TILES) do
        local cell = card.cells[key]
        if cell ~= nil then
            local top = 0
            for r = 0, cell._row - 1 do top = top + rowH[r] + gap end
            call(cell.tile, "SetWidth", tileW)
            call(cell.tile, "SetHeight", rowH[cell._row])
            call(cell.tile, "ClearAllPoints")
            call(cell.tile, "SetPoint", "TOPLEFT", card, "TOPLEFT", cell._col * (tileW + gap), -top)
            if i == #P.TILES then y = top + rowH[cell._row] end
        end
    end
    card._height = y
    card._across = across
end

function P.buildCard(host)
    local card = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if card == nil then return nil end
    card.cells = {}
    card._height = 0
    for i, key in ipairs(P.TILES) do buildTile(card, key, i) end
    function card:ContentHeight() return self._height or 0 end
    function card:SetTextWidth(width) P.layoutCard(self, width) end
    return card
end

-- The tiles' figures and sub-lines from the model, or every one cleared.
function P.paintCard(card, model)
    if card == nil then return end
    local cells = card.cells
    if model == nil then
        for _, key in ipairs(P.TILES) do
            local cell = cells[key]
            if cell ~= nil then
                clear(cell.value)
                clear(cell.sub)
            end
        end
        return
    end
    local profit = cells.profit
    if profit ~= nil then
        if (model.matchedCost or 0) > 0 then
            profit.value:SetSignedCopper(model.realised)
            local percent = P.returnOf(model)
            writeText(profit.sub, percent and T.returnText(percent) or nil)
        else
            profit.value:SetCopper(nil)
            writeText(profit.sub, model.sales > 0 and T.noCost() or nil)
        end
    end
    if cells.spent ~= nil then
        cells.spent.value:SetCopper(model.spent)
        if model.purchases > 0 then
            writeText(cells.spent.sub, T.purchases(model.purchases))
        else
            clear(cells.spent.sub)
        end
    end
    if cells.cut ~= nil then
        cells.cut.value:SetCopper(model.cut)
        local deposits = model.deposits or 0
        if deposits > 0 then
            writeText(cells.cut.sub, T.deposits(money(deposits)))
        elseif deposits < 0 then
            writeText(cells.cut.sub, T.depositsBack(money(-deposits)))
        else
            clear(cells.cut.sub)
        end
    end
    if cells.gains ~= nil then
        writeText(cells.gains.value, tostring(model.gains))
        if model.gains + model.losses > 0 then
            writeText(cells.gains.sub, T.losses(model.losses))
        else
            clear(cells.gains.sub)
        end
    end
end

-- ── The pane ────────────────────────────────────────────────────────────────

local function widgetsReady()
    return callable(UI.Frame) and callable(UI.Stack) and callable(UI.List)
        and callable(UI.RowCache) and callable(UI.ChipGroup) and callable(UI.Panel)
        and callable(UI.Label) and callable(UI.MoneyText) and callable(UI.Button)
        and callable(UI.TextBlock)
end

--- Build the Profit pane into `parent` (the Ledger section's container), hidden: the period
--- chips and the Share press, the card, the list of items sold and a note. `pane:Refresh()`
--- reads the model again and paints it; `pane:Clear()` empties every figure;
--- `pane:MetaText()` is the header's meta while the pane shows. nil where the kit cannot build.
function BBB.ProfitBuildPane(parent)
    if type(parent) ~= "table" or not widgetsReady() then return nil end
    local pane = UI.Frame(parent, {})
    if pane == nil then return nil end
    P.pane = pane
    local stack = UI.Stack(pane, { gap = "sm", scroll = true, scrollBand = "auto",
        point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } } })
    if stack == nil then return nil end
    call(stack.scrollFrame, "SetClipsChildren", true)
    pane.stack = stack
    local host = stack:Host()

    local head = UI.Frame(host, { height = P.HEAD_HEIGHT,
        point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    pane.head = head
    local specs = {}
    for i, id in ipairs(P.PERIODS) do specs[i] = { id = id, text = P.CHIP_TEXT[id] } end
    pane.chips = UI.ChipGroup(head, { chips = specs, selected = P.period, height = P.HEAD_HEIGHT,
        point = { "LEFT", head, "LEFT", 0, 0 },
        onSelect = function(id) BBB:SetLedgerProfitPeriod(id) end })
    if pane.chips ~= nil then
        pane.chips:Select(P.period, true)
        call(pane.chips, "Layout")
    end
    pane.share = UI.Button(head, { kind = "secondary", fit = true, height = P.HEAD_HEIGHT,
        key = "UI_PROFIT_SHARE", fallback = T.share(),
        point = { "RIGHT", head, "RIGHT", 0, 0 },
        onClick = function() P.pressShare() end })
    if pane.share ~= nil and callable(UI.AttachTooltip) then
        pcall(UI.AttachTooltip, pane.share, { captionFn = T.share,
            bodyFn = function() return P.shareTip() end })
    end
    stack:Add(head, { height = P.HEAD_HEIGHT })

    pane.card = P.buildCard(host)
    if pane.card ~= nil then stack:Add(pane.card, { measure = true, gap = "md" }) end

    pane.provider = P.makeProvider()
    pane.list = UI.List(host, { height = P.LIST_MIN, stateFill = true,
        emptyState = { titleResolver = T.emptyTitle, becauseResolver = T.emptyText },
        sort = { key = "profit", dir = "desc", markOnly = true } })
    if pane.list ~= nil then
        pane.listSpec = { fill = true, min = P.LIST_MIN, gap = "md" }
        stack:Add(pane.list, pane.listSpec)
    end

    pane.note = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.low",
        point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    stack:Add(pane.note, { measure = true, gap = "sm" })

    function pane:Refresh()
        local model = P.read(P.period)
        pane.model = model
        if pane.chips ~= nil then pane.chips:Select(P.period, true) end
        local rows = {}
        for i, item in ipairs(model and model.items or {}) do
            local shown = {}
            for key, value in pairs(item) do shown[key] = value end
            shown.itemText = P.itemText(item.itemId, item.itemName)
            rows[i] = shown
        end
        pane.provider:Fill(rows)
        if pane.list ~= nil then pcall(pane.list.SetProvider, pane.list, pane.provider) end
        P.paintCard(pane.card, model)
        if model ~= nil and (model.unmatched or 0) > 0 then
            local words = T.tipUnmatched(money(model.unmatched))
            call(pane.note, "SetResolver", function() return words end)
        else
            clear(pane.note)
        end
        P.shareRefused = nil
        call(pane.share, "SetUIEnabled", P.shareLine(model) ~= nil)
        pane:Layout()
        return true
    end

    -- Every figure emptied: hidden regions keep their text, which a frame walk still reads.
    function pane:Clear()
        pane.model = nil
        pane.provider:Fill({})
        if pane.list ~= nil then pcall(pane.list.SetProvider, pane.list, pane.provider) end
        P.paintCard(pane.card, nil)
        clear(pane.note)
    end

    -- The stack hands the card its width before it measures it, and the list its size.
    function pane:Layout()
        call(pane.stack, "Reflow")
    end

    function pane:MetaText()
        local model = pane.model
        local span = P.spanText(model)
        if span == nil then return nil end
        local meta = (model.sales or 0) == 0 and span or T.metaText(span, model.sales)
        local from = dayWords(model.period.heldFrom)
        if from ~= nil then return T.metaFrom(meta, from) end
        return meta
    end

    call(pane, "SetScript", "OnSizeChanged", function() pane:Layout() end)
    call(pane, "Hide")
    return pane
end

-- What the Share press's hover says: its line, else why there is none, and after a press the
-- client took nothing from, how to have it take one.
function P.shareTip()
    local line = P.shareLine(P.pane and P.pane.model or nil)
    if line == nil then return T.shareNothing() end
    if P.shareRefused then return T.shareNoChat() .. "\n" .. line end
    return T.shareTip() .. "\n" .. line
end

-- The Share press: the period's line into the chat box, answered on the press's own hover
-- where the client took none.
function P.pressShare()
    local line = P.shareLine(P.pane and P.pane.model or nil)
    if line == nil then return false end
    P.shareRefused = nil
    if P.toChat(line) then return true end
    P.shareRefused = true
    if callable(UI.RefreshTooltip) and P.pane ~= nil then
        pcall(UI.RefreshTooltip, P.pane.share, true)
    end
    return false
end

--- Choose the period the Profit view reads ("week", "lastweek", "month", "lastmonth"): a
--- PLAYER press, never stored. Answers whether it was one.
function BBB:SetLedgerProfitPeriod(id)
    if P.CHIP_TEXT[id] == nil then return false end
    P.period = id
    if P.pane ~= nil then P.pane:Refresh() end
    if callable(self.NotifyLedgerProfitMeta) then pcall(self.NotifyLedgerProfitMeta, self) end
    return true
end

-- What UI/ViewLedger.lua and the suites read.
BBB.UI.Profit = {
    chipText = T.chip,
    shareLine = P.shareLine,
    toChat = P.toChat,
    spanText = P.spanText,
    period = function() return P.period end,
}
