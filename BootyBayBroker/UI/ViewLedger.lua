-- UI/ViewLedger.lua — the shell's Ledger section: THIS CHARACTER's own money evidence (a
-- per-character SavedVariables file, Ledger.lua) as a virtualized list, a summary band, a
-- drill-down and a footer for what the store could not record. Every figure in the trade
-- list is money the player's own transaction moved, so it renders freely. The arithmetic is
-- the store's (`BBB:LedgerSummary`); this file only displays it. Net is signed (the sign
-- carries the direction); a class never recorded reads "Not recorded yet", never 0; only
-- failures shout. Handles are kept on the container and panels for the price fence's frame
-- walk. On Retail and WoW Forever a Holdings view beside the ranges draws what
-- LedgerHoldings.lua answers, the one file that reads a price for it: this file names no
-- price reader, and its trade views ask none.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved to a string at CALL time: every
-- `UI/*.lua` file loads before `Locales\enUS.lua` in every TOC, so a label
-- captured here would be nil for the whole session.
local label = BBB.LocaleLabel

local SECTION_ID = "ledger"

local DAY = 24 * 60 * 60

-- Every sentence and word this section says, as one table of resolvers: one local
-- for all of them, because Lua 5.1 allows a chunk 200 and this file's keep growing.
local TEXT = {}

-- An item name off disk, bounded for a caption it is composed into. The admission
-- bound the store keeps for a name is larger; a chip or a meta line shows a name, not
-- a paragraph.
local NAME_BYTES = 96

-- ── The vocabularies, each declared once as a resolver ──────────────────────
--
-- One-line resolvers, as in UI/Widgets.lua: resolved at call time, in the shape
-- test_locales reads (a key handed through an opts field would ship orphaned).

-- The heading is the section's nav word, the shape every section's header takes.
function TEXT.titleText()
    if type(UI.SectionLabel) == "function" then
        local word = UI.SectionLabel(SECTION_ID)
        if type(word) == "string" then return word end
    end
    return SECTION_ID
end

-- Whose record this is. Where it is kept is the footer's to say, once.
function TEXT.scopeText()
    return label("UI_LEDGER_SCOPE", "This character's own record.")
end

-- The same while the range holds another character's rows: a copied character folder or
-- an account rotation leaves them in this character's file.
function TEXT.scopeSharedText()
    return label("UI_LEDGER_SCOPE_SHARED",
        "This character's record, with some rows another character recorded.")
end

-- The title row's right-hand meta: the range on screen and how many rows it holds.
function TEXT.metaText(rangeText, rows)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_META_ONE", "%s · %d row", rangeText, rows)
    end
    return BBB.FormatLabel("UI_LEDGER_META_MANY", "%s · %d rows", rangeText, rows)
end

-- The same meta while one item is drilled: its name and its rows of the range's.
function TEXT.metaDrilledText(name, shown, total)
    if total == 1 then
        return BBB.FormatLabel("UI_LEDGER_META_DRILLED_ONE", "%s · %d of %d row",
            name, shown, total)
    end
    return BBB.FormatLabel("UI_LEDGER_META_DRILLED_MANY", "%s · %d of %d rows",
        name, shown, total)
end

-- The four range chips, in the Dashboard's words where the two share a span ("1 day").
function TEXT.range24hText() return label("UI_LEDGER_RANGE_24H", "1 day") end
function TEXT.range7dText() return label("UI_LEDGER_RANGE_7D", "7 days") end
function TEXT.range30dText() return label("UI_LEDGER_RANGE_30D", "30 days") end
function TEXT.rangeAllText() return label("UI_LEDGER_RANGE_ALL", "All") end

local RANGES = {
    { id = "24h", seconds = DAY, text = TEXT.range24hText },
    { id = "7d", seconds = 7 * DAY, text = TEXT.range7dText },
    { id = "30d", seconds = 30 * DAY, text = TEXT.range30dText },
    { id = "all", seconds = nil, text = TEXT.rangeAllText },
}

local DEFAULT_RANGE = "30d"
-- The range with no bound, the one an empty range's press turns to.
local ALL_RANGE = "all"

local RANGE_BY_ID = {}
for i = 1, #RANGES do RANGE_BY_ID[RANGES[i].id] = RANGES[i] end

-- The admissible kinds, in the store's own code order. A word a later build
-- adds resolves to nil and renders as the muted glyph rather than leaking the wire
-- token onto a frame, which is the rule `BBB.WorkflowEnumLabel` states.
local KIND_TEXT = {
    sale_invoice_observed = function()
        return label("UI_LEDGER_KIND_SALE", "Sold")
    end,
    -- The guided buy and the buyer invoice are one trade's two routes (the buying lane
    -- claims the invoice it booked, AHBuyClaimsInvoice), so they read with one word.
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
    -- A row rebuilt from the mail history reads as the sale it was, marked (kindText).
    sale_invoice_recovered = function()
        return label("UI_LEDGER_KIND_SALE", "Sold")
    end,
}

-- The mark a rebuilt row's word carries, and what its hover says.
function TEXT.recoveredKindText(word)
    return BBB.FormatLabel("UI_LEDGER_KIND_RECOVERED", "%s*", word)
end
function TEXT.recoveredText()
    return label("UI_LEDGER_RECOVERED_HOVER", "Rebuilt from the mail history.")
end
function TEXT.priceNotRecordedText()
    return label("UI_LEDGER_PRICE_NOT_RECORDED", "Price not recorded.")
end

-- A BUYER invoice is the same kind as a seller's and the opposite money flow, so
-- the two read differently on screen.
function TEXT.buyerKindText()
    return label("UI_LEDGER_KIND_SALE_BUYER", "Bought")
end

-- The two kinds whose Gross is a LISTING's asking total rather than money that
-- moved (Ledger.lua `rowMoney`), and whose Gross and Unit price are drawn low.
local LISTING_KINDS = { post_observed = true, cancel_observed = true }

-- The money cells a row draws as the low-register dash rather than a figure: a listing's
-- Gross and Unit price, which nobody paid; a mail's Fee (the postage the game charges,
-- which nothing records) and Unit price (gold attached to a mail is no price of its
-- items), and its Gross when it carried no gold, as a post's is for a row that moved no
-- money.
local DASHES = {
    listing = { gross = true, unit = true },
    mail = { fee = true, unit = true },
    mailNoGold = { fee = true, gross = true, unit = true },
    -- A row rebuilt from the mail history: no bid, cut or price was recorded.
    recovered = { fee = true, gross = true, unit = true },
}

local SUMMARY_TEXT = {
    sales = function() return label("UI_LEDGER_SUM_SALES", "Sales") end,
    purchases = function() return label("UI_LEDGER_SUM_PURCHASES", "Purchases") end,
    fees = function() return label("UI_LEDGER_SUM_FEES", "Fees and deposits") end,
    net = function() return label("UI_LEDGER_SUM_NET", "Net (observed)") end,
}

local SUMMARY_ORDER = { "sales", "purchases", "fees", "net" }

-- A tile's sub-line: how many rows in the range carried the class.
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

-- The Fees tile's sub-line while deposits came back in the range: the tile is the Fee
-- column less them, and says so. %s is the count's own words, then the money, last, so
-- a tile too narrow for the line folds before the amount.
function TEXT.feesBackText(countText, money)
    return BBB.FormatLabel("UI_LEDGER_SUB_FEES_BACK", "%s · returned %s", countText, money)
end

function TEXT.notRecordedText() return label("UI_LEDGER_NOT_RECORDED", "Not recorded yet") end

-- The five columns the shared catalog does not publish (Date and Type map onto its
-- `WHEN` and `KIND`). Each key is spelled twice on purpose: UI/List.lua resolves a head
-- through the button's own (key, fallback) fields, invisible to test_locales, so the key
-- also sits at a resolver call here (`COLUMN_TEXT`, which measures each head);
-- test_ledger_view keeps the two in agreement.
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

-- ── The Holdings view (Retail and WoW Forever) ──────────────────────────────
--
-- Each item this character bought at auction and still carries or banks: what the units on
-- record cost and what one brings now, as LedgerHoldings.lua answers them. Offered where that
-- file is loaded; never stored, so a reload opens the range the player chose.
local HOLD = { ID = "holdings", ORDER = { "invested", "worth", "realised" },
    SET = { invested = true, worth = true, realised = true } }

function TEXT.holdingsText() return label("UI_LEDGER_HOLDINGS", "Holdings") end
function TEXT.colHeldText() return label("UI_LEDGER_COL_HELD", "Held") end
function TEXT.colAvgCostText() return label("UI_LEDGER_COL_AVG_COST", "Avg cost") end
function TEXT.colInvestedText() return label("UI_LEDGER_COL_INVESTED", "Invested") end
function TEXT.colNowText() return label("UI_LEDGER_COL_NOW", "Now") end
function TEXT.colGainText() return label("UI_LEDGER_COL_GAIN", "Gain") end
function TEXT.sumWorthText() return label("UI_LEDGER_SUM_WORTH", "Worth now") end
function TEXT.sumRealisedText() return label("UI_LEDGER_SUM_REALISED", "Realised") end
function TEXT.holdUncostedText(n)
    return BBB.FormatLabel("UI_LEDGER_HOLD_UNCOSTED", "Held with no cost on record: %d", n)
end
-- What Invested and Worth now leave out: the rows with a cost and no price, or no gain shown.
function TEXT.holdLeftOutText(model)
    local n = model.leftOut
    if model.leftOutGain then
        if n == 1 then
            return BBB.FormatLabel("UI_LEDGER_HOLD_NO_GAIN_ONE",
                "%d item with no gain shown is left out", n)
        end
        return BBB.FormatLabel("UI_LEDGER_HOLD_NO_GAIN", "%d items with no gain shown are left out", n)
    end
    if n == 1 then
        return BBB.FormatLabel("UI_LEDGER_HOLD_UNPRICED_ONE", "%d item with no price is left out", n)
    end
    return BBB.FormatLabel("UI_LEDGER_HOLD_UNPRICED", "%d items with no price are left out", n)
end
function TEXT.holdUnrecordedText(units, n)
    return BBB.FormatLabel("UI_LEDGER_HOLD_UNRECORDED",
        "You bought %d, and there is no record of where %d of them went.", units, n)
end
function TEXT.holdOldestText(age)
    return BBB.FormatLabel("UI_LEDGER_HOLD_OLDEST", "Oldest price: %s", age)
end
function TEXT.holdVersionsText()
    return label("UI_LEDGER_HOLD_VERSIONS", "Each version has its own price.")
end
function TEXT.holdUnmatchedText()
    return label("UI_LEDGER_HOLD_UNMATCHED", "Sales with no purchase on record add nothing to Realised.")
end
function TEXT.holdEmptyTitle() return label("UI_LEDGER_HOLD_EMPTY_TITLE", "No holdings yet") end
function TEXT.holdEmptyText()
    return label("UI_LEDGER_HOLD_EMPTY",
        "Items you bought at auction show here while they are in your bags or bank.")
end
function TEXT.holdBankText()
    return label("UI_LEDGER_HOLD_BANK", "Bank not counted yet: open it once.")
end

SUMMARY_TEXT.invested = TEXT.colInvestedText
SUMMARY_TEXT.worth = TEXT.sumWorthText
SUMMARY_TEXT.realised = TEXT.sumRealisedText

-- The Holdings list's columns, in the trade list's way: money columns take the measured money
-- width, Held and Item are measured (`view.measureHold`). A narrow window drops Invested
-- (Held times Avg cost), then Avg cost, then Now, each said on the row's hover; Item, Held and
-- Gain never drop.
HOLD.COLUMNS = {
    { key = "item", titleId = "ITEM", width = 118, min = 118, flex = true,
      cell = "item", priority = 1 },
    { key = "held", titleKey = "UI_LEDGER_COL_HELD", titleFallback = "Held", width = 40,
      cell = "num", justify = "RIGHT", priority = 1 },
    { key = "average", titleKey = "UI_LEDGER_COL_AVG_COST", titleFallback = "Avg cost",
      cell = "money", priority = 3 },
    { key = "invested", titleKey = "UI_LEDGER_COL_INVESTED", titleFallback = "Invested",
      cell = "money", priority = 4 },
    { key = "now", titleKey = "UI_LEDGER_COL_NOW", titleFallback = "Now",
      cell = "money", priority = 2 },
    { key = "gain", titleKey = "UI_LEDGER_COL_GAIN", titleFallback = "Gain",
      cell = "money", priority = 1 },
}

-- The Gross head's hover: why a post's and a cancel's Gross is a dash.
function TEXT.grossTipText()
    return label("UI_LEDGER_GROSS_TIP",
        "Money paid or received. Posts and cancels have none; hover the row for its listing price.")
end

-- The Net head's hover while the width has dropped the Gross column.
function TEXT.grossHiddenText()
    return label("UI_LEDGER_NET_TIP_GROSS_HIDDEN",
        "The Gross column does not fit at this width; each row's hover shows its Gross.")
end

-- A row's own lines on its hover (the provider's `hoverLines`): what the auction house
-- took from a sale, what a post put down, and the deposit a sale or a cancel brought
-- back, none of which has a column of its own.
function TEXT.hoverCutText() return label("UI_LEDGER_HOVER_CUT", "Auction house cut") end
function TEXT.hoverDepositText() return label("UI_LEDGER_HOVER_DEPOSIT", "Deposit") end
function TEXT.hoverDepositBackText()
    return label("UI_LEDGER_HOVER_DEPOSIT_BACK", "Deposit returned")
end
function TEXT.hoverListedText() return label("UI_LEDGER_HOVER_LISTED", "Listed at") end

