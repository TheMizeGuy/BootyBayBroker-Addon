-- UI/ViewLedger.lua — the shell's Ledger section: THIS CHARACTER's own money
-- evidence, read out of the local append-only store and rendered as a virtualized
-- list, a four-tile summary band, a drill-down breakdown and a footer that says what
-- the store could not record.
--
-- WHAT IT RENDERS, AND WHY THAT IS NOT A PRICE SURFACE. Every figure here is a
-- number the PLAYER's own transaction moved: a sale invoice's bid, a purchase's
-- total, a deposit, an auction-house cut. CONTEXT invariant 4 states it plainly —
-- "the player's OWN money/transactions (ledger, gold graph, dashboard) are not
-- market data and may render freely" — and the enforcing test is assertion class
-- N-own rather than N-market: a planted market value under an open delivery window
-- renders nowhere in this tree, and none of the addon's public price accessors is
-- so much as called while the section paints. This file therefore names no part of
-- the price index and reads no price source. It renders no valuation of holdings
-- and no market price, which is the same fence the legacy auction panel's header
-- states from the other side.
--
-- IT IS THIS CHARACTER'S LEDGER AND IT SAYS SO. The rows live in
-- `BootyBayBrokerCharDB`, a per-character SavedVariables FILE (Ledger.lua's
-- second-file argument), so what this section can see is one character plus
-- whatever a character rotation left behind — never the account. The line under the
-- heading says that rather than leaving the player to infer it from a total that
-- looks too small.
--
-- SIX PROPERTIES DECIDE THE SHAPES BELOW.
--
--   1. THE LIST OWNS NO DATA AND FORMATS NOTHING PER SCROLL. `UI/List.lua`'s
--      provider contract: every display STRING is memoized into the row cache when
--      the data changes, and `bind` only reads and writes. The money cells are the
--      one exception the catalog forces and it is a deliberate one — a coin escape
--      cannot pass the untrusted sanitizer (`BBB.SafeEcho` strips `|`), so a money
--      cell is written through the trusted money formatter. That allocates a
--      transient string per painted cell and NOTHING retained, which is what the
--      measured gate (`s.perfProbe`, a bracketed heap delta) reads, and it is ONE
--      write per cell, signed or not.
--
--   2. MONEY HAS A DIRECTION, AND THE GLYPH CARRIES IT. A row's Net is the money it
--      moved into or out of the player's pocket — `signedNet` off the store, a sale
--      led by a plus, a purchase or a deposit by a minus — so the column sums to the
--      Net figure above it, which is signed the same way. A cancel's Net is its refund
--      less its fee; its Fee cell still shows the fee. The Gross and Unit price of a
--      post or a cancel are the LISTING's, money nobody paid, and are drawn in the low
--      register. The sign takes the ok or danger hue on every ground, the Dashboard's
--      form for the same trade: Theme rule L2 lets a glyph carry the hue inside a row
--      (3.29:1 at the worst, danger on a selected row), and the digits keep the row's
--      text colour.
--
--   3. A CLASS NO ROW HAS EVER CARRIED READS "Not recorded yet", NEVER 0. A zero is a
--      claim that the client looked and found nothing. Its tile says so under a dash,
--      and the tile's hover names what records the class.
--
--   4. EVERY FAILURE IS VISIBLE, AND ONLY FAILURES SHOUT. Rows dropped to make room,
--      the three capability faults and a lane the desktop app has not opened each
--      take a footer line when they carry news — a count above zero, a lane off or
--      unknown, which reads as off — and the retention line says how many rows are
--      kept. Nothing prints for a thing that did not happen. In standalone mode
--      (Ledger.lua), where the rows live in a local store nothing uploads, a FULL
--      store loses every row the game reports after it, so that sentence is a warning
--      banner over the summary, with its glyph and the press that makes room.
--
--   5. A DRILL-IN IS VISIBLE AND HAS A WAY BACK. While one item is drilled, the meta
--      counts its rows against the range's, a filter chip names it on the header's
--      second row and clears it on a press, and the line under the list says how to
--      see every row again.
--
--   6. THE SECTION IS LAID OUT FROM WHAT IT MEASURES (spec 2026-09-22 section 3.11).
--      The header (UI.SectionHeader: the nav word, the meta, the search box, the
--      range chips and the scope line) stands above a scrolling UI.Stack whose bands
--      take their measured height and whose list is the one child that fills what is
--      left. Every text column is as wide as the widest string it has to hold in the
--      face the client is actually drawing — the Type column as wide as the kinds the
--      range holds — and money takes the measured table width.
--
-- Handles are kept on the CONTAINER and on the panels (non-underscore keys), which
-- is what makes this tree visible to the derived frame walk every price fence in
-- this program runs: a region reachable only through a closure would be invisible
-- to the fence that exists to read it.

local ADDON_NAME, BBB = ...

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
-- One-line functions rather than values, for the reason every vocabulary in
-- `UI/Widgets.lua` is one: the locale table does not exist when this file loads,
-- and `test_locales`' scanner reads a literal key beside its literal fallback at a
-- resolver call. A key handed to a widget through a `(key, fallback)` opts field is
-- invisible to that scanner and would ship orphaned.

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

-- The four range chips, in the Dashboard's own words where the two share a span
-- (owner 2026-09-25's set: one day, not "24 hours").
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

-- The eight admissible kinds, in the store's own code order. A word a later build
-- adds resolves to nil and renders as the muted glyph rather than leaking the wire
-- token onto a frame, which is the rule `BBB.WorkflowEnumLabel` states.
local KIND_TEXT = {
    sale_invoice_observed = function()
        return label("UI_LEDGER_KIND_SALE", "Sold")
    end,
    purchase_observed = function()
        return label("UI_LEDGER_KIND_PURCHASE", "Bought")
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
}

-- A BUYER invoice is the same kind as a seller's and the opposite money flow, so
-- the two read differently on screen.
function TEXT.buyerKindText()
    return label("UI_LEDGER_KIND_SALE_BUYER", "Bought at auction")
end

-- The two kinds whose Gross is a LISTING's asking total rather than money that
-- moved (Ledger.lua `rowMoney`), and whose Gross and Unit price are drawn low.
local LISTING_KINDS = { post_observed = true, cancel_observed = true }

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

function TEXT.notRecordedText() return label("UI_LEDGER_NOT_RECORDED", "Not recorded yet") end

-- The five columns the shared catalog does not publish. Date and Type map onto the
-- catalog's `WHEN` and `KIND` ids rather than minting two more spellings for one
-- column, which is the rule the catalog exists for.
--
-- EACH ONE IS DECLARED TWICE ON PURPOSE, and the duplication is the locale
-- contract rather than an oversight: `UI/List.lua` resolves a column head the
-- catalog does not carry through the button's own `(key, fallback)` fields, and a
-- key handed through an opts field is invisible to `test_locales`' scanner — it
-- would ship orphaned with its fallback unchecked against the shipped value. So
-- each key also sits at a resolver call here, and `BBB:LedgerColumnText` is what
-- reads it. `test_ledger_view.lua` asserts the two spellings agree, so the pair
-- cannot drift.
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

-- The Gross head's hover: why a post's and a cancel's Gross reads low.
function TEXT.grossTipText()
    return label("UI_LEDGER_GROSS_TIP",
        "The money a row moved. A post or a cancel shows its listing price in grey:"
        .. " nobody paid it.")
end

-- A row's own lines on its hover (the provider's `hoverLines`): what the auction house
-- took from a sale, what a post put down, and the deposit a sale or a cancel brought
-- back, none of which has a column of its own.
function TEXT.hoverCutText() return label("UI_LEDGER_HOVER_CUT", "Auction house cut") end
function TEXT.hoverDepositText() return label("UI_LEDGER_HOVER_DEPOSIT", "Deposit") end
function TEXT.hoverDepositBackText()
    return label("UI_LEDGER_HOVER_DEPOSIT_BACK", "Deposit returned")
end

