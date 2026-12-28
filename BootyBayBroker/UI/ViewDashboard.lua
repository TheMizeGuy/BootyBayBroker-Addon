-- UI/ViewDashboard.lua — the shell's Dashboard section, driven by one range (1, 3, 7 or 30
-- days) and one scope: the header band (pinned), the KPI strip, the gold chart, flow and
-- top items, auctions / to do / prices and sync, recent trades, and the characters table. On
-- Retail and WoW Forever To do stands under the strip beside Prices and sync, and is
-- UI/DashboardTodo.lua's.
-- It draws ONE model, `BBB:DashboardModel` (the read `/bbb dashboard` prints), and reads
-- no store of its own. Prices only for what the player holds, through the model's quote
-- reads, each beside its source and age, with one retraction armed at the window's end.
-- Every widget is built once (pools sized at build); nothing ticks except a chart's hover;
-- a gap is never a zero. Handles are mirrored on the container for the price fence's walk.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- `Locales/enUS.lua` loads after every UI file, so words are looked up when drawn, never stored at
-- load.
local label = BBB.LocaleLabel

local SECTION_ID = "dashboard"

-- ── Geometry ────────────────────────────────────────────────────────────────

local GAP = 8            -- between cards
local PAD = 10           -- inside a card
local KPI_H = 70         -- a KPI tile at its shortest; taller where a sub wraps to 3
local KPI_SUB_Y = 44     -- where a tile's sub line starts
local KPI_SUB_PAD = 4    -- under the sub's last line
local TITLE_H = 14       -- a card title's own line
local ROW_H = 20
local LINE_H = 18
-- A table's caption band, one row high.
local HEAD_H = 20
local GOLD_PLOT_H = 128
local FLOW_PLOT_H = 96
local XLABEL_H = 12
-- The flow card: title, plot and time labels, then the Sold, Spent and Fees lines. Its depth is
-- kept tight so the cards below stay in the first screen.
local PAIR_H = PAD + TITLE_H + 6 + 4 + FLOW_PLOT_H + 4 + XLABEL_H + 2 + 4 + 2 * LINE_H + PAD
local GOLD_H = PAD + TITLE_H + 6 + 8 + GOLD_PLOT_H + 4 + XLABEL_H + 2 + 4
local RECENT_ROWS = 6
-- The model keeps eight; the card shows as many as its height holds.
local TOP_ROWS = 6
local TODO_ROWS = 5
local CHAR_ROWS = 10
local SCOPE_ROWS = 12
-- At their narrowest; both grow to hold their names.
local SCOPE_MIN_W = 150
local POPUP_MIN_W = 180
local TRIO_LINES = 4
local TRIO_MIN_H = PAD + TITLE_H + 8 + 2 * LINE_H + PAD
-- Below this canvas width the KPIs go two by two and every card takes the whole width.
local ONE_COLUMN_BELOW = 600
-- Between the page and the scrollbar, so a card's right edge does not double the bar's.
local GUTTER = 8

-- The most each chart draws: a week of hours, and thirty bars a day or an hour each.
local GOLD_COLUMNS = 168
local FLOW_BARS = 30
local GRID_LINES = 5
local X_LABELS = 7

local HOVER_THROTTLE = 0.05
local NOTIFY_DEBOUNCE = 1
local RESIZE_DEBOUNCE = 0.1
local SCROLL_WHEEL_ROWS = 3
local WHITE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

-- ── The words ───────────────────────────────────────────────────────────────
--
-- Functions, because the locale table does not exist yet when this file loads. Each keeps its
-- literal key beside its literal fallback, since a test scans for the pair.

local TEXT = {
    title = function() return label("UI_NAV_DASHBOARD", "Dashboard") end,
    scopeAll = function() return label("UI_DASH_SCOPE_ALL", "All characters") end,
    kpiGold = function() return label("UI_DASH_GOLD", "Gold") end,
    kpiChange = function() return label("UI_DASH_KPI_CHANGE", "Change") end,
    kpiProfit = function() return label("UI_DASH_KPI_PROFIT", "Net") end,
    kpiValue = function() return label("UI_DASH_KPI_VALUE", "Item value") end,
    noHistory = function() return label("UI_DASH_KPI_NO_HISTORY", "No history yet") end,
    -- A shorter `goldPastHorizon`, for a tile a quarter of the page wide.
    pastHorizon = function(days)
        return BBB.FormatLabel("UI_DASH_KPI_PAST_HORIZON", "Balance over %d days old", days)
    end,
    valueOff = function()
        return label("UI_DASH_VALUE_OFF", "Prices are switched off in the addon")
    end,
    -- For an install the desktop app fills, whether or not the player has scanned.
    valueClosed = function()
        return label("UI_DASH_VALUE_CLOSED", "No prices right now: they arrive from the desktop app")
    end,
    valueClosedScan = function()
        return label("UI_DASH_VALUE_CLOSED_SCAN", "No prices right now: scan the auction house")
    end,
    -- Neither: a Classic player signed out of the desktop app.
    valueClosedAlone = function() return label("MARKET_STATE_CLOSED_TITLE", "No prices right now") end,
    valueEmpty = function() return label("UI_DASH_VALUE_EMPTY", "Nothing counted yet") end,
    valueNoPool = function() return label("UI_DASH_VALUE_NO_POOL", "No prices for this realm") end,
    valueNotHere = function()
        return label("UI_DASH_VALUE_NOT_HERE", "Not priced at this auction house")
    end,
    unreadable = function() return label("UI_DASH_BLOCK_UNREADABLE", "Could not be read") end,
    ledgerOff = function() return label("UI_DASH_LEDGER_OFF", "Transaction recording is off") end,
    -- A clause beside the trades, or nil until the ledger passes its warning share.
    ledgerNearlyFull = function(percent)
        if type(percent) ~= "number" then return nil end
        return BBB.FormatLabel("UI_DASH_LEDGER_NEARLY_FULL", "the ledger is %d%% full", percent)
    end,
    ledgerUnplayed = function()
        return label("UI_DASH_LEDGER_UNPLAYED", "Shown after you next play this character")
    end,
    ledgerUnreadable = function()
        return label("UI_LEDGER_STORE_UNREADABLE", "This character's ledger could not be read.")
    end,
    auctionsPartial = function() return label("UI_DASH_AUC_PARTIAL", "part of the list") end,
    goldCard = function() return label("UI_DASH_GOLD", "Gold") end,
    -- How long an old balance still counts, then who the newest point leaves out.
    goldCarried = function(days)
        return BBB.FormatLabel("UI_DASH_GOLD_CARRY",
            "Each character's last known gold counts for up to %d days.", days)
    end,
    goldLeftOut = function(name, more)
        if more > 0 then
            return BBB.FormatLabel("UI_DASH_GOLD_LEFT_OUT_MANY",
                "%s and %d more have gold too old to count.",
                name, more)
        end
        return BBB.FormatLabel("UI_DASH_GOLD_LEFT_OUT_ONE", "%s's gold is too old to count.", name)
    end,
    -- For the hover on a point where a character comes into the total or leaves it.
    goldJoins = function(name, more)
        if more > 0 then
            return BBB.FormatLabel("UI_DASH_GOLD_JOINS_MANY", "%s and %d more joined the total",
                name, more)
        end
        return BBB.FormatLabel("UI_DASH_GOLD_JOINS_ONE", "%s joined the total", name)
    end,
    goldLeaves = function(name, more)
        if more > 0 then
            return BBB.FormatLabel("UI_DASH_GOLD_LEAVES_MANY",
                "%s and %d more have gold too old to count",
                name, more)
        end
        return BBB.FormatLabel("UI_DASH_GOLD_LEAVES_ONE", "%s's gold is too old to count", name)
    end,
    -- Shown under the chart wherever a vertical line is drawn.
    goldRules = function()
        return label("UI_DASH_GOLD_RULES",
            "A vertical line marks where a character joins or leaves the total.")
    end,
    -- Why the chart is empty when every balance in the range is too old.
    goldPastHorizon = function(days)
        return BBB.FormatLabel("UI_DASH_GOLD_PAST_HORIZON",
            "The chart leaves out balances older than %d days.", days)
    end,
    -- The item value chart (Retail and WoW Forever).
    valuePricedThen = function()
        return label("UI_DASH_VALUE_PRICED_THEN",
            "Each point is what the items were worth at that time's prices.")
    end,
    valueCarried = function()
        return label("UI_DASH_VALUE_CARRY",
            "A character counts at its last recorded item value until it is played again.")
    end,
    valueNoHistory = function()
        return label("UI_DASH_VALUE_NO_HISTORY",
            "No item value recorded yet: it is kept hour by hour from now on.")
    end,
    valueJoins = function(name, more)
        if more > 0 then
            return BBB.FormatLabel("UI_DASH_VALUE_JOINS_MANY", "Items added for %s and %d more",
                name, more)
        end
        return BBB.FormatLabel("UI_DASH_VALUE_JOINS_ONE", "%s's items added", name)
    end,
    valueRules = function()
        return label("UI_DASH_VALUE_RULES",
            "A vertical line marks where a character's items are first counted.")
    end,
    valueNoBank = function() return label("UI_DASH_VALUE_NO_BANK", "Bank not read yet") end,
    valueNoMail = function() return label("UI_DASH_VALUE_NO_MAIL", "Mailbox not fully read") end,
    valueSomeUnpriced = function()
        return label("UI_DASH_VALUE_SOME_UNPRICED", "Some items have no price")
    end,
    valueRepriced = function() return label("UI_DASH_VALUE_REPRICED", "New prices arrived") end,
    valueNotKept = function()
        return label("UI_DASH_VALUE_NOT_KEPT",
            "Prices from BootyBayBroker Data are not saved, so no item value is kept while they"
            .. " price your items.")
    end,
    valueBound = function()
        return label("UI_DASH_VALUE_BOUND",
            "Bound items count at vendor price, or at their disenchant value where that is known and higher.")
    end,
    valueList = function() return label("UI_DASH_VALUE_LIST_HINT", "Click to see every item.") end,
    netProfit = function() return label("UI_DASH_NET_PROFIT_HINT", "Click to see your profit.") end,
    flowTitle = function() return label("UI_DASH_FLOW_TITLE", "Sales and purchases") end,
    sold = function() return label("UI_DASH_SOLD", "Sales") end,
    spent = function() return label("UI_DASH_SPENT", "Purchases") end,
    fees = function() return label("UI_DASH_FEES", "Fees and deposits") end,
    -- A bar's money out is purchases and fees together, unlike the footer's "Purchases".
    spentFees = function() return label("UI_DASH_SPENT_FEES", "Purchases and fees") end,
    topTitle = function() return label("UI_DASH_TOP_TITLE", "Top items") end,
    topNone = function()
        return label("UI_DASH_TOP_NONE", "The items you sell and buy are ranked here.")
    end,
    topPartial = function()
        return label("UI_DASH_TOP_PARTIAL",
            "Some of the oldest sales and purchases are not in this list.")
    end,
    recentTitle = function() return label("UI_DASH_RECENT_TITLE", "Recent sales and purchases") end,
    openLedger = function() return label("UI_DASH_OPEN_LEDGER", "Open ledger") end,
    -- The Ledger holds only the character being played, so when the page shows more than that one
    -- the button names whose ledger it opens.
    openLedgerPlaying = function(name)
        return BBB.FormatLabel("UI_DASH_OPEN_LEDGER_OF", "Open %s's ledger", name)
    end,
    -- On the hover of another character's trade, whose click opens nothing.
    otherLedger = function(name)
        return BBB.FormatLabel("UI_DASH_RECENT_OTHER", "Shown in the Ledger when you play %s.", name)
    end,
    auctionsTitle = function() return label("UI_DASH_AUCTIONS_TITLE", "Your auctions") end,
    listed = function() return label("UI_DASH_AUC_LISTED", "Listed") end,
    asked = function() return label("UI_DASH_AUCTIONS_ASKED", "Total buyout") end,
    soldRange = function() return label("UI_DASH_AUC_SOLD", "Sold in range") end,
    endingSoon = function() return label("UI_DASH_AUC_SHORT", "Ending soon") end,
    auctionsPending = function()
        return label("UI_DASH_AUCTIONS_PENDING", "Visit an auctioneer to count your listings.")
    end,
    auctionsClient = function()
        return label("UI_DASH_AUCTIONS_NO_CLIENT",
            "Auctions are not tracked in this version of WoW.")
    end,
    todoTitle = function() return label("UI_DASH_TODO_TITLE", "To do") end,
    statusTitle = function() return label("UI_DASH_STATUS_TITLE", "Prices and sync") end,
    -- Two different ages: the price data's, and that of the player's own scan. The names must not
    -- read as the same thing.
    prices = function() return label("UI_DASH_STATUS_PRICES", "Price data") end,
    lastScan = function() return label("UI_DASH_STATUS_SCAN", "Your own scan") end,
    app = function() return label("UI_DASH_STATUS_APP", "Desktop app") end,
    noneOpen = function() return label("UI_DASH_STATUS_NONE_OPEN", "None right now") end,
    unpricedHead = function() return label("UI_DASH_VALUE_UNPRICED_HEAD", "Without a price") end,
    scopeNote = function()
        return label("UI_DASH_SCOPE_NOTE", "All characters on this game version.")
    end,
    goalHint = function() return label("UI_DASH_GOAL_HINT", "Click to set a gold goal.") end,
    goalReached = function() return label("UI_DASH_GOAL_REACHED", "Goal reached") end,
    scopeHint = function(name)
        return BBB.FormatLabel("UI_DASH_SCOPE_HINT", "Click to show only %s.", name)
    end,
    -- For a row that can also be forgotten, and the two presses of its menu.
    scopeForgetHint = function(name)
        return BBB.FormatLabel("UI_DASH_SCOPE_FORGET_HINT",
            "Click to show only %s, right-click to forget.", name)
    end,
    forget = function() return label("UI_DASH_FORGET", "Forget") end,
    forgetAgain = function() return label("UI_DASH_FORGET_AGAIN", "Press again to forget") end,
    off = function() return label("UI_DASH_STATUS_OFF", "Switched off") end,
    notConnected = function() return label("UI_DASH_STATUS_NO_APP", "Not connected") end,
    -- No desktop app has ever written to this install, which is not a fault, so it does not say
    -- "Not connected".
    standalone = function() return label("UI_DASH_STATUS_STANDALONE", "Not in use") end,
    -- The app has written to this install; nothing says that it is running now.
    connected = function() return label("UI_DASH_STATUS_APP_ON", "Set up") end,
    -- When the game does not name the realm or character: the warning row, its hover, and why there
    -- are no prices.
    identityRealm = function() return label("UI_DASH_STATUS_IDENTITY_REALM", "Realm") end,
    identityCharacter = function()
        return label("UI_DASH_STATUS_IDENTITY_CHARACTER", "Character")
    end,
    identityUnreadable = function()
        return label("UI_DASH_STATUS_IDENTITY_UNREADABLE", "Unreadable")
    end,
    identityUnconfirmed = function()
        return label("UI_DASH_STATUS_IDENTITY_UNCONFIRMED", "Unconfirmed")
    end,
    identityPartly = function() return label("UI_DASH_STATUS_IDENTITY_PARTLY", "Partly read") end,
    identityMissing = function() return label("UI_DASH_IDENTITY_TIP_MISSING", "Unreadable") end,
    identitySince = function() return label("UI_DASH_IDENTITY_TIP_SINCE", "Since") end,
    pricesIdentity = function() return label("UI_DASH_STATUS_REALM_UNKNOWN", "Realm unknown") end,
    pricesIdentityPartly = function()
        return label("UI_DASH_STATUS_CHARACTER_PARTLY", "Character partly read")
    end,
    valueIdentity = function()
        return label("UI_DASH_VALUE_IDENTITY", "No prices: realm not read yet")
    end,
    valueIdentityPartly = function()
        return label("UI_DASH_VALUE_IDENTITY_PARTLY", "No prices: character details not read yet")
    end,
    taskExpired = function()
        return label("UI_DASH_STATUS_TASKS_EXPIRED", "Task list expired")
    end,
    charsTitle = function() return label("UI_DASH_CHARS_TITLE", "Characters") end,
    colCharacter = function() return label("UI_DASH_COL_CHARACTER", "Character") end,
    colGold = function() return label("UI_DASH_GOLD", "Gold") end,
    colMail = function() return label("UI_DASH_COL_MAIL", "Mail") end,
    colItems = function() return label("UI_DASH_COL_ITEMS", "Items") end,
    colSeen = function() return label("UI_DASH_COL_SEEN", "Last seen") end,
    total = function() return label("UI_DASH_CHARS_TOTAL", "Total") end,
    colWhen = function() return UI.ColumnLabel("WHEN") end,
    colItem = function() return UI.ColumnLabel("ITEM") end,
    colKind = function() return UI.ColumnLabel("KIND") end,
    colQty = function() return UI.ColumnLabel("QTY") end,
    colNet = function() return label("UI_LEDGER_COL_NET", "Net") end,
    colWorth = function() return label("UI_HOLDINGS_COL_WORTH", "Worth") end,
    -- Heads the count column where a row carries both counts ("2 / 1,005").
    colSoldBought = function() return label("UI_DASH_COL_SOLD_BOUGHT", "Sold / bought") end,
    -- The first steps, shown while the account has nothing recorded yet.
    startTitle = function() return label("UI_DASH_START_TITLE", "Start here") end,
    startScanOpens = function()
        return label("UI_DASH_START_SCAN_OPENS",
            "Visit an auctioneer: the house is scanned when it opens, and tooltips then show"
            .. " prices.")
    end,
    startScanPress = function()
        return label("UI_DASH_START_SCAN_PRESS",
            "Visit an auctioneer and press Scan now: tooltips then show prices.")
    end,
    -- For an install the desktop app fills.
    startHover = function()
        return label("UI_DASH_START_HOVER",
            "Hover over any item: its tooltip shows the price the desktop app delivered.")
    end,
    startHoverLater = function()
        return label("UI_DASH_START_HOVER_LATER",
            "Once the desktop app delivers prices, hover over any item to see its price.")
    end,
    startVisit = function()
        return label("UI_DASH_START_VISIT",
            "Visit an auctioneer to count the auctions you have listed.")
    end,
    startVisitOff = function()
        return label("UI_DASH_START_VISIT_OFF",
            "Visit an auctioneer to count your auctions. Prices are switched off in the addon.")
    end,
    startVisitNoPool = function()
        return label("UI_DASH_START_VISIT_NO_POOL",
            "Visit an auctioneer to count your auctions. This realm has no market prices.")
    end,
    startLists = function()
        return label("UI_DASH_START_LISTS", "Make a shopping list of the items you want to buy.")
    end,
    startRules = function()
        return label("UI_DASH_START_RULES",
            "Set warehouse rules for what stays in your bags and what goes to the bank.")
    end,
    startSell = function()
        return label("UI_DASH_START_SELL",
            "Price your bag items anywhere, then post them at the auction house.")
    end,
    partBags = function() return label("UI_DASH_PART_BAGS", "Bags") end,
    partBank = function() return label("UI_DASH_PART_BANK", "Bank") end,
    partAuctions = function() return label("UI_DASH_PART_AUCTIONS", "Auctions") end,
    partMail = function() return label("UI_DASH_PART_MAIL", "Mailbox") end,
    partUnread = function() return label("UI_DASH_PART_UNREAD", "Not read yet") end,
    -- Where the change came from (GoldSources.lua), by its ids; the auctions' word is partAuctions.
    source_merchants = function() return label("UI_DASH_SOURCE_MERCHANTS", "Merchants") end,
    source_quests = function() return label("UI_DASH_SOURCE_QUESTS", "Quests and loot") end,
    source_mail = function() return label("UI_DASH_SOURCE_MAIL", "Mail and trade") end,
    source_other = function() return label("UI_DASH_SOURCE_OTHER", "Other") end,
    topHoldings = function() return label("UI_DASH_VALUE_TOP", "Largest holdings") end,
    -- Stands in for an item name the client has not cached and the ledger did not keep. Written as
    -- the Ledger writes it (`UI_LEDGER_ITEM_FALLBACK`), since both show the same item.
    itemFallback = function(id) return BBB.FormatLabel("UI_DASH_ITEM_FALLBACK", "Item %d", id) end,
    dash = function() return "—" end,
}

-- `of`, where larger, is how many characters there are beside the `n` a total sums.
local function charsText(n, of)
    if type(of) == "number" and of > n then
        return BBB.FormatLabel("UI_DASH_KPI_CHARS_OF", "%d of %d characters", n, of)
    end
    if n == 1 then return BBB.FormatLabel("UI_DASH_KPI_CHARS_ONE", "%d character", n) end
    return BBB.FormatLabel("UI_DASH_KPI_CHARS_MANY", "%d characters", n)
end

-- The client's decimal mark. `DECIMAL_SEPERATOR` is the client's own spelling. German, Italian and
-- Brazilian Portuguese group thousands with ".", so "+1.4%" would read as fourteen there. A value
-- with a digit in it is not a mark.
local function decimalMark()
    local mark = rawget(_G, "DECIMAL_SEPERATOR")
    if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then
        mark = label("UI_DASH_DECIMAL_MARK", ".")
    end
    if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then return "." end
    return mark
end

-- One decimal, or two where one would round a real change to 0.0.
local function pctText(pct)
    local magnitude = pct < 0 and -pct or pct
    local text
    if magnitude > 0 and magnitude < 0.05 then
        text = ("%+.2f%%"):format(pct)
    else
        text = ("%+.1f%%"):format(pct)
    end
    local mark = decimalMark()
    if mark ~= "." then text = text:gsub("%.", (mark:gsub("%%", "%%%%")), 1) end
    return text
end

-- An amount inside a sentence, as words: "3g", "12g 50s", zero parts dropped. A figure on its own
-- goes through `moneyString`.
local function plainMoney(copper)
    if type(BBB.FormatMoney) ~= "function" then return nil end
    local ok, text = pcall(BBB.FormatMoney, BBB, copper)
    if not ok or type(text) ~= "string" then return nil end
    local kept = {}
    local last = nil
    for token in text:gmatch("%S+") do
        last = token
        local digits = token:match("^(%d+)")
        if digits and tonumber(digits) > 0 then
            if #kept == 0 and type(BBB.GroupDigits) == "function" then
                local grouped = BBB.GroupDigits(digits)
                if type(grouped) == "string" then token = grouped .. token:sub(#digits + 1) end
            end
            kept[#kept + 1] = token
        end
    end
    if #kept == 0 then return last end
    return table.concat(kept, " ")
end

local function mailShareText(money)
    return BBB.FormatLabel("UI_DASH_KPI_MAIL", "incl. %s in mail", money)
end

local function sinceText(pct, day)
    return BBB.FormatLabel("UI_DASH_KPI_SINCE", "%s since %s", pct, day)
end

local function sincePlainText(day)
    return BBB.FormatLabel("UI_DASH_KPI_SINCE_PLAIN", "since %s", day)
end

local function tradesText(sold, bought)
    return BBB.FormatLabel("UI_DASH_KPI_TRADES", "%d sold · %d bought", sold, bought)
end

-- The profit still stands, but leaves out this many trades that the full ledger could not store.
local function ledgerFullText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_DASH_LEDGER_FULL_ONE",
            "%d trade not recorded: the ledger is full", count)
    end
    return BBB.FormatLabel("UI_DASH_LEDGER_FULL_MANY",
        "%d trades not recorded: the ledger is full", count)
end

local function todoMoreText(n)
    return BBB.FormatLabel("UI_DASH_TODO_MORE", "… and %d more", n)
end

local function readText(age)
    return BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age)
end

local function unpricedText(n)
    return BBB.FormatLabel("UI_DASH_KPI_UNPRICED", "%d without a price", n)
end

local function notHereText(n)
    if n == 1 then
        return BBB.FormatLabel("UI_DASH_VALUE_NOT_HERE_N_ONE", "%d character not priced here", n)
    end
    return BBB.FormatLabel("UI_DASH_VALUE_NOT_HERE_N_MANY", "%d characters not priced here", n)
end

local function oldestText(age)
    return BBB.FormatLabel("UI_DASH_VALUE_OLDEST", "oldest price: %s", age)
end

-- What is missing of the gold goal, in whole gold (silver under one), and about how long that takes.
local function goalText(goal)
    if goal.left == 0 then return TEXT.goalReached() end
    local unit = goal.left >= 10000 and 10000 or goal.left >= 100 and 100 or 1
    local left = plainMoney(math.ceil(goal.left / unit) * unit)
    if left == nil then return nil end
    local text = BBB.FormatLabel("UI_DASH_GOAL_LEFT", "%s to go", left)
    if goal.seconds == nil then return text end
    local round = goal.seconds >= 86400 and 86400 or 3600
    local span = BBB.AgeSpanText(math.max(round, math.floor(goal.seconds / round + 0.5) * round))
    return span and text .. BBB.JoinSeparator() .. BBB.FormatLabel("UI_DASH_GOAL_ABOUT", "about %s", span) or text
end

local function goldItemsText(money)
    return BBB.FormatLabel("UI_DASH_GOLD_ITEMS", "Gold and items %s", money)
end

local function mixedText(age)
    return BBB.FormatLabel("UI_DASH_VALUE_MIXED", "mixed sources · oldest price: %s", age)
end

-- The same words as `/bbb characters`.
local function moreText(n)
    if n == 1 then return BBB.FormatLabel("CMD_CHAR_MORE_ONE", "… and %d more character", n) end
    return BBB.FormatLabel("CMD_CHAR_MORE_MANY", "… and %d more characters", n)
end

local function planText(deadline)
    if deadline == nil then return label("UI_DASH_SYNC_PLAN_PLAIN", "Task list active") end
    return BBB.FormatLabel("UI_DASH_SYNC_PLAN", "Task list good until %s", deadline)
end

-- The version alone: the line's name already says "Desktop app".
local function appText(version)
    return BBB.FormatLabel("UI_DASH_STATUS_APP_VERSION", "v%s", version)
end

-- The Ledger's own keys, so one kind reads the same on both pages.
local KIND_TEXT = {
    sale_invoice_observed = function() return label("UI_LEDGER_KIND_SALE", "Sold") end,
    purchase_observed = function()
        return label("UI_LEDGER_KIND_SALE_BUYER", "Bought")
    end,
    vendor_sale_observed = function() return label("UI_LEDGER_KIND_VENDOR_SALE", "Vendored") end,
    vendor_purchase_observed = function()
        return label("UI_LEDGER_KIND_VENDOR_PURCHASE", "Bought from a vendor")
    end,
    sale_invoice_recovered = function() return label("UI_LEDGER_KIND_SALE", "Sold") end,
}

local function buyerKindText() return label("UI_LEDGER_KIND_SALE_BUYER", "Bought") end

local RANGES = {
    { id = "1d", text = function() return label("UI_DASH_RANGE_1D", "1 day") end },
    { id = "3d", text = function() return label("UI_DASH_RANGE_3D", "3 days") end },
    { id = "7d", text = function() return label("UI_DASH_RANGE_7D", "7 days") end },
    { id = "30d", text = function() return label("UI_DASH_RANGE_30D", "30 days") end },
}
local RANGE_BY_ID = {}
for i = 1, #RANGES do RANGE_BY_ID[RANGES[i].id] = RANGES[i] end

-- A whole short date per month, so a translation can place the day itself.
local MONTH_DAY = {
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

-- ── Small helpers ───────────────────────────────────────────────────────────

local view = {}

-- In one table because this file is near Lua 5.1's limit of 200 locals.
local lay = {}

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, ...)
    if not ok then return false end
    return true, result
end

local function themeColor(token)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.color) ~= "function" then return nil end
    local ok, r, g, b, a = pcall(t.color, token)
    if not ok or type(r) ~= "number" then return nil end
    return r, g, b, a
end

local function stateColor(id)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.state) ~= "function" then return nil end
    local ok, d = pcall(t.state, id)
    if not ok or type(d) ~= "table" then return nil end
    return d.r, d.g, d.b, d.hex
end

local function hexOf(r, g, b)
    return ("%02x%02x%02x"):format(math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5),
        math.floor(b * 255 + 0.5))
end

local function paint(texture, r, g, b, a)
    if r == nil then return false end
    if type(texture) == "table" and type(texture.SetColorTexture) == "function" then
        return (call(texture, "SetColorTexture", r, g, b, a or 1))
    end
    call(texture, "SetTexture", WHITE_TEXTURE)
    return (call(texture, "SetVertexColor", r, g, b, a or 1))
end

local function newTexture(frame, layer)
    if type(frame) ~= "table" or type(frame.CreateTexture) ~= "function" then return nil end
    local ok, texture = pcall(frame.CreateTexture, frame, nil, layer or "ARTWORK")
    if not ok or type(texture) ~= "table" then return nil end
    call(texture, "Hide")
    return texture
end

-- Places a region from its parent's top left, and skips the client calls when nothing moved.
local function place(region, parent, x, y, w, h)
    if type(region) ~= "table" then return false end
    if region._px ~= x or region._py ~= y or region._pp ~= parent then
        region._px, region._py, region._pp = x, y, parent
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "TOPLEFT", parent, "TOPLEFT", x, -y)
    end
    if w ~= nil and region._pw ~= w then
        region._pw = w
        call(region, "SetWidth", w)
    end
    if h ~= nil and region._ph ~= h then
        region._ph = h
        call(region, "SetHeight", h)
    end
    return true
end

local function show(region, shown)
    if type(region) ~= "table" then return end
    if shown then call(region, "Show") else call(region, "Hide") end
end

local function setText(region, resolver)
    if type(region) ~= "table" then return false end
    if resolver == nil then
        if type(region.Clear) == "function" then return (pcall(region.Clear, region)) end
        return false
    end
    if type(region.SetResolver) ~= "function" then return false end
    return (pcall(region.SetResolver, region, resolver))
end

-- For text read from disk, such as a character's name or realm.
local function setUntrusted(region, text)
    if type(region) ~= "table" or type(region.SetUntrusted) ~= "function" then return false end
    return (pcall(region.SetUntrusted, region, text))
end

local function setValue(region, text)
    if text == nil then return setText(region, nil) end
    return setText(region, function() return text end)
end

-- The whole string's width: a modern client's `GetStringWidth` answers only the visible part of a
-- bounded label. With `at`, the label is first widened to `at` and left so for the caller to size.
local function textWidth(region, at)
    if at ~= nil and type(region) == "table" then
        call(region, "SetWidth", at)
        region._pw = at
    end
    if type(UI.TextWidth) == "function" then
        local ok, w = pcall(UI.TextWidth, region)
        if ok and type(w) == "number" and w == w and w >= 0 then return w end
    end
    local ok, w = call(region, "GetStringWidth")
    if not ok or type(w) ~= "number" or w ~= w or w < 0 then return 0 end
    return w
end

local function textHeight(region)
    local ok, h = call(region, "GetStringHeight")
    if not ok or type(h) ~= "number" or h ~= h or h < 0 then return 0 end
    return h
end

local function ageText(at)
    local stamp = tonumber(at)
    if stamp == nil or stamp ~= stamp or stamp <= 0 then return nil end
    if type(BBB.ScanAgeText) ~= "function" then return nil end
    local ok, text = pcall(BBB.ScanAgeText, BBB, stamp)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- ── Money ───────────────────────────────────────────────────────────────────

-- A type role's size, asked of the theme once a paint (`lay.sizes`): it reads the client's scale each
-- time, and a paint with its layouts asks for one with nearly every figure.
lay.sizes = {}

local function numberSize(token)
    token = token or "num"
    if lay.sizes[token] ~= nil then return lay.sizes[token] end
    local t, size = UI.Theme, 12
    if type(t) == "table" and type(t.fontSize) == "function" then
        local ok, answer = pcall(t.fontSize, token)
        if ok and type(answer) == "number" then size = answer end
    end
    lay.sizes[token] = size
    return size
end

function lay.freshSizes()
    for token in pairs(lay.sizes) do lay.sizes[token] = nil end
end