-- Every row's hover is titled the same way: its kind, then its date.
function TEXT.hoverHeadText(kind, when)
    return BBB.FormatLabel("UI_LEDGER_HOVER_HEAD", "%s · %s", kind, when)
end

-- THE COLUMNS. MONEY columns state no width, so they take UI.MoneyColumnWidth() (the
-- measured worst case). DATE, TYPE, QTY and CHARACTER are re-measured by
-- `measureColumns` from the widest string each holds (the numbers here are the fallback;
-- TYPE measures only the kinds the range holds). ITEM is the one flex column.
--
-- A narrow window drops, in priority order, the character (one name on nearly every row),
-- then the unit price, the fee and the gross, and the type last; date, item, quantity and
-- net never drop. While the range holds two characters' rows the character never drops
-- either (`keepWho`): it is then the one cell that tells a row's owner. The unit price
-- goes before the fee: with Gross, Fee and Net on screen a row reads as its own sum, and
-- the unit price is what quantity and gross already state.
-- Once the character, unit price and fee are gone, a compact section cuts the type to its
-- widest first word to keep Gross (`fitKindColumn`); the whole word is the row's hover head.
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

-- The Character column kept whenever `rows` are more than one character's, at its declared
-- drop rank otherwise; the list reads it at the next hand-over of the provider. Answers
-- whether they are, and then the set of names, which the column is measured from (a WoW
-- Forever name is a first and a last name).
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

-- The money columns, as a set: `bind` writes these through the trusted money
-- formatter and every other column through the sanitized route.
local MONEY_COLUMNS = { unit = true, gross = true, fee = true, net = true }

-- The columns the search box narrows on, hoisted to file scope: a table built
-- inside the filter loop would be one allocation per row per keystroke, over a set
-- the store bounds at a thousand.
local SEARCH_KEYS = { "item", "who", "kind" }

-- The three money classes a tile accounts for, in the sentence its hover says when
-- no row has ever carried the class (rule 3), and the one class nothing records.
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

-- Over the tiles while one item is drilled: they still total every item in the range,
-- which the item's own panel under the list does not.
function TEXT.drilledScopeText()
    return label("UI_LEDGER_SCOPE_DRILLED", "The totals below still count every item in this range.")
end

-- The drill-in's filter chip: the item's name and a close mark, and its hover.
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

-- An item a vendor bought in the range and nobody at auction: no auction average.
function TEXT.vendorOnlyText()
    return label("UI_LEDGER_ITEM_VENDOR_ONLY", "Sold to vendors only")
end

function TEXT.charOverflowText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_LEDGER_WHO_MORE_ONE", "and %d more character", count)
    end
    return BBB.FormatLabel("UI_LEDGER_WHO_MORE_MANY", "and %d more characters", count)
end

-- The count reads in its own number ("1 row kept (limit 500)", "6 rows kept (limit 500)").
-- Only a row the desktop app has collected ages out; the rest stay until the cap. So the
-- age clause is said only while the app collects them (the lane granted): with the lane
-- off or unknown nothing is collected, and the line is the count alone.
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

-- The one consent line the footer keeps: a lane the desktop app never named reads as one
-- it refused (nothing leaves the computer either way).
function TEXT.consentOffText()
    return label("UI_LEDGER_FOOTER_CONSENT_OFF", "Entries stay on this computer.")
end

function TEXT.laneOffText()
    return label("UI_LEDGER_FOOTER_LANE_OFF",
        "Recording is switched off in the addon, so nothing new is written.")
end

-- STANDALONE MODE's footer (Ledger.lua): no desktop app ever wrote this install, so the
-- rows live in a local store nothing uploads, every row leaves after the retention
-- window, nothing is dropped to make room (a full store refuses until the player clears
-- it), and there is no lane to turn on. Shared with `/bbb ledger` (Core.lua).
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
            "%d more row could not be recorded because the ledger on this computer is"
            .. " full.", count)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
        "%d more rows could not be recorded because the ledger on this computer is"
        .. " full.", count)
end

function TEXT.standaloneText()
    return label("UI_LEDGER_FOOTER_STANDALONE", "Running without the desktop app: nothing is shared.")
end

-- Once a desktop app connects, what standalone mode recorded stays as history beside
-- the store the app drains, and the retention line says how much of it there is.
function TEXT.localHistoryText(rows)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_HISTORY_ONE",
            "%d row recorded before the desktop app was connected stays on this computer.",
            rows)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_HISTORY_MANY",
        "%d rows recorded before the desktop app was connected stay on this computer.",
        rows)
end

-- With no generation in force, the rows the generation's store holds, which the list shows too.
function TEXT.appHistoryText(rows)
    return BBB.FormatLabel("UI_LEDGER_FOOTER_APP_HISTORY",
        "Rows recorded while the desktop app was connected also stay on this computer: %d.", rows)
end

-- The banner's warning before the local store fills: how full, and that a full store never
-- removes a row to make room, only by age, as the footer's retention line says.
function TEXT.nearlyFullText(percent, rows, capacity, days)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_NEARLY_FULL",
        "The ledger on this computer is %d%% full (%d of %d rows). Once full, it records no new"
        .. " rows until you clear old ones or rows older than %d days are removed.", percent, rows,
        capacity, days)
end

-- The local store's one action (Ledger.lua `BBB:LedgerLocalClear`), on the Vendor
-- history's clear press: it forgets the rows from before the range on screen and keeps
-- the ones listed, or every row under "All" chosen from the chips, and its caption names
-- that date and the count. "Show them" turns the range to All so the rows it would clear
-- are listed, and the press keeps the date it offered.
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
-- The armed press names what the next press clears: the count, and the date while the
-- scope has one.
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

-- The three capability faults spec 06 §9.11 names, each with its own sentence, in
-- its own number.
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
    -- A sale invoice the store refused, whatever refused it: a sale these figures leave
    -- out. A refused invoice is read again on every later pass, so the count is attempts.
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
    "ledger_invoice_arity",
    "ledger_temp_invoices_seen",
    "ledger_invoice_refused",
}

function TEXT.storeUnreadableText()
    return label("UI_LEDGER_STORE_UNREADABLE",
        "This character's ledger could not be read.")
end

-- The list's empty view names WHICH emptiness it is. One sentence for all three
-- told a player with a full store and a narrow range that they had never traded.
function TEXT.emptyRangeText()
    return label("UI_LEDGER_EMPTY_RANGE",
        "Nothing was recorded in this range. A longer range reaches older rows.")
end

-- An empty range's own title and press: the record holds rows, and the press shows the
-- longer range that reaches them.
function TEXT.emptyRangeTitleText()
    return label("UI_LEDGER_EMPTY_RANGE_TITLE", "Nothing to show")
end

function TEXT.emptyRangeActionText()
    return label("UI_LEDGER_EMPTY_RANGE_ACTION", "Show all")
end

function TEXT.emptyFilterText()
    return label("UI_LEDGER_EMPTY_FILTER", "No row in this range matches the search.")
end

-- ── Where the money arithmetic lives ────────────────────────────────────────
--
-- On the store (spec 06 section 9.3): `BBB:LedgerSummary(filter)` returns the summary
-- figures, the classified rows with `signedNet`, the per-item rollup, the per-character
-- fold and the daily net series in integer copper, so every surface renders one answer.
-- This file does DISPLAY, plus one count of its own: how many rows in the range carried
-- each class, for a tile's sub-line.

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

-- A state's colour (Theme.state, colour-vision aware), as an escape prefix for a sign.
local function stateEscape(id)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.state) ~= "function" then return nil end
    local ok, d = pcall(t.state, id)
    if not ok or type(d) ~= "table" or type(d.r) ~= "number" then return nil end
    return ("|cff%02x%02x%02x"):format(math.floor(d.r * 255 + 0.5),
        math.floor(d.g * 255 + 0.5), math.floor(d.b * 255 + 0.5))
end

-- The size a number face is drawn at.
local function faceSize(token)
    local t = UI.Theme
    if type(t) == "table" and type(t.font) == "function" then
        local ok, d = pcall(t.font, token)
        if ok and type(d) == "table" and type(d.size) == "number" then return d.size end
    end
    return nil
end

-- ── The persisted choice ────────────────────────────────────────────────────
--
-- `db.profile.ledger` is created on the first PLAYER change, never on open (UI/Window.lua's
-- rule for `db.profile.ui`); a corrupt scalar in it closes this section's memory alone.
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

local function storeRange(id)
    local section = storedTable()
    if section == nil then
        local db = BBB.db
        if type(db) ~= "table" then return false end
        if not pcall(function() db.profile.ledger = {} end) then return false end
        section = storedTable()
        if section == nil then return false end
    end
    section.range = id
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

--- The store's own arithmetic over the range on screen (`BBB:LedgerSummary`),
--- feature-detected and pcall'd.
local function ledgerSummary(filter)
    if type(BBB.LedgerSummary) ~= "function" then return nil end
    local ok, summary = pcall(BBB.LedgerSummary, BBB, filter)
    if ok and type(summary) == "table" then return summary end
    return nil
end

--- Has the desktop told the addon anything about the lane? Feature-detected and FAILING
--- CLOSED: an addon whose Bridge lacks the accessor says the entries stay here.
local function syncAllowed()
    if type(BBB.LedgerSyncAllowed) ~= "function" then return nil end
    local ok, allowed = pcall(BBB.LedgerSyncAllowed, BBB)
    if not ok then return nil end
    return allowed == true
end

-- The two mail faults, from `BBB:MailInvoiceState()` (Mail.lua, the sole invoice
-- observer), feature-detected and pcall'd at call time. A fault whose producer is absent
-- or whose pass never LOOKED (`api` reads `unread`) is no line at all, never 0.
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
    local field = MAIL_FAULT_FIELD[word]
    if field == nil then return nil end
    local mail = mailInvoiceState()
    if mail == nil then return nil end
    local n = tonumber(mail[field])
    if n == nil or n < 0 or n ~= math.floor(n) then return nil end
    return n
end

-- ── The date cell, and its degradation ──────────────────────────────────────
--
-- An INSTANT in the player's local time through the kit's one short stamp (`UI.WhenText`):
-- the clock for today, short date and clock for older, short date and year for another
-- year. Where the client has no `date()` the kit answers nil, and the cell falls back to
-- the shared relative-age ladder (`BBB:ScanAgeText`), which needs no client call.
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

--- The Type column's word. The BUYER bit is resolved by the store — `row.buyer` off
--- `BBB:LedgerSummary` — rather than transcribed here.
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

--- The words for an item: the name the store kept, else the client's for its id, else
--- "Item <id>". A row can carry an id and no name; while the client loads the item
--- the section repaints on its data, through the section's own notice debounce.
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

--- The display row one CLASSIFIED row becomes: a copy of the store's record, which every
--- summary shares and nothing writes on, plus what only a surface knows — the word for a
--- kind, the words for its item and the unit price a column divides out. The copy is
--- made once per record and kept while the record stands (`view.shown`, weak); the date
--- is spelled when a bind first asks (`whenText`), the Net at the fill
--- (`provider:SpellNets`).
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
            -- A rebuilt purchase has no price: its Net is a dash, never a zero.
            row.unpriced = row.buyer or nil
        end
        shown[record] = row
    end
    row.kindText = kindText(row)
    row.itemText = itemText(row.itemId, row.itemName)
    row.quality = view.itemQuality(row.itemId)
    return row
end

-- The item's quality as the client holds it (its item cell's ink and frame), read once
-- an item for the section's life; one the client has not cached yet is waited for as a
-- name is (`itemText`), and read again at the fill after.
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
    local quality
    if type(read) == "function" then
        local ok, value = pcall(read, id)
        if ok then quality = value end
    else
        local info = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
        if type(info) == "function" then
            local ok, _, _, value = pcall(info, id)
            if ok then quality = value end
        end
    end
    if type(quality) == "number" then return quality end
    if type(UI.ItemName) == "function" then
        view.itemArrived = view.itemArrived or function() BBB:NotifyLedgerView() end
        pcall(UI.ItemName, id, view.itemArrived)
    end
    return nil
end

-- The widest name the range's item cells draw (the client's for an id it holds, else the
-- kept words): the Item column's `want`, so its names keep their room from the decoration.
function view.widestItem(measure)
    local best, widest, seen = nil, -1, {}
    local rows = view.rangeRows or {}
    for i = 1, #rows do
        local row = rows[i]
        local id = tonumber(row.itemId)
        local name = id ~= nil and type(UI.ItemName) == "function" and UI.ItemName(id) or nil
        name = name or row.itemText
        if type(name) == "string" and not seen[name] then
            seen[name] = true
            local width = measure(name)
            if width > widest then best, widest = name, width end
        end
    end
    return best
end
-- The widest kind the range's rows say: the Type column's `want`, so the coins' spaces
-- never cut a kind the compact form would leave whole.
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

-- A name's last " - " part (" - Page 26"), which tells it from its siblings, or nil.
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
-- its last " - " part whole and is cut before it, as a version's name keeps its suffix; the
-- kept words are off disk, so they never take BindItem's trusted draw.
function view.bindItem(cell, record, text)
    local id = tonumber(record.itemId)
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

-- The largest figure a money column draws over the range (a dash draws none), for the
-- column's own room on Retail and WoW Forever (`view.fitFigures`).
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

-- The Net column's widest words: its largest figure with the sign it leads with, in the
-- spaced form (the wider one), coins at their named size.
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

