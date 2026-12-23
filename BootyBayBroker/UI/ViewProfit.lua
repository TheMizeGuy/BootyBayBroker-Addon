-- UI/ViewProfit.lua — the Ledger's Profit view on Retail and WoW Forever: what this character's trading
-- earned over the range chosen beside it, as BBB:LedgerProfit (LedgerProfit.lua) answers it from the
-- character's own records; no market price is read anywhere here. The four tiles are one sum, what the
-- sales brought less what the goods cost and the deposits lost, over the list of goods sold.
-- UI/ViewLedger.lua owns the section and its header and shows this pane in its place while its Profit
-- chip stands chosen. The Share press puts one line in the chat box for the player to send, as the game
-- puts a link there; it sends nothing itself.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a function: UI files load before the locale table exists.
local label = BBB.LocaleLabel

local P = {
    TILES = { "sold", "cost", "lost", "profit" },
    TILE_PAD = 8,
    TILE_MIN = 120,
    LIST_MIN = 22 + 3 * 20,
    NAME_BYTES = 96,
    text = {},
}
local T = P.text

-- ── Words ───────────────────────────────────────────────────────────────────

function T.chip() return label("UI_PROFIT_CHIP", "Profit") end
function T.share() return label("UI_PROFIT_SHARE", "Share") end
function T.shareTip() return label("UI_PROFIT_SHARE_TIP", "Puts this line in your chat box to send.") end
function T.shareNoChat() return label("UI_PROFIT_SHARE_NO_CHAT", "Open your chat box, then press again.") end
function T.shareNothing() return label("UI_PROFIT_SHARE_NOTHING", "No sale in this period has a cost on record.") end
function T.soldFor() return label("UI_PROFIT_SOLD_FOR", "Sold for") end
function T.cost() return label("UI_PROFIT_COL_COST", "Cost") end
function T.lost() return label("UI_PROFIT_LOST", "Deposits lost") end
function T.profit() return label("UI_PROFIT_TILE_PROFIT", "Profit") end
function T.cameBack() return label("UI_PROFIT_CAME_BACK", "Came back") end
function T.cancelled() return label("UI_LEDGER_KIND_CANCEL", "Cancelled") end
function T.afterCut() return label("UI_PROFIT_AFTER_CUT", "after the house's cut") end
function T.notCounted(money) return BBB.FormatLabel("UI_PROFIT_NOT_COUNTED", "%s not counted", money) end
function T.tipCut(money) return BBB.FormatLabel("UI_PROFIT_TIP_CUT", "The house kept %s.", money) end
function T.tipCost()
    return label("UI_PROFIT_TIP_COST", "What the goods you sold had cost you. Looted goods cost nothing.")
end
function T.tipLost()
    return label("UI_PROFIT_TIP_LOST", "What the house kept for auctions that ran out or were cancelled.")
end
function T.tipProfit()
    return label("UI_PROFIT_TIP_PROFIT",
        "What your sales brought, less what the goods cost you and the deposits lost.")
end
function T.tipUnmatched(money)
    return BBB.FormatLabel("UI_PROFIT_TIP_UNMATCHED", "Not counted: %s from goods with no cost on record.",
        money)
end
function T.tipBefore(range, money)
    return BBB.FormatLabel("UI_PROFIT_TIP_BEFORE", "%s before that: %s", range, money)
end
function T.tipUsed(n)
    return BBB.FormatLabel("UI_PROFIT_TIP_USED", "Units gone with no sale: %d", n)
end
function T.emptyTitle() return label("UI_PROFIT_EMPTY_TITLE", "No sales in this period") end
function T.emptyText()
    return label("UI_PROFIT_EMPTY", "Sales show here once their mail is read at a mailbox.")
end
function T.metaText(range, n)
    if n == 1 then return BBB.FormatLabel("UI_PROFIT_META_ONE", "%s · %d sale", range, n) end
    return BBB.FormatLabel("UI_PROFIT_META_MANY", "%s · %d sales", range, n)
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
function T.colReturn() return label("UI_PROFIT_COL_RETURN", "Return") end
function T.fromMore(word, n) return BBB.FormatLabel("UI_PROFIT_FROM_MORE", "%s +%d", word, n) end

-- By the origin words `BBB:LedgerProfit` gives.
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
-- The order in which origins that hold as many units are named.
P.FROM_ORDER = { "shopping", "watch", "watch_deals", "market_deals", "house", "frame", "vendor",
    "crafted", "looted", "mailed", "unpriced", "none" }

P.TILE_TEXT = { sold = T.soldFor, cost = T.cost, lost = T.lost, profit = T.profit }

