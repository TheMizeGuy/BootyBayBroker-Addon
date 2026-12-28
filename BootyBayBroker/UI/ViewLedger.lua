-- UI/ViewLedger.lua — the shell's Ledger section: THIS CHARACTER's own money evidence (a
-- per-character SavedVariables file, Ledger.lua) as a virtualized list, a summary band, a
-- drill-down and a footer for what the store could not record. Every figure in the trade
-- list is money the player's own transaction moved, so it renders freely. The arithmetic is
-- the store's (`BBB:LedgerSummary`); this file only displays it. Net is signed (the sign
-- carries the direction); a class never recorded reads "Not recorded yet", never 0; only
-- failures shout. Handles are kept on the container and panels for the price fence's frame
-- walk. On Retail and WoW Forever the chips beside the ranges turn between the trades, the
-- Holdings and Bought views (UI/ViewHoldings.lua) and the Profit view (UI/ViewProfit.lua) in the
-- section's place, and a press hands the trades on screen out as text (UI/CopyText.lua).
-- This file names no price reader, and its trade views ask none.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Locale files load after `UI/*.lua`, so a label read at load would be nil for the whole session.
-- Resolve it when it is shown.
local label = BBB.LocaleLabel

local SECTION_ID = "ledger"

local DAY = 24 * 60 * 60

-- One table for every text resolver, because Lua 5.1 allows a chunk 200 locals.
local TEXT = {}

-- Bytes of a stored item name shown in a chip or a meta line. The store admits longer ones.
local NAME_BYTES = 160

-- ── The texts ────────────────────────────────────────────────────────────────
--
-- Each key is written out in a resolver call, because `test_locales` finds the used keys that way.

function TEXT.titleText()
    if type(UI.SectionLabel) == "function" then
        local word = UI.SectionLabel(SECTION_ID)
        if type(word) == "string" then return word end
    end
    return SECTION_ID
end

function TEXT.scopeText()
    return label("UI_LEDGER_SCOPE", "This character's own record.")
end

-- A copied character folder or a rotated account leaves another character's rows in this file.
function TEXT.scopeSharedText()
    return label("UI_LEDGER_SCOPE_SHARED",
        "This character's record, with some rows another character recorded.")
end

function TEXT.metaText(rangeText, rows)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_META_ONE", "%s · %d row", rangeText, rows)
    end
    return BBB.FormatLabel("UI_LEDGER_META_MANY", "%s · %d rows", rangeText, rows)
end

function TEXT.metaDrilledText(name, shown, total)
    if total == 1 then
        return BBB.FormatLabel("UI_LEDGER_META_DRILLED_ONE", "%s · %d of %d row",
            name, shown, total)
    end
    return BBB.FormatLabel("UI_LEDGER_META_DRILLED_MANY", "%s · %d of %d rows",
        name, shown, total)
end

function TEXT.range24hText() return label("UI_LEDGER_RANGE_24H", "1 day") end
function TEXT.range7dText() return label("UI_LEDGER_RANGE_7D", "7 days") end
function TEXT.range30dText() return label("UI_LEDGER_RANGE_30D", "30 days") end
function TEXT.rangeAllText() return label("UI_LEDGER_RANGE_ALL", "All") end
-- The three with days in them, on a row too narrow for the word.
function TEXT.rangeShortText(days) return BBB.FormatLabel("TIME_UNIT_DAYS", "%d d", days) end
-- The Ledger's own list, among the views beside the ranges.
function TEXT.tradesText() return label("UI_LEDGER_TRADES", "Trades") end

local RANGES = {
    { id = "24h", seconds = DAY, text = TEXT.range24hText },
    { id = "7d", seconds = 7 * DAY, text = TEXT.range7dText },
    { id = "30d", seconds = 30 * DAY, text = TEXT.range30dText },
    { id = "all", seconds = nil, text = TEXT.rangeAllText },
}

local DEFAULT_RANGE = "30d"
local ALL_RANGE = "all"

local RANGE_BY_ID = {}
for i = 1, #RANGES do RANGE_BY_ID[RANGES[i].id] = RANGES[i] end

-- A kind missing here, from a later build, draws the muted glyph rather than its raw word.
local KIND_TEXT = {
    sale_invoice_observed = function()
        return label("UI_LEDGER_KIND_SALE", "Sold")
    end,
    -- A guided buy and the buyer's invoice are two routes of one trade, so they share a word.
    purchase_observed = function()
        return label("UI_LEDGER_KIND_SALE_BUYER", "Bought")
    end,
    post_observed = function()
        return label("UI_LEDGER_KIND_POST", "Posted")
    end,
    cancel_observed = function()
        return label("UI_LEDGER_KIND_CANCEL", "Cancelled")
    end,
    vendor_sale_observed = function()
        return label("UI_LEDGER_KIND_VENDOR_SALE", "Vendored")
    end,
    vendor_purchase_observed = function()
        return label("UI_LEDGER_KIND_VENDOR_PURCHASE", "Bought from a vendor")
    end,
    mail_sent_observed = function()
        return label("UI_LEDGER_KIND_MAIL_SENT", "Mailed")
    end,
    craft_observed = function()
        return label("UI_LEDGER_KIND_CRAFT", "Crafted")
    end,
    sale_invoice_recovered = function()
        return label("UI_LEDGER_KIND_SALE", "Sold")
    end,
}

function TEXT.recoveredKindText(word)
    return BBB.FormatLabel("UI_LEDGER_KIND_RECOVERED", "%s*", word)
end
function TEXT.recoveredText()
    return label("UI_LEDGER_RECOVERED_HOVER", "Rebuilt from the mail history.")
end
function TEXT.priceNotRecordedText()
    return label("UI_LEDGER_PRICE_NOT_RECORDED", "Price not recorded.")
end

-- A buyer's invoice has the same kind as a seller's, and its money flows the other way.
function TEXT.buyerKindText()
    return label("UI_LEDGER_KIND_SALE_BUYER", "Bought")
end

-- Their Gross is the asking total, not money that moved.
local LISTING_KINDS = { post_observed = true, cancel_observed = true }

-- Money cells drawn as a dash. Nobody paid a listing's Gross or Unit price; a mail's postage is not
-- recorded, and gold attached to a mail is no price of its items.
local DASHES = {
    listing = { gross = true, unit = true },
    mail = { fee = true, unit = true },
    mailNoGold = { fee = true, gross = true, unit = true },
    -- Rebuilt from the mail history, which has no bid, cut or price.
    recovered = { fee = true, gross = true, unit = true },
}

local SUMMARY_TEXT = {
    sales = function() return label("UI_LEDGER_SUM_SALES", "Sales") end,
    purchases = function() return label("UI_LEDGER_SUM_PURCHASES", "Purchases") end,
    fees = function() return label("UI_LEDGER_SUM_FEES", "Fees and deposits") end,
    net = function() return label("UI_LEDGER_SUM_NET", "Net (observed)") end,
}

local SUMMARY_ORDER = { "sales", "purchases", "fees", "net" }

local SUB_TEXT = {
    sales = function(n)
        if n == 1 then return BBB.FormatLabel("UI_LEDGER_SUB_SALES_ONE", "%d sale", n) end
        return BBB.FormatLabel("UI_LEDGER_SUB_SALES_MANY", "%d sales", n)
    end,
    purchases = function(n)
        if n == 1 then
            return BBB.FormatLabel("UI_LEDGER_SUB_PURCHASES_ONE", "%d purchase", n)
        end
        return BBB.FormatLabel("UI_LEDGER_SUB_PURCHASES_MANY", "%d purchases", n)
    end,
    fees = function(n)
        if n == 1 then return BBB.FormatLabel("UI_LEDGER_SUB_FEES_ONE", "%d fee", n) end
        return BBB.FormatLabel("UI_LEDGER_SUB_FEES_MANY", "%d fees", n)
    end,
}

-- The tile shows the fees less the returned deposits. The first %s is the count in words; the money
-- comes last, so a line too long for the tile folds before it.
function TEXT.feesBackText(countText, money)
    return BBB.FormatLabel("UI_LEDGER_SUB_FEES_BACK", "%s · returned %s", countText, money)
end

function TEXT.notRecordedText() return label("UI_LEDGER_NOT_RECORDED", "Not recorded yet") end

-- The columns the shared catalog has no title for. Each key also stands in `COLUMNS`, where
-- `test_locales` cannot see it; the two must agree.
function TEXT.colUnitText() return label("UI_LEDGER_COL_UNIT", "Unit price") end
function TEXT.colGrossText() return label("UI_LEDGER_COL_GROSS", "Gross") end
function TEXT.colFeeText() return label("UI_LEDGER_COL_FEE", "Fee") end
function TEXT.colNetText() return label("UI_LEDGER_COL_NET", "Net") end
function TEXT.colWhoText() return label("UI_LEDGER_COL_WHO", "Character") end

local COLUMN_TEXT = {
    unit = TEXT.colUnitText,
    gross = TEXT.colGrossText,
    fee = TEXT.colFeeText,
    net = TEXT.colNetText,
    who = TEXT.colWhoText,
}

function TEXT.grossTipText()
    return label("UI_LEDGER_GROSS_TIP",
        "Money paid or received. Posts and cancels have none; hover the row for its listing price.")
end

function TEXT.grossHiddenText()
    return label("UI_LEDGER_NET_TIP_GROSS_HIDDEN",
        "The Gross column does not fit at this width; each row's hover shows its Gross.")
end

-- Row hover lines for figures that have no column of their own.
function TEXT.hoverCutText() return label("UI_LEDGER_HOVER_CUT", "Auction house cut") end
function TEXT.hoverDepositText() return label("UI_LEDGER_HOVER_DEPOSIT", "Deposit") end
function TEXT.hoverDepositBackText()
    return label("UI_LEDGER_HOVER_DEPOSIT_BACK", "Deposit returned")
end
function TEXT.hoverListedText() return label("UI_LEDGER_HOVER_LISTED", "Listed at") end

function TEXT.hoverHeadText(kind, when)
    return BBB.FormatLabel("UI_LEDGER_HOVER_HEAD", "%s · %s", kind, when)
end

-- Money columns state no width and take `UI.MoneyColumnWidth()`. The other widths are fallbacks
-- that `measureColumns` replaces. A narrow window drops Character, Unit price, Fee, Gross and Type,
-- in that order; Unit price goes before Fee because Gross, Fee and Net then still read as a sum.
-- With the first three gone, a compact section cuts Type to its widest first word to keep Gross
-- (`fitKindColumn`).
local COLUMNS = {
    { key = "when", titleId = "WHEN", width = 96, cell = "text", priority = 1 },
    { key = "kind", titleId = "KIND", width = 80, cell = "text", priority = 2,
      shrinksAfterDrops = 3 },
    { key = "item", titleId = "ITEM", width = 118, min = 118, flex = true,
      cell = "item", priority = 1 },
    { key = "qty", titleId = "QTY", width = 32, cell = "num", justify = "RIGHT",
      priority = 1 },
    { key = "unit", titleKey = "UI_LEDGER_COL_UNIT", titleFallback = "Unit price",
      cell = "money", dropOrder = 2 },
    { key = "gross", titleKey = "UI_LEDGER_COL_GROSS", titleFallback = "Gross",
      cell = "money", priority = 3 },
    { key = "fee", titleKey = "UI_LEDGER_COL_FEE", titleFallback = "Fee",
      cell = "money", dropOrder = 3 },
    { key = "net", titleKey = "UI_LEDGER_COL_NET", titleFallback = "Net",
      cell = "money", priority = 1 },
    { key = "who", titleKey = "UI_LEDGER_COL_WHO", titleFallback = "Character",
      width = 76, cell = "text", dropOrder = 1, lead = true },
}

-- Never drops the Character column while `rows` belong to more than one character. Returns whether
-- they do, and the set of names the column is measured from.
local function keepWho(rows)
    local first, mixed = rows[1] and rows[1].character, false
    for i = 2, #rows do
        if rows[i].character ~= first then
            mixed = true
            break
        end
    end
    for i = 1, #COLUMNS do
        local column = COLUMNS[i]
        if column.key == "who" then
            column.ownDropOrder = column.ownDropOrder or column.dropOrder
            column.dropOrder = not mixed and column.ownDropOrder or nil
        end
    end
    if not mixed then return false, nil end
    local names = {}
    for i = 1, #rows do
        local name = rows[i].character
        if type(name) == "string" then names[name] = true end
    end
    return true, names
end

local MONEY_COLUMNS = { unit = true, gross = true, fee = true, net = true }

-- At file scope, so the filter loop builds no table per row and keystroke.
local SEARCH_KEYS = { "item", "who", "kind" }

-- What a tile's hover says when no row ever carried its class. Returns are never recorded.
local CLASS_TEXT = {
    sales = function()
        return label("UI_LEDGER_MISSING_SALES",
            "No sale has been recorded yet. Sales are read from invoice mail.")
    end,
    purchases = function()
        return label("UI_LEDGER_MISSING_PURCHASES",
            "No purchase has been recorded yet. An auction-house purchase is recorded"
            .. " when you buy it or open its invoice mail.")
    end,
    fees = function()
        return label("UI_LEDGER_MISSING_FEES",
            "No fee or deposit has been recorded yet. Invoices and the addon's posts"
            .. " record them.")
    end,
    returns = function()
        return label("UI_LEDGER_MISSING_RETURNS", "Expired-auction returns are not recorded.")
    end,
}

function TEXT.breakdownItemTitle()
    return label("UI_LEDGER_BREAKDOWN_ITEM", "This item, in this range")
end

function TEXT.breakdownCharTitle()
    return label("UI_LEDGER_BREAKDOWN_WHO", "All items, per character")
end

function TEXT.breakdownHintText()
    return label("UI_LEDGER_BREAKDOWN_HINT", "Click a row to see that item on its own.")
end

-- The tiles still total every item while one item is drilled.
function TEXT.drilledScopeText()
    return label("UI_LEDGER_SCOPE_DRILLED", "The totals below still count every item in this range.")
end

function TEXT.filterChipText(name)
    return BBB.FormatLabel("UI_LEDGER_FILTER_CHIP", "%s ×", name)
end

function TEXT.filterTipText()
    return label("UI_LEDGER_FILTER_TIP", "Show every row again.")
end

local ITEM_FIELD_TEXT = {
    moved = function() return label("UI_LEDGER_ITEM_MOVED", "Bought and sold") end,
    grossIn = function() return label("UI_LEDGER_ITEM_GROSS_IN", "Sales") end,
    grossOut = function() return label("UI_LEDGER_ITEM_GROSS_OUT", "Purchases") end,
    net = function() return label("UI_LEDGER_ITEM_NET", "Net") end,
    average = function()
        return label("UI_LEDGER_ITEM_AVERAGE", "Your average auction sale price")
    end,
}

local ITEM_FIELD_ORDER = { "moved", "grossIn", "grossOut", "net", "average" }

function TEXT.movedText(inQty, outQty)
    return BBB.FormatLabel("UI_LEDGER_ITEM_MOVED_VALUE", "%d bought, %d sold", inQty, outQty)
end

function TEXT.noSalesText()
    return label("UI_LEDGER_ITEM_NO_SALES", "No sales in this range")
end

-- Sold to a vendor in the range and never at auction, so there is no auction average.
function TEXT.vendorOnlyText()
    return label("UI_LEDGER_ITEM_VENDOR_ONLY", "Sold to vendors only")
end

function TEXT.charOverflowText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_LEDGER_WHO_MORE_ONE", "and %d more character", count)
    end
    return BBB.FormatLabel("UI_LEDGER_WHO_MORE_MANY", "and %d more characters", count)
end

-- Only rows the desktop app has collected age out; the rest stay until the cap. So the age is named
-- only while the app collects them.
function TEXT.keptText(rows, capacity)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_KEPT_ONE", "%d row kept (limit %d).", rows,
            capacity)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_KEPT_MANY", "%d rows kept (limit %d).", rows,
        capacity)
end

function TEXT.retentionText(days, rows, capacity)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_RETENTION_ONE",
            "%d row kept (limit %d). Rows the desktop app has read are removed after %d days.",
            rows, capacity, days)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_RETENTION_MANY",
        "%d rows kept (limit %d). Rows the desktop app collected are removed after %d days.",
        rows, capacity, days)
end

function TEXT.droppedText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_DROPPED_ONE",
            "%d old row was removed to make room.", count)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_DROPPED_MANY",
        "%d old rows were removed to make room.", count)
end

-- Consent the app never stated reads the same as consent refused: nothing leaves the computer
-- either way.
function TEXT.consentOffText()
    return label("UI_LEDGER_FOOTER_CONSENT_OFF", "Entries stay on this computer.")
end

function TEXT.laneOffText()
    return label("UI_LEDGER_FOOTER_LANE_OFF",
        "Recording is switched off in the addon, so nothing new is written.")
end

-- Without a desktop app the rows live in a local store nothing uploads. Every row leaves after the
-- retention window, and a full store refuses new rows instead of dropping old ones. `/bbb ledger`
-- uses these texts too.
function TEXT.localKeptText(rows, capacity, days)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_RETAINED_ONE",
            "%d row of %d kept on this computer. Rows older than %d days are removed.",
            rows, capacity, days)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_RETAINED_MANY",
        "%d rows of %d kept on this computer. Rows older than %d days are removed.",
        rows, capacity, days)
end

function TEXT.localFullText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
            "The Ledger is full: %d entry was not recorded.", count)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
        "The Ledger is full: %d entries were not recorded.", count)
end

function TEXT.standaloneText()
    return label("UI_LEDGER_FOOTER_STANDALONE", "Running without the desktop app: nothing is shared.")
end

-- Rows recorded before a desktop app connected stay as history beside the store the app reads.
function TEXT.localHistoryText(rows)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_HISTORY_ONE",
            "%d row is from before the desktop app was connected.",
            rows)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_HISTORY_MANY",
        "%d rows are from before the desktop app was connected.",
        rows)
end

-- Used while no desktop app is connected: the rows its store still holds, which the list shows too.
function TEXT.appHistoryText(rows)
    return BBB.FormatLabel("UI_LEDGER_FOOTER_APP_HISTORY",
        "Rows recorded while the desktop app was connected also stay on this computer: %d.", rows)
end

-- Shown before the local store fills, because a full one records nothing new.
function TEXT.nearlyFullText(percent, rows, capacity, days)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_NEARLY_FULL",
        "The ledger on this computer is %d%% full (%d of %d rows). Once full, it records no new"
        .. " rows until you clear old ones or rows older than %d days are removed.", percent, rows,
        capacity, days)
end

-- Clears the rows from before the range on screen and keeps the listed ones, or clears every row
-- when the player chose "All". "Show them" turns the range to All to list what would go, and the
-- press keeps the date it offered.
function TEXT.clearBeforeOneText(date)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_BEFORE_ONE", "Clear 1 row from before %s",
        date)
end
function TEXT.clearBeforeText(count, date)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_BEFORE", "Clear %d rows from before %s",
        count, date)
end
function TEXT.showThemText()
    return label("UI_LEDGER_LOCAL_CLEAR_SHOW", "Show them")
end
function TEXT.clearAllOneText()
    return label("UI_LEDGER_LOCAL_CLEAR_ALL_ONE", "Clear the 1 row")
end
function TEXT.clearAllText(count)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_ALL", "Clear all %d rows", count)
end
function TEXT.clearAgainText(count, date)
    if date ~= nil then
        if count == 1 then
            return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_AGAIN_BEFORE_ONE",
                "Press again to clear 1 row from before %s", date)
        end
        return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_AGAIN_BEFORE",
            "Press again to clear %d rows from before %s", count, date)
    end
    if count == 1 then
        return label("UI_LEDGER_LOCAL_CLEAR_AGAIN_ONE", "Press again to clear 1 row")
    end
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_AGAIN_MANY", "Press again to clear %d rows",
        count)
end
function TEXT.clearNoneOlderText()
    return label("UI_LEDGER_LOCAL_CLEAR_NONE_OLDER", "No older rows")
end
function TEXT.clearNoneWhyText()
    return label("UI_LEDGER_LOCAL_CLEAR_NONE_WHY",
        "Every row kept is inside this range. Choose a shorter range to clear the older"
        .. " ones.")
end
function TEXT.clearTipText()
    return label("UI_LEDGER_LOCAL_CLEAR_TIP",
        "Clears the rows older than the range chosen above and keeps the ones listed."
        .. " With All chosen, it clears them all.")