-- THE MONEY COLUMNS TAKE THEIR OWN FIGURES' ROOM on Retail and WoW Forever, not the worst
-- case of any amount, so the Item column keeps the room the figures do not use (as the
-- vendor panel's lists, VendorHistory.lua provider:Fit). Coins at their named size, the size
-- a table draws them at; each refill hands the list its columns again, which re-measures.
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
-- ONE WRITE PER CELL: a signed or large figure is composed here and written through the
-- region's own trusted resolver, held ONCE per region (`_ledgerFn`), so a rebind
-- allocates no closure.

-- `tight`: the compact form, for a figure that stands in a list drawing its money so.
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

-- The sign a figure leads with: "+" or "-" in the ok or danger hue. Built once per
-- colour-vision choice, not per bound cell (the theme broadcast drops them).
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

-- Whether the list on screen draws its money compact (`list:MoneyTight`).
function view.listTight()
    local list = view.holdShown and view.holdList or view.list
    if list == nil or type(list.MoneyTight) ~= "function" then return false end
    local ok, tight = pcall(list.MoneyTight, list)
    return ok and tight == true
end

-- ONE PANE, ONE MONEY FORM: the Net column is the provider's own string, which no cell
-- redraws when the list takes its other money form, so it is spelled again in that form
-- and the rows drawn again; the tiles and the item's breakdown over the list
-- (`view.paintFigures`) are painted again in it too.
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

-- A money figure, one write: `size` is its face's (nil for the table's), and a signed
-- figure leads with "+" or "-" in the ok or danger hue (rule 2). The form is the list's
-- (`view.listTight`), the one pane's one form, and the Dashboard's where both draw one,
-- so one trade reads the same in a row of either page and under the Net tile its rows
-- sum to.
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

-- One text colour on a region, latched so a rebind that keeps it costs no call.
local function tint(region, token)
    if type(region) ~= "table" or region._ledgerTint == token then return end
    local r, g, b, a = themeColor(token)
    if r == nil then return end
    region._ledgerTint = token
    pcall(region.SetTextColor, region, r, g, b, a)
end

-- An item's name in its quality's ink, as the kit's item cells draw it, else text.hi.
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
-- Rows are addressed by ORDINAL, their position in the unsorted, unfiltered set
-- (`UI.RowCache:Set` takes `tonumber(index)`). The ordinal is stable across sort and
-- filter, so a selection survives either, and NOT across a refill, which reconciles the
-- highlight (`reconcileSelection`).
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
    function provider:idIsStable() return true end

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
                    -- The signed figure the fill spelled (`provider:SpellNets`); a client
                    -- whose formatter answered nothing draws it through the cell's setter.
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
                    -- A figure nothing reported (`DASHES`): a dash here; a listing's
                    -- price is on the row's hover.
                    writeText(cell, "—")
                    tint(cell, "text.low")
                elseif MONEY_COLUMNS[key] then
                    -- The kit's binder draws SetCopper's figure from a constant format,
                    -- so a scroll spells no string.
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

    -- Money and quantity columns sort on the NUMBER the row holds; everything else
    -- on the memoized display string. Sorting money as text would put 9c above 1g,
    -- and Net sorts on the signed figure it shows.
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

    -- The search box and the per-item drill-down are two axes over the same index
    -- rebuild: a player who typed a word and then clicked a row expects both to
    -- hold, and rebuilding on one axis alone would silently drop the other.
    function provider:setFilter(text)
        self.filter = text
        local answer = self:Reindex()
        -- The view's line under the list follows whether a row is on screen
        -- (`view.onSearched`). Guarded: the list reads a raise from here as a
        -- provider that cannot filter, and puts its search box away.
        if view.onSearched ~= nil then pcall(view.onSearched) end
        return answer
    end

    function provider:SetItem(key)
        self.item = key
        return self:Reindex()
    end

    -- The search over every row, then the drill-down over what it kept.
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

    --- Refill from a fresh row set, NEWEST FIRST. Every string a bind will read is
    --- built here, once per data change.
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
        -- A drill-down that no longer matches any row is dropped rather than left
        -- filtering everything away: the player's range moved, not their intent.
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

    --- Every row's signed Net, spelled as `writeMoney` spells it, in the money form the
    --- list draws its other figures in, and memoized with the other columns, so a bind
    --- composes no string. A display row keeps its spelling while the sign's hue, the
    --- number face, the digit separator and that form stand, so a refill spells only the
    --- rows it has not drawn under them.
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

    -- The title every row's hover leads with (UI/List.lua `hoverHead`): the kind and
    -- the date, whole even where their columns cut them.
    provider.hoverHeadKeys = { kind = true, when = true }

    function provider:hoverHead(id)
        local record = self.rows[id]
        if record == nil then return nil end
        local kind, when = record.kindText, whenText(record.at, view.fillNow)
        if kind ~= nil and when ~= nil then return TEXT.hoverHeadText(kind, when) end
        return kind or when
    end

    -- THE ROW'S OWN LINES ON ITS HOVER (UI/List.lua `hoverLines`): what no column holds,
    -- or a column the width dropped held (a sale's cut and returned deposit, a post's
    -- deposit, a cancel's refund and fee), closed by the row's Net so the lines add up.
    -- A post's or a cancel's listing total only as the price it was listed at (nobody
    -- paid it), never a figure the client did not report. Built on the hover, never on
    -- a scroll.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        local list = view.list
        -- A row that names its item by id shows the item's own tooltip (UI/List.lua) and
        -- no head of the list's: the kind and the date head the row's lines under it, and
        -- a name its Character column cut is said whole.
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
        -- A line that carries no money is not written. A deposit, refund or cut the
        -- client never reported is ABSENT in the store and reads as 0 off the summary,
        -- and "0" under its label is a claim no column made. Answers whether it wrote.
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
            -- The asking total its Gross cell leaves out, said as an asking price.
            if gross > 0 then money(TEXT.hoverListedText, gross) end
        else
            if dropped("unit") and not (dashes and dashes.unit) then
                money(TEXT.colUnitText, record.unit)
            end
            if dropped("gross") and gross > 0 then money(TEXT.colGrossText, gross) end
        end
        if record.kind == "sale_invoice_observed" and not record.buyer then
            said = money(TEXT.hoverCutText, fee)
            -- What the mail carried past the bid less the cut: the deposit coming back
            -- (Ledger.lua `rowMoney`), which is in the Net and in no other column.
            local returned = (record.signedNet or 0) - (gross - fee)
            if returned > 0 then said = money(TEXT.hoverDepositBackText, returned) or said end
        elseif record.kind == "post_observed" then
            said = money(TEXT.hoverDepositText, fee)
        elseif record.kind == "cancel_observed" then
            said = money(TEXT.hoverDepositBackText, record.net)
            said = money(TEXT.colFeeText, fee) or said
        elseif dropped("fee") and fee > 0 then
            money(TEXT.colFeeText, fee)
        end
        -- The Net closes the lines that add up to it, and only those: alone it would
        -- repeat its own column.
        if said then money(TEXT.colNetText, record.signedNet, true) end
    end

    return provider
end

-- A Holdings row's figure for a money column, or nil where the row has none.
function view.holdFigure(record, key)
    if key == "now" then return record.now and record.now.copper or nil end
    return record[key]
end

-- The Holdings list's provider: LedgerHoldings.lua's rows, in its order (what they cost, most
-- first), each money cell the model's figure or the dash where it has none, never a zero.
function view.makeHoldProvider()
    local provider = { columns = HOLD.COLUMNS, cache = UI.RowCache(HOLD.COLUMNS), rows = {},
        index = {} }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        self.index = {}
        for i = 1, #self.rows do
            memo(self.cache, i, "item", self.rows[i].itemText)
            memo(self.cache, i, "held", self.rows[i].held)
            self.index[i] = i
        end
        return #self.rows
    end

    function provider:bind(row, i)
        local id, cells = self.index[i], row.cells
        local record = id ~= nil and self.rows[id] or nil
        if cells == nil or record == nil then return end
        for c = 1, #HOLD.COLUMNS do
            local key = HOLD.COLUMNS[c].key
            local cell = cells[key]
            if cell ~= nil then
                local copper = view.holdFigure(record, key)
                if key == "item" then
                    view.bindItem(cell, record, self.cache:Get(id, "item"))
                elseif key == "held" then
                    cell:SetNumber(self.cache:Get(id, "held"))
                elseif copper == nil then
                    writeText(cell, "—")
                    tint(cell, "text.low")
                elseif key == "gain" then
                    writeMoney(cell, copper, nil, true)
                    tint(cell, "text.hi")
                else
                    if type(cell.BindCopper) == "function" then
                        cell:BindCopper(copper)
                    else
                        cell:SetCopper(copper)
                    end
                    tint(cell, "text.hi")
                end
            end
        end
    end

    -- Held and the money columns on their numbers; a row with no figure sorts last.
    function provider:sort(key, dir)
        local rows = self.rows
        return self.cache:SortIndex(self.index, key, dir ~= "desc", key ~= "item" and function(i)
            if key == "held" then return rows[i].held end
            return view.holdFigure(rows[i], key)
        end or nil)
    end

    function provider:RowAtOrdinal(ordinal)
        return self.rows[tonumber(ordinal) or 0]
    end

    -- Under the item's own tooltip: what one brings now with its source and age, a column the
    -- width dropped, the units held with no cost on record and what the item's sales booked.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        local list = view.holdList
        local function money(resolver, copper, signed)
            if type(copper) ~= "number" then return false end
            local text = moneyString(copper, nil)
            if text == nil then return false end
            if signed and copper ~= 0 then text = signPrefix(copper) .. text end
            return write:Pair(resolver(), text)
        end
        for _, pair in ipairs({ { "average", TEXT.colAvgCostText },
            { "invested", TEXT.colInvestedText } }) do
            local ok, shown = false, nil
            if list ~= nil and type(list.ColumnShown) == "function" then
                ok, shown = pcall(list.ColumnShown, list, pair[1])
            end
            if ok and shown == false then money(pair[2], record[pair[1]]) end
        end
        if record.now ~= nil then
            if money(TEXT.colNowText, record.now.copper) then
                if record.now.basis == "vendor" then
                    write:Text(label("BAG_HOVER_VENDOR", "Vendor"))
                elseif record.now.basis == "disenchant" then
                    write:Text(label("BAG_HOVER_DISENCHANT", "Disenchant"))
                end
                if record.now.age then write:Age(record.now.age) end
            end
        elseif record.why == "versions" then
            write:Text(TEXT.holdVersionsText())
        end
        if (record.uncosted or 0) > 0 then write:Text(TEXT.holdUncostedText(record.uncosted)) end
        if (record.unrecorded or 0) > 0 then
            write:Text(TEXT.holdUnrecordedText(record.units or 0, record.unrecorded))
        end
        if (record.realised or 0) ~= 0 then money(TEXT.sumRealisedText, record.realised, true) end
    end

    return provider
end

-- ── The one figure this file still computes ─────────────────────────────────

-- A drilled item with no row in the range: zeroes and an ABSENT average (what
-- `BBB:LedgerSummary` returns for an item with none), one shared table. FROZEN, so a line
-- treating its `figures` as scratch cannot redefine "empty" for the session: Lua 5.1's
-- `__newindex` fires only for keys a table lacks, so the values live on the metatable's
-- `__index` and the table stays empty; `__metatable = false` stops the freeze being lifted.
local EMPTY_ITEM_FIGURES = setmetatable({}, {
    __index = { inQty = 0, outQty = 0, grossIn = 0, grossOut = 0, net = 0 },
    __newindex = function(_, key)
        error(("EMPTY_ITEM_FIGURES is shared and frozen; copy it before writing %s")
            :format(tostring(key)), 2)
    end,
    __metatable = false,
})

-- ── Small client-call helpers ───────────────────────────────────────────────

-- A bounded pool (frames cannot be destroyed): four rows plus an overflow line covers a
-- per-character file.
local CHARACTER_ROWS = 4

-- One optional write into a widget the catalog built. The nil check is not
-- defensive habit: `UI.Label` and `UI.MoneyText` answer nil on a client whose
-- `CreateFontString` refused, and a section that assumed a region would raise
-- inside the shell's own pcall and cost the player the whole tab rather than one
-- line of it.
local function put(region, method, value)
    if type(region) ~= "table" then return false end
    local fn = region[method]
    if type(fn) ~= "function" then return false end
    return (pcall(fn, region, value))
end

local function clear(region)
    -- CLEARED, not merely hidden. The frame walk every price fence runs reads a
    -- region's text whether it is shown or not, so a hidden region still holding a
    -- figure is a figure this surface is still rendering.
    return put(region, "SetUntrusted", nil)
end

-- One optional client call, callability-checked and pcall'd. Nothing here builds a
-- table, so the layout pass below can call it freely.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, ...)
    if not ok then return false end
    return true, result
end

-- A frame's own measured size, or nil where the client has not laid it out yet.
local function measured(value)
    if type(value) ~= "number" or value ~= value or value <= 0 then return nil end
    return value
end

local function measuredHeight(frame)
    local ok, value = call(frame, "GetHeight")
    return ok and measured(value) or nil
end

-- What a region's text occupies, through the toolkit's ONE measured metric: 0 for a
-- cleared region, never less than `minimum` for one that carries text.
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

-- LATCHED placement: a layout pass that lands a region where it already is
-- re-anchors nothing, so the steady state of a repaint costs no anchor call.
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

-- Pinned on BOTH horizontal edges at a vertical offset, so the region's width is its
-- parent's and follows it.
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
-- Each text column is as wide as the widest string it holds in the list's face, plus its
-- head's room; measured on build, on a scale broadcast, and (Type) on a refill whose
-- kinds moved. A width-only change re-lays the heads and rebuilds nothing. The samples
-- are the WORST strings: a date in each month and digit, a quantity in each digit, a
-- full-length character name, and a typical item name for the flex floor.
local COLUMN_PAD = 4
-- The head's sort arrow (UI/List.lua's, 9 wide and 2 clear of the caption) sits at the
-- head's right edge whichever side the caption is on.
local HEAD_ARROW_ROOM = 11
local CLOCK_SAMPLE = " 00:00"
local QTY_SAMPLE = "00000"
local CHARACTER_SAMPLE = "Bartholomewx"
-- The widest the Character column is measured to from the names it holds; a longer name
-- is cut, whole on the row's hover.
local CHARACTER_MAX = 160
-- Retail and WoW Forever: the Character column over one character's rows, wider than any
-- list, so it drops before every other column and never takes the Item column's room.
local CHARACTER_ONE = 2 ^ 20
local ITEM_SAMPLE = "Netherweave Cloth"