-- THE COLUMNS, and three of their numbers are measured rather than typed.
--
-- A hand-typed width is right for exactly one face at exactly one size: the ledger
-- shipped 66-unit money columns that cut every price of ten gold or more, and a
-- 76-unit date column that cut the stamp it was built for (A8-5). So:
--
--   * MONEY columns state no width at all, which hands them `UI.MoneyColumnWidth()`
--     — the worst case a money cell must hold, 99,999g 99s 99c in table form,
--     measured in the number face (spec 2026-09-22 section 2.3).
--   * The DATE, TYPE, QTY and CHARACTER columns are re-measured by
--     `measureColumns` below from the widest string each must hold, in the face the
--     list draws it with; the numbers written here are only what a client that
--     cannot measure keeps. The TYPE column measures the kinds the range holds, so
--     a rare long word ("Bought from a vendor") widens it only while it is listed.
--   * ITEM is the one flex column: it takes what the others leave, never less than
--     a typical item name.
--
-- AND THE PRIORITIES SAY WHAT A NARROW WINDOW GIVES UP FIRST. The list drops by
-- priority (UI/List.lua's responsive columns): the character first — a per-character
-- file repeats one name on nearly every row — then the unit price, the fee and the
-- gross, and the type last. Date, item, quantity and the net figure never drop: they
-- are what a ledger row IS. THE UNIT PRICE GOES BEFORE THE FEE (captain decision,
-- commit 2255abdff): at the shipped face the default well holds three money columns, and
-- with Gross, Fee and Net on screen a row reads as its own sum — Gross less Fee is
-- Net — where Unit price, Gross and Net left the player to work the fee out. The
-- unit price is the one figure of the four a row's quantity and gross already state.
local COLUMNS = {
    { key = "when", titleId = "WHEN", width = 96, cell = "text", priority = 1 },
    { key = "kind", titleId = "KIND", width = 80, cell = "text", priority = 2 },
    { key = "item", titleId = "ITEM", width = 118, min = 118, flex = true,
      cell = "text", priority = 1 },
    { key = "qty", titleId = "QTY", width = 32, cell = "num", justify = "RIGHT",
      priority = 1 },
    { key = "unit", titleKey = "UI_LEDGER_COL_UNIT", titleFallback = "Unit price",
      cell = "money", priority = 5 },
    { key = "gross", titleKey = "UI_LEDGER_COL_GROSS", titleFallback = "Gross",
      cell = "money", priority = 3 },
    { key = "fee", titleKey = "UI_LEDGER_COL_FEE", titleFallback = "Fee",
      cell = "money", priority = 4 },
    { key = "net", titleKey = "UI_LEDGER_COL_NET", titleFallback = "Net",
      cell = "money", priority = 1 },
    { key = "who", titleKey = "UI_LEDGER_COL_WHO", titleFallback = "Character",
      width = 76, cell = "text", priority = 6, lead = true },
}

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

function TEXT.drilledHintText()
    return label("UI_LEDGER_DRILLED_HINT",
        "Showing one item. Click its row again, or clear the filter above, to see every row.")
end

-- The same, after a drill from another section: no row here is selected, so a click
-- would only select one, and the filter is the one press out.
function TEXT.drilledChipHintText()
    return label("UI_LEDGER_DRILLED_HINT_CHIP",
        "Showing one item. Clear the filter above to see every row.")
end

-- The drill-in's filter chip: the item's name and a close mark, and its hover.
function TEXT.filterChipText(name)
    return BBB.FormatLabel("UI_LEDGER_FILTER_CHIP", "%s ×", name)
end

function TEXT.filterTipText()
    return label("UI_LEDGER_FILTER_TIP", "Show every row again.")
end

local ITEM_FIELD_TEXT = {
    moved = function() return label("UI_LEDGER_ITEM_MOVED", "Units in and out") end,
    grossIn = function() return label("UI_LEDGER_ITEM_GROSS_IN", "Gross in") end,
    grossOut = function() return label("UI_LEDGER_ITEM_GROSS_OUT", "Gross out") end,
    net = function() return label("UI_LEDGER_ITEM_NET", "Net") end,
    average = function()
        return label("UI_LEDGER_ITEM_AVERAGE", "Your own average sale price")
    end,
}

local ITEM_FIELD_ORDER = { "moved", "grossIn", "grossOut", "net", "average" }

function TEXT.movedText(inQty, outQty)
    return BBB.FormatLabel("UI_LEDGER_ITEM_MOVED_VALUE", "%d in, %d out", inQty, outQty)
end

function TEXT.noSalesText()
    return label("UI_LEDGER_ITEM_NO_SALES", "No sales in this range")
end

function TEXT.charOverflowText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_LEDGER_WHO_MORE_ONE", "and %d more character", count)
    end
    return BBB.FormatLabel("UI_LEDGER_WHO_MORE_MANY", "and %d more characters", count)
end

-- The count reads in its own number ("1 row of 500", "6 rows of 500"). Only a row
-- the desktop app has collected ages out; the rest stay until the cap. So the age
-- clause is said only while the app collects them (the lane granted): with the lane
-- off or unknown nothing is collected, and the line is the count alone.
function TEXT.keptText(rows, capacity)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_KEPT_ONE", "%d row of %d kept.", rows, capacity)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_KEPT_MANY", "%d rows of %d kept.", rows, capacity)
end

function TEXT.retentionText(days, rows, capacity)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_RETENTION_ONE",
            "%d row of %d kept. Rows the desktop app has collected are removed after %d days.",
            rows, capacity, days)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_RETENTION_MANY",
        "%d rows of %d kept. Rows the desktop app has collected are removed after %d days.",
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

-- The one consent line the footer keeps (owner 2026-09-25: no sent or shared
-- reminders, and a trimmed lane-off line). A lane the desktop app never named reads
-- the same as one it refused: nothing leaves the computer either way.
function TEXT.consentOffText()
    return label("UI_LEDGER_FOOTER_CONSENT_OFF", "Entries stay on this computer.")
end

function TEXT.laneOffText()
    return label("UI_LEDGER_FOOTER_LANE_OFF",
        "Recording is switched off in the addon, so nothing new is written.")
end

-- STANDALONE MODE's footer (Ledger.lua "Standalone mode"): no desktop app has ever
-- written this install, so the rows live in a local store that nothing uploads. Its
-- own count, because nothing in it is ever acknowledged — EVERY row there leaves after
-- the retention window — and nothing in it is dropped to make room; its own refusal,
-- because a full local store never makes room on its own (the player's clear does);
-- and its own line in the owner's words, because there is no lane to turn on.
-- These sentences are shared with `/bbb ledger` (Core.lua), so their words are the
-- chat line's.
function TEXT.localKeptText(rows, capacity, days)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_ONE",
            "%d row of %d kept on this computer; a row is dropped after %d days, never to"
            .. " make room.", rows, capacity, days)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_MANY",
        "%d rows of %d kept on this computer; a row is dropped after %d days, never to"
        .. " make room.", rows, capacity, days)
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
    return label("UI_LEDGER_FOOTER_STANDALONE",
        "Running without the desktop app: transactions are"
        .. " recorded on this computer, and nothing is shared.")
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

-- The full local store's one action (Ledger.lua `BBB:LedgerLocalClear`), on the
-- Vendor history's clear press: it forgets the rows older than the range on screen and
-- keeps the ones listed, or every row under "Everything kept", and its caption names
-- that scope and the count.
function TEXT.clearOlderOneText()
    return label("UI_LEDGER_LOCAL_CLEAR_OLDER_ONE", "Clear 1 older row")
end
function TEXT.clearOlderText(count)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_OLDER", "Clear %d older rows", count)
end
function TEXT.clearAllOneText()
    return label("UI_LEDGER_LOCAL_CLEAR_ALL_ONE", "Clear the 1 row")
end
function TEXT.clearAllText(count)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_ALL", "Clear all %d rows", count)
end
function TEXT.clearAgainText(count)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_AGAIN", "Press again to clear %d", count)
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
        .. " With Everything kept chosen, it clears them all.")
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
                "%d placeholder invoice was seen and deliberately not booked.", count)
        end
        return BBB.FormatLabel("UI_LEDGER_FAULT_TEMP_MANY",
            "%d placeholder invoices were seen and deliberately not booked.", count)
    end,
}

