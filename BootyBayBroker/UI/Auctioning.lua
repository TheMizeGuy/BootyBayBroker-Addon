-- The Auctioning section: the player's own listings (pane 1, from `AHCancel.lua`) over the items in
-- their bags to post (pane 2, from `AHPost.lua`, called the lane below). Nothing here posts without
-- the player's press.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Call it when a text is needed, never at load: the locale table does not exist yet.
local label = BBB.LocaleLabel

local SECTION_ID = "auctioning"

-- ── Named quantities ────────────────────────────────────────────────────────

-- Pane 1 at its tallest: its header and six rows. It gives rows back when the section is short
-- (`myRows`), because the player works in pane 2.
UI.AUCTIONING_MY_HEIGHT = 142

-- Pane 2 before the section's height is known: its header and four rows.
UI.AUCTIONING_QUEUE_HEIGHT = 102

-- The focused row's editor and detail line, and the action bar's two rows, each with a small gap
-- above.
UI.AUCTIONING_CONFIRM_HEIGHT = 104

UI.AUCTIONING_DETAIL_HEIGHT = 20

-- Centres the detail line's first line in its band, level with the deposit beside it.
UI.AUCTIONING_DETAIL_NOTE_INSET = 3

UI.AUCTIONING_EDITOR_LINE = 24

-- Used where the dock has not set `UI.DOCK_COMPACT_CONTENT_WIDTH`.
UI.AUCTIONING_COMPACT_WIDTH = 356

-- Every state pane 2 can be in. Each but `ready` needs its sentence in `STATE_TEXT`, or the panel
-- stays blank.
UI.AUCTIONING_STATES = {
    "ah_closed", "bags_empty", "wrong_scope", "adapter_disabled", "adapter_unsupported",
    "in_combat", "sweep_in_flight", "waiting_coordinator", "budget_spent",
    "throttled", "building", "choose", "ready", "armed_stale", "diff", "blocked",
}

-- The two states with no rows, whose sentence stands in the empty list. Every other state shows the
-- list and says its sentence on the bar.
local ROWLESS_STATES = { bags_empty = true, wrong_scope = true }

-- No press is armed in these, whatever row is focused.
local DISARMED_STATES = {
    ah_closed = true, adapter_disabled = true, adapter_unsupported = true,
    in_combat = true,
}

-- ── Client and shell reads, each feature-detected and pcall'd ───────────────

local Surface = UI.Surface
local call, ask = Surface.call, Surface.ask
local themeRow, themeSpace = Surface.themeRow, Surface.themeSpace

local function widthOf(region)
    if type(region) ~= "table" or type(region.GetWidth) ~= "function" then return 0 end
    local ok, w = pcall(region.GetWidth, region)
    return (ok and type(w) == "number") and w or 0
end

-- `GetTime` first: `Confirm.lua` compares these stamps with `GetTime`, and `GetTimePreciseSec`
-- counts from another start.
local function frameNow()
    local get = _G.GetTime
    if type(get) == "function" then
        local ok, value = pcall(get)
        if ok and type(value) == "number" then return value end
    end
    local precise = _G.GetTimePreciseSec
    if type(precise) == "function" then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    return nil
end

-- ── The sentences ───────────────────────────────────────────────────────────
--
-- Each is a function, because the locale table does not exist at load. The key and its English text
-- stay literals in the call: `test_locales.lua` reads them from the source.

local TEXT = {}

-- The window's title for the section. The dock's tab already says it.
function TEXT.section()
    return label("UI_NAV_AUCTIONING", "Auctioning")
end

-- Not taken from `UI.StateModel`, which answers for a section shown in the dock that the list is
-- open beside the auction house.
function TEXT.emptyTitle()
    return label("UI_SECTION_EMPTY_TITLE_AUCTIONING", "Nothing to post")
end

function TEXT.myAuctions()
    return label("AUC_PANE_MY_AUCTIONS", "My auctions")
end

function TEXT.postQueue()
    return label("AUC_PANE_POST_BAGS", "Post from your bags")
end

-- A row a vendor pays more for: naming the house's cut where the figure shown beside the
-- words is at or over what the vendor pays, which only the cut puts under it. Grey goods the auction
-- house brings a little more for (`more`, AHPost.lua steps.littleMore) say how little, as their
-- tooltip does, in letters: a row's cells strip picture marks (SetUntrusted).
function TEXT.vendorMore(figure, vendor, more)
    figure, vendor = tonumber(figure), tonumber(vendor)
    local little = tonumber(more) and BBB:FormatChatMoney(more)
    if type(little) == "string" then
        return BBB.FormatLabel("TOOLTIP_SELL_VENDOR_LITTLE", "only %s more at auction", little)
    end
    if figure ~= nil and vendor ~= nil and figure >= vendor then
        return label("AUC_SOURCE_VENDOR_MORE_CUT", "a vendor pays more after the cut")
    end
    return label("AUC_SOURCE_VENDOR_MORE", "a vendor pays more")
end

-- What a cell too narrow for those words says: that he pays more, where they name the cut.
function TEXT.vendorShort(words)
    return words == label("AUC_SOURCE_VENDOR_MORE_CUT", "a vendor pays more after the cut")
        and label("AUC_SOURCE_VENDOR_MORE", "a vendor pays more") or nil
end

-- The min price held this figure up: the listing less the undercut fell below it.
function TEXT.floorHeld() return label("AUC_SOURCE_FLOOR_HELD", "held to your min price") end

-- The vendor's price has replaced the player's lower max price. `held` is "cut" for the least price
-- that brings the vendor's price after the house's cut, and "silver" for that price rounded up to
-- whole silver.
function TEXT.vendorCell(held, age)
    if held == "cut" then
        return BBB.FormatLabel("AUC_SOURCE_VENDOR_CUT", "vendor price plus AH cut · %s", age)
    elseif held == "silver" then
        return BBB.FormatLabel("AUC_SOURCE_VENDOR_CUT_SILVER",
            "vendor price plus AH cut, in whole silver · %s", age)
    end
    return BBB.FormatLabel("AUC_SOURCE_VENDOR_PRICE", "vendor price · %s", age)
end
function TEXT.vendorHeld(held)
    if held == "cut" then
        return label("AUC_SOURCE_VENDOR_HELD", "max price raised to vendor price plus AH cut")
    end
    return label("AUC_SOURCE_VENDOR_PRICE_HELD", "held to vendor price")
end

-- The vendor's price has raised the min price, and the figure with it.
function TEXT.vendorRaised(held)
    if held == "silver" then
        return label("AUC_SOURCE_VENDOR_RAISED_SILVER",
            "raised to vendor price plus AH cut, in whole silver")
    end
    return label("AUC_SOURCE_VENDOR_RAISED", "raised to vendor price plus cut")
end

-- The min price here is the vendor's price in whole silver, which the player never set.
function TEXT.belowVendorSilver()
    return label("AUC_SOURCE_BELOW_VENDOR_SILVER", "under the vendor price in whole silver")
end

-- Unfolds and folds the player's own listings above a bag row being edited in the dock.
function TEXT.myShow() return label("AUC_MY_SHOW", "Show") end
function TEXT.myHide() return label("AUC_MY_HIDE", "Hide") end

function TEXT.hideTip()
    return label("AUC_EDIT_HIDE_TIP", "Hides it from this list. Show it again in Settings.")
end

function TEXT.closedTitle()
    return label("AUC_TITLE_CLOSED", "Auction house closed")
end

-- Shown on the legacy house until the game has answered one post press, so that the player need not
-- hover to read it.
function TEXT.tryPostNote()
    return label("AUC_TRY_POST_NOTE", "The addon lists each stack only when you press. If"
        .. " the game blocks it, nothing is posted and you can post in the Auctions tab.")
end

-- A legacy house names a deposit only for the item in its sell slot, and one press fills the slot,
-- posts and empties it. So there is no figure to show before the post.
function TEXT.depositAtStaging()
    return label("AUC_DEPOSIT_AT_STAGING", "deposit charged when it lists; returned if it sells")
end

-- Says what the last post listed while the press already stands on the next one.
function TEXT.listedNamed(name, count, coins)
    return BBB.FormatLabel("AUC_LISTED_NAMED", "listed %s ×%d for %s", name, count, coins)
end

-- For an item whose name the client has not loaded.
function TEXT.itemFallback(itemId)
    return BBB.FormatLabel("AUC_POSTED_ITEM_FALLBACK", "Item %d", itemId)
end

-- No figure here: a number would describe nothing the player owns or the market holds.
function TEXT.priceUnreadable()
    return label("AUC_EDIT_PRICE_UNREADABLE", "Can't read this")
end

-- The letters this client writes coins with, read from the formatter the price box uses.
function TEXT.coinMarks()
    local ok, text = pcall(BBB.FormatMoney, BBB, 10101)
    local g, s, c
    if ok and type(text) == "string" then g, s, c = text:match("^%d+(%S+) %d+(%S+) %d+(%S+)$") end
    return g or label("MONEY_GOLD_SYMBOL", "g"), s or label("MONEY_SILVER_SYMBOL", "s"),
        c or label("MONEY_COPPER_SYMBOL", "c")
end

function TEXT.priceHow()
    local g, s, c = TEXT.coinMarks()
    return BBB.FormatLabel("AUC_EDIT_PRICE_HOW",
        "Type the price as whole numbers, each followed by %s, %s or %s.", g, s, c)
end

-- The bar after a press that posted nothing. It stays until the player presses or picks again.
function TEXT.notPostedTitle()
    return label("AUC_TITLE_NOT_POSTED", "Not posted")
end

TEXT.NOT_POSTED = {
    unreadable = function()
        return label("AUC_NOT_POSTED_UNREADABLE",
            "The price in the box could not be read. Fix it, or empty the box to use the"
            .. " suggested price.")
    end,
    stale = function()
        return label("AUC_NOT_POSTED_RECHECKED",
            "The price was checked again. Press Post to post at it.")
    end,
    typed = function()
        return label("AUC_NOT_POSTED_TYPED",
            "Your price is set now. Press Post to post at it.")
    end,
    -- The press took a stack, a stack count or a duration the player typed, not a price.
    changed = function()
        return label("AUC_NOT_POSTED_CHANGED",
            "Your change is set now. Press Post to post with it.")
    end,
    -- The task list changed this row's task under the click, so the row is drawn from the new task
    -- first.
    plan = function()
        return label("AUC_NOT_POSTED_PLAN",
            "Your task list changed this task. Check what it shows now, then press Post.")
    end,
    -- The auction house was still answering another message (`BBB:AHPostGateOpen`).
    busy = function()
        return label("AUC_NOT_POSTED_BUSY",
            "The auction house was answering another request. Press Post to post now.")
    end,
    -- Used only where the lane gives no sentence of its own.
    refused = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end,
}

-- Over a press armed on a price the player chose below their own rules.
function TEXT.typedLowTitle()
    return label("AUC_TITLE_TYPED_LOW", "Low price")
end

function TEXT.typedLow()
    return label("AUC_TYPED_LOW_BAR",
        "Your price is under what your posting rules allow.")
end

-- Where only the vendor's price stands over it (Retail and WoW Forever).
function TEXT.typedLowVendor()
    return label("AUC_TYPED_LOW_VENDOR_BAR",
        "A vendor pays more than your price nets after the cut. Post lists it as typed.")
end

-- The price box holds a typed figure that is not set yet.
function TEXT.priceDraft()
    return label("AUC_PRICE_DRAFT", "press Enter to use the price you typed.")
end

-- The game never confirmed the post (Retail and WoW Forever). A listing found in My auctions or a
-- new visit lets the item go.
function TEXT.unknownWayOut()
    return label("AUC_UNKNOWN_WAY_OUT",
        "if the post is not in My auctions, reopen the auction house to post again")
end

-- The bags hold less than the row still has to post.
function TEXT.shortfallTitle()
    return label("AUC_TITLE_SHORTFALL", "Fewer in your bags")
end

function TEXT.acceptCount(count)
    return BBB.FormatLabel("AUC_ACCEPT_POST_COUNT", "Post %d", count)
end

-- Over a task's price that is under the vendor's or the market value.
function TEXT.acceptLow()
    return label("AUC_ACCEPT_LOW", "Post anyway")
end

function TEXT.searchAgain()
    return label("AUC_DIFF_SEARCH_AGAIN", "Search again")
end

function TEXT.combat()
    return label("AUC_COMBAT_BECAUSE", "Post works again when the fight ends.")
end

local STATE_TEXT = {
    ah_closed = function()
        return label("AUC_STATE_AH_CLOSED", "open the auction house to work this list.")
    end,
    bags_empty = function()
        return label("AUC_STATE_BAGS_EMPTY",
            "Nothing in your bags can be auctioned.")
    end,
    -- Only `/bbb auctioning` says this: the bar stays silent while no row is focused.
    choose = function()
        return label("AUC_STATE_CHOOSE",
            "pick an item to price and post it, or price them all.")
    end,
    wrong_scope = function()
        return label("AUC_STATE_WRONG_SCOPE",
            "These posting tasks belong to another character or realm.")
    end,
    adapter_disabled = function()
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("post"))
            or label("AUC_STATE_ADAPTER_DISABLED", "posting is switched off.")
    end,
    adapter_unsupported = function()
        return label("AUC_STATE_ADAPTER_UNSUPPORTED",
            "The game will not let an addon post for you. Post in the auction house's own"
            .. " window.")
    end,
    in_combat = function()
        return label("AUC_STATE_IN_COMBAT", "not while you are in combat.")
    end,
    sweep_in_flight = function()
        return label("AUC_STATE_SWEEP_RUNNING",
            "A market scan is running; posting waits until it finishes.")
    end,
    waiting_coordinator = function()
        return label("AUC_STATE_PLAYER_RESULTS",
            "waiting: you or another addon is searching.")
    end,
    budget_spent = function()
        return label("AUC_STATE_SEARCH_BUDGET",
            "no searches left this visit; close and reopen the auction house.")
    end,
    throttled = function()
        -- Our own scan of the whole house holds the game's message gate.
        if ask("AHScanHoldsHouse") == true then
            return label("AUC_STATE_SWEEP_RUNNING",
                "A market scan is running; posting waits until it finishes.")
        end
        return label("AUC_STATE_THROTTLED",
            "The auction house is throttling. Waiting for a turn.")
    end,
    building = function()
        return label("AUC_STATE_BUILDING", "pricing the queue.")
    end,
    armed_stale = function()
        return label("AUC_STATE_REPRICE", "re-checking the price.")
    end,
    diff = function()
        return label("AUC_STATE_DIFF", "Something changed. Check the difference.")
    end,
    blocked = function()
        return label("AUC_STATE_ALL_BLOCKED",
            "Nothing here can be posted right now. Each row says why.")
    end,
    -- From here on: lines for the focused row, not states of the section. This one is for a row
    -- nothing prices.
    needs_price = function()
        return label("AUC_STATE_NEEDS_PRICE", "type a price or pick one.")
    end,
    -- The lowest listing stands over the max price.
    asks = function()
        return label("AUC_STATE_ASKS", "type a price or pick one.")
    end,
    -- Nothing was read, so there is no price to offer.
    needs_price_typed = function()
        return label("AUC_STATE_NEEDS_PRICE_TYPED", "type a price above.")
    end,
    -- The listing is under the player's min price.
    below_floor = function()
        return label("AUC_STATE_BELOW_FLOOR",
            "use your min price or type a price to post anyway.")
    end,
    -- The same on Retail and WoW Forever, naming the press that opens the rules.
    below_floor_rules = function()
        return label("AUC_STATE_BELOW_FLOOR_RULES",
            "use your min price from Posting rules, or type a price to post anyway.")
    end,
    -- The min price is the vendor's, so no price is offered.
    vendor_more = function()
        return label("AUC_STATE_VENDOR_MORE", "type a price to post anyway.")
    end,
    -- Whole silver put the min price over the max price, so no price the rules allow is left.
    over_max = function()
        return label("AUC_STATE_OVER_MAX", "use your min price or type a price.")
    end,
    -- The min price is the vendor's price after the cut in whole silver. "Use min price" takes it
    -- as the player's own.
    vendor_min = function()
        return label("UI_GUIDED_AUC_VENDOR_MIN",
            "use the min price, set by the vendor price, or type a price.")
    end,
}

function UI.AuctioningStateLabel(token)
    local entry = type(token) == "string" and STATE_TEXT[token] or nil
    if not entry then return nil end
    return entry()
end

local MY_STATE_TEXT = {
    ah_closed = function()
        return label("AUC_MY_AH_CLOSED",
            "Open the auction house to see your own listings.")
    end,
    reading = function()
        return label("AUC_STATE_READING", "Reading your auctions.")
    end,
    unanswered = function() return UI.TimedOutText() end,
}

-- Pane 1's status words. Only the glyph takes the tone's colour; the word keeps the row's.
local OWN_STATUS_BADGE = {
    undercut = { "warn", function() return label("AUC_OWNED_UNDERCUT", "Undercut") end },
    lowest = { "ok", function() return label("AUC_OWNED_LOWEST", "Lowest") end },
    expiring = { "warn", function() return label("AUC_OWNED_EXPIRING", "Expiring") end },
    -- The same word and tone as in `UI/CancelScan.lua`.
    near = { "muted", function() return label("AUC_VERDICT_CLOSE", "Near lowest") end },
    unknown = { "muted", function() return label("AUC_OWNED_UNKNOWN", "Unchecked") end },
    -- No held price describes exactly this item or version.
    unpriced = { "muted", function() return label("AUC_OWNED_NO_PRICE", "No price") end },
    -- Undercut only by a price under what a vendor pays, or the player chose to leave it up.
    left = { "muted", function() return label("AUC_CANCEL_SKIPPED", "Left alone") end },
    -- Undercut, but it has a bid (`surface.leftOut`).
    bid = { "muted", function() return label("AUC_VERDICT_HAS_BID", "Has a bid") end },
    sold = { "ok", function() return label("AUC_OWNED_SOLD", "Sold") end },
}

-- Pane 2's state words: tone, word, and the kit status whose mark the word wears where it has one.
local ROW_BADGE = {
    ready = { "ok", function() return label("AUC_ROW_READY", "Ready") end, "ready" },
    armed_stale = { "info", function() return label("AUC_ROW_REPRICE", "Re-checking") end },
    deferred = { "muted", function() return label("AUC_ROW_QUEUED", "Queued") end, "queued" },
    -- A task-list row skipped under its task's min price waits on the market and on
    -- nothing the player can type: the vocabulary's quiet "skipped", as are pieces a typed
    -- count keeps back. A BAG row skipped under a min price needs the player (that price, or
    -- one of their own), and says so in the word that means it (rowBadgeKey): "needs price", in warn.
    skipped = { "muted", function() return label("AUC_ROW_SKIPPED", "Skipped") end, "skipped" },
    blocked = { "warn", function() return label("AUC_ROW_BLOCKED", "Blocked") end, "blocked" },
    -- Posting is switched off for this release; nothing is wrong with the row.
    paused = { "muted", function() return label("AUC_ROW_PAUSED", "Paused") end },
    -- Its search is out.
    checking = { "info", function() return label("AUC_ROW_CHECKING", "Checking") end },
    -- No price, and no run of searches will reach it. Keep the word no wider than "Re-checking", or
    -- the item names lose room.
    unpriced = { "info", function() return label("AUC_ROW_NOT_SEARCHED", "Unsearched") end },
    -- Away from the auction house: a held price prices the row.
    priced = { "muted", function() return label("AUC_ROW_PRICED", "Priced") end, "done" },
    -- At the auction house: a held price prices the row, but nothing searches it until the player
    -- picks it or prices all items.
    pick = { "info", function() return label("AUC_ROW_PRICE_IT", "Price it") end },
    needs_price = { "warn", function() return label("AUC_ROW_NEEDS_PRICE", "Needs price") end },
    -- Undercutting would post under what a vendor pays. Nothing is asked of the player.
    vendor = { "muted", function() return label("AUC_ROW_VENDOR", "Vendor it") end, "skipped" },
    -- The same where its materials bring most, in the tooltip's words: WoW Forever, for a character
    -- who can break it down.
    disenchant = { "muted", function() return label("TOOLTIP_SELL_DISENCHANT", "Disenchant it") end,
        "skipped" },
    -- A row that has listed all its task asked for, or all the player typed, at this visit: the
    -- word a settled post says, since that is what every one of its posts did.
    done = { "ok", function() return label("AH_POST_OUTCOME_CONFIRMED", "Listed") end },
}

function UI.AuctioningRowWord(state)
    local entry = type(state) == "string" and ROW_BADGE[state] or nil
    if not entry then return nil end
    return entry[2]()
end

-- The badge of a bag row a vendor pays more for than posting it brings (AHPost.lua steps.vendorOver
-- and steps.vendorsOwn): his, or where it is better kept from him (steps.betterKept).
function TEXT.vendorKey(model)
    if model.betterKept == "disenchant" then return "disenchant" end
    return model.betterKept and "skipped" or "vendor"
end

-- The badge a row wears: its own state, or one of the two waiting words where the
-- row says more than "queued". A bag row skipped under the player's min price wears
-- "needs price": its way past is the player's own figure (the editor offers the min
-- price beside a typed one), which the warn tone asks for and "skipped" does not say.
-- Where that min price is the vendor's the row says where it is worth more instead
-- (TEXT.vendorKey). `away`: the list is a preview away from the house.
-- `spent`: the visit's search budget reads 0 left, which it never does where none binds.
-- `resting`: the word a row wears but for a read of its own that is out.
local function rowBadgeKey(model, postingOff, running, away, spent, resting)
    -- The game never confirmed this row's post, so it cannot post until its listing turns up or the
    -- house closes.
    if model.source == "local" and type(UI.IsUnknownLatched) == "function"
        and UI.IsUnknownLatched(model.taskUid) and ask("AHPostRetailOrForever") == true then
        return "blocked"
    end
    -- A row the page picked by itself keeps "Ready" while it is read again, because the player did
    -- nothing to change it.
    if model.pricing and not resting and not (model.state == "ready" and model.ownPick) then
        return "checking"
    end
    -- A task row away from the auction house waits for the visit, as a bag row does.
    if model.state == "blocked" and model.reason == "house_closed" then return "unpriced" end
    -- The held price is already under the min price, so the row says what its search would.
    if model.state == "deferred" and type(model.held) == "table" then
        if postingOff then return postingOff == "paused" and "paused" or "blocked" end
        return tonumber(model.held.vendorCopper) ~= nil and TEXT.vendorKey(model) or "needs_price"
    end
    -- "paused" means that the website switched posting off for this release.
    local off = postingOff == "paused" and "paused" or "blocked"
    -- "Queued" only while a run of searches can still reach the row. Otherwise a row with a figure
    -- is "Priced" away from the house and "Price it" at it, and a row without one is "Unsearched".
    -- On the Classic clients a spent search budget also leaves it "Unsearched".
    local why = model.reason
    if model.state == "deferred" and not running
        and (why == "not_priced" or why == "budget_spent" or why == "scan_running") then
        local live = type(model.live) == "table" and model.live or nil
        local estimate = type(model.estimate) == "table" and model.estimate or nil
        local unit = (live ~= nil and live.unitCopper) or (estimate ~= nil and estimate.unitCopper)
        if (tonumber(unit) or 0) > 0 then
            if away then return "priced" end
            if ask("AHPostRetailOrForever") ~= true and (spent or why == "budget_spent") then
                return "unpriced"
            end
            if why == "not_priced" then return postingOff and off or "pick" end
            return "deferred"
        end
        return "unpriced"
    end
    if model.state == "deferred" and model.reason == "needs_price" then
        -- While posting is off, a price from the player would post nothing, so the row does not ask
        -- for one.
        if postingOff then return off end
        return "needs_price"
    end
    if model.state == "skipped" and model.source == "local" then
        if postingOff then return off end
        local skip = type(model.skip) == "table" and model.skip or nil
        return (skip ~= nil and tonumber(skip.vendorCopper) ~= nil) and TEXT.vendorKey(model) or "needs_price"
    end
    if model.state == "blocked" and model.reason == "adapter_disabled" then return off end
    if model.reason == "kept_back" then return "skipped" end
    if ROW_BADGE[model.state] then return model.state end
    return "deferred"
end

-- Heads that other sections use too come from `UI.ColumnLabel`, so that they read the same
-- everywhere.
local COLUMN_TEXT = {
    item = function() return UI.ColumnLabel("ITEM") end,
    qty = function() return UI.ColumnLabel("QTY") end,
    timeLeft = function() return UI.ColumnLabel("TIME_LEFT") end,
    status = function() return UI.ColumnLabel("STATUS") end,
    state = function() return UI.ColumnLabel("STATE") end,
    unit = function() return label("AUC_COL_UNIT", "Unit") end,
    total = function() return label("AUC_COL_TOTAL", "Total") end,
    deposit = function() return label("AUC_COL_DEPOSIT", "Deposit") end,
    have = function() return label("AUC_COL_HAVE", "In bags") end,
    source = function() return label("AUC_COL_SOURCE", "Price from") end,
    duration = function() return label("AUC_COL_DURATION", "Duration") end,
    sold = function() return UI.ColumnLabel("SOLD") end,
}

function UI.AuctioningColumnLabel(token)
    local entry = type(token) == "string" and COLUMN_TEXT[token] or nil
    if not entry then return nil end
    return entry()
end

-- One function for every paint, so that a repaint allocates nothing.
local function depositLabelText()
    return UI.AuctioningColumnLabel("deposit") or ""
end

-- Where the client's Long band ends: 8 h on Classic Era, 12 h elsewhere.
local function longBandEdgeHours()
    local edgeHours = BBB.AuctionLongBandEdgeHours
    if type(edgeHours) ~= "function" then return 12 end
    local ok, hours = pcall(edgeHours)
    return (ok and tonumber(hours)) or 12
end

-- The words for the client's time-left bands 1 to 4.
local TIME_LEFT_TEXT = {
    function() return label("AUC_TIME_SHORT", "under 30 min") end,
    function() return label("AUC_TIME_MEDIUM", "30 min – 2 h") end,
    function()
        return BBB.FormatLabel("AUC_TIME_LONG", "2 – %d h", longBandEdgeHours())
    end,
    function()
        return BBB.FormatLabel("AUC_TIME_VERY_LONG", "over %d h", longBandEdgeHours())
    end,
}

-- The buttons resolve these keys by themselves; `test_locales.lua` finds only literal `label`
-- calls, so they are repeated here.
local CAPTION = {
    -- Say "all": the press prices every row, not the focused one.
    BUILD = function() return label("AUC_CHECK_PRICES", "Price all items") end,
    CONFIRM_ITEM = function()
        return label("AUC_CONFIRM_CLIENT", "Confirm the post")
    end,
    ACCEPT_DIFF = function()
        return label("AUC_ACCEPT_DIFF", "Post the difference")
    end,
    RESET = function() return label("AUC_EDIT_RESET", "Use suggested") end,
    ACCEPT = function() return label("AUC_EDIT_ACCEPT", "Use this price") end,
    -- Over a row under the min price, the same press takes the min price.
    ACCEPT_FLOOR = function() return label("AUC_EDIT_ACCEPT_FLOOR", "Use min price") end,
}

-- ── The counters ────────────────────────────────────────────────────────────
--
-- Whole sentences, so that translators can reorder them. Only listings that a check or a held price
-- has judged count as undercut; the rest are counted apart. `long` picks "not checked yet", which
-- must match the word the rows show.
TEXT.UNCHECKED_HEAD = {
    plain = function(long, ...)
        if long then
            return BBB.FormatLabel("AUC_STATUS_POSTED_NOT_CHECKED_YET",
                "%d posted · %d not checked yet", ...)
        end
        return BBB.FormatLabel("AUC_STATUS_POSTED_UNCHECKED", "%d posted · %d unchecked", ...)
    end,
    undercut = function(long, ...)
        if long then
            return BBB.FormatLabel("AUC_STATUS_POSTED_UNDERCUT_NOT_CHECKED_YET",
                "%d posted · %d undercut · %d not checked yet", ...)
        end
        return BBB.FormatLabel("AUC_STATUS_POSTED_UNDERCUT_UNCHECKED",
            "%d posted · %d undercut · %d unchecked", ...)
    end,
    lowest = function(long, ...)
        if long then
            return BBB.FormatLabel("AUC_STATUS_POSTED_LOWEST_NOT_CHECKED_YET",
                "%d posted · %d lowest · %d not checked yet", ...)
        end
        return BBB.FormatLabel("AUC_STATUS_POSTED_LOWEST_UNCHECKED",
            "%d posted · %d lowest · %d unchecked", ...)
    end,
    both = function(long, ...)
        if long then
            return BBB.FormatLabel("AUC_STATUS_POSTED_UNDERCUT_LOWEST_NOT_CHECKED_YET",
                "%d posted · %d undercut · %d lowest · %d not checked yet", ...)
        end
        return BBB.FormatLabel("AUC_STATUS_POSTED_UNDERCUT_LOWEST_UNCHECKED",
            "%d posted · %d undercut · %d lowest · %d unchecked", ...)
    end,
}

local function postedText(posted, undercut, unchecked, lowest, unpriced, long)
    lowest, unpriced = lowest or 0, unpriced or 0
    if unpriced > 0 then
        local noPrice = BBB.FormatLabel("AUC_STATUS_NO_PRICE", "%d no price", unpriced)
        local rest
        if unchecked + unpriced < posted then
            rest = postedText(posted, undercut, unchecked, lowest, 0, long)
        elseif unchecked > 0 then
            rest = TEXT.UNCHECKED_HEAD.plain(long, posted, unchecked)
        else
            rest = BBB.FormatLabel("AUC_STATUS_POSTED", "%d posted", posted)
        end
        return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", rest, noPrice)
    end
    if unchecked > 0 and unchecked >= posted then
        return TEXT.UNCHECKED_HEAD.plain(long, posted, unchecked)
    elseif lowest > 0 and unchecked > 0 then
        if undercut == 0 then
            return TEXT.UNCHECKED_HEAD.lowest(long, posted, lowest, unchecked)
        end
        return TEXT.UNCHECKED_HEAD.both(long, posted, undercut, lowest, unchecked)
    elseif lowest > 0 then
        if undercut == 0 then
            return BBB.FormatLabel("AUC_STATUS_POSTED_LOWEST", "%d posted · %d lowest",
                posted, lowest)
        end
        return BBB.FormatLabel("AUC_STATUS_POSTED_UNDERCUT_LOWEST",
            "%d posted · %d undercut · %d lowest", posted, undercut, lowest)
    elseif unchecked > 0 then
        if undercut == 0 then return TEXT.UNCHECKED_HEAD.plain(long, posted, unchecked) end
        return TEXT.UNCHECKED_HEAD.undercut(long, posted, undercut, unchecked)
    elseif undercut == 0 then
        return BBB.FormatLabel("AUC_STATUS_POSTED", "%d posted", posted)
    end
    return BBB.FormatLabel("AUC_STATUS_POSTED_UNDERCUT", "%d posted · %d undercut",
        posted, undercut)
end

-- The counts after ready, unsearched and blocked: the badge word each one counts, and its phrase.
TEXT.QUEUE_COUNTS = {
    { "needs_price", function(n)
        if n == 1 then
            return BBB.FormatLabel("AUC_STATUS_NEEDS_PRICE_ONE", "%d needs price", n)
        end
        return BBB.FormatLabel("AUC_STATUS_NEEDS_PRICE", "%d need price", n)
    end },
    { "vendor", function(n) return BBB.FormatLabel("AUC_STATUS_TO_VENDOR", "%d to vendor", n) end },
    { "disenchant", function(n)
        return BBB.FormatLabel("AUC_STATUS_TO_DISENCHANT", "%d to disenchant", n)
    end },
    { "pick", function(n) return BBB.FormatLabel("AUC_STATUS_TO_PRICE", "%d to price", n) end },
    { "deferred", function(n) return BBB.FormatLabel("AUC_STATUS_QUEUED", "%d queued", n) end },
    { "checking", function(n) return BBB.FormatLabel("AUC_STATUS_CHECKING", "%d checking", n) end },
    { "skipped", function(n) return BBB.FormatLabel("AUC_STATUS_SKIPPED", "%d skipped", n) end },
    { "done", function(n) return BBB.FormatLabel("AUC_STATUS_LISTED", "%d listed", n) end },
    { "paused", function(n) return BBB.FormatLabel("AUC_STATUS_PAUSED", "%d paused", n) end },
}

-- Every row is counted once, so the counts add up to the list.
local function queueText(tally)
    local ready, blocked, unpriced = tally.ready or 0, tally.blocked or 0, tally.unpriced or 0
    local text
    if unpriced > 0 and blocked > 0 then
        text = BBB.FormatLabel("AUC_STATUS_QUEUE_UNSEARCHED_BLOCKED",
            "%d ready · %d unsearched · %d blocked", ready, unpriced, blocked)
    elseif unpriced > 0 then
        text = BBB.FormatLabel("AUC_STATUS_QUEUE_UNSEARCHED", "%d ready · %d unsearched",
            ready, unpriced)
    elseif blocked > 0 then
        text = BBB.FormatLabel("AUC_STATUS_QUEUE", "%d ready · %d blocked", ready, blocked)
    else
        text = BBB.FormatLabel("AUC_STATUS_READY", "%d ready", ready)
    end
    for _, part in ipairs(TEXT.QUEUE_COUNTS) do
        local count = tally[part[1]] or 0
        if count > 0 then text = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", text, part[2](count)) end
    end
    return text
end

local function pricedText(done, total)
    return BBB.FormatLabel("AUC_STATUS_PRICED", "priced %d of %d", done, total)
end

-- A count of one has its own key, so that translators can word it.
local function budgetText(remaining)
    if remaining == 1 then
        return BBB.FormatLabel("AUC_STATUS_BUDGET_LEFT_ONE", "%d search left", remaining)
    end
    return BBB.FormatLabel("AUC_STATUS_BUDGET_LEFT", "%d searches left", remaining)
end

function TEXT.budgetTip()
    return label("AUC_BUDGET_TIP",
        "How many more items the addon may look up on this visit to the auction house,"
        .. " counted across Shopping, Auctioning and Cancel scan. Reopening the auction"
        .. " house starts a new count.")
end

function TEXT.buildTip()
    -- With no searches left the press still reads the bags and the player's auctions again.
    local spent, _, remaining = ask("WorkflowSearchBudget")
    if BBB:AuctioningState() == "budget_spent" or remaining == 0 then
        return label("AUC_CHECK_PRICES_TIP_SPENT",
            "No searches are left on this visit, so this only reads your bags and your"
            .. " auctions again. Close and reopen the auction house to price the list.")
    end
    -- This client has no search budget for the visit.
    if type(spent) == "number" and remaining == nil then
        return BBB.FormatLabel("AUC_CHECK_PRICES_TIP_PLAIN",
            "Checks up to %d of the items not checked in the last few minutes.",
            math.max(0, math.floor(tonumber(BBB.AH_QUEUE_BUILD_MAX_ITEMS) or 40)))
    end
    return label("AUC_CHECK_PRICES_TIP",
        "Looks up every item in this list once, each using one of this visit's searches.")
end

-- In the dock, the budget shows only below this many searches.
UI.AUCTIONING_BUDGET_LOW = 15

local function itemsText(items)
    if items == 1 then return BBB.FormatLabel("AUC_STATUS_ITEMS_ONE", "%d item", items) end
    return BBB.FormatLabel("AUC_STATUS_ITEMS", "%d items", items)
end

local function metaText(first, second)
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", first, second)
end

local function durationText(hours)
    return BBB.FormatLabel("AUC_DURATION_HOURS", "%d h", hours)
end

-- Seconds until an age of `seconds` reads differently, plus one so that a repaint then finds the
-- new words. `two` is for ages written in two units ("3 h 12 m").
local function ageStep(seconds, two)
    local n = math.floor(tonumber(seconds) or 0)
    if n < 0 then n = 0 end
    local rung = 60
    if n >= 86400 then
        rung = two and 3600 or 86400
    elseif n >= 3600 and not two then
        rung = 3600
    end
    return rung - n % rung + 1
end

-- A held price's age in words, and the seconds until they change (nil for never). `bare` drops the
-- word "updated". `wide` gives the widest wording instead, for measuring columns.
local function quoteAge(quote, figure, wide, bare)
    local ok, text = pcall(BBB.PriceAgeText, BBB, quote, figure, true, bare == true)
    if not ok or type(text) ~= "string" or text == "" then
        return label("AUC_SOURCE_AGE_UNKNOWN", "age unknown"), nil
    end
    if wide ~= nil then return wide.quote(quote, figure, text, bare), nil end
    local market = figure == "market"
    local source = market and quote.marketSource or quote.source
    local at = tonumber(market and quote.marketAsOf or quote.asOf)
    if at == nil and source == "delivered" then at = tonumber(quote.fetchedAt) end
    local now = ask("ServerNow")
    if type(now) ~= "number" or at == nil or at > now then return text, 60 end
    return text, ageStep(now - at, source == "continuous")
end

-- A live reading's age and the seconds until it reads differently.
local function ageWords(seconds, wide)
    local n = math.floor(tonumber(seconds) or 0)
    if n < 0 then n = 0 end
    local text = BBB.AgeAgoText(n)
    if type(text) ~= "string" then return label("AUC_SOURCE_AGE_UNKNOWN", "age unknown"), nil end
    if wide ~= nil then return wide.ago, nil end
    return text, ageStep(n, false)
end

-- The same for an instant on the server's clock.
local function sinceWords(at, wide)
    local now = ask("ServerNow")
    at = tonumber(at)
    if type(now) ~= "number" or at == nil or at ~= at or at <= 0 or at > now then
        return label("AUC_SOURCE_AGE_UNKNOWN", "age unknown"), nil
    end
    return ageWords(now - at, wide)
end

-- A task list's price source and its age. Nil for a source the map does not know: a raw token is
-- never shown.
local function sourceLine(name, asOf, wide)
    local ok, text = pcall(BBB.SourceAttributionText, BBB, name, asOf)
    if ok and type(text) == "string" and text ~= "" then
        if wide ~= nil then return wide.source(name, asOf, text) end
        return text
    end
    return nil
end

-- The figure that put a bag row under its min price, for a row the player can still price: "buyout"
-- for a held min buyout, "live" for the lowest listing a search read. Nil on the Classic clients
-- and where a vendor pays more.
local function underFloorFigure(model)
    if type(model) ~= "table" then return nil end
    local figure, kind, from = nil, nil, nil
    if model.state == "deferred" and type(model.held) == "table" then
        if tonumber(model.held.vendorCopper) ~= nil then return nil end
        figure, kind, from = tonumber(model.held.lowestCopper), "buyout", model.held.quote
    elseif model.state == "skipped" and model.reason == BBB.AH_SKIP_REASON_BELOW_MIN
        and model.source == "local" and type(model.skip) == "table" then
        local skip = model.skip
        if tonumber(skip.vendorCopper) ~= nil or tonumber(skip.maxCopper) ~= nil then return nil end
        figure, kind, from = tonumber(skip.lowestCopper), "live", skip
    end
    if figure == nil or figure <= 0 or ask("AHPostRetailOrForever") ~= true then return nil end
    return figure, kind, from
end

-- What a row to be disenchanted (TEXT.vendorKey) was judged by, in place of a vendor's word beside
-- "Disenchant it": the lowest listing its reading found or the min buyout held, at its age; nil for
-- any other row. Then the seconds until the words move (figureSource's `wide`).
function TEXT.brokenDownSource(model, wide)
    if model.betterKept ~= "disenchant" then return nil end
    local skip, held = model.skip, model.held
    if model.state == "skipped" and type(skip) == "table" and tonumber(skip.ageSeconds) ~= nil then
        local age, step = ageWords(skip.ageSeconds, wide)
        if tonumber(skip.lowestCopper) == nil then
            return BBB.FormatLabel("AUC_SOURCE_LIVE_EMPTY", "nobody else is selling it · %s", age), step
        end
        return BBB.FormatLabel("AUC_SOURCE_LIVE", "lowest listing · %s", age), step
    elseif model.state == "deferred" and type(held) == "table" then
        local value = tonumber(held.lowestCopper) == nil
        local age, step = quoteAge(held.quote, value and "market" or nil, wide)
        if value then return BBB.FormatLabel("AUC_SOURCE_MARKET", "market value · %s", age), step end
        return BBB.FormatLabel("AUC_SOURCE_BUYOUT_MATCH", "min buyout · %s", age), step
    end
    return nil
end

-- The figure a row shows and the line naming its source and age: LIVE first, then the
-- ESTIMATE (re-read through the quote at every call), then nothing; a plan's own figure
-- names its legend entry. The second answer is the seconds until the words move
-- (ageStep), or nil; the third the line's SHORTER form (the source with a bare age on
-- Retail and WoW Forever, the estimate's own age sentence elsewhere) for a cell too narrow
-- for the line (queueProvider:bind); the fifth, where a row has one, a shorter form still, and
-- the sixth whether that names the figure's source too ("your scan · 5 m ago").
-- `wide`: every age at its widest (quoteAge).
local function figureSource(model, wide)
    if type(model) ~= "table" then return nil end
    local broken, moves = TEXT.brokenDownSource(model, wide)
    if broken ~= nil then return broken, moves end
    -- No press would post the estimate of a row under its min price, so the line says why instead
    -- of naming it.
    local under, silver, step = false, false, nil
    if model.state == "skipped" and model.reason == BBB.AH_SKIP_REASON_BELOW_MIN then
        local skip = type(model.skip) == "table" and model.skip or nil
        if skip ~= nil and tonumber(skip.ageSeconds) ~= nil then
            step = select(2, ageWords(skip.ageSeconds))
        end
        -- The lane names a max price only where whole silver put the min price over it.
        if skip ~= nil and tonumber(skip.maxCopper) ~= nil then
            return label("AUC_SOURCE_OVER_MAX", "min price over your max"), step
        end
        if skip ~= nil and tonumber(skip.vendorCopper) ~= nil then
            local why = TEXT.vendorMore(skip.lowestCopper, skip.vendorCopper, skip.moreCopper)
            return why, step, TEXT.vendorShort(why)
        end
        under, silver = true, skip ~= nil and skip.vendorSilver and true or false
    elseif model.state == "deferred" and type(model.held) == "table" then
        step = select(2, quoteAge(model.held.quote))
        if tonumber(model.held.vendorCopper) ~= nil then
            local why = TEXT.vendorMore(model.held.lowestCopper or model.held.valueCopper,
                model.held.vendorCopper, model.held.moreCopper)
            return why, step, TEXT.vendorShort(why)
        end
        under, silver = true, model.held.vendorSilver and true or false
    end
    if under then
        local why = silver and TEXT.belowVendorSilver()
            or label("AUC_SOURCE_BELOW_FLOOR", "under your min price")
        -- The row shows the figure that fell under the min price, so the line names its source
        -- before the reason.
        local figure, kind, from = underFloorFigure(model)
        if figure == nil then return why, step end
        local short = why
        if not silver then
            short = kind == "buyout"
                and label("AUC_SOURCE_BUYOUT_UNDER_MIN", "min buyout under your min price")
                or label("AUC_SOURCE_LIVE_UNDER_MIN", "lowest listing under your min price")
        end
        local shortest = short ~= why and why or nil
        if kind == "buyout" then
            return metaText(BBB.FormatLabel("AUC_SOURCE_BUYOUT_MATCH", "min buyout · %s",
                (quoteAge(from, nil, wide))), why), step, short, nil, shortest
        elseif tonumber(from.ageSeconds) ~= nil then
            return metaText(BBB.FormatLabel("AUC_SOURCE_LIVE", "lowest listing · %s",
                (ageWords(from.ageSeconds, wide))), why), step, short, nil, shortest
        end
        return short, step, short, nil, shortest
    end
    local live = type(model.live) == "table" and model.live or nil
    if live ~= nil and live.unitCopper ~= nil then
        if live.basis == "fixed" then
            return label("AUC_SOURCE_FIXED", "your price"), nil
        end
        local age, tick = ageWords(live.ageSeconds, wide)
        if live.basis == "normal" then
            return BBB.FormatLabel("AUC_SOURCE_LIVE_EMPTY",
                "nobody else is selling it · %s", age), tick, nil, age
        elseif (live.basis == "ceiling" or live.basis == "floor") and live.vendorHeld then
            return TEXT.vendorCell(live.vendorHeld, age), tick, nil, age
        elseif live.basis == "ceiling" then
            return BBB.FormatLabel("AUC_SOURCE_CEILING", "your max price · %s", age), tick,
                nil, age
        elseif live.basis == "floor" then
            return metaText(TEXT.floorHeld(), age), tick, nil, age
        end
        if live.own then
            return BBB.FormatLabel("AUC_SOURCE_LIVE_OWN", "your listing · %s", age), tick, nil, age
        end
        return BBB.FormatLabel("AUC_SOURCE_LIVE", "lowest listing · %s", age), tick, nil, age
    end
    local estimate = type(model.estimate) == "table" and model.estimate or nil
    if estimate ~= nil then
        local basis = estimate.basis
        if basis == "fixed" then return label("AUC_SOURCE_FIXED", "your price"), nil end
        if basis == "buyout" or basis == "ceiling" or basis == "market" or basis == "floor" then
            local figure = basis == "market" and "market" or nil
            local age, tick = quoteAge(estimate.quote, figure, wide)
            local function said(when)
                if basis == "buyout" then
                    -- The player's own listing makes no row ready, so the line says that it is
                    -- theirs.
                    if estimate.own then
                        return BBB.FormatLabel("AUC_SOURCE_LIVE_OWN", "your listing · %s", when)
                    end
                    -- The figure is the min buyout less the undercut.
                    if tonumber(estimate.undercutCopper) == 0 then
                        return BBB.FormatLabel("AUC_SOURCE_BUYOUT_MATCH", "min buyout · %s", when)
                    end
                    return BBB.FormatLabel("AUC_SOURCE_BUYOUT", "undercut min buyout · %s", when)
                elseif (basis == "ceiling" or basis == "floor") and estimate.vendorHeld then
                    return TEXT.vendorCell(estimate.vendorHeld, when)
                elseif basis == "ceiling" then
                    return BBB.FormatLabel("AUC_SOURCE_CEILING", "your max price · %s", when)
                elseif basis == "floor" then
                    return metaText(TEXT.floorHeld(), when)
                end
                return BBB.FormatLabel("AUC_SOURCE_MARKET", "market value · %s", when)
            end
            -- The narrow form keeps the source; an age alone would not say what it belongs to. The
            -- Classic lists show the age alone.
            if ask("AHPostRetailOrForever") == true then
                local quote = estimate.quote
                return said(age), tick, said((quoteAge(quote, figure, wide, true))), age, age,
                    figure == nil and (quote.fromScan == true or quote.fromPeer == true)
            end
            return said(age), tick, age
        end
        if basis == "last" then
            local age, tick = sinceWords(estimate.at, wide)
            return BBB.FormatLabel("AUC_SOURCE_LAST", "last posted · %s", age), tick
        end
        if basis == "plan" and model.taskUid ~= nil then
            local name, asOf = BBB:AuctioningSource(model.taskUid)
            local line = type(name) == "string" and sourceLine(name, asOf, wide) or nil
            if line ~= nil then
                -- A time that cannot be read still gets its line, and is read again each minute.
                return line, select(2, sinceWords(asOf)) or 60
            end
        end
        return nil
    end
    if model.state == "deferred" and model.reason == "needs_price" then
        if type(model.asks) == "table" and model.fixedCopper == nil then
            return label("AUC_SOURCE_ASKS", "over your max price"), nil
        end
        return label("AUC_EDIT_PRICE_HINT", "type a price"), nil
    end
    -- Say why there is no figure, or the cell would stay empty.
    if model.state == "deferred" and model.reason == "not_priced" then
        return ask("AHPostDeferText", "not_priced"), nil
    end
    return nil
end

BBB._seams.AuctioningSourceText = function(model)
    return (figureSource(model))
end

-- ── Clearing regions ────────────────────────────────────────────────────────
local BLANK = function() return "" end

local function clearLabel(region)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then
        return false
    end
    return region:SetResolver(BLANK) and true or false
end

local function setResolver(region, fn)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then
        return false
    end
    return region:SetResolver(fn) and true or false
end

local function clearMoney(region)
    if type(region) ~= "table" or type(region.SetCopper) ~= "function" then
        return false
    end
    region:SetCopper(nil)
    return true
end

-- A paint must not write into a box the player is typing in.
local function stepperFocused(stepper)
    local box = type(stepper) == "table" and stepper.box or nil
    if type(box) ~= "table" then return false end
    local ok, focused = pcall(function() return box:HasFocus() end)
    return ok and focused and true or false
end

-- ── Module state ────────────────────────────────────────────────────────────
--
-- One selection for the session, shared by every mount. Nothing here is saved.
local selected = nil
local views = {}

-- Later state and helpers are fields of this table, because the file is close to Lua's limit of 200
-- locals.
local surface = { lastPosted = nil, lastContext = nil, sweepWatch = {}, holdRecords = {} }

-- Coins in a sentence are spelled as the bar spells them.
function surface.coins(copper)
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if not ok or type(text) ~= "string" then return nil end
    if type(UI.CompactMoney) == "function" then
        local theme = UI.Theme
        local fine, face = pcall(function() return theme.font("small") end)
        local size = fine and type(face) == "table" and tonumber(face.size) or nil
        text = UI.CompactMoney(text, size, nil, surface.tightMoney) or text
    end
    return text
end

-- For the row's hover. Nil where the row's words already name the vendor's price, and on the
-- Classic clients.
function surface.underMinCopper(model)
    if type(model) ~= "table" or model.source ~= "local" or ask("AHPostRetailOrForever") ~= true then
        return nil
    end
    local from = nil
    if model.state == "skipped" and model.reason == BBB.AH_SKIP_REASON_BELOW_MIN then
        from = model.skip
    elseif model.state == "deferred" then
        from = model.held
    end
    if type(from) ~= "table" or from.vendorSilver or tonumber(from.vendorCopper) ~= nil
        or tonumber(from.maxCopper) ~= nil then
        return nil
    end
    return tonumber(from.minCopper)
end

-- Whether pane 2's list or bar has fallen back to the compact money form; nil where neither can
-- say.
function surface.paneTight(view)
    local pane, bar = view.queuePane, view.bar
    local list = type(pane) == "table" and pane.list or nil
    if type(UI.PaneMoneyTight) == "function" then
        local ok, tight = pcall(UI.PaneMoneyTight, list, bar)
        if ok and type(tight) == "boolean" then return tight end
    end
    if type(bar) == "table" and type(bar.MoneyTight) == "function" then
        local ok, tight = pcall(bar.MoneyTight, bar)
        if ok and type(tight) == "boolean" then return tight end
    end
    return nil
end

-- One pane spells money one way: sentences and single figures follow the form its list and bar
-- draw.
function surface.fitMoney(view)
    local tight = surface.paneTight(view) == true
    local spelled = surface.tightMoney
    surface.tightMoney = tight
    -- A press can write the bar's sentence before this paint, in the old form.
    if spelled ~= tight or view.tightMoney ~= tight then
        local bar = view.bar
        local sentence = type(bar) == "table" and bar.sentence or nil
        if sentence ~= nil and call(sentence, "IsShown") == true then
            call(sentence, "Refresh")
            call(bar, "Layout")
        end
    end
    if view.tightMoney == tight then return false end
    view.tightMoney = tight
    local detail = type(view.detail) == "table" and view.detail or {}
    local editor = type(detail.editor) == "table" and detail.editor or {}
    local rules = type(view.queuePane) == "table" and view.queuePane.rules or nil
    rules = type(rules) == "table" and rules or {}
    for _, region in ipairs({ detail.deposit or false, editor.priceEcho or false,
        rules.undercutEcho or false, rules.silverEcho or false }) do
        if type(region) == "table" and type(region.SetTight) == "function" then
            region:SetTight(tight)
        end
    end
    return true
end

-- Presses in the window are as tall as the action bar's, in the dock as tall as its tabs.
function surface.pressHeight(kind)
    if kind == "window" then return themeRow("bar", 24) end
    return themeRow("header", 22)
end

function surface.editorLine(view)
    if type(view) == "table" and view.kind == "window" and view.mode == nil then
        return themeRow("bar", 24) + themeSpace("sm", 4)
    end
    return UI.AUCTIONING_EDITOR_LINE
end

-- The game's sell frame rounds the deposit up to whole silver
-- (`AuctionHouseSellFrameMixin:UpdateDeposit`). For display only: the funds check and the ledger
-- use the client's figure.
function surface.shownDeposit(copper)
    copper = tonumber(copper)
    if copper == nil then return nil end
    local grain = tonumber((ask("AHPostPriceGrain"))) or 1
    if grain > 1 then copper = math.ceil(copper / grain) * grain end
    return copper
end

-- Rows whose press has ended, by task. The lane has used up their permission to post
-- (`needs_focus`), so no press is armed again until the player focuses the row afresh.
local spent = {}
local lastSettle = nil

-- Why the lane refused the last edit. It stays until the next edit or a move of the focus.
local editNote = nil

-- True while a paint writes the editor's controls, so that their events are not taken for the
-- player's edits.
local painting = false

local releaseEditorFocus

-- Whether the posting rules stand in the list's place.
local rulesOpen = false

-- Whether the player unfolded pane 1 in the dock, where it folds while a bag row is edited.
local myExpanded = false

-- The post a press is waiting for, the unknown outcome its deadline settled too early, and the
-- warnings of refused posts by task.
local postWatch = nil
local reconcile = nil
local warnings = {}

-- The figures the bar shows for a post the client wants confirmed. The second press hands these
-- back, so that the lane confirms only what the player saw.
local shownHeld = nil

-- Set from the open and close events, because neither published answer is right on every client:
-- `BBB:AHVisitOpen()` can believe a Blizzard frame before any visit, and `BBB:IsAuctionHouseOpen()`
-- answers nil where the scanner is not wired.
local visitOpen = false

function surface.visitOpen() return visitOpen end

-- The dock can show this page before the listener below hears of the same opening, and a paint
-- before that would be the last visit's, painted twice. A frame later the page paints by itself, in
-- case the opening is never heard.
function surface.waitsForVisit(view)
    local after = BBB.ClientAfter
    if visitOpen or not surface.hears or view.kind ~= "dock"
        or ask("IsAuctionHouseOpen") ~= true or type(after) ~= "function" then
        return false
    end
    view.dirty = true
    return after(0, function()
        if view.dirty and Surface.viewIsVisible(view) then BBB:AuctioningRefresh() end
    end) == true
end

-- The items on screen, so that item data arriving for any other item causes no repaint.
local displayedItems = {}

-- Listens to the data events only while a visit is open and a mount exists.
local syncDataEvents = nil

-- Repaints when an age on screen would read differently.
local armAgeTick

-- ── The task list's post tasks ──────────────────────────────────────────────
--
-- Filtered by the lane's own scope rule, so the pane shows exactly the rows the queue builds.
local postTasks, notePlanSequence = Surface.planTasks("post")

-- ── The two lane reads ──────────────────────────────────────────────────────

-- A fresh list each call, so a caller may sort it.
local function queueRows()
    local rows = ask("AHPostQueue")
    if type(rows) ~= "table" then return {} end
    for _, model in ipairs(rows) do
        if model.taskUid == surface.ownPick then model.ownPick = true end
    end
    return rows
end

-- Counted by the lane, because every row model prices itself again when read. `unread` keeps a
-- failed read from looking like an empty queue.
local function queueState()
    local out = { rows = 0, ready = 0, deferred = 0, blocked = 0, skipped = 0,
        stale = 0, pricing = 0, throttled = 0, localRows = 0 }
    local state = ask("AHPostQueueState")
    if type(state) ~= "table" then
        out.unread = true
        return out
    end
    for _, key in ipairs({ "rows", "ready", "deferred", "blocked", "skipped", "stale",
        "pricing", "throttled", "localRows" }) do
        out[key] = tonumber(state[key]) or 0
    end
    for _, key in ipairs({ "building", "reason", "searched", "ceiling", "toSearch",
        "budgetCeiling", "budgetRemaining", "focusUid", "observing", "pending" }) do
        out[key] = state[key]
    end
    return out
end

-- The verdicts of the current cancel check, by list index and by auction id. The owned list can
-- move, so each is also filed under its listing's four figures; `false` there means that two alike
-- listings got different verdicts.
local function scanVerdicts()
    local out = {}
    local queue = ask("AHCancelQueue")
    if type(queue) ~= "table" then return out end
    -- An undercut verdict reached under another bait setting no longer holds.
    local setting = ask("BaitPercent") or false
    for _, row in ipairs(queue) do
        local other = row.ruleKind == "undercut" and row.bait ~= nil and row.bait ~= setting
        if row.index ~= nil and type(row.verdict) == "string" and not other then
            local entry = { verdict = row.verdict, ruleKind = row.ruleKind,
                itemId = row.itemId, count = row.count, unitCopper = row.ownUnitCopper,
                timeLeftBand = row.timeLeftBand, checkedAt = row.checkedAt }
            out[row.index] = entry
            if row.auctionId ~= nil then
                out.byAuction = out.byAuction or {}
                out.byAuction[row.auctionId] = entry
            end
            local key = table.concat({ tostring(row.itemId), tostring(row.count),
                tostring(row.ownUnitCopper), tostring(row.timeLeftBand) }, ":")
            local seen = out[key]
            if seen == nil then
                out[key] = entry
            elseif seen and (seen.verdict ~= entry.verdict
                or seen.ruleKind ~= entry.ruleKind) then
                out[key] = false
            end
        end
    end
    -- Verdicts the check still holds back until it ends. The tab's number counts them already, so
    -- this list must too.
    for id, seen in pairs(ask("AHCancelVerdicts") or {}) do
        out.byAuction = out.byAuction or {}
        if out.byAuction[id] == nil
            and not (seen.rule == "undercut" and seen.bait ~= nil and seen.bait ~= setting) then
            out.byAuction[id] = { verdict = seen.verdict, ruleKind = seen.rule,
                checkedAt = seen.checkedAt }
        end
    end
    return out
end

-- ── A held verdict for a listing no check has read ──────────────────────────

-- Item classes (weapons, armor, battle pets, profession gear) whose Retail price blends every
-- version of an item, so it describes no single one. Item 82800, below, is the Pet Cage. Keep equal
-- to `ownScanPriceable` in `ScanStore.lua`; a test compares them.
surface.HELD_BLENDED_CLASSES = { [2] = true, [4] = true, [17] = true, [19] = true }

function surface.retailOneVersion(itemId)
    if itemId == 82800 then return false end
    local ns, reader = rawget(_G, "C_Item"), nil
    if type(ns) == "table" then
        local ok, fn = pcall(function() return ns.GetItemInfoInstant end)
        if ok and type(fn) == "function" then reader = fn end
    end
    if reader == nil then reader = rawget(_G, "GetItemInfoInstant") end
    if type(reader) ~= "function" then return false end
    local ok, _, _, _, _, _, classID = pcall(reader, itemId)
    return ok and type(classID) == "number" and not surface.HELD_BLENDED_CLASSES[classID]
end

-- Where a WoW Forever link names no version, the item key's suffix does. False for a suffix we have
-- no version for.
function surface.keyVariant(row)
    local suffix = tonumber(row.itemSuffix)
    if suffix == nil or suffix <= 0 then return nil end
    return ask("ItemSuffixBonus", row.itemId, suffix) or false
end

surface.commodities = {}

function surface.commodity(itemId)
    local known = surface.commodities[itemId]
    if known == nil then
        local status = ask("AHPostCommodityStatus", { itemID = itemId })
        if status == "commodity" then known = true elseif status == "item" then known = false end
        surface.commodities[itemId] = known
    end
    return known == true
end

-- The price key for a listing, as `key, itemId, variant`; nil where no held price describes exactly
-- that item. `variant` false is a version no held price can describe.
function surface.heldKey(row, version)
    local containers, link, itemId = BBB.Containers, row.link, row.itemId
    if type(link) ~= "string" then
        -- The modern house gives no link for the player's own commodity listings.
        if (tonumber(row.itemSuffix) or 0) <= 0 and surface.commodity(itemId) then
            return itemId, itemId, nil
        end
        return nil
    end
    if type(containers) ~= "table" or type(containers.ParseItemLink) ~= "function" then
        return nil
    end
    local ok, id, variant, representable = pcall(containers.ParseItemLink, link)
    if not ok or id == nil or id ~= itemId then return nil end
    local forever = version == "forever" and type(containers.PriceVariantOf) == "function"
    local priceVariant = nil
    if forever then
        local okVariant, linked, linkId = pcall(containers.PriceVariantOf, link)
        if okVariant and linkId == itemId then priceVariant = linked end
        if priceVariant == nil then
            priceVariant = surface.keyVariant(row)
            if priceVariant == false then
                return itemId .. "/" .. tostring(row.itemSuffix), itemId, false
            end
        end
    end
    if priceVariant ~= nil then return itemId .. ":" .. priceVariant, itemId, priceVariant end
    if forever and ask("ItemRollsSuffixes", itemId) == false then return itemId, itemId, nil end
    if representable ~= true or variant ~= nil then return nil end
    if version == "retail" and not surface.retailOneVersion(itemId) then return nil end
    -- This item comes in versions, but the link names none.
    if forever and ask("ItemVersionKind", itemId) == "versions" then return nil end
    return itemId, itemId, nil
end

-- The age of a held min buyout that other players' shared scans had no part in.
function surface.heldAge(quote, bare)
    local view = quote
    if quote.fromPeer then
        view = { source = quote.ownSource, asOf = quote.ownAsOf, fromScan = quote.ownFromScan,
            fetchedAt = quote.fetchedAt }
    end
    -- Called here because `ask` hands on three values and `bare` is the fourth.
    local ok, text = pcall(BBB.PriceAgeText, BBB, view, nil, true, bare)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return text
end

-- The post lane's own reading of the house, where it is recent enough and no older than the held
-- price (`heldAt`).
function surface.liveReading(itemId, suffix, heldAt)
    if suffix == nil then return nil end
    local read = ask("AHPostLiveReading", itemId, suffix)
    local now, maxAge = ask("ServerNow"), tonumber(BBB.HELD_VERDICT_MAX_AGE_SECONDS)
    local at = type(read) == "table" and read.at or nil
    if type(at) ~= "number" or at ~= at or type(now) ~= "number" or now ~= now or not maxAge
        or now - at > maxAge or at > now + surface.READING_LEAD then
        return nil
    end
    if type(heldAt) == "number" and heldAt > at then return nil end
    return read
end

-- A reading this many seconds ahead of the clock is refused; both come from `ServerNow`, a second
-- or two apart at most.
surface.READING_LEAD = 60

-- Judged by the rules of `PriceQuoteHeldVerdict`. The reading leaves out the player's own listings,
-- so no listing at all means theirs is the lowest.
function surface.liveWord(unitCopper, lowestCopper, margin)
    local unit, lowest = tonumber(unitCopper), tonumber(lowestCopper)
    if unit == nil or unit <= 0 then return nil end
    if lowest == nil then return "lowest" end
    if lowest + (tonumber(margin) or 0) < unit then return "undercut" end
    if lowest < unit then return "near" end
    return "lowest"
end

-- Whether the held price could be a bait under this listing. One price cannot tell a bait from a
-- fall, so the listing is left for the cancel check, which reads the whole ladder.
function surface.heldMayBeBait(figure, unit, quote)
    figure, unit = tonumber(figure), tonumber(unit)
    local market = type(quote) == "table" and tonumber(quote.market) or nil
    local wall = (market ~= nil and unit ~= nil and market < unit) and market or unit
    if figure == nil or wall == nil or figure >= wall then return false end
    local ratio = tonumber(BBB.BAIT_WALL_RATIO) or 10
    -- With fewer listings than a bait plus ten times as many, there is no depth to call it a bait.
    -- On a version's row each listing is one piece.
    local listed = type(quote) == "table" and quote.variantExact == true
        and tonumber(quote.auctions) or nil
    if listed ~= nil and listed < ratio + 1 then return false end
    return type(ask("BaitOfLevels", { { unit = figure, units = 1 },
        { unit = wall, units = ratio } })) == "table"
end

-- Post never follows a price under what a vendor pays, and one held price cannot name the next
-- seller above it.
function surface.underVendor(figure, row)
    local pays = ask("VendorSellValue", row.itemId, row.link)
    local floor = pays ~= nil and tonumber(ask("AHPostVendorFloor", pays)) or nil
    return floor ~= nil and tonumber(figure) ~= nil and figure < floor
end

-- What held prices say of each listing, before any check. The cancel check reads the listings in
-- this order, but cancels none on it alone. `undercut` or `lowest`: the min buyout counts the
-- player's own listings, so it is compared with their cheapest (`own` is a dearer one). `stale`:
-- too old to judge by. `none`: nothing prices exactly this item or version. A newer reading by the
-- post lane judges instead (`live`). Held prices describe the faction's house alone, so on WoW
-- Forever nothing is judged at a goblin house, nor an auction up at another house (`row.neutral`,
-- else OwnListAtHome).
function surface.heldVerdicts(rows)
    local out = {}
    local version = ask("GetGameVersion")
    if version ~= "retail" and version ~= "forever" then return out end
    if version == "forever" and type(BBB.IsNeutralAuctionHouse) == "function" then
        local okHouse, neutral = pcall(BBB.IsNeutralAuctionHouse, BBB)
        if not okHouse or neutral == true then return out end
    end
    local away = version == "forever" and ask("OwnListAtHome") ~= true
    local groups, lowest = {}, {}
    for _, row in ipairs(rows) do
        local unit, elsewhere = tonumber(row.unitCopper), row.neutral
        if elsewhere == nil then elsewhere = away end
        if unit and unit > 0 and row.itemId ~= nil and not elsewhere then
            local key, itemId, variant = surface.heldKey(row, version)
            local floorKey = key or row.itemId
            if lowest[floorKey] == nil or unit < lowest[floorKey] then lowest[floorKey] = unit end
            if key ~= nil and tonumber(row.saleStatus) ~= 1 then
                local group = groups[key]
                if group == nil then
                    group = { itemId = itemId, variant = variant, rows = {},
                        houseSuffix = tonumber(row.itemSuffix) }
                    groups[key] = group
                end
                group.rows[#group.rows + 1] = row
            end
        end
    end
    for key, group in pairs(groups) do
        local quote = nil
        if group.variant ~= false then
            quote = ask("ItemPriceQuote", group.itemId, nil, group.variant)
        end
        local base = lowest[key]
        local verdict, figure, at = "none", nil, nil
        if type(quote) == "table" and (group.variant == nil or quote.variantExact == true) then
            verdict, figure, at = ask("PriceQuoteHeldVerdict", quote, base, 0)
        end
        local suffix = 0
        if group.variant == false then
            suffix = group.houseSuffix
        elseif group.variant ~= nil then
            suffix = ask("ItemSuffixOfBonus", group.variant)
        end
        -- The held price is older than the player's own last post or cancel of this item, so it may
        -- still count that listing. All stamps are `ServerNow` seconds.
        local heldAt = type(at) == "number" and at or nil
        if surface.HELD_WORDS[verdict] then
            local posted = ask("AHPostLastPostedAt", group.itemId, suffix)
            local cancelled = ask("AHPostLastCancelledAt", group.itemId, suffix)
            if (type(posted) == "number" and posted >= at)
                or (type(cancelled) == "number" and cancelled >= at)
                or not surface.heldAge(quote) then
                verdict = nil
            end
        end
        local read = surface.liveReading(group.itemId, suffix, heldAt)
        for _, row in ipairs(group.rows) do
            local said = verdict
            if read ~= nil then
                said = surface.liveWord(row.unitCopper, read.lowestCopper, 0)
                if said == "undercut" and surface.underVendor(read.lowestCopper, row) then
                    said = nil
                end
                if said ~= nil then
                    out[row] = { verdict = said, lowestCopper = read.lowestCopper, at = read.at,
                        live = true, bait = read.bait }
                end
            elseif verdict == "lowest" then
                said = ask("PriceQuoteHeldVerdict", quote, row.unitCopper, 0)
                if said == "undercut" then said = "own" end
            elseif verdict == "undercut"
                and (surface.heldMayBeBait(figure, row.unitCopper, quote)
                    or surface.underVendor(figure, row)) then
                said = nil
            end
            if said ~= nil and read == nil then
                out[row] = { verdict = said, lowestCopper = figure, quote = quote, at = at }
            end
        end
    end
    return out
end

-- An undercut listing that Cancel next would skip gets the word Undercuts gives it, so that this
-- list and the tab's number agree.
function surface.leftOut(row)
    if type(BBB.UndercutCounts) ~= "function" then return nil end
    if BBB:UndercutCounts({ auctionId = row.auctionId, bid = (tonumber(row.bidCopper) or 0) > 0,
        verdict = "propose" }) then
        return nil
    end
    return ask("UndercutSkipped", row.auctionId) == true and "left" or "bid"
end

--- Also answers a function that words the age of a verdict's quote.
function BBB:HeldAuctionVerdicts(rows)
    return surface.heldVerdicts(rows), function(quote) return surface.heldAge(quote, true) end
end

--- Only the check's `undercut` rule reads the market, so only its verdicts say "Undercut", "Lowest"
--- or "Near lowest". Answers the word, whether the listing was compared with the market, when, and
--- whether that rule tried it at all.
local function ownStatus(row, verdicts)
    -- Sold; the money is still on its way by mail.
    if tonumber(row.saleStatus) == 1 then return "sold", true end
    local scanned
    if row.auctionId ~= nil and verdicts.byAuction ~= nil then
        -- By auction id where there is one: two versions of an item can match in every figure.
        scanned = verdicts.byAuction[row.auctionId]
    else
        scanned = verdicts[row.index]
        -- When a listing expires, later ones move up a place, so the index alone could name another
        -- listing.
        if scanned == nil or scanned.itemId ~= row.itemId or scanned.count ~= row.count
            or scanned.unitCopper ~= row.unitCopper
            or scanned.timeLeftBand ~= row.timeLeftBand then
            scanned = verdicts[table.concat({ tostring(row.itemId), tostring(row.count),
                tostring(row.unitCopper), tostring(row.timeLeftBand) }, ":")] or nil
        end
    end
    local verdict = scanned and scanned.verdict or nil
    -- Only the `undercut` rule gives these two verdicts.
    local checked = verdict == "top_listed" or verdict == "within_threshold"
        or (verdict == "propose" and scanned.ruleKind == "undercut")
    if verdict == "propose" then
        if scanned.ruleKind == "undercut" then return "undercut", true, scanned.checkedAt end
        if scanned.ruleKind == "expiring" then return "expiring", false end
    end
    if verdict == "top_listed" then return "lowest", true, scanned.checkedAt end
    local judged = scanned ~= nil and scanned.ruleKind == "undercut"
    if (tonumber(row.timeLeftBand) or 99) <= 1 then return "expiring", checked, nil, judged end
    if verdict == "within_threshold" then return "near", true, scanned.checkedAt end
    if verdict == "left_alone" then return "left", true, scanned.checkedAt end
    return "unknown", false, nil, judged
end

-- The game lists sold auctions first, which would push live ones out of view. So the visit starts
-- with live listings before sold ones, and after that nothing moves: a sold listing keeps its place
-- and a new one joins the live ones.
surface.myOrder = { visit = nil, rank = {}, up = 0, sold = 0 }

function surface.orderMine(snapshot, models)
    if snapshot.visit == nil or not surface.filterOffered() then return models end
    for _, model in ipairs(models) do
        if model.auctionId == nil then return models end
    end
    local order = surface.myOrder
    if order.visit ~= snapshot.visit then
        order.visit, order.rank, order.up, order.sold = snapshot.visit, {}, 0, 0
    end
    local place = {}
    for index, model in ipairs(models) do
        local id = model.auctionId
        if order.rank[id] == nil then
            if model.status == "sold" then
                order.sold = order.sold + 1
                order.rank[id] = { 2, order.sold }
            else
                order.up = order.up + 1
                order.rank[id] = { 1, order.up }
            end
        end
        place[model] = index
    end
    table.sort(models, function(a, b)
        local ra, rb = order.rank[a.auctionId], order.rank[b.auctionId]
        if ra[1] ~= rb[1] then return ra[1] < rb[1] end
        if ra[2] ~= rb[2] then return ra[2] < rb[2] end
        return place[a] < place[b]
    end)
    return models
end

function BBB:MyAuctionRowModels()
    local snapshot = ask("AHOwnedSnapshot")
    if type(snapshot) ~= "table" or type(snapshot.rows) ~= "table" then return {} end
    local verdicts = scanVerdicts()
    local out, held = {}, nil
    for index, row in ipairs(snapshot.rows) do
        local status, checked, checkedAt, judged = ownStatus(row, verdicts)
        -- A held price only judges what no check has read. An expiring listing keeps its word
        -- unless Cancel next would take it.
        local heldFor = nil
        if not checked and not judged and (status == "unknown" or status == "expiring") then
            held = held or surface.heldVerdicts(snapshot.rows)
            heldFor = held[row]
            local verdict = heldFor and heldFor.verdict
            if status == "expiring" then
                local takes = verdict == "undercut" and surface.leftOut(row) == nil
                status, heldFor = takes and verdict or status, takes and heldFor or nil
            elseif surface.HELD_WORDS[verdict] then
                status = verdict
            elseif verdict == "none" then
                status, heldFor = "unpriced", nil
            end
        end
        if status == "undercut" then status = surface.leftOut(row) or status end
        out[index] = {
            index = row.index,
            auctionId = row.auctionId,
            itemId = row.itemId,
            -- The link names the item's version; where it does not, the suffix does.
            link = type(row.link) == "string" and row.link or nil,
            itemSuffix = row.itemSuffix,
            count = row.count,
            timeLeftBand = row.timeLeftBand,
            endsAt = row.endsAt,
            ownUnitCopper = row.unitCopper,
            status = status,
            checked = checked == true,
            -- In `ServerNow` seconds.
            checkedAt = checked == true and surface.filterOffered() and checkedAt or nil,
            -- For display only; no press acts on it.
            held = heldFor,
        }
    end
    return surface.orderMine(snapshot, out)
end

--- Pane 1's own state: the auction house being open and this visit's read having
--- answered, and nothing else. Rows of this visit's read are shown while a fresher one
--- is coming; an empty read says "nothing posted" only once it is whole and nothing
--- newer is on its way (AHCancel.lua AHOwnedSnapshot's `current`, `pending` and `soldUnread`).
--- A list that is awaited and not coming is "unanswered" (AHOwnedReadLost).
function BBB:MyAuctionsState()
    if not visitOpen then return "ah_closed" end
    local snapshot = ask("AHOwnedSnapshot")
    if type(snapshot) == "table" and snapshot.current ~= false then
        if type(snapshot.rows) == "table" and #snapshot.rows > 0 then return "ready" end
        if snapshot.truncated or snapshot.incomplete then return "reading" end
        if not (snapshot.pending or snapshot.soldUnread) then return "ready" end
    end
    return ask("AHOwnedReadLost") == true and "unanswered" or "reading"
end

-- ── The section's state ─────────────────────────────────────────────────────

function BBB:AuctioningState()
    local state = queueState()
    local rows = tonumber(state.rows) or 0
    -- First, because the two states without rows hold whatever else is true.
    local noRows = rows == 0 and not state.unread
    if noRows then
        local all, scoped = postTasks()
        if #all > 0 and #scoped == 0 then return "wrong_scope" end
        if not visitOpen then return "bags_empty" end
    end
    -- A preview: rows show their estimates and no press is armed.
    if not visitOpen then return "ah_closed" end
    -- The game's gate also closes for each of our own reads, so a section with no search waiting
    -- does not report it.
    local searching = state.building == true or (tonumber(state.pricing) or 0) > 0
        or (tonumber(state.throttled) or 0) > 0
    local ready, reason = ask("AHReady", "post", noRows or not searching)
    if ready ~= true then
        if reason == "adapter_disabled" then return "adapter_disabled" end
        if reason == "unsupported_client" or reason == "generation_unknown" then
            return "adapter_unsupported"
        end
        if reason == "combat" then return "in_combat" end
        if reason == "ah_closed" then return "ah_closed" end
    end
    if noRows then return "bags_empty" end
    if ready ~= true and reason == "throttled" then return "throttled" end

    local coordinator = ask("AHCoordinatorState")
    if type(coordinator) == "table" and coordinator.yielding == true then
        return "waiting_coordinator"
    end

    if state.building == true then
        local why = state.reason
        if why == "scan_running" then return "sweep_in_flight" end
        if why == "budget_spent" then return "budget_spent" end
        if why == "throttled" then return "throttled" end
        return "building"
    end

    local focused = selected ~= nil and ask("AHPostRow", selected) or nil
    if type(focused) == "table" then
        if type(focused.diff) == "table" then return "diff" end
        if focused.state == "armed_stale" then return "armed_stale" end
        if focused.pricing then return "building" end
    end
    -- Rows made ready by a held price count as waiting: their press searches the item first.
    if (tonumber(state.ready) or 0) > 0 then return "ready" end
    if (tonumber(state.deferred) or 0) > 0 then
        if state.reason == "budget_spent" then return "budget_spent" end
        if state.reason == "scan_running" then return "sweep_in_flight" end
        -- No search is under way, so the player has to pick.
        if (tonumber(state.pricing) or 0) > 0 then return "building" end
        return "choose"
    end
    return "blocked"
end

-- ── Repainting ──────────────────────────────────────────────────────────────
--
-- However many events arrive, one repaint follows on the next frame. A hidden mount is only marked.
local scheduleRefresh, refreshNow = Surface.refreshScheduler(function()
    return BBB:AuctioningRefresh()
end)

-- When held prices close, the lane prices every bag row again from the sources left.
local function retractNow()
    ask("AHPostMarkDirty")
    return refreshNow()
end

-- ── The presses that change state ───────────────────────────────────────────

-- Stands down presses armed for the row the player left. A press in flight stays, because it is
-- still waiting to learn the outcome.
local function standDownPresses()
    for _, view in ipairs(views) do
        local bar = view.bar
        if type(bar) == "table" then
            for _, press in ipairs({ bar.post, bar.accept }) do
                local phase = call(press, "Phase")
                if phase ~= "pending" and phase ~= "blizzard_confirm" and phase ~= "idle" then
                    call(press, "Disarm")
                end
            end
        end
    end
end

-- Moves the focus without a repaint. `fromList` means that the list already shows it, `reread`
-- searches the row again whatever its reading's age, and `picked` marks the player's own pick.
local function moveFocus(taskUid, fromList, reread, picked)
    if taskUid ~= selected then
        -- Before the selection moves, so that typed text goes to the row it was typed for.
        releaseEditorFocus()
        standDownPresses()
    end
    selected = taskUid
    if taskUid ~= nil then
        -- A fresh focus lets the lane arm this row again.
        spent[taskUid] = nil
        warnings[taskUid] = nil
        editNote = nil
        if lastSettle ~= nil and lastSettle.taskUid == taskUid then lastSettle = nil end
        -- Nothing can be searched away from the auction house.
        local focusOpts = nil
        if not visitOpen then
            focusOpts = { price = false }
        elseif reread then
            focusOpts = { reread = true }
        elseif picked then
            focusOpts = { picked = true }
        end
        ask("AHPostFocus", taskUid, focusOpts)
    end
    for _, view in ipairs(views) do view.mirror = not fromList end
end

-- `handedOn`: the bar's own "Search again" moved the focus, not the player's pick.
local function focusRow(taskUid, fromList, handedOn)
    if taskUid ~= nil and type(taskUid) ~= "string" then return false end
    -- The player has moved on, so the bar may stop saying what the last post did.
    surface.lastPosted, surface.notPosted = nil, nil
    -- From here on the player chooses: no pick by the page, and no wait before the press.
    if not handedOn then
        -- Picking the page's own row arms it afresh as the player's. Picking another means that the
        -- page must not come back to that row.
        if taskUid ~= nil and taskUid == surface.ownPick then
            standDownPresses()
        elseif surface.ownPick ~= nil and type(ask("AHPostRow", surface.ownPick)) == "table" then
            surface.leftPicks[surface.ownPick] = true
        end
        if taskUid ~= nil then surface.leftPicks[taskUid] = nil end
        surface.handOn, surface.buildPick, surface.openPick, surface.ownPick = nil, nil, nil, nil
        surface.letRunGo()
    end
    moveFocus(taskUid, fromList, nil, not handedOn)
    if fromList then
        for _, view in ipairs(views) do view.keepPick = true end
    end
    -- Read by the repaint below: a press it arms is one the player asked to see.
    surface.picked = not handedOn and taskUid or nil
    BBB:AuctioningRefresh()
    surface.picked = nil
    -- If this repaint arms no press, a later one will, under wherever the pointer is by then. It
    -- has to stand a moment before it takes a click.
    if not handedOn and taskUid ~= nil and ask("AHPostRetailOrForever") == true then
        local row = ask("AHPostRow", taskUid)
        local armedNow = false
        for _, view in ipairs(views) do
            if view.armedPress ~= nil then armedNow = true end
        end
        if not armedNow and type(row) == "table" and (row.pricing or (row.state == "deferred"
            and row.reason ~= "needs_price") or row.state == "ready") then
            surface.handOn = { primaryOnly = true }
        end
    end
    return true
end

-- Where the focus goes after a confirmed post: the same row while it has a stack left, else the
-- next row down. This only shows the next post; the player's own click makes it. A row the player
-- picked meanwhile keeps their pick.
local advanceFrom = nil

-- On Retail and WoW Forever:
-- - `ownPick`: the row the page picked by itself, until the player picks, edits or presses.
-- - `ownFirst`: that was the first pick of the visit or of a price check.
-- - `openPick`: the visit's first pick is still to be made.
surface.ownPick, surface.ownFirst, surface.openPick = nil, nil, nil

-- `hideHeld` makes Hide wait a moment over the new row: the click may have been meant for the row
-- before.
function surface.setOwnPick(uid, first)
    local now = frameNow()
    if uid ~= selected then
        surface.hideHeld = (uid ~= nil and now ~= nil) and { uid = uid, at = now } or nil
    end
    surface.ownPick, surface.ownFirst = uid, first
end

-- Whether this is the page's first pick, still untouched by the player.
function surface.unasked(of)
    return surface.ownFirst == true and surface.ownPick ~= nil and surface.ownPick == of.taskUid
end

function surface.takeOver(uid)
    if surface.ownPick == uid then surface.ownPick = nil end
end

-- Rows the page never stops on, because nothing here can post them as they stand. One that needs
-- the player's price is not among them.
surface.RUN_PASSES = { vendor = true, disenchant = true, blocked = true, done = true, skipped = true,
    paused = true }

function surface.runPasses(model)
    return surface.RUN_PASSES[rowBadgeKey(model, surface.postingOff, surface.queueRunning,
        surface.away, surface.searchesSpent)] == true
end

-- Rows the page never picks but a click may: those it passes, its own picks that the player left
-- this visit, items they keep, tools, and items without a loaded name, which no search could find.
surface.leftPicks = {}

function surface.neverPicks(model)
    return surface.runPasses(model) or surface.leftPicks[model.taskUid] == true
        or ask("VendorSellKeptKnown", model.itemId) == true
        or ask("BagHighlightIsTool", model.itemId) == true
        or ask("AHSearchItemName", model.itemId) == nil
end

-- Down from `from`, then up from above it. Never a filtered row, one the page never picks, or
-- `uid`.
function surface.nextInRun(rows, from, uid)
    local count, index = #rows, from
    for _ = 1, count do
        if index > count then index = from - 1 end
        if index < 1 then break end
        local model = rows[index]
        if model.taskUid ~= uid and not surface.neverPicks(model) and surface.filterPasses(model) then
            return model.taskUid, index
        end
        index = index >= from and index + 1 or index - 1
    end
    return nil
end

-- Sums of what the visit's posts listed, for the bar. A sum is nil once one of its figures could
-- not be read. `runOver`: nothing is left to post, but the last post's answer may still arrive.
surface.run, surface.runOver = nil, nil

function surface.letRunGo()
    if surface.runOver then surface.run, surface.runOver = nil, nil end
end

function surface.addToRun(posted)
    if ask("AHPostRetailOrForever") ~= true or posted.taskUid == nil then return end
    local run = surface.run or { rows = {}, items = 0, quantity = 0, totalCopper = 0,
        depositCopper = 0 }
    surface.run = run
    if not run.rows[posted.taskUid] then
        run.rows[posted.taskUid], run.items = true, run.items + 1
    end
    for _, key in ipairs({ "quantity", "totalCopper", "depositCopper" }) do
        local figure = tonumber(posted[key])
        run[key] = run[key] ~= nil and figure ~= nil and run[key] + figure or nil
    end
end

-- Whether the row's reading is too old for a press, so that moving onto it must read it again.
function surface.readingAged(model)
    local live = type(model) == "table" and model.live or nil
    local age = type(live) == "table" and tonumber(live.ageSeconds) or nil
    local window = surface.pressWindow() or UI.CONFIRM_FRESHNESS_MAX or 30
    return age ~= nil and age > window
end

local function postable(model)
    if type(model) ~= "table" then return false end
    if model.state == "ready" or model.state == "armed_stale" then return true end
    return model.state == "deferred" and model.reason ~= "needs_price"
        and model.reason ~= "reserved"
end

-- Where the row stood and what the bags held when its post was pressed.
surface.seat = nil

local function advanceAfterPost(uid)
    if uid == nil or uid ~= selected or rulesOpen or not visitOpen then return false end
    local rows = queueRows()
    local at = nil
    for index, model in ipairs(rows) do
        if model.taskUid == uid then at = index break end
    end
    local seat = surface.seat
    if ask("AHPostRetailOrForever") ~= true or type(seat) ~= "table" or seat.taskUid ~= uid then
        seat = nil
    end
    if seat ~= nil then
        -- Read the bags again, so that a row whose units have all gone leaves the list now.
        ask("AHPostMarkDirty")
        rows = queueRows()
        at = nil
        for index, model in ipairs(rows) do
            if model.taskUid == uid then at = index break end
        end
    end
    local current = at and rows[at] or nil
    local leaving = false
    -- Stay on the row while the bags still hold enough for its next press.
    if current ~= nil and postable(current) then
        local left = tonumber(current.bagShare) or 0
        local press = tonumber(current.pressQty)
        if press == nil or press < 1 then press = tonumber(current.stackSize) or math.huge end
        -- The game can be late to update the bags, which then still count what was just listed.
        if seat ~= nil and tonumber(seat.have) ~= nil and left >= seat.have then
            local posted = surface.lastPosted
            local listed = type(posted) == "table" and posted.taskUid == uid
                and tonumber(posted.quantity) or press
            left = left - listed
            leaving = left <= 0
        end
        if left >= press or (current.inParts and left > 0) then
            -- Read again, because the house now holds the player's own listing.
            if seat ~= nil then surface.ownPick, surface.ownFirst = uid, nil end
            moveFocus(uid, false, true)
            return true
        end
    end
    local count = #rows
    if seat == nil then
        for step = 1, count do
            local index = ((at or 0) + step - 1) % count + 1
            local model = rows[index]
            -- Never onto a row the filter hides: the player would press on something they cannot
            -- see.
            if model.taskUid ~= uid and postable(model) and surface.filterPasses(model) then
                moveFocus(model.taskUid, false, surface.readingAged(model))
                return true
            end
        end
        return false
    end
    -- The next row down takes the posted one's place, where the player is already looking.
    local from = at ~= nil and at + 1 or math.min(seat.index, count)
    local inPlace = at == nil and from or (leaving and from or nil)
    local nextUid, index = surface.nextInRun(rows, from, uid)
    -- With nothing left to post the selection goes, and the bar sums up the run.
    if nextUid ~= nil or at == nil or leaving or surface.runPasses(current) then
        surface.runOver = nextUid == nil or nil
        surface.setOwnPick(nextUid)
        moveFocus(nextUid, nextUid == nil or index == inPlace,
            nextUid ~= nil and surface.readingAged(rows[index]))
        return nextUid ~= nil
    end
    return false
end

-- The bags can empty the row before its press has heard the outcome. The focus then moves on at
-- once, so that the selection never names a row that is gone.
function surface.postLeft()
    if selected == nil or not visitOpen or rulesOpen then return nil end
    if ask("AHPostRetailOrForever") ~= true or type(ask("AHPostRow", selected)) == "table" then
        return nil
    end
    local waiting = false
    for _, view in ipairs(views) do
        local bar = view.bar
        for _, press in ipairs(type(bar) == "table" and { bar.post, bar.accept } or {}) do
            local phase = call(press, "Phase")
            local ctx = call(press, "Context")
            if (phase == "pending" or phase == "blizzard_confirm") and type(ctx) == "table"
                and ctx.taskUid == selected then
                waiting = true
            end
        end
    end
    if not waiting then return nil end
    local outcome = ask("AHPostOutcome")
    if type(outcome) ~= "table" or outcome.taskUid ~= selected
        or outcome.outcome ~= "confirmed" then
        return nil
    end
    return selected
end

function BBB:AuctioningSelect(taskUid)
    if taskUid and rulesOpen and self:AuctioningToggleRules(false) then return false end
    surface.noteActive()
    return focusRow(taskUid, false)
end

-- The "Price all items" press. It reads the bags and the player's auctions again, so it also
-- releases rows whose post was never confirmed.
function BBB:AuctioningBuild()
    local _, scoped = postTasks()
    if type(UI.ClearUnknownLatch) == "function" then
        for _, task in ipairs(scoped) do pcall(UI.ClearUnknownLatch, task.taskUid) end
        -- On Retail and WoW Forever such a bag row waits for its listing to show, or for a new
        -- visit.
        if ask("AHPostRetailOrForever") ~= true then
            for _, row in ipairs(queueRows()) do
                if row.source == "local" then pcall(UI.ClearUnknownLatch, row.taskUid) end
            end
        end
    end
    spent, warnings, lastSettle, shownHeld = {}, {}, nil, nil
    surface.lastPosted, surface.notPosted = nil, nil
    surface.letRunGo()
    standDownPresses()
    surface.buildPick = ask("AHPostRetailOrForever") == true or nil
    local started, reason = ask("AHPostQueueBuild", {})
    if started ~= true then surface.buildPick = nil end
    BBB:AuctioningRefresh()
    if started ~= true then return false, reason end
    return true, nil
end

--- The second press a client that answered `awaiting_client_confirmation` is
--- waiting for. The adapter never calls it, which is what keeps one confirmation to
--- one auction. It carries the figures the bar is showing for the held post; a bar
--- showing none for this row hands back none, and the lane confirms nothing. `post` is that bar's
--- Post, which waits on the game for the post sent here as for one of its own, so it ends as any does.
function BBB:AuctioningConfirmClient(post)
    if selected == nil then return false, "validation_failed" end
    surface.noteActive()
    local shown = nil
    if shownHeld ~= nil and shownHeld.taskUid == selected then
        shown = { quantity = shownHeld.quantity, unitCopper = shownHeld.unitCopper }
    end
    surface.notePostSent(selected, { opts = shown })
    local ok, reason = ask("AHPostConfirmPostItem", selected, shown)
    if ok == true and call(post, "Await", { taskUid = selected }) == true then
        surface.lastPosted, surface.notPosted, surface.lateFailed = nil, nil, nil
        postWatch = { taskUid = selected, press = post }
    elseif reason == "refused_by_client" then
        -- The game refused to let an addon confirm, so every mount changes to the guided row.
        if type(UI.DegradeMechanism) == "function" then
            pcall(UI.DegradeMechanism, "post", "refused_by_client", selected)
        end
        surface.remountPosts()
    elseif reason == "client_busy" then
        surface.gateWait = { taskUid = selected }
        surface.watchGate()
    elseif reason == "sell_slot" or reason == "slot_locked" then
        surface.watchLock(selected, reason)
    end
    BBB:AuctioningRefresh()
    if ok ~= true then return false, reason end
    return true, nil
end

-- ── The post the next press lists ───────────────────────────────────────────
--
-- What one press posts, not the whole row: one stack, a commodity's full quantity, the post
-- awaiting the client's confirmation, or what a short bag allows.
local function pressPost(row)
    local live = type(row.live) == "table" and row.live or nil
    local unit = live and live.unitCopper or nil
    local total = live and live.totalCopper or nil
    -- A row made ready by a held price: its press checks the house before anything is listed.
    if live == nil and row.quoted and type(row.estimate) == "table" then
        unit, total = row.estimate.unitCopper, row.estimate.totalCopper
    end
    local quantity = tonumber(row.pressQty) or tonumber(row.stackSize) or 0
    local held = row.reason == "awaiting_client_confirmation"
        and type(row.pending) == "table" and row.pending or nil
    local diff = type(row.diff) == "table" and row.diff or nil
    if held ~= nil then
        quantity = held.quantity
        unit, total = held.unitCopper, held.totalCopper
    elseif diff ~= nil and diff.kind == "shortfall" and diff.totalCopper ~= nil then
        quantity = diff.now
        total = diff.totalCopper
    elseif live ~= nil and live.quantity ~= nil then
        quantity = live.quantity
    elseif row.state == "done" then
        -- Nothing is left to post, so the bar names what the task listed.
        quantity = tonumber(row.posted) or 0
    end
    -- A stop over a task's low price shows the price that "Post anyway" posts at.
    if held == nil and diff ~= nil and diff.kind == "low_price" and tonumber(diff.now) ~= nil then
        unit = diff.now
        total = unit * (tonumber(quantity) or 0)
    end
    return quantity, unit, total, held
end

-- ── The deposit, for the focused row alone ──────────────────────────────────

-- The row holds hours, but the client's deposit call takes an index; `BBB:AHPostDuration` maps
-- between them.
local DURATION_CODES = { "short", "medium", "long" }

-- The source and time of a task's price, or nil, nil and a refusal word.
function BBB:AuctioningSource(taskUid)
    local action, reason = ask("WorkflowActionTask", taskUid)
    if type(action) ~= "table" then
        return nil, nil, (type(reason) == "string" and reason) or "validation_failed"
    end
    -- The undercut is worked out from the normal price, so that price's source is the one named.
    local leaf = action.normalUnitCopper
    if type(leaf) ~= "table" then leaf = action.unitBuyoutCopper end
    if type(leaf) ~= "table" then return nil, nil, "validation_failed" end
    local legend = action.srcs
    local entry = type(legend) == "table"
        and legend[(tonumber(leaf.source) or 0) + 1] or nil
    if type(entry) ~= "table" or type(entry.name) ~= "string" then
        return nil, nil, "validation_failed"
    end
    return entry.name, tonumber(entry.asOf)
end

-- The client's deposit for a row in copper, or nil and the lane's word (`unstaged`: a
-- legacy house prices only the stack in the sell slot). Asked for the FOCUSED row only:
-- per-row it would be a client call per row per paint. `length`: a duration code to ask of in
-- place of the row's own.
function BBB:AuctioningDeposit(taskUid, length)
    local row = taskUid ~= nil and ask("AHPostRow", taskUid) or nil
    if type(row) ~= "table" or row.state == "done" then return nil end
    local hours = tonumber(row.durationHours)
    if hours == nil then return nil end
    local index = nil
    for _, code in ipairs(DURATION_CODES) do
        local at, resolved = ask("AHPostDuration", code)
        if at ~= nil and (length == code or (length == nil and resolved == hours)) then
            index = at
            break
        end
    end
    if index == nil then return nil end
    -- On Retail and WoW Forever the version comes from the house's own item key, as in the lane.
    local bagRow = row.source == "local" and ask("AHPostRetailOrForever") == true or nil
    local commodity = nil
    if row.itemId ~= nil then
        local verdict = ask("AHPostCommodityStatus", { itemID = row.itemId,
            variant = bagRow and row.variant or nil, bagRow = bagRow })
        commodity = verdict == "commodity"
    end
    -- For exactly the post the bar shows. A legacy house takes one stack, with its total as both
    -- bid and buyout.
    local quantity, unit = pressPost(row)
    quantity = math.floor(tonumber(quantity) or 0)
    if quantity < 1 then quantity = 1 end
    local stackTotal = tonumber(unit) and math.floor(tonumber(unit) * quantity) or nil
    -- Finds the bag slot of a random-suffix item.
    local deposit, why = ask("AHPostDeposit", {
        durationIndex = index,
        item = row.itemId,
        variant = row.variant,
        bagRow = bagRow,
        quantity = quantity,
        commodity = commodity,
        stackSize = quantity,
        numStacks = 1,
        bid = stackTotal,
        buyout = stackTotal,
    })
    if type(deposit) ~= "number" then
        return nil, (type(why) == "string" and why) or nil
    end
    return surface.shownDeposit(deposit)
end

-- ── Pane 1's provider ───────────────────────────────────────────────────────
--
-- Identity is the item cell's (the client's own cache, repainted on
-- GET_ITEM_INFO_RECEIVED), so the plan's website-authored title never reaches a row.

-- `lead` puts space before a left-aligned text that follows a right-aligned number, or the two read
-- as one.
local MY_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 120,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, sortable = false,
      justify = "RIGHT" },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 86, priority = 2,
      sortable = false, lead = true },
    { key = "status", cell = "badge", titleId = "STATUS", width = 96, sortable = false },
}

-- For the dock's 356 units: "Light Leather" fits whole beside the time left. A longer translation
-- drops the time left before it cuts names.
local MY_COMPACT_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 104,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 32, sortable = false,
      justify = "RIGHT" },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 86, priority = 2,
      sortable = false, lead = true },
    { key = "status", cell = "badge", titleId = "STATUS", width = 96, sortable = false },
}

-- Hidden labels that measure words in the lists' own font.
local probes = { timeLeftFloor = 86, timeLeft = nil, badge = nil }

local function columnProbe()
    if probes.timeLeft == nil then
        probes.timeLeft = false
        local create = _G.CreateFrame
        if type(create) == "function" then
            local ok, host = pcall(create, "Frame")
            if ok and type(host) == "table" then
                call(host, "Hide")
                probes.timeLeft = UI.Label(host, {}) or false
            end
        end
    end
    return probes.timeLeft
end

-- The longest words the time-left column must hold.
function surface.timeWords()
    if BBB.FIRST_OPEN ~= true or type(BBB.AuctionTimeLeftText) ~= "function" then
        return TIME_LEFT_TEXT
    end
    return { function() return BBB.AuctionTimeLeftText(23 * 3600 + 59 * 60, 0) end,
        function() return BBB.AuctionTimeLeftText(47 * 3600, 0) end }
end

-- In the dock the column is only as wide as its words, because the item names need the room.
local function sizeTimeLeftColumn()
    columnProbe()
    local width = probes.timeLeftFloor
    local compact = width
    if probes.timeLeft then
        local widest = 0
        for _, word in ipairs(surface.timeWords()) do
            probes.timeLeft:SetResolver(word)
            local measured = UI.TextWidth(probes.timeLeft, 0)
            if measured > widest then widest = measured end
        end
        probes.timeLeft:SetResolver(COLUMN_TEXT.timeLeft)
        local head = UI.TextWidth(probes.timeLeft, 0)
        local need = math.ceil(widest + 2 * themeSpace("sm", 4))
        if need > width then width = need end
        compact = math.ceil(math.max(widest, head) + themeSpace("sm", 4))
    end
    for _, set in ipairs({ MY_COLUMNS, MY_COMPACT_COLUMNS }) do
        for _, column in ipairs(set) do
            if column.key == "timeLeft" then
                column.width = set == MY_COMPACT_COLUMNS and compact or width
            end
        end
    end
    return width
end

local myProvider = {
    columns = MY_COLUMNS,
    cache = (type(UI.RowCache) == "function") and UI.RowCache(MY_COLUMNS) or nil,
    rows = {},
    memo = {},
    memoCount = 0,
}

function myProvider:count() return #self.rows end

function myProvider:idFor(index)
    local row = self.rows[index]
    if row == nil then return nil end
    return tostring(row.index or index)
end

function myProvider:bind(row, index)
    self.drawnBy = row._list
    local cells = row.cells
    local model = self.rows[index]
    if type(cells) ~= "table" or model == nil then return end
    surface.bindItem(cells.item, model)
    if cells.qty ~= nil and type(cells.qty.SetNumber) == "function" then
        cells.qty:SetNumber(model.count)
    end
    -- Text goes through the widget's setter: a test allows one raw `SetText` in all of `addon/UI/`.
    -- It is set even while the column is dropped, so that it is right when the column returns.
    if cells.timeLeft ~= nil and type(cells.timeLeft.SetUntrusted) == "function" then
        cells.timeLeft:SetUntrusted(self.cache:Get(index, "timeLeft") or "")
    end
    if cells.status ~= nil and type(cells.status.SetState) == "function" then
        local badge = OWN_STATUS_BADGE[model.status] or OWN_STATUS_BADGE.unknown
        local tone, word = badge[1], badge[2]
        -- A "Lowest" from held prices takes the quiet tone, since no check stands behind it. The
        -- cell shows the longest form with an age that it can hold.
        if model.status == "lowest" and (model.held ~= nil or model.checkedAt ~= nil) then
            if model.held ~= nil then tone = "muted" end
            local memo = self.memo[index]
            local aged = memo and memo.heldFn or nil
            if aged ~= nil then
                local width = widthOf(cells.status)
                if row._heldWord ~= aged or row._heldWidth ~= width then
                    local room = width - (tonumber(UI.BADGE_GLYPH_SLOT) or 0) - themeSpace("xs", 2)
                    local long = memo.heldLongFn
                    row._heldWord, row._heldWidth = aged, width
                    row._heldPick = (surface.badgeHolds(cells.status, tone, long, room) and long)
                        or (surface.badgeHolds(cells.status, tone, aged, room) and aged) or nil
                end
                if row._heldPick then word = row._heldPick end
            end
        end
        -- "Not checked yet" where the cell holds it whole, else "Unchecked".
        local long = badge == OWN_STATUS_BADGE.unknown and surface.notCheckedFn() or nil
        if long ~= nil then
            local width = widthOf(cells.status)
            if row._uncheckedWidth ~= width then
                row._uncheckedWidth = width
                row._uncheckedLong = surface.holdsNotChecked(width, cells.status, tone)
            end
            if row._uncheckedLong then word = long end
        end
        cells.status:SetState(tone, word)
    end
end

-- A listing the held prices judged names the figure, its source and its age; a checked
-- Lowest says how old its check is, for a Status column too narrow for the age. On Retail and
-- WoW Forever the time left comes before them where its column is away, and an Undercut one says last
-- what a click does.
function myProvider:hoverLines(_, index, write)
    local model = self.rows[index]
    if type(model) ~= "table" then return end
    if BBB.FIRST_OPEN == true and call(self.drawnBy, "ColumnShown", "timeLeft") == false then
        local time = self.cache:Get(index, "timeLeft") or ""
        if time ~= "" and time ~= UI.MONEY_MISSING then write:Pair(COLUMN_TEXT.timeLeft(), time) end
    end
    surface.judgedLines(model, write)
    if model.status == "undercut" and BBB.FIRST_OPEN == true and type(BBB.CancelScanPick) == "function" then
        write:Text(label("AUC_OWNED_UNDERCUT_CLICK", "Click to open it on Undercuts."))
    end
end

function surface.judgedLines(model, write)
    local held = model.held
    if type(held) ~= "table" then
        local at = model.status == "lowest" and model.checkedAt or nil
        local now = type(at) == "number" and ask("ServerNow") or nil
        if type(now) == "number" and now >= at then
            write:Text(BBB.FormatLabel("AUC_OWNED_LOWEST_UPDATED", "Lowest · updated %s",
                (ageWords(now - at))))
        end
        return
    end
    if held.live then
        local now = ask("ServerNow")
        if type(now) ~= "number" then return end
        local ago = (ageWords(math.max(0, math.floor(now - held.at))))
        if held.lowestCopper == nil then
            write:Text(surface.passed(BBB.FormatLabel("AUC_SOURCE_LIVE_EMPTY",
                "nobody else is selling it · %s", ago), held.bait))
            return
        end
        local lowest = surface.coins(held.lowestCopper)
        if type(lowest) == "string" then
            write:Text(surface.passed(BBB.FormatLabel("AUC_SOURCE_LIVE_AT",
                "lowest listing %s · %s", lowest, ago), held.bait))
        end
        return
    end
    local coins, age = surface.coins(held.lowestCopper), surface.heldAge(held.quote)
    if type(coins) ~= "string" or age == nil then return end
    write:Pair(label("SHOP_LOWEST_BUYOUT", "Min buyout"), coins)
    write:Age(age)
end

surface.HELD_WORDS = { undercut = true, near = true, lowest = true }

-- Always with "ago": a bare "18 m" beside the time left reads as a second time left. Nil under a
-- minute.
function surface.lowestAgedText(seconds, updated)
    if BBB.AgeSpanText(seconds) == nil then return nil end
    local ago = BBB.AgeAgoText(seconds)
    if ago == nil then return nil end
    if updated then
        return BBB.FormatLabel("AUC_OWNED_LOWEST_UPDATED", "Lowest · updated %s", ago)
    end
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", OWN_STATUS_BADGE.lowest[2](), ago)
end

-- A "Lowest" with the age of its evidence, the seconds until that changes, and the longer form that
-- says "updated". Nil for any other row.
function surface.heldWordText(model)
    if model.status ~= "lowest" then return nil end
    local held = model.held
    local at = type(held) == "table" and held.at or model.checkedAt
    if type(at) ~= "number" then return nil end
    local now = ask("ServerNow")
    if type(now) ~= "number" or now < at then return nil end
    local age = math.floor(now - at)
    return surface.lowestAgedText(age), ageStep(age, false), surface.lowestAgedText(age, true)
end

-- The status word for a listing nothing has checked yet, on Retail and WoW Forever. `notCheckedFn`
-- answers nil on other clients, which say "Unchecked".
function surface.notCheckedWord() return label("AUC_OWNED_NOT_CHECKED_YET", "Not checked yet") end

function surface.notCheckedFn()
    if BBB.FIRST_OPEN ~= true then return nil end
    return surface.notCheckedWord
end

-- The words the wide lists are sized for. The dock's column widens for "Not checked yet" only where
-- that costs no column and no name (`surface.myCompactFor`).
function surface.ownWide()
    local long = surface.notCheckedFn()
    if long == nil then return OWN_STATUS_BADGE end
    local wide = { notChecked = { "muted", long } }
    for key, badge in pairs(OWN_STATUS_BADGE) do wide[key] = badge end
    return wide
end

function surface.badgeHolds(cell, tone, form, room)
    if form == nil then return false end
    cell:SetState(tone, form)
    return cell.text ~= nil and UI.TextWidth(cell.text, 0) <= room + 0.5
end

-- The count above the list uses this too, so that it says the same word as the rows. Without a
-- `cell` it measures in the list's body font.
function surface.holdsNotChecked(width, cell, tone)
    local long = surface.notCheckedFn()
    width = tonumber(width)
    if long == nil or width == nil then return false end
    local room = width - (tonumber(UI.BADGE_GLYPH_SLOT) or 0) - themeSpace("xs", 2)
    if cell ~= nil then return surface.badgeHolds(cell, tone, long, room) end
    if not probes.badge then return false end
    probes.badge:SetResolver(long)
    return UI.TextWidth(probes.badge, 0) <= room + 0.5
end

-- The full name of a WoW Forever version ("... of the Bear"), from its link or else the item key's
-- suffix. `versionTail` is the part that must not be cut. Nil for a plain item.
function surface.versionName(model)
    if model.versionName ~= nil then return model.versionName or nil end
    model.versionName = false
    local link, itemId = model.link, model.itemId
    if type(link) ~= "string" or itemId == nil then return nil end
    local id, suffix = ask("ItemVersionOfLink", link)
    if id == itemId and (type(suffix) ~= "number" or suffix <= 0)
        and ask("GetGameVersion") == "forever" and (tonumber(model.itemSuffix) or 0) > 0 then
        suffix = tonumber(model.itemSuffix)
    end
    if id ~= itemId or type(suffix) ~= "number" or suffix <= 0 then return nil end
    local name, _, tail = ask("ItemVersionName", itemId, suffix)
    if type(name) ~= "string" or name == "" then return nil end
    model.versionName, model.versionTail = name, tail
    return name
end

-- A version is shown by its own name and link, so that the hover is the item the player holds.
function surface.bindItem(cell, model)
    if cell == nil or type(cell.SetItem) ~= "function" then return end
    local name = type(cell.BindItem) == "function" and surface.versionName(model) or nil
    if name == nil then
        cell:SetItem(model.itemId)
        return
    end
    cell:BindItem(model.itemId, name, surface.itemQuality(model.itemId), model.link,
        model.versionTail)
end

function surface.itemQuality(itemId)
    local ns = rawget(_G, "C_Item")
    if type(ns) ~= "table" or type(ns.GetItemQualityByID) ~= "function" then return nil end
    local ok, value = pcall(ns.GetItemQualityByID, itemId)
    return ok and tonumber(value) or nil
end

-- Words are worked out here, when data changes, because `bind` runs for every row on each scroll
-- step.
local function refillMy()
    if myProvider.cache == nil and type(UI.RowCache) == "function" then
        myProvider.cache = UI.RowCache(MY_COLUMNS)
    end
    if myProvider.cache == nil then return myProvider end
    -- A pane that shows no rows must hold none, or the last visit's figures stay in its hidden
    -- cells.
    local rows = {}
    if BBB:MyAuctionsState() == "ready" then rows = BBB:MyAuctionRowModels() end
    myProvider.rows = rows
    local ticking = nil
    local clock = BBB.FIRST_OPEN == true and ask("ServerNow") or nil
    for index, model in ipairs(rows) do
        -- The exact time left (Retail and WoW Forever) needs a repaint each minute.
        local left = clock ~= nil and BBB.AuctionTimeLeftText(model.endsAt, clock) or nil
        if left ~= nil then
            local step = (model.endsAt - clock - 1) % 60 + 1
            if ticking == nil or step < ticking then ticking = step end
        end
        local band = left or tonumber(model.timeLeftBand) or 0
        local held = myProvider.memo[index]
        if held == nil or held.band ~= band then
            held = { band = band }
            myProvider.memo[index] = held
            local resolver = TIME_LEFT_TEXT[band]
            local said = left or (resolver and resolver()) or ""
            -- A sold listing has no time left; Retail and WoW Forever draw the dash of an empty
            -- cell.
            if said == "" and ask("AHPostRetailOrForever") == true then
                said = UI.MONEY_MISSING or ""
            end
            myProvider.cache:Set(index, "timeLeft", said)
        end
        -- One function for each text, so that the badge sees when nothing changed.
        local text, step, long = surface.heldWordText(model)
        if text ~= held.heldText or long ~= held.heldLongText then
            held.heldText, held.heldLongText = text, long
            held.heldFn = text and function() return text end or nil
            held.heldLongFn = long and function() return long end or nil
        end
        if step ~= nil and (ticking == nil or step < ticking) then ticking = step end
    end
    myProvider.ticking = ticking
    for index = #rows + 1, (myProvider.memoCount or 0) do
        myProvider.cache:InvalidateRow(index)
        myProvider.memo[index] = nil
    end
    myProvider.memoCount = #rows
    return myProvider
end

-- The dock's columns over the same rows. A list keeps the provider it is given, so each shape has
-- its own.
local myCompactProvider = setmetatable({ columns = MY_COMPACT_COLUMNS },
    { __index = myProvider })

-- The longest version name cut to a few letters, an ellipsis and its version's words. The item
-- column never gets narrower than this.
function surface.myVersionSample(measure)
    local widest, most = "", 0
    for _, model in ipairs(myProvider.rows) do
        local name, tail = surface.versionName(model), model.versionTail
        if name ~= nil and type(tail) == "string" then
            local base, chars, i = name:sub(1, #name - #tail), 0, 0
            while i < #base and chars < 4 do
                i = i + 1
                local nextByte = base:byte(i + 1)
                if nextByte == nil or nextByte < 0x80 or nextByte > 0xBF then chars = chars + 1 end
            end
            local words = base:sub(1, i) .. "\226\128\166" .. tail
            local each = measure(words)
            if each > most then widest, most = words, each end
        end
    end
    return widest
end

-- Let the name take the icon's slot and unused count space before it is cut.
MY_COMPACT_COLUMNS[1].want = function(measure)
    local widest, word = 0, nil
    for _, model in ipairs(myProvider.rows) do
        local name = surface.versionName(model) or UI.ItemName(model.itemId)
        local width = name and measure(name) or 0
        if width > widest then widest, word = width, name end
    end
    return word
end
MY_COMPACT_COLUMNS[2].floorSample = function(measure)
    local widest, word = 0, nil
    for _, model in ipairs(myProvider.rows) do
        local count = tostring(model.count or 0)
        local width = measure(count)
        if width > widest then widest, word = width, count end
    end
    return word
end

-- Copies of the dock's columns whose widths follow the rows of the moment.
surface.myFitProvider = setmetatable({ columns = {} }, { __index = myProvider })
surface.myFitColumns = {}
for index, column in ipairs(MY_COMPACT_COLUMNS) do
    if column.key == "item" or column.key == "status" then
        local copy = {}
        for key, value in pairs(column) do copy[key] = value end
        surface.myFitColumns[column.key] = copy
        column = copy
    end
    surface.myFitProvider.columns[index] = column
end

-- ── Pane 2's provider ───────────────────────────────────────────────────────

-- Answers two lists of Price from lines at their widest age: the lines a cell must always hold
-- whole, which set the column's least width, and the longest full lines, which set its greatest. In
-- `QUEUE_COLUMNS` below, the column with the highest `priority` drops first: a figure must never
-- stand without the column that names its source. The item and the state never drop.
function surface.sourceLines()
    -- At the widest age: in German "just now" is longer than "59 m ago".
    local ages = {}
    for _, seconds in ipairs({ 0, 59 * 60, 23 * 3600, 6 * 86400 }) do
        ages[#ages + 1] = BBB.AgeAgoText(seconds) or ""
    end
    local age = surface.widestLine(ages)
    local scanned = BBB.FormatLabel("TOOLTIP_SCAN_AGED", "your scan · updated %s", age)
    local delivered = BBB.FormatLabel("TOOLTIP_DELIVERY_AGED", "updated %s", age)
    local tag = label("AUC_PLAN_TAG", "task list")
    local live = BBB.FormatLabel("AUC_SOURCE_LIVE", "lowest listing · %s", age)
    local alone = BBB.FormatLabel("AUC_SOURCE_LIVE_EMPTY", "nobody else is selling it · %s",
        age)
    local must = { live, alone,
        BBB.FormatLabel("AUC_SOURCE_CEILING", "your max price · %s", age),
        metaText(TEXT.floorHeld(), age),
        BBB.FormatLabel("AUC_SOURCE_LAST", "last posted · %s", age),
        scanned }
    local whole = { metaText(tag, live), metaText(tag, alone),
        BBB.FormatLabel("AUC_SOURCE_BUYOUT", "undercut min buyout · %s", scanned),
        BBB.FormatLabel("AUC_SOURCE_BUYOUT", "undercut min buyout · %s", delivered),
        BBB.FormatLabel("AUC_SOURCE_CEILING", "your max price · %s", scanned),
        metaText(TEXT.floorHeld(), scanned),
        BBB.FormatLabel("AUC_SOURCE_MARKET", "market value · %s", delivered) }
    return must, whole
end

-- Measured on screen, not by length: "·" is two bytes and one narrow letter. Without a probe it
-- answers the longest line and no width.
function surface.widestLine(lines)
    local probe = probes.timeLeft
    local measured = type(probe) == "table"
    local best, width = lines[1], 0
    for _, line in ipairs(lines) do
        local w = #line
        if measured then
            probe:SetUntrusted(line)
            w = UI.TextWidth(probe, 0)
        end
        if w > width then best, width = line, w end
    end
    return best, measured and width or nil
end

-- The widest wording an age can take. Columns are sized for it, so that a passing minute moves
-- none. The samples cover every form: "just now", and one and two digits of minutes, hours and
-- days.
surface.AGE_SAMPLES = { 0, 9 * 60, 59 * 60, 9 * 3600 + 59 * 60, 23 * 3600 + 59 * 60,
    9 * 86400 + 23 * 3600, 99 * 86400 + 23 * 3600 }
surface.AGE_STAMPS = { "asOf", "marketAsOf", "rowAsOf", "fetchedAt" }

function surface.wideAges()
    columnProbe()
    local ages = {}
    for index, seconds in ipairs(surface.AGE_SAMPLES) do
        ages[index] = BBB.AgeAgoText(seconds) or ""
    end
    local wide, quotes = { ago = (surface.widestLine(ages)) }, {}
    -- Words the quote at each sample age, keeping its source and which of its times can be read, so
    -- that it takes the same form.
    function wide.quote(quote, figure, text, bare)
        bare = bare == true
        local now = math.floor(tonumber(ask("ServerNow")) or 0)
        local key, stamps = { tostring(bare), tostring(figure), tostring(quote.source),
            tostring(quote.marketSource), tostring(quote.rowSource),
            tostring(quote.fromScan == true), tostring(quote.peerFrom) }, {}
        for _, field in ipairs(surface.AGE_STAMPS) do
            local at = tonumber(quote[field])
            stamps[field] = at ~= nil and at > 0 and at <= now
            key[#key + 1] = tostring(stamps[field])
        end
        key = table.concat(key, "\1")
        if quotes[key] ~= nil then return quotes[key] end
        local aged, lines = { source = quote.source, marketSource = quote.marketSource,
            rowSource = quote.rowSource, fromScan = quote.fromScan, peerFrom = quote.peerFrom }, {}
        for _, seconds in ipairs(surface.AGE_SAMPLES) do
            for _, field in ipairs(surface.AGE_STAMPS) do
                aged[field] = stamps[field] and (now - seconds) or quote[field]
            end
            local ok, said = pcall(BBB.PriceAgeText, BBB, aged, figure, true, bare)
            if ok and type(said) == "string" and said ~= "" then lines[#lines + 1] = said end
        end
        quotes[key] = #lines > 0 and (surface.widestLine(lines)) or text
        return quotes[key]
    end
    function wide.source(name, asOf, text)
        local display = BBB.SourceDisplayName(name)
        if display == nil or BBB:AgeSinceText(asOf) == nil then return text end
        return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", display, wide.ago)
    end
    return wide
end

local QUEUE_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 120,
      sortable = false },
    { key = "have", cell = "text", titleKey = "AUC_COL_HAVE", titleFallback = "In bags",
      width = 56, priority = 7, sortable = false, justify = "RIGHT" },
    { key = "qty", cell = "text", titleId = "QTY", width = 60, priority = 8,
      sortable = false, justify = "RIGHT", required = true },
    { key = "unit", cell = "money", titleKey = "AUC_COL_UNIT", titleFallback = "Unit",
      priority = 6, sortable = false, required = true },
    { key = "total", cell = "money", titleKey = "AUC_COL_TOTAL",
      titleFallback = "Total", priority = 9, sortable = false, required = true },
    -- `maxWidth` is measured when a mount is built (`sizeCountColumns`); `sample` is the least
    -- width.
    { key = "source", cell = "text", titleKey = "AUC_COL_SOURCE",
      titleFallback = "Price from", maxWidth = 360, flex = 3,
      priority = 5, sortable = false, lead = true, required = true,
      sample = function()
          if surface.sourceFloor == nil then
              local line, width = surface.widestLine((surface.sourceLines()))
              if width == nil then return line end
              surface.sourceFloor = line
          end
          return surface.sourceFloor
      end },
    { key = "duration", cell = "text", titleKey = "AUC_COL_DURATION",
      titleFallback = "Duration", width = 44, priority = 10, sortable = false,
      justify = "RIGHT" },
    { key = "state", cell = "badge", titleId = "STATE", width = 110, sortable = false,
      lead = true, floorSample = function(measure) return surface.stateFloor(measure) end },
}

-- The heads a click sorts the list by (surface.sortRows), on Retail and WoW Forever. Asked of the
-- client's version: this runs as the file loads, before FirstOpen.lua sets BBB.FIRST_OPEN.
function surface.sortableHeads(columns)
    local version = ask("GetGameVersion")
    if version ~= "retail" and version ~= "forever" then return end
    for _, column in ipairs(columns) do
        if column.key == "item" or column.key == "total" or column.key == "state" then column.sortable = true end
    end
end

surface.sortableHeads(QUEUE_COLUMNS)

-- The width a list needs with every column shown and the item at its least.
local function declaredListWidth(columns, skip)
    local gutter = tonumber(UI.LIST_LEFT_GUTTER) or 8
    local gap = tonumber(UI.LIST_COLUMN_GAP) or 4
    local width = gutter
    local counted = 0
    local previous = nil
    for _, column in ipairs(columns) do
        if not (skip and skip[column.key]) then
            local w = column.width
            if w == nil and column.flex then w = column.min end
            if w == nil and column.cell == "money" and type(UI.MoneyColumnWidth) == "function" then
                w = UI.MoneyColumnWidth()
            end
            if counted > 0 then width = width + gap end
            counted = counted + 1
            if type(UI.ListColumnLead) == "function" then
                width = width + UI.ListColumnLead(column, previous)
            end
            previous = column
            width = width + (tonumber(w) or 0)
        end
    end
    return width + (tonumber(UI.LIST_RIGHT_GUTTER) or 8)
        + (tonumber(UI.SCROLLBAR_WIDTH) or 12)
end

function surface.myCompactFor(view)
    local versions, held, unchecked = false, false, false
    local long = surface.notCheckedFn()
    for _, model in ipairs(myProvider.rows) do
        if surface.versionName(model) ~= nil then versions = true end
        if model.status == "lowest" and (model.held ~= nil or model.checkedAt ~= nil) then
            held = true
        end
        if long ~= nil and (OWN_STATUS_BADGE[model.status] or OWN_STATUS_BADGE.unknown)
            == OWN_STATUS_BADGE.unknown then
            unchecked = true
        end
    end
    if not (versions or held or unchecked) or not probes.badge then return myCompactProvider end
    local function measure(text)
        probes.badge:SetUntrusted(text)
        return UI.TextWidth(probes.badge, 0)
    end
    local base = {}
    for _, column in ipairs(MY_COMPACT_COLUMNS) do base[column.key] = column end
    local item, status = surface.myFitColumns.item, surface.myFitColumns.status
    local xs = themeSpace("xs", 2)
    item.min, status.width = base.item.min, base.status.width
    if versions then
        local words = surface.myVersionSample(measure)
        if words ~= "" then
            item.min = math.max(item.min, math.ceil(measure(words)
                + (tonumber(UI.LIST_ICON_SIZE) or 16) + 2 * xs))
        end
    end
    if held or unchecked then
        -- A wider word stands only where the list still shows every column it had and the names
        -- lose no room they need. The form with "updated" is tried first.
        local was, list = status.width, view.myPane and view.myPane.list
        local columns, glyph = surface.myFitProvider.columns, tonumber(UI.BADGE_GLYPH_SLOT) or 12
        local ok, before, laid = pcall(UI.ListShownFor, list, columns)
        local names = surface.nameNeed(myProvider.rows)
        local function stands(wide)
            if not (ok and type(before) == "table" and type(laid) == "table") then return false end
            status.width = wide
            local okAfter, after, widths = pcall(UI.ListShownFor, list, columns)
            status.width = was
            if not (okAfter and type(after) == "table" and type(widths) == "table") then
                return false
            end
            for key in pairs(before) do
                if not after[key] then return false end
            end
            local room, had = tonumber(widths.item), tonumber(laid.item)
            return room ~= nil and had ~= nil and room + 0.5 >= math.min(names, had)
        end
        local width = was
        for _, updated in ipairs(held and { true, false } or {}) do
            local aged = surface.lowestAgedText(59 * 60, updated) or ""
            local wide = math.max(was, math.ceil(glyph + xs + measure(aged)))
            if stands(wide) then
                width = wide
                break
            end
        end
        if unchecked then
            local wide = math.max(width, math.ceil(glyph + xs + measure(long())))
            if stands(wide) then width = wide end
        end
        status.width = width
    end
    return surface.myFitProvider
end

-- The dock's narrow column. A figure's source and age, the stack shape, the duration and the bag
-- count stand on each row's second line.
local QUEUE_COMPACT_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 96,
      sortable = false },
    { key = "unit", cell = "money", titleKey = "AUC_COL_UNIT", titleFallback = "Unit",
      priority = 5, sortable = false },
    { key = "state", cell = "badge", titleId = "STATE", width = 96, sortable = false,
      lead = true },
}
surface.sortableHeads(QUEUE_COMPACT_COLUMNS)

-- Columns are measured, because a translated head or state word can be longer than a fixed width.
-- `drawn` answers what the badge itself draws, for a column at the list's right edge.
local function badgeWidth(badges, drawn)
    if probes.badge == nil then
        probes.badge = false
        local host = type(probes.timeLeft) == "table" and probes.timeLeft:GetParent() or nil
        if host ~= nil then probes.badge = UI.Label(host, { font = "body" }) or false end
    end
    if not probes.badge then return nil end
    local glyph, word = 0, 0
    for _, mark in ipairs({ "+", "-", "!", "x", "?" }) do
        probes.badge:SetUntrusted(mark)
        glyph = math.max(glyph, UI.TextWidth(probes.badge, 0))
    end
    for key, badge in pairs(badges) do
        -- "Left alone" and "Has a bid" are Retail's and WoW Forever's, "Disenchant it" a character's
        -- who can: no other column holds them.
        local holds = (key ~= "left" and key ~= "bid") or BBB.FIRST_OPEN == true
        if key == "disenchant" then holds = ask("CanDisenchant") == true end
        if holds then
            probes.badge:SetResolver(badge[2])
            word = math.max(word, UI.TextWidth(probes.badge, 0))
        end
    end
    local slot = tonumber(UI.BADGE_GLYPH_SLOT)
    if drawn and slot ~= nil then
        return math.ceil(math.max(slot, glyph) + themeSpace("xs", 2) + word)
    end
    return math.ceil(2 * themeSpace("xs", 2) + glyph + word + 2 * themeSpace("sm", 4))
end

-- These counts can hold words ("24 of 40"), so they are text cells. On Retail and WoW Forever they
-- use the number font of the money beside them, and are measured in it.
surface.COUNT_CELLS = { "have", "qty" }

function surface.countProbe()
    if not surface.filterOffered() then return columnProbe() end
    if probes.count == nil then
        local host = columnProbe() and probes.timeLeft:GetParent() or nil
        probes.count = host ~= nil and UI.Label(host, { font = "num" }) or false
    end
    return probes.count or columnProbe()
end

function surface.dressCounts()
    local font = surface.filterOffered() and "num" or nil
    for _, column in ipairs(QUEUE_COLUMNS) do
        if column.key == "have" or column.key == "qty" then column.font = font end
    end
    for _, key in ipairs(surface.COUNT_CELLS) do surface.pane[key].font = font end
end

local function sizeCountColumns()
    local probe = columnProbe()
    if not probe then return false end
    surface.dressCounts()
    for _, pair in ipairs({ { QUEUE_COLUMNS, "have" }, { QUEUE_COLUMNS, "qty" },
        { QUEUE_COLUMNS, "duration" }, { MY_COLUMNS, "qty" },
        { MY_COMPACT_COLUMNS, "qty" } }) do
        for _, column in ipairs(pair[1]) do
            if column.key == pair[2] then
                column._floor = column._floor or column.width
                probe:SetResolver(COLUMN_TEXT[pair[2]])
                local need = math.ceil(UI.TextWidth(probe, 0) + 2 * themeSpace("sm", 4))
                column.width = math.max(column._floor, need)
                if pair[1] == QUEUE_COLUMNS then surface.pane.head[pair[2]] = need end
            end
        end
    end
    probe:SetResolver(COLUMN_TEXT.sold)
    surface.sold.head = math.ceil(UI.TextWidth(probe, 0) + 2 * themeSpace("sm", 4))
    -- A task row's cell holds its share of the bags too ("24 of 40").
    for _, column in ipairs(QUEUE_COLUMNS) do
        if column.key == "have" then
            local counts = surface.countProbe()
            counts:SetUntrusted(BBB.FormatLabel("AUC_HAVE_SHARE", "%d of %d", 99, 999))
            local need = math.ceil(UI.TextWidth(counts, 0) + 2 * themeSpace("sm", 4))
            if need > column.width then column.width = need end
        end
    end
    local rowWords, ownWords = badgeWidth(ROW_BADGE), badgeWidth(surface.ownWide())
    -- A last column needs only what its badge draws; the names get the rest.
    local ownDrawn, rowDrawn = badgeWidth(OWN_STATUS_BADGE, true), badgeWidth(ROW_BADGE, true)
    for _, spec in ipairs({ { QUEUE_COMPACT_COLUMNS, "state", rowWords, true, rowDrawn },
        { QUEUE_COLUMNS, "state", rowDrawn, true, rowDrawn },
        { MY_COMPACT_COLUMNS, "status", ownDrawn, true, ownDrawn },
        { MY_COLUMNS, "status", ownWords, false } }) do
        for _, column in ipairs(spec[1]) do
            if column.key == spec[2] and spec[3] ~= nil then
                column._floor = column._floor or column.width
                probe:SetResolver(COLUMN_TEXT[spec[2]])
                local head = math.ceil(UI.TextWidth(probe, 0) + 2 * themeSpace("sm", 4))
                local need = math.max(spec[3], head)
                -- The ceiling limits the padding and the head, never the badge's word.
                column.width = spec[4] and math.max(spec[5] or 0, math.min(column._floor, need))
                    or math.max(column._floor, need)
            end
        end
    end
    -- Price from stops at its widest line, and the item takes what is left.
    local _, whole = surface.sourceLines()
    local _, widest = surface.widestLine(whole)
    if widest ~= nil then
        for _, column in ipairs(QUEUE_COLUMNS) do
            if column.key == "source" then
                column.maxWidth = math.ceil(widest + 2 * themeSpace("xs", 2))
            end
        end
    end
    return true
end

-- The row cache accepts only declared keys.
local QUEUE_CACHE_KEYS = {}
for _, column in ipairs(QUEUE_COLUMNS) do QUEUE_CACHE_KEYS[#QUEUE_CACHE_KEYS + 1] = column end
-- The second line and its shorter forms, the source cell's shorter forms, and those forms at the
-- widest age.
for _, key in ipairs({ "sub", "sub2", "sub3", "sub4", "sub5", "subSource", "sourceTag",
    "source2", "source3", "source4", "sourceWide", "sourceTagWide", "source2Wide", "source3Wide",
    "source4Wide", "sourceScanWide", "sold", "subNoSold" }) do
    QUEUE_CACHE_KEYS[#QUEUE_CACHE_KEYS + 1] = { key = key }
end

-- Tried in order when a row's second line is too wide. The last is the row's short reason, because
-- a whole sentence would be cut in the middle of a word.
local SUB_SHORTER = { "subNoSold", "sub2", "sub3", "sub4", "sub5" }

-- The shortest lead a row has, where its reason has a short form: the task-list mark
-- and "neutral auction house" for a row the choke refused at a neutral house, "posting
-- paused" for one posting is switched off for, "no searches left" for a row the visit's
-- spent budget holds; that he pays more, for a row a vendor pays more for once the house took its cut.
-- nil for every other row, whose lead alone is its shortest form.
function surface.shortLead(model, tag)
    if type(model) ~= "table" then return nil end
    local short = nil
    if model.state == "blocked" and model.neutralHouse == true then
        short = label("AUC_SUB_NEUTRAL_HOUSE", "neutral auction house")
    elseif model.state == "blocked" and model.reason == "adapter_disabled" then
        short = label("AUC_SUB_POSTING_PAUSED", "posting paused")
    elseif model.state == "deferred" and model.reason == "budget_spent" then
        short = label("AUC_SUB_NO_SEARCHES", "no searches left")
    elseif underFloorFigure(model) ~= nil
        or type(model.skip or model.held) == "table" and (model.skip or model.held).vendorCopper ~= nil then
        short = select(3, figureSource(model))
    end
    if short == nil then return nil end
    if tag ~= nil and tag ~= "" then return metaText(tag, short) end
    return short
end

-- And the legacy list's Price from cell's, in the order it gives words up. A task-list
-- row keeps its mark while its age still stands beside it (the words for what the figure
-- was measured off go first), then the line without the mark; an estimate's line then keeps
-- its source with a bare age ("min buyout · 59 m ago", Retail and WoW Forever) and ends on
-- its own age sentence; a row under its min price that shows the figure keeps its source
-- beside why, then why alone. The pane's names give up their heads before a line gives up
-- its source (SOURCE_KEEP_WIDE, surface.paneSet), which the age sentence of a scan still names.
surface.SOURCE_SHORTER = { "sourceTag", "source2", "source3", "source4" }
surface.SOURCE_SHORTER_WIDE = { "sourceTagWide", "source2Wide", "source3Wide", "source4Wide" }
surface.SOURCE_KEEP_WIDE = { "sourceTagWide", "source2Wide", "source3Wide", "sourceScanWide" }

local function newQueueCache()
    if type(UI.RowCache) ~= "function" then return nil end
    return UI.RowCache(QUEUE_CACHE_KEYS)
end

local function quantityText(stackSize, numStacks)
    local size = math.floor(tonumber(stackSize) or 0)
    -- A typed count with none left to post (AHPost.lua resolveLocalShape).
    if tonumber(numStacks) == 0 then size = 0 end
    -- One stack is a bare number, which needs no translation.
    if (tonumber(numStacks) or 1) <= 1 then return tostring(size) end
    return BBB.FormatLabel("AUC_QTY_STACKS", "%d (×%d)", size, numStacks)
end

-- A constant, because `bind` runs for every row on each scroll step.
local QUEUE_TEXT_CELLS = { "have", "qty", "duration", "sold" }

local queueProvider = {
    columns = QUEUE_COLUMNS,
    cache = newQueueCache(),
    rows = {},
    memo = {},
    memoCount = 0,
    -- Read once per refill, because it is a client call.
    deposit = nil,
    depositWhy = nil,
}

function queueProvider:count() return #self.rows end

function queueProvider:idFor(index)
    local row = self.rows[index]
    return row and row.taskUid or nil
end

function surface.rowBadge(model)
    local key = rowBadgeKey(model, surface.postingOff, surface.queueRunning, surface.away,
        surface.searchesSpent)
    return ROW_BADGE[key] or ROW_BADGE.deferred
end

function queueProvider:bind(row, index)
    local cells = row.cells
    local model = self.rows[index]
    if type(cells) ~= "table" or model == nil then return end
    surface.bindItem(cells.item, model)
    for _, key in ipairs(QUEUE_TEXT_CELLS) do
        local cell = cells[key]
        if cell ~= nil and type(cell.SetUntrusted) == "function" then
            cell:SetUntrusted(self.cache:Get(index, key) or "")
        end
    end
    -- The cell takes the longest form that fits whole, so that an age is never cut.
    local sourceCell = cells.source
    if sourceCell ~= nil and type(sourceCell.SetUntrusted) == "function" then
        local full = self.cache:Get(index, "source") or ""
        local width = widthOf(sourceCell)
        if row._srcFull ~= full or row._srcWidth ~= width or row._srcShown == nil then
            local shown = full
            sourceCell:SetUntrusted(full)
            if width > 0 and UI.TextWidth(sourceCell, 0) > width then
                for _, shorter in ipairs(surface.SOURCE_SHORTER) do
                    local text = self.cache:Get(index, shorter) or ""
                    if text ~= "" and text ~= shown then
                        shown = text
                        sourceCell:SetUntrusted(text)
                        if UI.TextWidth(sourceCell, 0) <= width then break end
                    end
                end
            end
            row._srcFull, row._srcWidth, row._srcShown = full, width, shown
        else
            sourceCell:SetUntrusted(row._srcShown)
        end
    end
    if cells.state ~= nil and type(cells.state.SetState) == "function" then
        local badge = surface.rowBadge(model)
        -- The last argument names the kit status whose mark the word wears.
        cells.state:SetState(badge[1], badge[2], nil, badge[3])
    end
    local subline = row.subline
    if subline ~= nil and type(subline.SetUntrusted) == "function" then
        local key = self.sublineKey or "sub"
        local full = self.cache:Get(index, key) or ""
        -- Drops whole parts, the least needed first, and never cuts one.
        local width = widthOf(subline)
        if row._subFull ~= full or row._subWidth ~= width or row._subShown == nil then
            local shown = full
            subline:SetUntrusted(full)
            if key == "sub" and width > 0 and UI.TextWidth(subline, 0) > width then
                for _, shorter in ipairs(SUB_SHORTER) do
                    local text = self.cache:Get(index, shorter) or ""
                    if text ~= "" and text ~= shown then
                        shown = text
                        subline:SetUntrusted(text)
                        if UI.TextWidth(subline, 0) <= width then break end
                    end
                end
            end
            row._subFull, row._subWidth, row._subShown = full, width, shown
        else
            subline:SetUntrusted(row._subShown)
        end
    end
    -- The live figure, else the estimate. The source column or the second line says which it is.
    local unit, total = self:figures(model)
    if cells.unit ~= nil and type(cells.unit.SetCopper) == "function" then
        cells.unit:SetCopper(unit)
    end
    if cells.total ~= nil and type(cells.total.SetCopper) == "function" then
        cells.total:SetCopper(total)
    end
end

local compactProvider = setmetatable({ columns = QUEUE_COMPACT_COLUMNS, sublineKey = "sub" },
    { __index = queueProvider })

-- The window names each figure's source on the row's second line: a translated source and its age
-- outgrow any column left for them.
local QUEUE_WINDOW_COLUMNS = {}
for _, column in ipairs(QUEUE_COLUMNS) do
    if column.key ~= "source" then QUEUE_WINDOW_COLUMNS[#QUEUE_WINDOW_COLUMNS + 1] = column end
end

local windowProvider = setmetatable({ columns = QUEUE_WINDOW_COLUMNS,
    sublineKey = "subSource" }, { __index = queueProvider })

-- The list inside the auction house's own frame, which has one fixed width. When it is tight, Price
-- from falls back to shorter lines, then names lose their beginning but never their version's
-- words, then In bags drops. The duration is left out from the start. Ages are measured at their
-- widest, so that time passing moves nothing.
surface.pane = { columns = {}, base = {}, none = {}, head = {},
    own = { item = true, have = true, qty = true, unit = true, total = true, source = true,
        state = true } }

-- Asked at every paint, because one content tree serves every mount.
function surface.inPane(view)
    return view.kind == "dock" and call(view.host, "Mode") == "pane"
end

for _, column in ipairs(QUEUE_COLUMNS) do
    if surface.pane.own[column.key] then
        local copy = {}
        for key, value in pairs(column) do copy[key] = value end
        surface.pane[column.key], surface.pane.base[column.key] = copy, column
        column = copy
    end
    if column.key ~= "duration" then surface.pane.columns[#surface.pane.columns + 1] = column end
end
surface.pane.have.dropOrder = 2
-- State gives up its spare room before Price from gives up words.
surface.pane.state.shrinksFirst = true
surface.pane.unit.figures = function() return surface.paneMost(1) end
surface.pane.total.figures = function() return surface.paneMost(2) end
surface.pane.source.flex = nil
surface.pane.source.sample = function(measure)
    return surface.paneWidest("sourceWide", measure)
end
surface.pane.sourceFloor = function(measure)
    return surface.paneWidest("sourceWide", measure, surface.SOURCE_SHORTER_WIDE)
end
-- The least width at which every row still names its figure's source.
surface.pane.sourceKeep = function(measure)
    return surface.paneWidest("sourceWide", measure, surface.SOURCE_KEEP_WIDE)
end
surface.pane.source.floorSample = surface.pane.sourceFloor
surface.pane.provider = setmetatable({ columns = surface.pane.columns },
    { __index = queueProvider })

-- The estimated sales a day (Retail and WoW Forever), for display only: no price, state, order or
-- press reads it. Whether it gets a column is decided once a visit, so that an estimate arriving
-- later moves nothing. Without a column, the row's hover says it, and in the dock the row's second
-- line.
surface.sold = { floor = 44, window = {}, pane = {}, paneColumn = {}, SAMPLE = "~99,999" }
surface.sold.column = { key = "sold", cell = "text", titleId = "SOLD", width = surface.sold.floor,
    priority = 11, sortable = false, justify = "RIGHT", figure = true, yields = true }
for key, value in pairs(surface.sold.column) do surface.sold.paneColumn[key] = value end
surface.sold.paneColumn.priority, surface.sold.paneColumn.dropOrder = nil, 1
for _, pair in ipairs({ { QUEUE_WINDOW_COLUMNS, surface.sold.window, surface.sold.column },
    { surface.pane.columns, surface.sold.pane, surface.sold.paneColumn } }) do
    for _, column in ipairs(pair[1]) do
        pair[2][#pair[2] + 1] = column
        if column.key == "qty" then pair[2][#pair[2] + 1] = pair[3] end
    end
end

-- IN BAGS STANDS ONLY WHERE IT SAYS SOMETHING (Retail and WoW Forever): where some row posts
-- fewer than the bags hold, or a task list's row still means to post more than they do. On any
-- other bag it repeats Qty, and the names have its room. Once it stands it stays for the visit, so
-- a post or a count set back moves the columns no second time.
surface.bare = {}
for name, columns in pairs({ window = QUEUE_WINDOW_COLUMNS, windowSold = surface.sold.window,
    pane = surface.pane.columns, paneSold = surface.sold.pane }) do
    local out = {}
    for _, column in ipairs(columns) do
        if column.key ~= "have" then out[#out + 1] = column end
    end
    surface.bare[name] = out
end
surface.pane.full = surface.pane.columns

-- The window's sets without it: whole, without Duration, and without Total too (surface.windowBare).
surface.bare.sets = { surface.bare.window, {}, {} }
for _, column in ipairs(surface.bare.window) do
    if column.key ~= "duration" then
        table.insert(surface.bare.sets[2], column)
        if column.key ~= "total" then table.insert(surface.bare.sets[3], column) end
    end
end

function surface.haveSays()
    if surface.haveStands or ask("AHPostRetailOrForever") ~= true then return true end
    for _, model in ipairs(queueProvider.allRows or queueProvider.rows) do
        local have, posts = tonumber(model.bagShare), tonumber(model.leftQty)
        -- Until the game has said whether an item is a commodity its row is sized a stack at a time.
        local says = model.commodity ~= nil and have ~= nil and posts ~= nil and have > posts
        if model.source == "plan" and have ~= nil then
            -- A task shown away from the house has no stack shape: its own count stands for it.
            if (tonumber(model.stackSize) or 0) <= 0 then posts = tonumber(model.qty) end
            says = (tonumber(model.bagTotal) or 0) > have or (posts or 0) > have
        end
        if says then
            surface.haveStands = true
            return true
        end
    end
    return false
end

-- `named` leaves off the mark that shows it is an estimate, for use beside the full term.
function surface.soldCell(model, named)
    if type(model) ~= "table" or type(model.salesQuote) ~= "table" then return "" end
    local text = ask("SoldPerDayCell", model.salesQuote, named == true or nil)
    return type(text) == "string" and text or ""
end

-- A new visit or a change in Settings starts the decision afresh.
function surface.soldState()
    surface.sold.state = surface.sold.state or { decided = {} }
    return surface.sold.state
end

-- Whether this visit's lists may lay the column: on Retail or WoW Forever, the kill switch and
-- the Sold per day switch on, not at a WoW Forever goblin house, where no row has an estimate
-- (AHPost.lua steps.salesQuoteFor), and the market's held prices carrying the estimate at all,
-- asked of the price source once a visit and never read off a row.
function surface.soldShown()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or ask("AHPostRetailOrForever") ~= true
        or ask("Preference", "tooltip.sold") ~= true
        or (ask("GetGameVersion") == "forever" and ask("IsNeutralAuctionHouse") == true) then
        return false
    end
    local state = surface.soldState()
    if state.held == nil then state.held = ask("SalesEstimatesHeld") == true end
    return state.held
end

-- Wide enough for a five-digit estimate, then fixed until a list decides again.
function surface.soldWidth()
    local probe, cache = columnProbe(), queueProvider.cache
    local wide = math.max(surface.sold.head or 0, surface.sold.floor)
    local texts = { surface.sold.SAMPLE }
    if cache ~= nil then
        for index = 1, #queueProvider.rows do texts[#texts + 1] = cache:Get(index, "sold") or "" end
    end
    if probe then
        for _, text in ipairs(texts) do
            if text ~= "" then
                probe:SetUntrusted(text)
                wide = math.max(wide, math.ceil(UI.TextWidth(probe, 0) + 2 * themeSpace("sm", 4)))
            end
        end
    end
    surface.sold.column.width, surface.sold.paneColumn.width = wide, wide
    return wide
end

-- Whether the item column still gets `need` once the column is added. `floor` is the item's least
-- width in the set.
function surface.soldFits(base, columns, width, need, floor)
    local okBase, without = pcall(UI.ListMoneyNeeds, base)
    local okSold, with = pcall(UI.ListMoneyNeeds, columns)
    if not (okBase and okSold) or type(without) ~= "table" or type(with) ~= "table"
        or type(without.at) ~= "table" or type(with.at) ~= "table" then
        return false
    end
    local form = (tonumber(without.at[1]) or math.huge) <= width and 1 or 2
    local least = tonumber(with.at[form])
    return least ~= nil and width - least + floor >= math.max(need, floor)
end

-- Asks `fits` with every column at its full width, so that the estimate never costs another column
-- its words.
function surface.soldFitsWhole(columns, fits)
    local held = {}
    for _, column in ipairs(columns) do held[column] = column.floorSample end
    for column in pairs(held) do column.floorSample = nil end
    local ok, answer = pcall(fits)
    for column, sample in pairs(held) do column.floorSample = sample end
    return ok and answer == true
end

-- Asks the list itself, which may have dropped the column.
function surface.soldListed(provider)
    for _, view in ipairs(views) do
        local list = view.queuePane and view.queuePane.list
        if list ~= nil and call(list, "Provider") == provider and call(list, "IsVisible") == true
            and call(list, "ColumnShown", "sold") == true then
            return true
        end
    end
    return false
end

-- Whether every row has its name yet; without names there is nothing to measure.
function surface.soldReady(rows)
    if #rows == 0 then return false end
    for _, model in ipairs(rows) do
        local name = surface.versionName(model) or UI.ItemName(model.itemId)
        if type(name) ~= "string" or name == "" then return false end
    end
    return true
end

-- What a decision about a list's columns holds for: its width and the cells' text size.
function surface.laidKey(width)
    local size = nil
    local probe = columnProbe()
    if probe and type(probe.GetFont) == "function" then
        local ok, _, named = pcall(probe.GetFont, probe)
        if ok then size = named end
    end
    return tostring(width) .. "\1" .. tostring(size)
end

-- Decided once for each visit, width and text size. Later rows can only take the column away again,
-- never bring it back.
function surface.soldDecided(mount, width, decide, ready)
    if width <= 0 then return false end
    local key = surface.laidKey(width)
    local decided = surface.soldState().decided
    local held = decided[mount]
    if held == nil or held.key ~= key then
        if not ready then return false end
        surface.soldWidth()
        held = { key = key, stands = decide() == true, width = surface.sold.column.width }
        decided[mount] = held
    elseif held.stands and decide() ~= true then
        held.stands = false
    end
    surface.sold.column.width, surface.sold.paneColumn.width = held.width, held.width
    return held.stands
end

-- THE NAMES HAVE THE ROOM IN BAGS LEFT in the window's list too, which a narrow one would hand to
-- Total and a wider one to Duration, more of a name each than In bags took: either stands only beside
-- whole names, or where the list has room for it beside In bags as well. One given up stays away for
-- the visit, at this width and text size, so a row that leaves moves no column.
function surface.windowBare(list, width)
    local sets, rows = surface.bare.sets, queueProvider.rows
    local need = width > 0 and surface.nameNeed(rows) or 0
    local state, key = surface.soldState(), surface.laidKey(width)
    if state.bareKey ~= key then state.bareKey, state.bareSet, state.bareNeed = key, 1, 0 end
    if need <= state.bareNeed then return sets[state.bareSet] end
    local place, beside = state.bareSet, nil
    while place < #sets do
        local shown, widths = UI.ListShownFor(list, sets[place])
        if shown == nil or (widths.item or 0) >= need then break end
        beside = beside or UI.ListShownFor(list, QUEUE_WINDOW_COLUMNS)
        if (beside.total or not shown.total) and (beside.duration or not shown.duration) then break end
        place = place + 1
    end
    if surface.soldReady(rows) then state.bareSet, state.bareNeed = place, need end
    return sets[place]
end

function surface.windowFor(view)
    local list = view.queuePane and view.queuePane.list
    local width = tonumber(call(list, "LaidWidth")) or widthOf(list)
    local says = surface.haveSays()
    local base = says and QUEUE_WINDOW_COLUMNS or surface.windowBare(list, width)
    local sold = says and surface.sold.window or surface.bare.windowSold
    local columns = base
    if surface.soldShown() and (says or base == surface.bare.window) then
        local stands = surface.soldDecided("window", width, function()
            return surface.soldFitsWhole(base, function()
                return surface.soldFits(base, sold, width, surface.nameNeed(queueProvider.rows),
                    tonumber(base[1].min) or 0)
            end)
        end, surface.soldReady(queueProvider.rows))
        if stands then columns = sold end
    end
    windowProvider.columns = columns
    return windowProvider
end

-- `k` is 1 for the unit, 2 for the total.
function surface.paneMost(k)
    local most = nil
    for _, model in ipairs(queueProvider.rows) do
        local figure = tonumber((select(k, queueProvider:figures(model))))
        if figure ~= nil and (most == nil or figure > most) then most = figure end
    end
    return most
end

-- With `forms`, each row counts with the narrowest of its forms.
function surface.paneWidest(key, measure, forms)
    local cache, best, widest = queueProvider.cache, nil, -1
    if cache == nil then return nil end
    for index = 1, #queueProvider.rows do
        local line = cache:Get(index, key) or ""
        local width = line ~= "" and measure(line) or 0
        for _, shorter in ipairs(forms or surface.pane.none) do
            local text = cache:Get(index, shorter) or ""
            local w = text ~= "" and measure(text) or nil
            if w ~= nil and (line == "" or w < width) then line, width = text, w end
        end
        if line ~= "" and width > widest then best, widest = line, width end
    end
    return best
end

-- What the item column gets with the others at their least width and the first `k` columns dropped,
-- in the money form that needs less.
function surface.paneRoom(width, k)
    local ok, needs = pcall(UI.ListMoneyNeeds, surface.pane.columns)
    local at = ok and type(needs) == "table" and needs.at or nil
    if type(at) ~= "table" then return nil end
    local least = math.min(tonumber(at[2 * k + 1]) or math.huge,
        tonumber(at[2 * k + 2]) or math.huge)
    if least == math.huge then return nil end
    return math.floor(width - least + 1)
end

-- How much of a name's beginning stays beside its version's words.
UI.AUCTIONING_HEAD_LEAST = 24

-- On Retail and WoW Forever the pane's measures only grow during a visit, so that a shorter figure
-- or line moves no column. A new visit, width or text size starts afresh.
function surface.paneHoldFor(width, fresh)
    if ask("AHPostRetailOrForever") ~= true then
        surface.paneHold = nil
        return nil
    end
    local key = surface.laidKey(width)
    local hold = surface.paneHold
    if fresh or hold == nil or hold.key ~= key then
        hold = { key = key, measures = {} }
        surface.paneHold = hold
    end
    return hold
end

-- The pane's columns for its present rows, and whether every name stands whole. The held measures
-- must never cost a column that the present rows leave room for, so where they do, the ones that
-- cost it are given up.
function surface.paneBaseFor(view)
    local list = view.queuePane and view.queuePane.list
    local width = tonumber(call(list, "LaidWidth")) or widthOf(list)
    local hold = surface.paneHoldFor(width)
    local names = surface.paneSet(width, hold)
    if hold == nil then return surface.pane.provider, names end
    names = surface.paneCut(list, width, hold, names)
    local held = UI.ListShownFor(list, surface.pane.columns)
    if type(held) ~= "table" then return surface.pane.provider, names end
    local whole = true
    for _, column in ipairs(surface.pane.columns) do
        if not held[column.key] then whole = false end
    end
    if whole then return surface.pane.provider, names end
    surface.paneCut(list, width, nil, surface.paneSet(width, nil))
    local live = UI.ListShownFor(list, surface.pane.columns)
    -- If only In bags is lost, just the names are measured again, and only kept if that brings it
    -- back. For any other column everything is measured afresh, except how far Price from has been
    -- cut.
    local cut = tonumber(hold.cut) or 0
    local costs = nil
    for key in pairs(type(live) == "table" and live or surface.pane.none) do
        if not held[key] then costs = (key ~= "have" or costs == "column") and "column" or "have" end
    end
    if costs == "column" then
        local every = hold.every
        hold = surface.paneHoldFor(width, true)
        hold.every = every
        if cut > 0 then hold.cut = cut end
    elseif costs == "have" then
        local need, keep, was = hold.need, hold.keep, hold.cut
        hold.need, hold.keep = nil, nil
        surface.paneCut(list, width, hold, surface.paneSet(width, hold))
        local back = UI.ListShownFor(list, surface.pane.columns)
        if not (type(back) == "table" and back.have) then
            hold.need, hold.keep, hold.cut = need, keep, was
        end
    end
    return surface.pane.provider, surface.paneCut(list, width, hold, surface.paneSet(width, hold))
end

-- A ROW'S PRICE FROM LINE NEVER COSTS A FIGURE (Retail and WoW Forever): where the bags list
-- would drop Qty, Unit or Total with every line whole, Price from gives way first. Once In bags
-- has gone and the names have given what they can (surface.paneCut), it may narrow to its caption,
-- its line cut and whole on the row's hover (the kit's cut text), while State keeps the width of
-- every word it says, so a row changing its line or its state moves no column (level 1). Where a
-- figure still would not stand, State gives the room past its rows' words as well (level 2).
-- Decided for the list as a whole, and once a visit: a hold keeps the deepest level it reached
-- (`hold.cut`). With no hold (`hold` nil) it is asked of the live measures.
surface.PANE_FIGURES = { "qty", "unit", "total" }

-- The set with every Price from line whole and State at its rows' words, or at the widest word it can
-- say where the names are held beside that (`pane.stateWide`): what the names are measured beside
-- (surface.paneSet), and what the cut is asked of.
function surface.paneWhole()
    local pane = surface.pane
    pane.source.shrinksAfterDrops, pane.source.minWidth = nil, nil
    pane.state.floorSample = not pane.stateWide and pane.base.state.floorSample or nil
end

function surface.paneCutTo(level)
    local pane = surface.pane
    surface.paneWhole()
    if level < 1 then return end
    pane.source.shrinksAfterDrops, pane.source.minWidth = 2, surface.paneCutFloor()
    pane.state.floorSample = level > 1 and pane.base.state.floorSample or nil
end

-- `every` measures State at its widest possible word, because any row's state can change.
function surface.paneLosesFigure(list, every)
    local state = surface.pane.state
    local floor = state.floorSample
    if every then state.floorSample = nil end
    local ok, shown = pcall(UI.ListShownFor, list, surface.pane.columns)
    state.floorSample = floor
    if not ok or type(shown) ~= "table" then return false end
    for _, key in ipairs(surface.PANE_FIGURES) do
        if not shown[key] then return true end
    end
    return false
end

-- With `whole` names, nothing could give room to a wider State word later, so the cut is decided
-- against the widest one now. Else a state changing mid-visit would move the columns. The first
-- paint with rows decides.
--
-- No line is cut while a name can give: where that State costs a figure and In bags has already
-- gone, the names are measured beside it too for the rest of the visit (`hold.stateWide`). Answers
-- whether every name stands whole then.
function surface.paneCut(list, width, hold, whole)
    local pane = surface.pane
    local level = hold ~= nil and tonumber(hold.cut) or 0
    local every = whole == true
    if hold ~= nil and #queueProvider.rows > 0 then
        if hold.every == nil then hold.every = every end
        every = hold.every
    end
    surface.paneCutTo(level)
    while level < 2 and surface.paneLosesFigure(list, level == 0 and every) do
        if level == 0 and hold ~= nil and whole and not pane.stateWide and pane.columns ~= pane.full then
            hold.stateWide = true
            whole = surface.paneSet(width, hold)
        else
            level = level + 1
            surface.paneCutTo(level)
        end
    end
    if hold ~= nil and level > (tonumber(hold.cut) or 0) and #queueProvider.rows > 0 then
        hold.cut = level
    end
    return whole
end

-- Its head's width, or its widest shortest line where that is less.
function surface.paneCutFloor()
    local probe = columnProbe()
    if not probe then return nil end
    local function measure(text)
        probe:SetUntrusted(text)
        return UI.TextWidth(probe, 0)
    end
    probe:SetResolver(COLUMN_TEXT.source)
    local least = UI.TextWidth(probe, 0)
    local line = surface.pane.sourceFloor(measure)
    if type(line) == "string" and line ~= "" then least = math.min(least, measure(line)) end
    return least > 0 and math.floor(least) or nil
end

-- Fits the pane's columns to its rows at `width`, and answers whether every name stands whole.
function surface.paneSet(width, hold)
    local pane = surface.pane
    pane.stateWide = hold ~= nil and hold.stateWide and pane.columns ~= pane.full
    surface.paneWhole()
    local item, base = pane.item, pane.base.item.min
    -- The counts are padded as `sizeCountColumns` pads them.
    pane.source.maxWidth = pane.base.source.maxWidth
    pane.state.width = pane.base.state.width
    local probe, cache = columnProbe(), queueProvider.cache
    local counts = surface.countProbe()
    for _, key in ipairs(surface.COUNT_CELLS) do
        local wide = pane.head[key] or pane.base[key].width
        if counts and cache ~= nil then
            for index = 1, #queueProvider.rows do
                counts:SetUntrusted(cache:Get(index, key) or "")
                wide = math.max(wide, math.ceil(UI.TextWidth(counts, 0) + 2 * themeSpace("sm", 4)))
            end
        end
        if hold ~= nil then
            wide = math.max(wide, hold[key] or 0)
            hold[key] = wide
        end
        pane[key].width = wide
    end
    local measures = hold and hold.measures or nil
    for _, key in ipairs({ "unit", "total", "source", "state" }) do pane[key].hold = measures end
    item.min = base
    pane.source.floorSample = pane.sourceFloor
    -- Held as well, so that a row that leaves moves no column.
    local rows = queueProvider.rows
    local need, keepNeed = surface.nameNeed(rows), surface.nameNeed(rows, true)
    if hold ~= nil then
        need, keepNeed = math.max(need, hold.need or 0), math.max(keepNeed, hold.keep or 0)
        hold.need, hold.keep = need, keepNeed
    end
    if width <= 0 or need <= base or type(UI.ListMoneyNeeds) ~= "function" then
        -- The names need little, so Price from gets the rest.
        if width > 0 and need > 0 and probe then
            probe:SetResolver(COLUMN_TEXT.item)
            item.min = math.max(need, math.ceil(UI.TextWidth(probe, 0) + 2 * themeSpace("sm", 4)))
        end
        return true
    end
    item.min = 1
    pane.source.floorSample = nil
    local whole = surface.paneRoom(width, 0)
    -- Measured on a copy, so that a width only tried out is not held.
    local scratch = nil
    if measures ~= nil then
        scratch = {}
        for slot, value in pairs(measures) do scratch[slot] = value end
    end
    pane.source.floorSample, pane.source.hold = pane.sourceKeep, scratch
    local kept = surface.paneRoom(width, 0)
    pane.source.floorSample, pane.source.hold = pane.sourceFloor, measures
    local room = surface.paneRoom(width, 0)
    local keep = math.max(base, math.min(need, keepNeed))
    -- What the names have once In bags has dropped, where it stands at all (surface.haveSays).
    local dropped = pane.columns == pane.full and surface.paneRoom(width, 1) or nil
    if whole ~= nil and whole >= need then
        item.min = need
        return true
    elseif kept ~= nil and kept >= keep then
        -- Every line keeps its source, and every name at least its version's words.
        pane.source.floorSample = pane.sourceKeep
        item.min = math.min(need, kept)
        return kept >= need
    elseif room ~= nil and room >= keep then
        if keepNeed < need and room < need and (dropped or 0) >= need then
            item.min = need
            return false
        end
        item.min = math.min(need, room)
        return room >= need
    else
        item.min = math.max(base, math.min(need, dropped or room or base))
    end
    return false
end

function surface.paneQueueFor(view)
    local says = surface.haveSays()
    surface.pane.columns = says and surface.pane.full or surface.bare.pane
    local sold = says and surface.sold.pane or surface.bare.paneSold
    local provider, whole = surface.paneBaseFor(view)
    local pane, columns = surface.pane, surface.pane.columns
    local list = view.queuePane and view.queuePane.list
    local width = tonumber(call(list, "LaidWidth")) or widthOf(list)
    -- The list has no width yet; `surface.paneRefit` works this out again once it has.
    view.paneUnlaid = width <= 0 or nil
    if surface.soldShown() then
        local stands = surface.soldDecided("pane", width, function()
            return whole and surface.soldFitsWhole(pane.columns, function()
                return surface.soldFits(pane.columns, sold, width, 0, pane.item.min)
            end)
        end, surface.soldReady(queueProvider.rows))
        if stands then columns = sold end
    end
    provider.columns = columns
    return provider
end

-- The width for the widest name and its icon, 0 for none. With `keep`, a version's name counts only
-- its version's words and a short beginning.
function surface.nameNeed(models, keep)
    local probe, widest = columnProbe(), 0
    if not probe then return 0 end
    for _, model in ipairs(models) do
        local name = surface.versionName(model) or UI.ItemName(model.itemId)
        if type(name) == "string" and name ~= "" then
            local head, extra = keep and UI.ItemName(model.itemId) or nil, 0
            if type(head) == "string" and head ~= "" and #name > #head
                and name:sub(1, #head) == head then
                name, extra = name:sub(#head + 1), UI.AUCTIONING_HEAD_LEAST
            end
            probe:SetUntrusted(name)
            local w = UI.TextWidth(probe, 0) + extra
            if w > widest then widest = w end
        end
    end
    if widest <= 0 then return 0 end
    return math.ceil(widest + (tonumber(UI.LIST_ICON_SIZE) or 16) + themeSpace("sm", 4)
        + themeSpace("xs", 2))
end

-- The pane shares its spare room between the columns, two parts to the item, so that the figures
-- are not packed at the right edge. The status takes what an age needs from the item's spare room.
surface.myPane = { columns = {}, base = {}, share = { item = 2, timeLeft = 1, status = 1 } }
for index, column in ipairs(MY_COLUMNS) do
    if surface.myPane.share[column.key] then
        local copy = {}
        for key, value in pairs(column) do copy[key] = value end
        copy.flex = surface.myPane.share[column.key]
        surface.myPane[column.key], surface.myPane.base[column.key] = copy, column
        column = copy
    end
    surface.myPane.columns[index] = column
end
surface.myPane.statusBase = surface.myPane.base.status
surface.myPane.provider = setmetatable({ columns = surface.myPane.columns },
    { __index = myProvider })

function surface.myPaneFor(view)
    local own = surface.myPane
    local status, item = own.status, own.item
    status.width = own.statusBase.width
    own.timeLeft.width = own.base.timeLeft.width
    local base = own.base.item.min or 0
    item.min = base
    local list = view.myPane and view.myPane.list
    local width = tonumber(call(list, "LaidWidth")) or widthOf(list)
    local name = math.max(surface.nameNeed(myProvider.rows), base)
    local held = false
    for _, model in ipairs(myProvider.rows) do
        if model.status == "lowest" and (model.held ~= nil or model.checkedAt ~= nil) then
            held = true
        end
    end
    if held and probes.badge then
        -- The form with "updated" is tried first.
        local was = status.width
        for _, updated in ipairs({ true, false }) do
            local widest = 0
            for _, seconds in ipairs({ 59 * 60, 23 * 3600, 6 * 86400 }) do
                probes.badge:SetUntrusted(surface.lowestAgedText(seconds, updated) or "")
                widest = math.max(widest, UI.TextWidth(probes.badge, 0))
            end
            local need = math.ceil((tonumber(UI.BADGE_GLYPH_SLOT) or 12) + themeSpace("xs", 2)
                + widest)
            if need <= was then break end
            status.width = need
            if width > 0 and declaredListWidth(own.columns) - base + name <= width then break end
            status.width = was
        end
    end
    -- The spare room is shared only after the widest name has its place.
    if width > 0 then
        item.min = math.max(base, math.min(name, width - declaredListWidth(own.columns) + base))
    end
    return own.provider
end

-- "wide" also covers a dock mount that has no layout yet.
local function listShape(view)
    if view.mode == "compact" then return "compact" end
    if view.mode == "wide" or view.kind ~= "window" then return "wide" end
    return "window"
end

-- A bags row whose good came back from the auction house (AHPost.lua steps.markReturned): how many of
-- its auctions nobody bought, where the player's own record counts two or more (BBB:AuctionsCameBack),
-- else when it came back. Nil for any other row.
function surface.cameBackText(model)
    local at = type(model) == "table" and tonumber(model.returnedAt) or nil
    if at == nil then return nil end
    local counts = ask("AuctionsCameBack", model.itemId, model.link)
    local back = type(counts) == "table" and tonumber(counts.back) or 0
    local sold = back >= 2 and tonumber(counts.sold) or nil
    if sold == 0 then
        return BBB.FormatLabel("AUC_CAME_BACK_NONE_SOLD", "%d auctions came back, none sold", back)
    elseif sold ~= nil then
        return BBB.FormatLabel("AUC_CAME_BACK_SOLD", "%d auctions came back, %d sold", back, sold)
    end
    return BBB.FormatLabel("AUC_CAME_BACK", "Came back %s", (sinceWords(at)))
end

-- The estimate stands here only where neither a column nor the item's own tooltip says it.
function queueProvider:hoverLines(_, index, write)
    -- Another stack of this item is locked, which blocks the row. Say how to get past it.
    local model = self.rows[index]
    if type(model) == "table" and model.state == "blocked" and model.reason == "player_locked"
        and model.sentence == label("ITEM_LOCK_OTHER_STACK",
            "Another stack is locked.") then
        write:Text(label("ITEM_LOCK_OTHER_STACK_TIP", "Bank the locked stack to post the rest."))
    end
    local back = surface.cameBackText(model)
    if back ~= nil then write:Text(back) end
    local min = surface.underMinCopper(model)
    if min ~= nil then write:Pair(label("AUC_RULES_FLOOR", "Min price"), surface.coins(min)) end
    if surface.soldListed(self) then return end
    if ask("Preference", "tooltip") == true then return end
    local text = surface.soldCell(self.rows[index], true)
    if text ~= "" then write:Pair(surface.soldTerm(), text) end
end

function queueProvider:figures(model)
    -- The figure that fell under the min price, without a total, because nothing posts at it.
    local under = underFloorFigure(model)
    if under ~= nil then return under, nil end
    -- No press would post at this row's estimate, so the cells stay empty.
    if model.state == "skipped" and model.reason == BBB.AH_SKIP_REASON_BELOW_MIN then
        return nil, nil
    end
    local live = type(model.live) == "table" and model.live or nil
    local unit, total
    if live ~= nil and live.unitCopper ~= nil then
        unit, total = live.unitCopper, live.totalCopper
    elseif type(model.estimate) == "table" then
        unit, total = model.estimate.unitCopper, model.estimate.totalCopper
    end
    -- The total of every unit in the Qty cell; the lane's own total is for one press.
    local units = (tonumber(model.stackSize) or 0) * (tonumber(model.numStacks) or 1)
    if unit ~= nil and units > 0 then total = unit * units end
    return unit, total
end

-- Read from the row's own state, never from what a press answered, which speaks of one attempt.
-- `full` is for the detail line.
local function rowStateText(model, full)
    -- A task row shown away from the auction house.
    if model.state == "blocked" and model.reason == "house_closed" then
        return label("AUC_PREVIEW_TASK", "open the auction house to post this")
    end
    -- What a typed count keeps back says so by that count alone, a 0 beside what the bags hold; a wait for
    -- what has to stay, by the bar's title alone.
    if model.reason == "kept_back" or model.reason == "need_unread" then return "" end
    if model.state == "deferred" and type(model.held) == "table" and model.held.valueCopper ~= nil then
        local value, vendor = surface.coins(model.held.valueCopper), surface.coins(model.held.vendorCopper)
        local age = quoteAge(model.held.quote, "market")
        if value ~= nil and vendor ~= nil and type(age) == "string" and age ~= "" then
            return BBB.FormatLabel("AUC_HELD_VALUE_VENDOR", "market value %s · %s · vendor price %s",
                value, age, vendor)
        end
    elseif model.state == "deferred" and type(model.held) == "table" then
        local low, min = surface.coins(model.held.lowestCopper), surface.coins(model.held.minCopper)
        local age = quoteAge(model.held.quote)
        local vendor = tonumber(model.held.vendorCopper) ~= nil
            and surface.coins(model.held.vendorCopper) or nil
        if low ~= nil and vendor ~= nil and type(age) == "string" and age ~= "" then
            return BBB.FormatLabel("AUC_HELD_UNDER_VENDOR",
                "min buyout %s · %s · vendor price %s", low, age, vendor)
        end
        if low ~= nil and min ~= nil and type(age) == "string" and age ~= "" then
            if model.held.vendorSilver then
                return BBB.FormatLabel("AUC_HELD_UNDER_VENDOR_SILVER",
                    "min buyout %s · %s · vendor price rounded up to %s", low, age, min)
            end
            return BBB.FormatLabel("AUC_HELD_UNDER_MIN",
                "min buyout %s · %s · your min price %s", low, age, min)
        end
    end
    if model.state == "deferred" then
        -- Its own sentence first, which can say more than its reason.
        if type(model.sentence) == "string" and model.sentence ~= "" then
            return model.sentence
        end
        local sentence = ask("AHPostDeferText", model.reason)
        if type(sentence) == "string" then return sentence end
    end
    if model.state == "skipped" and model.reason == BBB.AH_SKIP_REASON_BELOW_MIN then
        -- Names both figures; the bar says what to do about them.
        local skip = type(model.skip) == "table" and model.skip or nil
        if skip ~= nil then
            local low, min = surface.coins(skip.lowestCopper), surface.coins(skip.minCopper)
            -- Whole silver put the min price over the max price.
            local max = tonumber(skip.maxCopper) ~= nil and surface.coins(skip.maxCopper) or nil
            if max ~= nil and min ~= nil and skip.vendorSilver == true then
                return BBB.FormatLabel("AUC_SOURCE_OVER_MAX_VENDOR_SILVER",
                    "this house posts whole silver · vendor price plus AH cut rounds up to %s,"
                        .. " over your max price %s", min, max)
            end
            if max ~= nil and min ~= nil then
                return BBB.FormatLabel("AUC_SKIP_OVER_MAX",
                    "this house posts whole silver · your min price %s · your max price %s",
                    min, max)
            end
            local vendor = tonumber(skip.vendorCopper) ~= nil and surface.coins(skip.vendorCopper)
                or nil
            if low == nil and vendor ~= nil and tonumber(skip.ageSeconds) ~= nil then
                return BBB.FormatLabel("AUC_SOURCE_LIVE_EMPTY", "nobody else is selling it · %s",
                    (ageWords(skip.ageSeconds)))
            end
            if low ~= nil and vendor ~= nil then
                if tonumber(skip.ageSeconds) ~= nil then
                    return BBB.FormatLabel("AUC_SKIP_VENDOR_AGED",
                        "lowest listing %s · %s · vendor price %s", low,
                        (ageWords(skip.ageSeconds)), vendor)
                end
                return BBB.FormatLabel("AUC_SKIP_VENDOR",
                    "lowest listing %s · vendor price %s", low, vendor)
            end
            -- The listing above the min price that the offered price undercuts.
            local nextOver = tonumber(skip.offerCopper) ~= nil and tonumber(skip.nextCopper) ~= nil
                and surface.coins(skip.nextCopper) or nil
            local silver = skip.vendorSilver == true
            -- A min price that comes from the rules' share of the min buyout says so, or it would
            -- look like a figure the player typed.
            local share = tonumber(skip.minPercent)
            if min ~= nil and share ~= nil and not silver then
                min = BBB.FormatLabel("AUC_MIN_OF_BUYOUT", "%s (%d%% of min buyout)", min, share)
            end
            if low ~= nil and min ~= nil and nextOver ~= nil then
                if silver then
                    return BBB.FormatLabel("AUC_SKIP_VENDOR_SILVER_NEXT",
                        "lowest listing %s · vendor price rounded up to %s · next listing %s",
                        low, min, nextOver)
                end
                return BBB.FormatLabel("AUC_SKIP_NEXT",
                    "lowest listing %s · your min price %s · next listing %s", low, min, nextOver)
            end
            if low ~= nil and min ~= nil then
                if tonumber(skip.ageSeconds) ~= nil then
                    if silver then
                        return BBB.FormatLabel("AUC_SKIP_VENDOR_SILVER_AGED",
                            "lowest listing %s · %s · vendor price rounded up to %s", low,
                            (ageWords(skip.ageSeconds)), min)
                    end
                    return BBB.FormatLabel("AUC_SKIP_FIGURES_AGED",
                        "lowest listing %s · %s · your min price %s", low,
                        (ageWords(skip.ageSeconds)), min)
                end
                if silver then
                    return BBB.FormatLabel("AUC_SKIP_VENDOR_SILVER",
                        "lowest listing %s · vendor price rounded up to %s", low, min)
                end
                return BBB.FormatLabel("AUC_SKIP_FIGURES",
                    "lowest listing %s · your min price %s", low, min)
            end
        end
        local sentence = ask("AHPostSkipText")
        if type(sentence) == "string" then return sentence end
    end
    if model.reason ~= nil then
        -- The row goes along, because `wrong_realm` on a task row can mean a neutral auction house.
        local sentence = ask("AHPostRowText", model.reason, model)
        -- The item has versions that no search here can tell apart, so the line says how to post it
        -- by hand.
        if full and model.state == "blocked" and model.searchReason == "item_key_ambiguous" then
            local post = surface.variantText(model)
            if post ~= nil then return post end
        end
        -- The lane's longer sentence, for the detail line only.
        local own = model.state == "blocked" and type(model.sentence) == "string"
            and model.sentence ~= "" and model.sentence ~= sentence and model.sentence
            or nil
        if own ~= nil and model.reason == "insufficient_funds" then
            own = surface.fundsText(model.funds) or own
        end
        if own ~= nil then
            if not full then return nil end
            sentence = own
        end
        if type(sentence) == "string" then
            -- The refused post left a split stack in the bags, which its reason cannot say.
            if model.splitStranded then
                local note = ask("AHPostSplitStrandedText")
                if type(note) == "string" and note ~= "" then
                    return metaText(sentence, note)
                end
            end
            return sentence
        end
    end
    if model.state == "armed_stale" then
        return label("AUC_STATE_REPRICE", "re-checking the price.")
    end
    return UI.AuctioningRowWord(model.state) or UI.AuctioningRowWord("deferred")
end

-- The second line's parts, the most needed first: the source and its age, the bag count, the stack
-- shape, the duration, the sales estimate. Answers the whole line, then each shorter one down to
-- the source alone.
function surface.listingHours(hours)
    return BBB.FormatLabel("AUC_SUB_DURATION", "%d h listing", hours)
end

local function sublineParts(lead, model, stackSize, numStacks, hours, have, sold)
    if lead == "" then lead = nil end
    local shape = nil
    local posted, asked = tonumber(model.posted) or 0, tonumber(model.qty)
    if model.source == "plan" and posted > 0 and asked ~= nil and asked > posted then
        shape = BBB.FormatLabel("AUC_SUB_LISTED", "%d of %d listed", posted, asked)
    elseif stackSize > 0 and model.commodity == true then
        shape = BBB.FormatLabel("AUC_SUB_TO_POST", "%d to post", stackSize * numStacks)
    elseif stackSize > 0 and numStacks > 1 then
        shape = BBB.FormatLabel("AUC_SUB_STACKS", "%d stacks of %d", numStacks, stackSize)
    elseif stackSize > 0 and numStacks > 0 then
        shape = BBB.FormatLabel("AUC_SUB_STACKS_ONE", "stack of %d", stackSize)
    end
    -- A task row and a bag row of one item share the stock, so "in bags" on both would read as two
    -- counts of it.
    local parts = { lead,
        have ~= nil and (model.source == "plan"
            and BBB.FormatLabel("AUC_SUB_HAVE_TASK", "%d for this task", have)
            or BBB.FormatLabel("AUC_SUB_HAVE", "%d in bags", have)) or nil,
        shape,
        hours ~= nil and surface.listingHours(hours) or nil,
        sold ~= "" and BBB.FormatLabel("AUC_SUB_SOLD", "%s sold/day", sold) or nil }
    local function upTo(last)
        local text = nil
        for i = 1, last do
            local more = parts[i]
            if more ~= nil and more ~= "" then
                text = text ~= nil and metaText(text, more) or more
            end
        end
        return text or ""
    end
    return upTo(5), upTo(4), upTo(3), upTo(2), upTo(1)
end

-- A task row shows its share of the item's stock ("24 of 40"), because the bag row beside it counts
-- the rest.
function surface.haveText(model, have)
    if have == nil then return "" end
    local total = tonumber(model.bagTotal)
    if model.source == "plan" and total ~= nil and total > have then
        return BBB.FormatLabel("AUC_HAVE_SHARE", "%d of %d", have, total)
    end
    return tostring(have)
end

-- A task row takes its terms from the task and has no editor. The mark tells it from a bag row of
-- the same item.
local function planTag(model)
    if type(model) ~= "table" or model.source ~= "plan" then return nil end
    return label("AUC_PLAN_TAG", "task list")
end

-- A press lists one stack, so this says which one it is ("stack 2 of 3"). Nil where one press lists
-- everything.
local function stackOfText(row)
    if type(row) ~= "table" or row.commodity == true then return nil end
    local size = tonumber(row.stackSize) or 0
    local stacks = tonumber(row.numStacks) or 1
    local left, press = tonumber(row.leftQty), tonumber(row.pressQty)
    if size <= 0 or stacks <= 1 or left == nil or press == nil then return nil end
    -- One press lists several single items (Retail and WoW Forever).
    if row.several then
        if press >= left then return nil end
        return BBB.FormatLabel("AUC_PRESS_LISTS", "lists %d of %d", press, left)
    end
    if press >= left and left >= size * stacks then return nil end
    local index = stacks - math.ceil(left / size) + 1
    if index < 1 then index = 1 end
    return BBB.FormatLabel("AUC_PRESS_STACK", "stack %d of %d", index, stacks)
end

-- The widest word the rows say now, so that State gives back spare room before Total drops.
function surface.stateFloor(measure)
    local models = queueProvider.rows
    if type(models) ~= "table" then return nil end
    local best, widest = nil, -1
    for _, model in ipairs(models) do
        local badge = surface.rowBadge(model)
        local word = badge[2]()
        local width = type(measure) == "function" and measure(word) or #word
        if width > widest then best, widest = word, width end
    end
    return best
end

-- A row's Price from line and its shorter forms: the line (a task-list row's mark before
-- it), the mark beside the age alone, the line without the mark, an estimate's own age
-- sentence; then the seconds until the words move and the line's lead without the mark
-- (nil for none); then its shortest form, and that form again where it names a scan ("" for
-- none). `wide`: every age at its widest (surface.wideAges).
function surface.sourceForms(model, tag, wide)
    local source, tick, short, age, shortest, scan = figureSource(model, wide)
    -- Posting is switched off, so do not ask for a price nothing can post.
    if surface.postingOff and model.state == "deferred" and model.reason == "needs_price" then
        source, tick, short, age = label("AUC_SUB_POSTING_PAUSED", "posting paused"), nil, nil, nil
    end
    local bare = source or ""
    local line = bare
    if tag ~= nil then line = bare ~= "" and metaText(tag, bare) or tag end
    local aged = age or short
    return line, (tag ~= nil and aged ~= nil) and metaText(tag, aged) or "", bare, short or "",
        tick, source, shortest or "", scan and shortest or ""
end

local function refillQueue()
    if queueProvider.cache == nil then queueProvider.cache = newQueueCache() end
    if queueProvider.cache == nil then return queueProvider end
    -- A state that shows no rows holds none, or old figures stay in hidden cells. Away from the
    -- auction house the rows stay, with estimates only.
    local rows = {}
    local sectionState = BBB:AuctioningState()
    if not ROWLESS_STATES[sectionState] then rows = queueRows() end
    surface.postingOff = sectionState == "adapter_disabled"
        and (ask("ActionFamilyReleaseOff", "post") == true and "paused" or true)
    -- On Retail and WoW Forever one row's own search is not a run, so it changes no other row's
    -- word.
    surface.queueRunning = (sectionState == "building" or sectionState == "throttled"
        or sectionState == "waiting_coordinator")
        and (queueState().building == true or ask("AHPostRetailOrForever") ~= true)
    surface.away = sectionState == "ah_closed"
    local _, _, left = ask("WorkflowSearchBudget")
    surface.searchesSpent = left == 0
    -- Filtered here, so that every cache below matches the rows shown. The head still counts all of
    -- them.
    queueProvider.allRows = rows
    for _, model in ipairs(rows) do
        if model.taskUid == selected and selected ~= nil then
            surface.pickedRow = { uid = selected, itemId = model.itemId or model.displayItemId }
        end
    end
    rows = surface.filterRows(rows)
    queueProvider.rows = rows
    local deposit, why = nil, nil
    if selected ~= nil and visitOpen then deposit, why = BBB:AuctioningDeposit(selected) end
    queueProvider.deposit, queueProvider.depositWhy = deposit, why
    -- Seconds until the first age on these rows reads differently.
    local ticking = nil
    local wideAges = surface.wideAges()
    for index, model in ipairs(rows) do
        local stackSize = tonumber(model.stackSize) or 0
        local numStacks = tonumber(model.numStacks) or 1
        local have = tonumber(model.bagShare)
        local hours = tonumber(model.durationHours)
        local tag = planTag(model)
        local source, sourceTag, bare, short, tick, lead, shortest = surface.sourceForms(model, tag)
        local wideLine, wideTag, wideBare, wideShort, _, _, wideShortest, wideScan =
            surface.sourceForms(model, tag, wideAges)
        if tick ~= nil and (ticking == nil or tick < ticking) then ticking = tick end
        -- The detail line also shows the age of the reading behind the price on offer.
        if model.taskUid == selected and model.fixedCopper == nil and model.state == "deferred"
            and model.reason == "needs_price" and type(model.suggest) == "table" then
            local step = select(2, ageWords(model.suggest.ageSeconds))
            if step ~= nil and (ticking == nil or step < ticking) then ticking = step end
        end
        -- And the ages behind the focused row's max price.
        if model.taskUid == selected then
            local step = surface.focusedTick(model)
            if step ~= nil and (ticking == nil or step < ticking) then ticking = step end
        end
        if lead == nil and model.state ~= "ready" then lead = rowStateText(model) end
        if tag ~= nil then
            lead = (lead ~= nil and lead ~= "") and metaText(tag, lead) or tag
        end
        local sold = surface.soldCell(model)
        local sub, subNoSold, sub2, sub3, sub4 = sublineParts(lead, model, stackSize, numStacks,
            hours, have, sold)
        local wide = table.concat({ wideLine, wideTag, wideBare, wideShort, wideShortest,
            shortest }, "\1")
        local held = queueProvider.memo[index]
        if held == nil or held.stackSize ~= stackSize or held.numStacks ~= numStacks
            or held.have ~= have or held.hours ~= hours or held.source ~= source
            or held.sub ~= sub or held.commodity ~= model.commodity or held.wide ~= wide
            or held.sold ~= sold then
            queueProvider.memo[index] = { stackSize = stackSize, numStacks = numStacks,
                have = have, hours = hours, source = source, sub = sub,
                commodity = model.commodity, wide = wide, sold = sold }
            -- A task refused before its stack shape was read shows the count it asks for. A
            -- commodity is one post of every unit, so it shows no stacks.
            local asked = model.source == "plan" and tonumber(model.qty) or nil
            queueProvider.cache:Set(index, "qty",
                (stackSize > 0 and (model.commodity == true
                    and quantityText(stackSize * numStacks, 1)
                    or quantityText(stackSize, numStacks)))
                or (asked ~= nil and asked > 0 and tostring(math.floor(asked))) or "")
            queueProvider.cache:Set(index, "have", surface.haveText(model, have))
            queueProvider.cache:Set(index, "duration",
                hours ~= nil and durationText(hours) or "")
            queueProvider.cache:Set(index, "source", source)
            queueProvider.cache:Set(index, "sourceTag", sourceTag)
            queueProvider.cache:Set(index, "source2", bare)
            queueProvider.cache:Set(index, "source3", short)
            queueProvider.cache:Set(index, "source4", shortest)
            queueProvider.cache:Set(index, "sourceWide", wideLine)
            queueProvider.cache:Set(index, "sourceTagWide", wideTag)
            queueProvider.cache:Set(index, "source2Wide", wideBare)
            queueProvider.cache:Set(index, "source3Wide", wideShort)
            queueProvider.cache:Set(index, "source4Wide", wideShortest)
            queueProvider.cache:Set(index, "sourceScanWide", wideScan)
            queueProvider.cache:Set(index, "sub", sub)
            queueProvider.cache:Set(index, "subNoSold", subNoSold)
            queueProvider.cache:Set(index, "sold", sold)
            queueProvider.cache:Set(index, "sub2", sub2)
            queueProvider.cache:Set(index, "sub3", sub3)
            queueProvider.cache:Set(index, "sub4", sub4)
            queueProvider.cache:Set(index, "sub5", surface.shortLead(model, tag) or sub4)
            queueProvider.cache:Set(index, "subSource", sub4)
        end
    end
    for index = #rows + 1, (queueProvider.memoCount or 0) do
        queueProvider.cache:InvalidateRow(index)
        queueProvider.memo[index] = nil
    end
    queueProvider.memoCount = #rows
    queueProvider.ticking = ticking
    return queueProvider
end

-- ── The order a click on a head gives the list (Retail and WoW Forever) ─────
--
-- Item: by kind, in the order of the game's own Buy tab, then by name. Total: the dearest first.
-- State: what can be posted first. A second click turns the order round. The click alone orders:
-- the lane seats the rows as they stood then (BBB:AHPostSeatRows), so nothing that lands later
-- moves one, and Post walks the rows as the player sees them. Without a click, and from the next
-- visit on, the order is the lane's own.

-- The item classes in the Buy tab's order, both clients' in one: their shared classes stand the
-- same way round (UI/MarketCategories_Mainline.lua, UI/MarketCategories_Camelot.lua).
surface.KIND_ORDER = { 2, 4, 1, 11, 3, 8, 0, 16, 7, 6, 9, 19, 20, 17, 12, 15 }
surface.STATE_ORDER = { "ready", "armed_stale", "checking", "pick", "deferred", "priced", "unpriced",
    "needs_price", "vendor", "disenchant", "skipped", "blocked", "paused", "done" }
BBB._seams.AuctioningKindOrder = function() return { unpack(surface.KIND_ORDER) } end

local function placeIn(list, value)
    for place, entry in ipairs(list) do
        if entry == value then return place end
    end
    return nil
end

-- What a row is ordered by under a head: its rank or figure, then its name, folded; nil where it
-- has none, which stands last either way round.
function surface.sortValue(model, key)
    if key == "total" then return (select(2, queueProvider:figures(model))) end
    if key == "state" then
        return placeIn(surface.STATE_ORDER, rowBadgeKey(model, surface.postingOff, surface.queueRunning,
            surface.away, surface.searchesSpent))
    end
    local items, class = rawget(_G, "C_Item"), nil
    if model.itemId ~= nil and type(items) == "table" and type(items.GetItemInfoInstant) == "function" then
        local ok, _, _, _, _, _, read = pcall(items.GetItemInfoInstant, model.itemId)
        class = ok and tonumber((BBB.PlainValue(read))) or nil
    end
    local name = surface.rowName(model)
    return placeIn(surface.KIND_ORDER, class), name ~= nil and UI.SearchFold(name) or nil
end

function surface.sortRows(key, dir)
    local rows, at = queueRows(), {}
    for place, model in ipairs(rows) do
        local value, name = surface.sortValue(model, key)
        at[model] = { value = value, name = name, place = place }
    end
    -- `down`: turned round against the order the first click gives.
    local down = (dir == "desc") ~= (queueProvider.firstSort[key] == "desc")
    local rising = key ~= "total"
    local function before(x, y)
        if x == nil or y == nil then return x ~= nil end
        return (x < y) == (rising ~= down)
    end
    table.sort(rows, function(a, b)
        local x, y = at[a], at[b]
        if x.value ~= y.value then return before(x.value, y.value) end
        if x.name ~= y.name then return before(x.name, y.name) end
        return x.place < y.place
    end)
    local uids = {}
    for place, model in ipairs(rows) do uids[place] = model.taskUid end
    if ask("AHPostSeatRows", uids) ~= true then return end
    surface.order = { key = key, dir = dir }
    refillQueue()
    -- The page's own first pick is the first of the order it stands in; the player's stays.
    if surface.ownFirst and surface.ownPick ~= nil and surface.ownPick == selected then
        local first = surface.firstToPick()
        if first ~= nil and first ~= selected then
            surface.setOwnPick(first, true)
            moveFocus(first, true)
        end
    end
    scheduleRefresh()
end

queueProvider.firstSort = { total = "desc" }

-- The list asks at a click (`surface.sortClick`), and again at every refill for the order it
-- marks: the rows hold the places that click gave them, and an order the visit's end dropped is
-- marked no more.
function queueProvider:sort(key, dir)
    if surface.sortClick then
        surface.sortRows(key, dir)
        return true
    end
    local order = surface.order
    return order ~= nil and order.key == key and order.dir == dir and ask("AHPostRowsSeated") == true
end

-- `list`'s head click told apart from its refills, and the standing order marked on a list that
-- was not the one clicked (every mount shows the one order).
function surface.sortsByHead(list)
    local sortBy = list.SortBy
    function list:SortBy(key, direction)
        surface.sortClick = true
        local ok, taken = pcall(sortBy, self, key, direction)
        surface.sortClick = nil
        return ok and taken
    end
    function list:MarkOrder()
        local order = surface.order
        if order == nil or ask("AHPostRowsSeated") ~= true
            or (self:SortKey() == order.key and self:SortDirection() == order.dir) then
            return
        end
        sortBy(self, order.key, order.dir)
    end
end

-- ── The bags list's filter (Retail and WoW Forever) ─────────────────────────
--
-- Kept for the session and shared by every mount. The focused row always stays in the list, and the
-- head still counts every row.
surface.filterQuery, surface.filterRaw, surface.filterState = "", "", "all"

surface.FILTER_ITEMS = {
    { id = "all", text = function() return label("AUC_FILTER_ALL", "All") end },
    { id = "ready", text = ROW_BADGE.ready[2] },
    { id = "unpriced", text = ROW_BADGE.unpriced[2] },
    { id = "needs_price", text = ROW_BADGE.needs_price[2] },
    { id = "blocked", text = ROW_BADGE.blocked[2] },
}

function surface.filterOffered()
    local version = ask("GetGameVersion")
    return version == "retail" or version == "forever"
end

function surface.filterActive()
    return (surface.filterQuery ~= "" or surface.filterState ~= "all")
        and surface.filterOffered()
end

function surface.rowName(model)
    local name = surface.versionName(model)
    if name ~= nil then return name end
    local ns = rawget(_G, "C_Item")
    if model.itemId ~= nil and type(ns) == "table" and type(ns.GetItemNameByID) == "function" then
        local ok, read = pcall(ns.GetItemNameByID, model.itemId)
        if ok and type(read) == "string" and read ~= "" then return read end
    end
    if model.itemId ~= nil then
        local get = type(ns) == "table" and ns.GetItemInfo or rawget(_G, "GetItemInfo")
        if type(get) == "function" then
            local ok, read = pcall(get, model.itemId)
            if ok and type(read) == "string" and read ~= "" then return read end
        end
    end
    if type(model.itemName) == "string" and model.itemName ~= "" then return model.itemName end
    if type(model.title) == "string" and model.title ~= "" then return model.title end
    return nil
end

function surface.filterPasses(model)
    if not surface.filterActive() then return true end
    if surface.filterState ~= "all" and rowBadgeKey(model, surface.postingOff,
        surface.queueRunning, surface.away, surface.searchesSpent) ~= surface.filterState then
        return false
    end
    if surface.filterQuery ~= "" then
        local name = surface.rowName(model)
        if name == nil or not UI.SearchFold(name):find(surface.filterQuery, 1, true) then
            return false
        end
    end
    return true
end

function surface.filterRows(rows)
    if not surface.filterActive() then return rows end
    local out = {}
    for _, model in ipairs(rows) do
        if model.taskUid == selected or surface.filterPasses(model) then out[#out + 1] = model end
    end
    return out
end

-- "wide" without the pane is the legacy house, which has no filter.
function surface.filterShown(view)
    local all = queueProvider.allRows
    return (view.mode ~= "wide" or surface.inPane(view)) and surface.filterOffered()
        and not rulesOpen and type(all) == "table" and #all > 0
end

function surface.filterNeed()
    if not surface.filterOffered() then return 0 end
    return surface.pressHeight("dock") + themeSpace("sm", 4)
end

function surface.setFilter(query, state)
    local changed, ours = false, selected ~= nil and selected == surface.ownPick
    if query ~= nil then
        -- The player is choosing for themselves, so the page picks nothing.
        surface.buildPick, surface.openPick, surface.ownPick = nil, nil, nil
        local raw = tostring(query)
        local folded = UI.SearchFold((raw:gsub("^%s+", ""):gsub("%s+$", "")))
        surface.filterRaw = raw
        if folded ~= surface.filterQuery then surface.filterQuery, changed = folded, true end
    end
    if state ~= nil and state ~= surface.filterState then
        surface.filterState, changed = state, true
    end
    -- A row the page picked by itself does not stay among rows it does not match.
    local row = changed and ours and ask("AHPostRow", selected) or nil
    if type(row) == "table" and not surface.filterPasses(row) then
        surface.ownPick = nil
        moveFocus(nil, true)
    end
    if changed then BBB:AuctioningRefresh() end
    return changed
end

-- Only narrows the list: it picks, prices and posts nothing.
function BBB:AuctioningShowItem(itemId)
    if type(itemId) ~= "number" or not surface.filterOffered() then return false end
    local name = surface.rowName({ itemId = itemId })
    if not name or (rulesOpen and self:AuctioningToggleRules(false)) then return false end
    surface.releaseSearchFocus()
    if selected then moveFocus(nil, false) end
    if not surface.setFilter(name, "all") then self:AuctioningRefresh() end
    return true
end

-- Two mounts share the filter, so a box also takes what was typed in the other.
function surface.paintFilter(pane, shown)
    local row = pane.filter
    if row == nil then return end
    if not shown then
        if call(row, "IsShown") == true then call(row, "Hide") end
        return
    end
    if call(row, "IsShown") ~= true then call(row, "Show") end
    local box = pane.filterBox
    if box ~= nil and call(box, "HasFocus") ~= true then
        local ok, query = pcall(box.Query, box)
        if ok and type(query) == "string" and query ~= surface.filterRaw then
            call(box, "SetQuery", surface.filterRaw, true)
        end
    end
    local pick = pane.filterPick
    if pick ~= nil and call(pick, "Selected") ~= surface.filterState then
        call(pick, "Select", surface.filterState, true)
    end
end

function surface.buildFilter(view, pane)
    local height = surface.pressHeight(view.kind)
    local row = UI.Frame(pane, { height = height })
    if row == nil then return nil end
    pane.filter = row
    local widest = 0
    if probes.badge then
        for _, item in ipairs(surface.FILTER_ITEMS) do
            probes.badge:SetResolver(item.text)
            widest = math.max(widest, UI.TextWidth(probes.badge, 0))
        end
    end
    local pickWidth = math.max(80, math.ceil(widest) + 32)
    pane.filterPick = UI.Dropdown(row, {
        items = surface.FILTER_ITEMS, selected = surface.filterState, width = pickWidth,
        height = height, point = { "RIGHT", row, "RIGHT", 0, 0 },
        onSelect = function(id) surface.setFilter(nil, id) end,
    })
    pane.filterBox = UI.SearchBox(row, {
        height = height,
        onChange = function(query) surface.setFilter(query, nil) end,
        -- A shift-clicked item filters by its name.
        onLink = function(_, _, name) surface.setFilter(name, nil) end,
    })
    if pane.filterBox ~= nil then
        call(pane.filterBox, "SetPoint", "LEFT", row, "LEFT", 0, 0)
        call(pane.filterBox, "SetPoint", "RIGHT", pane.filterPick or row,
            pane.filterPick and "LEFT" or "RIGHT", -themeSpace("sm", 4), 0)
    end
    call(row, "Hide")
    return row
end

-- Repaints when the first age on screen would read differently. At most one timer waits, moved
-- earlier when needed. It only repaints.
armAgeTick = function()
    local want = queueProvider.ticking
    local mine = myProvider.ticking
    if mine ~= nil and (want == nil or mine < want) then want = mine end
    if want == nil then return false end
    local after = BBB.ClientAfter
    if type(after) ~= "function" then return false end
    local now = frameNow()
    local due = now ~= nil and now + want or nil
    local armed = queueProvider.tickDue
    -- That timer never fired, so forget it.
    if type(armed) == "number" and now ~= nil and now > armed + 5 then armed = nil end
    if armed ~= nil and (due == nil or type(armed) ~= "number" or armed <= due) then
        return false
    end
    local seq = (queueProvider.tickSeq or 0) + 1
    queueProvider.tickSeq = seq
    queueProvider.tickDue = due or true
    if not after(want, function()
        if queueProvider.tickSeq ~= seq then return end
        queueProvider.tickDue = nil
        refreshNow()
    end) then
        queueProvider.tickDue = nil
        return false
    end
    return true
end

local function noteDisplayed()
    for id in pairs(displayedItems) do displayedItems[id] = nil end
    for _, model in ipairs(myProvider.rows) do
        if model.itemId ~= nil then displayedItems[model.itemId] = true end
    end
    for _, model in ipairs(queueProvider.allRows or queueProvider.rows) do
        if model.itemId ~= nil then displayedItems[model.itemId] = true end
    end
end

-- The undercut check can change a row's word with no game event, when the clock gives up a lookup
-- the house never answered, and the Undercuts tab counts that at once. So this list is drawn again
-- in the same frame, and as it opens, where one of its words is out of date. Retail and WoW
-- Forever.
function surface.wordsMoved()
    local live = BBB:MyAuctionsState() == "ready" and BBB:MyAuctionRowModels() or {}
    local drawn = myProvider.rows
    if #live ~= #drawn then return true end
    for index, model in ipairs(live) do
        if model.status ~= drawn[index].status then return true end
    end
    return false
end

function surface.followCount()
    if surface.followed or type(BBB.UndercutsWatch) ~= "function" then return end
    surface.followed = BBB:UndercutsWatch(function()
        if surface.wordsMoved() then refreshNow() end
    end, function()
        for _, view in ipairs(views) do
            if Surface.viewIsVisible(view) then return true end
        end
        return false
    end)
end

-- ── The difference, as the diff panel draws it ──────────────────────────────

-- Only refusals that mean the same as one of the panel's reasons; any other shows the general
-- review.
local DIFF_REASON_FOR = {
    plan_stale = "plan_stale",
    wrong_realm = "realm_changed",
    price_stale = "price_changed",
    price_moved = "price_changed",
    -- The price grew too old between the paint and the click.
    not_priced = "price_changed",
    cap_exceeded = "cap_exceeded",
    qty_short = "qty_changed",
    -- Another row took the stock this one counted on.
    reserved = "qty_changed",
    item_absent = "item_changed",
    revalidation_diff = "quote_changed",
    -- The player can accept these two, so they need a reason.
    shortfall = "qty_changed",
    cap_reduced = "cap_exceeded",
}

-- Shortfalls and caps are counts, never money.
local DIFF_FIELD_FOR = {
    shortfall = { key = "qty", kind = "count" },
    price_moved = { key = "unitPrice", kind = "money" },
    cap_reduced = { key = "cap", kind = "count" },
}

local function diffFor(latched)
    if type(latched) ~= "table" then return nil end
    local out = { reason = DIFF_REASON_FOR[latched.kind] or "quote_changed" }
    local field = DIFF_FIELD_FOR[latched.kind]
    if field ~= nil and latched.was ~= nil and latched.now ~= nil then
        out.fields = { { key = field.key, was = latched.was, now = latched.now,
            kind = field.kind } }
    end
    return out
end

-- ── One view ────────────────────────────────────────────────────────────────

local function buildHead(pane, titleFn)
    local rowHeight = themeRow("nav", 24)
    pane.title = UI.Label(pane, {
        font = "head", color = "text.head",
        point = { "LEFT", pane, "TOPLEFT", 0, -rowHeight / 2 },
    })
    setResolver(pane.title, titleFn)
    pane.counts = UI.TextBlock(pane, {
        maxLines = 1, font = "small", color = "text.mid", justify = "RIGHT",
        point = {
            { "LEFT", pane.title or pane, pane.title and "RIGHT" or "TOPLEFT",
                themeSpace("md", 8), 0 },
            { "RIGHT", pane, "TOPRIGHT", 0, -rowHeight / 2 },
        },
    })
    return rowHeight
end

local function buildMyPane(view, host)
    local pane = UI.Frame(host, {})
    if pane == nil then return nil end
    view.myPane = pane
    -- The tests' price checks find a pane only through handles like this one, without a leading
    -- underscore.
    view.container.myPane = pane
    local rowHeight = buildHead(pane, TEXT.myAuctions)
    pane.list = UI.List(pane, {
        height = UI.AUCTIONING_MY_HEIGHT,
        -- The pane's note says why it is empty.
        emptyState = {},
        selectionMode = "none",
        -- Opens Undercuts on that auction (Retail and WoW Forever).
        onRowPress = function(_, index)
            local model = myProvider.rows[index]
            if type(model) == "table" and model.status == "undercut" then
                ask("CancelScanPick", model.auctionId)
            end
        end,
        point = {
            { "TOPLEFT", pane, "TOPLEFT", 0, -rowHeight },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 },
        },
    })
    pane.note = UI.TextBlock(pane, {
        maxLines = 2, font = "body", color = "text.mid",
        point = {
            { "TOPLEFT", pane, "TOPLEFT", 0, -rowHeight },
            { "TOPRIGHT", pane, "TOPRIGHT", 0, -rowHeight },
        },
    })
    -- Shown only where the pane folds (`relayout`).
    pane.toggle = UI.Button(pane, {
        kind = "ghost", width = 80, minWidth = 60, height = surface.pressHeight(view.kind),
        key = "AUC_MY_SHOW", fallback = "Show",
        point = { "RIGHT", pane, "TOPRIGHT", 0, -rowHeight / 2 },
        onClick = function() BBB:AuctioningToggleMyAuctions(nil, view) end,
    })
    call(pane.toggle, "Hide")
    return pane
end

function surface.filterHidesAll()
    local all = queueProvider.allRows
    return type(all) == "table" and #all > 0 and #queueProvider.rows == 0
end

function surface.queueEmptyTitle()
    if surface.filterHidesAll() then return label("UI_LIST_NO_MATCH_TITLE", "No matches") end
    return TEXT.emptyTitle()
end

-- Read when the empty list is painted. It stands alone there, so it starts with a capital letter.
local function queueEmptyText()
    if surface.filterHidesAll() then return "" end
    local state = BBB:AuctioningState()
    return UI.OpenOnCapital(UI.AuctioningStateLabel(state) or "") or ""
end

local function buildQueuePane(view, host)
    local pane = UI.Frame(host, {})
    if pane == nil then return nil end
    view.queuePane = pane
    view.container.queuePane = pane
    local rowHeight = buildHead(pane, TEXT.postQueue)
    pane._kind = view.kind
    if surface.filterOffered() then surface.buildFilter(view, pane) end
    -- A frame of its own, because a text region gets no mouse events.
    pane.countsHover = UI.Frame(pane, {})
    if pane.countsHover ~= nil then
        call(pane.countsHover, "EnableMouse", true)
        call(pane.countsHover, "SetScript", "OnEnter", function(owner) surface.countsEnter(owner) end)
        call(pane.countsHover, "SetScript", "OnLeave", function(owner) surface.countsLeave(owner) end)
        call(pane.countsHover, "Hide")
    end
    pane.list = UI.List(pane, {
        height = UI.AUCTIONING_QUEUE_HEIGHT,
        emptyState = { titleResolver = surface.queueEmptyTitle, becauseResolver = queueEmptyText },
        -- Centres the empty state in the list's space.
        stateFill = true, columnsId = "auctioning",
        point = {
            { "TOPLEFT", pane, "TOPLEFT", 0, -rowHeight },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 },
        },
        -- On Retail and WoW Forever a second click keeps the row picked. Over a row whose press has
        -- ended, or that the page picked, it counts as the player's fresh pick.
        keepsPick = function(uid)
            if ask("AHPostRetailOrForever") ~= true then return false end
            if uid ~= nil and uid == selected and (spent[uid] or uid == surface.ownPick) then
                surface.noteActive()
                focusRow(uid, true)
            end
            return true
        end,
        -- The list passes itself, not the ids.
        onSelectionChanged = function(list)
            local uid
            if type(list) == "table" and type(list.Selection) == "function" then
                local ok, ids = pcall(list.Selection, list)
                if ok and type(ids) == "table" then uid = ids[1] end
            end
            -- The list only repeats a focus it was given; the player did not choose again.
            if uid == selected then return end
            surface.noteActive()
            focusRow(uid, true)
        end,
    })
    if BBB.FIRST_OPEN == true then surface.sortsByHead(pane.list) end
    function pane:SetListSize(width, height)
        local h = tonumber(height)
        if h ~= nil then call(self, "SetHeight", h) end
        -- Kept, so that a new row height can size the list again without a new layout.
        self._sizeW, self._sizeH = width, h or self._sizeH
        if self.list ~= nil and h ~= nil then
            -- The head can take a second line for its counters (`fitQueueHead`).
            local listHeight = h - (self._headHeight or rowHeight)
            if listHeight < 0 then listHeight = 0 end
            call(self.list, "SetListSize", width, listHeight)
        end
    end
    return pane
end

-- ── The focused bag row's editor ────────────────────────────────────────────

local EDIT_TEXT = {
    price = function() return label("AUC_EDIT_PRICE", "Price") end,
    priceHint = function() return label("AUC_EDIT_PRICE_HINT", "type a price") end,
    stack = function() return label("AUC_EDIT_STACK", "Stack") end,
    quantity = function() return label("AUC_EDIT_QUANTITY", "Quantity") end,
    stacks = function() return label("AUC_EDIT_STACKS", "Stacks") end,
    duration = function() return label("AUC_EDIT_DURATION", "Duration") end,
}

-- Used where the client cannot give its hours.
local DURATION_WORD = {
    short = function() return label("AUC_DURATION_SHORT", "Short") end,
    medium = function() return label("AUC_DURATION_MEDIUM", "Medium") end,
    long = function() return label("AUC_DURATION_LONG", "Long") end,
}

-- In hours, because "Medium" is 8 h on one auction house and 24 h on another.
local DURATION_ITEMS = {}
for _, code in ipairs({ "short", "medium", "long" }) do
    DURATION_ITEMS[#DURATION_ITEMS + 1] = { id = code, text = function()
        local _, hours = ask("AHPostDuration", code)
        if tonumber(hours) then return durationText(tonumber(hours)) end
        return DURATION_WORD[code]()
    end }
end

-- THE EDITOR'S LENGTHS SAY WHAT EACH COSTS (Retail and WoW Forever): its open list draws every
-- length beside the deposit the next press would pay for it, by the game's own figure, worked out
-- as the list opens. The closed box says the length alone, as does one the game gives no figure for.
function surface.nameLengths(editor)
    local pick = editor.duration
    if type(pick) ~= "table" or type(pick.Open) ~= "function" then return end
    local open = pick.Open
    function pick:Open()
        editor._deposits = {}
        if ask("AHPostRetailOrForever") == true and visitOpen then
            for _, item in ipairs(DURATION_ITEMS) do
                editor._deposits[item.id] = BBB:AuctioningDeposit(editor._uid, item.id)
            end
        end
        self:SetItems(DURATION_ITEMS, self:Selected())
        return open(self)
    end
end

function surface.nameLength(editor, row, item)
    local deposit = type(editor._deposits) == "table" and editor._deposits[item.id] or nil
    local coins = deposit ~= nil and surface.coins(deposit) or nil
    if coins ~= nil and type(row.SetWords) == "function" then
        row:SetWords(function() return metaText(item.text(), coins) end)
    end
end

-- From these widths on, the editor fits on one line or on two; the dock takes three.
UI.AUCTIONING_EDITOR_ONE_LINE = 840
UI.AUCTIONING_EDITOR_TWO_LINES = 480

-- Room for the typed amount read back in coins.
UI.AUCTIONING_ECHO_ROOM = 96

local function editorLines(width, mode)
    if mode == "compact" then return 3 end
    local w = tonumber(width)
    if w == nil or w >= UI.AUCTIONING_EDITOR_ONE_LINE then return 1 end
    if w >= UI.AUCTIONING_EDITOR_TWO_LINES then return 2 end
    return 3
end

-- An edit now would change figures that a post is already being made at.
local function pressInFlight()
    for _, view in ipairs(views) do
        local bar = view.bar
        if type(bar) == "table" then
            for _, press in ipairs({ bar.post, bar.accept }) do
                local phase = call(press, "Phase")
                if phase == "pending" or phase == "blizzard_confirm" then return true end
            end
        end
    end
    return false
end

local function defaultEditRefusal()
    return label("AUC_DEFAULT_REFUSED_INVALID",
        "That is not a value this setting takes. Nothing was changed.")
end

-- Hands an edit to the lane. A WoW edit box keeps the keyboard when the player clicks another row,
-- so `uid` names the row it was typed for, and an edit for a row no longer selected is dropped.
-- `typed` marks a keystroke: it waits while a post is in flight, and the caller shows any refusal
-- and repaints.
local function commitTerms(terms, uid, typed)
    if painting or selected == nil or uid == nil or uid ~= selected then return false end
    surface.noteActive()
    surface.ownPick = nil
    if typed and pressInFlight() then return false end
    -- The player has moved on, so the last post's outcome can go.
    surface.lastPosted, surface.notPosted = nil, nil
    if pressInFlight() then
        editNote = { taskUid = uid, sentence = label("AUC_TERMS_REFUSED_IN_FLIGHT",
            "A post of this item is still being confirmed. Wait for it first.") }
        BBB:AuctioningRefresh()
        return false
    end
    local ok, _, sentence = ask("AHPostSetTerms", uid, terms)
    if ok == true or typed then
        editNote = nil
    else
        editNote = { taskUid = uid, sentence = type(sentence) == "string" and sentence
            or defaultEditRefusal() }
    end
    if typed then return ok == true, type(sentence) == "string" and sentence or nil end
    BBB:AuctioningRefresh()
    return ok == true
end

-- An empty box means the suggested price. An unchanged or unreadable one commits nothing.
local function commitPrice(box, editor, fromEnter)
    if painting or type(box) ~= "table" or type(editor) ~= "table" then return end
    local copper, valid = box:Reparse()
    if not valid then return end
    if copper == nil then
        surface.emptyLetGo(editor, box, commitTerms({ unitCopper = false }, editor._uid))
        return
    end
    -- Enter over the offered price takes it. Leaving the box does not, because the player may only
    -- have clicked in and out.
    local taking = fromEnter == true and editor._offered ~= nil and copper == editor._offered
    if copper == box._painted and not taking then return end
    if surface.priceTaken(editor) then return end
    local uid = editor._uid
    local was = uid ~= nil and surface.tookUnder[uid] or nil
    if taking then surface.noteTook(uid, copper, editor._floorMin) end
    if not commitTerms({ unitCopper = copper }, uid) then
        if uid ~= nil then surface.tookUnder[uid] = was end
        return
    end
    -- The house rounded the price down to whole silver, so the box is painted again with the price
    -- that was taken.
    local grain = tonumber((ask("AHPostPriceGrain"))) or 1
    if grain > 1 and copper % grain ~= 0 and box:GetCopper() == copper then
        box._painted = nil
        scheduleRefresh()
    end
end

-- On Retail and WoW Forever the box first lets go of the keyboard without committing its text, so
-- that the repaint can write the new price into it.
function surface.takePrice(editor, terms)
    local box = editor.price
    if ask("AHPostRetailOrForever") == true and type(box) == "table" then
        local ok, focused = pcall(function() return box:HasFocus() end)
        if ok and focused then
            local was = painting
            painting = true
            pcall(box.ClearFocus, box)
            painting = was
            box._painted = nil
        end
        if type(editor._draft) == "table" and editor._draft.handle == "price" then
            editor._draft = nil
        end
    end
    -- Before the commit, whose repaint reads it.
    local uid = editor._uid
    local was = uid ~= nil and surface.tookUnder[uid] or nil
    if type(terms) == "table" and terms.unitCopper then
        surface.noteTook(uid, terms.unitCopper, editor._floorMin)
    end
    local ok = commitTerms(terms, uid)
    if not ok and uid ~= nil then surface.tookUnder[uid] = was end
    return ok
end

-- Prices the player took for a row under its min price, by task. A row that took the min price
-- itself has no suggested price to return to while the listing stays under it.
surface.tookUnder = {}

function surface.noteTook(uid, copper, min)
    local taken = tonumber(copper)
    min = tonumber(min)
    if uid == nil or min == nil or taken == nil or ask("AHPostRetailOrForever") ~= true then return end
    local grain = tonumber((ask("AHPostPriceGrain"))) or 1
    if grain > 1 then taken = math.floor(taken / grain) * grain end
    surface.tookUnder[uid] = { copper = taken, min = min }
end

-- ── Hide: a bag row off the list for good (Retail and WoW Forever) ──────────

function surface.hideOffered()
    return surface.filterOffered() and type(BBB.AHPostHide) == "function"
end

function surface.paintHide(editor)
    local press = editor.hide
    if press == nil then return end
    if rulesOpen then
        call(press, "Hide")
        return
    end
    local full = ask("AHPostHiddenFull") == true
    if editor._hideFull ~= full then
        editor._hideFull = full
        if full then
            call(press, "SetReason", "AUC_HIDE_FULL",
                "The hidden list is full. Show one again in Settings first.")
        else
            call(press, "SetReason", nil)
        end
    end
    call(press, "Show")
end

-- Needs no confirmation: it moves no gold, and Settings brings the item back. The Hide of the next
-- row waits a moment, so that a double-click hides one item.
function surface.hideRow(editor)
    local uid = type(editor) == "table" and editor._uid or nil
    if painting or uid == nil or uid ~= selected or rulesOpen then return false end
    local now, held = frameNow(), surface.hideHeld
    if held ~= nil and held.uid == uid and now ~= nil
        and now - held.at < (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
        return false
    end
    surface.lastPosted, surface.notPosted = nil, nil
    if pressInFlight() then
        editNote = { taskUid = uid, sentence = label("AUC_TERMS_REFUSED_IN_FLIGHT",
            "A post of this item is still being confirmed. Wait for it first.") }
        BBB:AuctioningRefresh()
        return false
    end
    releaseEditorFocus()
    local at = nil
    for index, model in ipairs(queueRows()) do
        if model.taskUid == uid then
            at = index
            break
        end
    end
    local ok, _, sentence = ask("AHPostHide", uid)
    if ok ~= true then
        editNote = { taskUid = uid, sentence = type(sentence) == "string" and sentence
            or defaultEditRefusal() }
        BBB:AuctioningRefresh()
        return false
    end
    editNote = nil
    if surface.lockWait and surface.lockWait.taskUid == uid then surface.lockRelease() end
    local rows, nextUid = queueRows(), nil
    for step = 1, #rows do
        local model = rows[((at or 1) + step - 2) % #rows + 1]
        if model.taskUid ~= uid and postable(model) and surface.filterPasses(model)
            and not surface.neverPicks(model) then
            nextUid = model.taskUid
            break
        end
    end
    surface.setOwnPick(nextUid)
    moveFocus(nextUid, false)
    BBB:AuctioningRefresh()
    return true
end

-- Not the search box, which keeps the keyboard through a post.
function surface.typingBoxes()
    local out = {}
    for _, view in ipairs(views) do
        local editor = type(view.detail) == "table" and view.detail.editor or nil
        if type(editor) == "table" then
            local boxes = { editor.price,
                type(editor.stack) == "table" and editor.stack.box or nil,
                type(editor.stacks) == "table" and editor.stacks.box or nil }
            for index = 1, 3 do
                local box = boxes[index]
                if type(box) == "table" then
                    local ok, focused = pcall(function() return box:HasFocus() end)
                    if ok and focused then out[#out + 1] = box end
                end
            end
        end
    end
    return out
end

-- Call before the selection moves: losing the keyboard commits a box's text to its own row.
releaseEditorFocus = function()
    for _, box in ipairs(surface.typingBoxes()) do call(box, "ClearFocus") end
end

local buildEditorControls

-- `list` may hold `false` for a control this client lacks. Give `slots` when it is longer than
-- four.
function surface.chainBoxes(list, slots)
    if type(UI.ChainFocus) ~= "function" then return 0 end
    local boxes = {}
    for index = 1, slots or 4 do
        local box = list[index]
        if type(box) == "table" then boxes[#boxes + 1] = box end
    end
    local ok, count = pcall(UI.ChainFocus, boxes)
    return ok and count or 0
end

-- Reads a typed amount back in coins, or shows a warning mark for text that is no price. Hidden
-- echoes are emptied.
function surface.showEcho(editor, copper, invalid)
    local echo = editor.priceEcho
    if type(echo) ~= "table" then return false end
    local box = editor.price
    local painted = type(box) == "table" and box._painted or nil
    local shown = copper ~= nil and copper ~= painted
    invalid = invalid == true
    -- Separate coin boxes need no echo, but the amount still counts as typed.
    local drawn = shown and not surface.inCoins(box)
    -- A bare number is copper, so its echo spells out every coin ("0g 0s 15c") for a player who
    -- meant gold.
    local bare = editor.priceEchoBare
    local text = drawn and type(box) == "table" and call(box, "GetContents") or nil
    local spelled = type(bare) == "table" and type(text) == "string"
        and text:match("^%s*[%d,]+%s*$") ~= nil
    echo:SetCopper((drawn and not spelled) and copper or nil)
    call(echo, (drawn and not spelled) and "Show" or "Hide")
    if type(bare) == "table" then
        bare:SetCopper(spelled and copper or nil)
        call(bare, spelled and "Show" or "Hide")
    end
    local mark = editor.priceInvalid
    if type(mark) == "table" and editor._invalidShown ~= invalid then
        if invalid then
            mark:SetState("warn", TEXT.priceUnreadable)
            call(mark, "SetWidth", math.ceil((tonumber(UI.BADGE_GLYPH_SLOT) or 12)
                + themeSpace("xs", 2) + UI.TextWidth(mark.text, 0)))
            call(mark, "Show")
        else
            mark:SetState("warn", nil)
            call(mark.glyph, "SetUntrusted", "")
            call(mark, "Hide")
        end
    end
    editor._echoShown, editor._invalidShown = shown, invalid
    local after = (invalid and mark) or (spelled and bare) or (drawn and echo) or box
    if editor._echoAfter ~= after then
        editor._echoAfter = after
        local md = themeSpace("md", 8)
        for _, press in ipairs({ editor.reset, editor.accept }) do
            call(press, "ClearAllPoints")
            call(press, "SetPoint", "LEFT", after, "RIGHT", md, 0)
        end
    end
    return shown
end

-- Muted for a price that is only on offer.
function surface.boxTone(editor, muted)
    muted = muted == true
    local box = type(editor) == "table" and editor.price or nil
    if type(box) ~= "table" or editor._mutedBox == muted then return false end
    editor._mutedBox = muted
    local theme = UI.Theme
    if type(theme) ~= "table" or type(theme.color) ~= "function" then return false end
    local r, g, b, a = theme.color(muted and "text.mid" or "text.hi")
    if r == nil then return false end
    call(box, "SetTextColor", r, g, b, a or 1)
    return true
end

-- A press over unreadable text would post the figure it was armed with, not what the box shows.
function surface.priceUnreadable(uid)
    if uid == nil then return false end
    for _, view in ipairs(views) do
        local editor = type(view.detail) == "table" and view.detail.editor or nil
        local box = type(editor) == "table" and editor.price or nil
        if type(box) == "table" and editor._uid == uid and Surface.viewIsVisible(view) then
            local ok, valid = pcall(box.IsValid, box)
            if ok and valid == false then return true end
        end
    end
    return false
end

-- A typed amount that is not set yet: the press still stands on the figure it was armed with.
function surface.priceDraft(uid)
    if uid == nil then return false end
    for _, view in ipairs(views) do
        local editor = type(view.detail) == "table" and view.detail.editor or nil
        if type(editor) == "table" and editor._uid == uid and editor._echoShown == true
            and Surface.viewIsVisible(view) then
            return not surface.priceTaken(editor)
        end
    end
    return false
end

-- ── What is typed is what posts (Retail and WoW Forever) ────────────────────
--
-- Each keystroke in the price, stack or stacks box is committed at once, so that the bar shows what
-- the boxes show. The press armed again waits a moment after the last key (`surface.settleFor`), so
-- that no click lands on a figure that just changed. While a box holds something the lane refuses,
-- no press is armed (`surface.draftHeld`).

function surface.typing(editor, box)
    if painting or type(editor) ~= "table" or type(box) ~= "table" then return false end
    if editor._uid == nil or editor._uid ~= selected then return false end
    if ask("AHPostRetailOrForever") ~= true then return false end
    local ok, focused = pcall(function() return box:HasFocus() end)
    return ok and focused == true
end

function surface.typedPrice(editor, copper, valid)
    local box = editor.price
    if not surface.typing(editor, box) then return false end
    surface.noteActive()
    if not valid then
        return surface.holdDraft(editor, "price", box, TEXT.NOT_POSTED.unreadable, false)
    end
    if copper == nil then
        return surface.holdDraft(editor, "price", box, STATE_TEXT.needs_price_typed, false, true)
    end
    local row = ask("AHPostRow", editor._uid)
    if type(row) == "table" and row.fixedCopper == copper then
        return surface.holdDraft(editor, "price", box, nil, false)
    end
    if pressInFlight() then return false end
    local grain = tonumber((ask("AHPostPriceGrain"))) or 1
    if grain > 1 and copper % grain ~= 0 and copper >= grain then
        surface.holdDraft(editor, "price", box, nil, false)
        return false
    end
    local ok, sentence = commitTerms({ unitCopper = copper }, editor._uid, true)
    if not ok then
        return surface.holdDraft(editor, "price", box, sentence or defaultEditRefusal(), false)
    end
    return surface.holdDraft(editor, "price", box, nil, true)
end

-- If the lane could not take the suggested price now, the press stands down, or it would post a
-- price the box no longer shows.
function surface.emptyLetGo(editor, box, taken)
    if ask("AHPostRetailOrForever") ~= true then return false end
    if taken then
        local draft = editor._draft
        if draft ~= nil and draft.handle == "price" then
            return surface.holdDraft(editor, "price", box, nil, false)
        end
        return false
    end
    local row = ask("AHPostRow", editor._uid)
    if type(row) ~= "table" or row.fixedCopper == nil then return false end
    return surface.holdDraft(editor, "price", box, STATE_TEXT.needs_price_typed, false)
end

-- On Retail and WoW Forever a price committed while it was typed is not committed again on leaving
-- the box.
function surface.priceTaken(editor)
    if ask("AHPostRetailOrForever") ~= true then return false end
    local row = ask("AHPostRow", editor._uid)
    local ok, copper = pcall(function() return editor.price:GetCopper() end)
    return ok and copper ~= nil and type(row) == "table" and row.fixedCopper == copper
end

function surface.typedCount(editor, handle, key, box)
    if not surface.typing(editor, box) then return false end
    surface.noteActive()
    local row = ask("AHPostRow", editor._uid)
    if type(row) ~= "table" then return false end
    local ok, text = pcall(function() return box:GetContents() end)
    local value = ok and tonumber(text) or nil
    if value ~= nil and value == row[key] then
        return surface.holdDraft(editor, handle, box, nil, false)
    end
    if pressInFlight() then return false end
    -- An emptied box is no count, nor is a 0 the stepper would not keep (surface.paintCount).
    if value ~= nil and value < editor[handle]:Range() then value = nil end
    local taken, sentence = commitTerms({ [key] = value or false }, editor._uid, true)
    if not taken then
        return surface.holdDraft(editor, handle, box, sentence or defaultEditRefusal(), false)
    end
    return surface.holdDraft(editor, handle, box, nil, true)
end

-- The stepper puts back its last valid number, so the refused text no longer holds the press.
function surface.countLetGo(editor, handle)
    local draft = editor._draft
    if type(draft) ~= "table" or draft.handle ~= handle then return end
    editor._draft = nil
    scheduleRefresh()
end

-- Escape goes back to the number from before the typing (Retail and WoW Forever).
function surface.countEscaped(editor, handle, key)
    if ask("AHPostRetailOrForever") ~= true then return end
    local stepper = editor[handle]
    local value = type(stepper) == "table" and type(stepper.GetValue) == "function"
        and stepper:GetValue() or nil
    if type(editor._draft) == "table" and editor._draft.handle == handle then editor._draft = nil end
    if value ~= nil then surface.commitCount(editor, key, value) end
    scheduleRefresh()
end

-- A figure typed while a post was in flight waited for it (commitTerms): once the post has
-- settled, a box still holding the keyboard over the row still selected is taken as typed now.
-- One that shows what the page last painted was only clicked into: a count the post moved is
-- painted anew, since Escape and letting go take a stepper back to that, and stands selected as
-- the click left it.
function surface.takeTypedDraft()
    if ask("AHPostRetailOrForever") ~= true or pressInFlight() then return end
    for _, view in ipairs(views) do
        local editor = type(view.detail) == "table" and view.detail.editor or nil
        if type(editor) == "table" and editor._uid ~= nil and editor._uid == selected then
            local price = editor.price
            if surface.typing(editor, price) then
                local read, copper, valid = pcall(function() return price:Reparse() end)
                if read and (copper ~= price._painted or not valid) then
                    surface.typedPrice(editor, copper, valid)
                end
            end
            for handle, key in pairs({ stack = "stackSize", stacks = "numStacks" }) do
                local stepper = editor[handle]
                local box = type(stepper) == "table" and stepper.box or nil
                if box ~= nil and surface.typing(editor, box) then
                    local row = ask("AHPostRow", editor._uid)
                    if tonumber(box:GetContents()) ~= stepper:GetValue() then
                        surface.typedCount(editor, handle, key, box)
                    elseif type(row) == "table" and row[key] ~= stepper:GetValue() then
                        surface.paintCount(editor, handle, row)
                        call(box, "HighlightText")
                    end
                end
            end
        end
    end
end

-- Skips a value already committed by typing: committing the same terms again would drop a
-- difference the bar is showing.
function surface.commitCount(editor, key, value)
    if ask("AHPostRetailOrForever") == true then
        local row = ask("AHPostRow", editor._uid)
        if type(row) == "table" and row[key] == value then return false end
    end
    return commitTerms({ [key] = value }, editor._uid)
end

-- Holds a refused draft under its `sentence`, or releases it (nil). `focused`: the draft counts
-- only while the player is in the box.
function surface.holdDraft(editor, handle, box, sentence, committed, focused)
    local was = editor._draft
    if sentence ~= nil then
        local ok, text = pcall(function() return box:GetContents() end)
        editor._draft = { uid = editor._uid, handle = handle, text = ok and text or nil,
            sentence = sentence, focused = focused == true or nil }
    elseif was ~= nil and was.handle == handle then
        editor._draft = nil
    end
    local now = editor._draft
    if not committed and (was == nil) == (now == nil)
        and (was == nil or was.sentence == now.sentence) then
        return false
    end
    surface.handOn = { view = editor._view, primaryOnly = true }
    BBB:AuctioningRefresh()
    return true
end

function surface.draftBox(editor, handle)
    if handle == "price" then return editor.price end
    local stepper = editor[handle]
    return type(stepper) == "table" and stepper.box or nil
end

-- Forgets a draft whose box has changed since, or has lost the keyboard it needed.
function surface.heldDraft(uid)
    if uid == nil then return nil end
    for _, view in ipairs(views) do
        local editor = type(view.detail) == "table" and view.detail.editor or nil
        local draft = type(editor) == "table" and editor._draft or nil
        if draft ~= nil then
            local box = surface.draftBox(editor, draft.handle)
            local ok, text, focused = pcall(function()
                return box:GetContents(), box:HasFocus()
            end)
            if not ok or text ~= draft.text or editor._uid ~= draft.uid
                or (draft.focused and focused ~= true) then
                editor._draft = nil
            elseif draft.uid == uid and Surface.viewIsVisible(view) then
                return draft
            end
        end
    end
    return nil
end

-- No press may stand over a held draft: it would not post what the boxes show.
function surface.draftHeld(row, primary)
    if type(row) ~= "table" or surface.heldDraft(row.taskUid) == nil then return false end
    local phase = call(primary, "Phase")
    if phase == "armed" or phase == "stale" or phase == "done" or phase == "review" then
        call(primary, "Disarm")
    end
    return true
end

function surface.draftText(draft)
    local sentence = draft.sentence
    if type(sentence) == "function" then return sentence end
    return function() return sentence end
end

local function buildEditor(detail, view)
    local editor = UI.Frame(detail, {})
    if editor == nil then return nil end
    detail.editor = editor
    editor._view = view
    editor._press, editor._line = surface.pressHeight(view.kind), surface.editorLine(view)
    -- Building the controls fires their change handlers, which are not the player's edits.
    local was = painting
    painting = true
    pcall(buildEditorControls, editor)
    painting = was
    call(editor, "Hide")
    return editor
end

buildEditorControls = function(editor)
    local small = { font = "small", color = "text.mid" }
    editor.priceLabel = UI.Label(editor, small)
    setResolver(editor.priceLabel, EDIT_TEXT.price)
    -- Our own echo, because the box's built-in one hangs outside its parent.
    editor.priceEcho = UI.MoneyText(editor, { mode = "table", justify = "LEFT", pad = false })
    editor.priceEchoBare = UI.MoneyText(editor, { icons = false, justify = "LEFT", pad = false })
    call(editor.priceEchoBare, "Hide")
    -- Shown in the echo's place for text that is no price: a mark and a word, never colour alone.
    editor.priceInvalid = UI.Badge(editor, { wordColor = "text" })
    call(editor.priceInvalid, "Hide")
    editor.price = UI.MoneyInput(editor, {
        width = surface.PRICE_BOX_WIDTH, height = editor._press,
        -- Coin boxes and the single box differ in width.
        onMode = function() scheduleRefresh() end,
        onEnter = function() commitPrice(editor.price, editor, true) end,
        onChange = function(copper, valid)
            if not painting then surface.boxTone(editor, false) end
            local draft, bad = editor._echoShown, editor._invalidShown
            surface.showEcho(editor, valid and copper or nil, not valid)
            if not painting and surface.typedPrice(editor, copper, valid) then return end
            -- One repaint when this changes, not one for each key.
            if not painting and (draft ~= editor._echoShown or bad ~= editor._invalidShown) then
                scheduleRefresh()
            end
        end,
    })
    if editor.price ~= nil then
        call(editor.price.echo, "Hide")
        -- Without a figure, which would describe nothing the player owns or the market holds.
        if editor.price.placeholder then
            editor.price.placeholder:SetResolver(EDIT_TEXT.priceHint)
        end
        -- Hooked, because the box's own handlers must keep running.
        call(editor.price, "HookScript", "OnEditFocusLost", function(box)
            commitPrice(box, editor)
        end)
    end
    editor.reset = UI.Button(editor, {
        kind = "ghost", fit = true, minWidth = 96, height = editor._press,
        key = "AUC_EDIT_RESET", fallback = "Use suggested",
        onClick = function() surface.takePrice(editor, { unitCopper = false }) end,
    })
    call(editor.reset, "Refresh")
    -- Makes the offered price the player's own. It posts nothing.
    editor.accept = UI.Button(editor, {
        kind = "secondary", fit = true, minWidth = 96, height = editor._press,
        key = "AUC_EDIT_ACCEPT", fallback = "Use this price",
        onClick = function()
            local offered = editor._offered
            if offered ~= nil then surface.takePrice(editor, { unitCopper = offered }) end
        end,
    })
    call(editor.accept, "Refresh")
    call(editor.accept, "Hide")
    editor.stackLabel = UI.Label(editor, small)
    editor.stack = UI.Stepper(editor, {
        min = 1, max = 1, width = 84, height = editor._press, fit = BBB.FIRST_OPEN == true,
        onChange = function(value) surface.commitCount(editor, "stackSize", value) end,
    })
    editor.stacksLabel = UI.Label(editor, small)
    setResolver(editor.stacksLabel, EDIT_TEXT.stacks)
    editor.stacks = UI.Stepper(editor, {
        min = 1, max = 1, width = 84, height = editor._press, fit = BBB.FIRST_OPEN == true,
        onChange = function(value) surface.commitCount(editor, "numStacks", value) end,
    })
    editor.durationLabel = UI.Label(editor, small)
    setResolver(editor.durationLabel, EDIT_TEXT.duration)
    editor.duration = UI.Dropdown(editor, {
        items = DURATION_ITEMS, width = 96, height = editor._press,
        selected = "medium",
        onSelect = function(id) commitTerms({ durationCode = id }, editor._uid) end,
        bindRow = function(row, item) surface.nameLength(editor, row, item) end,
    })
    surface.nameLengths(editor)
    editor.soldLabel = UI.Label(editor, small)
    editor.sold = UI.Label(editor, { font = "body", color = "text" })
    call(editor.soldLabel, "Hide")
    call(editor.sold, "Hide")
    if surface.hideOffered() then
        editor.hide = UI.Button(editor, {
            kind = "ghost", fit = true, height = editor._press,
            key = "AUC_EDIT_HIDE", fallback = "Hide",
            tooltipKey = "AUC_EDIT_HIDE_TIP", tooltipFallback = TEXT.hideTip(),
            onClick = function() surface.hideRow(editor) end,
        })
        call(editor.hide, "Hide")
    end
    for handle, key in pairs({ stack = "stackSize", stacks = "numStacks" }) do
        local box = type(editor[handle]) == "table" and editor[handle].box or nil
        if box ~= nil then
            -- False when the stepper wrote the text itself.
            call(box, "HookScript", "OnTextChanged", function(self, userInput)
                if userInput == false then return end
                surface.typedCount(editor, handle, key, self)
            end)
            call(box, "HookScript", "OnEditFocusLost", function()
                surface.countLetGo(editor, handle)
            end)
            call(box, "HookScript", "OnEscapePressed", function()
                surface.countEscaped(editor, handle, key)
            end)
        end
    end
    surface.chainBoxes({ editor.price, type(editor.stack) == "table" and editor.stack.box,
        type(editor.stacks) == "table" and editor.stacks.box })
end

-- Each control is anchored to the one before it, so that a longer translation pushes the rest
-- along. `quantityOnly` is a commodity: one quantity and no stacks.
local function layoutEditor(editor, lines, quantityOnly)
    if type(editor) ~= "table" then return end
    local line = editor._line or UI.AUCTIONING_EDITOR_LINE
    local gap, wide = themeSpace("sm", 4), themeSpace("lg", 12)
    local function at(region, index)
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "LEFT", editor, "TOPLEFT", 0, -(index - 0.5) * line)
    end
    local function after(region, prev, offset)
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "LEFT", prev, "RIGHT", offset, 0)
    end
    -- On several lines, every caption takes the widest one's width, so that the controls line up.
    local captions = { editor.priceLabel, editor.stackLabel, editor.durationLabel }
    local widest = 0
    for _, region in ipairs(captions) do
        local w = math.ceil(UI.TextWidth(region, 0))
        if lines == 1 then call(region, "SetWidth", math.max(1, w)) end
        if w > widest then widest = w end
    end
    if lines > 1 then
        for _, region in ipairs(captions) do call(region, "SetWidth", math.max(1, widest)) end
    end
    at(editor.priceLabel, 1)
    after(editor.price, editor.priceLabel, gap)
    after(editor.priceEcho, editor.price, gap)
    after(editor.priceEchoBare, editor.price, gap)
    after(editor.priceInvalid, editor.price, gap)
    -- These two share a place, because a row shows only one of them.
    local echoed = editor._echoAfter or editor.price
    after(editor.reset, echoed, themeSpace("md", 8))
    after(editor.accept, echoed, themeSpace("md", 8))
    if lines == 1 then
        after(editor.stackLabel, editor.reset, wide)
    else
        at(editor.stackLabel, 2)
    end
    after(editor.stack, editor.stackLabel, gap)
    local last = editor.stack
    if quantityOnly then
        call(editor.stacksLabel, "Hide")
        call(editor.stacks, "Hide")
    else
        call(editor.stacksLabel, "Show")
        call(editor.stacks, "Show")
        after(editor.stacksLabel, editor.stack, themeSpace("md", 8))
        after(editor.stacks, editor.stacksLabel, gap)
        last = editor.stacks
    end
    if lines == 3 then
        at(editor.durationLabel, 3)
    else
        after(editor.durationLabel, last, wide)
    end
    after(editor.duration, editor.durationLabel, gap)
    -- Away from the controls of the post itself.
    if editor.hide ~= nil then
        call(editor.hide, "ClearAllPoints")
        call(editor.hide, "SetPoint", "RIGHT", editor, "TOPRIGHT", 0, -(lines - 0.5) * line)
    end
    call(editor.sold, "ClearAllPoints")
    call(editor.sold, "SetPoint", "RIGHT", editor, "TOPRIGHT", 0, -0.5 * line)
    call(editor.soldLabel, "ClearAllPoints")
    call(editor.soldLabel, "SetPoint", "RIGHT", editor.sold, "LEFT", -gap, 0)
    call(editor, "SetHeight", lines * line)
end

-- Measured the way `layoutEditor` places the controls; change both together.
function surface.durationLineWidth(editor, lines, quantityOnly)
    local gap, md, wide = themeSpace("sm", 4), themeSpace("md", 8), themeSpace("lg", 12)
    local function w(region) return tonumber(call(region, "GetWidth")) or 0 end
    local captions = { editor.priceLabel, editor.stackLabel, editor.durationLabel }
    local widest = 0
    for _, region in ipairs(captions) do
        widest = math.max(widest, math.ceil(UI.TextWidth(region, 0)))
    end
    local function caption(region)
        if lines > 1 then return widest end
        return math.ceil(UI.TextWidth(region, 0))
    end
    local duration = caption(editor.durationLabel) + gap + w(editor.duration)
    if lines == 3 then return duration end
    local shape = caption(editor.stackLabel) + gap + w(editor.stack)
    if not quantityOnly then
        shape = shape + md + math.ceil(UI.TextWidth(editor.stacksLabel, 0)) + gap
            + w(editor.stacks)
    end
    local width = shape + wide + duration
    if lines == 2 then return width end
    local press = math.max(w(editor.reset), w(editor.accept))
    return caption(editor.priceLabel) + gap + w(editor.price) + gap
        + UI.AUCTIONING_ECHO_ROOM + md + press + wide + width
end

-- At its widest, with the coin echo and the wider of the two presses.
function surface.priceLineWidth(editor)
    local gap, md = themeSpace("sm", 4), themeSpace("md", 8)
    local function w(region) return tonumber(call(region, "GetWidth")) or 0 end
    local widest = 0
    for _, region in ipairs({ editor.priceLabel, editor.stackLabel, editor.durationLabel }) do
        widest = math.max(widest, math.ceil(UI.TextWidth(region, 0)))
    end
    return widest + gap + w(editor.price) + gap + UI.AUCTIONING_ECHO_ROOM + md
        + math.max(w(editor.reset), w(editor.accept))
end

-- The sales estimate for a picked row whose list has no column for it. Drawn only where the price's
-- line has room beside its controls at their widest; else the row's hover says it.
function surface.paintEditorSold(view, editor, row, lines, width)
    local text = (lines or 1) >= 2 and surface.soldCell(row, true) or ""
    local list = view.queuePane and view.queuePane.list
    if text ~= "" and call(list, "ColumnShown", "sold") == true then text = "" end
    local shown = false
    if text ~= "" and (tonumber(width) or 0) > 0 then
        setResolver(editor.soldLabel, surface.soldTerm)
        call(editor.sold, "SetUntrusted", text)
        local pair = UI.TextWidth(editor.soldLabel, 0) + themeSpace("sm", 4)
            + UI.TextWidth(editor.sold, 0)
        shown = surface.priceLineWidth(editor) + themeSpace("lg", 12) + pair <= width
    end
    if not shown then
        clearLabel(editor.soldLabel)
        call(editor.sold, "SetUntrusted", "")
    end
    call(editor.soldLabel, shown and "Show" or "Hide")
    call(editor.sold, shown and "Show" or "Hide")
    return shown
end

function surface.soldTerm()
    return UI.OpenOnCapital(label("TOOLTIP_SOLD_PER_DAY", "est. sold per day"))
end

-- A stepper widens for its largest value, so the line with the duration and Hide may need one more
-- line.
function surface.hideLines(editor, lines, width, quantityOnly)
    if width == nil or width <= 0 then return lines end
    if editor.hide == nil and BBB.FIRST_OPEN ~= true then return lines end
    local need = editor.hide ~= nil
        and (themeSpace("lg", 12) + (tonumber(call(editor.hide, "GetWidth")) or 0)) or 0
    while lines < 3 and surface.durationLineWidth(editor, lines, quantityOnly) + need > width do
        lines = lines + 1
    end
    return lines
end

-- ── The posting rules ───────────────────────────────────────────────────────
--
-- The player's defaults, in `db.profile.auctioning`. They are edited here and never in Settings,
-- which holds no price control.

local RULE_TEXT = {
    open = function() return label("AUC_RULES_OPEN", "Posting rules") end,
    close = function() return label("AUC_RULES_CLOSE", "Back to your items") end,
    undercut = function() return label("AUC_RULES_UNDERCUT", "Undercut") end,
    undercutTip = function()
        return label("AUC_RULES_UNDERCUT_TIP", "0 matches the lowest listing's price.")
    end,
    silver = function()
        return label("AUC_RULES_UNDERCUT_SILVER", "Undercut in whole silver")
    end,
    floor = function() return label("AUC_RULES_FLOOR", "Min price") end,
    ceiling = function() return label("AUC_RULES_CEILING", "Max price") end,
    -- The code adds the "%", because the translation checks would read one in a text as a format
    -- mark.
    percent = function() return "% " .. label("AUC_RULES_OF_VALUE", "of value") end,
    -- Where the min price is also a share of the min buyout: that share's unit, and the caption of
    -- the share of value below it.
    ofBuyout = function() return "% " .. label("AUC_RULES_OF_BUYOUT", "of min buyout") end,
    atLeast = function() return label("AUC_RULES_AT_LEAST", "At least") end,
    vendor = function()
        if ask("AHPostRetailOrForever") == true then
            return label("AUC_RULES_VENDOR_MORE",
                "Never post if a vendor pays more unless typed")
        end
        return label("AUC_RULES_VENDOR", "Never post below the vendor price unless typed")
    end,
    duration = function() return label("AUC_EDIT_DURATION", "Duration") end,
    note = function()
        return label("AUC_RULES_NOTE",
            "An item's value is its market value, else its min buyout, else what you"
            .. " last posted it at.")
    end,
}

-- Classic Era in China has no price source, so the note also says where prices come from there.
function RULE_TEXT.noPool()
    return RULE_TEXT.note() .. " " .. label("AUC_RULES_ERA_NOTE",
        "On this version prices come from live listings and your last posted price.")
end

-- True where neither a price pool nor the player's own scans give this realm a market value. An
-- unresolved region is not an answer.
function surface.noValueSource()
    if ask("GetUploadRegionKey") == nil then return false end
    return ask("HasPricePool") == false and ask("LocalSweepOnlyMarket") ~= true
end

-- Why the last rule edit was refused; shown until one succeeds.
local rulesNote = nil

local function commitRule(field, value)
    if painting then return false end
    local ok, _, sentence = ask("SetAuctioningDefault", field, value)
    if ok == true then
        rulesNote = nil
    else
        rulesNote = type(sentence) == "string" and sentence or defaultEditRefusal()
    end
    BBB:AuctioningRefresh()
    return ok == true
end

-- Changes when a caption's width does, so the layout runs again.
function surface.captionsKey(editor)
    local key = ""
    for _, region in ipairs({ editor.priceLabel, editor.stackLabel, editor.stacksLabel,
        editor.durationLabel }) do
        key = key .. ":" .. math.ceil(UI.TextWidth(region, 0))
    end
    return key
end

-- As wide as the hint in any translation, shown or not, so typing moves nothing.
surface.PRICE_BOX_WIDTH = 110

function surface.fitPriceBox(editor)
    local box = type(editor) == "table" and editor.price or nil
    if type(box) ~= "table" or surface.inCoins(box) then return end
    local want = surface.PRICE_BOX_WIDTH
    if box.placeholder ~= nil then
        local need = math.ceil(UI.TextWidth(box.placeholder, 0)) + 2 * themeSpace("md", 8)
        if need > want then want = need end
    end
    if tonumber(call(box, "GetWidth")) ~= want then call(box, "SetWidth", want) end
end

function surface.inCoins(box)
    return type(UI.MoneyInCoins) == "function" and UI.MoneyInCoins(box) == true
end

function surface.moneyWidth(box, single)
    if type(UI.MoneyInputWidth) ~= "function" then return single end
    return UI.MoneyInputWidth(box, single) or single
end

function surface.fitRuleBoxes(rules)
    local grid = rules.grid
    if type(grid) ~= "table" then return end
    local moved = false
    for _, pair in ipairs({ { grid.copper, rules.undercut }, { grid.silver, rules.silver } }) do
        local row, want = pair[1], surface.moneyWidth(pair[2], 96)
        if type(row) == "table" and row.controlWidth ~= want then
            row.controlWidth, moved = want, true
        end
    end
    if moved and type(grid.Layout) == "function" then pcall(grid.Layout, grid) end
end

-- An empty or unreadable box changes nothing.
local function commitMoneyRule(field, box)
    if painting or type(box) ~= "table" then return end
    local copper, valid = box:Reparse()
    if not valid or copper == nil or copper == box._painted then return end
    commitRule(field, copper)
end

-- Echoes only an amount being typed, never the stored one the box already shows.
function surface.ruleEcho(echo, box, copper)
    if type(echo) ~= "table" then return false end
    local painted = type(box) == "table" and box._painted or nil
    local shown = copper ~= nil and copper ~= painted and not surface.inCoins(box)
    echo:SetCopper(shown and copper or nil)
    call(echo, shown and "Show" or "Hide")
    return shown
end

function surface.rulesNote()
    return surface.noValueSource() and RULE_TEXT.noPool() or RULE_TEXT.note()
end

local function buildRulesControls(rules)
    local header = rules._press or themeRow("header", 22)
    for _, handle in ipairs({ "grid", "grid2" }) do
        rules[handle] = UI.FieldRows(rules, { density = rules._density or "header", gap = "xs",
            labelMin = 96,
            point = { "TOPLEFT", rules, "TOPLEFT", 0, 0 } })
    end
    local grid, more = rules.grid, rules.grid2
    rules.undercutEcho = UI.MoneyText(rules, { mode = "table", justify = "LEFT", pad = false })
    rules.silverEcho = UI.MoneyText(rules, { mode = "table", justify = "LEFT", pad = false })
    rules.undercut = UI.MoneyInput(rules, { width = 96, height = header,
        onMode = function() surface.fitRuleBoxes(rules) end,
        onEnter = function() commitMoneyRule("undercut", rules.undercut) end,
        onChange = function(copper, valid)
            surface.ruleEcho(rules.undercutEcho, rules.undercut, valid and copper or nil)
        end })
    rules.silver = UI.MoneyInput(rules, { width = 96, height = header,
        onMode = function() surface.fitRuleBoxes(rules) end,
        onEnter = function() commitMoneyRule("undercutSilver", rules.silver) end,
        onChange = function(copper, valid)
            surface.ruleEcho(rules.silverEcho, rules.silver, valid and copper or nil)
        end })
    for _, pair in ipairs({ { rules.undercut, "undercut", rules.undercutEcho },
        { rules.silver, "undercutSilver", rules.silverEcho } }) do
        local box, field, echo = pair[1], pair[2], pair[3]
        if box ~= nil then
            call(box.echo, "Hide")
            if box.placeholder then box.placeholder:SetResolver(EDIT_TEXT.priceHint) end
            -- Hooked, not replaced, so the box's own handlers keep running.
            call(box, "HookScript", "OnEditFocusLost", function(self)
                commitMoneyRule(field, self)
            end)
            call(echo, "SetPoint", "LEFT", box, "RIGHT", themeSpace("sm", 4), 0)
            call(echo, "Hide")
            -- Explains an undercut of 0, the default on these clients.
            if ask("AHPostRetailOrForever") == true and type(UI.AttachTooltip) == "function" then
                UI.AttachTooltip(box, { bodyFn = RULE_TEXT.undercutTip })
            end
        end
    end
    -- Only clients that hold the min price to a share of the min buyout have this row.
    if ask("AuctioningFloorOffBuyout", true) == true then
        rules.buyout = UI.Stepper(rules, { min = 0, max = BBB.AUCTIONING_PERCENT_MAX or 10000,
            step = 5, width = 96, height = header, snap = BBB.FIRST_OPEN == true,
            onChange = function(value) commitRule("buyoutPercent", value) end })
    end
    rules.floor = UI.Stepper(rules, { min = 0, max = BBB.AUCTIONING_PERCENT_MAX or 10000,
        step = 5, width = 96, height = header, snap = BBB.FIRST_OPEN == true,
        onChange = function(value) commitRule("floorPercent", value) end })
    rules.ceiling = UI.Stepper(rules, { min = 0, max = BBB.AUCTIONING_PERCENT_MAX or 10000,
        step = 5, width = 96, height = header, snap = BBB.FIRST_OPEN == true,
        onChange = function(value) commitRule("ceilingPercent", value) end })
    for _, handle in ipairs({ "buyout", "floor", "ceiling" }) do
        if handle ~= "buyout" or rules.buyout ~= nil then
            local unit = UI.Label(rules, { font = "small", color = "text.mid" })
            setResolver(unit, handle == "buyout" and RULE_TEXT.ofBuyout or RULE_TEXT.percent)
            if rules[handle] ~= nil then
                call(unit, "SetPoint", "LEFT", rules[handle], "RIGHT", themeSpace("sm", 4), 0)
            end
            rules[handle .. "Unit"] = unit
            -- A text region takes no mouse, so a frame over the words carries their hover.
            local tip = handle ~= "buyout" and unit ~= nil and UI.Frame(rules, {}) or nil
            if tip ~= nil then
                call(tip, "SetPoint", "TOPLEFT", unit, "TOPLEFT", 0, 0)
                call(tip, "SetPoint", "BOTTOMRIGHT", unit, "BOTTOMRIGHT", 0, 0)
                call(tip, "EnableMouse", true)
                if type(UI.AttachTooltip) == "function" then
                    UI.AttachTooltip(tip, { bodyFn = surface.rulesNote })
                end
                rules[handle .. "Tip"] = tip
            end
        end
    end
    -- The caption belongs to the check box, so a click on the words ticks it too.
    rules.vendor = UI.CheckBox(rules, {
        row = true, text = RULE_TEXT.vendor, font = "small", color = "text.mid",
        height = header,
        onToggle = function(on) commitRule("vendorFloor", on == true) end,
    })
    rules.duration = UI.Dropdown(rules, {
        items = DURATION_ITEMS, width = 96, height = header,
        selected = "medium",
        onSelect = function(id) commitRule("durationCode", id) end,
    })
    surface.chainBoxes({ rules.undercut, rules.silver,
        type(rules.buyout) == "table" and rules.buyout.box,
        type(rules.floor) == "table" and rules.floor.box,
        type(rules.ceiling) == "table" and rules.ceiling.box }, 5)
    if grid ~= nil and more ~= nil then
        grid:AddRow("copper", { labelResolver = RULE_TEXT.undercut, kind = "control",
            control = rules.undercut, controlWidth = surface.moneyWidth(rules.undercut, 96) })
        grid:AddRow("silver", { labelResolver = RULE_TEXT.silver, kind = "control",
            control = rules.silver, controlWidth = surface.moneyWidth(rules.silver, 96) })
        if rules.buyout ~= nil then
            grid:AddRow("buyout", { labelResolver = RULE_TEXT.floor, kind = "control",
                control = rules.buyout, controlWidth = 96 })
        end
        grid:AddRow("floor", { labelResolver = RULE_TEXT.floor, kind = "control",
            control = rules.floor, controlWidth = 96 })
        more:AddRow("ceiling", { labelResolver = RULE_TEXT.ceiling, kind = "control",
            control = rules.ceiling, controlWidth = 96 })
        more:AddRow("duration", { labelResolver = RULE_TEXT.duration, kind = "control",
            control = rules.duration, controlWidth = 96 })
        rules.undercutLabel = grid.copper and grid.copper.label or nil
        rules.silverLabel = grid.silver and grid.silver.label or nil
        rules.buyoutLabel = grid.buyout and grid.buyout.label or nil
        rules.floorLabel = grid.floor and grid.floor.label or nil
        rules.ceilingLabel = more.ceiling and more.ceiling.label or nil
        rules.durationLabel = more.duration and more.duration.label or nil
    end
    rules.refusalMark = UI.Badge(rules, { width = 16, state = "warn" })
    rules.refusal = UI.TextBlock(rules, { maxLines = 3, font = "small", color = "text.hi" })
    call(rules.refusalMark, "Hide")
    call(rules.refusal, "Hide")
end

local function buildRules(view)
    local pane = view.queuePane
    if type(pane) ~= "table" then return nil end
    local rules = UI.Frame(pane, { material = "band" })
    if rules == nil then return nil end
    pane.rules = rules
    rules._press = surface.pressHeight(view.kind)
    rules._density = view.kind == "window" and "bar" or "header"
    local was = painting
    painting = true
    pcall(buildRulesControls, rules)
    painting = was
    local rowHeight = themeRow("nav", 24)
    call(rules, "SetPoint", "TOPLEFT", pane, "TOPLEFT", 0, -rowHeight - themeSpace("sm", 4))
    call(rules, "SetPoint", "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0)
    call(rules, "Hide")
    -- Marked as painted so the first paint of the closed panel empties the boxes.
    rules._painted = true
    pane.rulesToggle = UI.Button(pane, {
        kind = "ghost", fit = true, minWidth = 80, height = rules._press,
        key = "AUC_RULES_OPEN", fallback = "Posting rules",
        point = { "RIGHT", pane, "TOPRIGHT", 0, -rowHeight / 2 },
        onClick = function() BBB:AuctioningToggleRules() end,
    })
    call(pane.rulesToggle, "Refresh")
    if pane.counts ~= nil and pane.rulesToggle ~= nil then
        call(pane.counts, "ClearAllPoints")
        call(pane.counts, "SetPoint", "LEFT", pane.title or pane,
            pane.title and "RIGHT" or "TOPLEFT", themeSpace("md", 8), 0)
        call(pane.counts, "SetPoint", "RIGHT", pane.rulesToggle, "LEFT",
            -themeSpace("md", 8), 0)
    end
    return rules
end

-- `beside` puts the second grid and the vendor floor next to the first, in the auction house's
-- pane.
local function layoutRules(rules, width, pad, beside)
    if type(rules) ~= "table" then return end
    pad = tonumber(pad) or 0
    beside = beside == true
    if rules._pad ~= pad or rules._beside ~= beside then
        rules._pad, rules._beside = pad, beside
        if type(rules.surface) == "table" then
            call(rules.surface, "SetShown", pad > 0 and not beside)
        end
        if type(rules.well) == "table" then call(rules.well, "SetShown", beside) end
        call(rules.grid, "ClearAllPoints")
        call(rules.grid, "SetPoint", "TOPLEFT", rules, "TOPLEFT", pad, -pad)
    end
    local grid, more = rules.grid, rules.grid2
    local xs = themeSpace("xs", 2)
    local w = tonumber(width)
    local inner = (w ~= nil and w > 0) and math.max(1, w - 2 * pad) or nil
    local gutter = themeSpace("xxl", 24)
    -- Side by side only once the client has given a width.
    beside = beside and inner ~= nil
    local column = beside and math.floor((inner - gutter) / 2) or inner
    local top, right = pad, pad
    local x = pad + (column or 0) + gutter
    if grid ~= nil and more ~= nil then
        local applies = rules._undercutRows
        grid:ShowRow("copper", applies == nil or applies == "copper")
        grid:ShowRow("silver", applies == nil or applies == "silver")
        if rules.buyout ~= nil then grid:ShowRow("buyout", rules._buyoutRow == true) end
        if column ~= nil then
            call(grid, "SetWidth", column)
            call(more, "SetWidth", column)
        end
        -- Stacked grids share one caption column.
        local shared = nil
        if not beside then shared = math.max(grid:LabelWidth(), more:LabelWidth()) end
        grid:SetLabelWidth(shared)
        more:SetLabelWidth(shared)
        top = pad + grid:Layout()
        call(more, "ClearAllPoints")
        if beside then
            right = pad + more:Layout()
        else
            call(more, "SetPoint", "TOPLEFT", rules, "TOPLEFT", pad, -(top + xs))
            top = top + xs + more:Layout()
        end
    end
    if beside and more ~= nil then
        call(more, "SetPoint", "TOPLEFT", rules, "TOPLEFT", x, -pad)
    end
    local header = rules._press or themeRow("header", 22)
    -- Across the whole width: beside the other controls a translation or a larger text scale was
    -- cut off.
    if rules.vendor ~= nil then
        call(rules.vendor, "ClearAllPoints")
        if beside then
            right = right + xs
            call(rules.vendor, "SetPoint", "TOPLEFT", rules, "TOPLEFT", x, -right)
            call(rules.vendor, "SetPoint", "TOPRIGHT", rules, "TOPRIGHT", -pad, -right)
            right = right + header
        else
            top = top + xs
            call(rules.vendor, "SetPoint", "TOPLEFT", rules, "TOPLEFT", pad, -top)
            call(rules.vendor, "SetPoint", "TOPRIGHT", rules, "TOPRIGHT", -pad, -top)
            top = top + header
        end
    end
    top = math.max(top, right)
    local function fitted(block)
        if type(block.Fit) == "function" then pcall(block.Fit, block) end
        if type(block.ContentHeight) ~= "function" then return 0 end
        local ok, measured = pcall(block.ContentHeight, block)
        return (ok and type(measured) == "number") and measured or 0
    end
    local function across(block, left, y)
        call(block, "ClearAllPoints")
        call(block, "SetPoint", "TOPLEFT", rules, "TOPLEFT", left, -y)
        call(block, "SetPoint", "TOPRIGHT", rules, "TOPRIGHT", -pad, -y)
    end
    if not rules._refused then return end
    local refusalLeft = pad + 16 + themeSpace("xs", 2)
    across(rules.refusal, refusalLeft, top)
    local refusalHeight = math.max(fitted(rules.refusal) + 2, themeRow("compact", 16))
    -- In a short panel the gap above the refusal shrinks, so its line still ends inside the panel.
    local gap = themeSpace("md", 8)
    local height = call(rules, "GetHeight")
    if type(height) == "number" and height > 0 then
        local room = height - pad - top - refusalHeight
        if room < gap then gap = math.max(0, math.floor(room)) end
    end
    top = top + gap
    call(rules.refusalMark, "ClearAllPoints")
    call(rules.refusalMark, "SetPoint", "TOPLEFT", rules, "TOPLEFT", pad, -top)
    across(rules.refusal, refusalLeft, top + 2)
end

-- A button press can arrive before the focused rule has committed its value.
function surface.finishRuleEdit()
    for _, view in ipairs(views) do
        local rules = view.queuePane and view.queuePane.rules
        if rules and rules._painted then
            for _, key in ipairs({ "undercut", "silver", "buyout", "floor", "ceiling" }) do
                local field = rules[key]
                local box = field and (field.box or field)
                if call(box, "HasFocus") then
                    if type(box.IsValid) == "function" and call(box, "IsValid") == false then
                        rulesNote = call(box, "InvalidReason") or defaultEditRefusal()
                        BBB:AuctioningRefresh()
                        return false
                    end
                    rulesNote = nil
                    call(box, "ClearFocus")
                    return rulesNote == nil
                end
            end
        end
    end
    return true
end

--- `open` nil toggles. Opening drops the focused row: the rules cover the list, and no press may
--- stay armed over a row the player cannot see.
function BBB:AuctioningToggleRules(open)
    if open == nil then open = not rulesOpen end
    if rulesOpen and not open and not surface.finishRuleEdit() then return true end
    rulesOpen = open and true or false
    releaseEditorFocus()
    if rulesOpen then
        standDownPresses()
        selected = nil
        editNote = nil
        surface.lastPosted, surface.notPosted = nil, nil
    end
    BBB:AuctioningRefresh()
    return rulesOpen
end

local function paintRules(view)
    local pane = view.queuePane
    local rules = type(pane) == "table" and pane.rules or nil
    if type(rules) ~= "table" then return end
    local toggle = pane.rulesToggle
    local inPane = surface.inPane(view)
    if toggle ~= nil then
        if rulesOpen then
            call(toggle, "SetKey", "AUC_RULES_CLOSE", "Back to your items")
        else
            call(toggle, "SetKey", "AUC_RULES_OPEN", "Posting rules")
        end
        call(toggle, (rulesOpen and inPane) and "Hide" or "Show")
    end
    if rulesOpen and inPane and rules.well == nil then
        local material = UI.Material
        local ok, well = false, nil
        if type(material) == "table" and type(material.surface) == "function" then
            ok, well = pcall(material.surface, rules, "well", { grain = false,
                sideDepth = "corner" })
        end
        rules.well = (ok and type(well) == "table") and well or false
        rules._pad = nil
    end
    if not rulesOpen then
        -- A closed panel holds no figures; they are painted again from the stored rules when it
        -- opens.
        if rules._painted then
            rules._painted = false
            local was = painting
            painting = true
            for _, handle in ipairs({ "undercut", "silver" }) do
                local box = rules[handle]
                if type(box) == "table" and type(box.SetCopper) == "function" then
                    pcall(box.SetCopper, box, nil)
                    box._painted = nil
                end
            end
            surface.ruleEcho(rules.undercutEcho, rules.undercut, nil)
            surface.ruleEcho(rules.silverEcho, rules.silver, nil)
            clearLabel(rules.refusal)
            for _, handle in ipairs({ "buyout", "floor", "ceiling" }) do
                local stepper = rules[handle]
                if type(stepper) == "table" and type(stepper.box) == "table" then
                    pcall(stepper.box.SetContents, stepper.box, "")
                end
            end
            painting = was
        end
        call(rules, "Hide")
        call(pane.list, "Show")
        return
    end
    rules._painted = true
    call(pane.list, "Hide")
    call(rules, "Show")
    local defaults = ask("AuctioningDefaults")
    if type(defaults) ~= "table" then return end
    -- Undercuts are in copper where the auction house takes copper prices and in silver where it
    -- does not. Both rows show when that cannot be read.
    local grain = ask("AHPostPriceGrain")
    local applies = nil
    if type(grain) == "number" then applies = grain > 1 and "silver" or "copper" end
    rules._undercutRows = applies
    setResolver(rules.silverLabel, applies == "silver" and RULE_TEXT.undercut or RULE_TEXT.silver)
    painting = true
    for _, pair in ipairs({
        { rules.undercut, defaults.undercut, rules.undercutEcho, rules.undercutLabel, "copper" },
        { rules.silver, defaults.undercutSilver, rules.silverEcho, rules.silverLabel, "silver" },
    }) do
        local box, copper, echo, caption, which = pair[1], pair[2], pair[3], pair[4], pair[5]
        local shown = applies == nil or applies == which
        if type(box) == "table" then
            if type(UI.MoneyInputGrain) == "function" then UI.MoneyInputGrain(box, grain) end
            if shown then
                call(box, "Show")
                call(caption, "Show")
                local ok, focused = pcall(function() return box:HasFocus() end)
                if not (ok and focused) and box._painted ~= copper then
                    pcall(box.SetCopper, box, copper)
                    box._painted = copper
                    surface.ruleEcho(echo, box, nil)
                end
            else
                -- Hidden and emptied, so nothing reads a figure off it.
                pcall(box.SetCopper, box, nil)
                box._painted = nil
                surface.ruleEcho(echo, box, nil)
                call(box, "Hide")
                call(caption, "Hide")
            end
        end
    end
    surface.fitRuleBoxes(rules)
    -- With a share of the min buyout, that row is the min price and the share of value reads "At
    -- least".
    local shared = rules.buyout ~= nil and ask("AuctioningFloorOffBuyout") == true
    rules._buyoutRow = shared
    setResolver(rules.floorLabel, shared and RULE_TEXT.atLeast or RULE_TEXT.floor)
    if type(rules.buyout) == "table" then
        for _, part in ipairs({ rules.buyout, rules.buyoutUnit, rules.buyoutLabel }) do
            call(part, shared and "Show" or "Hide")
        end
        if not shared and type(rules.buyout.box) == "table" then
            pcall(rules.buyout.box.SetContents, rules.buyout.box, "")
        end
    end
    -- Never while the player types in it.
    for _, pair in ipairs({ { shared and rules.buyout or nil, defaults.buyoutPercent },
        { rules.floor, defaults.floorPercent },
        { rules.ceiling, defaults.ceilingPercent } }) do
        local stepper = pair[1]
        if type(stepper) == "table" and not stepperFocused(stepper) then
            pcall(stepper.SetValue, stepper, pair[2], true)
        end
    end
    if type(rules.vendor) == "table" then pcall(rules.vendor.SetChecked, rules.vendor, defaults.vendorFloor) end
    if type(rules.duration) == "table" then
        pcall(rules.duration.Select, rules.duration, defaults.durationCode)
        call(rules.duration, "Refresh")
    end
    painting = false
    local note = rulesNote
    rules._refused = note ~= nil
    if note ~= nil then
        setResolver(rules.refusal, function() return note end)
        call(rules.refusal, "Show")
        call(rules.refusalMark, "Show")
    else
        clearLabel(rules.refusal)
        call(rules.refusal, "Hide")
        call(rules.refusalMark, "Hide")
    end
    layoutRules(rules, type(rules.GetWidth) == "function" and rules:GetWidth() or nil,
        inPane and (tonumber(UI.LIST_LEFT_GUTTER) or 8) or select(2, surface.detailPad(view)),
        inPane)
end

local function buildDetail(view, host)
    local detail = UI.Frame(host, { height = UI.AUCTIONING_DETAIL_HEIGHT, material = "card" })
    if detail == nil then return nil end
    view.detail = detail
    view.queuePane.detail = detail
    buildEditor(detail, view)
    surface.padDetail(view)
    local infoY = -UI.AUCTIONING_DETAIL_HEIGHT / 2
    detail.depositLabel = UI.Label(detail, {
        font = "small", color = "text.mid",
        point = { "LEFT", detail, "BOTTOMLEFT", 0, -infoY },
    })
    detail.deposit = UI.MoneyText(detail, {
        mode = "table", justify = "LEFT",
        point = { "LEFT", detail.depositLabel or detail, "RIGHT", themeSpace("sm", 4), 0 },
    })
    -- Long for translations and for a blocked row's reason; a row that cannot post has no editor,
    -- which leaves the room.
    detail.note = UI.TextBlock(detail, {
        maxLines = 5, font = "small", color = "text.mid",
    })
    return detail
end

-- ── The presses ─────────────────────────────────────────────────────────────

local inFlight = Surface.inFlight

-- Failures that stop the press without ending it: the row now shows why, and the next paint sets
-- the bar from it.
local STOP_CODES = {
    revalidation_diff = true, price_stale = true, awaiting_client_confirmation = true,
    -- A bag row that lost its price now asks for one.
    needs_price = true,
    -- A task-list row with a posting cap waits for the read of the player's own auctions to measure
    -- it.
    owned_unread = true,
    -- The game's message gate was shut, so nothing was sent; the press returns when it opens.
    client_busy = true,
    -- The stack's slot is locked, so nothing was sent; the press returns when the lock clears.
    sell_slot = true, slot_locked = true,
    -- The task list changed under the row, which is drawn and priced again.
    plan_changed = true,
    -- What has to stay in the bags cannot be read yet, or the item: the row waits, and nothing was sent.
    need_unread = true, item_data_pending = true,
}

-- Holds a row's press down after a refusal at the game's message gate. When the gate opens the
-- press is armed again; only the player's next click posts.
function surface.gateHeld(row)
    local wait = surface.gateWait
    if wait == nil or type(row) ~= "table" or wait.taskUid ~= row.taskUid then return false end
    if ask("AHPostGateOpen") ~= false then
        surface.gateWait = nil
        return false
    end
    return true
end

-- A shut gate alone does not take the press down: `holdPress` draws it not ready on Retail and WoW
-- Forever.
function surface.gateShut(row)
    return surface.gateHeld(row)
end

-- A typed price does not age.
function surface.typedRow(row)
    return type(row) == "table" and row.source == "local" and type(row.live) == "table"
        and row.live.basis == "fixed"
end

-- On Retail and WoW Forever a press that must wait stays in place and is drawn not ready; it is
-- never moved or given another target. Returns why: "gate", "read", "lock" or nil. The bar names
-- the wait only after `QUIET_WAIT` seconds.
surface.QUIET_WAIT = 2

function surface.holdPress(bar, row, primary)
    local why = nil
    if primary ~= nil and row ~= nil and not inFlight(primary)
        and ask("AHPostRetailOrForever") == true then
        if ask("AHPostGateOpen") == false then
            why = "gate"
        elseif row.pricing and not surface.typedRow(row) then
            why = "read"
        elseif surface.lockHeld(row) then
            why = "lock"
        end
    end
    for _, press in ipairs({ bar.post, bar.accept }) do
        if press ~= nil then call(press, "SetNotReady", why ~= nil and press == primary) end
    end
    if why == "gate" then surface.pollGate() end
    local since = bar.heldSince
    if why == nil then
        bar.heldSince = nil
    elseif since == nil then
        bar.heldSince = { at = frameNow(), why = why }
        if type(BBB.ClientAfter) == "function" then
            BBB.ClientAfter(surface.QUIET_WAIT, scheduleRefresh)
        end
    else
        since.why = why
    end
    return why
end

-- The client can open the gate without an event, so it is read each second while a press waits on
-- it.
function surface.pollGate()
    if surface.gatePolling or type(BBB.ClientAfter) ~= "function" then return end
    surface.gatePolling = true
    if not BBB.ClientAfter(1, function()
        surface.gatePolling = nil
        if visitOpen then scheduleRefresh() end
    end) then
        surface.gatePolling = nil
    end
end

-- On Retail and WoW Forever, whether this wait is too ordinary to name at once: the gate's, or the
-- focused row's own search. A market scan or a price check the player started is named.
function surface.quietWait(state)
    if ask("AHPostRetailOrForever") ~= true then return false end
    if state == "building" then
        local queue = ask("AHPostQueueState")
        return not (type(queue) == "table" and queue.building == true)
    end
    return state == "throttled" and not surface.scanHoldsGate()
end

function surface.scanHoldsGate()
    return ask("AHScanHoldsHouse") == true
end

-- Repaints once when the reading outlives the press's window, to draw the press stale (Retail and
-- WoW Forever).
function surface.staleTick(readAt)
    local window = surface.pressWindow()
    local now = frameNow()
    if readAt == nil or window == nil or now == nil or type(BBB.ClientAfter) ~= "function" then
        return
    end
    local edge = readAt + window
    if surface.staleEdge == edge or edge < now then return end
    surface.staleEdge = edge
    BBB.ClientAfter(edge - now + 0.05, function()
        if surface.staleEdge ~= edge then return end
        surface.staleEdge = nil
        scheduleRefresh()
    end)
end

function surface.heldLong(bar, why)
    local since = bar.heldSince
    if since == nil or (why ~= nil and since.why ~= why) then return false end
    local now = frameNow()
    return since.at == nil or now == nil or (now - since.at) >= surface.QUIET_WAIT
end

-- Holds the press down while its stack's slot is locked. ITEM_LOCK_CHANGED repaints, and the press
-- returns once the lock clears.
function surface.lockHeld(row)
    local wait = surface.lockWait
    if wait == nil or type(row) ~= "table" or wait.taskUid ~= row.taskUid then return false end
    local code = ask("AHPostStackHeld", row.taskUid)
    if code == nil then
        surface.lockRelease()
        return false
    end
    wait.code = code
    return true
end

function surface.lockText()
    local wait = surface.lockWait
    return (wait ~= nil and ask("AHPostRowText", wait.code)) or ""
end

-- The plan changed this task under the same revision. The press is handed on to the lane's own
-- confirm, which stops it and says so.
function surface.replanned(ctx, row)
    local opts = type(ctx) == "table" and type(ctx.opts) == "table" and ctx.opts or nil
    return opts ~= nil and opts.shapeKey ~= nil and row.shapeKey ~= nil
        and opts.shapeKey ~= row.shapeKey
end

function surface.pressFailure(code)
    if code == "client_busy" then return ask("AHPostRowText", code) end
    return nil
end

-- The deposit is added where the lane read one: on the legacy house it is only known at the click.
local function postOutcomeSentence(outcome, record)
    local deposit = outcome == "confirmed" and type(record) == "table"
        and surface.shownDeposit(record.depositCopper) or nil
    local clientError = type(record) == "table" and record.clientError or nil
    local stopped = type(record) == "table" and record.stopped or nil
    return function()
        local text = ask("AHPostOutcomeText", outcome, clientError, stopped) or ""
        local coins = deposit ~= nil and surface.coins(deposit) or nil
        if coins ~= nil then
            text = metaText(text, BBB.FormatLabel("AUC_OUTCOME_DEPOSIT", "deposit %s", coins))
        end
        return text
    end
end

-- Failures the game itself answered with; only these may say that the game refused.
surface.CLIENT_REFUSALS = { client_refused = true, client_error = true, commit_failed = true,
    action_blocked = true, action_forbidden = true }

-- Both amounts as coins, or nil where either is missing.
function surface.fundsText(funds)
    if type(funds) ~= "table" then return nil end
    local need, have = surface.coins(funds.needed), surface.coins(funds.have)
    if need == nil or have == nil then return nil end
    return BBB.FormatLabel("AH_POST_BLOCK_INSUFFICIENT_FUNDS_NAMED",
        "this auction's deposit is %s and you have %s", need, have)
end

-- Why the lane stopped a post before any client call.
function surface.laneRefusalText(uid, code)
    return function()
        local row = uid ~= nil and ask("AHPostRow", uid) or nil
        if type(row) == "table" and row.reason == code and type(row.sentence) == "string"
            and row.sentence ~= "" then
            return code == "insufficient_funds" and surface.fundsText(row.funds)
                or row.sentence
        end
        return ask("AHPostRowText", code, row) or UI.DisarmedText()
    end
end

local function barOf(press)
    for _, view in ipairs(views) do
        local bar = view.bar
        if type(bar) == "table" and (bar.post == press or bar.accept == press) then
            return bar
        end
    end
    return nil
end

-- ── A press handed on by a click on the bar ─────────────────────────────────
--
-- A click here often puts another press, or the same one over new numbers, on the spot just
-- clicked. So that a double-click cannot post what nobody saw, the next armed press must have been
-- on screen for `UI.CONFIRM_SETTLE_SECONDS`. `exempt` spares the very press that was clicked.
function surface.noteHandOn(view, exempt)
    surface.handOn = {
        view = view,
        fromPress = (exempt and type(view) == "table") and view.armedPress or nil,
        fromKey = (exempt and type(view) == "table") and view.armedKey or nil,
    }
    return true
end

function surface.viewOfPress(press)
    if press == nil then return nil end
    for _, view in ipairs(views) do
        local bar = view.bar
        if type(bar) == "table" and (bar.post == press or bar.accept == press) then
            return view
        end
    end
    return nil
end

-- When this press was first shown, if it must wait before it acts, else nil. `plain` marks a press
-- that is not a confirm button.
function surface.settleFor(view, press, key, plain)
    local pending = surface.handOn
    if type(pending) ~= "table" or press == nil then return nil end
    if pending.view ~= nil and pending.view ~= view then return nil end
    -- What a pick or a hover left waits for the posting press.
    if plain and pending.primaryOnly then return nil end
    if not plain and call(press, "Mechanism") ~= "insecure-call" then return nil end
    if pending.press ~= press or pending.key ~= key then
        local now = frameNow()
        if pending.at ~= nil and now ~= nil
            and (now - pending.at) >= (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
            surface.handOn = nil
            return nil
        end
        pending.exempt = pending.at == nil and press == pending.fromPress
            and key == pending.fromKey
        pending.press, pending.key, pending.at = press, key, now
    end
    if pending.exempt then return nil end
    return pending.at
end

-- Plain presses at the primary's edge need the same wait, and they are no confirm buttons, so it is
-- kept here: `edgeSettling` ignores a click that comes too soon.
function surface.settleEdge(view, bar, primary)
    local open = primary == nil or call(primary, "Mechanism") == "player-executes"
    local edge = open and bar:Secondary() or nil
    if edge ~= nil and edge ~= bar.clientConfirm and edge ~= bar.build
        and edge ~= bar.pause then
        edge = nil
    end
    local key = nil
    if edge == bar.pause then
        key = "pause"
    elseif edge == bar.clientConfirm then
        -- Another held post makes this a new press.
        local held = (shownHeld ~= nil and shownHeld.taskUid == selected) and shownHeld or nil
        key = table.concat({ "client", tostring(selected),
            tostring(held and held.quantity), tostring(held and held.unitCopper) }, "\1")
    elseif edge == bar.build then
        key = "build"
    end
    local at = edge ~= nil and surface.settleFor(view, edge, key, true) or nil
    bar.edgeShown = at ~= nil and { press = edge, at = at } or nil
    return at
end

function surface.edgeSettling(bar, press)
    local shown = type(bar) == "table" and bar.edgeShown or nil
    if type(shown) ~= "table" or shown.press ~= press then return false end
    local now = frameNow()
    return now ~= nil and (now - shown.at) < (UI.CONFIRM_SETTLE_SECONDS or 0.4)
end

-- The item is kept because a bag row leaves the list once its last stack is posted.
function surface.notePosted(uid, press)
    local outcome = ask("AHPostOutcome")
    if type(outcome) ~= "table" or outcome.taskUid ~= uid then outcome = nil end
    local ctx = surface.lastContext
    local itemId = (type(ctx) == "table" and ctx.taskUid == uid) and ctx.itemId or nil
    if itemId == nil and uid ~= nil then
        local row = ask("AHPostRow", uid)
        itemId = type(row) == "table" and row.itemId or nil
    end
    surface.lastPosted = { taskUid = uid, bar = barOf(press), itemId = itemId,
        quantity = outcome and outcome.quantity or nil,
        asked = outcome and outcome.asked or nil,
        totalCopper = outcome and outcome.totalCopper or nil,
        depositCopper = outcome and outcome.depositCopper or nil }
    surface.addToRun(surface.lastPosted)
end

function surface.lastPostedText()
    return surface.postedText(surface.lastPosted)
end

function surface.postedText(rec)
    if type(rec) ~= "table" then return "" end
    local qty, total = tonumber(rec.quantity), tonumber(rec.totalCopper)
    local coins = total ~= nil and surface.coins(total) or nil
    local text
    if rec.itemId ~= nil and qty ~= nil and qty > 0 and coins ~= nil then
        local name = type(UI.ItemName) == "function" and UI.ItemName(rec.itemId, scheduleRefresh)
            or nil
        if type(name) ~= "string" or name == "" then name = TEXT.itemFallback(rec.itemId) end
        local asked = tonumber(rec.asked)
        if asked ~= nil and asked > qty then
            -- The game listed only part of the post; the rest stays on the row.
            text = BBB.FormatLabel("AUC_LISTED_PART", "listed %s ×%d of %d for %s", name,
                math.floor(qty), math.floor(asked), coins)
        else
            text = TEXT.listedNamed(name, math.floor(qty), coins)
        end
    else
        text = ask("AHPostOutcomeText", "confirmed") or ""
    end
    local deposit = surface.shownDeposit(rec.depositCopper)
    local depositCoins = deposit ~= nil and surface.coins(deposit) or nil
    if depositCoins ~= nil then
        text = metaText(text, BBB.FormatLabel("AUC_OUTCOME_DEPOSIT", "deposit %s",
            depositCoins))
    end
    return text
end

-- The run's totals once nothing is left to post; the last post's line where a post's figures were
-- not read.
function surface.runText()
    local run, last = surface.run, surface.lastPosted
    if type(run) ~= "table" or run.totalCopper == nil or run.quantity == nil then
        return surface.lastPostedText()
    end
    if run.items == 1 and type(last) == "table" then
        return surface.postedText({ itemId = last.itemId, quantity = run.quantity,
            asked = last.quantity == run.quantity and last.asked or nil,
            totalCopper = run.totalCopper, depositCopper = run.depositCopper })
    end
    local text = BBB.FormatLabel("AUC_LISTED_RUN", "listed %d items for %s", run.items,
        surface.coins(run.totalCopper) or "")
    local deposit = surface.shownDeposit(run.depositCopper)
    local depositCoins = deposit ~= nil and surface.coins(deposit) or nil
    if depositCoins == nil then return text end
    return metaText(text, BBB.FormatLabel("AUC_OUTCOME_DEPOSIT", "deposit %s", depositCoins))
end

-- A client text with a "%" in it is a template for the client to fill, so it is left out.
local function warningLine(record)
    local sentence = type(record) == "table" and record.sentence or nil
    local text = type(record) == "table" and record.warningText or nil
    return function()
        local out = type(sentence) == "string" and sentence or ""
        if type(text) == "string" and text ~= "" and not text:find("%", 1, true) then
            out = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", out, text)
        end
        return out
    end
end

-- Searches the focused row again when its price is too old to post at.
local function repriceFocused(uid)
    if uid == nil or uid ~= selected or not visitOpen then return false end
    local _, _, refused = ask("AHPostFocus", uid, { reread = true })
    scheduleRefresh()
    -- A reason here means no new search went out and the old reading stands.
    return true, refused
end

-- The stop a press over a reading grown too old leaves on the bar: `low`, whether the bar called
-- the price a low one at that very click. Asked before the row is read again.
function surface.staleStop(uid)
    return { taskUid = uid, kind = "stale", low = surface.lowText(ask("AHPostRow", uid)) ~= nil }
end

-- Says why a Refresh read nothing, so the bar does not claim a new price check.
function surface.refreshRefused(uid, refused)
    if uid == nil or refused == nil then return false end
    surface.notPosted = { taskUid = uid, kind = "searches",
        sentence = refused == "scan_running" and STATE_TEXT.sweep_in_flight()
            or STATE_TEXT.budget_spent() }
    if refused == "scan_running" then surface.oweReread(uid) end
    return true
end

-- On Retail and WoW Forever, a read that the market scan turned back is made once the scan ends.
function surface.oweReread(uid)
    if uid == nil or surface.rereadOwed == uid or ask("AHPostRetailOrForever") ~= true then
        return
    end
    surface.rereadWatch = surface.rereadWatch or {}
    UI.SweepHold.watch(surface.rereadWatch, surface.rereadAfterScan, surface.visitOpen)
    if surface.rereadWatch.shown ~= nil then surface.rereadOwed = uid end
end

function surface.rereadAfterScan()
    local uid = surface.rereadOwed
    if uid == nil then return end
    if UI.SweepHold.which() ~= nil then
        UI.SweepHold.watch(surface.rereadWatch, surface.rereadAfterScan, surface.visitOpen)
        return
    end
    surface.rereadOwed = nil
    if uid ~= selected or not visitOpen then return end
    if surface.notPosted ~= nil and surface.notPosted.taskUid == uid then surface.notPosted = nil end
    repriceFocused(uid)
end

-- How long a reading may stand under a press on Retail and WoW Forever; nil elsewhere, for the
-- kit's own limit.
function surface.pressWindow()
    if ask("AHPostRetailOrForever") ~= true then return nil end
    return tonumber((ask("AHPostRevalidateMaxAge")))
end

function surface.drawsSettle()
    return ask("AHPostRetailOrForever") == true
end

-- A later search of the same item has overtaken this reading, so date it past the window: the press
-- then asks for a new one.
function surface.crossedAt(row, readAt)
    if readAt == nil or not row.crossed or ask("AHPostRetailOrForever") ~= true then return readAt end
    local window, now = surface.pressWindow(), frameNow()
    if window == nil or now == nil then return readAt end
    return math.min(readAt, now - window - 1)
end

-- Everything a click would post, on Retail and WoW Forever. When any of it changes the press must
-- stand before it acts.
function surface.figuresKey(uid, row, quantity, unit, acceptDiff)
    if ask("AHPostRetailOrForever") ~= true then return nil end
    return table.concat({ tostring(uid), tostring(row.itemId), tostring(row.variant),
        tostring(row.shapeKey), tostring(quantity), tostring(row.stackSize),
        tostring(row.numStacks), tostring(unit), tostring(row.durationHours),
        tostring(acceptDiff == true) }, "\1")
end

function surface.pressFigures(ctx)
    local opts = type(ctx) == "table" and ctx.opts or nil
    return type(opts) == "table" and opts.figures or nil
end

-- After a post the game never confirmed, says the way past it on Retail and WoW Forever.
function surface.unknownHold()
    if ask("AHPostRetailOrForever") ~= true then return nil end
    return "AUC_UNKNOWN_WAY_OUT", TEXT.unknownWayOut()
end

-- The player is posting, so the reads that follow a post wait: they would shut the game's gate
-- under the next press.
function surface.noteActive()
    if ask("AHPostRetailOrForever") ~= true then return false end
    return ask("OwnedAuctionsNoteActivity") == true
end

-- The client is still listing an earlier post as several auctions.
function surface.stillListingText()
    local itemId = ask("AHPostListingItem")
    local name = (itemId ~= nil and type(UI.ItemName) == "function")
        and UI.ItemName(itemId, scheduleRefresh) or nil
    if type(name) == "string" and name ~= "" then
        return BBB.FormatLabel("AUC_STILL_LISTING",
            "%s is still listing; you can post again when it finishes.", name)
    end
    return ask("AHPostRowText", "throttled") or ""
end

-- Runs inside the click, after the editor let go. A price box that cannot be read, or whose amount
-- the lane refused, stops the press: it would post the old figure.
function surface.boxStop(ctx)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    surface.typedMoved = nil
    if surface.notPosted ~= nil and surface.notPosted.taskUid == uid then
        surface.notPosted = nil
    end
    if surface.priceUnreadable(uid) then
        surface.notPosted = { taskUid = uid, kind = "unreadable" }
        return { reason = "price_unreadable" }
    end
    -- An amount typed while an earlier post was confirming was refused then and kept in the box. It
    -- has no focus to lose, so it is committed here.
    if surface.priceDraft(uid) and not pressInFlight() then
        for _, view in ipairs(views) do
            local editor = type(view.detail) == "table" and view.detail.editor or nil
            if type(editor) == "table" and editor._uid == uid and Surface.viewIsVisible(view) then
                commitPrice(editor.price, editor)
                break
            end
        end
    end
    if surface.priceDraft(uid) then
        local refused = editNote ~= nil and editNote.taskUid == uid and editNote.sentence
            or nil
        surface.notPosted = { taskUid = uid, kind = "refused", sentence = refused }
        return { reason = "price_refused" }
    end
    local opts = (uid ~= nil and type(ctx.opts) == "table") and ctx.opts or nil
    local row = uid ~= nil and ask("AHPostRow", uid) or nil
    if opts ~= nil and opts.termsKey ~= nil and type(row) == "table"
        and row.termsKey ~= opts.termsKey then
        -- The price is the first part of the terms key.
        surface.typedMoved = { taskUid = uid, price = tostring(opts.termsKey):match("^[^:]*")
            ~= tostring(row.termsKey):match("^[^:]*") }
    end
    return nil
end

-- A press of several the game refused gives way to a press of one, which nothing has tried: the row
-- is read again and Post comes back over it, beside the refusal's own line.
function TEXT.NOT_POSTED.single() return postOutcomeSentence("failed", ask("AHPostOutcome"))() end
function surface.offerSingle(uid)
    local outcome = ask("AHPostOutcome")
    if uid == nil or uid ~= selected or type(outcome) ~= "table" or outcome.taskUid ~= uid
        or outcome.outcome ~= "failed" or outcome.asked == nil
        or ask("AHPostSeveralPerPress") ~= false then
        return
    end
    spent[uid], lastSettle = nil, nil
    surface.notPosted = { taskUid = uid, kind = "single", failed = true }
    repriceFocused(uid)
end

local function postOutcome(pressRef)
    return function(ctx, result, code)
        local uid = type(ctx) == "table" and ctx.taskUid or nil
        local press = pressRef()
        surface.takeOver(uid)
        if result == "attempted" then
            surface.lastPosted, surface.notPosted, surface.lateFailed = nil, nil, nil
            -- Whatever arms here next must stand before it acts. A guided row's `attempted` is not
            -- a click.
            if press ~= nil and call(press, "Mechanism") == "insecure-call" then
                postWatch = { taskUid = uid, press = press }
                surface.notePostSent(uid, ctx)
                surface.noteHandOn(surface.viewOfPress(press), true)
            end
            return
        end
        -- The press that replaces this one must stand before it acts.
        if result == "blocked" then
            surface.noteHandOn(surface.viewOfPress(press), true)
            -- Only the price box stopped it, so the press comes back with the reason beside it.
            local stop = surface.notPosted
            if stop ~= nil and stop.taskUid == uid
                and (stop.kind == "unreadable" or stop.kind == "refused") then
                call(press, "Disarm")
                scheduleRefresh()
            end
            return
        end
        -- Amounts typed while the post was in flight are taken on the next frame.
        if type(BBB.ClientAfter) == "function" then BBB.ClientAfter(0, surface.takeTypedDraft) end
        -- The press gives up on its own clock while the lane may still be checking the owned list,
        -- so an "unknown" is checked against the lane's outcome later.
        if result == "unknown" and postWatch ~= nil and postWatch.press == press then
            reconcile = { taskUid = uid, press = press, tries = 0 }
        end
        if result == "unknown" then surface.noteUnknown(uid) end
        if postWatch ~= nil and postWatch.press == press then postWatch = nil end
        local typed = surface.typedMoved
        surface.typedMoved = nil
        if result == "failed" and STOP_CODES[code] then
            if code == "client_busy" then
                surface.gateWait = { taskUid = uid }
                surface.notPosted = { taskUid = uid, kind = "busy" }
                surface.watchGate()
                -- A wait, not a failure.
                local held = barOf(press)
                if held ~= nil then
                    pcall(held.SetState, held, "pending", { becauseResolver = function()
                        return surface.pressFailure("client_busy") or ""
                    end })
                end
            elseif code == "sell_slot" or code == "slot_locked" then
                surface.watchLock(uid, code)
                local held = barOf(press)
                if held ~= nil then
                    pcall(held.SetState, held, "disarmed", { titleResolver = TEXT.notPostedTitle,
                        becauseResolver = surface.lockText, tone = "warn" })
                end
            elseif code == "price_stale" then
                local stopped = surface.staleStop(uid)
                repriceFocused(uid)
                surface.notPosted = stopped
            elseif code == "plan_changed" then
                repriceFocused(uid)
                surface.notPosted = { taskUid = uid, kind = "plan" }
            elseif code == "revalidation_diff" and typed ~= nil and typed.taskUid == uid then
                surface.notPosted = { taskUid = uid, kind = typed.price and "typed" or "changed" }
            end
            scheduleRefresh()
            return
        end
        if uid ~= nil then spent[uid] = true end
        lastSettle = { taskUid = uid, result = result, code = code, press = press }
        -- The confirmation can land inside a double-click, so whatever the advance arms must stand
        -- first, the same row's next stack included.
        if result == "confirmed" then
            advanceFrom = uid
            surface.notePosted(uid, press)
            surface.noteHandOn(surface.viewOfPress(press), false)
        end
        -- Set after the widget has drawn its own failure, which it does before this callback.
        local warning = uid ~= nil and warnings[uid] or nil
        local bar = barOf(press)
        if warning ~= nil and bar ~= nil then
            pcall(bar.SetState, bar, "guided", { becauseResolver = warningLine(warning) })
        elseif result == "failed" and code == "throttled" and bar ~= nil then
            -- The house is still busy with a listing: a wait, not a failure.
            pcall(bar.SetState, bar, "pending", { becauseResolver = surface.stillListingText })
        elseif result == "failed" and bar ~= nil and bar.sentence ~= nil
            and bar.sentence:GetText() == UI.DisarmedText() then
            -- Replaces the generic "stood down" text with the real reason. Only the game's own
            -- refusal is drawn as a failure.
            local refused = surface.CLIENT_REFUSALS[code] == true
            pcall(bar.SetState, bar, "disarmed", { becauseResolver =
                refused and postOutcomeSentence("failed")
                    or surface.laneRefusalText(uid, code), failed = refused or nil })
        end
        if result == "failed" then surface.offerSingle(uid) end
        scheduleRefresh()
    end
end

-- The guided row replaces the refused press, so its ending goes too.
function surface.dropRefusedEnding()
    if lastSettle ~= nil and lastSettle.code == "refused_by_client" then
        spent[lastSettle.taskUid] = nil
        lastSettle = nil
    end
end

surface.TRY_REFUSED = { key = "AUC_TRY_REFUSED", fallback = "The game refused Post on"
    .. " this visit; post in the auction house's own window." }

-- Four digits: the longest count this press can show.
function surface.widestAcceptCount()
    return TEXT.acceptCount(9999)
end

-- Both posting presses are built again whenever the "post" mechanism changes, and always together.
-- The old ones are hidden, since frames cannot be destroyed. They run `AHPostConfirm`, never a bare
-- binder, which would skip the lane's checks, its receipt and its watch for the outcome.
local function mountPostConfirms(view)
    local bar = type(view) == "table" and view.bar or nil
    if type(bar) ~= "table" then return false end
    for _, handle in ipairs({ "post", "accept" }) do
        local previous = bar[handle]
        if previous ~= nil then
            call(previous, "Disarm")
            call(previous, "Hide")
        end
    end
    local slot = bar.slots and bar.slots.primary or bar

    -- `UI.ConfirmButton` makes the protected call inside the player's own click. `revalidate` may
    -- read only the cache; `AHPostConfirm` checks again.
    local post
    post = UI.ConfirmButton(slot, {
        family = "post",
        mechanism = (type(UI.ConfirmMechanism) == "function"
            and UI.ConfirmMechanism("post")) or "insecure-call",
        caption = "POST_NEXT",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        actionBar = bar,
        freshnessMax = surface.pressWindow,
        drawSettle = surface.drawsSettle,
        figuresOf = surface.pressFigures,
        stillWatching = surface.followsRun,
        -- The new press appears where the guided row's "Enable Post" stood, so it must stand before
        -- it acts or a double-click would post.
        onMechanismChanged = function()
            surface.dropRefusedEnding()
            surface.remountPosts(view)
            BBB:AuctioningRefresh()
        end,
        -- `PostAuction` is restricted on the legacy house, and there the button cannot be built
        -- without a guided fallback.
        guided = { instructionId = "GENERIC" },
        tryRefused = surface.TRY_REFUSED,
        failureSentence = surface.pressFailure,
        unknownHold = surface.unknownHold,
        outcome = postOutcome(function() return post end),
        -- A click on a stale press reads the price again and posts nothing. On Retail and WoW
        -- Forever the bar says so if Post was still drawn ready.
        onRefresh = function(ctx)
            surface.noteActive()
            local uid = ctx and ctx.taskUid
            surface.takeOver(uid)
            local drawnArmed = view.armedPress == post
            surface.noteHandOn(view, true)
            local stopped = surface.staleStop(uid)
            local _, refused = repriceFocused(uid)
            if surface.refreshRefused(uid, refused) then return end
            if uid ~= nil and drawnArmed and ask("AHPostRetailOrForever") == true then
                surface.notPosted = stopped
            end
        end,
        revalidate = function(ctx)
            surface.noteActive()
            -- A WoW edit box keeps the keyboard when a button is clicked, so typed figures are
            -- committed first; changed terms then stop this click. A held draft is checked before
            -- that, because letting go of an empty box would take the suggested price.
            local held = surface.heldDraft(ctx and ctx.taskUid)
            if held ~= nil then
                surface.notPosted = { taskUid = ctx.taskUid, kind = "refused",
                    sentence = surface.draftText(held)() }
                return false, { reason = "price_refused" }
            end
            releaseEditorFocus()
            local unreadable = surface.boxStop(ctx)
            if unreadable ~= nil then return false, unreadable end
            local row = ask("AHPostRow", ctx and ctx.taskUid)
            if type(row) ~= "table" then return false, { reason = "plan_stale" } end
            if surface.replanned(ctx, row) then return true end
            if type(row.diff) == "table" then return false, diffFor(row.diff) end
            if row.state ~= "ready" then
                local mapped = DIFF_REASON_FOR[row.reason]
                if mapped == nil then return false end
                return false, { reason = mapped }
            end
            return true
        end,
        perform = function(ctx)
            local uid = ctx and ctx.taskUid
            local ok, reason, detail = ask("AHPostConfirm", uid, ctx and ctx.opts or nil)
            -- On the next frame, so the repaint cannot arm again the press this click made.
            scheduleRefresh()
            if ok == true then return true end
            if uid ~= nil and type(detail) == "table" and detail.warning == true then
                warnings[uid] = detail
            end
            return false, (type(reason) == "string" and reason) or "client_error"
        end,
    })

    -- The changed numbers get a button of their own, never Post. Accepting them is the protected
    -- call itself, with every check except the difference just shown.
    local accept
    accept = UI.ConfirmButton(slot, {
        family = "post",
        mechanism = (type(UI.ConfirmMechanism) == "function"
            and UI.ConfirmMechanism("post")) or "insecure-call",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        key = "AUC_ACCEPT_DIFF", fallback = "Post the difference",
        -- This press exists only over a stop, so the guided row offers to enable Post.
        tryCaption = "POST_NEXT",
        actionBar = bar,
        freshnessMax = surface.pressWindow,
        drawSettle = surface.drawsSettle,
        figuresOf = surface.pressFigures,
        stillWatching = surface.followsRun,
        onMechanismChanged = function()
            surface.dropRefusedEnding()
            surface.remountPosts(view)
            BBB:AuctioningRefresh()
        end,
        guided = { instructionId = "GENERIC" },
        tryRefused = surface.TRY_REFUSED,
        failureSentence = surface.pressFailure,
        unknownHold = surface.unknownHold,
        outcome = postOutcome(function() return accept end),
        -- A fresh reading clears the difference, and the checks run again.
        onRefresh = function(ctx)
            surface.noteActive()
            surface.takeOver(ctx and ctx.taskUid)
            surface.noteHandOn(view, true)
            local _, refused = repriceFocused(ctx and ctx.taskUid)
            surface.refreshRefused(ctx and ctx.taskUid, refused)
        end,
        revalidate = function(ctx)
            surface.noteActive()
            -- The boxes show a different post.
            local held = surface.heldDraft(ctx and ctx.taskUid)
            if held ~= nil then
                surface.notPosted = { taskUid = ctx.taskUid, kind = "refused",
                    sentence = surface.draftText(held)() }
                return false, { reason = "price_refused" }
            end
            releaseEditorFocus()
            local unreadable = surface.boxStop(ctx)
            if unreadable ~= nil then return false, unreadable end
            local row = ask("AHPostRow", ctx and ctx.taskUid)
            if type(row) ~= "table" then return false, { reason = "plan_stale" } end
            if surface.replanned(ctx, row) then return true end
            -- A difference that went away leaves nothing to accept.
            if type(row.diff) ~= "table" then
                return false, { reason = "quote_changed" }
            end
            return true
        end,
        perform = function(ctx)
            local uid = ctx and ctx.taskUid
            local ok, reason, detail = ask("AHPostConfirm", uid, ctx and ctx.opts or nil)
            scheduleRefresh()
            if ok == true then return true end
            if uid ~= nil and type(detail) == "table" and detail.warning == true then
                warnings[uid] = detail
            end
            return false, (type(reason) == "string" and reason) or "client_error"
        end,
    })
    bar.post, bar.accept = post, accept
    bar._acceptWordsKey = nil
    if post ~= nil then
        call(post, "HookScript", "OnEnter", function() surface.noteActive() end)
    end
    -- Every caption the slot can show, so the press keeps one width.
    local family = { surface.widestAcceptCount, TEXT.acceptLow }
    if post ~= nil then family[#family + 1] = post end
    if accept ~= nil then family[#family + 1] = accept end
    call(bar, "SetPrimaryFamily", family)
    if post ~= nil then call(post, "Hide") end
    if accept ~= nil then call(accept, "Hide") end
    if bar:Primary() ~= nil and bar:Primary() ~= post and bar:Primary() ~= accept then
        bar:SetPrimary(nil)
    end
    return post ~= nil
end

-- On every mount for Retail and WoW Forever, on `view` alone elsewhere.
function surface.remountPosts(view)
    local mounts = { view }
    if ask("AHPostRetailOrForever") == true or view == nil then mounts = views end
    for _, mount in ipairs(mounts) do
        surface.noteHandOn(mount, false)
        mountPostConfirms(mount)
    end
end

-- A post the game refused for this addon that no press of the bar settles (Retail and WoW Forever):
-- the guided row takes every mount, as it does when a press's own refusal moves the family.
function surface.followGuided()
    if postWatch ~= nil or ask("AHPostRetailOrForever") ~= true or type(UI.ConfirmMechanism) ~= "function"
        or UI.ConfirmMechanism("post") ~= "player-executes" then
        return
    end
    local outcome = ask("AHPostOutcome")
    if type(outcome) ~= "table" or outcome.reasonCode ~= "refused_by_client" then return end
    local stale = false
    for _, view in ipairs(views) do
        local press = type(view.bar) == "table" and view.bar.post or nil
        if press ~= nil and not inFlight(press) and call(press, "Mechanism") ~= "player-executes" then
            stale = true
        end
    end
    if not stale then return end
    if type(UI.DegradeMechanism) == "function" then
        pcall(UI.DegradeMechanism, "post", "refused_by_client", outcome.taskUid)
    end
    surface.remountPosts()
    surface.lateFailed = surface.lateFailed or { taskUid = outcome.taskUid }
end

-- ── The market sweep's hold, on the three auction-house bars ────────────────
--
-- On the legacy house our market sweep holds every search of the visit. Each bar names the sweep as
-- the wait and offers to pause it for this visit. UI/Shopping.lua and UI/CancelScan.lua load on
-- either side of this file, so they look up `UI.SweepHold` when they call it.
UI.SweepHold = {}

-- "pausable", "pausing" (it lands after the page in hand), "held" (a whole-market download must
-- finish first) or nil.
function UI.SweepHold.which()
    local held, pausable, pausing = ask("AHSweepHold")
    if held ~= true then return nil end
    return pausing and "pausing" or (pausable and "pausable" or "held")
end

function UI.SweepHold.title()
    return ask("AHSweepHoldText", "title") or STATE_TEXT.sweep_in_flight()
end

function UI.SweepHold.line()
    local which = UI.SweepHold.which()
    return (which ~= nil and ask("AHSweepHoldText", which)) or STATE_TEXT.sweep_in_flight()
end

function UI.SweepHold.offer(press)
    local which = UI.SweepHold.which()
    if press == nil or (which ~= "pausable" and which ~= "pausing") then return nil end
    if which == "pausing" then
        call(press, "SetReason", "AH_TAB_PAUSE_PENDING",
            "Pausing once the page in hand is read.")
    else
        call(press, "SetReason", nil)
    end
    return press
end

-- `allowed` is the host's wait after a click. The press plays its own sound, so an ignored click
-- stays silent.
function UI.SweepHold.press(parent, allowed, repaint)
    local press = UI.Button(parent, {
        kind = "secondary", fit = true, minWidth = 120, sound = false,
        key = "AH_TAB_PAUSE", fallback = "Pause scan",
        tooltipKey = "AH_TAB_PAUSE_TIP",
        tooltipFallback = "Stops the market scan for this visit so your own searches can"
            .. " run. Press Scan now to carry on.",
        onClick = function()
            if not allowed() then return end
            surface.pressSound()
            if UI.SweepHold.which() == "pausable" then ask("PauseScanForVisit") end
            repaint()
        end,
    })
    call(press, "Refresh")
    call(press, "Hide")
    return press
end

-- Repaints the host once the hold changes, and does nothing else. `record` is the host's; clearing
-- `record.shown` ends the watch.
function UI.SweepHold.watch(record, repaint, open)
    record.shown = UI.SweepHold.which()
    record.repaint, record.open = repaint, open
    if record.shown == nil then return end
    surface.listenHold(record)
end

function surface.pressSound()
    if type(UI.Sound) == "function" then UI.Sound("press") end
end

function surface.holdStands(record)
    if record.shown == nil then return false end
    if record.open ~= nil and not record.open() then
        record.shown = nil
        return false
    end
    if UI.SweepHold.which() ~= record.shown then
        record.shown = nil
        record.repaint()
        return false
    end
    return true
end

-- Chained at first use, not when the file loads, so load order does not matter. An earlier handler
-- still runs first.
function surface.hearScan()
    if surface.holdHooked then return end
    surface.holdHooked = true
    local previous = BBB.OnScanStateChanged
    BBB.OnScanStateChanged = function(...)
        if type(previous) == "function" then pcall(previous, ...) end
        for _, each in ipairs(surface.holdRecords) do pcall(surface.holdStands, each) end
        pcall(surface.scanHeadMoved)
        return true
    end
end

function surface.listenHold(record)
    surface.hearScan()
    for _, each in ipairs(surface.holdRecords) do
        if each == record then return end
    end
    surface.holdRecords[#surface.holdRecords + 1] = record
end

-- "Price all items" only searches, and the client's second press completes a post the player
-- already confirmed, so both are plain buttons.
local function buildBar(view, host)
    local bar = UI.ActionBar(host, {
        family = "post",
        -- Keeps the word "total" where the figures do not all fit.
        labelFigures = true,
        combatSentence = TEXT.combat,
        reviewCaption = TEXT.searchAgain,
        -- Reads the price again; posting stays a separate click.
        onReview = function()
            if selected == nil then return end
            surface.noteHandOn(view, true)
            standDownPresses()
            focusRow(selected, false, true)
        end,
    })
    if bar == nil then return nil end
    view.bar = bar
    view.queuePane.confirm = bar
    bar._view = view
    -- Two buttons for one price check: a secondary while nothing on the bar posts, a ghost beside a
    -- press that does. What a click on either brings up must stand before it acts.
    local slots = type(bar.slots) == "table" and bar.slots or {}
    bar.build = UI.Button(slots.secondary or bar, {
        kind = "secondary", fit = true, minWidth = 120, sound = false,
        key = "AUC_CHECK_PRICES", fallback = "Price all items",
        onClick = function()
            if surface.edgeSettling(bar, bar.build) then return end
            surface.pressSound()
            surface.noteHandOn(view, true)
            BBB:AuctioningBuild()
        end,
    })
    call(bar.build, "Refresh")
    call(bar.build, "Hide")
    bar.rebuild = UI.Button(slots.tertiary or bar, {
        kind = "ghost", fit = true, minWidth = 120,
        key = "AUC_CHECK_PRICES", fallback = "Price all items",
        onClick = function()
            surface.noteHandOn(view, true)
            BBB:AuctioningBuild()
        end,
    })
    call(bar.rebuild, "Refresh")
    call(bar.rebuild, "Hide")
    if type(UI.AttachTooltip) == "function" then
        for _, press in ipairs({ bar.build, bar.rebuild }) do
            if press ~= nil then
                UI.AttachTooltip(press, { captionFn = CAPTION.BUILD, bodyFn = TEXT.buildTip })
            end
        end
    end
    bar.clientConfirm = UI.Button(slots.secondary or bar, {
        kind = "primary", width = 150, sound = false,
        key = "AUC_CONFIRM_CLIENT", fallback = "Confirm the post",
        onClick = function()
            if surface.edgeSettling(bar, bar.clientConfirm) then return end
            surface.pressSound()
            surface.noteHandOn(view, true)
            BBB:AuctioningConfirmClient(bar.post)
        end,
    })
    call(bar.clientConfirm, "Refresh")
    call(bar.clientConfirm, "Hide")
    bar.pause = UI.SweepHold.press(slots.secondary or bar, function()
        if surface.edgeSettling(bar, bar.pause) then return false end
        surface.noteHandOn(view, true)
        return true
    end, scheduleRefresh)
    -- On Retail and WoW Forever these two stand in the bag list's head, so Post's place is only
    -- ever Post's. The dock's head has no room for them.
    if ask("AHPostRetailOrForever") == true then
        local pane = view.queuePane
        local head = UI.Frame(pane, {})
        if head ~= nil then
            pane.headSlot = head
            call(head, "Hide")
            pane.priceAll = UI.Button(head, {
                kind = "secondary", fit = true, minWidth = 120, sound = false,
                key = "AUC_CHECK_PRICES", fallback = "Price all items",
                onClick = function()
                    surface.pressSound()
                    surface.noteHandOn(view, true)
                    BBB:AuctioningBuild()
                end,
            })
            if type(UI.AttachTooltip) == "function" and pane.priceAll ~= nil then
                local priceAll = pane.priceAll
                UI.AttachTooltip(priceAll, { captionFn = CAPTION.BUILD,
                    bodyFn = TEXT.buildTip, reasonFn = function() return priceAll:Reason() end })
            end
            pane.headPause = UI.SweepHold.press(head, function()
                surface.noteHandOn(view, true)
                return true
            end, scheduleRefresh)
            for _, press in ipairs({ pane.priceAll, pane.headPause }) do
                call(press, "Hide")
                call(press, "ClearAllPoints")
                call(press, "SetPoint", "RIGHT", head, "RIGHT", 0, 0)
            end
        end
    end
    mountPostConfirms(view)
    return bar
end

-- Before the client reports a height the largest count is used, and the first layout corrects it.
local function myRows(height, mode)
    local rows
    if type(height) ~= "number" or height <= 0 then
        rows = 6
    elseif height >= 560 then
        rows = 6
    elseif height >= 360 then
        rows = 4
    elseif height >= 330 then
        rows = 3
    else
        rows = 2
    end
    if mode == "compact" and rows > 4 then rows = 4 end
    return rows
end

function surface.anchorMyCounts(pane, gap)
    local key = (pane._toggleShown and "t" or "e") .. gap
    if pane._countsAt == key then return false end
    pane._countsAt = key
    call(pane.counts, "ClearAllPoints")
    call(pane.counts, "SetPoint", "LEFT", pane.title or pane,
        pane.title and "RIGHT" or "TOPLEFT", gap, 0)
    if pane._toggleShown then
        call(pane.counts, "SetPoint", "RIGHT", pane.toggle, "LEFT", -gap, 0)
    else
        call(pane.counts, "SetPoint", "RIGHT", pane, "TOPRIGHT", 0, -themeRow("nav", 24) / 2)
    end
    return true
end

-- Through the theme, so a change of text scale keeps the chosen face.
function surface.dressMyTitle(pane, plain)
    plain = plain == true
    if (pane._titlePlain == true) == plain then return false end
    pane._titlePlain = plain
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.applyFont) == "function" then
        pcall(theme.applyFont, pane.title, plain and "body" or "head")
    end
    return true
end

-- The title's width in the heading face and in the body face, measured on hidden labels so the
-- title itself does not change.
function surface.titleWidths(pane)
    local body = columnProbe()
    if probes.head == nil then
        probes.head = false
        local host = type(body) == "table" and body:GetParent() or nil
        if host ~= nil then probes.head = UI.Label(host, { font = "head" }) or false end
    end
    local words = call(pane.title, "GetText")
    if not body or not probes.head or type(words) ~= "string" then
        local width = UI.TextWidth(pane.title, 0)
        return width, width
    end
    probes.head:SetUntrusted(words)
    body:SetUntrusted(words)
    return UI.TextWidth(probes.head, 0), UI.TextWidth(body, 0)
end

local function paintMyToggle(pane, foldable, folded)
    local toggle = type(pane) == "table" and pane.toggle or nil
    if toggle == nil then return end
    if not foldable then
        if pane._toggleShown then
            pane._toggleShown = false
            call(toggle, "Hide")
            surface.anchorMyCounts(pane, themeSpace("md", 8))
        end
        return
    end
    if folded then
        call(toggle, "SetKey", "AUC_MY_SHOW", "Show")
    else
        call(toggle, "SetKey", "AUC_MY_HIDE", "Hide")
    end
    local width = toggle:FitWidth()
    if toggle._fitWidth ~= width then
        toggle._fitWidth = width
        call(toggle, "SetWidth", width)
    end
    if not pane._toggleShown then
        pane._toggleShown = true
        call(toggle, "Show")
        surface.anchorMyCounts(pane, themeSpace("md", 8))
    end
end

--- `open` nil toggles; `from` is the mount whose fold button was pressed.
function BBB:AuctioningToggleMyAuctions(open, from)
    -- These mounts remember the fold for every visit.
    for _, view in ipairs(views) do
        if (from == nil or view == from) and surface.holdsStill(view)
            and Surface.viewIsVisible(view) then
            if open == nil then open = not surface.myOpen(view) end
            surface.setMyOpen(view, open)
            BBB:AuctioningRefresh()
            return open and true or false
        end
    end
    if open == nil then open = not myExpanded end
    myExpanded = open and true or false
    BBB:AuctioningRefresh()
    return myExpanded
end

local function detailNoteExtra(view)
    local detail = view.detail
    local note = type(detail) == "table" and detail.note or nil
    if note == nil or type(note.ContentHeight) ~= "function" then return 0 end
    local ok, h = pcall(note.ContentHeight, note)
    if not ok or type(h) ~= "number" or h <= 0 then return 0 end
    local top = tonumber(detail._noteTop) or UI.AUCTIONING_DETAIL_NOTE_INSET
    local extra = math.ceil(top + h + UI.AUCTIONING_DETAIL_NOTE_INSET
        - UI.AUCTIONING_DETAIL_HEIGHT)
    return extra > 0 and extra or 0
end

-- The deposit sits ten units down this band, and one line of small text ends within these.
UI.AUCTIONING_DETAIL_LINE_MIN = 16

-- The blank under a one-line note, which the dock's column can give to a list row.
function surface.detailSlack(view)
    local detail = view.detail
    local note = type(detail) == "table" and detail.note or nil
    local need = UI.AUCTIONING_DETAIL_LINE_MIN
    if note ~= nil and type(note.ContentHeight) == "function" then
        local ok, h = pcall(note.ContentHeight, note)
        if ok and type(h) == "number" and h > 0 then
            local top = tonumber(detail._noteTop) or UI.AUCTIONING_DETAIL_NOTE_INSET
            need = math.max(need, math.ceil(top + h))
        end
    end
    local slack = UI.AUCTIONING_DETAIL_HEIGHT + detailNoteExtra(view) - need
    return slack > 0 and slack or 0
end

-- A second line in pane 2's head, for counters that do not fit beside the title: one line of small
-- text.
UI.AUCTIONING_HEAD_SECOND_LINE = 14

-- When one line is too narrow, first the gaps shrink, then the title takes the body face, then the
-- counters move to a second line. `held` keeps them there. Returns the gap, whether there is a
-- second line, whether the title is plain, and whether the counters are still cut.
function surface.measureQueueHead(view, held)
    local pane = view.queuePane
    local md = themeSpace("md", 8)
    if type(pane) ~= "table" or pane.counts == nil then return md, false, false, false end
    local width = widthOf(pane)
    local text = call(pane.counts, "GetText")
    local two, plain, cut = false, false, false
    local counted = type(text) == "string" and text ~= ""
    if width > 0 then
        local toggle = pane.rulesToggle
        local toggleWidth = (toggle ~= nil and call(toggle, "IsShown") == true)
            and widthOf(toggle) or 0
        local slot = pane.headSlot
        local slotWidth = (toggleWidth > 0 and slot ~= nil and call(slot, "IsShown") == true)
            and widthOf(slot) or 0
        toggleWidth = toggleWidth + slotWidth
        local dressed, bare = surface.titleWidths(pane)
        if counted then
            local words = UI.TextWidth(pane.counts.text, 0)
            local rest = words + toggleWidth
            local gaps = (toggleWidth > 0 and 2 or 1) + (slotWidth > 0 and 1 or 0)
            if dressed + rest + gaps * md > width then
                md = themeSpace("sm", 4)
                two = dressed + rest + gaps * md > width
                if two and bare + rest + gaps * md <= width then two, plain = false, true end
            end
            if held then two, plain = true, false end
            cut = two and words > width
        end
        -- Where the pane must hold still, the head keeps one line and the counters are cut instead,
        -- so no count moves the bags list.
        if two and surface.holdsStill(view) then two, plain, cut = false, true, true end
        -- Without counters beside it, the title still shares its line with the rules press, whose
        -- words are long in German.
        if (two or not counted) and toggleWidth > 0
            and dressed + toggleWidth + (slotWidth > 0 and md or 0) > width then
            plain = true
        end
    end
    return md, two, plain, cut
end

-- A scan's sentence is never cut; its short form takes over. A second line it once took stays until
-- the house closes, so no row moves when the scan ends.
function surface.queueHeadFit(view)
    local pane = view.queuePane
    if type(pane) ~= "table" then return surface.measureQueueHead(view) end
    local held = visitOpen and pane._scanLine == true
    if pane._scanHead ~= true then
        pane._scanLine = held
        return surface.measureQueueHead(view, held)
    end
    surface.sayScan(pane, false)
    local md, two, plain, cut = surface.measureQueueHead(view, held)
    if cut then
        surface.sayScan(pane, true)
        md, two, plain = surface.measureQueueHead(view, held)
    end
    pane._scanLine = two
    return md, two, plain
end

-- Both pane titles in a column wear the same face.
local function fitQueueHead(view, md, two, plain)
    local pane = view.queuePane
    if type(pane) ~= "table" or pane.counts == nil then return false end
    local rowHeight = themeRow("nav", 24)
    surface.dressMyTitle(pane, plain)
    local filter = pane.filter ~= nil and surface.filterShown(view)
    surface.paintFilter(pane, filter)
    local inPane = surface.inPane(view)
    local toggle = pane.rulesToggle ~= nil and call(pane.rulesToggle, "IsShown") ~= false
    local foot = surface.rulesFoot(view)
    local slot = (toggle and pane.headSlot ~= nil and call(pane.headSlot, "IsShown") == true)
        and pane.headSlot or nil
    local slotWidth = slot ~= nil and widthOf(slot) or nil
    if pane._twoLineHead == two and pane._headGap == md and pane._filterShown == filter
        and pane._headInPane == inPane and pane._headToggle == toggle and pane._headFoot == foot
        and pane._headSlotWidth == slotWidth then
        return two
    end
    pane._twoLineHead, pane._headGap, pane._filterShown = two, md, filter
    pane._headInPane, pane._headToggle, pane._headFoot = inPane, toggle, foot
    pane._headSlotWidth = slotWidth
    if slot ~= nil then
        call(slot, "ClearAllPoints")
        call(slot, "SetPoint", "RIGHT", pane.rulesToggle, "LEFT", -md, 0)
    end
    local head = rowHeight + (two and UI.AUCTIONING_HEAD_SECOND_LINE or 0)
    if filter then
        call(pane.filter, "ClearAllPoints")
        call(pane.filter, "SetPoint", "TOPLEFT", pane, "TOPLEFT", 0, -head)
        call(pane.filter, "SetPoint", "TOPRIGHT", pane, "TOPRIGHT", 0, -head)
        head = head + surface.pressHeight(pane._kind) + themeSpace("sm", 4)
    end
    pane._headHeight = head
    call(pane.counts, "ClearAllPoints")
    if two then
        call(pane.counts, "SetPoint", "TOPLEFT", pane, "TOPLEFT", 0, -rowHeight)
        call(pane.counts, "SetPoint", "TOPRIGHT", pane, "TOPRIGHT", 0, -rowHeight)
        call(pane.counts.text, "SetJustifyH", "LEFT")
    else
        call(pane.counts, "SetPoint", "LEFT", pane.title or pane,
            pane.title and "RIGHT" or "TOPLEFT", md, 0)
        if slot ~= nil then
            call(pane.counts, "SetPoint", "RIGHT", slot, "LEFT", -md, 0)
        elseif pane.rulesToggle ~= nil and toggle then
            call(pane.counts, "SetPoint", "RIGHT", pane.rulesToggle, "LEFT", -md, 0)
        else
            call(pane.counts, "SetPoint", "RIGHT", pane, "TOPRIGHT", 0, -rowHeight / 2)
        end
        call(pane.counts.text, "SetJustifyH", "RIGHT")
    end
    for _, region in ipairs({ pane.list, pane.rules }) do
        if region ~= nil then
            local top = (region == pane.rules and not inPane) and (head + themeSpace("sm", 4))
                or head
            call(region, "ClearAllPoints")
            call(region, "SetPoint", "TOPLEFT", pane, "TOPLEFT", 0, -top)
            call(region, "SetPoint", "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0,
                region == pane.rules and foot or 0)
        end
    end
    if pane._sizeH ~= nil then pane:SetListSize(pane._sizeW, pane._sizeH) end
    return two
end

-- Below this many bag rows under an open editor, pane 1 folds. The dock's column always folds.
UI.AUCTIONING_QUEUE_ROWS_UNDER_EDITOR = 3

-- Nothing in a dock mount, which draws no title.
function surface.headRoom(view)
    local header = view.header
    if type(header) ~= "table" or call(header, "IsShown") ~= true then return 0 end
    local ok, h = pcall(header.Height, header)
    if not ok or type(h) ~= "number" or h <= 0 then return 0 end
    return h + themeSpace("md", 8)
end

-- On a legacy house where the game has not yet answered this addon's post press, says what the
-- guided row's try press does and what a refusal costs.
function surface.buildTryNote(view, host)
    view.tryNote = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.mid" })
    if view.tryNote ~= nil then call(view.tryNote, "Hide") end
    if type(view.queuePane) == "table" then view.queuePane.tryNote = view.tryNote end
    return view.tryNote
end

function surface.untriedPost(primary)
    if primary == nil or call(primary, "Mechanism") ~= "player-executes" then return false end
    if ask("AuctionGeneration") ~= "legacy" then return false end
    if type(BBB.StoredActionMechanism) ~= "function" then return false end
    return ask("StoredActionMechanism", "post") == nil
end

function surface.paintTryNote(view, primary)
    local note = view.tryNote
    if note == nil then return false end
    local show = surface.untriedPost(primary)
    if show then
        setResolver(note, TEXT.tryPostNote)
        call(note, "Show")
    elseif call(note, "IsShown") == true then
        clearLabel(note)
        call(note, "Hide")
    end
    return show
end

function surface.tryNoteRoom(view)
    local note = view.tryNote
    if note == nil or call(note, "IsShown") ~= true then return 0 end
    local ok, h = pcall(note.ContentHeight, note)
    if not ok or type(h) ~= "number" or h <= 0 then return 0 end
    return h + themeSpace("xs", 2)
end

-- When the stack would run past its bottom, the gap above the sentence goes first.
function surface.reflowStack(view, stack)
    surface.reserveStateRow(view)
    local spec = view.tryNoteSpec
    if spec ~= nil then spec.gap = "xs" end
    local placed = stack:Reflow()
    local h = stack:Height()
    if spec ~= nil and type(placed) == "number" and type(h) == "number" and h > 0
        and placed > h + 0.5 and call(view.tryNote, "IsShown") == true then
        spec.gap = 0
        placed = stack:Reflow()
    end
    return placed
end

-- The card's padding: none in the legacy auction frame's fixed well, which has no room for it. A
-- card the dock took down for a row keeps its side padding, so the line wraps where it did.
function surface.detailPad(view)
    if view.mode == "wide" then return 0, 0 end
    local md = themeSpace("md", 8)
    if view.cardDown == true then return 0, md end
    return md, md
end

function surface.anchorLine(view)
    local detail = view.detail
    if type(detail) ~= "table" or detail._noteTop == nil then return end
    local pad, side = tonumber(detail._pad) or 0, tonumber(detail._padX) or 0
    local bandTop = pad + (view.editorShown and (view.editorLines or 1) * surface.editorLine(view)
        or 0)
    call(detail.depositLabel, "ClearAllPoints")
    if ask("AHPostRetailOrForever") == true then
        -- Tops aligned with the note beside it, so both share a baseline in any typeface.
        call(detail.depositLabel, "SetPoint", "TOPLEFT", detail, "TOPLEFT", side,
            -(bandTop + UI.AUCTIONING_DETAIL_NOTE_INSET))
    else
        call(detail.depositLabel, "SetPoint", "LEFT", detail, "TOPLEFT", side,
            -(bandTop + UI.AUCTIONING_DETAIL_HEIGHT / 2))
    end
    local note, x, top = detail.note, detail._noteX or 0, detail._noteTop
    call(note, "ClearAllPoints")
    call(note, "SetPoint", "TOPLEFT", detail, "TOPLEFT", side + x, -(bandTop + top))
    call(note, "SetPoint", "TOPRIGHT", detail, "TOPRIGHT", -side, -(bandTop + top))
end

function surface.padDetail(view)
    local detail = view.detail
    if type(detail) ~= "table" then return false end
    local pad, side = surface.detailPad(view)
    if detail._pad == pad and detail._padX == side then return false end
    detail._pad, detail._padX = pad, side
    if type(detail.surface) == "table" then call(detail.surface, "SetShown", pad > 0) end
    local editor = detail.editor
    if editor ~= nil then
        call(editor, "ClearAllPoints")
        call(editor, "SetPoint", "TOPLEFT", detail, "TOPLEFT", side, -pad)
        call(editor, "SetPoint", "TOPRIGHT", detail, "TOPRIGHT", -side, -pad)
    end
    surface.anchorLine(view)
    return true
end

-- In the legacy well, keeps an empty row over the bar while an editor is open over a press. One-row
-- messages grow into it, so the editor does not move. Returns the room kept.
function surface.reserveStateRow(view)
    local spec = view.barSpec
    if spec == nil then return 0 end
    local reserve = 0
    if view.mode == "wide" and view.editorShown == true
        and call(view.bar, "IsShown") ~= false and call(view.bar, "Primary") ~= nil then
        local row = UI.ActionBarRowHeight(tonumber(call(view.bar, "GetWidth")))
        local height = tonumber(call(view.bar, "Height")) or 0
        if height >= row then reserve = math.max(0, math.min(row, 2 * row - height)) end
    end
    spec.gap = themeSpace("sm", 4) + reserve
    return reserve
end

function surface.barRoom(view, stack)
    if type(view.bar) == "table" and type(view.bar.Height) == "function" then
        local ok, measured = pcall(view.bar.Height, view.bar)
        if ok and type(measured) == "number" and measured > 0 then
            return measured + surface.reserveStateRow(view)
        end
    end
    local width = type(stack) == "table" and tonumber(stack:Width()) or nil
    return UI.ActionBarRestHeight(width ~= nil and width > 0 and width or nil, 1)
end

-- Whether a mount other than the dock's column is too short to keep pane 1 open over the editor. An
-- unknown height is not tight.
local function tightUnderEditor(view, stack, rowHeight)
    local h = stack:Height()
    if type(h) ~= "number" or h <= 0 then return false end
    h = h - surface.headRoom(view)
    local header, row = themeRow("header", 22), themeRow(nil, 20)
    local mine = rowHeight + header + myRows(h, view.mode) * row
    local detail = UI.AUCTIONING_DETAIL_HEIGHT + 2 * (surface.detailPad(view))
        + (view.editorLines or 1) * surface.editorLine(view) + detailNoteExtra(view)
    -- A fixed budget for the bar: if the fold followed the bar's messages, the bags list would move
    -- under the cursor.
    local width = tonumber(stack:Width())
    local bar = UI.ActionBarRestHeight(width ~= nil and width > 0 and width or nil, 1)
    local gaps = themeSpace("md", 8) + 2 * themeSpace("sm", 4)
    local left = h - mine - detail - bar - surface.tryNoteRoom(view) - gaps
    return left < rowHeight + header + UI.AUCTIONING_QUEUE_ROWS_UNDER_EDITOR * row
end

-- On Retail and WoW Forever the auction house's pane holds still: My auctions keeps one height and
-- the foot keeps the room of a picked row, so no pick, read or post moves a row under the cursor.
function surface.paneFixed(view)
    return surface.inPane(view) and ask("AHPostRetailOrForever") == true
end

function surface.inWindow(view)
    return view.kind == "window" and view.mode == nil
end

-- The auction house's pane, and on Retail and WoW Forever our own window's section while the house
-- is open and the section is tall enough.
function surface.holdsStill(view)
    return surface.paneFixed(view)
        or (visitOpen and surface.inWindow(view) and ask("AHPostRetailOrForever") == true
            and surface.windowHolds(view))
end

-- Whether the section has room for one auction, two bag rows under the tallest head, and the full
-- foot.
function surface.windowHolds(view)
    local stack = view.stack
    local h = type(stack) == "table" and tonumber(stack:Height()) or nil
    if h == nil or h <= 0 then return false end
    local rowHeight, header, row = themeRow("nav", 24), themeRow("header", 22), themeRow(nil, 20)
    local listRow = row + (tonumber(UI.LIST_SUBLINE_HEIGHT) or 14)
    local head = rowHeight + UI.AUCTIONING_HEAD_SECOND_LINE + surface.filterNeed()
    local need = surface.headRoom(view) + rowHeight + header + row + themeSpace("md", 8)
        + head + header + 2 * listRow + surface.paneFoot(view, stack)
    return need <= h + 0.5
end

-- Saved in the profile for every visit. The default is folded in the auction house's pane and open
-- in the window.
function surface.myOpen(view)
    local section = type(BBB.ProfileTable) == "function" and BBB:ProfileTable("auctioning")
        or nil
    if type(section) ~= "table" then return not surface.paneFixed(view) end
    if not surface.paneFixed(view) then
        local ok, folded = pcall(function() return section.myFoldedInWindow end)
        return not (ok and folded == true)
    end
    local ok, open = pcall(function() return section.myOpen end)
    return ok and open == true
end

function surface.setMyOpen(view, open)
    local section = type(BBB.ProfileTable) == "function" and BBB:ProfileTable("auctioning")
        or nil
    if type(section) ~= "table" then return false end
    if not surface.paneFixed(view) then
        return pcall(function() section.myFoldedInWindow = (not open) and true or nil end)
    end
    return pcall(function() section.myOpen = open and true or nil end)
end

-- The foot's fixed budget: a bag row's editor with its line, and the bar with one message line.
function surface.paneFoot(view, stack)
    local width = tonumber(stack:Width())
    if width ~= nil and width <= 0 then width = nil end
    local sm = themeSpace("sm", 4)
    local detail = UI.AUCTIONING_DETAIL_HEIGHT + 2 * (surface.detailPad(view))
        + editorLines(width, view.mode) * surface.editorLine(view)
    return sm + detail + sm + 2 * UI.ActionBarRowHeight(width) + surface.tryNoteRoom(view)
end

-- The unused part of the foot's budget, kept empty above the bar so its presses stay at the foot.
function surface.footRoom(view)
    if type(view.stack) ~= "table" or not surface.holdsStill(view) then return 0 end
    local sm = themeSpace("sm", 4)
    local used = surface.tryNoteRoom(view)
    if call(view.detail, "IsShown") == true and view.detailSpec ~= nil then
        used = used + sm + (tonumber(view.detailSpec.height) or 0)
    end
    local bar = tonumber(call(view.bar, "Height")) or 0
    if bar > 0 then
        local gap = view.barSpec ~= nil and view.barSpec.gap or nil
        used = used + (type(gap) == "number" and gap or sm) + bar
    end
    -- Over open rules, the way back stands in this room, clear of Post's place.
    return math.max(0, surface.paneFoot(view, view.stack) - used - surface.rulesFoot(view))
end

function surface.pickFolds(view)
    return view.myHasRows == true and not surface.holdsStill(view)
        and (view.mode == "compact" or tightUnderEditor(view, view.stack, themeRow("nav", 24)))
end

function surface.anyPickFolds()
    for _, view in ipairs(views) do
        if Surface.viewIsVisible(view) and surface.pickFolds(view) then return true end
    end
    return false
end

local function relayout(view)
    local stack = view.stack
    if type(stack) ~= "table" then return false end
    local pane = view.myPane
    local rowHeight = themeRow("nav", 24)
    local height
    -- A focused row of any kind folds pane 1 where room is short. If only a row with an editor did,
    -- moving between a task row and a bag row would shift the bags list under the cursor.
    local myBaseRows, myRoom = nil, 0
    local fixed = surface.holdsStill(view)
    local foldable, folded
    if fixed then
        foldable = pane ~= nil
        folded = foldable and not surface.myOpen(view)
    else
        foldable = pane ~= nil and selected ~= nil and surface.pickFolds(view)
        folded = foldable and not myExpanded
    end
    paintMyToggle(pane, foldable and not (folded and view.myNone == true), folded)
    local headGap, headTwo, headPlain = surface.queueHeadFit(view)
    local myPlain = surface.paintMyCounts(pane, folded, headPlain)
    if pane ~= nil and pane.list ~= nil and (view.myHasRows == true or fixed) then
        call(pane.list, folded and "Hide" or "Show")
    end
    -- Two rows once the height is known, so the smallest mount keeps the bar inside the section.
    local known = type(stack:Height()) == "number" and stack:Height() > 0
    local listRow = themeRow(nil, 20)
    if listShape(view) ~= "wide" then
        listRow = listRow + (tonumber(UI.LIST_SUBLINE_HEIGHT) or 14)
    end
    fitQueueHead(view, headGap, headTwo, headPlain or myPlain == true)
    -- A hidden search box must give up the keyboard; `releaseEditorFocus` leaves it alone.
    local filterBox = type(view.queuePane) == "table" and view.queuePane.filterBox or nil
    if filterBox ~= nil and not surface.filterShown(view) then
        local ok, focused = pcall(function() return filterBox:HasFocus() end)
        if ok and focused then call(filterBox, "ClearFocus") end
    end
    local queueHead = (view.queuePane and view.queuePane._headHeight) or rowHeight
    -- One row in the pane, so the focused row stays put under a difference.
    view.queueSpec.min = queueHead + (known
        and (themeRow("header", 22) + (surface.inPane(view) and 1 or 2) * listRow)
        or UI.AUCTIONING_QUEUE_HEIGHT)
    local detailHeight = 0
    if view.mode ~= "compact" then view.cardDown = nil end
    if view.detailSpec ~= nil then
        local lines = view.editorShown and (view.editorLines or 1) or 0
        surface.padDetail(view)
        detailHeight = UI.AUCTIONING_DETAIL_HEIGHT + 2 * (surface.detailPad(view))
            + lines * surface.editorLine(view) + detailNoteExtra(view)
        view.detailSpec.height = detailHeight
    end
    if folded then
        height = rowHeight
    elseif fixed and pane ~= nil and pane.list ~= nil then
        -- Sized from the stack's height and fixed budgets alone, never from what is shown, so
        -- nothing here moves the bags list.
        local rows = myRows(stack:Height() - surface.headRoom(view), view.mode)
        if known then
            local head = rowHeight + UI.AUCTIONING_HEAD_SECOND_LINE + surface.filterNeed()
            local room = stack:Height() - surface.headRoom(view) - head
                - themeRow("header", 22) - (surface.inPane(view) and 1 or 2) * listRow
                - surface.paneFoot(view, stack) - themeSpace("md", 8) - rowHeight
                - themeRow("header", 22)
            local fit = math.floor(room / themeRow(nil, 20))
            if fit < 1 then fit = 1 end
            if fit < rows then rows = fit end
        end
        local listHeight = themeRow("header", 22) + rows * themeRow(nil, 20)
        height = rowHeight + listHeight
        if view.myListHeight ~= listHeight then
            view.myListHeight = listHeight
            call(pane.list, "SetListSize", nil, listHeight)
        end
    elseif pane ~= nil and pane.list ~= nil and pane.list:IsShown() then
        local rows = myRows(stack:Height() - surface.headRoom(view), view.mode)
        -- At most what the stack has left over, but at least one row; otherwise the bar was pushed
        -- below the dock's edge.
        if known then
            local room = stack:Height() - surface.headRoom(view) - view.queueSpec.min
                - detailHeight - surface.barRoom(view, stack) - surface.tryNoteRoom(view)
                - themeSpace("md", 8) - 2 * themeSpace("sm", 4)
                - rowHeight - themeRow("header", 22)
            local fit = math.floor(room / themeRow(nil, 20))
            if fit < 1 then fit = 1 end
            if fit < rows then rows = fit end
            -- The most rows pane 1 may be given from pane 2's spare below.
            myRoom = fit - rows
        end
        -- Counts in the rows given last time, so an unchanged layout resizes nothing.
        myBaseRows = rows
        local granted = 0
        -- Not while the posting rules stand in the list's place.
        local queueList = type(view.queuePane) == "table" and view.queuePane.list or nil
        if view.mode == "compact" and queueList ~= nil and call(queueList, "IsShown") == true then
            granted = math.min(tonumber(view.myGrant) or 0, #myProvider.rows - rows, myRoom)
            if granted < 0 then granted = 0 end
        end
        view.myGranted = granted
        local listHeight = themeRow("header", 22) + (rows + granted) * themeRow(nil, 20)
        height = rowHeight + listHeight
        if view.myListHeight ~= listHeight then
            view.myListHeight = listHeight
            call(pane.list, "SetListSize", nil, listHeight)
        end
    else
        local note = pane ~= nil and pane.note or nil
        local noteHeight = note ~= nil and note:ContentHeight() or 0
        if noteHeight < themeRow("regular", 20) then noteHeight = themeRow("regular", 20) end
        height = rowHeight + noteHeight
    end
    view.mySpec.height = height
    call(view.footRoom, fixed and "Show" or "Hide")
    local placed = surface.reflowStack(view, stack)
    -- If the stack still overflows, pane 2 gives up a row, so the bar's presses stay inside.
    if (view.mode == "wide" or surface.inWindow(view)) and known and type(placed) == "number"
        and placed > stack:Height() + 0.5 then
        view.queueSpec.min = queueHead + themeRow("header", 22) + listRow
        placed = surface.reflowStack(view, stack)
    end
    -- In the dock the list draws whole rows only. The spare below them goes, in order, to one more
    -- bag row, to that row with the detail's card taken down, or to more rows in pane 1. Rows and
    -- padding given last time are counted back first, so a repaint decides the same.
    local queue = view.queuePane
    if view.mode == "compact" and view.detailSpec ~= nil and type(queue) == "table"
        and type(queue._sizeH) == "number" and queue.list ~= nil
        and call(queue.list, "IsShown") == true then
        local row = themeRow(nil, 20)
        local granted = myBaseRows ~= nil and (view.myGranted or 0) or 0
        local card = 2 * themeSpace("md", 8)
        local down = view.cardDown == true
        local listHeight = queue._sizeH + granted * row - (queue._headHeight or rowHeight)
            - (down and card or 0)
        local header = themeRow("header", 22)
        local rows = math.floor((listHeight - header) / listRow)
        local spare = rows >= 1 and math.floor(listHeight - header - rows * listRow) or 0
        local detailUp = detailHeight + (down and card or 0)
        local grant, band, standDown = 0, detailUp, false
        if spare > 0 or #queueProvider.rows < rows then
            local detailShown = call(view.detail, "IsShown") == true
            local slack = detailShown and surface.detailSlack(view) or 0
            if #queueProvider.rows > rows and spare + slack >= listRow then
                band = detailUp - (listRow - spare)
            elseif detailShown and #queueProvider.rows > rows
                and spare + slack + card >= listRow then
                standDown = true
                band = detailUp - card - math.max(0, listRow - spare - card)
            else
                if myBaseRows ~= nil and view.myHasRows == true then
                    -- With every bag row in view, pane 1 may take all the empty room.
                    local blank = spare
                    if #queueProvider.rows < rows then
                        blank = math.floor(listHeight - header - #queueProvider.rows * listRow)
                    end
                    grant = math.min(#myProvider.rows - myBaseRows, math.floor(blank / row),
                        myRoom)
                    if grant < 0 then grant = 0 end
                end
            end
        end
        if myBaseRows ~= nil and grant ~= granted then
            view.myGrant, view.myGranted = grant, grant
            local myList = themeRow("header", 22) + (myBaseRows + grant) * row
            view.mySpec.height = rowHeight + myList
            view.myListHeight = myList
            call(pane.list, "SetListSize", nil, myList)
        end
        if standDown ~= down then
            view.cardDown = standDown
            surface.padDetail(view)
        end
        if band ~= detailHeight or grant ~= granted then
            view.detailSpec.height = band
            placed = stack:Reflow()
        end
    end
    return placed
end

-- New prices repaint the list once and start no search. Columns are measured again only if no row
-- had a figure, so other rows keep their place.
function surface.pricesMoved()
    local priced = false
    for _, model in ipairs(queueProvider.rows) do
        if (queueProvider:figures(model)) ~= nil then
            priced = true
            break
        end
    end
    if not priced then surface.paneHold, surface.sold.state = nil, nil end
    scheduleRefresh()
end

-- Asked for at the first mount: the scan's listener registry is in a file loaded after this one.
function surface.hearPrices()
    if surface.pricesHeard then return end
    surface.pricesHeard = true
    ask("RegisterPriceSourcesListener", surface.pricesMoved)
    ask("RegisterScanSnapshotListener", surface.pricesMoved)
end

local function buildView(container, host, kind)
    local view = { container = container, host = host, mode = nil, dirty = true,
        kind = kind }
    surface.hearPrices()
    sizeTimeLeftColumn()
    sizeCountColumns()
    local stack = UI.Stack(container, {
        gap = 0,
        point = {
            { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 },
        },
    })
    if stack == nil then return nil end
    view.stack = stack
    local stackHost = stack:Host()
    -- A dock mount draws no title: its tab names the surface.
    if kind == "window" and type(UI.SectionHeader) == "function" then
        view.header = UI.SectionHeader(stackHost, { titleResolver = TEXT.section })
        container.header = view.header
    end
    if buildMyPane(view, stackHost) == nil then return nil end
    if buildQueuePane(view, stackHost) == nil then return nil end
    buildRules(view)
    buildDetail(view, stackHost)
    buildBar(view, stackHost)
    surface.buildTryNote(view, stackHost)

    -- A stack puts no gap before its first child, so without a title pane 1 starts at the top.
    view.mySpec = { height = themeRow("nav", 24) + UI.AUCTIONING_MY_HEIGHT, gap = "md" }
    view.queueSpec = { fill = true, min = themeRow("nav", 24) + UI.AUCTIONING_QUEUE_HEIGHT,
        gap = "md" }
    if view.header ~= nil then stack:Add(view.header, { measure = true }) end
    stack:Add(view.myPane, view.mySpec)
    stack:Add(view.queuePane, view.queueSpec)
    if view.detail ~= nil then
        view.detailSpec = { height = UI.AUCTIONING_DETAIL_HEIGHT, gap = "sm" }
        stack:Add(view.detail, view.detailSpec)
    end
    view.footRoom = UI.Frame(stackHost, { width = 1, height = 1,
        point = { "TOPLEFT", stackHost, "TOPLEFT", 0, 0 } })
    if view.footRoom ~= nil then
        call(view.footRoom, "Hide")
        -- With no room left it stays in place but empty, or it would keep its last height.
        view.footRoom._stackAnchorEmpty = true
        view.footRoom.ContentHeight = function(self)
            local room = surface.footRoom(view)
            if room <= 0 then call(self, "SetHeight", 1) end
            return room
        end
        stack:Add(view.footRoom, { measure = true, gap = 0 })
    end
    if view.bar ~= nil then
        view.barSpec = { measure = true, gap = "sm" }
        stack:Add(view.bar, view.barSpec)
        -- The bar can change height outside a paint, and pane 1's rows are budgeted against it.
        call(view.bar, "OnHeight", function()
            if not view.barPaint then relayout(view) end
        end)
    end
    if view.tryNote ~= nil then
        view.tryNoteSpec = { measure = true, gap = "xs" }
        stack:Add(view.tryNote, view.tryNoteSpec)
    end

    -- Runs before the stack's own reflow, which then places the new height.
    if type(stack.HookScript) == "function" then
        pcall(stack.HookScript, stack, "OnSizeChanged", function()
            relayout(view)
            surface.paneRefit(view)
        end)
    end
    -- A mount repaints when shown, and disarms when hidden so another mount can take its task.
    local hook = type(container.HookScript) == "function" and container.HookScript or nil
    if hook ~= nil then
        pcall(hook, container, "OnShow", function()
            if surface.waitsForVisit(view) then return end
            if view.dirty or (surface.followed and surface.wordsMoved()) then BBB:AuctioningRefresh() end
        end)
        pcall(hook, container, "OnHide", function()
            local bar = view.bar
            if type(bar) ~= "table" then return end
            for _, press in ipairs({ bar.post, bar.accept }) do
                if not inFlight(press) and call(press, "Phase") == "armed" then
                    call(press, "Disarm")
                end
            end
        end)
    end
    views[#views + 1] = view
    if syncDataEvents ~= nil then syncDataEvents() end
    surface.followCount()
    return view
end

-- ── The paint ───────────────────────────────────────────────────────────────

local viewIsVisible = Surface.viewIsVisible

local function paintMyPane(view)
    local pane = view.myPane
    if type(pane) ~= "table" then return false end
    local state = BBB:MyAuctionsState()
    local rows = myProvider.rows
    call(pane.list, "SetProvider", view.mode == "compact" and surface.myCompactFor(view)
        or (surface.inPane(view) and surface.myPaneFor(view)) or myProvider)
    view.myHasRows = state == "ready" and #rows > 0
    view.myNone = state == "ready" and #rows == 0
    if state ~= "ready" or #rows == 0 then
        pane._counts = nil
        clearLabel(pane.counts)
        local said = MY_STATE_TEXT[state]
        -- Our window's My auctions page shows them away from the house, so this pane says nothing.
        if state == "ah_closed" and type(UI.SectionReachable) == "function"
            and UI.SectionReachable("myauctions") then
            said = nil
        end
        -- In the auction house's pane a read in flight, or one never answered, stands in the list's
        -- own well, at the list's floor of rows (relayout), so the bags list does not jump twice. On
        -- Retail and WoW Forever the pane keeps its head and its well whatever it holds
        -- (surface.holdsStill): its sentence stands in the well, and an empty well is rows
        -- with nothing in them.
        local fixed = surface.holdsStill(view)
        local held = said ~= nil and (fixed or (state ~= "ah_closed" and surface.inPane(view)))
        call(pane.list, "SetState", held and "empty" or nil,
            held and { becauseResolver = said } or nil)
        call(pane.list, (held or fixed) and "Show" or "Hide")
        if said ~= nil and not held then setResolver(pane.note, said) else call(pane.note, "Clear") end
        call(pane.note, (said ~= nil and not held) and "Show" or "Hide")
        call(pane, (said ~= nil or fixed) and "Show" or "Hide")
        return true
    end
    call(pane.list, "SetState", nil)
    call(pane, "Show")
    call(pane.note, "Clear")
    call(pane.note, "Hide")
    call(pane.list, "Show")
    -- A sold auction stays in the list until its money is mailed, so it does not count as posted.
    local current = ask("AHPostRetailOrForever") == true
    local counts = { undercut = 0, posted = 0, unchecked = 0, lowest = 0, expiring = 0,
        sold = 0, unpriced = 0, current = current }
    -- Auctions the client announced that no read has listed yet: posted, but not checked.
    local unread = current and surface.myUnread(rows) or 0
    counts.posted, counts.unchecked = unread, unread
    for _, model in ipairs(rows) do
        if model.status == "undercut" then counts.undercut = counts.undercut + 1 end
        if model.status == "lowest" then counts.lowest = counts.lowest + 1 end
        if model.status == "expiring" then counts.expiring = counts.expiring + 1 end
        if model.status == "sold" then
            counts.sold = counts.sold + 1
        else
            counts.posted = counts.posted + 1
            -- A listing with nothing to compare it to.
            local held = model.held
            if model.status == "unpriced" then
                counts.unpriced = counts.unpriced + 1
            elseif not model.checked and not (held and surface.HELD_WORDS[held.verdict])
                and not (model.status == "expiring" and current) then
                -- On Retail and WoW Forever an expiring row does not say Unchecked, so it is not
                -- counted as such.
                counts.unchecked = counts.unchecked + 1
            end
        end
    end
    counts.notChecked = surface.holdsNotChecked(call(pane.list, "ColumnWidth", "status"))
    pane._counts = counts
    setResolver(pane.counts, function()
        return postedText(counts.posted, counts.undercut, counts.unchecked, counts.lowest,
            counts.unpriced, counts.notChecked)
    end)
    return true
end

-- Auctions the client reported as created that no read has listed yet.
function surface.myUnread(rows)
    local state = ask("OwnedAuctionsState")
    local created = type(state) == "table" and state.createdUnread or nil
    if type(created) ~= "table" then return 0 end
    local listed = {}
    for _, model in ipairs(rows) do
        if model.auctionId ~= nil then listed[model.auctionId] = true end
    end
    local unread = 0
    for id in pairs(created) do
        if not listed[id] then unread = unread + 1 end
    end
    return unread
end

function surface.myAlerts(counts)
    local expiring, sold = counts.expiring, counts.sold
    if expiring > 0 and sold > 0 then
        return BBB.FormatLabel("AUC_STATUS_EXPIRING_SOLD", "%d expiring · %d sold",
            expiring, sold)
    elseif expiring > 0 then
        return BBB.FormatLabel("AUC_STATUS_EXPIRING", "%d expiring", expiring)
    elseif sold > 0 then
        return BBB.FormatLabel("AUC_STATUS_SOLD", "%d sold", sold)
    end
    return nil
end

-- The forms the head tries, in order: { gaps closed, title plain }. A folded pane leads with what
-- its rows would have said: expiring auctions and sales. `plainToo` means pane 2's title is already
-- plain. Returns whether this title is.
surface.MY_HEAD_FORMS = { { false, false }, { true, false }, { true, true } }

function surface.paintMyCounts(pane, folded, plainToo)
    local counts = type(pane) == "table" and pane._counts or nil
    plainToo = plainToo == true
    if counts == nil then
        if type(pane) == "table" then surface.dressMyTitle(pane, plainToo) end
        return plainToo
    end
    local base = postedText(counts.posted, counts.undercut, counts.unchecked, counts.lowest,
        counts.unpriced, counts.notChecked)
    local alerts = nil
    if folded then
        alerts = surface.myAlerts(counts)
    elseif counts.current and counts.sold > 0 then
        alerts = BBB.FormatLabel("AUC_STATUS_SOLD", "%d sold", counts.sold)
    end
    local md = themeSpace("md", 8)
    if alerts == nil then
        surface.dressMyTitle(pane, plainToo)
        surface.anchorMyCounts(pane, md)
        setResolver(pane.counts, function() return base end)
        return plainToo
    end
    local candidates = {
        BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", alerts, base),
        BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", alerts,
            BBB.FormatLabel("AUC_STATUS_POSTED", "%d posted", counts.posted)),
        alerts,
    }
    -- Shrink the gaps and then the title's face before dropping a count.
    local width, sm = widthOf(pane), themeSpace("sm", 4)
    local toggle = pane._toggleShown and widthOf(pane.toggle) or nil
    local dressed, bare = surface.titleWidths(pane)
    local function room(gap, plain)
        return width - (plain and bare or dressed) - gap
            - (toggle ~= nil and (toggle + gap) or 0)
    end
    local shown = pane.counts.text or pane.counts
    for index, text in ipairs(candidates) do
        setResolver(pane.counts, function() return text end)
        local need = UI.TextWidth(shown, 0)
        for _, form in ipairs(surface.MY_HEAD_FORMS) do
            local gap, plain = form[1] and sm or md, form[2] or plainToo
            if width <= 0 or need <= room(gap, plain)
                or (index == #candidates and form[2]) then
                surface.dressMyTitle(pane, plain)
                surface.anchorMyCounts(pane, gap)
                return plain
            end
        end
    end
    return plainToo
end

-- On Retail and WoW Forever, open posting rules put their own title on the list's head, without
-- counts. Returns whether they do.
function surface.rulesHead(pane)
    local held = rulesOpen and ask("AHPostRetailOrForever") == true
    local title = held and RULE_TEXT.open or TEXT.postQueue
    if pane._title ~= title then
        pane._title = title
        setResolver(pane.title, title)
    end
    if not held then return false end
    clearLabel(pane.counts)
    call(pane.countsHover, "Hide")
    return true
end

-- ── What the item lock leaves out, on the counters' hover ───────────────────

-- Which stacks the item lock leaves out of the list, and how to post the rest of such an item.
surface.LOCK_NAMES_MAX = 6

function surface.lockLines()
    local out = {}
    local held = ask("AHPostLockHidden")
    if type(held) ~= "table" then return out end
    local stacks = tonumber(held.stacks) or 0
    if stacks > 0 then
        local words = label("ITEM_LOCK_REASON", "Locked")
        if type(BBB.ItemLockMark) == "function" then words = BBB.ItemLockMark(words) end
        out[#out + 1] = BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, stacks)
    end
    local items = type(held.items) == "table" and held.items or {}
    for index, item in ipairs(items) do
        if index > surface.LOCK_NAMES_MAX then
            out[#out + 1] = BBB.FormatLabel("UI_DASH_TODO_MORE", "… and %d more",
                #items - surface.LOCK_NAMES_MAX)
            break
        end
        local name = surface.rowName({ itemId = item.itemId, link = item.link })
            or TEXT.itemFallback(item.itemId)
        out[#out + 1] = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", name,
            label("ITEM_LOCK_OTHER_STACK", "Another stack is locked."))
    end
    if #items > 0 then
        out[#out + 1] = label("ITEM_LOCK_OTHER_STACK_TIP", "Bank the locked stack to post the rest.")
    end
    return out
end

-- Hidden when it has nothing to say, so the text's own tooltip works.
function surface.placeCountsHover(pane, region, budget)
    local hover = pane.countsHover
    if hover == nil then return end
    local lines = surface.lockLines()
    hover._budget, hover._lockLines, hover._region = budget == true, lines, region
    call(hover, "ClearAllPoints")
    if region ~= nil and (budget == true or #lines > 0) then
        call(hover, "SetPoint", "TOPLEFT", region, "TOPLEFT", 0, 0)
        call(hover, "SetPoint", "BOTTOMRIGHT", region, "BOTTOMRIGHT", 0, 0)
        call(hover, "Show")
    else
        call(hover, "Hide")
    end
end

-- Our hover covers the text's own tooltip, so it starts with the full words where they are cut.
function surface.countsEnter(owner)
    local tip = rawget(_G, "GameTooltip")
    local lines = type(owner) == "table" and owner._lockLines or nil
    if type(tip) ~= "table" or type(UI.TooltipLine) ~= "function" then return end
    if not owner._budget and (lines == nil or #lines == 0) then return end
    if not call(tip, "SetOwner", owner, "ANCHOR_RIGHT") then return end
    local region = owner._region
    if BBB.PlainValue(call(region, "IsTruncated")) == true then
        local whole = call(region, "GetText")
        if type(whole) == "string" and whole ~= "" then UI.TooltipLine(tip, "title", whole) end
    end
    if owner._budget then UI.TooltipLine(tip, "line", TEXT.budgetTip()) end
    for _, text in ipairs(lines or {}) do UI.TooltipLine(tip, "pair", text) end
    call(tip, "Show")
end

function surface.countsLeave(owner)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" then return end
    if rawequal(BBB.PlainValue(call(tip, "GetOwner")), owner) then call(tip, "Hide") end
end

-- ── The first prices on their way (Retail and WoW Forever) ──────────────────

-- Shown instead of the counts while our scan runs and nothing prices the realm; `short` is for a
-- narrow line. Nil once any price is held.
function surface.scanWords(short)
    if type(ask("ReplicateScanState")) ~= "table" or ask("AHPostRetailOrForever") ~= true
        or ask("IsAuctionHouseOpen") ~= true or ask("HasPrices") ~= false then
        return nil
    end
    if short then return label("AUC_STATUS_SCANNING_SHORT", "Scanning prices") end
    return label("AUC_STATUS_SCANNING", "Scanning prices, keep the auction house open")
end

function surface.sayScan(pane, short)
    setResolver(pane.counts, function() return surface.scanWords(short) or "" end)
end

function surface.scanHead(pane)
    if ask("AHPostRetailOrForever") ~= true then return false end
    surface.hearScan()
    surface.scanSaid = surface.scanWords()
    if surface.scanSaid == nil then return false end
    pane._scanHead = true
    surface.sayScan(pane, false)
    surface.placeCountsHover(pane, pane.counts, false)
    return true
end

local function paintQueueHead(pane, state, status, compact)
    pane._scanHead = false
    if surface.rulesHead(pane) or surface.scanHead(pane) then return true end
    if not ROWLESS_STATES[state] then
        local items = tonumber(status.rows) or 0
        local counts
        if state == "ah_closed" then
            -- Away from the house nothing is ready or blocked, so it counts only what is listed.
            counts = function() return itemsText(items) end
        elseif state == "building"
            and (status.building == true or ask("AHPostRetailOrForever") ~= true) then
            local done = tonumber(status.searched) or 0
            local total = tonumber(status.toSearch) or tonumber(status.ceiling) or 0
            counts = function() return pricedText(done, total) end
        else
            -- Counted from the badges the rows show, not from the lane's tally, which ignores price
            -- quotes. On Retail and WoW Forever a row being read counts as it stood, so the head
            -- changes once.
            local tally, resting = {}, ask("AHPostRetailOrForever") == true
            for _, model in ipairs(queueProvider.allRows or queueProvider.rows) do
                local word = rowBadgeKey(model, surface.postingOff, surface.queueRunning,
                    surface.away, surface.searchesSpent, resting)
                if word == "armed_stale" then word = "checking" end
                tally[word] = (tally[word] or 0) + 1
            end
            counts = function() return queueText(tally) end
        end
        local all = queueProvider.allRows
        if type(all) == "table" and #queueProvider.rows < #all then
            local whole, shown = counts, #queueProvider.rows
            counts = function()
                return metaText(whole(), BBB.FormatLabel("AUC_STATUS_SHOWN", "%d shown", shown))
            end
        end
        -- The visit's remaining searches; the narrow column shows them only when they run low.
        local _, _, remaining = ask("WorkflowSearchBudget")
        local budget = visitOpen and type(remaining) == "number"
            and (not compact or remaining < UI.AUCTIONING_BUDGET_LOW)
        if budget then
            setResolver(pane.counts, function()
                return metaText(counts(), budgetText(remaining))
            end)
        else
            setResolver(pane.counts, counts)
        end
        surface.placeCountsHover(pane, pane.counts, budget == true)
        return true
    end
    clearLabel(pane.counts)
    surface.placeCountsHover(pane, pane.title, false)
    return true
end

-- Repaints only the head, when a scan's start or end changed its words.
function surface.scanHeadMoved()
    local words = surface.scanWords()
    if words == surface.scanSaid then return end
    surface.scanSaid = words
    for _, view in ipairs(views) do
        if viewIsVisible(view) and type(view.queuePane) == "table" then
            paintQueueHead(view.queuePane, BBB:AuctioningState(), queueState(),
                view.mode == "compact")
            relayout(view)
        else
            view.dirty = true
        end
    end
end

-- `ClearContext` only hides the values, so empty them too.
local function clearBarContext(bar)
    if type(bar) ~= "table" then return end
    call(bar, "ClearContext")
    if type(bar.contextItem) == "table" and type(bar.contextItem.SetItem) == "function" then
        bar.contextItem:SetItem(nil)
    end
    clearLabel(bar.contextQty)
    clearMoney(bar.contextUnit)
    clearMoney(bar.contextTotal)
    call(bar.contextNote, "Clear")
end

-- `ClearDiff` only hides its pooled rows, so empty them too.
local function scrubDiff(bar)
    local panel = type(bar) == "table" and bar.diffPanel or nil
    if type(panel) ~= "table" or type(panel.rows) ~= "table" then return end
    for _, row in ipairs(panel.rows) do
        clearMoney(row.wasMoney)
        clearMoney(row.nowMoney)
        clearLabel(row.wasValue)
        clearLabel(row.nowValue)
    end
end

-- Emptied as well as hidden, so the last row's figures are not left in it.
local function clearEditor(editor)
    if type(editor) ~= "table" then return end
    local was = painting
    painting = true
    if type(editor.price) == "table" and type(editor.price.SetCopper) == "function" then
        pcall(editor.price.SetCopper, editor.price, nil)
        editor.price._painted = nil
    end
    surface.showEcho(editor, nil)
    for _, handle in ipairs({ "stack", "stacks" }) do
        local stepper = editor[handle]
        if type(stepper) == "table" and type(stepper.box) == "table"
            and type(stepper.box.SetContents) == "function" then
            pcall(stepper.box.SetContents, stepper.box, "")
        end
    end
    editor._uid, editor._offered, editor._floorMin = nil, nil, nil
    surface.boxTone(editor, false)
    call(editor.accept, "Hide")
    call(editor.hide, "Hide")
    call(editor.soldLabel, "Hide")
    call(editor.sold, "Hide")
    painting = was
    call(editor, "Hide")
end

local function clearDetail(detail)
    if type(detail) ~= "table" then return end
    clearLabel(detail.depositLabel)
    clearMoney(detail.deposit)
    call(detail.note, "Clear")
    clearEditor(detail.editor)
    call(detail, "Hide")
end

-- ── The reading behind the confirm bar ──────────────────────────────────────
--
-- A press ages from the reading behind it, not from its arming, which every repaint resets. On
-- Retail and WoW Forever the key holds only what the post depends on, so a new read that changed
-- nothing is not a new press; elsewhere the reading's time is part of the key.
local reading = nil

local function readingKey(uid, row, sourceName)
    local live = type(row.live) == "table" and row.live or nil
    local diff = type(row.diff) == "table" and row.diff or nil
    return table.concat({
        tostring(uid), tostring(row.state), tostring(row.reason),
        -- The plan can change a task under the same uid, which makes it another post.
        tostring(row.itemId), tostring(row.shapeKey),
        tostring(live and live.unitCopper), tostring(live and live.totalCopper),
        tostring(live and live.lowestCopper), tostring(live and live.lowestScope),
        tostring(row.qty), tostring(row.stackSize), tostring(row.numStacks),
        tostring(row.durationHours),
        tostring(diff and diff.kind), tostring(diff and diff.was),
        tostring(diff and diff.now),
        tostring(sourceName), tostring(row.termsKey),
    }, "\1")
end

-- One slot, not a table: a table would grow without limit on a repaint path.
local function noteReading(uid, row, sourceName, sourceAsOf)
    local key = readingKey(uid, row, sourceName)
    local live = type(row.live) == "table" and row.live or nil
    local stamp = tostring(live and live.lowestAt) .. "\1" .. tostring(sourceAsOf)
    if ask("AHPostRetailOrForever") ~= true then key = key .. "\1" .. stamp end
    if reading == nil or reading.key ~= key or reading.stamp ~= stamp then
        local at = frameNow()
        local age = live and tonumber(live.ageSeconds) or nil
        if at ~= nil and age ~= nil and age > 0 then at = at - age end
        -- The lane's own instant where it gives one, so press and lane agree on the age.
        if live ~= nil and tonumber(live.readOn) ~= nil and ask("AHPostRetailOrForever") == true then
            at = tonumber(live.readOn)
        end
        reading = { key = key, stamp = stamp, at = at }
    end
    return reading.at
end

-- True for a press that is not armed, is armed for something else, or is now too old. A fresh press
-- is left alone, since arming again takes down the difference beside it.
local function needsArm(press, uid, asOf, unit, acceptDiff, termsKey, shownAt, shapeKey, figures)
    if call(press, "Phase") ~= "armed" then return true end
    local ctx = call(press, "Context")
    if type(ctx) ~= "table" or ctx.taskUid ~= uid or ctx.asOf ~= asOf then return true end
    if ctx.shownAt ~= shownAt then return true end
    local opts = type(ctx.opts) == "table" and ctx.opts or {}
    if opts.unitCopper ~= unit or (opts.acceptDiff == true) ~= (acceptDiff == true) then
        return true
    end
    if opts.figures ~= figures then return true end
    -- Edited terms are a different post.
    if opts.termsKey ~= termsKey then return true end
    -- So is a task the plan has changed.
    if opts.shapeKey ~= shapeKey then return true end
    local now = frameNow()
    if asOf ~= nil and now ~= nil
        and (now - asOf) > (surface.pressWindow() or UI.CONFIRM_FRESHNESS_MAX or 30) then
        return true
    end
    return false
end

local function pickPrimary(bar, row, state)
    -- A press waiting on the game stays where the player saw it.
    for _, press in ipairs({ bar.post, bar.accept }) do
        if inFlight(press) then return press end
    end
    if row == nil then
        -- The row can leave the list with its last stack, but how its post ended stays on the bar
        -- until the player picks another row.
        if selected ~= nil and spent[selected] and lastSettle ~= nil
            and lastSettle.taskUid == selected
            and (lastSettle.press == bar.post or lastSettle.press == bar.accept) then
            return lastSettle.press
        end
        return nil
    end
    -- The house is shut, posting is off or the player is in combat: nothing arms.
    if DISARMED_STATES[state] then return nil end
    -- The ending stays until the player moves on.
    if spent[row.taskUid] then
        if lastSettle ~= nil and lastSettle.taskUid == row.taskUid
            and (lastSettle.press == bar.post or lastSettle.press == bar.accept) then
            return lastSettle.press
        end
        return nil
    end
    -- On Retail and WoW Forever the press stays in place during the row's own search, drawn not
    -- ready.
    if row.pricing and ask("AHPostRetailOrForever") == true then
        if type(row.diff) == "table" then return bar.accept end
        if row.state == "ready" or row.state == "armed_stale" then return bar.post end
        return nil
    end
    if type(row.diff) == "table" then return bar.accept end
    -- A row priced only by a quote needs its live check, so it does not arm while that check is out
    -- or cannot run.
    if row.state == "ready" and row.quoted and (row.pricing or row.waits ~= nil) then
        return nil
    end
    if row.state == "ready" then return bar.post end
    return nil
end

-- Only rows from the bags have an editor; a task's terms belong to the task list.
function surface.editableRow(row)
    return type(row) == "table" and row.source == "local" and row.kind == nil
        and row.stackSize ~= nil
end

-- The editor's stepper `handle` over `row`'s own count: down to none where a typed count keeps pieces
-- of the row back (AHPost.lua resolveLocalShape).
function surface.paintCount(editor, handle, row)
    local stepper, stacks = editor[handle], handle == "stacks"
    if type(stepper) ~= "table" or type(row) ~= "table" then return end
    local was = painting
    painting = true
    pcall(stepper.SetRange, stepper, stacks and row.keptBack ~= nil and 0 or 1,
        tonumber(stacks and row.stacksCap or row.stackCap) or 1)
    pcall(stepper.SetValue, stepper, tonumber(stacks and row.numStacks or row.stackSize) or 1, true)
    painting = was
end

-- Painted from the lane's model and never read back as an edit. Any other row empties the editor.
local function paintEditor(view, row)
    local detail = view.detail
    local editor = type(detail) == "table" and detail.editor or nil
    if type(editor) ~= "table" then return false end
    local editable = surface.editableRow(row)
    if not editable then
        clearEditor(editor)
        view.editorShown = false
        return false
    end
    call(editor, "Show")
    view.editorShown = true
    local commodity = row.commodity == true
    painting = true
    -- Every edit goes to this row's uid.
    local moved = editor._uid ~= row.taskUid
    editor._uid = row.taskUid
    -- The box shows the typed price, else the price the next press posts, else an offered one; it
    -- is never rewritten while the player types. A row under its min price is offered a price,
    -- except where a vendor pays more. On Retail and WoW Forever the min price itself stays out of
    -- the box until taken, because there it would look already set.
    local live = type(row.live) == "table" and row.live or nil
    local belowFloor = row.state == "skipped" and row.reason == BBB.AH_SKIP_REASON_BELOW_MIN
    local estimate = (not belowFloor and type(row.estimate) == "table") and row.estimate
        or nil
    local offered = (row.fixedCopper == nil and type(row.suggest) == "table")
        and row.suggest.unitCopper or nil
    local floorOffer = false
    if offered == nil and row.fixedCopper == nil and belowFloor and type(row.skip) == "table"
        and tonumber(row.skip.minCopper) ~= nil and tonumber(row.skip.vendorCopper) == nil then
        -- The first price above the listings under the min price, where the lane found one.
        offered = tonumber(row.skip.offerCopper) or tonumber(row.skip.minCopper)
        floorOffer = tonumber(row.skip.offerCopper) == nil
    end
    local boxed = offered
    if floorOffer and ask("AHPostRetailOrForever") == true then boxed = nil end
    -- Also kept after the player took the offered price, while that price stands.
    local took = surface.tookUnder[row.taskUid]
    local tookHere = type(took) == "table" and row.fixedCopper ~= nil
        and row.fixedCopper == took.copper
    local floorMin = (belowFloor and type(row.skip) == "table" and tonumber(row.skip.minCopper))
        or (tookHere and took.min) or nil
    editor._floorMin = floorMin
    local shown = row.fixedCopper or (live and live.unitCopper)
        or (estimate and estimate.unitCopper) or boxed or nil
    local box = editor.price
    if type(box) == "table" then
        -- A house that posts whole silver gets no copper box.
        if type(UI.MoneyInputGrain) == "function" then
            UI.MoneyInputGrain(box, ask("AHPostPriceGrain"))
        end
        local ok, focused = pcall(function() return box:HasFocus() end)
        if not (ok and focused) and (moved or box._painted ~= shown) then
            pcall(box.SetCopper, box, shown)
            box._painted = shown
            surface.showEcho(editor, nil)
        end
    end
    editor._offered = offered
    -- An offered price is drawn muted: in full colour it would read as the price the press posts.
    surface.boxTone(editor, shown ~= nil and shown == offered and row.fixedCopper == nil
        and live == nil and estimate == nil)
    call(editor.accept, offered ~= nil and "Show" or "Hide")
    if offered ~= nil and editor._floorOffer ~= floorOffer then
        editor._floorOffer = floorOffer
        if floorOffer then
            call(editor.accept, "SetWords", CAPTION.ACCEPT_FLOOR)
        else
            call(editor.accept, "SetKey", "AUC_EDIT_ACCEPT", "Use this price")
        end
    end
    if offered ~= nil then call(editor.accept, "Refresh") end
    setResolver(editor.stackLabel, commodity and EDIT_TEXT.quantity or EDIT_TEXT.stack)
    -- Not while the player types in one: the list can repaint every second.
    if not stepperFocused(editor.stack) then surface.paintCount(editor, "stack", row) end
    if not commodity and not stepperFocused(editor.stacks) then surface.paintCount(editor, "stacks", row) end
    if type(editor.duration) == "table" and row.durationCode ~= nil then
        pcall(editor.duration.Select, editor.duration, row.durationCode)
    end
    -- Hidden where clearing the price would only leave the row under its min price again. A listing over the
    -- min price it took is another matter: the rules now ask for more, and the press shows how much.
    local lowest = live and tonumber(live.lowestCopper) or nil
    local stillUnder = tookHere and took.copper == took.min and lowest ~= nil and lowest < took.min
        and lowest < (tonumber((ask("AHPostRulesMin", row.taskUid))) or took.min)
    call(editor.reset, (row.fixedCopper ~= nil and not stillUnder) and "Show" or "Hide")
    surface.paintHide(editor)
    painting = false
    local width = type(detail.GetWidth) == "function" and tonumber(detail:GetWidth()) or nil
    if width ~= nil and width > 0 then width = width - 2 * select(2, surface.detailPad(view)) end
    -- Fitted before anything measures it. The key changes when the text size does.
    surface.fitPriceBox(editor)
    local lines = surface.hideLines(editor, editorLines(width, view.mode), width, commodity)
    local line = surface.editorLine(view)
    local layoutKey = tostring(lines) .. tostring(commodity) .. tostring(line)
        .. tostring(widthOf(editor.price)) .. surface.captionsKey(editor)
    if view.editorLayout ~= layoutKey then
        view.editorLayout = layoutKey
        editor._line = line
        layoutEditor(editor, lines, commodity)
    end
    view.editorLines = lines
    surface.paintEditorSold(view, editor, row, lines, width)
    if UI.PostSteps ~= nil then
        UI.PostSteps.paint(editor, row, lines, width, surface.takePrice,
            surface.priceLineWidth(editor), row.matchFloor)
    end
    return true
end

-- A warning only: the press still posts the typed price.
local function cheaperText(copper)
    return BBB.FormatLabel("AUC_CHEAPER_WARNING", "a listing at %s each is cheaper",
        surface.coins(copper) or "")
end

-- `own` means the player's own scan saw it, so the age is given in the scan's words.
function surface.seenText(copper, seconds, own)
    local age, now = (ageWords(seconds)), own and ask("ServerNow") or nil
    if type(now) == "number" and type(seconds) == "number" then
        age = (quoteAge({ source = "scan", asOf = now - seconds }, nil, nil, true))
    end
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", BBB.FormatLabel("TOOLTIP_LAST_SEEN",
        "last seen %s", surface.coins(copper) or ""), age)
end

-- What an unpriced row can be compared with: the min buyout of any version of the item, or the last
-- sighting. Also returns the seconds until the words change.
function surface.besideText(beside)
    if type(beside) ~= "table" or surface.coins(beside.copper) == nil then return nil end
    if beside.kind == "seen" then
        local text = surface.seenText(beside.copper, beside.ageSeconds, beside.ownScan)
        if beside.vendorCopper ~= nil then
            text = metaText(text, TEXT.vendorMore(beside.copper, beside.vendorCopper))
        end
        return text, select(2, ageWords(beside.ageSeconds))
    end
    local age, step = quoteAge(beside.quote, nil, nil, true)
    return BBB.FormatLabel("AUC_SOURCE_ANY_VARIANT", "any variant %s · %s",
        surface.coins(beside.copper), age), step
end

-- Why a price is only offered, and where it came from. `beside` is what else is known of the item's
-- price.
local function offerText(offer, beside)
    local age = (ageWords(offer.ageSeconds))
    if tonumber(offer.seenCopper) ~= nil then
        return surface.seenText(offer.seenCopper, offer.ageSeconds, offer.ownScan)
    end
    local lowest, unit = tonumber(offer.lowestCopper), tonumber(offer.unitCopper)
    local listing = lowest ~= nil and surface.coins(lowest) or nil
    local named = (listing ~= nil and unit ~= nil and not offer.own)
        and surface.undercutNamed(offer.undercutCopper, lowest, unit) or nil
    -- Past a bait listing the one named is not the lowest; where it is matched, it is the player's
    -- own.
    local passed = surface.baitPassed(offer.bait)
    local against = listing ~= nil and surface.besideText(beside) or nil
    if against ~= nil then
        return metaText(surface.passed(surface.listingAt(listing, offer.ageSeconds, offer.own,
            passed), offer.bait), against)
    end
    if named ~= nil and passed then
        return surface.passed(BBB.FormatLabel("AUC_SOURCE_OFFER_LISTING",
            "no market value to compare with · next listing %s, less your %s undercut · %s",
            listing, surface.coins(named) or "", age), offer.bait)
    elseif named ~= nil then
        return BBB.FormatLabel("AUC_OFFER_LINE",
            "no market value to compare with · lowest listing %s, less your %s undercut · %s",
            listing, surface.coins(named) or "", age)
    elseif listing ~= nil and offer.own then
        return surface.passed(BBB.FormatLabel("AUC_SOURCE_OFFER_OWN_AT",
            "no market value to compare with · your listing %s · %s", listing, age),
            offer.bait)
    elseif listing ~= nil and passed then
        return surface.passed(BBB.FormatLabel("AUC_SOURCE_OFFER_LISTING_AT",
            "no market value to compare with · next listing %s · %s", listing, age), offer.bait)
    elseif listing ~= nil then
        return BBB.FormatLabel("AUC_OFFER_LINE_AT",
            "no market value to compare with · lowest listing %s · %s", listing, age)
    end
    return BBB.FormatLabel("AUC_OFFER_LINE_AGE", "no market value to compare with · listings read %s", age)
end

-- Nothing prices the item, or the client did not answer the search.
function surface.needsPriceWhy(row)
    if row.unread == true then
        return label("AUC_NEEDS_PRICE_UNREAD_WHY", "No listings could be read for this item yet.")
    end
    return (surface.besideText(row.beside))
        or label("AUC_NEEDS_PRICE_WHY", "No price for this item yet.")
end

-- What the max price was measured from, as words for its age, and the seconds until they change.
function surface.maxFromAge(from)
    if type(from) ~= "table" then return nil end
    if from.kind == "last" then return sinceWords(from.at) end
    return quoteAge(from.quote, from.kind == "market" and "market" or nil)
end

-- The seconds until any age on the detail line changes, or nil.
function surface.focusedTick(model)
    local live = type(model.live) == "table" and model.live or nil
    local asks = type(model.asks) == "table" and model.asks or nil
    local soonest = nil
    local function take(step)
        if step ~= nil and (soonest == nil or step < soonest) then soonest = step end
    end
    if live ~= nil and live.maxFrom ~= nil then take(select(2, surface.maxFromAge(live.maxFrom))) end
    take(select(2, surface.besideText(model.beside)))
    take(select(2, surface.lowText(model)))
    if asks ~= nil then
        take(select(2, ageWords(asks.ageSeconds)))
        if asks.maxFrom ~= nil then take(select(2, surface.maxFromAge(asks.maxFrom))) end
    end
    return soonest
end

-- For a row whose listing is over the max price: that listing, then the max price and what it was
-- measured from.
function surface.asksText(asks, offer)
    local text = nil
    local lowest = tonumber(asks.lowestCopper)
    local listing = lowest ~= nil and surface.coins(lowest) or nil
    local unit = type(offer) == "table" and tonumber(offer.unitCopper) or nil
    local named = (listing ~= nil and unit ~= nil and not asks.own)
        and surface.undercutNamed(offer.undercutCopper, lowest, unit) or nil
    local bait = surface.baitPassed(asks.bait) and asks.bait or nil
    if named ~= nil and bait ~= nil then
        text = BBB.FormatLabel("AUC_SOURCE_LIVE_UNDERCUT_BAIT",
            "next listing %s, less your %s undercut · skipped %s listed %s%% lower · read %s", listing,
            surface.coins(named) or "", tostring(bait.farUnits or bait.units),
            tostring(bait.percent), (ageWords(asks.ageSeconds)))
    elseif named ~= nil then
        text = BBB.FormatLabel("AUC_SOURCE_LIVE_UNDERCUT",
            "lowest listing %s, less your %s undercut · %s", listing,
            surface.coins(named) or "", (ageWords(asks.ageSeconds)))
    elseif listing ~= nil then
        text = surface.passed(surface.listingAt(listing, asks.ageSeconds, asks.own, bait), bait)
    end
    local max = tonumber(asks.maxCopper) ~= nil and surface.coins(asks.maxCopper) or nil
    local from = type(asks.maxFrom) == "table" and asks.maxFrom or nil
    if max ~= nil and from ~= nil then
        local said
        if from.kind == "last" then
            said = BBB.FormatLabel("AUC_SOURCE_MAX_LAST",
                "your max price %s · from your last post · %s", max, (surface.maxFromAge(from)))
        elseif from.kind == "market" then
            said = BBB.FormatLabel("AUC_SOURCE_MAX_MARKET",
                "your max price %s · from market value · %s", max, (surface.maxFromAge(from)))
        else
            said = BBB.FormatLabel("AUC_SOURCE_MAX_BUYOUT",
                "your max price %s · from min buyout · %s", max, (surface.maxFromAge(from)))
        end
        text = text ~= nil and metaText(text, said) or said
    end
    return text
end

-- Our search cannot tell this item's versions apart, so the player posts it in the auction house's
-- own window: the Sell tab on the modern house, Auctions on the legacy one.
function surface.variantText(model)
    if type(model) ~= "table" or model.itemId == nil then return nil end
    local name = type(UI.ItemName) == "function" and UI.ItemName(model.itemId, scheduleRefresh)
        or nil
    if type(name) ~= "string" or name == "" then name = TEXT.itemFallback(model.itemId) end
    local size = math.floor(tonumber(model.stackSize) or 0)
    local count = math.floor(tonumber(model.qty) or 0)
    local modern = ask("AuctionGeneration") == "modern"
    if size > 0 and count > 0 then
        if modern then
            return BBB.FormatLabel("AUC_VARIANT_SELL_TAB",
                "This search can't tell the versions of %s apart. Post it yourself in the"
                .. " auction house's Sell tab: %d in stacks of %d.", name, count, size)
        end
        return BBB.FormatLabel("AUC_VARIANT_AUCTIONS_TAB",
            "This search can't tell the versions of %s apart. Post it yourself in the"
            .. " auction house's Auctions tab: %d in stacks of %d.", name, count, size)
    end
    return nil
end

-- Shorter, for the bar's two lines.
function surface.variantBarText()
    if ask("AuctionGeneration") == "modern" then
        return label("AUC_VARIANT_BAR_SELL", "post it yourself in the auction house's Sell tab.")
    end
    return label("AUC_VARIANT_BAR_AUCTIONS",
        "post it yourself in the auction house's Auctions tab.")
end

-- Adds which bait listing the reading skipped.
function surface.passed(text, bait)
    if type(bait) ~= "table" or tonumber(bait.units) == nil or tonumber(bait.percent) == nil then
        return text
    end
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", text, BBB.FormatLabel("AUC_BAIT_PASSED",
        "skipped %s listed %s%% lower", tostring(bait.farUnits or bait.units), tostring(bait.percent)))
end

function surface.baitPassed(bait)
    return type(bait) == "table" and tonumber(bait.units) ~= nil and tonumber(bait.percent) ~= nil
end

-- `passed` means a cheaper bait was skipped, so the listing must not be called the lowest.
function surface.listingAt(listing, ageSeconds, own, passed)
    local age = (ageWords(ageSeconds))
    if own then
        return BBB.FormatLabel("AUC_SOURCE_LIVE_OWN_AT", "your listing %s · %s", listing, age)
    elseif passed then
        return BBB.FormatLabel("AUC_SOURCE_LISTING_AT", "next listing %s · %s", listing, age)
    end
    return BBB.FormatLabel("AUC_SOURCE_LIVE_AT", "lowest listing %s · %s", listing, age)
end

-- The amount to name as the player's undercut, or nil. The gap can be smaller than the setting when
-- something else held the price up, and a gap from price rounding alone is no undercut.
function surface.undercutNamed(set, lowest, unit)
    local gap = lowest - unit
    if gap <= 0 then return nil end
    set = tonumber(set)
    if set == nil then return gap end
    if set <= 0 then return nil end
    return math.min(set, gap)
end

-- Names the listing and the undercut, so the player can check the price. Nil where the price was
-- not made that way.
function surface.undercutLine(live)
    if type(live) ~= "table" or live.basis ~= "lowest" then return nil end
    local lowest, unit = tonumber(live.lowestCopper), tonumber(live.unitCopper)
    if lowest == nil or unit == nil then return nil end
    local bait = type(live.bait) == "table" and live.bait or nil
    local named = surface.undercutNamed(live.undercutCopper, lowest, unit)
    if named == nil then
        local said = bait ~= nil and tonumber(bait.units) ~= nil and tonumber(bait.percent) ~= nil
        local listing = said and surface.coins(lowest) or nil
        if listing == nil then return nil end
        return surface.passed(surface.listingAt(listing, live.ageSeconds, live.own, true), bait)
    end
    local listing, under = surface.coins(lowest), surface.coins(named)
    if listing == nil or under == nil then return nil end
    if bait ~= nil and tonumber(bait.units) ~= nil and tonumber(bait.percent) ~= nil then
        return BBB.FormatLabel("AUC_SOURCE_LIVE_UNDERCUT_BAIT",
            "next listing %s, less your %s undercut · skipped %s listed %s%% lower · read %s",
            listing, under, tostring(bait.farUnits or bait.units), tostring(bait.percent),
            (ageWords(live.ageSeconds)))
    end
    return BBB.FormatLabel("AUC_SOURCE_LIVE_UNDERCUT", "lowest listing %s, less your %s undercut · %s",
        listing, under, (ageWords(live.ageSeconds)))
end

-- For a price the max or min price decided: the listing it was held against, and then what held it.
-- Nil where neither did.
function surface.heldLine(live)
    if type(live) ~= "table" or (live.basis ~= "ceiling" and live.basis ~= "floor") then
        return nil
    end
    local listing = tonumber(live.lowestCopper) ~= nil and surface.coins(live.lowestCopper) or nil
    if listing == nil then return nil end
    local read = surface.passed(surface.listingAt(listing, live.ageSeconds, live.own,
        surface.baitPassed(live.bait)), live.bait)
    if live.basis == "floor" then
        return read, live.vendorHeld and TEXT.vendorRaised(live.vendorHeld) or TEXT.floorHeld()
    end
    if live.vendorHeld then return read, TEXT.vendorHeld(live.vendorHeld) end
    local from = type(live.maxFrom) == "table" and live.maxFrom or nil
    if from ~= nil and from.kind == "market" then
        return read, BBB.FormatLabel("AUC_SOURCE_CEILING_MARKET",
            "capped at your max price · from market value · %s", (surface.maxFromAge(from)))
    end
    return read, label("AUC_SOURCE_CEILING_HELD", "capped at your max price")
end

-- The lane's sentence with its money in the compact form used here.
function surface.diffText(latched)
    local text = ask("AHPostDiffText", latched) or ""
    if type(latched) ~= "table" then return text end
    local figures = (latched.kind == "price_moved" and { latched.now })
        or (latched.kind == "low_price" and { latched.now, latched.was }) or {}
    local from = 1
    for _, copper in ipairs(figures) do
        local ok, spaced = pcall(BBB.FormatMoneyIcons, BBB, copper or 0)
        local compact = surface.coins(copper or 0)
        local at = (ok and type(spaced) == "string" and spaced ~= "")
            and text:find(spaced, from, true) or nil
        if at ~= nil and compact ~= nil then
            text = text:sub(1, at - 1) .. compact .. text:sub(at + #spaced)
            from = at + #compact
        end
    end
    return text
end

-- A task's low price as facts for the detail line, where the player posts it in the game's window.
-- A press of ours would stop on it instead.
function surface.guidedLow(view, row)
    local low = type(row) == "table" and type(row.low) == "table" and row.low or nil
    local press = low ~= nil and type(view.bar) == "table" and view.bar.post or nil
    if press == nil or call(press, "Mechanism") ~= "player-executes" then return nil end
    local facts = {}
    for line in (surface.diffText(low) .. "\n"):gmatch("(.-)\n") do
        for _, fact in ipairs(surface.facts(line) or { line }) do
            if fact ~= "" then facts[#facts + 1] = fact end
        end
    end
    return #facts > 0 and facts or nil
end

-- Says before the press that the bags hold only part of what the task has left.
function surface.taskShortText(row)
    if type(row) ~= "table" or row.source ~= "plan" or row.commodity == true
        or type(row.diff) == "table" then
        return nil
    end
    local have, left = tonumber(row.bagShare), tonumber(row.leftQty)
    if have == nil or left == nil or have < 1 or have >= left then return nil end
    return BBB.FormatLabel("AUC_TASK_SHORT_BAGS", "%d of the %d left are in your bags",
        have, left)
end

-- What the typed price leaves after the auction house's cut, beside what a vendor pays.
function surface.typedVendorNets(unit, vendor)
    unit, vendor = tonumber(unit), tonumber(vendor)
    local bps = tonumber(ask("AHPostVendorCutBps"))
    if unit == nil or vendor == nil or bps == nil or bps ~= bps or bps < 0 or bps >= 10000 then
        return nil
    end
    -- Rounded down: the house takes its cut from the whole sale, not from each unit.
    local net = math.floor(unit * (10000 - bps) / 10000)
    return BBB.FormatLabel("AUC_TYPED_VENDOR_NETS", "nets %s after the cut · a vendor pays %s",
        surface.coins(net), surface.coins(vendor))
end

-- Which of the player's limits a typed price is under. It posts all the same.
function surface.typedUnderText(row)
    local estimate = type(row) == "table" and row.fixedCopper ~= nil and row.estimate or nil
    local under = type(estimate) == "table" and type(estimate.under) == "table"
        and estimate.under or nil
    if under == nil then return nil end
    local min = under.minCopper ~= nil and surface.coins(under.minCopper) or nil
    local vendor = under.vendorCopper ~= nil and surface.coins(under.vendorCopper) or nil
    if vendor == nil and under.vendorMore ~= nil then
        local more = surface.typedVendorNets(estimate.unitCopper, under.vendorMore)
            or TEXT.vendorMore(estimate.unitCopper, under.vendorMore)
        if min == nil then return more end
        return metaText(BBB.FormatLabel("AUC_TYPED_UNDER_MIN", "under your min price %s", min),
            more)
    end
    if min ~= nil and vendor ~= nil then
        return BBB.FormatLabel("AUC_TYPED_UNDER_BOTH",
            "under your min price %s and the vendor price %s", min, vendor)
    elseif min ~= nil then
        return BBB.FormatLabel("AUC_TYPED_UNDER_MIN", "under your min price %s", min)
    elseif vendor ~= nil then
        return BBB.FormatLabel("AUC_TYPED_UNDER_VENDOR", "under the vendor price %s", vendor)
    end
    return nil
end

function surface.typedLowReason(row)
    local estimate = type(row) == "table" and row.estimate or nil
    local under = type(estimate) == "table" and type(estimate.under) == "table"
        and estimate.under or nil
    if under ~= nil and under.minCopper == nil
        and (under.vendorMore ~= nil or under.vendorCopper ~= nil)
        and ask("AHPostRetailOrForever") == true then
        return TEXT.typedLowVendor
    end
    return TEXT.typedLow
end

-- For a market that has fallen far below the min buyout we hold: names that min buyout, and returns
-- the seconds until its age changes.
function surface.fallenText(row)
    if type(row) ~= "table" then return nil end
    local from = type(row.live) == "table" and row.live.fallen or nil
    if from == nil and row.fixedCopper ~= nil and type(row.estimate) == "table" then
        from = row.estimate.fallen
    end
    local coins = type(from) == "table" and surface.coins(from.copper) or nil
    if coins == nil then return nil end
    local age, step = quoteAge(from.quote, nil, nil, true)
    return BBB.FormatLabel("AUC_LOW_FALLEN", "min buyout was %s · %s", coins, age), step
end

-- THE BAR'S ONE LOW PRICE SENTENCE over a post, the first of these that is true (Retail and WoW
-- Forever): making one costs more than it brings, the player paid more for one (AHPost.lua
-- BBB:AHPostLowPrice); a price they typed stands under their own rules or what a vendor pays; the
-- market has fallen far under what was held for it; a plain good goes far under its market value.
-- Then the seconds until its words move. Nil for none, and off those clients but for a typed price.
function surface.lowText(row)
    if type(row) ~= "table" then return nil end
    local low = ask("AHPostLowPrice", row.taskUid, (select(2, pressPost(row))))
    local kind = type(low) == "table" and low.kind or nil
    local coins = kind ~= nil and surface.coins(low.copper) or nil
    if coins ~= nil and kind == "made" then
        local text = BBB.FormatLabel("TOOLTIP_DETAIL_COST", "costs %s each to make", coins)
        if tonumber(low.at) == nil then return text end
        local age, step = sinceWords(low.at)
        return metaText(text, age), step
    elseif coins ~= nil and kind == "paid" then
        return BBB.FormatLabel("AUC_LOW_PAID", "you paid %s each", coins)
    end
    if surface.typedUnderText(row) ~= nil then return surface.typedLowReason(row)() end
    local fallen, step = surface.fallenText(row)
    if fallen ~= nil or coins == nil then return fallen, step end
    local age, moves = quoteAge(low.quote, "market", nil, true)
    return metaText(BBB.FormatLabel("AUC_LOW_MARKET", "market value %s", coins), age), moves
end

-- What the player gets for the post the bar names once the house has taken its cut, in place of its
-- total (Retail and WoW Forever); nil where the bar keeps the total: beside a list that draws none
-- (the dock's column), and at an auctioneer whose cut is not known. Every single item is an auction
-- of its own, and the cut is taken on each.
function surface.youGet(view, row, quantity, unit, total)
    quantity, unit, total = tonumber(quantity), tonumber(unit), tonumber(total)
    local list = view.queuePane and view.queuePane.list
    if unit == nil or total == nil or ask("AHPostRetailOrForever") ~= true or view.mode == "compact"
        or call(list, "ColumnShown", "total") ~= true or ask("AHPostCutKnown") ~= true then
        return nil
    end
    local bps = tonumber((ask("AHPostVendorCutBps")))
    if bps == nil or bps < 0 or bps >= 10000 then return nil end
    if row.commodity == false and quantity ~= nil then
        return (unit - math.floor(unit * bps / 10000)) * quantity
    end
    return total - math.floor(total * bps / 10000)
end

-- Set off from the price before it, whose "each" would else run into it.
function TEXT.youGet() return "· " .. label("AUC_BAR_YOU_GET", "you get") end

-- True when the player's last post on this row already went out at a price this low.
function surface.tookFall(bar, row)
    local posted = surface.lastPosted
    if type(posted) ~= "table" or posted.bar ~= bar or posted.taskUid ~= row.taskUid then
        return false
    end
    local quantity, total = tonumber(posted.quantity) or 0, tonumber(posted.totalCopper)
    local unit = type(row.live) == "table" and tonumber(row.live.unitCopper) or nil
    return quantity > 0 and total ~= nil and unit ~= nil and unit * quantity >= total
end

-- Breaks the line between facts, never inside one. Measured through the trusted setter: the
-- untrusted one strips the `|` of a coin icon, and its code would be measured as letters.
function surface.factLines(parts, width)
    local probe = probes.badge
    local text = nil
    if type(probe) ~= "table" or (tonumber(width) or 0) <= 0 then
        for _, part in ipairs(parts) do text = text ~= nil and metaText(text, part) or part end
        return text
    end
    local lines, current = {}, nil
    for _, part in ipairs(parts) do
        local candidate = current ~= nil and metaText(current, part) or part
        probe:SetResolver(function() return candidate end)
        if current ~= nil and UI.TextWidth(probe, 0) > width then
            lines[#lines + 1] = current
            current = part
        else
            current = candidate
        end
    end
    probe:Clear()
    lines[#lines + 1] = current
    return table.concat(lines, "\n")
end

-- Split at the separator every translated line uses; nil for a single fact.
function surface.facts(text)
    if type(text) ~= "string" then return nil end
    local sep = surface.joinSeparator()
    local parts = {}
    for part in (text .. sep):gmatch("(.-)" .. (sep:gsub("%p", "%%%0"))) do
        if part ~= "" then parts[#parts + 1] = part end
    end
    return #parts > 1 and parts or nil
end

function surface.joinSeparator()
    return BBB.JoinSeparator()
end

-- Drops the period of a sentence that another fact follows, but not of an abbreviation ("24 Std.",
-- "24 ч."). Lengths are in bytes, so a Cyrillic letter counts as two.
function surface.joinFacts(parts)
    local text = nil
    for index, part in ipairs(parts) do
        local word = index < #parts and part:find(" ", 1, true) and part:match("(%S+)%.$")
            or nil
        if word and not word:find("%.$") and (#word >= 4 or word:find("^%l")) then
            part = part:sub(1, -2)
        end
        text = text ~= nil and metaText(text, part) or part
    end
    return text
end

-- Beside the deposit where one line is enough, else across the full width under it.
local function placeNote(view, detail, anchor, line, parts)
    local note = detail.note
    surface.padDetail(view)
    local pad = tonumber(detail._padX) or 0
    -- The text is measured below, before the line gets its place.
    detail._noteTop = detail._noteTop or UI.AUCTIONING_DETAIL_NOTE_INSET
    surface.anchorLine(view)
    call(note, "SetMaxLines", view.editorShown and 4 or nil)
    if line ~= nil then setResolver(note, line) else call(note, "Clear") end
    local x = 0
    if anchor ~= nil then
        x = UI.TextWidth(detail.depositLabel, 0)
        if anchor == detail.deposit then
            x = x + themeSpace("sm", 4) + UI.TextWidth(detail.deposit, 0)
        end
        if x > 0 then x = math.ceil(x + themeSpace("md", 8)) end
    end
    local top = UI.AUCTIONING_DETAIL_NOTE_INSET
    local width = widthOf(detail)
    if width > 0 then width = math.max(1, width - 2 * pad) end
    local beside = not (x > 0 and width > 0 and UI.TextWidth(note.text, 0) > width - x)
    if not beside then
        x = 0
        top = UI.AUCTIONING_DETAIL_HEIGHT - UI.AUCTIONING_DETAIL_NOTE_INSET
    end
    if type(parts) == "table" and #parts > 1 and width > 0
        and UI.TextWidth(note.text, 0) > width - x then
        local wrapped = surface.factLines(parts, width - x)
        if wrapped ~= nil then setResolver(note, function() return wrapped end) end
    end
    detail._noteX, detail._noteTop = x, top
    surface.anchorLine(view)
    if type(note.Fit) == "function" then pcall(note.Fit, note) end
end

-- The dock's bar leaves the unit price out for a row without an editor, so this line says it.
local function pressLine(row)
    local quantity, unit = pressPost(row)
    quantity = tonumber(quantity)
    if quantity == nil or quantity < 1 or tonumber(unit) == nil then return nil end
    local coins = surface.coins(unit)
    if coins == nil then return nil end
    return BBB.FormatLabel("AUC_DETAIL_POST", "%d × %s each", quantity, coins)
end

local function paintDetail(view, row, name, asOf)
    local detail = view.detail
    if type(detail) ~= "table" then return end
    if row == nil then
        clearDetail(detail)
        view.editorShown = false
        return
    end
    call(detail, "Show")
    paintEditor(view, row)
    local live = type(row.live) == "table" and row.live or nil
    local hours = tonumber(row.durationHours)
    local function withHours(text)
        if hours == nil or view.editorShown then return text end
        return metaText(text, surface.listingHours(hours))
    end
    -- A row that cannot post says its reason first, so a cut line loses the source and not the
    -- reason.
    local planTerms = row.source == "plan"
        and label("AUC_PLAN_TERMS", "set by your task list") or nil
    local function withPlan(text)
        if planTerms == nil then return text end
        if text == nil or text == "" then return planTerms end
        return metaText(text, planTerms)
    end
    -- A refused edit, or a price that cannot be read, comes before anything else.
    local refused = editNote ~= nil and editNote.taskUid == row.taskUid
        and editNote.sentence or nil
    if refused == nil and view.editorShown and type(detail.editor) == "table"
        and detail.editor._invalidShown == true then
        refused = TEXT.priceHow()
    end
    if live == nil or refused ~= nil then
        clearLabel(detail.depositLabel)
        clearMoney(detail.deposit)
        call(detail.deposit, "Hide")
        local sentence = refused
        if sentence == nil then
            -- A row that waits only for its reading, or is ready from a price quote, says where its
            -- figure came from; the bar says what it waits for.
            local waiting = (row.state == "deferred" and not row.pricing
                and (row.reason == "not_priced" or row.reason == "throttled"
                    or row.reason == "scan_running")) or row.quoted == true
            local offer = row.state == "deferred" and row.reason == "needs_price"
                and row.fixedCopper == nil and type(row.suggest) == "table"
                and row.suggest or nil
            local source = waiting and figureSource(row) or nil
            local asks = (row.state == "deferred" and row.reason == "needs_price"
                and row.fixedCopper == nil and type(row.asks) == "table")
                and surface.asksText(row.asks, row.suggest) or nil
            if asks ~= nil then
                sentence = asks
            elseif offer ~= nil then
                sentence = offerText(offer, row.beside)
            elseif row.state == "deferred" and row.reason == "needs_price" and visitOpen then
                sentence = surface.needsPriceWhy(row)
            else
                sentence = source ~= nil and withHours(source) or rowStateText(row, true)
            end
            sentence = withPlan(sentence)
        end
        -- A coin amount split over two lines would read as two amounts.
        local parts = surface.facts(sentence)
        local line = parts ~= nil and surface.joinFacts(parts) or sentence
        placeNote(view, detail, nil, function() return line end, parts)
        return
    end
    local deposit, why = queueProvider.deposit, queueProvider.depositWhy
    local anchor = nil
    if deposit ~= nil then
        setResolver(detail.depositLabel, depositLabelText)
        if type(detail.deposit) == "table" then detail.deposit:SetCopper(deposit) end
        call(detail.deposit, "Show")
        anchor = detail.deposit
    else
        clearMoney(detail.deposit)
        call(detail.deposit, "Hide")
        clearLabel(detail.depositLabel)
    end
    -- Only an unchanged task-list price names the list's own source and age.
    local source
    if row.source == "plan" and live.basis == "normal" and type(name) == "string" then
        source = sourceLine(name, asOf)
    else
        source = figureSource(row)
    end
    -- The press lists one stack of several; without this the bar's total would read as the whole
    -- row's.
    local stackOf = (row.pending == nil and row.diff == nil) and stackOfText(row) or nil
    -- Most important first, since a narrow line is cut at the end.
    local parts = {}
    local function add(part)
        if part ~= nil and part ~= "" then parts[#parts + 1] = part end
    end
    -- Where the player posts by hand, no press of ours stops a low price, so it comes first.
    local low = surface.guidedLow(view, row)
    for _, fact in ipairs(low or { planTerms }) do add(fact) end
    if deposit == nil and why == "unstaged" then add(TEXT.depositAtStaging()) end
    if view.mode == "compact" and not view.editorShown then add(pressLine(row)) end
    local read, held = surface.heldLine(live)
    -- A version priced from its own listing alone also says what any version of the item goes for.
    local against = surface.besideText(row.beside)
    if against ~= nil and tonumber(live.lowestCopper) ~= nil then
        source = surface.listingAt(surface.coins(live.lowestCopper), live.ageSeconds, live.own)
    end
    add(read or surface.undercutLine(live) or source)
    for _, fact in ipairs(held ~= nil and (surface.facts(held) or { held }) or {}) do add(fact) end
    add(against)
    if source ~= nil and live.cheaperCopper ~= nil then add(cheaperText(live.cheaperCopper)) end
    add(surface.typedUnderText(row))
    add(surface.taskShortText(row))
    add(ask("AHPostOneAPressNote", row.taskUid))
    add(stackOf)
    if hours ~= nil and not view.editorShown then add(surface.listingHours(hours)) end
    local text = nil
    for _, part in ipairs(parts) do text = text ~= nil and metaText(text, part) or part end
    local line = text ~= nil and function() return text end or nil
    placeNote(view, detail, anchor, line, parts)
end

local WAIT_STATES = {
    building = true, throttled = true, waiting_coordinator = true, sweep_in_flight = true,
}

local function sectionLine(bar, state, row)
    local primary = bar:Primary()
    local phase = primary ~= nil and call(primary, "Phase") or nil
    local refused = surface.notPosted
    if row ~= nil and type(refused) == "table" and refused.kind == "searches"
        and refused.taskUid == row.taskUid and (phase == "stale" or phase == "armed") then
        local said = refused.sentence
        bar:SetState("disarmed", { titleResolver = TEXT.notPostedTitle,
            becauseResolver = function() return said end, tone = "warn" })
        return true
    end
    -- The client's second press listed all of this row, but the game may still refuse it for a
    -- moment.
    if row ~= nil and (tonumber(row.leftQty) or 0) <= 0 and ask("AHPostConfirmWaits", row.taskUid) == true then
        bar:SetState("pending")
        return true
    end
    -- The game never confirmed the post, so the item is held for review.
    if surface.unknownHeld(row, phase) then
        bar:SetState("unknown", { becauseResolver = TEXT.unknownWayOut })
        return true
    end
    -- The press still waits on another row's post, so say what is still listing.
    if phase == "pending" and row ~= nil then
        local ctx = call(primary, "Context")
        if type(ctx) == "table" and ctx.taskUid ~= row.taskUid and surface.followsRun(ctx) then
            bar:SetState("pending", { becauseResolver = surface.stillListingText })
            return true
        end
    end
    -- In these phases the press itself has put the text on the bar.
    if phase == "pending" or phase == "blizzard_confirm" or phase == "review"
        or phase == "stale" or phase == "done" then
        return false
    end
    if phase == "armed" and call(primary, "Mechanism") == "player-executes" then
        return false
    end
    -- The rules cover the list, so "pick an item" would make no sense.
    if rulesOpen then
        bar:SetState("idle")
        return true
    end
    -- Nothing is left to post: the run's totals stay until the next pick or press.
    if row == nil and surface.runOver and not DISARMED_STATES[state]
        and surface.lastPosted ~= nil and surface.lastPosted.bar == bar then
        bar:SetState("done", { becauseResolver = surface.runText })
        return true
    end
    local draft = row ~= nil and surface.heldDraft(row.taskUid) or nil
    if draft ~= nil then
        bar:SetState("disarmed", { titleResolver = TEXT.notPostedTitle,
            becauseResolver = surface.draftText(draft), tone = "warn" })
        return true
    end
    if row ~= nil and type(row.diff) == "table" then
        local latched = row.diff
        bar:SetState("review", {
            -- A short bag is not a changed quantity, so it has its own title.
            titleResolver = (latched.kind == "shortfall" and TEXT.shortfallTitle)
                or (latched.kind == "low_price" and TEXT.typedLowTitle) or nil,
            becauseResolver = function() return surface.diffText(latched) end,
        })
        return true
    end
    if row ~= nil and not DISARMED_STATES[state] and surface.lockHeld(row) then
        bar:SetState("disarmed", { titleResolver = TEXT.notPostedTitle,
            becauseResolver = surface.lockText, tone = "warn" })
        return true
    end
    if row ~= nil and row.reason == "awaiting_client_confirmation"
        and not DISARMED_STATES[state] and (row.needUnread or surface.gateHeld(row)) then
        bar:SetState("pending", { becauseResolver = row.needUnread and BLANK or function()
            return ask("AHPostRowText", "client_busy") or ""
        end })
        return true
    end
    if row ~= nil and row.reason == "awaiting_client_confirmation"
        and not DISARMED_STATES[state] then
        -- The client's own warning is added because the lane closed the client's dialog.
        local held = type(row.pending) == "table" and row.pending or nil
        bar:SetState("guided", {
            becauseResolver = function()
                return warningLine({
                    sentence = ask("AHPostRowText", "awaiting_client_confirmation") or "",
                    warningText = held and held.warningText or nil,
                })()
            end,
        })
        return true
    end
    if state == "armed_stale" then
        bar:SetState("stale", { becauseResolver = STATE_TEXT.armed_stale })
        return true
    end
    -- A typed price needs no reading, so Post over it waits for none of the states below.
    local typedReady = row ~= nil and phase == "armed" and bar.heldSince == nil
        and surface.typedRow(row) and ask("AHPostRetailOrForever") == true
    if state == "sweep_in_flight" and not typedReady then
        -- Our own sweep is the wait here, not the game.
        bar:SetState("pending", { titleResolver = UI.SweepHold.title,
            becauseResolver = UI.SweepHold.line })
        UI.SweepHold.watch(surface.sweepWatch, scheduleRefresh, surface.visitOpen)
        return true
    end
    -- On Retail and WoW Forever an ordinary wait is named only after `QUIET_WAIT` seconds, and
    -- never over the row the page picked by itself. A market scan is named at once.
    local held = primary ~= nil and bar.heldSince ~= nil
    local quiet = held and not DISARMED_STATES[state] and surface.quietWait(state)
    local unasked = row ~= nil and surface.unasked(row)
    if quiet and not unasked and surface.heldLong(bar) then
        bar:SetState("pending", { becauseResolver = STATE_TEXT[state] })
        return true
    elseif not quiet and WAIT_STATES[state] and not typedReady then
        bar:SetState("pending", { becauseResolver = STATE_TEXT[state] })
        return true
    elseif not quiet and held and not DISARMED_STATES[state] and bar.heldSince.why == "gate"
        and ((not unasked and surface.heldLong(bar, "gate")) or surface.scanHoldsGate()) then
        bar:SetState("pending", { becauseResolver = STATE_TEXT.throttled })
        return true
    end
    -- The press is still armed at the old price, so say that the typed one is not set yet.
    local stop = surface.notPosted
    if row ~= nil and primary ~= nil and phase == "armed" and surface.priceDraft(row.taskUid)
        and not (stop ~= nil and stop.taskUid == row.taskUid and stop.kind == "refused") then
        bar:SetState("guided", { becauseResolver = TEXT.priceDraft })
        return true
    end
    -- A press that posted nothing and re-armed the same press over the same row says so
    -- until the player presses or picks again: the screen would otherwise look exactly as
    -- it did before the click. Not over a low price the click itself set, or one that is low
    -- only since it was read again: the Low price warning below is what the next press needs said.
    local low = row ~= nil and primary ~= nil and (phase == "armed" or held)
        and surface.lowText(row) or nil
    local modern = ask("AHPostRetailOrForever") == true
    if stop ~= nil and row ~= nil and stop.taskUid == row.taskUid and primary ~= nil
        and phase == "armed" and TEXT.NOT_POSTED[stop.kind] ~= nil
        and not (low ~= nil and (stop.kind == "typed" or (modern and stop.kind == "stale" and not stop.low))) then
        local said = stop.sentence
        bar:SetState("disarmed", { titleResolver = not stop.failed and TEXT.notPostedTitle or nil,
            becauseResolver = said ~= nil and function() return said end
                or TEXT.NOT_POSTED[stop.kind], tone = not stop.failed and "warn" or nil,
            failed = stop.failed })
        return true
    end
    -- A low price says why over its Post (surface.lowText), and the press still posts at it: on
    -- Retail and WoW Forever ahead of the last post's own line, save over the row's own next lot
    -- (surface.tookFall), whose last press took the price.
    local posted = surface.lastPosted
    local done = posted ~= nil and posted.bar == bar and primary ~= nil and (phase == "armed" or held)
    if low ~= nil and (not done or (modern and not surface.tookFall(bar, row))) then
        bar:SetState("disarmed", { titleResolver = TEXT.typedLowTitle,
            becauseResolver = function() return (surface.lowText(row)) or "" end, tone = "warn" })
        return true
    end
    -- A confirmed post arms the next press at once, so the bar keeps naming what was listed until
    -- the player's next pick or press.
    if done then
        bar:SetState("done", { becauseResolver = surface.lastPostedText })
        return true
    end
    -- A typed price still posts this row, so say that rather than "nothing here can be posted".
    if primary == nil and row ~= nil and row.state == "skipped" and row.source == "local"
        and row.reason == BBB.AH_SKIP_REASON_BELOW_MIN and state ~= "budget_spent"
        and not DISARMED_STATES[state] then
        local overMax = type(row.skip) == "table" and tonumber(row.skip.maxCopper) ~= nil
        -- A vendor pays more: say so and ask for nothing.
        if not overMax and type(row.skip) == "table" and tonumber(row.skip.vendorCopper) ~= nil then
            bar:SetState("disarmed", { titleResolver = ROW_BADGE[TEXT.vendorKey(row)][2],
                becauseResolver = STATE_TEXT.vendor_more })
            return true
        end
        local offer = not overMax and type(row.skip) == "table"
            and tonumber(row.skip.offerCopper) ~= nil
        local silver = type(row.skip) == "table" and row.skip.vendorSilver == true
        local floor = ask("AHPostRetailOrForever") == true and STATE_TEXT.below_floor_rules
            or STATE_TEXT.below_floor
        bar:SetState("guided", { becauseResolver = offer and STATE_TEXT.needs_price
            or silver and STATE_TEXT.vendor_min or overMax and STATE_TEXT.over_max
            or floor })
        return true
    end
    -- Our search cannot tell the item's versions apart, so point to the game's own tab.
    if row ~= nil and row.state == "blocked" and row.searchReason == "item_key_ambiguous"
        and not DISARMED_STATES[state] then
        bar:SetState("guided", { becauseResolver = surface.variantBarText })
        return true
    end
    -- A neutral auction house refuses this realm's task, so give the row's own reason.
    if row ~= nil and row.state == "blocked" and row.neutralHouse == true
        and not DISARMED_STATES[state] then
        bar:SetState("disarmed", {
            titleResolver = function()
                return label("AUC_CANCEL_TITLE_NOT_HERE", "Not at this house")
            end,
            becauseResolver = function()
                return ask("AHPostRowText", row.reason, row) or ""
            end,
        })
        return true
    end
    if state == "budget_spent" or state == "blocked" then
        bar:SetState("disarmed", { becauseResolver = STATE_TEXT[state] })
        return true
    end
    -- The rows still show in these states, and the bar says why nothing arms.
    if state == "ah_closed" then
        bar:SetState("disarmed", { titleResolver = TEXT.closedTitle,
            becauseResolver = STATE_TEXT.ah_closed })
        return true
    end
    if DISARMED_STATES[state] then
        -- Posting is switched off for this release: nothing was tried, so the title is not "Not
        -- done".
        local paused = state == "adapter_disabled" and surface.postingOff == "paused"
        bar:SetState("disarmed", { becauseResolver = STATE_TEXT[state],
            titleResolver = paused and ROW_BADGE.paused[2] or nil })
        return true
    end
    if primary == nil and row ~= nil and row.state == "deferred"
        and row.reason == "needs_price" then
        local offered = row.fixedCopper == nil and type(row.suggest) == "table"
        local because = offered and STATE_TEXT.needs_price or STATE_TEXT.needs_price_typed
        if offered and type(row.asks) == "table" then because = STATE_TEXT.asks end
        bar:SetState("guided", { becauseResolver = because })
        return true
    end
    -- Priced under the min price by the min buyout we hold, which offers no price to take.
    if primary == nil and row ~= nil and row.state == "deferred" and type(row.held) == "table" then
        if tonumber(row.held.vendorCopper) ~= nil then
            bar:SetState("disarmed", { titleResolver = ROW_BADGE[TEXT.vendorKey(row)][2],
                becauseResolver = STATE_TEXT.vendor_more })
            return true
        end
        bar:SetState("guided", { becauseResolver = STATE_TEXT.needs_price_typed })
        return true
    end
    if primary == nil and row ~= nil and row.state == "deferred" and row.reason == "throttled" then
        bar:SetState("pending", { becauseResolver = surface.stillListingText })
        return true
    end
    -- Ready from a price quote, but its live check cannot run yet.
    if primary == nil and row ~= nil and row.quoted and row.waits ~= nil then
        bar:SetState("disarmed", { becauseResolver = function()
            return ask("AHPostDeferText", row.waits) or ""
        end })
        return true
    end
    -- A focused row that waits: its own sentence, never "nothing selected" under its
    -- highlight, on Retail and WoW Forever beside rows that are Ready too, since the page has
    -- read one as the house opened. A wait on the game (its auctions, the item's data or a quest's
    -- lines not read yet) in the info register; any other wait in the quiet one.
    if primary == nil and row ~= nil and row.state == "deferred" and (state == "choose"
        or (state == "ready" and ask("AHPostRetailOrForever") == true)) then
        local onGame = row.reason == "owned_unread" or row.reason == "item_data_pending"
            or row.reason == "need_unread"
        local sentence = rowStateText(row, true)
        bar:SetState(onGame and "pending" or "disarmed",
            { becauseResolver = function() return sentence end })
        return true
    end
    bar:SetState(primary ~= nil and "ready" or "idle")
    return true
end

-- Settles the press once the lane stops watching for its outcome. Silence stays "unknown".
-- `confirm_time_unverified` means the owned list shows the listing, so the player reads it as
-- listed.
local function settlePost()
    local watch = postWatch
    if watch == nil then return false end
    if not inFlight(watch.press) then
        postWatch = nil
        return false
    end
    local state = ask("AHPostQueueState")
    if type(state) == "table" and state.observing == true then return false end
    if surface.followsRun(watch) then return false end
    local outcome = ask("AHPostOutcome")
    if type(outcome) ~= "table" or outcome.taskUid ~= watch.taskUid then return false end
    postWatch = nil
    local press = watch.press
    local bar = barOf(press)
    if outcome.outcome == "confirmed" or outcome.basis == "confirm_time_unverified" then
        call(press, "Settle", "confirmed")
        if bar ~= nil then
            bar:SetState("done", { becauseResolver = surface.settledText(outcome) })
        end
    elseif outcome.outcome == "failed" and outcome.reasonCode == "refused_by_client" then
        -- The game refused the call for this addon, so the guided row takes over. A late answer can
        -- still name the post as listed (`followLate`).
        call(press, "Settle", "failed", outcome.reasonCode)
        surface.lateFailed = { taskUid = watch.taskUid, press = press }
    elseif outcome.outcome == "failed" then
        call(press, "Settle", "failed", outcome.reasonCode or "client_error")
        if bar ~= nil then
            bar:SetState("disarmed", { becauseResolver = postOutcomeSentence("failed", outcome),
                failed = true })
        end
        surface.lateFailed = { taskUid = watch.taskUid, press = press }
    else
        call(press, "Settle", "unknown", "no_outcome_observed")
        if bar ~= nil then
            bar:SetState("unknown", { becauseResolver = postOutcomeSentence("unknown") })
        end
    end
    return true
end

-- Whether the client is still listing this press's post as several auctions (Retail and WoW
-- Forever).
function surface.followsRun(ctx)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    return uid ~= nil and ask("AHPostFollowsRun", uid) == true
end

-- The press can give up while the lane still watches. Once the lane is done, a listing or a refusal
-- it saw clears the "unknown"; silence keeps it.
local RECONCILE_TRIES = 3

local function reconcilePost()
    surface.releaseUnknowns()
    local pending = reconcile
    if pending == nil then return false end
    local state = ask("AHPostQueueState")
    if type(state) == "table" and state.observing == true then
        pending.tries = (pending.tries or 0) + 1
        if pending.tries > RECONCILE_TRIES then
            reconcile = nil
            return false
        end
        local timer = _G.C_Timer
        if type(timer) == "table" and type(timer.After) == "function" then
            pcall(timer.After, 1, scheduleRefresh)
        end
        return false
    end
    reconcile = nil
    local outcome = ask("AHPostOutcome")
    if type(outcome) ~= "table" or outcome.taskUid ~= pending.taskUid then return false end
    local bar = barOf(pending.press)
    local clear = type(UI.ClearUnknownLatch) == "function" and UI.ClearUnknownLatch or nil
    if outcome.outcome == "confirmed" or outcome.basis == "confirm_time_unverified" then
        if clear ~= nil then pcall(clear, pending.taskUid) end
        surface.notePosted(pending.taskUid, pending.press)
        if bar ~= nil then
            bar:SetState("done", { becauseResolver = surface.settledText(outcome) })
        end
        -- The press had already settled without the sound.
        if type(UI.Sound) == "function" then UI.Sound("coin") end
        advanceFrom = pending.taskUid
        surface.noteHandOn(surface.viewOfPress(pending.press), false)
        scheduleRefresh()
    elseif outcome.outcome == "failed" then
        if clear ~= nil then pcall(clear, pending.taskUid) end
        if bar ~= nil then
            bar:SetState("disarmed", { becauseResolver = postOutcomeSentence("failed", outcome),
                failed = true })
        end
        surface.lateFailed = { taskUid = pending.taskUid, press = pending.press }
        surface.offerSingle(pending.taskUid)
    elseif bar ~= nil then
        bar:SetState("unknown", { becauseResolver = postOutcomeSentence("unknown") })
    end
    return true
end

-- ── An unconfirmed post frees itself (Retail and WoW Forever) ───────────────
--
-- A post the game never confirmed holds its item, so nothing posts twice; no timer frees it. A bag
-- row is freed when a later complete read of the player's auctions shows that post, or when the
-- house closes; a press of several by any complete read since it was stopped, which says how many
-- went up. A task-list row waits for Price all items: a bag read cannot tell whether its post
-- counted.

-- A complete read of this visit with nothing newer on its way.
function surface.wholeRead(snapshot)
    return type(snapshot) == "table" and snapshot.current == true
        and type(snapshot.rows) == "table" and not snapshot.truncated
        and not snapshot.incomplete and not snapshot.pending
end

function surface.listedUnits(snapshot, record)
    local units = 0
    for _, owned in ipairs(snapshot.rows) do
        if owned.saleStatus ~= 1 and tonumber(owned.unitCopper) == record.unit
            and ask("AHPostListsVersion", record.version, owned) == true then
            units = units + (tonumber(owned.count) or 0)
        end
    end
    return units
end

-- Keeps what the post was as it went out, and the auctions read before it: its release is judged
-- against these.
function surface.notePostSent(uid, ctx)
    if ask("AHPostRetailOrForever") ~= true then return end
    local snapshot = ask("AHOwnedSnapshot")
    local row = ask("AHPostRow", uid)
    local opts = type(ctx) == "table" and type(ctx.opts) == "table" and ctx.opts or {}
    local quantity, unit = nil, tonumber(opts.unitCopper)
    if type(row) == "table" then
        quantity = tonumber((pressPost(row)))
        local diff = row.diff
        if opts.acceptDiff == true and type(diff) == "table" and diff.kind == "price_moved"
            and tonumber(diff.now) ~= nil then
            unit = tonumber(diff.now)
        end
    end
    surface.sentRead = { taskUid = uid, snapshot = surface.wholeRead(snapshot) and snapshot or nil,
        bagRow = type(row) == "table" and row.source == "local",
        version = ask("AHPostVersionOf", uid), quantity = quantity, unit = unit }
end

function surface.noteUnknown(uid)
    if uid == nil or ask("AHPostRetailOrForever") ~= true then return end
    local sent = surface.sentRead
    if type(sent) ~= "table" or sent.taskUid ~= uid or not sent.bagRow then return end
    local held = surface.unknowns or {}
    if held[uid] == nil and type(sent.version) == "table" and sent.quantity ~= nil
        and sent.quantity > 0 and sent.unit ~= nil then
        held[uid] = { version = sent.version, quantity = sent.quantity, unit = sent.unit,
            from = sent.snapshot }
        -- A press of several is stopped by now (AHPost.lua steps.stopRun): whatever the first whole read
        -- from here on lists of it is all that went up.
        local outcome, read = ask("AHPostOutcome"), ask("AHOwnedSnapshot")
        if type(outcome) == "table" and outcome.taskUid == uid and outcome.asked ~= nil then
            held[uid].run = type(read) == "table" and read.serial or 0
        end
    end
    surface.unknowns = held
end

function surface.releaseUnknowns()
    local held = surface.unknowns
    if held == nil or ask("AHPostRetailOrForever") ~= true
        or type(UI.IsUnknownLatched) ~= "function" then
        return false
    end
    local snapshot = ask("AHOwnedSnapshot")
    if not surface.wholeRead(snapshot) then snapshot = nil end
    local released = false
    for uid, record in pairs(held) do
        local seen = not UI.IsUnknownLatched(uid)
        -- The read before the post is the baseline, else the first complete one after it. A later
        -- read must list the post's units beyond that.
        if not seen and snapshot ~= nil then
            local from = record.from
            if record.baseline == nil and from ~= nil then
                record.baseline = surface.listedUnits(from, record)
                record.serial = from.serial
            end
            local units = surface.listedUnits(snapshot, record)
            if record.run ~= nil then
                seen = snapshot.serial ~= record.run
            elseif record.baseline == nil then
                record.baseline, record.serial = units, snapshot.serial
            elseif snapshot.serial ~= record.serial
                and units >= record.baseline + record.quantity then
                seen = true
            end
        end
        if seen then
            held[uid] = nil
            if UI.IsUnknownLatched(uid) then
                pcall(UI.ClearUnknownLatch, uid)
                released = true
                if record.run ~= nil then surface.endRun(uid) else surface.endSeen(uid) end
            end
        end
    end
    if next(held) == nil then surface.unknowns = nil end
    return released
end

function surface.endSeen(uid)
    local ended = lastSettle
    if ended == nil or ended.taskUid ~= uid or ended.result ~= "unknown" then return end
    ended.result = "seen"
    local bar = barOf(ended.press)
    if bar ~= nil then
        bar:SetState("done", { becauseResolver = postOutcomeSentence("confirmed") })
    end
end

-- A press of several whose end the read has now told: the row is the player's again, over what of it the bags
-- still hold.
function surface.endRun(uid)
    spent[uid] = nil
    if lastSettle ~= nil and lastSettle.taskUid == uid then lastSettle = nil end
    if uid == selected then repriceFocused(uid) end
end

-- Closing the house frees every bag row held in this visit.
function surface.releaseVisit(opening)
    local held = surface.unknowns
    surface.unknowns, surface.sentRead = nil, nil
    if opening or ask("AHPostRetailOrForever") ~= true
        or type(UI.ClearUnknownLatch) ~= "function" then
        return
    end
    for uid in pairs(held or {}) do pcall(UI.ClearUnknownLatch, uid) end
end

-- A focused search box would keep taking the movement keys.
function surface.releaseSearchFocus()
    for _, view in ipairs(views) do
        local box = type(view.queuePane) == "table" and view.queuePane.filterBox or nil
        if box ~= nil and call(box, "HasFocus") == true then call(box, "ClearFocus") end
    end
end

-- At the close a post press still waiting on the game settles on what the lane concluded
-- (Retail and WoW Forever): a post it closed refused or listed ends so (settlePost), and one
-- still unanswered ends unknown, since no visit is left to observe it in and no press of this
-- visit stands into the next.
function surface.settleInFlight()
    if ask("AHPostRetailOrForever") ~= true then return end
    settlePost()
    for _, view in ipairs(views) do
        local bar = view.bar
        for _, press in ipairs(type(bar) == "table" and { bar.post, bar.accept } or {}) do
            if inFlight(press) then call(press, "Settle", "unknown", "no_outcome_observed") end
        end
    end
    postWatch, reconcile = nil, nil
end

function surface.unknownHeld(row, phase)
    if ask("AHPostRetailOrForever") ~= true or type(UI.IsUnknownLatched) ~= "function" then
        return false
    end
    if phase == "review" then
        return row ~= nil and row.source == "local" and UI.IsUnknownLatched(row.taskUid)
    end
    if phase == "done" then
        return lastSettle ~= nil and lastSettle.result == "unknown"
            and UI.IsUnknownLatched(lastSettle.taskUid) and surface.unknowns ~= nil
            and surface.unknowns[lastSettle.taskUid] ~= nil
    end
    return false
end

-- The client's late answer can name a post that was first settled as failed; the bar then says it
-- was listed.
function surface.followLate()
    local late = surface.lateFailed
    if late == nil then return end
    if selected ~= late.taskUid then
        surface.lateFailed = nil
        return
    end
    local outcome = ask("AHPostOutcome")
    if type(outcome) ~= "table" or outcome.taskUid ~= late.taskUid then return end
    if outcome.outcome ~= "confirmed" and outcome.basis ~= "confirm_time_unverified" then
        return
    end
    surface.lateFailed = nil
    surface.notePosted(late.taskUid, late.press)
    -- The guided row may have replaced the press, so every bar on the row says it.
    local bars = { late.press ~= nil and barOf(late.press) or nil }
    if bars[1] == nil then
        for _, view in ipairs(views) do
            if type(view.bar) == "table" then bars[#bars + 1] = view.bar end
        end
    end
    for _, bar in ipairs(bars) do
        bar:SetState("done", { becauseResolver = surface.settledText(outcome) })
    end
end

-- On Retail and WoW Forever the same sentence the bar keeps beside the next press.
function surface.settledText(outcome)
    local rec = surface.lastPosted
    if ask("AHPostRetailOrForever") == true and type(rec) == "table"
        and rec.taskUid == outcome.taskUid then
        return surface.lastPostedText
    end
    return postOutcomeSentence("confirmed", outcome)
end

-- The way back from the posting rules in the auction house's pane. It is no slot of the bar,
-- because a slot's width would cut a long translation.
function surface.rulesBack(view)
    local bar = view.bar
    if bar.rulesBack == nil then
        bar.rulesBack = UI.Button(view.queuePane or bar, {
            kind = "secondary", fit = true, minWidth = 120,
            key = "AUC_RULES_CLOSE", fallback = "Back to your items",
            onClick = function()
                -- "Price all items" may appear under the second click of a double-click.
                surface.noteHandOn(view, true)
                BBB:AuctioningToggleRules(false)
            end,
        }) or false
        call(bar.rulesBack, "Hide")
    end
    return bar.rulesBack or nil
end

-- The room under the open rules for the way back; 0 elsewhere.
function surface.rulesFoot(view)
    if not (rulesOpen and surface.inPane(view)) then return 0 end
    local width = widthOf(view.queuePane)
    return UI.ActionBarRowHeight(width > 0 and width or nil) + themeSpace("sm", 4)
end

-- Only once the bar has folded, or this button would move when a press in flight settles.
function surface.paintRulesBack(view)
    local shown = rulesOpen and surface.inPane(view) and type(view.bar) == "table"
        and call(view.bar, "IsEmptyFolded") == true
    local back = shown and surface.rulesBack(view) or (type(view.bar) == "table"
        and view.bar.rulesBack)
    if not back then return end
    if not shown then
        call(back, "Hide")
        return
    end
    call(back, "Refresh")
    local width = widthOf(view.queuePane)
    if width <= 0 then width = nil end
    call(back, "SetHeight", UI.ActionBarRowHeight(width))
    back:FitWidth()
    call(back, "ClearAllPoints")
    call(back, "SetPoint", "BOTTOMRIGHT", view.queuePane, "BOTTOMRIGHT",
        -(tonumber(UI.ActionBarInset(width)) or 0), 0)
    call(back, "Show")
end

-- The head's one slot, for the price check or the sweep's pause. It is as wide as the wider of
-- them, so the counts beside it never move. While the price check cannot run it stands greyed, and
-- its hover says why.
function surface.headPress(view, press, shown, ready, why)
    local pane = view.queuePane
    local toggle = type(pane) == "table" and pane.rulesToggle or nil
    local slot = type(pane) == "table" and pane.headSlot or nil
    if toggle == nil or slot == nil then return false end
    if not shown then
        call(slot, "Hide")
        return false
    end
    local height = tonumber(call(toggle, "GetHeight")) or surface.pressHeight(pane._kind)
    local width = 0
    for _, each in pairs({ pane.priceAll, pane.headPause }) do
        call(each, "Refresh")
        local fit = tonumber(call(each, "FitWidth")) or 0
        if each._headWidth ~= fit or each._headHeight ~= height then
            each._headWidth, each._headHeight = fit, height
            call(each, "SetSize", fit, height)
        end
        if fit > width then width = fit end
        if each ~= press then call(each, "Hide") end
    end
    if slot._width ~= width or slot._height ~= height then
        slot._width, slot._height = width, height
        call(slot, "SetSize", width > 0 and width or 1, height)
    end
    call(slot, rulesOpen and "Hide" or "Show")
    if press == pane.priceAll then
        if ready == true then
            call(press, "SetReason", nil)
        else
            local reason = why or surface.headReason("building")
            call(press, "SetReason", reason[1], reason[2])
        end
    end
    if press ~= nil and not rulesOpen then call(press, "Show") end
    return true
end

-- Why Price all items is greyed: a reason key and its words.
surface.HEAD_WAIT = {
    building = { "AUC_STATE_BUILDING", "pricing the queue." },
    throttled = { "AUC_STATE_THROTTLED", "The auction house is throttling. Waiting for a turn." },
    waiting_coordinator = { "AUC_STATE_PLAYER_RESULTS", "waiting: you or another addon is searching." },
    sweep_in_flight = { "AUC_STATE_SWEEP_RUNNING",
        "A market scan is running; posting waits until it finishes." },
}

function surface.headReason(state, stopped, row)
    if stopped then
        return { "AH_POST_ROW_REVALIDATION_DIFF",
            "something changed; check the difference before posting" }
    end
    -- When our own read holds the gate, name that and not the house.
    if state == "throttled" then
        if surface.scanHoldsGate() then return surface.HEAD_WAIT.sweep_in_flight end
        local queue = ask("AHPostQueueState")
        if (row ~= nil and row.pricing) or (type(queue) == "table" and queue.building == true) then
            return surface.HEAD_WAIT.building
        end
    end
    return surface.HEAD_WAIT[state] or surface.HEAD_WAIT.building
end

-- The only wait is the read of a row the page picked by itself, which a price check may interrupt.
function surface.ownReadOnly(state)
    if surface.ownPick == nil or (state ~= "building" and state ~= "throttled") then return false end
    local queue, row = ask("AHPostQueueState"), ask("AHPostRow", surface.ownPick)
    return type(queue) == "table" and queue.building ~= true and tonumber(queue.pricing) == 1
        and type(row) == "table" and row.pricing == true
end

local function paintPresses(bar, state, row, primary)
    -- Not while the queue is being priced: a new build throws away the readings taken so far and
    -- spends the visit's searches on them again.
    local buildable = not ROWLESS_STATES[state] and not DISARMED_STATES[state]
        and (not WAIT_STATES[state] or surface.ownReadOnly(state)) and not rulesOpen
    -- The client's second press is a live call, so it is offered only where presses may arm.
    local awaiting = row ~= nil and row.reason == "awaiting_client_confirmation"
        and not DISARMED_STATES[state]
    local secondary, tertiary = nil, nil
    -- While a difference stands, only its own presses are offered.
    local stopped = row ~= nil and type(row.diff) == "table"
    local view = bar._view
    local pane = type(view) == "table" and view.queuePane or nil
    local head = pane ~= nil and pane.headSlot ~= nil and view.mode ~= "compact"
    -- In the dock's column on Retail and WoW Forever, Post's place stays empty when nothing is
    -- armed.
    call(bar, "HoldPrimaryPlace", type(view) == "table" and view.mode == "compact"
        and ask("AHPostRetailOrForever") == true)
    local pause = state == "sweep_in_flight" and not rulesOpen
        and UI.SweepHold.offer(head and pane.headPause or bar.pause) or nil
    local offered = nil
    if head then
        -- The price check and the pause go to the list's head, so a click aimed at Post never lands
        -- on them.
        if awaiting then secondary = bar.clientConfirm end
        offered = (not awaiting and pause) or pane.priceAll
    elseif awaiting then
        secondary = bar.clientConfirm
        if buildable and not stopped then tertiary = bar.rebuild end
    elseif pause ~= nil then
        secondary = pause
    elseif buildable then
        if primary == nil then
            secondary = bar.build
        elseif not stopped then
            tertiary = bar.rebuild
        end
    end
    if pane ~= nil then
        local shown = head and not ROWLESS_STATES[state] and not DISARMED_STATES[state]
        surface.headPress(view, offered, shown, buildable and not stopped,
            shown and surface.headReason(state, stopped, row) or nil)
    end
    -- This press completes a post, so it never leaves the first row.
    if bar:Secondary() ~= secondary then
        bar:SetSecondary(secondary, { mayDrop = secondary ~= bar.clientConfirm })
    end
    local current = bar:Tertiaries()
    if (current[1] ~= tertiary) or (#current > 1) then
        bar:SetTertiary(tertiary ~= nil and { tertiary } or nil)
    end
    if secondary == bar.build then call(bar.build, "Refresh") end
    if tertiary == bar.rebuild then call(bar.rebuild, "Refresh") end
    if secondary == bar.clientConfirm then
        -- Greyed where it stands while it is not known what has to stay in the bags.
        call(bar.clientConfirm, "SetReason", row.needUnread and "UI_CONFIRM_NOT_READY" or nil, UI.NotReadyText())
        call(bar.clientConfirm, "Refresh")
    end
end

local function paintBar(view, state)
    local bar = view.bar
    if type(bar) ~= "table" then return false end
    settlePost()
    reconcilePost()
    surface.followLate()
    surface.followGuided()
    local uid = selected
    local row = nil
    if uid ~= nil and not ROWLESS_STATES[state] then
        row = ask("AHPostRow", uid)
        if type(row) ~= "table" then row = nil end
    end
    if row ~= nil and row.quoted and row.waits == "scan_running" then surface.oweReread(uid) end

    -- In the dock a message goes above the presses, so they never move.
    call(bar, "SetStateOnTop", view.mode == "compact")
    -- Every press but the primary stands down, unless it is waiting on the game.
    local primary = pickPrimary(bar, row, state)
    for _, press in ipairs({ bar.post, bar.accept }) do
        if press ~= nil and press ~= primary and not inFlight(press)
            and call(press, "Phase") ~= "idle" then
            call(press, "Disarm")
        end
        if press ~= nil and press ~= primary then call(press, "Hide") end
    end
    if bar.accept ~= nil then
        local words, key = nil, nil
        if primary == bar.accept and row ~= nil and type(row.diff) == "table" then
            if row.diff.kind == "price_moved" then
                key = "price"
                words = function() return UI.ConfirmCaption("POST_NEW_PRICE") end
            elseif row.diff.kind == "low_price" then
                key = "low"
                words = TEXT.acceptLow
            else
                local count = math.floor(tonumber((pressPost(row))) or 0)
                if count > 0 then
                    key = "count:" .. count
                    words = function() return TEXT.acceptCount(count) end
                end
            end
        end
        if bar._acceptWordsKey ~= key then
            bar._acceptWordsKey = key
            call(bar.accept, "SetCaptionWords", words)
        end
    end
    if bar:Primary() ~= primary then bar:SetPrimary(primary) end
    paintPresses(bar, state, row, primary)

    local name, asOf = nil, nil
    if row ~= nil then
        -- Kept for `notePosted`: the row may be gone once its post is confirmed.
        local seen = surface.lastContext
        if seen == nil or seen.taskUid ~= uid or seen.itemId ~= row.itemId then
            surface.lastContext = { taskUid = uid, itemId = row.itemId }
        end
        name, asOf = BBB:AuctioningSource(uid)
        -- For a held post, these are the figures its press hands back.
        local quantity, unit, total, held = pressPost(row)
        if held ~= nil then
            shownHeld = { taskUid = uid, quantity = held.quantity,
                unitCopper = held.unitCopper }
        elseif shownHeld ~= nil and shownHeld.taskUid == uid then
            shownHeld = nil
        end
        -- In the dock a task-list row's unit price is on the detail line.
        local barUnit = unit
        if view.mode == "compact" and not surface.editableRow(row) then barUnit = nil end
        local net = surface.youGet(view, row, quantity, unit, total)
        -- One unit's price is its total: the bar says the amount once (Retail and WoW
        -- Forever), unless it says what the player gets.
        if net == nil and tonumber(quantity) == 1 and ask("AHPostRetailOrForever") == true then
            barUnit = nil
        end
        local versionName = surface.versionName(row)
        local contextKey = table.concat({ tostring(uid), tostring(row.itemId),
            tostring(quantity), tostring(barUnit), tostring(total), tostring(versionName),
            tostring(net) }, "\1")
        if view.contextKey ~= contextKey then
            view.contextKey = contextKey
            clearBarContext(bar)
            -- A refused row has no quantity: say nothing rather than "×0".
            local count = tonumber(quantity) or 0
            bar:SetContext({
                item = row.itemId,
                itemName = versionName, itemLink = versionName and row.link or nil,
                itemTail = versionName and row.versionTail or nil,
                itemQuality = versionName and surface.itemQuality(row.itemId) or nil,
                qtyResolver = count >= 1 and function() return quantityText(count, 1) end
                    or nil,
                unit = barUnit,
                total = net or total,
                totalWord = net ~= nil and TEXT.youGet or nil,
            })
        end
    elseif view.contextKey ~= nil then
        view.contextKey = nil
        clearBarContext(bar)
    end
    -- The new context may have changed how the bar writes money, and the pane follows it.
    surface.fitMoney(view)
    paintDetail(view, row, name, asOf)

    -- Armed against the age of the reading the bar shows, not the moment of arming.
    local armedPress, armedKey = nil, nil
    view.shownKey = nil
    -- On Retail and WoW Forever nothing arms while the row's own search is about to replace the
    -- reading, unless the price was typed.
    local replaced = row ~= nil and row.pricing and ask("AHPostRetailOrForever") == true
        and not surface.typedRow(row)
    if primary ~= nil and not inFlight(primary) and row ~= nil and not spent[row.taskUid]
        and not replaced and not surface.gateShut(row) and not surface.lockHeld(row)
        and not surface.draftHeld(row, primary) then
        local readAt = surface.crossedAt(row, noteReading(uid, row, name, asOf))
        local key = type(reading) == "table" and reading.key or nil
        view.shownKey = key
        -- A typed price depends on no reading, so its press has no age; the click reads its inputs
        -- again.
        local typed = row.source == "local" and type(row.live) == "table"
            and row.live.basis == "fixed" and ask("AHPostRetailOrForever") == true
        if typed then readAt = nil end
        local quantity, unit = pressPost(row)
        local acceptDiff = primary == bar.accept
        local shownAt = surface.settleFor(view, primary, key)
        local figures = surface.figuresKey(uid, row, quantity, unit, acceptDiff)
        if needsArm(primary, uid, readAt, unit, acceptDiff, row.termsKey, shownAt,
            row.shapeKey, figures) then
            -- The quantity goes along, so a press that would list another count than the bar showed
            -- posts nothing.
            local opts = { unitCopper = unit, termsKey = row.termsKey, shapeKey = row.shapeKey,
                figures = figures, quantity = tonumber(quantity) }
            if acceptDiff then opts.acceptDiff = true end
            -- Set before arming, so the press is not drawn ready for a moment while the gate is
            -- shut.
            if ask("AHPostRetailOrForever") == true and ask("AHPostGateOpen") == false then
                call(primary, "SetNotReady", true)
            end
            pcall(primary.SetContext, primary, { taskUid = uid, asOf = readAt, opts = opts,
                shownAt = shownAt, freshnessFromRevalidate = typed or nil,
                picked = (surface.picked ~= nil and surface.picked == uid) or nil,
                unasked = surface.unasked })
        end
        if call(primary, "Phase") == "armed" then
            armedPress, armedKey = primary, key
            surface.staleTick(readAt)
        end
        -- A guided row writes its instruction in `Refresh`. A confirm button writes its own
        -- caption, so it is not refreshed here.
        if call(primary, "Mechanism") == "player-executes" then call(primary, "Refresh") end
    end
    surface.holdPress(bar, row, primary)
    view.armedPress, view.armedKey = armedPress, armedKey
    -- After the held post was read above, so another held post counts as a new press.
    surface.settleEdge(view, bar, primary)

    -- The difference goes first, since the message above it takes its title from it.
    local primaryPhase = primary ~= nil and call(primary, "Phase") or nil
    if row ~= nil and type(row.diff) == "table" and primary == bar.accept
        and primaryPhase ~= "review" then
        local diff = diffFor(row.diff)
        local shown = bar.diffPanel ~= nil and bar.diffPanel:Diff() or nil
        local same = type(shown) == "table" and shown.reason == diff.reason
            and type(shown.fields) == "table" and type(diff.fields) == "table"
            and shown.fields[1] ~= nil and diff.fields[1] ~= nil
            and shown.fields[1].was == diff.fields[1].was
            and shown.fields[1].now == diff.fields[1].now
        if not same then bar:ShowDiff(diff) end
    elseif primaryPhase ~= "review" and bar.diffPanel ~= nil
        and bar.diffPanel:Diff() ~= nil then
        bar:ClearDiff()
        scrubDiff(bar)
    end
    if state ~= "sweep_in_flight" then surface.sweepWatch.shown = nil end
    sectionLine(bar, state, row)
    surface.paintTryNote(view, primary)
    return true
end

-- Holds back the page's own pick: its read would take the one search slot from a running search,
-- and it must not move the focus while the player types.
function surface.pickWaits()
    if #surface.typingBoxes() > 0 then return true end
    for _, view in ipairs(views) do
        local box = type(view.queuePane) == "table" and view.queuePane.filterBox or nil
        if box ~= nil and call(box, "HasFocus") == true then return true end
    end
    local post, search = ask("AHPostQueueState"), ask("AHSearchState")
    local check, list = ask("AHCancelScanState"), ask("ShoppingRunState")
    return (type(post) == "table" and post.building == true)
        or (type(search) == "table" and search.active == true)
        or (type(check) == "table" and (check.running == true or check.pending == true))
        or (type(list) == "table" and list.running == true)
end

-- The first row in the list's order that reads Ready, or whose good came back from the auction
-- house whatever is known of its price yet (the pick looks it up), and the page may pick
-- (surface.neverPicks), or `keep`, the row it stands on, while that is still one; never `except`.
function surface.firstToPick(keep, except)
    local first = nil
    for _, model in ipairs(queueProvider.rows) do
        if (model.state == "ready" or model.returnedAt ~= nil) and not model.pricing
            and model.taskUid ~= except then
            if model.taskUid == keep and not surface.runPasses(model) then return keep end
            if first == nil and not surface.neverPicks(model) then first = model.taskUid end
        end
    end
    return first
end

-- On Retail and WoW Forever the page picks a row itself (surface.firstToPick), when the visit opens
-- and when a price check ends. It is not the player's pick: Post must stand before it acts, and no
-- read is held back for it. After the first paint it scrolls nothing and waits where it would fold
-- My auctions, since the player may be pointing at a row. The player's own pick or search ends it.
-- Answers whether a row was picked.
function surface.pickFirst()
    local checked = surface.buildPick
    if not (checked or surface.openPick) then return false end
    local state = ask("AHPostQueueState")
    if type(state) ~= "table" or state.building == true or (tonumber(state.pricing) or 0) > 0 then
        return false
    end
    surface.buildPick = nil
    local late = not checked and surface.openPainted == true
    if state.visit == true then surface.openPainted = true end
    if (selected ~= nil and selected ~= surface.ownPick) or not visitOpen or rulesOpen
        or state.visit ~= true or ask("AHPostRetailOrForever") ~= true
        or DISARMED_STATES[BBB:AuctioningState()] or surface.pickWaits() then
        return false
    end
    if late and surface.anyPickFolds() then return false end
    local first = surface.firstToPick(selected)
    if first == nil then return false end
    surface.letRunGo()
    surface.openPick = nil
    surface.setOwnPick(first, true)
    moveFocus(first, true)
    if not late then
        for _, view in ipairs(views) do view.reveal = first end
    end
    return true
end

-- Once a visit, or a house that answers nothing would be asked for every row in the list.
function surface.pickUnread(model)
    if model.unread ~= true or surface.unreadPick ~= nil then return false end
    surface.unreadPick = true
    return true
end

-- Moves on from a row the page picked when its own read shows it cannot post, or that vendors pay
-- more. Stays where letting go would unfold My auctions over the list.
function surface.passOwnPick()
    local uid = surface.ownPick
    if uid == nil or uid ~= selected or not visitOpen or rulesOpen or pressInFlight() then
        return false
    end
    local rows, at = queueProvider.allRows or {}, nil
    for index, model in ipairs(rows) do
        if model.taskUid == uid then
            at = index
            break
        end
    end
    if at == nil or surface.pickWaits() or not (surface.runPasses(rows[at])
        or (surface.ownFirst and surface.pickUnread(rows[at]))) then
        return false
    end
    if surface.ownFirst then
        local first = surface.firstToPick(nil, uid)
        if first == nil and surface.anyPickFolds() then return false end
        surface.openPick = first == nil or nil
        surface.setOwnPick(first, first ~= nil or nil)
        moveFocus(first, true)
        return true
    end
    local nextUid, index = surface.nextInRun(rows, at + 1, uid)
    surface.runOver = nextUid == nil or nil
    surface.setOwnPick(nextUid)
    moveFocus(nextUid, true, nextUid ~= nil and surface.readingAged(rows[index]))
    for _, view in ipairs(views) do view.reveal = nextUid end
    return true
end

-- Scrolls by the least that shows the row.
function surface.revealRow(list, uid)
    local index = nil
    for i, model in ipairs(queueProvider.rows) do
        if model.taskUid == uid then index = i break end
    end
    local ok, first, last = pcall(list.VisibleRange, list)
    if index == nil or not ok or first == nil or last == nil then return false end
    local whole = tonumber(call(list, "VisibleRows"))
    if whole ~= nil and whole >= 1 then last = first + whole - 1 end
    if index < first then
        list:ScrollTo(index)
    elseif index > last then
        list:ScrollTo(index - (last - first))
    else
        return false
    end
    return true
end

local function mirrorSelection(view)
    local list = view.queuePane and view.queuePane.list or nil
    if type(list) ~= "table" or type(list.SetSelection) ~= "function" then return end
    local ids = list:Selection()
    if ids[1] ~= selected or #ids > (selected ~= nil and 1 or 0) then
        list:SetSelection(selected ~= nil and { selected } or {})
    end
    -- On Retail and WoW Forever a row the player clicked is scrolled only when it is fully out of
    -- view, so a second click lands on it again.
    local picked = view.keepPick and selected ~= nil and ask("AHPostRetailOrForever") == true
    if (view.mirror or picked) and selected ~= nil then
        local index = nil
        for i, model in ipairs(queueProvider.rows) do
            if model.taskUid == selected then index = i break end
        end
        -- `VisibleRange` counts a row that is only partly in view, so use the whole rows.
        local first, last = list:VisibleRange()
        local whole = tonumber(call(list, "VisibleRows"))
        if view.mirror and first ~= nil and whole ~= nil and whole >= 1 then
            last = first + whole - 1
        end
        if index ~= nil and (first == nil or index < first or index > last) then
            list:ScrollToId(selected)
        end
    end
    view.mirror, view.keepPick = false, nil
    local reveal = view.reveal
    view.reveal = nil
    if reveal ~= nil and reveal == selected then surface.revealRow(list, reveal) end
    -- Where the advance after a post starts. Not updated while a post is in flight, because a bag
    -- event can move the row first.
    if selected ~= nil and advanceFrom == nil and not pressInFlight() then
        for index, model in ipairs(queueProvider.allRows or {}) do
            if model.taskUid == selected then
                surface.seat = { taskUid = selected, index = index,
                    have = tonumber(model.bagShare) }
                break
            end
        end
    end
end

-- The first paint of a visit can come before prices or a width are there, so what it decided about
-- the columns is decided again at the next one.
function surface.paneRefit(view, painted)
    local unlaid = view.paneUnlaid
    if not (unlaid or (painted and surface.paneOpening)) or not surface.inPane(view)
        or listShape(view) ~= "wide" then
        return false
    end
    local list = view.queuePane and view.queuePane.list
    if (tonumber(call(list, "LaidWidth")) or widthOf(list)) <= 0 then return false end
    if unlaid then call(list, "SetProvider", surface.paneQueueFor(view)) end
    surface.paneOpening = nil
    surface.paneHold = nil
    local sold = surface.sold.state
    if type(sold) == "table" and type(sold.decided) == "table" then sold.decided.pane = nil end
    return true
end

local function paintView(view)
    if not viewIsVisible(view) then
        view.dirty = true
        return false
    end
    view.dirty = false
    local pane = view.queuePane
    if type(pane) ~= "table" then return false end
    local state = BBB:AuctioningState()
    local status = queueState()
    surface.fitMoney(view)
    paintMyPane(view)
    paintQueueHead(pane, state, status, view.mode == "compact")
    local shape = listShape(view)
    if call(pane.list, "SetSubline", shape ~= "wide") == true and pane._sizeH ~= nil then
        -- The rows changed height, so fit whole rows again.
        pane:SetListSize(pane._sizeW, pane._sizeH)
    end
    call(pane.list, "SetProvider", (shape == "compact" and compactProvider)
        or (shape == "window" and surface.windowFor(view))
        or (surface.inPane(view) and surface.paneQueueFor(view)) or queueProvider)
    call(pane.list, "MarkOrder")
    view.barPaint = true
    paintBar(view, state)
    paintRules(view)
    surface.paintRulesBack(view)
    view.barPaint = nil
    relayout(view)
    surface.paneRefit(view, true)
    -- After the relayout, since the visible range depends on the list's new size.
    mirrorSelection(view)
    -- Prices from the quote may be shown only for a time, so one repaint is set for the moment the
    -- first of them ends.
    if type(UI.ArmPriceRetraction) == "function" then
        if #queueProvider.rows > 0 then
            pcall(UI.ArmPriceRetraction, view.container, retractNow, true)
        elseif type(UI.StandDownPriceRetraction) == "function" then
            pcall(UI.StandDownPriceRetraction, view.container)
        end
    end
    return true
end

-- What a visit's lists hold still was measured on rows with no price until the visit's first prices
-- land, so those lay the lists afresh.
function surface.firstPrices()
    local priced = ask("HasPrices") == true
    if priced and surface.unpriced then surface.paneHold, surface.sold.state = nil, nil end
    surface.unpriced = visitOpen and not priced or nil
end

function BBB:AuctioningRefresh()
    notePlanSequence()
    -- With nothing on screen, only mark the mounts dirty: a refill reads prices and walks the bags.
    local shown = false
    for _, view in ipairs(views) do
        if viewIsVisible(view) then shown = true else view.dirty = true end
    end
    if not shown then return #views end
    surface.firstPrices()
    if advanceFrom == nil then advanceFrom = surface.postLeft() end
    if advanceFrom ~= nil then
        local from = advanceFrom
        advanceFrom = nil
        advanceAfterPost(from)
    end
    -- A lock can take the picked row off the list; then drop the pick without a message.
    local lockMoved = surface.lockMoved or surface.pickedLocked()
    surface.lockMoved = nil
    if lockMoved and selected ~= nil and not pressInFlight()
        and type(ask("AHPostRow", selected)) ~= "table" then
        surface.ownPick = nil
        moveFocus(nil, true)
    end
    -- Set the money form first: the refill writes the rows' sentences with it.
    for _, view in ipairs(views) do
        if viewIsVisible(view) then
            surface.fitMoney(view)
            break
        end
    end
    refillMy()
    refillQueue()
    noteDisplayed()
    if surface.passOwnPick() then refillQueue() end
    if surface.pickFirst() then refillQueue() end
    for _, view in ipairs(views) do
        pcall(paintView, view)
    end
    armAgeTick()
    return #views
end

if type(BBB.OnPreferenceChanged) == "function" then
    BBB:OnPreferenceChanged(function(id)
        local sold = tostring(id):find("^tooltip%.sold") ~= nil
        -- A change in Settings lays the column out again.
        if sold then surface.sold.state = nil end
        if id == "auctioning.hidden" or id == "sell.bait" or id == "sell.bait.percent" or sold then
            scheduleRefresh()
        end
    end)
end

-- ── The registration ────────────────────────────────────────────────────────

local function viewFor(container)
    for _, view in ipairs(views) do
        if view.container == container then return view end
    end
    return nil
end

-- The mode the dock passes, else the one last laid out.
local function modeFor(container, mode)
    if mode == "compact" or mode == "wide" then return mode end
    local view = viewFor(container)
    return view ~= nil and view.mode or nil
end

-- Must add up the same parts as `relayout`.
local function compactNeed(container)
    local listFloor = themeRow("nav", 24) + themeRow("header", 22) + 2 * themeRow(nil, 20)
    local queueFloor = listFloor + 2 * (tonumber(UI.LIST_SUBLINE_HEIGHT) or 14)
    -- The bar at its tallest: the dock does not refit when it grows.
    local barHeight = UI.ActionBarMostHeight(UI.AUCTIONING_COMPACT_WIDTH, 2, 1, true)
    local view = viewFor(container)
    local bar = view ~= nil and view.bar or nil
    if type(bar) == "table" and type(bar.Height) == "function" then
        local ok, h = pcall(bar.Height, bar)
        if ok and type(h) == "number" and h > barHeight then barHeight = h end
    end
    -- Room for the detail line to wrap and for the card's padding, as the dock does not refit for
    -- those either.
    local wrapReserve = themeRow(nil, 20) + (tonumber(UI.LIST_SUBLINE_HEIGHT) or 14)
    return listFloor + themeSpace("md", 8) + queueFloor + surface.filterNeed()
        + themeSpace("sm", 4) + UI.AUCTIONING_DETAIL_HEIGHT
        + 3 * UI.AUCTIONING_EDITOR_LINE + wrapReserve
        + themeSpace("sm", 4) + barHeight
end

local WIDE_OPTIONAL_COLUMNS = { source = true, duration = true }

local entry = {
    contentWidth = function(container, mode)
        if modeFor(container, mode) == "compact" then
            return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.AUCTIONING_COMPACT_WIDTH
        end
        -- The two widest columns are left out: they drop first when room is short, so the host need
        -- not widen for them.
        return math.max(declaredListWidth(MY_COLUMNS),
            declaredListWidth(QUEUE_COLUMNS, WIDE_OPTIONAL_COLUMNS))
    end,
    contentHeight = function(container, mode)
        if modeFor(container, mode) == "compact" then return compactNeed(container) end
        local rowHeight = themeRow("nav", 24)
        return UI.AUCTIONING_MY_HEIGHT + rowHeight + themeSpace("md", 8)
            + rowHeight + UI.AUCTIONING_QUEUE_HEIGHT + UI.AUCTIONING_CONFIRM_HEIGHT
    end,
    contentMinimum = true,
    build = function(container, host)
        local view = buildView(container, host, nil)
        if view == nil then return false end
        BBB:AuctioningRefresh()
        return true
    end,
    -- The dock calls this after the build and on every refit.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "compact" and mode ~= "wide" then mode = nil end
        local shape = listShape(view)
        if view.mode ~= mode then
            view.mode = mode
            view.myListHeight = nil
            -- The legacy well's height is fixed, so the bar takes as little of it as it can.
            call(view.bar, "SetFixed", mode == "wide")
            call(view.bar, "SetSnug", mode == "wide")
            -- A dock's tab already names the section.
            if view.header ~= nil then call(view.header, mode == nil and "Show" or "Hide") end
        end
        -- Painted before the dock said its shape: the other shape has its own columns and lines.
        if listShape(view) ~= shape and viewIsVisible(view) then return paintView(view) end
        relayout(view)
        surface.paneRefit(view)
        return true
    end,
    activate = function()
        -- Asked for once here and never polled: the read would spend the visit's one query slot.
        ask("AHOwnedRead", {})
        BBB:AuctioningRefresh()
        return true
    end,
    tabKey = "UI_NAV_AUCTIONING",
    tabFallback = "Auctioning",
}

-- Registered twice, so a mount knows whether the window or a dock holds it.
local function entryFor(kind)
    local out = {}
    for key, value in pairs(entry) do out[key] = value end
    out.build = function(container, host)
        local view = buildView(container, host, kind)
        if view == nil then return false end
        BBB:AuctioningRefresh()
        return true
    end
    return out
end

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entryFor("window"))
end
if type(UI.RegisterDockSurface) == "function" then
    pcall(UI.RegisterDockSurface, SECTION_ID, entryFor("dock"))
end

-- ── The events this surface listens to ──────────────────────────────────────
--
-- Uses its own frame: registering AUCTION_HOUSE_CLOSED with AceEvent here would take it away from
-- the scanner's handler. `RegisterEvent` raises for an event the client lacks, so each has its own
-- pcall. The visit's edges and the bags are heard from load, the rest only while a visit is open
-- and a mount exists.
local LIFECYCLE_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "BAG_UPDATE_DELAYED" }
local DATA_EVENTS = {
    "AUCTION_OWNED_LIST_UPDATE", "OWNED_AUCTIONS_UPDATED",
    "GET_ITEM_INFO_RECEIVED",
    "AUCTION_ITEM_LIST_UPDATE", "ITEM_SEARCH_RESULTS_UPDATED",
    "COMMODITY_SEARCH_RESULTS_UPDATED",
    "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR",
}

local listener = nil
local dataRegistered = false
surface.GATE_EVENTS = { "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" }

-- Ends on the client's READY event, or on a check each second for a client that never sends it.
function surface.watchGate()
    if surface.gateWait == nil then return end
    local frame = listener
    if frame ~= nil and not surface.gateHeard and not surface.gateListening then
        surface.gateHeard = pcall(frame.RegisterEvent, frame,
            "AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
    end
    local after = BBB.ClientAfter
    if surface.gateTimer or type(after) ~= "function" then return end
    surface.gateTimer = true
    if not after(1, function()
        surface.gateTimer = nil
        surface.gateWake()
    end) then
        surface.gateTimer = nil
    end
end

-- Any addon's message can shut the gate, so the press is drawn not ready at once.
function surface.gateSent()
    if ask("AHPostRetailOrForever") ~= true then return end
    for _, view in ipairs(views) do
        local bar = view.bar
        local primary = type(bar) == "table" and bar:Primary() or nil
        if primary ~= nil and (primary == bar.post or primary == bar.accept)
            and not inFlight(primary) then
            call(primary, "SetNotReady", true)
        end
    end
end

-- For a caller that repaints itself.
function surface.gateRelease()
    surface.gateWait = nil
    if surface.gateHeard and listener ~= nil and not surface.gateListening then
        pcall(listener.UnregisterEvent, listener, "AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
    end
    surface.gateHeard = nil
end

function surface.watchLock(uid, code)
    surface.lockWait = { taskUid = uid, code = code }
    local frame = listener
    if frame ~= nil and not surface.lockHeard then
        surface.lockHeard = pcall(frame.RegisterEvent, frame, "ITEM_LOCK_CHANGED")
    end
end

function surface.lockRelease()
    surface.lockWait = nil
    if surface.lockHeard and listener ~= nil then
        pcall(listener.UnregisterEvent, listener, "ITEM_LOCK_CHANGED")
    end
    surface.lockHeard = nil
end

function surface.gateWake()
    if surface.gateWait ~= nil and visitOpen and ask("AHPostGateOpen") == false then
        surface.watchGate()
        return
    end
    surface.gateRelease()
    scheduleRefresh()
end

syncDataEvents = function()
    local frame = listener
    if frame == nil then return false end
    local want = visitOpen and #views > 0
    if want == dataRegistered then return want end
    local method = want and frame.RegisterEvent or frame.UnregisterEvent
    if type(method) ~= "function" then return dataRegistered end
    for _, event in ipairs(DATA_EVENTS) do
        pcall(method, frame, event)
    end
    dataRegistered = want
    -- On Retail and WoW Forever the press follows the game's gate as Blizzard's own Sell tab does.
    local gate = want and ask("AHPostRetailOrForever") == true
    if gate or surface.gateListening then
        for _, event in ipairs(surface.GATE_EVENTS) do pcall(method, frame, event) end
        surface.gateListening = gate or nil
        if not gate then surface.gateHeard = nil end
    end
    return want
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
        if event == "AUCTION_HOUSE_SHOW" then
            visitOpen = true
            surface.paneHold, surface.sold.state, surface.paneOpening = nil, nil, true
            surface.haveStands = nil
            surface.openPick = ask("AHPostRetailOrForever") == true or nil
            surface.unreadPick, surface.openPainted, surface.leftPicks = nil, nil, {}
            surface.run, surface.runOver = nil, nil
            surface.releaseVisit(true)
            syncDataEvents()
            pcall(BBB.AuctioningRefresh, BBB)
            return
        elseif event == "AUCTION_HOUSE_CLOSED" then
            -- Repaints now, so no figure outlives the visit.
            visitOpen = false
            surface.sold.state = nil
            syncDataEvents()
            releaseEditorFocus()
            surface.releaseSearchFocus()
            -- First, so that the presses settle on what the lane concluded.
            ask("AHPostVisitClosed")
            surface.settleInFlight()
            surface.releaseVisit(false)
            selected = nil
            spent, warnings, lastSettle, shownHeld, editNote = {}, {}, nil, nil, nil
            surface.lastPosted, surface.notPosted, surface.typedMoved = nil, nil, nil
            surface.handOn, surface.buildPick = nil, nil
            surface.openPick, surface.ownPick, surface.run, surface.runOver = nil, nil, nil, nil
            surface.sweepWatch.shown = nil
            surface.rereadOwed = nil
            surface.gateRelease()
            surface.lockRelease()
            -- The game's refusal of Post counted for this visit only, so the next one offers the
            -- try press again.
            if type(UI.ForgetMechanismRefusal) == "function" then
                UI.ForgetMechanismRefusal("post")
            end
            standDownPresses()
            pcall(BBB.AuctioningRefresh, BBB)
            return
        elseif event == "BAG_UPDATE_DELAYED" then
            ask("AHPostMarkDirty")
            local shown = false
            for _, view in ipairs(views) do
                if viewIsVisible(view) then shown = true else view.dirty = true end
            end
            if not shown then return end
        elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY"
            or event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
            surface.gateWake()
            return
        elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
            -- In this same event, so no click lands before the repaint.
            surface.gateSent()
        elseif event == "ITEM_LOCK_CHANGED" then
            if surface.lockWait == nil then return end
        elseif event == "GET_ITEM_INFO_RECEIVED" then
            local id = tonumber(first)
            if id == nil or not displayedItems[id] then return end
            -- An item's stack limit and vendor price come with its data, and both change a bag row.
            ask("AHPostMarkDirty")
        end
        scheduleRefresh()
    end)
    for _, event in ipairs(LIFECYCLE_EVENTS) do
        local heard = pcall(frame.RegisterEvent, frame, event)
        if event == "AUCTION_HOUSE_SHOW" then surface.hears = heard end
    end
    listener = frame
    syncDataEvents()
    return frame
end

ensureListener()

function surface.pickedLocked()
    local picked, containers = surface.pickedRow, BBB.Containers
    if type(picked) ~= "table" or picked.uid ~= selected or picked.itemId == nil
        or type(containers) ~= "table" or type(containers.playerHeldKey) ~= "function" then
        return false
    end
    return containers.playerHeldKey(picked.itemId) == true
end

-- A lock fires no bag event, so the list is marked for a new read here.
function surface.lockChanged()
    ask("AHPostMarkDirty")
    surface.lockMoved = true
    local shown = false
    for _, view in ipairs(views) do
        if viewIsVisible(view) then shown = true else view.dirty = true end
    end
    if shown then scheduleRefresh() end
end

do
    local itemLock = rawget(BBB, "ItemLock")
    if type(itemLock) == "table" and type(itemLock.onChange) == "function" then
        pcall(itemLock.onChange, function() surface.lockChanged() end)
    end
end