local function measure(probe, text)
    if probe == nil or type(text) ~= "string" or text == "" then return 0 end
    put(probe, "SetUntrusted", text)
    return textWidth(probe)
end

-- The row's character on its hover where the Character column shows it cut: wider in the
-- list's face than the column holds.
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

-- The widest date the column can show, through the kit's own stamp (`UI.WidestStamp`:
-- every month, a two-digit day, the player's clock, each digit).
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

-- The widest kind word among `kinds` (a set of words the range holds), or among
-- every word the store can carry when no set is given; and the widest FIRST word of
-- them, the narrowest the column is cut to.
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

-- Answers true when a width moved, which is the caller's cue to hand the list its
-- provider again so it re-lays the heads. `kinds` narrows the Type column to the
-- words the range holds; nil measures every word (the build, before any refill).
local function measureColumns(kinds)
    local body, num = view.probeBody, view.probeNum
    if body == nil or num == nil then return false end
    -- A client that measures nothing (a face not loaded yet) keeps the declared
    -- widths rather than collapsing every column to its pad.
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
                -- The floor takes no room for the icon: no column drops for it, and a
                -- name cut at the floor is whole on the item's own tooltip.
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
    -- Cleared AND hidden again: the sanitized route shows a region it writes, and a
    -- probe is never something the player sees.
    clear(body)
    clear(num)
    call(body, "Hide")
    call(num, "Hide")
    return changed
end

-- The Holdings list's head words, and its text columns measured as the trade list's are:
-- Held from its widest digits, Item from the sample name, each at least its head. Answers
-- whether a width moved.
function view.holdHead(column)
    if column.titleId ~= nil and type(UI.ColumnLabel) == "function" then
        local ok, text = pcall(UI.ColumnLabel, column.titleId)
        if ok and type(text) == "string" then return text end
    end
    return TEXT.colHeldText()
end

function view.measureHold()
    local body, num = view.probeBody, view.probeNum
    if body == nil or num == nil then return false end
    local changed = false
    if measure(body, CLOCK_SAMPLE) > 0 then
        for i = 1, #HOLD.COLUMNS do
            local column = HOLD.COLUMNS[i]
            if column.cell ~= "money" then
                local content = column.key == "held" and widestDigits(num, QTY_SAMPLE)
                    or measure(body, ITEM_SAMPLE)
                local head = measure(body, view.holdHead(column)) + HEAD_ARROW_ROOM
                local width = math.ceil(math.max(head, content + COLUMN_PAD))
                if column.flex and column.min ~= width then
                    column.min, column.width, changed = width, width, true
                elseif not column.flex and column.width ~= width then
                    column.width, changed = width, true
                end
            end
        end
    end
    clear(body)
    clear(num)
    call(body, "Hide")
    call(num, "Hide")
    return changed
end

-- The kinds a row set holds, as a set of words, and whether it differs from the set
-- the columns were last measured from.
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

-- The mark a tile carries for a class no row has ever carried (rule 3).
function TEXT.unrecordedText() return "—" end

local function drilledItem()
    return view.provider and view.provider.item or nil
end

-- How many rows in the range carried each class, for the tiles' sub-lines.
local function classCounts(rows)
    local counts = { sales = 0, purchases = 0, fees = 0 }
    for i = 1, #rows do
        local row = rows[i]
        if (row.sale or 0) > 0 then counts.sales = counts.sales + 1 end
        -- A purchase rebuilt from the mail history is a purchase with no price.
        if (row.purchase or 0) > 0 or (row.kind == "sale_invoice_recovered" and row.buyer) then
            counts.purchases = counts.purchases + 1
        end
        if (row.cost or 0) ~= 0 then counts.fees = counts.fees + 1 end
    end
    return counts
end

-- The Holdings strip: what the held units on record cost, what they bring now and what the
-- recorded sales booked, from LedgerHoldings.lua's model. Invested and Worth now total the same
-- rows, those that show a gain. Each is the dash where it has nothing to total; Worth now's
-- sub-line is the oldest price behind it, Invested's the rows the two leave out, else how many
-- held units have no cost on record.
function view.paintHoldStrip()
    local band, model = view.summary, view.holdings
    if band == nil then return false end
    view.figuresTight = view.listTight()
    local size = faceSize(view.tileFace or "numLarge")
    if type(UI.CoinSize) == "function" then size = UI.CoinSize(size) end
    for i = 1, #HOLD.ORDER do
        local key = HOLD.ORDER[i]
        local cell = band.cells[key]
        if cell ~= nil then
            cell.unrecorded, cell.backCount, cell.backMoney = false, nil, nil
            local copper, sub = nil, nil
            if model ~= nil and key == "invested" then
                if model.counted > 0 then copper = model.invested end
                if model.leftOut > 0 then
                    sub = TEXT.holdLeftOutText(model)
                elseif model.uncosted > 0 then
                    sub = TEXT.holdUncostedText(model.uncosted)
                end
            elseif model ~= nil and key == "worth" then
                if model.counted > 0 then copper = model.worth end
                if model.oldest ~= nil then sub = TEXT.holdOldestText(model.oldest) end
            elseif model ~= nil and model.sales > 0 then
                -- No sale booked against a purchase on record: the dash, never a zero.
                copper, sub = model.realised, SUB_TEXT.sales(model.sales)
            end
            if copper == nil then
                put(cell.value, "SetResolver", TEXT.unrecordedText)
            else
                writeMoney(cell.value, copper, size, key == "realised")
            end
            if sub ~= nil then put(cell.sub, "SetUntrusted", sub) else clear(cell.sub) end
        end
    end
    return true
end

local function paintSummary()
    local band = view.summary
    if band == nil then return false end
    if view.holdShown then return view.paintHoldStrip() end
    view.figuresTight = view.listTight()
    local figures = view.figures or {}
    local seen = view.classesSeen or {}
    -- A figure the rows moved is never the dash: a cancel that cost nothing books the deposit
    -- it gave back with no fee beside it.
    local feesSeen = seen.fees or (tonumber(figures.fees) or 0) ~= 0
    local anySeen = seen.sales or seen.purchases or feesSeen or seen.mailed
    local stored = (view.storedRows or 0) > 0
    local counts = classCounts(view.rangeRows or {})
    -- The table's own coin at either face (UI.CoinSize).
    local size = faceSize(view.tileFace or "numLarge")
    if type(UI.CoinSize) == "function" then size = UI.CoinSize(size) end
    for i = 1, #SUMMARY_ORDER do
        local key = SUMMARY_ORDER[i]
        local cell = band.cells[key]
        if cell ~= nil then
            local copper = figures[key]
            -- Net is recorded once any class it is made of is, gold mailed away
            -- included, which has no tile of its own.
            local unrecorded = not view.unreadable
                and ((key == "net" and not anySeen)
                    or (key ~= "net" and not (key == "fees" and feesSeen or seen[key])))
            cell.unrecorded = unrecorded
            cell.backCount, cell.backMoney = nil, nil
            if unrecorded then
                put(cell.value, "SetResolver", TEXT.unrecordedText)
                -- The store holds rows and none of this class: the tile says so, and
                -- its hover names what records it. An empty store's list says that
                -- once for every class.
                if stored and key ~= "net" then
                    put(cell.sub, "SetResolver", TEXT.notRecordedText)
                else
                    clear(cell.sub)
                end
            elseif type(copper) == "number" then
                -- Fees net of refunds can come out ahead: that figure is money in, signed
                -- as the Dashboard signs it, while a cost stays the bare figure.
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
                    -- Our own count and our own coin text: the trusted write, folded
                    -- at the tile's width by the layout (`fitFeesBack`).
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
        -- The panel collapses with the drill-down, and it is CLEARED on the way
        -- down so it can never come back up still naming the last item.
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
    -- Named, never the store's own key: an item filed by id is keyed "i:<id>".
    local id = type(itemKey) == "string" and tonumber(itemKey:match("^i:(%d+)$")) or nil
    put(panel.name, "SetUntrusted", id and itemText(id, nil) or itemKey)
    -- The item's own icon beside its name: an icon, not a price. Shown only where the
    -- client drew one: an item it cannot load yet leaves no empty slot before its
    -- name, which then starts on the panel's own edge like the lines under it.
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
                -- No auction sale in the range: said in words, in the panel's prose
                -- face and the low register, never a blank and never in the number face.
                clear(row.value)
                put(panel.noSales, "SetResolver",
                    figures.vendorSold and TEXT.vendorOnlyText or TEXT.noSalesText)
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
            -- SIGNED, the shape the tiles use: `LedgerSummary` orders this panel by
            -- |net|, so the biggest loss-maker sits at the top, and its minus is what
            -- tells it from the biggest earner.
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

-- The figures over the list, painted again in its money form (`view.followNetForm`).
function view.paintFigures()
    paintSummary()
    paintItemPanel()
    paintCharacterPanel()
end

-- The line under the list: how to open the breakdown, while a row is on screen to click.
-- Drilled, it says nothing: the filter chip above is the way out. Counted over the rows
-- the list SHOWS (a search may have narrowed them to none).
local function paintHint()
    local hint = view.hint
    if hint == nil then return false end
    if view.holdShown then
        -- Held counts stand on the last bank reading: before any, the bank counts nothing.
        local model = view.holdings
        view.hintRows = nil
        if model ~= nil and not model.bankRead then
            put(hint, "SetResolver", TEXT.holdBankText)
        else
            clear(hint)
        end
        return true
    end
    local rows = view.provider ~= nil and view.provider:count() or 0
    view.hintRows = rows > 0
    if drilledItem() == nil and rows > 0 then
        put(hint, "SetResolver", TEXT.breakdownHintText)
    else
        clear(hint)
    end
    return true
end

-- The line over the tiles: whose record, or, while one item is drilled, that the tiles
-- still total every item. A file holding another character's rows says so drilled too:
-- the tiles' totals take those rows in.
function view.paintScope()
    local header = view.header
    if header == nil then return end
    local resolver = view.mixed and TEXT.scopeSharedText
        or (drilledItem() ~= nil and TEXT.drilledScopeText or TEXT.scopeText)
    if view.scopeResolver == resolver then return end
    view.scopeResolver = resolver
    call(header, "SetHint", resolver)
end