local FAULT_ORDER = {
    "ledger_unkeyable_no_server_clock",
    "ledger_invoice_arity",
    "ledger_temp_invoices_seen",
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

-- An empty range's own title and its press: the record holds rows, so the shell's
-- "No records yet" over it was untrue, and the press shows the rows the sentence
-- says a longer range reaches.
function TEXT.emptyRangeTitleText()
    return label("UI_LEDGER_EMPTY_RANGE_TITLE", "Nothing to show")
end

function TEXT.emptyRangeActionText()
    return label("UI_LEDGER_EMPTY_RANGE_ACTION", "Show all")
end

function TEXT.emptyFilterText()
    return label("UI_LEDGER_EMPTY_FILTER", "No row in this range matches the search.")
end

function TEXT.emptyNextText()
    return label("UI_LEDGER_EMPTY_NEXT",
        "Sales, purchases and posts appear here as the game reports them.")
end

-- ── Where the money arithmetic lives ────────────────────────────────────────
--
-- NOT HERE, from ES-LED-25 on. Spec 06 §9.3 puts the arithmetic on the store:
-- `BBB:LedgerSummary(filter)` hands back the four summary figures, the classified rows
-- (each with its `signedNet`), the per-item rollup, the per-character fold and the
-- daily net series, all in integer copper, and both surfaces render the same answer
-- because there is only one.
--
-- What stays here is DISPLAY: which column a figure lands in, how a kind is worded,
-- how a date is spelled, which way a sign reads, and what a range chip selects. The
-- one count it takes itself is how many rows in the range carried each class, for a
-- tile's sub-line.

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

-- The size a number face is drawn at, for coin icons that match its digits.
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
-- `db.profile.ledger` is this section's OWN sub-table and is created on the first
-- PLAYER change, never on open — the same rule `UI/Window.lua` states for
-- `db.profile.ui`, and for the same reason: a section that wrote on open would have
-- rewritten a player's stored choice before they touched anything. A corrupt scalar
-- in this sub-table closes this section's memory and nothing else, which is the
-- per-sub-table rule `Core.lua` already keeps.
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

--- The store's own arithmetic, over the range on screen. `BBB:LedgerSummary`
--- (ES-LED-25) is where the sums, the per-item rollup and the per-character fold
--- live. Feature-detected and pcall'd like every other read here.
local function ledgerSummary(filter)
    if type(BBB.LedgerSummary) ~= "function" then return nil end
    local ok, summary = pcall(BBB.LedgerSummary, BBB, filter)
    if ok and type(summary) == "table" then return summary end
    return nil
end

--- Has the desktop told the addon anything about the lane at all? The accessor is
--- ES-WIRE-33's and is FEATURE-DETECTED here, failing closed: an addon whose Bridge
--- predates it must say the entries stay here, never "granted".
local function syncAllowed()
    if type(BBB.LedgerSyncAllowed) ~= "function" then return nil end
    local ok, allowed = pcall(BBB.LedgerSyncAllowed, BBB)
    if not ok then return nil end
    return allowed == true
end

-- The two mail faults come from ES-LED-21's PUBLISHED accessor,
-- `BBB:MailInvoiceState()` (`Mail.lua`, the sole invoice observer), feature-detected
-- and pcall'd at CALL time so a build whose Mail.lua predates it degrades rather
-- than raising.
--
-- A fault whose producer has not shipped, or whose pass has never LOOKED (`api` is
-- `unread` until the first sweep), reads as no line at all — nil — rather than 0,
-- because a zero would claim the client looked and never faulted.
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
-- An INSTANT, read in the player's own local time: the kit's one short stamp
-- (`UI.WhenText`): the clock for a row from today, the short date and the clock for
-- an older one ("Sep 03 15:33", the Dashboard's month words), and the short date and
-- the year for one from another year. The stamp used to be ISO ("2025-09-03 15:33")
-- on every row, sixteen characters a column of today's sales repeated.
--
-- The kit answers nil where the client has no `date()` (a stripped environment), and
-- a Date column that raised would take the whole section with it. The degraded
-- answer is the shared relative-age ladder (`BBB:ScanAgeText`), which needs no client
-- call at all.
local function whenText(at, now)
    if type(UI.WhenText) == "function" then
        local ok, text = pcall(UI.WhenText, at, now)
        if ok and type(text) == "string" and text ~= "" then return text end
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
    if row.kind == "sale_invoice_observed" and row.buyer then
        return TEXT.buyerKindText()
    end
    local resolver = KIND_TEXT[row.kind]
    if type(resolver) ~= "function" then return nil end
    local ok, text = pcall(resolver)
    if ok and type(text) == "string" then return text end
    return nil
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

--- The display row one CLASSIFIED row becomes: the store's own money figures, plus
--- the four things only a surface knows — the word for a kind, the words for its
--- item, the spelling of a date and the unit price a column divides out. Built ONCE
--- per data change, which is the half of the zero-allocation contract a structural
--- counter cannot see.
local function displayRow(row, now)
    local qty = row.qty
    local unit = nil
    if qty and qty > 0 and row.gross > 0 then
        unit = math.floor(row.gross / qty)
    end
    row.kindText = kindText(row)
    row.itemText = itemText(row.itemId, row.itemName)
    row.unit = unit
    row.whenText = whenText(row.at, now)
    row.listing = LISTING_KINDS[row.kind] == true
    return row
end

-- ── Money writers ───────────────────────────────────────────────────────────
--
-- ONE WRITE PER CELL. A money region shows the magnitude through its own SetCopper;
-- a signed or large figure is composed here and written through the region's own
-- trusted resolver, which is held ONCE per region (`_ledgerFn`, reading the text off
-- the region) so a rebind allocates no closure.

local function moneyString(copper, size)
    if type(copper) ~= "number" or type(BBB.FormatMoneyIcons) ~= "function" then return nil end
    local magnitude = copper < 0 and -copper or copper
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, magnitude)
    if not ok or type(text) ~= "string" then return nil end
    if type(UI.CompactMoney) == "function" then text = UI.CompactMoney(text, size) or text end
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

-- A money figure, one write: `size` is its face's (nil for the table's), and a signed
-- figure leads with "+" or "-" in the ok or danger hue (rule 2). The form is the
-- Dashboard's own, so one trade reads the same in a row of either page and under the
-- Net tile its rows sum to.
local function writeMoney(region, copper, size, signed)
    local text = moneyString(copper, size)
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

-- ── The provider ────────────────────────────────────────────────────────────
--
-- Rows are addressed by ORDINAL — their position in the unsorted, unfiltered set —
-- because `UI.RowCache:Set` takes `tonumber(index)`, so a capture ordinal or an
-- item key would memoize nothing and every cell would bind nil. The ordinal is
-- stable across both the sort and the filter, which is what makes a selection
-- survive either — and NOT across a refill, which is why a refill reconciles the
-- highlight (`reconcileSelection` below).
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
        for c = 1, #COLUMNS do
            local key = COLUMNS[c].key
            local cell = cells[key]
            if cell ~= nil then
                if key == "net" then
                    writeMoney(cell, record.signedNet, nil, true)
                elseif MONEY_COLUMNS[key] then
                    cell:SetCopper(record[key])
                    if key == "gross" or key == "unit" then
                        tint(cell, record.listing and "text.low" or "text.hi")
                    end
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
    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local rows, cache = self.rows, self.cache
        local numeric = MONEY_COLUMNS[key] or key == "qty" or key == "when"
        table.sort(self.index, function(a, b)
            local av, bv
            if key == "when" then
                av, bv = rows[a].at, rows[b].at
            elseif key == "net" then
                av, bv = rows[a].signedNet, rows[b].signedNet
            elseif numeric then
                av, bv = rows[a][key], rows[b][key]
            else
                av, bv = cache:Get(a, key), cache:Get(b, key)
            end
            if av == bv then return a < b end
            if av == nil then return false end
            if bv == nil then return true end
            if ascending then return av < bv end
            return av > bv
        end)
        return true
    end

    -- The search box and the per-item drill-down are two axes over the same index
    -- rebuild: a player who typed a word and then clicked a row expects both to
    -- hold, and rebuilding on one axis alone would silently drop the other.
    function provider:setFilter(text)
        local wanted = (type(text) == "string" and text ~= "") and text:lower() or nil
        self.filter = wanted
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

    function provider:Reindex()
        local write = 0
        local wanted, item = self.filter, self.item
        for i = 1, #self.rows do
            local row = self.rows[i]
            local keep = true
            if item ~= nil and row.itemKey ~= item then keep = false end
            if keep and wanted ~= nil then
                keep = false
                for k = 1, #SEARCH_KEYS do
                    local hay = self.cache:Get(i, SEARCH_KEYS[k])
                    if type(hay) == "string"
                        and hay:lower():find(wanted, 1, true) ~= nil then
                        keep = true
                        break
                    end
                end
            end
            if keep then
                write = write + 1
                self.index[write] = i
            end
        end
        for i = write + 1, #self.index do self.index[i] = nil end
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
            memo(cache, i, "when", row.whenText)
            memo(cache, i, "kind", row.kindText)
            memo(cache, i, "item", row.itemText)
            memo(cache, i, "qty", row.qty)
            memo(cache, i, "who", row.character)
        end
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

    function provider:RowAtOrdinal(ordinal)
        return self.rows[tonumber(ordinal) or 0]
    end

    -- THE ROW'S OWN LINES ON ITS HOVER (UI/List.lua `hoverLines`): what no column
    -- holds, and what a column the width dropped held. A sale's cut and the deposit
    -- its mail brought back, a post's deposit, a cancel's returned deposit and fee —
    -- each closed by the row's Net, so the lines add up to the figure the row ends on
    -- — and the Unit price, Gross or Fee a narrow well gave up (the Unit price first,
    -- from the default well on). Never a post's or a cancel's listing figures: nobody
    -- paid them, and a hover line reads as money that moved. Never a figure the client
    -- did not report either. In the row's own form: table money, the Net signed as its
    -- cell is. Built on the hover, never on a scroll.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        local list = view.list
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
        if not record.listing then
            if dropped("unit") then money(TEXT.colUnitText, record.unit) end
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