end
function TEXT.clearDatedTipText()
    return label("UI_LEDGER_LOCAL_CLEAR_TIP_DATED", "Keeps the rows from that day on.")
end

local FAULT_TEXT = {
    ledger_unkeyable_no_server_clock = function(count)
        if count == 1 then
            return BBB.FormatLabel("UI_LEDGER_FAULT_NO_CLOCK_ONE",
                "%d invoice could not be recorded: the game's server clock did not answer.",
                count)
        end
        return BBB.FormatLabel("UI_LEDGER_FAULT_NO_CLOCK_MANY",
            "%d invoices could not be recorded: the game's server clock did not answer.",
            count)
    end,
    ledger_invoice_held = function(count)
        if count == 1 then
            return BBB.FormatLabel("UI_LEDGER_FAULT_HELD_ONE",
                "%d invoice waits to be recorded until your realm is confirmed.", count)
        end
        return BBB.FormatLabel("UI_LEDGER_FAULT_HELD_MANY",
            "%d invoices wait to be recorded until your realm is confirmed.", count)
    end,
    ledger_invoice_arity = function(count)
        if count == 1 then
            return BBB.FormatLabel("UI_LEDGER_FAULT_ARITY_ONE",
                "%d mail reported an invoice the addon cannot read.", count)
        end
        return BBB.FormatLabel("UI_LEDGER_FAULT_ARITY_MANY",
            "%d mails reported an invoice the addon cannot read.", count)
    end,
    ledger_temp_invoices_seen = function(count)
        if count == 1 then
            return BBB.FormatLabel("UI_LEDGER_FAULT_TEMP_ONE",
                "%d Sale Pending mail was skipped. Its sale is recorded when the gold arrives.",
                count)
        end
        return BBB.FormatLabel("UI_LEDGER_FAULT_TEMP_MANY",
            "Sale Pending mails were skipped %d times. Sales are recorded when the gold arrives.",
            count)
    end,
    -- A refused invoice is read again on every later pass, so this counts attempts, not sales.
    ledger_invoice_refused = function(count)
        if count == 1 then
            return BBB.FormatLabel("UI_LEDGER_FAULT_REFUSED_ONE",
                "%d attempt to record a sale invoice failed this session.", count)
        end
        return BBB.FormatLabel("UI_LEDGER_FAULT_REFUSED_MANY",
            "%d attempts to record a sale invoice failed this session.", count)
    end,
}

local FAULT_ORDER = {
    "ledger_unkeyable_no_server_clock",
    "ledger_invoice_held",
    "ledger_invoice_arity",
    "ledger_temp_invoices_seen",
    "ledger_invoice_refused",
}

function TEXT.storeUnreadableText()
    return label("UI_LEDGER_STORE_UNREADABLE",
        "This character's ledger could not be read.")
end

function TEXT.emptyRangeText()
    return label("UI_LEDGER_EMPTY_RANGE",
        "Nothing was recorded in this range. A longer range reaches older rows.")
end

function TEXT.emptyRangeTitleText()
    return label("UI_LEDGER_EMPTY_RANGE_TITLE", "Nothing to show")
end

function TEXT.emptyRangeActionText()
    return label("UI_LEDGER_EMPTY_RANGE_ACTION", "Show all")
end

-- The press that hands the trades on screen out as text, and the box's line under how it is copied.
function TEXT.copyText() return label("UI_LEDGER_COPY", "Copy") end
function TEXT.copyTipText()
    return label("UI_LEDGER_COPY_TIP", "The trades in the list as text, for a sheet or a support ticket.")
end
function TEXT.copyLeftOutText(n)
    return BBB.FormatLabel("UI_LEDGER_COPY_LEFT_OUT", "Older trades left out: %d", n)
end

function TEXT.emptyFilterText()
    return label("UI_LEDGER_EMPTY_FILTER", "No row in this range matches the search.")
end

-- ── The view's state ────────────────────────────────────────────────────────

local view = {}

local function widgetsReady()
    return type(UI.List) == "function" and type(UI.Label) == "function"
        and type(UI.Frame) == "function" and type(UI.RowCache) == "function"
        and type(UI.MoneyText) == "function" and type(UI.Panel) == "function"
        and type(UI.Stack) == "function" and type(UI.TextBlock) == "function"
        and type(UI.Button) == "function" and type(UI.SectionHeader) == "function"
        and type(UI.ChipGroup) == "function"
end

local function themeRow(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.row) ~= "function" then return fallback end
    local ok, value = pcall(t.row, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

local function themeSpace(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.space) ~= "function" then return fallback end
    local ok, value = pcall(t.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

local function themeColor(token)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.color) ~= "function" then return nil end
    local ok, r, g, b, a = pcall(t.color, token)
    if not ok or type(r) ~= "number" then return nil end
    return r, g, b, a
end

local function stateEscape(id)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.state) ~= "function" then return nil end
    local ok, d = pcall(t.state, id)
    if not ok or type(d) ~= "table" or type(d.r) ~= "number" then return nil end
    return ("|cff%02x%02x%02x"):format(math.floor(d.r * 255 + 0.5),
        math.floor(d.g * 255 + 0.5), math.floor(d.b * 255 + 0.5))
end

local function faceSize(token)
    local t = UI.Theme
    if type(t) == "table" and type(t.fontSize) == "function" then
        local ok, size = pcall(t.fontSize, token)
        if ok and type(size) == "number" then return size end
    end
    return nil
end

-- ── The stored choice ────────────────────────────────────────────────────────
--
-- `db.profile.ledger` is created on the player's first change, never on open.
local function storedTable()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "ledger")
    if ok and type(section) == "table" then return section end
    return nil
end

local function storedRange()
    local section = storedTable()
    if section == nil then return DEFAULT_RANGE end
    local id = section.range
    if type(id) ~= "string" or RANGE_BY_ID[id] == nil then return DEFAULT_RANGE end
    return id
end

-- The player's choice of `key` ("range", or "view", nil for the trades).
local function storeChoice(key, value)
    local section = storedTable()
    if section == nil then
        if value == nil then return true end
        local db = BBB.db
        if type(db) ~= "table" then return false end
        if not pcall(function() db.profile.ledger = {} end) then return false end
        section = storedTable()
        if section == nil then return false end
    end
    section[key] = value
    return true
end

-- ── Reading the store ───────────────────────────────────────────────────────

local function ledgerEnabled()
    return BBB.LEDGER_ENABLED ~= false
end

local function ledgerState()
    if type(BBB.LedgerState) ~= "function" then return nil end
    local ok, state = pcall(BBB.LedgerState, BBB)
    if ok and type(state) == "table" then return state end
    return nil
end

local function ledgerSummary(filter)
    if type(BBB.LedgerSummary) ~= "function" then return nil end
    local ok, summary = pcall(BBB.LedgerSummary, BBB, filter)
    if ok and type(summary) == "table" then return summary end
    return nil
end

--- A Bridge without the accessor answers nil, which reads as not allowed: the entries stay here.
local function syncAllowed()
    if type(BBB.LedgerSyncAllowed) ~= "function" then return nil end
    local ok, allowed = pcall(BBB.LedgerSyncAllowed, BBB)
    if not ok then return nil end
    return allowed == true
end

-- A mail pass that never looked (`api` is `unread`) gives no fault line, never a 0.
local function mailInvoiceState()
    if type(BBB.MailInvoiceState) ~= "function" then return nil end
    local ok, state = pcall(BBB.MailInvoiceState, BBB)
    if not ok or type(state) ~= "table" then return nil end
    if state.api == "unread" then return nil end
    return state
end

local MAIL_FAULT_FIELD = {
    ledger_invoice_arity = "arityFaults",
    ledger_temp_invoices_seen = "tempInvoicesSeen",
    ledger_invoice_refused = "refused",
}

local function faultCount(word, state)
    if word == "ledger_unkeyable_no_server_clock" then
        if type(state) ~= "table" then return nil end
        local n = tonumber(state.unkeyable)
        if n == nil or n < 0 then return nil end
        return math.floor(n)
    end
    -- Kept in the character's file, so they count before a mailbox is opened.
    if word == "ledger_invoice_held" then
        local ok, waiting, _, forRealm = pcall(BBB.HeldInvoiceCount, BBB)
        return ok and forRealm and waiting or nil
    end
    local field = MAIL_FAULT_FIELD[word]
    if field == nil then return nil end
    local mail = mailInvoiceState()
    if mail == nil then return nil end
    local n = tonumber(mail[field])
    if n == nil or n < 0 or n ~= math.floor(n) then return nil end
    return n
end

-- ── The date cell ────────────────────────────────────────────────────────────
--
-- Where the client has no `date()`, `UI.WhenText` answers nil and the cell shows the age instead.
local function whenText(at, now)
    if type(UI.WhenText) == "function" then
        local stamps = view.stamps
        local held = stamps and stamps[at]
        if held ~= nil then return held end
        local ok, text = pcall(UI.WhenText, at, now)
        if ok and type(text) == "string" and text ~= "" then
            if stamps then stamps[at] = text end
            return text
        end
    end
    if type(BBB.ScanAgeText) == "function" then
        local ok, text = pcall(BBB.ScanAgeText, BBB, at)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

local function kindText(row)
    local recovered = row.kind == "sale_invoice_recovered"
    local text
    if (row.kind == "sale_invoice_observed" or recovered) and row.buyer then
        text = TEXT.buyerKindText()
    else
        local resolver = KIND_TEXT[row.kind]
        if type(resolver) ~= "function" then return nil end
        local ok, said = pcall(resolver)
        if not ok or type(said) ~= "string" then return nil end
        text = said
    end
    if recovered then return TEXT.recoveredKindText(text) end
    return text
end

--- The stored name, else the client's, else "Item <id>". An item the client is still loading
--- repaints the section when it arrives.
local function itemText(itemId, itemName)
    if type(itemName) == "string" and itemName ~= "" then return itemName end
    local id = tonumber(itemId)
    if id == nil then return nil end
    if type(UI.ItemName) == "function" then
        view.itemArrived = view.itemArrived or function() BBB:NotifyLedgerView() end
        local ok, name = pcall(UI.ItemName, id, view.itemArrived)
        if ok and type(name) == "string" then return name end
    end
    return BBB.FormatLabel("UI_LEDGER_ITEM_FALLBACK", "Item %d", id)
end

--- A copy of the store's record, which every summary shares, so nothing may write on the original.
--- Kept while the record lives (`view.shown` is weak).
local function displayRow(record)
    local shown = view.shown
    if shown == nil then
        shown = setmetatable({}, { __mode = "k" })
        view.shown = shown
    end
    local row = shown[record]
    if row == nil then
        row = {}
        for key, value in pairs(record) do row[key] = value end
        -- A craft is drawn as what it made, so it counts the pieces; the store's `qty` is its casts.
        if (row.outputQty or 0) > 0 then row.qty = row.outputQty end
        local qty = row.qty
        if qty and qty > 0 and row.gross > 0 then
            row.unit = math.floor(row.gross / qty)
        end
        row.listing = LISTING_KINDS[row.kind] == true
        if row.listing then
            row.dashes = DASHES.listing
        elseif row.kind == "mail_sent_observed" then
            row.dashes = row.gross > 0 and DASHES.mail or DASHES.mailNoGold
        elseif row.kind == "sale_invoice_recovered" then
            row.dashes = DASHES.recovered
            row.unpriced = row.buyer or nil
        end
        if type(BBB.LedgerVersion) == "function" then
            row.versionName, row.versionLink, row.versionTail = BBB:LedgerVersion(row.itemId, row.itemName)
        end
        shown[record] = row
    end
    row.kindText = kindText(row)
    row.itemText = itemText(row.itemId, row.itemName)
    row.quality = view.itemQuality(row.itemId)
    return row
end

-- Read once per item. One the client has not cached answers nil and is read again on the refill its
-- arrival causes.
function view.itemQuality(itemId)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local held = view.qualities
    if held == nil then
        held = {}
        view.qualities = held
    end
    if held[id] ~= nil then return held[id] end
    local quality = view.readQuality(id)
    held[id] = quality
    return quality
end

function view.readQuality(id)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemQualityByID or nil
    if type(read) == "function" then
        local ok, quality = pcall(read, id)
        if ok and type(quality) == "number" then return quality end
    end
    if type(UI.ItemName) == "function" then
        view.itemArrived = view.itemArrived or function() BBB:NotifyLedgerView() end
        pcall(UI.ItemName, id, view.itemArrived)
    end
    return nil
end

-- The Item column's `want`: the widest name in the range, so the names keep their room.
function view.widestItem(measure)
    local best, widest, seen = nil, -1, {}
    local rows = view.rangeRows or {}
    for i = 1, #rows do
        local row = rows[i]
        local id, name = tonumber(row.itemId), row.versionName
        if name == nil and id ~= nil and type(UI.ItemName) == "function" then name = UI.ItemName(id) end
        name = name or row.itemText
        if type(name) == "string" and not seen[name] then
            seen[name] = true
            local width = measure(name)
            if width > widest then best, widest = name, width end
        end
    end
    return best
end
-- The Type column's `want`: the widest kind in the range, so coin spacing never cuts it.
function view.widestKindSaid(measure)
    local best, widest, seen = nil, -1, {}
    local rows = view.rangeRows or {}
    for i = 1, #rows do
        local kind = rows[i].kindText
        if type(kind) == "string" and not seen[kind] then
            seen[kind] = true
            local width = measure(kind)
            if width > widest then best, widest = kind, width end
        end
    end
    return best
end
for i = 1, #COLUMNS do
    local key = COLUMNS[i].key
    if key == "item" then COLUMNS[i].want = view.widestItem end
    if key == "kind" then COLUMNS[i].want = view.widestKindSaid end
end

-- The last " - " part of a name (" - Page 26"), which tells it from its siblings, or nil.
function view.nameTail(name)
    if type(name) ~= "string" then return nil end
    local at = nil
    for found in name:gmatch("() %- ") do at = found end
    if at == nil or at <= 1 then return nil end
    return name:sub(at)
end

-- The row's item cell: by its id where it has one (the client's name, icon, quality and
-- link; the kept words until the client has the item), else the kept words alone, never
-- looked up by name. On Retail and WoW Forever a client's name too wide for the column keeps
-- its last " - " part whole and is cut before it, as a version's name keeps its suffix. A version the
-- kept words name (BBB:LedgerVersion) is drawn by those, made safe, and hovers as itself; any other
-- kept words are off disk and never take BindItem's trusted draw.
function view.bindItem(cell, record, text)
    local id = tonumber(record.itemId)
    if record.versionName ~= nil and type(cell.BindItem) == "function" then
        return cell:BindItem(id, record.versionName, record.quality, record.versionLink, record.versionTail)
    end
    if id ~= nil and BBB.FIRST_OPEN == true and type(cell.BindItem) == "function" then
        local name = type(UI.ItemName) == "function" and UI.ItemName(id) or nil
        local tail = view.nameTail(name)
        if tail ~= nil then return cell:BindItem(id, name, record.quality, nil, tail) end
    end
    if id ~= nil then
        cell:SetItem(id, record.quality, text)
    else
        cell:SetItem(nil, nil, text, true)
    end
end

-- The largest figure a money column draws over the range, which sizes the column.
function view.mostFigure(key)
    local most = nil
    local rows = view.rangeRows or {}
    for i = 1, #rows do
        local row = rows[i]
        local copper
        if key == "net" then
            copper = not row.unpriced and tonumber(row.signedNet) or nil
        elseif not (row.dashes ~= nil and row.dashes[key]) then
            copper = tonumber(row[key])
        end
        if copper ~= nil and copper < 0 then copper = -copper end
        if copper ~= nil and (most == nil or copper > most) then most = copper end
    end
    return most
end

-- The widest Net: the largest figure with its sign, in the spaced form, which is the wider one.
function view.signedSample()
    local most = view.mostFigure("net")
    if most == nil or most == 0 or type(BBB.FormatMoneyIcons) ~= "function"
        or type(UI.CompactMoney) ~= "function" then
        return nil
    end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, most)
    if not ok or type(text) ~= "string" then return nil end
    local coin = type(UI.CoinSize) == "function" and UI.CoinSize() or nil
    return "+" .. UI.CompactMoney(text, coin and math.ceil(coin) or nil, nil, false)
end

-- On Retail and WoW Forever the money columns are sized to the figures they hold, not to the widest
-- possible amount, so the Item column gets the rest.
function view.fitFigures()
    if BBB.FIRST_OPEN ~= true then return end
    for i = 1, #COLUMNS do
        local column = COLUMNS[i]
        if MONEY_COLUMNS[column.key] then
            local key = column.key
            column.figures = function() return view.mostFigure(key) end
            column.coinRoom = 1
            if key == "net" then column.sample = view.signedSample end
        end
    end
end

-- ── Money writers ───────────────────────────────────────────────────────────
--
-- Each region keeps one resolver (`_ledgerFn`), so a rebind allocates no closure.

-- `tight` asks for the compact form.
local function moneyString(copper, size, tight)
    if type(copper) ~= "number" or type(BBB.FormatMoneyIcons) ~= "function" then return nil end
    local magnitude = copper < 0 and -copper or copper
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, magnitude)
    if not ok or type(text) ~= "string" then return nil end
    if type(UI.CompactMoney) == "function" then
        text = UI.CompactMoney(text, size, nil, tight) or text
    end
    return text
end

local function writeText(region, text)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then return false end
    region._ledgerText = text
    if region._ledgerFn == nil then
        local owner = region
        region._ledgerFn = function() return owner._ledgerText end
    end
    return (pcall(region.SetResolver, region, region._ledgerFn))
end

-- Built once per colour-vision choice; the theme broadcast drops them.
local function signPrefix(copper)
    local key = copper > 0 and "ok" or "danger"
    local prefixes = view.signPrefixes
    if prefixes == nil then
        prefixes = {}
        view.signPrefixes = prefixes
    end
    local prefix = prefixes[key]
    if prefix == nil then
        local sign = copper > 0 and "+" or "-"
        local escape = stateEscape(key)
        prefix = escape ~= nil and (escape .. sign .. "|r") or sign
        prefixes[key] = prefix
    end
    return prefix
end

function view.listTight()
    local list = view.list
    if list == nil or type(list.MoneyTight) ~= "function" then return false end
    local ok, tight = pcall(list.MoneyTight, list)
    return ok and tight == true
end

-- The Net cells, tiles and breakdown hold composed strings, which no cell redraws when the list
-- changes its money form. They are spelled again here, so the pane shows one form.
function view.followNetForm()
    local provider = view.provider
    local tight = view.listTight()
    local moved = false
    if provider ~= nil and (provider.netTight == true) ~= tight then
        provider:SpellNets()
        pcall(view.list.Refresh, view.list)
        moved = true
    end
    if view.figuresTight ~= nil and view.figuresTight ~= tight and view.paintFigures ~= nil then
        view.paintFigures()
        moved = true
    end
    return moved
end

-- `size` is the face's, or nil for the table's. A signed figure leads with "+" or "-".
local function writeMoney(region, copper, size, signed)
    local text = moneyString(copper, size, view.listTight())
    if text == nil then
        if type(region) == "table" and type(region.SetCopper) == "function" then
            return region:SetCopper(copper)
        end
        return false
    end
    if signed and copper ~= 0 then text = signPrefix(copper) .. text end
    return writeText(region, text)
end

-- Remembers the colour, so a rebind that keeps it makes no client call.
local function tint(region, token)
    if type(region) ~= "table" or region._ledgerTint == token then return end
    local r, g, b, a = themeColor(token)
    if r == nil then return end
    region._ledgerTint = token
    pcall(region.SetTextColor, region, r, g, b, a)
end

function view.inkName(region, quality)
    if type(region) ~= "table" then return end
    local ok, r, g, b = false, nil, nil, nil
    if quality ~= nil and type(UI.QualityInk) == "function" then
        ok, r, g, b = pcall(UI.QualityInk, quality)
    end
    if ok and type(r) == "number" then
        region._ledgerTint = nil
        pcall(region.SetTextColor, region, r, g, b, 1)
    else
        tint(region, "text.hi")
    end
end

-- ── The provider ────────────────────────────────────────────────────────────
--
-- A row's id is its position in the unsorted, unfiltered set. It survives a sort or a filter but
-- not a refill, after which `reconcileSelection` moves the highlight.
local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key,
        type(value) == "string" and value or tostring(value))