-- ── The full local store's clear press ──────────────────────────────────────
--
-- Offered only in the full-store banner. Two presses (Vendor history's rule): the first
-- arms with the count on screen, the second clears exactly the rows that count named; a
-- range change or the section hiding stands it down. The second press counts only after
-- "Press again" has stood a moment and not for long (a double-click is one intent).
-- Armed, it is the DANGER press in the same place (`clearRow.confirm`).
local CLEAR_CONFIRM_MIN_SECONDS = 0.4
local CLEAR_CONFIRM_MAX_SECONDS = 10
local CLEAR_MIN_WIDTH = 150
local CLEAR_MAX_WIDTH = 340
local CLEAR_PAD = 12

-- The client's frame clock, or nil where it has none.
local function frameNow()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" and value == value then return value end
    return nil
end

-- The local midnight that starts the day `at` falls on, by the client's own date(); `at`
-- itself where the client cannot say.
local function dayStart(at)
    local fn = _G.date
    if type(at) ~= "number" or type(fn) ~= "function" then return at end
    local start, day = at, nil
    -- A second pass lands on midnight on the day the clocks fall back, where the time of
    -- day runs an hour behind the time elapsed.
    for _ = 1, 2 do
        local ok, wall = pcall(fn, "*t", start)
        if not ok or type(wall) ~= "table" then return start end
        if day ~= nil and wall.day ~= day then return start end
        day = wall.day
        local into = (tonumber(wall.hour) or 0) * 3600 + (tonumber(wall.min) or 0) * 60
            + (tonumber(wall.sec) or 0)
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

-- The press's words, which may carry a count: a resolver through the button's own
-- `SetWords` (UI/Widgets.lua), so they reach the screen through the one text sink and
-- are resolved again on every Refresh, and the press sized to them.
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

-- Whether the press is offered: the local store in use, a store that has refused a row or is
-- past its warning share, and a row to clear.
local function clearOffered(state)
    if type(state) ~= "table" or not state.localOnly then return false end
    if (tonumber(state.localRefused) or 0) <= 0 and state.localNearFull ~= true then
        return false
    end
    return localClearCount(nil) > 0
end

-- Which of the two presses stands: the offer, or the armed danger press. "Show them"
-- stands beside the offer while it has rows from before a range to show.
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
    -- From the start of the range's first day, the day the caption names: every row dated
    -- on it is kept, a few unlisted hours included, which is the safe side of a delete.
    -- While "Show them" lists every row, the scope is still the day it offered.
    local before = view.showBefore
    if before == nil and view.since ~= nil then before = dayStart(view.since) end
    local count = localClearCount(before)
    -- The range's first day, in the player's language: the rows the press clears are
    -- the ones from before it.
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

-- The press, stood down: an armed clear that outlived its moment would wipe the history on
-- a stray press later.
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
    -- Every press counts the scope's rows afresh: the press clears exactly the rows
    -- its caption counted, or it clears nothing.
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
        -- The rows are renumbered, so the drill and its highlight are let go rather
        -- than followed to whichever row takes their place.
        if view.provider ~= nil then view.provider:SetItem(nil) end
        BBB:RefreshLedgerView()
    else
        -- The first press, a press long after the arming, or a count that moved since
        -- the arming (the new count is said, and a further press is needed).
        view.clearArmed, view.clearArmedAt, view.clearArmedCount = true, now, count
        UI.ExpireConfirmation(view, CLEAR_CONFIRM_MAX_SECONDS, disarmClear)
        local row = view.clearRow
        local date = scope.before ~= nil and (scope.date or "?") or nil
        countedCaption(row.confirm, function() return TEXT.clearAgainText(count, date) end)
        showArmed(row, true)
        if layoutSection ~= nil then layoutSection() end
    end
end

-- The banner over the summary while a full local store refuses rows (rule 4), or once it
-- is past its warning share: the warning glyph, the sentence, and the press that makes
-- room. A full store never removes a row to make room.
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

-- A count the footer prints through `%d`: nil, NaN, a negative, a non-finite or one past
-- the client's 32-bit cast is refused as 0 (the cast of those is ISA-dependent).
local function counted(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n >= 2 ^ 31 then return 0 end
    return math.floor(n)
end

local function paintFooter()
    local footer = view.footer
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
        -- A full local store is the banner's news, not a footer line.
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
        -- Kept on this computer, as the line above says, with no lane to name.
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

-- The range chips: the group's own selection, quietly.
local function paintChips()
    local chips = view.chips
    if chips == nil then return false end
    -- The Holdings and Profit chips and the ranges read as one choice: one stands chosen.
    call(chips, "Select", (not view.holdShown and not view.profitShown) and view.range or nil, true)
    call(view.holdChips, "Select", view.holdShown and HOLD.ID or nil, true)
    call(view.profitChips, "Select", view.profitShown and "profit" or nil, true)
    return true
end

-- The name a drilled item reads by, sanitized for a caption it is composed into.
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

local function paintMeta()
    local header = view.header
    if header == nil then return false end
    if view.profitShown then
        local ok, said = call(view.profitPane, "MetaText")
        said = ok and type(said) == "string" and said or nil
        header:SetMeta(said and function() return said end or nil)
        return true
    end
    if view.holdShown then
        local held = view.holdRows and #view.holdRows or 0
        header:SetMeta(function() return TEXT.metaText(TEXT.holdingsText(), held) end)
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
        -- A search counts the rows it leaves of the range's, the drilled meta's form.
        header:SetMeta(function() return TEXT.metaDrilledText(rangeLabel, shown, total) end)
    else
        header:SetMeta(function() return TEXT.metaText(rangeLabel, total) end)
    end
    return true
end

-- The drill-in's filter chip, on the header's second row while one item is drilled.
local function paintFilter()
    local header, chip = view.header, view.filterChip
    if header == nil or chip == nil then return false end
    local name = drilledName()
    if name == nil then
        call(chip, "Hide")
        call(header, "Mount", "actions", nil)
        return true
    end
    call(chip, "SetWords", function() return TEXT.filterChipText(name) end)
    call(chip, "Show")
    return true
end

-- ── The layout (spec 2026-09-22 section 3.11) ───────────────────────────────
--
-- One pass after every paint and on every size change: set the widths the measurement
-- depends on, measure, and let the stack place the bands. No widget and no table built in
-- a loop; a region already in place is not re-anchored.

-- Under this many units of content the section is compact: the search box shrinks and
-- the breakdown's two panels stack (spec section 3's mode rule).
local COMPACT_BELOW = 600
local SEARCH_WIDTH, SEARCH_WIDTH_COMPACT, SEARCH_WIDTH_MIN = 160, 120, 90
local CHARACTER_PANEL_MIN = 220
-- The narrowest the filter chip is drawn before it gives way: a close mark and a few
-- letters of the name.
local FILTER_CHIP_MIN = 72
-- The breakdown's side-by-side fallback where the client has not said how wide the
-- section is: the default well less the scrollbar band the stack takes while it
-- scrolls, the narrower of the two widths it can have.
local FALLBACK_WIDTH = 676
-- The list's floor: its head and five rows, or the rows the range holds where it holds
-- fewer (a floor of empty rows would push the footer out of a short window), and never
-- less than its own empty view needs to say which emptiness it is while it shows no row
-- (UI.StateView: a title row, two sentences and, for a search or a range that holds
-- nothing, the press that answers it — 116 units with its insets at the shipped face, in
-- a list whose head row the view replaces).
local LIST_FLOOR_ROWS = 5
local LIST_FLOOR_BODY = 96

local function listFloor()
    local rowH = themeRow(nil, 20)
    local held = view.rangeRows ~= nil and #view.rangeRows or 0
    local shown = view.provider ~= nil and view.provider:count() or 0
    if view.holdShown then
        held = view.holdRows ~= nil and #view.holdRows or 0
        shown = view.holdProvider ~= nil and view.holdProvider:count() or 0
    end
    local rows
    if shown > 0 and held < LIST_FLOOR_ROWS then
        rows = rowH * held
    else
        rows = rowH * LIST_FLOOR_ROWS
        if rows < LIST_FLOOR_BODY then rows = LIST_FLOOR_BODY end
    end
    return themeRow("header", 22) + rows
end

-- A compact section cuts the Type column to its widest first word before Gross drops for
-- it; a wider one keeps every word whole. Answers whether the floor moved, the cue to
-- hand the list its provider again.
local function fitKindColumn(width)
    local column = view.kindColumn
    if column == nil then return false end
    local floor = nil
    if width ~= nil and width < COMPACT_BELOW then floor = view.kindFloor end
    if column.minWidth == floor then return false end
    column.minWidth = floor
    return true
end

-- The heads' hovers, attached once the first provider has built the heads (the set never
-- changes, so neither do the pooled buttons): the Gross head says why a listing's Gross
-- reads low (rule 2), and the Net head, while the width has no room for Gross, that each
-- row's hover carries it.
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