-- ── The one figure this file still computes ─────────────────────────────────

-- A drilled item with no row in the range: zeroes, and an ABSENT average, which is
-- exactly what `BBB:LedgerSummary` hands back for an item that has one. An average
-- of no sales is not an average, and a shared constant is what keeps the empty panel
-- and the full one rendering the same shape.
--
-- FROZEN, because "shared" and "constant" were the intent and only the first was
-- true. Every empty drill handed the SAME table to `paintItemPanel` beside the real
-- per-item rollups, which are ordinary mutable tables — so one line that treated its
-- `figures` as scratch would not corrupt one panel, it would redefine "empty" for
-- the rest of the session, and the symptom would be a stale figure on an item with
-- no rows at all. The alternative was building it per call, which is an allocation
-- on a paint path for a table of five zeroes.
--
-- Lua 5.1's `__newindex` only fires for keys the table does not already hold, so the
-- values live on the metatable's `__index` and the table itself stays empty — that
-- is what makes the guard cover the five real keys rather than only new ones.
-- `__metatable = false` stops the freeze being lifted with `setmetatable`.
local EMPTY_ITEM_FIGURES = setmetatable({}, {
    __index = { inQty = 0, outQty = 0, grossIn = 0, grossOut = 0, net = 0 },
    __newindex = function(_, key)
        error(("EMPTY_ITEM_FIGURES is shared and frozen; copy it before writing %s")
            :format(tostring(key)), 2)
    end,
    __metatable = false,
})

-- ── Small client-call helpers ───────────────────────────────────────────────

