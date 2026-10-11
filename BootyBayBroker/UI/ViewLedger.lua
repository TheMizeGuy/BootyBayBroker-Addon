-- UI/ViewLedger.lua — the shell's Ledger section: THIS CHARACTER's own money
-- evidence, read out of the local append-only store and rendered as a virtualized
-- list, a four-figure summary band, a drill-down breakdown and a footer that says
-- what the store could not record.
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
-- whatever a character rotation left behind — never the account. The scope sentence
-- under the heading says that rather than leaving the player to infer it from a
-- total that looks too small, and the account-wide, cross-version view is the site's.
--
-- FIVE PROPERTIES DECIDE THE SHAPES BELOW.
--
--   1. THE LIST OWNS NO DATA AND FORMATS NOTHING PER SCROLL. `UI/List.lua`'s
--      provider contract: every display STRING is memoized into the row cache when
--      the data changes, and `bind` only reads and writes. The money cells are the
--      one exception the catalog forces and it is a deliberate one — a coin escape
--      cannot pass the untrusted sanitizer (`BBB.SafeEcho` strips `|`), so a money
--      cell is written through `UI.MoneyText`'s own trusted formatter. That
--      allocates a transient string per painted cell and NOTHING retained, which is
--      what the measured gate (`s.perfProbe`, a bracketed heap delta) reads.
--
--   2. A ROW'S FOUR MONEY CELLS MEAN DIFFERENT THINGS PER KIND, so the direction is
--      a declared table rather than a sign convention buried in a sum. A cancel's
--      `deposit` cell is a REFUND and a post's is a cost; an invoice's `gross` is
--      money in for a seller and money out for a buyer. Collapsing those would make
--      the Net figure quietly wrong, which is the one defect a ledger cannot have.
--
--   3. A CLASS NO ROW HAS EVER CARRIED READS "not recorded yet", NEVER 0. A zero is
--      a claim that the client looked and found nothing; before the producing wave
--      ships, the truth is that nobody looked. Each line names the wave that will
--      carry it.
--
--   4. EVERY FAILURE IS VISIBLE IN THE FOOTER. Both overflow counters with which
--      end was dropped, the retention window, the consent state — fail-closed when
--      the desktop has never told the addon about the lane — and the three
--      capability faults. A ledger that silently lost a sale is worse than one that
--      says it did. In standalone mode (Ledger.lua), where the rows live in a local
--      store nothing uploads, the footer says that instead, and how many rows a
--      full local store could not keep.
--
--   5. THE SECTION IS LAID OUT FROM WHAT IT MEASURES (the in-game UI overhaul, spec
--      2026-09-22 section 3.11). It used to be hand-placed on theme-step offsets: a
--      200-unit list that neither filled its pane nor followed the window, a search
--      box drawn across three column heads, money columns sixty-odd units wide that
--      cut every price of ten gold or more, and two breakdown panels standing whether
--      or not anything was drilled (A8-5, A8-9, A8-13). It is a `UI.Stack` now: every
--      band takes its measured height, the list is the one child that fills what is
--      left, the breakdown exists only while an item is drilled, the chip row carries
--      the search box, every text column is as wide as the widest string it has to
--      hold in the face the client is actually drawing, and money takes the measured
--      table width. When the well is too short for the list's floor the section
--      scrolls rather than drawing its tail over the status bar.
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

-- ── The vocabularies, each declared once as a resolver ──────────────────────
--
-- One-line functions rather than values, for the reason every vocabulary in
-- `UI/Widgets.lua` is one: the locale table does not exist when this file loads,
-- and `test_locales`' scanner reads a literal key beside its literal fallback at a
-- resolver call. A key handed to a widget through a `(key, fallback)` opts field is
-- invisible to that scanner and would ship orphaned.

local function titleText()
    return label("UI_LEDGER_TITLE", "Your transactions")
end

local function scopeText()
    return label("UI_LEDGER_SCOPE", "this character's own record, kept on this computer.")
end

-- The title row's right-hand meta: the range on screen and how many rows it holds.
-- The retention count stays the footer's, so the two never say one number twice.
local function metaText(rangeText, rows)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_META_ONE", "%s · %d row", rangeText, rows)
    end
    return BBB.FormatLabel("UI_LEDGER_META_MANY", "%s · %d rows", rangeText, rows)
end

-- The search box's own placeholder. The shared one ("search, or shift-click an item
-- link") is wider than a box that has to share its row with four chips, so it ran
-- out of the box and under its magnifier; the full sentence stays on the box's
-- hover instead.
local function searchText()
    return label("UI_LEDGER_SEARCH", "search")
end

-- The four range chips. `RANGES` carries the same literal pair the resolver holds,
-- because `UI.Button` resolves a caption through its own `(key, fallback)` fields
-- and the scanner cannot see those; the pairing is pinned by a case in
-- `test_ledger_view.lua` that compares every chip's rendered caption with its
-- resolver's answer.
local function range24hText() return label("UI_LEDGER_RANGE_24H", "24 hours") end
local function range7dText() return label("UI_LEDGER_RANGE_7D", "7 days") end
local function range30dText() return label("UI_LEDGER_RANGE_30D", "30 days") end
local function rangeAllText() return label("UI_LEDGER_RANGE_ALL", "Everything kept") end

local RANGES = {
    { id = "24h", seconds = DAY, text = range24hText },
    { id = "7d", seconds = 7 * DAY, text = range7dText },
    { id = "30d", seconds = 30 * DAY, text = range30dText },
    { id = "all", seconds = nil, text = rangeAllText },
}

local DEFAULT_RANGE = "30d"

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
local function buyerKindText()
    return label("UI_LEDGER_KIND_SALE_BUYER", "Bought at auction")
end

local SUMMARY_TEXT = {
    sales = function() return label("UI_LEDGER_SUM_SALES", "Sales") end,
    purchases = function() return label("UI_LEDGER_SUM_PURCHASES", "Purchases") end,
    fees = function() return label("UI_LEDGER_SUM_FEES", "Fees and deposits") end,
    net = function() return label("UI_LEDGER_SUM_NET", "Net (observed)") end,
}

local SUMMARY_ORDER = { "sales", "purchases", "fees", "net" }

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
local function colUnitText() return label("UI_LEDGER_COL_UNIT", "Unit") end
local function colGrossText() return label("UI_LEDGER_COL_GROSS", "Gross") end
local function colFeeText() return label("UI_LEDGER_COL_FEE", "Fee") end
local function colNetText() return label("UI_LEDGER_COL_NET", "Net") end
local function colWhoText() return label("UI_LEDGER_COL_WHO", "Character") end