end

local function makeProvider()
    local provider = {
        columns = COLUMNS,
        cache = UI.RowCache(COLUMNS),
        rows = {},
        index = {},
        filter = nil,
        item = nil,
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local record = self.rows[id]
        if record == nil then return end
        local cache = self.cache
        local dashes = record.dashes
        for c = 1, #COLUMNS do
            local key = COLUMNS[c].key
            local cell = cells[key]
            if cell ~= nil then
                if key == "net" then
                    -- The formatter may have answered nothing; then the cell's own setter draws the
                    -- figure.
                    local text = cache:Get(id, "net")
                    if text ~= nil then
                        writeText(cell, text)
                    else
                        writeMoney(cell, record.signedNet, nil, true)
                    end
                elseif key == "when" then
                    cell:SetUntrusted(whenText(record.at, view.fillNow))
                elseif key == "item" then
                    view.bindItem(cell, record, cache:Get(id, "item"))
                elseif dashes ~= nil and dashes[key] then
                    writeText(cell, "—")
                    tint(cell, "text.low")
                elseif MONEY_COLUMNS[key] then
                    -- `BindCopper` draws from a constant format, so a scroll builds no string.
                    if type(cell.BindCopper) == "function" then
                        cell:BindCopper(record[key])
                    else
                        cell:SetCopper(record[key])
                    end
                    tint(cell, "text.hi")
                elseif COLUMNS[c].cell == "num" then
                    cell:SetNumber(cache:Get(id, key))
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
    end

    -- Numbers, because money sorted as text would put 9c above 1g.
    local function sortValue(i, key)
        local row = provider.rows[i]
        if key == "when" then return row.at end
        if key == "net" then return row.signedNet end
        if row.dashes ~= nil and row.dashes[key] then return 0 end
        return row[key]
    end

    function provider:sort(key, dir)
        local numeric = MONEY_COLUMNS[key] or key == "qty" or key == "when"
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            numeric and sortValue or nil)
    end

    -- The search and the drill-down hold together, so either change rebuilds the index from both.
    function provider:setFilter(text)
        self.filter = text
        local answer = self:Reindex()
        -- Guarded, because the list takes a raise here for a provider that cannot filter and hides
        -- its search box.
        if view.onSearched ~= nil then pcall(view.onSearched) end
        return answer
    end

    function provider:SetItem(key)
        self.item = key
        return self:Reindex()
    end

    function provider:Reindex()
        local index, rows, item = self.index, self.rows, self.item
        self.cache:FilterIndex(index, #rows, SEARCH_KEYS, self.filter)
        if item == nil then return true end
        local write = 0
        for r = 1, #index do
            if rows[index[r]].itemKey == item then
                write = write + 1
                index[write] = index[r]
            end
        end
        for r = write + 1, #index do index[r] = nil end
        return true
    end

    --- Builds every string a bind reads, once per data change.
    function provider:Fill(rows)
        self.rows = rows or {}
        local cache = self.cache
        cache:InvalidateAll()
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "kind", row.kindText)
            memo(cache, i, "item", row.itemText)
            memo(cache, i, "qty", row.qty)
            memo(cache, i, "who", row.character)
        end
        self:SpellNets()
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        -- A drill-down that matches no row in the new range is dropped, or the list would look
        -- empty.
        if self.item ~= nil then
            local present = false
            for i = 1, #self.rows do
                if self.rows[i].itemKey == self.item then
                    present = true
                    break
                end
            end
            if not present then self.item = nil end
        end
        self:Reindex()
        return #self.rows
    end

    --- Spells every row's signed Net ahead of the binds. `key` holds all that changes the spelling,
    --- so a refill spells only the rows it has not drawn that way.
    function provider:SpellNets()
        local cache, size = self.cache, faceSize("num")
        local okSep, separator = false, nil
        if type(BBB.DigitGroupSeparator) == "function" then
            okSep, separator = pcall(BBB.DigitGroupSeparator)
        end
        local tight = view.listTight()
        self.netTight = tight
        local key = tostring(view.hues or 0) .. "|" .. tostring(size) .. "|"
            .. (okSep and type(separator) == "string" and separator or "?")
            .. (tight and "|tight" or "")
        for i = 1, #self.rows do
            local row = self.rows[i]
            local text = row.netKey == key and row.netText or nil
            if row.unpriced then
                text = "—"
            elseif text == nil then
                local copper = row.signedNet
                text = moneyString(copper, size, tight)
                if text ~= nil and copper ~= 0 then text = signPrefix(copper) .. text end
                row.netText, row.netKey = text, key
            end
            memo(cache, i, "net", text)
        end
    end

    function provider:RowAtOrdinal(ordinal)
        return self.rows[tonumber(ordinal) or 0]
    end

    -- The hover's title says these whole, even where their columns cut them.
    provider.hoverHeadKeys = { kind = true, when = true }

    function provider:hoverHead(id)
        local record = self.rows[id]
        if record == nil then return nil end
        local kind, when = record.kindText, whenText(record.at, view.fillNow)
        if kind ~= nil and when ~= nil then return TEXT.hoverHeadText(kind, when) end
        return kind or when
    end

    -- What no column on screen holds, closed by the Net so the lines add up. A listing's total is
    -- said only as the price it was listed at, because nobody paid it.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        local list = view.list
        -- Here the list shows the item's own tooltip and no title of its own, so the kind and date
        -- head these lines.
        if tonumber(record.itemId) ~= nil then
            write:Head(self:hoverHead(id))
            view.sayCutWho(record, write)
        end
        if record.kind == "sale_invoice_recovered" then
            write:Text(TEXT.recoveredText())
            if record.buyer then write:Text(TEXT.priceNotRecordedText()) end
            return
        end
        local function dropped(key)
            if list == nil or type(list.ColumnShown) ~= "function" then return false end
            local ok, shown = pcall(list.ColumnShown, list, key)
            return ok and shown == false
        end
        -- An amount the client never reported is absent in the store and reads 0 here, so a 0 is
        -- not written. Returns whether it wrote.
        local function money(resolver, copper, signed)
            if type(copper) ~= "number" or (copper == 0 and not signed) then return false end
            local text = moneyString(copper, nil)
            if text == nil then return false end
            if signed and copper ~= 0 then text = signPrefix(copper) .. text end
            write:Pair(resolver(), text)
            return true
        end
        local gross, fee, said = record.gross or 0, record.fee or 0, false
        local dashes = record.dashes
        if record.listing then
            if gross > 0 then money(TEXT.hoverListedText, gross) end
        else
            if dropped("unit") and not (dashes and dashes.unit) then
                money(TEXT.colUnitText, record.unit)
            end
            if dropped("gross") and gross > 0 then money(TEXT.colGrossText, gross) end
        end
        if record.kind == "sale_invoice_observed" and not record.buyer then
            said = money(TEXT.hoverCutText, fee)
            -- What the mail carried past the bid less the cut is the returned deposit, which only
            -- the Net includes.
            local returned = (record.signedNet or 0) - (gross - fee)
            if returned > 0 then said = money(TEXT.hoverDepositBackText, returned) or said end
        elseif record.kind == "post_observed" then
            said = money(TEXT.hoverDepositText, fee)
        elseif record.kind == "cancel_observed" then
            said = money(TEXT.hoverDepositBackText, record.net)
            said = money(TEXT.colFeeText, fee) or said
        end
        -- Alone, the Net would only repeat its own column.
        if said then money(TEXT.colNetText, record.signedNet, true) end
    end

    return provider
end

-- Shared by every drilled item with no row in the range, so it is frozen. Lua 5.1 calls
-- `__newindex` only for keys the table lacks, which is why the values live on `__index`.
local EMPTY_ITEM_FIGURES = setmetatable({}, {
    __index = { inQty = 0, outQty = 0, grossIn = 0, grossOut = 0, net = 0 },
    __newindex = function(_, key)
        error(("EMPTY_ITEM_FIGURES is shared and frozen; copy it before writing %s")
            :format(tostring(key)), 2)
    end,
    __metatable = false,
})

-- ── Small client-call helpers ───────────────────────────────────────────────

-- Frames cannot be destroyed, so the pool is fixed: four rows and an overflow line.
local CHARACTER_ROWS = 4

-- `UI.Label` and `UI.MoneyText` answer nil where `CreateFontString` refused. A raise here would
-- cost the player the whole tab.
local function put(region, method, value)
    if type(region) ~= "table" then return false end
    local fn = region[method]
    if type(fn) ~= "function" then return false end
    return (pcall(fn, region, value))
end

local function clear(region)
    -- Cleared, not only hidden: a hidden region still holds its figure, and the tests that fence
    -- prices read it.
    return put(region, "SetUntrusted", nil)
end

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, ...)
    if not ok then return false end
    return true, result
end

-- Nil where the client has not laid the frame out yet.
local function measured(value)
    if type(value) ~= "number" or value ~= value or value <= 0 then return nil end
    return value
end

local function measuredHeight(frame)
    local ok, value = call(frame, "GetHeight")
    return ok and measured(value) or nil
end

-- 0 for a cleared region, never less than `minimum` for one with text.
local function textHeight(region, minimum)
    if type(UI.TextHeight) ~= "function" then
        if type(region) ~= "table" then return 0 end
        return minimum or 0
    end
    local ok, value = pcall(UI.TextHeight, region, minimum)
    if not ok or type(value) ~= "number" or value ~= value then return minimum or 0 end
    return value
end

local function textWidth(region)
    if type(UI.TextWidth) ~= "function" then return 0 end
    local ok, value = pcall(UI.TextWidth, region, 0)
    if not ok or type(value) ~= "number" or value ~= value or value < 0 then return 0 end
    return value
end

-- Remembers the anchor, so a repaint that moves nothing makes no client call.
local function place(region, point, parent, x, y)
    if type(region) ~= "table" then return false end
    if region._ledgerPoint == point and region._ledgerX == x and region._ledgerY == y
        and region._ledgerParent == parent then
        return true
    end
    region._ledgerPoint, region._ledgerX, region._ledgerY = point, x, y
    region._ledgerParent = parent
    call(region, "ClearAllPoints")
    return (call(region, "SetPoint", point, parent, point, x, -y))
end

