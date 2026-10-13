-- UI/Shopping.lua — guided buying's surface, over two sources: the synced plan's
-- buy tasks, and the shopping lists the player builds IN GAME.
--
-- THE OWNER, 2026-09-25: "shopping lists should also be buildable in game", and the
-- in-game menus "work on there own and on the website". So the pane's rows are a
-- merged row model (`scopedTasks`): the resident plan's buy tasks, read-only, then the
-- lines of the player's own lists (ShoppingLists.lua), editable here — two rows for
-- one item where both carry it, never summed. The header above the list builds those
-- lists (the picker, New list, rename, reorder, a two-press delete, and an add box
-- that takes a drag or a shift-click; `/bbb shop add` is its chat half), and a local
-- line's editor sets its quantity and its FIXED max price, with the market line for
-- that one item — each figure through `BBB:ItemPriceQuote`, naming its source and age,
-- retracted when its window closes. A local line buys through the same four states
-- and the same Buy next, on AHBuy.lua's LOCAL lane (no plan, no task receipt; the
-- count lands on the line). Nothing here sends the player to the website.
--
-- NINE RULES DECIDE EVERY SHAPE IN THIS FILE.
--
-- 1. FOUR RENDER STATES, AND THE STATE IS ASKED, NEVER DERIVED HERE.
--    `BBB:AHBuyRenderState(taskUid, {searched=...})` (AHBuy.lua) is the single
--    answer to "which of spec 04 section 9.6's four states is this task in", and
--    this file consumes it. A second ladder here would be a second definition of
--    `unconfirmed`, which is the one state whose whole purpose is to stop a player
--    paying twice for something they may already have bought.
--
--      (a) idle        no task selected — status only, and NO value of any kind
--      (b) selected    a task, no search yet — item and quantity; a PLAN row shows no
--                      price, a local line its own max price and its market line
--      (c) active      searched — the task's own attributed numbers, and the
--                      current auction-house response backing the in-flight action
--      (d) unconfirmed an attempt whose window closed at `unknown` — the attempt's
--                      own facts, and NO directly-armed Buy affordance
--
--    State (b) is the deliberate one for a PLAN row. A quantity is identity; the
--    plan's CAP is a price carrying plan-delivered market attribution, so it waits
--    for the search the player asked for. A local line's max price is the player's
--    own figure, set on this pane, so it is shown where it is edited.
--
-- 2. EVERY VALUE REGION IS CLEARED, NOT MERELY HIDDEN. A hidden FontString keeps
--    the last string it was given, and the price fences this surface is gated by
--    walk frames rather than screens: they read a hidden region exactly as they read
--    a visible one. So each paint CLEARS every region the current state does not
--    render — money through `SetCopper(nil)`, counts through `SetNumber(nil)`, text
--    through the blank resolver — and a state that stops rendering a number takes
--    that number off the tree rather than off the screen. The action bar's context
--    line is one of those regions: `UI.ActionBar:SetContext` hides a field it is not
--    given and keeps its text, so this file clears the bar's fields itself. A mount
--    that is off screen is cleared the same way, because it is on the tree too.
--
-- 3. THE SURFACE DECIDES NOTHING. It renders what AHBuy.lua and AHSearch.lua
--    answer, and every affordance is a player press: the search, the buy, the
--    acknowledgement, the page load. No timer invokes any of them, and the Buy
--    affordance is a `UI.ConfirmButton`, so the protected call happens inside the
--    OnClick the player generated and nowhere else.
--
-- 4. THE SNAPSHOT IS DISCARDED WHEN THE VISIT ENDS. A listing table is a reading of
--    ONE auction-house response; the moment the auction house closes, that reading
--    describes nothing. `AUCTION_HOUSE_CLOSED` on this file's OWN frame drops it
--    (spec 04 section 9.2G) — an own frame rather than the addon's AceEvent
--    registry, because on the three Classic flavors `Scanner.lua` owns that event
--    through the Collectors fan-out and a second AceEvent handler would silently
--    replace the crawl's teardown.
--
-- 5. TWO MOUNTS, ONE STATE. The surface registers as a shell SECTION and as a dock
--    SURFACE, so a player reaches it from the nav rail and from the auction house —
--    and both views read one module-level selection. Two independent selections
--    would be two answers to "which task is armed", and `UI.ConfirmButton`'s own
--    `armedByTask` guard would then refuse the second view with no explanation. A
--    selection made outside a list (a Tasks jump, the other mount) is MIRRORED into
--    every list, so the highlight follows the state rather than the last click.
--
-- 6. NO BLIZZARD-OWNED FRAME IS TOUCHED. Every frame here is built under the
--    container this surface was handed. The dock decides where that container
--    lives; this file never reparents, re-anchors, shows or hides a frame it does
--    not own, and the suite walks the parent chain to say so.
--
-- 7. ONE ACTION BAR, AND A STOP STAYS ON IT UNTIL THE PLAYER MOVES. Every press
--    that spends money sits on the pane's `UI.ActionBar` (spec 2026-09-22 section
--    2.4). The confirm machinery writes the bar's state line and draws the
--    difference into its panel; this file writes only what the machinery cannot
--    know — the lane's own sentence for a stop the widget's catalog has no word for,
--    the search in flight, the attempt nobody confirmed — and it NEVER re-arms a
--    press that is waiting on the game or showing a stop. An incidental repaint (an
--    item name arriving, a bag update) is exactly what used to erase both.
--
-- 8. A PAINT NOBODY CAN SEE IS NOT PAID FOR. A mount that is off screen is marked
--    dirty and painted when it is shown; an item event for an item no row carries
--    repaints nothing; a burst of events costs one repaint. The explicit
--    `BBB:ShoppingRefresh()` stays synchronous, because every press expects its own
--    effect on screen when it returns.
--
-- 9. A PRICE IS READ FOR THE ONE ITEM THE PANE IS ABOUT, THROUGH THE QUOTE, AND IT
--    LEAVES WITH ITS WINDOW. The market line is the selected local line's item and
--    no other — never a list row, never an item the player did not put on a list —
--    read through `BBB:ItemPriceQuote` (Bridge.lua) and nothing under it
--    (tests/support/price_fence.lua's quote tier). Each figure names its source and
--    age (`UI.SourceAgeChip`, the tooltip's words); a pane showing one arms
--    `UI.ArmPriceRetraction`, so the figure is gone the moment its window closes, and
--    under the kill switch the quote answers nil and nothing is drawn. The max price a
--    press saves from it is a FIXED copper figure: the purchase gate is the number the
--    player saw, and nothing re-reads the market inside a click.
--
-- LOAD POSITION. Inside the UI block — after `UI\Window.lua`, whose section and dock
-- registries it registers into, and BEFORE `Locales\enUS.lua`, which is the block's
-- own rule: a label captured at module load is nil for the whole session and loud in
-- a test rather than frozen English on a translated client. Spec 04 section 9.1 put
-- this file after the locale table; the shipped TOC contract (test_ui_theme.lua's
-- UI-block assertion, and test_toc.lua's for the two record views) is the higher
-- authority and it puts every `UI\*.lua` inside one contiguous block. Every string
-- below resolves at CALL time either way.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time. See the load-position
-- note above; this is the shape every shipped UI file already uses.
local label = BBB.LocaleLabel

local SECTION_ID = "shopping"

-- ── Named quantities ────────────────────────────────────────────────────────

-- How many listing rows the detail pane may render at once: the chosen row plus a
-- comparison band. It is a BOUND rather than a page size, and the bound is the
-- point — spec 08 section 11.2's N-market class asks that a response carrying
-- thirty rows still renders only the rows belonging to the current validated task's
-- selection, because a surface that renders the whole response is a market table
-- however it was sourced. Fewer render where the pane is short (spec 2026-09-22
-- section 3.3's band-row rule); never more.
UI.SHOPPING_LISTING_ROWS = 5

-- The left pane's default width (spec 04 section 9.8a) and the band a player may
-- drag it inside. The default is what the pane opens at on an install that has
-- never been resized; the bounds are what a stored width is clamped to on READ, so
-- a hand-edited SavedVariables carrying 4000 opens at 480 rather than pushing the
-- detail pane off the window.
UI.SHOPPING_LIST_WIDTH = 320
UI.SHOPPING_LIST_MIN_WIDTH = 260
UI.SHOPPING_LIST_MAX_WIDTH = 480

-- The detail pane's floor beside the list (section 9.8a). A pane narrower than the
-- two together takes the compact layout instead of squeezing the detail.
UI.SHOPPING_DETAIL_MIN_WIDTH = 380

-- The height the wide dock mount declares, and the list's opening height before its
-- pane has been measured: a list that opened at zero would render no row however
-- many the provider counts.
UI.SHOPPING_LIST_HEIGHT = 320

-- The left pane's columns (spec 2026-09-22 section 3.3): the item flexes, and the
-- quantity and the status are MEASURED from the words they hold (the List's `sample`)
-- between these bounds, so a title keeps every unit the two do not need. The
-- quantity's 84 is its ceiling and the status's 72 the floor of its measurement; the
-- status may grow to its own ceiling for a language whose words are longer.
--
-- THE STATUS IS THE LAST OF THE THREE TO GO. It is the column that carries a row's
-- state ("No max price", "Bought"), and in the default 320-wide list a language whose
-- status words reach the ceiling (Spanish, Italian, Russian) left no room for it
-- beside the quantity: the whole column dropped, and with it every row's warning. So
-- the Max price column gives way first; then the item's name gives up to its own
-- floor (a cut name keeps its whole self on the row's hover, a cut status word has
-- none); then a status measured wider than SHOPPING_LIST_STATUS_KEEP narrows toward
-- it; then the quantity goes, and the status only after that.
UI.SHOPPING_LIST_QTY_WIDTH = 84
UI.SHOPPING_LIST_QTY_MIN_WIDTH = 40
UI.SHOPPING_LIST_STATUS_WIDTH = 72
UI.SHOPPING_LIST_STATUS_KEEP = 92
UI.SHOPPING_LIST_STATUS_MAX_WIDTH = 120
-- The item column's floor: its icon and about a dozen letters. 104 rather than 120, so
-- the 320-wide list holds a quantity and a status at its ceiling beside it. A list
-- with room to spare gives the name every unit the other two do not need.
UI.SHOPPING_LIST_ITEM_MIN_WIDTH = 104
-- The room the status column keeps before it, over the list's shared column gap of 4:
-- 8 in all. Every unit of it comes out of the item column.
UI.SHOPPING_LIST_STATUS_INSET = 4

-- Section 9.8a's row height. A one-line row: the name column ellipsises, nothing
-- else wraps.
UI.SHOPPING_LIST_ROW_HEIGHT = 20

-- The mode rule (spec 2026-09-22 section 3): a pane too narrow for both panes side by
-- side stacks the detail UNDER the list instead. The dock's 380-px companion is always
-- compact, and its inner width is the second number — which is also the narrowest the
-- detail pane is ever drawn, so "side by side" means the list's own floor, a gap, and
-- that width. The section's own table puts the 688-px well in the WIDE layout and the
-- 528-px one in the compact, which this threshold keeps (the section-wide "under 700"
-- would have put the default window's well in the compact one).
UI.SHOPPING_COMPACT_WIDTH = 356
UI.SHOPPING_WIDE_MIN_WIDTH = UI.SHOPPING_LIST_MIN_WIDTH + 8 + UI.SHOPPING_COMPACT_WIDTH

-- The compact stack's floor, and the list rows it prefers to keep (sections 2.8
-- and 3.3).
UI.SHOPPING_COMPACT_MIN_HEIGHT = 300
UI.SHOPPING_COMPACT_LIST_ROWS = 5

-- THE DOCK KEEPS ONE HEIGHT FOR A WHOLE VISIT (shopping-1). It used to declare what
-- the state on screen measured, so every selection resized the companion, moved its
-- tabs and slid the list under the pointer. The compact mount now declares the
-- tallest of what it has measured this visit, seeded with the room the detail of a
-- line being bought takes (its item, quantity, max price and market lines, the
-- presses, the outcome, three listing rows and the action bar with its sentence), and
-- the list takes whatever a lighter state leaves. Held under the room the dock has
-- (own.dockRoom): the screen's, and where the minimap stands in the dock's column only
-- what is under it, so the dock never covers the minimap; a state taller than that
-- takes the squeeze ladder instead of the dock growing over it.
UI.SHOPPING_COMPACT_DETAIL_BUDGET = 430

-- ── The listing table's closed column set (GAP-7) ───────────────────────────
--
-- A TASK-ATTRIBUTED COLUMN CHOICE, never a market table. Every one of the seven is
-- a projection of the CURRENT auction-house response backing the in-flight action,
-- or arithmetic over that response and the current task's own compiled cap — which
-- is exactly the pair docs/workflow-plans-design.md section 4.2 permits. The set is
-- CLOSED and lives here: a token stored by a newer build, or by a hand edit, is
-- dropped on read rather than rendered, because a column nobody wrote a cell for
-- would render an empty strip the player cannot explain.
UI.SHOPPING_COLUMNS = {
    "unitPrice", "total", "quantity", "timeLeft", "seller", "capHeadroom", "stacks",
}

-- What the pane shows on an install that has never chosen: the three the dock's
-- 356-px pane can hold side by side.
UI.SHOPPING_DEFAULT_COLUMNS = { "quantity", "unitPrice", "total" }

-- ── The left list's closed status vocabulary (section 9.6a) ─────────────────
--
-- The six tokens a NON-selected row may carry, and not one of them is a money
-- value. That is structural rather than promised: a run leaves at most one task in
-- flight, so a figure on any other row would be a live market-derived number with
-- no action to attribute it to — a market table assembled one search at a time.
UI.SHOPPING_RUN_STATUSES = {
    "not_searched", "under_cap", "none_at_cap", "own_only", "partial_sample",
    "blocked",
    -- A line on the player's own list with no max price: the run passes it by
    -- rather than searching for something it could never arm.
    "needs_cap",
}

-- ── Layout metrics (spec 2026-09-22 sections 1.3 and 3.3) ───────────────────
local LAYOUT = {
    TITLE_HEIGHT = 24,
    ITEM_HEIGHT = 24,
    ITEM_ICON = 20,
    LINE_HEIGHT = 20,
    -- A line row folded onto two lines: the second line starts this far down.
    SECOND_LINE = 18,
    FOLDED_HEIGHT = 36,
    PRESS_HEIGHT = 24,
    BAND_HEAD_HEIGHT = 18,
    BAND_ROW_HEIGHT = 20,
    STATE_HEIGHT = 72,
    -- The run strip. Wide: two rows level with the action bar's two (the press and
    -- the run's progress bar beside it, then the run's sentence), so the two press
    -- rows along the pane's foot share one baseline. Compact: the press lives in the
    -- header's press row, and the strip under the list holds only the sentence and
    -- the progress bar, and only while a run has one to show.
    STRIP_WIDE_HEIGHT = 48,
    STRIP_LINE_HEIGHT = 14,
    STRIP_BAR_HEIGHT = 4,
    PRESS_PADDING = 12,
    COMPACT_BAND_ROWS = 3,
    -- The bar's resting height (two `bar` rows) before it has been measured.
    BAR_HEIGHT = 48,
}

-- ── Client and shell reads, each feature-detected and pcall'd ───────────────

local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, a, b, c, d, e)
    if not ok then return false end
    if value == nil then return true end
    return value
end

local function ask(name, a, b, c)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value, second, third, fourth = pcall(fn, BBB, a, b, c)
    if not ok then return nil end
    return value, second, third, fourth
end

local function themeRow(token, fallback)
    local t = UI.Theme
    if type(t) == "table" and type(t.row) == "function" then
        local ok, value = pcall(t.row, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function themeSpace(token, fallback)
    local t = UI.Theme
    if type(t) == "table" and type(t.space) == "function" then
        local ok, value = pcall(t.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

-- The money column width every band money cell takes: MEASURED from the worst case
-- a column must hold (spec 2026-09-22 section 2.3), never a hand-typed number — the
-- 110 this file used to carry truncated a four-digit gold price.
local function moneyWidth()
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, width = pcall(UI.MoneyColumnWidth)
        if ok and type(width) == "number" and width > 0 then return width end
    end
    return 96
end

-- A region's rendered text width, or 0 for a region carrying nothing.
local function textWidth(region)
    if type(UI.TextWidth) ~= "function" or type(region) ~= "table" then return 0 end
    local ok, width = pcall(UI.TextWidth, region, 0)
    if ok and type(width) == "number" then return width end
    return 0
end

-- A frame's own width, or `fallback` where the client will not say.
local function frameWidth(frame, fallback)
    if type(frame) ~= "table" or type(frame.GetWidth) ~= "function" then return fallback end
    local ok, width = pcall(frame.GetWidth, frame)
    if ok and type(width) == "number" and width > 0 then return width end
    return fallback
end

-- A copper figure as the coin text every money surface shows, for a SENTENCE that
-- carries one (the quote line). The one formatter, so a figure in a sentence and
-- the same figure in a cell cannot come to disagree.
local function moneyText(copper)
    if type(BBB.FormatMoneyIcons) == "function" then
        local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
        if ok and type(text) == "string" then return text end
    end
    if type(BBB.FormatMoney) == "function" then
        local ok, text = pcall(BBB.FormatMoney, BBB, copper)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

-- THE FRAME CLOCK (`GetTime`), for the few instants this file stamps and compares.
-- `UI/Widgets.lua`'s freshness belt subtracts the instant a context declares from its
-- own `GetTime` read, so a reading stamped from `GetTimePreciseSec` — a different
-- series on the same client — would be a subtraction across two epochs, and a client
-- whose precise clock sits far below its frame clock would open stale for the session.
local function frameNow()
    local get = _G.GetTime
    if type(get) == "function" then
        local ok, value = pcall(get)
        if ok and type(value) == "number" then return value end
    end
    -- A client with no `GetTime` gives the widget's clock nil too, so its guard is
    -- skipped and nothing compares these two numbers. The precise clock is then only
    -- ever subtracted from itself, inside this file.
    local precise = _G.GetTimePreciseSec
    if type(precise) == "function" then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    return 0
end

-- The player's own gold. Their property, not market data (section 2 invariant 4),
-- read so a funds stop can show what the purse held when the pane was read beside
-- what it holds now.
local function playerMoney()
    local get = _G.GetMoney
    if type(get) ~= "function" then return nil end
    local ok, value = pcall(get)
    if ok and type(value) == "number" then return value end
    return nil
end

-- ── The sentences, one home each ────────────────────────────────────────────
--
-- Each is a one-line function so the literal key sits beside its literal fallback at
-- a resolver call, which is the only shape `test_locales.lua`'s scanner reads — and
-- so nothing is resolved at load, where the locale table does not exist yet.

local TEXT = {}

-- The closed column vocabularies, the diff mappings and the two acknowledgement
-- kinds, grouped so the main chunk stays under the client's 200-local ceiling.
local COLS, DIFF, ACK = {}, {}, {}

-- "In the list", not "on the left": the compact mount stacks the list ABOVE the pane.
function TEXT.pick()
    return label("SHOP_PICK_A_TASK", "Pick a task in the list to buy it.")
end

-- The same, over the player's own list, whose rows are items rather than tasks.
function TEXT.pickLine()
    return label("SHOP_PICK_A_LINE", "Pick an item to set its max price or buy it.")
end

-- The idle view's title. A state view draws its glyph beside its title, and a view
-- given no title draws that glyph alone.
function TEXT.pickTitle()
    return label("SHOP_PICK_TITLE", "Nothing selected")
end

-- The section's own name, on the window mount's title row: the nav rail's word, so a
-- row and the section it opens cannot come to be called two things.
function TEXT.title()
    return label("UI_NAV_SHOPPING", "Shopping")
end

-- The search in flight, on the bar's state line under the pending title (spec
-- 2026-09-22 section 3.3's loading state).
function TEXT.searching()
    return label("SHOP_SEARCHING", "searching the auction house…")
end

-- The bar's title away from the auction house: Auctioning's and Cancel scan's own
-- word for the same moment, so the three surfaces of one house say it alike. It
-- stands alone on the bar; the greyed Search press (and the guided row's try press)
-- carry what to do on their hover (AHBuy.lua's own "open the auction house first",
-- resolved a second time rather than re-minted).
function TEXT.houseClosedTitle()
    return label("AUC_TITLE_CLOSED", "Auction house closed")
end

-- The button captions, published through `UI.ShoppingCaption` below and passed to
-- the buttons as a (key, fallback) pair at build. Both spellings are needed and
-- neither is redundant: the widget's own `Refresh` resolves the pair at call time,
-- and the resolver here is the shape `test_locales.lua`'s scanner reads — a pair
-- handed to a setter as arguments is not a resolver call, so a key with only that
-- spelling would ship as an orphan nothing is proved to read.
local CAPTION = {
    SEARCH = function() return label("SHOP_SEARCH", "Search this item") end,
    TRY_AGAIN = function()
        return label("AH_BUY_TRY_AGAIN", "I checked my bags and mail — try again")
    end,
    RUN_START = function() return label("SHOP_RUN_START", "Run the list") end,
    RUN_STOP = function() return label("SHOP_RUN_STOP", "Stop") end,
    REDUCE = function()
        return label("SHOP_REDUCE_REMAINING", "Reduce remaining to what I have")
    end,
    ALREADY_STOCKED = function()
        return label("SHOP_ALREADY_STOCKED", "I already have these")
    end,
    ACK_OVER_DELIVERY = function()
        return label("SHOP_ACK_OVER_DELIVERY", "Buy the whole stack anyway")
    end,
    ACK_CAP_STALE = function()
        return label("SHOP_ACK_CAP_STALE", "Use this older max price anyway")
    end,
    -- The player's own lists: the header's presses and the line editor's.
    NEW_LIST = function() return label("SHOP_LIST_NEW", "New list") end,
    RENAME = function() return label("SHOP_LIST_RENAME", "Rename") end,
    DELETE = function() return label("SHOP_LIST_DELETE", "Delete") end,
    MOVE_UP = function() return label("SHOP_LIST_MOVE_UP", "Move up") end,
    MOVE_DOWN = function() return label("SHOP_LIST_MOVE_DOWN", "Move down") end,
    SAVE = function() return label("SHOP_LIST_SAVE", "Save") end,
    CANCEL = function() return label("SHOP_LIST_CANCEL", "Cancel") end,
    COPY = function() return label("SHOP_LIST_COPY", "Copy to my lists") end,
    USE_MARKET = function() return label("SHOP_USE_MARKET", "Use market value") end,
    USE_BUYOUT = function() return label("SHOP_USE_BUYOUT", "Use min buyout") end,
    RESET_BOUGHT = function() return label("SHOP_RESET_BOUGHT", "Reset bought") end,
    REMOVE_LINE = function() return label("SHOP_REMOVE_LINE", "Remove from list") end,
}

--- The caption a button on this surface carries, or nil for an id this build does
--- not ship. nil rather than the id, for the reason `UI.ColumnLabel` gives: a
--- caption reading "SEARCHH" is a typo shipped to a player.
function UI.ShoppingCaption(id)
    local entry = type(id) == "string" and CAPTION[id] or nil
    if not entry then return nil end
    return entry()
end

-- "Load page N", the press a wrong-page stop offers (spec 2026-09-22 section 2.4).
-- One-based, the page the player can see; the lane counts from zero.
function TEXT.loadPage(page)
    return BBB.FormatLabel("SHOP_LOAD_PAGE", "Load page %d", (tonumber(page) or 0) + 1)
end

function TEXT.each()
    return label("SHOP_COL_EACH", "Unit price")
end

function TEXT.total()
    return label("SHOP_COL_TOTAL", "Total")
end

function TEXT.capLabel()
    return label("SHOP_CAP_LABEL", "Max price each")
end

-- The plan's ceiling on the whole purchase, beside its figure on the cap line, and
-- the sentence for a reading every stack of which it rules out.
function TEXT.ceilingLabel()
    return label("SHOP_CAP_TOTAL_LABEL", "Max total")
end

function TEXT.overCeiling(ceiling)
    return BBB.FormatLabel("SHOP_OVER_CEILING",
        "no listing fits the %s you set for the whole purchase", moneyText(ceiling) or "")
end

-- The same, said of a sample: the rows past the window were never read, and a
-- smaller stack among them may fit.
function TEXT.overCeilingSample(ceiling)
    return BBB.FormatLabel("SHOP_OVER_CEILING_SAMPLE",
        "no listing checked so far fits the %s you set for the whole purchase",
        moneyText(ceiling) or "")
end

function TEXT.notSearched()
    return label("SHOP_NOT_SEARCHED", "Not searched yet.")
end

-- ── The player's own lists (owner 2026-09-25, "shopping lists should also be
--    buildable in game") ─────────────────────────────────────────────────────
--
-- Every sentence says what to do IN GAME. None sends the player to the website to
-- build anything, and none says the list goes anywhere: it stays on this computer.

function TEXT.allLists() return label("SHOP_PICK_ALL_LISTS", "All lists") end
function TEXT.syncedLists() return label("SHOP_PICK_SYNCED", "Synced lists") end

-- The picker's own row for one of the player's lists: its name and how many items
-- are on it.
function TEXT.pickEntry(name, count)
    return BBB.FormatLabel("SHOP_PICK_ENTRY", "%s (%d)", name, count)
end

function TEXT.defaultListName() return label("SHOP_LIST_DEFAULT_NAME", "Shopping list") end
function TEXT.namePlaceholder() return label("SHOP_LIST_NAME_PLACEHOLDER", "Name the list") end
function TEXT.nameLabel() return label("SHOP_LIST_NAME_LABEL", "List name") end

-- What a Move up or Move down press did, said on the header: the order it changes is
-- the picker's, which is closed while the press is made.
function TEXT.moved(name, position, count)
    return BBB.FormatLabel("SHOP_LIST_MOVED", "%s is now list %d of %d.", name, position,
        count)
end

-- A count of one takes its own sentence ("its 1 items" is not English), the locale
-- tables' `_ONE` convention.
function TEXT.deleteConfirm(name, count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_LIST_DELETE_CONFIRM_ONE",
            "Delete %s and its %d item?", name, count)
    end
    return BBB.FormatLabel("SHOP_LIST_DELETE_CONFIRM",
        "Delete %s and its %d items?", name, count)
end

function TEXT.added(itemName, listName)
    return BBB.FormatLabel("SHOP_ITEM_ADDED", "Added %s to %s.", itemName, listName)
end

-- An add of an item the list already holds raises that line rather than adding one,
-- and says so with the line's new quantity.
function TEXT.raised(itemName, listName, qty)
    return BBB.FormatLabel("SHOP_ITEM_RAISED", "Raised %s on %s to %d.", itemName,
        listName, qty)
end

function TEXT.copied(count, listName)
    if count == 1 then
        return BBB.FormatLabel("SHOP_LIST_COPIED_ONE", "Copied %d item to your list %s.",
            count, listName)
    end
    return BBB.FormatLabel("SHOP_LIST_COPIED", "Copied %d items to your list %s.",
        count, listName)
end

function TEXT.copiedLists(count, lists)
    return BBB.FormatLabel("SHOP_LIST_COPIED_LISTS",
        "Copied %d items into %d new lists of yours.", count, lists)
end

function TEXT.copiedNoCap(count)
    return BBB.FormatLabel("SHOP_LIST_COPIED_NO_CAP",
        "%d of them came without a max price; set one before Buy next.", count)
end

function TEXT.copyNeedsHouse()
    return label("SHOP_LIST_COPY_AT_HOUSE", "Open the auction house to copy these lists.")
end

function TEXT.copyNothing()
    return label("SHOP_LIST_COPY_NOTHING", "Nothing on these lists is left to buy.")
end

function TEXT.onList(name)
    return BBB.FormatLabel("SHOP_LINE_ON_LIST", "On your list %s", name)
end

-- The other lists the same item is on, on a line of their own under the list's name
-- (a line, so it opens on a capital).
function TEXT.alsoOn(name)
    return BBB.FormatLabel("SHOP_LINE_ALSO_ON", "Also on %s", name)
end

-- One other list by name and a count for the rest: every name joined ran past the
-- pane in one cut line (shopping-12). The whole set is on the line's hover
-- (own.hoverAlsoOn).
function TEXT.alsoOnMore(name, more)
    return BBB.FormatLabel("SHOP_LINE_ALSO_ON_MORE", "Also on %s and %d more", name, more)
end

function TEXT.qtyLabel() return label("SHOP_EDIT_QTY", "Quantity") end
function TEXT.capEditLabel() return label("SHOP_EDIT_CAP", "Max price each") end
function TEXT.noCapPlaceholder() return label("SHOP_EDIT_CAP_NONE", "None yet") end
-- The example is written in the client's own coin marks, which the box reads.
function TEXT.capInvalid()
    local example = ask("FormatMoney", 124000) or "12g 40s"
    return BBB.FormatLabel("SHOP_EDIT_CAP_INVALID", "Type a price like %s, then press Enter.",
        example)
end
function TEXT.marketLabel() return label("SHOP_MARKET_VALUE", "Market value") end
function TEXT.buyoutLabel() return label("SHOP_LOWEST_BUYOUT", "Min buyout") end
function TEXT.noMarket()
    return label("SHOP_NO_MARKET_PRICE", "No market price for this item right now.")
end

function TEXT.capRatio(percent)
    return BBB.FormatLabel("SHOP_CAP_RATIO", "Your max price is %d%% of market value.",
        percent)
end

-- Where the line's own max price came from, and when the player set it.
TEXT.capBasis = {
    manual = function() return label("SHOP_CAP_BASIS_MANUAL", "your price") end,
    market = function() return label("SHOP_CAP_BASIS_MARKET", "from market value") end,
    buyout = function() return label("SHOP_CAP_BASIS_BUYOUT", "from min buyout") end,
    -- Copied from a synced list's own cap; its age is when that figure was read.
    synced = function() return label("SHOP_CAP_BASIS_SYNCED", "from your synced list") end,
}

function TEXT.localCapSource(basis, age)
    local word = (TEXT.capBasis[basis] or TEXT.capBasis.manual)()
    if type(age) ~= "string" or age == "" then return word end
    return BBB.FormatLabel("SHOP_CAP_SET_AGE", "%s · set %s", word, age)
end

-- Shared with AHBuy.lua's refusal for the same line, so its words move with that
-- file's (the copy pass carries both).
function TEXT.noCapYet()
    return label("SHOP_BUY_CAP_MISSING", "Set a max price for this line first.")
end

-- The title over a funds stop where the purse never held the cost.
function TEXT.fundsShortTitle()
    return label("SHOP_FUNDS_SHORT_TITLE", "Not enough gold")
end

function TEXT.draftPending()
    return label("SHOP_BUY_DRAFT", "Press Enter to save your changes first.")
end

-- A max price Enter could not save, still in its box: the press waits on the player
-- fixing it, and the reason under the box says what is wrong with it. "Press Enter to
-- save" there told a player who had just pressed Enter to press it again.
function TEXT.capRefusedBlock()
    return label("SHOP_BUY_CAP_REFUSED", "Fix the max price in the box first.")
end

-- WHY BUY NEXT IS GREYED OVER A READING WITH NOTHING TO BUY, on the press's hover (and
-- the guided row's try press's). Sentences of their own: the status column's chips
-- for the same two readings ("None at max", "Partial") name a row's state in a word,
-- and a hover that answered "why is this greyed?" with "Partial" said nothing. The
-- presses take the (key, fallback) pair (paintView), which the widget resolves at
-- hover time; these resolvers are the same pair in the one shape test_locales.lua's
-- scanner reads, as the CAPTION table's are.
TEXT.idle = {
    noneAtMax = function()
        return label("SHOP_BUY_NONE_AT_MAX", "Nothing is listed at your max price.")
    end,
    partial = function()
        return label("SHOP_BUY_PARTIAL", "Only part of the listings was checked.")
    end,
}

-- Shared with AHBuy.lua's refusal for the same line (see TEXT.noCapYet).
function TEXT.lineDone()
    return label("SHOP_BUY_LINE_DONE",
        "Everything on this line is bought. Raise the"
        .. " quantity or press Reset bought.")
end

-- The list's own empty view, in the two shapes an empty list can take.
function TEXT.emptyNoLists()
    return label("SHOP_EMPTY_NO_LISTS", "You have no shopping lists yet.")
end
function TEXT.emptyNoListsNext()
    return label("SHOP_EMPTY_NO_LISTS_NEXT",
        "Press New list, then drag an item onto it or shift-click one into the box above.")
end
function TEXT.emptyList()
    return label("SHOP_EMPTY_LIST", "Nothing is on this list yet.")
end
function TEXT.emptyListNext()
    return label("SHOP_EMPTY_LIST_NEXT",
        "Drag an item onto the list, or shift-click one into the box above it.")
end

-- ── The listing table's seven column heads ──────────────────────────────────
--
-- Two of the seven read out of the SHARED catalog (`UI.ColumnLabel`) because the
-- widget vocabulary already ships the word: one Qty column reads "Qty" in every
-- section, in every language. The other five are this surface's own words.
COLS.text = {
    unitPrice = TEXT.each,
    total = TEXT.total,
    quantity = function() return UI.ColumnLabel("QTY") end,
    timeLeft = function() return UI.ColumnLabel("TIME_LEFT") end,
    seller = function() return label("SHOP_COL_SELLER", "Seller") end,
    capHeadroom = function() return label("SHOP_COL_HEADROOM", "Under max") end,
    stacks = function() return label("SHOP_COL_STACKS", "Stacks") end,
}

--- The header a listing column carries, or nil for a token this build does not
--- ship. nil rather than the token, for the reason `UI.ColumnLabel` gives: a header
--- reading `capHeadroom` is a header nobody proof-read.
function UI.ShoppingColumnLabel(token)
    local entry = type(token) == "string" and COLS.text[token] or nil
    if not entry then return nil end
    return entry()
end

-- What each column is DRAWN as. The kind decides the cell's own refusal: a money
-- cell handed nil renders the muted glyph rather than a zero somebody reads as a
-- price, and a number cell does the same — which is what makes a column the
-- current client's read cannot fill honest rather than empty.
COLS.kind = {
    unitPrice = "money", total = "money", capHeadroom = "money",
    quantity = "number", stacks = "number",
    timeLeft = "text", seller = "text",
}

-- The non-money widths. A money column takes the MEASURED width (`moneyWidth`), so
-- no figure it must hold can be cut short.
COLS.width = {
    quantity = 40, stacks = 46, timeLeft = 72, seller = 96,
}

COLS.justify = {
    unitPrice = "RIGHT", total = "RIGHT", capHeadroom = "RIGHT",
    quantity = "RIGHT", stacks = "RIGHT", timeLeft = "LEFT", seller = "LEFT",
}

-- Which chosen column gives way first when the band is narrower than the player's
-- choice (spec 2026-09-22 section 6: no horizontal scroll anywhere). 1 never goes:
-- the listing's own count and its two prices ARE the action the bar is about to
-- take. A dropped column is cleared as well as hidden (rule 2).
COLS.priority = {
    unitPrice = 1, total = 1, quantity = 1,
    seller = 2, capHeadroom = 2, timeLeft = 3, stacks = 3,
}

local function columnWidth(token)
    if COLS.kind[token] == "money" then return moneyWidth() end
    return COLS.width[token] or 80
end

-- The client's own time-left enum, rendered as a WORD. A bare 1..4 on a money
-- screen is a number the player has to decode. The legacy row read carries no
-- time-left field at all, so the cell renders its own blank there — the honest
-- answer for a column this generation's response does not fill.
COLS.timeLeft = {
    function() return label("SHOP_TIME_SHORT", "under 30 min") end,
    function() return label("SHOP_TIME_MEDIUM", "30 min – 2 h") end,
    function() return label("SHOP_TIME_LONG", "2 – 12 h") end,
    function() return label("SHOP_TIME_VERY_LONG", "over 12 h") end,
}

-- ── The list's status words ─────────────────────────────────────────────────
--
-- The run's closed set (section 9.6a) and the row states around it, each a word of
-- chip length: the column is measured from the longest of them in the player's
-- language, and "something under your cap" never fitted a list beside a title.
-- `not_searched` deliberately reuses the shipped "waiting" key rather than minting
-- a second word for one state.
COLS.status = {
    not_searched = function() return label("SHOP_STATUS_WAITING", "Waiting") end,
    under_cap = function() return label("SHOP_STATUS_UNDER_CAP", "Under max") end,
    none_at_cap = function() return label("SHOP_STATUS_NONE_AT_CAP", "None at max") end,
    own_only = function() return label("SHOP_STATUS_OWN_ONLY", "Yours only") end,
    partial_sample = function() return label("SHOP_STATUS_PARTIAL", "Partial") end,
    blocked = function() return label("SHOP_STATUS_BLOCKED", "Blocked") end,
    needs_cap = function() return label("SHOP_STATUS_NO_CAP", "No max price") end,
    -- The row states a run does not write: the selected row's own, a skip, and a line
    -- bought in full.
    waiting = function() return label("SHOP_STATUS_WAITING", "Waiting") end,
    selected = function() return label("SHOP_STATUS_SELECTED", "Selected") end,
    searched = function() return label("SHOP_STATUS_SEARCHED", "Searched") end,
    unconfirmed = function() return label("SHOP_STATUS_UNCONFIRMED", "Unconfirmed") end,
    skipped = function() return label("SHOP_STATUS_SKIPPED", "Skipped") end,
    bought = function() return label("SHOP_STATUS_BOUGHT", "Bought") end,
}

-- Each word as the badge draws it: its tone (the state's glyph and hue beside the
-- word, so a status never rests on hue alone) and its key, handed to the badge so a
-- row that changes word re-resolves at once. Every key is read through the resolvers
-- above as well.
--
-- A ROW NOBODY HAS SEARCHED YET WAITS IN THE INFO TONE, the shared status vocabulary's
-- own tone for "Waiting" (UI.StatusState). The muted tone's mark is a hyphen, and
-- beside the quantity column every row of a list read "0/40 - Waiting", a dash
-- between two figures rather than a mark.
COLS.badge = {
    not_searched = { "info", "SHOP_STATUS_WAITING", "Waiting" },
    waiting = { "info", "SHOP_STATUS_WAITING", "Waiting" },
    under_cap = { "ok", "SHOP_STATUS_UNDER_CAP", "Under max" },
    none_at_cap = { "muted", "SHOP_STATUS_NONE_AT_CAP", "None at max" },
    own_only = { "muted", "SHOP_STATUS_OWN_ONLY", "Yours only" },
    partial_sample = { "info", "SHOP_STATUS_PARTIAL", "Partial" },
    blocked = { "warn", "SHOP_STATUS_BLOCKED", "Blocked" },
    needs_cap = { "warn", "SHOP_STATUS_NO_CAP", "No max price" },
    selected = { "info", "SHOP_STATUS_SELECTED", "Selected" },
    searched = { "info", "SHOP_STATUS_SEARCHED", "Searched" },
    unconfirmed = { "warn", "SHOP_STATUS_UNCONFIRMED", "Unconfirmed" },
    skipped = { "muted", "SHOP_STATUS_SKIPPED", "Skipped" },
    bought = { "ok", "SHOP_STATUS_BOUGHT", "Bought" },
}

--- The chip a run status renders as, or nil for a token outside the closed set.
function UI.ShoppingStatusLabel(token)
    local entry = type(token) == "string" and COLS.status[token] or nil
    if not entry then return nil end
    return entry()
end

-- The longest status word in the player's language, which the List measures the
-- column from (its `sample`). Longest by characters: the List measures it in the
-- badge's face and holds it inside the column's floor and ceiling, so a word a few
-- units wider than another of the same length still fits.
function COLS.widestStatus()
    local widest, length = "", 0
    for _, word in pairs(COLS.status) do
        local text = word()
        local n = type(text) == "string" and #text:gsub("[\128-\191]", "") or 0
        if n > length then widest, length = text, n end
    end
    return widest
end

-- The longest quantity a row carries: "999/999" is the most a line's progress column
-- has to hold in practice, measured in the cell's own face.
function COLS.widestQty()
    return TEXT.listQuantity(999, 999)
end

function TEXT.runDone()
    return label("SHOP_RUN_DONE", "Every item on the list has been searched.")
end

function TEXT.skipped()
    return label("SHOP_SKIPPED", "Skipped. A later list can bring it back.")
end

-- The run's two figures, and the reason there are two. "N of M searched" is the
-- progress a player watches; the MEASURED milliseconds per task is what tells them
-- whether a two-hundred-line list is four minutes or twelve — and it is measured
-- rather than promised because the client's own query gate can only make a
-- predicted total worse.
function TEXT.runProgress(searched, total)
    return BBB.FormatLabel("SHOP_RUN_PROGRESS", "%d of %d searched", searched, total)
end

function TEXT.runPace(millis)
    return BBB.FormatLabel("SHOP_RUN_PACE", "%d ms each, measured", millis)
end

-- TWO SENTENCES FOR TWO DIFFERENT REFUSALS, because one of them cannot be counted
-- down. A pacing window frees itself and the player is owed the number of seconds;
-- a spent VISIT budget frees only when the auction house is reopened, and "0
-- seconds until it frees" over that state is a countdown to nothing.
function TEXT.runThrottled(seconds)
    if seconds == nil or seconds <= 0 then
        return label("SHOP_RUN_THROTTLED_VISIT", "This visit's auction house searches are"
            .. " spent. Close and reopen the auction house to continue.")
    end
    return BBB.FormatLabel("SHOP_RUN_THROTTLED",
        "The auction house is throttling searches. It frees in %d seconds.", seconds)
end

-- The quantity line, and the only place this surface formats one. `%d of %d` is the
-- shape spec 04 section 9.8a's progress column carries, so the left list and the
-- detail pane cannot disagree about what "remaining" means.
function TEXT.quantity(done, wanted)
    return BBB.FormatLabel("SHOP_QTY_PROGRESS", "%d of %d", done, wanted)
end

-- The same two figures in the list's Qty column, in the column's compact form ("12/40"
-- under "Qty"): the words "of" cost the column a third of its width, and the width
-- they took came out of the item's name and the status word (shopping-2).
function TEXT.listQuantity(done, wanted)
    return BBB.FormatLabel("SHOP_LIST_QTY", "%d/%d", done, wanted)
end

function TEXT.stock(count)
    return BBB.FormatLabel("SHOP_STOCK_HAVE", "you already have %d here", count)
end

-- The DISPLAYED remaining, and the only line the stock offset reaches. `%d of %d`
-- above it is the lane's own accounting; this is the player's own view of what is
-- left to buy after the reduction they pressed. Only the first may fire a completion.
function TEXT.remaining(count)
    return BBB.FormatLabel("SHOP_REMAINING", "%d still wanted", count)
end

-- The two questions an acknowledgement asks, and both name the LANE's own figures:
-- the stack it found against the remainder it exceeds, the cap's measured age
-- against the age the task declares.
function TEXT.overDelivery(count, remaining)
    return BBB.FormatLabel("SHOP_ACK_OVER_DELIVERY_WHY",
        "this listing is %d and you still need %d; buying it takes the extra.",
        count, remaining)
end

function TEXT.capStale(ageText, allowedText)
    return BBB.FormatLabel("SHOP_ACK_CAP_STALE_WHY",
        "your max price was read %s, past the %s this task allows.", ageText, allowedText)
end

-- THE COMMODITY LINE, AND IT SAYS WHOSE FIGURE IT IS (A5-1, the display half).
-- Between click one and the server's answer the lane holds only our ESTIMATE of the
-- fill, summed over the cached search; the server's `COMMODITY_PRICE_UPDATED` total
-- is the QUOTE, and it is the only figure click two may pay. The two are said in
-- different words so an estimate can never read as the auction house's price.
function TEXT.quoteServer(quantity, total, seconds)
    local money = moneyText(total) or ""
    if seconds == nil then
        -- A client that publishes no `GetQuoteDurationRemaining` has a deadline it
        -- will not state. Saying "0s left" there would be inventing one.
        return BBB.FormatLabel("SHOP_QUOTE_NO_CLOCK",
            "%d units · the auction house quoted %s · the game does not say for how long",
            quantity, money)
    end
    return BBB.FormatLabel("SHOP_QUOTE_SERVER",
        "%d units · the auction house quoted %s · %ds left", quantity, money, seconds)
end

function TEXT.quoteEstimate(quantity, estimate)
    return BBB.FormatLabel("SHOP_QUOTE_ESTIMATE",
        "%d units · estimated %s · the auction house has not quoted yet",
        quantity, moneyText(estimate) or "")
end

-- Why the standing quote cannot be paid yet, in the lane's own words and WITH the
-- detail the lane publishes beside the word (`reasonDetail`): a rise names both
-- figures, which is the whole of what the player has to decide on.
function TEXT.quoteBlocked(reason, detail)
    local text = ask("AHBuyRefusalText", reason, detail)
    if type(text) == "string" and text ~= "" then return text end
    return label("SHOP_QUOTE_WAITING", "waiting for the auction house to price this")
end

-- ── The blank resolver and the four clears ──────────────────────────────────
--
-- Hoisted once. A closure per cleared region would be an allocation on the path a
-- state change runs over every region on the surface.
local BLANK = function() return "" end

local function setResolver(region, fn)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then
        return false
    end
    return region:SetResolver(fn) and true or false
end

local function clearLabel(region)
    return setResolver(region, BLANK)
end

local function clearMoney(region)
    if type(region) ~= "table" or type(region.SetCopper) ~= "function" then
        return false
    end
    region:SetCopper(nil)
    return true
end

local function clearNumber(region)
    if type(region) ~= "table" or type(region.SetNumber) ~= "function" then
        return false
    end
    region:SetNumber(nil)
    return true
end

local function clearBlock(block)
    if type(block) ~= "table" then return false end
    if type(block.Clear) == "function" then
        block:Clear()
        return true
    end
    return clearLabel(block)
end

local function setShown(frame, shown)
    if type(frame) ~= "table" then return end
    call(frame, shown and "Show" or "Hide")
end

local function shownFlag(frame)
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- ── The task list ───────────────────────────────────────────────────────────

-- The item a buy task addresses, out of its action block's `itemKey` (`i:<id>` or
-- `i:<id>:<suffix>`): the base id, and the random-suffix id where the key names one.
-- A key this build cannot parse answers nil, and a nil id renders as identity-less
-- rather than as a guess. The suffix is never dropped: a search request carries it
-- as `suffixId`, and the search refuses a variant it cannot tell apart
-- (`item_key_ambiguous`) where a search of the base id would rank, and arm, any
-- variant under the cap. The block's own `variant` rides beside it as it stands,
-- because a variant named there beside an unsuffixed key is refused the same way.
local function itemIdOf(action)
    if type(action) ~= "table" or type(action.itemKey) ~= "string" then return nil end
    local id, suffix = action.itemKey:match("^i:(%d+):(%d+)$")
    if id == nil then id = action.itemKey:match("^i:(%d+)$") end
    return tonumber(id), tonumber(suffix)
end

-- Whether this character may see this task at all (spec 04 section 9.8's scope
-- filter, which is revalidation checks 3 and 3b applied at RENDER time). A task
-- scoped or assigned elsewhere is not presented here, because for a restock or a
-- crafting-deficit list that is the difference between buying reagents on the right
-- character and the wrong one.
--
-- FAIL CLOSED on a scope vocabulary this build does not know. The scope is read by
-- Bridge's `MatchesWorkflowScope`, the predicate the choke's gate 4 and AHBuy's
-- check 3 ask, so this list presents exactly the rows AHBuy will revalidate.
local function inScope(task)
    if type(task) ~= "table" or task.kind ~= "buy" then return false end
    if ask("MatchesWorkflowScope", task.scopeKind, task.scopeValue,
        task.scopeGameVersion) ~= true then
        return false
    end
    if task.assignedCharacter ~= nil then
        local name = ask("GetPlayerName")
        if type(name) ~= "string" or name ~= task.assignedCharacter then return false end
    end
    return true
end

-- ── The scoped task list, memoized per PLAN rather than per call ────────────
--
-- `BBB:WorkflowTasks()` hands out a fresh deep copy of every resident task, and this
-- file asks four different questions of the list on every paint. Asked per call, a
-- two-hundred-task plan cost a two-hundred-record copy PER ROW, which across a
-- two-hundred-step run is two and a half million table allocations. The list is a
-- function of the RESIDENT PLAN and of this character, so it is read once per plan
-- and dropped when the plan sequence moves.
local memo = { tasks = nil, byUid = nil, itemIds = nil }

-- THE VISIT'S OWN EPOCH, and the reason a REFUSAL is not memoized like an answer.
-- The plan choke hands out a buy block only while the auction house is open (its
-- gate 5), so a window opened on the Shopping section AWAY from the house is refused
-- every item id — and the memo used to keep that refusal as "this key cannot be
-- parsed" for the rest of the plan, which rendered every list row BLANK for the
-- whole session (the render harness caught it). A refusal is remembered only for the
-- visit state it was answered in; the house opening or closing moves the epoch.
local visitEpoch = 0

-- THE LIST THE PLAYER IS LOOKING AT: every row (`all`), the synced plan's rows
-- (`synced`), or one of the player's own lists (`local:<id>`). Session memory, and
-- only a FILTER over the one row model: a row keeps its uid, its selection and its
-- run status whichever list is showing it.
--
-- `own` is the one namespace this file's player-list half keeps its state and its
-- helpers in: the main chunk sits near the client's 200-local ceiling.
local own = { filter = "all", viewCache = nil, generationSeen = nil }

local function invalidateTasks()
    memo.tasks, memo.byUid, memo.itemIds, own.viewCache = nil, nil, nil, nil
end

-- ── The two sources, merged at the row model and never at the data layer ────
--
-- A PLAN row is a buy task out of the resident `WORKFLOW_PLAN` (read-only here,
-- every gate of the plan choke intact). A LOCAL row is a line on one of the player's
-- own lists (ShoppingLists.lua), editable in game. The same item on both stays TWO
-- rows with two caps and two counts, never summed: summing would fold a plan's
-- receipts into the player's own progress. A local row is shaped like a task on
-- purpose — `taskUid` is its line key (`L<list>.<line>`, which can never collide with
-- a plan's 26-character uid), `revision` the line's own edit counter, `progress` its
-- bought count — so the selection, the search, the run, the four render states and
-- the buy lane's pending rows all key it the way they key a task.

function own.planRows()
    local out = {}
    local tasks = ask("WorkflowTasks")
    if type(tasks) ~= "table" then return out end
    for _, task in ipairs(tasks) do
        if inScope(task) then
            task.source = "plan"
            task.listKey = "synced"
            out[#out + 1] = task
        end
    end
    table.sort(out, function(a, b)
        if a.displayOrder ~= b.displayOrder then
            return (a.displayOrder or 0) < (b.displayOrder or 0)
        end
        return tostring(a.taskUid) < tostring(b.taskUid)
    end)
    return out
end

function own.localRows()
    local out = {}
    local lists = own.lists()
    for _, list in ipairs(lists) do
        for _, line in ipairs(list.lines or {}) do
            out[#out + 1] = {
                source = "local",
                kind = "buy",
                taskUid = line.key,
                revision = line.rev,
                listId = list.id,
                listName = list.name,
                listKey = "local:" .. tostring(list.id),
                itemId = line.itemId,
                requestedQty = line.qty,
                progress = { qty = line.bought, requestedQty = line.qty },
                remaining = line.remaining,
                capCopper = line.capCopper,
                capBasis = line.capBasis,
                capSetAt = line.capSetAt,
            }
        end
    end
    return out
end

local function scopedTasks()
    -- A write to the player's own lists moves ShoppingLists.lua's counter, and the
    -- rows are rebuilt on the next read — so a line added by a press is selectable in
    -- the same press.
    if own.noteGeneration then own.noteGeneration() end
    if memo.tasks ~= nil then return memo.tasks end
    local out, byUid = own.planRows(), {}
    for _, row in ipairs(own.localRows()) do out[#out + 1] = row end
    for _, task in ipairs(out) do byUid[task.taskUid] = task end
    memo.tasks, memo.byUid = out, byUid
    return out
end

local function isLocal(task)
    return type(task) == "table" and task.source == "local"
end

-- The rows of the list the player is looking at, in the model's own order.
local function viewRows()
    local rows = scopedTasks()
    local filter = own.filter
    if filter == "all" then return rows end
    local held = own.viewCache
    if held ~= nil and held.source == rows and held.filter == filter then
        return held.rows
    end
    local out = {}
    for _, task in ipairs(rows) do
        if task.listKey == filter then out[#out + 1] = task end
    end
    own.viewCache = { source = rows, filter = filter, rows = out }
    return out
end

--- The buy rows this character may work — the plan's buy tasks in the plan's own
--- display order, then the lines of the player's own lists in the player's order.
---
--- A FRESH LIST over the memo's own records, so a caller that sorts or truncates
--- what it is handed cannot reorder the surface.
function BBB:ShoppingTasks()
    local out = {}
    for index, task in ipairs(scopedTasks()) do out[index] = task end
    return out
end

-- How many units the task asks for, read in the same falling order
-- `BBB:AHBuyRemaining` reads it in: two surfaces disagreeing about "40" is exactly
-- the drift one reading prevents.
local function requestedOf(task)
    local requested = tonumber(task.requestedQty)
    if requested == nil and type(task.progress) == "table" then
        requested = tonumber(task.progress.requestedQty)
    end
    return requested or 0
end

-- The larger of the plan's own progress and this session's, for the reason
-- `AHBuyRemaining` takes the same maximum: the plan chunk reaches the game only
-- after a `/reload`, so its figure is a constant for the whole session.
local function doneOf(task)
    local done = 0
    if type(task.progress) == "table" then done = tonumber(task.progress.qty) or 0 end
    local session = ask("AHBuySessionProgress", task.taskUid, task.revision)
    if type(session) == "number" and session > done then done = session end
    return done
end

local function taskByUid(uid)
    if type(uid) ~= "string" then return nil end
    scopedTasks()
    return memo.byUid and memo.byUid[uid] or nil
end

-- The item id a task addresses, read through the plan choke ONCE per task per plan.
-- `false` is the memoized "this build cannot parse the key". A REFUSAL (the house is
-- shut, the family is off) is remembered as `{ epoch }` and asked again once the
-- visit state has moved — never kept as if it were the key's own answer.
local function itemIdFor(uid)
    if type(uid) ~= "string" then return nil end
    -- A line on the player's own list names its item itself: no choke to ask.
    local row = taskByUid(uid)
    if isLocal(row) then return row.itemId end
    if memo.itemIds == nil then memo.itemIds = {} end
    local held = memo.itemIds[uid]
    if held ~= nil then
        if held == false then return nil end
        if type(held) == "number" then return held end
        if type(held) == "table" and held.epoch == visitEpoch then return nil end
    end
    local action = BBB:ShoppingAction(uid)
    if type(action) ~= "table" then
        memo.itemIds[uid] = { epoch = visitEpoch }
        return nil
    end
    local itemId = itemIdOf(action)
    memo.itemIds[uid] = itemId or false
    return itemId
end

-- ── Module state ────────────────────────────────────────────────────────────
--
-- One selection and one snapshot for the whole session, shared by both mounts
-- (rule 5). `snapshot` is the last COMPLETED search for the selected task and is
-- session memory only: nothing here is written to `db.global`, because an on-disk
-- per-item price table is precisely what this program may not write.
local selected = nil
local snapshot = nil
local views = {}

-- THE TWO ACKNOWLEDGEMENTS, AND THEY ARE SCOPED TO ONE LISTING TABLE. `ack` is the
-- yes the player has already given for the listing they are looking at, bound to
-- the task, its revision and the exact row table the refusal named; `ackPrompt` is
-- the question standing on screen right now. Session memory, like the snapshot:
-- a stored yes would be a standing permission this product does not grant.
local ack = nil
local ackPrompt = nil

-- WHAT THE QUOTE LINE LAST PUT ON SCREEN, and the reason click two can exist at
-- all. `BBB:AHBuyConfirm` compares the pair it is handed with the quote the client
-- is holding and refuses `quote_changed` when they differ, so passing the RENDERED
-- figures — rather than re-reading the lane inside the click — is what makes "never
-- confirm at a price the player has not seen" a property of this surface. Only the
-- SERVER's figure is ever recorded here: an estimate is not payable.
local quoteShown = nil

-- THE SEARCH IN FLIGHT for a task, so the bar can say "searching" while it runs.
local searchingUid = nil

-- THE STOP STANDING ON THE BAR: the lane's own refusal word and its detail from the
-- last revalidation that said no, so the bar can say it in the LANE's words (a wrong
-- page names the page; a risen quote names both figures) and offer the one press
-- that clears it, for as long as the press is still in review.
local stop = nil

-- A REFUSAL THE BAR KEEPS SAYING after the press that met it has settled: the lane's
-- one-attempt-at-a-time word, a quote that expired. The press re-arms at once, and
-- without this the sentence explaining why the last press did nothing would be gone
-- before the player read it.
local notice = nil

-- THE PURCHASE THE LANE IS OBSERVING for a press of ours, so the press can be told
-- what the lane concluded: `{ button, taskUid, attemptKey, row }`.
local watch = nil

-- THE RUN'S RESULT CACHE, AND IT IS SESSION MEMORY. Its entry is `{status, rowsRead,
-- numTotal, at}`: a closed status token and two READ-COVERAGE counts, no price and no
-- money value of any kind.
local runCache = {}
local runCacheCount = 0

-- The run itself, also per session. `token` is what the coordinator keys its ONE
-- pause call on.
local run = nil

-- How many view paints this session has run. A harness read: the refresh economy
-- (rule 8) is a property of paints, and a count is how a case says "that event
-- repainted nothing".
local paintCount = 0

--- The number of view paints this session has run, for the harness.
function UI.ShoppingPaintCount() return paintCount end

local function dropSnapshot()
    snapshot = nil
    -- The yes goes with the reading it answered, and so does the rendered quote.
    ack, ackPrompt, quoteShown = nil, nil, nil
end

-- ── The two stored preferences ──────────────────────────────────────────────
--
-- `db.profile.shopping` lives OUTSIDE `DB_DEFAULTS` on the `db.profile.ui`
-- precedent (UI/Window.lua rule 2): AceDB's logout sweep strips every field equal to
-- the running build's default, so a default-seeded column list would be deleted on
-- the way out and read back as "never chosen". The section is created on the FIRST
-- PLAYER WRITE and never before, and every read tolerates its absence.

local function profileSection()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "shopping")
    if not ok or type(section) ~= "table" then return nil end
    return section
end

-- Create-on-first-write, in ONE place, and its own pcall: `db.profile` can RAISE
-- while it is being evaluated, and this is reached from a click handler the client
-- does not wrap.
local function profileSectionForWrite()
    local section = profileSection()
    if section ~= nil then return section end
    local db = BBB.db
    if type(db) ~= "table" then return nil end
    local ok = pcall(function() db.profile.shopping = {} end)
    if not ok then return nil end
    return profileSection()
end

local COLUMN_SET = {}
for _, token in ipairs(UI.SHOPPING_COLUMNS) do COLUMN_SET[token] = true end

-- VALIDATED ON READ: the stored list came off disk and the surface has to render
-- SOMETHING. Unknown tokens and duplicates are dropped, and a list that validates to
-- nothing falls back to the shipped default.
local function validateColumns(stored)
    local out, seen = {}, {}
    if type(stored) ~= "table" then return nil end
    for _, token in ipairs(stored) do
        if type(token) == "string" and COLUMN_SET[token] and not seen[token] then
            seen[token] = true
            out[#out + 1] = token
        end
    end
    if #out == 0 then return nil end
    return out
end

--- The listing columns this player has chosen, in their own order. A FRESH list per
--- call, so a caller cannot rewrite the stored preference through it.
function BBB:ShoppingColumns()
    local section = profileSection()
    local chosen = section and validateColumns(section.columns) or nil
    if chosen ~= nil then return chosen end
    local out = {}
    for index, token in ipairs(UI.SHOPPING_DEFAULT_COLUMNS) do out[index] = token end
    return out
end

--- Store the player's column choice. Returns the list that was actually stored, or
--- nil where nothing valid was offered or the profile could not be written.
function BBB:SetShoppingColumns(tokens)
    local valid = validateColumns(tokens)
    if valid == nil then return nil end
    local section = profileSectionForWrite()
    if section == nil then return nil end
    section.columns = valid
    BBB:ShoppingRefresh()
    return valid
end

--- The left pane's width, clamped into section 9.8a's band on READ.
function BBB:ShoppingListWidth()
    local section = profileSection()
    local stored = section and tonumber(section.listWidth) or nil
    -- A nan compares false against every bound, so it takes the default rather
    -- than the clamp.
    if stored == nil or stored ~= stored then return UI.SHOPPING_LIST_WIDTH end
    if stored < UI.SHOPPING_LIST_MIN_WIDTH then return UI.SHOPPING_LIST_MIN_WIDTH end
    if stored > UI.SHOPPING_LIST_MAX_WIDTH then return UI.SHOPPING_LIST_MAX_WIDTH end
    return math.floor(stored)
end

--- The player's own resize, clamped before it is stored as well as on read.
function BBB:SetShoppingListWidth(width)
    local wanted = tonumber(width)
    if wanted == nil or wanted ~= wanted then return nil end
    if wanted < UI.SHOPPING_LIST_MIN_WIDTH then wanted = UI.SHOPPING_LIST_MIN_WIDTH end
    if wanted > UI.SHOPPING_LIST_MAX_WIDTH then wanted = UI.SHOPPING_LIST_MAX_WIDTH end
    wanted = math.floor(wanted)
    local section = profileSectionForWrite()
    if section == nil then return nil end
    section.listWidth = wanted
    BBB:ShoppingRefresh()
    return wanted
end

--- The selected task's uid, or nil.
function BBB:ShoppingSelection() return selected end

-- Declared here, defined with the views below: an edit of the selected line takes
-- down a press standing over the old line, and a new selection one standing over
-- any other task.
local abandonReviews

-- A stop or a notice belongs to ONE task. The player moving to another is the
-- player moving on from it, so neither may follow them.
local function forgetTaskState(uid)
    if stop ~= nil and stop.taskUid ~= uid then stop = nil end
    if notice ~= nil and notice.taskUid ~= uid then notice = nil end
end

--- Select a task. Selecting anything — including nothing — drops the snapshot: a
--- listing table read for one task says nothing about another.
function BBB:ShoppingSelect(taskUid)
    if taskUid ~= nil and type(taskUid) ~= "string" then return false end
    if taskUid ~= nil and taskByUid(taskUid) == nil then return false end
    if selected ~= taskUid then
        -- What the player was typing for the line they are leaving is settled onto
        -- THAT line first — never carried onto the one they picked.
        own.settleDrafts()
        selected = taskUid
        dropSnapshot()
        forgetTaskState(taskUid)
        -- AND SO MAY NOT ITS PRESS. A review standing over the task left behind is
        -- a press no paint of this task can clear: its stop just went, a search of
        -- this task never touches it, and it would hold the primary slot greyed
        -- over every row the player moves on to.
        abandonReviews(nil, taskUid)
        -- A delete question asked about one list does not stand over a row of another:
        -- under "All lists" the header's presses act on the selected row's list, so
        -- the question would name one list while Delete acted on the next.
        if own.confirmDelete ~= nil and own.contextListId() ~= own.confirmDelete then
            own.confirmDelete = nil
        end
    end
    BBB:ShoppingRefresh()
    return true
end

-- Whether the selected task has a completed search behind it (state (c)'s
-- condition).
local function searched()
    return type(snapshot) == "table" and snapshot.taskUid == selected
        and type(snapshot.result) == "table"
end

-- ── The player's own lists: what the header's and the editor's presses do ────
--
-- Every write goes through ShoppingLists.lua, which refuses a write past its caps
-- with a sentence and never truncates; the sentence lands on the header's message
-- line. None of these presses is economically consequential — they edit the
-- player's own words about what they want and what they would pay — so none of
-- them is a confirmation shape. The purchase is still Buy next, and a line edited
-- under an armed press STOPS it (AHBuy.lua's `list_changed`).

-- The header's message: the last add, copy or refusal, until the next press.
function own.say(text, kind)
    if type(text) == "string" and text ~= "" then
        own.message = { text = text, kind = kind or "ok" }
    else
        own.message = nil
    end
end

-- The player's lists, read ONCE per write: ShoppingLists.lua validates every line it
-- hands out, and a paint asks for the lists from several places (the rows, the picker,
-- the header, the empty view). Its session counter moves on every write, so the copy
-- held here is never older than the store. Read-only to every caller.
function own.lists()
    local generation = ask("ShoppingLocalGeneration")
    if own.listsCache ~= nil and own.listsGeneration == generation then
        return own.listsCache
    end
    local lists = ask("ShoppingLocalLists")
    if type(lists) ~= "table" then lists = {} end
    own.listsCache, own.listsGeneration = lists, generation
    return lists
end

function own.listById(listId)
    for index, list in ipairs(own.lists()) do
        if list.id == listId then return list, index end
    end
    return nil
end

function own.filterListId(filter)
    if type(filter) ~= "string" then return nil end
    return tonumber(filter:match("^local:(%d+)$"))
end

function own.hasPlanRows()
    for _, task in ipairs(scopedTasks()) do
        if task.source == "plan" then return true end
    end
    return false
end

-- The filter names a list that still exists, or it falls back to every list; a
-- selected line that was removed is let go of. Run on every refresh.
function own.settle()
    local filter = own.filter
    local listId = own.filterListId(filter)
    if (filter == "synced" and not own.hasPlanRows())
        or (listId ~= nil and own.listById(listId) == nil)
        or (filter ~= "all" and filter ~= "synced" and listId == nil) then
        own.filter, own.viewCache = "all", nil
    end
    if type(selected) == "string" and selected:match("^L%d+%.%d+$")
        and taskByUid(selected) == nil then
        selected = nil
        dropSnapshot()
    end
    -- A draft whose line is gone has nothing left to be saved onto.
    if own.capDraftKey ~= nil and taskByUid(own.capDraftKey) == nil then own.dropDrafts() end
    if own.qtyDraftKey ~= nil and taskByUid(own.qtyDraftKey) == nil then own.dropDrafts() end
    if own.confirmDelete ~= nil and own.listById(own.confirmDelete) == nil then
        own.confirmDelete = nil
    end
end

-- The client's own name for an item, or its id, for a sentence.
function own.itemName(itemId)
    local name = ask("AHSearchItemName", itemId)
    if type(name) == "string" and name ~= "" then return name end
    return "#" .. tostring(itemId)
end

-- The list an item added from the header goes on: the one showing, else the
-- selected line's, else the first, else a new one under the default name.
function own.targetList()
    local listId = own.filterListId(own.filter)
    if listId ~= nil then return listId end
    local row = taskByUid(selected)
    if isLocal(row) then return row.listId end
    local first = own.lists()[1]
    if first ~= nil then return first.id end
    return BBB:ShoppingLocalCreateList(TEXT.defaultListName())
end

-- The market figure a line's editor shows, read through the one quote the in-game
-- menus may read (Bridge.lua `ItemPriceQuote`), for the ONE item the pane is about.
-- nil when no price source is open — the kill switch, a closed window.
function own.quote(itemId)
    local quote = ask("ItemPriceQuote", itemId)
    if type(quote) ~= "table" then return nil end
    return quote
end

-- What an edit of the SELECTED line does to the pane: a press standing over the old
-- line stands down (it would stop on `list_changed` anyway), and a reading already
-- on screen is RE-RANKED under the new cap — arithmetic over the response the
-- player is looking at, never a new query.
function own.lineEdited(key)
    if key ~= selected then return end
    abandonReviews(key)
    ack, ackPrompt, quoteShown = nil, nil, nil
    if not searched() then return end
    local row = taskByUid(key)
    if not isLocal(row) then
        dropSnapshot()
        return
    end
    local result = snapshot.result
    local rows = {}
    for _, list in ipairs({ result.rows or {}, result.overCap or {} }) do
        for _, entry in ipairs(list) do
            local copy = {}
            for field, value in pairs(entry) do copy[field] = value end
            rows[#rows + 1] = copy
        end
    end
    local remaining = tonumber(row.remaining) or 0
    local eligible, overCap = ask("AHSearchRank", rows, {
        capCopper = row.capCopper,
        qty = remaining > 0 and remaining or row.requestedQty,
    })
    if type(eligible) ~= "table" then
        dropSnapshot()
        return
    end
    local copy = {}
    for field, value in pairs(result) do copy[field] = value end
    copy.rows, copy.overCap = eligible, overCap or {}
    local speaks = result.sortPinned and result.sortConfirmed and (tonumber(result.matched) or 0) > 0
    copy.soldOut = (#eligible == 0 and result.shapeProven and (result.whole or speaks))
        and true or false
    copy.skipReason = nil
    if #eligible == 0 and #copy.overCap > 0 then
        copy.skipReason = result.whole and "over_cap_only" or "over_cap_in_sample"
    end
    copy.coverageText = ask("AHSearchCoverageText", copy)
    copy.outcomeText = ask("AHSearchOutcomeText", copy)
    snapshot = { taskUid = key, result = copy, revision = row.revision,
        at = snapshot.at, funds = snapshot.funds }
end

-- The sentence the pane says for a greyed row: the press's own reason.
function own.blockText(block)
    local key = block and block[1]
    if key == "SHOP_BUY_DRAFT" then return TEXT.draftPending end
    if key == "SHOP_BUY_CAP_REFUSED" then return TEXT.capRefusedBlock end
    if key == "SHOP_BUY_CAP_MISSING" then return TEXT.noCapYet end
    if key == "SHOP_BUY_LINE_DONE" then return TEXT.lineDone end
    -- A plan row's block (`own.planBlock`): the lane's own sentence, by its key.
    return function() return label(key, block[2]) end
end

-- Why a PLAN row arms nothing whatever a reading says, as the greyed press's key and
-- English plus the lane's refusal word, or nil. The same fact AHBuy.lua's ladder
-- refuses on, said before the press rather than after it: a block the server
-- compiled `blocked` renders with no Buy affordance (spec 04 section 5.4), so the
-- row is informational — its sentence, a greyed press, and no search spent on an
-- item nothing will be bought for.
function own.planBlock(task, action)
    if type(action) ~= "table" or isLocal(task) then return nil end
    if action.blocked ~= nil then
        local why = type(action.blocked) == "table" and action.blocked.reason or nil
        local block
        if why == "no_qty_configured" then
            block = { "AH_BUY_NOT_BUYABLE_QTY",
                "this task sets no quantity, so nothing is bought for it" }
        elseif why == "no_cap_configured" or why == "cap_unresolved" then
            block = { "AH_BUY_NOT_BUYABLE_CAP",
                "this task has no max price to buy under, so nothing is bought for it" }
        else
            block = { "AH_BUY_NOT_BUYABLE", "nothing can be bought for this task" }
        end
        block.refusal = "not_buyable"
        return block
    end
    -- Bought in full: the lane refuses `nothing_remaining` (the local line's done
    -- state, for a task the player cannot raise or reset).
    if ask("AHBuyRemaining", task, action) == 0 then
        return { "AH_BUY_NOTHING_REMAINING",
            "you have already bought everything this task asked for",
            refusal = "nothing_remaining" }
    end
    return nil
end

-- Whether a row is bought in full: a local line by its own count, a plan task by the
-- lane's remainder (never the display-only stock offset). A plan task that declares
-- no quantity answers no remainder here and is not called done.
function own.boughtOut(task)
    if isLocal(task) then return (tonumber(task.remaining) or 0) <= 0 end
    return ask("AHBuyRemaining", task) == 0
end

-- A write's answer, told to the player: the refusal's sentence on the message line.
function own.answer(ok, code, sentence)
    if ok == nil then own.say(sentence or code, "error") end
    return ok, code, sentence
end

--- The list the pane is showing: "all", "synced" (the synced plan's buy tasks) or
--- "local:<id>" (one of the player's own lists).
function BBB:ShoppingListFilter() return own.filter end

--- Show one list. A selected row the new list does not carry is let go of.
function BBB:ShoppingPickList(filter)
    if filter ~= "all" and filter ~= "synced" then
        local listId = own.filterListId(filter)
        if listId == nil or own.listById(listId) == nil then return false end
    elseif filter == "synced" and not own.hasPlanRows() then
        return false
    end
    if own.filter ~= filter then
        own.filter, own.viewCache = filter, nil
        own.confirmDelete, own.editing, own.runRefusal = nil, nil, nil
        own.say(nil)
        local row = taskByUid(selected)
        if row ~= nil and filter ~= "all" and row.listKey ~= filter then
            BBB:ShoppingSelect(nil)
            return true
        end
    end
    BBB:ShoppingRefresh()
    return true
end

--- The picker's entries: every row, the synced plan's rows where a plan carries
--- any, and each of the player's own lists in their order, each with its count.
function BBB:ShoppingListChoices()
    local all = scopedTasks()
    local out = { { id = "all", label = TEXT.allLists(), count = #all } }
    local synced = 0
    for _, task in ipairs(all) do
        if task.source == "plan" then synced = synced + 1 end
    end
    if synced > 0 then
        out[#out + 1] = { id = "synced", label = TEXT.syncedLists(), count = synced }
    end
    for _, list in ipairs(own.lists()) do
        out[#out + 1] = { id = "local:" .. tostring(list.id), listId = list.id,
            name = list.name, label = list.name, count = #(list.lines or {}) }
    end
    return out
end

--- Make a new list and show it. Answers its id, or nil, the refusal word and its
--- sentence (which the header also says).
function BBB:ShoppingCreateList(name)
    local id, code, sentence = own.answer(BBB:ShoppingLocalCreateList(name))
    if id ~= nil then
        own.filter, own.viewCache, own.editing = "local:" .. tostring(id), nil, nil
        own.say(nil)
        local row = taskByUid(selected)
        if row ~= nil and row.listKey ~= own.filter then
            own.settleDrafts()
            selected = nil
            dropSnapshot()
        end
    end
    BBB:ShoppingRefresh()
    return id, code, sentence
end

function BBB:ShoppingRenameList(listId, name)
    local ok, code, sentence = own.answer(BBB:ShoppingLocalRenameList(listId, name))
    if ok then own.editing = nil; own.say(nil) end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

--- Delete a list and every line on it. The header asks twice before it calls this.
function BBB:ShoppingDeleteList(listId)
    local ok, code, sentence = own.answer(BBB:ShoppingLocalDeleteList(listId))
    if ok then
        own.confirmDelete = nil
        if own.filterListId(own.filter) == listId then own.filter = "all" end
        own.viewCache = nil
        own.say(nil)
    end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

--- Move a list one place earlier (-1) or later (+1) in the player's order.
function BBB:ShoppingMoveList(listId, delta)
    local _, index = own.listById(listId)
    if index == nil then return false end
    local position = index + (tonumber(delta) or 0)
    if position < 1 then position = 1 end
    local ok, code, sentence = own.answer(BBB:ShoppingLocalMoveList(listId, position))
    if ok then
        -- The order a move changes is the picker's, and the picker is closed while the
        -- press is made: the header says where the list went (shopping-11).
        local list, now = own.listById(listId)
        if list ~= nil and now ~= nil then
            own.say(TEXT.moved(list.name, now, #own.lists()))
        end
    end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

--- Add an item to the list showing (else the selected line's list, the first, or a
--- new one), and select its line so the editor opens on it. Answers the line key.
function BBB:ShoppingAddItem(itemId, qty, capCopper, basis)
    local made = own.filterListId(own.filter) == nil and not isLocal(taskByUid(selected))
        and own.lists()[1] == nil
    local listId, code, sentence = own.answer(own.targetList())
    if listId == nil then
        BBB:ShoppingRefresh()
        return nil, code, sentence
    end
    -- Whether the list already holds the item: the add then raises that line.
    local held = false
    for _, line in ipairs((own.listById(listId) or {}).lines or {}) do
        if line.itemId == itemId then held = true end
    end
    local key
    key, code, sentence = own.answer(BBB:ShoppingLocalAddItem(listId, itemId, qty or 1,
        capCopper, basis))
    if key == nil then
        -- A refused add leaves no list behind that only it asked for.
        if made then BBB:ShoppingLocalDeleteList(listId) end
        BBB:ShoppingRefresh()
        return nil, code, sentence
    end
    if own.filter ~= "all" and own.filter ~= "local:" .. tostring(listId) then
        own.filter, own.viewCache = "local:" .. tostring(listId), nil
    end
    local list = own.listById(listId)
    local line = held and ask("ShoppingLocalLine", key) or nil
    if type(line) == "table" and tonumber(line.qty) ~= nil then
        own.say(TEXT.raised(own.itemName(itemId), list and list.name or "", line.qty))
    else
        own.say(TEXT.added(own.itemName(itemId), list and list.name or ""))
    end
    BBB:ShoppingSelect(key)
    return key
end

-- The chat sentences `/bbb shop add` answers with, lower-case like every other chat
-- line the addon prints ("usage: /bbb record on"), and the list's name quoted: a
-- name is the player's own words and "your list Shopping list" reads as one phrase.
function TEXT.slashUsage()
    return label("SHOP_SLASH_ADD_USAGE",
        "Usage: /bbb shop add <item link or id> [quantity] [max price each, like 12g 40s]")
end

function TEXT.slashAdded(qty, itemName, listName)
    return BBB.FormatLabel("SHOP_SLASH_ADDED", "Added %d of %s to your list '%s'.",
        qty, itemName, listName)
end

function TEXT.slashAddedCap(qty, itemName, listName, price)
    return BBB.FormatLabel("SHOP_SLASH_ADDED_CAP",
        "Added %d of %s to your list '%s', at up to %s each.", qty, itemName, listName, price)
end

function TEXT.slashBadPrice(example)
    return BBB.FormatLabel("SHOP_SLASH_BAD_PRICE",
        "That max price could not be read. Type it like %s.", example)
end

-- An item link, or a bare item id, at the head of `text`; answers the id and what
-- follows it. The link is removed WHOLE and in ANY colour form — the classic
-- `|cffRRGGBB`, the modern engine's named quality colour (`|cnIQ4:`), or none — with
-- its bracketed name, which can carry spaces and atlas markup of its own.
function own.parseItem(text)
    local id = tonumber(text:match("|Hitem:(%d+)"))
    if id ~= nil then
        -- The colour escape that opens the link, whatever its form, then the link.
        local rest = text:gsub("|c[^|]*(|Hitem:)", "%1", 1)
        local cut
        rest, cut = rest:gsub("|Hitem:[^|]*|h%[.-%]|h", "", 1)
        if cut == 0 then rest = rest:gsub("|Hitem:[^|]*|h.-|h", "", 1) end
        -- The link's closing reset, and any colour codes left around the text.
        rest = rest:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", "")
        return id, rest
    end
    local digits, rest = text:match("^(%d+)(.*)$")
    if digits ~= nil and (rest == "" or rest:match("^%s")) then
        return tonumber(digits), rest
    end
    return nil, text
end

--- `/bbb shop add <item link or id> [quantity] [max price]`: the chat half of the
--- add box. The item goes on the list the Shopping pane shows (else the first of the
--- player's lists, else a new one), and the answer is one chat sentence — what was
--- added and where, or why nothing was.
function BBB:ShoppingSlashAdd(text)
    text = type(text) == "string" and text:match("^%s*(.-)%s*$") or ""
    local function say(sentence)
        if type(sentence) == "string" and sentence ~= "" and type(self.Print) == "function" then
            pcall(self.Print, self, sentence)
        end
    end
    local itemId, rest = own.parseItem(text)
    if itemId == nil or itemId <= 0 then
        say(TEXT.slashUsage())
        return nil, "usage"
    end
    rest = rest:match("^%s*(.-)%s*$") or ""
    local qty = 1
    -- A quantity is a number standing ALONE: "12g" is a price with no quantity before
    -- it, never a quantity of 12 and a price of "g".
    local head, tail = rest:match("^(%d+)%f[%s%z](.*)$")
    if head ~= nil then
        qty, rest = tonumber(head), tail:match("^%s*(.-)$")
    end
    local capCopper = nil
    if rest ~= "" then
        capCopper = ask("ParseMoneyText", rest)
        -- Zero is not a max price: nothing can be bought at or under it.
        if type(capCopper) ~= "number" or capCopper <= 0 then
            local example = ask("FormatMoney", 124005) or "12g 40s 5c"
            say(TEXT.slashBadPrice(example))
            return nil, "cap_invalid"
        end
    end
    local key, code, sentence = BBB:ShoppingAddItem(itemId, qty, capCopper,
        capCopper and "manual" or nil)
    if key == nil then
        say(sentence or TEXT.slashUsage())
        return nil, code
    end
    local line = ask("ShoppingLocalLine", key)
    local listName = type(line) == "table" and line.listName or ""
    if capCopper ~= nil then
        say(TEXT.slashAddedCap(qty, own.itemName(itemId), listName,
            moneyText(capCopper) or tostring(capCopper)))
    else
        say(TEXT.slashAdded(qty, own.itemName(itemId), listName))
    end
    return key
end

-- One write to a line of the player's own, and what it does to the pane. A write
-- reached from INSIDE a paint (a box that lost the keyboard because the row holding
-- it was hidden) repaints on the next frame instead of inside the paint in progress.
function own.writeLine(key, fields, after)
    local ok, code, sentence = own.answer(BBB:ShoppingLocalSetLine(key, fields))
    if ok then
        if after ~= nil then after() end
        own.lineEdited(key)
    end
    if own.inPaint and own.scheduleRefresh ~= nil then
        own.scheduleRefresh()
    else
        BBB:ShoppingRefresh()
    end
    return ok, code, sentence
end

--- The line editor's writes. Each answers true, or nil, the word and its sentence.
function BBB:ShoppingSetLineQty(key, qty)
    return own.writeLine(key, { qty = qty }, function()
        if own.qtyDraftKey == key then own.qtyDraftKey, own.qtyDraftBox = nil, nil end
    end)
end

function BBB:ShoppingSetLineCap(key, capCopper, basis)
    local cap = capCopper
    if cap == nil then cap = false end
    return own.writeLine(key, { capCopper = cap, basis = basis or "manual" }, function()
        own.say(nil)
        -- A saved figure supersedes whatever the box was holding for this line.
        if own.capDraftKey == key then
            own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused =
                nil, nil, nil, nil
        end
    end)
end

--- Save the line's max price from the market figure the editor shows — "market"
--- (the market value) or "buyout" (the lowest buyout) — as a FIXED copper figure
--- with that basis. The player saves a number; nothing re-reads the market later.
function BBB:ShoppingFillCap(key, figure)
    local row = taskByUid(key)
    if not isLocal(row) then return nil, "line_missing" end
    local quote = own.quote(row.itemId)
    local copper = quote and (figure == "buyout" and quote.buyout or quote.market) or nil
    if copper == nil then return nil, "no_price" end
    return BBB:ShoppingSetLineCap(key, copper, figure == "buyout" and "buyout" or "market")
end

function BBB:ShoppingResetBought(key)
    local ok, code, sentence = own.answer(BBB:ShoppingLocalResetBought(key))
    if ok then own.lineEdited(key) end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

function BBB:ShoppingRemoveLine(key)
    -- Whatever was being typed for the line goes with it.
    if own.capDraftKey == key or own.qtyDraftKey == key then own.dropDrafts() end
    local ok, code, sentence = own.answer(BBB:ShoppingLocalRemoveLine(key))
    if ok and key == selected then
        selected = nil
        dropSnapshot()
    end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

-- ── Drafts: what the player is typing into the editor, bound to its line ─────
--
-- A max price or a quantity typed into the editor is a DRAFT until Enter (or leaving
-- the box) saves it, and it belongs to the line it was typed FOR — never to
-- whichever line is selected when it is saved. On the client a click on a button
-- does not take the keyboard from an edit box (only Enter, Escape, a ClearFocus or a
-- hide ends the edit), so a draft can stand while the player presses something else
-- on the pane. Hence:
--   * Buy next is greyed while the selected line holds an unsaved draft, and a press
--     that races the repaint saves the draft first, so the buy lane's L1 check stops
--     and shows what moved instead of buying under the old figure;
--   * picking another line or list settles the draft onto its OWN line first (a
--     draft the box cannot read is dropped), and removing the line drops it;
--   * Escape puts the saved figure back and saves nothing.
-- Keys and boxes are session memory: the box a draft was typed in, and its line.

-- The quantity a typed string commits as — the stepper's own clamp — or nil.
function own.clampQty(text)
    local value = tonumber(text)
    if value == nil or value ~= value then return nil end
    value = math.floor(value)
    local most = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999
    if value < 1 then value = 1 end
    if value > most then value = most end
    return value
end

-- Whether `key`'s line has a draft that differs from what is saved on it.
function own.draftPending(key)
    if key == nil then return false end
    local row = taskByUid(key)
    if not isLocal(row) then return false end
    local box = own.capDraftBox
    if own.capDraftKey == key and box ~= nil then
        if not box:IsValid() or box:GetCopper() ~= row.capCopper then return true end
    end
    local stepper = own.qtyDraftBox
    if own.qtyDraftKey == key and stepper ~= nil and stepper.box ~= nil then
        local typed = own.clampQty(stepper.box:GetContents())
        if typed == nil or typed ~= tonumber(row.requestedQty) then return true end
    end
    return false
end

-- A repaint when the selected line's draft starts or stops mattering to the press
-- (and when the box starts or stops being readable), and not on every keystroke.
function own.draftSignature()
    return (own.draftPending(own.editorKey) and "p" or "-")
        .. ((own.capDraftBox ~= nil and not own.capDraftBox:IsValid()) and "i" or "-")
end

function own.noteDraft()
    local now = own.draftSignature()
    if now ~= own.draftSeen then
        own.draftSeen = now
        if own.scheduleRefresh ~= nil then own.scheduleRefresh() end
    end
end

-- Save the max price draft onto its own line. An unreadable draft is KEPT (the hint
-- under the box says how to type an amount) and answers false; so does one that
-- matches what is saved. `quiet` writes the store without repainting, for the press
-- that is mid-click.
function own.saveCapDraft(quiet)
    local key, box = own.capDraftKey, own.capDraftBox
    if key == nil or box == nil then return false end
    local row = taskByUid(key)
    if not isLocal(row) then
        own.dropDrafts()
        return false
    end
    if not box:IsValid() then return false end
    local copper = box:GetCopper()
    -- An amount the box reads but the list cannot hold — a 0, which a write takes as
    -- "no max price", or one past the store's ceiling — is KEPT, with the refusal
    -- under the box and Buy next waiting on it. Emptying the box is still how the
    -- player clears a max price.
    if copper ~= nil and own.capRefusal(copper) ~= nil then
        own.capRefused = true
        if not quiet then
            if own.inPaint and own.scheduleRefresh ~= nil then
                own.scheduleRefresh()
            else
                BBB:ShoppingRefresh()
            end
        end
        return false
    end
    own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused = nil, nil, nil, nil
    if row.capCopper == copper then return false end
    if quiet then
        local cap = copper
        if cap == nil then cap = false end
        local ok = own.answer(BBB:ShoppingLocalSetLine(key,
            { capCopper = cap, basis = "manual" }))
        if ok then own.lineEdited(key) end
        return ok and true or false
    end
    return BBB:ShoppingSetLineCap(key, copper, "manual") and true or false
end

function own.saveQtyDraft(quiet)
    local key, stepper = own.qtyDraftKey, own.qtyDraftBox
    if key == nil or stepper == nil then return false end
    own.qtyDraftKey, own.qtyDraftBox = nil, nil
    local row = taskByUid(key)
    local typed = stepper.box ~= nil and own.clampQty(stepper.box:GetContents()) or nil
    if not isLocal(row) or typed == nil or typed == tonumber(row.requestedQty) then
        return false
    end
    -- The stepper holds the figure it is about to save, so the commit its own focus
    -- loss runs next finds nothing left to change.
    own.painting = true
    pcall(stepper.SetValue, stepper, typed, true)
    own.painting = false
    if quiet then
        local ok = own.answer(BBB:ShoppingLocalSetLine(key, { qty = typed }))
        if ok then own.lineEdited(key) end
        return ok and true or false
    end
    return BBB:ShoppingSetLineQty(key, typed) and true or false
end

-- Save both drafts of `key`'s line (or of any line), each onto its own line.
function own.commitDrafts(key, quiet)
    local saved = false
    if own.capDraftKey ~= nil and (key == nil or own.capDraftKey == key) then
        saved = own.saveCapDraft(quiet) or saved
    end
    if own.qtyDraftKey ~= nil and (key == nil or own.qtyDraftKey == key) then
        saved = own.saveQtyDraft(quiet) or saved
    end
    return saved
end

-- The sentence for a max price a line cannot hold, or nil for one it can: the store's
-- own words, with its ceiling written in coins like every figure on the pane (the
-- store's copy is the chat form, "5000000g 0s 0c", for the sinks that strip icons).
function own.capRefusal(copper)
    if type(BBB.ShoppingLocalCheckCap) ~= "function" then return nil end
    local ok, code, sentence = ask("ShoppingLocalCheckCap", copper)
    if ok == true then return nil end
    local ceiling = moneyText(ask("ShoppingLocalCapCeiling"))
    if ceiling ~= nil then
        return BBB.FormatLabel("SHOP_LIST_REFUSE_CAP",
            "Enter a max price above zero and no more than %s.", ceiling)
    end
    return sentence or code or TEXT.capInvalid()
end

-- Forget both drafts, saving nothing. The boxes are repainted from the saved line.
function own.dropDrafts()
    own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused = nil, nil, nil, nil
    own.qtyDraftKey, own.qtyDraftBox = nil, nil
    own.draftSeen = nil
end

-- The player is leaving the line: what they typed for it is saved onto it, anything
-- unreadable is dropped, and neither box keeps the keyboard.
function own.settleDrafts()
    if own.capDraftKey == nil and own.qtyDraftKey == nil then return end
    own.commitDrafts(nil, false)
    own.dropDrafts()
    for _, view in ipairs(views) do
        local editRow = type(view.detail) == "table" and view.detail.editRow or nil
        if editRow ~= nil then
            call(editRow.cap, "ClearFocus")
            call(editRow.qty and editRow.qty.box, "ClearFocus")
        end
    end
end

-- A list name no list of the player's has yet: the synced list's own, then "name 2",
-- "name 3", each cut to the name bound on a character boundary.
function own.freeName(base)
    local most = tonumber(BBB.SHOPPING_LOCAL_NAME_MAX_BYTES) or 48
    local taken = {}
    for _, list in ipairs(own.lists()) do taken[list.name:lower()] = true end
    local function fit(text)
        if #text <= most then return text end
        text = text:sub(1, most)
        -- Never end inside a multi-byte character.
        while #text > 0 do
            local last = text:byte(#text)
            if last < 0x80 then break end
            local start = #text
            while start > 1 and text:byte(start) >= 0x80 and text:byte(start) < 0xC0 do
                start = start - 1
            end
            local lead = text:byte(start)
            local need = lead >= 0xF0 and 4 or lead >= 0xE0 and 3 or lead >= 0xC0 and 2 or 1
            if #text - start + 1 == need then break end
            text = text:sub(1, start - 1)
        end
        return text
    end
    local name = fit(base)
    if not taken[name:lower()] then return name end
    for n = 2, 99 do
        local suffix = " " .. tostring(n)
        local candidate = fit(base:sub(1, math.max(1, most - #suffix))) .. suffix
        if not taken[candidate:lower()] then return candidate end
    end
    return nil
end

-- The plan cap a copied line may carry, with the instant it was read — or nil, and
-- the line comes over with no max price for the player to set. A figure is carried
-- only where the PLAN lane itself would arm it without asking: resolved, no older
-- than the task's own `capMaxAgeSeconds` (AHBuy.lua's check 8a), and with no ceiling
-- on the whole purchase (`maxTotalCopper`), which a line of the player's own has no
-- field to hold. Copying such a figure as the player's own would hand a stale or
-- half-bounded plan figure a local line's freedom from both checks.
function own.carriedCap(action)
    if type(action) ~= "table" or action.maxTotalCopper ~= nil then return nil end
    local leaf = action.maxUnitCopper
    local copper = type(leaf) == "table" and tonumber(leaf.copper) or nil
    if copper == nil or copper <= 0 then return nil end
    local legend = action.srcs
    local entry = type(legend) == "table" and legend[(tonumber(leaf.source) or 0) + 1] or nil
    local asOf = type(entry) == "table" and tonumber(entry.asOf) or nil
    if asOf == nil or asOf <= 0 then return nil end
    local maxAge = tonumber(action.capMaxAgeSeconds)
    if maxAge ~= nil then
        local now = ask("ServerNow")
        if type(now) ~= "number" or now - asOf > maxAge then return nil end
    end
    return copper, math.floor(asOf)
end

--- Copy the synced plan's buy tasks into the player's own lists, one list per synced
--- list, each line's quantity what is still wanted and its max price the plan's own
--- cap where that cap is one the plan would buy under (own.carriedCap), recorded as
--- a synced figure with the time it was read. A one-way snapshot: the synced tasks are
--- untouched, and nothing goes back. The plan's items are read through the plan
--- choke, which opens only at the auction house. Answers how many lines were copied.
function BBB:ShoppingCopySynced()
    local groups, order = {}, {}
    local unreadable, uncapped = 0, 0
    for _, task in ipairs(scopedTasks()) do
        if task.source == "plan" then
            local action = BBB:ShoppingAction(task.taskUid)
            local itemId = type(action) == "table" and itemIdOf(action) or nil
            local remaining = BBB:ShoppingRemaining(task) or 0
            if itemId == nil then
                unreadable = unreadable + 1
            elseif remaining > 0 then
                local name = type(action.listName) == "string" and action.listName
                    or TEXT.syncedLists()
                local group = groups[name]
                if group == nil then
                    group = {}
                    groups[name] = group
                    order[#order + 1] = name
                end
                local cap, readAt = own.carriedCap(action)
                if cap == nil then uncapped = uncapped + 1 end
                group[#group + 1] = { itemId = itemId, qty = remaining,
                    capCopper = cap, basis = cap and "synced" or nil, capSetAt = readAt }
            end
        end
    end
    if #order == 0 then
        own.say(unreadable > 0 and TEXT.copyNeedsHouse() or TEXT.copyNothing(), "error")
        BBB:ShoppingRefresh()
        return 0
    end
    local copied, lastId, lastName = 0, nil, nil
    for _, name in ipairs(order) do
        local listName = own.freeName(name)
        local listId, code, sentence
        if listName ~= nil then
            listId, code, sentence = BBB:ShoppingLocalAddItems(listName, groups[name])
        end
        if listId == nil then
            own.say(sentence or code, "error")
            BBB:ShoppingRefresh()
            return copied
        end
        copied = copied + #groups[name]
        lastId, lastName = listId, listName
    end
    own.filter, own.viewCache = "local:" .. tostring(lastId), nil
    own.settleDrafts()
    selected = nil
    dropSnapshot()
    -- One list names itself; several are counted, since only the last is on show.
    local said = #order > 1 and TEXT.copiedLists(copied, #order)
        or TEXT.copied(copied, lastName)
    if uncapped > 0 then said = said .. " " .. TEXT.copiedNoCap(uncapped) end
    own.say(said)
    BBB:ShoppingRefresh()
    return copied
end

--- Which of the four render states the surface is in right now.
function BBB:ShoppingRenderState()
    local state = ask("AHBuyRenderState", selected, { searched = searched() })
    if type(state) ~= "string" then
        -- A build with no buy lane still renders: nothing selected is idle, and a
        -- selection with no lane behind it is state (b), which renders no value.
        return selected ~= nil and "selected" or "idle"
    end
    return state
end

--- A read-only view of the surface, for the harness, `/bbb verify` and ES-SHOP-17.
function BBB:ShoppingState()
    local tasks = BBB:ShoppingTasks()
    local listings = 0
    if searched() and type(snapshot.result.rows) == "table" then
        listings = #snapshot.result.rows
    end
    return {
        state = BBB:ShoppingRenderState(),
        taskUid = selected,
        taskCount = #tasks,
        searched = searched(),
        listings = listings,
        views = #views,
    }
end

--- The listing row the surface would arm — the ranked winner of the current
--- snapshot — or nil.
function BBB:ShoppingListing()
    if not searched() then return nil end
    local rows = snapshot.result.rows
    if type(rows) ~= "table" then return nil end
    return rows[1]
end

--- The rows the detail pane may render: the winner plus its comparison band,
--- bounded by `UI.SHOPPING_LISTING_ROWS`.
function BBB:ShoppingListingBand()
    local out = {}
    if not searched() then return out end
    local rows = snapshot.result.rows
    if type(rows) ~= "table" then return out end
    for index = 1, math.min(#rows, UI.SHOPPING_LISTING_ROWS) do
        out[index] = rows[index]
    end
    return out
end

-- ── The cap, and where it may render ────────────────────────────────────────

--- The selected task's resolved cap: copper, the legend entry's name, and the
--- instant the account's own reading was taken — or nil plus the refusal word.
---
--- Read through `BBB:WorkflowActionTask`, which is the ONE door to a validated
--- action block, so a task whose block failed a gate answers a refusal word rather
--- than a number.
function BBB:ShoppingCap(taskUid)
    -- A line on the player's own list: the FIXED figure the player saved, how they
    -- set it, and when. Never a market read — the purchase gate is the number the
    -- player set and saw.
    local row = taskByUid(taskUid or selected)
    if isLocal(row) then
        if row.capCopper == nil then return nil, nil, nil, "cap_missing" end
        return row.capCopper, row.capBasis or "manual", row.capSetAt
    end
    local action, reason = BBB:ShoppingAction(taskUid)
    if type(action) ~= "table" then return nil, nil, nil, reason or "validation_failed" end
    local leaf = action.maxUnitCopper
    if type(leaf) ~= "table" then return nil, nil, nil, "validation_failed" end
    if leaf.copper == nil then
        -- The wire's absence arm: a cap the server could not compile carries a
        -- `reason` and no number, and the surface says so instead of inventing one.
        return nil, nil, nil, tostring(leaf.reason or "validation_failed")
    end
    local legend = action.srcs
    local entry = type(legend) == "table" and legend[(tonumber(leaf.source) or 0) + 1] or nil
    if type(entry) ~= "table" then return nil, nil, nil, "validation_failed" end
    return leaf.copper, entry.name, entry.asOf
end

--- The selected task's action block, or nil plus the refusal word.
---
--- The lane is POKED first: `AHBuy.lua` registers its family lazily, on the first
--- question anybody asks it, and gate 3 of the choke asks the registry — so a surface
--- that read the choke without poking the lane would be told `adapter_unsupported` on
--- a client that supports buying perfectly well.
function BBB:ShoppingAction(taskUid)
    if type(BBB.AHBuyEnsureAdapter) == "function" then
        pcall(BBB.AHBuyEnsureAdapter, BBB)
    end
    -- A PLAN block only. A line on the player's own list has no plan block; the buy
    -- lane builds its own from the line inside the click (AHBuy.lua's local lane).
    if isLocal(taskByUid(taskUid or selected)) then return nil, "local_line" end
    -- The choke's fourth answer rides along as a third: the refusal's cause where the
    -- word alone does not say it (a neutral house, the task's own scope matched).
    local action, reason, _, cause = ask("WorkflowActionTask", taskUid or selected)
    if type(action) ~= "table" then return nil, reason or "validation_failed", cause end
    return action
end

-- The plan choke's refusal words, in the buy lane's vocabulary so each has the lane's
-- sentence (`BBB:AHBuyRefusalText`). A search the choke refused is said on the bar in
-- those words rather than as a silence.
local CHOKE_WORD = {
    house_closed = "ah_closed", plan_stale = "plan_stale",
    wrong_realm = "not_available_here", wrong_character = "not_available_here",
    adapter_disabled = "adapter_disabled", adapter_unsupported = "adapter_unsupported",
    client_refused = "adapter_unsupported", schema_unsupported = "adapter_unsupported",
    validation_failed = "adapter_unsupported", wrong_generation = "wrong_generation",
    in_combat = "combat",
}

-- A search that could not run, in the first vocabulary that has a sentence for it:
-- the search adapter's own, the coordinator's readiness words, then the buy lane's.
-- nil for a word none of them names (a search that lost its slot to a newer one).
local function searchRefusalText(why, cause)
    local text = ask("AHSearchRefusalText", why)
    if type(text) == "string" and text ~= "" then return text end
    text = ask("AHReadyText", why)
    if type(text) == "string" and text ~= "" then return text end
    text = ask("AHBuyRefusalText", CHOKE_WORD[why] or why,
        cause ~= nil and { cause = cause } or nil)
    if type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Why a Run the list press could not start: the pacer's own seconds, a list with
-- nothing left to buy, or the first vocabulary with a sentence for the word (the
-- auction house shut, combat, the adapter off).
function own.runRefusalText(refusal)
    local why = type(refusal) == "table" and refusal.reason or nil
    if why == "throttled" then return TEXT.runThrottled(refusal.retryAfter) end
    if why == "nothing_to_run" then return TEXT.copyNothing() end
    return searchRefusalText(why) or ""
end

-- ── The two presses that change state ───────────────────────────────────────

--- The player's "search this item" press. One targeted search for ONE task's item,
--- through the shared adapter — never a sweep, never banked, never uploaded.
--- Answers whether a search started, and on a refusal the lane's own word.
---
--- A NEW READING ABANDONS A STANDING STOP. The stop described the reading this press
--- replaces, so the Buy affordance re-arms over the new rows instead of staying in
--- review over old ones.
-- What one targeted search for a row asks, or nil and why it cannot run. A PLAN row
-- reads its item, variant and cap off the plan's validated block; a line on the
-- player's own list reads them off the line — the cap it ranks under is the
-- player's own, or none yet (the listing still ranks cheapest first, and nothing
-- arms until a cap is set).
function own.searchFields(task)
    if isLocal(task) then
        local remaining = tonumber(task.remaining) or 0
        return {
            itemId = task.itemId,
            capCopper = task.capCopper,
            qty = remaining > 0 and remaining or (tonumber(task.requestedQty) or 1),
        }
    end
    local action, reason, cause = BBB:ShoppingAction(task.taskUid)
    if action == nil then return nil, reason or "client_error", true, cause end
    -- No stop is recorded for it: the pane already says the block's own sentence,
    -- and a bare refusal word on the bar would say a vaguer one beside it.
    local block = own.planBlock(task, action)
    if block ~= nil then return nil, block.refusal end
    local itemId, suffixId = itemIdOf(action)
    if itemId == nil then return nil, "item_key_ambiguous" end
    return {
        itemId = itemId,
        suffixId = suffixId,
        variant = action.variant,
        capCopper = select(1, BBB:ShoppingCap(task.taskUid)),
        maxTotalCopper = own.ceilingOf(action),
        qty = own.wantedQty(task, action),
        commodity = action.commodity,
        searchTerm = action.searchTerm,
    }
end

-- The quantity a plan row's reading is ranked for: what the lane will buy, the task's
-- remainder (AHBuy.lua's `AHBuyRemaining`, bounded by the block as the lane bounds
-- it), where it has one; else the block's own. A commodity fill is solved for the
-- remainder, so the ceiling the ranking holds against that fill has to be held for
-- the same units.
function own.wantedQty(task, action)
    local remaining = tonumber((ask("AHBuyRemaining", task, action)))
    if remaining ~= nil and remaining > 0 then return remaining end
    return type(action) == "table" and tonumber(action.qty) or 1
end

-- A plan block's ceiling on the whole purchase (`maxTotalCopper`, AHBuy.lua check 8),
-- in copper, or nil where the block sets none or the compiler could not resolve it.
function own.ceilingOf(action)
    local leaf = type(action) == "table" and action.maxTotalCopper or nil
    return type(leaf) == "table" and tonumber(leaf.copper) or nil
end

function BBB:ShoppingSearch()
    local uid = selected
    local task = taskByUid(uid)
    if task == nil then return false, "plan_stale" end
    local fields, reason, choke, cause = own.searchFields(task)
    if fields == nil then
        if choke then
            snapshot = { taskUid = uid, refusal = reason or "client_error", cause = cause }
            BBB:ShoppingRefresh()
        end
        return false, reason
    end
    dropSnapshot()
    abandonReviews(uid)
    if notice ~= nil and notice.taskUid == uid then notice = nil end
    local request = {
        taskUid = uid,
        itemId = fields.itemId,
        suffixId = fields.suffixId,
        variant = fields.variant,
        capCopper = fields.capCopper,
        maxTotalCopper = fields.maxTotalCopper,
        qty = fields.qty,
        commodity = fields.commodity,
        searchTerm = fields.searchTerm,
        onDone = function(ok, result, why)
            if searchingUid == uid then searchingUid = nil end
            if ok and type(result) == "table" then
                -- `at` IS THE READING'S OWN INSTANT, taken where the answer lands, on
                -- the clock the confirmation's freshness belt measures; the purse
                -- beside it is what a funds stop shows the player had at that moment.
                snapshot = { taskUid = uid, result = result, revision = task.revision,
                    at = frameNow(), funds = playerMoney() }
            else
                snapshot = { taskUid = uid, refusal = why or "client_error" }
            end
            BBB:ShoppingRefresh()
        end,
    }
    searchingUid = uid
    local started, why = ask("AHSearch", request)
    if started ~= true then
        if searchingUid == uid then searchingUid = nil end
        snapshot = { taskUid = uid, refusal = why or "client_error" }
        BBB:ShoppingRefresh()
        return false, why
    end
    BBB:ShoppingRefresh()
    return true, nil
end

-- ── Run the list (section 9.6a) ─────────────────────────────────────────────
--
-- THE SWEEP THAT MAKES A THREE-HUNDRED-LINE LIST WORKABLE, and the four properties
-- that keep it inside the execution-surface contract.
--
-- 1. IT ARMS NOTHING. The run issues one targeted search per task and stops there —
--    the selection, the revalidation and the click stay exactly where they were. Its
--    reading of the selected task retires what the old reading left (a review, its
--    stop, the notice) as Search this item does; the press re-arms in the paint.
-- 2. NOTHING ADVANCES IT BUT THE PREVIOUS ANSWER. The next search is issued from the
--    previous one's own completion, never from a timer.
-- 3. ONE PAUSE FOR THE WHOLE RUN. `BBB:AHBeginListRun()` gives the run its own token,
--    and the coordinator spends exactly one `PauseScanForPlayerAction` per token.
-- 4. IT ENDS WITH THE VISIT, ON AN EDGE THIS FILE OWNS. `BBB:IsAuctionHouseOpen()`
--    never turns false on the clients where `Scanner.lua` owns
--    `AUCTION_HOUSE_CLOSED`, so this file registers the event on its OWN frame and
--    that registration is the run's real end-of-visit edge.

-- The cache's bound is the wire's own `limits.maxTasksPerPlan`, transcribed as a
-- ceiling: the cache has to be bounded even when no plan is resident.
UI.SHOPPING_RUN_CACHE_MAX = 200

-- The closed status vocabulary, derived from what the search adapter answered and
-- from NOTHING ELSE — no price, no cheapest-found, no headroom.
local function statusFor(ok, result, why)
    if ok and type(result) == "table" then
        if type(result.rows) == "table" and #result.rows > 0 then return "under_cap" end
        if result.soldOut == true then return "none_at_cap" end
        return "partial_sample"
    end
    if why == "own_auction_only" then return "own_only" end
    if why == "cap_missing" then return "needs_cap" end
    if why == "over_cap_in_sample" or why == "over_cap_only" then
        return "partial_sample"
    end
    return "blocked"
end

-- Oldest-first eviction, so a plan larger than the ceiling keeps the entries the
-- run just wrote rather than refusing to record anything past the bound.
local function cacheEvictOldest()
    local oldestUid, oldestAt = nil, nil
    for uid, entry in pairs(runCache) do
        local at = tonumber(entry.at) or 0
        if oldestAt == nil or at < oldestAt then oldestUid, oldestAt = uid, at end
    end
    if oldestUid == nil then return end
    runCache[oldestUid] = nil
    runCacheCount = runCacheCount - 1
end

local function recordStatus(uid, ok, result, why)
    if type(uid) ~= "string" then return end
    if runCache[uid] == nil then
        while runCacheCount >= UI.SHOPPING_RUN_CACHE_MAX do cacheEvictOldest() end
        runCacheCount = runCacheCount + 1
    end
    local at = ask("ServerNow")
    runCache[uid] = {
        status = statusFor(ok, result, why),
        rowsRead = (type(result) == "table" and tonumber(result.rowsRead)) or 0,
        -- nil where the client's own total is not a number a sentence may quote.
        numTotal = type(result) == "table" and tonumber(result.numTotal) or nil,
        at = type(at) == "number" and at or 0,
    }
end

--- The closed status token for a task, or `not_searched`.
function BBB:ShoppingRunStatus(taskUid)
    local entry = type(taskUid) == "string" and runCache[taskUid] or nil
    if type(entry) ~= "table" then return "not_searched" end
    return entry.status or "not_searched"
end

--- A COPY of the run cache, for the harness and `/bbb verify`, so a reader cannot
--- turn a diagnostic into a write path.
function BBB:ShoppingRunCache()
    local out, count = {}, 0
    for uid, entry in pairs(runCache) do
        out[uid] = { status = entry.status, rowsRead = entry.rowsRead,
            numTotal = entry.numTotal, at = entry.at }
        count = count + 1
    end
    return out, count
end

-- Everything the run holds, dropped together at the end of the visit
-- (`AUCTION_HOUSE_CLOSED`) and on a plan replacement (`notePlanSequence`); a reload
-- takes it with the session. A generation change only stops a running run
-- (`stepOnce`) and keeps the cache.
local function dropRunCache()
    runCache = {}
    runCacheCount = 0
end

-- Plan replacement, watched rather than heard. Nothing publishes a "the plan was
-- replaced" edge, and the run cache is keyed by task uid — so a newer plan recycling
-- a uid at a different revision would meet a status read for a search nobody ran
-- against it. Read on every refresh, the read-time shape `Bridge.currentBucket` uses.
local planSequenceSeen = nil

-- The player's own lists, watched the same way: every write to them bumps
-- ShoppingLists.lua's session counter, and a moved counter rebuilds the rows.
function own.noteGeneration()
    local generation = ask("ShoppingLocalGeneration")
    if generation == own.generationSeen then return false end
    own.generationSeen = generation
    invalidateTasks()
    return true
end

local function notePlanSequence()
    local movedLocal = own.noteGeneration()
    local state = ask("WorkflowPlanState")
    local sequence = type(state) == "table" and state.planSequence or nil
    if sequence == planSequenceSeen then return movedLocal end
    if planSequenceSeen ~= nil then
        dropRunCache()
        if run ~= nil then run.running = false end
    end
    planSequenceSeen = sequence
    -- The memo's own invalidation: the scoped list and the item ids are functions of
    -- the resident plan (and, above, of the player's own lists).
    invalidateTasks()
    return true
end

local runStep

-- A run stopped on `throttled` carries the pacer's own figure, read the moment it
-- stops — and NEVER the client gate's re-read interval: a search that meets the
-- shut gate is parked by the search adapter and never reaches a stop, so a run that
-- stops over a shut gate stopped on something else (the visit's budget, a sweep
-- holding the slot), and "1 seconds until it frees" over that would be a countdown
-- to nothing.
local function stopRun(reason)
    if run == nil then return false end
    run.running = false
    run.stopped = reason or "stopped"
    run.retryAfter = nil
    if run.stopped == "throttled" then
        local _, _, retryAfter = ask("AHReady", "buy")
        if ask("AHGateWaiting") ~= true then run.retryAfter = tonumber(retryAfter) end
    end
    BBB:ShoppingRefresh()
    return true
end

--- What the run is doing, as numbers a surface renders and a test reads.
function BBB:ShoppingRunState()
    if run == nil then
        return { running = false, searched = 0, total = 0, seconds = 0,
            paceMillis = 0 }
    end
    local searchedCount = run.searched
    local seconds = run.seconds
    local pace = 0
    if searchedCount > 0 and seconds > 0 then
        pace = math.floor((seconds / searchedCount) * 1000)
    end
    return {
        running = run.running == true,
        searched = searchedCount,
        total = run.total,
        seconds = seconds,
        paceMillis = pace,
        stopped = run.stopped,
        retryAfter = run.retryAfter,
        token = run.token,
    }
end

-- ONE STEP. Issues at most one search and returns; the run advances from that
-- search's own completion. A refusal the pacer owns stops the run rather than
-- walking two hundred more steps into a gate that is already shut.
local function stepOnce()
    -- The visit's own edge, re-read at every step. THE VISIT IS ASKED FIRST: the
    -- coordinator bumps its `epoch` on a generation change AND on the end of a visit,
    -- so an epoch test taken first would report every close as a generation rollover.
    local state = ask("AHCoordinatorState")
    if type(state) == "table" and state.auctionHouseOpen == false then
        return stopRun("ah_closed")
    end
    if type(state) == "table" and state.epoch ~= nil and run.epoch ~= nil
        and state.epoch ~= run.epoch then
        return stopRun("generation_changed")
    end
    run.index = run.index + 1
    if run.index > #run.queue then return stopRun("done") end
    local uid = run.queue[run.index]
    local task = taskByUid(uid)
    -- A task the plan no longer carries is skipped rather than ending the run.
    if task == nil then
        run.again = true
        return
    end
    -- A line on the player's own list with no max price is passed by rather than
    -- searched: nothing could arm over the answer, and the search budget is the
    -- visit's. Its status says so.
    if isLocal(task) and task.capCopper == nil then
        recordStatus(uid, false, nil, "cap_missing")
        run.searched = run.searched + 1
        run.again = true
        return
    end
    local fields, reason = own.searchFields(task)
    if fields == nil then
        recordStatus(uid, false, nil, reason or "item_key_ambiguous")
        run.searched = run.searched + 1
        run.again = true
        return
    end
    local startedAt = frameNow()
    local token = run.token
    local request = {
        taskUid = uid,
        itemId = fields.itemId,
        suffixId = fields.suffixId,
        variant = fields.variant,
        capCopper = fields.capCopper,
        maxTotalCopper = fields.maxTotalCopper,
        qty = fields.qty,
        commodity = fields.commodity,
        searchTerm = fields.searchTerm,
        -- The band the run's searches ride (section 9.2D): player-started,
        -- token-paced, never subject to `AHC_REFRESH_MIN`.
        band = "P0b",
        runToken = token,
        family = "buy",
        onDone = function(ok, result, why)
            -- A completion from a run the player has already replaced is somebody
            -- else's answer: the token is the whole of that test.
            if run == nil or run.token ~= token then return end
            -- A completion for a run that has ALREADY stopped is not this task's
            -- answer either: the stop press cancels the in-flight search.
            if run.running ~= true then
                BBB:ShoppingRefresh()
                return
            end
            if why == "throttled" then
                -- NOT this task's answer, so the task keeps its previous status and
                -- the run stops with the pacer's own retry figure.
                stopRun("throttled")
                return
            end
            run.searched = run.searched + 1
            local elapsed = frameNow() - startedAt
            if elapsed > 0 then run.seconds = run.seconds + elapsed end
            recordStatus(uid, ok, result, why)
            if uid == selected then
                -- THE RUN'S READING OF THE SELECTED TASK IS A SEARCH OF IT, and it
                -- retires what the last reading left as the search press does
                -- (`BBB:ShoppingSearch`): a review over the old rows stands down, and
                -- the stop and the notice that said to search again go with it. Kept,
                -- they stood over the new reading, and once a purchase over it dropped
                -- that reading the old stop came back over a purchase that went through.
                abandonReviews(uid)
                if notice ~= nil and notice.taskUid == uid then notice = nil end
                if ok and type(result) == "table" then
                    snapshot = { taskUid = uid, result = result,
                        revision = task.revision, at = frameNow(), funds = playerMoney() }
                else
                    snapshot = { taskUid = uid, refusal = why or "client_error" }
                end
            end
            BBB:ShoppingRefresh()
            if run.running ~= true then return end
            runStep()
        end,
    }
    local started, why = ask("AHSearch", request)
    if started ~= true then
        if why == "throttled" and run ~= nil and run.running == true then
            return stopRun("throttled")
        end
        -- Every other refusal is THIS TASK's answer, already recorded by the adapter's
        -- own `onDone`, so the run walks on.
        if run ~= nil and run.running == true then run.again = true end
    end
end

-- The driver. A completion can fire INSIDE the issuing call, so a step that called
-- itself from `onDone` would nest two hundred call frames. The re-entry sets a flag
-- instead and this loop picks it up.
runStep = function()
    if run == nil or run.running ~= true then return end
    if run.driving == true then
        run.again = true
        return
    end
    run.driving = true
    repeat
        run.again = false
        -- CONTAINED, because the alternative failure is a WEDGE: a raise escaping here
        -- leaves `driving` latched and the run neither walking nor stoppable.
        local ok = pcall(stepOnce)
        if not ok then
            if run ~= nil then run.driving = false end
            return stopRun("client_error")
        end
    until run == nil or run.running ~= true or run.again ~= true
    if run ~= nil then run.driving = false end
end

--- Start the sweep. Returns false plus a reason where there is nothing to run or
--- the client is not ready for the first step.
function BBB:ShoppingRunStart()
    -- The rows of the list the player is looking at; a row already bought in full —
    -- a line of theirs, or a synced task — has nothing left to search for.
    local tasks = {}
    for _, task in ipairs(viewRows()) do
        if not own.boughtOut(task) then
            tasks[#tasks + 1] = task
        end
    end
    if #tasks == 0 then return false, "nothing_to_run" end
    local ready, reason, retryAfter = ask("AHReady", "buy")
    -- The client's own gate shut for a round trip is not a reason to refuse the
    -- press: the first search parks on it and goes out when it reopens, exactly as
    -- every later step's does.
    local gateWait = reason == "throttled" and ask("AHGateWaiting") == true
    if ready ~= true and not gateWait then
        return false, reason or "adapter_disabled", retryAfter
    end
    own.runRefusal = nil
    if type(BBB.AHBeginListRun) == "function" then
        pcall(BBB.AHBeginListRun, BBB)
    end
    local state = ask("AHCoordinatorState")
    local queue = {}
    for index, task in ipairs(tasks) do queue[index] = task.taskUid end
    run = {
        token = "shop:" .. tostring(frameNow()) .. ":" .. tostring(#queue),
        queue = queue,
        index = 0,
        searched = 0,
        total = #queue,
        seconds = 0,
        running = true,
        epoch = type(state) == "table" and state.epoch or nil,
    }
    runStep()
    BBB:ShoppingRefresh()
    return true, nil
end

--- The player's stop press.
function BBB:ShoppingRunStop()
    if run == nil or run.running ~= true then return false end
    -- STOPPED FIRST, CANCELLED SECOND: `AHCancel` completes the in-flight search
    -- SYNCHRONOUSLY, and a cancel taken first would charge the interrupted task.
    run.running = false
    pcall(BBB.AHCancel, BBB, nil, "cancelled")
    return stopRun("stopped")
end

--- The run's own progress sentence, or nil where no run has been started.
function BBB:ShoppingRunProgressText()
    if run == nil then return nil end
    return TEXT.runProgress(run.searched, run.total)
end

--- The MEASURED pace, or nil before the first task completed.
function BBB:ShoppingRunPaceText()
    local state = BBB:ShoppingRunState()
    if state.searched == 0 then return nil end
    return TEXT.runPace(state.paceMillis)
end

-- ── In-client stock, and the two presses over it (section 9.8) ──────────────
--
-- `GetItemCount(itemId, true)` is the player's own bags and bank — their property,
-- not market data. It RENDERS and it never mutates the task.
--
-- "Reduce remaining to N" writes `db.global.shopping.stockOffset`, read only by the
-- displayed remaining, and emits nothing at all. "I already have these" CLOSES the
-- task out as a SKIP rather than a completion: a completion with no purchase behind
-- it is read by the server as exact delivery.

-- How many rows each press's store keeps: section 9.8 gives `stockOffset` and
-- `marks` "500 entries" each. Every task revision the player ever pressed on leaves
-- a row and nothing else removes one, so without these the saved file grew with every
-- shopping day. Held the way AHBuy.lua holds `progress` (AH_BUY_PROGRESS_MAX, whose
-- comment says why 500 is safe): the oldest write goes first, never the row just
-- written, and never a row whose task the resident plan still carries.
BBB.SHOPPING_STOCK_OFFSET_MAX = BBB.SHOPPING_STOCK_OFFSET_MAX or 500
BBB.SHOPPING_MARKS_MAX = BBB.SHOPPING_MARKS_MAX or 500

local function shoppingStore()
    local ok, store = pcall(BBB.GlobalTable, BBB, "shopping")
    if not ok or type(store) ~= "table" then return nil end
    return store
end

local function storeTable(name)
    local store = shoppingStore()
    if store == nil then return nil end
    if type(store[name]) ~= "table" then store[name] = {} end
    return store[name]
end

local function markKey(task)
    return tostring(task.taskUid) .. "@" .. tostring(task.revision)
end

-- A row is `{ qty = <count>, at = <server time> }` in `stockOffset` and
-- `{ mark = "skipped", at = <server time> }` in `marks`. The WRITE STAMP is what makes
-- "oldest" a stored fact the bound can read, as a `progress` row carries its own.
-- Addon 0.27.0 through 0.31.0 stored the bare value — the count, the word — and
-- players' saved files still hold those rows, so every read takes both shapes and the
-- bound reads a bare row as undatable.
local function rowValue(row, field)
    if type(row) == "table" then return row[field] end
    return row
end

-- A row's write stamp as an orderable number, or nil where it has none: a bare row, a
-- missing stamp, NaN, an infinity. Nil sorts OLDEST, for the reason AHBuy.lua's
-- `progressStamp` gives: NaN compares false both ways and an infinity is newest
-- forever, so either would pin its slot while a dated row was dropped in its place.
local function rowStamp(row)
    local at = type(row) == "table" and row.at or nil
    if type(at) ~= "number" or at ~= at or at >= math.huge or at <= -math.huge then
        return nil
    end
    return at
end

-- The store keys of every task the resident plan carries, or nil where no plan can be
-- read. EVERY resident task rather than this character's scoped list: the store is
-- account-wide, and a row another character's press wrote is read on that character.
local function residentKeys()
    local tasks = ask("WorkflowTasks")
    if type(tasks) ~= "table" then return nil end
    local keys = {}
    for _, task in ipairs(tasks) do
        if type(task) == "table" and task.taskUid ~= nil then
            keys[markKey(task)] = true
        end
    end
    return keys
end

-- Hold one press's store to `cap` rows, oldest write first (an undatable row before
-- every dated one, a tie broken by key so one store always loses the same rows), and
-- never `keep`, the row the caller just wrote, nor a row whose task the resident plan
-- still carries: that row is what this surface renders, and dropping it would put a
-- reduced remaining back or un-skip a task in the middle of a session. Resident rows
-- may therefore hold a store over a cap set below their count, which the plan's own
-- action-task ceiling bounds. AHBuy.lua's `pruneProgress` is the same rule over
-- `progress`, and like it a caller that cannot read the plan drops nothing.
local function pruneStore(rows, keep, cap)
    cap = math.max(1, math.floor(cap))
    local count = 0
    for _ in pairs(rows) do count = count + 1 end
    if count <= cap then return end
    local resident = residentKeys()
    if resident == nil then return end
    local candidates = {}
    for key, row in pairs(rows) do
        if key ~= keep and not resident[key] then
            candidates[#candidates + 1] =
                { key = key, name = tostring(key), at = rowStamp(row) }
        end
    end
    table.sort(candidates, function(a, b)
        if a.at ~= b.at then
            if a.at == nil then return true end
            if b.at == nil then return false end
            return a.at < b.at
        end
        return a.name < b.name
    end)
    for _, entry in ipairs(candidates) do
        if count <= cap then break end
        rows[entry.key] = nil
        count = count - 1
    end
end

-- The server time a press is stamped with, or nil where the client publishes none.
local function writeStamp()
    local now = ask("ServerNow")
    if type(now) ~= "number" then return nil end
    return now
end

--- The display-only reduction the player pressed for a task, or 0.
function BBB:ShoppingStockOffset(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return 0 end
    local offsets = storeTable("stockOffset")
    if offsets == nil then return 0 end
    return tonumber(rowValue(offsets[markKey(task)], "qty")) or 0
end

--- What the surface DISPLAYS as still wanted: the lane's own remaining, less the
--- display-only offset. One number decides what may be bought, the other what the
--- player is shown.
function BBB:ShoppingRemaining(task)
    if type(task) ~= "table" then return nil end
    local remaining = ask("AHBuyRemaining", task)
    if type(remaining) ~= "number" then
        remaining = requestedOf(task) - doneOf(task)
    end
    remaining = remaining - BBB:ShoppingStockOffset(task.taskUid)
    if remaining < 0 then remaining = 0 end
    return remaining
end

-- Whichever spelling of the on-hand count this client publishes, the NAMESPACED form
-- first: the bare `GetItemCount` global is a deprecation alias that goes away at the
-- next expansion, and a type test that fails closed would say "unknown" with no error.
local function itemCountFn()
    local ns = _G.C_Item
    if type(ns) == "table" and type(ns.GetItemCount) == "function" then
        return ns.GetItemCount
    end
    if type(_G.GetItemCount) == "function" then return _G.GetItemCount end
    return nil
end

-- The player's own bags and bank for a task's item, or nil where the client will
-- not answer.
local function stockCount(task)
    local itemId = itemIdFor(task.taskUid)
    local getCount = itemCountFn()
    if itemId == nil or getCount == nil then return nil end
    local ok, count = pcall(getCount, itemId, true)
    if not ok or type(count) ~= "number" then return nil end
    return count
end

--- "Reduce remaining to N". Display only: no receipt of any kind is written, and
--- the buy lane's own remaining is not touched. Answers the stored offset, or nil.
function BBB:ShoppingReduceRemaining(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return nil end
    local count = stockCount(task)
    if count == nil then return nil end
    local offsets = storeTable("stockOffset")
    if offsets == nil then return nil end
    local key = markKey(task)
    offsets[key] = { qty = count, at = writeStamp() }
    pruneStore(offsets, key, BBB.StoredBound(BBB.SHOPPING_STOCK_OFFSET_MAX, 500))
    BBB:ShoppingRefresh()
    return count
end

-- The plan stamps every receipt row needs, read the way AHPost.lua reads them.
local function planStamps(taskUid)
    local state = ask("WorkflowPlanState")
    if type(state) ~= "table" or state.planSequence == nil then return nil end
    local task = taskByUid(taskUid)
    if task == nil then return nil end
    return {
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        taskUid = task.taskUid,
        taskRevision = task.revision,
    }
end

--- "I already have these": the close-out press. Emits `task_skipped` and NEVER a
--- completion. THE REASON WORD IS THE SHIPPED VOCABULARY'S: `already_done` is the
--- `task_skipped` member that names the same player fact. Answers whether the skip
--- was recorded.
function BBB:ShoppingAlreadyStocked(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return false end
    local marks = storeTable("marks")
    if marks ~= nil then
        local key = markKey(task)
        marks[key] = { mark = "skipped", at = writeStamp() }
        pruneStore(marks, key, BBB.StoredBound(BBB.SHOPPING_MARKS_MAX, 500))
    end
    local details = planStamps(task.taskUid)
    local stored = false
    if details ~= nil and type(BBB.StoreWorkflowReceipt) == "function" then
        details.reasonCode = "already_done"
        local ok, wrote = pcall(BBB.StoreWorkflowReceipt, BBB, "task_skipped", details)
        stored = ok and wrote == true
    end
    BBB:ShoppingRefresh()
    return stored
end

--- Whether the player has closed this task out on this install.
function BBB:ShoppingIsSkipped(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return false end
    local marks = storeTable("marks")
    return marks ~= nil and rowValue(marks[markKey(task)], "mark") == "skipped"
end

--- The player's "I checked my bags and mail — try again" press: state (d)'s only
--- affordance, and the ONLY way out of it from this surface. The other way is the
--- buyer-invoice match, which retires the attempt without the player saying anything.
--- Only THIS character's attempts at this market: an alt's press must never retire
--- the row another character's buyer invoice is still to confirm.
function BBB:ShoppingAcknowledge()
    local pending = ask("AHBuyPending", { here = true })
    if type(pending) ~= "table" then return false end
    local retired = false
    for _, held in ipairs(pending) do
        if held.taskUid == selected and type(held.attemptKey) == "string" then
            if ask("AHBuyAcknowledgeUnconfirmed", held.attemptKey) == true then
                retired = true
            end
        end
    end
    if retired then
        if type(UI.ClearUnknownLatch) == "function" then
            pcall(UI.ClearUnknownLatch, selected)
        end
        BBB:ShoppingRefresh()
    end
    return retired
end

-- The outstanding attempt for the selected task, or nil: this character's, the one
-- state (d)'s press retires.
local function outstandingAttempt()
    local pending = ask("AHBuyPending", { here = true })
    if type(pending) ~= "table" then return nil end
    for _, held in ipairs(pending) do
        if held.taskUid == selected then return held end
    end
    return nil
end

-- The attempt ANOTHER character made at this market for the selected task, or nil
-- where this character has one of its own. It holds the row in state (d) all the
-- same (AHBuy.lua's `BBB:AHBuyRenderState`), but nothing here can settle it.
function own.attemptElsewhere()
    if outstandingAttempt() ~= nil then return nil end
    local pending = ask("AHBuyPending", { market = true })
    if type(pending) ~= "table" then return nil end
    for _, held in ipairs(pending) do
        if held.taskUid == selected then return held end
    end
    return nil
end

--- The bar's Skip: the next task in the list's own order, selected. NAVIGATION and
--- nothing else — nothing is bought, no receipt is written, and the task walked past
--- keeps whatever state it had, because passing a task is not declining it. Answers
--- the uid now selected, or nil at the end of the list.
-- The row after the selected one in the list the player is looking at, or nil at
-- its end (or with nothing selected).
function own.nextUid()
    local tasks = viewRows()
    for index, task in ipairs(tasks) do
        if task.taskUid == selected then
            local following = tasks[index + 1]
            return following and following.taskUid or nil
        end
    end
    return nil
end

function BBB:ShoppingSkip()
    local nextUid = own.nextUid()
    if nextUid == nil then return nil end
    BBB:ShoppingSelect(nextUid)
    return nextUid
end

-- ── The left pane's provider ────────────────────────────────────────────────

-- Section 9.8a's columns, in its order. The item cell is the contract's icon and
-- name columns as ONE cell and takes what the other two leave (`flex`). On a narrow
-- pane the Max price column gives way first, then the quantity; the status, the one
-- that says what state a row is in, is the last to go (SHOPPING_LIST_STATUS_KEEP).
--
-- SORT IS FIXED TO `displayOrder` — every column carries `sortable = false`: the left
-- pane is a WORK QUEUE in the player's own order, not a table to rank.
--
-- THE MAX PRICE COLUMN carries the PLAYER'S OWN figure for a line of theirs — the
-- copper they typed or saved, which is theirs and not market data (owner 2026-09-25:
-- the menus work on their own, TSM-grade) — and a muted dash for a line with none. A
-- synced row's cap is a plan-compiled figure that waits for the search the player
-- asks for (state (c)), so its cell names the row's source instead: under "All lists"
-- that word is what tells a synced row from the player's own. It is the first column
-- to give way on a narrow pane; the status column, which says "No max price" for a
-- line with none, stays longest.
--
-- THE QUANTITY AND THE STATUS ARE MEASURED (shopping-2): each takes what its longest
-- value needs in the player's language and face (`sample`), between its floor and its
-- ceiling, and the title takes every unit left. A fixed 84 for "12 of 40" and a fixed
-- 72 for "nothing at your cap" cut both the titles and the words. The status is a
-- badge: its tone's glyph beside the word, so a row's state never rests on hue alone.
-- Its `minWidth` is what it keeps before another column goes: a status measured wider
-- narrows toward it, and one measured narrower never narrows at all.
local LIST_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true,
      minWidth = UI.SHOPPING_LIST_ITEM_MIN_WIDTH, sortable = false },
    { key = "qty", cell = "text", titleId = "QTY", dropOrder = 2,
      width = UI.SHOPPING_LIST_QTY_MIN_WIDTH, maxWidth = UI.SHOPPING_LIST_QTY_WIDTH,
      sample = function() return COLS.widestQty() end, sortable = false, justify = "RIGHT" },
    { key = "cap", cell = "money", titleKey = "SHOP_COL_MAX_PRICE",
      titleFallback = "Max price", dropOrder = 1, sortable = false, justify = "RIGHT" },
    -- Set off from the right-justified figure before it: at the list's shared gap
    -- alone "12 of 40" and "Selected" read as one phrase.
    { key = "status", cell = "badge", titleId = "STATUS", dropOrder = 3,
      width = UI.SHOPPING_LIST_STATUS_WIDTH, minWidth = UI.SHOPPING_LIST_STATUS_KEEP,
      maxWidth = UI.SHOPPING_LIST_STATUS_MAX_WIDTH,
      sample = function() return COLS.widestStatus() end, sortable = false,
      inset = UI.SHOPPING_LIST_STATUS_INSET },
}

function TEXT.syncedMark() return label("SHOP_ROW_SYNCED", "Synced") end

-- The closed status vocabulary the left list renders, and it carries NO money value
-- at any rung. The SELECTED task renders its own live render state; every other row
-- renders the run cache's own closed token. Answers the word's id (COLS.badge).
local function statusToken(task)
    -- A row bought in full says so on every row, selected or not — a line of the
    -- player's own, or a synced task: nothing more will be searched or bought for it.
    if own.boughtOut(task) then return "bought" end
    -- And one with no max price says so before any run, rather than "waiting" like a
    -- line Buy next could arm: nothing is bought for it until the player sets one.
    if isLocal(task) and task.capCopper == nil then return "needs_cap" end
    if task.taskUid == selected then
        local state = BBB:ShoppingRenderState()
        if state == "unconfirmed" then return "unconfirmed" end
        if state == "active" then return "searched" end
        return "selected"
    end
    if BBB:ShoppingIsSkipped(task.taskUid) then return "skipped" end
    local run = BBB:ShoppingRunStatus(task.taskUid)
    if COLS.badge[run] ~= nil then return run end
    return "waiting"
end

local provider = {
    columns = LIST_COLUMNS,
    cache = (type(UI.RowCache) == "function") and UI.RowCache(LIST_COLUMNS) or nil,
    rows = {},
    itemIds = {},
    -- The item ids a row currently displays, as a set: the item-info listener
    -- repaints only for one of these (rule 8).
    itemSet = {},
    -- A uid's position in the rows, so a selection made outside the list can be
    -- scrolled into view without walking it.
    indexOf = {},
    -- What the memoized strings were built FROM, per row, so a refill can tell an
    -- unchanged row from one that has to be re-formatted.
    memo = {},
    memoCount = 0,
}

function provider:count() return #self.rows end

function provider:idFor(index)
    local task = self.rows[index]
    return task and task.taskUid or nil
end

function provider:indexOfId(id)
    return self.indexOf[id]
end

-- THE ROW'S OWN NAME WHILE ITS ITEM CANNOT BE READ. The client's item name beats the
-- plan's title (the title is website-authored prose); but a row whose item id the
-- choke will not hand out yet — the auction house is shut — names its task by that
-- title rather than rendering BLANK, and takes the item's own name the moment the
-- house opens. The title goes to the cell AS ITS NAME: the cell's sanitized path, in
-- the name's own colour. Written over the cleared cell instead, it kept the muted
-- glyph's text.low and every such row read greyed out, like a placeholder. It goes
-- as a LABEL: a title is the plan's prose, and looked up as an item's name one that
-- read like another item gave the row that item's link and tooltip. The cell latches
-- on the name, so a rebind of the same title costs one comparison.
--
-- AND THE ICON SLOT KEEPS A MARK (auction-8). The cell hides its icon for a row it
-- cannot name by id, but the name still starts after the icon's room, so a task row
-- showed an empty slot beside its title where the player's own rows show an icon.
-- The slot draws the client's own unknown-item art, greyed in the muted tone, until
-- the item's own art takes it back in its own colours.
UI.SHOPPING_TITLE_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local function bindItem(cell, itemId, title)
    if cell == nil or type(cell.SetItem) ~= "function" then return end
    local titled = itemId == nil and type(title) == "string" and title ~= ""
    if itemId ~= nil then
        cell:SetItem(itemId)
    else
        cell:SetItem(nil, nil, titled and title or nil, true)
    end
    local icon = cell.icon
    if icon == nil then return end
    if titled then
        if not icon._shopTitled then
            icon._shopTitled = true
            call(icon, "SetTexture", UI.SHOPPING_TITLE_ICON)
            if type(UI.TintIcon) == "function" then UI.TintIcon(icon, "text.low") end
        end
        if not shownFlag(icon) then call(icon, "Show") end
    elseif icon._shopTitled then
        -- The item's own art, which SetItem has just drawn (or nothing, for a cell
        -- cleared of its row), in its own colours.
        icon._shopTitled = nil
        if type(UI.TintIcon) == "function" then UI.TintIcon(icon, nil) end
    end
end

function provider:bind(row, index)
    local cells = row.cells
    if type(cells) ~= "table" then return end
    local task = self.rows[index]
    if task == nil then return end
    bindItem(cells.item, self.itemIds[index], task.title)
    -- THROUGH THE WIDGET'S OWN UNTRUSTED SETTER, never a raw `SetText`: `addon/UI/`
    -- carries exactly ONE text sink, and the setter LATCHES on the value, so a row
    -- rebound to the same memoized string costs one comparison.
    if cells.qty ~= nil and type(cells.qty.SetUntrusted) == "function" then
        cells.qty:SetUntrusted(self.cache:Get(index, "qty") or "")
    end
    -- The status badge, by its word's id: the tone's glyph and the word. SetState
    -- latches on the pair, so a rebind of an unchanged row costs a comparison.
    local badge = cells.status
    if badge ~= nil and type(badge.SetState) == "function" then
        local spec = COLS.badge[self.cache:Get(index, "status") or ""] or COLS.badge.waiting
        badge:SetState(spec[1], spec[2], spec[3])
    end
    -- The player's own max price (a dash for none), or the synced row's source word.
    -- Both setters latch, so a rebind of an unchanged row costs a comparison.
    local cap = cells.cap
    if cap ~= nil and type(cap.SetCopper) == "function" then
        if isLocal(task) then
            cap:SetCopper(task.capCopper)
        elseif cap._content ~= "label" or cap._resolver ~= TEXT.syncedMark then
            cap:SetResolver(TEXT.syncedMark)
        end
    end
end

-- Refill the provider from the plan. Every display string is memoized HERE, on the
-- path the data changes on, rather than in `bind`, which runs per row per scroll
-- tick. ONLY WHAT CHANGED IS RE-MEMOIZED: on a two-hundred-row list under a
-- two-hundred-step run that is the difference between forty thousand `format` calls
-- and a few hundred.
local function refillProvider()
    if provider.cache == nil and type(UI.RowCache) == "function" then
        provider.cache = UI.RowCache(LIST_COLUMNS)
    end
    if provider.cache == nil then return provider end
    local rows = viewRows()
    if provider.rows ~= rows then
        provider.cache:InvalidateAll()
        provider.memo = {}
        provider.itemIds = {}
        provider.indexOf = {}
        provider.rows = rows
    end
    for id in pairs(provider.itemSet) do provider.itemSet[id] = nil end
    for index, task in ipairs(rows) do
        -- Asked on every refill: the memo behind it answers a known id in one lookup,
        -- and an id the choke refused while the house was shut is asked again once
        -- the house opens (`visitEpoch`).
        local itemId = itemIdFor(task.taskUid)
        provider.itemIds[index] = itemId
        if itemId ~= nil then provider.itemSet[itemId] = true end
        provider.indexOf[task.taskUid] = index
        local done, wanted = doneOf(task), requestedOf(task)
        local status = statusToken(task) or "waiting"
        local held = provider.memo[index]
        if held == nil or held.done ~= done or held.wanted ~= wanted
            or held.status ~= status then
            provider.memo[index] = { done = done, wanted = wanted, status = status }
            provider.cache:Set(index, "qty", TEXT.listQuantity(done, wanted))
            provider.cache:Set(index, "status", status)
        end
    end
    -- Rows the list no longer has: their memo and their cached strings go with them,
    -- so a shorter plan cannot leave the previous one's text addressable.
    for index = #rows + 1, (provider.memoCount or 0) do
        provider.cache:InvalidateRow(index)
        provider.memo[index] = nil
        provider.itemIds[index] = nil
    end
    provider.memoCount = #rows
    return provider
end

-- ── The difference a stop shows (spec 2026-09-22 section 2.4, item 3) ────────

-- The refusal words AHBuy.lua's revalidation answers, mapped onto the diff panel's
-- own closed reason set (UI/Widgets.lua). Only the ones that MEAN the same thing: a
-- word with no counterpart carries no catalog reason, and the bar's state line takes
-- the LANE's own sentence for it instead (rule 7) — `wrong_page`, the two
-- acknowledgements, a listing that turned out to be the player's own.
DIFF.reason = {
    plan_stale = "plan_stale",
    not_available_here = "realm_changed",
    listing_moved = "listing_gone",
    cap_exceeded = "cap_exceeded",
    insufficient_funds = "funds_short",
    client_error = "identity_unprovable",
    quote_changed = "quote_changed",
    quantity_changed = "qty_changed",
}

-- A moved listing is said by WHAT moved: the lane's identity field that no longer
-- matches (AHBuy.lua check 6) is the difference the player reads, so a re-priced stack
-- is a price change and a smaller one a quantity change rather than "that listing is
-- no longer there". A field with no counterpart here (the seller, the auction's own
-- id, its sale state) is the listing itself having gone. A commodity quote the rows
-- cannot explain (`quoteTotal`, handed back at click two) is the total price having
-- moved past what the rows proved: the difference drawn is that total, before and
-- after, so the stop is titled by the price rather than by a listing that went.
DIFF.moved = {
    buyoutCopper = "price_changed", count = "qty_changed", itemId = "item_changed",
    quoteTotal = "price_changed",
}

--- The diff panel's reason for one of the buy lane's refusal words, read with the
--- refusal's detail where the word alone does not say it, or nil where the catalog
--- ships none and the lane's own sentence is said instead.
function UI.ShoppingDiffReason(reason, detail)
    if type(reason) ~= "string" then return nil end
    -- A neutral house is not another realm: the task's own scope matched, so the stop
    -- draws no "built for another realm" diff and says the lane's own sentence instead.
    if reason == "not_available_here" and type(detail) == "table"
        and detail.cause == "neutral_house" then
        return nil
    end
    if reason == "listing_moved" and type(detail) == "table" then
        return DIFF.moved[detail.field] or DIFF.reason[reason]
    end
    return DIFF.reason[reason]
end

-- AHBuy.lua's refusal `field` onto the diff panel's own field keys (the panel names
-- only its ten). A field with no counterpart is not drawn: a row the panel cannot
-- label is a row the player cannot read.
DIFF.field = {
    buyoutCopper = "totalPrice", total = "totalPrice", maxTotal = "totalPrice",
    quoteTotal = "totalPrice", unit = "unitPrice",
    count = "qty", quantity = "qty", eligible = "qty",
    seller = "slot", saleStatus = "slot", auctionId = "slot",
    itemId = "item",
    money = "funds",
    revision = "planFreshness",
}

-- How a drawn field renders where the lane's value is not the panel's default kind.
DIFF.kind = { revision = "count" }

-- The two identity fields whose values mean nothing to a player: an auction's own id
-- and the client's sale-state code. Drawn as a pair of integers they read as numbers
-- to compare; the stop's sentence already says the listing went, so no row is drawn.
DIFF.unshown = { auctionId = true, saleStatus = true }

-- Whether a funds stop is the purse having FALLEN: the purse when the pane was read
-- covered the cost (the lane's `was`) and the purse now does not. Only then is "you no
-- longer have the money for this" true, and only then is there a before and after.
function own.fundsFell(detail, ctx)
    local cost = type(detail) == "table" and tonumber(detail.was) or nil
    local atRead = type(ctx) == "table" and tonumber(ctx.fundsAtRead) or nil
    return cost ~= nil and atRead ~= nil and atRead >= cost
end

--- The panel field one of the lane's refusal fields is drawn as, or nil.
function UI.ShoppingDiffField(field)
    if type(field) ~= "string" then return nil end
    return DIFF.field[field]
end

-- The fields one stop draws, or nil for a stop with nothing to compare. EVERY PAIR
-- IS A BEFORE AND AN AFTER OF ONE QUANTITY:
--
--   * a moved listing or a recompiled task — the lane's own field, the value the
--     pane was showing against the value the client or the plan now holds;
--   * a price the server moved (`quote_changed`) — the figure agreed or shown, and
--     the server's;
--   * short funds — the purse when the pane was READ (`ctx.fundsAtRead`) against the
--     purse now, and only where the purse at the read covered the cost: that is the
--     one funds stop that is a change. A purse that never held the cost has no before
--     and after; the stop says the cost against the purse in words instead
--     (`own.fundsFell`), and the cost stays on the bar's context line;
--   * a cap breach — the most the cap allows for this fill against what it costs.
local function diffFields(reason, detail, ctx)
    if type(detail) ~= "table" then return nil end
    if reason == "insufficient_funds" then
        if not own.fundsFell(detail, ctx) then return nil end
        return { { key = "funds", kind = "money",
            was = tonumber(ctx.fundsAtRead), now = tonumber(detail.now) } }
    end
    if reason == "cap_exceeded" then
        if detail.field == "quantity" or detail.field == "eligible" then
            return { { key = "qty", kind = "count", was = detail.was, now = detail.now } }
        end
        if detail.field == "unit" then
            return { { key = "unitPrice", kind = "money", was = detail.was, now = detail.now } }
        end
        -- The ceiling on the whole purchase is not the total's "before": the pair
        -- read as a cap that moved. The lane's sentence names both figures instead.
        if detail.field == "maxTotal" then return nil end
        if detail.was ~= nil or detail.now ~= nil then
            return { { key = "cap", kind = "money", was = detail.was, now = detail.now } }
        end
        return nil
    end
    if reason == "quote_changed" then
        return { { key = "totalPrice", kind = "money", was = detail.was, now = detail.now } }
    end
    if reason == "quantity_changed" then
        return { { key = "qty", kind = "count", was = detail.was, now = detail.now } }
    end
    -- A line on the player's own list, edited under the press: the figure the pane
    -- showed against the one the line holds now.
    if reason == "list_changed" then
        if detail.field == "cap" then
            return { { key = "cap", kind = "money", was = detail.was, now = detail.now } }
        end
        if detail.field == "qty" then
            return { { key = "qty", kind = "count", was = detail.was, now = detail.now } }
        end
        return nil
    end
    if DIFF.unshown[detail.field] then return nil end
    -- A slot now holding another item names both items, in the client's own words
    -- (or "#id" while the client has not answered one): "Item 2589 -> 2592" is a
    -- difference nobody can read.
    if detail.field == "itemId" then
        local was, now = tonumber(detail.was), tonumber(detail.now)
        return { { key = "item", kind = "text",
            was = was and own.itemName(was) or nil, now = now and own.itemName(now) or nil } }
    end
    local key = DIFF.field[detail.field]
    if key == nil then return nil end
    return { { key = key, kind = DIFF.kind[detail.field],
        was = detail.was, now = detail.now } }
end

-- The diff a lane refusal draws: its catalog reason — none for a purse that never
-- held the cost, where the lane's sentence names both figures instead — and its
-- fields.
function own.diffFor(reason, detail, ctx)
    local diffReason = UI.ShoppingDiffReason(reason, detail)
    if reason == "insufficient_funds" and not own.fundsFell(detail, ctx) then
        diffReason = nil
    end
    return { reason = diffReason, fields = diffFields(reason, detail, ctx) }
end

-- ── The two acknowledgements (AHBuy.lua checks 7 and 8a) ────────────────────
--
-- Two of the lane's refusal words are QUESTIONS rather than stops: check 7's
-- `over_delivery_unconfirmed` (committed rule D24 records over-delivery, never
-- refuses and never clamps it) and check 8a's SOFT `cap_stale`. NEITHER CAN BE
-- CLEARED BY THE LANE: the request has to arrive carrying `overDeliveryAck` /
-- `capStaleAck`, and this surface is the only thing that can put them there.
--
-- THE SHAPE IS THE BOUNDARY. The acknowledgement is its own press over a rendered
-- question, it buys nothing, and the purchase is still the next press of the Buy
-- affordance — which re-runs every check over the acknowledged request. A YES
-- ANSWERS ONE LISTING: it is bound to the task, its revision and the exact row
-- table the refusal named.

ACK.overDelivery = "over_delivery"
ACK.capStale = "cap_stale"

-- Which acknowledgement a refusal asks for, or nil for a refusal that is a stop.
local function ackKindFor(reason, refusal)
    if reason == "over_delivery_unconfirmed" then return ACK.overDelivery end
    if reason == "cap_stale" then
        -- Past the hard multiple AHBuy.lua disarms outright and no acknowledgement
        -- reopens it, so a press offered there is a press that never works.
        if type(refusal) == "table" and refusal.hard == true then return nil end
        return ACK.capStale
    end
    return nil
end

-- Record what the lane is asking the player to confirm. Every figure is the LANE's
-- own, off the refusal's detail table: this file counts nothing, which is rule 3.
local function noteAckPrompt(taskUid, row, kind, refusal)
    ackPrompt = {
        taskUid = taskUid,
        row = row,
        kind = kind,
        count = tonumber(refusal and refusal.count),
        remaining = tonumber(refusal and refusal.remaining),
        ageSeconds = tonumber(refusal and refusal.ageSeconds),
        maxAgeSeconds = tonumber(refusal and refusal.maxAgeSeconds),
    }
    return ackPrompt
end

-- Is the standing question still about the task and the listing in front of the
-- player? A prompt that outlived either describes nothing.
local function ackPromptLive()
    if type(ackPrompt) ~= "table" then return nil end
    if ackPrompt.taskUid ~= selected then return nil end
    if ackPrompt.row ~= BBB:ShoppingListing() then return nil end
    return ackPrompt
end

-- The acknowledgements already given for THIS listing and THIS revision, written
-- onto the request the confirm button carries. The flags only repeat a press the
-- player made, and AHBuy.lua asks its own two questions again against them.
local function withAcks(task, row, request)
    if type(ack) ~= "table" then return request end
    if ack.taskUid ~= task.taskUid or ack.row ~= row
        or ack.revision ~= task.revision then
        return request
    end
    if ack[ACK.overDelivery] then request.overDeliveryAck = true end
    if ack[ACK.capStale] then request.capStaleAck = true end
    return request
end

-- The question a live prompt asks, as a resolver, or nil.
local function ackQuestion(prompt)
    if prompt == nil then return nil end
    if prompt.kind == ACK.overDelivery then
        local count, remaining = prompt.count or 0, prompt.remaining or 0
        return function() return TEXT.overDelivery(count, remaining) end
    end
    if prompt.kind == ACK.capStale then
        -- Both spans in the shared age form ("2 h ago", "1 h"), never a minutes-only
        -- count that reads "1440m ago" for a day.
        local ageSeconds, maxSeconds = prompt.ageSeconds or 0, prompt.maxAgeSeconds or 0
        return function()
            local age = BBB.AgeAgoText(ageSeconds) or ""
            local allowed = BBB.AgeSpanText(maxSeconds) or BBB.AgeAgoText(maxSeconds) or ""
            return TEXT.capStale(age, allowed)
        end
    end
    return nil
end

--- The player's acknowledgement press: the explicit yes checks 7 and 8a ask for.
---
--- It BUYS NOTHING. It records a yes bound to the exact listing table and task
--- revision the refusal named; the purchase is still the next press of the Buy
--- affordance. The press that raised the question stands in review over the request
--- WITHOUT the yes, so that review is abandoned here and the affordance re-arms over
--- one that carries it. Answers whether a standing question was answered.
function BBB:ShoppingAcknowledgeListing()
    local prompt = ackPromptLive()
    if prompt == nil then return false end
    local task = taskByUid(prompt.taskUid)
    if task == nil then return false end
    if type(ack) ~= "table" or ack.taskUid ~= prompt.taskUid
        or ack.row ~= prompt.row or ack.revision ~= task.revision then
        ack = { taskUid = prompt.taskUid, row = prompt.row, revision = task.revision }
    end
    ack[prompt.kind] = true
    ackPrompt = nil
    abandonReviews(prompt.taskUid)
    BBB:ShoppingRefresh()
    return true
end

-- ── Refresh plumbing, declared before the views that call it ────────────────

local refreshScheduled = false
local runScheduledRefresh = function()
    refreshScheduled = false
    pcall(BBB.ShoppingRefresh, BBB)
end

-- ONE REPAINT PER FRAME for a burst (rule 8): an item event, a lane observation, a
-- press's own aftermath. Synchronous where the client publishes no timer, so a
-- client without one still repaints rather than going quiet.
local function scheduleRefresh()
    if refreshScheduled then return true end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function"
        or not pcall(timer.After, 0, runScheduledRefresh) then
        pcall(BBB.ShoppingRefresh, BBB)
        return true
    end
    refreshScheduled = true
    return true
end
own.scheduleRefresh = scheduleRefresh

-- A repaint of its OWN on the next frame, never folded into one already pending. The
-- server's quote is recorded by the lane's handler for the same event this answers,
-- and a refresh scheduled before that event may already be queued ahead of it: the
-- line would then be drawn from the moment the quote landed and read a second later.
local runQuoteRefresh = function() pcall(BBB.ShoppingRefresh, BBB) end

local function scheduleQuoteRefresh()
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function"
        or not pcall(timer.After, 0, runQuoteRefresh) then
        pcall(BBB.ShoppingRefresh, BBB)
    end
    return true
end

-- The two purchase affordances of every mounted view.
local function eachButton(fn)
    for _, view in ipairs(views) do
        local detail = view.detail
        if type(detail) == "table" then
            fn(view, detail.buy)
            fn(view, detail.buyCommodity)
        end
    end
end

-- Take down every standing stop over `uid` (every task when nil), or over every task
-- but `keep`. The player moved past it — a new search, an answered question, a loaded
-- page, another task picked — so the press stands down and re-arms over the new facts
-- instead of staying in review over the old.
--
-- A PURCHASE STANDING AT STAGE TWO GOES WITH ITS STOP: a stop there means the quote
-- cannot be paid as it stands, so the client is handed its purchase back rather than
-- left holding one no press can finish.
abandonReviews = function(uid, keep)
    eachButton(function(_, button)
        if type(button) ~= "table" or call(button, "Phase") ~= "review" then return end
        local ctx = call(button, "Context")
        local owner = type(ctx) == "table" and ctx.taskUid or nil
        if uid ~= nil and owner ~= nil and owner ~= uid then return end
        if keep ~= nil and owner == keep then return end
        local stage = call(button, "Stage")
        if type(stage) == "number" and stage > 1 then
            ask("AHBuyCancelPurchase", "quantity_changed")
        end
        call(button, "Disarm")
    end)
    if stop ~= nil and (uid == nil or stop.taskUid == uid)
        and (keep == nil or stop.taskUid ~= keep) then
        stop = nil
    end
end

-- ── The lane's own conclusion, told to the press (rule 7) ───────────────────
--
-- A press that sent money waits on the game; the LANE decides what happened (a
-- success event, a failure event, the money delta, or nothing) and closes its own
-- observation window. The press used to learn none of that: it waited out its own
-- deadline and latched `unknown` over a purchase the client had CONFIRMED, holding
-- the task in review under "the game never said whether that went through". The
-- press is now settled from the lane's verdict, read after the lane's own handlers
-- ran, and never from a guess.

local function observeSeconds()
    return math.max(0, tonumber(BBB.AH_BUY_OBSERVE_SECONDS) or 10)
end

-- The press's own deadline, one second past the lane's: the lane concludes first and
-- the press is told, and only a lane that concluded nothing leaves the press to its
-- own `unknown`.
local function pressDeadline()
    return observeSeconds() + 1
end

local dropBoughtRow

local function observeLane()
    local held = watch
    if held == nil then return false end
    local outcome = ask("AHBuyOutcome")
    if type(outcome) ~= "table" or outcome.attemptKey ~= held.attemptKey then
        return false
    end
    watch = nil
    local button = held.button
    local phase = call(button, "Phase")
    if phase == "pending" or phase == "blizzard_confirm" then
        -- The bar keeps saying what happened until the player's next move: `bought`,
        -- or the house's own reason it did not complete. Recorded BEFORE the settle,
        -- which is what paints it.
        if outcome.outcome == "confirmed" then
            notice = { taskUid = held.taskUid, kind = "confirmed" }
            dropBoughtRow(held.taskUid, held.row)
            call(button, "Settle", "confirmed")
        elseif outcome.outcome == "failed" then
            notice = { taskUid = held.taskUid, kind = "failure", code = outcome.failure }
            call(button, "Settle", "failed",
                outcome.failure == "protection_refused" and "refused_by_client"
                    or "purchase_failed")
        else
            call(button, "Settle", "unknown")
        end
    end
    scheduleRefresh()
    return true
end

-- Hoisted once: the frame after an outcome event, so the lane's own handler for the
-- same event has run.
local observeSoon = function() observeLane() end

local function scheduleObserve(delay)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        return observeLane()
    end
    return (pcall(timer.After, delay or 0, observeSoon))
end

-- The last concluded attempt's key. Read before a money call, so a lane that
-- concluded INSIDE the call (a success event the client answered at once) is
-- recognised by a key that moved.
local function lastAttemptKey()
    local outcome = ask("AHBuyOutcome")
    return type(outcome) == "table" and outcome.attemptKey or nil
end

local function beginWatch(ctx, before)
    if type(ctx) ~= "table" then return end
    local state = ask("AHBuyState")
    local key = type(state) == "table" and type(state.attempt) == "table"
        and state.attempt.attemptKey or nil
    if key == nil then
        local after = lastAttemptKey()
        if after ~= nil and after ~= before then key = after end
    end
    if key == nil then return end
    local request = type(ctx.request) == "table" and ctx.request or {}
    watch = { button = ctx.button, taskUid = ctx.taskUid, attemptKey = key,
        row = request.row }
    -- The lane's own window closes on its clock; the press is told a quarter second
    -- later, and a success event answers sooner through the listener below.
    scheduleObserve(observeSeconds() + 0.25)
    scheduleObserve(0)
end

-- What a CONFIRMED purchase does to the reading behind it, and it depends on what the
-- row addressed.
--
--   * A modern auction is addressed by an id the house keeps stable, so the one just
--     bought is gone and every other row still names its own auction: the band drops
--     that row and the next press is armed over the next listing.
--   * A legacy row is an index into a page the purchase has just re-numbered, and a
--     commodity row is the whole market for the item, which our own purchase has just
--     moved. Neither reading describes the house any more, so it is dropped and the
--     pane asks for a new search rather than arming a press over a stale one.
--
-- A NEW reading rather than an edit of the old one: the rows table is the search
-- adapter's own answer, and the adapter's last result must keep saying what it read.
dropBoughtRow = function(uid, row)
    if type(snapshot) ~= "table" or snapshot.taskUid ~= uid then return end
    local addressed = type(row) == "table" and row.commodity ~= true
        and row.auctionId ~= nil
    local result = snapshot.result
    if not addressed or type(result) ~= "table" or type(result.rows) ~= "table" then
        dropSnapshot()
        return
    end
    local kept, copy = {}, {}
    for _, entry in ipairs(result.rows) do
        if entry ~= row then kept[#kept + 1] = entry end
    end
    for key, value in pairs(result) do copy[key] = value end
    copy.rows = kept
    snapshot.result = copy
end

-- ── One view ────────────────────────────────────────────────────────────────

-- Is this view the one the player is actually looking at? Only that one arms the
-- purchase: `UI.ConfirmButton` refuses a task another live button already holds, so
-- arming the hidden mount as well would leave whichever view painted second
-- explaining a refusal the player cannot act on.
local function viewIsVisible(view)
    local container = view.container
    if type(container) ~= "table" then return true end
    if type(container.IsVisible) == "function" then
        local ok, shown = pcall(container.IsVisible, container)
        if ok then return shown and true or false end
    end
    if type(container.IsShown) == "function" then
        local ok, shown = pcall(container.IsShown, container)
        if ok then return shown and true or false end
    end
    return true
end

-- A press sized to its own caption, between a floor and a ceiling: the caption's
-- width in this client's font (and this translation) is what a hand-typed width
-- used to guess at.
local function fitPress(button, floor, ceiling, region)
    if type(button) ~= "table" then return nil end
    local width = math.floor(textWidth(region or button.caption) + 2 * LAYOUT.PRESS_PADDING + 0.5)
    if width < floor then width = floor end
    if ceiling ~= nil and width > ceiling then width = ceiling end
    call(button, "SetWidth", width)
    return width
end

-- The widest of several captions one press may carry, measured on its own region.
local function fitPressToWords(button, floor, ceiling, words)
    if type(button) ~= "table" then return nil end
    local widest = floor
    for _, word in ipairs(words) do
        if type(button.SetKey) == "function" then button:SetKey(word[1], word[2]) end
        local width = fitPress(button, floor, ceiling)
        if type(width) == "number" and width > widest then widest = width end
    end
    call(button, "SetWidth", widest)
    return widest
end

-- The purchase affordances, BUILT FROM THE MECHANISM RECORD AND REBUILT WHEN IT MOVES.
--
-- The mechanism is read once, when the control is created — so a client that refuses
-- the buy call mid-session used to leave a clickable Buy-next standing for the rest
-- of it. `onMechanismChanged` calls this again. The old controls are disarmed and
-- hidden rather than destroyed: WoW frames cannot be destroyed, and this runs at most
-- twice per FAMILY per session.
--
-- TWO CONTROLS, ONE SLOT, because the two auction-house lanes end differently. Both
-- are built into the action bar's PRIMARY slot, and the paint puts the one the armed
-- row belongs to there (`bar:SetPrimary`, which is also what ATTACHES a press to the
-- bar: a press built with the bar handed to it would keep writing the bar's state
-- line while it is not the bar's primary).
local mountBuyConfirm

local function outcomeFor(view)
    -- What the confirm machinery tells the surface. `blocked` is a stop drawn inside
    -- the click (the widget has just written its own reason); the lane's own words go
    -- over it here, in the same click. A failure the lane has a sentence for stays on
    -- the bar as a notice after the press re-arms.
    return function(ctx, result, code)
        local uid = type(ctx) == "table" and ctx.taskUid or nil
        if result == "attempted" then
            if notice ~= nil and notice.taskUid == uid then notice = nil end
            return
        end
        if result == "blocked" then
            if view.paintStop then pcall(view.paintStop) end
            -- The bar grew for the difference; the compact stack re-lays itself on
            -- the next frame so the list shrinks rather than the bar overlapping it.
            scheduleRefresh()
            return
        end
        if result == "failed" and type(code) == "string"
            and type(ask("AHBuyRefusalText", code)) == "string" then
            notice = { taskUid = uid, code = code }
        end
        if result == "cancelled" and code == "quote_expired" then
            notice = { taskUid = uid, code = code }
        end
        if view.paintNotice then pcall(view.paintNotice) end
        scheduleRefresh()
    end
end

mountBuyConfirm = function(view)
    local detail = type(view) == "table" and view.detail or nil
    if type(detail) ~= "table" then return false end
    local bar = detail.bar
    local slot = type(bar) == "table" and type(bar.slots) == "table" and bar.slots.primary
        or detail

    -- BOTH previous controls, always: a mount that stood one of them down would leave
    -- the other still built over the call the client had just refused.
    call(detail.buy, "Disarm")
    call(detail.buy, "Hide")
    call(detail.buyCommodity, "Disarm")
    call(detail.buyCommodity, "Hide")

    -- The final revalidation, shared by both purchase affordances: AHBuy.lua's checks
    -- run again immediately before the call. A no is RECORDED (`stop`) before the
    -- widget draws it, so the bar can say it in the lane's own words and offer the
    -- press that clears it.
    local function revalidateBuy(ctx)
        local request = ctx and ctx.request
        -- A DRAFT IS AN INPUT THE PRESS DEPENDS ON. A max price or quantity typed for
        -- this line and not yet saved (a click on the press does not take the keyboard
        -- from the box) is saved NOW, quietly — no repaint inside the click — so the
        -- lane's L1 check finds the line moved and stops with both figures, instead of
        -- buying under the old ones while the box shows the new. One it cannot read
        -- stops the press outright.
        if type(request) == "table" and request.lane == "local" then
            own.commitDrafts(request.taskUid, true)
            if own.draftPending(request.taskUid) then
                stop = { taskUid = ctx.taskUid, reason = "list_changed",
                    detail = { field = "draft", lane = "local" } }
                return false, {}
            end
        end
        -- A press still standing over a reading a moved listing took away has nothing
        -- left to check: the lane is not asked to read the old row again, and the
        -- same stop stands until the player searches.
        if type(stop) == "table" and stop.readingGone and ctx ~= nil
            and stop.taskUid == ctx.taskUid and not searched() then
            return false, stop.diff
        end
        local prepared, reason, refusal = ask("AHBuyRevalidate", request)
        if prepared ~= nil then return true end
        local uid = ctx and ctx.taskUid
        stop = { taskUid = uid, reason = reason, detail = refusal }
        -- Two of the lane's words are QUESTIONS rather than stops (checks 7 and 8a).
        -- The press stops to ask, the question goes on the bar, and the answer is its
        -- own press, never this one.
        local kind = ackKindFor(reason, refusal)
        if kind ~= nil then
            noteAckPrompt(uid, request and request.row, kind, refusal)
            stop.ack = kind
            return false, {}
        end
        -- A listing that moved took the reading with it: the row the press was armed
        -- over is not on the house any more, so the pane lets go of the reading and
        -- the next step is a new search rather than a Review that re-reads the same
        -- moved row and stops again. The stop and its difference stay on the bar.
        local diff = own.diffFor(reason, refusal, ctx)
        stop.fundsNeverCovered = reason == "insufficient_funds"
            and not own.fundsFell(refusal, ctx)
        if reason == "listing_moved" then
            stop.readingGone, stop.diff = true, diff
            if searched() and snapshot.taskUid == uid then dropSnapshot() end
        end
        return false, diff
    end

    -- Click one, and on the commodity lane it is NOT the money call:
    -- `AHBuyCommit` routes a modern commodity row to `StartCommoditiesPurchase`,
    -- which asks the server for a price and moves nothing.
    local function commitBuy(ctx)
        local ok, reason = ask("AHBuyCommit", ctx and ctx.request)
        -- The pane repaints on the next frame either way: a quote line to open, or a
        -- refusal to say.
        scheduleRefresh()
        if ok == true then return true end
        return false, (type(reason) == "string" and reason) or "client_error"
    end

    -- The addressed lane's click, which IS the purchase. One purchase, one yes: the
    -- acknowledgement is spent with the press it authorised.
    local function commitBuyOnce(ctx)
        local before = lastAttemptKey()
        local ok, reason = commitBuy(ctx)
        if ok == true then
            ack, ackPrompt = nil, nil
            beginWatch(ctx, before)
        end
        return ok, reason
    end

    local function buyMechanism()
        return (type(UI.ConfirmMechanism) == "function"
            and UI.ConfirmMechanism("buy")) or "insecure-call"
    end

    local function remount()
        mountBuyConfirm(view)
        scheduleRefresh()
    end
    local outcome = outcomeFor(view)

    -- The purchase affordance. ONE STAGE rather than a bare `perform`, for the
    -- stage's own deadline: the press waits one second past the lane's observation
    -- window, so the lane's verdict reaches it first.
    detail.buy = UI.ConfirmButton(slot, {
        family = "buy",
        mechanism = buyMechanism(),
        caption = "BUY_NEXT",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        onMechanismChanged = remount,
        outcome = outcome,
        -- THE GUIDED FALLBACK, DECLARED AT BUILD, because `buy` takes
        -- player-executes on the MODERN house (UI/Widgets.lua's MECHANISM_DEFAULTS),
        -- and a button built without it refuses to build at all there. The sentence
        -- is the CATALOG's generic instruction rather than a key of this file's own.
        guided = { instructionId = "GENERIC" },
        revalidate = revalidateBuy,
        stages = { { perform = commitBuyOnce, deadlineFn = pressDeadline } },
    })

    -- THE COMMODITY LANE'S OWN AFFORDANCE, a SECOND control because the two lanes end
    -- differently: a staged button whose first stage never sees its await event
    -- settles `cancelled` and CANCELS the client's standing purchase, which is right
    -- for a quote that aged out and wrong for an addressed bid — that one has to close
    -- at `unknown` and latch. TWO CLICKS, and the client is what makes that so:
    -- `StartCommoditiesPurchase` and `ConfirmCommoditiesPurchase` are two `#hwevent`
    -- calls with a server round trip between them.
    detail.buyCommodity = UI.ConfirmButton(slot, {
        family = "buy",
        mechanism = buyMechanism(),
        caption = "BUY_NEXT",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        onMechanismChanged = remount,
        outcome = outcome,
        guided = { instructionId = "GENERIC" },
        revalidate = revalidateBuy,
        stages = {
            {
                perform = commitBuy,
                awaitEvents = { "COMMODITY_PRICE_UPDATED" },
                failEvents = { "COMMODITY_PRICE_UNAVAILABLE" },
                -- The CLIENT's own deadline where it publishes one, read through the
                -- lane so one file owns the feature detection.
                deadlineFn = function()
                    local quote = ask("AHBuyQuote")
                    return type(quote) == "table" and tonumber(quote.expiresIn) or nil
                end,
            },
            {
                -- Click two: pay the quote the line is showing, and NOTHING else. The
                -- figures come off `quoteShown` — what was rendered — so a server that
                -- re-priced under the player comes back as `quote_changed` with both
                -- numbers instead of being paid.
                perform = function(ctx)
                    local shown = quoteShown
                    -- `paintQuote` only ever records the SERVER's figure, so this is a
                    -- boundary assertion: no future writer of `quoteShown` can make
                    -- the money call reachable without a rendered figure.
                    if type(shown) ~= "table" or shown.totalCopper == nil then
                        return false, "quote_unavailable"
                    end
                    local request = (ctx and ctx.request) or {}
                    if shown.taskUid ~= request.taskUid then
                        return false, "no_purchase_started"
                    end
                    local before = lastAttemptKey()
                    local ok, reason, refusal = ask("AHBuyConfirm", {
                        taskUid = request.taskUid,
                        taskRevision = request.taskRevision,
                        row = request.row,
                        overDeliveryAck = request.overDeliveryAck,
                        capStaleAck = request.capStaleAck,
                        quantity = shown.quantity,
                        totalCopper = shown.totalCopper,
                    })
                    scheduleRefresh()
                    if ok == true then
                        ack, ackPrompt = nil, nil
                        beginWatch(ctx, before)
                        return true
                    end
                    -- A refusal BEFORE the money call. The difference it names travels
                    -- as the third value, for a widget that holds the stage over it.
                    reason = (type(reason) == "string" and reason) or "client_error"
                    local diff = own.diffFor(reason, refusal, ctx)
                    stop = { taskUid = request.taskUid, reason = reason, detail = refusal,
                        fundsNeverCovered = reason == "insufficient_funds"
                            and not own.fundsFell(refusal, ctx) }
                    -- A LISTING THAT MOVED TOOK THE READING WITH IT here too, as it
                    -- does at click one (revalidateBuy): the lane has handed the
                    -- purchase back, and the widget holds only `quote_changed`, so this
                    -- press ends rather than standing in review. The reading goes and
                    -- the stop keeps its difference, so the pane draws it over a greyed
                    -- press with Search this item as the next step (paintView's state
                    -- (b), own.paintGoneStop), instead of re-arming click one over the
                    -- rows the lane just let go of (auction-2).
                    if reason == "listing_moved" then
                        stop.readingGone, stop.diff = true, diff
                        if searched() and snapshot.taskUid == request.taskUid then
                            dropSnapshot()
                        end
                    end
                    return false, reason, diff
                end,
                deadlineFn = pressDeadline,
            },
        },
        -- The stage-1 answer. The quote it describes is recorded by AHBuy.lua's own
        -- listener, which may not have run yet on this frame, so the repaint is
        -- scheduled for the NEXT frame; it renders and arms nothing.
        quote = function(ctx)
            -- THE READING CLICK TWO PAYS IS THE QUOTE, NOT THE SEARCH: the freshness
            -- belt measures the server's answer, which has just arrived.
            if type(ctx) == "table" then ctx.asOf = frameNow() end
            scheduleQuoteRefresh()
            return true
        end,
    })
    -- Neither is on screen until the paint puts one of them in the bar's slot.
    call(detail.buy, "Hide")
    call(detail.buyCommodity, "Hide")
    return detail.buy ~= nil and detail.buyCommodity ~= nil
end

-- A stack child that is only a positioning box for one line of regions: its height
-- is what the layout decided it needs, and the stack measures it through that.
local lineRowHeight = function(self) return self._shopHeight or 0 end

local function lineRow(parent, height)
    local frame = UI.Frame(parent, {})
    if frame == nil then return nil end
    frame._shopHeight = height
    frame.ContentHeight = lineRowHeight
    return frame
end

local function buildBand(detail)
    local band = lineRow(detail, LAYOUT.BAND_HEAD_HEIGHT + LAYOUT.BAND_ROW_HEIGHT)
    if band == nil then return nil end
    detail.bandFrame = band
    detail:Add(band, { measure = true })
    detail.bandHead = {}
    detail.band = {}
    -- ALL SEVEN built, whatever the player has chosen: WoW frames cannot be destroyed,
    -- so a band rebuilt on every column change would leak a full set of regions per
    -- change. The layout places the chosen ones that fit and the paint CLEARS the
    -- rest, which is rule 2 applied to a column the player turned off.
    for _, token in ipairs(UI.SHOPPING_COLUMNS) do
        local head = UI.Label(band, { font = "small", color = "text.low",
            width = columnWidth(token), justify = COLS.justify[token] })
        detail.bandHead[token] = head
        band["head" .. token] = head
    end
    for index = 1, UI.SHOPPING_LISTING_ROWS do
        local row = {}
        for _, token in ipairs(UI.SHOPPING_COLUMNS) do
            local kind = COLS.kind[token]
            local opts = { width = columnWidth(token), justify = COLS.justify[token] }
            local cell
            if kind == "money" then
                opts.mode = "table"
                cell = UI.MoneyText(band, opts)
            elseif kind == "number" then
                cell = UI.Value(band, opts)
            else
                opts.font = "small"
                opts.color = "text.mid"
                cell = UI.Label(band, opts)
            end
            row[token] = cell
            band["band" .. index .. token] = cell
            -- A named handle on the pane as well, which is what the suites read.
            detail["band" .. index .. token] = cell
        end
        detail.band[index] = row
    end
    return band
end

-- ── The line editor (a line on the player's own list) ───────────────────────
--
-- Quantity, the max price each (the FIXED copper figure the purchase is bounded by),
-- the market line for THIS item with each figure's source and age, the two presses
-- that save a market figure as the max price, and the line's own two presses. Built
-- once per view and shown only for a local line: a plan row stays read-only here.
-- Every region hangs off the detail pane by a plain handle, so the price fences'
-- frame walks read it like every other region.
own.MARKET_ROW_HEIGHT = 20

-- The editor grid's rows, by id: plain data ids the grid does not already answer to
-- (a row is published on the grid under its id, beside the stepper and the box).
own.FIELD = { qty = "qtyField", cap = "capField", market = "market", buyout = "buyout" }

-- The market line's two figures, in the order they are drawn. Each is a grid of one
-- row (`grid`, its row's `id`), the row under it that holds its source and age when
-- they stand there (`ageRow`), the quote's field it shows (`field`), the chip's own
-- word for whose age to say (`figure`), and the press that saves it as the max price.
own.FIGURES = {
    { grid = "marketGrid", ageRow = "marketAgeRow", id = own.FIELD.market,
      field = "market", figure = "market", press = "useMarket", label = TEXT.marketLabel },
    { grid = "buyoutGrid", ageRow = "buyoutAgeRow", id = own.FIELD.buyout,
      field = "buyout", press = "useBuyout", label = TEXT.buyoutLabel, gap = "xs" },
}

-- The room the mark before a line under the max price box takes: the warn state's
-- glyph in its own hue, beside words in the primary text colour, so the reason is not
-- the faintest line on the pane and is never said by colour alone.
own.HINT_GLYPH_ROOM = 16

-- Whether a frame takes the pointer's motion (and where the client cannot say so
-- apart, the mouse): for a row whose hover says more than the row can.
function own.setHover(frame, on)
    if type(frame) ~= "table" or frame._shopHover == on then return end
    frame._shopHover = on
    if call(frame, "SetMouseMotionEnabled", on) == false then
        call(frame, "EnableMouse", on)
    end
end

-- A market figure's source and age on its grid's hover, for the one shape that can
-- still cut them: a pane too short to stand them under their figures keeps them
-- beside (own.squeezeEditor), and a sentence wider than the room there is cut. The
-- grid takes the pointer only while that is so (own.layoutAges).
function own.hoverAge(grid, spec)
    if type(UI.AttachTooltip) ~= "function" or type(grid) ~= "table" then return false end
    -- The sentence as drawn (GetText), not the chip's own latch: the harness keeps its
    -- shown flag in a field of the same name.
    return (pcall(UI.AttachTooltip, grid, {
        captionFn = spec.label,
        bodyFn = function()
            local text = call(grid.ageChip, "GetText")
            return type(text) == "string" and text or nil
        end,
    }))
end

function own.buildEditor(detail)
    -- ONE GRID (shopping-4): label | value | source, every label in one column as wide
    -- as the widest of the four, every value starting at one x. The flow it replaces
    -- placed each control where its caption happened to end, so the max price box
    -- moved between lines as a line's source came and went, and every figure under it
    -- started somewhere else.
    local editRow = UI.FieldRows(detail, { density = "header" })
    detail.editRow = editRow
    detail:Add(editRow, { measure = true })
    editRow.qty = UI.Stepper(editRow, {
        min = 1, max = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999, width = 96,
        -- A press of - or +, or a typed figure committed by Enter or by leaving the
        -- box: saved onto the line the figure was typed FOR (else the line on the
        -- editor), never onto whichever line is selected by then.
        onChange = function(value)
            if own.painting then return end
            local key = own.qtyDraftKey or own.editorKey
            own.qtyDraftKey, own.qtyDraftBox = nil, nil
            if key ~= nil then BBB:ShoppingSetLineQty(key, value) end
        end,
    })
    local qtyBox = editRow.qty and editRow.qty.box
    if qtyBox ~= nil and type(qtyBox.HookScript) == "function" then
        -- A typed quantity is a draft of the line on the editor. A change the client
        -- reports as not the player's (the stepper writing its own value) is not one.
        pcall(qtyBox.HookScript, qtyBox, "OnTextChanged", function(_, userInput)
            if own.painting or userInput == false or own.editorKey == nil then return end
            own.qtyDraftKey, own.qtyDraftBox = own.editorKey, editRow.qty
            own.noteDraft()
        end)
    end
    -- Escape backs out: the saved quantity goes back in the box and nothing is saved.
    call(qtyBox, "SetScript", "OnEscapePressed", function(box)
        own.qtyDraftKey, own.qtyDraftBox = nil, nil
        local row = taskByUid(own.editorKey)
        if isLocal(row) then
            own.painting = true
            pcall(editRow.qty.SetValue, editRow.qty, tonumber(row.requestedQty) or 1, true)
            own.painting = false
        end
        call(box, "ClearFocus")
        own.noteDraft()
    end)
    editRow.cap = UI.MoneyInput(editRow, {
        width = own.CAP_BOX_WIDTH,
        -- Enter saves the draft onto its own line; one the box cannot read stays in
        -- the box, and the hint under it says how to type an amount.
        onEnter = function()
            if own.painting then return end
            own.saveCapDraft(false)
            own.noteDraft()
        end,
        onChange = function(_, valid)
            if own.painting or own.editorKey == nil then return end
            -- What the player is typing is a DRAFT of the line on the editor until it
            -- is saved: a repaint never writes the saved figure over it.
            own.capDraftKey, own.capDraftBox = own.editorKey, editRow.cap
            own.capInvalid, own.capRefused = not valid, nil
            own.echo(editRow, editRow.cap and editRow.cap:GetCopper() or nil)
            own.noteDraft()
        end,
    })
    if editRow.cap ~= nil then call(editRow.cap.echo, "Hide") end
    if editRow.cap ~= nil and type(editRow.cap.HookScript) == "function" then
        -- Leaving the box saves what it holds, as Enter does, onto the line it was
        -- typed for — when it can read it.
        pcall(editRow.cap.HookScript, editRow.cap, "OnEditFocusLost", function(box)
            if own.capDraftBox == box then own.saveCapDraft(false) end
        end)
    end
    -- Escape backs out: the saved max price goes back in the box and nothing is saved.
    call(editRow.cap, "SetScript", "OnEscapePressed", function(box)
        own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused = nil, nil, nil, nil
        local row = taskByUid(own.editorKey)
        own.painting = true
        pcall(box.SetCopper, box, isLocal(row) and row.capCopper or nil)
        own.painting = false
        own.echo(editRow, nil)
        call(box, "ClearFocus")
        own.noteDraft()
        if own.scheduleRefresh ~= nil then own.scheduleRefresh() end
    end)
    -- Tab and Shift-Tab move between the two boxes, in reading order.
    if type(UI.ChainFocus) == "function" then
        pcall(UI.ChainFocus, { qtyBox, editRow.cap })
    end

    local field = own.FIELD
    editRow:AddRow(field.qty, { labelResolver = TEXT.qtyLabel, kind = "control",
        control = editRow.qty, controlWidth = 96 })
    -- The max price row: the box, and beside it, while the box holds a draft that
    -- differs from the saved figure, the amount the box reads (`own.echo`).
    editRow:AddRow(field.cap, { labelResolver = TEXT.capEditLabel, kind = "control",
        control = editRow.cap, controlWidth = own.CAP_BOX_WIDTH })
    local capField = editRow[field.cap]
    editRow.qtyLabel = editRow[field.qty] and editRow[field.qty].label
    editRow.capLabel = capField and capField.label
    -- The amount the box read, in coins, in the max price row's source slot while a
    -- draft is in the box. The widget's own echo stays down: it hangs off the box's
    -- right edge at its own offset, outside the grid's slot. In the pane's one money
    -- style, the short table form (design-4, as the cap line under it).
    editRow.capEcho = UI.MoneyText(editRow, { mode = "table", justify = "LEFT", pad = false })
    if editRow.capEcho ~= nil and editRow.cap ~= nil then
        call(editRow.capEcho, "SetPoint", "LEFT", editRow.cap, "RIGHT", themeSpace("sm", 4), 0)
        call(editRow.capEcho, "Hide")
    end

    -- Why the box's amount was not saved, under the grid: the warn mark and the words.
    detail.capHint = UI.TextBlock(detail, { maxLines = 2, font = "small", color = "text.hi" })
    detail:Add(detail.capHint, { measure = true })
    local hint = detail.capHint
    if hint ~= nil then
        -- The mark is a word-less badge in the warn state: the state's own glyph in
        -- its own hue, painted by the badge (and repainted on a colour-vision change).
        hint.glyph = UI.Badge(hint, { state = "warn", width = UI.BADGE_GLYPH_SLOT or 12,
            point = { "TOPLEFT", hint, "TOPLEFT", 0, 1 } })
        call(hint.glyph, "SetState", "warn")
        call(hint.text, "ClearAllPoints")
        call(hint.text, "SetPoint", "TOPLEFT", hint, "TOPLEFT", own.HINT_GLYPH_ROOM, 0)
        call(hint.text, "SetPoint", "TOPRIGHT", hint, "TOPRIGHT", 0, 0)
        -- The words fold at the block's width less the mark's room, whoever tells it
        -- the width (the stack tells every measured child before it measures it).
        local setTextWidth = hint.SetTextWidth
        function hint:SetTextWidth(width)
            local w = tonumber(width)
            if w == nil then return false end
            return setTextWidth(self, math.max(1, w - own.HINT_GLYPH_ROOM))
        end
    end

    -- WHERE THE SAVED MAX PRICE CAME FROM, under the box at the value column: "your
    -- price · set 3 m ago", "from market value · set just now". Its own line, because
    -- beside a 104-wide box in the 356-wide dock the slot held 122 units and a German
    -- or a "from market value" source needed 165. Cleared, not merely moved, while the
    -- box holds a draft it does not describe (`own.echo`).
    local sourceRow = lineRow(detail, 0)
    detail.capSourceRow = sourceRow
    detail:Add(sourceRow, { measure = true })
    editRow.capSource = UI.Label(sourceRow, { font = "small", color = "text.low" })

    -- THE MARKET LINE: the market value and the min buyout, each a one-row grid of its
    -- own under the max price's source, whose label column the layout holds as wide as
    -- the editor's (`own.layoutEditor`), so every value on the pane starts at one x.
    --
    -- EACH FIGURE'S SOURCE AND AGE (UI.SourceAgeChip, the tooltip's own words) STANDS
    -- BESIDE THE FIGURE WHERE BOTH SENTENCES FIT THERE, ELSE UNDER IT (own.layoutAges),
    -- on a line of its own at the value column, as the max price's source does. Beside
    -- the figure alone it was cut wherever the sentence outgrew what the label and
    -- money columns leave of the pane: every language at 1.4x text, Spanish at its own
    -- width, and WoW Forever's "from your scan · last scanned 2 m 14 s ago" in
    -- English, with no hover to read the rest. The chips are the PANE's children,
    -- because they stand in either place and a region drawn outside its parent's box
    -- is a layout fault; this file places them and shows them with their figure (the
    -- kit's own chip slot is beside the figure only), and each grid keeps the handle
    -- (`ageChip`). The row under each grid holds the room they take there. The second
    -- figure and both of those rows follow at `xs`, the gap between two rows of one
    -- grid, so the two figures read as one block and an age stays with its figure.
    for _, spec in ipairs(own.FIGURES) do
        local grid = UI.FieldRows(detail, { density = "header" })
        detail[spec.grid] = grid
        detail:Add(grid, { measure = true, gap = spec.gap })
        grid:AddRow(spec.id, { labelResolver = spec.label, kind = "money" })
        grid:ShowRow(spec.id, false)
        grid.ageChip = UI.SourceAgeChip(detail, { figure = spec.figure })
        call(grid.ageChip, "Hide")
        own.hoverAge(grid, spec)
        local ageRow = lineRow(detail, 0)
        detail[spec.ageRow] = ageRow
        detail:Add(ageRow, { measure = true, gap = "xs" })
        call(ageRow, "Hide")
    end
    -- The row under them carries how the line's max price compares. Its handles name
    -- the grids' own regions, so a frame walk and a test read the market line where it
    -- has always been read.
    local marketGrid, buyoutGrid = detail.marketGrid, detail.buyoutGrid
    local marketRow = lineRow(detail, 0)
    detail.marketRow = marketRow
    detail:Add(marketRow, { measure = true })
    local marketField, buyoutField = marketGrid[field.market], buyoutGrid[field.buyout]
    marketRow.name = marketField and marketField.label
    marketRow.money = marketField and marketField.value
    marketRow.age = marketGrid.ageChip
    marketRow.buyName = buyoutField and buyoutField.label
    marketRow.buyMoney = buyoutField and buyoutField.value
    marketRow.buyAge = buyoutGrid.ageChip
    marketRow.ratio = UI.Label(marketRow, { font = "small", color = "text.mid" })
    call(marketRow.ratio, "SetPoint", "TOPLEFT", marketRow, "TOPLEFT", 0, -2)

    detail.noMarket = UI.TextBlock(detail, { maxLines = 2, font = "small", color = "text.mid" })
    detail:Add(detail.noMarket, { measure = true })

    -- The line's presses: the two that save a market figure as its max price, then the
    -- line's own two on a row of their own at the right, apart from the figures.
    local pressRow = lineRow(detail, LAYOUT.PRESS_HEIGHT)
    detail.pressRow = pressRow
    detail:Add(pressRow, { measure = true })
    pressRow.useMarket = UI.Button(pressRow, {
        kind = "secondary", width = 140, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_USE_MARKET", fallback = "Use market value",
        onClick = function() BBB:ShoppingFillCap(selected, "market") end,
    })
    fitPress(pressRow.useMarket, 100, 260)
    pressRow.useBuyout = UI.Button(pressRow, {
        kind = "secondary", width = 140, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_USE_BUYOUT", fallback = "Use min buyout",
        onClick = function() BBB:ShoppingFillCap(selected, "buyout") end,
    })
    fitPress(pressRow.useBuyout, 100, 260)
    pressRow.resetBought = UI.Button(pressRow, {
        kind = "ghost", width = 120, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_RESET_BOUGHT", fallback = "Reset bought",
        onClick = function() BBB:ShoppingResetBought(selected) end,
    })
    fitPress(pressRow.resetBought, 90, 260)
    pressRow.remove = UI.Button(pressRow, {
        kind = "ghost", width = 140, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_REMOVE_LINE", fallback = "Remove from list",
        onClick = function() BBB:ShoppingRemoveLine(selected) end,
    })
    fitPress(pressRow.remove, 100, 260)

    return { editRow, detail.capHint, sourceRow, marketGrid, detail.marketAgeRow,
        buyoutGrid, detail.buyoutAgeRow, marketRow, detail.noMarket, pressRow }
end

-- The market line taken down as one: the two figures, the rows under them and the
-- ratio's row (the squeeze ladder's last rung, and a line with no figure to show).
function own.hideMarket(detail)
    for _, spec in ipairs(own.FIGURES) do
        local grid = detail[spec.grid]
        if grid ~= nil and type(grid.ShowRow) == "function" then
            grid:ShowRow(spec.id, false)
        end
        setShown(grid, false)
        setShown(grid ~= nil and grid.ageChip or nil, false)
        setShown(detail[spec.ageRow], false)
    end
    setShown(detail.marketRow, false)
end

-- The cap box at its declared width, or wider where its placeholder needs it: the
-- box's own chrome (its insets and its coin mark) is what it keeps beside the words.
own.CAP_BOX_WIDTH = 104

function own.fitCapBox(box, row)
    local placeholder = box and box.placeholder
    if placeholder == nil then return end
    local boxWidth = frameWidth(box, own.CAP_BOX_WIDTH)
    local chrome = boxWidth - frameWidth(placeholder, boxWidth - 8)
    if chrome < 0 then chrome = 8 end
    local want = math.max(own.CAP_BOX_WIDTH, math.ceil(textWidth(placeholder) + chrome))
    if want ~= boxWidth then call(box, "SetWidth", want) end
    -- The grid places the box at the width its row declares.
    if type(row) == "table" and row.controlWidth ~= want then row.controlWidth = want end
end

-- THE AMOUNT THE BOX READ, beside it — only while the box holds a draft that differs
-- from the line's saved figure (shopping-5). At rest the box already says the saved
-- figure, and the same amount again in coins beside it was the price said twice. While
-- it shows, the saved figure's source is cleared from the slot it shares: a source
-- named beside an amount it does not describe is the contradiction the row said after
-- a refused entry. A money cell handed no amount draws the muted dash, which beside an
-- empty box reads as a price, so no amount hides the echo outright.
function own.echo(editRow, copper)
    local echo = editRow and editRow.capEcho
    if echo == nil then return end
    local row = taskByUid(own.editorKey)
    local saved = isLocal(row) and row.capCopper or nil
    local drafting = own.capDraftBox ~= nil and own.capDraftBox == editRow.cap
        and copper ~= saved
    if drafting and copper ~= nil then
        echo:SetCopper(copper)
        call(echo, "Show")
    else
        clearMoney(echo)
        call(echo, "Hide")
    end
    if drafting then
        clearLabel(editRow.capSource)
    else
        own.paintCapSource(editRow, row)
    end
    return drafting
end

-- The saved max price's source and when it was set, in the cap row's source slot.
function own.paintCapSource(editRow, task)
    local source = editRow and editRow.capSource
    if source == nil then return end
    if not isLocal(task) or task.capCopper == nil then
        clearLabel(source)
        return
    end
    local age = task.capSetAt and ask("ScanAgeText", task.capSetAt) or nil
    local basis = task.capBasis
    setResolver(source, function() return TEXT.localCapSource(basis, age) end)
end

-- ── The list header: the picker, the add box, and the list's own presses ────
--
-- Above the left list, in both mounts. The PICKER shows every row, the synced
-- plan's rows, or one of the player's own lists; its popup is built here and pooled
-- (WoW frames cannot be destroyed), takes the whole room the list gives up, scrolls by
-- the wheel and by its own scroll bar past that, and is parented to the pane's own
-- root so it never leaves the frame it belongs to. The ADD BOX takes an item dragged
-- onto it or shift-clicked into it (UI.ItemDropTarget); a drag onto the list itself
-- lands in the same box.
own.PICKER_ROW_HEIGHT = 20
own.HEADER_ROW = 24

function own.buildHeader(view, root)
    local header = UI.Frame(root, {})
    if header == nil then return nil end
    view.header = header
    view.container.header = header

    -- THE PICKER READS AS A DROPDOWN (shopping-11): an input's ground and edge, the
    -- list's name, and the disclosure wedge at its right end, the shape UI.Dropdown
    -- draws. A flat secondary fill with a word on it read as one more press. Its popup
    -- stays this file's own: it takes the list's place and scrolls past the room,
    -- which a player with many lists needs.
    header.picker = UI.Button(header, {
        kind = "flat", width = 160, height = own.HEADER_ROW,
        onClick = function() own.togglePicker(view) end,
    })
    if header.picker ~= nil then
        local picker = header.picker
        picker.field = own.cue(picker, "bg.row", { { "TOPLEFT", picker, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", picker, "BOTTOMRIGHT", 0, 0 } })
        call(picker.field, "SetDrawLayer", "BACKGROUND", -2)
        call(picker.field, "Show")
        local theme = UI.Theme
        if type(theme) == "table" and type(theme.border) == "function" then
            pcall(theme.border, picker, "line.hard")
        end
        picker.chevron = own.wedge(picker, LAYOUT.PRESS_PADDING)
        picker.word = UI.Label(picker, { font = "body", color = "text.hi" })
        call(picker.word, "SetPoint", "LEFT", picker, "LEFT", LAYOUT.PRESS_PADDING, 0)
        call(picker.word, "SetPoint", "RIGHT", picker, "RIGHT",
            -(2 * LAYOUT.PRESS_PADDING + own.WEDGE_WIDTH), 0)
    end
    header.newList = UI.Button(header, {
        kind = "secondary", width = 90, height = own.HEADER_ROW,
        key = "SHOP_LIST_NEW", fallback = "New list",
        onClick = function() own.newListPress(view) end,
    })
    fitPress(header.newList, 70, 160)

    header.drop = UI.ItemDropTarget(header, {
        height = own.HEADER_ROW,
        onItem = function(itemId)
            BBB:ShoppingAddItem(itemId, 1)
            if header.drop ~= nil then header.drop:Clear() end
        end,
    })

    -- The name box, for a new list and a rename, with its caption before it: an
    -- empty field under the picker read as a second list dropdown.
    header.nameLabel = UI.Label(header, { font = "body", color = "text.mid" })
    setResolver(header.nameLabel, TEXT.nameLabel)
    header.nameBox = UI.EditBox(header, {
        height = own.HEADER_ROW, maxLetters = 48,
        placeholderKey = "SHOP_LIST_NAME_PLACEHOLDER", placeholderFallback = "Name the list",
        onEnter = function(text) own.commitName(text) end,
    })
    header.save = UI.Button(header, {
        kind = "primary", width = 70, height = own.HEADER_ROW,
        key = "SHOP_LIST_SAVE", fallback = "Save",
        onClick = function() own.commitName(header.nameBox and header.nameBox:GetContents()) end,
    })
    fitPress(header.save, 60, 120)
    header.cancel = UI.Button(header, {
        kind = "ghost", width = 70, height = own.HEADER_ROW,
        key = "SHOP_LIST_CANCEL", fallback = "Cancel",
        onClick = function()
            own.editing, own.confirmDelete = nil, nil
            BBB:ShoppingRefresh()
        end,
    })
    fitPress(header.cancel, 60, 120)

    -- The list's own presses.
    header.rename = UI.Button(header, {
        kind = "ghost", width = 80, height = own.HEADER_ROW,
        key = "SHOP_LIST_RENAME", fallback = "Rename",
        onClick = function()
            own.editing = { mode = "rename", listId = own.contextListId() }
            own.confirmDelete = nil
            BBB:ShoppingRefresh()
            call(header.nameBox, "SetFocus")
        end,
    })
    fitPress(header.rename, 60, 140)
    -- TWO PRESSES on our own frame: the first asks, the second deletes. No
    -- StaticPopup — that is shared Blizzard state. The asking press is a quiet one
    -- among the list's presses; the press that deletes is the DANGER kind, beside a
    -- quiet Cancel, so the two answers to the question never look alike (shopping-11).
    local function deletePress()
        local listId = own.contextListId()
        if listId == nil then return end
        if own.confirmDelete == listId then
            BBB:ShoppingDeleteList(listId)
        else
            own.confirmDelete, own.editing = listId, nil
            BBB:ShoppingRefresh()
        end
    end
    header.delete = UI.Button(header, {
        kind = "ghost", width = 80, height = own.HEADER_ROW,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = deletePress,
    })
    fitPress(header.delete, 60, 140)
    header.deleteConfirm = UI.Button(header, {
        kind = "danger", width = 80, height = own.HEADER_ROW,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = deletePress,
    })
    fitPress(header.deleteConfirm, 60, 140)
    header.moveUp = UI.Button(header, {
        kind = "ghost", width = 80, height = own.HEADER_ROW,
        key = "SHOP_LIST_MOVE_UP", fallback = "Move up",
        onClick = function() BBB:ShoppingMoveList(own.contextListId(), -1) end,
    })
    fitPress(header.moveUp, 60, 140)
    header.moveDown = UI.Button(header, {
        kind = "ghost", width = 90, height = own.HEADER_ROW,
        key = "SHOP_LIST_MOVE_DOWN", fallback = "Move down",
        onClick = function() BBB:ShoppingMoveList(own.contextListId(), 1) end,
    })
    fitPress(header.moveDown, 60, 140)
    header.copy = UI.Button(header, {
        kind = "secondary", width = 140, height = own.HEADER_ROW,
        key = "SHOP_LIST_COPY", fallback = "Copy to my lists",
        onClick = function() BBB:ShoppingCopySynced() end,
    })
    fitPress(header.copy, 110, 220)

    -- The confirm sentence and the message line, both wrapping.
    header.confirm = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.hi" })
    header.message = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })

    -- The picker's popup, on the pane's own root.
    local popup = UI.Frame(root, { bg = "bg.panel", border = "line.hard", strata = "DIALOG" })
    header.popup = popup
    if popup ~= nil then
        popup.rows = {}
        call(popup, "Hide")
        call(popup, "EnableMouseWheel", true)
        call(popup, "SetScript", "OnMouseWheel", function(_, delta)
            own.pickerOffset = (own.pickerOffset or 0) - (tonumber(delta) or 0)
            own.paintPicker(view)
        end)
        -- More lists than the room holds: a scroll bar says so, and drags.
        popup.scrollBar = UI.ScrollBar(popup, {
            point = { { "TOPRIGHT", popup, "TOPRIGHT", 0, 0 },
                { "BOTTOMRIGHT", popup, "BOTTOMRIGHT", 0, 0 } },
            onChange = function(offset)
                own.pickerOffset = offset
                own.paintPicker(view)
            end,
        })
    end
    return header
end

-- A flat cue on a picker row, as a TEXTURE on the row (a child frame would paint over
-- the row's own word), in a theme token, hidden until the row is the list showing.
function own.cue(row, token, points)
    if type(row) ~= "table" or type(row.CreateTexture) ~= "function" then return nil end
    local ok, texture = pcall(row.CreateTexture, row, nil, "BACKGROUND")
    if not ok or type(texture) ~= "table" then return nil end
    for _, p in ipairs(points) do call(texture, "SetPoint", p[1], p[2], p[3], p[4], p[5]) end
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.color) == "function" then
        local okColor, r, g, b, a = pcall(theme.color, token)
        if okColor and type(r) == "number" then call(texture, "SetColorTexture", r, g, b, a) end
    end
    call(texture, "Hide")
    return texture
end

-- The disclosure wedge a dropdown field carries at its right end: four one-unit bars
-- narrowing downward, centred on the field's middle, in text.mid. Textures rather
-- than a glyph, so no client face has to draw a triangle.
own.WEDGE_WIDTH = 8

function own.wedge(button, inset)
    local bars, previous = {}, nil
    for _, width in ipairs({ 8, 6, 4, 2 }) do
        local points
        if previous == nil then
            points = { { "TOPRIGHT", button, "RIGHT", -inset, 2 } }
        else
            points = { { "TOP", previous, "BOTTOM", 0, 0 } }
        end
        local bar = own.cue(button, "text.mid", points)
        if bar == nil then break end
        call(bar, "SetDrawLayer", "ARTWORK")
        call(bar, "SetWidth", width)
        call(bar, "SetHeight", 1)
        call(bar, "Show")
        bars[#bars + 1] = bar
        previous = bar
    end
    return bars
end

-- The list the header's own presses act on: the list showing, or under "All lists"
-- the selected line's.
function own.contextListId()
    local listId = own.filterListId(own.filter)
    if listId ~= nil then return listId end
    if own.filter == "all" then
        local row = taskByUid(selected)
        if isLocal(row) then return row.listId end
    end
    return nil
end

function own.commitName(text)
    local editing = own.editing
    if editing == nil then return end
    if editing.mode == "rename" and editing.listId ~= nil then
        BBB:ShoppingRenameList(editing.listId, text)
    else
        BBB:ShoppingCreateList(text)
    end
end

-- One pooled popup row, built the first time the popup needs that many.
function own.pickerRow(view, index)
    local popup = view.header and view.header.popup
    if popup == nil then return nil end
    local row = popup.rows[index]
    if row ~= nil then return row end
    -- A row of the list, not a press: no box of its own (the accent bar and the fill
    -- mark the list showing), the hover ground alone under the pointer.
    row = UI.Button(popup, {
        kind = "ghost", border = false, height = own.PICKER_ROW_HEIGHT,
        onClick = function(self)
            local choice = self._choice
            own.pickerOpen = false
            if choice ~= nil then BBB:ShoppingPickList(choice) else BBB:ShoppingRefresh() end
        end,
    })
    if row == nil then return nil end
    row.word = UI.Label(row, { font = "body", color = "text.hi" })
    call(row.word, "SetPoint", "LEFT", row, "LEFT", LAYOUT.PRESS_PADDING, 0)
    call(row.word, "SetPoint", "RIGHT", row, "RIGHT", -LAYOUT.PRESS_PADDING, 0)
    -- The list showing is marked by TWO cues, never colour alone: an accent bar on
    -- the leading edge and a fill, the nav rail's own pair.
    row.accent = own.cue(row, "accent", { { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        { "BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0 }, { "TOPRIGHT", row, "TOPLEFT", 3, 0 } })
    row.fill = own.cue(row, "bg.active", { { "TOPLEFT", row, "TOPLEFT", 3, 0 },
        { "BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0 } })
    popup.rows[index] = row
    return row
end

function own.togglePicker(view)
    own.pickerOpen = not own.pickerOpen
    own.pickerOffset = 0
    own.paintPicker(view)
end

-- A string that came off disk (a list's name, or a sentence carrying one), through
-- the one sanitizer, for the one place this file hands such a string to something
-- other than a widget's own untrusted setter: a tooltip's lines. FAIL CLOSED, like
-- the widgets: no sanitizer, no line.
function own.safeText(text, bytes)
    local echo = BBB.SafeEcho
    if type(echo) ~= "function" or type(text) ~= "string" then return nil end
    local ok, safe = pcall(echo, text, bytes or UI.UNTRUSTED_DEFAULT_BYTES or 480)
    if ok and type(safe) == "string" and safe ~= "" then return safe end
    return nil
end

-- A tooltip register's colour (the kit's tip.head and tip.body tokens), or the
-- client's own tooltip colours where the theme did not load.
function own.tipColor(token, r, g, b)
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.color) == "function" then
        local ok, tr, tg, tb = pcall(theme.color, token)
        if ok and type(tr) == "number" then return tr, tg, tb end
    end
    return r, g, b
end

-- The "also on" row's hover: the line as it is drawn, then every other list the item
-- is on, ONE TO A TOOLTIP LINE (UI.AttachTooltip draws one body line, and names
-- joined by a line break inside one line drew as a single block). The row itself
-- names one list and counts the rest, so this is where the rest are, and the row
-- takes the pointer only while there is a rest (paintIdentity): motion only where the
-- client can say so, because nothing under the row takes a click, and a row that
-- took them would be the first thing that did. Every line was sanitized when the row
-- was painted; the dismissal is this row's own, like every hover in the kit.
function own.hoverAlsoOn(row)
    call(row, "SetScript", "OnEnter", function(self)
        local tip = _G.GameTooltip
        local names = self._names
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
            or type(tip.AddLine) ~= "function" or type(names) ~= "table" or #names == 0 then
            return
        end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        if type(self._said) == "string" then
            local r, g, b = own.tipColor("tip.head", 1, 0.82, 0)
            pcall(tip.AddLine, tip, self._said, r, g, b)
        end
        local r, g, b = own.tipColor("tip.body", 1, 1, 1)
        for _, name in ipairs(names) do pcall(tip.AddLine, tip, name, r, g, b) end
        if type(tip.Show) == "function" then pcall(tip.Show, tip) end
    end)
    call(row, "SetScript", "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil and owner ~= self then return end
        end
        pcall(tip.Hide, tip)
    end)
    return true
end

-- A wrapping line's height at the width it has been given: what its words fold to,
-- never more than `maxLines` of them, and nothing for a line with no words.
function own.linesHeight(region, maxLines)
    if type(UI.TextHeight) ~= "function" then return 0 end
    local ok, height = pcall(UI.TextHeight, region, 0)
    if not ok or type(height) ~= "number" or height <= 0 then return 0 end
    local line = call(region, "GetLineHeight")
    if type(line) ~= "number" or line <= 0 then line = LAYOUT.STRIP_LINE_HEIGHT end
    return math.ceil(math.min(height, (maxLines or 1) * line))
end

local function buildDetail(view, root)
    local detail = UI.Stack(root, { gap = "sm" })
    if detail == nil then return nil end
    view.detail = detail
    -- The handle the CONTAINER keeps, and it is what makes the fences able to see this
    -- pane at all: every walk in the suite follows non-underscore handles down from
    -- the frame it was given.
    view.container.detail = detail

    -- State (a)'s sentence, as the stack's first child. How tall it stands is the
    -- layout's to say (own.fitIdle): the stack reads this spec again on every reflow.
    detail.state = UI.StateView(detail, { height = LAYOUT.STATE_HEIGHT })
    detail._stateSpec = { height = LAYOUT.STATE_HEIGHT }
    detail:Add(detail.state, detail._stateSpec)

    -- The task's item, tall enough to be a target: it takes the pointer for the
    -- item's tooltip and the shift-click that links it.
    detail.item = UI.ItemCell(detail, { height = LAYOUT.ITEM_HEIGHT, size = LAYOUT.ITEM_ICON })
    detail:Add(detail.item, { height = LAYOUT.ITEM_HEIGHT })

    -- The list the task came from: website-authored, so one truncated line with its
    -- whole self on the hover (spec 2026-09-22 section 2.5).
    detail.listName = UI.TextBlock(detail, { maxLines = 1, font = "small",
        color = "text.mid" })
    detail:Add(detail.listName, { measure = true })

    -- THE OTHER LISTS THE SAME ITEM IS ON, on a line of their own under the list's
    -- name ("Also on Cloth and 11 more"). Joined onto the name's one truncating line,
    -- the count was exactly the part a long list name cut off. Up to two lines, and
    -- the row takes the pointer: its hover names every one of those lists.
    local alsoRow = lineRow(detail, 0)
    detail.alsoOn = alsoRow
    if alsoRow ~= nil then
        detail:Add(alsoRow, { measure = true })
        alsoRow.words = UI.Label(alsoRow, { font = "small", color = "text.mid",
            wrap = true, maxLines = 2,
            point = { { "TOPLEFT", alsoRow, "TOPLEFT", 0, 0 },
                { "TOPRIGHT", alsoRow, "TOPRIGHT", 0, 0 } } })
        own.hoverAlsoOn(alsoRow)
    end

    -- The identity line: the lane's own progress, the player's own stock and the
    -- displayed remaining. Folded onto two lines where one cannot hold all three.
    local identity = lineRow(detail, LAYOUT.LINE_HEIGHT)
    detail.identity = identity
    detail:Add(identity, { measure = true })
    identity.quantity = UI.Label(identity, { font = "body", color = "text.hi" })
    identity.stock = UI.Label(identity, { font = "small", color = "text.mid" })
    identity.remaining = UI.Label(identity, { font = "small", color = "text.mid",
        justify = "RIGHT" })
    detail.quantity, detail.stock, detail.remaining =
        identity.quantity, identity.stock, identity.remaining

    -- A local line's editor, between what the line is and what the search found.
    local editorRegions = own.buildEditor(detail)

    -- The cap line: its label, the money and the legend entry's name and age, folded
    -- the same way.
    local capRow = lineRow(detail, LAYOUT.LINE_HEIGHT)
    detail.capRow = capRow
    detail:Add(capRow, { measure = true })
    capRow.capLabel = UI.Label(capRow, { font = "small", color = "text.mid" })
    -- THE PANE'S FIGURES IN ITS ONE MONEY STYLE (final review design-4): the table
    -- form the band under them draws, short (`pad = false`) as a lone figure is spelled
    -- (spec 2026-09-22 section 9; Auctioning's echoes). The line form is the tooltip's
    -- spaced spelling, and it drew "12s 13c" 42 units above a band of "11s00c".
    capRow.cap = UI.MoneyText(capRow, { mode = "table", justify = "LEFT", pad = false })
    -- The legend entry's source in the player's words and its age in the shared form
    -- ("market value · 15 m ago"), through the one renderer of a figure's
    -- attribution: the raw token ("dbmarket") and a minutes-only age ("1440m ago")
    -- never reach the screen (shopping-6).
    capRow.capSource = UI.SourceAgeChip(capRow)
    -- The plan's ceiling on the whole purchase, on its own line under the cap each,
    -- where the block sets one: the most a stack may cost in all, which the lane
    -- refuses past however cheap each unit is.
    capRow.ceilingLabel = UI.Label(capRow, { font = "small", color = "text.mid" })
    capRow.ceiling = UI.MoneyText(capRow, { mode = "table", justify = "LEFT", pad = false })
    detail.capLabel, detail.cap, detail.capSource =
        capRow.capLabel, capRow.cap, capRow.capSource
    detail.ceilingLabel, detail.ceiling = capRow.ceilingLabel, capRow.ceiling

    buildBand(detail)

    -- What happened to this task, or why it cannot be bought here.
    detail.outcome = UI.TextBlock(detail, { maxLines = 2, font = "body",
        color = "text.hi" })
    detail:Add(detail.outcome, { measure = true })

    -- The two stock presses (section 9.8). Plain buttons, deliberately: neither is an
    -- economically consequential action — one moves a display-only number and the
    -- other records a skip — so a confirmation shape would read as a third purchase
    -- affordance.
    local stockRow = lineRow(detail, LAYOUT.PRESS_HEIGHT)
    detail.stockRow = stockRow
    detail:Add(stockRow, { measure = true })
    stockRow.reduce = UI.Button(stockRow, {
        kind = "ghost", width = 200, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_REDUCE_REMAINING", fallback = "Reduce remaining to what I have",
        onClick = function() BBB:ShoppingReduceRemaining() end,
    })
    fitPress(stockRow.reduce, 120, 260)
    stockRow.alreadyStocked = UI.Button(stockRow, {
        kind = "ghost", width = 160, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_ALREADY_STOCKED", fallback = "I already have these",
        onClick = function() BBB:ShoppingAlreadyStocked() end,
    })
    fitPress(stockRow.alreadyStocked, 100, 220)
    detail.reduce, detail.alreadyStocked = stockRow.reduce, stockRow.alreadyStocked

    -- State (d)'s one press. A plain button, deliberately NOT a ConfirmButton:
    -- nothing economic happens here, and a confirmation shape over an acknowledgement
    -- would read as a second purchase affordance in the one state whose whole point
    -- is that there is none. It rides its own row rather than the bar's secondary
    -- slot, because the bar caps a secondary at 200 and "I checked my bags and mail —
    -- try again" is the one sentence in this state the player must be able to read.
    local tryRow = lineRow(detail, LAYOUT.PRESS_HEIGHT)
    detail.tryRow = tryRow
    detail:Add(tryRow, { measure = true })
    tryRow.tryAgain = UI.Button(tryRow, {
        kind = "secondary", width = 260, height = LAYOUT.PRESS_HEIGHT,
        -- AHBuy.lua's own key, resolved a second time rather than re-minted.
        key = "AH_BUY_TRY_AGAIN", fallback = "I checked my bags and mail — try again",
        onClick = function() BBB:ShoppingAcknowledge() end,
    })
    fitPress(tryRow.tryAgain, 160, 356)
    call(tryRow.tryAgain, "SetPoint", "TOPLEFT", tryRow, "TOPLEFT", 0, 0)
    detail.tryAgain = tryRow.tryAgain

    -- The standing commodity quote, in words, with its money in the sentence.
    detail.quoteLine = UI.TextBlock(detail, { maxLines = 2, font = "small",
        color = "text.mid" })
    detail:Add(detail.quoteLine, { measure = true })

    -- What pushes the bar to the pane's foot in the wide layout. Hidden in the compact
    -- one, where the pane is exactly as tall as what it shows.
    detail.spacer = UI.Frame(detail, {})
    detail:Add(detail.spacer, { fill = true, min = 0 })

    -- The action bar, the pane's last child (spec 2026-09-22 section 2.4). No Skip
    -- handler on its difference panel: the bar's own Skip press is the one skip.
    -- ITS CONTEXT YIELDS: the band above already draws the armed listing's count,
    -- each and total, so in a 356-wide pane the purchase press keeps its whole word
    -- (on the guided house the try press is the only way to buy) and the item its
    -- whole name, and the bar's own figures are what give way.
    --
    -- A LINE THE BAR GROWS LATER STAYS INSIDE THE PANE. A state line that arrives
    -- after the paint (combat, a stale reading, a stop drawn inside a click) grows the
    -- bar; the bar says so, and the pane lays itself out again and the dock refits, so
    -- the list gives way and the bar's words never run past the dock's foot. Never
    -- from inside this file's own paint, which lays out and refits once at its end.
    detail.bar = UI.ActionBar(detail, { family = "buy", contextYields = true,
        onHeightChanged = function()
            if own.inPaint or own.layoutView == nil then return end
            pcall(own.layoutView, view)
            own.refitDock()
        end,
    })
    detail:Add(detail.bar, { measure = true })
    local bar = detail.bar
    local secondarySlot = bar and bar.slots and bar.slots.secondary or detail
    local tertiarySlot = bar and bar.slots and bar.slots.tertiary or detail
    local secondaryMax = UI.ACTION_BAR_SECONDARY_MAX or 200

    detail.search = UI.Button(secondarySlot, {
        kind = "secondary", width = 150,
        key = "SHOP_SEARCH", fallback = "Search this item",
        onClick = function() BBB:ShoppingSearch() end,
    })
    fitPress(detail.search, 110, secondaryMax)

    -- "Load page N" (A5-4). A plain button, because a page load is a search and not a
    -- purchase. Its word carries the page number, so it is a resolver-fed label of its
    -- own rather than a key pair.
    detail.loadPage = UI.Button(secondarySlot, {
        kind = "secondary", width = 110,
        onClick = function() BBB:ShoppingLoadPage() end,
    })
    if detail.loadPage ~= nil then
        detail.loadPage.word = UI.Label(detail.loadPage, { font = "body",
            color = "text.hi", justify = "CENTER" })
        call(detail.loadPage.word, "SetPoint", "CENTER", detail.loadPage, "CENTER", 0, 0)
        -- Sized once for the widest page the band can name, then CLEARED: a number
        -- left on a hidden press is still on the tree (rule 2).
        setResolver(detail.loadPage.word, function() return TEXT.loadPage(98) end)
        fitPress(detail.loadPage, 100, secondaryMax, detail.loadPage.word)
        clearLabel(detail.loadPage.word)
    end

    -- The acknowledgement press. A plain button for the reason the unconfirmed
    -- state's is one: saying yes to a fact is not the purchase. Its caption is set
    -- per question at paint time, so one press covers both.
    detail.ack = UI.Button(secondarySlot, {
        kind = "secondary", width = 200,
        key = "SHOP_ACK_OVER_DELIVERY", fallback = "Buy the whole stack anyway",
        onClick = function() BBB:ShoppingAcknowledgeListing() end,
    })
    fitPressToWords(detail.ack, 120, secondaryMax, {
        { "SHOP_ACK_OVER_DELIVERY", "Buy the whole stack anyway" },
        { "SHOP_ACK_CAP_STALE", "Use this older max price anyway" },
    })

    -- Skip, the one tertiary, in the shared caption vocabulary.
    detail.skip = UI.Button(tertiarySlot, {
        kind = "ghost", width = 70, caption = "SKIP",
        onClick = function() BBB:ShoppingSkip() end,
    })
    fitPress(detail.skip, 60, UI.ACTION_BAR_TERTIARY_MAX or 200)

    -- Search this item once a row is armed, on the tertiary row beside Skip: Buy
    -- next's own numbers need row 1 then. A press of its own, because a press lives in
    -- the slot it was built into and the secondary slot hides with nothing in it.
    detail.searchAgain = UI.Button(tertiarySlot, {
        kind = "secondary", width = 150,
        key = "SHOP_SEARCH", fallback = "Search this item",
        onClick = function() BBB:ShoppingSearch() end,
    })
    fitPress(detail.searchAgain, 110, UI.ACTION_BAR_TERTIARY_MAX or 200)

    for _, press in ipairs({ detail.search, detail.loadPage, detail.ack, detail.skip,
        detail.searchAgain }) do
        call(press, "Hide")
    end

    -- Every region a paint clears and hides before it shows what its state renders,
    -- listed once rather than built per paint.
    detail._shopRegions = { detail.state, detail.item, detail.listName, alsoRow, identity,
        capRow, detail.bandFrame, detail.outcome, stockRow, tryRow, detail.quoteLine,
        detail.search, detail.loadPage, detail.ack, detail.skip, stockRow.reduce,
        stockRow.alreadyStocked, tryRow.tryAgain, detail.searchAgain }
    for _, region in ipairs(editorRegions) do
        detail._shopRegions[#detail._shopRegions + 1] = region
    end

    mountBuyConfirm(view)
    return detail
end

-- The left pane's run strip: the start/stop press, the progress bar and the two
-- figures section 9.6a asks the run to report. It lives UNDER the list rather than
-- over it, so the list's own first row stays the first thing a player reads. The
-- compact mount moves the press into the header's press row (spec 2026-09-22 section
-- 3.3): a twin built on the header, the same press, so the strip under the list shows
-- only while a run has something to say.
function own.runPress()
    local state = BBB:ShoppingRunState()
    if state.running then
        BBB:ShoppingRunStop()
        return
    end
    -- A run that could not start says why on the strip: the press stays offered (the
    -- next visit, the next second, is when it can), and a press that did nothing with
    -- nothing on screen reads as broken.
    local started, why, retryAfter = BBB:ShoppingRunStart()
    if not started then
        own.runRefusal = { reason = why, retryAfter = tonumber(retryAfter) }
        BBB:ShoppingRefresh()
    end
end

local function buildRunStrip(view, root)
    local strip = lineRow(root, LAYOUT.STRIP_WIDE_HEIGHT)
    if strip == nil then return nil end
    view.runStrip = strip
    view.container.runStrip = strip

    local presses = {}
    for index, parent in ipairs({ strip, view.header }) do
        local press = parent ~= nil and UI.Button(parent, {
            kind = "secondary", width = 120, size = "lg", height = LAYOUT.PRESS_HEIGHT,
            key = "SHOP_RUN_START", fallback = "Run the list",
            onClick = function() own.runPress() end,
        }) or nil
        fitPressToWords(press, 90, 180, {
            { "SHOP_RUN_STOP", "Stop" },
            { "SHOP_RUN_START", "Run the list" },
        })
        call(press, "Hide")
        presses[index] = press
    end
    strip.toggle = presses[1]
    if view.header ~= nil then view.header.run = presses[2] end
    strip.bar = UI.ProgressBar(strip, { width = 40, height = LAYOUT.STRIP_BAR_HEIGHT })
    strip.progress = UI.TextBlock(strip, { maxLines = 2, font = "small",
        color = "text.mid" })
    strip.pace = UI.Label(strip, { font = "small", color = "text.low", justify = "RIGHT" })
    return strip
end
-- The section title row, the window mount's only (the dock's tab names the surface
-- already): the section's own name and how much of the list has been searched. The
-- name is the TITLE step, as UI.SectionHeader draws every section's: at the head step
-- it was the size of the headings under it, and the window had two header patterns
-- (design-1). The layout holds the row to the title's own line where that is taller.
local function buildTitleRow(view, root)
    local row = UI.Frame(root, { height = LAYOUT.TITLE_HEIGHT })
    if row == nil then return nil end
    view.titleRow = row
    view.container.titleRow = row
    row.title = UI.Label(row, { font = "title", color = "text.hi",
        point = { "LEFT", row, "LEFT", 0, 0 } })
    call(row.title, "SetWordWrap", false)
    setResolver(row.title, TEXT.title)
    row.meta = UI.Label(row, { font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "LEFT", row.title or row, row.title and "RIGHT" or "LEFT", 12, 0 },
            { "RIGHT", row, "RIGHT", 0, 0 } } })
    return row
end

local function isDockHost(host)
    return type(host) == "table" and type(host.Refit) == "function"
end

-- Every size change of the pane reaches the layout, one repaint per frame.
--
-- LAID OUT IN THE HANDLER, not queued: a size change moves geometry and nothing the
-- paint decided, so it costs a layout pass and no timer. A mount off screen only
-- remembers the size and is laid out when it is next painted.
local layoutView

local function onRootSize(self, width, height)
    self._shopW, self._shopH = tonumber(width), tonumber(height)
    local view = self._shopView
    if view == nil then return end
    -- A size handed over while the mount is still being built (a host that pinned its
    -- container first hands it during the root's own anchoring) is only RECORDED: the
    -- panes the layout places do not exist yet, and the build's own refresh lays the
    -- mount out at this size (safety-6).
    if not view.built then
        view.dirty = true
        return
    end
    if viewIsVisible(view) then
        pcall(layoutView, view)
    else
        view.dirty = true
    end
end

-- A mount that went dirty off screen is painted when it is SHOWN (rule 8), in the show
-- itself: the player who opened the pane is looking at it this frame, and a queued
-- paint would be one blank frame and one more timer. The client dispatches OnShow down
-- to every shown descendant of a frame that shows, so the container's own handler is
-- the whole of it there. The handler also listens on the frames the HOST shows — the
-- container's parent (the dock's tab, the window's section) and, in a dock, the dock's
-- content — because a harness that dispatches OnShow only on the frame whose own flag
-- changed would otherwise open the dock onto a blank pane. Whichever fires first
-- paints; the others find the mount clean.
local function onMountShown(view)
    if view.dirty and viewIsVisible(view) then BBB:ShoppingRefresh() end
end

local function watchShows(view, container, host)
    local frames = { container }
    local parent = call(container, "GetParent")
    if type(parent) == "table" then frames[#frames + 1] = parent end
    if view.dock then
        local content = call(host, "Content")
        if type(content) == "table" then frames[#frames + 1] = content end
    end
    for _, frame in ipairs(frames) do
        if type(frame.HookScript) == "function" then
            pcall(frame.HookScript, frame, "OnShow", function() onMountShown(view) end)
        end
    end
end

-- The list's own empty view: the shell's shared title for an empty section, with this
-- surface's own sentence and next step. Read at build, when Window.lua has published
-- the model; every row is a resolver, so the words are still resolved at paint time —
-- which is what lets one model say "no list yet" and, a press later, "this list is
-- empty".
local function emptyListModel(view)
    local model = {}
    local shared = type(UI.StateModel) == "function"
        and select(2, pcall(UI.StateModel, "empty", SECTION_ID)) or nil
    if type(shared) == "table" then
        for key, value in pairs(shared) do model[key] = value end
    end
    -- What to do IN GAME, in the two shapes an empty list takes: no list of the
    -- player's own at all, or a list (or every list) with nothing on it yet. Never
    -- the shell's shared next step, which sends the player to the site to build one
    -- (owner 2026-09-25: a surface is never empty merely because no plan arrived).
    model.becauseResolver = function()
        if #own.lists() == 0 then return TEXT.emptyNoLists() end
        return TEXT.emptyList()
    end
    model.nextResolver = function()
        if #own.lists() == 0 then return TEXT.emptyNoListsNext() end
        return TEXT.emptyListNext()
    end
    -- With no list at all, the next step is a press as well as a sentence: the same
    -- New list the header carries, under the words that name it (shopping-7).
    view.newListAction = {
        captionResolver = CAPTION.NEW_LIST,
        onClick = function() own.newListPress(view) end,
    }
    return model
end

-- The New list press, from the header or from the empty view.
function own.newListPress(view)
    own.editing = { mode = "new" }
    own.confirmDelete = nil
    own.say(nil)
    BBB:ShoppingRefresh()
    call(view.header and view.header.nameBox, "SetFocus")
end

-- The list's empty view as this paint shows it: centred in the section, and offering
-- New list while the player has no list of their own. Set before the list repaints,
-- which is when it reads the model.
function own.prepareEmpty(view)
    local model = view.emptyModel
    if model == nil then return end
    model.action = (#own.lists() == 0 and own.editing == nil) and view.newListAction or nil
end

local function buildView(container, host)
    local view = { container = container, host = host, dock = isDockHost(host) }
    -- The pane's own root, filling the container: the frame whose size the layout
    -- reads. The size script is installed BEFORE the anchors, so the client's first
    -- layout reaches it, and the root is the view's before either: a container already
    -- sized hands the root its size inside the anchoring itself, and the handler
    -- records it until the view is whole (onRootSize, `view.built`).
    local root = UI.Frame(container, {})
    if root == nil then return nil end
    view.root = root
    root._shopView = view
    call(root, "SetScript", "OnSizeChanged", onRootSize)
    call(root, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
    call(root, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)

    if not view.dock then buildTitleRow(view, root) end
    own.buildHeader(view, root)

    -- The left column: the task list, and the run strip at its foot. Laid out by hand
    -- rather than stacked: the list is sized through its own `SetListSize`, which is
    -- the one resize that arms nothing, and a stack given an explicit size queues a
    -- reflow timer on every paint a section walk makes.
    view.emptyModel = emptyListModel(view)
    local list = UI.List(root, {
        width = BBB:ShoppingListWidth(), emptyState = view.emptyModel,
        -- The OPENING pool: the list sizes its rows from its frame from the first
        -- layout on, but a list built at zero would bind no row until then.
        height = UI.SHOPPING_LIST_HEIGHT - LAYOUT.STRIP_WIDE_HEIGHT,
        -- The list announces a selection by handing back ITSELF, so the ids are read
        -- off it rather than expected as an argument. A selection this file MIRRORED
        -- into the list is not the player's, and is not echoed back.
        onSelectionChanged = function(announced)
            if view.mirroring then return end
            local uid
            if type(announced) == "table" and type(announced.Selection) == "function" then
                local ok, ids = pcall(announced.Selection, announced)
                if ok and type(ids) == "table" then uid = ids[1] end
            end
            -- The click put the row under the pointer; nothing needs scrolling to it.
            view.scrolledTo = uid
            BBB:ShoppingSelect(uid)
        end,
    })
    view.list = list
    container.list = list
    buildRunStrip(view, root)
    buildDetail(view, root)

    watchShows(view, container, host)
    views[#views + 1] = view
    -- Whole: a size change lays the mount out from here on.
    view.built = true
    return view
end

-- ── The layout (spec 2026-09-22 section 3.3) ────────────────────────────────

-- The pane's size: what the client last said (OnSizeChanged), else what it answers
-- now, else the size the mount DECLARES — the dock's own contract, or the window's
-- default well (spec 2026-09-22 section 3: 880 x 720 less the sidebar, the bars and
-- the padding). A pane the client has not laid out yet is laid out at its declared
-- size rather than left unplaced, and the client's first size change re-lays it.
local function declaredSize(view)
    if view.dock then
        if view.forcedMode == "compact" then
            return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH,
                view.compactDeclared or view.compactNeed or UI.SHOPPING_COMPACT_MIN_HEIGHT
        end
        return BBB:ShoppingListWidth() + themeSpace("md", 8) + UI.SHOPPING_DETAIL_MIN_WIDTH,
            UI.SHOPPING_LIST_HEIGHT
    end
    local pad = tonumber(UI.WINDOW_CONTENT_PADDING) or 12
    return (tonumber(UI.WINDOW_DEFAULT_WIDTH) or 880)
            - (tonumber(UI.WINDOW_SIDEBAR_WIDTH) or 168) - 2 * pad,
        (tonumber(UI.WINDOW_DEFAULT_HEIGHT) or 720) - (tonumber(UI.WINDOW_TITLE_BAR_HEIGHT) or 28)
            - (tonumber(UI.WINDOW_STATUS_BAR_HEIGHT) or 22) - 2 * pad
end

local function sizeOf(view)
    local frame = view.root
    local width, height = frame._shopW, frame._shopH
    if width == nil then width = frameWidth(frame, nil) end
    if height == nil and type(frame.GetHeight) == "function" then
        local ok, h = pcall(frame.GetHeight, frame)
        if ok and type(h) == "number" and h > 0 then height = h end
    end
    if width == nil or height == nil then
        local declaredWidth, declaredHeight = declaredSize(view)
        width, height = width or declaredWidth, height or declaredHeight
    end
    return width, height
end

-- Pin a block at one corner with an explicit size, LATCHED: a layout pass that lands
-- every block where it already is re-anchors nothing.
local function place(frame, relativeTo, x, y, width, height)
    if type(frame) ~= "table" then return end
    if frame._shopX ~= x or frame._shopY ~= y or frame._shopRel ~= relativeTo then
        frame._shopX, frame._shopY, frame._shopRel = x, y, relativeTo
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", relativeTo, "TOPLEFT", x, y)
    end
    if frame._shopBoxWidth ~= width then
        frame._shopBoxWidth = width
        call(frame, "SetWidth", width)
    end
    if frame._shopBoxHeight ~= height then
        frame._shopBoxHeight = height
        call(frame, "SetHeight", height)
    end
end

-- The detail stack, pinned on TWO corners to the pane with the insets the layout
-- chose, LATCHED. Its size follows the pane rather than being set, so the stack
-- re-flows itself when the pane really changes size and a repaint that lands every
-- block where it already is re-anchors and resizes nothing.
local function pinBox(frame, relativeTo, left, top, right, bottom)
    if type(frame) ~= "table" then return end
    if frame._shopInsetL == left and frame._shopInsetT == top
        and frame._shopInsetR == right and frame._shopInsetB == bottom
        and frame._shopRel == relativeTo then
        return
    end
    frame._shopInsetL, frame._shopInsetT = left, top
    frame._shopInsetR, frame._shopInsetB, frame._shopRel = right, bottom, relativeTo
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPLEFT", relativeTo, "TOPLEFT", left, -top)
    call(frame, "SetPoint", "BOTTOMRIGHT", relativeTo, "BOTTOMRIGHT", -right, bottom)
end

-- The task list at one corner with the size it is given, through the list's own
-- `SetListSize` — which sizes the frame, its body and its row pool in one step and,
-- unlike a size the list hears about afterwards, queues nothing. LATCHED.
--
-- ONE AXIS AT A TIME when both move. The list also follows its own frame, on a
-- one-frame debounce that keeps the LAST size it heard; a width change heard while the
-- height is still the old pane's would be that last size, and the debounce would then
-- put the old height back a frame after the new one landed. Height first, at the
-- current width, then the width: neither step is a size the list has not been told.
local function placeList(list, relativeTo, x, y, width, height)
    if type(list) ~= "table" then return end
    if list._shopX ~= x or list._shopY ~= y or list._shopRel ~= relativeTo then
        list._shopX, list._shopY, list._shopRel = x, y, relativeTo
        call(list, "ClearAllPoints")
        call(list, "SetPoint", "TOPLEFT", relativeTo, "TOPLEFT", x, y)
    end
    if list._shopBoxWidth == width and list._shopBoxHeight == height then return end
    local currentWidth = frameWidth(list, width)
    if currentWidth ~= width and list._shopBoxHeight ~= height then
        call(list, "SetListSize", currentWidth, height)
    end
    list._shopBoxWidth, list._shopBoxHeight = width, height
    call(list, "SetListSize", width, height)
end

-- Re-anchor a region at one point, LATCHED on the arguments.
local function pin(region, point, relativeTo, relativePoint, x, y)
    if type(region) ~= "table" then return end
    if region._shopPinPoint == point and region._shopPinTo == relativeTo
        and region._shopPinRel == relativePoint and region._shopPinX == x
        and region._shopPinY == y then
        return
    end
    region._shopPinPoint, region._shopPinTo, region._shopPinRel = point, relativeTo,
        relativePoint
    region._shopPinX, region._shopPinY = x, y
    call(region, "ClearAllPoints")
    call(region, "SetPoint", point, relativeTo, relativePoint, x, y)
end

-- ── The header's and the editor's layout ────────────────────────────────────

-- Place `items` left to right inside `row`, a new line wherever the next one does not
-- fit: no word is cut short and nothing overlaps at any width or in any language.
-- Each item is `{ width, place = function(x, y) }` — a group whose parts stay
-- together on one line. Answers the height used (0 for no item).
function own.flow(row, items, width, lineHeight)
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local x, y, lines = 0, 0, 0
    for _, item in ipairs(items) do
        if lines == 0 then lines = 1 end
        if x > 0 and x + item.width > width then
            x, y, lines = 0, y + lineHeight + small, lines + 1
        end
        item.place(x, y)
        x = x + item.width + gap
    end
    if lines == 0 then return 0 end
    return lines * lineHeight + (lines - 1) * small
end

-- One region as a flow item, `dy` down from its line's top.
function own.item(row, region, width, dy)
    return {
        width = width,
        place = function(x, y) pin(region, "TOPLEFT", row, "TOPLEFT", x, -(y + (dy or 0))) end,
    }
end

-- A label and its value as one item, so the two never land on different lines.
function own.pair(row, labelRegion, valueRegion, valueWidth, labelDy, valueDy)
    local gap = themeSpace("sm", 4)
    local labelWidth = textWidth(labelRegion)
    return {
        width = labelWidth + gap + valueWidth,
        place = function(x, y)
            pin(labelRegion, "TOPLEFT", row, "TOPLEFT", x, -(y + (labelDy or 0)))
            pin(valueRegion, "TOPLEFT", row, "TOPLEFT", x + labelWidth + gap,
                -(y + (valueDy or 0)))
        end,
    }
end

-- WHERE EACH MARKET FIGURE'S SOURCE AND AGE STAND (the review's R1). Beside the
-- figure, the grid's own "label | figure | source" row, where every shown figure's
-- sentence fits the room the label and money columns leave of the pane, with a tenth
-- to spare: a WoW Forever age counts seconds, so a sentence that only just fits now
-- is cut a digit later. Otherwise each under its own figure at the value column, as
-- the max price's source stands under its box, folding to a second line before any
-- of it is cut. Both figures take one shape, so the two read as one block.
--
-- A pane too short for those lines, once it has given up the prose and the two Use
-- presses, keeps the ages beside the figures (detail._agesBeside, own.squeezeEditor's
-- fourth rung): the legacy house's tab is a pane of fixed height, and there the choice
-- is a cut age or no market figure at all. A sentence cut there is whole on its
-- grid's hover (own.hoverAge).
function own.layoutAges(detail, width)
    local editRow = detail.editRow
    if editRow == nil then return false end
    local sm, md = themeSpace("sm", 4), themeSpace("md", 8)
    local valueX = (type(editRow.LabelWidth) == "function" and editRow:LabelWidth() or 0) + md
    local room = width - valueX - moneyWidth() - sm
    local live, under = {}, false
    for index, spec in ipairs(own.FIGURES) do
        local grid = detail[spec.grid]
        local row = grid ~= nil and type(grid.Row) == "function" and grid:Row(spec.id) or nil
        local shown = row ~= nil and row.shown == true and grid.ageChip ~= nil
            and shownFlag(grid)
        live[index] = shown and row or nil
        if shown then
            local need = textWidth(grid.ageChip)
            if need + math.ceil(need / 10) > room then under = true end
        end
    end
    if detail._agesBeside then under = false end
    local line = LAYOUT.STRIP_LINE_HEIGHT
    for index, spec in ipairs(own.FIGURES) do
        local grid, ageRow = detail[spec.grid], detail[spec.ageRow]
        local chip = grid ~= nil and grid.ageChip or nil
        local row = live[index]
        -- Shown with its figure and down with it: the chip is the pane's child.
        setShown(chip, row ~= nil)
        if row ~= nil and under and ageRow ~= nil then
            call(chip, "SetWordWrap", true)
            call(chip, "SetMaxLines", 2)
            call(chip, "ClearAllPoints")
            call(chip, "SetPoint", "TOPLEFT", ageRow, "TOPLEFT", valueX, 0)
            call(chip, "SetWidth", math.max(1, width - valueX))
            -- One line's room, or two where the sentence folds; then the gap a row of
            -- the grid keeps before the next label.
            ageRow._shopHeight = math.max(line, own.linesHeight(chip, 2)) + themeSpace("xs", 2)
            setShown(ageRow, true)
            own.setHover(grid, false)
        else
            -- A figure that is not shown keeps its chip where it was, hidden: it is
            -- cleared, not placed, when its line leaves the pane.
            if chip ~= nil and row ~= nil and row.value ~= nil then
                call(chip, "SetWordWrap", false)
                call(chip, "ClearAllPoints")
                call(chip, "SetPoint", "LEFT", row.value, "RIGHT", sm, 0)
                call(chip, "SetPoint", "RIGHT", grid, "RIGHT", 0, 0)
            end
            if ageRow ~= nil then
                ageRow._shopHeight = 0
                setShown(ageRow, false)
            end
            -- Beside the figure and wider than the room there: the hover says it whole.
            own.setHover(grid, row ~= nil and chip ~= nil and textWidth(chip) > room)
        end
    end
    return under
end

function own.layoutEditor(detail, width)
    local editRow = detail.editRow
    if editRow == nil then return end
    local press = LAYOUT.PRESS_HEIGHT
    -- ONE LABEL COLUMN ACROSS THE EDITOR'S GRIDS, as wide as the widest of their four
    -- labels whether or not a market figure is shown, so the max price box keeps its x
    -- on a line with no price and every value on the pane starts at one x.
    local grids = { { editRow, own.FIELD.qty }, { editRow, own.FIELD.cap } }
    for _, spec in ipairs(own.FIGURES) do
        local grid = detail[spec.grid]
        if grid ~= nil and type(grid.Row) == "function" then
            grids[#grids + 1] = { grid, spec.id }
        end
    end
    if type(editRow.Row) == "function" then
        local widest = 0
        for _, pair in ipairs(grids) do
            local row = pair[1]:Row(pair[2])
            local w = row and textWidth(row.label) or 0
            if w > widest then widest = w end
        end
        widest = math.min(UI.FIELD_LABEL_MAX or 180,
            math.max(UI.FIELD_LABEL_MIN or 110, math.ceil(widest)))
        -- Each grid is handed the shared column as its label floor, through the
        -- grid's own setter, which lays the grid out again only when the floor moves.
        for _, pair in ipairs(grids) do
            if type(pair[1].SetLabelMin) == "function" then pair[1]:SetLabelMin(widest) end
        end
    end
    -- The grid lays itself out on its own rows; it is told again here because the
    -- box may have grown for its placeholder since its last pass.
    if shownFlag(editRow) and type(editRow.Layout) == "function" then editRow:Layout() end
    -- The saved figure's source, under the box at the grid's value column.
    local sourceRow, source = detail.capSourceRow, editRow.capSource
    if sourceRow ~= nil and source ~= nil then
        local valueX = (type(editRow.LabelWidth) == "function" and editRow:LabelWidth() or 0)
            + themeSpace("md", 8)
        pin(source, "TOPLEFT", sourceRow, "TOPLEFT", valueX, -1)
        call(source, "SetWidth", math.max(1, width - valueX))
        -- The row keeps its height whether or not the line has a saved figure to
        -- name, so the market figures under it stay put from line to line; only the
        -- squeeze ladder's first rung takes it (own.squeezeEditor), and then it is
        -- down rather than a placed row of no height.
        local kept = shownFlag(source) and shownFlag(editRow)
        sourceRow._shopHeight = kept and LAYOUT.STRIP_LINE_HEIGHT or 0
        setShown(sourceRow, kept)
    end
    call(detail.capHint, "SetTextWidth", width)
    own.layoutAges(detail, width)
    local market = detail.marketRow
    if market ~= nil then
        local ratio = shownFlag(market.ratio) and textWidth(market.ratio) > 0
        market._shopHeight = ratio and own.MARKET_ROW_HEIGHT or 0
    end
    call(detail.noMarket, "SetTextWidth", width)
    local presses = detail.pressRow
    if shownFlag(presses) then
        -- The two presses that fill the max price start at the left; the line's own
        -- two sit at the right end, Remove from list last, apart from the figures they
        -- do not touch: on the same row where the width holds all of them, else on a
        -- row of their own under the others.
        local gap = themeSpace("md", 8)
        local uses, actions = {}, {}
        for _, name in ipairs({ "useMarket", "useBuyout" }) do
            if shownFlag(presses[name]) then uses[#uses + 1] = name end
        end
        for _, name in ipairs({ "resetBought", "remove" }) do
            if shownFlag(presses[name]) then actions[#actions + 1] = name end
        end
        local function span(names)
            local total = 0
            for index, name in ipairs(names) do
                total = total + frameWidth(presses[name], 120) + (index > 1 and gap or 0)
            end
            return total
        end
        local used, y = 0, 0
        if #uses > 0 and #actions > 0 and span(uses) + gap + span(actions) <= width then
            local x = 0
            for _, name in ipairs(uses) do
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT", x, 0)
                x = x + frameWidth(presses[name], 120) + gap
            end
            used = press
        else
            local items = {}
            for _, name in ipairs(uses) do
                items[#items + 1] = own.item(presses, presses[name], frameWidth(presses[name], 120))
            end
            used = own.flow(presses, items, width, press)
            if used > 0 and #actions > 0 then y = used + themeSpace("sm", 4) end
        end
        -- Right-aligned and in reading order, Reset bought before Remove from list: side
        -- by side where the width holds both, else one under the other, Reset bought
        -- on the first row. The rows are decided before anything is placed: placed
        -- from the last press back, the one that did not fit landed UNDER the other,
        -- and the press that destroys the line came first.
        local rowTop = y
        local last = y
        if span(actions) <= width then
            local x = width
            for index = #actions, 1, -1 do
                local name = actions[index]
                x = x - frameWidth(presses[name], 120)
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT", math.max(0, x), -rowTop)
                x = x - gap
            end
        else
            for index, name in ipairs(actions) do
                if index > 1 then rowTop = rowTop + press + themeSpace("sm", 4) end
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT",
                    math.max(0, width - frameWidth(presses[name], 120)), -rowTop)
                last = rowTop
            end
        end
        presses._shopHeight = #actions > 0 and math.max(used, last + press) or used
    end
end

-- The rungs a local line's editor gives up, in order, on a pane too short to hold it
-- whole: the prose (the max price's source and the ratio line); the two presses that
-- save a market figure (the box still takes a typed one); the lines the market
-- figures' ages take under them (they go back beside the figures, where a long one is
-- cut and its grid's hover says it whole: a figure is never shown without its source
-- and age, so these outlast the presses); then the market line itself. NEVER given
-- up: the quantity and the max price — what a purchase is bounded by — and the line's
-- own two presses, Reset bought and Remove from list. At the auction house the dock
-- holds the list and the window's Shopping section is locked, so the pane is the only
-- place a line can be reset or removed, and the "press Reset bought" sentence over a
-- bought-out line names a press that has to be there. Answers false past the last
-- rung.
function own.squeezeEditor(detail, rung, width)
    local presses, market = detail.pressRow, detail.marketRow
    if rung == 1 then
        call(detail.editRow and detail.editRow.capSource, "Hide")
        call(market and market.ratio, "Hide")
    elseif rung == 2 then
        call(presses and presses.useBuyout, "Hide")
    elseif rung == 3 then
        call(presses and presses.useMarket, "Hide")
    elseif rung == 4 then
        detail._agesBeside = true
    elseif rung == 5 then
        own.hideMarket(detail)
        setShown(detail.noMarket, false)
    else
        return false
    end
    own.layoutEditor(detail, width)
    return true
end
-- The header, laid top to bottom at `width`. Answers its height. `toggle` is the run
-- press where the compact mount carries it: at the right end of the header's press
-- row, the row a list's own presses sit on, and a row of its own while the header is
-- naming a list or asking about a delete (shopping-8).
function own.layoutHeader(view, width, squeeze, toggle)
    local header = view.header
    if type(header) ~= "table" then return 0 end
    -- A pane too short for the whole header gives up the add box first (a drag onto
    -- the list still lands), then the list's own row; the picker always stays.
    squeeze = squeeze or 0
    -- Every layout starts from the painted header, so a rung given up on a short pane
    -- comes back when the pane grows.
    if squeeze == 0 then own.paintHeader(view) end
    if squeeze >= 1 then call(header.drop, "Hide") end
    if squeeze >= 2 then
        for _, name in ipairs({ "nameLabel", "nameBox", "save", "cancel", "rename", "delete",
            "deleteConfirm", "moveUp", "moveDown", "copy", "confirm", "message" }) do
            call(header[name], "Hide")
        end
    end
    local row = own.HEADER_ROW
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local y = 0
    -- The picker takes what the New list press leaves.
    local newWidth = frameWidth(header.newList, 90)
    pin(header.newList, "TOPRIGHT", header, "TOPRIGHT", 0, 0)
    pin(header.picker, "TOPLEFT", header, "TOPLEFT", 0, 0)
    call(header.picker, "SetWidth", math.max(80, width - newWidth - gap))
    y = y + row + small
    if shownFlag(header.drop) then
        pin(header.drop, "TOPLEFT", header, "TOPLEFT", 0, -y)
        call(header.drop, "SetWidth", width)
        y = y + row + small
    end
    local toggleWidth = toggle ~= nil and (frameWidth(toggle, 100) + gap) or 0
    local toggleTop = nil
    if shownFlag(header.nameBox) then
        local saveWidth, cancelWidth = frameWidth(header.save, 70), frameWidth(header.cancel, 70)
        local labelWidth = shownFlag(header.nameLabel) and (textWidth(header.nameLabel) + gap) or 0
        pin(header.nameLabel, "TOPLEFT", header, "TOPLEFT", 0, -(y + 5))
        pin(header.nameBox, "TOPLEFT", header, "TOPLEFT", labelWidth, -y)
        call(header.nameBox, "SetWidth",
            math.max(80, width - labelWidth - saveWidth - cancelWidth - 2 * gap))
        pin(header.cancel, "TOPRIGHT", header, "TOPRIGHT", 0, -y)
        pin(header.save, "TOPRIGHT", header.cancel, "TOPLEFT", -gap, 0)
        y = y + row + small
    elseif shownFlag(header.confirm) then
        -- THE QUESTION AND ITS TWO ANSWERS ON ONE ROW, the row the list's presses sat
        -- on, so asking moves nothing under it (shopping-11): the table used to drop
        -- 29 units for the question's own line. A question too long for the room
        -- folds to a second line inside the row's height.
        local cancelWidth = frameWidth(header.cancel, 70)
        local deleteWidth = frameWidth(header.deleteConfirm, 70)
        pin(header.cancel, "TOPRIGHT", header, "TOPRIGHT", 0, -y)
        pin(header.deleteConfirm, "TOPRIGHT", header.cancel, "TOPLEFT", -gap, 0)
        local room = math.max(40, width - cancelWidth - deleteWidth - 3 * gap)
        header.confirm:SetTextWidth(room)
        call(header.confirm, "SetWidth", room)
        local height = header.confirm:ContentHeight() or 0
        call(header.confirm, "SetHeight", height)
        local used = math.max(row, height)
        pin(header.confirm, "TOPLEFT", header, "TOPLEFT", 0,
            -(y + math.max(0, math.floor((used - height) / 2))))
        y = y + used + small
    else
        local items = {}
        for _, name in ipairs({ "rename", "delete", "moveUp", "moveDown", "copy" }) do
            if shownFlag(header[name]) then
                items[#items + 1] = {
                    width = frameWidth(header[name], 80),
                    place = function(x, top)
                        pin(header[name], "TOPLEFT", header, "TOPLEFT", x, -(y + top))
                    end,
                }
            end
        end
        local used = own.flow(header, items, width - toggleWidth, row)
        if toggle ~= nil then
            toggleTop = y
            if used < row then used = row end
        end
        if used > 0 then y = y + used + small end
    end
    if toggle ~= nil and toggleTop == nil then
        -- Naming a list or asking about a delete: the run press keeps a row of its own.
        toggleTop = y
        y = y + row + small
    end
    if toggle ~= nil then pin(toggle, "TOPRIGHT", header, "TOPRIGHT", 0, -toggleTop) end
    if shownFlag(header.message) then
        header.message:SetTextWidth(width)
        call(header.message, "SetWidth", width)
        pin(header.message, "TOPLEFT", header, "TOPLEFT", 0, -y)
        local height = header.message:ContentHeight() or 0
        call(header.message, "SetHeight", height)
        y = y + height + small
    end
    local height = math.max(0, y - small)
    header._shopHeight = height
    return height
end
-- The list's height for `rows` rows under its header.
local function listHeightFor(rows)
    return themeRow("header", 22) + rows * UI.SHOPPING_LIST_ROW_HEIGHT
end

-- The run strip's two shapes. Wide: two rows level with the action bar's (the press
-- and, once a run has started, its progress bar; then the run's sentence and the
-- pace beside it). Compact: the press is the header's, and the strip is the progress
-- bar and the sentence, as tall as what it holds — nothing at all while a run has
-- nothing to say. Answers the strip's height.
local function layoutRunStrip(view, width, compact)
    local strip = view.runStrip
    if type(strip) ~= "table" then return 0 end
    local toggle, bar, progress, pace = strip.toggle, strip.bar, strip.progress, strip.pace
    local gap = themeSpace("md", 8)
    local track = view.runTrack == true
    local said = textWidth(progress.text) > 0
    local paceShown = shownFlag(pace) and textWidth(pace) > 0
    local paceWidth = paceShown and (textWidth(pace) + gap) or 0
    local height
    if compact then
        local y = 0
        if track then
            pin(bar, "TOPLEFT", strip, "TOPLEFT", 0, 0)
            call(bar, "SetWidth", width)
            call(bar, "Show")
            y = LAYOUT.STRIP_BAR_HEIGHT + themeSpace("sm", 4)
        else
            call(bar, "Hide")
        end
        if said then
            pin(progress, "TOPLEFT", strip, "TOPLEFT", 0, -y)
            call(progress, "SetWidth", width - paceWidth)
            progress:SetTextWidth(width - paceWidth)
            pin(pace, "TOPRIGHT", strip, "TOPRIGHT", 0, -y)
            y = y + math.max(LAYOUT.STRIP_LINE_HEIGHT, progress:ContentHeight() or 0)
        else
            call(pace, "Hide")
        end
        height = y
    else
        pin(toggle, "TOPLEFT", strip, "TOPLEFT", 0, 0)
        local pressWidth = frameWidth(toggle, 120)
        -- No empty track before a run: a bar with nothing measured on it read as a
        -- control that did nothing (shopping-9).
        if track then
            pin(bar, "LEFT", toggle, "RIGHT", gap, 0)
            call(bar, "SetWidth", math.max(20, width - pressWidth - gap))
            call(bar, "Show")
        else
            call(bar, "Hide")
        end
        -- The sentence on the second row, where the bar says its own.
        local second = LAYOUT.PRESS_HEIGHT + 6
        pin(pace, "TOPRIGHT", strip, "TOPRIGHT", 0, -second)
        pin(progress, "TOPLEFT", strip, "TOPLEFT", 0, -second)
        call(progress, "SetWidth", width - paceWidth)
        progress:SetTextWidth(width - paceWidth)
        height = LAYOUT.STRIP_WIDE_HEIGHT
    end
    strip._shopHeight = height
    return height
end
-- Whether three regions' words fit one line of `width`, with the gaps between them.
local function fitsOneLine(first, second, third, width)
    local gap = themeSpace("md", 8)
    local needs = textWidth(first) + gap + textWidth(second)
    if third ~= nil and textWidth(third) > 0 then needs = needs + gap + textWidth(third) end
    return needs <= width
end

-- The identity line and the cap line, one line each where their words fit and two
-- where they do not: a fitted line never cuts a word short.
local function layoutIdentity(detail, width)
    local row = detail.identity
    local quantity, stock, remaining = row.quantity, row.stock, row.remaining
    pin(quantity, "TOPLEFT", row, "TOPLEFT", 0, -3)
    pin(remaining, "TOPRIGHT", row, "TOPRIGHT", 0, -4)
    if fitsOneLine(quantity, stock, remaining, width) then
        pin(stock, "TOPLEFT", quantity, "TOPRIGHT", themeSpace("md", 8), -1)
        row._shopHeight = LAYOUT.LINE_HEIGHT
    else
        pin(stock, "TOPLEFT", row, "TOPLEFT", 0, -(LAYOUT.SECOND_LINE + 3))
        row._shopHeight = LAYOUT.FOLDED_HEIGHT
    end
end

local function layoutCap(detail, width)
    local row = detail.capRow
    local capLabel, cap, capSource = row.capLabel, row.cap, row.capSource
    pin(capLabel, "TOPLEFT", row, "TOPLEFT", 0, -4)
    pin(cap, "TOPLEFT", capLabel, "TOPRIGHT", 6, 1)
    if fitsOneLine(capLabel, cap, capSource, width) then
        pin(capSource, "TOPLEFT", cap, "TOPRIGHT", themeSpace("md", 8), 0)
        row._shopHeight = LAYOUT.LINE_HEIGHT
    else
        pin(capSource, "TOPLEFT", row, "TOPLEFT", 0, -(LAYOUT.SECOND_LINE + 4))
        row._shopHeight = LAYOUT.FOLDED_HEIGHT
    end
    -- The ceiling on the whole purchase takes a line of its own under the rest.
    if shownFlag(row.ceiling) then
        local top = row._shopHeight
        pin(row.ceilingLabel, "TOPLEFT", row, "TOPLEFT", 0, -(top + 2))
        pin(row.ceiling, "TOPLEFT", row.ceilingLabel, "TOPRIGHT", 6, 1)
        row._shopHeight = top + LAYOUT.SECOND_LINE
    end
end

-- The two stock presses side by side, or one under the other where they do not fit.
local function layoutStockPresses(detail, width)
    local row = detail.stockRow
    local reduce, stocked = row.reduce, row.alreadyStocked
    local gap = themeSpace("md", 8)
    local reduceShown = shownFlag(reduce)
    pin(reduce, "TOPLEFT", row, "TOPLEFT", 0, 0)
    if not reduceShown then
        pin(stocked, "TOPLEFT", row, "TOPLEFT", 0, 0)
        row._shopHeight = LAYOUT.PRESS_HEIGHT
    elseif frameWidth(reduce, 0) + gap + frameWidth(stocked, 0) <= width then
        pin(stocked, "TOPLEFT", reduce, "TOPRIGHT", gap, 0)
        row._shopHeight = LAYOUT.PRESS_HEIGHT
    else
        pin(stocked, "TOPLEFT", reduce, "BOTTOMLEFT", 0, -themeSpace("sm", 4))
        row._shopHeight = 2 * LAYOUT.PRESS_HEIGHT + themeSpace("sm", 4)
    end
end

-- The chosen columns laid LEFT TO RIGHT in the player's own order, a column the
-- width cannot hold dropped by priority (spec 2026-09-22 section 6: no horizontal
-- scroll anywhere). Answers the fitted list, kept on the pane's own table.
local function fitColumns(detail, width)
    local fitted = detail._bandColumns or {}
    for index = #fitted, 1, -1 do fitted[index] = nil end
    for index, token in ipairs(BBB:ShoppingColumns()) do fitted[index] = token end
    local gap = themeSpace("sm", 4)
    local function total()
        local sum = 0
        for index, token in ipairs(fitted) do
            sum = sum + columnWidth(token) + (index > 1 and gap or 0)
        end
        return sum
    end
    while #fitted > 1 and total() > width do
        local victim = nil
        for index, token in ipairs(fitted) do
            local priority = COLS.priority[token] or 2
            if priority > 1 and (victim == nil
                or priority >= (COLS.priority[fitted[victim]] or 2)) then
                victim = index
            end
        end
        if victim == nil then break end
        table.remove(fitted, victim)
    end
    detail._bandColumns = fitted
    return fitted
end

local function setBandRows(detail, rows)
    detail._bandRows = rows
    detail.bandFrame._shopHeight = rows > 0 and (LAYOUT.BAND_HEAD_HEIGHT + rows * LAYOUT.BAND_ROW_HEIGHT)
        or 0
end

-- A listing row's unit price, FLOORED, and stated: a stack's unit price is a
-- rational and the money formatter takes integers. The comparison the cap check runs
-- is exact and in TOTAL space (AHBuy.lua check 8); this is the legible form of it.
local function unitOf(entry)
    local count = tonumber(entry.count) or 0
    local buyout = tonumber(entry.buyoutCopper)
    if buyout == nil or count <= 0 then return nil end
    return math.floor(buyout / count)
end

-- How many listings of the CURRENT response share this row's unit price: arithmetic
-- over the response backing the in-flight action, and what a shopper reads to decide
-- whether one press finishes the task or five do.
local function stacksAt(entry)
    if entry.purchase then return nil end
    local unit = unitOf(entry)
    if unit == nil then return nil end
    local rows = (searched() and type(snapshot.result.rows) == "table")
        and snapshot.result.rows or nil
    if rows == nil then return nil end
    local count = 0
    for _, other in ipairs(rows) do
        if unitOf(other) == unit then count = count + 1 end
    end
    return count
end

-- One cell, by column token. Every arm answers from the CURRENT response or from the
-- current task's own compiled cap, and nothing else reaches this function.
local function paintCell(cell, token, entry, capCopper)
    if type(cell) ~= "table" then return end
    if token == "unitPrice" then
        if type(cell.SetCopper) == "function" then cell:SetCopper(unitOf(entry)) end
    elseif token == "total" then
        if type(cell.SetCopper) == "function" then
            cell:SetCopper(tonumber(entry.buyoutCopper))
        end
    elseif token == "capHeadroom" then
        -- The room left under the cap, per unit: arithmetic over the permitted pair.
        -- A row at or over the cap has no headroom to show.
        local unit, headroom = unitOf(entry), nil
        if capCopper ~= nil and unit ~= nil and capCopper > unit then
            headroom = capCopper - unit
        end
        if type(cell.SetCopper) == "function" then cell:SetCopper(headroom) end
    elseif token == "quantity" then
        if type(cell.SetNumber) == "function" then
            cell:SetNumber(tonumber(entry.count))
        end
    elseif token == "stacks" then
        if type(cell.SetNumber) == "function" then cell:SetNumber(stacksAt(entry)) end
    elseif token == "timeLeft" then
        local resolver = COLS.timeLeft[tonumber(entry.timeLeft) or 0]
        if resolver ~= nil then setResolver(cell, resolver) end
    elseif token == "seller" then
        -- The seller's own character name, off the client's response: the untrusted
        -- path, like every other name this addon renders.
        if type(cell.SetUntrusted) == "function" and type(entry.seller) == "string" then
            cell:SetUntrusted(entry.seller)
        end
    end
end

-- Every band region CLEARED and hidden (rule 2): the columns the player turned off,
-- the rows the pane has no room for, and the whole band outside state (c).
local function clearBand(detail)
    for _, token in ipairs(UI.SHOPPING_COLUMNS) do
        clearLabel(detail.bandHead[token])
        call(detail.bandHead[token], "Hide")
    end
    for index = 1, UI.SHOPPING_LISTING_ROWS do
        local row = detail.band[index]
        if row ~= nil then
            for _, token in ipairs(UI.SHOPPING_COLUMNS) do
                local kind = COLS.kind[token]
                if kind == "money" then
                    clearMoney(row[token])
                elseif kind == "number" then
                    clearNumber(row[token])
                else
                    clearLabel(row[token])
                end
                call(row[token], "Hide")
            end
        end
    end
end

-- The band's heads and cells placed for the fitted columns and rows, then filled.
local function fillBand(detail)
    clearBand(detail)
    local rows = detail._bandRows or 0
    if not detail._bandLive or rows <= 0 then return false end
    local band = own.bandEntries()
    local frame = detail.bandFrame
    local capCopper = detail._capCopper
    local gap = themeSpace("sm", 4)
    local x = 0
    for _, token in ipairs(detail._bandColumns or {}) do
        local width = columnWidth(token)
        local head = detail.bandHead[token]
        if head ~= nil then
            setResolver(head, COLS.text[token])
            pin(head, "TOPLEFT", frame, "TOPLEFT", x, -2)
            call(head, "Show")
        end
        for index = 1, math.min(rows, #band) do
            local cell = detail.band[index] and detail.band[index][token] or nil
            if cell ~= nil then
                pin(cell, "TOPLEFT", frame, "TOPLEFT", x,
                    -(LAYOUT.BAND_HEAD_HEIGHT + (index - 1) * LAYOUT.BAND_ROW_HEIGHT + 3))
                paintCell(cell, token, band[index], capCopper)
                call(cell, "Show")
            end
        end
        x = x + width + gap
    end
    return true
end

-- The detail pane's content height with its fill stood down: what it SHOWS.
local function measureDetail(detail)
    setShown(detail.spacer, false)
    return detail:Reflow() or 0
end

-- "NOTHING SELECTED" STANDS IN THE MIDDLE OF THE PANE IT SPEAKS FOR (final review
-- design-9). In the wide mount the idle view is the one thing the detail pane shows, and
-- it sat at the pane's top-left over some 546 empty units. There it takes the whole
-- pane, centred, as Cancel scan's pane and a list's empty view stand theirs (the kit's
-- "center" placement). The line keeps a second look elsewhere: Mail, Destroy, Vendor
-- and Auctioning say their own "Nothing selected" on the action bar's line, left-aligned
-- under the muted mark (surfaces review R4). The compact pane (the dock) is exactly as
-- tall as what it shows and keeps the short block at its top. `height` nil is the short
-- block.
function own.fitIdle(detail, height)
    local spec = detail._stateSpec
    if type(spec) ~= "table" then return end
    spec.height = height or LAYOUT.STATE_HEIGHT
    local placement = height ~= nil and "center" or "top"
    if call(detail.state, "Placement") ~= placement then
        call(detail.state, "SetPlacement", placement)
    end
end

-- The "also on" line at the pane's width: its words fold at it, and the row is as
-- tall as they fold to (two lines at most).
function own.layoutAlsoOn(detail, width)
    local row = detail.alsoOn
    if row == nil or row.words == nil then return end
    call(row.words, "SetWidth", width)
    row._shopHeight = own.linesHeight(row.words, 2)
end

-- The list the line is on and the other lists it is on, taken down together on a
-- pane too short for them: the two lines a short pane gives up first. Answers
-- whether either was up.
function own.hideListLines(detail)
    local was = shownFlag(detail.listName) or shownFlag(detail.alsoOn)
    setShown(detail.listName, false)
    setShown(detail.alsoOn, false)
    return was
end

-- ── The compact mount's height, held for the visit (shopping-1) ─────────────

-- The dock's chrome around the surface: its title, its tab row and its padding, as
-- measured off the dock's own panel once it has been fitted, else as AHDock.lua
-- builds it (title bar, tab row, the gaps and the body's padding).
own.DOCK_CHROME = 86

-- The room the screen leaves the surface inside the dock, or nil where the client
-- will not say how tall the screen is.
function own.screenRoom(view)
    local parent = _G.UIParent
    if type(parent) ~= "table" or type(parent.GetHeight) ~= "function" then return nil end
    local ok, screen = pcall(parent.GetHeight, parent)
    if not ok or type(screen) ~= "number" or screen <= 0 then return nil end
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    return math.floor(screen - 2 * gap - (view.dockChrome or own.DOCK_CHROME))
end

-- A frame's left, right and bottom edges in UIParent's units, or nil where the client
-- will not say. READ ONLY: the frames read here are the dock's, the auction house's
-- and the minimap's, and each is asked for its edges and nothing else.
function own.edges(frame)
    if type(frame) ~= "table" then return nil end
    local left, right = call(frame, "GetLeft"), call(frame, "GetRight")
    local bottom = call(frame, "GetBottom")
    if type(left) ~= "number" or type(right) ~= "number" or type(bottom) ~= "number" then
        return nil
    end
    local scale, root = call(frame, "GetEffectiveScale"), call(_G.UIParent, "GetEffectiveScale")
    local ratio = 1
    if type(scale) == "number" and type(root) == "number" and root > 0 then
        ratio = scale / root
    end
    return left * ratio, right * ratio, bottom * ratio
end

-- The column the companion stands in, left and right in UIParent's units: where the
-- player dragged it, else where AHDock.lua's ladder puts a 380-wide companion beside
-- this house (UI.DockSide: a column on either side, or the overlap rung at the
-- screen's right edge). nil for a band above or below the house, or a house the
-- client cannot measure: there is no corner to keep clear of.
function own.dockColumn(view)
    local dock = view.host
    if type(dock) ~= "table" then return nil end
    local width = tonumber(UI.DOCK_COMPANION_WIDTH) or 380
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    if call(dock, "Side") == "moved" then
        local left, right = own.edges(dock.panel)
        return left, right
    end
    local host = call(dock, "Host")
    if type(host) ~= "table" or type(UI.DockSide) ~= "function" then return nil end
    local ok, side = pcall(UI.DockSide, host, width)
    if not ok then return nil end
    local hostLeft, hostRight = own.edges(host)
    if side == "right" and hostRight ~= nil then
        return hostRight + gap, hostRight + gap + width
    elseif side == "left" and hostLeft ~= nil then
        return hostLeft - gap - width, hostLeft - gap
    elseif side == "clamp" then
        local screen = frameWidth(_G.UIParent, nil)
        if screen ~= nil then return screen - gap - width, screen - gap end
    end
    return nil
end

-- The lowest bottom edge the corner's residents reach in the column [left, right]:
-- the minimap cluster, or the minimap where the client publishes no cluster, and the
-- launcher on its ring (the ones AHDock.lua's overlap rung keeps clear of). nil where
-- none of them stands there.
function own.cornerBottom(left, right)
    local lowest = nil
    local function note(frame)
        if type(frame) ~= "table" or call(frame, "IsVisible") ~= true then return false end
        local l, r, b = own.edges(frame)
        if l == nil or r <= left or l >= right then return false end
        if lowest == nil or b < lowest then lowest = b end
        return true
    end
    if not note(_G.MinimapCluster) then note(_G.Minimap) end
    note(type(UI.LauncherFrame) == "function" and UI.LauncherFrame() or nil)
    return lowest
end

-- The room the dock can give the surface: the screen's, and where the minimap stands
-- in the dock's column, only what is under it. AHDock.lua starts the dock one gap
-- below the corner's residents only when the whole dock still fits under them; a
-- taller one goes back up over the minimap and the launcher, which the player keeps
-- using at the auction house (spec 2026-09-22 section 7: the dock never covers them).
function own.dockRoom(view)
    local room = own.screenRoom(view)
    if room == nil then return nil end
    local left, right = own.dockColumn(view)
    if left == nil then return room end
    local corner = own.cornerBottom(left, right)
    if corner == nil then return room end
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    return math.min(room,
        math.floor(corner - 2 * gap - (view.dockChrome or own.DOCK_CHROME)))
end

-- What the compact mount declares: the tallest it has measured this visit, never
-- under the seeded budget for a line being bought, held under the room the dock has
-- (own.dockRoom: under the minimap, where it stands in the dock's column). The slack
-- goes to the list (layoutView), so a selection moves neither the dock's tabs nor the
-- list's top; a state taller than the room takes the squeeze ladder (the band's rows,
-- the header's add box and its presses' row, the list's own lines, then the editor's
-- extras), so the dock that opened clear of the minimap stays clear of it.
function own.noteCompactNeed(view, need, chrome)
    -- Seeded once, at the visit's first measurement: a header that later grows a line
    -- (a message, a question) is room the list gives up, not a reason to move the dock.
    local latched = view.compactLatch
    if latched == nil then
        latched = math.ceil(chrome + listHeightFor(UI.SHOPPING_COMPACT_LIST_ROWS)
            + UI.SHOPPING_COMPACT_DETAIL_BUDGET)
    end
    latched = math.max(latched, need)
    view.compactLatch = latched
    local room = own.dockRoom(view)
    if room ~= nil and latched > room then
        latched = math.max(room, UI.SHOPPING_COMPACT_MIN_HEIGHT)
    end
    view.compactDeclared = latched
    return latched
end

-- The dock sizes its companion from this surface's own measurement.
function own.refitDock()
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    if dock ~= nil and type(dock.Selected) == "function"
        and dock:Selected() == SECTION_ID and type(dock.Refit) == "function" then
        pcall(dock.Refit, dock)
    end
end

-- The dock's chrome as the dock drew it: its panel's height less the surface's.
function own.measureChrome(view, height)
    local panel = type(view.host) == "table" and view.host.panel or nil
    if type(panel) ~= "table" or type(panel.GetHeight) ~= "function" then return end
    local ok, panelHeight = pcall(panel.GetHeight, panel)
    if not ok or type(panelHeight) ~= "number" or panelHeight <= height then return end
    local chrome = panelHeight - height
    if chrome > 0 and chrome < 200 then view.dockChrome = math.ceil(chrome) end
end

layoutView = function(view)
    local root = view.root
    local width, height = sizeOf(view)
    if width == nil or height == nil or width <= 0 or height <= 0 then return false end
    local mode = view.forcedMode
        or ((width < UI.SHOPPING_WIDE_MIN_WIDTH) and "compact" or "wide")
    view.mode = mode
    local compact = mode == "compact"
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local top = 0
    if view.titleRow ~= nil then
        -- The band's own title row, or the title's line where a large text scale makes
        -- that taller (UI.SectionHeader's rule): a 24-unit row hung the title over the
        -- header under it.
        local titleHeight = LAYOUT.TITLE_HEIGHT
        local line = math.ceil(UI.TextHeight(view.titleRow.title, 0))
        if line > titleHeight then titleHeight = line end
        place(view.titleRow, root, 0, 0, width, titleHeight)
        top = titleHeight + small
    end
    local detail = view.detail
    local listWidth = width
    -- NOTHING TO SHOW BESIDE AN EMPTY LIST (shopping-7): no row, so no selection and
    -- no detail. The list and its empty view take the section's whole width rather
    -- than leave half of it blank beside a list that says what to do.
    local empty = #provider.rows == 0 and not BBB:ShoppingRunState().running
    local detailShown = not (empty and not compact)
    if detailShown and view._detailDown then
        -- The bar heard no size while its pane was down: it is told its width again
        -- below, now that it can lay its rows out.
        if type(detail.bar) == "table" then detail.bar._shopWidth = nil end
    end
    view._detailDown = not detailShown
    setShown(detail, detailShown)
    if not compact then
        -- The player's own width, less whatever would leave the detail narrower than
        -- the compact pane: the list gives way before the pane the action lives in.
        listWidth = math.max(UI.SHOPPING_LIST_MIN_WIDTH, math.min(BBB:ShoppingListWidth(),
            width - gap - UI.SHOPPING_COMPACT_WIDTH))
    end
    local detailWidth = compact and width or (width - listWidth - gap)
    -- The header keeps the list's own width; an empty list spans the section while
    -- the pane beside it, down, keeps its own place and width.
    local headerWidth = listWidth
    local detailLeft = listWidth + gap
    if empty and not compact then listWidth = width end
    -- What the next paint fits the band against before this layout runs again.
    view.detailWidth = detailWidth

    -- The widths every measured line folds against, before anything is measured.
    local strip = view.runStrip
    -- The compact mount carries the run press in the header's press row (the header's
    -- own twin of the strip's press); the wide one at the strip's head.
    local toggle = nil
    if strip ~= nil then
        local offered = view.runOffered == true
        setShown(strip.toggle, offered and not compact)
        setShown(view.header and view.header.run, offered and compact)
        if offered and compact then toggle = view.header.run end
    end
    local stripHeight = layoutRunStrip(view, listWidth, compact)
    detail.listName:SetTextWidth(detailWidth)
    own.layoutAlsoOn(detail, detailWidth)
    detail.outcome:SetTextWidth(detailWidth)
    detail.quoteLine:SetTextWidth(detailWidth)
    layoutIdentity(detail, detailWidth)
    own.layoutEditor(detail, detailWidth)
    layoutCap(detail, detailWidth)
    layoutStockPresses(detail, detailWidth)
    fitColumns(detail, detailWidth)
    -- The list header, above the list at the list's own width.
    local headerHeight = own.layoutHeader(view, headerWidth, 0, toggle)
    local headerSpace = headerHeight > 0 and (headerHeight + small) or 0
    place(view.header, root, 0, -top, headerWidth, math.max(1, headerHeight))
    setShown(detail.listName, detail._listNameLive == true)
    setShown(detail.alsoOn, detail._alsoLive == true)
    -- The bar fits its row (context, presses, the state line's room) to the width it
    -- last heard in OnSizeChanged, and a bar the client has not sized yet would lay
    -- the row out at its natural widths. Told here, LATCHED, so the row is fitted to
    -- the pane before the pane is measured; its anchors still decide its rectangle.
    local bar = detail.bar
    if detailShown and type(bar) == "table" and bar._shopWidth ~= detailWidth then
        bar._shopWidth = detailWidth
        call(bar, "SetWidth", detailWidth)
    end

    local wanted = 0
    if detail._bandLive then
        wanted = math.min(#own.bandEntries(),
            compact and LAYOUT.COMPACT_BAND_ROWS or UI.SHOPPING_LISTING_ROWS)
    end
    local rows = wanted
    setBandRows(detail, rows)

    if compact then
        -- The list takes what the detail leaves of the height the dock holds for the
        -- visit. Where the list would fall under three rows the band gives up rows
        -- first, then the list name; the list never falls under one.
        own.fitIdle(detail, nil)
        local stripSpace = stripHeight > 0 and (stripHeight + small) or 0
        local listMin = listHeightFor(3)
        local function listRoom(need)
            return height - top - headerSpace - need - stripSpace - small
        end
        local need = measureDetail(detail)
        local chrome = top + headerSpace + stripSpace + small
        view.compactNeed = math.max(UI.SHOPPING_COMPACT_MIN_HEIGHT,
            math.ceil(chrome + listHeightFor(UI.SHOPPING_COMPACT_LIST_ROWS) + need))
        if view.dock then
            own.measureChrome(view, height)
            own.noteCompactNeed(view, view.compactNeed, chrome)
        end
        while rows > 1 and listRoom(need) < listMin do
            rows = rows - 1
            setBandRows(detail, rows)
            need = measureDetail(detail)
        end
        -- Then the header gives way, one rung at a time.
        local squeeze = 0
        while squeeze < 2 and listRoom(need) < listMin do
            squeeze = squeeze + 1
            headerHeight = own.layoutHeader(view, listWidth, squeeze, toggle)
            headerSpace = headerHeight > 0 and (headerHeight + small) or 0
            place(view.header, root, 0, -top, listWidth, math.max(1, headerHeight))
        end
        if listRoom(need) < listMin and own.hideListLines(detail) then
            need = measureDetail(detail)
        end
        -- Last, a local line's editor gives up its extras rather than push the bar out
        -- of the pane (own.squeezeEditor's rungs). A taller pane brings them back on the
        -- next paint; the list keeps its one row.
        local rung = 0
        while listRoom(need) < listHeightFor(1) and own.squeezeEditor(detail, rung + 1,
            detailWidth) do
            rung = rung + 1
            need = measureDetail(detail)
        end
        local listHeight = math.max(listRoom(need), listHeightFor(1))
        local listTop = top + headerSpace
        -- A list that shrank under the selection scrolls it back into view on this
        -- repaint (mirrorSelection), however the selection was made.
        if view._listHeight ~= nil and listHeight < view._listHeight then
            view.scrolledTo = nil
        end
        view._listHeight = listHeight
        placeList(view.list, root, 0, -listTop, width, listHeight)
        setShown(strip, stripHeight > 0)
        if stripHeight > 0 then
            place(strip, root, 0, -(listTop + listHeight + small), width, stripHeight)
        end
        pinBox(detail, root, 0, listTop + listHeight + small + stripSpace, 0, 0)
    else
        pinBox(detail, root, detailLeft, top, 0, 0)
        if shownFlag(detail.state) then
            -- An idle pane is its state view alone: nothing beside it to measure or
            -- squeeze, and no bar under it for the spacer to push to the foot. It takes
            -- the whole pane, centred (own.fitIdle).
            own.fitIdle(detail, height - top)
            setShown(detail.spacer, false)
        else
            -- Less the gap the stack keeps before the spacer that pushes the bar to the
            -- foot: a pane that measured exactly full ran the bar that gap past its foot.
            local detailHeight = height - top - small
            local need = measureDetail(detail)
            while rows > 1 and need > detailHeight do
                rows = rows - 1
                setBandRows(detail, rows)
                need = measureDetail(detail)
            end
            -- A pane of fixed height (the legacy house's tab) too short for a local
            -- line's whole editor: the list name goes first, then the editor's extras.
            if need > detailHeight and own.hideListLines(detail) then
                need = measureDetail(detail)
            end
            local rung = 0
            while need > detailHeight
                and own.squeezeEditor(detail, rung + 1, detailWidth) do
                rung = rung + 1
                need = measureDetail(detail)
            end
            setShown(detail.spacer, true)
        end
        detail:Reflow()
        -- THE RUN STRIP LEVEL WITH THE ACTION BAR (shopping-9). The bar sits at the
        -- pane's foot, so its first row starts its own height above the foot; the
        -- strip's press row starts there too, and the two press rows along the bottom
        -- of the section share one baseline. The list ends a gap above them.
        local barHeight = LAYOUT.BAR_HEIGHT
        if shownFlag(bar) then
            local ok, h = pcall(bar.GetHeight, bar)
            if ok and type(h) == "number" and h > barHeight then barHeight = h end
        end
        local stripShown = strip ~= nil and shownFlag(strip)
        local listBottom = height
        if stripShown then
            local stripTop = math.max(top + headerSpace + listHeightFor(1) + small,
                height - barHeight)
            place(strip, root, 0, -stripTop, listWidth, stripHeight)
            listBottom = stripTop - small
        end
        placeList(view.list, root, 0, -(top + headerSpace), listWidth,
            math.max(listHeightFor(1), listBottom - top - headerSpace))
    end
    if wanted > 0 then view.bandRows = rows end
    fillBand(detail)
    return true
end
-- For the closures built before this point (the bar's height hook).
own.layoutView = layoutView
-- ── The paint ───────────────────────────────────────────────────────────────

-- IS THERE STILL A PURCHASE FOR CLICK TWO TO PAY? `BBB:AHBuyQuote()` answers nil only
-- once the lane has DROPPED its record; expiry is evaluated at read time and comes
-- back as a full table carrying `reason = "quote_expired"`, so the expired reading is
-- excluded by name. `quote_unavailable` and `throttle_not_ready` are purchases the
-- client is still holding, and standing the button down under either would drop a
-- quote the player is about to be able to pay.
local function holdsPurchase()
    local quote = ask("AHBuyQuote")
    if type(quote) ~= "table" then return false end
    return quote.reason ~= "quote_expired"
end

-- Is this press in the middle of something the surface must not disturb? Waiting on
-- the game, showing a stop, or standing at stage two over a purchase the client is
-- still holding (rule 7).
local function busy(button)
    if type(button) ~= "table" then return false end
    local phase = call(button, "Phase")
    if phase == "pending" or phase == "blizzard_confirm" or phase == "review" then
        return true
    end
    local stage = call(button, "Stage")
    return type(stage) == "number" and stage > 1 and holdsPurchase()
end

-- Take one purchase affordance off the task unless it is in the middle of something:
-- a PENDING press is what turns an attempt into an outcome, a press showing a STOP
-- is what the player has to read (A8-3), and a press at stage TWO has already cost
-- the player a click for the quote the client is holding.
local function releaseBuy(button)
    if type(button) ~= "table" then return false end
    if not busy(button) then call(button, "Disarm") end
    return true
end

-- The bar's context fields, CLEARED (rule 2): the bar hides a field it is not handed
-- and keeps its text, and a hidden money region is still on the tree.
local function clearBarContext(bar)
    if type(bar) ~= "table" then return end
    if type(bar.contextItem) == "table" and type(bar.contextItem.SetItem) == "function" then
        bar.contextItem:SetItem(nil)
    end
    clearLabel(bar.contextQty)
    clearMoney(bar.contextUnit)
    clearMoney(bar.contextTotal)
    clearBlock(bar.contextNote)
    call(bar, "ClearContext")
end

-- Everything the current state does not render is CLEARED first (rule 2), so a value
-- can never outlive the state that produced it.
-- ── The editor and the header, painted ──────────────────────────────────────

-- The editor's values CLEARED (rule 2): a market figure, the player's own cap in the
-- money box and the quantity in the stepper all leave the tree with the line.
function own.clearEditor(detail)
    own.painting = true
    local editRow = detail.editRow
    -- The grid's rows come and go many times in one paint; the stack is re-laid once,
    -- by the layout that follows, rather than on every row (each pass re-placed the
    -- action bar under it).
    if editRow ~= nil then editRow._inStackPass = true end
    if editRow ~= nil then
        clearLabel(editRow.capSource)
        -- A draft the player is typing stays in its box: the paint that follows
        -- decides whether it still belongs to the line on the editor.
        if editRow.qty ~= nil and editRow.qty.box ~= nil and own.qtyDraftBox ~= editRow.qty then
            editRow.qty.box:SetContents("")
        end
        if editRow.cap ~= nil and type(editRow.cap.SetCopper) == "function" then
            if own.capDraftBox ~= editRow.cap then editRow.cap:SetCopper(nil) end
            clearLabel(editRow.cap.placeholder)
            call(editRow.cap.echo, "Hide")
        end
        if own.capDraftBox ~= editRow.cap then
            clearMoney(editRow.capEcho)
            call(editRow.capEcho, "Hide")
        end
        -- The market figures leave the tree with their rows (rule 2), and each one's
        -- source and age with it.
        for _, spec in ipairs(own.FIGURES) do
            local grid = detail[spec.grid]
            if grid ~= nil then
                grid._inStackPass = true
                grid:SetMoney(spec.id, nil)
                if grid.ageChip ~= nil then grid.ageChip:SetQuote(nil) end
            end
        end
        own.hideMarket(detail)
        -- A paint starts from the whole editor: a rung a short pane took comes back
        -- with the next paint, the ages' place under their figures among them.
        detail._agesBeside = nil
    end
    clearBlock(detail.capHint)
    local market = detail.marketRow
    if market ~= nil then
        clearLabel(market.ratio)
        call(market.ratio, "Hide")
    end
    clearBlock(detail.noMarket)
    if detail.pressRow ~= nil then
        for _, name in ipairs({ "useMarket", "useBuyout", "resetBought", "remove" }) do
            call(detail.pressRow[name], "Hide")
        end
    end
    call(detail.capHint, "Hide")
    if editRow ~= nil then editRow._inStackPass = nil end
    for _, spec in ipairs(own.FIGURES) do
        if detail[spec.grid] ~= nil then detail[spec.grid]._inStackPass = nil end
    end
    own.painting = false
end

-- The retraction's own repaint: the figures a closed window no longer licenses go,
-- and anything still open is drawn again and re-armed on its own deadline.
function own.retract()
    pcall(BBB.ShoppingRefresh, BBB)
end

-- A local line's editor (states (b) and (c)). Answers whether a market figure is on
-- the pane, so the caller arms the retraction for exactly that.
function own.paintEditor(detail, task)
    own.painting = true
    local editRow = detail.editRow
    editRow._inStackPass = true
    for _, spec in ipairs(own.FIGURES) do
        if detail[spec.grid] ~= nil then detail[spec.grid]._inStackPass = true end
    end
    own.editorKey = task.taskUid
    -- A draft held for ANOTHER line (one no settle reached) is dropped rather than
    -- shown under this line, where leaving the box would save it onto this one.
    if (own.capDraftKey ~= nil and own.capDraftKey ~= task.taskUid)
        or (own.qtyDraftKey ~= nil and own.qtyDraftKey ~= task.taskUid) then
        own.dropDrafts()
    end
    setShown(editRow, true)
    setShown(detail.capSourceRow, true)
    call(editRow.capSource, "Show")
    -- The quantity box keeps what the player is typing into it.
    if editRow.qty ~= nil and own.qtyDraftBox ~= editRow.qty then
        editRow.qty:SetValue(tonumber(task.requestedQty) or 1, true)
    end
    local box = editRow.cap
    local drafting = false
    if box ~= nil then
        -- An empty box says the line has no max price yet, rather than showing an
        -- example amount a player could read as a price — in full: the box grows to
        -- hold the words in this client's language ("aucun pour l'instant" needs 107
        -- of the 96 a 104-wide box leaves them).
        setResolver(box.placeholder, TEXT.noCapPlaceholder)
        own.fitCapBox(box, editRow[own.FIELD.cap])
        -- The saved figure goes in the box unless the player is typing in it, and
        -- only where the box does not already say it (a write to a box that holds
        -- the keyboard would move the player's cursor).
        if own.capDraftBox ~= box
            and (not box:IsValid() or box:GetCopper() ~= task.capCopper) then
            box:SetCopper(task.capCopper)
        end
        call(box.echo, "Hide")
        -- The source slot names the saved figure, or the box's own reading while a
        -- draft differs from it (own.echo).
        drafting = own.echo(editRow, box:IsValid() and box:GetCopper() or nil) == true
        if not box:IsValid() then
            setResolver(detail.capHint, TEXT.capInvalid)
            setShown(detail.capHint, true)
        elseif own.capRefused and own.capDraftBox == box then
            -- The amount Enter could not save, and why, under the box it is still in.
            local copper = box:GetCopper()
            setResolver(detail.capHint, function() return own.capRefusal(copper) or "" end)
            setShown(detail.capHint, true)
        end
    end

    -- THE MARKET LINE, for this one item and nothing else, through the quote the
    -- in-game menus may read. nil under the kill switch or with every window shut:
    -- then no figure, no sentence about one, and no press to save one.
    local quote = own.quote(task.itemId)
    local shownFigure = false
    local market = detail.marketRow
    local presses = detail.pressRow
    setShown(presses, true)
    if quote ~= nil then
        for _, spec in ipairs(own.FIGURES) do
            local copper = quote[spec.field]
            local grid = detail[spec.grid]
            if copper ~= nil and grid ~= nil then
                setShown(grid, true)
                grid:SetMoney(spec.id, copper)
                -- The figure's own source and age, in the tooltip's words; where it
                -- stands is the layout's (own.layoutAges).
                if grid.ageChip ~= nil then grid.ageChip:SetQuote(quote, spec.figure) end
                grid:ShowRow(spec.id, true)
                call(presses[spec.press], "Refresh")
                call(presses[spec.press], "Show")
                shownFigure = true
            end
        end
        setShown(market, shownFigure)
        if not shownFigure then
            setResolver(detail.noMarket, TEXT.noMarket)
            setShown(detail.noMarket, true)
        end
        -- How the SAVED max price compares: said only while the box holds it, never
        -- beside a draft it does not describe (shopping-5).
        local cap, value = tonumber(task.capCopper), tonumber(quote.market)
        if not drafting and cap ~= nil and value ~= nil and value > 0 then
            local percent = math.floor(cap * 100 / value + 0.5)
            setResolver(market.ratio, function() return TEXT.capRatio(percent) end)
            call(market.ratio, "Show")
        end
    end

    if (tonumber(task.progress and task.progress.qty) or 0) > 0 then
        call(presses.resetBought, "Refresh")
        call(presses.resetBought, "Show")
    end
    call(presses.remove, "Refresh")
    call(presses.remove, "Show")
    editRow._inStackPass = nil
    for _, spec in ipairs(own.FIGURES) do
        if detail[spec.grid] ~= nil then detail[spec.grid]._inStackPass = nil end
    end
    own.painting = false
    return shownFigure
end
-- The header: the picker's word, the add box, and whichever of the list's own rows
-- the moment calls for — naming a list, confirming a delete, the list's presses, or
-- the synced plan's copy press — with the last press's sentence under them.
function own.paintHeader(view)
    local header = view.header
    if type(header) ~= "table" then return end
    local word = header.picker and header.picker.word
    if word ~= nil then
        local listId = own.filterListId(own.filter)
        local list = listId and own.listById(listId) or nil
        local choice = nil
        for _, entry in ipairs(BBB:ShoppingListChoices()) do
            if entry.id == own.filter then choice = entry end
        end
        if choice ~= nil then
            word:SetResolver(nil)
            word:SetUntrusted(TEXT.pickEntry(choice.label, choice.count))
        elseif list ~= nil then
            word:SetResolver(nil)
            word:SetUntrusted(list.name)
        else
            setResolver(word, TEXT.allLists)
        end
    end
    for _, name in ipairs({ "picker", "newList", "drop" }) do
        call(header[name], "Show")
    end
    call(header.newList, "Refresh")
    for _, name in ipairs({ "nameLabel", "nameBox", "save", "cancel", "rename", "delete",
        "deleteConfirm", "moveUp", "moveDown", "copy", "confirm", "message" }) do
        call(header[name], "Hide")
    end
    clearBlock(header.confirm)
    clearBlock(header.message)

    local editing = own.editing
    local contextId = own.contextListId()
    if editing ~= nil then
        if not editing.filled and header.nameBox ~= nil then
            editing.filled = true
            local list = editing.listId and own.listById(editing.listId) or nil
            header.nameBox:SetContents(list and list.name or "")
        end
        call(header.nameLabel, "Show")
        call(header.nameBox, "Show")
        call(header.save, "Refresh")
        call(header.save, "Show")
        call(header.cancel, "Refresh")
        call(header.cancel, "Show")
    elseif own.confirmDelete ~= nil then
        local list = own.listById(own.confirmDelete)
        if list ~= nil then
            header.confirm:SetUntrusted(TEXT.deleteConfirm(list.name, #(list.lines or {})))
            call(header.confirm, "Show")
            call(header.deleteConfirm, "Refresh")
            call(header.deleteConfirm, "Show")
            call(header.cancel, "Refresh")
            call(header.cancel, "Show")
        end
    elseif contextId ~= nil then
        local _, index = own.listById(contextId)
        local count = #own.lists()
        for _, name in ipairs({ "rename", "delete" }) do
            call(header[name], "Refresh")
            call(header[name], "Show")
        end
        if index ~= nil and index > 1 then
            call(header.moveUp, "Refresh")
            call(header.moveUp, "Show")
        end
        if index ~= nil and index < count then
            call(header.moveDown, "Refresh")
            call(header.moveDown, "Show")
        end
    elseif own.filter == "synced"
        or (own.filter == "all" and (taskByUid(selected) or {}).source == "plan") then
        call(header.copy, "Refresh")
        call(header.copy, "Show")
    end
    if own.message ~= nil then
        header.message:SetUntrusted(own.message.text)
        call(header.message, "Show")
    end
end

-- The picker's popup: as many entries as the room the list gives up holds, from the
-- offset the wheel or the scroll bar set, the list showing marked.
function own.paintPicker(view)
    local header = view.header
    local popup = header and header.popup
    if popup == nil then return end
    if not own.pickerOpen or not viewIsVisible(view) then
        -- Closed, its rows keep no word: a hidden row is still on the tree (rule 2).
        for _, row in ipairs(popup.rows) do
            row._choice = nil
            clearLabel(row.word)
            call(row, "Hide")
        end
        call(popup, "Hide")
        call(view.list, "Show")
        return
    end
    local choices = BBB:ShoppingListChoices()
    -- THE PICKER TAKES THE LIST'S PLACE while it is open: the list stands down under
    -- it rather than a menu drawn over rows and presses the player can still reach.
    local list = view.list
    local height = own.PICKER_ROW_HEIGHT
    local listHeight = 0
    if type(list) == "table" and type(list.GetHeight) == "function" then
        local ok, value = pcall(list.GetHeight, list)
        if ok and type(value) == "number" then listHeight = value end
    end
    local room = math.floor(listHeight / height)
    local visible = math.min(#choices, math.max(3, room))
    local offset = math.max(0, math.min(own.pickerOffset or 0, #choices - visible))
    own.pickerOffset = offset
    local width = frameWidth(list, frameWidth(header, 160))
    local bar = popup.scrollBar
    local scrolls = false
    if bar ~= nil then
        scrolls = bar:SetRange(#choices, visible) == true
        bar:SetTrackHeight(math.max(1, visible) * height)
        bar:SetOffset(offset)
    end
    local rowWidth = scrolls and (width - (UI.SCROLLBAR_WIDTH or 12)) or width
    for index = 1, visible do
        local row = own.pickerRow(view, index)
        local choice = choices[offset + index]
        if row ~= nil and choice ~= nil then
            row._choice = choice.id
            row.word:SetResolver(nil)
            row.word:SetUntrusted(TEXT.pickEntry(choice.label, choice.count))
            local current = choice.id == own.filter
            setShown(row.accent, current)
            setShown(row.fill, current)
            call(row, "ClearAllPoints")
            call(row, "SetPoint", "TOPLEFT", popup, "TOPLEFT", 0, -(index - 1) * height)
            call(row, "SetWidth", rowWidth)
            call(row, "Show")
        end
    end
    for index = visible + 1, #popup.rows do
        local row = popup.rows[index]
        row._choice = nil
        clearLabel(row.word)
        call(row, "Hide")
    end
    call(popup, "ClearAllPoints")
    call(popup, "SetPoint", "TOPLEFT", list or header, list and "TOPLEFT" or "BOTTOMLEFT", 0, 0)
    call(popup, "SetWidth", width)
    call(popup, "SetHeight", math.max(1, visible) * height)
    call(list, "Hide")
    call(popup, "Show")
    call(popup, "Raise")
end

-- A drag released over the list lands in the add box: the rows own the mouse, so
-- each recycled row, and the list itself, hands the cursor's item over.
function own.hookDrops(view)
    local list, drop = view.list, view.header and view.header.drop
    if type(list) ~= "table" or drop == nil then return end
    local frames = { list }
    if type(list.Frames) == "function" then
        local ok, rows = pcall(list.Frames, list)
        if ok and type(rows) == "table" then
            for _, row in ipairs(rows) do frames[#frames + 1] = row end
        end
    end
    for _, frame in ipairs(frames) do
        if type(frame) == "table" and not frame._shopDropHooked
            and type(frame.HookScript) == "function" then
            frame._shopDropHooked = true
            pcall(frame.HookScript, frame, "OnReceiveDrag", function()
                drop:TakeCursorItem()
            end)
        end
    end
end

local function clearDetail(detail)
    own.clearEditor(detail)
    clearBlock(detail.listName)
    if detail.alsoOn ~= nil then
        -- The words and the hover's lines both: a hidden row is still on the tree.
        clearLabel(detail.alsoOn.words)
        detail.alsoOn._said, detail.alsoOn._names = nil, nil
    end
    detail._alsoLive = false
    clearLabel(detail.quantity)
    clearLabel(detail.stock)
    clearLabel(detail.remaining)
    clearLabel(detail.capLabel)
    if type(detail.capSource) == "table" and type(detail.capSource.SetLegend) == "function" then
        detail.capSource:SetLegend(nil)
    else
        clearLabel(detail.capSource)
    end
    clearMoney(detail.cap)
    clearLabel(detail.ceilingLabel)
    clearMoney(detail.ceiling)
    setShown(detail.ceilingLabel, false)
    setShown(detail.ceiling, false)
    clearBlock(detail.outcome)
    clearBlock(detail.quoteLine)
    if detail.loadPage ~= nil then clearLabel(detail.loadPage.word) end
    bindItem(detail.item, nil, nil)
    detail._bandLive, detail._capCopper, detail._listNameLive = false, nil, false
    clearBand(detail)
    -- The editor's row is NOT hidden here and shown again by the paint: hiding the
    -- row takes the keyboard from the box the player is typing in. paintView shows
    -- or hides it once, for the state it paints.
    for _, region in ipairs(detail._shopRegions or {}) do
        if region ~= detail.editRow then setShown(region, false) end
    end
    clearBarContext(detail.bar)
    -- A difference this file drew itself (own.paintGoneStop) comes down with the
    -- paint that drew it; one a press in review drew is that press's to take down.
    if detail._stopDiff then
        detail._stopDiff = nil
        call(detail.bar, "ClearDiff")
    end
end

-- The other lists the same item is on, as one clause, or nil: the same item on a
-- synced list and on one of the player's own is two rows with two caps and two
-- counts, never summed, and the player is told so rather than left to find it.
function own.alsoOn(task, itemId)
    if itemId == nil then return nil end
    local names, seen = {}, {}
    for _, other in ipairs(scopedTasks()) do
        if other ~= task and other.listKey ~= task.listKey then
            local otherItem = isLocal(other) and other.itemId or itemIdFor(other.taskUid)
            if otherItem == itemId then
                local name = isLocal(other) and other.listName or TEXT.syncedLists()
                if not seen[name] then
                    seen[name] = true
                    names[#names + 1] = name
                end
            end
        end
    end
    if #names == 0 then return nil end
    -- One other list by name and a count for the rest (shopping-12): every name
    -- joined ran a single cut line three times past the pane. The names themselves
    -- are answered too, for the line's hover.
    if #names == 1 then return TEXT.alsoOn(names[1]), names end
    return TEXT.alsoOnMore(names[1], #names - 1), names
end

local function paintIdentity(detail, task, action, itemId)
    setShown(detail.item, true)
    bindItem(detail.item, itemId, task.title)
    -- The list name is website-authored text off disk — or the player's own — so it
    -- takes the untrusted path, the boundary every file-borne string crosses before
    -- it reaches a FontString.
    local listText
    if isLocal(task) then
        listText = TEXT.onList(task.listName)
    elseif type(action) == "table" and type(action.listName) == "string" then
        listText = action.listName
    end
    if listText ~= nil then
        detail.listName:SetUntrusted(listText)
        detail._listNameLive = true
    end
    -- The other lists it is on, on the line under that one: other lists' names are
    -- off disk too, so the line and every line of its hover take the same boundary.
    local also, names = own.alsoOn(task, itemId)
    local alsoRow = detail.alsoOn
    if also ~= nil and alsoRow ~= nil and alsoRow.words ~= nil then
        alsoRow.words:SetUntrusted(also)
        alsoRow._said = own.safeText(also)
        local safe = {}
        for _, name in ipairs(names) do safe[#safe + 1] = own.safeText(name) end
        alsoRow._names = safe
        -- One other list is the whole of what the hover would say: no hover then.
        own.setHover(alsoRow, #names > 1)
        detail._alsoLive = true
    end
    setShown(detail.identity, true)
    local wanted, done = requestedOf(task), doneOf(task)
    setResolver(detail.quantity, function() return TEXT.quantity(done, wanted) end)
    local remaining = BBB:ShoppingRemaining(task)
    if remaining ~= nil then
        setResolver(detail.remaining, function() return TEXT.remaining(remaining) end)
    end
    -- The player's own bags and bank, read at paint time: display, and NEVER an
    -- automatic reduction — the server owns `requestedQty`.
    local count = stockCount(task)
    if count ~= nil then
        setResolver(detail.stock, function() return TEXT.stock(count) end)
    end
end

-- Returns the cap in copper, so the band can render the headroom column without
-- asking the plan choke for a second validated copy of the same block.
local function paintCap(detail, taskUid)
    local copper, name, asOf = BBB:ShoppingCap(taskUid)
    if copper == nil then return nil end
    setShown(detail.capRow, true)
    setResolver(detail.capLabel, TEXT.capLabel)
    if type(detail.cap) == "table" and type(detail.cap.SetCopper) == "function" then
        detail.cap:SetCopper(copper)
    end
    -- The legend entry's name and its asOf, as the task list carries them; the chip
    -- says the source in the player's words and the age in the shared form, and a
    -- custom source's own name through the sanitized route. Both come from the plan,
    -- never from a price accessor: this file calls none for a plan row.
    if type(name) == "string" and type(detail.capSource) == "table"
        and type(detail.capSource.SetLegend) == "function" then
        detail.capSource:SetLegend(name, asOf)
    end
    local ceiling = own.ceilingOf(BBB:ShoppingAction(taskUid))
    if ceiling ~= nil then
        setResolver(detail.ceilingLabel, TEXT.ceilingLabel)
        detail.ceiling:SetCopper(ceiling)
        setShown(detail.ceilingLabel, true)
        setShown(detail.ceiling, true)
    end
    return copper
end

-- The two stock presses. The reduce caption is STATIC and the number sits beside it
-- on the stock line: a caption carrying the count would flicker while a player
-- loots. The reduce press is offered only where the client answers a count above
-- zero — a press over a number we could not read, or over none in the bags, is an
-- affordance that does nothing.
local function paintStockPresses(detail, task)
    setShown(detail.stockRow, true)
    if (stockCount(task) or 0) > 0 then
        call(detail.reduce, "Refresh")
        call(detail.reduce, "Show")
    end
    call(detail.alreadyStocked, "Refresh")
    call(detail.alreadyStocked, "Show")
end

-- WHICH LANE THIS ROW BELONGS TO, decided by the CLIENT and never by the flavor: the
-- generation from `BBB:AuctionGeneration()` and the class off the row the search read
-- on this same client. AHBuy.lua asks both again inside the click.
local function isCommodityRow(row)
    if type(row) ~= "table" or row.commodity ~= true then return false end
    return ask("AuctionGeneration") == "modern"
end

-- THE ROWS THE BAND DRAWS. The reading's own — except while a commodity purchase
-- stands for the task on the pane. A commodity row is a price TIER: its count is what
-- is listed at that price and its total the whole tier's cost, neither of which is
-- what "Complete purchase" pays, since the fill is the remainder swept across tiers
-- at or under the cap. So while the lane holds a purchase, the band is that purchase
-- alone: its quantity, what it costs each on average, and its total — the server's
-- quote once it has answered, the lane's estimate before (the quote line says which).
function own.bandEntries()
    local band = BBB:ShoppingListingBand()
    local first = band[1]
    if first == nil or not isCommodityRow(first) then return band end
    local quote = ask("AHBuyQuote")
    local task = taskByUid(selected)
    if type(quote) ~= "table" or task == nil or quote.taskUid ~= task.taskUid
        or quote.taskRevision ~= task.revision or quote.reason == "quote_expired" then
        return band
    end
    local quantity = tonumber(quote.quantity)
    local total = (quote.totalSource == "quote" and tonumber(quote.totalCopper))
        or tonumber(quote.estimateCopper) or tonumber(quote.agreedCopper)
    if quantity == nil or quantity <= 0 or total == nil then return band end
    return { { count = quantity, buyoutCopper = total, commodity = true, purchase = true } }
end

-- The bar's presses, swapped only when they change: `SetPrimary` re-attaches the
-- press, and a re-attach of the SAME press would redraw its state over the stop the
-- surface just wrote (rule 7).
local function setPrimary(bar, button)
    if type(bar) ~= "table" or bar:Primary() == button then return end
    bar:SetPrimary(button)
end

local function setSecondary(bar, button)
    if type(bar) ~= "table" then return end
    if button ~= nil then call(button, "Show") end
    if bar:Secondary() == button then return end
    bar:SetSecondary(button)
end

local function setTertiary(bar, first, second)
    if type(bar) ~= "table" then return end
    local wanted = {}
    if first ~= nil then wanted[#wanted + 1] = first end
    if second ~= nil then wanted[#wanted + 1] = second end
    for _, button in ipairs(wanted) do call(button, "Show") end
    local current = bar:Tertiaries()
    local same = #current == #wanted
    for index = 1, #wanted do
        if current[index] ~= wanted[index] then same = false end
    end
    if same then return end
    bar:SetTertiary(#wanted > 0 and wanted or nil)
end

-- THE COUNTDOWN KEEPS TIME. The quote line says how many seconds the server's figure
-- has left, and a number drawn once is a number that is wrong a second later — so
-- while a quote with a deadline stands, the line alone is redrawn once a second, and
-- the quote running out repaints the pane (the press goes back to click one). It
-- redraws a sentence and arms nothing.
local quoteTicking = false
local quoteTick

local function armQuoteTick()
    if quoteTicking then return end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    if pcall(timer.After, 1, quoteTick) then quoteTicking = true end
end

-- The standing quote, rendered between the two presses. Nothing here arms anything:
-- click two is the player's, and this is what they read before making it.
local function paintQuote(detail, task)
    local quote = ask("AHBuyQuote")
    -- ONE TASK'S NUMBERS ON ONE TASK'S PANE, AND ONE REVISION OF IT: the client holds
    -- a single purchase and the surface can be showing another task by the time it
    -- is asked.
    if type(quote) ~= "table" or type(task) ~= "table"
        or quote.taskUid ~= task.taskUid or quote.taskRevision ~= task.revision then
        quoteShown = nil
        return nil
    end
    local quantity = tonumber(quote.quantity) or 0
    local total = tonumber(quote.totalCopper)
    if total ~= nil and quote.totalSource == "quote" then
        local seconds = tonumber(quote.expiresIn)
        if seconds ~= nil then seconds = math.max(0, math.floor(seconds)) end
        detail.quoteLine:SetResolver(function()
            return TEXT.quoteServer(quantity, total, seconds)
        end)
        -- ONLY WHAT IS ON SCREEN reaches click two, and only the SERVER's figure.
        quoteShown = { taskUid = quote.taskUid, quantity = quantity, totalCopper = total }
        if seconds ~= nil and seconds > 0 then armQuoteTick() end
    else
        local estimate = tonumber(quote.estimateCopper) or tonumber(quote.agreedCopper)
        detail.quoteLine:SetResolver(function()
            return TEXT.quoteEstimate(quantity, estimate)
        end)
        quoteShown = nil
    end
    setShown(detail.quoteLine, true)
    return quote
end

quoteTick = function()
    quoteTicking = false
    local task = taskByUid(selected)
    local quote = ask("AHBuyQuote")
    if task == nil or type(quote) ~= "table" or quote.taskUid ~= task.taskUid then return end
    if quote.reason == "quote_expired" then
        scheduleRefresh()
        return
    end
    for _, view in ipairs(views) do
        if type(view.detail) == "table" and viewIsVisible(view) then
            pcall(paintQuote, view.detail, task)
        end
    end
end

-- Arm the lane's own purchase affordance, and ANSWER THE CONTROL NOW IN THE PRIMARY
-- SLOT — nil where nothing is.
--
-- A PRESS IN FLIGHT OR SHOWING A STOP IS NEVER RE-ARMED (A8-2, A5-5, rule 7). One
-- incidental repaint used to call `SetContext` on a PENDING Buy button, which voided
-- the observation window of the purchase in flight and put "Buy next" back one click
-- away from a second purchase.
local function armBuy(detail, task)
    local bar = detail.bar
    local row = BBB:ShoppingListing()
    if row == nil then return nil end
    -- One lane arms, the other is taken off the task: two live buttons over one
    -- taskUid is two hardware events aimed at one purchase.
    local commodity = isCommodityRow(row)
    local armed = commodity and detail.buyCommodity or detail.buy
    local other = commodity and detail.buy or detail.buyCommodity
    if busy(other) then
        -- The other lane's press is still busy: it keeps the slot until it settles.
        setPrimary(bar, other)
        paintQuote(detail, task)
        return other
    end
    releaseBuy(other)
    if type(armed) ~= "table" or type(armed.SetContext) ~= "function" then
        return nil
    end
    setPrimary(bar, armed)
    if busy(armed) then
        -- Pending, showing a stop, or standing at stage two over the quote the client
        -- is holding: the context it opened with is the one it keeps.
        paintQuote(detail, task)
        return armed
    end
    local ctx = {
        taskUid = task.taskUid,
        -- THE READING THIS PANE IS SHOWING, in the frame clock the widget's
        -- freshness belt compares against. Not the arming instant: a repaint over an
        -- old snapshot must stay old, or the belt would reset itself every repaint.
        asOf = tonumber(snapshot and snapshot.at),
        -- The purse when that reading was taken, for a funds stop to show beside the
        -- purse at the press.
        fundsAtRead = tonumber(snapshot and snapshot.funds),
        -- The press this context arms, so the lane's verdict on the purchase it sends
        -- can be told to it.
        button = armed,
        -- The acknowledgements already pressed for THIS listing ride on the request:
        -- they are the only route into AHBuy.lua's checks 7 and 8a.
        request = withAcks(task, row, {
            taskUid = task.taskUid,
            taskRevision = task.revision,
            row = row,
            -- A line on the player's own list rides the LOCAL lane, carrying the two
            -- figures this pane showed, so an edit under the press stops it and names
            -- what moved (AHBuy.lua's `list_changed`).
            lane = isLocal(task) and "local" or nil,
            lineQty = isLocal(task) and task.requestedQty or nil,
            lineCap = isLocal(task) and task.capCopper or nil,
        }),
    }
    own.offerTry(armed)
    pcall(armed.SetContext, armed, ctx)
    -- A quote can outlive the stage that opened it, so the line is painted from the
    -- lane's own answer on every paint.
    paintQuote(detail, task)
    return armed
end

-- The bar's context line: the numbers of the action the primary will take, and
-- nothing else (spec 2026-09-22 section 2.4; the section 4.2 fence).
local function paintContext(bar, itemId, count, unit, total)
    if type(bar) ~= "table" or type(bar.SetContext) ~= "function" then return end
    local ctx = { item = itemId }
    if type(count) == "number" then
        ctx.qtyResolver = function() return ("%d"):format(count) end
    end
    ctx.unit = unit
    ctx.total = total
    bar:SetContext(ctx)
end

-- The stop the bar keeps saying, for the task on the pane.
local function stopFor(task)
    if stop == nil or task == nil or stop.taskUid ~= task.taskUid then return nil end
    return stop
end

-- The lane's sentence wherever it carries more than the catalog's: a page number,
-- both figures of a rise, or a word the catalog has no reason for. nil where the
-- catalog's own reason sentence is already the right one.
local function stopSentence(current)
    local reason, detail = current.reason, current.detail
    local ceilingStop = reason == "cap_exceeded" and type(detail) == "table"
        and detail.field == "maxTotal"
    if UI.ShoppingDiffReason(reason, detail) ~= nil and reason ~= "quote_changed"
        and reason ~= "listing_moved" and not current.fundsNeverCovered
        and not ceilingStop then
        return nil
    end
    local text = ask("AHBuyRefusalText", reason, detail)
    if type(text) ~= "string" or text == "" then return nil end
    return function() return text end
end

-- Paint the standing stop onto the bar: its sentence, and the press that clears it.
local function paintStopOn(view, task)
    local detail = view.detail
    local bar = detail.bar
    local current = stopFor(task)
    if current == nil or type(bar) ~= "table" then return false end
    if call(bar:Primary(), "Phase") ~= "review" then return false end
    if current.ack ~= nil then
        local question = ackQuestion(ackPromptLive())
        if question == nil then return false end
        -- A question is not a difference: the panel comes down and the question takes
        -- the state line, with its answer as the secondary press.
        call(bar, "ClearDiff")
        bar:SetState("guided", { becauseResolver = question })
        if current.ack == ACK.overDelivery then
            call(detail.ack, "SetKey", "SHOP_ACK_OVER_DELIVERY", "Buy the whole stack anyway")
        else
            call(detail.ack, "SetKey", "SHOP_ACK_CAP_STALE", "Use this older max price anyway")
        end
        setSecondary(bar, detail.ack)
        return true
    end
    local sentence = stopSentence(current)
    local refusal = current.detail
    if current.reason == "wrong_page" and type(refusal) == "table"
        and refusal.tracked ~= false and refusal.loaded ~= nil
        and tonumber(refusal.page) ~= nil and detail.loadPage ~= nil then
        -- No field moved: the listing sits on a page the client is not holding, so
        -- the difference panel would stand EMPTY with a Review press of its own
        -- beside the bar's. It comes down; the state line says which page, and the
        -- press that loads it is the secondary.
        local page = tonumber(refusal.page)
        call(bar, "ClearDiff")
        setResolver(detail.loadPage.word, function() return TEXT.loadPage(page) end)
        setSecondary(bar, detail.loadPage)
    end
    if sentence ~= nil then
        -- A purse that never held the cost is not something that changed: the stop is
        -- titled for what it is, over the lane's cost-against-purse sentence.
        bar:SetState("review", { becauseResolver = sentence,
            titleResolver = current.fundsNeverCovered and TEXT.fundsShortTitle or nil })
    end
    if current.readingGone then
        -- The review cannot pass: the row it would re-check is gone with the reading.
        -- Its press greys, saying so on the hover, and Search this item beside it is
        -- the next step; the difference stays drawn until the player takes it.
        call(bar:Primary(), "SetReason", "AH_BUY_LISTING_MOVED",
            "that listing changed while you were reading it; search again")
    end
    return true
end

-- A STOP THAT TOOK THE READING WITH IT, OVER A PRESS THAT HAS ALREADY ENDED. Click
-- two of a commodity purchase is refused `listing_moved` when the server's total is
-- one the rows cannot explain, and that press ends `failed` rather than standing in
-- review (the widget holds only `quote_changed`), so paintStopOn, which speaks for a
-- press in review, has nothing to speak for. The bar says the stop itself: the lane's
-- sentence, titled by what moved, and the difference the lane named, drawn by this
-- file and taken down by the next paint (clearDetail). The greyed press beside it
-- carries the same reason, and Search this item is the next step (auction-2).
function own.paintGoneStop(view, task)
    local detail = view.detail
    local bar = detail and detail.bar
    local current = stopFor(task)
    if current == nil or not current.readingGone or type(bar) ~= "table" then
        return false
    end
    if type(current.diff) == "table" and call(bar, "ShowDiff", current.diff) == true then
        detail._stopDiff = true
    end
    bar:SetState("review", { becauseResolver = stopSentence(current) })
    return true
end

-- A refusal the bar keeps saying after its press re-armed.
local function paintNoticeOn(view, task)
    if notice == nil or task == nil or notice.taskUid ~= task.taskUid then return false end
    local bar = view.detail.bar
    if type(bar) ~= "table" then return false end
    local phase = call(bar:Primary(), "Phase")
    if phase == "pending" or phase == "blizzard_confirm" or phase == "review" then
        return false
    end
    -- The one-attempt word expires with the attempt it waited on.
    if notice.code == "awaiting_client_confirmation" then
        local state = ask("AHBuyState")
        if type(state) == "table" and state.observing ~= true then
            notice = nil
            return false
        end
    end
    -- Three kinds, each in the lane's own vocabulary: a purchase it confirmed, one
    -- the house did not complete, and a press it refused before any money moved.
    local kind, code = notice.kind, notice.code
    local state, text
    if kind == "confirmed" then
        state, text = "done", ask("AHBuyOutcomeText", "confirmed")
    elseif kind == "failure" then
        state = code == "protection_refused" and "refused" or "disarmed"
        text = ask("AHBuyFailureText", code)
    else
        state, text = "disarmed", ask("AHBuyRefusalText", code)
    end
    text = type(text) == "string" and text or ""
    bar:SetState(state, { becauseResolver = function() return text end })
    return true
end

-- The bar in state (d): no purchase press at all, the attempt's own facts on the
-- context line, and the lane's sentence under the not-confirmed title.
--
-- ANOTHER CHARACTER'S ATTEMPT gets no "I checked" press: only the character that
-- made it can check its bags and mail, and a press here once deleted the row that
-- character's buyer invoice was still to confirm. The sentence names whose purchase
-- the row waits on instead.
local function paintUnconfirmed(detail, itemId)
    local bar = detail.bar
    local held = outstandingAttempt()
    local elsewhere = held == nil and own.attemptElsewhere() or nil
    releaseBuy(detail.buy)
    releaseBuy(detail.buyCommodity)
    setPrimary(bar, nil)
    setSecondary(bar, nil)
    setTertiary(bar, nil)
    local shown = held or elsewhere
    if shown ~= nil then
        paintContext(bar, itemId, tonumber(shown.count), nil, tonumber(shown.buyoutCopper))
    end
    if elsewhere ~= nil then
        local character = elsewhere.character
        bar:SetState("unknown", { becauseResolver = function()
            local said = ask("AHBuyUnconfirmedElsewhereText", character)
            return type(said) == "string" and said or ""
        end })
        return
    end
    bar:SetState("unknown", { becauseResolver = function()
        return ask("AHBuyOutcomeText", "unknown")
            or label("AH_BUY_UNCONFIRMED", "the purchase could not be confirmed; check your bags and mail")
    end })
    setShown(detail.tryRow, true)
    call(detail.tryAgain, "Refresh")
    call(detail.tryAgain, "Show")
end

-- THE LATCH FOLLOWS THE LANE. A press that closed `unknown` latched its task
-- review-only until something observes what happened, and the lane is what observes
-- it: its buyer-invoice match or the "I checked" press retires the attempt, and an
-- attempt it settled itself left none. Past state (d) the lane holds no unsettled
-- attempt for the task at this market, so a latch still standing there is one
-- nothing would clear: the invoice route left the task's Buy in review for the rest
-- of the session, under a sentence saying the game never answered, while the lane
-- had booked the purchase. An attempt the lane is still observing keeps it.
function own.releaseSettledLatch(uid)
    if type(UI.IsUnknownLatched) ~= "function" or not UI.IsUnknownLatched(uid) then
        return
    end
    local lane = ask("AHBuyState")
    if type(lane) == "table" and type(lane.attempt) == "table"
        and lane.attempt.taskUid == uid then
        return
    end
    pcall(UI.ClearUnknownLatch, uid)
end

-- A purchase press with nothing to arm, greyed and saying why. A press whose caption
-- still names a state it left (stale, review, the completing caption) is kept off the
-- bar instead: `Disarm` keeps the caption it was given, and "These numbers are out of
-- date" over a task nobody has searched for is a sentence about something else.
local function paintIdlePress(detail, bar, reasonKey, reasonFallback)
    local primary = detail.buy
    if busy(detail.buyCommodity) then primary = detail.buyCommodity end
    if not busy(primary) then
        releaseBuy(detail.buy)
        releaseBuy(detail.buyCommodity)
        local opening = type(UI.ConfirmCaption) == "function"
            and UI.ConfirmCaption("BUY_NEXT") or nil
        local isButton = type(primary) == "table" and type(primary.Stage) == "function"
        if isButton and opening ~= nil and primary:GetText() ~= opening then
            setPrimary(bar, nil)
            return nil
        end
    end
    setPrimary(bar, primary)
    if not busy(primary) and type(primary) == "table"
        and type(primary.SetReason) == "function" then
        primary:SetReason(reasonKey, reasonFallback)
    end
    -- A guided row has no press of its own to grey; its try press is offered again
    -- here, and a paint that has nothing to buy greys it after (own.standDownTry).
    if not busy(primary) then own.offerTry(primary) end
    return primary
end

-- NOTHING TO BUY, SO NOTHING TO ENABLE (shopping-3). On the guided house the bar's
-- primary is the guided row, whose only press is "Enable Buy next": it records which
-- call the next attempt may make and buys nothing. Beside "open the auction house
-- first", a line with no max price or a reading with nothing at the max price, it was
-- the one bright press on the bar while Search this item stood greyed — a fix no
-- press makes. It is greyed there, with the same reason Search carries on its hover,
-- like every other press with nothing to do; the next paint that has a row to buy
-- offers it again (paintIdlePress, armBuy). Greyed rather than taken down: a bar whose
-- second row lost its only press re-laid its state line around the gap on every pass.
function own.standDownTry(primary, reasonKey, reasonFallback)
    if type(primary) ~= "table" or type(primary.SetReason) == "function" then return end
    local try = primary.tryMechanism
    if type(try) ~= "table" then return end
    call(try.press, "SetReason", reasonKey, reasonFallback)
end

-- The try press offered again, where there is something to buy.
function own.offerTry(primary)
    if type(primary) ~= "table" or type(primary.SetReason) == "function" then return end
    local try = primary.tryMechanism
    if type(try) ~= "table" then return end
    call(try.press, "SetReason", nil)
end

local function paintView(view)
    local detail = view.detail
    if type(detail) ~= "table" then return false end
    paintCount = paintCount + 1
    clearDetail(detail)
    view.marketShown = false
    local bar = detail.bar

    local state = BBB:ShoppingRenderState()
    local task = taskByUid(selected)
    -- The editor's row, shown or hidden ONCE per paint (clearDetail leaves it be): a
    -- local line in states (b) and (c) has it, every other state does not.
    local editing = task ~= nil and isLocal(task) and state ~= "idle" and state ~= "unconfirmed"
    if not editing then
        own.editorKey = nil
        setShown(detail.editRow, false)
    end

    if state == "idle" or task == nil then
        -- STATE (a). Status only, and no number of any kind: an unselected surface has
        -- no in-flight action to attribute a figure to. The bar comes down with its
        -- presses and its words; a press still waiting on the game keeps its own
        -- window, it is only off the screen.
        if #provider.rows == 0 then
            -- The list's own empty view says so (`emptyListModel`), under the shell's
            -- shared title and next step; the same sentence twice, a pane apart,
            -- would read as two different emptinesses.
            setShown(detail.state, false)
        else
            -- A list of the player's own names its rows as items; a synced list, or
            -- every list with a synced task on it, keeps the task's word.
            local ownOnly = true
            for _, row in ipairs(provider.rows) do
                if not isLocal(row) then ownOnly = false break end
            end
            call(detail.state, "Set", "empty", {
                titleResolver = TEXT.pickTitle,
                becauseResolver = ownOnly and TEXT.pickLine or TEXT.pick,
            })
            setShown(detail.state, true)
        end
        releaseBuy(detail.buy)
        releaseBuy(detail.buyCommodity)
        -- Idle clears the bar's own title and sentence (UI.ActionBar's SetState).
        call(bar, "SetState", "idle")
        setShown(bar, false)
        return true
    end
    setShown(bar, true)

    local action, refusal = BBB:ShoppingAction(task.taskUid)
    local itemId = itemIdFor(task.taskUid)
    paintIdentity(detail, task, action, itemId)

    if state == "unconfirmed" then
        -- STATE (d). The outstanding attempt's own facts and NO directly-armed Buy:
        -- re-arming normally lets the player pay twice for something they may already
        -- have bought, and disarming permanently strands a genuinely failed one.
        paintUnconfirmed(detail, itemId)
        return true
    end
    own.releaseSettledLatch(task.taskUid)

    -- The two stock presses ride states (b) and (c) alike: both describe a task the
    -- player is working, and neither press is economic. A line on the player's own
    -- list has its EDITOR there instead — its quantity and its max price are theirs to
    -- change — and the market line for its item, each figure with its source and age.
    local localLine = isLocal(task)
    if localLine then
        view.marketShown = own.paintEditor(detail, task)
    else
        paintStockPresses(detail, task)
    end
    call(detail.search, "Refresh")
    -- Takes a press again on every paint: the house-closed branch below greys it for
    -- as long as that is still true, and nothing else would ungrey it once the house
    -- opens under a pane that was painted away from it.
    call(detail.search, "SetReason", nil)
    call(detail.searchAgain, "Refresh")
    -- A local line with an unsaved edit, no max price, or bought in full arms
    -- nothing: the greyed press says which. The draft comes first — the numbers in
    -- the boxes are not yet the numbers a purchase would be bounded by.
    local block = nil
    if localLine then
        -- What this paint drew the press from, so a keystroke repaints only when it
        -- changes the answer.
        own.draftSeen = own.draftSignature()
        local capBox = own.capDraftKey == task.taskUid and own.capDraftBox or nil
        if capBox ~= nil and (own.capRefused or not capBox:IsValid()) then
            -- An amount Enter could not save: the reason is under the box, and the
            -- press waits on the player fixing it, not on another Enter.
            block = { "SHOP_BUY_CAP_REFUSED", "Fix the max price in the box first." }
        elseif own.draftPending(task.taskUid) then
            block = { "SHOP_BUY_DRAFT", "Press Enter to save your changes first." }
        elseif task.capCopper == nil then
            block = { "SHOP_BUY_CAP_MISSING", "Set a max price for this line first." }
        elseif (tonumber(task.remaining) or 0) <= 0 then
            block = { "SHOP_BUY_LINE_DONE", "Everything on this line is bought. Raise the"
                .. " quantity or press Reset bought." }
        end
    else
        -- A plan row the lane will never arm. Nothing the player does here changes
        -- that, so the search press is greyed with the same sentence: a search would
        -- rank listings for a purchase that cannot happen.
        block = own.planBlock(task, action)
        if block ~= nil then call(detail.search, "SetReason", block[1], block[2]) end
    end
    -- Search this item holds the secondary slot until a row is armed. Then Buy next's
    -- own numbers (the item, and what it will pay) need row 1: beside a secondary the
    -- context line fell under its minimum and dropped every figure, so Search moves
    -- down beside Skip. Skip is offered only where there is a row to skip to.
    local armedRow = state == "active" and block == nil and BBB:ShoppingListing()
        or nil
    local skip = own.nextUid() ~= nil and detail.skip or nil
    if armedRow ~= nil then
        setSecondary(bar, nil)
        setTertiary(bar, detail.searchAgain, skip)
    else
        setSecondary(bar, detail.search)
        setTertiary(bar, state == "active" and skip or nil)
    end

    if state == "active" then
        -- STATE (c). The task's own attributed numbers, and the current auction-house
        -- response backing the action the player is about to take. A local line's cap
        -- is on its editor, where the player set it.
        if localLine then
            detail._capCopper = task.capCopper
        else
            detail._capCopper = paintCap(detail, task.taskUid)
        end
        local band = own.bandEntries()
        detail._bandLive = #band > 0
        setShown(detail.bandFrame, #band > 0)
        -- Filled here as well as by the layout, against the last layout's width and
        -- rows (the declared width before the first): the layout re-fits both to the
        -- pane it measures, and a pane the client has not sized yet still shows the
        -- action it is about to take.
        fitColumns(detail, view.detailWidth or UI.SHOPPING_DETAIL_MIN_WIDTH)
        setBandRows(detail, math.min(#band, view.bandRows or (view.mode == "compact"
            and LAYOUT.COMPACT_BAND_ROWS or UI.SHOPPING_LISTING_ROWS)))
        fillBand(detail)
        local row = BBB:ShoppingListing()
        if block ~= nil then
            -- The listing is on the pane — it is what the player sets a cap from — and
            -- the purchase press stays greyed until there is one, saying why.
            detail.outcome:SetResolver(own.blockText(block))
            setShown(detail.outcome, true)
            own.standDownTry(paintIdlePress(detail, bar, block[1], block[2]), block[1], block[2])
            bar:SetState("idle")
            if not paintStopOn(view, task) then paintNoticeOn(view, task) end
            return true
        end
        local armed = viewIsVisible(view) and armBuy(detail, task) or nil
        if row == nil then
            -- A search that read the listing and found nothing to arm: the reading's
            -- own sentence, and the purchase press greyed rather than hidden.
            local result = snapshot and snapshot.result
            local said = ask("AHSearchOutcomeText", result) or ask("AHSearchCoverageText", result)
            local ceiling = own.ceilingOf(action)
            if ceiling ~= nil and type(result) == "table" then
                for _, entry in ipairs(result.overCap or {}) do
                    if entry.overCeiling then
                        -- Only a whole listing may say no listing fits: a sample
                        -- says it of the listings it read.
                        said = result.whole == true and TEXT.overCeiling(ceiling)
                            or TEXT.overCeilingSample(ceiling)
                        break
                    end
                end
            end
            if type(said) == "string" and said ~= "" then
                detail.outcome:SetResolver(function() return said end)
                setShown(detail.outcome, true)
            end
            -- The greyed press says only what the reading licenses. "Nothing is listed
            -- at your max price" is the sold-out claim (the whole listing, or a sorted
            -- sample holding our item); any other reading with nothing to buy is
            -- partial and says so. Each in a sentence of its own (TEXT.idle), not the
            -- status column's one-word chip.
            if type(result) == "table" and result.soldOut == true then
                own.standDownTry(paintIdlePress(detail, bar, "SHOP_BUY_NONE_AT_MAX",
                    "Nothing is listed at your max price."), "SHOP_BUY_NONE_AT_MAX",
                    "Nothing is listed at your max price.")
            else
                own.standDownTry(paintIdlePress(detail, bar, "SHOP_BUY_PARTIAL",
                    "Only part of the listings was checked."), "SHOP_BUY_PARTIAL",
                    "Only part of the listings was checked.")
            end
            bar:SetState("idle")
        else
            -- The context line: what the armed press will buy, and for how much.
            local ctx = type(armed) == "table" and call(armed, "Context") or nil
            local target = type(ctx) == "table" and type(ctx.request) == "table"
                and ctx.request.row or row
            if isCommodityRow(target) then
                local quote = ask("AHBuyQuote")
                if type(quote) == "table" and quote.taskUid == task.taskUid
                    and quote.totalSource == "quote" then
                    paintContext(bar, itemId, tonumber(quote.quantity), nil,
                        tonumber(quote.totalCopper))
                else
                    paintContext(bar, itemId, BBB:ShoppingRemaining(task), nil, nil)
                end
            else
                paintContext(bar, itemId, tonumber(target.count), unitOf(target),
                    tonumber(target.buyoutCopper))
            end
        end
        -- The lane's own word for a standing quote the press cannot pay yet, said
        -- BEFORE the press rather than after it: a rise with both figures, a cap the
        -- quote breaks, a throttle still catching up, the listings being read again.
        -- The last two are waits on the game rather than stops for the player.
        local quote = ask("AHBuyQuote")
        local phase = call(bar:Primary(), "Phase")
        if type(quote) == "table" and quote.taskUid == task.taskUid
            and quote.armed ~= true and quote.totalCopper ~= nil and phase == "armed" then
            local reason, reasonDetail = quote.reason, quote.reasonDetail
            local kind = (reason == "throttle_not_ready" or reason == "listing_rechecking")
                and "pending" or "review"
            bar:SetState(kind, { becauseResolver = function()
                return TEXT.quoteBlocked(reason, reasonDetail)
            end })
        end
        -- LAST, because a standing stop or notice outranks the lines above: the press
        -- they describe cannot fire until it is cleared.
        if not paintStopOn(view, task) then paintNoticeOn(view, task) end
        return true
    end

    -- STATE (b). Identity and quantity, and NO cap, price or market figure: the cap is
    -- a price carrying plan-delivered market attribution and it waits for the search
    -- the player asked for. The purchase press is shown greyed, saying so.
    local outcomeText = BBB:ShoppingIsSkipped(task.taskUid) and TEXT.skipped
        or TEXT.notSearched
    -- A local line with no max price, or bought in full, says so where the player
    -- reads, not only on the greyed press's hover.
    if block ~= nil then
        outcomeText = own.blockText(block)
    end
    -- Under a stop that took the reading with it, the bar already says to search
    -- again; "not searched yet" beside it would say something else.
    local gone = stopFor(task)
    gone = (gone ~= nil and gone.readingGone and block == nil) and gone or nil
    if gone == nil then
        detail.outcome:SetResolver(outcomeText)
        setShown(detail.outcome, true)
    end
    -- No context line: it carries the in-flight action's own numbers, and there is
    -- none before a search. The count it would repeat is on the identity line. The
    -- greyed press says why in the stop's own words while one stands.
    local reasonKey, reasonFallback = "SHOP_NOT_SEARCHED", "Not searched yet."
    if block ~= nil then
        reasonKey, reasonFallback = block[1], block[2]
    elseif gone ~= nil then
        reasonKey, reasonFallback = "AH_BUY_LISTING_MOVED",
            "that listing changed while you were reading it; search again"
    end
    local primary = paintIdlePress(detail, bar, reasonKey, reasonFallback)
    if block ~= nil then own.standDownTry(primary, block[1], block[2]) end
    if busy(primary) then
        -- A stop that took the reading with it (a listing that moved) stands over a
        -- pane with no reading: its sentence and its greyed review stay said.
        paintStopOn(view, task)
        return true
    end
    if localLine and refusal == "local_line" then
        -- A local line has no plan block to be refused; the house is asked directly.
        local _, why = ask("AHReady", "buy")
        if why == "ah_closed" then action, refusal = nil, "house_closed" end
    end
    if searchingUid == task.taskUid then
        bar:SetState("pending", { becauseResolver = TEXT.searching })
    elseif type(snapshot) == "table" and snapshot.taskUid == task.taskUid
        and snapshot.refusal ~= nil then
        -- A search that could not run, in the first vocabulary with a sentence for it.
        local said = searchRefusalText(snapshot.refusal, snapshot.cause)
        if said ~= nil then
            bar:SetState("disarmed", { becauseResolver = function() return said end })
        else
            bar:SetState("disarmed")
        end
    elseif action == nil and refusal == "house_closed" then
        -- Away from the auction house the search press cannot run. The bar's state
        -- line says where the player has to be: a greyed press's reason shows only
        -- on its hover, which left the pane saying nothing at all.
        call(detail.search, "SetReason", "AH_BUY_AH_CLOSED", "open the auction house first")
        own.standDownTry(primary, "AH_BUY_AH_CLOSED", "open the auction house first")
        -- Titled for where the player is, as Auctioning and Cancel scan title it,
        -- rather than the generic "Not done" — AND THE TITLE SAYS IT ALONE. "Auction
        -- house closed: open the auction house first" said one thing twice, and beside
        -- the guided row's try press the second half took a third row of the bar to
        -- do it. What to do is on the greyed Search press's hover, and on the guided
        -- row's try press's.
        bar:SetState("disarmed", { titleResolver = TEXT.houseClosedTitle,
            becauseResolver = BLANK })
    elseif gone ~= nil and own.paintGoneStop(view, task) then
        -- A stop that took the reading with it, over a press that has already ended
        -- (click two's `listing_moved`): its sentence and its difference stay said
        -- until the player searches. It outranks the notice the same refusal left,
        -- which says the sentence without the difference.
        return true
    elseif not paintNoticeOn(view, task) then
        -- The last purchase's own word stays until the player's next move: a bought
        -- listing drops the reading it was bought from, which is what lands here.
        bar:SetState("idle")
    end
    return true
end

-- The run strip, repainted with everything else. Every figure on it comes off
-- `BBB:ShoppingRunState()`, so the numbers a test derives and the numbers a player
-- reads are the same two.
local function paintRunStrip(view)
    local strip = view.runStrip
    if type(strip) ~= "table" then return false end
    local state = BBB:ShoppingRunState()
    -- Nothing to run: no press that could only do nothing, and no empty track under
    -- it. A run in flight keeps its Stop whatever the list holds. The track shows once
    -- a run has counted something; the compact strip itself shows only while it has
    -- a track or a sentence (layoutView decides, from what this paint wrote).
    local offered = state.running or #provider.rows > 0
    view.runOffered = offered and true or false
    local compact = view.mode == "compact"
    setShown(strip.toggle, offered and not compact)
    setShown(view.header and view.header.run, offered and compact)
    setShown(strip, offered)
    view.runTrack = state.running or (tonumber(state.total) or 0) > 0
    for _, toggle in ipairs({ strip.toggle, view.header and view.header.run or false }) do
        if toggle and type(toggle.SetKey) == "function" then
            if state.running then
                toggle:SetKey("SHOP_RUN_STOP", "Stop")
            else
                toggle:SetKey("SHOP_RUN_START", "Run the list")
            end
        end
    end
    if strip.bar ~= nil and type(strip.bar.SetProgress) == "function" then
        strip.bar:SetProgress(state.searched, state.total)
    end
    -- The last Run the list press that could not start, in its own words, until the
    -- next run starts or the visit moves.
    local refused = not state.running and own.runRefusal or nil
    if refused ~= nil then
        strip.progress:SetResolver(function() return own.runRefusalText(refused) end)
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
        return true
    end
    if state.total == 0 then
        clearBlock(strip.progress)
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
        return true
    end
    local sentenceOnly = false
    if state.stopped == "throttled" then
        -- The pacer's own figure where there is one, said in seconds.
        local seconds = tonumber(state.retryAfter)
        if seconds ~= nil then seconds = math.floor(seconds) end
        strip.progress:SetResolver(function() return TEXT.runThrottled(seconds) end)
        sentenceOnly = true
    elseif state.stopped == "done" then
        strip.progress:SetResolver(TEXT.runDone)
        sentenceOnly = true
    else
        local searchedCount, total = state.searched, state.total
        strip.progress:SetResolver(function()
            return TEXT.runProgress(searchedCount, total)
        end)
    end
    if state.searched > 0 and not sentenceOnly then
        local millis = state.paceMillis
        setResolver(strip.pace, function() return TEXT.runPace(millis) end)
        call(strip.pace, "Show")
    else
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
    end
    return true
end

-- The title row's figure: how many of the list's tasks have been searched, in the
-- run's own words.
local function paintTitle(view)
    local row = view.titleRow
    if type(row) ~= "table" then return end
    setResolver(row.title, TEXT.title)
    local tasks = provider.rows
    if #tasks == 0 then
        clearLabel(row.meta)
        return
    end
    local count = 0
    for _, task in ipairs(tasks) do
        if runCache[task.taskUid] ~= nil
            or (type(snapshot) == "table" and snapshot.taskUid == task.taskUid
                and type(snapshot.result) == "table") then
            count = count + 1
        end
    end
    local total = #tasks
    setResolver(row.meta, function() return TEXT.runProgress(count, total) end)
end

-- THE SELECTION, MIRRORED INTO THIS VIEW'S LIST (rule 5). A selection made outside
-- the list reaches the highlight, and the row is scrolled into view ONCE per
-- selection change, so a player who scrolled away from it is not dragged back by the
-- next repaint.
local function mirrorSelection(view)
    local list = view.list
    if type(list) ~= "table" or type(list.Selection) ~= "function" then return end
    local ok, ids = pcall(list.Selection, list)
    local current = ok and type(ids) == "table" and ids[1] or nil
    if current ~= selected then
        view.mirroring = true
        pcall(list.SetSelection, list, selected and { selected } or {})
        view.mirroring = false
    end
    if view.scrolledTo == selected then return end
    view.scrolledTo = selected
    local index = selected and provider.indexOf[selected] or nil
    if index == nil then return end
    local okRange, first, last = pcall(list.VisibleRange, list)
    if not okRange or type(first) ~= "number" or type(last) ~= "number" then return end
    if first < 1 or index < first or index > last then pcall(list.ScrollTo, list, index) end
end

-- A mount that is off screen lets go of the task its press was holding (so the mount
-- on screen can arm it), takes its values off the tree, and waits for its OnShow.
-- A stop it was showing goes too: nobody can read it there, and a review would keep
-- holding the task the visible mount needs.
local function releaseHidden(view)
    view.dirty = true
    local detail = view.detail
    if type(detail) ~= "table" then return end
    for _, button in ipairs({ detail.buy, detail.buyCommodity }) do
        if call(button, "Phase") == "review" then
            call(button, "Disarm")
        else
            releaseBuy(button)
        end
    end
    clearDetail(detail)
    if view.runStrip ~= nil then
        clearBlock(view.runStrip.progress)
        clearLabel(view.runStrip.pace)
    end
end

local function repaint(view)
    if not viewIsVisible(view) then
        releaseHidden(view)
        return false
    end
    view.dirty = false
    if view.list ~= nil then
        pcall(own.prepareEmpty, view)
        -- The SAME provider every time: the list keeps its scroll, its filter, its sort
        -- and its selection across a same-provider refresh (A8-1).
        pcall(view.list.SetProvider, view.list, provider)
        -- An empty list's view stands in the middle of the room the list has, which
        -- is the whole section while there is nothing to show beside it.
        call(view.list.stateView, "SetPlacement", "center")
    end
    pcall(paintRunStrip, view)
    pcall(paintView, view)
    pcall(own.paintHeader, view)
    pcall(own.paintPicker, view)
    pcall(paintTitle, view)
    pcall(layoutView, view)
    pcall(mirrorSelection, view)
    pcall(own.hookDrops, view)
    -- A market figure on the pane is retracted the moment the window that licensed
    -- it closes: one callback while shown, stood down when no figure is drawn.
    if view.marketShown and type(UI.ArmPriceRetraction) == "function" then
        pcall(UI.ArmPriceRetraction, view.root, own.retract)
    elseif type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.root)
    end
    return true
end

--- Repaint every mounted view. Called by this file's own presses and by the events
--- below; nothing polls.
function BBB:ShoppingRefresh()
    notePlanSequence()
    own.settle()
    refillProvider()
    -- A write reached from inside these paints (a box losing the keyboard as its row
    -- hides) repaints on the next frame rather than re-entering this loop.
    local outer = own.inPaint
    own.inPaint = true
    local ok, err = pcall(function()
        for _, view in ipairs(views) do repaint(view) end
    end)
    own.inPaint = outer
    if not ok then error(err, 0) end
    -- The dock sizes its companion from this surface's own measurement, which grows
    -- only past the height held for the visit (a stop taller than any seen before).
    own.refitDock()
    return #views
end

--- The mounted views, for the harness.
function UI.ShoppingViews() return views end

-- The views' own late-bound halves: the stop and the notice are painted from inside
-- a click (the outcome hook), where a full repaint would be the wrong cost and the
-- wrong moment.
local function bindLatePainters(view)
    view.paintStop = function()
        local task = taskByUid(selected)
        if task ~= nil then paintStopOn(view, task) end
    end
    view.paintNotice = function()
        local task = taskByUid(selected)
        if task ~= nil then paintNoticeOn(view, task) end
    end
end

-- ── "Load page N" (A5-4, the surface half) ──────────────────────────────────

--- The player's load-page press: the page the wrong-page stop named is loaded, its
--- rows RE-RANKED under the task's own cap, and the stop taken down so the purchase
--- re-arms over the loaded page. ONE PRESS LOADS, ONE PRESS BUYS: nothing here buys,
--- and no index crosses the round trip — the ranked row IS the new reading. Answers
--- whether the load started.
function BBB:ShoppingLoadPage()
    local current = stop
    local uid = selected
    if current == nil or current.taskUid ~= uid or current.reason ~= "wrong_page" then
        return false, "no_page_to_load"
    end
    local refusal = current.detail
    local page = type(refusal) == "table" and tonumber(refusal.page) or nil
    local itemId = itemIdFor(uid)
    if page == nil or itemId == nil then return false, "client_error" end
    local action = BBB:ShoppingAction(uid)
    local capCopper = select(1, BBB:ShoppingCap(uid))
    local row = taskByUid(uid)
    local qty = type(action) == "table" and own.wantedQty(row, action)
        or (isLocal(row) and tonumber(row.remaining)) or 1
    local task = taskByUid(uid)
    local started, why = ask("AHBuyLoadPage", {
        itemId = itemId, page = page, taskUid = uid,
        onDone = function(ok, rows)
            if selected ~= uid then return end
            if ok and type(rows) == "table" then
                local ranked = ask("AHSearchRank", rows, { capCopper = capCopper, qty = qty,
                    maxTotalCopper = own.ceilingOf(action) })
                if type(ranked) == "table" and #ranked > 0 then
                    local result = {}
                    if type(snapshot) == "table" and type(snapshot.result) == "table" then
                        for key, value in pairs(snapshot.result) do result[key] = value end
                    end
                    result.rows = ranked
                    snapshot = { taskUid = uid, result = result,
                        revision = task and task.revision, at = frameNow(),
                        funds = playerMoney() }
                    ack, ackPrompt, quoteShown = nil, nil, nil
                end
            end
            abandonReviews(uid)
            BBB:ShoppingRefresh()
        end,
    })
    if started ~= true then return false, why end
    return true, nil
end

-- ── The registration ────────────────────────────────────────────────────────

local function viewFor(container)
    for _, view in ipairs(views) do
        if view.container == container then return view end
    end
    return nil
end

-- The dock's compact inner width: the dock's own published number where it ships one.
local function compactWidth()
    return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH
end

local function isCompact(container, mode)
    if mode == "compact" then return true end
    if mode ~= nil then return false end
    local view = viewFor(container)
    return view ~= nil and view.forcedMode == "compact"
end

local entry = {
    -- Inner dimensions, before the dock's chrome. The COMPACT mount (the dock's
    -- 380-px companion, spec 2026-09-22 section 2.8) is 356 wide and as tall as its
    -- stack needs; a mount the dock has put in no mode keeps the wide shape, the two
    -- panes side by side with the right pane's declared floor.
    contentWidth = function(container, mode)
        if isCompact(container, mode) then return compactWidth() end
        return BBB:ShoppingListWidth() + themeSpace("md", 8)
            + UI.SHOPPING_DETAIL_MIN_WIDTH
    end,
    contentHeight = function(container, mode)
        if isCompact(container, mode) then
            -- The height held for the visit (own.noteCompactNeed), not the state on
            -- screen: a selection never resizes the dock or moves its tabs.
            local view = viewFor(container)
            return (view and (view.compactDeclared or view.compactNeed))
                or UI.SHOPPING_COMPACT_MIN_HEIGHT
        end
        return UI.SHOPPING_LIST_HEIGHT
    end,
    contentMinimum = true,
    -- The dock's mode call (spec 2026-09-22 section 2.8): "compact" for the
    -- companion, "wide" for the embedded well. A window section chooses its mode from
    -- its own width instead.
    -- Laid out in the call and nothing queued: the mode moves geometry and the band's
    -- fit, both of which the layout owns, and a mount off screen is laid out when it
    -- is next painted.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "wide" and mode ~= "compact" then mode = nil end
        view.forcedMode = mode
        if viewIsVisible(view) then
            pcall(layoutView, view)
        else
            view.dirty = true
        end
        return true
    end,
    build = function(container, host)
        local view = buildView(container, host)
        if view == nil then return false end
        bindLatePainters(view)
        BBB:ShoppingRefresh()
        return true
    end,
    activate = function()
        BBB:ShoppingRefresh()
        return true
    end,
    tabKey = "UI_NAV_SHOPPING",
    tabFallback = "Shopping",
}

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end
if type(UI.RegisterDockSurface) == "function" then
    pcall(UI.RegisterDockSurface, SECTION_ID, entry)
end

-- ── The events this surface listens to ──────────────────────────────────────
--
-- OUR OWN FRAME, not the addon's AceEvent registry (rule 4). Each registration is its
-- own pcall: `RegisterEvent` RAISES on an event this client does not publish, and a
-- single protected block would lose the survivor.
local listener = nil

-- The purchase outcomes the lane observes. Heard here only to tell a waiting press
-- what the lane concluded, the frame after the lane's own handler ran.
local OUTCOME_EVENTS = {
    ITEM_PURCHASED = true, AUCTION_HOUSE_PURCHASE_COMPLETED = true,
    COMMODITY_PURCHASE_SUCCEEDED = true, COMMODITY_PURCHASE_FAILED = true,
}

-- Whether any mount is on screen. An event that would only repaint what nobody can
-- see arms nothing: the mounts are dirty already, and each is painted when it shows.
local function anyViewVisible()
    for _, view in ipairs(views) do
        if viewIsVisible(view) then return true end
    end
    return false
end

local function ensureListener()
    if listener ~= nil then return listener end
    if type(_G.CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    if type(frame.RegisterEvent) ~= "function"
        or type(frame.SetScript) ~= "function" then
        return nil
    end
    frame:SetScript("OnEvent", function(_frame, event, first)
        if event == "GET_ITEM_INFO_RECEIVED" then
            -- Only an item a row shows repaints, and a burst costs one repaint (rule 8).
            local id = tonumber(first)
            if (id == nil or provider.itemSet[id]) and anyViewVisible() then
                scheduleRefresh()
            end
            return
        end
        if OUTCOME_EVENTS[event] then
            if watch ~= nil then scheduleObserve(0) end
            return
        end
        if event == "AUCTION_HOUSE_SHOW" then
            -- The house opened: an item id the choke refused while it was shut is
            -- asked again. On the NEXT frame, because the house is open to the choke
            -- only once every handler of this event has run — and only for a mount on
            -- screen, since a hidden one is painted when it shows.
            visitEpoch = visitEpoch + 1
            own.runRefusal = nil
            if anyViewVisible() then scheduleRefresh() end
            return
        end
        if event == "AUCTION_HOUSE_CLOSED" then
            visitEpoch = visitEpoch + 1
            own.runRefusal = nil
            -- The dock's held height is the visit's: the next visit measures afresh.
            for _, view in ipairs(views) do
                view.compactLatch, view.compactDeclared = nil, nil
            end
            -- The visit ended, so the listing table describes nothing (section 9.2G),
            -- and a stop drawn over that reading goes with it.
            dropSnapshot()
            abandonReviews(nil)
            notice = nil
            searchingUid = nil
            -- THE RUN'S REAL END-OF-VISIT EDGE: this registration is OURS (rule 4),
            -- and it is what ends the run on the flavors where `Scanner.lua` owns the
            -- event.
            if run ~= nil and run.running == true then
                run.running = false
                run.stopped = "ah_closed"
                pcall(BBB.AHCancel, BBB, nil, "ah_closed")
            end
            dropRunCache()
        end
        pcall(BBB.ShoppingRefresh, BBB)
    end)
    for _, event in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
        "GET_ITEM_INFO_RECEIVED", "ITEM_PURCHASED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
        "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    listener = frame
    return frame
end

ensureListener()

-- The `/bbb verify` row. `shopping` is a read-only surface in the action registry's
-- family table (Actions.lua) and this file is what carries it, so its row is
-- registered here, at load: a client whose TOC lists this file reads the surface
-- available, and one that does not keeps `not_loaded`. It is the SURFACE's row only;
-- every purchase this surface offers still runs through the `buy` family's adapter.
-- pcall'd because the registry raises on a second registration.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "shopping")
end
