-- UI/ViewDashboard.lua — the shell's Dashboard section, driven by one range (1, 3, 7 or 30
-- days) and one scope: the header band (pinned), the KPI strip, the gold chart, flow and
-- top items, auctions / to do / prices and sync, recent trades, and the characters table.
-- It draws ONE model, `BBB:DashboardModel` (the read `/bbb dashboard` prints), and reads
-- no store of its own. Prices only for what the player holds, through the model's quote
-- reads, each beside its source and age, with one retraction armed at the window's end.
-- Every widget is built once (pools sized at build); nothing ticks except a chart's hover;
-- a gap is never a zero. Handles are mirrored on the container for the price fence's walk.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved at CALL time: every `UI/*.lua` loads
-- before `Locales\enUS.lua`, so a string captured here would be nil for the session.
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
-- A table's header band (the List's convention: one raised band across the well's top,
-- small text.mid captions on the cells' grid), one row high.
local HEAD_H = 20
local GOLD_PLOT_H = 128
local FLOW_PLOT_H = 96
local XLABEL_H = 12
-- A chart stands in a well under its card's title: floor over the plot (chart.FLOW_TOP,
-- chart.GOLD_TOP), the time labels under it and two units under those; each floor no
-- deeper than its marks need, so the cards under the charts stay above the fold.
-- The flow card: that well, then Sold / Spent / Fees under it.
local PAIR_H = PAD + TITLE_H + 6 + 4 + FLOW_PLOT_H + 4 + XLABEL_H + 2 + 4 + 2 * LINE_H + PAD
-- The gold card ends a rim's width under its well.
local GOLD_H = PAD + TITLE_H + 6 + 8 + GOLD_PLOT_H + 4 + XLABEL_H + 2 + 4
local RECENT_ROWS = 6
-- The pool: the model keeps eight, and the card shows as many as its height holds.
local TOP_ROWS = 6
local TODO_ROWS = 5
local CHAR_ROWS = 10
local SCOPE_ROWS = 12
-- The scope field and its picker at their narrowest; both grow to hold their names.
local SCOPE_MIN_W = 150
local POPUP_MIN_W = 180
local TRIO_LINES = 4
-- A status card at its shortest: its title and two lines. The trio row stands as tall
-- as the tallest card's own content, never under this.
local TRIO_MIN_H = PAD + TITLE_H + 8 + 2 * LINE_H + PAD
-- Under this canvas width the page is one column: the KPIs go two by two and every
-- card takes the whole width (the in-game overhaul spec's 600-unit rule).
local ONE_COLUMN_BELOW = 600
-- Between the page and the scrollbar's band (spec 1.3's list gutter), so a card's
-- right edge never doubles the bar's own edge.
local GUTTER = 8

-- The pools: the widest series each chart draws. The gold chart's week of hours is
-- 168 buckets; the flow chart's widest is one bar a day for thirty days, or one an
-- hour for a day, whichever is more.
local GOLD_COLUMNS = 168
local FLOW_BARS = 30
local GRID_LINES = 5
local X_LABELS = 7

local HOVER_THROTTLE = 0.05
local NOTIFY_DEBOUNCE = 1
local RESIZE_DEBOUNCE = 0.1
local SCROLL_WHEEL_ROWS = 3
local WHITE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

-- ── The words, each a resolver holding its literal key and fallback ──────────
--
-- One-line functions rather than values: the locale table does not exist when this
-- file loads, and test_locales' scanner reads a literal key beside its literal
-- fallback at a resolver call.

local TEXT = {
    title = function() return label("UI_NAV_DASHBOARD", "Dashboard") end,
    scopeAll = function() return label("UI_DASH_SCOPE_ALL", "All characters") end,
    kpiGold = function() return label("UI_DASH_GOLD", "Gold") end,
    kpiChange = function() return label("UI_DASH_KPI_CHANGE", "Change") end,
    kpiProfit = function() return label("UI_DASH_KPI_PROFIT", "Net") end,
    kpiValue = function() return label("UI_DASH_KPI_VALUE", "Item value") end,
    noHistory = function() return label("UI_DASH_KPI_NO_HISTORY", "No history yet") end,
    -- The change tile's short twin of goldPastHorizon, for a tile a quarter wide.
    pastHorizon = function(days)
        return BBB.FormatLabel("UI_DASH_KPI_PAST_HORIZON", "Balance over %d days old", days)
    end,
    valueOff = function()
        return label("UI_DASH_VALUE_OFF", "Prices are switched off in the addon")
    end,
    -- An install the desktop app delivers, scan or none.
    valueClosed = function()
        return label("UI_DASH_VALUE_CLOSED", "No prices right now: they arrive from the desktop app")
    end,
    valueClosedScan = function()
        return label("UI_DASH_VALUE_CLOSED_SCAN", "No prices right now: scan the auction house")
    end,
    valueEmpty = function() return label("UI_DASH_VALUE_EMPTY", "Nothing counted yet") end,
    valueNoPool = function() return label("UI_DASH_VALUE_NO_POOL", "No prices for this realm") end,
    valueNotHere = function()
        return label("UI_DASH_VALUE_NOT_HERE", "Not priced at this auction house")
    end,
    unreadable = function() return label("UI_DASH_BLOCK_UNREADABLE", "Could not be read") end,
    ledgerUnrecorded = function()
        return label("UI_DASH_LEDGER_UNRECORDED", "Recorded once the desktop app is connected")
    end,
    ledgerOff = function() return label("UI_DASH_LEDGER_OFF", "Transaction recording is off") end,
    -- The standalone ledger past its warning share (Dashboard.lua's ledger block
    -- `nearFull`, the percent), as a clause beside the trades, or nil.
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
    -- The carry rule (Dashboard.lua goldBlock), stated where the chart's newest point
    -- leans on it, then who that point leaves out by name.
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
    -- The hover's words on a bucket where a character comes into the total or leaves it.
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
    -- Under the chart wherever a roster rule is drawn: what the vertical line means.
    goldRules = function()
        return label("UI_DASH_GOLD_RULES",
            "A vertical line marks where a character joins or leaves the total.")
    end,
    -- Where every bucket of the range is past that horizon: why the chart is empty.
    goldPastHorizon = function(days)
        return BBB.FormatLabel("UI_DASH_GOLD_PAST_HORIZON",
            "The chart leaves out balances older than %d days.", days)
    end,
    -- The item value chart's words (Retail and WoW Forever): what a point is, the carry
    -- rule, an empty chart, its rules and hover, and why no history is kept.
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
    flowTitle = function() return label("UI_DASH_FLOW_TITLE", "Sales and purchases") end,
    sold = function() return label("UI_DASH_SOLD", "Sales") end,
    spent = function() return label("UI_DASH_SPENT", "Purchases") end,
    fees = function() return label("UI_DASH_FEES", "Fees and deposits") end,
    -- A bar's money out is purchases and the house's cut together (Dashboard.lua
    -- ledgerBlock), so its hover says so rather than borrowing the footer's "Purchases".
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
    -- The same press while the page shows more than the character playing: the Ledger
    -- is that character's record alone, so the press names whose.
    openLedgerPlaying = function(name)
        return BBB.FormatLabel("UI_DASH_OPEN_LEDGER_OF", "Open %s's ledger", name)
    end,
    -- Another character's Recent row, on its hover: the click opens nothing here.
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
    -- Sale gold on its way to the mailbox (SaleNotices.lua): the character playing's alone.
    comingTitle = function() return label("UI_DASH_COMING_TITLE", "Gold on the way") end,
    comingTotal = function() return label("UI_DASH_COMING_TOTAL", "After the cut") end,
    comingSales = function() return label("UI_DASH_COMING_SALES", "Sales") end,
    comingNext = function() return label("UI_DASH_COMING_NEXT", "Next arrives") end,
    statusTitle = function() return label("UI_DASH_STATUS_TITLE", "Prices and sync") end,
    -- Two names for two ages: the price data's (on WoW Forever, the delivery's "last
    -- scanned") and the player's own sweep's, which "Prices" over "Your last scan"
    -- read as one contradicting the other.
    prices = function() return label("UI_DASH_STATUS_PRICES", "Price data") end,
    lastScan = function() return label("UI_DASH_STATUS_SCAN", "Your own scan") end,
    app = function() return label("UI_DASH_STATUS_APP", "Desktop app") end,
    noneOpen = function() return label("UI_DASH_STATUS_NONE_OPEN", "None right now") end,
    unpricedHead = function() return label("UI_DASH_VALUE_UNPRICED_HEAD", "Without a price") end,
    scopeNote = function()
        return label("UI_DASH_SCOPE_NOTE", "All characters on this game version.")
    end,
    scopeHint = function(name)
        return BBB.FormatLabel("UI_DASH_SCOPE_HINT", "Click to show only %s.", name)
    end,
    -- The same hint where the row also offers Forget, and the two presses of its menu.
    scopeForgetHint = function(name)
        return BBB.FormatLabel("UI_DASH_SCOPE_FORGET_HINT",
            "Click to show only %s, right-click to forget.", name)
    end,
    forget = function() return label("UI_DASH_FORGET", "Forget") end,
    forgetAgain = function() return label("UI_DASH_FORGET_AGAIN", "Press again to forget") end,
    off = function() return label("UI_DASH_STATUS_OFF", "Switched off") end,
    notConnected = function() return label("UI_DASH_STATUS_NO_APP", "Not connected") end,
    -- Beside the "Desktop app" line name, on an install no desktop app has ever
    -- written: the addon runs on its own there, which "not connected" made sound
    -- like a fault.
    standalone = function() return label("UI_DASH_STATUS_STANDALONE", "Not in use") end,
    -- The app has written this install; nothing says it is running now.
    connected = function() return label("UI_DASH_STATUS_APP_ON", "Set up") end,
    -- An identity that cannot key an upload (Notices.lua): the warning row and its hover,
    -- and the price surfaces' cause while no realm is known.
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
    -- Top items' count column where a row carries both counts ("2 / 1,005").
    colSoldBought = function() return label("UI_DASH_COL_SOLD_BOUGHT", "Sold / bought") end,
    -- The first screen of an account with nothing on it yet: the first steps, each in game.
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
    -- An install the desktop app delivers: the first thing to try is a tooltip.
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
    topHoldings = function() return label("UI_DASH_VALUE_TOP", "Largest holdings") end,
    -- A trade row's item the client has not cached and the ledger kept no name for:
    -- a name's stand-in in a name's place, so capitalised as the Ledger writes it
    -- (UI_LEDGER_ITEM_FALLBACK), since a drill shows the same item on both.
    itemFallback = function(id) return BBB.FormatLabel("UI_DASH_ITEM_FALLBACK", "Item %d", id) end,
    dash = function() return "—" end,
}

-- A count reads in its own number: "1 character", never "1 character(s)". `of`, where
-- larger, is how many there are beside the `n` a total sums.
local function charsText(n, of)
    if type(of) == "number" and of > n then
        return BBB.FormatLabel("UI_DASH_KPI_CHARS_OF", "%d of %d characters", n, of)
    end
    if n == 1 then return BBB.FormatLabel("UI_DASH_KPI_CHARS_ONE", "%d character", n) end
    return BBB.FormatLabel("UI_DASH_KPI_CHARS_MANY", "%d characters", n)
end

-- The client's decimal mark: its DECIMAL_SEPERATOR (Blizzard's own spelling), else the
-- locale table's, else ".". Read at call time, the way BBB.DigitGroupSeparator reads
-- the grouping mark: a "." decimal beside a "." thousands mark (deDE, itIT, ptBR) read
-- "+1.4%" as fourteen. A value carrying a digit, or none at all, is not a mark.
local function decimalMark()
    local mark = rawget(_G, "DECIMAL_SEPERATOR")
    if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then
        mark = label("UI_DASH_DECIMAL_MARK", ".")
    end
    if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then return "." end
    return mark
end

-- A percentage change: one decimal, or two when one would round a real move to 0.0,
-- written with the client's own decimal mark.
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

-- An amount inside a sentence, in plain text and short: "3g", "12g 50s" — the zero
-- denominations dropped, the gold grouped. A figure standing on its own is money
-- in the number face (moneyString); one a sentence carries reads as words.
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

-- A full standalone ledger's warning (Dashboard.lua's "full" status): the profit
-- stands, and leaves out this many transactions the store on this computer refused.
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

local function mixedText(age)
    return BBB.FormatLabel("UI_DASH_VALUE_MIXED", "mixed sources · oldest price: %s", age)
end

-- The roster's tail, in `/bbb characters`'s own words (Collectors.lua).
local function moreText(n)
    if n == 1 then return BBB.FormatLabel("CMD_CHAR_MORE_ONE", "… and %d more character", n) end
    return BBB.FormatLabel("CMD_CHAR_MORE_MANY", "… and %d more characters", n)
end

-- The task list by its deadline alone (its sequence number means nothing to a player).
local function planText(deadline)
    if deadline == nil then return label("UI_DASH_SYNC_PLAN_PLAIN", "Task list active") end
    return BBB.FormatLabel("UI_DASH_SYNC_PLAN", "Task list good until %s", deadline)
end

-- The Desktop app line's value: the version alone, beside a name that already says
-- whose it is ("Desktop app  v1.2.0", never "Desktop app  desktop app v1.2.0").
local function appText(version)
    return BBB.FormatLabel("UI_DASH_STATUS_APP_VERSION", "v%s", version)
end

local function dayUtcText(day)
    return BBB.FormatLabel("UI_DASH_DAY_UTC", "%s UTC", day)
end

-- The Ledger section's own Type words, read under the same keys so one kind reads
-- one way on both surfaces.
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

-- A day in the player's own language: each month is a locale key holding the whole short
-- date, day included.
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

-- Place one region at (x, y) from its parent's top-left, and SKIP the call when it is
-- already there: a steady repaint moves nothing and costs no anchor tuple.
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

-- Off-disk text (a character's name, its realm): through the sanitizing sink.
local function setUntrusted(region, text)
    if type(region) ~= "table" or type(region.SetUntrusted) ~= "function" then return false end
    return (pcall(region.SetUntrusted, region, text))
end

local function setValue(region, text)
    if text == nil then return setText(region, nil) end
    return setText(region, function() return text end)
end

-- The width a label's text takes: THE WHOLE STRING, through UI.TextWidth (a modern
-- client's GetStringWidth answers a bounded region's cut width). With `at`, the label is
-- widened to `at` first and left there for the caller to size.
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

local function numberSize(token)
    local t = UI.Theme
    if type(t) == "table" and type(t.font) == "function" then
        local ok, d = pcall(t.font, token or "num")
        if ok and type(d) == "table" and type(d.size) == "number" then return d.size end
    end
    return 12
end

-- The magnitude in table money (every denomination kept), or nil for an amount the one
-- formatter refuses. A page whose tables would spell compact as lists sets every coin
-- against the next figure (view.moneyTight, lay.moneyForm); `tight` asks for that form
-- on one that spaces them.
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

-- A SIGNED amount: the magnitude with a "+" or "-" in front, the sign coloured with
-- the theme's ok / danger state (dichromat-safe through Theme.state) and carried by
-- the CHARACTER as well, so the sign never depends on colour alone. The one
-- formatter refuses a negative by contract, which is why the sign is composed here
-- rather than faked into the number.
local function signedString(copper, size, tight)
    local text = moneyString(copper, size, tight)
    if text == nil then return nil end
    if copper == 0 then return text end
    local r, g, b = stateColor(copper > 0 and "ok" or "danger")
    local sign = copper > 0 and "+" or "-"
    if r == nil then return sign .. text end
    return "|cff" .. hexOf(r, g, b) .. sign .. "|r" .. text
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

-- A whole-gold scale mark for a chart axis, "1,100g": the gold figure of the one
-- formatter's own string, grouped the way every money column groups. Axis marks are
-- the one place a figure is not given to the copper — they mark a scale, and the
-- exact balance is the hover readout's.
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

-- A KPI figure, written so it fits its tile with EVERY DENOMINATION KEPT: the strip sets
-- its coins compact, then a step smaller, goes two across, then steps its figures down to
-- the table's number face, before anything is cut. Only a figure none of that holds falls to the whole
-- gold alone (cut after its gold coin, never rounded), with the exact amount on the
-- tile's hover (fitFigure).
local function wholeGoldOf(text)
    if type(text) ~= "string" then return nil end
    return text:match("^(.-UI%-GoldIcon.-|t)")
end

-- The size the strip's coins are named at, whatever face its figures wear ("numLarge",
-- or "num" where only that fits): the table's own coin (UI.CoinSize), so a headline
-- figure's coins are the ones in the tables under it and stand inside its line, or a
-- step smaller where only that keeps the strip's tiles in a row (lay.kpiStrip).
local function kpiCoinSize(face)
    local size = numberSize(face or view.kpiFace or "numLarge")
    if type(UI.CoinSize) == "function" then size = UI.CoinSize(size) end
    if view.kpiSmall then size = size * 0.8 end
    return math.floor(size + 0.5)