local COLUMN_TEXT = {
    unit = colUnitText,
    gross = colGrossText,
    fee = colFeeText,
    net = colNetText,
    who = colWhoText,
}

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
--     cannot measure keeps.
--   * ITEM is the one flex column: it takes what the others leave, never less than
--     a typical item name.
--
-- AND THE PRIORITIES SAY WHAT A NARROW WINDOW GIVES UP FIRST. A 688-unit well cannot
-- hold nine columns with four of them sized for 99,999 gold, so the list drops by
-- priority (UI/List.lua's responsive columns): the character first — a per-character
-- file repeats one name on nearly every row — then the fee, the unit price and the
-- gross, and the type last. Date, item, quantity and the net figure never drop: they
-- are what a ledger row IS.
local COLUMNS = {
    { key = "when", titleId = "WHEN", width = 96, cell = "text", priority = 1 },
    { key = "kind", titleId = "KIND", width = 80, cell = "text", priority = 2 },
    { key = "item", titleId = "ITEM", width = 118, min = 118, flex = true,
      cell = "text", priority = 1 },
    { key = "qty", titleId = "QTY", width = 32, cell = "num", justify = "RIGHT",
      priority = 1 },
    { key = "unit", titleKey = "UI_LEDGER_COL_UNIT", titleFallback = "Unit",
      cell = "money", priority = 4 },
    { key = "gross", titleKey = "UI_LEDGER_COL_GROSS", titleFallback = "Gross",
      cell = "money", priority = 3 },
    { key = "fee", titleKey = "UI_LEDGER_COL_FEE", titleFallback = "Fee",
      cell = "money", priority = 5 },
    { key = "net", titleKey = "UI_LEDGER_COL_NET", titleFallback = "Net",
      cell = "money", priority = 1 },
    { key = "who", titleKey = "UI_LEDGER_COL_WHO", titleFallback = "Character",
      width = 76, cell = "text", priority = 6 },
}

-- The money columns, as a set: `bind` writes these through the widget's own
-- trusted formatter and every other column through the sanitized route.
local MONEY_COLUMNS = { unit = true, gross = true, fee = true, net = true }

-- The columns the search box narrows on, hoisted to file scope: a table built
-- inside the filter loop would be one allocation per row per keystroke, over a set
-- the store bounds at a thousand.
local SEARCH_KEYS = { "item", "who", "kind" }

-- The four money CLASSES the summary band accounts for. A class with no local row
-- EVER reads "not recorded yet" and names what records it, instead of a zero.
-- Returns have no recorder, so their line is permanent.
local CLASS_TEXT = {
    sales = function()
        return label("UI_LEDGER_MISSING_SALES",
            "no sale has been recorded yet — sales are read from invoice mail.")
    end,
    purchases = function()
        return label("UI_LEDGER_MISSING_PURCHASES",
            "no purchase has been recorded yet — an auction-house purchase is recorded"
            .. " when you buy it or open its invoice mail.")
    end,
    fees = function()
        return label("UI_LEDGER_MISSING_FEES",
            "no fee or deposit has been recorded yet — invoices and the addon's"
            .. " posts record them.")
    end,
    returns = function()
        return label("UI_LEDGER_MISSING_RETURNS",
            "expired-auction returns are not recorded.")
    end,
}

local CLASS_ORDER = { "sales", "purchases", "fees", "returns" }

local function breakdownItemTitle()
    return label("UI_LEDGER_BREAKDOWN_ITEM", "This item, in this range")
end

local function breakdownCharTitle()
    return label("UI_LEDGER_BREAKDOWN_WHO", "Per character, in this range")
end

local function breakdownHintText()
    return label("UI_LEDGER_BREAKDOWN_HINT",
        "click a row to see that item on its own.")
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

local function movedText(inQty, outQty)
    return BBB.FormatLabel("UI_LEDGER_ITEM_MOVED_VALUE", "%d in, %d out", inQty, outQty)
end

local function charOverflowText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_LEDGER_WHO_MORE_ONE", "and %d more character", count)
    end
    return BBB.FormatLabel("UI_LEDGER_WHO_MORE_MANY", "and %d more characters", count)
end

-- The count reads in its own number ("1 row of 500", "6 rows of 500").
local function retentionText(days, rows, capacity)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_RETENTION_ONE",
            "%d row of %d kept here; an acknowledged row is dropped after %d days.",
            rows, capacity, days)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_RETENTION_MANY",
        "%d rows of %d kept here; an acknowledged row is dropped after %d days.",
        rows, capacity, days)
end

local function overflowNoneText()
    return label("UI_LEDGER_FOOTER_NO_OVERFLOW", "nothing has been dropped.")
end

local function overflowText(sent, lost)
    return BBB.FormatLabel("UI_LEDGER_FOOTER_OVERFLOW",
        "the oldest end was dropped to make room: %d already uploaded, %d never sent.",
        sent, lost)
end

local function consentUnknownText()
    return label("UI_LEDGER_FOOTER_CONSENT_UNKNOWN",
        "the desktop app has not told the addon about the transaction lane, so"
        .. " nothing leaves this computer.")
end

local function consentOffText()
    return label("UI_LEDGER_FOOTER_CONSENT_OFF",
        "entries stay on this computer. Turn the transaction lane on in the desktop"
        .. " app.")
end

local function consentOnText()
    return label("UI_LEDGER_FOOTER_CONSENT_ON", "the transaction lane is on.")
end

local function laneOffText()
    return label("UI_LEDGER_FOOTER_LANE_OFF",
        "transaction recording is switched off in the addon, so nothing new is"
        .. " being written.")
end

-- STANDALONE MODE's footer (Ledger.lua "Standalone mode"): no desktop app has ever
-- written this install, so the rows live in a local store that nothing uploads. Its
-- own count, because nothing in it is ever acknowledged — EVERY row there leaves after
-- the retention window, where the sentence above speaks only of acknowledged ones —
-- and nothing in it is dropped to make room; its own refusal, because a full local
-- store never makes room on its own (the player's clear below it does); and its own
-- consent line, because there is no lane to turn on and no app to turn it on in.
local function localKeptText(rows, capacity, days)
    if rows == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_ONE",
            "%d row of %d kept on this computer; a row is dropped after %d days, never to"
            .. " make room.", rows, capacity, days)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_MANY",
        "%d rows of %d kept on this computer; a row is dropped after %d days, never to"
        .. " make room.", rows, capacity, days)
end

local function localFullText(count)
    if count == 1 then
        return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
            "%d more row could not be recorded because the ledger on this computer is"
            .. " full.", count)
    end
    return BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
        "%d more rows could not be recorded because the ledger on this computer is"
        .. " full.", count)
end

local function standaloneText()
    return label("UI_LEDGER_FOOTER_STANDALONE",
        "running without the desktop app: transactions are recorded on this computer,"
        .. " and nothing is shared.")
end

-- Once a desktop app connects, what standalone mode recorded stays as history beside
-- the store the app drains, and the retention line says how much of it there is.
local function localHistoryText(rows)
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
local function clearOlderOneText()
    return label("UI_LEDGER_LOCAL_CLEAR_OLDER_ONE", "Clear 1 older row")
end
local function clearOlderText(count)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_OLDER", "Clear %d older rows", count)
end
local function clearAllOneText()
    return label("UI_LEDGER_LOCAL_CLEAR_ALL_ONE", "Clear the 1 row")
end
local function clearAllText(count)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_ALL", "Clear all %d rows", count)
end
local function clearAgainText(count)
    return BBB.FormatLabel("UI_LEDGER_LOCAL_CLEAR_AGAIN", "Press again to clear %d", count)
end
local function clearNoneOlderText()
    return label("UI_LEDGER_LOCAL_CLEAR_NONE_OLDER", "No older rows")
end
local function clearNoneWhyText()
    return label("UI_LEDGER_LOCAL_CLEAR_NONE_WHY",
        "Every row kept is inside this range. Choose a shorter range to clear the older"
        .. " ones.")