-- The list handed its provider again (the columns' geometry moved), with the provider's
-- search hook stood down: the list re-applies the search to a provider it is handed.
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

-- The band the stack holds beside its canvas this pass: the scrollbar's width while the
-- section scrolls, nothing while it fits (`scrollBand = "auto"`). A kit too old to say
-- keeps the band always.
local function bandInHand()
    local stack = view.stack
    if stack ~= nil and type(stack.ScrollBand) == "function" then
        local ok, band = pcall(stack.ScrollBand, stack)
        if ok and type(band) == "number" then return band end
    end
    return scrollbarWidth()
end

-- The width the bands are laid out at: the stack's own width less the band in hand.
-- nil where the client has not laid the section out yet.
local function contentWidth()
    local stack = view.stack
    if stack == nil or type(stack.Width) ~= "function" then return nil end
    local ok, width = pcall(stack.Width, stack)
    width = ok and measured(width) or nil
    if width == nil then return nil end
    return width - bandInHand()
end

-- The header's right edge is the bands' right edge: it stands outside the scroll, so
-- it is told where the canvas ends, and moves with the band.
local function placeHeaderEdge(band)
    local header, container = view.header, view.container
    if header == nil or container == nil or header._ledgerBand == band then return end
    header._ledgerBand = band
    call(header, "ClearAllPoints")
    call(header, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
    call(header, "SetPoint", "TOPRIGHT", container, "TOPRIGHT", -band, 0)
end

-- The header's second row as the chips take it: the ranges, and the Holdings chip beside
-- them where it is offered.
function view.tabsWidth()
    local width = view.chips and view.chips:Width() or 0
    if view.holdChips ~= nil then width = width + themeSpace("md", 8) + view.holdChips:Width() end
    if view.profitChips ~= nil then
        width = width + themeSpace("md", 8) + view.profitChips:Width()
    end
    return width
end

-- The header: the search box's width for the well, the scope line folded at the
-- band's width, and the filter chip on row 2 as wide as its words and what the range
-- chips leave it.
local function layoutHeader(width)
    local header = view.header
    if header == nil then return end
    local search = view.list and view.list.search or nil
    if search ~= nil then
        local wanted = (width ~= nil and width < COMPACT_BELOW) and SEARCH_WIDTH_COMPACT
            or SEARCH_WIDTH
        if wanted < SEARCH_WIDTH_MIN then wanted = SEARCH_WIDTH_MIN end
        if header._ledgerSearchWidth ~= wanted then
            header._ledgerSearchWidth = wanted
            call(header, "Mount", "search", search, wanted)
        end
    end
    if width ~= nil then call(header, "SetTextWidth", width) end
    local tabs = view.tabsWidth()
    if (view.holdChips ~= nil or view.profitChips ~= nil) and header._ledgerTabsWidth ~= tabs then
        header._ledgerTabsWidth = tabs
        call(header, "Mount", "tabs", view.chips, tabs)
    end
    local chip = view.filterChip
    if chip ~= nil and drilledItem() ~= nil then
        local ok, fit = call(chip, "FitWidth")
        fit = ok and tonumber(fit) or 120
        local room = (width or FALLBACK_WIDTH) - tabs - themeSpace("md", 8)
        if fit > room then fit = math.floor(room) end
        if fit < FILTER_CHIP_MIN then
            call(chip, "Hide")
            call(header, "Mount", "actions", nil)
        else
            call(chip, "SetWidth", fit)
            call(header, "Mount", "actions", chip, fit)
        end
    end
    call(header, "Layout")
end

-- The summary band: four tiles across where every figure fits its tile at the large
-- face, two by two where one would not (full precision, never shortened: decision 4).
-- Each tile is a caption, the figure and a sub-line, and the band is as tall as its
-- rows of tiles.
local TILE_PAD = 8

-- The Fees tile's deposits line, on one line where the tile holds it and folded BEFORE
-- its amount where it does not: a fold the client chose could fall between the coins.
local function fitFeesBack(cell, inner)
    if cell.backMoney == nil then return end
    writeText(cell.sub, TEXT.feesBackText(cell.backCount, cell.backMoney))
    if textWidth(cell.sub) > inner then
        writeText(cell.sub, TEXT.feesBackText(cell.backCount, "\n" .. cell.backMoney))
    end
end

-- One tile at `w`, its figure under a caption row `captionH` tall: every tile in a
-- row shares that row's tallest caption, so the figures stand on one line even where
-- a translation folds one caption to two.
local function layoutTile(cell, x, y, w, captionH)
    local tile = cell.tile
    local pad = TILE_PAD
    local inner = w - 2 * pad
    setWidth(tile, w)
    place(tile, "TOPLEFT", view.summary, x, y)
    setWidth(cell.name, inner)
    place(cell.name, "TOPLEFT", tile, pad, pad)
    local yy = pad + captionH + themeSpace("xs", 2)
    -- Half the right padding too: the room the scrollbar's band takes from a tile
    -- whose figure was fitted without it (layoutSummary).
    setWidth(cell.value, inner + math.floor(pad / 2))
    place(cell.value, "TOPLEFT", tile, pad, yy)
    local figureH = (faceSize(view.tileFace or "numLarge") or 18) + 2
    yy = yy + textHeight(cell.value, figureH) + themeSpace("xs", 2)
    setWidth(cell.sub, inner)
    fitFeesBack(cell, inner)
    place(cell.sub, "TOPLEFT", tile, pad, yy)
    return yy, inner
end

-- The face the tiles' figures wear: the large number face where four fit across, the
-- table's own face where only that keeps them on one row. The figures' coins are one
-- size at both, so a switch re-dresses the figures and writes nothing.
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

-- The tiles the band shows: the trade figures, or the Holdings strip while it shows.
function view.tileKeys()
    return view.holdShown and HOLD.ORDER or SUMMARY_ORDER
end

local function widestFigure(band)
    local need = 0
    local keys = view.tileKeys()
    for i = 1, #keys do
        local cell = band.cells[keys[i]]
        if cell ~= nil then
            local v = math.ceil(textWidth(cell.value))
            if v > need then need = v end
        end
    end
    return need
end

-- The widest figure dressed in `face`, measured in it and kept until a figure or a
-- face's size changes: the coins do not shrink with the digits, so one face's width
-- never scales to the other's.
local function figureNeed(band, face)
    local needs = view.tileNeeds
    if needs == nil then
        needs = { texts = {} }
        view.tileNeeds = needs
    end
    local large, small = faceSize("numLarge") or 18, faceSize("num") or 12
    local same = needs.large == large and needs.small == small and needs.keys == view.tileKeys()
    needs.keys = view.tileKeys()
    for i = 1, #needs.keys do
        local cell = band.cells[needs.keys[i]]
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
    local keys = view.tileKeys()
    -- The tiles of the other view stand down (cleared where they held a figure, view.showHold).
    if band.cells.invested ~= nil then
        for key, cell in pairs(band.cells) do
            call(cell.tile, (HOLD.SET[key] == true) == (view.holdShown == true) and "Show" or "Hide")
        end
    end
    -- Four across at the large face; four across at the table face where only that
    -- fits; two by two where neither does. Never a figure cut or shortened. Asked at
    -- the section's width without the scrollbar's band, so the band coming or going
    -- never re-flows the tiles (two rows of them would keep a page scrolling that four
    -- across lets fit); beside the band a figure stands into its tile's padding
    -- (layoutTile).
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
    -- The last column takes the division's remainder, so the band reaches the edge.
    local lastW = w - (across - 1) * (cellW + gap)
    local function widthAt(i) return ((i - 1) % across == across - 1) and lastW or cellW end
    -- Every tile in a row is as tall as the row's tallest: the captions and the
    -- sub-lines differ. The captions fold at the tile's width before they measure.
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
    -- Placed again once the row's height is known; the pass builds no table.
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

-- The full-store banner: the glyph, the sentence and the presses beside it, or under
-- it where the band is too narrow for both.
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
    -- The sentence's height with `right` units of the banner beside it. The block is
    -- anchored there first: its text spans the block's edges, so it folds at the block's
    -- anchored width, and a height read before the block moved is the last width's.
    local function textHeightAt(right)
        placeSpan(banner.text, banner, banner.text._ledgerY or pad, textLeft, right)
        put(banner.text, "SetTextWidth", w - textLeft - right)
        local okH, contentH = call(banner.text, "ContentHeight")
        local okT, cut = call(banner.text, "IsTruncated")
        return (okH and tonumber(contentH)) or textHeight(banner.text, 16), okT and cut == true
    end
    -- The presses beside the sentence on one line, stacked beside it, or under it: the
    -- arrangement that keeps the sentence whole in the least height, the first of equals.
    -- Every arrangement reads "Show them" first and the clear press, which deletes, last.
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
    -- Side by side, the shorter of the sentence and the press is centred on the
    -- taller, so a one-line sentence reads level with the press beside it.
    local textTop, rowTop = pad, pad
    if pressW > 0 and side then
        if textH < rowH then
            textTop = pad + math.floor((rowH - textH) / 2)
        else
            rowTop = pad + math.floor((textH - rowH) / 2)
        end
    end
    -- The glyph rides the sentence's first line, centred on it.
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

-- One money value column inside a panel: the measured worst case, never more than
-- half the panel, so the field names always keep the other half.
local function valueColumn(inner)
    local width = UI.MONEY_COLUMN_FLOOR or 96
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, value = pcall(UI.MoneyColumnWidth)
        if ok and type(value) == "number" and value > 0 then width = value end
    end
    -- A signed figure carries one more glyph than the column's worst case.
    width = width + 8
    local half = math.floor(inner / 2)
    if width > half then width = half end
    return width
end

-- The per-item panel, laid out from what it is showing: the item's icon with its name and
-- the range beside it on two lines, then its fields. Returns its height.
local ITEM_ICON = tonumber(UI.ITEM_CELL_LARGE) or 32

local function layoutItemPanel(panel, width)
    local pad, sm = themeSpace("md", 8), themeSpace("sm", 4)
    local inner = width - 2 * pad
    local okIcon, iconVisible = call(panel.icon, "IsShown")
    local iconShown = okIcon and iconVisible == true
    local headX = pad + (iconShown and (ITEM_ICON + sm) or 0)
    local room = inner - (headX - pad)
    -- The name's box is its words, up to the room a long one wraps in: what answers for
    -- the name (nameHover) stands over them and never over the blank beside them.
    -- A client with no unbounded measure answers a string's width cut to its box.
    if type(panel.name) == "table" and type(panel.name.GetUnboundedStringWidth) ~= "function" then
        setWidth(panel.name, room)
    end
    local nameW = math.max(1, math.min(math.ceil(textWidth(panel.name)) + 2, room))
    setWidth(panel.name, nameW)
    setWidth(panel.title, room)
    -- The range line a hair under the name, so its ascenders never meet the name's
    -- descenders.
    local nameH = textHeight(panel.name, 0) + themeSpace("xs", 2)
    local headH = nameH + textHeight(panel.title, 14)
    -- The two lines stand on the icon's middle.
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

-- The fields as two grids at the Market band's pitch: the money the item moved, each
-- figure right after the widest of the grid's names (the no-sales words where its average
-- would be), and its counts, beside the money where the panel holds both across, else
-- under it. Answers the foot of the lower grid.
function view.layItemGrids(panel, width, top, valueW)
    -- Rows at the pitch alone: the pitch already stands the words in air.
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
    -- Beside: from the panel's middle where both halves hold their grid, else right after
    -- the money; under it where the two do not fit across.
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
    -- The money's rows first and the counts' beside them; where the two do not fit across,
    -- the counts lead and the money follows under them, so the fields read in their order.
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

-- The per-character panel, the same way: name, the signed figure.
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

-- The breakdown: DOWN unless an item is drilled, side by side where the section is
-- wide enough and stacked where it is not.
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
    -- The store is this character's own, so the per-character panel only ever has
    -- something to add where rotation leftovers name a second character: with one
    -- name it repeats the Net tile, and the item's panel takes the whole width.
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

-- A stack of text blocks (the footer): every block that carries text, top to bottom,
-- each as wide as the section, with a hairline of leading between two sentences — a
-- block is exactly as tall as its own text, so blocks stacked edge to edge read as
-- one run-on paragraph.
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

-- One layout per frame however many size notices arrive, through a closure hoisted
-- once for the file. A client with no timer lays out in the call.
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

-- A search moves the meta (it counts the rows the list shows) and the line under the list
-- when it empties the list or brings a row back (paintHint), whose height the list's
-- slot gives or takes: one layout on the next frame, since a layout hands the list its
-- size and this runs inside the list's own filter call. A refresh paints all of it
-- itself, so it is left alone while one runs.
view.onSearched = function()
    if view.refreshing or view.hint == nil or view.provider == nil then return end
    paintMeta()
    if view.hintRows ~= (view.provider:count() > 0) then paintHint() end
    scheduleLayout()
end

layoutSection = function()
    local stack = view.stack
    if view.container == nil or stack == nil then return false end
    -- The Profit view lays itself out; the header's edge follows its scrollbar's band.
    if view.profitShown and view.profitPane ~= nil then
        local pane = view.profitPane
        local ok, band = call(pane.stack, "ScrollBand")
        placeHeaderEdge(ok and tonumber(band) or 0)
        local okW, width = call(pane, "GetWidth")
        width = okW and measured(width) or nil
        layoutHeader(width and width - ((ok and tonumber(band)) or 0) or nil)
        pane:Layout()
        return true
    end
    local list = view.holdShown and view.holdList or view.list
    local held = view.compactWell
    if held then
        local _, full = call(stack, "Width")
        if held.list ~= list or held.width ~= full or held.height ~= measuredHeight(view.container) then
            view.compactWell = nil
            call(held.list, "HoldMoneyTight", false)
        end
    end
    -- TWICE AT MOST. The bands are laid out at the width beside the band in hand, and
    -- the reflow is what takes the band or gives it back (`scrollBand = "auto"`): a
    -- pass whose reflow moved it lays the header and every band out again at the new
    -- width. The band's own hysteresis (UI.Stack) keeps the second reflow from moving
    -- it back, and the stack's notice for that move is this pass's own (`layingOut`).
    local width = nil
    view.layingOut = true
    for _ = 1, 2 do
        local band = bandInHand()
        placeHeaderEdge(band)
        width = contentWidth()
        layoutHeader(width)
        if width ~= nil then put(view.hint, "SetTextWidth", width) end
        layoutBanner(width)
        layoutSummary(width)
        layoutLines(view.footer, width)
        layoutBreakdown(width)
        view.listSpec.min = listFloor()
        pcall(stack.Reflow, stack)
        if bandInHand() == band then break end
    end
    view.layingOut = nil
    if fitKindColumn(width) then handProvider() end

    -- THE LIST TAKES ITS SLOT'S SIZE NOW, rather than on the turn its own size
    -- script gets to: a paint that reads its rows straight after this pass sees
    -- them at the size they are drawn at.
    local slotH = measuredHeight(view.listSlot)
    if view.list ~= nil and slotH ~= nil then
        pcall(view.list.SetListSize, view.list, width, slotH)
    end
    if view.holdList ~= nil and slotH ~= nil then
        pcall(view.holdList.SetListSize, view.holdList, width, slotH)
    end
    -- A second form change means the scrollbar and the tile height disagree.
    -- Hold the whole pane compact at this size and fit it once in that form.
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

-- The highlight marks a row by ORDINAL, so after a refill a highlight whose row no
-- longer belongs to the drilled item goes; the drill (keyed by the item) stays.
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

-- The drill's own paints, after the item or its rows moved.
local function paintDrill()
    paintItemPanel()
    paintHint()
    view.paintScope()
    paintMeta()
    paintFilter()
end

-- THE SIDEBAR'S MARK beside the section's name (`entry.badge`, at the foot of this
-- file), read again. It reads the store, not this section's last paint, so a repaint
-- moves it and so does a notice that finds the section out of sight. Only while the
-- window is on screen: its OnShow reads every mark again, and a mark costs a read of
-- the store's state.
local function refreshNavMark()
    if type(UI.RefreshSectionBadge) ~= "function" or type(UI.WindowFrame) ~= "function" then
        return false
    end
    local ok, shown = call(UI.WindowFrame(), "IsVisible")
    if not ok or shown ~= true then return false end
    return (pcall(UI.RefreshSectionBadge, SECTION_ID))
end

-- The clock a paint reads: the server's now, the range's start against it, and the key a
-- date's spelling stands on (today's date and the clock form), with whether the client
-- could date at all.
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

-- The store's change mark (Ledger.lua `BBB:LedgerRevision`), or nil where it cannot say.
function view.revision()
    if type(BBB.LedgerRevision) ~= "function" then return nil end
    local ok, mark = pcall(BBB.LedgerRevision, BBB)
    if ok and type(mark) == "number" then return mark end
    return nil
end

-- The rows newest first. The store hands them back in arrival order, which is time order
-- save for a row booked late at its own moment (a mail rebuilt from the history, a held
-- invoice): only then are they ordered, by time, arrival breaking a tie.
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

--- Repaint the whole section from the store as it reads now: ONE walk per paint,
--- `BBB:LedgerSummary`'s (the store keeps each row's record), serving the summary, the
--- breakdowns, the tiles and the provider. The RANGE is the store's to apply; `classes`
--- is not ranged: "has this client ever recorded a purchase" is about the client.
function BBB:RefreshLedgerView()
    if view.container == nil then return false end
    view.state = ledgerState()
    if view.profitShown then
        if view.buildProfit() ~= nil then return view.refreshProfit() end
        view.profitShown = false
    end
    view.showProfit(false)
    if view.holdShown then
        if view.buildHold() ~= nil then return view.refreshHold() end
        view.holdShown = false
    end
    view.showHold(false)

    view.painted = nil
    local now, since, stampKey, dated = view.clock(view.range)

    view.since = since
    local summary = ledgerSummary({ since = since })
    -- A summary of nil is a record the addon could not read, and the list's empty view
    -- and the tiles must say that rather than "nothing has been recorded" — the rule
    -- the Dashboard's blocks follow over the same store.
    view.unreadable = summary == nil
    view.totals = summary
    view.figures = summary
    view.classesSeen = (summary and summary.classes) or {}
    view.storedRows = (summary and summary.storedRows) or 0

    -- The kit's stamp for an instant moves only with today's date and the clock form, so
    -- the last paint's stamps (`whenText`) stand while both do. A date is spelled when a
    -- bind or a hover first asks for it, against this fill's clock (`view.fillNow`), so a
    -- repaint formats only the instants it shows that it has not drawn before.
    if view.stampKey ~= stampKey then view.stamps, view.stampKey = {}, stampKey end
    view.fillNow = now

    -- NEWEST FIRST, which is the column's own default order: the store hands rows
    -- back oldest first, so the walk runs backwards and the provider inherits the
    -- order rather than sorting for it.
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

    -- The Type column follows the kinds the range holds, the Character column the names
    -- it holds while it is kept, and the Date column the clock the player switched to
    -- since it was measured.
    local kinds = kindsOf(ranged)
    local remeasured = false
    if kinds ~= nil and not sameKinds(kinds, view.measuredKinds) then
        remeasured = measureColumns(kinds)
    elseif namesMoved or clockForm() ~= view.measuredClock then
        remeasured = measureColumns(view.measuredKinds)
    end

    if view.provider ~= nil then
        -- The provider's search hook stands down while the refresh paints (the list
        -- re-applies the search to a provider it is handed); a raise still leaves.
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
    -- What this paint stood on that no notice reaches, for the next showing (`view.fresh`).
    local faults = {}
    for i = 1, #FAULT_ORDER do faults[i] = faultCount(FAULT_ORDER[i], view.state) end
    view.painted = { revision = view.revision(), range = view.range,
        showBefore = view.showBefore, item = view.provider and view.provider.item or nil,
        stampKey = stampKey, dated = dated, since = since, oldest = oldest, faults = faults }
    view.dirty = false
    -- The sidebar's mark follows the reading just painted: a clear that made room,
    -- or a row the full store refused while the player watched, moves it now rather
    -- than on the next section switch.
    refreshNavMark()
    return remeasured or true
end

-- Whether the paint on screen still stands: no notice marked it, the store's mark has not
-- moved, the range and the day it was drawn under are the same, no row it lists has fallen
-- out of the range's start, and the store's state, the mail faults and the consent read the
-- same. A client that cannot date never reuses a paint: its dates are ages.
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

-- Drop the drill-down AND the highlight that opened it: the drill is keyed by the
-- item, the highlight by an ordinal, and one without the other is a panel naming an
-- item no row is marked for.
local function dropDrill()
    if view.provider ~= nil then view.provider:SetItem(nil) end
    local list = view.list
    if list ~= nil then
        view.reconciling = true
        pcall(list.SetSelection, list, {})
        view.reconciling = false
    end
end

-- Whether the Holdings view is offered here: LedgerHoldings.lua loaded and switched on.
function view.holdingsOn()
    return type(BBB.LedgerHoldings) == "function" and BBB.LEDGER_HOLDINGS_ENABLED ~= false
end

-- An item's words in the Holdings list: the client's for its id (its rows may name one
-- version), else the kept words, else "Item <id>".
function view.holdItemText(itemId, stored)
    if type(UI.ItemName) == "function" then
        view.itemArrived = view.itemArrived or function() BBB:NotifyLedgerView() end
        local ok, name = pcall(UI.ItemName, itemId, view.itemArrived)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return itemText(itemId, stored)