-- The largest amount the list holds in a money column, which takes its room from that, as the trades' do.
function P.most(key)
    local most = nil
    for _, row in ipairs(P.pane and P.pane.provider and P.pane.provider.rows or {}) do
        local copper = P.pane.provider:figure(row, key)
        if copper ~= nil then most = math.max(most or 0, math.abs(copper)) end
    end
    return most
end

-- The list's columns. A narrow window drops Came back, then Sold for, then Cost, then From, each said on
-- the row's hover; Item, Sold and Profit never drop. Profit keeps the kit's spare coin room, for a loss's sign.
P.COLUMNS = {
    { key = "item", titleId = "ITEM", width = 118, min = 118, flex = true, cell = "item",
        priority = 1 },
    { key = "sold", titleKey = "UI_PROFIT_COL_SOLD", titleFallback = "Sold", width = 44,
        cell = "num", justify = "RIGHT", priority = 1, sample = "99999" },
    { key = "back", titleKey = "UI_PROFIT_CAME_BACK", titleFallback = "Came back", width = 44,
        cell = "num", justify = "RIGHT", priority = 5, sample = "99999" },
    { key = "from", titleKey = "UI_PROFIT_COL_FROM", titleFallback = "From", width = 96,
        cell = "text", priority = 2, maxWidth = 150 },
    { key = "brought", titleKey = "UI_PROFIT_SOLD_FOR", titleFallback = "Sold for",
        cell = "money", figures = function() return P.most("brought") end, coinRoom = 1, priority = 4 },
    { key = "cost", titleKey = "UI_PROFIT_COL_COST", titleFallback = "Cost", cell = "money",
        figures = function() return P.most("cost") end, coinRoom = 1, priority = 3 },
    { key = "profit", titleKey = "UI_PROFIT_COL_PROFIT", titleFallback = "Profit", cell = "money",
        figures = function() return P.most("profit") end, priority = 1 },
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

-- `signed` leads with a plus or a minus; without it only the magnitude is drawn.
local function money(copper, signed)
    if type(copper) ~= "number" or not callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper < 0 and -copper or copper)
    if not ok or type(text) ~= "string" then return nil end
    if signed and copper < 0 then return "-" .. text end
    if signed and copper > 0 then return "+" .. text end
    return text
end

-- Chat gets letters, never coin art.
local function chatMoney(copper)
    if type(copper) ~= "number" or not callable(BBB.FormatChatMoney) then return nil end
    local ok, text = pcall(BBB.FormatChatMoney, BBB, copper < 0 and -copper or copper)
    if not ok or type(text) ~= "string" then return nil end
    if copper < 0 then return "-" .. text end
    if copper > 0 then return "+" .. text end
    return text
end

-- Past 999 it reads ">999%", so a line that carries one keeps its length.
function P.percent(ratio)
    if type(ratio) ~= "number" or ratio ~= ratio or ratio == -math.huge then return nil end
    local whole = ratio < 0 and -math.floor(-ratio * 100 + 0.5) or math.floor(ratio * 100 + 0.5)
    if whole > 999 then return ">999%" end
    return ("%d%%"):format(whole)
end

-- The return on what the goods sold cost: of the whole profit where every one of them cost all it is, else of
-- what those that did earned. Nil where none did.
function P.returnOf(model)
    local cost = type(model) == "table" and model.paid or 0
    if cost <= 0 then return nil end
    return P.percent((model.free == 0 and model.profit or model.earned) / cost)
end

-- ── Dates ───────────────────────────────────────────────────────────────────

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

-- "Nov 25 – Dec 1", or "Nov 1 – 30" inside one month.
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

--- The line the Share press puts in the chat box, or nil where no unit sold has a known cost (a profit of
--- nothing is no line to send). It gives no return where looted goods, or any made of them, are in the sum.
function P.shareLine(model)
    if type(model) ~= "table" or (model.known or 0) <= 0 then return nil end
    local span, figure = P.spanText(model), chatMoney(model.profit)
    if span == nil or figure == nil then return nil end
    local percent = model.free == 0 and P.returnOf(model) or nil
    if percent ~= nil then return T.shareLine(span, figure, percent) end
    return T.shareLinePlain(span, figure)
end

-- Never a send. Answers whether the client took the text.
function P.toChat(text)
    if not callable(UI.PutInChatLine) then return false end
    local ok, took = pcall(UI.PutInChatLine, text)
    return ok and took == true
end

-- ── The model on screen ─────────────────────────────────────────────────────

function P.read(seconds)
    if not callable(BBB.LedgerProfit) then return nil end
    local ok, model = pcall(BBB.LedgerProfit, BBB, seconds)
    if ok and type(model) == "table" then return model end
    return nil