-- A bounded pool: WoW frames cannot be destroyed, so a per-character panel that
-- grew with the store would be a leak whose only symptom is memory that never comes
-- back. Four rows plus an overflow line covers a per-character FILE, which holds one
-- character and whatever a rotation left behind.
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
local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, a, b, c, d, e)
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
-- Each text column is as wide as the widest string it must hold, in the face the
-- list draws it with, plus its head's own room. Measured on build and on a scale
-- broadcast, and the Type column again on a refill whose kinds moved: the list
-- re-lays its heads when only the widths move (UI/List.lua's same-structure path), so
-- a refill that moves one width rebuilds nothing.
--
-- The samples are the column's WORST strings: a date in each month and each digit
-- (the client's faces do not all draw digits at one width), a quantity in each
-- digit, a full-length character name, and a typical item name for the flex
-- column's floor.
local COLUMN_PAD = 4
-- The head's sort arrow (UI/List.lua: 9 wide, 2 clear of the caption) sits at the
-- head's right edge whichever side the caption is on.
local HEAD_ARROW_ROOM = 11
local CLOCK_SAMPLE = " 00:00"
local QTY_SAMPLE = "00000"
local CHARACTER_SAMPLE = "Bartholomewx"
local ITEM_SAMPLE = "Netherweave Cloth"

local function measure(probe, text)
    if probe == nil or type(text) ~= "string" or text == "" then return 0 end
    put(probe, "SetUntrusted", text)
    return textWidth(probe)
end

local function widestDigits(probe, sample)
    local widest = 0
    for d = 0, 9 do
        local w = measure(probe, (sample:gsub("0", tostring(d))))
        if w > widest then widest = w end
    end
    return widest
end

-- The widest date the column can show: each month's short date (`UI.ShortDate`, an
-- instant in each month of one year) with its digits zeroed and the clock after it,
-- in each digit. Where the client cannot spell a date, the English shape stands in.
-- The instants are 2025-01-01 12:00 UTC and eleven 31-day steps on, one in each month
-- whatever the player's time zone.
local MONTH_SAMPLE_BASE = 1735732800
local function widestDate(probe)
    local widest = 0
    for m = 1, 12 do
        local ok, date = false, nil
        if type(UI.ShortDate) == "function" then
            ok, date = pcall(UI.ShortDate, MONTH_SAMPLE_BASE + (m - 1) * 31 * DAY)
        end
        if ok and type(date) == "string" then
            local w = widestDigits(probe, (date:gsub("%d", "0")) .. CLOCK_SAMPLE)
            if w > widest then widest = w end
        end
    end
    if widest == 0 then widest = widestDigits(probe, "Sep 00" .. CLOCK_SAMPLE) end
    return widest
end

-- The widest kind word among `kinds` (a set of words the range holds), or among
-- every word the store can carry when no set is given.
local function widestKind(probe, kinds)
    local widest = 0
    if kinds ~= nil then
        for word in pairs(kinds) do
            local w = measure(probe, word)
            if w > widest then widest = w end
        end
        return widest
    end
    widest = measure(probe, TEXT.buyerKindText())
    for _, resolver in pairs(KIND_TEXT) do
        local ok, text = pcall(resolver)
        if ok then
            local w = measure(probe, text)
            if w > widest then widest = w end
        end
    end
    return widest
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
            local content
            if column.key == "when" then
                content = widestDate(body)
            elseif column.key == "kind" then
                content = widestKind(body, kinds)
            elseif column.key == "qty" then
                content = widestDigits(num, QTY_SAMPLE)
            elseif column.key == "who" then
                content = measure(body, CHARACTER_SAMPLE)
            else
                content = measure(body, ITEM_SAMPLE)
            end
            local head = measure(body, headText(column)) + HEAD_ARROW_ROOM
            local width = math.ceil(math.max(head, content + COLUMN_PAD))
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
    -- Cleared AND hidden again: the sanitized route shows a region it writes, and a
    -- probe is never something the player sees.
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
        if (row.purchase or 0) > 0 then counts.purchases = counts.purchases + 1 end
        if (row.cost or 0) ~= 0 then counts.fees = counts.fees + 1 end
    end
    return counts
end

local function paintSummary()
    local band = view.summary
    if band == nil then return false end
    local figures = view.figures or {}
    local seen = view.classesSeen or {}
    local anySeen = seen.sales or seen.purchases or seen.fees
    local stored = (view.storedRows or 0) > 0
    local counts = classCounts(view.rangeRows or {})
    local size = faceSize(view.tileFace or "numLarge")
    for i = 1, #SUMMARY_ORDER do
        local key = SUMMARY_ORDER[i]
        local cell = band.cells[key]
        if cell ~= nil then
            local copper = figures[key]
            -- Net is recorded once any of the three classes it is made of is.
            local unrecorded = not view.unreadable
                and ((key == "net" and not anySeen) or (key ~= "net" and not seen[key]))
            cell.unrecorded = unrecorded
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
                writeMoney(cell.value, copper, size, key == "net")
                local sub = SUB_TEXT[key]
                if sub ~= nil then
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
    local itemKey = drilledItem()
    if itemKey == nil then
        -- The panel collapses with the drill-down, and it is CLEARED on the way
        -- down so it can never come back up still naming the last item.
        clear(panel.name)
        clear(panel.noSales)
        call(panel.icon, "Hide")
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
    local drawn = false
    if panel.icon ~= nil and iconId ~= nil and type(panel.icon.SetItem) == "function" then
        pcall(panel.icon.SetItem, panel.icon, iconId)
        local ok, shown = call(panel.icon.icon, "IsShown")
        drawn = ok and shown == true
    end
    call(panel.icon, drawn and "Show" or "Hide")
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
                -- No sale in the range: said in words, in the panel's prose face and
                -- the low register, never a blank and never in the number face.
                clear(row.value)
                put(panel.noSales, "SetResolver", TEXT.noSalesText)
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

-- The line under the list: how to open the breakdown while nothing is drilled and
-- there is a row to click, and how to leave it while one item is. THE ROWS ARE THE
-- ONES THE LIST SHOWS, which a search may have narrowed to none: "Click a row" under
-- "No matches" was an instruction with nothing to click.
local function paintHint()
    local hint = view.hint
    if hint == nil then return false end
    local rows = view.provider ~= nil and view.provider:count() or 0
    view.hintRows = rows > 0
    if drilledItem() ~= nil then
        local list, selected = view.list, false
        if list ~= nil and type(list.Selection) == "function" then
            local ok, ids = pcall(list.Selection, list)
            selected = ok and type(ids) == "table" and ids[1] ~= nil
        end
        -- "Click its row again" only while its row is on screen to click.
        put(hint, "SetResolver", (selected and rows > 0) and TEXT.drilledHintText
            or TEXT.drilledChipHintText)
    elseif rows > 0 then
        put(hint, "SetResolver", TEXT.breakdownHintText)
    else
        clear(hint)
    end
    return true
end

-- ── The full local store's clear press ──────────────────────────────────────
--
-- Offered in the full-store banner, and nowhere else: it is that sentence's one
-- action. Two presses, the Vendor history's rule: the first arms with the count on
-- screen, the second clears exactly the rows that count named, and anything else — a
-- range, the section hiding — stands it down. The second press counts only once
-- "Press again" has been on screen a moment and not for long: a double-click is one
-- intent, not two, and a press long after the arming is a new first press. Armed, the
-- press is the DANGER press in the same place (`clearRow.confirm`): the next press
-- deletes history, and it looks it.
local CLEAR_CONFIRM_MIN_SECONDS = 0.4
local CLEAR_CONFIRM_MAX_SECONDS = 10
local CLEAR_MIN_WIDTH = 150
local CLEAR_MAX_WIDTH = 300
local CLEAR_PAD = 12

-- The client's frame clock, or nil where it has none.
local function frameNow()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" and value == value then return value end
    return nil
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

-- Whether the press is offered: standalone mode, a full store that has refused a row,
-- and a row to clear.
local function clearOffered(state)
    if type(state) ~= "table" or not state.standalone then return false end
    if (tonumber(state.localRefused) or 0) <= 0 then return false end
    return localClearCount(nil) > 0
end

-- Which of the two presses stands: the offer, or the armed danger press.
local function showArmed(row, armed)
    if row == nil then return end
    call(row.clear, armed and "Hide" or "Show")
    call(row.confirm, armed and "Show" or "Hide")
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
        showArmed(row, false)
        call(row, "Hide")
        return wasShown
    end
    call(row, "Show")
    local before = view.since
    local count = localClearCount(before)
    view.clearScope = { before = before }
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
        countedCaption(clearPress, TEXT.clearOlderOneText)
    else
        countedCaption(clearPress, function() return TEXT.clearOlderText(count) end)
    end
    return not wasShown
end

-- The press, stood down: an armed clear that outlived the moment it was pressed in
-- would wipe the history on one stray press later.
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
        local row = view.clearRow
        countedCaption(row.confirm, function() return TEXT.clearAgainText(count) end)
        showArmed(row, true)
        if layoutSection ~= nil then layoutSection() end
    end
end

-- The banner over the summary while a full local store refuses rows (rule 4): the
-- warning glyph, the sentence, and the press that makes room.
local function paintBanner()
    local banner = view.banner
    if banner == nil then return false end
    local state = view.state
    local refused = type(state) == "table" and state.standalone
        and (tonumber(state.localRefused) or 0) or 0
    if refused > 0 then
        put(banner.text, "SetUntrusted", TEXT.localFullText(refused))
        call(banner, "Show")
    else
        clear(banner.text)
        call(banner, "Hide")
    end
    return true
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
    local stored = tonumber(state.rows) or 0

    if state.standalone then
        if stored > 0 then
            put(footer.retention, "SetUntrusted", TEXT.localKeptText(stored,
                tonumber(state.localCapacity) or tonumber(state.capacity) or 0,
                tonumber(state.retainDays) or 0))
        else
            clear(footer.retention)
        end
        -- A full local store is the banner's news, not a footer line.
        clear(footer.overflow)
    else
        local history = tonumber(state.localRows) or 0
        if stored > 0 or history > 0 then
            local retention
            if syncAllowed() == true then
                retention = TEXT.retentionText(state.retainDays, stored, state.capacity)
            else
                retention = TEXT.keptText(stored, tonumber(state.capacity) or 0)
            end
            if history > 0 then retention = retention .. " " .. TEXT.localHistoryText(history) end
            put(footer.retention, "SetUntrusted", retention)
        else
            clear(footer.retention)
        end
        local dropped = (tonumber(state.overflowSent) or 0) + (tonumber(state.overflowLost) or 0)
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
    elseif syncAllowed() == true then
        clear(footer.consent)
    else
        put(footer.consent, "SetResolver", TEXT.consentOffText)
    end

    local lines = nil
    for i = 1, #FAULT_ORDER do
        local word = FAULT_ORDER[i]
        local count = faultCount(word, state)
        if count ~= nil and count > 0 then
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
    call(chips, "Select", view.range, true)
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
    local range = RANGE_BY_ID[view.range] or RANGE_BY_ID[DEFAULT_RANGE]
    local ok, rangeLabel = pcall(range.text)
    if not ok or type(rangeLabel) ~= "string" then
        header:SetMeta(nil)
        return false
    end
    local total = view.rangeRows and #view.rangeRows or 0
    local name = drilledName()
    if name ~= nil then
        local shown = view.provider and view.provider:count() or 0
        header:SetMeta(function() return TEXT.metaDrilledText(name, shown, total) end)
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
-- One pass, run after every paint and on every size change: set every width the
-- measurement depends on, measure, and let the stack place the bands. It creates no
-- widget and builds no table inside a loop; a region already where the pass puts it
-- is not re-anchored.

-- Under this many units of content the section takes its compact form: the search
-- box shrinks and the breakdown's two panels stack (spec section 3's mode rule).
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
-- The list's floor: its head and five rows, and never less than its own empty view
-- needs to say which emptiness it is (UI.StateView: a title row, two sentences and,
-- for a search or a range that holds nothing, the press that answers it — 116 units
-- with its insets at the shipped face, in a list whose head row the view replaces).
local LIST_FLOOR_ROWS = 5
local LIST_FLOOR_BODY = 96

local function listFloor()
    local rows = themeRow(nil, 20) * LIST_FLOOR_ROWS
    if rows < LIST_FLOOR_BODY then rows = LIST_FLOOR_BODY end
    return themeRow("header", 22) + rows
end

local function scrollbarWidth()
    return tonumber(UI.SCROLLBAR_WIDTH) or 12
end

-- The band the stack holds beside its canvas for the pass in hand: the scrollbar's
-- width while the section scrolls, nothing while it fits the well (`scrollBand =
-- "auto"`, cleanup core-2: a page that does not scroll reaches the well's edge, as
-- every other section does, rather than stopping 12 units short of it). A kit too
-- old to say keeps the band always, which is what it did.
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