-- The size of an amount without its sign, every denomination kept, or nil where it cannot be
-- formatted. `tight` sets each coin against the next figure.
local function moneyString(copper, size, tight)
    if type(copper) ~= "number" or type(BBB.FormatMoneyIcons) ~= "function" then return nil end
    local magnitude = copper < 0 and -copper or copper
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, magnitude)
    if not ok or type(text) ~= "string" then return nil end
    if type(UI.CompactMoney) == "function" then
        text = UI.CompactMoney(text, size, nil, tight == true or view.moneyTight == true) or text
    end
    return text
end

-- The sign is a character as well as a colour, so it never depends on colour alone. It is added
-- here because the money formatter refuses negatives.
local function signedString(copper, size, tight)
    local text = moneyString(copper, size, tight)
    if text == nil then return nil end
    if copper == 0 then return text end
    local r, g, b = stateColor(copper > 0 and "ok" or "danger")
    local sign = copper > 0 and "+" or "-"
    if r == nil then return sign .. text end
    return "|cff" .. hexOf(r, g, b) .. sign .. "|r" .. text
end

-- A Top items row's money: a trade's net with its sign, a holding's worth with none.
function lay.topMoney(item, tight)
    if item.held then return moneyString(item.worth or 0, numberSize("num"), tight) end
    if item.unpriced then return TEXT.dash() end
    return signedString(item.net or 0, numberSize("num"), tight)
end

local function setMoney(region, copper, size)
    local text = moneyString(copper, size)
    if text == nil then return setText(region, nil) end
    return setValue(region, text)
end

local function setSigned(region, copper, size)
    local text = signedString(copper, size)
    if text == nil then return setText(region, nil) end
    return setValue(region, text)
end

-- A scale mark for the gold chart, rounded to whole gold ("1,100g"). The exact balance is in the
-- hover.
local function goldMark(copper)
    if type(BBB.FormatMoney) ~= "function" then return nil end
    local magnitude = copper < 0 and -copper or copper
    local whole = math.floor(magnitude / 10000 + 0.5) * 10000
    local ok, text = pcall(BBB.FormatMoney, BBB, whole)
    if not ok or type(text) ~= "string" then return nil end
    local gold = text:match("^(%S+)")
    if gold == nil then return nil end
    if type(BBB.GroupDigits) == "function" then gold = BBB.GroupDigits(gold) end
    if copper < 0 then gold = "-" .. gold end
    return gold
end

-- The figure cut after its gold coin, never rounded, for a tile too narrow for the exact amount.
-- The hover then shows that.
local function wholeGoldOf(text)
    if type(text) ~= "string" then return nil end
    return text:match("^(.-UI%-GoldIcon.-|t)")
end

-- Coins the size of the tables' coins, so they stand inside the line; a step smaller where only
-- that keeps the tiles in one row (`lay.kpiStrip`).
local function kpiCoinSize(face)
    local size = numberSize(face or view.kpiFace or "numLarge")
    if type(UI.CoinSize) == "function" then size = UI.CoinSize(size) end
    if view.kpiSmall then size = size * 0.8 end
    return math.floor(size + 0.5)
end

-- Coins can draw wider than their inline size. Leave room before choosing the strip's face.
function lay.coinRoom(copper, size)
    if not BBB.IS_RETAIL or type(copper) ~= "number" then return 0 end
    local amount = math.abs(copper)
    local coins = amount >= 10000 and 3 or amount >= 100 and 2 or 1
    return math.ceil(coins * (size or numberSize("num")) * ((UI.LIST_FIGURES_COIN_ROOM or 1.35) - 1))
end

local function setFigure(tile, copper, signed, size)
    if type(tile) ~= "table" then return end
    local text = nil
    if type(copper) == "number" then
        local tight = view.kpiTight
        text = signed and signedString(copper, size, tight) or moneyString(copper, size, tight)
    end
    tile.figureCopper = text and copper or nil
    tile.figureSigned = signed and true or nil
    tile.figureFull, tile.figureShort = text, wholeGoldOf(text)
    tile.shortened = false
    if text == nil then
        setText(tile.figure, TEXT.dash)
    else
        setValue(tile.figure, text)
    end
end

local function fitFigure(tile, width)
    if type(tile) ~= "table" or tile.figureFull == nil then return end
    setValue(tile.figure, tile.figureFull)
    tile.shortened = false
    if tile.figureShort ~= nil and tile.figureShort ~= tile.figureFull then
        -- Measured at twice the tile's room: at the room itself, a client that bounds the reading
        -- by the label's width never finds the figure too wide.
        local need = textWidth(tile.figure, 2 * width)
        if view.warband then need = need + lay.coinRoom(tile.figureCopper, kpiCoinSize()) end
        call(tile.figure, "SetWidth", width)
        tile.figure._pw = width
        if need > width then
            setValue(tile.figure, tile.figureShort)
            tile.shortened = true
        end
    end
end

-- The exact amount a shortened figure stands for, for the hover.
local function exactFigure(tile, size)
    if type(tile) ~= "table" or not tile.shortened or tile.figureCopper == nil then return nil end
    if tile.figureSigned then return signedString(tile.figureCopper, size) end
    return moneyString(tile.figureCopper, size)
end

-- ── Dates ───────────────────────────────────────────────────────────────────

local function formatDate(format, epoch)
    local fn = _G.date
    if type(fn) ~= "function" then return nil end
    local ok, text = pcall(fn, format, epoch)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- `utc` for a day bucket, whose index is already the local day; local time for an instant.
local function shortDate(epoch, utc)
    local prefix = utc and "!" or ""
    local month = tonumber(formatDate(prefix .. "%m", epoch))
    local day = UI.DayText and UI.DayText(epoch, prefix) or formatDate(prefix .. "%d", epoch)
    local render = month and MONTH_DAY[month]
    if render and day then return render(day) end
    return ageText(epoch)
end

local function clock(epoch)
    if UI.ClockText then return UI.ClockText(epoch) end
    return formatDate("%H:%M", epoch)
end

-- A bucket's axis label: an hour shows its clock on a one-day range and its date on a longer one.
local function bucketLabel(series, index, span)
    local seconds = series and tonumber(series.seconds) or nil
    if seconds == nil then return nil end
    local epoch = index * seconds
    if seconds < 86400 then
        if (span or 0) <= 24 then return clock(epoch) end
        return shortDate(epoch, false)
    end
    return shortDate(epoch, true)
end

local function bucketStamp(series, index)
    local seconds = series and tonumber(series.seconds) or nil
    if seconds == nil then return nil end
    local epoch = index * seconds
    if seconds < 86400 then
        local day, time = shortDate(epoch, false), clock(epoch)
        if day and time then return day .. " " .. time end
        return time or day
    end
    return shortDate(epoch, true)
end

-- The clock for today, the date for any other day.
local function whenText(at, now)
    if type(at) ~= "number" then return nil end
    if type(now) == "number" and now - at < 86400 and shortDate(at, false) == shortDate(now, false) then
        return clock(at) or shortDate(at, false)
    end
    return shortDate(at, false)
end

-- ── Building blocks ─────────────────────────────────────────────────────────

local charTooltip

local function newLabel(parent, font, color, justify, extra)
    local opts = { font = font or "body", color = color or "text.hi", justify = justify or "LEFT" }
    if type(extra) == "table" then
        for k, v in pairs(extra) do opts[k] = v end
    end
    return UI.Label(parent, opts)
end

local function newCard(parent, titleResolver)
    local card = UI.Panel(parent, { width = 200, height = 100 })
    if card == nil then return nil end
    card.title = newLabel(card, "head", "text.head", "LEFT")
    setText(card.title, titleResolver)
    place(card.title, card, PAD, PAD)
    return card
end

-- `onPress`: `frame` is one of the kit's presses, whose own hover stays.
local function hookTooltip(frame, build, onPress)
    if type(frame) ~= "table" then return end
    local how = onPress and "HookScript" or "SetScript"
    call(frame, "EnableMouse", true)
    call(frame, how, "OnEnter", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_BOTTOMRIGHT")
        local ok, shown = pcall(build, tip)
        if ok and shown and type(tip.Show) == "function" then
            pcall(tip.Show, tip)
        elseif type(tip.Hide) == "function" then
            pcall(tip.Hide, tip)
        end
    end)
    call(frame, how, "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" then return end
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            -- An owner the client keeps secret is not ours to hide.
            if ok and owner ~= nil then
                owner = BBB.PlainValue(owner)
                if owner == nil or owner ~= self then return end
            end
        end
        if type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
    end)
end

-- Tooltip lines go through `UI.TooltipLine`, so they look the same everywhere in the window: `head`
-- a subject or a section, `row` a label with its figure, `note` an age or remark. `block` indents a
-- line that belongs to the row above it.
local tips = { block = "  " }

function tips.line(tooltip, role, text, figure, indent)
    if type(text) ~= "string" then return end
    if type(UI.TooltipLine) == "function" then
        UI.TooltipLine(tooltip, role, text, figure, indent)
    elseif type(tooltip.AddLine) == "function" then
        pcall(tooltip.AddLine, tooltip, (indent and tips.block or "") .. text)
    end
end

function tips.head(tooltip, text, figure)
    local ok, lines = false, nil
    if type(tooltip.NumLines) == "function" then ok, lines = pcall(tooltip.NumLines, tooltip) end
    local first = not ok or type(lines) ~= "number" or lines == 0
    tips.line(tooltip, first and "title" or "line", text, figure)
end

function tips.row(tooltip, left, right)
    tips.line(tooltip, "pair", left, right)
end

function tips.note(tooltip, text, indent)
    tips.line(tooltip, "note", text, nil, indent ~= nil and indent ~= "")
end

function tips.gap(tooltip)
    if type(tooltip.AddLine) == "function" then pcall(tooltip.AddLine, tooltip, " ") end
end

-- What keeps every price from being looked up: "realm" where no realm is known, "character" where
-- the region or faction is not, else nil.
function tips.pricesShut(status)
    local identity = type(status) == "table" and status.identity or nil
    if type(identity) ~= "table" then return nil end
    if identity.fault == "unresolved" or identity.prices == "realm" then return "realm" end
    if identity.prices == "character" then return "character" end
    return nil
end

function tips.identity(tip)
    local status = type(view.model) == "table" and view.model.status or nil
    local identity = type(status) == "table" and status.identity or nil
    if type(identity) ~= "table" then return false end
    if type(BBB.IdentitySentence) == "function" then
        local ok, sentence = pcall(BBB.IdentitySentence, BBB, identity.fault, identity.prices)
        if ok and type(sentence) == "string" then tips.head(tip, sentence) end
    end
    if type(BBB.IdentityPartsText) == "function" then
        -- A realm the session knows is not listed as unreadable, even when it is unconfirmed.
        local unread = {}
        for _, part in ipairs(type(identity.missing) == "table" and identity.missing or {}) do
            if part ~= "realm" or identity.fault == "unresolved" or identity.prices == "realm" then
                unread[#unread + 1] = part
            end
        end
        local ok, parts = pcall(BBB.IdentityPartsText, BBB, unread)
        if ok and type(parts) == "string" and parts ~= "" then
            tips.row(tip, TEXT.identityMissing(), parts)
        end
    end
    local okNow, now = pcall(BBB.ServerNow, BBB)
    local since = whenText(identity.since, okNow and now or nil)
    if since then tips.row(tip, TEXT.identitySince(), since) end
    return true
end

function tips.identityRow(identity)
    if identity.fault == "unresolved" or identity.prices == "realm" then
        return TEXT.identityRealm, TEXT.identityUnreadable()
    end
    if identity.fault == "unconfirmed" then
        return TEXT.identityRealm, TEXT.identityUnconfirmed()
    end
    return TEXT.identityCharacter, TEXT.identityPartly()
end

-- Lays the warning's hover region over line `index` of the status card, or hides it.
function tips.placeIdentity(card, index)
    local hover = card.identityHover
    if hover == nil then return end
    local line = index and card.lines[index] or nil
    if line == nil then
        show(hover, false)
        return
    end
    call(hover, "ClearAllPoints")
    call(hover, "SetPoint", "TOPLEFT", line.name, "TOPLEFT", 0, 0)
    call(hover, "SetPoint", "BOTTOMRIGHT", line.value, "BOTTOMRIGHT", 0, 0)
    show(hover, true)
end

-- A label with the age of its reading ("Bags · 6 h ago"), or the label alone where the age is
-- unknown.
function tips.aged(name, at)
    local stamp = tonumber(at)
    if stamp == nil or stamp ~= stamp or stamp <= 0 or type(BBB.AgeSinceText) ~= "function" then
        return name
    end
    local ok, age = pcall(BBB.AgeSinceText, BBB, stamp)
    if not ok or type(age) ~= "string" or age == "" then return name end
    return name .. BBB.JoinSeparator() .. age
end

-- ── The header ──────────────────────────────────────────────────────────────

-- Whether the listed characters all share one realm (on WoW Forever, one ruleset and faction), so
-- the names need no place after them. A character of unknown place does not count as another one.
local function sharesOnePlace(chars)
    local first = nil
    for _, c in ipairs(chars or {}) do
        if first ~= nil and c.place ~= nil and c.place ~= first then return false end
        first = first or c.place
    end
    return true
end

local function listedName(c, onePlace)
    local name = tostring(c.name or c.key)
    if c.placeText and not onePlace then
        name = name .. BBB.JoinSeparator() .. tostring(c.placeText)
    end
    return name
end

-- Wherever it is: an auction house list stands on the house's own tab while that is open. A section
-- the player hid is neither opened nor acted on.
local function openSection(id)
    if type(UI.SectionReachable) == "function" and not UI.SectionReachable(id) then return false end
    return type(UI.ShowSection) == "function" and UI.ShowSection(id) == true
end

-- The charts' measures and helpers, in one table because this file is near Lua 5.1's limit of 200
-- locals.
local chart = {
    -- The most vertical lines drawn for characters joining or leaving the total, newest first.
    EVENT_MARKS = 8,
    -- The fill's height under the line on an axis that does not start at zero. Filled down to a
    -- raised floor, a small move would look like a doubling.
    BAND = 14,
    -- How near the cursor snaps to a point where a character joined or left, in plot units.
    SNAP = 6,
    -- The fill's opacity: at the top of a gradient, or flat where the client draws none.
    FILL_TOP = 0.22,
    FILL_FLAT = 0.28,
    -- In physical pixels.
    EDGE_PIXELS = 2,
    -- The well a chart or table stands in: its inset from the card's sides, the room under a
    -- table's last row so a rounded corner never cuts a stripe, and the room above each plot that
    -- its scale labels need.
    WELL_X = 4,
    WELL_FOOT = 6,
    FLOW_TOP = 4,
    GOLD_TOP = 8,
}

-- The sunken surface a chart or table stands on. What it holds is built as its child, so it draws
-- over it.
function chart.well(card)
    local well = UI.Frame(card, { material = "well", bg = "bg.well" })
    card.well = well
    return well or card
end

-- Parks an unused label at a place inside every well, so no region is left outside its frame.
function chart.park(card, region)
    return place(region, card, PAD, PAD + TITLE_H + 14)
end

-- A card with nothing to draw hides its well, which would look like an empty text field, and shows
-- its sentence instead.
function chart.bare(card, bare)
    show(card.well, not bare)
    show(card.empty, bare)
end

-- Places a bare card's sentence and answers the height the card needs, with `under` more for what
-- it keeps beneath.
function chart.sentence(card, width, under)
    local top = PAD + TITLE_H + 8
    place(card.empty, card, PAD, top, width - 2 * PAD)
    if BBB.FIRST_OPEN and view.firstRun and (card == view.gold or card == view.recent or card == view.flow) then
        local _, words = call(card.empty, "GetText")
        if not words or words == "" then return top + 4 + (under or 0) end
    end
    return top + math.max(LINE_H, math.ceil(textHeight(card.empty))) + (under or 0) + PAD
end

-- A table's caption or total band inside a card, a shade between the well and the card. In the
-- card's own shade, as the kit's list draws it, the band would vanish into the card.
function chart.band(frame, corners)
    local theme, material = UI.Theme, UI.Material
    local well, chrome = nil, nil
    if type(theme) == "table" and type(theme.material) == "function" then
        well, chrome = theme.material("well"), theme.material("chrome")
    end
    local token = type(chrome) == "table" and chrome.ground or "bg.chrome"
    if type(material) == "table" and type(material.fill) == "function" then
        local radius = type(well) == "table" and well.radius or 0
        local ok, fill = pcall(material.fill, frame, { token = token, radius = radius,
            corners = corners, lit = type(chrome) == "table" and chrome.lit or nil })
        if ok and type(fill) == "table" then return fill end
    end
    local ground = newTexture(frame, "BACKGROUND")
    call(ground, "SetAllPoints", frame)
    chart.ink(ground, token)
    show(ground, true)
    return nil
end

-- What each texture was painted from, so `chart.retint` can repaint it when a host theme changes a
-- colour while the page is open. Weak keys.
chart.inks = setmetatable({}, { __mode = "k" })

function chart.ink(texture, token, alpha)
    if type(texture) ~= "table" then return false end
    local r, g, b, a = themeColor(token)
    local entry = chart.inks[texture]
    if entry == nil then
        entry = {}
        chart.inks[texture] = entry
    end
    entry.token, entry.alpha, entry.r, entry.g, entry.b, entry.a = token, alpha, r, g, b, a
    return paint(texture, r, g, b, alpha or a)
end

-- Pinned above the scrolling page: the title, then the range and the scope field, whose list
-- `lay.buildPicker` builds.
local function buildHeader(container)
    if type(UI.SectionHeader) ~= "function" then return nil end
    local header = UI.SectionHeader(container, { titleResolver = TEXT.title })
    if header == nil then return nil end
    header.chips = {}
    if type(UI.ChipGroup) == "function" then
        local specs = {}
        for i = 1, #RANGES do specs[i] = { id = RANGES[i].id, text = RANGES[i].text } end
        -- Each control is the child of its slot, not a sibling, so the slot's box cannot count as a
        -- frame lying over it.
        header.range = UI.ChipGroup(header.slots.tabs, {
            chips = specs, selected = view.range,
            onSelect = function(id) BBB:SetDashboardRange(id) end,
        })
        if header.range ~= nil then
            for i = 1, #RANGES do
                local chip = header.range:Chip(RANGES[i].id)
                if chip ~= nil then
                    chip.rangeId = RANGES[i].id
                    chip.text = chip.caption
                    header.chips[i] = chip
                    header["range" .. i] = chip
                end
            end
            header:Mount("tabs", header.range, header.range:Width())
        end
    end
    if type(UI.Dropdown) == "function" then
        header.scope = UI.Dropdown(header.slots.actions, { dynamic = true, width = SCOPE_MIN_W,
            emptyText = TEXT.scopeAll })
    end
    if header.scope ~= nil then
        header.scope.text = header.scope.caption
        function header.scope:Toggle() return BBB:ToggleDashboardScopePicker() end
        header:Mount("actions", header.scope, SCOPE_MIN_W)
    end
    return header
end

-- ── The KPI strip ───────────────────────────────────────────────────────────

local function buildTile(surface, captionResolver)
    local tile = UI.Panel(surface, { width = 160, height = KPI_H })
    if tile == nil then return nil end
    tile.caption = newLabel(tile, "small", "text.head", "LEFT")
    setText(tile.caption, captionResolver)
    place(tile.caption, tile, PAD, 7)
    tile.figure = newLabel(tile, "numLarge", "text.hi", "LEFT")
    place(tile.figure, tile, PAD, 22)
    -- Three lines, because translated text and WoW Forever's value line can need them at a quarter
    -- of the page's width. The strip grows to the tallest.
    tile.sub = newLabel(tile, "small", "text.low", "LEFT", { wrap = true, maxLines = 3 })
    place(tile.sub, tile, PAD, KPI_SUB_Y)
    return tile
end

-- ── The gold chart ──────────────────────────────────────────────────────────

-- Physical pixels per unit of `frame`; 1 where the theme cannot say.
function chart.ratio(frame)
    local t = UI.Theme
    if type(t) == "table" and type(t.pixelRatio) == "function" then
        local ok, ratio = pcall(t.pixelRatio, frame)
        if ok and type(ratio) == "number" and ratio > 0 and ratio < math.huge then return ratio end
    end
    return 1
end

-- `units` on the nearest pixel boundary. Not `Theme.snap`, which never rounds a size to 0; an edge
-- may be there.
function chart.edge(units, ratio)
    return math.floor(units * ratio + 0.5) / ratio
end

-- Remembers what it last did, so a steady repaint costs no client call per point. Show and hide
-- these regions only through here.
function chart.shown(region, on)
    if type(region) ~= "table" or region._chartShown == on then return end
    region._chartShown = on
    call(region, on and "Show" or "Hide")
end

function chart.at(region, plot, x, y, w, h)
    if region._cx ~= x or region._cy ~= y then
        region._cx, region._cy = x, y
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "BOTTOMLEFT", plot, "BOTTOMLEFT", x, y)
    end
    if w ~= nil and h ~= nil then
        if region._cw ~= w or region._ch ~= h then
            region._cw, region._ch = w, h
            call(region, "SetSize", w, h)
        end
    elseif w ~= nil and region._cw ~= w then
        region._cw = w
        call(region, "SetWidth", w)
    elseif h ~= nil and region._ch ~= h then
        region._ch = h
        call(region, "SetHeight", h)
    end
end

-- Sets a line `pixels` physical pixels thick on `axis` ("h" or "w"), or that many units where the
-- theme has no pixel grid.
function chart.hairline(texture, pixels, axis)
    if type(texture) ~= "table" then return nil end
    local t = UI.Theme
    if type(t) == "table" and type(t.SetPixelSize) == "function" then
        local ok, size = pcall(t.SetPixelSize, texture, pixels, axis)
        if ok and type(size) == "number" then return size end
    end
    call(texture, axis == "w" and "SetWidth" or "SetHeight", pixels)
    return pixels
end

-- The area under the gold line, fading out at the bottom, or flat where the client draws no
-- gradient.
function chart.fill(column, r, g, b)
    if r == nil or type(column) ~= "table" then return false end
    -- Without the client's own snapping, a column keeps its whole number of pixels wherever the
    -- plot's origin falls.
    call(column, "SetSnapToPixelGrid", false)
    call(column, "SetTexelSnappingBias", 0)
    local create = _G.CreateColor
    if type(column.SetGradient) == "function" and type(create) == "function" then
        local okFoot, foot = pcall(create, r, g, b, 0)
        local okTop, top = pcall(create, r, g, b, chart.FILL_TOP)
        if okFoot and okTop and foot ~= nil and top ~= nil and paint(column, 1, 1, 1, 1)
            and call(column, "SetGradient", "VERTICAL", foot, top) then
            return true
        end
    end
    return paint(column, r, g, b, chart.FILL_FLAT)
end

-- One glyph of the shipped atlas, hidden, or nil where it cannot be drawn.
function chart.glyphTexture(parent, size)
    if type(UI.Glyph) ~= "function" then return nil end
    local ok, texture = pcall(UI.Glyph, parent, "check", { size = size, layer = "ARTWORK" })
    if not ok or type(texture) ~= "table" then return nil end
    call(texture, "Hide")
    return texture
end

-- The first name and how many more. Names come from disk, so they are sanitized here.
function chart.clause(names, words)
    if type(names) ~= "table" or #names == 0 or type(BBB.SafeEcho) ~= "function" then return nil end
    local first = BBB.SafeEcho(tostring(names[1]), 64)
    if type(first) ~= "string" then return nil end
    return words(first, #names - 1)
end

-- `value` picks the item value chart's words, where characters join but never leave.
function chart.eventText(event, value)
    if type(event) ~= "table" then return nil end
    local joins = chart.clause(event.joins, value and TEXT.valueJoins or TEXT.goldJoins)
    local leaves = not value and chart.clause(event.leaves, TEXT.goldLeaves) or nil
    if joins and leaves then return joins .. BBB.JoinSeparator() .. leaves end
    return joins or leaves
end

-- An item value point's flags (GoldSeries.lua's `VALUE_FLAG_*`) as words for the hover.
function chart.flagText(flag)
    flag = tonumber(flag) or 0
    local out = {}
    for _, pair in ipairs({ { BBB.VALUE_FLAG_REPRICED, TEXT.valueRepriced },
        { BBB.VALUE_FLAG_NO_BANK, TEXT.valueNoBank }, { BBB.VALUE_FLAG_NO_MAIL, TEXT.valueNoMail },
        { BBB.VALUE_FLAG_UNPRICED, TEXT.valueSomeUnpriced } }) do
        local mask = tonumber(pair[1])
        if mask and mask > 0 and math.floor(flag / mask) % 2 == 1 then out[#out + 1] = pair[2]() end
    end
    if #out == 0 then return nil end
    return table.concat(out, BBB.JoinSeparator())
end

function chart.controlHeight()
    local t = UI.Theme
    if type(t) == "table" and type(t.control) == "function" then
        local ok, h = pcall(t.control, "sm")
        if ok and type(h) == "number" and h > 0 then return h end
    end
    return 20
end

-- Whether somebody joined or left at bucket `b` and there is a balance to show. Where the last one
-- leaves there is only a gap.
function chart.heldEvent(series, b)
    local v = series.events[b] and type(series.values) == "table" and series.values[b] or nil
    return type(v) == "number" and v == v and v ~= (BBB.GOLD_SERIES_GAP or -1)
end

-- The nearest bucket within `radius` where somebody joined or left, else `index` itself.
function chart.snap(series, index, radius)
    local events = type(series) == "table" and series.events or nil
    if type(events) ~= "table" then return index end
    for d = 0, radius do
        if chart.heldEvent(series, index - d) then return index - d end
        if chart.heldEvent(series, index + d) then return index + d end
    end
    return index
end

-- Keeps the last date label and every k-th before it, with the smallest k whose measured labels do
-- not touch and fit the card's label pool. Otherwise the pool would drop the newest.
function chart.evenTicks(card, ticks, n, width)
    local count = #ticks
    local probe = card.xlabels and card.xlabels[1]
    if count < 2 or n < 1 or width <= 0 or probe == nil then return ticks end
    local colW = width / n
    local spans = {}
    for i, tick in ipairs(ticks) do
        setValue(probe, tick.text)
        local w = textWidth(probe)
        if w <= 0 or w > 80 then w = 80 end
        local lo = (tick.index + 0.5) * colW - w / 2
        if lo < 0 then lo = 0 elseif lo + w > width then lo = width - w end
        spans[i] = { lo, lo + w }
    end
    setText(probe, nil)
    for k = 1, count do
        local fits, after = true, nil
        for i = count, 1, -k do
            if after ~= nil and spans[i][2] + 8 > spans[after][1] then
                fits = false
                break
            end
            after = i
        end
        if fits and math.ceil(count / k) <= #card.xlabels then
            local kept = {}
            for i = count, 1, -k do table.insert(kept, 1, ticks[i]) end
            return kept
        end
    end
    return { ticks[count] }
end

-- Whether the plot draws a vertical line: a change after its first bucket.
function chart.ruled(series, n)
    local events = type(series) == "table" and series.events or nil
    if type(events) ~= "table" then return false end
    for i = 2, n do
        if events[i] ~= nil then return true end
    end
    return false
end

function chart.ensureLines(plot, n)
    local segments, accent = plot.segments, plot.accent
    for i = #segments + 1, n do
        local ok, line = pcall(plot.CreateLine, plot, nil, "OVERLAY")
        if not ok or type(line) ~= "table" then return #segments > 0 end
        call(line, "SetThickness", chart.EDGE_PIXELS / plot._lineRatio)
        paint(line, accent[1], accent[2], accent[3], 1)
        call(line, "Hide")
        segments[i] = line
    end
    return #segments > 0
end

-- Pools grow to what a range draws and never shrink, so a short history builds nothing it does not
-- show.
function chart.ensureGold(plot, n)
    local accent = plot.accent
    n = math.min(n, GOLD_COLUMNS)
    for i = #plot.columns + 1, n do
        local column = newTexture(plot, "ARTWORK")
        chart.fill(column, accent[1], accent[2], accent[3])
        call(column, "Hide")
        plot.columns[i] = column
    end
    if plot.segments ~= nil then
        chart.ensureLines(plot, n - 1)
        return
    end
    for i = #plot.caps + 1, n do
        local cap = newTexture(plot, "OVERLAY")
        paint(cap, accent[1], accent[2], accent[3], 1)
        chart.hairline(cap, chart.EDGE_PIXELS, "h")
        call(cap, "Hide")
        plot.caps[i] = cap
    end
    for i = #plot.risers + 1, n - 1 do
        local riser = newTexture(plot, "OVERLAY")
        paint(riser, accent[1], accent[2], accent[3], 1)
        chart.hairline(riser, chart.EDGE_PIXELS, "w")
        call(riser, "Hide")
        plot.risers[i] = riser
    end
end

-- Runs when the theme changes: repaints only what changed colour, the gold chart's pools included.
function chart.retint()
    for texture, entry in pairs(chart.inks) do
        local r, g, b, a = themeColor(entry.token)
        if r ~= nil and (r ~= entry.r or g ~= entry.g or b ~= entry.b or a ~= entry.a) then
            entry.r, entry.g, entry.b, entry.a = r, g, b, a
            paint(texture, r, g, b, entry.alpha or a)
        end
    end
    local plot = view.gold and view.gold.plot
    local accent = plot and plot.accent
    if accent == nil then return end
    local r, g, b = themeColor("accent")
    if r == nil or (r == accent[1] and g == accent[2] and b == accent[3]) then return end
    accent[1], accent[2], accent[3] = r, g, b
    for i = 1, #plot.columns do chart.fill(plot.columns[i], r, g, b) end
    for _, pool in ipairs({ plot.segments or false, plot.caps or false, plot.risers or false }) do
        if pool then
            for i = 1, #pool do paint(pool[i], r, g, b, 1) end
        end
    end
end

local function buildGoldCard(surface)
    local card = newCard(surface, TEXT.goldCard)
    if card == nil then return nil end
    -- On Retail and WoW Forever the title is a choice between the gold and the item value chart.
    if BBB.FIRST_OPEN == true and type(UI.ChipGroup) == "function" then
        card.chart = UI.ChipGroup(card, {
            chips = { { id = "gold", text = TEXT.goldCard }, { id = "value", text = TEXT.kpiValue } },
            selected = view.chartId, height = chart.controlHeight(),
            onSelect = function(id) BBB:SetDashboardChart(id) end,
        })
        if card.chart ~= nil then show(card.title, false) end
    end
    card.readout = newLabel(card, "small", "text.mid", "RIGHT")
    local body = chart.well(card)
    card.plot = UI.Frame(body, { width = 400, height = GOLD_PLOT_H })
    local plot = card.plot
    if plot == nil then return card end
    local ar, ag, ab = themeColor("accent")
    plot.grid, plot.marks, plot.columns, plot.caps = {}, {}, {}, {}
    for i = 1, GRID_LINES do
        local line = newTexture(plot, "BACKGROUND")
        chart.ink(line, "line.soft", 1)
        chart.hairline(line, 1, "h")
        plot.grid[i] = line
        local mark = newLabel(body, "small", "text.low", "RIGHT", { width = 60 })
        chart.park(card, mark)
        plot.marks[i] = mark
        card["mark" .. i] = mark
    end
    -- The top edge: line segments where the client has `CreateLine`, else a cap on each column with
    -- risers joining the steps.
    plot.accent = { ar, ag, ab }
    plot.segments = nil
    if type(plot.CreateLine) == "function" then
        plot._lineRatio = chart.ratio(plot)
        plot.segments = {}
        if not chart.ensureLines(plot, 1) then plot.segments = nil end
    end
    if plot.segments == nil then plot.risers = {} end
    plot.cursor = newTexture(plot, "OVERLAY")
    chart.ink(plot.cursor, "text.mid")
    chart.hairline(plot.cursor, 1, "w")
    plot.events = {}
    for i = 1, chart.EVENT_MARKS do
        local rule = newTexture(plot, "ARTWORK")
        chart.ink(rule, "text.low", 0.8)
        chart.hairline(rule, 1, "w")
        plot.events[i] = rule
    end
    -- Who joins or leaves the total at the hovered point.
    card.event = newLabel(card, "small", "text.mid", "RIGHT", { width = 120 })
    place(card.event, card, PAD, PAD + 2)
    card.xlabels = {}
    for i = 1, X_LABELS do
        local x = newLabel(body, "small", "text.low", "CENTER", { width = 80 })
        chart.park(card, x)
        card.xlabels[i] = x
        card["x" .. i] = x
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    -- The item value's notes can take five lines in German with large text in a narrow window. The
    -- card grows only by what it draws.
    card.noteLines = 5
    card.note = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = card.noteLines })
    card.hover = UI.Frame(card, {})
    if card.hover ~= nil then
        call(card.hover, "SetAllPoints", plot)
        call(card.hover, "EnableMouse", true)
        card.hover.chart = "gold"
    end
    return card