end

-- A burst of arriving names repaints the pane once, on the next frame.
function P.refreshSoon()
    if P.pending then return end
    local timer = rawget(_G, "C_Timer")
    local function run()
        P.pending = nil
        local pane = P.pane
        local ok, shown = call(pane, "IsShown")
        if ok and shown then pane:Refresh(nil, true) end
    end
    if type(timer) ~= "table" or not callable(timer.After) then return run() end
    P.pending = true
    if not pcall(timer.After, 0, run) then P.pending = nil end
end

-- A good's words: the client's for its id, else the kept name, else "Item <id>".
function P.itemText(good)
    if good.itemId ~= nil and callable(UI.ItemName) then
        P.arrived = P.arrived or function() P.refreshSoon() end
        local ok, name = pcall(UI.ItemName, good.itemId, P.arrived)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    local kept = good.itemName
    if type(kept) == "string" and kept ~= "" and callable(BBB.SafeEcho) then
        local ok, safe = pcall(BBB.SafeEcho, kept, P.NAME_BYTES)
        if ok and type(safe) == "string" then return safe end
    end
    if good.itemId ~= nil then
        return BBB.FormatLabel("MAIL_HISTORY_ITEM_FALLBACK", "Item %d", good.itemId)
    end
    return P.FROM.none()
end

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

function P.makeProvider(kit)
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
            memo(self.cache, i, "back", self:figure(row, "back"))
            memo(self.cache, i, "from", P.fromText(row.from))
            self.index[i] = i
        end
        return #self.rows
    end

    -- A row's figure for a column, nil where the record has none: what a good that never sold brought,
    -- what units with no cost on record cost and earned.
    function provider:figure(record, key)
        if key == "sold" then return record.units end
        if key == "back" then return record.cameBack > 0 and record.cameBack or nil end
        if key == "brought" then return record.sales > 0 and record.proceeds or nil end
        if key == "cost" then return record.known > 0 and record.cost or nil end
        if key == "profit" then return record.profit end
        return nil
    end

    function provider:bind(row, i)
        local id, cells = self.index[i], row.cells
        local record = id ~= nil and self.rows[id] or nil
        if cells == nil or record == nil then return end
        if cells.item ~= nil then kit.bindItem(cells.item, record, self.cache:Get(id, "item")) end
        if cells.sold ~= nil then cells.sold:SetNumber(record.units) end
        if cells.back ~= nil then
            local back = self:figure(record, "back")
            if back ~= nil then cells.back:SetNumber(back) else cells.back:SetUntrusted(nil) end
        end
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
                return provider:figure(rows[i], key)
            end or nil)
    end

    function provider:RowAtOrdinal(ordinal) return self.rows[tonumber(ordinal) or 0] end

    -- Under the item's own tooltip: a figure a narrow window dropped, what auctions of it that did not sell
    -- cost, the return, and where every unit sold came from.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        local list = P.pane and P.pane.list or nil
        local function dropped(key, words, figure)
            if figure == nil or list == nil or not callable(list.ColumnShown) then return end
            local ok, shown = pcall(list.ColumnShown, list, key)
            if ok and shown == false then write:Pair(words, figure) end
        end
        dropped("brought", T.soldFor(), money(self:figure(record, "brought")))
        dropped("cost", T.cost(), money(self:figure(record, "cost")))
        dropped("back", T.cameBack(), record.cameBack > 0 and tostring(record.cameBack) or nil)
        if record.cancelled > 0 then write:Pair(T.cancelled(), tostring(record.cancelled)) end
        if record.lost > 0 then write:Pair(T.lost(), money(record.lost)) end
        local percent = record.paid > 0 and P.percent(record.earned / record.paid) or nil
        if percent ~= nil then write:Pair(T.colReturn(), percent) end
        for _, entry in ipairs(P.origins(record.from)) do
            write:Pair(P.FROM[entry.origin](), tostring(entry.units))
        end
        if record.known > 0 and record.proceeds > record.brought then
            write:Text(T.tipUnmatched(money(record.proceeds - record.brought)))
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