end
local function clearTipText()
    return label("UI_LEDGER_LOCAL_CLEAR_TIP",
        "Clears the rows older than the range chosen above and keeps the ones listed."
        .. " With Everything kept chosen, it clears them all.")
end

-- The three capability faults spec 06 §9.11 names, each with its own sentence.
local FAULT_TEXT = {
    ledger_unkeyable_no_server_clock = function(count)
        return BBB.FormatLabel("UI_LEDGER_FAULT_NO_CLOCK",
            "%d invoice(s) could not be recorded: the game's server clock did"
            .. " not answer.", count)
    end,
    ledger_invoice_arity = function(count)
        return BBB.FormatLabel("UI_LEDGER_FAULT_ARITY",
            "%d mail(s) reported an invoice the addon cannot read — /bbb probe has"
            .. " the detail.", count)
    end,
    ledger_temp_invoices_seen = function(count)
        return BBB.FormatLabel("UI_LEDGER_FAULT_TEMP",
            "%d placeholder invoice(s) were seen and deliberately not booked.", count)
    end,
}

local FAULT_ORDER = {
    "ledger_unkeyable_no_server_clock",
    "ledger_invoice_arity",
    "ledger_temp_invoices_seen",
}

local function faultsClearText()
    return label("UI_LEDGER_FAULT_NONE",
        "the game reported nothing the addon could not record.")
end

-- The one figure that can be negative. `BBB:FormatMoney` refuses a negative by
-- contract, so the sign is a WORD on its own row rather than a minus faked into the
-- number: a money string that lost its sign would read as a profit.
local function netDownText() return label("UI_LEDGER_NET_DOWN", "down") end

local function storeUnreadableText()
    return label("UI_LEDGER_STORE_UNREADABLE",
        "this character's ledger could not be read.")
end

-- The list's empty view names WHICH emptiness it is. One sentence for all three
-- told a player with a full store and a narrow range that they had never traded.
local function emptyRangeText()
    return label("UI_LEDGER_EMPTY_RANGE",
        "nothing was recorded in this range; a longer range reaches older rows.")
end

local function emptyFilterText()
    return label("UI_LEDGER_EMPTY_FILTER", "no row in this range matches the search.")
end

local function emptyNextText()
    return label("UI_LEDGER_EMPTY_NEXT",
        "sales, purchases and posts appear here as the game reports them.")
end

-- ── Where the money arithmetic lives ────────────────────────────────────────
--
-- NOT HERE, from ES-LED-25 on. This file used to carry `moneyOf` (the per-kind
-- direction rule), `summarize`, `itemBreakdown`, `characterBreakdown` and a
-- TRANSCRIBED copy of `Ledger.lua`'s buyer flag bit — and the Dashboard's own money
-- blocks would have had to carry a second copy of every one of them. Spec 06 §9.3
-- puts the arithmetic on the store: `BBB:LedgerSummary(filter)` hands back the four
-- summary figures, the classified rows, the per-item rollup, the per-character fold
-- and the daily net series, all in integer copper, and both surfaces render the same
-- answer because there is only one.
--
-- What stays here is DISPLAY: which column a figure lands in, how a kind is worded,
-- how a date is spelled, and what a range chip selects.

-- ── The view's state ────────────────────────────────────────────────────────

local view = {}

local function widgetsReady()
    return type(UI.List) == "function" and type(UI.Label) == "function"
        and type(UI.Frame) == "function" and type(UI.RowCache) == "function"
        and type(UI.MoneyText) == "function" and type(UI.Panel) == "function"
        and type(UI.Stack) == "function" and type(UI.TextBlock) == "function"
        and type(UI.Button) == "function"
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
--- live now: this file used to carry its own copies of all three, so a correction to
--- one surface's direction rule would have left the Dashboard confidently wrong
--- about the same sale. Feature-detected and pcall'd like every other read here.
local function ledgerSummary(filter)
    if type(BBB.LedgerSummary) ~= "function" then return nil end
    local ok, summary = pcall(BBB.LedgerSummary, BBB, filter)
    if ok and type(summary) == "table" then return summary end
    return nil
end

--- Has the desktop told the addon anything about the lane at all? The accessor is
--- ES-WIRE-33's and is FEATURE-DETECTED here, failing closed: an addon whose Bridge
--- predates it must say "nothing leaves this computer", never "granted".
local function syncAllowed()
    if type(BBB.LedgerSyncAllowed) ~= "function" then return nil end
    local ok, allowed = pcall(BBB.LedgerSyncAllowed, BBB)
    if not ok then return nil end
    return allowed == true
end

