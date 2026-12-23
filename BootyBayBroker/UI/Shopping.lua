-- UI/Shopping.lua — guided buying's surface over two sources merged at the row model
-- (`scopedTasks`): the synced plan's buy tasks, read-only, and the lines of the
-- player's own lists (ShoppingLists.lua), built and edited here and bought on AHBuy.lua's
-- local lane; one item on both is two rows, never summed. The render state is ASKED of
-- `BBB:AHBuyRenderState` (idle, selected, active, unconfirmed), never derived here; every
-- value region is CLEARED, not merely hidden; every affordance is a player press (Buy
-- next is a UI.ConfirmButton); the snapshot dies with the visit; a price is read through
-- `BBB:ItemPriceQuote` for the one item the pane is about, and leaves with its window.
-- Every function that names the session state, and the price read, is here; the frames
-- that need neither are UI/ShoppingFrames.lua's.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time. See the load-position
-- note above; this is the shape every shipped UI file already uses.
local label = BBB.LocaleLabel

-- UI/ShoppingFrames.lua's, bound as that file loads (`bindFrames`, at the foot of this
-- one); the paint and the line editor below call them by these names.
local fitPress, lineRow, fitColumns, fillBand, clearDetail, paintStopOn

-- ── Named quantities ────────────────────────────────────────────────────────

-- How many listing rows the detail pane may render at once: a BOUND, not a page size.
-- A response of thirty rows still renders only the current validated task's selection
-- and a comparison band (spec 08 section 11.2), or the surface is a market table.
-- Fewer where the pane is short; never more.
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

-- The left pane's columns (spec 2026-09-22 section 3.3): the item flexes, the quantity
-- and the status are MEASURED from their words (the List's `sample`) between these
-- bounds. THE STATUS IS THE LAST TO GO (it carries the row's warning): the Max price
-- column gives way first, then the item's name to its floor, then a status measured
-- wider than SHOPPING_LIST_STATUS_KEEP narrows toward it, then the quantity goes.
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
-- side stacks the detail UNDER the list. The dock's companion inner width is also the
-- narrowest the detail is ever drawn, so "side by side" is the list's floor, a gap and
-- that width; the 688-px well stays wide and the 528-px one compact.
UI.SHOPPING_COMPACT_WIDTH = 356
UI.SHOPPING_WIDE_MIN_WIDTH = UI.SHOPPING_LIST_MIN_WIDTH + 8 + UI.SHOPPING_COMPACT_WIDTH

-- The compact stack's floor, and the list rows it prefers to keep (sections 2.8
-- and 3.3).
UI.SHOPPING_COMPACT_MIN_HEIGHT = 300
UI.SHOPPING_COMPACT_LIST_ROWS = 5

-- THE DOCK KEEPS ONE HEIGHT FOR A WHOLE VISIT, so a selection never resizes the
-- companion or slides the list under the pointer: the compact mount declares the
-- tallest it has measured this visit, seeded with a line being bought's detail, and the
-- list takes what a lighter state leaves. Held under the dock's room (own.dockRoom: the
-- screen's, or what is under the minimap in the dock's column); a taller state takes
-- the squeeze ladder instead.
UI.SHOPPING_COMPACT_DETAIL_BUDGET = 430

-- ── The listing table's closed column set ───────────────────────────────────
--
-- Every column is a projection of the CURRENT response backing the in-flight action, or
-- arithmetic over it and the task's own compiled cap (docs/workflow-plans-design.md
-- section 4.2). CLOSED: a stored token this build does not know is dropped on read.
UI.SHOPPING_COLUMNS = {
    "unitPrice", "total", "quantity", "timeLeft", "seller", "capHeadroom", "stacks",
}

-- What the pane shows on an install that has never chosen: the three the dock's
-- 356-px pane can hold side by side.
UI.SHOPPING_DEFAULT_COLUMNS = { "quantity", "unitPrice", "total" }

-- ── The left list's closed status vocabulary (section 9.6a) ─────────────────
--
-- The six tokens a NON-selected row may carry, none a money value: a run leaves at most
-- one task in flight, so a figure on any other row would be market data with no action
-- to attribute it to.
UI.SHOPPING_RUN_STATUSES = {
    "not_searched", "under_cap", "none_at_cap", "own_only", "partial_sample",
    "blocked",
    -- A line on the player's own list with no max price: the run passes it by
    -- rather than searching for something it could never arm.
    "needs_cap",
}

-- The words only Watch's own list says (WoW Forever), beside the shipped ones it reuses.
UI.SHOPPING_WATCH_STATUSES = {
    "watch_ready", "watching", "watch_found", "watch_cannot", "watch_out",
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
    BAND_TITLE_HEIGHT = 16,
    BAND_HEAD_HEIGHT = 18,
    BAND_ROW_HEIGHT = 20,
    -- The room the band's well keeps under its last row.
    BAND_FOOT = 4,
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

-- The task surfaces' shared scaffold (UI/Surface.lua).
local Surface = UI.Surface
local call, themeSpace = Surface.call, Surface.themeSpace

-- Not the scaffold's: this file reads a fourth answer, the plan choke's `cause`.
local function ask(name, a, b, c)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value, second, third, fourth = pcall(fn, BBB, a, b, c)
    if not ok then return nil end
    return value, second, third, fourth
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
-- `UI/Confirm.lua`'s freshness belt subtracts the instant a context declares from its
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

-- The player's own gold (their property, not market data), so a funds stop can show the
-- purse at the read beside the purse now.
local function playerMoney()
    local get = _G.GetMoney
    if type(get) ~= "function" then return nil end
    local ok, value = pcall(get)
    value = ok and BBB.PlainValue(value) or nil
    return type(value) == "number" and value or nil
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
    return label("SHOP_PICK_A_TASK", "Pick an item in the list to buy it.")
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
    -- A search parked behind our own whole-market scan has not left yet.
    if ask("AHScanHoldsHouse") == true then return ask("AHReadyText", "throttled") or "" end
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

-- The bar's title over a task this auction house refuses outright (a neutral house).
function TEXT.notAtThisHouse()
    return label("SHOP_TITLE_NOT_HERE", "Not at this house")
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

-- ── The player's own lists ──────────────────────────────────────────────────
--
-- Every sentence says what to do IN GAME; none sends the player to the website or says
-- the list goes anywhere.

function TEXT.allLists() return label("SHOP_PICK_ALL_LISTS", "All lists") end
function TEXT.syncedLists() return label("SHOP_PICK_SYNCED", "Synced lists") end

-- The picker's own row for one of the player's lists: its name and how many items
-- are on it, said as items so the count is not read as a number of lists.
function TEXT.pickEntry(name, count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_PICK_ENTRY_ONE", "%s (%d item)", name, count)
    end
    return BBB.FormatLabel("SHOP_PICK_ENTRY", "%s (%d items)", name, count)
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
    return BBB.FormatLabel("SHOP_ITEM_RAISED", "Added more %s to %s, making %d.",
        itemName, listName, qty)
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
    return BBB.FormatLabel("SHOP_LINE_ON_LIST", "On your list: %s", name)
end

-- The other lists the same item is on, on a line of their own under the list's name
-- (a line, so it opens on a capital).
function TEXT.alsoOn(name)
    return BBB.FormatLabel("SHOP_LINE_ALSO_ON", "Also on %s", name)
end

-- One other list by name and a count for the rest; the whole set is on the line's hover
-- (own.hoverAlsoOn).
function TEXT.alsoOnMore(name, more)
    return BBB.FormatLabel("SHOP_LINE_ALSO_ON_MORE", "Also on %s and %d more", name, more)
end

function TEXT.qtyLabel() return label("SHOP_EDIT_QTY", "Quantity") end
function TEXT.capEditLabel() return label("SHOP_EDIT_CAP", "Max price each") end
function TEXT.noCapPlaceholder() return label("SHOP_EDIT_CAP_NONE", "None yet") end
-- A Watch item's empty max price box: none is needed.
function TEXT.anyPrice() return label("SHOP_WATCH_ANY_PRICE", "Any price") end
-- The example is written in the client's own coin marks, which the box reads.
function TEXT.capEmpty()
    return label("SHOP_EDIT_CAP_EMPTY", "Press Enter to save with no max price.")
end

function TEXT.capInvalid()
    local example = ask("FormatMoney", 124000) or "12g 40s"
    -- On Retail and WoW Forever a readable figure is the line's as it is typed.
    local version = ask("GetGameVersion")
    if version == "retail" or version == "forever" then
        return BBB.FormatLabel("SHOP_EDIT_CAP_TYPE", "Type a price like %s.", example)
    end
    return BBB.FormatLabel("SHOP_EDIT_CAP_INVALID", "Type a price like %s, then press Enter.",
        example)
end
-- A typed quantity the line cannot hold, in the list store's own words.
function TEXT.qtyRefused()
    return BBB.FormatLabel("SHOP_LIST_REFUSE_QTY", "Enter a quantity from 1 to %d.",
        tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999)
end

function TEXT.marketLabel() return label("SHOP_MARKET_VALUE", "Market value") end
function TEXT.buyoutLabel() return label("SHOP_LOWEST_BUYOUT", "Min buyout") end
function TEXT.anyVariantBuyout()
    return label("SHOP_ANY_VARIANT_MIN_BUYOUT", "Min buyout, any variant")
end
function TEXT.noVariantPrice()
    return label("SHOP_NO_VARIANT_PRICE", "No price held for this variant")
end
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
    -- A flip line the Market's Shop these wrote: held as from the market value (check 8c), its
    -- figure that value after the house's cut less the minimum profit.
    deal = function() return label("SHOP_CAP_BASIS_DEAL", "from a deal") end,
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

-- Why Buy next is greyed over a reading with nothing to buy, on the press's hover (and
-- the guided row's try press): sentences of their own, since the status chips' one-word
-- forms answer nothing. Handed as a (key, fallback) pair; these resolvers are the shape
-- test_locales reads.
TEXT.idle = {
    noneAtMax = function()
        return label("SHOP_BUY_NONE_AT_MAX", "Nothing is listed at your max price.")
    end,
    partial = function()
        return label("SHOP_BUY_PARTIAL", "The search read only part of the listings and found"
            .. " nothing to buy. Search again.")
    end,
    -- The whole-purchase ceiling ruled every stack out: the pane's own sentence says it
    -- with the figure, which the cap line above also shows.
    overCeiling = function()
        return label("SHOP_BUY_OVER_CEILING",
            "No listing fits your max total for the whole purchase.")
    end,
    overCeilingSample = function()
        return label("SHOP_BUY_OVER_CEILING_SAMPLE",
            "No listing checked so far fits your max total for the whole purchase.")
    end,
    -- The cheapest tier holds units of another of the player's characters, in a number
    -- the game does not say: the lane never buys it, nor anything past it.
    heldTier = function()
        return label("SHOP_BUY_HELD_TIER", "Another of your characters is selling at the cheapest"
            .. " price; buy in the auction house's own window or cancel that listing.")
    end,
}

-- Read for the locale scanner: the guided row's try press, greyed after the game
-- refused the addon's Buy next this visit (own.TRY_REFUSED is the same pair).
function TEXT.tryRefused()
    return label("SHOP_TRY_REFUSED", "The game refused Buy next on this visit; buy in the"
        .. " auction house's own window.")
end

-- A risen quote held at Complete purchase, beside the difference row that names both
-- figures: what the press does with it.
function TEXT.quoteMoved()
    return label("SHOP_QUOTE_MOVED", "the auction house's price moved; nothing is bought"
        .. " until you press Complete purchase.")
end

-- The bar's sentence while the lane observes a purchase it sent: the game's bound.
function TEXT.buyPending(seconds)
    return BBB.FormatLabel("SHOP_BUY_PENDING", "the game has up to %d seconds to confirm"
        .. " the purchase. Buy next waits until then.", seconds)
end

-- The bar's Done sentence after a confirmed purchase: how many of what, for how much,
-- the lane's own figures for the attempt it confirmed.
function TEXT.bought(count, itemName, total)
    return BBB.FormatLabel("SHOP_BOUGHT", "bought %d %s for %s", count, itemName,
        moneyText(total) or "")
end

-- The same where the purse paid other than the house quoted: the charge first.
function TEXT.boughtCharged(count, itemName, total, quoted)
    return BBB.FormatLabel("SHOP_BOUGHT_CHARGED", "bought %d %s for %s; the auction house"
        .. " quoted %s", count, itemName, moneyText(total) or "", moneyText(quoted) or "")
end

-- Shared with AHBuy.lua's refusal for the same line (see TEXT.noCapYet).
function TEXT.lineDone()
    return label("SHOP_BUY_LINE_DONE",
        "Everything on this line is bought. Raise the"
        .. " quantity or press Reset bought.")
end

-- Buying switched off for this addon release, on the pane and on every greyed press.
-- "The auction house's own window", not a tab's name: the legacy house calls it Browse,
-- the modern one Buy.
TEXT.releaseOffFallback = "Buying from lists is paused for now; buy in the auction house's"
    .. " own window meanwhile."
function TEXT.releaseOff()
    return label("SHOP_RELEASE_OFF", "Buying from lists is paused for now; buy in the auction"
        .. " house's own window meanwhile.")
end

-- The list's own empty view, in the two shapes an empty list can take.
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
-- choice (no horizontal scroll anywhere). 1 never goes: the listing's count and its two
-- prices ARE the action. A dropped column is cleared as well as hidden (rule 2).
COLS.priority = {
    unitPrice = 1, total = 1, quantity = 1,
    seller = 2, capHeadroom = 2, timeLeft = 3, stacks = 3,
    -- The ladder's mark (own.paintMark) outlasts every chosen column but the three.
    mark = 1.5,
}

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
-- The run's closed set (section 9.6a) and the row states around it, each a chip-length
-- word (the column is measured from the longest). `not_searched` and the `waiting`
-- fallback share one key, which says "Not searched".
COLS.status = {
    not_searched = function() return label("SHOP_STATUS_WAITING", "Not searched") end,
    under_cap = function() return label("SHOP_STATUS_UNDER_CAP", "Under max") end,
    none_at_cap = function() return label("SHOP_STATUS_NONE_AT_CAP", "None at max") end,
    own_only = function() return label("SHOP_STATUS_OWN_ONLY", "Yours only") end,
    partial_sample = function() return label("SHOP_STATUS_PARTIAL", "Partial") end,
    blocked = function() return label("SHOP_STATUS_BLOCKED", "Blocked") end,
    needs_cap = function() return label("SHOP_STATUS_NO_CAP", "No max price") end,
    -- The row states a run does not write: the selected row's own, a skip, and a line
    -- bought in full.
    waiting = function() return label("SHOP_STATUS_WAITING", "Not searched") end,
    searched = function() return label("SHOP_STATUS_SEARCHED", "Searched") end,
    unconfirmed = function() return label("SHOP_STATUS_UNCONFIRMED", "Not confirmed") end,
    skipped = function() return label("SHOP_STATUS_SKIPPED", "Skipped") end,
    bought = function() return label("SHOP_STATUS_BOUGHT", "Bought") end,
    -- Buying switched off for this addon release: nothing is wrong with the row.
    paused = function() return label("SHOP_STATUS_PAUSED", "Paused") end,
    -- A line with no max price on Retail and WoW Forever, bought at the listing's own price:
    -- at rest, and once a search found nothing listed.
    any_price = function() return label("SHOP_WATCH_ANY_PRICE", "Any price") end,
    none_listed = function() return label("SHOP_STATUS_NONE_LISTED", "Nothing listed") end,
}

-- Each word as the badge draws it: its tone (glyph and hue beside the word) and its key,
-- so a row that changes word re-resolves at once. A row nobody searched yet is in the
-- INFO tone (the muted mark is a hyphen, which reads as a dash between two figures). A
-- fourth entry names the kit status whose own mark the word wears.
COLS.badge = {
    not_searched = { "info", "SHOP_STATUS_WAITING", "Not searched" },
    waiting = { "info", "SHOP_STATUS_WAITING", "Not searched" },
    under_cap = { "ok", "SHOP_STATUS_UNDER_CAP", "Under max" },
    none_at_cap = { "muted", "SHOP_STATUS_NONE_AT_CAP", "None at max" },
    own_only = { "muted", "SHOP_STATUS_OWN_ONLY", "Yours only" },
    partial_sample = { "info", "SHOP_STATUS_PARTIAL", "Partial" },
    blocked = { "warn", "SHOP_STATUS_BLOCKED", "Blocked" },
    needs_cap = { "warn", "SHOP_STATUS_NO_CAP", "No max price" },
    searched = { "info", "SHOP_STATUS_SEARCHED", "Searched" },
    unconfirmed = { "warn", "SHOP_STATUS_UNCONFIRMED", "Not confirmed" },
    skipped = { "muted", "SHOP_STATUS_SKIPPED", "Skipped", "skipped" },
    bought = { "ok", "SHOP_STATUS_BOUGHT", "Bought" },
    paused = { "muted", "SHOP_STATUS_PAUSED", "Paused" },
    any_price = { "info", "SHOP_WATCH_ANY_PRICE", "Any price" },
    none_listed = { "muted", "SHOP_STATUS_NONE_LISTED", "Nothing listed" },
}

-- The widest status word in the player's language, which the List measures the column
-- from (its `sample`): by the column's own measure where the List hands one (two words
-- of one length can differ by a few units, and table order must not pick between
-- them), else by characters. `words` is another list's vocabulary (Watch's).
function COLS.widestStatus(measure, words)
    local widest, best = "", -1
    for _, word in pairs(words or COLS.status) do
        local text = word()
        if type(text) == "string" then
            local size
            if type(measure) == "function" then
                local ok, width = pcall(measure, text)
                size = ok and tonumber(width) or nil
            end
            if size == nil then size = #text:gsub("[\128-\191]", "") end
            if size > best or (size == best and text < widest) then widest, best = text, size end
        end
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

-- The run's two figures: "N of M searched", and the MEASURED time per task, which
-- tells the player how long a long list takes (measured, never promised: the client's
-- query gate can only make a prediction worse).
function TEXT.runProgress(searched, total)
    return BBB.FormatLabel("SHOP_RUN_PROGRESS", "%d of %d searched", searched, total)
end

-- Seconds to the tenth, a whole number bare, in the client's own decimal mark.
function TEXT.runPace(millis)
    local tenths = math.max(1, math.floor((tonumber(millis) or 0) / 100 + 0.5))
    local seconds = tostring(math.floor(tenths / 10))
    if tenths % 10 ~= 0 then
        local mark = rawget(_G, "DECIMAL_SEPERATOR")
        if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then
            mark = "."
        end
        seconds = seconds .. mark .. tostring(tenths % 10)
    end
    return BBB.FormatLabel("SHOP_RUN_PACE", "About %s s per search", seconds)
end

-- TWO SENTENCES FOR TWO DIFFERENT REFUSALS, because one of them cannot be counted
-- down. A pacing window frees itself and the player is owed the number of seconds;
-- a spent VISIT budget frees only when the auction house is reopened, and "0
-- seconds until it frees" over that state is a countdown to nothing.
function TEXT.runThrottled(seconds)
    -- The market sweep holds the searches until it ends or the player pauses it: its
    -- own title, never the spent visit (the bar beside a line offers the pause).
    if (seconds == nil or seconds <= 0) and type(UI.SweepHold) == "table"
        and UI.SweepHold.which() ~= nil then
        return UI.SweepHold.title()
    end
    -- Where no visit budget binds, a stop with no figure is another search holding the
    -- house (or a wait under a second), and the run stays stopped until pressed again.
    local spent, _, remaining = ask("WorkflowSearchBudget")
    if (seconds == nil or seconds <= 0) and type(spent) == "number" and remaining == nil then
        return label("SHOP_RUN_THROTTLED_BUSY",
            "The auction house is busy. Run the list again in a moment.")
    end
    if seconds == nil or seconds <= 0 then
        return label("SHOP_RUN_THROTTLED_VISIT", "No searches left this visit. Close and reopen the"
            .. " auction house to continue.")
    end
    return BBB.FormatLabel("SHOP_RUN_THROTTLED",
        "The auction house is limiting searches; the run resumes in %d seconds.", seconds)
end

-- The quantity line, and the only place this surface formats one. `%d of %d` is the
-- shape spec 04 section 9.8a's progress column carries, so the left list and the
-- detail pane cannot disagree about what "remaining" means.
function TEXT.quantity(done, wanted)
    return BBB.FormatLabel("SHOP_QTY_PROGRESS", "%d of %d", done, wanted)
end

-- The same two figures in the list's Qty column, compact ("12/40" under "Qty").
function TEXT.listQuantity(done, wanted)
    return BBB.FormatLabel("SHOP_LIST_QTY", "%d/%d", done, wanted)
end

function TEXT.stock(count)
    return BBB.FormatLabel("SHOP_STOCK_HAVE", "%d in your bags and bank", count)
end

-- Units bought and not yet received (Bought.lua): display beside the stock, never a count
-- Buy next reads, since the line's own bought count already holds what it bought.
function TEXT.inMail(count)
    return BBB.FormatLabel("SHOP_IN_MAIL", "%d in the mail", count)
end

function TEXT.stockLine(stock, coming)
    if (coming or 0) <= 0 then return TEXT.stock(stock) end
    if (stock or 0) <= 0 then return TEXT.inMail(coming) end
    return TEXT.stock(stock) .. BBB.JoinSeparator() .. TEXT.inMail(coming)
end

-- The DISPLAYED remaining, and the only line the stock offset reaches. `%d of %d`
-- above it is the lane's own accounting; this is the player's own view of what is
-- left to buy after the reduction they pressed. Only the first may fire a completion.
function TEXT.remaining(count)
    return BBB.FormatLabel("SHOP_REMAINING", "%d still wanted", count)
end

-- The two questions an acknowledgement asks, both in the LANE's own figures: the stack
-- found against the remainder it exceeds; the cap's measured age against the task's.
function TEXT.overDelivery(count, remaining)
    return BBB.FormatLabel("SHOP_ACK_OVER_DELIVERY_WHY",
        "this listing has %d and you need %d more; buying it gets you the extra too.",
        count, remaining)
end

function TEXT.capStale(ageText, allowedText)
    return BBB.FormatLabel("SHOP_ACK_CAP_STALE_WHY",
        "your max price was last updated %s; this task"
        .. " allows one up to %s old.", ageText, allowedText)
end

-- Check 8c's question: the max price (on the cap line above, set by the task list) over
-- the item's own figure, named as the player's in-game one with its source and age. The
-- first line holds no figure, so a long max price never pushes it past the bar's two
-- lines, and the figure is a line of its own, so no line end splits its coins.
-- `offer`: the bound is a listing's own price (a Watch item with no max price), and the
-- question is about the listing.
function TEXT.capOverHeld(multiple, basis, held, ageText, offer)
    local age = ageText or BBB.LocaleLabel("TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN", "age unknown")
    local why
    if offer and basis == "buyout" then
        why = BBB.FormatLabel("SHOP_ACK_OFFER_OVER_BUYOUT_WHY",
            "this listing is over %d times your in-game min buyout:", multiple)
    elseif offer then
        why = BBB.FormatLabel("SHOP_ACK_OFFER_OVER_MARKET_WHY",
            "this listing is over %d times your in-game market value:", multiple)
    elseif basis == "buyout" then
        why = BBB.FormatLabel("SHOP_ACK_CAP_OVER_BUYOUT_WHY",
            "your max price is over %d times your in-game min buyout:", multiple)
    else
        why = BBB.FormatLabel("SHOP_ACK_CAP_OVER_MARKET_WHY",
            "your max price is over %d times your in-game market value:", multiple)
    end
    return why .. "\n" .. BBB.FormatLabel("SHOP_ACK_CAP_HELD_FIGURE", "%s (%s).",
        moneyText(held) or "", age)
end

-- The same check over a fill a line with no max price shows: its dearest unit, named, over
-- the item's own figure (the editor's market line shows it with its source and age), or
-- with nothing held over the fill's cheapest unit, or over `began`, the price this session's
-- buying of the item's cheap part started at.
function TEXT.fillOverHeld(multiple, basis, cap, spread, began)
    local price = moneyText(cap) or ""
    if spread and began then
        return BBB.FormatLabel("SHOP_ACK_FILL_SPREAD_FROM_WHY",
            "up to %s each, over %d times the %s you started buying it at.", price, multiple,
            moneyText(began) or "")
    end
    if spread then
        return BBB.FormatLabel("SHOP_ACK_FILL_SPREAD_WHY",
            "up to %s each, over %d times the cheapest listed.", price, multiple)
    end
    if basis == "buyout" then
        return BBB.FormatLabel("SHOP_ACK_FILL_OVER_BUYOUT_WHY",
            "up to %s each, over %d times your in-game min buyout.", price, multiple)
    end
    return BBB.FormatLabel("SHOP_ACK_FILL_OVER_MARKET_WHY",
        "up to %s each, over %d times your in-game market value.", price, multiple)
end

-- The fill's dearest unit on the context line, where the fill spans more than one price.
function TEXT.fillUpTo(copper)
    return BBB.FormatLabel("SHOP_FILL_UP_TO", "up to %s each", moneyText(copper) or "")
end

-- In its place where the press stops at the fill's step (AHBuy.lua's fillStep): how many
-- more the line takes past it, and the price they start from.
function TEXT.fillRest(count, copper)
    return BBB.FormatLabel("SHOP_FILL_REST", "%d more from %s", count, moneyText(copper) or "")
end

-- Why a purchase waits for a press of its own, in that same place: how dear its dearest unit
-- is beside the figure held for the item, or how much of the player's gold it takes.
function TEXT.fillDear(percent, basis)
    if basis == "buyout" then
        return BBB.FormatLabel("SHOP_FILL_DEAR_BUYOUT", "%d%% of min buyout", percent)
    end
    return BBB.FormatLabel("SHOP_FILL_DEAR_MARKET", "%d%% of market value", percent)
end
function TEXT.fillHalfGold() return label("SHOP_FILL_HALF_GOLD", "over half your gold") end
-- The greyed press where a merchant sells the line's goods for less (own.MERCHANT_SELLS).
function TEXT.merchantSells()
    return label("SHOP_BUY_MERCHANT", "A merchant sells it for less.")
end
-- Or what a merchant asks for one, where the fill costs more.
function TEXT.fillMerchant(copper)
    return BBB.FormatLabel("SHOP_FILL_MERCHANT", "%s each at a merchant", moneyText(copper) or "")
end

-- The same check's question where nothing prices the item: the max price alone, on its
-- own line.
function TEXT.capUnheld(cap)
    return BBB.LocaleLabel("SHOP_ACK_CAP_UNHELD_WHY",
        "the addon has no price for this item to compare your max price with:") .. "\n"
        .. BBB.FormatLabel("SHOP_ACK_CAP_UNHELD_FIGURE", "%s each.", moneyText(cap) or "")
end

-- THE COMMODITY LINE SAYS WHOSE FIGURE IT IS: between click one and the server's answer
-- the lane holds only our ESTIMATE of the fill; the server's COMMODITY_PRICE_UPDATED
-- total is the QUOTE, the only figure click two may pay. Different words, so an estimate
-- never reads as the auction house's price.
function TEXT.quoteServer(quantity, total, seconds)
    local money = moneyText(total) or ""
    if seconds == nil then
        -- A client that publishes no `GetQuoteDurationRemaining` has a deadline it
        -- will not state. Saying "0s left" there would be inventing one.
        if quantity == 1 then
            return BBB.FormatLabel("SHOP_QUOTE_NO_CLOCK_ONE",
                "%d unit · the auction house quoted %s · the game does not say for how long",
                quantity, money)
        end
        return BBB.FormatLabel("SHOP_QUOTE_NO_CLOCK",
            "%d units · the auction house quoted %s · the game does not say for how long",
            quantity, money)
    end
    if quantity == 1 then
        return BBB.FormatLabel("SHOP_QUOTE_SERVER_ONE",
            "%d unit · the auction house quoted %s · %d s left", quantity, money, seconds)
    end
    return BBB.FormatLabel("SHOP_QUOTE_SERVER",
        "%d units · the auction house quoted %s · %d s left", quantity, money, seconds)
end

-- A quote past its deadline: the bar still shows its total, so the line keeps saying whose
-- figure that is, and that it ran out, with no countdown.
function TEXT.quoteRanOut(quantity, total)
    if quantity == 1 then
        return BBB.FormatLabel("SHOP_QUOTE_RAN_OUT_ONE",
            "%d unit · the auction house quoted %s · that quote ran out",
            quantity, moneyText(total) or "")
    end
    return BBB.FormatLabel("SHOP_QUOTE_RAN_OUT",
        "%d units · the auction house quoted %s · that quote ran out",
        quantity, moneyText(total) or "")
end

function TEXT.quoteEstimate(quantity, estimate)
    if quantity == 1 then
        return BBB.FormatLabel("SHOP_QUOTE_ESTIMATE_ONE",
            "%d unit · estimated %s · the auction house has not quoted yet",
            quantity, moneyText(estimate) or "")
    end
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

-- The item a buy task addresses, from its action block's `itemKey` (`i:<id>` or
-- `i:<id>:<suffix>`): the base id and any random-suffix id; nil where unparsable. The
-- suffix is never dropped: a search carries it as `suffixId`, and refuses a variant it
-- cannot tell apart (`item_key_ambiguous`) rather than arm any variant under the cap.
-- The block's own `variant` rides beside it.
local function itemIdOf(action)
    if type(action) ~= "table" or type(action.itemKey) ~= "string" then return nil end
    local id, suffix = action.itemKey:match("^i:(%d+):(%d+)$")
    if id == nil then id = action.itemKey:match("^i:(%d+)$") end
    return tonumber(id), tonumber(suffix)
end

-- ── The scoped task list, memoized per PLAN rather than per call ────────────
--
-- `BBB:WorkflowTasks()` hands out a fresh deep copy per call, and this file asks the list
-- four questions per paint: read once per plan and character, dropped when the plan
-- sequence moves.
local memo = { tasks = nil, byUid = nil, itemIds = nil }

-- THE VISIT'S OWN EPOCH: the plan choke hands out a buy block only while the auction
-- house is open (gate 5), so a refusal away from the house must not be memoized as "this
-- key cannot be parsed". A refusal is remembered only for the visit state it was answered
-- in; the house opening or closing moves the epoch.
local visitEpoch = 0

-- THE LIST THE PLAYER IS LOOKING AT: every row (`all`), the synced plan's (`synced`), or
-- one of the player's lists (`local:<id>`), a session-memory FILTER over the one row
-- model (a row keeps its uid, selection and run status whichever list shows it).
-- `own` is the namespace the player-list half keeps its state and helpers in: the main
-- chunk sits near the 200-local ceiling.
local own = { filter = "all", viewCache = nil, generationSeen = nil, pendingUids = {},
    sweepWatch = {}, housesClosed = 0, passed = {}, wholeLost = {} }

-- Which visit to the house this is, for what the frames hold for one (UI/ShoppingFrames.lua):
-- it moves as the house closes, so a view shown as the house opens is in the visit it opened.
function own.visitNow() return own.housesClosed end

local function invalidateTasks()
    memo.tasks, memo.byUid, memo.itemIds, own.viewCache = nil, nil, nil, nil
end

-- ── The two sources, merged at the row model and never at the data layer ────
--
-- A PLAN row is a buy task out of `WORKFLOW_PLAN` (read-only, every gate of the plan
-- choke intact); a LOCAL row a line of the player's own lists. One item on both stays
-- TWO rows with two caps and counts (summing would fold a plan's receipts into the
-- player's progress). A local row is shaped like a task: `taskUid` is its line key
-- (`L<list>.<line>`, never a plan's 26-character uid), `revision` its edit counter,
-- `progress` its bought count, so every path keys it as a task.

-- Spec 04 section 9.8's scope filter: the one AHBuy's check 3 asks too, so the list
-- presents exactly the rows AHBuy revalidates.
function own.planRows()
    local out = {}
    local tasks = ask("WorkflowTasks")
    if type(tasks) ~= "table" then return out end
    for _, task in ipairs(tasks) do
        if Surface.inScope(task, "buy") then
            task.source = "plan"
            task.scope = "shopping"
            task.listKey = "synced"
            out[#out + 1] = task
        end
    end
    table.sort(out, Surface.byDisplayOrder)
    return out
end

function own.localRows()
    local out = {}
    -- A line naming a version is that version where the version table loaded (WoW Forever);
    -- elsewhere it is hidden, as an older build hides it.
    local versions = own.versionLines()
    -- `scope` is the mount a row is listed on: the Shopping lists', or Watch's own list
    -- (WoW Forever), whose rows no Shopping filter names.
    local function add(list, scope, listKey)
        for _, line in ipairs(list.lines or {}) do
            if line.suffix == nil or versions or scope == "watch" then
                out[#out + 1] = {
                    source = "local",
                    kind = "buy",
                    scope = scope,
                    taskUid = line.key,
                    revision = line.rev,
                    listId = list.id,
                    listName = list.name,
                    listKey = listKey or ("local:" .. tostring(list.id)),
                    itemId = line.itemId,
                    suffix = line.suffix,
                    requestedQty = line.qty,
                    progress = { qty = line.bought, requestedQty = line.qty },
                    remaining = line.remaining,
                    capCopper = line.capCopper,
                    capBasis = line.capBasis,
                    capSetAt = line.capSetAt,
                    origin = line.origin,
                }
            end
        end
    end
    for _, list in ipairs(own.lists()) do add(list, "shopping") end
    local watching = own.watchList()
    if watching ~= nil then add(watching, "watch", "watch") end
    own.addDealRow(out)
    return out
end

-- The deal Deals (WoW Forever) shows, a row of the Watch tab's own: one auction of one item
-- and version, bounded by the listing's own price; never a line of Watch's list.
function own.addDealRow(out)
    if not own.watchOffered() then return end
    local line = ask("WatchDealLine")
    if type(line) ~= "table" or type(line.key) ~= "string" or type(line.deal) ~= "table" then
        return
    end
    out[#out + 1] = { source = "local", kind = "buy", scope = "watch", deal = true,
        taskUid = line.key, revision = line.rev, listId = 0, listName = line.listName,
        listKey = "watch", itemId = line.itemId, suffix = line.suffix,
        requestedQty = line.qty, progress = { qty = line.bought, requestedQty = line.qty },
        remaining = line.remaining }
end

-- The mount a row is listed on: "shopping", or "watch" for a line of Watch's own list.
function own.scopeOf(task)
    return type(task) == "table" and task.scope or "shopping"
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

-- The rows of the list the player is looking at on a Shopping mount, in the model's own
-- order: never a line of Watch's list.
local function viewRows()
    local rows = scopedTasks()
    local filter = own.filter
    local held = own.viewCache
    if held ~= nil and held.source == rows and held.filter == filter then
        return held.rows
    end
    local out = {}
    for _, task in ipairs(rows) do
        if task.scope ~= "watch" and (filter == "all" or task.listKey == filter) then
            out[#out + 1] = task
        end
    end
    own.viewCache = { source = rows, filter = filter, rows = out }
    return out
end

-- The rows of Watch's own list, in the store's line order.
function own.watchRows()
    local rows = scopedTasks()
    local held = own.watchRowsCache
    if held ~= nil and held.source == rows then return held.rows end
    local out = {}
    for _, task in ipairs(rows) do
        if task.scope == "watch" and not task.deal then out[#out + 1] = task end
    end
    own.watchRowsCache = { source = rows, rows = out }
    return out
end

--- The buy rows this character may work — the plan's buy tasks in the plan's own
--- display order, then the lines of the player's own lists in the player's order.
---
--- A FRESH LIST over the memo's own records, so a caller that sorts or truncates
--- what it is handed cannot reorder the surface.
function BBB:ShoppingTasks()
    local out = {}
    for _, task in ipairs(scopedTasks()) do
        if task.scope ~= "watch" then out[#out + 1] = task end
    end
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

function own.isWatchUid(uid)
    local task = taskByUid(uid)
    return task ~= nil and task.scope == "watch"
end

-- A line bought at the listing's own price: a Watch item with no max price, and on Retail
-- and WoW Forever any line of the player's own list with none (AHBuy.lua's offer).
function own.anyPrice(task)
    if type(task) ~= "table" or task.capCopper ~= nil then return false end
    if task.scope == "watch" then return true end
    return isLocal(task) and own.updatedClient()
end

-- The item id a task addresses, read through the plan choke ONCE per task per plan:
-- `false` memoizes "cannot parse"; a REFUSAL is remembered as `{ epoch }` and asked
-- again once the visit state moves.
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
        -- With the house shut the choke hands out no block, but the task's identity
        -- half names its item all the same (WorkflowPlan.lua `WorkflowTaskIdentity`:
        -- arms nothing, carries no money), so a synced row reads as the item an own
        -- row reads as.
        local itemId = itemIdOf(ask("WorkflowTaskIdentity", uid))
        memo.itemIds[uid] = itemId or { epoch = visitEpoch }
        return itemId
    end
    local itemId = itemIdOf(action)
    memo.itemIds[uid] = itemId or false
    return itemId
end

-- ── Module state ────────────────────────────────────────────────────────────
--
-- One selection and one snapshot, shared by both mounts (rule 5). `snapshot` is the last
-- COMPLETED search for the selected task, session memory only: an on-disk per-item price
-- table is what this program may not write.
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

-- WHAT THE QUOTE LINE LAST PUT ON SCREEN: `BBB:AHBuyConfirm` refuses `quote_changed` when
-- the pair it is handed differs from the quote the client holds, so passing the RENDERED
-- figures (never re-reading inside the click) means no confirm at a price the player has
-- not seen. Only the SERVER's figure is recorded: an estimate is not payable.
local quoteShown = nil

-- THE SEARCH IN FLIGHT for a task, so the bar can say "searching" while it runs.
local searchingUid = nil

-- THE STOP STANDING ON THE BAR: the lane's refusal word and detail from the last
-- revalidation that said no, so the bar says it in the LANE's words and offers the one
-- press that clears it, while the press is still in review.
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

-- How many view paints this session has run. The refresh economy (rule 8) is a
-- property of paints, and a count is how a case says "that event repainted nothing".
local paintCount = 0

BBB._seams.ShoppingPaintCount = function() return paintCount end

local function dropSnapshot()
    snapshot = nil
    -- The yes goes with the reading it answered, and so does the rendered quote.
    ack, ackPrompt, quoteShown = nil, nil, nil
end

-- ── The lines' own readings (Retail and WoW Forever) ────────────────────────
--
-- Each Shopping line keeps the last whole answer its own search or the run read, beside
-- the selection, so a pick inside the window shows it again and arms over it with no
-- search. Session memory like the snapshot, never written anywhere. A reading goes when
-- a purchase of its line settles, when its line's terms move (its revision), when another
-- of this surface's searches of the same item answers, and with the visit.
own.readings = {}

-- What a line's reading said it costs, kept once another search of its item displaced the
-- reading: an estimate from then on (own.readingOf), gone with a new reading or a purchase.
own.displaced = {}
function own.displace(uid, reading)
    own.readings[uid] = nil
    if type(reading) == "table" and reading.cost ~= nil then
        own.displaced[uid] = { taskUid = uid, revision = reading.revision, at = reading.at,
            cost = reading.cost }
    end
end
own.pickSerial = 0

-- THE LINES LOOKED AT AND LEFT (Retail and WoW Forever): picked by hand this visit, a click on the
-- row or the finder's pick, and left for another with their quantity and max price as they were.
-- Once it goes round past the end of its list the walk passes them (own.nextLine), until a line is
-- selected by anything but the walk (`own.wentRound`). A line the finder's pick put on the list is
-- written down, not looked at, except where the next one picked is another version of the same
-- item. The walk leaving a line leaves no mark.
own.leftAlone = {}

function own.notePicked(uid, added)
    local task = taskByUid(uid)
    if task == nil or (own.looked ~= nil and own.looked.uid == uid) then return end
    own.leftAlone[uid] = nil
    own.looked = { uid = uid, added = added == true, qty = task.requestedQty, cap = task.capCopper }
end

function own.noteLeft(to)
    local was = own.looked
    own.looked = nil
    if to ~= nil and own.handing == to then return end
    own.wentRound = nil
    local task = was ~= nil and taskByUid(was.uid) or nil
    if task == nil then return end
    local written = was.added and (to == nil or itemIdFor(to) ~= itemIdFor(was.uid))
    own.leftAlone[was.uid] = not written and task.requestedQty == was.qty and task.capCopper == was.cap
        or nil
end

-- Whether `task` keeps its reading in that store: a Shopping line on these clients' modern
-- house, which holds each item's answer apart where the legacy one holds one page. Every
-- other row keeps the one held reading it always had.
function own.keepsReadings(task)
    return type(task) == "table" and own.scopeOf(task) == "shopping" and own.updatedClient()
        and ask("AuctionGeneration") == "modern"
end

-- Whether `held` still describes `task`: read at its revision, inside the window a posting
-- reading stands (`BBB:AHPostRevalidateMaxAge`).
function own.readingStands(held, task)
    if type(held) ~= "table" or type(held.result) ~= "table" or type(task) ~= "table"
        or held.taskUid ~= task.taskUid or held.revision ~= task.revision then
        return false
    end
    local at, now = tonumber(held.at), frameNow()
    local window = tonumber((ask("AHPostRevalidateMaxAge"))) or UI.CONFIRM_FRESHNESS_MAX or 30
    return at ~= nil and now ~= nil and (now - at) <= window
end

-- Line `task`'s reading at the revision it was made for, and whether it still stands: the
-- pane's for the selected line, else the kept one. The figure its Cost cell draws is worked out
-- once, as the reading lands (own.noteCost, UI/ShoppingCosts.lua).
function own.readingOf(task)
    local held = own.readings[task.taskUid]
    if task.taskUid == selected then held = snapshot end
    if type(held) ~= "table" or type(held.result) ~= "table" or held.taskUid ~= task.taskUid
        or held.revision ~= task.revision then
        held = own.displaced[task.taskUid]
        return held ~= nil and held.revision == task.revision and held or nil, false
    end
    return held, own.readingStands(held, task)
end

function own.landed(task, reading, fields)
    own.displaced[task.taskUid] = nil
    if own.noteCost ~= nil and type(reading) == "table" and type(reading.result) == "table" then
        own.noteCost(task, reading, fields)
    end
    return reading
end

-- The answer just read for line `task`, `reading`, with its cost: ranked again under the line as
-- it stands where the player edited it while its search was out.
function own.answered(task, reading, fields)
    local row = taskByUid(task.taskUid)
    if isLocal(row) and own.scopeOf(row) == "shopping" and row.revision ~= task.revision then
        local again = own.reranked(row, reading)
        if again ~= nil then return again end
    end
    return own.landed(task, reading, fields)
end

-- The word line `uid`'s last search left (recordStatus), and the selected line.
function own.runEntry(uid) return runCache[uid] end
function own.selectedUid() return selected end
own.purse, own.frameClock = playerMoney, frameNow

-- An answer for `uid` landed: every other line's reading of the same item addressed what
-- that search replaced, and goes; the selected line, losing its own, is read again.
function own.crossReadings(uid)
    local itemId = itemIdFor(uid)
    if itemId == nil then return end
    for other, reading in pairs(own.readings) do
        if other ~= uid and itemIdFor(other) == itemId then own.displace(other, reading) end
    end
    if selected ~= nil and selected ~= uid and itemIdFor(selected) == itemId
        and type(snapshot) == "table" and snapshot.taskUid == selected and snapshot.watch ~= true
        and own.keepsReadings(taskByUid(selected)) then
        own.displace(selected, snapshot)
        dropSnapshot()
        own.holdWalkRead(selected, notice)
        if own.scheduleRefresh ~= nil then own.scheduleRefresh() end
    end
end

--- A search answer the coordinator claimed for `itemKey` (AHCoordinator.lua `finish`;
--- Retail and WoW Forever). Where another lane read the item (the posting lane, the cancel
--- scan, Watch), the game replaced what every Shopping reading of it addressed: a line's kept
--- reading goes, so its next pick reads it again, and so does the selected line's, which
--- arms nothing until it is read again. This surface's own searches answer through
--- own.crossReadings.
function BBB:ShoppingResultClaimed(itemKey, family, band)
    if type(itemKey) ~= "table" or not own.updatedClient() then return end
    if band ~= "W" and (family == nil or family == "buy") then return end
    local itemId = tonumber(itemKey.itemID)
    if itemId == nil then return end
    for uid, reading in pairs(own.readings) do
        if itemIdFor(uid) == itemId then own.displace(uid, reading) end
    end
    local held = own.heldReading
    if type(held) == "table" and itemIdFor(held.taskUid) == itemId then own.heldReading = nil end
    if type(snapshot) == "table" and snapshot.watch ~= true and snapshot.taskUid == selected
        and selected ~= nil and itemIdFor(selected) == itemId
        and own.keepsReadings(taskByUid(selected)) then
        own.displace(selected, snapshot)
        dropSnapshot()
        if own.scheduleRefresh ~= nil then own.scheduleRefresh() end
    end
end

-- ── The market sweep's hold ──────────────────────────────────────────────────
--
-- On the legacy house the automatic sweep holds every search of the visit, and the search
-- rule answers `throttled` for it as for a spent visit. The bar names the sweep and offers
-- the player's pause (UI/Auctioning.lua `UI.SweepHold`); a refusal the sweep made, or a
-- run it stopped, goes once nothing holds the searches.

-- "pausable", "pausing" or "held" while the sweep holds the searches, else nil.
function own.sweepHold()
    if type(UI.SweepHold) ~= "table" then return nil end
    return UI.SweepHold.which()
end

-- A search that could not run, as the pane keeps it: one the market sweep refused is
-- marked so, and goes when the hold does.
function own.refusal(uid, why)
    local refusal = why or "client_error"
    return { taskUid = uid, refusal = refusal,
        sweep = (refusal == "throttled" and own.sweepHold() ~= nil) or nil }
end

-- The reading's refusal, unless it was the sweep's and the sweep no longer holds.
function own.settleSweepRefusal()
    if type(snapshot) == "table" and snapshot.sweep and own.sweepHold() == nil then
        dropSnapshot()
    end
end

-- Whether the hold stopped what the pane is waiting on: the search for line `uid` (any
-- line for nil), or the run, still holding.
function own.heldFor(uid)
    local held = (type(snapshot) == "table" and snapshot.sweep == true
        and (uid == nil or snapshot.taskUid == uid))
        or (run ~= nil and run.running ~= true and run.stopped == "throttled"
            and run.sweep == true)
    return held and own.sweepHold() ~= nil
end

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
function BBB:ShoppingSelect(taskUid, reveal)
    if taskUid ~= nil and type(taskUid) ~= "string" then return false end
    if taskUid ~= nil and taskByUid(taskUid) == nil then return false end
    if selected ~= taskUid then
        -- A selection changed on another tab is no answer to a listing the player cannot
        -- see: Watch lets the listing go without remembering it, and may find it again.
        local hit = own.watchHit
        if type(hit) == "table" and hit.taskUid ~= taskUid and not own.watchViewVisible() then
            ask("WatchHitGone", hit.taskUid)
        end
        -- What the player was typing for the line they are leaving is settled onto
        -- THAT line first — never carried onto the one they picked.
        own.settleDrafts()
        own.noteLeft(taskUid)
        own.pickSerial = own.pickSerial + 1
        -- A READING SURVIVES A DESELECT AND RESELECT of its own task (a click on the
        -- selected row lets go of it): kept aside while nothing is selected, it is the
        -- pane's again while it is younger than the press's freshness bound and the task
        -- is at the revision it was read for. Another task picked, or an older reading,
        -- searches again. A Shopping line on Retail and WoW Forever keeps its own instead,
        -- whatever is picked between (own.readings).
        -- A reading Watch found is never brought back without Watch.
        if type(snapshot) == "table" and snapshot.taskUid == selected
            and type(snapshot.result) == "table" and snapshot.watch ~= true then
            if own.keepsReadings(taskByUid(selected)) then
                own.readings[selected] = snapshot
            else
                own.heldReading = snapshot
            end
        end
        selected = taskUid
        dropSnapshot()
        -- A read held for the line left is not this one's to wait on (own.noteSight).
        own.walkRead = nil
        local held = own.heldReading
        if held ~= nil and taskUid ~= nil then
            own.heldReading = nil
        end
        local arriving = taskByUid(taskUid)
        if own.keepsReadings(arriving) then
            held = own.readings[taskUid]
            own.readings[taskUid] = nil
            if own.readingStands(held, arriving) then snapshot = held end
        elseif held ~= nil and taskUid ~= nil and held.taskUid == taskUid then
            local task, now = taskByUid(taskUid), frameNow()
            local at = tonumber(held.at)
            if task ~= nil and held.revision == task.revision and at ~= nil and now ~= nil
                and (now - at) <= (UI.CONFIRM_FRESHNESS_MAX or 30) then
                snapshot = held
            end
        end
        forgetTaskState(taskUid)
        -- A line the walk brought up is a hand-on, noted before the paint that arms it.
        own.handOn = taskUid ~= nil and own.handing == taskUid and { uid = taskUid } or nil
        own.lostUid = nil
        if taskUid ~= nil then own.passed[taskUid] = nil end
        -- And its press: a review standing over the task left behind is one no paint of
        -- this task can clear, and would hold the primary slot greyed.
        abandonReviews(nil, taskUid)
        if own.updatedClient() then own.releaseStanding(taskUid) end
        -- The player's own pick (own.playerPicked) is that line's alone.
        if own.playerPicked ~= taskUid then own.playerPicked = nil end
        if own.asked ~= taskUid then own.asked = nil end
        -- A delete question asked about one list does not stand over a row of another:
        -- under "All lists" the header's presses act on the selected row's list, so
        -- the question would name one list while Delete acted on the next.
        if own.confirmDelete and own.contextListId() ~= own.confirmDelete.list.id then
            own.confirmDelete = nil
        end
    end
    local task = reveal and taskByUid(taskUid)
    if task and task.scope ~= "watch" and own.filter ~= "all" and own.filter ~= task.listKey then
        return self:ShoppingPickList(task.listKey)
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
-- Every write goes through ShoppingLists.lua, which refuses a write past its caps with a
-- sentence (shown on the header's message line) and never truncates. None of these edits
-- is a confirmation shape; the purchase is still Buy next, and a line edited under an
-- armed press STOPS it (AHBuy.lua's `list_changed`).

-- The header's message: the last add, copy or refusal, until the next press.
function own.say(text, kind)
    if type(text) == "string" and text ~= "" then
        own.message = { text = text, kind = kind or "ok" }
    else
        own.message = nil
    end
end

-- The Watch tab's message line: the last add, or a refusal about one of its items.
function own.watchSay(text, kind)
    if type(text) == "string" and text ~= "" then
        own.watchMessage = { text = text, kind = kind or "ok" }
    else
        own.watchMessage = nil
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

-- Watch's own list (WoW Forever), read once per write as the player's lists are; nil
-- where Watch is not offered or nothing was ever added.
function own.watchList()
    if not own.watchOffered() then return nil end
    local generation = ask("ShoppingLocalGeneration")
    if not own.watchListRead or own.watchListGeneration ~= generation then
        local list = ask("ShoppingLocalWatchList")
        own.watchListCache = type(list) == "table" and list or nil
        own.watchListRead, own.watchListGeneration = true, generation
    end
    return own.watchListCache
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
        if own.updatedClient() then own.releaseStanding(nil) end
    end
    -- A watch item written by another door than this pane's own (the pane refuses an edit
    -- while Watch runs): the reading on screen is ranked again under the item as it
    -- stands, as the pane's own edit leaves it, so nothing over its max price stays armed.
    local row = taskByUid(selected)
    if row ~= nil and row.scope == "watch" and searched()
        and snapshot.revision ~= row.revision then
        own.lineEdited(selected)
    end
    -- A draft whose line is gone has nothing left to be saved onto.
    if own.capDraftKey ~= nil and taskByUid(own.capDraftKey) == nil then own.dropDrafts() end
    if own.qtyDraftKey ~= nil and taskByUid(own.qtyDraftKey) == nil then own.dropDrafts() end
    if own.confirmDelete then own.checkDelete(true) end
    -- A purchase standing for a line that no longer stands selected, or no longer stands at
    -- all, is handed back here, inside the call that moved the lines or the selection, before
    -- any frame its press could be clicked in: no press over another line can finish it.
    if own.updatedClient() then
        own.releaseStanding(taskByUid(selected) ~= nil and selected or nil)
    end
    own.holdHiddenSearch()
    own.noteSight()
    own.runWalkRead()
end

-- The client's own name for an item, else the addon's saved name for it, or its id, for
-- a sentence.
function own.itemName(itemId)
    local name = ask("AHSearchItemName", itemId)
    if type(name) == "string" and name ~= "" then return name end
    name = ask("SavedItemName", itemId)
    if type(name) == "string" and name ~= "" then return name end
    return "#" .. tostring(itemId)
end

-- The list an item added from the header goes on: the one showing, else the
-- selected line's, else the first, else a new one under the default name.
function own.targetList()
    local listId = own.filterListId(own.filter)
    if listId ~= nil then return listId end
    local row = taskByUid(selected)
    if isLocal(row) and own.scopeOf(row) == "shopping" then return row.listId end
    local first = own.lists()[1]
    if first ~= nil then return first.id end
    return BBB:ShoppingLocalCreateList(TEXT.defaultListName())
end

-- The figures a line can save, read through the quote the in-game menus may read, for the
-- line the editor or a press is about and, at the list's fill press, each line of that list
-- with no max price (BBB:ShoppingFillListCaps). nil when no price source is open — the kill
-- switch, a closed window. Every figure here can become a saved max price, so it is the
-- quote with another player's scan left out (Bridge.lua `OwnItemPriceQuote`; `peerLed`
-- marks one such a scan led).
function own.quote(itemId, variant)
    local quote = ask("OwnItemPriceQuote", itemId, variant)
    if type(quote) ~= "table" then return nil end
    return quote
end

-- The quote a line's editor and far-below words read, and whether the line names a
-- variant whose own figure is not held. A variant line reads only its own delivered row,
-- never the item's any-variant figure as its own (nil, true where none is held).
function own.lineQuote(task)
    local suffix = type(task) == "table" and tonumber(task.suffix) or nil
    if suffix == nil or suffix == 0 then return own.quote(task.itemId), false end
    local variant = ask("ItemSuffixBonus", task.itemId, suffix)
    if variant == nil then return nil, true end
    local quote = own.quote(task.itemId, variant)
    if quote == nil or quote.variantExact ~= true then return nil, true end
    return quote, false
end

-- A Watch line's name: a variant's full name (the game's, else composed) and the end of
-- it that is never cut, else the item's own name.
function own.versionName(itemId, suffix)
    suffix = tonumber(suffix)
    if suffix ~= nil and suffix > 0 then
        local name, _, tail = ask("ItemVersionName", itemId, suffix)
        if type(name) == "string" and name ~= "" then return name, tail end
    end
    return own.itemName(itemId), nil
end

-- The item's quality from the client's item data, or nil.
function own.itemQuality(itemId)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemQualityByID or nil
    if type(read) ~= "function" then return nil end
    local ok, quality = pcall(read, itemId)
    return ok and tonumber(quality) or nil
end

-- The figure a max price nobody typed is held against at the press (AHBuy.lua check
-- 8c): the item's market value, else its min buyout, never another player's nor one the
-- delivered row's own verdict leaves unsupported (BBB:ItemUnitValue's rule), with what
-- names its source and age. nil where nothing open prices the item. `shown` keeps a
-- figure the verdict leaves unsupported: the one the pane shows, which an offer is held to.
function own.heldFigure(itemId, shown)
    local id = tonumber(itemId)
    return own.heldOf(id and own.quote(id) or nil, shown)
end

function own.heldOf(quote, shown)
    if type(quote) ~= "table" then return nil end
    if quote.market and (shown or quote.marketUnsupported ~= true) then
        return { copper = quote.market, basis = "market", source = quote.marketSource,
            asOf = quote.marketAsOf, fetchedAt = quote.fetchedAt }
    end
    if quote.buyout and (shown or quote.buyoutUnsupported ~= true) then
        return { copper = quote.buyout, basis = "buyout", source = quote.source,
            asOf = quote.asOf, fromScan = quote.fromScan, fetchedAt = quote.fetchedAt }
    end
    return nil
end

-- What `quote` says one unit is worth, for what a line is estimated at, which of its units are dear
-- and the max price a press sets: own.heldOf's figure, but a min buyout far under its own reading's
-- level gives way to that level, or to none (BBB:ItemUnitValue's rule). That question at the
-- press may be held to the listing itself, which only asks it once more.
function own.worthOf(quote)
    local held = own.heldOf(quote)
    if held ~= nil and held.basis == "buyout" and quote.buyoutFarUnder == true then
        held.copper = tonumber(quote.buyoutLevel)
    end
    return held ~= nil and held.copper ~= nil and held or nil
end

-- The figure a press on the line `uid` is held against: a version's own delivered figure,
-- never the item's any-variant one, else the item's. A listing bought at its own price is
-- held against the figure the pane shows.
function own.heldFigureFor(uid, itemId)
    local task = taskByUid(uid)
    -- A deal is bounded by what a vendor pays, never by a held market figure.
    if type(task) == "table" and task.deal then return nil end
    local shown = own.anyPrice(task)
    if isLocal(task) and (tonumber(task.suffix) or 0) > 0 then
        return own.heldOf((own.lineQuote(task)), shown)
    end
    return own.heldFigure(itemId, shown)
end

-- A held figure's source and age, in the tooltip's words, from what the press read; `bare`
-- without their verb ("24 m ago").
function own.heldAgeText(held, bare)
    if type(held) ~= "table" or type(BBB.PriceAgeText) ~= "function" then return nil end
    local ok, words = pcall(BBB.PriceAgeText, BBB, { source = held.source, asOf = held.asOf,
        fromScan = held.fromScan == true, marketSource = held.source,
        marketAsOf = held.asOf, fetchedAt = held.fetchedAt },
        held.basis == "market" and "market" or nil, true, bare == true)
    return ok and type(words) == "string" and words or nil
end

-- What an edit of the SELECTED line does to the pane: a press standing over the old
-- line stands down (it would stop on `list_changed` anyway), and a reading already
-- on screen is ranked again under the new cap (own.reranked).
function own.lineEdited(key)
    if key ~= selected then return end
    own.handBack(key)
    abandonReviews(key)
    ack, ackPrompt, quoteShown = nil, nil, nil
    if not searched() then return end
    local row = taskByUid(key)
    local again = isLocal(row) and own.reranked(row, snapshot) or nil
    if again == nil then
        dropSnapshot()
        return
    end
    snapshot = again
end

-- Line `row`'s reading `held` RE-RANKED under the line as it stands — arithmetic over the answer
-- it holds, never a new query — or nil where its rows cannot be ranked.
function own.reranked(row, held)
    local result = held.result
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
    if type(eligible) ~= "table" then return nil end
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
    copy.capped = row.capCopper ~= nil
    copy.coverageText = ask("AHSearchCoverageText", copy)
    copy.outcomeText = ask("AHSearchOutcomeText", copy)
    -- Re-ranked, a reading Watch found is still Watch's.
    return own.landed(row, { taskUid = row.taskUid, result = copy, revision = row.revision,
        at = held.at, funds = held.funds, watch = held.watch, watchDwell = held.watchDwell }, nil)
end

-- On Retail and WoW Forever, where a figure typed in the editor is the line's as it is typed,
-- a draft the line cannot take holds the press under that draft's own reason, the one its
-- box states (own.paintEditor): a block whose second member resolves the sentence, marked
-- `typed` since the pane says it under the box already. Nil for none.
function own.draftReason(uid, capBox)
    if capBox ~= nil and own.capRefused then
        local copper = capBox:GetCopper()
        return { "SHOP_LIST_REFUSE_CAP", function()
            return own.capRefusal(copper) or TEXT.capRefusedBlock()
        end, typed = true }
    end
    if capBox ~= nil and not capBox:IsValid() then
        return { "SHOP_EDIT_CAP_INVALID", TEXT.capInvalid, typed = true }
    end
    if capBox ~= nil and capBox:GetCopper() == nil then
        local row = taskByUid(uid)
        if isLocal(row) and row.capCopper ~= nil then
            return { "SHOP_BUY_DRAFT", TEXT.draftPending, typed = true }
        end
    end
    if own.qtyRefused ~= nil and own.qtyDraftKey == uid and own.draftPending(uid) then
        return { "SHOP_LIST_REFUSE_QTY", TEXT.qtyRefused, typed = true }
    end
    return nil
end

-- The sentence the pane says for a greyed row: the press's own reason.
function own.blockText(block)
    if type(block) == "table" and type(block[2]) == "function" then return block[2] end
    local key = block and block[1]
    if key == "SHOP_BUY_DRAFT" then return TEXT.draftPending end
    if key == "SHOP_BUY_CAP_REFUSED" then return TEXT.capRefusedBlock end
    if key == "SHOP_BUY_CAP_MISSING" then return TEXT.noCapYet end
    if key == "SHOP_BUY_LINE_DONE" then return TEXT.lineDone end
    if key == "SHOP_RELEASE_OFF" then return TEXT.releaseOff end
    if key == "SHOP_BUY_MERCHANT" then return TEXT.merchantSells end
    -- A plan row's block (`own.planBlock`): the lane's own sentence, by its key.
    return function() return label(key, block[2]) end
end

-- Why a PLAN row arms nothing whatever a reading says (the greyed press's key and
-- English plus the lane's refusal word), or nil: a block the server compiled `blocked`
-- renders with no Buy affordance (spec 04 section 5.4), and no search is spent on it.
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
-- lane's remainder (never the stock offset). A plan task that declares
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

-- The same for a write about line `key`: a refusal about an item of Watch's list is said
-- on the Watch tab, any other on the Shopping header.
function own.answerFor(key, ok, code, sentence)
    if ok == nil then
        local say = own.isWatchUid(key) and own.watchSay or own.say
        say(sentence or code, "error")
    end
    return ok, code, sentence
end

-- Whether `key` is an item of Watch's list while Watch runs: its list is fixed then, and
-- every edit of it is refused before any write.
function own.watchFixed(key)
    if not own.isWatchUid(key) then return false end
    local state = ask("WatchState")
    return type(state) == "table" and state.running == true
end

-- The refusal of an edit while Watch runs, said on the Watch tab.
function own.refuseFixed()
    local sentence = ask("WatchRefusalText", "fixed")
    own.watchSay(sentence, "error")
    if own.inPaint and own.scheduleRefresh ~= nil then
        own.scheduleRefresh()
    else
        BBB:ShoppingRefresh()
    end
    return nil, "fixed", sentence
end

--- Show one list. A selected row the new list does not carry is let go of.
function BBB:ShoppingPickList(filter)
    if filter ~= "all" and filter ~= "synced" then
        local listId = own.filterListId(filter)
        if listId == nil or own.listById(listId) == nil then return false end
    elseif filter == "synced" and not own.hasPlanRows() then
        return false
    end
    own.listChosen = true
    if own.filter ~= filter then
        own.filter, own.viewCache = filter, nil
        own.confirmDelete, own.editing, own.runRefusal = nil, nil, nil
        own.say(nil)
        -- A selected item of Watch's list is not this mount's to let go of.
        local row = taskByUid(selected)
        if row ~= nil and own.scopeOf(row) == "shopping" and filter ~= "all"
            and row.listKey ~= filter then
            BBB:ShoppingSelect(nil)
            return true
        end
        -- The selection kept stands at another index of the new rows: scrolled to again.
        for _, view in ipairs(views) do view.scrolledTo = nil end
    end
    BBB:ShoppingRefresh()
    return true
end

--- Show list `listId` of the player's own with a line still to buy picked: the first of `lines`
--- (`{ itemId }` each, as the press that wrote the list handed them over) it holds, else its
--- first such line, else its first. One a merchant sells for less is picked only where no other
--- is left. At an open house the line is read as the tab comes into view (Retail and WoW
--- Forever). Answers whether the list is shown.
function BBB:ShoppingShowList(listId, lines)
    local filter = "local:" .. tostring(listId)
    if not self:ShoppingPickList(filter) then return false end
    local first, left, open, openOf = nil, nil, nil, {}
    for _, row in ipairs(viewRows()) do
        first = first or row
        if not own.boughtOut(row) then
            left = left or row
            if not own.atMerchant(row) then
                open = open or row
                openOf[row.itemId] = openOf[row.itemId] or row
            end
        end
    end
    local pick = nil
    for _, line in ipairs(type(lines) == "table" and lines or {}) do
        pick = pick or openOf[tonumber(line.itemId) or 0]
    end
    pick = pick or open or left or first
    if pick == nil then return true end
    BBB:ShoppingSelect(pick.taskUid)
    own.holdPicked()
    own.runWalkRead()
    return true
end

--- The picker's entries: every row, the synced plan's rows where a plan carries
--- any, and each of the player's own lists in their order, each with its count.
function BBB:ShoppingListChoices()
    local total, synced = 0, 0
    for _, task in ipairs(scopedTasks()) do
        if task.scope ~= "watch" then total = total + 1 end
        if task.source == "plan" then synced = synced + 1 end
    end
    local out = { { id = "all", label = TEXT.allLists(), count = total } }
    if synced > 0 then
        out[#out + 1] = { id = "synced", label = TEXT.syncedLists(), count = synced }
    end
    -- A list's count is of the lines the player sees: on Retail a line naming a version is hidden
    -- (own.localRows). The Classic manifests count as before.
    local hidden = own.updatedClient() and not own.versionLines()
    for _, list in ipairs(own.lists()) do
        local count = 0
        for _, line in ipairs(list.lines or {}) do
            if not (hidden and line.suffix ~= nil) then count = count + 1 end
        end
        out[#out + 1] = { id = "local:" .. tostring(list.id), listId = list.id,
            name = list.name, label = list.name, count = count }
    end
    return out
end

--- Make a new list and show it. Answers its id, or nil, the refusal word and its
--- sentence (which the header also says).
function BBB:ShoppingCreateList(name)
    local id, code, sentence = own.answer(BBB:ShoppingLocalCreateList(name))
    if id ~= nil then
        own.filter, own.viewCache, own.editing = "local:" .. tostring(id), nil, nil
        own.listChosen = true
        own.say(nil)
        local row = taskByUid(selected)
        if row ~= nil and own.scopeOf(row) == "shopping" and row.listKey ~= own.filter then
            own.settleDrafts()
            selected = nil
            dropSnapshot()
            if own.updatedClient() then own.releaseStanding(nil) end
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
-- A line whose purchase the lane is still observing, or holds unconfirmed at this
-- market. Removing it, or its list, would leave that purchase held with no line to show
-- it, and the item added back would arm a second purchase with no word between them.
function own.lineHeld(uid)
    if type(uid) ~= "string" then return false end
    local state = ask("AHBuyState")
    if type(state) == "table" and type(state.attempt) == "table"
        and state.attempt.taskUid == uid then
        return true
    end
    local pending = ask("AHBuyPending", { market = true })
    for _, held in ipairs(type(pending) == "table" and pending or {}) do
        if held.taskUid == uid then return true end
    end
    return false
end

function TEXT.lineHeld()
    return label("SHOP_LINE_HELD", "A purchase on this line is not confirmed yet; check your"
        .. " bags and mail first.")
end

function TEXT.watchItemHeld()
    return label("SHOP_WATCH_ITEM_HELD", "A purchase of this item is not confirmed yet; check"
        .. " your bags and mail first.")
end

function TEXT.listHeld()
    return label("SHOP_LIST_HELD", "A purchase on this list is not confirmed yet; check your"
        .. " bags and mail first.")
end

-- The list handed out by own.lists stays the same table until the next write.
own.DELETE_SECONDS = 10

function own.checkDelete(repainting)
    local question = own.confirmDelete
    if not question then return nil end
    local now, old = frameNow(), question.list
    local list = own.listById(own.contextListId())
    if not list or list.id ~= old.id or now < question.at or now - question.at >= own.DELETE_SECONDS then
        own.confirmDelete = nil
        return nil
    end
    if list ~= old then
        -- Only a repaint can ask about a new count. A click still sees the old question.
        if not repainting or list.name ~= old.name or #list.lines == #old.lines then
            own.confirmDelete = nil
            return nil
        end
        question.list, question.changedAt = list, now
    end
    return question
end

function own.deletePress(view, confirm)
    if confirm then
        local question = own.checkDelete()
        if question and question.view == view then
            if question.changedAt and frameNow() - question.changedAt < (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
                return
            end
            return BBB:ShoppingDeleteList(question.list.id)
        end
    else
        local list = own.listById(own.contextListId())
        if not list then return end
        own.confirmDelete, own.editing = { list = list, view = view, at = frameNow() }, nil
        UI.ExpireConfirmation(own, own.DELETE_SECONDS, function()
            if not own.confirmDelete then return end
            own.confirmDelete = nil
            BBB:ShoppingRefresh()
        end)
    end
    BBB:ShoppingRefresh()
end

function BBB:ShoppingDeleteList(listId)
    for _, row in ipairs(own.localRows()) do
        if row.listId == listId and own.lineHeld(row.taskUid) then
            own.confirmDelete = nil
            local ok, code, sentence = own.answer(nil, "list_held", TEXT.listHeld())
            BBB:ShoppingRefresh()
            return ok, code, sentence
        end
    end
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
        -- The picker is closed while the press is made, so the header says where the
        -- list went.
        local list, now = own.listById(listId)
        if list ~= nil and now ~= nil then
            own.say(TEXT.moved(list.name, now, #own.lists()))
        end
    end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

--- Add an item to the list showing (else the selected line's list, the first, or a
--- new one), and select its line so the editor opens on it. `suffix` names one version
--- of a piece of gear (WoW Forever; 0 for gear with one). `opts.notDeals`: never onto the
--- Market's deals list (`origin = "deals"`), the next of the player's lists or a new one
--- taking its place; `opts.keep`: a line of the player's lists already holding the item and
--- version is written nothing, only picked, and answered with "held". Answers the line key.
function BBB:ShoppingAddItem(itemId, qty, capCopper, basis, suffix, opts)
    opts = type(opts) == "table" and opts or {}
    -- On WoW Forever every door puts a piece of gear on as one version, by the finder's rule
    -- (own.versionOfPick): a piece of one version as that one, and a green that comes in
    -- versions not at all, the refusal for its caller to say.
    if suffix == nil and own.versionLines() then
        local named, word = own.versionOfPick(itemId, nil, nil)
        if word ~= nil then
            return nil, word, TEXT.slashNeedsVariant(own.itemName(itemId))
        end
        suffix = named
    end
    if opts.keep then
        -- The list an add would fill first, then the rest in the player's order.
        local target = own.filterListId(own.filter)
        local lists = own.lists()
        for pass = 1, 2 do
            for _, list in ipairs(lists) do
                if (pass == 1) == (list.id == target) then
                    for _, line in ipairs(list.lines or {}) do
                        if line.itemId == itemId and own.sameVersion(line.suffix, suffix) then
                            BBB:ShoppingSelect(line.key)
                            return line.key, "held"
                        end
                    end
                end
            end
        end
    end
    local picked = taskByUid(selected)
    local made = own.filterListId(own.filter) == nil
        and not (isLocal(picked) and own.scopeOf(picked) == "shopping")
        and own.lists()[1] == nil
    local listId, code, sentence = own.answer(own.targetList())
    if listId ~= nil and opts.notDeals and (own.listById(listId) or {}).origin == "deals" then
        listId = nil
        for _, list in ipairs(own.lists()) do
            if list.origin ~= "deals" then
                listId = list.id
                break
            end
        end
        if listId == nil then
            made = true
            listId, code, sentence = own.answer(BBB:ShoppingLocalCreateList(TEXT.defaultListName()))
        end
    end
    if listId == nil then
        BBB:ShoppingRefresh()
        return nil, code, sentence
    end
    -- Whether the list already holds the item: the add then raises that line.
    local held = false
    for _, line in ipairs((own.listById(listId) or {}).lines or {}) do
        if line.itemId == itemId and own.sameVersion(line.suffix, suffix) then held = true end
    end
    local key
    key, code, sentence = own.answer(BBB:ShoppingLocalAddItem(listId, itemId, qty or 1,
        capCopper, basis, suffix))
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
    local name = own.versionName(itemId, suffix)
    if type(line) == "table" and tonumber(line.qty) ~= nil then
        own.say(TEXT.raised(name, list and list.name or "", line.qty))
    else
        own.say(TEXT.added(name, list and list.name or ""))
    end
    BBB:ShoppingSelect(key)
    return key
end

-- THE HEADER'S FINDER (Retail and WoW Forever): a pick puts the item on the list in view as
-- a line, or finds the line already there, picks it as a click on it does, and hands the
-- keyboard to its Quantity box on the next paint with the figure selected, after the finder
-- has let go of its own. On WoW Forever a piece of gear goes on as the version the pick
-- names (own.versionOfPick); a link naming a random suffix, and elsewhere a piece the list
-- cannot tell apart by version, is refused in the slash command's words. Answers whether the
-- pick took, and the finder's refusal word.
function own.findPick(itemId, link, suffix)
    itemId = tonumber(itemId)
    if itemId == nil then return false end
    local versions = own.versionLines()
    if (type(link) == "string" and own.linkNamesSuffix(link))
        or (not versions and ask("ItemVersionKind", itemId) == "versions") then
        own.say(TEXT.slashVariant(own.itemName(itemId)), "error")
        own.scheduleRefresh()
        return false, "ambiguous"
    end
    if versions then
        local named, word = own.versionOfPick(itemId, link, suffix)
        if word ~= nil then
            local pair = word ~= "needs_version" and own.WATCH_REASONS[word] or nil
            if pair ~= nil then
                own.say(label(pair[1], pair[2]), "error")
                own.scheduleRefresh()
            end
            return false, word
        end
        suffix = named
    else
        suffix = nil
    end
    local key = nil
    for _, row in ipairs(viewRows()) do
        if key == nil and isLocal(row) and row.itemId == itemId
            and own.sameVersion(row.suffix, suffix) then
            key = row.taskUid
        end
    end
    local added = key == nil
    if added then
        local code
        key, code = BBB:ShoppingAddItem(itemId, 1, nil, nil, suffix)
        if key == nil then return false, code end
    end
    own.playerPicked = key
    own.pick(key, added)
    own.focusQtyFor = key
    own.scheduleRefresh()
    return true
end

-- Whether a line of the player's own may name one version of a piece of gear: WoW Forever,
-- where the shipped version table loaded (ItemSuffixes.lua).
function own.versionLines()
    return ask("GetGameVersion") == "forever" and type(BBB.ItemVersionOfLink) == "function"
        and type(BBB.ItemSuffixBonus) == "function"
end

-- Whether two lines' suffixes name one version: a piece of one version's line names it as 0, or
-- (an older build's, or another door's) not at all (ShoppingLists.lua's addOne reads them alike).
function own.sameVersion(a, b)
    return (a or 0) == (b or 0)
end

-- The version a pick names, by Watch's rule (BBB:ShoppingWatchAdd): a link names its own and
-- wins; a green named by no version answers "needs_version" unsaid, the finder listing its
-- versions; a piece with one version is 0; anything else, a pet included, is the item alone.
-- Answers the suffix (nil for the item alone), or nil and the refusal word.
function own.versionOfPick(itemId, link, suffix)
    if type(link) == "string" then
        local lid, named, why = ask("ItemVersionOfLink", link)
        if lid == itemId then
            if why == "many" then return nil, "versions_many" end
            if why == "unknown" then return nil, "version_unknown" end
            if why == "needs_version" then return nil, "needs_version" end
            if why == nil then return named, nil end
            return nil, nil
        end
    end
    local kind = ask("ItemVersionKind", itemId)
    if kind == "versions" then
        if suffix == nil then return nil, "needs_version" end
        if type(suffix) ~= "number" or suffix <= 0
            or ask("ItemSuffixBonus", itemId, suffix) == nil then
            return nil, "version_unknown"
        end
        return suffix, nil
    end
    if kind == "plain" then return 0, nil end
    return nil, nil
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

function TEXT.everyLineBought() return label("SHOP_EVERY_LINE_BOUGHT", "Every line is bought.") end
function TEXT.merchantRest() return label("SHOP_LINES_MERCHANT", "Merchants sell the rest.") end
function TEXT.linesShort(count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_LINES_SHORT_ONE", "%d item could not be bought in full.", count)
    end
    return BBB.FormatLabel("SHOP_LINES_SHORT", "%d items could not be bought in full.", count)
end
function TEXT.findPlaceholder() return label("SHOP_FIND_PLACEHOLDER", "Find an item to buy") end
function TEXT.findHint()
    return label("SHOP_FIND_HINT",
        "Type part of a name or an item number, or shift-click or drag an item here.")
end

function TEXT.slashVariant(itemName)
    return BBB.FormatLabel("SHOP_SLASH_ADD_VARIANT",
        "%s comes in versions a shopping list cannot tell apart, so it was not added.",
        itemName)
end

function TEXT.slashNeedsVariant(itemName)
    return BBB.FormatLabel("SHOP_SLASH_ADD_NEEDS_VARIANT",
        "%s comes in variants: add one by its link.", itemName)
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

-- Whether the item link at the head of `text` names a random suffix: its item string's
-- seventh field, after the id, the enchant and the four gems. A line keeps only the id,
-- so such an item cannot be put on a list as itself. Bonus ids are not read.
function own.linkNamesSuffix(text)
    local payload = text:match("|Hitem:([^|]*)")
    if payload == nil then return false end
    local index = 0
    for field in (payload .. ":"):gmatch("([^:]*):") do
        index = index + 1
        if index == 7 then
            local suffix = tonumber(field)
            return suffix ~= nil and suffix ~= 0
        end
    end
    return false
end

--- `/bbb shop add <item link or id> [quantity] [max price]`: the chat half of the
--- add box. The item goes on the list the Shopping pane shows (else the first of the
--- player's lists, else a new one), and the answer is one chat sentence — what was
--- added and where, or why nothing was.
-- The name of the list an add from another surface would fill, in own.targetList's
-- order but creating nothing: nil where the add would make a new list.
function BBB:ShoppingTargetListName()
    local listId = own.filterListId(own.filter)
    if listId == nil then
        local row = taskByUid(selected)
        if isLocal(row) and own.scopeOf(row) == "shopping" then listId = row.listId end
    end
    local lists = own.lists()
    if listId == nil then
        local first = lists[1]
        if first == nil then return nil end
        listId = first.id
    end
    for _, list in ipairs(lists) do
        if list.id == listId then
            return type(list.name) == "string" and list.name ~= "" and list.name or nil
        end
    end
    return nil
end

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
    if own.linkNamesSuffix(text) then
        say(TEXT.slashVariant(own.itemName(itemId)))
        return nil, "item_key_ambiguous"
    end
    -- On WoW Forever a piece of gear goes on as one version, by the finder's rule.
    local suffix = nil
    if own.versionLines() then
        local link = text:find("|Hitem:", 1, true) and text or nil
        local word
        suffix, word = own.versionOfPick(itemId, link, nil)
        if word == "needs_version" then
            say(TEXT.slashNeedsVariant(own.itemName(itemId)))
            return nil, word
        elseif word ~= nil then
            local pair = own.WATCH_REASONS[word]
            say(pair and label(pair[1], pair[2]) or TEXT.slashUsage())
            return nil, word
        end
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
        capCopper and "manual" or nil, suffix)
    if key == nil then
        say(sentence or TEXT.slashUsage())
        return nil, code
    end
    local line = ask("ShoppingLocalLine", key)
    local listName = type(line) == "table" and line.listName or ""
    local name = own.versionName(itemId, suffix)
    if capCopper ~= nil then
        say(TEXT.slashAddedCap(qty, name, listName, moneyText(capCopper) or tostring(capCopper)))
    else
        say(TEXT.slashAdded(qty, name, listName))
    end
    return key
end

-- One write to a line of the player's own, and what it does to the pane. A write
-- reached from INSIDE a paint (a box that lost the keyboard because the row holding
-- it was hidden) repaints on the next frame instead of inside the paint in progress.
function own.writeLine(key, fields, after)
    if own.watchFixed(key) then return own.refuseFixed() end
    local ok, code, sentence = BBB:ShoppingLocalSetLine(key, fields)
    own.answerFor(key, ok, code, sentence)
    if ok then
        if after ~= nil then after() end
        if not own.inBatch then
            own.lineEdited(key)
        elseif key == selected then
            own.batchSelected = true
        end
    end
    -- A batch of writes repaints once, at its end.
    if own.inBatch then return ok, code, sentence end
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
        if own.isWatchUid(key) then own.watchSay(nil) else own.say(nil) end
        -- A saved figure supersedes whatever the box was holding for this line.
        if own.capDraftKey == key then
            own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused =
                nil, nil, nil, nil
        end
    end)
end

--- Save the line's max price from the market figure the editor shows — "market"
--- (the market value) or "buyout" (the min buyout) — as a FIXED copper figure
--- with that basis. The player saves a number; nothing re-reads the market later.
--- The figure is own.quote's, so another player's scan is never the one saved.
function BBB:ShoppingFillCap(key, figure)
    local row = taskByUid(key)
    -- Watch takes only a max price the player typed, so its items take no market figure.
    if not isLocal(row) or own.scopeOf(row) == "watch" then return nil, "line_missing" end
    -- A version line takes only its version's own figure.
    local quote = own.lineQuote(row)
    local copper = quote and (figure == "buyout" and quote.buyout or quote.market) or nil
    if copper == nil then return nil, "no_price" end
    return BBB:ShoppingSetLineCap(key, copper, figure == "buyout" and "buyout" or "market")
end

-- Whether this client offers the press that fills a list's empty max prices.
function own.fillListClient()
    local version = ask("GetGameVersion")
    return version == "retail" or version == "forever"
end

-- The keys of the lines of the player's list `listId` with no max price, in the list's
-- order, from the lines' own stored state; with `first`, the first alone. Watch's lines are
-- no list's.
function own.caplessLines(listId, first)
    local out = {}
    if listId == nil or not own.fillListClient() then return out end
    for _, task in ipairs(scopedTasks()) do
        if isLocal(task) and own.scopeOf(task) == "shopping" and task.listId == listId
            and task.capCopper == nil then
            out[#out + 1] = task.taskUid
            if first then break end
        end
    end
    return out
end

-- The press's hover after one that left `count` lines with no price to set theirs from.
function own.fillMissingText(count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_SET_CAPS_LEFT_ONE", "%d line has no price", count)
    end
    return BBB.FormatLabel("SHOP_SET_CAPS_LEFT", "%d lines have no price", count)
end

-- What the press sets, on its hover before one.
function own.setCapsText()
    return BBB.FormatLabel("SHOP_SET_CAPS_HINT", "To %d%% of market value, on lines with no max price.",
        BBB.AH_BUY_DEAR_PERCENT)
end

--- Set the max price of every line of the list `listId` (else the list the header acts on)
--- that has none to the dearest a unit may be before a press asks about it
--- (BBB:AHBuyDearLimit): over the item's market value, else its min buyout, stored under the
--- word of the figure it came from. Retail and WoW Forever. A figure the delivered row's own
--- verdict leaves unsupported sets nothing, nor does what one seller asks for a version
--- (BBB:QuoteOfOneSeller), which only estimates its line. Answers how many lines took one and
--- how many had no price to take it from, which the press's hover then says (own.fillHint).
function BBB:ShoppingFillListCaps(listId)
    listId = listId or own.contextListId()
    if own.caplessLines(listId, true)[1] == nil then return 0, 0 end
    -- A max price typed and not saved is the player's: saved first, so it is kept.
    own.settleDrafts()
    local filled, missing = 0, 0
    -- The rows the batch reads stand as the saved drafts left them.
    scopedTasks()
    own.inBatch = true
    local ok, err = pcall(function()
        for _, key in ipairs(own.caplessLines(listId)) do
            local task = taskByUid(key)
            local quote = task and own.lineQuote(task) or nil
            local held = ask("QuoteOfOneSeller", quote) ~= true and own.worthOf(quote) or nil
            local copper = held ~= nil and ask("AHBuyDearLimit", held.copper) or nil
            if copper == nil then
                missing = missing + 1
            elseif BBB:ShoppingSetLineCap(key, copper, held.basis) then
                filled = filled + 1
            end
        end
    end)
    own.inBatch = nil
    -- Every reading is ranked again under what was written, a raise or not.
    if own.batchSelected then
        own.batchSelected = nil
        own.lineEdited(selected)
    end
    for uid, reading in pairs(own.readings) do
        local row = taskByUid(uid)
        if isLocal(row) and reading.revision ~= row.revision then
            own.readings[uid] = own.reranked(row, reading)
        end
    end
    own.fillLeft = nil
    if ok and missing > 0 then
        own.fillLeft = { listId = listId, count = missing,
            generation = ask("ShoppingLocalGeneration") }
        own.hearPrices()
    end
    BBB:ShoppingRefresh()
    if not ok then error(err, 0) end
    return filled, missing
end

-- What the last fill left, as the press's hover says it, while it still describes the list
-- in context: any write to the lists, another list or new prices drop it. Reads no price.
function own.fillHint()
    local left = own.fillLeft
    if left == nil then return nil end
    if left.listId ~= own.contextListId() or left.generation ~= ask("ShoppingLocalGeneration") then
        own.fillLeft = nil
        return nil
    end
    return own.fillMissingText(left.count)
end

function BBB:ShoppingResetBought(key)
    if own.watchFixed(key) then return own.refuseFixed() end
    local ok, code, sentence = BBB:ShoppingLocalResetBought(key)
    own.answerFor(key, ok, code, sentence)
    if ok then own.lineEdited(key) end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

function BBB:ShoppingRemoveLine(key)
    if own.watchFixed(key) then return own.refuseFixed() end
    if own.lineHeld(key) then
        local held = own.isWatchUid(key) and TEXT.watchItemHeld() or TEXT.lineHeld()
        local ok, code, sentence = own.answerFor(key, nil, "line_held", held)
        BBB:ShoppingRefresh()
        return ok, code, sentence
    end
    -- Whatever was being typed for the line goes with it.
    if own.capDraftKey == key or own.qtyDraftKey == key then own.dropDrafts() end
    local watching = own.isWatchUid(key)
    local ok, code, sentence = BBB:ShoppingLocalRemoveLine(key)
    own.answerFor(key, ok, code, sentence)
    -- The Watch tab's last sentence was about an item that is gone now.
    if ok and watching then own.watchSay(nil) end
    if ok then own.readings[key] = nil end
    if ok and key == selected then
        selected = nil
        dropSnapshot()
    end
    -- A purchase standing over the line that went is handed back with it.
    if ok and own.updatedClient() then own.releaseStanding(selected) end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

-- ── Drafts: what the player is typing into the editor, bound to its line ─────
--
-- A typed max price or quantity is a DRAFT until Enter (or leaving the box) saves it,
-- and it belongs to the line it was typed FOR. A click on a button does not take the
-- keyboard from an edit box, so a draft can stand while the player presses other things:
--   * Buy next is greyed while the selected line holds an unsaved draft, and a press
--     racing the repaint saves the draft first (AHBuy's L1 check then stops on it);
--   * picking another line or list settles the draft onto its OWN line first (an
--     unreadable draft is dropped), and removing the line drops it;
--   * Escape puts the saved figure back and saves nothing.

-- The quantity a typed string commits as (the stepper's own clamp), or nil.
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
        local typed = own.qtyTyped(stepper.box:GetContents())
        if typed == nil or typed ~= tonumber(row.requestedQty) then return true end
    end
    return false
end

-- The quantity a typed string is taken as: the stepper's own clamp on the Classic clients;
-- on Retail and WoW Forever a figure the line cannot hold is no quantity (own.typedQty).
function own.qtyTyped(text)
    if not own.updatedClient() then return own.clampQty(text) end
    local value = tonumber(text)
    local most = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999
    if value == nil or value ~= math.floor(value) or value < 1 or value > most then return nil end
    return value
end

-- A repaint when the selected line's draft starts or stops mattering to the press
-- (and when the box starts or stops being readable), and not on every keystroke; on a
-- Watch item, whose verdicts read what a settle would save, whenever that figure changes.
function own.draftSignature()
    return (own.draftPending(own.editorKey) and "p" or "-")
        .. ((own.capDraftBox ~= nil and not own.capDraftBox:IsValid()) and "i" or "-")
        .. (own.isWatchUid(own.capDraftKey) and tostring(own.capDraftSaves()) or "-")
        .. "|" .. (own.isWatchUid(own.qtyDraftKey) and tostring(own.qtyDraftSaves()) or "-")
end

-- The max price a settle would save from the max price box: its copper, false for none, or
-- nil where it saves nothing (no draft, one that does not read or the line cannot hold, or a
-- Watch item while Watch runs, asked of the session alone: WatchState walks the list, which
-- reads these).
function own.capDraftSaves()
    local box = own.capDraftBox
    if own.capDraftKey == nil or box == nil or not box:IsValid()
        or (own.isWatchUid(own.capDraftKey) and ask("WatchRunning") == true) then
        return nil
    end
    local copper = box:GetCopper()
    if copper ~= nil and own.capRefusal(copper) ~= nil then return nil end
    return copper or false
end

-- The quantity a settle would save from the quantity box, or nil where it saves nothing.
function own.qtyDraftSaves()
    local stepper = own.qtyDraftBox
    if own.qtyDraftKey == nil or stepper == nil or stepper.box == nil
        or (own.isWatchUid(own.qtyDraftKey) and ask("WatchRunning") == true) then
        return nil
    end
    return own.qtyTyped(stepper.box:GetContents())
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
    -- Watch's list is fixed while it runs: the draft is kept and nothing is written, so a
    -- press that commits drafts first stops on the draft.
    if own.watchFixed(key) then return false end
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
    -- The same figure typed over a market one is the player's own now, so it is written.
    if row.capCopper == copper and (copper == nil or (row.capBasis or "manual") == "manual") then
        return false
    end
    if quiet then
        local cap = copper
        if cap == nil then cap = false end
        local ok, code, sentence = BBB:ShoppingLocalSetLine(key,
            { capCopper = cap, basis = "manual" })
        own.answerFor(key, ok, code, sentence)
        if ok then own.lineEdited(key) end
        return ok and true or false
    end
    return BBB:ShoppingSetLineCap(key, copper, "manual") and true or false
end

function own.saveQtyDraft(quiet)
    local key, stepper = own.qtyDraftKey, own.qtyDraftBox
    if key == nil or stepper == nil then return false end
    if own.watchFixed(key) then return false end
    local typed = stepper.box ~= nil and own.qtyTyped(stepper.box:GetContents()) or nil
    -- A figure the line cannot hold stays a draft on Retail and WoW Forever, under its reason.
    if typed == nil and own.updatedClient() then return false end
    own.qtyDraftKey, own.qtyDraftBox = nil, nil
    local row = taskByUid(key)
    if not isLocal(row) or typed == nil or typed == tonumber(row.requestedQty) then
        return false
    end
    -- The stepper holds the figure it is about to save, so the commit its own focus
    -- loss runs next finds nothing left to change.
    own.painting = true
    pcall(stepper.SetValue, stepper, typed, true)
    own.painting = false
    if quiet then
        local ok, code, sentence = BBB:ShoppingLocalSetLine(key, { qty = typed })
        own.answerFor(key, ok, code, sentence)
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
    own.qtyDraftKey, own.qtyDraftBox, own.qtyRefused = nil, nil, nil
    own.draftSeen = nil
end

-- ── What is typed is the line's (Retail and WoW Forever) ────────────────────
--
-- A figure the player types into a Shopping line's Quantity or Max price box is the line's
-- as it is typed, through the write Enter makes, so the list and the press show what the
-- boxes show. Nothing here writes the box, moves its caret or keyboard, or sends the game a
-- message. A figure that does not read, or that the line cannot hold, writes nothing: the
-- draft stands, with the line's own reason under the boxes, until the box reads again.

-- The line `box` is being typed into for, or nil.
function own.typedLine(box)
    if own.painting or own.editorKey == nil or not own.updatedClient()
        or not own.watchFocused(box) then
        return nil
    end
    local row = taskByUid(own.editorKey)
    if not isLocal(row) or own.scopeOf(row) ~= "shopping" then return nil end
    return row
end

function own.typedQty(stepper)
    local row = own.typedLine(type(stepper) == "table" and stepper.box or nil)
    if row == nil then return false end
    local value = tonumber(stepper.box:GetContents())
    local most = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999
    local refused = value == nil or value ~= math.floor(value) or value < 1 or value > most
    if (own.qtyRefused ~= nil) ~= refused then
        own.qtyRefused = refused or nil
        own.scheduleRefresh()
    end
    -- A draft the line cannot take stands over no purchase, as a figure it can take does not.
    if refused then own.handBack(row.taskUid) end
    if refused or value == tonumber(row.requestedQty) then return true end
    own.writeLine(row.taskUid, { qty = value })
    return true
end

function own.typedCap(box, valid)
    local row = own.typedLine(box)
    if row == nil then return false end
    if not valid then
        own.handBack(row.taskUid)
        return false
    end
    local copper = box:GetCopper()
    if copper == nil then
        -- An emptied box is a draft while it holds the keyboard (own.draftReason): the line
        -- keeps its max price until Enter or the box letting go saves none.
        own.capRefused = nil
        if row.capCopper ~= nil then own.handBack(row.taskUid) end
        return false
    end
    if own.capRefusal(copper) ~= nil then
        own.capRefused = true
        own.handBack(row.taskUid)
        return false
    end
    if row.capCopper == copper and (row.capBasis or "manual") == "manual" then return true end
    own.capRefused = nil
    -- A max price saved ends the header's last sentence, as its Enter does.
    own.say(nil)
    own.writeLine(row.taskUid, { capCopper = copper, basis = "manual" })
    return true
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
-- "name 3". Each is a name the list store keeps as given (ShoppingLists.lua's
-- cleanName): the website's name loses the `|` and control characters the store
-- refuses, its whitespace collapsed and trimmed, and is cut to the bound on a character
-- boundary before any number goes on.
function own.freeName(base)
    local most = tonumber(BBB.SHOPPING_LOCAL_NAME_MAX_BYTES) or 48
    local taken = {}
    for _, list in ipairs(own.lists()) do taken[list.name:lower()] = true end
    local function fit(text, bound)
        if #text <= bound then return text end
        text = text:sub(1, bound)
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
        -- The store trims, and a cut can end on a space.
        return (text:gsub("%s+$", ""))
    end
    base = tostring(base or ""):gsub("|", ""):gsub("%c", " ")
    base = base:gsub("%s+", " "):match("^%s*(.-)%s*$")
    if base == "" then base = TEXT.syncedLists() end
    local name = fit(base, most)
    if not taken[name:lower()] then return name end
    for n = 2, 99 do
        local suffix = " " .. tostring(n)
        local candidate = fit(base, math.max(1, most - #suffix)) .. suffix
        if not taken[candidate:lower()] then return candidate end
    end
    return nil
end

-- The plan cap a copied line may carry, with its reading's instant, or nil (the line
-- comes over with no max price). Carried only where the PLAN lane would arm it unasked:
-- resolved, within the task's `capMaxAgeSeconds` (AHBuy.lua check 8a), and with no
-- `maxTotalCopper` ceiling, which a local line has no field for.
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
--- list: each line's quantity what is still wanted, its max price the plan's cap where
--- the plan would buy under it (own.carriedCap), recorded as a synced figure with its
--- time. A one-way snapshot through the plan choke (open only at the auction house).
--- Answers how many lines were copied.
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
    -- On Retail and WoW Forever a line with no max price buys at the listing's own price.
    if uncapped > 0 and not own.updatedClient() then
        said = said .. " " .. TEXT.copiedNoCap(uncapped)
    end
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

-- The surface's file-local selection and search, read in place. The render state and
-- the task list are not here: computing them creates the buy lane's stores.
BBB._seams.ShoppingState = function()
    local listings = 0
    if searched() then listings = #own.buyRows(snapshot.result) end
    return {
        taskUid = selected,
        searched = searched(),
        listings = listings,
        views = #views,
    }
end

-- The rows of a reading a purchase may arm (`BBB:AHSearchBuyRows`), in rank order: the
-- result itself keeps every ranked row for the post and cancel lanes. None where the
-- rule cannot be read.
function own.buyRows(result)
    local rows = type(result) == "table" and result.rows or nil
    if type(rows) ~= "table" then return {} end
    local out = ask("AHSearchBuyRows", rows)
    return type(out) == "table" and out or {}
end

--- The listing row the surface would arm — the ranked winner of the current
--- snapshot that a purchase may buy — or nil.
function BBB:ShoppingListing()
    if not searched() then return nil end
    return own.buyRows(snapshot.result)[1]
end

--- The rows the detail pane may render: the winner plus its comparison band,
--- bounded by `UI.SHOPPING_LISTING_ROWS`.
function BBB:ShoppingListingBand()
    local out = {}
    if not searched() then return out end
    local rows = own.buyRows(snapshot.result)
    for index = 1, math.min(#rows, UI.SHOPPING_LISTING_ROWS) do
        out[index] = rows[index]
    end
    return out
end

-- ── The cap, and where it may render ────────────────────────────────────────

--- The selected task's resolved cap: copper, the legend entry's name and the reading's
--- instant, or nil plus the refusal word, through `BBB:WorkflowActionTask` (the one door
--- to a validated action block).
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

--- The selected task's action block, or nil plus the refusal word. The lane is POKED
--- first: AHBuy.lua registers its family lazily, and the choke's gate 3 asks the
--- registry.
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
    -- With buy switched off for this addon release, the choke refused the task, and
    -- the search's own switch did not.
    if why == "adapter_disabled" then
        local said = ask("ActionFamilyReleaseOffText", "buy")
        if type(said) == "string" then return said end
    end
    local text = ask("AHSearchRefusalText", why)
    if type(text) == "string" and text ~= "" then return text end
    text = ask("AHReadyText", why)
    if type(text) == "string" and text ~= "" then return text end
    text = ask("AHBuyRefusalText", CHOKE_WORD[why] or why,
        cause ~= nil and { cause = cause } or nil)
    if type(text) == "string" and text ~= "" then return text end
    if why == "timeout" then
        return label("AH_SEARCH_NO_ANSWER", "the auction house did not answer")
    end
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
--
-- The search press (BBB:ShoppingSearch): one targeted search for ONE task's item, never
-- a sweep, never banked or uploaded; a new reading abandons a standing stop.

-- What one targeted search for a row asks, or nil and why it cannot run: a PLAN row reads
-- its item, variant and cap off the validated block, a local line off the line (its own
-- cap, or none yet: the listing still ranks cheapest first, and nothing arms until a cap
-- is set).
function own.searchFields(task)
    if isLocal(task) then
        local remaining = tonumber(task.remaining) or 0
        return {
            itemId = task.itemId,
            -- A line's version: without it the search goes out by id alone and the house
            -- cannot answer for gear.
            houseSuffix = task.suffix,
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

-- The search request for row `uid`: every field own.searchFields read for it, then the
-- caller's own keys (`extra`: its band, run token and completion). Every search of a row is
-- built here, so no caller can drop one of the row's fields, a gear line's version among them.
function own.searchRequest(uid, fields, extra)
    local request = { taskUid = uid }
    for name, value in pairs(fields) do request[name] = value end
    for name, value in pairs(extra) do request[name] = value end
    return request
end

-- The quantity a plan row's reading is ranked for: what the lane will buy, the task's
-- remainder (AHBuy.lua's `AHBuyRemaining`, bounded by the block as the lane bounds
-- it), where it has one; else the block's own. A commodity fill is solved for the
-- remainder, so the ceiling the ranking holds against that fill has to be held for
-- the same units.
function own.wantedQty(task, action)
    local remaining = tonumber((ask("AHBuyRemaining", task, action)))
    -- Where Reduce lowered the remaining shown, the press buys no more than that, so the
    -- reading is ranked, and a ceiling on the whole purchase held, for that many.
    local bound = own.updatedClient() and own.stockBound(task) or nil
    if remaining ~= nil and bound ~= nil and bound > 0 and bound < remaining then
        remaining = bound
    end
    if remaining ~= nil and remaining > 0 then return remaining end
    return type(action) == "table" and tonumber(action.qty) or 1
end

-- A plan block's ceiling on the whole purchase (`maxTotalCopper`, AHBuy.lua check 8),
-- in copper, or nil where the block sets none or the compiler could not resolve it.
function own.ceilingOf(action)
    local leaf = type(action) == "table" and action.maxTotalCopper or nil
    return type(leaf) == "table" and tonumber(leaf.copper) or nil
end

-- `runToken` is a list run's own, for the line it hands over as it ends: that search
-- rides the run's band, so the whole run still asks the crawl to stand aside once.
function BBB:ShoppingSearch(runToken)
    -- The player's own search: what it arms is theirs to read, not a hand-on. The stale
    -- press's refresh keeps the one its click left (own.refreshPress).
    if own.refreshing ~= true then own.handOn, own.lostUid = nil, nil end
    local uid = selected
    local task = taskByUid(uid)
    if task == nil then return false, "plan_stale" end
    local fields, reason, choke, cause = own.searchFields(task)
    if fields == nil then
        if choke then
            snapshot = { taskUid = uid, refusal = reason or "client_error", cause = cause }
            -- A house that refuses the task for the whole visit: its row says Blocked,
            -- as a run's reading of it would.
            if cause == "neutral_house" then own.recordStatus(uid, false, nil, reason) end
            BBB:ShoppingRefresh()
        end
        own.lapAnswered(uid, reason)
        return false, reason
    end
    -- A search of the line Watch's listing stands on is a reading of Watch's too.
    local carried = own.watchCarry(uid)
    dropSnapshot()
    -- A stop whose listing moved keeps its two figures on the bar until this reading lands
    -- (own.readLost).
    local stands = type(stop) == "table" and stop.taskUid == uid and stop.rereading == true
    if not stands then abandonReviews(uid) end
    if notice ~= nil and notice.taskUid == uid then notice = nil end
    local serial = (own.searchSerial or 0) + 1
    own.searchSerial = serial
    local request = own.searchRequest(uid, fields, {
        -- Buy next arms over this answer, so a legacy walk ends on the winner's page.
        endOnWinnersPage = true,
        band = type(runToken) == "string" and "P0b" or nil,
        runToken = type(runToken) == "string" and runToken or nil,
        -- A search the house never answered goes out once more by itself (Retail and WoW
        -- Forever), only while this line still waits on it in sight (AHSearch.lua).
        resendOnce = (own.updatedClient() and type(runToken) ~= "string") or nil,
        resendWanted = function()
            return selected == uid and searchingUid == uid and own.shopInSight()
                and not own.purchaseAfoot()
        end,
        -- A retry the search window armed goes out only with the line's tab in sight (Retail and
        -- WoW Forever); one out of sight ends preempted, and a Shopping line's is held as the
        -- walk's read is, read once a Shopping mount is back in sight.
        inSight = own.updatedClient() and function()
            if own.isWatchUid(uid) then return own.watchViewVisible() end
            return own.shopInSight()
        end or nil,
        onDone = function(ok, result, why)
            -- Pressed again while its line was still being read: the newer search answers.
            if why == "task_changed" and searchingUid == uid and serial ~= own.searchSerial then
                return
            end
            if searchingUid == uid then searchingUid = nil end
            if stands then abandonReviews(uid) end
            if why == "surface_hidden" and uid == selected and not own.isWatchUid(uid) then
                own.holdWalkRead(uid, nil)
            end
            local reading
            if ok and type(result) == "table" then
                -- `at` IS THE READING'S OWN INSTANT, taken where the answer lands, on
                -- the clock the confirmation's freshness belt measures; the purse
                -- beside it is what a funds stop shows the player had at that moment.
                reading = own.answered(task, { taskUid = uid, result = result,
                    revision = task.revision, at = frameNow(), funds = playerMoney(),
                    watch = carried ~= nil or nil, watchDwell = carried }, fields)
                result = reading.result
            elseif ask("AHSearchPreempted", why) ~= true then
                -- One that lost its turn to another search leaves its line as not searched.
                reading = own.refusal(uid, why)
            end
            if own.keepsReadings(task) then
                if ok and type(result) == "table" then own.crossReadings(uid) end
                -- An answer for a line the player has since left is that line's own.
                if uid ~= selected then
                    own.readings[uid] = reading ~= nil and reading.result ~= nil and reading or nil
                    reading = nil
                end
            end
            if reading ~= nil then snapshot = reading end
            -- The row keeps the word this search earned, as a run's reading does, once
            -- the player looks at another line; not for a search that lost its slot or
            -- waits on the pacer, which said nothing about the task.
            if why ~= "throttled" and ask("AHSearchPreempted", why) ~= true then
                own.recordStatus(uid, ok, result, why)
            end
            BBB:ShoppingRefresh()
            own.lapAnswered(uid, why)
            if serial == own.searchSerial then own.runGoesOn(why) end
        end,
    })
    searchingUid = uid
    local started, why = ask("AHSearch", request)
    if started ~= true then
        -- A run held for this search goes on though the search never answered.
        own.runGoesOn(why)
        -- A refusal the search answered inside the call may have walked the list on.
        if uid ~= selected then return false, why end
        if searchingUid == uid then searchingUid = nil end
        snapshot = own.refusal(uid, why)
        BBB:ShoppingRefresh()
        return false, why
    end
    BBB:ShoppingRefresh()
    return true, nil
end

-- ── Run the list (section 9.6a) ─────────────────────────────────────────────
--
-- 1. IT ARMS NOTHING: one targeted search per task, and its reading of the selected task
--    retires what the old reading left, as Search this item does.
-- 2. NOTHING ADVANCES IT BUT THE PREVIOUS ANSWER, never a timer.
-- 3. ONE PAUSE FOR THE WHOLE RUN: `BBB:AHBeginListRun()` gives it a token, and the
--    coordinator spends one `PauseScanForPlayerAction` per token.
-- 4. IT ENDS WITH THE VISIT, on AUCTION_HOUSE_CLOSED registered on this file's OWN frame
--    (`BBB:IsAuctionHouseOpen()` answers nil all session wherever the scanner is not
--    wired).

-- The cache's bound is the wire's `limits.maxTasksPerPlan`, as a ceiling: the cache is
-- bounded even with no plan resident.
UI.SHOPPING_RUN_CACHE_MAX = 200

-- The closed status vocabulary, derived from what the search adapter answered and
-- from NOTHING ELSE — no price, no cheapest-found, no headroom.
local function statusFor(ok, result, why)
    if ok and type(result) == "table" then
        if #own.buyRows(result) > 0 then return "under_cap" end
        -- Rows at or under the cap, none of which a purchase may arm.
        if type(result.rows) == "table" and #result.rows > 0 then return "blocked" end
        if result.soldOut == true then return "none_at_cap" end
        return "partial_sample"
    end
    if why == "own_auction_only" then return "own_only" end
    if why == "cap_missing" then return "needs_cap" end
    -- A sample that met only the player's own listings says nothing of the rest.
    if why == "over_cap_in_sample" or why == "over_cap_only" or why == "own_only_in_sample" then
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
    local task = taskByUid(uid)
    runCache[uid] = {
        status = statusFor(ok, result, why),
        -- A whole reading that held no row of the item at any price (Watch's list says so).
        noneListed = ok and type(result) == "table" and result.soldOut == true
            and (tonumber(result.matched) or 0) == 0
            and (tonumber(result.bidOnlyCount) or 0) == 0 or nil,
        revision = type(task) == "table" and task.revision or nil,
        rowsRead = (type(result) == "table" and tonumber(result.rowsRead)) or 0,
        -- nil where the client's own total is not a number a sentence may quote.
        numTotal = type(result) == "table" and tonumber(result.numTotal) or nil,
        at = type(at) == "number" and at or 0,
    }
end

own.recordStatus = recordStatus

--- The closed status token for a task, or `not_searched`.
function BBB:ShoppingRunStatus(taskUid)
    local entry = type(taskUid) == "string" and runCache[taskUid] or nil
    if type(entry) ~= "table" then return "not_searched" end
    return entry.status or "not_searched"
end

-- A COPY of the run cache and its entry count, so a reader cannot turn a diagnostic
-- into a write path.
BBB._seams.ShoppingRunCache = function()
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

-- Plan replacement, watched on every refresh (`Bridge.currentBucket`'s read-time shape):
-- a newer plan recycling a uid at another revision must not meet an old run status.
local planMoved = Surface.planWatch()

-- The player's own lists, watched the same way: every write to them bumps
-- ShoppingLists.lua's session counter, and a moved counter rebuilds the rows.
function own.noteGeneration()
    -- A batch of writes rebuilds the rows once, at its end (BBB:ShoppingFillListCaps).
    if own.inBatch then return false end
    local generation = ask("ShoppingLocalGeneration")
    -- A deal line of Deals (WoW Forever) opening, changing or closing moves the rows too.
    local deals = own.watchOffered() and ask("WatchDealGeneration") or nil
    if deals ~= nil then generation = tostring(generation) .. ":" .. tostring(deals) end
    if generation == own.generationSeen then return false end
    own.generationSeen = generation
    invalidateTasks()
    return true
end

local function notePlanSequence()
    local movedLocal = own.noteGeneration()
    local moved, previous, sequenceMoved = planMoved()
    if not moved then return movedLocal end
    -- The same plan running out takes only its rows: the run passes a task it no longer
    -- finds, and the player's own lines keep their words.
    if previous ~= nil and sequenceMoved then
        dropRunCache()
        if run ~= nil then run.running = false end
    end
    -- The memo's own invalidation: the scoped list and the item ids are functions of
    -- the resident plan (and, above, of the player's own lists).
    invalidateTasks()
    return true
end

local runStep

-- A run stopped on `throttled` carries the pacer's own figure, read as it stops, NEVER
-- the client gate's re-read interval: the search adapter parks a search at the shut
-- gate, so a run that stopped stopped on something else.
local function stopRun(reason)
    if run == nil then return false end
    run.running = false
    run.stopped = reason or "stopped"
    run.retryAfter = nil
    if run.stopped == "done" then
        if own.updatedClient() then
            if not own.selectFirstBuy() then own.rereadSelected() end
        elseif selected == nil then
            own.selectFirstHit()
        else
            own.rereadSelected()
        end
    elseif selected ~= nil and run.readSelected == selected and run.lastIssued ~= selected then
        -- Stopped after a later line's search went out: the reading addresses a page the
        -- client may no longer hold, and nothing searches after a Stop, so the pane offers
        -- Search this item instead of a Buy next that would stop on "Different item".
        dropSnapshot()
    end
    if run.stopped == "throttled" then
        run.sweep = own.sweepHold() ~= nil
        local _, _, retryAfter = ask("AHReady", "buy")
        if ask("AHGateWaiting") ~= true then run.retryAfter = tonumber(retryAfter) end
    end
    BBB:ShoppingRefresh()
    return true
end

-- A run that read the whole list with nothing selected ends on its first line with
-- something to buy, searched once more, so Buy next arms over what the house shows now:
-- the run's own reading of that line is of a page the legacy browse list no longer
-- holds, and ages through the rest of the run. Only a line of the list on screen, and
-- never over a selection the player made.
function own.selectFirstHit()
    local hit = run and run.firstHit or nil
    if hit == nil or selected ~= nil then return false end
    local task = taskByUid(hit.taskUid)
    if task == nil or task.revision ~= hit.revision then return false end
    local shown = false
    for _, row in ipairs(viewRows()) do
        if row.taskUid == hit.taskUid then shown = true end
    end
    if not shown or not BBB:ShoppingSelect(hit.taskUid) then return false end
    -- On Retail and WoW Forever the run's own reading of the line stands (own.readings):
    -- the house keeps each item's answer, so the pick needs no search.
    if own.keepsReadings(task) and searched() then return true end
    BBB:ShoppingSearch(run.token)
    return true
end

-- On Retail and WoW Forever a run that read the whole list ends on its first line with
-- something to buy, whatever stood selected at the press: not where the player has picked a
-- line since, is typing in one or looks at another list. Under All lists that is the first of the
-- picked line's own list, as the walk keeps to it (own.nextLine). Answers whether the selection
-- moved.
function own.selectFirstBuy()
    if run.serial ~= own.pickSerial or run.filter ~= own.filter or own.editorHeld() then
        return false
    end
    for _, row in ipairs(viewRows()) do
        -- A line edited since stands as its reading now does (own.reranked, own.walkable).
        if run.hits[row.taskUid] and (run.listKey == nil or row.listKey == run.listKey)
            and own.walkable(row) then
            if row.taskUid == selected or not own.bringUp(row.taskUid) then return false end
            if not searched() then BBB:ShoppingSearch(run.token) end
            return true
        end
    end
    return false
end

-- The same staleness under the player's own selection: the run handed the pane its
-- reading of the selected line, and every search after that one replaced the page the
-- reading addresses, so the line is searched once more as the run ends. Not where it
-- was the run's last search (the page is still its own). The selection never moves.
function own.rereadSelected()
    -- The modern house keeps each item's answer apart: a picked line is read only where nothing
    -- stands for it, a later search of the same item having replaced what the run read.
    if own.keepsReadings(taskByUid(selected)) then
        if snapshot == nil then own.holdPicked() end
        return false
    end
    if selected == nil or run.readSelected ~= selected or run.lastRead == selected then
        return false
    end
    BBB:ShoppingSearch(run.token)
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
        otherList = run.filter ~= own.filter,
        searched = searchedCount,
        total = run.total,
        seconds = seconds,
        paceMillis = pace,
        -- A run the market sweep held ended like a Stop once nothing holds the searches.
        stopped = (run.stopped == "throttled" and run.sweep and own.sweepHold() == nil)
            and "stopped" or run.stopped,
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
    -- On the Classic clients a line on the player's own list with no max price is passed
    -- by rather than searched: nothing could arm over the answer, and the search budget is
    -- the visit's. Its status says so. Retail and WoW Forever read it with the rest.
    if isLocal(task) and task.capCopper == nil and not own.updatedClient() then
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
    local request = own.searchRequest(uid, fields, {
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
            -- Another search took the run's turn. The player's own search of a line only holds the
            -- run, which asks for this line again after it (own.runGoesOn); any other ends it.
            if ask("AHSearchPreempted", why) == true then
                if searchingUid == nil then
                    stopRun("stopped")
                else
                    run.index, run.waits = run.index - 1, true
                end
                return
            end
            run.searched = run.searched + 1
            local elapsed = frameNow() - startedAt
            if elapsed > 0 then run.seconds = run.seconds + elapsed end
            local reading = nil
            if ok and type(result) == "table" then
                reading = own.answered(task, { taskUid = uid, result = result,
                    revision = task.revision, at = frameNow(), funds = playerMoney() }, fields)
                result = reading.result
            end
            recordStatus(uid, ok, result, why)
            -- The line whose search last replaced the client's page (own.rereadSelected),
            -- refused or not: a search refused after its query went out (every listing
            -- the player's own, a timeout) still replaced it.
            run.lastRead = uid
            -- Every line's reading stands beside the list for a pick to show
            -- (own.readings); the selected line's is the pane's, below.
            if own.keepsReadings(task) then
                if ok and type(result) == "table" then own.crossReadings(uid) end
                own.readings[uid] = nil
                if uid ~= selected then own.readings[uid] = reading end
            end
            -- The first line of the list the run found something to buy for, so a run that
            -- ends with nothing selected can hand it over (own.selectFirstHit).
            local hit = run.firstHit
            local found = reading ~= nil and #own.buyRows(result) > 0
            if found then run.hits[uid] = true end
            if uid ~= selected and found and (hit == nil
                or (run.place[uid] or 0) < (run.place[hit.taskUid] or 0)) then
                run.firstHit = { taskUid = uid, revision = reading.revision }
            end
            if uid == selected then
                -- The run's reading of the selected task is a search of it, and retires
                -- what the last reading left (`BBB:ShoppingSearch`): the review, its stop
                -- and the notice go.
                abandonReviews(uid)
                if notice ~= nil and notice.taskUid == uid then notice = nil end
                if reading ~= nil then
                    snapshot = reading
                    run.readSelected = uid
                else
                    snapshot = own.refusal(uid, why)
                end
            end
            BBB:ShoppingRefresh()
            own.lapAnswered(uid, why)
            if run == nil or run.running ~= true then return end
            runStep()
        end,
    })
    -- Taken before the call: the search may complete inside it, and one a Stop cancels
    -- never reaches the completion above.
    run.lastIssued = uid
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

-- The run held by the player's own search goes on as that one ends, or ends with it where another
-- search took its turn too: one sent from here would take the turn straight back.
function own.runGoesOn(why)
    if run == nil or run.running ~= true or run.waits ~= true then return end
    run.waits = nil
    if ask("AHSearchPreempted", why) == true then
        stopRun("stopped")
    else
        runStep()
    end
end

-- The order the run searches its lines in: a line of the player's own whose held min buyout
-- (never another player's, nor one the delivered row's verdict leaves unsupported) is at or
-- under its max price first, one the held row says nothing lists now last, every other between,
-- each group in list order. A synced task reads no price and keeps its place among the others.
function own.runOrder(tasks)
    local first, middle, last = {}, {}, {}
    for _, task in ipairs(tasks) do
        local group = middle
        if isLocal(task) then
            local quote = own.lineQuote(task)
            local buyout = type(quote) == "table" and quote.buyoutUnsupported ~= true
                and tonumber(quote.buyout) or nil
            local cap = tonumber(task.capCopper)
            if buyout ~= nil and cap ~= nil and buyout <= cap then
                group = first
            elseif buyout == nil and type(quote) == "table" and quote.notListed == true then
                group = last
            end
        end
        group[#group + 1] = task
    end
    for _, group in ipairs({ middle, last }) do
        for _, task in ipairs(group) do first[#first + 1] = task end
    end
    return first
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
    -- A run asks for every line again, one passed with Skip or looked at and left among them.
    own.passed, own.leftAlone = {}, {}
    -- The run takes the pane: a listing Watch found is let go unremembered, and an item of
    -- Watch's list left selected is deselected, so the run can end on its own first hit.
    local hit = own.watchHit
    if type(hit) == "table" then ask("WatchHitGone", hit.taskUid) end
    if own.isWatchUid(selected) then BBB:ShoppingSelect(nil) end
    if type(BBB.AHBeginListRun) == "function" then
        pcall(BBB.AHBeginListRun, BBB)
    end
    local state = ask("AHCoordinatorState")
    local queue, place = {}, {}
    local picked = taskByUid(selected)
    for index, task in ipairs(own.runOrder(tasks)) do queue[index] = task.taskUid end
    for index, task in ipairs(tasks) do place[task.taskUid] = index end
    run = {
        token = "shop:" .. tostring(frameNow()) .. ":" .. tostring(#queue),
        queue = queue,
        filter = own.filter,
        -- Each line's place in the list, so the hand-over is the list's first line with a buy.
        place = place,
        -- The lines the run found something to buy for, and the pick that stood at the press
        -- with its list, nil for none (own.selectFirstBuy).
        hits = {},
        serial = own.pickSerial,
        listKey = picked ~= nil and picked.listKey or nil,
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
    -- Held by the player's own search of a line, the run has none in flight.
    if run.waits ~= true then pcall(BBB.AHCancel, BBB, nil, "cancelled") end
    return stopRun("stopped")
end

-- ── In-client stock, and the two presses over it (section 9.8) ──────────────
--
-- `GetItemCount(itemId, true)` is the player's own bags and bank: it RENDERS and never
-- mutates the task. "Reduce remaining to N" writes `db.global.shopping.stockOffset`
-- (emits nothing; it lowers what the pane shows and what Buy next may buy, never the
-- lane's own remainder); "I already have these" closes the task out as a SKIP,
-- never a completion (which the server reads as exact delivery).

-- Each press's store keeps 500 rows (section 9.8), held the way AHBuy.lua holds
-- `progress` (AH_BUY_PROGRESS_MAX): the oldest write goes first, never the row just
-- written, never a row whose task the resident plan still carries.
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

-- A row is `{ qty = <count>, at = <server time> }` in `stockOffset` and `{ mark =
-- "skipped", at = <server time> }` in `marks`; the stamp makes "oldest" readable. Older
-- saved files hold bare values, so every read takes both shapes and a bare row is
-- undatable.
local function rowValue(row, field)
    if type(row) == "table" then return row[field] end
    return row
end

-- A row's write stamp as an orderable number, or nil (bare, missing, NaN, infinite),
-- which sorts OLDEST: NaN and infinity would otherwise pin their slot (AHBuy.lua's
-- `progressStamp`).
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

-- Hold one store to `cap` rows, oldest write first (undatable first, ties by key), never
-- dropping `keep` (just written) or a row the resident plan still carries (the surface
-- renders it), so resident rows may hold a store over a lower cap. AHBuy.lua's
-- `pruneProgress` is the same rule; a caller that cannot read the plan drops nothing.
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

--- The reduction in force for a task: the count Reduce stored, lowered to the fewest the
--- bags have held since (goods used give the remainder back, and goods looted, bought ones
--- included, never raise it again), less what the task had bought at the press, which the
--- lane's own remainder already counts; or 0.
function BBB:ShoppingStockOffset(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return 0 end
    -- A read: an offset nobody pressed is no table to create.
    local store = shoppingStore()
    local offsets = store ~= nil and store.stockOffset or nil
    if type(offsets) ~= "table" then return 0 end
    local row = offsets[markKey(task)]
    local stored = tonumber(rowValue(row, "qty")) or 0
    if stored <= 0 then return 0 end
    local saved = type(row) == "table"
    local low = saved and tonumber(row.low) or stored
    local held = own.stockCount(task)
    if held ~= nil and held < low then
        low = held
        if saved then row.low = held end
    end
    local offset = math.min(stored, low) - (saved and tonumber(row.done) or 0)
    return offset > 0 and offset or 0
end

--- What the surface DISPLAYS as still wanted: the lane's own remaining, less the
--- stock offset. The lane's number decides progress and completion; this one is what the
--- player is shown and, where an offset stands, what Buy next may buy (own.stockBound).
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

-- What Buy next may buy for a plan row where "Reduce remaining" lowered the remaining the
-- pane shows: that figure, or nil where no offset lowers it. It only ever lowers a purchase,
-- and the lane's own remainder, its progress and its completion never read it.
function own.stockBound(task)
    if type(task) ~= "table" or isLocal(task) then return nil end
    if BBB:ShoppingStockOffset(task.taskUid) <= 0 then return nil end
    if type(ask("AHBuyRemaining", task)) ~= "number" then return nil end
    return BBB:ShoppingRemaining(task)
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
own.stockCount = stockCount

--- "Reduce remaining to N". No receipt of any kind is written, and the buy lane's own
--- remaining is not touched: Buy next is bounded by the remaining it leaves. Answers the
--- stored offset, or nil.
function BBB:ShoppingReduceRemaining(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return nil end
    local count = stockCount(task)
    if count == nil then return nil end
    local offsets = storeTable("stockOffset")
    if offsets == nil then return nil end
    local key = markKey(task)
    -- What the task had bought at the press, and the fewest the bags hold from here on.
    offsets[key] = { qty = count, at = writeStamp(), done = doneOf(task), low = count }
    pruneStore(offsets, key, BBB.StoredBound(BBB.SHOPPING_STOCK_OFFSET_MAX, 500))
    -- A stop, a question or a yes over the task answered another remaining: each stands
    -- down, as an edit of a line of the player's own does (own.lineEdited).
    abandonReviews(task.taskUid)
    if type(ack) == "table" and ack.taskUid == task.taskUid then ack = nil end
    if type(ackPrompt) == "table" and ackPrompt.taskUid == task.taskUid then ackPrompt = nil end
    own.handBack(task.taskUid)
    own.releaseOverBound(task)
    BBB:ShoppingRefresh()
    return count
end

-- The plan stamps every receipt row needs, read the way AHPost.lua reads them.
local function planStamps(taskUid)
    local stamps = ask("WorkflowReceiptStamps")
    if type(stamps) ~= "table" then return nil end
    local task = taskByUid(taskUid)
    if task == nil then return nil end
    stamps.taskUid, stamps.taskRevision = task.taskUid, task.revision
    return stamps
end

--- "I already have these": the close-out press. Emits `task_skipped` with the shipped
--- reason `already_done`, NEVER a completion. Answers whether the skip was recorded.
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
    -- A read, as ShoppingStockOffset's: a mark nobody pressed is no table to create.
    local store = shoppingStore()
    local marks = store ~= nil and store.marks or nil
    return type(marks) == "table" and rowValue(marks[markKey(task)], "mark") == "skipped"
end

--- The player's "I checked my mail, start over" press: state (d)'s only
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
        -- The reading the attempt was made over goes with it: a purchase that went
        -- through re-numbered a legacy page and took a modern auction, so the next
        -- purchase is armed only over a new search (Search this item, state (b)).
        if type(snapshot) == "table" and snapshot.taskUid == selected then dropSnapshot() end
        own.forgetRunReading(selected)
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

-- Is the commodity press standing at Complete purchase over a stop (a quote that
-- moved)? Then the client holds a purchase the player may decline.
function own.quoteHeld(detail)
    local press = type(detail) == "table" and detail.buyCommodity or nil
    if type(press) ~= "table" or call(press, "Phase") ~= "review" then return false end
    local stage = call(press, "Stage")
    return type(stage) == "number" and stage > 1
end

--- Decline a risen quote held at Complete purchase: the review is abandoned through the
--- path a new search takes, which hands the client's purchase back. Buys nothing.
function BBB:ShoppingDeclineQuote()
    if selected == nil then return false end
    local held = false
    for _, view in ipairs(views) do
        if own.quoteHeld(view.detail) then held = true end
    end
    if not held then return false end
    abandonReviews(selected)
    BBB:ShoppingRefresh()
    return true
end

--- The bar's Skip: NAVIGATION only (nothing bought, no receipt, the task keeps its state:
--- passing a task is not declining it). On Retail and WoW Forever the next line comes up read
--- and ready, as a pick of it does, and the line passed stays out of the walk until the player
--- picks it, runs the list or leaves the house (own.passed). Answers the uid now selected, or
--- nil at the end.
-- The row after the selected one in the list the player is looking at, or nil; on Retail and
-- WoW Forever the next line of its own list the walk may stop on.
function own.nextUid()
    if own.updatedClient() then return own.nextLine(selected, nil) end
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
    if own.updatedClient() then
        local uid = selected
        own.passed[uid] = true
        own.lap = { from = uid, seen = { [uid] = true } }
        own.driveLap(own.lap)
        return selected
    end
    BBB:ShoppingSelect(nextUid)
    return nextUid
end

-- ── The left pane's provider ────────────────────────────────────────────────

-- Section 9.8a's columns, in order: the item cell (icon and name as ONE cell) takes what
-- the others leave. SORT IS FIXED to `displayOrder` (`sortable = false`): a work queue in
-- the player's order. The Max price column carries the PLAYER'S OWN figure on a local
-- line (a muted dash with none); a synced row's cap waits for the search (state (c)), so
-- its cell names the row's source. On a narrow pane Max price gives way first, then the
-- quantity; the status (a badge: glyph and word) goes last. The quantity and status are
-- MEASURED (`sample`) between floor and ceiling; `minWidth` is what the status keeps
-- before another column goes.
local LIST_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true,
      minWidth = UI.SHOPPING_LIST_ITEM_MIN_WIDTH, sortable = false },
    { key = "qty", cell = "text", titleId = "QTY", dropOrder = 2,
      width = UI.SHOPPING_LIST_QTY_MIN_WIDTH, maxWidth = UI.SHOPPING_LIST_QTY_WIDTH,
      sample = function(measure) return COLS.qtyFloor(measure) or COLS.widestQty() end,
      -- Its spare room keeps it beside the status, never the Max price over a cut status.
      floorSample = function(measure) return COLS.qtyFloor(measure) end,
      shrinksAfterDrops = true, sortable = false, justify = "RIGHT" },
    { key = "cap", cell = "money", titleKey = "SHOP_COL_MAX_PRICE",
      titleFallback = "Max price", dropOrder = 1, sortable = false, justify = "RIGHT" },
    -- Set off from the right-justified figure before it: at the list's shared gap
    -- alone "12 of 40" and "Waiting" read as one phrase.
    { key = "status", cell = "badge", titleId = "STATUS", dropOrder = 3,
      width = UI.SHOPPING_LIST_STATUS_WIDTH, minWidth = UI.SHOPPING_LIST_STATUS_KEEP,
      maxWidth = UI.SHOPPING_LIST_STATUS_MAX_WIDTH,
      sample = function(measure) return COLS.widestStatus(measure) end, sortable = false,
      -- Max price is kept over a narrower status, never over a status word cut; the
      -- quantity is kept over one cut.
      floorSample = function(measure) return COLS.statusFloor(measure) end,
      shrinksAfterDrops = 1, inset = UI.SHOPPING_LIST_STATUS_INSET },
}

function TEXT.syncedMark() return label("SHOP_ROW_SYNCED", "Synced") end

-- The closed status vocabulary the left list renders, and it carries NO money value
-- at any rung. The SELECTED task renders its own live render state once searched or
-- unconfirmed; before that, like every other row, the run cache's own closed token (the
-- selection mark says it is selected). Answers the word's id (COLS.badge).
local function statusToken(task)
    -- A row bought in full says so on every row, selected or not — a line of the
    -- player's own, or a synced task: nothing more will be searched or bought for it.
    if own.boughtOut(task) then return "bought" end
    -- And one with no max price says so before any run, rather than "waiting" like a
    -- line Buy next could arm: nothing is bought for it until the player sets one. On
    -- Retail and WoW Forever it is bought at the listing's own price, and says so.
    local anyPrice = own.anyPrice(task)
    if isLocal(task) and task.capCopper == nil and not anyPrice then return "needs_cap" end
    -- A purchase the lane holds unconfirmed, on any row: leaving the line does not
    -- settle it, and a row reading "Not searched" over it invites a second purchase.
    if own.pendingUids[task.taskUid] then return "unconfirmed" end
    if own.passed[task.taskUid] then return "skipped" end
    local state = task.taskUid == selected and BBB:ShoppingRenderState() or nil
    if state == "unconfirmed" then return "unconfirmed" end
    -- Buying switched off for this addon release: no row waits on anything it can do,
    -- and nothing about the row is wrong.
    if ask("ActionFamilyReleaseOff", "buy") == true then return "paused" end
    if state ~= nil then
        -- A synced task the lane will never arm says so rather than waiting on a search
        -- its greyed press will not run (asked for the selected row alone: one read).
        if not isLocal(task) and own.planBlock(task, (BBB:ShoppingAction(task.taskUid))) then
            return "blocked"
        end
        if state == "active" then return "searched" end
    end
    if BBB:ShoppingIsSkipped(task.taskUid) then return "skipped" end
    local status = BBB:ShoppingRunStatus(task.taskUid)
    if anyPrice then
        if status == "none_at_cap" then return "none_listed" end
        if status == "not_searched" or status == "needs_cap" or status == "under_cap" then
            return "any_price"
        end
    end
    if COLS.badge[status] ~= nil then return status end
    return "waiting"
end

-- ONE PROVIDER PER LIST: the Shopping mounts share theirs, the Watch tab (WoW Forever)
-- has its own over Watch's list. The methods are one metatable's, reading `self`.
own.PROVIDER = {}
own.PROVIDER.__index = own.PROVIDER

function own.newProvider(columns)
    return setmetatable({
        columns = columns,
        cache = (type(UI.RowCache) == "function") and UI.RowCache(columns) or nil,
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
    }, own.PROVIDER)
end

local provider = own.newProvider(LIST_COLUMNS)

function own.PROVIDER:count() return #self.rows end

function own.PROVIDER:idFor(index)
    local task = self.rows[index]
    return task and task.taskUid or nil
end

function own.PROVIDER:indexOfId(id)
    return self.indexOf[id]
end

-- The widest quantity the rows say now (UI.List sample and floorSample), nil before any
-- row says one: the room "999/999" would keep is the item name's.
function COLS.qtyFloor(measure, prov)
    prov = prov or provider
    local cache = prov.cache
    if cache == nil then return nil end
    local best, widest, seen = nil, -1, {}
    for index = 1, #prov.rows do
        local text = cache:Get(index, "qty")
        if type(text) == "string" and not seen[text] then
            seen[text] = true
            local width = type(measure) == "function" and measure(text) or #text
            if width > widest then best, widest = text, width end
        end
    end
    return best
end

-- The widest status word the rows draw now (UI.List floorSample), nil before any row.
function COLS.statusFloor(measure, prov)
    prov = prov or provider
    local cache = prov.cache
    if cache == nil then return nil end
    local words = prov.words or COLS.status
    local best, widest = nil, -1
    for index = 1, #prov.rows do
        local word = (words[cache:Get(index, "status") or ""] or words.waiting
            or words.watch_ready)()
        local width = type(measure) == "function" and measure(word) or #word
        if width > widest then best, widest = word, width end
    end
    return best
end

-- THE ROW'S OWN NAME WHILE ITS ITEM CANNOT BE READ: with the house shut the choke hands
-- out no item id, so a plan row names its task by its title (website prose) as the cell's
-- sanitized NAME, as a LABEL so it is never looked up as an item, until the item's own
-- name arrives. Its icon slot shows the client's unknown-item art, greyed muted, until
-- the item's own art replaces it.
UI.SHOPPING_TITLE_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

-- `suffix`: a line's version, named in full with its tail kept whole and linked as that
-- version; until the item's own name is cached the cell binds the item as today.
-- `link`: the exact listing's own link, where the surface holds one (a hit's row).
-- `subline`: a list row's second line, where the list draws one: a variant's suffix stands
-- there whole and the cell names the item.
local function bindItem(cell, itemId, title, suffix, link, subline, split)
    if cell == nil or type(cell.SetItem) ~= "function" then return end
    local titled = itemId == nil and type(title) == "string" and title ~= ""
    local name, tail
    if itemId ~= nil and (tonumber(suffix) or 0) > 0
        and type(cell.BindItem) == "function" then
        local got, _, cut = ask("ItemVersionName", itemId, suffix)
        if type(got) == "string" and got ~= "" then
            name, tail = got, cut
            link = link or ask("ItemVersionString", itemId, suffix)
        end
    end
    if subline ~= nil then
        local below = nil
        if name ~= nil and tail ~= nil then
            below = tail:match("^%s*(.-)$")
            name, tail = name:sub(1, #name - #tail), nil
        elseif split and (tonumber(suffix) or 0) == 0 and type(cell.BindItem) == "function" then
            name, below = split.head, split.below
        end
        call(subline, "SetUntrusted", below or "")
    end
    if name ~= nil then
        cell:BindItem(itemId, name, own.itemQuality(itemId), link, tail)
    elseif itemId ~= nil then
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

function own.PROVIDER:bind(row, index)
    local cells = row.cells
    if type(cells) ~= "table" then return end
    local task = self.rows[index]
    if task == nil then return end
    local itemId = self.itemIds[index]
    bindItem(cells.item, itemId, task.title, task.suffix, nil, row.subline,
        self.nameFolds and self.nameFolds[itemId])
    -- THROUGH THE WIDGET'S OWN UNTRUSTED SETTER, never a raw `SetText`: `addon/UI/`
    -- carries exactly ONE text sink, and the setter LATCHES on the value, so a row
    -- rebound to the same memoized string costs one comparison.
    if cells.qty ~= nil and type(cells.qty.SetUntrusted) == "function" then
        cells.qty:SetUntrusted(self.cache:Get(index, "qty") or "")
    end
    -- The status badge, by its word's id: the tone's glyph and the word. SetState
    -- latches on the pair, so a rebind of an unchanged row costs a comparison. A list with
    -- a Cost column draws its own cell there.
    local badge = cells.status
    if badge ~= nil and self.bindCost ~= nil then
        self:bindCost(badge, index, task)
    elseif badge ~= nil and type(badge.SetState) == "function" then
        local badges = self.badges or COLS.badge
        local spec = badges[self.cache:Get(index, "status") or ""] or badges.waiting
            or badges.watch_ready
        badge:SetState(spec[1], spec[2], spec[3], spec[4])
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

-- ── Watch's own list (WoW Forever): its words, its columns, its provider ────

-- The watch list's whole status vocabulary: its own words and the shipped ones it
-- reuses. Kept apart from COLS.status, so no word of Watch's is measured into Shopping's
-- status column.
own.WATCH_STATUS = {
    bought = COLS.status.bought,
    unconfirmed = COLS.status.unconfirmed,
    paused = COLS.status.paused,
    watch_ready = function() return label("SHOP_STATUS_WATCH_READY", "Ready") end,
    watching = function() return label("SHOP_STATUS_WATCHING", "Watching") end,
    watch_found = function() return label("SHOP_STATUS_WATCH_FOUND", "Found") end,
    watch_cannot = function() return label("SHOP_STATUS_WATCH_CANNOT", "Can't watch") end,
    watch_out = function() return label("SHOP_STATUS_WATCH_OUT", "Not watched") end,
    none_listed = function() return label("SHOP_STATUS_NONE_LISTED", "Nothing listed") end,
    none_at_cap = COLS.status.none_at_cap,
    blocked = COLS.status.blocked,
    partial_sample = COLS.status.partial_sample,
    own_only = COLS.status.own_only,
}

own.WATCH_BADGE = {
    bought = COLS.badge.bought,
    unconfirmed = COLS.badge.unconfirmed,
    paused = COLS.badge.paused,
    watch_ready = { "ok", "SHOP_STATUS_WATCH_READY", "Ready" },
    watching = { "info", "SHOP_STATUS_WATCHING", "Watching" },
    watch_found = { "ok", "SHOP_STATUS_WATCH_FOUND", "Found" },
    watch_cannot = { "warn", "SHOP_STATUS_WATCH_CANNOT", "Can't watch" },
    watch_out = { "muted", "SHOP_STATUS_WATCH_OUT", "Not watched" },
    none_listed = { "muted", "SHOP_STATUS_NONE_LISTED", "Nothing listed" },
    none_at_cap = COLS.badge.none_at_cap,
    blocked = COLS.badge.blocked,
    partial_sample = COLS.badge.partial_sample,
    own_only = COLS.badge.own_only,
}

-- The same four cells as LIST_COLUMNS. The list holds at most ten items, so each figure
-- column is measured from what its rows draw now, and the item's name takes the rest. On
-- a narrow pane the quantity goes first: the max price is what Watch watches against.
own.WATCH_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true,
      minWidth = UI.SHOPPING_LIST_ITEM_MIN_WIDTH, sortable = false },
    { key = "qty", cell = "text", titleId = "QTY", dropOrder = 1,
      maxWidth = UI.SHOPPING_LIST_QTY_WIDTH,
      sample = function(measure)
          return COLS.qtyFloor(measure, own.watchProvider) or COLS.widestQty()
      end,
      sortable = false, justify = "RIGHT" },
    { key = "cap", cell = "money", titleKey = "SHOP_COL_MAX_PRICE",
      titleFallback = "Max price", dropOrder = 2, sortable = false, justify = "RIGHT",
      figures = function() return own.widestWatchCap() end },
    { key = "status", cell = "badge", titleId = "STATUS", dropOrder = 3,
      maxWidth = UI.SHOPPING_LIST_STATUS_MAX_WIDTH,
      sample = function(measure)
          return COLS.statusFloor(measure, own.watchProvider)
              or COLS.widestStatus(measure, own.WATCH_STATUS)
      end,
      sortable = false, inset = UI.SHOPPING_LIST_STATUS_INSET },
}

-- The largest max price a row of Watch's list draws, nil with none.
function own.widestWatchCap()
    local rows = own.watchProvider and own.watchProvider.rows
    if type(rows) ~= "table" then return nil end
    local widest = nil
    for _, task in ipairs(rows) do
        local cap = tonumber(task.capCopper)
        if cap ~= nil and (widest == nil or cap > widest) then widest = cap end
    end
    return widest
end

function own.ensureWatchProvider()
    if own.watchProvider == nil then
        own.watchProvider = own.newProvider(own.WATCH_COLUMNS)
        own.watchProvider.words, own.watchProvider.badges = own.WATCH_STATUS, own.WATCH_BADGE
    end
    return own.watchProvider
end

-- A watch item's word, the first that applies; it carries no money value. While a
-- session runs the word is the session's; before one, why Start would not take the item.
-- The verdicts and the session are the refill's one read (own.watchVerdicts, own.watchSession).
function own.watchStatusToken(task)
    if own.boughtOut(task) then return "bought" end
    if own.pendingUids[task.taskUid] then return "unconfirmed" end
    if task.taskUid == selected and BBB:ShoppingRenderState() == "unconfirmed" then
        return "unconfirmed"
    end
    if ask("ActionFamilyReleaseOff", "buy") == true then return "paused" end
    local verdict = own.watchVerdicts and own.watchVerdicts[task.taskUid] or nil
    local session = own.watchSession
    if type(session) == "table" and session.running == true then
        -- The paint that takes the hit runs before the engine records it, so the
        -- surface's own taking of it counts too.
        local taken = own.watchHit
        if session.hitUid == task.taskUid
            or (type(taken) == "table" and taken.taskUid == task.taskUid) then
            return "watch_found"
        end
        local word = ask("WatchLineStatus", task.taskUid)
        if word == "done" then return "bought" end
        if word == "unconfirmed" then return "unconfirmed" end
        if word == "watching" then return "watching" end
        -- Its latest search found a listing the final check refused.
        if word == "blocked" then return "blocked" end
        -- Out of the session, or never in it: an item Start would have taken says so,
        -- any other says why it was not.
        if word ~= nil or verdict == nil or verdict == false then return "watch_out" end
    end
    if verdict == "needs_typed" or verdict == "ambiguous" or verdict == "duplicate"
        or verdict == "needs_version" or verdict == "version_unknown" then
        return "watch_cannot"
    end
    if verdict == "done" then return "bought" end
    if verdict == "unconfirmed" then return "unconfirmed" end
    return own.watchSearchedToken(task) or "watch_ready"
end

-- What the item's latest search this visit found, in the Shopping rows' words, while the
-- item stands as it was searched; nil where none has answered since.
own.WATCH_SEARCHED = { under_cap = "watch_found", none_at_cap = "none_at_cap",
    blocked = "blocked", partial_sample = "partial_sample", own_only = "own_only" }
function own.watchSearchedToken(task)
    local entry = runCache[task.taskUid]
    if type(entry) ~= "table" or entry.revision ~= task.revision then return nil end
    -- With no max price, nothing to buy is nothing listed.
    if entry.status == "none_at_cap" and (entry.noneListed or task.capCopper == nil) then
        return "none_listed"
    end
    return own.WATCH_SEARCHED[entry.status]
end

-- Refill one provider from its rows. Every display string is memoized HERE, on the
-- path the data changes on, rather than in `bind`, which runs per row per scroll
-- tick. ONLY WHAT CHANGED IS RE-MEMOIZED: on a two-hundred-row list under a
-- two-hundred-step run that is the difference between forty thousand `format` calls
-- and a few hundred.
function own.refillInto(target, rows, statusFn)
    if target.cache == nil and type(UI.RowCache) == "function" then
        target.cache = UI.RowCache(target.columns)
    end
    if target.cache == nil then return target end
    if target.rows ~= rows then
        target.cache:InvalidateAll()
        target.memo = {}
        target.itemIds = {}
        target.indexOf = {}
        target.rows = rows
    end
    for id in pairs(target.itemSet) do target.itemSet[id] = nil end
    for index, task in ipairs(rows) do
        -- Asked on every refill: the memo behind it answers a known id in one lookup,
        -- and an id the choke refused while the house was shut is asked again once
        -- the house opens (`visitEpoch`).
        local itemId = itemIdFor(task.taskUid)
        target.itemIds[index] = itemId
        if itemId ~= nil then target.itemSet[itemId] = true end
        target.indexOf[task.taskUid] = index
        local done, wanted = doneOf(task), requestedOf(task)
        local status = statusFn(task) or "waiting"
        local held = target.memo[index]
        if held == nil or held.done ~= done or held.wanted ~= wanted
            or held.status ~= status then
            target.memo[index] = { done = done, wanted = wanted, status = status }
            target.cache:Set(index, "qty", TEXT.listQuantity(done, wanted))
            target.cache:Set(index, "status", status)
        end
    end
    -- Rows the list no longer has: their memo and their cached strings go with them,
    -- so a shorter plan cannot leave the previous one's text addressable.
    for index = #rows + 1, (target.memoCount or 0) do
        target.cache:InvalidateRow(index)
        target.memo[index] = nil
        target.itemIds[index] = nil
    end
    target.memoCount = #rows
    return target
end

-- Both providers, refilled together: the Shopping mounts' from the list the player is
-- looking at, and the Watch tab's, once it was built, from Watch's own list.
local function refillProvider()
    -- The tasks the lane holds an unconfirmed purchase for at this market, read once
    -- per refill (the status functions look each row up).
    local pendingUids = own.pendingUids
    for uid in pairs(pendingUids) do pendingUids[uid] = nil end
    local pending = ask("AHBuyPending", { market = true })
    if type(pending) == "table" then
        for _, held in ipairs(pending) do
            if type(held.taskUid) == "string" then pendingUids[held.taskUid] = true end
        end
    end
    own.refillInto(provider, viewRows(), own.costToken or statusToken)
    if own.refillCosts ~= nil then own.refillCosts(provider) end
    local watching = own.watchProvider
    if watching ~= nil then
        -- One walk of the list and one read of the session for every row's word.
        own.watchVerdicts, own.watchSession = ask("WatchLineVerdicts"), ask("WatchState")
        own.refillInto(watching, own.watchRows(), own.watchStatusToken)
        own.watchVerdicts, own.watchSession = nil, nil
    end
    return provider
end

-- ── The two acknowledgements (AHBuy.lua checks 7 and 8a) ────────────────────
--
-- `over_delivery_unconfirmed` (rule D24: over-delivery is recorded, never refused or
-- clamped) and a SOFT `cap_stale` are QUESTIONS only this surface can answer, by sending
-- `overDeliveryAck` / `capStaleAck`. The acknowledgement is its own press, buys nothing,
-- and the purchase is still the next Buy press re-running every check. A yes answers ONE
-- listing: bound to the task, its revision and the exact row the refusal named.

ACK.overDelivery = "over_delivery"
ACK.capStale = "cap_stale"
ACK.capOverHeld = "cap_over_held"
ACK.capUnheld = "cap_unheld"

-- Which acknowledgement a refusal asks for, or nil for a refusal that is a stop.
local function ackKindFor(reason, refusal)
    if reason == "over_delivery_unconfirmed" then return ACK.overDelivery end
    if reason == "cap_over_held" then
        if type(refusal) == "table" and refusal.unheld == true then return ACK.capUnheld end
        return ACK.capOverHeld
    end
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
        itemId = tonumber(type(row) == "table" and row.itemId),
        capCopper = tonumber(refusal and refusal.capCopper),
        heldCopper = tonumber(refusal and refusal.heldCopper),
        multiple = tonumber(refusal and refusal.multiple),
        offer = type(refusal) == "table" and refusal.offer == true or nil,
        -- A fill a line with no max price shows (AHBuy.lua check 8c), and whether nothing
        -- is held for the item, so its cheapest unit is the figure named.
        fill = type(refusal) == "table" and refusal.fill == true or nil,
        spread = type(refusal) == "table" and refusal.spread == true or nil,
        -- Where that cheapest unit is the price the item's buying started at this session.
        began = type(refusal) == "table" and refusal.began == true
            and tonumber(refusal.heldCopper) or nil,
    }
    if kind == ACK.capOverHeld and type(refusal) == "table" then
        ackPrompt.held = { basis = refusal.basis, source = refusal.source,
            asOf = refusal.asOf, fromScan = refusal.fromScan, fetchedAt = refusal.fetchedAt }
    end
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
-- Whether the yes to a stack past the remainder still answers the remaining the lane holds
-- the stack against now: the one the question named, where both can be read.
function own.overDeliveryYesHolds(task)
    if type(ack) ~= "table" or not ack[ACK.overDelivery] or type(task) ~= "table" then
        return false
    end
    local bound
    if isLocal(task) then
        bound = tonumber(task.remaining)
    else
        bound = own.stockBound(task) or tonumber((ask("AHBuyRemaining", task)))
    end
    return bound == nil or ack.remaining == nil or bound == ack.remaining
end

local function withAcks(task, row, request)
    -- The yes over a max price nothing here prices is the task's, at that revision, for
    -- every listing of the visit: it is about the max price, which the lane holds it to.
    local unheld = own.unheldYes
    if type(unheld) == "table" and unheld.taskUid == task.taskUid
        and unheld.revision == task.revision then
        request.capUnheldAck = unheld.cap
    end
    -- So is the yes over a fill's dearest unit: the line's, at that revision, standing while
    -- the two figures it named stand, which the lane holds it to.
    local fillYes = own.fillYes
    if type(fillYes) == "table" and fillYes.taskUid == task.taskUid
        and fillYes.revision == task.revision then
        request.capOverHeldAck = { held = fillYes.held, cap = fillYes.cap, kind = fillYes.kind }
    end
    if type(ack) ~= "table" then return request end
    if ack.taskUid ~= task.taskUid or ack.row ~= row
        or ack.revision ~= task.revision then
        return request
    end
    if own.overDeliveryYesHolds(task) then request.overDeliveryAck = true end
    if ack[ACK.capStale] then request.capStaleAck = true end
    -- The figure and the max price the player said yes over, which check 8c holds the
    -- yes to.
    if ack[ACK.capOverHeld] then request.capOverHeldAck = ack[ACK.capOverHeld] end
    return request
end

--- The acknowledgement press, the explicit yes checks 7, 8a and 8c ask for. It BUYS
--- NOTHING: it records a yes bound to the listing table and task revision the refusal
--- named (check 8c's with nothing held: to the task, its revision and the max price, for
--- the visit); the review standing over the request WITHOUT it is abandoned so the
--- affordance re-arms over one carrying it. Answers whether a standing question was answered.
function BBB:ShoppingAcknowledgeListing()
    local prompt = ackPromptLive()
    if prompt == nil then return false end
    local task = taskByUid(prompt.taskUid)
    if task == nil then return false end
    if prompt.kind == ACK.capUnheld or (prompt.kind == ACK.capOverHeld and prompt.fill) then
        if prompt.capCopper == nil then return false end
        if prompt.kind == ACK.capUnheld then
            own.unheldYes = { taskUid = prompt.taskUid, revision = task.revision,
                cap = prompt.capCopper }
        else
            if prompt.heldCopper == nil then return false end
            -- Which question it answers (AHBuy.lua check 8c holds a yes to its own kind).
            own.fillYes = { taskUid = prompt.taskUid, revision = task.revision,
                held = prompt.heldCopper, cap = prompt.capCopper,
                kind = prompt.spread and "spread" or "held" }
        end
        ackPrompt = nil
        abandonReviews(prompt.taskUid)
        BBB:ShoppingRefresh()
        return true
    end
    if type(ack) ~= "table" or ack.taskUid ~= prompt.taskUid
        or ack.row ~= prompt.row or ack.revision ~= task.revision then
        ack = { taskUid = prompt.taskUid, row = prompt.row, revision = task.revision }
    end
    if prompt.kind == ACK.capOverHeld then
        if prompt.heldCopper == nil or prompt.capCopper == nil then return false end
        ack[prompt.kind] = { held = prompt.heldCopper, cap = prompt.capCopper,
            kind = prompt.spread and "spread" or "held" }
    else
        ack[prompt.kind] = true
        if prompt.kind == ACK.overDelivery then ack.remaining = prompt.remaining end
    end
    ackPrompt = nil
    abandonReviews(prompt.taskUid)
    BBB:ShoppingRefresh()
    return true
end

-- Whether the figure a standing check-8c question names is still the item's own, read
-- again for that item. Under the kill switch, past its window or moved, the question
-- describes nothing on screen: it goes, the press stands down, and the next press reads
-- the figure again.
function own.heldStands(taskUid)
    local prompt = ackPromptLive()
    if prompt == nil then return false end
    local held = own.heldFigureFor(prompt.taskUid, prompt.itemId)
    if prompt.kind == ACK.capOverHeld and prompt.spread then
        -- Over the fill's own cheapest unit: it stands while nothing prices the item.
        if held == nil then return true end
    elseif prompt.kind == ACK.capOverHeld then
        if held ~= nil and held.copper == prompt.heldCopper then return true end
    elseif prompt.kind == ACK.capUnheld then
        -- A figure that arrived takes the question over (the multiple's own).
        if held == nil then return true end
    else
        return false
    end
    ackPrompt = nil
    abandonReviews(taskUid)
    own.scheduleRefresh()
    return false
end

-- ── Refresh plumbing, declared before the views that call it ────────────────

-- ONE REPAINT PER FRAME for a burst (rule 8): an item event, a lane observation, a
-- press's own aftermath.
local scheduleRefresh = Surface.refreshScheduler(function()
    pcall(BBB.ShoppingRefresh, BBB)
end)
own.scheduleRefresh = scheduleRefresh

-- A repaint of its OWN on the next frame, never folded into one already pending: the
-- server's quote is recorded by the lane's handler for this event, which a refresh queued
-- earlier would run ahead of.
local runQuoteRefresh = function()
    own.releaseStray()
    -- A quote that lands for more than the remaining the pane now shows is handed back.
    own.releaseOverBound(taskByUid(selected))
    own.releaseMoved(taskByUid(selected))
    pcall(BBB.ShoppingRefresh, BBB)
end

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

-- The clients addon updates reach: the newer press behaviour stays off the Classic manifests.
function own.updatedClient()
    local version = ask("GetGameVersion")
    return version == "retail" or version == "forever"
end

-- A press armed at Complete purchase for any task but `keep` hands the client its purchase
-- back, as leaving the tab does: no press over another task could finish it; so does the
-- stackable's first step still waiting on its quote. A press waiting on the game's answer to
-- a money call is left alone, its purchase on its way.
function own.releaseStanding(keep)
    eachButton(function(view, button)
        local stage, phase = call(button, "Stage"), call(button, "Phase")
        if type(stage) ~= "number" then return end
        local asking = stage == 1 and phase == "pending" and button == view.detail.buyCommodity
        if not asking and (stage <= 1 or phase ~= "armed") then return end
        local ctx = call(button, "Context")
        local owner = type(ctx) == "table" and ctx.taskUid or nil
        if owner == keep then return end
        -- Only the purchase this press stands over: the client's one purchase may be
        -- another view's, for another task.
        local quote = ask("AHBuyQuote")
        if type(quote) == "table" and quote.taskUid == owner then ask("AHBuyCancelPurchase") end
        call(button, "Disarm")
    end)
end

-- A figure the player changed under Complete purchase on `uid` (Retail and WoW Forever) is not
-- what that press would pay for: the client is handed its purchase back and the press stands
-- down to Buy next, armed again over the new figures behind the dwell.
function own.handBack(uid)
    if uid == nil or not own.updatedClient() then return end
    local standing = false
    eachButton(function(_, button)
        local stage, phase = call(button, "Stage"), call(button, "Phase")
        if type(stage) ~= "number" or stage <= 1 or (phase ~= "armed" and phase ~= "review") then
            return
        end
        local ctx = call(button, "Context")
        if type(ctx) ~= "table" or ctx.taskUid ~= uid then return end
        standing = true
        call(button, "Disarm")
    end)
    -- A first step still waiting on its quote is left to land (own.releaseMoved).
    local quote = ask("AHBuyQuote")
    if standing and type(quote) == "table" and quote.taskUid == uid then
        ask("AHBuyCancelPurchase")
    end
end

-- A quote that lands for figures the line no longer holds (one typed while it was on its
-- way) is handed back as one typed under it is.
function own.releaseMoved(task)
    local quote = ask("AHBuyQuote")
    if type(task) == "table" and type(quote) == "table" and quote.taskUid == task.taskUid
        and quote.taskRevision ~= task.revision then
        own.handBack(task.taskUid)
    end
end

-- A purchase standing at Complete purchase for more than the remaining the pane now shows
-- is handed back, so the next first click asks for what it shows. One the game is
-- confirming is left to settle.
function own.releaseOverBound(task)
    local bound = own.stockBound(task)
    local quote = ask("AHBuyQuote")
    if bound == nil or type(quote) ~= "table" or quote.taskUid ~= task.taskUid
        or (tonumber(quote.quantity) or 0) <= bound then
        return
    end
    local presses, settling = {}, false
    eachButton(function(_, button)
        local ctx = call(button, "Context")
        if type(ctx) ~= "table" or ctx.taskUid ~= task.taskUid then return end
        local phase = call(button, "Phase")
        if phase == "pending" or phase == "blizzard_confirm" then settling = true end
        presses[#presses + 1] = button
    end)
    if settling then return end
    ask("AHBuyCancelPurchase")
    for _, button in ipairs(presses) do call(button, "Disarm") end
end

-- A quote that landed for a task the player has since moved off, or let go of: its
-- Complete purchase would stand in another task's slot, or on no press at all.
function own.releaseStray()
    if own.updatedClient() then own.releaseStanding(selected) end
end

-- Take down every standing stop over `uid` (every task when nil), or over every task but
-- `keep`: the player moved past it, so the press re-arms over the new facts. A purchase
-- standing at stage two goes with its stop: the client is handed it back rather than left
-- holding one no press can finish.
abandonReviews = function(uid, keep)
    eachButton(function(_, button)
        if type(button) ~= "table" or call(button, "Phase") ~= "review" then return end
        local ctx = call(button, "Context")
        local owner = type(ctx) == "table" and ctx.taskUid or nil
        if uid ~= nil and owner ~= nil and owner ~= uid then return end
        if keep ~= nil and owner == keep then return end
        local stage = call(button, "Stage")
        if type(stage) == "number" and stage > 1 then
            -- The player moved past it: no reason, which AHBuyQuote's last end reads as
            -- the player's own cancel (never a quantity that changed). Only the purchase
            -- this press stands over: the client's one purchase may be another view's.
            local quote = ask("AHBuyQuote")
            if type(quote) == "table" and quote.taskUid == owner then ask("AHBuyCancelPurchase") end
        end
        call(button, "Disarm")
    end)
    if stop ~= nil and (uid == nil or stop.taskUid == uid)
        and (keep == nil or stop.taskUid ~= keep) then
        stop = nil
    end
end

--- The lane ended the task's standing commodity purchase because another buy window took
--- the client's one purchase (AHBuy.lua's `superseded`, told on the frame after). The
--- press over it goes back to click one, the bar says why, and the reading goes with it,
--- so Search is the next step. A confirm in flight is the lane's observation to settle.
function BBB:ShoppingPurchaseSuperseded(taskUid)
    if type(taskUid) ~= "string" then return false end
    eachButton(function(view, button)
        if button == nil or button ~= view.detail.buyCommodity then return end
        local ctx = call(button, "Context")
        if type(ctx) ~= "table" or ctx.taskUid ~= taskUid then return end
        local stage, phase = call(button, "Stage"), call(button, "Phase")
        if type(stage) == "number" and stage > 1
            and (phase == "pending" or phase == "blizzard_confirm") then
            return
        end
        call(button, "Disarm")
    end)
    if stop ~= nil and stop.taskUid == taskUid then stop = nil end
    notice = { taskUid = taskUid, code = "superseded" }
    if type(snapshot) == "table" and snapshot.taskUid == taskUid then dropSnapshot() end
    if type(own.heldReading) == "table" and own.heldReading.taskUid == taskUid then
        own.heldReading = nil
    end
    own.readings[taskUid] = nil
    scheduleRefresh()
    return true
end

-- ── The lane's own conclusion, told to the press (rule 7) ───────────────────
--
-- A press that sent money waits on the game; the LANE decides what happened (success,
-- failure, the money delta, or nothing) and closes its observation window, and the press
-- is settled from the lane's verdict, read after the lane's handlers ran, never latched
-- `unknown` over a purchase the client confirmed.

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

-- A purchase used up what the last search read for the task (its reading is dropped or
-- one row shorter), so the run's word for it and a finished run's "every item has been
-- searched" no longer describe the list.
function own.forgetRunReading(uid)
    own.displaced[uid] = nil
    if runCache[uid] ~= nil then
        runCache[uid] = nil
        runCacheCount = runCacheCount - 1
    end
    if run ~= nil and run.running ~= true then run = nil end
end

-- Whether the player is typing in a Shopping line's editor: a box holding the keyboard, or
-- a draft no commit has taken.
function own.editorHeld()
    if own.draftPending(own.capDraftKey) or own.draftPending(own.qtyDraftKey) then return true end
    -- On Retail and WoW Forever a readable figure is the line's as typed, so the keyboard
    -- merely standing in a box holds nothing.
    if own.updatedClient() then return false end
    for _, view in ipairs(views) do
        local editRow = view.kind ~= "watch" and type(view.detail) == "table"
            and view.detail.editRow or nil
        if type(editRow) == "table" and (own.watchFocused(editRow.cap)
            or own.watchFocused(type(editRow.qty) == "table" and editRow.qty.box or nil)) then
            return true
        end
    end
    return false
end

-- A pick of a line: on Retail and WoW Forever a Shopping line with something left to buy is
-- read at once where its own reading does not stand, by one search of its item at an open
-- house, unless a search of it or the run is already reading. Elsewhere a pick selects. `added`
-- as own.notePicked takes it.
function own.pick(uid, added)
    if not BBB:ShoppingSelect(uid) then return false end
    own.notePicked(uid, added)
    own.readPicked(uid)
    return true
end

-- Search this item pressed: the player asks for the line here (own.merchantOf).
function own.searchHere()
    own.asked = selected
    BBB:ShoppingSearch()
end

-- A pick's read of the selected line `uid` (own.pick).
function own.readPicked(uid)
    local task = taskByUid(uid)
    if uid == nil or uid ~= selected or not own.keepsReadings(task) or searched()
        or searchingUid == uid or (run ~= nil and run.running == true) or own.boughtOut(task)
        or own.unbuyable(task) or ask("ActionFamilyReleaseOff", "buy") == true then
        return
    end
    local _, why = ask("AHReady", "buy", true)
    if why ~= "ah_closed" then BBB:ShoppingSearch() end
end

-- Whether a Shopping mount (not Watch's tab) is on screen.
function own.shopInSight()
    for _, view in ipairs(views) do
        if view.kind ~= "watch" and Surface.viewIsVisible(view) then return true end
    end
    return false
end

-- A line the walk may stop on: something left to buy that no reading inside the window found
-- missing and no merchant sells for less, nothing that blocks its purchase, and not one the
-- player passed with Skip.
function own.walkable(task)
    if own.boughtOut(task) or own.unbuyable(task) or own.passed[task.taskUid]
        or own.readEmpty(task) or own.atMerchant(task) then
        return false
    end
    return isLocal(task) or own.planBlock(task, (BBB:ShoppingAction(task.taskUid))) == nil
end

-- Whether line `task`'s goods are a merchant's to sell (own.merchantOf, UI/ShoppingCosts.lua:
-- Retail and WoW Forever).
function own.atMerchant(task)
    return own.merchantOf ~= nil and task ~= nil and own.merchantOf(task) ~= nil
end

-- Whether a reading of the line no older than the window found nothing to buy: its kept
-- answer, else the word its last search left (one answered with the player's own listings
-- alone keeps no answer). "blocked" with no kept answer is a search nothing answered.
function own.readEmpty(task)
    local uid = task.taskUid
    local held = uid == selected and snapshot or own.readings[uid]
    if own.readingStands(held, task) then return #own.buyRows(held.result) == 0 end
    local entry = runCache[uid]
    if type(entry) ~= "table" or entry.status == "under_cap" or entry.status == "blocked"
        or entry.revision ~= task.revision then
        return false
    end
    local now, at = tonumber((ask("ServerNow"))), tonumber(entry.at) or 0
    return now ~= nil and at > 0
        and now - at <= (tonumber((ask("AHPostRevalidateMaxAge"))) or 30)
end

-- A line no press could buy now (Retail and WoW Forever): waiting on an unconfirmed purchase,
-- closed out by the player, or bound to nothing by Reduce remaining.
function own.unbuyable(task)
    if not own.updatedClient() or type(task) ~= "table" then return false end
    return own.pendingUids[task.taskUid] == true or BBB:ShoppingIsSkipped(task.taskUid)
        or own.stockBound(task) == 0
end

-- AFTER A CONFIRMED PURCHASE OF OURS (Retail and WoW Forever) THE LIST WALKS, once round the
-- bought line's own list, whatever list is shown: a line with units left is read again first,
-- one with nothing to buy is passed, and each search waits for the answer before it. It stands
-- still once the player has picked since the press or types in the editor. With no line left the
-- line last bought is up again, and the bar says how the list ended (own.lapEnd).
function own.walkOn(held)
    local uid = held.taskUid
    local task = taskByUid(uid)
    if not own.keepsReadings(task) or selected ~= uid or held.serial ~= own.pickSerial
        or own.editorHeld() then
        return false
    end
    own.lostUid = nil
    local lap = { from = uid, at = uid, serial = own.pickSerial, said = notice,
        seen = { [uid] = true } }
    -- Bought in full, or its listings that are left dearer than a merchant.
    if own.boughtOut(task) or (searched() and own.atMerchant(task)) then
        own.lap = lap
        own.driveLap(lap)
        return true
    end
    if searchingUid == uid or (searched() and #own.buyRows(snapshot.result) > 0)
        or own.houseShut() then
        return true
    end
    own.lap = lap
    if own.shopInSight() then
        own.readAgain(uid, notice)
    else
        dropSnapshot()
        own.holdWalkRead(uid, notice)
    end
    return true
end

-- Whether the auction house is shut: a purchase heard after it closed walks the list, but
-- reads nothing for a visit that ended.
function own.houseShut()
    local _, why = ask("AHReady", "buy", true)
    return why == "ah_closed"
end

-- The next line of `uid`'s own list the walk may stop on, from the one after it round to the
-- one before it, and whether that is round past the list's end, where one the player looked at and
-- left is passed (own.leftAlone); or nil. `seen` holds the lines this lap has been to.
function own.nextLine(uid, seen)
    local task = taskByUid(uid)
    if task == nil then return nil end
    local rows, place = {}, nil
    for _, row in ipairs(viewRows()) do
        if row.listKey == task.listKey then
            rows[#rows + 1] = row
            if row.taskUid == uid then place = #rows end
        end
    end
    if place == nil then return nil end
    for step = 1, #rows - 1 do
        local at = (place + step - 1) % #rows + 1
        local row, round = rows[at], at < place or own.wentRound == true
        if not (seen ~= nil and seen[row.taskUid]) and not (round and own.leftAlone[row.taskUid])
            and own.walkable(row) then
            return row.taskUid, round
        end
    end
    return nil
end

-- Select a line the player did not pick: its press is a hand-on from the first paint. `round` as
-- own.nextLine answers it.
function own.bringUp(uid, round)
    if round then own.wentRound = true end
    own.handing = uid
    local taken = BBB:ShoppingSelect(uid)
    own.handing = nil
    return taken
end

-- The lap's steps, one after the other, until a line stands ready or an answer is owed. An
-- answer can come inside the search's own call, so it asks for the next step rather than
-- taking it, and a long list of empty lines never nests.
function own.driveLap(lap)
    if lap.driving then
        lap.again = true
        return
    end
    lap.driving = true
    repeat
        lap.again = false
        own.lapStep(lap)
    until own.lap ~= lap or not lap.again
    lap.driving = false
end

function own.lapStep(lap)
    local uid, round = own.nextLine(lap.from, lap.seen)
    if uid == nil then
        own.lapEnd(lap)
        return
    end
    lap.seen[uid], lap.at = true, uid
    if not own.bringUp(uid, round) then
        lap.again = true
        return
    end
    lap.serial = own.pickSerial
    if searched() or own.houseShut() then
        own.lap = nil
    elseif own.shopInSight() then
        own.readPicked(uid)
    else
        own.holdWalkRead(uid, nil)
    end
end

-- The search words that are about the line itself, which the walk passes; any other (the
-- house busy, no answer, an item the game has not loaded yet) leaves the line up with its own
-- sentence.
own.LINE_WORDS = { own_auction_only = true, own_only_in_sample = true, over_cap_only = true,
    over_cap_in_sample = true, item_key_ambiguous = true, name_too_long_for_search = true,
    item_pages_spent = true }

-- An answer for the line the lap stands at (BBB:ShoppingSearch): one with something to buy
-- ends the lap, one without, or dearer than a merchant, passes the line. A search that went with
-- its tab out of sight is held, and the lap with it (own.holdWalkRead).
function own.lapAnswered(uid, why)
    local lap = own.lap
    if lap == nil or lap.at ~= uid or why == "surface_hidden" then return end
    local empty = searched() and (#own.buyRows(snapshot.result) == 0 or own.atMerchant(taskByUid(uid)))
        or (not searched() and own.LINE_WORDS[why] == true)
    if selected ~= uid or lap.serial ~= own.pickSerial or not empty or own.editorHeld() then
        own.lap = nil
        return
    end
    own.driveLap(lap)
end

-- The lap's end: the bar says over the last purchase whether the list is bought, how many of its
-- lines the house could not fill, or that merchants sell all it has left. A line the player
-- skipped is not one the house could not fill, nor one whose purchase is not confirmed, nor one
-- passed as looked at and left where no reading says that nothing is to be had.
function own.lapEnd(lap)
    own.lap = nil
    local task = taskByUid(lap.from)
    if task == nil then return end
    local open, short, his = 0, 0, 0
    for _, row in ipairs(viewRows()) do
        if row.listKey == task.listKey and not own.boughtOut(row) then
            open = open + 1
            if own.atMerchant(row) then
                his = his + 1
            elseif not own.passed[row.taskUid] and not own.unbuyable(row)
                and not own.pendingNow(row.taskUid) and (not own.leftAlone[row.taskUid]
                or lap.seen[row.taskUid] or own.readEmpty(row)) then
                short = short + 1
            end
        end
    end
    local said = lap.said
    if said == nil then
        if short == 0 then return end
        said = { taskUid = selected, kind = "ended" }
    elseif selected ~= lap.from then
        local round = own.wentRound
        BBB:ShoppingSelect(lap.from)
        own.wentRound = round
    end
    said.everyLine, said.short = open == 0 or nil, short > 0 and short or nil
    said.merchants = open > 0 and his == open or nil
    notice = said
    scheduleRefresh()
end

-- A PURCHASE THAT DID NOT GO THROUGH HAS ITS ITEM READ AGAIN, ONCE (Retail and WoW Forever), on
-- the frame after, so nothing is sent from inside the click or the event that ended it. A second
-- failure in a row reads nothing and says its sentence. Answers whether the item is read again.
function own.readLost(uid)
    local task = taskByUid(uid)
    if uid == nil or uid ~= selected or not own.keepsReadings(task) or own.lostUid == uid
        or own.boughtOut(task) or own.editorHeld() or own.houseShut()
        or (run ~= nil and run.running == true) then
        return false
    end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function"
        or not pcall(timer.After, 0, own.runLost) then
        return false
    end
    own.lostUid = uid
    own.lostQueued = { uid = uid, serial = own.pickSerial }
    own.readings[uid] = nil
    if type(snapshot) == "table" and snapshot.taskUid == uid then dropSnapshot() end
    if type(stop) == "table" and stop.taskUid == uid and stop.readingGone then
        stop.rereading = true
    end
    return true
end

function own.runLost()
    local queued = own.lostQueued
    own.lostQueued = nil
    if type(queued) ~= "table" or queued.uid ~= selected or queued.serial ~= own.pickSerial
        or searchingUid == queued.uid then
        return
    end
    local uid = queued.uid
    own.noteHandOn(uid, nil)
    -- Nothing left of it passes the line, as after a purchase.
    own.lap = { from = uid, at = uid, serial = own.pickSerial, seen = { [uid] = true } }
    if own.shopInSight() then
        own.readAgain(uid, nil)
    else
        own.holdWalkRead(uid, nil)
    end
end

-- The walk's search of line `uid`, its press a hand-on; the bar keeps saying what was bought
-- (`said`) until the player's next move.
function own.readAgain(uid, said)
    own.refreshing = true
    pcall(BBB.ShoppingSearch, BBB)
    own.refreshing = nil
    if notice == nil and uid == selected and said ~= nil and said.taskUid == uid then
        notice = said
    end
end

-- THE WALK READS NOTHING WITH NO SHOPPING MOUNT IN SIGHT (Retail and WoW Forever): a message
-- of ours then would shut the game's gate under a press on the tab the player is on. The
-- line it would read is kept, and the first refresh with a Shopping mount in sight reads it
-- as a pick would (own.runWalkRead), unless the player has picked since.
function own.holdWalkRead(uid, said)
    own.walkRead = { uid = uid, serial = own.pickSerial, said = said }
end

-- The selected line held for the same read where no reading of it stands.
function own.holdPicked()
    local task = taskByUid(selected)
    if own.keepsReadings(task) and not own.readingStands(snapshot, task)
        and searchingUid ~= selected then
        own.holdWalkRead(selected, nil)
    end
end

-- SHOPPING COMING INTO VIEW READS THE PICKED LINE (Retail and WoW Forever) where no reading of
-- it stands; a visit's start counts as coming into view. With nothing picked and no list chosen
-- since the /reload, the list changed last comes up; with a bought line picked, the first of its
-- list still to buy. The prices held for the lines are read again: out of sight nothing took one
-- down as its window closed.
function own.noteSight()
    local sight = own.updatedClient() and own.shopInSight()
    local came = sight and not own.sighted
    own.sighted = sight
    if not came then return end
    if own.dropYards ~= nil then own.dropYards() end
    if selected == nil and not own.listChosen and own.pickSerial == 0 then own.showLastList() end
    local picked = taskByUid(selected)
    if picked ~= nil and own.scopeOf(picked) == "shopping" and own.boughtOut(picked) then
        local uid, round = own.nextLine(selected, nil)
        if uid ~= nil then own.bringUp(uid, round) end
    end
    if own.walkRead == nil then own.holdPicked() end
end

-- The list changed last of the player's own with something left to buy. Every list stays on show
-- where there is none, or where a synced task still has something to buy.
function own.showLastList()
    local open, last = {}, nil
    for _, task in ipairs(scopedTasks()) do
        if own.scopeOf(task) == "shopping" and not own.boughtOut(task)
            and not BBB:ShoppingIsSkipped(task.taskUid) then
            if not isLocal(task) then return end
            open[task.listId] = true
        end
    end
    for _, list in ipairs(own.lists()) do
        if open[list.id] and (last == nil
            or (tonumber(list.updatedAt) or 0) > (tonumber(last.updatedAt) or 0)) then
            last = list
        end
    end
    if last ~= nil then BBB:ShoppingShowList(last.id) end
end

-- A SEARCH OF OURS PARKED ON THE GAME'S GATE GOES WITH THE LAST MOUNT OF ITS LINE OUT OF SIGHT
-- (Retail and WoW Forever): it would go out as the gate reopens, shutting it under a press on
-- the tab the player took. A Shopping line's is held as the walk's read is, and read once a
-- Shopping mount is back in sight; a Watch line's goes with the Watch tab, its Search press
-- offered again there. Let go only while no request is in flight, which the coordinator's
-- cancel would end.
function own.holdHiddenSearch()
    local uid = searchingUid
    if uid == nil or not own.updatedClient() or (run ~= nil and run.running == true) then
        return
    end
    local watchLine = own.isWatchUid(uid)
    if (watchLine and own.watchViewVisible()) or (not watchLine and own.shopInSight()) then return end
    local state = ask("AHCoordinatorState")
    if type(state) ~= "table" or state.gateParked ~= true or state.active ~= nil then return end
    pcall(BBB.AHCancel, BBB, nil, "surface_hidden")
    if searchingUid == nil and selected == uid and not watchLine then own.holdWalkRead(uid, nil) end
end

function own.runWalkRead()
    local held = own.walkRead
    if held == nil or not own.shopInSight() then return end
    if own.inPaint then
        scheduleRefresh()
        return
    end
    -- A purchase standing or still observed keeps the read for later: a message of ours now
    -- would shut the gate under it.
    if own.purchaseAfoot() then
        own.repaintSoon()
        return
    end
    own.walkRead = nil
    if held.uid ~= selected or held.serial ~= own.pickSerial or own.editorHeld() then return end
    local task = taskByUid(held.uid)
    if not own.keepsReadings(task) or own.readingStands(snapshot, task) or searchingUid == held.uid
        or (run ~= nil and run.running == true) or own.boughtOut(task) or own.unbuyable(task)
        or own.pendingNow(held.uid) or ask("ActionFamilyReleaseOff", "buy") == true then
        return
    end
    local _, why = ask("AHReady", "buy", true)
    if why ~= "ah_closed" then own.readAgain(held.uid, held.said) end
end

-- Whether a purchase stands (its quote) or the lane still observes one, of any surface.
function own.purchaseAfoot()
    if watch ~= nil or ask("AHBuyQuote") ~= nil then return true end
    local lane = ask("AHBuyState")
    return type(lane) == "table" and lane.observing == true
end

-- Whether the lane holds an unconfirmed purchase of line `uid` at this market now.
function own.pendingNow(uid)
    local pending = ask("AHBuyPending", { market = true })
    for _, row in ipairs(type(pending) == "table" and pending or {}) do
        if row.taskUid == uid then return true end
    end
    return false
end

-- One repaint a second from now, the only thing the timer does.
function own.repaintSoon()
    if own.repaintBooked then return end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    own.repaintBooked = true
    if not pcall(timer.After, 1, function()
        own.repaintBooked = nil
        scheduleRefresh()
    end) then
        own.repaintBooked = nil
    end
end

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
            if held.whole then own.wholeLost[held.taskUid] = nil end
            notice = { taskUid = held.taskUid, kind = "confirmed",
                count = tonumber(outcome.count), total = tonumber(outcome.totalCopper),
                quoted = tonumber(outcome.quotedCopper) }
            dropBoughtRow(held.taskUid, held.row)
            own.forgetRunReading(held.taskUid)
            call(button, "Settle", "confirmed")
            held.walks = true
        elseif outcome.outcome == "failed" then
            if held.whole and outcome.failure ~= "protection_refused" then
                own.wholeLost[held.taskUid] = (own.wholeLost[held.taskUid] or 0) + 1
            end
            if held.serial ~= own.pickSerial or not own.soldFirst(outcome)
                or not own.readLost(held.taskUid) then
                notice = { taskUid = held.taskUid, kind = "failure", code = outcome.failure,
                    clientError = outcome.clientError, attemptKey = held.attemptKey }
            end
            call(button, "Settle", "failed", outcome.failure ~= "protection_refused"
                and "purchase_failed" or held.whole and "finish_refused" or "refused_by_client")
        else
            -- A finish the game answered with nothing at all is not trusted again either.
            if held.whole then own.twoPresses = true end
            call(button, "Settle", "unknown")
        end
    end
    -- A yes to a fill's question named that fill: the next one is asked again.
    if type(own.fillYes) == "table" and own.fillYes.taskUid == held.taskUid then
        own.fillYes = nil
    end
    -- Watch (WoW Forever) is told the lane's verdict on a purchase made over its listing.
    if own.watchOffered() then
        ask("WatchPurchaseSettled", held.taskUid, outcome, held.overHit == true)
    end
    if held.walks then own.walkOn(held) end
    scheduleRefresh()
    return true
end

-- Whether a purchase failed for want of the listing: the house refused it with no reason of
-- its own, or named the item as gone.
function own.soldFirst(outcome)
    if outcome.failure ~= "purchase_failed" then return false end
    local code = tonumber(outcome.clientError)
    if code == nil then return true end
    local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
    return type(enum) == "table" and tonumber(enum.ItemNotFound) == code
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

local function beginWatch(ctx, before, whole)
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
    -- Pressed over Watch's listing: Watch answers for the purchase even once the listing
    -- is let go before the lane concludes.
    local hit = own.watchHit
    watch = { button = ctx.button, taskUid = ctx.taskUid, attemptKey = key, whole = whole,
        row = request.row, serial = own.pickSerial, at = frameNow(),
        overHit = type(hit) == "table" and hit.taskUid == ctx.taskUid or nil }
    -- The lane's own window closes on its clock; the press is told a quarter second
    -- later, and a success event answers sooner through the listener below.
    scheduleObserve(observeSeconds() + 0.25)
    scheduleObserve(0)
end

-- ── A press handed on by a click on the bar ─────────────────────────────────
--
-- A click on Buy next can put the press back on the same spot a frame later over a
-- listing nobody saw armed: a confirmed purchase drops its row and the next one arms, and
-- Refresh re-arms over the reading it asked for. So the click leaves `own.handOn`, and
-- the next arm over another row carries the instant it was first shown (`ctx.shownAt`),
-- which UI.ConfirmButton holds for UI.CONFIRM_SETTLE_SECONDS; no timer acts in its place.
-- The instant is kept while that arm stands. The row the click acted on is not a hand-on;
-- the player's own pick or search, or the visit's end, ends it.
function own.noteHandOn(uid, row)
    own.handOn = { uid = uid, fromRow = row }
end

-- The instant the arm over `row` was first shown, where it was handed on by a click and
-- must stand before it acts; nil for an arm that acts at once.
function own.settleFor(uid, row)
    local pending = own.handOn
    if type(pending) ~= "table" or pending.uid ~= uid or row == nil then return nil end
    -- The row the click acted on, armed again (a purchase that failed, a repaint before
    -- the refresh answers), is one the player saw: it waits for the next row.
    if pending.at == nil and row == pending.fromRow then return nil end
    if pending.row ~= row then
        local now = frameNow()
        if pending.at ~= nil and now ~= nil
            and (now - pending.at) >= (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
            own.handOn = nil
            return nil
        end
        pending.row, pending.at = row, now
    end
    return pending.at
end

-- THE STALE PRESS'S REFRESH (UI.ConfirmButton's `onRefresh`): the task's own search, as
-- Search this item runs it, on the frame after the click that met the old reading, so
-- the press keeps its Refresh word through the click. Asked once however often the press
-- is clicked; not where a search is already in flight or a newer reading has landed. One
-- the house refuses says why on the bar (`snapshot.refusal`). The press it re-arms is
-- handed on, so a double-click's second click cannot buy over the new reading unseen.
function own.refreshPress(ctx)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    if uid == nil or uid ~= selected then return end
    own.noteHandOn(uid, type(ctx.request) == "table" and ctx.request.row or nil)
    if own.refreshQueued ~= nil then return end
    own.refreshQueued = { uid = uid, asOf = tonumber(ctx.asOf) }
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function"
        or not pcall(timer.After, 0, own.runRefresh) then
        own.runRefresh()
    end
end

function own.runRefresh()
    local queued = own.refreshQueued
    own.refreshQueued = nil
    if type(queued) ~= "table" or queued.uid ~= selected or searchingUid == queued.uid then
        return
    end
    if searched() and queued.asOf ~= nil and (tonumber(snapshot.at) or 0) > queued.asOf then
        return
    end
    own.refreshing = true
    pcall(BBB.ShoppingSearch, BBB)
    own.refreshing = nil
end

-- What a CONFIRMED purchase does to the reading behind it. A modern row of one auction
-- keeps a stable id, so the band drops that row and the next press arms over the next
-- listing. A modern row of N auctions sold one of them, and what the client then shows
-- for the rest is unread, so the reading is dropped: the pane asks for a new search and
-- never arms a dearer row while the cheaper ones may stand. A legacy row is an index into
-- a page the purchase re-numbered, and a commodity row the market our purchase just
-- moved, so their reading is dropped too. A NEW reading, never an edit: the adapter's
-- last result keeps saying what it read. A reading held over a deselect is the same
-- reading, so the rule reaches it too: a purchase that settled while its row was let go
-- is never armed over again.
function own.withoutBoughtRow(reading, row)
    local addressed = type(row) == "table" and row.commodity ~= true
        and row.auctionId ~= nil
        and not (row.perAuctionCopper ~= nil and (tonumber(row.count) or 1) > 1)
    local result = reading.result
    if not addressed or type(result) ~= "table" or type(result.rows) ~= "table" then
        return false
    end
    local kept, copy = {}, {}
    for _, entry in ipairs(result.rows) do
        if entry ~= row then kept[#kept + 1] = entry end
    end
    for key, value in pairs(result) do copy[key] = value end
    copy.rows = kept
    reading.result = copy
    reading.cost = nil
    local task = taskByUid(reading.taskUid)
    if task ~= nil then own.landed(task, reading, nil) end
    return true
end

dropBoughtRow = function(uid, row)
    -- A Watch item with no max price was offered one listing, the reading's whole offer:
    -- the rows left are dearer ones nothing has offered, so the reading goes with it.
    local task = taskByUid(uid)
    local whole = own.anyPrice(task) and task.scope == "watch"
    local held = own.heldReading
    if type(held) == "table" and held.taskUid == uid
        and (whole or not own.withoutBoughtRow(held, row)) then
        own.heldReading = nil
    end
    local kept = own.readings[uid]
    if type(kept) == "table" and (whole or not own.withoutBoughtRow(kept, row)) then
        own.readings[uid] = nil
    end
    if type(snapshot) ~= "table" or snapshot.taskUid ~= uid then return end
    if whole or not own.withoutBoughtRow(snapshot, row) then dropSnapshot() end
end

-- ── One view ────────────────────────────────────────────────────────────────

local viewIsVisible = Surface.viewIsVisible

-- The purchase affordances, BUILT FROM THE MECHANISM RECORD AND REBUILT WHEN IT MOVES
-- (`onMechanismChanged`); old controls are disarmed and hidden, never destroyed. TWO
-- CONTROLS, ONE SLOT, because the two lanes end differently: both are built into the
-- bar's PRIMARY slot, and the paint puts the armed row's one there (`bar:SetPrimary`,
-- which also ATTACHES it, so only the primary writes the bar's state line).
local mountBuyConfirm

local function outcomeFor(view)
    -- What the confirm machinery tells the surface. `blocked` is a stop drawn inside
    -- the click (the widget has just written its own reason); the lane's own words go
    -- over it here, in the same click. A failure the lane has a sentence for stays on
    -- the bar as a notice after the press re-arms.
    return function(ctx, result, code, refusedBy)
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
        -- The game would not have the purchase finished outside a click: nothing was paid, it
        -- is handed back, and every purchase takes its two presses until a /reload.
        if result == "failed" and code == "finish_refused" then
            own.twoPresses = true
            if ask("AHBuyRefusedConfirm", uid, refusedBy == "ADDON_ACTION_FORBIDDEN"
                and "action_forbidden" or "action_blocked") ~= true then
                ask("AHBuyCancelPurchase", "protection_refused")
            end
            if watch ~= nil and watch.taskUid == uid then observeLane() end
            notice = { taskUid = uid, kind = "failure", code = "purchase_failed" }
        end
        -- A quote that never came has a Shopping line's item read again, once, with nothing
        -- said; the next one is said (Retail and WoW Forever).
        local unquoted = result == "cancelled" and view.kind ~= "watch" and own.updatedClient()
            and (code == "quote_expired" or code == "quote_unavailable")
        if unquoted or (result == "cancelled"
            and (code == "quote_expired" or code == "self_found")) then
            if not (unquoted and own.readLost(uid)) then
                notice = { taskUid = uid, code = code }
            end
        end
        -- The game refused the press: a purchase its first step left standing goes with it.
        if result == "failed" and code == "refused_by_client" and own.updatedClient() then
            local standing = ask("AHBuyQuote")
            if type(standing) == "table" and standing.taskUid == uid then
                ask("AHBuyCancelPurchase", "protection_refused")
            else
                -- A refused item press or second step: the lane's attempt follows the press.
                -- The receipt names the refusal the game reported.
                ask("AHBuyRefusedConfirm", uid, refusedBy == "ADDON_ACTION_FORBIDDEN"
                    and "action_forbidden" or "action_blocked")
            end
            -- Nothing of the refused attempt stays watched: a purchase the player then makes
            -- in the game's own window is the line's (own.noteHandPurchase).
            if watch ~= nil and watch.taskUid == uid then observeLane() end
        end
        if view.paintNotice then pcall(view.paintNotice) end
        scheduleRefresh()
    end
end

-- A refusal of the item press stands only where the lane takes it too: not once the lane's
-- attempt has shown its purchase, which the lane keeps unconfirmed (AHBuy.lua refusalWatch).
function own.refusalStands(ctx)
    return ask("AHBuyAttemptShown", type(ctx) == "table" and ctx.taskUid or nil) ~= true
end

-- On Retail and WoW Forever a Shopping mount's purchase presses are drawn not ready inside
-- their settle (UI/Confirm.lua `opts.drawSettle`), and what a click would pay (the item,
-- the quantity and the total) stands before a click acts (`opts.figuresOf`).
function own.buyDrawsSettle()
    return own.updatedClient()
end

-- How long a Shopping press holds the reading it was armed over on Retail and WoW Forever:
-- the window a line's kept reading stands (own.readingStands); nil keeps the kit's own.
function own.buyWindow()
    if not own.updatedClient() then return nil end
    return tonumber((ask("AHPostRevalidateMaxAge")))
end

-- A wait on the game a Shopping press is in stands quiet this long on Retail and WoW
-- Forever before the bar names it (UI/Confirm.lua `opts.quietWait`, own.nameWait).
own.QUIET_WAIT = 2

function own.quietWait()
    if not own.updatedClient() then return nil end
    return own.QUIET_WAIT
end

-- A press armed over a reading is drawn in its stale form the moment that reading passes
-- the press's window (Retail and WoW Forever): one repaint-only timer, at the latest edge.
function own.staleTick(readAt)
    local window = own.buyWindow()
    local now = frameNow()
    if readAt == nil or window == nil or now == nil or type(BBB.ClientAfter) ~= "function" then
        return
    end
    local edge = readAt + window
    if own.staleEdge == edge or edge < now then return end
    own.staleEdge = edge
    BBB.ClientAfter(edge - now + 0.05, function()
        if own.staleEdge ~= edge then return end
        own.staleEdge = nil
        scheduleRefresh()
    end)
end

function own.buyFigures(ctx)
    if not own.updatedClient() then return nil end
    local request = type(ctx) == "table" and ctx.request or nil
    local row = type(request) == "table" and request.row or nil
    if type(row) ~= "table" then return nil end
    local fill = request.shownFill
    local quantity, total = row.count, row.buyoutCopper
    if type(fill) == "table" then
        quantity, total = fill.quantity, fill.totalCopper
    elseif tonumber(row.perAuctionCopper) ~= nil then
        quantity, total = 1, row.perAuctionCopper
    end
    -- What the click would be bounded by besides: the quantity the line wants, the remaining
    -- the pane shows, the line's max price and whether a fill at any price stands; and whether
    -- the click alone would buy.
    return table.concat({ tostring(request.taskUid), tostring(row.itemId), tostring(quantity),
        tostring(total), tostring(request.lineQty), tostring(request.shownRemaining),
        tostring(request.lineCap), tostring(type(fill) == "table"),
        tostring(request.onePress == true) }, "\1")
end

-- Whether the server quoted exactly the total the pane showed at the first press (Retail
-- and WoW Forever): the same figures stood through the round trip, so Complete purchase
-- is ready at once (UI/Confirm.lua's `stage.stands`); any other quote starts the dwell, and so
-- does one whose second press answers the bar's warning (`ctx.asks`).
function own.quoteStands(ctx, event, _unit, total)
    if event ~= "COMMODITY_PRICE_UPDATED" or not own.updatedClient() then return false end
    if type(ctx) == "table" and ctx.asks then return false end
    local quote = ask("AHBuyQuote")
    local agreed = type(quote) == "table" and tonumber(quote.agreedCopper) or nil
    if agreed == nil or tonumber(total) ~= agreed then return false end
    -- Only a fill the press carried was shown before the first click.
    local request = type(ctx) == "table" and ctx.request or nil
    local fill = type(request) == "table" and request.shownFill or nil
    return type(fill) == "table" and tonumber(fill.totalCopper) == agreed
        and tonumber(fill.quantity) == tonumber(quote.quantity) and quote.taskUid == ctx.taskUid
        and own.onPane(ctx)
end

-- ── One press buys a stackable (Retail and WoW Forever) ─────────────────────
--
-- Buy next on a stackable of the player's own list buys what the bar shows: the click asks the
-- game for its price, and that answer, at or under the total shown, completes the purchase.
-- own.pressTerms says which presses keep their second one.

-- Whether every press on line `uid` keeps it whatever it costs: after a finish the game refused,
-- until a /reload and on every line (own.twoPresses); after two in a row it answered with the
-- purchase failed, on that line for the visit (own.wholeLost), since that may be how a client
-- refuses one, or only two listings somebody else bought first.
function own.takesTwo(uid)
    return own.twoPresses == true or (own.wholeLost[uid] or 0) >= 2
end

-- How dear one unit at `copper` is beside the figure held for the item.
function own.dearText(copper, figure)
    return TEXT.fillDear(math.floor(copper * 100 / figure.copper + 0.5), figure.basis)
end

-- What the press over `fill` may do by itself and says beside its total: whether it buys whole,
-- the clause (a resolver) and its tone, and whether that clause is why it takes a second press.
-- `limit` is the dearest unit that is not dear, nil where nothing recent prices the item. With
-- that, the total, the dearest unit or the gold the visit began with unread it never buys whole.
function own.pressTerms(task, fill, limit, yard)
    local total, top = tonumber(fill.totalCopper), tonumber(fill.marginalUnitCopper)
    local rest, from = tonumber(fill.restQuantity) or 0, tonumber(fill.restUnitCopper)
    local dear = limit ~= nil and top ~= nil and top > limit
    local purse = own.openPurse
    local half = purse ~= nil and total ~= nil and total * 2 > purse
    local whole = limit ~= nil and top ~= nil and total ~= nil and purse ~= nil and not dear and not half
        and BBB.AH_BUY_ONE_PRESS ~= false and not own.takesTwo(task.taskUid)
    local sells = own.merchantUnder ~= nil and total ~= nil
        and own.merchantUnder(task, tonumber(fill.quantity) or 0, total) or nil
    if sells ~= nil then
        return false, function() return TEXT.fillMerchant(sells.copper) end, "warn", true
    elseif dear then
        local figure = yard.figure
        return false, function() return own.dearText(top, figure) end, "warn", true
    elseif half then
        return false, TEXT.fillHalfGold, "warn", true
    elseif rest > 0 and from ~= nil then
        return whole, function() return TEXT.fillRest(rest, from) end, limit ~= nil and "warn" or nil
    elseif top ~= nil and top ~= tonumber(fill.cheapestUnitCopper) then
        return whole, function() return TEXT.fillUpTo(top) end, nil
    end
    return whole, nil, nil
end

-- The clause beside the total of the press on `ctx`, and its tone: the words it was armed with, or
-- where a quote stands over another total than they were said of, that quote's own. Its dearest
-- unit is the rows' where they add up to it, else no less than the average.
function own.clauseOf(ctx)
    if type(ctx) ~= "table" then return nil, nil end
    local quote, task = ask("AHBuyQuote"), taskByUid(ctx.taskUid)
    local shown = type(ctx.request) == "table" and ctx.request.shownFill or nil
    local quantity, total = nil, nil
    if type(quote) == "table" and quote.taskUid == ctx.taskUid and quote.totalSource == "quote" then
        quantity, total = tonumber(quote.quantity), tonumber(quote.totalCopper)
    end
    if type(shown) ~= "table" or task == nil or total == nil or quantity == nil or quantity < 1
        or (quantity == tonumber(shown.quantity) and total == tonumber(shown.totalCopper)) then
        return ctx.clause, ctx.clauseTone
    end
    local limit, yard = nil, nil
    if own.dearLimit ~= nil then limit, yard = own.dearLimit(task) end
    local top = math.ceil(total / quantity)
    local fill = { quantity = quantity, totalCopper = total, marginalUnitCopper = top,
        cheapestUnitCopper = top }
    local cost = ask("AHBuyCost", { itemId = task.itemId, commodity = true, wanted = quantity })
    if type(cost) == "table" and cost.totalCopper == total then
        fill.marginalUnitCopper, fill.cheapestUnitCopper = cost.marginalUnitCopper, cost.cheapestUnitCopper
    end
    local _, clause, tone = own.pressTerms(task, fill, limit, yard)
    return clause, tone
end

-- Whether the standing purchase `quote` is a press's that buys whole, waiting on the game: the
-- bar's own total says all there is to say of it.
function own.buyingWhole(quote)
    if quote.onePress ~= true then return false end
    local waits = false
    eachButton(function(view, button)
        waits = waits or (button ~= nil and button == view.detail.buyCommodity
            and call(button, "Phase") == "pending" and own.buysWhole(call(button, "Context")))
    end)
    return waits
end

-- Whether the press on this context buys whole.
function own.buysWhole(ctx)
    local request = type(ctx) == "table" and ctx.request or nil
    return type(request) == "table" and request.onePress == true and not own.takesTwo(ctx.taskUid)
end

-- Whether the game's answer may end the purchase the click on `ctx` began (UI/Confirm.lua
-- `stage.finishes`): the lane's quote is payable at or under the total that press showed. Over
-- it nothing is paid: where the rows explain the rise Complete purchase stands over both
-- figures, else the purchase is handed back and the item read again.
function own.finishes(ctx, event, first, second)
    if not own.buysWhole(ctx) or not own.onPane(ctx) then return nil end
    if event == "COMMODITY_PRICE_UPDATED" then
        ask("AHBuyHearQuote", first, second)
    elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
        ask("AHBuyHearRows", first)
    end
    local uid, task = ctx.taskUid, taskByUid(ctx.taskUid)
    local quote = ask("AHBuyQuote")
    if type(quote) ~= "table" or quote.taskUid ~= uid or quote.onePress ~= true or task == nil
        or quote.taskRevision ~= task.revision or quote.totalSource ~= "quote" then
        return nil
    end
    local agreed, total = tonumber(quote.agreedCopper), tonumber(quote.totalCopper)
    if agreed == nil or total == nil then return nil end
    if quote.armed == true then return total <= agreed or nil end
    if own.BUY_WAITS[quote.reason] then return "wait" end
    local moved = { field = "quoteTotal", was = agreed, now = total }
    if quote.reason == "quote_changed" and ask("AHBuyRiseShown", uid, total) == true then
        stop = { taskUid = uid, reason = "quote_changed", detail = moved }
        return nil, own.diffFor("quote_changed", moved, ctx)
    end
    if quote.reason == "listing_moved" or quote.reason == "cap_exceeded" then
        ask("AHBuyCancelPurchase", "listing_moved")
        stop = { taskUid = uid, reason = "listing_moved", detail = moved, readingGone = true,
            diff = own.diffFor("listing_moved", moved, ctx) }
        if searched() and snapshot.taskUid == uid then dropSnapshot() end
        own.readLost(uid)
        return "end", "listing_moved"
    end
    return nil
end

-- Whether `button` is a press of a mount on screen.
function own.pressInView(button)
    for _, view in ipairs(views) do
        local detail = view.detail
        if type(detail) == "table" and button ~= nil
            and (detail.buy == button or detail.buyCommodity == button) then
            return viewIsVisible(view)
        end
    end
    return false
end

-- Whether a quote that lands for `ctx` may stand (Retail and WoW Forever): its line is the one
-- selected, its press's mount is on screen, and no draft the line cannot take stands over it.
function own.onPane(ctx)
    return type(ctx) == "table" and ctx.taskUid ~= nil and ctx.taskUid == selected
        and own.pressInView(ctx.button) and not own.draftPending(ctx.taskUid)
end

-- A quote that may not stand: its purchase handed back, its press stood down.
function own.dropStray(ctx)
    local quote = ask("AHBuyQuote")
    if type(quote) == "table" and quote.taskUid == ctx.taskUid then ask("AHBuyCancelPurchase") end
    call(ctx.button, "Disarm")
end

-- Whether the quote line shows the server's quote for `uid` now (`quoteShown`).
function own.quoteOnPane(uid)
    return type(quoteShown) == "table" and uid ~= nil and quoteShown.taskUid == uid
end

-- A step that waits on the game (Retail and WoW Forever) is held like every other hold: the
-- gate and the lane are read again each second and on the next frame, a repaint only.
function own.holdForGame()
    own.held = true
    own.pollGate()
    scheduleRefresh()
end

-- The calls a refusal of either step of the commodity press names, in the spellings a client
-- reports them, so the kit ties ADDON_ACTION_BLOCKED to this press (UI/Confirm.lua `calls`).
own.COMMODITY_CALLS = { "C_AuctionHouse.StartCommoditiesPurchase", "StartCommoditiesPurchase",
    "C_AuctionHouse.StartCommoditiesPurchase()", "StartCommoditiesPurchase()",
    "C_AuctionHouse.ConfirmCommoditiesPurchase", "ConfirmCommoditiesPurchase",
    "C_AuctionHouse.ConfirmCommoditiesPurchase()", "ConfirmCommoditiesPurchase()" }

-- The waits on the game a standing purchase answers with (AHBuy.lua): Complete purchase
-- holds its step through them, drawn not ready, and takes no click.
own.BUY_WAITS = { listing_rechecking = true, throttle_not_ready = true }

-- What the game says after its quote that a finish waits for: its message gate open again, and
-- the rows it was asked to read again.
own.FINISH_EVENTS = { "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "COMMODITY_SEARCH_RESULTS_UPDATED" }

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
        -- A DRAFT IS AN INPUT THE PRESS DEPENDS ON: a typed figure not yet saved is
        -- saved NOW, quietly (no repaint inside the click), so the lane's L1 check stops
        -- on the moved line instead of buying under the old one. An unreadable draft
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
        -- THE PRESS AFTER A LINE-CHANGED STOP ACTS ON THE LINE THAT STOP SHOWED: the
        -- stop drew the saved figures, so this click is judged against them, and a line
        -- that moved again since stops again on the new difference.
        if type(stop) == "table" and type(stop.line) == "table" and type(request) == "table"
            and stop.taskUid == request.taskUid then
            request.taskRevision = stop.line.rev
            request.lineQty, request.lineCap = stop.line.qty, stop.line.capCopper
        end
        -- The item's own figure, read now, inside the click: what the lane holds a max
        -- price nobody typed against (AHBuy.lua check 8c).
        if type(request) == "table" then
            -- The remaining the pane shows now bounds the press, and a yes to a stack holds
            -- only for the remaining it named: both read in the click, as the figure is, so
            -- nothing moved since the press armed is outlived.
            local task = taskByUid(request.taskUid)
            if request.lane ~= "local" then request.shownRemaining = own.stockBound(task) end
            if request.overDeliveryAck and not own.overDeliveryYesHolds(task) then
                request.overDeliveryAck = nil
            end
            request.held = own.heldFigureFor(request.taskUid,
                type(request.row) == "table" and request.row.itemId) or false
            -- A figure held now ends the yes given while nothing priced the item.
            local unheld = own.unheldYes
            if request.held and type(unheld) == "table" and unheld.taskUid == request.taskUid then
                own.unheldYes, request.capUnheldAck = nil, nil
            end
        end
        local prepared, reason, refusal = ask("AHBuyRevalidate", request)
        if prepared ~= nil then return true end
        local uid = ctx and ctx.taskUid
        stop = { taskUid = uid, reason = reason, detail = refusal }
        if reason == "list_changed" and type(request) == "table" and request.lane == "local" then
            local line = ask("ShoppingLocalLine", uid)
            if type(line) == "table" then
                stop.line = { rev = line.rev, qty = line.qty, capCopper = line.capCopper }
            end
        end
        -- Two of the lane's words are QUESTIONS rather than stops (checks 7 and 8a).
        -- The press stops to ask, the question goes on the bar, and the answer is its
        -- own press, never this one.
        local kind = ackKindFor(reason, refusal)
        if kind ~= nil then
            noteAckPrompt(uid, request and request.row, kind, refusal)
            stop.ack = kind
            return false, {}
        end
        -- A listing that moved took the reading with it: the pane lets go of it and the
        -- next step is a new search, not a Review that stops again. The stop and its
        -- difference stay on the bar.
        local diff = own.diffFor(reason, refusal, ctx)
        stop.fundsNeverCovered = reason == "insufficient_funds"
            and not own.fundsFell(refusal, ctx)
        -- A standing fill past the remaining the pane now shows is handed back, and the
        -- next step is a new search, as after a listing that moved.
        if reason == "quantity_changed" then ask("AHBuyCancelPurchase", "quantity_changed") end
        if reason == "listing_moved" and own.updatedClient() then
            local standing = ask("AHBuyQuote")
            if type(standing) == "table" and standing.taskUid == uid then
                ask("AHBuyCancelPurchase", "listing_moved")
            end
        end
        if reason == "listing_moved" or reason == "quantity_changed" then
            stop.readingGone, stop.diff = true, diff
            if searched() and snapshot.taskUid == uid then dropSnapshot() end
            if reason == "listing_moved" and view.kind ~= "watch" then own.readLost(uid) end
        end
        return false, diff
    end

    -- Click one, and on the commodity lane it is NOT the money call:
    -- `AHBuyCommit` routes a modern commodity row to `StartCommoditiesPurchase`,
    -- which asks the server for a price and moves nothing.
    local function commitBuy(ctx)
        local ok, reason, refusal = ask("AHBuyCommit", ctx and ctx.request)
        -- The pane repaints on the next frame either way: a quote line to open, or a
        -- refusal to say.
        scheduleRefresh()
        if ok == true then return true end
        -- The client refused the plain press inside its call (AHBuy.lua's first step, which
        -- already moved the record): the game's refusal, so the guided row is built now.
        if reason == "unsupported_client" and type(refusal) == "table" and refusal.blocked ~= nil
            and own.updatedClient() then
            return false, "refused_by_client"
        end
        return false, (type(reason) == "string" and reason) or "client_error"
    end

    -- The addressed lane's click, which IS the purchase. One purchase, one yes: the
    -- acknowledgement is spent with the press it authorised.
    local function commitBuyOnce(ctx)
        local before = lastAttemptKey()
        local ok, reason = commitBuy(ctx)
        if ok == true then
            ack, ackPrompt = nil, nil
            own.noteHandOn(ctx.taskUid, type(ctx.request) == "table" and ctx.request.row or nil)
            beginWatch(ctx, before)
        end
        return ok, reason
    end

    -- The purchase's last call, over the quote `shown` (its line, quantity and total): what
    -- click two does, and with `whole` what the first press's own finish does over the game's
    -- answer to it. Answers the kit's `perform` contract.
    local function completeBuy(ctx, shown, whole)
        local request = (ctx and ctx.request) or {}
        local before = lastAttemptKey()
        local ok, reason, refusal = ask("AHBuyConfirm", {
            taskUid = request.taskUid,
            taskRevision = request.taskRevision,
            row = request.row,
            overDeliveryAck = request.overDeliveryAck,
            capStaleAck = request.capStaleAck,
            held = request.held,
            capOverHeldAck = request.capOverHeldAck,
            capUnheldAck = request.capUnheldAck,
            -- Read in this click by revalidateBuy.
            shownRemaining = request.shownRemaining,
            quantity = shown.quantity,
            totalCopper = shown.totalCopper,
            onePress = whole or nil,
        })
        scheduleRefresh()
        if ok == true then
            -- Refused inside the call: the kit hands the press back (outcomeFor).
            local outcome = whole and ask("AHBuyOutcome") or nil
            if type(outcome) == "table" and outcome.attemptKey ~= before
                and outcome.taskUid == request.taskUid and outcome.failure == "protection_refused" then
                return false, "finish_refused"
            end
            ack, ackPrompt = nil, nil
            own.noteHandOn(request.taskUid, request.row)
            beginWatch(ctx, before, whole)
            return true
        end
        if own.updatedClient() and own.BUY_WAITS[reason] and not whole then
            own.holdForGame()
            return false, reason, nil, true
        end
        -- A refusal BEFORE the money call. The difference it names travels
        -- as the third value, for a widget that holds the stage over it.
        reason = (type(reason) == "string" and reason) or "client_error"
        local diff = own.diffFor(reason, refusal, ctx)
        stop = { taskUid = request.taskUid, reason = reason, detail = refusal,
            fundsNeverCovered = reason == "insufficient_funds"
                and not own.fundsFell(refusal, ctx) }
        -- A LISTING THAT MOVED TOOK THE READING WITH IT here too: the lane
        -- handed the purchase back and the widget holds only
        -- `quote_changed`, so this press ends; the reading goes and the stop
        -- keeps its difference over a greyed press (own.paintGoneStop), with
        -- Search this item the next step.
        if reason == "listing_moved" then
            stop.readingGone, stop.diff = true, diff
            if searched() and snapshot.taskUid == request.taskUid then
                dropSnapshot()
            end
            if view.kind ~= "watch" then own.readLost(request.taskUid) end
        end
        return false, reason, diff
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
    -- Watch's tab keeps its own dwell (its listing's), so the figures, freshness and quiet wait
    -- below are a Shopping mount's; both draw the kit's own holds.
    local shopping = view.kind ~= "watch"

    -- The purchase affordance. ONE STAGE rather than a bare `perform`, for the
    -- stage's own deadline: the press waits one second past the lane's observation
    -- window, so the lane's verdict reaches it first.
    detail.buy = UI.ConfirmButton(slot, {
        family = "buy",
        mechanism = buyMechanism(),
        -- The game may name the item call refused a frame or more after it, past the lane's own
        -- token: the press takes the names the lane takes (AHBuy.lua refusalWatch).
        calls = own.updatedClient() and BBB.AH_BUY_ITEM_CALLS or nil,
        refusalStands = own.refusalStands,
        caption = "BUY_NEXT",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        onMechanismChanged = remount,
        outcome = outcome,
        drawSettle = own.buyDrawsSettle,
        figuresOf = shopping and own.buyFigures or nil,
        freshnessMax = shopping and own.buyWindow or nil,
        quietWait = shopping and own.quietWait or nil,
        -- THE GUIDED FALLBACK, DECLARED AT BUILD, because `buy` takes
        -- player-executes on the MODERN house (UI/Confirm.lua's MECHANISM_DEFAULTS),
        -- and a button built without it refuses to build at all there. The sentence
        -- is the CATALOG's generic instruction rather than a key of this file's own.
        guided = { instructionId = "GENERIC" },
        tryRefused = own.TRY_REFUSED,
        revalidate = revalidateBuy,
        onRefresh = own.refreshPress,
        stages = { { perform = commitBuyOnce, deadlineFn = pressDeadline } },
    })

    -- THE COMMODITY LANE'S OWN AFFORDANCE: a staged button whose first stage never sees
    -- its await event settles `cancelled` and CANCELS the client's purchase, right for an
    -- aged-out quote and wrong for an addressed bid (which must close `unknown` and
    -- latch). Two clicks because StartCommoditiesPurchase and ConfirmCommoditiesPurchase
    -- are two calls with a server round trip between them.
    detail.buyCommodity = UI.ConfirmButton(slot, {
        family = "buy",
        mechanism = buyMechanism(),
        calls = own.updatedClient() and own.COMMODITY_CALLS or nil,
        caption = "BUY_NEXT",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        onMechanismChanged = remount,
        outcome = outcome,
        drawSettle = own.buyDrawsSettle,
        figuresOf = shopping and own.buyFigures or nil,
        freshnessMax = shopping and own.buyWindow or nil,
        quietWait = shopping and own.quietWait or nil,
        guided = { instructionId = "GENERIC" },
        tryRefused = own.TRY_REFUSED,
        revalidate = revalidateBuy,
        onRefresh = own.refreshPress,
        stages = {
            {
                perform = commitBuy,
                awaitEvents = { "COMMODITY_PRICE_UPDATED" },
                -- Retail answers a self-found character with an event of its own, and the
                -- bar says it in the client's words (AHBuy.lua's `self_found`).
                failEvents = { "COMMODITY_PRICE_UNAVAILABLE",
                    "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND" },
                failCodes = { COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND = "self_found" },
                -- A quote that never came is handed back through the lane, which
                -- cancels only a purchase the client still holds for us.
                abandon = function() ask("AHBuyCancelPurchase", "quote_expired") end,
                -- The CLIENT's own deadline where it publishes one, read through the
                -- lane so one file owns the feature detection.
                deadlineFn = function()
                    local quote = ask("AHBuyQuote")
                    return type(quote) == "table" and tonumber(quote.expiresIn) or nil
                end,
                stands = shopping and own.quoteStands or nil,
                -- One press buys: the game's answer to it ends the purchase (own.finishes).
                finishEvents = shopping and own.updatedClient() and own.FINISH_EVENTS or nil,
                finishes = shopping and own.finishes or nil,
                finish = shopping and function(ctx)
                    local quote = ask("AHBuyQuote")
                    if type(quote) ~= "table" or quote.taskUid ~= ctx.taskUid then
                        return false, "no_purchase_started"
                    end
                    return completeBuy(ctx, { taskUid = quote.taskUid, quantity = quote.quantity,
                        totalCopper = quote.totalCopper }, true)
                end or nil,
            },
            {
                -- Click two: pay the quote the line SHOWS (`quoteShown`), nothing else,
                -- so a server that re-priced comes back as `quote_changed` with both.
                perform = function(ctx)
                    local shown = quoteShown
                    local request = (ctx and ctx.request) or {}
                    -- A quote the lane holds that the pane has not drawn yet is a wait (the
                    -- next frame draws it), never a failure.
                    if (type(shown) ~= "table" or shown.taskUid ~= request.taskUid)
                        and own.updatedClient() then
                        local held = ask("AHBuyQuote")
                        if type(held) == "table" and held.taskUid == request.taskUid
                            and held.totalSource == "quote" then
                            own.holdForGame()
                            return false, "quote_unavailable", nil, true
                        end
                    end
                    -- `paintQuote` only ever records the SERVER's figure, so this is a
                    -- boundary assertion: no future writer of `quoteShown` can make
                    -- the money call reachable without a rendered figure.
                    if type(shown) ~= "table" or shown.totalCopper == nil then
                        return false, "quote_unavailable"
                    end
                    if shown.taskUid ~= request.taskUid then
                        return false, "no_purchase_started"
                    end
                    -- A wait on the game (the rows being read again, the gate shut) holds
                    -- this step: nothing is asked of the lane, and the press waits drawn
                    -- not ready (the fourth answer) rather than starting over.
                    local standing = own.updatedClient() and ask("AHBuyQuote") or nil
                    if type(standing) == "table" and standing.taskUid == request.taskUid
                        and own.BUY_WAITS[standing.reason] then
                        own.holdForGame()
                        return false, standing.reason, nil, true
                    end
                    return completeBuy(ctx, shown, nil)
                end,
                deadlineFn = pressDeadline,
            },
        },
        -- The stage-1 answer: AHBuy.lua's own listener records the quote and may not
        -- have run yet this frame, so the repaint is on the NEXT frame; it arms nothing.
        quote = function(ctx, event, unit, total)
            -- THE READING CLICK TWO PAYS IS THE QUOTE, NOT THE SEARCH: the freshness
            -- belt measures the server's answer, which has just arrived.
            if type(ctx) == "table" then ctx.asOf = frameNow() end
            if type(ctx) == "table" and own.updatedClient() and not own.onPane(ctx) then
                own.dropStray(ctx)
                scheduleQuoteRefresh()
                return true
            end
            -- Complete purchase is drawn ready only over the quote the pane shows: drawn here,
            -- where the lane already holds it, and otherwise held until the next frame draws it;
            -- over a gate the game has not reopened, until it does (own.holdBuy); on the Watch tab
            -- also through the dwell this quote starts.
            if type(ctx) == "table" and own.updatedClient() then
                -- The lane records this very event first, whichever frame hears it first.
                if event == "COMMODITY_PRICE_UPDATED" then ask("AHBuyHearQuote", unit, total) end
                local task = taskByUid(ctx.taskUid)
                if task ~= nil and own.paintQuote ~= nil then pcall(own.paintQuote, detail, task) end
                local dwell = (not shopping) and own.watchDwellLeft(ctx) or 0
                if dwell > 0 then own.dwellTick(dwell) end
                if ask("AHBuyGateOpen") == false or not own.quoteOnPane(ctx.taskUid) or dwell > 0 then
                    call(ctx.button, "SetNotReady", true)
                end
            end
            scheduleQuoteRefresh()
            return true
        end,
    })
    -- Where the bar has no room for the clause beside its total, the press's hover says it.
    for _, press in ipairs(shopping and { detail.buy or false, detail.buyCommodity or false } or {}) do
        if type(press) == "table" then
            press._hintFn = function()
                local ctx = call(press, "Context")
                local clause = own.clauseOf(ctx)
                if type(clause) ~= "function" or call(detail.bar.contextNote, "IsShown") then
                    return nil
                end
                return UI.OpenOnCapital(clause())
            end
        end
    end
    -- Neither is on screen until the paint puts one of them in the bar's slot.
    call(detail.buy, "Hide")
    call(detail.buyCommodity, "Hide")
    -- Both lanes' presses share the slot, at one width whichever stands in it.
    local family = {}
    if view.kind == "watch" then
        -- Watch's bar stands Enable Buy next in this slot too (tryAtPrimary): the family
        -- is named by its words, so the slot is one width whether the presses are guided.
        family = { "BUY_NEXT", function() return UI.ConfirmCaption("COMPLETE_PURCHASE") end,
            function() return UI.TryButtonText(UI.ConfirmCaption("BUY_NEXT")) end }
    else
        if detail.buy ~= nil then family[#family + 1] = detail.buy end
        if detail.buyCommodity ~= nil then family[#family + 1] = detail.buyCommodity end
    end
    call(bar, "SetPrimaryFamily", family)
    return detail.buy ~= nil and detail.buyCommodity ~= nil
end

-- ── The line editor (a line on the player's own list) ───────────────────────
--
-- Quantity, the max price each (the FIXED copper figure the purchase is bounded by), the
-- market line for THIS item with each figure's source and age, the two presses saving a
-- market figure as the max price, and the line's two presses. Built once per view, shown
-- only for a local line. Every region hangs off the detail pane by a plain handle, so the
-- price fences' frame walks read it.

function own.buildEditor(detail, block)
    -- The rows' own stack: the window's card, else the pane's.
    block = block or detail
    -- ONE GRID: label | value | source, every label in one column as wide as the widest,
    -- every value at one x.
    local editRow = UI.FieldRows(block, { density = "header" })
    detail.editRow = editRow
    detail._editSpec = { measure = true }
    block:Add(editRow, detail._editSpec)
    editRow.qty = UI.Stepper(editRow, {
        min = 1, max = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999, width = 96,
        -- A press of - or +, or a typed figure committed: saved onto the line it was
        -- typed FOR, never onto whichever line is selected by then.
        onChange = function(value)
            if own.painting then return end
            local key = own.qtyDraftKey or own.editorKey
            own.qtyDraftKey, own.qtyDraftBox, own.qtyRefused = nil, nil, nil
            -- A figure already the line's, committed as it was typed, is not written again:
            -- a second write would move the line's revision under an armed press.
            local row = own.updatedClient() and taskByUid(key) or nil
            if isLocal(row) and tonumber(row.requestedQty) == value then
                own.noteDraft()
                return
            end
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
            if own.typedQty(editRow.qty) then return end
            own.noteDraft()
        end)
        -- Letting go of the box ends a refused figure's reason with the draft it was for.
        pcall(qtyBox.HookScript, qtyBox, "OnEditFocusLost", function()
            if own.qtyRefused ~= nil and not own.draftPending(own.qtyDraftKey) then
                own.qtyRefused = nil
                own.scheduleRefresh()
            end
        end)
    end
    -- Escape backs out: the saved quantity goes back in the box and nothing is saved.
    call(qtyBox, "SetScript", "OnEscapePressed", function(box)
        own.qtyDraftKey, own.qtyDraftBox, own.qtyRefused = nil, nil, nil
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
        -- The coin boxes and the one box differ in width: the line lays out again.
        onMode = function()
            if own.scheduleRefresh ~= nil then own.scheduleRefresh() end
        end,
        -- Enter saves the draft onto its own line; one the box cannot read stays in
        -- the box, and the hint under it says how to type an amount.
        onEnter = function()
            if own.painting then return end
            local key = own.capDraftKey or own.editorKey
            own.saveCapDraft(false)
            own.noteDraft()
            if detail._kind == "watch" then own.watchCapEntered(key) end
        end,
        onChange = function(_, valid)
            if own.painting or own.editorKey == nil then return end
            -- What the player is typing is a DRAFT of the line on the editor until it
            -- is saved: a repaint never writes the saved figure over it.
            own.capDraftKey, own.capDraftBox = own.editorKey, editRow.cap
            own.capInvalid, own.capRefused = not valid, nil
            own.echo(editRow, editRow.cap and editRow.cap:GetCopper() or nil)
            if own.typedCap(editRow.cap, valid) then return end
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
    -- The amount the box read, in coins, in the max price row's source slot while a draft
    -- is in the box (the widget's own echo hangs outside the grid's slot), in the pane's
    -- short table money form.
    editRow.capEcho = UI.MoneyText(editRow, { mode = "table", justify = "LEFT", pad = false })
    if editRow.capEcho ~= nil and editRow.cap ~= nil then
        call(editRow.capEcho, "SetPoint", "LEFT", editRow.cap, "RIGHT", themeSpace("sm", 4), 0)
        call(editRow.capEcho, "Hide")
    end

    -- Why the box's amount was not saved, under the grid: the warn mark and the words.
    detail.capHint = UI.TextBlock(block, { maxLines = 2, font = "small", color = "text.hi" })
    block:Add(detail.capHint, { measure = true })
    local hint = detail.capHint
    if hint ~= nil then
        -- The mark is a word-less badge in the warn state: the state's own glyph in
        -- its own hue, painted by the badge (and repainted on a colour-vision change).
        hint.glyph = UI.Badge(hint, { state = "warn", width = UI.BADGE_GLYPH_SLOT or 12,
            point = { "TOPLEFT", hint, "TOPLEFT", 0, 1 } })
        call(hint.glyph, "SetState", "warn")
        -- The mark stands only beside words: an empty block has no height, and so no
        -- rectangle in the game to hang it from.
        call(hint.glyph, "Hide")
        local fit = hint.Fit
        function hint:Fit()
            local height = fit(self)
            call(self.glyph, height > 0 and "Show" or "Hide")
            return height
        end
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
    local sourceRow = lineRow(block, 0)
    detail.capSourceRow = sourceRow
    block:Add(sourceRow, { measure = true })
    editRow.capSource = UI.Label(sourceRow, { font = "small", color = "text.low" })
    -- The echo's second place, on this line under the box: where the line's presses stand
    -- beside the box (own.standLinePresses), `capEcho` names this one.
    sourceRow.echo = UI.MoneyText(sourceRow, { mode = "table", justify = "LEFT", pad = false })
    call(sourceRow.echo, "Hide")
    editRow._echoBeside, editRow._echoUnder = editRow.capEcho, sourceRow.echo

    -- A WATCH ITEM'S OWN LINE (the Watch tab), under the max price it is watched against:
    -- why Watch does not take it, or that it would.
    local watchRow = detail._kind == "watch" and lineRow(block, 0) or nil
    detail.watchLineRow = watchRow
    if watchRow ~= nil then
        block:Add(watchRow, { measure = true })
        watchRow.hint = UI.Label(watchRow, { font = "small", color = "text.low", wrap = true,
            maxLines = 2 })
    end

    -- Above the figures: a variant with no price held is said first, and the any-variant
    -- floor stands under it.
    detail.noMarket = UI.TextBlock(block, { maxLines = 2, font = "small", color = "text.mid" })
    block:Add(detail.noMarket, { measure = true })

    -- THE MARKET LINE: the market value and the min buyout, each a one-row grid whose
    -- label column the layout holds as wide as the editor's (`own.layoutEditor`). Each
    -- figure's source and age (UI.SourceAgeChip) stands BESIDE it where both sentences
    -- fit, else UNDER it at the value column (own.layoutAges), so no age is cut. The chips
    -- are the PANE's children (they stand in either place; a region outside its parent's
    -- box is a layout fault), and each grid keeps the handle (`ageChip`). The rows follow
    -- at `xs`, so the two figures read as one block.
    for _, spec in ipairs(own.FIGURES) do
        local grid = UI.FieldRows(block, { density = "header" })
        detail[spec.grid] = grid
        block:Add(grid, { measure = true, gap = spec.gap })
        grid:AddRow(spec.id, { labelResolver = spec.label, kind = "money" })
        grid:ShowRow(spec.id, false)
        grid.ageChip = UI.SourceAgeChip(block, { figure = spec.figure, bare = BBB.FIRST_OPEN == true })
        call(grid.ageChip, "Hide")
        own.hoverAge(grid, spec)
        local ageRow = lineRow(block, 0)
        detail[spec.ageRow] = ageRow
        block:Add(ageRow, { measure = true, gap = "xs" })
        call(ageRow, "Hide")
    end
    -- The row under them carries how the line's max price compares. Its handles name
    -- the grids' own regions, so a frame walk and a test read the market line where it
    -- has always been read.
    local marketGrid, buyoutGrid = detail.marketGrid, detail.buyoutGrid
    local marketRow = lineRow(block, 0)
    detail.marketRow = marketRow
    -- Shown with no comparison it measures zero; anchored at no height all the same, so
    -- a row the paint showed always has a place (a paint the hand-off from Crafting runs
    -- before any comparison left it unplaced).
    marketRow._stackAnchorEmpty = true
    block:Add(marketRow, { measure = true })
    local marketField, buyoutField = marketGrid[field.market], buyoutGrid[field.buyout]
    marketRow.name = marketField and marketField.label
    marketRow.money = marketField and marketField.value
    marketRow.age = marketGrid.ageChip
    marketRow.buyName = buyoutField and buyoutField.label
    marketRow.buyMoney = buyoutField and buyoutField.value
    marketRow.buyAge = buyoutGrid.ageChip
    marketRow.ratio = UI.Label(marketRow, { font = "small", color = "text.mid" })
    call(marketRow.ratio, "SetPoint", "TOPLEFT", marketRow, "TOPLEFT", 0, -2)

    -- The line's presses: the two that save a market figure as its max price, then the
    -- line's own two on a row of their own at the right, apart from the figures.
    local press = detail._press or LAYOUT.PRESS_HEIGHT
    local pressRow = lineRow(block, press)
    detail.pressRow = pressRow
    block:Add(pressRow, { measure = true })
    pressRow.useMarket = UI.Button(pressRow, {
        kind = "secondary", width = 140, height = press,
        key = "SHOP_USE_MARKET", fallback = "Use market value",
        onClick = function() BBB:ShoppingFillCap(selected, "market") end,
    })
    fitPress(pressRow.useMarket, 100, 260)
    pressRow.useBuyout = UI.Button(pressRow, {
        kind = "secondary", width = 140, height = press,
        key = "SHOP_USE_BUYOUT", fallback = "Use min buyout",
        onClick = function() BBB:ShoppingFillCap(selected, "buyout") end,
    })
    fitPress(pressRow.useBuyout, 100, 260)
    -- The line's own two are built twice, on their row and on the edit lines, since a
    -- press stands inside its parent: `pressRow` names the pair in use, the other is down
    -- (own.standLinePresses).
    local function linePresses(parent)
        local pair = {}
        pair.resetBought = UI.Button(parent, {
            kind = "ghost", width = 120, height = press,
            key = "SHOP_RESET_BOUGHT", fallback = "Reset bought",
            onClick = function() BBB:ShoppingResetBought(selected) end,
        })
        fitPress(pair.resetBought, 90, 260)
        pair.remove = UI.Button(parent, {
            kind = "ghost", width = 140, height = press,
            key = "SHOP_REMOVE_LINE", fallback = "Remove from list",
            onClick = function() BBB:ShoppingRemoveLine(selected) end,
        })
        fitPress(pair.remove, 100, 260)
        return pair
    end
    pressRow._onRow, pressRow._onLines = linePresses(pressRow), linePresses(editRow)
    pressRow.resetBought, pressRow.remove = pressRow._onRow.resetBought, pressRow._onRow.remove
    call(pressRow._onLines.resetBought, "Hide")
    call(pressRow._onLines.remove, "Hide")

    return { editRow, detail.capHint, sourceRow, marketGrid, detail.marketAgeRow,
        buyoutGrid, detail.buyoutAgeRow, marketRow, detail.noMarket, pressRow, watchRow or false }
end

-- ── The list header: the picker, the add box, and the list's own presses ────

-- The list the header's own presses act on: the list showing, or under "All lists"
-- the selected line's.
function own.contextListId()
    local listId = own.filterListId(own.filter)
    if listId ~= nil then return listId end
    if own.filter == "all" then
        local row = taskByUid(selected)
        if isLocal(row) and own.scopeOf(row) == "shopping" then return row.listId end
    end
    return nil
end

-- ── The listing band's rows ─────────────────────────────────────────────────

local function setBandRows(detail, rows)
    detail._bandRows = rows
    local title = (rows > 0 and own.bandTitle() ~= nil) and LAYOUT.BAND_TITLE_HEIGHT or 0
    detail._bandTitleHeight = title
    detail.bandFrame._shopHeight = rows > 0
        and (title + LAYOUT.BAND_HEAD_HEIGHT + rows * LAYOUT.BAND_ROW_HEIGHT
            + LAYOUT.BAND_FOOT) or 0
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
    if entry.step then return entry.listings end
    local unit = unitOf(entry)
    if unit == nil or not searched() then return nil end
    local count = 0
    for _, other in ipairs(own.buyRows(snapshot.result)) do
        if unitOf(other) == unit then
            -- A modern item row of N is N auctions, each its own press.
            count = count + (other.perAuctionCopper ~= nil and (tonumber(other.count) or 1) or 1)
        end
    end
    return count
end

-- ── The paint ───────────────────────────────────────────────────────────────

-- Is there still a purchase for click two to pay? `BBB:AHBuyQuote()` answers nil only
-- once the lane DROPPED its record; an expired quote is a full table with `reason =
-- "quote_expired"`, excluded by name. `quote_unavailable` and `throttle_not_ready` are
-- purchases the client still holds.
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

-- Take a purchase affordance off the task unless it is mid-action: a PENDING press turns
-- an attempt into an outcome, a press showing a STOP is for the player to read, and a
-- press at stage TWO has cost a click for the quote the client holds.
local function releaseBuy(button)
    if type(button) ~= "table" then return false end
    if not busy(button) then call(button, "Disarm") end
    return true
end

-- ── The editor and the header, painted ──────────────────────────────────────

-- The line's own two presses, on the pair in use. While the line's own purchase waits on
-- the game, the presses that change or take the line away wait with it: its outcome books
-- onto this line.
function own.paintLinePresses(detail, task)
    local presses = detail.pressRow
    local waiting = watch ~= nil and watch.taskUid == task.taskUid
    local fixed = own.watchFixed(task.taskUid)
    for _, press in ipairs({ presses.resetBought, presses.remove }) do
        if type(press) == "table" and type(press.SetReason) == "function" then
            if waiting and task.scope == "watch" then
                press:SetReason("SHOP_WATCH_ITEM_WAITING",
                    "not while this item's purchase waits for the game.")
            elseif waiting then
                press:SetReason("SHOP_LINE_WAITING",
                    "not while this line's purchase waits for the game.")
            elseif fixed then
                press:SetReason("SHOP_WATCH_MARK_FIXED", "Stop Watch to change its list.")
            else
                press:SetReason(nil)
            end
        end
    end
    if (tonumber(task.progress and task.progress.qty) or 0) > 0 then
        call(presses.resetBought, "Refresh")
        call(presses.resetBought, "Show")
    end
    call(presses.remove, "Refresh")
    call(presses.remove, "Show")
end

-- The editor's ratio line is drawn only under this percent, as the Market's are
-- (UI/MarketFrames.lua F.PERCENT_CAP).
own.PERCENT_CAP = 100000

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
    -- The keyboard can stay in Quantity as the list advances to a different line.
    local qty = editRow.qty
    if qty and own.qtyDraftBox ~= qty then
        local wanted = tonumber(task.requestedQty) or 1
        if qty:GetValue() ~= wanted or call(qty.box, "GetContents") ~= tostring(wanted) then
            qty:SetValue(wanted, true)
        end
    end
    local box = editRow.cap
    local drafting = false
    if box ~= nil then
        -- An empty box says the line has no max price yet, rather than showing an
        -- example amount a player could read as a price — in full: the box grows to
        -- hold the words in this client's language ("aucun pour l'instant" needs 107
        -- of the 96 a 104-wide box leaves them).
        editRow._capHint = (detail._kind == "watch" or own.anyPrice(task)) and TEXT.anyPrice
            or TEXT.noCapPlaceholder
        setResolver(box.placeholder, editRow._capHint)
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
        elseif own.updatedClient() and own.capDraftBox == box
            and own.capDraftKey == task.taskUid and box:GetCopper() == nil
            and task.capCopper ~= nil then
            -- An emptied box still being typed in waits on Enter, which leaves the line with
            -- no max price (own.draftReason holds the press meanwhile).
            setResolver(detail.capHint, TEXT.capEmpty)
            setShown(detail.capHint, true)
        end
    end
    -- A typed quantity the line cannot hold, in the line's own words, while it is in the box.
    if own.qtyRefused ~= nil and own.qtyDraftKey == task.taskUid and not shownFlag(detail.capHint)
        and own.draftPending(task.taskUid) then
        setResolver(detail.capHint, TEXT.qtyRefused)
        setShown(detail.capHint, true)
    end

    -- THE MARKET LINE, for this one item and nothing else, through the quote the
    -- in-game menus may read. nil under the kill switch or with every window shut:
    -- then no figure, no sentence about one, and no press to save one.
    local quote, unheld = own.lineQuote(task)
    -- The same read answers Watch's far-below words on this paint (own.farBelow), keyed
    -- by the line: two variants of one item never share a figure.
    own.editorQuote, own.editorQuoteItem, own.editorQuotePaint = quote, task.taskUid, paintCount
    local shownFigure = false
    local market = detail.marketRow
    local presses = detail.pressRow
    setShown(presses, true)
    local buyoutField = detail.buyoutGrid and detail.buyoutGrid[own.FIELD.buyout]
    setResolver(buyoutField and buyoutField.label, TEXT.buyoutLabel)
    if unheld then
        -- No figure for this variant: said so, and the item's min buyout shown only as a
        -- floor labelled for any variant; no ratio or far-below word reads it.
        setResolver(detail.noMarket, TEXT.noVariantPrice)
        setShown(detail.noMarket, true)
        local floor = own.quote(task.itemId)
        local grid = detail.buyoutGrid
        if floor ~= nil and floor.buyout ~= nil and grid ~= nil then
            setResolver(buyoutField and buyoutField.label, TEXT.anyVariantBuyout)
            setShown(grid, true)
            grid:SetMoney(own.FIELD.buyout, floor.buyout)
            if grid.ageChip ~= nil then grid.ageChip:SetQuote(floor, nil) end
            grid:ShowRow(own.FIELD.buyout, true)
            setShown(market, true)
            shownFigure = true
        end
    elseif quote ~= nil then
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
                -- A watch item takes only a typed price: no press saves a market figure.
                if detail._kind ~= "watch" then
                    call(presses[spec.press], "Refresh")
                    call(presses[spec.press], "Show")
                end
                shownFigure = true
            end
        end
        setShown(market, shownFigure)
        -- Another player's figure alone is held but not one to save, so nothing claims
        -- the item has no price.
        if not shownFigure and not quote.peerLed and own.watchLineUnsearchable(detail, task) == nil then
            setResolver(detail.noMarket, TEXT.noMarket)
            setShown(detail.noMarket, true)
        end
        -- How the SAVED max price compares: said only while the box holds it.
        local cap, value = tonumber(task.capCopper), tonumber(quote.market)
        if not drafting and cap ~= nil and value ~= nil and value > 0 then
            local percent = math.floor(cap * 100 / value + 0.5)
            if percent < own.PERCENT_CAP then
                setResolver(market.ratio, function() return TEXT.capRatio(percent) end)
                call(market.ratio, "Show")
            end
        end
    end

    own.paintLinePresses(detail, task)
    own.paintWatchLine(detail, task)
    own.lockWatchEditor(detail, task)
    editRow._inStackPass = nil
    for _, spec in ipairs(own.FIGURES) do
        if detail[spec.grid] ~= nil then detail[spec.grid]._inStackPass = nil end
    end
    own.painting = false
    -- An item just added opens with the keyboard in its max price box, once.
    if own.focusCapFor ~= nil then
        local wanted = own.focusCapFor == task.taskUid and detail._kind == "watch"
        own.focusCapFor = nil
        if wanted and not call(box, "IsLocked") then call(box, "SetFocus") end
    end
    -- One the header's finder picked opens with the keyboard in its Quantity box, the figure
    -- selected so the first digit typed replaces it.
    if own.focusQtyFor ~= nil and detail._kind ~= "watch" then
        local wanted = own.focusQtyFor == task.taskUid
        own.focusQtyFor = nil
        local qtyBox = editRow.qty and editRow.qty.box
        if wanted and qtyBox ~= nil and not call(qtyBox, "IsLocked") then
            call(qtyBox, "SetFocus")
            call(qtyBox, "HighlightText")
        end
    end
    return shownFigure
end
-- The header: the picker's word, the add box, and whichever of the list's own rows
-- the moment calls for — naming a list, confirming a delete, the list's presses, or
-- the synced plan's copy press — with the last press's sentence under them.
function own.paintHeader(view)
    local header = view.header
    if type(header) ~= "table" then return end
    own.paintPicker(view)
    for _, name in ipairs({ "picker", "newList", "drop" }) do
        call(header[name], "Show")
    end
    call(header.newList, "Refresh")
    -- One New list on screen: the empty list's own press stands for it then.
    if own.emptyOffersNewList() or own.editing then call(header.newList, "Hide") end
    if not own.editing then call(header.nameBox, "Hide") end
    for _, name in ipairs({ "nameLabel", "save", "cancel", "rename", "delete",
        "deleteConfirm", "moveUp", "moveDown", "fillCaps", "copy", "confirm", "message" }) do
        call(header[name], "Hide")
    end
    clearBlock(header.confirm)
    clearBlock(header.message)

    local copyAway = false
    local editing = own.editing
    local contextId = own.contextListId()
    if editing ~= nil then
        if editing.text == nil then
            local list = editing.listId and own.listById(editing.listId) or nil
            editing.text = list and list.name or ""
        end
        if header.nameBox and header.nameBox:GetContents() ~= editing.text then
            header.nameBox:SetContents(editing.text)
        end
        call(header.nameLabel, "Show")
        call(header.nameBox, "Show")
        call(header.save, "Refresh")
        call(header.save, "Show")
        call(header.cancel, "Refresh")
        call(header.cancel, "Show")
    elseif own.confirmDelete and own.confirmDelete.view == view then
        local list = own.confirmDelete.list
        header.confirm:SetUntrusted(TEXT.deleteConfirm(list.name, #(list.lines or {})))
        call(header.confirm, "Show")
        call(header.deleteConfirm, "Refresh")
        call(header.deleteConfirm, "Show")
        call(header.cancel, "Refresh")
        call(header.cancel, "Show")
    elseif contextId ~= nil then
        local _, index = own.listById(contextId)
        local count = #own.lists()
        for _, name in ipairs({ "rename", "delete" }) do
            call(header[name], "SetReason", nil)
            call(header[name], "Refresh")
            call(header[name], "Show")
        end
        -- On Retail and WoW Forever every press of the row stands in its place, greyed
        -- where it does not apply, so the row never reflows (own.layoutHeader).
        local steady = own.steadyHeader(view)
        call(header.moveUp, "SetReason", nil)
        call(header.moveDown, "SetReason", nil)
        if index ~= nil and index > 1 then
            call(header.moveUp, "Refresh")
            call(header.moveUp, "Show")
        elseif steady then
            call(header.moveUp, "SetReason", "SHOP_LIST_AT_TOP", "Already the first list.")
            call(header.moveUp, "Refresh")
            call(header.moveUp, "Show")
        end
        if index ~= nil and index < count then
            call(header.moveDown, "Refresh")
            call(header.moveDown, "Show")
        elseif steady then
            call(header.moveDown, "SetReason", "SHOP_LIST_AT_BOTTOM", "Already the last list.")
            call(header.moveDown, "Refresh")
            call(header.moveDown, "Show")
        end
        -- Drawn with Rename and Delete, greyed while no line lacks a max price, so the
        -- header never moves with a fill.
        if own.fillListClient() and own.fillPress(view) ~= nil then
            own.fillHint()
            if own.caplessLines(contextId, true)[1] == nil then
                call(header.fillCaps, "SetReason", "SHOP_FILL_NONE", "Every line has a max price.")
            else
                call(header.fillCaps, "SetReason", nil)
            end
            call(header.fillCaps, "Refresh")
            call(header.fillCaps, "Show")
        end
    elseif own.filter == "synced"
        or (own.filter == "all" and (taskByUid(selected) or {}).source == "plan") then
        call(header.copy, "Refresh")
        -- Greyed away from the house, where the copy could only refuse: the synced
        -- tasks' items are read through the plan choke, open only at the house. Unpaced:
        -- a paint searches nothing, so it must not arm a wait on the client's gate.
        local _, why = ask("AHReady", "buy", true)
        if why == "ah_closed" then
            call(header.copy, "SetReason", "SHOP_LIST_COPY_AT_HOUSE",
                "Open the auction house to copy these lists.")
            -- Said under the press as well: with nothing selected no bar says it.
            copyAway = true
        else
            call(header.copy, "SetReason", nil)
        end
        call(header.copy, "Show")
    elseif own.steadyHeader(view) then
        -- No list to act on: the row's presses stand greyed in their places.
        for _, name in ipairs({ "rename", "delete", "moveUp", "moveDown" }) do
            call(header[name], "SetReason", "SHOP_LIST_PICK_FIRST", "Pick a list or a line first.")
            call(header[name], "Refresh")
            call(header[name], "Show")
        end
        if own.fillListClient() and own.fillPress(view) ~= nil then
            call(header.fillCaps, "SetReason", "SHOP_LIST_PICK_FIRST", "Pick a list or a line first.")
            call(header.fillCaps, "Refresh")
            call(header.fillCaps, "Show")
        end
    end
    local finder = header.finder
    if own.message ~= nil then
        header.message:SetUntrusted(own.message.text)
        call(header.message, "Show")
    elseif copyAway then
        setResolver(header.message, TEXT.copyNeedsHouse)
        call(header.message, "Show")
    elseif finder ~= nil and finder:State() == "results" then
        -- The finder's own line while its rows show, as on the Watch tab.
        local words = (finder:Loading() and own.WATCH_FIND_WORDS.loading)
            or (finder:Capped() and own.WATCH_FIND_WORDS.capped) or nil
        if words ~= nil then
            setResolver(header.message, words)
            call(header.message, "Show")
        end
    end
end

-- Whether `view`'s header holds one height for the visit: on Retail and WoW Forever, in the
-- wide layouts (the auction house's pane, the window); the companion's compact header gives
-- its rows up on a short pane instead (ShoppingFrames.lua layoutView).
function own.steadyHeader(view)
    return own.updatedClient() and type(view) == "table" and view.mode ~= "compact"
end

-- Whether the list's empty view offers New list itself: no list of the player's own,
-- none being named, and nothing on the list the player is looking at.
function own.emptyOffersNewList()
    return #own.lists() == 0 and own.editing == nil and #viewRows() == 0
end

-- The other lists the same item is on, as one clause, or nil: the same item on a
-- synced list and on one of the player's own is two rows with two caps and two
-- counts, never summed, and the player is told so rather than left to find it.
function own.alsoOn(task, itemId)
    if itemId == nil or task.scope == "watch" then return nil end
    local names, seen = {}, {}
    for _, other in ipairs(scopedTasks()) do
        -- Watch's own list is never named as another list.
        if other ~= task and other.listKey ~= task.listKey and other.scope ~= "watch" then
            local otherItem = isLocal(other) and other.itemId or itemIdFor(other.taskUid)
            -- Two versions of one item are two items.
            if otherItem == itemId and other.suffix == task.suffix then
                local name = isLocal(other) and other.listName or TEXT.syncedLists()
                if not seen[name] then
                    seen[name] = true
                    names[#names + 1] = name
                end
            end
        end
    end
    if #names == 0 then return nil end
    -- One other list by name and a count for the rest; the names go to the hover.
    if #names == 1 then return TEXT.alsoOn(names[1]), names end
    return TEXT.alsoOnMore(names[1], #names - 1), names
end

local function paintIdentity(detail, task, action, itemId)
    setShown(detail.item, true)
    -- A variant line over a reading of its own: the hover is the listing's own link.
    local listing = task.suffix ~= nil and task.taskUid == selected and BBB:ShoppingListing()
        or nil
    bindItem(detail.item, itemId, task.title, task.suffix,
        type(listing) == "table" and listing.itemLink or nil)
    -- The list name is website-authored text off disk — or the player's own — so it
    -- takes the untrusted path, the boundary every file-borne string crosses before
    -- it reaches a FontString.
    -- A synced task says it in the website's own words for it, which its row no longer
    -- carries now that the row names the item.
    local listText
    if detail._kind == "watch" then
        -- The Watch tab is its one list: neither its name nor the other lists are said.
        listText = nil
    elseif isLocal(task) then
        listText = TEXT.onList(task.listName)
    elseif type(task.title) == "string" and task.title ~= "" then
        listText = task.title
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
    -- The figures go on `own.figures` and the hoisted resolvers read them: every mount
    -- paints the one selected task, and a paint allocates no resolver.
    local figures = own.figures
    figures.wanted, figures.done = requestedOf(task), doneOf(task)
    setResolver(detail.quantity, own.FIGURE_TEXT.quantity)
    figures.remaining = BBB:ShoppingRemaining(task)
    if figures.remaining ~= nil then
        setResolver(detail.remaining, own.FIGURE_TEXT.remaining)
    end
    -- The player's own bags and bank, read at paint time: display, and NEVER an
    -- automatic reduction — the server owns `requestedQty`.
    -- None in the bags says nothing: "0 in your bags and bank" beside a bought count reads
    -- as a second, contradicting progress figure.
    figures.stock = stockCount(task)
    figures.coming = task.suffix == nil and tonumber(ask("BoughtComing", itemId)) or 0
    if (figures.stock ~= nil and figures.stock > 0) or figures.coming > 0 then
        setResolver(detail.stock, own.FIGURE_TEXT.stock)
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
    -- A task bought in full wants nothing more: neither press has anything to close.
    if own.boughtOut(task) then return end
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

-- THE ROWS THE BAND DRAWS: the reading's own, except while a commodity purchase stands
-- for the task. A commodity row is a price TIER (count and total at that price), not
-- what "Complete purchase" pays, so then the band is that purchase alone: its quantity,
-- average each and total (the server's quote once answered, the lane's estimate before;
-- the quote line says which). A press that buys whole has no such second press to read for.
function own.bandEntries()
    local band = BBB:ShoppingListingBand()
    local first = band[1]
    if first ~= nil and isCommodityRow(first) then
        local purchase = own.purchaseEntry()
        if purchase ~= nil then return { purchase } end
    end
    return own.ladderSteps() or band
end

-- The commodity purchase standing for the selected task, as one band row, or nil.
function own.purchaseEntry()
    local quote = ask("AHBuyQuote")
    local task = taskByUid(selected)
    if type(quote) ~= "table" or task == nil or quote.taskUid ~= task.taskUid
        or quote.taskRevision ~= task.revision or quote.reason == "quote_expired"
        or own.buyingWhole(quote) then
        return nil
    end
    local quantity = tonumber(quote.quantity)
    local total = (quote.totalSource == "quote" and tonumber(quote.totalCopper))
        or tonumber(quote.estimateCopper) or tonumber(quote.agreedCopper)
    if quantity == nil or quantity <= 0 or total == nil then return nil end
    return { count = quantity, buyoutCopper = total, commodity = true, purchase = true }
end

-- ── The ladder (Retail and WoW Forever) ─────────────────────────────────────
--
-- On a line of the player's own Shopping list read at the modern house, the band draws the
-- reading's price steps (PriceSteps.lua): every unit the answer read at each price, the
-- player's own and a bait run marked, and each step a pick that sets the line's max price
-- under BBB.PriceStepBuyCap. The current task's own answer, bounded as the band is.

-- What a pick is held against where the line has no max price the player typed: check 8c's
-- figure (the item's held figure, else the cheapest unit another seller lists that the lane
-- would buy), its multiple, and whether it is the held figure.
function own.stepRef(task, steps)
    local held = own.heldFigureFor(task.taskUid, task.itemId)
    local ref = type(held) == "table" and tonumber(held.copper) or nil
    local fromHeld = ref ~= nil
    if ref == nil then
        for _, step in ipairs(steps) do
            if not step.held and (step.units or 0) > (step.own or 0) then
                ref = step.unit
                break
            end
        end
    end
    return ref, math.max(1, math.floor(tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3)), fromHeld
end

-- A step's mark, the most telling first, its word and its ink.
own.STEP_MARKS = {
    bait = function() return label("SHOP_STEP_BAIT", "Bait") end,
    yours = function() return label("SHOP_STEP_YOURS", "Yours") end,
    over = function() return label("SHOP_STEP_OVER", "Over max") end,
    held = function() return label("SHOP_STEP_HELD", "Held") end,
}
own.STEP_INK = { bait = "tip.reason", yours = "accent", over = "text.low", held = "text.low" }

function own.stepMark(step)
    if type(step) ~= "table" then return nil end
    if step.bait then return "bait" end
    if (tonumber(step.own) or 0) > 0 then return "yours" end
    if step.held then return "held" end
    if step.why == "over_max" then return "over" end
    return nil
end

function TEXT.stepPick(copper)
    return BBB.FormatLabel("SHOP_STEP_PICK", "Buy up to %s each.", moneyText(copper) or "")
end

function TEXT.stepOver()
    return label("SHOP_STEP_OVER_TIP", "Over your max price; type a higher one to buy here.")
end

function TEXT.stepFar(multiple, fromHeld)
    if fromHeld then
        return BBB.FormatLabel("SHOP_STEP_FAR_HELD",
            "Over %d times your in-game price; type it as your max price to buy here.", multiple)
    end
    return BBB.FormatLabel("SHOP_STEP_FAR_LISTED",
        "Over %d times the cheapest listed; type it as your max price to buy here.", multiple)
end

function TEXT.stepNothing()
    return label("SHOP_STEP_NOTHING", "Nothing here to buy.")
end

function TEXT.stepBaitTip()
    return label("SHOP_STEP_BAIT_TIP", "A few units far under the next price.")
end

function TEXT.stepYoursTip(count)
    return BBB.FormatLabel("SHOP_STEP_YOURS_TIP", "%d of them are yours.", count)
end

function TEXT.lineWaiting()
    return label("SHOP_LINE_WAITING", "not while this line's purchase waits for the game.")
end

-- Why a step's press takes no click, as the press's reason (a key and its resolver), or nil
-- where it picks.
function own.stepWhy(step)
    if type(step) ~= "table" then return nil end
    if step.pick ~= nil then
        if own.purchaseAfoot() then return { "SHOP_LINE_WAITING", TEXT.lineWaiting } end
        return nil
    end
    local why = step.why
    if why == "over_max" then return { "SHOP_STEP_OVER_TIP", TEXT.stepOver } end
    if why == "far_over" then
        return { "SHOP_STEP_FAR_HELD", function()
            return TEXT.stepFar(step.multiple or 3, step.fromHeld)
        end }
    end
    if why == "held" then return { "SHOP_BUY_HELD_TIER", TEXT.idle.heldTier } end
    return { "SHOP_STEP_NOTHING", TEXT.stepNothing }
end

-- A step's hover beside its press's reason: what a pick sets, and what its mark means.
function own.stepHint(step)
    if type(step) ~= "table" then return nil end
    local lines = {}
    if step.pick ~= nil and own.stepWhy(step) == nil then lines[#lines + 1] = TEXT.stepPick(step.pick) end
    if step.bait then lines[#lines + 1] = TEXT.stepBaitTip() end
    if (tonumber(step.own) or 0) > 0 then lines[#lines + 1] = TEXT.stepYoursTip(step.own) end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

-- A step's press, clicked: the pick (BBB:ShoppingPickStep); one refused repaints the row.
function own.pickPressed(hit)
    local step = type(hit) == "table" and hit._step or nil
    if type(step) ~= "table" then return end
    if not BBB:ShoppingPickStep(step.unit) then BBB:ShoppingRefresh() end
end

-- The ladder's steps for the band, each shaped as a band row (`count`, `buyoutCopper`) and
-- carrying its pick (`pick`, the max price it sets, else `why` not), or nil where the band
-- draws its listings.
function own.ladderSteps()
    if not searched() or type(BBB.PriceStepBuyCap) ~= "function" then return nil end
    local task = taskByUid(selected)
    -- A line bought in full has nothing a pick could buy: its band says so as before.
    if not isLocal(task) or not own.keepsReadings(task) or own.boughtOut(task) then return nil end
    -- One reading of the steps a paint: the layout asks again for the same rows.
    local kept = own.ladderMemo
    if kept ~= nil and kept.result == snapshot.result and kept.paint == paintCount
        and kept.revision == task.revision and kept.cap == task.capCopper
        and kept.basis == task.capBasis then
        return kept.steps
    end
    local steps = ask("PriceStepsOf", snapshot.result, UI.SHOPPING_LISTING_ROWS)
    if type(steps) ~= "table" or #steps == 0 then steps = nil end
    if steps ~= nil then
        local ref, multiple, fromHeld = own.stepRef(task, steps)
        local exact = tonumber(BBB.MAX_EXACT_PRODUCT) or 2 ^ 53
        for _, step in ipairs(steps) do
            if step.units > exact / step.unit then
                steps = nil
                break
            end
            step.count, step.buyoutCopper, step.step = step.units, step.unit * step.units, true
            local ok, pick, why = pcall(BBB.PriceStepBuyCap, step, task, ref, multiple)
            step.pick = ok and pick or nil
            step.why = ok and why or "unreadable"
            step.ref, step.multiple, step.fromHeld = ref, multiple, fromHeld
        end
    end
    own.ladderMemo = { result = snapshot.result, paint = paintCount, revision = task.revision,
        cap = task.capCopper, basis = task.capBasis, steps = steps }
    return steps
end

--- A step of the selected line's ladder picked to buy (Retail and WoW Forever): the line's max
--- price becomes that step's price, where BBB.PriceStepBuyCap allows it against the line as it
--- stands now, and the reading on screen is ranked again under it (no search). Answers true, or
--- nil and the word: `no_ladder`, `step_gone`, `purchase_waits`, or the rule's own.
function BBB:ShoppingPickStep(unitCopper)
    local unit = tonumber(unitCopper)
    local task = taskByUid(selected)
    if unit == nil or task == nil then return nil, "no_ladder" end
    -- The rule is judged afresh at the click, against the line and its figure as they stand.
    own.ladderMemo = nil
    local steps = own.ladderSteps()
    if steps == nil then return nil, "no_ladder" end
    -- A purchase of the line on its way: its outcome books onto the line as it was.
    if own.purchaseAfoot() or own.pendingNow(task.taskUid) then return nil, "purchase_waits" end
    local found = nil
    for _, step in ipairs(steps) do
        if step.unit == unit then found = step end
    end
    if found == nil then return nil, "step_gone" end
    if found.pick == nil then return nil, found.why end
    if task.capCopper == found.pick and (task.capBasis or "manual") == "manual" then return true end
    -- The max price box lets go of the keyboard first, its draft with it: the pick is the
    -- figure the player chose last.
    own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused = nil, nil, nil, nil
    for _, view in ipairs(views) do
        local editRow = type(view.detail) == "table" and view.detail.editRow or nil
        if editRow ~= nil then
            local was = own.painting
            own.painting = true
            call(editRow.cap, "ClearFocus")
            own.painting = was
        end
    end
    return BBB:ShoppingSetLineCap(task.taskUid, found.pick, "manual")
end

-- The band's caption: what its rows are and when the house was read, the figures Buy
-- next commits from. Nil over a standing purchase, which the quote line names.
function own.bandTitle()
    local first = own.bandEntries()[1]
    if first == nil or first.purchase then return nil end
    local at, now = snapshot and tonumber(snapshot.at), frameNow()
    if at == nil or now == nil then return nil end
    local seconds = math.max(0, now - at)
    -- Seconds under a minute: "just now" beside a press gone out of date says the opposite
    -- of the bar. On Retail and WoW Forever the press holds the reading for its window
    -- (own.buyWindow), and the age turns over on screen as the minutes pass.
    if own.updatedClient() then own.armReadAgeTick(snapshot, 60 - (seconds % 60)) end
    local age
    if seconds >= 10 and seconds < 60 then
        local span = BBB.DurationUnitText("second", math.floor(seconds))
        age = span and BBB.FormatLabel("UI_AGE_AGO", "%s ago", span)
    else
        age = BBB.AgeAgoText(seconds)
    end
    if type(age) ~= "string" then return nil end
    -- The ladder draws the steps past the max price too.
    if own.anyPrice(taskByUid(selected)) or first.step then
        return BBB.FormatLabel("SHOP_BAND_TITLE_ANY", "Listings · read %s", age)
    end
    return BBB.FormatLabel("SHOP_BAND_TITLE",
        "Listings at or under your max price · read %s", age)
end

-- What a reading with nothing to arm found: a whole listing with no row of the item says
-- nothing is listed, one with rows only over the max price the list's own word for that;
-- any other reading its adapter's sentence. Retail and WoW Forever only (BBB.FIRST_OPEN):
-- the Classic manifests keep the adapter's sentence and no age.
function own.readingWords(result, task)
    if BBB.FIRST_OPEN == true and type(result) == "table" and result.soldOut == true
        and (tonumber(result.bidOnlyCount) or 0) == 0 then
        if (tonumber(result.matched) or 0) == 0 or own.anyPrice(task) then
            return COLS.status.none_listed()
        end
        return COLS.status.none_at_cap()
    end
    return ask("AHSearchOutcomeText", result) or ask("AHSearchCoverageText", result)
end

-- `said` with when the house was read, and a repaint armed for when that age next
-- changes, so a press that found nothing still reads as a search that happened.
function own.withReadAge(said)
    if BBB.FIRST_OPEN ~= true or type(said) ~= "string" or said == "" then return said end
    local reading = snapshot
    local at, now = reading and tonumber(reading.at), frameNow()
    if at == nil or now == nil then return said end
    local seconds = math.max(0, now - at)
    local age = BBB.AgeAgoText(seconds)
    if type(age) ~= "string" then return said end
    own.armReadAgeTick(reading, 60 - (seconds % 60))
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", said,
        BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age))
end

-- One wake per reading, at the minute its age turns over; it repaints only while that
-- reading is still the pane's and a mount is on screen (a mount's show repaints anyway).
function own.armReadAgeTick(reading, seconds)
    if own.readAgeTick == reading then return end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    own.readAgeTick = reading
    pcall(timer.After, seconds + 0.05, function()
        if own.readAgeTick ~= reading then return end
        own.readAgeTick = nil
        if snapshot ~= reading then return end
        for _, view in ipairs(views) do
            if viewIsVisible(view) then return scheduleRefresh() end
        end
    end)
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

-- The pause over the sweep's hold, made the first time a bar shows the hold (the bar's
-- other presses are ShoppingFrames.lua's, built with the pane). It takes Search this
-- item's place, which the hold refuses, so a click acts only once the press has stood
-- UI.CONFIRM_SETTLE_SECONDS: the second click of a double-click on Search pauses nothing.
function own.pausePress(detail)
    if detail.pause == nil and type(UI.SweepHold) == "table" then
        local bar = detail.bar
        local slots = type(bar) == "table" and type(bar.slots) == "table" and bar.slots or {}
        detail.pause = UI.SweepHold.press(slots.secondary or bar, function()
            local shown, now = detail.pauseShownAt, frameNow()
            return shown == nil or now == nil
                or (now - shown) >= (UI.CONFIRM_SETTLE_SECONDS or 0.4)
        end, scheduleRefresh) or false
    end
    return detail.pause or nil
end

-- The bar over the sweep's hold, where the pane's next step is a search: the sweep's own
-- title and line, never the game's wait, and the pause in the search's place. Answers
-- whether the hold is what the bar says.
function own.paintHold(detail, bar)
    local hold = own.sweepHold()
    if hold == nil then return false end
    local pause = UI.SweepHold.offer(own.pausePress(detail))
    if pause ~= nil and bar:Secondary() ~= pause then detail.pauseShownAt = frameNow() end
    setSecondary(bar, pause)
    setTertiary(bar)
    if pause ~= nil then call(pause, "Refresh") end
    bar:SetState("pending", { titleResolver = UI.SweepHold.title,
        becauseResolver = UI.SweepHold.line })
    UI.SweepHold.watch(own.sweepWatch, scheduleRefresh)
    return true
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
-- The identity line's and the quote line's words, each resolver hoisted once and
-- reading the figures the last paint stored (`own.figures`).
own.figures = {}
own.FIGURE_TEXT = {
    quantity = function() return TEXT.quantity(own.figures.done, own.figures.wanted) end,
    remaining = function() return TEXT.remaining(own.figures.remaining) end,
    stock = function() return TEXT.stockLine(own.figures.stock, own.figures.coming) end,
    quoteServer = function()
        local f = own.figures
        return TEXT.quoteServer(f.quoteQuantity, f.quoteTotal, f.quoteSeconds)
    end,
    quoteEstimate = function()
        return TEXT.quoteEstimate(own.figures.quoteQuantity, own.figures.quoteEstimate)
    end,
    quoteRanOut = function()
        return TEXT.quoteRanOut(own.figures.quoteQuantity, own.figures.quoteTotal)
    end,
}
-- What the quote line last put on screen, one table rewritten in place (`quoteShown`
-- points at it while a server figure stands).
own.shownQuote = {}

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
    if own.buyingWhole(quote) then
        quoteShown = nil
        return nil
    end
    local quantity = tonumber(quote.quantity) or 0
    local total = tonumber(quote.totalCopper)
    local figures = own.figures
    figures.quoteQuantity = quantity
    -- A quote that ran out is no purchase click two could pay, so nothing of it reaches
    -- click two; the bar still shows its total, and the line names whose figure that is
    -- and that it ran out, never "0 s left" beside the press gone back to one.
    if quote.reason == "quote_expired" then
        quoteShown = nil
        if total == nil or quote.totalSource ~= "quote" then return nil end
        figures.quoteTotal = total
        detail.quoteLine:SetResolver(own.FIGURE_TEXT.quoteRanOut)
        setShown(detail.quoteLine, true)
        return nil
    end
    if total ~= nil and quote.totalSource == "quote" then
        local seconds = tonumber(quote.expiresIn)
        if seconds ~= nil then seconds = math.max(0, math.floor(seconds)) end
        figures.quoteTotal, figures.quoteSeconds = total, seconds
        detail.quoteLine:SetResolver(own.FIGURE_TEXT.quoteServer)
        -- ONLY WHAT IS ON SCREEN reaches click two, and only the SERVER's figure.
        local shown = own.shownQuote
        shown.taskUid, shown.quantity, shown.totalCopper = quote.taskUid, quantity, total
        quoteShown = shown
        if seconds ~= nil and seconds > 0 then armQuoteTick() end
    else
        figures.quoteEstimate = tonumber(quote.estimateCopper) or tonumber(quote.agreedCopper)
        detail.quoteLine:SetResolver(own.FIGURE_TEXT.quoteEstimate)
        quoteShown = nil
    end
    setShown(detail.quoteLine, true)
    return quote
end

own.paintQuote = paintQuote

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

-- Arm the lane's own purchase affordance and ANSWER THE CONTROL NOW IN THE PRIMARY SLOT
-- (nil where nothing is). A press in flight or showing a stop is NEVER re-armed: a
-- `SetContext` on a PENDING press would void the purchase's observation window and put
-- "Buy next" one click from a second purchase.
local function armBuy(detail, task, view)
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
        -- When an arm handed on by the last click was first shown (own.settleFor).
        shownAt = own.settleFor(task.taskUid, row),
        -- The player's own pick of this line ends the wait the last click opened, and stands
        -- the dwell all the same (UI/Confirm.lua `ctx.playerPick`).
        playerPick = (own.playerPicked ~= nil and own.playerPicked == task.taskUid) or nil,
        -- Watch's listing stands its own dwell from its first paint (UI/Confirm.lua).
        watchDwell = own.watchDwellFor(task),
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
            -- Where "Reduce remaining" lowered the remaining the pane shows, the purchase
            -- is bounded by it (AHBuy.lua's `shownRemaining`).
            shownRemaining = own.stockBound(task),
        }),
    }
    -- A stackable of the player's own list is bought as the fill this pane shows, and the
    -- press carries it: the lane holds the purchase to its quantity, its total and its dearest
    -- unit. Where a recent price says no unit is dear the one press buys it (own.pressTerms).
    -- One auction of an item is one press whatever it costs, and says the same of its price.
    local each = tonumber(row.perAuctionCopper)
    if (commodity or each ~= nil) and isLocal(task) and task.scope ~= "watch"
        and own.updatedClient() then
        local limit, yard = nil, nil
        if own.dearLimit ~= nil then limit, yard = own.dearLimit(task) end
        local fill = not commodity and { quantity = 1, totalCopper = each,
            marginalUnitCopper = each, cheapestUnitCopper = each }
            or ask("AHBuyFill", { taskUid = task.taskUid, row = row,
                shownRemaining = ctx.request.shownRemaining, limitCopper = limit })
        if type(fill) == "table" then
            local whole, asks
            whole, ctx.clause, ctx.clauseTone, asks = own.pressTerms(task, fill, limit, yard)
            if commodity then
                ctx.request.shownFill, ctx.request.limitCopper = fill, limit
                ctx.request.onePress, ctx.asks = whole, asks
            end
        end
    end
    own.offerTry(armed)
    -- A press the game's gate holds is drawn not ready before it is armed, so the arm never
    -- offers it for an instant inside the repaint (own.holdBuy decides the rest).
    if view ~= nil and own.updatedClient() and (ask("AHBuyGateOpen") == false
        or (view.kind == "watch" and own.watchDwellLeft(ctx) > 0)) then
        call(armed, "SetNotReady", true)
    end
    pcall(armed.SetContext, armed, ctx)
    if call(armed, "Phase") == "armed" then own.staleTick(ctx.asOf) end
    -- A quote can outlive the stage that opened it, so the line is painted from the
    -- lane's own answer on every paint.
    paintQuote(detail, task)
    return armed
end

-- The bar's context line: the numbers of the action the primary will take, and
-- nothing else (spec 2026-09-22 section 2.4; the section 4.2 fence).
local function paintContext(bar, itemId, count, unit, total, task, row, note, tone)
    if type(bar) ~= "table" or type(bar.SetContext) ~= "function" then return end
    local ctx = { item = itemId, noteResolver = note, noteTone = tone }
    -- A line's version: its full name with the tail kept, and the listing's own link where
    -- a reading stands, else the version's built one.
    local suffix = type(task) == "table" and tonumber(task.suffix) or nil
    if itemId ~= nil and suffix ~= nil and suffix > 0 then
        local name, _, tail = ask("ItemVersionName", itemId, suffix)
        if type(name) == "string" and name ~= "" then
            ctx.itemName, ctx.itemTail = name, tail
            ctx.itemQuality = own.itemQuality(itemId)
            ctx.itemLink = type(row) == "table" and type(row.itemLink) == "string"
                and row.itemLink or ask("ItemVersionString", itemId, suffix)
        end
    end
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

-- A refusal the bar keeps saying after its press re-armed.
local function paintNoticeOn(view, task)
    local bar = view.detail.bar
    -- A purchase the lane is observing says how long the game has to answer: the
    -- press stays greyed that long, and a wait with no bound reads as a hang.
    if type(bar) == "table" and task ~= nil and watch ~= nil and watch.taskUid == task.taskUid
        and call(bar:Primary(), "Phase") == "pending" then
        if view.kind ~= "watch" and own.quietWait() ~= nil then
            own.namePurchaseWait(bar)
            return true
        end
        local seconds = math.floor(observeSeconds())
        bar:SetState("pending", { becauseResolver = function()
            return TEXT.buyPending(seconds)
        end })
        return true
    end
    if notice == nil or task == nil or notice.taskUid ~= task.taskUid then return false end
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
    -- A failure the lane booked afterwards, its completion heard late: the purchase it
    -- confirmed, from the same outcome record.
    if notice.kind == "failure" and notice.attemptKey ~= nil then
        local outcome = ask("AHBuyOutcome")
        if type(outcome) == "table" and outcome.attemptKey == notice.attemptKey
            and outcome.outcome == "confirmed" then
            notice = { taskUid = notice.taskUid, kind = "confirmed",
                count = tonumber(outcome.count), total = tonumber(outcome.totalCopper),
                quoted = tonumber(outcome.quotedCopper) }
        end
    end
    -- Three kinds, each in the lane's own vocabulary: a purchase it confirmed, one
    -- the house did not complete, and a press it refused before any money moved.
    local kind, code = notice.kind, notice.code
    local state, text
    if kind == "confirmed" then
        state, text = "done", ask("AHBuyOutcomeText", "confirmed")
        -- What the purchase bought and paid, off the lane's own outcome record.
        -- A line naming a version names the one it bought.
        local bought = own.versionName(itemIdFor(task.taskUid), task.suffix)
        if notice.count ~= nil and notice.total ~= nil and notice.quoted ~= nil then
            -- The house charged other than it quoted: what left the purse, then the quote.
            text = TEXT.boughtCharged(notice.count, bought, notice.total, notice.quoted)
        elseif notice.count ~= nil and notice.total ~= nil then
            text = TEXT.bought(notice.count, bought, notice.total)
        end
    elseif kind == "ended" then
        state = "disarmed"
    elseif kind == "failure" then
        state = code == "protection_refused" and "refused" or "disarmed"
        text = ask("AHBuyFailureText", code, notice.clientError)
    else
        state, text = "disarmed", ask("AHBuyRefusalText", code)
    end
    text = type(text) == "string" and text or ""
    -- Where the walk found no line left, the bar says how the list ended (own.lapEnd) and nothing
    -- beside it, with a tick only where every line is bought. A purchase charged other than it was
    -- quoted is said instead, as nothing else on the page says it.
    local short, ends = notice.short, nil
    if notice.quoted == nil then
        ends = notice.everyLine and TEXT.everyLineBought or notice.merchants and TEXT.merchantRest
            or short ~= nil and function() return TEXT.linesShort(short) end or nil
    end
    local left = ends ~= nil and not notice.everyLine
    if ends ~= nil then text = "" end
    if left then state = "disarmed" end
    -- A purchase the house did not complete wears the bar's refusal register.
    bar:SetState(state, { becauseResolver = function() return text end,
        failed = kind == "failure" or nil, titleResolver = ends,
        tone = left and "info" or nil })
    return true
end

-- The bar in state (d): no purchase press, the attempt's own facts on the context line,
-- the lane's sentence under the not-confirmed title. Another character's attempt gets no
-- "I checked" press: only that character can check its bags and mail (and its buyer
-- invoice still has to confirm the row); the sentence names whose it is.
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
        paintContext(bar, itemId, tonumber(shown.count), nil, tonumber(shown.buyoutCopper),
            taskByUid(selected))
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
            or label("AH_BUY_UNCONFIRMED", "the purchase could not be confirmed; if it went"
                .. " through, it waits in your mail: check it before trying again")
    end })
    setShown(detail.tryRow, true)
    call(detail.tryAgain, "Refresh")
    call(detail.tryAgain, "Show")
end

-- THE LATCH FOLLOWS THE LANE: an `unknown` press latched its task review-only, and the
-- lane is what observes the outcome (a buyer-invoice match, the "I checked" press, or its
-- own settle). Past state (d) the lane holds no unsettled attempt for the task here, so a
-- latch still standing is released; an attempt still observed keeps it.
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
-- still names a state it left (stale, review, completing) is kept off the bar instead
-- (`Disarm` keeps its caption).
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

-- NOTHING TO BUY, SO NOTHING TO ENABLE: on the guided house the primary is the guided
-- row, whose "Enable Buy next" buys nothing; with no max price, a closed house or nothing
-- at the max price it greys with Search's reason, and the next paint with a row to buy
-- offers it again. Greyed rather than taken down, so the bar's row does not re-lay.
function own.standDownTry(primary, reasonKey, reasonFallback)
    if type(primary) ~= "table" or type(primary.SetReason) == "function" then return end
    local try = primary.tryMechanism
    if type(try) ~= "table" then return end
    call(try.press, "SetReason", reasonKey, reasonFallback)
end

-- A line nobody searched yet: its greyed press's reason, the one place the pane says so.
own.NOT_SEARCHED = { key = "SHOP_NOT_SEARCHED", fallback = "Not searched yet." }

-- A line read by itself that a merchant sells for less (own.merchantOf): its greyed press's reason.
own.MERCHANT_SELLS = { "SHOP_BUY_MERCHANT", "A merchant sells it for less." }

-- A plan row whose remaining "Reduce remaining" took to none: its greyed Buy next's reason.
own.STOCK_COVERS = { "SHOP_BUY_STOCK_COVERS", "You already have enough." }

-- The greyed press's hover under a stop that took the reading with it, from its own reason.
function own.goneReason(current)
    if type(current) == "table" and current.rereading then
        return "AH_POST_DEFER_PRICE_STALE", "re-checking the price"
    end
    if type(current) == "table" and current.reason == "quantity_changed" then
        return "AH_BUY_QUANTITY_CHANGED",
            "the quantity changed, so the purchase was cancelled; start it again"
    end
    return "AH_BUY_LISTING_MOVED", "that listing changed while you were reading it; search again"
end

-- The try press's words over the game's refusal of Buy next: the guided row shows it
-- greyed with them (UI.TryMechanismRow) until the visit ends.
own.TRY_REFUSED = { key = "SHOP_TRY_REFUSED", fallback = "The game refused Buy next on this"
    .. " visit; buy in the auction house's own window." }

-- The try press offered again, where there is something to buy. Not once the game has
-- refused the addon's Buy next this visit: the same press would only meet the same
-- refusal, so it stays greyed, saying so, until the auction house closes (the refusal's
-- one record, UI.MechanismRefused, which this file lets go of then).
function own.offerTry(primary)
    if type(primary) ~= "table" or type(primary.SetReason) == "function" then return end
    local try = primary.tryMechanism
    if type(try) ~= "table" then return end
    if type(UI.MechanismRefused) == "function" and UI.MechanismRefused("buy") then
        call(try.press, "SetReason", own.TRY_REFUSED.key, own.TRY_REFUSED.fallback)
        return
    end
    call(try.press, "SetReason", nil)
end

function own.paintBody(view)
    local detail = view.detail
    paintCount = paintCount + 1
    view.marketShown = false
    detail._watchIdle = false
    local bar = detail.bar
    own.settleSweepRefusal()
    own.sweepWatch.shown = nil

    -- A mount paints the selection only where it is a row of its own kind: a watch item
    -- selected leaves a Shopping mount in state (a), and a Shopping line the Watch tab.
    local task = own.viewTask(view)
    local state = task ~= nil and BBB:ShoppingRenderState() or "idle"
    local watching = view.kind == "watch"
    local rows = view.provider.rows
    -- The editor's row, shown or hidden ONCE per paint (clearDetail leaves it be): a
    -- local line in states (b) and (c) has it, every other state does not.
    local editing = task ~= nil and not task.deal and isLocal(task) and state ~= "idle" and state ~= "unconfirmed"
    clearDetail(detail, editing)
    own.paintDealBlock(detail, nil)
    if not editing then
        own.editorKey = nil
        setShown(detail.editRow, false)
    end

    if state == "idle" or task == nil then
        -- STATE (a). Status only, and no number of any kind: an unselected surface has
        -- no in-flight action to attribute a figure to. The bar comes down with its
        -- presses and its words; a press still waiting on the game keeps its own
        -- window, it is only off the screen. On the Watch tab (WoW Forever) the pane is
        -- Watch's own view, its one figure the player's own spend bound.
        call(detail.state, "SetActionNote", nil)
        if #rows == 0 and not (watching and own.dealsShown()) then
            -- The list's own empty view says so (`emptyListModel`), under the shell's
            -- shared title and next step; the same sentence twice, a pane apart,
            -- would read as two different emptinesses.
            setShown(detail.state, false)
        elseif watching then
            -- Watch's readiness, session or last stop stands in the pane, never the
            -- pick view; with nothing to say the pane is empty.
            if own.paintWatchIdle(detail) then
                detail._watchIdle = shownFlag(detail.state)
                own.paintWatchSwitches(view)
            else
                setShown(detail.state, false)
            end
        else
            -- A list of the player's own names its rows as items; a synced list, or
            -- every list with a synced task on it, keeps the task's word.
            local ownOnly = true
            for _, row in ipairs(rows) do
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
        -- A run the market sweep held, with no line picked: the bar stays up to say so
        -- and offer the pause, with no purchase press on it.
        if not watching and #rows > 0 and own.heldFor(nil) and not busy(detail.buy)
            and not busy(detail.buyCommodity) then
            setPrimary(bar, nil)
            setShown(bar, true)
            own.paintHold(detail, bar)
            return true
        end
        -- Idle clears the bar's own title and sentence (UI.ActionBar's SetState).
        call(bar, "SetState", "idle")
        setShown(bar, false)
        return true
    end
    setShown(bar, true)

    local action, refusal = BBB:ShoppingAction(task.taskUid)
    local itemId = itemIdFor(task.taskUid)
    paintIdentity(detail, task, action, itemId)
    -- At the house, on the steady mounts, the bar's context row stands from the pick: the
    -- item alone, until a reading puts the press's own figures beside it.
    if own.steadyHeader(view) and not watching
        and select(2, ask("AHReady", "buy", true)) ~= "ah_closed" then
        paintContext(bar, itemId, nil, nil, nil, task)
    end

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
    if task.deal then
        own.paintDealBlock(detail, task)
    elseif localLine then
        view.marketShown = own.paintEditor(detail, task)
    else
        paintStockPresses(detail, task)
    end
    call(detail.search, "Refresh")
    -- Offered again on every paint: the house-closed branch below greys it while that
    -- holds.
    call(detail.search, "SetReason", nil)
    call(detail.searchAgain, "Refresh")
    -- A local line with an unsaved edit, no max price, or bought in full arms
    -- nothing: the greyed press says which. The draft comes first — the numbers in
    -- the boxes are not yet the numbers a purchase would be bounded by. A Watch item
    -- needs no max price: its purchase is bounded by the listing's own.
    local block = nil
    if localLine then
        -- What this paint drew the press from, so a keystroke repaints only when it
        -- changes the answer.
        own.draftSeen = own.draftSignature()
        local capBox = own.capDraftKey == task.taskUid and own.capDraftBox or nil
        local typed = own.updatedClient() and own.draftReason(task.taskUid, capBox) or nil
        if typed ~= nil then
            block = typed
            -- A stop a click met over this very draft gives way to the draft's own reason.
            if type(stop) == "table" and stop.taskUid == task.taskUid
                and type(stop.detail) == "table" and stop.detail.field == "draft" then
                abandonReviews(task.taskUid)
            end
        elseif capBox ~= nil and (own.capRefused or not capBox:IsValid()) then
            -- An amount Enter could not save: the reason is under the box, and the
            -- press waits on the player fixing it, not on another Enter.
            block = { "SHOP_BUY_CAP_REFUSED", "Fix the max price in the box first." }
        elseif own.draftPending(task.taskUid) then
            block = { "SHOP_BUY_DRAFT", "Press Enter to save your changes first." }
        elseif task.capCopper == nil and not watching and not own.anyPrice(task) then
            block = { "SHOP_BUY_CAP_MISSING", "Set a max price for this line first." }
        elseif (tonumber(task.remaining) or 0) <= 0 then
            block = watching and own.WATCH_REASONS.done
                or { "SHOP_BUY_LINE_DONE", "Everything on this line is bought. Raise the"
                    .. " quantity or press Reset bought." }
        end
        if block == nil and not watching and state == "active" and BBB:ShoppingListing() ~= nil
            and own.atMerchant(task) then
            block = own.MERCHANT_SELLS
        end
        local unsearchable = watching and own.watchLineUnsearchable(detail, task) or nil
        if unsearchable ~= nil then call(detail.search, "SetReason", unsearchable[1], unsearchable[2]) end
    else
        -- A plan row the lane will never arm. Nothing the player does here changes
        -- that, so the search press is greyed with the same sentence: a search would
        -- rank listings for a purchase that cannot happen.
        block = own.planBlock(task, action)
        if block ~= nil then call(detail.search, "SetReason", block[1], block[2]) end
        -- "Reduce remaining" left nothing to buy: Buy next is not offered, and a search
        -- still reads the listings.
        if block == nil and own.stockBound(task) == 0 then block = own.STOCK_COVERS end
    end
    -- The website's switch for this addon release outranks every reason above: no press
    -- here can buy, so the pane says so before a search is spent.
    if ask("ActionFamilyReleaseOff", "buy") == true then
        block = { "SHOP_RELEASE_OFF", TEXT.releaseOffFallback }
        call(detail.search, "SetReason", "SHOP_RELEASE_OFF", "Buying from lists is paused for"
            .. " now; buy in the auction house's own window meanwhile.")
    end
    -- Search this item holds the secondary slot until a row is armed. Then Buy next's
    -- own numbers (the item, and what it will pay) need row 1: beside a secondary the
    -- context line fell under its minimum and dropped every figure, so Search moves
    -- down beside Skip. Skip is offered only where there is a row to skip to. Skip
    -- stays left of Search in both shapes (the tertiaries sit left of the secondary),
    -- so neither press changes places as a row arms.
    local armedRow = state == "active" and block == nil and BBB:ShoppingListing()
        or nil
    own.watchPaneArmed(task, armedRow)
    local skip = own.nextUid() ~= nil and detail.skip or nil
    -- A risen quote held at Complete purchase offers its decline in Skip's place: the
    -- purchase is handed back and the pane returns to the reading.
    if own.quoteHeld(detail) then skip = detail.dontBuy end
    if armedRow ~= nil then
        setSecondary(bar, nil)
        -- Over Watch's listing, Not this one stands where Search this item does.
        setTertiary(bar, skip, own.watchDismissFor(detail, task) or detail.searchAgain)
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
            -- the purchase press stays greyed until there is one, saying why: with no
            -- listing on the band, alone in the pane's well. A draft's own reason stands
            -- under its box already, and on the press.
            local alone = not detail._bandLive and own.wellPrompt(view, true) or nil
            if block.typed then
                own.handBack(task.taskUid)
                setShown(detail.outcome, false)
            elseif alone ~= nil then
                call(alone, "Set", "empty", { becauseResolver = own.blockText(block) })
                setShown(alone, true)
            else
                detail.outcome:SetResolver(own.blockText(block))
                setShown(detail.outcome, true)
            end
            own.standDownTry(paintIdlePress(detail, bar, block[1], block[2]), block[1], block[2])
            bar:SetState("idle")
            if not paintStopOn(view, task) then paintNoticeOn(view, task) end
            return true
        end
        local armed = viewIsVisible(view) and armBuy(detail, task, view) or nil
        own.holdBuy(view, armed)
        if row == nil then
            -- A search that read the listing and found nothing to arm: the reading's
            -- own sentence, and the purchase press greyed rather than hidden.
            local result = snapshot and snapshot.result
            local said = own.withReadAge(own.readingWords(result, task))
            local ceiling = own.ceilingOf(action)
            local overCeiling = nil
            if ceiling ~= nil and type(result) == "table" then
                for _, entry in ipairs(result.overCap or {}) do
                    if entry.overCeiling then
                        -- Only a whole listing may say no listing fits: a sample
                        -- says it of the listings it read.
                        said = result.whole == true and TEXT.overCeiling(ceiling)
                            or TEXT.overCeilingSample(ceiling)
                        overCeiling = result.whole == true and "whole" or "sample"
                        break
                    end
                end
            end
            if type(said) == "string" and said ~= "" then
                -- With no listing on the band, the pane's well says it alone, centred.
                local alone = not detail._bandLive and own.wellPrompt(view, true) or nil
                if alone ~= nil then
                    call(alone, "Set", "empty", { becauseResolver = function() return said end })
                    setShown(alone, true)
                else
                    detail.outcome:SetResolver(function() return said end)
                    setShown(detail.outcome, true)
                end
            end
            -- The greyed press says only what the reading licenses. "Nothing is listed
            -- at your max price" is the sold-out claim (the whole listing, or a sorted
            -- sample holding our item); any other reading with nothing to buy is
            -- partial and says so. Each in a sentence of its own (TEXT.idle), not the
            -- status column's one-word chip. The whole-purchase ceiling, where it is what
            -- ruled the stacks out, says so instead, as the pane does. Ranked rows with
            -- none a purchase may arm are listings at the max that cannot be bought:
            -- where the cheapest is a tier held by another of the player's characters,
            -- the press names that.
            if type(result) == "table" and type(result.rows) == "table"
                and #result.rows > 0 then
                local first = result.rows[1]
                local key = "AH_BUY_NOT_BUYABLE"
                local fallback = "nothing can be bought for this task"
                if type(first) == "table"
                    and (first.ownerUnread == true or first.buyHold == "tier") then
                    key = "SHOP_BUY_HELD_TIER"
                    fallback = "Another of your characters is selling at the cheapest price;"
                        .. " buy in the auction house's own window or cancel that listing."
                end
                own.standDownTry(paintIdlePress(detail, bar, key, fallback), key, fallback)
            elseif overCeiling == "whole" then
                own.standDownTry(paintIdlePress(detail, bar, "SHOP_BUY_OVER_CEILING",
                    "No listing fits your max total for the whole purchase."),
                    "SHOP_BUY_OVER_CEILING",
                    "No listing fits your max total for the whole purchase.")
            elseif overCeiling == "sample" then
                own.standDownTry(paintIdlePress(detail, bar, "SHOP_BUY_OVER_CEILING_SAMPLE",
                    "No listing checked so far fits your max total for the whole purchase."),
                    "SHOP_BUY_OVER_CEILING_SAMPLE",
                    "No listing checked so far fits your max total for the whole purchase.")
            elseif type(result) == "table" and result.soldOut == true then
                -- Nothing at the max price is the ordinary state of a watched item: on
                -- the Watch tab the try press stays live, since Watch is what it enables.
                local key, fallback = "SHOP_BUY_NONE_AT_MAX", "Nothing is listed at your max price."
                if own.anyPrice(task) then
                    key, fallback = "SHOP_STATUS_NONE_LISTED", "Nothing listed"
                end
                local primary = paintIdlePress(detail, bar, key, fallback)
                if not watching then own.standDownTry(primary, key, fallback) end
            else
                local primary = paintIdlePress(detail, bar, "SHOP_BUY_PARTIAL",
                    "The search read only part of the listings and found nothing to buy."
                    .. " Search again.")
                if not watching then
                    own.standDownTry(primary, "SHOP_BUY_PARTIAL",
                        "The search read only part of the listings and found nothing to buy."
                        .. " Search again.")
                end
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
                    local clause, tone = own.clauseOf(ctx)
                    paintContext(bar, itemId, tonumber(quote.quantity), nil,
                        tonumber(quote.totalCopper), task, nil, tone ~= nil and clause or nil, tone)
                elseif type(ctx) == "table" and type(ctx.request) == "table"
                    and type(ctx.request.shownFill) == "table" then
                    -- How many, for how much, and one clause (own.pressTerms): why the press
                    -- needs a second, what the rest costs from where it stops, or the dearest
                    -- unit where the fill spans more than one price.
                    local fill = ctx.request.shownFill
                    paintContext(bar, itemId, tonumber(fill.quantity), nil,
                        tonumber(fill.totalCopper), task, nil, ctx.clause, ctx.clauseTone)
                else
                    -- The press asks for the lane's own remainder, or for the remaining the
                    -- pane shows where "Reduce remaining" lowered it.
                    local request = type(ctx) == "table" and ctx.request or nil
                    local asks = type(request) == "table" and tonumber(request.shownRemaining)
                        or own.updatedClient() and tonumber((ask("AHBuyRemaining", task)))
                        or nil
                    paintContext(bar, itemId, own.watchFill(task, ctx)
                        or asks or BBB:ShoppingRemaining(task), nil, nil, task)
                end
            elseif tonumber(target.perAuctionCopper) ~= nil then
                -- One auction of a modern item row, at its own price, is what one press buys.
                -- Beside a clause that price stands once, as the total.
                local each = tonumber(target.perAuctionCopper)
                local clause = type(ctx) == "table" and ctx.clause or nil
                paintContext(bar, itemId, 1, clause == nil and each or nil, each, task, target,
                    clause, clause ~= nil and ctx.clauseTone or nil)
            else
                paintContext(bar, itemId, tonumber(target.count), unitOf(target),
                    tonumber(target.buyoutCopper), task, target)
            end
            own.paintWatchWords(detail, task, target)
        end
        -- The lane's own word for a standing quote the press cannot pay yet, said
        -- BEFORE the press rather than after it: a rise with both figures, a cap the
        -- quote breaks, a throttle still catching up, the listings being read again.
        -- The last two are waits on the game rather than stops for the player.
        local quote = ask("AHBuyQuote")
        local phase = call(bar:Primary(), "Phase")
        -- On Retail and WoW Forever a Shopping mount's waits on the game are the press's to
        -- show, and the bar names one only once it has lasted (own.nameWait).
        local quiet = not watching and own.updatedClient()
        if type(quote) == "table" and quote.taskUid == task.taskUid
            and quote.armed ~= true and quote.totalCopper ~= nil and phase == "armed" then
            local reason, reasonDetail = quote.reason, quote.reasonDetail
            local waits = own.BUY_WAITS[reason] == true
            if waits and quiet then
                own.nameWait(view, bar)
            else
                bar:SetState(waits and "pending" or "review", { becauseResolver = function()
                    return TEXT.quoteBlocked(reason, reasonDetail)
                end })
            end
        elseif quiet and phase == "armed" then
            own.nameWait(view, bar)
        elseif type(quote) == "table" and quote.taskUid == task.taskUid
            and quote.armed == true and phase == "armed" and bar:State() == "pending" then
            -- The wait above, over: the press it described is armed now.
            bar:SetState("ready")
        end
        -- LAST, because a standing stop or notice outranks the lines above: the press
        -- they describe cannot fire until it is cleared.
        if not paintStopOn(view, task) then paintNoticeOn(view, task) end
        return true
    end

    -- STATE (b). Identity and quantity, and NO cap, price or market figure: the cap is
    -- a price carrying plan-delivered market attribution and it waits for the search
    -- the player asked for. The purchase press is shown greyed, saying so on its hover;
    -- the row's own status already says the line is not searched, so the pane does not.
    local outcomeText = BBB:ShoppingIsSkipped(task.taskUid) and TEXT.skipped or nil
    -- A local line with no max price, or bought in full, says so where the player
    -- reads, not only on the greyed press's hover; a draft's own reason under its box.
    if block ~= nil and not block.typed then
        outcomeText = own.blockText(block)
    end
    -- Under a stop that took the reading with it, the bar already says to search
    -- again; a sentence beside it would say something else.
    local gone = stopFor(task)
    gone = (gone ~= nil and gone.readingGone and block == nil) and gone or nil
    -- Nor beside a search this house refused (a neutral one): the bar says why it cannot
    -- run here, and a sentence would read as a second state.
    local refusedSearch = block == nil and type(snapshot) == "table"
        and snapshot.taskUid == task.taskUid and snapshot.refusal ~= nil
    local says = outcomeText ~= nil and gone == nil and not refusedSearch
    local prompt = says and own.wellPrompt(view) or nil
    if prompt ~= nil then
        call(prompt, "Set", "empty", { becauseResolver = outcomeText })
        own.standPrompt(detail)
        setShown(prompt, true)
    elseif says then
        detail.outcome:SetResolver(outcomeText)
        setShown(detail.outcome, true)
    elseif refusedSearch then
        setShown(detail.outcome, false)
    end
    -- No figures on the context line: it carries the in-flight action's own numbers, and
    -- there are none before a search (at the house on the steady mounts it names the item
    -- alone). The count it would repeat is on the identity line. The greyed press says why
    -- in the stop's own words while one stands.
    local reasonKey, reasonFallback = own.NOT_SEARCHED.key, own.NOT_SEARCHED.fallback
    if block ~= nil then
        reasonKey, reasonFallback = block[1], block[2]
    elseif gone ~= nil then
        reasonKey, reasonFallback = own.goneReason(gone)
    end
    local primary = paintIdlePress(detail, bar, reasonKey, reasonFallback)
    if block ~= nil then own.standDownTry(primary, block[1], block[2]) end
    if busy(primary) then
        -- A stop that took the reading with it (a listing that moved) stands over a
        -- pane with no reading: its sentence and its greyed review stay said. A
        -- purchase still being observed says how long the game has.
        if not paintStopOn(view, task) then paintNoticeOn(view, task) end
        return true
    end
    if localLine and refusal == "local_line" then
        -- A local line has no plan block to be refused; the house is asked directly.
        local _, why = ask("AHReady", "buy", true)
        if why == "ah_closed" then action, refusal = nil, "house_closed" end
    end
    if gone ~= nil and gone.rereading and own.paintGoneStop(view, task) then
        -- The item is being read again: what moved stands until the answer lands.
        return true
    elseif searchingUid == task.taskUid then
        bar:SetState("pending", { becauseResolver = TEXT.searching })
    elseif block == nil and own.heldFor(task.taskUid) and own.paintHold(detail, bar) then
        -- The market sweep holds this line's search: its line and the pause say it.
        return true
    elseif type(snapshot) == "table" and snapshot.taskUid == task.taskUid
        and snapshot.refusal ~= nil then
        -- A search that could not run, in the first vocabulary with a sentence for it.
        local said = searchRefusalText(snapshot.refusal, snapshot.cause)
        -- A neutral house refuses the task outright, which is not a failed attempt:
        -- titled for where the player is. It refuses it for the whole visit, so Search
        -- this item greys with the same words rather than offering the same refusal.
        local title = snapshot.cause == "neutral_house" and TEXT.notAtThisHouse or nil
        if title ~= nil and type(detail.search) == "table" then
            detail.search:SetReason("AH_TASK_NEUTRAL_HOUSE", "this auction house is a"
                .. " neutral one; the task is for your faction's house")
        end
        if said ~= nil then
            bar:SetState("disarmed", { titleResolver = title,
                becauseResolver = function() return said end })
        else
            bar:SetState("idle")
        end
    elseif action == nil and refusal == "house_closed" then
        -- Away from the auction house the search press cannot run. The bar's state
        -- line says where the player has to be: a greyed press's reason shows only
        -- on its hover, which left the pane saying nothing at all.
        call(detail.search, "SetReason", "AH_BUY_AH_CLOSED", "open the auction house first")
        own.standDownTry(primary, "AH_BUY_AH_CLOSED", "open the auction house first")
        -- Titled for where the player is, the title saying it alone; what to do is on the
        -- greyed Search press's hover and the guided row's try press's.
        bar:SetState("disarmed", { titleResolver = TEXT.houseClosedTitle,
            becauseResolver = BLANK })
    elseif gone ~= nil and own.paintGoneStop(view, task) then
        -- A stop that took the reading with it, over a press that has already ended
        -- (click two's `listing_moved`): its sentence and its difference stay said
        -- until the player searches. It outranks the notice the same refusal left,
        -- which says the sentence without the difference.
        return true
    elseif not paintNoticeOn(view, task) then
        -- The last purchase's own word stays until the player's next move.
        bar:SetState("idle")
    end
    return true
end

-- ONE REPAINT DECIDES THE PURCHASE PRESS'S HOLD ONCE (Retail and WoW Forever): a press held as
-- the paint begins stays held through it (the gate's hold is set before its arm, own.holdBuy
-- after it), and a paint that holds none lets every hold go at its end, so the press is
-- drawn ready, and its wait read over, only as the paint leaves it.
local function paintView(view)
    if type(view.detail) ~= "table" then return false end
    view.holdSerial = (view.holdSerial or 0) + 1
    view.holdDecided = nil
    local painted = own.paintBody(view)
    if not view.holdDecided then own.holdBuy(view, nil) end
    return painted
end

-- The title row's figure: how many of the list's tasks have been searched, in the
-- run's own words. The layout that follows every paint lays the header out again.
local function paintTitle(view)
    local row = view.titleRow
    if type(row) ~= "table" then return end
    setResolver(row.title, TEXT.title)
    local tasks = view.provider.rows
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
    -- Only a row of this mount's own kind: a selection of the other kind shows no mark.
    local picked = own.viewTask(view) ~= nil and selected or nil
    if current ~= picked then
        view.mirroring = true
        pcall(list.SetSelection, list, picked and { picked } or {})
        view.mirroring = false
    end
    if view.scrolledTo == picked then return end
    view.scrolledTo = picked
    local index = picked and view.provider.indexOf[picked] or nil
    if index == nil then return end
    local okRange, first, last = pcall(list.VisibleRange, list)
    if not okRange or type(first) ~= "number" or type(last) ~= "number" then return end
    -- The range counts the pool's spare row past the whole rows, which is off screen.
    local whole = tonumber(call(list, "VisibleRows"))
    if whole ~= nil and whole >= 1 and first + whole - 1 < last then last = first + whole - 1 end
    if own.updatedClient() and first >= 1 then
        -- The least scroll that shows the row whole: none while it already shows.
        if index < first then
            pcall(list.ScrollTo, list, index)
        elseif index > last then
            pcall(list.ScrollTo, list, first + index - last)
        end
        return
    end
    if first < 1 or index < first or index > last then pcall(list.ScrollTo, list, index) end
end

-- The views' own late-bound halves: the stop and the notice are painted from inside
-- a click (the outcome hook), where a full repaint would be the wrong cost and the
-- wrong moment.
local function bindLatePainters(view)
    view.paintStop = function()
        local task = own.viewTask(view)
        if task ~= nil then paintStopOn(view, task) end
    end
    view.paintNotice = function()
        local task = own.viewTask(view)
        if task ~= nil then paintNoticeOn(view, task) end
    end
end

-- ── "Load page N" ───────────────────────────────────────────────────────────

--- The load-page press: the page the wrong-page stop named is loaded, its rows RE-RANKED
--- under the task's own cap, and the stop taken down so the purchase re-arms over it. ONE
--- PRESS LOADS, ONE PRESS BUYS: no index crosses the round trip, the ranked row IS the
--- new reading. Answers whether the load started.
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

-- A PURCHASE THE PLAYER MADE IN THE HOUSE'S OWN WINDOW, of the item listing the guided
-- row stands armed over: AUCTION_HOUSE_PURCHASE_COMPLETED naming that auction is the
-- client's own confirmation, so the player's own line counts it and the reading lets the
-- bought auction go (`own.withoutBoughtRow`). That listing only (a commodity's completion names nothing), a line
-- of the player's own only (a plan task's receipt is the lane's wire), never while the
-- lane observes an attempt of its own, and the line only: the buyer invoice it sends is
-- the ledger's, booked at the mailbox. Nothing is banked, exported or uploaded.
function own.noteHandPurchase(first)
    local auctionId = tonumber(first)
    local task = taskByUid(selected)
    if auctionId == nil or not isLocal(task) then return false end
    local lane = ask("AHBuyState")
    if type(lane) == "table" and lane.observing == true then return false end
    local found = nil
    eachButton(function(_, button)
        if found ~= nil or call(button, "Mechanism") ~= "player-executes" then return end
        local ctx = call(button, "Context")
        if type(ctx) ~= "table" or ctx.taskUid ~= task.taskUid then return end
        local row = type(ctx.request) == "table" and ctx.request.row or nil
        if type(row) == "table" and row.commodity ~= true
            and tonumber(row.auctionId) == auctionId then
            found = row
        end
    end)
    local count = found ~= nil and tonumber(found.count) or nil
    -- A modern item row's completion names one of its auctions: one item, at its price.
    local each = found ~= nil and tonumber(found.perAuctionCopper) or nil
    if each ~= nil then count = 1 end
    if count == nil or count <= 0 then return false end
    local booked = task.deal and ask("WatchDealBought", task.taskUid, count)
        or ask("ShoppingLocalRecordBought", task.taskUid, count)
    if booked ~= true then return false end
    notice = { taskUid = task.taskUid, kind = "confirmed", count = count,
        total = each or tonumber(found.buyoutCopper) }
    dropBoughtRow(task.taskUid, found)
    own.forgetRunReading(task.taskUid)
    scheduleRefresh()
    return true
end

-- Whether any mount is on screen. An event that would only repaint what nobody can
-- see arms nothing: the mounts are dirty already, and each is painted when it shows.
local function anyViewVisible()
    for _, view in ipairs(views) do
        if viewIsVisible(view) then return true end
    end
    return false
end

-- ── Watch's seams (AHWatch.lua, WoW Forever) ────────────────────────────────
--
-- Every Watch branch in this file asks this first, so a client that did not load Watch
-- behaves as if it did not exist.
-- Why a press at its second step waits on the game: the lane reading the rows again or the gate
-- (its quote's own word), or a server quote the pane has not drawn yet. Nil for none.
function own.stageWait(armed)
    if (tonumber(call(armed, "Stage")) or 1) <= 1 then return nil end
    local quote = ask("AHBuyQuote")
    local ctx = call(armed, "Context")
    if type(quote) ~= "table" or type(ctx) ~= "table" or quote.taskUid ~= ctx.taskUid then
        return nil
    end
    if own.BUY_WAITS[quote.reason] then return quote.reason end
    if quote.totalSource == "quote" and quote.reason ~= "quote_expired"
        and not own.quoteOnPane(ctx.taskUid) then
        return "quote_unshown"
    end
    return nil
end

-- THE PURCHASE PRESS STANDS WHERE IT IS, DRAWN NOT READY, on Retail and WoW Forever: while
-- the game's message gate reads shut; at Complete purchase while the lane re-reads the rows
-- or waits on that gate; and on the Watch tab inside Watch's own dwell over its listing, or
-- over the quote that started it again. It takes no click then, and
-- is drawn ready at the same step when the wait ends; nothing takes its place. `armed` is
-- the press the paint armed (nil lets every hold go). Answers why it is held.
function own.holdBuy(view, armed)
    local detail = view.detail
    view.holdDecided = true
    local why = nil
    local phase = armed ~= nil and call(armed, "Phase") or nil
    if (phase == "armed" or phase == "review") and own.updatedClient() then
        if ask("AHBuyGateOpen") == false then
            why = "gate"
        else
            if view.kind == "watch" then
                local left = own.watchDwellLeft(call(armed, "Context"))
                if left > 0 then
                    why = "dwell"
                    own.dwellTick(left)
                end
            end
            why = why or own.stageWait(armed)
        end
    end
    for _, press in ipairs({ detail.buy, detail.buyCommodity }) do
        if press ~= nil then call(press, "SetNotReady", why ~= nil and press == armed) end
    end
    if why ~= nil then
        own.held = true
        own.pollGate()
        -- When this hold began, for own.nameWait: the same press at the same step held in
        -- the paint before this one is the same wait.
        local stage, serial = call(armed, "Stage"), view.holdSerial or 0
        local since = view.heldSince
        if since == nil or since.press ~= armed or since.stage ~= stage
            or (since.serial ~= serial and since.serial ~= serial - 1) then
            since = { at = frameNow(), press = armed, stage = stage }
            if type(BBB.ClientAfter) == "function" then
                BBB.ClientAfter(own.QUIET_WAIT + 0.05, scheduleRefresh)
            end
        end
        since.serial = serial
        view.heldSince = since
    elseif armed ~= nil then
        view.heldSince = nil
    end
    return why
end

-- A WAIT WITH NO NAME OF ITS OWN IS NAMED ONLY PAST own.QUIET_WAIT (Retail and WoW Forever, a
-- Shopping mount): the press stands drawn not ready (own.holdBuy) and the bar says nothing
-- over it before then, and then the pending title alone, on the line the bar keeps.
own.WAIT_NAMED = { becauseResolver = function() return "" end }
-- Our own market scan's wait does have a name.
own.WAIT_SCAN = { becauseResolver = function() return ask("AHReadyText", "throttled") or "" end }

-- A purchase's own wait on the game (a Shopping mount of Retail and WoW Forever): the press
-- shows it, and the bar keeps quiet over it for own.QUIET_WAIT, then names it by its title
-- alone, as the kit names a quiet wait.
function own.namePurchaseWait(bar)
    local at, now = watch and watch.at or nil, frameNow()
    local left = (at ~= nil and now ~= nil) and (at + own.QUIET_WAIT - now) or 0
    if left > 0 then
        if bar:State() == "pending" then bar:SetState("ready") end
        if not watch.quietTimed and type(BBB.ClientAfter) == "function" then
            watch.quietTimed = true
            BBB.ClientAfter(left + 0.05, scheduleRefresh)
        end
    elseif bar:State() ~= "pending" then
        bar:SetState("pending", own.WAIT_NAMED)
    end
end

function own.nameWait(view, bar)
    local since = view.heldSince
    local now = frameNow()
    if since ~= nil and (since.at == nil or now == nil or now - since.at >= own.QUIET_WAIT) then
        local named = ask("AHScanHoldsHouse") == true and own.WAIT_SCAN or own.WAIT_NAMED
        if bar:State() ~= "pending" or bar:Model() ~= named then bar:SetState("pending", named) end
    elseif bar:State() == "pending" then
        bar:SetState("ready")
    end
end

-- The Watch tab's purchase press drawn ready where its dwell has stood, the gate is open and
-- its second step waits on nothing; answers whether a dwell still holds one.
function own.dwellRelease()
    local held = false
    for _, view in ipairs(views) do
        local detail = view.kind == "watch" and view.detail or nil
        local bar = type(detail) == "table" and detail.bar or nil
        local press = type(bar) == "table" and bar:Primary() or nil
        local phase = press ~= nil and call(press, "Phase") or nil
        if (phase == "armed" or phase == "review")
            and (press == detail.buy or press == detail.buyCommodity) then
            if own.watchDwellLeft(call(press, "Context")) > 0 then
                held = true
            elseif ask("AHBuyGateOpen") ~= false and own.stageWait(press) == nil then
                call(press, "SetNotReady", false)
            end
        end
    end
    return held
end

-- A press held for Watch's dwell is drawn ready the moment the dwell ends: at the clock's
-- timer on its edge or the first frame past it, whichever the client runs first.
function own.dwellTick(left)
    local now = frameNow()
    if now == nil then return end
    local edge = now + left
    if own.dwellEdge ~= nil and math.abs(own.dwellEdge - edge) < 0.01 then return end
    own.dwellEdge = edge
    if type(BBB.ClientAfter) == "function" then
        BBB.ClientAfter(left + 0.01, function()
            own.dwellRelease()
            scheduleRefresh()
        end)
    end
    if own.dwellFrame == nil and type(_G.CreateFrame) == "function" then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if ok and type(frame) == "table" then own.dwellFrame = frame end
    end
    local frame = own.dwellFrame
    if frame == nil or type(frame.SetScript) ~= "function" then return end
    frame:SetScript("OnUpdate", function(self)
        if own.dwellRelease() then return end
        self:SetScript("OnUpdate", nil)
        scheduleRefresh()
    end)
end

-- While a press is held, the gate and the lane are read again each second: a repaint only,
-- since the client may reopen the gate with no event to say so.
function own.pollGate()
    if own.gatePolling or type(BBB.ClientAfter) ~= "function" then return end
    own.gatePolling = true
    if not BBB.ClientAfter(1, function()
        own.gatePolling = nil
        if anyViewVisible() then scheduleRefresh() end
    end) then
        own.gatePolling = nil
    end
end

-- A message of anybody's shut the game's gate: a purchase press on offer, a Shopping mount's
-- or the Watch tab's, is drawn not ready in this very event, and the repaint draws the rest
-- (own.holdBuy).
function own.gateSent()
    if not own.updatedClient() or ask("AHBuyGateOpen") ~= false then return end
    own.pollGate()
    for _, view in ipairs(views) do
        local detail = view.detail
        local bar = type(detail) == "table" and detail.bar or nil
        local primary = type(bar) == "table" and bar:Primary() or nil
        local phase = primary ~= nil and call(primary, "Phase") or nil
        if primary ~= nil and (primary == detail.buy or primary == detail.buyCommodity)
            and (phase == "armed" or phase == "review") then
            call(primary, "SetNotReady", true)
            own.held = true
        end
    end
end

function own.watchOffered()
    return type(BBB.WatchState) == "function"
end

-- The selected task where it is a row of `view`'s own kind, else nil: the one answer a
-- mount paints, mirrors and arms from.
function own.viewTask(view)
    local task = taskByUid(selected)
    if task ~= nil and own.scopeOf(task) == (view.kind or "shopping") then return task end
    return nil
end

-- Whether the Watch tab is on screen.
function own.watchViewVisible()
    for _, view in ipairs(views) do
        if view.kind == "watch" and viewIsVisible(view) then return true end
    end
    return false
end

-- Whether an edit box holds the keyboard; a box that cannot say does not.
function own.watchFocused(box)
    if type(box) ~= "table" or type(box.HasFocus) ~= "function" then return false end
    local ok, focused = pcall(box.HasFocus, box)
    return ok and focused == true
end

--- Save what is typed in the item editor's boxes onto its own line, as leaving the line does.
function BBB:ShoppingSettleDrafts()
    own.settleDrafts()
end

--- What ShoppingSettleDrafts would save, by line key: { capCopper = copper or false for none,
--- qty = n }, each only where its draft would be saved; nil where nothing would be.
function BBB:ShoppingDraftFigures()
    local out = nil
    local cap = own.capDraftSaves()
    if cap ~= nil then out = { [own.capDraftKey] = { capCopper = cap } } end
    local key, typed = own.qtyDraftKey, own.qtyDraftSaves()
    if typed ~= nil then
        out = out or {}
        out[key] = out[key] or {}
        out[key].qty = typed
    end
    return out
end

--- What Watch holds on, answered for the Watch tab alone: the tab on screen, an item of
--- Watch's list selected, one of the tab's boxes being typed in, and the list run.
function BBB:ShoppingWatchView()
    local typing = false
    for _, view in ipairs(views) do
        local detail = view.kind == "watch" and view.detail or nil
        local editRow = type(detail) == "table" and detail.editRow or nil
        if type(editRow) == "table" and (own.watchFocused(editRow.cap)
            or own.watchFocused(type(editRow.qty) == "table" and editRow.qty.box or nil)) then
            typing = true
        end
        -- The finder holding the keyboard, a query or its results.
        local finder = view.kind == "watch" and view.finder or nil
        if finder ~= nil and (finder:Focused() or finder:Typed() or finder:Showing()) then
            typing = true
        end
        local header = view.kind == "watch" and view.header or nil
        if type(header) == "table" and own.watchFocused(header.profitBox) then typing = true end
    end
    return { shown = own.watchViewVisible(),
        selected = own.isWatchUid(selected) and selected or nil, typing = typing,
        running = run ~= nil and run.running == true, mode = ask("WatchMode"),
        shoppingSelected = own.shoppingSelected() }
end

--- Watch's listing taken as the selected task, its reading the pane's, as a search of the
--- line would leave it. Refused with the Watch tab out of sight, with an item of Watch's
--- list selected, while the list run runs, or with a line gone or edited; a Shopping line
--- left selected on its own tab is let go. Answers true and the dwell table the bar's
--- press stands on.
function BBB:ShoppingWatchHit(hit)
    if not own.watchOffered() or not own.watchViewVisible() then return false end
    if type(hit) ~= "table" or type(hit.taskUid) ~= "string" or type(hit.result) ~= "table" then
        return false
    end
    if own.isWatchUid(selected) or (run ~= nil and run.running == true) then return false end
    -- Never over the player's own Shopping selection on screen, nor beside a money press on
    -- offer: the hit's own press would stand beside it.
    if own.shoppingSelected() or own.pressOnOffer() then return false end
    local task = taskByUid(hit.taskUid)
    if task == nil or task.revision ~= hit.revision then return false end
    if not BBB:ShoppingSelect(hit.taskUid) or selected ~= hit.taskUid then return false end
    -- The dwell rides on the reading, so a stop that keeps the selection keeps it too.
    local dwell = { at = nil, seconds = tonumber(BBB.AHW_DWELL) or 1, pressedAt = nil }
    snapshot = { taskUid = hit.taskUid, result = hit.result, revision = task.revision,
        at = frameNow(), funds = playerMoney(), watch = true, watchDwell = dwell }
    local taken = { taskUid = hit.taskUid, quiet = hit.quiet == true, dwell = dwell,
        revision = task.revision }
    own.watchHit = taken
    recordStatus(hit.taskUid, true, hit.result)
    BBB:ShoppingRefresh()
    -- A first paint that armed nothing let the listing go (own.settleWatchHit).
    if own.watchHit ~= taken then return false end
    return true, dwell
end

--- Watch let go of its listing on `uid`. Unless `keepSelection`, the line is deselected,
--- its reading dropped first so it never comes back as a held reading without Watch.
function BBB:ShoppingWatchEnd(uid, keepSelection)
    if not own.watchOffered() then return false end
    local hit = own.watchHit
    if type(hit) ~= "table" or (uid ~= nil and hit.taskUid ~= uid) then return false end
    own.watchHit = nil
    -- The switches come up where the listing's presses stood (own.watchSwitchPress).
    own.watchHitEndedAt = own.watchNow()
    if not keepSelection and selected == hit.taskUid then
        if type(snapshot) == "table" and snapshot.taskUid == selected and snapshot.watch then
            dropSnapshot()
        end
        BBB:ShoppingSelect(nil)
    else
        BBB:ShoppingRefresh()
    end
    return true
end

-- A Shopping task selected while a Shopping mount that shows it is on screen: the player's
-- selection, which Watch neither takes nor sends under. One on a hidden mount is let go.
function own.shoppingSelected()
    if selected == nil or own.isWatchUid(selected) then return false end
    for _, view in ipairs(views) do
        if view.kind ~= "watch" and viewIsVisible(view) then return true end
    end
    return false
end

-- The money presses a hit's own press would stand beside (UI/Confirm.lua).
own.PRESS_FAMILIES = { buy = true, post = true, cancel = true }

function own.pressOnOffer()
    local read = UI.ConfirmPressOnOffer
    if type(read) ~= "function" then return false end
    local ok, offered = pcall(read, own.PRESS_FAMILIES)
    return not ok or offered == true
end

-- ── Deals (AHWatchDeals.lua, WoW Forever) ───────────────────────────────────

-- Offered only where the engine says so: the dock as the pane inside the house.
function own.dealsOffered()
    return own.watchOffered() and ask("WatchDealsOffered") == true
end

-- Whether the Watch tab stands on Deals now.
function own.dealsShown()
    return own.dealsOffered() and ask("WatchMode") == "deals"
end

-- A deal's own rows, in the editor's place: what a vendor pays for one (the game's figure,
-- or what a merchant last paid this character for that exact item), and that less the
-- listing's price. No market figure is read. `task` nil puts them away.
function own.paintDealBlock(detail, task)
    local row = detail.dealBlock
    if row == nil then return false end
    local line = type(task) == "table" and task.deal and ask("WatchDealLine", task.taskUid) or nil
    if type(line) ~= "table" or type(line.deal) ~= "table" then
        own.dealFacts = nil
        setShown(row, false)
        return false
    end
    local deal = line.deal
    own.editorKey = nil
    setShown(detail.editRow, false)
    setShown(detail.identity, false)
    own.dealFacts = { proven = deal.proven == true, paidAt = deal.paidAt }
    row.vendor:SetCopper(deal.figure)
    local listing = BBB:ShoppingListing()
    local unit = type(listing) == "table" and tonumber(listing.perAuctionCopper) or nil
    local profit = unit ~= nil and tonumber(deal.figure) ~= nil and (deal.figure - unit) or nil
    if profit ~= nil then row.profit:SetSignedCopper(profit) end
    row._profitLive = profit ~= nil
    setShown(row.profitLabel, row._profitLive)
    setShown(row.profit, row._profitLive)
    setShown(row, true)
    return true
end

-- The vendor's figure's source on hover: a merchant's sale and its day, or the game's own.
function own.dealVendorHint()
    local facts = own.dealFacts
    if type(facts) ~= "table" then return nil end
    if facts.proven and tonumber(facts.paidAt) ~= nil then
        local day = UI.ShortDate(tonumber(facts.paidAt))
        if day ~= nil then
            return BBB.FormatLabel("SHOP_DEALS_VENDOR_PAID", "What a merchant paid you for one, %s.",
                day)
        end
    end
    return label("SHOP_DEALS_VENDOR_DATA", "The game's own figure.")
end

function TEXT.watchNoSuchItem()
    return label("SHOP_WATCH_FIND_NO_ID", "No item has that number.")
end

--- Put an item on Watch's list from the Watch tab's finder, and open it in the editor: the
--- line key (a new line, or the one the item already has), or nil and the refusal word.
--- The house's own key for the item is read here, at the player's pick, and nowhere before.
--- `suffix`: the variant the finder's row names (0 for a piece of gear with one); a link
--- names its own and wins. A green named by no variant answers "needs_version" unsaid:
--- the finder lists its variants.
function BBB:ShoppingWatchAdd(itemId, link, suffix)
    if not own.watchOffered() then return nil, "adapter_disabled" end
    local function refuse(code, sentence)
        own.watchSay(sentence or ask("WatchRefusalText", code) or code, "error")
        BBB:ShoppingRefresh()
        return nil, code
    end
    local state = ask("WatchState")
    if type(state) == "table" and state.running == true then return refuse("fixed") end
    if type(link) == "string" then
        local lid, named, why = ask("ItemVersionOfLink", link)
        if why == "many" then return refuse("versions_many") end
        if why == "unknown" then return refuse("version_unknown") end
        if why == "needs_version" and lid == itemId then return nil, "needs_version" end
        -- A link of one item whose class the client has not read yet goes on by its id
        -- alone: the house's own verdict below still refuses gear named so.
        if lid ~= itemId or (why ~= nil and why ~= "unreadable") then
            return refuse("ambiguous")
        end
        suffix = named
    else
        local kind = ask("ItemVersionKind", itemId)
        if suffix == nil and kind == "versions" then return nil, "needs_version" end
        if suffix == nil and kind == "plain" then suffix = 0 end
        if type(suffix) == "number" and suffix > 0
            and ask("ItemSuffixBonus", itemId, suffix) == nil then
            return refuse("version_unknown")
        end
    end
    local verdict, listed = ask("WatchItemVerdict", itemId, suffix)
    if verdict == "listed" and listed ~= nil then
        own.watchSay(nil)
        BBB:ShoppingSelect(listed)
        return listed
    elseif verdict == "invalid" then
        return refuse("item_invalid", TEXT.watchNoSuchItem())
    elseif verdict ~= nil then
        return refuse(verdict)
    end
    local key, code, sentence = BBB:ShoppingLocalWatchAdd(itemId, suffix)
    if key == nil then return refuse(code or "client_error", sentence) end
    own.watchSay(nil)
    own.focusCapFor = key
    BBB:ShoppingSelect(key)
    return key
end

-- Enter in a watch item's max price box, after the save: where Watch is not running and
-- would now take the item, the selection is let go, so the pane that holds Start is back.
function own.watchCapEntered(key)
    if key == nil or key ~= selected or not own.isWatchUid(key) then return end
    local state = ask("WatchState")
    if type(state) == "table" and state.running == true then return end
    if own.capDraftKey == key or own.draftPending(key) then return end
    if ask("WatchLineVerdict", key) ~= nil then return end
    own.watchSay(nil)
    BBB:ShoppingSelect(nil)
end

-- While Watch runs its searches replace the page a Shopping reading addresses: the reading
-- kept aside goes, and so does a Shopping line's own, its selection kept, so the Shopping
-- tab comes back to Search this item.
function own.watchLetShoppingReadingGo()
    local state = ask("WatchState")
    if type(state) ~= "table" or state.running ~= true then return end
    own.heldReading = nil
    for uid, reading in pairs(own.readings) do own.displace(uid, reading) end
    local row = taskByUid(selected)
    if row ~= nil and own.scopeOf(row) == "shopping" and type(snapshot) == "table"
        and snapshot.taskUid == selected then
        dropSnapshot()
    end
end

-- The Watch tab came back on screen: a reading Watch found stands its dwell again from
-- the paint that shows its press, whether Watch still holds it or a stop kept it.
function own.watchShownAgain()
    if type(snapshot) == "table" and snapshot.watch == true
        and type(snapshot.watchDwell) == "table" then
        snapshot.watchDwell.at = nil
    end
    own.watchLetShoppingReadingGo()
end

-- A watch item's two boxes take no typing while Watch runs, so no draft can start under a
-- standing listing. LATCHED: a paint that finds them as they are touches nothing.
function own.lockWatchEditor(detail, task)
    if detail._kind ~= "watch" then return end
    local fixed = own.watchFixed(task.taskUid)
    if detail._watchLocked == fixed then return end
    detail._watchLocked = fixed
    local editRow = detail.editRow
    call(editRow.qty, "SetLocked", fixed, "SHOP_WATCH_MARK_FIXED", "Stop Watch to change its list.")
    call(editRow.cap, "SetLocked", fixed)
end

-- The dwell of Watch's listing on line `uid`, cleared to run again from the paint that
-- shows the next reading of the line; nil where no listing of Watch's stands there.
function own.watchCarry(uid)
    local hit = own.watchHit
    if type(hit) ~= "table" or hit.taskUid ~= uid or type(hit.dwell) ~= "table" then
        return nil
    end
    hit.dwell.at = nil
    return hit.dwell
end

-- A HIT NEVER OUTLIVES ITS READING: each paint of the line Watch's listing stands on says
-- whether Buy next stands armed over it at the hit's revision (or a search of the line is
-- on its way), and once a repaint says no the listing is let go and the line stays
-- selected, so neither the strip nor the unanswered stop speaks of a listing that is gone.
function own.watchPaneArmed(task, armedRow)
    local hit = own.watchHit
    if type(hit) ~= "table" or type(task) ~= "table" or hit.taskUid ~= task.taskUid then
        return
    end
    own.watchPaneSeen = (armedRow ~= nil and task.revision == hit.revision)
        or searchingUid == task.taskUid
end

function own.settleWatchHit()
    local seen, hit = own.watchPaneSeen, own.watchHit
    own.watchPaneSeen = nil
    if seen ~= false or type(hit) ~= "table" then return end
    if ask("WatchHitGone", hit.taskUid) ~= true and own.watchHit == hit then
        -- Not yet Watch's (its first paint): ShoppingWatchHit answers false, and the
        -- row that paint read as Found is read again.
        own.watchHit = nil
        scheduleRefresh()
    end
end

-- Over a reading Watch found, the units a commodity's first press would ask for: the buy
-- lane's own read-only solve of the fill over the armed request. nil anywhere else.
function own.watchFill(task, ctx)
    if not own.watchOffered() or type(snapshot) ~= "table" or snapshot.watch ~= true
        or snapshot.taskUid ~= task.taskUid or type(ctx) ~= "table"
        or type(ctx.request) ~= "table" then
        return nil
    end
    local request = {}
    for key, value in pairs(ctx.request) do request[key] = value end
    -- The quantity alone is asked: no figure a press left on the request is held here.
    request.readOnly, request.held = true, nil
    local prepared = ask("AHBuyRevalidate", request)
    return type(prepared) == "table" and tonumber(prepared.quantity) or nil
end

-- Seconds left of Watch's dwell over the listing a press's context is armed on, 0 once it has
-- stood: from its first paint or the shown instant the context carries, as the click reads it
-- (UI/Confirm.lua, a listing Watch found).
function own.watchDwellLeft(ctx)
    local dwell = type(ctx) == "table" and ctx.watchDwell or nil
    local now = frameNow()
    if type(dwell) ~= "table" or now == nil then return 0 end
    local since = math.max(tonumber(dwell.at) or -math.huge, tonumber(ctx.shownAt) or -math.huge)
    if since == -math.huge then return 0 end
    return math.max(0, since + (tonumber(dwell.seconds) or 1) - now)
end

-- The dwell Buy next stands over Watch's listing on `task`, stamped at its first arming.
function own.watchDwellFor(task)
    local reading = snapshot
    if type(reading) ~= "table" or type(task) ~= "table" or reading.taskUid ~= task.taskUid
        or type(reading.watchDwell) ~= "table" then
        return nil
    end
    local dwell = reading.watchDwell
    if dwell.at == nil then dwell.at = frameNow() end
    return dwell
end

-- ── Watch's surface (WoW Forever) ───────────────────────────────────────────
--
-- Status only, and one figure: the player's own spend bound, each typed max price times
-- what is left to buy. A listing Watch finds is state (c) for its line, as a search of it
-- would leave it.

function TEXT.watchReadyTitle(count)
    if count == 1 then return label("SHOP_WATCH_READY_TITLE_ONE", "Watch 1 item") end
    return BBB.FormatLabel("SHOP_WATCH_READY_TITLE", "Watch %d items", count)
end

function TEXT.watchNoneWatchable()
    return label("SHOP_WATCH_NONE_WATCHABLE", "No item can be watched yet: select one to see why.")
end

function TEXT.watchRunningTitle(count)
    if count == 1 then return label("SHOP_WATCH_RUNNING_TITLE_ONE", "Watching 1 item") end
    return BBB.FormatLabel("SHOP_WATCH_RUNNING_TITLE", "Watching %d items", count)
end

-- The spend bound spelt as the watch list's max prices and the bar's figures are (the
-- lower coins padded), its coins at the sentence's own small face.
function TEXT.watchSpend(copper)
    local text = moneyText(copper)
    if text ~= nil and type(UI.CompactMoney) == "function" then
        local theme, size = UI.Theme, nil
        if type(theme) == "table" and type(theme.font) == "function" then
            local ok, face = pcall(theme.font, "small")
            size = ok and type(face) == "table" and tonumber(face.size) or nil
        end
        text = UI.CompactMoney(text, size) or text
    end
    return BBB.FormatLabel("SHOP_WATCH_SPEND", "Max spend: %s", text or "")
end

-- How the spend bound is reckoned, on its line's hover.
function TEXT.watchSpendHint()
    return label("SHOP_WATCH_SPEND_HINT",
        "What it costs to buy everything still on this list at its max price.")
end

function TEXT.watchStart() return label("SHOP_WATCH_START", "Start watching") end
function TEXT.watchStop() return label("SHOP_WATCH_STOP", "Stop watching") end
function TEXT.watchStoppedTitle() return label("SHOP_WATCH_STOPPED_TITLE", "Watch stopped") end
function TEXT.dealsReadyTitle() return label("SHOP_DEALS_READY_TITLE", "Watch for deals") end
function TEXT.dealsRunningTitle() return label("SHOP_DEALS_RUNNING_TITLE", "Watching for deals") end

function TEXT.watchFarBelow()
    return label("SHOP_WATCH_FAR_BELOW", "Far below the market price the addon holds for this"
        .. " item. Check the listing before you buy.")
end

function TEXT.watchNoMarket()
    return label("SHOP_WATCH_HIT_NO_MARKET", "No market value held to compare.")
end

-- The greyed press's own reason for a refusal word, on its hover; the words under it say
-- the same in the engine's sentence (AHWatch.lua `WatchRefusalText`).
own.WATCH_REASONS = {
    ah_closed = { "SHOP_WATCH_NEEDS_HOUSE", "Open the auction house to start Watch." },
    run_running = { "SHOP_WATCH_AFTER_RUN", "Watch can start once Run the list on the Shopping"
        .. " tab ends." },
    none_marked = { "SHOP_WATCH_NONE_MARKED", "Add an item above to start Watch." },
    none_watchable = { "SHOP_WATCH_NONE_WATCHABLE", "No item can be watched yet: select one to"
        .. " see why." },
    barred = { "SHOP_WATCH_BARRED", "Watch stays off until you type /reload or log in again." },
    needs_typed = { "SHOP_WATCH_MARK_NEEDS_TYPED", "Type your own max price to watch this item." },
    done = { "SHOP_WATCH_MARK_DONE", "Nothing left to buy: raise its quantity or press Reset"
        .. " bought." },
    ambiguous = { "SHOP_WATCH_MARK_AMBIGUOUS", "Pets cannot be watched because Watch cannot tell"
        .. " them apart." },
    needs_version = { "SHOP_WATCH_MARK_NEEDS_VARIANT", "Remove it and add a variant." },
    version_unknown = { "SHOP_WATCH_VARIANT_UNKNOWN", "This addon does not know that variant." },
    versions_many = { "SHOP_WATCH_VARIANTS_MANY", "That link names more than one variant." },
    full = { "SHOP_WATCH_MARK_FULL", "Watch takes at most 10 items. Remove one to add another." },
    fixed = { "SHOP_WATCH_MARK_FIXED", "Stop Watch to change its list." },
    duplicate = { "SHOP_WATCH_MARK_DUPLICATE",
        "This item is on the list twice; only the first is watched." },
    none_ticked = { "SHOP_DEALS_NONE_TICKED", "Tick a category to start." },
    unreadable = { "SHOP_DEALS_UNREADABLE",
        "Your Watch settings could not be read. Type /reload, then try again." },
    -- Words that name no switched-off action, each in the sentence the engine says for it.
    generation_unknown = { "AHC_NOT_READY_GENERATION",
        "this addon does not recognise this auction house" },
    unsupported_client = { "AHC_NOT_READY_UNSUPPORTED",
        "this version of WoW does not let an addon act at the auction house" },
    client_error = { "AH_SEARCH_CLIENT_ERROR",
        "the game answered with numbers this addon cannot compare exactly" },
}

-- `press` greyed with the reason for refusal `word` (or a draft's own block, its key and
-- sentence), or offered again for nil.
function own.watchReason(press, word)
    if type(press) ~= "table" or type(press.SetReason) ~= "function" then return end
    if word == nil then
        press:SetReason(nil)
        return
    end
    if type(word) == "table" then
        press:SetReason(word[1], word[2])
        return
    end
    local pair = own.WATCH_REASONS[word]
    if pair ~= nil then
        press:SetReason(pair[1], pair[2])
    elseif word == "combat" then
        press:SetReason("IN_COMBAT")
    elseif ask("ActionFamilyReleaseOff", "buy") == true then
        press:SetReason("RELEASE_OFF")
    else
        press:SetReason("ADAPTER_OFF")
    end
end

-- The engine's sentence for a word, resolved at paint time.
function own.watchSaying(name, word, detail)
    return function()
        local text = ask(name, word, detail)
        return type(text) == "string" and text or ""
    end
end

-- Why Start waits on what the editor holds for a Watch item, as a press block, or nil: a figure
-- Start's settle would drop (one the max price box cannot read, a max price or a quantity the
-- line cannot hold) holds the press under its own reason, as own.draftReason holds Buy next.
function own.watchDraftHold()
    local box = own.capDraftBox
    if own.isWatchUid(own.capDraftKey) and box ~= nil then
        if not box:IsValid() then return { "SHOP_EDIT_CAP_INVALID", TEXT.capInvalid } end
        local copper = box:GetCopper()
        if copper ~= nil and own.capRefusal(copper) ~= nil then
            return { "SHOP_LIST_REFUSE_CAP", function()
                return own.capRefusal(copper) or TEXT.capRefusedBlock()
            end }
        end
    end
    local stepper = own.qtyDraftBox
    if own.isWatchUid(own.qtyDraftKey) and stepper ~= nil and stepper.box ~= nil
        and own.qtyTyped(stepper.box:GetContents()) == nil then
        return { "SHOP_LIST_REFUSE_QTY", TEXT.qtyRefused }
    end
    return nil
end

-- Why Start would refuse now, or nil: the word the tab's one press greys with.
function own.watchStartRefusal()
    local preview = ask("WatchPreview")
    local refusal = type(preview) == "table" and preview.refusal or nil
    if refusal == "none_marked" and (tonumber(preview.listed) or 0) > 0 then
        return "none_watchable"
    end
    return refusal
end

-- The idle view for Watch's phase: a StateView model, or nil where the shipped view stands.
-- It holds no press: Start and Stop are the tab's one press in its header, on screen
-- whatever the list has selected. A refused Start's reason stands here in words.
function own.watchModel()
    if not own.watchOffered() then return nil end
    local state = ask("WatchState")
    if type(state) ~= "table" then return nil end
    local phase = state.phase
    local deals = state.mode == "deals"
    if phase == "waiting" or phase == "inflight" or phase == "held" then
        local count, hold = tonumber(state.lines) or 0, phase == "held" and state.hold or nil
        return {
            titleResolver = deals and TEXT.dealsRunningTitle
                or function() return TEXT.watchRunningTitle(count) end,
            nextResolver = hold ~= nil and own.watchSaying("WatchHoldText", hold) or nil,
        }
    end
    if phase ~= "ready" and phase ~= "stopped" and not (deals and phase == "off") then
        return nil
    end
    local preview = ask("WatchPreview")
    if type(preview) ~= "table" then return nil end
    local refusal = own.watchStartRefusal()
    local said = refusal ~= nil and refusal ~= "none_watchable"
        and own.watchSaying("WatchRefusalText", refusal) or nil
    local model = {}
    if phase == "stopped" then
        local reason = state.lastStop and state.lastStop.reason or nil
        model.titleResolver = TEXT.watchStoppedTitle
        -- The player's own stop needs no reason under the title.
        if reason ~= "player" then
            model.becauseResolver = own.watchSaying("WatchStopText", reason)
        end
        model.nextResolver = said
        if state.barred then
            -- Nothing starts it again before /reload: the sentence says so.
            model.variant = "refused"
            model.nextResolver = own.watchSaying("WatchRefusalText", "barred")
        end
        return model
    end
    if deals then
        -- Nothing ticked is said alone, in the title's place.
        if refusal == "none_ticked" then return { becauseResolver = said } end
        return { titleResolver = TEXT.dealsReadyTitle, becauseResolver = said }
    end
    local lines = tonumber(preview.lines) or 0
    local spend = tonumber(preview.spendCopper)
    model.titleResolver = function() return TEXT.watchReadyTitle(lines) end
    model.becauseResolver = said
    if lines == 0 then
        -- Items are listed, and each is refused for its own reason, said in its editor: the
        -- sentence stands alone in the title's place, folded as a body sentence folds.
        model.titleResolver, model.becauseResolver = nil, TEXT.watchNoneWatchable
        model.nextResolver = said
    end
    -- The bound is every watched item's max price: with one that has none there is no
    -- total to state, and the list's Max price column shows which.
    if lines > 0 and spend ~= nil and (tonumber(preview.openLines) or 0) == 0 then
        model.nextResolver = function() return TEXT.watchSpend(spend) end
        model.spendSaid = true
    end
    return model
end

-- Watch's view in the idle pane: answers whether it stands there.
function own.paintWatchIdle(detail)
    local model = own.watchModel()
    setShown(detail.watchSpendHover, type(model) == "table" and model.spendSaid == true)
    if model == nil then return false end
    call(detail.state, "Set", model.variant or "empty", model)
    setShown(detail.state, true)
    return true
end

-- Not this one, over Watch's own listing on `task`, while it is the press's first stage.
function own.watchDismissFor(detail, task)
    local hit = own.watchHit
    if type(hit) ~= "table" or type(task) ~= "table" or hit.taskUid ~= task.taskUid then
        return nil
    end
    local stage = call(detail.buyCommodity, "Stage")
    if type(stage) == "number" and stage > 1 and call(detail.bar, "Primary") == detail.buyCommodity then
        return nil
    end
    if own.watchBuying(detail, task.taskUid) then return nil end
    return detail.watchDismiss
end

-- Whether the purchase over Watch's listing on line `uid` is on its way (the press waits
-- on the game, or the lane observes its attempt): the listing is no longer the player's
-- to let go.
function own.watchBuying(detail, uid)
    local phase = call(call(detail.bar, "Primary"), "Phase")
    return phase == "pending" or phase == "blizzard_confirm"
        or (watch ~= nil and watch.taskUid == uid)
end

-- "far" where the listing's unit price is at or under a third of the market value this
-- install holds for the item, "no_market" where it holds none (a min buyout alone is no
-- market value), else nil. Words only: no held figure reaches the pane.
function own.farBelow(task, row)
    if type(task) ~= "table" or type(row) ~= "table" or task.deal then return nil end
    local quote = own.editorQuote
    if own.editorQuotePaint ~= paintCount or own.editorQuoteItem ~= task.taskUid then
        quote = own.lineQuote(task)
    end
    local market = type(quote) == "table" and tonumber(quote.market) or nil
    if market == nil or market <= 0 then return "no_market" end
    local unit = tonumber(row.perAuctionCopper)
    if unit == nil then
        local count, total = tonumber(row.count), tonumber(row.buyoutCopper)
        if count == nil or count <= 0 or total == nil then return nil end
        unit = math.floor(total / count)
    end
    local divisor = tonumber(BBB.AHW_FAR_BELOW_DIVISOR) or 3
    if unit < 0 or unit > (2 ^ 53) / divisor then return nil end
    if unit * divisor <= market then return "far" end
    return nil
end

-- Watch's words over a reading it found, kept with the reading after Watch stops.
function own.paintWatchWords(detail, task, row)
    if not own.watchOffered() or type(snapshot) ~= "table" or snapshot.watch ~= true
        or snapshot.taskUid ~= task.taskUid then
        return
    end
    -- The listing on screen and its row's Found say the rest; the editor's own line, where it
    -- says no price is held, says that once.
    local verdict = own.farBelow(task, row)
    if verdict == "no_market" and shownFlag(detail.noMarket) then return end
    local words = (verdict == "far" and TEXT.watchFarBelow)
        or (verdict == "no_market" and TEXT.watchNoMarket) or nil
    if words == nil then return end
    detail.outcome:SetResolver(words)
    setShown(detail.outcome, true)
end

-- A watch line no search of its item alone can serve (a gear line naming no variant, or a
-- variant this addon does not know): the line's own reason, else nil.
function own.watchLineUnsearchable(detail, task)
    if detail._kind ~= "watch" or not own.watchOffered() or task.deal then return nil end
    local verdict = ask("WatchLineVerdict", task.taskUid)
    if verdict == "needs_version" or verdict == "version_unknown" then
        return own.WATCH_REASONS[verdict]
    end
    return nil
end

-- The line under a watch item's max price, the first that applies: while Watch runs, that
-- it left the session (that its list is fixed is the header's, beside Stop); before a
-- Start, why Watch would not take it. A missing max price and an item bought in full are
-- the bar's to say, and an item Start would take says nothing.
function own.paintWatchLine(detail, task)
    local row = detail.watchLineRow
    if row == nil or row.hint == nil or not own.watchOffered() then return end
    local key = task.taskUid
    local state = ask("WatchState")
    local said = nil
    if type(state) == "table" and state.running == true then
        local word, refused, why = ask("WatchLineStatus", key)
        if word == "changed" or word == "unconfirmed" then
            said = own.watchSaying("WatchRefusalText", word)
        elseif word == "blocked" then
            -- Why the listing its latest search found was not offered: the lane's clause,
            -- standing alone here, so as a sentence (ASCII only).
            local clause = own.watchSaying("AHBuyRefusalText", refused, why)
            said = function()
                local text = clause():gsub("^%l", string.upper)
                if text ~= "" and not text:find("[%.!?]$") then text = text .. "." end
                return text
            end
        end
    else
        local verdict = ask("WatchLineVerdict", key)
        if verdict ~= nil and verdict ~= "done" and verdict ~= "changed" then
            said = own.watchSaying("WatchRefusalText", verdict)
        end
    end
    if said == nil then
        clearLabel(row.hint)
        setShown(row, false)
        return
    end
    setResolver(row.hint, said)
    setShown(row, true)
end

-- After a delivery that arrives or a scan that is stored every held price is read again: for a
-- mount on screen at the next frame's repaint, which searches nothing, for any other at its next
-- show. Registered at the first use of a held price and as a house first opens: the scan's notice
-- is of a file loaded after this one.
function own.pricesMoved()
    if own.dropYards ~= nil then own.dropYards() end
    own.fillLeft = nil
    if anyViewVisible() then scheduleRefresh() end
end

function own.hearPrices()
    if own.pricesHeard then return end
    own.pricesHeard = true
    ask("RegisterPriceSourcesListener", own.pricesMoved)
    ask("RegisterScanSnapshotListener", own.pricesMoved)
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
            -- Heard only while a mount is on screen (own.syncItemInfo): the first one
            -- after the last mount went lets go of the event, and the mounts repaint
            -- when they show, with every name the client has learnt since.
            if not anyViewVisible() then
                own.syncItemInfo(false)
                return
            end
            -- Only an item a row shows repaints, and a burst costs one repaint (rule 8).
            local id = tonumber(first)
            if own.nameHeard ~= nil then own.nameHeard(id) end
            if id == nil or provider.itemSet[id]
                or (own.watchProvider ~= nil and own.watchProvider.itemSet[id]) then
                scheduleRefresh()
            end
            return
        end
        if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
            own.gateSent()
            return
        end
        if event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY"
            or event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
            -- The gate reopened (or let a message go): a press it held is drawn again.
            if own.held then
                own.held = nil
                scheduleRefresh()
            end
            return
        end
        if OUTCOME_EVENTS[event] then
            if watch ~= nil then
                scheduleObserve(0)
            elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
                own.noteHandPurchase(first)
            end
            return
        end
        if event == "AUCTION_HOUSE_SHOW" then
            -- The house opened: an item id the choke refused while it was shut is asked
            -- again on the NEXT frame (the choke sees the house open only after every
            -- handler of this event ran), for a mount on screen only.
            visitEpoch = visitEpoch + 1
            own.runRefusal = nil
            own.hearPrices()
            own.openPurse = playerMoney()
            -- What the last visit's walk held, or a purchase of it heard after its close
            -- said, is not this visit's; a mount in view comes into it (own.noteSight).
            notice, own.walkRead, own.sighted = nil, nil, false
            if anyViewVisible() then scheduleRefresh() end
            return
        end
        if event == "AUCTION_HOUSE_CLOSED" then
            visitEpoch = visitEpoch + 1
            own.housesClosed = own.housesClosed + 1
            own.runRefusal = nil
            own.unheldYes, own.fillYes = nil, nil
            -- The Watch tab's last add or refusal was about this visit.
            own.watchSay(nil)
            -- The game's refusal of Buy next was this visit's: the next one offers the
            -- try press again.
            if type(UI.ForgetMechanismRefusal) == "function" then
                UI.ForgetMechanismRefusal("buy")
            end
            -- The dock's held height is the visit's: the next visit measures afresh.
            for _, view in ipairs(views) do
                view.compactLatch, view.compactDeclared = nil, nil
            end
            -- The visit ended, so the listing table describes nothing (section 9.2G),
            -- and a stop drawn over that reading goes with it.
            dropSnapshot()
            abandonReviews(nil)
            -- Complete purchase standing over the visit goes with it, handed back once.
            if own.updatedClient() then own.releaseStanding(nil) end
            notice = nil
            searchingUid = nil
            own.handOn, own.heldReading, own.walkRead = nil, nil, nil
            own.lap, own.lostUid, own.lostQueued = nil, nil, nil
            own.readings, own.displaced, own.wholeLost, own.passed = {}, {}, {}, {}
            own.leftAlone, own.looked, own.wentRound = {}, nil, nil
            -- THE RUN'S REAL END-OF-VISIT EDGE: this registration is OURS (rule 4),
            -- and it is what ends the run on every flavor.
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
        "ITEM_PURCHASED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
        "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
        "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
        "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    listener = frame
    return frame
end

-- GET_ITEM_INFO_RECEIVED, the client's busiest item event, is heard only while a mount
-- is on screen: registered by the refresh that paints one, let go on the first event
-- after the last one went (the mounts are marked dirty, so each repaints on its show).
function own.syncItemInfo(wanted)
    local frame = listener
    if frame == nil or own.itemInfoHeard == wanted then return end
    local method = wanted and frame.RegisterEvent or frame.UnregisterEvent
    if type(method) ~= "function" then return end
    if pcall(method, frame, "GET_ITEM_INFO_RECEIVED") then own.itemInfoHeard = wanted end
    if not wanted then
        for _, view in ipairs(views) do view.dirty = true end
    end
end

ensureListener()

-- The `/bbb verify` row for the read-only `shopping` family (Actions.lua), registered at
-- load so a client whose TOC lists this file reads the surface available. The surface's
-- row only: purchases run through the `buy` family's adapter. pcall'd: the registry
-- raises on a second registration.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "shopping")
end

-- What is coming in the mail moved: the stock line says it, while a mount shows.
if type(BBB.BoughtWatch) == "function" then
    pcall(BBB.BoughtWatch, BBB, function()
        if anyViewVisible() then scheduleRefresh() end
    end)
end

-- The Watch tab's two switches are the Settings page's own cells: a change made on either
-- repaints the other, while the tab is on screen.
if type(BBB.OnPreferenceChanged) == "function" then
    pcall(BBB.OnPreferenceChanged, BBB, function(id)
        if (id == "watch.sound" or id == "chat.watch" or id == "sound")
            and own.watchViewVisible() then
            scheduleRefresh()
        end
    end)
end

-- ── The names UI/ShoppingFrames.lua shares ──────────────────────────────────
--
-- One private table, taken off BBB by that file as it loads, right after this one.
-- Every name in it is fixed by the end of this file's load; the session state is never
-- in it, so a function that reads or writes the state lives in this file.
BBB._shoppingShared = {
    LAYOUT = LAYOUT, TEXT = TEXT, COLS = COLS, DIFF = DIFF, ACK = ACK,
    call = call, ask = ask, themeSpace = themeSpace,
    setResolver = setResolver, clearLabel = clearLabel, clearBlock = clearBlock,
    setShown = setShown, shownFlag = shownFlag,
    own = own, views = views, provider = provider, refillProvider = refillProvider,
    bindItem = bindItem, isLocal = isLocal, taskByUid = taskByUid,
    notePlanSequence = notePlanSequence, ackPromptLive = ackPromptLive,
    viewIsVisible = viewIsVisible, mountBuyConfirm = mountBuyConfirm,
    setBandRows = setBandRows, unitOf = unitOf, stacksAt = stacksAt,
    releaseBuy = releaseBuy, setSecondary = setSecondary, stopFor = stopFor,
    paintView = paintView, paintTitle = paintTitle, mirrorSelection = mirrorSelection,
    bindLatePainters = bindLatePainters,
    bindFrames = function(frames)
        fitPress, lineRow, fitColumns = frames.fitPress, frames.lineRow, frames.fitColumns
        fillBand, clearDetail = frames.fillBand, frames.clearDetail
        paintStopOn = frames.paintStopOn
    end,
}