end

local function setFigure(tile, copper, signed, size)
    if type(tile) ~= "table" then return end
    local text = nil
    if type(copper) == "number" then
        -- In the form the strip wears (lay.kpiStrip).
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
        -- Read at twice the tile's room, then given the room: read at the room itself,
        -- a client that bounds the reading by the label's width never finds the
        -- figure wider than its tile.
        local need = textWidth(tile.figure, 2 * width)
        call(tile.figure, "SetWidth", width)
        tile.figure._pw = width
        if need > width then
            setValue(tile.figure, tile.figureShort)
            tile.shortened = true
        end
    end
end

-- The exact amount a shortened figure stands for, sized for a hover line.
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

-- A short date: `utc` for a day bucket (its index already IS the local day, formatted
-- in UTC to read back the same date), local time for an instant.
local function shortDate(epoch, utc)
    local prefix = utc and "!" or ""
    local month = tonumber(formatDate(prefix .. "%m", epoch))
    -- The kit's day and clock (UI/Widgets.lua): no leading zero, and the player's clock.
    local day = UI.DayText and UI.DayText(epoch, prefix) or formatDate(prefix .. "%d", epoch)
    local render = month and MONTH_DAY[month]
    if render and day then return render(day) end
    return ageText(epoch)
end

local function clock(epoch)
    if UI.ClockText then return UI.ClockText(epoch) end
    return formatDate("%H:%M", epoch)
end

-- The label of one bucket of a series, compact enough for an axis: an hour reads as
-- its clock on a one-day range and as its date on a longer one; a day as its date.
local function bucketLabel(series, index, span)
    local seconds = series and tonumber(series.seconds) or nil
    if seconds == nil then return nil end
    local epoch = index * seconds
    if seconds < 86400 then
        if (span or 0) <= 24 then return clock(epoch) end
        return shortDate(epoch, false)
    end
    local day = shortDate(epoch, true)
    if day and not series.labelUtc then return dayUtcText(day) end
    return day
end

-- The hover's own reading of a bucket: the date and, for an hour, the clock.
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

-- An instant on the player's own clock, compact: the clock for today, the date else.
local function whenText(at, now)
    if type(at) ~= "number" then return nil end
    if type(now) == "number" and now - at < 86400 and shortDate(at, false) == shortDate(now, false) then
        return clock(at) or shortDate(at, false)
    end
    return shortDate(at, false)
end

-- ── Building blocks ─────────────────────────────────────────────────────────

-- Defined with the tooltips below; the characters table hooks it at build.
local charTooltip

local function newLabel(parent, font, color, justify, extra)
    local opts = { font = font or "body", color = color or "text.hi", justify = justify or "LEFT" }
    if type(extra) == "table" then
        for k, v in pairs(extra) do opts[k] = v end
    end
    return UI.Label(parent, opts)
end

-- A card: the kit's raised panel, its title in the heading register, and whatever the
-- caller hangs off it.
local function newCard(parent, titleResolver)
    local card = UI.Panel(parent, { width = 200, height = 100 })
    if card == nil then return nil end
    card.title = newLabel(card, "head", "text.head", "LEFT")
    setText(card.title, titleResolver)
    place(card.title, card, PAD, PAD)
    return card
end

local function hookTooltip(frame, build)
    if type(frame) ~= "table" then return end
    call(frame, "EnableMouse", true)
    call(frame, "SetScript", "OnEnter", function(self)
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
    call(frame, "SetScript", "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" then return end
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            -- An owner the client will not name is not ours to hide.
            if ok and owner ~= nil then
                owner = BBB.PlainValue(owner)
                if owner == nil or owner ~= self then return end
            end
        end
        if type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
    end)
end

-- THE HOVERS' REGISTERS, the client's tooltip's own, written through the kit's one
-- writer (UI.TooltipLine) so a line reads the same on the page's tooltips as on every
-- other one in the window:
--
--   head   the tooltip's subject, its white title, with the subject's own figure in
--          white at its right where it has one; a later head names a section of it, in
--          the tooltip's gold line
--   row    a label in the secondary grey beside its figure in white
--   note   an age or a remark in the metadata grey, the dimmest of the three, so a
--          line with no figure reads as a note on the rows above it
--
-- A row or a note that belongs to the row above it is indented one step (`block`).
-- The words carry every fact; the colours only rank them.
local tips = { block = "  " }

-- One line by role; plain where a build has no kit.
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

-- Whether the model's identity shuts the price lookup, so nothing on the page can be
-- priced: "realm" where no realm is known (the one fault Notices.lua gives only then),
-- "character" where the realm is known and the region or faction is not; else nil.
function tips.pricesShut(status)
    local identity = type(status) == "table" and status.identity or nil
    if type(identity) ~= "table" then return nil end
    if identity.fault == "unresolved" or identity.prices == "realm" then return "realm" end
    if identity.prices == "character" then return "character" end
    return nil
end

-- The status card's identity row's hover: what the game does not name, and since when.
function tips.identity(tip)
    local status = type(view.model) == "table" and view.model.status or nil
    local identity = type(status) == "table" and status.identity or nil
    if type(identity) ~= "table" then return false end
    if type(BBB.IdentitySentence) == "function" then
        local ok, sentence = pcall(BBB.IdentitySentence, BBB, identity.fault, identity.prices)
        if ok and type(sentence) == "string" then tips.head(tip, sentence) end
    end
    if type(BBB.IdentityPartsText) == "function" then
        -- A realm the session knows is not unread, though it keys no upload.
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

-- The identity row's name and its warning: a realm no reading names, or one the session
-- knows but cannot confirm, else a character it reads only in part.
function tips.identityRow(identity)
    if identity.fault == "unresolved" or identity.prices == "realm" then
        return TEXT.identityRealm, TEXT.identityUnreadable()
    end
    if identity.fault == "unconfirmed" then
        return TEXT.identityRealm, TEXT.identityUnconfirmed()
    end
    return TEXT.identityCharacter, TEXT.identityPartly()
end

-- The identity row's hover region over line `index` of the status card, or put away.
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

-- A label with the age of its own reading, in the one age form (BBB.AgeAgoText), joined as
-- a meta line joins two facts ("Bags · 6 h ago"). A reading nobody can date names no age.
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

-- A character's name as a list shows it: where it stands after it (Dashboard.lua's `placeText`,
-- its realm, on WoW Forever its ruleset and faction) only where the list spans more than one
-- place. A character whose place is not known says none and counts as no other.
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

local function selectWindowSection(id)
    local win = view.window
    if type(win) ~= "table" or type(win.Select) ~= "function" then return false end
    -- A section the player hid is neither opened nor acted on.
    if type(UI.SectionReachable) == "function" and not UI.SectionReachable(id) then return false end
    return (pcall(win.Select, win, id, true))
end

-- The gold chart's own measures and helpers, and the pixel, glyph and ink helpers every
-- line and mark this page draws goes through, in one table: this file's main chunk sits
-- near Lua 5.1's 200-local ceiling.
local chart = {
    -- Rules down the plot where a character joins or leaves the total, newest first.
    EVENT_MARKS = 8,
    -- Over an axis that does not start at zero, the area is a band this tall under the
    -- edge, down to the lower of a step's two sides: filled to a raised floor, a small
    -- move would read as a doubling.
    BAND = 14,
    -- How near, in plot units, the cursor snaps to a bucket whose roster changed.
    SNAP = 6,
    -- The area's accent under the line where the client draws a vertical gradient (to
    -- nothing at the foot), and the flat fill where it cannot.
    FILL_TOP = 0.22,
    FILL_FLAT = 0.28,
    -- The edge line's thickness, in physical pixels.
    EDGE_PIXELS = 2,
    -- A WELL INSIDE A CARD (a chart's, a table's): a rim's width in from the card's
    -- sides and foot, so what stands in it at the card's padding has six units of floor
    -- beside it, and WELL_FOOT of floor under a table's last row (a rounded corner
    -- never cuts a stripe). A plot starts under the well's top edge by the room its
    -- scale needs: the flow chart's marks hang from the plot's top, the gold chart's
    -- stand centred on its top gridline.
    WELL_X = 4,
    WELL_FOOT = 6,
    FLOW_TOP = 4,
    GOLD_TOP = 8,
}

-- The sunk surface a card's chart or table stands on: the kit's well, a child of the
-- card, so everything on it is built as ITS child and drawn over it. The flat well
-- ground where this build draws no material.
function chart.well(card)
    local well = UI.Frame(card, { material = "well", bg = "bg.well" })
    card.well = well
    return well or card
end

-- A label of a well with nothing to say stands inside it, at a place every well holds
-- (a chart's shortest is its empty sentence's): a region is never left outside the
-- frame it is drawn on.
function chart.park(card, region)
    return place(region, card, PAD, PAD + TITLE_H + 14)
end

-- A CARD WITH NOTHING TO DRAW draws no well: an empty well holding one sentence is a text
-- field's material. `bare` hides the well (and what stands on it) and shows the sentence
-- where one is owed (a reason, a next step), in a line it keeps either way.
function chart.bare(card, bare)
    show(card.well, not bare)
    show(card.empty, bare)
end

-- The sentence of a bare card `width` wide, placed. Answers the height the card needs
-- to hold it, `under` more for what the card keeps beneath it.
function chart.sentence(card, width, under)
    local top = PAD + TITLE_H + 8
    place(card.empty, card, PAD, top, width - 2 * PAD)
    if BBB.FIRST_OPEN and view.firstRun and (card == view.gold or card == view.recent or card == view.flow) then
        local _, words = call(card.empty, "GetText")
        if not words or words == "" then return top + 4 + (under or 0) end
    end
    return top + math.max(LINE_H, math.ceil(textHeight(card.empty))) + (under or 0) + PAD
end