end

-- The Holdings view on screen, or put away. Put away, its rows and its strip are CLEARED,
-- not merely hidden: the price fence's frame walk reads a hidden region's text.
function view.showHold(on)
    local list = view.holdList
    on = on == true
    if list == nil or view.holdVisible == on then return end
    view.holdVisible = on
    local search = view.list and view.list.search or nil
    if on then
        call(view.list, "Hide")
        call(search, "Hide")
        call(list, "Show")
        return
    end
    view.holdings, view.holdRows = nil, nil
    if view.holdProvider ~= nil then
        view.holdProvider:Fill({})
        pcall(list.Refresh, list)
    end
    local band = view.summary
    for i = 1, #HOLD.ORDER do
        local cell = band and band.cells[HOLD.ORDER[i]] or nil
        if cell ~= nil then
            clear(cell.value)
            clear(cell.sub)
        end
    end
    call(list, "Hide")
    call(view.list, "Show")
    call(search, "Show")
end

-- The Holdings view, read again from LedgerHoldings.lua's model. Never a paint that stands
-- (`view.fresh`): the bags and the prices move without the store's mark moving.
function view.refreshHold()
    view.painted = nil
    local model = nil
    if type(BBB.LedgerHoldings) == "function" then
        local ok, answer = pcall(BBB.LedgerHoldings, BBB, view.holdList)
        if ok and type(answer) == "table" then model = answer end
    end
    dropDrill()
    view.holdings = model
    local rows = {}
    for i, row in ipairs(model and model.rows or {}) do
        local shown = {}
        for key, value in pairs(row) do shown[key] = value end
        shown.itemText = view.holdItemText(row.itemId, row.itemName)
        shown.quality = view.itemQuality(row.itemId)
        rows[i] = shown
    end
    view.holdRows = rows
    view.showHold(true)
    view.holdProvider:Fill(rows)
    pcall(view.holdList.SetProvider, view.holdList, view.holdProvider)
    paintChips()
    paintBanner()
    view.paintHoldStrip()
    paintHint()
    view.paintScope()
    paintMeta()
    paintFilter()
    paintFooter()
    paintClear()
    layoutSection()
    view.dirty = false
    refreshNavMark()
    return true
end

-- ── The Profit view (Retail and WoW Forever) ────────────────────────────────
--
-- UI/ViewProfit.lua's pane, shown in the section's place under the header while the Profit
-- chip stands chosen; never stored, so a reload opens the range the player chose.
function view.profitOn()
    return type(BBB.ProfitBuildPane) == "function" and type(UI.Profit) == "table"
        and type(BBB.LedgerProfit) == "function"
end

function view.buildProfit()
    if view.profitPane ~= nil then return view.profitPane end
    local container = view.container
    if container == nil or not view.profitOn() then return nil end
    local ok, pane = pcall(BBB.ProfitBuildPane, container)
    if not ok or type(pane) ~= "table" then return nil end
    local header = view.header
    call(pane, "ClearAllPoints")
    call(pane, "SetPoint", "TOPLEFT", header or container, header and "BOTTOMLEFT" or "TOPLEFT",
        0, header and -themeSpace("md", 8) or 0)
    call(pane, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)
    view.profitPane, container.profitPane = pane, pane
    return pane
end

-- The Profit pane on screen in the section's place, or put away and CLEARED.
function view.showProfit(on)
    local pane = view.profitPane
    on = on == true
    if pane == nil or view.profitVisible == on then return end
    view.profitVisible = on
    local search = view.list and view.list.search or nil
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
    view.showHold(false)
    view.showProfit(true)
    pcall(view.profitPane.Refresh, view.profitPane)
    paintChips()
    paintMeta()
    paintFilter()
    layoutSection()
    view.dirty = false
    refreshNavMark()
    return true
end