-- Pinned on both sides, so the region's width follows its parent.
local function placeSpan(region, parent, y, left, right)
    if type(region) ~= "table" then return false end
    left, right = left or 0, right or 0
    if region._ledgerPoint == "SPAN" and region._ledgerY == y and region._ledgerX == left
        and region._ledgerRight == right and region._ledgerParent == parent then
        return true
    end
    region._ledgerPoint, region._ledgerX, region._ledgerY = "SPAN", left, y
    region._ledgerRight, region._ledgerParent = right, parent
    call(region, "ClearAllPoints")
    call(region, "SetPoint", "TOPLEFT", parent, "TOPLEFT", left, -y)
    return (call(region, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", -right, -y))
end

local function setWidth(region, width)
    if type(region) ~= "table" or type(width) ~= "number" then return false end
    if width < 1 then width = 1 end
    if region._ledgerWidth == width then return true end
    region._ledgerWidth = width
    return (call(region, "SetWidth", width))
end

local function setHeight(region, height)
    if type(region) ~= "table" or type(height) ~= "number" then return false end
    if region._ledgerHeight == height then return true end
    region._ledgerHeight = height
    return (call(region, "SetHeight", height))
end

-- ── Measured columns ────────────────────────────────────────────────────────
--
-- Each text column fits the widest string it holds in the list's face, plus its head. The samples
-- are the widest strings to expect.
local COLUMN_PAD = 4
-- The sort arrow of `UI/List.lua`, 9 wide and 2 clear of the caption, sits at the head's right
-- edge.
local HEAD_ARROW_ROOM = 11
local CLOCK_SAMPLE = " 00:00"
local QTY_SAMPLE = "00000"
local CHARACTER_SAMPLE = "Bartholomewx"
-- A longer name is cut, and whole on the row's hover.
local CHARACTER_MAX = 160
-- Wider than any list, so on Retail and WoW Forever the column drops first when every row is one
-- character's.
local CHARACTER_ONE = 2 ^ 20
local ITEM_SAMPLE = "Netherweave Cloth"

local function measure(probe, text)
    if probe == nil or type(text) ~= "string" or text == "" then return 0 end
    put(probe, "SetUntrusted", text)
    return textWidth(probe)
end

-- Says the character's name where its column shows it cut.
function view.sayCutWho(record, write)
    local list, name = view.list, record.character
    if list == nil or type(name) ~= "string" or name == "" then return end
    local okShown, shown = call(list, "ColumnShown", "who")
    local okWidth, width = call(list, "ColumnWidth", "who")
    if not (okShown and shown and okWidth and type(width) == "number") then return end
    local probe = view.probeBody
    if probe == nil then return end
    local wide = measure(probe, name)
    clear(probe)
    call(probe, "Hide")
    if wide > width then write:Pair(TEXT.colWhoText(), name) end
end

local function widestDigits(probe, sample)
    local widest = 0
    for d = 0, 9 do
        local w = measure(probe, (sample:gsub("0", tostring(d))))
        if w > widest then widest = w end
    end
    return widest
end

local function clockForm()
    if type(UI.ClockMilitary) ~= "function" then return nil end
    local ok, military = pcall(UI.ClockMilitary)
    if not ok then return nil end
    return military
end

local function widestDate(probe)
    local widest = 0
    if type(UI.WidestStamp) == "function" then
        local ok, width = pcall(UI.WidestStamp, function(text) return measure(probe, text) end)
        if ok and type(width) == "number" then widest = width end
    end
    if widest == 0 then widest = widestDigits(probe, "Sep 00" .. CLOCK_SAMPLE) end
    return widest
end

-- The widest kind word among `kinds`, or among all of them without a set, and the widest first
-- word, which is the narrowest the column is cut to.
local function widestKind(probe, kinds)
    local widest, first = 0, 0
    local function take(text)
        if type(text) ~= "string" then return end
        local w = measure(probe, text)
        if w > widest then widest = w end
        local lead = text:match("^(%S+)%s")
        w = lead ~= nil and measure(probe, lead) or w
        if w > first then first = w end
    end
    if kinds ~= nil then
        for word in pairs(kinds) do take(word) end
        return widest, first
    end
    take(TEXT.buyerKindText())
    for _, resolver in pairs(KIND_TEXT) do
        local ok, text = pcall(resolver)
        if ok then take(text) end
    end
    return widest, first
end

local function headText(column)
    if column.titleId ~= nil and type(UI.ColumnLabel) == "function" then
        local ok, text = pcall(UI.ColumnLabel, column.titleId)
        if ok and type(text) == "string" then return text end
    end
    local resolver = COLUMN_TEXT[column.key]
    if resolver ~= nil then
        local ok, text = pcall(resolver)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

-- Returns true when a width moved: the caller must then hand the list its provider again. `kinds`
-- are the words the range holds; nil measures every word.
local function measureColumns(kinds)
    local body, num = view.probeBody, view.probeNum
    if body == nil or num == nil then return false end
    -- A face not loaded yet measures nothing. The declared widths then stay.
    if measure(body, CLOCK_SAMPLE) <= 0 then
        clear(body)
        return false
    end
    local changed = false
    for i = 1, #COLUMNS do
        local column = COLUMNS[i]
        if column.cell ~= "money" then
            local content, firstWord
            if column.key == "when" then
                content = widestDate(body)
            elseif column.key == "kind" then
                content, firstWord = widestKind(body, kinds)
            elseif column.key == "qty" then
                content = widestDigits(num, QTY_SAMPLE)
            elseif column.key == "who" then
                content = measure(body, CHARACTER_SAMPLE)
                if view.whoNames ~= nil then
                    for name in pairs(view.whoNames) do
                        local width = measure(body, name)
                        if width > content then content = width end
                    end
                    if content > CHARACTER_MAX then content = CHARACTER_MAX end
                end
            else
                -- The icon is not counted: no column drops for it, and the item's tooltip has the
                -- whole name.
                content = measure(body, ITEM_SAMPLE)
            end
            local head = measure(body, headText(column)) + HEAD_ARROW_ROOM
            local width = math.ceil(math.max(head, content + COLUMN_PAD))
            if column.key == "who" and BBB.FIRST_OPEN == true and not view.mixed then
                width = CHARACTER_ONE
            end
            if firstWord ~= nil then
                local floor = math.ceil(math.max(head, firstWord + COLUMN_PAD))
                view.kindColumn, view.kindFloor = column, floor < width and floor or nil
            end
            if column.flex then
                if column.min ~= width then
                    column.min, column.width = width, width
                    changed = true
                end
            elseif column.width ~= width then
                column.width = width
                changed = true
            end
        end
    end
    view.measuredKinds = kinds
    view.measuredClock = clockForm()
    -- `SetUntrusted` shows the region it writes, so the probes are hidden again.
    clear(body)
    clear(num)
    call(body, "Hide")
    call(num, "Hide")
    return changed
end

local function kindsOf(rows)
    local kinds, count = {}, 0
    for i = 1, #rows do
        local word = rows[i].kindText
        if type(word) == "string" and not kinds[word] then
            kinds[word] = true
            count = count + 1
        end
    end
    if count == 0 then return nil end
    return kinds
end

local function sameKinds(a, b)
    if a == nil or b == nil then return a == b end
    for word in pairs(a) do if not b[word] then return false end end
    for word in pairs(b) do if not a[word] then return false end end
    return true
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- For a class no row has ever carried.
function TEXT.unrecordedText() return "—" end

local function drilledItem()
    return view.provider and view.provider.item or nil
end

local function classCounts(rows)
    local counts = { sales = 0, purchases = 0, fees = 0 }
    for i = 1, #rows do
        local row = rows[i]
        if (row.sale or 0) > 0 then counts.sales = counts.sales + 1 end
        -- A purchase rebuilt from the mail history has no price but still counts.
        if (row.purchase or 0) > 0 or (row.kind == "sale_invoice_recovered" and row.buyer) then
            counts.purchases = counts.purchases + 1
        end
        if (row.cost or 0) ~= 0 then counts.fees = counts.fees + 1 end
    end
    return counts
end

local function paintSummary()
    local band = view.summary
    if band == nil then return false end
    view.figuresTight = view.listTight()
    local figures = view.figures or {}
    local seen = view.classesSeen or {}
    -- A cancel that cost nothing books its returned deposit with no fee, so a moved figure counts
    -- as seen.
    local feesSeen = seen.fees or (tonumber(figures.fees) or 0) ~= 0
    local anySeen = seen.sales or seen.purchases or feesSeen or seen.mailed
    local stored = (view.storedRows or 0) > 0
    local counts = classCounts(view.rangeRows or {})
    local size = faceSize(view.tileFace or "numLarge")
    if type(UI.CoinSize) == "function" then size = UI.CoinSize(size) end
    for i = 1, #SUMMARY_ORDER do
        local key = SUMMARY_ORDER[i]
        local cell = band.cells[key]
        if cell ~= nil then
            local copper = figures[key]
            -- Gold mailed away has no tile but is part of the Net.
            local unrecorded = not view.unreadable
                and ((key == "net" and not anySeen)
                    or (key ~= "net" and not (key == "fees" and feesSeen or seen[key])))
            cell.unrecorded = unrecorded
            cell.backCount, cell.backMoney = nil, nil
            if unrecorded then
                put(cell.value, "SetResolver", TEXT.unrecordedText)
                -- In an empty store the list says this once for every class.
                if stored and key ~= "net" then
                    put(cell.sub, "SetResolver", TEXT.notRecordedText)
                else
                    clear(cell.sub)
                end
            elseif type(copper) == "number" then
                -- Fees less returned deposits can come out ahead. That is money in, so it gets a
                -- sign.
                if key == "fees" and copper < 0 then
                    writeMoney(cell.value, -copper, size, true)
                else
                    writeMoney(cell.value, copper, size, key == "net")
                end
                local sub = SUB_TEXT[key]
                local back = key == "fees" and tonumber(figures.depositsBack) or nil
                local backText = back ~= nil and back > 0
                    and moneyString(back, nil, view.listTight()) or nil
                if sub ~= nil and backText ~= nil then
                    -- Kept in parts, because `fitFeesBack` folds the line at the tile's width.
                    cell.backCount, cell.backMoney = sub(counts[key] or 0), backText
                    writeText(cell.sub, TEXT.feesBackText(cell.backCount, backText))
                elseif sub ~= nil then
                    put(cell.sub, "SetUntrusted", sub(counts[key] or 0))
                else
                    clear(cell.sub)
                end
            else
                clear(cell.value)
                clear(cell.sub)
            end
        end
    end
    return true
end

local function paintItemPanel()
    local panel = view.itemPanel
    if panel == nil then return false end
    view.figuresTight = view.listTight()
    local itemKey = drilledItem()
    if itemKey == nil then
        -- Cleared, so the panel never comes back naming the last item.
        clear(panel.name)
        clear(panel.noSales)
        call(panel.icon, "Hide")
        call(panel.itemHover, "SetItem", nil)
        call(panel.nameHover, "SetItem", nil)
        for i = 1, #panel.rows do
            clear(panel.rows[i].name)
            clear(panel.rows[i].value)
        end
        return true
    end
    local rollup = view.totals and view.totals.itemsByKey or nil
    local figures = (rollup and rollup[itemKey]) or EMPTY_ITEM_FIGURES
    -- An item filed by id is keyed "i:<id>", which is never shown.
    local id = type(itemKey) == "string" and tonumber(itemKey:match("^i:(%d+)$")) or nil
    put(panel.name, "SetUntrusted", id and itemText(id, nil) or itemKey)
    -- Shown only where the client drew one, so an item still loading leaves no empty slot before
    -- its name.
    local iconId = id or tonumber(figures.itemId)
    local quality = iconId and view.itemQuality(iconId) or nil
    local drawn = false
    if panel.icon ~= nil and iconId ~= nil and type(panel.icon.SetItem) == "function" then
        pcall(panel.icon.SetItem, panel.icon, iconId, quality)
        local ok, shown = call(panel.icon.icon, "IsShown")
        drawn = ok and shown == true
    end
    call(panel.icon, drawn and "Show" or "Hide")
    call(panel.itemHover, "SetItem", drawn and iconId or nil)
    call(panel.nameHover, "SetItem", iconId)
    view.inkName(panel.name, quality)
    clear(panel.noSales)
    local size = faceSize("num")
    for i = 1, #ITEM_FIELD_ORDER do
        local key = ITEM_FIELD_ORDER[i]
        local row = panel.rows[i]
        if row ~= nil then
            put(row.name, "SetResolver", ITEM_FIELD_TEXT[key])
            if key == "moved" then
                put(row.value, "SetUntrusted", TEXT.movedText(figures.inQty, figures.outQty))
            elseif key == "average" and type(figures.average) ~= "number" then
                -- Words belong in the prose face, so they have their own region.
                clear(row.value)
                put(panel.noSales, "SetResolver", figures.unpricedSale and TEXT.priceNotRecordedText
                    or figures.vendorSold and TEXT.vendorOnlyText or TEXT.noSalesText)
            else
                local copper = figures[key]
                if type(copper) == "number" then
                    writeMoney(row.value, copper, size, key == "net")
                else
                    clear(row.value)
                end
            end
        end
    end
    return true
end

local function paintCharacterPanel()
    local panel = view.charPanel
    if panel == nil then return false end
    view.figuresTight = view.listTight()
    local entries = (view.totals and view.totals.characters) or {}
    local size = faceSize("num")
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        local entry = entries[i]
        if entry == nil then
            clear(row.name)
            clear(row.value)
        else
            put(row.name, "SetUntrusted", entry.character)
            -- Signed, because the panel is ordered by the size of the net: a big loss stands beside
            -- a big gain.
            writeMoney(row.value, entry.net, size, true)
        end
    end
    if #entries > #panel.rows then
        put(panel.more, "SetUntrusted", TEXT.charOverflowText(#entries - #panel.rows))
    else
        clear(panel.more)
    end
    return true
end

function view.paintFigures()
    paintSummary()
    paintItemPanel()
    paintCharacterPanel()
end

-- How to open the breakdown, while the list shows a row to click.
local function paintHint()
    local hint = view.hint
    if hint == nil then return false end
    local rows = view.provider ~= nil and view.provider:count() or 0
    view.hintRows = rows > 0
    if drilledItem() == nil and rows > 0 then
        put(hint, "SetResolver", TEXT.breakdownHintText)
    else
        clear(hint)
    end
    call(view.copy, rows > 0 and "Show" or "Hide")
    return true
end

-- ── The trades on screen as text ────────────────────────────────────────────

-- The most trades one text holds: past them the game's own box stutters.
view.COPY_ROWS = 1000

-- An amount to the copper in letters, which a sheet and a ticket take where a coin's picture is lost.
function view.plainMoney(copper)
    local size = copper < 0 and -copper or copper
    local gold, silver, rest = math.floor(size / 10000), math.floor(size / 100) % 100, size % 100
    local text = ("%dc"):format(rest)
    if gold > 0 then
        text = ("%.0fg %02ds %02dc"):format(gold, silver, rest)
    elseif silver > 0 then
        text = ("%ds %02dc"):format(silver, rest)
    end
    return copper < 0 and "-" .. text or text
end

-- The trades the range, the search and a picked item leave in the list, newest first: the columns' own
-- heads, then a line each with tabs between, and how many past COPY_ROWS were left out. A cell the list
-- draws a dash in is empty, and no buyer is in it, since the Ledger keeps none.
function view.tradesAsText()
    local provider, ids = view.provider, {}
    for i = 1, provider and #provider.index or 0 do ids[i] = provider.index[i] end
    -- The rows were filled newest first, whatever the list is sorted by now.
    table.sort(ids)
    local function words(value) return (tostring(value or ""):gsub("[%c|]", " ")) end
    local function line(cell)
        local cells = {}
        for i = 1, #COLUMNS do
            if COLUMNS[i].key ~= "who" then cells[#cells + 1] = words(cell(COLUMNS[i])) end
        end
        return table.concat(cells, "\t")
    end
    local lines = { line(headText) }
    for i = 1, math.min(#ids, view.COPY_ROWS) do
        local row = provider.rows[ids[i]]
        lines[#lines + 1] = line(function(column)
            local key = column.key
            if key == "when" then
                local ok, text = pcall(_G.date, "%Y-%m-%d %H:%M", row.at)
                return ok and text or whenText(row.at, view.fillNow)
            end
            if key == "kind" then return row.kindText end
            if key == "item" then return row.itemText end
            if key == "qty" then return row.qty end
            if row.dashes ~= nil and row.dashes[key] or (key == "net" and row.unpriced) then return nil end
            local copper = row[key == "net" and "signedNet" or key]
            return type(copper) == "number" and view.plainMoney(copper) or nil
        end)
    end
    return table.concat(lines, "\n"), math.max(0, #ids - view.COPY_ROWS)
end

function view.showCopy()
    local provider = view.provider
    if provider == nil or provider:count() == 0 or type(UI.ShowCopyText) ~= "function" then return false end
    local text, left = view.tradesAsText()
    return UI.ShowCopyText({ title = TEXT.titleText, text = text, hint = function()
        if left == 0 then return UI.CopyTextHint() end
        return UI.CopyTextHint() .. "\n" .. TEXT.copyLeftOutText(left)
    end })
end

-- The foot of the trade list: its line, and at the right end the press that hands the trades out as text.
-- With no trade listed there is nothing to hand out, and no row.
function view.buildHintRow(host)
    local height = tonumber(UI.WINDOW_HIT_TARGET) or 22
    local row = UI.Frame(host, { height = height, point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if row == nil then return nil end
    -- Underscored, since the container publishes it: a frame walk names a control by one handle.
    row._copy = UI.Button(row, { kind = "secondary", fit = true, height = height,
        key = "UI_LEDGER_COPY", fallback = TEXT.copyText(),
        tooltipKey = "UI_LEDGER_COPY_TIP", tooltipFallback = TEXT.copyTipText(),
        point = { "RIGHT", row, "RIGHT", 0, 0 },
        onClick = function() view.showCopy() end })
    function row:SetTextWidth(width)
        local ok, press = call(self._copy, "FitWidth")
        put(view.hint, "SetTextWidth", width - (ok and tonumber(press) or 0) - themeSpace("md", 8))
    end
    function row:ContentHeight()
        if not view.hintRows then return 0 end
        local ok, words = call(view.hint, "ContentHeight")
        return math.max(ok and tonumber(words) or 0, height)
    end
    return row
end

-- The Copy press is taller than the line beside it: the gaps around their row give the difference, so the
-- list keeps its height.
function view.spaceHint()
    local _, words = call(view.hint, "ContentHeight")
    local _, press = call(view.copy, "GetHeight")
    words, press = tonumber(words) or 0, tonumber(press) or 0
    local close = words > 0 and words < press
    view.hintSpec.gap, view.footSpec.gap = close and "xs" or "sm", close and "xs" or "md"
end

-- Another character's rows are named even while an item is drilled, because the tiles total them.
function view.paintScope()
    local header = view.header
    if header == nil then return end
    local resolver = view.mixed and TEXT.scopeSharedText
        or (drilledItem() ~= nil and TEXT.drilledScopeText or TEXT.scopeText)
    -- Holdings lists every character's goods, and its own pick says whose; Profit counts this one's.
    if view.holdShown == "holdings" then resolver = false end
    if view.profitShown then resolver = TEXT.scopeText end
    if view.scopeResolver == resolver then return end
    view.scopeResolver = resolver
    call(header, "SetHint", resolver or nil)
end

-- ── The local store's clear press ───────────────────────────────────────────
--
-- Two presses: the first arms and names the count, the second clears exactly those rows. The second
-- counts only after a short wait, so a double-click cannot clear, and not after a long one. A range
-- change or hiding the section disarms it.
local CLEAR_CONFIRM_MIN_SECONDS = 0.4
local CLEAR_CONFIRM_MAX_SECONDS = 10
local CLEAR_MIN_WIDTH = 150
local CLEAR_MAX_WIDTH = 340
local CLEAR_PAD = 12

local function frameNow()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" and value == value then return value end
    return nil
end

-- The local midnight that starts the day of `at`, or `at` itself where the client cannot say.
local function dayStart(at)
    local fn = _G.date
    if type(at) ~= "number" or type(fn) ~= "function" then return at end
    local start, day = at, nil
    -- On the day the clocks change the first pass misses midnight by an hour. The second goes back to it,
    -- or, from the evening before, on to it.
    for _ = 1, 2 do
        local ok, wall = pcall(fn, "*t", start)
        if not ok or type(wall) ~= "table" then return start end
        local into = (tonumber(wall.hour) or 0) * 3600 + (tonumber(wall.min) or 0) * 60
            + (tonumber(wall.sec) or 0)
        if day ~= nil and wall.day ~= day then return start + DAY - into end
        day = wall.day
        if into <= 0 then return start end
        start = start - into
    end
    return start
end

local function localClearCount(before)
    if type(BBB.LedgerLocalClearCount) ~= "function" then return 0 end
    local ok, count = pcall(BBB.LedgerLocalClearCount, BBB, before)
    if ok and type(count) == "number" then return count end
    return 0
end

-- Through the button's `SetWords`, which resolves the words again on every Refresh. The press is
-- sized to them.
local function countedCaption(button, words)
    if type(button) ~= "table" then return end
    call(button, "SetWords", words)
    local region = button.caption
    local need = region ~= nil and textWidth(region) or 0
    local width = math.max(CLEAR_MIN_WIDTH, math.min(CLEAR_MAX_WIDTH,
        math.ceil(need + 2 * CLEAR_PAD)))
    call(button, "SetWidth", width)
    if region ~= nil then call(region, "SetWidth", width - 4) end
end

-- After "Show them" the range reads All, while the press keeps the day in its caption.
function view.clearTip()
    if view.showBefore ~= nil then return TEXT.clearDatedTipText() end
    return TEXT.clearTipText()
end

-- Only once the store has refused a row or is nearly full, and holds a row to clear.
local function clearOffered(state)
    if type(state) ~= "table" or not state.localOnly then return false end
    if (tonumber(state.localRefused) or 0) <= 0 and state.localNearFull ~= true then
        return false
    end
    return localClearCount(nil) > 0
end

local function showArmed(row, armed)
    if row == nil then return end
    call(row.clear, armed and "Hide" or "Show")
    call(row.confirm, armed and "Show" or "Hide")
    call(row.show, (not armed and row._showable) and "Show" or "Hide")
end

local function paintClear()
    local row = view.clearRow
    local clearPress = row and row.clear
    if clearPress == nil then return false end
    local offered = clearOffered(view.state)
    local wasShown = row._offered == true
    row._offered = offered
    if not offered then
        view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
        row._showable = false
        showArmed(row, false)
        call(row, "Hide")
        return wasShown
    end
    call(row, "Show")
    -- From the start of the range's first day, which the caption names. This keeps a few unlisted
    -- hours, the safe side of a delete. While "Show them" lists every row, the day it offered
    -- stands.
    local before = view.showBefore
    if before == nil and view.since ~= nil then before = dayStart(view.since) end
    local count = localClearCount(before)
    local date = before ~= nil and type(UI.ShortDate) == "function" and UI.ShortDate(before)
        or nil
    view.clearScope = { before = before, date = date }
    row._showable = view.showBefore == nil and before ~= nil and count > 0
    if view.clearArmed then return not wasShown end
    showArmed(row, false)
    if count == 0 then
        countedCaption(clearPress, TEXT.clearNoneOlderText)
        call(clearPress, "SetReason", "UI_LEDGER_LOCAL_CLEAR_NONE_WHY", TEXT.clearNoneWhyText())
        return not wasShown
    end
    call(clearPress, "SetReason", nil)
    if before == nil and count == 1 then
        countedCaption(clearPress, TEXT.clearAllOneText)
    elseif before == nil then
        countedCaption(clearPress, function() return TEXT.clearAllText(count) end)
    elseif count == 1 then
        countedCaption(clearPress, function() return TEXT.clearBeforeOneText(date or "?") end)
    else
        countedCaption(clearPress, function() return TEXT.clearBeforeText(count, date or "?") end)
    end
    return not wasShown
end

-- An armed clear left standing would wipe the history on a stray press later.
local function disarmClear()
    if not view.clearArmed then return end
    view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
    paintClear()
end

local layoutSection

local function pressClear()
    local scope = view.clearScope
    if scope == nil or not clearOffered(view.state) then return end
    local now = frameNow()
    local armedAt = view.clearArmed and view.clearArmedAt or nil
    local age = (armedAt and now) and (now - armedAt) or nil
    -- Counted afresh on every press: it clears exactly the rows its caption counted, or nothing.
    local count = localClearCount(scope.before)
    if count == 0 then
        view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
        paintClear()
    elseif view.clearArmed and age ~= nil and age < CLEAR_CONFIRM_MIN_SECONDS then
        return
    elseif view.clearArmed and count == view.clearArmedCount and (age == nil
        or age <= CLEAR_CONFIRM_MAX_SECONDS) then
        view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
        if type(BBB.LedgerLocalClear) == "function" then
            pcall(BBB.LedgerLocalClear, BBB, scope.before)
        end
        -- The clear renumbers the rows, so the highlight, which is a row position, could mark
        -- another item's row. The drill-down is dropped with it.
        if view.provider ~= nil then view.provider:SetItem(nil) end
        BBB:RefreshLedgerView()
    else
        -- The first press, one long after the arming, or a changed count: arm again with the new
        -- count.
        view.clearArmed, view.clearArmedAt, view.clearArmedCount = true, now, count
        UI.ExpireConfirmation(view, CLEAR_CONFIRM_MAX_SECONDS, function()
            if not view.clearArmed then return end
            disarmClear()
            -- "Show them" is back beside the press, which the arming laid out alone.
            layoutSection()
        end)
        local row = view.clearRow
        local date = scope.before ~= nil and (scope.date or "?") or nil
        countedCaption(row.confirm, function() return TEXT.clearAgainText(count, date) end)
        showArmed(row, true)
        if layoutSection ~= nil then layoutSection() end
    end
end

-- Shown while a full local store refuses rows, or once it is nearly full.
local function paintBanner()
    local banner = view.banner
    if banner == nil then return false end
    local state = view.state
    local refused = type(state) == "table" and state.localOnly
        and (tonumber(state.localRefused) or 0) or 0
    local capacity = type(state) == "table" and tonumber(state.localCapacity) or 0
    if refused > 0 then
        put(banner.text, "SetUntrusted", TEXT.localFullText(refused))
        call(banner, "Show")
    elseif type(state) == "table" and state.localNearFull == true and capacity > 0 then
        local rows = tonumber(state.localRows) or 0
        put(banner.text, "SetUntrusted", TEXT.nearlyFullText(
            math.floor(100 * rows / capacity), rows, capacity, tonumber(state.retainDays) or 0))
        call(banner, "Show")
    else
        clear(banner.text)
        call(banner, "Hide")
    end
    return true
end

-- `%d` casts to 32 bits, and what NaN, a negative or a larger number becomes depends on the
-- processor, so those count as 0.
local function counted(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n >= 2 ^ 31 then return 0 end
    return math.floor(n)
end

-- `footer`: the Bought view's own, else the section's.
local function paintFooter(footer)
    footer = footer or view.footer
    if footer == nil then return false end
    local state = view.state
    if state == nil then
        put(footer.retention, "SetResolver", TEXT.storeUnreadableText)
        clear(footer.overflow)
        put(footer.consent, "SetResolver", TEXT.consentOffText)
        clear(footer.faults)
        return true
    end
    local stored = counted(state.rows)

    if state.localOnly then
        local history = counted(state.priorRows)
        if stored > 0 or history > 0 then
            local retention = stored > 0 and TEXT.localKeptText(stored,
                counted(tonumber(state.localCapacity) or state.capacity),
                counted(state.retainDays)) or nil
            if history > 0 then
                local named = TEXT.appHistoryText(history)
                retention = retention and (retention .. " " .. named) or named
            end
            put(footer.retention, "SetUntrusted", retention)
        else
            clear(footer.retention)
        end
        -- The banner says it when a local store is full.
        clear(footer.overflow)
    else
        local history = counted(state.localRows)
        if stored > 0 or history > 0 then
            local retention
            if syncAllowed() == true then
                retention = TEXT.retentionText(counted(state.retainDays), stored,
                    counted(state.capacity))
            else
                retention = TEXT.keptText(stored, counted(state.capacity))
            end
            if history > 0 then retention = retention .. " " .. TEXT.localHistoryText(history) end
            put(footer.retention, "SetUntrusted", retention)
        else
            clear(footer.retention)
        end
        local dropped = counted(counted(state.overflowSent) + counted(state.overflowLost))
        if dropped > 0 then
            put(footer.overflow, "SetUntrusted", TEXT.droppedText(dropped))
        else
            clear(footer.overflow)
        end
    end

    if not ledgerEnabled() then
        put(footer.consent, "SetResolver", TEXT.laneOffText)
    elseif state.standalone then
        put(footer.consent, "SetResolver", TEXT.standaloneText)
    elseif state.localOnly then
        -- The line above already says the rows stay on this computer.
        clear(footer.consent)
    elseif syncAllowed() == true then
        clear(footer.consent)
    else
        put(footer.consent, "SetResolver", TEXT.consentOffText)
    end

    local lines = nil
    for i = 1, #FAULT_ORDER do
        local word = FAULT_ORDER[i]
        local count = counted(faultCount(word, state))
        if count > 0 then
            lines = lines or {}
            lines[#lines + 1] = FAULT_TEXT[word](count)
        end
    end
    if lines == nil then
        clear(footer.faults)
    else
        put(footer.faults, "SetUntrusted", table.concat(lines, " "))
    end
    return true
end

-- The chips: the view on screen, and the range where that view reads one.
local function paintChips()
    if view.chips == nil then return false end
    call(view.chips, "Select", not view.holdShown and view.range or nil, true)
    call(view.viewChips, "Select", view.current(), true)
    return true
end

-- Cleaned, because it is composed into a caption.
local function drilledName()
    local itemKey = drilledItem()
    if itemKey == nil then return nil end
    local id = type(itemKey) == "string" and tonumber(itemKey:match("^i:(%d+)$")) or nil
    local name = id and itemText(id, nil) or itemKey
    if type(BBB.SafeEcho) ~= "function" then return nil end
    local ok, safe = pcall(BBB.SafeEcho, name, NAME_BYTES)
    if not ok or type(safe) ~= "string" then return nil end
    return safe
end

-- The Holdings total contains inline coins. The header normally measures words alone.
function view.fitHoldingsSum()
    local header = view.header
    if view.holdShown ~= "holdings" or not BBB.Warband or not header or not header.meta then return end
    local ok, width = call(header, "GetWidth")
    if not ok or type(width) ~= "number" or width <= 0 then return end
    local room = width - (UI.SECTION_TITLE_MIN or 120) - themeSpace("md", 8)
    local extra = math.ceil(3 * UI.CoinSize() * ((UI.LIST_FIGURES_COIN_ROOM or 1.35) - 1))
    local need = math.ceil(textWidth(header.meta))
    if need > 0 and need + extra <= room then call(header.meta, "SetWidth", need + extra + 2) end
end

local function paintMeta()
    local header = view.header
    if header == nil then return false end
    if view.profitShown or view.holdShown then
        local ok, said = call(view.profitShown and view.profitPane or view.holdPanes[view.holdShown],
            "MetaText")
        said = ok and type(said) == "string" and said or nil
        header:SetMeta(said and function() return said end or nil)
        view.fitHoldingsSum()
        return true
    end
    local range = RANGE_BY_ID[view.range] or RANGE_BY_ID[DEFAULT_RANGE]
    local ok, rangeLabel = pcall(range.text)
    if not ok or type(rangeLabel) ~= "string" then
        header:SetMeta(nil)
        return false
    end
    local total = view.rangeRows and #view.rangeRows or 0
    local name = drilledName()
    local shown = view.provider and view.provider:count() or 0
    local filter = view.provider and view.provider.filter or nil
    if name ~= nil then
        header:SetMeta(function() return TEXT.metaDrilledText(name, shown, total) end)
    elseif type(filter) == "string" and filter ~= "" then
        header:SetMeta(function() return TEXT.metaDrilledText(rangeLabel, shown, total) end)
    else
        header:SetMeta(function() return TEXT.metaText(rangeLabel, total) end)
    end
    return true
end

local function paintFilter()
    local header, chip = view.header, view.filterChip
    if header == nil or chip == nil then return false end
    local name = drilledName()
    view.filterName, view.filterShown = name, name
    if name == nil then
        call(chip, "Hide")
        call(header, "Mount", "actions", nil)
        return true
    end
    call(chip, "SetWords", function() return TEXT.filterChipText(view.filterShown) end)
    call(chip, "Show")
    return true
end

-- ── The layout ───────────────────────────────────────────────────────────────
--
-- One pass after every paint and size change: set the widths, measure, then let the stack place the
-- bands. It builds no table in a loop.

-- Below this content width the search box shrinks and the breakdown's two panels stack.
local COMPACT_BELOW = 600
local SEARCH_WIDTH, SEARCH_WIDTH_COMPACT = 160, 120
local CHARACTER_PANEL_MIN = 220
-- The narrowest the filter chip is drawn before it gives way: a few letters of the name and
-- the close mark.
local FILTER_CHIP_MIN = 72
-- The content width until the client has laid the section out: the default window's, less the
-- scrollbar.
local FALLBACK_WIDTH = 676
-- The list's floor: its head and five rows, or fewer when the range holds fewer, since empty rows
-- would push the footer out of a short window. With no row on screen it leaves room for the empty
-- view's title, text and press.
local LIST_FLOOR_ROWS = 5
local LIST_FLOOR_BODY = 96

local function listFloor()
    local rowH = themeRow(nil, 20)
    local held = view.rangeRows ~= nil and #view.rangeRows or 0
    local shown = view.provider ~= nil and view.provider:count() or 0
    local rows
    if shown > 0 and held < LIST_FLOOR_ROWS then
        rows = rowH * held
    else
        rows = rowH * LIST_FLOOR_ROWS
        if rows < LIST_FLOOR_BODY then rows = LIST_FLOOR_BODY end
    end
    return themeRow("header", 22) + rows
end

-- A compact section cuts Type to its widest first word before it drops Gross. Returns true when the
-- floor moved: the caller must then hand the list its provider again.
local function fitKindColumn(width)
    local column = view.kindColumn
    if column == nil then return false end
    local floor = nil
    if width ~= nil and width < COMPACT_BELOW then floor = view.kindFloor end
    if column.minWidth == floor then return false end
    column.minWidth = floor
    return true
end

-- Attached once the first provider has built the heads; the list reuses the same buttons
-- afterwards.
local function attachHeadTips(list)
    if view.headTips or type(list.HeaderAt) ~= "function"
        or type(UI.AttachTooltip) ~= "function" then
        return
    end
    local gross, net = list:HeaderAt("gross"), list:HeaderAt("net")
    if gross == nil or net == nil then return end
    view.headTips = true
    pcall(UI.AttachTooltip, gross, { captionFn = TEXT.colGrossText, bodyFn = TEXT.grossTipText })
    pcall(UI.AttachTooltip, net, { captionFn = TEXT.colNetText, reasonOnly = true,
        reasonFn = function()
            local ok, shown = call(list, "ColumnShown", "gross")
            if ok and shown == false then return TEXT.grossHiddenText() end
            return nil
        end })
end

-- Hands the list its provider again after a width moved. The list then applies its search again, so
-- `view.refreshing` keeps the search hook quiet.
local function handProvider()
    if view.list == nil or view.provider == nil then return true, nil end
    local was = view.refreshing
    view.refreshing = true
    local ok, err = pcall(view.list.SetProvider, view.list, view.provider)
    view.refreshing = was
    if ok then attachHeadTips(view.list) end
    return ok, err
end

local function scrollbarWidth()
    return tonumber(UI.SCROLLBAR_WIDTH) or 12
end

-- The room the stack holds for its scrollbar now: none while the section fits.
local function bandInHand()
    local stack = view.stack
    if stack ~= nil and type(stack.ScrollBand) == "function" then
        local ok, band = pcall(stack.ScrollBand, stack)
        if ok and type(band) == "number" then return band end
    end
    return scrollbarWidth()
end

-- Nil where the client has not laid the section out yet.
local function contentWidth()
    local stack = view.stack
    if stack == nil or type(stack.Width) ~= "function" then return nil end
    local ok, width = pcall(stack.Width, stack)
    width = ok and measured(width) or nil
    if width == nil then return nil end
    return width - bandInHand()
end

-- The header stands outside the scroll, so its right edge must follow the scrollbar's band to stay
-- in line with the content.
local function placeHeaderEdge(band)
    local header, container = view.header, view.container
    if header == nil or container == nil or header._ledgerBand == band then return end
    header._ledgerBand = band
    call(header, "ClearAllPoints")
    call(header, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
    call(header, "SetPoint", "TOPRIGHT", container, "TOPRIGHT", -band, 0)
end

-- The header's second row as the chips take it: the ranges, and the views' chips beside them where
-- another view is offered.
function view.tabsWidth()
    local width = view.chips and view.chips:Width() or 0
    if view.tabsAlone or view.viewChips == nil then return width end
    return width + view.tabsGap + view.viewChips:Width()
end

-- The views' chips `gap` right of the ranges.
function view.seatViews(gap)
    if view.tabsGap == gap then return end
    view.tabsGap = gap
    call(view.viewChips, "ClearAllPoints")
    call(view.viewChips, "SetPoint", "LEFT", view.chips, "RIGHT", gap, 0)
end

-- What the filter chip asks for in the words it has now, and the least that holds them whole: its sides
-- close to the caption's own insets before a letter goes.
function view.filterNeed()
    local ok, fit = call(view.filterChip, "FitWidth")
    fit = ok and tonumber(fit) or 120
    return fit, math.max(FILTER_CHIP_MIN, fit - 2 * (themeSpace("lg", 12) - themeSpace("md", 8)))
end

-- The same with the drilled name whole; 0 with nothing drilled.
function view.wholeFilter()
    local chip = view.filterChip
    if chip == nil or view.filterName == nil then return 0, 0 end
    view.filterShown, chip._wholeWords = view.filterName, nil
    call(chip, "Refresh")
    return view.filterNeed()
end

-- The chip in `room`: the name gives up its end, never the close mark after it, and the hover has it whole.
function view.cutFilter(room)
    local chip, name = view.filterChip, view.filterName
    local at, _, least = #name
    chip._wholeWords = TEXT.filterChipText(name)
    repeat
        at = at - 1
        -- Never inside a character of several bytes.
        while at > 0 and name:byte(at + 1) >= 0x80 and name:byte(at + 1) <= 0xBF do at = at - 1 end
        view.filterShown = name:sub(1, at):gsub("%s+$", "") .. "…"
        call(chip, "Refresh")
        _, least = view.filterNeed()
    until least <= room or at <= 1
end

-- On a row that would not hold them the chips stand closer, then the ranges shorten to their days'
-- letter: as far as a drilled item's filter chip needs beside them for its whole name (`filter`), else as
-- far as it must have to be drawn. Where even the last leaves it no room, the ranges stand alone until
-- the drill ends, since it is the way out.
function view.fitTabs(width, filter)
    if view.tabsFitted == width and view.tabsFilter == filter then return end
    view.tabsFitted, view.tabsFilter = width, filter
    local beside = filter > 0 and themeSpace("md", 8) or 0
    local function stand(tight, short, alone, least)
        view.tabsAlone = alone
        if view.shortRanges ~= short then
            view.shortRanges = short
            call(view.chips, "Refresh")
        end
        call(view.chips, "SetTight", tight)
        call(view.viewChips, "SetTight", tight)
        view.seatViews(tight and themeSpace("sm", 4) or themeSpace("md", 8))
        call(view.viewChips, alone and "Hide" or "Show")
        return width == nil or view.tabsWidth() + beside + least <= width
    end
    local function fits(least)
        return stand(false, false, false, least) or stand(true, false, false, least)
            or stand(true, true, false, least)
    end
    if not fits(filter) and filter > 0 and not fits(FILTER_CHIP_MIN) then
        stand(false, false, true, 0)
    end
end

local function layoutHeader(width)
    local header = view.header
    if header == nil then return end
    local search = view.list and view.list.search or nil
    if search ~= nil then
        local wanted = (width ~= nil and width < COMPACT_BELOW) and SEARCH_WIDTH_COMPACT
            or SEARCH_WIDTH
        -- The box is the trade list's: Holdings and Bought leave its room to the meta, and Profit's
        -- Share stands there.
        local widget = search
        if view.holdShown then
            wanted = nil
        elseif view.profitShown and view.profitPane ~= nil then
            widget = view.profitPane.share
            local ok, fit = call(widget, "FitWidth")
            wanted = ok and tonumber(fit) or 60
        end
        if header._ledgerSearchWidth ~= wanted or header._ledgerSearch ~= widget then
            header._ledgerSearchWidth, header._ledgerSearch = wanted, widget
            call(header, "Mount", "search", wanted and widget or nil, wanted)
        end
    end
    if width ~= nil then call(header, "SetTextWidth", width) end
    local filter, least = view.wholeFilter()
    view.fitTabs(width, least)
    local tabs = view.tabsWidth()
    if view.viewChips ~= nil and header._ledgerTabsWidth ~= tabs then
        header._ledgerTabsWidth = tabs
        call(header, "Mount", "tabs", view.chips, tabs)
    end
    if filter > 0 then
        local chip = view.filterChip
        local room = math.floor((width or FALLBACK_WIDTH) - tabs - themeSpace("md", 8))
        if room < FILTER_CHIP_MIN then
            call(chip, "Hide")
            call(header, "Mount", "actions", nil)
        else
            if least > room then view.cutFilter(room) end
            filter = math.min(filter, room)
            call(chip, "SetWidth", filter)
            call(header, "Mount", "actions", chip, filter)
        end
    end
    call(header, "Layout")
    view.fitHoldingsSum()
end

-- Tiles stand in one row where every figure fits, else two by two. A figure is never shortened.
local TILE_PAD = 8

-- Folded before the amount where one line is too narrow; a fold the client chose could fall between
-- the coins.
local function fitFeesBack(cell, inner)
    if cell.backMoney == nil then return end
    writeText(cell.sub, TEXT.feesBackText(cell.backCount, cell.backMoney))
    if textWidth(cell.sub) > inner then
        writeText(cell.sub, TEXT.feesBackText(cell.backCount, "\n" .. cell.backMoney))
    end
end

-- `captionH` is the tallest caption in the row, so the figures line up even where a translation
-- folds one caption.
local function layoutTile(cell, x, y, w, captionH)
    local tile = cell.tile
    local pad = TILE_PAD
    local inner = w - 2 * pad
    setWidth(tile, w)
    place(tile, "TOPLEFT", view.summary, x, y)
    setWidth(cell.name, inner)
    place(cell.name, "TOPLEFT", tile, pad, pad)
    local yy = pad + captionH + themeSpace("xs", 2)
    -- May use half the right padding: `layoutSummary` fits the figure without the scrollbar, which
    -- then narrows the tile.
    setWidth(cell.value, inner + math.floor(pad / 2))
    place(cell.value, "TOPLEFT", tile, pad, yy)
    local figureH = (faceSize(view.tileFace or "numLarge") or 18) + 2
    yy = yy + textHeight(cell.value, figureH) + themeSpace("xs", 2)
    setWidth(cell.sub, inner)
    fitFeesBack(cell, inner)
    place(cell.sub, "TOPLEFT", tile, pad, yy)
    return yy, inner
end

-- The coins are one size in both faces, so a switch changes the font and rewrites nothing.
local function setTileFace(face)
    if view.tileFace == face then return false end
    view.tileFace = face
    local band = view.summary
    local t = UI.Theme
    if band ~= nil and type(t) == "table" and type(t.applyFont) == "function" then
        for _, cell in pairs(band.cells) do pcall(t.applyFont, cell.value, face) end
    end
    return true
end

local function widestFigure(band)
    local need = 0
    for i = 1, #SUMMARY_ORDER do
        local cell = band.cells[SUMMARY_ORDER[i]]
        if cell ~= nil then
            local v = math.ceil(textWidth(cell.value))
            if v > need then need = v end
        end
    end
    return need
end

-- Measured in each face and kept until a figure or a face's size changes. Coins do not shrink with
-- the digits, so one face's width cannot be scaled to the other's.
local function figureNeed(band, face)
    local needs = view.tileNeeds
    if needs == nil then
        needs = { texts = {} }
        view.tileNeeds = needs
    end
    local large, small = faceSize("numLarge") or 18, faceSize("num") or 12
    local same = needs.large == large and needs.small == small
    for i = 1, #SUMMARY_ORDER do
        local cell = band.cells[SUMMARY_ORDER[i]]
        local ok, text = false, nil
        if cell ~= nil then ok, text = call(cell.value, "GetText") end
        text = ok and text or false
        if needs.texts[i] ~= text then
            needs.texts[i] = text
            same = false
        end
    end
    if not same then
        needs.large, needs.small = large, small
        needs.numLarge, needs.num = nil, nil
    end
    if needs[face] == nil then
        setTileFace(face)
        needs[face] = widestFigure(band)
    end
    return needs[face]
end

local function layoutSummary(width)
    local band = view.summary
    if band == nil then return end
    local gap = themeSpace("md", 8)
    local w = width or FALLBACK_WIDTH
    local keys = SUMMARY_ORDER
    -- One row in the large face, else one row in the table face, else two by two in the large face.
    -- Fitted without the scrollbar's band: if the band could re-flow the tiles, two rows of them
    -- would keep a page scrolling that one row lets fit.
    local full = width ~= nil and (width + bandInHand()) or w
    local quarterInner = math.floor((full - (#keys - 1) * gap) / #keys) - 2 * TILE_PAD
    local across = #keys
    if figureNeed(band, "numLarge") <= quarterInner then
        setTileFace("numLarge")
    elseif figureNeed(band, "num") <= quarterInner then
        setTileFace("num")
    else
        setTileFace("numLarge")
        across = 2
    end
    local cellW = math.floor((w - (across - 1) * gap) / across)
    -- The last column takes the remainder, so the band reaches the edge.
    local lastW = w - (across - 1) * (cellW + gap)
    local function widthAt(i) return ((i - 1) % across == across - 1) and lastW or cellW end
    -- Captions fold at the tile's width, so the width is set before they are measured.
    local captionH = 14
    for i = 1, #keys do
        local cell = band.cells[keys[i]]
        if cell ~= nil then
            setWidth(cell.name, widthAt(i) - 2 * TILE_PAD)
            local h = textHeight(cell.name, 14)
            if h > captionH then captionH = h end
        end
    end
    local subRoom, placed = 0, 0
    for i = 1, #keys do
        local cell = band.cells[keys[i]]
        if cell ~= nil then
            local subTop = layoutTile(cell, ((i - 1) % across) * (cellW + gap), 0, widthAt(i),
                captionH)
            local h = textHeight(cell.sub, 0)
            if subTop + h > subRoom then subRoom = subTop + h end
            placed = placed + 1
        end
    end
    local tileH = math.max(subRoom, 0) + TILE_PAD
    for i = 1, #keys do
        local cell = band.cells[keys[i]]
        if cell ~= nil then
            place(cell.tile, "TOPLEFT", band, ((i - 1) % across) * (cellW + gap),
                math.floor((i - 1) / across) * (tileH + gap))
            setHeight(cell.tile, tileH)
        end
    end
    local rows = math.ceil(placed / across)
    band._height = rows * tileH + (rows - 1) * gap
end

local function layoutBanner(width)
    local banner = view.banner
    if banner == nil then return end
    local ok, isShown = call(banner, "IsShown")
    if not ok or not isShown then
        banner._height = 0
        return
    end
    local pad = themeSpace("md", 8)
    local gap = themeSpace("md", 8)
    local w = width or FALLBACK_WIDTH
    local glyphW = (tonumber(UI.BADGE_GLYPH_SLOT) or 12) + themeSpace("sm", 4)
    local row = view.clearRow
    local okRow, rowShown = call(row, "IsShown")
    local rowH = themeRow("header", 22)
    local textLeft = pad + 4 + glyphW
    local pressW, clearW, showW = 0, 0, nil
    if okRow and rowShown then
        local press = view.clearArmed and row.confirm or row.clear
        local okW, pw = call(press, "GetWidth")
        clearW = okW and tonumber(pw) or CLEAR_MIN_WIDTH
        pressW = clearW
        local okS, showShown = call(row.show, "IsShown")
        if okS and showShown then
            local okSW, sw = call(row.show, "GetWidth")
            showW = okSW and tonumber(sw) or 80
            pressW = clearW + gap + showW
        end
    end
    -- The sentence's height, and whether it is cut, with `right` units of the banner beside it. The
    -- block is anchored first, because it folds at its anchored width.
    local function textHeightAt(right)
        placeSpan(banner.text, banner, banner.text._ledgerY or pad, textLeft, right)
        put(banner.text, "SetTextWidth", w - textLeft - right)
        local okH, contentH = call(banner.text, "ContentHeight")
        local okT, cut = call(banner.text, "IsTruncated")
        return (okH and tonumber(contentH)) or textHeight(banner.text, 16), okT and cut == true
    end
    -- The presses go beside the sentence on one line, stacked beside it, or under it: the lowest
    -- banner that shows the whole sentence, the first of equals. "Show them" comes first and the
    -- clear press, which deletes, last.
    local side, stacked = false, false
    if pressW > 0 then
        local colW = math.max(clearW, showW or 0)
        local stackH = 2 * rowH + themeSpace("sm", 4)
        local best, bestH = nil, nil
        for _, plan in ipairs({
            { side = true, width = pressW, height = rowH },
            { side = true, stacked = true, width = colW, height = stackH, show = true },
            { side = false, width = pressW, height = rowH },
        }) do
            local right = pad + (plan.side and (plan.width + gap) or 0)
            local room = w - textLeft - right
            if (not plan.show or showW ~= nil) and (not plan.side or room >= 220) then
                local textH, cut = textHeightAt(right)
                local h = plan.side and math.max(textH, plan.height)
                    or (textH + themeSpace("sm", 4) + plan.height)
                if not cut and (bestH == nil or h < bestH) then best, bestH = plan, h end
            end
        end
        best = best or { side = false, width = pressW }
        side, stacked, pressW = best.side, best.stacked == true, best.width
    end
    if pressW > 0 then
        setWidth(row, pressW)
        setHeight(row, stacked and (2 * rowH + themeSpace("sm", 4)) or rowH)
        local clearTop = stacked and -(rowH + themeSpace("sm", 4)) or 0
        call(row.clear, "ClearAllPoints")
        call(row.clear, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, clearTop)
        if showW ~= nil then
            call(row.show, "ClearAllPoints")
            if stacked then
                call(row.show, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, 0)
            else
                call(row.show, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", -(clearW + gap), 0)
            end
        end
    end
    local textRight = pad + (side and (pressW + gap) or 0)
    local textH = textHeightAt(textRight)
    if stacked then rowH = 2 * rowH + themeSpace("sm", 4) end
    local textTop, rowTop = pad, pad
    if pressW > 0 and side then
        if textH < rowH then
            textTop = pad + math.floor((rowH - textH) / 2)
        else
            rowTop = pad + math.floor((textH - rowH) / 2)
        end
    end
    -- Centred on the sentence's first line.
    local lineH = math.min(textH, faceSize("body") or 12)
    local okG, glyphH = call(banner.glyph, "GetHeight")
    glyphH = (okG and tonumber(glyphH)) or lineH
    place(banner.glyph, "TOPLEFT", banner, pad + 4,
        textTop + math.floor((lineH - glyphH) / 2 + 0.5))
    placeSpan(banner.text, banner, textTop, textLeft, textRight)
    setHeight(banner.text, textH)
    local h
    if pressW > 0 and side then
        place(row, "TOPRIGHT", banner, -pad, rowTop)
        h = math.max(textH, rowH) + 2 * pad
    elseif pressW > 0 then
        place(row, "TOPLEFT", banner, textLeft, pad + textH + themeSpace("sm", 4))
        h = pad + textH + themeSpace("sm", 4) + rowH + pad
    else
        h = textH + 2 * pad
    end
    banner._height = h
end

-- Never more than half the panel, so the field names keep the other half.
local function valueColumn(inner)
    local width = UI.MONEY_COLUMN_FLOOR or 96
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, value = pcall(UI.MoneyColumnWidth)
        if ok and type(value) == "number" and value > 0 then width = value end
    end
    -- Room for the sign, which the column's worst case does not count.
    width = width + 8
    local half = math.floor(inner / 2)
    if width > half then width = half end
    return width
end

-- Returns the panel's height.
local ITEM_ICON = tonumber(UI.ITEM_CELL_LARGE) or 32

local function layoutItemPanel(panel, width)
    local pad, sm = themeSpace("md", 8), themeSpace("sm", 4)
    local inner = width - 2 * pad
    local okIcon, iconVisible = call(panel.icon, "IsShown")
    local iconShown = okIcon and iconVisible == true
    local headX = pad + (iconShown and (ITEM_ICON + sm) or 0)
    local room = inner - (headX - pad)
    -- The name's box is no wider than its words, so its hover does not answer over the blank beside
    -- them. A client without `GetUnboundedStringWidth` cuts a measured width to the box, so the box
    -- is opened first.
    if type(panel.name) == "table" and type(panel.name.GetUnboundedStringWidth) ~= "function" then
        setWidth(panel.name, room)
    end
    local nameW = math.max(1, math.min(math.ceil(textWidth(panel.name)) + 2, room))
    setWidth(panel.name, nameW)
    setWidth(panel.title, room)
    -- A gap, so the two lines' letters never touch.
    local nameH = textHeight(panel.name, 0) + themeSpace("xs", 2)
    local headH = nameH + textHeight(panel.title, 14)
    -- Centred on the icon.
    local top = pad
    if iconShown and headH < ITEM_ICON then
        top = pad + math.floor((ITEM_ICON - headH) / 2)
        headH = ITEM_ICON
    end
    place(panel.icon, "TOPLEFT", panel, pad, pad)
    place(panel.name, "TOPLEFT", panel, headX, top)
    place(panel.title, "TOPLEFT", panel, headX, top + nameH)
    place(panel.itemHover, "TOPLEFT", panel, pad, pad)
    place(panel.nameHover, "TOPLEFT", panel, headX, top)
    setWidth(panel.nameHover, nameW)
    setHeight(panel.nameHover, math.max(1, textHeight(panel.name, 0)))
    return view.layItemGrids(panel, width, pad + headH + themeSpace("xs", 2),
        valueColumn(inner)) + pad
end

-- Two grids: the money the item moved, and its counts beside it, or above it where the two do not
-- fit across. Returns the foot of the lower grid.
function view.layItemGrids(panel, width, top, valueW)
    local pad, gap, xs = themeSpace("md", 8), themeSpace("md", 8), 0
    local pitch = themeRow("regular", 20)
    local inner = width - 2 * pad
    local note = panel.noSales
    local noteW = math.ceil(textWidth(note))
    if noteW > 0 then
        noteW = noteW + 2
        local half = math.floor(inner / 2)
        if noteW > half then noteW = half end
        if noteW < valueW then noteW = valueW end
    end
    local figureW = noteW > valueW and noteW or valueW
    local moneyLabel, countLabel, countW = 0, 0, 0
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        local w = math.ceil(textWidth(row.name))
        if ITEM_FIELD_ORDER[i] == "moved" then
            countLabel = math.max(countLabel, w)
            countW = math.max(countW, math.ceil(textWidth(row.value)) + 2)
        else
            moneyLabel = math.max(moneyLabel, w)
        end
    end
    if moneyLabel > inner - figureW - gap then moneyLabel = inner - figureW - gap end
    local moneyW = moneyLabel + gap + figureW
    local countsW = countLabel + gap + countW
    -- The counts start at the panel's middle where both halves fit, else right after the money.
    local split = 2 * gap
    local half = math.floor((inner - split) / 2)
    local countX, countY = nil, top
    if moneyW <= half and countsW <= inner - half - split then
        countX = pad + half + split
    elseif moneyW + split + countsW <= inner then
        countX = pad + moneyW + split
    end
    if countX == nil and countLabel > inner - countW - gap then
        countLabel = math.max(0, inner - countW - gap)
    end
    local moneyY = top
    -- When stacked, the counts are placed first and the money under them.
    local stacked = countX == nil
    for pass = 1, 2 do
        local counts = (pass == 2) ~= stacked
        if stacked and not counts then moneyY = countY end
        for i = 1, #panel.rows do
            if (ITEM_FIELD_ORDER[i] == "moved") == counts then
                local row = panel.rows[i]
                local noted = noteW > 0 and ITEM_FIELD_ORDER[i] == "average"
                setWidth(row.name, counts and countLabel or moneyLabel)
                setWidth(row.value, counts and countW or valueW)
                local h = math.max(textHeight(row.name, 0), textHeight(row.value, 0))
                if noted then
                    setWidth(note, noteW)
                    h = math.max(h, textHeight(note, 0))
                end
                if h > 0 then
                    local rowH = math.max(h, pitch)
                    local y = counts and countY or moneyY
                    local textTop = y + math.floor((rowH - h) / 2)
                    if counts then
                        local x = countX or pad
                        place(row.name, "TOPLEFT", panel, x, textTop)
                        place(row.value, "TOPLEFT", panel, x + countLabel + gap, textTop)
                        countY = y + rowH + xs
                    else
                        local right = width - (pad + moneyLabel + gap + figureW)
                        place(row.name, "TOPLEFT", panel, pad, textTop)
                        place(row.value, "TOPRIGHT", panel, -right, textTop)
                        if noted then place(note, "TOPRIGHT", panel, -right, textTop) end
                        moneyY = y + rowH + xs
                    end
                end
            end
        end
    end
    return math.max(moneyY, countY) - xs
end

-- Returns the panel's height.
local function layoutCharacterPanel(panel, width)
    local pad = themeSpace("md", 8)
    local gap = themeSpace("sm", 4)
    local rowH = themeRow("compact", 16)
    local inner = width - 2 * pad
    local valueW = valueColumn(inner)
    local y = pad
    setWidth(panel.title, inner)
    place(panel.title, "TOPLEFT", panel, pad, y)
    y = y + textHeight(panel.title, rowH) + themeSpace("sm", 4)
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        setWidth(row.name, inner - valueW - gap)
        setWidth(row.value, valueW)
        local h = textHeight(row.name, 0)
        local valueH = textHeight(row.value, 0)
        if valueH > h then h = valueH end
        if h > 0 then
            if h < rowH then h = rowH end
            place(row.name, "TOPLEFT", panel, pad, y)
            place(row.value, "TOPRIGHT", panel, -pad, y)
            y = y + h
        end
    end
    setWidth(panel.more, inner)
    local moreH = textHeight(panel.more, 0)
    if moreH > 0 then
        place(panel.more, "TOPLEFT", panel, pad, y)
        y = y + moreH
    end
    return y + pad
end

-- Hidden unless an item is drilled.
local function layoutBreakdown(width)
    local frame = view.breakdown
    if frame == nil then return "hidden" end
    if drilledItem() == nil then
        call(frame, "Hide")
        frame._height = 0
        return "hidden"
    end
    call(frame, "Show")
    local w = width or FALLBACK_WIDTH
    local gap = themeSpace("md", 8)
    local item, who = view.itemPanel, view.charPanel
    -- With one character this panel would only repeat the Net tile, so the item's panel takes the
    -- whole width.
    local characters = view.totals and view.totals.characters or nil
    if type(characters) ~= "table" or #characters <= 1 then
        call(who, "Hide")
        setWidth(item, w)
        local itemH = layoutItemPanel(item, w)
        setHeight(item, itemH)
        place(item, "TOPLEFT", frame, 0, 0)
        frame._height = itemH
        return "single"
    end
    call(who, "Show")
    if w >= COMPACT_BELOW then
        local whoW = math.floor((w - gap) * 0.4)
        if whoW < CHARACTER_PANEL_MIN then whoW = CHARACTER_PANEL_MIN end
        local itemW = w - whoW - gap
        setWidth(item, itemW)
        setWidth(who, whoW)
        local itemH = layoutItemPanel(item, itemW)
        local whoH = layoutCharacterPanel(who, whoW)
        local h = itemH > whoH and itemH or whoH
        setHeight(item, h)
        setHeight(who, h)
        place(item, "TOPLEFT", frame, 0, 0)
        place(who, "TOPRIGHT", frame, 0, 0)
        frame._height = h
        return "side"
    end
    setWidth(item, w)
    setWidth(who, w)
    local itemH = layoutItemPanel(item, w)
    local whoH = layoutCharacterPanel(who, w)
    setHeight(item, itemH)
    setHeight(who, whoH)
    place(item, "TOPLEFT", frame, 0, 0)
    place(who, "TOPLEFT", frame, 0, itemH + gap)
    frame._height = itemH + gap + whoH
    return "stacked"
end

-- Each block is exactly as tall as its text, so a small gap keeps two sentences from reading as one
-- paragraph.
local function layoutLines(frame, width)
    if frame == nil then return end
    local gap = themeSpace("xs", 2)
    local y, placed = 0, 0
    for i = 1, #frame.lines do
        local block = frame.lines[i]
        if width ~= nil then put(block, "SetTextWidth", width) end
        local ok, h = call(block, "ContentHeight")
        h = (ok and type(h) == "number") and h or 0
        if h > 0 then
            if placed > 0 then y = y + gap end
            placeSpan(block, frame, y)
            setHeight(block, h)
            y = y + h
            placed = placed + 1
        end
    end
    frame._height = y
end

view.layoutLines = layoutLines

-- One layout per frame, however many size notices arrive.
local layoutPending = false
local function runPendingLayout()
    layoutPending = false
    if layoutSection ~= nil then layoutSection() end
end

local function scheduleLayout()
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        return layoutSection()
    end
    if layoutPending then return true end
    layoutPending = true
    if not pcall(timer.After, 0, runPendingLayout) then
        layoutPending = false
        return layoutSection()
    end
    return true
end

-- A search changes the count in the header and may show or hide the hint. The layout waits a frame,
-- because it resizes the list and this runs inside the list's own filter call.
view.onSearched = function()
    if view.refreshing or view.hint == nil or view.provider == nil then return end
    paintMeta()
    if view.hintRows ~= (view.provider:count() > 0) then paintHint() end
    scheduleLayout()
end

layoutSection = function()
    local stack = view.stack
    if view.container == nil or stack == nil then return false end
    -- Another view lays itself out; the header's edge follows its scrollbar's band, which that
    -- layout may take or give back.
    local pane = view.profitShown and view.profitPane or view.holdPanes[view.holdShown]
    if pane ~= nil then
        for _ = 1, 2 do
            local ok, band = call(pane.stack, "ScrollBand")
            band = ok and tonumber(band) or 0
            placeHeaderEdge(band)
            local okW, width = call(pane, "GetWidth")
            width = okW and measured(width) or nil
            layoutHeader(width and width - band or nil)
            pane:Layout()
            local _, after = call(pane.stack, "ScrollBand")
            if (tonumber(after) or 0) == band then break end
        end
        return true
    end
    local list = view.list
    local held = view.compactWell
    if held then
        local _, full = call(stack, "Width")
        if held.list ~= list or held.width ~= full or held.height ~= measuredHeight(view.container) then
            view.compactWell = nil
            call(held.list, "HoldMoneyTight", false)
        end
    end
    -- Twice at most: a reflow can take or give back the scrollbar's band, and then everything is
    -- laid out again at the new width. `UI.Stack` keeps the second reflow from moving the band
    -- back.
    local width = nil
    view.layingOut = true
    for _ = 1, 2 do
        local band = bandInHand()
        placeHeaderEdge(band)
        width = contentWidth()
        layoutHeader(width)
        if width ~= nil then put(view.hintRow or view.hint, "SetTextWidth", width) end
        layoutBanner(width)
        layoutSummary(width)
        layoutLines(view.footer, width)
        layoutBreakdown(width)
        view.listSpec.min = listFloor()
        view.spaceHint()
        pcall(stack.Reflow, stack)
        if bandInHand() == band then break end
    end
    view.layingOut = nil
    if fitKindColumn(width) then handProvider() end

    -- Sized now, not when its own size script runs, so a caller reading the rows right after this
    -- pass sees them at their final size.
    local slotH = measuredHeight(view.listSlot)
    if view.list ~= nil and slotH ~= nil then
        pcall(view.list.SetListSize, view.list, width, slotH)
    end
    -- A second change of money form means the scrollbar and the tiles' height keep undoing each
    -- other. Hold the pane compact at this size.
    local pass = view.refitting or 0
    if pass == 1 and view.figuresTight ~= nil and view.figuresTight ~= view.listTight() then
        local _, full = call(stack, "Width")
        view.compactWell = { list = list, width = full, height = measuredHeight(view.container) }
        call(list, "HoldMoneyTight", true)
    end
    if view.followNetForm() and pass < 2 then
        view.refitting = pass + 1
        local ok, err = pcall(layoutSection)
        view.refitting = pass > 0 and pass or nil
        if not ok then error(err, 0) end
    end
    return true
end

-- The highlight marks a position, so after a refill it may stand on another item's row. The
-- drill-down is keyed by the item and stays.
local function reconcileSelection()
    local list, provider = view.list, view.provider
    if list == nil or provider == nil then return end
    local ok, ids = pcall(list.Selection, list)
    if not ok or type(ids) ~= "table" or ids[1] == nil then return end
    local row = provider:RowAtOrdinal(ids[1])
    if provider.item ~= nil and row ~= nil and row.itemKey == provider.item then return end
    view.reconciling = true
    pcall(list.SetSelection, list, {})
    view.reconciling = false
end

local function paintDrill()
    paintItemPanel()
    paintHint()
    view.paintScope()
    paintMeta()
    paintFilter()
end

-- The sidebar's mark beside the section's name. Read only while the window shows, because each mark
-- reads the store's state and the window's OnShow reads them all again.
local function refreshNavMark()
    if type(UI.RefreshSectionBadge) ~= "function" or type(UI.WindowFrame) ~= "function" then
        return false
    end
    local ok, shown = call(UI.WindowFrame(), "IsVisible")
    if not ok or shown ~= true then return false end
    return (pcall(UI.RefreshSectionBadge, SECTION_ID))
end

-- Returns the server's now, the range's start, a key that changes with today's date or the clock
-- form, and whether the client can date at all.
function view.clock(rangeId)
    local window = RANGE_BY_ID[rangeId] or RANGE_BY_ID[DEFAULT_RANGE]
    local since, now = nil, nil
    if type(BBB.ServerNow) == "function" then
        local ok, value = pcall(BBB.ServerNow, BBB)
        if ok and type(value) == "number" and value > 0 then now = value end
    end
    if window.seconds ~= nil and now ~= nil then since = now - window.seconds end
    local okDay, today = false, nil
    if now ~= nil then okDay, today = pcall(_G.date, "%Y-%m-%d", now) end
    local dated = okDay and type(today) == "string"
    return now, since, (dated and today or "-") .. "|" .. tostring(clockForm()), dated
end

-- Changes with every change to the store, or nil where it cannot say.
function view.revision()
    if type(BBB.LedgerRevision) ~= "function" then return nil end
    local ok, mark = pcall(BBB.LedgerRevision, BBB)
    if ok and type(mark) == "number" then return mark end
    return nil
end

-- The store keeps arrival order, which is time order except for a row booked late at its own
-- moment. Only then is a sort needed; arrival breaks a tie.
function view.newestFirst(rows)
    local ordered = true
    for i = 2, #rows do
        if (rows[i].at or 0) > (rows[i - 1].at or 0) then
            ordered = false
            break
        end
    end
    if ordered then return end
    local arrival = {}
    for i = 1, #rows do arrival[rows[i]] = i end
    table.sort(rows, function(a, b)
        local x, y = a.at or 0, b.at or 0
        if x ~= y then return x > y end
        return arrival[a] < arrival[b]
    end)
end

--- Repaints the section from one `BBB:LedgerSummary` call. `classes` ignores the range: it says
--- what this client has ever recorded.
function BBB:RefreshLedgerView()
    if view.container == nil then return false end
    view.state = ledgerState()
    if view.profitShown then
        if view.buildProfit() ~= nil then return view.refreshProfit() end
        view.profitShown = false
    end
    view.showProfit(false)
    if view.holdShown then
        if view.buildHold(view.holdShown) ~= nil then return view.refreshHold() end
        view.holdShown = false
    end
    view.showHold(nil)

    view.painted = nil
    local now, since, stampKey, dated = view.clock(view.range)

    view.since = since
    local summary = ledgerSummary({ since = since })
    -- Nil means the record could not be read, which must not look like an empty one.
    view.unreadable = summary == nil
    view.totals = summary
    view.figures = summary
    view.classesSeen = (summary and summary.classes) or {}
    view.storedRows = (summary and summary.storedRows) or 0

    -- Date stamps stay valid while today's date and the clock form do, so a repaint formats only
    -- the ones it has not drawn.
    if view.stampKey ~= stampKey then view.stamps, view.stampKey = {}, stampKey end
    view.fillNow = now

    -- The store returns the oldest first; the list shows the newest first.
    local rows = (summary and summary.rows) or {}
    local ranged = {}
    local oldest = nil
    for i = #rows, 1, -1 do
        ranged[#ranged + 1] = displayRow(rows[i])
        if oldest == nil or rows[i].at < oldest then oldest = rows[i].at end
    end
    view.newestFirst(ranged)
    view.rangeRows = ranged
    local mixed, names = keepWho(ranged)
    view.mixed = mixed
    local namesMoved = not sameKinds(names, view.whoNames)
    view.whoNames = names

    -- Measured again when the kinds, the names or the player's clock setting changed.
    local kinds = kindsOf(ranged)
    local remeasured = false
    if kinds ~= nil and not sameKinds(kinds, view.measuredKinds) then
        remeasured = measureColumns(kinds)
    elseif namesMoved or clockForm() ~= view.measuredClock then
        remeasured = measureColumns(view.measuredKinds)
    end

    if view.provider ~= nil then
        -- The list applies its search again to a provider it is handed, so the search hook stays
        -- quiet until the refresh is done.
        view.refreshing = true
        view.provider:Fill(ranged)
        reconcileSelection()
        fitKindColumn(contentWidth())
        local ok, err = handProvider()
        view.refreshing = nil
        if not ok then error(err, 0) end
    end
    paintChips()
    paintBanner()
    paintSummary()
    paintCharacterPanel()
    paintDrill()
    paintFooter()
    paintClear()
    layoutSection()
    -- What this paint stood on, for `view.fresh` at the next showing.
    local faults = {}
    for i = 1, #FAULT_ORDER do faults[i] = faultCount(FAULT_ORDER[i], view.state) end
    view.painted = { revision = view.revision(), range = view.range,
        showBefore = view.showBefore, item = view.provider and view.provider.item or nil,
        stampKey = stampKey, dated = dated, since = since, oldest = oldest, faults = faults }
    view.dirty = false
    -- A clear that made room, or a row just refused, moves the sidebar's mark now.
    refreshNavMark()
    return remeasured or true
end

-- Whether the last paint still stands. Everything it was drawn from is compared, including rows
-- that have since left the range. A client that cannot date shows ages, so its paint is never
-- reused.
function view.fresh()
    local mark = view.painted
    if mark == nil or view.dirty or not mark.dated then return false end
    if mark.range ~= view.range or mark.showBefore ~= view.showBefore then return false end
    if mark.item ~= (view.provider and view.provider.item or nil) then return false end
    if view.revision() ~= mark.revision then return false end
    local _, since, stampKey, dated = view.clock(view.range)
    if not dated or stampKey ~= mark.stampKey then return false end
    if (since == nil) ~= (mark.since == nil) then return false end
    if since ~= nil and mark.oldest ~= nil and mark.oldest < since then return false end
    local state, held = ledgerState(), view.state
    if type(state) ~= "table" or type(held) ~= "table" then return false end
    for key, value in pairs(state) do
        if held[key] ~= value then return false end
    end
    for key in pairs(held) do
        if state[key] == nil then return false end
    end
    for i = 1, #FAULT_ORDER do
        if faultCount(FAULT_ORDER[i], state) ~= mark.faults[i] then return false end
    end
    return true
end

-- Both go together: a drill-down without its highlight names an item no row is marked for.
local function dropDrill()
    if view.provider ~= nil then view.provider:SetItem(nil) end
    local list = view.list
    if list ~= nil then
        view.reconciling = true
        pcall(list.SetSelection, list, {})
        view.reconciling = false
    end
end

-- ── Which view stands in the section's place ────────────────────────────────

-- The view on screen, by its chip: "trades" (the Ledger's own list), "holdings", "bought" or "profit".
function view.current()
    return view.profitShown and "profit" or view.holdShown or "trades"
end

-- Turn to view `id`, or to the trades where it is not offered.
function view.turnTo(id)
    if id == "profit" then
        if not view.profitOn() then id = "trades" end
    elseif id ~= "trades" and not view.holdOn(id) then
        id = "trades"
    end
    view.profitShown = id == "profit"
    view.holdShown = id ~= "profit" and id ~= "trades" and id or false
end

-- A PLAYER press on a view's chip, or on a card of the Dashboard's that opens one: the Ledger opens on it
-- from then on. It ends a visit to the trades, so the range the player came from stands again.
function view.choose(id)
    if view.visitedFrom ~= nil then view.range, view.showBefore = view.visitedFrom, nil end
    view.playerView, view.visitedFrom = nil, nil
    view.turnTo(id)
    local now = view.current()
    storeChoice("view", now ~= "trades" and now or nil)
end

-- The trades for this visit, as a drill and "Show them" ask for: `entry.deactivate` brings the player's own
-- view back.
function view.visitTrades()
    if view.current() == "trades" then return false end
    view.playerView = view.playerView or view.current()
    view.visitedFrom = view.range
    view.turnTo("trades")
    return true
end

-- The kit's parts of this section that the other views' panes draw with.
function view.paneKit()
    view.kit = view.kit or { paintMeta = paintMeta, faceSize = faceSize, moneyString = moneyString,
        signPrefix = signPrefix, bindItem = view.bindItem, itemQuality = view.itemQuality,
        itemWords = view.holdItemText, paintFooter = paintFooter, layoutLines = view.layoutLines,
        buildFooter = view.buildFooter, buildBanner = view.buildBanner, layoutBanner = layoutBanner,
        shareHost = view.header and view.header.slots and view.header.slots.search or nil,
        openGood = function(key) BBB:DrillLedgerItem(key) end }
    return view.kit
end

-- ── The Holdings and Bought views (Retail and WoW Forever) ──────────────────
--
-- UI/ViewHoldings.lua's two panes, each in the section's place under the header while its chip
-- stands chosen (`view.holdShown`, that chip's id).
view.holdPanes = {}

function view.holdOn(id)
    local held = UI.Holdings
    return type(held) == "table" and type(held.offered) == "function" and held.offered(id) == true
end

function view.buildHold(id)
    local pane = view.holdPanes[id]
    if pane ~= nil then return pane end
    local container = view.container
    if container == nil or not view.holdOn(id) then return nil end
    local ok, built = pcall(UI.Holdings.build[id], container, view.paneKit())
    if not ok or type(built) ~= "table" then return nil end
    local header = view.header
    call(built, "ClearAllPoints")
    call(built, "SetPoint", "TOPLEFT", header or container, header and "BOTTOMLEFT" or "TOPLEFT",
        0, header and -themeSpace("md", 8) or 0)
    call(built, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)
    view.holdPanes[id], container[id .. "Pane"] = built, built
    return built
end

-- An item's words in the Bought list: the client's for its id (its rows may name one version),
-- else the kept words, else "Item <id>".
function view.holdItemText(itemId, stored)
    if type(UI.ItemName) == "function" then
        view.itemArrived = view.itemArrived or function() BBB:NotifyLedgerView() end
        local ok, name = pcall(UI.ItemName, itemId, view.itemArrived)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return itemText(itemId, stored)
end

-- The full store's banner with its presses, which the trade list, Bought and Profit each have: the one
-- on screen is the one painted and pressed. An armed press does not follow from one to the other.
function view.takeBanner(banner)
    if view.banner == banner then return end
    view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
    view.banner, view.clearRow = banner, banner and banner.clearRow or nil
end

-- One of the panes in the section's place, or with nil none. The one put away is CLEARED, not
-- merely hidden: the price fence's frame walk reads a hidden region's text.
function view.showHold(id)
    id = id or nil
    if view.holdVisible == id then return end
    local was = view.holdPanes[view.holdVisible]
    view.holdVisible = id
    if was ~= nil then
        call(was, "Hide")
        pcall(was.Clear, was)
    end
    local search = view.list and view.list.search or nil
    call(view.stack, id and "Hide" or "Show")
    call(search, id and "Hide" or "Show")
    local pane = view.holdPanes[id]
    view.takeBanner(pane == nil and view.container.fullBanner or pane ~= nil and pane.banner or nil)
    call(pane, "Show")
end

-- What a pane's own paint does not reach: the full store's banner with its clear press, which spares the
-- player's range, and the header's lines.
function view.finishPane()
    local _, since = view.clock(view.range)
    view.since = since
    paintBanner()
    paintClear()
    view.paintScope()
    paintMeta()
    paintFilter()
    layoutSection()
    view.dirty = false
    refreshNavMark()
    return true
end

-- Never a paint that stands (`view.fresh`): the bags and the prices move without the store's mark
-- moving.
function view.refreshHold()
    view.painted = nil
    dropDrill()
    view.showHold(view.holdShown)
    local pane = view.holdPanes[view.holdShown]
    paintChips()
    pcall(pane.Refresh, pane)
    return view.finishPane()
end

-- ── The Profit view (Retail and WoW Forever) ────────────────────────────────
--
-- UI/ViewProfit.lua's pane, in the section's place under the header while the Profit chip stands
-- chosen, over the range the player chose.
function view.profitOn()
    return type(BBB.ProfitBuildPane) == "function" and type(UI.Profit) == "table"
        and type(BBB.LedgerProfit) == "function"
end

function view.buildProfit()
    if view.profitPane ~= nil then return view.profitPane end
    local container = view.container
    if container == nil or not view.profitOn() then return nil end
    local ok, pane = pcall(BBB.ProfitBuildPane, container, view.paneKit())
    if not ok or type(pane) ~= "table" then return nil end
    local header = view.header
    call(pane, "ClearAllPoints")
    call(pane, "SetPoint", "TOPLEFT", header or container, header and "BOTTOMLEFT" or "TOPLEFT",
        0, header and -themeSpace("md", 8) or 0)
    call(pane, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)
    view.profitPane, container.profitPane = pane, pane
    return pane
end

-- Put away, the pane is cleared too, not only hidden.
function view.showProfit(on)
    local pane = view.profitPane
    on = on == true
    if pane == nil or view.profitVisible == on then return end
    view.profitVisible = on
    local search = view.list and view.list.search or nil
    view.takeBanner(on and pane.banner or view.container.fullBanner)
    -- Share stands in the header, in the search box's place, so the pane does not take it along.
    call(pane.share, on and "Show" or "Hide")
    if on then
        call(view.stack, "Hide")
        call(search, "Hide")
        call(pane, "Show")
        return
    end
    pcall(pane.Clear, pane)
    call(pane, "Hide")
    call(view.stack, "Show")
    call(search, "Show")
end

function view.refreshProfit()
    view.painted = nil
    dropDrill()
    view.showHold(nil)
    view.showProfit(true)
    pcall(view.profitPane.Refresh, view.profitPane, RANGE_BY_ID[view.range])
    paintChips()
    return view.finishPane()
end

-- The choice on screen: painted now, or as the section next shows.
function view.showChoice()
    if view.shownNow() then BBB:RefreshLedgerView() else view.painted = nil end
    return true
end

--- The Profit view over the shortest range that reaches `span` seconds back (nil: everything kept), for the
--- Dashboard's Net tile: its press is the player's choice of the view, and the range is this visit's. The
--- caller selects the section. Answers whether the view is offered.
function BBB:OpenLedgerProfit(span)
    if not view.profitOn() then return false end
    view.range = view.range or storedRange()
    view.choose("profit")
    view.reach(span, true)
    return view.showChoice()
end

-- Turn the range, for this visit (`entry.deactivate` restores the player's), to the shortest one that reaches
-- `span` seconds back (nil: everything kept); a longer one stands unless `exact`. Answers whether it moved.
function view.reach(span, exact)
    local reach = tonumber(span)
    local current = RANGE_BY_ID[view.range] or RANGE_BY_ID[DEFAULT_RANGE]
    if not exact and (current.seconds == nil or (reach ~= nil and current.seconds >= reach)) then return false end
    for i = 1, #RANGES do
        local seconds = RANGES[i].seconds
        if seconds == nil or (reach ~= nil and seconds >= reach) then
            if RANGES[i].id == view.range then return false end
            view.playerRange = view.playerRange or view.range
            view.range = RANGES[i].id
            return true
        end
    end
    return false
end

--- Switch the range chip. A PLAYER write, which is what makes the stored choice
--- worth keeping: nothing restores a range through here. Holdings and Bought read no range, so
--- from them it turns to the trades.
function BBB:SetLedgerRange(id)
    if RANGE_BY_ID[id] == nil then return false end
    if view.holdShown then view.choose("trades") end
    view.range = id
    view.playerRange, view.visitedFrom = nil, nil
    storeChoice("range", id)
    dropDrill()
    -- An armed clear named the old range's rows.
    view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
    view.showBefore = nil
    self:RefreshLedgerView()
    return true
end

-- Lists every row for this visit only (`entry.deactivate` restores the player's range), and the
-- clear keeps the day it offered.
local function showOlder()
    local scope = view.clearScope
    if scope == nil or scope.before == nil then return end
    view.visitTrades()
    view.playerRange = view.playerRange or view.range
    view.range = ALL_RANGE
    dropDrill()
    view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
    view.showBefore = scope.before
    BBB:RefreshLedgerView()
end

--- Nil leaves the drill-down.
function BBB:SetLedgerItem(itemKey)
    if view.provider == nil or ((view.holdShown or view.profitShown) and itemKey ~= nil) then
        return false
    end
    view.provider:SetItem(itemKey)
    if view.list ~= nil then view.list:Invalidate() end
    paintDrill()
    layoutSection()
    return true
end

--- A drill from a sibling surface (the Dashboard's trade rows, a good in the Profit view): this section on
--- one item, reaching back at least `span` seconds (nil: everything kept). The range widens and the trades
--- show for this visit only (never stored; `entry.deactivate` restores the player's) and the search the
--- drill overrides is cleared.
function BBB:DrillLedgerItem(itemKey, span)
    if view.provider == nil then return false end
    local turned = view.visitTrades()
    if view.reach(span) or turned then self:RefreshLedgerView() end
    call(view.list, "ClearSearch")
    return self:SetLedgerItem(itemKey)
end

--- Show the "holdings" or the "bought" view where it is offered, or with nil the trades. A PLAYER press
--- (its chip's, the Dashboard's Item value), and the view the Ledger opens on from then on.
function BBB:SetLedgerHoldings(id)
    if id ~= nil and not view.holdOn(id) then return false end
    view.choose(id or "trades")
    return view.showChoice()
end

-- Seconds. A mailbox of invoices opened at once is one repaint.
local NOTIFY_DEBOUNCE = 1
local notifyPending = false

local function shownNow()
    local ok, shown = call(view.container, "IsVisible")
    return ok and shown == true
end
view.shownNow = shownNow

--- The bags or the bank moved (LedgerHoldings.lua): a Bought view is drawn again, through the
--- section's own notice.
function BBB:NotifyLedgerHoldings()
    if view.holdShown ~= "bought" then return false end
    return self:NotifyLedgerView()
end

--- Called when a row was added, the player cleared some, or an item's name arrived. A hidden
--- section is only marked, so its next showing reads the store. The sidebar's mark moves either
--- way, because the Dashboard's To do card reads it too.
function BBB:NotifyLedgerView()
    if view.container == nil or not shownNow() then
        view.dirty = true
        refreshNavMark()
        return false
    end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        return self:RefreshLedgerView()
    end
    if notifyPending then return false end
    notifyPending = true
    local ok = pcall(timer.After, NOTIFY_DEBOUNCE, function()
        notifyPending = false
        if view.container == nil or not shownNow() then
            view.dirty = true
            return
        end
        BBB:RefreshLedgerView()
    end)
    if not ok then
        notifyPending = false
        return self:RefreshLedgerView()
    end
    return true
end

-- ── Building the section ────────────────────────────────────────────────────

local function buildChips(header)
    local specs = {}
    for i = 1, #RANGES do
        local range = RANGES[i]
        specs[i] = { id = range.id, text = function()
            if view.shortRanges and range.seconds then return TEXT.rangeShortText(range.seconds / DAY) end
            return range.text()
        end }
    end
    local chips = UI.ChipGroup(header.slots and header.slots.tabs or header, {
        chips = specs, selected = view.range,
        onSelect = function(id) BBB:SetLedgerRange(id) end,
    })
    if chips == nil then return nil end
    -- Handles by range order, which the tests' frame walk uses to reach each chip.
    for i = 1, #RANGES do chips["range" .. i] = chips.buttons[RANGES[i].id] end
    return chips
end

local function buildTile(band, key, index)
    local cell = {}
    cell.tile = UI.Panel(band, { width = 160, height = 64,
        point = { "TOPLEFT", band, "TOPLEFT", 0, 0 } })
    if cell.tile == nil then return nil end
    local tile = cell.tile
    cell.name = UI.Label(tile, {
        font = "small", color = "text.head", wrap = true, maxLines = 2, width = 120,
        point = { "TOPLEFT", tile, "TOPLEFT", TILE_PAD, -TILE_PAD },
    })
    put(cell.name, "SetResolver", SUMMARY_TEXT[key])
    cell.value = UI.MoneyText(tile, {
        mode = "table", font = "numLarge", width = 120, justify = "LEFT",
        point = { "TOPLEFT", tile, "TOPLEFT", TILE_PAD, -TILE_PAD },
    })
    cell.sub = UI.Label(tile, {
        font = "small", color = "text.low", wrap = true, maxLines = 3, width = 120,
        point = { "TOPLEFT", tile, "TOPLEFT", TILE_PAD, -TILE_PAD },
    })
    -- The prose face's figures reach below the line, into the one under them.
    call(cell.sub, "SetSpacing", themeSpace("xs", 2))
    -- Handles for the tests' frame walk, which names a region "tile2.value".
    tile.name, tile.value, tile.sub = cell.name, cell.value, cell.sub
    if type(UI.AttachTooltip) == "function" then
        call(tile, "EnableMouse", true)
        local resolver = key == "net" and CLASS_TEXT.returns or CLASS_TEXT[key]
        pcall(UI.AttachTooltip, tile, {
            captionFn = SUMMARY_TEXT[key],
            bodyFn = function()
                -- Profit counts what came back, where it is offered.
                if key == "net" and view.profitOn() then return nil end
                if key == "net" or cell.unrecorded then return resolver() end
                return nil
            end,
        })
    end
    band["tile" .. index] = tile
    band.cells[key] = cell
    return cell
end

local function buildSummary(host)
    local band = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if band == nil then return nil end
    band.cells = {}
    band._height = 0
    for i = 1, #SUMMARY_ORDER do buildTile(band, SUMMARY_ORDER[i], i) end
    function band:ContentHeight() return self._height or 0 end
    -- The stack also tries the band without the scrollbar. Laying the tiles out at the width it
    -- asks about keeps a sub-line that folds only beside the scrollbar from holding the scrollbar
    -- there.
    function band:SetTextWidth(width) layoutSummary(width) end
    return band
end

local function buildLines(host, names, maxLines, color)
    local frame = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if frame == nil then return nil end
    frame.lines = {}
    frame._height = 0
    for i = 1, #names do
        local block = UI.TextBlock(frame, {
            font = "small", color = color, maxLines = maxLines,
            point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
                { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } },
        })
        frame.lines[i] = block
        frame[names[i]] = block
    end
    function frame:ContentHeight() return self._height or 0 end
    return frame
end

local FOOTER_NAMES = { "retention", "overflow", "consent", "faults" }

function view.buildFooter(host) return buildLines(host, FOOTER_NAMES, 3, "text.low") end

local function buildBanner(host)
    local banner = UI.Panel(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if banner == nil then return nil end
    local edge = type(banner.CreateTexture) == "function"
        and select(2, pcall(banner.CreateTexture, banner, nil, "ARTWORK")) or nil
    if type(edge) == "table" then
        local t = UI.Theme
        local ok, d = false, nil
        if type(t) == "table" and type(t.state) == "function" then ok, d = pcall(t.state, "warn") end
        if ok and type(d) == "table" then
            pcall(edge.SetColorTexture, edge, d.r, d.g, d.b, 1)
        end
        -- Three physical pixels at any scale, as wide as the nav rail's bar.
        if type(t) ~= "table" or type(t.SetPixelSize) ~= "function"
            or not pcall(t.SetPixelSize, edge, 3, "w") then
            pcall(edge.SetWidth, edge, 3)
        end
        -- Stops short of the card's round corners, which a square bar would stick out of.
        local turn = 0
        if banner.surface ~= nil and not banner.surface.flat and type(t) == "table"
            and type(t.material) == "function" then
            local okRecipe, recipe = pcall(t.material, banner._material)
            turn = okRecipe and type(recipe) == "table" and tonumber(recipe.radius) or 0
        end
        pcall(edge.SetPoint, edge, "TOPLEFT", banner, "TOPLEFT", 0, -turn)
        pcall(edge.SetPoint, edge, "BOTTOMLEFT", banner, "BOTTOMLEFT", 0, turn)
        banner._edge = edge
    end
    if type(UI.Badge) == "function" then
        banner.glyph = UI.Badge(banner, { state = "warn", width = 14,
            point = { "TOPLEFT", banner, "TOPLEFT", 8, -8 } })
    end
    banner.text = UI.TextBlock(banner, {
        font = "body", color = "text.hi", maxLines = 4,
        point = { { "TOPLEFT", banner, "TOPLEFT", 28, -8 },
            { "TOPRIGHT", banner, "TOPRIGHT", -8, -8 } },
    })
    local rowHeight = themeRow("header", 22)
    local row = UI.Frame(banner, { height = rowHeight, width = CLEAR_MIN_WIDTH,
        point = { "TOPRIGHT", banner, "TOPRIGHT", -8, -8 } })
    if row ~= nil then
        row.clear = UI.Button(row, {
            kind = "secondary", width = CLEAR_MIN_WIDTH, height = rowHeight,
            point = { "TOPRIGHT", row, "TOPRIGHT", 0, 0 },
            onClick = function() pressClear() end,
        })
        -- In the same place as the offer, and of the danger kind, because the next press deletes
        -- history.
        row.confirm = UI.Button(row, {
            kind = "danger", width = CLEAR_MIN_WIDTH, height = rowHeight,
            point = { "TOPRIGHT", row, "TOPRIGHT", 0, 0 },
            onClick = function() pressClear() end,
        })
        for _, press in pairs({ row.clear, row.confirm }) do press._hintFn = view.clearTip end
        call(row.confirm, "Hide")
        row.show = UI.Button(row, {
            kind = "ghost", width = 80, height = rowHeight, fit = true, minWidth = 60,
            key = "UI_LEDGER_LOCAL_CLEAR_SHOW", fallback = TEXT.showThemText(),
            point = { "TOPRIGHT", row, "TOPRIGHT", 0, 0 },
            onClick = function() showOlder() end,
        })
        call(row.show, "Hide")
        call(row, "Hide")
    end
    banner.clearRow = row
    banner._height = 0
    function banner:ContentHeight() return self._height or 0 end
    call(banner, "Hide")
    return banner
end
view.buildBanner = buildBanner

local function buildItemPanel(parent)
    local panel = UI.Panel(parent, {
        width = FALLBACK_WIDTH, point = { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
    })
    if panel == nil then return nil end
    local pad = themeSpace("md", 8)
    -- The icon is a child of its hover, so no second control stands over the same spot.
    if type(UI.ItemHover) == "function" then
        panel.itemHover = UI.ItemHover(panel, { width = ITEM_ICON, height = ITEM_ICON,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad } })
        -- A second hover for the name alone: one box over both would cover the range line too.
        panel.nameHover = UI.ItemHover(panel, { width = 1, height = 1,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad } })
    end
    if type(UI.ItemCell) == "function" then
        panel.icon = UI.ItemCell(panel.itemHover or panel, { size = ITEM_ICON, showName = false,
            width = ITEM_ICON, height = ITEM_ICON,
            mouse = false, point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad } })
        call(panel.icon, "Hide")
    end
    panel.name = UI.Label(panel, {
        font = "head", color = "text.hi", wrap = true, maxLines = 2, width = 200,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
    panel.title = UI.Label(panel, {
        font = "small", color = "text.mid", wrap = true, maxLines = 2, width = 200,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
    put(panel.title, "SetResolver", TEXT.breakdownItemTitle)
    panel.rows = {}
    for i = 1, #ITEM_FIELD_ORDER do
        local row = {}
        row.name = UI.Label(panel, {
            font = "body", color = "text.mid", wrap = true, maxLines = 2, width = 120,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
        })
        row.value = UI.MoneyText(panel, {
            mode = "table", width = 120,
            point = { "TOPRIGHT", panel, "TOPRIGHT", -pad, -pad },
        })
        panel.rows[i] = row
        panel["fieldName" .. i] = row.name
        panel["fieldValue" .. i] = row.value
    end
    -- Shown where the average would stand, when there is none.
    panel.noSales = UI.Label(panel, {
        font = "small", color = "text.low", justify = "RIGHT", width = 120,
        point = { "TOPRIGHT", panel, "TOPRIGHT", -pad, -pad },
    })
    return panel
end

local function buildCharacterPanel(parent)
    local panel = UI.Panel(parent, {
        width = CHARACTER_PANEL_MIN, point = { "TOPRIGHT", parent, "TOPRIGHT", 0, 0 },
    })
    if panel == nil then return nil end
    local pad = themeSpace("md", 8)
    panel.title = UI.Label(panel, {
        font = "head", color = "text.head", wrap = true, maxLines = 2, width = 200,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
    put(panel.title, "SetResolver", TEXT.breakdownCharTitle)
    panel.rows = {}
    for i = 1, CHARACTER_ROWS do
        local row = {}
        row.name = UI.Label(panel, {
            font = "small", color = "text.mid", wrap = true, maxLines = 2, width = 84,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
        })
        row.value = UI.MoneyText(panel, {
            mode = "table", width = 96,
            point = { "TOPRIGHT", panel, "TOPRIGHT", -pad, -pad },
        })
        panel.rows[i] = row
        panel["whoName" .. i] = row.name
        panel["whoValue" .. i] = row.value
    end
    panel.more = UI.Label(panel, {
        font = "small", color = "text.low", wrap = true, maxLines = 2, width = 200,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
    return panel
end

local function buildBreakdown(host)
    local frame = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if frame == nil then return nil end
    -- Underscored here and published on the container instead: the tests' frame walk names a panel
    -- by the first handle `pairs` finds, so two handles would make its name random.
    frame._itemPanel = buildItemPanel(frame)
    frame._charPanel = buildCharacterPanel(frame)
    frame._height = 0
    function frame:ContentHeight() return self._height or 0 end
    call(frame, "Hide")
    return frame
end

-- Which emptiness the list shows, each with its own words:
-- - unreadable: the record could not be read
-- - store: nothing was ever recorded
-- - range: rows exist, but none in this range
-- - search: no row in the range matches the search
-- - filter: none is the drilled item's, and nothing is typed
local function emptyKind()
    if view.unreadable then return "unreadable" end
    if (view.storedRows or 0) == 0 then return "store" end
    if view.rangeRows == nil or #view.rangeRows == 0 then return "range" end
    local list = view.list
    if list ~= nil and type(list.Filter) == "function" then
        local ok, text = pcall(list.Filter, list)
        if ok and type(text) == "string" and text ~= "" then return "search" end
    end
    return "filter"
end

local function emptyModel()
    local shell, failed = nil, nil
    if type(UI.StateModel) == "function" then
        local ok, model = pcall(UI.StateModel, "empty", SECTION_ID)
        if ok and type(model) == "table" then shell = model end
        local okError, errorModel = pcall(UI.StateModel, "error", SECTION_ID)
        if okError and type(errorModel) == "table" then failed = errorModel end
    end
    local emptyTitle = shell and shell.titleResolver or nil
    local errorTitle = failed and failed.titleResolver or nil
    -- "Show all" stores the range as the "All" chip does, so only a click may run it.
    local clearSearch = {
        captionResolver = UI.ListClearSearchCaption,
        onClick = function() call(view.list, "ClearSearch") end,
    }
    local showAll = {
        captionResolver = TEXT.emptyRangeActionText,
        onClick = function() BBB:SetLedgerRange(ALL_RANGE) end,
    }
    local model = {
        titleResolver = function()
            local kind = emptyKind()
            local title = emptyTitle
            if kind == "unreadable" then
                title = errorTitle
            elseif kind == "range" then
                title = TEXT.emptyRangeTitleText
            elseif (kind == "search" or kind == "filter")
                and type(UI.ListNoMatchTitle) == "function" then
                title = UI.ListNoMatchTitle
            end
            if type(title) == "function" then return title() end
            return ""
        end,
        becauseResolver = function()
            local kind = emptyKind()
            if kind == "unreadable" then return TEXT.storeUnreadableText() end
            if kind == "store" then
                local because = shell and shell.becauseResolver or nil
                if type(because) == "function" then return because() end
                return ""
            end
            if kind == "range" then return TEXT.emptyRangeText() end
            return TEXT.emptyFilterText()
        end,
        nextResolver = function()
            local kind = emptyKind()
            if kind == "search" and type(UI.ListNoMatchNext) == "function" then
                return UI.ListNoMatchNext()
            end
            return ""
        end,
    }
    -- The state view reads `action` on every paint, so it is answered at that read and never
    -- stored.
    return setmetatable(model, { __index = function(_, key)
        if key ~= "action" then return nil end
        local kind = emptyKind()
        if kind == "search" and type(clearSearch.captionResolver) == "function" then
            return clearSearch
        end
        -- Only while a longer range exists.
        if kind == "range" and view.range ~= ALL_RANGE then return showAll end
        return nil
    end })
end

-- A file local, because the theme's registry holds its listeners weakly.
local themeListener = {
    OnThemeChanged = function(_, kind)
        -- The signs' colour is part of every Net string.
        if kind == nil or kind == "colour" then
            view.signPrefixes = nil
            view.hues = (view.hues or 0) + 1
        end
        view.tileNeeds = nil
        if view.container == nil or view.list == nil then return end
        -- Out of sight the layout below runs on a later frame, so the next showing must paint
        -- again.
        if not shownNow() then view.dirty = true end
        if (kind == nil or kind == "scale") and measureColumns(view.measuredKinds)
            and view.provider ~= nil then
            pcall(view.list.SetProvider, view.list, view.provider)
        end
        if kind == nil or kind == "scale" or kind == "colour" then
            -- These strings carry the face's size and the sign's colour.
            paintSummary()
            paintCharacterPanel()
            paintItemPanel()
            if view.provider ~= nil then view.provider:SpellNets() end
            pcall(view.list.Refresh, view.list)
        end
        view.tabsFitted = false
        scheduleLayout()
    end,
}

local function buildHeader(container)
    local header = UI.SectionHeader(container, {
        titleResolver = TEXT.titleText,
        hintResolver = TEXT.scopeText,
        -- The scrollbar's band starts at none; `placeHeaderEdge` moves this edge when the stack
        -- takes it.
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", container, "TOPRIGHT", 0, 0 } },
    })
    if header == nil then return nil end
    header._ledgerBand = 0
    container.header, view.header = header, header
    view.scopeResolver = nil
    container.heading, container.meta, container.scope = header.title, header.meta, header.hint
    view.chips = buildChips(header)
    container.chips = view.chips
    -- The views beside the ranges, where one is offered beside the trades.
    local offered = { { id = "trades", text = TEXT.tradesText } }
    for _, spec in ipairs(type(UI.Holdings) == "table" and UI.Holdings.chips or {}) do
        if view.holdOn(spec.id) then offered[#offered + 1] = spec end
    end
    if view.profitOn() then offered[#offered + 1] = { id = "profit", text = UI.Profit.chipText } end
    if view.chips ~= nil and #offered > 1 then
        view.viewChips = UI.ChipGroup(header.slots and header.slots.tabs or header, {
            chips = offered,
            onSelect = function(id)
                if id == nil then return end
                view.choose(id)
                view.showChoice()
            end,
        })
        container.viewChips = view.viewChips
        if view.viewChips ~= nil then
            view.viewChips:Select(view.current(), true)
            view.tabsGap = nil
            view.seatViews(themeSpace("md", 8))
        end
    end
    if view.chips ~= nil then
        header._ledgerTabsWidth = view.tabsWidth()
        header:Mount("tabs", view.chips, header._ledgerTabsWidth)
    end
    view.filterChip = UI.Button(header.slots and header.slots.actions or header, {
        kind = "secondary", justify = "LEFT", fit = true, minWidth = FILTER_CHIP_MIN,
        height = UI.SECTION_SUB_ROW or 22,
        tooltipKey = "UI_LEDGER_FILTER_TIP", tooltipFallback = TEXT.filterTipText(),
        onClick = function()
            dropDrill()
            BBB:SetLedgerItem(nil)
        end,
    })
    container.filterChip = view.filterChip
    call(view.filterChip, "Hide")
    return header
end

local function buildSection(container, win)
    view.container, view.window = container, win
    -- A press that opens the section may have chosen this visit's range already.
    if view.playerRange == nil then view.range = storedRange() end
    view.turnTo((storedTable() or {}).view or "trades")
    if not widgetsReady() then return true end

    -- Hidden probes, one per face the list draws text in. Their width does not matter: the string
    -- is measured, not the region.
    container.probeBody = UI.Label(container, {
        font = "body", width = 1, point = { "TOPLEFT", container, "TOPLEFT", 0, 0 },
    })
    container.probeNum = UI.Label(container, {
        font = "num", width = 1, point = { "TOPLEFT", container, "TOPLEFT", 0, 0 },
    })
    view.probeBody, view.probeNum = container.probeBody, container.probeNum
    call(view.probeBody, "Hide")
    call(view.probeNum, "Hide")
    measureColumns(nil)

    -- Outside the scroll, so it stays put while the bands move under it.
    local header = buildHeader(container)

    -- Scrolls, or its end would be drawn over the status bar. The scrollbar takes room only while
    -- the section needs it.
    local md = themeSpace("md", 8)
    local stack = UI.Stack(container, {
        gap = "sm", scroll = true, scrollBand = "auto", gapsYield = true,
        onBandChanged = function()
            if not view.layingOut then scheduleLayout() end
        end,
        point = { { "TOPLEFT", header or container, header and "BOTTOMLEFT" or "TOPLEFT",
                0, header and -md or 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return true end
    container.stack, view.stack = stack, stack
    -- Every client clips a scroll child anyway; the call lets the layout tests see it.
    call(stack.scrollFrame, "SetClipsChildren", true)
    local host = stack:Host()

    container.fullBanner = buildBanner(host)
    view.banner = container.fullBanner
    if container.fullBanner ~= nil then
        container.clearRow = container.fullBanner.clearRow
        stack:Add(container.fullBanner, { measure = true, gap = 0 })
    end
    view.clearRow = container.clearRow

    container.summary = buildSummary(host)
    view.summary = container.summary
    -- The tiles are built in the large face.
    view.tileFace, view.tileNeeds = nil, nil
    if container.summary ~= nil then
        stack:Add(container.summary, { measure = true, gap = "md" })
    end

    -- The slot is the stack's one fill child, and the list follows it by being pinned to its
    -- corners.
    local slot = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    container.listSlot, view.listSlot = slot, slot
    view.fitFigures()
    view.provider = makeProvider()
    view.emptyState = emptyModel()
    local searchSlot = header and header.slots and header.slots.search or nil
    local list = slot and UI.List(slot, {
        height = listFloor(), emptyState = view.emptyState,
        stateFill = true,
        -- The rows already come newest first, so the head is only marked and nothing is sorted.
        sort = { key = "when", dir = "desc", markOnly = true },
        search = searchSlot ~= nil, searchParent = searchSlot,
        searchWidth = SEARCH_WIDTH,
        searchPoint = searchSlot and { "LEFT", searchSlot, "LEFT", 0, 0 },
        point = { { "TOPLEFT", slot, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", slot, "BOTTOMRIGHT", 0, 0 } },
        -- The list hands back itself, and its selection holds row positions, not item keys.
        onSelectionChanged = function(owner)
            if view.reconciling then return end
            local ordinal
            if type(owner) == "table" and type(owner.Selection) == "function" then
                local ok, ids = pcall(owner.Selection, owner)
                if ok and type(ids) == "table" then ordinal = ids[1] end
            end
            local row = ordinal ~= nil and view.provider
                and view.provider:RowAtOrdinal(ordinal) or nil
            BBB:SetLedgerItem(row and row.itemKey or nil)
        end,
    }) or nil
    container.list, view.list = list, list
    if slot ~= nil then
        -- The list takes all the height left, so the hint, breakdown and footer stay at the
        -- section's foot.
        view.listSpec = { fill = true, min = listFloor(), gap = "md" }
        stack:Add(slot, view.listSpec)
    else
        view.listSpec = {}
    end
    local search = list and list.search or nil
    if search ~= nil then
        header._ledgerSearchWidth, header._ledgerSearch = SEARCH_WIDTH, search
        header:Mount("search", search, SEARCH_WIDTH)
    end
    view.hintRow = type(UI.ShowCopyText) == "function" and view.buildHintRow(host) or nil
    view.copy = view.hintRow and view.hintRow._copy or nil
    container.hintRow, container.copy = view.hintRow, view.copy
    local foot = view.hintRow or host
    container.hint = UI.TextBlock(foot, {
        font = "small", color = "text.mid", maxLines = 2,
        point = view.copy ~= nil and { { "LEFT", foot, "LEFT", 0, 0 },
                { "RIGHT", view.copy, "LEFT", -md, 0 } }
            or { "TOPLEFT", foot, "TOPLEFT", 0, 0 },
    })
    view.hint = container.hint
    view.hintSpec, view.footSpec = { measure = true, gap = "sm" }, { measure = true, gap = "md" }
    stack:Add(view.hintRow or container.hint, view.hintSpec)

    container.breakdown = buildBreakdown(host)
    view.breakdown = container.breakdown
    if container.breakdown ~= nil then
        container.itemPanel = container.breakdown._itemPanel
        container.charPanel = container.breakdown._charPanel
        stack:Add(container.breakdown, { measure = true, gap = "md" })
    end
    view.itemPanel, view.charPanel = container.itemPanel, container.charPanel

    container.footer = view.buildFooter(host)
    view.footer = container.footer
    if container.footer ~= nil then
        stack:Add(container.footer, view.footSpec)
    end

    -- The shell pins the container in its content area, so its size follows the player's drag.
    call(container, "SetScript", "OnSizeChanged", function()
        if view.container ~= container then return end
        scheduleLayout()
    end)
    -- Hiding the interface (Alt+Z, a cinematic) hides the section without leaving it, so the shell does not
    -- activate it on the return. By the next frame an ordinary showing has painted already.
    call(container, "HookScript", "OnShow", function()
        if not view.dirty then return end
        BBB.ClientAfter(0, function()
            if view.dirty and view.container == container and shownNow() then BBB:RefreshLedgerView() end
        end)
    end)
    if type(UI.OnThemeChange) == "function" then
        pcall(UI.OnThemeChange, themeListener)
    end
    return true
end

-- ── Registration ─────────────────────────────────────────────────────────────
--
-- At file scope: the shell holds a registration made before the window first opens.
local entry = {}

entry.build = function(container, win)
    return buildSection(container, win)
end

local function pinState(variant, model)
    local win = view.window
    if win == nil or type(win.SetSectionState) ~= "function" then return false end
    local ok, pinned = pcall(win.SetSectionState, win, SECTION_ID, variant, model)
    return ok and pinned or false
end

function TEXT.laneOffTitle()
    return label("UI_LEDGER_LANE_OFF_TITLE", "Recording switched off")
end

-- The shell's own "unsupported" text says this version of WoW lacks the feature, which is wrong
-- when it was only switched off.
local LANE_OFF_MODEL = { titleResolver = TEXT.laneOffTitle, becauseResolver = TEXT.laneOffText }

entry.activate = function()
    -- Not the empty state: recording is off, which is not the same as having no trades.
    if not ledgerEnabled() then
        pinState("unsupported", LANE_OFF_MODEL)
        return false
    end
    -- Without a list the pane would be blank and look like an empty record, so the error state is
    -- shown.
    if view.list == nil then
        pinState("error")
        return false
    end
    if view.fresh() then
        refreshNavMark()
        return true
    end
    return BBB:RefreshLedgerView()
end

-- Always reads the store again, for data the section had no notice of.
entry.refresh = function()
    if not ledgerEnabled() then
        pinState("unsupported", LANE_OFF_MODEL)
        return false
    end
    if view.list == nil then
        pinState("error")
        return false
    end
    return BBB:RefreshLedgerView()
end

entry.deactivate = function()
    -- Leaving undoes something that was painted, so the next showing paints again.
    if drilledItem() ~= nil or view.playerRange ~= nil or view.playerView ~= nil
        or view.showBefore ~= nil or view.clearArmed then
        view.dirty = true
    end
    -- The drill-down is dropped on the way out (and its highlight), so a later visit does
    -- not show one item's figures under a changed range; a range or a view a drill turned
    -- from is restored.
    dropDrill()
    if view.playerRange ~= nil then
        view.range, view.playerRange = view.playerRange, nil
    end
    if view.playerView ~= nil then
        view.turnTo(view.playerView)
        view.playerView, view.visitedFrom = nil, nil
    end
    -- An armed clear does not outlive the visit.
    view.showBefore = nil
    disarmClear()
    return true
end

-- Off screen, the section's last reading may be old, so the store is read again.
local function badgeReading()
    if not ledgerEnabled() then return nil end
    if view.state ~= nil and shownNow() then return view.state end
    return ledgerState()
end

-- The rows this computer could not keep, or nil. A full local store refuses new rows; the store the
-- desktop app reads drops its oldest.
local function lossSentence(state)
    if type(state) ~= "table" then return nil end
    local refused = tonumber(state.localRefused) or 0
    if state.localOnly and refused > 0 then return TEXT.localFullText(refused) end
    local lost = tonumber(state.overflowLost) or 0
    if lost > 0 then
        return TEXT.droppedText((tonumber(state.overflowSent) or 0) + lost)
    end
    return nil
end

entry.badge = function()
    if lossSentence(badgeReading()) ~= nil then return "warn" end
    return nil
end

-- Or the shell would say "Blocked", its word for a warning mark.
entry.badgeText = function()
    return lossSentence(badgeReading())
end

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end

-- The `/bbb verify` row. Guarded, because the registry raises on a second registration.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "ledger", { enabled = ledgerEnabled })
end