-- The two mail faults come from ES-LED-21's PUBLISHED accessor,
-- `BBB:MailInvoiceState()` (`Mail.lua`, the sole invoice observer), feature-detected
-- and pcall'd at CALL time so a build whose Mail.lua predates it degrades rather
-- than raising. It replaces the `BBB.ledgerFaults` table this file used to read: no
-- producer ever published that table, so the seam was a private contract with
-- nobody, and two sibling stories keeping two counters of the same faults is how a
-- footer comes to disagree with `/bbb probe`.
--
-- A fault whose producer has not shipped, or whose pass has never LOOKED (`api` is
-- `unread` until the first sweep), reads "not recorded yet" — nil — rather than 0,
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
-- `date()` is feature-detected and pcall'd like every other client call: it is
-- absent on a client running with a stripped environment, and a Date column that
-- raised would take the whole section with it. The degraded answer is the shared
-- relative-age ladder (`BBB:ScanAgeText`, Core.lua's promoted formatter), which
-- needs no client call at all — so the column degrades from an absolute stamp to a
-- relative one rather than to an empty cell.
--
-- An INSTANT, so it reads in the player's own local time: this is when the sale
-- happened on their clock, not a bucket index (the Dashboard's day buckets are the
-- ones formatted in UTC).
local WHEN_FORMAT = "%Y-%m-%d %H:%M"

local function whenText(at)
    local fn = _G.date
    if type(fn) == "function" then
        local ok, text = pcall(fn, WHEN_FORMAT, at)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    if type(BBB.ScanAgeText) == "function" then
        local ok, text = pcall(BBB.ScanAgeText, BBB, at)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

--- The Type column's word. The BUYER bit is resolved by the store — `row.buyer` off
--- `BBB:LedgerSummary` — rather than transcribed here: this file used to keep its own
--- copy of the flag constant, and a transcription is only ever as good as the test
--- that watches it.
local function kindText(row)
    if row.kind == "sale_invoice_observed" and row.buyer then
        return buyerKindText()
    end
    local resolver = KIND_TEXT[row.kind]
    if type(resolver) ~= "function" then return nil end
    local ok, text = pcall(resolver)
    if ok and type(text) == "string" then return text end
    return nil
end

--- The words for an item: the name the store kept, else the client's for its id, else
--- "item <id>". A row can carry an id and no name (a producer that had none, a name
--- the store refused as too long or with its name table full), and its Item cell
--- used to draw blank; while the client loads the item the section repaints on its
--- data, through the section's own notice debounce.
local function itemText(itemId, itemName)
    if type(itemName) == "string" and itemName ~= "" then return itemName end
    local id = tonumber(itemId)
    if id == nil then return nil end
    if type(UI.ItemName) == "function" then
        view.itemArrived = view.itemArrived or function() BBB:NotifyLedgerView() end
        local ok, name = pcall(UI.ItemName, id, view.itemArrived)
        if ok and type(name) == "string" then return name end
    end
    return BBB.FormatLabel("UI_LEDGER_ITEM_FALLBACK", "item %d", id)
end

--- The display row one CLASSIFIED row becomes: the store's own money figures, plus
--- the four things only a surface knows — the word for a kind, the words for its
--- item, the spelling of a date and the unit price a column divides out. Built ONCE
--- per data change, which is the half of the zero-allocation contract a structural
--- counter cannot see.
local function displayRow(row)
    local qty = row.qty
    local unit = nil
    if qty and qty > 0 and row.gross > 0 then
        unit = math.floor(row.gross / qty)
    end
    row.kindText = kindText(row)
    row.itemText = itemText(row.itemId, row.itemName)
    row.unit = unit
    row.whenText = whenText(row.at)
    return row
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
                if MONEY_COLUMNS[key] then
                    cell:SetCopper(record[key])
                elseif COLUMNS[c].cell == "num" then
                    cell:SetNumber(cache:Get(id, key))
                else
                    cell:SetUntrusted(cache:Get(id, key))
                end
            end
        end
    end

    -- Money and quantity columns sort on the NUMBER the row holds; everything else
    -- on the memoized display string. Sorting money as text would put 9c above 1g.
    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local rows, cache = self.rows, self.cache
        local numeric = MONEY_COLUMNS[key] or key == "qty" or key == "when"
        table.sort(self.index, function(a, b)
            local av, bv
            if key == "when" then
                av, bv = rows[a].at, rows[b].at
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
        return self:Reindex()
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

-- A frame's own measured size, or nil where the client has not laid it out yet: a
-- frame sized by anchors has no width until the client's first layout pass, and a
-- layout computed from a zero would stack every band in one corner.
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
local function placeSpan(region, parent, y)
    if type(region) ~= "table" then return false end
    if region._ledgerPoint == "SPAN" and region._ledgerY == y
        and region._ledgerParent == parent then
        return true
    end
    region._ledgerPoint, region._ledgerX, region._ledgerY = "SPAN", 0, y
    region._ledgerParent = parent
    call(region, "ClearAllPoints")
    call(region, "SetPoint", "TOPLEFT", parent, "TOPLEFT", 0, -y)
    return (call(region, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", 0, -y))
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
-- list draws it with, plus its head's own room: a hand-typed width is right for one
-- face at one size and cut the date column's own stamp on the face the owner plays
-- on. Measured on build and again on a scale broadcast, never on a refill: the list
-- rebuilds its column heads when the widths move, and a refill that moved them would
-- rebuild them on every paint.
--
-- The samples are the column's WORST strings: every kind word the store can carry,
-- a date and a quantity in each digit (the client's faces do not all draw digits at
-- one width), a full-length character name, and a typical item name for the flex
-- column's floor.
local COLUMN_PAD = 4
-- The head's sort arrow (UI/List.lua: 9 wide, 2 clear of the caption) sits at the
-- head's right edge whichever side the caption is on.
local HEAD_ARROW_ROOM = 11
local DATE_SAMPLE = "0000-00-00 00:00"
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

local function widestKind(probe)
    local widest = measure(probe, buyerKindText())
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
-- provider again so it re-lays the heads.
local function measureColumns()
    local body, num = view.probeBody, view.probeNum
    if body == nil or num == nil then return false end
    -- A client that measures nothing (a face not loaded yet) keeps the declared
    -- widths rather than collapsing every column to its pad.
    if measure(body, DATE_SAMPLE) <= 0 then
        clear(body)
        return false
    end
    local changed = false
    for i = 1, #COLUMNS do
        local column = COLUMNS[i]
        if column.cell ~= "money" then
            local content
            if column.key == "when" then
                content = widestDigits(body, DATE_SAMPLE)
            elseif column.key == "kind" then
                content = widestKind(body)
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
    -- Cleared AND hidden again: the sanitized route shows a region it writes, and a
    -- probe is never something the player sees.
    clear(body)
    clear(num)
    call(body, "Hide")
    call(num, "Hide")
    return changed
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- The mark a summary cell carries for a class no row has ever carried (rule 3 at the
-- head of this file): its "not recorded yet" line says why, and a 0 beside it would
-- claim the client looked and found nothing.
local function unrecordedText() return "—" end

local function paintSummary()
    local band = view.summary
    if band == nil then return false end
    local figures = view.figures or {}
    local seen = view.classesSeen or {}
    local anySeen = seen.sales or seen.purchases or seen.fees
    for i = 1, #SUMMARY_ORDER do
        local key = SUMMARY_ORDER[i]
        local cell = band.cells[key]
        if cell ~= nil then
            local copper = figures[key]
            -- Net is recorded once any of the three classes it is made of is.
            local unrecorded = not view.unreadable
                and ((key == "net" and not anySeen) or (key ~= "net" and not seen[key]))
            if unrecorded then
                put(cell.value, "SetResolver", unrecordedText)
                clear(cell.sign)
            elseif type(copper) == "number" then
                if copper < 0 then
                    put(cell.value, "SetCopper", -copper)
                    put(cell.sign, "SetResolver", netDownText)
                else
                    put(cell.value, "SetCopper", copper)
                    clear(cell.sign)
                end
            else
                clear(cell.value)
                clear(cell.sign)
            end
        end
    end
    return true
end

local function paintMissing()
    local panel = view.missing
    if panel == nil then return false end
    local seen = view.classesSeen or {}
    local slot = 0
    for i = 1, #CLASS_ORDER do
        local key = CLASS_ORDER[i]
        -- An unreadable record has no class it can say was never recorded.
        if not seen[key] and not view.unreadable then
            slot = slot + 1
            put(panel.lines[slot], "SetResolver", CLASS_TEXT[key])
        end
    end
    for i = slot + 1, #panel.lines do clear(panel.lines[i]) end
    return true
end

local function drilledItem()
    return view.provider and view.provider.item or nil
end

local function paintItemPanel()
    local panel = view.itemPanel
    if panel == nil then return false end
    local itemKey = drilledItem()
    if itemKey == nil then
        -- The panel collapses with the drill-down, and it is CLEARED on the way
        -- down so it can never come back up still naming the last item; the hint
        -- that says how to open it stands under the list instead.
        clear(panel.name)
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
    for i = 1, #ITEM_FIELD_ORDER do
        local key = ITEM_FIELD_ORDER[i]
        local row = panel.rows[i]
        if row ~= nil then
            put(row.name, "SetResolver", ITEM_FIELD_TEXT[key])
            if key == "moved" then
                put(row.value, "SetUntrusted",
                    movedText(figures.inQty, figures.outQty))
            else
                -- The MAGNITUDE, for the reason the Net column renders one: the
                -- formatter refuses a negative, and the panel's own gross-in and
                -- gross-out rows are what say which way an item went.
                local copper = figures[key]
                if type(copper) == "number" then
                    put(row.value, "SetCopper", copper < 0 and -copper or copper)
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
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        local entry = entries[i]
        if entry == nil then
            clear(row.name)
            clear(row.value)
            clear(row.sign)
        else
            put(row.name, "SetUntrusted", entry.character)
            -- MAGNITUDE plus a word, the shape the summary band already uses: the
            -- formatter refuses a negative, and `LedgerSummary` orders this panel by
            -- |net|, so the biggest loss-maker sits at the top rendering the same
            -- money string the biggest earner would.
            local net = entry.net
            if net < 0 then
                put(row.value, "SetCopper", -net)
                put(row.sign, "SetResolver", netDownText)
            else
                put(row.value, "SetCopper", net)
                clear(row.sign)
            end
        end
    end
    if #entries > #panel.rows then
        put(panel.more, "SetUntrusted", charOverflowText(#entries - #panel.rows))
    else
        clear(panel.more)
    end
    return true
end

-- The hint under the list: how to open the breakdown, shown only while nothing is
-- drilled and there is a row to click.
local function paintHint()
    local hint = view.hint
    if hint == nil then return false end
    local rows = view.rangeRows and #view.rangeRows or 0
    if drilledItem() == nil and rows > 0 then
        put(hint, "SetResolver", breakdownHintText)
    else
        clear(hint)
    end
    return true
end

-- ── The full local store's clear press ──────────────────────────────────────
--
-- Offered where the footer says a full local store could not keep a row, and nowhere
-- else: it is that sentence's one action. Two presses, the Vendor history's rule: the
-- first arms with the count on screen, the second clears exactly the rows that count
-- named, and anything else — a range, the section hiding — stands it down. The second
-- press counts only once "Press again" has been on screen a moment and not for long:
-- a double-click is one intent, not two, and a press long after the arming is a new
-- first press.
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

local function paintClear()
    local row = view.clearRow
    local clear = row and row.clear
    if clear == nil then return false end
    local offered = clearOffered(view.state)
    local wasShown = row._offered == true
    row._offered = offered
    if not offered then
        view.clearArmed, view.clearArmedAt, view.clearArmedCount = nil, nil, nil
        call(row, "Hide")
        return wasShown
    end
    call(row, "Show")
    local before = view.since
    local count = localClearCount(before)
    view.clearScope = { before = before }
    if view.clearArmed then return not wasShown end
    if count == 0 then
        countedCaption(clear, clearNoneOlderText)
        call(clear, "SetReason", "UI_LEDGER_LOCAL_CLEAR_NONE_WHY", clearNoneWhyText())
        return not wasShown
    end
    call(clear, "SetReason", nil)
    if before == nil and count == 1 then
        countedCaption(clear, clearAllOneText)
    elseif before == nil then
        countedCaption(clear, function() return clearAllText(count) end)
    elseif count == 1 then
        countedCaption(clear, clearOlderOneText)
    else
        countedCaption(clear, function() return clearOlderText(count) end)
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
        countedCaption(view.clearRow.clear, function() return clearAgainText(count) end)
    end
end

local function paintFooter()
    local footer = view.footer
    if footer == nil then return false end
    local state = view.state
    if state == nil then
        put(footer.retention, "SetResolver", storeUnreadableText)
        clear(footer.overflow)
        put(footer.consent, "SetResolver", consentUnknownText)
        clear(footer.faults)
        return true
    end

    if state.standalone then
        put(footer.retention, "SetUntrusted", localKeptText(tonumber(state.rows) or 0,
            tonumber(state.localCapacity) or tonumber(state.capacity) or 0,
            tonumber(state.retainDays) or 0))
        local refused = tonumber(state.localRefused) or 0
        if refused > 0 then
            put(footer.overflow, "SetUntrusted", localFullText(refused))
        else
            put(footer.overflow, "SetResolver", overflowNoneText)
        end
    else
        local retention = retentionText(state.retainDays, state.rows, state.capacity)
        local history = tonumber(state.localRows) or 0
        if history > 0 then retention = retention .. " " .. localHistoryText(history) end
        put(footer.retention, "SetUntrusted", retention)

        local sent = tonumber(state.overflowSent) or 0
        local lost = tonumber(state.overflowLost) or 0
        if sent == 0 and lost == 0 then
            put(footer.overflow, "SetResolver", overflowNoneText)
        else
            put(footer.overflow, "SetUntrusted", overflowText(sent, lost))
        end
    end

    if not ledgerEnabled() then
        put(footer.consent, "SetResolver", laneOffText)
    elseif state.standalone then
        put(footer.consent, "SetResolver", standaloneText)
    else
        local allowed = syncAllowed()
        if allowed == nil then
            put(footer.consent, "SetResolver", consentUnknownText)
        elseif allowed then
            put(footer.consent, "SetResolver", consentOnText)
        else
            put(footer.consent, "SetResolver", consentOffText)
        end
    end

    local lines = {}
    for i = 1, #FAULT_ORDER do
        local word = FAULT_ORDER[i]
        local count = faultCount(word, state)
        if count ~= nil and count > 0 then
            lines[#lines + 1] = FAULT_TEXT[word](count)
        end
    end
    if #lines == 0 then
        put(footer.faults, "SetResolver", faultsClearText)
    else
        put(footer.faults, "SetUntrusted", table.concat(lines, " "))
    end
    return true
end

-- The active chip wears the selection ground and the bright caption, the rest the
-- mid caption — the way `UI.TabBar` paints its own tabs, so the two chip rows in the
-- window read as one control.
local function paintChips()
    local chips = view.chips
    if chips == nil then return false end
    for i = 1, #RANGES do
        local chip = chips.buttons[RANGES[i].id]
        if chip ~= nil then
            local active = RANGES[i].id == view.range
            local texture = chip.selection
            if type(texture) == "table" then
                pcall(active and texture.Show or texture.Hide, texture)
            end
            put(chip.text, "Refresh", nil)
            local r, g, b, a = themeColor(active and "text.hi" or "text.mid")
            if r ~= nil then call(chip.text, "SetTextColor", r, g, b, a) end
        end
    end
    return true
end

local function paintMeta()
    local meta = view.meta
    if meta == nil then return false end
    local range = RANGE_BY_ID[view.range] or RANGE_BY_ID[DEFAULT_RANGE]
    local ok, rangeLabel = pcall(range.text)
    if not ok or type(rangeLabel) ~= "string" then
        clear(meta)
        return false
    end
    return put(meta, "SetUntrusted", metaText(rangeLabel,
        view.rangeRows and #view.rangeRows or 0))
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
-- The search box's magnifier is 18 units square with a 4-unit inset (UI/Widgets.lua's
-- UI.SearchBox), and the placeholder keeps clear of it.
local SEARCH_ICON_ROOM = 26
local CHIP_MIN_WIDTH = 56
local CHARACTER_PANEL_MIN = 220
-- The breakdown's side-by-side fallback where the client has not said how wide the
-- section is: the default well less the stack's scrollbar band.
local FALLBACK_WIDTH = 676
-- The list's floor: its head and five rows, and never less body than its own empty
-- view needs to say which emptiness it is (UI.StateView: a title row, two sentences).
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

-- The width the bands are laid out at: the stack's own width less the scrollbar
-- band it reserves. nil where the client has not laid the section out yet.
local function contentWidth()
    local stack = view.stack
    if stack == nil or type(stack.Width) ~= "function" then return nil end
    local ok, width = pcall(stack.Width, stack)
    width = ok and measured(width) or nil
    if width == nil then return nil end
    return width - scrollbarWidth()
end

local function stackHeight()
    local stack = view.stack
    if stack == nil or type(stack.Height) ~= "function" then return nil end
    local ok, height = pcall(stack.Height, stack)
    return ok and measured(height) or nil
end

-- The title row: the heading on the left, the meta right-aligned and bounded to
-- whatever the heading leaves it.
local function layoutTitle(width)
    local meta = view.meta
    if meta == nil then return end
    local room = (width or FALLBACK_WIDTH) - textWidth(view.heading)
        - themeSpace("lg", 12)
    local wanted = math.ceil(textWidth(meta)) + 1
    if wanted > room then wanted = math.floor(room) end
    setWidth(meta, wanted)
end

-- The chip row: every chip as wide as its caption plus padding, left to right, and
-- the search box at the right end, never over a chip.
local function layoutChips(width)
    local chips = view.chips
    if chips == nil then return end
    local gap = themeSpace("sm", 4)
    local pad = themeSpace("md", 8)
    local x = 0
    for i = 1, #RANGES do
        local chip = chips.buttons[RANGES[i].id]
        if chip ~= nil then
            local w = math.ceil(textWidth(chip.text)) + 2 * pad
            if w < CHIP_MIN_WIDTH then w = CHIP_MIN_WIDTH end
            setWidth(chip, w)
            setWidth(chip.text, w)
            place(chip, "TOPLEFT", chips, x, 0)
            x = x + w + gap
        end
    end
    local used = x - gap
    local search = view.list and view.list.search or nil
    if search == nil then return end
    local wanted = (width ~= nil and width < COMPACT_BELOW) and SEARCH_WIDTH_COMPACT
        or SEARCH_WIDTH
    if width ~= nil then
        local room = width - used - 2 * gap
        if wanted > room then
            wanted = room > SEARCH_WIDTH_MIN and math.floor(room) or SEARCH_WIDTH_MIN
        end
    end
    setWidth(search, wanted)
    setWidth(search.placeholder, wanted - SEARCH_ICON_ROOM - gap)
end

-- The summary band: four cells across, each a label over its figure, the sign word
-- after the figure where the cell has room and under it where it does not. The
-- band is as tall as its tallest cell.
local function layoutSummary(width)
    local band = view.summary
    if band == nil then return end
    local gap = themeSpace("md", 8)
    local w = width or FALLBACK_WIDTH
    local cellW = math.floor((w - (#SUMMARY_ORDER - 1) * gap) / #SUMMARY_ORDER)
    local rowSmall = themeRow("compact", 16)
    local tallest = 0
    for i = 1, #SUMMARY_ORDER do
        local cell = band.cells[SUMMARY_ORDER[i]]
        if cell ~= nil then
            local x = (i - 1) * (cellW + gap)
            setWidth(cell.name, cellW)
            place(cell.name, "TOPLEFT", band, x, 0)
            local y = textHeight(cell.name, rowSmall) + themeSpace("xs", 2)
            setWidth(cell.value, cellW)
            place(cell.value, "TOPLEFT", band, x, y)
            local valueH = textHeight(cell.value, rowSmall)
            local signW = math.ceil(textWidth(cell.sign))
            local h = y + valueH
            if signW > 0 then
                setWidth(cell.sign, signW + 1)
                local after = math.ceil(textWidth(cell.value)) + themeSpace("sm", 4)
                if after + signW <= cellW then
                    place(cell.sign, "TOPLEFT", band, x + after, y)
                else
                    place(cell.sign, "TOPLEFT", band, x, y + valueH)
                    h = h + textHeight(cell.sign, rowSmall)
                end
            end
            if h > tallest then tallest = h end
        end
    end
    band._height = tallest
end

-- One money value column inside a panel: the measured worst case, never more than
-- half the panel, so the field names always keep the other half.
local function valueColumn(inner)
    local width = UI.MONEY_COLUMN_FLOOR or 96
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, value = pcall(UI.MoneyColumnWidth)
        if ok and type(value) == "number" and value > 0 then width = value end
    end
    local half = math.floor(inner / 2)
    if width > half then width = half end
    return width
end

-- The per-item panel, laid out from what it is showing. Returns its height.
local function layoutItemPanel(panel, width)
    local pad = themeSpace("md", 8)
    local rowH = themeRow("compact", 16)
    local inner = width - 2 * pad
    local valueW = valueColumn(inner)
    local y = pad
    setWidth(panel.title, inner)
    place(panel.title, "TOPLEFT", panel, pad, y)
    y = y + textHeight(panel.title, rowH)
    setWidth(panel.name, inner)
    local nameH = textHeight(panel.name, 0)
    if nameH > 0 then
        place(panel.name, "TOPLEFT", panel, pad, y)
        y = y + nameH
    end
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        setWidth(row.name, inner - valueW - themeSpace("sm", 4))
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
    return y + pad
end

-- The per-character panel, the same way: name, the sign word, the magnitude.
local function layoutCharacterPanel(panel, width)
    local pad = themeSpace("md", 8)
    local gap = themeSpace("sm", 4)
    local rowH = themeRow("compact", 16)
    local inner = width - 2 * pad
    local valueW = valueColumn(inner)
    local signW = 0
    for i = 1, #panel.rows do
        local w = math.ceil(textWidth(panel.rows[i].sign))
        if w > signW then signW = w end
    end
    local signRoom = signW > 0 and (signW + gap) or 0
    local y = pad
    setWidth(panel.title, inner)
    place(panel.title, "TOPLEFT", panel, pad, y)
    y = y + textHeight(panel.title, rowH)
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        setWidth(row.name, inner - valueW - gap - signRoom)
        setWidth(row.value, valueW)
        if signW > 0 then setWidth(row.sign, signW) end
        local h = textHeight(row.name, 0)
        local valueH = textHeight(row.value, 0)
        if valueH > h then h = valueH end
        if h > 0 then
            if h < rowH then h = rowH end
            place(row.name, "TOPLEFT", panel, pad, y)
            place(row.value, "TOPRIGHT", panel, -pad, y)
            place(row.sign, "TOPRIGHT", panel, -(pad + valueW + gap), y)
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

-- A stack of text blocks (the "not recorded yet" lines, the footer): every block
-- that carries text, top to bottom, each as wide as the section, with a hairline of
-- leading between two sentences — a block is exactly as tall as its own text, so
-- blocks stacked edge to edge read as one run-on paragraph.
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

local layoutSection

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

layoutSection = function()
    local stack = view.stack
    if view.container == nil or stack == nil then return false end
    local width = contentWidth()
    layoutTitle(width)
    if width ~= nil then
        put(view.scope, "SetTextWidth", width)
        put(view.hint, "SetTextWidth", width)
    end
    layoutChips(width)
    layoutSummary(width)
    layoutLines(view.missing, width)
    layoutLines(view.footer, width)
    local breakdown = layoutBreakdown(width)
    view.listSpec.min = listFloor()

    local content = 0
    local ok, answer = pcall(stack.Reflow, stack)
    if ok and type(answer) == "number" then content = answer end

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
        list = slotH, listFloor = view.listSpec.min, breakdown = breakdown,
        compact = width ~= nil and width < COMPACT_BELOW,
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

--- Repaint the whole section from the store as it reads RIGHT NOW. ONE walk of the
--- store per paint, and it is `BBB:LedgerSummary`'s: reading a row unpacks a packed
--- string, so the summary, both breakdowns, the class band and the provider are all
--- served off the single answer rather than off five reads of the same rows.
---
--- The RANGE is applied by the store, not here. `classes` deliberately is not: it
--- answers "has this client ever recorded a purchase", which is a claim about the
--- client rather than about the last thirty days, and the summary accumulates it
--- over every stored row whatever the filter says.
function BBB:RefreshLedgerView()
    if view.container == nil then return false end
    view.state = ledgerState()

    local window = RANGE_BY_ID[view.range] or RANGE_BY_ID[DEFAULT_RANGE]
    local since = nil
    if window.seconds ~= nil and type(self.ServerNow) == "function" then
        local ok, now = pcall(self.ServerNow, self)
        if ok and type(now) == "number" and now > 0 then
            since = now - window.seconds
        end
    end

    view.since = since
    local summary = ledgerSummary({ since = since })
    -- A summary of nil is a record the addon could not read, and the list's empty view
    -- and the class lines must say that rather than "nothing has been recorded" — the
    -- rule the Dashboard's blocks follow over the same store.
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
        ranged[#ranged + 1] = displayRow(rows[i])
    end
    view.rangeRows = ranged

    if view.provider ~= nil then
        view.provider:Fill(ranged)
        reconcileSelection()
        if view.list ~= nil then view.list:SetProvider(view.provider) end
    end
    paintChips()
    paintMeta()
    paintSummary()
    paintMissing()
    paintItemPanel()
    paintCharacterPanel()
    paintHint()
    paintFooter()
    paintClear()
    layoutSection()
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
    paintItemPanel()
    paintHint()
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

--- A ledger row was admitted (Ledger.lua). A section on screen repaints on a short
--- debounce, so a sale booked while the player reads it appears without a section
--- switch. A hidden section repaints nothing: its activation reads the store again
--- when it is next shown.
function BBB:NotifyLedgerView()
    if view.container == nil or not shownNow() then return false end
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
--- the frame does, and two spellings of one column is what the shared catalog
--- exists to prevent.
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
            compact = layout.compact,
        } or nil,
    }
end

-- ── Building the section ────────────────────────────────────────────────────

--- One highlight texture on a chip, painted from the theme and hidden. Every step
--- is feature-detected and pcall'd: `CreateTexture` is a client call like any other
--- and a client that refuses it must cost the chip its highlight, not the section.
local function selectionTexture(frame)
    if type(frame) ~= "table" or type(frame.CreateTexture) ~= "function" then
        return nil
    end
    local ok, texture = pcall(frame.CreateTexture, frame, nil, "BACKGROUND")
    if not ok or type(texture) ~= "table" then return nil end
    pcall(texture.SetAllPoints, texture, frame)
    local r, g, b, a = themeColor("bg.active")
    if r ~= nil then pcall(texture.SetColorTexture, texture, r, g, b, a) end
    pcall(texture.Hide, texture)
    return texture
end

-- The chip row. Its chips are sized by `layoutChips` from their captions, and the
-- list's search box joins the row when the list is built.
local function buildChips(host)
    local height = themeRow("header", 22)
    local chips = UI.Frame(host, {
        height = height, point = { "TOPLEFT", host, "TOPLEFT", 0, 0 },
    })
    if chips == nil then return nil end
    chips.buttons = {}
    for i = 1, #RANGES do
        local spec = RANGES[i]
        local chip = UI.Button(chips, {
            kind = "ghost", width = CHIP_MIN_WIDTH, height = height,
            point = { "TOPLEFT", chips, "TOPLEFT", (i - 1) * CHIP_MIN_WIDTH, 0 },
            onClick = function() BBB:SetLedgerRange(spec.id) end,
        })
        if chip ~= nil then
            -- The caption is a LABEL child with its own resolver rather than the
            -- button's own `(key, fallback)` opts, which is `UI/Window.lua`'s nav-row
            -- pattern: a key handed through an opts field is invisible to the locale
            -- scanner and would ship orphaned with its fallback unchecked.
            chip.text = UI.Label(chip, {
                font = "body", color = "text.mid", justify = "CENTER",
                width = CHIP_MIN_WIDTH, point = { "CENTER", chip, "CENTER", 0, 0 },
            })
            put(chip.text, "SetResolver", spec.text)
            -- The selection ground, the way `UI.TabBar` paints its own: a ghost
            -- button has no fill by construction, so a chip that relied on one would
            -- have nothing to mark the active range with.
            chip.selection = selectionTexture(chip)
            chips.buttons[spec.id] = chip
            -- A HANDLE on the row as well as in the array, so the derived frame
            -- walk reaches the chip's caption: the walk follows non-underscore keys
            -- and an array under `buttons` is one table too deep for it.
            chips["range" .. i] = chip
        end
    end
    return chips
end

local function buildSummary(host)
    local band = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if band == nil then return nil end
    band.cells = {}
    band._height = 0
    for i = 1, #SUMMARY_ORDER do
        local key = SUMMARY_ORDER[i]
        local cell = {}
        -- Placed by `layoutSummary`; the build anchors every region somewhere so a
        -- region the layout has not reached yet is still one the client can place.
        cell.name = UI.Label(band, {
            font = "small", color = "text.mid", wrap = true, maxLines = 2, width = 120,
            point = { "TOPLEFT", band, "TOPLEFT", 0, 0 },
        })
        put(cell.name, "SetResolver", SUMMARY_TEXT[key])
        cell.value = UI.MoneyText(band, {
            mode = "table", width = 120, justify = "LEFT",
            point = { "TOPLEFT", band, "TOPLEFT", 0, 0 },
        })
        cell.sign = UI.Label(band, {
            font = "small", color = "text.mid", width = 40,
            point = { "TOPLEFT", band, "TOPLEFT", 0, 0 },
        })
        -- Handles on the BAND as well as in the array, so the derived frame walk
        -- reaches every one of them: the walk follows non-underscore keys and an
        -- array under `cells` is one.
        band["name" .. i] = cell.name
        band["value" .. i] = cell.value
        band["sign" .. i] = cell.sign
        band.cells[key] = cell
    end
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

local MISSING_NAMES = { "line1", "line2", "line3", "line4" }
local FOOTER_NAMES = { "retention", "overflow", "consent", "faults" }

local function buildItemPanel(parent)
    local panel = UI.Panel(parent, {
        width = FALLBACK_WIDTH, point = { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
    })
    if panel == nil then return nil end
    local pad = themeSpace("md", 8)
    panel.title = UI.Label(panel, {
        font = "head", color = "text.hi", wrap = true, maxLines = 2, width = 200,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
    put(panel.title, "SetResolver", breakdownItemTitle)
    panel.name = UI.Label(panel, {
        font = "body", color = "text.mid", wrap = true, maxLines = 2, width = 200,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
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
    return panel
end

local function buildCharacterPanel(parent)
    local panel = UI.Panel(parent, {
        width = CHARACTER_PANEL_MIN, point = { "TOPRIGHT", parent, "TOPRIGHT", 0, 0 },
    })
    if panel == nil then return nil end
    local pad = themeSpace("md", 8)
    panel.title = UI.Label(panel, {
        font = "head", color = "text.hi", wrap = true, maxLines = 2, width = 200,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
    put(panel.title, "SetResolver", breakdownCharTitle)
    panel.rows = {}
    for i = 1, CHARACTER_ROWS do
        local row = {}
        row.name = UI.Label(panel, {
            font = "small", color = "text.mid", wrap = true, maxLines = 2, width = 84,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
        })
        row.sign = UI.Label(panel, {
            font = "small", color = "text.mid", justify = "RIGHT", width = 28,
            point = { "TOPRIGHT", panel, "TOPRIGHT", -pad, -pad },
        })
        row.value = UI.MoneyText(panel, {
            mode = "table", width = 96,
            point = { "TOPRIGHT", panel, "TOPRIGHT", -pad, -pad },
        })
        panel.rows[i] = row
        panel["whoName" .. i] = row.name
        -- A HANDLE, like every other region here: the derived frame walk the price
        -- fences run follows non-underscore keys, and a cue reachable only through
        -- the `rows` array's closure would be invisible to it.
        panel["whoSign" .. i] = row.sign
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

-- The empty view the list shows, whose sentence names WHICH emptiness this is. Its
-- title is the shell's own empty title, read through the shell's model so the two
-- cannot word it differently — and the shell's ERROR title over a record the addon
-- could not read, which is not an empty one.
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
    local function filtered()
        if drilledItem() ~= nil then return true end
        local list = view.list
        if list == nil or type(list.Filter) ~= "function" then return false end
        local ok, text = pcall(list.Filter, list)
        return ok and type(text) == "string" and text ~= ""
    end
    return {
        titleResolver = function()
            local title = view.unreadable and errorTitle or emptyTitle
            if type(title) == "function" then return title() end
            return ""
        end,
        becauseResolver = function()
            if view.unreadable then return storeUnreadableText() end
            if (view.storedRows or 0) == 0 then
                local because = shell and shell.becauseResolver or nil
                if type(because) == "function" then return because() end
                return ""
            end
            if filtered() then return emptyFilterText() end
            return emptyRangeText()
        end,
        nextResolver = function()
            if view.unreadable then return "" end
            if (view.storedRows or 0) == 0 then return emptyNextText() end
            return ""
        end,
    }
end

-- The theme broadcast (A8-17): a scale change re-dresses every font, so the measured
-- columns are measured again and the section re-flows; a density change moves the
-- list's floor. Held by this file, because the registry holds its listeners weakly.
local themeListener = {
    OnThemeChanged = function(_, kind)
        if view.container == nil or view.list == nil then return end
        if (kind == nil or kind == "scale") and measureColumns()
            and view.provider ~= nil then
            pcall(view.list.SetProvider, view.list, view.provider)
        end
        scheduleLayout()
    end,
}

local function buildSection(container, win)
    view.container, view.window = container, win
    view.range = storedRange()
    view.layoutState = nil
    if not widgetsReady() then return true end

    -- THE SECTION SCROLLS rather than drawing its tail over the status bar: at the
    -- minimum window with an item drilled, the bands and the list's floor need more
    -- than the well has.
    local stack = UI.Stack(container, {
        gap = "sm", scroll = true,
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return true end
    container.stack, view.stack = stack, stack
    -- A ScrollFrame clips its scroll child on every client; saying so where the
    -- client publishes the call is what lets the layout census see it.
    call(stack.scrollFrame, "SetClipsChildren", true)
    local host = stack:Host()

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
    measureColumns()

    -- The title row: the heading, and the meta on the right.
    local titleRow = UI.Frame(host, {
        height = themeRow("nav", 24), point = { "TOPLEFT", host, "TOPLEFT", 0, 0 },
    })
    container.titleRow = titleRow
    container.heading = UI.Label(titleRow, {
        font = "head", color = "text.hi", point = { "LEFT", titleRow, "LEFT", 0, 0 },
    })
    put(container.heading, "SetResolver", titleText)
    container.meta = UI.Label(titleRow, {
        font = "small", color = "text.mid", justify = "RIGHT", width = 160,
        point = { "RIGHT", titleRow, "RIGHT", 0, 0 },
    })
    view.heading, view.meta = container.heading, container.meta
    stack:Add(titleRow, { height = themeRow("nav", 24) })

    container.scope = UI.TextBlock(host, {
        font = "small", color = "text.mid", maxLines = 3,
        point = { "TOPLEFT", host, "TOPLEFT", 0, 0 },
    })
    put(container.scope, "SetResolver", scopeText)
    view.scope = container.scope
    stack:Add(container.scope, { measure = true, gap = 0 })

    container.chips = buildChips(host)
    view.chips = container.chips
    if container.chips ~= nil then
        stack:Add(container.chips, { height = themeRow("header", 22), gap = "md" })
    end

    container.summary = buildSummary(host)
    view.summary = container.summary
    if container.summary ~= nil then
        stack:Add(container.summary, { measure = true, gap = "md" })
    end

    container.missing = buildLines(host, MISSING_NAMES, 2, "text.low")
    view.missing = container.missing
    if container.missing ~= nil then stack:Add(container.missing, { measure = true }) end

    -- The list's SLOT is the stack's one fill child, and the list is pinned inside it
    -- on all four corners, so it follows the slot the way it follows any frame it is
    -- pinned in (UI/List.lua's "follow").
    local slot = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    container.listSlot, view.listSlot = slot, slot
    view.provider = makeProvider()
    view.emptyState = emptyModel()
    local list = slot and UI.List(slot, {
        height = listFloor(), emptyState = view.emptyState,
        bg = "bg.panel", border = true,
        search = container.chips ~= nil, searchParent = container.chips,
        searchWidth = SEARCH_WIDTH,
        searchPoint = container.chips and { "RIGHT", container.chips, "RIGHT", 0, 0 },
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
        -- The box's own placeholder, and the full sentence on its hover.
        put(search.placeholder, "SetResolver", searchText)
        if type(UI.AttachTooltip) == "function" and type(UI.SearchPlaceholder) == "function" then
            pcall(UI.AttachTooltip, search, { captionFn = UI.SearchPlaceholder })
        end
    end

    container.hint = UI.TextBlock(host, {
        font = "small", color = "text.low", maxLines = 2,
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

    -- The full local store's clear press, under the footer sentence it answers, and
    -- hidden until that sentence is (`paintClear`): a hidden row takes no room.
    local rowHeight = themeRow("header", 22)
    local clearRow = UI.Frame(host, {
        height = rowHeight, point = { "TOPLEFT", host, "TOPLEFT", 0, 0 },
    })
    container.clearRow, view.clearRow = clearRow, clearRow
    if clearRow ~= nil then
        clearRow.clear = UI.Button(clearRow, {
            kind = "ghost", width = CLEAR_MIN_WIDTH, height = rowHeight,
            tooltipKey = "UI_LEDGER_LOCAL_CLEAR_TIP", tooltipFallback = clearTipText(),
            point = { "LEFT", clearRow, "LEFT", 0, 0 },
            onClick = function() pressClear() end,
        })
        call(clearRow, "Hide")
        stack:Add(clearRow, { height = rowHeight, gap = "xs" })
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

entry.badge = function()
    local state = view.state
    if type(state) ~= "table" then return nil end
    local lost = tonumber(state.overflowLost) or 0
    if lost > 0 then return "warn" end
    -- A full standalone store is a loss of the same kind: rows the game reported that
    -- this computer could not keep.
    if state.standalone and (tonumber(state.localRefused) or 0) > 0 then return "warn" end
    return nil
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