local function stackHeight()
    local stack = view.stack
    if stack == nil or type(stack.Height) ~= "function" then return nil end
    local ok, height = pcall(stack.Height, stack)
    return ok and measured(height) or nil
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
    local chip = view.filterChip
    if chip ~= nil and drilledItem() ~= nil then
        local ok, fit = call(chip, "FitWidth")
        fit = ok and tonumber(fit) or 120
        local room = (width or FALLBACK_WIDTH) - (view.chips and view.chips:Width() or 0)
            - themeSpace("md", 8)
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
    setWidth(cell.value, inner)
    place(cell.value, "TOPLEFT", tile, pad, yy)
    local figureH = (faceSize(view.tileFace or "numLarge") or 18) + 2
    yy = yy + textHeight(cell.value, figureH) + themeSpace("xs", 2)
    setWidth(cell.sub, inner)
    place(cell.sub, "TOPLEFT", tile, pad, yy)
    return yy, inner
end

-- The face the tiles' figures wear: the large number face where four fit across, the
-- table's own face where only that keeps them on one row. Switching repaints the
-- figures, whose coin icons are sized to their digits.
local function setTileFace(face)
    if view.tileFace == face then return false end
    view.tileFace = face
    local band = view.summary
    local t = UI.Theme
    if band ~= nil and type(t) == "table" and type(t.applyFont) == "function" then
        for i = 1, #SUMMARY_ORDER do
            local cell = band.cells[SUMMARY_ORDER[i]]
            if cell ~= nil then pcall(t.applyFont, cell.value, face) end
        end
    end
    paintSummary()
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

local function layoutSummary(width)
    local band = view.summary
    if band == nil then return end
    local gap = themeSpace("md", 8)
    local w = width or FALLBACK_WIDTH
    -- Four across at the large face; four across at the table face where only that
    -- fits; two by two where neither does. Never a figure cut or shortened.
    local quarterInner = math.floor((w - 3 * gap) / 4) - 2 * TILE_PAD
    local large = faceSize("numLarge") or 18
    local small = faceSize("num") or 12
    local face = view.tileFace or "numLarge"
    local need = widestFigure(band)
    local needLarge = face == "numLarge" and need or math.ceil(need * large / small)
    local needSmall = face == "num" and need or math.ceil(need * small / large)
    local across = 4
    if needLarge <= quarterInner then
        setTileFace("numLarge")
    elseif needSmall <= quarterInner then
        setTileFace("num")
    else
        setTileFace("numLarge")
        across = 2
    end
    local cellW = math.floor((w - (across - 1) * gap) / across)
    -- Every tile in a row is as tall as the row's tallest: the captions and the
    -- sub-lines differ. The captions fold at the tile's width before they measure.
    local captionH = 14
    for i = 1, #SUMMARY_ORDER do
        local cell = band.cells[SUMMARY_ORDER[i]]
        if cell ~= nil then
            setWidth(cell.name, cellW - 2 * TILE_PAD)
            local h = textHeight(cell.name, 14)
            if h > captionH then captionH = h end
        end
    end
    local subRoom, placed = 0, 0
    for i = 1, #SUMMARY_ORDER do
        local cell = band.cells[SUMMARY_ORDER[i]]
        if cell ~= nil then
            local subTop = layoutTile(cell, ((i - 1) % across) * (cellW + gap), 0, cellW,
                captionH)
            local h = textHeight(cell.sub, 0)
            if subTop + h > subRoom then subRoom = subTop + h end
            placed = placed + 1
        end
    end
    -- Placed again once the row's height is known; the pass builds no table.
    local tileH = math.max(subRoom, 0) + TILE_PAD
    for i = 1, #SUMMARY_ORDER do
        local cell = band.cells[SUMMARY_ORDER[i]]
        if cell ~= nil then
            place(cell.tile, "TOPLEFT", band, ((i - 1) % across) * (cellW + gap),
                math.floor((i - 1) / across) * (tileH + gap))
            setHeight(cell.tile, tileH)
        end
    end
    local rows = math.ceil(placed / across)
    band._height = rows * tileH + (rows - 1) * gap
    band._across = across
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
    local pressW = 0
    if okRow and rowShown then
        local press = view.clearArmed and row.confirm or row.clear
        local okW, pw = call(press, "GetWidth")
        pressW = okW and tonumber(pw) or CLEAR_MIN_WIDTH
        setWidth(row, pressW)
    end
    local textLeft = pad + 4 + glyphW
    local side = pressW > 0 and (w - textLeft - pad - pressW - gap) >= 220
    local textW = w - textLeft - pad - (side and (pressW + gap) or 0)
    put(banner.text, "SetTextWidth", textW)
    local okH, textH = call(banner.text, "ContentHeight")
    textH = (okH and tonumber(textH)) or textHeight(banner.text, 16)
    local rowH = themeRow("header", 22)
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
    placeSpan(banner.text, banner, textTop, textLeft, pad + (side and (pressW + gap) or 0))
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

-- The per-item panel, laid out from what it is showing: the item's icon and name as
-- its title, the range under it, then its fields. Returns its height.
local ITEM_ICON = 20

local function layoutItemPanel(panel, width)
    local pad = themeSpace("md", 8)
    local rowH = themeRow("compact", 16)
    local inner = width - 2 * pad
    local valueW = valueColumn(inner)
    local y = pad
    local iconShown = false
    local okIcon, iconVisible = call(panel.icon, "IsShown")
    if okIcon and iconVisible then iconShown = true end
    local nameLeft = pad + (iconShown and (ITEM_ICON + themeSpace("sm", 4)) or 0)
    place(panel.icon, "TOPLEFT", panel, pad, y)
    setWidth(panel.name, inner - (nameLeft - pad))
    place(panel.name, "TOPLEFT", panel, nameLeft, y)
    local nameH = textHeight(panel.name, 0)
    if iconShown and nameH < ITEM_ICON then nameH = ITEM_ICON end
    y = y + nameH
    setWidth(panel.title, inner)
    place(panel.title, "TOPLEFT", panel, pad, y)
    y = y + textHeight(panel.title, 14) + themeSpace("sm", 4)
    -- The no-sales words stand in the average row's value place, as wide as they
    -- measure and never past half the panel.
    local note = panel.noSales
    local noteW = math.ceil(textWidth(note))
    if noteW > 0 then
        noteW = noteW + 2
        local half = math.floor(inner / 2)
        if noteW > half then noteW = half end
        if noteW < valueW then noteW = valueW end
    end
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        local noted = noteW > 0 and ITEM_FIELD_ORDER[i] == "average"
        local w = noted and noteW or valueW
        setWidth(row.name, inner - w - themeSpace("sm", 4))
        setWidth(row.value, valueW)
        local h = textHeight(row.name, 0)
        local valueH = textHeight(row.value, 0)
        if noted then
            setWidth(note, w)
            valueH = textHeight(note, 0)
        end
        if valueH > h then h = valueH end
        if h > 0 then
            if h < rowH then h = rowH end
            place(row.name, "TOPLEFT", panel, pad, y)
            place(row.value, "TOPRIGHT", panel, -pad, y)
            if noted then place(note, "TOPRIGHT", panel, -pad, y) end
            y = y + h
        end
    end
    return y + pad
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

-- A search that empties the list, or brings a row back to it, moves the line under
-- the list (paintHint) and with it the room the list has. Only that edge: a search
-- that narrows forty rows to four changes nothing here. A refresh paints the line
-- itself, so it is left alone while one runs.
view.onSearched = function()
    if view.refreshing or view.hint == nil or view.provider == nil then return end
    if view.hintRows == (view.provider:count() > 0) then return end
    paintHint()
    scheduleLayout()
end