end

-- ── The flow chart and the top items ────────────────────────────────────────

-- A colour-vision mode can change the ok and danger colours, so every repaint compares and repaints
-- the bars only when they moved.
function chart.tintFlow(plot)
    local gr, gg, gb, okHex = stateColor("ok")
    local rr, rg, rb, dangerHex = stateColor("danger")
    if gr == nil or rr == nil then return end
    local tint = tostring(okHex) .. tostring(dangerHex)
    if plot._tint == tint then return end
    plot._tint = tint
    for i = 1, #plot.up do
        paint(plot.up[i], gr, gg, gb, 0.85)
        paint(plot.down[i], rr, rg, rb, 0.85)
    end
end

local function buildFlowCard(surface)
    local card = newCard(surface, TEXT.flowTitle)
    if card == nil then return nil end
    local body = chart.well(card)
    card.plot = UI.Frame(body, { width = 300, height = FLOW_PLOT_H })
    local plot = card.plot
    if plot ~= nil then
        plot.up, plot.down = {}, {}
        for i = 1, FLOW_BARS do
            plot.up[i] = newTexture(plot, "ARTWORK")
            plot.down[i] = newTexture(plot, "ARTWORK")
            -- Without the client's own snapping, bars of one height would draw a pixel apart where
            -- the plot's origin falls between two pixels.
            call(plot.up[i], "SetSnapToPixelGrid", false)
            call(plot.up[i], "SetTexelSnappingBias", 0)
            call(plot.down[i], "SetSnapToPixelGrid", false)
            call(plot.down[i], "SetTexelSnappingBias", 0)
        end
        chart.tintFlow(plot)
        plot.zero = newTexture(plot, "OVERLAY")
        chart.ink(plot.zero, "line.hard")
        chart.hairline(plot.zero, 1, "h")
        plot.cursor = newTexture(plot, "BACKGROUND")
        chart.ink(plot.cursor, "wash")
        call(plot.cursor, "SetBlendMode", "ADD")
    end
    card.markUp = newLabel(body, "small", "text.low", "RIGHT", { width = 44 })
    card.markDown = newLabel(body, "small", "text.low", "RIGHT", { width = 44 })
    card.markZero = newLabel(body, "small", "text.low", "RIGHT", { width = 44 })
    chart.park(card, card.markZero)
    card.xlabels = {}
    for i = 1, X_LABELS do
        local x = newLabel(body, "small", "text.low", "CENTER", { width = 80 })
        chart.park(card, x)
        card.xlabels[i] = x
        card["x" .. i] = x
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    -- `layoutFlow` places these: in three columns, or right-aligned where a figure is wider than
    -- its third.
    card.soldLabel = newLabel(card, "small", "text.mid", "LEFT")
    setText(card.soldLabel, TEXT.sold)
    card.soldValue = newLabel(card, "num", "text.hi", "LEFT")
    card.spentLabel = newLabel(card, "small", "text.mid", "LEFT")
    setText(card.spentLabel, TEXT.spent)
    card.spentValue = newLabel(card, "num", "text.hi", "LEFT")
    card.feesLabel = newLabel(card, "small", "text.mid", "LEFT")
    setText(card.feesLabel, TEXT.fees)
    card.feesValue = newLabel(card, "num", "text.hi", "LEFT")
    card.hover = UI.Frame(card, {})
    if card.hover ~= nil and plot ~= nil then
        call(card.hover, "SetAllPoints", plot)
        call(card.hover, "EnableMouse", true)
        card.hover.chart = "flow"
    end
    return card
end

local function countText(n)
    local text = tostring(math.floor(n))
    if type(BBB.GroupDigits) == "function" then
        local ok, grouped = pcall(BBB.GroupDigits, text)
        if ok and type(grouped) == "string" then text = grouped end
    end
    return text
end

-- For an item both sold and bought in the range: the hover says which count is which.
local function topRowTooltip(row)
    local sold, bought = row.soldQty or 0, row.boughtQty or 0
    -- A holding's price has an age of its own.
    local age = row.top ~= nil and row.top.held == true and lay.quoteAge(row.top.quote) or nil
    if age == nil and (sold <= 0 or bought <= 0) then return end
    local tip = _G.GameTooltip
    if type(tip) ~= "table" then return end
    local owned = false
    if type(tip.GetOwner) == "function" then
        local ok, owner = pcall(tip.GetOwner, tip)
        owned = ok and row.item ~= nil and BBB.PlainValue(owner) == row.item
    end
    if not owned then
        if type(tip.SetOwner) ~= "function" then return end
        pcall(tip.SetOwner, tip, row.item, "ANCHOR_RIGHT")
    end
    if age ~= nil then
        tips.note(tip, age)
    else
        tips.row(tip, KIND_TEXT.sale_invoice_observed(), countText(sold))
        -- The count takes vendor purchases too, so the plain word, not the auction row's.
        tips.row(tip, label("UI_LEDGER_KIND_PURCHASE", "Bought"), countText(bought))
    end
    if type(tip.Show) == "function" then pcall(tip.Show, tip) end
end

local function isPlaying(key)
    local model = view.model
    for _, c in ipairs(type(model) == "table" and model.characters or {}) do
        if c.key == key then return c.current == true end
    end
    return false
end

-- Opens the Ledger on one item over the page's range. The key must match Ledger.lua's `itemKeyOf`:
-- the name, else "i:<id>". The Ledger holds only the playing character's rows, so callers check
-- that first.
local function openLedgerOn(itemName, itemId)
    if not openSection("ledger") then return false end
    local key = itemName
    if (type(key) ~= "string" or key == "") and itemId ~= nil then key = "i:" .. tostring(itemId) end
    if key ~= nil and type(BBB.DrillLedgerItem) == "function" then
        local range = type(view.model) == "table" and view.model.range or nil
        local span = nil
        if type(range) == "table" and tonumber(range.buckets) and tonumber(range.seconds) then
            span = range.buckets * range.seconds
        end
        pcall(BBB.DrillLedgerItem, BBB, key, span)
    end
    return true
end

local function otherCharacterLine(item, key)
    if key == nil or isPlaying(key) or type(BBB.SafeEcho) ~= "function" then return end
    local name = nil
    local model = view.model
    for _, c in ipairs(type(model) == "table" and model.characters or {}) do
        if c.key == key then name = c.name or c.key end
    end
    name = name and BBB.SafeEcho(tostring(name), 64) or nil
    if type(name) ~= "string" then return end
    local tip = _G.GameTooltip
    if type(tip) ~= "table" then return end
    local owned = false
    if type(tip.GetOwner) == "function" then
        local ok, owner = pcall(tip.GetOwner, tip)
        owned = ok and item ~= nil and BBB.PlainValue(owner) == item
    end
    if not owned then
        if type(tip.SetOwner) ~= "function" then return end
        pcall(tip.SetOwner, tip, item, "ANCHOR_RIGHT")
    end
    tips.row(tip, TEXT.colCharacter(), name)
    tips.note(tip, TEXT.otherLedger(name))
    if type(tip.Show) == "function" then pcall(tip.Show, tip) end
end

-- A table's frame: the well, a caption band across its top, and the rows under it.
local band = {}

-- Answers the frame the table's rows are built on.
function band.build(card, specs)
    local body = chart.well(card)
    card.head = UI.Frame(body, { height = HEAD_H })
    local head = card.head or body
    if card.head ~= nil then
        call(head, "ClearAllPoints")
        call(head, "SetPoint", "TOPLEFT", body, "TOPLEFT", 0, 0)
        call(head, "SetPoint", "TOPRIGHT", body, "TOPRIGHT", 0, 0)
        card.headBand = chart.band(head, "top")
    end
    card.heads = {}
    for _, spec in ipairs(specs) do
        local caption = newLabel(head, "small", "text.mid", spec[3] or "LEFT")
        setText(caption, spec[2])
        card.heads[spec[1]] = caption
    end
    return body
end

-- The well spans from `y` to `bottom`, in the card's units. `shown` is false for a table without
-- rows.
function band.place(card, y, width, bottom, shown)
    place(card.well, card, chart.WELL_X, y, width - 2 * chart.WELL_X, math.max(1, bottom - y))
    show(card.head, shown)
end

local function buildTopCard(surface)
    local card = newCard(surface, TEXT.topTitle)
    if card == nil then return nil end
    local body = band.build(card, { { "item", TEXT.colItem }, { "qty", TEXT.colQty, "RIGHT" },
        { "net", TEXT.colNet, "RIGHT" } })
    card.headItem, card.headQty, card.headNet = card.heads.item, card.heads.qty, card.heads.net
    card.rows = {}
    for i = 1, TOP_ROWS do
        local row = {}
        -- Only for items the playing character traded (`played`), since the Ledger holds no one
        -- else's.
        row.item = UI.ItemCell(body, { size = 16, width = 160, height = ROW_H,
            placeholder = TEXT.itemFallback,
            onClick = function()
                local top = row.top
                if top == nil then return end
                if top.held then return lay.openHoldings() end
                if top.played then openLedgerOn(top.itemName, top.itemId) end
            end })
        if row.item ~= nil then
            call(row.item, "HookScript", "OnEnter", function(self)
                topRowTooltip(row)
                if row.top ~= nil and not row.top.played then otherCharacterLine(self, row.top.character) end
            end)
        end
        row.stripe = newTexture(body, "BACKGROUND")
        chart.ink(row.stripe, i % 2 == 0 and "bg.rowAlt" or "bg.row")
        row.qty = newLabel(body, "num", "text.mid", "RIGHT", { width = 44 })
        row.value = newLabel(body, "num", "text.hi", "RIGHT", { width = 120 })
        card.rows[i] = row
        card["item" .. i] = row.item
        card["qty" .. i] = row.qty
        card["net" .. i] = row.value
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    card.note = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    return card
end

-- ── The recent rows ─────────────────────────────────────────────────────────

local function buildRecentCard(surface)
    local card = newCard(surface, TEXT.recentTitle)
    if card == nil then return nil end
    card.open = UI.Button(card, { kind = "ghost", size = "lg", width = 96,
        onClick = function() openSection("ledger") end })
    if card.open ~= nil then
        -- In a live press's ink, where a caption a step down reads as a greyed one.
        card.open.text = newLabel(card.open, "small", BBB.FIRST_OPEN and "text.hi" or "text.mid",
            "CENTER", { width = 92 })
        call(card.open.text, "SetPoint", "CENTER", card.open, "CENTER", 0, 0)
        setText(card.open.text, TEXT.openLedger)
    end
    local body = band.build(card, { { "when", TEXT.colWhen }, { "item", TEXT.colItem },
        { "kind", TEXT.colKind }, { "qty", TEXT.colQty, "RIGHT" },
        { "amount", TEXT.colNet, "RIGHT" } })
    card.headWhen, card.headItem, card.headKind = card.heads.when, card.heads.item, card.heads.kind
    card.headQty, card.headAmount = card.heads.qty, card.heads.amount
    card.rows = {}
    for i = 1, RECENT_ROWS do
        local row = {}
        row.stripe = newTexture(body, "BACKGROUND")
        chart.ink(row.stripe, i % 2 == 0 and "bg.rowAlt" or "bg.row")
        row.when = newLabel(body, "small", "text.mid", "LEFT", { width = 72 })
        row.item = UI.ItemCell(body, { size = 16, width = 200, height = ROW_H,
            placeholder = TEXT.itemFallback,
            onClick = function()
                local entry = row.entry
                if entry == nil or not isPlaying(entry.character) then return end
                openLedgerOn(entry.itemName, entry.itemId)
            end })
        if row.item ~= nil then
            call(row.item, "HookScript", "OnEnter", function(self)
                if row.entry ~= nil then otherCharacterLine(self, row.entry.character) end
            end)
        end
        row.kind = newLabel(body, "small", "text.mid", "LEFT", { width = 90 })
        row.qty = newLabel(body, "num", "text.mid", "RIGHT", { width = 40 })
        row.amount = newLabel(body, "num", "text.hi", "RIGHT", { width = 120 })
        card.rows[i] = row
        card["when" .. i], card["item" .. i], card["kind" .. i] = row.when, row.item, row.kind
        card["qty" .. i], card["amount" .. i] = row.qty, row.amount
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    return card
end

-- ── The three status cards ──────────────────────────────────────────────────

-- `wrapValues` lets a value take two lines, for a price's source and age; the lines below move down
-- by what it drew.
local function buildLines(card, count, valueFont, wrapValues)
    card.lines = {}
    card.valueFont = valueFont or "num"
    for i = 1, count do
        local line = {
            -- A translated name can be longer than the room its value leaves, so it wraps instead
            -- of being cut.
            name = newLabel(card, "body", "text.mid", "LEFT", { wrap = true, maxLines = 2 }),
            value = newLabel(card, valueFont or "num", "text.hi", "RIGHT",
                wrapValues and { wrap = true, maxLines = 2 } or nil),
        }
        card.lines[i] = line
        card["name" .. i], card["value" .. i] = line.name, line.value
    end
    -- Four lines hold two sentences, why and what to do, at a large text size.
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 4 })
    card.foot = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
end

local function buildTodoCard(surface)
    local card = newCard(surface, TEXT.todoTitle)
    if card == nil then return nil end
    card.rows = {}
    for i = 1, TODO_ROWS do
        local row = UI.Button(card, { kind = "ghost", border = false, width = 180,
            height = ROW_H,
            onClick = function(self)
                if self.section then openSection(self.section) end
            end })
        if row ~= nil then
            row.glyph = newLabel(row, "small", "text.hi", "LEFT", { width = 14 })
            call(row.glyph, "SetPoint", "LEFT", row, "LEFT", 4, 0)
            -- The label above is the fallback where the atlas cannot draw.
            row.mark = chart.glyphTexture(row, 12)
            call(row.mark, "SetPoint", "LEFT", row, "LEFT", 4, 0)
            row.name = newLabel(row, "body", "text.mid", "LEFT")
            call(row.name, "SetPoint", "LEFT", row, "LEFT", 20, 0)
            row.count = newLabel(row, "num", "text.hi", "RIGHT", { width = 40 })
            call(row.count, "SetPoint", "RIGHT", row, "RIGHT", -4, 0)
            call(row, "Hide")
            card.rows[i] = row
            card["row" .. i] = row
        end
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 3 })
    card.foot = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    return card
end

-- ── The first steps ─────────────────────────────────────────────────────────

-- Takes the Top items card's place while the account has nothing on this page: three steps that can
-- all be done in the game.
local function buildStartCard(surface)
    local card = newCard(surface, TEXT.startTitle)
    if card == nil then return nil end
    card.steps = {}
    for i = 1, 3 do
        local step = {}
        step.number = newLabel(card, "num", "text.low", "LEFT", { width = 14 })
        setValue(step.number, tostring(i))
        step.text = newLabel(card, "body", "text.hi", "LEFT", { wrap = true, maxLines = 4 })
        -- Not sized to its own words: `lay.start` gives every button the widest one's width, so
        -- they line up.
        step.press = UI.Button(card, { kind = "secondary", size = "lg",
            onClick = function(self)
                if self.section and openSection(self.section) and self.section == "warehouse"
                    and type(BBB.SelectWarehouseTab) == "function" then
                    BBB:SelectWarehouseTab("rules")
                end
            end })
        if step.press ~= nil then call(step.press, "Hide") end
        card.steps[i] = step
        card["step" .. i] = step.text
        card["go" .. i] = step.press
    end
    call(card, "Hide")
    return card
end

-- ── The characters table ────────────────────────────────────────────────────