-- A table's head or foot INSIDE A CARD: a band the well's width, rounded with the well
-- on `corners` ("top" or "bottom"), a step up from the well's floor and a step under the
-- card (the chrome band's tone, lit from above). In the card's own tone, which the kit's
-- list wears on the window's ground, it vanishes into the card and leaves its captions
-- under a stray line. Its tone against well and card is its edge: no rule, no lip.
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

-- Every texture this page paints once from a token, with the token, the alpha it asked
-- for and the colour it wears: a host theme can move a token with the page up, and
-- chart.retint paints it again. Weak-keyed; an entry names no frame.
chart.inks = setmetatable({}, { __mode = "k" })

-- Paint `texture` from `token`, at `alpha` or the token's own.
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

-- THE HEADER IS THE KIT'S SECTION BAND, PINNED ABOVE THE SCROLL: row 1 the nav name, row 2
-- the range (UI.ChipGroup) and the scope field. The scope field wears UI.Dropdown's closed
-- control, and its list is the kit's popup list with this page's rows (lay.buildPicker).
local function buildHeader(container)
    if type(UI.SectionHeader) ~= "function" then return nil end
    local header = UI.SectionHeader(container, { titleResolver = TEXT.title })
    if header == nil then return nil end
    header.chips = {}
    if type(UI.ChipGroup) == "function" then
        local specs = {}
        for i = 1, #RANGES do specs[i] = { id = RANGES[i].id, text = RANGES[i].text } end
        -- Each control is the CHILD of the slot it is mounted in, never its sibling,
        -- so the slot's own box cannot read as a frame lying over the control.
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
    -- A tile's caption is its heading: the register a card's title wears.
    tile.caption = newLabel(tile, "small", "text.head", "LEFT")
    setText(tile.caption, captionResolver)
    place(tile.caption, tile, PAD, 7)
    tile.figure = newLabel(tile, "numLarge", "text.hi", "LEFT")
    place(tile.figure, tile, PAD, 22)
    -- Three lines at most: a translated "since" line or a sentence saying why no figure
    -- stands runs past one line of a quarter-width tile, and WoW Forever's value line
    -- (its oldest price's age, then how many items no price reaches) past two in
    -- German or Russian. The strip grows to the tallest sub it holds (`layout`).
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

-- `units` on the nearest pixel boundary at `ratio`. Not Theme.snap: an edge may round
-- to 0, where a size never does.
function chart.edge(units, ratio)
    return math.floor(units * ratio + 0.5) / ratio
end

-- A chart region shown or hidden, LATCHED: only paintGold shows or hides the plot's
-- pooled regions, so a steady repaint costs no client call per bucket.
function chart.shown(region, on)
    if type(region) ~= "table" or region._chartShown == on then return end
    region._chartShown = on
    call(region, on and "Show" or "Hide")
end

-- A pooled region's anchor and size, latched as `place` latches: (x, y) from the plot's
-- bottom-left, then `w` and `h` where given.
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

-- A line this page draws, `pixels` physical pixels thick on `axis` ("h" or "w") and
-- kept on the grid through every re-snap; that many units where the theme has no grid.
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

-- The gold area's fill: the accent fading from FILL_TOP under the line to nothing at the
-- column's foot, through the colour-object gradient call or the older alpha one, each on
-- a white ground the gradient tints; the flat fill where neither draws.
function chart.fill(column, r, g, b)
    if r == nil or type(column) ~= "table" then return false end
    -- A column is a whole number of pixels wide between two snapped edges; drawn by
    -- coverage rather than re-snapped by the client, it keeps that count wherever the
    -- plot's own origin falls.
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
    if type(column.SetGradientAlpha) == "function" and paint(column, 1, 1, 1, 1)
        and call(column, "SetGradientAlpha", "VERTICAL", r, g, b, 0, r, g, b, chart.FILL_TOP) then
        return true
    end
    return paint(column, r, g, b, chart.FILL_FLAT)
end

-- One glyph cell of the shipped atlas as a texture on `parent`, `size` units square on
-- the pixel grid (the kit's UI.Glyph, which keeps it on the sheet for its pixels), hidden;
-- nil where the theme has no atlas or the client refused it.
function chart.glyphTexture(parent, size)
    if type(UI.Glyph) ~= "function" then return nil end
    local ok, texture = pcall(UI.Glyph, parent, "check", { size = size, layer = "ARTWORK" })
    if not ok or type(texture) ~= "table" then return nil end
    call(texture, "Hide")
    return texture
end

-- The names of one bucket's joins or leaves as one clause: the first name and how many
-- more. Names came off disk.
function chart.clause(names, words)
    if type(names) ~= "table" or #names == 0 or type(BBB.SafeEcho) ~= "function" then return nil end
    local first = BBB.SafeEcho(tostring(names[1]), 64)
    if type(first) ~= "string" then return nil end
    return words(first, #names - 1)
end

-- `value`: the item value chart's words, where a character's items join and none leaves.
function chart.eventText(event, value)
    if type(event) ~= "table" then return nil end
    local joins = chart.clause(event.joins, value and TEXT.valueJoins or TEXT.goldJoins)
    local leaves = not value and chart.clause(event.leaves, TEXT.goldLeaves) or nil
    if joins and leaves then return joins .. BBB.JoinSeparator() .. leaves end
    return joins or leaves
end

-- An item value cell's flag word (GoldSeries.lua VALUE_FLAG_*) as the hover's clauses.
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

-- The theme's small control height, which the chart's choice stands at in its title's line.
function chart.controlHeight()
    local t = UI.Theme
    if type(t) == "table" and type(t.control) == "function" then
        local ok, h = pcall(t.control, "sm")
        if ok and type(h) == "number" and h > 0 then return h end
    end
    return 20
end

-- Whether bucket `b` is a roster change with a balance to read: a leave where nobody is
-- left is a gap, which the hover would answer with nothing.
function chart.heldEvent(series, b)
    local v = series.events[b] and type(series.values) == "table" and series.values[b] or nil
    return type(v) == "number" and v == v and v ~= (BBB.GOLD_SERIES_GAP or -1)
end

-- The bucket a hover over `index` reads: the nearest one within `radius` buckets whose
-- roster changed and that holds a balance, else `index` itself.
function chart.snap(series, index, radius)
    local events = type(series) == "table" and series.events or nil
    if type(events) ~= "table" then return index end
    for d = 0, radius do
        if chart.heldEvent(series, index - d) then return index - d end
        if chart.heldEvent(series, index + d) then return index + d end
    end
    return index
end

-- Of a bar axis's date ticks, the last and then every k-th back from it for the smallest
-- k whose labels, each measured by its own text, leave a gap beside their neighbours and
-- number no more than the card's label pool, which would otherwise drop the newest.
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

-- Whether the plot draws a roster rule: a bucket past the first whose roster changed.
function chart.ruled(series, n)
    local events = type(series) == "table" and series.events or nil
    if type(events) ~= "table" then return false end
    for i = 2, n do
        if events[i] ~= nil then return true end
    end
    return false
end

-- The edge's line pool grown to `n` segments; false where the client made none.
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

-- THE POOLS GROW TO THE BUCKETS A RANGE DRAWS, never shrink: a month draws thirty, the
-- week 168, and a page whose history is short or empty builds none it never shows.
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

-- The theme's broadcast: every inked texture whose token now reads otherwise is painted
-- again, and where the accent moved the gold chart's pools wear it, the members a range
-- grows later included (plot.accent). Nothing is painted for a token that did not move.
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
    -- On Retail and WoW Forever the title is the chart's choice: the gold or the item value.
    if BBB.FIRST_OPEN == true and type(UI.ChipGroup) == "function" then
        card.chart = UI.ChipGroup(card, {
            chips = { { id = "gold", text = TEXT.goldCard }, { id = "value", text = TEXT.kpiValue } },
            selected = view.chartId, height = chart.controlHeight(),
            onSelect = function(id) BBB:SetDashboardChart(id) end,
        })
        if card.chart ~= nil then show(card.title, false) end
    end
    card.readout = newLabel(card, "small", "text.mid", "RIGHT")
    -- The chart stands in a well: its scale marks, its plot and its time labels.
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
    -- The top edge, EDGE_PIXELS thick: segments where the client publishes CreateLine,
    -- and a cap on each column where it does not (the caps' risers join each step to the
    -- next, so the newest balance stands on the line rather than beside it). The pools
    -- grow as a range first draws its buckets (chart.ensureGold).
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
    -- Who joins or leaves the total at the hovered bucket, beside the readout.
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
    -- The carry sentence folds to three lines in German at the largest text in the
    -- narrowest window, the item value's notes to five; the card grows by what it draws,
    -- up to this cap.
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

-- The bars wear the ok and danger states, which a colour-vision mode moves: tinted again
-- whenever either state's colour is not the one they wear (every repaint asks, and the
-- theme's broadcast repaints).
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
            -- A bar is sized to whole pixels and drawn by coverage, as the gold chart's
            -- columns are: re-snapped by the client, bars of one height drew a pixel
            -- apart wherever the plot's origin fell half way between two.
            call(plot.up[i], "SetSnapToPixelGrid", false)
            call(plot.up[i], "SetTexelSnappingBias", 0)
            call(plot.down[i], "SetSnapToPixelGrid", false)
            call(plot.down[i], "SetTexelSnappingBias", 0)
        end
        chart.tintFlow(plot)
        plot.zero = newTexture(plot, "OVERLAY")
        chart.ink(plot.zero, "line.hard")
        chart.hairline(plot.zero, 1, "h")
        -- The bar under the pointer stands in added light, the kit's hover wash.
        plot.cursor = newTexture(plot, "BACKGROUND")
        chart.ink(plot.cursor, "wash")
        call(plot.cursor, "SetBlendMode", "ADD")
    end
    card.markUp = newLabel(body, "small", "text.low", "RIGHT", { width = 44 })
    card.markDown = newLabel(body, "small", "text.low", "RIGHT", { width = 44 })
    -- The zero line's own mark, so the two peak marks read as a scale around it.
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
    -- The figures are justified by layoutFlow: left under their words in three
    -- columns, or right to the card's inner edge where one is wider than its third.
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

-- A count with its thousands grouped the way every money column groups them.
local function countText(n)
    local text = tostring(math.floor(n))
    if type(BBB.GroupDigits) == "function" then
        local ok, grouped = pcall(BBB.GroupDigits, text)
        if ok and type(grouped) == "string" then text = grouped end
    end
    return text
end

-- An item that was both sold and bought in the range: its Qty cell carries both
-- counts, and its hover names which is which, in the Ledger's own kind words.
local function topRowTooltip(row)
    local sold, bought = row.soldQty or 0, row.boughtQty or 0
    if sold <= 0 or bought <= 0 then return end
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
    tips.row(tip, KIND_TEXT.sale_invoice_observed(), countText(sold))
    -- The count takes vendor purchases too, so the plain word, not the auction row's.
    tips.row(tip, label("UI_LEDGER_KIND_PURCHASE", "Bought"), countText(bought))
    if type(tip.Show) == "function" then pcall(tip.Show, tip) end
end

-- Whether a character key is the character playing, read off the painted model.
local function isPlaying(key)
    local model = view.model
    for _, c in ipairs(type(model) == "table" and model.characters or {}) do
        if c.key == key then return c.current == true end
    end
    return false
end

-- A trade row's press: the Ledger, drilled into that item (Ledger.lua `itemKeyOf`: its
-- name, else its id) over the whole range. The Ledger holds only the playing character's
-- rows, so only a row of theirs opens it; another character's row names its character
-- on its hover instead.
local function openLedgerOn(itemName, itemId)
    if not selectWindowSection("ledger") then return false end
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

-- The hover line naming another character's row (its name off disk, escaped).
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

-- A TABLE STANDS IN A WELL, the List's convention (UI/List.lua): the well, a raised head
-- band across its top with small text.mid captions on the cells' own grid, and its rows
-- on the floor under it. The well and the band are held to each other by their anchors;
-- `band.place` gives the well its box, and a table with no row to show sets the band
-- aside so its sentence stands on the floor.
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

-- The well from `y` down to `bottom` (the card's own units), the card's rim in from
-- its sides.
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
        -- The Ledger drilled into the item, where the character playing traded it
        -- (the Ledger holds only their rows; the model marks such an item `played`).
        row.item = UI.ItemCell(body, { size = 16, width = 160, height = ROW_H,
            placeholder = TEXT.itemFallback,
            onClick = function()
                local top = row.top
                if top == nil or not top.played then return end
                openLedgerOn(top.itemName, top.itemId)
            end })
        if row.item ~= nil then
            call(row.item, "HookScript", "OnEnter", function() topRowTooltip(row) end)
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
    -- Navigation, not an action: a ghost press at the window's one press height, its
    -- caption centred as every other press centres its word.
    card.open = UI.Button(card, { kind = "ghost", size = "lg", width = 96,
        onClick = function() selectWindowSection("ledger") end })
    if card.open ~= nil then
        card.open.text = newLabel(card.open, "small", "text.mid", "CENTER", { width = 92 })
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

-- `wrapValues`: a value may run to two lines (a price's source-and-age sentence, whose
-- WoW Forever form is the longest), and the lines under it move down by what it drew.
local function buildLines(card, count, valueFont, wrapValues)
    card.lines = {}
    card.valueFont = valueFont or "num"
    for i = 1, count do
        local line = {
            -- A name folds to a second line rather than being cut where a translation
            -- is longer than the room its value leaves ("Настольное приложение").
            name = newLabel(card, "body", "text.mid", "LEFT", { wrap = true, maxLines = 2 }),
            value = newLabel(card, valueFont or "num", "text.hi", "RIGHT",
                wrapValues and { wrap = true, maxLines = 2 } or nil),
        }
        card.lines[i] = line
        card["name" .. i], card["value" .. i] = line.name, line.value
    end
    -- Four lines: a state's two sentences (why, then what to do) in a third of the
    -- page at a large text scale. The card grows to hold them (layoutLines).
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 4 })
    card.foot = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
end

local function buildTodoCard(surface)
    local card = newCard(surface, TEXT.todoTitle)
    if card == nil then return nil end
    card.rows = {}
    for i = 1, TODO_ROWS do
        -- Borderless: a row of a list, not an outlined press.
        local row = UI.Button(card, { kind = "ghost", border = false, width = 180,
            height = ROW_H,
            onClick = function(self)
                if self.section then selectWindowSection(self.section) end
            end })
        if row ~= nil then
            row.glyph = newLabel(row, "small", "text.hi", "LEFT", { width = 14 })
            call(row.glyph, "SetPoint", "LEFT", row, "LEFT", 4, 0)
            -- The state's mark from the glyph atlas, tinted at paint; the label above
            -- is its fallback where the atlas cannot draw.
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

-- An account with nothing on this page yet: in the Top items card's place, three steps,
-- each in game (the auction house as a sentence, and two sections, each with its press:
-- the shopping list, then the warehouse rules, or on Retail and WoW Forever where to
-- sell). No site, no price.
local function buildStartCard(surface)
    local card = newCard(surface, TEXT.startTitle)
    if card == nil then return nil end
    card.steps = {}
    for i = 1, 3 do
        local step = {}
        step.number = newLabel(card, "num", "text.low", "LEFT", { width = 14 })
        setValue(step.number, tostring(i))
        step.text = newLabel(card, "body", "text.hi", "LEFT", { wrap = true, maxLines = 4 })
        -- Not `fit`: the layout gives every press the widest one's width (lay.start),
        -- so the presses share a left edge and the steps wrap at one width.
        step.press = UI.Button(card, { kind = "secondary", size = "lg",
            onClick = function(self)
                if self.section and selectWindowSection(self.section) and self.section == "warehouse"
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
    -- "Last seen": the column is when the character was last played or read, balance or
    -- not; an item value's parts have ages of their own, named on the row's tooltip.
    local body = band.build(card, { { "name", TEXT.colCharacter }, { "gold", TEXT.colGold, "RIGHT" },
        { "mail", TEXT.colMail, "RIGHT" }, { "items", TEXT.colItems, "RIGHT" },
        { "updated", TEXT.colSeen, "RIGHT" } })
    card.headName, card.headGold, card.headMail = card.heads.name, card.heads.gold, card.heads.mail
    card.headItems, card.headUpdated = card.heads.items, card.heads.updated
    -- The total row is the table's foot: a band like the head's, held to the well's
    -- bottom edge, so it never reads as one more character and stays at the foot of a
    -- well taller than its rows.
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
        -- The total's figures stand on its band, a character's on the well's floor.
        local on = total and card.foot or body
        if not total then
            row.button = UI.Button(body, { kind = "ghost", border = false, width = 200,
                height = ROW_H,
                onClick = function(self)
                    if self.scopeKey then BBB:SetDashboardScope(self.scopeKey) end
                end })
            local index = i
            hookTooltip(row.button, function(tip) return charTooltip(tip, index) end)
            row.stripe = newTexture(body, "BACKGROUND")
            chart.ink(row.stripe, i % 2 == 0 and "bg.rowAlt" or "bg.row")
        end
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

-- Defined with the layout below: each chart re-lays its own card once its scale
-- marks are written, because the scale column is as wide as the widest of them.
local layoutGold, layoutFlow

-- One of the flow chart's two scale marks, the largest bar each way: whole gold, or
-- silver and copper for a range whose trading never reached a gold (a 35s sale drew
-- a "0g" mark over a bar standing its full height).
local function flowMark(copper)
    local magnitude = copper < 0 and -copper or copper
    if magnitude >= 10000 then return goldMark(copper) end
    local text = plainMoney(magnitude)
    if text == nil then return nil end
    return (copper < 0 and "-" or "") .. text
end

-- The ticks one chart's time axis carries: `{ index, text }` with index 0-based into
-- the drawn buckets. Hours: every 1, 2, 3, 4, 6 or 12 hours on the player's own clock
-- for a range of a day, else each local midnight (every few, if they are many), named
-- by its date. Days: every k-th day counted back from today, named by its date. A
-- client with no date() gets evenly spaced buckets instead.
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

-- The time labels under a plot `width` wide whose `n` buckets start at `left`: each
-- centred on its bucket, pulled inside the plot at either end, and one that would touch
-- the one before it left out, measured by its own text. `ticks` replaces the round times
-- where the caller has its own. Answers how many labels were placed.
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
            -- Pulled in where the text would leave the plot, or where its 80-unit
            -- box would leave the card (a label centred on a short last bar).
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
    -- The labels this axis left unused go back inside the well, which may have shrunk
    -- from under where an earlier axis stood them.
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
        -- A character's name came off disk: through the press's sanitized route.
        local name = scopeCaption(model)
        if name ~= nil then
            pcall(scope.SetUntrusted, scope, name, 64)
        else
            pcall(scope.SetWords, scope, TEXT.scopeAll)
        end
    end
end

-- One price's source-and-age sentence, in the tooltip's own words. STILL: the page
-- paints an age once a repaint (the coarse tick at the most), so it names minutes and
-- never a "12 m 0 s" that stands frozen until the next one.
local function quoteAge(quote)
    if type(quote) ~= "table" or type(BBB.PriceAgeText) ~= "function" then return nil end
    local ok, text = pcall(BBB.PriceAgeText, BBB, quote, nil, true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- A VALUE's source and age: its OLDEST price's sentence (the model picks it), saying so
-- where the prices summed were read at different instants or from more than one source.
local function valueAgeText(block)
    if type(block) ~= "table" then return nil end
    local age = quoteAge(block.quote)
    if age == nil then return nil end
    if block.mixed then return mixedText(age) end
    if block.spread then return oldestText(age) end
    return age
end

-- The sentence a ledger that records nothing here says in place of its figures, or
-- nil where its figures stand. A zero there would read as the player's trading.
local LEDGER_REASON = {
    unrecorded = TEXT.ledgerUnrecorded, off = TEXT.ledgerOff,
    unplayed = TEXT.ledgerUnplayed, unreadable = TEXT.ledgerUnreadable,
}

-- "full" is not a reason: its figures stand, with the warning the Profit tile adds.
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
-- source; a realm with no price source at all (Classic Era in China) says so instead,
-- because a scan there opens nothing.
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
        if status.delivered then return TEXT.valueClosed end
        if flavorScans() then return TEXT.valueClosedScan end
        return TEXT.valueClosed
    end
    if state == "elsewhere" then return TEXT.valueNotHere end
    if state == "error" then return TEXT.unreadable end
    return TEXT.valueEmpty
end

-- Under the item value chart: what a point is, the carry rule where a character is carried
-- on a page of several, what a rule down it marks, and that the data file's prices keep none.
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

-- Why the item value chart draws nothing: the tile's own reason while it draws no figure,
-- else that the data file's prices keep none, else nothing for a history that has not moved
-- (as the gold card), else that no history is recorded yet.
function chart.valueEmpty(model, block)
    if block.state ~= "ok" then
        local items = type(model.items) == "table" and model.items or { state = block.state }
        return valueReason(items)()
    end
    if block.dataPriced then return TEXT.valueNotKept() end
    if block.unmoved == true then return nil end
    return TEXT.valueNoHistory()
end

-- A KPI tile's sub line, as CLAUSES: joined (BBB.JoinSeparator) where the line holds them
-- all, and one clause a line where it does not (fitSub, once the tile has its width). Joined
-- into one wrapping label, the client broke wherever the width ran out: "3 d" on one
-- line and "0 h ago" on the next, "mail" alone under the rest of its clause.
local subline = {}

-- `halves` (optional): per clause, the two lines a sentence breaks into when it folds
-- on its own and has no colon to break after ("+216.7%" over "since Aug 28 16:00").
-- The sentence stands whole wherever it fits.
function subline.set(tile, clauses, halves)
    tile.clauses = (type(clauses) == "table" and #clauses > 0) and clauses or nil
    tile.halves = tile.clauses and halves or nil
    if tile.clauses == nil then
        setText(tile.sub, nil)
    else
        setValue(tile.sub, table.concat(tile.clauses, BBB.JoinSeparator()))
    end
end

-- A sentence (a resolver) or an off-disk name in the sub: one clause, nothing to fit.
function subline.text(tile, resolver, untrusted)
    tile.clauses, tile.halves = nil, nil
    if untrusted ~= nil then setUntrusted(tile.sub, untrusted) else setText(tile.sub, resolver) end
end

-- Where a clause too long for one line may break, in the order they are tried: after
-- its colon ("oldest price:" over "updated 3 d ago"), at the caller's halves, and
-- at its LAST join in the client's language (BBB.JoinSeparator), where a price's own
-- sentence joins its source to its age (BBB:PriceAgeText: "from your scan" over
-- "updated 1 h ago"). Each is a pair of strings, the line before the break and the one after.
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
    -- Read at four times the room, as a single line, then given the room back.
    local need = textWidth(tile.sub, 4 * width)
    call(tile.sub, "SetWidth", width)
    tile.sub._pw = width
    if need <= width then return end
    -- One clause a line; a clause that folds on its own breaks at the first of its
    -- breaks (subline.breaks) where both halves hold a line, rather than leaving
    -- "ago" alone under the rest of it.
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
    -- Unless a clause that itself folds (German, Russian) would push the lines past
    -- the sub's three: then the joined line, which packs tighter, stands whole.
    local okLine, lineH = call(tile.sub, "GetLineHeight")
    if not okLine or type(lineH) ~= "number" or lineH <= 0 then lineH = 13 end
    if textHeight(tile.sub) > 3 * lineH + 0.5 then setValue(tile.sub, joined) end
end

local function paintKpis(model)
    local tiles = view.tiles
    if tiles == nil then return end
    local gold = type(model.gold) == "table" and model.gold or {}
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local items = type(model.items) == "table" and model.items or {}
    -- The coins at the size and the face the strip wears.
    local big = kpiCoinSize()

    -- Gold now.
    if tiles.gold then
        setFigure(tiles.gold, gold.now, false, big)
        -- Gold now counts the mailbox's gold too, so the tile says how much of it is
        -- there: the Characters table beside it keeps the two in separate columns.
        local mail = gold.state ~= "error" and tonumber(gold.mail) or 0
        local mailText = mail > 0 and plainMoney(mail) or nil
        local share = mailText and mailShareText(mailText) or nil
        if gold.state == "error" then
            subline.text(tiles.gold, TEXT.unreadable)
        elseif model.scope == "all" then
            -- The characters the figure sums, of the ones the table lists: an alt whose
            -- balance was never read is in the table and not in the total.
            local listed = #(model.characters or {})
            local summed = type(gold.now) == "number" and tonumber(gold.characters) or listed
            subline.set(tiles.gold, { charsText(summed, listed), share })
        else
            -- A character's name came off disk: alone it goes through the label's own
            -- untrusted path, and beside the share (which this file composed) through
            -- the one escaping helper, so no pipe in it can open an escape.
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
    -- The change over the range.
    if tiles.change then
        if type(gold.change) == "number" then
            setFigure(tiles.change, gold.change, true, big)
            local day = gold.startBucket and bucketStamp(gold.series, gold.startBucket) or nil
            if day and type(gold.pct) == "number" then
                -- One sentence; where it folds, it breaks between the percentage and
                -- its date rather than inside the date ("since Aug" over "28 16:00").
                local pct = pctText(gold.pct)
                subline.set(tiles.change, { sinceText(pct, day) }, { { pct, sincePlainText(day) } })
            elseif day then
                subline.set(tiles.change, { sincePlainText(day) })
            else
                subline.set(tiles.change, nil)
            end
        else
            setFigure(tiles.change, nil)
            -- No drawn bucket because every balance is past the horizon (paintGold).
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
    -- Profit: sales less purchases less fees (gold mailed away is neither), the ledger's
    -- own figures — or, where
    -- no ledger is recorded here, the sentence saying why, never a 0 that reads as
    -- "nothing sold".
    if tiles.profit then
        local reason = ledgerReason(ledger)
        if reason == nil and type(ledger.net) == "number" then
            setFigure(tiles.profit, ledger.net, true, big)
            local clauses = { tradesText(ledger.soldCount or 0, ledger.boughtCount or 0) }
            -- A full standalone ledger says how much of the trading the figure leaves
            -- out, beside the trades it counts.
            local refused = ledger.status == "full" and tonumber(ledger.refused) or nil
            clauses[2] = (refused ~= nil and refused > 0) and ledgerFullText(refused)
                or TEXT.ledgerNearlyFull(ledger.nearFull)
            subline.set(tiles.profit, clauses)
        else
            setFigure(tiles.profit, nil)
            subline.text(tiles.profit, reason)
        end
    end
    -- The item value with its source and age (always on the tile, first) and how many
    -- held items no price reaches, or why not; characters not priced at this house are the
    -- tile's hover (valueTooltip).
    if tiles.value then
        if items.state == "ok" and type(items.total) == "number" then
            setFigure(tiles.value, items.total, false, big)
            local parts = {}
            parts[#parts + 1] = valueAgeText(items)
            local unpriced = tonumber(items.unpriced) or 0
            if unpriced > 0 then parts[#parts + 1] = unpricedText(unpriced) end
            subline.set(tiles.value, parts)
        else
            setFigure(tiles.value, nil)
            subline.text(tiles.value, valueReason(items))
        end
    end
end

-- A "nice" step for a scale: 1, 2 or 5 times a power of ten, in whole gold at least.
local function niceStep(span, parts)
    local raw = span / parts
    if raw < 10000 then return 10000 end
    local magnitude = 10 ^ math.floor(math.log10(raw))
    local lead = raw / magnitude
    local step
    if lead <= 1 then step = 1 elseif lead <= 2 then step = 2 elseif lead <= 5 then step = 5 else step = 10 end
    return step * magnitude
end

-- The gold chart: an area of columns from the axis floor, its top edge, gridlines at
-- whole-gold marks, and labels under it.
local function paintGold(model)
    local card = view.gold
    if card == nil or card.plot == nil then return end
    local plot = card.plot
    local record = view.plots.gold
    record.redraws = record.redraws + 1
    -- The item value where the player chose it and the model holds its block.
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

    -- A history that began in the range and has not moved since draws nothing yet.
    local drawable = low ~= nil and gold.unmoved ~= true
    view.goldEmpty = not drawable
    -- Under the time labels, the chart's conventions where it leans on them: the carry
    -- rule and who the newest point leaves out by name, then what a rule down it marks.
    local coverage = type(gold.coverage) == "table" and gold.coverage or {}
    local days = tonumber(coverage.days)
    local held, dropped = tonumber(coverage.carried) or 0, tonumber(coverage.dropped) or 0
    local stated = drawable and days ~= nil and (held > 0 or dropped > 0)
    local note = stated and TEXT.goldCarried(days) or nil
    local leftOut = chart.clause(coverage.leftOut, TEXT.goldLeftOut)
    if note and leftOut then note = note .. " " .. leftOut end
    -- Each convention on a line of its own, so neither leaves a word stranded.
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
        -- Empty because every balance is past the horizon, not for want of history.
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

    -- The scale: nice whole-gold marks around the range the series moves in, with a
    -- little room above and below so the edge never runs along the frame.
    local span = high - low
    if span <= 0 then span = math.max(high * 0.1, 10000) end
    -- A step whose marks, floor to ceiling, fit the gridline pool: the top mark then
    -- always stands at the plot's top edge rather than above it.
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

    -- THE MARKS FIRST, then the geometry: the axis column is as wide as its widest
    -- mark, and the plot beside it takes what is left, so the plot cannot be sized
    -- until the marks are written.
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

    -- The columns, one per bucket, EACH FROM ONE WHOLE PHYSICAL PIXEL TO THE NEXT (its
    -- share rounded to the pixel grid at both edges), so neighbours meet on one line at
    -- any width and scale with no seam and no overlap in the translucent fill.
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
    -- Filled to the floor only where the floor is zero; over a raised floor, a band that
    -- reaches down to the lower side of each step, so it runs unbroken under the line.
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
            -- A plot narrower than its buckets gives some no pixel of their own: the
            -- edge line still passes through them (a zero width is no size at all to
            -- the client, which would draw the texture at its file's own).
            local drawn = w > 0
            if drawn then chart.at(column, plot, x, bottom, w, h - bottom) end
            chart.shown(column, drawn)
            shown = shown + 1
            -- The cap's height is its hairline's own; only its run and place move.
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
    -- Each riser stands centred on the edge between two drawn buckets whose balances
    -- differ, from the lower cap's foot to the higher cap's top; its width is its
    -- hairline's own.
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
        -- The line's thickness follows the pixel grid it was built on.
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
    -- A rule down the plot at each bucket where the roster changed, newest first while
    -- the pool lasts, so a step in the line is seen to be a character and not money.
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

    -- The time labels, at ROUND times: whole clock hours on a day, local midnights
    -- on a longer range of hours, every few days on the month.
    record.labels = placeTimeLabels(card, card.xlabels, series, n, card._plotLeft,
        card._plotTop + height + 4, width)
end

-- The flow chart: one bar pair per bucket of the range's flow scale.
local function paintFlow(model)
    local card = view.flow
    if card == nil then return end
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
    -- The marks first, then the geometry: the scale column is as wide as its wider mark,
    -- so the plot cannot be sized until they are written.
    local drawable = reason == nil and n > 0 and (maxUp > 0 or maxDown > 0)
    setValue(card.markUp, (drawable and maxUp > 0) and flowMark(maxUp) or nil)
    setValue(card.markDown, (drawable and maxDown > 0) and flowMark(-maxDown) or nil)
    -- Nothing to draw: the sentence saying so, on the card (chart.bare).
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
    -- The zero line sits where the two directions' largest bars share the plot, so an
    -- up-only range stands on the floor and a spend-only one hangs from the top.
    local total = maxUp + maxDown
    local zeroY = math.floor(height * maxUp / total + 0.5)
    -- Held off an edge, the smaller direction's bars stand on a scale of their own.
    local stretched = (maxUp > 0 and zeroY < 6) or (maxDown > 0 and zeroY > height - 6)
    if maxUp > 0 and zeroY < 6 then zeroY = 6 end
    if maxDown > 0 and zeroY > height - 6 then zeroY = height - 6 end
    -- The line stays inside the plot, on its floor at the most. It is drawn on the
    -- plot's pixel grid one physical pixel tall (its hairline's own height): the up bars
    -- stand on it and the down bars hang straight under it, each a whole number of
    -- pixels tall, so a one-unit bar draws at one height wherever it stands.
    if zeroY > height - 1 then zeroY = height - 1 end
    local ratio = chart.ratio(plot)
    local lineY = chart.edge(zeroY, ratio)
    local underLine = lineY + 1 / ratio
    local upRoom, downRoom = zeroY, height - zeroY - 1
    place(plot.zero, plot, 0, lineY, width)
    show(plot.zero, true)
    record.zeroY = zeroY
    -- "0" beside the zero line: with it the marks read as a scale around the line, not
    -- as two stray figures. Where it would touch a peak mark, that mark gives way and
    -- the other peak keeps the scale, so the line beside a lone "123g" never reads as
    -- 123g. On a stretched scale the small peak's figure is the only way to read its
    -- bars, so the "0" gives way instead.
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
    -- EACH BAR STANDS OVER THE TIME IT HOLDS: a bar is a block of the player's own
    -- clock (Dashboard.lua's ledgerBlock), so the range's two ends are part-blocks,
    -- and a bar's slot is its share of the range's buckets rather than an even share
    -- of the bars. The round-time labels under the plot then fall on bar edges.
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
            -- A whole number of pixels wide from a left edge on the grid, so every bar
            -- of one width draws at one width.
            local barUnits = math.max(1, math.floor(slotW * 0.7))
            local barW = math.max(1, math.floor(barUnits * ratio + 0.5)) / ratio
            local x = chart.edge(offset * colW + (slotW - barW) / 2, ratio)
            edges[i] = edges[i] or {}
            edges[i].x, edges[i].w = offset * colW, slotW
            local s = sales[i] or 0
            if s > 0 and maxUp > 0 then
                local h = math.max(1, math.floor(math.max(1, s / maxUp * upRoom) * ratio + 0.5))
                    / ratio
                -- Rounded to the grid, a full bar could stand half a pixel past the plot.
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
    -- The bars partition the range in time, so the gold chart's round times stand
    -- under them at their own instants, whatever each bar spans — except a week of
    -- day bars, where each date names the bar that IS that date, under its middle. The
    -- newest bar is always named (today, however little of it has passed); an oldest
    -- part-day of under half a day goes unnamed; the rest are thinned evenly back from
    -- today until no two labels touch.
    local axis = { seconds = flow.seconds, firstBucket = first, labelUtc = flow.labelUtc }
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
    -- A row rebuilt from the mail history carries the Ledger's mark.
    if recovered and type(text) == "string" then
        return BBB.FormatLabel("UI_LEDGER_KIND_RECOVERED", "%s*", text)
    end
    return text
end

local function paintTop(model)
    local card = view.top
    if card == nil then return end
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    -- A ledger that records nothing here lists nothing either: another character's
    -- summarised rows beside "recorded once the desktop app is connected" would be
    -- the page contradicting itself.
    local reason = ledgerReason(ledger)
    local top = reason == nil and ledger.top or {}
    local shown = 0
    -- Where any row was both sold and bought, the column is "Sold / bought" and every row
    -- reads in that form ("3 / 0").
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
                -- The stored name too: a sale booked from its mailbox invoice has no id.
                pcall(row.item.SetItem, row.item, item.itemId, nil, item.itemName)
                show(row.item, true)
            end
            -- Sold and bought, both where both happened: one alone beside a net that
            -- came from the other ("Thorium Bar x2  -181,834g" after buying 1,005)
            -- misread the row. Sold first, as the Ledger's kind words on the hover say.
            local sold, bought = item.soldQty or 0, item.boughtQty or 0
            row.soldQty, row.boughtQty, row.top = sold, bought, item
            -- A count reads as a number, as the Recent table's Qty does: no "x".
            local qty = nil
            if both then
                qty = countText(sold) .. " / " .. countText(bought)
            elseif sold > 0 or bought > 0 then
                qty = countText(sold > 0 and sold or bought)
            end
            setValue(row.qty, qty)
            setSigned(row.value, item.net or 0, numberSize("num"))
        else
            row.soldQty, row.boughtQty, row.top = nil, nil, nil
            show(row.item, false)
            setText(row.qty, nil)
            setText(row.value, nil)
        end
    end
    view.topShown = shown
    -- The count column is headed by what it holds: "Sold / bought" where a row carries
    -- both, which only the hover explained.
    setText(card.heads.qty, both and TEXT.colSoldBought or TEXT.colQty)
    setText(card.empty, shown == 0 and (reason or TEXT.topNone) or nil)
    chart.bare(card, shown == 0)
    setText(card.note, (shown > 0 and ledger.partial) and TEXT.topPartial or nil)
end

local function paintRecent(model)
    local card = view.recent
    if card == nil then return end
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local reason = ledgerReason(ledger)
    local rows = reason == nil and ledger.recent or {}
    local shown = 0
    if card.open ~= nil then
        -- No press into a Ledger the player hid.
        show(card.open, type(UI.SectionReachable) ~= "function" or UI.SectionReachable("ledger"))
        -- The Ledger opens on the character playing, whom a page of more than them (or
        -- of another character) names on the press.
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
                pcall(row.item.SetItem, row.item, entry.itemId, nil, entry.itemName)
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
    -- Empty, the card says only why where no ledger is recorded here.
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
    view.auctionsPending = nil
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
        -- What a visit counts gives way to a first visit's links (lay.trio); a client that
        -- cannot count them says so all the same.
        if a.state ~= "client" and not view.startVisits then
            view.auctionsPending = TEXT.auctionsPending
        end
        setText(card.empty, a.state == "client" and TEXT.auctionsClient or view.auctionsPending)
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

-- A To do row's mark: the state's atlas glyph in the state's hue, set only when the
-- state or its hue changed; the coloured text glyph where the row has no atlas texture
-- or the theme names no cell. `state` nil clears both.
function chart.stateMark(row, state)
    local t = UI.Theme
    local d = nil
    if state ~= nil and row.mark ~= nil and type(t) == "table" and type(t.state) == "function"
        and type(t.glyph) == "function" then
        local okState, entry = pcall(t.state, state)
        if okState and type(entry) == "table" then d = entry end
    end
    if d ~= nil and (row._markState ~= state or row._markHex ~= d.hex) then
        -- The kit's own map, which the sidebar's badges read: ready and done differ.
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
    -- More sections waiting than rows: the last row says how many more.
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
    -- The website task list, when one is on this device: one quiet line under the
    -- local work, never the card's only content.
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
        -- The OLDEST price's own sentence: no price on the page is older, which is the
        -- claim this row makes. The item value tile beside it says, in full, whether
        -- the prices differ in age or source.
        prices = quoteAge(items.quote)
        -- Nothing held dates a price: the realm's own state, as /bbb status answers it, on
        -- Retail and WoW Forever (Dashboard.lua priceState).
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
    -- An identity that cannot key an upload: one warning row, its detail on hover.
    local identity = type(status.identity) == "table" and status.identity or nil
    if identity then
        i = i + 1
        local name, warning = tips.identityRow(identity)
        paintLine(card, i, name, BBB.PaletteText("state", "warn", "ff8000", warning))
    end
    tips.placeIdentity(card, identity and i or nil)
    -- The website task list is the To do card's foot, not a line here.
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
    for i = 1, CHAR_ROWS do
        local row = card.rows[i]
        local c = chars[i]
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
            -- The character playing is seen now at every paint, the ages-only repaint
            -- included, not at the instant the model on screen was built.
            local seen = c.seen or c.at
            if c.current and type(BBB.ServerNow) == "function" then
                local ok, now = pcall(BBB.ServerNow, BBB)
                if ok and type(now) == "number" then seen = now end
            end
            setValue(row.updated, ageText(seen))
            if row.button then row.button.scopeKey = c.key end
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
    -- The total row: only where there is more than one character to add up.
    local totalRow = card.rows[CHAR_ROWS + 1]
    local showTotal = #chars > 1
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
    if #chars > CHAR_ROWS then
        setValue(card.more, moreText(#chars - CHAR_ROWS))
    else
        setText(card.more, nil)
    end
end

local paintStart
do
-- Whether the page has nothing of the player's on it yet: one character on this
-- computer, a ledger that records and holds no trade in the range, no listings read and
-- no scan. Any of them ends it. A gold history does not: the balance read at login
-- starts one seconds into the first session. A ledger that records nothing here keeps
-- its own sentence instead. The model decides it (Dashboard.lua firstOpen).
local function firstRun(model)
    return model.firstOpen == true
end

-- The steps, in order: where a price comes from on this client (its own scan, or,
-- where a scan prices nothing, the listings the auction house shows), then the two
-- sections a player sets up before trading. Retail and WoW Forever end instead on where
-- a player sells (`sell`, in place of the last).
local START_PLAN = {
    { scan = true },
    { text = TEXT.startLists, section = "shopping" },
    { text = TEXT.startRules, section = "warehouse" },
    sell = { text = TEXT.startSell, section = "auctioning" },
}

paintStart = function(model)
    local card = view.start
    view.firstRun = card ~= nil and firstRun(model)
    view.startVisits = false
    show(card, view.firstRun)
    show(view.top, not view.firstRun)
    if not view.firstRun then return end
    -- A scan prices what the player holds only where the realm has a price source, the
    -- own-sweep markets included (Classic Era in China has none), so the first step there
    -- is counting the listings. The pool answer is the model's own: this view asks the
    -- price surface nothing.
    local items = type(model.items) == "table" and model.items or {}
    local status = type(model.status) == "table" and model.status or {}
    -- The first step says only what holds here: switched-off prices and a realm with no
    -- price source say so; prices that are in, whatever brought them, are there to hover
    -- unless the player keeps them off the tooltips (status.priced, which the Classic
    -- manifests are never handed); an install the desktop app delivers hovers an item once a
    -- price has reached the game, scan or none; a sweep's reward is named where it is the one
    -- source and one runs (status.sweeps), on opening only while the automatic sweep is on.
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
    -- A first step that sends the player to an auctioneer, where the visit also counts the
    -- listings, is the one place the page says it (paintAuctions).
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
                -- No press into a section the player hid.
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

-- The layout's own helpers and measures, in one table: this file's main chunk sits
-- near Lua 5.1's 200-local ceiling.
local lay = {}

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

-- The page's cut edges fade where more of it lies that way (UI.ScrollFade, where the kit
-- offers it), so no card's title is sliced at the well's foot.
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

-- A TABLE ROW'S HEIGHT FOLLOWS THE ROW HEIGHT SETTING (Theme.row: regular 20, compact
-- 16), read at layout time; the density broadcast repaints the page (themeListener). A
-- row's text stands centred: `lay.rowText` down for words, one less for the number face.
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

-- Top items: the header band, then as many rows as the card's height holds under it
-- (the model keeps eight; the pair gives it about six), and the note, where one
-- stands, under the last row shown rather than at a fixed foot it could collide with.
-- Top items' nets written again, coins `tight` or in the page's form. Answers whether
-- any row holds one.
function lay.topNets(card, tight)
    local any = false
    for i = 1, TOP_ROWS do
        local row = card.rows[i]
        if row.top ~= nil then
            setValue(row.value, signedString(row.top.net or 0, numberSize("num"), tight))
            any = true
        end
    end
    return any
end

-- The figures' column as wide as the widest net it holds, never over the table money
-- width `money`: in a half card the item names are what run short of room. Each is read
-- at that ceiling, not at the width the last layout gave it.
function lay.topValueW(card, money)
    local valueW = 60
    for i = 1, TOP_ROWS do
        local w = math.ceil(textWidth(card.rows[i].value, money)) + 4
        if w > valueW then valueW = w end
    end
    return math.min(valueW, money)
end

-- The widest item name shown, whole, with its icon's room.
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
    local valueW = lay.topValueW(card, money)
    -- As wide as the widest count it holds ("200 / 1,005"), never under 44 and never
    -- over a quarter of the card, so the item names keep the most of it.
    local most = math.max(44, math.floor(inner / 4))
    local qtyW = 44
    for i = 1, TOP_ROWS do
        local w = math.ceil(textWidth(card.rows[i].qty, most)) + 4
        if w > qtyW then qtyW = w end
    end
    qtyW = math.min(qtyW, most)
    -- The counts stand clear of the nets: at a small gap two right-aligned figures
    -- ("202 / 1,005" beside "+55,665g") read as one run of digits. A name or a head
    -- short of room takes the figures' air first: the nets' coins tight, then the gap
    -- down to a step. The count head reaches left over the Item head (below), so the
    -- column holds both heads whole and the count head's reach at half of it.
    local gap = lay.space("lg")
    local reach = math.max(0, math.ceil(textWidth(card.heads.qty, inner)) + 4 - qtyW)
    local need = math.max(lay.topNameNeed(card), 2 * reach,
        math.ceil(textWidth(card.heads.item, inner)) + reach + 5)
    if inner - valueW - qtyW - 4 - gap < need then
        if not view.moneyTight and lay.topNets(card, true) then
            valueW = lay.topValueW(card, money)
        end
        gap = math.max(lay.space("sm"), math.min(gap, inner - valueW - qtyW - 4 - need))
    end
    local nameW = inner - valueW - qtyW - 4 - gap
    local headY = PAD + TITLE_H + 6
    local shownRows = view.topShown or 0
    -- The note, where one stands, under the well; the well takes the rest of the card.
    local noteH = 0
    if lay.hasText(card.note) then
        call(card.note, "SetWidth", inner)
        card.note._pw = inner
        noteH = math.ceil(textHeight(card.note)) + 8
    end
    local wellFoot = (height or PAIR_H) - chart.WELL_X - noteH
    band.place(card, headY, width, wellFoot, shownRows > 0)
    -- A head wider than its counts ("Sold / bought" over "3 / 0") reaches left over
    -- the Item head's unused room, right-aligned on its column, rather than widening
    -- the column the item names need.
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
    view.topFit = fit
    place(card.note, card, PAD, wellFoot + 4, inner)
    -- With no row to show the card needs only its sentence's height.
    local bare = chart.sentence(card, width)
    return shownRows > 0 and PAIR_H or bare
end

layoutFlow = function(card, width)
    -- The scale column is as wide as its wider mark, never under 44 nor over a third of
    -- the card; each mark is read at that third (textWidth).
    local most = math.floor(width / 3)
    local markW = 0
    for _, mark in ipairs({ card.markUp, card.markDown }) do
        local w = textWidth(mark, most)
        if w > markW then markW = w end
    end
    markW = math.min(math.max(44, math.ceil(markW) + 2), most)
    card._markW = markW
    local inner = width - 2 * PAD
    -- THE FOOTER DECIDES THE PLOT'S HEIGHT: three columns (word over figure) where every
    -- figure and every word holds its third, else three lines (word left, figure
    -- right-aligned), and the plot gives up the line they need. Money keeps every
    -- denomination in both; whole gold is the KPI tiles' rule alone.
    local third = math.floor(inner / 3)
    local values = { card.soldValue, card.spentValue, card.feesValue }
    local words = { card.soldLabel, card.spentLabel, card.feesLabel }
    local need, widest = {}, 0
    for i = 1, 3 do
        need[i] = math.ceil(textWidth(values[i], inner))
        local word = math.ceil(textWidth(words[i], inner))
        if need[i] > widest then widest = need[i] end
        if word > widest then widest = word end
    end
    local lines = widest > third - 4
    card._footLines = lines
    local wellTop = PAD + TITLE_H + 6
    local footH = (lines and 3 or 2) * LINE_H
    local footY
    if view.flowBare then
        -- NOTHING TO DRAW: the sentence under the title, the figures a gap under it, and
        -- the well (hidden, chart.bare) kept inside the card around its idle labels.
        local gap = lay.space("md")
        footY = chart.sentence(card, width, gap + footH) - PAD - footH
        place(card.well, card, chart.WELL_X, wellTop, width - 2 * chart.WELL_X,
            math.max(1, footY - gap / 2 - wellTop))
    else
        local plotH = lines and (FLOW_PLOT_H - LINE_H) or FLOW_PLOT_H
        -- A card taller than the pair's own height (beside the first steps) gives the
        -- room to its plot, so the figures stay at its foot.
        local spare = (card._ph or PAIR_H) - PAIR_H
        if spare > 0 then plotH = plotH + spare end
        local plotLeft = PAD + markW + 4
        local plotW = width - plotLeft - PAD
        local plotTop = wellTop + chart.FLOW_TOP
        card._plotLeft, card._plotTop = plotLeft, plotTop
        -- The well holds the scale, the plot and the time labels under it.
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
            local x = PAD + (i - 1) * third
            call(values[i], "SetJustifyH", "LEFT")
            place(words[i], card, x, footY, third - 4)
            place(values[i], card, x, footY + LINE_H - 2, third - 4)
        end
    end
    -- What the card needs: its sentence and figures, or the pair's own height.
    return view.flowBare and (footY + footH + PAD) or PAIR_H
end

layoutGold = function(card, width)
    -- The axis column is as wide as its widest mark, each read at the card's width
    -- (textWidth), then given the column's, where paintGold places it.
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
    -- The well holds the scale, the plot and the time labels, taller by what the page
    -- had to spare (layout), all of it the plot's. With no history to draw the card is
    -- its sentence (chart.bare), the hidden well kept inside it. Answers the card's
    -- height before its note.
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

-- The Recent table's Kind column never under its shortest words' room, and the item
-- names beside it never under an icon and a short name's.
lay.KIND_MIN_W = 56
lay.RECENT_ITEM_MIN_W = 96

-- One of the Recent table's word or count columns, as wide as what it holds: its
-- head, and the widest value on show, between a floor and a ceiling. Each is read at
-- the ceiling, never at the width the last layout gave it.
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
    -- THE COLUMNS ARE AS WIDE AS WHAT THEY HOLD, the Ledger's rule: Kind takes its widest
    -- word up to what the item names can spare, When its clock, and the names the rest.
    local whenW = lay.recentColumn(card, "when", 40, 96)
    local qtyW = lay.recentColumn(card, "qty", 40, 72)
    local kindMost = math.max(lay.KIND_MIN_W,
        inner - whenW - qtyW - amountW - 16 - lay.RECENT_ITEM_MIN_W)
    local kindW = lay.recentColumn(card, "kind", lay.KIND_MIN_W, kindMost)
    local itemW = inner - whenW - kindW - qtyW - amountW - 16
    if card.open then
        -- As wide as its caption and a little room, measured at up to half the card.
        local most = math.floor(inner / 2)
        call(card.open.text, "SetWidth", most)
        card.open.text._pw = most
        local openW = math.min(most, math.max(96, math.ceil(textWidth(card.open.text)) + 16))
        -- Centred on the title's line, at the height the press was built with.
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

-- The widest a line's value may take; a wrapping value (a price's source and age)
-- folds at it, and a short one (a count, one money figure) takes only its own width.
lay.VALUE_SHARE = 0.62
lay.NAME_MIN_W = 40

-- A status card's lines for one width. Answers the height its content needs: the
-- lines it holds (a cleared line takes no room), or its sentence, and its foot two
-- under the last of them.
local function layoutLines(card, width)
    local inner = width - 2 * PAD
    local share = math.floor(inner * lay.VALUE_SHARE)
    local top = PAD + TITLE_H + 8
    local y = top
    for i = 1, #card.lines do
        local line = card.lines[i]
        -- Both read whole, each as one line, at four times the room: a client that
        -- bounds the reading by the region's own width still answers the whole string.
        local nameNeed = math.ceil(textWidth(line.name, 4 * inner))
        if line.copper ~= nil then setMoney(line.value, line.copper, numberSize("num")) end
        local valueNeed = math.ceil(textWidth(line.value, 4 * inner))
        local both = nameNeed > 0 and valueNeed > 0
        -- A money value sets its coins tight before its pair stacks (the kit's pane rule).
        local tight = both and line.copper ~= nil and nameNeed + 4 + valueNeed + 2 > inner
            and moneyString(line.copper, numberSize("num"), true) or nil
        if tight ~= nil then
            setValue(line.value, tight)
            valueNeed = math.ceil(textWidth(line.value, 4 * inner))
        end
        if both and nameNeed + 4 + valueNeed + 2 > inner then
            -- A PAIR THAT CANNOT SHARE ONE LINE STACKS: the name on its own line, the
            -- value under it at the right edge. Split across the line, both folded
            -- mid-phrase ("Price / data" beside "updated 3 d / ago" at a large
            -- text scale, "Данные о / ценах" in Russian).
            place(line.name, card, PAD, y + 1, inner)
            local valueY = y + 2 + math.ceil(textHeight(line.name))
            local valueW = math.min(inner, valueNeed + 2)
            place(line.value, card, PAD + inner - valueW, valueY, valueW)
            y = valueY + math.max(LINE_H, math.ceil(textHeight(line.value)) + 4)
        else
            -- Never the whole line: the name keeps a width of its own even beside a
            -- long value or none (a width of 0 is no bound at all to the client).
            local cap = math.min(inner - lay.NAME_MIN_W - 4, math.max(share, inner - nameNeed - 4))
            -- The value is measured and the name takes the rest; a pair that fits gives
            -- the value exactly its own width.
            local valueW = valueNeed > 0 and math.min(both and inner or cap, valueNeed + 2) or share
            -- A figure stands a unit higher than the words beside it, so their baselines
            -- meet; a value in words shares the name's line.
            local lift = card.valueFont == "num" and 1 or 0
            place(line.name, card, PAD, y + 1, inner - valueW - 4)
            place(line.value, card, PAD + inner - valueW, y + 1 - lift, valueW)
            if lay.hasText(line.name) or lay.hasText(line.value) then
                -- A value alone that wrapped pushes the next line down by the height it
                -- drew past one line; one-line pairs keep the card's steady rhythm.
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

-- The To do card for one width. Answers its content's height: the rows shown, or its
-- sentence, and the task list's foot four under them.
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

-- The first steps for one width. Answers the card's content height.
function lay.start(card, width)
    local inner = width - 2 * PAD
    local y = PAD + TITLE_H + 8
    -- ONE PRESS WIDTH, the widest caption's: sized each to its own word, "Shopping"
    -- and "Warehouse" stood 9 units apart on the left and their steps wrapped at two
    -- widths, a stacked column of presses that looked laid by hand.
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
            -- A step is as tall as its press, which keeps the height it was built with,
            -- and its first line stands on the press's own.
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

-- A Characters row's money written again, coins `tight` or in the page's form.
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
    local money = moneyColumn() + 6
    -- Room for a translated "just now" at a large text scale ("gerade eben"); the column
    -- still takes only what its words need.
    local updatedW = 96
    local showMail, showUpdated = not narrow, not narrow
    local right = PAD + inner
    local cols = {}
    -- Each figure column as wide as its head and the widest figure it holds, never over
    -- its worst case: a three-realm roster's names need the room short balances leave.
    local function widest(id, most)
        local w = math.ceil(textWidth(card.heads[id], most))
        for i = 1, CHAR_ROWS + 1 do
            local row = card.rows[i]
            if row.used == true and lay.hasText(row[id]) then
                w = math.max(w, math.ceil(textWidth(row[id], most)))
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
    -- A name short of room takes the figures' air first: their coins tight.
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
    -- THE WELL: the head, the characters from its top, and the total as its foot (held to
    -- the well's bottom edge) or a little floor where there is none; `stretch` more of it
    -- where the page has room to spare, the rows still from the top and the foot at the
    -- foot. The roster's tail, where it has one, is a line under the well.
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

-- The pinned header for one canvas width: the band at the container's top, as wide
-- as the page under it; the chips at their words' widths; the scope field as wide as
-- the name it carries (a WoW Forever first-and-last name), up to the room the chips
-- leave and never under 150. Answers the band's height.
lay.SCOPE_CAPTION_PAD = 28    -- the field's own insets: md left, the wedge and md right

function lay.header(width)
    local header = view.header
    if header == nil then return 0 end
    place(header, view.container, 0, 0, width)
    local chipsW = 0
    if header.range ~= nil then
        local ok, w = pcall(header.range.Layout, header.range)
        chipsW = (ok and tonumber(w)) or 0
        if header._chipsW ~= chipsW then
            header._chipsW = chipsW
            header:Mount("tabs", header.range, chipsW)
        end
    end
    local scope = header.scope
    if scope ~= nil then
        -- The name is read at the room it may take: read at the width the last
        -- layout gave it, a client that bounds the reading by the label's width
        -- never grows the field.
        local room = width - chipsW - GAP
        local need = math.ceil(textWidth(scope.text,
            math.max(SCOPE_MIN_W, room) - lay.SCOPE_CAPTION_PAD)) + lay.SCOPE_CAPTION_PAD
        local scopeW = math.max(SCOPE_MIN_W, math.min(need, room))
        -- A row too narrow for even the floor (a large text scale under 600): the
        -- field takes what is left, and its list still names every character whole.
        if scopeW > room then scopeW = math.max(96, room) end
        call(scope, "SetWidth", scopeW)
        call(scope.text, "SetWidth", scopeW - lay.SCOPE_CAPTION_PAD)
        scope.text._pw = scopeW - lay.SCOPE_CAPTION_PAD
        if header._scopeW ~= scopeW then
            header._scopeW = scopeW
            header:Mount("actions", scope, scopeW)
        end
        header._scopeRight = width
    end
    local ok, h = pcall(header.Layout, header)
    view.headerHeight = (ok and tonumber(h)) or 0
    return view.headerHeight
end

-- The scroll frame and its bar start under the pinned header.
function lay.scroll(top)
    local scroll, container = view.scrollFrame, view.container
    if scroll == nil or view.scrollTop == top then return end
    view.scrollTop = top
    call(scroll, "ClearAllPoints")
    call(scroll, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, -top)
    call(scroll, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", -scrollbarBand(), 0)
    -- The bar hangs from its top; the layout gives it its length (a length it is handed
    -- is one it can show its track along at once, where one read back off two anchors
    -- answers a layout pass late).
    local bar = view.scrollBar
    if bar ~= nil then
        call(bar, "ClearAllPoints")
        call(bar, "SetPoint", "TOPRIGHT", container, "TOPRIGHT", 0, -top)
    end
end

-- THE KPI STRIP KEEPS EVERY FIGURE WHOLE AND THE HEADLINE FACE AS LONG AS IT CAN: four
-- across at the large face where every figure fits, its coins the table's and spaced as
-- a table's, then compact, then a step smaller the same two ways; then four across at
-- the table's number face the same four ways; only then two across, the large face
-- first. A second row of tiles stands every card under it a tile lower, past the fold at
-- the default window, so it is the strip's last resort. Each form is measured once in
-- each face it is asked at: the coins keep their size from one face to the other, so
-- one face's width never scales to the other's. Answers how many stand across; the
-- whole-gold cut (fitFigure) is for a figure none of these holds.
lay.KPI_FACES = { "numLarge", "num" }
-- The strip's forms in the order it tries them: { coins compact, coins a step smaller }.
lay.KPI_FORMS = { { false, false }, { true, false }, { false, true }, { true, true } }
lay.KPI_TIGHT_FORMS = { { true, false }, { true, true } }

-- Dress the figures in `face` and write them again at the strip's coin size (`small`: a
-- step under it), coins `tight` or spaced.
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

-- The widest figure in one form, measured in `face`.
function lay.kpiNeed(order, width, face, tight, small)
    lay.setKpiFace(order, face, tight, small)
    local need = 0
    for i = 1, 4 do
        local tile = order[i]
        if tile ~= nil and tile.figureFull ~= nil then
            setValue(tile.figure, tile.figureFull)
            local w = textWidth(tile.figure, 4 * width)
            if w > need then need = w end
        end
    end
    return need
end

-- What the strip's figures are measured from: the four amounts, the two faces' sizes
-- and the page's money form, never the form in force. The same key on the next layout
-- measures nothing again.
function lay.kpiKey(order)
    local parts = lay.kpiKeyParts
    for i = 1, 4 do
        local tile = order[i]
        local copper = tile ~= nil and tile.figureCopper or nil
        parts[i] = copper ~= nil and ((tile.figureSigned and "s" or "u") .. copper) or "-"
    end
    parts[5], parts[6] = numberSize("numLarge"), numberSize("num")
    parts[7] = view.moneyTight and 1 or 0
    return table.concat(parts, "\031")
end
lay.kpiKeyParts = {}

function lay.kpiStrip(order, width, narrow)
    -- A page that spells compact (lay.moneyForm) spells every figure so already.
    local forms = view.moneyTight and lay.KPI_TIGHT_FORMS or lay.KPI_FORMS
    local key = lay.kpiKey(order)
    local need = view.kpiNeeds
    if need == nil or need.key ~= key then
        need = { key = key }
        view.kpiNeeds = need
    end
    local choices = narrow and { 2 } or { 4, 2 }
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

-- THE PAGE'S RHYTHM, in the theme's space steps: the tiles of the strip, cards side by
-- side and rows of cards stand a step apart, and the page starts one under its pinned
-- header, so the third row of cards stands above the fold at the default window.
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

-- The page's width inside the well: the scrollbar's band and the gutter beside it kept.
function lay.width()
    local well = wellWidth()
    local width = (well and (well - scrollbarBand() - GUTTER)) or 668
    if width < 200 then width = 200 end
    return width
end

-- The page's two full-width tables as a list declares its columns, for the kit's money
-- rule: Recent, and Characters as it stands one column wide (`narrow`) or two.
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

-- THE PAGE SPELLS MONEY ONE WAY, THE WAY ITS TABLES WOULD AS LISTS: the kit's published
-- rule (UI.ListMoneyTight) over each at the page's width, compact where either would
-- be; under the list's compact width where the kit publishes none. Answers whether the
-- form changed: the figures on the page are then written in the other.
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

-- THE TILE FOLLOWS ITS FACES: the rows were drawn for an 11-unit caption and sub and an
-- 18-unit figure, so a face the legible floor raised (a small UI scale) moves what stands
-- under it down by as much, and the strip's smaller figure face moves the sub up, and the
-- tile holds two lines of its sub at whatever size they draw. Answers the figure's and
-- the sub's tops and the tile's height for a sub of two lines.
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

function lay.jump(card, id)
    if card == nil then return end
    local press = UI.Button(card, { kind = "ghost", border = false,
        onClick = function() selectWindowSection(id) end })
    if not press then return end
    card.jump = press
    call(press, "SetAllPoints", card)
    press.word = newLabel(press, "body", "text.hi", "LEFT")
    call(press.word, "SetPoint", "LEFT", press, "LEFT", 34, 0)
    call(press.word, "SetPoint", "RIGHT", press, "RIGHT", -30, 0)
    setText(press.word, function() return UI.SectionLabel(id) end)
    if type(UI.SectionMark) == "function" then
        UI.SectionMark(press, id, { size = 16, token = "accent", point = { "LEFT", press, "LEFT", PAD, 0 } })
    end
    if type(UI.Glyph) == "function" then
        UI.Glyph(press, "chevronRight", { size = 14, token = "text.mid", point = { "RIGHT", press, "RIGHT", -PAD, 0 } })
    end
    show(press, false)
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

-- The whole page for one canvas width, the gold chart `view.goldSpare` taller than its
-- own height. Answers the content height.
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

    -- The header, pinned: the page scrolls under it, a group's gap below its controls.
    local headerH = lay.header(width)
    local rowGap = lay.space(lay.ROW_GAP)
    local top = headerH > 0 and (headerH + lay.space(lay.HEADER_GAP)) or 0
    lay.scroll(top)
    -- Without a scroll frame the page shares the container with the header.
    local y = view.scrollFrame ~= nil and 0 or top

    local welcome = BBB.FIRST_OPEN and view.firstRun and view.start and view.status
        and view.flowBare and not view.comingShown
    if welcome then
        local side = math.floor((width - 2 * GAP) / 3)
        local main = narrow and width or width - side - GAP
        local height = lay.start(view.start, main)
        if not narrow then
            height = math.max(height, layoutLines(view.status, side))
            place(view.status, surface, width - side, y, side, height)
        end
        place(view.start, surface, 0, y, main, height)
        y = y + height + rowGap
    end

    -- The KPI strip: four across, or two by two, at the face that holds every figure
    -- whole (lay.kpiStrip).
    local tiles = view.tiles or {}
    local order = { tiles.gold, tiles.change, tiles.profit, tiles.value }
    local perRow = lay.kpiStrip(order, width, narrow)
    local tileW = math.floor((width - (perRow - 1) * GAP) / perRow)
    -- The last column takes the division's remainder, so the strip reaches the edge.
    local lastW = width - (perRow - 1) * (tileW + GAP)
    -- The widths first, then the height: every tile stands as tall as the tallest sub
    -- in the strip needs, never under KPI_H, so a third wrapped line is drawn rather
    -- than cut and the four tiles keep one height.
    for i, tile in ipairs(order) do
        if tile then
            local w = ((i - 1) % perRow == perRow - 1) and lastW or tileW
            call(tile.figure, "SetWidth", w - 2 * PAD)
            fitFigure(tile, w - 2 * PAD)
            call(tile.sub, "SetWidth", w - 2 * PAD)
            subline.fit(tile, w - 2 * PAD)
            call(tile.caption, "SetWidth", w - 2 * PAD)
        end
    end
    local figureY, subY, twoLines = lay.kpiStack()
    local kpiH = math.max(KPI_H, math.ceil(twoLines))
    for _, tile in ipairs(order) do
        if tile then
            place(tile.figure, tile, PAD, figureY)
            place(tile.sub, tile, PAD, subY)
            -- Never past the sub's own three-line cap: a longer sentence is cut there
            -- (with its ellipsis) rather than growing the strip without end.
            local okLine, lineH = call(tile.sub, "GetLineHeight")
            if not okLine or type(lineH) ~= "number" or lineH <= 0 then lineH = 13 end
            -- Two lines are what the tile holds; only a third grows the strip.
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
    view.kpiHeight = kpiH
    view.kpiAcross = perRow
    local tileRows = math.ceil(4 / perRow)
    y = y + tileRows * kpiH + (tileRows - 1) * GAP + rowGap

    -- The gold chart, the whole width.
    if view.gold then
        -- A chart with no history is a sentence, not an empty frame of plot.
        local goldH = layoutGold(view.gold, width)
        -- The carry rule's line under the chart's well: the card grows to hold it.
        local note = view.gold.note
        if not view.goldEmpty and lay.hasText(note) then
            call(note, "SetWidth", width - 2 * PAD)
            note._pw = width - 2 * PAD
            local okLine, lineH = call(note, "GetLineHeight")
            if not okLine or type(lineH) ~= "number" or lineH <= 0 then lineH = 13 end
            -- The lines it draws, never a blank one past its cap.
            local noteH = math.min(textHeight(note), view.gold.noteLines * lineH)
            goldH = goldH + math.ceil(noteH) + 10
        end
        place(view.gold, surface, 0, y, width, goldH)
        y = y + goldH + rowGap
    end

    if not welcome then
        y = lay.pair(y, width, narrow, rowGap)
    elseif narrow and view.flow then
        local h = layoutFlow(view.flow, width)
        place(view.flow, surface, 0, y, width, h)
        y = y + h + rowGap
    end
    y = lay.trio(y, width, narrow, rowGap, welcome)

    -- Recent sales and purchases.
    if view.recent then
        -- As tall as the rows it is showing and the floor under them, or as its
        -- sentence where it has none.
        local rows = view.recentShown or 0
        local recentH = PAD + TITLE_H + 6 + HEAD_H + math.max(rows, 1) * lay.rowH()
            + chart.WELL_FOOT + chart.WELL_X
        local bare = chart.sentence(view.recent, width)
        if rows == 0 then recentH = bare end
        place(view.recent, surface, 0, y, width, recentH)
        layoutRecent(view.recent, width, recentH)
        y = y + recentH + rowGap
    end

    -- The canvas and the scrollbar follow what the page needs against the well under
    -- the header.
    local host = wellHeight()
    if host ~= nil and view.scrollFrame ~= nil then host = host - top end

    -- The characters, the page's last card: where the page is shorter than the well, the
    -- table's own well takes the room to spare, so the page ends at the well's foot
    -- rather than in a void under its last card.
    view.pageSpare = 0
    if view.chars then
        local charsH = layoutChars(view.chars, width, narrow)
        local spare = host ~= nil and math.floor(host - (y + charsH)) or 0
        view.pageSpare = spare
        if spare > 0 then charsH = layoutChars(view.chars, width, narrow, spare) end
        place(view.chars, surface, 0, y, width, charsH)
        y = y + charsH
        -- A page that scrolls ends a step under its last card: the total keeps a floor
        -- when the page grows above a view left at its foot.
        if spare < 0 then y = y + rowGap end
    end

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

-- A WELL TALLER THAN THE PAGE IS USED, NOT LEFT: where the well has room to spare the
-- gold chart's plot takes it, up to lay.GOLD_SPARE_MOST (a taller chart reads its
-- balance finer), and the Characters table's well whatever is left (lay.page), so the
-- page ends on its last card's foot. The room is what the page would spare at its own
-- height; the page is laid again only when that share moved.
lay.GOLD_SPARE_MOST = 160

-- THE TRIO, ABOVE the recent table (To do is the card a player acts on), each as tall as its
-- content; side by side the row takes the tallest, never under a title and two lines. Where
-- sale gold is on its way its card joins the row after Your auctions: two by two side by side,
-- one under another in one column.
function lay.trio(y, width, narrow, rowGap, welcome)
    local surface = view.surface
    local coming = view.comingShown == true and view.coming or nil
    show(view.coming, coming ~= nil)
    local pending = view.auctionsPending
    local links = welcome
        and view.auctions and view.auctions.jump and view.todo and view.todo.jump
        and (pending ~= nil or not lay.hasText(view.auctions.empty))
        and not lay.hasText(view.todo.foot)
        and view.todoShown == 0 and UI.SectionReachable("myauctions")
    if pending ~= nil and view.auctions then
        setText(view.auctions.empty, not links and pending or nil)
    end
    -- With no Tasks row there is no link to it, and the other one takes the place of both.
    local alone = links and not UI.SectionReachable("tasks")
    show(view.todo, not alone)
    for _, card in ipairs({ view.auctions, view.todo }) do
        if card.jump then
            show(card.jump, links)
            show(card.title, not links)
        end
    end
    if links then
        local half = math.floor((width - GAP) / 2)
        local h = narrow and 40 or math.max(40, math.ceil((layoutFlow(view.flow, half) - rowGap) / 2))
        if narrow then
            local statusH = layoutLines(view.status, width)
            place(view.status, surface, 0, y, width, statusH)
            y = y + statusH + rowGap
        else
            place(view.flow, surface, 0, y, half, 2 * h + rowGap)
        end
        if alone then
            place(view.auctions, surface, narrow and 0 or width - half, y, narrow and width or half,
                narrow and h or 2 * h + rowGap)
        else
            place(view.auctions, surface, narrow and 0 or width - half, y, half, h)
            place(view.todo, surface, width - half, narrow and y or y + h + rowGap, half, h)
        end
        return y + (narrow and h or 2 * h + rowGap) + rowGap
    end
    local function measure(card, w)
        if card == nil then return 0 end
        if card == view.todo then return layoutTodo(card, w) end
        if card == view.flow then return layoutFlow(card, w) end
        return layoutLines(card, w)
    end
    if coming ~= nil and not narrow then
        local half = math.floor((width - GAP) / 2)
        local pairs2 = { { view.auctions, coming }, { view.todo, view.status } }
        for _, pair in ipairs(pairs2) do
            place(pair[1], surface, 0, y, half)
            place(pair[2], surface, width - half, y, half)
            local h = math.max(TRIO_MIN_H, measure(pair[1], half), measure(pair[2], half))
            place(pair[1], surface, 0, y, half, h)
            place(pair[2], surface, width - half, y, half, h)
            y = y + h + rowGap
        end
        return y
    end
    local trio = welcome and not narrow and { view.flow, view.auctions, view.todo }
        or { view.auctions, view.todo, view.status }
    local third = narrow and width or math.floor((width - 2 * GAP) / 3)
    for i, card in ipairs(trio) do
        if card then
            local x = narrow and 0 or ((i == 3) and (width - third) or ((i - 1) * (third + GAP)))
            place(card, surface, x, y, third)
        end
    end
    local heights = { measure(trio[1], third), measure(trio[2], third), measure(trio[3], third) }
    if narrow then
        if coming ~= nil then
            place(coming, surface, 0, y, width)
            table.insert(trio, 2, coming)
            table.insert(heights, 2, measure(coming, width))
        end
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

-- The Gold on the way card: what the character playing's sales bring after the house's cut,
-- how many, and when the next one's mail is due; hidden while nothing is on its way.
function lay.paintComing(model)
    local card = view.coming
    if card == nil then return end
    local coming = type(model) == "table" and type(model.coming) == "table" and model.coming or nil
    view.comingShown = coming ~= nil and (tonumber(coming.count) or 0) > 0
    if not view.comingShown then
        clearLines(card, 1)
        setText(card.empty, nil)
        setText(card.foot, nil)
        return
    end
    setText(card.empty, nil)
    -- A stack among them may bring more than the one unit counted: the plus says so.
    local more = coming.more == true
    paintLine(card, 1, TEXT.comingTotal, more and moneyString(coming.copper, numberSize("num")) .. "+"
        or nil, not more and coming.copper or nil)
    paintLine(card, 2, TEXT.comingSales, tostring(coming.count))
    local due = type(BBB.SaleNoticesDueText) == "function" and BBB:SaleNoticesDueText(coming) or nil
    paintLine(card, 3, TEXT.comingNext, due)
    setText(card.foot, nil)
end

-- The card's hover: each sale on its way, its net and when its mail is due.
function lay.comingTooltip(tip)
    local model = view.model
    local coming = type(model) == "table" and type(model.coming) == "table" and model.coming or nil
    if coming == nil then return false end
    tips.head(tip, TEXT.comingTitle())
    for i, entry in ipairs(coming.entries or {}) do
        if i > 12 then break end
        local net = moneyString(entry.net, nil)
        if entry.some and net ~= nil then net = net .. "+" end
        local due = BBB:SaleNoticesDueText({ nextDue = entry.due, nextExact = entry.exact,
            now = coming.now })
        tips.row(tip, entry.some and entry.name or ("%d %s"):format(entry.qty, entry.name), net)
        if due then tips.note(tip, due, true) end
    end
    return true
end

-- One repaint a second after the next sale's mail is due, when the card leaves it.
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

-- The gold chart drawn again where the layout after its draw gave its plot another
-- height (the note the draw wrote took some of the room to spare): a chart is drawn to
-- the height it stands at.
function lay.goldMoved()
    local plot = view.gold and view.gold.plot
    local record = view.plots and view.plots.gold
    return plot ~= nil and record ~= nil and not view.goldEmpty and record.height ~= nil
        and plot._ph ~= nil and plot._ph ~= record.height
end

-- A re-lay with no fresh read: a resize changes no figure. The charts after the
-- layout (a plot draws across the width the layout gave it), then the layout again
-- (a scale column is as wide as the marks the chart just wrote).
function lay.pass()
    local model = view.model
    if model == nil then return end
    -- A width that moved the page's money form writes its money again.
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

-- A RESIZE RE-LAYS AT ONCE, A DRAG ONCE A TENTH OF A SECOND: the first lay.RESIZE_LEADS
-- changes of a burst re-lay as heard, the rest are swallowed until the hold
-- (RESIZE_DEBOUNCE) ends, which re-lays once and holds again while changes keep arriving.
-- A still well re-arms nothing. A page not visible or not painted yet keeps its one
-- deferred pass, never dropped (the shell does not re-activate a section when the whole
-- interface is shown again).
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
    -- A client with no timer cannot hold, so it re-lays on every change.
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
        -- The bar's tooltip goes with the cursor; one another frame owns stays.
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

-- The roster clause beside the readout, in the title row's room between the card's
-- title and the readout's own text, and nowhere it would cover either.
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
    -- A bucket whose roster changed draws the cursor to it from a few units away: its
    -- column is often narrower than the pointer's aim.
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
    -- The item value chart's hover names, where no character joins there, what its cell's
    -- flag word says (a bank not read yet, new prices).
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

-- What one flow bar covers, in the hover's words: an hour or a day bucket by its own
-- stamp, a day bar by its date, a quarter-day bar by its date and its two clock
-- times ("Sep 02 06:00–12:00"), a part-block by the hours it actually holds.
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
    -- The hover ground stands under the bar at once, as every hover on the page answers.
    place(plot.cursor, plot, math.floor(x), 0, math.max(1, math.floor(w)), plot._ph or FLOW_PLOT_H)
    show(plot.cursor, true)
    -- The bar is read in the tooltip at the cursor, its figures named; a bar's spent is
    -- purchases and fees together, and says so.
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
        -- The bar whose slot the cursor is over: slots are each bar's share of the
        -- range's time, so they are uneven where the range ends in part-blocks.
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

-- A tile whose figure was cut to its whole gold: the exact amount on the hover, at
-- the right of the tile's own name.
local function figureTooltip(tip, tile, caption)
    local exact = exactFigure(tile, numberSize("small"))
    if exact == nil then return false end
    tips.head(tip, caption(), exact)
    return true
end

local function goldTooltip(tip)
    local model = view.model
    if type(model) ~= "table" then return false end
    local size = numberSize("small")
    tips.head(tip, TEXT.kpiGold(), exactFigure(view.tiles and view.tiles.gold, size))
    for _, c in ipairs(model.characters or {}) do
        if type(c.gold) == "number" then
            local name = BBB.SafeEcho and BBB.SafeEcho(c.name or c.key, 64) or nil
            if type(name) == "string" then
                -- The character playing is read now; another's balance is as old as
                -- its last visit, and says so.
                if not c.current then name = tips.aged(name, c.at) end
                -- The figure counts the mailbox's gold, as the tile does; the table
                -- keeps it in a column of its own, so the row says how much.
                local mail = tonumber(c.mail) or 0
                local mailText = mail > 0 and plainMoney(mail) or nil
                if mailText then name = name .. BBB.JoinSeparator() .. mailShareText(mailText) end
                tips.row(tip, name, moneyString(c.gold + mail, size))
            end
        end
    end
    -- "All characters" is this game version's: no other's gold is ever in the total.
    if model.scope == "all" then tips.note(tip, TEXT.scopeNote()) end
    return true
end

local PART_TEXT = { bags = TEXT.partBags, bank = TEXT.partBank, auctions = TEXT.partAuctions,
    mail = TEXT.partMail }

-- A held item as a hover line names it: the client's name, else the tables' stand-in
-- ("Item 8831"), and the count as every count on a line reads ("×640").
function tips.holding(held)
    local name = nil
    local getter = (type(_G.C_Item) == "table" and _G.C_Item.GetItemInfo) or _G.GetItemInfo
    if type(getter) == "function" then
        local ok, itemName = pcall(getter, held.itemId)
        if ok and type(itemName) == "string" then name = itemName end
    end
    return (name or TEXT.itemFallback(held.itemId)) .. " ×" .. countText(held.count or 0)
end

local function valueTooltip(tip)
    local model = view.model
    local items = type(model) == "table" and model.items or nil
    if type(items) ~= "table" or items.state ~= "ok" then return false end
    local size = numberSize("small")
    tips.head(tip, TEXT.kpiValue(), exactFigure(view.tiles and view.tiles.value, size))
    for _, part in ipairs({ "bags", "bank", "auctions", "mail" }) do
        local info = items.parts and items.parts[part]
        if info ~= nil then
            tips.row(tip, tips.aged(PART_TEXT[part](), info.oldest or info.at),
                moneyString(info.value or 0, size))
        end
    end
    if #(items.top or {}) > 0 then
        tips.gap(tip)
        tips.head(tip, TEXT.topHoldings())
        for _, held in ipairs(items.top) do
            tips.row(tip, tips.holding(held), moneyString(held.value, size))
            -- Each holding's own price age, where the prices differ: from one
            -- delivery read at one instant, the value's own line below says it once.
            local age = (items.spread or items.mixed) and quoteAge(held.quote) or nil
            if age then tips.note(tip, age, tips.block) end
        end
    end
    -- The items the value leaves out, by name and count: what "N without a price" is.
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
    if items.rule then tips.note(tip, TEXT.valueBound()) end
    return true
end

-- One character's row in full: balance and when read, mailbox, and item value part by
-- part, each with its own reading's age and the value with its oldest price's. Items
-- priced at another auction house say so.
charTooltip = function(tip, index)
    local model = view.model
    if type(model) ~= "table" then return false end
    local c = (model.characters or {})[index]
    if type(c) ~= "table" or type(BBB.SafeEcho) ~= "function" then return false end
    local name = BBB.SafeEcho(tostring(c.name or c.key), 64)
    if type(name) ~= "string" then return false end
    -- Its realm, or on WoW Forever its side, and that only on an account with more than one.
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
    if type(detail) ~= "table" then return true end
    local priced = detail.market == "here" and items.state == "ok" and type(c.value) == "number"
    if detail.market ~= "here" then
        tips.row(tip, TEXT.colItems(), TEXT.valueNotHere())
    elseif priced then
        tips.row(tip, TEXT.colItems(), moneyString(c.value, size))
    else
        tips.row(tip, TEXT.colItems(), valueReason(items)())
    end
    -- The parts the value sums, one step under it, and the value's own price age as a
    -- note at the same step.
    for _, part in ipairs({ "bags", "bank", "auctions", "mail" }) do
        local info = detail.parts and detail.parts[part]
        if info ~= nil then
            tips.row(tip, tips.block .. tips.aged(PART_TEXT[part](), info.at),
                (priced and info.value) and moneyString(info.value, size) or nil)
        end
    end
    local age = priced and valueAgeText(detail) or nil
    if age then tips.note(tip, age, tips.block) end
    -- The row is a press: it narrows the page to this character, and a right-click forgets it.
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
        -- A face may have moved under the strip's measured widths.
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
    -- The tiles are built in the large face; the strip steps down from there.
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

    -- The shell owns `container`; this section owns the scroll frame inside it, so a
    -- short window scrolls the whole page rather than painting its tail over the
    -- game world. The bar's band is reserved whether or not it shows.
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
            -- The page moving under the picker closes it, as a click elsewhere does: a
            -- list left hanging would point at tiles that have scrolled away.
            lay.closePicker()
            local step = ROW_H * SCROLL_WHEEL_ROWS
            setScrollOffset((view.scrollOffset or 0) - (tonumber(delta) or 0) * step)
        end)
    else
        call(scroll, "Hide")
        call(canvas, "Hide")
    end
    view.surface = surface

    -- The header on the CONTAINER, above the scroll frame, so it stays put while the
    -- page scrolls under it.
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
    hookTooltip(view.tiles.change, function(tip)
        return figureTooltip(tip, view.tiles.change, TEXT.kpiChange)
    end)
    hookTooltip(view.tiles.profit, function(tip)
        return figureTooltip(tip, view.tiles.profit, TEXT.kpiProfit)
    end)
    view.gold = buildGoldCard(surface)
    view.flow = buildFlowCard(surface)
    view.top = buildTopCard(surface)
    view.start = buildStartCard(surface)
    view.recent = buildRecentCard(surface)
    view.auctions = newCard(surface, TEXT.auctionsTitle)
    if view.auctions then buildLines(view.auctions, TRIO_LINES) end
    view.coming = newCard(surface, TEXT.comingTitle)
    if view.coming then
        buildLines(view.coming, 3)
        hookTooltip(view.coming, function(tip) return lay.comingTooltip(tip) end)
        show(view.coming, false)
    end
    view.todo = buildTodoCard(surface)
    if BBB.FIRST_OPEN and type(UI.SectionReachable) == "function" then
        lay.jump(view.auctions, "myauctions")
        lay.jump(view.todo, "tasks")
    end
    view.status = newCard(surface, TEXT.statusTitle)
    if view.status then
        buildLines(view.status, TRIO_LINES, "body", true)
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

    -- Handles for the frame walk, on the canvas and mirrored on the container.
    local handles = {
        header = view.header, goldTile = view.tiles.gold, changeTile = view.tiles.change,
        profitTile = view.tiles.profit, valueTile = view.tiles.value, graph = view.gold,
        flowCard = view.flow, topCard = view.top, recentCard = view.recent,
        auctionsCard = view.auctions, todoCard = view.todo, statusCard = view.status,
        charsCard = view.chars, startCard = view.start, comingCard = view.coming,
    }
    for key, frame in pairs(handles) do
        surface[key] = frame
        container[key] = frame
    end
    container.scopePopup = view.header and view.header.popup or nil

    -- A resize is heard on the container, which is pinned to the shell's well, and the
    -- size it is handed is kept: the client's layout pass answers a pass behind it.
    call(container, "SetScript", "OnSizeChanged", function(_, width, height)
        if view.container ~= container then return end
        local w, h = tonumber(width), tonumber(height)
        view.heardWidth = (w and w > 0 and w == w) and w or nil
        view.heardHeight = (h and h > 0 and h == h) and h or nil
        lay.resized()
    end)
    -- The picker is a transient list: the page going out of sight (the window closed,
    -- whether or not the shell also deactivates the section) closes it, so a reopened
    -- window does not come back with it hanging over the tiles, and what it hung off the
    -- screen while open stands down on a client that sends a hidden list no hide.
    call(container, "HookScript", "OnHide", lay.closePicker)
    -- A notice that lands while the interface is hidden (Alt+Z, a cinematic) only marks
    -- the page dirty, and the shell does not re-activate the section the interface's
    -- return shows. So the return repaints it, a frame later, unless an activation in
    -- the same show already did.
    call(container, "HookScript", "OnShow", function()
        if view.container ~= container or not view.dirty then return end
        lay.later("shown", 0, function()
            if view.dirty and view.container == container then BBB:RefreshDashboardView() end
        end)
    end)
    if type(UI.OnThemeChange) == "function" then pcall(UI.OnThemeChange, themeListener) end
    -- Prices and scans that land while the page is out of sight mark it, so its next
    -- showing reads them rather than the model it holds.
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
    lay.moneyForm()
    paintHeader(model)
    paintKpis(model)
    paintFlow(model)
    paintTop(model)
    paintStart(model)
    paintRecent(model)
    paintAuctions(model)
    lay.paintComing(model)
    paintTodo(model)
    paintStatus(model)
    paintChars(model)
    -- Layout AFTER the text is in (a column follows its widest mark) and the charts
    -- after the layout (a plot draws across the width the layout gave it).
    layout()
    paintGold(model)
    paintFlow(model)
    layout()
    if lay.goldMoved() then paintGold(model) end
end

-- The model's item value by hour and day, read only while the chart shows it; the realm's own
-- price state for the Price data line, read for the page alone.
lay.PAGE_MODEL = { prices = true }
lay.VALUE_MODEL = { value = true, prices = true }

-- Whether no price window the page can draw is open that can close: only open-ended
-- sources (WoW Forever's continuous delivery and scan) are left.
function lay.openEndedOnly()
    if type(BBB.PriceSurfaceExpiresAt) ~= "function" then return false end
    local ok, deadline, openEnded = pcall(BBB.PriceSurfaceExpiresAt, BBB)
    return ok and deadline == nil and openEnded == true
end

-- The retraction: while item values are on screen, one repaint is armed at the price
-- window's end. It RECOMPUTES — the repaint draws whatever the sources answer then —
-- and stands down when the section is hidden or stops drawing prices.
local function armRetraction(model)
    local container = view.container
    if container == nil then return end
    local items = type(model.items) == "table" and model.items or {}
    if items.state == "ok" and type(UI.ArmPriceRetraction) == "function" then
        -- A window that can close arms its deadline; an open-ended source (WoW
        -- Forever's continuous delivery) arms the coarse tick, so its ages move. Which
        -- one is read beside the arm: a repaint armed at a deadline closes a window the
        -- page on screen counted, even where nothing finite is left by the time it runs.
        view.drawnOpenEnded = lay.openEndedOnly()
        local ok, armed = pcall(UI.ArmPriceRetraction, container, lay.retract)
        view.retractionArmed = ok and armed == true
    else
        if type(UI.StandDownPriceRetraction) == "function" then
            pcall(UI.StandDownPriceRetraction, container)
        end
        view.retractionArmed = false
        view.drawnOpenEnded = false
    end
end

-- Defined with the notices below.
local notice

-- The task list's own deadline: the To do card names the list "good until" its
-- expiry and counts the Tasks section's ready rows, and both are wrong the moment it
-- passes. One timer per plan, armed at its expiry, never a poll: the page repaints
-- through the same notice a recorded balance takes (hidden, it waits for its next
-- showing).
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
    -- A second past it: the plan reads expired once the clock has reached it.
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

--- Repaint the whole page from a fresh model. The one repaint every trigger ends in.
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
    local painted = pcall(paintAll, model)
    view.dirty = false
    armRetraction(model)
    armPlanExpiry(model)
    lay.armComing(model)
    view.mark = painted and lay.reading(model, {}) or nil
    view.paints = (view.paints or 0) + 1
    return painted
end

-- Whether the range's newest bucket has moved past the one the model on screen ends on:
-- the chart's right edge, and the range the figures sum, move with it.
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

-- THE RETRACTION'S REPAINT. A window that closes, a range whose newest bucket moved or
-- a page a hidden notice left dirty rebuilds from the stores. A page drawn under
-- open-ended sources alone (WoW Forever's continuous delivery), with none that can close
-- since, only has words that count an age to move, so the tick repaints those from the
-- model on screen: a new delivery, a balance, a ledger row or a bag change each send
-- their own notice. A guildmate's scan closes on Forever too, and the repaint at its end
-- finds only the open-ended source left, so it is the arm, not the sources now, that
-- says which repaint this is.
function lay.retract()
    local model = view.model
    if view.container == nil then return end
    if model == nil or view.dirty or not view.drawnOpenEnded or not lay.openEndedOnly()
        or lay.rangeMoved(model) then
        BBB:RefreshDashboardView()
        return
    end
    lay.ages(model, true)
    view.agePaints = (view.agePaints or 0) + 1
end

-- The words on the page that count an age, painted again from the model on screen, and
-- the retraction armed again for the window it draws. `recent` paints the Recent card
-- too, whose dates read the model's own clock and the clock form (`lay.MARKED`).
function lay.ages(model, recent)
    pcall(paintKpis, model)
    pcall(paintStatus, model)
    if recent then pcall(paintRecent, model) end
    pcall(paintAuctions, model)
    pcall(lay.paintComing, model)
    pcall(paintChars, model)
    pcall(layout)
    if lay.goldMoved() then pcall(paintGold, model) end
    armRetraction(model)
end

-- WHAT THE PAGE WAS DRAWN FROM THAT NO NOTICE REACHES while it is out of sight, read at the
-- end of every repaint and again when the section is shown: the ledger's change mark, the
-- live balance (its series notice trails the money event), the price window, the scan and
-- policy words, the task list, the kill switches, the local day, the listings past their
-- end of life, a post not yet read, the roster row the mailbox and the balance are filed
-- on, whether the account's summaries hold the character playing yet, and whether it knows
-- Disenchant. Every other input sends its own notice, and a delivery or a scan landing marks
-- the page through its listeners (`lay.sourcesMoved`). test_dashboard_view.lua's input guard
-- holds the list against what the model reads.
lay.MARKED = { "ledger", "gold", "deadline", "openEnded", "scanAt", "autoscan", "sweeps",
    "unwritten", "standalone", "delivered", "generation", "app", "planStatus",
    "planSequence", "planExpires", "planTasks", "taskSync", "pricesOn", "ledgerOn", "clock",
    "day", "ended", "posted", "roster", "row", "rowGold", "rowGoldAt", "mailGold",
    "mailGoldAt", "mailCut", "mail", "ownSummary", "ownItems", "identity", "coming",
    "disenchant" }

-- The roster row's fields the model reads with no notice of their own, by reading key.
lay.ROW = { rowGold = "gold", rowGoldAt = "goldAt", mailGold = "mailGold",
    mailGoldAt = "mailGoldAt", mailCut = "mailGoldTruncated", mail = "mail" }

-- One accessor's first two answers, feature-detected and pcall'd; nil for either failure.
function lay.ask(name)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, first, second = pcall(fn, BBB)
    if not ok then return nil end
    return first, second
end

-- `lay.MARKED` read now into `out`, every key written (nil included).
function lay.reading(model, out)
    local ask = lay.ask
    out.pricesOn = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
    out.ledgerOn = BBB.LEDGER_ENABLED ~= false
    out.ledger = ask("LedgerRevision")
    out.gold = ask("LocalGoldNow")
    -- The window is read only where the page drew prices, as the retraction is armed
    -- (`armRetraction`): under the kill switch the page makes no price call at all.
    local items = type(model) == "table" and model.items or nil
    out.deadline, out.openEnded = nil, nil
    if out.pricesOn and type(items) == "table" and items.state == "ok" then
        out.deadline, out.openEnded = ask("PriceSurfaceExpiresAt")
    end
    out.scanAt = ask("LastScanSavedAt")
    out.autoscan = ask("AutoscanEnabled")
    out.sweeps = ask("ScanSweepAllowed")
    out.unwritten = ask("CollectionPolicyUnwritten")
    out.standalone = ask("IsStandalone")
    out.delivered = ask("PricesDeliveredWithoutScan")
    out.generation = ask("CollectionGeneration")
    local info = BBB.appInfo
    out.app = type(info) == "table" and info.appVersion or nil
    local plan = ask("WorkflowPlanState")
    if type(plan) ~= "table" then plan = {} end
    out.planStatus, out.planSequence = plan.status, plan.planSequence
    out.planExpires, out.planTasks = plan.expiresAt, plan.taskCount
    out.taskSync = ask("TaskSyncAllowed")
    -- The clock form the dates and the charts' hours are spelled in, and the local day the
    -- Recent card's clock words are read against: the server's hour, which moves the
    -- range, need not turn at the player's midnight.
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
    -- An identity that cannot key an upload (Notices.lua): its fault and missing parts.
    local identity = ask("IdentityHealth")
    out.identity = type(identity) == "table" and (tostring(identity.fault) .. ":"
        .. table.concat(type(identity.missing) == "table" and identity.missing or {}, ",")) or nil
    -- Sale gold on its way leaves it when its mail is due, which sends no notice.
    local coming = ask("SaleNoticesComing")
    out.coming = type(coming) == "table" and (tostring(coming.count) .. ":" .. tostring(coming.copper)
        .. ":" .. tostring(coming.nextDue)) or nil
    -- Learning or dropping Disenchant moves a bound copy's value and sends no notice.
    out.disenchant = ask("DisenchantKnownState")
    lay.own(out)
    return out
end

-- How many (listing reading, time-left band) pairs the end-of-life rule calls over at `now`
-- (Locations.lua `BBB.OwnedAuctionEnded`): a listing past its band leaves the count and the
-- value on the clock alone, so one more pair over is a page to read again, and so is one past
-- the minute a listing's own end next moves the card (Dashboard.lua `turns`). A page counting
-- listings it holds no reading time for reads again on every showing.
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

-- The account file and its roster, as Dashboard.lua reaches them (a corrupt database
-- raises on the read).
function lay.account()
    local global = BBB.db.global
    return global, global.characters
end

-- The roster row the character playing is filed under (Mail.lua files the mailbox there
-- and tells no page), and whether the account's capped summaries hold that character yet:
-- its first summary, written at a loading screen, can push an alt out.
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

-- Whether the model on screen still stands: no notice marked the page, its range has not
-- moved, nothing in `lay.MARKED` reads differently, and the price window it drew is
-- still open.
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

-- The page shown again from the model it holds, its age words read anew (the Recent card's
-- dates move only with the model). The To do card's badge rows follow the sidebar's own
-- pass, which the shell runs after every showing and which tells the card of any badge
-- that moved (BBB:NotifyDashboardTodo); its task-list line is in `lay.MARKED`.
function lay.reopen()
    local model = view.model
    view.dirty = false
    lay.ages(model)
    view.reopens = (view.reopens or 0) + 1
    return true
end

-- A delivery, a paste, a peer snapshot, a policy or a scan landed: the page reads its
-- stores again when it is next shown (an open one is repainted by the shell's own edge).
function lay.sourcesMoved()
    view.dirty = true
end

-- One run per `slot` for every call inside `delay`. A client with no timer runs it
-- now: a stale page is a worse answer than an eager one.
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

--- Collapse every notice that arrives inside `delay` into ONE repaint. `layoutOnly`
--- re-lays the page without re-reading the stores (a resize changes no figure).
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

-- What the To do card shows, as one string: each row's section, mark and count, and
-- the task list's line under them. Two reads that draw the same card read the same.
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

-- THE TO DO CARD ALONE, from the badges as they stand now. A sidebar badge that moves
-- under the open page (a profession window or the mailbox opening) changes the card
-- and nothing else on the page, so the card is read again and the page re-laid around
-- it (its height moves the cards under it); no store is read, and no chart redrawn
-- unless the gold chart's plot was holding room the card now takes. A read that draws
-- the card already on screen paints nothing.
function lay.todoPass()
    local model = view.model
    -- Never inside itself: a client with no timer runs a notice in the call that
    -- raised it, and a badge read must not start a second pass over the first.
    if view.container == nil or model == nil or view.todoBusy then return false end
    if type(BBB.DashboardTodo) ~= "function" then return BBB:RefreshDashboardView() end
    view.todoBusy = true
    local ok, todo = pcall(BBB.DashboardTodo, BBB)
    local painted = false
    if ok and type(todo) == "table" and lay.todoKey(todo) ~= lay.todoKey(model.todo) then
        model.todo = todo
        pcall(paintTodo, model)
        pcall(layout)
        if lay.goldMoved() then pcall(paintGold, model) end
        pcall(armPlanExpiry, model)
        view.todoPaints = (view.todoPaints or 0) + 1
        painted = true
    end
    view.todoBusy = false
    return painted
end

-- Whether the section is on screen: a hidden page is marked dirty and repaints when
-- it is next shown, rather than repainting for nobody.
local function visible()
    local ok, shown = call(view.container, "IsVisible")
    return ok and shown == true
end

notice = function(slot)
    if view.container == nil then return false end
    if not visible() then
        view.dirty = true
        return false
    end
    return BBB:ScheduleDashboardRefresh(slot, NOTIFY_DEBOUNCE)
end

--- A gold balance was recorded (GoldSeries.lua).
function BBB:NotifyDashboardSeries() return notice("series") end
--- A ledger row was admitted (Ledger.lua).
function BBB:NotifyDashboardLedger() return notice("ledger") end
--- An item reading changed (Dashboard.lua).
function BBB:NotifyDashboardItems() return notice("items") end
--- A section's nav badge moved (Window.lua): the To do card reads the same badges, so
--- it follows them while the page is on screen, on the next frame, once for however
--- many rows moved in this one (the shell re-reads every row on a click). A hidden
--- page waits for its next showing, whose paint reads them all again.
function BBB:NotifyDashboardTodo()
    if view.container == nil then return false end
    if not visible() then
        view.dirty = true
        return false
    end
    return lay.later("todo", 0, lay.todoPass)
end

--- The player pressed a range chip. Stored as their choice, and the page repaints.
function BBB:SetDashboardRange(id)
    if type(id) ~= "string" or RANGE_BY_ID[id] == nil then return false end
    if view.range == id then return false end
    -- A press elsewhere on the header closes the picker, as a pick does.
    lay.closePicker()
    view.range = id
    if type(self.StoreDashboardView) == "function" then self:StoreDashboardView("range", id) end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

--- The player pressed Gold or Item value above the chart (Retail and WoW Forever). Stored
--- as their choice, and the page repaints.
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

--- The player picked a scope: "all" or one character.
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

-- THE PICKER IS THE KIT'S POPUP LIST (UI.PopupList) hung under the scope field from the
-- field's right edge: the overlay surface over every window, which a press elsewhere or
-- Escape closes alone. This page gives it its rows: "All characters", then the whole
-- roster (the roll-up keeps fifty, and the poorest, the bank and mule alts, sort last),
-- each character's gold at the row's far end; past SCOPE_ROWS the list scrolls. The list
-- is as wide as its widest row. The window is clamped to the screen and at its minimum
-- height still holds SCOPE_ROWS under the field, so the list hangs inside the screen.
function lay.pickerInset()
    local t = UI.Theme
    if type(t) == "table" and type(t.space) == "function" then
        local ok, units = pcall(t.space, "md")
        if ok and type(units) == "number" and units > 0 then return units end
    end
    return 8
end

-- A row as the list binds it: the handles the page reads, and the character's gold,
-- whole gold or the silver under one (a young economy's purses are mostly silver).
function lay.pickerRow(row, item)
    row.scopeKey, row.text = item.scopeKey, row.caption
    lay.hearRightClick(row)
    if row.gold == nil then
        row.gold = newLabel(row, "small", "text.mid", "RIGHT", { width = 60 })
        call(row.gold, "SetPoint", "RIGHT", row, "RIGHT", -lay.pickerInset(), 0)
    end
    setValue(row.gold, item.gold)
end

-- An item's words on a row through the row's own sink, as the list binds them.
function lay.pickerWords(row, item)
    if item.untrusted ~= nil then return call(row, "SetUntrusted", item.untrusted) end
    return call(row, "SetWords", item.text)
end

-- What one bound row asks of the list: its name's whole width and its gold's.
function lay.pickerNeed(row, most)
    local gold = 0
    if lay.hasText(row.gold) then gold = math.ceil(textWidth(row.gold, most)) end
    return textWidth(row.caption), gold
end

function lay.pickerPick(_, item)
    return BBB:SetDashboardScope(item.scopeKey)
end

-- The list hangs from the field's right edge, a whole number of the field's pixels
-- under it: cut again at each opening, since a scale change moves the pixels.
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

-- The list as wide as its widest row, never under 180 nor past the page: a name stands
-- whole beside the gold column, which is as wide as its widest figure. A list that
-- scrolls measures every item through its first row, as the kit's dropdown does, so no
-- row scrolled into view outgrows it, and makes room for the scrollbar's band. Answers
-- whether the first row was borrowed.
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
    -- The list's own margin, read where it stood its first row.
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
        -- A name stops short of the gold column on a row that carries one.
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

-- Fill the list with everyone, then every character, and open it on the scope chosen:
-- from the top, or with the choice centred where it stands further down.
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
    -- Bound again over the first row wherever the measuring borrowed it.
    if not popup:ScrollTo(first) and borrowed then popup:Select(popup:Selected()) end
end

-- The picker, or the menu that forgets a character, put away by the page itself (a range press,
-- a pick, the page scrolling or going out of sight): in silence, where the player's own close
-- sounds.
function lay.closePicker()
    local popup = view.header and view.header.popup
    if popup ~= nil then popup:Close() end
    if view.forgetMenu then view.forgetMenu:Close() end
end

--- Open or close the scope picker, filled with the characters in this economy: the
--- player's press on the scope field. Answers whether it is open.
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

-- A RIGHT-CLICK ON A CHARACTER'S ROW, in the table or in the picker, which lists the ones the
-- table has no room for: the kit's menu at the pointer, headed by the row's own words, which tell
-- two characters of one name apart, with one press. The first arms it in place, the second
-- forgets (OwnCharacters.lua). As with the Ledger's Clear, the second counts only once "Press
-- again" has stood a moment, since a double-click is one intent, and not for long.
lay.FORGET_MIN_SECONDS = 0.4
lay.FORGET_MAX_SECONDS = 10

-- Whether a character's row offers it: never the one playing, nor on the Classic manifests.
function lay.forgettable(c)
    return type(BBB.ForgetCharacter) == "function" and type(UI.Menu) == "function"
        and type(c) == "table" and c.current ~= true
end

-- A row's right-click beside the click it was built with, which hears the left one alone.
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

--- The player forgot a character: the page is drawn again without it, on All characters where
--- it was the one shown.
function BBB:ForgetDashboardCharacter(key)
    if type(self.ForgetCharacter) ~= "function" or not self:ForgetCharacter(key) then return false end
    if view.scope == key then return self:SetDashboardScope("all") end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

-- What one chart's last draw did. It names no market figure: the gold chart is the
-- player's own balance and the flow chart their own sales and spending.
BBB._seams.DashboardPlotState = function(id)
    local record = view.plots and view.plots[id]
    if record == nil then return nil end
    local card = id == "gold" and view.gold or view.flow
    local plot = card and card.plot
    -- Each flow bar's slot, left edge and width in plot units: a copy.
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
        -- The gold chart's risers between steps, whether its area is a band over a
        -- raised floor, and the rules drawn where its roster changed.
        risers = record.risers, band = record.band, eventMarks = record.eventMarks,
        -- Which of the flow chart's scale marks stand: each peak, and the zero line's.
        markUp = record.markUp, markDown = record.markDown, markZero = record.markZero,
        pool = plot and plot.columns and #plot.columns or (plot and plot.up and #plot.up) or 0,
        lines = plot and plot.segments and #plot.segments or 0,
    }
end

-- The bucket the chart hover last read: the player's own balance or trading, never a
-- market figure.
BBB._seams.DashboardHoverState = function()
    local hover = view.hover
    if type(hover) ~= "table" then return {} end
    return { chart = hover.chart, index = hover.index, bucket = hover.bucket,
        copper = hover.copper, event = hover.event }
end

-- The page's own bookkeeping, which no frame shows: its range and scope, how often it and
-- the To do card repainted, the KPI face, the retraction armed, and the last layout.
BBB._seams.DashboardViewState = function()
    local content = view.content
    return {
        range = view.range, scope = view.scope, paints = view.paints or 0,
        -- What the chart plots: the player's choice, and what the last paint drew.
        chart = view.chartId, chartShown = view.goldShows,
        -- The retraction tick's repaints of the age words alone (lay.retract).
        agePaints = view.agePaints or 0,
        -- The showings that drew the model on screen again rather than reading the
        -- stores (lay.reopen).
        reopens = view.reopens or 0,
        -- The readings a showing compares before it reuses the page (lay.MARKED).
        marked = lay.MARKED,
        -- The To do card's own repaints, apart from the page's (lay.todoPass).
        todoPaints = view.todoPaints or 0,
        -- The face the KPI figures wear and how many tiles stand across (lay.kpiStrip).
        kpiFace = view.kpiFace or "numLarge", kpiAcross = view.kpiAcross,
        -- Whether the strip's coins stand compact, and the whole page's (lay.moneyForm).
        kpiTight = view.kpiTight == true, moneyTight = view.moneyTight == true,
        -- Whether the strip's coins stand a step under the table's (lay.kpiStrip).
        kpiSmall = view.kpiSmall == true,
        hovering = view.hover ~= nil, retraction = view.retractionArmed == true,
        content = content and {
            height = content.height, host = content.host, width = content.width,
            columns = content.columns, scrollMax = content.scrollMax or 0,
            -- Where the page stands NOW: the layout's own copy is as old as the last
            -- layout, and a wheel turn or a bar drag moves the page without one.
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

-- The page's blocks, declared: each is a card or a tile the section builds.
local BLOCK_IDS = { "gold", "change", "profit", "value", "flow", "top", "recent", "auctions",
    "todo", "sync", "characters" }

function BBB:DashboardBlockIds()
    local out = {}
    for i = 1, #BLOCK_IDS do out[i] = BLOCK_IDS[i] end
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

-- The section shown: a model that still stands (`lay.fresh`) is shown again with its age
-- words read anew; anything else is read again from the stores.
entry.activate = function()
    if view.gold == nil or view.tiles == nil then
        pinState("error")
        return false
    end
    if lay.fresh() then return lay.reopen() end
    view.dirty = false
    return BBB:RefreshDashboardView()
end

-- The shell's edge for data no section heard (prices or a task list landing while the page
-- is open): always read from the stores again.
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
    if view.container ~= nil and type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.container)
    end
    view.retractionArmed = false
    view.drawnOpenEnded = false
    return true
end

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end

-- The `/bbb verify` row for the read-only `dashboard` family (Actions.lua), registered at
-- load so a client whose TOC lists this file reads the surface available; the registry's
-- switches still decide. pcall'd: the registry raises on a second registration.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "dashboard")
end