layoutSection = function()
    local stack = view.stack
    if view.container == nil or stack == nil then return false end
    -- TWICE AT MOST. The bands are laid out at the width beside the band in hand, and
    -- the reflow is what takes the band or gives it back (`scrollBand = "auto"`): a
    -- pass whose reflow moved it lays the header and every band out again at the new
    -- width. The band's own hysteresis (UI.Stack) keeps the second reflow from moving
    -- it back, and the stack's notice for that move is this pass's own (`layingOut`).
    local width, breakdown, content = nil, nil, 0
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
        breakdown = layoutBreakdown(width)
        view.listSpec.min = listFloor()

        content = 0
        local ok, answer = pcall(stack.Reflow, stack)
        if ok and type(answer) == "number" then content = answer end
        if bandInHand() == band then break end
    end
    view.layingOut = nil

    -- THE LIST TAKES ITS SLOT'S SIZE NOW, rather than on the turn its own size
    -- script gets to: a paint that reads its rows straight after this pass sees
    -- them at the size they are drawn at.
    local slotH = measuredHeight(view.listSlot)
    if view.list ~= nil and slotH ~= nil then
        pcall(view.list.SetListSize, view.list, width, slotH)
    end

    local visible = stackHeight()
    local scrollMax = 0
    if visible ~= nil and content > visible then scrollMax = content - visible end
    view.layoutState = {
        width = width, height = visible, content = content, scrollMax = scrollMax,
        band = bandInHand(), list = slotH, listFloor = view.listSpec.min, breakdown = breakdown,
        compact = width ~= nil and width < COMPACT_BELOW,
        across = view.summary and view.summary._across or nil,
    }
    return true
end

-- The highlight marks a row by ORDINAL, a position in the row set: after a refill
-- the same ordinal is whatever row now sits there. A highlight whose row no longer
-- belongs to the drilled item goes; the drill itself is keyed by the item and stays.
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

--- Repaint the whole section from the store as it reads RIGHT NOW. ONE walk of the
--- store per paint, and it is `BBB:LedgerSummary`'s: reading a row unpacks a packed
--- string, so the summary, both breakdowns, the tiles and the provider are all served
--- off the single answer rather than off five reads of the same rows.
---
--- The RANGE is applied by the store, not here. `classes` deliberately is not: it
--- answers "has this client ever recorded a purchase", which is a claim about the
--- client rather than about the last thirty days, and the summary accumulates it
--- over every stored row whatever the filter says.
function BBB:RefreshLedgerView()
    if view.container == nil then return false end
    view.state = ledgerState()

    local window = RANGE_BY_ID[view.range] or RANGE_BY_ID[DEFAULT_RANGE]
    local since, now = nil, nil
    if type(self.ServerNow) == "function" then
        local ok, value = pcall(self.ServerNow, self)
        if ok and type(value) == "number" and value > 0 then now = value end
    end
    if window.seconds ~= nil and now ~= nil then since = now - window.seconds end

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

    -- NEWEST FIRST, which is the column's own default order: the store hands rows
    -- back oldest first, so the walk runs backwards and the provider inherits the
    -- order rather than sorting for it.
    local rows = (summary and summary.rows) or {}
    local ranged = {}
    for i = #rows, 1, -1 do
        ranged[#ranged + 1] = displayRow(rows[i], now)
    end
    view.rangeRows = ranged

    -- The Type column follows the kinds the range holds.
    local kinds = kindsOf(ranged)
    local remeasured = false
    if kinds ~= nil and not sameKinds(kinds, view.measuredKinds) then
        remeasured = measureColumns(kinds)
    end

    if view.provider ~= nil then
        -- The provider's search hook stands down while the refresh paints (the list
        -- re-applies the search to a provider it is handed); a raise still leaves.
        view.refreshing = true
        view.provider:Fill(ranged)
        reconcileSelection()
        local ok, err = true, nil
        if view.list ~= nil then
            ok, err = pcall(view.list.SetProvider, view.list, view.provider)
        end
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
    -- The sidebar's mark follows the reading just painted: a clear that made room,
    -- or a row the full store refused while the player watched, moves it now rather
    -- than on the next section switch.
    refreshNavMark()
    return remeasured or true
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

--- Switch the range chip. A PLAYER write, which is what makes the stored choice
--- worth keeping: nothing restores a range through here.
function BBB:SetLedgerRange(id)
    if RANGE_BY_ID[id] == nil then return false end
    view.range = id
    view.playerRange = nil
    storeRange(id)
    dropDrill()
    -- A new range is a new scope for the clear press, so an armed one stands down.
    view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
    self:RefreshLedgerView()
    return true
end

--- Drill into one item, or out of it with nil.
function BBB:SetLedgerItem(itemKey)
    if view.provider == nil then return false end
    view.provider:SetItem(itemKey)
    if view.list ~= nil then view.list:Invalidate() end
    paintDrill()
    layoutSection()
    return true
end