--- Show the Profit view where it is offered, or with false the range the player chose. A
--- PLAYER press (the chip's), never stored.
function BBB:SetLedgerProfit(on)
    on = on == true
    if on and not view.profitOn() then return false end
    view.profitShown = on
    if on then view.holdShown = false end
    self:RefreshLedgerView()
    return true
end

--- The Profit view's period moved (UI/ViewProfit.lua): the header's meta follows it.
function BBB:NotifyLedgerProfitMeta()
    if view.profitShown then paintMeta() end
    return true
end

--- Switch the range chip. A PLAYER write, which is what makes the stored choice
--- worth keeping: nothing restores a range through here.
function BBB:SetLedgerRange(id)
    if RANGE_BY_ID[id] == nil then return false end
    view.holdShown = false
    view.profitShown = false
    view.range = id
    view.playerRange = nil
    storeRange(id)
    dropDrill()
    -- A new range is a new scope for the clear press, so an armed one stands down.
    view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
    view.showBefore = nil
    self:RefreshLedgerView()
    return true
end

-- "Show them": every row listed for this visit (never stored; `entry.deactivate` restores
-- the player's range), the clear still scoped to the day it offered.
local function showOlder()
    local scope = view.clearScope
    if scope == nil or scope.before == nil then return end
    view.playerRange = view.playerRange or view.range
    view.range = ALL_RANGE
    view.holdShown, view.profitShown = false, false
    dropDrill()
    view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
    view.showBefore = scope.before
    BBB:RefreshLedgerView()
end

--- Drill into one item, or out of it with nil.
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

--- A drill from a sibling surface (the Dashboard's trade rows): this section on one item,
--- reaching back at least `span` seconds (nil: everything kept). The range widens for this
--- visit only (never stored; `entry.deactivate` restores the player's) and the search the
--- drill overrides is cleared.
function BBB:DrillLedgerItem(itemKey, span)
    if view.provider == nil then return false end
    if view.holdShown or view.profitShown then
        view.holdShown, view.profitShown = false, false
        self:RefreshLedgerView()
    end
    local reach = tonumber(span)
    local current = RANGE_BY_ID[view.range] or RANGE_BY_ID[DEFAULT_RANGE]
    if current.seconds ~= nil and (reach == nil or current.seconds < reach) then
        for i = 1, #RANGES do
            local seconds = RANGES[i].seconds
            if seconds == nil or (reach ~= nil and seconds >= reach) then
                view.playerRange = view.playerRange or view.range
                view.range = RANGES[i].id
                break
            end
        end
        self:RefreshLedgerView()
    end
    call(view.list, "ClearSearch")
    return self:SetLedgerItem(itemKey)
end

--- Show the Holdings view where it is offered, or with false the range the player chose. A
--- PLAYER press (the chip's), never stored: a reload opens the range.
function BBB:SetLedgerHoldings(on)
    on = on == true
    if on and not view.holdingsOn() then return false end
    view.holdShown = on
    if on then view.profitShown = false end
    self:RefreshLedgerView()
    return true
end

-- A burst of admissions (a mailbox of invoices opened at once) is one repaint.
local NOTIFY_DEBOUNCE = 1
local notifyPending = false

local function shownNow()
    local ok, shown = call(view.container, "IsVisible")
    return ok and shown == true
end

--- The bags or the bank moved (LedgerHoldings.lua): a Holdings view is drawn again, through
--- the section's own notice.
function BBB:NotifyLedgerHoldings()
    if not view.holdShown then return false end
    return self:NotifyLedgerView()
end

--- A ledger row was admitted, the player's clear made room (Ledger.lua) or an item's name
--- arrived. A section on screen repaints on a short debounce; a hidden one repaints nothing
--- and is marked, so its next showing reads the store again. The sidebar's mark moves now
--- regardless: the Dashboard's To do card reads that same mark.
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
        if view.container ~= nil and shownNow() then BBB:RefreshLedgerView() end
    end)
    if not ok then
        notifyPending = false
        return self:RefreshLedgerView()
    end
    return true
end

-- ── Building the section ────────────────────────────────────────────────────

-- The range chips: one segmented control (UI.ChipGroup), on the header's second row.
local function buildChips(header)
    local specs = {}
    for i = 1, #RANGES do
        specs[i] = { id = RANGES[i].id, text = RANGES[i].text }
    end
    local chips = UI.ChipGroup(header.slots and header.slots.tabs or header, {
        chips = specs, selected = view.range,
        onSelect = function(id) BBB:SetLedgerRange(id) end,
    })
    if chips == nil then return nil end
    -- HANDLES on the group in the range order as well, so the derived frame walk and
    -- the suite reach each chip by range: the group's own handles count its members.
    for i = 1, #RANGES do chips["range" .. i] = chips.buttons[RANGES[i].id] end
    return chips
end

-- A tile: the caption, the figure in the large number face, the sub-line, on a
-- panel ground.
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
    -- A folded sub-line keeps a hairline between its lines: the prose face's old-style
    -- figures descend into the line under them.
    call(cell.sub, "SetSpacing", themeSpace("xs", 2))
    -- HANDLES on the tile, so the frame walk names each region ("tile2.value").
    tile.name, tile.value, tile.sub = cell.name, cell.value, cell.sub
    -- The hover: the class's own sentence while no row has ever carried it (rule 3),
    -- and on the Net tile the class nothing records.
    if type(UI.AttachTooltip) == "function" then
        call(tile, "EnableMouse", true)
        local resolver = key == "net" and CLASS_TEXT.returns or CLASS_TEXT[key]
        pcall(UI.AttachTooltip, tile, {
            captionFn = SUMMARY_TEXT[key],
            bodyFn = function()
                if HOLD.SET[key] then return view.holdTileTip(key) end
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
    -- The stack tells a block its width before it measures it, its trial without the
    -- scrollbar's band included: laid out there, the tiles measure as they would stand, so
    -- a sub-line that folds only beside the scrollbar does not keep the scrollbar.
    function band:SetTextWidth(width) layoutSummary(width) end
    return band
end

-- A Holdings tile's hover: what its figure leaves out, where its face does not already say it.
function view.holdTileTip(key)
    local model = view.holdings
    if model == nil then return nil end
    if key == "invested" and model.leftOut > 0 and model.uncosted > 0 then
        return TEXT.holdUncostedText(model.uncosted)
    end
    if key == "realised" and model.unmatched > 0 then return TEXT.holdUnmatchedText() end
    return nil
end

-- The Holdings view's own list and strip, built the first time the view is chosen: in the
-- trade list's slot, which the two take turns in, and three tiles in the summary band.
function view.buildHold()
    if view.holdList ~= nil then return view.holdList end
    local slot = view.listSlot
    if slot == nil or not view.holdingsOn() then return nil end
    view.measureHold()
    view.holdProvider = view.makeHoldProvider()
    local list = UI.List(slot, {
        height = listFloor(), stateFill = true,
        emptyState = { titleResolver = TEXT.holdEmptyTitle, becauseResolver = TEXT.holdEmptyText },
        point = { { "TOPLEFT", slot, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", slot, "BOTTOMRIGHT", 0, 0 } },
    })
    if list == nil then return nil end
    view.holdList, view.container.holdList = list, list
    view.holdVisible = nil
    call(list, "Hide")
    local band = view.summary
    if band ~= nil then
        for i = 1, #HOLD.ORDER do buildTile(band, HOLD.ORDER[i], #SUMMARY_ORDER + i) end
        -- Built in the large face: the band dresses every tile again at its next pass.
        view.tileFace, view.tileNeeds = nil, nil
    end
    return list
end

-- A stack of text blocks, each one sentence the section may or may not be saying.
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

-- The full-store banner (rule 4): a panel ground with a warn edge down its left, the
-- warning glyph, the sentence in the strong register, and the clear presses.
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
        -- Three physical pixels at any scale, the nav rail's own leading bar.
        if type(t) ~= "table" or type(t.SetPixelSize) ~= "function"
            or not pcall(t.SetPixelSize, edge, 3, "w") then
            pcall(edge.SetWidth, edge, 3)
        end
        -- Between the card's round corners, which a square bar would stand proud of.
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
            tooltipKey = "UI_LEDGER_LOCAL_CLEAR_TIP", tooltipFallback = TEXT.clearTipText(),
            point = { "TOPRIGHT", row, "TOPRIGHT", 0, 0 },
            onClick = function() pressClear() end,
        })
        -- The armed press: the same place, the danger kind, because the next press
        -- deletes history.
        row.confirm = UI.Button(row, {
            kind = "danger", width = CLEAR_MIN_WIDTH, height = rowHeight,
            tooltipKey = "UI_LEDGER_LOCAL_CLEAR_TIP", tooltipFallback = TEXT.clearTipText(),
            point = { "TOPRIGHT", row, "TOPRIGHT", 0, 0 },
            onClick = function() pressClear() end,
        })
        call(row.confirm, "Hide")
        -- The rows the press would clear, listed: the range turns to All, and the press
        -- keeps its date.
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

local function buildItemPanel(parent)
    local panel = UI.Panel(parent, {
        width = FALLBACK_WIDTH, point = { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
    })
    if panel == nil then return nil end
    local pad = themeSpace("md", 8)
    -- The item's tooltip over its art and its name; the art is the hover's child, so no
    -- control stands beside it over one spot.
    if type(UI.ItemHover) == "function" then
        panel.itemHover = UI.ItemHover(panel, { width = ITEM_ICON, height = ITEM_ICON,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad } })
        -- And over the name's own words: the range line under them stands beside the art,
        -- so one box over both would answer over it too.
        panel.nameHover = UI.ItemHover(panel, { width = 1, height = 1,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad } })
    end
    if type(UI.ItemCell) == "function" then
        panel.icon = UI.ItemCell(panel.itemHover or panel, { size = ITEM_ICON, showName = false,
            width = ITEM_ICON, height = ITEM_ICON,
            mouse = false, point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad } })
        call(panel.icon, "Hide")
    end
    -- The item IS the panel's title: its name in the heading face, the range under it.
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
        -- The Market band's faces: names in the body face beside their figures.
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
    -- The average row's words when nothing sold: prose, so the prose face, right
    -- where the figure would stand.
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
    -- UNDERSCORED here, and published on the container instead: the derived frame
    -- walk names a panel by the first handle `pairs` reaches it through, so a panel
    -- reachable by two handles would be named by whichever one hashed first.
    frame._itemPanel = buildItemPanel(frame)
    frame._charPanel = buildCharacterPanel(frame)
    frame._height = 0
    function frame:ContentHeight() return self._height or 0 end
    call(frame, "Hide")
    return frame
end

-- THE EMPTY VIEW NAMES WHICH EMPTINESS IT IS, as a designed state (title, reason, next
-- step) with the press for the next step where there is one:
--
--   unreadable  the shell's ERROR title over a record the addon could not read
--   store       nothing has ever been recorded: the shell's own empty title and
--               sentence, read through the shell's model so the two cannot word it
--               differently, and what will fill the list
--   range       the record holds rows and this range holds none: a press shows them
--   search      the range holds rows and none matches the search: the list's own
--               "No matches" words and its Clear search press (UI/List.lua)
--   filter      the range holds rows and none is the drilled item's (no search
--               typed): the header's filter chip is the way out
--
-- One model of the Ledger's own: only this file can tell an empty range from an empty
-- record.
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
    -- The two presses, built once. Clearing the search empties the box the player
    -- typed in as well as the filter, the way the list's own press does; the range
    -- press is the "All" chip's own write, from the player's click.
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
    -- THE PRESS FOLLOWS THE EMPTINESS: the state view reads `action` off this table on
    -- every paint, so it is answered at that read, never stored at build.
    return setmetatable(model, { __index = function(_, key)
        if key ~= "action" then return nil end
        local kind = emptyKind()
        if kind == "search" and type(clearSearch.captionResolver) == "function" then
            return clearSearch
        end
        -- Only while a longer range exists to turn to.
        if kind == "range" and view.range ~= ALL_RANGE then return showAll end
        return nil
    end })
end

-- The theme broadcast: a scale change re-measures the columns and re-flows; a density
-- change moves the list's floor. Held here: the registry holds listeners weakly.
local themeListener = {
    OnThemeChanged = function(_, kind)
        -- A colour-vision change moves the signs' hue, and every Net a row keeps with it.
        if kind == nil or kind == "colour" then
            view.signPrefixes = nil
            view.hues = (view.hues or 0) + 1
        end
        -- A face may have moved under the tiles' measured widths.
        view.tileNeeds = nil
        if view.container == nil or view.list == nil then return end
        -- Out of sight the repaint below is laid out on a later frame, so the next showing
        -- paints again rather than showing it (`view.fresh`).
        if not shownNow() then view.dirty = true end
        if (kind == nil or kind == "scale") and measureColumns(view.measuredKinds)
            and view.provider ~= nil then
            pcall(view.list.SetProvider, view.list, view.provider)
        end
        if kind == nil or kind == "scale" or kind == "colour" then
            -- The tiles, the panels and the Net column carry their figures' face size
            -- and sign hue.
            paintSummary()
            paintCharacterPanel()
            paintItemPanel()
            if view.provider ~= nil then view.provider:SpellNets() end
            pcall(view.list.Refresh, view.list)
        end
        local held = view.holdList
        if held ~= nil then
            if (kind == nil or kind == "scale") and view.measureHold() then
                pcall(held.SetProvider, held, view.holdProvider)
            elseif kind == nil or kind == "scale" or kind == "colour" then
                pcall(held.Refresh, held)
            end
        end
        scheduleLayout()
    end,
}

local function buildHeader(container)
    local header = UI.SectionHeader(container, {
        titleResolver = TEXT.titleText,
        hintResolver = TEXT.scopeText,
        -- Its right edge is the scrolled bands' right edge: the stack below starts
        -- with no band (`scrollBand = "auto"`), and the layout moves this edge with
        -- the band whenever the stack takes it (placeHeaderEdge).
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
    -- The Holdings chip beside the ranges, where the view is offered: a group of its own, so
    -- the ranges stay four.
    if view.chips ~= nil and view.holdingsOn() then
        view.holdChips = UI.ChipGroup(header.slots and header.slots.tabs or header, {
            chips = { { id = HOLD.ID, text = TEXT.holdingsText } },
            onSelect = function(id) if id == HOLD.ID then BBB:SetLedgerHoldings(true) end end,
        })
        container.holdChips = view.holdChips
        if view.holdChips ~= nil then
            view.holdChips:Select(nil, true)
            call(view.holdChips, "ClearAllPoints")
            call(view.holdChips, "SetPoint", "LEFT", view.chips, "RIGHT", themeSpace("md", 8), 0)
        end
    end
    -- The Profit chip after them, where UI/ViewProfit.lua is loaded.
    if view.chips ~= nil and view.profitOn() then
        view.profitChips = UI.ChipGroup(header.slots and header.slots.tabs or header, {
            chips = { { id = "profit", text = UI.Profit.chipText } },
            onSelect = function(id) if id == "profit" then BBB:SetLedgerProfit(true) end end,
        })
        container.profitChips = view.profitChips
        if view.profitChips ~= nil then
            view.profitChips:Select(nil, true)
            call(view.profitChips, "ClearAllPoints")
            call(view.profitChips, "SetPoint", "LEFT", view.holdChips or view.chips, "RIGHT",
                themeSpace("md", 8), 0)
        end
    end
    if view.chips ~= nil then
        header._ledgerTabsWidth = view.tabsWidth()
        header:Mount("tabs", view.chips, header._ledgerTabsWidth)
    end
    -- The drill-in's filter chip: the item's name and a close mark; a press shows
    -- every row again. Hidden until an item is drilled.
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
    view.range = storedRange()
    if not widgetsReady() then return true end

    -- The measuring probes: hidden, one per face the list draws text in.
    container.probeBody = UI.Label(container, {
        font = "body", width = 1, point = { "TOPLEFT", container, "TOPLEFT", 0, 0 },
    })
    container.probeNum = UI.Label(container, {
        font = "num", width = 1, point = { "TOPLEFT", container, "TOPLEFT", 0, 0 },
    })
    view.probeBody, view.probeNum = container.probeBody, container.probeNum
    -- A width the probe cannot carry would cut what it measures; it measures the
    -- string, not the region, so the region is unbounded while it measures.
    call(view.probeBody, "Hide")
    call(view.probeNum, "Hide")
    measureColumns(nil)

    -- THE HEADER stands outside the scroll: the title, the meta, the search box, the
    -- range chips and the scope line stay put while the bands scroll under them.
    local header = buildHeader(container)

    -- THE SECTION SCROLLS rather than drawing its tail over the status bar; the
    -- scrollbar's band is held only while it does (`scrollBand = "auto"`), and a reflow
    -- that takes or gives back the band lays the section out again.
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
    -- A ScrollFrame clips its scroll child on every client; saying so where the
    -- client publishes the call is what lets the layout census see it.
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
    -- The tiles are built in the large face; the band steps down from there.
    view.tileFace, view.tileNeeds = nil, nil
    if container.summary ~= nil then
        stack:Add(container.summary, { measure = true, gap = "md" })
    end

    -- The list's SLOT is the stack's one fill child, and the list is pinned inside it
    -- on all four corners, so it follows the slot the way it follows any frame it is
    -- pinned in (UI/List.lua's "follow").
    local slot = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    container.listSlot, view.listSlot = slot, slot
    view.fitFigures()
    view.provider = makeProvider()
    view.emptyState = emptyModel()
    local searchSlot = header and header.slots and header.slots.search or nil
    local list = slot and UI.List(slot, {
        height = listFloor(), emptyState = view.emptyState,
        -- The well is the section's, so its state stands where a section's does.
        stateFill = true,
        -- Newest first is the provider's own order: the head is marked, nothing sorts.
        sort = { key = "when", dir = "desc", markOnly = true },
        search = searchSlot ~= nil, searchParent = searchSlot,
        searchWidth = SEARCH_WIDTH,
        searchPoint = searchSlot and { "LEFT", searchSlot, "LEFT", 0, 0 },
        point = { { "TOPLEFT", slot, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", slot, "BOTTOMRIGHT", 0, 0 } },
        -- The list announces a selection by handing back ITSELF, so the ids are read
        -- off it rather than expected as an argument — and they are ORDINALS, which
        -- the provider maps back to the row's own item key.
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
        -- THE WHOLE REMAINDER, never under the floor: the list's well runs down to the
        -- hint, the breakdown and the footer, which hold the section's foot however few
        -- rows the range has.
        view.listSpec = { fill = true, min = listFloor(), gap = "md" }
        stack:Add(slot, view.listSpec)
    else
        view.listSpec = {}
    end
    local search = list and list.search or nil
    if search ~= nil then
        -- The hint is the kit's (UI.SearchBox): the shared sentence where the box holds
        -- it whole, else the one word with the sentence on the box's hover. The box
        -- follows the slot's width, and re-fits its hint when that moves.
        header._ledgerSearchWidth = SEARCH_WIDTH
        header:Mount("search", search, SEARCH_WIDTH)
    end
    container.hint = UI.TextBlock(host, {
        font = "small", color = "text.mid", maxLines = 2,
        point = { "TOPLEFT", host, "TOPLEFT", 0, 0 },
    })
    view.hint = container.hint
    stack:Add(container.hint, { measure = true })

    container.breakdown = buildBreakdown(host)
    view.breakdown = container.breakdown
    if container.breakdown ~= nil then
        container.itemPanel = container.breakdown._itemPanel
        container.charPanel = container.breakdown._charPanel
        stack:Add(container.breakdown, { measure = true, gap = "md" })
    end
    view.itemPanel, view.charPanel = container.itemPanel, container.charPanel

    container.footer = buildLines(host, FOOTER_NAMES, 3, "text.low")
    view.footer = container.footer
    if container.footer ~= nil then
        stack:Add(container.footer, { measure = true, gap = "md" })
    end

    -- The resize edge: the container is the frame the shell pins in its content
    -- well, so it is the one whose size follows the player's drag. One layout per
    -- frame however many notices a drag sends.
    call(container, "SetScript", "OnSizeChanged", function()
        if view.container ~= container then return end
        scheduleLayout()
    end)
    if type(UI.OnThemeChange) == "function" then
        pcall(UI.OnThemeChange, themeListener)
    end
    return true
end

-- ── The registration seam ───────────────────────────────────────────────────
--
-- At file scope, as UI/ViewDashboard.lua registers: the seam holds a registration made
-- before the window ever opens. It answers nil under the kill switch and false on an
-- unusable entry; neither raises.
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

-- The kill switch's own words: the shell's unsupported sentence says the feature is not
-- on this version of WoW, which a remote switch on a client that has it is not.
local LANE_OFF_MODEL = { titleResolver = TEXT.laneOffTitle, becauseResolver = TEXT.laneOffText }

entry.activate = function()
    -- The lane's kill switch severs capture, storage and — because there is nothing
    -- to read — the view. `unsupported` rather than `empty`: the feature is off in
    -- this addon, which is a different sentence from "you have not traded yet".
    if not ledgerEnabled() then
        pinState("unsupported", LANE_OFF_MODEL)
        return false
    end
    -- A client whose widget catalog refused to build the list. An empty pane here
    -- would read as "you have no transactions", which is the silent failure
    -- invariant 9 forbids; the shell's own refusal state says what happened.
    if view.list == nil then
        pinState("error")
        return false
    end
    -- A paint that still stands (`view.fresh`) is shown as it is; anything else is read
    -- again from the store.
    if view.fresh() then
        refreshNavMark()
        return true
    end
    return BBB:RefreshLedgerView()
end

-- The shell's edge for data no section heard while the section is open: always read from
-- the store again.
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
    -- What the way out undoes was painted, so the next showing paints again.
    if drilledItem() ~= nil or view.playerRange ~= nil or view.showBefore ~= nil
        or view.clearArmed then
        view.dirty = true
    end
    -- The drill-down is dropped on the way out (and its highlight), so a later visit does
    -- not show one item's figures under a changed range; a range a sibling's drill
    -- widened is restored.
    dropDrill()
    if view.playerRange ~= nil then
        view.range, view.playerRange = view.playerRange, nil
    end
    -- An armed clear press does not outlive the visit it was armed in, nor the scope
    -- "Show them" carried.
    view.showBefore = nil
    disarmClear()
    return true
end

-- THE BADGE READS THE STORE, NOT THE SECTION'S LAST PAINT: it marks rows the game reported
-- that this computer could not keep, with the section's own sentence on its hover (the
-- banner's for a full standalone store, the footer's for rows dropped to make room). The
-- section's reading stands only while it is on screen; otherwise the store is read now,
-- through the same guarded accessor (a handful of counts).
local function badgeReading()
    if not ledgerEnabled() then return nil end
    if view.state ~= nil and shownNow() then return view.state end
    return ledgerState()
end

-- The sentence for the loss the badge marks, or nil: a full standalone store refuses every
-- later row; past the cap, the store the desktop app drains drops its oldest rows.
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

-- The row's hover says what the mark means in the section's own words, never the
-- shell's status word for a warn mark ("Blocked"), which a full store is not.
entry.badgeText = function()
    return lossSentence(badgeReading())
end

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end

-- The `/bbb verify` row for the read-only `ledger` family (Actions.lua), registered at load
-- so a client whose TOC lists this file reads the surface available; its switch is the
-- lane's own. pcall'd: the registry raises on a second registration.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "ledger", { enabled = ledgerEnabled })
end