-- A tile's hover: what its figure means, then the figures behind it. Profit's carries the return, the time
-- before, what goods from each place earned and the units that left with no sale.
function P.tileTip(key)
    local pane = P.pane
    local model = pane and pane.model or nil
    local lines = {}
    local function say(line) lines[#lines + 1] = line end
    if key == "sold" then
        if model ~= nil and model.cut > 0 then say(T.tipCut(money(model.cut))) end
    elseif key == "cost" then
        say(T.tipCost())
    elseif key == "lost" then
        say(T.tipLost())
        if model ~= nil and model.cancelledCopper > 0 then
            say(T.cancelled() .. ": " .. money(model.cancelledCopper))
        end
    else
        say(T.tipProfit())
        if model ~= nil then
            local percent = P.returnOf(model)
            if percent ~= nil then say(T.colReturn() .. ": " .. percent) end
            if model.before ~= nil then say(T.tipBefore(pane.range.text(), money(model.before, true))) end
            for _, origin in ipairs(P.FROM_ORDER) do
                local held = model.byOrigin[origin]
                if held ~= nil then say(P.FROM[origin]() .. ": " .. money(held.realised, true)) end
            end
            if model.unmatched > 0 then say(T.tipUnmatched(money(model.unmatched))) end
            if model.used > 0 then say(T.tipUsed(model.used)) end
        end
    end
    return #lines > 0 and table.concat(lines, "\n") or nil
end

-- Four in a row where each tile keeps its width and its figure whole, else two by two, with the
-- smaller number face where even two cut a figure.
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

-- The tiles' figures, which add up: Sold for, less Cost, less Deposits lost, less what is not counted, is
-- Profit. Nil for one nothing on record stands behind; where goods sold and what none of them cost is known,
-- neither is the profit.
function P.figures(model)
    local ended = model.cameBack + model.cancelled
    local nothing = model.sales == 0 and ended == 0 and model.lost == 0
    local unknown = nothing or (model.sales > 0 and model.known == 0)
    return { sold = not nothing and model.proceeds or nil, cost = not unknown and model.matchedCost or nil,
        lost = not nothing and (model.lost > 0 or ended == 0) and model.lost or nil,
        profit = not unknown and model.profit or nil }
end

function P.paintCard(card, model)
    if card == nil then return end
    local figures = model ~= nil and P.figures(model) or {}
    local subs = {}
    if model ~= nil then
        subs.sold = model.cut > 0 and T.afterCut() or nil
        subs.lost = model.cameBack > 0 and T.cameBack() .. ": " .. tostring(model.cameBack) or nil
        subs.profit = model.unmatched > 0 and T.notCounted(money(model.unmatched)) or nil
    end
    for _, key in ipairs(P.TILES) do
        local cell = card.cells[key]
        if cell ~= nil then
            if model == nil then
                clear(cell.value)
            elseif key == "profit" and figures.profit ~= nil then
                cell.value:SetSignedCopper(figures.profit)
            else
                cell.value:SetCopper(figures[key])
            end
            if subs[key] ~= nil then writeText(cell.sub, subs[key]) else clear(cell.sub) end
        end
    end
end

-- ── The pane ────────────────────────────────────────────────────────────────

local function widgetsReady()
    return callable(UI.Frame) and callable(UI.Stack) and callable(UI.List)
        and callable(UI.RowCache) and callable(UI.Panel)
        and callable(UI.Label) and callable(UI.MoneyText) and callable(UI.Button)
end

-- A good's key in the Ledger's own list, for its sales and purchases there: its sale's, else the first the
-- list holds rows under of its own name, its item's (a post files a version under that) and its item's id.
-- Nil where the Ledger holds no row of it.
function P.rowKey(good)
    if good.rowKey ~= nil then return good.rowKey end
    local ok, summary = call(BBB, "LedgerSummary")
    local held = ok and type(summary) == "table" and summary.itemsByKey or {}
    if good.itemName ~= nil and held[good.itemName] ~= nil then return good.itemName end
    if good.itemId == nil then return nil end
    local named, name = false, nil
    if callable(UI.ItemName) then named, name = pcall(UI.ItemName, good.itemId) end
    if named and name ~= nil and held[name] ~= nil then return name end
    local key = "i:" .. good.itemId
    return held[key] ~= nil and key or nil
end

--- Build the Profit pane into `parent` (the Ledger section's container), hidden: the full Ledger's banner,
--- the card, and the list of goods. `kit`: what it draws and does with that is the section's own.
--- `pane:Refresh(range, force)` reads the model over `range` (`{ seconds, text }`, the last one for nil)
--- and paints it, unless what stands still holds and nothing forces it; `pane:Clear()` empties every
--- figure; `pane.share` is the press the section's header shows beside it and puts away with it;
--- `pane:MetaText()` is that header's meta while the pane shows. nil where the kit cannot build.
function BBB.ProfitBuildPane(parent, kit)
    if type(parent) ~= "table" or type(kit) ~= "table" or not callable(kit.bindItem) or not widgetsReady() then
        return nil
    end
    local pane = UI.Frame(parent, {})
    if pane == nil then return nil end
    P.pane = pane
    pane.range = { text = T.chip }
    local stack = UI.Stack(pane, { gap = "sm", scroll = true, scrollBand = "auto",
        point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } } })
    if stack == nil then return nil end
    call(stack.scrollFrame, "SetClipsChildren", true)
    pane.stack = stack
    local host = stack:Host()

    pane.banner = callable(kit.buildBanner) and kit.buildBanner(host) or nil
    if pane.banner ~= nil then
        function pane.banner:SetTextWidth(width) kit.layoutBanner(width) end
        stack:Add(pane.banner, { measure = true, gap = 0 })
    end

    pane.share = UI.Button(kit.shareHost or pane, { kind = "secondary", fit = true, height = 22,
        key = "UI_PROFIT_SHARE", fallback = T.share(),
        onClick = function() P.pressShare() end })
    if pane.share ~= nil and callable(UI.AttachTooltip) then
        pcall(UI.AttachTooltip, pane.share, { captionFn = T.share,
            bodyFn = function() return P.shareTip() end })
    end

    pane.card = P.buildCard(host)
    if pane.card ~= nil then stack:Add(pane.card, { measure = true, gap = "md" }) end

    pane.provider = P.makeProvider(kit)
    pane.list = UI.List(host, { height = P.LIST_MIN, stateFill = true,
        emptyState = { titleResolver = T.emptyTitle, becauseResolver = T.emptyText },
        sort = { key = "profit", dir = "desc", markOnly = true },
        -- A press on a good opens its own trades, so no row stays chosen here.
        onSelectionChanged = function(owner)
            if pane.quiet then return end
            local ok, ids = call(owner, "Selection")
            local good = ok and type(ids) == "table" and pane.provider:RowAtOrdinal(ids[1]) or nil
            if good == nil then return end
            pane.quiet = true
            call(owner, "SetSelection", {})
            pane.quiet = nil
            local key = P.rowKey(good)
            if key ~= nil and callable(kit.openGood) then kit.openGood(key) end
        end })
    if pane.list ~= nil then stack:Add(pane.list, { fill = true, min = P.LIST_MIN, gap = "md" }) end

    function pane:Refresh(range, force)
        if range ~= nil and range ~= self.range then self.range, force = range, true end
        if not force and self.model ~= nil and callable(BBB.LedgerProfitStands)
            and BBB:LedgerProfitStands(self.model) then
            return false
        end
        local model = P.read(self.range.seconds)
        self.model = model
        local rows = {}
        for i, item in ipairs(model and model.items or {}) do
            local shown = {}
            for key, value in pairs(item) do shown[key] = value end
            shown.versionName, shown.versionLink, shown.versionTail = BBB:LedgerVersion(item.itemId, item.version)
            shown.itemText = shown.versionName or P.itemText(item)
            rows[i] = shown
        end
        self.provider:Fill(rows)
        if self.list ~= nil then pcall(self.list.SetProvider, self.list, self.provider) end
        P.paintCard(self.card, model)
        P.shareRefused = nil
        call(self.share, "SetUIEnabled", P.shareLine(model) ~= nil)
        self:Layout()
        return true
    end

    -- A hidden region keeps its text, so every figure is emptied.
    function pane:Clear()
        self.model = nil
        self.provider:Fill({})
        if self.list ~= nil then pcall(self.list.SetProvider, self.list, self.provider) end
        P.paintCard(self.card, nil)
        if callable(BBB.LedgerProfitDone) then pcall(BBB.LedgerProfitDone, BBB) end
    end

    function pane:Layout()
        call(self.stack, "Reflow")
    end

    function pane:MetaText()
        local model = self.model
        if model == nil then return nil end
        local meta = self.range.text()
        if model.sales > 0 then meta = T.metaText(meta, model.sales) end
        local from = dayWords(model.period.heldFrom)
        if from ~= nil then return T.metaFrom(meta, from) end
        return meta
    end

    call(pane, "SetScript", "OnSizeChanged", function() pane:Layout() end)
    call(pane, "Hide")
    call(pane.share, "Hide")
    return pane
end

-- The line the press would put, or why there is none. After a press the client took nothing from,
-- how to have it take one.
function P.shareTip()
    local line = P.shareLine(P.pane and P.pane.model or nil)
    if line == nil then return T.shareNothing() end
    if P.shareRefused then return T.shareNoChat() .. "\n" .. line end
    return T.shareTip() .. "\n" .. line
end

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

BBB.UI.Profit = {
    chipText = T.chip,
    shareLine = P.shareLine,
    toChat = P.toChat,
    spanText = P.spanText,
    figures = P.figures,
    money = money,
}