--- A drill from a sibling surface (the Dashboard's trade rows): this section on one
--- item, reaching back at least `span` seconds (nil: everything kept). The press is
--- about a trade that surface just showed, so neither a narrower range the player
--- left here nor a word left in the search may hide it: the range widens for this
--- visit only (never stored; `entry.deactivate` puts the player's back), and the
--- search the drill overrides is cleared.
function BBB:DrillLedgerItem(itemKey, span)
    if view.provider == nil then return false end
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
    local list = view.list
    if list ~= nil and type(list.SetFilter) == "function" then
        call(list.search, "SetContents", "")
        pcall(list.SetFilter, list, "")
    end
    return self:SetLedgerItem(itemKey)
end

-- A burst of admissions (a mailbox of invoices opened at once) is one repaint.
local NOTIFY_DEBOUNCE = 1
local notifyPending = false

local function shownNow()
    local ok, shown = call(view.container, "IsVisible")
    return ok and shown == true
end

--- A ledger row was admitted, or the player's clear made room (Ledger.lua). A section
--- on screen repaints on a short debounce, so a sale booked while the player reads it
--- appears without a section switch. A hidden section repaints nothing: its activation
--- reads the store again when it is next shown. The sidebar's mark beside its name
--- moves now all the same, since the Dashboard's To do card reads that same mark on its
--- own repaint of this notice: a row dropped while the player reads another section,
--- or a clear made there, must not leave the two saying different things.
function BBB:NotifyLedgerView()
    if view.container == nil or not shownNow() then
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

--- The section's own frames, for a sibling surface and for the frame walk.
function BBB:LedgerViewFrame()
    return view.container
end

--- The header text for one of this section's own five columns, or nil for a key it
--- does not carry — nil rather than the key itself, because a header that rendered
--- `UI_LEDGER_COL_NET` is a typo shipped to a player. Published for the same reason
--- `UI.ColumnLabel` is: `/bbb ledger`'s read-out (ES-LED-26) names the same columns
--- the frame does.
function BBB:LedgerColumnText(key)
    local resolver = type(key) == "string" and COLUMN_TEXT[key] or nil
    if resolver == nil then return nil end
    local ok, text = pcall(resolver)
    if ok and type(text) == "string" then return text end
    return nil
end

--- The four range chips this section offers, in order: the id, and the text the
--- chip renders. Read by the suite and by `/bbb ledger`; it names no figure.
function BBB:LedgerRangeIds()
    local out = {}
    for i = 1, #RANGES do out[i] = RANGES[i].id end
    return out
end

--- The text one range id renders, or nil for an id this build does not carry.
function BBB:LedgerRangeText(id)
    local range = type(id) == "string" and RANGE_BY_ID[id] or nil
    if range == nil then return nil end
    local ok, text = pcall(range.text)
    if ok and type(text) == "string" then return text end
    return nil
end

--- What the view last read, for `/bbb ledger` and for the suite: the four figures,
--- the row counts, the range and the layout the last pass applied. It carries no
--- market number and nothing a price could hide in.
function BBB:LedgerViewState()
    local layout = view.layoutState
    return {
        range = view.range,
        rows = view.rangeRows and #view.rangeRows or 0,
        storedRows = view.storedRows or 0,
        item = view.provider and view.provider.item or nil,
        figures = view.figures and {
            sales = view.figures.sales,
            purchases = view.figures.purchases,
            fees = view.figures.fees,
            net = view.figures.net,
        } or nil,
        layout = layout and {
            width = layout.width, height = layout.height, content = layout.content,
            scrollMax = layout.scrollMax, list = layout.list,
            listFloor = layout.listFloor, breakdown = layout.breakdown,
            compact = layout.compact, across = layout.across,
        } or nil,
    }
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
        font = "small", color = "text.mid", wrap = true, maxLines = 2, width = 120,
        point = { "TOPLEFT", tile, "TOPLEFT", TILE_PAD, -TILE_PAD },
    })
    put(cell.name, "SetResolver", SUMMARY_TEXT[key])
    cell.value = UI.MoneyText(tile, {
        mode = "table", font = "numLarge", width = 120, justify = "LEFT",
        point = { "TOPLEFT", tile, "TOPLEFT", TILE_PAD, -TILE_PAD },
    })
    cell.sub = UI.Label(tile, {
        font = "small", color = "text.low", wrap = true, maxLines = 2, width = 120,
        point = { "TOPLEFT", tile, "TOPLEFT", TILE_PAD, -TILE_PAD },
    })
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
    return band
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
        pcall(edge.SetWidth, edge, 3)
        pcall(edge.SetPoint, edge, "TOPLEFT", banner, "TOPLEFT", 0, 0)
        pcall(edge.SetPoint, edge, "BOTTOMLEFT", banner, "BOTTOMLEFT", 0, 0)
        banner._edge = edge
    end
    if type(UI.Badge) == "function" then
        banner.glyph = UI.Badge(banner, { state = "warn", width = 14,
            point = { "TOPLEFT", banner, "TOPLEFT", 8, -8 } })
    end
    banner.text = UI.TextBlock(banner, {
        font = "body", color = "text.hi", maxLines = 3,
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
    if type(UI.ItemCell) == "function" then
        panel.icon = UI.ItemCell(panel, { size = ITEM_ICON, showName = false,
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
        row.name = UI.Label(panel, {
            font = "small", color = "text.mid", wrap = true, maxLines = 2, width = 120,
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
        font = "body", color = "text.hi", wrap = true, maxLines = 2, width = 200,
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

-- THE EMPTY VIEW THE LIST SHOWS NAMES WHICH EMPTINESS IT IS, in the three lines every
-- designed state takes (title, reason, next step), with the press that does the next
-- step where there is one:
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
-- The shell's "No records yet" used to head all of them, over summary tiles showing
-- what the range had earned: the sentence UI/List.lua's no-match view exists to end.
-- The Ledger keeps ONE model of its own rather than that view, because only this
-- file can tell an empty range from an empty record.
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
    -- press is the "Everything kept" chip's own write, from the player's click.
    local clearSearch = {
        captionResolver = UI.ListClearSearchCaption,
        onClick = function()
            local list = view.list
            if list == nil then return end
            call(list.search, "SetContents", "")
            pcall(list.SetFilter, list, "")
        end,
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
            if kind == "store" then return TEXT.emptyNextText() end
            if kind == "search" and type(UI.ListNoMatchNext) == "function" then
                return UI.ListNoMatchNext()
            end
            return ""
        end,
    }
    -- THE PRESS FOLLOWS THE EMPTINESS. The list hands this one table to its state view
    -- on every paint, and the view reads `action` off it then, so the field is
    -- answered at that read rather than stored: a stored press would be the one for
    -- whichever emptiness stood when the section was built.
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

-- The theme broadcast (A8-17): a scale change re-dresses every font, so the measured
-- columns are measured again and the section re-flows; a density change moves the
-- list's floor. Held by this file, because the registry holds its listeners weakly.
local themeListener = {
    OnThemeChanged = function(_, kind)
        -- A colour-vision change moves the signs' hue.
        if kind == nil or kind == "colour" then view.signPrefixes = nil end
        if view.container == nil or view.list == nil then return end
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
            pcall(view.list.Refresh, view.list)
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
    container.heading, container.meta, container.scope = header.title, header.meta, header.hint
    view.chips = buildChips(header)
    container.chips = view.chips
    if view.chips ~= nil then header:Mount("tabs", view.chips, view.chips:Width()) end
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
    view.layoutState = nil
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

    -- THE SECTION SCROLLS rather than drawing its tail over the status bar: at the
    -- minimum window with an item drilled, the bands and the list's floor need more
    -- than the well has. The scrollbar's band is held only while it does (cleanup
    -- core-2): at the default well the list fills the section and nothing scrolls, so
    -- the bands reach the well's edge as every other section's do. A reflow the stack
    -- runs on its own size notice that takes or gives back the band lays the section
    -- out again, so the header and the bands follow it.
    local md = themeSpace("md", 8)
    local stack = UI.Stack(container, {
        gap = "sm", scroll = true, scrollBand = "auto",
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
    if container.summary ~= nil then
        stack:Add(container.summary, { measure = true, gap = "md" })
    end

    -- The list's SLOT is the stack's one fill child, and the list is pinned inside it
    -- on all four corners, so it follows the slot the way it follows any frame it is
    -- pinned in (UI/List.lua's "follow").
    local slot = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    container.listSlot, view.listSlot = slot, slot
    view.provider = makeProvider()
    view.emptyState = emptyModel()
    local searchSlot = header and header.slots and header.slots.search or nil
    local list = slot and UI.List(slot, {
        height = listFloor(), emptyState = view.emptyState,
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
    -- The Gross head says why a listing's Gross reads low (rule 2).
    if list ~= nil and type(list.HeaderAt) == "function"
        and type(UI.AttachTooltip) == "function" then
        local gross = list:HeaderAt("gross")
        if gross ~= nil then
            pcall(UI.AttachTooltip, gross, { captionFn = TEXT.colGrossText, bodyFn = TEXT.grossTipText })
        end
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
-- File scope, the way `UI/ViewDashboard.lua` registers: the seam is order-tolerant
-- in both directions, so a registration made before the player ever opens the
-- window is held and applied on the selection that builds the host. It answers nil
-- under the shell's kill switch and false on an entry it cannot use; neither raises
-- and neither is worth a chat line.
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

entry.activate = function()
    -- The lane's kill switch severs capture, storage and — because there is nothing
    -- to read — the view. `unsupported` rather than `empty`: the feature is not in
    -- this addon, which is a different sentence from "you have not traded yet".
    if not ledgerEnabled() then
        pinState("unsupported")
        return false
    end
    -- A client whose widget catalog refused to build the list. An empty pane here
    -- would read as "you have no transactions", which is the silent failure
    -- invariant 9 forbids; the shell's own refusal state says what happened.
    if view.list == nil then
        pinState("error")
        return false
    end
    return BBB:RefreshLedgerView()
end

entry.deactivate = function()
    -- The drill-down is dropped on the way out, so a section reopened later cannot
    -- come back showing one item's figures under a range the player has since
    -- changed — and its highlight with it. A range a sibling's drill widened
    -- (`BBB:DrillLedgerItem`) was for that visit alone, so the player's comes back.
    dropDrill()
    if view.playerRange ~= nil then
        view.range, view.playerRange = view.playerRange, nil
    end
    -- An armed clear press does not outlive the visit it was armed in.
    disarmClear()
    return true
end

-- THE BADGE READS THE STORE, NOT THE SECTION'S LAST PAINT. It stands for rows the
-- game reported that this computer could not keep, and the sentence on its hover is
-- the one the section itself says: the banner's for a full standalone store, the
-- footer's for rows dropped to make room. Read off the last paint, it said nothing
-- until the player happened to open the Ledger, and after a visit it kept that
-- visit's reading, while the Dashboard's Profit tile already said the ledger was full
-- and every later row was refused. So the section's own reading stands only while
-- the section is on screen (it is what the banner shows, and each admission repaints
-- it); otherwise the store is read now, through the same guarded accessor. The read
-- is a handful of counts: a few microseconds at the store's ceiling.
local function badgeReading()
    if not ledgerEnabled() then return nil end
    if view.state ~= nil and shownNow() then return view.state end
    return ledgerState()
end

-- The sentence the section says for the loss the badge marks, or nil for none. A
-- full standalone store refuses every row the game reports after it; past the cap,
-- the store the desktop app drains drops its oldest rows, some of them before they
-- were collected.
local function lossSentence(state)
    if type(state) ~= "table" then return nil end
    local refused = tonumber(state.localRefused) or 0
    if state.standalone and refused > 0 then return TEXT.localFullText(refused) end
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

-- The `/bbb verify` row. `ledger` is a read-only surface in the action registry's
-- family table (Actions.lua) and this section is what carries it, so its row is
-- registered here, at load: a client whose TOC lists this file reads the surface
-- available, and one that does not keeps `not_loaded`. Its switch is the lane's own,
-- which Ledger.lua says severs the views with the capture. pcall'd because the
-- registry raises on a second registration.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "ledger", { enabled = ledgerEnabled })
end
