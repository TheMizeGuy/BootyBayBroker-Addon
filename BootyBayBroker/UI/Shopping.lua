-- Shopping: the buy pane over the synced plan's tasks (read-only) and the player's own lists, with
-- everything that touches the session's state. The frames that need none of it are in
-- UI/ShoppingFrames.lua.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A function, called when a text is drawn: the locale table does not exist yet at load.
local label = BBB.LocaleLabel

-- Set by `bindFrames` when UI/ShoppingFrames.lua loads.
local fitPress, lineRow, fitColumns, fillBand, clearDetail, paintStopOn

-- ── Named quantities ────────────────────────────────────────────────────────

-- At most this many listings are drawn, however many the search returned; fewer in a short pane.
UI.SHOPPING_LISTING_ROWS = 5

-- The list's width, and the bounds between which it gives way to the detail pane or takes what that
-- can spare.
UI.SHOPPING_LIST_WIDTH = 320
UI.SHOPPING_LIST_MIN_WIDTH = 260
UI.SHOPPING_LIST_MAX_WIDTH = 480

-- A pane too narrow for the list and this together uses the compact layout.
UI.SHOPPING_DETAIL_MIN_WIDTH = 380

-- Also the list's height before its pane is measured: at zero it would draw no row.
UI.SHOPPING_LIST_HEIGHT = 320

-- The quantity and status columns are measured from their words, between these bounds. When room
-- runs out the Max price column goes first, then the item narrows to its floor, then the status to
-- `SHOPPING_LIST_STATUS_KEEP`, then the quantity goes. The status stays, since it carries the row's
-- warning.
UI.SHOPPING_LIST_QTY_WIDTH = 84
UI.SHOPPING_LIST_QTY_MIN_WIDTH = 40
UI.SHOPPING_LIST_STATUS_WIDTH = 72
UI.SHOPPING_LIST_STATUS_KEEP = 92
UI.SHOPPING_LIST_STATUS_MAX_WIDTH = 120
-- The icon and about a dozen letters; at 104 a 320-wide list still fits a quantity and the widest
-- status.
UI.SHOPPING_LIST_ITEM_MIN_WIDTH = 104
-- Added to the list's column gap of 4, and taken from the item column.
UI.SHOPPING_LIST_STATUS_INSET = 4

UI.SHOPPING_LIST_ROW_HEIGHT = 20

-- The narrowest the detail pane is ever drawn, which is the dock's inner width. A pane that cannot
-- hold it beside the list's floor stacks the detail under the list.
UI.SHOPPING_COMPACT_WIDTH = 356
UI.SHOPPING_WIDE_MIN_WIDTH = UI.SHOPPING_LIST_MIN_WIDTH + 8 + UI.SHOPPING_COMPACT_WIDTH

UI.SHOPPING_COMPACT_MIN_HEIGHT = 300
UI.SHOPPING_COMPACT_LIST_ROWS = 5

-- The dock keeps one height for a whole visit, so a selection never resizes it or slides the list
-- under the pointer. It starts at this, the height of a line being bought, grows to the tallest
-- state measured, and stays within `own.dockRoom`.
UI.SHOPPING_COMPACT_DETAIL_BUDGET = 430

-- The listing table's columns, left to right: what fits side by side in the dock's 356 px.
UI.SHOPPING_COLUMNS = { "quantity", "unitPrice", "total" }

-- ── Layout metrics ──
local LAYOUT = {
    TITLE_HEIGHT = 24,
    ITEM_HEIGHT = 24,
    ITEM_ICON = 20,
    LINE_HEIGHT = 20,
    -- Where the second line of a folded row starts.
    SECOND_LINE = 18,
    FOLDED_HEIGHT = 36,
    PRESS_HEIGHT = 24,
    BAND_TITLE_HEIGHT = 16,
    BAND_HEAD_HEIGHT = 18,
    BAND_ROW_HEIGHT = 20,
    -- Room under the band's last row.
    BAND_FOOT = 4,
    STATE_HEIGHT = 72,
    -- The run strip. Wide, it is as tall as the action bar's two rows, so the presses along the
    -- pane's foot line up. Compact, the press is in the header and the strip shows only the run's
    -- sentence and bar.
    STRIP_WIDE_HEIGHT = 48,
    STRIP_LINE_HEIGHT = 14,
    STRIP_BAR_HEIGHT = 4,
    PRESS_PADDING = 12,
    COMPACT_BAND_ROWS = 3,
}

-- ── Client and shell reads ──

local Surface = UI.Surface
local call, themeSpace = Surface.call, Surface.themeSpace

-- Unlike `Surface.ask`, this returns a fourth answer: the `cause` of a plan refusal.
local function ask(name, a, b, c)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value, second, third, fourth = pcall(fn, BBB, a, b, c)
    if not ok then return nil end
    return value, second, third, fourth
end

-- Whether this is Retail or WoW Forever, the clients new features reach (own.updatedClient).
local function updatedClient()
    local version = ask("GetGameVersion")
    return version == "retail" or version == "forever"
end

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

-- `GetTime`, because UI/Confirm.lua subtracts these stamps from its own `GetTime` read.
-- `GetTimePreciseSec` counts from another start, so mixing the two would make every reading look
-- stale.
local function frameNow()
    local get = _G.GetTime
    if type(get) == "function" then
        local ok, value = pcall(get)
        if ok and type(value) == "number" then return value end
    end
    -- Without `GetTime` the confirm button skips its age check, so this clock is only compared with
    -- itself.
    local precise = _G.GetTimePreciseSec
    if type(precise) == "function" then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    return 0
end

local function playerMoney()
    local get = _G.GetMoney
    if type(get) ~= "function" then return nil end
    local ok, value = pcall(get)
    value = ok and BBB.PlainValue(value) or nil
    return type(value) == "number" and value or nil
end

-- ── The sentences ──
-- Each key sits beside its English text in a direct call, the only shape the scanner in
-- `test_locales.lua` reads.

local TEXT = {}

-- Tables, to keep the main chunk under Lua's limit of 200 locals.
local COLS, DIFF, ACK = {}, {}, {}

-- "In the list", not "on the left": the compact layout puts the list above the pane.
function TEXT.pick()
    return label("SHOP_PICK_A_TASK", "Pick an item in the list to buy it.")
end

function TEXT.pickLine()
    if updatedClient() then
        return label("SHOP_PICK_A_LINE_QTY", "Pick an item to set its quantity and max price.")
    end
    return label("SHOP_PICK_A_LINE", "Pick an item to set its max price or buy it.")
end

-- A state view given no title draws only its glyph.
function TEXT.pickTitle()
    return label("SHOP_PICK_TITLE", "Nothing selected")
end

-- The navigation rail's word for this section.
function TEXT.title()
    return label("UI_NAV_SHOPPING", "Shopping")
end

function TEXT.searching()
    -- The search is still waiting behind our own whole-market scan.
    if ask("AHScanHoldsHouse") == true then return ask("AHReadyText", "throttled") or "" end
    return label("SHOP_SEARCHING", "searching the auction house…")
end

-- The words Auctioning and Cancel scan use for the same moment.
function TEXT.houseClosedTitle()
    return label("AUC_TITLE_CLOSED", "Auction house closed")
end

-- A neutral auction house refuses the task outright.
function TEXT.notAtThisHouse()
    return label("SHOP_TITLE_NOT_HERE", "Not at this house")
end

-- The player sees pages from one; the buy code counts from zero.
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

-- The plan's limit on the whole purchase.
function TEXT.ceilingLabel()
    return label("SHOP_CAP_TOTAL_LABEL", "Max total")
end

function TEXT.overCeiling(ceiling)
    return BBB.FormatLabel("SHOP_OVER_CEILING",
        "no listing fits the %s you set for the whole purchase", moneyText(ceiling) or "")
end

-- Only part of the listings was read, and a smaller stack in the rest may fit.
function TEXT.overCeilingSample(ceiling)
    return BBB.FormatLabel("SHOP_OVER_CEILING_SAMPLE",
        "no listing checked so far fits the %s you set for the whole purchase",
        moneyText(ceiling) or "")
end

-- ── The player's own lists ──
-- No sentence here sends the player to the website or says that the list goes anywhere.

function TEXT.allLists() return label("SHOP_PICK_ALL_LISTS", "All lists") end
function TEXT.syncedLists() return label("SHOP_PICK_SYNCED", "Synced lists") end

function TEXT.pickEntry(name, count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_PICK_ENTRY_ONE", "%s (%d item)", name, count)
    end
    return BBB.FormatLabel("SHOP_PICK_ENTRY", "%s (%d items)", name, count)
end

function TEXT.defaultListName() return label("SHOP_LIST_DEFAULT_NAME", "Shopping list") end
function TEXT.nameLabel() return label("SHOP_LIST_NAME_LABEL", "List name") end

-- Shown on the header, because the picker whose order changed is closed during the press.
function TEXT.moved(name, position, count)
    return BBB.FormatLabel("SHOP_LIST_MOVED", "%s is now list %d of %d.", name, position,
        count)
end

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

-- How many of an item, as the finder's rows and the sentences about an amount typed say it.
function TEXT.counted(qty, itemName)
    return BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", qty, itemName)
end

-- An amount typed for an item the list already holds is its line's Quantity from then on.
function TEXT.amountSet(itemName, listName, qty)
    return BBB.FormatLabel("SHOP_ITEM_AMOUNT_SET", "Set %s on %s to %d.", itemName, listName, qty)
end

-- Adding an item the list already holds raises that line's quantity.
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

-- Starts with a capital: it stands on a line of its own.
function TEXT.alsoOn(name)
    return BBB.FormatLabel("SHOP_LINE_ALSO_ON", "Also on %s", name)
end

-- The full set is on the line's hover (`own.hoverAlsoOn`).
function TEXT.alsoOnMore(name, more)
    return BBB.FormatLabel("SHOP_LINE_ALSO_ON_MORE", "Also on %s and %d more", name, more)
end

function TEXT.qtyLabel() return label("SHOP_EDIT_QTY", "Quantity") end
function TEXT.capEditLabel() return label("SHOP_EDIT_CAP", "Max price each") end
function TEXT.noCapPlaceholder() return label("SHOP_EDIT_CAP_NONE", "None yet") end
function TEXT.anyPrice() return label("SHOP_WATCH_ANY_PRICE", "Any price") end
function TEXT.capEmpty()
    return label("SHOP_EDIT_CAP_EMPTY", "Press Enter to save with no max price.")
end

function TEXT.capInvalid()
    local example = ask("FormatMoney", 124000) or "12g 40s"
    -- Retail and WoW Forever save a readable price while it is typed, so no Enter is asked for.
    local version = ask("GetGameVersion")
    if version == "retail" or version == "forever" then
        return BBB.FormatLabel("SHOP_EDIT_CAP_TYPE", "Type a price like %s.", example)
    end
    return BBB.FormatLabel("SHOP_EDIT_CAP_INVALID", "Type a price like %s, then press Enter.",
        example)
end
-- The list store's own words for the same refusal.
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

TEXT.capBasis = {
    manual = function() return label("SHOP_CAP_BASIS_MANUAL", "your price") end,
    market = function() return label("SHOP_CAP_BASIS_MARKET", "from market value") end,
    buyout = function() return label("SHOP_CAP_BASIS_BUYOUT", "from min buyout") end,
    -- Copied from a synced list; the age is that of the synced price.
    synced = function() return label("SHOP_CAP_BASIS_SYNCED", "from your synced list") end,
    -- Written by the Market's "Shop these": the market value less the auction house's cut and the
    -- minimum profit.
    deal = function() return label("SHOP_CAP_BASIS_DEAL", "from a deal") end,
}

function TEXT.localCapSource(basis, age)
    local word = (TEXT.capBasis[basis] or TEXT.capBasis.manual)()
    if type(age) ~= "string" or age == "" then return word end
    return BBB.FormatLabel("SHOP_CAP_SET_AGE", "%s · set %s", word, age)
end

-- AHBuy.lua refuses with the same key; change both together.
function TEXT.noCapYet()
    return label("SHOP_BUY_CAP_MISSING", "Set a max price for this line first.")
end

-- The player never held the gold, as opposed to having spent it since the search.
function TEXT.fundsShortTitle()
    return label("SHOP_FUNDS_SHORT_TITLE", "Not enough gold")
end

function TEXT.draftPending()
    return label("SHOP_BUY_DRAFT", "Press Enter to save your changes first.")
end

-- Enter was already pressed on this price, so the sentence must not ask for it again.
function TEXT.capRefusedBlock()
    return label("SHOP_BUY_CAP_REFUSED", "Fix the max price in the box first.")
end

-- Why Buy next is greyed when the search found nothing to buy, on the press's hover.
TEXT.idle = {
    noneAtMax = function()
        return label("SHOP_BUY_NONE_AT_MAX", "Nothing is listed at your max price.")
    end,
    partial = function()
        return label("SHOP_BUY_PARTIAL", "The search read only part of the listings and found"
            .. " nothing to buy. Search again.")
    end,
    overCeiling = function()
        return label("SHOP_BUY_OVER_CEILING",
            "No listing fits your max total for the whole purchase.")
    end,
    overCeilingSample = function()
        return label("SHOP_BUY_OVER_CEILING_SAMPLE",
            "No listing checked so far fits your max total for the whole purchase.")
    end,
    -- The cheapest price includes units of another of the player's characters, and the game does
    -- not say how many. So nothing is bought at that price or above it.
    heldTier = function()
        return label("SHOP_BUY_HELD_TIER", "Another of your characters is selling at the cheapest"
            .. " price; buy in the auction house's own window or cancel that listing.")
    end,
}

-- `own.TRY_REFUSED` holds the same key and text; it is repeated here for the locale scanner.
function TEXT.tryRefused()
    return label("SHOP_TRY_REFUSED", "The game refused Buy next on this visit; buy in the"
        .. " auction house's own window.")
end

-- Shown while a price rise waits for Complete purchase, beside the row that names both prices.
function TEXT.quoteMoved()
    return label("SHOP_QUOTE_MOVED", "the auction house's price moved; nothing is bought"
        .. " until you press Complete purchase.")
end

-- `seconds` is how long the game may take to answer a purchase that was sent.
function TEXT.buyPending(seconds)
    return BBB.FormatLabel("SHOP_BUY_PENDING", "the game has up to %d seconds to confirm"
        .. " the purchase. Buy next waits until then.", seconds)
end

function TEXT.bought(count, itemName, total)
    return BBB.FormatLabel("SHOP_BOUGHT", "bought %d %s for %s", count, itemName,
        moneyText(total) or "")
end

-- When the gold paid differs from the quote: the amount paid comes first.
function TEXT.boughtCharged(count, itemName, total, quoted)
    return BBB.FormatLabel("SHOP_BOUGHT_CHARGED", "bought %d %s for %s; the auction house"
        .. " quoted %s", count, itemName, moneyText(total) or "", moneyText(quoted) or "")
end

-- AHBuy.lua refuses with the same key; change both together.
function TEXT.lineDone()
    return label("SHOP_BUY_LINE_DONE",
        "Everything on this line is bought. Raise the"
        .. " quantity or press Reset bought.")
end

-- Buying is switched off for this addon release. "Own window" names no tab, because the legacy
-- house calls it Browse and the modern one Buy.
TEXT.releaseOffFallback = "Buying from lists is paused for now; buy in the auction house's"
    .. " own window meanwhile."
function TEXT.releaseOff()
    return label("SHOP_RELEASE_OFF", "Buying from lists is paused for now; buy in the auction"
        .. " house's own window meanwhile.")
end

-- The list's own empty view: on Retail and WoW Forever the box above it makes the first list too.
function TEXT.emptyListNext()
    if updatedClient() then
        return label("SHOP_EMPTY_TYPE", "Type an item in the box above.")
    end
    return label("SHOP_EMPTY_LIST_NEXT",
        "Drag an item onto the list, or shift-click one into the box above it.")
end

-- ── The listing table's column heads ──
-- Words that `UI.ColumnLabel` already has come from there, so a column reads the same in every
-- section.
COLS.text = {
    unitPrice = TEXT.each,
    total = TEXT.total,
    quantity = function() return UI.ColumnLabel("QTY") end,
}

-- A money or number cell given nil draws a muted mark, never a zero that reads as a price.
COLS.kind = { unitPrice = "money", total = "money", quantity = "number" }

-- Money columns are measured instead (`moneyWidth`), so no price is cut short.
COLS.width = { quantity = 40 }

-- ── The list's status words ──
-- Keep each word short: the column is measured from the longest.
COLS.status = {
    not_searched = function() return label("SHOP_STATUS_WAITING", "Not searched") end,
    under_cap = function() return label("SHOP_STATUS_UNDER_CAP", "Under max") end,
    none_at_cap = function() return label("SHOP_STATUS_NONE_AT_CAP", "None at max") end,
    own_only = function() return label("SHOP_STATUS_OWN_ONLY", "Yours only") end,
    partial_sample = function() return label("SHOP_STATUS_PARTIAL", "Partial") end,
    blocked = function() return label("SHOP_STATUS_BLOCKED", "Blocked") end,
    needs_cap = function() return label("SHOP_STATUS_NO_CAP", "No max price") end,
    -- States that a run does not set.
    waiting = function() return label("SHOP_STATUS_WAITING", "Not searched") end,
    searched = function() return label("SHOP_STATUS_SEARCHED", "Searched") end,
    unconfirmed = function() return label("SHOP_STATUS_UNCONFIRMED", "Not confirmed") end,
    skipped = function() return label("SHOP_STATUS_SKIPPED", "Skipped") end,
    bought = function() return label("SHOP_STATUS_BOUGHT", "Bought") end,
    -- Buying is switched off for this addon release; nothing is wrong with the row.
    paused = function() return label("SHOP_STATUS_PAUSED", "Paused") end,
    none_listed = function() return label("SHOP_STATUS_NONE_LISTED", "Nothing listed") end,
}

-- Tone, locale key, English text, and optionally the kit status whose mark is drawn. "Not searched"
-- uses `info`, because the muted mark is a hyphen that reads as a dash between two numbers.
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
    none_listed = { "muted", "SHOP_STATUS_NONE_LISTED", "Nothing listed" },
}

-- Uses the column's own `measure` when the List passes one, else counts characters. `words` is
-- another list's vocabulary (Watch's).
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

-- 999/999 is the most a line holds in practice.
function COLS.widestQty()
    return TEXT.listQuantity(999, 999)
end

function TEXT.runDone()
    return label("SHOP_RUN_DONE", "Every item on the list has been searched.")
end

function TEXT.skipped()
    return label("SHOP_SKIPPED", "Skipped. A later list can bring it back.")
end

function TEXT.runProgress(searched, total)
    return BBB.FormatLabel("SHOP_RUN_PROGRESS", "%d of %d searched", searched, total)
end

-- Where Watch reads the house for deals: the category in the client's own word, and its page.
function TEXT.watchPage(category, page)
    return BBB.FormatLabel("SHOP_WATCH_PAGE", "%s, page %d", category, page)
end

-- Seconds to one decimal, in the client's own decimal mark.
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

-- Of a stop with no end in sight; a limit that passes by itself is counted down (own.limitDue).
function TEXT.runThrottled()
    -- Our own market scan holds the searches until it ends or the player pauses it.
    if type(UI.SweepHold) == "table" and UI.SweepHold.which() ~= nil then return UI.SweepHold.title() end
    -- With searches left, or no limit per visit, another search is using the auction house. A visit's
    -- spent searches come back only when it is reopened.
    local spent, _, remaining = ask("WorkflowSearchBudget")
    if type(spent) == "number" and remaining ~= 0 then
        return label("SHOP_RUN_THROTTLED_BUSY",
            "The auction house is busy. Run the list again in a moment.")
    end
    return label("SHOP_RUN_THROTTLED_VISIT", "No searches left this visit. Close and reopen the"
        .. " auction house to continue.")
end

function TEXT.quantity(done, wanted)
    return BBB.FormatLabel("SHOP_QTY_PROGRESS", "%d of %d", done, wanted)
end

function TEXT.listQuantity(done, wanted)
    return BBB.FormatLabel("SHOP_LIST_QTY", "%d/%d", done, wanted)
end

function TEXT.stock(count)
    return BBB.FormatLabel("SHOP_STOCK_HAVE", "%d in your bags and bank", count)
end

-- What waits in this character's mailbox, goods bought and not collected among it (BBB:CraftMailCount),
-- beside the stock. It lowers no purchase by itself: only what the player takes off as held does.
function TEXT.inMail(count)
    return BBB.FormatLabel("SHOP_IN_MAIL", "%d in the mail", count)
end

function TEXT.stockLine(stock, coming)
    if (coming or 0) <= 0 then return TEXT.stock(stock) end
    if (stock or 0) <= 0 then return TEXT.inMail(coming) end
    return TEXT.stock(stock) .. BBB.JoinSeparator() .. TEXT.inMail(coming)
end

function TEXT.subtract(count) return BBB.FormatLabel("SHOP_SUBTRACT_HELD", "Subtract %d", count) end
function TEXT.haveEnough() return label("SHOP_ALREADY_STOCKED", "I have enough") end
function TEXT.subtractHint()
    return label("SHOP_SUBTRACT_HELD_HINT", "What is in your bags, bank and mail. The quantity stays.")
end

-- What is left after the player chose to count their stock. Only `TEXT.quantity` decides that a
-- line is complete.
function TEXT.remaining(count)
    return BBB.FormatLabel("SHOP_REMAINING", "%d still wanted", count)
end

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

-- The question when a max price is far above the price the addon holds for the item. The first line
-- has no price in it, so it fits the bar's two lines, and the price stands on its own line so its
-- coins stay together. With `offer`, the price in question is the listing's own.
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

-- The same question for a line with no max price, about the dearest unit it would buy. With
-- `spread`, the addon holds no price and compares with the cheapest unit listed, or with `began`,
-- the price this session's buying of the item started at.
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

-- Shown when the purchase spans more than one price.
function TEXT.fillUpTo(copper)
    return BBB.FormatLabel("SHOP_FILL_UP_TO", "up to %s each", moneyText(copper) or "")
end

-- Shown when the press stops at a price step (`fillStep` in AHBuy.lua): how many units are left,
-- and what they start at.
function TEXT.fillRest(count, copper)
    return BBB.FormatLabel("SHOP_FILL_REST", "%d more from %s", count, moneyText(copper) or "")
end

-- Why the purchase needs a press of its own: its dearest unit against the price held for the item,
-- or its share of the player's gold.
function TEXT.fillDear(percent, basis)
    if basis == "buyout" then
        return BBB.FormatLabel("SHOP_FILL_DEAR_BUYOUT", "%d%% of min buyout", percent)
    end
    return BBB.FormatLabel("SHOP_FILL_DEAR_MARKET", "%d%% of market value", percent)
end
function TEXT.fillHalfGold() return label("SHOP_FILL_HALF_GOLD", "over half your gold") end
-- The greyed press while a merchant sells the item for less (`own.MERCHANT_SELLS`).
function TEXT.merchantSells()
    return label("SHOP_BUY_MERCHANT", "A merchant sells it for less.")
end
-- Or what one may cost before the craft the line was written for brings nothing.
function TEXT.fillCraftStops(copper)
    return BBB.FormatLabel("SHOP_FILL_CRAFT_STOPS", "the craft stops paying at %s each", moneyText(copper) or "")
end
-- What making it costs this character, where that is less.
function TEXT.fillMake(copper, count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_FILL_MAKE_ONE", "you can make it for %s", moneyText(copper) or "")
    end
    return BBB.FormatLabel("SHOP_FILL_MAKE", "you can make them for %s each", moneyText(copper) or "")
end
function TEXT.fillMerchant(copper)
    return BBB.FormatLabel("SHOP_FILL_MERCHANT", "%s each at a merchant", moneyText(copper) or "")
end

-- The same question when the addon holds no price for the item.
function TEXT.capUnheld(cap)
    return BBB.LocaleLabel("SHOP_ACK_CAP_UNHELD_WHY",
        "the addon has no price for this item to compare your max price with:") .. "\n"
        .. BBB.FormatLabel("SHOP_ACK_CAP_UNHELD_FIGURE", "%s each.", moneyText(cap) or "")
end

-- Until the auction house quotes, the addon holds only its own estimate, and only the quote can be
-- paid. The two must read differently.
function TEXT.quoteServer(quantity, total, seconds)
    local money = moneyText(total) or ""
    if seconds == nil then
        -- Some clients have no `GetQuoteDurationRemaining`; the quote still runs out, so do not
        -- print "0 s left".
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

-- The bar still shows this total, so say that the quote ran out.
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

-- `detail` carries both prices when the quote has risen.
function TEXT.quoteBlocked(reason, detail)
    local text = ask("AHBuyRefusalText", reason, detail)
    if type(text) == "string" and text ~= "" then return text end
    return label("SHOP_QUOTE_WAITING", "waiting for the auction house to price this")
end

-- ── Clearing a region ──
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

-- The base id and random-suffix id from an `itemKey` of `i:<id>` or `i:<id>:<suffix>`. Never drop
-- the suffix: the purchase could then take any version of the item under the max price.
local function itemIdOf(action)
    if type(action) ~= "table" or type(action.itemKey) ~= "string" then return nil end
    local id, suffix = action.itemKey:match("^i:(%d+):(%d+)$")
    if id == nil then id = action.itemKey:match("^i:(%d+)$") end
    return tonumber(id), tonumber(suffix)
end

-- ── The task list, read once per plan ──
-- One paint asks for it several times.
local memo = { tasks = nil, byUid = nil, itemIds = nil }

-- The plan hands out a buy task's action only while the auction house is open, so a refusal is
-- remembered only until the house opens or closes.
local visitEpoch = 0

-- `own.filter` is the list on screen: `all`, `synced` or `local:<id>`. Shared state lives in `own`
-- because the main chunk is close to Lua's limit of 200 locals.
local own = { filter = "all", viewCache = nil, generationSeen = nil, pendingUids = {},
    sweepWatch = {}, housesClosed = 0, passed = {}, wholeLost = {} }

-- Moves when the auction house closes, so a view opened just before the house belongs to that
-- visit.
function own.visitNow() return own.housesClosed end

local function invalidateTasks()
    memo.tasks, memo.byUid, memo.itemIds, own.viewCache = nil, nil, nil, nil
end
own.forgetRows = invalidateTasks

-- ── The two sources ──
-- A line of the player's own list is shaped like a plan task: `taskUid` is its line key
-- (`L<list>.<line>`), `revision` its edit count, `progress` its bought count. An item on both stays
-- two rows, since summing them would count the plan's purchases as the player's.

-- The same filter as AHBuy.lua's check, so every row shown can be bought. The rows are the plan's own
-- records, shared with its other readers, so `source`, `scope` and `listKey` must stay names that
-- none of those uses.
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
    -- A line for one version of an item needs the version table (WoW Forever); without it the line
    -- is hidden.
    local versions = own.versionLines()
    -- `scope` is where the row is listed: the Shopping lists, or Watch's own list (WoW Forever).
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
                    suffix = line.suffix, retailKey = line.retailKey,
                    -- A phrase on Watch's list names no item: its row is titled with it.
                    phrase = line.phrase,
                    title = line.phrase ~= nil and ('"%s"'):format(line.phrase) or nil,
                    requestedQty = line.qty,
                    progress = { qty = line.bought, requestedQty = line.qty },
                    remaining = line.remaining,
                    capCopper = line.capCopper,
                    capBasis = line.capBasis,
                    capSetAt = line.capSetAt,
                    origin = line.origin,
                    others = list.others,
                }
            end
        end
    end
    for _, list in ipairs(own.lists()) do add(list, "shopping") end
    local watching = own.watchList()
    if watching ~= nil then add(watching, "watch", "watch") end
    own.addDealRow(out)
    own.addFeedRows(out)
    -- What each line had bought as the lists were first read this session: past it, what it bought since, which
    -- is meant for that line (own.boughtSince).
    if own.boughtBefore == nil and #out > 0 then
        own.boughtBefore = {}
        for _, row in ipairs(out) do own.boughtBefore[row.taskUid] = row.progress.qty end
    end
    for _, row in ipairs(out) do
        if row.progress.qty < (own.boughtBefore[row.taskUid] or 0) then own.boughtBefore[row.taskUid] = 0 end
    end
    return out
end

-- The deal Deals (WoW Forever) shows, or what a phrase of Watch's list found (`phrase`), a row of
-- the Watch tab's own: one auction of one item and version, bounded by the listing's own price;
-- never a line of Watch's list.
function own.addDealRow(out)
    if not own.watchOffered() then return end
    local line = ask("WatchDealLine")
    if type(line) ~= "table" or type(line.key) ~= "string" or type(line.deal) ~= "table" then
        return
    end
    out[#out + 1] = { source = "local", kind = "buy", scope = "watch", deal = true,
        phrase = line.deal.phrase,
        taskUid = line.key, revision = line.rev, listId = 0, listName = line.listName,
        listKey = "watch", itemId = line.itemId, suffix = line.suffix,
        requestedQty = line.qty, progress = { qty = line.bought, requestedQty = line.qty },
        remaining = line.remaining }
end

-- ── The Deals and Upgrades tabs' rows (UI/HouseFeeds.lua, Retail and WoW Forever) ──
--
-- Each tab is a feed, whose `offers` each hold the key of a line in memory (BBB:ShoppingHoldLine).
-- An offer is bought as a list's line is, but belongs to no list; the feed's `judge` says whether
-- the listings read still are what the row offers, as a reading lands and again inside the click.
-- `leftAt` is the line each tab had picked when another's row took the selection, and `FEED_PASSES`
-- how many rows in a row a walk may pass.
own.feeds, own.leftAt, own.FEED_PASSES = {}, {}, 5

function own.addFeedRows(out)
    for _, feed in ipairs(own.feeds) do
        for _, offer in ipairs(feed.offers) do
            local line = ask("ShoppingLocalLine", offer.key)
            if type(line) == "table" then
                out[#out + 1] = { source = "local", kind = "buy", scope = feed.id, feed = feed,
                    offer = offer, deal = feed.bounded, taskUid = line.key, revision = line.rev,
                    listId = 0, listKey = feed.id, itemId = line.itemId, suffix = line.suffix,
                    retailKey = line.retailKey,
                    requestedQty = line.qty,
                    progress = { qty = line.bought, requestedQty = line.qty },
                    remaining = line.remaining, capCopper = line.capCopper,
                    capBasis = line.capBasis, origin = line.origin }
            end
        end
    end
end

-- The mount a row is listed on: "shopping", "watch" for a line of Watch's own list, or its feed's tab.
function own.scopeOf(task)
    return type(task) == "table" and task.scope or "shopping"
end