local function buildCharsCard(surface)
    local card = newCard(surface, TEXT.charsTitle)
    if card == nil then return nil end
    -- "Last seen" is when the character was last played or read. The parts of its item value have
    -- ages of their own, on the row's tooltip.
    local body = band.build(card, { { "name", TEXT.colCharacter }, { "gold", TEXT.colGold, "RIGHT" },
        { "mail", TEXT.colMail, "RIGHT" }, { "items", TEXT.colItems, "RIGHT" },
        { "updated", TEXT.colSeen, "RIGHT" } })
    card.headName, card.headGold, card.headMail = card.heads.name, card.heads.gold, card.heads.mail
    card.headItems, card.headUpdated = card.heads.items, card.heads.updated
    -- The total row, held to the well's bottom, so it never looks like one more character.
    card.foot = UI.Frame(body, { height = ROW_H })
    if card.foot ~= nil then
        call(card.foot, "ClearAllPoints")
        call(card.foot, "SetPoint", "BOTTOMLEFT", body, "BOTTOMLEFT", 0, 0)
        call(card.foot, "SetPoint", "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
        card.footBand = chart.band(card.foot, "bottom")
        call(card.foot, "Hide")
    end
    card.rows = {}
    for i = 1, CHAR_ROWS + 1 do
        local row = {}
        local total = i > CHAR_ROWS
        local on = card.foot
        if not total then
            row.button = UI.Button(body, { kind = "ghost", border = false, width = 200,
                height = ROW_H,
                onClick = function(self)
                    if self.scopeKey then BBB:SetDashboardScope(self.scopeKey) end
                end })
            local index = i
            hookTooltip(row.button, function(tip) return charTooltip(tip, index) end, true)
            row.stripe = newTexture(body, "BACKGROUND")
            chart.ink(row.stripe, i % 2 == 0 and "bg.rowAlt" or "bg.row")
            -- On the press, whose light would hide words that stand beneath it.
            on = row.button
        end
        on = on or body
        row.name = newLabel(on, "body", "text.hi", "LEFT")
        row.gold = newLabel(on, "num", "text.hi", "RIGHT")
        row.mail = newLabel(on, "num", "text.mid", "RIGHT")
        row.items = newLabel(on, "num", "text.hi", "RIGHT")
        row.updated = newLabel(on, "small", "text.low", "RIGHT")
        card.rows[i] = row
        card["name" .. i], card["gold" .. i], card["mail" .. i] = row.name, row.gold, row.mail
        card["items" .. i], card["updated" .. i] = row.items, row.updated
        card["pick" .. i] = row.button
    end
    card.more = newLabel(card, "small", "text.low", "LEFT")
    return card
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- Defined below. Each chart lays out its card again once its scale marks are written, because the
-- scale column is as wide as the widest mark.
local layoutGold, layoutFlow

-- In silver and copper where the range never reached one gold, or a full-height bar would be marked
-- "0g".
local function flowMark(copper)
    local magnitude = copper < 0 and -copper or copper
    if magnitude >= 10000 then return goldMark(copper) end
    local text = plainMoney(magnitude)
    if text == nil then return nil end
    return (copper < 0 and "-" or "") .. text
end

-- The time axis's labels as `{ index, text }`, `index` counted from 0. Within a day: round hours of
-- the player's clock. A longer range of hours: local midnights, by date. Days: counted back from
-- today. Without `date()`: evenly spaced.
local function timeTicks(series, n, maxLabels)
    local ticks = {}
    local seconds = series and tonumber(series.seconds) or nil
    local first = series and tonumber(series.firstBucket) or nil
    if seconds == nil or first == nil or n < 1 then return ticks end
    if seconds < 86400 then
        local function hourOf(i) return tonumber(formatDate("%H", (first + i) * seconds)) end
        if n <= 30 then
            local step = 12
            for _, candidate in ipairs({ 1, 2, 3, 4, 6, 12 }) do
                if math.ceil(n / candidate) <= maxLabels then
                    step = candidate
                    break
                end
            end
            for i = 0, n - 1 do
                local h = hourOf(i)
                if h and h % step == 0 then
                    ticks[#ticks + 1] = { index = i, text = clock((first + i) * seconds) }
                end
            end
        else
            local days = math.ceil(n / 24)
            local every = 1
            while math.ceil(days / every) > maxLabels do every = every + 1 end
            local seen = 0
            for i = 0, n - 1 do
                if hourOf(i) == 0 then
                    if seen % every == 0 then
                        ticks[#ticks + 1] = { index = i,
                            text = shortDate((first + i) * seconds, false) }
                    end
                    seen = seen + 1
                end
            end
        end
    else
        local every = 1
        while math.ceil(n / every) > maxLabels do every = every + 1 end
        for i = n - 1, 0, -every do
            table.insert(ticks, 1, { index = i, text = bucketLabel(series, first + i, n * 24) })
        end
    end
    if #ticks == 0 then
        for k = 0, maxLabels - 1 do
            local i = math.floor(k * (n - 1) / math.max(1, maxLabels - 1) + 0.5)
            ticks[#ticks + 1] = { index = i, text = bucketLabel(series, first + i, n) }
        end
    end
    return ticks
end

-- Centres each label on its bucket, pulls it inside the plot at either end, and leaves out one that
-- would touch the label before it. `ticks` replaces the round times. Answers how many were placed.
local function placeTimeLabels(card, labels, series, n, left, top, width, ticks)
    for i = 1, #labels do setText(labels[i], nil) end
    if n < 1 or width <= 0 then
        for i = 1, #labels do chart.park(card, labels[i]) end
        return 0
    end
    local colW = width / n
    ticks = ticks or timeTicks(series, n, math.max(2, math.floor(width / 90) + 1))
    local used, lastRight = 0, nil
    for _, tick in ipairs(ticks) do
        local xl = labels[used + 1]
        if xl == nil then break end
        setValue(xl, tick.text)
        local w = textWidth(xl)
        if w <= 0 or w > 80 then w = 80 end
        local center = left + (tick.index + 0.5) * colW
        local lo, hi, x, justify = center - w / 2, center + w / 2, center - 40, "CENTER"
        if lo < left then
            lo, hi, x, justify = left, left + w, left, "LEFT"
        elseif hi > left + width or center + 40 > left + width + PAD then
            -- Where the text would leave the plot, or its 80-unit box would leave the card.
            lo, hi, x, justify = left + width - w, left + width, left + width - 80, "RIGHT"
        end
        if lastRight == nil or lo >= lastRight + 8 then
            used = used + 1
            call(xl, "SetJustifyH", justify)
            place(xl, card, math.floor(x), top, 80)
            lastRight = hi
        else
            setText(xl, nil)
        end
    end
    -- The well may have shrunk, so unused labels go back inside it.
    for i = used + 1, #labels do chart.park(card, labels[i]) end
    return used
end

local function flavorScans()
    return type(BBB.GetLastScanAt) == "function"
end

local function scopeCaption(model)
    if model.scope == "all" then return nil end
    for _, c in ipairs(model.characters or {}) do
        if c.key == model.scope then return c.name end
    end
    return nil
end

local function paintHeader(model)
    local header = view.header
    if header == nil then return end
    if header.range ~= nil then pcall(header.range.Select, header.range, model.range.id, true) end
    local scope = header.scope
    if scope ~= nil then
        local name = scopeCaption(model)
        if name ~= nil then
            pcall(scope.SetUntrusted, scope, name, 64)
        else
            pcall(scope.SetWords, scope, TEXT.scopeAll)
        end
    end
    if view.now then lay.paintMeta(header, model) end
end

-- All the player owns, or nil unless both halves cover the same characters: gold counts every side,
-- goods the one these prices are for.
function lay.goldItems(model)
    local gold = type(model.gold) == "table" and model.gold or {}
    local items = type(model.items) == "table" and model.items or {}
    if items.state ~= "ok" or type(items.total) ~= "number" or type(gold.now) ~= "number"
        or items.stand ~= #(model.characters or {}) then
        return nil
    end
    return gold.now + items.total
end

-- That sum at the right of the title, its halves on the hover.
function lay.paintMeta(header, model)
    local sum = not model.firstOpen and lay.goldItems(model) or nil
    local text = sum ~= nil and goldItemsText(moneyString(sum, numberSize("small"))) or nil
    if header.metaHover == nil then
        header.metaHover = UI.Frame(header, {})
        call(header.metaHover, "SetPoint", "TOPLEFT", header.meta, "TOPLEFT", 0, 4)
        call(header.metaHover, "SetPoint", "BOTTOMRIGHT", header.meta, "BOTTOMRIGHT", 0, -4)
        hookTooltip(header.metaHover, function(tip) return lay.metaTooltip(tip) end)
    end
    show(header.metaHover, text ~= nil)
    if header._metaText == text then return end
    header._metaText = text
    header:SetMeta(text ~= nil and function() return text end or nil)
end

-- A price's source and age. The last argument asks for minutes at the finest, because the page does
-- not repaint every second.
local function quoteAge(quote)
    if type(quote) ~= "table" or type(BBB.PriceAgeText) ~= "function" then return nil end
    -- "2 m ago" on Retail and WoW Forever, which say no "updated".
    local ok, text = pcall(BBB.PriceAgeText, BBB, quote, nil, true, BBB.FIRST_OPEN == true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end
lay.quoteAge = quoteAge

-- A sum shows its oldest price's age, and says so where the prices differ in time or source, or where
-- an age has no "updated" and would read as that of the bags or the bank named above it.
local function valueAgeText(block)
    if type(block) ~= "table" then return nil end
    local age = quoteAge(block.quote)
    if age == nil then return nil end
    if block.mixed then return mixedText(age) end
    if block.spread or BBB.FIRST_OPEN == true then return oldestText(age) end
    return age
end

-- What a ledger that records nothing says instead of its figures: a zero would read as "nothing
-- traded".
local LEDGER_REASON = {
    off = TEXT.ledgerOff, unplayed = TEXT.ledgerUnplayed, unreadable = TEXT.ledgerUnreadable,
}

-- "full" is no reason to hide the figures; the profit tile adds a warning instead.
local function ledgerReason(ledger)
    if type(ledger) ~= "table" or ledger.state == "error" then return TEXT.ledgerUnreadable end
    if ledger.status == nil or ledger.status == "ok" or ledger.status == "full" then
        return nil
    end
    return LEDGER_REASON[ledger.status] or TEXT.ledgerUnreadable
end

-- Why the item value stands without a figure, in the words its state calls for. A
-- closed window says where its prices come from: the desktop app on every install it
-- delivers (the model's `delivered`), the player's own scan where that is the one
-- source and one can run (`sweeps`), as /bbb status says it; a realm with no price source at
-- all (Classic Era in China) says so instead, because a scan there opens nothing.
local function valueReason(items)
    local state = items.state
    if state == "off" then return TEXT.valueOff end
    if state == "closed" then
        local status = type(view.model) == "table" and view.model.status or nil
        if type(status) ~= "table" then status = {} end
        local shut = tips.pricesShut(status)
        if shut == "realm" then return TEXT.valueIdentity end
        if shut == "character" then return TEXT.valueIdentityPartly end
        if items.pool == false then return TEXT.valueNoPool end
        if status.delivered or not flavorScans() then return TEXT.valueClosed end
        if status.sweeps then return TEXT.valueClosedScan end
        return TEXT.valueClosedAlone
    end
    if state == "elsewhere" then return TEXT.valueNotHere end
    if state == "error" then return TEXT.unreadable end
    return TEXT.valueEmpty
end

-- The notes under the item value chart: what a point is, how long a character's value is carried,
-- what a vertical line marks, and that the data addon's prices are not kept.
function chart.valueNote(model, block, series, n)
    local lines = { TEXT.valuePricedThen() }
    local carried = type(series.carried) == "table" and next(series.carried) ~= nil
    if model.scope == "all" and (tonumber(block.characters) or 0) > 1 and carried then
        lines[1] = lines[1] .. " " .. TEXT.valueCarried()
    end
    if chart.ruled(series, n) then lines[#lines + 1] = TEXT.valueRules() end
    if block.dataPriced then lines[#lines + 1] = TEXT.valueNotKept() end
    return table.concat(lines, "\n")
end

-- Why the item value chart is empty. Nil for a history that has not moved yet, as on the gold card.
function chart.valueEmpty(model, block)
    if block.state ~= "ok" then
        local items = type(model.items) == "table" and model.items or { state = block.state }
        return valueReason(items)()
    end
    if block.dataPriced then return TEXT.valueNotKept() end
    if block.unmoved == true then return nil end
    return TEXT.valueNoHistory()
end

-- A tile's sub line in clauses: joined where they all fit, else one a line (`subline.fit`). A
-- single wrapping label would break anywhere, such as "3 d" on one line and "0 h ago" on the next.
local subline = {}

-- `halves`: for a clause without a colon, the two lines it may break into. `spare`: the tile's hover says
-- every clause, so the last ones may go where there is no room.
function subline.set(tile, clauses, halves, spare)
    tile.clauses = (type(clauses) == "table" and #clauses > 0) and clauses or nil
    tile.halves = tile.clauses and halves or nil
    tile.spare = spare == true
    if tile.clauses == nil then
        setText(tile.sub, nil)
    else
        setValue(tile.sub, table.concat(tile.clauses, BBB.JoinSeparator()))
    end
end

-- One sentence, or a name from disk, with nothing to fit.
function subline.text(tile, resolver, untrusted)
    tile.clauses, tile.halves = nil, nil
    if untrusted ~= nil then setUntrusted(tile.sub, untrusted) else setText(tile.sub, resolver) end
end

-- Where a clause too long for one line may break, in order: after its colon, at the caller's
-- halves, at its last separator, which joins a price's source to its age.
function subline.breaks(tile, i, clause)
    local out = {}
    local at = clause:find(": ", 1, true)
    if at ~= nil then out[#out + 1] = { clause:sub(1, at), clause:sub(at + 2) } end
    local halves = type(tile.halves) == "table" and tile.halves[i] or nil
    if type(halves) == "table" then out[#out + 1] = halves end
    local sep = BBB.JoinSeparator()
    local dot, from = nil, 1
    while true do
        local found = clause:find(sep, from, true)
        if found == nil then break end
        dot, from = found, found + 1
    end
    if dot ~= nil and dot > 1 then
        out[#out + 1] = { clause:sub(1, dot - 1), clause:sub(dot + #sep) }
    end
    return out
end

function subline.fit(tile, width)
    local clauses = tile and tile.clauses
    if clauses == nil then return end
    local joined = table.concat(clauses, BBB.JoinSeparator())
    setValue(tile.sub, joined)
    -- Measured as a single line, then given its real width back.
    local need = textWidth(tile.sub, 4 * width)
    call(tile.sub, "SetWidth", width)
    tile.sub._pw = width
    if need <= width then return end
    -- A clause that is still too long breaks at the first place where both halves fit.
    local lines = {}
    for i = 1, #clauses do
        local clause = clauses[i]
        setValue(tile.sub, clause)
        if textWidth(tile.sub, 4 * width) > width then
            for _, pair in ipairs(subline.breaks(tile, i, clause)) do
                local head, tail = pair[1], pair[2]
                if type(head) == "string" and type(tail) == "string" and head ~= ""
                    and tail ~= "" then
                    setValue(tile.sub, head)
                    local headW = textWidth(tile.sub, 4 * width)
                    setValue(tile.sub, tail)
                    if headW <= width and textWidth(tile.sub, 4 * width) <= width then
                        clause = head .. "\n" .. tail
                        break
                    end
                end
            end
        end
        lines[i] = clause
    end
    call(tile.sub, "SetWidth", width)
    tile.sub._pw = width
    setValue(tile.sub, table.concat(lines, "\n"))
    -- Where that would take more than the label's three lines, as in German or Russian, the joined
    -- line stands, since it packs tighter.
    local okLine, lineH = call(tile.sub, "GetLineHeight")
    if not okLine or type(lineH) ~= "number" or lineH <= 0 then lineH = 13 end
    for count = #clauses, tile.spare and 1 or #clauses, -1 do
        if textHeight(tile.sub) <= 3 * lineH + 0.5 then return end
        setValue(tile.sub, table.concat(clauses, BBB.JoinSeparator(), 1, count))
    end
end

local function paintKpis(model)
    local tiles = view.tiles
    if tiles == nil then return end
    local gold = type(model.gold) == "table" and model.gold or {}
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local items = type(model.items) == "table" and model.items or {}
    view.warband = gold.warband ~= nil or items.regional == true
    local big = kpiCoinSize()

    if tiles.gold then
        setFigure(tiles.gold, gold.now, false, big)
        -- The figure includes gold in the mailbox, which the Characters table shows apart, so the
        -- tile says how much.
        local mail = gold.state ~= "error" and tonumber(gold.mail) or 0
        local mailText = mail > 0 and plainMoney(mail) or nil
        local share = mailText and mailShareText(mailText) or nil
        if gold.state == "error" then
            subline.text(tiles.gold, TEXT.unreadable)
        elseif model.scope == "all" then
            -- A character whose balance was never read is in the table but not in the total.
            local listed = #(model.characters or {})
            local summed = type(gold.now) == "number" and tonumber(gold.characters) or listed
            local clauses = { charsText(summed, listed), share }
            if gold.warband then clauses[#clauses + 1] = label("WAREHOUSE_WARBAND", "Warband bank") end
            if type(model.goal) == "table" then clauses[#clauses + 1] = goalText(model.goal) end
            subline.set(tiles.gold, clauses)
        else
            -- The name comes from disk: beside the mail share it must be escaped here, so no pipe
            -- in it opens a colour or link code.
            local name = scopeCaption(model)
            if name and share and type(BBB.SafeEcho) == "function" then
                subline.set(tiles.gold, { BBB.SafeEcho(name, 64), share })
            elseif name then
                subline.text(tiles.gold, nil, name)
            else
                subline.set(tiles.gold, { share })
            end
        end
    end
    if tiles.change then
        if type(gold.change) == "number" then
            setFigure(tiles.change, gold.change, true, big)
            local day = gold.startBucket and bucketStamp(gold.series, gold.startBucket) or nil
            if day and type(gold.pct) == "number" then
                -- Where it folds, it breaks before the date, not inside it.
                local pct = pctText(gold.pct)
                subline.set(tiles.change, { sinceText(pct, day) }, { { pct, sincePlainText(day) } })
            elseif day then
                subline.set(tiles.change, { sincePlainText(day) })
            else
                subline.set(tiles.change, nil)
            end
        else
            setFigure(tiles.change, nil)
            -- Empty because every balance is too old, not for want of history.
            local coverage = type(gold.coverage) == "table" and gold.coverage or {}
            local days = (tonumber(coverage.dropped) or 0) > 0 and tonumber(coverage.days) or nil
            if gold.state == "error" then
                subline.text(tiles.change, TEXT.unreadable)
            elseif days ~= nil then
                subline.text(tiles.change, function() return TEXT.pastHorizon(days) end)
            else
                subline.text(tiles.change, TEXT.noHistory)
            end
        end
    end
    -- Sales less purchases and fees; gold mailed away is neither.
    if tiles.profit then
        local reason = ledgerReason(ledger)
        if reason == nil and type(ledger.net) == "number" then
            setFigure(tiles.profit, ledger.net, true, big)
            local clauses = { tradesText(ledger.soldCount or 0, ledger.boughtCount or 0) }
            -- A full ledger says how many trades the figure leaves out.
            local refused = ledger.status == "full" and tonumber(ledger.refused) or nil
            clauses[2] = (refused ~= nil and refused > 0) and ledgerFullText(refused)
                or TEXT.ledgerNearlyFull(ledger.nearFull)
            subline.set(tiles.profit, clauses)
        else
            setFigure(tiles.profit, nil)
            subline.text(tiles.profit, reason)
        end
    end
    -- The source and age come first. Characters that cannot be priced here are on the hover
    -- (`valueTooltip`).
    if tiles.value then
        if items.state == "ok" and type(items.total) == "number" then
            setFigure(tiles.value, items.total, false, big)
            local parts = {}
            if view.now then
                -- Its oldest price, then who or what of the characters it sums was never read.
                local age = quoteAge(items.quote)
                if age then parts[1] = oldestText(age) end
                parts[#parts + 1] = lay.unreadText(items)
            else
                parts[1] = valueAgeText(items)
            end
            local unpriced = tonumber(items.unpriced) or 0
            if unpriced > 0 then parts[#parts + 1] = unpricedText(unpriced) end
            subline.set(tiles.value, parts, nil, view.now)
        else
            setFigure(tiles.value, nil)
            subline.text(tiles.value, valueReason(items))
        end
    end
end

-- 1, 2 or 5 times a power of ten, at least one gold.
local function niceStep(span, parts)
    local raw = span / parts
    if raw < 10000 then return 10000 end
    local magnitude = 10 ^ math.floor(math.log10(raw))
    local lead = raw / magnitude
    local step
    if lead <= 1 then step = 1 elseif lead <= 2 then step = 2 elseif lead <= 5 then step = 5 else step = 10 end
    return step * magnitude
end

-- The carry rule and who the newest point leaves out by name, or nil where the sum leans on neither.
function chart.carryText(coverage)
    local days = tonumber(coverage.days)
    if days == nil or (tonumber(coverage.carried) or 0) + (tonumber(coverage.dropped) or 0) <= 0 then
        return nil
    end
    local leftOut = chart.clause(coverage.leftOut, TEXT.goldLeftOut)
    return TEXT.goldCarried(days) .. (leftOut and " " .. leftOut or "")
end

local function paintGold(model)
    local card = view.gold
    if card == nil or card.plot == nil then return end
    -- A pointer that rests on the chart reads what is drawn there now.
    view.hover = nil
    local plot = card.plot
    local record = view.plots.gold
    record.redraws = record.redraws + 1
    local valued = view.chartId == "value" and type(model.value) == "table"
    view.goldShows = valued and "value" or "gold"
    local gold = valued and model.value or (type(model.gold) == "table" and model.gold or {})
    local series = gold.series
    local values = type(series) == "table" and series.values or {}
    local gap = BBB.GOLD_SERIES_GAP or -1
    local n = #values
    local low, high, shown = nil, nil, 0
    for i = 1, n do
        local v = values[i]
        if type(v) == "number" and v ~= gap then
            if low == nil or v < low then low = v end
            if high == nil or v > high then high = v end
        end
    end
    record.series, record.points, record.min, record.max = series, n, low, high

    local function blank()
        for i = 1, #plot.columns do chart.shown(plot.columns[i], false) end
        for i = 1, #plot.caps do chart.shown(plot.caps[i], false) end
        for i = 1, #(plot.risers or {}) do chart.shown(plot.risers[i], false) end
        for i = 1, #(plot.segments or {}) do chart.shown(plot.segments[i], false) end
        for i = 1, #plot.events do chart.shown(plot.events[i], false) end
        for i = 1, #plot.grid do
            chart.shown(plot.grid[i], false)
            setText(plot.marks[i], nil)
            chart.park(card, plot.marks[i])
        end
        for i = 1, #card.xlabels do
            setText(card.xlabels[i], nil)
            chart.park(card, card.xlabels[i])
        end
        record.shown, record.hidden, record.segmentsDrawn = 0, n, 0
        record.eventMarks, record.band, record.risers = 0, false, 0
    end

    -- A history that has not moved since it began draws nothing yet.
    local drawable = low ~= nil and gold.unmoved ~= true
    view.goldEmpty = not drawable
    -- Under the time labels, the chart's conventions where it leans on them: the carry
    -- rule and who the newest point leaves out by name (the Gold tile's hover says those on
    -- Retail and WoW Forever), then what a rule down it marks.
    local coverage = type(gold.coverage) == "table" and gold.coverage or {}
    local days, dropped = tonumber(coverage.days), tonumber(coverage.dropped) or 0
    local note = drawable and not view.now and chart.carryText(coverage) or nil
    if drawable and chart.ruled(series, n) then
        note = note and (note .. "\n" .. TEXT.goldRules()) or TEXT.goldRules()
    end
    if valued then note = drawable and chart.valueNote(model, gold, series, n) or nil end
    setValue(card.note, note)
    show(card.note, note ~= nil)
    show(plot, drawable)
    show(card.hover, drawable)
    if not drawable then
        blank()
        record.deferred = false
        -- Empty because every balance is too old, not for want of history.
        if valued then
            setValue(card.empty, chart.valueEmpty(model, gold))
        elseif low == nil and days ~= nil and dropped > 0 then
            setValue(card.empty, TEXT.goldPastHorizon(days))
        else
            setText(card.empty, nil)
        end
        chart.bare(card, true)
        if card._pw then layoutGold(card, card._pw) end
        return
    end
    setText(card.empty, nil)
    chart.bare(card, false)

    -- Whole-gold marks, with a little room above and below so the line never runs along the frame.
    local span = high - low
    if span <= 0 then span = math.max(high * 0.1, 10000) end
    -- The step must let all marks fit the gridline pool, so the top mark stands on the plot's top
    -- edge.
    local step = niceStep(span, GRID_LINES - 2)
    local floor, ceiling
    for _ = 1, 8 do
        floor = math.floor((low - span * 0.05) / step) * step
        if floor < 0 and low >= 0 then floor = 0 end
        ceiling = math.ceil((high + span * 0.05) / step) * step
        if ceiling <= floor then ceiling = floor + step end
        if (ceiling - floor) / step + 1 <= GRID_LINES then break end
        step = niceStep(step * 1.01 * (GRID_LINES - 2), GRID_LINES - 2)
    end
    record.axisMin, record.axisMax, record.step = floor, ceiling, step

    -- Marks before geometry: the axis column is as wide as its widest mark, and the plot takes what
    -- is left.
    local marks = 0
    local v = floor
    while marks < GRID_LINES and v <= ceiling + 0.5 do
        marks = marks + 1
        setValue(plot.marks[marks], goldMark(v))
        v = v + step
    end
    for i = marks + 1, GRID_LINES do
        chart.shown(plot.grid[i], false)
        setText(plot.marks[i], nil)
        chart.park(card, plot.marks[i])
    end
    if card._pw then layoutGold(card, card._pw) end
    local width = plot._pw or 0
    local height = plot._ph or GOLD_PLOT_H
    record.width, record.height = width, height
    if width <= 0 then
        blank()
        record.deferred = true
        return
    end
    record.deferred = false
    local scale = height / (ceiling - floor)
    for i = 1, marks do
        local y = math.floor(height - (floor + (i - 1) * step - floor) * scale + 0.5)
        if y > height - 1 then y = height - 1 end
        place(plot.grid[i], plot, 0, y, width)
        chart.shown(plot.grid[i], true)
        place(plot.marks[i], card, PAD, card._plotTop + y - 7, (card._axisW or 56) - 6)
    end

    -- Each column runs from one whole pixel to the next, so neighbours meet with no seam or overlap
    -- in the translucent fill.
    chart.ensureGold(plot, n)
    local colW = width / n
    record.columnWidth = colW
    local ratio = chart.ratio(plot)
    local edgeLine = chart.EDGE_PIXELS / ratio
    record.ratio = ratio
    local tops = record.tops or {}
    record.tops = tops
    for i = 1, #plot.columns do
        local value = i <= n and values[i] or nil
        tops[i] = (type(value) == "number" and value ~= gap) and math.max(1, (value - floor) * scale)
            or nil
    end
    -- Over a raised floor the fill is a band that reaches down to the lower side of each step, so
    -- it stays unbroken under the line.
    local banded = floor > 0
    record.band = banded
    local edges = record.columnEdges or {}
    record.columnEdges = edges
    for i = 1, #plot.columns do
        local column = plot.columns[i]
        local h = tops[i]
        if h ~= nil then
            local x = chart.edge((i - 1) * colW, ratio)
            local w = ((i < n) and chart.edge(i * colW, ratio) or width) - x
            local bottom = 0
            if banded then
                local under = math.min(h, tops[i - 1] or h, tops[i + 1] or h)
                bottom = math.max(0, under - chart.BAND)
            end
            edges[i] = x
            -- A bucket with no pixel of its own is hidden: the client treats a zero width as no
            -- size and draws the texture at its file's own.
            local drawn = w > 0
            if drawn then chart.at(column, plot, x, bottom, w, h - bottom) end
            chart.shown(column, drawn)
            shown = shown + 1
            local cap = plot.caps[i]
            if cap ~= nil then
                if drawn then chart.at(cap, plot, x, math.max(0, h - edgeLine), w) end
                chart.shown(cap, drawn)
            end
        else
            chart.shown(column, false)
            if plot.caps[i] ~= nil then chart.shown(plot.caps[i], false) end
        end
    end
    for i = n + 1, #plot.caps do chart.shown(plot.caps[i], false) end
    -- A riser stands on the edge between two buckets of different balance, from the lower cap's
    -- foot to the higher cap's top.
    local risen = 0
    for i = 1, #(plot.risers or {}) do
        local riser = plot.risers[i]
        local a, b = tops[i], tops[i + 1]
        if i < n and a ~= nil and b ~= nil and math.abs(a - b) >= 1 then
            local lo, hi = math.min(a, b), math.max(a, b)
            local foot = math.max(0, lo - edgeLine)
            chart.at(riser, plot, math.max(0, edges[i + 1] - edgeLine / 2), foot, nil,
                hi - foot)
            chart.shown(riser, true)
            risen = risen + 1
        else
            chart.shown(riser, false)
        end
    end
    record.risers = risen
    local segments = plot.segments
    local drawn = 0
    if segments ~= nil then
        if plot._lineRatio ~= ratio then
            plot._lineRatio = ratio
            for i = 1, #segments do call(segments[i], "SetThickness", edgeLine) end
        end
        for i = 1, #segments do
            local a, b = tops[i], tops[i + 1]
            local line = segments[i]
            if i < n and a ~= nil and b ~= nil then
                local x0, x1 = (i - 0.5) * colW, (i + 0.5) * colW
                if line._cx ~= x0 or line._cy ~= a or line._cw ~= x1 or line._ch ~= b then
                    line._cx, line._cy, line._cw, line._ch = x0, a, x1, b
                    call(line, "SetStartPoint", "BOTTOMLEFT", plot, x0, a)
                    call(line, "SetEndPoint", "BOTTOMLEFT", plot, x1, b)
                end
                chart.shown(line, true)
                drawn = drawn + 1
            else
                chart.shown(line, false)
            end
        end
    end
    record.segmentsDrawn = drawn
    record.shown, record.hidden = shown, n - shown
    -- A vertical line where somebody joined or left, so the step is not taken for money. Newest
    -- first while the pool lasts.
    local events = type(series.events) == "table" and series.events or {}
    local marked = 0
    for i = n, 2, -1 do
        if marked >= #plot.events then break end
        if events[i] ~= nil then
            marked = marked + 1
            place(plot.events[marked], plot, chart.edge((i - 1) * colW, ratio), 0, nil, height)
            chart.shown(plot.events[marked], true)
        end
    end
    for i = marked + 1, #plot.events do chart.shown(plot.events[i], false) end
    record.eventMarks = marked

    record.labels = placeTimeLabels(card, card.xlabels, series, n, card._plotLeft,
        card._plotTop + height + 4, width)
end

local function paintFlow(model)
    local card = view.flow
    if card == nil then return end
    view.hover = nil
    local plot = card.plot
    if plot ~= nil then chart.tintFlow(plot) end
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local flow = ledger.flow
    local record = view.plots.flow
    record.redraws = record.redraws + 1
    local sales = flow and flow.sales or {}
    local spent = flow and flow.spent or {}
    local n = #sales
    local maxUp, maxDown = 0, 0
    for i = 1, n do
        if (sales[i] or 0) > maxUp then maxUp = sales[i] end
        if (spent[i] or 0) > maxDown then maxDown = spent[i] end
    end
    record.points, record.maxUp, record.maxDown = n, maxUp, maxDown
    record.series = flow
    local reason = ledgerReason(ledger)
    setSigned(card.soldValue, ledger.sales or 0, numberSize("num"))
    setSigned(card.spentValue, -(ledger.purchases or 0), numberSize("num"))
    setSigned(card.feesValue, -(ledger.fees or 0), numberSize("num"))
    if reason ~= nil or type(ledger.net) ~= "number" then
        setText(card.soldValue, TEXT.dash)
        setText(card.spentValue, TEXT.dash)
        setText(card.feesValue, TEXT.dash)
    end
    if plot == nil then return end
    -- Marks before geometry: the scale column is as wide as its wider mark.
    local drawable = reason == nil and n > 0 and (maxUp > 0 or maxDown > 0)
    setValue(card.markUp, (drawable and maxUp > 0) and flowMark(maxUp) or nil)
    setValue(card.markDown, (drawable and maxDown > 0) and flowMark(-maxDown) or nil)
    view.flowBare = not drawable
    setText(card.empty, (not drawable) and reason or nil)
    chart.bare(card, not drawable)
    show(card.hover, drawable)
    if card._pw then layoutFlow(card, card._pw) end
    local width, height = plot._pw or 0, plot._ph or FLOW_PLOT_H
    if not drawable or width <= 0 then
        for i = 1, FLOW_BARS do show(plot.up[i], false); show(plot.down[i], false) end
        show(plot.zero, false)
        setText(card.markUp, nil)
        setText(card.markDown, nil)
        setText(card.markZero, nil)
        chart.park(card, card.markZero)
        for i = 1, #card.xlabels do
            setText(card.xlabels[i], nil)
            chart.park(card, card.xlabels[i])
        end
        record.shown, record.labels = 0, 0
        record.markUp, record.markDown, record.markZero = false, false, false
        return
    end
    -- The zero line splits the plot by each direction's largest bar.
    local total = maxUp + maxDown
    local zeroY = math.floor(height * maxUp / total + 0.5)
    -- Kept off an edge, the smaller direction's bars get a scale of their own.
    local stretched = (maxUp > 0 and zeroY < 6) or (maxDown > 0 and zeroY > height - 6)
    if maxUp > 0 and zeroY < 6 then zeroY = 6 end
    if maxDown > 0 and zeroY > height - 6 then zeroY = height - 6 end
    -- The line is one physical pixel on the pixel grid. Up bars stand on it and down bars hang
    -- under it, each a whole number of pixels tall, so equal amounts draw at equal heights.
    if zeroY > height - 1 then zeroY = height - 1 end
    local ratio = chart.ratio(plot)
    local lineY = chart.edge(zeroY, ratio)
    local underLine = lineY + 1 / ratio
    local upRoom, downRoom = zeroY, height - zeroY - 1
    place(plot.zero, plot, 0, lineY, width)
    show(plot.zero, true)
    record.zeroY = zeroY
    -- Where the "0" would touch a peak's mark, the peak's gives way, so the line never reads as
    -- that amount. On a stretched scale the "0" gives way instead: the small peak's figure is the
    -- only way to read its bars.
    local markY = math.max(0, math.min(height - 12, zeroY - 6))
    local hitsUp = maxUp > 0 and markY < 13
    local hitsDown = maxDown > 0 and markY + 12 > height - 13
    local zeroGives = (hitsUp and hitsDown) or (stretched and (hitsUp or hitsDown))
    if zeroGives then
        setText(card.markZero, nil)
        chart.park(card, card.markZero)
        hitsUp, hitsDown = false, false
    else
        if hitsUp then setText(card.markUp, nil) end
        if hitsDown then setText(card.markDown, nil) end
        setValue(card.markZero, "0")
        place(card.markZero, card, PAD, (card._plotTop or 0) + markY, card._markW or 44)
    end
    record.markUp, record.markDown = maxUp > 0 and not hitsUp, maxDown > 0 and not hitsDown
    record.markZero = not zeroGives
    -- A bar is a block of the player's own clock, so the first and last can be shorter. Each is as
    -- wide as the time it holds, so the time labels fall on bar edges.
    local per = tonumber(flow.per) or 1
    local buckets = tonumber(flow.buckets) or n * per
    if buckets < 1 then buckets = n end
    local colW = width / buckets
    local first = flow.starts and flow.starts[1] or 0
    local edges = record.edges or {}
    record.edges = edges
    local shown = 0
    for i = 1, FLOW_BARS do
        local up, down = plot.up[i], plot.down[i]
        if i <= n then
            local span = (flow.spans and flow.spans[i]) or per
            local offset = (flow.starts and flow.starts[i] or (first + (i - 1) * per)) - first
            local slotW = span * colW
            -- A whole number of pixels from an edge on the grid, so equal bars draw equally wide.
            local barUnits = math.max(1, math.floor(slotW * 0.7))
            local barW = math.max(1, math.floor(barUnits * ratio + 0.5)) / ratio
            local x = chart.edge(offset * colW + (slotW - barW) / 2, ratio)
            edges[i] = edges[i] or {}
            edges[i].x, edges[i].w = offset * colW, slotW
            local s = sales[i] or 0
            if s > 0 and maxUp > 0 then
                local h = math.max(1, math.floor(math.max(1, s / maxUp * upRoom) * ratio + 0.5))
                    / ratio
                -- Rounding could push a full bar half a pixel past the plot.
                h = math.max(1 / ratio, math.min(h, math.floor(lineY * ratio) / ratio))
                call(up, "ClearAllPoints")
                call(up, "SetPoint", "TOPLEFT", plot, "TOPLEFT", x, -(lineY - h))
                call(up, "SetSize", barW, h)
                show(up, true)
                shown = shown + 1
            else
                show(up, false)
            end
            local d = spent[i] or 0
            if d > 0 and maxDown > 0 then
                local h = math.max(1, math.floor(math.max(1, d / maxDown * downRoom) * ratio + 0.5))
                    / ratio
                h = math.max(1 / ratio, math.min(h, math.floor((height - underLine) * ratio) / ratio))
                call(down, "ClearAllPoints")
                call(down, "SetPoint", "TOPLEFT", plot, "TOPLEFT", x, -underLine)
                call(down, "SetSize", barW, h)
                show(down, true)
                shown = shown + 1
            else
                show(down, false)
            end
        else
            show(up, false)
            show(down, false)
        end
    end
    record.shown = shown
    record.slot = width / n
    record.columnWidth = colW
    -- Day bars over a range of hours: each date stands under the middle of its bar. The newest is
    -- always named, an oldest part-day under twelve hours is not, and `chart.evenTicks` thins the
    -- rest. Every other range uses the round times.
    local axis = { seconds = flow.seconds, firstBucket = first }
    local seconds = tonumber(flow.seconds) or 0
    local ticks = nil
    if per * seconds >= 86400 and seconds < 86400 then
        ticks = {}
        for i = 1, n do
            local span = (flow.spans and flow.spans[i]) or per
            if span * seconds >= 43200 or i == n then
                local offset = flow.starts[i] - first
                ticks[#ticks + 1] = { index = offset + span / 2 - 0.5,
                    text = shortDate(flow.starts[i] * seconds, false) }
            end
        end
        ticks = chart.evenTicks(card, ticks, buckets, width)
    end
    record.labels = placeTimeLabels(card, card.xlabels, axis, buckets,
        card._plotLeft or 0, (card._plotTop or 0) + height + 3, width, ticks)
end

local function kindText(row)
    local recovered = row.kind == "sale_invoice_recovered"
    local text
    if (row.kind == "sale_invoice_observed" or recovered) and row.buyer then
        text = buyerKindText()
    else
        local resolver = KIND_TEXT[row.kind]
        if resolver == nil then return nil end
        local ok, said = pcall(resolver)
        if not ok then return nil end
        text = said
    end
    -- The Ledger's mark for a row rebuilt from the mail history.
    if recovered and type(text) == "string" then
        return BBB.FormatLabel("UI_LEDGER_KIND_RECOVERED", "%s*", text)
    end
    return text
end

-- The largest holdings as the Top items card lists them while the chart shows the item value they are
-- of (Retail and WoW Forever), or nil: the trades then stand as under the gold.
function lay.topHeld(model)
    if not view.now or view.chartId ~= "value" or type(model.value) ~= "table" then return nil end
    local items = type(model.items) == "table" and model.items or {}
    if items.state ~= "ok" or #(items.top or {}) == 0 then return nil end
    local out = {}
    for i, held in ipairs(items.top) do
        out[i] = { held = true, itemId = held.itemId, count = held.count, worth = held.value, quote = held.quote }
    end
    return out
end

-- With the stored name, because a sale read from its letter has no id. On Retail the quality tiers of a
-- reagent share one name, so there the words stand alone: looked up, they would find any tier.
function lay.setItem(cell, id, name)
    pcall(cell.SetItem, cell, id, nil, name, id == nil and BBB.IS_RETAIL == true)
end

local function paintTop(model)
    local card = view.top
    if card == nil then return end
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    -- Another character's rows beside "Transaction recording is off" would contradict it.
    local reason = ledgerReason(ledger)
    local held = lay.topHeld(model)
    local top = held or reason == nil and ledger.top or {}
    local shown = 0
    -- Where any row was both sold and bought, every row shows both counts ("3 / 0").
    local both = false
    for i = 1, TOP_ROWS do
        local item = top[i]
        if item ~= nil and (item.soldQty or 0) > 0 and (item.boughtQty or 0) > 0 then both = true end
    end
    for i = 1, TOP_ROWS do
        local row = card.rows[i]
        local item = top[i]
        if item ~= nil then
            shown = shown + 1
            if row.item then
                lay.setItem(row.item, item.itemId, item.itemName)
                show(row.item, true)
            end
            -- Both counts: one alone, beside a net that came from the other, would misread the row.
            local sold, bought = item.soldQty or 0, item.boughtQty or 0
            row.soldQty, row.boughtQty, row.top = sold, bought, item
            local qty = nil
            if item.held then
                qty = countText(item.count or 0)
            elseif both then
                qty = countText(sold) .. " / " .. countText(bought)
            elseif sold > 0 or bought > 0 then
                qty = countText(sold > 0 and sold or bought)
            end
            setValue(row.qty, qty)
            setValue(row.value, lay.topMoney(item))
        else
            row.soldQty, row.boughtQty, row.top = nil, nil, nil
            show(row.item, false)
            setText(row.qty, nil)
            setText(row.value, nil)
        end
    end
    view.topShown = shown
    setText(card.heads.qty, both and TEXT.colSoldBought or TEXT.colQty)
    setText(card.heads.net, held and TEXT.colWorth or TEXT.colNet)
    setText(card.empty, shown == 0 and (reason or TEXT.topNone) or nil)
    chart.bare(card, shown == 0)
    setText(card.note, (shown > 0 and not held and ledger.partial) and TEXT.topPartial or nil)
end

local function paintRecent(model)
    local card = view.recent
    if card == nil then return end
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local reason = ledgerReason(ledger)
    local rows = reason == nil and ledger.recent or {}
    local shown = 0
    if card.open ~= nil then
        show(card.open, type(UI.SectionReachable) ~= "function" or UI.SectionReachable("ledger"))
        -- The Ledger opens on the character being played, so a page that shows others names that
        -- character on the button.
        local playing = nil
        if not (model.scope ~= "all" and isPlaying(model.scope))
            and type(BBB.GetPlayerName) == "function" and type(BBB.SafeEcho) == "function" then
            local ok, name = pcall(BBB.GetPlayerName, BBB)
            playing = ok and type(name) == "string" and BBB.SafeEcho(name, 64) or nil
        end
        if type(playing) == "string" then
            setValue(card.open.text, TEXT.openLedgerPlaying(playing))
        else
            setText(card.open.text, TEXT.openLedger)
        end
    end
    for i = 1, RECENT_ROWS do
        local row = card.rows[i]
        local entry = rows[i]
        for _, region in ipairs({ row.when, row.kind, row.qty, row.amount, row.stripe }) do
            show(region, entry ~= nil)
        end
        row.entry = entry
        if entry ~= nil then
            shown = shown + 1
            setValue(row.when, whenText(entry.at, model.now))
            if row.item then
                lay.setItem(row.item, entry.itemId, entry.itemName)
                show(row.item, true)
            end
            setValue(row.kind, kindText(entry))
            setValue(row.qty, entry.qty and countText(entry.qty) or nil)
            if entry.kind == "sale_invoice_recovered" and entry.buyer then
                -- A rebuilt purchase has no price: a dash, never a zero.
                setValue(row.amount, "—")
            else
                setSigned(row.amount, entry.signedNet or 0, numberSize("num"))
            end
            show(row.stripe, true)
        else
            setText(row.when, nil)
            show(row.item, false)
            setText(row.kind, nil)
            setText(row.qty, nil)
            setText(row.amount, nil)
            show(row.stripe, false)
        end
    end
    view.recentShown = shown
    setText(card.empty, shown == 0 and reason or nil)
    chart.bare(card, shown == 0)
end

local function paintLine(card, i, nameResolver, valueText, money)
    local line = card.lines[i]
    if line == nil then return end
    setText(line.name, nameResolver)
    line.copper = money
    if money ~= nil then
        setMoney(line.value, money, numberSize("num"))
    else
        setValue(line.value, valueText)
    end
end

local function clearLines(card, from)
    for i = from, #card.lines do
        card.lines[i].copper = nil
        setText(card.lines[i].name, nil)
        setText(card.lines[i].value, nil)
    end
end

local function paintAuctions(model)
    local card = view.auctions
    if card == nil then return end
    local a = type(model.auctions) == "table" and model.auctions or {}
    if a.state == "numbers" then
        setText(card.empty, nil)
        paintLine(card, 1, TEXT.listed, tostring(a.count or 0))
        paintLine(card, 2, TEXT.asked, nil, a.asked or 0)
        paintLine(card, 3, TEXT.soldRange, tostring(a.sold or 0))
        paintLine(card, 4, TEXT.endingSoon, tostring(a.short or 0))
        local age = ageText(a.at)
        local foot = age and readText(age) or nil
        if a.partial then
            foot = (foot and (foot .. BBB.JoinSeparator()) or "") .. TEXT.auctionsPartial()
        end
        setValue(card.foot, foot)
    else
        clearLines(card, 1)
        setText(card.foot, nil)
        -- A first step that sends the player to an auctioneer says what a visit counts; a
        -- client that cannot count says so all the same.
        local pending = not view.startVisits and TEXT.auctionsPending or nil
        setText(card.empty, a.state == "client" and TEXT.auctionsClient or pending)
    end
end

local function stateGlyph(state)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.state) ~= "function" then return "-" end
    local ok, d = pcall(t.state, state)
    if not ok or type(d) ~= "table" then return "-" end
    local glyph = d.glyphText or "-"
    return "|cff" .. (d.hex or "#ffffff"):gsub("#", "") .. glyph .. "|r"
end

-- A To do row's mark, in the state's colour; the text glyph where the atlas cannot draw. `state`
-- nil clears both.
function chart.stateMark(row, state)
    local t = UI.Theme
    local d = nil
    if state ~= nil and row.mark ~= nil and type(t) == "table" and type(t.state) == "function"
        and type(t.glyph) == "function" then
        local okState, entry = pcall(t.state, state)
        if okState and type(entry) == "table" then d = entry end
    end
    if d ~= nil and (row._markState ~= state or row._markHex ~= d.hex) then
        -- The same map the sidebar's badges use.
        local name = type(UI.StateGlyphName) == "function" and UI.StateGlyphName(state) or nil
        local okCell, cell = pcall(t.glyph, name or "minus")
        local pointed = okCell and type(cell) == "table"
        if pointed and type(UI.SetGlyph) == "function" then
            pointed = UI.SetGlyph(row.mark, name or "minus")
        elseif pointed then
            call(row.mark, "SetTexCoord", cell.left, cell.right, cell.top, cell.bottom)
        end
        if pointed then
            row._markState, row._markHex = state, d.hex
            call(row.mark, "SetVertexColor", d.r, d.g, d.b, 1)
        else
            d = nil
        end
    end
    if d == nil then
        show(row.mark, false)
        row._markState, row._markHex = nil, nil
        if state == nil then return setText(row.glyph, nil) end
        return setValue(row.glyph, stateGlyph(state))
    end
    setText(row.glyph, nil)
    show(row.mark, true)
    return true
end

local function paintTodo(model)
    local card = view.todo
    if card == nil then return end
    local todo = type(model.todo) == "table" and model.todo or {}
    local rows = todo.rows or {}
    local shown = 0
    -- When more sections wait than there are rows, the last row counts the rest.
    local overflow = #rows > TODO_ROWS and (#rows - TODO_ROWS + 1) or 0
    for i = 1, TODO_ROWS do
        local row = card.rows[i]
        local item = rows[i]
        if row ~= nil then
            if overflow > 0 and i == TODO_ROWS then
                shown = shown + 1
                row.section = nil
                chart.stateMark(row, nil)
                setValue(row.name, todoMoreText(overflow))
                setText(row.count, nil)
                show(row, true)
            elseif item ~= nil then
                shown = shown + 1
                row.section = item.section
                chart.stateMark(row, item.state)
                setValue(row.name, UI.SectionLabel and UI.SectionLabel(item.section) or item.section)
                setValue(row.count, item.count and tostring(item.count) or nil)
                show(row, true)
            else
                row.section = nil
                show(row, false)
            end
        end
    end
    view.todoShown = shown
    setText(card.empty, nil)
    -- The website's task list, where this device has one.
    local plan = todo.plan or {}
    if plan.status == "active" and plan.sequence then
        local deadline = plan.expiresAt and shortDate(plan.expiresAt, false) or nil
        setValue(card.foot, planText(deadline))
    elseif plan.status == "expired" then
        setText(card.foot, TEXT.taskExpired)
    else
        setText(card.foot, nil)
    end
end

local function paintStatus(model)
    local card = view.status
    if card == nil then return end
    local status = type(model.status) == "table" and model.status or {}
    local items = type(model.items) == "table" and model.items or {}
    local prices
    if items.state == "off" or status.pricesOff then
        prices = TEXT.off()
    elseif tips.pricesShut(status) == "realm" then
        prices = TEXT.pricesIdentity()
    elseif tips.pricesShut(status) == "character" then
        prices = TEXT.pricesIdentityPartly()
    elseif items.state == "closed" then
        if items.pool == false then
            prices = TEXT.valueNoPool()
        else
            prices = TEXT.noneOpen()
        end
    else
        -- The oldest price's age, so no price on the page is older than this line says.
        prices = lay.oldestAge(items) or quoteAge(items.quote)
        -- Nothing the player holds has a price, so on Retail and WoW Forever the line shows the
        -- realm's own price state.
        if prices == nil and BBB.FIRST_OPEN == true then
            if status.priced == false then
                prices = status.noMarket and TEXT.valueNoPool() or TEXT.noneOpen()
            else
                prices = quoteAge(status.newest)
            end
        end
    end
    local i = 1
    paintLine(card, i, TEXT.prices, prices or TEXT.dash())
    i = i + 1
    if status.scanner then
        paintLine(card, i, TEXT.lastScan, ageText(status.lastScanAt) or label("STATUS_AGE_NEVER", "never"))
        i = i + 1
    end
    local app
    if status.app then
        app = appText(status.app)
    elseif status.appWritten then
        app = TEXT.connected()
    elseif status.standalone then
        app = TEXT.standalone()
    else
        app = TEXT.notConnected()
    end
    paintLine(card, i, TEXT.app, app)
    -- The older To do card says this under its rows.
    local plan = view.now and type(model.todo) == "table" and model.todo.plan or nil
    if type(plan) == "table" and plan.status == "expired" then
        i = i + 1
        paintLine(card, i, function() return UI.SectionLabel("tasks") end, TEXT.taskExpired())
    end
    -- Without a readable realm and character nothing can be uploaded: one warning line, its detail
    -- on hover.
    local identity = type(status.identity) == "table" and status.identity or nil
    if identity then
        i = i + 1
        local name, warning = tips.identityRow(identity)
        paintLine(card, i, name, BBB.PaletteText("state", "warn", "ff8000", warning))
    end
    tips.placeIdentity(card, identity and i or nil)
    clearLines(card, i + 1)
    setText(card.empty, nil)
    setText(card.foot, nil)
end

local function paintChars(model)
    local card = view.chars
    if card == nil then return end
    local chars = model.characters or {}
    local items = type(model.items) == "table" and model.items or {}
    local priced = items.state == "ok"
    local num = numberSize("num")
    local shown = 0
    local sumGold, sumMail, sumItems = 0, 0, 0
    local anyMail = false
    local onePlace = sharesOnePlace(chars)
    local bank = type(model.gold) == "table" and model.gold.warband or nil
    local bankRow = bank and math.min(#chars + 1, CHAR_ROWS)
    for i = 1, CHAR_ROWS do
        local row = card.rows[i]
        local c = chars[i]
        if i == bankRow then
            c = { name = label("WAREHOUSE_WARBAND", "Warband bank"), gold = bank.copper, at = bank.at }
        end
        row.used = c ~= nil
        show(row.name, row.used)
        row.copper = nil
        if c ~= nil then
            shown = shown + 1
            row.copper = { gold = tonumber(c.gold), mail = tonumber(c.mail),
                items = priced and tonumber(c.value) or nil }
            setUntrusted(row.name, listedName(c, onePlace))
            if type(c.gold) == "number" then setMoney(row.gold, c.gold, num) else setText(row.gold, TEXT.dash) end
            if type(c.mail) == "number" then
                setMoney(row.mail, c.mail, num)
                anyMail = true
            else
                setText(row.mail, TEXT.dash)
            end
            if priced and type(c.value) == "number" then
                setMoney(row.items, c.value, num)
            else
                setText(row.items, TEXT.dash)
            end
            -- The character being played is seen now, on every repaint, not when the model was
            -- built.
            local seen = c.seen or c.at
            if c.current and type(BBB.ServerNow) == "function" then
                local ok, now = pcall(BBB.ServerNow, BBB)
                if ok and type(now) == "number" then seen = now end
            end
            setValue(row.updated, ageText(seen))
            -- The labels are children of this button. Keep the account row visible and inert.
            if row.button then
                row.button.scopeKey = c.key
                call(row.button, "EnableMouse", c.key ~= nil)
            end
            show(row.button, true)
            show(row.stripe, true)
        else
            setText(row.name, nil)
            setText(row.gold, nil)
            setText(row.mail, nil)
            setText(row.items, nil)
            setText(row.updated, nil)
            show(row.button, false)
            show(row.stripe, false)
        end
    end
    for _, c in ipairs(chars) do
        sumGold = sumGold + (c.gold or 0)
        sumMail = sumMail + (c.mail or 0)
        if priced and type(c.value) == "number" then sumItems = sumItems + c.value end
    end
    local totalRow = card.rows[CHAR_ROWS + 1]
    if bank then sumGold = sumGold + bank.copper end
    local showTotal = #chars > 1 or (bank ~= nil and #chars > 0)
    totalRow.used = showTotal
    show(totalRow.name, showTotal)
    totalRow.copper = showTotal and { gold = sumGold, mail = anyMail and sumMail or nil,
        items = priced and sumItems or nil } or nil
    if showTotal then
        setText(totalRow.name, TEXT.total)
        setMoney(totalRow.gold, sumGold, num)
        if anyMail then setMoney(totalRow.mail, sumMail, num) else setText(totalRow.mail, TEXT.dash) end
        if priced then setMoney(totalRow.items, sumItems, num) else setText(totalRow.items, TEXT.dash) end
        setText(totalRow.updated, nil)
    else
        setText(totalRow.name, nil)
        setText(totalRow.gold, nil)
        setText(totalRow.mail, nil)
        setText(totalRow.items, nil)
        setText(totalRow.updated, nil)
    end
    show(card.foot, showTotal)
    view.charsShown, view.charsTotal = shown, showTotal
    local hidden = #chars + (bank and 1 or 0) - CHAR_ROWS
    if hidden > 0 then
        setValue(card.more, moreText(hidden))
    else
        setText(card.more, nil)
    end
end

local paintStart
do
-- Whether the page has nothing of the player's on it yet: one character on this
-- computer, a ledger that records and holds no trade, no listings read and
-- no scan. Any of them ends it. A gold history does not: the balance read at login
-- starts one seconds into the first session. A ledger that records nothing here keeps
-- its own sentence instead. The model decides it (Dashboard.lua firstOpen).
local function firstRun(model)
    return model.firstOpen == true
end

-- The steps in order. On Retail and WoW Forever `sell` replaces the last one.
local START_PLAN = {
    { scan = true },
    { text = TEXT.startLists, section = "shopping" },
    { text = TEXT.startRules, section = "warehouse" },
    sell = { text = TEXT.startSell, section = "auctioning" },
}

paintStart = function(model)
    local card = view.start
    view.firstRun = card ~= nil and firstRun(model)
    -- The first visit's own page, on Retail and WoW Forever (lay.waiting), and the gold chart on it.
    view.welcome = view.now and view.firstRun and view.status ~= nil
    view.goldStands = view.welcome and model.goldMoved == true
    view.startVisits = false
    show(card, view.firstRun)
    show(view.top, not view.firstRun)
    if not view.firstRun then return end
    local items = type(model.items) == "table" and model.items or {}
    local status = type(model.status) == "table" and model.status or {}
    -- The first step promises only what is true here. A tooltip shows a price only once one has
    -- reached the game and the player keeps prices on tooltips. A scan is named only where it is
    -- the one source of prices, and as automatic only while that setting is on.
    local pricesOff = items.state == "off" or status.pricesOff == true
    local noPool = items.pool == false or status.noMarket == true
    local first
    if pricesOff then
        first = TEXT.startVisitOff
    elseif noPool then
        first = TEXT.startVisitNoPool
    elseif status.priced == true then
        first = BBB:Preference("tooltip") == false and TEXT.startVisit or TEXT.startHover
    elseif flavorScans() and status.sweeps == true and not status.delivered then
        first = status.autoscan and TEXT.startScanOpens or TEXT.startScanPress
    elseif status.delivered or (not flavorScans() and not status.standalone) then
        first = items.state == "ok" and TEXT.startHover or TEXT.startHoverLater
    else
        first = TEXT.startVisit
    end
    -- A first step that already sends the player to an auctioneer replaces the auctions card's own
    -- sentence (`paintAuctions`).
    view.startVisits = first == TEXT.startVisit or first == TEXT.startVisitOff
        or first == TEXT.startVisitNoPool or first == TEXT.startScanOpens
        or first == TEXT.startScanPress
    for i, spec in ipairs(START_PLAN) do
        if BBB.FIRST_OPEN and i == #START_PLAN then spec = START_PLAN.sell end
        local step = card.steps[i]
        if step ~= nil then
            local words = spec.text
            if spec.scan then words = first end
            setText(step.text, words)
            local press = step.press
            local section = spec.section
            local caption = section and UI.SectionLabel and UI.SectionLabel(section) or nil
            if press ~= nil then
                if caption and type(UI.SectionReachable) == "function"
                    and not UI.SectionReachable(section) then
                    caption = nil
                end
                press.section = caption and section or nil
                if caption then pcall(press.SetWords, press, function() return UI.SectionLabel(section) end) end
                show(press, caption ~= nil)
            end
        end
    end
end
end

-- ── Layout ──────────────────────────────────────────────────────────────────

local function measuredWidth(frame)
    local ok, w = call(frame, "GetWidth")
    if not ok or type(w) ~= "number" or w ~= w or w <= 0 then return nil end
    return w
end

local function measuredHeight(frame)
    local ok, h = call(frame, "GetHeight")
    if not ok or type(h) ~= "number" or h ~= h or h <= 0 then return nil end
    return h
end

local function wellWidth()
    return view.heardWidth or measuredWidth(view.container)
end

local function wellHeight()
    return view.heardHeight or measuredHeight(view.container)
end

local function scrollbarBand()
    if view.scrollBar == nil then return 0 end
    return tonumber(UI.SCROLLBAR_WIDTH) or 12
end

local function moneyColumn()
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, w = pcall(UI.MoneyColumnWidth, view.moneyTight == true)
        if ok and type(w) == "number" and w > 0 then return w end
    end
    return 110
end

local function setScrollOffset(offset)
    local maximum = tonumber(view.scrollMax) or 0
    if maximum ~= maximum or maximum < 0 then maximum = 0 end
    local wanted = tonumber(offset) or 0
    if wanted ~= wanted or wanted < 0 then wanted = 0 end
    if wanted > maximum then wanted = maximum end
    if view.scrollOffset == wanted then return wanted end
    if view.scrollFrame ~= nil and not call(view.scrollFrame, "SetVerticalScroll", wanted) then
        return view.scrollOffset or 0
    end
    view.scrollOffset = wanted
    if view.scrollBar ~= nil and type(view.scrollBar.SetOffset) == "function" then
        pcall(view.scrollBar.SetOffset, view.scrollBar, wanted)
    end
    lay.fadeEdges()
    return wanted
end

-- Fades the page's cut edges where more of it lies that way.
function lay.fadeEdges()
    local fade = view.scrollFade
    if type(fade) ~= "table" or type(fade.Update) ~= "function" then return end
    local offset, most = view.scrollOffset or 0, tonumber(view.scrollMax) or 0
    pcall(fade.Update, fade, offset > 0, offset < most)
end

function lay.hasText(region)
    local ok, text = call(region, "GetText")
    return ok and type(text) == "string" and text ~= ""
end

-- Row height follows the player's Row height setting, read at each layout. `lay.rowText` is how far
-- words stand below the row's top; the number face stands one unit higher.
function lay.rowH()
    local t = UI.Theme
    if type(t) == "table" and type(t.row) == "function" then
        local ok, h = pcall(t.row)
        if ok and type(h) == "number" and h == h and h >= 14 and h <= 32 then
            return math.floor(h)
        end
    end
    return ROW_H
end

function lay.rowText(rowH)
    return math.max(1, math.floor((rowH - 12) / 2))
end

-- Writes the nets again, with coins `tight` or spaced. Answers whether any row has one.
function lay.topNets(card, tight)
    local any = false
    for i = 1, TOP_ROWS do
        local row = card.rows[i]
        if row.top ~= nil then
            setValue(row.value, lay.topMoney(row.top, tight))
            any = true
        end
    end
    return any
end

-- As wide as the widest net, at most `money`, because the item names need the room. Measured at
-- that limit, not at the last layout's width.
function lay.topValueW(card, money)
    local valueW, padded = 60, 0
    for i = 1, TOP_ROWS do
        local row = card.rows[i]
        local w = math.ceil(textWidth(row.value, money))
        valueW = math.max(valueW, w + 4)
        if row.top then
            padded = math.max(padded, w + lay.coinRoom(row.top.worth or row.top.net))
        end
    end
    return math.min(valueW, money), math.min(padded, money)
end

function lay.topNameNeed(card)
    local need = 0
    for i = 1, TOP_ROWS do
        local cell = card.rows[i].item
        if card.rows[i].top ~= nil and cell ~= nil and cell.text ~= nil then
            local ok, inset = call(cell, "NameInset")
            local w = ((ok and tonumber(inset)) or 0) + math.ceil(textWidth(cell.text)) + 1
            if w > need then need = w end
        end
    end
    return need
end

local function layoutTop(card, width, height)
    local inner = width - 2 * PAD
    local money = moneyColumn() + 10
    lay.topNets(card, false)
    local valueW, padded = lay.topValueW(card, money)
    -- As wide as the widest count ("200 / 1,005"), but at most a quarter of the card.
    local most = math.max(44, math.floor(inner / 4))
    local qtyW = 44
    for i = 1, TOP_ROWS do
        local w = math.ceil(textWidth(card.rows[i].qty, most)) + 4
        if w > qtyW then qtyW = w end
    end
    qtyW = math.min(qtyW, most)
    -- At a small gap "202 / 1,005" beside "+55,665g" reads as one number. Where a name or a head is
    -- short of room, the nets' coins go tight first, then the gap shrinks.
    local gap = lay.space("lg")
    local reach = math.max(0, math.ceil(textWidth(card.heads.qty, inner)) + 4 - qtyW)
    local need = math.max(lay.topNameNeed(card), 2 * reach,
        math.ceil(textWidth(card.heads.item, inner)) + reach + 5)
    if inner - valueW - qtyW - 4 - gap < need then
        if not view.moneyTight and lay.topNets(card, true) then
            valueW, padded = lay.topValueW(card, money)
        end
        gap = math.max(lay.space("sm"), math.min(gap, inner - valueW - qtyW - 4 - need))
    end
    -- Only spend the room left by the whole item names and column headings.
    valueW = math.max(valueW, math.min(padded, inner - qtyW - 4 - gap - need))
    local nameW = inner - valueW - qtyW - 4 - gap
    local headY = PAD + TITLE_H + 6
    local shownRows = view.topShown or 0
    -- The note stands under the well.
    local noteH = 0
    if lay.hasText(card.note) then
        call(card.note, "SetWidth", inner)
        card.note._pw = inner
        noteH = math.ceil(textHeight(card.note)) + 8
    end
    local wellFoot = (height or PAIR_H) - chart.WELL_X - noteH
    band.place(card, headY, width, wellFoot, shownRows > 0)
    -- A head wider than its counts reaches left over the Item head's spare room instead of widening
    -- the column.
    local headW = math.ceil(textWidth(card.heads.qty, inner)) + 4
    headW = math.min(math.max(qtyW, headW), qtyW + math.floor(nameW / 2))
    local qtyX = PAD + nameW + 4
    place(card.heads.item, card, PAD, headY + 4, nameW - (headW - qtyW) - 4)
    place(card.heads.qty, card, qtyX + qtyW - headW, headY + 4, headW)
    place(card.heads.net, card, width - PAD - valueW, headY + 4, valueW)
    local y = headY + HEAD_H
    local rowH = lay.rowH()
    local figureY = lay.rowText(rowH) - 1
    local fit = math.max(1, math.floor((wellFoot - chart.WELL_FOOT - y) / rowH))
    for i = 1, TOP_ROWS do
        local row = card.rows[i]
        local rowY = y + (i - 1) * rowH
        local visible = i <= fit and row.top ~= nil
        place(row.stripe, card, chart.WELL_X, rowY, width - 2 * chart.WELL_X, rowH)
        show(row.stripe, visible)
        if row.item then
            place(row.item, card, PAD, rowY, nameW, rowH)
            if type(row.item.SetCellWidth) == "function" then pcall(row.item.SetCellWidth, row.item, nameW) end
            show(row.item, visible)
        end
        place(row.qty, card, PAD + nameW + 4, rowY + figureY, qtyW)
        place(row.value, card, width - PAD - valueW, rowY + figureY, valueW)
        show(row.qty, visible)
        show(row.value, visible)
    end
    place(card.note, card, PAD, wellFoot + 4, inner)
    local bare = chart.sentence(card, width)
    return shownRows > 0 and PAIR_H or bare
end

layoutFlow = function(card, width)
    -- The scale column is as wide as its wider mark, from 44 units to a third of the card.
    local most = math.floor(width / 3)
    local markW = 0
    for _, mark in ipairs({ card.markUp, card.markDown }) do
        local w = textWidth(mark, most)
        if w > markW then markW = w end
    end
    markW = math.min(math.max(44, math.ceil(markW) + 2), most)
    card._markW = markW
    local inner = width - 2 * PAD
    -- The footer decides the plot's height: three columns where every word and figure fits its
    -- third, else three lines, for which the plot gives up one line. Where only the coins' room is
    -- too wide for a third, the columns are first tried at the width each needs.
    local third = math.floor(inner / 3)
    local values = { card.soldValue, card.spentValue, card.feesValue }
    local words = { card.soldLabel, card.spentLabel, card.feesLabel }
    local ledger = view.model and view.model.ledger
    local amounts = type(ledger) == "table" and { ledger.sales, ledger.purchases, ledger.fees } or {}
    local need, columns, widest, room = {}, {}, 0, inner
    for i = 1, 3 do
        need[i] = math.ceil(textWidth(values[i], inner))
        local word = math.ceil(textWidth(words[i], inner))
        widest = math.max(widest, need[i], word)
        local spare = math.max(0, inner - word - 8 - need[i] - 2)
        need[i] = need[i] + math.min(spare, lay.coinRoom(amounts[i]))
        columns[i] = math.max(need[i], word)
        room = room - columns[i]
    end
    local lines, even = widest > third - 4, math.max(columns[1], columns[2], columns[3]) <= third - 4
    if not lines and not even then lines = room < 2 * lay.space("sm") end
    local wellTop = PAD + TITLE_H + 6
    local footH = (lines and 3 or 2) * LINE_H
    local footY
    if view.flowBare then
        -- Nothing to draw: the sentence, then the figures. The hidden well stays inside the card,
        -- because idle labels are parked in it.
        local gap = lay.space("md")
        footY = chart.sentence(card, width, gap + footH) - PAD - footH
        place(card.well, card, chart.WELL_X, wellTop, width - 2 * chart.WELL_X,
            math.max(1, footY - gap / 2 - wellTop))
    else
        local plotH = lines and (FLOW_PLOT_H - LINE_H) or FLOW_PLOT_H
        -- A card made taller by its neighbour gives the room to its plot, so the figures stay at
        -- its foot.
        local spare = (card._ph or PAIR_H) - PAIR_H
        if spare > 0 then plotH = plotH + spare end
        local plotLeft = PAD + markW + 4
        local plotW = width - plotLeft - PAD
        local plotTop = wellTop + chart.FLOW_TOP
        card._plotLeft, card._plotTop = plotLeft, plotTop
        local wellFoot = plotTop + plotH + 4 + XLABEL_H + 2
        place(card.well, card, chart.WELL_X, wellTop, width - 2 * chart.WELL_X, wellFoot - wellTop)
        if card.plot then place(card.plot, card, plotLeft, plotTop, plotW, plotH) end
        place(card.markUp, card, PAD, plotTop, markW)
        place(card.markDown, card, PAD, plotTop + plotH - 12, markW)
        chart.sentence(card, width)
        footY = wellFoot + 4
    end
    for i = 1, 3 do
        if lines then
            local valueW = need[i] + 2
            call(values[i], "SetJustifyH", "RIGHT")
            place(words[i], card, PAD, footY + (i - 1) * LINE_H + 2, inner - valueW - 8)
            place(values[i], card, PAD + inner - valueW, footY + (i - 1) * LINE_H, valueW)
        else
            local x, w = PAD + (i - 1) * third, third - 4
            if not even then
                w = columns[i]
                x = PAD + (i > 1 and columns[1] or 0) + (i > 2 and columns[2] or 0)
                    + (i - 1) * math.floor(room / 2)
            end
            call(values[i], "SetJustifyH", "LEFT")
            place(words[i], card, x, footY, w)
            place(values[i], card, x, footY + LINE_H - 2, w)
        end
    end
    return view.flowBare and (footY + footH + PAD) or PAIR_H
end

layoutGold = function(card, width)
    -- The axis column is as wide as its widest mark.
    local marks = card.plot and card.plot.marks or {}
    local axisW = 0
    for i = 1, GRID_LINES do
        local w = textWidth(marks[i], width)
        if w > axisW then axisW = w end
    end
    axisW = math.max(40, math.ceil(axisW) + 8)
    card._axisW = axisW
    for i = 1, GRID_LINES do
        if marks[i] ~= nil then
            call(marks[i], "SetWidth", axisW - 6)
            marks[i]._pw = axisW - 6
        end
    end
    local plotLeft = PAD + axisW
    local plotW = width - plotLeft - PAD
    local wellTop = PAD + TITLE_H + 6
    local plotTop = wellTop + chart.GOLD_TOP
    card._plotLeft, card._plotTop = plotLeft, plotTop
    -- Answers the card's height before its note. `view.goldSpare` is room the page had left over,
    -- all given to the plot.
    local bare = chart.sentence(card, width)
    local spare = view.goldEmpty and 0 or (view.goldSpare or 0)
    local height = view.goldEmpty and bare or (GOLD_H + spare)
    place(card.well, card, chart.WELL_X, wellTop, width - 2 * chart.WELL_X,
        math.max(1, height - chart.WELL_X - wellTop))
    if card.plot then place(card.plot, card, plotLeft, plotTop, plotW, GOLD_PLOT_H + spare) end
    place(card.readout, card, width - PAD - 320, PAD + 2, 320)
    place(card.note, card, PAD, GOLD_H + spare, width - 2 * PAD)
    if card.chart ~= nil then
        place(card.chart, card, PAD, PAD + math.floor((TITLE_H - chart.controlHeight()) / 2),
            card.chart:Width())
    end
    return height
end

-- The narrowest the Kind column and the item names may get.
lay.KIND_MIN_W = 56
lay.RECENT_ITEM_MIN_W = 96

-- A column as wide as its head and its widest value, between `low` and `high`. Measured at `high`,
-- not at the last layout's width.
function lay.recentColumn(card, id, low, high)
    local w = math.ceil(textWidth(card.heads[id], high)) + 4
    for i = 1, RECENT_ROWS do
        local cell = card.rows[i][id]
        if lay.hasText(cell) then
            local need = math.ceil(textWidth(cell, high)) + 4
            if need > w then w = need end
        end
    end
    return math.min(high, math.max(low, w))
end

local function layoutRecent(card, width, height)
    local inner = width - 2 * PAD
    local amountW = moneyColumn() + 10
    -- Kind takes only what the item names can spare; the names take all that is left.
    local whenW = lay.recentColumn(card, "when", 40, 96)
    local qtyW = lay.recentColumn(card, "qty", 40, 72)
    local kindMost = math.max(lay.KIND_MIN_W,
        inner - whenW - qtyW - amountW - 16 - lay.RECENT_ITEM_MIN_W)
    local kindW = lay.recentColumn(card, "kind", lay.KIND_MIN_W, kindMost)
    local itemW = inner - whenW - kindW - qtyW - amountW - 16
    if card.open then
        -- As wide as its caption, at most half the card.
        local most = math.floor(inner / 2)
        call(card.open.text, "SetWidth", most)
        card.open.text._pw = most
        local openW = math.min(most, math.max(96, math.ceil(textWidth(card.open.text)) + 16))
        local pressH = measuredHeight(card.open) or 24
        place(card.open, card, width - PAD - openW,
            math.max(2, PAD + math.floor((TITLE_H - pressH) / 2)), openW)
        call(card.open.text, "SetWidth", openW - 8)
        card.open.text._pw = openW - 8
    end
    local headY = PAD + TITLE_H + 6
    local x = PAD
    local cols = {
        { "when", whenW }, { "item", itemW }, { "kind", kindW }, { "qty", qtyW }, { "amount", amountW },
    }
    local xs = {}
    for _, col in ipairs(cols) do
        xs[col[1]] = x
        x = x + col[2] + 4
    end
    band.place(card, headY, width, (height or 0) - chart.WELL_X, (view.recentShown or 0) > 0)
    for _, col in ipairs(cols) do
        place(card.heads[col[1]], card, xs[col[1]], headY + 4, col[2])
    end
    local y = headY + HEAD_H
    local rowH = lay.rowH()
    local textY = lay.rowText(rowH)
    for i = 1, RECENT_ROWS do
        local row = card.rows[i]
        place(row.stripe, card, chart.WELL_X, y, width - 2 * chart.WELL_X, rowH)
        place(row.when, card, xs.when, y + textY, whenW)
        if row.item then
            place(row.item, card, xs.item, y, itemW, rowH)
            if type(row.item.SetCellWidth) == "function" then pcall(row.item.SetCellWidth, row.item, itemW) end
        end
        place(row.kind, card, xs.kind, y + textY, kindW)
        place(row.qty, card, xs.qty, y + textY - 1, qtyW)
        place(row.amount, card, xs.amount, y + textY - 1, amountW)
        y = y + rowH
    end
    return y + PAD
end

-- The widest share of a line its value may take; a longer value wraps.
lay.VALUE_SHARE = 0.62
lay.NAME_MIN_W = 40

-- Answers the height the card's content needs. A cleared line takes no room.
local function layoutLines(card, width)
    local inner = width - 2 * PAD
    local share = math.floor(inner * lay.VALUE_SHARE)
    local top = PAD + TITLE_H + 8
    local y = top
    for i = 1, #card.lines do
        local line = card.lines[i]
        -- Measured at four times the room, because some clients answer at most the label's own
        -- width.
        local nameNeed = math.ceil(textWidth(line.name, 4 * inner))
        if line.copper ~= nil then setMoney(line.value, line.copper, numberSize("num")) end
        local valueNeed = math.ceil(textWidth(line.value, 4 * inner))
        local both = nameNeed > 0 and valueNeed > 0
        -- A money value sets its coins tight before the pair goes to two lines.
        local tight = both and line.copper ~= nil and nameNeed + 4 + valueNeed + 2 > inner
            and moneyString(line.copper, numberSize("num"), true) or nil
        if tight ~= nil then
            setValue(line.value, tight)
            valueNeed = math.ceil(textWidth(line.value, 4 * inner))
        end
        if both and nameNeed + 4 + valueNeed + 2 > inner then
            -- A name and value that cannot share a line go one under the other. Side by side, both
            -- would wrap in the middle of a phrase.
            place(line.name, card, PAD, y + 1, inner)
            local valueY = y + 2 + math.ceil(textHeight(line.name))
            local valueW = math.min(inner, valueNeed + 2)
            place(line.value, card, PAD + inner - valueW, valueY, valueW)
            y = valueY + math.max(LINE_H, math.ceil(textHeight(line.value)) + 4)
        else
            -- The name always keeps some width: the client treats a width of 0 as no limit.
            local cap = math.min(inner - lay.NAME_MIN_W - 4, math.max(share, inner - nameNeed - 4))
            local valueW = valueNeed > 0 and math.min(both and inner or cap, valueNeed + 2) or share
            -- Figures stand one unit higher than words, so their baselines meet.
            local lift = card.valueFont == "num" and 1 or 0
            place(line.name, card, PAD, y + 1, inner - valueW - 4)
            place(line.value, card, PAD + inner - valueW, y + 1 - lift, valueW)
            if lay.hasText(line.name) or lay.hasText(line.value) then
                -- A value that wrapped pushes the next line down by its extra height.
                local drawn = math.max(textHeight(line.value), textHeight(line.name))
                y = y + LINE_H + ((drawn > LINE_H) and (math.ceil(drawn) - LINE_H + 4) or 0)
            end
        end
    end
    place(card.empty, card, PAD, top, inner)
    if lay.hasText(card.empty) then y = math.max(y, top + math.ceil(textHeight(card.empty))) end
    place(card.foot, card, PAD, y + 2, inner)
    if lay.hasText(card.foot) then y = y + 2 + math.ceil(textHeight(card.foot)) end
    return y + PAD
end

local function layoutTodo(card, width)
    local inner = width - 2 * PAD
    local top = PAD + TITLE_H + 8
    local rowH = lay.rowH()
    for i = 1, TODO_ROWS do
        local row = card.rows[i]
        if row ~= nil then
            place(row, card, PAD, top + (i - 1) * rowH, inner, rowH)
            if row.name then call(row.name, "SetWidth", inner - 20 - 48) end
        end
    end
    local shown = view.todoShown or 0
    local y = top + shown * rowH
    place(card.empty, card, PAD, top, inner)
    if shown == 0 and lay.hasText(card.empty) then y = top + math.ceil(textHeight(card.empty)) end
    place(card.foot, card, PAD, y + 4, inner)
    if lay.hasText(card.foot) then y = y + 4 + math.ceil(textHeight(card.foot)) end
    return y + PAD
end

function lay.start(card, width)
    local inner = width - 2 * PAD
    local y = PAD + TITLE_H + 8
    -- Every button gets the widest caption's width, so they line up and the steps wrap at one
    -- width.
    local pressW = 0
    for _, step in ipairs(card.steps) do
        local press = step.press
        if press ~= nil and press.section ~= nil and lay.hasText(step.text) then
            local ok, w = false, nil
            if type(press.FitWidth) == "function" then ok, w = pcall(press.FitWidth, press) end
            if not ok or type(w) ~= "number" or w <= 0 then w = measuredWidth(press) or 96 end
            if w > pressW then pressW = math.ceil(w) end
        end
    end
    local textW = inner - 18 - (pressW > 0 and (pressW + 8) or 0)
    for _, step in ipairs(card.steps) do
        local shown = lay.hasText(step.text)
        show(step.number, shown)
        show(step.text, shown)
        if shown then
            -- The step's first line stands level with its button's words.
            local pressH = ROW_H
            if step.press ~= nil and step.press.section ~= nil then
                pressH = measuredHeight(step.press) or ROW_H
                place(step.press, card, PAD + inner - pressW, y, pressW)
            end
            local textY = y + math.max(3, math.floor((pressH - 14) / 2))
            place(step.number, card, PAD, textY, 14)
            place(step.text, card, PAD + 18, textY, textW)
            y = y + math.max(pressH, math.ceil(textHeight(step.text)) + 6) + 6
        end
    end
    return y + PAD - 6
end

function lay.charFigures(row, tight)
    local copper = row.copper
    if copper == nil then return end
    local num = numberSize("num")
    for _, id in ipairs({ "gold", "mail", "items" }) do
        if copper[id] ~= nil then setValue(row[id], moneyString(copper[id], num, tight)) end
    end
end

local function layoutChars(card, width, narrow, stretch)
    local inner = width - 2 * PAD
    local money = moneyColumn() + 6 + (view.warband and lay.coinRoom(10000) or 0)
    -- Room for a translated "just now" at a large text size.
    local updatedW = 96
    local showMail, showUpdated = not narrow, not narrow
    local right = PAD + inner
    local cols = {}
    -- Each figure column is only as wide as its head and widest figure, because the names need the
    -- room.
    local function widest(id, most)
        local w = math.ceil(textWidth(card.heads[id], most))
        for i = 1, CHAR_ROWS + 1 do
            local row = card.rows[i]
            if row.used == true and lay.hasText(row[id]) then
                local spare = view.warband and row.copper and lay.coinRoom(row.copper[id]) or 0
                w = math.max(w, math.ceil(textWidth(row[id], most)) + spare)
            end
        end
        return math.min(most, w + 4)
    end
    local function col(id, most, shown)
        if shown then
            local w = widest(id, most)
            right = right - w
            cols[id] = { x = right, w = w }
            right = right - 6
        else
            cols[id] = nil
        end
    end
    -- Where a name is short of room, the figures' coins go tight on a second pass.
    local nameNeed = 0
    for i = 1, CHAR_ROWS + 1 do
        local row = card.rows[i]
        lay.charFigures(row, false)
        if row.used == true and lay.hasText(row.name) then
            nameNeed = math.max(nameNeed, math.ceil(textWidth(row.name)) + 1)
        end
    end
    for pass = 1, 2 do
        right, cols = PAD + inner, {}
        col("updated", updatedW, showUpdated)
        col("items", money, true)
        col("mail", money, showMail)
        col("gold", money, true)
        if pass == 2 or view.moneyTight or right - PAD >= nameNeed then break end
        for i = 1, CHAR_ROWS + 1 do lay.charFigures(card.rows[i], true) end
    end
    local nameW = right - PAD
    local headY = PAD + TITLE_H + 6
    local y = headY + HEAD_H
    local shownRows = view.charsShown or 0
    local rowH = lay.rowH()
    local textY = lay.rowText(rowH)
    -- The total stands at the well's bottom edge. `stretch` is room the page had left over; the
    -- rows still start at the top.
    local footH = view.charsTotal and rowH or chart.WELL_FOOT
    local wellFoot = y + shownRows * rowH + footH + (tonumber(stretch) or 0)
    band.place(card, headY, width, wellFoot, true)
    if card.foot ~= nil and card.foot._ph ~= rowH then
        card.foot._ph = rowH
        call(card.foot, "SetHeight", rowH)
    end
    place(card.heads.name, card, PAD, headY + 4, nameW)
    for _, id in ipairs({ "gold", "mail", "items", "updated" }) do
        local c = cols[id]
        show(card.heads[id], c ~= nil)
        if c then place(card.heads[id], card, c.x, headY + 4, c.w) end
    end
    for i = 1, CHAR_ROWS + 1 do
        local row = card.rows[i]
        local rowY = y + (i - 1) * rowH
        if i == CHAR_ROWS + 1 then rowY = wellFoot - rowH end
        place(row.stripe, card, chart.WELL_X, rowY, width - 2 * chart.WELL_X, rowH)
        if row.button then place(row.button, card, chart.WELL_X, rowY, width - 2 * chart.WELL_X, rowH) end
        place(row.name, card, PAD, rowY + textY, nameW)
        for _, id in ipairs({ "gold", "mail", "items", "updated" }) do
            local c = cols[id]
            show(row[id], c ~= nil and row.used == true)
            if c then place(row[id], card, c.x, rowY + textY - 1, c.w) end
        end
    end
    place(card.more, card, PAD, wellFoot + 4, inner)
    local moreH = 0
    if card.more and textWidth(card.more) > 0 then moreH = LINE_H + 2 end
    return wellFoot + moreH + chart.WELL_X
end

-- The pinned header. The scope field is as wide as its name, up to the room the range buttons
-- leave. Answers the header's height.
lay.SCOPE_CAPTION_PAD = 28    -- the field's own insets: md left, the wedge and md right

function lay.header(width)
    local header = view.header
    if header == nil then return 0 end
    place(header, view.container, 0, 0, width)
    -- A first visit has one character, and no days to pick before its gold has moved: what has nothing
    -- to pick from takes no row.
    local waits = view.welcome == true
    local days = not waits or view.goldStands == true
    if (header._waits == true) ~= waits or (header._days ~= false) ~= days then
        header._waits, header._days, header._chipsW, header._scopeW = waits, days, nil, nil
        if not days then header:Mount("tabs", nil) end
        if waits then header:Mount("actions", nil) end
    end
    local chipsW = 0
    if header.range ~= nil and days then
        local ok, w = pcall(header.range.Layout, header.range)
        chipsW = (ok and tonumber(w)) or 0
        if header._chipsW ~= chipsW then
            header._chipsW = chipsW
            header:Mount("tabs", header.range, chipsW)
        end
    end
    local scope = header.scope
    if scope ~= nil and not waits then
        -- Measured at the room it may take: at its current width, a client that bounds the reading
        -- would never let the field grow.
        local room = width - chipsW - GAP
        local need = math.ceil(textWidth(scope.text,
            math.max(SCOPE_MIN_W, room) - lay.SCOPE_CAPTION_PAD)) + lay.SCOPE_CAPTION_PAD
        local scopeW = math.max(SCOPE_MIN_W, math.min(need, room))
        -- Too narrow even for the usual minimum, so the field takes what is left. Its list still
        -- shows every name whole.
        if scopeW > room then scopeW = math.max(96, room) end
        call(scope, "SetWidth", scopeW)
        call(scope.text, "SetWidth", scopeW - lay.SCOPE_CAPTION_PAD)
        scope.text._pw = scopeW - lay.SCOPE_CAPTION_PAD
        if header._scopeW ~= scopeW then
            header._scopeW = scopeW
            header:Mount("actions", scope, scopeW)
        end
    end
    local ok, h = pcall(header.Layout, header)
    view.headerHeight = (ok and tonumber(h)) or 0
    return view.headerHeight
end

function lay.scroll(top)
    local scroll, container = view.scrollFrame, view.container
    if scroll == nil or view.scrollTop == top then return end
    view.scrollTop = top
    call(scroll, "ClearAllPoints")
    call(scroll, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, -top)
    call(scroll, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", -scrollbarBand(), 0)
    -- The layout sets the bar's length: one read back from two anchors comes a layout pass late.
    local bar = view.scrollBar
    if bar ~= nil then
        call(bar, "ClearAllPoints")
        call(bar, "SetPoint", "TOPRIGHT", container, "TOPRIGHT", 0, -top)
    end
end

-- Answers how many tiles stand across. It keeps every figure whole, four across in the large face
-- if it can: first tighter coins, then smaller coins, then the smaller face, and two across last,
-- because a second row pushes the cards below out of the first screen.
lay.KPI_FACES = { "numLarge", "num" }
-- In the order they are tried: { coins tight, coins a step smaller }.
lay.KPI_FORMS = { { false, false }, { true, false }, { false, true }, { true, true } }
lay.KPI_TIGHT_FORMS = { { true, false }, { true, true } }

function lay.setKpiFace(order, face, tight, small)
    tight, small = tight == true, small == true
    local faced = (view.kpiFace or "numLarge") ~= face
    if not faced and (view.kpiTight == true) == tight and (view.kpiSmall == true) == small then
        return false
    end
    view.kpiFace, view.kpiTight, view.kpiSmall = face, tight, small
    local t = UI.Theme
    for i = 1, 4 do
        local tile = order[i]
        if tile ~= nil then
            if faced and type(t) == "table" and type(t.applyFont) == "function" then
                pcall(t.applyFont, tile.figure, face)
            end
            if tile.figureCopper ~= nil then
                setFigure(tile, tile.figureCopper, tile.figureSigned, kpiCoinSize(face))
            end
        end
    end
    return true
end

function lay.kpiNeed(order, width, face, tight, small)
    lay.setKpiFace(order, face, tight, small)
    local need = 0
    for i = 1, 4 do
        local tile = order[i]
        if tile ~= nil and tile.figureFull ~= nil then
            setValue(tile.figure, tile.figureFull)
            local w = textWidth(tile.figure, 4 * width)
            -- Extra room alone must not force the smallest exact figures onto another row.
            if view.warband or not (face == "num" and tight and small) then
                w = w + lay.coinRoom(tile.figureCopper, kpiCoinSize(face))
            end
            if w > need then need = w end
        end
    end
    return need
end

-- Everything the measured widths depend on, and nothing else: an unchanged key means nothing is
-- measured again.
function lay.kpiKey(order)
    local parts = lay.kpiKeyParts
    for i = 1, 4 do
        local tile = order[i]
        local copper = tile ~= nil and tile.figureCopper or nil
        parts[i] = copper ~= nil and ((tile.figureSigned and "s" or "u") .. copper) or "-"
    end
    parts[5], parts[6] = numberSize("numLarge"), numberSize("num")
    parts[7] = view.moneyTight and 1 or 0
    parts[8] = view.warband and 1 or 0
    return table.concat(parts, "\031")
end
lay.kpiKeyParts = {}

function lay.kpiStrip(order, width, narrow, only)
    -- A page in tight coins has only the tight forms to try.
    local forms = view.moneyTight and lay.KPI_TIGHT_FORMS or lay.KPI_FORMS
    local key = lay.kpiKey(order)
    local need = view.kpiNeeds
    if need == nil or need.key ~= key then
        need = { key = key }
        view.kpiNeeds = need
    end
    local choices = only and { only } or narrow and { 2 } or { 4, 2 }
    for _, across in ipairs(choices) do
        for _, face in ipairs(lay.KPI_FACES) do
            local inner = math.floor((width - (across - 1) * GAP) / across) - 2 * PAD
            local needs = need[face]
            if needs == nil then
                needs = {}
                need[face] = needs
            end
            for index, form in ipairs(forms) do
                if needs[index] == nil then
                    needs[index] = lay.kpiNeed(order, width, face, form[1], form[2])
                end
                if math.ceil(needs[index]) <= inner then
                    lay.setKpiFace(order, face, form[1], form[2])
                    return across
                end
            end
        end
    end
    lay.setKpiFace(order, "num", true, true)
    return choices[#choices]
end

-- Gaps between cards, and under the header, as steps of the theme's spacing.
lay.ROW_GAP, lay.HEADER_GAP = "md", "md"
lay.SPACE = { md = 8, lg = 12, xl = 16 }

function lay.space(token)
    local t = UI.Theme
    if type(t) == "table" and type(t.space) == "function" then
        local ok, step = pcall(t.space, token)
        if ok and type(step) == "number" and step == step and step >= 0 then return step end
    end
    return lay.SPACE[token] or GAP
end

-- The page's width without the scrollbar and the gutter beside it.
function lay.width()
    local well = wellWidth()
    local width = (well and (well - scrollbarBand() - GUTTER)) or 668
    if width < 200 then width = 200 end
    return width
end

-- The Recent and Characters tables' columns, as `UI.ListMoneyTight` expects a list's.
function lay.moneyTables(narrow)
    local sets = lay.MONEY_TABLES
    if sets == nil then
        local function money(key) return { key = key, cell = "money" } end
        local recent = { { key = "when", width = 40 },
            { key = "item", flex = 1, min = lay.RECENT_ITEM_MIN_W },
            { key = "kind", width = lay.KIND_MIN_W }, { key = "qty", cell = "num", width = 40 },
            money("amount") }
        local name = { key = "name", flex = 1, min = lay.RECENT_ITEM_MIN_W }
        sets = {
            narrow = { recent, { name, money("gold"), money("items") } },
            wide = { recent, { name, money("gold"), money("mail"), money("items"),
                { key = "updated", width = 70, justify = "RIGHT" } } },
        }
        lay.MONEY_TABLES = sets
    end
    return narrow and sets.narrow or sets.wide
end

-- One money form for the whole page: tight coins where either table would need them. Answers
-- whether the form changed, so the caller can write the figures again.
function lay.moneyForm()
    local width = lay.width()
    local tight = nil
    if type(UI.ListMoneyTight) == "function" then
        for _, columns in ipairs(lay.moneyTables(width < ONE_COLUMN_BELOW)) do
            local ok, answer = pcall(UI.ListMoneyTight, columns, width)
            if not ok or type(answer) ~= "boolean" then
                tight = nil
                break
            end
            tight = tight or answer
        end
    end
    if tight == nil then tight = width < (tonumber(UI.LIST_COMPACT_MONEY_WIDTH) or 480) end
    if (view.moneyTight == true) == tight then return false end
    view.moneyTight = tight
    return true
end

-- Answers the figure's top, the sub line's top and the tile's height with two sub lines. The
-- offsets were drawn for an 11-unit caption and an 18-unit figure, so other font sizes move what
-- stands below them.
lay.KPI_DRAWN_SMALL, lay.KPI_DRAWN_FIGURE = 11, 18

function lay.kpiStack()
    local small = lay.KPI_DRAWN_SMALL
    local t = UI.Theme
    if type(t) == "table" and type(t.fontSize) == "function" then
        local ok, size = pcall(t.fontSize, "small")
        if ok and type(size) == "number" and size > 0 then small = size end
    end
    local figure = numberSize(view.kpiFace or "numLarge")
    local raised = small - lay.KPI_DRAWN_SMALL
    local subY = KPI_SUB_Y + raised + (figure - lay.KPI_DRAWN_FIGURE)
    return 22 + raised, subY, subY + 2 * small + KPI_SUB_PAD
end

-- A label of a row, centred on its height, `x` from its left edge and `w` wide.
function lay.middle(region, parent, x, w)
    if type(region) ~= "table" then return end
    if region._mx ~= x then
        region._mx = x
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "LEFT", parent, "LEFT", x, 0)
    end
    if region._pw ~= w then
        region._pw = w
        call(region, "SetWidth", w)
    end
end

-- What UI/DashboardTodo.lua borrows of this page.
function lay.todoKit()
    return { PAD = PAD, TITLE_H = TITLE_H, ROW_H = ROW_H, LINE_H = LINE_H, call = call,
        place = place, show = show,
        setValue = setValue, textWidth = textWidth, newLabel = newLabel, newCard = newCard,
        hookTooltip = hookTooltip, tips = tips, money = moneyString, numberSize = numberSize,
        coinRoom = lay.coinRoom,
        shortDate = shortDate, stateMark = chart.stateMark, glyphTexture = chart.glyphTexture,
        rowH = lay.rowH, middle = lay.middle, repaint = function() return lay.todoMoved() end }
end

-- Under the tiles on Retail and WoW Forever: To do, two thirds wide, and Prices and sync beside
-- it, one height; in one column one under the other. With nothing to do, Prices and sync alone.
function lay.now(y, width, narrow, rowGap)
    local surface, todo, status = view.surface, view.todo, view.status
    local stands = view.todoStands == true and todo ~= nil
    local side = math.floor((width - 2 * GAP) / 3)
    local main = narrow and width or width - side - GAP
    show(todo, stands)
    local todoH = stands and math.max(TRIO_MIN_H, UI.DashboardTodo.layout(todo, main)) or 0
    local statusW = (stands and not narrow) and side or width
    local statusH = status and math.max(TRIO_MIN_H, layoutLines(status, statusW)) or 0
    if stands and not narrow then
        local h = math.max(todoH, statusH)
        place(todo, surface, 0, y, main, h)
        place(status, surface, width - side, y, side, h)
        return y + h + rowGap
    end
    if stands then
        place(todo, surface, 0, y, main, todoH)
        y = y + todoH + rowGap
    end
    place(status, surface, 0, y, width, statusH)
    return y + statusH + rowGap
end

-- The parts a first visit does without: all of them come back with the first sale, purchase,
-- listing or scan. The gold chart and the change stand once the gold has moved, the item value once
-- prices are in.
function lay.waiting()
    local items = type(view.model) == "table" and view.model.items or nil
    local priced = type(items) == "table" and items.state == "ok"
    local tiles, waits = view.tiles, view.welcome == true
    for _, part in ipairs({ tiles.profit, view.flow, view.top, view.recent, view.chars }) do
        show(part, not waits)
    end
    show(tiles.change, not waits or view.goldStands)
    show(view.gold, not waits or view.goldStands)
    show(tiles.value, not waits or priced)
    if waits then show(view.todo, false) end
    return priced
end

function lay.pair(y, width, narrow, rowGap)
    local surface = view.surface
    local half = narrow and width or math.floor((width - GAP) / 2)
    local first = view.firstRun == true and view.start ~= nil
    local flowH = (view.flow and view.flowBare) and layoutFlow(view.flow, half) or PAIR_H
    local otherH = PAIR_H
    if first then
        otherH = lay.start(view.start, half)
    elseif view.top then
        otherH = layoutTop(view.top, half, PAIR_H)
    end
    if not narrow then
        flowH = math.max(flowH, otherH)
        otherH = flowH
    end
    if view.flow then
        place(view.flow, surface, 0, y, half, flowH)
        layoutFlow(view.flow, half)
    end
    local bx, by = width - half, y
    if narrow then bx, by = 0, y + flowH + rowGap end
    if view.top then
        place(view.top, surface, bx, by, half, otherH)
        layoutTop(view.top, half, otherH)
    end
    if view.start then place(view.start, surface, bx, by, half, otherH) end
    return y + (narrow and (flowH + rowGap + otherH + rowGap) or (flowH + rowGap))
end

function lay.page()
    local surface = view.surface
    if surface == nil or view.container == nil then return 0 end
    local width = lay.width()
    if view.canvasWidth ~= width and view.scrollCanvas ~= nil then
        call(view.scrollCanvas, "SetWidth", width)
        view.canvasWidth = width
    end
    local narrow = width < ONE_COLUMN_BELOW
    view.columns = narrow and 1 or 2

    local headerH = lay.header(width)
    local rowGap = lay.space(lay.ROW_GAP)
    local top = headerH > 0 and (headerH + lay.space(lay.HEADER_GAP)) or 0
    lay.scroll(top)
    -- Without a scroll frame the page shares the container with the header.
    local y = view.scrollFrame ~= nil and 0 or top

    local welcome = view.welcome == true
    if welcome then
        local side = math.floor((width - 2 * GAP) / 3)
        local main = narrow and width or width - side - GAP
        local height, statusH = lay.start(view.start, main), layoutLines(view.status, narrow and width or side)
        if not narrow then
            height = math.max(height, statusH)
            place(view.status, surface, width - side, y, side, height)
        end
        place(view.start, surface, 0, y, main, height)
        y = y + height + rowGap
        if narrow then
            place(view.status, surface, 0, y, width, statusH)
            y = y + statusH + rowGap
        end
    end

    local tiles = view.tiles or {}
    local order = { tiles.gold, tiles.change, tiles.profit, tiles.value }
    if view.now then
        local priced = lay.waiting()
        if welcome then
            order = { tiles.gold, view.goldStands and tiles.change or nil }
            if priced then order[#order + 1] = tiles.value end
        end
    end
    local perRow = lay.kpiStrip(order, width, narrow, welcome and math.max(1, #order) or nil)
    local tileW = math.floor((width - (perRow - 1) * GAP) / perRow)
    -- The last column takes the division's remainder, so the strip reaches the edge.
    local lastW = width - (perRow - 1) * (tileW + GAP)
    -- Widths first, then one height for all four, set by the longest sub line.
    for i, tile in ipairs(order) do
        if tile then
            local w = ((i - 1) % perRow == perRow - 1) and lastW or tileW
            call(tile.figure, "SetWidth", w - 2 * PAD)
            fitFigure(tile, w - 2 * PAD)
            call(tile.sub, "SetWidth", w - 2 * PAD)
            subline.fit(tile, w - 2 * PAD)
            local arrow = 0
            if tile == tiles.profit then arrow = lay.tileArrow(tile, lay.profitOffered()) end
            if tile == tiles.value then arrow = lay.tileArrow(tile, lay.holdingsOffered()) end
            call(tile.caption, "SetWidth", w - 2 * PAD - arrow)
        end
    end
    local figureY, subY, twoLines = lay.kpiStack()
    local kpiH = math.max(KPI_H, math.ceil(twoLines))
    for _, tile in ipairs(order) do
        if tile then
            place(tile.figure, tile, PAD, figureY)
            place(tile.sub, tile, PAD, subY)
            -- A sub longer than three lines is cut there, so the strip cannot grow without end.
            local okLine, lineH = call(tile.sub, "GetLineHeight")
            if not okLine or type(lineH) ~= "number" or lineH <= 0 then lineH = 13 end
            -- The tile already holds two lines; only a third makes it taller.
            local subH = math.min(textHeight(tile.sub), 3 * lineH)
            if subH > 2 * lineH + 0.5 then
                local need = math.ceil(subY + subH + KPI_SUB_PAD)
                if need > kpiH then kpiH = need end
            end
        end
    end
    for i, tile in ipairs(order) do
        local col = (i - 1) % perRow
        local rowIndex = math.floor((i - 1) / perRow)
        place(tile, surface, col * (tileW + GAP), y + rowIndex * (kpiH + GAP),
            col == perRow - 1 and lastW or tileW, kpiH)
    end
    view.kpiAcross = perRow
    local tileRows = math.ceil(#order / perRow)
    y = y + tileRows * kpiH + (tileRows - 1) * GAP + rowGap
    view.pageSpare = 0
    if welcome and not view.goldStands then return lay.canvas(y - rowGap, top, width) end
    if view.now and not welcome then y = lay.now(y, width, narrow, rowGap) end

    if view.gold then
        local goldH = layoutGold(view.gold, width)
        local note = view.gold.note
        if not view.goldEmpty and lay.hasText(note) then
            call(note, "SetWidth", width - 2 * PAD)
            note._pw = width - 2 * PAD
            local okLine, lineH = call(note, "GetLineHeight")
            if not okLine or type(lineH) ~= "number" or lineH <= 0 then lineH = 13 end
            local noteH = math.min(textHeight(note), view.gold.noteLines * lineH)
            goldH = goldH + math.ceil(noteH) + 10
        end
        place(view.gold, surface, 0, y, width, goldH)
        y = y + goldH + rowGap
    end
    if welcome then return lay.canvas(y - rowGap, top, width) end

    y = lay.pair(y, width, narrow, rowGap)
    if not view.now then y = lay.trio(y, width, narrow, rowGap) end

    if view.recent then
        local rows = view.recentShown or 0
        local recentH = PAD + TITLE_H + 6 + HEAD_H + math.max(rows, 1) * lay.rowH()
            + chart.WELL_FOOT + chart.WELL_X
        local bare = chart.sentence(view.recent, width)
        if rows == 0 then recentH = bare end
        place(view.recent, surface, 0, y, width, recentH)
        layoutRecent(view.recent, width, recentH)
        y = y + recentH + rowGap
    end

    -- Where the page is shorter than the window, the Characters table takes the room left, so the
    -- page ends at the window's foot.
    local host = lay.host(top)
    if view.chars then
        local charsH = layoutChars(view.chars, width, narrow)
        local spare = host ~= nil and math.floor(host - (y + charsH)) or 0
        view.pageSpare = spare
        if spare > 0 then charsH = layoutChars(view.chars, width, narrow, spare) end
        place(view.chars, surface, 0, y, width, charsH)
        y = y + charsH
        -- A page that scrolls keeps a gap under its last card.
        if spare < 0 then y = y + rowGap end
    end
    return lay.canvas(y, top, width)
end

-- The room the page has under its header `top`, or nil while nothing says.
function lay.host(top)
    local host = wellHeight()
    if host ~= nil and view.scrollFrame ~= nil then host = host - top end
    return host
end

-- The canvas and the scrollbar follow what the page needs, `y`, against the well under the header.
-- Answers it.
function lay.canvas(y, top, width)
    local host = lay.host(top)
    local canvasH = y
    if host ~= nil and host > canvasH then canvasH = host end
    if view.scrollCanvas ~= nil and view.canvasHeight ~= canvasH then
        call(view.scrollCanvas, "SetHeight", canvasH)
        view.canvasHeight = canvasH
    end
    view.scrollMax = (view.scrollFrame ~= nil and host ~= nil and y > host) and (y - host) or 0
    local bar = view.scrollBar
    if bar ~= nil then
        if host ~= nil then
            if view.barHeight ~= host then
                view.barHeight = host
                call(bar, "SetHeight", host)
            end
            pcall(bar.SetTrackHeight, bar, host)
            pcall(bar.SetRange, bar, math.floor(y + 0.5), math.floor(host))
        else
            pcall(bar.SetRange, bar, 0, 0)
        end
    end
    setScrollOffset(view.scrollOffset or 0)
    lay.fadeEdges()
    view.content = { height = y, host = host, width = width, columns = view.columns,
        scrollMax = view.scrollMax, scrollOffset = view.scrollOffset or 0 }
    return y
end

-- Room the page does not need goes to the gold chart first, up to this much, then to the Characters
-- table.
lay.GOLD_SPARE_MOST = 160

-- THE CLASSIC PAGE'S TRIO, above the recent table, each card as tall as its content; side by side
-- the row takes the tallest, never under a title and two lines.
function lay.trio(y, width, narrow, rowGap)
    local surface = view.surface
    local function measure(card, w)
        if card == nil then return 0 end
        if card == view.todo then return layoutTodo(card, w) end
        return layoutLines(card, w)
    end
    local trio = { view.auctions, view.todo, view.status }
    local third = narrow and width or math.floor((width - 2 * GAP) / 3)
    for i, card in ipairs(trio) do
        if card then
            local x = narrow and 0 or ((i == 3) and (width - third) or ((i - 1) * (third + GAP)))
            place(card, surface, x, y, third)
        end
    end
    local heights = { measure(trio[1], third), measure(trio[2], third), measure(trio[3], third) }
    if narrow then
        for i, card in ipairs(trio) do
            if card then
                local h = math.max(TRIO_MIN_H, heights[i])
                place(card, surface, 0, y, third, h)
                y = y + h + rowGap
            end
        end
        return y
    end
    local rowH = math.max(TRIO_MIN_H, heights[1], heights[2], heights[3])
    for i, card in ipairs(trio) do
        if card then
            local x = (i == 3) and (width - third) or ((i - 1) * (third + GAP))
            place(card, surface, x, y, third, rowH)
        end
    end
    return y + rowH + rowGap
end

-- Whether the page shows the character playing, alone or with the others.
function lay.playing(model)
    return model.scope == "all" or isPlaying(model.scope)
end

-- The To do card, whichever of the two the page has.
function lay.paintTodo(model)
    if not view.now then return paintTodo(model) end
    if view.todo == nil or view.welcome then
        view.todoStands = false
        return
    end
    local held, reading = BBB:EarnNow()
    local pending = held == nil and reading and lay.playing(model) and UI.DashboardTodo.expected(model) or 0
    view.todoStands = UI.DashboardTodo.paint(view.todo, model, held, pending)
end

-- Read what the character playing can earn now, once this paint stands: afresh where the page
-- came up (`again`), else only where nothing is held or its prices moved.
function lay.earn(model, again)
    if not view.now or view.todo == nil or model.firstOpen == true or not lay.playing(model) then return end
    BBB:EarnNowRead(lay.todoMoved, again)
end

-- The words of the oldest price the To do card stands on, where it is older than any behind the
-- item value; else nil.
function lay.oldestAge(items)
    if not view.now or view.todo == nil or view.welcome then return nil end
    local at, age = UI.DashboardTodo.oldest(view.todo)
    if at == nil then return nil end
    local own = type(items.quote) == "table" and type(BBB.QuoteFigureStamp) == "function"
        and BBB:QuoteFigureStamp(items.quote) or nil
    return (own == nil or at < own) and age or nil
end

-- One repaint a second after the next sale's mail is due, when the To do card leaves it.
function lay.armComing(model)
    local coming = type(model) == "table" and model.coming or nil
    local due = type(coming) == "table" and tonumber(coming.nextDue) or nil
    local at = type(coming) == "table" and tonumber(coming.now) or nil
    if due == nil or at == nil or view.comingArmedFor == due then return false end
    view.comingArmedFor = due
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    return (pcall(timer.After, math.max(0, due - at + 1), function()
        if view.comingArmedFor ~= due then return end
        view.comingArmedFor = nil
        BBB:NotifyDashboardItems()
    end))
end

local function layout()
    local y = lay.page()
    local spare = (view.pageSpare or 0) + (view.goldSpare or 0)
    local want = 0
    if spare >= 1 and view.gold ~= nil and not view.goldEmpty then
        want = math.min(lay.GOLD_SPARE_MOST, math.floor(spare))
    end
    if want ~= (view.goldSpare or 0) then
        view.goldSpare = want
        y = lay.page()
    end
    return y
end

-- The gold chart's note can change its plot's height after the chart was drawn; it is then drawn
-- again.
function lay.goldMoved()
    local plot = view.gold and view.gold.plot
    local record = view.plots and view.plots.gold
    return plot ~= nil and record ~= nil and not view.goldEmpty and record.height ~= nil
        and plot._ph ~= nil and plot._ph ~= record.height
end

-- Lays the page out again without reading the stores. Layout runs twice: charts draw across the
-- width it gives, and their new scale marks change the columns.
function lay.pass()
    local model = view.model
    if model == nil then return end
    lay.freshSizes()
    -- The new width may have changed the page's money form, so its money is written again.
    if lay.moneyForm() then
        pcall(paintKpis, model)
        pcall(paintTop, model)
        pcall(paintRecent, model)
        pcall(paintAuctions, model)
        pcall(paintChars, model)
    end
    pcall(layout)
    pcall(paintGold, view.model)
    pcall(paintFlow, view.model)
    pcall(layout)
    if lay.goldMoved() then pcall(paintGold, view.model) end
end

-- The first changes of a resize lay out at once, later ones once per `RESIZE_DEBOUNCE`. A page that
-- is hidden or not yet painted keeps one deferred pass, because the shell does not re-activate a
-- section when the whole interface is shown again.
lay.RESIZE_LEADS = 2

function lay.resized()
    local container = view.container
    if container == nil then return end
    local okShown, shown = call(container, "IsVisible")
    if view.model == nil or (okShown and shown ~= true) then
        BBB:ScheduleDashboardRefresh("resize", RESIZE_DEBOUNCE, true)
        return
    end
    local timer = _G.C_Timer
    if not view.pending.resizeHold and type(timer) == "table"
        and type(timer.After) == "function" then
        view.resizeLeads = lay.RESIZE_LEADS
        view.pending.resizeHold = pcall(timer.After, RESIZE_DEBOUNCE, lay.resizeHeld) or nil
    end
    -- Without a timer nothing would end the hold, so every change lays out.
    if view.pending.resizeHold and (view.resizeLeads or 0) <= 0 then
        view.resizeSwallowed = true
        return
    end
    view.resizeLeads = (view.resizeLeads or 1) - 1
    lay.pass()
end

function lay.resizeHeld()
    view.pending.resizeHold = nil
    if view.container == nil or not view.resizeSwallowed then return end
    view.resizeSwallowed = nil
    local timer = _G.C_Timer
    if type(timer) == "table" and type(timer.After) == "function" then
        view.resizeLeads = 0
        view.pending.resizeHold = pcall(timer.After, RESIZE_DEBOUNCE, lay.resizeHeld) or nil
    end
    lay.pass()
end

-- ── The hover ───────────────────────────────────────────────────────────────

local function cursorX(frame)
    local fn = _G.GetCursorPosition
    if type(fn) ~= "function" then return nil end
    local ok, x = pcall(fn)
    if not ok or type(x) ~= "number" or x ~= x then return nil end
    local scale = 1
    local okScale, s = call(frame, "GetEffectiveScale")
    if okScale and type(s) == "number" and s > 0 then scale = s end
    local okLeft, left = call(frame, "GetLeft")
    if not okLeft or type(left) ~= "number" then return nil end
    return x / scale - left
end

local function clearHover()
    view.hover = nil
    local gold = view.gold
    if gold then
        setText(gold.readout, nil)
        setText(gold.event, nil)
        if gold.plot then show(gold.plot.cursor, false) end
    end
    local flow = view.flow
    if flow then
        if flow.plot then show(flow.plot.cursor, false) end
        -- Hides the tooltip only while the flow chart owns it.
        local tip = _G.GameTooltip
        if type(tip) == "table" and type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil and flow.hover ~= nil and BBB.PlainValue(owner) == flow.hover
                and type(tip.Hide) == "function" then
                pcall(tip.Hide, tip)
            end
        end
    end
end

-- Shown only where there is room between the card's title and the readout.
function chart.placeEvent(card, text)
    if text ~= nil then
        local width = card._pw or 0
        local head = card.chart ~= nil and card.chart:Width() or math.ceil(textWidth(card.title))
        local left = PAD + head + 12
        local right = width - PAD - math.ceil(textWidth(card.readout)) - 12
        if right - left >= 40 then
            setValue(card.event, text)
            place(card.event, card, left, PAD + 2, right - left)
            return true
        end
    end
    setText(card.event, nil)
    return false
end

local function hoverGold(index)
    local card = view.gold
    local record = view.plots.gold
    local series = record.series
    if card == nil or type(series) ~= "table" then return end
    local colW = record.columnWidth or 1
    -- A column is often narrower than the pointer can aim at, so the cursor snaps to a nearby point
    -- where somebody joined or left.
    local bucket = chart.snap(series, index, math.floor(chart.SNAP / math.max(colW, 0.01)))
    local value = series.values[bucket]
    local gap = BBB.GOLD_SERIES_GAP or -1
    local plot = card.plot
    if type(value) ~= "number" or value == gap then
        view.hover = { chart = "gold", index = index }
        setText(card.readout, nil)
        setText(card.event, nil)
        show(plot.cursor, false)
        return
    end
    -- On the item value chart a point where nobody joins shows its flags instead, such as a bank
    -- not read yet.
    local valued = view.goldShows == "value"
    local event = chart.eventText(type(series.events) == "table" and series.events[bucket] or nil,
        valued)
    if event == nil and valued and type(series.flags) == "table" then
        event = chart.flagText(series.flags[bucket])
    end
    view.hover = { chart = "gold", index = index, bucket = bucket, copper = value, event = event }
    place(plot.cursor, plot, math.floor((bucket - 0.5) * colW), 0, nil, plot._ph or GOLD_PLOT_H)
    show(plot.cursor, true)
    local stamp = bucketStamp(series, series.firstBucket + bucket - 1)
    local money = moneyString(value, numberSize("small"))
    setValue(card.readout, (stamp and (stamp .. "   ") or "") .. (money or ""))
    chart.placeEvent(card, event)
end

-- What one flow bar covers: a date, or a date with its hours ("Sep 02 06:00–12:00").
local function flowStamp(flow, index)
    local start = flow.starts and flow.starts[index]
    if start == nil then return nil end
    local seconds = tonumber(flow.seconds) or 0
    local per = tonumber(flow.per) or 1
    local span = (flow.spans and flow.spans[index]) or per
    if per <= 1 or seconds <= 0 or seconds >= 86400 then return bucketStamp(flow, start) end
    local from = start * seconds
    local day = shortDate(from, false)
    if per * seconds >= 86400 then return day end
    local a, b = clock(from), clock(from + span * seconds)
    if day and a and b then return day .. " " .. a .. "–" .. b end
    return bucketStamp(flow, start)
end

local function hoverFlow(index)
    local card = view.flow
    local record = view.plots.flow
    local flow = record.series
    if card == nil or type(flow) ~= "table" then return end
    local plot = card.plot
    local edge = record.edges and record.edges[index]
    local slot = record.slot or 1
    local x, w = (index - 1) * slot, slot
    if edge ~= nil then x, w = edge.x, edge.w end
    view.hover = { chart = "flow", index = index }
    place(plot.cursor, plot, math.floor(x), 0, math.max(1, math.floor(w)), plot._ph or FLOW_PLOT_H)
    show(plot.cursor, true)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return end
    local stamp = flowStamp(flow, index)
    local size = numberSize("small")
    pcall(tip.SetOwner, tip, card.hover, "ANCHOR_CURSOR")
    if type(tip.ClearLines) == "function" then pcall(tip.ClearLines, tip) end
    if stamp then tips.head(tip, stamp) end
    tips.row(tip, TEXT.sold(), signedString(flow.sales[index] or 0, size))
    tips.row(tip, TEXT.spentFees(), signedString(-(flow.spent[index] or 0), size))
    if type(tip.Show) == "function" then pcall(tip.Show, tip) end
end

local function hoverTick(frame, elapsed)
    frame._since = (frame._since or 0) + (tonumber(elapsed) or 0)
    if frame._since < HOVER_THROTTLE then return end
    frame._since = 0
    local x = cursorX(frame)
    if x == nil then return end
    if frame.chart == "gold" then
        local record = view.plots.gold
        local colW = record.columnWidth
        if type(colW) ~= "number" or colW <= 0 or (record.points or 0) <= 0 then return end
        local index = math.floor(x / colW) + 1
        if index < 1 or index > record.points then return end
        if view.hover and view.hover.chart == "gold" and view.hover.index == index then return end
        hoverGold(index)
    else
        local record = view.plots.flow
        local slot = record.slot
        if type(slot) ~= "number" or slot <= 0 or (record.points or 0) <= 0 then return end
        -- Bars at the ends of the range can be narrower, so the slots are searched, not computed.
        local index = nil
        local edges = record.edges
        if type(edges) == "table" and edges[1] ~= nil then
            for i = 1, record.points do
                local edge = edges[i]
                if edge and x >= edge.x and x < edge.x + edge.w then index = i break end
            end
        else
            index = math.floor(x / slot) + 1
        end
        if index == nil or index < 1 or index > record.points then return end
        if view.hover and view.hover.chart == "flow" and view.hover.index == index then return end
        hoverFlow(index)
    end
end

local function hoverEnter(frame)
    if type(_G.GetCursorPosition) ~= "function" then return end
    frame._since = HOVER_THROTTLE
    view.hover = nil
    call(frame, "SetScript", "OnUpdate", hoverTick)
end

local function hoverLeave(frame)
    call(frame, "SetScript", "OnUpdate", nil)
    frame._since = nil
    clearHover()
end

-- ── Tooltips ────────────────────────────────────────────────────────────────

local function figureTooltip(tip, tile, caption)
    local exact = exactFigure(tile, numberSize("small"))
    if exact == nil then return false end
    tips.head(tip, caption(), exact)
    return true
end

-- One character's row of the Gold hover.
function tips.goldRow(tip, c, size)
    local name = BBB.SafeEcho and BBB.SafeEcho(c.name or c.key, 64) or nil
    if type(name) ~= "string" then return end
    -- The character playing is read now; another's balance is as old as its last visit, and
    -- says so.
    if not c.current then name = tips.aged(name, c.at) end
    -- The figure counts the mailbox's gold, as the tile does; the table keeps it in a column
    -- of its own, so the row says how much.
    local mail = tonumber(c.mail) or 0
    local mailText = mail > 0 and plainMoney(mail) or nil
    if mailText then name = name .. BBB.JoinSeparator() .. mailShareText(mailText) end
    tips.row(tip, name, moneyString(c.gold + mail, size))
end

-- The characters with a balance by where they stand, `{ text, sum, ... }` each, the richest place
-- first; one group where they all stand together.
function tips.goldPlaces(chars)
    local sides, by = {}, {}
    for _, c in ipairs(chars or {}) do
        if type(c.gold) == "number" then
            local where = c.placeText or ""
            local side = by[where]
            if side == nil then
                side = { text = where, sum = 0 }
                by[where], sides[#sides + 1] = side, side
            end
            side.sum = side.sum + c.gold + (tonumber(c.mail) or 0)
            side[#side + 1] = c
        end
    end
    table.sort(sides, function(a, b)
        if a.sum ~= b.sum then return a.sum > b.sum end
        return a.text < b.text
    end)
    return sides
end

local function goldTooltip(tip)
    local model = view.model
    if type(model) ~= "table" then return false end
    local size = numberSize("small")
    tips.head(tip, TEXT.kpiGold(), exactFigure(view.tiles and view.tiles.gold, size))
    -- On Retail and WoW Forever each place's own sum, where they stand in more than one: gold on
    -- one side buys nothing on another.
    local sides = view.now and tips.goldPlaces(model.characters) or {}
    if #sides > 1 then
        for _, side in ipairs(sides) do
            local where = BBB.SafeEcho(side.text, 64)
            tips.head(tip, where ~= "" and where or TEXT.dash(), moneyString(side.sum, size))
            for _, c in ipairs(side) do tips.goldRow(tip, c, size) end
        end
    else
        for _, c in ipairs(model.characters or {}) do
            if type(c.gold) == "number" then tips.goldRow(tip, c, size) end
        end
    end
    local bank = type(model.gold) == "table" and model.gold.warband
    if bank then
        tips.row(tip, tips.aged(label("WAREHOUSE_WARBAND", "Warband bank"), bank.at),
            moneyString(bank.copper, size))
    end
    local coverage = type(model.gold) == "table" and model.gold.coverage or nil
    local carried = view.now and type(coverage) == "table" and chart.carryText(coverage) or nil
    if carried then tips.note(tip, carried) end
    -- The total covers this game version only.
    if model.scope == "all" then tips.note(tip, view.now and TEXT.goalHint() or TEXT.scopeNote()) end
    return true
end

-- Where the change came from and went, on Retail and WoW Forever: what each source moved, together the
-- tile's own figure, and since when it is recorded where the range reaches further back.
function lay.changeTooltip(tip)
    local model, sources, since = view.model, nil, nil
    if view.now and type(model) == "table" and type(BBB.GoldSources) == "function" then
        sources, since = BBB:GoldSources(model)
    end
    if sources == nil or #sources == 0 then
        return figureTooltip(tip, view.tiles.change, TEXT.kpiChange)
    end
    local size = numberSize("small")
    tips.head(tip, TEXT.kpiChange(), signedString(model.gold.change, size))
    for _, source in ipairs(sources) do
        local name = TEXT["source_" .. source.id] or TEXT.partAuctions
        tips.row(tip, name(), signedString(source.copper, size))
    end
    local day = since ~= nil and shortDate(since, false) or nil
    if day ~= nil then tips.note(tip, BBB.FormatLabel("UI_DASH_SOURCE_SINCE", "Recorded since %s", day)) end
    return true
end

-- THE GOLD GOAL'S ONE BOX, over the Gold tile's lines while it is open: Enter takes what it says, an
-- empty one clears the goal, Escape or another press leaves it as it was. Built at its first press.
function lay.openGoal()
    local tile, model = view.tiles and view.tiles.gold, view.model
    if not view.now or tile == nil or type(model) ~= "table" or model.scope ~= "all" then return false end
    if tile.goalBox == nil then
        tile.goalBox = UI.EditBox(tile, { width = 110, numeric = true, maxLetters = 7,
            placeholderKey = "UI_DASH_GOAL", placeholderFallback = "Gold goal", onEnter = lay.setGoal })
        if tile.goalBox == nil then return false end
        call(tile.goalBox, "HookScript", "OnEditFocusLost", lay.closeGoal)
    end
    local want = BBB:DashboardGoal()
    tile.goalBox:SetContents(want and ("%d"):format(want / 10000) or "")
    local _, subY = lay.kpiStack()
    place(tile.goalBox, tile, PAD, subY - 2, math.min(130, (tile._pw or 160) - 2 * PAD))
    show(tile.sub, false)
    show(tile.goalBox, true)
    call(tile.goalBox, "SetFocus")
    call(_G.GameTooltip, "Hide")
    return true
end

function lay.closeGoal()
    local tile = view.tiles and view.tiles.gold
    if tile == nil or tile.goalBox == nil then return end
    show(tile.goalBox, false)
    show(tile.sub, true)
end

function lay.setGoal(text)
    local gold = tonumber(text)
    if text ~= "" and gold == nil then return end
    BBB:SetDashboardGoal(gold and gold > 0 and gold * 10000 or nil)
    call(view.tiles.gold.goalBox, "ClearFocus")
    lay.closeGoal()
    BBB:RefreshDashboardView()
end

local PART_TEXT = { bags = TEXT.partBags, bank = TEXT.partBank, auctions = TEXT.partAuctions,
    mail = TEXT.partMail }

-- An item's name, or "Item 8831" where the client has not cached it, with its count.
function tips.holding(held)
    local name = nil
    local getter = (type(_G.C_Item) == "table" and _G.C_Item.GetItemInfo) or _G.GetItemInfo
    if type(getter) == "function" then
        local ok, itemName = pcall(getter, held.itemId)
        if ok and type(itemName) == "string" then name = itemName end
    end
    return (name or TEXT.itemFallback(held.itemId)) .. " ×" .. countText(held.count or 0)
end

-- What the item value lacks of the characters it is for, on Retail and WoW Forever: how many of
-- them were ever read, or for one alone that its bank was not; nil where nothing is missing.
function lay.unreadText(items)
    local read, stand = tonumber(items.read) or 0, tonumber(items.stand) or 0
    if read < stand then return charsText(read, stand) end
    if stand == 1 and not (items.parts and items.parts.bank) then return TEXT.valueNoBank() end
    return nil
end

-- The title row's sum: its halves, and how old the oldest price in it is.
function lay.metaTooltip(tip)
    local model = view.model
    local sum = type(model) == "table" and lay.goldItems(model) or nil
    if sum == nil then return false end
    local size = numberSize("small")
    tips.head(tip, goldItemsText(moneyString(sum, size)))
    tips.row(tip, TEXT.kpiGold(), moneyString(model.gold.now, size))
    tips.row(tip, TEXT.kpiValue(), moneyString(model.items.total, size))
    local age = quoteAge(model.items.quote)
    if age then tips.note(tip, oldestText(age)) end
    local unread = lay.unreadText(model.items)
    if unread then tips.note(tip, unread) end
    return true
end

-- Whether a click on the Item value opens the list it sums (UI/ViewHoldings.lua), in a Ledger the
-- player has not hidden. That list is of the characters these prices are for, so one picked from
-- elsewhere has none.
function lay.holdingsOffered()
    local held, model = UI.Holdings, view.model
    if type(held) ~= "table" or not held.offered("holdings") or not UI.SectionReachable("ledger") then
        return false
    end
    if type(model) ~= "table" or lay.playing(model) then return true end
    local items = type(model.items) == "table" and model.items.perCharacter or nil
    local detail = type(items) == "table" and items[model.scope] or nil
    return type(detail) == "table" and detail.market == "here"
end

-- That list, on the characters the page shows.
function lay.openHoldings()
    if not lay.holdingsOffered() or not BBB:OpenHoldings(view.scope ~= "all" and view.scope or nil) then
        return false
    end
    return openSection("ledger")
end

-- Whether a click on Net opens what it leaves after costs, the Ledger's Profit view (UI/ViewProfit.lua), in
-- a Ledger the player has not hidden. That view is the character playing's alone, so their Net has to be in
-- the one shown.
function lay.profitOffered()
    return type(UI.Profit) == "table" and type(UI.SectionReachable) == "function"
        and UI.SectionReachable("ledger") and type(view.model) == "table" and lay.playing(view.model)
end

-- The small arrow the empty cards' presses wear, on a tile while a click on it opens something. Answers the
-- room it takes beside the tile's word.
function lay.tileArrow(tile, offered)
    if tile.arrow == nil and offered and type(UI.Glyph) == "function" then
        tile.arrow = UI.Glyph(tile, "chevronRight", { size = 12, token = "text.mid",
            point = { "TOPRIGHT", tile, "TOPRIGHT", -PAD, -8 } })
    end
    if tile.arrow == nil then return 0 end
    show(tile.arrow, offered)
    return offered and 16 or 0
end

local function valueTooltip(tip)
    local model = view.model
    local items = type(model) == "table" and model.items or nil
    if type(items) ~= "table" or items.state ~= "ok" then return false end
    local size = numberSize("small")
    tips.head(tip, TEXT.kpiValue(), exactFigure(view.tiles and view.tiles.value, size))
    local stand = view.now and tonumber(items.stand) or 0
    for _, part in ipairs({ "bags", "bank", "auctions", "mail" }) do
        local info = items.parts and items.parts[part]
        if info ~= nil then
            local name = PART_TEXT[part]()
            if info.characters < stand then
                name = name .. BBB.JoinSeparator() .. charsText(info.characters, stand)
            end
            tips.row(tip, tips.aged(name, info.oldest or info.at), moneyString(info.value or 0, size))
        elseif stand > 0 then
            tips.row(tip, PART_TEXT[part](), TEXT.partUnread())
        end
    end
    if #(items.top or {}) > 0 then
        tips.gap(tip)
        tips.head(tip, TEXT.topHoldings())
        for i, held in ipairs(items.top) do
            if i > 5 then break end
            tips.row(tip, tips.holding(held), moneyString(held.value, size))
            -- Only where the prices differ in age or source; otherwise the value's own line below
            -- says it once.
            local age = (items.spread or items.mixed) and quoteAge(held.quote) or nil
            if age then tips.note(tip, age, tips.block) end
        end
    end
    -- The items behind "N without a price".
    local unpriced = type(items.unpricedTop) == "table" and items.unpricedTop or {}
    if #unpriced > 0 then
        tips.gap(tip)
        tips.head(tip, TEXT.unpricedHead())
        for _, held in ipairs(unpriced) do tips.row(tip, tips.holding(held)) end
        local more = (tonumber(items.unpriced) or 0) - #unpriced
        if more > 0 then tips.note(tip, todoMoreText(more), tips.block) end
    end
    local age = valueAgeText(items)
    local notHere = tonumber(items.elsewhere) or 0
    if age or notHere > 0 or items.rule then tips.gap(tip) end
    if age then tips.note(tip, age) end
    if notHere > 0 then tips.note(tip, notHereText(notHere)) end
    if items.regional then tips.note(tip, label("HOLDINGS_REGIONAL", "Other auction houses count commodities only.")) end
    if items.rule then tips.note(tip, TEXT.valueBound()) end
    if lay.holdingsOffered() then
        tips.gap(tip)
        tips.note(tip, TEXT.valueList())
    end
    return true
end

charTooltip = function(tip, index)
    local model = view.model
    if type(model) ~= "table" then return false end
    local c = (model.characters or {})[index]
    if type(c) ~= "table" or type(BBB.SafeEcho) ~= "function" then return false end
    local name = BBB.SafeEcho(tostring(c.name or c.key), 64)
    if type(name) ~= "string" then return false end
    -- On WoW Forever the place is shown only where the account has more than one.
    if c.placeText and (model.severalPlaces or not c.ruled) then
        local stands = BBB.SafeEcho(tostring(c.placeText), 64)
        if type(stands) == "string" then name = name .. BBB.JoinSeparator() .. stands end
    end
    tips.head(tip, name)
    local size = numberSize("small")
    if type(c.gold) == "number" then
        tips.row(tip, tips.aged(TEXT.colGold(), c.at), moneyString(c.gold, size))
    end
    if type(c.mail) == "number" then tips.row(tip, TEXT.colMail(), moneyString(c.mail, size)) end
    local items = type(model.items) == "table" and model.items or {}
    local detail = type(items.perCharacter) == "table" and items.perCharacter[c.key] or nil
    if type(detail) ~= "table" then
        if view.now then tips.row(tip, TEXT.colItems(), TEXT.partUnread()) end
        return true
    end
    local priced = detail.market == "here" and items.state == "ok" and type(c.value) == "number"
    if detail.market ~= "here" then
        tips.row(tip, TEXT.colItems(), TEXT.valueNotHere())
    elseif priced then
        tips.row(tip, TEXT.colItems(), moneyString(c.value, size))
    else
        tips.row(tip, TEXT.colItems(), valueReason(items)())
    end
    -- The parts of the value, indented, then the value's own price age.
    for _, part in ipairs({ "bags", "bank", "auctions", "mail" }) do
        local info = detail.parts and detail.parts[part]
        if info ~= nil then
            tips.row(tip, tips.block .. tips.aged(PART_TEXT[part](), info.at),
                (priced and info.value) and moneyString(info.value, size) or nil)
        elseif view.now and priced then
            tips.row(tip, tips.block .. PART_TEXT[part](), TEXT.partUnread())
        end
    end
    if priced and detail.regional then
        tips.note(tip, label("HOLDINGS_REGIONAL", "Other auction houses count commodities only."))
    end
    local age = priced and valueAgeText(detail) or nil
    if age then tips.note(tip, age, tips.block) end
    -- A click shows only this character; a right-click offers to forget it.
    if model.scope ~= c.key then
        local short = BBB.SafeEcho(tostring(c.name or c.key), 64)
        if type(short) == "string" then
            tips.gap(tip)
            tips.note(tip, (lay.forgettable(c) and TEXT.scopeForgetHint or TEXT.scopeHint)(short))
        end
    end
    return true
end

-- ── Building the section ────────────────────────────────────────────────────

local function widgetsReady()
    return type(UI.Frame) == "function" and type(UI.Label) == "function"
        and type(UI.Panel) == "function" and type(UI.Button) == "function"
end

local themeListener = {
    OnThemeChanged = function()
        -- The theme may have changed a font the measured widths depend on.
        view.kpiNeeds = nil
        if view.container == nil then return end
        chart.retint()
        BBB:RefreshDashboardView()
    end,
}

local function newPlotRecord(id)
    return { id = id, redraws = 0, points = 0, shown = 0, hidden = 0 }
end

local function buildSection(container, win)
    view.container, view.window = container, win
    view.heardWidth, view.heardHeight = nil, nil
    view.scrollFrame, view.scrollCanvas, view.scrollBar, view.scrollFade = nil, nil, nil, nil
    view.canvasWidth, view.canvasHeight = nil, nil
    view.scrollMax, view.scrollOffset, view.scrollTop, view.barHeight = 0, nil, nil, nil
    view.headerHeight, view.firstRun, view.startVisits = 0, false, false
    -- Whether the page is Retail's and WoW Forever's, whose To do card stands under the tiles.
    view.now = BBB.FIRST_OPEN == true and type(UI.DashboardTodo) == "table"
        and type(BBB.EarnNow) == "function"
    view.welcome, view.todoStands, view.opening = false, false, nil
    -- Tiles are built in the large face, and `lay.kpiStrip` steps down from there.
    view.kpiFace, view.kpiAcross = nil, nil
    view.kpiTight, view.kpiSmall, view.moneyTight = nil, nil, nil
    view.kpiNeeds = nil
    view.flowBare = nil
    view.goldSpare, view.pageSpare = 0, 0
    view.pending = {}
    view.resizeLeads, view.resizeSwallowed = nil, nil
    view.hover = nil
    view.model = nil
    view.forgetMenu, view.forgetAsk = nil, nil
    view.plots = { gold = newPlotRecord("gold"), flow = newPlotRecord("flow") }
    local stored = type(BBB.DashboardStoredView) == "function" and BBB:DashboardStoredView() or {}
    view.range = RANGE_BY_ID[stored.range or ""] and stored.range or "7d"
    view.scope = type(stored.scope) == "string" and stored.scope or "all"
    view.chartId = stored.chart == "value" and "value" or "gold"
    view.goldShows = nil
    if not widgetsReady() then return true end

    -- A short window scrolls the page instead of drawing its end over the game world. The bar's
    -- width is reserved whether or not it shows.
    local surface = container
    local barWidth = type(UI.ScrollBar) == "function" and (tonumber(UI.SCROLLBAR_WIDTH) or 12) or 0
    local scroll = UI.Frame(container, {
        kind = "ScrollFrame",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", -barWidth, 0 } },
    })
    local canvas = scroll and UI.Frame(scroll, { point = { "TOPLEFT", scroll, "TOPLEFT", 0, 0 } }) or nil
    if scroll ~= nil and canvas ~= nil and type(scroll.SetScrollChild) == "function"
        and type(scroll.SetVerticalScroll) == "function"
        and call(scroll, "SetScrollChild", canvas) then
        surface = canvas
        view.scrollFrame, view.scrollCanvas = scroll, canvas
        container.scrollFrame, container.scrollCanvas = scroll, canvas
        scroll.scrollCanvas = canvas
        call(scroll, "SetClipsChildren", true)
        if type(UI.ScrollFade) == "function" then
            local ok, fade = pcall(UI.ScrollFade, scroll, "bg.window", { grain = "grain" })
            if ok and type(fade) == "table" then view.scrollFade = fade end
        end
        if barWidth > 0 then
            view.scrollBar = UI.ScrollBar(container, {
                width = barWidth,
                point = { "TOPRIGHT", container, "TOPRIGHT", 0, 0 },
                onChange = function(offset) setScrollOffset(offset) end,
            })
            container.scrollBar = view.scrollBar
        end
        call(scroll, "EnableMouseWheel", true)
        call(scroll, "SetScript", "OnMouseWheel", function(_, delta)
            -- The list would otherwise hang beside tiles that have moved.
            lay.closePicker()
            local step = ROW_H * SCROLL_WHEEL_ROWS
            setScrollOffset((view.scrollOffset or 0) - (tonumber(delta) or 0) * step)
        end)
    else
        call(scroll, "Hide")
        call(canvas, "Hide")
    end
    view.surface = surface

    -- On the container, not the canvas, so it stays put while the page scrolls.
    view.header = buildHeader(container)
    lay.buildPicker(view.header)
    view.tiles = {
        gold = buildTile(surface, TEXT.kpiGold),
        change = buildTile(surface, TEXT.kpiChange),
        profit = buildTile(surface, TEXT.kpiProfit),
        value = buildTile(surface, TEXT.kpiValue),
    }
    hookTooltip(view.tiles.gold, goldTooltip)
    hookTooltip(view.tiles.value, valueTooltip)
    call(view.tiles.gold, "SetScript", "OnMouseUp", function(_, button, inside)
        if button == "LeftButton" and inside ~= false then lay.openGoal() end
    end)
    call(view.tiles.value, "SetScript", "OnMouseUp", function(_, button, inside)
        if button == "LeftButton" and inside ~= false then lay.openHoldings() end
    end)
    hookTooltip(view.tiles.change, function(tip) return lay.changeTooltip(tip) end)
    hookTooltip(view.tiles.profit, function(tip)
        local drawn = figureTooltip(tip, view.tiles.profit, TEXT.kpiProfit)
        if not lay.profitOffered() then return drawn end
        if not drawn then tips.head(tip, TEXT.kpiProfit()) end
        tips.note(tip, TEXT.netProfit())
        return true
    end)
    call(view.tiles.profit, "SetScript", "OnMouseUp", function(_, button, inside)
        if button ~= "LeftButton" or inside == false or not lay.profitOffered() then return end
        local range = type(view.model) == "table" and view.model.range or nil
        local span = type(range) == "table" and tonumber(range.buckets) and tonumber(range.seconds)
            and range.buckets * range.seconds or nil
        if BBB:OpenLedgerProfit(span) then openSection("ledger") end
    end)
    view.gold = buildGoldCard(surface)
    view.flow = buildFlowCard(surface)
    view.top = buildTopCard(surface)
    view.start = buildStartCard(surface)
    view.recent = buildRecentCard(surface)
    view.auctions = nil
    if view.now then
        view.todo = UI.DashboardTodo.build(lay.todoKit(), surface)
    else
        view.auctions = newCard(surface, TEXT.auctionsTitle)
        if view.auctions then buildLines(view.auctions, TRIO_LINES) end
        view.todo = buildTodoCard(surface)
    end
    view.status = newCard(surface, TEXT.statusTitle)
    if view.status then
        buildLines(view.status, TRIO_LINES + 1, "body", true)
        view.status.identityHover = UI.Frame(view.status, {})
        hookTooltip(view.status.identityHover, tips.identity)
        show(view.status.identityHover, false)
    end
    view.chars = buildCharsCard(surface)
    for _, row in ipairs(view.chars and view.chars.rows or {}) do lay.hearRightClick(row.button) end

    for _, card in ipairs({ view.gold, view.flow }) do
        if card and card.hover then
            call(card.hover, "SetScript", "OnEnter", hoverEnter)
            call(card.hover, "SetScript", "OnLeave", hoverLeave)
        end
    end

    -- Handles for the tests and the price check that walk the frames, on the canvas and on the
    -- container.
    local handles = {
        header = view.header, goldTile = view.tiles.gold, changeTile = view.tiles.change,
        profitTile = view.tiles.profit, valueTile = view.tiles.value, graph = view.gold,
        flowCard = view.flow, topCard = view.top, recentCard = view.recent,
        auctionsCard = view.auctions, todoCard = view.todo, statusCard = view.status,
        charsCard = view.chars, startCard = view.start,
    }
    for key, frame in pairs(handles) do
        surface[key] = frame
        container[key] = frame
    end
    container.scopePopup = view.header and view.header.popup or nil

    -- The size the event hands over is kept, because `GetWidth` answers a layout pass late.
    call(container, "SetScript", "OnSizeChanged", function(_, width, height)
        if view.container ~= container then return end
        local w, h = tonumber(width), tonumber(height)
        view.heardWidth = (w and w > 0 and w == w) and w or nil
        view.heardHeight = (h and h > 0 and h == h) and h or nil
        lay.resized()
    end)
    -- Otherwise a reopened window would show the picker still open.
    call(container, "HookScript", "OnHide", lay.closePicker)
    -- News that lands while the interface is hidden (Alt+Z, a cinematic) only marks the page, and
    -- the shell does not re-activate the section afterwards. So showing repaints it a frame later,
    -- unless an activation already did.
    call(container, "HookScript", "OnShow", function()
        if view.container ~= container or not view.dirty then return end
        lay.later("shown", 0, function()
            if view.dirty and view.container == container then BBB:RefreshDashboardView() end
        end)
    end)
    if type(UI.OnThemeChange) == "function" then pcall(UI.OnThemeChange, themeListener) end
    -- Prices and scans that land while the page is hidden mark it, so its next showing reads them.
    if type(BBB.RegisterPriceSourcesListener) == "function" then
        pcall(BBB.RegisterPriceSourcesListener, BBB, lay.sourcesMoved)
    end
    if type(BBB.RegisterScanSnapshotListener) == "function" then
        pcall(BBB.RegisterScanSnapshotListener, BBB, lay.sourcesMoved)
    end
    return true
end

-- ── Painting the whole page ─────────────────────────────────────────────────

local function paintAll(model)
    view.model = model
    lay.freshSizes()
    lay.moneyForm()
    paintHeader(model)
    paintKpis(model)
    paintFlow(model)
    paintTop(model)
    paintStart(model)
    paintRecent(model)
    paintAuctions(model)
    lay.paintTodo(model)
    paintStatus(model)
    paintChars(model)
    -- Layout after the text, because a column follows its widest mark; charts after the layout,
    -- because a plot draws across the width it was given.
    layout()
    if view.welcome and not view.goldStands then return end
    paintGold(model)
    paintFlow(model)
    layout()
    if lay.goldMoved() then paintGold(model) end
end

-- What the model is asked for: the realm's price state always, the item value's history only while
-- its chart shows.
lay.PAGE_MODEL = { prices = true }
lay.VALUE_MODEL = { value = true, prices = true }

-- The next end of a price source, or "none" where every one left is open-ended, like WoW Forever's scans
-- and deliveries. While that answer stands, only the ages on the page move.
function lay.agesUntil()
    if type(BBB.PriceSurfaceExpiresAt) ~= "function" then return nil end
    local ok, deadline, openEnded = pcall(BBB.PriceSurfaceExpiresAt, BBB)
    if not ok then return nil end
    return deadline or openEnded == true and "none" or nil
end

-- Whether the page on screen draws a figure a price stands behind: the item value, or a line of the
-- To do card on what earns gold.
function lay.priced(model)
    local items = type(model) == "table" and model.items or nil
    if type(items) == "table" and items.state == "ok" then return true end
    return view.now == true and view.todoStands == true and UI.DashboardTodo.priced(view.todo)
end

-- The retraction: while such a figure is on screen, one repaint is armed at the price
-- window's end. It RECOMPUTES — the repaint draws whatever the sources answer then —
-- and stands down when the section is hidden or stops drawing prices.
local function armRetraction(model)
    local container = view.container
    if container == nil then return end
    if lay.priced(model) and type(UI.ArmPriceRetraction) == "function" then
        -- Remembered from when the repaint was armed: at a deadline the expired prices are still on
        -- screen, even if only open-ended sources are left by then.
        view.drawnUntil = lay.agesUntil()
        local ok, armed = pcall(UI.ArmPriceRetraction, container, lay.retract)
        view.retractionArmed = ok and armed == true
    else
        if type(UI.StandDownPriceRetraction) == "function" then
            pcall(UI.StandDownPriceRetraction, container)
        end
        view.retractionArmed = false
        view.drawnUntil = nil
    end
end

local notice

-- One repaint when the task list expires, because its "good until" line and the Tasks count are
-- wrong from then on.
local function armPlanExpiry(model)
    local todo = type(model.todo) == "table" and model.todo or {}
    local plan = type(todo.plan) == "table" and todo.plan or {}
    local at = tonumber(plan.expiresAt)
    local timer = _G.C_Timer
    if plan.status ~= "active" or at == nil or type(timer) ~= "table"
        or type(timer.After) ~= "function" then
        return false
    end
    local key = tostring(plan.sequence) .. ":" .. tostring(at)
    if view.planExpiryFor == key then return false end
    local okNow, now = false, nil
    if type(BBB.ServerNow) == "function" then okNow, now = pcall(BBB.ServerNow, BBB) end
    if not okNow or type(now) ~= "number" or now ~= now then return false end
    view.planExpiryFor = key
    -- A second later, so the clock has reached the expiry.
    local delay = math.max(0, at - now + 1)
    local ok = pcall(timer.After, delay, function()
        if view.planExpiryFor ~= key then return end
        view.planExpiryFor = nil
        notice("plan")
    end)
    if not ok then view.planExpiryFor = nil end
    return ok
end

-- ── The published surface ───────────────────────────────────────────────────

function BBB:RefreshDashboardView()
    if view.container == nil then return false end
    if type(self.DashboardModel) ~= "function" then return false end
    local ok, model = pcall(self.DashboardModel, self, view.range, view.scope,
        view.chartId == "value" and lay.VALUE_MODEL or lay.PAGE_MODEL)
    if not ok or type(model) ~= "table" then
        view.mark = nil
        return false
    end
    view.scope = model.scope
    lay.earn(model, view.opening == true)
    view.opening = nil
    local painted = pcall(paintAll, model)
    view.dirty = false
    armRetraction(model)
    armPlanExpiry(model)
    lay.armComing(model)
    view.mark = painted and lay.reading(model, {}) or nil
    view.paints = (view.paints or 0) + 1
    return painted
end

-- Whether a new hour or day has begun since the model was built, which moves the charts and the
-- sums.
function lay.rangeMoved(model)
    local range = type(model.range) == "table" and model.range or nil
    local ok, now = false, nil
    if type(BBB.ServerNow) == "function" then ok, now = pcall(BBB.ServerNow, BBB) end
    if range == nil or not ok or type(now) ~= "number" then return true end
    local last = math.floor(now / 3600)
    if range.scale == "day" then
        last = type(BBB.LocalDayIndex) == "function" and BBB.LocalDayIndex(now) or nil
    end
    return last ~= range.last
end

-- The repaint `armRetraction` armed. It rebuilds from the stores, unless the next end of a price is the
-- one the page was drawn with and nothing else moved: then only the ages need repainting.
function lay.retract()
    local model = view.model
    if view.container == nil then return end
    if model == nil or view.dirty or view.drawnUntil == nil or lay.agesUntil() ~= view.drawnUntil
        or lay.rangeMoved(model) then
        BBB:RefreshDashboardView()
        return
    end
    lay.ages(model, true)
    view.agePaints = (view.agePaints or 0) + 1
end

-- Repaints the words that count an age from the model on screen, and arms the next repaint.
-- `recent` adds the Recent card, whose dates follow the clock.
function lay.ages(model, recent)
    lay.freshSizes()
    pcall(paintKpis, model)
    if view.now then pcall(lay.paintTodo, model) end
    pcall(paintStatus, model)
    if recent then pcall(paintRecent, model) end
    pcall(paintAuctions, model)
    pcall(paintChars, model)
    pcall(layout)
    if lay.goldMoved() then pcall(paintGold, model) end
    armRetraction(model)
end

-- Everything the page draws that can change without telling a hidden page. Read after each repaint
-- and compared when the page is shown, to decide whether the old model still holds. A model input
-- that sends no notice must be listed here; test_dashboard_view.lua checks it.
lay.MARKED = { "ledger", "gold", "deadline", "openEnded", "scanAt", "autoscan", "sweeps",
    "unwritten", "standalone", "delivered", "app", "planStatus", "planSequence",
    "planExpires", "planTasks", "pricesOn", "ledgerOn", "clock",
    "day", "ended", "posted", "roster", "row", "rowGold", "rowGoldAt", "mailGold",
    "mailGoldAt", "mailCut", "mail", "ownSummary", "ownItems", "identity", "coming",
    "disenchant", "markets" }

-- Fields of the character's stored row that change without a notice.
lay.ROW = { rowGold = "gold", rowGoldAt = "goldAt", mailGold = "mailGold",
    mailGoldAt = "mailGoldAt", mailCut = "mailGoldTruncated", mail = "mail" }

-- An accessor's first two answers, or nil where it is missing or raises.
function lay.ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, first, second = pcall(fn, BBB, ...)
    if not ok then return nil end
    return first, second
end

-- The client's connected realms can become readable without a change to the roster.
function lay.markets(model)
    if not BBB.Warband then return nil end
    local me, markets = lay.ask("GetCharacterKey"), {}
    for _, c in ipairs(model.characters or {}) do
        if not c.current then
            markets[#markets + 1] = lay.ask("RetailHoldingMarket", me, c.key) or "unknown"
        end
    end
    return table.concat(markets, ",")
end

-- Every key is written, nil included, because `out` is reused.
function lay.reading(model, out)
    local ask = lay.ask
    out.pricesOn = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
    out.ledgerOn = BBB.LEDGER_ENABLED ~= false
    out.ledger = ask("LedgerRevision")
    out.gold = ask("LocalGoldNow")
    -- Asked only where the page drew prices: with prices switched off the page makes no price call
    -- at all.
    out.deadline, out.openEnded = nil, nil
    if out.pricesOn and lay.priced(model) then
        out.deadline, out.openEnded = ask("PriceSurfaceExpiresAt")
    end
    out.scanAt = ask("LastScanSavedAt")
    out.autoscan = ask("AutoscanEnabled")
    out.sweeps = ask("ScanSweepAllowed")
    out.unwritten = ask("CollectionPolicyUnwritten")
    out.standalone = ask("IsStandalone")
    out.delivered = ask("PricesDeliveredWithoutScan")
    local info = BBB.appInfo
    out.app = type(info) == "table" and info.appVersion or nil
    local plan = ask("WorkflowPlanState")
    if type(plan) ~= "table" then plan = {} end
    out.planStatus, out.planSequence = plan.status, plan.planSequence
    out.planExpires, out.planTasks = plan.expiresAt, plan.taskCount
    -- The clock format, and the player's local day, which need not turn with the server's hour.
    out.clock = nil
    if type(UI.ClockMilitary) == "function" then
        local ok, military = pcall(UI.ClockMilitary)
        if ok then out.clock = military end
    end
    local now = ask("ServerNow")
    out.day = nil
    if type(now) == "number" and type(BBB.LocalDayIndex) == "function" then
        local ok, day = pcall(BBB.LocalDayIndex, now)
        if ok then out.day = day end
    end
    out.ended = lay.ended(model, now)
    local asker = ask("OwnedAuctionsState")
    out.posted = type(asker) == "table" and (tonumber(asker.pendingCreated) or 0) > 0
    -- A realm or character that cannot be read: the fault and the missing parts.
    local identity = ask("IdentityHealth")
    out.identity = type(identity) == "table" and (tostring(identity.fault) .. ":"
        .. table.concat(type(identity.missing) == "table" and identity.missing or {}, ",")) or nil
    -- A sale leaves the card when its mail is due, without a notice.
    local coming = ask("SaleNoticesComing")
    out.coming = type(coming) == "table" and (tostring(coming.count) .. ":" .. tostring(coming.copper)
        .. ":" .. tostring(coming.nextDue)) or nil
    -- Learning or dropping Disenchant changes what bound items are worth, without a notice.
    out.disenchant = ask("DisenchantKnownState")
    out.markets = lay.markets(model)
    lay.own(out)
    return out
end

-- A count that rises when the clock alone ends a listing: one more reading and time-left band is
-- over (`BBB.OwnedAuctionEnded`), or `auctions.turns` has passed. Listings without a reading time
-- answer a new table, which never compares equal, so the page is read again.
function lay.ended(model, now)
    local rule = BBB.OwnedAuctionEnded
    if type(rule) ~= "function" or type(model) ~= "table" then return nil end
    local items = type(model.items) == "table" and model.items or {}
    local auctions = type(model.auctions) == "table" and model.auctions or {}
    local per = items.perCharacter
    if type(per) ~= "table" then
        if (tonumber(auctions.count) or 0) > 0 then return {} end
        return 0
    end
    local turns = tonumber(auctions.turns)
    local over = turns ~= nil and type(now) == "number" and now >= turns and 1 or 0
    for _, detail in pairs(per) do
        local parts = type(detail) == "table" and detail.parts or nil
        local listing = type(parts) == "table" and parts.auctions or nil
        if type(listing) == "table" then
            for timeLeft = 1, 4 do
                local ok, done = pcall(rule, timeLeft, listing.at, now)
                if ok and done == true then over = over + 1 end
            end
        end
    end
    return over
end

-- A corrupt database raises on this read, so callers use pcall.
function lay.account()
    local global = BBB.db.global
    return global, global.characters
end

-- The playing character's stored row, which Mail.lua changes without a notice, and whether the
-- account's capped summaries hold that character yet: its first summary can push another character
-- out.
function lay.own(out)
    local ok, global, roster = pcall(lay.account)
    if not ok or type(global) ~= "table" then global, roster = nil, nil end
    if type(roster) ~= "table" then roster = nil end
    local key = lay.ask("GetCharacterKey")
    if type(key) ~= "string" then key = nil end
    local row = roster ~= nil and key ~= nil and roster[key] or nil
    if type(row) ~= "table" then row = nil end
    out.roster, out.row = roster, row
    for reading, field in pairs(lay.ROW) do out[reading] = row and row[field] end
    local summaries = global and rawget(global, "dashboard") or nil
    local rollup = type(summaries) == "table" and rawget(summaries, "rollup") or nil
    local items = type(summaries) == "table" and rawget(summaries, "items") or nil
    out.ownSummary = type(rollup) == "table" and key ~= nil and rollup[key] ~= nil
    out.ownItems = type(items) == "table" and key ~= nil and items[key] ~= nil
end

-- Whether the model on screen still holds, so the page can be shown without reading the stores.
function lay.fresh()
    local model, mark = view.model, view.mark
    if model == nil or mark == nil or view.dirty or lay.rangeMoved(model) then return false end
    view.reread = view.reread or {}
    local now = lay.reading(model, view.reread)
    for _, key in ipairs(lay.MARKED) do
        if now[key] ~= mark[key] then return false end
    end
    local deadline = tonumber(mark.deadline)
    if deadline ~= nil then
        local ok, at = false, nil
        if type(BBB.ServerNow) == "function" then ok, at = pcall(BBB.ServerNow, BBB) end
        if not ok or type(at) ~= "number" or at >= deadline then return false end
    end
    return true
end

-- Shows the held model again with current ages. The To do badges follow the sidebar's own pass,
-- which runs after every showing (`BBB:NotifyDashboardTodo`).
function lay.reopen()
    local model = view.model
    view.dirty, view.opening = false, nil
    lay.earn(model, true)
    lay.ages(model)
    view.reopens = (view.reopens or 0) + 1
    return true
end

-- Prices, a policy or a scan landed: the next showing reads the stores. The shell repaints an open
-- page itself.
function lay.sourcesMoved()
    view.dirty = true
end

-- One run per `slot` for all calls inside `delay`. Without a timer it runs at once, because a stale
-- page is worse than an early repaint.
function lay.later(slot, delay, run)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        run()
        return true
    end
    if view.pending[slot] then return false end
    view.pending[slot] = true
    local ok = pcall(timer.After, delay, function()
        view.pending[slot] = nil
        run()
    end)
    if not ok then
        view.pending[slot] = nil
        run()
    end
    return true
end

--- Joins all notices inside `delay` into one repaint. `layoutOnly` lays the page out without
--- reading the stores.
function BBB:ScheduleDashboardRefresh(slot, delay, layoutOnly)
    if view.container == nil then return false end
    return lay.later(slot, delay, function()
        if view.container == nil then return end
        if layoutOnly and view.model ~= nil then
            lay.pass()
        else
            BBB:RefreshDashboardView()
        end
    end)
end

-- What the To do card shows, as one string to compare.
function lay.todoKey(todo)
    if type(todo) ~= "table" then return "" end
    local parts = {}
    for _, row in ipairs(type(todo.rows) == "table" and todo.rows or {}) do
        parts[#parts + 1] = ("%s=%s:%s"):format(tostring(row.section), tostring(row.state),
            tostring(row.count))
    end
    local plan = type(todo.plan) == "table" and todo.plan or {}
    parts[#parts + 1] = ("plan=%s:%s:%s"):format(tostring(plan.status), tostring(plan.sequence),
        tostring(plan.expiresAt))
    return table.concat(parts, ";")
end

-- Repaints the To do card alone when a sidebar badge moves, reading no store. The gold chart is
-- drawn again only where the card's new height took room from its plot.
function lay.todoPass()
    local model = view.model
    -- Without a timer a notice runs inside the call that raised it, so a badge read could start a
    -- second pass.
    if view.container == nil or model == nil or view.todoBusy then return false end
    if type(BBB.DashboardTodo) ~= "function" then return BBB:RefreshDashboardView() end
    view.todoBusy = true
    local ok, todo = pcall(BBB.DashboardTodo, BBB)
    local painted = false
    if ok and type(todo) == "table" and lay.todoKey(todo) ~= lay.todoKey(model.todo) then
        model.todo = todo
        pcall(lay.paintTodo, model)
        pcall(paintStatus, model)
        pcall(layout)
        if lay.goldMoved() then pcall(paintGold, model) end
        pcall(armPlanExpiry, model)
        view.todoPaints = (view.todoPaints or 0) + 1
        painted = true
    end
    view.todoBusy = false
    return painted
end

-- A hidden page is only marked, and repaints when it is next shown.
local function visible()
    local ok, shown = call(view.container, "IsVisible")
    return ok and shown == true
end

-- The To do card of Retail and WoW Forever alone again, from the model on screen: what earns gold
-- has been read, an item's name came, or the pointer left a card that had lines to change.
function lay.todoMoved()
    local model = view.model
    if view.container == nil or model == nil or not view.now then return false end
    if not visible() then
        view.dirty = true
        return false
    end
    pcall(lay.paintTodo, model)
    pcall(paintStatus, model)
    pcall(layout)
    if lay.goldMoved() then pcall(paintGold, model) end
    -- The page's own arm stands, unless this card's figures are the first or the last to need one.
    if (view.retractionArmed == true) ~= lay.priced(model) then armRetraction(model) end
    view.todoPaints = (view.todoPaints or 0) + 1
    return true
end

notice = function(slot)
    if view.container == nil then return false end
    if not visible() then
        view.dirty = true
        return false
    end
    return BBB:ScheduleDashboardRefresh(slot, NOTIFY_DEBOUNCE)
end

function BBB:NotifyDashboardSeries() return notice("series") end
function BBB:NotifyDashboardLedger() return notice("ledger") end
--- An item reading changed (Dashboard.lua): Crafting counts the same goods.
function BBB:NotifyDashboardItems()
    if type(self.CraftGoodsRead) == "function" then pcall(self.CraftGoodsRead, self) end
    return notice("items")
end
--- A sidebar badge moved, and the To do card shows the same ones. Waits a frame, because one click
--- can move many badges.
function BBB:NotifyDashboardTodo()
    if view.container == nil then return false end
    if not visible() then
        view.dirty = true
        return false
    end
    return lay.later("todo", 0, lay.todoPass)
end

function BBB:SetDashboardRange(id)
    if type(id) ~= "string" or RANGE_BY_ID[id] == nil then return false end
    if view.range == id then return false end
    lay.closePicker()
    view.range = id
    if type(self.StoreDashboardView) == "function" then self:StoreDashboardView("range", id) end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

--- Retail and WoW Forever only.
function BBB:SetDashboardChart(id)
    if BBB.FIRST_OPEN ~= true or (id ~= "gold" and id ~= "value") then return false end
    if view.chartId == id then return false end
    lay.closePicker()
    view.chartId = id
    local group = view.gold and view.gold.chart
    if group ~= nil and group:Selected() ~= id then group:Select(id, true) end
    if type(self.StoreDashboardView) == "function" then self:StoreDashboardView("chart", id) end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

--- `key` is "all" or one character's key.
function BBB:SetDashboardScope(key)
    if type(key) ~= "string" or key == "" then return false end
    lay.closePicker()
    if view.scope == key then return false end
    view.scope = key
    if type(self.StoreDashboardView) == "function" then self:StoreDashboardView("scope", key) end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

-- ── The scope picker ────────────────────────────────────────────────────────

-- `UI.PopupList` closes itself on a press elsewhere or on Escape. It lists every character, because
-- the Characters table has no room for all of them.
function lay.pickerInset()
    local t = UI.Theme
    if type(t) == "table" and type(t.space) == "function" then
        local ok, units = pcall(t.space, "md")
        if ok and type(units) == "number" and units > 0 then return units end
    end
    return 8
end

-- Fills one row: the character's gold in whole gold, or in silver where there is less than one.
function lay.pickerRow(row, item)
    row.scopeKey, row.text = item.scopeKey, row.caption
    lay.hearRightClick(row)
    if row.gold == nil then
        row.gold = newLabel(row, "small", "text.mid", "RIGHT", { width = 60 })
        call(row.gold, "SetPoint", "RIGHT", row, "RIGHT", -lay.pickerInset(), 0)
    end
    setValue(row.gold, item.gold)
end

-- Names from disk go through the row's sanitized route.
function lay.pickerWords(row, item)
    if item.untrusted ~= nil then return call(row, "SetUntrusted", item.untrusted) end
    return call(row, "SetWords", item.text)
end

function lay.pickerNeed(row, most)
    local gold = 0
    if lay.hasText(row.gold) then gold = math.ceil(textWidth(row.gold, most)) end
    return textWidth(row.caption), gold
end

function lay.pickerPick(_, item)
    return BBB:SetDashboardScope(item.scopeKey)
end

-- A whole number of pixels under the field, set again at each opening because the UI scale may have
-- changed.
function lay.hangPicker(popup, scope)
    local gap = 2
    local t = UI.Theme
    if type(t) == "table" and type(t.snap) == "function" then
        local ok, snapped = pcall(t.snap, scope, gap)
        if ok and type(snapped) == "number" and snapped > 0 then gap = snapped end
    end
    if popup._gap == gap then return end
    popup._gap = gap
    call(popup, "ClearAllPoints")
    call(popup, "SetPoint", "TOPRIGHT", scope, "BOTTOMRIGHT", 0, -gap)
end

function lay.buildPicker(header)
    local scope = header and header.scope
    if scope == nil or type(UI.PopupList) ~= "function" then return nil end
    header.popup = UI.PopupList(scope, {
        width = POPUP_MIN_W, maxRows = SCOPE_ROWS,
        bindRow = lay.pickerRow, onPick = lay.pickerPick,
    })
    if header.popup ~= nil then lay.hangPicker(header.popup, scope) end
    return header.popup
end

-- As wide as its widest row. A list that scrolls measures every item through its first row, so no
-- row outgrows it later. Answers whether that row was borrowed.
function lay.sizePicker(popup, items)
    local rows = popup.rows
    local inset = lay.pickerInset()
    local most = math.max(POPUP_MIN_W, math.floor((view.canvasWidth or 676) - 8))
    local probe = #items > popup:VisibleRows() and rows[1] or nil
    local widest, goldW = 0, 0
    for i = 1, probe and #items or popup:VisibleRows() do
        local row = probe or rows[i]
        if probe ~= nil then
            lay.pickerWords(probe, items[i])
            lay.pickerRow(probe, items[i])
        end
        if row ~= nil then
            local name, gold = lay.pickerNeed(row, most)
            if name > widest then widest = name end
            if gold > goldW then goldW = gold end
        end
    end
    local goldRoom = goldW > 0 and (goldW + 12) or 0
    local bar = probe and (tonumber(UI.SCROLLBAR_WIDTH) or 0) or 0
    -- The list's own margin, read from where its first row stands.
    local edge = 0
    if rows[1] ~= nil then
        local ok, _, _, _, x = pcall(rows[1].GetPoint, rows[1], 1)
        if ok and type(x) == "number" and x > 0 then edge = x end
    end
    local width = math.min(most,
        math.max(POPUP_MIN_W, math.ceil(widest + 2 * inset + goldRoom + 2 * edge + bar)))
    popup.width = width
    call(popup, "SetWidth", width)
    for i = 1, #rows do
        local row = rows[i]
        call(row, "SetWidth", width - 2 * edge - bar)
        if row.gold ~= nil then
            call(row.gold, "SetWidth", math.max(1, goldW))
            row.gold._pw = math.max(1, goldW)
        end
        -- The name stops short of the gold column.
        local right = inset + (lay.hasText(row.gold) and goldRoom or 0)
        if row._nameRight ~= right then
            row._nameRight = right
            call(row.caption, "ClearAllPoints")
            call(row.caption, "SetPoint", "LEFT", row, "LEFT", inset, 0)
            call(row.caption, "SetPoint", "RIGHT", row, "RIGHT", -right, 0)
        end
    end
    if type(popup.surface) == "table" and type(popup.surface.Recut) == "function" then
        pcall(popup.surface.Recut, popup.surface)
    end
    return probe ~= nil
end

-- Opens the list on the chosen character, centred where it stands further down.
function lay.fillPicker(popup)
    local chars = type(BBB.DashboardCharacters) == "function" and BBB:DashboardCharacters() or {}
    local onePlace = sharesOnePlace(chars)
    local items = { { id = "all", scopeKey = "all", text = TEXT.scopeAll } }
    local at = 1
    for i = 1, #chars do
        local c = chars[i]
        items[#items + 1] = { id = c.key, scopeKey = c.key, untrusted = listedName(c, onePlace),
            gold = type(c.gold) == "number" and flowMark(c.gold) or nil }
        if c.key == view.scope then at = #items end
    end
    popup:SetItems(items, view.scope)
    local borrowed = lay.sizePicker(popup, items)
    local shown = popup:VisibleRows()
    local first = at > shown and (at - math.ceil(shown / 2)) or 0
    -- Binds the first row again where measuring borrowed it.
    if not popup:ScrollTo(first) and borrowed then popup:Select(popup:Selected()) end
end

-- Closes the picker and the Forget menu without the sound the player's own close makes.
function lay.closePicker()
    local popup = view.header and view.header.popup
    if popup ~= nil then popup:Close() end
    if view.forgetMenu then view.forgetMenu:Close() end
end

--- Answers whether the list is open now.
function BBB:ToggleDashboardScopePicker()
    local popup = view.header and view.header.popup
    if popup == nil then return false end
    if popup:IsOpen() then
        popup:Toggle()
        return false
    end
    lay.hangPicker(popup, view.header.scope)
    lay.fillPicker(popup)
    return popup:Toggle() == true
end

-- ── Forgetting a character (Retail and WoW Forever) ─────────────────────────

-- A right-click on a character's row opens a menu headed by the row's own words, which tell two
-- characters of one name apart. Forgetting takes two presses: the second counts only after a
-- moment, so a double-click cannot forget, and not for long.
lay.FORGET_MIN_SECONDS = 0.4
lay.FORGET_MAX_SECONDS = 10

-- Never the character being played, and only where OwnCharacters.lua is loaded.
function lay.forgettable(c)
    return type(BBB.ForgetCharacter) == "function" and type(UI.Menu) == "function"
        and type(c) == "table" and c.current ~= true
end

-- Adds the right-click. The row's own handler still gets only the left one.
function lay.hearRightClick(row)
    if type(row) ~= "table" or row._rightClick or type(BBB.ForgetCharacter) ~= "function" then return end
    local ok, click = call(row, "GetScript", "OnClick")
    if not ok or type(click) ~= "function" then return end
    row._rightClick = true
    call(row, "RegisterForClicks", "LeftButtonUp", "RightButtonUp")
    call(row, "SetScript", "OnClick", function(self, button, ...)
        if button == "RightButton" then return lay.askForget(self.scopeKey) end
        return click(self, button, ...)
    end)
end

function lay.askForget(key)
    if type(BBB.DashboardCharacters) ~= "function" then return false end
    local chars = BBB:DashboardCharacters()
    for _, c in ipairs(chars) do
        if c.key == key and lay.forgettable(c) then
            if view.forgetMenu == nil then view.forgetMenu = UI.Menu(view.container, {}) or false end
            if not view.forgetMenu then return false end
            view.container.forgetMenu = view.forgetMenu
            view.forgetAsk = { key = key, name = listedName(c, sharesOnePlace(chars)) }
            return view.forgetMenu:Open(lay.forgetEntries(view.forgetAsk))
        end
    end
    return false
end

function lay.forgetEntries(asked)
    return { { kind = "title", text = asked.name },
        { text = asked.armed and TEXT.forgetAgain or TEXT.forget, keepOpen = true,
            onPress = function() lay.pressForget(asked) end } }
end

function lay.pressForget(asked)
    local now = tonumber(BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime"))))
    if asked.armed then
        local age = now and asked.at and now - asked.at or nil
        if age ~= nil and age < lay.FORGET_MIN_SECONDS then return end
        if age == nil or age <= lay.FORGET_MAX_SECONDS then
            view.forgetMenu:Close()
            return BBB:ForgetDashboardCharacter(asked.key)
        end
    end
    asked.armed, asked.at = true, now
    view.forgetMenu:Rebind(lay.forgetEntries(asked))
    UI.ExpireConfirmation(asked, lay.FORGET_MAX_SECONDS, function()
        asked.armed, asked.at = nil, nil
        if view.forgetAsk == asked and view.forgetMenu:IsOpen() then
            view.forgetMenu:Rebind(lay.forgetEntries(asked))
        end
    end)
end

--- Where the forgotten character was the one shown, the page goes back to all characters.
function BBB:ForgetDashboardCharacter(key)
    if type(self.ForgetCharacter) ~= "function" or not self:ForgetCharacter(key) then return false end
    if view.scope == key then return self:SetDashboardScope("all") end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

-- For diagnostics and tests: what a chart's last draw did.
BBB._seams.DashboardPlotState = function(id)
    local record = view.plots and view.plots[id]
    if record == nil then return nil end
    local card = id == "gold" and view.gold or view.flow
    local plot = card and card.plot
    -- Each flow bar's slot in plot units, copied.
    local slots = nil
    if id == "flow" and type(record.edges) == "table" then
        slots = {}
        for i = 1, record.points or 0 do
            local edge = record.edges[i]
            if edge then slots[i] = { x = edge.x, w = edge.w } end
        end
    end
    return {
        slots = slots,
        points = record.points or 0, shown = record.shown or 0, hidden = record.hidden or 0,
        redraws = record.redraws or 0, min = record.min, max = record.max,
        axisMin = record.axisMin, axisMax = record.axisMax, step = record.step,
        width = plot and plot._pw or nil, columnWidth = record.columnWidth,
        deferred = record.deferred == true, labels = record.labels,
        segments = record.segmentsDrawn, zeroY = record.zeroY,
        maxUp = record.maxUp, maxDown = record.maxDown,
        -- The gold chart's risers, whether its fill is a band, and its vertical lines.
        risers = record.risers, band = record.band, eventMarks = record.eventMarks,
        -- Which of the flow chart's scale marks are shown.
        markUp = record.markUp, markDown = record.markDown, markZero = record.markZero,
        pool = plot and plot.columns and #plot.columns or (plot and plot.up and #plot.up) or 0,
        lines = plot and plot.segments and #plot.segments or 0,
    }
end

BBB._seams.DashboardHoverState = function()
    local hover = view.hover
    if type(hover) ~= "table" then return {} end
    return { chart = hover.chart, index = hover.index, bucket = hover.bucket,
        copper = hover.copper, event = hover.event }
end

-- For diagnostics and tests: state that no frame shows.
BBB._seams.DashboardViewState = function()
    local content = view.content
    return {
        range = view.range, scope = view.scope, paints = view.paints or 0,
        -- The player's choice, and what the last paint drew.
        chart = view.chartId, chartShown = view.goldShows,
        agePaints = view.agePaints or 0,
        -- Showings that reused the model on screen.
        reopens = view.reopens or 0,
        marked = lay.MARKED,
        todoPaints = view.todoPaints or 0,
        kpiFace = view.kpiFace or "numLarge", kpiAcross = view.kpiAcross,
        -- Tight coins, on the strip and on the whole page.
        kpiTight = view.kpiTight == true, moneyTight = view.moneyTight == true,
        kpiSmall = view.kpiSmall == true,
        hovering = view.hover ~= nil, retraction = view.retractionArmed == true,
        content = content and {
            height = content.height, host = content.host, width = content.width,
            columns = content.columns, scrollMax = content.scrollMax or 0,
            -- The current position: a wheel turn moves the page without a layout.
            scrollOffset = view.scrollOffset or content.scrollOffset or 0,
            fits = content.host == nil or content.height <= content.host,
        } or nil,
    }
end

function BBB:DashboardRangeText(id)
    local range = type(id) == "string" and RANGE_BY_ID[id] or nil
    if range == nil then return nil end
    local ok, text = pcall(range.text)
    if ok and type(text) == "string" then return text end
    return nil
end

-- The page's blocks, declared: each is a card or a tile the section builds. The player's auctions
-- are a card of the Classic page alone.
local BLOCK_IDS = { "gold", "change", "profit", "value", "flow", "top", "recent", "auctions",
    "todo", "sync", "characters" }

function BBB:DashboardBlockIds()
    local out = {}
    for _, id in ipairs(BLOCK_IDS) do
        if id ~= "auctions" or BBB.FIRST_OPEN ~= true then out[#out + 1] = id end
    end
    return out
end

-- ── The registration seam ───────────────────────────────────────────────────

local entry = {}

entry.build = function(container, win)
    return buildSection(container, win)
end

local function pinState(variant)
    local win = view.window
    if win == nil or type(win.SetSectionState) ~= "function" then return false end
    local ok, pinned = pcall(win.SetSectionState, win, SECTION_ID, variant)
    return ok and pinned or false
end

-- Reuses the model on screen where it still holds.
entry.activate = function()
    if view.gold == nil or view.tiles == nil then
        pinState("error")
        return false
    end
    if view.now and view.todo ~= nil then UI.DashboardTodo.opened(view.todo) end
    if lay.fresh() then return lay.reopen() end
    view.dirty, view.opening = false, true
    return BBB:RefreshDashboardView()
end

-- Called when data lands while the page is open, so it always reads the stores.
entry.refresh = function()
    if view.gold == nil or view.tiles == nil then
        pinState("error")
        return false
    end
    view.dirty = false
    return BBB:RefreshDashboardView()
end

entry.deactivate = function()
    for _, card in ipairs({ view.gold, view.flow }) do
        if card and card.hover then hoverLeave(card.hover) end
    end
    lay.closePicker()
    lay.closeGoal()
    if view.now then BBB:EarnNowStop() end
    if view.container ~= nil and type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.container)
    end
    view.retractionArmed = false
    view.drawnUntil = nil
    return true
end

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end

-- Registered at load so `/bbb verify` lists the page as available. A second registration raises,
-- hence the pcall.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "dashboard")
end