local function scopedTasks()
    -- Rebuilds the rows after a write to the player's lists, so a line just added can be selected
    -- in the same press.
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
-- order: never a line of Watch's list, nor a feed's.
local function viewRows()
    local rows = scopedTasks()
    local filter = own.filter
    local held = own.viewCache
    if held ~= nil and held.source == rows and held.filter == filter then
        return held.rows
    end
    local out = {}
    for _, task in ipairs(rows) do
        if task.scope == "shopping" and (filter == "all" or task.listKey == filter) then
            out[#out + 1] = task
        end
    end
    own.viewCache = { source = rows, filter = filter, rows = out }
    return out
end

-- The rows line `task` stands among, in the order its own mount draws them.
function own.rowsBeside(task)
    if task.feed == nil then return viewRows() end
    local out = {}
    for _, row in ipairs(scopedTasks()) do
        if row.feed == task.feed then out[#out + 1] = row end
    end
    return out
end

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

--- The Shopping rows this character may buy: the plan's first, then the player's own. The list is
--- new on each call, so a caller may sort or cut it.
function BBB:ShoppingTasks()
    local out = {}
    for _, task in ipairs(scopedTasks()) do
        if task.scope == "shopping" then out[#out + 1] = task end
    end
    return out
end

-- Reads the fields in the same order as `BBB:AHBuyRemaining`, so the two agree.
local function requestedOf(task)
    local requested = tonumber(task.requestedQty)
    if requested == nil and type(task.progress) == "table" then
        requested = tonumber(task.progress.requestedQty)
    end
    return requested or 0
end

-- The larger of the two, because the plan's figure stays as it was until a `/reload`.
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

-- Remembered per task: `false` means it cannot be parsed, `{ epoch }` a refusal that is asked again
-- once the auction house opens or closes.
local function itemIdFor(uid)
    if type(uid) ~= "string" then return nil end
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
        -- With the house closed the plan refuses the action but still names the item.
        local itemId = itemIdOf(ask("WorkflowTaskIdentity", uid))
        memo.itemIds[uid] = itemId or { epoch = visitEpoch }
        return itemId
    end
    local itemId = itemIdOf(action)
    memo.itemIds[uid] = itemId or false
    return itemId
end

-- ── Module state ──
-- One selection and one snapshot, shared by both mounts. `snapshot` is the last finished search of
-- the selected task; never write it to saved data.
local selected = nil
local snapshot = nil
local views = {}

-- `ack` is the player's yes to one listing, bound to the task, its revision and that row table;
-- `ackPrompt` is the question on screen. Never stored, or one yes would cover later purchases.
local ack = nil
local ackPrompt = nil

-- The auction house's quote as last drawn. `BBB:AHBuyConfirm` gets these figures, never a new read,
-- so nothing is paid at a price the player has not seen.
local quoteShown = nil

local searchingUid = nil

-- The refusal the bar is showing, in the words of AHBuy.lua.
local stop = nil

-- A refusal the bar keeps showing after the press has re-armed, so the player can read why it did
-- nothing.
local notice = nil

-- The purchase we sent and wait on: `{ button, taskUid, attemptKey, row }`.
local watch = nil

-- The run's results: `{ status, noneListed, revision, at }`. Session memory, and never a price.
local runCache = {}
local runCacheCount = 0

-- `token` names the run's one pause of the search coordinator.
local run = nil

-- Lets a test show that an event repainted nothing.
local paintCount = 0

BBB._seams.ShoppingPaintCount = function() return paintCount end

local function dropSnapshot()
    snapshot = nil
    ack, ackPrompt, quoteShown = nil, nil, nil
end

-- ── The lines' own readings (Retail and WoW Forever) ──
-- Each Shopping line keeps its last whole search answer, so picking it again soon needs no new
-- search. An answer is dropped when a purchase of the line settles, the line is edited, another
-- search of the same item answers, or the visit ends. Never written to saved data.
own.readings = {}

-- The cost from a reading that a newer search of the same item replaced, shown as an estimate until
-- the line is searched or bought.
own.displaced = {}
function own.displace(uid, reading)
    own.readings[uid] = nil
    if type(reading) == "table" and reading.cost ~= nil then
        own.displaced[uid] = { taskUid = uid, revision = reading.revision, at = reading.at,
            cost = reading.cost }
    end
end
own.pickSerial = 0

-- Lines the player picked by hand and left unchanged. Past the end of its list the walk skips them,
-- until a line is selected by anything but the walk. A line the finder has just added does not
-- count as looked at, unless the next pick is another version of the same item.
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

-- Whether `task` keeps its reading in that store: a Shopping line or a feed's row on these
-- clients' modern house, which holds each item's answer apart where the legacy one holds one
-- page. Every other row keeps the one held reading it always had.
function own.keepsReadings(task)
    return type(task) == "table" and own.scopeOf(task) ~= "watch" and own.updatedClient()
        and ask("AuctionGeneration") == "modern"
end

-- Whether `held` still describes `task`: read at its revision, inside the window a posting
-- reading stands (`BBB:AHPostRevalidateMaxAge`), with no later answer in its place.
function own.readingStands(held, task)
    if type(held) ~= "table" or type(held.result) ~= "table" or type(task) ~= "table"
        or held.taskUid ~= task.taskUid or held.revision ~= task.revision or held.replaced
        or held.result.retailKey ~= task.retailKey then
        return false
    end
    local at, now = tonumber(held.at), frameNow()
    local window = tonumber((ask("AHPostRevalidateMaxAge"))) or UI.CONFIRM_FRESHNESS_MAX or 30
    return at ~= nil and now ~= nil and (now - at) <= window
end

-- The line's reading and whether it still stands. Its cost is worked out once, when the answer
-- arrives (`own.noteCost`).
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
    if task.feed ~= nil then return own.feedRead(task, reading) end
    if own.noteCost ~= nil and type(reading) == "table" and type(reading.result) == "table" then
        own.noteCost(task, reading, fields)
    end
    return reading
end

-- What the press over a reading of a feed's row would buy and pay: `{ quantity, total, dearest,
-- unit, good }`, `good` true for a stackable, which is bought across its price steps; nil where
-- nothing of it is for sale to a press.
function own.pressBuys(task, result)
    local row = own.buyRows(result)[1]
    if row == nil then return nil end
    if row.commodity == true then
        return own.fillBuys(ask("AHBuyFill", { taskUid = task.taskUid, row = row,
            limitCopper = own.dearLimit(task) }))
    end
    local each = tonumber(row.perAuctionCopper)
    return each ~= nil and { quantity = 1, total = each, dearest = each, unit = each,
            retailKey = row.retailKey, itemLink = row.itemLink, itemKey = row.itemKey } or nil
end

-- The price steps of a reading, for a feed that asks what is listed next.
function own.priceSteps(result) return result ~= nil and ask("PriceStepsOf", result) or nil end

function own.fillBuys(fill)
    if type(fill) ~= "table" then return nil end
    return { quantity = tonumber(fill.quantity), total = tonumber(fill.totalCopper),
        dearest = tonumber(fill.marginalUnitCopper), unit = tonumber(fill.cheapestUnitCopper), good = true }
end

-- The same of what a click would send: the fill or the listing its bar showed, and where a quote
-- stands, that quote's own quantity and total.
function own.requestBuys(request)
    local row = type(request.row) == "table" and request.row or {}
    local each = tonumber(row.perAuctionCopper)
    local buys = own.fillBuys(request.shownFill)
        or each ~= nil and { quantity = 1, total = each, dearest = each, unit = each,
            retailKey = row.retailKey, itemLink = row.itemLink, itemKey = row.itemKey } or nil
    local quote = ask("AHBuyQuote")
    if buys ~= nil and type(quote) == "table" and quote.taskUid == request.taskUid
        and quote.totalSource == "quote" and tonumber(quote.quantity) ~= nil then
        buys.quantity, buys.total = tonumber(quote.quantity), tonumber(quote.totalCopper)
    end
    return buys
end

-- A reading of a feed's row, judged: `result.offerGone` is the feed's word where nothing of its
-- offer is left there, and then no listing of it is for sale to a press (own.buyRows).
function own.feedRead(task, reading)
    local result = type(reading) == "table" and reading.result or nil
    if type(result) ~= "table" then return reading end
    local copy = {}
    for key, value in pairs(result) do copy[key] = value end
    copy.offerGone, task.offer.most = nil, nil
    if not own.boughtOut(task) then
        copy.offerGone = task.feed:judge(task, copy, own.pressBuys(task, copy), own.serverAt(reading.at))
    end
    reading.result = copy
    -- What it costs, for what a merchant asks to be set against (own.merchantOf).
    own.noteCost(task, reading)
    return reading
end

-- The second of the server's clock at the frame's `at`: held prices are dated by it.
function own.serverAt(at)
    local now, frame = tonumber((ask("ServerNow"))) or 0, frameNow()
    if at == nil or frame == nil then return math.floor(now) end
    return math.floor(now - math.max(0, frame - at))
end

-- A price held since took back what was read of feed row `uid`: the reading goes, and with the row picked it is read
-- again, its press a hand-on; one the walk brought up is passed where nothing of it is left.
function own.readAnew(uid)
    own.readings[uid] = nil
    if selected ~= uid or searchingUid == uid then return end
    if type(snapshot) == "table" and snapshot.taskUid == uid then dropSnapshot() end
    own.noteHandOn(uid, nil)
    if own.lap == nil and own.playerPicked ~= uid then
        own.lap = { from = uid, at = uid, serial = own.pickSerial, seen = { [uid] = true } }
    end
    own.holdWalkRead(uid, notice)
    own.scheduleRefresh()
end

-- What a feed's rows rest on moved: the picked row's reading is judged on it, so no press stands ready over what
-- the row is no more.
function own.judgeAgain(feed)
    local task = taskByUid(selected)
    if task ~= nil and task.feed == feed and type(snapshot) == "table" and snapshot.taskUid == selected
        and type(snapshot.result) == "table" and not own.boughtOut(task) then
        snapshot = own.feedRead(task, snapshot)
    end
end

-- The listings a pane shows of such a reading: all of them, cheapest first.
function own.feedListings(result)
    local out = {}
    for _, list in ipairs({ result.rows or {}, result.overCap or {} }) do
        for _, row in ipairs(list) do out[#out + 1] = row end
    end
    return out
end

-- If the player edited the line while its search was out, the answer is ranked again under the line
-- as it now stands.
function own.answered(task, reading, fields)
    local row = taskByUid(task.taskUid)
    if isLocal(row) and own.scopeOf(row) ~= "watch" and row.revision ~= task.revision then
        local again = own.reranked(row, reading)
        if again ~= nil then return again end
    end
    return own.landed(task, reading, fields)
end

function own.runEntry(uid) return runCache[uid] end
function own.selectedUid() return selected end
own.purse, own.frameClock = playerMoney, frameNow

-- The selected line's reading, which an answer for its item replaced: it goes, or stays on the pane
-- while a purchase of the line does, whose figures and press stand on it (own.settleReplaced). `reads`
-- has the line read again; after a purchase it always is.
function own.replaceSelected(reads)
    local buying = own.buyingLine(selected)
    if buying then
        snapshot.replaced = true
    else
        own.displace(selected, snapshot)
        dropSnapshot()
    end
    if buying or reads then own.holdWalkRead(selected, true) end
    if own.scheduleRefresh ~= nil then own.scheduleRefresh() end
end

-- A replaced reading goes as the purchase that stood on it ends.
function own.settleReplaced()
    if type(snapshot) == "table" and snapshot.replaced and not own.buyingLine(snapshot.taskUid) then
        own.displace(snapshot.taskUid, snapshot)
        dropSnapshot()
    end
end

-- The house answered for `uid`: every other line's reading of the same item addressed what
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
        own.replaceSelected(true)
    end
end

--- Another search of the addon (posting, the cancel scan, Watch) read `itemKey`, so the client
--- replaced what our readings of it pointed at: drop them. Our own searches go through
--- `own.crossReadings`.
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
        own.replaceSelected(false)
    end
end

-- ── The market sweep's hold ──
-- On the legacy auction house the market scan holds every search of the visit, and those searches
-- are refused as `throttled`, the same word as for a spent visit. The bar tells the two apart.

-- "pausable", "pausing", "held" or nil.
function own.sweepHold()
    if type(UI.SweepHold) ~= "table" then return nil end
    return UI.SweepHold.which()
end

-- `sweep` marks a refusal made while the market scan held the searches; it goes when the hold ends.
function own.refusal(uid, why)
    local refusal = why or "client_error"
    return { taskUid = uid, refusal = refusal,
        sweep = (refusal == "throttled" and own.sweepHold() ~= nil) or nil }
end

function own.settleSweepRefusal()
    if type(snapshot) == "table" and snapshot.sweep and own.sweepHold() == nil then
        dropSnapshot()
    end
end

-- With `uid` nil, any line's search counts.
function own.heldFor(uid)
    local held = (type(snapshot) == "table" and snapshot.sweep == true
        and (uid == nil or snapshot.taskUid == uid))
        or (run ~= nil and run.running ~= true and run.stopped == "throttled"
            and run.sweep == true)
    return held and own.sweepHold() ~= nil
end

-- Defined with the views below.
local abandonReviews

local function forgetTaskState(uid)
    if stop ~= nil and stop.taskUid ~= uid then stop = nil end
    if notice ~= nil and notice.taskUid ~= uid then notice = nil end
end

--- Any change of selection drops the snapshot: it was read for one task.
function BBB:ShoppingSelect(taskUid, reveal)
    if taskUid ~= nil and type(taskUid) ~= "string" then return false end
    if taskUid ~= nil and taskByUid(taskUid) == nil then return false end
    if selected ~= taskUid then
        -- A line picked anywhere but on the Watch tab (a note's press, an add from the Market) is no
        -- answer to the listing Watch holds: it lets it go without remembering it, and may find it again.
        local hit = own.watchHit
        if type(hit) == "table" and hit.taskUid ~= taskUid
            and not (own.watchViewVisible() and (taskUid == nil or own.isWatchUid(taskUid))) then
            ask("WatchHitGone", hit.taskUid)
        end
        -- Save what was typed onto the line being left, never onto the one picked.
        own.settleDrafts()
        own.noteLeft(taskUid)
        own.noteTabLeft(taskByUid(taskUid))
        own.pickSerial = own.pickSerial + 1
        -- Another tab's row picked or let go is no choice among the player's lists (own.noteSight).
        local moved = taskByUid(taskUid) or taskByUid(selected)
        own.listPicked = own.listPicked or own.scopeOf(moved) == "shopping"
        -- A click on the selected row deselects it, so its reading is set aside and comes back if
        -- the row is picked again while the reading is still fresh. Lines that keep their own
        -- readings use `own.readings`. A listing found by Watch never comes back this way.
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
        -- A search held for the line being left is not this line's to wait on.
        own.walkRead = nil
        local held = own.heldReading
        if held ~= nil and taskUid ~= nil then
            own.heldReading = nil
        end
        local arriving = taskByUid(taskUid)
        if own.keepsReadings(arriving) then
            held = own.readings[taskUid]
            own.readings[taskUid] = nil
            -- A feed judges it again for this pick, and on what holds now.
            if own.readingStands(held, arriving) then
                snapshot = arriving.feed ~= nil and own.feedRead(arriving, held) or held
            end
        elseif held ~= nil and taskUid ~= nil and held.taskUid == taskUid then
            local task, now = taskByUid(taskUid), frameNow()
            local at = tonumber(held.at)
            if task ~= nil and held.revision == task.revision and at ~= nil and now ~= nil
                and (now - at) <= (UI.CONFIRM_FRESHNESS_MAX or 30) then
                snapshot = held
            end
        end
        forgetTaskState(taskUid)
        -- Set before the paint that arms the press.
        own.handOn = taskUid ~= nil and own.handing == taskUid and { uid = taskUid } or nil
        own.lostUid = nil
        if taskUid ~= nil then own.passed[taskUid] = nil end
        -- A press under review for the old task would never be cleared by this one's paints, and
        -- would keep the slot greyed.
        abandonReviews(nil, taskUid)
        if own.updatedClient() then own.releaseStanding(taskUid) end
        if own.playerPicked ~= taskUid then own.playerPicked = nil end
        if own.asked ~= taskUid then own.asked = nil end
        -- With all lists shown, the header acts on the selected row's list, so an open delete
        -- question would now name the wrong list.
        if own.confirmDelete and own.contextListId() ~= own.confirmDelete.list.id then
            own.confirmDelete = nil
        end
    end
    local task = reveal and taskByUid(taskUid)
    if task and task.scope == "shopping" and own.filter ~= "all" and own.filter ~= task.listKey then
        return self:ShoppingPickList(task.listKey)
    end
    BBB:ShoppingRefresh()
    return true
end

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

-- The header's message: the last add, copy or refusal, until the next press; `short` says it where its line
-- cannot hold `text`.
function own.say(text, kind, short)
    if type(text) == "string" and text ~= "" then
        own.message = { text = text, kind = kind or "ok", short = short }
    else
        own.message = nil
    end
end

function own.sayLine(text, retailKey, qty, added)
    own.say(text)
    if retailKey and own.message then
        own.message.variantSummary = added and TEXT.pastedShort(tonumber(qty) or 1)
            or TEXT.qtyLabel() .. BBB.JoinSeparator() .. tostring(qty)
    end
end

function own.watchSay(text, kind)
    if type(text) == "string" and text ~= "" then
        own.watchMessage = { text = text, kind = kind or "ok" }
    else
        own.watchMessage = nil
    end
end

-- Read once per write, since the store validates every line it returns. Do not change the returned
-- tables.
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

-- Nil where Watch is not offered, or when nothing was ever added.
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

-- Runs on every refresh: drops a filter or a selection whose list or line is gone.
function own.settle()
    local filter = own.filter
    local listId = own.filterListId(filter)
    if (filter == "synced" and not own.hasPlanRows())
        or (listId ~= nil and own.listById(listId) == nil)
        or (filter ~= "all" and filter ~= "synced" and listId == nil) then
        own.filter, own.viewCache = "all", nil
    end
    if type(selected) == "string" and (selected:match("^L%d+%.%d+$") or selected:match("^H%d+%-%d+%-?%d*$")
        or selected:match("^H%d+%-%d+%-[gp]:[%d:]+$"))
        and taskByUid(selected) == nil then
        selected = nil
        dropSnapshot()
        if own.updatedClient() then own.releaseStanding(nil) end
    end
    -- A watch item written by another door than this pane's own (the pane refuses an edit
    -- while Watch runs): the reading on screen is ranked again under the item as it
    -- stands, as the pane's own edit leaves it, so nothing over its max price stays armed.
    -- A feed's row whose terms moved likewise.
    local row = taskByUid(selected)
    if row ~= nil and (row.scope == "watch" or row.feed ~= nil) and searched()
        and snapshot.revision ~= row.revision then
        own.lineEdited(selected)
    end
    if own.capDraftKey ~= nil and taskByUid(own.capDraftKey) == nil then own.dropDrafts() end
    if own.qtyDraftKey ~= nil and taskByUid(own.qtyDraftKey) == nil then own.dropDrafts() end
    if own.confirmDelete then own.checkDelete(true) end
    -- A purchase waiting on a line that is no longer selected is given back here, before a frame is
    -- drawn, so a press over another line cannot complete it.
    if own.updatedClient() then
        own.releaseStanding(taskByUid(selected) ~= nil and selected or nil)
    end
    own.settleReplaced()
    own.holdHiddenSearch()
    own.noteSight()
    own.noteWatchSight()
    own.noteFeedSight()
    own.noteVersions()
    own.runWalkRead()
    own.armWritten()
end

function own.itemName(itemId)
    local name = ask("AHSearchItemName", itemId)
    if type(name) == "string" and name ~= "" then return name end
    name = ask("SavedItemName", itemId)
    if type(name) == "string" and name ~= "" then return name end
    return "#" .. tostring(itemId)
end

-- The list an item added from the header goes on: the one showing, else the
-- selected line's, else the first, else a new one under the default name. `notDeals`: never the
-- Market's deals list.
function own.targetList(notDeals)
    local listId = own.fillsList(notDeals)
    if listId ~= nil then return listId end
    return BBB:ShoppingLocalCreateList(TEXT.defaultListName())
end

-- The same where the player has a list already, else nil: nothing is made. What a press on another
-- character wrote is that one's: such a list takes an add only while the player, who picked it, has it on show.
function own.fillsList(notDeals)
    local row = taskByUid(selected)
    local shown = own.listById(own.filterListId(own.filter)
        or isLocal(row) and own.scopeOf(row) == "shopping" and not row.others and row.listId or nil)
    if shown ~= nil and not (shown.others and own.listCameUp) and not (notDeals and shown.origin == "deals") then
        return shown.id
    end
    for _, list in ipairs(own.lists()) do
        if not list.others and not (notDeals and list.origin == "deals") then return list.id end
    end
    return nil
end

-- The rows of item `itemId` (its version `suffix`) on the lists an add looks at: the one it fills first,
-- then the rest in the player's order, but for what a press on another character wrote.
function own.rowsOf(itemId, suffix, retailKey)
    local out, target = {}, own.fillsList()
    for pass = 1, 2 do
        for _, list in ipairs(own.lists()) do
            if (pass == 1) == (list.id == target) and (pass == 1 or not list.others) then
                for _, line in ipairs(list.lines or {}) do
                    local same = line.itemId == itemId and own.sameVersion(line.suffix, suffix, line.retailKey, retailKey)
                    out[#out + 1] = same and taskByUid(line.key) or nil
                end
            end
        end
    end
    return out
end

-- Whether an add finds line `task` finished: one of the player's own with nothing left to buy. What a press of
-- ours wrote is over with its crafts, and a deal with its price.
function own.startsOver(task)
    return own.updatedClient() and not own.wants(task) and not own.netted(task) and task.origin ~= "deals"
end

-- Whether line `task` is a finished deal at the max price a press of Deals wrote. Asked for again it is a new
-- line, at the amount asked and without that price (own.wantAgain).
function own.dealOver(task)
    return own.updatedClient() and not own.wants(task) and ask("ShoppingCapFrom", task) == "deal"
end

--- Where something is left to buy of item `itemId`, or of its version `suffix`, on the lists an add looks at:
--- `{ count, names, name, listId, key }`, how many lists, their names as a set, and the first one's name, id
--- and line; nil for none. Second, how many lists the player has.
function BBB:ShoppingListsHolding(itemId, suffix, retailKey)
    local held, last = nil, nil
    for _, row in ipairs(own.rowsOf(itemId, suffix, retailKey)) do
        if own.wants(row) then
            held = held or { count = 0, names = {}, name = row.listName, listId = row.listId, key = row.taskUid }
            if last ~= row.listId then held.count, last = held.count + 1, row.listId end
            held.names[row.listName] = true
        end
    end
    return held, #own.lists()
end

-- Any price here can be saved as a max price, so `OwnItemPriceQuote` leaves out other players'
-- scans. Nil while no price may be shown.
function own.quote(itemId, variant)
    local quote = ask("OwnItemPriceQuote", itemId, variant)
    if type(quote) ~= "table" then return nil end
    return quote
end

-- The line's quote, and true when the line is for one version of an item whose own price is not
-- held. The price for any version is never used as that version's.
function own.lineQuote(task)
    if type(task) == "table" and task.retailKey then
        local quote = own.quote(task.itemId, task.retailKey)
        if not quote or quote.variantExact ~= true or quote.notListed or quote.fromPeer
            or quote.stale or not quote.asOf then return nil, true end
        return quote, false
    end
    local suffix = type(task) == "table" and tonumber(task.suffix) or nil
    if suffix == nil or suffix == 0 then return own.quote(task.itemId), false end
    local variant = ask("ItemSuffixBonus", task.itemId, suffix)
    if variant == nil then return nil, true end
    local quote = own.quote(task.itemId, variant)
    if quote == nil or quote.variantExact ~= true then return nil, true end
    return quote, false
end

-- What one version of a green is listed for, by the player's own prices, or nil: beside the versions of one
-- item in the header's finder.
function own.versionFigure(itemId, suffix)
    local quote = own.lineQuote({ itemId = itemId, suffix = suffix })
    return quote ~= nil and quote.notListed ~= true and quote.buyout or nil
end

-- The name, and for a version the end of it that must not be cut.
function own.versionName(itemId, suffix, retailKey, short)
    if retailKey then
        local base = own.itemName(itemId)
        if type(BBB.RetailVariantName) == "function" then
            local name, tail, compact = BBB.RetailVariantName(retailKey, base)
            if name and tail and short and compact then
                local brief = BBB.JoinSeparator() .. compact
                return name:sub(1, #name - #tail) .. brief, brief
            end
            if name and tail then return name, tail end
        end
        local marker = BBB.JoinSeparator() .. retailKey
        return base .. marker, marker
    end
    suffix = tonumber(suffix)
    if suffix ~= nil and suffix > 0 then
        local name, _, tail = ask("ItemVersionName", itemId, suffix)
        if type(name) == "string" and name ~= "" then return name, tail end
    end
    return own.itemName(itemId), nil
end

function own.itemQuality(itemId)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemQualityByID or nil
    if type(read) ~= "function" then return nil end
    local ok, quality = pcall(read, itemId)
    return ok and tonumber(quality) or nil
end

-- The price a max price is compared with at the press: market value, else min buyout, never from
-- another player. A price the data itself marks as unsupported is skipped, unless `shown` asks for
-- the figure the pane displays.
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

-- What one unit is worth, for estimates and for the max price a press sets. A min buyout far below
-- its usual level is replaced by that level, or by nothing.
function own.worthOf(quote)
    local held = own.heldOf(quote)
    if held ~= nil and held.basis == "buyout" and quote.buyoutFarUnder == true then
        held.copper = tonumber(quote.buyoutLevel)
    end
    return held ~= nil and held.copper ~= nil and held or nil
end

-- A version of an item is compared only with that version's own price.
function own.heldFigureFor(uid, itemId)
    local task = taskByUid(uid)
    -- A deal is bounded by what it sells at, never by a held market figure.
    if type(task) == "table" and task.deal and task.phrase == nil then return nil end
    local shown = own.anyPrice(task)
    if isLocal(task) and (task.retailKey or (tonumber(task.suffix) or 0) > 0) then
        return own.heldOf((own.lineQuote(task)), shown)
    end
    return own.heldFigure(itemId, shown)
end

-- `bare` leaves out the verb ("24 m ago").
function own.heldAgeText(held, bare)
    if type(held) ~= "table" or type(BBB.PriceAgeText) ~= "function" then return nil end
    local ok, words = pcall(BBB.PriceAgeText, BBB, { source = held.source, asOf = held.asOf,
        fromScan = held.fromScan == true, marketSource = held.source,
        marketAsOf = held.asOf, fetchedAt = held.fetchedAt },
        held.basis == "market" and "market" or nil, true, bare == true)
    return ok and type(words) == "string" and words or nil
end

-- After an edit of the selected line: gives up any press standing over the old line and ranks the
-- reading again.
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

-- Ranks the rows `held` already has under the line as it stands, without a new search; nil when
-- they cannot be ranked.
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
    local remaining = own.leftOf(row)
    local eligible, overCap = ask("AHSearchRank", rows, {
        capCopper = row.capCopper,
        qty = remaining > 0 and remaining or row.requestedQty,
    })
    if type(eligible) ~= "table" then return nil end
    local copy = {}
    for field, value in pairs(result) do copy[field] = value end
    copy.rows, copy.overCap = eligible, overCap or {}
    local speaks = result.sortPinned and result.sortConfirmed and (tonumber(result.matched) or 0) > 0
    -- Nothing is for sale only where no row was set aside, as the search itself says it (AHSearch.lua).
    local aside = (tonumber(result.versionDropped) or 0) + (tonumber(result.versionUnread) or 0)
    copy.soldOut = (#eligible == 0 and result.shapeProven and (result.whole or speaks) and aside == 0)
        and true or false
    copy.skipReason = nil
    if #eligible == 0 and #copy.overCap > 0 then
        copy.skipReason = result.whole and "over_cap_only" or "over_cap_in_sample"
    end
    copy.capped = row.capCopper ~= nil
    copy.coverageText = ask("AHSearchCoverageText", copy)
    copy.outcomeText = ask("AHSearchOutcomeText", copy)
    return own.landed(row, { taskUid = row.taskUid, result = copy, revision = row.revision,
        at = held.at, funds = held.funds, watch = held.watch, watchDwell = held.watchDwell,
        replaced = held.replaced }, nil)
end

-- On Retail and WoW Forever a figure is saved while it is typed, so text the line cannot take
-- blocks the press. `typed` marks a reason that the pane already shows under the box.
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

function own.blockText(block)
    if type(block) == "table" and type(block[2]) == "function" then return block[2] end
    local key = block and block[1]
    if key == "SHOP_BUY_DRAFT" then return TEXT.draftPending end
    if key == "SHOP_BUY_CAP_REFUSED" then return TEXT.capRefusedBlock end
    if key == "SHOP_BUY_CAP_MISSING" then return TEXT.noCapYet end
    if key == "SHOP_BUY_LINE_DONE" then return TEXT.lineDone end
    if key == "SHOP_RELEASE_OFF" then return TEXT.releaseOff end
    if key == "SHOP_BUY_MERCHANT" then return TEXT.merchantSells end
    if key == "SHOP_FUNDS_SHORT_TITLE" then return TEXT.fundsShortTitle end
    if key == "SHOP_STATUS_BOUGHT" then return COLS.status.bought end
    return function() return label(key, block[2]) end
end

-- Why a plan row cannot be bought whatever a search finds, or nil. No search is spent on such a
-- row. `refusal` is the word AHBuy.lua uses.
function own.planBlock(task, action)
    if type(action) ~= "table" or isLocal(task) then return nil end
    if BBB:ShoppingIsSkipped(task) then
        return { "SHOP_SKIPPED", TEXT.skipped(), refusal = "not_buyable" }
    end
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
    if ask("AHBuyRemaining", task, action) == 0 then
        return { "AH_BUY_NOTHING_REMAINING",
            "you have already bought everything this task asked for",
            refusal = "nothing_remaining" }
    end
    return nil
end

-- Counts purchases, never the stock the player chose to count. A plan task with no quantity is
-- never complete.
function own.boughtOut(task)
    if isLocal(task) then return (tonumber(task.remaining) or 0) <= 0 end
    return ask("AHBuyRemaining", task) == 0
end

function own.answer(ok, code, sentence)
    if ok == nil then own.say(sentence or code, "error") end
    return ok, code, sentence
end

function own.answerFor(key, ok, code, sentence)
    if ok == nil then
        local say = own.isWatchUid(key) and own.watchSay or own.say
        say(sentence or code, "error")
    end
    return ok, code, sentence
end

-- Watch's list cannot be edited while Watch runs.
function own.watchFixed(key)
    if not own.isWatchUid(key) then return false end
    local state = ask("WatchState")
    return type(state) == "table" and state.running == true
end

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

--- Shows one list, and deselects a row that is not on it.
function BBB:ShoppingPickList(filter)
    if filter ~= "all" and filter ~= "synced" then
        local listId = own.filterListId(filter)
        if listId == nil or own.listById(listId) == nil then return false end
    elseif filter == "synced" and not own.hasPlanRows() then
        return false
    end
    own.listChosen, own.listCameUp = true, nil
    if own.filter ~= filter then
        own.filter, own.viewCache = filter, nil
        own.confirmDelete, own.editing, own.runRefusal = nil, nil, nil
        own.say(nil)
        -- A selected item of Watch's list belongs to the Watch tab, so leave it.
        local row = taskByUid(selected)
        if row ~= nil and own.scopeOf(row) == "shopping" and filter ~= "all"
            and row.listKey ~= filter then
            BBB:ShoppingSelect(nil)
            return true
        end
        -- The row that stays selected now has another index, so scroll to it again.
        for _, view in ipairs(views) do view.scrolledTo = nil end
    end
    BBB:ShoppingRefresh()
    return true
end

--- Show list `listId` of the player's own with a line still to buy picked: the first of `lines`
--- (`{ itemId }` each, as the press that wrote the list handed them over, or `{ uid }` for one line
--- of it by its key) it holds, else its first such line, else its first. One a merchant sells for
--- less is picked only by its key or where no other is left. At an open house the line is read as
--- the tab comes into view (Retail and WoW Forever). `said`, what the press that wrote the list has
--- to say of it ("" for nothing), stands over the list, or `short` where that is too long for the
--- line. Answers whether the list is shown.
function BBB:ShoppingShowList(listId, lines, said, short)
    local filter = "local:" .. tostring(listId)
    if not self:ShoppingPickList(filter) then return false end
    if said ~= nil then own.say(said, nil, short) end
    local first, left, open, openOf, byUid = nil, nil, nil, {}, {}
    for _, row in ipairs(viewRows()) do
        first = first or row
        if own.wants(row) then
            left, byUid[row.taskUid] = left or row, row
            if not own.atMerchant(row) then
                open = open or row
                local identity = row.retailKey or row.itemId
                openOf[identity] = openOf[identity] or row
            end
        end
    end
    local pick = nil
    for _, line in ipairs(type(lines) == "table" and lines or {}) do
        pick = pick or byUid[line.uid or 0] or openOf[line.retailKey or tonumber(line.itemId) or 0]
    end
    pick = pick or open or left or first
    if pick == nil then
        BBB:ShoppingRefresh()
        return true
    end
    BBB:ShoppingSelect(pick.taskUid)
    own.holdPicked()
    own.runWalkRead()
    return true
end

function BBB:ShoppingListChoices()
    local total, synced = 0, 0
    for _, task in ipairs(scopedTasks()) do
        if task.scope == "shopping" then total = total + 1 end
        if task.source == "plan" then synced = synced + 1 end
    end
    local out = { { id = "all", label = TEXT.allLists(), count = total } }
    if synced > 0 then
        out[#out + 1] = { id = "synced", label = TEXT.syncedLists(), count = synced }
    end
    -- Count only the lines the player can see: Retail hides a line for one version of an item.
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

--- Returns the new id, or nil, the refusal word and its sentence.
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

--- Rename a list. Under another name it is the player's own, and so is every line on it.
function BBB:ShoppingRenameList(listId, name)
    local rows = own.listTasks(listId)
    local ok, code, sentence = own.answer(BBB:ShoppingLocalRenameList(listId, name))
    if ok then
        own.editing = nil
        own.say(nil)
        for _, row in ipairs(code and rows or {}) do own.makeTheirs(row) end
        code = nil
    end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

-- Removing a line, or its list, while a purchase of it is unconfirmed would hide that purchase, and
-- adding the item back could buy it twice with no warning.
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

-- `own.lists` returns the same tables until the next write, so comparing tables shows a change.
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
        -- Only a repaint may ask again with the new item count; a click answers the question on
        -- screen.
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
        -- Asked from the menu, its answer takes no click in the first moment it stands.
        if own.updatedClient() then own.confirmDelete.changedAt = own.confirmDelete.at end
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

function BBB:ShoppingMoveList(listId, delta)
    local _, index = own.listById(listId)
    if index == nil then return false end
    local position = index + (tonumber(delta) or 0)
    if position < 1 then position = 1 end
    local ok, code, sentence = own.answer(BBB:ShoppingLocalMoveList(listId, position))
    if ok then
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
--- taking its place; `opts.keep`: a line with something of the item and version left to buy, on any
--- list an add looks at (own.rowsOf), is written nothing, only picked, and answered with "held". Of a line of
--- the player's own with nothing left to buy, on the list the add fills, `qty` more are wanted (own.wantAgain);
--- with `keep` and no `qty`, all of the first such line on any of their lists. Answers the line key.
function BBB:ShoppingAddItem(itemId, qty, capCopper, basis, suffix, opts)
    opts = type(opts) == "table" and opts or {}
    local retailKey = opts.retailKey
    if (BBB.RetailShopping and tonumber(itemId) == 82800 and not retailKey)
        or (retailKey ~= nil and (suffix ~= nil or not BBB.RetailShopping
            or not BBB.RetailShopping.valid(itemId, retailKey))) then
        return nil, "item_key_ambiguous", TEXT.slashVariant(own.itemName(itemId))
    end
    -- On WoW Forever gear is added as one version, so a green with several versions and none named
    -- is refused.
    if suffix == nil and own.versionLines() then
        local named, word = own.versionOfPick(itemId, nil, nil)
        if word ~= nil then
            return nil, word, TEXT.slashNeedsVariant(own.itemName(itemId))
        end
        suffix = named
    end
    local fills, over = own.fillsList(opts.notDeals), nil
    for _, row in ipairs(own.rowsOf(itemId, suffix, retailKey)) do
        if opts.keep and own.wants(row) then
            BBB:ShoppingSelect(row.taskUid)
            return row.taskUid, "held"
        end
        if over == nil and ((row.listId == fills or opts.keep and qty == nil) and own.startsOver(row)
            or row.listId == fills and own.dealOver(row)) then
            over = row
        end
    end
    if over ~= nil then
        local ok, word, why = own.wantAgain(over.taskUid, qty or requestedOf(over),
            { capCopper = capCopper, basis = basis })
        if not ok then return nil, word, why end
        own.bringList(over.listId)
        BBB:ShoppingSelect(over.taskUid)
        return over.taskUid
    end
    local made = fills == nil
    local listId, code, sentence = own.answer(own.targetList(opts.notDeals))
    if listId == nil then
        BBB:ShoppingRefresh()
        return nil, code, sentence
    end
    local held = false
    for _, line in ipairs((own.listById(listId) or {}).lines or {}) do
        if line.itemId == itemId and own.sameVersion(line.suffix, suffix, line.retailKey, retailKey) then held = true end
    end
    local key
    key, code, sentence = own.answer(BBB:ShoppingLocalAddItem(listId, itemId, qty or 1,
        capCopper, basis, suffix, retailKey))
    if key == nil then
        -- A refused add must not leave behind the empty list it created.
        if made then BBB:ShoppingLocalDeleteList(listId) end
        BBB:ShoppingRefresh()
        return nil, code, sentence
    end
    own.bringList(listId)
    local list = own.listById(listId)
    local line = held and ask("ShoppingLocalLine", key) or nil
    local name = own.versionName(itemId, suffix, retailKey)
    if type(line) == "table" and tonumber(line.qty) ~= nil then
        own.sayLine(TEXT.raised(name, list and list.name or "", line.qty), retailKey, line.qty)
    else
        own.sayLine(TEXT.added(name, list and list.name or ""), retailKey, qty, true)
    end
    BBB:ShoppingSelect(key)
    return key
end

-- List `listId` on show, but for a player who looks at all of them.
function own.bringList(listId)
    local filter = "local:" .. tostring(listId)
    if own.filter ~= "all" and own.filter ~= filter then own.filter, own.viewCache = filter, nil end
end

--- The Market's Shop this at an open house (UI/MarketFrames.lua): the item, or the version `suffix` names,
--- picked on the player's lists and read as Shopping comes into view: the line that still wants some of it, one
--- of theirs with nothing left to buy started over at its old amount, else a new one for one of it. Answers the
--- line key, or nil, the refusal and its sentence; "needs_version" for a green named by none.
function BBB:ShoppingShopItem(itemId, suffix, retailKey)
    local key, code, sentence = self:ShoppingAddItem(itemId, nil, nil, nil, suffix,
        { keep = true, notDeals = true, retailKey = retailKey })
    local row = key ~= nil and taskByUid(key) or nil
    if row == nil then return nil, code, sentence end
    if row.listId ~= nil then own.bringList(row.listId) end
    own.playerPicked = key
    own.holdPicked()
    BBB:ShoppingRefresh()
    return key
end

--- The versions of green `itemId` in the header's finder, each with its own min buyout, cheapest first, as
--- Shopping comes into view (WoW Forever). Answers whether they will stand there.
function BBB:ShoppingShowVersions(itemId)
    if not own.versionLines() or ask("ItemVersionKind", itemId) ~= "versions" then return false end
    own.versionsOf = itemId
    own.scheduleRefresh()
    return true
end

function own.noteVersions()
    if own.versionsOf == nil then return end
    for _, view in ipairs(views) do
        if view.kind == "shopping" and view.finder ~= nil and Surface.viewIsVisible(view) then
            local id = own.versionsOf
            own.versionsOf = nil
            view.finder:ShowVersions(id)
            return
        end
    end
end

-- THE HEADER'S FINDER (Retail and WoW Forever): a pick puts the item on the list in view as
-- a line, `qty` of it where an amount was typed, or finds the line already there
-- (own.wantAgain), and picks it as a click on it does. With no amount the keyboard goes to its
-- Quantity box on the next paint with the figure selected, after the finder has let go of its
-- own. On WoW Forever a piece of gear goes on as the version the pick names
-- (own.versionOfPick); a link naming a random suffix, and elsewhere a piece the list
-- cannot tell apart by version, is refused in the slash command's words. Answers whether the
-- pick took, and the finder's refusal word.
function own.findPick(itemId, link, suffix, qty)
    itemId = tonumber(itemId)
    if itemId == nil then return false end
    local versions = own.versionLines()
    local retailKey = own.retailPick(itemId, link)
    if (type(link) == "string" and own.linkNamesSuffix(link))
        or (BBB.RetailShopping and itemId == 82800 and not retailKey)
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
    -- Over the synced lists, or another character's that came up by itself, the one an add would fill is out of
    -- sight: it comes up, as an add brings it.
    local fills = own.fillsList()
    if fills ~= nil then own.bringList(fills) end
    local key = nil
    for _, row in ipairs(viewRows()) do
        if key == nil and isLocal(row) and row.itemId == itemId and (not row.others or row.listId == fills)
            and own.sameVersion(row.suffix, suffix, row.retailKey, retailKey)
            and (not own.dealOver(row) or own.lineHeld(row.taskUid) or qty == nil and not own.boughtOut(row)) then
            key = row.taskUid
        end
    end
    local added = key == nil
    if added then
        local code
        key, code = BBB:ShoppingAddItem(itemId, qty or 1, nil, nil, suffix, { retailKey = retailKey })
        if key == nil then return false, code end
        local line = qty ~= nil and taskByUid(key) or nil
        if line ~= nil then
            local counted = TEXT.counted(qty, own.versionName(itemId, suffix, retailKey))
            own.sayLine(TEXT.added(counted, line.listName), retailKey, qty, true)
        end
    else
        local ok, code = own.wantAgain(key, qty)
        if not ok then return false, code end
    end
    own.playerPicked = key
    own.pick(key, added)
    own.focusQtyFor = qty == nil and key or nil
    own.scheduleRefresh()
    return true
end

-- An item picked whose line `key` is on the list already: the amount typed is the line's Quantity
-- from now on, never added to it, and a line bought in full starts over, at that amount or its old
-- one; one with something left to buy keeps its count, and so does one a press of ours keeps, while no
-- amount is typed. `more`, for an add to a finished line, `{ capCopper, basis }` its max price where it names
-- one: `qty` are left to buy, and the Quantity stays what Start over will ask for again, raised only where it
-- is less; a deal's (own.dealOver) is `qty`. Refused, with a purchase of a finished line not confirmed yet or
-- an amount no line holds. Answers true, or nil, the word and its sentence.
function own.wantAgain(key, qty, more)
    local row = taskByUid(key)
    local again = own.boughtOut(row) or (qty ~= nil and not own.wants(row))
    if qty == nil and (not again or own.netted(row)) then return true end
    if again and own.lineHeld(key) then
        if qty == nil then return true end
        own.answer(nil, "line_held", TEXT.lineHeld())
        BBB:ShoppingRefresh()
        return nil, "line_held", TEXT.lineHeld()
    end
    if own.qtyDraftKey == key then own.dropDrafts() end
    local deal = more ~= nil and own.dealOver(row)
    local whole = more ~= nil and not deal and math.max(requestedOf(row), qty) or qty
    if qty ~= nil then
        local cap = more and more.capCopper
        if deal and cap == nil then cap = false end
        local ok, code, sentence = own.answer(BBB:ShoppingLocalSetLine(key,
            { qty = whole, capCopper = cap, basis = more and more.basis }))
        if not ok then
            BBB:ShoppingRefresh()
            return nil, code, sentence
        end
        own.makeTheirs(row)
    end
    if again then
        own.dropOffset(row)
        BBB:ShoppingLocalResetBought(key, more and qty)
        -- What it counts as bought then was not bought this session (own.boughtSince).
        if more ~= nil and own.boughtBefore ~= nil then own.boughtBefore[key] = whole - qty end
    end
    own.lineEdited(key)
    row = taskByUid(key) or row
    local name = own.versionName(row.itemId, row.suffix, row.retailKey)
    if more then
        own.sayLine(TEXT.added(TEXT.counted(qty, name), row.listName), row.retailKey, qty, true)
    else
        own.sayLine(TEXT.amountSet(name, row.listName, row.requestedQty), row.retailKey, row.requestedQty)
    end
    return true
end

-- WoW Forever only, where the version table (ItemSuffixes.lua) loaded.
function own.versionLines()
    return ask("GetGameVersion") == "forever" and type(BBB.ItemVersionOfLink) == "function"
        and type(BBB.ItemSuffixBonus) == "function"
end

-- Gear with a single version is stored as suffix 0, or with none by older builds.
function own.sameVersion(a, b, first, second)
    return first == second and (a or 0) == (b or 0)
end

-- Keep the whole link for the client's item level, without a chat command's quantity and price.
function own.retailPick(itemId, link)
    link = BBB.PlainValue(link)
    if type(BBB.RetailVariantKey) ~= "function" or type(link) ~= "string" then return nil end
    local item = link:match("^(.-|Hitem:[^|]+|h%[.-%]|h|r)") or link:match("^(.-|Hitem:[^|]+|h%[.-%]|h)") or link
    local key, id = BBB.RetailVariantKey(item)
    if id == itemId then return key end
end

-- The version a pick names, or nil and a refusal word. A link's own version wins; gear with one
-- version is 0; anything else, a pet included, has none. The finder answers "needs_version" by
-- listing the versions.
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

-- Chat answers of `/bbb shop add`. The list's name is quoted because it is the player's own words.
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
function TEXT.findPlaceholder()
    return label("SHOP_FIND_PLACEHOLDER", "Add an item, like 40 Linen Cloth")
end
function TEXT.findShort() return label("SHOP_FIND_PLACEHOLDER_SHORT", "Add an item") end
function TEXT.findHint()
    return label("SHOP_FIND_HINT",
        "Type an item and how many, paste several, or shift-click or drag one here.")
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

-- Reads an item link or id at the start of `text`, and returns the id and the rest. A link's colour
-- can be `|cffRRGGBB`, a named quality colour (`|cnIQ4:`) or absent, and its name can hold spaces
-- and icon markup.
function own.parseItem(text)
    local id = tonumber(text:match("|Hitem:(%d+)"))
    if id ~= nil then
        local rest = text:gsub("|c[^|]*(|Hitem:)", "%1", 1)
        local cut
        rest, cut = rest:gsub("|Hitem:[^|]*|h%[.-%]|h", "", 1)
        if cut == 0 then rest = rest:gsub("|Hitem:[^|]*|h.-|h", "", 1) end
        rest = rest:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", "")
        return id, rest
    end
    local digits, rest = text:match("^(%d+)(.*)$")
    if digits ~= nil and (rest == "" or rest:match("^%s")) then
        return tonumber(digits), rest
    end
    return nil, text
end

-- The suffix is the seventh field of an item link, after the id, the enchant and four gems. Bonus
-- ids are not read.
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

--- The name of the list an add from another surface would fill (own.fillsList; `notDeals` as
--- BBB:ShoppingAddItem takes it): nil where the add would make a new list.
function BBB:ShoppingTargetListName(notDeals)
    local list = own.listById(own.fillsList(notDeals))
    return list ~= nil and type(list.name) == "string" and list.name ~= "" and list.name or nil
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
    local retailKey = own.retailPick(itemId, text)
    if own.linkNamesSuffix(text) or (BBB.RetailShopping and itemId == 82800 and not retailKey) then
        say(TEXT.slashVariant(own.itemName(itemId)))
        return nil, "item_key_ambiguous"
    end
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
    -- A quantity is a number standing alone: "12g" is a price.
    local head, tail = rest:match("^(%d+)%f[%s%z](.*)$")
    if head ~= nil then
        qty, rest = tonumber(head), tail:match("^%s*(.-)$")
    end
    local capCopper = nil
    if rest ~= "" then
        capCopper = ask("ParseMoneyText", rest)
        -- Nothing can be bought at a max price of zero.
        if type(capCopper) ~= "number" or capCopper <= 0 then
            local example = ask("FormatMoney", 124005) or "12g 40s 5c"
            say(TEXT.slashBadPrice(example))
            return nil, "cap_invalid"
        end
    end
    local key, code, sentence = BBB:ShoppingAddItem(itemId, qty, capCopper,
        capCopper and "manual" or nil, suffix, { retailKey = retailKey })
    if key == nil then
        say(sentence or TEXT.slashUsage())
        return nil, code
    end
    local line = ask("ShoppingLocalLine", key)
    local listName = type(line) == "table" and line.listName or ""
    local name = own.versionName(itemId, suffix, retailKey)
    if capCopper ~= nil then
        say(TEXT.slashAddedCap(qty, name, listName, moneyText(capCopper) or tostring(capCopper)))
    else
        say(TEXT.slashAdded(qty, name, listName))
    end
    return key
end

-- A write can come from inside a paint, when hiding a row takes the keyboard from its box; it then
-- repaints on the next frame.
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
    if own.inBatch then return ok, code, sentence end
    if own.inPaint and own.scheduleRefresh ~= nil then
        own.scheduleRefresh()
    else
        BBB:ShoppingRefresh()
    end
    return ok, code, sentence
end

--- The line editor's writes. Each answers true, or nil, the word and its sentence. A quantity the player
--- gives a line, whatever the number, makes it theirs.
function BBB:ShoppingSetLineQty(key, qty)
    return own.writeLine(key, { qty = qty }, function()
        own.makeTheirs(taskByUid(key))
        if own.qtyDraftKey == key then own.qtyDraftKey, own.qtyDraftBox = nil, nil end
    end)
end

function BBB:ShoppingSetLineCap(key, capCopper, basis)
    local cap = capCopper
    if cap == nil then cap = false end
    return own.writeLine(key, { capCopper = cap, basis = basis or "manual" }, function()
        if own.isWatchUid(key) then own.watchSay(nil) else own.say(nil) end
        if own.capDraftKey == key then
            own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused =
                nil, nil, nil, nil
        end
    end)
end

-- Use the selected line's own fresh steps. Leave the held quote alone for price checks.
function own.retailBuyout(task, held)
    local copper, at, why = held, nil, nil
    if held and task.taskUid == selected and own.readingStands(snapshot, task) then
        local result = snapshot.result
        if result.itemId == task.itemId and result.shapeProven and not task.retailKey
            and (task.suffix or 0) == 0 and result.keyDropped == 0
            and result.versionDropped == 0 and result.versionUnread == 0
            and (result.whole or (result.sortPinned and result.sortConfirmed)) then
            for _, step in ipairs(own.ladderSteps() or {}) do
                if step.units > step.own then
                    if not step.unread then
                        copper, at, why = step.unit, snapshot.at, own.stepWhy(step)
                    end
                    break
                end
            end
        end
    end
    if own.capDraftKey == task.taskUid and own.draftPending(task.taskUid) then
        why = { "SHOP_BUY_CAP_REFUSED", "Fix the max price in the box first." }
    elseif copper and task.capCopper and copper > task.capCopper then
        why = { "SHOP_STEP_OVER_TIP", TEXT.stepOver }
    end
    return copper, at, why
end

--- Saves the figure on screen as a fixed max price. A changed figure needs a fresh click.
function BBB:ShoppingFillCap(key, figure, shown)
    local row = taskByUid(key)
    -- Watch takes only a max price the player typed.
    if not isLocal(row) or own.scopeOf(row) ~= "shopping" then return nil, "line_missing" end
    local quote = own.lineQuote(row)
    local copper
    if figure == "buyout" and ask("GetGameVersion") == "retail" then
        own.ladderMemo = nil
        local at, why
        copper, at, why = own.retailBuyout(row, quote and quote.buyout)
        if shown and (shown._buyout ~= copper or shown._readAt ~= at or shown._line ~= key) then
            BBB:ShoppingRefresh()
            return nil, "listing_moved"
        end
        if why then return nil, why[1] end
        if own.purchaseAfoot() or own.pendingNow(key) then return nil, "purchase_waits" end
    elseif quote then
        copper = figure == "buyout" and quote.buyout or quote.market
    end
    if copper == nil then return nil, "no_price" end
    return BBB:ShoppingSetLineCap(key, copper, figure == "buyout" and "buyout" or "market")
end

-- With `first`, only the first such line.
function own.caplessLines(listId, first)
    local out = {}
    if listId == nil or not own.updatedClient() then return out end
    for _, task in ipairs(scopedTasks()) do
        if isLocal(task) and own.scopeOf(task) == "shopping" and task.listId == listId
            and task.capCopper == nil then
            out[#out + 1] = task.taskUid
            if first then break end
        end
    end
    return out
end

function own.fillMissingText(count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_SET_CAPS_LEFT_ONE", "%d line has no price", count)
    end
    return BBB.FormatLabel("SHOP_SET_CAPS_LEFT", "%d lines have no price", count)
end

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
--- how many had no price to take it from, which the press's hover then says (own.fillHint), and with
--- `spoken` the header's line at once.
function BBB:ShoppingFillListCaps(listId, spoken)
    listId = listId or own.contextListId()
    if own.caplessLines(listId, true)[1] == nil then return 0, 0 end
    -- A max price typed but not saved is kept: save it first.
    own.settleDrafts()
    local filled, missing = 0, 0
    -- Rebuild the rows after the saved drafts, before the batch starts.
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
        if spoken then own.say(own.fillMissingText(missing)) end
    end
    BBB:ShoppingRefresh()
    if not ok then error(err, 0) end
    return filled, missing
end

-- What the last fill could not set, for the press's hover. Any write to the lists, another list or
-- new prices drop it.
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
    if ok then
        own.makeTheirs(taskByUid(key))
        own.lineEdited(key)
    end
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
    if own.capDraftKey == key or own.qtyDraftKey == key then own.dropDrafts() end
    local watching = own.isWatchUid(key)
    local ok, code, sentence = BBB:ShoppingLocalRemoveLine(key)
    own.answerFor(key, ok, code, sentence)
    if ok and watching then own.watchSay(nil) end
    if ok then own.readings[key] = nil end
    if ok and key == selected then
        selected = nil
        dropSnapshot()
    end
    if ok and own.updatedClient() then own.releaseStanding(selected) end
    BBB:ShoppingRefresh()
    return ok, code, sentence
end

-- ── Drafts: text typed in the editor and not saved ──
-- A draft belongs to the line it was typed for. Clicking a button does not take the keyboard from
-- an edit box, so a draft can outlive other presses. Buy next saves it first and stops; picking
-- another line saves it onto its own line, or drops it when it cannot be read; Escape restores the
-- saved figure.

-- The quantity that typed text is saved as, within the limits, or nil.
function own.clampQty(text)
    local value = tonumber(text)
    if value == nil or value ~= value then return nil end
    value = math.floor(value)
    local most = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999
    if value < 1 then value = 1 end
    if value > most then value = most end
    return value
end

-- Whether the line has typed text that differs from what is saved.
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

-- On Retail and WoW Forever a quantity the line cannot hold is refused; the Classic clients clamp
-- it.
function own.qtyTyped(text)
    if not own.updatedClient() then return own.clampQty(text) end
    local value = tonumber(text)
    local most = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999
    if value == nil or value ~= math.floor(value) or value < 1 or value > most then return nil end
    return value
end

-- Changes only when a draft starts or stops blocking the press, so typing does not repaint on every
-- key. A Watch item's verdict depends on the figure itself, so there each new figure counts.
function own.draftSignature()
    return (own.draftPending(own.editorKey) and "p" or "-")
        .. ((own.capDraftBox ~= nil and not own.capDraftBox:IsValid()) and "i" or "-")
        .. (own.isWatchUid(own.capDraftKey) and tostring(own.capDraftSaves()) or "-")
        .. "|" .. (own.isWatchUid(own.qtyDraftKey) and tostring(own.qtyDraftSaves()) or "-")
end

-- The max price that would be saved from the box: copper, false for none, nil when nothing would be
-- saved. Ask `WatchRunning`, not `WatchState`: that one walks the list, which calls this.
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

-- The quantity that would be saved from the box, or nil.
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

-- Text that cannot be read stays in the box, and this returns false. `quiet` saves without a
-- repaint, for use inside a click.
function own.saveCapDraft(quiet)
    local key, box = own.capDraftKey, own.capDraftBox
    if key == nil or box == nil then return false end
    -- Watch's list is fixed while it runs: the draft stays, so a press that saves drafts first
    -- stops on it.
    if own.watchFixed(key) then return false end
    local row = taskByUid(key)
    if not isLocal(row) then
        own.dropDrafts()
        return false
    end
    if not box:IsValid() then return false end
    local copper = box:GetCopper()
    -- The list cannot hold a zero or an amount past its limit. Keep it in the box with the reason,
    -- because the store would read a zero as "no max price".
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
    -- A price from the market, typed again, is now the player's own, so it is written.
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
    -- On Retail and WoW Forever a quantity the line cannot hold stays in the box, with its reason.
    if typed == nil and own.updatedClient() then return false end
    own.qtyDraftKey, own.qtyDraftBox = nil, nil
    local row = taskByUid(key)
    if not isLocal(row) or typed == nil or typed == tonumber(row.requestedQty) then
        return false
    end
    -- Set the stepper first, so the save that its loss of focus triggers finds nothing to change.
    own.painting = true
    pcall(stepper.SetValue, stepper, typed, true)
    own.painting = false
    if quiet then
        local ok, code, sentence = BBB:ShoppingLocalSetLine(key, { qty = typed })
        own.answerFor(key, ok, code, sentence)
        if ok then
            own.makeTheirs(row)
            own.lineEdited(key)
        end
        return ok and true or false
    end
    return BBB:ShoppingSetLineQty(key, typed) and true or false
end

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

-- The store's sentence, with its limit shown in coin icons; the store's own copy is for chat, which
-- has none.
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

function own.dropDrafts()
    own.capDraftKey, own.capDraftBox, own.capInvalid, own.capRefused = nil, nil, nil, nil
    own.qtyDraftKey, own.qtyDraftBox, own.qtyRefused = nil, nil, nil
    own.draftSeen = nil
end

-- ── Typing saves at once (Retail and WoW Forever) ──
-- A readable quantity or max price is saved as it is typed. Never write the box here or move its
-- cursor or focus: the player is typing in it.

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
    if refused then own.handBack(row.taskUid) end
    if refused then return true end
    if value ~= tonumber(row.requestedQty) then
        own.writeLine(row.taskUid, { qty = value }, function() own.makeTheirs(row) end)
    elseif own.makeTheirs(row) then
        own.scheduleRefresh()
    end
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
        -- While the emptied box has the keyboard, the line keeps its max price; Enter or leaving
        -- the box clears it.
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
    own.say(nil)
    own.writeLine(row.taskUid, { capCopper = copper, basis = "manual" })
    return true
end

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

-- A name none of the player's lists has: `base`, then "base 2", "base 3". It is cleaned as
-- `cleanName` in ShoppingLists.lua requires, and cut to the byte limit before the number is added.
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
        -- A cut can end on a space, which the store trims.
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

-- The plan's max price and the time it was read, or nil when the copied line must come without one:
-- the price is too old for the task, or the plan also limits the whole purchase, which a local line
-- cannot store.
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

-- Whether a line of the player's own can name what a task is for: a version of the item this addon knows, on WoW
-- Forever alone, and never one pet of the many in a Pet Cage.
function own.lineCanName(action, itemId, suffix)
    if ask("AHSearchVariantNamed", action.variant) == true then return false end
    return suffix == nil or own.versionLines() and own.versionOfPick(itemId, nil, suffix) == suffix
end

-- The sentences for the items in `itemIds`, which no line could name: the first three, once each.
function own.behindText(itemIds)
    local said, seen = {}, {}
    for _, itemId in ipairs(itemIds) do
        if not seen[itemId] then
            seen[itemId] = true
            said[#said + 1] = #said < 3 and TEXT.slashVariant(own.itemName(itemId)) or "…"
            if #said > 3 then break end
        end
    end
    return table.concat(said, " ")
end

--- Copies what the synced plan still wants into new lists of the player's own, one for each synced
--- list; a task for a version no line can name stays behind, and the header says so. Works only at the
--- auction house. Returns how many lines were copied.
function BBB:ShoppingCopySynced()
    local groups, order = {}, {}
    local unreadable, uncapped, behind = 0, 0, {}
    for _, task in ipairs(scopedTasks()) do
        if task.source == "plan" and not BBB:ShoppingIsSkipped(task.taskUid) then
            local action = BBB:ShoppingAction(task.taskUid)
            local itemId, suffix = itemIdOf(action)
            local remaining = BBB:ShoppingRemaining(task) or 0
            if itemId == nil then
                unreadable = unreadable + 1
            elseif remaining > 0 and not own.lineCanName(action, itemId, suffix) then
                behind[#behind + 1] = itemId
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
                group[#group + 1] = { itemId = itemId, qty = remaining, suffix = suffix,
                    capCopper = cap, basis = cap and "synced" or nil, capSetAt = readAt }
            end
        end
    end
    if #order == 0 then
        own.say(#behind > 0 and own.behindText(behind) or unreadable > 0 and TEXT.copyNeedsHouse()
            or TEXT.copyNothing(), "error")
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
    local said = #order > 1 and TEXT.copiedLists(copied, #order)
        or TEXT.copied(copied, lastName)
    -- On Retail and WoW Forever a line with no max price can still be bought.
    if uncapped > 0 and not own.updatedClient() then
        said = said .. " " .. TEXT.copiedNoCap(uncapped)
    end
    -- First, because the header cuts a long line short, and the copied lines are on show.
    if #behind > 0 then said = own.behindText(behind) .. " " .. said end
    own.say(said)
    BBB:ShoppingRefresh()
    return copied
end

function BBB:ShoppingRenderState()
    local state = ask("AHBuyRenderState", selected, { searched = searched() })
    if type(state) ~= "string" then
        return selected ~= nil and "selected" or "idle"
    end
    return state
end

-- For tests. The render state and task list are left out because reading them creates stored
-- tables.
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
-- rule cannot be read, and none where the reading left nothing of a feed's row (own.feedRead).
function own.buyRows(result)
    local rows = type(result) == "table" and result.rows or nil
    if type(rows) ~= "table" or result.offerGone ~= nil then return {} end
    local out = ask("AHSearchBuyRows", rows)
    return type(out) == "table" and out or {}
end

function BBB:ShoppingListing()
    if not searched() then return nil end
    return own.buyRows(snapshot.result)[1]
end

--- The rows the detail pane may render: the winner plus its comparison band, on a feed's row
--- the dearer ones too, since the next one up is what it can be sold at; bounded by
--- `UI.SHOPPING_LISTING_ROWS`.
function BBB:ShoppingListingBand()
    local out = {}
    if not searched() then return out end
    local task = taskByUid(selected)
    local rows = task ~= nil and task.feed ~= nil and own.feedListings(snapshot.result)
        or own.buyRows(snapshot.result)
    for index = 1, math.min(#rows, UI.SHOPPING_LISTING_ROWS) do
        out[index] = rows[index]
    end
    return out
end

-- ── The max price, and where it may be shown ──

--- The task's max price in copper, the name of its source and when that was read; or three nils and
--- the refusal word.
function BBB:ShoppingCap(taskUid)
    -- On the player's own line, the price they saved, never a new market read.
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
        -- The plan sends a reason instead of a number when it could not work out a price.
        return nil, nil, nil, tostring(leaf.reason or "validation_failed")
    end
    local legend = action.srcs
    local entry = type(legend) == "table" and legend[(tonumber(leaf.source) or 0) + 1] or nil
    if type(entry) ~= "table" then return nil, nil, nil, "validation_failed" end
    return leaf.copper, entry.name, entry.asOf
end

--- AHBuy.lua registers itself on first use, and the plan refuses an action until it has.
function BBB:ShoppingAction(taskUid)
    if type(BBB.AHBuyEnsureAdapter) == "function" then
        pcall(BBB.AHBuyEnsureAdapter, BBB)
    end
    -- AHBuy.lua builds the action for the player's own line inside the click.
    if isLocal(taskByUid(taskUid or selected)) then return nil, "local_line" end
    -- `cause` says more than the refusal word, such as a neutral auction house.
    local action, reason, _, cause = ask("WorkflowActionTask", taskUid or selected)
    if type(action) ~= "table" then return nil, reason or "validation_failed", cause end
    return action
end

-- The plan's refusal words turned into those AHBuy.lua has sentences for.
local CHOKE_WORD = {
    house_closed = "ah_closed", plan_stale = "plan_stale",
    wrong_realm = "not_available_here", wrong_character = "not_available_here",
    adapter_disabled = "adapter_disabled", adapter_unsupported = "adapter_unsupported",
    client_refused = "adapter_unsupported", schema_unsupported = "adapter_unsupported",
    validation_failed = "adapter_unsupported", wrong_generation = "wrong_generation",
    in_combat = "combat",
}

-- Nil for a word nobody has a sentence for, such as a search replaced by a newer one.
local function searchRefusalText(why, cause)
    -- Buying can be switched off for a release while searching still works.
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

function own.runRefusalText(refusal)
    local why = type(refusal) == "table" and refusal.reason or nil
    if why == "throttled" then return TEXT.runThrottled() end
    if why == "nothing_to_run" then return TEXT.copyNothing() end
    if why == "merchant_rest" then return TEXT.merchantRest() end
    return searchRefusalText(why) or ""
end

-- ── Search ──

-- What a search for the row asks, or nil and the reason. A local line with no max price is still
-- searched and ranked cheapest first.
function own.searchFields(task)
    if isLocal(task) then
        local remaining = own.leftOf(task)
        return {
            itemId = task.itemId,
            -- Without the suffix the auction house finds nothing for gear.
            houseSuffix = ask("ShoppingHouseSuffix", task.itemId, task.suffix),
            retailKey = task.retailKey, family = task.retailKey and "buy" or nil,
            capCopper = task.capCopper,
            qty = remaining > 0 and remaining or (tonumber(task.requestedQty) or 1),
        }
    end
    local action, reason, cause = BBB:ShoppingAction(task.taskUid)
    if action == nil then return nil, reason or "client_error", true, cause end
    -- The pane already shows this reason in full.
    local block = own.planBlock(task, action)
    if block ~= nil then return nil, block.refusal end
    local itemId, suffixId = itemIdOf(action)
    if itemId == nil then return nil, "item_key_ambiguous" end
    return {
        itemId = itemId,
        suffixId = suffixId,
        houseSuffix = ask("ShoppingHouseSuffix", itemId),
        variant = action.variant,
        capCopper = select(1, BBB:ShoppingCap(task.taskUid)),
        maxTotalCopper = own.ceilingOf(action),
        qty = own.wantedQty(task, action),
        commodity = action.commodity,
        searchTerm = action.searchTerm,
    }
end

-- Build every search of a row here, so no caller drops one of its fields, such as a gear line's
-- version.
function own.searchRequest(uid, fields, extra)
    local request = { taskUid = uid }
    for name, value in pairs(fields) do request[name] = value end
    for name, value in pairs(extra) do request[name] = value end
    return request
end

-- Rank for the quantity that will be bought, since the limit on the whole purchase is checked
-- against the same units.
function own.wantedQty(task, action)
    local remaining = tonumber((ask("AHBuyRemaining", task, action)))
    -- After the player lowered the remaining count by their stock, the press buys no more than
    -- that.
    local bound = own.updatedClient() and own.stockBound(task) or nil
    if remaining ~= nil and bound ~= nil and bound > 0 and bound < remaining then
        remaining = bound
    end
    if remaining ~= nil and remaining > 0 then return remaining end
    return type(action) == "table" and tonumber(action.qty) or 1
end

-- The plan's limit on the whole purchase in copper, or nil.
function own.ceilingOf(action)
    local leaf = type(action) == "table" and action.maxTotalCopper or nil
    return type(leaf) == "table" and tonumber(leaf.copper) or nil
end

-- The answer for line `task`, let go of while its search was out, waits for it where the house keeps each
-- item's answer apart.
function own.setAside(task, reading)
    if type(reading) ~= "table" or reading.result == nil then reading = nil end
    if own.keepsReadings(task) then
        own.readings[task.taskUid] = reading
    elseif reading ~= nil and not reading.watch and ask("AuctionGeneration") == "modern" then
        own.heldReading = reading
    end
end

-- `runToken` comes from a run that hands over its line: the search then counts as part of the run,
-- which pauses the market scan only once.
function BBB:ShoppingSearch(runToken)
    -- The player asked for this search, so the line no longer counts as one the walk handed over. A
    -- refresh of a stale press keeps the mark.
    if own.refreshing ~= true then own.handOn, own.lostUid = nil, nil end
    local uid = selected
    local task = taskByUid(uid)
    if task == nil then return false, "plan_stale" end
    if task.retailKey and (runToken ~= nil or own.refreshing) then return false, "item_key_ambiguous" end
    local fields, reason, choke, cause = own.searchFields(task)
    if fields == nil then
        if choke then
            snapshot = { taskUid = uid, refusal = reason or "client_error", cause = cause }
            -- A neutral auction house refuses the task all visit, so the row says Blocked.
            if cause == "neutral_house" then own.recordStatus(uid, false, nil, reason) end
            BBB:ShoppingRefresh()
        end
        own.lapAnswered(uid, reason)
        return false, reason
    end
    -- A new search of the line that Watch's listing is on still counts as Watch's.
    local carried = own.watchCarry(uid)
    dropSnapshot()
    -- The bar keeps both prices of a moved listing until this search answers.
    local stands = type(stop) == "table" and stop.taskUid == uid and stop.rereading == true
    if not stands then abandonReviews(uid) end
    if notice ~= nil and notice.taskUid == uid then notice = nil end
    local serial, told = (own.searchSerial or 0) + 1, false
    own.searchSerial = serial
    local request = own.searchRequest(uid, fields, {
        -- Buy next acts on this answer, so on the legacy auction house the search ends on the page
        -- that holds the cheapest listing.
        endOnWinnersPage = true,
        band = type(runToken) == "string" and "P0b" or nil,
        runToken = type(runToken) == "string" and runToken or nil,
        -- Resends once a search the auction house never answered, while this line still waits for
        -- it on screen.
        resendOnce = (own.updatedClient() and type(runToken) ~= "string") or nil,
        resendWanted = function()
            return selected == uid and searchingUid == uid and not own.isWatchUid(uid)
                and own.lineInSight(uid) and not own.purchaseAfoot()
        end,
        -- A delayed retry goes out only while the line's tab is visible. Otherwise a Shopping line
        -- is searched when its tab is back.
        inSight = own.updatedClient() and function() return own.lineInSight(uid) end or nil,
        onDone = function(ok, result, why, answered)
            told = true
            -- The same line was searched again while this search was out, and the newer search
            -- answers.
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
                -- Stamped as the answer arrives, on the clock the confirm button measures age with.
                -- `funds` lets a gold shortage show what the player had then.
                reading = own.answered(task, { taskUid = uid, result = result,
                    revision = task.revision, at = frameNow(), funds = playerMoney(),
                    watch = carried ~= nil or nil, watchDwell = carried }, fields)
                result = reading.result
            elseif why ~= "ah_closed" and ask("AHSearchPreempted", why) ~= true then
                -- A search that lost its turn to another, or its house, leaves its line as not searched.
                reading = own.refusal(uid, why)
            end
            if (ok and type(result) == "table") or answered then own.crossReadings(uid) end
            if uid ~= selected then
                own.setAside(task, reading)
                reading = nil
            end
            if reading ~= nil then snapshot = reading end
            if not own.SAYS_NOTHING[why] and ask("AHSearchPreempted", why) ~= true then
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
        -- One that ended without a word has its line let go of here, before a run held for it goes on:
        -- the run may pick another line, or read this one, inside the call.
        if not told then
            if searchingUid == uid then searchingUid = nil end
            if uid == selected then snapshot = own.refusal(uid, why) end
            own.runGoesOn(why)
            BBB:ShoppingRefresh()
        end
        return false, why
    end
    BBB:ShoppingRefresh()
    return true, nil
end

-- ── Run the list ──
-- A run only searches; it arms nothing. Each search starts from the previous answer, never from a
-- timer. One token covers the run, so the market scan is paused once. It ends when the auction
-- house closes, on this file's own event, because `BBB:IsAuctionHouseOpen()` always answers nil
-- where the scanner is not loaded.

-- The most tasks a plan may hold (`limits.maxTasksPerPlan`), and the most lines the player's own lists may.
UI.SHOPPING_RUN_CACHE_MAX = 200 + BBB.SHOPPING_LOCAL_LINES_TOTAL_MAX

-- The reasons a search ends for that say nothing of its row, beside those of one that lost its turn
-- (BBB:AHSearchPreempted): the message limit, a fight and the end of the visit.
own.SAYS_NOTHING = { throttled = true, combat = true, ah_closed = true }

-- A row's status word. Never put a price in it.
local function statusFor(ok, result, why)
    if ok and type(result) == "table" then
        if #own.buyRows(result) > 0 then return "under_cap" end
        -- Listings under the max price, but none that may be bought.
        if type(result.rows) == "table" and #result.rows > 0 then return "blocked" end
        if result.soldOut == true then return "none_at_cap" end
        return "partial_sample"
    end
    if why == "own_auction_only" then return "own_only" end
    if why == "cap_missing" then return "needs_cap" end
    -- The sample held only the player's own listings, so nothing is known of the rest.
    if why == "own_only_in_sample" then return "partial_sample" end
    return "blocked"
end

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
        -- The whole search found none of the item at any price.
        noneListed = ok and type(result) == "table" and result.soldOut == true
            and (tonumber(result.matched) or 0) == 0
            and (tonumber(result.bidOnlyCount) or 0) == 0 or nil,
        revision = type(task) == "table" and task.revision or nil,
        at = type(at) == "number" and at or 0,
    }
end

own.recordStatus = recordStatus

function BBB:ShoppingRunStatus(taskUid)
    local entry = type(taskUid) == "string" and runCache[taskUid] or nil
    if type(entry) ~= "table" then return "not_searched" end
    return entry.status or "not_searched"
end

-- A copy, so a test cannot write to the cache.
BBB._seams.ShoppingRunCache = function()
    local out, count = {}, 0
    for uid, entry in pairs(runCache) do
        out[uid] = { status = entry.status, at = entry.at }
        count = count + 1
    end
    return out, count
end

-- At the end of a visit and when a new plan arrives. A change of auction house generation only
-- stops the run.
local function dropRunCache()
    runCache = {}
    runCacheCount = 0
end

-- A newer plan can reuse a task's id, which must not show the old status.
local planMoved = Surface.planWatch()

function own.noteGeneration()
    if own.inBatch then return false end
    local generation = ask("ShoppingLocalGeneration")
    -- A deal opening, changing or closing in Deals (WoW Forever) changes the rows too.
    local deals = own.watchOffered() and ask("WatchDealGeneration") or nil
    if deals ~= nil then generation = tostring(generation) .. ":" .. tostring(deals) end
    -- And so does a feed's.
    if own.feeds[1] ~= nil then
        generation = tostring(generation) .. ":" .. tostring(ask("ShoppingHeldGeneration"))
    end
    if generation == own.generationSeen then return false end
    own.generationSeen = generation
    invalidateTasks()
    return true
end

local function notePlanSequence()
    local movedLocal = own.noteGeneration()
    local moved, previous, sequenceMoved = planMoved()
    if not moved then return movedLocal end
    -- When the same plan only expires, the player's own lines keep their status.
    if previous ~= nil and sequenceMoved then
        dropRunCache()
        if run ~= nil then run.running = false end
    end
    invalidateTasks()
    return true
end

local runStep

-- `retryAfter` is the search limit's own figure. A closed client gate never stops a run, since
-- searches wait at it.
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
    elseif selected ~= nil and run.readSelected == selected and run.lastIssued ~= selected
        and not own.keepsReadings(taskByUid(selected)) then
        -- A later search has replaced the page this reading points at, so a purchase from it would
        -- be refused. Dropping it makes the pane offer a search.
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

-- A finished run with nothing selected picks the first line that has something to buy and searches
-- it again, because the legacy client no longer holds that line's page. Only for a line on screen.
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
    BBB:ShoppingSearch(run.token)
    return true
end

-- On Retail and WoW Forever a run that read the whole list ends on its first line with
-- something to buy, whatever stood selected at the press: not where the player has picked a
-- line since, is buying or typing in one, or looks at another list. Under All lists that is the first of the
-- picked line's own list, as the walk keeps to it (own.nextLine). Answers whether the selection
-- moved.
function own.selectFirstBuy()
    if run.serial ~= own.pickSerial or run.filter ~= own.filter or own.editorHeld()
        or own.buyingLine(selected) then
        return false
    end
    for _, row in ipairs(viewRows()) do
        if run.hits[row.taskUid] and (run.listKey == nil or row.listKey == run.listKey)
            and own.walkable(row) then
            if row.taskUid == selected or not own.bringUp(row.taskUid) then return false end
            if not searched() then BBB:ShoppingSearch(run.token) end
            return true
        end
    end
    return false
end

-- Later searches of the run replaced the page that the selected line's reading points at, so search
-- that line once more. Not needed when it was the last one searched.
function own.rereadSelected()
    -- The modern house keeps each item's answer apart, so a picked line is read again only where a
    -- later search of the same item replaced its reading.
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
        total = run.total, manual = run.manual,
        seconds = seconds,
        paceMillis = pace,
        -- Once the market scan lets go, a run it stopped reads as an ordinary stop.
        stopped = (run.stopped == "throttled" and run.sweep and own.sweepHold() == nil)
            and "stopped" or run.stopped,
        retryAfter = run.retryAfter,
        token = run.token,
    }
end

-- Starts at most one search; the next step comes from that search's completion.
local function stepOnce()
    -- Ask about the visit first: the coordinator's `epoch` also changes when a visit ends, so a
    -- close would otherwise read as a change of generation.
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
    if task == nil then
        run.again = true
        return
    end
    -- On the Classic clients nothing can be bought without a max price, so save the visit's limited
    -- searches.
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
        -- The priority of a run the player started: it skips the minimum wait between refreshes.
        band = "P0b",
        runToken = token,
        family = "buy",
        -- One that waits for the message limit goes out only while its run still goes on.
        inSight = function() return run ~= nil and run.token == token and run.running == true end,
        onDone = function(ok, result, why, answered)
            -- The answer belongs to a run that was since replaced.
            if run == nil or run.token ~= token then return end
            -- Stop cancels the search in flight, and its completion still arrives here.
            if run.running ~= true then
                BBB:ShoppingRefresh()
                return
            end
            if why == "throttled" then
                -- The search limit says nothing about this row, so its status stays.
                stopRun("throttled")
                return
            end
            if why == "combat" then
                -- Nor does a fight, and no other search goes out before it is over.
                own.runRefusal = { reason = why }
                stopRun(why)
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
            -- Set even for a refusal: a search refused after it went out still replaced the
            -- client's page.
            run.lastRead = uid
            if own.keepsReadings(task) then
                if (ok and type(result) == "table") or answered then own.crossReadings(uid) end
                own.readings[uid] = nil
                if uid ~= selected then own.readings[uid] = reading end
            end
            local hit = run.firstHit
            local found = reading ~= nil and #own.buyRows(result) > 0
            if found then run.hits[uid] = true end
            if uid ~= selected and found and (hit == nil
                or (run.place[uid] or 0) < (run.place[hit.taskUid] or 0)) then
                run.firstHit = { taskUid = uid, revision = reading.revision }
            end
            if uid == selected then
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
    -- Set before the call, because the search can complete inside it, and one that Stop cancels
    -- never reaches the lines above.
    run.lastIssued = uid
    local started, why = ask("AHSearch", request)
    if started ~= true then
        if why == "throttled" and run ~= nil and run.running == true then
            return stopRun("throttled")
        end
        -- The completion has already recorded any other refusal, so go on to the next row.
        if run ~= nil and run.running == true then run.again = true end
    end
end

-- A completion can fire inside the call that started the search. The flag turns that into a loop;
-- calling the next step directly would nest hundreds of calls.
runStep = function()
    if run == nil or run.running ~= true then return end
    if run.driving == true then
        run.again = true
        return
    end
    run.driving = true
    repeat
        run.again = false
        -- An error escaping here would leave `driving` set, and the run could then neither go on
        -- nor stop.
        local ok = pcall(stepOnce)
        if not ok then
            if run ~= nil then run.driving = false end
            return stopRun("client_error")
        end
    until run == nil or run.running ~= true or run.again ~= true
    if run ~= nil then run.driving = false end
end

-- A run held by the player's own search goes on when that search ends. Where yet another search
-- took the turn the run ends too, because a search sent from here would take the turn straight
-- back.
function own.runGoesOn(why)
    if run == nil or run.running ~= true or run.waits ~= true then return end
    run.waits = nil
    if ask("AHSearchPreempted", why) == true then
        stopRun("stopped")
    else
        runStep()
    end
end

-- Search order: first the player's lines whose known min buyout is within their max price, then the
-- rest, and last those with nothing listed at the last reading. Another player's price never
-- counts.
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

--- Returns false and a reason when nothing can be run.
function BBB:ShoppingRunStart()
    -- The rows of the list the player is looking at; a row bought in full or covered by what is
    -- held has nothing left to search for, nor one a merchant sells for less. Under All lists what a
    -- press on another character wrote is run only where a line of it is picked or nothing else is left.
    local tasks, theirs, his, before = {}, {}, false, own.contextListId()
    local manual = 0
    for _, task in ipairs(viewRows()) do
        if own.wants(task) then
            if task.retailKey then
                manual = manual + 1
            elseif own.leftToMerchant(task) then
                his = true
            elseif task.others and task.listId ~= before then
                theirs[#theirs + 1] = task
            else
                tasks[#tasks + 1] = task
            end
        end
    end
    if #tasks == 0 then tasks = theirs end
    if #tasks == 0 then return false, his and "merchant_rest" or "nothing_to_run" end
    local ready, reason, retryAfter = ask("AHReady", "buy")
    -- A client gate that is briefly closed is no reason to refuse: the first search waits at it.
    local gateWait = reason == "throttled" and ask("AHGateWaiting") == true
    if ready ~= true and not gateWait then
        return false, reason or "adapter_disabled", retryAfter
    end
    own.runRefusal = nil
    -- A run starts over, so skipped lines count again.
    own.passed, own.leftAlone = {}, {}
    -- Watch's listing is let go without marking it as passed, and a selected Watch item is
    -- deselected so the run can end on its own first hit.
    local hit = own.watchHit
    if type(hit) == "table" then ask("WatchHitGone", hit.taskUid) end
    if selected ~= nil and own.scopeOf(taskByUid(selected)) ~= "shopping" then BBB:ShoppingSelect(nil) end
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
        place = place,
        -- The selection at the start, so `own.selectFirstBuy` can tell whether the player has moved
        -- on since.
        hits = {},
        serial = own.pickSerial,
        listKey = picked ~= nil and picked.listKey or nil,
        index = 0,
        searched = 0,
        total = #queue, manual = manual,
        seconds = 0,
        running = true,
        epoch = type(state) == "table" and state.epoch or nil,
    }
    runStep()
    BBB:ShoppingRefresh()
    return true, nil
end

function BBB:ShoppingRunStop()
    if run == nil or run.running ~= true then return false end
    -- Stop first: `AHCancel` completes the search in flight inside the call, and a run still marked
    -- as running would record that for the interrupted row.
    run.running = false
    -- A run held by the player's own search has no search of its own in flight to cancel.
    if run.waits ~= true then pcall(BBB.AHCancel, BBB, nil, "cancelled") end
    return stopRun("stopped")
end

-- ── Stock in bags and bank ──
-- "Reduce remaining" lowers what the pane shows and what Buy next may buy, never the task's own
-- remaining count. "I already have these" closes the task as skipped, never completed, because the
-- website reads a completion as an exact delivery.

-- Over this many rows, the oldest are dropped first. A row just written, or one whose task the
-- current plan still holds, always stays.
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

-- A line of the player's own keeps its row through every edit of it.
local OWN_ROW = "@own"
local function markKey(task)
    if isLocal(task) then return tostring(task.taskUid) .. OWN_ROW end
    return tostring(task.taskUid) .. "@" .. tostring(task.revision)
end

-- `stockOffset` rows are `{ qty, at, who, done, low }`, on a line of the player's own with `want`, `base`,
-- `crafts`, `share` and `met` (own.takenOff), or `{ net, at }` (BBB:ShoppingNoteNet), and `marks` rows
-- `{ mark, at }`, with `at` in server time. Older saves hold the bare value, so read both.
local function rowValue(row, field)
    if type(row) == "table" then return row[field] end
    return row
end

-- Nil sorts as oldest. A NaN or infinite time counts as nil, or that row would never be dropped.
local function rowStamp(row)
    local at = type(row) == "table" and row.at or nil
    if type(at) ~= "number" or at ~= at or at >= math.huge or at <= -math.huge then
        return nil
    end
    return at
end

-- Every task of the plan, not only this character's: the stored table is shared by the whole
-- account. Nil when no plan can be read.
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

-- Drops the oldest rows over `cap`, undated ones first. When the plan cannot be read nothing is
-- dropped, since a row in use cannot be told apart.
local function pruneStore(rows, keep, cap)
    cap = math.max(1, math.floor(cap))
    -- A row of the player's own line goes with the line, whatever plan is resident.
    local lines = {}
    for _, list in ipairs(own.lists()) do
        for _, line in ipairs(list.lines or {}) do lines[line.key .. OWN_ROW] = true end
    end
    local count = 0
    for key in pairs(rows) do
        if tostring(key):sub(-#OWN_ROW) == OWN_ROW and not lines[key] then
            rows[key] = nil
        else
            count = count + 1
        end
    end
    if count <= cap then return end
    local resident = residentKeys()
    if resident == nil then return end
    local candidates = {}
    for key, row in pairs(rows) do
        if key ~= keep and not resident[key] and not lines[key] then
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

local function writeStamp()
    local now = ask("ServerNow")
    if type(now) ~= "number" then return nil end
    return now
end

-- The units of row `task`'s item this character can reach: its bags and bank, and on Retail and WoW
-- Forever what waits in its mailbox, but for `since` units bought and not collected. nil where the client
-- gives no count, and for one version of a piece of gear, which a count cannot tell from the others. Then
-- whether the count stands: a loading screen (`own.worldAt`, its end) takes the goods away and gives them back in
-- parts, and while some are on their way from the mailbox to the bags, which its count going down says, neither
-- holds them for a moment.
own.mailSeen = {}
own.MAIL_SETTLES = 10

function own.reach(task, since)
    if task.retailKey or (tonumber(task.suffix) or 0) ~= 0 then return nil end
    local count = own.stockCount(task)
    local back = own.worldAt == nil or frameNow() - own.worldAt >= BBB.ITEM_LOCK_WORLD_GRACE_SECONDS
    if count == nil or not own.updatedClient() then return count, back end
    local itemId = itemIdFor(task.taskUid)
    local mail, now = tonumber((ask("CraftMailCount", itemId))) or 0, frameNow()
    local seen = own.mailSeen[itemId]
    if seen == nil then
        seen = { mail = mail }
        own.mailSeen[itemId] = seen
    elseif seen.mail ~= mail then
        if mail < seen.mail then seen.at = now end
        seen.mail = mail
    end
    if (since or 0) > 0 then mail = tonumber((ask("CraftMailCount", itemId, since))) or 0 end
    return count + mail, back and (seen.at == nil or now - seen.at >= own.MAIL_SETTLES)
end

-- What a press took off row `task` as held and is held still: the count it stored, lowered to the fewest
-- this character has held since (goods used give the remainder back, and goods looted, bought ones
-- included, never raise it again; what the task bought since and is still in the mail is none of it), less
-- what the task had bought at the press, which the lane's own remainder already counts; or 0. A line of the
-- player's own leaves what else had a claim on them at the press (`base`, own.takeable), of which the share of
-- the crafts (`crafts`, and `share` what is left of it) goes as they use their goods. On another of their
-- characters than the one it was counted on (`who`) the count stands as that one left it.
-- With it the stored row, nil where none is in force.
function own.takenOff(task)
    -- Do not create the stored table just to read it.
    local store = shoppingStore()
    local offsets = store ~= nil and store.stockOffset or nil
    if type(offsets) ~= "table" then return 0 end
    local row = offsets[markKey(task)]
    local stored = tonumber(rowValue(row, "qty")) or 0
    if stored <= 0 then return 0 end
    local saved = type(row) == "table"
    -- On a line of the player's own it ends as the line asks for another amount or starts over.
    if isLocal(task) and (not saved or row.want ~= requestedOf(task)
        or doneOf(task) < (tonumber(row.met) or tonumber(row.done) or 0)) then
        offsets[markKey(task)] = nil
        return 0
    end
    local low, here = saved and tonumber(row.low) or stored, not saved or own.tookHere(row)
    local held, stands = nil, nil
    if here then
        held, stands = own.reach(task, saved and doneOf(task) - (tonumber(row.done) or 0) or nil)
    end
    if held ~= nil and held < low then
        low = held
        if saved and stands then row.low = held end
    end
    local base, crafts = saved and tonumber(row.base) or 0, saved and tonumber(row.crafts) or 0
    if crafts > 0 then
        if here then row.share = math.min(crafts, own.craftsClaim(task.itemId)) end
        base = base - crafts + (tonumber(row.share) or crafts)
    end
    local offset = math.min(stored, low - base) - (saved and tonumber(row.done) or 0)
    return offset > 0 and offset or 0, saved and row or nil
end

-- Whether a stored row's goods are this character's, whatever realm name the client files it under now: any row an
-- older version wrote.
function own.tookHere(row)
    local me = ask("GetCharacterKey")
    return row.who == nil or row.who == me or ask("SameCharacter", row.who, me) == true
end

--- The reduction in force for a task (own.takenOff). A line of the player's own that it covers, with what
--- the line bought since, is done from then on (`met`, what it had bought by then): the goods are used for
--- what they were bought for, and the line starts over when the player says so.
function BBB:ShoppingStockOffset(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return 0 end
    local offset, row = own.takenOff(task)
    if row == nil or not isLocal(task) then return offset end
    local left = math.max(0, requestedOf(task) - doneOf(task))
    if row.met == nil and offset > 0 and offset >= left then row.met = doneOf(task) end
    return row.met ~= nil and left or offset
end

--- What the player is shown as still wanted. Progress and completion use AHBuy.lua's own count
--- instead.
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

-- What Buy next may buy for a row where the player took off what they hold (Reduce remaining on a
-- synced row, BBB:ShoppingTakeHeld on a line of their own): the remaining the pane shows then, or nil where
-- no offset lowers it. It only ever lowers a purchase, and the lane's own remainder, its progress
-- and its completion never read it.
function own.stockBound(task)
    if type(task) ~= "table" then return nil end
    if BBB:ShoppingStockOffset(task.taskUid) <= 0 then return nil end
    if type(ask("AHBuyRemaining", task)) ~= "number" then return nil end
    return BBB:ShoppingRemaining(task)
end

-- The units a line of the player's own still wants, less what they took off as held.
function own.leftOf(task)
    return own.stockBound(task) or tonumber(task.remaining) or 0
end

-- Whether anything is left to buy of a row: neither bought in full, nor covered by what is held, nor a task the
-- player closed with "I have enough".
function own.wants(task)
    return not own.boughtOut(task) and own.stockBound(task) ~= 0
        and (isLocal(task) or not BBB:ShoppingIsSkipped(task.taskUid))
end

-- The bare `GetItemCount` is a deprecated alias that a later client may drop, so try `C_Item`
-- first.
local function itemCountFn()
    local ns = _G.C_Item
    if type(ns) == "table" and type(ns.GetItemCount) == "function" then
        return ns.GetItemCount
    end
    if type(_G.GetItemCount) == "function" then return _G.GetItemCount end
    return nil
end

-- Bags and bank together, or nil when the client gives no answer.
local function stockCount(task)
    local itemId = itemIdFor(task.taskUid)
    local getCount = itemCountFn()
    if itemId == nil or getCount == nil then return nil end
    local ok, count = pcall(getCount, itemId, true)
    if not ok or type(count) ~= "number" then return nil end
    return count
end
own.stockCount = stockCount

--- "Reduce remaining to N": records no receipt. Returns the stored count, or nil.
function BBB:ShoppingReduceRemaining(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return nil end
    local count = own.reach(task)
    if count == nil then return nil end
    if not own.storeOffset(task, { qty = count, done = doneOf(task), low = count }) then return nil end
    BBB:ShoppingRefresh()
    return count
end

-- One reduction kept for row `task`. A stop, a question or a yes over the row answered another
-- remaining: each stands down, as an edit of a line of the player's own does (own.lineEdited), and so
-- does a purchase standing for more than is left. Answers whether it was kept.
function own.storeOffset(task, row)
    local offsets = storeTable("stockOffset")
    if offsets == nil then return false end
    local key = markKey(task)
    row.at, row.who = writeStamp(), ask("GetCharacterKey")
    offsets[key] = row
    pruneStore(offsets, key, BBB.StoredBound(BBB.SHOPPING_STOCK_OFFSET_MAX, 500))
    abandonReviews(task.taskUid)
    if type(ack) == "table" and ack.taskUid == task.taskUid then ack = nil end
    if type(ackPrompt) == "table" and ackPrompt.taskUid == task.taskUid then ackPrompt = nil end
    own.handBack(task.taskUid)
    own.releaseOverBound(task)
    return true
end

-- ── What the player holds, off a line of their own (Retail and WoW Forever) ─

-- What line `task` bought this session, no more than it asks for.
function own.boughtSince(task)
    local before = own.boughtBefore ~= nil and own.boughtBefore[task.taskUid] or 0
    -- Reset since: every unit of the count is new.
    if doneOf(task) < before then own.boughtBefore[task.taskUid], before = 0, 0 end
    return math.min(doneOf(task) - before, requestedOf(task))
end

-- How many units of `itemId` here this character's crafts, quests and crates count on: all they still need past
-- what the lines a press of ours wrote for it have left to buy, a held leveling route's where there is such a line.
function own.craftsClaim(itemId)
    local written, onCrates, crate = nil, 0, ask("FavorListName")
    for _, other in ipairs(scopedTasks()) do
        if isLocal(other) and other.itemId == itemId and other.scope == "shopping" and own.pressWrote(other) then
            if other.listName == crate then
                onCrates = onCrates + (tonumber(other.remaining) or 0)
            else
                written = (written or 0) + (tonumber(other.remaining) or 0)
            end
        end
    end
    -- A route shopped for takes its goods with a line and without one.
    local apart = written == nil
    for _, route in ipairs(apart and ask("LevelingRouteLists") or {}) do
        apart = apart and ask("BoughtSpan", route.line) == nil
    end
    -- The count is 0 with "Keep needed items" off, for the crates too.
    local need = tonumber((ask("NeedCount", itemId, apart))) or 0
    local crates = math.min(need, tonumber((ask("CrateNeeds") or {})[itemId]) or 0)
    return math.max(0, need - crates - (written or 0)) + math.max(0, crates - onCrates)
end

-- The units of line `task`'s item this character holds that something else has a claim on: what was taken off
-- other lines as held here, what they bought this session, or before a /reload and still in the mail, and what the
-- crafts count on (own.craftsClaim), second. So no unit comes off two lines.
function own.claimedElsewhere(task)
    local claimed, since, ever, crafts = 0, 0, 0, own.craftsClaim(task.itemId)
    local store = shoppingStore()
    for key in pairs(store ~= nil and type(store.stockOffset) == "table" and store.stockOffset or {}) do
        local other = taskByUid(tostring(key):match("^(.*)@"))
        if other ~= nil and other.taskUid ~= task.taskUid and markKey(other) == key
            and itemIdFor(other.taskUid) == task.itemId then
            local units, row = own.takenOff(other)
            if row == nil or own.tookHere(row) then claimed = claimed + units end
        end
    end
    for _, other in ipairs(scopedTasks()) do
        if isLocal(other) and other.itemId == task.itemId and other.taskUid ~= task.taskUid
            and other.scope == "shopping" and not own.pressWrote(other)
            and other.listName ~= ask("CraftShopListName") then
            since, ever = since + own.boughtSince(other), ever + doneOf(other)
        end
    end
    local coming = (tonumber((ask("BoughtComing", task.itemId))) or 0) - doneOf(task)
    return claimed + crafts + math.max(since, math.min(ever, coming)), crafts
end

-- What taking off what is held would lower line `task`'s remaining by now, whether nothing is left to
-- buy then, and the row own.storeOffset keeps for it; 0 for a line it is no answer for: one of
-- Watch's, one bought in full, one a press of ours keeps net of what is held (own.netted), and one whose
-- last purchase, which may be held already, is not confirmed yet.
function own.takeable(task)
    if not isLocal(task) or task.scope ~= "shopping" or not own.updatedClient() or own.boughtOut(task)
        or own.netted(task) or own.lineHeld(task.taskUid) then
        return 0
    end
    local held = own.reach(task)
    if held == nil then return 0 end
    local done, base, crafts = doneOf(task), own.claimedElsewhere(task)
    local wanted = requestedOf(task) - done
    local free = math.min(wanted, held - done - base)
    local more = free - BBB:ShoppingStockOffset(task.taskUid)
    if more <= 0 then return 0 end
    return more, free >= wanted, { qty = done + free, done = done, low = held, want = requestedOf(task),
        base = base > 0 and base or nil, crafts = crafts > 0 and crafts or nil }
end

-- Whether line `task` leaves out what is held already: a press of ours wrote it as it stands, for this
-- character or for another of the account, which shares the lists.
function own.netted(task)
    if own.pressWrote(task) then return true end
    local store = shoppingStore()
    local row = store ~= nil and type(store.stockOffset) == "table" and store.stockOffset[markKey(task)] or nil
    return type(row) == "table" and row.net ~= nil and row.net == requestedOf(task)
end

-- A line a press of ours wrote is the player's from now on: they asked for it again themselves, by an amount
-- typed or Reset bought, or named its list anew, so nothing takes it down with the crafts it was written for,
-- whatever amount it has or comes to have. Answers whether a press of ours had written it.
function own.makeTheirs(task)
    if not isLocal(task) then return false end
    local mark, store = own.markOf(task), shoppingStore()
    if mark ~= nil then
        ask("BoughtSetLineMark", tonumber(tostring(task.taskUid):match("%.(%d+)$")), nil, nil)
        own.marksRead = nil
    end
    local row = store ~= nil and type(store.stockOffset) == "table" and store.stockOffset[markKey(task)] or nil
    local net = type(row) == "table" and row.net ~= nil
    if net then own.dropOffset(task) end
    return mark ~= nil or net
end

--- Lines of the player's own that a press of ours just wrote, `{ [key] = quantity }`, each net of what is
--- held (Bought.lua): kept beside what is taken off the others, for every character of the account.
function BBB:ShoppingNoteNet(lines)
    local offsets = next(lines) ~= nil and storeTable("stockOffset") or nil
    if offsets == nil then return end
    for key, qty in pairs(lines) do offsets[key .. OWN_ROW] = { net = qty, at = writeStamp() } end
    pruneStore(offsets, nil, BBB.StoredBound(BBB.SHOPPING_STOCK_OFFSET_MAX, 500))
end

-- The mark a press of ours left on line `task` (Bought.lua's), or nil.
function own.markOf(task)
    local generation = ask("ShoppingLocalGeneration")
    if own.marksRead == nil or own.marksGeneration ~= generation then
        own.marksRead, own.marksGeneration = ask("BoughtLineMarks") or {}, generation
    end
    return own.marksRead[tonumber(tostring(task.taskUid):match("%.(%d+)$")) or 0]
end

-- Whether a press of ours wrote line `task` as it stands (Bought.lua's marks: Shop missing and the
-- like), for a need of this character's that it nets of stock itself: one on the crates' list whose mark names no
-- amount is an older build's, which nothing takes down (BBB:FavorShopSettle).
function own.pressWrote(task)
    local mark = own.markOf(task)
    if mark == nil or task.suffix ~= nil or task.retailKey or mark.item ~= task.itemId then return false end
    if mark.wrote == nil then return mark.rev == task.revision and task.listName ~= ask("FavorListName") end
    return mark.wrote == task.requestedQty
end

-- What was taken off row `task` as held, let go.
function own.dropOffset(task)
    local store = shoppingStore()
    if store ~= nil and type(store.stockOffset) == "table" then store.stockOffset[markKey(task)] = nil end
end

-- The rows of the player's list `listId`, in its order, as a mount lists them.
function own.listTasks(listId)
    local out = {}
    for _, task in ipairs(scopedTasks()) do
        if isLocal(task) and task.scope == "shopping" and task.listId == listId then out[#out + 1] = task end
    end
    return out
end

--- Take what this character holds of a line of the player's own off what is left to buy of it: the
--- Quantity line's press. The line's Quantity stays, nothing is bought, and goods used since, or
--- another amount, put the units back. Answers how many came off, or nil.
function BBB:ShoppingTakeHeld(uid)
    local task = taskByUid(uid or selected)
    if task == nil then return nil end
    own.settleDrafts()
    task = taskByUid(task.taskUid) or task
    local more, _, row = own.takeable(task)
    if more <= 0 or not own.storeOffset(task, row) then return nil end
    own.lineEdited(task.taskUid)
    BBB:ShoppingRefresh()
    return more
end

--- The same for every line of the player's list `listId`, one after the other, so a unit two of its
--- lines ask for comes off one. Answers how many lines it lowered; `say(count)` runs before the repaint.
function BBB:ShoppingTakeAllHeld(listId, say)
    own.settleDrafts()
    local lowered = 0
    for _, task in ipairs(own.listTasks(listId)) do
        local more, _, row = own.takeable(task)
        if more > 0 and own.storeOffset(task, row) then
            lowered = lowered + 1
            own.lineEdited(task.taskUid)
            local reading = own.readings[task.taskUid]
            if reading ~= nil then own.readings[task.taskUid] = own.reranked(task, reading) end
        end
    end
    if say ~= nil then say(lowered) end
    BBB:ShoppingRefresh()
    return lowered
end

-- Whether any line of list `listId` would be lowered by it.
function own.listHeld(listId)
    for _, task in ipairs(own.listTasks(listId)) do
        if own.takeable(task) > 0 then return true end
    end
    return false
end

-- ── Start over ──────────────────────────────────────────────────────────────

-- The player's list on show with nothing left to buy on it at the auction house, or nil: one of their
-- own, shown by itself or the only one there is. What a merchant sells for less a run leaves to him, and one
-- line at least has to be one that starts over (own.startsOver).
function own.finishedList()
    local lists = own.lists()
    local listId = own.filterListId(own.filter)
    if listId == nil and own.filter == "all" and #lists == 1 and not own.hasPlanRows() then
        listId = lists[1].id
    end
    local done = false
    for _, task in ipairs(listId ~= nil and own.updatedClient() and viewRows() or {}) do
        if not own.wants(task) then
            done = done or own.startsOver(task)
        elseif not own.leftToMerchant(task) then
            return nil
        end
    end
    return done and listId or nil
end

--- Every line of the player's list `listId` wants its whole amount again: what it bought and what was
--- taken off as held both go, but for a line whose purchase is not confirmed yet and one a press of ours
--- keeps (own.netted), whose goods were bought for crafts that are over, and a deal's, whose price is. The
--- first one comes up. Buys nothing. Answers how many lines start over.
function BBB:ShoppingStartOver(listId)
    own.settleDrafts()
    local again = 0
    for _, task in ipairs(own.listTasks(listId)) do
        if not own.lineHeld(task.taskUid) and not own.netted(task) and task.origin ~= "deals" then
            own.dropOffset(task)
            BBB:ShoppingLocalResetBought(task.taskUid)
            own.readings[task.taskUid], own.passed[task.taskUid] = nil, nil
            own.leftAlone[task.taskUid] = nil
            own.lineEdited(task.taskUid)
            again = again + 1
        end
    end
    if again > 0 then
        own.say(nil)
        BBB:ShoppingShowList(listId)
    end
    return again
end

local function planStamps(taskUid)
    local stamps = ask("WorkflowReceiptStamps")
    if type(stamps) ~= "table" then return nil end
    local task = taskByUid(taskUid)
    if task == nil then return nil end
    stamps.taskUid, stamps.taskRevision = task.taskUid, task.revision
    return stamps
end

--- "I already have these": records a skip, never a completion. Returns whether it was recorded.
function BBB:ShoppingAlreadyStocked(taskUid)
    local task = taskByUid(taskUid or selected)
    if task == nil then return false end
    local marks = storeTable("marks")
    if marks ~= nil then
        local key = markKey(task)
        marks[key] = { mark = "skipped", at = writeStamp() }
        pruneStore(marks, key, BBB.StoredBound(BBB.SHOPPING_MARKS_MAX, 500))
    end
    if task.source == "plan" then
        abandonReviews(task.taskUid)
        own.releaseStanding(nil, task.taskUid)
        if selected == task.taskUid then dropSnapshot() end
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

-- The last check passes the plan's own record, since a view may still hold an earlier revision.
function BBB:ShoppingIsSkipped(taskOrUid)
    local task = type(taskOrUid) == "table" and taskOrUid or taskByUid(taskOrUid or selected)
    if task == nil then return false end
    -- A read, as ShoppingStockOffset's: a mark nobody pressed is no table to create.
    local store = shoppingStore()
    local marks = store ~= nil and store.marks or nil
    return type(marks) == "table" and rowValue(marks[markKey(task)], "mark") == "skipped"
end

--- The player says they checked their mail, which clears an unconfirmed purchase. Only this
--- character's: another character's is still waiting for its own invoice.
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
        -- If the purchase did go through, the listings have changed since this reading, so the next
        -- purchase needs a new search.
        if type(snapshot) == "table" and snapshot.taskUid == selected then dropSnapshot() end
        own.forgetRunReading(selected)
        BBB:ShoppingRefresh()
    end
    return retired
end

-- This character's unconfirmed purchase of the selected task, or nil.
local function outstandingAttempt()
    local pending = ask("AHBuyPending", { here = true })
    if type(pending) ~= "table" then return nil end
    for _, held in ipairs(pending) do
        if held.taskUid == selected then return held end
    end
    return nil
end

-- Another character's unconfirmed purchase of the selected task at this market. It blocks the row
-- too, but only that character can clear it.
function own.attemptElsewhere()
    if outstandingAttempt() ~= nil then return nil end
    local pending = ask("AHBuyPending", { market = true })
    if type(pending) ~= "table" then return nil end
    for _, held in ipairs(pending) do
        if held.taskUid == selected then return held end
    end
    return nil
end

-- Whether the press waits at Complete purchase over a stop, such as a changed quote. The client
-- then holds a purchase that the player may decline.
function own.quoteHeld(detail)
    local press = type(detail) == "table" and detail.buyCommodity or nil
    if type(press) ~= "table" or call(press, "Phase") ~= "review" then return false end
    local stage = call(press, "Stage")
    return type(stage) == "number" and stage > 1
end

--- Declines a risen quote and gives the client's purchase back; buys nothing.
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

-- Where Skip goes next, or nil at the end. Skip buys nothing and records nothing: passing a task is
-- not declining it.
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

-- ── The left pane's columns ──
-- Never sortable: the list is a work queue in the player's order. `dropOrder` is the order in which
-- columns leave a narrow pane. A synced row's max price is known only after a search, so its cell
-- says "Synced".
local LIST_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true,
      minWidth = UI.SHOPPING_LIST_ITEM_MIN_WIDTH, sortable = false },
    { key = "qty", cell = "text", titleId = "QTY", dropOrder = 2,
      width = UI.SHOPPING_LIST_QTY_MIN_WIDTH, maxWidth = UI.SHOPPING_LIST_QTY_WIDTH,
      sample = function(measure) return COLS.qtyFloor(measure) or COLS.widestQty() end,
      -- Stays beside the status before the Max price column does.
      floorSample = function(measure) return COLS.qtyFloor(measure) end,
      shrinksAfterDrops = true, sortable = false, justify = "RIGHT" },
    { key = "cap", cell = "money", titleKey = "SHOP_COL_MAX_PRICE",
      titleFallback = "Max price", dropOrder = 1, sortable = false, justify = "RIGHT" },
    -- The extra gap keeps the number before it from reading as one phrase with the status.
    { key = "status", cell = "badge", titleId = "STATUS", dropOrder = 3,
      width = UI.SHOPPING_LIST_STATUS_WIDTH, minWidth = UI.SHOPPING_LIST_STATUS_KEEP,
      maxWidth = UI.SHOPPING_LIST_STATUS_MAX_WIDTH,
      sample = function(measure) return COLS.widestStatus(measure) end, sortable = false,
      -- To keep Max price the status may narrow only as far as its words allow, never so far that a
      -- word is cut. Once Max price has gone it may narrow to `minWidth`, even if that cuts a word,
      -- so that the quantity stays.
      floorSample = function(measure) return COLS.statusFloor(measure) end,
      shrinksAfterDrops = 1, inset = UI.SHOPPING_LIST_STATUS_INSET },
}

function TEXT.syncedMark() return label("SHOP_ROW_SYNCED", "Synced") end

-- The row's word for `COLS.badge`, which never carries a price. The Classic clients' own: Retail and WoW
-- Forever draw a Cost column in the Status column's place (`own.costToken`).
local function statusToken(task)
    if own.boughtOut(task) then return "bought" end
    -- With no max price nothing is bought until one is set.
    if isLocal(task) and task.capCopper == nil then return "needs_cap" end
    -- On any row: "Not searched" over an unconfirmed purchase would invite a second one.
    if own.pendingUids[task.taskUid] then return "unconfirmed" end
    local state = task.taskUid == selected and BBB:ShoppingRenderState() or nil
    if state == "unconfirmed" then return "unconfirmed" end
    -- Buying is switched off for this addon release.
    if ask("ActionFamilyReleaseOff", "buy") == true then return "paused" end
    if state ~= nil then
        -- Asked only for the selected row, since each answer costs a read of the plan.
        local block = not isLocal(task) and own.planBlock(task, (BBB:ShoppingAction(task.taskUid)))
        if block then return block[1] == "SHOP_SKIPPED" and "skipped" or "blocked" end
        if state == "active" then return "searched" end
    end
    if BBB:ShoppingIsSkipped(task.taskUid) then return "skipped" end
    local status = BBB:ShoppingRunStatus(task.taskUid)
    if COLS.badge[status] ~= nil then return status end
    return "waiting"
end

-- The Shopping mounts share one provider; the Watch tab (WoW Forever) has its own.
own.PROVIDER = {}
own.PROVIDER.__index = own.PROVIDER

function own.newProvider(columns)
    return setmetatable({
        columns = columns,
        cache = (type(UI.RowCache) == "function") and UI.RowCache(columns) or nil,
        rows = {},
        itemIds = {},
        -- Ids on screen, so an item-info event for any other item repaints nothing.
        itemSet = {},
        indexOf = {},
        -- What each row's texts were made from, so a refill formats only the rows that changed.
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

-- The widest quantity shown now, so the room "999/999" would take goes to the item's name. Nil
-- before any row has text.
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

-- The widest status word shown now, or nil with no rows.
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

-- With the auction house closed, a plan row may have no item id yet. It then shows the task's title
-- with this icon, as plain text so that it is never looked up as an item.
UI.SHOPPING_TITLE_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

-- `suffix`: a line's version, named in full with its tail kept whole and linked as that
-- version; until the item's own name is cached the cell binds the item as today.
-- `link`: the exact listing's own link, where the surface holds one (a hit's row).
-- `subline`: a list row's second line, where the list draws one: a variant's suffix stands
-- there whole and the cell names the item.
-- `quality`: what an item without a version is coloured by, where the surface colours names.
local function bindItem(cell, itemId, title, suffix, link, subline, split, quality, retailKey)
    if cell == nil or type(cell.SetItem) ~= "function" then return end
    local titled = itemId == nil and type(title) == "string" and title ~= ""
    local name, tail
    if retailKey and type(cell.BindItem) == "function" then
        name, tail = own.versionName(itemId, nil, retailKey, true)
    elseif itemId ~= nil and (tonumber(suffix) or 0) > 0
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
            below = retailKey and tail:sub(#BBB.JoinSeparator() + 1) or tail:match("^%s*(.-)$")
            local head = name:sub(1, #name - #tail)
            -- Keep the whole version even when the rest of the name cannot join it.
            if retailKey and split and split.whole == name and #split.below <= UI.UNTRUSTED_DEFAULT_BYTES
                and call(subline, "SetUntrusted", split.below) then
                local room = BBB.PlainValue(call(subline, "GetWidth"))
                local need = UI.TextWidth(subline, 0)
                if type(room) == "number" and need > 0 and need + 1 <= room then
                    head, below = split.head, split.below
                end
            end
            name, tail = head, nil
        elseif split and (tonumber(suffix) or 0) == 0 and type(cell.BindItem) == "function" then
            name, below = split.head, split.below
        end
        call(subline, "SetUntrusted", below or "")
    end
    if name ~= nil then
        cell:BindItem(itemId, name, own.itemQuality(itemId), link, tail)
    elseif itemId ~= nil then
        cell:SetItem(itemId, quality)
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
        -- `SetItem` has just drawn the item's own icon, so remove the grey tint.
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
        self.nameFolds and self.nameFolds[task.retailKey or itemId], nil, task.retailKey)
    -- `SetUntrusted` rather than `SetText`: it cleans the text and skips a value it already shows.
    if cells.qty ~= nil and type(cells.qty.SetUntrusted) == "function" then
        cells.qty:SetUntrusted(self.cache:Get(index, "qty") or "")
    end
    -- A list with a Cost column draws its own cell in this place.
    local badge = cells.status
    if badge ~= nil and self.bindCost ~= nil then
        self:bindCost(badge, index, task)
    elseif badge ~= nil and type(badge.SetState) == "function" then
        local badges = self.badges or COLS.badge
        local spec = badges[self.cache:Get(index, "status") or ""] or badges.waiting
            or badges.watch_ready
        badge:SetState(spec[1], spec[2], spec[3], spec[4])
    end
    local cap = cells.cap
    if cap ~= nil and type(cap.SetCopper) == "function" then
        if isLocal(task) then
            cap:SetCopper(task.capCopper)
        elseif cap._content ~= "label" or cap._resolver ~= TEXT.syncedMark then
            cap:SetResolver(TEXT.syncedMark)
        end
    end
end

-- ── Watch's own list (WoW Forever) ──

-- Separate from `COLS.status`, so Watch's words do not widen Shopping's status column.
own.WATCH_STATUS = {
    bought = COLS.status.bought,
    unconfirmed = COLS.status.unconfirmed,
    paused = COLS.status.paused,
    watch_ready = function() return label("SHOP_STATUS_WATCH_READY", "Ready") end,
    watching = function() return label("SHOP_STATUS_WATCHING", "Watching") end,
    watch_found = function() return label("SHOP_STATUS_WATCH_FOUND", "Found") end,
    watch_cannot = function() return label("SHOP_STATUS_WATCH_CANNOT", "Can't watch") end,
    watch_needs_cap = COLS.status.needs_cap,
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
    watch_needs_cap = COLS.badge.needs_cap,
    watch_out = { "muted", "SHOP_STATUS_WATCH_OUT", "Not watched" },
    none_listed = { "muted", "SHOP_STATUS_NONE_LISTED", "Nothing listed" },
    none_at_cap = COLS.badge.none_at_cap,
    blocked = COLS.badge.blocked,
    partial_sample = COLS.badge.partial_sample,
    own_only = COLS.badge.own_only,
}

-- The columns of `LIST_COLUMNS`, measured from the rows shown, as the list holds at most ten. On a
-- narrow pane the quantity goes first, because Watch compares listings with the max price.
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

-- The first word that applies: the running session's, else the reason Start would not take the
-- item. `own.watchVerdicts` and `own.watchSession` are read once per refill.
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
        -- This paint can run before Watch records the hit, so the hit this file has taken counts
        -- too.
        local taken = own.watchHit
        if session.hitUid == task.taskUid
            or (type(taken) == "table" and taken.taskUid == task.taskUid) then
            return "watch_found"
        end
        local word = ask("WatchLineStatus", task.taskUid)
        if word == "done" then return "bought" end
        if word == "unconfirmed" then return "unconfirmed" end
        if word == "watching" then return "watching" end
        -- The last search found a listing that the final check refused.
        if word == "blocked" then return "blocked" end
        -- Not in this session: say so if Start would have taken the item, else fall through to the
        -- reason.
        if word ~= nil or verdict == nil or verdict == false then return "watch_out" end
    end
    if verdict == "phrase_needs_cap" then return "watch_needs_cap" end
    if verdict == "needs_typed" or verdict == "ambiguous" or verdict == "duplicate"
        or verdict == "needs_version" or verdict == "version_unknown" or verdict == "pane" then
        return "watch_cannot"
    end
    if verdict == "done" then return "bought" end
    if verdict == "unconfirmed" then return "unconfirmed" end
    return own.watchSearchedToken(task) or "watch_ready"
end

-- What this visit's last search found, as long as the item has not been edited since.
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

-- Texts are made here when data changes, because `bind` runs for every row on every scroll step.
-- Only changed rows are formatted again.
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
        -- Asked on every refill: an id the plan refused while the auction house was closed becomes
        -- known once it opens.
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
            -- A phrase asks for no number of anything.
            target.cache:Set(index, "qty", task.phrase ~= nil and "" or TEXT.listQuantity(done, wanted))
            target.cache:Set(index, "status", status)
        end
    end
    -- Clears the texts of rows that a shorter list no longer has.
    for index = #rows + 1, (target.memoCount or 0) do
        target.cache:InvalidateRow(index)
        target.memo[index] = nil
        target.itemIds[index] = nil
    end
    target.memoCount = #rows
    return target
end

local function refillProvider()
    -- Read once per refill; the status functions look each row up here.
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
        own.watchVerdicts, own.watchSession = ask("WatchLineVerdicts"), ask("WatchState")
        own.refillInto(watching, own.watchRows(), own.watchStatusToken)
        own.watchVerdicts, own.watchSession = nil, nil
    end
    for _, feed in ipairs(own.feeds) do feed:provide(own.rowsBeside({ feed = feed })) end
    return provider
end

-- ── Questions before a purchase ──
-- Some of AHBuy.lua's refusals are questions, such as a stack larger than needed or an old max
-- price. Saying yes buys nothing: the next Buy press runs every check again with the yes attached.
-- Most answers hold only for the one listing asked about.

ACK.overDelivery = "over_delivery"
ACK.capStale = "cap_stale"
ACK.capOverHeld = "cap_over_held"
ACK.capUnheld = "cap_unheld"

-- Nil for a refusal that is a stop, not a question.
local function ackKindFor(reason, refusal)
    if reason == "over_delivery_unconfirmed" then return ACK.overDelivery end
    if reason == "cap_over_held" then
        if type(refusal) == "table" and refusal.unheld == true then return ACK.capUnheld end
        return ACK.capOverHeld
    end
    if reason == "cap_stale" then
        -- When the max price is far too old, no yes can clear it, so offer none.
        if type(refusal) == "table" and refusal.hard == true then return nil end
        return ACK.capStale
    end
    return nil
end

-- Every number comes from AHBuy.lua's refusal; nothing is counted here.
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
        -- `fill`: a line with no max price. `spread`: no price is held for the item, so its
        -- cheapest unit is the one named.
        fill = type(refusal) == "table" and refusal.fill == true or nil,
        spread = type(refusal) == "table" and refusal.spread == true or nil,
        -- The price this session's buying of the item started at.
        began = type(refusal) == "table" and refusal.began == true
            and tonumber(refusal.heldCopper) or nil,
    }
    if kind == ACK.capOverHeld and type(refusal) == "table" then
        ackPrompt.held = { basis = refusal.basis, source = refusal.source,
            asOf = refusal.asOf, fromScan = refusal.fromScan, fetchedAt = refusal.fetchedAt }
    end
    return ackPrompt
end

-- The open question, unless the player has moved to another task or listing.
local function ackPromptLive()
    if type(ackPrompt) ~= "table" then return nil end
    if ackPrompt.taskUid ~= selected then return nil end
    if ackPrompt.row ~= BBB:ShoppingListing() then return nil end
    return ackPrompt
end

-- Whether the yes to a larger stack still matches the remaining count it was asked about.
function own.overDeliveryYesHolds(task)
    if type(ack) ~= "table" or not ack[ACK.overDelivery] or type(task) ~= "table" then
        return false
    end
    local bound
    if isLocal(task) then
        bound = own.leftOf(task)
    else
        bound = own.stockBound(task) or tonumber((ask("AHBuyRemaining", task)))
    end
    return bound == nil or ack.remaining == nil or bound == ack.remaining
end

local function withAcks(task, row, request)
    -- With no known price for the item, the yes is about the max price itself, so it holds for
    -- every listing of the visit.
    local unheld = own.unheldYes
    if type(unheld) == "table" and unheld.taskUid == task.taskUid
        and unheld.revision == task.revision then
        request.capUnheldAck = unheld.cap
    end
    -- This yes holds for the line while the two prices it named stay the same.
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
    -- AHBuy.lua accepts the yes only for these two prices.
    if ack[ACK.capOverHeld] then request.capOverHeldAck = ack[ACK.capOverHeld] end
    return request
end

--- The player's yes to the open question. Buys nothing: it drops the review so that the press arms
--- again with the yes attached. Returns whether a question was answered.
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
            -- AHBuy.lua accepts a yes only for the kind of question it answers.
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

-- Whether the price named in the open question is still the item's. If it moved or may no longer be
-- shown, the question is dropped and the next press reads it again.
function own.heldStands(taskUid)
    local prompt = ackPromptLive()
    if prompt == nil then return false end
    local held = own.heldFigureFor(prompt.taskUid, prompt.itemId)
    if prompt.kind == ACK.capOverHeld and prompt.spread then
        -- This compares with the cheapest unit listed, so it stands while the item has no known
        -- price.
        if held == nil then return true end
    elseif prompt.kind == ACK.capOverHeld then
        if held ~= nil and held.copper == prompt.heldCopper then return true end
    elseif prompt.kind == ACK.capUnheld then
        -- Once a price is known, the comparison with it replaces this question.
        if held == nil then return true end
    else
        return false
    end
    ackPrompt = nil
    abandonReviews(taskUid)
    own.scheduleRefresh()
    return false
end

-- ── Refresh ──

-- At most one repaint per frame.
local scheduleRefresh = Surface.refreshScheduler(function()
    pcall(BBB.ShoppingRefresh, BBB)
end)
own.scheduleRefresh = scheduleRefresh

-- Never merged with a pending repaint: that one could run before AHBuy.lua has recorded the quote
-- this event brought.
local runQuoteRefresh = function()
    own.releaseStray()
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

local function eachButton(fn)
    for _, view in ipairs(views) do
        local detail = view.detail
        if type(detail) == "table" then
            fn(view, detail.buy)
            fn(view, detail.buyCommodity)
        end
    end
end

-- Retail and WoW Forever. The newer press behaviour stays off the Classic clients.
own.updatedClient = updatedClient

-- Cancel an unpaid quote for any task but `keep`, or just the task `only` the player closed.
function own.releaseStanding(keep, only)
    eachButton(function(view, button)
        local stage, phase = call(button, "Stage"), call(button, "Phase")
        if type(stage) ~= "number" then return end
        local asking = stage == 1 and phase == "pending" and button == view.detail.buyCommodity
        if not asking and (stage <= 1 or phase ~= "armed") then return end
        local ctx = call(button, "Context")
        local owner = type(ctx) == "table" and ctx.taskUid or nil
        if owner == keep or (only ~= nil and owner ~= only) then return end
        -- The client holds only one purchase, and it may be another view's.
        local quote = ask("AHBuyQuote")
        if type(quote) == "table" and quote.taskUid == owner then ask("AHBuyCancelPurchase") end
        call(button, "Disarm")
    end)
end

-- The player changed a figure of `uid` while it stood at Complete purchase: cancel the client's
-- purchase and return to Buy next, so the press never pays for the old figures.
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
    -- A first press still waiting for its quote is left alone; `own.releaseMoved` handles the quote
    -- when it lands.
    local quote = ask("AHBuyQuote")
    if standing and type(quote) == "table" and quote.taskUid == uid then
        ask("AHBuyCancelPurchase")
    end
end

-- Cancels a quote that arrived for the line as it was before an edit.
function own.releaseMoved(task)
    local quote = ask("AHBuyQuote")
    if type(task) == "table" and type(quote) == "table" and quote.taskUid == task.taskUid
        and quote.taskRevision ~= task.revision then
        own.handBack(task.taskUid)
    end
end

-- Cancels a purchase for more than the remaining count now shown, unless the game is already
-- confirming it.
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

-- Cancels a quote that arrived for a task no longer selected.
function own.releaseStray()
    if own.updatedClient() then own.releaseStanding(selected) end
end

-- Clears the stops over `uid` (all when nil), or over every task but `keep`. One at Complete
-- purchase also gives the client's purchase back.
abandonReviews = function(uid, keep)
    eachButton(function(_, button)
        if type(button) ~= "table" or call(button, "Phase") ~= "review" then return end
        local ctx = call(button, "Context")
        local owner = type(ctx) == "table" and ctx.taskUid or nil
        if uid ~= nil and owner ~= nil and owner ~= uid then return end
        if keep ~= nil and owner == keep then return end
        local stage = call(button, "Stage")
        if type(stage) == "number" and stage > 1 then
            -- Cancel without a reason: it then counts as the player's own cancel. Only for this
            -- press's task, as the client's one purchase may be another view's.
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

--- Another buy window took the client's one purchase. The press returns to its first step, the bar
--- says why, and the reading is dropped so the next step is a search. A purchase already being
--- confirmed is left to settle.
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

-- ── The result of a purchase ──
-- AHBuy.lua decides whether a sent purchase succeeded, and the press is told; it must never call a
-- purchase unknown that the client confirmed.

local function observeSeconds()
    return math.max(0, tonumber(BBB.AH_BUY_OBSERVE_SECONDS) or 10)
end

-- One second after AHBuy.lua's own limit, so its verdict always comes first.
local function pressDeadline()
    return observeSeconds() + 1
end

local dropBoughtRow

-- A purchase used up what the last search read, so the row's word and "every item has been
-- searched" no longer hold.
function own.forgetRunReading(uid)
    own.displaced[uid] = nil
    if runCache[uid] ~= nil then
        runCache[uid] = nil
        runCacheCount = runCacheCount - 1
    end
    if run ~= nil and run.running ~= true then run = nil end
end

-- Whether a line's editor holds unsaved text (Retail and WoW Forever). A readable figure is saved as it is
-- typed, so having the keyboard in a box holds nothing.
function own.editorHeld()
    return own.draftPending(own.capDraftKey) or own.draftPending(own.qtyDraftKey)
end

-- On Retail and WoW Forever, picking a line with something left to buy also searches its item,
-- unless its reading still stands or a search is running. Elsewhere a pick only selects.
function own.pick(uid, added)
    if not BBB:ShoppingSelect(uid) then return false end
    own.notePicked(uid, added)
    local task = taskByUid(uid)
    if added == nil or not (task and task.retailKey) then own.readPicked(uid) end
    return true
end

-- Remembers that the player asked for this line here, so `own.merchantOf` does not send them to a
-- merchant.
function own.searchHere()
    own.asked = selected
    BBB:ShoppingSearch()
end

-- A pick's read of the selected line `uid` (own.pick); `said` as own.readAgain takes it.
function own.readPicked(uid, said)
    local task = taskByUid(uid)
    if uid == nil or uid ~= selected or not own.keepsReadings(task) or searched()
        or searchingUid == uid or (run ~= nil and run.running == true) or own.boughtOut(task)
        or own.unbuyable(task) or ask("ActionFamilyReleaseOff", "buy") == true then
        return
    end
    local _, why = ask("AHReady", "buy", true)
    if why == "ah_closed" then return end
    if said ~= nil then own.readAgain(uid, said) else BBB:ShoppingSearch() end
end

-- Whether a mount of `kind` (own.scopeOf) is on screen.
function own.kindInSight(kind)
    for _, view in ipairs(views) do
        if view.kind == kind and Surface.viewIsVisible(view) then return true end
    end
    return false
end

-- Whether a Shopping mount (not Watch's tab, nor a feed's) is on screen.
function own.shopInSight() return own.kindInSight("shopping") end

-- Whether a mount that lists line `uid` is on screen.
function own.lineInSight(uid) return own.kindInSight(own.scopeOf(taskByUid(uid))) end

-- A line `own.walkOn` may stop on.
function own.walkable(task)
    if task.retailKey or task.feed ~= nil and not task.feed:stands(task) then return false end
    if own.boughtOut(task) or own.unbuyable(task) or own.passed[task.taskUid]
        or own.readEmpty(task) or own.atMerchant(task) then
        return false
    end
    return isLocal(task) or own.planBlock(task, (BBB:ShoppingAction(task.taskUid))) == nil
end

-- `own.merchantOf` (UI/ShoppingCosts.lua) answers on Retail and WoW Forever only.
function own.atMerchant(task)
    return own.merchantOf ~= nil and task ~= nil and own.merchantOf(task) ~= nil
end

-- Whether a run leaves line `task` to a merchant: he sells it for less than the price held or read for
-- it. One nothing prices is looked up.
function own.leftToMerchant(task)
    return own.atMerchant(task) and (own.yardOf(task).figure ~= nil or own.readingOf(task) ~= nil)
end

-- Whether a recent reading found nothing to buy: the kept reading, else the last search's status. A
-- search that met only the player's own listings keeps no reading, and "blocked" with none kept is
-- a search nothing answered.
function own.readEmpty(task)
    local uid = task.taskUid
    local held = uid == selected and snapshot or own.readings[uid]
    if own.readingStands(held, task) then
        -- What its answer left of a feed's row the feed has said already (`stands`), on what holds now.
        return held.result.offerGone == nil and #own.buyRows(held.result) == 0
    end
    local entry = runCache[uid]
    if type(entry) ~= "table" or entry.status == "under_cap" or entry.status == "blocked"
        or entry.revision ~= task.revision then
        return false
    end
    local now, at = tonumber((ask("ServerNow"))), tonumber(entry.at) or 0
    return now ~= nil and at > 0
        and now - at <= (tonumber((ask("AHPostRevalidateMaxAge"))) or 30)
end

-- Retail and WoW Forever: a line waiting on an unconfirmed purchase, closed out by the player, or
-- needing none after Reduce remaining.
function own.unbuyable(task)
    if not own.updatedClient() or type(task) ~= "table" then return false end
    return own.pendingUids[task.taskUid] == true or BBB:ShoppingIsSkipped(task.taskUid)
        or own.stockBound(task) == 0
end

-- After a confirmed purchase (Retail and WoW Forever) the selection moves on, once round the bought
-- line's own list, to a line that still has something to buy. It only searches and selects. It
-- stops once the player picks a line or types in the editor. With no line left, the last bought one
-- is selected again.
function own.walkOn(held)
    local uid = held.taskUid
    local task = taskByUid(uid)
    if not own.keepsReadings(task) or selected ~= uid or held.serial ~= own.pickSerial
        or own.editorHeld() then
        return false
    end
    own.lostUid = nil
    own.settleReplaced()
    -- What the purchase settles for a feed's other rows is settled before the next is picked.
    if task.feed ~= nil and own.boughtOut(task) then task.feed:took(task) end
    if task.retailKey then return true end
    local lap = { from = uid, at = uid, serial = own.pickSerial, said = notice,
        seen = { [uid] = true } }
    -- Bought in full, covered by what is held, or its listings that are left dearer than a merchant.
    if not own.wants(task) or (searched() and own.atMerchant(task)) then
        own.lap = lap
        own.driveLap(lap)
        return true
    end
    if searchingUid == uid or (searched() and #own.buyRows(snapshot.result) > 0)
        or own.houseShut() then
        return true
    end
    own.lap = lap
    if own.lineInSight(uid) then
        own.readAgain(uid, notice)
    else
        dropSnapshot()
        own.holdWalkRead(uid, true)
    end
    return true
end

-- A purchase can be confirmed after the house closed; the walk then reads nothing.
function own.houseShut()
    local _, why = ask("AHReady", "buy", true)
    return why == "ah_closed"
end

-- The next line round `uid`'s own list, and whether it is past the list's end, where a line the
-- player looked at and left is passed over. `seen` holds the lines this round has visited.
function own.nextLine(uid, seen)
    local task = taskByUid(uid)
    if task == nil then return nil end
    local rows, place = {}, nil
    for _, row in ipairs(own.rowsBeside(task)) do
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

-- Selects a line the player did not pick, so its press must stand a moment before it takes a click.
function own.bringUp(uid, round)
    if round then own.wentRound = true end
    own.broughtUp = { uid = uid, at = frameNow() }
    own.handing = uid
    local taken = BBB:ShoppingSelect(uid)
    own.handing = nil
    return taken
end

-- An answer can arrive inside the search's own call. It then asks this loop for another turn
-- instead of recursing, so a long list of empty lines never nests.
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
    -- A feed's row leaves its list once it is passed: from the one the lap stands at.
    local at = taskByUid(lap.at)
    local uid, round = own.nextLine(at ~= nil and at.feed ~= nil and lap.at or lap.from, lap.seen)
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
    -- What a feed's row that was passed left to say stands over the next one.
    local said = lap.left ~= nil and { taskUid = uid, kind = "left", text = lap.left } or nil
    if said ~= nil then notice = said end
    if searched() or own.houseShut() then
        own.lap = nil
    elseif own.lineInSight(uid) then
        own.readPicked(uid, said)
    else
        own.holdWalkRead(uid, said)
    end
end

-- Refusals about the line itself, which the walk passes. Any other, such as a busy house, leaves
-- the line selected with its own sentence.
own.LINE_WORDS = { own_auction_only = true, own_only_in_sample = true, item_key_ambiguous = true,
    name_too_long_for_search = true, item_pages_spent = true }
-- And one more on a feed's row: an install's first answer ever, with no listing in it, says nothing of the row, and
-- the next row's answer proves the way it was asked (AHSearch.lua's shape gate).
own.FEED_WORDS = { search_shape_unverified = true }

-- Ends the walk at a line with something to buy, and moves on from an empty one. A search dropped
-- because its tab was hidden is kept for later instead (`own.holdWalkRead`).
function own.lapAnswered(uid, why)
    local lap = own.lap
    if lap == nil or lap.at ~= uid or why == "surface_hidden" then return end
    local task = taskByUid(uid)
    local empty = searched() and (#own.buyRows(snapshot.result) == 0 or own.atMerchant(task))
        or (not searched() and (own.LINE_WORDS[why] == true
            or task ~= nil and task.feed ~= nil and own.FEED_WORDS[why] == true))
    if selected ~= uid or lap.serial ~= own.pickSerial or not empty or own.editorHeld() then
        own.lap = nil
        return
    end
    if task ~= nil and task.feed ~= nil then
        lap.left, lap.passes = task.feed:leaves(task), (lap.passes or 0) + 1
        -- So many in a row say the prices are old: the walk stops, and the player reads the rows.
        if lap.passes >= own.FEED_PASSES then
            own.lap = nil
            return
        end
    end
    own.driveLap(lap)
end

-- The bar says how the list ended over the last purchase. `short` counts the lines the house could
-- not fill: not one skipped, not one unconfirmed, and not one the player left unless a reading
-- found nothing there.
function own.lapEnd(lap)
    own.lap = nil
    local task = taskByUid(lap.from)
    if task == nil then return end
    -- A feed is no list to be done with: its last purchase stands, or the row passed last.
    if task.feed ~= nil then
        if lap.said ~= nil and selected ~= lap.from then BBB:ShoppingSelect(lap.from) end
        if lap.said ~= nil then notice = lap.said end
        scheduleRefresh()
        return
    end
    local open, short, his, covered = 0, 0, 0, nil
    for _, row in ipairs(viewRows()) do
        if row.listKey == task.listKey and not own.boughtOut(row) and not own.wants(row) then
            covered = true
        elseif row.listKey == task.listKey and own.wants(row) then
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
    said.everyLine, said.covered = open == 0 or nil, covered
    said.short = short > 0 and short or nil
    said.merchants = open > 0 and his == open or nil
    notice = said
    scheduleRefresh()
end

-- On Retail and WoW Forever a failed purchase has its item read again once, on the next frame, so
-- nothing is sent from inside the click or the event that ended it. A second failure in a row is
-- said instead. Answers whether the item is read again.
function own.readLost(uid)
    local task = taskByUid(uid)
    if uid == nil or uid ~= selected or not own.keepsReadings(task) or task.retailKey or own.lostUid == uid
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
    -- If nothing of it is left, the walk moves on, as after a purchase.
    own.lap = { from = uid, at = uid, serial = own.pickSerial, seen = { [uid] = true } }
    if own.lineInSight(uid) then
        own.readAgain(uid, nil)
    else
        own.holdWalkRead(uid, nil)
    end
end

-- Searches line `uid` again while the bar keeps saying what was bought (`said`).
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
-- as a pick would (own.runWalkRead), unless the player has picked since. `keeps`: the last
-- purchase's word, as it stands by then, stays over the read.
function own.holdWalkRead(uid, keeps)
    local task = taskByUid(uid)
    if task and task.retailKey then return end
    own.walkRead = { uid = uid, serial = own.pickSerial, keeps = keeps }
end

function own.holdPicked()
    local task = taskByUid(selected)
    if own.keepsReadings(task) and not own.readingStands(snapshot, task)
        and searchingUid ~= selected then
        own.holdWalkRead(selected, nil)
    end
end

-- When Shopping comes into view (Retail and WoW Forever), the selected line is read if no reading
-- of it stands. With nothing selected and no list chosen since the /reload, the list changed last
-- is shown; with a bought line selected, the next one still to buy is. The kept prices are dropped,
-- because out of sight nothing takes them down as their window closes.
function own.noteSight()
    local sight = own.updatedClient() and own.shopInSight()
    local came = sight and not own.sighted
    own.sighted = sight
    if not came then return end
    if own.dropYards ~= nil then own.dropYards() end
    own.writtenDue = ask("BoughtAnyMarked") or nil
    own.armWritten()
    -- What Watch found stays picked: it waits for the player's answer.
    if own.watchHit ~= nil and own.watchHit.taskUid == selected then return end
    local picked = taskByUid(selected)
    if (selected == nil or own.scopeOf(picked) ~= "shopping") and not own.listChosen and not own.listPicked then
        own.showLastList()
        picked = taskByUid(selected)
    end
    -- The line that was picked here before another tab's row took the selection.
    if picked == nil or own.scopeOf(picked) ~= "shopping" then
        local left = taskByUid(own.leftAt.shopping)
        if left ~= nil and own.bringUp(left.taskUid) then picked = left end
    end
    if picked ~= nil and own.scopeOf(picked) == "shopping" and not own.wants(picked) then
        local uid, round = own.nextLine(selected, nil)
        if uid ~= nil then own.bringUp(uid, round) end
    end
    if own.walkRead == nil and own.scopeOf(taskByUid(selected)) == "shopping" then own.holdPicked() end
end

-- A FEED'S TAB COMING INTO VIEW BRINGS UP A ROW AND READS IT, or its first rows landing under a
-- tab already open: the row picked there before where it still stands, else the first one the
-- player's gold covers. A row they picked meanwhile stands.
function own.noteFeedSight()
    for _, feed in ipairs(own.feeds) do
        local sight = own.updatedClient() and own.kindInSight(feed.id)
        if sight ~= feed.sighted then
            -- What the showing itself moves is drawn by this very repaint.
            feed.sighted, feed.owed, feed.showing = sight, sight, true
            feed:shown(sight)
            feed.showing = nil
        end
        if feed.owed and feed:ready() then
            feed.owed = false
            local picked = taskByUid(selected)
            if picked == nil or picked.feed ~= feed then
                local left = taskByUid(own.leftAt[feed.id])
                local uid = left ~= nil and own.walkable(left) and left.taskUid or feed:first()
                if uid ~= nil then
                    own.bringUp(uid)
                    own.lap = { from = uid, at = uid, serial = own.pickSerial, seen = { [uid] = true } }
                end
            end
            picked = taskByUid(selected)
            if own.walkRead == nil and picked ~= nil and picked.feed == feed then own.holdPicked() end
        end
    end
end

-- Watch's tab coming into view brings up the item picked there before, with what became of its purchase, unless
-- Watch runs, which picks for itself.
function own.noteWatchSight()
    local sight = own.updatedClient() and own.watchViewVisible()
    local came = sight and not own.watchSighted
    own.watchSighted = sight
    if not came or ask("WatchRunning") == true or own.scopeOf(taskByUid(selected)) == "watch" then return end
    local left, said = taskByUid(own.leftAt.watch), own.leftSaid
    if left == nil or not own.bringUp(left.taskUid) then return end
    if said ~= nil and said.taskUid == left.taskUid then notice = said end
end

-- Another tab's row taking the selection from this one's, or Start watching letting go of it: the line is
-- remembered for its own tab, which brings it up again (own.noteSight, own.noteWatchSight, own.noteFeedSight).
function own.noteTabLeft(arriving)
    if arriving == nil and not own.watchViewVisible() then return end
    local leaving, to = taskByUid(selected), arriving ~= nil and own.scopeOf(arriving) or "watch"
    own.leftAt[to] = nil
    if leaving == nil then return end
    local from = own.scopeOf(leaving)
    if from ~= to then own.leftAt[from] = leaving.taskUid end
    if from == "watch" then own.leftSaid = notice end
end

-- WHAT A PRESS OF OURS WROTE ON A LIST GOES DOWN BY ITSELF (Retail and WoW Forever) as crafts are made
-- and goods come in (BBB:CraftShopSettle, BBB:LevelingShopSettle, BBB:FavorShopSettle), while Shopping is
-- in view or as it comes into view. Only once the bags, the mail and what is needed have stood still for these seconds: a
-- craft leaves the queue before its materials leave the bags, and looted mail is in the bags before the
-- mailbox is read again. Never with a purchase standing or a figure being typed, whose line it may be:
-- then with a later repaint. A line the player typed is never touched, and with none of ours no timer is
-- armed.
own.WRITTEN_SETTLES = 3

function own.writtenMoved()
    own.writtenAt, own.writtenDue = frameNow(), own.updatedClient() and ask("BoughtAnyMarked") or nil
    own.armWritten()
end

function own.armWritten()
    if not own.writtenDue or own.writtenArmed or not own.shopInSight() then return end
    -- With no line a press of ours wrote there is nothing to wait for.
    if not own.anyWritten() then
        own.writtenDue = nil
        return
    end
    local at = own.writtenAt
    local still = (at or 0) + own.WRITTEN_SETTLES
    own.writtenArmed = BBB.ClientAfter(math.max(0, still - frameNow()), function()
        own.writtenArmed = nil
        -- Moved again meanwhile: the rest of that wait.
        if own.writtenAt ~= at then return own.armWritten() end
        own.settleWritten()
    end) and true or nil
end

function own.anyWritten()
    for _, task in ipairs(scopedTasks()) do
        if isLocal(task) and own.pressWrote(task) then return true end
    end
    return false
end

function own.settleWritten()
    if not own.writtenDue or not own.shopInSight() or own.purchaseAfoot() or own.editorHeld()
        or (run ~= nil and run.running == true) then
        return
    end
    own.writtenDue = nil
    local moved = (tonumber((ask("CraftShopSettle"))) or 0) + (tonumber((ask("LevelingShopSettle"))) or 0)
        + (tonumber((ask("FavorShopSettle"))) or 0)
    if moved == 0 then return end
    own.lineEdited(selected)
    BBB:ShoppingRefresh()
end

-- The list changed last of the player's own with something left to buy; only where there is none, of those a
-- press on another character wrote, which this one is here to buy for then: as it came up by itself
-- (`own.listCameUp`) no add goes on it. Every list stays on show where there is none, or where a synced task
-- still has something to buy.
function own.showLastList()
    local open, last = {}, nil
    for _, task in ipairs(scopedTasks()) do
        if own.scopeOf(task) == "shopping" and own.wants(task) then
            if not isLocal(task) then return end
            open[task.listId] = true
        end
    end
    for _, list in ipairs(own.lists()) do
        if open[list.id] and (last == nil or last.others and not list.others or last.others == list.others
            and (tonumber(list.updatedAt) or 0) > (tonumber(last.updatedAt) or 0)) then
            last = list
        end
    end
    if last ~= nil then
        BBB:ShoppingShowList(last.id)
        own.listCameUp = last.others
    end
end

-- A search still waiting for the game's gate would go out as it reopens, and shut it under a press
-- on the tab the player moved to. So it is cancelled once its line is out of sight, but never while
-- a request is in flight, which the cancel would end too. A Shopping line is read when it is back
-- in sight.
function own.holdHiddenSearch()
    local uid = searchingUid
    if uid == nil or not own.updatedClient() or (run ~= nil and run.running == true) then
        return
    end
    local watchLine = own.isWatchUid(uid)
    if own.lineInSight(uid) then return end
    local state = ask("AHCoordinatorState")
    if type(state) ~= "table" or state.gateParked ~= true or state.active ~= nil then return end
    pcall(BBB.AHCancel, BBB, nil, "surface_hidden")
    if searchingUid == nil and selected == uid and not watchLine then own.holdWalkRead(uid, nil) end
end

function own.runWalkRead()
    local held = own.walkRead
    if held == nil or not own.lineInSight(held.uid) then return end
    if own.inPaint then
        scheduleRefresh()
        return
    end
    -- A message now would shut the gate under a purchase that still stands.
    if own.purchaseAfoot() then
        own.repaintSoon()
        return
    end
    -- What stopped a purchase of the line is there for the player to read first.
    if held.keeps and own.buyingLine(held.uid) then return end
    own.walkRead = nil
    if held.uid ~= selected or held.serial ~= own.pickSerial or own.editorHeld() then return end
    local task = taskByUid(held.uid)
    if not own.keepsReadings(task) or own.readingStands(snapshot, task) or searchingUid == held.uid
        or (run ~= nil and run.running == true) or own.boughtOut(task) or own.unbuyable(task)
        or own.pendingNow(held.uid) or ask("ActionFamilyReleaseOff", "buy") == true then
        return
    end
    local _, why = ask("AHReady", "buy", true)
    if why ~= "ah_closed" then own.readAgain(held.uid, held.keeps and notice or nil) end
end

-- The purchase a second click could still pay, its quote standing or on its way, or nil.
-- `BBB:AHBuyQuote()` answers nil only once the lane DROPPED its record; an expired quote is a
-- full table with `reason = "quote_expired"`, excluded by name. `quote_unavailable` and
-- `throttle_not_ready` are purchases the client still holds.
function own.standingQuote()
    local quote = ask("AHBuyQuote")
    if type(quote) ~= "table" or quote.reason == "quote_expired" then return nil end
    return quote
end

-- Covers a purchase made from any surface, not only this one.
function own.purchaseAfoot()
    if watch ~= nil or own.standingQuote() ~= nil then return true end
    local lane = ask("AHBuyState")
    return type(lane) == "table" and lane.observing == true
end

-- Whether a purchase of line `uid` has the pane: its quote on its way or standing, its money call
-- unanswered, or what stopped it still to be read.
function own.buyingLine(uid)
    if watch ~= nil and watch.taskUid == uid then return true end
    if stop ~= nil and stop.taskUid == uid and not stop.rereading then return true end
    local quote = own.standingQuote()
    return quote ~= nil and quote.taskUid == uid
end

function own.pendingNow(uid)
    local pending = ask("AHBuyPending", { market = true })
    for _, row in ipairs(type(pending) == "table" and pending or {}) do
        if row.taskUid == uid then return true end
    end
    return false
end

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
        -- Recorded before the settle, which paints it. The bar says it until the player's next
        -- move.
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
            -- A finish the game never answered is not trusted again: every purchase then takes two
            -- presses.
            if held.whole then own.twoPresses = true end
            call(button, "Settle", "unknown")
        end
    end
    -- A yes to a fill's question covers that fill only.
    if type(own.fillYes) == "table" and own.fillYes.taskUid == held.taskUid then
        own.fillYes = nil
    end
    if own.watchOffered() then
        ask("WatchPurchaseSettled", held.taskUid, outcome, held.overHit == true)
    end
    if held.walks then own.walkOn(held) end
    scheduleRefresh()
    return true
end

-- The house gave no error code, or its item-not-found code: somebody else bought the listing first.
function own.soldFirst(outcome)
    if outcome.failure ~= "purchase_failed" then return false end
    local code = tonumber(outcome.clientError)
    if code == nil then return true end
    local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
    return type(enum) == "table" and tonumber(enum.ItemNotFound) == code
end

-- Run on the next frame, after the lane's own handler for the same event.
local observeSoon = function() observeLane() end

local function scheduleObserve(delay)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        return observeLane()
    end
    return (pcall(timer.After, delay or 0, observeSoon))
end

-- Read before a money call: the client can answer inside the call, and a key that moved is how that
-- shows.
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
    -- Watch may let the listing go before the lane concludes, so note now that this purchase was
    -- over it.
    local hit = own.watchHit
    watch = { button = ctx.button, taskUid = ctx.taskUid, attemptKey = key, whole = whole,
        row = request.row, serial = own.pickSerial, at = frameNow(),
        overHit = type(hit) == "table" and hit.taskUid == ctx.taskUid or nil }
    -- Just after the lane's own window closes; a success event is heard sooner, by the listener.
    scheduleObserve(observeSeconds() + 0.25)
    scheduleObserve(0)
end

-- ── A press handed on by a click on the bar ─────────────────────────────────
--
-- A click can put the press back on the same spot a frame later over a listing the player never
-- saw: the next row arms after a purchase, and Refresh arms over its new reading. So the next arm
-- over another row carries the time it was first shown (`ctx.shownAt`), and `UI.ConfirmButton`
-- takes no click until it has stood `UI.CONFIRM_SETTLE_SECONDS`.
function own.noteHandOn(uid, row)
    own.handOn = { uid = uid, fromRow = row }
end

-- nil for an arm that may act at once.
function own.settleFor(uid, row)
    local pending = own.handOn
    if type(pending) ~= "table" or pending.uid ~= uid or row == nil then return nil end
    -- The player has already seen the row the click acted on, so only another row waits.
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

-- Searches on the frame after the click, so the press keeps its Refresh word through it, and once
-- however often it is clicked. The press it arms again counts as handed on, so a double-click
-- cannot buy over a reading nobody saw.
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
    local task = taskByUid(queued.uid)
    own.refreshing = not (task and task.retailKey)
    pcall(BBB.ShoppingSearch, BBB)
    own.refreshing = nil
end

-- Takes a bought auction out of the reading so the next one can arm. Answers false where the
-- reading can no longer be trusted: with nothing left in it to buy, for a row of several auctions (the
-- rest are unread), a legacy row (an index into a page the purchase renumbered) and a commodity (the
-- purchase moved its prices). Writes a new result, because the search adapter still holds the old one.
function own.withoutBoughtRow(reading, row)
    local addressed = type(row) == "table" and row.commodity ~= true and not row.retailKey
        and row.auctionId ~= nil
        and not (row.perAuctionCopper ~= nil and (tonumber(row.count) or 1) > 1)
    local result = reading.result
    if not addressed or type(result) ~= "table" or type(result.rows) ~= "table" then
        return false
    end
    -- By its number, because an edit of the line meanwhile copied the rows (own.reranked).
    local function others(list)
        local out = {}
        for _, entry in ipairs(list or {}) do
            if entry.auctionId ~= row.auctionId then out[#out + 1] = entry end
        end
        return out
    end
    local kept, copy = others(result.rows), {}
    if #kept == 0 then return false end
    for key, value in pairs(result) do copy[key] = value end
    copy.rows, copy.overCap = kept, others(result.overCap)
    reading.result = copy
    reading.cost = nil
    local task = taskByUid(reading.taskUid)
    if task ~= nil then own.landed(task, reading, nil) end
    return true
end

dropBoughtRow = function(uid, row)
    -- A Watch item with no max price was offered that one listing. The rows left are dearer ones
    -- nothing has offered, so the whole reading goes.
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

-- Two presses share the bar's primary slot, because an item purchase and a commodity purchase end
-- differently; the paint mounts the armed row's one. Both are built again when the mechanism
-- changes, and the old ones are disarmed and hidden.
local mountBuyConfirm

local function outcomeFor(view)
    -- `blocked` arrives inside the click, after the widget wrote its own reason, so the lane's
    -- words are painted over it at once.
    return function(ctx, result, code, refusedBy)
        local uid = type(ctx) == "table" and ctx.taskUid or nil
        if result == "attempted" then
            if notice ~= nil and notice.taskUid == uid then notice = nil end
            return
        end
        if result == "blocked" then
            if view.paintStop then pcall(view.paintStop) end
            -- The bar grew for the difference, so the list must shrink on the next frame or the two
            -- overlap.
            scheduleRefresh()
            return
        end
        if result == "failed" and type(code) == "string"
            and type(ask("AHBuyRefusalText", code)) == "string" then
            notice = { taskUid = uid, code = code }
        end
        -- The game refused to finish the purchase outside a click. Nothing was paid: it is handed
        -- back, and every purchase takes two presses until a /reload.
        if result == "failed" and code == "finish_refused" then
            own.twoPresses = true
            if ask("AHBuyRefusedConfirm", uid, refusedBy == "ADDON_ACTION_FORBIDDEN"
                and "action_forbidden" or "action_blocked") ~= true then
                ask("AHBuyCancelPurchase", "protection_refused")
            end
            if watch ~= nil and watch.taskUid == uid then observeLane() end
            notice = { taskUid = uid, kind = "failure", code = "purchase_failed" }
        end
        -- On Retail and WoW Forever, a quote that never came has the item read again once before
        -- anything is said. A stack Watch found is let go: somebody else was quicker, and Watch searches on.
        local unquoted = result == "cancelled" and own.updatedClient()
            and (code == "quote_expired" or code == "quote_unavailable")
        if unquoted and code == "quote_unavailable" and view.kind == "watch" and ask("WatchHitGone", uid) == true then
            BBB:ShoppingSelect(nil)
            return
        end
        if unquoted or (result == "cancelled"
            and (code == "quote_expired" or code == "self_found")) then
            if not (unquoted and own.readLost(uid)) then
                notice = { taskUid = uid, code = code }
            end
        end
        -- The game refused the press, so a purchase its first step started is cancelled too.
        if result == "failed" and code == "refused_by_client" and own.updatedClient() then
            local standing = ask("AHBuyQuote")
            if type(standing) == "table" and standing.taskUid == uid then
                ask("AHBuyCancelPurchase", "protection_refused")
            else
                -- With no quote standing, the lane closes its attempt with the refusal the game
                -- reported.
                ask("AHBuyRefusedConfirm", uid, refusedBy == "ADDON_ACTION_FORBIDDEN"
                    and "action_forbidden" or "action_blocked")
            end
            -- Stop watching the refused attempt, or a purchase the player then makes in the game's
            -- own window would not be counted (`own.noteHandPurchase`).
            if watch ~= nil and watch.taskUid == uid then observeLane() end
        end
        if view.paintNotice then pcall(view.paintNotice) end
        scheduleRefresh()
    end
end

-- A refusal heard late does not stand once the attempt has shown its purchase, which the lane keeps
-- as unconfirmed (`refusalWatch` in AHBuy.lua).
function own.refusalStands(ctx)
    return ask("AHBuyAttemptShown", type(ctx) == "table" and ctx.taskUid or nil) ~= true
end

function own.buyDrawsSettle()
    return own.updatedClient()
end

-- How long a press may hold its reading; nil keeps the kit's own limit.
function own.buyWindow()
    if not own.updatedClient() then return nil end
    return tonumber((ask("AHPostRevalidateMaxAge")))
end

-- Seconds a press waits on the game before the bar names the wait (Retail and WoW Forever).
own.QUIET_WAIT = 2

function own.quietWait()
    if not own.updatedClient() then return nil end
    return own.QUIET_WAIT
end

-- Repaints as the reading passes the press's window, so the press is drawn stale at that moment.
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
    -- Everything that bounds what the click would pay. A change in any of it makes the press stand
    -- its settle again.
    return table.concat({ tostring(request.taskUid), tostring(row.itemId), tostring(quantity),
        tostring(total), tostring(request.lineQty), tostring(request.shownRemaining),
        tostring(request.lineCap), tostring(type(fill) == "table"),
        tostring(request.onePress == true) }, "\1")
end

-- Whether the server quoted exactly the total shown at the first press: Complete purchase is then
-- ready at once. Any other quote must stand a moment first, and so must one whose second press
-- answers the bar's warning.
function own.quoteStands(ctx, event, _unit, total)
    if event ~= "COMMODITY_PRICE_UPDATED" or not own.updatedClient() then return false end
    if type(ctx) == "table" and ctx.asks then return false end
    local quote = ask("AHBuyQuote")
    local agreed = type(quote) == "table" and tonumber(quote.agreedCopper) or nil
    if agreed == nil or tonumber(total) ~= agreed then return false end
    -- Only a fill the press carried was on screen before the first click.
    local request = type(ctx) == "table" and ctx.request or nil
    local fill = type(request) == "table" and request.shownFill or nil
    return type(fill) == "table" and tonumber(fill.totalCopper) == agreed
        and tonumber(fill.quantity) == tonumber(quote.quantity) and quote.taskUid == ctx.taskUid
        and own.onPane(ctx)
end

-- ── One press buys a stackable (Retail and WoW Forever) ─────────────────────
--
-- The player's click on Buy next asks the game for its price, and an answer at or under the total
-- shown completes that purchase. `own.pressTerms` says when a second press is needed.

-- Two presses after the game refused a finish (every line, until a /reload), or after two purchases
-- in a row failed on this line: a client may refuse that way, though somebody else may simply have
-- bought both first.
function own.takesTwo(uid)
    return own.twoPresses == true or (own.wholeLost[uid] or 0) >= 2
end

-- nil at own.PERCENT_CAP and above.
function own.dearText(copper, figure)
    local percent = math.floor(copper * 100 / figure.copper + 0.5)
    return percent < own.PERCENT_CAP and TEXT.fillDear(percent, figure.basis) or nil
end

-- Answers whether one press buys the fill, the clause beside its total, the clause's tone, and
-- whether that clause is why a second press is needed. `limit` is the dearest unit price that is
-- not dear, nil with no recent price for the item. With the limit, the total, the dearest unit or
-- the gold at the visit's start unread, it takes two presses.
function own.pressTerms(task, fill, limit, yard)
    local total, top = tonumber(fill.totalCopper), tonumber(fill.marginalUnitCopper)
    local rest, from = tonumber(fill.restQuantity) or 0, tonumber(fill.restUnitCopper)
    local dear = limit ~= nil and top ~= nil and top > limit
    local purse = own.openPurse
    local half = purse ~= nil and total ~= nil and total * 2 > purse
    local whole = limit ~= nil and top ~= nil and total ~= nil and purse ~= nil and not dear and not half
        and BBB.AH_BUY_ONE_PRESS ~= false and not own.takesTwo(task.taskUid)
    local quantity = tonumber(fill.quantity) or 0
    local sells = own.merchantUnder ~= nil and total ~= nil
        and own.merchantUnder(task, quantity, total) or nil
    local made, stops = nil, nil
    if own.craftFigures ~= nil and total ~= nil and quantity > 0 then
        made, stops = own.craftFigures(task, quantity, total)
    end
    if sells ~= nil then
        return false, function() return TEXT.fillMerchant(sells.copper) end, "warn", true
    elseif stops ~= nil and top ~= nil and top > stops then
        return false, function() return TEXT.fillCraftStops(stops) end, "warn", true
    elseif dear and yard ~= nil and yard.figure ~= nil and own.dearText(top, yard.figure) ~= nil then
        local figure = yard.figure
        return false, function() return own.dearText(top, figure) end, "warn", true
    elseif dear then
        -- A deal has no figure of its own to be dear against, and past own.PERCENT_CAP none is said.
        return false, nil, "warn", true
    elseif half then
        return false, TEXT.fillHalfGold, "warn", true
    elseif made ~= nil then
        return whole, function() return TEXT.fillMake(made, quantity) end, nil
    elseif rest > 0 and from ~= nil then
        return whole, function() return TEXT.fillRest(rest, from) end, limit ~= nil and "warn" or nil
    elseif top ~= nil and top ~= tonumber(fill.cheapestUnitCopper) then
        return whole, function() return TEXT.fillUpTo(top) end, nil
    end
    return whole, nil, nil
end

-- Where the server quoted another total than the press was armed with, the clause is worked out
-- again for the quote. The dearest unit then comes from the rows if they add up to that total, else
-- from the average.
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

-- Whether the standing purchase is a one-press one waiting on the game, which needs no quote line:
-- the bar's total says it all.
function own.buyingWhole(quote)
    if quote.onePress ~= true then return false end
    local waits = false
    eachButton(function(view, button)
        waits = waits or (button ~= nil and button == view.detail.buyCommodity
            and call(button, "Phase") == "pending" and own.buysWhole(call(button, "Context")))
    end)
    return waits
end

function own.buysWhole(ctx)
    local request = type(ctx) == "table" and ctx.request or nil
    return type(request) == "table" and request.onePress == true and not own.takesTwo(ctx.taskUid)
end

-- What the game's answer does to a purchase one click began (`stage.finishes` in UI/Confirm.lua).
-- At or under the total shown, it is paid. Over it nothing is paid: Complete purchase shows both
-- figures where the rows explain the rise, else the purchase is cancelled and the item read again.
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
    local deal = task.feed ~= nil
    if not deal and quote.reason == "quote_changed" and ask("AHBuyRiseShown", uid, total) == true then
        stop = { taskUid = uid, reason = "quote_changed", detail = moved }
        return nil, own.diffFor("quote_changed", moved, ctx)
    end
    if quote.reason == "listing_moved" or quote.reason == "cap_exceeded" or deal and quote.reason == "quote_changed" then
        own.readAfterRise(ctx, moved)
        return "end", "listing_moved"
    end
    return nil
end

-- The house asks more than the press showed: nothing is paid, and the item is read again. A deal always ends so,
-- since it is worth what stands listed beside it, and a risen price says that moved.
function own.readAfterRise(ctx, moved)
    local uid = ctx.taskUid
    ask("AHBuyCancelPurchase", "listing_moved")
    stop = { taskUid = uid, reason = "listing_moved", detail = moved, readingGone = true,
        diff = own.diffFor("listing_moved", moved, ctx) }
    if searched() and snapshot.taskUid == uid then dropSnapshot() end
    own.readLost(uid)
end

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

-- A quote may stand only for the selected line, on a mount on screen, with no unsaved edit the line
-- cannot take.
function own.onPane(ctx)
    return type(ctx) == "table" and ctx.taskUid ~= nil and ctx.taskUid == selected
        and own.pressInView(ctx.button) and not own.draftPending(ctx.taskUid)
end

function own.dropStray(ctx)
    local quote = ask("AHBuyQuote")
    if type(quote) == "table" and quote.taskUid == ctx.taskUid then ask("AHBuyCancelPurchase") end
    call(ctx.button, "Disarm")
end

function own.quoteOnPane(uid)
    return type(quoteShown) == "table" and uid ~= nil and quoteShown.taskUid == uid
end

-- The gate can reopen with no event, so it is read again each second.
function own.holdForGame()
    own.held = true
    own.pollGate()
    scheduleRefresh()
end

-- A client may name a refused call in any of these spellings. The kit ties `ADDON_ACTION_BLOCKED`
-- to this press by them.
own.COMMODITY_CALLS = { "C_AuctionHouse.StartCommoditiesPurchase", "StartCommoditiesPurchase",
    "C_AuctionHouse.StartCommoditiesPurchase()", "StartCommoditiesPurchase()",
    "C_AuctionHouse.ConfirmCommoditiesPurchase", "ConfirmCommoditiesPurchase",
    "C_AuctionHouse.ConfirmCommoditiesPurchase()", "ConfirmCommoditiesPurchase()" }

-- Waits on the game, not refusals: Complete purchase stays up through them, drawn not ready.
own.BUY_WAITS = { listing_rechecking = true, throttle_not_ready = true }

-- What a finish may still wait for after the quote: the message gate reopening, and the rows read
-- again.
own.FINISH_EVENTS = { "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "COMMODITY_SEARCH_RESULTS_UPDATED" }

-- The tab whose row a click pays for hears of it before the money goes out.
function own.feedPays(uid)
    local task = taskByUid(uid)
    if task ~= nil and task.feed ~= nil then task.feed:paying(task.offer) end
end

function own.moneyCalls()
    local state = ask("AHBuyState")
    return type(state) == "table" and state.buyCalls or nil
end

mountBuyConfirm = function(view)
    local detail = type(view) == "table" and view.detail or nil
    if type(detail) ~= "table" then return false end
    local bar = detail.bar
    local slot = type(bar) == "table" and type(bar.slots) == "table" and bar.slots.primary
        or detail

    -- Both, or the other would stay up over a call the client has just refused.
    call(detail.buy, "Disarm")
    call(detail.buy, "Hide")
    call(detail.buyCommodity, "Disarm")
    call(detail.buyCommodity, "Hide")

    -- Runs inside the click, right before the call. A refusal goes into `stop` before the widget
    -- draws it, so the bar can say it in the lane's own words.
    local function revalidateBuy(ctx)
        local request = ctx and ctx.request
        -- A typed figure is saved now, without a repaint, so the checks stop on the changed line
        -- instead of buying under the old figures. One that cannot be saved stops the press.
        if type(request) == "table" and request.lane == "local" then
            own.commitDrafts(request.taskUid, true)
            if own.draftPending(request.taskUid) then
                stop = { taskUid = ctx.taskUid, reason = "list_changed",
                    detail = { field = "draft", lane = "local" } }
                return false, {}
            end
        end
        -- The reading went with the listing that moved, so there is nothing to check again: the
        -- same stop stands until the player searches.
        if type(stop) == "table" and stop.readingGone and ctx ~= nil
            and stop.taskUid == ctx.taskUid and not searched() then
            return false, stop.diff
        end
        -- The stop showed the line's new figures, so this click is judged against those. A line
        -- that moved again stops again.
        if type(stop) == "table" and type(stop.line) == "table" and type(request) == "table"
            and stop.taskUid == request.taskUid then
            request.taskRevision = stop.line.rev
            request.lineQty, request.lineCap = stop.line.qty, stop.line.capCopper
        end
        -- A feed's row is judged once more on what this very click would pay.
        local offered = type(request) == "table" and taskByUid(request.taskUid) or nil
        if offered ~= nil and offered.feed ~= nil then
            local refused = offered.feed:typed()
            if refused ~= nil then
                stop = { taskUid = offered.taskUid, reason = "deal_short", typed = true,
                    sentence = function() return refused end }
                return false, {}
            end
            local result, buys = searched() and snapshot.result or nil, own.requestBuys(request)
            local shown = type(request.shownFill) == "table" and tonumber(request.shownFill.totalCopper) or nil
            if shown ~= nil and buys ~= nil and (buys.total or 0) > shown then
                own.readAfterRise(ctx, { field = "quoteTotal", was = shown, now = buys.total })
                return false, stop.diff
            end
            local why = result ~= nil and result.offerGone
                or offered.feed:judge(offered, result, buys, own.serverAt(snapshot and snapshot.at), true)
            if why ~= nil then
                if result ~= nil then result.offerGone = why end
                stop = { taskUid = offered.taskUid, reason = "deal_short", readingGone = true,
                    sentence = offered.feed:words(why), why = offered.feed.REASONS[why] }
                local standing = ask("AHBuyQuote")
                if type(standing) == "table" and standing.taskUid == offered.taskUid then
                    ask("AHBuyCancelPurchase", "listing_moved")
                end
                return false, {}
            end
        end
        if type(request) == "table" then
            -- All read inside the click, so nothing that moved since the press armed is missed: the
            -- remaining the pane shows bounds the press, a yes to a stack holds only for the
            -- remaining it named, and `held` is what AHBuy.lua checks a max price nobody typed
            -- against.
            local task = taskByUid(request.taskUid)
            request.shownRemaining = own.stockBound(task)
            if request.overDeliveryAck and not own.overDeliveryYesHolds(task) then
                request.overDeliveryAck = nil
            end
            request.held = own.heldFigureFor(request.taskUid,
                type(request.row) == "table" and request.row.itemId) or false
            -- A price held now ends the yes given while there was none.
            local unheld = own.unheldYes
            if request.held and type(unheld) == "table" and unheld.taskUid == request.taskUid then
                own.unheldYes, request.capUnheldAck = nil, nil
            end
        end
        local prepared, reason, refusal = ask("AHBuyRevalidate", request)
        if prepared ~= nil then
            -- A resolved stop must not cover the question the confirmation bar may now ask.
            if request.lane ~= "local" and stop ~= nil and stop.taskUid == ctx.taskUid then stop = nil end
            return true
        end
        local uid = ctx and ctx.taskUid
        stop = { taskUid = uid, reason = reason, detail = refusal }
        if reason == "list_changed" and type(request) == "table" and request.lane == "local" then
            local line = ask("ShoppingLocalLine", uid)
            if type(line) == "table" then
                stop.line = { rev = line.rev, qty = line.qty, capCopper = line.capCopper }
            end
        end
        -- Two refusals are questions. The bar asks, and the answer is a press of its own, never
        -- this one.
        local kind = ackKindFor(reason, refusal)
        if kind ~= nil then
            noteAckPrompt(uid, request and request.row, kind, refusal)
            stop.ack = kind
            return false, {}
        end
        -- A listing that moved takes the reading with it, so the next step is a new search and not
        -- a press that stops again.
        local diff = own.diffFor(reason, refusal, ctx)
        stop.fundsNeverCovered = reason == "insufficient_funds"
            and not own.fundsFell(refusal, ctx)
        -- A standing purchase larger than the remaining now shown is handed back.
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

    -- On the commodity lane this click moves no money: `StartCommoditiesPurchase` only asks the
    -- server for a price.
    local function commitBuy(ctx)
        local ok, reason, refusal = Surface.send(own.moneyCalls, "AHBuyCommit", ctx and ctx.request)
        scheduleRefresh()
        if ok == true then return true end
        -- Refused inside the call itself: reported as the game's refusal, so the guided row is
        -- built.
        if reason == "unsupported_client" and type(refusal) == "table" and refusal.blocked ~= nil
            and own.updatedClient() then
            return false, "refused_by_client"
        end
        return false, (type(reason) == "string" and reason) or "client_error"
    end

    -- On the item lane this click is the purchase. An acknowledgement covers one purchase, so it is
    -- spent here.
    local function commitBuyOnce(ctx)
        local before = lastAttemptKey()
        own.feedPays(ctx.taskUid)
        local ok, reason = commitBuy(ctx)
        if ok == true then
            ack, ackPrompt = nil, nil
            own.noteHandOn(ctx.taskUid, type(ctx.request) == "table" and ctx.request.row or nil)
            beginWatch(ctx, before)
        end
        return ok, reason
    end

    -- The money call, over the quote `shown`. `whole` means the game's answer to a one-press
    -- purchase made it, not a second click.
    local function completeBuy(ctx, shown, whole)
        local request = (ctx and ctx.request) or {}
        local before = lastAttemptKey()
        own.feedPays(request.taskUid)
        local ok, reason, refusal = Surface.send(own.moneyCalls, "AHBuyConfirm", {
            taskUid = request.taskUid,
            taskRevision = request.taskRevision,
            row = request.row,
            overDeliveryAck = request.overDeliveryAck,
            capStaleAck = request.capStaleAck,
            held = request.held,
            capOverHeldAck = request.capOverHeldAck,
            capUnheldAck = request.capUnheldAck,
            -- Read in this click by `revalidateBuy`.
            shownRemaining = request.shownRemaining,
            quantity = shown.quantity,
            totalCopper = shown.totalCopper,
            onePress = whole or nil,
        })
        scheduleRefresh()
        if ok == true then
            -- Refused inside the call, so the purchase is handed back (`outcomeFor`).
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
        -- Refused before any money moved. The third value is the difference, for a widget that
        -- holds the stage over it.
        reason = (type(reason) == "string" and reason) or "client_error"
        local diff = own.diffFor(reason, refusal, ctx)
        stop = { taskUid = request.taskUid, reason = reason, detail = refusal,
            fundsNeverCovered = reason == "insufficient_funds"
                and not own.fundsFell(refusal, ctx) }
        -- The lane has already handed the purchase back, and the reading goes with the listing: the
        -- next step is a new search.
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
    -- The Watch tab keeps its listing's own dwell, so the options that read this are for Shopping
    -- mounts only.
    local shopping = view.kind ~= "watch"

    -- One stage, for its deadline: a second past the lane's observation window, so the lane's
    -- verdict arrives first.
    detail.buy = UI.ConfirmButton(slot, {
        family = "buy",
        mechanism = buyMechanism(),
        -- The game may name a refused call a frame or more after it, so the press listens for the
        -- same names as the lane.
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
        -- Needed at build: on the modern house `buy` can fall back to player-executes, and a button
        -- without `guided` refuses to build there.
        guided = { instructionId = "GENERIC" },
        tryRefused = own.TRY_REFUSED,
        revalidate = revalidateBuy,
        onRefresh = own.refreshPress,
        stages = { { perform = commitBuyOnce, deadlineFn = pressDeadline } },
    })

    -- Two stages, because `StartCommoditiesPurchase` and `ConfirmCommoditiesPurchase` are two calls
    -- with a server round trip between them. A quote that never comes cancels the purchase: right
    -- here, and wrong for an item bid, whose outcome would be unknown.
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
                -- Retail answers a self-found character with an event of its own.
                failEvents = { "COMMODITY_PRICE_UNAVAILABLE",
                    "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND" },
                failCodes = { COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND = "self_found" },
                -- Cancels only a purchase the client still holds for us.
                abandon = function() ask("AHBuyCancelPurchase", "quote_expired") end,
                -- The client's own deadline, where it gives one.
                deadlineFn = function()
                    local quote = ask("AHBuyQuote")
                    return type(quote) == "table" and tonumber(quote.expiresIn) or nil
                end,
                stands = shopping and own.quoteStands or nil,
                finishEvents = own.updatedClient() and own.FINISH_EVENTS or nil,
                finishes = own.finishes,
                finish = function(ctx)
                    local quote = ask("AHBuyQuote")
                    if type(quote) ~= "table" or quote.taskUid ~= ctx.taskUid then
                        return false, "no_purchase_started"
                    end
                    return completeBuy(ctx, { taskUid = quote.taskUid, quantity = quote.quantity,
                        totalCopper = quote.totalCopper }, true)
                end,
            },
            {
                -- Pays only the quote on screen (`quoteShown`), so a new price from the server
                -- comes back as `quote_changed`.
                perform = function(ctx)
                    local shown = quoteShown
                    local request = (ctx and ctx.request) or {}
                    -- The lane holds a quote the pane has not drawn yet: a wait, not a failure.
                    if (type(shown) ~= "table" or shown.taskUid ~= request.taskUid)
                        and own.updatedClient() then
                        local held = ask("AHBuyQuote")
                        if type(held) == "table" and held.taskUid == request.taskUid
                            and held.totalSource == "quote" then
                            own.holdForGame()
                            return false, "quote_unavailable", nil, true
                        end
                    end
                    -- `paintQuote` records only the server's figure. This keeps the money call out
                    -- of reach without a total on screen.
                    if type(shown) ~= "table" or shown.totalCopper == nil then
                        return false, "quote_unavailable"
                    end
                    if shown.taskUid ~= request.taskUid then
                        return false, "no_purchase_started"
                    end
                    -- A wait on the game holds this step, drawn not ready (the fourth answer),
                    -- instead of starting over.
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
        -- The lane's own listener may not have run yet, so the repaint waits for the next frame.
        quote = function(ctx, event, unit, total)
            -- Click two pays the quote, not the search, so freshness counts from the quote.
            if type(ctx) == "table" then ctx.asOf = frameNow() end
            if type(ctx) == "table" and own.updatedClient() and not own.onPane(ctx) then
                own.dropStray(ctx)
                scheduleQuoteRefresh()
                return true
            end
            -- Complete purchase is ready only over a quote the pane shows, with the gate open and,
            -- on the Watch tab, after the dwell this quote starts.
            if type(ctx) == "table" and own.updatedClient() then
                -- The lane must hold this quote first, whichever frame hears the event first.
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
    -- Where the bar has no room for the clause beside its total, or cuts it, the press's hover says it.
    for _, press in ipairs(shopping and { detail.buy or false, detail.buyCommodity or false } or {}) do
        if type(press) == "table" then
            press._hintFn = function()
                local ctx = call(press, "Context")
                local clause, note = own.clauseOf(ctx), detail.bar.contextNote
                if type(clause) ~= "function"
                    or call(note, "IsShown") and not call(note, "IsTruncated") then
                    return nil
                end
                return UI.OpenOnCapital(clause())
            end
        end
    end
    call(detail.buy, "Hide")
    call(detail.buyCommodity, "Hide")
    -- Both presses share the slot, kept at the width of the wider.
    local family = {}
    if view.kind == "watch" then
        -- The Watch tab also puts Enable Buy next in this slot, so its words are measured too.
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
-- Every region hangs off the detail pane by a named handle, because the price tests walk the frames
-- by those handles.

function own.buildEditor(detail, block)
    -- The window's card where there is one, else the pane's own stack.
    block = block or detail
    local editRow = UI.FieldRows(block, { density = "header" })
    detail.editRow = editRow
    detail._editSpec = { measure = true }
    block:Add(editRow, detail._editSpec)
    editRow.qty = UI.Stepper(editRow, {
        min = 1, max = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999, width = 96,
        -- Saved onto the line it was typed for, which may not be the one selected by now.
        onChange = function(value)
            if own.painting then return end
            local key = own.qtyDraftKey or own.editorKey
            own.qtyDraftKey, own.qtyDraftBox, own.qtyRefused = nil, nil, nil
            -- Writing the same figure again would move the line's revision under an armed press.
            local row = own.updatedClient() and taskByUid(key) or nil
            if isLocal(row) and tonumber(row.requestedQty) == value then
                own.noteDraft()
                return
            end
            if key ~= nil then BBB:ShoppingSetLineQty(key, value) end
        end,
    })
    -- Enter and leaving the box hand their text over as it stands. A figure the line cannot hold is never saved as the
    -- nearest one it can: the line's own comes back.
    local setQty = editRow.qty and editRow.qty.SetValue
    if setQty ~= nil and own.updatedClient() then
        function editRow.qty:SetValue(value, quiet)
            local row = type(value) == "string" and own.qtyTyped(value) == nil
                and taskByUid(own.qtyDraftKey or own.editorKey) or nil
            if not isLocal(row) then return setQty(self, value, quiet) end
            own.qtyDraftKey, own.qtyDraftBox, own.qtyRefused = nil, nil, nil
            own.scheduleRefresh()
            return setQty(self, tonumber(row.requestedQty) or 1, true)
        end
    end
    local qtyBox = editRow.qty and editRow.qty.box
    if qtyBox ~= nil and type(qtyBox.HookScript) == "function" then
        -- `userInput` is false when the stepper writes its own value; only typing makes a draft.
        pcall(qtyBox.HookScript, qtyBox, "OnTextChanged", function(_, userInput)
            if own.painting or userInput == false or own.editorKey == nil then return end
            own.qtyDraftKey, own.qtyDraftBox = own.editorKey, editRow.qty
            if own.typedQty(editRow.qty) then return end
            own.noteDraft()
        end)
        -- The reason for a refused figure goes with its draft.
        pcall(qtyBox.HookScript, qtyBox, "OnEditFocusLost", function()
            own.qtyLeft, own.qtyFrom = own.qtyFrom, nil
            if own.qtyRefused ~= nil and not own.draftPending(own.qtyDraftKey) then
                own.qtyRefused = nil
                own.scheduleRefresh()
            end
        end)
        -- Enter in the box a finder's pick handed the keyboard to (own.qtyFrom, own.paintEditor)
        -- hands it back, for the next name.
        pcall(qtyBox.HookScript, qtyBox, "OnEnterPressed", function()
            local key = own.qtyLeft or own.qtyFrom
            own.qtyLeft, own.qtyFrom = nil, nil
            if key == nil or key ~= selected or own.qtyRefused ~= nil then return end
            for _, view in ipairs(views) do
                local box = view.detail == detail and view.finder ~= nil and view.finder.box or nil
                if box ~= nil and call(box, "IsVisible") == true then call(box, "SetFocus") end
            end
        end)
    end
    -- What the player holds comes off the line with the press at the Quantity line's free end
    -- (own.paintTakeHeld).
    if own.updatedClient() then
        editRow.takeHeld = UI.Button(editRow, { kind = "ghost", width = 90, height = 20,
            onClick = function() BBB:ShoppingTakeHeld(selected) end })
        if editRow.takeHeld ~= nil then
            editRow.takeHeld._hintFn = TEXT.subtractHint
            call(editRow.takeHeld, "Hide")
        end
    end
    -- Escape puts the saved quantity back and saves nothing.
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
        -- The coin boxes and the single box differ in width.
        onMode = function()
            if own.scheduleRefresh ~= nil then own.scheduleRefresh() end
        end,
        -- An amount the box cannot read stays in it, with a hint under it.
        onEnter = function()
            if own.painting then return end
            local key = own.capDraftKey or own.editorKey
            own.saveCapDraft(false)
            own.noteDraft()
            if detail._kind == "watch" then own.watchCapEntered(key) end
        end,
        onChange = function(_, valid)
            if own.painting or own.editorKey == nil then return end
            -- A draft until it is saved: no repaint writes the saved figure over it.
            own.capDraftKey, own.capDraftBox = own.editorKey, editRow.cap
            own.capInvalid, own.capRefused = not valid, nil
            own.echo(editRow, editRow.cap and editRow.cap:GetCopper() or nil)
            if own.typedCap(editRow.cap, valid) then return end
            own.noteDraft()
        end,
    })
    if editRow.cap ~= nil then call(editRow.cap.echo, "Hide") end
    if editRow.cap ~= nil and type(editRow.cap.HookScript) == "function" then
        -- Leaving the box saves a readable amount onto the line it was typed for, as Enter does.
        pcall(editRow.cap.HookScript, editRow.cap, "OnEditFocusLost", function(box)
            if own.capDraftBox == box then own.saveCapDraft(false) end
        end)
    end
    -- Escape puts the saved max price back and saves nothing.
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
    if type(UI.ChainFocus) == "function" then
        pcall(UI.ChainFocus, { qtyBox, editRow.cap })
    end

    local field = own.FIELD
    editRow:AddRow(field.qty, { labelResolver = TEXT.qtyLabel, kind = "control",
        control = editRow.qty, controlWidth = 96 })
    editRow:AddRow(field.cap, { labelResolver = TEXT.capEditLabel, kind = "control",
        control = editRow.cap, controlWidth = own.CAP_BOX_WIDTH })
    local capField = editRow[field.cap]
    editRow.qtyLabel = editRow[field.qty] and editRow[field.qty].label
    editRow.capLabel = capField and capField.label
    -- The amount the box reads, beside it while a draft differs from the saved figure. The widget's
    -- own echo would hang outside the grid's slot.
    editRow.capEcho = UI.MoneyText(editRow, { mode = "table", justify = "LEFT", pad = false })
    if editRow.capEcho ~= nil and editRow.cap ~= nil then
        call(editRow.capEcho, "SetPoint", "LEFT", editRow.cap, "RIGHT", themeSpace("sm", 4), 0)
        call(editRow.capEcho, "Hide")
    end

    -- Why the box's amount was not saved.
    detail.capHint = UI.TextBlock(block, { maxLines = 2, font = "small", color = "text.hi" })
    block:Add(detail.capHint, { measure = true })
    local hint = detail.capHint
    if hint ~= nil then
        -- A badge with no word is the warn mark, and the badge repaints it on a colour-vision
        -- change.
        hint.glyph = UI.Badge(hint, { state = "warn", width = UI.BADGE_GLYPH_SLOT or 12,
            point = { "TOPLEFT", hint, "TOPLEFT", 0, 1 } })
        call(hint.glyph, "SetState", "warn")
        -- An empty block has no height, and the game draws nothing anchored to a frame without one.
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
        -- The words fold at the block's width less the mark's room.
        local setTextWidth = hint.SetTextWidth
        function hint:SetTextWidth(width)
            local w = tonumber(width)
            if w == nil then return false end
            return setTextWidth(self, math.max(1, w - own.HINT_GLYPH_ROOM))
        end
    end

    -- Where the saved max price came from and when. On a line of its own, because German needs more
    -- room than there is beside the box. Cleared while the box holds a draft.
    local sourceRow = lineRow(block, 0)
    detail.capSourceRow = sourceRow
    block:Add(sourceRow, { measure = true })
    editRow.capSource = UI.Label(sourceRow, { font = "small", color = "text.low" })
    -- Stands in for `capEcho` where the line's presses take the room beside the box
    -- (`own.standLinePresses`).
    sourceRow.echo = UI.MoneyText(sourceRow, { mode = "table", justify = "LEFT", pad = false })
    call(sourceRow.echo, "Hide")
    editRow._echoBeside, editRow._echoUnder = editRow.capEcho, sourceRow.echo

    -- On the Watch tab, why Watch does not take this item.
    local watchRow = detail._kind == "watch" and lineRow(block, 0) or nil
    detail.watchLineRow = watchRow
    if watchRow ~= nil then
        block:Add(watchRow, { measure = true })
        watchRow.hint = UI.Label(watchRow, { font = "small", color = "text.low", wrap = true,
            maxLines = 2 })
    end

    -- Above the figures, so "no price for this variant" is read before the any-variant price under
    -- it.
    detail.noMarket = UI.TextBlock(block, { maxLines = 2, font = "small", color = "text.mid" })
    block:Add(detail.noMarket, { measure = true })

    -- Each figure's age stands beside it where both fit, else under it (`own.layoutAges`), so it is
    -- never cut. The chip is the pane's child because it may stand in either place.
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
    -- How the max price compares, under the figures. Its handles name the grids' own regions, where
    -- the tests' frame walk reads them.
    local marketGrid, buyoutGrid = detail.marketGrid, detail.buyoutGrid
    local marketRow = lineRow(block, 0)
    detail.marketRow = marketRow
    -- Anchored even at zero height, so the row has a place when it is shown before there is a
    -- comparison.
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
        onClick = function(button) BBB:ShoppingFillCap(selected, "buyout", button) end,
    })
    fitPress(pressRow.useBuyout, 100, 260)
    -- Built twice, because a press must stand inside its parent: on their own row and on the edit
    -- lines. `pressRow` names the pair in use (`own.standLinePresses`).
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

-- Under "All lists" the header's presses act on the selected line's list.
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

-- Rounded down, for display only. The check against the max price is exact and compares totals.
local function unitOf(entry)
    local count = tonumber(entry.count) or 0
    local buyout = tonumber(entry.buyoutCopper)
    if buyout == nil or count <= 0 then return nil end
    return math.floor(buyout / count)
end

-- ── The paint ───────────────────────────────────────────────────────────────

-- A press no repaint may disturb: waiting on the game, showing a stop, or at stage two over a
-- purchase the client still holds.
local function busy(button)
    if type(button) ~= "table" then return false end
    local phase = call(button, "Phase")
    if phase == "pending" or phase == "blizzard_confirm" or phase == "review" then
        return true
    end
    local stage = call(button, "Stage")
    return type(stage) == "number" and stage > 1 and own.standingQuote() ~= nil
end

-- Not while busy: a pending press still has an outcome to report, a stop is there to be read, and
-- stage two has cost the player a click.
local function releaseBuy(button)
    if type(button) ~= "table" then return false end
    if not busy(button) then call(button, "Disarm") end
    return true
end

-- ── The editor and the header, painted ──────────────────────────────────────

-- While the line's purchase waits on the game, the presses that change or remove the line wait too:
-- its outcome is booked onto this line.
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

-- The Quantity line's press that takes what is held off a line of the player's own: how many would
-- come off, or that they are enough; down with nothing to take.
function own.paintTakeHeld(detail, task)
    local press = detail.editRow.takeHeld
    if press == nil then return end
    local more, enough = 0, false
    if detail._kind ~= "watch" then more, enough = own.takeable(task) end
    if more > 0 then
        own.figures.take = more
        press:SetWords(enough and TEXT.haveEnough or own.FIGURE_TEXT.take)
    end
    setShown(press, more > 0)
end

-- A larger ratio is not drawn. Must match `F.PERCENT_CAP` in UI/MarketFrames.lua.
own.PERCENT_CAP = 100000

-- Answers whether a market figure is on the pane, so the caller knows whether there is one to take
-- down later.
function own.paintEditor(detail, task)
    own.painting = true
    local editRow = detail.editRow
    editRow._inStackPass = true
    for _, spec in ipairs(own.FIGURES) do
        if detail[spec.grid] ~= nil then detail[spec.grid]._inStackPass = true end
    end
    own.editorKey = task.taskUid
    -- A draft held for another line is dropped, or leaving the box would save it onto this one.
    if (own.capDraftKey ~= nil and own.capDraftKey ~= task.taskUid)
        or (own.qtyDraftKey ~= nil and own.qtyDraftKey ~= task.taskUid) then
        own.dropDrafts()
    end
    setShown(editRow, true)
    -- A phrase asks for no number of anything.
    editRow:ShowRow(own.FIELD.qty, task.phrase == nil)
    setShown(detail.capSourceRow, true)
    call(editRow.capSource, "Show")
    -- The keyboard can stay in the box while the selection moves to another line, so its text is
    -- compared too.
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
        -- An empty box says there is no max price yet, never an example amount that could be read
        -- as one. The box widens to hold those words in the player's language.
        editRow._capHint = (detail._kind == "watch" or own.anyPrice(task)) and task.phrase == nil
            and TEXT.anyPrice or TEXT.noCapPlaceholder
        setResolver(box.placeholder, editRow._capHint)
        own.fitCapBox(box, editRow[own.FIELD.cap])
        -- Written only where it differs, because a write moves the player's cursor.
        if own.capDraftBox ~= box
            and (not box:IsValid() or box:GetCopper() ~= task.capCopper) then
            box:SetCopper(task.capCopper)
        end
        call(box.echo, "Hide")
        drafting = own.echo(editRow, box:IsValid() and box:GetCopper() or nil) == true
        if not box:IsValid() then
            setResolver(detail.capHint, TEXT.capInvalid)
            setShown(detail.capHint, true)
        elseif own.capRefused and own.capDraftBox == box then
            local copper = box:GetCopper()
            setResolver(detail.capHint, function() return own.capRefusal(copper) or "" end)
            setShown(detail.capHint, true)
        elseif own.updatedClient() and own.capDraftBox == box
            and own.capDraftKey == task.taskUid and box:GetCopper() == nil
            and task.capCopper ~= nil then
            -- An emptied box waits for Enter, which removes the max price.
            setResolver(detail.capHint, TEXT.capEmpty)
            setShown(detail.capHint, true)
        end
    end
    if own.qtyRefused ~= nil and own.qtyDraftKey == task.taskUid and not shownFlag(detail.capHint)
        and own.draftPending(task.taskUid) then
        setResolver(detail.capHint, TEXT.qtyRefused)
        setShown(detail.capHint, true)
    end

    -- This item's figures only. nil when prices are switched off or no price source is open: then
    -- no figure, no sentence about one and no press to save one.
    local quote, unheld = own.lineQuote(task)
    -- `own.farBelow` uses this same read on this paint. Keyed by the line, so two variants of an
    -- item never share a figure.
    own.editorQuote, own.editorQuoteItem, own.editorQuotePaint = quote, task.taskUid, paintCount
    local shownFigure = false
    local market = detail.marketRow
    local presses = detail.pressRow
    setShown(presses, true)
    local buyoutField = detail.buyoutGrid and detail.buyoutGrid[own.FIELD.buyout]
    setResolver(buyoutField and buyoutField.label, TEXT.buyoutLabel)
    if unheld then
        -- No price for this variant: the item's min buyout is shown only as an any-variant price,
        -- and nothing is compared with it.
        setResolver(detail.noMarket, TEXT.noVariantPrice)
        setShown(detail.noMarket, true)
        local floor = task.itemId ~= 82800 and own.quote(task.itemId) or nil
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
                local at, why
                if spec.field == "buyout" and ask("GetGameVersion") == "retail" then
                    local press = presses.useBuyout
                    copper, at, why = own.retailBuyout(task, copper)
                    press._line, press._buyout, press._readAt = task.taskUid, copper, at
                    press:SetReason(why and why[1], why and why[2])
                end
                setShown(grid, true)
                grid:SetMoney(spec.id, copper)
                if at and grid.ageChip then
                    grid.ageChip:SetRead(own.serverAt(at))
                elseif grid.ageChip then
                    grid.ageChip:SetQuote(quote, spec.figure)
                end
                grid:ShowRow(spec.id, true)
                -- A watch item takes only a typed price, so no press saves a market figure.
                if detail._kind ~= "watch" then
                    call(presses[spec.press], "Refresh")
                    call(presses[spec.press], "Show")
                end
                shownFigure = true
            end
        end
        setShown(market, shownFigure)
        -- A figure led by another player's scan is held but not offered, so do not claim that the
        -- item has no price.
        if not shownFigure and not quote.peerLed and own.watchLineUnsearchable(detail, task) == nil then
            setResolver(detail.noMarket, TEXT.noMarket)
            setShown(detail.noMarket, true)
        end
        -- This compares the saved max price, so not while the box holds a draft.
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
    own.paintTakeHeld(detail, task)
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
    -- One picked in the header's finder opens in Quantity with the figure selected, so typing
    -- replaces it.
    if own.focusQtyFor ~= nil and detail._kind ~= "watch" then
        local wanted = own.focusQtyFor == task.taskUid
        own.focusQtyFor = nil
        local qtyBox = editRow.qty and editRow.qty.box
        if wanted and qtyBox ~= nil and not call(qtyBox, "IsLocked") then
            call(qtyBox, "SetFocus")
            call(qtyBox, "HighlightText")
            own.qtyFrom = task.taskUid
        end
    end
    return shownFigure
end
-- The header: the picker's word, the add box, and whichever of the list's own rows
-- the moment calls for — naming a list, confirming a delete, the list's presses, or
-- the synced plan's copy press — with the last press's sentence under them. On Retail and WoW
-- Forever the list's presses are in its menu beside New list (UI/ShoppingMenu.lua), and a name
-- box or a question takes the picker's place with both.
function own.paintHeader(view)
    local header = view.header
    if type(header) ~= "table" then return end
    own.paintPicker(view)
    for _, name in ipairs({ "picker", "newList", "menu", "drop" }) do
        call(header[name], "Show")
    end
    call(header.newList, "Refresh")
    local asking = own.editing ~= nil or (own.confirmDelete and own.confirmDelete.view == view)
    if header.menu ~= nil and asking then
        for _, name in ipairs({ "picker", "newList", "menu" }) do call(header[name], "Hide") end
    end
    -- The empty list offers New list itself, so only one is on screen.
    if own.emptyOffersNewList() or own.editing then call(header.newList, "Hide") end
    if not own.editing then call(header.nameBox, "Hide") end
    for _, name in ipairs({ "nameLabel", "save", "cancel", "rename", "delete",
        "deleteConfirm", "moveUp", "moveDown", "copy", "confirm", "message" }) do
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
        if header.menu == nil then call(header.nameLabel, "Show") end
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
    elseif contextId ~= nil and header.menu == nil then
        local _, index = own.listById(contextId)
        for _, name in ipairs({ "rename", "delete" }) do
            call(header[name], "SetReason", nil)
            call(header[name], "Refresh")
            call(header[name], "Show")
        end
        if index ~= nil and index > 1 then
            call(header.moveUp, "Refresh")
            call(header.moveUp, "Show")
        end
        if index ~= nil and index < #own.lists() then
            call(header.moveDown, "Refresh")
            call(header.moveDown, "Show")
        end
    elseif own.filter == "synced"
        or (own.filter == "all" and (taskByUid(selected) or {}).source == "plan") then
        call(header.copy, "Refresh")
        -- Away from the house the copy could only refuse, because a synced task's item is readable
        -- only there. `AHReady` is asked unpaced (`true`): a paint must not arm a wait on the
        -- game's gate.
        local _, why = ask("AHReady", "buy", true)
        if why == "ah_closed" then
            call(header.copy, "SetReason", "SHOP_LIST_COPY_AT_HOUSE",
                "Open the auction house to copy these lists.")
            -- Also said under the press, since no bar is up with nothing selected.
            copyAway = true
        else
            call(header.copy, "SetReason", nil)
        end
        call(header.copy, "Show")
    end
    local finder = header.finder
    if own.message ~= nil then
        header.message:SetUntrusted(own.message.text)
        call(header.message, "Show")
    elseif copyAway then
        setResolver(header.message, TEXT.copyNeedsHouse)
        call(header.message, "Show")
    elseif finder ~= nil and finder:State() == "results" then
        local words = (finder:Loading() and own.WATCH_FIND_WORDS.loading)
            or (finder:Capped() and own.WATCH_FIND_WORDS.capped) or nil
        if words ~= nil then
            setResolver(header.message, words)
            call(header.message, "Show")
        end
    end
end

-- The companion's compact header gives up rows on a short pane instead (`layoutView` in
-- UI/ShoppingFrames.lua).
function own.steadyHeader(view)
    return own.updatedClient() and type(view) == "table" and view.mode ~= "compact"
end

-- Whether the list's empty view offers New list itself: no list of the player's own,
-- none being named, and nothing on the list the player is looking at. On Retail and WoW Forever
-- typing an item makes the list, and the view says so.
function own.emptyOffersNewList()
    return not own.updatedClient() and #own.lists() == 0 and own.editing == nil and #viewRows() == 0
end

-- The same item on a synced list and on one of the player's own is two rows with two max prices and
-- two counts, never summed, so the player is told.
function own.alsoOn(task, itemId)
    if itemId == nil or task.scope ~= "shopping" then return nil end
    local names, seen = {}, {}
    for _, other in ipairs(scopedTasks()) do
        -- Neither Watch's own list nor a feed is named as another list.
        if other ~= task and other.listKey ~= task.listKey and other.scope == "shopping" then
            local otherItem = isLocal(other) and other.itemId or itemIdFor(other.taskUid)
            -- Two versions of one item are two items.
            if otherItem == itemId and own.sameVersion(other.suffix, task.suffix, other.retailKey, task.retailKey) then
                local name = isLocal(other) and other.listName or TEXT.syncedLists()
                if not seen[name] then
                    seen[name] = true
                    names[#names + 1] = name
                end
            end
        end
    end
    if #names == 0 then return nil end
    -- One name and a count here; all the names go to the hover.
    if #names == 1 then return TEXT.alsoOn(names[1]), names end
    return TEXT.alsoOnMore(names[1], #names - 1), names
end

local function paintIdentity(detail, task, action, itemId)
    setShown(detail.item, true)
    -- For a variant with a reading, the hover is the listing's own link.
    local listing = (task.suffix ~= nil or task.retailKey) and task.taskUid == selected and BBB:ShoppingListing()
        or nil
    bindItem(detail.item, itemId, task.title, task.suffix,
        type(listing) == "table" and listing.itemLink or nil, nil, nil,
        task.feed ~= nil and own.itemQuality(itemId) or nil, task.retailKey)
    -- The list name comes off disk, so it goes through `SetUntrusted`. A synced task's own title
    -- stands here, because its row names the item instead.
    local listText
    if task.feed ~= nil then return setShown(detail.identity, false) end
    if detail._kind == "watch" then
        -- The Watch tab is a single list, so no list is named.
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
    -- Other lists' names come off disk too, so each is sanitized.
    local also, names = own.alsoOn(task, itemId)
    local alsoRow = detail.alsoOn
    if also ~= nil and alsoRow ~= nil and alsoRow.words ~= nil then
        alsoRow.words:SetUntrusted(also)
        alsoRow._said = own.safeText(also)
        local safe = {}
        for _, name in ipairs(names) do safe[#safe + 1] = own.safeText(name) end
        alsoRow._names = safe
        -- With one other list the hover would only repeat the line.
        own.setHover(alsoRow, #names > 1)
        detail._alsoLive = true
    end
    if task.phrase ~= nil then
        setShown(detail.identity, false)
        return
    end
    setShown(detail.identity, true)
    -- The hoisted resolvers read `own.figures`, so a paint creates no function.
    local figures = own.figures
    figures.wanted, figures.done = requestedOf(task), doneOf(task)
    setResolver(detail.quantity, own.FIGURE_TEXT.quantity)
    figures.remaining = BBB:ShoppingRemaining(task)
    if figures.remaining ~= nil then
        setResolver(detail.remaining, own.FIGURE_TEXT.remaining)
    end
    -- Display only: what the player carries never lowers `requestedQty`, which the website owns. A
    -- zero is not said, since beside the bought count it reads as a second progress figure.
    -- The client counts an item whatever its version, so beside one version of several no count stands (own.reach).
    local counted = not task.retailKey and (tonumber(task.suffix) or 0) == 0
    figures.stock = counted and stockCount(task) or nil
    figures.coming = counted and own.updatedClient() and tonumber((ask("CraftMailCount", itemId))) or 0
    if (figures.stock ~= nil and figures.stock > 0) or figures.coming > 0 then
        setResolver(detail.stock, own.FIGURE_TEXT.stock)
    end
    if own.paintOthers ~= nil then own.paintOthers(detail, task, itemId) end
end

-- A synced task's max price and, where the plan sets one, the limit on the whole purchase.
local function paintCap(detail, taskUid)
    local copper, name, asOf = BBB:ShoppingCap(taskUid)
    if copper == nil then return end
    setShown(detail.capRow, true)
    setResolver(detail.capLabel, TEXT.capLabel)
    if type(detail.cap) == "table" and type(detail.cap.SetCopper) == "function" then
        detail.cap:SetCopper(copper)
    end
    -- The source and its age come with the task list. No price reader is called for a synced row.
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
end

-- Reduce remaining's caption carries no count, which would flicker while the player loots. The
-- press is offered only over a count above zero.
local function paintStockPresses(detail, task)
    if own.boughtOut(task) then return end
    setShown(detail.stockRow, true)
    if (own.reach(task) or 0) > 0 then
        call(detail.reduce, "Refresh")
        call(detail.reduce, "Show")
    end
    call(detail.alreadyStocked, "Refresh")
    call(detail.alreadyStocked, "Show")
end

-- The client decides the lane, never the edition of the game. AHBuy.lua asks both again inside the
-- click.
local function isCommodityRow(row)
    if type(row) ~= "table" or row.commodity ~= true then return false end
    return ask("AuctionGeneration") == "modern"
end

-- While a commodity purchase stands, the band shows that purchase instead of the reading: a
-- commodity row is a price tier, not what Complete purchase pays.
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
-- On the player's own lists at the modern house, the band shows each price step of the reading
-- (PriceSteps.lua). Picking a step sets the line's max price.

-- What a pick is held against when the player typed no max price: the item's held price, else the
-- cheapest unit of another seller the lane would buy. It must be the figure AHBuy.lua checks such a
-- max price against.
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

-- `held`: the buy lane never buys at this price, because the seller may be another of the player's
-- own characters.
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

-- A key and its resolver, or nil where the step can be picked.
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

function own.stepHint(step)
    if type(step) ~= "table" then return nil end
    local lines = {}
    if step.pick ~= nil and own.stepWhy(step) == nil then lines[#lines + 1] = TEXT.stepPick(step.pick) end
    if step.bait then lines[#lines + 1] = TEXT.stepBaitTip() end
    if (tonumber(step.own) or 0) > 0 then lines[#lines + 1] = TEXT.stepYoursTip(step.own) end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

function own.pickPressed(hit)
    local step = type(hit) == "table" and hit._step or nil
    if type(step) ~= "table" then return end
    if not BBB:ShoppingPickStep(step.unit) then BBB:ShoppingRefresh() end
end

-- nil where the band draws plain listings. `pick` is the max price a step sets, `why` the reason it
-- sets none.
function own.ladderSteps()
    if not searched() or type(BBB.PriceStepBuyCap) ~= "function" then return nil end
    local task = taskByUid(selected)
    -- A line bought in full has nothing a pick could buy: its band says so as before. A feed's row
    -- has no max price to pick.
    if not isLocal(task) or not own.keepsReadings(task) or own.boughtOut(task) or task.feed ~= nil then
        return nil
    end
    -- The layout asks for the same steps again within one paint.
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

--- Sets the selected line's max price to a step's price and ranks the reading on screen again under
--- it, with no search. Answers true, or nil and the word: `no_ladder`, `step_gone`,
--- `purchase_waits`, or the one `BBB.PriceStepBuyCap` gave.
function BBB:ShoppingPickStep(unitCopper)
    local unit = tonumber(unitCopper)
    local task = taskByUid(selected)
    if unit == nil or task == nil then return nil, "no_ladder" end
    -- Judged afresh at the click, against the line and its price as they stand now.
    own.ladderMemo = nil
    local steps = own.ladderSteps()
    if steps == nil then return nil, "no_ladder" end
    -- A purchase on its way is booked onto the line as it was.
    if own.purchaseAfoot() or own.pendingNow(task.taskUid) then return nil, "purchase_waits" end
    local found = nil
    for _, step in ipairs(steps) do
        if step.unit == unit then found = step end
    end
    if found == nil then return nil, "step_gone" end
    if found.pick == nil then return nil, found.why end
    if task.capCopper == found.pick and (task.capBasis or "manual") == "manual" then return true end
    -- The box's draft is dropped before the keyboard leaves it, or leaving would save the draft
    -- over the pick.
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

-- nil over a standing purchase, which the quote line names.
function own.bandTitle()
    local first = own.bandEntries()[1]
    if first == nil or first.purchase then return nil end
    local at, now = snapshot and tonumber(snapshot.at), frameNow()
    if at == nil or now == nil then return nil end
    local seconds = math.max(0, now - at)
    -- Seconds under a minute, because "just now" beside a press already out of date would
    -- contradict the bar.
    if own.updatedClient() then own.armReadAgeTick(snapshot, 60 - (seconds % 60)) end
    local age
    if seconds >= 10 and seconds < 60 then
        local span = BBB.DurationUnitText("second", math.floor(seconds))
        age = span and BBB.FormatLabel("UI_AGE_AGO", "%s ago", span)
    else
        age = BBB.AgeAgoText(seconds)
    end
    if type(age) ~= "string" then return nil end
    -- The ladder draws the steps past the max price too, and a feed's row names none.
    local task = taskByUid(selected)
    if own.anyPrice(task) or first.step or (task ~= nil and task.feed ~= nil) then
        return BBB.FormatLabel("SHOP_BAND_TITLE_ANY", "Listings · read %s", age)
    end
    return BBB.FormatLabel("SHOP_BAND_TITLE",
        "Listings at or under your max price · read %s", age)
end

-- What a reading with nothing to buy found. The Classic clients keep the adapter's own sentence.
function own.readingWords(result, task)
    if task ~= nil and task.feed ~= nil and type(result) == "table" and result.offerGone ~= nil then
        return task.feed:words(result.offerGone)()
    end
    if BBB.FIRST_OPEN == true and type(result) == "table" and result.soldOut == true
        and (tonumber(result.bidOnlyCount) or 0) == 0 then
        if (tonumber(result.matched) or 0) == 0 or own.anyPrice(task) then
            return COLS.status.none_listed()
        end
        return COLS.status.none_at_cap()
    end
    return ask("AHSearchOutcomeText", result) or ask("AHSearchCoverageText", result)
end

-- Adds when the house was read, so a press that found nothing still reads as a search that
-- happened.
function own.withReadAge(said)
    if BBB.FIRST_OPEN ~= true or type(said) ~= "string" or said == "" then return said end
    local reading = snapshot
    local at, now = reading and tonumber(reading.at), frameNow()
    if at == nil or now == nil then return said end
    local seconds = math.max(0, now - at)
    local age = BBB.AgeAgoText(seconds)
    if type(age) ~= "string" then return said end
    own.armReadAgeTick(reading, 60 - (seconds % 60))
    -- A sentence's full stop goes where the age follows it; the point of "Nichts bis Max." stays.
    if said ~= COLS.status.none_at_cap() then said = said:gsub("([^%.])%.$", "%1") end
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", said,
        BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age))
end

-- One repaint per reading, as its age turns over a minute, and only while that reading is still on
-- screen.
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

-- Swapped only on a change: attaching the same press again would redraw its state over the stop
-- just written.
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

-- It takes the place of Search this item, so a click counts only once it has stood a moment: the
-- second click of a double-click on Search pauses nothing.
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

-- Our own market sweep is holding the search, so the bar names the sweep and not a wait on the
-- game. Answers whether it does.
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

-- The quote line counts down in seconds, so that line alone is redrawn once a second while a quote
-- with a deadline stands. Nothing is armed here.
local quoteTicking = false
local quoteTick

local function armQuoteTick()
    if quoteTicking then return end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    if pcall(timer.After, 1, quoteTick) then quoteTicking = true end
end

-- Hoisted resolvers, reading what the last paint stored in `own.figures`.
own.figures = {}
own.FIGURE_TEXT = {
    quantity = function() return TEXT.quantity(own.figures.done, own.figures.wanted) end,
    remaining = function() return TEXT.remaining(own.figures.remaining) end,
    stock = function() return TEXT.stockLine(own.figures.stock, own.figures.coming) end,
    take = function() return TEXT.subtract(own.figures.take) end,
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
-- Rewritten in place; `quoteShown` points at it while a server quote is on screen.
own.shownQuote = {}

local function paintQuote(detail, task)
    local quote = ask("AHBuyQuote")
    -- The client holds one purchase, and by now the pane may show another task or a newer revision
    -- of it.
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
    -- Click two cannot pay an expired quote, so `quoteShown` is cleared. The line still says whose
    -- total it was and that it ran out.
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
        -- Only the server's figure, once it is on screen, reaches click two.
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

-- Answers the press now in the primary slot. A busy press is never armed again: `SetContext` on a
-- pending one would drop the wait for its outcome and leave Buy next one click from a second
-- purchase.
local function armBuy(detail, task, view)
    local bar = detail.bar
    local row = BBB:ShoppingListing()
    if row == nil then return nil end
    -- One lane arms and the other is released: two live presses for one task could buy it twice.
    local commodity = isCommodityRow(row)
    local armed = commodity and detail.buyCommodity or detail.buy
    local other = commodity and detail.buy or detail.buyCommodity
    if busy(other) then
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
        -- A busy press keeps the context it opened with.
        paintQuote(detail, task)
        return armed
    end
    local ctx = {
        taskUid = task.taskUid,
        -- When the reading was taken, not when the press was armed: a repaint over an old reading
        -- must stay old.
        asOf = tonumber(snapshot and snapshot.at),
        -- The player's gold at the reading, so a stop for lack of funds can show it beside the gold
        -- now.
        fundsAtRead = tonumber(snapshot and snapshot.funds),
        -- So the lane's verdict can be told to this press.
        button = armed,
        shownAt = own.settleFor(task.taskUid, row),
        -- The player's own pick ends a handed-on wait but still stands the settle (UI/Confirm.lua).
        playerPick = (own.playerPicked ~= nil and own.playerPicked == task.taskUid) or nil,
        watchDwell = own.watchDwellFor(task),
        -- A feed's row the tab brought up by itself is bought by no scroll (UI/Confirm.lua `ctx.unasked`).
        unasked = task.feed ~= nil and own.unasked or nil,
        -- Adds the player's answers for this listing, the only way they reach AHBuy.lua's checks.
        request = withAcks(task, row, {
            taskUid = task.taskUid,
            taskRevision = task.revision,
            row = row,
            -- The two figures the pane showed, so an edit under the press stops it (`list_changed`
            -- in AHBuy.lua).
            lane = isLocal(task) and "local" or nil,
            lineQty = isLocal(task) and task.requestedQty or nil,
            lineCap = isLocal(task) and task.capCopper or nil,
            -- Set where Reduce remaining lowered what the pane shows. It bounds the purchase.
            shownRemaining = own.stockBound(task),
        }),
    }
    -- A stackable of the player's own list is bought as the fill this pane shows, and the
    -- press carries it: the lane holds the purchase to its quantity, its total and its dearest
    -- unit. Where a recent price says no unit is dear the one press buys it (own.pressTerms).
    -- One auction of an item is one press whatever it costs, and says the same of its price. A
    -- stackable Watch found is bought as one of a list is.
    local each = tonumber(row.perAuctionCopper)
    if (commodity or (each ~= nil and task.scope ~= "watch")) and isLocal(task) and own.updatedClient() then
        local limit, yard = nil, nil
        if own.dearLimit ~= nil then limit, yard = own.dearLimit(task) end
        local wants = { taskUid = task.taskUid, row = row, shownRemaining = ctx.request.shownRemaining,
            limitCopper = limit }
        local fill = not commodity and { quantity = 1, totalCopper = each,
            marginalUnitCopper = each, cheapestUnitCopper = each } or ask("AHBuyFill", wants)
        local his = commodity and own.merchantStop ~= nil and own.merchantStop(task, fill) or nil
        if his ~= nil then
            -- He bounds how many are bought, and never makes a dear unit less dear.
            wants.limitCopper, limit = his, limit ~= nil and math.min(limit, his) or nil
            fill = ask("AHBuyFill", wants)
        end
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
    -- Set before arming, so the press is never ready for an instant inside the repaint.
    if view ~= nil and own.updatedClient() and (ask("AHBuyGateOpen") == false
        or (view.kind == "watch" and own.watchDwellLeft(ctx) > 0)) then
        call(armed, "SetNotReady", true)
    end
    pcall(armed.SetContext, armed, ctx)
    if call(armed, "Phase") == "armed" then own.staleTick(ctx.asOf) end
    -- A quote can outlive the stage that opened it, so the line is painted from the lane every
    -- time.
    paintQuote(detail, task)
    return armed
end

-- The bar's context line: only the figures of the action the primary press will take.
local function paintContext(bar, itemId, count, unit, total, task, row, note, tone)
    if type(bar) ~= "table" or type(bar.SetContext) ~= "function" then return end
    local ctx = { item = itemId, noteResolver = note, noteTone = tone }
    -- A variant's full name, with the listing's own link where there is a reading.
    local suffix = type(task) == "table" and tonumber(task.suffix) or nil
    if itemId ~= nil and type(task) == "table" and task.feed ~= nil then
        ctx.itemQuality = own.itemQuality(itemId)
    end
    if task and task.retailKey then
        ctx.itemName, ctx.itemTail = own.versionName(itemId, nil, task.retailKey, true)
        ctx.itemQuality = own.itemQuality(itemId)
        ctx.itemLink = type(row) == "table" and row.itemLink or nil
    elseif itemId ~= nil and suffix ~= nil and suffix > 0 then
        local name, _, tail = ask("ItemVersionName", itemId, suffix)
        if type(name) == "string" and name ~= "" then
            ctx.itemName, ctx.itemTail = name, tail
            ctx.itemQuality = own.itemQuality(itemId)
            ctx.itemLink = type(row) == "table" and type(row.itemLink) == "string"
                and row.itemLink or ask("ItemVersionString", itemId, suffix)
        end
    end
    -- The level already has a label above the Upgrades bar. Keep every crafted detail.
    if itemId and task and task.scope == "upgrades" and task.retailKey then
        local level = task.retailKey:match("^g:%d+:(%d+):0:0:0$")
        if level then
            ctx.itemTail = " (" .. level .. ")"
            ctx.itemName = own.itemName(itemId) .. ctx.itemTail
        end
    end
    if type(count) == "number" then
        ctx.qtyResolver = function() return ("%d"):format(count) end
    end
    -- On Retail and WoW Forever the price each of a single one is its total: said once.
    if count ~= 1 or total == nil or not own.updatedClient() then ctx.unit = unit end
    ctx.total = total
    bar:SetContext(ctx)
end

local function stopFor(task)
    if stop == nil or task == nil or stop.taskUid ~= task.taskUid then return nil end
    return stop
end

local function paintNoticeOn(view, task)
    local bar = view.detail.bar
    -- Says how long the game has to answer: a wait with no end reads as a hang.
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
    -- This word expires with the attempt it waited on.
    if notice.code == "awaiting_client_confirmation" then
        local state = ask("AHBuyState")
        if type(state) == "table" and state.observing ~= true then
            notice = nil
            return false
        end
    end
    -- The completion can arrive after the lane booked a failure. Its record then says confirmed.
    if notice.kind == "failure" and notice.attemptKey ~= nil then
        local outcome = ask("AHBuyOutcome")
        if type(outcome) == "table" and outcome.attemptKey == notice.attemptKey
            and outcome.outcome == "confirmed" then
            notice = { taskUid = notice.taskUid, kind = "confirmed",
                count = tonumber(outcome.count), total = tonumber(outcome.totalCopper),
                quoted = tonumber(outcome.quotedCopper) }
        end
    end
    local kind, code = notice.kind, notice.code
    local state, text
    if kind == "confirmed" then
        state, text = "done", ask("AHBuyOutcomeText", "confirmed")
        local bought = own.versionName(itemIdFor(task.taskUid), task.suffix, task.retailKey)
        if notice.count ~= nil and notice.total ~= nil and notice.quoted ~= nil then
            -- The house charged other than it quoted, so both are said.
            text = TEXT.boughtCharged(notice.count, bought, notice.total, notice.quoted)
        elseif notice.count ~= nil and notice.total ~= nil then
            text = TEXT.bought(notice.count, bought, notice.total)
        end
    elseif kind == "ended" then
        state = "disarmed"
    elseif kind == "left" then
        state, text = "disarmed", notice.text()
    elseif kind == "failure" then
        state = code == "protection_refused" and "refused" or "disarmed"
        text = ask("AHBuyFailureText", code, notice.clientError)
    else
        state, text = "disarmed", ask("AHBuyRefusalText", code)
    end
    text = type(text) == "string" and text or ""
    -- With no line left, the bar says only how the list ended, unless the house charged other than
    -- it quoted: nothing else on the page says that.
    local short, ends = notice.short, nil
    if notice.quoted == nil then
        ends = notice.everyLine and (notice.covered and TEXT.copyNothing or TEXT.everyLineBought)
            or notice.merchants and TEXT.merchantRest
            or short ~= nil and function() return TEXT.linesShort(short) end or nil
    end
    local left = ends ~= nil and not notice.everyLine
    if ends ~= nil then text = "" end
    if left then state = "disarmed" end
    bar:SetState(state, { becauseResolver = kind == "left" and BLANK or function() return text end,
        failed = kind == "failure" or nil, titleResolver = kind == "left" and notice.text or ends,
        tone = (left or kind == "left") and "info" or nil })
    return true
end

-- No purchase press while an attempt is unconfirmed. Another character's attempt gets no "I
-- checked" press either: only that character can check its bags and mail.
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
    detail._unsureAt = detail._unsureAt or own.watchNow()
    call(detail.tryAgain, "Refresh")
    call(detail.tryAgain, "Show")
end

-- An unknown outcome latches its task. Once the lane holds no unsettled attempt for that task, a
-- latch still standing is released.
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

local function paintIdlePress(detail, bar, reasonKey, reasonFallback)
    local primary = detail.buy
    if busy(detail.buyCommodity) then primary = detail.buyCommodity end
    if not busy(primary) then
        releaseBuy(detail.buy)
        releaseBuy(detail.buyCommodity)
    end
    setPrimary(bar, primary)
    if not busy(primary) and type(primary) == "table"
        and type(primary.SetReason) == "function" then
        primary:SetReason(reasonKey, reasonFallback)
    end
    -- A guided row has no press of its own to grey. Its try press is offered again here, and
    -- `own.standDownTry` greys it where there is nothing to buy.
    if not busy(primary) then own.offerTry(primary) end
    return primary
end

-- On the guided house the primary is Enable Buy next, which buys nothing, so with nothing to buy it
-- is greyed with the reason. Not hidden, so the bar's row does not move.
function own.standDownTry(primary, reasonKey, reasonFallback)
    if type(primary) ~= "table" or type(primary.SetReason) == "function" then return end
    local try = primary.tryMechanism
    if type(try) ~= "table" then return end
    call(try.press, "SetReason", reasonKey, reasonFallback)
end

own.NOT_SEARCHED = { key = "SHOP_NOT_SEARCHED", fallback = "Not searched yet." }

-- A feed's row bought, or one that costs more than the player carries: the greyed press's reasons.
own.FEED_BOUGHT = { "SHOP_STATUS_BOUGHT", "Bought" }
own.FEED_SHORT = { "SHOP_FUNDS_SHORT_TITLE", "Not enough gold" }

function own.feedShort(task)
    local buys = searched() and own.pressBuys(task, snapshot.result) or nil
    local purse = playerMoney()
    return buys ~= nil and purse ~= nil and buys.total ~= nil and buys.total > purse
end

-- Not this one, on a feed's row: not once a purchase of it is on its way, or stands at its second press.
function own.feedDismissFor(detail, task)
    if own.boughtOut(task) or own.pendingUids[task.taskUid] or own.watchBuying(detail, task.taskUid) then
        return nil
    end
    local stage = call(detail.buyCommodity, "Stage")
    if type(stage) == "number" and stage > 1 and call(detail.bar, "Primary") == detail.buyCommodity then
        return nil
    end
    return detail.watchDismiss
end

-- What was typed over a feed's list is taken or put away: a press it had stopped stands again.
function own.typedRight()
    if type(stop) == "table" and stop.typed then abandonReviews(stop.taskUid) end
end

function own.unasked(ctx) return own.playerPicked ~= ctx.taskUid end

-- The player's own pick of line `uid`, before it is selected. A feed's offer keeps the row it was then (`picked`).
function own.handPick(uid)
    own.playerPicked = uid
    local task = taskByUid(uid)
    if task ~= nil and task.offer ~= nil then task.offer.picked = task.offer.row end
end

-- The picked row clicked again: what its reading left is judged for the player's own pick.
function own.feedAgain(task)
    own.handPick(task.taskUid)
    if searched() and snapshot.result.offerGone ~= nil then snapshot = own.feedRead(task, snapshot) end
    scheduleRefresh()
end

-- The press itself: the feed keeps the row away, and the walk goes on from it as from one bought. The press stands
-- where it did as the next row comes up, so a click inside the settle was aimed at the one before.
function own.feedDismiss(detail)
    local up = own.broughtUp
    if up ~= nil and up.uid == selected and own.watchSettling(up.at) then return false end
    local task = taskByUid(selected)
    if task == nil or task.feed == nil or own.feedDismissFor(detail, task) == nil then
        BBB:ShoppingRefresh()
        return false
    end
    notice = nil
    task.feed:dismiss(task)
    task.feed:passed()
    own.lap = { from = selected, seen = { [selected] = true } }
    own.driveLap(own.lap)
    if selected == task.taskUid then BBB:ShoppingSelect(nil) end
    task.feed:refill()
    BBB:ShoppingRefresh()
    return true
end

own.MERCHANT_SELLS = { "SHOP_BUY_MERCHANT", "A merchant sells it for less." }

own.STOCK_COVERS = { "SHOP_BUY_STOCK_COVERS", "You already have enough." }

-- The greyed press's hover after a stop that took the reading with it.
function own.goneReason(current)
    if type(current) == "table" and current.rereading then
        return "AH_POST_DEFER_PRICE_STALE", "re-checking the price"
    end
    if type(current) == "table" and current.why ~= nil then return current.why.key, current.why.fallback end
    if type(current) == "table" and current.reason == "quantity_changed" then
        return "AH_BUY_QUANTITY_CHANGED",
            "the quantity changed, so the purchase was cancelled; start it again"
    end
    return "AH_BUY_LISTING_MOVED", "that listing changed while you were reading it; search again"
end

own.TRY_REFUSED = { key = "SHOP_TRY_REFUSED", fallback = "The game refused Buy next on this"
    .. " visit; buy in the auction house's own window." }

-- Once the game has refused Buy next, another try this visit meets the same refusal, so the press
-- stays greyed until the auction house closes.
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

    -- A mount shows the selection only where it is a row of its own kind, Shopping or Watch.
    local task = own.viewTask(view)
    local state = task ~= nil and BBB:ShoppingRenderState() or "idle"
    if state ~= "unconfirmed" then detail._unsureAt = nil end
    local watching = view.kind == "watch"
    local rows = view.provider.rows
    -- The editor's row is shown or hidden once per paint; `clearDetail` leaves it alone.
    local feed = task ~= nil and task.feed or nil
    local editing = task ~= nil and not task.deal and feed == nil and isLocal(task) and state ~= "idle"
        and state ~= "unconfirmed"
    clearDetail(detail, editing)
    own.paintDealBlock(detail, nil)
    if view.feed ~= nil then view.feed:paintBlock(detail, nil) end
    if not editing then
        own.editorKey = nil
        setShown(detail.editRow, false)
    end

    if state == "idle" or task == nil then
        -- Nothing selected, so no purchase figures. A press still waiting on the game keeps its
        -- wait while it is off the screen.
        call(detail.state, "SetActionNote", nil)
        if #rows == 0 and not (watching and own.dealsShown()) then
            -- The list's own empty view already says it; twice would read as two different states.
            setShown(detail.state, false)
        elseif watching then
            if own.paintWatchIdle(detail) then
                detail._watchIdle = shownFlag(detail.state)
                own.paintWatchSwitches(view)
            else
                setShown(detail.state, false)
            end
        else
            -- A list of the player's own calls its rows items; one with synced tasks among them
            -- calls them tasks.
            local ownOnly = true
            for _, row in ipairs(rows) do
                if not isLocal(row) then ownOnly = false break end
            end
            call(detail.state, "Set", "empty", {
                titleResolver = TEXT.pickTitle,
                becauseResolver = ownOnly and view.feed == nil and TEXT.pickLine or TEXT.pick,
            })
            setShown(detail.state, true)
        end
        releaseBuy(detail.buy)
        releaseBuy(detail.buyCommodity)
        -- Our market sweep held a run with no line selected: the bar stays up to say so and offer
        -- the pause.
        if not watching and #rows > 0 and own.heldFor(nil) and not busy(detail.buy)
            and not busy(detail.buyCommodity) then
            setPrimary(bar, nil)
            setShown(bar, true)
            own.paintHold(detail, bar)
            return true
        end
        call(bar, "SetState", "idle")
        setShown(bar, false)
        return true
    end
    setShown(bar, true)

    local action, refusal = BBB:ShoppingAction(task.taskUid)
    local itemId = itemIdFor(task.taskUid)
    paintIdentity(detail, task, action, itemId)
    -- At the house, on the steady mounts and a feed's tab, the bar's context row stands from the pick:
    -- the item alone, until a reading puts the press's own figures beside it.
    if (feed ~= nil or own.steadyHeader(view)) and not watching
        and select(2, ask("AHReady", "buy", true)) ~= "ah_closed" then
        paintContext(bar, itemId, nil, nil, nil, task)
    end

    if state == "unconfirmed" then
        -- An unconfirmed purchase. Arming again could pay twice for something already bought, and
        -- greying the press for good would strand a purchase that really failed, so the player
        -- checks and says so first.
        paintUnconfirmed(detail, itemId)
        return true
    end
    own.releaseSettledLatch(task.taskUid)

    local localLine = isLocal(task)
    if feed ~= nil then
        feed:paintBlock(detail, task)
    elseif task.deal then
        own.paintDealBlock(detail, task)
    elseif localLine then
        view.marketShown = own.paintEditor(detail, task)
    else
        paintStockPresses(detail, task)
    end
    call(detail.search, "Refresh")
    call(detail.search, "SetReason", nil)
    call(detail.searchAgain, "Refresh")
    -- The draft comes first: figures not yet saved do not bound a purchase. A watch item needs no
    -- max price, since the listing's own price bounds it.
    local block = nil
    if localLine then
        -- What this paint drew from, so a keystroke repaints only when it changes the answer.
        own.draftSeen = own.draftSignature()
        local capBox = own.capDraftKey == task.taskUid and own.capDraftBox or nil
        local typed = own.updatedClient() and own.draftReason(task.taskUid, capBox) or nil
        if typed ~= nil then
            block = typed
            -- A stop met over this draft gives way to the draft's own reason.
            if type(stop) == "table" and stop.taskUid == task.taskUid
                and type(stop.detail) == "table" and stop.detail.field == "draft" then
                abandonReviews(task.taskUid)
            end
        elseif capBox ~= nil and (own.capRefused or not capBox:IsValid()) then
            -- Enter has already refused this amount, so the press asks for a new one and not for
            -- Enter.
            block = { "SHOP_BUY_CAP_REFUSED", "Fix the max price in the box first." }
        elseif own.draftPending(task.taskUid) then
            block = { "SHOP_BUY_DRAFT", "Press Enter to save your changes first." }
        elseif task.capCopper == nil and not watching and not own.anyPrice(task) then
            block = { "SHOP_BUY_CAP_MISSING", "Set a max price for this line first." }
        elseif (tonumber(task.remaining) or 0) <= 0 then
            block = watching and own.WATCH_REASONS.done
                or feed ~= nil and own.FEED_BOUGHT
                or { "SHOP_BUY_LINE_DONE", "Everything on this line is bought. Raise the"
                    .. " quantity or press Reset bought." }
        elseif own.stockBound(task) == 0 then
            block = own.STOCK_COVERS
        end
        if block == nil and not watching and state == "active" and BBB:ShoppingListing() ~= nil
            and own.atMerchant(task) then
            block = own.MERCHANT_SELLS
        end
        if block == nil and feed ~= nil and state == "active" and own.feedShort(task) then
            block = own.FEED_SHORT
        end
        local unsearchable = watching and own.watchLineUnsearchable(detail, task) or nil
        if unsearchable ~= nil then call(detail.search, "SetReason", unsearchable[1], unsearchable[2]) end
    else
        -- Nothing the player does here can arm this row, so the search is greyed too: it would rank
        -- listings for a purchase that cannot happen.
        block = own.planBlock(task, action)
        if block ~= nil then call(detail.search, "SetReason", block[1], block[2]) end
        -- Reduce remaining left nothing to buy. A search still reads the listings.
        if block == nil and own.stockBound(task) == 0 then block = own.STOCK_COVERS end
    end
    -- The website's switch for this addon release outranks every reason above, and is said before a
    -- search is spent.
    if ask("ActionFamilyReleaseOff", "buy") == true then
        block = { "SHOP_RELEASE_OFF", TEXT.releaseOffFallback }
        call(detail.search, "SetReason", "SHOP_RELEASE_OFF", "Buying from lists is paused for"
            .. " now; buy in the auction house's own window meanwhile.")
    end
    -- Once a row is armed, Search moves down beside Skip: as the secondary it left the context line
    -- too little room for its figures. Skip stays left of Search either way, so neither changes
    -- places.
    local armedRow = state == "active" and block == nil and BBB:ShoppingListing()
        or nil
    own.watchPaneArmed(task, armedRow)
    local skip = feed == nil and own.nextUid() ~= nil and detail.skip or nil
    -- While a risen quote waits for an answer, the press that declines it takes Skip's place.
    if own.quoteHeld(detail) then skip = detail.dontBuy end
    if armedRow ~= nil then
        setSecondary(bar, nil)
        -- Over Watch's listing, and on a feed's row, Not this one stands where Search this item does; a feed's
        -- row being bought has nothing in its place.
        local other
        if feed ~= nil then
            other = own.feedDismissFor(detail, task)
        else
            other = own.watchDismissFor(detail, task) or detail.searchAgain
        end
        setTertiary(bar, skip, other)
    else
        setSecondary(bar, detail.search)
        if feed ~= nil then
            setTertiary(bar, own.feedDismissFor(detail, task))
        else
            setTertiary(bar, state == "active" and skip or nil)
        end
    end

    if state == "active" then
        -- A local line's max price is on its editor.
        if not localLine then paintCap(detail, task.taskUid) end
        local band = own.bandEntries()
        detail._bandLive = #band > 0
        setShown(detail.bandFrame, #band > 0)
        -- Filled before the layout too, so a pane the client has not sized yet still shows its
        -- rows.
        fitColumns(detail, view.detailWidth or UI.SHOPPING_DETAIL_MIN_WIDTH)
        setBandRows(detail, math.min(#band, view.bandRows or (view.mode == "compact"
            and LAYOUT.COMPACT_BAND_ROWS or UI.SHOPPING_LISTING_ROWS)))
        fillBand(detail)
        local row = BBB:ShoppingListing()
        if block ~= nil then
            -- The listings stay on show, because the player sets a max price from them. The press
            -- stays greyed and says why.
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
            local result = snapshot and snapshot.result
            local said = own.withReadAge(own.readingWords(result, task))
            local ceiling = own.ceilingOf(action)
            local overCeiling = nil
            if ceiling ~= nil and type(result) == "table" then
                for _, entry in ipairs(result.overCap or {}) do
                    if entry.overCeiling then
                        -- A sample can speak only for the listings it read.
                        said = result.whole == true and TEXT.overCeiling(ceiling)
                            or TEXT.overCeilingSample(ceiling)
                        overCeiling = result.whole == true and "whole" or "sample"
                        break
                    end
                end
            end
            if type(said) == "string" and said ~= "" then
                local alone = not detail._bandLive and own.wellPrompt(view, true) or nil
                if alone ~= nil then
                    call(alone, "Set", "empty", { becauseResolver = function() return said end })
                    setShown(alone, true)
                else
                    detail.outcome:SetResolver(function() return said end)
                    setShown(detail.outcome, true)
                end
            end
            -- The press says only what the reading allows. "Nothing at your max price" needs the
            -- whole listing, or a sorted sample that holds the item; anything else is partial.
            -- Where another of the player's characters holds the cheapest price, it says that.
            local lost = feed ~= nil and type(result) == "table" and feed.REASONS[result.offerGone or false] or nil
            if lost ~= nil then
                own.standDownTry(paintIdlePress(detail, bar, lost.key, lost.fallback), lost.key, lost.fallback)
            elseif type(result) == "table" and type(result.rows) == "table"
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
                -- Nothing at the max price is normal for a watched item, so on the Watch tab the
                -- try press stays live: Watch is what it enables.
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
                    local fill = ctx.request.shownFill
                    paintContext(bar, itemId, tonumber(fill.quantity), nil,
                        tonumber(fill.totalCopper), task, nil, ctx.clause, ctx.clauseTone)
                else
                    -- The lane's own remainder, or the lower one where Reduce remaining lowered it.
                    local request = type(ctx) == "table" and ctx.request or nil
                    local asks = type(request) == "table" and tonumber(request.shownRemaining)
                        or own.updatedClient() and tonumber((ask("AHBuyRemaining", task)))
                        or nil
                    paintContext(bar, itemId, own.watchFill(task, ctx)
                        or asks or BBB:ShoppingRemaining(task), nil, nil, task)
                end
            elseif tonumber(target.perAuctionCopper) ~= nil then
                -- One press buys one auction. Beside a clause its price stands once, as the total.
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
        -- Says why a standing quote cannot be paid before the press is tried. Two of the reasons
        -- are waits on the game, not stops for the player.
        local quote = ask("AHBuyQuote")
        local phase = call(bar:Primary(), "Phase")
        -- On Retail and WoW Forever a Shopping mount names a wait only once it has lasted
        -- (`own.nameWait`).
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
            bar:SetState("ready")
        end
        -- Last, because a standing stop or notice outranks the lines above: the press they describe
        -- cannot fire until it is cleared.
        if not paintStopOn(view, task) then paintNoticeOn(view, task) end
        return true
    end

    -- Not searched yet. A synced task's max price is not shown until the player searches.
    local outcomeText = BBB:ShoppingIsSkipped(task.taskUid) and TEXT.skipped or nil
    -- Said on the pane too, not only on the greyed press's hover.
    if block ~= nil and not block.typed then
        outcomeText = own.blockText(block)
    end
    -- The bar already says to search again; a sentence beside it would say something else.
    local gone = stopFor(task)
    gone = (gone ~= nil and gone.readingGone and block == nil) and gone or nil
    -- Nor beside a search this house refused: the bar says why.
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
    -- No figures on the context line before a search: they belong to an action in flight.
    local reasonKey, reasonFallback = own.NOT_SEARCHED.key, own.NOT_SEARCHED.fallback
    if block ~= nil then
        reasonKey, reasonFallback = block[1], block[2]
    elseif gone ~= nil then
        reasonKey, reasonFallback = own.goneReason(gone)
    end
    local primary = paintIdlePress(detail, bar, reasonKey, reasonFallback)
    if block ~= nil then own.standDownTry(primary, block[1], block[2]) end
    if busy(primary) then
        -- A purchase standing while the line is searched again keeps its quote on the pane, and
        -- its press waits for what it would over a reading.
        if (tonumber(call(primary, "Stage")) or 1) > 1 then
            paintQuote(detail, task)
            own.holdBuy(view, primary)
        end
        -- A stop, or a purchase still being observed, can stand over a pane with no reading.
        if not paintStopOn(view, task) then paintNoticeOn(view, task) end
        return true
    end
    if localLine and refusal == "local_line" then
        -- A local line has no plan block to refuse it, so the house is asked directly.
        local _, why = ask("AHReady", "buy", true)
        if why == "ah_closed" then action, refusal = nil, "house_closed" end
    end
    if gone ~= nil and gone.rereading and own.paintGoneStop(view, task) then
        -- What moved stays said until the answer lands.
        return true
    elseif searchingUid == task.taskUid then
        bar:SetState("pending", { becauseResolver = TEXT.searching })
    elseif block == nil and own.heldFor(task.taskUid) and own.paintHold(detail, bar) then
        return true
    elseif type(snapshot) == "table" and snapshot.taskUid == task.taskUid
        and snapshot.refusal ~= nil then
        local said = searchRefusalText(snapshot.refusal, snapshot.cause)
        -- A neutral house refuses the task for the whole visit, so Search is greyed with the same
        -- words.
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
        call(detail.search, "SetReason", "AH_BUY_AH_CLOSED", "open the auction house first")
        own.standDownTry(primary, "AH_BUY_AH_CLOSED", "open the auction house first")
        -- The title says where the player has to be; the greyed press's hover says what to do.
        bar:SetState("disarmed", { titleResolver = TEXT.houseClosedTitle,
            becauseResolver = BLANK })
    elseif gone ~= nil and own.paintGoneStop(view, task) then
        -- Before the notice, which says the same sentence without what changed.
        return true
    elseif not paintNoticeOn(view, task) then
        bar:SetState("idle")
    end
    return true
end

-- One repaint decides the press's hold once (Retail and WoW Forever). A press held as the paint
-- begins stays held through it, and a paint that holds none releases it at its end, so it is never
-- ready for an instant in between.
local function paintView(view)
    if type(view.detail) ~= "table" then return false end
    view.holdSerial = (view.holdSerial or 0) + 1
    view.holdDecided = nil
    local painted = own.paintBody(view)
    if not view.holdDecided then own.holdBuy(view, nil) end
    return painted
end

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

-- A selection made outside the list reaches its highlight. Its row is scrolled to once per change,
-- so a player who scrolled away is not dragged back by the next repaint.
local function mirrorSelection(view)
    local list = view.list
    if type(list) ~= "table" or type(list.Selection) ~= "function" then return end
    local ok, ids = pcall(list.Selection, list)
    local current = ok and type(ids) == "table" and ids[1] or nil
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
    if own.updatedClient() and first >= 1 then
        -- The least scroll that shows the row whole.
        if index < first then
            pcall(list.ScrollTo, list, index)
        elseif index > last then
            pcall(list.ScrollTo, list, first + index - last)
        end
        return
    end
    if first < 1 or index < first or index > last then pcall(list.ScrollTo, list, index) end
end

-- Called from inside a click, where a full repaint would come at the wrong moment.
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

--- Loads the page a wrong-page stop named and ranks its rows again. One press loads and another
--- buys, so no row index is carried across the round trip. Answers whether the load started.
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
-- A frame of our own. Each event is registered in its own pcall, because `RegisterEvent` raises on
-- one this client does not have.
local listener = nil

-- Heard only to tell a waiting press what the lane concluded, a frame after the lane's own handler
-- ran.
local OUTCOME_EVENTS = {
    ITEM_PURCHASED = true, AUCTION_HOUSE_PURCHASE_COMPLETED = true,
    COMMODITY_PURCHASE_SUCCEEDED = true, COMMODITY_PURCHASE_FAILED = true,
}

-- The player bought the armed listing in the game's own window; this event names that auction and
-- confirms it. Only a line of the player's own counts it: a commodity's completion names nothing, a
-- synced task's receipt is the lane's to send, and the ledger books the purchase from the mail.
-- Ignored while the lane observes an attempt of its own.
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
    local booked = task.deal and task.feed == nil and ask("WatchDealBought", task.taskUid, count)
        or ask("ShoppingLocalRecordBought", task.taskUid, count)
    if booked ~= true then return false end
    notice = { taskUid = task.taskUid, kind = "confirmed", count = count,
        total = each or tonumber(found.buyoutCopper) }
    dropBoughtRow(task.taskUid, found)
    own.forgetRunReading(task.taskUid)
    scheduleRefresh()
    return true
end

-- A hidden mount is already dirty and paints when it shows, so an event arms nothing for it.
local function anyViewVisible()
    for _, view in ipairs(views) do
        if viewIsVisible(view) then return true end
    end
    return false
end

-- ── Watch's seams (AHWatch.lua, WoW Forever) ────────────────────────────────
--
-- Every Watch branch asks `own.watchOffered` first, so a client without Watch behaves as if it did
-- not exist. `own.stageWait` answers why a press at its second step waits on the game, or nil.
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

-- On Retail and WoW Forever a purchase press that must wait stays where it is, drawn not ready, and
-- takes no click: while the message gate is shut, while the lane reads the rows again, and during
-- Watch's dwell. `armed` nil releases every hold. Answers why it is held.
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
        -- The same press at the same step, held in the paint before this one too, is the same wait.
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

-- A wait with no name of its own: the bar shows its title alone.
own.WAIT_NAMED = { becauseResolver = function() return "" end }
-- Our own market scan's wait does have a name.
own.WAIT_SCAN = { becauseResolver = function() return ask("AHReadyText", "throttled") or "" end }

-- The press already shows the wait, so the bar names it only after `own.QUIET_WAIT`.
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

-- Draws the Watch tab's press ready once its dwell has stood; answers whether a dwell still holds
-- one.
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

-- Releases the press the moment the dwell ends: by the timer or by the first frame past it,
-- whichever the client runs first.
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

-- The client may reopen the gate with no event, so while a press is held the pane repaints each
-- second.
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

-- Anybody's message shuts the gate, so a press on offer is drawn not ready within this same event.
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

-- The selected task where it is a row of this mount's kind, else nil.
function own.viewTask(view)
    local task = taskByUid(selected)
    if task ~= nil and own.scopeOf(task) == (view.kind or "shopping") then return task end
    return nil
end

function own.watchViewVisible()
    for _, view in ipairs(views) do
        if view.kind == "watch" and viewIsVisible(view) then return true end
    end
    return false
end

function own.watchFocused(box)
    if type(box) ~= "table" or type(box.HasFocus) ~= "function" then return false end
    local ok, focused = pcall(box.HasFocus, box)
    return ok and focused == true
end

--- Saves what is typed in the editor, as leaving the line does.
function BBB:ShoppingSettleDrafts()
    own.settleDrafts()
end

--- What `ShoppingSettleDrafts` would save, by line key: `capCopper` (false for none) and `qty`. nil
--- where nothing would be saved.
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

--- What AHWatch.lua reads to decide whether Watch must hold.
function BBB:ShoppingWatchView()
    local typing = false
    for _, view in ipairs(views) do
        local detail = view.kind == "watch" and view.detail or nil
        local editRow = type(detail) == "table" and detail.editRow or nil
        if type(editRow) == "table" and (own.watchFocused(editRow.cap)
            or own.watchFocused(type(editRow.qty) == "table" and editRow.qty.box or nil)) then
            typing = true
        end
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

--- Selects the line Watch found a listing for, with that reading, as a search of the line would.
--- Refused where it would disturb the player (the tab hidden, a line of theirs selected, the list
--- running) or where the line has changed. Answers true and the dwell its press stands.
function BBB:ShoppingWatchHit(hit)
    if not own.watchOffered() or not own.watchViewVisible() then return false end
    if type(hit) ~= "table" or type(hit.taskUid) ~= "string" or type(hit.result) ~= "table" then
        return false
    end
    if own.isWatchUid(selected) or (run ~= nil and run.running == true) then return false end
    -- Nor beside another money press on offer: the two would stand side by side.
    if own.shoppingSelected() or own.pressOnOffer() then return false end
    local task = taskByUid(hit.taskUid)
    if task == nil or task.revision ~= hit.revision then return false end
    if not BBB:ShoppingSelect(hit.taskUid) or selected ~= hit.taskUid then return false end
    -- On the reading, so a stop that keeps the selection keeps the dwell too.
    local dwell = { at = nil, seconds = tonumber(BBB.AHW_DWELL) or 1, pressedAt = nil }
    snapshot = { taskUid = hit.taskUid, result = hit.result, revision = task.revision,
        at = frameNow(), funds = playerMoney(), watch = true, watchDwell = dwell }
    local taken = { taskUid = hit.taskUid, dwell = dwell, revision = task.revision }
    own.watchHit = taken
    recordStatus(hit.taskUid, true, hit.result)
    BBB:ShoppingRefresh()
    -- The first paint armed nothing and let the listing go (`own.settleWatchHit`).
    if own.watchHit ~= taken then return false end
    return true, dwell
end

--- Watch let go of its listing. The reading is dropped before the line is deselected, or it would
--- come back later as a held reading without Watch.
function BBB:ShoppingWatchEnd(uid, keepSelection)
    if not own.watchOffered() then return false end
    local hit = own.watchHit
    if type(hit) ~= "table" or (uid ~= nil and hit.taskUid ~= uid) then return false end
    own.watchHit = nil
    -- The switches come up where the listing's presses stood, so `own.watchSwitchPress` ignores a
    -- click for a moment.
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

-- A task selected on a visible Shopping mount is the player's own choice: Watch neither replaces it
-- nor searches under it.
function own.shoppingSelected()
    if selected == nil or own.isWatchUid(selected) then return false end
    return own.lineInSight(selected)
end

-- The money presses a listing's own press must not stand beside.
own.PRESS_FAMILIES = { buy = true, post = true, cancel = true }

function own.pressOnOffer()
    local read = UI.ConfirmPressOnOffer
    if type(read) ~= "function" then return false end
    local ok, offered = pcall(read, own.PRESS_FAMILIES)
    return not ok or offered == true
end

-- ── Deals (AHWatchDeals.lua, WoW Forever) ───────────────────────────────────

function own.dealsOffered()
    return own.watchOffered() and ask("WatchDealsOffered") == true
end

function own.dealsShown()
    return own.dealsOffered() and ask("WatchMode") == "deals"
end

-- What a vendor pays for one (the game's figure, or what a merchant last paid this character for
-- that exact item) and the profit over the listing. No market figure is read. `task` nil hides the
-- rows.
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
    -- What a phrase found has no vendor's figure: the line under it says for which words.
    if deal.phrase ~= nil then
        own.dealFacts = nil
        setShown(row, false)
        return true
    end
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

function TEXT.phraseSearch()
    return label("SHOP_WATCH_PHRASE_SEARCH", "Start watching and Watch looks for items with these words.")
end

function TEXT.phraseFound(phrase)
    return BBB.FormatLabel("SHOP_WATCH_PHRASE_FOUND", "Found for \"%s\".", phrase)
end

function TEXT.watchNoSuchItem()
    return label("SHOP_WATCH_FIND_NO_ID", "No item has that number.")
end

--- Adds an item from the Watch tab's finder and opens it. Answers the line's key, or nil and the
--- refusal word; `needs_version` is not said, because the finder then lists the variants. `suffix`
--- 0 is a piece of gear with only one variant, and a link's own variant wins.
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
        -- A link whose item class the client has not read yet goes on by its id: the verdict below
        -- still refuses gear that needs a variant.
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

--- Put a phrase ("of the bear") on Watch's list from the finder's last row, and open it with the
--- keyboard in its max price, which it needs before Watch looks for it: the line key (a new line, or the
--- one that holds it already), or nil and the refusal word.
function BBB:ShoppingWatchPhrase(text)
    if not own.watchOffered() then return nil, "adapter_disabled" end
    local verdict, listed = ask("WatchPhraseVerdict", text)
    local key, code, sentence = listed, verdict, nil
    if verdict == nil then key, code, sentence = BBB:ShoppingLocalWatchPhrase(text) end
    if key == nil then
        own.watchSay(sentence or ask("WatchRefusalText", code) or code, "error")
        BBB:ShoppingRefresh()
        return nil, code
    end
    own.watchSay(nil)
    if verdict == nil then own.focusCapFor = key end
    BBB:ShoppingSelect(key)
    return key
end

-- Enter saved a price Watch can now work with, so the selection is let go and Watch's readiness is
-- back in the pane.
function own.watchCapEntered(key)
    if key == nil or key ~= selected or not own.isWatchUid(key) then return end
    local state = ask("WatchState")
    if type(state) == "table" and state.running == true then return end
    if own.capDraftKey == key or own.draftPending(key) then return end
    if ask("WatchLineVerdict", key) ~= nil then return end
    own.watchSay(nil)
    BBB:ShoppingSelect(nil)
end

-- Watch's searches replace the page a Shopping reading addresses, so those readings go. The
-- selection stays.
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

-- A listing Watch found stands its dwell again from the paint that shows it, once the tab is back
-- on screen.
function own.watchShownAgain()
    if type(snapshot) == "table" and snapshot.watch == true
        and type(snapshot.watchDwell) == "table" then
        snapshot.watchDwell.at = nil
    end
    own.watchLetShoppingReadingGo()
end

-- Locked while Watch runs, so no draft can start under a listing. Written only on a change.
function own.lockWatchEditor(detail, task)
    if detail._kind ~= "watch" then return end
    local fixed = own.watchFixed(task.taskUid)
    if detail._watchLocked == fixed then return end
    detail._watchLocked = fixed
    local editRow = detail.editRow
    call(editRow.qty, "SetLocked", fixed, "SHOP_WATCH_MARK_FIXED", "Stop Watch to change its list.")
    call(editRow.cap, "SetLocked", fixed)
end

-- Clears the dwell of Watch's listing, so it runs again over the line's next reading.
function own.watchCarry(uid)
    local hit = own.watchHit
    if type(hit) ~= "table" or hit.taskUid ~= uid or type(hit.dwell) ~= "table" then
        return nil
    end
    hit.dwell.at = nil
    return hit.dwell
end

-- A listing never outlives its reading. Each paint notes whether Buy next stands over it or a
-- search is on its way, and once neither does it is let go, with the line still selected.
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
        -- Watch has not taken the listing yet (its first paint), so `ShoppingWatchHit` answers
        -- false.
        own.watchHit = nil
        scheduleRefresh()
    end
end

-- Over a reading Watch found, how many units a commodity's first press would ask for, from a
-- read-only run of the lane's checks. nil anywhere else.
function own.watchFill(task, ctx)
    if not own.watchOffered() or type(snapshot) ~= "table" or snapshot.watch ~= true
        or snapshot.taskUid ~= task.taskUid or type(ctx) ~= "table"
        or type(ctx.request) ~= "table" then
        return nil
    end
    local request = {}
    for key, value in pairs(ctx.request) do request[key] = value end
    -- Only the quantity is asked, so a price an earlier press left on the request is not checked.
    request.readOnly, request.held = true, nil
    local prepared = ask("AHBuyRevalidate", request)
    return type(prepared) == "table" and tonumber(prepared.quantity) or nil
end

-- Seconds left of the dwell. Must reckon as the click does in UI/Confirm.lua.
function own.watchDwellLeft(ctx)
    local dwell = type(ctx) == "table" and ctx.watchDwell or nil
    local now = frameNow()
    if type(dwell) ~= "table" or now == nil then return 0 end
    local since = math.max(tonumber(dwell.at) or -math.huge, tonumber(ctx.shownAt) or -math.huge)
    if since == -math.huge then return 0 end
    return math.max(0, since + (tonumber(dwell.seconds) or 1) - now)
end

-- The dwell starts when Buy next is first armed over the listing.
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
-- Status, and one figure: what everything still on the list costs at its max prices.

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

-- Spelt as the list's own max prices are, with coins at this line's small size.
function TEXT.watchSpend(copper)
    local text = moneyText(copper)
    if text ~= nil and type(UI.CompactMoney) == "function" then
        local theme, size = UI.Theme, nil
        if type(theme) == "table" and type(theme.fontSize) == "function" then
            local ok, answer = pcall(theme.fontSize, "small")
            size = ok and tonumber(answer) or nil
        end
        text = UI.CompactMoney(text, size) or text
    end
    return BBB.FormatLabel("SHOP_WATCH_SPEND", "Max spend: %s", text or "")
end

function TEXT.watchSpendHint()
    return label("SHOP_WATCH_SPEND_HINT",
        "What it costs to buy everything still on this list at its max price.")
end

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

-- The greyed press's hover. Each must agree with the sentence `WatchRefusalText` in AHWatch.lua
-- gives for the same word.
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
    phrase = { "SHOP_WATCH_PHRASE_SEARCH", TEXT.phraseSearch },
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
    -- Listed here because a word with no entry reads as switched off in the addon.
    generation_unknown = { "AHC_NOT_READY_GENERATION",
        "this addon does not recognise this auction house" },
    unsupported_client = { "AHC_NOT_READY_UNSUPPORTED",
        "this version of WoW does not let an addon act at the auction house" },
    client_error = { "AH_SEARCH_CLIENT_ERROR",
        "the game answered with numbers this addon cannot compare exactly" },
}

-- `word` may also be a draft's own block, a key and its sentence. nil offers the press again.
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

function own.watchSaying(name, word, detail)
    return function()
        local text = ask(name, word, detail)
        return type(text) == "string" and text or ""
    end
end

-- Start saves the drafts first, so a figure it would have to drop holds the press with that
-- figure's own reason.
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

function own.watchStartRefusal()
    local preview = ask("WatchPreview")
    local refusal = type(preview) == "table" and preview.refusal or nil
    if refusal == "none_marked" and (tonumber(preview.listed) or 0) > 0 then
        return "none_watchable"
    end
    return refusal
end

-- nil where Watch has nothing to say. Start and Stop are one press in the tab's header, not here.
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
        -- The player stopped it, so no reason is given.
        if reason ~= "player" then
            model.becauseResolver = own.watchSaying("WatchStopText", reason)
        end
        model.nextResolver = said
        if state.barred then
            -- Nothing starts it again before a /reload.
            model.variant = "refused"
            model.nextResolver = own.watchSaying("WatchRefusalText", "barred")
        end
        return model
    end
    if deals then
        if refusal == "none_ticked" then return { becauseResolver = said } end
        return { titleResolver = TEXT.dealsReadyTitle, becauseResolver = said }
    end
    local lines = tonumber(preview.lines) or 0
    local spend = tonumber(preview.spendCopper)
    model.titleResolver = function() return TEXT.watchReadyTitle(lines) end
    model.becauseResolver = said
    if lines == 0 then
        -- Items are listed, but each is refused for a reason its own editor gives.
        model.titleResolver, model.becauseResolver = nil, TEXT.watchNoneWatchable
        model.nextResolver = said
    end
    -- With an item that has no max price there is no total to state.
    if lines > 0 and spend ~= nil and (tonumber(preview.openLines) or 0) == 0 then
        model.nextResolver = function() return TEXT.watchSpend(spend) end
        model.spendSaid = true
    end
    return model
end

function own.paintWatchIdle(detail)
    local model = own.watchModel()
    setShown(detail.watchSpendHover, type(model) == "table" and model.spendSaid == true)
    if model == nil then return false end
    call(detail.state, "Set", model.variant or "empty", model)
    setShown(detail.state, true)
    return true
end

-- Not this one, offered only until the purchase has started.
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

-- Once the purchase is on its way, the listing is no longer the player's to let go.
function own.watchBuying(detail, uid)
    local phase = call(call(detail.bar, "Primary"), "Phase")
    return phase == "pending" or phase == "blizzard_confirm"
        or (watch ~= nil and watch.taskUid == uid)
end

-- "far" where the listing is far under the market value held (`AHW_FAR_BELOW_DIVISOR`), "no_market"
-- where none is held (a min buyout is not one), else nil. Only words reach the pane, never the held
-- figure.
function own.farBelow(task, row)
    if type(task) ~= "table" or type(row) ~= "table" or (task.deal and task.phrase == nil) then return nil end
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

-- Kept with the reading after Watch stops.
function own.paintWatchWords(detail, task, row)
    if not own.watchOffered() or type(snapshot) ~= "table" or snapshot.watch ~= true
        or snapshot.taskUid ~= task.taskUid then
        return
    end
    -- The editor may already say that no price is held.
    local verdict = own.farBelow(task, row)
    if verdict == "no_market" and shownFlag(detail.noMarket) then return end
    local words = (verdict == "far" and TEXT.watchFarBelow)
        or (task.phrase ~= nil and function() return TEXT.phraseFound(task.phrase) end)
        or (verdict == "no_market" and TEXT.watchNoMarket) or nil
    if words == nil then return end
    detail.outcome:SetResolver(words)
    setShown(detail.outcome, true)
end

-- A gear line that names no variant, or one this addon does not know, cannot be found by searching
-- its item, so it gets its own reason.
function own.watchLineUnsearchable(detail, task)
    if detail._kind ~= "watch" or not own.watchOffered() or task.deal then return nil end
    -- A phrase is looked for by Watch alone.
    if task.phrase ~= nil then return own.WATCH_REASONS.phrase end
    local verdict = ask("WatchLineVerdict", task.taskUid)
    if verdict == "needs_version" or verdict == "version_unknown" then
        return own.WATCH_REASONS[verdict]
    end
    return nil
end

-- While Watch runs, why the line left the session; before a Start, why Watch would not take it. An
-- item bought in full is the bar's to say.
function own.paintWatchLine(detail, task)
    local row = detail.watchLineRow
    if row == nil or row.hint == nil or not own.watchOffered() then return end
    local key = task.taskUid
    local state = ask("WatchState")
    local said = nil
    if type(state) == "table" and state.running == true then
        local word, refused, why = ask("WatchLineStatus", key)
        if word == "changed" or word == "unconfirmed" or word == "pane" then
            said = own.watchSaying("WatchRefusalText", word)
        elseif word == "blocked" then
            -- The lane's refusal is a clause; standing alone here it is made a sentence. ASCII
            -- only, so other letters are left as they are.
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

-- New prices or a stored scan: the kept prices are read again. It repaints and searches nothing.
-- `own.hearPrices` registers late, because the scan's notice is in a file loaded after this one.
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

-- What was refused for the fight alone, a search or a run, is refused no longer.
function own.fightOver()
    if own.runRefusal ~= nil and own.runRefusal.reason == "combat" then own.runRefusal = nil end
    if type(snapshot) == "table" and snapshot.refusal == "combat" then dropSnapshot() end
end

function own.feedShows(itemId)
    for _, feed in ipairs(own.feeds) do
        for _, offer in ipairs(feed.offers) do
            if offer.itemId == itemId then return true end
        end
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
        if event == "PLAYER_ENTERING_WORLD" then
            own.worldAt = frameNow()
            return
        end
        if event == "GET_ITEM_INFO_RECEIVED" then
            -- The first of these after the last mount went lets go of the event. The mounts repaint
            -- when they show.
            if not anyViewVisible() then
                own.syncItemInfo(false)
                return
            end
            local id = tonumber(first)
            if own.nameHeard ~= nil then own.nameHeard(id) end
            if id == nil or provider.itemSet[id] or own.feedShows(id)
                or (own.watchProvider ~= nil and own.watchProvider.itemSet[id]) then
                scheduleRefresh()
            end
            return
        end
        if event == "BAG_UPDATE_DELAYED" then
            -- Heard as item names are: what is held moved, by goods that came in or a craft made.
            if not anyViewVisible() then
                own.syncItemInfo(false)
                return
            end
            own.writtenMoved()
            scheduleRefresh()
            return
        end
        if event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
            if event == "PLAYER_REGEN_ENABLED" then own.fightOver() end
            -- On the next frame, when the client's lockdown is as the event says.
            if anyViewVisible() then scheduleRefresh() end
            return
        end
        if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
            own.gateSent()
            return
        end
        if event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY"
            or event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
            -- The gate reopened, or let a message go: a press it held is drawn again.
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
            -- An item id refused while the house was shut is asked again on the next frame: the
            -- house reads as open only after every handler of this event has run.
            visitEpoch = visitEpoch + 1
            own.runRefusal = nil
            own.hearPrices()
            own.openPurse = playerMoney()
            -- What the last visit left over is not this visit's.
            notice, own.leftSaid, own.walkRead, own.sighted = nil, nil, nil, false
            for _, feed in ipairs(own.feeds) do feed.sighted = false end
            if anyViewVisible() then scheduleRefresh() end
            return
        end
        if event == "AUCTION_HOUSE_CLOSED" then
            visitEpoch = visitEpoch + 1
            own.housesClosed = own.housesClosed + 1
            own.runRefusal = nil
            own.unheldYes, own.fillYes = nil, nil
            -- The Watch tab's last message was about this visit.
            own.watchSay(nil)
            -- The game's refusal of Buy next was for this visit; the next one offers the try press
            -- again.
            if type(UI.ForgetMechanismRefusal) == "function" then
                UI.ForgetMechanismRefusal("buy")
            end
            -- The dock's held height belongs to the visit.
            for _, view in ipairs(views) do
                view.compactLatch, view.compactDeclared = nil, nil
            end
            -- The reading, and any stop drawn over it, end with the visit.
            dropSnapshot()
            abandonReviews(nil)
            if own.updatedClient() then own.releaseStanding(nil) end
            notice = nil
            searchingUid = nil
            own.handOn, own.heldReading, own.walkRead = nil, nil, nil
            own.lap, own.lostUid, own.lostQueued = nil, nil, nil
            own.readings, own.displaced, own.wholeLost, own.passed = {}, {}, {}, {}
            own.leftAlone, own.looked, own.wentRound = {}, nil, nil
            for _, feed in ipairs(own.feeds) do feed:closed() end
            -- This is what ends the run on every edition of the game. What it read was the visit's.
            if run ~= nil and run.running == true then
                run.running = false
                pcall(BBB.AHCancel, BBB, nil, "ah_closed")
            end
            run = nil
            dropRunCache()
        end
        pcall(BBB.ShoppingRefresh, BBB)
    end)
    for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
        "ITEM_PURCHASED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
        "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
        "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
        "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    listener = frame
    return frame
end

-- GET_ITEM_INFO_RECEIVED, the client's busiest item event, is heard only while a mount
-- is on screen: registered by the refresh that paints one, let go on the first event
-- after the last one went (the mounts are marked dirty, so each repaints on its show). On Retail and
-- WoW Forever the bags are heard the same way.
function own.syncItemInfo(wanted)
    local frame = listener
    if frame == nil or own.itemInfoHeard == wanted then return end
    local method = wanted and frame.RegisterEvent or frame.UnregisterEvent
    if type(method) ~= "function" then return end
    if pcall(method, frame, "GET_ITEM_INFO_RECEIVED") then own.itemInfoHeard = wanted end
    if own.updatedClient() then pcall(method, frame, "BAG_UPDATE_DELAYED") end
    if wanted then
        own.hearNeeds()
    else
        for _, view in ipairs(views) do view.dirty = true end
    end
end

-- What is needed moved, and with it what a press of ours wrote and what a craft stops paying at: heard from
-- the first mount on screen on, since Needs.lua loads after this file, and asked for once, since it tells
-- of nothing nobody asked for.
function own.hearNeeds()
    if own.needsHeard or not own.updatedClient() then return end
    own.needsHeard = ask("NeedsWatch", function()
        if own.dropYards ~= nil then own.dropYards() end
        own.writtenMoved()
        if anyViewVisible() then scheduleRefresh() end
    end) == true
    ask("NeedSerial")
end

ensureListener()

-- The `/bbb verify` row for the `shopping` surface; purchases run through the `buy` family instead.
-- pcall, because the registry raises on a second registration.
if type(BBB.RegisterReadOnlySurface) == "function" then
    pcall(BBB.RegisterReadOnlySurface, BBB, "shopping")
end

-- The stock line says what is coming in the mail.
if type(BBB.BoughtWatch) == "function" then
    pcall(BBB.BoughtWatch, BBB, function()
        own.writtenMoved()
        if anyViewVisible() then scheduleRefresh() end
    end)
end

-- The Settings page has the same switches, so a change on either page repaints the other.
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
-- That file loads right after this one and takes the table off `BBB`. Only names fixed by the end
-- of this load go in it, never session state, so a function that reads or writes the state lives in
-- this file.
BBB._shoppingShared = {
    LAYOUT = LAYOUT, TEXT = TEXT, COLS = COLS, DIFF = DIFF, ACK = ACK,
    call = call, ask = ask, themeSpace = themeSpace,
    setResolver = setResolver, clearLabel = clearLabel, clearBlock = clearBlock,
    setShown = setShown, shownFlag = shownFlag,
    own = own, views = views, provider = provider, refillProvider = refillProvider,
    bindItem = bindItem, isLocal = isLocal, taskByUid = taskByUid,
    notePlanSequence = notePlanSequence, ackPromptLive = ackPromptLive,
    viewIsVisible = viewIsVisible, mountBuyConfirm = mountBuyConfirm,
    setBandRows = setBandRows, unitOf = unitOf,
    releaseBuy = releaseBuy, setSecondary = setSecondary, stopFor = stopFor,
    paintView = paintView, paintTitle = paintTitle, mirrorSelection = mirrorSelection,
    bindLatePainters = bindLatePainters,
    bindFrames = function(frames)
        fitPress, lineRow, fitColumns = frames.fitPress, frames.lineRow, frames.fitColumns
        fillBand, clearDetail = frames.fillBand, frames.clearDetail
        paintStopOn = frames.paintStopOn
    end,
}
